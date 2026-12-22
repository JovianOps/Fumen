extends "res://stage.gd"
## Palace shooter: the statues are alive. Break all eight before they get you three times. Lamps, vases and debris
## can be shot too. Gun, bullets, casings and debris are real objects with shadows. The lamps have no light source
## inside, so everything they light up is Fumen's work, and it goes dark when you shoot them.
## WASD walk, Shift run, Space jump, left mouse fire, R reload, 1 to 4 lighting, Enter start, Esc back.

const LAMPS := 10
const MAGAZINE := 12
const HEARTS := 3
const STATUE_HITS := 5
const BULLET_SPEED := 45.0
const GRAVITY := 18.0
const EYE := 1.6
const START := Vector3(0, 0.1, 12)
const PLACES := [ # ten lamps each round
	Vector3(-12, 1, -16), Vector3(12, 1, -16), Vector3(-12, 1, 0), Vector3(12, 1, 4), Vector3(-12, 1, 12), Vector3(12, 1, 16),
	Vector3(0, 1, -16), Vector3(0, 2.9, 17.2), Vector3(0, 1, -5), Vector3(-8, 1, 6), Vector3(8, 1, -6),
	Vector3(-12, 7.2, -14), Vector3(12, 7.2, -10), Vector3(-12, 7.2, 10), Vector3(12, 7.2, 14), Vector3(0, 7.2, -16), Vector3(0, 7.2, 16),
]
const PADS := { Vector3(-6, 0, 0): Vector3(-12, 6.2, 0), Vector3(6, 0, 0): Vector3(12, 6.2, 0) } # pad -> landing spot

# Physics layers.
const PALACE := 1
const STATUES := 2
const DEBRIS := 4
const PROPS := 8
# Render layer for things too small for the voxels. They still cast shadows and receive bounce light, but do not
# make Fumen rebuild its stored light every time the camera or a bullet moves.
const SMALL := 2

enum { TITLE, PLAY, OVER }


class Statue:
	var body: CharacterBody3D
	var mesh: MeshInstance3D
	var home: Vector3
	var hits := 0
	var awake := false
	var rest := 0.0 # seconds it still waits


class Bullet:
	var node: MeshInstance3D
	var velocity: Vector3
	var life := 3.0


var player := CharacterBody3D.new()
var gun := Node3D.new()
var slide := Node3D.new()
var shadow: MeshInstance3D # the player, visible only as a shadow
var flash := OmniLight3D.new()
var spark: MeshInstance3D
var statues: Array[Statue] = []
var props: Array[Node3D] = []
var bullets: Array[Bullet] = []
var debris: Array[Node3D] = []
var small_bits: Array[Node3D] = []
var meshes := {}
var sounds := {}
var speaker := AudioStreamPlayer.new()
var state := TITLE
var hearts := HEARTS
var ammo := MAGAZINE
var reload := 0.0
var cooldown := 0.0
var kick := 0.0
var hurt := 0.0
var shots := 0
var struck := 0
var broken := 0
var flying := false
var big := Label.new()
var hud := Label.new()
var cross := ColorRect.new()
var red := ColorRect.new()


func _ready() -> void:
	_setup()
	sun.rotation_degrees = Vector3(-38, 28, 0)
	sun.light_color = Color(1.0, 0.86, 0.68)
	sun.light_energy = 3.0
	cam.near = 0.03
	geometry.layers = 1
	geometry.albedo_scale = 1.0 # sharper tile edges for about 1.3 ms
	_set_mode(1)
	_solids()
	_make_parts()
	for at: Vector3 in PADS:
		_mesh(self, meshes.pad, _glow(Color(0.2, 0.9, 1.0), 3.0), at + Vector3(0, 0.08, 0))
	_capsule(player, 0.35, 1.7)
	player.collision_layer = 0
	player.collision_mask = PALACE | STATUES | PROPS
	player.floor_snap_length = 0.3
	add_child(player)
	shadow = _mesh(player, meshes.person, _matte(Color.BLACK), Vector3(0, 0.85, 0), SMALL)
	shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	for node in get_children():
		if node is MeshInstance3D and node.mesh.resource_path.ends_with("statue.obj"):
			var s := Statue.new()
			s.mesh = node
			s.home = node.position
			s.body = CharacterBody3D.new()
			_capsule(s.body, 0.6, 3.6)
			s.body.collision_layer = STATUES
			s.body.collision_mask = PALACE
			s.body.set_meta("statue", s)
			s.body.position = s.home
			add_child(s.body)
			statues.append(s)
	_build_gun()
	_build_hud()
	sounds.shot = _wave(90.0, 0.22, 1.0)
	sounds.crack = _wave(60.0, 0.35, 0.8)
	sounds.click = _wave(900.0, 0.05, 0.3)
	sounds.pad = _wave(300.0, 0.3, 0.0)
	sounds.hurt = _wave(110.0, 0.5, 0.2)
	sounds.win = _wave(660.0, 0.8, 0.0)
	speaker.max_polyphony = 6
	add_child(speaker)
	_place_player()
	big.text = "THE STATUES ARE ALIVE\n\nBreak all eight before they reach you three times.\nThey rush you when you look away.\nEverything else breaks too.\n\nWASD walk   Shift run   Space jump   Left mouse fire   R reload\nBlue pads throw you to the upper floor\n\nPress Enter to start"


func _place_player() -> void:
	player.position = START
	player.velocity = Vector3.ZERO
	cam.position = START + Vector3(0, EYE, 0)
	cam.rotation = Vector3.ZERO


func _start() -> void:
	for list: Array in [props, debris, small_bits]:
		for node: Node3D in list:
			node.queue_free()
		list.clear()
	for b in bullets:
		b.node.queue_free()
	bullets.clear()
	var places := PLACES.duplicate()
	places.shuffle()
	for i in LAMPS:
		_prop(meshes.lamp, _glow(Color.from_hsv(float(i) / LAMPS, 0.65, 1.0), 6.0), places[i], 0.3, 0.0)
	var i := 0
	for y: float in [0.0, 6.2]:
		for z: float in [-10.0, -2.0, 6.0, 14.0]:
			for x: float in [-13.1, 13.1]:
				_prop(meshes.vase, meshes.glazes[i % 3], Vector3(x, y, z), 0.3, 0.5)
				i += 1
	for s in statues:
		s.hits = 0
		s.awake = false
		s.mesh.visible = true
		s.body.collision_layer = STATUES
		_send_home(s)
	_place_player()
	flying = false
	hearts = HEARTS
	ammo = MAGAZINE
	reload = 0.0
	shots = 0
	struck = 0
	broken = 0
	state = PLAY
	big.text = ""
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _finish(won: bool) -> void:
	state = OVER
	big.text = ("THE PALACE IS QUIET" if won else "THEY GOT YOU") + "\n\n%d of %d statues   %d things broken   %d%% of shots hit\n\nPress Enter to play again" % [
			statues.size() - _left(), statues.size(), broken, roundi(100.0 * struck / maxi(shots, 1))]
	_play("win" if won else "hurt")


func _left() -> int:
	return statues.filter(func(s: Statue) -> bool: return s.hits < STATUE_HITS).size()


func _physics_process(delta: float) -> void:
	if state != PLAY:
		return
	_walk(delta)
	_wake()
	for s in statues:
		if s.awake and s.hits < STATUE_HITS and state == PLAY:
			_hunt(s, delta)


func _walk(delta: float) -> void:
	var grounded := player.is_on_floor()
	if flying and grounded:
		flying = false
	if not flying:
		var d := Vector3(int(Input.is_physical_key_pressed(KEY_D)) - int(Input.is_physical_key_pressed(KEY_A)), 0,
				int(Input.is_physical_key_pressed(KEY_S)) - int(Input.is_physical_key_pressed(KEY_W)))
		d = (Basis(Vector3.UP, cam.rotation.y) * d).normalized() * (8.0 if Input.is_physical_key_pressed(KEY_SHIFT) else 5.0)
		player.velocity.x = move_toward(player.velocity.x, d.x, 50.0 * delta)
		player.velocity.z = move_toward(player.velocity.z, d.z, 50.0 * delta)
		if grounded and Input.is_physical_key_pressed(KEY_SPACE):
			player.velocity.y = 6.8
		for at: Vector3 in PADS:
			if player.position.distance_to(at) < 1.0:
				_launch(at, PADS[at])
	player.velocity.y -= GRAVITY * delta
	player.move_and_slide()
	cam.position = player.position + Vector3(0, EYE, 0)


# Throws the player in an arc that peaks 2.2 m above the landing spot, high enough to clear the railing.
func _launch(from: Vector3, to: Vector3) -> void:
	var peak := to.y + 2.2
	var up := sqrt(2.0 * GRAVITY * peak)
	var seconds := up / GRAVITY + sqrt(2.0 * 2.2 / GRAVITY)
	player.position = from + Vector3(0, 0.2, 0)
	player.velocity = Vector3((to.x - from.x) / seconds, up, (to.z - from.z) / seconds)
	flying = true
	_play("pad")


# One statue hunts at first, more as others fall. Being shot also wakes one.
func _wake() -> void:
	var alive := statues.filter(func(s: Statue) -> bool: return s.hits < STATUE_HITS)
	var awake := alive.filter(func(s: Statue) -> bool: return s.awake).size()
	if awake < 1 + (statues.size() - alive.size()) / 2:
		var asleep := alive.filter(func(s: Statue) -> bool: return not s.awake)
		if not asleep.is_empty():
			asleep.sort_custom(func(a: Statue, b: Statue) -> bool:
				return a.home.distance_to(player.position) > b.home.distance_to(player.position))
			asleep[0].awake = true


func _hunt(s: Statue, delta: float) -> void:
	s.rest -= delta
	if s.rest > 0.0:
		return
	var to := player.position - s.body.position
	var flat := Vector3(to.x, 0, to.z)
	if to.y < 3.0 and flat.length() > 0.1: # it cannot climb
		s.body.velocity = flat.normalized() * (1.2 if _seen(s) else 5.0)
		s.body.move_and_slide()
		s.body.position.y = s.home.y
		s.mesh.rotation.y = lerp_angle(s.mesh.rotation.y, atan2(flat.x, flat.z), 4.0 * delta)
		s.mesh.position = s.body.position
	if to.y < 3.0 and flat.length() < 1.3:
		hearts -= 1
		hurt = 1.0
		_send_home(s)
		_play("hurt")
		if hearts <= 0:
			_finish(false)


func _send_home(s: Statue) -> void:
	s.rest = 4.0
	s.body.position = s.home
	s.mesh.position = s.home


# On screen with nothing solid in between.
func _seen(s: Statue) -> bool:
	for height: float in [0.6, 1.8, 3.2]:
		var point := s.body.position + Vector3(0, height, 0)
		if cam.is_position_in_frustum(point):
			var ray := PhysicsRayQueryParameters3D.create(cam.position, point, PALACE)
			if get_world_3d().direct_space_state.intersect_ray(ray).is_empty():
				return true
	return false


func _process(delta: float) -> void:
	cooldown -= delta
	if reload > 0.0:
		reload -= delta
		if reload <= 0.0:
			ammo = MAGAZINE
			_play("click")
	_move_bullets(delta)
	kick = move_toward(kick, 0.0, delta * 6.0)
	hurt = move_toward(hurt, 0.0, delta * 1.5)
	flash.visible = kick > 0.75
	spark.visible = flash.visible
	slide.position.z = 0.05 * kick
	gun.position = Vector3(0.17, -0.17 - 0.25 * sin(PI * clampf(reload / 1.1, 0.0, 1.0)), -0.42 + 0.05 * kick)
	gun.rotation = Vector3(0.22 * kick - 0.6 * sin(PI * clampf(reload / 1.1, 0.0, 1.0)), 0.02, 0.0)
	gun.visible = state == PLAY
	cross.visible = state == PLAY
	red.color.a = 0.45 * hurt
	shadow.position = Vector3(0, 0.85, 0) + Basis(Vector3.UP, cam.rotation.y) * Vector3(-0.16, 0, 0.12) # beside the gun
	hud.text = "Statues left %d     Lives %d     Ammo %s\n%s   GPU %.1f ms   %d fps" % [_left(), hearts, "reloading" if reload > 0.0 else str(ammo),
			MODES[mode], smooth_gpu(), Engine.get_frames_per_second()]


var _smooth := 0.0


func smooth_gpu() -> float:
	_smooth = lerpf(_smooth, _gpu_ms(), 0.05)
	return _smooth


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		cam.rotation.y -= event.relative.x * 0.0025
		cam.rotation.x = clampf(cam.rotation.x - event.relative.y * 0.0025, -1.5, 1.5)
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		_fire()
	elif event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_1, KEY_2, KEY_3, KEY_4: _set_mode(event.keycode - KEY_1)
			KEY_R: _reload()
			KEY_ENTER, KEY_KP_ENTER:
				if state != PLAY:
					_start()
			KEY_ESCAPE:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
				get_tree().change_scene_to_file("res://main.tscn")


# ---- Shooting ----

func _reload() -> void:
	if state == PLAY and reload <= 0.0 and ammo < MAGAZINE:
		reload = 1.1
		_play("click")


func _fire() -> void:
	if state != PLAY or cooldown > 0.0 or reload > 0.0:
		return
	if ammo == 0:
		_reload()
		return
	ammo -= 1
	shots += 1
	cooldown = 0.16
	kick = 1.0
	spark.rotation.z = randf() * TAU
	_play("shot")
	# The bullet leaves the barrel but flies to what the crosshair points at.
	var eye := cam.global_position
	var ahead := -cam.global_basis.z
	var hit := _ray(eye, eye + ahead * 80.0)
	var target: Vector3 = hit.position if hit else eye + ahead * 80.0
	var muzzle: Vector3 = spark.global_position
	if eye.distance_to(target) < 1.2: # the barrel may already be inside it
		muzzle = eye
	var b := Bullet.new()
	b.velocity = (target - muzzle).normalized() * BULLET_SPEED
	b.node = _mesh(self, meshes.bullet, meshes.tracer, muzzle, SMALL)
	b.node.look_at(muzzle + b.velocity, Vector3.UP if absf(ahead.y) < 0.99 else Vector3.RIGHT)
	bullets.append(b)
	_bit(meshes.casing, meshes.brass, gun.to_global(Vector3(0.03, 0.05, 0.0)),
			cam.global_basis * Vector3(randf_range(1.5, 2.5), randf_range(1.5, 2.5), 0.3), true)


func _ray(from: Vector3, to: Vector3) -> Dictionary:
	return get_world_3d().direct_space_state.intersect_ray(
			PhysicsRayQueryParameters3D.create(from, to, PALACE | STATUES | DEBRIS | PROPS))


func _move_bullets(delta: float) -> void:
	for b: Bullet in bullets.duplicate():
		var from := b.node.position
		var to := from + b.velocity * delta
		var hit := _ray(from, to)
		b.life -= delta
		if hit:
			_strike(hit, b.velocity.normalized())
		if hit or b.life <= 0.0:
			b.node.queue_free()
			bullets.erase(b)
		else:
			b.node.position = to


func _strike(hit: Dictionary, along: Vector3) -> void:
	var thing: Node3D = hit.collider
	if thing.has_meta("statue"):
		struck += 1
		var s: Statue = thing.get_meta("statue")
		s.hits += 1
		s.awake = true
		var skin := s.mesh.get_active_material(0)
		if s.hits < STATUE_HITS:
			for i in 3:
				_chunk(skin, hit.position, along * -2.0, 0.6)
			_play("click")
			return
		s.mesh.visible = false
		s.body.collision_layer = 0
		broken += 1
		for i in 22:
			_chunk(skin, s.body.position + Vector3(randf_range(-0.4, 0.4), 0.2 + 3.2 * i / 22.0, randf_range(-0.4, 0.4)), along * 3.0, 1.3)
		_play("crack")
		if _left() == 0:
			_finish(true)
	elif thing in props:
		struck += 1
		broken += 1
		props.erase(thing)
		var skin: Material = thing.get_meta("skin")
		if thing.has_meta("lamp"): # its pieces keep a little glow
			skin = _glow(skin.albedo_color, 1.2)
		for i in 8:
			_chunk(skin, thing.position + Vector3(randf_range(-0.2, 0.2), randf_range(0.0, 0.7), randf_range(-0.2, 0.2)), along * 3.0, 0.7)
		thing.queue_free()
		_play("crack")
	elif thing is RigidBody3D:
		thing.apply_impulse(along * 3.0 * thing.mass, hit.position - thing.position)
	else:
		var hole := _mesh(self, meshes.hole, meshes.soot, hit.position + hit.normal * 0.004, SMALL)
		hole.quaternion = Quaternion(Vector3.UP, hit.normal) if hit.normal.y > -0.99 else Quaternion(Vector3.RIGHT, PI)
		_keep(small_bits, hole, 80)
		for i in 4:
			_bit(meshes.chip, meshes.dust, hit.position + hit.normal * 0.05, hit.normal * randf_range(1.0, 3.0) + _scatter(1.2), false)


func _scatter(amount: float) -> Vector3:
	return Vector3(randf_range(-amount, amount), randf_range(-amount, amount), randf_range(-amount, amount))


# A piece big enough for Fumen's voxels: it blocks and bounces light where it lands.
func _chunk(skin: Material, at: Vector3, push: Vector3, size: float) -> void:
	var kind := randi() % 3
	var scale: float = size * [1.0, 0.8, 1.2][kind]
	var body := _rigid(Vector3(0.3, 0.24, 0.2) * scale, DEBRIS, PALACE | DEBRIS)
	_mesh(body, meshes.chunks[kind], skin, Vector3.ZERO).scale = Vector3.ONE * size
	body.position = at
	body.rotation = _scatter(PI)
	body.linear_velocity = push + _scatter(2.0) + Vector3(0, 1.5, 0)
	body.angular_velocity = _scatter(8.0)
	_keep(debris, body, 90)


# A casing or a stone chip: too small for the voxels, but with its own shadow.
func _bit(mesh: Mesh, skin: Material, at: Vector3, push: Vector3, long: bool) -> void:
	var body := _rigid(Vector3(0.02, 0.02, 0.05 if long else 0.03), 0, PALACE)
	_mesh(body, mesh, skin, Vector3.ZERO, SMALL)
	body.position = at
	body.rotation = _scatter(PI)
	body.linear_velocity = push
	body.angular_velocity = _scatter(20.0)
	_keep(small_bits, body, 80)


func _rigid(size: Vector3, layer: int, mask: int) -> RigidBody3D:
	var body := RigidBody3D.new()
	var shape := BoxShape3D.new()
	shape.size = size
	var solid := CollisionShape3D.new()
	solid.shape = shape
	body.add_child(solid)
	body.collision_layer = layer
	body.collision_mask = mask
	body.gravity_scale = GRAVITY / 9.8
	body.angular_damp = 1.5
	return body


func _keep(list: Array[Node3D], node: Node3D, most: int) -> void:
	if node.get_parent() == null:
		add_child(node)
	list.append(node)
	if list.size() > most:
		list.pop_front().queue_free()


func _prop(mesh: Mesh, skin: Material, at: Vector3, radius: float, middle: float) -> void:
	var body := StaticBody3D.new()
	body.collision_layer = PROPS
	var solid := CollisionShape3D.new()
	var shape: Shape3D = SphereShape3D.new() if middle == 0.0 else CylinderShape3D.new()
	shape.radius = radius
	if middle > 0.0:
		shape.height = middle * 2.0
	solid.shape = shape
	solid.position.y = middle
	body.add_child(solid)
	var node := _mesh(body, mesh, skin, Vector3.ZERO)
	if middle == 0.0:
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		body.set_meta("lamp", true)
	body.set_meta("skin", skin)
	body.position = at
	add_child(body)
	props.append(body)


# ---- Building ----

func _build_gun() -> void:
	cam.add_child(gun)
	gun.scale = Vector3.ONE * 0.85
	gun.add_child(slide)
	var steel := _matte(Color(0.16, 0.17, 0.19), 0.35, 0.8)
	var grip := _matte(Color(0.05, 0.05, 0.055), 0.7)
	var glove := _matte(Color(0.25, 0.14, 0.08), 0.8)
	_part(slide, Vector3(0.034, 0.036, 0.22), Vector3(0, 0.045, -0.06), steel)
	_part(slide, Vector3(0.006, 0.01, 0.008), Vector3(0, 0.068, -0.16), grip) # front sight
	_part(slide, Vector3(0.022, 0.01, 0.01), Vector3(0, 0.068, 0.04), grip) # rear sight
	_part(gun, Vector3(0.03, 0.028, 0.2), Vector3(0, 0.014, -0.05), grip) # frame
	_part(gun, Vector3(0.032, 0.115, 0.05), Vector3(0, -0.05, 0.03), grip, 0.25)
	_part(gun, Vector3(0.008, 0.006, 0.055), Vector3(0, -0.032, -0.025), grip) # trigger guard
	_part(gun, Vector3(0.006, 0.026, 0.006), Vector3(0, -0.012, -0.018), steel) # trigger
	_part(gun, Vector3(0.052, 0.075, 0.075), Vector3(0.002, -0.05, 0.035), glove, 0.25) # hand
	_part(gun, Vector3(0.07, 0.07, 0.3), Vector3(0.02, -0.1, 0.22), glove, 0.25) # forearm
	var barrel := _mesh(gun, meshes.barrel, steel, Vector3(0, 0.045, -0.172), SMALL)
	barrel.rotation.x = PI / 2.0
	spark = _mesh(gun, meshes.spark, _glow(Color(1.0, 0.7, 0.3), 12.0), Vector3(0, 0.045, -0.21), SMALL)
	spark.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	flash.position = Vector3(0, 0.05, -0.3)
	flash.light_color = Color(1.0, 0.72, 0.4)
	flash.light_energy = 3.0
	flash.omni_range = 9.0
	flash.shadow_enabled = true
	flash.light_bake_mode = Light3D.BAKE_DISABLED # gone before it could bounce
	gun.add_child(flash)


func _part(parent: Node3D, size: Vector3, at: Vector3, skin: Material, tilt := 0.0) -> void:
	var box := BoxMesh.new()
	box.size = size
	_mesh(parent, box, skin, at, SMALL).rotation.x = tilt


func _build_hud() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	red.color = Color(0.8, 0, 0, 0)
	red.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	red.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(red)
	cross.color = Color(1, 1, 1, 0.8)
	cross.size = Vector2(5, 5)
	cross.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	cross.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(cross)
	for label: Label in [big, hud]:
		label.add_theme_constant_override("outline_size", 10)
		label.add_theme_color_override("font_outline_color", Color.BLACK)
		layer.add_child(label)
	big.add_theme_font_size_override("font_size", 40)
	big.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	big.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	big.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	hud.add_theme_font_size_override("font_size", 26)
	hud.position = Vector2(20, 14)


# Shared meshes and materials. Pieces that share a mesh also share its place in Fumen's scene.
func _make_parts() -> void:
	var box := BoxMesh.new()
	box.size = Vector3(0.3, 0.24, 0.2)
	var wedge := PrismMesh.new()
	wedge.size = Vector3(0.28, 0.2, 0.18)
	var slab := BoxMesh.new()
	slab.size = Vector3(0.38, 0.12, 0.26)
	meshes.chunks = [box, wedge, slab]
	meshes.pad = _cylinder(0.8, 0.9, 0.16, 48)
	meshes.barrel = _cylinder(0.009, 0.009, 0.03, 16)
	meshes.casing = _cylinder(0.008, 0.008, 0.032, 10)
	meshes.hole = _cylinder(0.035, 0.035, 0.004, 12)
	var chip := BoxMesh.new()
	chip.size = Vector3(0.03, 0.02, 0.025)
	meshes.chip = chip
	var ball := SphereMesh.new()
	ball.radius = 0.28
	ball.height = 0.56
	meshes.lamp = ball
	var star := SphereMesh.new()
	star.radius = 0.045
	star.height = 0.09
	star.radial_segments = 5
	star.rings = 2
	meshes.spark = star
	var person := CapsuleMesh.new()
	person.radius = 0.2
	person.height = 1.7
	meshes.person = person
	var round := BoxMesh.new()
	round.size = Vector3(0.035, 0.035, 0.14)
	meshes.bullet = round
	meshes.vase = _vase()
	meshes.tracer = _glow(Color(1.0, 0.55, 0.2), 5.0)
	meshes.brass = _matte(Color(0.85, 0.6, 0.25), 0.3, 1.0)
	meshes.soot = _matte(Color(0.03, 0.03, 0.03), 1.0)
	meshes.dust = _matte(Color(0.6, 0.55, 0.48), 0.9)
	meshes.glazes = [_matte(Color(0.1, 0.35, 0.45), 0.25), _matte(Color(0.65, 0.25, 0.12), 0.4), _matte(Color(0.85, 0.82, 0.75), 0.25)]


func _cylinder(top: float, bottom: float, height: float, around: int) -> CylinderMesh:
	var m := CylinderMesh.new()
	m.top_radius = top
	m.bottom_radius = bottom
	m.height = height
	m.radial_segments = around
	return m


# Turns a profile of (radius, height) around the vertical axis.
func _vase() -> ArrayMesh:
	var profile := PackedVector2Array([Vector2(0, 0), Vector2(0.16, 0), Vector2(0.17, 0.05), Vector2(0.12, 0.1), Vector2(0.22, 0.28), Vector2(0.29, 0.5),
			Vector2(0.27, 0.68), Vector2(0.15, 0.82), Vector2(0.11, 0.9), Vector2(0.17, 1.0), Vector2(0.13, 1.0), Vector2(0.0, 0.8)])
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	for ring in profile.size():
		for k in 25:
			var a := TAU * k / 24.0
			tool.add_vertex(Vector3(cos(a) * profile[ring].x, profile[ring].y, sin(a) * profile[ring].x))
	for ring in profile.size() - 1:
		for k in 24:
			var i := ring * 25 + k
			for corner: int in [i, i + 25, i + 1, i + 1, i + 25, i + 26]:
				tool.add_index(corner)
	tool.generate_normals()
	return tool.commit()


func _mesh(parent: Node, mesh: Mesh, skin: Material, at: Vector3, layer := 1) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.mesh = mesh
	node.material_override = skin
	node.layers = layer
	node.position = at
	parent.add_child(node)
	return node


func _matte(color: Color, rough := 0.8, metal := 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = rough
	m.metallic = metal
	return m


func _glow(color: Color, energy: float) -> StandardMaterial3D:
	var m := _matte(color)
	m.emission_enabled = true
	m.emission = color
	m.emission_energy_multiplier = energy
	return m


func _capsule(body: CharacterBody3D, radius: float, height: float) -> void:
	var shape := CapsuleShape3D.new()
	shape.radius = radius
	shape.height = height
	var solid := CollisionShape3D.new()
	solid.shape = shape
	solid.position.y = height / 2.0
	body.add_child(solid)


# Simple shapes instead of the carved meshes: cheap, and nothing to get stuck on.
func _solids() -> void:
	var body := StaticBody3D.new()
	add_child(body)
	_box(body, Vector3(0, -0.5, 0), Vector3(30, 1, 38))
	for side: float in [-1.0, 1.0]:
		_box(body, Vector3(side * 14.5, 8, 0), Vector3(1, 18, 38))
		_box(body, Vector3(0, 8, side * 18.5), Vector3(30, 18, 1))
		_box(body, Vector3(side * 12.05, 6.02, 0), Vector3(4.2, 0.36, 36.4)) # upper floor
		_box(body, Vector3(0, 6.02, side * 16.05), Vector3(20, 0.36, 4.2))
		_box(body, Vector3(side * 10, 6.75, 0), Vector3(0.38, 1.1, 28)) # railings
		_box(body, Vector3(0, 6.75, side * 14), Vector3(20, 1.1, 0.38))
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://palace/layout.json"))
	for item: Array in data.items:
		var at := Vector3(item[2], item[3], item[4])
		match item[0]:
			"column": _pillar(body, at, 0.45, 4.1)
			"fountain":
				_pillar(body, at, 2.7, 0.65)
				_pillar(body, at, 1.5, 4.0)
			"stairs":
				var ramp := ConvexPolygonShape3D.new()
				ramp.points = PackedVector3Array([Vector3(-1.5, 0, -0.45), Vector3(1.5, 0, -0.45), Vector3(-1.5, 1.92, 3.15), Vector3(1.5, 1.92, 3.15),
						Vector3(-1.5, 1.92, 3.7), Vector3(1.5, 1.92, 3.7), Vector3(-1.5, 0, 3.7), Vector3(1.5, 0, 3.7)])
				_shape(body, ramp, at)


func _box(body: StaticBody3D, at: Vector3, size: Vector3) -> void:
	var shape := BoxShape3D.new()
	shape.size = size
	_shape(body, shape, at)


func _pillar(body: StaticBody3D, at: Vector3, radius: float, height: float) -> void:
	var shape := CylinderShape3D.new()
	shape.radius = radius
	shape.height = height
	_shape(body, shape, at + Vector3(0, height / 2.0, 0))


func _shape(body: StaticBody3D, shape: Shape3D, at: Vector3) -> void:
	var node := CollisionShape3D.new()
	node.shape = shape
	node.position = at
	body.add_child(node)


func _play(sound: String) -> void:
	speaker.stream = sounds[sound]
	speaker.play()


# A short fading tone mixed with noise, so the game needs no sound files.
func _wave(pitch: float, seconds: float, noise: float) -> AudioStreamWAV:
	var rate := 22050
	var data := PackedByteArray()
	data.resize(int(rate * seconds) * 2)
	for i in data.size() / 2:
		var t := float(i) / rate
		var level := lerpf(sin(TAU * pitch * t), randf_range(-1.0, 1.0), noise * 0.8) * pow(1.0 - t / seconds, 3.0)
		data.encode_s16(i * 2, int(12000.0 * level))
	var wave := AudioStreamWAV.new()
	wave.format = AudioStreamWAV.FORMAT_16_BITS
	wave.mix_rate = rate
	wave.data = data
	return wave
