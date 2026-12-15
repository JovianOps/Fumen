#[compute]
#version 450
#define FUMEN_GLSL
#define FUMEN_GBUFFER

#include "fumen_godot.h"

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 1, binding = 2) uniform sampler2D color_tex;
layout(set = 1, binding = 3) uniform sampler3D voxel_tex; // linear + repeat
layout(set = 1, binding = 4, rgba16f) uniform writeonly image2D out_trace;
layout(set = 1, binding = 5) uniform sampler3D voxel_tex_coarse;

vec3 Fumen_Color(vec2 uv) { return textureLod(color_tex, uv, 0.0).rgb; }
vec4 Fumen_Voxel(vec3 uvw, int cascade)
{
    return cascade == 0 ? textureLod(voxel_tex, uvw, 0.0) : textureLod(voxel_tex_coarse, uvw, 0.0);
}

#include "core/fumen_lang.h"
#include "core/fumen_trace.h"

void main()
{
    ivec2 id = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(id, ivec2(frame.texel.zw)))) return;
    vec2 uv = (vec2(id) + 0.5) * frame.texel.xy;

    FumenTraceParams p;
    p.pixel = vec2(id);
    p.frame = frame.misc.x;
    p.rays = int(frame.params2.x);
    p.steps = int(frame.params2.y);
    p.maxDistance = frame.params.z;
    p.thickness = frame.params.w;
    p.worldSteps = int(frame.voxel_params.w);
    p.voxelSize = frame.voxel_params.x;
    p.voxelMin = frame.voxel_bounds.xyz;
    p.voxelExtent = frame.voxel_bounds.w;
    p.voxelUVWOffset = vec3(0.0); // positions are absolute world space
    p.coarseVoxelMin = frame.voxel_bounds_coarse.xyz;
    p.coarseVoxelExtent = frame.voxel_bounds_coarse.w;
    p.coarseVoxelSize = frame.voxel_params_coarse.x;
    p.coarseVoxelUVWOffset = vec3(0.0);
    imageStore(out_trace, id, Fumen_Trace(uv, p));
}
