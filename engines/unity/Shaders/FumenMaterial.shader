// Draws opaque objects once more with their base color, metallic and roughness and no lighting.
// Used as an override shader, so properties and keywords come from each object's own material.
Shader "Hidden/Fumen/Material"
{
    Properties
    {
        _BaseMap("Base Map", 2D) = "white" {}
        _BaseColor("Base Color", Color) = (1, 1, 1, 1)
        _MetallicGlossMap("Metallic", 2D) = "white" {}
        _Metallic("Metallic", Range(0, 1)) = 0
        _Smoothness("Smoothness", Range(0, 1)) = 0
        _Cutoff("Cutoff", Range(0, 1)) = 0.5
        _Cull("Cull", Float) = 2
    }
    SubShader
    {
        Tags { "RenderPipeline" = "UniversalPipeline" }
        Pass
        {
            ZWrite On ZTest LEqual Cull [_Cull] Blend Off

            HLSLPROGRAM
            #pragma target 4.5
            #pragma vertex Vert
            #pragma fragment Frag
            #pragma multi_compile_instancing
            #pragma multi_compile_local _ _ALPHATEST_ON
            #pragma multi_compile_local _ _METALLICSPECGLOSSMAP
            #include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/Core.hlsl"

            TEXTURE2D(_BaseMap);          SAMPLER(sampler_BaseMap);
            TEXTURE2D(_MetallicGlossMap); SAMPLER(sampler_MetallicGlossMap);
            CBUFFER_START(UnityPerMaterial)
            float4 _BaseMap_ST;
            float4 _BaseColor;
            float _Metallic, _Smoothness, _Cutoff;
            CBUFFER_END

            struct Attributes
            {
                float3 position : POSITION;
                float2 uv : TEXCOORD0;
                UNITY_VERTEX_INPUT_INSTANCE_ID
            };
            struct Varyings
            {
                float4 position : SV_POSITION;
                float2 uv : TEXCOORD0;
            };

            Varyings Vert(Attributes i)
            {
                UNITY_SETUP_INSTANCE_ID(i);
                Varyings o;
                o.position = TransformObjectToHClip(i.position);
                o.uv = TRANSFORM_TEX(i.uv, _BaseMap);
                return o;
            }

            void Frag(Varyings i, out float4 albedo : SV_Target0, out float2 material : SV_Target1)
            {
                float4 base = SAMPLE_TEXTURE2D(_BaseMap, sampler_BaseMap, i.uv) * _BaseColor;
            #if defined(_ALPHATEST_ON)
                clip(base.a - _Cutoff);
            #endif
                float2 ms = float2(_Metallic, _Smoothness);
            #if defined(_METALLICSPECGLOSSMAP)
                float4 map = SAMPLE_TEXTURE2D(_MetallicGlossMap, sampler_MetallicGlossMap, i.uv);
                ms = float2(map.r, map.a * _Smoothness);
            #endif
                albedo = float4(base.rgb, 1);
                material = float2(ms.x, 1 - ms.y);
            }
            ENDHLSL
        }
    }
    Fallback Off
}
