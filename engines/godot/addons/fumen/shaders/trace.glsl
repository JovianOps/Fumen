#[compute]
#version 450
#define FUMEN_GLSL
#define FUMEN_GBUFFER
#define FUMEN_VELOCITY_BINDING 3
#define FUMEN_GEOMETRY_BINDING 5
#define FUMEN_CONE_BINDING 6

#include "fumen_godot.h"
#include "core/fumen_lang.h"
#include "core/fumen_voxel.h"
#include "core/fumen_surface_pack.h"
#include "fumen_godot_scene.h"
#include "core/fumen_surface.h"
#include "core/fumen_cone.h"

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 1, binding = 2) uniform sampler2D color_tex; // last frame with GI once history is valid, else this frame
layout(set = 1, binding = 4, rgba16f) uniform writeonly image2D out_trace;

vec3 Fumen_Color(vec2 uv)
{
    if (frame.misc.y > 0.5) uv = Fumen_PrevUV(uv);
    return textureLod(color_tex, uv, 0.0).rgb;
}

// 0.3 is about the angle one ray stands for after denoising.
#define FUMEN_WORLD_TRACE(pos, n, dir, jitter) Fumen_SurfaceTraceFiltered(pos, n, dir, 0.3, jitter)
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
    p.worldSteps = int(frame.misc.z);
    imageStore(out_trace, id, Fumen_Trace(uv, p));
}
