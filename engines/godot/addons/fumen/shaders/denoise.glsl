#[compute]
#version 450
#define FUMEN_GLSL
#define FUMEN_GBUFFER
#define FUMEN_GEOMETRY_BINDING 4

#include "fumen_godot.h"

layout(local_size_x = 8, local_size_y = 8) in;
layout(push_constant, std430) uniform Push { vec4 radius; vec4 unused; } push; // x radius in pixels, y 1 = scale it by the alpha channel (reflections)
layout(set = 1, binding = 2) uniform sampler2D gi_tex; // nearest
layout(set = 1, binding = 3, rgba16f) uniform writeonly image2D out_gi;

vec4 Fumen_GIAt(vec2 uv) { return textureLod(gi_tex, uv, 0.0); }

#include "core/fumen_lang.h"
#include "core/fumen_denoise.h"

void main()
{
    ivec2 id = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(id, ivec2(frame.texel.zw)))) return;
    vec2 uv = (vec2(id) + 0.5) * frame.texel.xy;
    float radius = push.radius.x * (push.radius.y > 0.5 ? min(Fumen_GIAt(uv).a * 3.0, 1.0) : 1.0);
    imageStore(out_gi, id, Fumen_Denoise(uv, frame.texel.xy, radius));
}
