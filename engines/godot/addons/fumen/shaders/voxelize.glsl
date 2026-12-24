#[compute]
#version 450
#define FUMEN_GLSL
// One workgroup per chunk of up to 64 triangles of one mesh instance.
#include "fumen_godot.h"
#include "core/fumen_lang.h"
#include "core/fumen_voxel.h"

layout(local_size_x = 64) in;
layout(push_constant, std430) uniform Push { ivec4 origin; ivec4 prev_origin; } push; // origin.w cascade
layout(set = 1, binding = 0, r32i) uniform iimage3D face_img;
layout(set = 1, binding = 1, r8ui) uniform writeonly uimage3D occupancy_img;
layout(set = 1, binding = 2, std430) restrict readonly buffer Vertices { float vertices[]; };
layout(set = 1, binding = 3, std430) restrict readonly buffer Indices { int indices[]; };
layout(set = 1, binding = 4, std430) restrict readonly buffer Chunks { ivec4 chunks[]; }; // first index, triangles, first vertex, instance
layout(set = 1, binding = 5, std430) restrict readonly buffer Instances { vec4 instances[]; };
layout(set = 1, binding = 6, r32i) uniform iimage3D coverage_img;

int instance;
bool two_sided;
float brightness; // 0 = no lamp

#include "core/fumen_surface_pack.h"

void WriteFace(ivec3 texel, vec3 normal, float offset, float coverage, int cells)
{
    int n = int(frame.scene.x);
    int slice = texel.z + Fumen_FaceOf(normal) * n;
    // Max keeps the winner stable when several triangles share a voxel.
    imageAtomicMax(face_img, ivec3(texel.x + push.origin.w * n, texel.y, slice), Fumen_PackFace(instance, brightness > 0.0, normal, offset, coverage));
    int filled = int(coverage * float(FUMEN_COVERAGE_ONE) + fract(dot(normal, vec3(97.31))));
    imageAtomicAdd(coverage_img, ivec3(texel.xy, slice), filled);
    imageAtomicOr(coverage_img, ivec3(texel.x + 2 * n, texel.y, slice), cells);
    if (brightness <= 0.0) return;
    imageAtomicAdd(coverage_img, ivec3(texel.x + n, texel.y, slice), filled);
    imageAtomicOr(coverage_img, ivec3(texel.x + 3 * n, texel.y, slice), cells);
    imageAtomicAdd(coverage_img, ivec3(texel.x + 4 * n, texel.y, slice), Fumen_LampLight(filled, brightness));
}

void Fumen_WriteSurface(ivec3 texel, vec3 normal, float offset, float coverage, int cells)
{
    WriteFace(texel, normal, offset, coverage, cells);
    if (two_sided) WriteFace(texel, -normal, -offset, coverage, cells);
    imageStore(occupancy_img, texel, uvec4(0));
}

#include "core/fumen_voxelize.h"

vec3 World(int index, int base)
{
    int i = (indices[index] + base) * 3;
    vec4 p = vec4(vertices[i], vertices[i + 1], vertices[i + 2], 1.0);
    return vec3(dot(instances[instance * 5], p), dot(instances[instance * 5 + 1], p), dot(instances[instance * 5 + 2], p));
}

void main()
{
    ivec4 chunk = chunks[gl_WorkGroupID.x];
    int t = int(gl_LocalInvocationID.x);
    if (t >= chunk.y) return;
    instance = chunk.w;
    two_sided = instances[instance * 5 + 4].w >= 2.0;
    brightness = Fumen_LampBrightness(instances[instance * 5 + 4].rgb);
    bool flip = instances[instance * 5 + 3].w < 0.0;
    int i = chunk.x + t * 3;
    vec3 a = World(i, chunk.z);
    vec3 b = World(i + (flip ? 2 : 1), chunk.z);
    vec3 c = World(i + (flip ? 1 : 2), chunk.z);
    Fumen_VoxelizeTriangle(a, b, c, frame.cascade[push.origin.w].w, push.origin.xyz, int(frame.scene.x));
}
