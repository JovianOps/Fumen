// Godot adapter: frame data (set 0) and G-buffer access (set 1, bindings 0-1) for Fumen kernels.
// Matches the uniform buffer packed by fumen_effect.gd. Godot 4.3+: reverse Z, Vulkan clip space.
layout(set = 0, binding = 0, std140) uniform FumenFrame
{
    mat4 vp;                // depth-corrected projection * view
    mat4 inv_vp;
    mat4 view;
    mat4 inv_view;
    vec4 params;            // x intensity, y aoStrength, z maxDistance, w thickness
    vec4 params2;           // x rays, y steps, z temporalBlend, w denoiseRadius
    vec4 texel;             // xy 1/traceSize, zw traceSize
    vec4 voxel_params;      // x voxelSize, y resolution, z decay, w worldSteps (0 = off)
    vec4 voxel_bounds;      // xyz window min (world), w extent (world)
    vec4 voxel_origin;      // xyz window min (voxel coords), w reset
    vec4 voxel_prev_origin; // xyz last frame's window min
    vec4 misc;              // x frame, y historyValid, z triangle count (0 = no mesh voxelization)
    vec4 screen;            // xy 1/screenSize, zw screenSize
    vec4 sun_dir;           // xyz toward the light, w shadow steps
    vec4 sun_color;         // rgb: diffuse radiance = albedo * sun_color * N.L
    vec4 ambient;
    vec4 voxel_params_coarse;
    vec4 voxel_bounds_coarse;
    vec4 voxel_origin_coarse;
    vec4 voxel_prev_origin_coarse;
} frame;

#ifdef FUMEN_GBUFFER
layout(set = 1, binding = 0) uniform sampler2D depth_tex;
layout(set = 1, binding = 1) uniform sampler2D normal_tex; // Forward+ normal_roughness, view-space normal * 0.5 + 0.5

float Fumen_RawDepth(vec2 uv) { return textureLod(depth_tex, uv, 0.0).r; }

bool Fumen_IsSky(vec2 uv) { return Fumen_RawDepth(uv) <= 0.0; }

vec3 Fumen_Position(vec2 uv)
{
    vec4 h = frame.inv_vp * vec4(uv * 2.0 - 1.0, Fumen_RawDepth(uv), 1.0);
    return h.xyz / h.w;
}

vec3 Fumen_Normal(vec2 uv)
{
    vec3 n = textureLod(normal_tex, uv, 0.0).xyz * 2.0 - 1.0;
    return normalize(mat3(frame.inv_view) * n);
}

float Fumen_ViewDepth(vec3 p) { return -(frame.view * vec4(p, 1.0)).z; }

vec2 Fumen_Project(vec3 p, out bool ok)
{
    vec4 c = frame.vp * vec4(p, 1.0);
    ok = c.w > 0.0;
    return c.xy / c.w * 0.5 + 0.5;
}
#endif
