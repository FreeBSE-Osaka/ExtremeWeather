using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using Esri.ArcGISMapsSDK.Components;
using Esri.ArcGISMapsSDK.Utils.GeoCoord;
using Esri.GameEngine.Geometry;
using UnityEngine;
using UnityEngine.Networking;

namespace ExtremeWeather.UnityPoC
{
    [DisallowMultipleComponent]
    public sealed class HimawariLiveCloudLayer : MonoBehaviour
    {
        private const string TargetTimesURL =
            "https://www.jma.go.jp/bosai/himawari/data/satimg/targetTimes_fd.json";
        private const string ImageBaseURL =
            "https://www.jma.go.jp/bosai/himawari/data/Fd_disk/";
        private const string CacheFileName = "latest_himawari_ir.png";

        private const double LongitudeMinimum = 118.0;
        private const double LongitudeMaximum = 156.0;
        private const double LatitudeMinimum = 18.0;
        private const double LatitudeMaximum = 52.0;
        private const double CenterLongitude = 137.0;
        private const double CenterLatitude = 35.0;
        private const double BaseAltitude = 1_800.0;
        private const double EarthRadius = 6_371_000.0;
        // The regional layer is the satellite-scale cloud top, not the close
        // flight volume. Keep its relief restrained so overview still reads as
        // a map; the fullscreen raymarch supplies tall convective structure.
        private const double MaximumCloudDepth = 9_600.0;
        private const int SignalWidth = 256;
        private const int SignalHeight = 224;
        private const int MeshColumns = 144;
        private const int MeshRows = 128;
        // Geographic bounds of the supplied 10/03 17:00 visible satellite
        // reference. They are anchored from Taiwan, Korea and Japan coastlines
        // in the image; only its cloud brightness is used at runtime.
        private const double ReferenceLongitudeMinimum = 105.0;
        private const double ReferenceLongitudeMaximum = 159.0;
        private const double ReferenceLatitudeMinimum = 11.0;
        private const double ReferenceLatitudeMaximum = 55.0;
        // Coastline calibration against Kyushu, Shikoku and Honshu in the
        // supplied frame. The initial broad bounds placed the frontal cloud
        // band about 4-5 degrees south of the islands.
        private const double ReferenceLatitudeShiftNorth = 4.5;

        [SerializeField] private MeshFilter meshFilter;
        [SerializeField] private MeshRenderer meshRenderer;
        [SerializeField] private ArcGISLocationComponent locationComponent;
        [SerializeField] private Material cloudMaterial;
        [SerializeField] private Texture2D historicalStormReference;

        private Mesh cloudMesh;
        private float[] cloudSignal;
        private float[] liveCloudSignal;
        private Texture2D signalTexture;
        private string liveStatusText = "ひまわり観測を準備中";
        private bool historicalReconstructionRequested;

        public string StatusText { get; private set; } = "ひまわり観測を準備中";
        public bool HasObservation { get; private set; }
        public double FocusLongitude { get; private set; } = 141.4;
        public double FocusLatitude { get; private set; } = 39.2;
        public float FocusStrength { get; private set; } = 0.75f;

        public void SetWideAreaVisible(bool visible)
        {
            if (meshRenderer != null && meshRenderer.enabled != visible)
            {
                meshRenderer.enabled = visible;
            }
        }

        public void SetWideAreaOpacity(float opacity)
        {
            if (cloudMaterial != null)
            {
                cloudMaterial.SetFloat("_Opacity", Mathf.Clamp01(opacity));
            }
            SetWideAreaVisible(opacity > 0.015f);
        }

        public void SetHistoricalReconstruction(bool enabled)
        {
            historicalReconstructionRequested = enabled;
            if (cloudSignal == null || cloudMaterial == null)
            {
                return;
            }

            if (enabled)
            {
                ApplyHistoricalReconstruction();
                return;
            }

            if (liveCloudSignal != null)
            {
                ApplySignal(liveCloudSignal, liveStatusText, true, true);
            }
            else
            {
                cloudSignal = new float[SignalWidth * SignalHeight];
                HasObservation = false;
                StatusText = "ひまわり観測を準備中";
                RebuildMesh(cloudSignal);
                StartCoroutine(FetchLatestObservation());
            }
        }

        [Serializable]
        private sealed class HimawariTarget
        {
            public string basetime;
            public string validtime;
        }

        [Serializable]
        private sealed class HimawariTargetEnvelope
        {
            public HimawariTarget[] items;
        }

        public void Configure(
            MeshFilter configuredMeshFilter,
            MeshRenderer configuredMeshRenderer,
            ArcGISLocationComponent configuredLocation,
            Material configuredMaterial,
            Texture2D configuredHistoricalStormReference)
        {
            meshFilter = configuredMeshFilter;
            meshRenderer = configuredMeshRenderer;
            locationComponent = configuredLocation;
            cloudMaterial = configuredMaterial;
            historicalStormReference = configuredHistoricalStormReference;
        }

        private IEnumerator Start()
        {
            if (meshFilter == null || meshRenderer == null ||
                locationComponent == null || cloudMaterial == null)
            {
                Debug.LogError("The Himawari cloud layer is missing a required component.");
                StatusText = "ひまわり雲レイヤー構成エラー";
                enabled = false;
                yield break;
            }

            cloudSignal = new float[SignalWidth * SignalHeight];
            if (historicalReconstructionRequested)
            {
                ApplyHistoricalReconstruction();
            }
            else
            {
                RebuildMesh(cloudSignal);
            }
            yield return FetchLatestObservation();
        }

        public void ActivateGeolocation()
        {
            if (locationComponent == null)
            {
                return;
            }

            locationComponent.enabled = false;
            locationComponent.Position = new ArcGISPoint(
                CenterLongitude,
                CenterLatitude,
                BaseAltitude,
                ArcGISSpatialReference.WGS84());
            locationComponent.Rotation = new ArcGISRotation(0.0, 0.0, 0.0);
            ArcGISLocationBootstrap.PrepareFirstGeographicPush(locationComponent);
            locationComponent.enabled = true;
        }

        private IEnumerator FetchLatestObservation()
        {
            StatusText = "気象庁ひまわり・最新時刻を取得中";
            string targetURL = TargetTimesURL + "?_=" + DateTimeOffset.UtcNow.ToUnixTimeSeconds() / 60;
            using UnityWebRequest targetRequest = UnityWebRequest.Get(targetURL);
            targetRequest.timeout = 15;
            targetRequest.SetRequestHeader("Cache-Control", "no-cache");
            targetRequest.SetRequestHeader("User-Agent", "ExtremeWeather-iOS/0.1");
            yield return targetRequest.SendWebRequest();

            if (targetRequest.result != UnityWebRequest.Result.Success)
            {
                Debug.LogWarning("Himawari target time request failed: " + targetRequest.error);
                yield return LoadCachedObservation("キャッシュ");
                yield break;
            }

            HimawariTarget latest = null;
            try
            {
                string wrappedJSON = "{\"items\":" + targetRequest.downloadHandler.text + "}";
                HimawariTargetEnvelope envelope = JsonUtility.FromJson<HimawariTargetEnvelope>(wrappedJSON);
                if (envelope?.items == null || envelope.items.Length == 0)
                {
                    throw new InvalidDataException("The Himawari target-time list is empty.");
                }
                latest = envelope.items[envelope.items.Length - 1];
            }
            catch (Exception error)
            {
                Debug.LogWarning("Himawari target time decode failed: " + error.Message);
            }

            if (latest == null)
            {
                yield return LoadCachedObservation("キャッシュ");
                yield break;
            }

            string imageTime = latest.basetime.Length > 2
                ? latest.basetime.Substring(0, latest.basetime.Length - 2)
                : latest.basetime;
            string imageURL = ImageBaseURL + "sat_ir_" + imageTime + ".png";
            StatusText = "気象庁ひまわり赤外画像を取得中";

            using UnityWebRequest imageRequest = UnityWebRequest.Get(imageURL);
            imageRequest.timeout = 25;
            imageRequest.SetRequestHeader("User-Agent", "ExtremeWeather-iOS/0.1");
            yield return imageRequest.SendWebRequest();

            if (imageRequest.result != UnityWebRequest.Result.Success ||
                imageRequest.downloadHandler.data == null ||
                imageRequest.downloadHandler.data.Length == 0)
            {
                Debug.LogWarning("Himawari image request failed: " + imageRequest.error);
                yield return LoadCachedObservation("キャッシュ");
                yield break;
            }

            byte[] bytes = imageRequest.downloadHandler.data;
            try
            {
                File.WriteAllBytes(Path.Combine(Application.persistentDataPath, CacheFileName), bytes);
            }
            catch (Exception error)
            {
                Debug.LogWarning("Could not cache the Himawari image: " + error.Message);
            }

            yield return DecodeAndApply(bytes, FormatObservationTime(latest.validtime));
        }

        private IEnumerator LoadCachedObservation(string sourceLabel)
        {
            string path = Path.Combine(Application.persistentDataPath, CacheFileName);
            if (!File.Exists(path))
            {
                StatusText = "ひまわり画像を取得できませんでした";
                yield break;
            }

            byte[] bytes;
            try
            {
                bytes = File.ReadAllBytes(path);
            }
            catch (Exception error)
            {
                Debug.LogWarning("Could not read the Himawari cache: " + error.Message);
                StatusText = "ひまわりキャッシュ読込エラー";
                yield break;
            }

            yield return DecodeAndApply(bytes, sourceLabel);
        }

        private IEnumerator DecodeAndApply(byte[] bytes, string timeLabel)
        {
            StatusText = "ひまわり雲頂を解析中";
            Texture2D source = new Texture2D(2, 2, TextureFormat.RGBA32, false, false);
            if (!source.LoadImage(bytes, false))
            {
                Destroy(source);
                StatusText = "ひまわり画像の展開に失敗";
                yield break;
            }

            yield return null;
            liveCloudSignal = DecodeRegionalSignal(source);
            Destroy(source);
            liveStatusText = "HIMAWARI-9 IR " + timeLabel + " LIVE";
            if (!historicalReconstructionRequested)
            {
                ApplySignal(liveCloudSignal, liveStatusText, true, true);
            }
        }

        private void ApplyHistoricalReconstruction()
        {
            float[] modeledSignal = CreateHistoricalReconstructionSignal();
            float[] historicalSignal = historicalStormReference == null
                ? modeledSignal
                : CreateHistoricalSatelliteCompositeSignal(
                    historicalStormReference,
                    modeledSignal);
            FocusLongitude = 125.3;
            FocusLatitude = 19.2;
            FocusStrength = 1f;
            ApplySignal(
                historicalSignal,
                historicalStormReference == null
                    ? "HISTORICAL RECONSTRUCTION · TYPHOON + FRONT"
                    : "SATELLITE-DERIVED STORM · TYPHOON + FRONT + RAIN",
                true,
                false);
            cloudMaterial.SetFloat("_Opacity", 0.48f);
        }

        private static float[] CreateHistoricalSatelliteCompositeSignal(
            Texture2D reference,
            float[] modeledSignal)
        {
            Color32[] pixels;
            try
            {
                pixels = reference.GetPixels32();
            }
            catch (Exception error)
            {
                Debug.LogWarning(
                    "Historical storm reference is not readable; using modeled fallback: " +
                    error.Message);
                return modeledSignal;
            }

            float[] extracted = new float[SignalWidth * SignalHeight];
            float[] scratch = new float[25];
            for (int row = 0; row < SignalHeight; row++)
            {
                double latitude = Mathd.Lerp(
                    LatitudeMinimum,
                    LatitudeMaximum,
                    row / (double)(SignalHeight - 1));
                double sourceVFromTop =
                    (ReferenceLatitudeMaximum -
                        (latitude - ReferenceLatitudeShiftNorth)) /
                    (ReferenceLatitudeMaximum - ReferenceLatitudeMinimum);
                int sourceYFromTop = Mathf.RoundToInt(
                    Mathf.Clamp01((float)sourceVFromTop) * (reference.height - 1));

                for (int column = 0; column < SignalWidth; column++)
                {
                    double longitude = Mathd.Lerp(
                        LongitudeMinimum,
                        LongitudeMaximum,
                        column / (double)(SignalWidth - 1));
                    double sourceU =
                        (longitude - ReferenceLongitudeMinimum) /
                        (ReferenceLongitudeMaximum - ReferenceLongitudeMinimum);
                    int sourceX = Mathf.RoundToInt(
                        Mathf.Clamp01((float)sourceU) * (reference.width - 1));
                    float cloud = SampleVisibleCloudWhiteness(
                        pixels,
                        reference.width,
                        reference.height,
                        sourceX,
                        sourceYFromTop,
                        scratch);
                    float satelliteShape = Mathf.Pow(
                        SmoothStep(0.30f, 0.82f, cloud),
                        0.86f);
                    int index = row * SignalWidth + column;
                    // The satellite-derived silhouette is authoritative. A
                    // restrained modeled component preserves vertical relief
                    // where JPEG contrast is weak without replacing the eye
                    // and frontal cloud band from the supplied observation.
                    extracted[index] = Mathf.Clamp01(Mathf.Max(
                        satelliteShape,
                        modeledSignal[index] * 0.24f));
                }
            }
            return SmoothSignal(extracted);
        }

        private static float SampleVisibleCloudWhiteness(
            Color32[] pixels,
            int width,
            int height,
            int sourceX,
            int sourceYFromTop,
            float[] samples)
        {
            int count = 0;
            for (int deltaY = -2; deltaY <= 2; deltaY++)
            {
                for (int deltaX = -2; deltaX <= 2; deltaX++)
                {
                    int x = Mathf.Clamp(sourceX + deltaX, 0, width - 1);
                    int yFromTop = Mathf.Clamp(sourceYFromTop + deltaY, 0, height - 1);
                    int y = height - 1 - yFromTop;
                    Color32 color = pixels[y * width + x];
                    float red = color.r / 255f;
                    float green = color.g / 255f;
                    float blue = color.b / 255f;
                    float minimum = Mathf.Min(red, Mathf.Min(green, blue));
                    float maximum = Mathf.Max(red, Mathf.Max(green, blue));
                    float saturation = maximum - minimum;
                    // Clouds are bright and near-neutral. Ocean, forest and
                    // bare land retain much stronger chroma in this visible
                    // composite, so subtracting saturation isolates cloud.
                    samples[count++] = Mathf.Clamp01(minimum - saturation * 0.72f);
                }
            }
            Array.Sort(samples, 0, count);
            return samples[count / 2];
        }

        private void ApplySignal(
            float[] signal,
            string status,
            bool hasObservation,
            bool updatesFocus)
        {
            cloudSignal = signal;
            if (updatesFocus)
            {
                UpdateFocus(signal);
            }

            if (signalTexture != null)
            {
                Destroy(signalTexture);
            }
            signalTexture = CreateSignalTexture(signal);
            cloudMaterial.SetTexture("_CloudMap", signalTexture);
            cloudMaterial.SetFloat("_Opacity", 0.72f);
            RebuildMesh(signal);
            HasObservation = hasObservation;
            StatusText = status;
        }

        private static float[] CreateHistoricalReconstructionSignal()
        {
            float[] signal = new float[SignalWidth * SignalHeight];
            const double typhoonLongitude = 132.2;
            const double typhoonLatitude = 24.3;
            double longitudeScale = Math.Cos(typhoonLatitude * Math.PI / 180.0) * 111.0;

            for (int row = 0; row < SignalHeight; row++)
            {
                double latitude = Mathd.Lerp(
                    LatitudeMinimum,
                    LatitudeMaximum,
                    row / (double)(SignalHeight - 1));
                for (int column = 0; column < SignalWidth; column++)
                {
                    double longitude = Mathd.Lerp(
                        LongitudeMinimum,
                        LongitudeMaximum,
                        column / (double)(SignalWidth - 1));

                    double dx = (longitude - typhoonLongitude) * longitudeScale;
                    double dy = (latitude - typhoonLatitude) * 111.0;
                    double radius = Math.Sqrt(dx * dx + dy * dy);
                    double angle = Math.Atan2(dy, dx);
                    double eyewall = Gaussian(radius, 92.0, 44.0) * 1.18;
                    double centralDenseOvercast = Gaussian(radius, 205.0, 155.0) * 0.74;
                    double spiralWave = Math.Max(
                        0.0,
                        Math.Sin(angle * 3.2 - radius / 72.0 + 0.8));
                    double spiralBands = Gaussian(radius, 315.0, 265.0)
                        * (0.18 + Math.Pow(spiralWave, 1.7) * 0.72);
                    double eyeOpening = SmoothStep(34.0, 66.0, radius);
                    double typhoon = Math.Max(
                        eyewall,
                        Math.Max(centralDenseOvercast, spiralBands)) * eyeOpening;

                    double frontLatitude = 29.0 + (longitude - 127.0) * 0.47;
                    double frontDistance = Math.Abs(latitude - frontLatitude);
                    double alongFront = SmoothStep(126.0, 130.0, longitude)
                        * (1.0 - SmoothStep(149.0, 154.0, longitude));
                    double frontCells = 0.56
                        + 0.25 * Math.Sin(longitude * 2.45 + latitude * 0.91)
                        + 0.19 * Math.Sin(longitude * 5.12 - latitude * 3.71);
                    double front = Math.Exp(-Math.Pow(frontDistance / 1.26, 2.0))
                        * alongFront
                        * Math.Max(0.12, frontCells)
                        * 1.24;

                    double lowDx = (longitude - 146.0) * 86.0;
                    double lowDy = (latitude - 39.2) * 111.0;
                    double lowRadius = Math.Sqrt(lowDx * lowDx + lowDy * lowDy);
                    double lowShield = Gaussian(lowRadius, 165.0, 235.0) * 0.69;
                    double texture = 0.74
                        + 0.20 * Math.Sin(longitude * 3.17 + latitude * 2.11)
                        + 0.14 * Math.Sin(longitude * 7.31 - latitude * 4.47);
                    double reconstructed = Math.Max(
                        typhoon,
                        Math.Max(front, lowShield)) * Math.Max(0.42, texture);
                    signal[row * SignalWidth + column] = (float)Math.Clamp(
                        Math.Pow(Math.Max(reconstructed, 0.0), 0.88),
                        0.0,
                        1.0);
                }
            }

            return SmoothSignal(signal);
        }

        private static double Gaussian(double value, double center, double width)
        {
            double normalized = (value - center) / Math.Max(width, 0.0001);
            return Math.Exp(-normalized * normalized);
        }

        private static double SmoothStep(double edge0, double edge1, double value)
        {
            double amount = Math.Clamp((value - edge0) / Math.Max(edge1 - edge0, 0.0001), 0.0, 1.0);
            return amount * amount * (3.0 - 2.0 * amount);
        }

        private void UpdateFocus(float[] signal)
        {
            float bestScore = 0f;
            int bestColumn = Mathf.RoundToInt(
                (float)((141.4 - LongitudeMinimum) /
                    (LongitudeMaximum - LongitudeMinimum) * (SignalWidth - 1)));
            int bestRow = Mathf.RoundToInt(
                (float)((39.2 - LatitudeMinimum) /
                    (LatitudeMaximum - LatitudeMinimum) * (SignalHeight - 1)));

            for (int row = 0; row < SignalHeight; row += 3)
            {
                double latitude = Mathd.Lerp(
                    LatitudeMinimum,
                    LatitudeMaximum,
                    row / (double)(SignalHeight - 1));
                if (latitude < 24.0 || latitude > 49.0)
                {
                    continue;
                }

                for (int column = 0; column < SignalWidth; column += 3)
                {
                    double longitude = Mathd.Lerp(
                        LongitudeMinimum,
                        LongitudeMaximum,
                        column / (double)(SignalWidth - 1));
                    if (longitude < 130.0 || longitude > 151.5)
                    {
                        continue;
                    }

                    float neighborhood = 0f;
                    int count = 0;
                    for (int y = Mathf.Max(0, row - 5); y <= Mathf.Min(SignalHeight - 1, row + 5); y += 2)
                    {
                        for (int x = Mathf.Max(0, column - 5); x <= Mathf.Min(SignalWidth - 1, column + 5); x += 2)
                        {
                            neighborhood += signal[y * SignalWidth + x];
                            count++;
                        }
                    }
                    float center = signal[row * SignalWidth + column];
                    float score = neighborhood / Mathf.Max(count, 1) * 0.78f + center * 0.22f;
                    if (score > bestScore)
                    {
                        bestScore = score;
                        bestColumn = column;
                        bestRow = row;
                    }
                }
            }

            FocusLongitude = Mathd.Lerp(
                LongitudeMinimum,
                LongitudeMaximum,
                bestColumn / (double)(SignalWidth - 1));
            FocusLatitude = Mathd.Lerp(
                LatitudeMinimum,
                LatitudeMaximum,
                bestRow / (double)(SignalHeight - 1));
            FocusStrength = Mathf.Clamp01(Mathf.Max(
                signal[bestRow * SignalWidth + bestColumn],
                bestScore));
        }

        public float SampleCloudAmount(double longitude, double latitude)
        {
            float u = (float)((longitude - LongitudeMinimum) /
                (LongitudeMaximum - LongitudeMinimum));
            float v = (float)((latitude - LatitudeMinimum) /
                (LatitudeMaximum - LatitudeMinimum));
            if (u < 0f || u > 1f || v < 0f || v > 1f)
            {
                return 0f;
            }
            return SampleSignal(cloudSignal, u, v);
        }

        private static float[] DecodeRegionalSignal(Texture2D source)
        {
            Color32[] pixels = source.GetPixels32();
            float[] raw = new float[SignalWidth * SignalHeight];
            float[] luminanceScratch = new float[25];

            for (int row = 0; row < SignalHeight; row++)
            {
                double latitude = LatitudeMinimum +
                    (LatitudeMaximum - LatitudeMinimum) * row / (SignalHeight - 1.0);
                for (int column = 0; column < SignalWidth; column++)
                {
                    double longitude = LongitudeMinimum +
                        (LongitudeMaximum - LongitudeMinimum) * column / (SignalWidth - 1.0);
                    if (!TryProjectFullDisk(
                            latitude,
                            longitude,
                            source.width,
                            source.height,
                            out int sourceX,
                            out int sourceY))
                    {
                        continue;
                    }

                    float luminance = SampleLuminance(
                        pixels,
                        source.width,
                        source.height,
                        sourceX,
                        sourceY,
                        luminanceScratch);
                    raw[row * SignalWidth + column] = luminance;
                }
            }

            float[] normalized = new float[raw.Length];
            for (int index = 0; index < raw.Length; index++)
            {
                if (raw[index] <= 0f)
                {
                    continue;
                }

                // The JMA full-disk IR image already has a stable physical
                // meaning: bright pixels are colder cloud tops.  Per-frame
                // percentile stretching made a clear summer Japan look fully
                // overcast because every frame was forced to contain a white
                // maximum.  Keep an absolute brightness scale instead.
                float coldCloud = SmoothStep(0.20f, 0.70f, raw[index]);
                float shaped = Mathf.Pow(coldCloud, 1.08f);
                normalized[index] = shaped < 0.04f ? 0f : shaped;
            }

            return SmoothSignal(normalized);
        }

        private static float SampleLuminance(
            Color32[] pixels,
            int width,
            int height,
            int sourceX,
            int sourceYFromTop,
            float[] samples)
        {
            int count = 0;
            for (int deltaY = -2; deltaY <= 2; deltaY++)
            {
                for (int deltaX = -2; deltaX <= 2; deltaX++)
                {
                    int x = Mathf.Clamp(sourceX + deltaX, 0, width - 1);
                    int yFromTop = Mathf.Clamp(sourceYFromTop + deltaY, 0, height - 1);
                    int y = height - 1 - yFromTop;
                    Color32 color = pixels[y * width + x];
                    samples[count++] =
                        (0.2126f * color.r + 0.7152f * color.g + 0.0722f * color.b) / 255f;
                }
            }
            Array.Sort(samples, 0, count);
            // Coastlines and latitude/longitude grids are one-pixel white
            // strokes in the public PNG.  A local median rejects those strokes
            // while retaining genuinely broad cold cloud shields.
            return samples[count / 2];
        }

        private static bool TryProjectFullDisk(
            double latitude,
            double longitude,
            int imageWidth,
            int imageHeight,
            out int x,
            out int y)
        {
            const double equatorialRadius = 6_378.137;
            const double polarRadius = 6_356.7523;
            const double satelliteRadius = 42_164.0;
            double degreesToRadians = Math.PI / 180.0;
            double subSatelliteLongitude = 140.7 * degreesToRadians;
            double latitudeRadians = latitude * degreesToRadians;
            double longitudeRadians = longitude * degreesToRadians - subSatelliteLongitude;
            double radiusRatioSquared = Math.Pow(polarRadius / equatorialRadius, 2.0);
            double geocentricLatitude = Math.Atan(radiusRatioSquared * Math.Tan(latitudeRadians));
            double earthRadius = polarRadius / Math.Sqrt(
                1.0 - (1.0 - radiusRatioSquared) * Math.Pow(Math.Cos(geocentricLatitude), 2.0));
            double sx = satelliteRadius - earthRadius * Math.Cos(geocentricLatitude) * Math.Cos(longitudeRadians);
            double sy = -earthRadius * Math.Cos(geocentricLatitude) * Math.Sin(longitudeRadians);
            double sz = earthRadius * Math.Sin(geocentricLatitude);
            if (sx <= 0.0)
            {
                x = 0;
                y = 0;
                return false;
            }

            double xAngle = Math.Atan(sy / sx);
            double yAngle = Math.Atan(sz / Math.Sqrt(sx * sx + sy * sy));
            double maxAngle = Math.Asin(equatorialRadius / satelliteRadius);
            double diskSide = Math.Min(imageWidth, imageHeight);
            double diskRadius = diskSide * 0.5;
            double projectedX = imageWidth * 0.5 - xAngle / maxAngle * diskRadius;
            double projectedY = diskSide * 0.5 - yAngle / maxAngle * diskRadius;
            if (!double.IsFinite(projectedX) || !double.IsFinite(projectedY) ||
                projectedX < 0.0 || projectedY < 0.0 ||
                projectedX >= imageWidth || projectedY >= imageHeight)
            {
                x = 0;
                y = 0;
                return false;
            }

            x = Mathf.RoundToInt((float)projectedX);
            y = Mathf.RoundToInt((float)projectedY);
            return true;
        }

        private static float[] SmoothSignal(float[] values)
        {
            float[] output = new float[values.Length];
            for (int row = 0; row < SignalHeight; row++)
            {
                for (int column = 0; column < SignalWidth; column++)
                {
                    float weighted = 0f;
                    float weight = 0f;
                    for (int y = Mathf.Max(row - 1, 0); y <= Mathf.Min(row + 1, SignalHeight - 1); y++)
                    {
                        for (int x = Mathf.Max(column - 1, 0); x <= Mathf.Min(column + 1, SignalWidth - 1); x++)
                        {
                            float sampleWeight = x == column && y == row ? 4f : 1f;
                            weighted += values[y * SignalWidth + x] * sampleWeight;
                            weight += sampleWeight;
                        }
                    }
                    output[row * SignalWidth + column] = weighted / Mathf.Max(weight, 1f);
                }
            }
            return output;
        }

        private static Texture2D CreateSignalTexture(float[] signal)
        {
            Texture2D texture = new Texture2D(
                SignalWidth,
                SignalHeight,
                TextureFormat.RGBA32,
                true,
                false)
            {
                name = "Himawari Live Cloud Signal",
                filterMode = FilterMode.Bilinear,
                wrapMode = TextureWrapMode.Clamp,
                anisoLevel = 2
            };
            Color32[] colors = new Color32[signal.Length];
            for (int index = 0; index < signal.Length; index++)
            {
                float value = Mathf.Clamp01(signal[index]);
                byte intensity = (byte)Mathf.RoundToInt(Mathf.Lerp(150f, 255f, value));
                byte alpha = (byte)Mathf.RoundToInt(SmoothStep(0.07f, 0.55f, value) * 255f);
                colors[index] = new Color32(intensity, intensity, intensity, alpha);
            }
            texture.SetPixels32(colors);
            texture.Apply(true, true);
            return texture;
        }

        private void RebuildMesh(float[] signal)
        {
            int vertexColumns = MeshColumns + 1;
            int vertexRows = MeshRows + 1;
            Vector3[] vertices = new Vector3[vertexColumns * vertexRows];
            Vector3[] baseVertices = new Vector3[vertices.Length];
            Vector2[] uv = new Vector2[vertices.Length];
            float[] vertexSignal = new float[vertices.Length];
            int[] triangles = new int[MeshColumns * MeshRows * 6];

            double centerLatitudeRadians = CenterLatitude * Math.PI / 180.0;
            double centerLongitudeRadians = CenterLongitude * Math.PI / 180.0;
            Vector3d center = ECEF(
                centerLatitudeRadians,
                centerLongitudeRadians,
                EarthRadius + BaseAltitude);
            Vector3d east = new Vector3d(
                -Math.Sin(centerLongitudeRadians),
                Math.Cos(centerLongitudeRadians),
                0.0);
            Vector3d north = new Vector3d(
                -Math.Sin(centerLatitudeRadians) * Math.Cos(centerLongitudeRadians),
                -Math.Sin(centerLatitudeRadians) * Math.Sin(centerLongitudeRadians),
                Math.Cos(centerLatitudeRadians));
            Vector3d up = new Vector3d(
                Math.Cos(centerLatitudeRadians) * Math.Cos(centerLongitudeRadians),
                Math.Cos(centerLatitudeRadians) * Math.Sin(centerLongitudeRadians),
                Math.Sin(centerLatitudeRadians));

            for (int row = 0; row < vertexRows; row++)
            {
                float v = row / (float)MeshRows;
                double latitude = Mathd.Lerp(LatitudeMinimum, LatitudeMaximum, v);
                double latitudeRadians = latitude * Math.PI / 180.0;
                for (int column = 0; column < vertexColumns; column++)
                {
                    float u = column / (float)MeshColumns;
                    double longitude = Mathd.Lerp(LongitudeMinimum, LongitudeMaximum, u);
                    double longitudeRadians = longitude * Math.PI / 180.0;
                    float cloudAmount = SampleSignal(signal, u, v);
                    vertexSignal[row * vertexColumns + column] = cloudAmount;
                    double reliefNoise =
                        (Math.Sin(longitudeRadians * 31.0 + latitudeRadians * 17.0) * 0.5 + 0.5) *
                        cloudAmount * 380.0;
                    double cloudHeight = Math.Pow(cloudAmount, 1.65) * MaximumCloudDepth + reliefNoise;
                    Vector3d point = ECEF(
                        latitudeRadians,
                        longitudeRadians,
                        EarthRadius + BaseAltitude + cloudHeight);
                    Vector3d delta = point - center;
                    int index = row * vertexColumns + column;
                    vertices[index] = new Vector3(
                        (float)Vector3d.Dot(delta, east),
                        (float)Vector3d.Dot(delta, up),
                        (float)Vector3d.Dot(delta, north));
                    Vector3d basePoint = ECEF(
                        latitudeRadians,
                        longitudeRadians,
                        EarthRadius + BaseAltitude + 240.0);
                    Vector3d baseDelta = basePoint - center;
                    baseVertices[index] = new Vector3(
                        (float)Vector3d.Dot(baseDelta, east),
                        (float)Vector3d.Dot(baseDelta, up),
                        (float)Vector3d.Dot(baseDelta, north));
                    uv[index] = new Vector2(u, v);
                }
            }

            int triangleIndex = 0;
            for (int row = 0; row < MeshRows; row++)
            {
                for (int column = 0; column < MeshColumns; column++)
                {
                    int lowerLeft = row * vertexColumns + column;
                    int lowerRight = lowerLeft + 1;
                    int upperLeft = lowerLeft + vertexColumns;
                    int upperRight = upperLeft + 1;
                    triangles[triangleIndex++] = lowerLeft;
                    triangles[triangleIndex++] = upperLeft;
                    triangles[triangleIndex++] = upperRight;
                    triangles[triangleIndex++] = lowerLeft;
                    triangles[triangleIndex++] = upperRight;
                    triangles[triangleIndex++] = lowerRight;
                }
            }

            // Give cloud shields real side thickness at their satellite-
            // derived boundary. The top grid carries cloud-top altitude;
            // these skirts connect it toward cloud base so an oblique camera
            // sees a deep convective body instead of a paper-thin sheet.
            List<Vector3> volumeVertices = new List<Vector3>(vertices);
            List<Vector2> volumeUV = new List<Vector2>(uv);
            List<int> volumeTriangles = new List<int>(triangles);
            const float cloudBoundary = 0.14f;
            for (int row = 0; row < MeshRows; row++)
            {
                for (int column = 0; column < MeshColumns; column++)
                {
                    if (CellSignal(vertexSignal, vertexColumns, row, column) < cloudBoundary)
                    {
                        continue;
                    }

                    int lowerLeft = row * vertexColumns + column;
                    int lowerRight = lowerLeft + 1;
                    int upperLeft = lowerLeft + vertexColumns;
                    int upperRight = upperLeft + 1;
                    if (CellSignal(vertexSignal, vertexColumns, row - 1, column) < cloudBoundary)
                    {
                        AppendBoundaryWall(volumeVertices, volumeUV, volumeTriangles,
                            vertices[lowerRight], vertices[lowerLeft],
                            baseVertices[lowerRight], baseVertices[lowerLeft],
                            uv[lowerRight], uv[lowerLeft]);
                    }
                    if (CellSignal(vertexSignal, vertexColumns, row + 1, column) < cloudBoundary)
                    {
                        AppendBoundaryWall(volumeVertices, volumeUV, volumeTriangles,
                            vertices[upperLeft], vertices[upperRight],
                            baseVertices[upperLeft], baseVertices[upperRight],
                            uv[upperLeft], uv[upperRight]);
                    }
                    if (CellSignal(vertexSignal, vertexColumns, row, column - 1) < cloudBoundary)
                    {
                        AppendBoundaryWall(volumeVertices, volumeUV, volumeTriangles,
                            vertices[lowerLeft], vertices[upperLeft],
                            baseVertices[lowerLeft], baseVertices[upperLeft],
                            uv[lowerLeft], uv[upperLeft]);
                    }
                    if (CellSignal(vertexSignal, vertexColumns, row, column + 1) < cloudBoundary)
                    {
                        AppendBoundaryWall(volumeVertices, volumeUV, volumeTriangles,
                            vertices[upperRight], vertices[lowerRight],
                            baseVertices[upperRight], baseVertices[lowerRight],
                            uv[upperRight], uv[lowerRight]);
                    }
                }
            }

            if (cloudMesh == null)
            {
                cloudMesh = new Mesh { name = "Himawari Live Curved Cloud Top" };
                cloudMesh.indexFormat = UnityEngine.Rendering.IndexFormat.UInt32;
            }
            else
            {
                cloudMesh.Clear();
            }
            cloudMesh.vertices = volumeVertices.ToArray();
            cloudMesh.uv = volumeUV.ToArray();
            cloudMesh.triangles = volumeTriangles.ToArray();
            cloudMesh.RecalculateNormals();
            cloudMesh.RecalculateBounds();
            meshFilter.sharedMesh = cloudMesh;
            meshRenderer.sharedMaterial = cloudMaterial;
        }

        private static float CellSignal(
            float[] vertexSignal,
            int vertexColumns,
            int row,
            int column)
        {
            if (row < 0 || row >= MeshRows || column < 0 || column >= MeshColumns)
            {
                return 0f;
            }
            int lowerLeft = row * vertexColumns + column;
            return (
                vertexSignal[lowerLeft]
                + vertexSignal[lowerLeft + 1]
                + vertexSignal[lowerLeft + vertexColumns]
                + vertexSignal[lowerLeft + vertexColumns + 1]) * 0.25f;
        }

        private static void AppendBoundaryWall(
            List<Vector3> vertices,
            List<Vector2> uv,
            List<int> triangles,
            Vector3 topA,
            Vector3 topB,
            Vector3 baseA,
            Vector3 baseB,
            Vector2 uvA,
            Vector2 uvB)
        {
            int start = vertices.Count;
            vertices.Add(topA);
            vertices.Add(topB);
            vertices.Add(baseA);
            vertices.Add(baseB);
            uv.Add(uvA);
            uv.Add(uvB);
            uv.Add(uvA);
            uv.Add(uvB);
            triangles.Add(start);
            triangles.Add(start + 1);
            triangles.Add(start + 2);
            triangles.Add(start + 1);
            triangles.Add(start + 3);
            triangles.Add(start + 2);
        }

        private static float SampleSignal(float[] signal, float u, float v)
        {
            if (signal == null || signal.Length != SignalWidth * SignalHeight)
            {
                return 0f;
            }

            float x = Mathf.Clamp01(u) * (SignalWidth - 1);
            float y = Mathf.Clamp01(v) * (SignalHeight - 1);
            int x0 = Mathf.FloorToInt(x);
            int y0 = Mathf.FloorToInt(y);
            int x1 = Mathf.Min(x0 + 1, SignalWidth - 1);
            int y1 = Mathf.Min(y0 + 1, SignalHeight - 1);
            float tx = x - x0;
            float ty = y - y0;
            float bottom = Mathf.Lerp(signal[y0 * SignalWidth + x0], signal[y0 * SignalWidth + x1], tx);
            float top = Mathf.Lerp(signal[y1 * SignalWidth + x0], signal[y1 * SignalWidth + x1], tx);
            return Mathf.Lerp(bottom, top, ty);
        }

        private static Vector3d ECEF(double latitude, double longitude, double radius)
        {
            double cosineLatitude = Math.Cos(latitude);
            return new Vector3d(
                radius * cosineLatitude * Math.Cos(longitude),
                radius * cosineLatitude * Math.Sin(longitude),
                radius * Math.Sin(latitude));
        }

        private static float SmoothStep(float edge0, float edge1, float value)
        {
            float amount = Mathf.Clamp01((value - edge0) / Mathf.Max(edge1 - edge0, 0.0001f));
            return amount * amount * (3f - 2f * amount);
        }

        private static string FormatObservationTime(string value)
        {
            if (DateTime.TryParseExact(
                    value,
                    "yyyyMMddHHmmss",
                    CultureInfo.InvariantCulture,
                    DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,
                    out DateTime utc))
            {
                return utc.AddHours(9).ToString("M/d HH:mm 'JST'", CultureInfo.InvariantCulture);
            }
            return value;
        }

        private readonly struct Vector3d
        {
            public readonly double X;
            public readonly double Y;
            public readonly double Z;

            public Vector3d(double x, double y, double z)
            {
                X = x;
                Y = y;
                Z = z;
            }

            public static Vector3d operator -(Vector3d left, Vector3d right) =>
                new Vector3d(left.X - right.X, left.Y - right.Y, left.Z - right.Z);

            public static double Dot(Vector3d left, Vector3d right) =>
                left.X * right.X + left.Y * right.Y + left.Z * right.Z;
        }

        private static class Mathd
        {
            public static double Lerp(double from, double to, double amount) =>
                from + (to - from) * amount;
        }
    }
}
