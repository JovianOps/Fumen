# Fumen

Fumen is real-time global illumination and reflections for Unity, Unreal Engine, and Godot. Rays march against the depth buffer first, then continue through a lit voxel version of the scene around the camera, so light arrives from surfaces, lamps and sky the camera cannot see. It does not require lightmap baking.

![Valhalla from four views: Fumen Fast, Fumen Ultra, Lumen High, Lumen Epic and the path-traced reference, with the error and GPU time of each](demo/valhalla.jpg)

Fumen has two modes. **Fumen Fast** is the default and is made for playing. **Fumen Ultra** (Unreal Engine 5 only) is for stills and video. Averages of four views against Unreal Engine 5.9's Lumen on a GTX 1650 at 1920x1080:

| Error against a path-traced render, GPU time per frame | Valhalla | Palace |
|---|---:|---:|
| Fumen Fast | 0.0129, 27.4 ms | 0.0146, 25.0 ms |
| Lumen High | 0.0150, 28.1 ms | 0.0312, 25.6 ms |
| Fumen Ultra | 0.0094, 307 ms | 0.0159, 253 ms |
| Lumen Epic | 0.0104, 40.8 ms | 0.0239, 37.5 ms |

Lower is better for both numbers. Fumen Fast is closer to the reference than Lumen High in both scenes, in about the same time. Fumen Ultra is closer than Lumen Epic on average, but takes 7 times as long. See [how it was measured](#benchmark-scenes).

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
5. **Trace reflections.** The same for surfaces with roughness below 0.4 (Fumen Ultra: all of them). Rougher ones reuse the bounce light.
6. **Accumulate and denoise.** Reprojected history is clamped to local color variance, then filtered using depth and normals. While no light or object changes, up to 128 frames are averaged, so still light stands still. A changed light resets this at once, a moved object partly.
7. **Composite.** Bounce light is multiplied by each pixel's own base color. Unreal has it in the G-buffer, Godot and Unity draw it in a small unlit pass.

Unreal has no cheap way to ask a material for its color, so the plugin measures the average base color and glow of every material while the camera sees it, and how much light its carvings and joints swallow. Until then it guesses from the material's color parameter, or uses gray.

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
4. `r.Fumen 1` is Fumen Fast, `r.Fumen 2` is Fumen Ultra, `r.Fumen 0` turns it off. The other `r.Fumen.*` console variables are in `FumenViewExtension.cpp`.

Fumen Ultra traces at full resolution with 4 rays per pixel and 64 screen steps, traces reflections on every surface, and uses 128 voxels per axis. It needs about 1.2 GB of video memory. Settings that are already higher stay as they are.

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

## Benchmark scenes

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

### Palace against Lumen

![The palace from four views: Fumen Fast, Fumen Ultra, Lumen High, Lumen Epic and the path-traced reference](demo/fumen_vs_lumen.jpg)

Error and GPU time per frame, Unreal Engine 5.9, GTX 1650, 1920x1080:

| | No GI | Fumen Fast | Fumen Ultra | Lumen High | Lumen Epic |
|---|---:|---:|---:|---:|---:|
| Courtyard | 0.0541, 17.1 ms | 0.0160, 24.5 ms | 0.0159, 207.7 ms | 0.0321, 24.8 ms | 0.0255, 37.4 ms |
| Lower gallery | 0.0512, 17.4 ms | 0.0086, 24.6 ms | 0.0102, 278.5 ms | 0.0222, 25.4 ms | 0.0167, 37.0 ms |
| Statues | 0.1126, 18.5 ms | 0.0242, 25.6 ms | 0.0279, 269.4 ms | 0.0478, 26.7 ms | 0.0357, 38.4 ms |
| Upper gallery | 0.0490, 17.7 ms | 0.0094, 25.3 ms | 0.0095, 255.7 ms | 0.0228, 25.6 ms | 0.0179, 37.3 ms |
| **Average** | 0.0667, 17.7 ms | 0.0146, 25.0 ms | 0.0159, 252.8 ms | 0.0312, 25.6 ms | 0.0239, 37.5 ms |

Both Fumen modes are closer to the reference than Lumen Epic in all four views. Fumen Ultra is not better than Fumen Fast here: both are a little too bright under the arches.

**How it was measured.** Error is the average difference from a path-traced render of the same scene (Blender Cycles) in the shaded parts of the picture, in linear color, without the sky. Every mode uses the same models, materials, sun, sky, cameras and fixed exposure, and none is tuned per view. Lumen uses software ray tracing. Each mode gets 800 frames to warm up, 240 more to settle in each view, and 100 to measure. Shadows and anti-aliasing also differ from the reference and are part of the error of every mode. These are two scenes on one graphics card.

An earlier version of the palace gave these errors in Godot: Fumen 0.023, 0.012, 0.025 and 0.010 for the four views in the order above, Godot's SDFGI 0.060, 0.038, 0.074 and 0.034.

To run the comparison yourself, open `demo/unreal/Run.bat` for Valhalla or `RunPalace.bat` for the palace. It needs Unreal Engine 5.9 and Visual Studio with the C++ game tools. It builds the project, shows the scene in all five modes from four views, and ends with the table. On a GTX 1650 a run takes about 15 minutes, most of it for Fumen Ultra; the first start takes longer. Afterwards `F` shows Fumen Fast, `U` Fumen Ultra, `H` Lumen High, `E` Lumen Epic and `O` no GI. Pictures and `results.csv` are written to `demo/unreal/Saved/Results`.

### Valhalla

A timber hall with carved pillars, dragon beams, a roof of golden shields and a feast, built by `demo/make_valhalla.py`. The light comes from fires, which are only glowing meshes, and from the sun through the smoke opening. It is the picture at the top. Unreal Engine 5.9, GTX 1650, 1920x1080:

| | No GI | Fumen Fast | Fumen Ultra | Lumen High | Lumen Epic |
|---|---:|---:|---:|---:|---:|
| Feast hall | 0.0333, 18.8 ms | 0.0126, 26.7 ms | 0.0089, 300.8 ms | 0.0181, 27.7 ms | 0.0107, 41.0 ms |
| Side aisle | 0.0308, 19.5 ms | 0.0133, 27.6 ms | 0.0086, 342.4 ms | 0.0148, 28.5 ms | 0.0106, 40.7 ms |
| Odin's throne | 0.0295, 19.3 ms | 0.0136, 27.3 ms | 0.0108, 294.8 ms | 0.0137, 28.4 ms | 0.0113, 40.7 ms |
| Dragon beam | 0.0258, 19.0 ms | 0.0122, 27.9 ms | 0.0091, 291.1 ms | 0.0135, 28.1 ms | 0.0090, 41.0 ms |
| **Average** | 0.0299, 19.1 ms | 0.0129, 27.4 ms | 0.0094, 307.2 ms | 0.0150, 28.1 ms | 0.0104, 40.8 ms |

- **Shadow depth.** In the feast hall and the side aisle, Lumen High leaves the far walls almost black. Both Fumen modes light them and keep the shade under the tables and behind the barrels.
- **Relief.** On the dragon beam and around Odin's throne, contact shadows keep the carving visible. Lumen Epic is still slightly closer on the dragon beam.
- **Warm light on the ceiling.** Firelight reaches the golden shields in both Fumen modes. They are darker than in the reference.
- **Still wrong.** Fumen Fast is up to a quarter too bright near fires. Polished floor stones miss part of the fire's reflection in both modes.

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
| Contact Shadows | 25 cm | Unreal Engine 5. Reach of the small shadows put back into the bounce light after denoising; 0 disables |
| World Fallback | On | Continue missed rays through the voxel cache |
| Voxel Resolution | 64 | Voxels per axis in each grid |
| Voxel Size | 0.125 m / 12.5 cm | Finest grid; each further grid uses 4x larger voxels |
| Surface Updates | 8192 | Faces relit per grid per frame; lower is cheaper and reacts more slowly |
| Bounce Rays | 1 | Rays per relit face |
| Reflections | On | |
| Reflection Max Roughness | 0.4 | Rougher surfaces reuse the bounce light |
| Max Triangles | 2,000,000 (Unity 500,000) | Counts every copy of a mesh |
| LOD Error | 0.05 m | Godot. The voxels read simplified meshes that stray at most this far |
| Checks Per Frame | 256 | Objects checked for changes per frame; moving ones are checked every frame |
| Albedo Pass / Scale | On / 0.5 | Godot, on `FumenGeometry`. Off flattens textures in bounce light. Scale 1 gives sharper texture edges in the shade for about 1.3 ms |
| Occlude Ambient | On | Unity. Replaces the engine's ambient light with the same light blocked by walls |

Fumen Ultra raises Rays Per Pixel to 4, Steps to 64, Voxel Resolution to 128, Surface Updates to 32768, Bounce Rays to 2 and Reflection Max Roughness to 1, and turns Half Resolution off.

At the defaults the grids reach 128 m from the camera and use about 150 MB of video memory per camera in all three engines. Memory grows with the cube of the voxel resolution.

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
- In Unreal, bounce light near bright emissive meshes such as fires can get up to a quarter brighter over the first 300 frames after something in the scene changes.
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
