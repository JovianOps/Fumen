#[compute]
#version 450
#define FUMEN_GLSL
// Distance grid, one axis per dispatch.
#include "fumen_godot.h"
#include "core/fumen_lang.h"
#include "core/fumen_voxel.h"
#include "core/fumen_surface_pack.h"

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
layout(push_constant, std430) uniform Push { ivec4 origin; ivec4 prev_origin; } push; // origin.w cascade, prev_origin.w axis
layout(set = 1, binding = 0, r8ui) uniform readonly uimage3D src_img;
layout(set = 1, binding = 1, r8ui) uniform writeonly uimage3D dst_img;

int Fumen_LoadDistanceSource(ivec3 texel) { return int(imageLoad(src_img, texel).r); }

#include "core/fumen_surface_build.h"

void main()
{
    int n = int(frame.scene.x);
    ivec3 id = ivec3(gl_GlobalInvocationID);
    if (any(greaterThanEqual(id, ivec3(n)))) return;
    int axis = push.prev_origin.w;
    int d = Fumen_DistanceAxis(id, axis, push.origin.xyz, n);
    // The last axis writes the cascade's slot in the shared grid.
    imageStore(dst_img, axis == 2 ? ivec3(id.x + push.origin.w * n, id.yz) : id, uvec4(d));
}
