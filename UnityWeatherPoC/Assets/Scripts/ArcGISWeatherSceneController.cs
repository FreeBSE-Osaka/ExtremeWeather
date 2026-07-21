using System;
using System.Collections;
using System.Globalization;
using System.IO;
using System.Reflection;
using Esri.ArcGISMapsSDK.Components;
using Esri.ArcGISMapsSDK.Utils.GeoCoord;
using Esri.GameEngine.Elevation;
using Esri.GameEngine.Elevation.Base;
using Esri.GameEngine.Geometry;
using Esri.GameEngine.Layers;
using Esri.GameEngine.Layers.Base;
using Esri.GameEngine.Map;
using Esri.GameEngine.MapView;
using Esri.GameEngine.View.State;
using Esri.Unity;
using UnityEngine;

namespace ExtremeWeather.UnityPoC
{
    [DisallowMultipleComponent]
    [DefaultExecutionOrder(1000)]
    public sealed class ArcGISWeatherSceneController : MonoBehaviour
    {
        private enum TwoFingerGestureMode
        {
            None,
            Undetermined,
            Zoom,
            Tilt,
            Rotate
        }

        private const string ImageryService =
            "https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer";
        private const string ElevationService =
            "https://elevation3d.arcgis.com/arcgis/rest/services/WorldElevation3D/Terrain3D/ImageServer";
        private const double MaximumAltitude = 2_600_000.0;
        private const double MinimumPitch = -88.0;
        private const double MaximumPitch = 8.0;

        [SerializeField] private ArcGISMapComponent mapComponent;
        [SerializeField] private ArcGISLocationComponent cameraLocation;
        [SerializeField] private HimawariLiveCloudLayer cloudLayer;
        [SerializeField] private ArcGISNearCloudRaymarch nearCloud;

        private double longitude;
        private double latitude;
        private double altitude;
        private double heading;
        private double pitch;
        private bool automaticShowcase = true;
        private bool mapReady;
        private float showcaseTime;
        private float showcaseStartRealtime;
        private Vector2 previousTouch;
        private bool singleTouchTracking;
        private Vector2 previousTwoFingerMidpoint;
        private Vector2 twoFingerStartMidpoint;
        private float previousTwoFingerAngle;
        private float previousTwoFingerDistance;
        private float twoFingerStartAngle;
        private float twoFingerStartDistance;
        private TwoFingerGestureMode twoFingerGestureMode;
        private float smoothedFrameTime = 1f / 30f;
        private string attribution = "© Esri";
        private GUIStyle titleStyle;
        private GUIStyle statusStyle;
        private GUIStyle attributionStyle;
        private GUIStyle warningStyle;
        private bool stormReplayMode;
        private bool overviewMode;
        private bool hostVisible = true;
        private int visibleTargetFrameRate = 30;
        private ArcGISImageLayer imageryLayer;
        private ArcGISImageElevationSource elevationSource;
        private string imageryViewStatus = "WAITING";
        private string elevationViewStatus = "WAITING";
        private string overallViewStatus = "WAITING";
        private string lastLoadSnapshot;
        private float nextLoadSnapshotTime;
        private bool diagnosticsSubscribed;
        private uint lastViewportWidth;
        private uint lastViewportHeight;
        private float lastHorizontalFieldOfView;
        private float lastVerticalFieldOfView;
        private float nextDiagnosticCommandPoll;

        public bool MapReady => mapReady;
        public double CurrentLongitude => longitude;
        public double CurrentLatitude => latitude;
        public double CurrentAltitude => altitude;
        public double CurrentHeading => heading;
        public double CurrentPitch => pitch;
        public bool AutomaticShowcase => automaticShowcase;
        public bool StormReplayMode => stormReplayMode;
        public bool OverviewMode => overviewMode;
        public float ShowcaseTime => showcaseTime;

        public void Configure(
            ArcGISMapComponent configuredMapComponent,
            ArcGISLocationComponent configuredCameraLocation,
            HimawariLiveCloudLayer configuredCloudLayer,
            ArcGISNearCloudRaymarch configuredNearCloud)
        {
            mapComponent = configuredMapComponent;
            cameraLocation = configuredCameraLocation;
            cloudLayer = configuredCloudLayer;
            nearCloud = configuredNearCloud;
        }

        private void Awake()
        {
            // Shader execution in the x86_64 iOS Simulator is translated and
            // substantially more expensive than on-device Metal.  Keep device
            // presentation at 30 fps while making Simulator QA responsive.
            visibleTargetFrameRate = string.IsNullOrEmpty(
                System.Environment.GetEnvironmentVariable("SIMULATOR_DEVICE_NAME"))
                ? 30
                : 24;
            Application.targetFrameRate = visibleTargetFrameRate;
            QualitySettings.vSyncCount = 0;
            Application.deepLinkActivated += HandleDeepLink;
            ApplyLaunchURL(Application.absoluteURL, false);
            ResetView();
        }

        private IEnumerator Start()
        {
            if (mapComponent == null || cameraLocation == null)
            {
                Debug.LogError("ArcGIS weather scene is missing its map or camera location component.");
                enabled = false;
                yield break;
            }

            SubscribeToArcGISDiagnostics();

            elevationSource = new ArcGISImageElevationSource(
                ElevationService,
                "Terrain 3D",
                string.Empty);
            ArcGISBasemap basemap = new ArcGISBasemap(
                ImageryService,
                ArcGISLayerType.ArcGISImageLayer,
                string.Empty);
            imageryLayer = basemap.BaseLayers.First() as ArcGISImageLayer;
            ArcGISMap map = new ArcGISMap(basemap, ArcGISMapType.Global)
            {
                Elevation = new ArcGISMapElevation(
                    elevationSource)
                {
                    ExaggerationFactor = 1.0f
                }
            };
            mapComponent.View.Map = map;
            mapComponent.View.AttributionChanged += RefreshAttribution;
            RefreshAttribution();
            Debug.Log(
                "ArcGIS map assigned: global map, World Imagery base layer, " +
                "Terrain 3D elevation, per-source API keys empty.");

            for (int frame = 0; frame < 120 && !mapComponent.HasSpatialReference(); frame++)
            {
                yield return null;
            }
            if (!mapComponent.HasSpatialReference())
            {
                LogLoadSnapshot(force: true);
                Debug.LogError("ArcGIS map spatial reference was not initialized.");
                enabled = false;
                yield break;
            }

            Debug.Log(
                $"ArcGIS spatial reference initialized: {mapComponent.View.SpatialReference.WKID}");
            LogLoadSnapshot(force: true);
            ForceInitializeCameraLocation();
            cloudLayer?.ActivateGeolocation();
            cloudLayer?.SetHistoricalReconstruction(stormReplayMode);
            mapReady = true;
            if (stormReplayMode)
            {
                ShowOverview();
            }
            else
            {
                ApplyCameraLocation();
            }
        }

        private void OnDestroy()
        {
            Application.deepLinkActivated -= HandleDeepLink;
            if (mapComponent != null && mapComponent.View != null)
            {
                mapComponent.View.AttributionChanged -= RefreshAttribution;
                if (diagnosticsSubscribed)
                {
                    mapComponent.View.ViewStateChanged -= HandleViewStateChanged;
                    mapComponent.View.ElevationSourceViewStateChanged -=
                        HandleElevationSourceViewStateChanged;
                    mapComponent.View.LayerViewStateChanged -= HandleLayerViewStateChanged;
                    mapComponent.View.SpatialReferenceChanged -= HandleSpatialReferenceChanged;
                }
            }
        }

        private void OnApplicationFocus(bool hasFocus)
        {
            if (hasFocus && mapReady)
            {
                ApplyLaunchURL(Application.absoluteURL, false);
                ApplyCameraLocation();
            }
        }

        private void HandleDeepLink(string url)
        {
            ApplyLaunchURL(url, true);
        }

        private void ApplyLaunchURL(string url, bool restartsPresentation)
        {
            bool requestsStormReplay = !string.IsNullOrEmpty(url)
                && url.IndexOf("storm-demo", StringComparison.OrdinalIgnoreCase) >= 0;
            ApplyPresentationMode(requestsStormReplay, restartsPresentation);
        }

        // Unity as a Library sends this message after the Unity runtime is
        // already alive, so presentation mode must not depend on a launch URL.
        public void SetPresentationMode(string mode)
        {
            bool requestsStormReplay = !string.IsNullOrEmpty(mode)
                && (mode.IndexOf("storm", StringComparison.OrdinalIgnoreCase) >= 0
                    || mode.IndexOf("historical", StringComparison.OrdinalIgnoreCase) >= 0);
            ApplyPresentationMode(requestsStormReplay, true);
        }

        // Unity as a Library remains loaded after its window is dismissed.
        // Stopping its camera and display rate avoids rendering behind the
        // host SwiftUI window, and also avoids UnityPause's Simulator crash.
        public void SetHostVisibility(string visibility)
        {
            if (!string.IsNullOrEmpty(visibility)
                && visibility.IndexOf("simulator", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                visibleTargetFrameRate = 24;
            }
            hostVisible = !string.Equals(
                visibility,
                "hidden",
                StringComparison.OrdinalIgnoreCase);
            Application.targetFrameRate = hostVisible ? visibleTargetFrameRate : 5;

            Camera sceneCamera = cameraLocation == null
                ? null
                : cameraLocation.GetComponent<Camera>();
            if (sceneCamera != null)
            {
                sceneCamera.enabled = hostVisible;
            }
            if (hostVisible && mapReady)
            {
                ApplyCameraLocation();
            }
        }

        // A small AT-command-like diagnostic surface for deterministic QA.
        // The native bridge can call this with Unity SendMessage; development
        // builds also consume the same command from persistentDataPath so
        // Simulator automation never depends on IMGUI hit testing.
        public void SetDiagnosticCommand(string command)
        {
            if (!mapReady || string.IsNullOrWhiteSpace(command))
            {
                return;
            }

            string[] parts = command.Trim().Split(
                new[] { ' ', ',', '\t' },
                StringSplitOptions.RemoveEmptyEntries);
            string verb = parts[0].ToUpperInvariant();
            if (verb == "OVERVIEW")
            {
                ShowOverview();
            }
            else if (verb == "CLOUD_FLIGHT")
            {
                StartCloudFlight();
            }
            else if (verb == "PITCH" && parts.Length >= 2 &&
                     double.TryParse(
                         parts[1],
                         NumberStyles.Float,
                         CultureInfo.InvariantCulture,
                         out double requestedPitch))
            {
                pitch = System.Math.Clamp(requestedPitch, MinimumPitch, MaximumPitch);
                automaticShowcase = false;
                overviewMode = false;
                ApplyCameraLocation();
            }
            else if (verb == "CAMERA" && parts.Length >= 6 &&
                     TryParseCameraCommand(parts))
            {
                automaticShowcase = false;
                overviewMode = false;
                ApplyCameraLocation();
            }
            else
            {
                Debug.LogWarning("Unknown diagnostic command: " + command);
                return;
            }
            Debug.Log("Diagnostic command applied: " + command);
        }

        private bool TryParseCameraCommand(string[] parts)
        {
            if (!double.TryParse(parts[1], NumberStyles.Float, CultureInfo.InvariantCulture, out double nextLongitude) ||
                !double.TryParse(parts[2], NumberStyles.Float, CultureInfo.InvariantCulture, out double nextLatitude) ||
                !double.TryParse(parts[3], NumberStyles.Float, CultureInfo.InvariantCulture, out double nextAltitude) ||
                !double.TryParse(parts[4], NumberStyles.Float, CultureInfo.InvariantCulture, out double nextHeading) ||
                !double.TryParse(parts[5], NumberStyles.Float, CultureInfo.InvariantCulture, out double nextPitch))
            {
                return false;
            }

            longitude = System.Math.Clamp(nextLongitude, 124.0, 148.0);
            latitude = System.Math.Clamp(nextLatitude, 22.0, 46.0);
            altitude = System.Math.Clamp(nextAltitude, 2_000.0, MaximumAltitude);
            heading = NormalizeHeading(nextHeading);
            pitch = System.Math.Clamp(nextPitch, MinimumPitch, MaximumPitch);
            return true;
        }

        private void PollDiagnosticCommandFile()
        {
            if (!Debug.isDebugBuild || Time.unscaledTime < nextDiagnosticCommandPoll)
            {
                return;
            }
            nextDiagnosticCommandPoll = Time.unscaledTime + 0.25f;
            string commandPath = Path.Combine(
                Application.persistentDataPath,
                "extremeweather-command.txt");
            if (!File.Exists(commandPath))
            {
                return;
            }

            try
            {
                string command = File.ReadAllText(commandPath);
                File.Delete(commandPath);
                SetDiagnosticCommand(command);
            }
            catch (Exception error)
            {
                Debug.LogWarning("Diagnostic command read failed: " + error.Message);
            }
        }

        private void ApplyPresentationMode(bool requestsStormReplay, bool restartsPresentation)
        {
            bool modeChanged = requestsStormReplay != stormReplayMode;
            stormReplayMode = requestsStormReplay;
            cloudLayer?.SetHistoricalReconstruction(stormReplayMode);
            if (mapReady && (modeChanged || restartsPresentation))
            {
                if (stormReplayMode)
                {
                    ShowOverview();
                }
                else
                {
                    ResetView();
                }
                nearCloud?.ResetFlight();
            }
        }

        private void Update()
        {
            if (!hostVisible)
            {
                return;
            }
            smoothedFrameTime = Mathf.Lerp(
                smoothedFrameTime,
                Mathf.Max(Time.unscaledDeltaTime, 0.001f),
                0.08f);

            if (Time.unscaledTime >= nextLoadSnapshotTime)
            {
                nextLoadSnapshotTime = Time.unscaledTime + 2.0f;
                LogLoadSnapshot(force: false);
            }

            if (!mapReady)
            {
                return;
            }

            PollDiagnosticCommandFile();

            bool handledInput = HandleInput();
            if (handledInput)
            {
                automaticShowcase = false;
                overviewMode = false;
            }

            if (automaticShowcase)
            {
                showcaseTime = Mathf.Max(
                    0f,
                    Time.realtimeSinceStartup - showcaseStartRealtime);
                bool focusIsOverJapan = cloudLayer != null &&
                    cloudLayer.HasObservation &&
                    cloudLayer.FocusStrength >= 0.52f &&
                    cloudLayer.FocusLongitude >= 132.0 &&
                    cloudLayer.FocusLongitude <= 146.0 &&
                    cloudLayer.FocusLatitude >= 31.0 &&
                    cloudLayer.FocusLatitude <= 46.5;
                if (stormReplayMode)
                {
                    UpdateStormReplayFlight(showcaseTime);
                }
                else
                {
                    float amount = Mathf.SmoothStep(
                        0f,
                        1f,
                        Mathf.Clamp01(showcaseTime / 24f));
                    double targetLongitude = focusIsOverJapan
                        ? cloudLayer.FocusLongitude
                        : 137.0;
                    double targetLatitude = focusIsOverJapan
                        ? cloudLayer.FocusLatitude
                        : 36.0;
                    longitude = Mathf.Lerp(134.0f, (float)targetLongitude, amount);
                    latitude = Mathf.Lerp(32.0f, (float)targetLatitude, amount);
                    altitude = Mathf.Lerp(980_000f, 72_000f, amount);
                    heading = Mathf.LerpAngle(0f, -18f, amount);
                    pitch = Mathf.Lerp(-42f, -62f, amount);
                }
            }

            ApplyCameraLocation();
        }

        private bool HandleInput()
        {
            bool handled = false;
            if (Input.touchCount == 1)
            {
                twoFingerGestureMode = TwoFingerGestureMode.None;
                Touch touch = Input.GetTouch(0);
                if (PointerIsOverControls(touch.position))
                {
                    singleTouchTracking = false;
                    return false;
                }
                // When one finger is lifted after a two-finger gesture, the
                // remaining touch normally stays in Moved rather than Began.
                // Re-anchor it instead of applying a delta from the stale
                // pre-gesture position, which previously caused a large map
                // jump as soon as pinch/tilt ended.
                if (touch.phase == TouchPhase.Began || !singleTouchTracking)
                {
                    previousTouch = touch.position;
                    singleTouchTracking = true;
                    handled = true;
                }
                else if (touch.phase == TouchPhase.Moved)
                {
                    Vector2 delta = touch.position - previousTouch;
                    previousTouch = touch.position;
                    PanByScreenDelta(delta);
                    handled = true;
                }
            }
            else if (Input.touchCount >= 2)
            {
                singleTouchTracking = false;
                Touch first = Input.GetTouch(0);
                Touch second = Input.GetTouch(1);
                if (PointerIsOverControls(first.position) ||
                    PointerIsOverControls(second.position))
                {
                    twoFingerGestureMode = TwoFingerGestureMode.None;
                    return false;
                }
                if (first.phase == TouchPhase.Ended || first.phase == TouchPhase.Canceled ||
                    second.phase == TouchPhase.Ended || second.phase == TouchPhase.Canceled)
                {
                    twoFingerGestureMode = TwoFingerGestureMode.None;
                    return false;
                }
                Vector2 midpoint = (first.position + second.position) * 0.5f;
                Vector2 fingerVector = second.position - first.position;
                float currentAngle = Mathf.Atan2(fingerVector.y, fingerVector.x) * Mathf.Rad2Deg;
                float currentDistance = Vector2.Distance(first.position, second.position);

                if (first.phase == TouchPhase.Began || second.phase == TouchPhase.Began ||
                    twoFingerGestureMode == TwoFingerGestureMode.None)
                {
                    previousTwoFingerMidpoint = midpoint;
                    twoFingerStartMidpoint = midpoint;
                    previousTwoFingerAngle = currentAngle;
                    previousTwoFingerDistance = currentDistance;
                    twoFingerStartAngle = currentAngle;
                    twoFingerStartDistance = currentDistance;
                    twoFingerGestureMode = TwoFingerGestureMode.Undetermined;
                    return true;
                }

                Vector2 gestureDelta = midpoint - previousTwoFingerMidpoint;
                float pinchDelta = currentDistance - previousTwoFingerDistance;
                float twistDelta = UndirectedAngleDelta(previousTwoFingerAngle, currentAngle);

                if (twoFingerGestureMode == TwoFingerGestureMode.Undetermined)
                {
                    float maxDimension = Mathf.Max(Screen.width, Screen.height, 1);
                    float pinchScore = Mathf.Abs(currentDistance - twoFingerStartDistance) /
                        (maxDimension * 0.035f);
                    float tiltScore = Mathf.Abs(midpoint.y - twoFingerStartMidpoint.y) /
                        (Mathf.Max(Screen.height, 1) * 0.025f);
                    float rotateScore = Mathf.Abs(
                        UndirectedAngleDelta(twoFingerStartAngle, currentAngle)) / 7f;
                    float winningScore = Mathf.Max(pinchScore, Mathf.Max(tiltScore, rotateScore));
                    if (winningScore >= 1f)
                    {
                        if (pinchScore >= tiltScore && pinchScore >= rotateScore)
                        {
                            twoFingerGestureMode = TwoFingerGestureMode.Zoom;
                        }
                        else if (tiltScore >= rotateScore)
                        {
                            twoFingerGestureMode = TwoFingerGestureMode.Tilt;
                        }
                        else
                        {
                            twoFingerGestureMode = TwoFingerGestureMode.Rotate;
                        }
                    }
                }

                switch (twoFingerGestureMode)
                {
                    case TwoFingerGestureMode.Zoom:
                        float normalizedPinchDelta = pinchDelta /
                            Mathf.Max(Screen.width, Screen.height, 1);
                        altitude = System.Math.Clamp(
                            altitude * System.Math.Exp(-normalizedPinchDelta * 1.55),
                            2_000.0,
                            MaximumAltitude);
                        handled = true;
                        break;
                    case TwoFingerGestureMode.Tilt:
                        double verticalGesture = gestureDelta.y /
                            System.Math.Max(Screen.height, 1);
                        pitch = System.Math.Clamp(
                            pitch + verticalGesture * 34.0,
                            MinimumPitch,
                            MaximumPitch);
                        handled = true;
                        break;
                    case TwoFingerGestureMode.Rotate:
                        heading = NormalizeHeading(heading - twistDelta * 0.38f);
                        handled = true;
                        break;
                }
                previousTwoFingerMidpoint = midpoint;
                previousTwoFingerAngle = currentAngle;
                previousTwoFingerDistance = currentDistance;
            }
            else
            {
                singleTouchTracking = false;
                twoFingerGestureMode = TwoFingerGestureMode.None;
            }

            // iOS Simulator reports a mouse on some Xcode/Unity combinations
            // instead of synthesising UITouches. Keep this path in player
            // builds as well as the Editor so drag/scroll always works.
            if (Input.touchCount == 0 && Input.GetMouseButtonDown(0))
            {
                if (PointerIsOverControls(Input.mousePosition))
                {
                    return false;
                }
                previousTouch = Input.mousePosition;
                handled = true;
            }
            else if (Input.touchCount == 0 && Input.GetMouseButton(0))
            {
                Vector2 current = Input.mousePosition;
                Vector2 delta = current - previousTouch;
                previousTouch = current;
                PanByScreenDelta(delta);
                handled = true;
            }

            if (Input.touchCount == 0 && System.Math.Abs(Input.mouseScrollDelta.y) > 0.001f)
            {
                altitude = System.Math.Clamp(
                    altitude * System.Math.Exp(-Input.mouseScrollDelta.y * 0.16),
                    2_000.0,
                    MaximumAltitude);
                handled = true;
            }
            return handled;
        }

        private static float UndirectedAngleDelta(float previousAngle, float currentAngle)
        {
            float delta = Mathf.DeltaAngle(previousAngle, currentAngle);
            // Touch indices can swap while a two-finger gesture remains
            // active. Treat the finger axis as undirected so that swap does
            // not become an artificial 180-degree camera turn.
            if (delta > 90f)
            {
                delta -= 180f;
            }
            else if (delta < -90f)
            {
                delta += 180f;
            }
            return delta;
        }

        private void PanByScreenDelta(Vector2 delta)
        {
            double horizontalFraction = delta.x / System.Math.Max(Screen.width, 1);
            double verticalFraction = delta.y / System.Math.Max(Screen.height, 1);
            double visibleLatitudeSpan = System.Math.Clamp(
                altitude / 115_000.0,
                0.8,
                24.0);
            double latitudeRadians = latitude * System.Math.PI / 180.0;
            double longitudeScale = System.Math.Max(System.Math.Cos(latitudeRadians), 0.25);
            // Treat the map like a sheet under the finger: dragging right
            // reveals the west, and dragging up reveals the south. Keeping
            // this convention paired with the corrected basemap UV removes
            // the reversed-feeling navigation seen on the device.
            double nextLongitude = NormalizeLongitude(
                longitude - horizontalFraction * visibleLatitudeSpan / longitudeScale);
            double nextLatitude = latitude - verticalFraction * visibleLatitudeSpan;
            if (stormReplayMode)
            {
                // The reconstruction is a Japan-domain presentation. Keep
                // manual panning inside the visible data/terrain area so a
                // large high-altitude drag cannot leave the user over an
                // unrecognisable part of the globe.
                longitude = System.Math.Clamp(nextLongitude, 124.0, 148.0);
                latitude = System.Math.Clamp(nextLatitude, 22.0, 46.0);
            }
            else
            {
                longitude = nextLongitude;
                latitude = System.Math.Clamp(nextLatitude, 12.0, 58.0);
            }
        }

        private void SubscribeToArcGISDiagnostics()
        {
            if (diagnosticsSubscribed || mapComponent?.View == null)
            {
                return;
            }

            mapComponent.View.ViewStateChanged += HandleViewStateChanged;
            mapComponent.View.ElevationSourceViewStateChanged +=
                HandleElevationSourceViewStateChanged;
            mapComponent.View.LayerViewStateChanged += HandleLayerViewStateChanged;
            mapComponent.View.SpatialReferenceChanged += HandleSpatialReferenceChanged;
            diagnosticsSubscribed = true;
        }

        private void HandleViewStateChanged(ArcGISViewState state)
        {
            overallViewStatus = state.Status.ToString();
            LogViewState("view", overallViewStatus, state.Message?.GetMessage());
        }

        private void HandleElevationSourceViewStateChanged(
            ArcGISElevationSource source,
            ArcGISElevationSourceViewState state)
        {
            elevationViewStatus = state.Status.ToString();
            LogViewState(
                $"elevation {source?.Name ?? "unknown"}",
                elevationViewStatus,
                state.Message?.GetMessage());
        }

        private void HandleLayerViewStateChanged(
            ArcGISLayer layer,
            ArcGISLayerViewState state)
        {
            imageryViewStatus = state.Status.ToString();
            LogViewState(
                $"layer {layer?.Name ?? "unknown"}",
                imageryViewStatus,
                state.Message?.GetMessage());
        }

        private void HandleSpatialReferenceChanged()
        {
            string wkid = mapComponent?.View?.SpatialReference == null
                ? "none"
                : mapComponent.View.SpatialReference.WKID.ToString();
            Debug.Log($"ArcGIS spatial reference changed: {wkid}");
        }

        private static void LogViewState(string source, string status, string message)
        {
            string suffix = string.IsNullOrWhiteSpace(message) ? string.Empty : $" ({message})";
            Debug.Log($"ArcGIS {source} state: {status}{suffix}");
        }

        private void LogLoadSnapshot(bool force)
        {
            string imageryLoad = DescribeLoadable(imageryLayer);
            string elevationLoad = DescribeLoadable(elevationSource);
            string snapshot = $"image={imageryLoad}; terrain={elevationLoad}";
            if (!force && snapshot == lastLoadSnapshot)
            {
                return;
            }

            lastLoadSnapshot = snapshot;
            Debug.Log($"ArcGIS load snapshot: {snapshot}");
        }

        private static string DescribeLoadable(Esri.GameEngine.ArcGISLoadable loadable)
        {
            if (loadable == null)
            {
                return "missing";
            }

            try
            {
                Exception error = loadable.LoadError;
                return error == null
                    ? loadable.LoadStatus.ToString()
                    : $"{loadable.LoadStatus}: {error.Message}";
            }
            catch (Exception error)
            {
                return $"status-unavailable: {error.Message}";
            }
        }

        private void ApplyCameraLocation()
        {
            if (cameraLocation == null || mapComponent?.View == null ||
                !mapComponent.HasSpatialReference())
            {
                return;
            }

            ApplyViewportProperties();

            ArcGISPoint cameraPoint = new ArcGISPoint(
                longitude,
                latitude,
                altitude,
                ArcGISSpatialReference.WGS84());
            ArcGISRotation cameraRotation = new ArcGISRotation(heading, pitch, 0.0);
            cameraLocation.Position = cameraPoint;
            cameraLocation.Rotation = cameraRotation;
        }

        private void ApplyViewportProperties()
        {
            Camera sceneCamera = cameraLocation.GetComponent<Camera>();
            if (sceneCamera == null)
            {
                return;
            }

            uint width = (uint)System.Math.Max(sceneCamera.pixelWidth, 1);
            uint height = (uint)System.Math.Max(sceneCamera.pixelHeight, 1);
            float verticalFieldOfView = sceneCamera.fieldOfView;
            double verticalRadians = verticalFieldOfView * System.Math.PI / 180.0;
            double aspect = (double)width / height;
            float horizontalFieldOfView = (float)(
                2.0 * System.Math.Atan(System.Math.Tan(verticalRadians * 0.5) * aspect) *
                180.0 / System.Math.PI);

            if (width == lastViewportWidth &&
                height == lastViewportHeight &&
                Mathf.Approximately(horizontalFieldOfView, lastHorizontalFieldOfView) &&
                Mathf.Approximately(verticalFieldOfView, lastVerticalFieldOfView))
            {
                return;
            }

            mapComponent.View.SetViewportProperties(
                width,
                height,
                horizontalFieldOfView,
                verticalFieldOfView,
                1.0f);
            lastViewportWidth = width;
            lastViewportHeight = height;
            lastHorizontalFieldOfView = horizontalFieldOfView;
            lastVerticalFieldOfView = verticalFieldOfView;
            Debug.Log(
                $"ArcGIS viewport configured: {width}x{height}, " +
                $"HFOV {horizontalFieldOfView:0.0}, VFOV {verticalFieldOfView:0.0}");
        }

        private void ForceInitializeCameraLocation()
        {
            ArcGISCameraComponent arcGISCamera =
                cameraLocation.GetComponent<ArcGISCameraComponent>();
            ArcGISRebaseComponent rebase =
                cameraLocation.GetComponent<ArcGISRebaseComponent>();
            if (arcGISCamera != null)
            {
                arcGISCamera.UpdateClippingPlanes = false;
                arcGISCamera.enabled = false;
            }
            if (rebase != null)
            {
                rebase.enabled = false;
            }
            cameraLocation.enabled = false;
            // ArcGIS' iOS native pass becomes a gray horizon while its camera
            // is animated through steep global-map pitch changes. Keep that
            // native terrain provider in its proven near-nadir state during
            // the submission replay. The public route values continue to
            // drive the post-ArcGIS Unity projection, HUD, georeferenced
            // satellite clouds, terrain relief and rain.
            bool usesStableReplayCamera = stormReplayMode && automaticShowcase;
            cameraLocation.Position = new ArcGISPoint(
                usesStableReplayCamera ? 137.0 : longitude,
                usesStableReplayCamera ? 35.0 : latitude,
                usesStableReplayCamera ? 1_080_000.0 : altitude,
                ArcGISSpatialReference.WGS84());
            cameraLocation.Rotation = new ArcGISRotation(
                usesStableReplayCamera ? 0.0 : heading,
                usesStableReplayCamera ? -88.0 : pitch,
                0.0);
            ArcGISLocationBootstrap.PrepareFirstGeographicPush(cameraLocation);
            cameraLocation.enabled = true;
            if (rebase != null)
            {
                rebase.enabled = true;
            }
            // ArcGISCameraComponent converts the Unity camera transform back
            // into the exact ArcGIS camera used for tile generation. Keeping
            // it disabled makes the ArcGIS mesh and Unity render camera use
            // different tangents, which leaves terrain visible only along an
            // edge of the screen.
            if (arcGISCamera != null)
            {
                arcGISCamera.enabled = true;
            }
        }

        private void ResetView()
        {
            longitude = 134.0;
            latitude = 32.0;
            altitude = 980_000.0;
            heading = 0.0;
            pitch = -42.0;
            showcaseTime = 0f;
            showcaseStartRealtime = Time.realtimeSinceStartup;
            automaticShowcase = true;
            overviewMode = false;
        }

        private void ShowOverview()
        {
            // A near-nadir establishing view keeps the ArcGIS relief, coast,
            // and the complete 118E-156E Himawari cloud domain visible at the
            // same time. The close raymarch is intentionally disabled by the
            // near-cloud controller while this flag is set.
            longitude = 137.0;
            latitude = 35.0;
            altitude = 1_080_000.0;
            heading = 0.0;
            // ArcGIS uses negative pitch below the local horizon. P0 leaves
            // the horizon through the portrait viewport; P-88 is the stable
            // near-nadir overview needed to keep Japan fully on screen.
            pitch = -88.0;
            showcaseTime = 0f;
            automaticShowcase = false;
            overviewMode = true;
            ApplyCameraLocation();
        }

        private void StartCloudFlight()
        {
            // Submission showcase: begin on ArcGIS with the satellite-derived
            // 3D cloud field, then follow Japan southwest-to-northeast.
            longitude = 137.0;
            latitude = 35.0;
            altitude = 1_080_000.0;
            heading = 0.0;
            pitch = -88.0;
            showcaseTime = 0f;
            showcaseStartRealtime = Time.realtimeSinceStartup;
            automaticShowcase = true;
            overviewMode = false;
            nearCloud?.ResetFlight();
            ApplyCameraLocation();
        }

        private void UpdateStormReplayFlight(float elapsed)
        {
            if (elapsed < 6f)
            {
                // Hold the satellite-derived 3D overview before the
                // uninterrupted push toward southwestern Japan.
                longitude = 137.0;
                latitude = 35.0;
                altitude = 1_080_000.0;
                heading = 0.0;
                pitch = -88.0;
                return;
            }

            if (elapsed < 12f)
            {
                float amount = Mathf.SmoothStep(0f, 1f, (elapsed - 6f) / 6f);
                longitude = Mathf.Lerp(137.0f, 130.7f, amount);
                latitude = Mathf.Lerp(35.0f, 30.4f, amount);
                altitude = Mathf.Lerp(1_080_000f, 390_000f, amount);
                heading = Mathf.LerpAngle(0f, 20f, amount);
                pitch = Mathf.Lerp(-88f, -54f, amount);
                return;
            }

            if (elapsed < 22f)
            {
                // Kyushu -> Chugoku/Shikoku -> Kinki -> Kanto. The large
                // longitude/latitude delta makes motion legible in a short
                // portrait recording rather than looking like a static sky.
                float amount = Mathf.SmoothStep(0f, 1f, (elapsed - 12f) / 10f);
                longitude = Mathf.Lerp(130.7f, 140.2f, amount);
                latitude = Mathf.Lerp(30.4f, 37.2f, amount);
                altitude = Mathf.Lerp(390_000f, 150_000f, amount);
                heading = Mathf.LerpAngle(20f, 34f, amount);
                pitch = Mathf.Lerp(-54f, -30f, amount);
                return;
            }

            float finalAmount = Mathf.SmoothStep(
                0f,
                1f,
                Mathf.Clamp01((elapsed - 22f) / 7f));
            longitude = Mathf.Lerp(140.2f, 143.1f, finalAmount);
            latitude = Mathf.Lerp(37.2f, 42.5f, finalAmount);
            altitude = Mathf.Lerp(150_000f, 105_000f, finalAmount);
            heading = Mathf.LerpAngle(34f, 26f, finalAmount);
            pitch = Mathf.Lerp(-30f, -24f, finalAmount);
        }

        private bool PointerIsOverControls(Vector2 screenPosition)
        {
            Rect safe = Screen.safeArea;
            float scale = Mathf.Max(1f, Screen.width / 900f);
            float guiY = Screen.height - screenPosition.y;
            bool inHeaderControls = guiY <= safe.y + (stormReplayMode ? 238f : 206f) * scale;
            bool inBottomControls = guiY >= safe.yMax - 122f * scale;
            return inHeaderControls || inBottomControls;
        }

        private string CurrentRegionLabel()
        {
            if (latitude >= 41.0 && longitude >= 139.0)
            {
                return "北海道";
            }
            if (latitude >= 35.0 && longitude >= 137.0)
            {
                return "東日本";
            }
            if (latitude >= 32.0 && longitude >= 133.0)
            {
                return "西日本";
            }
            if (latitude < 30.0 && longitude <= 132.0)
            {
                return "南西諸島";
            }
            return stormReplayMode ? "日本周辺" : "地域3D";
        }

        private static double NormalizeHeading(double value)
        {
            value %= 360.0;
            return value < 0.0 ? value + 360.0 : value;
        }

        private static double NormalizeLongitude(double value)
        {
            value = (value + 180.0) % 360.0;
            if (value < 0.0)
            {
                value += 360.0;
            }
            return value - 180.0;
        }

        private void RefreshAttribution()
        {
            if (mapComponent?.View == null)
            {
                return;
            }

            string value = mapComponent.View.AttributionText;
            attribution = string.IsNullOrWhiteSpace(value) ? "© Esri" : value;
        }

        private void OnGUI()
        {
            EnsureStyles();
            Rect safe = Screen.safeArea;
            float scale = Mathf.Max(1f, Screen.width / 900f);
            float panelWidth = Mathf.Min(safe.width - 28f * scale, 610f * scale);
            float panelHeight = (stormReplayMode ? 154f : 122f) * scale;
            Rect panel = new Rect(
                safe.x + 14f * scale,
                safe.y + 14f * scale,
                panelWidth,
                panelHeight);

            Color oldColor = GUI.color;
            GUI.color = new Color(0.015f, 0.03f, 0.06f, 0.82f);
            GUI.DrawTexture(panel, Texture2D.whiteTexture);
            GUI.color = oldColor;

            GUI.Label(
                new Rect(panel.x + 18f * scale, panel.y + 10f * scale, panel.width - 36f * scale, 34f * scale),
                stormReplayMode
                    ? "HISTORICAL STORM / MODELED 3D"
                    : "EXTREME WEATHER / LIVE 3D",
                titleStyle);
            GUI.Label(
                new Rect(panel.x + 18f * scale, panel.y + 46f * scale, panel.width - 142f * scale, 28f * scale),
                $"{CurrentRegionLabel()} {latitude:0.0}N {longitude:0.0}E · " +
                    $"{altitude / 1000.0:0}km · H{heading:0}° P{pitch:0}°",
                statusStyle);
            if (cloudLayer != null)
            {
                GUI.Label(
                    new Rect(panel.x + 18f * scale, panel.y + 78f * scale, panel.width - 36f * scale, 30f * scale),
                    stormReplayMode
                        ? $"{(overviewMode ? "OVERVIEW" : automaticShowcase ? "AUTO" : "MANUAL")} · IMG {imageryViewStatus} · DEM {elevationViewStatus} · {1f / smoothedFrameTime:0}fps"
                        : nearCloud == null
                            ? cloudLayer.StatusText
                            : $"{cloudLayer.StatusText} · VOLUME {nearCloud.OverlayStrength * 100f:0}%",
                    statusStyle);
            }

            if (stormReplayMode)
            {
                GUI.Label(
                    new Rect(panel.x + 140f * scale, panel.y + 108f * scale, panel.width - 158f * scale, 32f * scale),
                    $"SATELLITE→3D {Mathf.Max(nearCloud?.OverlayStrength ?? 0f, nearCloud?.BackdropStrength ?? 0f) * 100f:0}% · MODELED / NOT LIVE",
                    warningStyle);
            }

            if (GUI.Button(
                    new Rect(panel.xMax - 114f * scale, panel.y + 43f * scale, 96f * scale, 27f * scale),
                    stormReplayMode ? "JAPAN" : "RESET"))
            {
                if (stormReplayMode)
                {
                    ShowOverview();
                }
                else
                {
                    ResetView();
                    nearCloud?.ResetFlight();
                }
            }

            float modeY = panel.yMax + 10f * scale;
            float modeGap = 10f * scale;
            float modeWidth = (panel.width - modeGap) * 0.5f;
            if (GUI.Button(
                    new Rect(panel.x, modeY, modeWidth, 54f * scale),
                    overviewMode ? "OVERVIEW  ●" : "OVERVIEW"))
            {
                ShowOverview();
            }
            if (GUI.Button(
                    new Rect(panel.x + modeWidth + modeGap, modeY, modeWidth, 54f * scale),
                    automaticShowcase ? "CLOUD FLIGHT  ●" : "CLOUD FLIGHT"))
            {
                StartCloudFlight();
            }

            float controlSize = 54f * scale;
            float controlGap = 8f * scale;
            float controlY = safe.yMax - 104f * scale;
            float controlX = safe.xMax - controlSize * 6f - controlGap * 5f - 14f * scale;
            if (GUI.Button(new Rect(controlX, controlY, controlSize, controlSize), "H−"))
            {
                heading = NormalizeHeading(heading - 8.0);
                automaticShowcase = false;
                overviewMode = false;
            }
            if (GUI.Button(
                    new Rect(controlX + (controlSize + controlGap), controlY, controlSize, controlSize),
                    "H+"))
            {
                heading = NormalizeHeading(heading + 8.0);
                automaticShowcase = false;
                overviewMode = false;
            }
            if (GUI.Button(
                    new Rect(controlX + (controlSize + controlGap) * 2f, controlY, controlSize, controlSize),
                    "P−"))
            {
                pitch = System.Math.Max(MinimumPitch, pitch - 4.0);
                automaticShowcase = false;
                overviewMode = false;
            }
            if (GUI.Button(
                    new Rect(controlX + (controlSize + controlGap) * 3f, controlY, controlSize, controlSize),
                    "P+"))
            {
                pitch = System.Math.Min(MaximumPitch, pitch + 4.0);
                automaticShowcase = false;
                overviewMode = false;
            }
            if (GUI.Button(
                    new Rect(controlX + (controlSize + controlGap) * 4f, controlY, controlSize, controlSize),
                    "−"))
            {
                altitude = System.Math.Clamp(altitude * 1.28, 2_000.0, MaximumAltitude);
                automaticShowcase = false;
                overviewMode = false;
            }
            if (GUI.Button(
                    new Rect(controlX + (controlSize + controlGap) * 5f, controlY, controlSize, controlSize),
                    "+"))
            {
                altitude = System.Math.Clamp(altitude / 1.28, 2_000.0, MaximumAltitude);
                automaticShowcase = false;
                overviewMode = false;
            }

            GUI.Label(
                new Rect(safe.x + 12f * scale, safe.yMax - 72f * scale, safe.width * 0.62f, 30f * scale),
                $"{CurrentRegionLabel()} {latitude:0.0}N {longitude:0.0}E · IMAGE {imageryViewStatus} · TERRAIN {elevationViewStatus}",
                attributionStyle);

            // Persistent center marker: the coordinate shown above is the
            // point beneath this reticle, so manual pan/tilt never becomes an
            // anonymous view with no geographic reference.
            Color reticleColor = GUI.color;
            GUI.color = new Color(0.25f, 0.92f, 1f, 0.92f);
            float centerX = safe.x + safe.width * 0.5f;
            float centerY = safe.y + safe.height * 0.5f;
            GUI.DrawTexture(
                new Rect(centerX - 12f * scale, centerY - 1f * scale, 24f * scale, 2f * scale),
                Texture2D.whiteTexture);
            GUI.DrawTexture(
                new Rect(centerX - 1f * scale, centerY - 12f * scale, 2f * scale, 24f * scale),
                Texture2D.whiteTexture);
            GUI.color = reticleColor;

            GUI.Label(
                new Rect(safe.x + 10f, safe.yMax - 34f * scale, safe.width - 20f, 28f * scale),
                attribution,
                attributionStyle);
        }

        private void EnsureStyles()
        {
            if (titleStyle != null)
            {
                return;
            }

            titleStyle = new GUIStyle(GUI.skin.label)
            {
                fontSize = Mathf.Clamp(Screen.width / 30, 18, 34),
                fontStyle = FontStyle.Bold,
                alignment = TextAnchor.MiddleLeft
            };
            titleStyle.normal.textColor = Color.white;

            statusStyle = new GUIStyle(GUI.skin.label)
            {
                fontSize = Mathf.Clamp(Screen.width / 42, 14, 25),
                alignment = TextAnchor.MiddleLeft
            };
            statusStyle.normal.textColor = new Color(0.58f, 0.84f, 1f);

            warningStyle = new GUIStyle(GUI.skin.label)
            {
                fontSize = Mathf.Clamp(Screen.width / 43, 14, 24),
                fontStyle = FontStyle.Bold,
                alignment = TextAnchor.MiddleLeft
            };
            warningStyle.normal.textColor = new Color(1f, 0.62f, 0.12f);

            attributionStyle = new GUIStyle(GUI.skin.label)
            {
                fontSize = Mathf.Clamp(Screen.width / 58, 11, 20),
                alignment = TextAnchor.MiddleRight,
                clipping = TextClipping.Clip
            };
            attributionStyle.normal.textColor = Color.white;
        }
    }

    internal static class ArcGISLocationBootstrap
    {
        private static readonly FieldInfo InitializedField =
            typeof(ArcGISLocationComponent).GetField(
                "isInitialized",
                BindingFlags.Instance | BindingFlags.NonPublic);

        public static void PrepareFirstGeographicPush(ArcGISLocationComponent component)
        {
            // ArcGIS Location normally serializes this flag together with a
            // valid HPTransform.  Our scene is generated by code, so the first
            // enable must push the serialized WGS84 point instead of pulling
            // the HPTransform's initial zero quaternion (which becomes NaN).
            InitializedField?.SetValue(component, true);
        }
    }
}
