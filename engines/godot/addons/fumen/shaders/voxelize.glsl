#[compute]
#version 450
#define FUMEN_GLSL

#include "fumen_godot.h"
#include "core/fumen_lang.h"
#include "core/fumen_voxel.h"

layout(local_size_x = 64) in;
layout(set = 1, binding = 0, std430) restrict readonly buffer Triangles { vec4 triangles[]; }; // 3 per triangle: local xyz, instance in the first w
layout(set = 1, binding = 1, std430) restrict readonly buffer Instances { vec4 instances[]; }; // 4 per instance: world rows 0-2, linear albedo
layout(set = 1, binding = 2, rgba8) uniform writeonly image3D geometry;
layout(set = 1, binding = 3, rgba8) uniform writeonly image3D geometry_normal;

void Fumen_WriteGeometry(ivec3 texel, vec3 albedo, vec3 normal)
{
    imageStore(geometry, texel, vec4(albedo, 1.0));
    imageStore(geometry_normal, texel, vec4(normal * 0.5 + 0.5, 1.0));
}

#include "core/fumen_voxelize.h"

vec3 ToWorld(vec4 local, int instance)
{
    vec4 p = vec4(local.xyz, 1.0);
    return vec3(dot(instances[instance * 4], p), dot(instances[instance * 4 + 1], p), dot(instances[instance * 4 + 2], p));
}

void main()
{
    int id = int(gl_GlobalInvocationID.x);
    if (id >= int(frame.misc.z)) return;
    vec4 t0 = triangles[id * 3];
    int instance = int(t0.w);
    Fumen_VoxelizeTriangle(ToWorld(t0, instance), ToWorld(triangles[id * 3 + 1], instance), ToWorld(triangles[id * 3 + 2], instance),
                           instances[instance * 4 + 3].rgb, frame.voxel_params.x, ivec3(frame.voxel_origin.xyz), int(frame.voxel_params.y));
}
