#[compute]
#version 450
#define FUMEN_GLSL
// Filters one cascade of the surface cache for filtered hits: mip 0 copies faces, mip 1 merges 2x2x2 voxels.
// Every tile has a one-texel border holding the wrapped-around neighbors, so hardware filtering works in the atlas.
#include "fumen_godot.h"
#include "core/fumen_lang.h"
#include "core/fumen_voxel.h"
#include "core/fumen_surface_pack.h"
#include "fumen_godot_scene.h"
#include "core/fumen_surface.h"
vec4 Fumen_LoadCone(int c, int mip, vec3 voxel, int face) { return vec4(0.0); } // not traced here
#include "core/fumen_cone.h"

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
layout(push_constant, std430) uniform Push { ivec4 origin; ivec4 prev_origin; } push; // origin.w cascade, prev_origin.w mip
layout(set = 1, binding = 0) uniform sampler3D finer_tex; // mip 0 when building mip 1
layout(set = 1, binding = 1, rgba16f) uniform writeonly image3D out_cone;

void main()
{
    int c = push.origin.w;
    int mip = push.prev_origin.w;
    int fine = Fumen_Resolution();
    int n = fine >> mip;
    ivec3 id = ivec3(gl_GlobalInvocationID);
    if (any(greaterThanEqual(id, ivec3(n + 2)))) return;
    ivec3 texel = Fumen_Wrap(id - 1, n);
    int bits = mip == 0 ? Fumen_LoadDistance(texel, c) : 0;
    for (int f = 0; f < 6; f++)
    {
        vec4 v = vec4(0.0);
        if (mip == 0)
        {
            if (bits >= FUMEN_OCCUPIED)
            {
                int word = ((bits >> f) & 1) != 0 ? Fumen_LoadFace(texel, c, f) : 0;
                int away = ((bits >> (f ^ 1)) & 1) != 0 ? Fumen_LoadFace(texel, c, f ^ 1) : 0;
                v = Fumen_ConeVoxel(word, word != 0 ? Fumen_UnpackRadiance(Fumen_LoadRadiance(texel, c, f)) : vec3(0.0), away);
            }
        }
        else
        {
            ivec3 tile = ivec3(c, 0, f) * (fine + 2) + texel * 2 + 1;
            int a = f >> 1;
            ivec3 along = ivec3(a == 0, a == 1, a == 2);
            ivec3 side_u = along.zxy;
            ivec3 side_v = along.yzx;
            int front = 1 - (f & 1);
            for (int k = 0; k < 4; k++)
            {
                ivec3 t = tile + side_u * (k & 1) + side_v * (k >> 1);
                v += 0.25 * Fumen_ConeOver(texelFetch(finer_tex, t + along * front, 0), texelFetch(finer_tex, t + along * (1 - front), 0));
            }
        }
        imageStore(out_cone, id + ivec3(c, 0, f) * (n + 2), v);
    }
}
