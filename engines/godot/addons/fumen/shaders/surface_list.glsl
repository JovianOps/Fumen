#[compute]
#version 450
#define FUMEN_GLSL
// Lists the faces that exist, so relighting never visits empty space, and drops lighting that no longer applies.
#include "fumen_godot.h"
#include "core/fumen_lang.h"
#include "core/fumen_voxel.h"
#include "core/fumen_surface_pack.h"

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
layout(push_constant, std430) uniform Push { ivec4 origin; ivec4 prev_origin; } push; // origin.w cascade, prev_origin.w reset
layout(set = 1, binding = 0, r32i) uniform iimage3D face_img;
layout(set = 1, binding = 1, r32i) uniform writeonly iimage3D radiance_img;
layout(set = 1, binding = 2, r32i) uniform iimage3D indirect_img;
layout(set = 1, binding = 3, std430) restrict buffer Faces { int count[4]; int faces[]; };
layout(set = 1, binding = 4, r8ui) uniform writeonly uimage3D distance_img;
layout(set = 1, binding = 5, r32i) uniform readonly iimage3D coverage_img;
layout(set = 1, binding = 6, std430) restrict readonly buffer Instances { vec4 instances[]; };

void main()
{
    int n = int(frame.scene.x);
    int c = push.origin.w;
    ivec3 id = ivec3(gl_GlobalInvocationID);
    if (any(greaterThanEqual(id, ivec3(n)))) return;
    ivec3 v = push.origin.xyz + Fumen_Wrap(id - push.origin.xyz, n);
    bool keep = push.prev_origin.w == 0 && Fumen_InWindow(v, push.prev_origin.xyz, n);
    int capacity = n * n * n;
    int present = 0;
    bool dropped = false;
    for (int f = 0; f < 6; f++)
    {
        ivec3 t = ivec3(id.x + c * n, id.y, id.z + f * n);
        int word = imageLoad(face_img, t).r;
        float glow;
        int filled[5]; // coverage, how much of it glows, the sample points of both, the light of the lamps
        for (int k = 0; k < 5; k++) filled[k] = imageLoad(coverage_img, ivec3(id.x + k * n, id.y, id.z + f * n)).r;
        int done = Fumen_FinishFace(word, f, filled[0], filled[1], filled[2], filled[3], glow);
        bool used = done != 0;
        bool lamp = Fumen_FaceGlows(word);
        if (lamp) glow *= Fumen_LampMix(filled[4], filled[1], Fumen_LampBrightness(instances[Fumen_FaceInstance(word ^ FUMEN_NO_FACE) * 5 + 4].rgb));
        if (word != done) imageStore(face_img, t, ivec4(done));
        if (word != FUMEN_NO_FACE && !used) dropped = true;
        if (!used || !keep)
        {
            imageStore(radiance_img, t, ivec4(0));
            imageStore(indirect_img, t, ivec4(0));
        }
        ivec3 age_slot = t + ivec3(0, 0, 6 * n); // times this face was lit, then its glow
        int age = used && keep ? imageLoad(indirect_img, age_slot).r & 255 : 0;
        imageStore(indirect_img, age_slot, ivec4(age | (int(glow * 255.0 + 0.5) << 8)));
        if (!used) continue;
        present |= 1 << f;
        if (lamp) present |= FUMEN_LAMP;
        int slot = atomicAdd(count[c], 1);
        if (slot < capacity) faces[c * capacity + slot] = id.x | (id.y << 7) | (id.z << 14) | (f << 21);
    }
    // Rays learn which faces exist from the grid, so they never read empty slots.
    if (present != 0) imageStore(distance_img, ivec3(id.x + c * n, id.yz), uvec4(FUMEN_OCCUPIED + present));
    else if (dropped) imageStore(distance_img, ivec3(id.x + c * n, id.yz), uvec4(1)); // empty after all
}
