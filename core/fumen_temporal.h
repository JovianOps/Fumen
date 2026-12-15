// Fumen temporal accumulation: reproject history, variance clip, blend.
// Include after fumen_lang.h. The adapter defines, before including:
//   float4 Fumen_TraceAt(float2 uv)     this frame's trace, point sampled
//   float4 Fumen_HistoryAt(float2 uv)   last frame's accumulated result, bilinear
//   float2 Fumen_PrevUV(float2 uv)      where this pixel was last frame (motion vectors or camera reprojection)
#ifndef FUMEN_TEMPORAL
#define FUMEN_TEMPORAL

// texel = 1 / trace resolution. blend = weight of the new frame.
float4 Fumen_Temporal(float2 uv, float2 texel, float blend, bool historyValid)
{
    float4 cur = Fumen_TraceAt(uv);
    float4 m1 = float4(0.0, 0.0, 0.0, 0.0);
    float4 m2 = float4(0.0, 0.0, 0.0, 0.0);
    FUMEN_UNROLL for (int y = -1; y <= 1; y++)
    {
        FUMEN_UNROLL for (int x = -1; x <= 1; x++)
        {
            float4 c = Fumen_TraceAt(uv + float2(float(x), float(y)) * texel);
            m1 += c;
            m2 += c * c;
        }
    }
    m1 /= 9.0;
    float4 sigma = sqrt(max(m2 / 9.0 - m1 * m1, float4(0.0, 0.0, 0.0, 0.0)));

    float2 prev = Fumen_PrevUV(uv);
    if (!historyValid || Fumen_Outside01(prev)) return cur;
    float4 hist = clamp(Fumen_HistoryAt(prev), m1 - 2.0 * sigma, m1 + 2.0 * sigma);
    return lerp(hist, cur, blend);
}

#endif
