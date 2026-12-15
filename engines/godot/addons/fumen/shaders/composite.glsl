#[compute]
#version 450
#define FUMEN_GLSL

#include "fumen_godot.h"
#include "core/fumen_lang.h"
#include "core/fumen_composite.h"

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 1, binding = 0, rgba16f) uniform image2D color_img; // scene color, modified in place
layout(set = 1, binding = 1) uniform sampler2D gi_tex;           // linear, trace resolution

void main()
{
    ivec2 id = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(id, ivec2(frame.screen.zw)))) return;
    vec2 uv = (vec2(id) + 0.5) * frame.screen.xy;
    vec4 c = imageLoad(color_img, id);
    c.rgb = Fumen_Composite(c.rgb, textureLod(gi_tex, uv, 0.0), frame.params.x, frame.params.y);
    imageStore(color_img, id, c);
}
