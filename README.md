# Fumen

Fumen is real-time global illumination and reflections for Unity, Unreal Engine, and Godot. Rays march against the depth buffer first, then continue through a lit voxel version of the scene around the camera, so light arrives from surfaces, lamps and sky the camera cannot see. It does not require lightmap baking.

![The benchmark palace from four views: path-traced reference, Fumen in Godot and Unreal, Lumen Epic and Lumen High, with the error of each](demo/fumen_vs_lumen.jpg)

In this scene Fumen is closer to the path-traced reference than Lumen in all four views. See [how it was measured](#benchmark-scene). In the second scene, a dark hall lit mostly by fire, [Lumen is closer](#valhalla).

The rendering logic is shared in `core/`. Engine adapters provide texture access, projection and depth handling, and engine-specific scene data.

| Path | Contents |
|---|---|
| `core/` | Shared HLSL/GLSL-compatible shader code |
| `engines/unity/` | Unity 6 package for URP 17 and RenderGraph |
| `engines/unreal/Fumen/` | Unreal Engine 5 plugin |
| `engines/unreal4/Fumen/` | Unreal Engine 4.27 plugin |
| `engines/godot/addons/fumen/` | Godot 4.3+ compositor effect |
| `demo/` | Detailed benchmark scene, playable in Godot |
| `demo/unreal/` | Benchmark only: Fumen against Lumen in Unreal 5.9 |
| `tools/sync_core.py` | Copies shared headers into each engine package and checks for stale copies |

## Rendering steps

Godot, Unity and Unreal Engine 5:

1. **Voxelize.** Three nested camera-centered grids hold the scene, 64 voxels per axis each, with voxels of 0.125 m, 0.5 m and 2 m. A voxel stores up to six faces, one per direction, so the two sides of a thin wall never share light. Each face remembers where the surface lies inside its voxel, and rays hit that plane, not the voxel. Surfaces that fill only part of their voxel stop only that part of the rays, so a thin column or a railing neither blocks light like a wall nor vanishes. Only grids whose contents changed are rebuilt, at most one per frame.
2. **Relight.** A fixed number of faces per frame is relit with the sun, up to 32 nearby lamps, emissive materials, the sky, and a bounce ray that reads the same cache. Light therefore bounces more than once, over several frames, and the cost does not grow with the scene.
3. **Filter (VXGI).** The lit faces are averaged into coarser voxels, as in voxel cone tracing.
4. **Trace bounce light.** One ray per pixel at half resolution: screen first, then an exact march through the voxels. The hit reads the filtered voxels with the width of a cone. Classic full cones were tried and leaked at wall edges; the exact ray does not.
5. **Trace reflections.** The same for surfaces with roughness below 0.5. Rougher ones reuse the bounce light.
6. **Accumulate and denoise.** Reprojected history is clamped to local color variance, then filtered using depth and normals. While no light or object changes, up to 128 frames are averaged, so still light stands still. A changed light resets this at once, a moved object partly.
7. **Composite.** Bounce light is multiplied by each pixel's own base color. Unreal has it in the G-buffer, Godot and Unity draw it in a small unlit pass.

Unreal has no cheap way to ask a material for its color, so the plugin measures the average base color and glow of every material while the camera sees it. Until then it guesses from the material's color parameter, or uses gray.

The Unreal 4.27 plugin still uses an older cache with two grids, one directional light, one bounce and no reflections, fed by the global distance field.

## Installation

### Unity

Requires Unity 6000.0+, URP 17, and RenderGraph. Tested on 6000.3 with D3D12.

1. In Package Manager, choose **Add package from disk** and select `engines/unity/package.json`. A Git URL can use `?path=/engines/unity`.
2. On the URP Renderer asset, choose **Add Renderer Feature** → **Fumen Feature**.
3. Disable MSAA for the camera using Fumen.
4. For reflections, set Lighting → Environment Reflections → Intensity to 0, or the sky reflects twice.
5. If objects use lightmaps or light probes, turn off **Occlude Ambient** on the feature.

### Unreal Engine

Tested on Unreal Engine 5.9 with D3D12; older versions are untested and may need code changes. Requires deferred shading, and Substrate disabled.

1. Copy `engines/unreal/Fumen` to `<Project>/Plugins/Fumen` and rebuild.
2. Set Project Settings → Dynamic Global Illumination Method and Reflection Method to **None** to avoid counting light twice.
3. Use movable lights. Static lights are skipped, because their bounce light is already in the lightmaps.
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
5. Put things too small for the voxels that move all the time, such as a held gun or bullets, on a render layer that `FumenGeometry.layers` leaves out. They still receive bounce light and cast shadows. Set a flash's **Bake Mode** to Disabled.
6. Set the environment's ambient light and reflected light to **Disabled**. Fumen then lights the scene with the sky, blocked by walls. With ambient light on, the engine adds it everywhere and Fumen leaves the sky out.

## Benchmark scene

`demo/` builds a carved palace courtyard out of 595 objects and 5.8 million triangles, and opens it in Godot 4.8.

1. Run `python demo/setup.py` (needs numpy).
2. Open `demo/godot` in Godot and press F5. The first import takes a few minutes.
3. Keys: `1` no GI, `2` Fumen, `3` Fumen without reflections, `4` Godot's SDFGI, `F1` to `F4` views, `B` benchmark, `M` moving statue, `G` game. Hold the right mouse button to look, WASD to fly. GPU time is on screen.

`B` takes about two minutes and writes `demo/godot/results/benchmark.csv` with a screenshot of every view. After changing the addon, run `setup.py` again.

`G` starts a small shooter in the same palace. Eight statues move only while you are not looking; break them all before they strike you three times. Supply crates hold an M4A1-S and an AK-47, and five pages tell what happened in the palace and change the ending (`demo/godot/story.gd`). An AI partner covers your back, warns you and shoots; his gaze does not stop the statues, and if one strikes him he turns to stone unless you help him up in time. Lamps, vases and debris can be shot too. The lamps are emissive meshes without a light, so Fumen does all their lighting, and it goes out when they break. On a GTX 1650 it runs at about 60 to 75 fps, drawn at 74% resolution and scaled up to 1080p. `F` switches to full resolution. The models, textures and sounds are in `demo/godot/game`, made by `demo/make_game_assets.py` in Blender. It bakes the wear, dust, seams and cloth of each gun and of the partner into one set of textures.

GTX 1650, 1080p, whole frame on the GPU:

| View | No GI | Fumen | Fumen, no reflections | SDFGI |
|---|---:|---:|---:|---:|
| Courtyard | 5.3 ms | 14.3 ms | 12.3 ms | 9.0 ms |
| Lower gallery | 5.0 ms | 14.0 ms | 12.5 ms | 8.5 ms |
| Statues | 5.0 ms | 14.0 ms | 12.7 ms | 8.9 ms |
| Upper gallery | 4.7 ms | 13.6 ms | 12.1 ms | 8.4 ms |
| Moving statue | 5.3 ms | 15.6 ms | 13.6 ms | 9.1 ms |

About 2 ms of every column is the 8192 sun shadow map and SMAA.

Average error in the shaded parts of the picture against a path-traced render of the same scene (Blender Cycles, linear color, sky left out, lower is better). Lumen ran in Unreal 5.9 with the same models, materials, sun, sky and cameras, software ray tracing, at 1080p on the same card:

| | Fumen, Godot | Fumen, Unreal | Lumen, Epic | Lumen, High | SDFGI |
|---|---:|---:|---:|---:|---:|
| Courtyard | 0.023 | 0.021 | 0.025 | 0.031 | 0.060 |
| Lower gallery | 0.012 | 0.012 | 0.016 | 0.021 | 0.038 |
| Statues | 0.025 | 0.028 | 0.034 | 0.046 | 0.074 |
| Upper gallery | 0.010 | 0.010 | 0.018 | 0.023 | 0.034 |
| Cost over no GI | 9 ms | 7 ms | 19 ms | 8 ms | 4 ms |

The picture at the top shows these views side by side. Fumen and Lumen had 800 frames to settle in each view, SDFGI 220. After 220 frames Fumen's courtyard is at 0.025, level with Lumen Epic. Unreal shows a few small holes in the floor, made by Nanite; leaving those areas out does not change the order. This is one scene. The engines also differ in shadows and anti-aliasing, which is part of the error.

To run this comparison yourself, open `demo/unreal/Run.bat`. It needs Unreal Engine 5.9 and Visual Studio with the C++ game tools. It builds the project, shows a scene with no GI, Fumen, Lumen High and Lumen Epic from all four views, and ends with a table of error and GPU time. The run takes about five minutes; the first start takes longer. Pictures and `results.csv` are written to `demo/unreal/Saved/Results`. `Run.bat` shows Valhalla, `RunPalace.bat` the palace. Each mode gets 800 frames to warm up and 240 more per view, so numbers differ slightly from the table above.

### Valhalla

![Valhalla from four views: Fumen, Lumen High, Lumen Epic and the path-traced reference](demo/valhalla.jpg)

A timber hall with carved pillars, dragon beams, a roof of golden shields and a feast, 8 million triangles, built by `demo/make_valhalla.py`. The light comes from fires, which are only glowing meshes, and from the sun through the smoke opening. Unreal 5.9, GTX 1650, 1920x1080:

| Average of four views | Error | GPU time per frame |
|---|---:|---:|
| No GI | 0.034 | 18.6 ms |
| Fumen | 0.022 | 26.5 ms |
| Lumen High | 0.016 | 27.2 ms |
| Lumen Epic | 0.012 | 39.7 ms |

Lumen wins this scene in every view. Fumen is too bright away from the fires, too weak right beside them, and loses carving detail.

Known weak spots: on walls more than about 13 m from the camera, which use the coarse grids, thin walls let a little light through, and distant upper floors come out slightly red. A larger Voxel Size moves that distance out and loses detail nearby.

## Settings

Unity and Godot use meters. Unreal uses centimeters. Values below are defaults.

| Setting | Default | Notes |
|---|---:|---|
| Intensity | 1 | Bounce light strength |
| AO Strength | 0 | Extra darkening near screen-space ray hits |
| Rays Per Pixel | 1 | 2 is smoother in motion and costs about half as much again |
| Steps | 16 | Screen-space steps per ray |
| Max Distance | 3 m / 300 cm | Screen-space ray length |
| Thickness | 0.3 m / 30 cm | Depth tolerance for screen-space hits |
| Half Resolution | On | Trace at half the camera resolution |
| Temporal Blend | 0.1 | Weight of the current frame while light changes; lower values can increase ghosting |
| Denoise Radius | 1.5 | Radius in trace pixels; each further pass doubles it; 0 disables denoising |
| Denoise Passes | 3 | |
| World Fallback | On | Continue missed rays through the voxel cache |
| Voxel Resolution | 64 | Voxels per axis in each grid |
| Voxel Size | 0.125 m / 12.5 cm | Finest grid; each further grid uses 4x larger voxels |
| Surface Updates | 8192 | Faces relit per grid per frame; lower is cheaper and reacts more slowly |
| Bounce Rays | 1 | Rays per relit face |
| Reflections | On | |
| Reflection Max Roughness | 0.5 | Rougher surfaces reuse the bounce light |
| Max Triangles | 2,000,000 (Unity, Unreal 500,000) | Counts every copy of a mesh |
| LOD Error | 0.05 m | Godot. The voxels read simplified meshes that stray at most this far |
| Checks Per Frame | 256 | Objects checked for changes per frame; moving ones are checked every frame |
| Albedo Pass / Scale | On / 0.5 | Godot, on `FumenGeometry`. Off flattens textures in bounce light. Scale 1 gives sharper texture edges in the shade for about 1.3 ms |
| Occlude Ambient | On | Unity. Replaces the engine's ambient light with the same light blocked by walls |

At the defaults the grids reach 128 m from the camera and use about 120 MB of video memory per camera in all three engines. Memory grows with the cube of the voxel resolution.

### Cost

Measured on a GTX 1650 at 1080p with the defaults, in a small test room:

| | Godot 4.8 | Unity 6000.3 |
|---|---:|---:|
| Everything | 4.4 ms | 5.0 ms |
| Without reflections | 3.9 ms | 4.2 ms |
| Everything at 720p | 2.6 ms | 2.1 ms |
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

- The finest voxels are 0.125 m. Smaller details off screen are blocky or missing in reflections and bounce light. Detail that fills less than about a sixth of a voxel does not block or bounce light off screen.
- There is a visible change in bounce light where one grid hands over to the next, about 8 m from the camera.
- Changes in light take around 40 frames to settle in a room and 80 to 150 in the palace demo.
- A lamp that flickers all the time keeps the averaging short, so bounce light is noisier while it does.
- Off-screen surfaces use one average color per material. Metals are treated as diffuse there.
- Skinned meshes, terrain, multimeshes and particles receive light but do not bounce it off screen. Instanced static meshes do bounce it in Unreal 5.
- Only the brightest or main directional light and the 32 nearest lamps feed the cache. Area lights are ignored in Godot and Unity.
- Godot: the color pass draws opaque objects a second time, for one viewport. Unity draws them a second time for every camera.
- Direct light and its shadows come from the engine. URP has no light size, so its shadow edges are equally sharp at every distance.
- Unity needs D3D, Vulkan, Metal or a console; OpenGL and WebGL are not supported.
- Unreal: runs after translucency, so glass and particles in front of a surface are lit like that surface. Nanite meshes enter the voxels as their simpler fallback mesh. In a closed dark room, a very faint glow stays in the corners for several hundred frames after a glowing object is removed. Unreal 4.27 uses camera reprojection without per-object motion vectors.
- A Godot `FumenEffect` stores one history per effect, so viewports should not share one.
- XR and multiview are not supported.

## License

MIT
