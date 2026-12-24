@tool
class_name FumenEffect
extends CompositorEffect
## Fumen global illumination: screen-space rays that continue into a world-space surface cache.
## Add to a WorldEnvironment or Camera3D Compositor. Needs Godot 4.3+ and the Forward+ renderer.
## Add a FumenGeometry node to the scene to feed the surface cache; without it only on-screen light bounces.

const SHADER_DIR := "res://addons/fumen/shaders/"
const KERNELS := ["surface_clear", "voxelize", "distance", "surface_list", "surface_light", "cone_build", "prepare", "trace", "reflect", "temporal", "denoise", "composite"]
const CTX := &"fumen"
const SETTLED_FRAMES := 128.0 # averaged once nothing in the scene changes
const CASCADES := 3 # must match FUMEN_CASCADES in fumen_godot.h
const CASCADE_SCALE := 4.0
const FACES := 6
const UBO_SIZE := 624 # 5 mat4 + 19 vec4, std140; must match fumen_godot.h
## Windows move in steps of this many voxels, so walking does not re-voxelize every frame.
const ORIGIN_SNAP := 4

@export_range(0.0, 4.0) var intensity := 1.0
## Darkens direct light near occluders. Traced bounce light is already occluded, so this is only a stylistic extra.
@export_range(0.0, 1.0) var ao_strength := 0.0
@export_range(1, 8) var rays_per_pixel := 1
@export_range(4, 64) var steps := 16
## World-space length of the screen-space part of a ray.
@export var max_distance := 3.0
## World-space depth a ray may pass behind a surface and still count as a hit.
@export var thickness := 0.3
@export var half_resolution := true
## Weight of the new frame. Lower = smoother, slower to react.
@export_range(0.01, 1.0) var temporal_blend := 0.1
## Denoise radius of the first pass in trace pixels; each further pass doubles it. 0 disables.
@export_range(0.0, 4.0) var denoise_radius := 1.5
@export_range(1, 4) var denoise_passes := 3

@export_group("Surface cache")
@export var world_fallback := true
## Voxels per axis per cascade. There are three cascades, each 4x larger than the last.
@export_range(16, 128) var voxel_resolution := 64
## Voxel size of the finest cascade.
@export var voxel_size := 0.125
## Faces relit per cascade per frame. Fixes the relighting cost; lower values react more slowly.
@export_range(1024, 65536) var surface_updates := 8192
## Bounce rays per relit face.
@export_range(1, 4) var bounce_rays := 1

@export_group("Reflections")
## Off saves about a quarter of the cost. Turn off the environment's reflected light too, or the sky reflects twice.
@export var reflections := true
## Rougher surfaces reuse the bounce light, which costs nothing extra.
@export_range(0.1, 1.0) var reflection_max_roughness := 0.4

var _rd: RenderingDevice
var _shaders := {}
var _pipelines := {}
var _ubo: RID
var _ubo_uniform: RDUniform
var _point: RID
var _linear: RID
var _faces: RID
var _radiance: RID
var _indirect: RID
var _coverage: RID
var _distance: RID
var _scratch: Array[RID] = [RID(), RID()]
var _face_list: RID
var _cone: Array[RID] = [RID(), RID()]
var _voxel_res := 0
var _cascade_size: Array[float] = [0.0, 0.0, 0.0]
var _cascade_origin: Array[Vector3i] = [Vector3i.ZERO, Vector3i.ZERO, Vector3i.ZERO]
var _cascade_version: Array[int] = [-1, -1, -1]
var _next_cascade := 0
var _last_size := Vector2i.ZERO
var _ping := false
var _prev_vp := Projection.IDENTITY
# Frames since something changed. The longer nothing does, the more frames are averaged.
var _still_light := 0
var _still_scene := 0
var _still_view := 0
var _seen_version := -1
var _seen_light := -1


func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_PRE_TRANSPARENT
	needs_motion_vectors = true
	needs_normal_roughness = true
	RenderingServer.call_on_render_thread(_setup)


func _notification(what: int) -> void:
	if what != NOTIFICATION_PREDELETE or _rd == null:
		return
	# Script methods cannot be called here anymore. Freeing a shader also frees its pipeline.
	for rid: RID in [_faces, _radiance, _indirect, _coverage, _distance, _scratch[0], _scratch[1], _cone[0], _cone[1], _face_list, _ubo, _point, _linear] + _shaders.values():
		if rid.is_valid():
			_rd.free_rid(rid)


func _free_scene() -> void:
	for rid: RID in [_faces, _radiance, _indirect, _coverage, _distance, _scratch[0], _scratch[1], _cone[0], _cone[1], _face_list]:
		if rid.is_valid():
			_rd.free_rid(rid)
	_faces = RID()


func _setup() -> void:
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		push_warning("Fumen: no RenderingDevice (Compatibility renderer?). Effect disabled.")
		return
	for k: String in KERNELS:
		var file: RDShaderFile = load(SHADER_DIR + k + ".glsl")
		var spirv := file.get_spirv()
		if spirv.compile_error_compute != "":
			push_error("Fumen: %s.glsl: %s" % [k, spirv.compile_error_compute])
			return
		_shaders[k] = rd.shader_create_from_spirv(spirv)
		_pipelines[k] = rd.compute_pipeline_create(_shaders[k])
	_ubo = rd.uniform_buffer_create(UBO_SIZE)
	_ubo_uniform = RDUniform.new()
	_ubo_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_UNIFORM_BUFFER
	_ubo_uniform.binding = 0
	_ubo_uniform.add_id(_ubo)
	_point = _sampler(rd, RenderingDevice.SAMPLER_FILTER_NEAREST)
	_linear = _sampler(rd, RenderingDevice.SAMPLER_FILTER_LINEAR)
	_rd = rd # set last: _render_callback runs only once setup fully succeeded


func _render_callback(callback_type: int, render_data: RenderData) -> void:
	if _rd == null or callback_type != EFFECT_CALLBACK_TYPE_PRE_TRANSPARENT:
		return
	var buffers := render_data.get_render_scene_buffers() as RenderSceneBuffersRD
	var scene := render_data.get_render_scene_data()
	if buffers == null or scene == null:
		return
	var size := buffers.get_internal_size()
	if size.x == 0 or size.y == 0:
		return
	var normal := buffers.get_texture(&"forward_clustered", &"normal_roughness")
	if not normal.is_valid():
		return

	# Trace-resolution targets live in the scene buffers, which free them on resize.
	var div := 2 if half_resolution else 1
	var tsize := Vector2i(maxi(1, size.x / div), maxi(1, size.y / div))
	if tsize != _last_size:
		buffers.clear_context(CTX) # half_resolution toggled without a viewport resize
	var history_valid := tsize == _last_size and buffers.has_texture(CTX, &"history_a")
	_last_size = tsize
	var trace := _texture(buffers, &"trace", tsize)
	var geometry := _texture(buffers, &"geometry", tsize)
	var filter_a := _texture(buffers, &"filter_a", tsize)
	var filter_b := _texture(buffers, &"filter_b", tsize)
	var lit := _texture(buffers, &"lit", tsize)
	var hist_a := _texture(buffers, &"history_a", tsize)
	var hist_b := _texture(buffers, &"history_b", tsize)
	var info_a := _texture(buffers, &"info_a", tsize, RenderingDevice.DATA_FORMAT_R16G16_SFLOAT)
	var info_b := _texture(buffers, &"info_b", tsize, RenderingDevice.DATA_FORMAT_R16G16_SFLOAT)
	_ping = not _ping
	var hist_read := hist_a if _ping else hist_b
	var hist_write := hist_b if _ping else hist_a

	if _voxel_res != voxel_resolution or not _faces.is_valid():
		_create_scene(voxel_resolution)
	var n := _voxel_res
	var cam: Transform3D = scene.get_cam_transform()
	var world := world_fallback and FumenGeometry.is_ready()

	# At most one cascade is voxelized per frame. The others keep their previous window, which stays valid.
	var rebuild := -1
	var prev_origin := Vector3i.ZERO
	var reset := false
	if world:
		for k in CASCADES:
			var c := (_next_cascade + k) % CASCADES
			var cell := voxel_size * pow(CASCADE_SCALE, c)
			var origin := Vector3i((cam.origin / (cell * ORIGIN_SNAP)).round()) * ORIGIN_SNAP - Vector3i.ONE * (n / 2)
			var resized := not is_equal_approx(_cascade_size[c], cell)
			if _cascade_version[c] == FumenGeometry.version and _cascade_origin[c] == origin and not resized:
				continue
			rebuild = c
			reset = resized or _cascade_version[c] < 0
			prev_origin = _cascade_origin[c]
			_cascade_size[c] = cell
			_cascade_origin[c] = origin
			_cascade_version[c] = FumenGeometry.version
			_next_cascade = (c + 1) % CASCADES
			break
		for c in CASCADES:
			world = world and _cascade_version[c] >= 0 # needs every cascade once

	# Depth-corrected (Vulkan y-down, reverse Z) projection so uv = ndc * 0.5 + 0.5 matches texel rows.
	# Newer Godot releases already return it corrected; reverse Z shows as a non-negative z scale.
	var view := Projection(cam.affine_inverse())
	var projection := scene.get_cam_projection()
	if projection.z.z < 0.0:
		projection = Projection.create_depth_correction(true) * projection
	var vp := projection * view
	var frame := Engine.get_frames_drawn() % 1024
	var f := PackedFloat32Array()
	# Other views, such as the editor's, have no color pass of their own.
	var albedo := RID()
	if FumenGeometry.albedo_texture.is_valid() and FumenGeometry.albedo_view.is_equal_approx(cam):
		albedo = RenderingServer.texture_get_rd_texture(FumenGeometry.albedo_texture)
	for m: Projection in [vp, vp.inverse(), view, Projection(cam), _prev_vp if history_valid else vp]:
		for c: Vector4 in [m.x, m.y, m.z, m.w]:
			f.append_array(PackedFloat32Array([c.x, c.y, c.z, c.w]))
	var vectors: Array[Vector4] = [
		Vector4(intensity, ao_strength, max_distance, thickness),
		Vector4(rays_per_pixel, steps, temporal_blend, reflection_max_roughness if reflections else 0.0),
		Vector4(1.0 / tsize.x, 1.0 / tsize.y, tsize.x, tsize.y),
		Vector4(1.0 / size.x, 1.0 / size.y, size.x, size.y),
		Vector4(frame, 1.0 if history_valid else 0.0, 1.0 if world else 0.0, 1.0 if albedo.is_valid() else 0.0),
		Vector4(n, surface_updates, bounce_rays, FumenGeometry.light_count),
		FumenGeometry.sun_dir,
		FumenGeometry.sun_color,
		FumenGeometry.ambient,
	]
	vectors.append_array(FumenGeometry.sky)
	for c in CASCADES:
		var o := _cascade_origin[c]
		vectors.append(Vector4(o.x, o.y, o.z, _cascade_size[c]))
	var inv := projection.inverse()
	vectors.append(Vector4(-inv.z.z, -inv.w.z, inv.z.w, inv.w.w))
	for v in vectors:
		f.append_array(PackedFloat32Array([v.x, v.y, v.z, v.w]))
	_still_light = _still_light + 1 if _seen_light == FumenGeometry.light_version and not reset else 0
	_still_scene = _still_scene + 1 if _seen_version == FumenGeometry.version else 0
	_still_view = _still_view + 1 if vp == _prev_vp else 0
	_seen_light = FumenGeometry.light_version
	_seen_version = FumenGeometry.version
	_prev_vp = vp
	_rd.buffer_update(_ubo, 0, UBO_SIZE, f.to_byte_array())

	var color := buffers.get_color_layer(0)
	var depth := buffers.get_depth_layer(0)
	var velocity := buffers.get_velocity_layer(0)
	var groups := Vector3i((tsize.x + 7) / 8, (tsize.y + 7) / 8, 1)
	var gbuffer := [_tex(0, _point, depth), _tex(1, _point, normal)]

	if rebuild >= 0:
		_voxelize(rebuild, prev_origin, reset)
	var scene_set := []
	if FumenGeometry.is_ready():
		scene_set = [_img(0, _faces), _img(1, _radiance), _tex(2, _point, _distance), _buf(3, FumenGeometry.instances)]
	else:
		scene_set = [_img(0, _faces), _img(1, _radiance), _tex(2, _point, _distance), _buf(3, _face_list)] # bound but never read
	if world:
		for c in CASCADES:
			_dispatch("surface_light", [_img(0, _indirect), _buf(1, _face_list), _buf(2, FumenGeometry.lights)],
					Vector3i((surface_updates + 63) / 64, 1, 1), scene_set, _push(_cascade_origin[c], c, Vector3i.ZERO, int(255.0 * _settled())))

	if world:
		var c := frame % CASCADES
		for mip in 2:
			_dispatch("cone_build", [_tex(0, _point, _cone[1 - mip]), _img(1, _cone[mip])], Vector3i.ONE * (((n >> mip) + 5) / 4), scene_set,
					_push(_cascade_origin[c], c, Vector3i.ZERO, mip))
	_dispatch("prepare", gbuffer + [_img(2, geometry)], groups)
	_dispatch("trace", gbuffer + [_tex(2, _linear, lit if history_valid else color), _tex(3, _point, velocity), _img(4, trace), _tex(5, _point, geometry), _tex(6, _linear, _cone[0]), _tex(7, _linear, _cone[1])], groups, scene_set)
	_dispatch("temporal", gbuffer + [_tex(2, _point, velocity), _tex(3, _point, trace), _tex(4, _linear, hist_read), _img(5, hist_write),
			_tex(6, _point, info_a if _ping else info_b), _img(7, info_b if _ping else info_a)], groups, [], _settle(_settled()))
	var gi := hist_write
	var reflection := trace # bound but not read when reflections are off
	if denoise_radius > 0.0:
		for i in denoise_passes:
			var target := filter_a if i % 2 == 0 else filter_b
			var radius := PackedFloat32Array([denoise_radius * (1 << i), 0, 0, 0, 0, 0, 0, 0])
			_dispatch("denoise", gbuffer + [_tex(2, _point, gi), _img(3, target), _tex(4, _point, geometry)], groups, [], radius.to_byte_array())
			gi = target
	if reflections:
		var raw := _texture(buffers, &"reflect", tsize)
		var ra := _texture(buffers, &"reflect_history_a", tsize)
		var rb := _texture(buffers, &"reflect_history_b", tsize)
		var ria := _texture(buffers, &"reflect_info_a", tsize, RenderingDevice.DATA_FORMAT_R16G16_SFLOAT)
		var rib := _texture(buffers, &"reflect_info_b", tsize, RenderingDevice.DATA_FORMAT_R16G16_SFLOAT)
		var smooth := _texture(buffers, &"reflect_filtered", tsize)
		reflection = _texture(buffers, &"reflect_out", tsize)
		_dispatch("reflect", gbuffer + [_tex(2, _linear, lit if history_valid else color), _tex(3, _point, velocity), _img(4, raw), _tex(5, _point, geometry), _tex(6, _linear, _cone[0]), _tex(7, _linear, _cone[1])], groups, scene_set)
		_dispatch("temporal", gbuffer + [_tex(2, _point, velocity), _tex(3, _point, raw), _tex(4, _linear, ra if _ping else rb), _img(5, rb if _ping else ra),
				_tex(6, _point, ria if _ping else rib), _img(7, rib if _ping else ria)], groups, [], _settle(minf(_settled(), maxf(0.15, _still_view / 120.0))))
		for i in 2:
			var push := PackedFloat32Array([1.5 * (1 << i), 1, 0, 0, 0, 0, 0, 0])
			_dispatch("denoise", gbuffer + [_tex(2, _point, (rb if _ping else ra) if i == 0 else smooth), _img(3, smooth if i == 0 else reflection), _tex(4, _point, geometry)], groups, [], push.to_byte_array())
	_dispatch("composite", gbuffer + [_tex(2, _point, gi), _img(3, color), _img(4, lit), _tex(5, _point, geometry), _tex(6, _point, reflection), _tex(7, _linear, albedo if albedo.is_valid() else trace)],
			Vector3i((size.x + 7) / 8, (size.y + 7) / 8, 1), scene_set)


func _voxelize(c: int, prev_origin: Vector3i, reset: bool) -> void:
	var n := _voxel_res
	var vg := Vector3i.ONE * ((n + 3) / 4)
	var origin := _cascade_origin[c]
	_dispatch("surface_clear", [_img(0, _faces), _img(1, _scratch[0]), _img(2, _coverage)], vg, [], _push(origin, c, Vector3i.ZERO, 0))
	_dispatch("voxelize", [_img(0, _faces), _img(1, _scratch[0]), _buf(2, FumenGeometry.vertices), _buf(3, FumenGeometry.indices),
			_buf(4, FumenGeometry.chunks), _buf(5, FumenGeometry.instances), _img(6, _coverage)],
			Vector3i(FumenGeometry.chunk_count, 1, 1), [], _push(origin, c, Vector3i.ZERO, 0))
	_dispatch("distance", [_img(0, _scratch[0]), _img(1, _scratch[1])], vg, [], _push(origin, c, Vector3i.ZERO, 0))
	_dispatch("distance", [_img(0, _scratch[1]), _img(1, _scratch[0])], vg, [], _push(origin, c, Vector3i.ZERO, 1))
	_dispatch("distance", [_img(0, _scratch[0]), _img(1, _distance)], vg, [], _push(origin, c, Vector3i.ZERO, 2))
	_rd.buffer_clear(_face_list, c * 4, 4)
	_dispatch("surface_list", [_img(0, _faces), _img(1, _radiance), _img(2, _indirect), _buf(3, _face_list), _img(4, _distance), _img(5, _coverage), _buf(6, FumenGeometry.instances)], vg, [],
			_push(origin, c, prev_origin, 1 if reset else 0))


func _create_scene(n: int) -> void:
	_free_scene()
	var fmt := RDTextureFormat.new()
	fmt.texture_type = RenderingDevice.TEXTURE_TYPE_3D
	fmt.format = RenderingDevice.DATA_FORMAT_R32_SINT
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_ATOMIC_BIT
	fmt.width = n * CASCADES
	fmt.height = n
	fmt.depth = n * FACES
	_faces = _rd.texture_create(fmt, RDTextureView.new())
	fmt.width = n * 5 # coverage, how much of it glows, the sample points of both, then the light of the lamps
	_coverage = _rd.texture_create(fmt, RDTextureView.new())
	fmt.width = n * CASCADES
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
	_radiance = _rd.texture_create(fmt, RDTextureView.new())
	fmt.depth = n * FACES * 2 # the back half counts how often each face was lit
	_indirect = _rd.texture_create(fmt, RDTextureView.new())
	fmt.depth = n * FACES
	fmt.format = RenderingDevice.DATA_FORMAT_R8_UINT
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	fmt.depth = n
	_distance = _rd.texture_create(fmt, RDTextureView.new())
	fmt.width = n
	for i in 2:
		_scratch[i] = _rd.texture_create(fmt, RDTextureView.new())
	fmt.format = RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
	for mip in 2:
		var m := (n >> mip) + 2
		fmt.width = m * CASCADES
		fmt.height = m
		fmt.depth = m * FACES
		_cone[mip] = _rd.texture_create(fmt, RDTextureView.new())
	_face_list = _rd.storage_buffer_create(16 + CASCADES * n * n * n * 4)
	_voxel_res = n
	_cascade_version = [-1, -1, -1]


func _texture(buffers: RenderSceneBuffersRD, name: StringName, size: Vector2i, format := RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT) -> RID:
	if not buffers.has_texture(CTX, name):
		var fmt := RDTextureFormat.new()
		fmt.width = size.x
		fmt.height = size.y
		fmt.format = format
		fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		# Not create_texture(): its argument list changed between Godot 4.x releases.
		buffers.create_texture_from_format(CTX, name, fmt, RDTextureView.new(), true)
	return buffers.get_texture(CTX, name)


# Frames to average and how far history may stray from the current neighborhood, for temporal.glsl.
func _settle(settled: float) -> PackedByteArray:
	var least := 1.0 / temporal_blend
	var frames := lerpf(least, maxf(least, SETTLED_FRAMES), settled)
	return PackedFloat32Array([frames, 2.0 + 6.0 * settled, 0, 0, 0, 0, 0, 0]).to_byte_array()


# 0 while light is changing, 1 once nothing has changed for a while. A moving object only changes the light near
# it, so it holds the average low instead of making the whole picture flicker.
func _settled() -> float:
	var light := clampf((_still_light - 90) / 120.0, 0.0, 1.0)
	return minf(light, clampf(0.2 + (_still_scene - 180) / 120.0, 0.2, 1.0))


# Matches the Push block of the surface cache kernels.
func _push(origin: Vector3i, cascade: int, prev_origin: Vector3i, value: int) -> PackedByteArray:
	return PackedInt32Array([origin.x, origin.y, origin.z, cascade, prev_origin.x, prev_origin.y, prev_origin.z, value]).to_byte_array()


func _dispatch(kernel: String, uniforms: Array, groups: Vector3i, scene_set: Array = [], push := PackedByteArray()) -> void:
	var shader: RID = _shaders[kernel]
	var list := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, _pipelines[kernel])
	_rd.compute_list_bind_uniform_set(list, UniformSetCacheRD.get_cache(shader, 0, [_ubo_uniform]), 0)
	_rd.compute_list_bind_uniform_set(list, UniformSetCacheRD.get_cache(shader, 1, uniforms), 1)
	if not scene_set.is_empty():
		_rd.compute_list_bind_uniform_set(list, UniformSetCacheRD.get_cache(shader, 2, scene_set), 2)
	if not push.is_empty():
		_rd.compute_list_set_push_constant(list, push, push.size())
	_rd.compute_list_dispatch(list, groups.x, groups.y, groups.z)
	_rd.compute_list_end()


func _sampler(rd: RenderingDevice, filter: RenderingDevice.SamplerFilter) -> RID:
	var s := RDSamplerState.new()
	s.min_filter = filter
	s.mag_filter = filter
	return rd.sampler_create(s) # clamps to the edge by default


func _tex(binding: int, sampler: RID, texture: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
	u.binding = binding
	u.add_id(sampler)
	u.add_id(texture)
	return u


func _buf(binding: int, buffer: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	u.binding = binding
	u.add_id(buffer)
	return u


func _img(binding: int, texture: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	u.binding = binding
	u.add_id(texture)
	return u
