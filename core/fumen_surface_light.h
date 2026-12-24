// Fumen surface cache lighting: relights one voxel face with the sun, local lights, emission and light
// bounced from the rest of the cache. Reading the cache back is what gives multiple bounces.
// Include after fumen_surface.h. The adapter defines:
//   float4 Fumen_Sun()                 xyz toward the sun, w = tangent of its angular radius
//   float3 Fumen_SunColor()            outgoing diffuse radiance = albedo * color * N.L
//   int    Fumen_LocalLightCount()
//   float3 Fumen_LocalLight(int i, float3 p, out float3 toLight, out float dist)
//                                      color * attenuation at p, same convention as Fumen_SunColor
//   float  Fumen_LocalLightRadius(int i)   size of the lamp in world units, 0 = point
//   float3 Fumen_Ambient()             flat ambient the engine already adds to visible surfaces, else 0
#ifndef FUMEN_SURFACE_LIGHT
#define FUMEN_SURFACE_LIGHT

struct FumenFaceLight
{
    float3 direct;
    float3 indirect;
};

// Random point on a unit sphere. Aiming shadow rays at it gives lights a size, so shadows soften with distance.
float3 Fumen_SphereDir(float2 u)
{
    float z = 1.0 - 2.0 * u.x;
    float r = sqrt(max(1.0 - z * z, 0.0));
    return float3(r * cos(6.2831853 * u.y), r * sin(6.2831853 * u.y), z);
}

float Fumen_Visible(float3 p, float3 dir, float maxT, int c)
{
    return Fumen_SceneTrace(p, dir, maxT, c).hit ? 0.0 : 1.0;
}

// Light a lit face sends on. Glossless materials do not exist: a clear 4% layer sends back part of the light arriving
// from all sides, whatever the paint under it: 8% when polished, 5% at roughness 0.5, 2% at 1. Without it polished dark
// floors bounce only half of what they should; with too much of it dark wood turns gray.
float Fumen_Layer(float roughness)
{
    return lerp(0.085, 0.018, saturate(roughness));
}

float3 Fumen_FaceRadiance(float3 albedo, float roughness, float3 light)
{
    return lerp(albedo, float3(1.0, 1.0, 1.0), Fumen_Layer(roughness)) * light;
}

// v: world voxel in cascade c. word: its Fumen_PackFace value. seed differs per face, frame changes the ray each update.
FumenFaceLight Fumen_LightFace(int3 v, int c, int face, int word, float2 seed, float frame, int rays)
{
    float size = Fumen_CascadeSize(c);
    float3 n = Fumen_FaceNormal(word, face);
    float3 axis = Fumen_FaceAxis(face);
    float3 side = Fumen_FaceAxis(face < 2 ? 2 : 0);
    float3 up = cross(axis, side);
    // Start on the surface, jittered over the face so shadow edges resolve over time.
    float2 j = Fumen_Noise2(seed + float2(11.0, 3.0), frame);
    float3 across = side * (j.x - 0.5) * 0.98 + up * (j.y - 0.5) * 0.98;
    float3 onPlane = across + axis * clamp((Fumen_FaceOffset(word) - dot(across, n)) / dot(axis, n), -0.5, 0.5);
    float3 p = (float3(v) + float3(0.5, 0.5, 0.5) + onPlane + n * FUMEN_START_BIAS) * size;

    FumenFaceLight o;
    o.direct = Fumen_Ambient();
    o.indirect = float3(0.0, 0.0, 0.0);

    float3 aim = Fumen_SphereDir(Fumen_Noise2(seed + float2(29.0, 17.0), frame));
    float3 sun = normalize(Fumen_Sun().xyz + aim * Fumen_Sun().w);
    float ndl = dot(n, sun);
    float3 sunColor = Fumen_SunColor();
    if (ndl > 0.0 && max(max(sunColor.r, sunColor.g), sunColor.b) > 0.0)
        o.direct += sunColor * (ndl * Fumen_Visible(p, sun, 1000000.0, c));

    int count = Fumen_LocalLightCount();
    FUMEN_LOOP for (int i = 0; i < count; i++)
    {
        float3 toLight;
        float dist;
        float3 color = Fumen_LocalLight(i, p, toLight, dist);
        float nl = dot(n, toLight);
        if (nl <= 0.0 || max(max(color.r, color.g), color.b) < 0.0005) continue;
        float3 target = toLight * dist + aim * Fumen_LocalLightRadius(i);
        float reach = max(length(target), 0.0001);
        o.direct += color * (nl * Fumen_Visible(p, target / reach, reach - size, c));
    }

    FUMEN_LOOP for (int r = 0; r < rays; r++)
    {
        float f = frame * float(rays) + float(r);
        float2 u = Fumen_Noise2(seed, f);
        float3 dir = Fumen_CosineDir(u, n);
        o.indirect += Fumen_HitRadiance(Fumen_SceneTrace(p, dir, 1000000.0, c), dir);
    }
    o.indirect /= float(max(rays, 1));
    return o;
}

#endif
