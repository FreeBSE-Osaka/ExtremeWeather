using System.Collections;
using System.IO;
using UnityEngine;

namespace ExtremeWeather.UnityPoC
{
    [DisallowMultipleComponent]
    public sealed class CloudFlightRig : MonoBehaviour
    {
        [SerializeField] private Camera flightCamera;
        [SerializeField] private Transform fullscreenQuad;
        [SerializeField] private Material cloudMaterial;
        [SerializeField] private ShaderVariantCollection cloudShaderVariants;

        private const float QuadDistance = 0.31f;
        private float yaw;
        private float pitch = -0.6f;
        private float flightTime;
        private float speed = 166f;
        private bool automaticFlight = true;
        private bool highQuality;
        private Vector2 previousTouch;
        private float smoothedFrameTime = 1f / 30f;
        private float measuredFrameTime;
        private float minimumMeasuredFps = 120f;
        private int measuredFrameCount;
        private int longFrameCount;
        private float longestFrameTime;
        private Renderer fullscreenRenderer;
        private bool weatherReady;
        private float loadingOverlayAlpha = 1f;
        private float startupBeganAt;
        private float startupWarmupSeconds;
        private float startupReadySeconds;
        private GUIStyle loadingTitleStyle;
        private GUIStyle loadingStatusStyle;

#if DEVELOPMENT_BUILD
        private const bool EnableAutomaticProbeCapture = false;
        private static readonly float[] ProbeCaptureTimes = { 5f, 15f, 25f, 38f };
        private int nextProbeCapture;
#endif

        public void Configure(
            Camera camera,
            Transform quad,
            Material material,
            ShaderVariantCollection shaderVariants)
        {
            flightCamera = camera;
            fullscreenQuad = quad;
            cloudMaterial = material;
            cloudShaderVariants = shaderVariants;
        }

        private void Awake()
        {
            Application.targetFrameRate = 30;
            QualitySettings.vSyncCount = 0;
            if (flightCamera == null)
            {
                flightCamera = GetComponent<Camera>();
            }
            startupBeganAt = Time.realtimeSinceStartup;
            weatherReady = false;
            loadingOverlayAlpha = 1f;
            if (fullscreenQuad != null)
            {
                fullscreenRenderer = fullscreenQuad.GetComponent<Renderer>();
                if (fullscreenRenderer != null)
                {
                    fullscreenRenderer.enabled = false;
                }
            }
            ResetFlight();
        }

        private IEnumerator Start()
        {
            if (fullscreenQuad != null && flightCamera != null)
            {
                UpdateFullscreenQuad();
            }

            // Render the preparation screen once before doing the blocking Metal
            // variant warm-up, so startup work never looks like a frozen cloud frame.
            yield return null;
            float warmupBeganAt = Time.realtimeSinceStartup;
            if (cloudShaderVariants != null)
            {
                cloudShaderVariants.WarmUp();
            }
            else
            {
                Shader.WarmupAllShaders();
            }
            startupWarmupSeconds = Time.realtimeSinceStartup - warmupBeganAt;

            // Discard the frame delta containing the blocking warm-up before flight.
            yield return null;
            ResetFlight();
            UpdateFullscreenQuad();
            UpdateShaderParameters();
            if (fullscreenRenderer != null)
            {
                fullscreenRenderer.enabled = true;
            }
            weatherReady = true;
            startupReadySeconds = Time.realtimeSinceStartup - startupBeganAt;

#if DEVELOPMENT_BUILD
            File.WriteAllText(
                Path.Combine(Application.persistentDataPath, "cloud-startup-metrics.txt"),
                $"warmup_seconds={startupWarmupSeconds:0.000}\nready_seconds={startupReadySeconds:0.000}\n");
#endif
        }

        private void Update()
        {
            if (flightCamera == null || fullscreenQuad == null || cloudMaterial == null)
            {
                return;
            }

            if (!weatherReady)
            {
                UpdateFullscreenQuad();
                return;
            }

            loadingOverlayAlpha = Mathf.MoveTowards(
                loadingOverlayAlpha,
                0f,
                Time.unscaledDeltaTime / 0.65f);

            HandleInput();
            flightTime += Time.unscaledDeltaTime;
            RecordFrameTiming();

            if (automaticFlight)
            {
                yaw = -Mathf.Sin(flightTime * 0.068f) * 2.8f;
                pitch = -1.4f + Mathf.Sin(flightTime * 0.105f) * 0.9f;
                speed = 172f + Mathf.Sin(flightTime * 0.16f) * 12f;
            }

            transform.rotation = Quaternion.Euler(pitch, yaw, 0f);
            transform.position += transform.forward * (speed * Time.unscaledDeltaTime);

            // Keep the unattended showcase inside the authored storm volume.
            // Manual flight is never repositioned behind the user's back.
            if (automaticFlight && transform.position.z > 5000f)
            {
                ResetFlight(false);
            }

            UpdateFullscreenQuad();
            UpdateShaderParameters();

#if DEVELOPMENT_BUILD
            RecordProbeIfNeeded();
#endif
        }

        private void HandleInput()
        {
            if (Input.touchCount == 1)
            {
                Touch touch = Input.GetTouch(0);
                if (touch.phase == TouchPhase.Began)
                {
                    previousTouch = touch.position;
                    automaticFlight = false;
                }
                else if (touch.phase == TouchPhase.Moved)
                {
                    Vector2 delta = touch.position - previousTouch;
                    previousTouch = touch.position;
                    yaw += delta.x * 0.08f;
                    pitch = Mathf.Clamp(pitch - delta.y * 0.06f, -35f, 35f);
                }
            }
            else if (Input.touchCount == 2)
            {
                Touch a = Input.GetTouch(0);
                Touch b = Input.GetTouch(1);
                float previousDistance = (a.position - a.deltaPosition - (b.position - b.deltaPosition)).magnitude;
                float currentDistance = (a.position - b.position).magnitude;
                speed = Mathf.Clamp(speed + (currentDistance - previousDistance) * 0.8f, 40f, 650f);
                automaticFlight = false;
            }

#if UNITY_EDITOR
            if (Input.GetMouseButton(0))
            {
                yaw += Input.GetAxis("Mouse X") * 1.8f;
                pitch = Mathf.Clamp(pitch - Input.GetAxis("Mouse Y") * 1.5f, -35f, 35f);
                automaticFlight = false;
            }
            speed = Mathf.Clamp(speed + Input.mouseScrollDelta.y * 12f, 40f, 650f);
#endif
        }

        private void UpdateFullscreenQuad()
        {
            float height = 2f * QuadDistance * Mathf.Tan(flightCamera.fieldOfView * Mathf.Deg2Rad * 0.5f);
            fullscreenQuad.localPosition = new Vector3(0f, 0f, QuadDistance);
            fullscreenQuad.localRotation = Quaternion.identity;
            fullscreenQuad.localScale = new Vector3(height * flightCamera.aspect, height, 1f);
        }

        private void UpdateShaderParameters()
        {
            cloudMaterial.SetMatrix("_CameraToWorld", flightCamera.cameraToWorldMatrix);
            cloudMaterial.SetVector("_CameraPosition", transform.position);
            cloudMaterial.SetFloat("_VerticalFov", flightCamera.fieldOfView * Mathf.Deg2Rad);
            cloudMaterial.SetFloat("_Aspect", flightCamera.aspect);
            cloudMaterial.SetFloat("_FlightTime", flightTime);
            cloudMaterial.SetFloat("_StepCount", highQuality ? 42f : 34f);
        }

        private void RecordFrameTiming()
        {
            float frameTime = Mathf.Max(Time.unscaledDeltaTime, 0.001f);
            smoothedFrameTime = Mathf.Lerp(smoothedFrameTime, frameTime, 0.08f);
            if (flightTime <= 1f)
            {
                return;
            }

            if (frameTime > 0.10f)
            {
                longFrameCount++;
                longestFrameTime = Mathf.Max(longestFrameTime, frameTime);
                return;
            }

            measuredFrameTime += frameTime;
            measuredFrameCount++;
            minimumMeasuredFps = Mathf.Min(minimumMeasuredFps, 1f / frameTime);
        }

        private void ResetFlight(bool resetDiagnostics = true)
        {
            transform.position = new Vector3(-150f, 1450f, -6200f);
            yaw = 0f;
            pitch = -1.4f;
            flightTime = 0f;
            speed = 172f;
            automaticFlight = true;
            smoothedFrameTime = 1f / 30f;
            measuredFrameTime = 0f;
            minimumMeasuredFps = 120f;
            measuredFrameCount = 0;
            longFrameCount = 0;
            longestFrameTime = 0f;

#if DEVELOPMENT_BUILD
            if (resetDiagnostics)
            {
                nextProbeCapture = 0;
                File.WriteAllText(
                    Path.Combine(Application.persistentDataPath, "cloud-probe.txt"),
                    "time,instant_fps,smoothed_fps,stable_average_fps,stable_minimum_fps,long_frames,longest_frame_ms,speed,x,y,z\n");
            }
#endif
        }

#if DEVELOPMENT_BUILD
        private void RecordProbeIfNeeded()
        {
            if (nextProbeCapture >= ProbeCaptureTimes.Length || flightTime < ProbeCaptureTimes[nextProbeCapture])
            {
                return;
            }

            int seconds = Mathf.RoundToInt(ProbeCaptureTimes[nextProbeCapture]);
            if (EnableAutomaticProbeCapture)
            {
                string imagePath = Path.Combine(Application.persistentDataPath, $"cloud-probe-{seconds:00}.bmp");
                StartCoroutine(WriteProbeFrame(imagePath));
            }
            Vector3 position = transform.position;
            float averageFps = measuredFrameCount / Mathf.Max(measuredFrameTime, 0.001f);
            File.AppendAllText(
                Path.Combine(Application.persistentDataPath, "cloud-probe.txt"),
                $"{flightTime:0.00},{1f / Mathf.Max(Time.unscaledDeltaTime, 0.001f):0.0},{1f / smoothedFrameTime:0.0},{averageFps:0.0},{minimumMeasuredFps:0.0},{longFrameCount},{longestFrameTime * 1000f:0.0},{speed:0.0},{position.x:0.0},{position.y:0.0},{position.z:0.0}\n");
            nextProbeCapture++;
        }

        private static IEnumerator WriteProbeFrame(string imagePath)
        {
            yield return new WaitForEndOfFrame();
            Texture2D frame = new Texture2D(Screen.width, Screen.height, TextureFormat.RGB24, false);
            frame.ReadPixels(new Rect(0f, 0f, Screen.width, Screen.height), 0, 0, false);
            frame.Apply(false, false);
            File.WriteAllBytes(imagePath, EncodeBmp24HalfResolution(frame));
            Destroy(frame);
        }

        private static byte[] EncodeBmp24HalfResolution(Texture2D frame)
        {
            int width = Mathf.Max(1, frame.width / 2);
            int height = Mathf.Max(1, frame.height / 2);
            int rowBytes = (width * 3 + 3) & ~3;
            byte[] output = new byte[54 + rowBytes * height];
            Color32[] source = frame.GetPixels32();

            output[0] = (byte)'B';
            output[1] = (byte)'M';
            WriteLittleEndian(output, 2, output.Length);
            WriteLittleEndian(output, 10, 54);
            WriteLittleEndian(output, 14, 40);
            WriteLittleEndian(output, 18, width);
            WriteLittleEndian(output, 22, height);
            output[26] = 1;
            output[28] = 24;
            WriteLittleEndian(output, 34, rowBytes * height);

            for (int y = 0; y < height; y++)
            {
                int sourceRow = (y * 2) * frame.width;
                int destinationRow = 54 + y * rowBytes;
                for (int x = 0; x < width; x++)
                {
                    Color32 color = source[sourceRow + x * 2];
                    int destination = destinationRow + x * 3;
                    output[destination] = color.b;
                    output[destination + 1] = color.g;
                    output[destination + 2] = color.r;
                }
            }

            return output;
        }

        private static void WriteLittleEndian(byte[] target, int offset, int value)
        {
            target[offset] = (byte)value;
            target[offset + 1] = (byte)(value >> 8);
            target[offset + 2] = (byte)(value >> 16);
            target[offset + 3] = (byte)(value >> 24);
        }
#endif

        private void OnGUI()
        {
            if (!weatherReady)
            {
                DrawLoadingOverlay();
                return;
            }

            const int width = 260;
            GUI.Box(new Rect(18, 18, width, 118), "EXTREME WEATHER / UNITY PoC");
            GUI.Label(new Rect(32, 48, width - 20, 22), $"{1f / smoothedFrameTime:0} fps  {speed:0} m/s");
            GUI.Label(new Rect(32, 70, width - 20, 22), automaticFlight ? "AUTO CLOUD INTERCEPT" : "MANUAL FLIGHT");
            if (GUI.Button(new Rect(30, 96, 112, 30), "RESET"))
            {
                ResetFlight();
            }
            if (GUI.Button(new Rect(152, 96, 112, 30), highQuality ? "QUALITY 42" : "QUALITY 34"))
            {
                highQuality = !highQuality;
            }

            if (loadingOverlayAlpha > 0.001f)
            {
                DrawLoadingOverlay();
            }
        }

        private void DrawLoadingOverlay()
        {
            if (loadingTitleStyle == null)
            {
                loadingTitleStyle = new GUIStyle(GUI.skin.label)
                {
                    alignment = TextAnchor.MiddleCenter,
                    fontStyle = FontStyle.Bold,
                    fontSize = Mathf.Clamp(Screen.width / 22, 22, 46)
                };
                loadingTitleStyle.normal.textColor = Color.white;

                loadingStatusStyle = new GUIStyle(GUI.skin.label)
                {
                    alignment = TextAnchor.MiddleCenter,
                    fontSize = Mathf.Clamp(Screen.width / 34, 15, 30)
                };
                loadingStatusStyle.normal.textColor = new Color(0.60f, 0.82f, 1f);
            }

            float alpha = weatherReady ? loadingOverlayAlpha : 1f;
            Color previousColor = GUI.color;
            GUI.color = new Color(0.015f, 0.040f, 0.085f, alpha);
            GUI.DrawTexture(new Rect(0f, 0f, Screen.width, Screen.height), Texture2D.whiteTexture);

            GUI.color = new Color(1f, 1f, 1f, alpha);
            float centerY = Screen.height * 0.44f;
            GUI.Label(
                new Rect(20f, centerY - 70f, Screen.width - 40f, 70f),
                "EXTREME WEATHER",
                loadingTitleStyle);

            int dotCount = 1 + Mathf.FloorToInt(Time.realtimeSinceStartup * 2.5f) % 3;
            string status = weatherReady
                ? "VOLUMETRIC WEATHER READY"
                : "PREPARING VOLUMETRIC WEATHER" + new string('.', dotCount);
            GUI.Label(
                new Rect(20f, centerY + 4f, Screen.width - 40f, 48f),
                status,
                loadingStatusStyle);
            GUI.color = previousColor;
        }
    }
}
