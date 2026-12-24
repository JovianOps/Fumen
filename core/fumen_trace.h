// Fumen trace: screen-space ray march with a world-space voxel fallback.
// Include after fumen_lang.h. The adapter defines, before including:
//   bool   Fumen_IsSky(float2 uv)                 no geometry at uv
//   float3 Fumen_Position(float2 uv)              world (or camera-relative) position of the depth at uv
//   float3 Fumen_Normal(float2 uv)                unit normal, same space as Fumen_Position
//   float3 Fumen_Color(float2 uv)                 lit scene radiance (linear HDR), bilinear
//   float2 Fumen_Project(float3 p, out bool ok)   position -> uv; ok = false behind the camera
//   float  Fumen_ViewDepth(float3 p)              positive distance along the view axis
// and one world-space fallback for rays that miss on screen, either:
//   float4 Fumen_Voxel(float3 uvw, int cascade)   voxel cache sample, trilinear + repeat wrap (premultiplied)
//   #define FUMEN_WORLD_TRACE(pos, n, dir, jitter) a float3 radiance, e.g. Fumen_SurfaceTrace (fumen_surface.h)
// uv is the adapter's texture uv for the view; the core never assumes an origin or a y direction.
#ifndef FUMEN_TRACE
#define FUMEN_TRACE

// Brightest single sample, against fireflies. Adapters can raise it once many frames are averaged.
#ifndef FUMEN_LIMIT
#define FUMEN_LIMIT 16.0
#endif

// Limits the brightness, not each channel: fire stays orange instead of turning yellow.
float3 Fumen_Limit(float3 c)
{
    return c * min(1.0, FUMEN_LIMIT / max(max(max(c.r, c.g), c.b), 0.00001));
}

struct FumenTraceParams
{
    float2 pixel;       // pixel coordinate at trace resolution (noise seed)
    float frame;        // frame index, wrapped (noise seed)
    int rays;
    int steps;
    float maxDistance;  // world units
    float thickness;    // world units
    int worldSteps;     // 0 disables the world fallback; otherwise Fumen_Voxel march steps
#ifndef FUMEN_WORLD_TRACE
    float voxelSize;    // world units
    float3 voxelMin;    // window min corner, same space as Fumen_Position
    float voxelExtent;  // voxelSize * resolution
    float3 voxelUVWOffset; // added to uvw so the toroidal layout stays world-stable when positions are camera-relative
    float3 coarseVoxelMin;
    float coarseVoxelExtent;
    float coarseVoxelSize;
    float3 coarseVoxelUVWOffset;
#endif
};

#ifndef FUMEN_WORLD_TRACE
// Front-to-back march through the voxel cache. Voxels are premultiplied, so trilinear filtering is correct.
float3 Fumen_VoxelTrace(float3 pos, float3 n, float3 dir, FumenTraceParams p)
{
    float3 lo = p.voxelMin;
    float3 hi = lo + float3(p.voxelExtent, p.voxelExtent, p.voxelExtent);
    float3 coarseLo = p.coarseVoxelMin;
    float3 coarseHi = coarseLo + float3(p.coarseVoxelExtent, p.coarseVoxelExtent, p.coarseVoxelExtent);
    float3 radiance = float3(0.0, 0.0, 0.0);
    float coverage = 0.0;
    // Skip the surface's own voxels, which are as large as the cascade the ray starts in.
    float startSize = Fumen_OutsideBox(pos, lo, hi) ? p.coarseVoxelSize : p.voxelSize;
    float3 origin = pos + n * startSize;
    float t = startSize * 1.5;
    FUMEN_LOOP for (int k = 0; k < p.worldSteps; k++)
    {
        float3 q = origin + dir * t;
        if (Fumen_OutsideBox(q, coarseLo, coarseHi)) break;
        bool fine = !Fumen_OutsideBox(q, lo, hi);
        float3 coarseUVW = q / p.coarseVoxelExtent + p.coarseVoxelUVWOffset;
        float4 v;
        if (fine)
        {
            float3 fineUVW = q / p.voxelExtent + p.voxelUVWOffset;
            v = Fumen_Voxel(fineUVW, 0);
            // Blend across the edge of the fine cache to hide the resolution transition.
            float edge = min(min(min(q.x - lo.x, hi.x - q.x), min(q.y - lo.y, hi.y - q.y)), min(q.z - lo.z, hi.z - q.z));
            float blend = 1.0 - saturate(edge / max(p.voxelSize * 2.0, 1e-5));
            if (blend > 0.0) v = lerp(v, Fumen_Voxel(coarseUVW, 1), blend);
        }
        else
        {
            v = Fumen_Voxel(coarseUVW, 1);
        }
        radiance += (1.0 - coverage) * v.rgb;
        coverage += (1.0 - coverage) * v.a;
        if (coverage > 0.95) break;
        t += fine ? p.voxelSize : p.coarseVoxelSize;
    }
    return radiance;
}
#define FUMEN_WORLD_TRACE(pos, n, dir, jitter) Fumen_VoxelTrace(pos, n, dir, p)
#endif

// Marches the depth buffer. True when the ray passes behind a surface by less than its thickness; suv = where.
// refine > 0 bisects the hit that many times and widens the thickness to the step length, for sharp reflections.
bool Fumen_ScreenHit(float3 origin, float3 dir, float maxDistance, float thickness, int steps, int refine, float jitter, out float2 suv)
{
    float originDepth = Fumen_ViewDepth(origin);
    float depthSlope = Fumen_ViewDepth(origin + dir) - originDepth; // view depth is linear along the ray
    float last = 0.0;
    suv = float2(0.0, 0.0);
    FUMEN_LOOP for (int s = 0; s < steps; s++)
    {
        float t = (float(s) + jitter) / float(steps);
        float dist = t * t * maxDistance; // denser steps near the origin
        bool ok;
        suv = Fumen_Project(origin + dir * dist, ok);
        if (!ok || Fumen_Outside01(suv)) return false;

        float d = originDepth + depthSlope * dist - FUMEN_SCENE_DEPTH(suv);
        if (d > 0.0 && d < (refine > 0 ? max(thickness, abs(depthSlope) * (dist - last) * 1.5) : thickness))
        {
            FUMEN_LOOP for (int k = 0; k < refine; k++)
            {
                float middle = (last + dist) * 0.5;
                float2 muv = Fumen_Project(origin + dir * middle, ok);
                if (originDepth + depthSlope * middle - FUMEN_SCENE_DEPTH(muv) > 0.0)
                {
                    dist = middle;
                    suv = muv;
                }
                else
                {
                    last = middle;
                }
            }
            return true;
        }
        last = dist;
    }
    return false;
}

// Returns rgb = average bounce radiance, a = fraction of rays that hit on screen (drives AO).
float4 Fumen_Trace(float2 uv, FumenTraceParams p)
{
    if (Fumen_IsSky(uv)) return float4(0.0, 0.0, 0.0, 0.0);

    float3 posWS = Fumen_Position(uv);
    float3 n = Fumen_Normal(uv);
    float3 origin = posWS + n * (0.003 * p.maxDistance + 0.002 * Fumen_ViewDepth(posWS));

    float3 gi = float3(0.0, 0.0, 0.0);
    float hits = 0.0;
    FUMEN_LOOP for (int r = 0; r < p.rays; r++)
    {
        float f = p.frame * float(p.rays) + float(r);
        float2 u = Fumen_Noise2(p.pixel, f);
        float3 dir = Fumen_CosineDir(u, n);
        float jitter = Fumen_Noise(p.pixel + float2(71.0, 71.0), f + 5.0);
        float2 suv;
        bool hit = Fumen_ScreenHit(origin, dir, p.maxDistance, p.thickness, p.steps, 0, jitter, suv);
        if (hit)
        {
            // Back-facing hits add no light but still occlude.
            float facing = saturate(dot(Fumen_Normal(suv), -dir) * 4.0);
            gi += Fumen_Limit(Fumen_Color(suv)) * facing;
            hits += 1.0;
        }

        // Missed or left the screen: continue in world space. Adds light only, no AO,
        // so long-range voxel hits do not darken the image.
        if (!hit && p.worldSteps > 0)
            gi += Fumen_Limit(FUMEN_WORLD_TRACE(posWS, n, dir, jitter));
    }
    return float4(gi / float(p.rays), hits / float(p.rays));
}

#endif
