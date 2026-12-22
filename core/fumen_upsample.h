// Fumen upsample: brings trace-resolution GI to full resolution without bleeding across edges.
// Include after fumen_lang.h. Uses the same adapter hooks as fumen_denoise.h.
#ifndef FUMEN_UPSAMPLE
#define FUMEN_UPSAMPLE

// size = GI resolution, texel = 1 / size.
float4 Fumen_Upsample(float2 uv, float2 size, float2 texel)
{
    float2 st = uv * size - float2(0.5, 0.5);
    float2 base = floor(st);
    float2 f = st - base;
    float depth = Fumen_ViewDepth(Fumen_Position(uv));
    float3 n = Fumen_Normal(uv);
    float4 sum = float4(0.0, 0.0, 0.0, 0.0);
    float wsum = 0.0;
    FUMEN_UNROLL for (int k = 0; k < 4; k++)
    {
        float2 o = float2(float(k & 1), float(k >> 1));
        float2 suv = clamp((base + o + float2(0.5, 0.5)) * texel, texel * 0.5, float2(1.0, 1.0) - texel * 0.5);
        float w = (o.x > 0.5 ? f.x : 1.0 - f.x) * (o.y > 0.5 ? f.y : 1.0 - f.y) + 0.001;
        w *= exp(-abs(Fumen_ViewDepth(Fumen_Position(suv)) - depth) / (0.03 * depth + 0.001)) + 0.0001;
        w *= pow(saturate(dot(n, Fumen_Normal(suv))), 8.0) + 0.0001;
        sum += Fumen_GIAt(suv) * w;
        wsum += w;
    }
    return sum / wsum;
}

#endif
