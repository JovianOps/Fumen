extends Node3D
## The palace, its light and the lighting modes, shared by the benchmark and the game.

const MODES := ["No GI (flat ambient)", "Fumen", "Fumen, no reflections", "Godot SDFGI"]

var env := Environment.new()
var sun := DirectionalLight3D.new()
var cam := Camera3D.new()
var fumen := FumenEffect.new()
var geometry := FumenGeometry.new()
var mover: Node3D
var materials := {}
var mode := 0
var triangles := 0
var objects := 0


func _setup() -> void:
	_build()
	env.background_mode = Environment.BG_SKY
	env.sky = Sky.new()
	env.sky.sky_material = ProceduralSkyMaterial.new()
	env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_exposure = 1.3
	env.sdfgi_use_occlusion = true
	var world := WorldEnvironment.new()
	world.environment = env
	world.compositor = Compositor.new()
	world.compositor.compositor_effects = [fumen]
	add_child(world)
	sun.rotation_degrees = Vector3(-52, 28, 0)
	sun.light_energy = 4.0
	sun.light_angular_distance = 0.53
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 60
	sun.shadow_bias = 0.03 # the defaults leave stripes and a gap where walls meet the floor
	sun.shadow_normal_bias = 1.0
	sun.shadow_blur = 0.3 # more leaves a dotted pattern where the sun only grazes a surface
	add_child(sun)
	cam.fov = 75
	add_child(cam)
	add_child(geometry)
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)


func _build() -> void:
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://palace/layout.json"))
	for key: String in data.materials:
		var v: Array = data.materials[key]
		var m := StandardMaterial3D.new()
		m.albedo_color = Color(v[0], v[1], v[2]).linear_to_srgb()
		m.metallic = v[3]
		m.roughness = v[4]
		materials[key] = m
	for item: Array in data.items:
		var node := MeshInstance3D.new()
		node.mesh = load("res://palace/%s.obj" % item[0])
		for s in node.mesh.get_surface_count():
			node.set_surface_override_material(s, materials[item[1]])
			triangles += node.mesh.surface_get_array_index_len(s) / 3
		node.position = Vector3(item[2], item[3], item[4])
		node.rotation_degrees.y = item[5]
		node.gi_mode = GeometryInstance3D.GI_MODE_STATIC
		add_child(node)
		objects += 1
		if item[0] == "statue" and mover == null:
			mover = node


func _set_mode(m: int) -> void:
	mode = m
	var on := m == 1 or m == 2
	fumen.enabled = on
	fumen.reflections = m == 1
	geometry.albedo_pass = on
	env.sdfgi_enabled = m == 3
	env.ambient_light_source = Environment.AMBIENT_SOURCE_DISABLED if on else Environment.AMBIENT_SOURCE_BG


func _gpu_ms() -> float:
	var total := RenderingServer.viewport_get_measured_render_time_gpu(get_viewport().get_viewport_rid())
	for view: Node in geometry.get_children(true): # Fumen's color pass is a second small view
		if view is SubViewport:
			RenderingServer.viewport_set_measure_render_time(view.get_viewport_rid(), true)
			total += RenderingServer.viewport_get_measured_render_time_gpu(view.get_viewport_rid())
	return total
