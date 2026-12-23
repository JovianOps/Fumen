// Godot adapter: frame data (set 0) and G-buffer access (set 1, bindings 0-1) for Fumen kernels.
// Matches the uniform buffer packed by fumen_effect.gd. Reverse Z, Vulkan clip space.
#define FUMEN_CASCADES 3

layout(set = 0, binding = 0, std140) uniform FumenFrame
{
    mat4 vp;                // depth-corrected projection * view
    mat4 inv_vp;
    mat4 view;
    mat4 inv_view;
    mat4 prev_vp;           // vp of the previous frame
    vec4 params;            // x intensity, y aoStrength, z maxDistance, w thickness
    vec4 params2;           // x rays, y steps, z temporalBlend, w roughest traced reflection, 0 = off
    vec4 texel;             // xy 1/traceSize, zw traceSize
    vec4 screen;            // xy 1/screenSize, zw screenSize
    vec4 misc;              // x frame, y historyValid, z surface cache on, w exact albedo on
    vec4 scene;             // x voxels per axis, y faces relit per cascade per frame, z bounce rays, w local lights
    vec4 sun_dir;           // xyz toward the light
    vec4 sun_color;         // rgb: diffuse radiance = albedo * sun_color * N.L
    vec4 ambient;           // flat ambient the engine already applies
    vec4 sky[6];            // radiance from +x -x +y -y +z -z
    vec4 cascade[FUMEN_CASCADES]; // xyz window min (voxels), w voxel size
    vec4 depth_scale;       // view depth = (x * d + y) / (z * d + w) for raw depth d
} frame;

#ifdef FUMEN_GBUFFER
layout(set = 1, binding = 0) uniform sampler2D depth_tex;
layout(set = 1, binding = 1) uniform sampler2D normal_tex; // Forward+ normal_roughness, view-space normal * 0.5 + 0.5

float Fumen_RawDepth(vec2 uv) { return textureLod(depth_tex, uv, 0.0).r; }

// Godot packs 0..1 into the lower half and mirrors it for moving objects.
float Fumen_Roughness(vec2 uv)
{
    float r = textureLod(normal_tex, uv, 0.0).w;
    return min((r > 0.5 ? 1.0 - r : r) * 255.0 / 127.0, 1.0);
}

bool Fumen_IsSky(vec2 uv) { return Fumen_RawDepth(uv) <= 0.0; }

vec3 Fumen_Position(vec2 uv)
{
    // Clamp keeps sky pixels finite so filter weights never turn into NaN.
    vec4 h = frame.inv_vp * vec4(uv * 2.0 - 1.0, max(Fumen_RawDepth(uv), 1e-7), 1.0);
    return h.xyz / h.w;
}

#ifdef FUMEN_GEOMETRY_BINDING
layout(set = 1, binding = FUMEN_GEOMETRY_BINDING) uniform sampler2D geometry_tex; // written by prepare.glsl
#define FUMEN_SCENE_DEPTH(uv) textureLod(geometry_tex, uv, 0.0).w
vec3 Fumen_Normal(vec2 uv) { return textureLod(geometry_tex, uv, 0.0).xyz; }
#else
vec3 Fumen_Normal(vec2 uv)
{
    vec3 n = textureLod(normal_tex, uv, 0.0).xyz * 2.0 - 1.0;
    return normalize(mat3(frame.inv_view) * n);
}

#define FUMEN_SCENE_DEPTH(uv) Fumen_SceneDepth(uv)
float Fumen_SceneDepth(vec2 uv)
{
    float d = max(Fumen_RawDepth(uv), 1e-7);
    return (frame.depth_scale.x * d + frame.depth_scale.y) / (frame.depth_scale.z * d + frame.depth_scale.w);
}
#endif

float Fumen_ViewDepth(vec3 p) { return -(frame.view * vec4(p, 1.0)).z; }

vec2 Fumen_Project(vec3 p, out bool ok)
{
    vec4 c = frame.vp * vec4(p, 1.0);
    ok = c.w > 0.0;
    return c.xy / c.w * 0.5 + 0.5;
}
#endif

#ifdef FUMEN_VELOCITY_BINDING
layout(set = 1, binding = FUMEN_VELOCITY_BINDING) uniform sampler2D velocity_tex; // uv-space motion

// Where the surface at uv was last frame. Needs FUMEN_GBUFFER.
vec2 Fumen_PrevUV(vec2 uv)
{
    vec2 v = textureLod(velocity_tex, uv, 0.0).xy;
    // Godot leaves (-1, -1) where no object wrote motion; only the camera moved there.
    if (v.x > -0.99 || v.y > -0.99) return uv + v;
    vec4 c = frame.prev_vp * vec4(Fumen_Position(uv), 1.0);
    return c.xy / c.w * 0.5 + 0.5;
}
#endif
