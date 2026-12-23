extends Node3D
## The story of the palace: supply crates of the first team with rifles and pages to read, two of its members turned
## to stone, what the partner says between fights, and the endings. The last page explains the rules of the game.

const REACH := 1.9
const OPENING := "Six soldiers went into Corvane Palace to find a missing sculptor. Nobody came out.\nTonight it's you and Sergeant Hale.\n\nThe statues only move while you are not looking. Hale's eyes do not stop them, and nobody knows why.\nBreak all eight before they strike you three times. The first team left rifles, and five pages that explain it."
# Where it lies, its turn, the rifle on it, and the text. The last one lies on the stairs without a crate.
const PAGES := [
	[Vector3(2.7, 0, 9.2), 0.35, 1, "First team, field notes", "Staring at them does nothing. Cole kept his eyes on one the whole time and it walked right up to him.\n\nOne touch. He was stone before he hit the floor.\n\nBullets crack them. We left an M4A1-S here and an AK-47 on the far side of the fountain. Whoever comes after us will need both."],
	[Vector3(-3.9, 0, -12.0), -0.3, 2, "Bill from Ivo Maren, sculptor", "To the Duke of Corvane, for the courtyard:\n\nNine figures, marble and gilded bronze.\n\nYour Grace asked that they look alive. I know only one way to do that. Please do not ask me where the models went."],
	[Vector3(12.9, 0, -5.6), 1.45, 0, "The housekeeper's diary", "I stood guard with a lamp all night. I looked straight at the one by the stairs, and still it came.\n\nThen the ninth walked in from the garden and turned its face to the others, and every one of them stopped.\n\nThey hold still for their own kind. Only for their own kind."],
	[Vector3(-12.9, 0, 8.0), 1.7, 0, "Ivo Maren, last letter", "The ninth is my best work. It has warm hands, and it asks me questions. It thinks it is a person.\n\nWhen it touches someone the others have struck, the stone leaves them.\n\nTonight I opened the gate and let it go. I hope it never learns what it is. I hope it never comes back."],
	[Vector3(0.7, 1.93, 16.4), 0.2, -1, "Order of the Duke, never sent", "Eight stand in the courtyard. The ninth place is empty.\n\nThey do not hunt out of hate. They are looking for the one that left, and they will go through everybody in this house until it comes home.\n\nIf it ever does, let it look at its hands."],
]
const HALE := { # by the number of broken statues
	0: ["Hale here. I've got your back.", "Funny. I stare at them and they keep coming. You look, and they stop."],
	1: ["One down. It's hollow. There's dust in there. Like bones."],
	3: ["That soldier by the wall. That's Cole. I trained him."],
	5: ["They walk past me to get to you. Did you notice that?"],
	7: ["Last one. Then we go home."],
}

var game: Node3D
var spots: Array[Node3D] = [] # one for each page
var rifles: Array[Node3D] = []
var read := {}
var near := -1
var lines: Array[String] = []
var told := -1
var pause := 0.0
var paper := ColorRect.new()
var heading := Label.new()
var body := Label.new()
var foot := Label.new()


# Crates block the way, so this runs before the walkable ground is mapped.
func setup(owner_game: Node3D, solid: StaticBody3D, screen: CanvasLayer) -> void:
	game = owner_game
	var scene: Node = load("res://game/crate.glb").instantiate()
	for page: Array in PAGES:
		var spot := Node3D.new()
		spot.position = page[0]
		spot.rotation.y = page[1]
		add_child(spot)
		var sheet: MeshInstance3D = game._mesh(spot, scene.get_node("Page").mesh, null, Vector3(0.12, 0, 0.09), game.SMALL)
		sheet.name = "Page"
		var rifle: Node3D = null
		if page[2] < 0:
			sheet.position = Vector3(0, -0.335, 0)
		else:
			game._mesh(spot, scene.get_node("Crate").mesh, null, Vector3.ZERO)
			var shape := BoxShape3D.new()
			shape.size = Vector3(0.8, 0.34, 0.44)
			game._shape(solid, shape, page[0] + Vector3(0, 0.17, 0))
			solid.get_child(-1).rotation.y = page[1]
		if page[2] > 0:
			rifle = Node3D.new()
			rifle.position = Vector3(0.02, 0.362, -0.02)
			rifle.basis = Basis(Vector3.UP, PI / 2) * Basis(Vector3.BACK, PI / 2)
			spot.add_child(rifle)
			var model: Node = load("res://game/%s.glb" % game.WEAPONS[page[2]].file).instantiate()
			for part: String in ["Body", "Slide", "Magazine", "Trigger"]:
				game._mesh(rifle, model.get_node(part).mesh, null, Vector3.ZERO, game.SMALL)
			model.free()
		spots.append(spot)
		rifles.append(rifle)
	scene.free()
	_build_paper(screen)


# Two of the first team, still where they were struck.
func place_first_team() -> void:
	for pose: Array in [[Vector3(-1.6, 0, -11.6), 0.5, 1.0], [Vector3(13.1, 0, 1.7), 1.2, 0.0]]:
		var man: CharacterBody3D = load("res://partner.gd").new()
		add_child(man)
		man.setup(game)
		man.collision_layer = game.PALACE
		man.position = pose[0]
		man.heading = pose[1]
		man.hips_yaw = pose[1]
		man.pitch = 0.05
		man.fallen = pose[2]
		man._pose(0.0)
		man.petrify()


func reset() -> void:
	read.clear()
	lines.clear()
	told = -1
	pause = 2.0
	near = -1
	for i in PAGES.size():
		spots[i].get_node("Page").visible = true
		if rifles[i]:
			rifles[i].visible = true


func tell(delta: float) -> void:
	near = -1
	for i in PAGES.size():
		if not read.has(i) and game.player.position.distance_to(PAGES[i][0]) < REACH:
			near = i
	var down: int = game.statues.size() - game._left()
	if down > told:
		told = down
		lines.assign(HALE.get(down, []))
	pause -= delta
	if not lines.is_empty() and pause <= 0.0 and game.speech_time <= 0.0 and game.partner.state == game.partner.READY:
		game._say(lines.pop_front(), 4.5)
		game.partner.quiet = maxf(game.partner.quiet, 3.0)
		pause = 7.0


# What the bottom of the screen offers, if anything.
func offer() -> String:
	if near < 0:
		return ""
	return "E    take the %s and read the page" % game.WEAPONS[PAGES[near][2]].name if PAGES[near][2] > 0 else "E    read the page"


func open() -> bool:
	if near < 0:
		return false
	var page: Array = PAGES[near]
	read[near] = true
	spots[near].get_node("Page").visible = false
	if page[2] > 0:
		rifles[near].visible = false
		game._own(page[2])
	heading.text = page[3]
	body.text = page[4]
	foot.text = "Page %d of %d        E to close" % [read.size(), PAGES.size()]
	paper.visible = true
	game._sound("page")
	near = -1
	return true


func close() -> void:
	paper.visible = false
	if read.size() == PAGES.size():
		lines.assign(["You've gone quiet. What does it say?"])
		pause = 1.0


func ending(won: bool) -> Array[String]:
	var stone: bool = game.partner.state == game.partner.STONE
	if not won:
		return ["THE NINTH PLACE IS FULL", "One touch turns a man to stone. You took three, and you did not turn.\nThey carried you gently to the empty plinth, and stood around you, and were still."]
	if read.size() < PAGES.size():
		return ["THE PALACE IS QUIET", ("Hale is stone. You walk out alone." if stone else "\"That's eight,\" Hale says. \"The bill said nine.\"")
				+ "\nYou still don't know why they stopped when you looked.\n\n%d of %d pages found" % [read.size(), PAGES.size()]]
	return ["YOU ARE THE NINTH", "They stopped for you because they knew you. They only ever wanted you to come home.\n"
			+ ("You lay a warm hand on Hale's shoulder. Slowly, the stone lets him go." if stone else "Hale looks at the dust, then at your hands. He lowers his gun. \"Come on,\" he says. \"Let's get you out of here.\"")]


func _build_paper(screen: CanvasLayer) -> void:
	paper.color = Color(0.84, 0.78, 0.64)
	paper.set_anchors_preset(Control.PRESET_CENTER)
	paper.offset_left = -330
	paper.offset_right = 330
	paper.offset_top = -300
	paper.offset_bottom = 300
	paper.visible = false
	screen.add_child(paper)
	for item: Array in [[heading, 32, 40, 90], [body, 25, 120, 520], [foot, 18, 545, 580]]:
		var label: Label = item[0]
		label.add_theme_font_size_override("font_size", item[1])
		label.add_theme_color_override("font_color", Color(0.14, 0.10, 0.07))
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.position = Vector2(50, item[2])
		label.size = Vector2(560, item[3] - item[2])
		paper.add_child(label)
