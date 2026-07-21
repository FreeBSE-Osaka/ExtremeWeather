Shader "ExtremeWeather/MobileVolumetricCloud"
{
    Properties
    {
        _SunDirection ("Sun Direction", Vector) = (0.68, 0.69, -0.18, 0)
        _Coverage ("Coverage", Range(0, 1)) = 0.47
        _Density ("Density", Range(0.1, 3)) = 0.82
        _DebugDensity ("Debug Density", Range(0, 1)) = 0
        _OverlayStrength ("Live Overlay Strength", Range(0, 1)) = 0
        _RainStrength ("Rain Strength", Range(0, 1)) = 0
        _CloudNoise ("Periodic 3D Cloud Noise", 3D) = "white" {}
        _StormReference ("Historical Satellite Background", 2D) = "black" {}
        _SatelliteBackgroundStrength ("Satellite Background Strength", Range(0, 1)) = 0
    }

    SubShader
    {
        Tags { "Queue"="Transparent+100" "RenderType"="Transparent" }
        Cull Off
        ZWrite Off
        ZTest Always
        Blend SrcAlpha OneMinusSrcAlpha

        Pass
        {
            HLSLPROGRAM
            #pragma target 3.5
            #pragma vertex Vert
            #pragma fragment Frag
            #pragma multi_compile_instancing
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

            float4x4 _CameraToWorld;
            float3 _CameraPosition;
            float4 _SunDirection;
            float _Coverage;
            float _Density;
            float _DebugDensity;
            float _OverlayStrength;
            float _RainStrength;
            float _VerticalFov;
            float _Aspect;
            float _FlightTime;
            float _StepCount;
            sampler3D _CloudNoise;
            sampler2D _CameraOpaqueTexture;
            sampler2D _StormReference;
            sampler2D _EWArcGISBasemap;
            float2 _MapCenter;
            float2 _MapSpan;
            float _Heading;
            float _ShowcaseTime;
            float _SatelliteBackgroundStrength;

            Varyings Vert(Attributes input)
            {
                Varyings output;
                output.positionCS = UnityObjectToClipPos(input.positionOS);
                output.uv = input.uv;
                return output;
            }

            float hash31(float3 p)
            {
                p = frac(p * 0.1031);
                p += dot(p, p.yzx + 33.33);
                return frac((p.x + p.y) * p.z);
            }

            float noise3(float3 p)
            {
                float3 i = floor(p);
                float3 f = frac(p);
                f = f * f * (3.0 - 2.0 * f);

                float n000 = hash31(i + float3(0, 0, 0));
                float n100 = hash31(i + float3(1, 0, 0));
                float n010 = hash31(i + float3(0, 1, 0));
                float n110 = hash31(i + float3(1, 1, 0));
                float n001 = hash31(i + float3(0, 0, 1));
                float n101 = hash31(i + float3(1, 0, 1));
                float n011 = hash31(i + float3(0, 1, 1));
                float n111 = hash31(i + float3(1, 1, 1));

                float x00 = lerp(n000, n100, f.x);
                float x10 = lerp(n010, n110, f.x);
                float x01 = lerp(n001, n101, f.x);
                float x11 = lerp(n011, n111, f.x);
                return lerp(lerp(x00, x10, f.y), lerp(x01, x11, f.y), f.z);
            }

            float4 sampleCloudNoise(float3 coordinates, float mipLevel)
            {
                return tex3Dlod(_CloudNoise, float4(frac(coordinates), mipLevel));
            }

            float softEllipsoid(float3 p, float3 center, float3 radius)
            {
                float3 q = (p - center) / radius;
                return 1.0 - length(q);
            }

            float cloudEnvelope(float3 p)
            {
                float body = -10.0;
                // A broad, broken frontal deck provides continuity while the
                // taller lobes produce the strongly varying cloud tops seen in
                // an intensifying low.  Noise erodes the deck below, so this is
                // not rendered as a flat white sheet.
                body = max(body, softEllipsoid(p, float3(0, 1450, 1700), float3(4400, 1150, 5450)));
                body = max(body, softEllipsoid(p, float3(-2600, 3450, -800), float3(2200, 3350, 2450)));
                body = max(body, softEllipsoid(p, float3(450, 4300, 1250), float3(2450, 4550, 2550)));
                body = max(body, softEllipsoid(p, float3(2750, 3100, 3900), float3(2500, 3150, 2700)));
                body = max(body, softEllipsoid(p, float3(-1350, 5750, 4550), float3(2650, 3100, 2850)));
                body = max(body, softEllipsoid(p, float3(-3850, 2550, 2850), float3(1650, 2200, 1900)));
                body = max(body, softEllipsoid(p, float3(3650, 4650, 850), float3(1500, 2700, 1650)));
                body = max(body, softEllipsoid(p, float3(2150, 6100, 5200), float3(1800, 2050, 1850)));
                body = max(body, softEllipsoid(p, float3(-3100, 6750, 3850), float3(1450, 1750, 1650)));
                return body;
            }

            float densityField(float3 p)
            {
                if (p.y < 80.0 || p.y > 9000.0)
                {
                    return 0.0;
                }

                float3 wind = float3(_FlightTime * 5.5, 0.0, _FlightTime * 2.0);
                float3 advected = p + wind;
                // The asset contains FBM and two Worley scales. Sampling it is
                // substantially cheaper on mobile GPUs than evaluating five
                // eight-corner hash noises for every ray step.
                float4 lowNoise = sampleCloudNoise(
                    advected * float3(0.000055, 0.000040, 0.000055)
                        + float3(0.17, 0.43, 0.71),
                    0.62);
                float4 detailNoise = sampleCloudNoise(
                    (p - wind * 0.21) * float3(0.00014, 0.00012, 0.00014)
                        + float3(0.61, 0.19, 0.37),
                    0.18);
                float broadWeather = saturate(lowNoise.r * 0.58 + lowNoise.g * 0.42);
                float cloudTopNoise = saturate(lowNoise.r * 0.64 + lowNoise.a * 0.36);
                float cloudTop = lerp(
                    3200.0,
                    8700.0,
                    smoothstep(0.18, 0.82, cloudTopNoise));
                float verticalProfile =
                    smoothstep(260.0, 720.0, p.y)
                    * (1.0 - smoothstep(cloudTop - 820.0, cloudTop, p.y));
                float macroShape = saturate(lowNoise.r * 0.52 + lowNoise.g * 0.48);
                float middleShape = saturate(
                    detailNoise.r * 0.42
                    + detailNoise.g * 0.36
                    + detailNoise.b * 0.22);
                float fineShape = detailNoise.a;
                float densitySignal =
                    macroShape * 0.53
                    + middleShape * 0.30
                    + fineShape * 0.17
                    + (broadWeather - 0.50) * 0.50;
                float threshold = lerp(0.66, 0.46, _Coverage);
                float resolvedShape = smoothstep(
                    threshold - 0.075,
                    threshold + 0.085,
                    densitySignal);
                float anvilSupport = smoothstep(0.50, 0.76, broadWeather)
                    * smoothstep(0.52, 0.86, p.y / max(cloudTop, 1.0))
                    * 0.22;
                return saturate(resolvedShape + anvilSupport)
                    * verticalProfile
                    * _Density;
            }

            float lightDensity(float3 p)
            {
                if (p.y < 80.0 || p.y > 9000.0)
                {
                    return 0.0;
                }
                float3 wind = float3(_FlightTime * 5.5, 0.0, _FlightTime * 2.0);
                float3 advected = p + wind;
                float4 lowNoise = sampleCloudNoise(
                    advected * float3(0.000055, 0.000040, 0.000055)
                        + float3(0.17, 0.43, 0.71),
                    0.85);
                float broadWeather = saturate(lowNoise.r * 0.58 + lowNoise.g * 0.42);
                float cloudTopNoise = saturate(lowNoise.r * 0.64 + lowNoise.a * 0.36);
                float cloudTop = lerp(
                    3200.0,
                    8700.0,
                    smoothstep(0.18, 0.82, cloudTopNoise));
                float verticalProfile =
                    smoothstep(260.0, 720.0, p.y)
                    * (1.0 - smoothstep(cloudTop - 820.0, cloudTop, p.y));
                float macroShape = saturate(lowNoise.r * 0.52 + lowNoise.g * 0.48);
                float threshold = lerp(0.66, 0.46, _Coverage);
                float signal = macroShape * 0.72
                    + broadWeather * 0.28;
                return smoothstep(
                    threshold - 0.09,
                    threshold + 0.12,
                    signal) * verticalProfile * _Density;
            }

            bool intersectCloudBounds(float3 ro, float3 rd, out float nearT, out float farT)
            {
                // Tight bounds keep the mobile step spacing near 200 m instead of
                // spending most samples in empty atmosphere.
                const float3 boundsMin = float3(-6200, 60, -5600);
                const float3 boundsMax = float3(6200, 9000, 9000);
                float3 safeDirection = sign(rd) * max(abs(rd), 0.00001);
                float3 invDirection = 1.0 / safeDirection;
                float3 t0 = (boundsMin - ro) * invDirection;
                float3 t1 = (boundsMax - ro) * invDirection;
                float3 tMin = min(t0, t1);
                float3 tMax = max(t0, t1);
                nearT = max(max(tMin.x, tMin.y), tMin.z);
                farT = min(min(tMax.x, tMax.y), tMax.z);
                nearT = max(nearT, 0.0);
                return farT > nearT;
            }

            float3 skyColor(float3 rd, float3 sunDir)
            {
                float horizon = saturate(1.0 - abs(rd.y));
                float day = saturate(rd.y * 0.5 + 0.5);
                float3 zenith = float3(0.035, 0.16, 0.43);
                float3 horizonColor = float3(0.30, 0.50, 0.72);
                float3 sky = lerp(horizonColor, zenith, pow(day, 0.42));
                float sun = pow(saturate(dot(rd, sunDir)), 480.0);
                sky += float3(1.0, 0.82, 0.55) * sun * 2.2;
                sky += horizonColor * horizon * 0.10;
                return sky;
            }

            float3 groundColor(float3 ro, float3 rd, float3 sky)
            {
                if (rd.y >= -0.0001)
                {
                    return sky;
                }
                float t = max(0.0, -ro.y / rd.y);
                float3 hit = ro + rd * t;
                float distanceDetail = 1.0 - saturate(t / 14000.0);
                float terrainMacro = noise3(hit * 0.00018);
                float terrainDetail = noise3(hit * 0.00035);
                float terrain = terrainMacro * 0.94 + lerp(0.5, terrainDetail, distanceDetail * 0.22) * 0.06;
                float water = smoothstep(0.42, 0.49, noise3(hit * 0.000075 + 21.0));
                float3 landColor = lerp(float3(0.08, 0.14, 0.07), float3(0.22, 0.31, 0.14), terrain);
                float3 waterColor = float3(0.035, 0.12, 0.19);
                float3 ground = lerp(landColor, waterColor, water);
                float fog = saturate(t / 28000.0);
                return lerp(ground, sky, fog * fog);
            }

            float phaseHG(float cosineTheta, float g)
            {
                float g2 = g * g;
                return (1.0 - g2) / max(0.22, pow(1.0 + g2 - 2.0 * g * cosineTheta, 1.5));
            }

            float4 interiorFogLayer(float3 ro, float3 rd, float3 windOffset)
            {
                float4 nearNoise = sampleCloudNoise(
                    (ro + rd * 420.0 + windOffset) * 0.00055 + float3(0.41, 0.17, 0.67),
                    0.78);
                float4 farNoise = sampleCloudNoise(
                    (ro + rd * 1500.0 + windOffset * 0.42) * 0.00024 + float3(0.73, 0.29, 0.11),
                    0.58);
                float structure = saturate(
                    nearNoise.g * 0.42
                    + nearNoise.a * 0.24
                    + farNoise.r * 0.22
                    + farNoise.b * 0.12);
                float absorption = saturate(
                    nearNoise.r * 0.44
                    + nearNoise.b * 0.31
                    + farNoise.g * 0.25);
                float illuminatedPocket = smoothstep(0.59, 0.68, structure);
                float3 fogColor = lerp(
                    float3(0.012, 0.019, 0.032),
                    float3(0.58, 0.61, 0.66),
                    illuminatedPocket);
                float densePocket = smoothstep(0.56, 0.68, absorption);
                float fogAmount = lerp(0.52, 0.92, densePocket) * lerp(1.0, 0.64, illuminatedPocket);
                return float4(fogColor, fogAmount);
            }

            float3 raymarchCloud(float3 ro, float3 rd, float3 background, float2 pixelSeed)
            {
                float nearT;
                float farT;
                if (!intersectCloudBounds(ro, rd, nearT, farT))
                {
                    return background;
                }

                float stepCount = clamp(_StepCount, 16.0, 24.0);
                float stepLength = (farT - nearT) / stepCount;
                float jitter = frac(sin(dot(pixelSeed, float2(12.9898, 78.233))) * 43758.5453);
                // A very small spatial dither avoids visible marching bands without
                // turning sparse mobile samples into glittering dust in motion.
                float travel = nearT + stepLength * lerp(0.18, 0.82, jitter);
                float transmittance = 1.0;
                float maximumDensity = 0.0;
                float previousDensity = 0.0;
                float accumulatedWeight = 0.0;
                float weightedLighting = 0.0;
                float weightedHeight = 0.0;
                float weightedDensity = 0.0;
                float3 firstCloudPosition = 0.0;
                float3 sunDir = normalize(_SunDirection.xyz);
                float viewSunCosine = dot(rd, sunDir);
                float forwardScatter = phaseHG(viewSunCosine, 0.50);
                float backwardScatter = phaseHG(viewSunCosine, -0.20);
                float phase = min(1.65, 0.36 + forwardScatter * 0.46 + backwardScatter * 0.18);

                [loop]
                for (int stepIndex = 0; stepIndex < 24; ++stepIndex)
                {
                    if (stepIndex >= (int)stepCount || travel > farT || transmittance < 0.018)
                    {
                        break;
                    }

                    float3 samplePosition = ro + rd * travel;
                    float density = densityField(samplePosition);
                    maximumDensity = max(maximumDensity, density);
                    if (density > 0.012)
                    {
                        float sunOpticalDepth = 0.0;
                        float3 lightPosition = samplePosition;
                        [unroll(1)]
                        for (int lightStep = 0; lightStep < 1; ++lightStep)
                        {
                            lightPosition += sunDir * 760.0;
                            sunOpticalDepth += lightDensity(lightPosition) * 0.78;
                        }

                        float directSunlight = exp(-sunOpticalDepth * 1.85);
                        float multipleScatter = exp(-sunOpticalDepth * 0.52);
                        float sunlight = saturate(directSunlight * 0.88 + multipleScatter * 0.12);
                        float heightLight = saturate(samplePosition.y / 7200.0);
                        float normalizedDensity = saturate(density / max(_Density, 0.001));
                        float edgeLight = lerp(1.42, 0.42, normalizedDensity);
                        float powder = 1.0 - exp(-density * stepLength * 0.0021);
                        float baseIllumination = lerp(0.42, 1.08, smoothstep(0.05, 0.78, heightLight));
                        float rimLight = pow(sunlight, 3.0) * pow(1.0 - normalizedDensity, 2.0);
                        float localLighting = saturate(
                            pow(sunlight, 1.08) * 0.86
                            + rimLight * 0.22
                            + (1.0 - normalizedDensity) * 0.10);
                        localLighting = saturate(
                            localLighting
                            * phase
                            * edgeLight
                            * lerp(0.76, 1.0, powder)
                            * baseIllumination);
                        float extinction = density * stepLength * 0.00052;
                        float alpha = 1.0 - exp(-extinction);
                        float weight = transmittance * alpha;
                        if (accumulatedWeight < 0.0001)
                        {
                            float crossing = saturate(
                                (0.012 - previousDensity)
                                / max(density - previousDensity, 0.0001));
                            firstCloudPosition = lerp(
                                samplePosition - rd * stepLength,
                                samplePosition,
                                crossing);
                        }
                        accumulatedWeight += weight;
                        weightedLighting += weight * localLighting;
                        weightedHeight += weight * heightLight;
                        weightedDensity += weight * normalizedDensity;
                        transmittance *= 1.0 - alpha;
                    }
                    previousDensity = density;
                    travel += stepLength;
                }

                if (_DebugDensity > 0.5)
                {
                    float mask = saturate(maximumDensity * 1.8);
                    return lerp(background, float3(0.92, 0.03, 0.78), mask);
                }

                float3 windOffset = float3(_FlightTime * 5.5, 0.0, _FlightTime * 2.0);
                float cameraDensity = densityField(ro);
                float insideCloud = smoothstep(0.035, 0.34, cameraDensity);
                if (accumulatedWeight < 0.002)
                {
                    if (insideCloud < 0.001)
                    {
                        return background;
                    }
                    float4 emptyRayFog = interiorFogLayer(ro, rd, windOffset);
                    return lerp(background, emptyRayFog.rgb, insideCloud * emptyRayFog.a);
                }

                float inverseWeight = 1.0 / accumulatedWeight;
                float averageLighting = weightedLighting * inverseWeight;
                float averageHeight = weightedHeight * inverseWeight;
                float averageDensity = weightedDensity * inverseWeight;
                float3 reliefCoordinates =
                    (firstCloudPosition + windOffset * 0.42)
                    * float3(0.00058, 0.00046, 0.00058)
                    + 27.3;
                float reliefCenter = noise3(reliefCoordinates);
                const float reliefOffset = 0.17;
                float3 reliefGradient = float3(
                    noise3(reliefCoordinates + float3(reliefOffset, 0, 0)) - reliefCenter,
                    noise3(reliefCoordinates + float3(0, reliefOffset, 0)) - reliefCenter,
                    noise3(reliefCoordinates + float3(0, 0, reliefOffset)) - reliefCenter);
                float3 surfaceNormal = normalize(-rd - reliefGradient * 3.2);
                float surfaceSunlight = saturate(dot(surfaceNormal, sunDir) * 0.5 + 0.5);
                float microRelief = noise3(
                    (firstCloudPosition - windOffset * 0.18)
                    * float3(0.00118, 0.00094, 0.00118)
                    + 51.7);
                float surfaceVariation =
                    (reliefCenter - 0.5) * 0.82
                    + (microRelief - 0.5) * 0.22;
                float edgeBrightness = pow(saturate(1.0 - averageDensity), 1.35) * 0.24;
                float topBrightness = smoothstep(0.08, 0.78, averageHeight) * 0.24;
                float brightness = saturate(
                    averageLighting * 0.94
                    + edgeBrightness
                    + topBrightness
                    + (surfaceSunlight - 0.48) * 0.52
                    + surfaceVariation * 0.62
                    - 0.13);
                float litAmount = smoothstep(0.12, 0.66, brightness);
                float3 shadowColor = lerp(float3(0.014, 0.017, 0.023), float3(0.075, 0.086, 0.105), averageHeight);
                float3 litColor = float3(1.02, 1.00, 0.96) * lerp(0.80, 1.08, averageHeight);
                float3 cloudColor = lerp(shadowColor, litColor, litAmount);
                cloudColor += float3(1.0, 0.86, 0.64) * pow(brightness, 5.0) * 0.10;
                float cloudAlpha = smoothstep(0.008, 0.50, accumulatedWeight);
                float3 composited = lerp(background, cloudColor, cloudAlpha);

                if (insideCloud > 0.001)
                {
                    float4 interiorFog = interiorFogLayer(ro, rd, windOffset);
                    composited = lerp(composited, interiorFog.rgb, insideCloud * interiorFog.a);
                }
                return composited;
            }

            float rainStreakLayer(float2 uv, float scale, float speed, float seedOffset)
            {
                // Screen-aligned streaks are only the near part of the rain
                // field. Slant and independent scales prevent a regular comb
                // while remaining inexpensive enough for iPhone Metal.
                float2 slanted = uv;
                slanted.x += slanted.y * 0.115;
                float columnCoordinate = slanted.x * scale;
                float column = floor(columnCoordinate);
                float lineDistance = abs(frac(columnCoordinate) - 0.5);
                float streakLine = 1.0 - smoothstep(0.035, 0.18, lineDistance);
                float columnSeed = hash31(float3(column, seedOffset, 19.7));
                float active = smoothstep(0.70, 0.91, columnSeed);
                float fall = frac(
                    uv.y * lerp(8.0, 14.0, frac(scale * 0.071))
                    + _FlightTime * speed
                    + columnSeed * 7.0);
                float streak = smoothstep(0.32, 0.96, fall)
                    * (1.0 - smoothstep(0.965, 1.0, fall));
                return streakLine * active * streak;
            }

            float3 applyRain(float3 color, float2 uv, float3 rd, float cloudPresence)
            {
                float horizonAndGround = 1.0 - smoothstep(0.22, 0.72, rd.y);
                // Rain must originate from the cloud deck, not from the clear
                // upper sky.  The lower-screen term approximates the region
                // beneath the visible cloud base while cloudPresence prevents
                // detached streaks in gaps between cells.
                float belowCloudBase = 1.0 - smoothstep(0.64, 0.90, uv.y);
                float rainSource = smoothstep(0.08, 0.42, cloudPresence);
                float rainAmount = saturate(_RainStrength)
                    * horizonAndGround
                    * belowCloudBase
                    * rainSource;
                if (rainAmount <= 0.001)
                {
                    return color;
                }

                float broadCurtain = smoothstep(
                    0.42,
                    0.74,
                    noise3(float3(rd.xz * 7.5, _FlightTime * 0.035)));
                float curtain = broadCurtain * rainAmount;
                float nearDrops =
                    rainStreakLayer(uv, 174.0, 4.8, 3.1)
                    + rainStreakLayer(uv + float2(0.071, 0.13), 113.0, 3.7, 11.9) * 0.58;
                nearDrops = saturate(nearDrops) * rainAmount;
                float3 rainShadow = color * float3(0.54, 0.65, 0.78);
                color = lerp(color, rainShadow, curtain * 0.32 + rainAmount * 0.10);
                color += float3(0.50, 0.67, 0.82) * nearDrops * 0.48;
                return color;
            }

            float3 satelliteBackground(float2 uv)
            {
                float2 relative = uv - 0.5;
                float angle = radians(_Heading);
                float sineAngle = sin(angle);
                float cosineAngle = cos(angle);
                float2 rotated = float2(
                    relative.x * cosineAngle + relative.y * sineAngle,
                    -relative.x * sineAngle + relative.y * cosineAngle);
                float2 mapUV = _MapCenter + rotated * _MapSpan;
                float3 arcGISColor = tex2D(
                    _EWArcGISBasemap,
                    saturate(mapUV)).rgb;
                return arcGISColor;
            }

            float4 Frag(Varyings input) : SV_Target
            {
                float3 background = tex2D(_CameraOpaqueTexture, input.uv).rgb;
                background = saturate(pow(max(background, 0.0), 0.86) * 1.12);
                background = lerp(
                    background,
                    satelliteBackground(input.uv),
                    _SatelliteBackgroundStrength);
                if (_OverlayStrength <= 0.001)
                {
                    return float4(background, 0.0);
                }

                float2 ndc = input.uv * 2.0 - 1.0;
                float tangent = tan(_VerticalFov * 0.5);
                float3 cameraRay = normalize(float3(ndc.x * _Aspect * tangent, ndc.y * tangent, 1.0));
                float3 worldRay = normalize(mul((float3x3)_CameraToWorld, cameraRay));
                float3 sunDir = normalize(_SunDirection.xyz);
                float backgroundLuminance = dot(background, float3(0.2126, 0.7152, 0.0722));
                float skySupport =
                    smoothstep(-0.34, 0.16, worldRay.y)
                    * (1.0 - smoothstep(0.16, 0.48, backgroundLuminance));
                background = lerp(
                    background,
                    skyColor(worldRay, sunDir),
                    skySupport * 0.82);
                float3 cloudComposite = raymarchCloud(
                    _CameraPosition,
                    worldRay,
                    background,
                    input.positionCS.xy);
                float cloudPresence = saturate(
                    length(cloudComposite - background) * 1.8
                    + _Coverage * 0.12);
                float3 color = saturate(cloudComposite);
                color = applyRain(color, input.uv, worldRay, cloudPresence);
                return float4(color, saturate(_OverlayStrength));
            }
            ENDHLSL
        }
    }

    // x86_64 iOS Simulator does not expose the 3D texture feature set used by
    // the device raymarch above. This lightweight fallback keeps visual QA of
    // cloud approach and rainfall possible without changing the Metal path.
    SubShader
    {
        Tags { "Queue"="Transparent+100" "RenderType"="Transparent" }
        Cull Off
        ZWrite Off
        ZTest Always
        Blend SrcAlpha OneMinusSrcAlpha

        Pass
        {
            HLSLPROGRAM
            #pragma target 2.0
            #pragma vertex VertFallback
            #pragma fragment FragFallback
            #include "UnityCG.cginc"

            struct FallbackAttributes
            {
                float4 positionOS : POSITION;
                float2 uv : TEXCOORD0;
            };

            struct FallbackVaryings
            {
                float4 positionCS : SV_POSITION;
                float2 uv : TEXCOORD0;
            };

            sampler2D _CameraOpaqueTexture;
            sampler2D _StormReference;
            sampler2D _EWArcGISBasemap;
            float _Coverage;
            float _Density;
            float _OverlayStrength;
            float _RainStrength;
            float _FlightTime;
            float2 _MapCenter;
            float2 _MapSpan;
            float _Heading;
            float _ShowcaseTime;
            float _SatelliteBackgroundStrength;

            FallbackVaryings VertFallback(FallbackAttributes input)
            {
                FallbackVaryings output;
                output.positionCS = UnityObjectToClipPos(input.positionOS);
                output.uv = input.uv;
                return output;
            }

            float fallbackHash(float2 p)
            {
                return frac(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
            }

            float fallbackNoise(float2 p)
            {
                float2 i = floor(p);
                float2 f = frac(p);
                f = f * f * (3.0 - 2.0 * f);
                float a = fallbackHash(i);
                float b = fallbackHash(i + float2(1, 0));
                float c = fallbackHash(i + float2(0, 1));
                float d = fallbackHash(i + float2(1, 1));
                return lerp(lerp(a, b, f.x), lerp(c, d, f.x), f.y);
            }

            float fallbackFBM(float2 p)
            {
                float value = fallbackNoise(p) * 0.56;
                value += fallbackNoise(p * 2.03 + 7.1) * 0.29;
                value += fallbackNoise(p * 4.07 + 19.4) * 0.15;
                return value;
            }

            float fallbackRain(float2 uv, float columns, float speed, float offset)
            {
                float2 slanted = uv;
                slanted.x += slanted.y * 0.12;
                float x = slanted.x * columns;
                float column = floor(x);
                float streakLine = 1.0 - smoothstep(0.035, 0.18, abs(frac(x) - 0.5));
                float seed = fallbackHash(float2(column, offset));
                float active = smoothstep(0.72, 0.92, seed);
                float fall = frac(uv.y * 11.0 + _FlightTime * speed + seed * 6.0);
                return streakLine * active * smoothstep(0.38, 0.94, fall)
                    * (1.0 - smoothstep(0.96, 1.0, fall));
            }

            float3 fallbackSatelliteBackground(float2 uv)
            {
                float2 relative = uv - 0.5;
                float angle = radians(_Heading);
                float sineAngle = sin(angle);
                float cosineAngle = cos(angle);
                float2 rotated = float2(
                    relative.x * cosineAngle + relative.y * sineAngle,
                    -relative.x * sineAngle + relative.y * cosineAngle);
                float2 mapUV = _MapCenter + rotated * _MapSpan;
                float3 arcGISColor = tex2D(
                    _EWArcGISBasemap,
                    saturate(mapUV)).rgb;
                return arcGISColor;
            }

            float4 FragFallback(FallbackVaryings input) : SV_Target
            {
                float3 background = tex2D(_CameraOpaqueTexture, input.uv).rgb;
                background = lerp(
                    background,
                    fallbackSatelliteBackground(input.uv),
                    _SatelliteBackgroundStrength);
                if (_OverlayStrength <= 0.001)
                {
                    return float4(background, 0.0);
                }

                float2 wind = float2(_FlightTime * 0.012, _FlightTime * 0.004);
                float broad = fallbackFBM(input.uv * float2(3.4, 4.7) + wind);
                float billow = fallbackFBM(input.uv * float2(8.2, 10.1) - wind * 0.47);
                float threshold = lerp(0.68, 0.44, _Coverage);
                float cloud = smoothstep(threshold - 0.08, threshold + 0.10,
                    broad * 0.68 + billow * 0.32);
                float verticalLight = lerp(0.62, 1.08, input.uv.y);
                float3 cloudColor = lerp(
                    float3(0.10, 0.13, 0.18),
                    float3(0.98, 0.98, 0.95),
                    saturate(billow * verticalLight));
                float cloudAlpha = cloud * saturate(_Density * 0.82);
                float3 color = lerp(background, cloudColor, cloudAlpha);

                float2 overheadUV = saturate(input.uv + float2(0.0, 0.16));
                float overheadBroad = fallbackFBM(overheadUV * float2(3.4, 4.7) + wind);
                float overheadBillow = fallbackFBM(overheadUV * float2(8.2, 10.1) - wind * 0.47);
                float overheadCloud = smoothstep(
                    threshold - 0.08,
                    threshold + 0.10,
                    overheadBroad * 0.68 + overheadBillow * 0.32);
                float belowCloudBase = 1.0 - smoothstep(0.64, 0.90, input.uv.y);
                float rainRegion = belowCloudBase
                    * smoothstep(0.10, 0.48, max(cloud, overheadCloud));

                float rain = saturate(
                    fallbackRain(input.uv, 172.0, 4.7, 3.1)
                    + fallbackRain(input.uv + float2(0.07, 0.13), 109.0, 3.6, 11.9) * 0.55);
                rain *= saturate(_RainStrength) * rainRegion;
                color = lerp(
                    color,
                    color * float3(0.56, 0.67, 0.80),
                    _RainStrength * rainRegion * 0.18);
                color += float3(0.48, 0.66, 0.82) * rain * 0.46;
                return float4(saturate(color), saturate(_OverlayStrength));
            }
            ENDHLSL
        }
    }
}
