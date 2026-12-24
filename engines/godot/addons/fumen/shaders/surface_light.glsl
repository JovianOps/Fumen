#[compute]
#version 450
#define FUMEN_GLSL
// Relights a fixed number of faces per cascade per frame, so the cost does not grow with the scene.
#define FUMEN_RADIANCE_ACCESS coherent
#include "fumen_godot.h"
#include "core/fumen_lang.h"
#include "core/fumen_voxel.h"
#include "core/fumen_surface_pack.h"
#include "fumen_godot_scene.h"
#include "core/fumen_surface.h"

layout(local_size_x = 64) in;
layout(push_constant, std430) uniform Push { ivec4 origin; ivec4 prev_origin; } push; // origin.w cascade, prev_origin.w how settled the light is, 0..255
layout(set = 1, binding = 0, r32i) uniform iimage3D indirect_img; // front half: indirect light, back half: times each face was lit
layout(set = 1, binding = 1, std430) restrict readonly buffer Faces { int count[4]; int faces[]; };
layout(set = 1, binding = 2, std430) restrict readonly buffer Lights { vec4 lights[]; }; // position, range; color, decay; spot direction, cos angle; 1/spot softness

vec4 Fumen_Sun() { return frame.sun_dir; }
vec3 Fumen_SunColor() { return frame.sun_color.rgb; }
vec3 Fumen_Ambient() { return frame.ambient.rgb; }
int Fumen_LocalLightCount() { return int(frame.scene.w); }

// Same falloff as Godot's light_storage shaders.
vec3 Fumen_LocalLight(int i, vec3 p, out vec3 to_light, out float dist)
{
    vec4 pr = lights[i * 4];
    vec4 cd = lights[i * 4 + 1];
    vec4 sa = lights[i * 4 + 2];
    vec3 d = pr.xyz - p;
    dist = max(length(d), 0.0001);
    to_light = d / dist;
    float nd = dist / pr.w;
    if (nd >= 1.0) return vec3(0.0);
    nd *= nd;
    nd = 1.0 - nd * nd;
    float a = nd * nd * pow(dist, -cd.w);
    if (sa.w > -1.0)
    {
        float scos = max(dot(-to_light, sa.xyz), sa.w);
        float rim = max(0.0001, (1.0 - scos) / (1.0 - sa.w));
        a *= 1.0 - pow(rim, lights[i * 4 + 3].x);
    }
    return cd.rgb * a;
}

float Fumen_LocalLightRadius(int i) { return lights[i * 4 + 3].y; }

#include "core/fumen_surface_light.h"

void main()
{
    int n = Fumen_Resolution();
    int c = push.origin.w;
    int capacity = n * n * n;
    int total = min(count[c], capacity);
    int budget = int(frame.scene.y);
    int id = int(gl_GlobalInvocationID.x);
    if (id >= min(total, budget)) return;
    int packed_face = faces[c * capacity + (int(frame.misc.x) * budget + id) % total];
    ivec3 texel = ivec3(packed_face & 127, (packed_face >> 7) & 127, (packed_face >> 14) & 127);
    int face = packed_face >> 21;
    ivec3 slot = Fumen_FaceTexel(texel, c, face);
    int packed_surface = imageLoad(face_img, slot).r;
    if (packed_surface == 0) return;

    int instance = Fumen_FaceInstance(packed_surface);
    ivec3 origin = Fumen_CascadeOrigin(c);
    ivec3 v = origin + Fumen_Wrap(texel - origin, n);
    vec2 seed = vec2(texel.xy) + vec2(float(texel.z) * 13.0 + float(face) * 71.0, float(texel.z) * 7.0);
    FumenFaceLight l = Fumen_LightFace(v, c, face, packed_surface, seed, frame.misc.x, int(frame.scene.z));

    // Unchanged light averages over more and more visits until it stands still. New faces start with short averages.
    ivec3 age_slot = slot + ivec3(0, 0, 6 * n);
    int aged = imageLoad(indirect_img, age_slot).r;
    int age = min((aged & 255) + 1, 255);
    imageStore(indirect_img, age_slot, ivec4((aged & ~255) | age));
    float young = 2.0 / float(age + 1);
    float keep = exp(-3.0 * float(push.prev_origin.w) / 255.0);
    vec2 dither = Fumen_Noise2(seed.yx + 17.0, frame.misc.x);
    int old_indirect = imageLoad(indirect_img, slot).r;
    int old_radiance = imageLoad(radiance_img, slot).r;
    vec3 indirect = old_indirect == 0 ? l.indirect : mix(Fumen_UnpackRadiance(old_indirect), l.indirect, max(max(0.2 * keep, 0.01), young));
    vec3 radiance = Fumen_FaceRadiance(instances[instance * 5 + 3].rgb, abs(instances[instance * 5 + 3].w) - 1.0, l.direct + indirect) + instances[instance * 5 + 4].rgb * (float(aged >> 8) / 255.0);
    if (old_radiance != 0) radiance = mix(Fumen_UnpackRadiance(old_radiance), radiance, max(max(0.5 * keep, 0.03), young));
    imageStore(indirect_img, slot, ivec4(Fumen_PackRadianceDithered(indirect, dither.x)));
    imageStore(radiance_img, slot, ivec4(Fumen_PackRadianceDithered(radiance, dither.y)));
}
