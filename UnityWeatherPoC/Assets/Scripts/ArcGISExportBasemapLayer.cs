using System;
using System.Collections;
using System.IO;
using Esri.ArcGISMapsSDK.Components;
using UnityEngine;
using UnityEngine.Networking;

namespace ExtremeWeather.UnityPoC
{
    [DisallowMultipleComponent]
    public sealed class ArcGISExportBasemapLayer : MonoBehaviour
    {
        private const double LongitudeMinimum = 90.0;
        private const double LongitudeMaximum = 180.0;
        private const double LatitudeMinimum = -10.0;
        private const double LatitudeMaximum = 80.0;
        private const float QuadDistance = 1.0f;
        private const string ExportURL =
            "https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/export" +
            "?bbox=90,-10,180,80&bboxSR=4326&imageSR=4326" +
            "&size=2048,2048&format=jpg&compressionQuality=86&f=image";

        [SerializeField] private MeshFilter meshFilter;
        [SerializeField] private MeshRenderer meshRenderer;
        [SerializeField] private ArcGISLocationComponent locationComponent;
        [SerializeField] private Material material;
        [SerializeField] private Camera overlayCamera;

        private Mesh surfaceMesh;
        private Texture2D imageryTexture;
        private ArcGISWeatherSceneController sceneController;

        public void Configure(
            MeshFilter configuredMeshFilter,
            MeshRenderer configuredMeshRenderer,
            ArcGISLocationComponent configuredLocation,
            Material configuredMaterial,
            Camera configuredOverlayCamera)
        {
            meshFilter = configuredMeshFilter;
            meshRenderer = configuredMeshRenderer;
            locationComponent = configuredLocation;
            material = configuredMaterial;
            overlayCamera = configuredOverlayCamera;
        }

        private IEnumerator Start()
        {
            ArcGISMapComponent mapComponent = GetComponentInParent<ArcGISMapComponent>();
            for (int frame = 0;
                 frame < 180 && (mapComponent == null || !mapComponent.HasSpatialReference());
                 frame++)
            {
                yield return null;
            }

            if (mapComponent == null || !mapComponent.HasSpatialReference() ||
                meshFilter == null || meshRenderer == null ||
                locationComponent == null || material == null ||
                overlayCamera == null)
            {
                Debug.LogWarning("ArcGIS second-pass camera could not initialize.");
                yield break;
            }

            sceneController = GetComponentInParent<ArcGISWeatherSceneController>();
            locationComponent.enabled = false;
            Destroy(locationComponent);
            locationComponent = null;
            yield return null;
            // Match the proven fullscreen weather quad exactly. Parenting the
            // terrain to the overlay camera itself lets ArcGIS' per-frame
            // camera reconfiguration drop this renderer during flight, even
            // though it remains visible in the static overview.
            Transform cameraParent = overlayCamera.transform.parent;
            transform.SetParent(
                cameraParent == null ? overlayCamera.transform : cameraParent,
                false);
            gameObject.layer = 30;
            BuildSurfaceMesh();
            UpdateScreenQuad();

            string cachePath = Path.Combine(
                Application.persistentDataPath,
                "arcgis-world-imagery-east-asia-v7.jpg");
            if (File.Exists(cachePath))
            {
                byte[] cachedBytes = File.ReadAllBytes(cachePath);
                Texture2D cachedTexture = new Texture2D(2, 2, TextureFormat.RGB24, true);
                if (cachedTexture.LoadImage(cachedBytes, true))
                {
                    ApplyTexture(cachedTexture, "cached");
                    yield break;
                }
                Destroy(cachedTexture);
            }

            using UnityWebRequest request = UnityWebRequest.Get(ExportURL);
            request.timeout = 30;
            request.SetRequestHeader("User-Agent", "ExtremeWeather-iOS/0.1");
            yield return request.SendWebRequest();
            if (request.result != UnityWebRequest.Result.Success)
            {
                Debug.LogWarning($"ArcGIS export basemap failed: {request.error}");
                yield break;
            }

            Texture2D downloaded = new Texture2D(2, 2, TextureFormat.RGB24, true);
            if (!downloaded.LoadImage(request.downloadHandler.data, true))
            {
                Destroy(downloaded);
                Debug.LogWarning("ArcGIS export basemap returned no texture.");
                yield break;
            }

            try
            {
                File.WriteAllBytes(cachePath, request.downloadHandler.data);
            }
            catch (Exception error)
            {
                Debug.LogWarning($"ArcGIS export basemap cache write failed: {error.Message}");
            }
            ApplyTexture(downloaded, "network");
        }

        private void ApplyTexture(Texture2D texture, string source)
        {
            imageryTexture = texture;
            imageryTexture.name = "ArcGIS World Imagery Japan Export";
            imageryTexture.wrapMode = TextureWrapMode.Clamp;
            imageryTexture.filterMode = FilterMode.Bilinear;
            material.SetTexture("_MainTex", imageryTexture);
            Shader.SetGlobalTexture("_EWArcGISBasemap", imageryTexture);
            meshRenderer.sharedMaterial = material;
            meshRenderer.enabled = true;
            overlayCamera.enabled = true;
            Debug.Log($"ArcGIS export basemap active from {source}: " +
                $"{imageryTexture.width}x{imageryTexture.height}; " +
                "post-ArcGIS overlay camera enabled");
        }

        private void Update()
        {
            if (overlayCamera == null || material == null)
            {
                return;
            }
            UpdateScreenQuad();
            if (sceneController == null)
            {
                return;
            }

            // Keep the exported ArcGIS imagery as a device-safe terrain
            // surface. The shader projects it toward the horizon during the
            // flight, while its disabled depth write allows the geolocated
            // raised cloud mesh to remain visible above it.
            if (meshRenderer != null)
            {
                meshRenderer.enabled = true;
            }

            double latitude = sceneController.CurrentLatitude;
            float latitudeSpan = Mathf.Clamp(
                (float)(sceneController.CurrentAltitude / 34_000.0),
                7.0f,
                86.0f);
            float longitudeSpan = latitudeSpan * overlayCamera.aspect /
                Mathf.Max(Mathf.Cos((float)latitude * Mathf.Deg2Rad), 0.34f);
            float centerU = (float)((sceneController.CurrentLongitude - LongitudeMinimum) /
                (LongitudeMaximum - LongitudeMinimum));
            float centerV = (float)((latitude - LatitudeMinimum) /
                (LatitudeMaximum - LatitudeMinimum));
            material.SetVector("_MapCenter", new Vector4(centerU, centerV, 0f, 0f));
            material.SetVector(
                "_MapSpan",
                new Vector4(
                    longitudeSpan / (float)(LongitudeMaximum - LongitudeMinimum),
                    latitudeSpan / (float)(LatitudeMaximum - LatitudeMinimum),
                    0f,
                    0f));
            material.SetFloat("_Heading", (float)sceneController.CurrentHeading);
            material.SetFloat("_Pitch", (float)sceneController.CurrentPitch);
            material.SetFloat("_StormBlend", sceneController.StormReplayMode ? 1f : 0f);
            material.SetFloat(
                "_SatelliteFlight",
                sceneController.StormReplayMode && sceneController.AutomaticShowcase ? 1f : 0f);
            material.SetFloat("_ShowcaseTime", sceneController.ShowcaseTime);
        }

        private void UpdateScreenQuad()
        {
            float halfHeight = QuadDistance * Mathf.Tan(
                overlayCamera.fieldOfView * Mathf.Deg2Rad * 0.5f);
            transform.localPosition = new Vector3(0f, 0f, QuadDistance);
            transform.localRotation = Quaternion.identity;
            transform.localScale = new Vector3(
                halfHeight * overlayCamera.aspect,
                halfHeight,
                1f);
        }

        private void BuildSurfaceMesh()
        {
            surfaceMesh = new Mesh
            {
                name = "ArcGIS World Imagery Stable Screen Map"
            };
            surfaceMesh.vertices = new[]
            {
                new Vector3(-1f, -1f, 0f),
                new Vector3(1f, -1f, 0f),
                new Vector3(-1f, 1f, 0f),
                new Vector3(1f, 1f, 0f)
            };
            surfaceMesh.uv = new[]
            {
                new Vector2(0f, 0f),
                new Vector2(1f, 0f),
                new Vector2(0f, 1f),
                new Vector2(1f, 1f)
            };
            surfaceMesh.triangles = new[] { 0, 2, 3, 0, 3, 1 };
            surfaceMesh.RecalculateNormals();
            surfaceMesh.RecalculateBounds();
            meshFilter.sharedMesh = surfaceMesh;
        }

        private void OnDestroy()
        {
            if (surfaceMesh != null)
            {
                Destroy(surfaceMesh);
            }
            if (imageryTexture != null)
            {
                Destroy(imageryTexture);
            }
        }

    }
}
