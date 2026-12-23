// Fumen composite: add bounce light, apply screen-space AO. Pure functions, no adapter hooks.
// Include after fumen_lang.h.
#ifndef FUMEN_COMPOSITE
#define FUMEN_COMPOSITE

// Use when the engine has an albedo / base color buffer (deferred).
float3 Fumen_CompositeWithAlbedo(float3 color, float3 albedo, float4 gi, float intensity, float aoStrength)
{
    return color * (1.0 - gi.a * aoStrength) + albedo * gi.rgb * intensity;
}

// Without an albedo buffer the lit color's chroma stands in for it. Black where nothing lights the surface,
// so prefer a real albedo: an albedo pass, or the surface cache (Fumen_SurfaceInstance).
float3 Fumen_GuessAlbedo(float3 color)
{
    float m = max(max(color.r, color.g), color.b);
    // Too dark to carry a hue: neutral gray, so unlit surfaces still receive bounce light.
    return lerp(float3(0.5, 0.5, 0.5), color / max(m, 0.00001) * 0.5, saturate(m * 200.0));
}

#endif
