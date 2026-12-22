// Godot adapter: surface cache storage (set 2). Include after fumen_godot.h and fumen_lang.h,
// before fumen_surface.h. Godot does not expand includes inside included files, so kernels list them all.
// All cascades share one texture: x = texel.x + cascade * n, z = texel.z + face * n.
#ifndef FUMEN_RADIANCE_ACCESS
#define FUMEN_RADIANCE_ACCESS readonly
#endif
layout(set = 2, binding = 0, r32i) uniform readonly iimage3D face_img;
layout(set = 2, binding = 1, r32i) uniform FUMEN_RADIANCE_ACCESS iimage3D radiance_img;
layout(set = 2, binding = 2, r32i) uniform readonly iimage3D distance_img;
// 5 per instance: world rows 0-2; linear albedo, winding sign; emission, metallic (+2 = two-sided)
layout(set = 2, binding = 3, std430) restrict readonly buffer Instances { vec4 instances[]; };

int Fumen_Resolution() { return int(frame.scene.x); }
int3 Fumen_CascadeOrigin(int c) { return ivec3(frame.cascade[c].xyz); }
float Fumen_CascadeSize(int c) { return frame.cascade[c].w; }
ivec3 Fumen_FaceTexel(ivec3 t, int c, int face)
{
    int n = Fumen_Resolution();
    return ivec3(t.x + c * n, t.y, t.z + face * n);
}
int Fumen_LoadDistance(ivec3 t, int c) { return imageLoad(distance_img, Fumen_FaceTexel(t, c, 0)).r; }
int Fumen_LoadFace(ivec3 t, int c, int face) { return imageLoad(face_img, Fumen_FaceTexel(t, c, face)).r; }
int Fumen_LoadRadiance(ivec3 t, int c, int face) { return imageLoad(radiance_img, Fumen_FaceTexel(t, c, face)).r; }
vec3 Fumen_Sky(vec3 d)
{
    vec3 w = d * d;
    return w.x * frame.sky[d.x > 0.0 ? 0 : 1].rgb + w.y * frame.sky[d.y > 0.0 ? 2 : 3].rgb + w.z * frame.sky[d.z > 0.0 ? 4 : 5].rgb;
}
