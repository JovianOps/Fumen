// Fumen voxel radiance cache: a camera-centered N^3 window over world voxels.
// Toroidal layout: world voxel v lives at texel Wrap(v, N), so moving the camera never copies data.
// texel rgb = radiance premultiplied by coverage, a = coverage. Pure functions; the adapter does the
// RW texture reads and writes. Include after fumen_lang.h.
#ifndef FUMEN_VOXEL
#define FUMEN_VOXEL

// Euclidean modulo. Floats avoid % on negative ints, which GLSL leaves undefined. Exact for |v| < 2^24.
int3 Fumen_Wrap(int3 v, int n)
{
    float3 fv = float3(v);
    float fn = float(n);
    return clamp(int3(fv - fn * floor(fv / fn)), 0, n - 1);
}

bool Fumen_InWindow(int3 v, int3 lo, int n)
{
    return v.x >= lo.x && v.y >= lo.y && v.z >= lo.z && v.x < lo.x + n && v.y < lo.y + n && v.z < lo.z + n;
}

// Per texel each frame: clear voxels that just scrolled into the window, decay the rest.
float4 Fumen_VoxelUpdate(float4 old, int3 texel, int3 origin, int3 prevOrigin, int n, bool reset, float decay)
{
    int3 v = origin + Fumen_Wrap(texel - origin, n); // world voxel this texel holds now
    if (reset || !Fumen_InWindow(v, prevOrigin, n)) return float4(0.0, 0.0, 0.0, 0.0);
    return old * decay;
}

// Per visible pixel: which texel its surface falls in. False outside the window.
// worldPos must be in stable world space (not camera-relative), or the cache smears as the camera moves.
bool Fumen_VoxelTexel(float3 worldPos, float voxelSize, int3 origin, int n, out int3 texel)
{
    int3 v = int3(floor(worldPos / voxelSize));
    texel = Fumen_Wrap(v, n);
    return Fumen_InWindow(v, origin, n);
}

// Value to store for an injected surface. Races between pixels in one voxel: last write wins.
float4 Fumen_VoxelValue(float3 radiance)
{
    return float4(min(radiance, float3(16.0, 16.0, 16.0)), 1.0);
}

// Lives here, not in fumen_voxel_light.h, because adapters call it while defining
// Fumen_GeometryCoverage, which fumen_voxel_light.h needs before it is included.
// For engines that voxelize from a signed distance field instead of triangles:
// 1 when the surface is within half a voxel of the center, fading to 0 at one voxel.
float Fumen_SDFCoverage(float distance, float voxelSize)
{
    return saturate(2.0 - 2.0 * abs(distance) / voxelSize);
}

#endif
