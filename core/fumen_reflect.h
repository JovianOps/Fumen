// Fumen reflections: one ray per pixel around the mirror direction, screen first, then the surface cache.
// Include after fumen_trace.h. Uses its hooks and:
//   #define FUMEN_WORLD_REFLECT(pos, n, dir, aperture, jitter) a float3 radiance, e.g. Fumen_SurfaceTraceFiltered
#ifndef FUMEN_REFLECT
#define FUMEN_REFLECT

// Specular weight of light averaged over the lobe (Karis, "Physically Based Shading on Mobile").
float3 Fumen_SpecularWeight(float3 f0, float roughness, float nov)
{
    float4 r = roughness * float4(-1.0, -0.0275, -0.572, 0.022) + float4(1.0, 0.0425, 1.04, -0.04);
    float a = min(r.x * r.x, exp2(-9.28 * nov)) * r.x + r.y;
    return f0 * (-1.04 * a + r.z) + float3(1.0, 1.0, 1.0) * (1.04 * a + r.w);
}

// How much of the reflection is traced. Rougher surfaces fade to the bounce light, which is as blurry as they are.
float Fumen_ReflectionShare(float roughness, float maxRoughness)
{
    return 1.0 - smoothstep(maxRoughness * 0.75, maxRoughness, roughness);
}

// Direction around the mirror direction, GGX distributed. The far tail is cut: it adds noise, not shape.
float3 Fumen_ReflectDir(float3 view, float3 n, float roughness, float2 u)
{
    float a = max(roughness * roughness, 0.0001);
    float y = u.y * 0.9;
    float c2 = (1.0 - y) / (1.0 + (a * a - 1.0) * y);
    float s = sqrt(max(1.0 - c2, 0.0));
    float phi = FUMEN_TWO_PI * u.x;
    float3 up = abs(n.y) < 0.999 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
    float3 t = normalize(cross(n, up));
    float3 h = t * (s * cos(phi)) + cross(n, t) * (s * sin(phi)) + n * sqrt(c2);
    float3 d = reflect(view, h);
    float below = dot(d, n);
    return below < 0.02 ? normalize(d - n * (2.0 * below - 0.04)) : d;
}

// rgb = reflected radiance, a = roughness (1 = not traced), which later sets the blur radius.
float4 Fumen_Reflect(float2 uv, FumenTraceParams p, float3 camera, float roughness, float maxRoughness)
{
    if (Fumen_IsSky(uv) || roughness >= maxRoughness) return float4(0.0, 0.0, 0.0, 1.0);
    float3 pos = Fumen_Position(uv);
    float3 n = Fumen_Normal(uv);
    float3 dir = Fumen_ReflectDir(normalize(pos - camera), n, roughness, Fumen_Noise2(p.pixel + float2(37.0, 17.0), p.frame));
    float jitter = Fumen_Noise(p.pixel + float2(29.0, 53.0), p.frame);
    float3 origin = pos + n * (0.002 * Fumen_ViewDepth(pos) + 0.001 * p.maxDistance);
    float2 suv;
    float3 c;
    if (Fumen_ScreenHit(origin, dir, p.maxDistance, p.thickness, p.steps, 4, jitter, suv) && dot(Fumen_Normal(suv), dir) < 0.1)
        c = Fumen_Color(suv);
    else
        c = p.worldSteps > 0 ? FUMEN_WORLD_REFLECT(pos, n, dir, roughness * roughness, jitter) : float3(0.0, 0.0, 0.0);
    return float4(min(c, float3(16.0, 16.0, 16.0)), roughness);
}

#endif
