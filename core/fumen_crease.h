// Fumen crease: puts small contact shadows back into the bounce light after denoising.
// The rays already see every joint, but the blur spreads that darkness over its neighborhood. Prepare the openness of
// each trace pixel, send it through the same filters as the light, and scale the light by sharp / filtered openness:
// joints get dark again, the average stays, and nothing is darkened twice.
// Include after fumen_lang.h. Uses the hooks of fumen_trace.h.
#ifndef FUMEN_CREASE
#define FUMEN_CREASE

#ifndef FUMEN_CREASE_TAPS
#define FUMEN_CREASE_TAPS 4
#endif

// 1 = open, 0 = closed in. radius in world units, spin 0..1 turns the pattern.
float Fumen_Openness(float2 uv, float radius, float spin)
{
    float3 p = Fumen_Position(uv);
    float3 n = Fumen_Normal(uv);
    float depth = Fumen_ViewDepth(p);
    // Footprint of the radius on screen, from a step across the view.
    float3 side = cross(n, abs(n.z) < 0.9 ? float3(0.0, 0.0, 1.0) : float3(1.0, 0.0, 0.0));
    side = normalize(side);
    float3 up = cross(side, n);
    float hidden = 0.0;
    FUMEN_UNROLL for (int k = 0; k < FUMEN_CREASE_TAPS; k++)
    {
        // Points on a disc on the surface, projected back to whatever is really there.
        float a = 6.2831853 * (float(k) * 0.618034 + spin);
        float r = radius * sqrt((float(k) + 0.5) / float(FUMEN_CREASE_TAPS));
        bool ok;
        float2 suv = Fumen_Project(p + (side * cos(a) + up * sin(a)) * r + n * (r * 0.35), ok);
        if (!ok || Fumen_Outside01(suv)) continue;
        float3 v = Fumen_Position(suv) - p;
        float d2 = dot(v, v);
        float rise = dot(v, n) - 0.002 * depth;
        if (rise > 0.0) hidden += rise / sqrt(d2 + 0.0001 * radius * radius) * saturate(2.0 - d2 / (radius * radius));
    }
    return 1.0 - saturate(hidden / float(FUMEN_CREASE_TAPS));
}

// Factor for filtered light. Limited, because both openness values are estimates.
float Fumen_CreaseScale(float sharp, float filtered)
{
    return clamp((sharp + 0.05) / (filtered + 0.05), 0.35, 1.5);
}

#endif
