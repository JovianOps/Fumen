// Unity adapter: surface cache access shared by Fumen's compute shaders.
#ifndef FUMEN_UNITY
#define FUMEN_UNITY
#include "Packages/com.fumen.ssgi/ShaderLibrary/FumenInput.hlsl"
#include "Packages/com.fumen.ssgi/ShaderLibrary/Core/fumen_lang.hlsl"
#include "Packages/com.fumen.ssgi/ShaderLibrary/Core/fumen_voxel.hlsl"
#include "Packages/com.fumen.ssgi/ShaderLibrary/Core/fumen_surface_pack.hlsl"

// All cascades share one texture: x = texel.x + cascade * n, z = texel.z + face * n.
Texture3D<int> _FumenFaces;
#ifdef FUMEN_WRITE_RADIANCE
RWTexture3D<int> _FumenRadianceRW;
#define FUMEN_RADIANCE _FumenRadianceRW
#else
Texture3D<int> _FumenRadiance;
#define FUMEN_RADIANCE _FumenRadiance
#endif
Texture3D<uint> _FumenDistance;
StructuredBuffer<float4> _FumenInstances; // 5 per instance: world rows 0-2; albedo, winding sign; emission, metallic (+2 = two-sided)

int Fumen_Resolution() { return (int)_FumenScene.x; }
int3 Fumen_CascadeOrigin(int c) { return (int3)_FumenCascade[c].xyz; }
float Fumen_CascadeSize(int c) { return _FumenCascade[c].w; }
int3 Fumen_FaceTexel(int3 t, int c, int face)
{
    int n = Fumen_Resolution();
    return int3(t.x + c * n, t.y, t.z + face * n);
}
int Fumen_LoadDistance(int3 t, int c) { return (int)_FumenDistance[Fumen_FaceTexel(t, c, 0)]; }
int Fumen_LoadFace(int3 t, int c, int face) { return _FumenFaces[Fumen_FaceTexel(t, c, face)]; }
int Fumen_LoadRadiance(int3 t, int c, int face) { return FUMEN_RADIANCE[Fumen_FaceTexel(t, c, face)]; }
float3 Fumen_Sky(float3 d)
{
    float3 w = d * d;
    return w.x * _FumenSky[d.x > 0 ? 0 : 1].rgb + w.y * _FumenSky[d.y > 0 ? 2 : 3].rgb + w.z * _FumenSky[d.z > 0 ? 4 : 5].rgb;
}

#include "Packages/com.fumen.ssgi/ShaderLibrary/Core/fumen_surface.hlsl"
#endif
