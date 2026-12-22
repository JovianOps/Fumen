extends Node3D
## Palace benchmark. Keys: 1 to 4 lighting, B benchmark, M moving statue, H hide text, Esc quit.
## Hold the right mouse button to look around, WASD/QE to fly, Shift to go faster.

const MODES := ["No GI (flat ambient)", "Fumen", "Fumen, no reflections", "Godot SDFGI"]
const SPOTS := [ # name, position, target
	["Courtyard", Vector3(0, 1.8, 12.5), Vector3(0, 4.0, -4)],
	["Lower gallery", Vector3(-11.6, 1.8, 14.5), Vector3(-11.9, 2.2, -10)],
	["Statues", Vector3(-3.4, 1.7, -6.0), Vector3(-7.5, 2.2, -9.6)],
	["Upper gallery", Vector3(12.0, 8.0, -13.5), Vector3(5.0, 6.5, 6)],
]

var env := Environment.new()
var sun := DirectionalLight3D.new()
var cam := Camera3D.new()
var fumen := FumenEffect.new()
var geometry := FumenGeometry.new()
var text := Label.new()
var mover: Node3D
var moving := false
var mode := 0
var running := false
var triangles := 0
var objects := 0
var report := ""
var smooth := 0.0
var time := 0.0


func _ready() -> void:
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
	add_child(sun)
	cam.fov = 75
	add_child(cam)
	add_child(geometry)
	var layer := CanvasLayer.new()
	add_child(layer)
	text.position = Vector2(16, 12)
	text.add_theme_font_size_override("font_size", 20)
	text.add_theme_constant_override("outline_size", 8)
	text.add_theme_color_override("font_outline_color", Color.BLACK)
	layer.add_child(text)
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	_go(0)
	_set_mode(1)
	if "bench" in OS.get_cmdline_user_args():
		await _benchmark()
		get_tree().quit()


func _build() -> void:
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://palace/layout.json"))
	var materials := {}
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


func _go(i: int) -> void:
	cam.position = SPOTS[i][1]
	cam.look_at(SPOTS[i][2])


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


func _process(delta: float) -> void:
	time += delta
	if moving:
		mover.rotation.y += delta
		mover.position.y = 0.3 + 0.3 * sin(time)
	smooth = lerpf(smooth, _gpu_ms(), 0.05)
	if not running:
		_fly(delta)
		text.text = "%s   GPU %.2f ms   %d fps\n%s   %d x %d\n%d objects, %.1f M triangles\n1-4 lighting   F1-F4 views   B benchmark   M moving statue%s   H hide   Esc quit\n%s" % [
				MODES[mode], smooth, Engine.get_frames_per_second(), RenderingServer.get_video_adapter_name(),
				get_viewport().size.x, get_viewport().size.y, objects, triangles / 1e6, " (on)" if moving else "", report]


func _fly(delta: float) -> void:
	var looking := Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if looking else Input.MOUSE_MODE_VISIBLE
	var d := Vector3(int(Input.is_physical_key_pressed(KEY_D)) - int(Input.is_physical_key_pressed(KEY_A)),
			int(Input.is_physical_key_pressed(KEY_E)) - int(Input.is_physical_key_pressed(KEY_Q)),
			int(Input.is_physical_key_pressed(KEY_S)) - int(Input.is_physical_key_pressed(KEY_W)))
	cam.translate(d * delta * (12.0 if Input.is_physical_key_pressed(KEY_SHIFT) else 4.0))


func _unhandled_input(event: InputEvent) -> void:
	if running:
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		cam.rotation.y -= event.relative.x * 0.003
		cam.rotation.x = clampf(cam.rotation.x - event.relative.y * 0.003, -1.5, 1.5)
	elif event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_1, KEY_2, KEY_3, KEY_4: _set_mode(event.keycode - KEY_1)
			KEY_F1, KEY_F2, KEY_F3, KEY_F4: _go(event.keycode - KEY_F1)
			KEY_M: moving = not moving
			KEY_H: text.visible = not text.visible
			KEY_B: _benchmark()
			KEY_ESCAPE: get_tree().quit()


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


## Median GPU time and slowest frame over 120 frames: still at each view, then flying, then with a moving object.
func _measure() -> Array:
	var gpu := []
	var frame := []
	for i in 120:
		var t := Time.get_ticks_usec()
		await get_tree().process_frame
		frame.append((Time.get_ticks_usec() - t) / 1000.0)
		gpu.append(_gpu_ms())
	gpu.sort()
	frame.sort()
	return [gpu[60], frame[-1]]


func _benchmark() -> void:
	running = true
	var was := mode
	DirAccess.make_dir_absolute("res://results")
	FileAccess.open("res://results/.gdignore", FileAccess.WRITE) # keeps Godot from importing the screenshots
	var file := FileAccess.open("res://results/benchmark.csv", FileAccess.WRITE)
	file.store_line("test,lighting,gpu_ms_median,slowest_frame_ms")
	var lines := []
	for i in SPOTS.size() + 2:
		var label: String = SPOTS[i][0] if i < SPOTS.size() else ["Flying", "Moving statue"][i - SPOTS.size()]
		var row := []
		for m in MODES.size():
			_set_mode(m)
			_go(i if i < SPOTS.size() else 0)
			moving = i == SPOTS.size() + 1
			text.text = "Benchmark: %s, %s" % [label, MODES[m]]
			await _frames(200)
			if i < SPOTS.size():
				get_viewport().get_texture().get_image().save_png("res://results/%s_%d.png" % [label.to_snake_case(), m + 1])
				await _frames(30)
			var tween := create_tween()
			if i == SPOTS.size():
				tween.tween_property(cam, "position", Vector3(0, 6, -12), 6.0)
			else:
				tween.tween_interval(0.01)
			var r := await _measure()
			tween.kill()
			file.store_line("%s,\"%s\",%.2f,%.2f" % [label, MODES[m], r[0], r[1]])
			row.append("%6.2f" % r[0])
		lines.append("%-15s %s" % [label, "   ".join(row)])
		print(lines[-1])
	moving = false
	report = "GPU ms: " + " | ".join(MODES) + "\n" + "\n".join(lines) + "\nSaved to demo/godot/results"
	_set_mode(was)
	_go(0)
	running = false
