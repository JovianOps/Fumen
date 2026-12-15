#[compute]
#version 450
#define FUMEN_GLSL
#define FUMEN_GBUFFER

#include "fumen_godot.h"
#include "core/fumen_lang.h"
#include "core/fumen_voxel.h"

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 1, binding = 2) uniform sampler2D color_tex;
layout(set = 1, binding = 3, rgba16f) uniform image3D voxels;

void main()
{
    ivec2 id = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(id, ivec2(frame.texel.zw)))) return;
    vec2 uv = (vec2(id) + 0.5) * frame.texel.xy;
    if (Fumen_IsSky(uv)) return;

    ivec3 t;
    if (Fumen_VoxelTexel(Fumen_Position(uv), frame.voxel_params.x, ivec3(frame.voxel_origin.xyz), int(frame.voxel_params.y), t))
        imageStore(voxels, t, Fumen_VoxelValue(textureLod(color_tex, uv, 0.0).rgb));
}
