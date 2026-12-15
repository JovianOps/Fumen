// Fumen denoise: edge-aware 8-tap blur weighted by depth and normals.
// Include after fumen_lang.h. The adapter defines, before including:
//   float4 Fumen_GIAt(float2 uv)       accumulated GI, point sampled
//   bool   Fumen_IsSky(float2 uv)
//   float3 Fumen_Position(float2 uv)
//   float3 Fumen_Normal(float2 uv)
//   float  Fumen_ViewDepth(float3 p)
#ifndef FUMEN_DENOISE
#define FUMEN_DENOISE

// texel = 1 / GI resolution. radius in GI pixels; 0 disables.
float4 Fumen_Denoise(float2 uv, float2 texel, float radius)
{
    float4 center = Fumen_GIAt(uv);
    if (radius <= 0.0 || Fumen_IsSky(uv)) return center;

    float depth = Fumen_ViewDepth(Fumen_Position(uv));
    float3 n = Fumen_Normal(uv);
    float4 sum = center;
    float wsum = 1.0;
    FUMEN_UNROLL for (int k = 0; k < 8; k++)
    {
        float a = float(k) * 0.785398163;
        float reach = ((k & 1) == 1) ? 2.0 : 1.0; // diagonals reach further
        float2 suv = uv + float2(cos(a), sin(a)) * (reach * radius) * texel;
        float wDepth = exp(-abs(Fumen_ViewDepth(Fumen_Position(suv)) - depth) / (0.05 * depth + 0.001));
        float wNormal = pow(saturate(dot(n, Fumen_Normal(suv))), 8.0);
        float w = wDepth * wNormal;
        sum += Fumen_GIAt(suv) * w;
        wsum += w;
    }
    return sum / wsum;
}

#endif
