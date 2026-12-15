// Fumen voxel lighting: lights the geometry grid with the sun (shadowed by marching the grid) plus
// ambient, and merges it under the screen-injected radiance. Include after fumen_lang.h and fumen_voxel.h.
// The adapter defines:
//   float Fumen_GeometryCoverage(int3 worldVoxel)   geometry coverage there; 0 outside the window
#ifndef FUMEN_VOXEL_LIGHT
#define FUMEN_VOXEL_LIGHT

// Visibility toward the light from world voxel v, one voxel per step.
float Fumen_VoxelShadow(int3 v, float3 toLight, int steps)
{
    float3 p = float3(v) + float3(0.5, 0.5, 0.5) + toLight * 1.5; // skip the voxel's own surface
    float visibility = 1.0;
    FUMEN_LOOP for (int k = 0; k < steps; k++)
    {
        visibility *= 1.0 - Fumen_GeometryCoverage(int3(floor(p)));
        if (visibility < 0.05) return 0.0;
        p += toLight;
    }
    return visibility;
}

// Premultiplied "over": radiance the camera actually saw (injected from screen) wins, and lit geometry
// fills what it has not seen. Run every frame after inject. With decay d < 1 this converges to the lit
// value for unseen voxels and stays exact for seen ones.
//   sunColor: scaled so that outgoing diffuse radiance = albedo * sunColor * N.L (engine BRDF convention)
float4 Fumen_VoxelLight(float4 radiance, float4 geometry, float3 normal, float shadow,
                        float3 toLight, float3 sunColor, float3 ambient)
{
    if (geometry.a <= 0.0) return radiance;
    float3 lit = geometry.rgb * (sunColor * (saturate(dot(normal, toLight)) * shadow) + ambient);
    float4 g = float4(min(lit, float3(16.0, 16.0, 16.0)) * geometry.a, geometry.a);
    return radiance + (1.0 - radiance.a) * g;
}

// For engines that voxelize from a signed distance field instead of triangles:
// 1 when the surface is within half a voxel of the center, fading to 0 at one voxel.
float Fumen_SDFCoverage(float distance, float voxelSize)
{
    return saturate(2.0 - 2.0 * abs(distance) / voxelSize);
}

#endif
