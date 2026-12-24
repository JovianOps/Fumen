@tool
class_name FumenGeometry
extends Node
## Feeds meshes, lights and the sky to FumenEffect's surface cache, so geometry and lights the camera never
## saw still contribute. A CompositorEffect cannot reach the scene, so this node watches it on the main
## thread and uploads changes for the render thread. Add one per scene.
## Mesh data uploads once per mesh. Adding, removing or moving an object only touches that object.

const FLOATS := 20 # per instance: world rows 0-2; albedo, (1 + roughness) * winding sign; emission, metallic (+2 = two-sided)
const CHUNK_TRIANGLES := 64 # one voxelize workgroup
const MAX_INSTANCES := 32766 # FUMEN_MAX_INSTANCES
const MAX_LIGHTS := 32

## Only MeshInstance3D nodes on these render layers are voxelized.
@export_flags_3d_render var layers := 0xFFFFF
@export_range(1000, 4000000) var max_triangles := 2000000
## How far, in meters, a simplified mesh may stray from the original. Voxels are too coarse for fine detail, so
## Fumen reads the LODs Godot generates on import. 0 always uses full detail.
@export_range(0.0, 0.5) var lod_error := 0.05
## Objects checked for changes per frame. Objects that are already moving are checked every frame.
@export_range(16, 4096) var checks_per_frame := 256

# Render-thread state read by FumenEffect. Written only on the render thread.
static var vertices := RID()
static var indices := RID()
static var chunks := RID()
static var instances := RID()
static var lights := RID()
static var chunk_count := 0
static var albedo_texture: RID # viewport texture of the color pass; invalid when off
static var albedo_view := Transform3D() # camera it was drawn with
static var light_count := 0
static var version := 0 ## Bumped whenever voxels are out of date.
static var sun_dir := Vector4(0, 1, 0, 0)
static var sun_color := Vector4.ZERO
static var ambient := Vector4.ZERO
static var sky: Array[Vector4] = [Vector4.ZERO, Vector4.ZERO, Vector4.ZERO, Vector4.ZERO, Vector4.ZERO, Vector4.ZERO]


## Draws the scene's base colors once more without lighting, so textures stay sharp under bounce light.
## Off, bounce light uses one average color per object, which is cheaper but flattens textures in shadow.
@export var albedo_pass := true
## Resolution of that pass relative to the view. Costs about four times as much at 1.0 as at 0.5.
@export_range(0.25, 1.0) var albedo_scale := 0.5

var _albedo_viewport: SubViewport
var _albedo_camera: Camera3D


class Entry:
	var node: MeshInstance3D
	var mesh: Mesh
	var xform: Transform3D
	var slots := PackedInt32Array() # one instance per surface
	var surfaces := PackedInt32Array()


var _entries: Array[Entry] = []
var _by_node := {} # MeshInstance3D -> Entry
var _moving := {} # Entry -> frames left to watch closely
var _meshes := {} # Mesh -> Array of Vector3i(first index, triangles, first vertex) per surface; triangles 0 = skipped
var _idle_triangles := 0 # triangles in free slots
var _free := {} # [Mesh, surface] -> slots whose chunks can be reused
var _verts := PackedVector3Array()
var _idx := PackedInt32Array()
var _chunk_data := PackedInt32Array()
var _data := PackedFloat32Array()
var _triangles := 0
var _cursor := 0
var _suns: Array[DirectionalLight3D] = []
var _locals: Array[Light3D] = []
var _texture_colors := {} # Texture2D -> average Color
var _texture_queue: Array[Texture2D] = []
var _dirty_from := 0 # instance floats to upload
var _dirty_to := 0
var _structure_changed := false
var _voxels_changed := false
var _warned := false
var _sky_key := []
var _sky_seen := []
var _sky_retries := 0 # frames left to wait for Godot to draw a new sky
var _uploaded_verts := 0
var _uploaded_idx := 0


static func is_ready() -> bool:
	return chunk_count > 0 and vertices.is_valid() and instances.is_valid() and lights.is_valid()


func _enter_tree() -> void:
	get_tree().node_added.connect(_on_node_added)
	get_tree().node_removed.connect(_on_node_removed)
	_gather()
	RenderingServer.frame_pre_draw.connect(_update_albedo_pass)


func _exit_tree() -> void:
	RenderingServer.frame_pre_draw.disconnect(_update_albedo_pass)
	_free_albedo_pass()
	get_tree().node_added.disconnect(_on_node_added)
	get_tree().node_removed.disconnect(_on_node_removed)
	_clear()
	RenderingServer.call_on_render_thread(_free_buffers)


## Rereads the whole scene. Only needed after editing a mesh or a texture in place.
func refresh() -> void:
	_clear()
	_texture_colors.clear()
	_rebuild()


func _rebuild() -> void:
	_clear()
	_gather()
	for e: Entry in _moving.keys():
		_check(e) # now, so that no frame goes without geometry


func _clear() -> void:
	for mesh: Mesh in _meshes:
		if mesh.changed.is_connected(_on_mesh_changed):
			mesh.changed.disconnect(_on_mesh_changed)
	_entries.clear()
	_by_node.clear()
	_moving.clear()
	_meshes.clear()
	_free.clear()
	_idle_triangles = 0
	_suns.clear()
	_locals.clear()
	_verts.clear()
	_idx.clear()
	_chunk_data.clear()
	_data.clear()
	_triangles = 0
	_uploaded_verts = 0
	_uploaded_idx = 0
	_sky_key = []
	_structure_changed = true


func _gather() -> void:
	for type: String in ["MeshInstance3D", "Light3D"]:
		for node in get_tree().root.find_children("*", type, true, false):
			_on_node_added(node)


func _on_node_added(node: Node) -> void:
	if node is MeshInstance3D and not _by_node.has(node):
		var e := Entry.new()
		e.node = node
		_entries.append(e)
		_by_node[node] = e
		_moving[e] = 2 # picks up its mesh on the next frame, after the spawning code has set it
	elif node is DirectionalLight3D and not _suns.has(node):
		_suns.append(node)
	elif (node is OmniLight3D or node is SpotLight3D) and not _locals.has(node):
		_locals.append(node)


func _on_node_removed(node: Node) -> void:
	if node is MeshInstance3D and _by_node.has(node):
		var e: Entry = _by_node[node]
		_release(e)
		_by_node.erase(node)
		_moving.erase(e)
		e.node = null # dropped from _entries by the scan
	elif node is DirectionalLight3D:
		_suns.erase(node)
	elif node is Light3D:
		_locals.erase(node)


func _on_mesh_changed() -> void:
	refresh.call_deferred()


func _process(_delta: float) -> void:
	_average_next_texture()
	for e: Entry in _moving.keys():
		if _check(e):
			_moving[e] = 30
		else:
			_moving[e] -= 1
			if _moving[e] <= 0:
				_moving.erase(e)
	for i in mini(checks_per_frame, _entries.size()):
		_cursor = (_cursor + 1) % _entries.size()
		var e := _entries[_cursor]
		if e.node == null:
			_entries[_cursor] = _entries[-1]
			_entries.pop_back()
			if _entries.is_empty():
				break
		elif not _moving.has(e) and _check(e):
			_moving[e] = 30

	# Removed objects keep their slots for reuse. Start over once they outweigh what is left.
	if _idle_triangles > 20000 and _idle_triangles * 2 > _triangles:
		_rebuild()
	_upload_changes()
	_upload_lighting()


# Brings one object's instance data up to date. Returns true if it moved.
func _check(e: Entry) -> bool:
	var node := e.node
	var shown := node.mesh if node.is_visible_in_tree() and (node.layers & layers) != 0 else null
	if shown != e.mesh:
		_release(e)
		if shown:
			_register(e, shown)
	if e.mesh == null:
		return false
	var t := node.global_transform
	var moved := t != e.xform
	if moved:
		e.xform = t
		_voxels_changed = true
	for i in e.slots.size():
		_write(e, i, t)
	return moved


func _write(e: Entry, i: int, t: Transform3D) -> void:
	var o := e.slots[i] * FLOATS
	var b := t.basis
	var values := PackedFloat32Array([b.x.x, b.y.x, b.z.x, t.origin.x, b.x.y, b.y.y, b.z.y, t.origin.y, b.x.z, b.y.z, b.z.z, t.origin.z])
	values.append_array(_material(e.node.get_active_material(e.surfaces[i]), b.determinant() < 0.0))
	if _data.slice(o, o + FLOATS) == values:
		return
	var was_lit := _data[o + 16] + _data[o + 17] + _data[o + 18] > 0.0
	if (_data[o + 19] >= 2.0) != (values[19] >= 2.0) or was_lit != (values[16] + values[17] + values[18] > 0.0):
		_voxels_changed = true
	for k in FLOATS:
		_data[o + k] = values[k]
	_dirty_from = mini(_dirty_from, o)
	_dirty_to = maxi(_dirty_to, o + FLOATS)


func _material(material: Material, mirrored: bool) -> PackedFloat32Array:
	var albedo := Color(0.5, 0.5, 0.5)
	var emission := Color.BLACK
	var extra := 0.0
	var side := 1.8 # 1 + roughness
	var m := material as BaseMaterial3D
	if m:
		albedo = m.albedo_color.srgb_to_linear()
		if m.albedo_texture:
			albedo *= _texture_color(m.albedo_texture)
		if m.emission_enabled:
			emission = m.emission.srgb_to_linear()
			if m.emission_texture:
				var c := _texture_color(m.emission_texture)
				emission = emission + c if m.emission_operator == BaseMaterial3D.EMISSION_OP_ADD else emission * c
			emission *= m.emission_energy_multiplier
		side = 1.0 + m.roughness
		extra = m.metallic + (2.0 if m.cull_mode == BaseMaterial3D.CULL_DISABLED else 0.0)
	# Godot front faces wind clockwise, so the voxelizer swaps two corners unless the transform mirrors them.
	return PackedFloat32Array([albedo.r, albedo.g, albedo.b, side if mirrored else -side, emission.r, emission.g, emission.b, extra])


# Average color, linear. White until its turn comes: reading a texture back is slow, so one is done per frame.
func _texture_color(texture: Texture2D) -> Color:
	if not _texture_colors.has(texture):
		_texture_colors[texture] = Color.WHITE
		_texture_queue.append(texture)
	return _texture_colors[texture]


func _average_next_texture() -> void:
	if _texture_queue.is_empty():
		return
	var texture: Texture2D = _texture_queue.pop_back()
	var image := texture.get_image()
	if image == null or image.is_empty():
		return
	if image.is_compressed() and image.decompress() != OK:
		return
	image.convert(Image.FORMAT_RGBA8)
	if not image.has_mipmaps():
		image.generate_mipmaps()
	var o := image.get_mipmap_offset(image.get_mipmap_count())
	var d := image.get_data()
	_texture_colors[texture] = Color8(d[o], d[o + 1], d[o + 2]).srgb_to_linear()


func _register(e: Entry, mesh: Mesh) -> void:
	e.mesh = mesh
	e.xform = Transform3D(Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO), Vector3.ZERO) # counts as moved
	if not _meshes.has(mesh):
		# Every object using this mesh shares one LOD, chosen by the first one's size.
		_load_mesh(mesh, e.node.global_transform.basis.get_scale().abs())
	var ranges: Array = _meshes[mesh]
	for s in ranges.size():
		var r: Vector3i = ranges[s]
		if r.y == 0:
			continue
		var slot := -1
		var pool: Array = _free.get([mesh, s], [])
		if not pool.is_empty():
			slot = pool.pop_back() # same mesh and surface, so its chunks are already in place
			_idle_triangles -= r.y
		else:
			if _triangles + r.y > max_triangles or _data.size() / FLOATS >= MAX_INSTANCES:
				if not _warned:
					push_warning("Fumen: scene exceeds max_triangles (%d) or %d surfaces; the rest is skipped." % [max_triangles, MAX_INSTANCES])
				_warned = true
				continue
			slot = _data.size() / FLOATS
			_data.resize(_data.size() + FLOATS)
			_triangles += r.y
			for first in range(0, r.y, CHUNK_TRIANGLES):
				_chunk_data.append_array(PackedInt32Array([r.x + first * 3, mini(CHUNK_TRIANGLES, r.y - first), r.z, slot]))
			_structure_changed = true
		e.slots.append(slot)
		e.surfaces.append(s)


func _release(e: Entry) -> void:
	for i in e.slots.size():
		var o := e.slots[i] * FLOATS
		for k in FLOATS:
			_data[o + k] = 0.0 # a zero transform collapses the triangles, which the voxelizer skips
		_dirty_from = mini(_dirty_from, o)
		_dirty_to = maxi(_dirty_to, o + FLOATS)
		var key := [e.mesh, e.surfaces[i]]
		if not _free.has(key):
			_free[key] = []
		_free[key].append(e.slots[i])
		_idle_triangles += (_meshes[e.mesh][e.surfaces[i]] as Vector3i).y
		_voxels_changed = true
	e.slots.clear()
	e.surfaces.clear()
	e.mesh = null


func _load_mesh(mesh: Mesh, scale: Vector3) -> void:
	var ranges := []
	for s in mesh.get_surface_count():
		if mesh is ArrayMesh and (mesh as ArrayMesh).surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
			ranges.append(Vector3i.ZERO)
			continue
		var arrays := mesh.surface_get_arrays(s)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var idx := PackedInt32Array(range(verts.size())) if arrays[Mesh.ARRAY_INDEX] == null else arrays[Mesh.ARRAY_INDEX] as PackedInt32Array
		if lod_error > 0.0:
			idx = _coarsest_lod(mesh, s, idx, verts.size(), lod_error / maxf(scale[scale.max_axis_index()], 0.0001))
		ranges.append(Vector3i(_idx.size(), idx.size() / 3, _verts.size()))
		_verts.append_array(verts)
		_idx.append_array(idx)
	_meshes[mesh] = ranges
	mesh.changed.connect(_on_mesh_changed)
	_structure_changed = true


func _coarsest_lod(mesh: Mesh, surface: int, full: PackedInt32Array, vertex_count: int, max_error: float) -> PackedInt32Array:
	var best := full
	for lod: Dictionary in RenderingServer.mesh_get_surface(mesh.get_rid(), surface).get("lods", []):
		if lod["edge_length"] > max_error:
			continue
		var bytes: PackedByteArray = lod["index_data"]
		var wide := vertex_count > 65536 # Godot stores 16-bit indices up to here
		var count := bytes.size() / (4 if wide else 2)
		if count == 0 or count >= best.size():
			continue
		if wide:
			best = bytes.to_int32_array()
		else:
			best = PackedInt32Array()
			best.resize(count)
			for i in count:
				best[i] = bytes.decode_u16(i * 2)
	return best


func _upload_changes() -> void:
	if _structure_changed:
		_structure_changed = false
		_voxels_changed = false
		RenderingServer.call_on_render_thread(_upload_structure.bind(
				_verts.slice(_uploaded_verts), _uploaded_verts, _verts.size(),
				_idx.slice(_uploaded_idx), _uploaded_idx, _idx.size(), _chunk_data.duplicate(), _data.duplicate()))
		_uploaded_verts = _verts.size()
		_uploaded_idx = _idx.size()
	elif _dirty_to > _dirty_from:
		RenderingServer.call_on_render_thread(_upload_instances.bind(_data.slice(_dirty_from, _dirty_to), _dirty_from, _voxels_changed))
		_voxels_changed = false
	_dirty_from = _data.size()
	_dirty_to = 0


func _update_albedo_pass() -> void:
	var camera := get_viewport().get_camera_3d()
	if not albedo_pass or camera == null or Engine.is_editor_hint():
		_free_albedo_pass()
		return
	if _albedo_viewport == null:
		_albedo_viewport = SubViewport.new()
		_albedo_viewport.debug_draw = Viewport.DEBUG_DRAW_UNSHADED
		_albedo_viewport.positional_shadow_atlas_size = 0
		_albedo_viewport.mesh_lod_threshold = 4.0 # only colors are read, so coarse meshes will do
		_albedo_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		_albedo_camera = Camera3D.new()
		_albedo_camera.environment = Environment.new() # black background, no tonemapping
		_albedo_camera.environment.background_mode = Environment.BG_COLOR
		_albedo_camera.environment.background_color = Color.BLACK
		_albedo_camera.compositor = Compositor.new() # keeps Fumen itself out of this view
		_albedo_viewport.add_child(_albedo_camera)
		add_child(_albedo_viewport, false, Node.INTERNAL_MODE_BACK)
		_albedo_camera.make_current()
	var size: Vector2i = get_viewport().size
	_albedo_viewport.size = (Vector2i(size * albedo_scale)).max(Vector2i(2, 2))
	for property: StringName in [&"projection", &"fov", &"size", &"near", &"far", &"keep_aspect", &"h_offset", &"v_offset", &"frustum_offset", &"cull_mask", &"global_transform"]:
		_albedo_camera.set(property, camera.get(property))
	# The node would only pass its new transform on during the next frame, one frame behind the main camera.
	RenderingServer.camera_set_transform(_albedo_camera.get_camera_rid(), camera.get_camera_transform())
	RenderingServer.call_on_render_thread(_set_albedo.bind(_albedo_viewport.get_texture().get_rid(), camera.get_camera_transform()))


func _free_albedo_pass() -> void:
	if _albedo_viewport:
		_albedo_viewport.free()
		_albedo_viewport = null
		RenderingServer.call_on_render_thread(_set_albedo.bind(RID(), Transform3D()))


func _upload_lighting() -> void:
	var dir := Vector4(0, 1, 0, 0)
	var col := Vector4.ZERO
	for sun in _suns:
		if sun.is_visible_in_tree():
			var z := sun.global_transform.basis.z.normalized() # a light shines along -Z
			dir = Vector4(z.x, z.y, z.z, tan(deg_to_rad(sun.light_angular_distance * 0.5)))
			# Godot scales light energy by PI and its Lambert divides by PI, so radiance = albedo * color * energy * N.L.
			col = _light_color(sun, 0.0)
			break

	var camera := get_viewport().get_camera_3d() if get_viewport() else null
	var eye := camera.global_position if camera else Vector3.ZERO
	var near := []
	for light in _locals:
		# Bake mode Disabled means "no GI" in Godot. Use it for flashes too short to bounce.
		if light.is_visible_in_tree() and light.light_energy > 0.0 and light.light_bake_mode != Light3D.BAKE_DISABLED:
			near.append([light.global_position.distance_squared_to(eye), light])
	if near.size() > MAX_LIGHTS:
		near.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
		near.resize(MAX_LIGHTS)
	var data := PackedFloat32Array()
	for item: Array in near:
		var light: Light3D = item[1]
		var p := light.global_position
		var z := -light.global_transform.basis.z.normalized()
		var spot := light is SpotLight3D
		var reach := light.get_param(Light3D.PARAM_RANGE)
		var c := _light_color(light, light.get_param(Light3D.PARAM_ATTENUATION))
		var cone := cos(deg_to_rad(light.get_param(Light3D.PARAM_SPOT_ANGLE))) if spot else -2.0
		var soft := 1.0 / maxf(light.get_param(Light3D.PARAM_SPOT_ATTENUATION), 0.0001) if spot else 1.0
		data.append_array(PackedFloat32Array([p.x, p.y, p.z, reach, c.x, c.y, c.z, c.w, z.x, z.y, z.z, cone, soft, light.light_size, 0, 0]))

	var world := get_viewport().world_3d if get_viewport() else null
	var environment := world.environment if world else null
	if environment:
		_update_sky(environment)
	RenderingServer.call_on_render_thread(_upload_frame.bind(dir, col, data, near.size()))


func _light_color(light: Light3D, w: float) -> Vector4:
	var c := light.light_color.srgb_to_linear() * light.light_energy * light.light_indirect_energy
	if light.light_negative:
		c = Color.BLACK
	return Vector4(c.r, c.g, c.b, w)


# Six-direction sky radiance. Fumen's sky is occluded by the scene, Godot's ambient light is not. Using both
# would count the sky twice, so Fumen lights with the sky only while the environment's ambient light is off.
func _update_sky(env: Environment) -> void:
	var key := [env.background_mode, env.background_color, env.background_energy_multiplier, env.sky,
			env.sky.sky_material if env.sky else null, env.ambient_light_source, env.ambient_light_color,
			env.ambient_light_energy, env.ambient_light_sky_contribution]
	if key == _sky_key:
		return
	if key != _sky_seen:
		_sky_seen = key
		_sky_retries = 60
	_sky_key = key
	var faces: Array[Vector4] = []
	faces.resize(6)
	faces.fill(Vector4.ZERO)
	if env.background_mode == Environment.BG_COLOR:
		var c := env.background_color.srgb_to_linear() * env.background_energy_multiplier
		faces.fill(Vector4(c.r, c.g, c.b, 0))
	elif env.background_mode == Environment.BG_SKY and env.sky:
		var image := RenderingServer.environment_bake_panorama(env.get_rid(), false, Vector2i(32, 16))
		if image and not image.is_empty():
			faces = _project_sky(image)
		# The bake is black until Godot has drawn the sky, a few frames after it was set.
		if _sky_retries > 0 and faces.all(func(f: Vector4) -> bool: return f.x + f.y + f.z <= 0.0):
			_sky_retries -= 1
			_sky_key = []

	var amb := Vector4.ZERO
	if env.ambient_light_source != Environment.AMBIENT_SOURCE_DISABLED and env.ambient_light_energy > 0.0:
		var c := env.ambient_light_color.srgb_to_linear() * env.ambient_light_energy
		amb = Vector4(c.r, c.g, c.b, 0)
		if env.ambient_light_source != Environment.AMBIENT_SOURCE_COLOR:
			var average := Vector4.ZERO
			for f in faces:
				average += f / 6.0
			amb = amb.lerp(average * env.ambient_light_energy, env.ambient_light_sky_contribution)
		faces.fill(Vector4.ZERO)
	RenderingServer.call_on_render_thread(_upload_sky.bind(faces, amb))


## Rebakes the sky. Call after changing a sky material's own properties at runtime.
func refresh_sky() -> void:
	_sky_key = []


static func _project_sky(image: Image) -> Array[Vector4]:
	var sums: Array[Vector4] = []
	sums.resize(6)
	sums.fill(Vector4.ZERO)
	for y in image.get_height():
		var theta := (y + 0.5) / image.get_height() * PI
		for x in image.get_width():
			var phi := (x + 0.5) / image.get_width() * TAU
			var d := Vector3(sin(phi) * sin(theta), cos(theta), -cos(phi) * sin(theta))
			var c := image.get_pixel(x, y)
			for axis in 3:
				var w := d[axis] * d[axis] * sin(theta)
				sums[axis * 2 + (0 if d[axis] > 0.0 else 1)] += Vector4(c.r, c.g, c.b, 1.0) * w
	for i in 6:
		sums[i] /= maxf(sums[i].w, 0.0001)
	return sums


# ---- Render thread ----

static func _set_albedo(texture: RID, view: Transform3D) -> void:
	albedo_texture = texture
	albedo_view = view


static func _upload_structure(new_verts: PackedVector3Array, vert_from: int, vert_total: int, new_idx: PackedInt32Array,
		idx_from: int, idx_total: int, chunk_data: PackedInt32Array, data: PackedFloat32Array) -> void:
	version += 1
	chunk_count = chunk_data.size() / 4
	vertices = _append(vertices, new_verts.to_byte_array(), vert_from * 12, vert_total * 12)
	indices = _append(indices, new_idx.to_byte_array(), idx_from * 4, idx_total * 4)
	chunks = _append(chunks, chunk_data.to_byte_array(), 0, chunk_data.size() * 4)
	instances = _append(instances, data.to_byte_array(), 0, data.size() * 4)


static var _capacity := {} # buffer RID -> bytes


# Writes bytes at an offset, growing the buffer with room to spare. Growing copies the old content on the GPU.
static func _append(buffer: RID, bytes: PackedByteArray, offset: int, total: int) -> RID:
	var rd := RenderingServer.get_rendering_device()
	if rd == null or total == 0:
		return buffer
	if not buffer.is_valid() or _capacity[buffer] < total:
		var capacity := maxi(total * 3 / 2, 4096) / 16 * 16 + 16
		var grown := rd.storage_buffer_create(capacity)
		_capacity[grown] = capacity
		if buffer.is_valid():
			if offset > 0:
				rd.buffer_copy(buffer, grown, 0, 0, offset)
			_capacity.erase(buffer)
			rd.free_rid(buffer)
		buffer = grown
	if not bytes.is_empty():
		rd.buffer_update(buffer, offset, bytes.size(), bytes)
	return buffer


static func _upload_instances(data: PackedFloat32Array, from: int, voxels_changed: bool) -> void:
	var rd := RenderingServer.get_rendering_device()
	if rd == null or not instances.is_valid():
		return
	var bytes := data.to_byte_array()
	rd.buffer_update(instances, from * 4, bytes.size(), bytes)
	if voxels_changed:
		version += 1


static var light_version := 0 # changes with any light or the sky
static var _light_data := PackedFloat32Array()


static func _upload_frame(dir: Vector4, col: Vector4, light_data: PackedFloat32Array, count: int) -> void:
	if dir != sun_dir or col != sun_color or count != light_count or light_data != _light_data:
		light_version += 1
		_light_data = light_data
	sun_dir = dir
	sun_color = col
	light_count = count
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		return
	if not lights.is_valid():
		lights = rd.storage_buffer_create(MAX_LIGHTS * 64)
	if count > 0:
		rd.buffer_update(lights, 0, light_data.size() * 4, light_data.to_byte_array())


static func _upload_sky(faces: Array[Vector4], amb: Vector4) -> void:
	if faces != sky or amb != ambient:
		light_version += 1
	sky = faces
	ambient = amb


static func _free_buffers() -> void:
	var rd := RenderingServer.get_rendering_device()
	if rd:
		for rid in [vertices, indices, chunks, instances, lights]:
			if rid.is_valid():
				rd.free_rid(rid)
	vertices = RID()
	indices = RID()
	chunks = RID()
	instances = RID()
	lights = RID()
	_capacity.clear()
	chunk_count = 0
	light_count = 0
