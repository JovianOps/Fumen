Shader "Hidden/Fumen/SSGI"
{
    SubShader
    {
        Tags { "RenderPipeline" = "UniversalPipeline" }
        ZTest Always ZWrite Off Cull Off Blend Off

        HLSLINCLUDE
        #pragma target 3.5
        #pragma multi_compile_fragment _ _GBUFFER_NORMALS_OCT

        #include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/Core.hlsl"
        #include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/DeclareDepthTexture.hlsl"
        #include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/DeclareNormalsTexture.hlsl"

        TEXTURE2D(_FumenColor);
        TEXTURE2D(_FumenMotion);
        TEXTURE2D(_FumenTrace);
        TEXTURE2D(_FumenHistory);
        TEXTURE2D(_FumenGI);
        TEXTURE3D(_FumenVoxels);
        TEXTURE3D(_FumenVoxelsCoarse);

        float4x4 _FumenVP, _FumenInvVP, _FumenView;
        float4 _FumenParams;      // x intensity, y aoStrength, z maxDistance, w thickness
        float4 _FumenParams2;     // x raysPerPixel, y steps, z temporalBlend, w denoiseRadius
        float4 _FumenTexel;       // xy 1/traceSize, zw traceSize
        float4 _FumenVoxelParams; // x voxelSize, y resolution, z decay, w worldSteps (0 = fallback off)
        float4 _FumenVoxelBounds; // xyz window min corner (world), w window extent (world)
        float4 _FumenVoxelParamsCoarse;
        float4 _FumenVoxelBoundsCoarse;
        float _FumenFrame;
        float _FumenHistoryValid;

        // ---- Fumen core adapter (contract: core/*.h) ----
        bool Fumen_IsSky(float2 uv)
        {
            float raw = SampleSceneDepth(uv);
        #if UNITY_REVERSED_Z
            return raw <= 0.0;
        #else
            return raw >= 1.0;
        #endif
        }
        float3 Fumen_Position(float2 uv) { return ComputeWorldSpacePosition(uv, SampleSceneDepth(uv), _FumenInvVP); }
        float3 Fumen_Normal(float2 uv) { return normalize(SampleSceneNormals(uv)); }
        float3 Fumen_Color(float2 uv) { return SAMPLE_TEXTURE2D_LOD(_FumenColor, sampler_LinearClamp, uv, 0).rgb; }
        float2 Fumen_Project(float3 p, out bool ok)
        {
            ok = mul(_FumenVP, float4(p, 1)).w > 0;
            return ComputeNormalizedDeviceCoordinates(p, _FumenVP);
        }
        float Fumen_ViewDepth(float3 p) { return -mul(_FumenView, float4(p, 1)).z; }
        float4 Fumen_Voxel(float3 uvw, int cascade)
        {
            return cascade == 0
                ? SAMPLE_TEXTURE3D_LOD(_FumenVoxels, sampler_LinearRepeat, uvw, 0)
                : SAMPLE_TEXTURE3D_LOD(_FumenVoxelsCoarse, sampler_LinearRepeat, uvw, 0);
        }
        float4 Fumen_TraceAt(float2 uv) { return SAMPLE_TEXTURE2D_LOD(_FumenTrace, sampler_PointClamp, uv, 0); }
        float4 Fumen_HistoryAt(float2 uv) { return SAMPLE_TEXTURE2D_LOD(_FumenHistory, sampler_LinearClamp, uv, 0); }
        float2 Fumen_PrevUV(float2 uv) { return uv - SAMPLE_TEXTURE2D_LOD(_FumenMotion, sampler_PointClamp, uv, 0).xy; }
        float4 Fumen_GIAt(float2 uv) { return SAMPLE_TEXTURE2D_LOD(_FumenGI, sampler_PointClamp, uv, 0); }

        #include "Packages/com.fumen.ssgi/ShaderLibrary/Core/fumen_lang.hlsl"
        #include "Packages/com.fumen.ssgi/ShaderLibrary/Core/fumen_trace.hlsl"
        #include "Packages/com.fumen.ssgi/ShaderLibrary/Core/fumen_temporal.hlsl"
        #include "Packages/com.fumen.ssgi/ShaderLibrary/Core/fumen_denoise.hlsl"
        #include "Packages/com.fumen.ssgi/ShaderLibrary/Core/fumen_composite.hlsl"

        struct V2F
        {
            float4 pos : SV_POSITION;
            float2 uv  : TEXCOORD0;
        };

        V2F Vert(uint id : SV_VertexID)
        {
            V2F o;
            o.pos = GetFullScreenTriangleVertexPosition(id);
            o.uv = GetFullScreenTriangleTexCoord(id);
            return o;
        }

        float4 FragTrace(V2F i) : SV_Target
        {
            FumenTraceParams p;
            p.pixel = i.uv * _FumenTexel.zw;
            p.frame = _FumenFrame;
            p.rays = (int)_FumenParams2.x;
            p.steps = (int)_FumenParams2.y;
            p.maxDistance = _FumenParams.z;
            p.thickness = _FumenParams.w;
            p.worldSteps = (int)_FumenVoxelParams.w;
            p.voxelSize = _FumenVoxelParams.x;
            p.voxelMin = _FumenVoxelBounds.xyz;
            p.voxelExtent = _FumenVoxelBounds.w;
            p.voxelUVWOffset = 0; // positions are absolute world space
            p.coarseVoxelMin = _FumenVoxelBoundsCoarse.xyz;
            p.coarseVoxelExtent = _FumenVoxelBoundsCoarse.w;
            p.coarseVoxelSize = _FumenVoxelParamsCoarse.x;
            p.coarseVoxelUVWOffset = 0;
            return Fumen_Trace(i.uv, p);
        }

        float4 FragTemporal(V2F i) : SV_Target
        {
            return Fumen_Temporal(i.uv, _FumenTexel.xy, _FumenParams2.z, _FumenHistoryValid > 0.5);
        }

        float4 FragDenoise(V2F i) : SV_Target
        {
            return Fumen_Denoise(i.uv, _FumenTexel.xy, _FumenParams2.w);
        }

        float4 FragComposite(V2F i) : SV_Target
        {
            float4 color = SAMPLE_TEXTURE2D_LOD(_FumenColor, sampler_PointClamp, i.uv, 0);
            float4 gi = SAMPLE_TEXTURE2D_LOD(_FumenGI, sampler_LinearClamp, i.uv, 0);
            color.rgb = Fumen_Composite(color.rgb, gi, _FumenParams.x, _FumenParams.y);
            return color;
        }
        ENDHLSL

        Pass
        {
            Name "Fumen Trace"
            HLSLPROGRAM
            #pragma vertex Vert
            #pragma fragment FragTrace
            ENDHLSL
        }
        Pass
        {
            Name "Fumen Temporal"
            HLSLPROGRAM
            #pragma vertex Vert
            #pragma fragment FragTemporal
            ENDHLSL
        }
        Pass
        {
            Name "Fumen Denoise"
            HLSLPROGRAM
            #pragma vertex Vert
            #pragma fragment FragDenoise
            ENDHLSL
        }
        Pass
        {
            Name "Fumen Composite"
            HLSLPROGRAM
            #pragma vertex Vert
            #pragma fragment FragComposite
            ENDHLSL
        }
    }
    Fallback Off
}
