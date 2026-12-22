// Fumen surface cache, distance grid: one Chebyshev distance pass per axis, run x, y, z after voxelization.
// Include after fumen_lang.h and fumen_voxel.h and fumen_surface_pack.h.
// The adapter defines:
//   int Fumen_LoadDistanceSource(int3 texel)   axis 0: 0 = occupied, FUMEN_DISTANCE_MAX = empty;
//                                              axis 1, 2: output of the previous pass
#ifndef FUMEN_SURFACE_BUILD
#define FUMEN_SURFACE_BUILD

int Fumen_DistanceAxis(int3 texel, int axis, int3 origin, int n)
{
    int3 v = origin + Fumen_Wrap(texel - origin, n);
    int3 dir = int3(axis == 0 ? 1 : 0, axis == 1 ? 1 : 0, axis == 2 ? 1 : 0);
    int best = FUMEN_DISTANCE_MAX;
    FUMEN_LOOP for (int k = -FUMEN_DISTANCE_RADIUS; k <= FUMEN_DISTANCE_RADIUS; k++)
    {
        int3 u = v + dir * k;
        if (!Fumen_InWindow(u, origin, n)) continue;
        best = min(best, max(abs(k), Fumen_LoadDistanceSource(Fumen_Wrap(u, n))));
    }
    if (axis == 2)
    {
        // Nothing is known outside the window, so a step may reach its edge but not cross it.
        int3 lo = v - origin;
        int3 hi = origin + int3(n - 1, n - 1, n - 1) - v;
        int edge = min(min(min(lo.x, lo.y), lo.z), min(min(hi.x, hi.y), hi.z));
        best = min(best, edge + 1);
    }
    return best;
}

#endif
