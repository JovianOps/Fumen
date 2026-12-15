// Fumen composite: add bounce light, apply screen-space AO. Pure functions, no adapter hooks.
// Include after fumen_lang.h.
#ifndef FUMEN_COMPOSITE
#define FUMEN_COMPOSITE

// Use when the engine has an albedo / base color buffer (deferred).
float3 Fumen_CompositeWithAlbedo(float3 color, float3 albedo, float4 gi, float intensity, float aoStrength)
{
    return color * (1.0 - gi.a * aoStrength) + albedo * gi.rgb * intensity;
}

// Forward renderers have no albedo buffer: the lit color's chroma stands in for it.
float3 Fumen_Composite(float3 color, float4 gi, float intensity, float aoStrength)
{
    float3 albedo = color / max(max(max(color.r, color.g), color.b), 0.001) * 0.5;
    return Fumen_CompositeWithAlbedo(color, albedo, gi, intensity, aoStrength);
}

#endif
