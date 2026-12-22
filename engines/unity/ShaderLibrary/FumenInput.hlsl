// Frame data set by FumenPass.cs for every Fumen compute shader.
// Every matrix maps texture uv * 2 - 1 directly, so no kernel has to care about flipped render targets.
#ifndef FUMEN_INPUT
#define FUMEN_INPUT
#define FUMEN_CASCADES 3 // must match FumenPass.Cascades

float4x4 _FumenVP, _FumenInvVP, _FumenView;
float4 _FumenCamera;       // xyz position
float4 _FumenParams;       // x intensity, y aoStrength, z maxDistance, w thickness
float4 _FumenParams2;      // x rays, y steps, z temporalBlend, w roughest traced reflection (0 = off)
float4 _FumenTexel;        // xy 1/traceSize, zw traceSize
float4 _FumenScreen;       // xy 1/screenSize, zw screenSize
float4 _FumenMisc;         // x frame, y history valid, z surface cache on, w material pass on
float4 _FumenScene;        // x voxels per axis, y faces relit per cascade per frame, z bounce rays, w local lights
float4 _FumenSunDir;       // xyz toward the light, w tangent of its angular radius
float4 _FumenSunColor;
float4 _FumenAmbient;      // flat ambient for cached surfaces, when the engine's ambient light stays on
float4 _FumenSky[6];       // radiance from +x -x +y -y +z -z
float4 _FumenCascade[FUMEN_CASCADES]; // xyz window min (voxels), w voxel size
float4 _FumenDepthScale;   // view depth = (x * d + y) / (z * d + w) for raw depth d
#endif
