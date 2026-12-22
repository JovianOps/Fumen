# Fumen

Fumen is a real-time, one-bounce diffuse global illumination system for Unity, Unreal Engine, and Godot. It traces diffuse rays against the current frame's depth and color, then samples a camera-centered voxel cache when rays leave the screen. It does not require lightmap baking.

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

1. **Update voxel caches.** Two camera-centered caches store radiance with toroidal addressing. The fine cache uses the configured voxel size. The coarse cache uses four times that size. Data that remains inside a cache is retained and decayed; newly exposed voxels are cleared.
2. **Voxelize scene geometry.** Unity and Godot rasterize mesh triangles into geometry, albedo, and normal grids for both cache levels. Unreal uses its global distance field.
3. **Inject visible radiance.** Lit scene color from the current view is written into both caches.
4. **Light unseen geometry.** The cache estimates lighting from the directional light and ambient color. This fills voxels that were not visible to the camera.
5. **Trace diffuse rays.** Rays march against the depth buffer first. Screen hits use scene color. Misses continue through the fine cache and then the coarse cache, with a blend at the transition.
6. **Accumulate and denoise.** Reprojected history is clamped to local color variance, then filtered using depth and normals.
7. **Composite.** Add the estimated bounce light and apply the screen-space AO term.

## Installation

### Unity

Requires Unity 6000.0+, URP 17, and RenderGraph.

1. In Package Manager, choose **Add package from disk** and select `engines/unity/package.json`. A Git URL can use `?path=/engines/unity`.
2. On the URP Renderer asset, choose **Add Renderer Feature** → **Fumen Feature**.
3. Disable MSAA for the camera using Fumen.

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

Requires Godot 4.3+ and the Forward+ renderer.

1. Copy `engines/godot/addons/fumen` to `res://addons/fumen`.
2. Add a Compositor to a WorldEnvironment or Camera3D, then add a `FumenEffect` to its effects.
3. To voxelize off-screen meshes, add one `FumenGeometry` node to the scene. It gathers `MeshInstance3D` nodes and the first `DirectionalLight3D`.

## Settings

Unity and Godot use meters. Unreal uses centimeters. Values below are defaults.

| Setting | Default | Notes |
|---|---:|---|
| Intensity | 1 | Bounce light strength |
| AO Strength | 0.3 | Darkening from nearby screen-space ray hits |
| Rays Per Pixel | 2 | Number of diffuse rays per trace pixel |
| Steps | 16 | Screen-space steps per ray |
| Max Distance | 3 m / 300 cm | Screen-space ray length |
| Thickness | 0.3 m / 30 cm | Depth tolerance for screen-space hits |
| Half Resolution | On | Trace at half the camera resolution |
| Temporal Blend | 0.1 | Weight of the current frame; lower values can increase ghosting |
| Denoise Radius | 1.5 | Radius in trace pixels; 0 disables denoising |
| World Fallback | On | Continue missed rays through the voxel caches |
| Voxel Resolution | 64 | Voxels per axis in each cache |
| Voxel Size | 0.25 m / 25 cm | Fine cache voxel size; coarse cache uses 4× this value |
| World Steps | 48 | Maximum voxel samples per missed ray |
| Voxel Decay | 0.97 | Per-frame retention of cached radiance |
| Mesh Voxelization | On | Uses mesh data in Unity and Godot; uses the global distance field in Unreal |
| Voxelize Layers | All | Unity layer mask or Godot render layers |
| Max Triangles | 500,000 | Unity and Godot triangle limit |
| Shadow Steps | 16 | Voxel steps for directional-light shadows; 0 disables shadows |
| Voxel Albedo | 0.5 | Unreal only; assumed albedo for distance-field geometry |

At the default resolution, each radiance cache covers 16 m (fine) or 64 m (coarse) per side. The two radiance volumes use about 4 MB per view. Unity and Godot use about 4 MB more for geometry buffers when mesh voxelization is enabled.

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

- Lighting for unseen geometry is estimated from one directional light and flat ambient color. Textures, emissive materials, and local lights are not included in that estimate. Unreal uses one assumed albedo for distance-field geometry.
- Unity mesh voxelization requires Read/Write enabled on meshes. Skinned meshes and terrain are skipped. Call `FumenFeature.MarkGeometryDirty()` after adding or removing renderers at runtime. Godot rebuilds when scene nodes change.
- Unity and Godot voxelize each triangle in both cache levels every frame. Use the layer mask and triangle limit to control the work.
- Light outside the coarse cache extent is not available to the fallback.
- Moving objects can leave fading radiance in the caches.
- Unity and Godot use lit color as an albedo estimate during compositing. Unreal reads base color from the GBuffer.
- AO also darkens direct light.
- Unreal uses camera reprojection without per-object motion vectors, and runs after translucency.
- A Godot `FumenEffect` stores one history per effect. Multiple viewports sharing an effect can interfere with each other's history.
- XR and multiview are not supported.

## License

MIT
