@tool
class_name FumenGeometry
extends Node
## Feeds scene meshes and the sun to FumenEffect's mesh voxelization, so geometry the camera never saw
## still bounces light. A CompositorEffect cannot reach the scene, so this node gathers triangles on the
## main thread and uploads them for the render thread. Add one per scene.
## Triangles are gathered in local space once; each frame only transforms upload, so moving meshes work.

## Only MeshInstance3D nodes on these render layers are voxelized.
@export_flags_3d_render var layers := 0xFFFFF
@export_range(1000, 4000000) var max_triangles := 500000
## Sun shadow march steps per voxel, one voxel each. 0 = unshadowed.
@export_range(0, 64) var shadow_steps := 16

# Render-thread state read by FumenEffect. Written only on the render thread.
static var triangles := RID()
static var instances := RID()
static var triangle_count := 0
static var instance_bytes := 0
static var sun_dir := Vector4(0, 1, 0, 0)
static var sun_color := Vector4.ZERO
static var ambient := Vector4.ZERO

var _meshes: Array[MeshInstance3D] = [] # one entry per instance (mesh instance + surface)
var _albedos := PackedColorArray()
var _suns: Array[DirectionalLight3D] = []
var _dirty := true


func _enter_tree() -> void:
	get_tree().node_added.connect(_on_tree_changed)
	get_tree().node_removed.connect(_on_tree_changed)
	_dirty = true


func _exit_tree() -> void:
	get_tree().node_added.disconnect(_on_tree_changed)
	get_tree().node_removed.disconnect(_on_tree_changed)
	_meshes.clear()
	RenderingServer.call_on_render_thread(_upload_triangles.bind(PackedFloat32Array(), 0))


func _on_tree_changed(node: Node) -> void:
	if node is MeshInstance3D or node is DirectionalLight3D:
		_dirty = true


func _process(_delta: float) -> void:
	if _dirty:
		_rebuild()

	var data := PackedFloat32Array()
	data.resize(_meshes.size() * 16)
	for i in _meshes.size():
		var mi := _meshes[i]
		# Freed or hidden: a zero transform collapses its triangles, which the voxelizer skips.
		var t := Transform3D(Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO), Vector3.ZERO)
		if is_instance_valid(mi) and mi.is_visible_in_tree():
			t = mi.global_transform
		for r in 3:
			var o := i * 16 + r * 4
			data[o] = t.basis.x[r]
			data[o + 1] = t.basis.y[r]
			data[o + 2] = t.basis.z[r]
			data[o + 3] = t.origin[r]
		var c := _albedos[i]
		data[i * 16 + 12] = c.r
		data[i * 16 + 13] = c.g
		data[i * 16 + 14] = c.b

	var dir := Vector4(0, 1, 0, shadow_steps)
	var col := Vector4.ZERO
	for sun in _suns:
		if is_instance_valid(sun) and sun.is_visible_in_tree():
			var z := sun.global_transform.basis.z.normalized() # a light shines along -Z
			dir = Vector4(z.x, z.y, z.z, shadow_steps)
			# Godot scales light energy by PI and its Lambert divides by PI, so radiance = albedo * color * energy * N.L.
			var lc := sun.light_color.srgb_to_linear() * sun.light_energy
			col = Vector4(lc.r, lc.g, lc.b, 0)
			break
	# shortcut: flat ambient color only, sky ambient ignored; upgrade by sampling the sky's radiance.
	var amb := Vector4.ZERO
	var world := get_viewport().world_3d if get_viewport() else null
	if world and world.environment:
		var ac := world.environment.ambient_light_color.srgb_to_linear() * world.environment.ambient_light_energy
		amb = Vector4(ac.r, ac.g, ac.b, 0)
	RenderingServer.call_on_render_thread(_upload_frame.bind(data, dir, col, amb))


func _rebuild() -> void:
	_dirty = false
	_meshes.clear()
	_albedos.clear()
	_suns.clear()
	var tris := PackedFloat32Array()
	var count := 0
	var truncated := false
	for node in get_tree().root.find_children("*", "DirectionalLight3D", true, false):
		_suns.append(node)
	for node in get_tree().root.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if mi.mesh == null or (mi.layers & layers) == 0:
			continue
		for s in mi.mesh.get_surface_count():
			if mi.mesh is ArrayMesh and (mi.mesh as ArrayMesh).surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
				continue
			var arrays := mi.mesh.surface_get_arrays(s)
			var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var idx := PackedInt32Array(range(verts.size()))
			if arrays[Mesh.ARRAY_INDEX] != null:
				idx = arrays[Mesh.ARRAY_INDEX]
			if count + idx.size() / 3 > max_triangles:
				truncated = true
				break
			var instance := float(_meshes.size())
			_meshes.append(mi)
			var mat := mi.get_active_material(s)
			var c: Color = (mat as BaseMaterial3D).albedo_color if mat is BaseMaterial3D else Color(0.5, 0.5, 0.5)
			_albedos.append(c.srgb_to_linear())
			for t in range(0, idx.size() - 2, 3):
				# Godot front faces wind clockwise; store a, c, b so cross(b - a, c - a) points outward.
				var a := verts[idx[t]]
				var b := verts[idx[t + 2]]
				var cc := verts[idx[t + 1]]
				tris.append_array(PackedFloat32Array([a.x, a.y, a.z, instance, b.x, b.y, b.z, 0, cc.x, cc.y, cc.z, 0]))
			count += idx.size() / 3
		if truncated:
			push_warning("Fumen: voxelization stopped at max_triangles (%d)." % max_triangles)
			break
	RenderingServer.call_on_render_thread(_upload_triangles.bind(tris, count))


func _upload_triangles(tris: PackedFloat32Array, count: int) -> void:
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		return
	for rid in [triangles, instances]:
		if rid.is_valid():
			rd.free_rid(rid)
	triangles = RID()
	instances = RID()
	triangle_count = 0
	instance_bytes = 0
	if count == 0:
		return
	var bytes := tris.to_byte_array()
	triangles = rd.storage_buffer_create(bytes.size(), bytes)
	triangle_count = count


func _upload_frame(data: PackedFloat32Array, dir: Vector4, col: Vector4, amb: Vector4) -> void:
	sun_dir = dir
	sun_color = col
	ambient = amb
	var rd := RenderingServer.get_rendering_device()
	if rd == null or triangle_count == 0 or data.is_empty():
		return
	var bytes := data.to_byte_array()
	if instances.is_valid() and instance_bytes != bytes.size():
		rd.free_rid(instances)
		instances = RID()
	if instances.is_valid():
		rd.buffer_update(instances, 0, bytes.size(), bytes)
	else:
		instances = rd.storage_buffer_create(bytes.size(), bytes)
		instance_bytes = bytes.size()
