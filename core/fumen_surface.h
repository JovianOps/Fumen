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

struct FumenHit
{
    bool hit;
    int face;    // surface that was hit; -1 = seen from behind, which is black
    int cascade;
    int3 texel;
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

// Voxel-exact ray march. The grid holds the Chebyshev distance to the nearest surface, so each step
// leaves the largest empty cube around the ray and cannot step over a one-voxel wall.
// Surfaces seen from behind are ignored for the first `escape` voxels, so a ray can leave its own surface.
FumenHit Fumen_SceneTrace(float3 origin, float3 dir, float maxT, float escape, int cascade)
{
    FumenHit h;
    h.hit = false;
    h.face = -1;
    h.cascade = cascade;
    h.texel = int3(0, 0, 0);
    h.t = 0.0;
    int n = Fumen_Resolution();
    float escapeT = cascade < FUMEN_CASCADES ? escape * Fumen_CascadeSize(cascade) : 0.0;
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
            float best = 0.02;
            FUMEN_LOOP for (int f = 0; f < 6; f++)
            {
                if (((d >> f) & 1) == 0) continue;
                float facing = -dot(Fumen_FaceNormal(Fumen_LoadFace(h.texel, h.cascade, f)), dir);
                if (facing > best)
                {
                    best = facing;
                    h.face = f;
                }
            }
            // A wall thinner than the voxel a ray starts in: the start may be on either side of it, so what the
            // ray would see is unknown. Black keeps the lit outside of a wall out of a closed room.
            if (k == 0 && h.face >= 0 && ((d >> (h.face ^ 1)) & 1) != 0)
            {
                h.face = -1;
                h.hit = true;
                return h;
            }
            h.hit = h.face >= 0 || h.t > escapeT;
            if (h.hit) return h;
            d = 1;
        }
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
    // Just over one voxel along the normal: past the voxel that holds this surface and possibly its other
    // side, even when the surface lies exactly on a voxel boundary.
    FumenHit h = Fumen_SceneTrace(pos + n * (Fumen_CascadeSize(c) * 1.02), dir, 1000000.0, 1.5, c);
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
