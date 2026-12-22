// Fumen surface cache storage formats. Pure functions, no adapter hooks. Include after fumen_lang.h.
#ifndef FUMEN_SURFACE_PACK
#define FUMEN_SURFACE_PACK

#define FUMEN_MAX_INSTANCES 32766 // instance + 1 has to fit in 15 bits
#define FUMEN_DISTANCE_RADIUS 12  // longest empty step, in voxels
#define FUMEN_DISTANCE_MAX 13     // "nothing within the radius"
#define FUMEN_OCCUPIED 64         // finished grid only: voxel with surfaces, plus one bit per face present

// ---- Packing ----

// Octahedral normal in 15 bits, instance + 1 in the next 15, emissive on top. Always > 0, so 0 can mean empty.
// When surfaces share a voxel the largest value wins, so a lamp in front of a wall is never lost to the wall.
int Fumen_PackFace(int instance, bool emissive, float3 n)
{
    float2 o = float2(n.x, n.y) / (abs(n.x) + abs(n.y) + abs(n.z));
    if (n.z < 0.0)
        o = float2((1.0 - abs(o.y)) * (o.x >= 0.0 ? 1.0 : -1.0), (1.0 - abs(o.x)) * (o.y >= 0.0 ? 1.0 : -1.0));
    int x = int(floor((o.x * 0.5 + 0.5) * 255.0 + 0.5));
    int y = int(floor((o.y * 0.5 + 0.5) * 127.0 + 0.5));
    return (emissive ? 1 << 30 : 0) | ((instance + 1) << 15) | (y << 8) | x;
}

int Fumen_FaceInstance(int word) { return ((word >> 15) & 32767) - 1; }

float3 Fumen_FaceNormal(int word)
{
    float2 o = float2(float(word & 255) / 255.0, float((word >> 8) & 127) / 127.0) * 2.0 - float2(1.0, 1.0);
    float3 n = float3(o.x, o.y, 1.0 - abs(o.x) - abs(o.y));
    float k = max(-n.z, 0.0);
    n.x += n.x >= 0.0 ? -k : k;
    n.y += n.y >= 0.0 ? -k : k;
    return normalize(n);
}

// Shared-exponent HDR color, 9 bits per channel.
int Fumen_PackRadiance(float3 c)
{
    c = clamp(c, float3(0.0, 0.0, 0.0), float3(60000.0, 60000.0, 60000.0));
    float m = max(max(c.r, c.g), c.b);
    if (m < 0.00002) return 0;
    int e = int(clamp(floor(log2(m)) + 1.0, -15.0, 16.0));
    float scale = exp2(9.0 - float(e));
    int r = int(min(floor(c.r * scale + 0.5), 511.0));
    int g = int(min(floor(c.g * scale + 0.5), 511.0));
    int b = int(min(floor(c.b * scale + 0.5), 511.0));
    return r | (g << 9) | (b << 18) | ((e + 15) << 27);
}

float3 Fumen_UnpackRadiance(int v)
{
    float scale = exp2(float(((v >> 27) & 31) - 15) - 9.0);
    return float3(float(v & 511), float((v >> 9) & 511), float((v >> 18) & 511)) * scale;
}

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

#endif
