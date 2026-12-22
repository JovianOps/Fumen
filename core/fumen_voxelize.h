// Fumen mesh voxelization: writes triangle surfaces into the surface cache, including geometry
// the camera has never seen. Include after fumen_lang.h and fumen_voxel.h. The adapter defines:
//   void Fumen_WriteSurface(int3 texel, float3 normal)   texel is already wrapped
// One thread per triangle. The triangle is projected on its dominant axis, and each covered cell of
// that plane writes the voxel the surface passes through. Cost per triangle <= resolution^2 cells.
#ifndef FUMEN_VOXELIZE
#define FUMEN_VOXELIZE

// Reorder so the dominant axis is last.
float3 Fumen_ToDominant(float3 p, int axis)
{
    if (axis == 0) return float3(p.y, p.z, p.x);
    if (axis == 1) return float3(p.z, p.x, p.y);
    return p;
}

int3 Fumen_FromDominant(int3 q, int axis)
{
    if (axis == 0) return int3(q.z, q.x, q.y);
    if (axis == 1) return int3(q.y, q.z, q.x);
    return q;
}

// Signed distance of p from the line a->b, positive on the left.
float Fumen_Edge(float2 p, float2 a, float2 b)
{
    float2 e = b - a;
    return (e.x * (p.y - a.y) - e.y * (p.x - a.x)) / max(length(e), 0.000001);
}

// a, b, c in stable world space. origin / n describe the voxel window (see fumen_voxel.h).
void Fumen_VoxelizeTriangle(float3 a, float3 b, float3 c, float voxelSize, int3 origin, int n)
{
    float3 nrm = cross(b - a, c - a);
    float len = length(nrm);
    if (len <= 0.0) return; // degenerate, or a hidden instance collapsed to a point
    nrm /= len;
    float3 an = abs(nrm);
    int axis = an.x > an.y ? (an.x > an.z ? 0 : 2) : (an.y > an.z ? 1 : 2);

    // Voxel units, dominant axis last.
    float3 A = Fumen_ToDominant(a / voxelSize, axis);
    float3 B = Fumen_ToDominant(b / voxelSize, axis);
    float3 C = Fumen_ToDominant(c / voxelSize, axis);
    float3 N = Fumen_ToDominant(nrm, axis);
    float3 lo = Fumen_ToDominant(float3(origin), axis);
    float side = ((B.x - A.x) * (C.y - A.y) - (B.y - A.y) * (C.x - A.x)) >= 0.0 ? 1.0 : -1.0;

    int u0 = int(max(floor(min(min(A.x, B.x), C.x)), lo.x));
    int u1 = int(min(floor(max(max(A.x, B.x), C.x)), lo.x + float(n) - 1.0));
    int v0 = int(max(floor(min(min(A.y, B.y), C.y)), lo.y));
    int v1 = int(min(floor(max(max(A.y, B.y), C.y)), lo.y + float(n) - 1.0));
    float w0 = min(min(A.z, B.z), C.z);
    float w1 = max(max(A.z, B.z), C.z);

    FUMEN_LOOP for (int u = u0; u <= u1; u++)
    {
        FUMEN_LOOP for (int v = v0; v <= v1; v++)
        {
            float2 p = float2(float(u) + 0.5, float(v) + 0.5);
            // Keep cells whose center is within half a cell of the triangle. Slightly under half, so an edge
            // on a cell boundary does not spill into the next cell and block rays there.
            if (side * Fumen_Edge(p, A.xy, B.xy) < -0.49) continue;
            if (side * Fumen_Edge(p, B.xy, C.xy) < -0.49) continue;
            if (side * Fumen_Edge(p, C.xy, A.xy) < -0.49) continue;
            float w = clamp(A.z - (N.x * (p.x - A.x) + N.y * (p.y - A.y)) / N.z, w0, w1);
            int3 q = Fumen_FromDominant(int3(u, v, int(floor(w))), axis);
            if (Fumen_InWindow(q, origin, n))
                Fumen_WriteSurface(Fumen_Wrap(q, n), nrm);
        }
    }
}

#endif
