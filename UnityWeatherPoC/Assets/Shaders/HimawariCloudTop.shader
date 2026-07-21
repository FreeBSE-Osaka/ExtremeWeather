Shader "ExtremeWeather/HimawariCloudTop"
{
    Properties
    {
        _CloudMap ("Live Himawari Cloud Signal", 2D) = "black" {}
        _Opacity ("Opacity", Range(0, 1)) = 0.92
        _SunDirection ("Sun Direction", Vector) = (0.68, 0.69, -0.18, 0)
    }

    SubShader
    {
        Tags { "Queue"="Transparent+20" "RenderType"="Transparent" }
        Cull Off
        ZWrite Off
        ZTest LEqual
        Blend SrcAlpha OneMinusSrcAlpha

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
                float3 normalOS : NORMAL;
                float2 uv : TEXCOORD0;
            };

            struct Varyings
            {
                float4 positionCS : SV_POSITION;
                float3 normalWS : TEXCOORD0;
                float2 uv : TEXCOORD1;
                float3 viewWS : TEXCOORD2;
            };

            sampler2D _CloudMap;
            float4 _CloudMap_TexelSize;
            float4 _SunDirection;
            float _Opacity;

            float hash21(float2 p)
            {
                p = frac(p * float2(123.34, 456.21));
                p += dot(p, p + 45.32);
                return frac(p.x * p.y);
            }

            float valueNoise(float2 p)
            {
                float2 i = floor(p);
                float2 f = frac(p);
                f = f * f * (3.0 - 2.0 * f);
                float a = hash21(i);
                float b = hash21(i + float2(1, 0));
                float c = hash21(i + float2(0, 1));
                float d = hash21(i + float2(1, 1));
                return lerp(lerp(a, b, f.x), lerp(c, d, f.x), f.y);
            }

            Varyings Vert(Attributes input)
            {
                Varyings output;
                float3 worldPosition = mul(unity_ObjectToWorld, input.positionOS).xyz;
                output.positionCS = UnityWorldToClipPos(worldPosition);
                output.normalWS = UnityObjectToWorldNormal(input.normalOS);
                output.uv = input.uv;
                output.viewWS = normalize(_WorldSpaceCameraPos - worldPosition);
                return output;
            }

            float4 Frag(Varyings input, float facing : VFACE) : SV_Target
            {
                float2 texel = _CloudMap_TexelSize.xy;
                float4 centerObservation = tex2D(_CloudMap, input.uv);
                float4 observation =
                    tex2D(_CloudMap, input.uv + texel * float2(-1, -1))
                    + tex2D(_CloudMap, input.uv + texel * float2(0, -1))
                    + tex2D(_CloudMap, input.uv + texel * float2(1, -1))
                    + tex2D(_CloudMap, input.uv + texel * float2(-1, 0))
                    + tex2D(_CloudMap, input.uv)
                    + tex2D(_CloudMap, input.uv + texel * float2(1, 0))
                    + tex2D(_CloudMap, input.uv + texel * float2(-1, 1))
                    + tex2D(_CloudMap, input.uv + texel * float2(0, 1))
                    + tex2D(_CloudMap, input.uv + texel * float2(1, 1));
                observation /= 9.0;
                float signal = lerp(centerObservation.r, observation.r, 0.38);
                float cloudMask = lerp(centerObservation.a, observation.a, 0.42);
                float broadNoise = valueNoise(input.uv * float2(43.0, 38.0) + 7.3);
                float macroNoise = valueNoise(input.uv * float2(113.0, 101.0));
                float detailNoise = valueNoise(input.uv * float2(281.0, 257.0) + 19.7);
                float erosion =
                    lerp(0.74, 1.12, broadNoise)
                    * lerp(0.84, 1.12, macroNoise)
                    * lerp(0.94, 1.04, detailNoise);
                float alpha = smoothstep(0.045, 0.42, cloudMask)
                    * _Opacity
                    * erosion;
                clip(alpha - 0.015);

                float3 normal = normalize(input.normalWS) * (facing >= 0.0 ? 1.0 : -1.0);
                float3 sunDirection = normalize(_SunDirection.xyz);
                float diffuse = saturate(dot(normal, sunDirection) * 0.5 + 0.5);
                float forward = pow(saturate(dot(input.viewWS, sunDirection)), 8.0);
                float rim = pow(1.0 - saturate(dot(normal, input.viewWS)), 2.2);
                float underside = facing >= 0.0 ? 1.0 : 0.48;
                float light = (0.30 + diffuse * 0.62 + rim * 0.18 + forward * 0.10) * underside;
                float3 shadowColor = float3(0.10, 0.14, 0.22);
                float3 sunColor = float3(1.08, 1.05, 0.98);
                float3 color = lerp(shadowColor, sunColor, saturate(light));
                float billow = lerp(0.78, 1.10, broadNoise * 0.54 + macroNoise * 0.46);
                float towerBrightness = pow(saturate(signal), 0.68);
                color *= lerp(0.68, 1.16, towerBrightness) * billow;
                return float4(color, saturate(alpha));
            }
            ENDHLSL
        }
    }
}
