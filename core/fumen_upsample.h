// Fumen upsample: brings trace-resolution GI to full resolution without bleeding across edges.
// Include after fumen_lang.h. Uses the same adapter hooks as fumen_denoise.h.
#ifndef FUMEN_UPSAMPLE
#define FUMEN_UPSAMPLE

// Depth and normal at a GI texel center. Adapters that keep them at GI resolution can read those instead.
#ifndef FUMEN_GI_DEPTH
#define FUMEN_GI_DEPTH(uv) FUMEN_SCENE_DEPTH(uv)
#define FUMEN_GI_NORMAL(uv) Fumen_Normal(uv)
#endif

// The four texel centers around uv and their weights, to filter several textures with. size = GI resolution, texel = 1 / size.
void Fumen_UpsampleTaps(float2 uv, float2 size, float2 texel, out float4 us, out float4 vs, out float4 weights)
{
    float2 st = uv * size - float2(0.5, 0.5);
    float2 base = floor(st);
    float2 f = st - base;
    float depth = FUMEN_SCENE_DEPTH(uv);
    float3 n = Fumen_Normal(uv);
    us = float4(0.0, 0.0, 0.0, 0.0);
    vs = us;
    weights = us;
    FUMEN_UNROLL for (int k = 0; k < 4; k++)
    {
        float2 o = float2(float(k & 1), float(k >> 1));
        float2 suv = clamp((base + o + float2(0.5, 0.5)) * texel, texel * 0.5, float2(1.0, 1.0) - texel * 0.5);
        float w = (o.x > 0.5 ? f.x : 1.0 - f.x) * (o.y > 0.5 ? f.y : 1.0 - f.y) + 0.001;
        w *= exp(-abs(FUMEN_GI_DEPTH(suv) - depth) / (0.03 * depth + 0.001)) + 0.0001;
        w *= pow(saturate(dot(n, FUMEN_GI_NORMAL(suv))), 8.0) + 0.0001;
        us[k] = suv.x;
        vs[k] = suv.y;
        weights[k] = w;
    }
    weights /= dot(weights, float4(1.0, 1.0, 1.0, 1.0));
}

float4 Fumen_UpsampleWith(float4 us, float4 vs, float4 weights)
{
    float4 sum = float4(0.0, 0.0, 0.0, 0.0);
    FUMEN_UNROLL for (int k = 0; k < 4; k++) sum += Fumen_GIAt(float2(us[k], vs[k])) * weights[k];
    return sum;
}

float4 Fumen_Upsample(float2 uv, float2 size, float2 texel)
{
    float4 us;
    float4 vs;
    float4 weights;
    Fumen_UpsampleTaps(uv, size, texel, us, vs, weights);
    return Fumen_UpsampleWith(us, vs, weights);
}

#endif
