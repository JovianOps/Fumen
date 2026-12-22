#[compute]
#version 450
#define FUMEN_GLSL
#define FUMEN_GBUFFER
#define FUMEN_VELOCITY_BINDING 2
#define FUMEN_TEMPORAL_INFO

#include "fumen_godot.h"

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 1, binding = 3) uniform sampler2D trace_tex;    // nearest
layout(set = 1, binding = 4) uniform sampler2D history_tex;  // linear
layout(set = 1, binding = 5, rgba16f) uniform writeonly image2D out_history;
layout(set = 1, binding = 6) uniform sampler2D info_tex;     // nearest; view depth, frames averaged
layout(set = 1, binding = 7, rg16f) uniform writeonly image2D out_info;
layout(push_constant, std430) uniform Push { vec4 settle; vec4 unused; } push; // x frames to average, y allowed spread

vec4 Fumen_TraceAt(vec2 uv) { return textureLod(trace_tex, uv, 0.0); }
vec4 Fumen_HistoryAt(vec2 uv) { return textureLod(history_tex, uv, 0.0); }
vec2 Fumen_HistoryInfo(vec2 uv) { return textureLod(info_tex, uv, 0.0).xy; }
float Fumen_CurrentDepth(vec2 uv) { return min(FUMEN_SCENE_DEPTH(uv), 65000.0); }
float Fumen_PrevDepth(vec2 uv) { return min((frame.prev_vp * vec4(Fumen_Position(uv), 1.0)).w, 65000.0); }

#include "core/fumen_lang.h"
#include "core/fumen_temporal.h"

void main()
{
    ivec2 id = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(id, ivec2(frame.texel.zw)))) return;
    vec2 uv = (vec2(id) + 0.5) * frame.texel.xy;
    vec2 info;
    imageStore(out_history, id, Fumen_TemporalSettle(uv, frame.texel.xy, push.settle.x, push.settle.y, frame.misc.y > 0.5, info));
    imageStore(out_info, id, vec4(info, 0.0, 0.0));
}
