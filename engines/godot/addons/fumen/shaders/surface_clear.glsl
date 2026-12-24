#[compute]
#version 450
#define FUMEN_GLSL
// Empties one cascade's faces and occupancy before voxelization.
#include "fumen_godot.h"
#include "core/fumen_lang.h"
#include "core/fumen_voxel.h"
#include "core/fumen_surface_pack.h"

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
layout(push_constant, std430) uniform Push { ivec4 origin; ivec4 prev_origin; } push; // origin.w cascade
layout(set = 1, binding = 0, r32i) uniform writeonly iimage3D face_img;
layout(set = 1, binding = 1, r8ui) uniform writeonly uimage3D occupancy_img;
layout(set = 1, binding = 2, r32i) uniform writeonly iimage3D coverage_img;

void main()
{
    int n = int(frame.scene.x);
    ivec3 id = ivec3(gl_GlobalInvocationID);
    if (any(greaterThanEqual(id, ivec3(n)))) return;
    imageStore(occupancy_img, id, uvec4(FUMEN_DISTANCE_MAX));
    for (int f = 0; f < 6; f++)
    {
        imageStore(face_img, ivec3(id.x + push.origin.w * n, id.y, id.z + f * n), ivec4(FUMEN_NO_FACE));
        for (int k = 0; k < 5; k++) imageStore(coverage_img, ivec3(id.x + k * n, id.y, id.z + f * n), ivec4(0));
    }
}
