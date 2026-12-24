// Fumen mesh voxelization: writes triangle surfaces into the surface cache, including geometry
// the camera has never seen. Include after fumen_lang.h and fumen_voxel.h. The adapter defines:
//   void Fumen_WriteSurface(int3 texel, float3 normal, float offset, float coverage, int cells)   texel is already wrapped;
//       offset = distance of the surface from the voxel center along the normal, in voxels.
//       coverage = part of the voxel's cross section this triangle fills, 0..1
//       cells = which of the voxel's 3x3x3 sample points it passes, for Fumen_FinishFace. Combine them with OR.
// One thread per triangle. The triangle is projected on its dominant axis, and each covered cell of
// that plane writes the voxels the surface passes through. Cost per triangle <= resolution^2 cells.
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

// Rough share of the cell around p that the triangle fills, 0 when it is too far to count. Slightly under half a
// cell, so an edge on a cell boundary does not spill into the next cell and block rays there.
float Fumen_CellShare(float2 p, float2 a, float2 b, float2 c, float side)
{
    float d = min(min(side * Fumen_Edge(p, a, b), side * Fumen_Edge(p, b, c)), side * Fumen_Edge(p, c, a));
    return d < -0.49 ? 0.0 : min(d + 0.5, 1.0);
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

    // Small triangles reach cells they barely touch. Scaling the shares to the real area keeps a surface's
    // coverage right no matter how finely it is split.
    float area = 0.5 * abs((B.x - A.x) * (C.y - A.y) - (B.y - A.y) * (C.x - A.x));
    float scale = 1.0;
    if ((u1 - u0 + 1) * (v1 - v0 + 1) <= 64)
    {
        float sum = 0.0;
        FUMEN_LOOP for (int i = u0; i <= u1; i++)
            FUMEN_LOOP for (int j = v0; j <= v1; j++)
                sum += Fumen_CellShare(float2(float(i) + 0.5, float(j) + 0.5), A.xy, B.xy, C.xy, side);
        scale = min(area / max(sum, 0.0001), 1.0);
    }

    FUMEN_LOOP for (int u = u0; u <= u1; u++)
    {
        FUMEN_LOOP for (int v = v0; v <= v1; v++)
        {
            float2 p = float2(float(u) + 0.5, float(v) + 0.5);
            float share = Fumen_CellShare(p, A.xy, B.xy, C.xy, side) * scale;
            if (share <= 0.0) continue;
            float w = A.z - (N.x * (p.x - A.x) + N.y * (p.y - A.y)) / N.z;
            // A sloped surface crosses up to three voxels of this column. Rays test the real plane, so a voxel
            // left out here would be a hole.
            float slope = 0.49 * (abs(N.x) + abs(N.y)) / abs(N.z);
            float b0 = clamp(w - slope, w0, w1);
            float b1 = clamp(w + slope, w0, w1);
            int d1 = int(floor(b1));
            float heights[9];
            FUMEN_LOOP for (int k = 0; k < 9; k++)
            {
                float2 s = p + float2(float(k - k / 3 * 3) - 1.0, float(k / 3) - 1.0) / 3.0;
                bool covered = min(min(side * Fumen_Edge(s, A.xy, B.xy), side * Fumen_Edge(s, B.xy, C.xy)), side * Fumen_Edge(s, C.xy, A.xy)) >= 0.0;
                heights[k] = covered ? w - (N.x * (s.x - p.x) + N.y * (s.y - p.y)) / N.z : -1000000.0;
            }
            FUMEN_LOOP for (int d = int(floor(b0)); d <= d1; d++)
            {
                int3 q = Fumen_FromDominant(int3(u, v, d), axis);
                if (Fumen_InWindow(q, origin, n))
                {
                    float part = b1 - b0 < 0.001 ? 1.0 : (min(b1, float(d) + 1.0) - max(b0, float(d))) / (b1 - b0);
                    int cells = 0;
                    FUMEN_LOOP for (int m = 0; m < 9; m++)
                    {
                        int layer = int(floor(clamp((heights[m] - float(d)) * 3.0, -1.0, 3.0)));
                        if (layer >= 0 && layer < 3) cells |= 1 << (layer * 9 + m);
                    }
                    Fumen_WriteSurface(Fumen_Wrap(q, n), nrm, (w - float(d) - 0.5) * N.z, share * part, cells);
                }
            }
        }
    }
}

#endif
