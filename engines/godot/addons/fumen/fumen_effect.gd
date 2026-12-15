@tool
class_name FumenEffect
extends CompositorEffect
## Fumen screen-space GI with a world-space voxel fallback.
## Add to a WorldEnvironment or Camera3D Compositor. Needs Godot 4.3+ and the Forward+ renderer.
## Add a FumenGeometry node to the scene to voxelize meshes the camera has not seen.

const SHADER_DIR := "res://addons/fumen/shaders/"
const KERNELS := ["voxel_update", "geometry_clear", "voxelize", "voxel_inject", "voxel_light", "trace", "temporal", "denoise", "composite"]
const CTX := &"fumen"
const UBO_SIZE := 512 # 4 mat4 + 16 vec4, std140; must match fumen_godot.h
const VOXEL_CASCADE_COUNT := 2
const COARSE_CASCADE_SCALE := 4.0

@export_range(0.0, 4.0) var intensity := 1.0
@export_range(0.0, 1.0) var ao_strength := 0.3
@export_range(1, 8) var rays_per_pixel := 2
@export_range(4, 64) var steps := 16
## World-space ray length.
@export var max_distance := 3.0
## World-space depth a ray may pass behind a surface and still count as a hit.
@export var thickness := 0.3
@export var half_resolution := true
## Weight of the new frame. Lower = smoother, more ghosting.
@export_range(0.01, 1.0) var temporal_blend := 0.1
## Denoise radius in trace pixels. 0 disables.
@export_range(0.0, 4.0) var denoise_radius := 1.5

@export_group("World-space fallback")
@export var world_fallback := true
## Voxels per axis per cascade. Fumen keeps fine and 4x-coarser caches.
@export_range(16, 128) var voxel_resolution := 64
@export var voxel_size := 0.25
@export_range(4, 128) var world_steps := 48
## Per-frame retention of cached voxels. Lower forgets moved objects faster.
@export_range(0.5, 1.0) var voxel_decay := 0.97

var _rd: RenderingDevice
var _shaders := {}
var _pipelines := {}
var _ubo: RID
var _ubo_uniform: RDUniform
var _point: RID
var _linear: RID
var _linear_repeat: RID
var _voxels: Array[RID] = [RID(), RID()]
var _geometry: Array[RID] = [RID(), RID()]
var _geometry_normal: Array[RID] = [RID(), RID()]
var _voxel_res := 0
var _voxel_sizes := [0.0, 0.0]
var _voxel_origins := [Vector3i.ZERO, Vector3i.ZERO]
var _last_size := Vector2i.ZERO
var _ping := false


func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_PRE_TRANSPARENT
	needs_motion_vectors = true
	needs_normal_roughness = true
	RenderingServer.call_on_render_thread(_setup)


func _notification(what: int) -> void:
	if what != NOTIFICATION_PREDELETE or _rd == null:
		return
	# Freeing a shader also frees its pipeline.
	for rid in _voxels + _geometry + _geometry_normal + [_ubo, _point, _linear, _linear_repeat] + _shaders.values():
		if rid.is_valid():
			_rd.free_rid(rid)


func _setup() -> void:
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		push_warning("Fumen: no RenderingDevice (Compatibility renderer?). Effect disabled.")
		return
	for k in KERNELS:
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
	_point = _sampler(rd, RenderingDevice.SAMPLER_FILTER_NEAREST, RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE)
	_linear = _sampler(rd, RenderingDevice.SAMPLER_FILTER_LINEAR, RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE)
	_linear_repeat = _sampler(rd, RenderingDevice.SAMPLER_FILTER_LINEAR, RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT)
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
	var denoised := _texture(buffers, &"denoised", tsize)
	var hist_a := _texture(buffers, &"history_a", tsize)
	var hist_b := _texture(buffers, &"history_b", tsize)
	_ping = not _ping
	var hist_read := hist_a if _ping else hist_b
	var hist_write := hist_b if _ping else hist_a

	# Keep fine and 4x-coarser caches at the same voxel resolution.
	var resets := [false, false]
	if _voxel_res != voxel_resolution or not _voxels[0].is_valid() or not _voxels[1].is_valid():
		for i in VOXEL_CASCADE_COUNT:
			for rid in [_voxels[i], _geometry[i], _geometry_normal[i]]:
				if rid.is_valid():
					_rd.free_rid(rid)
		var fmt := RDTextureFormat.new()
		fmt.texture_type = RenderingDevice.TEXTURE_TYPE_3D
		fmt.width = voxel_resolution
		fmt.height = voxel_resolution
		fmt.depth = voxel_resolution
		fmt.format = RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
		fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		for i in VOXEL_CASCADE_COUNT:
			_voxels[i] = _rd.texture_create(fmt, RDTextureView.new())
		fmt.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
		fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		for i in VOXEL_CASCADE_COUNT:
			_geometry[i] = _rd.texture_create(fmt, RDTextureView.new())
			_geometry_normal[i] = _rd.texture_create(fmt, RDTextureView.new())
		_voxel_res = voxel_resolution
		resets = [true, true]
	var n := _voxel_res
	var cam: Transform3D = scene.get_cam_transform()
	var sizes := [voxel_size, voxel_size * COARSE_CASCADE_SCALE]
	var origins: Array[Vector3i] = [Vector3i.ZERO, Vector3i.ZERO]
	var prev_origins: Array[Vector3i] = [Vector3i.ZERO, Vector3i.ZERO]
	for i in VOXEL_CASCADE_COUNT:
		if not is_equal_approx(_voxel_sizes[i], sizes[i]):
			_voxel_sizes[i] = sizes[i]
			resets[i] = true
		origins[i] = Vector3i((cam.origin / sizes[i]).floor()) - Vector3i.ONE * (n / 2)
		prev_origins[i] = origins[i] if resets[i] else _voxel_origins[i]
		_voxel_origins[i] = origins[i]
	var world := world_fallback
	var tris := FumenGeometry.triangle_count if world and FumenGeometry.triangles.is_valid() and FumenGeometry.instances.is_valid() else 0

	# Depth-corrected (Vulkan y-down, reverse Z) projection so uv = ndc * 0.5 + 0.5 matches texel rows.
	var view := Projection(cam.affine_inverse())
	var vp := Projection.create_depth_correction(true) * scene.get_cam_projection() * view
	var vmin := Vector3(origins[0]) * sizes[0]
	var coarse_vmin := Vector3(origins[1]) * sizes[1]

	var f := PackedFloat32Array()
	for m: Projection in [vp, vp.inverse(), view, Projection(cam)]:
		for c: Vector4 in [m.x, m.y, m.z, m.w]:
			f.append_array(PackedFloat32Array([c.x, c.y, c.z, c.w]))
	for v: Vector4 in [
		Vector4(intensity, ao_strength, max_distance, thickness),
		Vector4(rays_per_pixel, steps, temporal_blend, denoise_radius),
		Vector4(1.0 / tsize.x, 1.0 / tsize.y, tsize.x, tsize.y),
		Vector4(sizes[0], n, voxel_decay, world_steps if world else 0),
		Vector4(vmin.x, vmin.y, vmin.z, n * sizes[0]),
		Vector4(origins[0].x, origins[0].y, origins[0].z, 1.0 if resets[0] else 0.0),
		Vector4(prev_origins[0].x, prev_origins[0].y, prev_origins[0].z, 0.0),
		Vector4(Engine.get_frames_drawn() % 1024, 1.0 if history_valid else 0.0, tris, 0.0),
		Vector4(1.0 / size.x, 1.0 / size.y, size.x, size.y),
		FumenGeometry.sun_dir,
		FumenGeometry.sun_color,
		FumenGeometry.ambient,
		Vector4(sizes[1], n, voxel_decay, world_steps if world else 0),
		Vector4(coarse_vmin.x, coarse_vmin.y, coarse_vmin.z, n * sizes[1]),
		Vector4(origins[1].x, origins[1].y, origins[1].z, 1.0 if resets[1] else 0.0),
		Vector4(prev_origins[1].x, prev_origins[1].y, prev_origins[1].z, 0.0),
	]:
		f.append_array(PackedFloat32Array([v.x, v.y, v.z, v.w]))
	_rd.buffer_update(_ubo, 0, UBO_SIZE, f.to_byte_array())

	var color := buffers.get_color_layer(0)
	var depth := buffers.get_depth_layer(0)
	var velocity := buffers.get_velocity_layer(0)
	var groups := Vector3i((tsize.x + 7) / 8, (tsize.y + 7) / 8, 1)

	if world:
		var vg := (n + 3) / 4
		var voxel_param_base := 19 * 4
		for i in VOXEL_CASCADE_COUNT:
			var origin := origins[i]
			var prev_origin := prev_origins[i]
			var reset := resets[i]
			var vmin_i := Vector3(origin) * sizes[i]
			f[voxel_param_base] = sizes[i]
			f[voxel_param_base + 4] = vmin_i.x
			f[voxel_param_base + 5] = vmin_i.y
			f[voxel_param_base + 6] = vmin_i.z
			f[voxel_param_base + 8] = origin.x
			f[voxel_param_base + 9] = origin.y
			f[voxel_param_base + 10] = origin.z
			f[voxel_param_base + 11] = 1.0 if reset else 0.0
			f[voxel_param_base + 12] = prev_origin.x
			f[voxel_param_base + 13] = prev_origin.y
			f[voxel_param_base + 14] = prev_origin.z
			_rd.buffer_update(_ubo, 0, UBO_SIZE, f.to_byte_array())
			_dispatch("voxel_update", [_img(0, _voxels[i])], Vector3i(vg, vg, vg))
			if tris > 0:
				_dispatch("geometry_clear", [_img(0, _geometry[i]), _img(1, _geometry_normal[i])], Vector3i(vg, vg, vg))
				_dispatch("voxelize", [_buf(0, FumenGeometry.triangles), _buf(1, FumenGeometry.instances),
						_img(2, _geometry[i]), _img(3, _geometry_normal[i])], Vector3i((tris + 63) / 64, 1, 1))
			_dispatch("voxel_inject", [_tex(0, _point, depth), _tex(1, _point, normal), _tex(2, _linear, color), _img(3, _voxels[i])], groups)
			# After inject, so radiance the camera saw stays in front of estimated lighting.
			if tris > 0:
				_dispatch("voxel_light", [_img(0, _voxels[i]), _img(1, _geometry[i]), _img(2, _geometry_normal[i])], Vector3i(vg, vg, vg))
		# Restore the fine cascade parameters before trace; trace also reads the coarse metadata below.
		f[voxel_param_base] = sizes[0]
		f[voxel_param_base + 4] = vmin.x
		f[voxel_param_base + 5] = vmin.y
		f[voxel_param_base + 6] = vmin.z
		f[voxel_param_base + 8] = origins[0].x
		f[voxel_param_base + 9] = origins[0].y
		f[voxel_param_base + 10] = origins[0].z
		f[voxel_param_base + 11] = 1.0 if resets[0] else 0.0
		f[voxel_param_base + 12] = prev_origins[0].x
		f[voxel_param_base + 13] = prev_origins[0].y
		f[voxel_param_base + 14] = prev_origins[0].z
		_rd.buffer_update(_ubo, 0, UBO_SIZE, f.to_byte_array())
	_dispatch("trace", [_tex(0, _point, depth), _tex(1, _point, normal), _tex(2, _linear, color),
			_tex(3, _linear_repeat, _voxels[0]), _img(4, trace), _tex(5, _linear_repeat, _voxels[1])], groups)
	_dispatch("temporal", [_tex(0, _point, trace), _tex(1, _linear, hist_read), _tex(2, _point, velocity), _img(3, hist_write)], groups)
	_dispatch("denoise", [_tex(0, _point, depth), _tex(1, _point, normal), _tex(2, _point, hist_write), _img(3, denoised)], groups)
	_dispatch("composite", [_img(0, color), _tex(1, _linear, denoised)], Vector3i((size.x + 7) / 8, (size.y + 7) / 8, 1))


func _texture(buffers: RenderSceneBuffersRD, name: StringName, size: Vector2i) -> RID:
	if not buffers.has_texture(CTX, name):
		var usage := RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		buffers.create_texture(CTX, name, RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT, usage,
				RenderingDevice.TEXTURE_SAMPLES_1, size, 1, 1, true)
	return buffers.get_texture(CTX, name)


func _dispatch(kernel: String, uniforms: Array, groups: Vector3i) -> void:
	var shader: RID = _shaders[kernel]
	var list := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, _pipelines[kernel])
	_rd.compute_list_bind_uniform_set(list, UniformSetCacheRD.get_cache(shader, 0, [_ubo_uniform]), 0)
	_rd.compute_list_bind_uniform_set(list, UniformSetCacheRD.get_cache(shader, 1, uniforms), 1)
	_rd.compute_list_dispatch(list, groups.x, groups.y, groups.z)
	_rd.compute_list_end()


func _sampler(rd: RenderingDevice, filter: RenderingDevice.SamplerFilter, repeat: RenderingDevice.SamplerRepeatMode) -> RID:
	var s := RDSamplerState.new()
	s.min_filter = filter
	s.mag_filter = filter
	s.repeat_u = repeat
	s.repeat_v = repeat
	s.repeat_w = repeat
	return rd.sampler_create(s)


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
