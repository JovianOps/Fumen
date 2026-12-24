#[compute]
#version 450
#define FUMEN_GLSL
#define FUMEN_GBUFFER

#include "fumen_godot.h"
#include "core/fumen_lang.h"
#include "core/fumen_voxel.h"
#include "core/fumen_surface_pack.h"
#include "fumen_godot_scene.h"
#include "core/fumen_surface.h"

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 1, binding = 2) uniform sampler2D gi_tex;           // nearest, trace resolution
layout(set = 1, binding = 3, rgba16f) uniform image2D color_img; // scene color, modified in place
layout(set = 1, binding = 4, rgba16f) uniform writeonly image2D out_lit; // result at trace resolution, read by next frame's rays
layout(set = 1, binding = 5) uniform sampler2D geometry_tex;     // written by prepare.glsl
#define FUMEN_GI_DEPTH(uv) textureLod(geometry_tex, uv, 0.0).w
#define FUMEN_GI_NORMAL(uv) textureLod(geometry_tex, uv, 0.0).xyz

layout(set = 1, binding = 6) uniform sampler2D reflection_tex;   // nearest, trace resolution

layout(set = 1, binding = 7) uniform sampler2D albedo_tex;       // unlit render of the same view, sRGB

bool reading_reflection = false;
vec4 Fumen_GIAt(vec2 uv) { return reading_reflection ? textureLod(reflection_tex, uv, 0.0) : textureLod(gi_tex, uv, 0.0); }

// Only the specular helpers are used here, so the tracing hooks stay empty.
#define FUMEN_WORLD_TRACE(pos, n, dir, jitter) vec3(0.0)
#define FUMEN_WORLD_REFLECT(pos, n, dir, aperture, jitter) vec3(0.0)
vec3 Fumen_Color(vec2 uv) { return vec3(0.0); }
#include "core/fumen_trace.h"
#include "core/fumen_reflect.h"

#include "core/fumen_composite.h"
#include "core/fumen_upsample.h"

bool Fumen_IsMetal(int instance) { return mod(instances[instance * 5 + 4].w, 2.0) > 0.5; }

int Fumen_NearbyMetal(vec3 pos, int instance)
{
    if (instance >= 0 && Fumen_IsMetal(instance)) return instance;
    int c = Fumen_CascadeAt(pos, 1.0);
    if (c >= FUMEN_CASCADES) return instance;
    vec3 q = pos / Fumen_CascadeSize(c) - 0.5;
    for (int k = 0; k < 8; k++)
    {
        ivec3 t = Fumen_Wrap(ivec3(floor(q)) + ivec3(k & 1, (k >> 1) & 1, k >> 2), Fumen_Resolution());
        for (int f = 0; f < 6; f++)
        {
            int word = Fumen_LoadFace(t, c, f);
            if (word != 0 && Fumen_IsMetal(Fumen_FaceInstance(word))) return Fumen_FaceInstance(word);
        }
    }
    return instance;
}

void main()
{
    ivec2 id = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(id, ivec2(frame.screen.zw)))) return;
    vec2 uv = (vec2(id) + 0.5) * frame.screen.xy;
    vec4 c = imageLoad(color_img, id);
    if (!Fumen_IsSky(uv))
    {
        vec3 pos = Fumen_Position(uv);
        vec3 n = Fumen_Normal(uv);
        vec3 diffuse = Fumen_GuessAlbedo(c.rgb);
        vec3 f0 = vec3(0.04);
        bool exact = frame.misc.w > 0.5;
        if (exact)
        {
            vec3 s = textureLod(albedo_tex, uv, 0.0).rgb;
            diffuse = mix(s / 12.92, pow((s + 0.055) / 1.055, vec3(2.4)), step(0.04045, s));
        }
        int instance = frame.misc.z > 0.5 ? Fumen_SurfaceInstance(pos, n) : -1;
        // Black without being metal is most likely metal whose voxel went to another object, or that is too thin or
        // curved to sit in the voxel it should. Left as is it would lose its reflection and turn black.
        if (exact && frame.misc.z > 0.5 && max(max(diffuse.r, diffuse.g), diffuse.b) < 0.01) instance = Fumen_NearbyMetal(pos, instance);
        if (instance >= 0)
        {
            vec3 albedo = instances[instance * 5 + 3].rgb;
            float metallic = mod(instances[instance * 5 + 4].w, 2.0);
            // A voxel can hold a neighboring object instead. Metal has no diffuse color, so a pixel that has
            // one is not metal. Without exact colors only trust voxels too small to mix objects up often.
            if (exact ? max(max(diffuse.r, diffuse.g), diffuse.b) > 1.03 - metallic : Fumen_CascadeAt(pos, 1.0) != 0) metallic = 0.0;
            if (!exact) diffuse = albedo * (1.0 - metallic);
            f0 = mix(f0, albedo, metallic);
        }
        vec4 gi = Fumen_Upsample(uv, frame.texel.zw, frame.texel.xy);
        c.rgb = Fumen_CompositeWithAlbedo(c.rgb, diffuse, gi, frame.params.x, frame.params.y);
        if (frame.params2.w > 0.0)
        {
            float roughness = Fumen_Roughness(uv);
            float share = Fumen_ReflectionShare(roughness, frame.params2.w);
            vec3 reflection = gi.rgb;
            if (share > 0.0)
            {
                reading_reflection = true;
                reflection = mix(reflection, Fumen_Upsample(uv, frame.texel.zw, frame.texel.xy).rgb, share);
            }
            float nov = clamp(dot(n, normalize(frame.inv_view[3].xyz - pos)), 0.0, 1.0);
            c.rgb += reflection * Fumen_SpecularWeight(f0, roughness, nov) * frame.params.x;
        }
        imageStore(color_img, id, c);
    }
    ivec2 div = ivec2(round(frame.screen.zw * frame.texel.xy));
    if (id % div == ivec2(0)) imageStore(out_lit, id / div, c);
}
