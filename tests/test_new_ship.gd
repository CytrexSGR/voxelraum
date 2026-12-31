extends SceneTree
## "New ship" of creative mode (docs/plan-block-size.md): park the ship he leaves, fly another one, paste between sizes.
## Run: XDG_DATA_HOME=<scratch> godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_new_ship.gd

const DIR := "user://test_new_ship/"
const SHIPS := DIR + "ships/"
const PRINTS := DIR + "blueprints/"
## The child run of `_full_disk`: under `ulimit -f 1` no file grows past 1 KB.
const ChildProc := preload("res://tests/child_proc.gd")
const FULL_DISK := "--full-disk"

var _failed := 0
var _m: Main


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	SaveGame.dir_override = DIR
	ShipPark.dir_override = SHIPS
	BlueprintStore.dir_override = PRINTS
	if OS.get_cmdline_user_args().has(FULL_DISK):
		await _park_on_full_disk()
		return
	_clean()
	await _campaign()
	await _boot(GameState.new_creative(1))
	await _sizes()
	await _build_mode()
	await _bare_frame()
	await _hulls()
	await _places()
	await _refusals()
	_files()
	await _blueprints()
	await _ten_swaps()
	await _labels()
	await _own_file()
	await _full_disk()
	await _save_reload()
	await _deep()
	await _close()
	_clean()
	SaveGame.dir_override = ""
	ShipPark.dir_override = ""
	BlueprintStore.dir_override = ""
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _clean() -> void:
	for dir: String in [SHIPS, PRINTS, DIR + "blocker/", DIR]:
		var d := DirAccess.open(dir)
		if d == null:
			continue
		for f in d.get_files():
			d.remove(f)
		DirAccess.remove_absolute(dir)


func _boot(s: GameState) -> void:
	StartScreen.shown = true
	Main.boot_state = s
	_m = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_m)
	current_scene = _m
	await _frames(3)


func _close() -> void:
	current_scene = null
	_m.queue_free()
	await process_frame
	await process_frame
	Main.boot_state = null
	UiModal.reset()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame
		await process_frame


# --- helpers -------------------------------------------------------------------------------------

## The occupied cells of the design: what "the same ship" means.
func _cells(s: Ship) -> Dictionary:
	var g := s.design if s.design != null else s.grid
	var out := {}
	for i in g.cells.size():
		if g.cells[i] != 0:
			out[g.coords(i)] = [g.cells[i], g.rot[i], g.paint[i]]
	return out


func _cockpit(s: Ship) -> Vector3:
	return (s.cockpit_local - s.origin_offset) / s.voxel_size


func _click(text: String) -> bool:
	var b := _m.spawn_menu.button(text)
	if b == null:
		return false
	b.pressed.emit()
	await _frames(2)
	return true


## The "fly" button of the newest parked ship with blocks of `size` ("0.5 m", "2 m").
func _parked_button(size: String) -> String:
	for n in _m.spawn_menu.find_children("*", "Button", true, false):
		var b := n as Button
		if not b.is_queued_for_deletion() and b.text.contains(", %s blocks" % size):
			return b.text
	return ""


## Occupied cells of `a` whose centre lies in an occupied cell of another body of the system.
func _overlaps(a: Ship) -> int:
	var bodies: Array[Node] = _m.system.get_children()
	if not bodies.has(_m.station):
		bodies.append(_m.station)
	var hits := 0
	var g := a.grid
	var at: Array[Vector3] = []
	for i in g.cells.size():
		if g.cells[i] != 0:
			at.append(a.global_transform * (a.origin_offset + (Vector3(g.coords(i)) + Vector3(0.5, 0.5, 0.5)) * a.voxel_size))
	for n in bodies:
		var b := n as VoxelBody
		if b == null or b == a or b.grid == null or not b.is_inside_tree() or b.is_queued_for_deletion():
			continue
		var inv := b.global_transform.affine_inverse()
		for w in at:
			var c := Vector3i(((inv * w - b.origin_offset) / b.voxel_size).floor())
			if b.grid.get_at(c.x, c.y, c.z) != 0:
				hits += 1
	return hits


func _middle(s: Ship) -> Vector3:
	return s.global_transform * (s.origin_offset + Vector3(s.grid.sx, s.grid.sy, s.grid.sz) * s.voxel_size * 0.5)


func _count(type: String) -> int:
	var n := 0
	for c in root.find_children("*", "Node", true, false):
		var script := c.get_script() as Script
		if script != null and script.get_global_name() == type and not c.is_queued_for_deletion():
			n += 1
	return n


func _ships_in_system() -> int:
	var n := 0
	for c in _m.system.get_children():
		if c is Ship and (c as Ship).team == 0 and not c is Drone and not c.is_queued_for_deletion():   # neighbours fly here too
			n += 1
	return n


# --- campaign ------------------------------------------------------------------------------------

func _campaign() -> void:
	await _boot(GameState.new_game(1))
	_check("campaign: no spawn panel, so no 'My ship' tab", _m.spawn_menu == null)
	var p := _m.player
	var why := ShipPark.swap(_m, Blueprints.frame(), FactionKits.PLAYER)
	_check("campaign: a swap is refused", why != "" and _m.player == p and ShipPark.list().is_empty(), why)
	await _close()


# --- sizes ---------------------------------------------------------------------------------------

func _sizes() -> void:
	var first := _m.player
	# A painted, turned and damaged ship: it has to come back painted, turned and whole.
	var g := first.grid
	var i := g.first_of(Blocks.HULL)
	g.paint[i] = 3
	g.rot[i] = 2
	first.design.paint[i] = 3
	first.design.rot[i] = 2
	var cells := _cells(first)
	var cockpit := _cockpit(first)
	var blocks := first.design.count
	first.drop_cells(PackedInt32Array([g.index(g.coords(i).x, g.coords(i).y, g.coords(i).z)]))
	first.cargo = {Blocks.IRON: 7.0}
	_m.state.styles["ship"] = FactionKits.PIRATE
	BuildMode.apply_style(first, _m.state, "ship")
	var style := first.faction
	var spot := _middle(first)
	var drone: Variant = Drone.spawn(_m.system, first, "combat", first.global_transform.translated(Vector3(0, 40, 0)), Vector3.ZERO)

	var had_drone := is_instance_valid(drone)
	_m.spawn_menu.open("My ship")
	_check("tab: 'My ship' is the first one", (_m.spawn_menu.find_child("TabMy ship", true, false) as Node).get_index() == 0)
	_check("tab: the line says what he flies", _m.spawn_menu.fly_text().begins_with("You fly: ")
			and _m.spawn_menu.fly_text().contains("0.5 m blocks"), _m.spawn_menu.fly_text())
	await _click("2 m large")
	_check("2 m: 'My design' is there", await _click("My design"))
	var big := _m.player
	_check("2 m: the same cells in 2 m blocks", big != first and big.voxel_size == 2.0 and _cells(big) == cells
			and _cockpit(big).is_equal_approx(cockpit), "%s %d" % [big.voxel_size, big.design.count])
	_check("2 m: the old ship is gone and one ship is left", not is_instance_valid(first) and _ships_in_system() == 1,
			str(_ships_in_system()))
	_check("2 m: every holder has the new one", _m.ctrl.ship == big and _m.hud.ship == big and _m.cam.ship == big
			and _m.build.player == big and _m.station_panel.ship == big)
	_check("2 m: its drones went with it", had_drone and not is_instance_valid(drone))
	_check("2 m: the cargo moved over", (big.cargo.get(Blocks.IRON, 0.0) as float) == 7.0, str(big.cargo))
	_check("2 m: at rest where the old one was, or aside", _middle(big).distance_to(spot) < 200.0 and big.linear_velocity.length() < 0.01
			and _overlaps(big) == 0, "%.1f m, %d cells" % [_middle(big).distance_to(spot), _overlaps(big)])
	_check("2 m: the panel stays open", _m.spawn_menu.visible and _m.spawn_menu.fly_text().contains("2 m blocks"),
			_m.spawn_menu.fly_text())
	_check("2 m: the first ship is parked", ShipPark.list().size() == 1 and (ShipPark.list()[0]["voxel_size"] as float) == 0.5,
			str(ShipPark.list().size()))

	await _click("1 m")
	await _click("My design")
	_check("1 m: the same cells in 1 m blocks", _m.player.voxel_size == 1.0 and _cells(_m.player) == cells)
	_check("1 m: two are parked", ShipPark.list().size() == 2)

	_check("parked: the list names length and block size", _parked_button("0.5 m") != "", str(ShipPark.list().size()))
	await _click(_parked_button("0.5 m"))
	var back := _m.player
	_check("back: the first ship, cell by cell", back.voxel_size == 0.5 and _cells(back) == cells and back.grid.count == blocks
			and _cockpit(back).is_equal_approx(cockpit), "%d of %d" % [back.grid.count, blocks])
	_check("back: repaired", back.hp_lost == 0.0, str(back.hp_lost))
	_check("back: with its style", back.faction == style, "%d" % back.faction)

	# Three different ships exist (0.5, 1 and 2 m); leaving each again parks none twice.
	await _click("2 m large")
	await _click("My design")
	await _click(_parked_button("0.5 m"))
	await _click(_parked_button("2 m"))
	await _click(_parked_button("0.5 m"))
	_check("park twice: one entry per design", ShipPark.list().size() == 3, str(ShipPark.list().size()))
	_m.spawn_menu.close()


# --- build mode ----------------------------------------------------------------------------------

func _build_mode() -> void:
	_m.player.global_position = Vector3(0, 400, 900)
	await _frames(2)
	_check("build: entered", _m.build.enter())
	_m.spawn_menu.open("My ship")
	await _click("2 m large")
	await _click("My design")
	_check("build: still building, on the new ship", _m.build.active and _m.build.target == _m.player and _m.player.voxel_size == 2.0,
			"%s %s" % [_m.build.active, _m.player.voxel_size])
	_check("build: the panel is on top again", UiModal.top() == _m.spawn_menu)
	_m.spawn_menu.close()
	_m.build_panel.click("newship", 0)
	_check("build: the panel's 'New ship' opens the tab", _m.spawn_menu.visible and _m.spawn_menu.button("Bare frame") != null)
	_m.spawn_menu.close()
	_m.build.leave()


func _bare_frame() -> void:
	_m.spawn_menu.open("My ship")
	await _click("0.5 m fine")
	await _click("Bare frame")
	var s := _m.player
	_check("frame: opens build mode by itself", _m.build.active and _m.build.target == s and not _m.spawn_menu.visible
			and not UiModal.is_open())
	_m.build.leave()
	for vs: float in [0.5, 1.0, 2.0]:
		var bp := Blueprints.frame()
		bp["voxel_size"] = vs
		var why := ShipPark.swap(_m, bp, FactionKits.PLAYER)
		s = _m.player
		var g := s.grid
		var mirrored := true
		for i in g.cells.size():
			var c := g.coords(i)
			if g.cells[i] != 0 and g.get_at(g.sx - 1 - c.x, c.y, c.z) == 0:
				mirrored = false
		var lasers := Modules.anchors(g, Blocks.LASER)
		var free := not lasers.is_empty()
		for a in lasers:
			var at := g.coords(a)
			var m := Vector3(at) + Vector3(0.5, 0.5, 0.5) + Modules.muzzle(g.cells[a], g.rot[a])
			var z := floori(m.z)
			while z >= 0:
				free = free and g.get_at(floori(m.x), floori(m.y), z) == 0
				z -= 1
		var cock := Vector3i(_cockpit(s).floor())
		var sees := true
		for z in range(cock.z, -1, -1):
			sees = sees and g.get_at(cock.x, cock.y, z) in [0, Blocks.GLASS]
		_check("frame %s m: symmetric, one piece of each" % vs, why == "" and mirrored and s.voxel_size == vs
				and Modules.anchors(g, Blocks.THRUSTER).size() == 1 and g.count_of(Blocks.THRUSTER_M) == 1
				and lasers.size() == 1 and g.count_of(Blocks.CARGO_M) == 1 and g.count_of(Blocks.LIGHT) >= 2
				and g.count_of(Blocks.CORE) > 0 and g.count_of(Blocks.GLASS) > 0 and s.cargo_cap > 0.0, why)
		_check("frame %s m: the muzzle and the cockpit look out" % vs, free and sees, "%s %s" % [free, sees])
		_m.ctrl.process_mode = Node.PROCESS_MODE_DISABLED
		s.cmd_thrust = Vector3(0, 0, 1)
		await _frames(30)
		# Only that it moves: how briskly a big one does is the drive scale's business (tests of the block size).
		_check("frame %s m: it flies" % vs, s.linear_velocity.length() > 0.05, str(s.linear_velocity))
		s.cmd_thrust = Vector3.ZERO
		s.linear_velocity = Vector3.ZERO
		_m.ctrl.process_mode = Node.PROCESS_MODE_INHERIT


# --- class hulls ---------------------------------------------------------------------------------

func _hull_button(c: ShipClassDef) -> String:
	return "%s, %s m" % [c.display_name, str(c.voxel_size).trim_suffix(".0")]

func _hulls() -> void:
	var cls: ShipClassDef = null
	for c in ShipClasses.all():
		if c.turrets > 0:
			cls = c
			break
	_m.spawn_menu.open("My ship")
	var faction := Factions.all()[0]
	await _click(faction.display_name)
	_check("hull: a button per class, each naming its block size", ShipClasses.all().all(func(c: ShipClassDef) -> bool:
		return _m.spawn_menu.button(_hull_button(c)) != null))
	await _click("2 m large")   # a hull keeps its own size whatever is picked
	await _click(_hull_button(cls))
	_m.spawn_menu.close()
	await _frames(3)
	var s := _m.player
	_check("hull: it is his own ship", s.team == 0 and s.faction_id == "" and s.faction == FactionKits.PLAYER
			and s.voxel_size == cls.voxel_size, "%d %s %d %s" % [s.team, s.faction_id, s.faction, s.voxel_size])
	_check("hull: it flies", s.alive and s.n_thrusters > 0)
	var turrets := _m.player_turrets
	_check("hull: its turrets are the player's", turrets != null and turrets.owner_body == s and turrets.team == s.team
			and s.find_children("TurretSystem", "", false, false).size() == 1)
	_eyes()


## First person looks out of every hull he can take; an eye that already does stays where it is.
func _eyes() -> void:
	var start := Blueprints.player()
	_check("eye: the start ship keeps its own",
			ShipPark.eye(start["grid"] as VoxelGrid, start["cockpit"] as Vector3) == (start["cockpit"] as Vector3))
	var buried := PackedStringArray()
	for c in ShipClasses.all():
		for f in Factions.all():
			var bp := Fleet.blueprint(c.id, f.id, 1)
			var g := bp["grid"] as VoxelGrid
			if not _sees(g, ShipPark.eye(g, bp["cockpit"] as Vector3)):
				buried.append("%s %s" % [c.id, f.id])
	_check("eye: every class hull sees ahead", buried.is_empty(), ", ".join(buried))
	var holed := PackedStringArray()
	for c in ShipClasses.all():
		for f in Factions.all():
			var bp := Fleet.blueprint(c.id, f.id, 1)
			var g := bp["grid"] as VoxelGrid
			var n := _holes(g, ShipPark.eye(g, bp["cockpit"] as Vector3))
			if n > 0:
				holed.append("%s %s %d" % [c.id, f.id, n])
	_check("eye: no ray of the lower view looks through the own hull", holed.is_empty(), ", ".join(holed))
	_m.spawn_menu.open("My ship")
	_m.spawn_menu.button(_hull_button(ShipClasses.get_def("cruiser"))).pressed.emit()
	_m.spawn_menu.close()
	_check("eye: the cruiser he flies sees ahead", _sees(_m.player.grid, _cockpit(_m.player)), str(_cockpit(_m.player)))


## Nothing straight ahead of `eye`, apart from the pane it sits in (seen from inside, a pane is not drawn).
func _sees(g: VoxelGrid, eye: Vector3) -> bool:
	var at := Vector3i(eye.floor())
	var z := at.z
	while z >= 0 and g.get_at(at.x, at.y, z) == Blocks.GLASS:
		z -= 1
	while z >= 0:
		if g.get_at(at.x, at.y, z) != 0:
			return false
		z -= 1
	return true


## Rays of the lower half of the first-person view that pass a pane into a hull cell. The mesher builds no face
## between two solid cells, and a pane seen from inside is not drawn: such a ray looks through the hull.
func _holes(g: VoxelGrid, eye: Vector3) -> int:
	var solid := VoxelMesher.solid_table()
	var holes := 0
	for i in 12:
		for k in 8:
			var d := Vector3(lerpf(-1.3, 1.3, i / 11.0), lerpf(-0.02, -0.75, k / 7.0), -1.0).normalized()
			var prev := Vector3i(eye.floor())
			var t := 0.0
			while t < 120.0:
				t += 0.02
				var c := Vector3i((eye + d * t).floor())
				if c == prev:
					continue
				var was := g.get_at(prev.x, prev.y, prev.z)
				var id := g.get_at(c.x, c.y, c.z)
				prev = c
				if id != 0 and solid[id] != 0 and id != Blocks.GLASS:
					if was == Blocks.GLASS:
						holes += 1
					break
				if was == 0 and id == Blocks.GLASS:
					break
	return holes


# --- places --------------------------------------------------------------------------------------

func _places() -> void:
	var frame := Blueprints.frame()
	ShipPark.swap(_m, frame, FactionKits.PLAYER)
	# Right beside the home station, then in the middle of a rock: the 2 m ship must end up clear of both.
	_m.player.global_position = _m.station.global_position + _m.station.global_basis.x * 6.0
	var rock := _m.system.rocks[0] as VoxelBody
	for what: String in ["station", "rock"]:
		if what == "rock":
			_m.player.global_position = rock.global_position
		var at := _middle(_m.player)
		var basis := _m.player.global_basis
		var bp := Blueprints.frame()
		bp["voxel_size"] = 2.0
		var why := ShipPark.swap(_m, bp, FactionKits.PLAYER)
		var moved := _middle(_m.player).distance_to(at)
		_check("place: clear of the %s" % what, why == "" and _overlaps(_m.player) == 0, "%s %d cells" % [why, _overlaps(_m.player)])
		_check("place: close by and facing the same way", moved < 300.0 and _m.player.global_basis.is_equal_approx(basis),
				"%.1f m" % moved)
	_m.player.global_position = Vector3(0, 600, 900)
	var free := _middle(_m.player)
	ShipPark.swap(_m, Blueprints.frame(), FactionKits.PLAYER)
	_check("place: in free space the middle stays", _middle(_m.player).distance_to(free) < 0.01,
			str(_middle(_m.player).distance_to(free)))


# --- refusals, files -----------------------------------------------------------------------------

func _refused(name: String) -> void:
	var p := _m.player
	var parked := ShipPark.list().size()
	var why := ShipPark.swap(_m, Blueprints.player(), FactionKits.PLAYER)
	_check("refused: " + name, why != "" and _m.player == p and ShipPark.list().size() == parked, why)


func _refusals() -> void:
	_m.player.is_escape = true
	_refused("in the escape shuttle")
	_m.player.is_escape = false
	_m.jump.state = JumpController.State.CHARGE
	_refused("while a jump charges")
	_m.jump.state = JumpController.State.IDLE
	_m.player.alive = false
	_refused("without a living ship")
	_m.player.alive = true

	DirAccess.make_dir_recursive_absolute(DIR + "blocker/")
	var f := FileAccess.open(DIR + "blocker/file", FileAccess.WRITE)
	f.store_string("x")
	f.close()
	ShipPark.dir_override = DIR + "blocker/file/ships/"
	var p := _m.player
	_m.spawn_menu.open("My ship")
	await _click("Bare frame")
	_check("failed write: nothing is swapped and the panel says why", _m.player == p and is_instance_valid(p)
			and _m.spawn_menu.visible and not _m.build.active and _m.spawn_menu.status_text().contains("park"),
			_m.spawn_menu.status_text())
	_m.spawn_menu.close()
	ShipPark.dir_override = SHIPS


func _files() -> void:
	var good := ShipPark.list().size()
	var bad: Dictionary = {"garbage": "{nope", "list": "[1]", "empty": "{}",
		"grid": JSON.stringify({"ship": {"grid": {"size": [3, 3, 3], "cells": "xx"}, "voxel_size": 0.5}}),
		"type": JSON.stringify({"ship": {"grid": 5, "design": "a"}})}
	for name: String in bad:
		var f := FileAccess.open(SHIPS + name + ".json", FileAccess.WRITE)
		f.store_string(bad[name] as String)
		f.close()
	_check("damaged: skipped, no crash", ShipPark.list().size() == good, "%d of %d" % [ShipPark.list().size(), good])
	_check("parked: newest first", good > 1 and (ShipPark.list()[0]["saved"] as float) >= (ShipPark.list()[1]["saved"] as float))
	_m.spawn_menu.open("My ship")
	var rows := ShipPark.list().size()
	var x := _m.spawn_menu.button("x")
	x.pressed.emit()
	_check("delete: the first click asks", ShipPark.list().size() == rows and _m.spawn_menu.button("Delete?") != null)
	_m.spawn_menu.button("Delete?").pressed.emit()
	_check("delete: the second click removes", ShipPark.list().size() == rows - 1, str(ShipPark.list().size()))
	_m.spawn_menu.close()


# --- blueprints ----------------------------------------------------------------------------------

func _print(name: String, voxel: float, kind: String) -> String:
	var bp := Blueprints.shuttle()
	var clip := VoxelClip.from_region(bp["grid"] as VoxelGrid, Vector3i.ZERO, Vector3i(8, 4, 10))
	clip.voxel_size = voxel
	clip.kind = kind
	BlueprintStore.save(clip, name)
	return BlueprintStore.user_dir() + BlueprintStore.slug(name) + BlueprintStore.EXT


func _blueprints() -> void:
	var ship := _print("Big flyer", 2.0, "ship")
	var old := _print("Old flyer", 0.5, "")
	var post := _print("Small post", 0.5, "station")
	var block := _print("Old block", 1.0, "")
	_check("kind: survives the file", BlueprintStore.load_clip(post).kind == "station" and BlueprintStore.load_clip(post).rotated_y(1).kind == "station"
			and BlueprintStore.load_clip(post).mirrored(1).kind == "station")
	var ids: Array = _m.spawner.hulls().map(func(h: Dictionary) -> String: return h["id"])
	_check("kind: ships fly, stations do not", ids.has(ship) and ids.has(old) and not ids.has(post) and not ids.has(block), str(ids))
	var bp := _m.spawner.own_blueprint(ship)
	_check("enemy: a blueprint flies with its block size, as his own design", (bp["voxel_size"] as float) == 2.0 and bp["own_design"] as bool,
			str(bp.get("voxel_size")))
	var mine := _m.spawner.own_blueprint(Spawner.MY_SHIP)
	_check("enemy: 'My ship' too", (mine["voxel_size"] as float) == _m.player.voxel_size and mine["own_design"] as bool)
	_m.spawn_menu.open("My ship")
	_check("tab: flying blueprints are listed", _m.spawn_menu.button("Big flyer") != null and _m.spawn_menu.button("Small post") == null)
	await _click("Big flyer")
	_check("tab: a blueprint becomes his ship", _m.player.voxel_size == 2.0 and _m.player.grid.count_of(Blocks.CORE) > 0)
	_m.spawn_menu.close()

	_m.player.global_position = Vector3(0, 400, 900)
	_m.build.enter()
	var b := _m.build.target_bounds()
	var clip := _m.build.copy_box(b[0], b[1])
	_check("kind: a copy of a ship is a ship", clip != null and clip.kind == "ship")
	_m.build.leave()


# --- what the panel says -------------------------------------------------------------------------

## Buttons of the parked ships ("18 m, 0.5 m blocks, 1 295 blocks").
func _rows() -> PackedStringArray:
	var out := PackedStringArray()
	for n in _m.spawn_menu.find_children("*", "Button", true, false):
		var b := n as Button
		if not b.is_queued_for_deletion() and b.text.contains(" m blocks, "):
			out.append(b.text)
	return out


func _empty_park() -> void:
	for e in ShipPark.list():
		ShipPark.remove(e["path"] as String)


## A block on top of the hull, placed as build mode does it.
func _add_block(s: Ship) -> void:
	var g := s.grid
	for i in g.cells.size():
		var up := g.coords(i) + Vector3i.UP
		if g.cells[i] == Blocks.HULL and g.get_at(up.x, up.y, up.z) == 0:
			var cells: Array[Vector3i] = [up]
			s.place_cells(cells, PackedByteArray([Blocks.HULL]), PackedByteArray([0]), PackedByteArray([0]))
			s.rebuild_stats()
			return


func _labels() -> void:
	ShipPark.swap(_m, Blueprints.player(), FactionKits.PLAYER)
	# Blocks past the nose: the grid grows by more than the ship.
	var s := _m.player
	var z := s.grid.sz
	var nose := Vector3i.ZERO
	for i in s.grid.cells.size():
		if s.grid.cells[i] != 0 and s.grid.coords(i).z < z:
			nose = s.grid.coords(i)
			z = nose.z
	var cells: Array[Vector3i] = []
	for k in range(1, z + 2):
		cells.append(nose - Vector3i(0, 0, k))
	var shift := s.ensure_bounds(cells[-1], cells[-1])
	for k in cells.size():
		cells[k] += shift
	var ids := PackedByteArray()
	ids.resize(cells.size())
	ids.fill(Blocks.HULL)
	var zero := PackedByteArray()
	zero.resize(cells.size())
	s.place_cells(cells, ids, zero, zero)
	s.rebuild_stats()
	var built := s.built_m
	_check("length: the grid is longer than the ship", s.length_m() > built + 1.0, "%.1f %.1f" % [s.length_m(), built])
	_m.spawn_menu.open("My ship")
	var shown := str(roundi(built)) if is_equal_approx(built, roundf(built)) else "%.1f" % built
	_check("length: 'You fly' names the ship", _m.spawn_menu.fly_text().begins_with("You fly: %s m," % shown), _m.spawn_menu.fly_text())
	_empty_park()
	ShipPark.swap(_m, Blueprints.frame(), FactionKits.PLAYER)
	var parked := ShipPark.list()
	_check("length: the parked entry names the ship", parked.size() == 1 and is_equal_approx(parked[0]["length_m"] as float, built),
			"%s %.1f" % [parked.size(), built])

	# Going back says so.
	_m.spawn_menu.open("My ship")
	await _click(_rows()[0])
	_check("back: the status says it is the parked one", _m.spawn_menu.status_text() == "Back in your parked ship", _m.spawn_menu.status_text())

	_m.spawn_menu.open("Ship")
	_check("spawn tab: no second 'My ship' button", _m.spawn_menu.button("Copy of my ship") != null
			and _m.spawn_menu.find_children("*", "Button", true, false).filter(func(n: Node) -> bool:
				return (n as Button).text == "My ship" and not n.is_queued_for_deletion()).size() == 1)
	_m.spawn_menu.close()

	# A grid the save codec cannot read back is not parked, and so not swapped away.
	var long := VoxelGrid.new(GridCodec.MAX_DIM + 1, 3, 3)
	long.set_at(1, 1, 1, Blocks.CORE, 128)
	var huge := _m.spawn_ship_here({"grid": long, "voxel_size": 0.5, "cockpit": Vector3(1.5, 1.5, 1.5), "own_design": true}, 0,
			Transform3D(Basis.IDENTITY, Vector3(0, 3000, 0)))
	var before := ShipPark.list().size()
	var why := ShipPark.park(_m, huge)
	_check("too large: refused with a reason", why.contains("too large") and ShipPark.list().size() == before, why)
	huge.get_parent().remove_child(huge)
	huge.queue_free()
	await _frames(2)


# --- the file of the ship he flies ---------------------------------------------------------------

func _own_file() -> void:
	var frame := Blueprints.frame()
	frame["voxel_size"] = 1.0
	ShipPark.swap(_m, Blueprints.player(), FactionKits.PLAYER)
	ShipPark.swap(_m, frame, FactionKits.PLAYER)
	_empty_park()
	ShipPark.swap(_m, Blueprints.player(), FactionKits.PLAYER)   # the frame is parked, a new start ship flown
	_m.spawn_menu.open("My ship")
	await _click(_parked_button("1 m"))   # the start ship is parked, he flies the frame again
	_check("own file: the ship he flies is not listed", _rows().size() == 1 and _parked_button("1 m") == "", str(_rows()))
	for round in 3:
		_add_block(_m.player)
		await _click(_parked_button("0.5 m"))
		_add_block(_m.player)
		await _click(_parked_button("1 m"))
	_check("own file: edits leave no old copies", _rows().size() == 1 and ShipPark.list().size() == 2,
			"%s, %d files" % [_rows(), ShipPark.list().size()])
	_check("own file: the edits are kept", (ShipPark.list().map(func(e: Dictionary) -> int: return e["blocks"] as int) as Array).has(_m.player.design.count),
			str(_m.player.design.count))

	# The link survives saving and loading.
	_m.spawn_menu.close()
	_m.save.quick_save()
	var state := SaveGame.read(SaveGame.path_of("quick_creative"))
	await _close()
	await _boot(state)
	_add_block(_m.player)
	_m.spawn_menu.open("My ship")
	_check("own file: after loading it is still not listed", _rows().size() == 1, str(_rows()))
	await _click(_parked_button("0.5 m"))
	_check("own file: after loading it is overwritten, not doubled", ShipPark.list().size() == 2, str(ShipPark.list().size()))
	_m.spawn_menu.close()


# --- a full disk ---------------------------------------------------------------------------------

## A write error only shows when the file is closed: the good parked file must survive it. A child process with a file
## size limit of 1 KB plays the full disk.
func _full_disk() -> void:
	_empty_park()
	var frame := Blueprints.frame()
	ShipPark.swap(_m, frame, FactionKits.PLAYER)
	_empty_park()
	ShipPark.park(_m, _m.player)
	var path := ShipPark.list()[0]["path"] as String
	var good := FileAccess.get_file_as_bytes(path)
	# A script file, because OS.execute with captured output goes through sh, which would eat the quotes and the $0.
	var script := ProjectSettings.globalize_path(DIR + "full_disk.sh")
	var sh := FileAccess.open(script, FileAccess.WRITE)
	sh.store_string("trap '' XFSZ\nulimit -f 1\nexec \"$1\" --headless --audio-driver Dummy --fixed-fps 60 --path \"$2\""
			+ " --script tests/test_new_ship.gd -- " + FULL_DISK + "\n")
	sh.close()
	var out: Array = []
	var code := OS.execute("bash", [script, OS.get_executable_path(), ProjectSettings.globalize_path("res://")], out, true)
	var text := "\n".join(PackedStringArray(out))
	_check("full disk: parking says it failed", code == 0, "exit %d %s" % [code, text.right(600)])
	var errors := ChildProc.script_errors(text)
	_check("full disk: no script error in the child's output", errors == "", errors)
	_check("full disk: the good file stays", FileAccess.get_file_as_bytes(path) == good and not FileAccess.file_exists(path + ".tmp"),
			"%d -> %d bytes" % [good.size(), FileAccess.get_file_as_bytes(path).size()])


func _park_on_full_disk() -> void:
	await _boot(GameState.new_creative(1))
	var s := _m.spawn_ship_here(Blueprints.frame().merged({"own_design": true}), 0, Transform3D(Basis.IDENTITY, Vector3(0, 3000, 0)))
	var why := ShipPark.park(_m, s)
	print("full disk: '", why, "'")
	quit(0 if why != "" else 1)


# --- leaks, saving -------------------------------------------------------------------------------

func _ten_swaps() -> void:
	ShipPark.swap(_m, Blueprints.player(), FactionKits.PLAYER)
	var big := Blueprints.player()
	big["voxel_size"] = 2.0
	ShipPark.swap(_m, big, FactionKits.PLAYER)
	ShipPark.swap(_m, Blueprints.player(), FactionKits.PLAYER)
	await _frames(90)
	var before := [_count("Ship"), _count("TurretSystem"), _count("ShieldSystem"), _count("HangarSystem"), _count("ShipWeapons")]
	var nodes := get_node_count()
	for k in 10:
		var bp := Blueprints.player()
		bp["voxel_size"] = 2.0 if k % 2 == 0 else 0.5
		ShipPark.swap(_m, bp, FactionKits.PLAYER)
		await _frames(2)
	await _frames(90)
	var after := [_count("Ship"), _count("TurretSystem"), _count("ShieldSystem"), _count("HangarSystem"), _count("ShipWeapons")]
	_check("ten swaps: no extra ship, turret, shield", after == before, "%s -> %s" % [before, after])
	_check("ten swaps: no extra nodes", get_node_count() <= nodes + 2, "%d -> %d" % [nodes, get_node_count()])


func _save_reload() -> void:
	var bp := Blueprints.frame()
	bp["voxel_size"] = 2.0
	ShipPark.swap(_m, bp, FactionKits.PLAYER)
	var cells := _cells(_m.player)
	_m.save.quick_save()
	var state := SaveGame.read(SaveGame.path_of("quick_creative"))
	await _close()
	_check("save: written", state != null)
	if state == null:
		await _boot(GameState.new_creative(1))
		return
	await _boot(state)
	_check("reload: still the 2 m ship", _m.player.voxel_size == 2.0 and _cells(_m.player) == cells, str(_m.player.voxel_size))


## A capital straight to the last ring: every lane open, the whole galaxy on the map, the drive reaches it at once.
func _deep() -> void:
	var st := _m.state
	var gal := st.galaxy
	_m.spawn_menu.open("My ship")
	await _click(_hull_button(ShipClasses.get_def("capital")))
	_m.spawn_menu.close()
	await _frames(3)
	_check("deep: the capital has a jump drive", _m.player.has_jump_drive())
	var shut := gal.links.filter(func(l: Dictionary) -> bool:
		return not gal.lane_open(l, st) or GalaxyMap.lane_style(l, st) != GalaxyMap.LaneStyle.OPEN)
	var plain := GameState.new_game(1)
	var plain_shut := plain.galaxy.links.filter(func(l: Dictionary) -> bool: return not plain.galaxy.lane_open(l, plain))
	_check("deep: every lane is open in creative, not in a campaign", shut.is_empty() and not plain_shut.is_empty(),
			"%d shut, campaign %d" % [shut.size(), plain_shut.size()])
	_check("deep: the map shows the whole galaxy, a campaign's does not", GalaxyMap.known_systems(st).size() == gal.systems.size()
			and GalaxyMap.known_systems(plain).size() < gal.systems.size())
	var deep := gal.systems[0]
	for s in gal.systems:
		if s.ring > deep.ring and not st.visited.has(s.id):
			deep = s
	st.jump_cooldown_until = st.world_time + 100.0
	_check("deep: unvisited, far and with a hot drive", gal.distance_ly(st.current_system, deep.id) > Tuning.g().jump_drive_range_ly
			and _m.jump.can_jump(deep.id) == "", "ring %d: %s" % [deep.ring, _m.jump.can_jump(deep.id)])
	_check("deep: the jump starts", _m.jump.start_jump(deep.id))
	for _i in 2400:
		if _m.jump.state == JumpController.State.IDLE:
			break
		await physics_frame
	_check("deep: the capital arrives whole", st.current_system == deep.id and _m.player.alive
			and _m.player.grid.count == _m.player.design.count, "system %d" % st.current_system)
