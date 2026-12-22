# Fumen

Fumen is real-time global illumination and reflections for Unity, Unreal Engine, and Godot. Rays march against the depth buffer first, then continue through a lit voxel version of the scene around the camera, so light arrives from surfaces, lamps and sky the camera cannot see. It does not require lightmap baking.

The rendering logic is shared in `core/`. Engine adapters provide texture access, projection and depth handling, and engine-specific scene data.

| Path | Contents |
|---|---|
| `core/` | Shared HLSL/GLSL-compatible shader code |
| `engines/unity/` | Unity 6 package for URP 17 and RenderGraph |
| `engines/unreal/Fumen/` | Unreal Engine 5 plugin |
| `engines/unreal4/Fumen/` | Unreal Engine 4.27 plugin |
| `engines/godot/addons/fumen/` | Godot 4.3+ compositor effect |
| `tools/sync_core.py` | Copies shared headers into each engine package and checks for stale copies |

## Rendering steps

Godot and Unity:

1. **Voxelize.** Three nested camera-centered grids hold the scene, 64 voxels per axis each, with voxels of 0.25 m, 1 m and 4 m. A voxel stores up to six faces, one per direction, so the two sides of a thin wall never share light. Only grids whose contents changed are rebuilt, at most one per frame.
2. **Relight.** A fixed number of faces per frame is relit with the sun, up to 32 nearby lamps, emissive materials, the sky, and a bounce ray that reads the same cache. Light therefore bounces more than once, over several frames, and the cost does not grow with the scene.
3. **Filter (VXGI).** The lit faces are averaged into coarser voxels, as in voxel cone tracing.
4. **Trace bounce light.** One ray per pixel at half resolution: screen first, then an exact march through the voxels. The hit reads the filtered voxels with the width of a cone. Classic full cones were tried and leaked at wall edges; the exact ray does not.
5. **Trace reflections.** The same for surfaces with roughness below 0.5. Rougher ones reuse the bounce light.
6. **Accumulate and denoise.** Reprojected history is clamped to local color variance, then filtered using depth and normals.
7. **Composite.** Bounce light is multiplied by each pixel's own base color, drawn in a small unlit pass.

Unreal still uses the older two-grid cache with one directional light and one bounce, fed by the global distance field. It has no reflections.

## Installation

### Unity

Requires Unity 6000.0+, URP 17, and RenderGraph. Tested on 6000.3 with D3D12.

1. In Package Manager, choose **Add package from disk** and select `engines/unity/package.json`. A Git URL can use `?path=/engines/unity`.
2. On the URP Renderer asset, choose **Add Renderer Feature** → **Fumen Feature**.
3. Disable MSAA for the camera using Fumen.
4. For reflections, set Lighting → Environment Reflections → Intensity to 0, or the sky reflects twice.
5. If objects use lightmaps or light probes, turn off **Occlude Ambient** on the feature.

### Unreal Engine

Requires Unreal Engine 5.3+, deferred shading, and Substrate disabled.

1. Copy `engines/unreal/Fumen` to `<Project>/Plugins/Fumen` and rebuild.
2. Set Project Settings → Global Illumination to **None** to avoid counting GI twice.
3. Enable **Generate Mesh Distance Fields**. The mesh voxelization pass also needs a system that builds the global distance field, such as DFAO (`r.DistanceFieldAO 1`).
4. Use the `r.Fumen.*` console variables in `FumenViewExtension.cpp` to configure Fumen.

### Unreal Engine 4.27

Requires Unreal Engine 4.27, deferred shading, and the D3D11/D3D12 (SM5) renderer.

1. Copy `engines/unreal4/Fumen` to `<Project>/Plugins/Fumen` and rebuild.
2. Disable SSGI (`r.SSGI.Enable 0`) while Fumen is on, to avoid counting GI twice.
3. Enable **Generate Mesh Distance Fields** and set `r.DistanceFieldAO 1`. UE4.27 only builds the global distance field when DFAO requests it.
4. Use the same `r.Fumen.*` console variables as the UE5 plugin.

### Godot

Requires Godot 4.3+ and the Forward+ renderer. Tested on 4.8 with D3D12.

1. Copy `engines/godot/addons/fumen` to `res://addons/fumen`.
2. Add a Compositor to a WorldEnvironment or Camera3D, then add a `FumenEffect` to its effects.
3. Add one `FumenGeometry` node to the scene. Without it only light visible on screen bounces.
4. For realistic shadow edges, set the sun's **Angular Distance** to 0.53 and give lamps a **Size**. Godot draws the soft edges (about 1 ms or more per light on a GTX 1650) and Fumen's bounce light follows the same sizes.
5. Set the environment's ambient light and reflected light to **Disabled**. Fumen then lights the scene with the sky, blocked by walls. With ambient light on, the engine adds it everywhere and Fumen leaves the sky out.

## Settings

Unity and Godot use meters. Unreal uses centimeters. Values below are defaults.

| Setting | Default | Notes |
|---|---:|---|
| Intensity | 1 | Bounce light strength |
| AO Strength | 0 (Unreal 0.3) | Extra darkening near screen-space ray hits |
| Rays Per Pixel | 1 (Unreal 2) | 2 is smoother in motion and costs about half as much again |
| Steps | 16 | Screen-space steps per ray |
| Max Distance | 3 m / 300 cm | Screen-space ray length |
| Thickness | 0.3 m / 30 cm | Depth tolerance for screen-space hits |
| Half Resolution | On | Trace at half the camera resolution |
| Temporal Blend | 0.1 | Weight of the current frame; lower values can increase ghosting |
| Denoise Radius | 1.5 | Radius in trace pixels; each further pass doubles it; 0 disables denoising |
| Denoise Passes | 3 | Godot and Unity |
| World Fallback | On | Continue missed rays through the voxel cache |
| Voxel Resolution | 64 | Voxels per axis in each grid |
| Voxel Size | 0.25 m / 25 cm | Finest grid; each further grid uses 4x larger voxels |
| Surface Updates | 8192 | Faces relit per grid per frame; lower is cheaper and reacts more slowly |
| Bounce Rays | 1 | Rays per relit face |
| Reflections | On | Godot and Unity |
| Reflection Max Roughness | 0.5 | Rougher surfaces reuse the bounce light |
| Max Triangles | 500,000 | Godot and Unity |
| Checks Per Frame | 256 | Objects checked for changes per frame; moving ones are checked every frame |
| Albedo Pass / Scale | On / 0.5 | Godot, on `FumenGeometry`. Off flattens textures in bounce light |
| Occlude Ambient | On | Unity. Replaces the engine's ambient light with the same light blocked by walls |
| World Steps, Voxel Decay, Shadow Steps, Voxel Albedo | 48, 0.97, 16, 0.5 | Unreal only |

At the defaults the grids reach 128 m from the camera and use about 100 MB of video memory per camera in Godot and Unity. Memory grows with the cube of the voxel resolution.

### Cost

Measured on a GTX 1650 at 1080p with the defaults, in a small test room:

| | Godot 4.8 | Unity 6000.3 |
|---|---:|---:|
| Everything | 3.7 ms | 3.8 ms |
| Without reflections | 2.9 ms | 3.0 ms |
| Everything at 720p | 1.9 ms | 1.4 ms |
| Adding an object while running | 1 to 2 ms CPU, once | no visible spike |

Godot numbers are GPU timestamps, and its color pass adds about 0.35 ms on top. Unity numbers are the change in total frame time.

## Adding an engine

Define the adapter functions required by the headers in `core/`. For example, `fumen_trace.h` requires functions for positions, normals, scene color, projection, view depth, and voxel sampling. Include `fumen_lang.h` before the stage headers. Define `FUMEN_GLSL` before including the headers in a GLSL adapter.

The core does not access textures or assume a UV origin, depth convention, coordinate orientation, or unit scale. The engine adapter handles those details.

## Development

Edit headers in `core/`, then run:

```sh
python tools/sync_core.py
python tools/sync_core.py --check
```

The check verifies the generated engine copies and enforces the shared shader-language subset. Unity shader compilation tests are in `engines/unity/Tests/Editor`.

## Limitations

- The finest voxels are 0.25 m. Smaller details off screen are blocky or missing in reflections and bounce light. Corners next to a wall thinner than a voxel can look slightly dark, which is what keeps sunlight from leaking through it.
- There is a visible change in bounce light where one grid hands over to the next, about 8 m from the camera.
- Changes in light take around 40 frames to settle.
- Off-screen surfaces use one average color per material. Metals are treated as diffuse there.
- Skinned meshes, terrain, multimeshes and particles receive light but do not bounce it off screen.
- Only the brightest or main directional light and the 32 nearest lamps feed the cache. Area lights are ignored.
- Godot: the color pass draws opaque objects a second time, for one viewport. Unity draws them a second time for every camera.
- Direct light and its shadows come from the engine. URP has no light size, so its shadow edges are equally sharp at every distance.
- Unity needs D3D, Vulkan, Metal or a console; OpenGL and WebGL are not supported.
- Unreal uses camera reprojection without per-object motion vectors, and runs after translucency.
- A Godot `FumenEffect` stores one history per effect, so viewports should not share one.
- XR and multiview are not supported.

## License

MIT
