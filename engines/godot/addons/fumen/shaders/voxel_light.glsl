#[compute]
#version 450
#define FUMEN_GLSL

#include "fumen_godot.h"
#include "core/fumen_lang.h"
#include "core/fumen_voxel.h"

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
layout(set = 1, binding = 0, rgba16f) uniform image3D voxels;
layout(set = 1, binding = 1, rgba8) uniform readonly image3D geometry;
layout(set = 1, binding = 2, rgba8) uniform readonly image3D geometry_normal;

float Fumen_GeometryCoverage(ivec3 v)
{
    int n = int(frame.voxel_params.y);
    if (!Fumen_InWindow(v, ivec3(frame.voxel_origin.xyz), n)) return 0.0;
    return imageLoad(geometry, Fumen_Wrap(v, n)).a;
}

#include "core/fumen_voxel_light.h"

void main()
{
    int n = int(frame.voxel_params.y);
    ivec3 id = ivec3(gl_GlobalInvocationID);
    if (any(greaterThanEqual(id, ivec3(n)))) return;
    vec4 g = imageLoad(geometry, id);
    if (g.a <= 0.0) return;

    ivec3 o = ivec3(frame.voxel_origin.xyz);
    ivec3 v = o + Fumen_Wrap(id - o, n);
    vec3 normal = imageLoad(geometry_normal, id).xyz * 2.0 - 1.0;
    float shadow = Fumen_VoxelShadow(v, frame.sun_dir.xyz, int(frame.sun_dir.w));
    imageStore(voxels, id, Fumen_VoxelLight(imageLoad(voxels, id), g, normal, shadow, frame.sun_dir.xyz, frame.sun_color.rgb, frame.ambient.rgb));
}
