// Fumen portability layer. The core is written in a subset that compiles as both HLSL and GLSL.
// HLSL is the default. Define FUMEN_GLSL before including for GLSL (Godot).
//
// Rules for core code (checked by tools/sync_core.py --check):
//   - Constructors with every component: float3(0.0, 0.0, 0.0), never scalar promotion or "= 0".
//   - Casts as constructors: int(x), float(i). Never (int)x.
//   - No static const arrays, no vector comparisons (use the helpers below), no % on signed ints.
//   - Loop attributes only through FUMEN_LOOP / FUMEN_UNROLL.
//   - mul(m, v) means "matrix times column vector". Adapters upload matrices to match.
#ifndef FUMEN_LANG
#define FUMEN_LANG

#ifdef FUMEN_GLSL
    #define float2 vec2
    #define float3 vec3
    #define float4 vec4
    #define int2 ivec2
    #define int3 ivec3
    #define int4 ivec4
    #define float4x4 mat4
    #define lerp mix
    #define frac fract
    #define saturate(x) clamp((x), 0.0, 1.0)
    #define mul(m, v) ((m) * (v))
    #define FUMEN_FIRST_BIT(x) findLSB(x)
    #define FUMEN_LOOP
    #define FUMEN_UNROLL
#else
    #define FUMEN_FIRST_BIT(x) int(firstbitlow(x)) // number of the lowest set bit
    #define FUMEN_LOOP [loop]
    #define FUMEN_UNROLL [unroll]
#endif

#define FUMEN_TWO_PI 6.28318530718

// View depth of the scene at uv. Adapters can define a cheaper version than rebuilding the position.
#ifndef FUMEN_SCENE_DEPTH
#define FUMEN_SCENE_DEPTH(uv) Fumen_ViewDepth(Fumen_Position(uv))
#endif

bool Fumen_Outside01(float2 uv)
{
    return uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0;
}

bool Fumen_OutsideBox(float3 p, float3 lo, float3 hi)
{
    return p.x < lo.x || p.y < lo.y || p.z < lo.z || p.x >= hi.x || p.y >= hi.y || p.z >= hi.z;
}

// Interleaved gradient noise, animated per frame.
float Fumen_Noise(float2 p, float f)
{
    p += 5.588238 * f;
    return frac(52.9829189 * frac(dot(p, float2(0.06711056, 0.00583715))));
}

// Two independent random numbers per pixel. Shifting Fumen_Noise by a constant only offsets its value, so
// two shifted copies would put every ray on one curve instead of covering the hemisphere.
// The additive R2 sequence spreads the samples of successive frames evenly.
float2 Fumen_Noise2(float2 p, float f)
{
    float2 u = float2(frac(52.9829189 * frac(dot(p, float2(0.06711056, 0.00583715)))),
                      frac(43.7585453 * frac(dot(p, float2(0.00834531, 0.07368247)))));
    return frac(u + float2(frac(f * 0.7548776662), frac(f * 0.5698402910)));
}

// Cosine-weighted direction in the hemisphere around n.
float3 Fumen_CosineDir(float2 u, float3 n)
{
    float phi = FUMEN_TWO_PI * u.x;
    float r = sqrt(u.y);
    float3 up = abs(n.y) < 0.999 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
    float3 t = normalize(cross(n, up));
    float3 b = cross(n, t);
    return normalize(t * (r * cos(phi)) + b * (r * sin(phi)) + n * sqrt(1.0 - u.y));
}

#endif
