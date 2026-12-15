#[compute]
#version 450
#define FUMEN_GLSL

#include "fumen_godot.h"

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
layout(set = 1, binding = 0, rgba8) uniform writeonly image3D geometry;
layout(set = 1, binding = 1, rgba8) uniform writeonly image3D geometry_normal;

void main()
{
    ivec3 id = ivec3(gl_GlobalInvocationID);
    if (any(greaterThanEqual(id, ivec3(int(frame.voxel_params.y))))) return;
    imageStore(geometry, id, vec4(0.0));
    imageStore(geometry_normal, id, vec4(0.0));
}
