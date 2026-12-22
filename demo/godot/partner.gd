extends CharacterBody3D
## The player's partner: a soldier who follows, watches the other way, shoots at statues that come close and warns
## about them. Statues ignore his gaze, only the player's freezes them. When one strikes him he needs help, or he
## turns to stone. The body is a set of stiff parts, posed here every frame, so there is no skeleton to import.

const SMALL := 2 # same render layer as the gun: shadows and bounce light, but no voxel updates while he moves
const WAIST := 1.045
const THIGH := 0.43
const SHIN := 0.475
const HELP_TIME := 1.8
const STONE_TIME := 22.0

enum { READY, DOWN, STONE }

var game: Node3D
var state := READY
var target: Object # the statue he is fighting
var heading := 0.0 # yaw of the gun and chest
var pitch := -0.5
var hips_yaw := 0.0
var stride := 0.0
var walk := 0.0
var fallen := 0.0 # 0 upright, 1 on his knees
var help := 0.0
var stone := 0.0
var wait := 2.0
var quiet := 0.0
var rounds := 12
var reload := 0.0
var kick := 0.0
var clock := 0.0
var going := false
var part := {}
var gun: Node3D
var spark: MeshInstance3D
var flash := OmniLight3D.new()
var rock: StandardMaterial3D


func setup(owner_game: Node3D) -> void:
	game = owner_game
	collision_layer = 0
	collision_mask = game.PALACE | game.PROPS
	game._capsule(self, 0.3, 1.75)
	var scene: Node = load("res://game/partner.glb").instantiate()
	for side: String in ["", "Left", "Right"]:
		for node in scene.get_children():
			if (side == "") == (str(node.name) in ["Torso", "Hips", "Head"]):
				part[side + node.name] = game._mesh(self, node.mesh, null, Vector3.ZERO, SMALL)
	scene.free()
	gun = load("res://game/gun.glb").instantiate()
	add_child(gun)
	for node: MeshInstance3D in find_children("*", "MeshInstance3D", true, false):
		node.layers = SMALL
		game._add_grain(node)
	spark = game.spark.duplicate()
	spark.visible = false
	gun.add_child(spark)
	flash.position = Vector3(0, 0.05, -0.28)
	flash.light_color = Color(1.0, 0.72, 0.4)
	flash.light_energy = 2.5
	flash.omni_range = 9.0
	flash.light_bake_mode = Light3D.BAKE_DISABLED
	flash.visible = false
	gun.add_child(flash)
	rock = game.materials.marble.duplicate()
	rock.uv1_triplanar = true
	rock.roughness = 0.8


func reset(at: Vector3) -> void:
	position = at
	velocity = Vector3.ZERO
	state = READY
	target = null
	heading = 0.0
	hips_yaw = 0.0
	fallen = 0.0
	help = 0.0
	wait = 2.0
	quiet = 3.0
	rounds = 12
	reload = 0.0
	going = false
	for node: MeshInstance3D in find_children("*", "MeshInstance3D", true, false):
		if node != spark:
			node.material_override = null


# A statue got him.
func strike() -> void:
	state = DOWN
	stone = STONE_TIME
	help = 0.0
	target = null
	game._sound("hurt", position + Vector3.UP, 2.0)
	game._say("I'm hit! Help me up!")


func _physics_process(delta: float) -> void:
	if game == null or game.state != game.PLAY or state == STONE:
		return
	quiet -= delta
	if state == DOWN:
		velocity = Vector3.ZERO
		walk = 0.0
		_need_help(delta)
		return
	_look_out(delta)
	_follow(delta)
	velocity.y -= game.GRAVITY * delta
	move_and_slide()


func _need_help(delta: float) -> void:
	stone -= delta
	var near: bool = game.player.position.distance_to(position) < 2.0
	help = help + delta if near and Input.is_physical_key_pressed(KEY_E) else 0.0
	if help >= HELP_TIME:
		state = READY
		wait = 1.0
		game._say("Thanks. Stay close.")
	elif stone <= 0.0:
		petrify()
		game._sound("crumble", position + Vector3.UP, 2.0)
		game._say("")


func petrify() -> void:
	state = STONE
	for node: MeshInstance3D in find_children("*", "MeshInstance3D", true, false):
		if node != spark:
			node.material_override = rock


# Picks the nearest hunting statue in sight, shoots it, and warns when it moves.
func _look_out(delta: float) -> void:
	var eye := position + Vector3(0, 1.6, 0)
	var nearest := 24.0
	target = null
	for s in game.statues:
		if s.awake and s.hits < game.STATUE_HITS:
			var there: Vector3 = s.body.position + Vector3(0, 1.8, 0)
			var away := minf(eye.distance_to(there), game.player.position.distance_to(s.body.position))
			if away < nearest and game.get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(eye, there, game.PALACE)).is_empty():
				nearest = away
				target = s
	var want := Vector2(game.look.x + PI + 0.7 * sin(clock * 0.5), -0.55) # no target: watch the player's back, gun low
	if target:
		var to: Vector3 = target.body.position + Vector3(0, 1.8, 0) - eye
		want = Vector2(atan2(-to.x, -to.z), atan2(to.y, Vector2(to.x, to.z).length()))
		if target.sound.playing and nearest < 13.0 and quiet <= 0.0:
			quiet = 5.0
			_warn(target.body.position)
	var turn := wrapf(want.x - heading, -PI, PI)
	heading += clampf(turn, -4.0 * delta, 4.0 * delta)
	pitch = move_toward(pitch, want.y if reload <= 0.0 else -0.8, 2.5 * delta)
	wait -= delta
	if reload > 0.0:
		reload -= delta
		if reload <= 0.0:
			rounds = 12
			game._sound("mag_in", position + Vector3.UP * 1.3)
	elif rounds == 0:
		reload = 2.6
		game._sound("mag_out", position + Vector3.UP * 1.3)
		if quiet < 3.0:
			quiet = 3.0
			game._say("Reloading!")
	elif target and wait <= 0.0 and absf(turn) < 0.05 and absf(want.y - pitch) < 0.05 and not _player_in_the_way():
		_fire()


func _warn(from: Vector3) -> void:
	var to: Vector3 = from - game.player.position
	var side := wrapf(atan2(-to.x, -to.z) - game.look.x, -PI, PI)
	game._say("It's moving! Look ahead!" if absf(side) < PI / 4 else "Behind you!" if absf(side) > PI * 0.75 else "On your left!" if side > 0.0 else "On your right!")


func _player_in_the_way() -> bool:
	var to: Vector3 = game.player.position - position
	to.y = 0.0
	var ahead := Vector3(-sin(heading), 0, -cos(heading))
	var along := to.dot(ahead)
	return along > 0.0 and (to - ahead * along).length() < 0.8


func _fire() -> void:
	rounds -= 1
	wait = randf_range(2.1, 3.3)
	kick = 1.0
	var muzzle := spark.global_position
	var to: Vector3 = target.body.position + Vector3(0, 1.8, 0) - muzzle
	game._shoot(muzzle, (to.normalized() + game._scatter(0.075)).normalized(), false, 2)
	spark.rotation.z = randf() * TAU
	game._sound("shot", muzzle, 2.0, randf_range(0.93, 0.97))


# Stays a few steps from the player, out of their line of fire.
func _follow(delta: float) -> void:
	var to: Vector3 = game.player.position - position
	var flat := Vector3(to.x, 0, to.z)
	var ahead := Vector3(-sin(game.look.x), 0, -cos(game.look.x))
	var side := Vector3(-ahead.z, 0, ahead.x)
	var goal: Vector3 = game.player.position - ahead * 1.3 + side * (1.4 if flat.dot(side) < 0.0 else -1.4)
	var in_view := flat.length() < 6.0 and (-flat).normalized().dot(ahead) > 0.93
	if flat.length() > 3.4 or flat.length() < 0.9 or in_view:
		going = true
	elif Vector2(goal.x - position.x, goal.z - position.z).length() < 0.5 or flat.length() < 2.4 and not in_view and flat.length() > 1.2:
		going = false
	var wish := Vector3.ZERO
	if going:
		wish = game._route(position, goal) * clampf(flat.length() * 1.6, 2.4, 7.0)
	if flat.length() < 4.0 and target and target.body.position.distance_to(position) < 3.0: # back off
		var back: Vector3 = position - target.body.position
		wish = game._route(position, position + Vector3(back.x, 0, back.z).normalized() * 2.0) * 3.2
	velocity.x = move_toward(velocity.x, wish.x, 20.0 * delta)
	velocity.z = move_toward(velocity.z, wish.z, 20.0 * delta)
	var speed := Vector2(velocity.x, velocity.z).length()
	var before := stride
	stride += speed * delta / (0.75 + 0.16 * speed) * 0.5
	if floori(stride * 2.0) != floori(before * 2.0) and speed > 0.5:
		game._sound("step", position, -8.0)
	walk = move_toward(walk, minf(speed / 2.0, 1.0), delta * 5.0)


# ---- Pose ----

func _process(delta: float) -> void:
	if game == null or state == STONE:
		return
	clock += delta
	kick = move_toward(kick, 0.0, delta * 7.0)
	flash.visible = kick > 0.75
	spark.visible = flash.visible
	gun.get_node("Slide").position.z = 0.036 * clampf(kick * 2.0 - 0.8, 0.0, 1.0)
	fallen = move_toward(fallen, 1.0 if state == DOWN else 0.0, delta * 2.2)
	_pose(delta)


func _pose(delta: float) -> void:
	var low := smoothstep(0.0, 1.0, fallen)
	var speed := Vector3(velocity.x, 0, velocity.z)
	# Hips turn toward the way he walks, or its opposite when he walks backward, but not far from the gun.
	var want := heading
	if speed.length() > 0.4:
		var off := wrapf(atan2(-speed.x, -speed.z) - heading, -PI, PI)
		if absf(off) > PI * 0.6:
			off = wrapf(off + PI, -PI, PI)
		want = heading + clampf(off, -0.9, 0.9)
	hips_yaw += wrapf(want - hips_yaw, -PI, PI) * minf(delta * 7.0, 1.0)
	var hips := Basis(Vector3.UP, hips_yaw)
	var chest := Basis(Vector3.UP, hips_yaw + clampf(wrapf(heading - hips_yaw, -PI, PI), -1.1, 1.1))
	var beat := stride * TAU
	var breath := sin(clock * (1.6 + 1.5 * low))
	var waist := Vector3(0, WAIST - 0.03 * walk - 0.022 * walk * cos(beat * 2.0) - 0.47 * low, 0) + hips.x * 0.018 * walk * sin(beat)
	_place("Hips", waist, hips * Basis(Vector3.BACK, 0.05 * walk * sin(beat)))
	var lean := 0.10 + 0.012 * speed.length() * walk + 0.42 * low + 0.012 * breath
	var spine := chest * Basis(Vector3.RIGHT, -lean) * Basis(Vector3.UP, -0.07 * walk * sin(beat))
	_place("Torso", waist, spine)

	for i in 2:
		var s := -1.0 if i == 0 else 1.0
		var name_: String = ["Left", "Right"][i]
		var hip := waist + hips * Vector3(s * 0.092, -0.13, 0)
		# Standing: one foot ahead. Walking: 60% of each step on the ground, then swung forward.
		var foot := hips * Vector3(s * 0.13, 0, s * 0.13)
		var t := fposmod(stride + 0.5 * i, 1.0)
		var reach := speed.normalized() * (0.75 + 0.16 * speed.length()) * 0.30 * 2.0
		var swing := clampf((t - 0.6) / 0.4, 0.0, 1.0)
		var along := lerpf(0.5, -0.5, t / 0.6) if t < 0.6 else lerpf(-0.5, 0.5, smoothstep(0.0, 1.0, swing))
		var stepping := hips.x * s * 0.095 + reach * along + Vector3(0, (0.09 + 0.02 * speed.length()) * sin(PI * swing), 0)
		foot = foot.lerp(stepping, walk).lerp(hips * Vector3(s * 0.13, 0.10, 0.47), low)
		_limb(name_ + "Thigh", name_ + "Shin", hip, foot, -hips.z - Vector3(0, low, 0))

	# The gun swings around the chest: up when aiming, low when watching, on the ground side when hurt.
	var aim := chest * Basis(Vector3.RIGHT, lerpf(pitch, -1.15, low) + 0.10 * kick + 0.01 * breath)
	aim = aim * Basis(Vector3.BACK, -0.5 * smoothstep(0.0, 0.3, reload) if reload > 0.0 else 0.0)
	var center := waist + spine * Vector3(0.0, 0.36, -0.02)
	gun.transform = Transform3D(aim, center + aim * Vector3(0.02, 0.05 - 0.004 * walk * absf(sin(beat)), -0.57 + 0.03 * kick))
	_reach("LeftUpperArm", waist + spine * Vector3(-0.185, 0.39, 0.01), gun.transform * Vector3(-0.205, -0.205, 0.365))
	_reach("RightUpperArm", waist + spine * Vector3(0.185, 0.39, 0.01), gun.transform * Vector3(0.066, -0.175, 0.385))
	var gaze := chest * Basis(Vector3.RIGHT, lerpf(pitch * 0.35 - 0.02, -0.55, low))
	if target == null and low == 0.0:
		gaze = gaze * Basis(Vector3.UP, 0.35 * sin(clock * 0.8))
	_place("Head", waist + spine * Vector3(0, 0.49, 0.0), gaze)


func _place(name_: String, at: Vector3, turn: Basis) -> void:
	part[name_].transform = Transform3D(turn, at)


# Bends a leg so that it goes from its joint to the foot, with the knee toward `forward`.
func _limb(upper: String, lower: String, from: Vector3, to: Vector3, forward: Vector3) -> void:
	var d := to - from
	var length := clampf(d.length(), 0.12, THIGH + SHIN - 0.004)
	d = d.normalized()
	var side := forward.cross(d).normalized()
	var out := d.cross(side)
	var along := (THIGH * THIGH - SHIN * SHIN + length * length) / (2.0 * length)
	var knee := from + d * along + out * sqrt(maxf(THIGH * THIGH - along * along, 0.0))
	_place(upper, from, _hang(knee - from, out))
	_place(lower, knee, _hang(from + d * length - knee, out))


# The part's length follows the distance, which only changes a little.
func _reach(name_: String, from: Vector3, to: Vector3) -> void:
	var turn := _hang(to - from, Vector3(sin(heading), -0.3, cos(heading)))
	_place(name_, from, turn * Basis.from_scale(Vector3(1, (to - from).length() / 0.30, 1)))


# Points a part's -Y along `down` and its -Z toward `front`.
func _hang(down: Vector3, front: Vector3) -> Basis:
	var y := -down.normalized()
	var x := front.cross(y).normalized() * -1.0
	return Basis(x, y, x.cross(y))
