extends "res://stage.gd"
## Palace shooter: the statues are alive, but only move while you are not looking. Break all eight before they
## strike you three times. A partner covers your back (partner.gd), and pages and rifles are hidden in the palace
## (story.gd). Lamps, vases and debris can be shot too. Guns, bullets, casings and debris are real objects with shadows.
## The lamps have no light source inside, so what they light up is Fumen's work, and it goes dark when
## they break. Models, textures and sounds come from demo/make_game_assets.py.
## WASD walk, Shift run, Space jump, left mouse fire, right mouse aim, R reload, 1 to 3 or wheel weapons, E take, read
## or help the partner, V voice, F1 to F4 lighting, F full resolution, Enter start, Esc back.

const LAMPS := 10
const LIVES := 3
const STATUE_HITS := 10 # damage it takes
const BULLET_SPEED := 60.0
const GRAVITY := 12.0
const EYE := 1.65
const START := Vector3(0, 0.05, 12)
const LAMP_PLACES := [ # ten each round, on both floors
	Vector3(-12, 0, -16), Vector3(12, 0, -16), Vector3(-12, 0, 0), Vector3(12, 0, 4), Vector3(-12, 0, 12), Vector3(12, 0, 16),
	Vector3(0, 0, -16), Vector3(0, 1.92, 17.2), Vector3(-3.4, 0, -5), Vector3(-8, 0, 6), Vector3(8, 0, -6),
	Vector3(-11, 6.2, -14), Vector3(11, 6.2, -10), Vector3(-11, 6.2, 10), Vector3(11, 6.2, 6), Vector3(0, 6.2, -15),
]
# Magazine size, spare rounds (-1: endless), seconds between shots, damage, recoil, spread from the hip, where the gun
# is held and aimed, the muzzle, the casing port, how far the bolt moves and how bright the flash is.
const WEAPONS := [
	{ name = "Pistol", file = "gun", sound = "shot", magazine = 12, spare = -1, auto = false, delay = 0.16, damage = 2, kick = 8.0, climb = 0.006, spread = 0.010, reload = 1.7,
		hip = Vector3(0.095, -0.115, -0.33), aim = Vector3(0, -0.0502, -0.27), muzzle = Vector3(0, 0.031, -0.185), port = Vector3(0.018, 0.045, -0.05), bolt = 0.036, flash = 1.0 },
	{ name = "M4A1-S", file = "m4", sound = "shot_m4", magazine = 20, spare = 60, auto = true, delay = 0.1, damage = 1, kick = 2.6, climb = 0.0035, spread = 0.008, reload = 2.3,
		hip = Vector3(0.105, -0.165, -0.27), aim = Vector3(0, -0.1195, -0.20), muzzle = Vector3(0, 0.060, -0.665), port = Vector3(0.024, 0.062, -0.07), bolt = 0.012, flash = 0.3 },
	{ name = "AK-47", file = "ak", sound = "shot_ak", magazine = 30, spare = 30, auto = true, delay = 0.1, damage = 2, kick = 5.0, climb = 0.009, spread = 0.016, reload = 2.5,
		hip = Vector3(0.105, -0.160, -0.27), aim = Vector3(0, -0.1040, -0.17), muzzle = Vector3(0, 0.056, -0.64), port = Vector3(0.024, 0.062, -0.05), bolt = 0.065, flash = 1.35 },
]

# Physics layers.
const PALACE := 1
const STATUES := 2
const DEBRIS := 4
const PROPS := 8
# Render layer for things too small for the voxels. They still cast shadows and receive bounce light, but do not
# make Fumen rebuild its stored light every time the camera or a bullet moves.
const SMALL := 2

enum { TITLE, PLAY, READ, OVER }


class Statue:
	var body: CharacterBody3D
	var whole: MeshInstance3D
	var pieces: Array[MeshInstance3D] = [] # replaces the whole mesh from the first hit on
	var home: Transform3D
	var sound: AudioStreamPlayer3D
	var skin: StandardMaterial3D
	var inner: StandardMaterial3D
	var hits := 0
	var awake := false
	var rest := 0.0 # seconds it still waits


class Bullet:
	var node: MeshInstance3D
	var velocity: Vector3
	var life := 2.0
	var damage := 2
	var mine := true # false: the partner fired it


var player := CharacterBody3D.new()
var figure := Node3D.new() # the player's body, visible only as a shadow
var partner: CharacterBody3D
var voice := "" # a system voice for the partner, if there is one
var voice_on := true
var story: Node3D
var weapon := 0
var kit: Dictionary = WEAPONS[0]
var guns: Array[Node3D] = []
var owned: Array[bool] = [true, false, false]
var loaded: Array[int] = [0, 0, 0] # rounds in each gun that is not in hand
var spare: Array[int] = [0, 0, 0]
var draw := 0.0 # 1 while a new gun is still below the screen
var firing := false
var flashing := 0.0
var gun: Node3D
var slide: Node3D
var trigger: Node3D
var magazine: Node3D
var left_hand: Node3D
var left_home: Vector3
var flash := OmniLight3D.new()
var spark: MeshInstance3D
var statues: Array[Statue] = []
var props: Array[Node3D] = []
var bullets: Array[Bullet] = []
var debris: Array[Node3D] = []
var small_bits: Array[Node3D] = []
var holes: Array[Node3D] = []
var parts := {} # mesh and collision shape by name
var sounds := {}
var skins := {}
var state := TITLE
var lives := LIVES
var ammo := 12
var reload := 0.0
var cooldown := 0.0
var hurt := 0.0
var shots := 0
var struck := 0
var broken := 0
# Gun and head motion.
var aiming := false
var aim := 0.0
var look := Vector2.ZERO # yaw, pitch
var turn := Vector2.ZERO # recent mouse movement
var kick := 0.0
var kick_speed := 0.0
var slide_back := 0.0
var stride := 0.0
var walk := 0.0
var landing := 0.0
var fall := 0.0
var clock := 0.0
var smooth_ms := 0.0
var title := Label.new()
var note := Label.new()
var count := Label.new()
var info := Label.new()
var cross := ColorRect.new()
var speech := Label.new()
var offer := Label.new()
var speech_time := 0.0
var red := TextureRect.new()
var shade := ColorRect.new() # behind the title and the pages


func _ready() -> void:
	_setup()
	sun.rotation_degrees = Vector3(-33, 28, 0)
	sun.light_color = Color(1.0, 0.9, 0.77)
	sun.light_energy = 2.8
	env.tonemap_exposure = 1.1
	env.glow_enabled = true
	env.glow_intensity = 0.35
	env.glow_bloom = 0.02
	cam.near = 0.03
	cam.fov = 70
	geometry.layers = 1
	geometry.albedo_scale = 0.75 # sharper patterns in the shade for about 1 ms
	_set_full(false)
	get_viewport().screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
	get_viewport().mesh_lod_threshold = 2.0
	_set_mode(1)
	_dress_palace()
	var hud := CanvasLayer.new()
	add_child(hud)
	story = load("res://story.gd").new()
	add_child(story)
	story.setup(self, _solids(), hud)
	_map_ways()
	_load_parts()
	_capsule(player, 0.32, 1.75)
	player.collision_layer = 0
	player.collision_mask = PALACE | STATUES | PROPS
	player.floor_snap_length = 0.3
	add_child(player)
	_build_figure()
	_build_statues()
	_build_gun()
	partner = load("res://partner.gd").new()
	add_child(partner)
	partner.setup(self)
	partner.reset(START + Vector3(-1.6, 0, -1.9))
	story.place_first_team()
	_build_hud(hud)
	for v: Dictionary in DisplayServer.tts_get_voices():
		if voice == "" and str(v.language).begins_with("en"):
			voice = v.id
	_place_player()
	_warm_up()
	title.text = "THE NINTH"
	note.text = story.OPENING + "\n\nWASD walk    Shift run    Space jump    Left mouse fire    Right mouse aim    R reload\n1 2 3 or mouse wheel: weapons    E take, read, help Hale up    V voice on or off\n\nPress Enter"


# Shows every breakable piece once, out of sight, so the first hit does not wait for loading.
func _warm_up() -> void:
	var shelf := Node3D.new()
	shelf.position = Vector3(0, -30, 0)
	add_child(shelf)
	for key: String in parts:
		_mesh(shelf, parts[key].mesh, null, Vector3.ZERO, 1 if key.begins_with("piece") or key == "Stand" else SMALL)
	for kind: String in ["shot", "shot_m4", "shot_ak", "page", "hit", "clay", "crumble", "glass", "casing", "step", "hurt", "end", "empty", "mag_out", "mag_in", "slide"]:
		_load_sound(kind)
	await get_tree().create_timer(0.3).timeout
	shelf.queue_free()


func _exit_tree() -> void:
	DisplayServer.tts_stop()
	_set_full(true)
	get_viewport().screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	get_viewport().mesh_lod_threshold = 1.0


# Draws at 74% of the screen's resolution and sharpens it up, which saves about 4 ms on a GTX 1650.
func _set_full(on: bool) -> void:
	get_viewport().scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR if on else Viewport.SCALING_3D_MODE_FSR
	get_viewport().scaling_3d_scale = 1.0 if on else 0.74


func _place_player() -> void:
	player.position = START
	player.velocity = Vector3.ZERO
	look = Vector2.ZERO
	cam.position = START + Vector3(0, EYE, 0)
	cam.rotation = Vector3.ZERO


func _start() -> void:
	for list: Array in [props, debris, small_bits, holes]:
		for node: Node3D in list:
			if is_instance_valid(node):
				node.queue_free()
		list.clear()
	for b in bullets:
		b.node.queue_free()
	bullets.clear()
	var places := LAMP_PLACES.duplicate()
	places.shuffle()
	for i in LAMPS:
		_lamp(places[i])
	for k in 8:
		_vase(Vector3(-13.1 if k % 2 else 13.1, 0, [-10.0, -2.0, 6.0, 14.0][k / 2]), k)
		_vase(Vector3([-8.0, -4.0, 4.0, 8.0][k % 4], 0, -17.0 if k < 4 else 17.0), k + 1)
	for s in statues:
		for piece in s.pieces:
			piece.queue_free()
		s.pieces.clear()
		s.hits = 0
		s.awake = false
		s.rest = 0.0
		s.whole.visible = true
		s.body.collision_layer = STATUES
		s.body.transform = s.home
	partner.reset(START + Vector3(-1.6, 0, -1.9))
	_say("")
	_place_player()
	lives = LIVES
	_hold(0)
	for i in WEAPONS.size():
		owned[i] = i == 0
		loaded[i] = WEAPONS[i].magazine
		spare[i] = WEAPONS[i].spare
	ammo = kit.magazine
	story.reset()
	firing = false
	hurt = 0.0
	shots = 0
	struck = 0
	broken = 0
	state = PLAY
	title.text = ""
	note.text = ""
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _finish(won: bool) -> void:
	state = OVER
	for s in statues:
		s.sound.stop()
	var end: Array[String] = story.ending(won)
	title.text = end[0]
	note.text = "%s\n\n%d of %d statues    %d things broken    %d%% of shots hit\n\nPress Enter to play again" % [end[1],
			statues.size() - _left(), statues.size(), broken, roundi(100.0 * struck / maxi(shots, 1))]
	_say("")
	_sound("end")


func _left() -> int:
	return statues.filter(func(s: Statue) -> bool: return s.hits < STATUE_HITS).size()


# ---- Player ----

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
	var d := Vector3(int(Input.is_physical_key_pressed(KEY_D)) - int(Input.is_physical_key_pressed(KEY_A)), 0,
			int(Input.is_physical_key_pressed(KEY_S)) - int(Input.is_physical_key_pressed(KEY_W)))
	var speed := 2.2 if aiming else (6.2 if Input.is_physical_key_pressed(KEY_SHIFT) else 3.8)
	d = (Basis(Vector3.UP, look.x) * d).normalized() * speed
	var grip := (28.0 if grounded else 6.0) * delta
	player.velocity.x = move_toward(player.velocity.x, d.x, grip)
	player.velocity.z = move_toward(player.velocity.z, d.z, grip)
	if grounded and Input.is_physical_key_pressed(KEY_SPACE):
		player.velocity.y = 4.6
	player.velocity.y -= GRAVITY * delta
	fall = player.velocity.y
	player.move_and_slide()
	var flat := Vector2(player.velocity.x, player.velocity.z).length()
	if player.is_on_floor():
		if not grounded and fall < -2.0:
			landing = clampf(-fall * 0.02, 0.0, 0.14)
			_sound("step", null, 2.0)
		var before := stride
		stride += flat * delta / (1.0 + flat * 0.13) # steps get longer with speed
		if floori(stride) != floori(before) and flat > 0.5:
			_sound("step", null, -10.0 + flat)
	walk = move_toward(walk, clampf(flat / 4.0, 0.0, 1.4) if player.is_on_floor() else 0.0, delta * 5.0)


# Places the camera and the gun. Runs once per frame, after the player has moved.
func _move_view(delta: float) -> void:
	clock += delta
	aim = move_toward(aim, 1.0 if aiming and reload <= 0.0 else 0.0, delta * 6.0)
	var a := smoothstep(0.0, 1.0, aim)
	landing = move_toward(landing, 0.0, delta * 0.5)
	# The gun turns up with a shot and swings back like a damped spring.
	var steps := ceili(delta / 0.004)
	for i in steps:
		kick_speed += (-260.0 * kick - 24.0 * kick_speed) * delta / steps
		kick += kick_speed * delta / steps
	var beat := stride * PI
	var bob := walk * (1.0 - 0.8 * a)
	cam.position = player.get_global_transform_interpolated().origin + Vector3(0, EYE - landing - 0.022 * bob * absf(sin(beat)), 0) \
			+ cam.basis.x * 0.012 * bob * cos(beat)
	cam.rotation = Vector3(clampf(look.y + kick * 0.16, -1.5, 1.5), look.x, 0.004 * bob * cos(beat) + hurt * 0.05 * sin(clock * 25.0))
	cam.fov = lerpf(70.0, 52.0, a)

	turn = turn.lerp(Vector2.ZERO, minf(delta * 9.0, 1.0))
	var loose := 1.0 - 0.85 * a
	var at: Vector3 = kit.hip.lerp(kit.aim, a)
	at += Vector3(0.006 * cos(beat) * walk - turn.x * 0.00018, -0.007 * absf(sin(beat)) * walk + 0.0016 * sin(clock * 1.7) + turn.y * 0.00015 - landing * 0.25, 0) * loose
	at += Vector3(0, 0.004 * kick, 0.075 * maxf(kick, 0.0))
	var tilt := Vector3(kick * 0.35 - turn.y * 0.0006 * loose, 0.035 * loose - turn.x * 0.0008 * loose, (-0.05 - turn.x * 0.0006) * loose)
	# Reload: the gun turns in, the empty magazine drops, the left hand fetches a full one.
	var t: float = 1.0 - reload / kit.reload if reload > 0.0 else 1.0
	var turned := smoothstep(0.0, 0.18, t) * (1.0 - smoothstep(0.80, 1.0, t))
	at += Vector3(-0.02, 0.025, 0.02) * turned
	tilt += Vector3(0.35, 0.25, -0.45) * turned
	draw = move_toward(draw, 0.0, delta * 3.5)
	at.y -= 0.35 * draw * draw
	tilt.x -= 0.7 * draw * draw
	gun.position = at
	gun.rotation = tilt
	var away := smoothstep(0.12, 0.32, t) * (1.0 - smoothstep(0.45, 0.68, t))
	left_hand.position = left_home + Vector3(-0.06, -0.30, 0.10) * away
	magazine.visible = t < 0.14 or t > 0.40
	magazine.position = Vector3(-0.018, -0.082, 0.025) * 3.0 * (1.0 - smoothstep(0.45, 0.68, t)) if t > 0.40 else Vector3.ZERO
	slide_back = move_toward(slide_back, 1.0 if weapon < 2 and ammo == 0 and t > 0.9 or reload > 0.0 and _was_empty and t < 0.84 else 0.0, delta * 14.0)
	slide.position.z = kit.bolt * slide_back
	trigger.rotation.x = 0.25 if cooldown > kit.delay * 0.5 else 0.0
	flashing -= delta
	flash.visible = flashing > 0.0
	spark.visible = flash.visible
	gun.visible = state == PLAY
	figure.rotation.y = look.x


# ---- Statues ----

# One statue hunts at first, more as others fall. Being shot also wakes one.
func _wake() -> void:
	var alive := statues.filter(func(s: Statue) -> bool: return s.hits < STATUE_HITS)
	var awake := alive.filter(func(s: Statue) -> bool: return s.awake).size()
	if awake < 1 + (statues.size() - alive.size() + 1) / 2:
		var asleep := alive.filter(func(s: Statue) -> bool: 
				return not s.awake and not _seen(s) and s.body.position.distance_to(player.position) > 8.0)
		if not asleep.is_empty():
			asleep.sort_custom(func(a: Statue, b: Statue) -> bool:
				return a.home.origin.distance_to(player.position) > b.home.origin.distance_to(player.position))
			asleep[0].awake = true
			asleep[0].rest = 2.0
			_sound("clay", asleep[0].body.position, -2.0, 0.5) # a warning


func _hunt(s: Statue, delta: float) -> void:
	s.rest -= delta
	# It goes for whoever is nearer.
	var prey: CharacterBody3D = player
	if partner.state == partner.READY and s.body.position.distance_to(partner.position) < s.body.position.distance_to(player.position):
		prey = partner
	var to := prey.position - s.body.position
	var flat := Vector3(to.x, 0, to.z)
	var moving := s.rest <= 0.0 and flat.length() > 0.1 and not _seen(s)
	if moving:
		var way := _route(s.body.position, prey.position) if flat.length() > 2.0 else flat.normalized()
		s.body.velocity = way * (2.8 + 0.25 * (statues.size() - _left()))
		var y := s.body.position.y
		s.body.move_and_slide()
		s.body.position.y = y
		s.body.rotation.y = lerp_angle(s.body.rotation.y, atan2(flat.x, flat.z), minf(5.0 * delta, 1.0))
	if moving != s.sound.playing:
		s.sound.playing = moving
	if s.rest <= 0.0 and to.y < 2.0 and flat.length() < 1.35:
		s.rest = 5.0
		if prey == partner:
			partner.strike()
			return
		lives -= 1
		hurt = 1.0
		player.velocity += flat.normalized() * 7.0 + Vector3(0, 1.5, 0)
		_sound("hurt")
		if lives <= 0:
			_finish(false)


# The direction to walk from one place to another, around columns and the fountain.
func _route(from: Vector3, to: Vector3) -> Vector3:
	var path := NavigationServer3D.map_get_path(get_world_3d().navigation_map, from, to, true)
	for point in path:
		var flat := Vector3(point.x - from.x, 0, point.z - from.z)
		if flat.length() > 0.25:
			return flat.normalized()
	return Vector3.ZERO


# Finds the walkable ground from the collision shapes.
func _map_ways() -> void:
	var ways := NavigationMesh.new()
	ways.geometry_parsed_geometry_type = NavigationMesh.PARSED_GEOMETRY_STATIC_COLLIDERS
	ways.geometry_collision_mask = PALACE
	ways.agent_radius = 0.5
	ways.agent_height = 1.75
	ways.filter_baking_aabb = AABB(Vector3(-15, -0.5, -19), Vector3(30, 3.4, 38))
	var source := NavigationMeshSourceGeometryData3D.new()
	NavigationServer3D.parse_source_geometry_data(ways, source, self)
	NavigationServer3D.bake_from_source_geometry_data(ways, source)
	var region := NavigationRegion3D.new()
	region.navigation_mesh = ways
	add_child(region)


# On screen with nothing solid in between.
func _seen(s: Statue) -> bool:
	for height: float in [0.5, 1.8, 3.1]:
		for side: float in [-0.45, 0.45]:
			var point := s.body.position + Vector3(0, height, 0) + cam.basis.x * side
			if cam.is_position_in_frustum(point):
				var ray := PhysicsRayQueryParameters3D.create(cam.position, point, PALACE)
				if get_world_3d().direct_space_state.intersect_ray(ray).is_empty():
					return true
	return false


# Swaps the smooth statue for the pieces it is made of, still standing.
func _crack(s: Statue) -> void:
	s.whole.visible = false
	for key: String in parts:
		if key.begins_with("piece"):
			var piece := _mesh(s.body, parts[key].mesh, null, parts[key].at)
			piece.set_surface_override_material(0, s.skin)
			if piece.mesh.get_surface_count() > 1:
				piece.set_surface_override_material(1, s.inner)
			piece.set_meta("part", key)
			s.pieces.append(piece)


func _drop(s: Statue, piece: MeshInstance3D, push: Vector3) -> void:
	s.pieces.erase(piece)
	var body := _rigid(parts[piece.get_meta("part")].shape, DEBRIS, PALACE | DEBRIS)
	body.mass = 8.0
	add_child(body)
	body.global_transform = piece.global_transform
	piece.reparent(body)
	body.linear_velocity = push
	body.angular_velocity = _scatter(2.5)
	_keep(debris, body, 130)


func _hit_statue(s: Statue, at: Vector3, normal: Vector3, along: Vector3, damage: int) -> void:
	s.hits += damage
	s.awake = true
	if s.pieces.is_empty():
		_crack(s)
	var tint := s.inner.albedo_color
	if s.hits < STATUE_HITS:
		var near := s.pieces.duplicate()
		near.sort_custom(func(a: Node3D, b: Node3D) -> bool:
			return a.global_position.distance_squared_to(at) < b.global_position.distance_squared_to(at))
		if s.hits % 2 == 0 and near.size() > 3:
			_drop(s, near[0], normal * 1.8 + along * 0.4 + _scatter(0.4))
		_chips(at, normal, s.inner, 7)
		_puff(at + normal * 0.1, normal, tint, 8, 0.3)
		_sound("hit", at, 4.0)
		_sound("clay", at, -4.0, 0.7)
		return
	s.sound.stop()
	s.body.collision_layer = 0
	broken += 1
	for piece in s.pieces.duplicate():
		var out: Vector3 = piece.global_position - s.body.position
		_drop(s, piece, along * (0.6 + 0.5 * out.y) + Vector3(out.x, 0, out.z) * 1.5 + _scatter(0.5))
	_chips(at, normal, s.inner, 16)
	for height: float in [0.4, 1.5, 2.6]:
		_puff(s.body.position + Vector3(0, height, 0), Vector3.UP * 0.2, tint, 9, 0.9)
	_sound("crumble", at, 8.0)
	if _left() == 0:
		_finish(true)


func _build_statues() -> void:
	for node in get_children():
		if node is MeshInstance3D and node.mesh.resource_path.ends_with("statue.obj"):
			var s := Statue.new()
			s.whole = node
			s.skin = node.get_active_material(0)
			s.inner = s.skin.duplicate()
			s.inner.cull_mode = BaseMaterial3D.CULL_DISABLED
			s.inner.roughness = 0.95 if s.skin.metallic == 0.0 else 0.6
			s.inner.albedo_color = s.skin.albedo_color.darkened(0.12 if s.skin.metallic == 0.0 else 0.4)
			s.body = CharacterBody3D.new()
			_capsule(s.body, 0.6, 3.6)
			s.body.collision_layer = STATUES
			s.body.collision_mask = PALACE
			s.body.set_meta("statue", s)
			s.body.transform = node.transform
			s.home = node.transform
			add_child(s.body)
			node.reparent(s.body)
			for i in node.mesh.get_surface_count():
				node.set_surface_override_material(i, s.skin)
			s.sound = AudioStreamPlayer3D.new()
			s.sound.stream = load("res://game/drag.wav").duplicate()
			s.sound.stream.loop_mode = AudioStreamWAV.LOOP_FORWARD
			s.sound.stream.loop_end = int(s.sound.stream.get_length() * s.sound.stream.mix_rate)
			s.sound.unit_size = 5.0
			s.sound.volume_db = 2.0
			s.body.add_child(s.sound)
			statues.append(s)


# ---- Shooting ----

var _was_empty := false


var _loading := 0 # changes when a reload is broken off


func _reload() -> void:
	if state != PLAY or reload > 0.0 or draw > 0.3 or ammo == kit.magazine or spare[weapon] == 0:
		return
	reload = kit.reload
	_was_empty = ammo == 0
	_loading += 1
	var mine := _loading
	_sound("mag_out")
	await get_tree().create_timer(kit.reload * 0.14).timeout
	if mine != _loading:
		return
	var drop := _bit("Magazine%d" % weapon, null, magazine.global_position, player.velocity + Vector3(0, -0.6, 0))
	drop.global_basis = gun.global_basis.orthonormalized()
	drop.angular_velocity = _scatter(2.0)
	await get_tree().create_timer(kit.reload * 0.50).timeout
	if mine != _loading:
		return
	_sound("mag_in")
	await get_tree().create_timer(kit.reload * 0.18).timeout
	if mine == _loading and _was_empty:
		_sound("slide")


func _fill() -> void:
	var rounds: int = kit.magazine - ammo
	if spare[weapon] >= 0:
		rounds = mini(rounds, spare[weapon])
		spare[weapon] -= rounds
	ammo += rounds


# Takes a gun in hand.
func _hold(next: int) -> void:
	loaded[weapon] = ammo
	weapon = next
	kit = WEAPONS[next]
	ammo = loaded[next]
	reload = 0.0
	_loading += 1
	draw = 1.0
	cooldown = 0.0
	flashing = 0.0
	for g in guns:
		g.visible = false
	gun = guns[next]
	slide = gun.get_node("Slide")
	trigger = gun.get_node("Trigger")
	magazine = gun.get_node("Magazine")
	left_hand = gun.get_node("LeftHand")
	spark.reparent(gun, false)
	spark.position = kit.muzzle
	flash.reparent(gun, false)
	flash.position = kit.muzzle + Vector3(0, 0.02, -0.1)
	flash.light_energy = 2.5 * kit.flash


func _switch(next: int) -> void:
	if state == PLAY and next != weapon and owned[next]:
		_hold(next)
		_sound("slide", null, -8.0)


# Finds a rifle.
func _own(which: int) -> void:
	owned[which] = true
	_hold(which)
	_sound("slide")


func _use() -> void:
	if state == READ:
		story.close()
		state = PLAY
	elif state == PLAY and not (partner.state == partner.DOWN and partner.position.distance_to(player.position) < 2.0) and story.open():
		state = READ
		firing = false
		aiming = false
		for s in statues:
			s.sound.stop()


func _fire() -> void:
	if state != PLAY or cooldown > 0.0 or reload > 0.0 or draw > 0.3:
		return
	if ammo == 0:
		_sound("empty")
		firing = false
		if spare[weapon] == 0:
			_switch(0)
		else:
			_reload()
		return
	ammo -= 1
	shots += 1
	cooldown = kit.delay
	flashing = 0.035
	# The bullet leaves the barrel but flies to what the crosshair points at.
	var eye := cam.global_position
	var spread: float = lerpf(kit.spread + 0.012 * walk, 0.001 + kit.spread * 0.1, aim)
	var ahead := (-cam.global_basis.z + _scatter(spread)).normalized()
	var hit := _ray(eye, eye + ahead * 80.0)
	var target: Vector3 = hit.position if hit else eye + ahead * 80.0
	var muzzle := spark.global_position
	if eye.distance_to(target) < 1.0: # the barrel may already be inside it
		muzzle = eye
	_shoot(muzzle, target - muzzle, true, kit.damage)
	var case := _bit("Casing", null, gun.to_global(kit.port),
			player.velocity + cam.global_basis * Vector3(randf_range(1.3, 2.0), randf_range(1.2, 1.8), randf_range(0.0, 0.5)))
	case.get_child(1).scale = Vector3(1.3, 1.3, 1.3 if weapon == 0 else 2.4)
	case.contact_monitor = true
	case.max_contacts_reported = 1
	case.body_entered.connect(func(_body: Node) -> void: _sound("casing", case.global_position, -8.0), CONNECT_ONE_SHOT)
	_puff(muzzle, -cam.global_basis.z, Color(0.6, 0.58, 0.55), 5 if weapon == 0 else 3, 0.09)
	spark.rotation.z = randf() * TAU
	spark.scale = Vector3.ONE * randf_range(0.8, 1.2) * kit.flash
	slide_back = 1.0
	kick_speed += kit.kick * lerpf(1.0, 0.68, aim)
	look += Vector2(randf_range(-0.5, 0.5), 1.0) * kit.climb
	_sound(kit.sound, null, -2.0, randf_range(0.97, 1.03))


func _shoot(muzzle: Vector3, along: Vector3, mine: bool, damage: int) -> void:
	var b := Bullet.new()
	b.mine = mine
	b.damage = damage
	b.velocity = along.normalized() * BULLET_SPEED
	b.node = _mesh(self, parts.Bullet.mesh, null, muzzle, SMALL)
	b.node.look_at(muzzle + b.velocity, Vector3.UP if absf(along.normalized().y) < 0.99 else Vector3.RIGHT)
	b.node.scale = Vector3.ONE * 2.5 # larger than life, or nobody would see it or its shadow
	bullets.append(b)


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
			if b.mine and (hit.collider.has_meta("statue") or hit.collider in props):
				struck += 1
			_strike(hit, b.velocity.normalized(), b.damage)
		if hit or b.life <= 0.0:
			b.node.queue_free()
			bullets.erase(b)
		else:
			b.node.position = to


func _strike(hit: Dictionary, along: Vector3, damage: int) -> void:
	var thing: Node3D = hit.collider
	var at: Vector3 = hit.position
	var normal: Vector3 = hit.normal
	if thing.has_meta("statue"):
		_hit_statue(thing.get_meta("statue"), at, normal, along, damage)
	elif thing in props:
		broken += 1
		props.erase(thing)
		if thing.has_meta("lamp"):
			_break_lamp(thing, along)
		else:
			_break_vase(thing, along)
		thing.queue_free()
	elif thing is RigidBody3D:
		thing.apply_impulse(along * 4.0 * minf(thing.mass, 4.0), at - thing.global_position)
		_chips(at, normal, skins.rubble, 3)
		_puff(at, normal, Color(0.62, 0.57, 0.5), 5, 0.2)
		_sound("hit", at)
	else:
		var hole := Decal.new()
		hole.texture_albedo = load("res://game/hole.png")
		hole.texture_normal = load("res://game/hole_normal.png")
		hole.size = Vector3(0.13, 0.12, 0.13) * randf_range(0.85, 1.2)
		hole.cull_mask = 1
		add_child(hole)
		var side := normal.cross(_scatter(1.0)).normalized()
		hole.global_transform = Transform3D(Basis(side, normal, side.cross(normal)), at)
		_keep(holes, hole, 80)
		_chips(at, normal, skins.rubble, 6)
		_puff(at + normal * 0.05, normal, Color(0.66, 0.6, 0.52), 9, 0.3)
		_sound("hit", at, 2.0)


func _break_lamp(lamp: Node3D, along: Vector3) -> void:
	for i in 14:
		_bit("glass%d" % (i % 9), skins.glass, lamp.position + Vector3(0, 1.0, 0) + _scatter(0.12), along * randf_range(0.5, 3.0) + _scatter(1.3))
	var stand := _rigid(parts.Stand.shape, DEBRIS, PALACE | DEBRIS)
	stand.mass = 6.0
	_mesh(stand, parts.Stand.mesh, null, Vector3.ZERO)
	stand.position = lamp.position + parts.Stand.at
	stand.linear_velocity = along * 0.8
	stand.angular_velocity = Vector3.UP.cross(along) * 1.6
	_keep(debris, stand, 130)
	_puff(lamp.position + Vector3(0, 1, 0), Vector3.UP, Color(0.35, 0.34, 0.33), 5, 0.2)
	_sound("glass", lamp.position + Vector3(0, 1, 0), 4.0)


func _break_vase(vase: Node3D, along: Vector3) -> void:
	for key: String in parts:
		if key.begins_with("shard"):
			var shard := _rigid(parts[key].shape, 0, PALACE | DEBRIS)
			var node := _mesh(shard, parts[key].mesh, null, Vector3.ZERO, SMALL)
			node.set_surface_override_material(0, vase.get_meta("skin"))
			shard.position = vase.position + parts[key].at
			shard.linear_velocity = along * randf_range(0.5, 2.0) + Vector3(parts[key].at.x, 0.4, parts[key].at.z) * 3.0 + _scatter(0.5)
			shard.angular_velocity = _scatter(5.0)
			_keep(small_bits, shard, 140)
	_puff(vase.position + Vector3(0, 0.5, 0), Vector3.UP * 0.3, Color(0.55, 0.38, 0.28), 6, 0.3)
	_sound("clay", vase.position + Vector3(0, 0.5, 0), 4.0)


func _scatter(amount: float) -> Vector3:
	return Vector3(randf_range(-amount, amount), randf_range(-amount, amount), randf_range(-amount, amount))


# Stone chips flying off a hit.
func _chips(at: Vector3, normal: Vector3, skin: Material, amount: int) -> void:
	for i in amount:
		var chip := _bit("rubble%d" % (i % 4), skin, at + normal * 0.04, normal * randf_range(0.8, 3.2) + _scatter(1.3))
		chip.get_child(1).scale = Vector3.ONE * randf_range(0.008, 0.04)


# Something too small for the voxels, but with its own shadow.
func _bit(part: String, skin: Material, at: Vector3, push: Vector3) -> RigidBody3D:
	var body := _rigid(skins.pebble if part.begins_with("rubble") else parts[part].shape, 0, PALACE)
	var node := _mesh(body, parts[part].mesh, skin, Vector3.ZERO, SMALL)
	body.position = at
	body.rotation = _scatter(PI)
	body.linear_velocity = push
	body.angular_velocity = _scatter(15.0)
	_keep(small_bits, body, 140)
	return body


func _rigid(shape: Shape3D, layer: int, mask: int) -> RigidBody3D:
	var body := RigidBody3D.new()
	var solid := CollisionShape3D.new()
	solid.shape = shape
	body.add_child(solid)
	body.collision_layer = layer
	body.collision_mask = mask
	body.physics_material_override = skins.bounce
	return body


# Adds a node to a list with a limit. The oldest one out of view goes first.
func _keep(list: Array[Node3D], node: Node3D, most: int) -> void:
	if node.get_parent() == null:
		add_child(node)
	list.append(node)
	if list.size() > most:
		var old := 0
		for i in list.size() / 2:
			if not cam.is_position_in_frustum(list[i].global_position):
				old = i
				break
		list[old].queue_free()
		list.remove_at(old)


func _puff(at: Vector3, push: Vector3, tint: Color, amount: int, size: float) -> void:
	var p := CPUParticles3D.new()
	p.mesh = skins.puff
	p.one_shot = true
	p.explosiveness = 0.95
	p.amount = amount
	p.lifetime = 0.9 + size
	p.direction = push
	p.spread = 40.0
	p.initial_velocity_min = 0.2 + push.length() * 0.3
	p.initial_velocity_max = 0.5 + push.length() * 1.2
	p.damping_min = 1.5
	p.damping_max = 2.5
	p.gravity = Vector3(0, -0.15, 0)
	p.angle_min = -180.0
	p.angle_max = 180.0
	p.scale_amount_min = size * 1.5
	p.scale_amount_max = size * 3.0
	p.scale_amount_curve = skins.grow
	p.color = Color(tint * 0.7, 0.2)
	p.color_ramp = skins.fade
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	p.layers = SMALL
	p.position = at
	p.finished.connect(p.queue_free)
	add_child(p)
	p.emitting = true


# ---- Input and screen ----

func _process(delta: float) -> void:
	cooldown -= delta
	if reload > 0.0:
		reload -= delta
		if reload <= 0.0:
			_fill()
	if firing and kit.auto:
		_fire()
	if state == PLAY:
		story.tell(delta)
	_move_view(delta)
	_move_bullets(delta)
	hurt = move_toward(hurt, 0.0, delta * 0.9)
	var playing := state == PLAY
	cross.visible = playing
	shade.visible = not playing
	cross.modulate.a = (1.0 - aim) * 0.75
	red.modulate.a = maxf(hurt, 0.35 * (LIVES - lives) / LIVES if playing else 0.0)
	var rounds := "reloading" if reload > 0.0 else str(ammo) if spare[weapon] < 0 else "%d / %d" % [ammo, spare[weapon]]
	count.text = "%s   %s\n%d statues left\n%s\n%d of 5 pages" % [kit.name, rounds, _left(), "%d %s left" % [lives, "life" if lives == 1 else "lives"], story.read.size()] if playing else ""
	offer.text = story.offer() if playing else ""
	speech_time -= delta
	if speech_time <= 0.0:
		speech.text = ""
	if playing and partner.state == partner.DOWN and speech_time <= 0.0:
		var near := partner.position.distance_to(player.position) < 2.0
		speech.text = ("Hold E to help Hale up" + ".".repeat(int(partner.help * 4.0))) if near else "Hale is down. %d seconds until he turns to stone" % ceili(partner.stone)
	smooth_ms = lerpf(smooth_ms, _gpu_ms(), 0.05)
	info.text = "%s   %s resolution (F)   GPU %.1f ms   %d fps" % [MODES[mode], "full" if get_viewport().scaling_3d_scale == 1.0 else "74%", smooth_ms, Engine.get_frames_per_second()]


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		var speed := lerpf(0.0022, 0.0014, aim)
		if state == READ:
			return
		look.x -= event.relative.x * speed
		look.y = clampf(look.y - event.relative.y * speed, -1.45, 1.45)
		turn = (turn + event.relative).limit_length(90.0)
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT:
		aiming = event.pressed
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		firing = event.pressed and state == PLAY
		if firing:
			_fire()
	elif event is InputEventMouseButton and event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		var next := weapon
		for i in WEAPONS.size() - 1:
			next = posmod(next + (1 if event.button_index == MOUSE_BUTTON_WHEEL_DOWN else -1), WEAPONS.size())
			if owned[next]:
				break
		_switch(next)
	elif event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_1, KEY_2, KEY_3: _switch(event.keycode - KEY_1)
			KEY_F1, KEY_F2, KEY_F3, KEY_F4: _set_mode(event.keycode - KEY_F1)
			KEY_E: _use()
			KEY_R: _reload()
			KEY_V: voice_on = not voice_on
			KEY_F: _set_full(get_viewport().scaling_3d_scale < 1.0)
			KEY_ENTER, KEY_KP_ENTER:
				if state == READ:
					_use()
				elif state != PLAY:
					_start()
			KEY_ESCAPE:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
				get_tree().change_scene_to_file("res://main.tscn")


func _load_sound(kind: String) -> void:
	sounds[kind] = []
	for file: String in [kind, kind + "0", kind + "1", kind + "2"]:
		if ResourceLoader.exists("res://game/%s.wav" % file):
			sounds[kind].append(load("res://game/%s.wav" % file))


# The partner talks: a subtitle and, if Windows has an English voice, speech.
func _say(line: String, seconds := 2.5) -> void:
	speech.text = line
	speech_time = seconds
	if voice != "" and voice_on:
		DisplayServer.tts_stop()
		if line != "":
			DisplayServer.tts_speak(line, voice, 70, 0.75, 1.25)


# Plays one of the takes of a sound, at a place or, without one, in the player's ears.
func _sound(kind: String, at: Variant = null, louder := 0.0, pitch := 0.0) -> void:
	var speaker: Node = AudioStreamPlayer.new() if at == null else AudioStreamPlayer3D.new()
	speaker.stream = sounds[kind].pick_random()
	speaker.volume_db = louder
	speaker.pitch_scale = pitch if pitch > 0.0 else randf_range(0.92, 1.08)
	add_child(speaker)
	if at != null:
		speaker.unit_size = 7.0
		speaker.global_position = at
	speaker.finished.connect(speaker.queue_free)
	speaker.play()


# ---- Building ----

# The benchmark's plain materials get stone and marble patterns. Their average color stays the same.
func _dress_palace() -> void:
	for key: String in materials:
		var m: StandardMaterial3D = materials[key]
		m.uv1_scale = Vector3(0.5, 0.5, 1.0) # repeats every 2 m, half a floor tile
		if key in ["stone", "warm"]:
			m.albedo_texture = load("res://game/stone.png")
			m.normal_enabled = true
			m.normal_texture = load("res://game/stone_normal.png")
			m.normal_scale = 0.7
		elif not key in ["red", "blue"]:
			m.roughness_texture = load("res://game/marble_rough.png")
			if key == "marble":
				m.albedo_texture = load("res://game/marble.png")
			elif key == "dark":
				m.albedo_texture = load("res://game/marble_dark.png")
				m.albedo_color = Color(0.56, 0.53, 0.53)


func _load_parts() -> void:
	for file: String in ["statue_pieces", "props", "gun"]:
		var scene: Node = load("res://game/%s.glb" % file).instantiate()
		for node in scene.get_children():
			var part := { mesh = node.mesh, at = node.position, shape = null }
			if file != "gun":
				part.shape = node.mesh.create_convex_shape(true, true)
			parts[str(node.name)] = part
		scene.free()
	for i in WEAPONS.size():
		var scene: Node = load("res://game/%s.glb" % WEAPONS[i].file).instantiate()
		var mesh: Mesh = scene.get_node("Magazine").mesh
		parts["Magazine%d" % i] = { mesh = mesh, at = Vector3.ZERO, shape = mesh.create_convex_shape(true, true) }
		scene.free()
	var pebble := SphereShape3D.new()
	pebble.radius = 0.012
	skins.pebble = pebble
	skins.bounce = PhysicsMaterial.new()
	skins.bounce.bounce = 0.18
	skins.bounce.friction = 0.8
	skins.rubble = _matte(Color(0.72, 0.66, 0.57), 0.95)
	skins.glass = _matte(Color(0.75, 0.68, 0.55), 0.12)
	skins.glazes = [_matte(Color(0.10, 0.30, 0.38), 0.22), _matte(Color(0.55, 0.22, 0.10), 0.4), _matte(Color(0.80, 0.76, 0.68), 0.25)]
	var dust := StandardMaterial3D.new()
	dust.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	dust.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	dust.vertex_color_use_as_albedo = true
	dust.albedo_texture = load("res://game/puff.png")
	dust.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	dust.billboard_keep_scale = true
	dust.proximity_fade_enabled = true
	dust.proximity_fade_distance = 0.2
	var quad := QuadMesh.new()
	quad.material = dust
	skins.puff = quad
	skins.grow = Curve.new()
	skins.grow.add_point(Vector2(0, 0.35))
	skins.grow.add_point(Vector2(1, 1.0))
	skins.fade = Gradient.new()
	skins.fade.set_color(0, Color.WHITE)
	skins.fade.set_color(1, Color(1, 1, 1, 0))


func _lamp(at: Vector3) -> void:
	var globe := _matte(Color(1.0, 0.8, 0.55), 0.3)
	globe.emission_enabled = true
	globe.emission = Color.from_hsv(randf_range(0.065, 0.10), randf_range(0.42, 0.58), 1.0)
	globe.emission_energy_multiplier = 11.0
	var body := _prop(at, 0.2, 1.28)
	body.set_meta("lamp", true)
	_mesh(body, parts.Stand.mesh, null, parts.Stand.at)
	_mesh(body, parts.Globe.mesh, globe, parts.Globe.at).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func _vase(at: Vector3, number: int) -> void:
	var body := _prop(at, 0.28, 1.0)
	body.rotation.y = 0.0
	body.set_meta("skin", skins.glazes[number % 3])
	_mesh(body, parts.Vase.mesh, skins.glazes[number % 3], parts.Vase.at)


func _prop(at: Vector3, radius: float, height: float) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.collision_layer = PROPS
	var shape := CylinderShape3D.new()
	shape.radius = radius
	shape.height = height
	var solid := CollisionShape3D.new()
	solid.shape = shape
	solid.position.y = height / 2.0
	body.add_child(solid)
	body.position = at
	add_child(body)
	props.append(body)
	return body


func _build_gun() -> void:
	for w: Dictionary in WEAPONS:
		var g: Node3D = load("res://game/%s.glb" % w.file).instantiate()
		cam.add_child(g)
		guns.append(g)
		for node: MeshInstance3D in g.find_children("*", "MeshInstance3D", true, false):
			node.layers = SMALL
			_add_grain(node)
	gun = guns[0]
	left_home = gun.get_node("LeftHand").position
	var glare := StandardMaterial3D.new()
	glare.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	glare.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	glare.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	glare.cull_mode = BaseMaterial3D.CULL_DISABLED
	glare.albedo_color = Color(4, 4, 4)
	glare.albedo_texture = load("res://game/flash.png")
	var quad := QuadMesh.new()
	quad.size = Vector2(0.16, 0.16)
	spark = _mesh(gun, quad, glare, Vector3(0, 0.031, -0.185), SMALL)
	spark.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	flash.position = Vector3(0, 0.05, -0.28)
	flash.light_color = Color(1.0, 0.72, 0.4)
	flash.light_energy = 2.5
	flash.omni_range = 9.0
	flash.shadow_enabled = true
	flash.light_bake_mode = Light3D.BAKE_DISABLED # gone before it could bounce
	gun.add_child(flash)
	_hold(0)


# Gives leather and cloth a fine grain.
func _add_grain(node: MeshInstance3D) -> void:
	for i in node.mesh.get_surface_count():
		var skin := node.mesh.surface_get_material(i) as StandardMaterial3D
		if skin and skin.resource_name in ["glove", "leather", "sleeve", "vest"]:
			skin.uv1_triplanar = true
			skin.uv1_scale = Vector3.ONE * (9.0 if skin.resource_name in ["glove", "leather"] else 5.0)
			skin.normal_enabled = true
			skin.normal_texture = load("res://game/stone_normal.png")


# Rounded body parts behind the camera, for the shadow.
func _build_figure() -> void:
	player.add_child(figure)
	for part: Array in [ # center, radius, length, tilt around x and z
			[Vector3(0, 1.63, 0.06), 0.105, 0.26, 0.0, 0.0], [Vector3(0, 1.46, 0.09), 0.06, 0.2, 0.0, 0.0],
			[Vector3(-0.09, 1.18, 0.10), 0.135, 0.62, 0.0, 0.0], [Vector3(0.09, 1.18, 0.10), 0.135, 0.62, 0.0, 0.0], [Vector3(0, 1.42, 0.10), 0.075, 0.44, 0.0, PI / 2],
			[Vector3(-0.11, 0.5, 0.10), 0.085, 1.0, 0.06, 0.0], [Vector3(0.11, 0.5, 0.10), 0.085, 1.0, -0.06, 0.0],
			[Vector3(-0.11, 0.05, 0.04), 0.05, 0.28, PI / 2, 0.0], [Vector3(0.11, 0.05, 0.04), 0.05, 0.28, PI / 2, 0.0]]:
		var shape := CapsuleMesh.new()
		shape.radius = part[1]
		shape.height = part[2]
		var node := _mesh(figure, shape, null, part[0], SMALL)
		node.rotation = Vector3(part[3], 0, part[4])
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY


func _build_hud(layer: CanvasLayer) -> void:
	var fade := GradientTexture2D.new()
	fade.gradient = Gradient.new()
	fade.gradient.set_color(0, Color(0.4, 0, 0, 0))
	fade.gradient.set_color(1, Color(0.4, 0, 0, 0.85))
	fade.gradient.set_offset(0, 0.45)
	fade.fill = GradientTexture2D.FILL_RADIAL
	fade.fill_from = Vector2(0.5, 0.5)
	fade.fill_to = Vector2(1.0, 0.95)
	red.texture = fade
	red.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	red.mouse_filter = Control.MOUSE_FILTER_IGNORE
	red.modulate.a = 0.0
	layer.add_child(red)
	shade.color = Color(0, 0, 0, 0.55)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(shade)
	cross.size = Vector2(4, 4)
	cross.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	cross.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(cross)
	for item: Array in [[title, 64, Control.PRESET_CENTER_TOP], [note, 26, Control.PRESET_CENTER], [speech, 28, Control.PRESET_CENTER_BOTTOM], [offer, 28, Control.PRESET_CENTER_BOTTOM], [count, 28, Control.PRESET_BOTTOM_RIGHT], [info, 16, Control.PRESET_TOP_LEFT]]:
		var label: Label = item[0]
		label.add_theme_font_size_override("font_size", item[1])
		label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.8))
		label.add_theme_constant_override("shadow_outline_size", 6)
		label.grow_horizontal = Control.GROW_DIRECTION_BOTH
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		layer.add_child(label)
		label.set_anchors_and_offsets_preset(item[2], Control.PRESET_MODE_MINSIZE, 24)
	title.offset_top = 150
	offer.offset_top -= 90
	offer.offset_bottom -= 90
	story.paper.move_to_front()
	note.grow_vertical = Control.GROW_DIRECTION_BOTH
	speech.grow_vertical = Control.GROW_DIRECTION_BEGIN
	count.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	count.grow_vertical = Control.GROW_DIRECTION_BEGIN
	count.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	info.grow_horizontal = Control.GROW_DIRECTION_END


func _mesh(parent: Node, mesh: Mesh, skin: Material, at: Vector3, layer := 1) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.mesh = mesh
	node.material_override = skin
	node.layers = layer
	node.position = at
	parent.add_child(node)
	return node


func _matte(color: Color, rough := 0.8) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = rough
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
func _solids() -> StaticBody3D:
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
	return body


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
