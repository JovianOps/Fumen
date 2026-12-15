#[compute]
#version 450
#define FUMEN_GLSL

#include "fumen_godot.h"
#include "core/fumen_lang.h"
#include "core/fumen_voxel.h"

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
layout(set = 1, binding = 0, rgba16f) uniform image3D voxels;

void main()
{
    int n = int(frame.voxel_params.y);
    ivec3 id = ivec3(gl_GlobalInvocationID);
    if (any(greaterThanEqual(id, ivec3(n)))) return;
    vec4 v = Fumen_VoxelUpdate(imageLoad(voxels, id), id, ivec3(frame.voxel_origin.xyz),
                               ivec3(frame.voxel_prev_origin.xyz), n, frame.voxel_origin.w > 0.5, frame.voxel_params.z);
    imageStore(voxels, id, v);
}
