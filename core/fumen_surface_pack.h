// Fumen surface cache storage formats. Pure functions, no adapter hooks. Include after fumen_lang.h.
#ifndef FUMEN_SURFACE_PACK
#define FUMEN_SURFACE_PACK

#define FUMEN_MAX_INSTANCES 32766 // instance + 1 has to fit in 15 bits
#define FUMEN_DISTANCE_RADIUS 12  // longest empty step, in voxels
#define FUMEN_DISTANCE_MAX 13     // "nothing within the radius"
#define FUMEN_OCCUPIED 64         // finished grid only: voxel with surfaces, plus one bit per face present
#define FUMEN_LAMP 64             // added on top when one of them glows

// ---- Faces: 0 +x, 1 -x, 2 +y, 3 -y, 4 +z, 5 -z ----

int Fumen_FaceOf(float3 n)
{
    float3 a = abs(n);
    if (a.x > a.y && a.x > a.z) return n.x > 0.0 ? 0 : 1;
    if (a.y > a.z) return n.y > 0.0 ? 2 : 3;
    return n.z > 0.0 ? 4 : 5;
}

float3 Fumen_FaceAxis(int face)
{
    float s = (face & 1) == 0 ? 1.0 : -1.0;
    if (face < 2) return float3(s, 0.0, 0.0);
    if (face < 4) return float3(0.0, s, 0.0);
    return float3(0.0, 0.0, s);
}

// ---- Packing ----

#define FUMEN_PLANE_RANGE 0.9375 // a voxel's corner is 0.87 from its center; in 15 steps, 0.5 is exact

// A face word holds the plane of the surface inside its voxel: normal in 10 bits (the two components across the
// face axis, relative to the one along it), distance from the voxel center along the normal in 5, instance + 1 in
// the next 15. Never 0, so 0 can mean empty.
// While triangles come in, the largest value wins and the two top bits rank them: lamps first, so a lamp in front of
// a wall is never lost to the wall, then triangles by the part of the voxel they fill, so a flag in front of a wall
// does not color the whole wall. Of one instance's surfaces the outermost is kept. The sign bit is flipped to make
// signed comparison follow that order; FUMEN_NO_FACE is the value to clear to.
#define FUMEN_NO_FACE (1 << 31)
int Fumen_PackFace(int instance, bool emissive, float3 n, float offset, float coverage)
{
    int rank = emissive ? 3 : (coverage > 0.5 ? 2 : (coverage > 0.1 ? 1 : 0));
    int axis = Fumen_FaceOf(n) >> 1;
    float2 o = axis == 0 ? float2(n.y, n.z) / abs(n.x) : (axis == 1 ? float2(n.x, n.z) / abs(n.y) : float2(n.x, n.y) / abs(n.z));
    int u = int(floor((o.x * 0.5 + 0.5) * 30.0 + 0.5));
    int v = int(floor((o.y * 0.5 + 0.5) * 30.0 + 0.5));
    int d = int(clamp(floor((offset / FUMEN_PLANE_RANGE * 0.5 + 0.5) * 30.0 + 0.5), 0.0, 30.0));
    return FUMEN_NO_FACE ^ (rank << 30) ^ (((instance + 1) << 15) | (d << 10) | (u << 5) | v);
}

// For words still coming in, before Fumen_FinishFace.
bool Fumen_FaceGlows(int word) { return word != FUMEN_NO_FACE && (((word ^ FUMEN_NO_FACE) >> 30) & 3) == 3; }

int Fumen_FaceInstance(int word) { return ((word >> 15) & 32767) - 1; }

// Distance of the surface from its voxel's center along the normal, in voxels.
float Fumen_FaceOffset(int word) { return (float((word >> 10) & 31) / 15.0 - 1.0) * FUMEN_PLANE_RANGE; }

float3 Fumen_FaceNormal(int word, int face)
{
    float2 o = float2(float((word >> 5) & 31), float(word & 31)) / 15.0 - float2(1.0, 1.0);
    float s = (face & 1) == 0 ? 1.0 : -1.0;
    if (face < 2) return normalize(float3(s, o.x, o.y));
    if (face < 4) return normalize(float3(o.x, s, o.y));
    return normalize(float3(o.x, o.y, s));
}

#define FUMEN_COVERAGE_ONE 1024 // coverage is summed over triangles as integers

// Finishes a face once every triangle is in: returns the word to store, or 0 to drop the face. The two top bits of a
// finished word say how open the surface is, in quarters. A column in a large voxel then lets most rays pass and stops
// the rest. Stored as a full wall it would darken the room, and dropped it would light it up.
// lampCoverage: the part of coverage that glows. cells, lampCells: 3x3 columns of 3 sample points each, set where a
// surface or a lamp passes. Folded surfaces have more area than one can see, and the columns tell how much that is.
// glow: how much of its own light the stored face sends out, so that a small flame in a large voxel does not shine
// like a block of fire, and logs over the coals hide part of them.
int Fumen_FinishFace(int word, int face, int coverage, int lampCoverage, int cells, int lampCells, out float glow)
{
    glow = 0.0;
    if (word == FUMEN_NO_FACE) return 0;
    int rank = ((word ^ FUMEN_NO_FACE) >> 30) & 3;
    word &= (1 << 30) - 1;
    // Only count the part of the voxel this plane reaches. Rays test the plane, so they know about the rest.
    float3 n = Fumen_FaceNormal(word, face);
    float3 o = face < 2 ? n.yzx : (face < 4 ? n.zxy : n);
    float inside = 0.0;
    FUMEN_LOOP for (int k = 0; k < 16; k++)
    {
        float2 p = (float2(float(k & 3), float(k >> 2)) - float2(1.5, 1.5)) * 0.25;
        if (abs(Fumen_FaceOffset(word) - dot(o.xy, p)) <= 0.54 * abs(o.z)) inside += 1.0 / 16.0;
    }
    float seen = 1.0; // thin things can miss every sample
    float lampSeen = 1.0;
    FUMEN_LOOP for (int m = 0; m < 9; m++)
    {
        FUMEN_LOOP for (int layer = 0; layer < 3; layer++) // from the front to the back
        {
            int bit = 1 << (((face & 1) == 0 ? 2 - layer : layer) * 9 + m);
            if ((cells & bit) == 0) continue;
            seen += 1.0;
            if ((lampCells & bit) != 0) lampSeen += 1.0;
            break;
        }
    }
    inside = max(inside, 0.1);
    float filled = min(float(coverage) / float(FUMEN_COVERAGE_ONE), seen * 0.1) / inside;
    float lamp = min(float(lampCoverage) / float(FUMEN_COVERAGE_ONE), lampSeen * 0.1) / inside;
    int open = int(clamp(floor((1.0 - filled) * 4.0 + 0.3), 0.0, rank == 3 ? 3.0 : 4.0)); // a lamp is never lost
    glow = saturate((rank == 3 ? lamp : filled) / (1.0 - 0.25 * float(min(open, 3))));
    return open == 4 ? 0 : word | (open << 30);
}

// Lamps of different brightness can share a voxel, like flames over a bed of coals, but it stores the color of only one.
// Sum Fumen_LampLight next to lampCoverage while triangles come in, then multiply glow by Fumen_LampMix.
float Fumen_LampBrightness(float3 emission) { return clamp(dot(emission, float3(0.3333, 0.3333, 0.3333)), 0.0, 500.0); }

int Fumen_LampLight(int filled, float brightness) { return int(float(filled) * brightness * 16.0 + 0.5); }

float Fumen_LampMix(int lampLight, int lampCoverage, float brightness)
{
    if (lampCoverage <= 0 || brightness <= 0.0) return 1.0;
    return float(lampLight) / (float(lampCoverage) * brightness * 16.0);
}

// Part of the rays a finished face lets through.
float Fumen_FaceOpen(int word) { return float((word >> 30) & 3) * 0.25; }

// Shared-exponent HDR color, 9 bits per channel.
// dither in 0..1: 0.5 rounds to nearest. A random value keeps slow averages from sticking to a rounding step.
int Fumen_PackRadianceDithered(float3 c, float dither)
{
    c = clamp(c, float3(0.0, 0.0, 0.0), float3(60000.0, 60000.0, 60000.0));
    float m = max(max(c.r, c.g), c.b);
    if (m < 0.00002) return 0;
    int e = int(clamp(floor(log2(m)) + 1.0, -15.0, 16.0));
    float scale = exp2(9.0 - float(e));
    int r = int(min(floor(c.r * scale + dither), 511.0));
    int g = int(min(floor(c.g * scale + dither), 511.0));
    int b = int(min(floor(c.b * scale + dither), 511.0));
    return r | (g << 9) | (b << 18) | ((e + 15) << 27);
}

int Fumen_PackRadiance(float3 c) { return Fumen_PackRadianceDithered(c, 0.5); }

float3 Fumen_UnpackRadiance(int v)
{
    float scale = exp2(float(((v >> 27) & 31) - 15) - 9.0);
    return float3(float(v & 511), float((v >> 9) & 511), float((v >> 18) & 511)) * scale;
}

#endif
