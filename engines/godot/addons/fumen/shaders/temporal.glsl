#[compute]
#version 450
#define FUMEN_GLSL

#include "fumen_godot.h"

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 1, binding = 0) uniform sampler2D trace_tex;    // nearest
layout(set = 1, binding = 1) uniform sampler2D history_tex;  // linear
layout(set = 1, binding = 2) uniform sampler2D velocity_tex; // nearest, uv-space motion (current - previous)
layout(set = 1, binding = 3, rgba16f) uniform writeonly image2D out_history;

vec4 Fumen_TraceAt(vec2 uv) { return textureLod(trace_tex, uv, 0.0); }
vec4 Fumen_HistoryAt(vec2 uv) { return textureLod(history_tex, uv, 0.0); }
vec2 Fumen_PrevUV(vec2 uv) { return uv - textureLod(velocity_tex, uv, 0.0).xy; }

#include "core/fumen_lang.h"
#include "core/fumen_temporal.h"

void main()
{
    ivec2 id = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(id, ivec2(frame.texel.zw)))) return;
    vec2 uv = (vec2(id) + 0.5) * frame.texel.xy;
    imageStore(out_history, id, Fumen_Temporal(uv, frame.texel.xy, frame.params2.z, frame.misc.y > 0.5));
}
