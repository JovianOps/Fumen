// Fumen cone filtering (VXGI): pre-filtered voxels of the surface cache, read with the footprint of a cone.
// A classic cone marches through these voxels and leaks at every wall edge once they outgrow the wall. Here an
// exact ray finds the hit and only the lighting there is read filtered, which keeps walls tight.
// Include after fumen_surface.h. The adapter defines:
//   float4 Fumen_LoadCone(int cascade, int mip, float3 voxel, int face)   trilinear; rgb = radiance premultiplied
//       by a = coverage, seen from `face`. voxel is in voxels of that mip and wraps like the cascade.
// Each cascade has mip 0, filled with Fumen_ConeVoxel, and mip 1, merged from 2x2x2 with Fumen_ConeOver.
#ifndef FUMEN_CONE
#define FUMEN_CONE

// Coverage of one finest voxel seen from a face: solid when the wall has a side facing there or directly away.
// The far side of a wall is black, so light behind it stays behind it. bits = Fumen_LoadDistance value.
float4 Fumen_ConeVoxel(int bits, int face, float3 radiance)
{
    if (bits < FUMEN_OCCUPIED) return float4(0.0, 0.0, 0.0, 0.0);
    if (((bits >> face) & 1) != 0) return float4(radiance, 1.0);
    return float4(0.0, 0.0, 0.0, ((bits >> (face ^ 1)) & 1) != 0 ? 1.0 : 0.0);
}

// Two voxels in a row, seen from the front one.
float4 Fumen_ConeOver(float4 front, float4 back)
{
    return front + back * (1.0 - front.a);
}

// Radiance around a ray hit, averaged over a footprint of the given width.
float3 Fumen_HitFiltered(FumenHit h, float3 p, float3 dir, float width, float jitter)
{
    if (!h.hit || h.face < 0) return Fumen_HitRadiance(h, dir);
    // Coarser cascades are voxelized, not averaged: a small lamp there fills a whole voxel and gains energy.
    // Only the mip of the cascade that was hit is a true average.
    int c = h.cascade;
    int mip = log2(max(width / Fumen_CascadeSize(c), 1.0)) + jitter >= 1.0 ? 1 : 0;
    float size = Fumen_CascadeSize(c) * (mip == 1 ? 2.0 : 1.0);
    // Stay on the plane of voxels that holds the surface: the next one over is another wall or its back.
    float3 axis = abs(Fumen_FaceAxis(h.face));
    float3 v = p / size;
    float3 plane = floor(float3(h.voxel) / (mip == 1 ? 2.0 : 1.0)) + float3(0.5, 0.5, 0.5);
    v = lerp(v, plane, axis);
    float4 s = Fumen_LoadCone(c, mip, v, h.face);
    return s.a > 0.05 ? s.rgb / s.a : Fumen_HitRadiance(h, dir);
}

// Fumen_SurfaceTrace with a cone footprint. aperture = 2 * tan(half angle).
float3 Fumen_SurfaceTraceFiltered(float3 pos, float3 n, float3 dir, float aperture, float jitter)
{
    int c = Fumen_CascadeAt(pos, 1.0 + 4.0 * jitter);
    if (c >= FUMEN_CASCADES) return Fumen_Sky(dir);
    float3 origin = pos + n * (Fumen_CascadeSize(c) * FUMEN_START_BIAS);
    FumenHit h = Fumen_SceneTrace(origin, dir, 1000000.0, c);
    // Things thinner than a voxel or strongly curved do not fit their own voxels, so a ray can start inside them and
    // see their dark side. A hit this close on the same object is that error, not a reflection.
    float nearby = Fumen_CascadeSize(c) * 1.5;
    if (h.hit && h.face >= 0 && h.t < nearby && Fumen_FaceInstance(Fumen_LoadFace(h.texel, h.cascade, h.face)) == Fumen_SurfaceInstance(pos, n))
    {
        origin += dir * nearby;
        h = Fumen_SceneTrace(origin, dir, 1000000.0, c);
    }
    return Fumen_HitFiltered(h, origin + dir * h.t, dir, aperture * h.t, jitter);
}

#endif
