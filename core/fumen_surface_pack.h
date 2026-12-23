// Fumen surface cache storage formats. Pure functions, no adapter hooks. Include after fumen_lang.h.
#ifndef FUMEN_SURFACE_PACK
#define FUMEN_SURFACE_PACK

#define FUMEN_MAX_INSTANCES 32766 // instance + 1 has to fit in 15 bits
#define FUMEN_DISTANCE_RADIUS 12  // longest empty step, in voxels
#define FUMEN_DISTANCE_MAX 13     // "nothing within the radius"
#define FUMEN_OCCUPIED 64         // finished grid only: voxel with surfaces, plus one bit per face present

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
// the next 15, emissive on top. Always > 0, so 0 can mean empty.
// When surfaces share a voxel the largest value wins, so a lamp in front of a wall is never lost to the wall, and
// of one instance's surfaces the outermost is kept.
int Fumen_PackFace(int instance, bool emissive, float3 n, float offset)
{
    int axis = Fumen_FaceOf(n) >> 1;
    float2 o = axis == 0 ? float2(n.y, n.z) / abs(n.x) : (axis == 1 ? float2(n.x, n.z) / abs(n.y) : float2(n.x, n.y) / abs(n.z));
    int u = int(floor((o.x * 0.5 + 0.5) * 30.0 + 0.5));
    int v = int(floor((o.y * 0.5 + 0.5) * 30.0 + 0.5));
    int d = int(clamp(floor((offset / FUMEN_PLANE_RANGE * 0.5 + 0.5) * 30.0 + 0.5), 0.0, 30.0));
    return (emissive ? 1 << 30 : 0) | ((instance + 1) << 15) | (d << 10) | (u << 5) | v;
}

int Fumen_FaceInstance(int word) { return ((word >> 15) & 32767) - 1; }

// Distance of the surface from its voxel's center along the normal, in voxels.
float Fumen_FaceOffset(int word) { return (float((word >> 10) & 31) / 15.0 - 1.0) * FUMEN_PLANE_RANGE; }

// A surface that covers less of its voxel than this is dropped. Stored, it would block light like a full wall, and
// moldings and other small detail would darken everything around them. Lamps always stay.
#define FUMEN_COVERAGE_ONE 1024 // coverage is summed over triangles as integers
bool Fumen_KeepFace(int word, int coverage)
{
    return word != 0 && (coverage * 4 >= FUMEN_COVERAGE_ONE || word >= 1 << 30);
}

float3 Fumen_FaceNormal(int word, int face)
{
    float2 o = float2(float((word >> 5) & 31), float(word & 31)) / 15.0 - float2(1.0, 1.0);
    float s = (face & 1) == 0 ? 1.0 : -1.0;
    if (face < 2) return normalize(float3(s, o.x, o.y));
    if (face < 4) return normalize(float3(o.x, s, o.y));
    return normalize(float3(o.x, o.y, s));
}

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
