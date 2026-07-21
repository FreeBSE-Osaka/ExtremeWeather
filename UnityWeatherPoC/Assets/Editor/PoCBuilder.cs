using System.IO;
using Esri.ArcGISMapsSDK.Components;
using Esri.ArcGISMapsSDK.Utils.GeoCoord;
using Esri.GameEngine.Geometry;
using Esri.GameEngine.Map;
using UnityEditor;
using UnityEditor.Build;
using UnityEditor.Build.Reporting;
using UnityEditor.iOS.Xcode;
using UnityEditor.SceneManagement;
using UnityEngine;
using UnityEngine.Rendering;
using UnityEngine.Rendering.Universal;
using UnityEngine.SceneManagement;

namespace ExtremeWeather.UnityPoC
{
    public static class PoCBuilder
    {
        private const int BasemapOverlayLayer = 29;
        private const int WeatherOverlayLayer = 30;
        private const string GeneratedDirectory = "Assets/Generated";
        private const string ScenePath = GeneratedDirectory + "/ExtremeWeatherCloudPoC.unity";
        private const string PipelinePath = GeneratedDirectory + "/MobileURP.asset";
        private const string RendererPath = GeneratedDirectory + "/MobileRenderer.asset";
        private const string MaterialPath = GeneratedDirectory + "/MobileVolumetricCloud.mat";
        private const string HimawariMaterialPath = GeneratedDirectory + "/HimawariCloudTop.mat";
        private const string BasemapMaterialPath = GeneratedDirectory + "/ArcGISExportBasemap.mat";
        private const string SkyMaterialPath = GeneratedDirectory + "/DaylightSky.mat";
        private const string CloudNoisePath = GeneratedDirectory + "/CloudNoiseVolume.asset";
        private const string ShaderVariantsPath = GeneratedDirectory + "/CloudShaderVariants.shadervariants";
        // The private Build Week capture used a third-party historical image.
        // The public reproducible project uses the project-owned modeled texture
        // so reviewers can build without redistributing that reference asset.
        private const string HistoricalStormReferencePath =
            "Assets/Textures/ModeledStormCloudWall.png";

        [MenuItem("ExtremeWeather/Create cloud PoC scene")]
        public static void CreateScene()
        {
            Directory.CreateDirectory(GeneratedDirectory);
            ConfigurePipeline();
            Texture2D historicalStormReference = ConfigureHistoricalStormReference();

            Scene scene = EditorSceneManager.NewScene(NewSceneSetup.EmptyScene, NewSceneMode.Single);
            Shader shader = Shader.Find("ExtremeWeather/MobileVolumetricCloud");
            if (shader == null)
            {
                throw new FileNotFoundException("ExtremeWeather cloud shader was not imported.");
            }
            ShaderVariantCollection cloudShaderVariants = ConfigureCloudShaderVariants(shader);

            Material material = AssetDatabase.LoadAssetAtPath<Material>(MaterialPath);
            if (material == null)
            {
                material = new Material(shader) { name = "Mobile Volumetric Cloud" };
                AssetDatabase.CreateAsset(material, MaterialPath);
            }
            material.shader = shader;
            Texture3D cloudNoise = CloudNoiseGenerator.GenerateOrLoad(CloudNoisePath, 96);
            material.SetTexture("_CloudNoise", cloudNoise);
            material.SetTexture("_StormReference", historicalStormReference);
            material.SetFloat("_Coverage", 0.52f);
            material.SetFloat("_Density", 0.82f);
            material.SetFloat("_DebugDensity", 0f);
            material.SetFloat("_RainStrength", 0f);
            material.SetVector("_SunDirection", new Vector4(0.68f, 0.69f, -0.18f, 0f));
            EditorUtility.SetDirty(material);

            GameObject mapObject = new GameObject("ArcGIS Live Weather Map");
            ArcGISMapComponent mapComponent = mapObject.AddComponent<ArcGISMapComponent>();
            mapComponent.MapType = ArcGISMapType.Global;
            mapComponent.OriginPosition = new ArcGISPoint(
                137.0,
                36.0,
                0.0,
                ArcGISSpatialReference.WGS84());

            GameObject cameraObject = new GameObject("ArcGIS Weather Camera");
            cameraObject.transform.SetParent(mapObject.transform, false);
            Camera camera = cameraObject.AddComponent<Camera>();
            camera.clearFlags = CameraClearFlags.Skybox;
            camera.backgroundColor = new Color(0.28f, 0.55f, 0.82f);
            camera.fieldOfView = 61f;
            camera.nearClipPlane = 0.1f;
            camera.farClipPlane = 20_000_000f;
            camera.allowHDR = false;
            camera.allowMSAA = false;
            camera.allowDynamicResolution = true;
            camera.GetUniversalAdditionalCameraData().antialiasing = AntialiasingMode.FastApproximateAntialiasing;
            cameraObject.tag = "MainCamera";
            ArcGISCameraComponent arcGISCamera = cameraObject.AddComponent<ArcGISCameraComponent>();
            arcGISCamera.qualityScalingFactor = 1.15f;
            // The volumetric pass is a camera-local fullscreen quad. ArcGIS'
            // altitude-based near-plane update can move the near clip several
            // kilometres past that quad and silently remove the entire pass.
            arcGISCamera.UpdateClippingPlanes = false;
            arcGISCamera.enabled = false;
            ArcGISRebaseComponent rebase = cameraObject.AddComponent<ArcGISRebaseComponent>();
            rebase.enabled = false;
            ArcGISLocationComponent cameraLocation = cameraObject.AddComponent<ArcGISLocationComponent>();
            cameraLocation.Position = new ArcGISPoint(
                133.2,
                33.4,
                1_650_000.0,
                ArcGISSpatialReference.WGS84());
            cameraLocation.Rotation = new ArcGISRotation(18.0, 36.0, 0.0);
            cameraLocation.enabled = false;

            Shader himawariShader = Shader.Find("ExtremeWeather/HimawariCloudTop");
            if (himawariShader == null)
            {
                throw new FileNotFoundException("ExtremeWeather Himawari cloud-top shader was not imported.");
            }
            Material himawariMaterial = AssetDatabase.LoadAssetAtPath<Material>(HimawariMaterialPath);
            if (himawariMaterial == null)
            {
                himawariMaterial = new Material(himawariShader) { name = "Himawari Live Cloud Top" };
                AssetDatabase.CreateAsset(himawariMaterial, HimawariMaterialPath);
            }
            himawariMaterial.shader = himawariShader;
            himawariMaterial.SetFloat("_Opacity", 0.72f);
            himawariMaterial.SetVector("_SunDirection", new Vector4(0.68f, 0.69f, -0.18f, 0f));
            EditorUtility.SetDirty(himawariMaterial);

            Shader basemapShader = Shader.Find("ExtremeWeather/ArcGISExportBasemap");
            if (basemapShader == null)
            {
                throw new FileNotFoundException("ExtremeWeather ArcGIS export basemap shader was not imported.");
            }
            Material basemapMaterial = AssetDatabase.LoadAssetAtPath<Material>(BasemapMaterialPath);
            if (basemapMaterial == null)
            {
                basemapMaterial = new Material(basemapShader) { name = "ArcGIS Export Basemap" };
                AssetDatabase.CreateAsset(basemapMaterial, BasemapMaterialPath);
            }
            basemapMaterial.shader = basemapShader;
            basemapMaterial.SetFloat("_Brightness", 1.0f);
            basemapMaterial.SetTexture("_StormReference", historicalStormReference);
            basemapMaterial.SetFloat("_StormBlend", 0f);
            EditorUtility.SetDirty(basemapMaterial);

            GameObject basemapObject = new GameObject("ArcGIS World Imagery WGS84 Surface");
            basemapObject.transform.SetParent(mapObject.transform, false);
            basemapObject.layer = BasemapOverlayLayer;
            MeshFilter basemapMeshFilter = basemapObject.AddComponent<MeshFilter>();
            MeshRenderer basemapMeshRenderer = basemapObject.AddComponent<MeshRenderer>();
            basemapMeshRenderer.sharedMaterial = basemapMaterial;
            basemapMeshRenderer.shadowCastingMode = ShadowCastingMode.Off;
            basemapMeshRenderer.receiveShadows = false;
            basemapMeshRenderer.enabled = false;
            ArcGISLocationComponent basemapLocation =
                basemapObject.AddComponent<ArcGISLocationComponent>();
            basemapLocation.Position = new ArcGISPoint(
                137.0,
                40.0,
                320.0,
                ArcGISSpatialReference.WGS84());
            basemapLocation.enabled = false;

            // ArcGIS' native Metal pass is submitted after ordinary scene
            // renderers on physical iOS devices. Render the Unity basemap and
            // cloud geometry once more in a URP overlay camera so the native
            // gray surface cannot cover the downloaded imagery.
            GameObject overlayCameraObject = new GameObject("Post ArcGIS Unity Overlay Camera");
            overlayCameraObject.transform.SetParent(cameraObject.transform, false);
            Camera overlayCamera = overlayCameraObject.AddComponent<Camera>();
            overlayCamera.CopyFrom(camera);
            overlayCamera.clearFlags = CameraClearFlags.Nothing;
            int overlayMask =
                (1 << BasemapOverlayLayer) | (1 << WeatherOverlayLayer);
            overlayCamera.cullingMask = overlayMask;
            camera.cullingMask &=
                ~((1 << BasemapOverlayLayer) | (1 << WeatherOverlayLayer));
            overlayCamera.enabled = false;
            UniversalAdditionalCameraData overlayCameraData =
                overlayCamera.GetUniversalAdditionalCameraData();
            overlayCameraData.renderType = CameraRenderType.Overlay;
            camera.GetUniversalAdditionalCameraData().cameraStack.Add(overlayCamera);

            ArcGISExportBasemapLayer basemapLayer =
                basemapObject.AddComponent<ArcGISExportBasemapLayer>();
            basemapLayer.Configure(
                basemapMeshFilter,
                basemapMeshRenderer,
                basemapLocation,
                basemapMaterial,
                overlayCamera);

            GameObject himawariObject = new GameObject("JMA Himawari Live Cloud Top");
            himawariObject.transform.SetParent(mapObject.transform, false);
            himawariObject.layer = WeatherOverlayLayer;
            MeshFilter himawariMeshFilter = himawariObject.AddComponent<MeshFilter>();
            MeshRenderer himawariMeshRenderer = himawariObject.AddComponent<MeshRenderer>();
            himawariMeshRenderer.sharedMaterial = himawariMaterial;
            ArcGISLocationComponent himawariLocation =
                himawariObject.AddComponent<ArcGISLocationComponent>();
            himawariLocation.Position = new ArcGISPoint(
                137.0,
                35.0,
                1_800.0,
                ArcGISSpatialReference.WGS84());
            himawariLocation.enabled = false;
            HimawariLiveCloudLayer himawariLayer =
                himawariObject.AddComponent<HimawariLiveCloudLayer>();
            himawariLayer.Configure(
                himawariMeshFilter,
                himawariMeshRenderer,
                himawariLocation,
                himawariMaterial,
                historicalStormReference);

            ArcGISWeatherSceneController sceneController =
                mapObject.AddComponent<ArcGISWeatherSceneController>();

            GameObject nearCloudQuad = GameObject.CreatePrimitive(PrimitiveType.Quad);
            nearCloudQuad.name = "Live Near Cloud Raymarch";
            nearCloudQuad.transform.SetParent(cameraObject.transform, false);
            nearCloudQuad.layer = WeatherOverlayLayer;
            Collider nearCloudCollider = nearCloudQuad.GetComponent<Collider>();
            if (nearCloudCollider != null)
            {
                Object.DestroyImmediate(nearCloudCollider);
            }
            MeshRenderer nearCloudRenderer = nearCloudQuad.GetComponent<MeshRenderer>();
            nearCloudRenderer.sharedMaterial = material;
            nearCloudRenderer.shadowCastingMode = ShadowCastingMode.Off;
            nearCloudRenderer.receiveShadows = false;
            nearCloudRenderer.enabled = false;

            ArcGISNearCloudRaymarch nearCloud =
                cameraObject.AddComponent<ArcGISNearCloudRaymarch>();
            nearCloud.Configure(
                camera,
                nearCloudQuad.transform,
                material,
                cloudShaderVariants,
                sceneController,
                himawariLayer);
            sceneController.Configure(mapComponent, cameraLocation, himawariLayer, nearCloud);

            GameObject sunObject = new GameObject("Sun");
            Light sun = sunObject.AddComponent<Light>();
            sun.type = LightType.Directional;
            sun.color = new Color(1.0f, 0.95f, 0.86f);
            sun.intensity = 1.28f;
            sunObject.transform.rotation = Quaternion.Euler(42f, -28f, 0f);

            ConfigureDaylightSky();
            RenderSettings.ambientMode = AmbientMode.Flat;
            RenderSettings.ambientLight = new Color(0.58f, 0.61f, 0.67f);
            EditorSceneManager.SaveScene(scene, ScenePath);

            EditorBuildSettings.scenes = new[] { new EditorBuildSettingsScene(ScenePath, true) };
            ConfigurePlayer();
            AssetDatabase.SaveAssets();
            Debug.Log($"ExtremeWeather Unity PoC scene created at {ScenePath}");
        }

        [MenuItem("ExtremeWeather/Build iOS device Xcode project")]
        public static void BuildIOS()
        {
            BuildIOSExport("Build/iOS", iOSSdkVersion.DeviceSDK, "device");
        }

        [MenuItem("ExtremeWeather/Build iOS Simulator Xcode project")]
        public static void BuildIOSSimulator()
        {
            BuildIOSExport(
                "Build/iOSSimulatorRecording",
                iOSSdkVersion.SimulatorSDK,
                "Simulator recording");
        }

        private static void BuildIOSExport(
            string outputPath,
            iOSSdkVersion sdkVersion,
            string destinationName)
        {
            CreateScene();
            PlayerSettings.iOS.sdkVersion = sdkVersion;
            EditorUserBuildSettings.development = sdkVersion == iOSSdkVersion.DeviceSDK;
            EditorUserBuildSettings.allowDebugging = false;
            Directory.CreateDirectory(outputPath);
            BuildPlayerOptions options = new BuildPlayerOptions
            {
                scenes = new[] { ScenePath },
                locationPathName = outputPath,
                target = BuildTarget.iOS,
                options = sdkVersion == iOSSdkVersion.SimulatorSDK
                    ? BuildOptions.None
                    : BuildOptions.Development
            };
            BuildReport report = BuildPipeline.BuildPlayer(options);
            if (report.summary.result != BuildResult.Succeeded)
            {
                throw new BuildFailedException(
                    $"Unity iOS {destinationName} export failed: {report.summary.result}");
            }
            ConfigureHeadlessXcodeExport(outputPath);
            Debug.Log(
                $"Unity iOS {destinationName} Xcode project exported to {Path.GetFullPath(outputPath)}");
        }

        private static void ConfigureHeadlessXcodeExport(string outputPath)
        {
            string projectPath = PBXProject.GetPBXProjectPath(outputPath);
            PBXProject project = new PBXProject();
            project.ReadFromFile(projectPath);
            string mainTarget = project.GetUnityMainTargetGuid();
            string frameworkTarget = project.GetUnityFrameworkTargetGuid();

            // Unity as a Library resolves Data from UnityFramework.bundle.
            // Keep the standalone app membership as a fallback, and also add
            // the same folder to UnityFramework for the integrated host.
            string dataGuid = project.FindFileGuidByProjectPath("Data");
            if (!string.IsNullOrEmpty(dataGuid))
            {
                project.AddFileToBuild(frameworkTarget, dataGuid);
            }
            project.SetBuildProperty(
                frameworkTarget,
                "PRODUCT_BUNDLE_IDENTIFIER",
                "com.unity3d.framework");

            RemoveResource(project, mainTarget, "LaunchScreen-iPhone.storyboard");
            RemoveResource(project, mainTarget, "LaunchScreen-iPad.storyboard");
            RemoveResource(project, mainTarget, "Unity-iPhone/Images.xcassets");
            RemoveResource(project, mainTarget, "Images.xcassets");
            project.SetBuildProperty(mainTarget, "ASSETCATALOG_COMPILER_APPICON_NAME", string.Empty);
            project.WriteToFile(projectPath);

            string plistPath = Path.Combine(outputPath, "Info.plist");
            PlistDocument plist = new PlistDocument();
            plist.ReadFromFile(plistPath);
            plist.root.values.Remove("UILaunchStoryboardName");
            plist.root.values.Remove("UILaunchStoryboardName~ipad");
            plist.root.values.Remove("UILaunchStoryboardName~iphone");
            plist.root.values.Remove("UILaunchStoryboardName~ipod");
            plist.root.values.Remove("CFBundleURLTypes");
            PlistElementArray urlTypes = plist.root.CreateArray("CFBundleURLTypes");
            PlistElementDict live3DURLType = urlTypes.AddDict();
            live3DURLType.SetString(
                "CFBundleURLName",
                "com.freebse.ExtremeWeatherUnityCloudPoC");
            PlistElementArray live3DSchemes =
                live3DURLType.CreateArray("CFBundleURLSchemes");
            live3DSchemes.AddString("extremeweather-unity");
            plist.WriteToFile(plistPath);
        }

        private static void RemoveResource(PBXProject project, string target, string projectPath)
        {
            string fileGuid = project.FindFileGuidByProjectPath(projectPath);
            if (!string.IsNullOrEmpty(fileGuid))
            {
                project.RemoveFileFromBuild(target, fileGuid);
            }
        }

        private static Texture2D ConfigureHistoricalStormReference()
        {
            AssetDatabase.ImportAsset(
                HistoricalStormReferencePath,
                ImportAssetOptions.ForceSynchronousImport);
            TextureImporter importer = AssetImporter.GetAtPath(
                HistoricalStormReferencePath) as TextureImporter;
            if (importer != null &&
                (!importer.isReadable || importer.mipmapEnabled ||
                 importer.textureCompression != TextureImporterCompression.Uncompressed))
            {
                importer.isReadable = true;
                importer.mipmapEnabled = false;
                importer.wrapMode = TextureWrapMode.Clamp;
                importer.textureCompression = TextureImporterCompression.Uncompressed;
                importer.SaveAndReimport();
            }

            Texture2D reference = AssetDatabase.LoadAssetAtPath<Texture2D>(
                HistoricalStormReferencePath);
            if (reference == null)
            {
                throw new FileNotFoundException(
                    "The Build Week historical storm reference was not imported.",
                    HistoricalStormReferencePath);
            }
            return reference;
        }

        private static void ConfigurePipeline()
        {
            UniversalRendererData rendererData = AssetDatabase.LoadAssetAtPath<UniversalRendererData>(RendererPath);
            if (rendererData == null)
            {
                rendererData = ScriptableObject.CreateInstance<UniversalRendererData>();
                rendererData.name = "ExtremeWeather Mobile Renderer";
                AssetDatabase.CreateAsset(rendererData, RendererPath);
            }

            UniversalRenderPipelineAsset pipeline = AssetDatabase.LoadAssetAtPath<UniversalRenderPipelineAsset>(PipelinePath);
            if (pipeline == null)
            {
                pipeline = ScriptableObject.CreateInstance<UniversalRenderPipelineAsset>();
                pipeline.name = "ExtremeWeather Mobile URP";
                AssetDatabase.CreateAsset(pipeline, PipelinePath);
            }

            SerializedObject serializedPipeline = new SerializedObject(pipeline);
            SerializedProperty rendererList = serializedPipeline.FindProperty("m_RendererDataList");
            rendererList.arraySize = 1;
            rendererList.GetArrayElementAtIndex(0).objectReferenceValue = rendererData;
            serializedPipeline.FindProperty("m_DefaultRendererIndex").intValue = 0;
            serializedPipeline.ApplyModifiedPropertiesWithoutUndo();

            // The cloud pass is full-screen and GPU bound.  A modest mobile
            // render scale keeps the ArcGIS labels readable while avoiding a
            // second near-native-resolution raymarch over every frame.
            pipeline.renderScale = 0.64f;
            pipeline.msaaSampleCount = 1;
            pipeline.supportsCameraDepthTexture = false;
            pipeline.supportsCameraOpaqueTexture = true;
            GraphicsSettings.defaultRenderPipeline = pipeline;
            QualitySettings.renderPipeline = pipeline;
            EditorUtility.SetDirty(pipeline);
        }

        private static void ConfigureDaylightSky()
        {
            Shader skyShader = Shader.Find("Skybox/Procedural");
            if (skyShader == null)
            {
                return;
            }

            Material sky = AssetDatabase.LoadAssetAtPath<Material>(SkyMaterialPath);
            if (sky == null)
            {
                sky = new Material(skyShader) { name = "ExtremeWeather Daylight Sky" };
                AssetDatabase.CreateAsset(sky, SkyMaterialPath);
            }
            sky.shader = skyShader;
            sky.SetColor("_SkyTint", new Color(0.30f, 0.55f, 0.86f));
            sky.SetColor("_GroundColor", new Color(0.30f, 0.37f, 0.44f));
            sky.SetFloat("_AtmosphereThickness", 0.78f);
            sky.SetFloat("_Exposure", 1.18f);
            sky.SetFloat("_SunSize", 0.025f);
            sky.SetFloat("_SunSizeConvergence", 4.5f);
            RenderSettings.skybox = sky;
            EditorUtility.SetDirty(sky);
        }

        private static ShaderVariantCollection ConfigureCloudShaderVariants(Shader shader)
        {
            ShaderVariantCollection variants = AssetDatabase.LoadAssetAtPath<ShaderVariantCollection>(ShaderVariantsPath);
            if (variants == null)
            {
                variants = new ShaderVariantCollection { name = "ExtremeWeather Cloud Shader Variants" };
                AssetDatabase.CreateAsset(variants, ShaderVariantsPath);
            }

            variants.Clear();
            variants.Add(new ShaderVariantCollection.ShaderVariant(shader, PassType.Normal));
            EditorUtility.SetDirty(variants);
            return variants;
        }

        private static void ConfigurePlayer()
        {
            PlayerSettings.companyName = "FreeBSE";
            PlayerSettings.productName = "ExtremeWeather Live 3D Weather";
            PlayerSettings.SetApplicationIdentifier(NamedBuildTarget.iOS, "com.freebse.ExtremeWeatherUnityCloudPoC");
            PlayerSettings.iOS.targetOSVersionString = "17.0";
            PlayerSettings.iOS.sdkVersion = iOSSdkVersion.DeviceSDK;
            PlayerSettings.SetScriptingBackend(NamedBuildTarget.iOS, ScriptingImplementation.IL2CPP);
            PlayerSettings.SetArchitecture(NamedBuildTarget.iOS, 1);
            PlayerSettings.colorSpace = ColorSpace.Linear;
            PlayerSettings.MTRendering = true;
        }
    }
}
