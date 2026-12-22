#[compute]
#version 450
#define FUMEN_GLSL
#define FUMEN_GBUFFER
// Packs normal and view depth at trace resolution. Rays and filters read them in one compact fetch.
#include "fumen_godot.h"
#include "core/fumen_lang.h"

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 1, binding = 2, rgba16f) uniform writeonly image2D out_geometry;

void main()
{
    ivec2 id = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(id, ivec2(frame.texel.zw)))) return;
    vec2 uv = (vec2(id) + 0.5) * frame.texel.xy;
    imageStore(out_geometry, id, vec4(Fumen_Normal(uv), min(FUMEN_SCENE_DEPTH(uv), 65000.0)));
}
