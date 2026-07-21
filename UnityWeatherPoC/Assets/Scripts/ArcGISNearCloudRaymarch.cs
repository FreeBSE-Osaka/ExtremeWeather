using System.Collections;
using UnityEngine;

namespace ExtremeWeather.UnityPoC
{
    [DisallowMultipleComponent]
    public sealed class ArcGISNearCloudRaymarch : MonoBehaviour
    {
        private const float QuadDistance = 0.31f;
        private const double MapLongitudeMinimum = 90.0;
        private const double MapLongitudeMaximum = 180.0;
        private const double MapLatitudeMinimum = -10.0;
        private const double MapLatitudeMaximum = 80.0;

        [SerializeField] private Camera sceneCamera;
        [SerializeField] private Transform fullscreenQuad;
        [SerializeField] private Material cloudMaterial;
        [SerializeField] private ShaderVariantCollection cloudShaderVariants;
        [SerializeField] private ArcGISWeatherSceneController sceneController;
        [SerializeField] private HimawariLiveCloudLayer cloudLayer;

        private Renderer fullscreenRenderer;
        private float flightTime;
        private float flightStartRealtime;

        public float OverlayStrength { get; private set; }
        public float BackdropStrength { get; private set; }

        public void ResetFlight()
        {
            flightTime = 0f;
            flightStartRealtime = Time.realtimeSinceStartup;
        }

        public void Configure(
            Camera configuredCamera,
            Transform configuredQuad,
            Material configuredMaterial,
            ShaderVariantCollection configuredVariants,
            ArcGISWeatherSceneController configuredController,
            HimawariLiveCloudLayer configuredCloudLayer)
        {
            sceneCamera = configuredCamera;
            fullscreenQuad = configuredQuad;
            cloudMaterial = configuredMaterial;
            cloudShaderVariants = configuredVariants;
            sceneController = configuredController;
            cloudLayer = configuredCloudLayer;
        }

        private void Awake()
        {
            flightStartRealtime = Time.realtimeSinceStartup;
            if (fullscreenQuad != null)
            {
                fullscreenRenderer = fullscreenQuad.GetComponent<Renderer>();
                if (fullscreenRenderer != null)
                {
                    fullscreenRenderer.enabled = false;
                }
            }
        }

        private IEnumerator Start()
        {
            yield return null;
            cloudShaderVariants?.WarmUp();

            for (int frame = 0; frame < 600; frame++)
            {
                if (sceneController != null && sceneController.MapReady &&
                    cloudLayer != null && cloudLayer.HasObservation)
                {
                    break;
                }
                yield return null;
            }

            if (fullscreenRenderer != null && cloudMaterial != null)
            {
                UpdateFullscreenQuad();
                fullscreenRenderer.enabled = true;
            }
        }

        private void Update()
        {
            if (sceneCamera == null || fullscreenQuad == null || cloudMaterial == null ||
                sceneController == null || cloudLayer == null || !cloudLayer.HasObservation)
            {
                return;
            }

            flightTime = Mathf.Max(
                0f,
                Time.realtimeSinceStartup - flightStartRealtime);
            UpdateFullscreenQuad();

            float localSignal = cloudLayer.SampleCloudAmount(
                sceneController.CurrentLongitude,
                sceneController.CurrentLatitude);
            // Keep the live volume tied to the signal directly beneath the
            // camera.  The previous focus falloff injected the strongest pixel
            // from anywhere in the regional disk and could make a clear Japan
            // look overcast merely because cold cloud existed far offshore.
            float weatherSignal = localSignal;
            float presentationSignal = sceneController.StormReplayMode
                ? Mathf.Lerp(0.34f, 1.0f, weatherSignal)
                : weatherSignal;

            if (sceneController.OverviewMode)
            {
                // The raymarch quad samples URP's opaque-camera texture and
                // writes an opaque pixel even at zero cloud strength. Leaving
                // it enabled in overview therefore hides ArcGIS beneath a
                // flat camera copy. Overview is intentionally map + the
                // georeferenced wide-area cloud mesh only.
                OverlayStrength = 0f;
                BackdropStrength = 0f;
                // The historical image is input data, never a displayed map.
                // Its extracted signal drives the raised, curved cloud-top
                // mesh above ArcGIS from the first overview frame.
                cloudLayer.SetWideAreaOpacity(
                    sceneController.StormReplayMode ? 0.82f : 0.72f);
                if (fullscreenRenderer != null)
                {
                    fullscreenRenderer.enabled = false;
                }
                return;
            }

            if (!sceneController.AutomaticShowcase)
            {
                // Manual inspection needs an unobstructed, stable ArcGIS
                // surface. The fullscreen raymarch relies on the URP opaque
                // camera copy; on the device that copy can expose rectangular
                // tile boundaries while the ArcGIS camera is moving. Keep the
                // georeferenced wide-area cloud mesh, but reserve the close
                // fullscreen volume for the deterministic CLOUD FLIGHT.
                OverlayStrength = 0f;
                BackdropStrength = 0f;
                // Manual mode is the ground-inspection mode. Disable both the
                // fullscreen volume and the elevated wide-area mesh so white
                // cloud geometry cannot be mistaken for missing terrain.
                cloudLayer.SetWideAreaOpacity(0f);
                if (fullscreenRenderer != null)
                {
                    fullscreenRenderer.enabled = false;
                }
                return;
            }

            float altitudeBlend = 1f - SmoothStep(
                180_000f,
                720_000f,
                (float)sceneController.CurrentAltitude);
            if (sceneController.StormReplayMode)
            {
                // The native ArcGIS pass is submitted at different points on
                // Simulator and device. Keep the Build Week replay entirely
                // in the deterministic final terrain/cloud shader; enabling
                // this separate fullscreen volume can reveal the gray native
                // pass or cover the georeferenced satellite field.
                OverlayStrength = 0f;
            }
            else
            {
                OverlayStrength = SmoothStep(0.20f, 0.72f, weatherSignal)
                    * altitudeBlend;
            }
            // Preserve the real ArcGIS terrain as the only background. The
            // earlier photo backdrop looked convincing in isolation but broke
            // spatial continuity and added a full-screen texture sample.
            float wideAreaOpacity = sceneController.StormReplayMode
                ? 0.78f
                : 0.72f;
            // Report the georeferenced raised cloud field in the HUD as the
            // primary 3D representation. It remains spatially anchored from
            // overview through low flight instead of disappearing on handoff.
            BackdropStrength = wideAreaOpacity;
            cloudLayer.SetWideAreaOpacity(wideAreaOpacity);

            float latitudeSpan = Mathf.Clamp(
                (float)(sceneController.CurrentAltitude / 34_000.0),
                7.0f,
                86.0f);
            float longitudeSpan = latitudeSpan * sceneCamera.aspect /
                Mathf.Max(
                    Mathf.Cos((float)sceneController.CurrentLatitude * Mathf.Deg2Rad),
                    0.34f);
            cloudMaterial.SetVector(
                "_MapCenter",
                new Vector4(
                    (float)((sceneController.CurrentLongitude - MapLongitudeMinimum) /
                        (MapLongitudeMaximum - MapLongitudeMinimum)),
                    (float)((sceneController.CurrentLatitude - MapLatitudeMinimum) /
                        (MapLatitudeMaximum - MapLatitudeMinimum)),
                    0f,
                    0f));
            cloudMaterial.SetVector(
                "_MapSpan",
                new Vector4(
                    longitudeSpan / (float)(MapLongitudeMaximum - MapLongitudeMinimum),
                    latitudeSpan / (float)(MapLatitudeMaximum - MapLatitudeMinimum),
                    0f,
                    0f));
            cloudMaterial.SetFloat("_Heading", (float)sceneController.CurrentHeading);
            cloudMaterial.SetFloat("_ShowcaseTime", flightTime);
            cloudMaterial.SetFloat(
                "_SatelliteBackgroundStrength",
                sceneController.StormReplayMode ? 1f : 0f);

            // Until the brief close encounter, render ArcGIS and the raised
            // satellite-derived mesh directly. Even a zero-strength
            // fullscreen pass can disturb native ArcGIS composition on iOS.
            if (OverlayStrength <= 0.01f)
            {
                if (fullscreenRenderer != null)
                {
                    fullscreenRenderer.enabled = false;
                }
                cloudMaterial.SetFloat("_OverlayStrength", 0f);
                cloudMaterial.SetFloat("_RainStrength", 0f);
                return;
            }
            if (fullscreenRenderer != null && !fullscreenRenderer.enabled)
            {
                fullscreenRenderer.enabled = true;
            }

            // The close-range weather volume is a local representation of the
            // live Himawari cell.  Keep its camera on a deterministic approach
            // instead of deriving a many-kilometre flight path from the globe
            // camera.  This avoids missing the cell or wrapping abruptly while
            // the ArcGIS camera is still free to move over the real terrain.
            Vector3 virtualCamera = EvaluateStormCameraPath(flightTime);
            Vector3 stormCore = new Vector3(120f, 3_250f, 1_650f);
            Vector3 lookTarget = EvaluateStormCameraPath(flightTime + 1.4f);
            Quaternion localWeatherRotation = Quaternion.LookRotation(
                (lookTarget - virtualCamera).normalized,
                Vector3.up);
            if (!sceneController.AutomaticShowcase)
            {
                float headingOffset = Mathf.DeltaAngle(
                    -22f,
                    (float)sceneController.CurrentHeading);
                float pitchOffset = (float)sceneController.CurrentPitch - 66f;
                localWeatherRotation *= Quaternion.Euler(
                    -pitchOffset * 0.52f,
                    headingOffset * 0.52f,
                    0f);
            }
            cloudMaterial.SetMatrix(
                "_CameraToWorld",
                Matrix4x4.Rotate(localWeatherRotation));
            cloudMaterial.SetVector("_CameraPosition", virtualCamera);
            cloudMaterial.SetFloat("_VerticalFov", sceneCamera.fieldOfView * Mathf.Deg2Rad);
            cloudMaterial.SetFloat("_Aspect", sceneCamera.aspect);
            cloudMaterial.SetFloat("_FlightTime", flightTime);
            float stormDistance = Vector3.Distance(virtualCamera, stormCore);
            float detailedDistanceSteps = Mathf.Lerp(
                17f,
                20f,
                SmoothStep(2_500f, 11_000f, stormDistance));
            cloudMaterial.SetFloat(
                "_StepCount",
                sceneController.StormReplayMode ? detailedDistanceSteps : 17f);
            cloudMaterial.SetFloat("_Coverage", Mathf.Lerp(0.38f, 0.69f, presentationSignal));
            cloudMaterial.SetFloat("_Density", Mathf.Lerp(0.74f, 1.10f, presentationSignal));
            cloudMaterial.SetFloat("_OverlayStrength", OverlayStrength);
            float belowCloud = 1f - SmoothStep(3_800f, 7_600f, virtualCamera.y);
            float rainArrival = SmoothStep(23f, 25f, flightTime);
            float rainSignal = sceneController.StormReplayMode
                ? belowCloud * rainArrival * Mathf.Lerp(0.72f, 1f, weatherSignal)
                : belowCloud * SmoothStep(0.52f, 0.82f, weatherSignal);
            cloudMaterial.SetFloat("_RainStrength", rainSignal * OverlayStrength);
        }

        private void UpdateFullscreenQuad()
        {
            float height = 2f * QuadDistance *
                Mathf.Tan(sceneCamera.fieldOfView * Mathf.Deg2Rad * 0.5f);
            fullscreenQuad.localPosition = new Vector3(0f, 0f, QuadDistance);
            fullscreenQuad.localRotation = Quaternion.identity;
            fullscreenQuad.localScale = new Vector3(
                height * sceneCamera.aspect,
                height,
                1f);
        }

        private static Vector3 EvaluateStormCameraPath(float elapsed)
        {
            float time = Mathf.Clamp(elapsed, 0f, 50f);
            Vector3 position;
            if (time < 12f)
            {
                float amount = SmoothStep(0f, 12f, time);
                position = Vector3.Lerp(
                    new Vector3(-3_800f, 11_500f, -18_000f),
                    new Vector3(-2_600f, 10_500f, -11_000f),
                    amount);
            }
            else if (time < 28f)
            {
                float amount = SmoothStep(12f, 28f, time);
                position = Vector3.Lerp(
                    new Vector3(-2_600f, 10_500f, -11_000f),
                    new Vector3(-900f, 7_400f, -3_200f),
                    amount);
            }
            else if (time < 38f)
            {
                float amount = SmoothStep(28f, 38f, time);
                position = Vector3.Lerp(
                    new Vector3(-900f, 7_400f, -3_200f),
                    new Vector3(1_900f, 3_600f, 4_200f),
                    amount);
            }
            else
            {
                float amount = SmoothStep(38f, 50f, time);
                position = Vector3.Lerp(
                    new Vector3(1_900f, 3_600f, 4_200f),
                    new Vector3(4_400f, 2_200f, 11_000f),
                    amount);
            }
            position.x += Mathf.Sin(time * 0.18f) * 150f;
            return position;
        }

        private static float SmoothStep(float minimum, float maximum, float value)
        {
            float amount = Mathf.Clamp01((value - minimum) /
                Mathf.Max(maximum - minimum, 0.0001f));
            return amount * amount * (3f - 2f * amount);
        }
    }
}
