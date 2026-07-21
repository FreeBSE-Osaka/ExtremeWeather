Shader "ExtremeWeather/ArcGISExportBasemap"
{
    Properties
    {
        _MainTex ("ArcGIS World Imagery", 2D) = "gray" {}
        _StormReference ("Historical Visible Satellite", 2D) = "black" {}
        _Brightness ("Brightness", Range(0.5, 1.5)) = 1.0
        _StormBlend ("Historical Cloud Blend", Range(0, 1)) = 0
        _SatelliteFlight ("Satellite Showcase Flight", Range(0, 1)) = 0
        _ShowcaseTime ("Showcase Time", Float) = 0
        _Pitch ("Camera Pitch", Float) = -88
    }

    SubShader
    {
        // ArcGIS' native iOS pass can be submitted after transparent cameras.
        // The deterministic submission composite must therefore be the last
        // scene draw, ahead only of IMGUI controls.
        Tags { "Queue"="Overlay-10" "RenderType"="Transparent" }
        Cull Off
        // This is the safe ArcGIS ground underneath the geolocated Unity
        // cloud mesh. Never let the screen quad occlude that 3D weather.
        ZWrite Off
        ZTest Always

        Pass
        {
            HLSLPROGRAM
            #pragma target 3.5
            #pragma vertex Vert
            #pragma fragment Frag
            #include "UnityCG.cginc"

            struct Attributes
            {
                float4 positionOS : POSITION;
                float2 uv : TEXCOORD0;
            };

            struct Varyings
            {
                float4 positionCS : SV_POSITION;
                float2 uv : TEXCOORD0;
            };

            sampler2D _MainTex;
            float4 _MainTex_TexelSize;
            sampler2D _StormReference;
            float4 _StormReference_TexelSize;
            float _Brightness;
            float2 _MapCenter;
            float2 _MapSpan;
            float _Heading;
            float _StormBlend;
            float _SatelliteFlight;
            float _ShowcaseTime;
            float _Pitch;

            Varyings Vert(Attributes input)
            {
                Varyings output;
                output.positionCS = UnityObjectToClipPos(input.positionOS);
                output.uv = input.uv;
                return output;
            }

            float NeutralCloudWhiteness(float2 uv)
            {
                float3 sampleColor = tex2D(_StormReference, saturate(uv)).rgb;
                float minimumChannel = min(
                    sampleColor.r,
                    min(sampleColor.g, sampleColor.b));
                float maximumChannel = max(
                    sampleColor.r,
                    max(sampleColor.g, sampleColor.b));
                return saturate(
                    minimumChannel - (maximumChannel - minimumChannel) * 0.72);
            }

            float SatelliteCloudSignal(float2 uv)
            {
                float2 stepUV = _StormReference_TexelSize.xy * 2.5;
                float center = NeutralCloudWhiteness(uv);
                float neighborhood = (
                    NeutralCloudWhiteness(uv + float2(stepUV.x, 0.0))
                    + NeutralCloudWhiteness(uv - float2(stepUV.x, 0.0))
                    + NeutralCloudWhiteness(uv + float2(0.0, stepUV.y))
                    + NeutralCloudWhiteness(uv - float2(0.0, stepUV.y))) * 0.25;
                // Broad neutral features survive; one-pixel grid lines and
                // labels do not become modeled cloud.
                return smoothstep(0.27, 0.76, min(center, neighborhood * 1.22));
            }

            float4 Frag(Varyings input) : SV_Target
            {
                // Preserve the near-nadir overview, then continuously project
                // the ArcGIS export toward a horizon as pitch shallows. This
                // keeps one spatially continuous terrain surface throughout
                // the fast 15-second Japan glide instead of revealing the
                // native iOS gray-pass failure.
                // The submission is a weather-map flyover, not a horizon
                // shot. Drive perspective from replay time and keep the
                // projected ground across the complete portrait viewport.
                float oblique = _SatelliteFlight
                    * smoothstep(6.0, 20.0, _ShowcaseTime);
                float horizon = 1.18;
                float groundV = saturate(input.uv.y / max(horizon, 0.001));
                float perspectiveDenominator = max(0.38, 1.0 - groundV * 0.62);
                float2 perspectiveRelative = float2(
                    (input.uv.x - 0.5) * lerp(0.72, 1.55, groundV),
                    (groundV - 0.42) / perspectiveDenominator * 0.78);
                float2 relative = lerp(
                    input.uv - 0.5,
                    perspectiveRelative,
                    oblique);
                float angle = radians(_Heading);
                float sineAngle = sin(angle);
                float cosineAngle = cos(angle);
                float2 rotated = float2(
                    relative.x * cosineAngle + relative.y * sineAngle,
                    -relative.x * sineAngle + relative.y * cosineAngle);
                float2 mapUV = _MapCenter + rotated * _MapSpan;
                float outside = max(
                    max(-mapUV.x, mapUV.x - 1.0),
                    max(-mapUV.y, mapUV.y - 1.0));
                float3 color = tex2D(_MainTex, saturate(mapUV)).rgb * _Brightness;
                color = lerp(color, float3(0.08, 0.15, 0.20), step(0.0, outside));

                // Amplify the relief already present in ArcGIS World Imagery
                // without raising the ocean. Finite differences supply a
                // stable ridge normal; the effect strengthens only as the
                // flight becomes oblique, matching the visible mountain
                // depth in the submission reference while keeping overview
                // cartographically readable.
                float2 terrainStep = _MainTex_TexelSize.xy * 3.5;
                float3 terrainEast = tex2D(
                    _MainTex,
                    saturate(mapUV + float2(terrainStep.x, 0.0))).rgb;
                float3 terrainWest = tex2D(
                    _MainTex,
                    saturate(mapUV - float2(terrainStep.x, 0.0))).rgb;
                float3 terrainNorth = tex2D(
                    _MainTex,
                    saturate(mapUV + float2(0.0, terrainStep.y))).rgb;
                float3 terrainSouth = tex2D(
                    _MainTex,
                    saturate(mapUV - float2(0.0, terrainStep.y))).rgb;
                float luminanceEast = dot(terrainEast, float3(0.2126, 0.7152, 0.0722));
                float luminanceWest = dot(terrainWest, float3(0.2126, 0.7152, 0.0722));
                float luminanceNorth = dot(terrainNorth, float3(0.2126, 0.7152, 0.0722));
                float luminanceSouth = dot(terrainSouth, float3(0.2126, 0.7152, 0.0722));
                float2 terrainGradient = float2(
                    luminanceEast - luminanceWest,
                    luminanceNorth - luminanceSouth);
                float landMask = smoothstep(
                    -0.01,
                    0.16,
                    color.g - color.b);
                float slopeLight = saturate(
                    0.52 - terrainGradient.x * 4.2 + terrainGradient.y * 6.4);
                float reliefStrength = landMask * oblique * 0.82;
                color *= lerp(1.0, lerp(0.70, 1.34, slopeLight), reliefStrength);
                float ridge = smoothstep(0.045, 0.20, length(terrainGradient))
                    * reliefStrength;
                color += float3(0.16, 0.12, 0.06) * ridge;

                float skyAmount = 0.0;
                float skyHeight = saturate(
                    (input.uv.y - horizon) / max(1.0 - horizon, 0.001));
                float3 skyColor = lerp(
                    float3(0.48, 0.76, 0.96),
                    float3(0.10, 0.31, 0.66),
                    skyHeight);
                color = lerp(color, skyColor, skyAmount);

                // Convert the ArcGIS export UV back to lon/lat, then into the
                // supplied 10/03 17:00 visible-satellite frame. Only neutral
                // bright pixels are composited, preserving ArcGIS land/ocean
                // and excluding the reference image's map colors and labels.
                float longitude = lerp(90.0, 180.0, mapUV.x);
                float latitude = lerp(-10.0, 80.0, mapUV.y);
                float2 referenceUV = float2(
                    (longitude - 105.0) / 54.0,
                    ((latitude - 4.5) - 11.0) / 44.0);
                float referenceInside =
                    step(0.0, referenceUV.x) * step(referenceUV.x, 1.0)
                    * step(0.0, referenceUV.y) * step(referenceUV.y, 1.0);
                // Build a deterministic six-layer cloud body from the
                // extracted signal. Layer parallax creates visible sides and
                // cloud-top height while the source map colors never enter
                // the rendered result.
                float cloudShadow = SatelliteCloudSignal(
                    referenceUV + float2(-0.010, -0.014))
                    * referenceInside
                    * _StormBlend;
                color *= 1.0 - cloudShadow * 0.24;
                float2 flightDirection = normalize(float2(
                    -sineAngle - 0.28,
                    cosineAngle + 0.16));
                float accumulatedAlpha = 0.0;
                [unroll]
                for (int layerIndex = 0; layerIndex < 6; layerIndex++)
                {
                    float layer = layerIndex / 5.0;
                    float2 layerUV = referenceUV
                        + flightDirection * layer * oblique * 0.020;
                    float layerSignal = SatelliteCloudSignal(layerUV);
                    float2 lightStep = _StormReference_TexelSize.xy * 3.0;
                    float2 cloudGradient = float2(
                        SatelliteCloudSignal(layerUV + float2(lightStep.x, 0.0))
                            - SatelliteCloudSignal(layerUV - float2(lightStep.x, 0.0)),
                        SatelliteCloudSignal(layerUV + float2(0.0, lightStep.y))
                            - SatelliteCloudSignal(layerUV - float2(0.0, lightStep.y)));
                    float cloudLight = saturate(
                        0.42 - cloudGradient.x * 1.5
                        + cloudGradient.y * 2.3
                        + layerSignal * 0.48
                        + layer * 0.16);
                    float3 cloudColor = lerp(
                        float3(0.18, 0.23, 0.32),
                        float3(1.08, 1.05, 0.98),
                        cloudLight);
                    float density = smoothstep(0.05, 0.72, layerSignal)
                        * referenceInside
                        * _StormBlend;
                    float layerAlpha = density
                        * lerp(0.08, 0.14, layer)
                        * (1.0 - accumulatedAlpha);
                    color = lerp(color, cloudColor, layerAlpha);
                    accumulatedAlpha += layerAlpha;
                }

                // A short final rain encounter, restricted to the satellite-
                // derived cloud footprint. Streaks descend in screen space,
                // but their mask remains geographically attached to the
                // overhead cloud so rain cannot appear from clear sky.
                float rainWindow = smoothstep(22.0, 24.0, _ShowcaseTime)
                    * (1.0 - smoothstep(28.0, 30.0, _ShowcaseTime));
                float2 rainCell = floor(input.uv * float2(84.0, 46.0));
                float rainRandom = frac(sin(dot(
                    rainCell,
                    float2(12.9898, 78.233))) * 43758.5453);
                float rainPhase = frac(
                    input.uv.y * 34.0
                    + _ShowcaseTime * (1.8 + rainRandom * 1.4));
                float rainStreak = smoothstep(0.90, 0.99, rainPhase)
                    * step(0.78, rainRandom);
                float rainAlpha = rainWindow
                    * cloudShadow
                    * rainStreak
                    * 0.52;
                color = lerp(color, float3(0.62, 0.82, 0.96), rainAlpha);
                return float4(color, 1.0);
            }
            ENDHLSL
        }
    }
}
