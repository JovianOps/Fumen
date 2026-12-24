// Fumen surface cache: the scene as voxel faces in nested camera-centered windows.
// Every voxel keeps up to six surfaces, one per axis direction, so the two sides of a thin wall never
// share lighting. A distance grid lets rays skip empty space, and a hit reads the lighting already
// cached on that face. Include after fumen_lang.h, fumen_voxel.h and
// fumen_surface_pack.h. The adapter defines FUMEN_CASCADES and:
//   int   Fumen_Resolution()                              voxels per axis
//   int3  Fumen_CascadeOrigin(int c)                      window min corner, in voxels of cascade c
//   float Fumen_CascadeSize(int c)                        voxel size in world units, growing with c
//   int   Fumen_LoadDistance(int3 texel, int c)           output of Fumen_DistanceAxis; occupied = FUMEN_OCCUPIED + face bits
//   int   Fumen_LoadFace(int3 texel, int c, int face)     Fumen_PackFace value; 0 = no surface
//   int   Fumen_LoadRadiance(int3 texel, int c, int face) Fumen_PackRadiance value
//   float3 Fumen_Sky(float3 dir)                          radiance of rays that leave the scene
// Positions are in stable world space. texel is always wrapped (see fumen_voxel.h).
#ifndef FUMEN_SURFACE
#define FUMEN_SURFACE

#define FUMEN_TRACE_STEPS 64
#define FUMEN_PLANE_SLACK 0.2 // voxels
#define FUMEN_START_BIAS 0.3  // voxels between a surface and the rays that leave it

struct FumenHit
{
    bool hit;
    int face;    // surface that was hit; -1 = ran out of steps, which is black
    int cascade;
    int3 texel;
    int3 voxel;  // world voxel of the hit
    float t;     // world units
};

// Smallest cascade whose window holds p with `margin` voxels to spare. FUMEN_CASCADES when none does.
int Fumen_CascadeAt(float3 p, float margin)
{
    int n = Fumen_Resolution();
    FUMEN_LOOP for (int c = 0; c < FUMEN_CASCADES; c++)
    {
        float3 q = p / Fumen_CascadeSize(c) - float3(Fumen_CascadeOrigin(c));
        float hi = float(n) - margin;
        if (!Fumen_OutsideBox(q, float3(margin, margin, margin), float3(hi, hi, hi))) return c;
    }
    return FUMEN_CASCADES;
}

// ---- Tracing ----

float Fumen_AxisExit(float f, float d, float r)
{
    if (abs(d) < 0.000001) return 1000000.0;
    return d > 0.0 ? (r + 1.0 - f) / d : (r + f) / -d;
}

// Ray march. The grid holds the Chebyshev distance to the nearest surface, so each step leaves the largest empty
// cube around the ray and cannot step over a one-voxel wall. In a voxel with surfaces the ray is tested against
// their planes, so openings and floors keep their real shape even when a voxel is large.
FumenHit Fumen_SceneTrace(float3 origin, float3 dir, float maxT, int cascade)
{
    FumenHit h;
    h.hit = false;
    h.face = -1;
    h.cascade = cascade;
    h.texel = int3(0, 0, 0);
    h.voxel = int3(0, 0, 0);
    h.t = 0.0;
    int n = Fumen_Resolution();
    int front = 0; // faces the ray was in front of in the voxel before this one
    FUMEN_LOOP for (int k = 0; k < FUMEN_TRACE_STEPS; k++)
    {
        if (h.cascade >= FUMEN_CASCADES || h.t >= maxT) return h;
        float size = Fumen_CascadeSize(h.cascade);
        float3 q = (origin + dir * h.t) / size;
        int3 v = int3(floor(q));
        if (!Fumen_InWindow(v, Fumen_CascadeOrigin(h.cascade), n))
        {
            h.cascade++;
            continue;
        }
        h.texel = Fumen_Wrap(v, n);
        int d = Fumen_LoadDistance(h.texel, h.cascade);
        if (d >= FUMEN_OCCUPIED)
        {
            float3 local = q - float3(v) - float3(0.5, 0.5, 0.5);
            float3 inside = local + float3(0.5, 0.5, 0.5);
            float leave = min(min(Fumen_AxisExit(inside.x, dir.x, 0.0), Fumen_AxisExit(inside.y, dir.y, 0.0)), Fumen_AxisExit(inside.z, dir.z, 0.0));
            float best = 1000000.0;
            bool found = false;
            int ahead = 0;
            float stopped = 0.0;
            float chance = frac(sin(dot(local + dir * 3.0, float3(127.1, 311.7, 74.7))) * 4375.85);
            FUMEN_LOOP for (int f = 0; f < 6; f++)
            {
                if (((d >> f) & 1) == 0) continue;
                int word = Fumen_LoadFace(h.texel, h.cascade, f);
                float3 n = Fumen_FaceNormal(word, f);
                float along = dot(n, dir);
                float height = dot(n, local) - Fumen_FaceOffset(word); // above the surface where the ray enters
                if (along > -0.01) continue; // surfaces seen from behind do not block
                // Neighboring planes do not meet exactly, and moldings stand out from their wall, so a ray may already be
                // just below this one. When the voxel also holds the wall's other side, up to half the wall counts.
                float slack = FUMEN_PLANE_SLACK;
                if (((d >> (f ^ 1)) & 1) != 0)
                    slack = clamp((Fumen_FaceOffset(word) + Fumen_FaceOffset(Fumen_LoadFace(h.texel, h.cascade, f ^ 1))) * 0.5, 0.02, slack);
                float at = max(height / -along, 0.0);
                float solid = 1.0 - Fumen_FaceOpen(word);
                if (height >= -slack && solid == 1.0) ahead |= 1 << f;
                // In front of this surface one voxel ago and behind it now: the ray went through the seam between two
                // planes that do not meet. A few such rays reaching the sun would light a closed room.
                else if (height < -slack && ((front >> f) & 1) != 0) height = 0.0;
                if (height < -slack || height + along * leave > 0.04 || at >= best) continue; // 0.04: stored planes are rounded
                // Surfaces that fill part of the voxel stop part of the rays. Two of them, like the sides of a column or
                // a vault where it turns, cover different parts, so together they stop the sum.
                stopped += solid;
                if (chance >= stopped) continue;
                best = at;
                h.face = f;
                found = true;
            }
            if (found)
            {
                h.t += best * size;
                h.voxel = v;
                h.hit = h.t < maxT;
                return h;
            }
            d = 1;
            front = ahead;
        }
        else front = 0;
        float3 f01 = q - float3(v);
        float r = float(d - 1);
        float s = min(min(Fumen_AxisExit(f01.x, dir.x, r), Fumen_AxisExit(f01.y, dir.y, r)), Fumen_AxisExit(f01.z, dir.z, r));
        h.t += (s + 0.002) * size;
    }
    h.hit = true; // out of steps: treat as blocked instead of leaking sky
    return h;
}

float3 Fumen_HitRadiance(FumenHit h, float3 dir)
{
    if (!h.hit) return Fumen_Sky(dir);
    if (h.face < 0) return float3(0.0, 0.0, 0.0);
    return Fumen_UnpackRadiance(Fumen_LoadRadiance(h.texel, h.cascade, h.face));
}

// Radiance arriving at a visible surface point. jitter in 0..1 dithers the seam between cascades.
float3 Fumen_SurfaceTrace(float3 pos, float3 n, float3 dir, float jitter)
{
    int c = Fumen_CascadeAt(pos, 1.0 + 4.0 * jitter);
    if (c >= FUMEN_CASCADES) return Fumen_Sky(dir);
    FumenHit h = Fumen_SceneTrace(pos + n * (Fumen_CascadeSize(c) * FUMEN_START_BIAS), dir, 1000000.0, c);
    return Fumen_HitRadiance(h, dir);
}

// Instance of the voxelized surface at a visible point, or -1 when the scene does not hold it.
int Fumen_SurfaceInstance(float3 pos, float3 n)
{
    int c = Fumen_CascadeAt(pos, 1.0);
    if (c >= FUMEN_CASCADES) return -1;
    int face = Fumen_FaceOf(n);
    FUMEN_LOOP for (int k = 0; k < 3; k++)
    {
        float o = k == 0 ? 0.0 : (k == 1 ? -0.5 : 0.5);
        int3 v = int3(floor(pos / Fumen_CascadeSize(c) + n * o));
        int word = Fumen_LoadFace(Fumen_Wrap(v, Fumen_Resolution()), c, face);
        if (word != 0) return Fumen_FaceInstance(word);
    }
    return -1;
}

#endif
