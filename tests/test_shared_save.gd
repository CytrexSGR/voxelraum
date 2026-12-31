extends SceneTree
## Saving the lasting world (docs/plan-server.md, sections 5 and 6, lane A): `shared` in GameState and SaveGame,
## version 2 for a world and 1 for a campaign, `Realm` to and from a dictionary, the home design read back, F9 and R,
## the committed example world.
## `SharedWorld` is lane B's: a stub node of that name stands in for it, so only the save side is proven here.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_shared_save.gd

const EXAMPLE := "res://tests/data/world_v2.json"

var _failed := 0
var _main: Main
var _dir := ""


## Stands in for lane B's node: hands `SaveGame.capture()` what it is told to.
class StubWorld extends SharedWorld:
	var d: Dictionary = {}

	func _enter_tree() -> void:
		pass

	func _ready() -> void:
		pass

	func _process(_delta: float) -> void:
		pass

	func _physics_process(_delta: float) -> void:
		pass

	func _exit_tree() -> void:
		pass

	func to_dict() -> Dictionary:
		return d


func _check(what: String, ok: Variant, reason := "") -> void:
	if ok:
		print("PASS ", what)
	else:
		print("FAIL ", what, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	_dir = OS.get_user_data_dir().path_join("test_shared_save")
	_wipe()
	SaveGame.dir_override = _dir
	_test_state()
	_test_realm()
	_test_refusals()
	await _test_game_round_trip()
	await _test_design()
	await _test_restart_and_load()
	await _test_example_world()
	await _test_world_folder()
	await _test_clock_back()
	_wipe()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _wipe() -> void:
	DirAccess.make_dir_recursive_absolute(_dir)
	for f in DirAccess.get_files_at(_dir):
		DirAccess.remove_absolute(_dir.path_join(f))


## A folder that holds a world takes nothing else: the inspector's way to the title screen led to a New game that
## replaced the world.
func _test_world_folder() -> void:
	_wipe()
	await _boot(_world_state())
	_stub(_shared())
	_check("world folder: the world saves", _main.save.write("auto") == OK, SaveGame.last_error)
	await MpBoot.free_main(_main)
	var sum := FileAccess.get_sha256(SaveGame.path_of("auto"))
	for creative: bool in [false, true]:
		var st := GameState.new_game(3)
		st.creative = creative
		await _boot(st)
		for slot: String in ["auto", "creative", "quick", "quick_creative"]:
			_check("world folder: a %s save to %s is refused" % ["creative" if creative else "campaign", slot],
				_main.save.write(slot) != OK and SaveGame.last_error.contains("world"), SaveGame.last_error)
		await MpBoot.free_main(_main)
	_check("world folder: the world file is as it was", FileAccess.get_sha256(SaveGame.path_of("auto")) == sum)
	_check("world folder: and nothing came beside it", not FileAccess.file_exists(SaveGame.path_of("creative"))
		and not FileAccess.file_exists(SaveGame.path_of("quick")))


## The PC clock set back: the newer autosave still wins over an older F5 save.
func _test_clock_back() -> void:
	_wipe()
	await _boot(_world_state())
	_stub(_shared())
	_main.state.credits = 100
	_check("clock back: F5", _main.save.write("quick") == OK, SaveGame.last_error)
	_main.state.credits = 900
	_check("clock back: autosave", _main.save.write("auto") == OK, SaveGame.last_error)
	await MpBoot.free_main(_main)
	OS.execute("touch", ["-d", "2000-01-01", ProjectSettings.globalize_path(SaveGame.path_of("auto"))])
	var newest := SaveGame.newest_of(false)
	_check("clock back: the autosave is still the newest", newest == SaveGame.path_of("auto"), newest)
	var st := SaveGame.read(newest)
	_check("clock back: with what was saved last", st != null and is_equal_approx(st.credits, 900.0),
		SaveGame.last_error if st == null else str(st.credits))
	_wipe()


# --- helpers ----------------------------------------------------------------------------------

## As a save file would hand it back.
static func _json(v: Variant) -> Variant:
	return JSON.parse_string(JSON.stringify(v))


## Equal after a trip through JSON (numbers come back as floats), key order aside.
static func _same(a: Variant, b: Variant) -> bool:
	return JSON.stringify(_json(a), "", true) == JSON.stringify(_json(b), "", true)


static func _realms() -> Array:
	return [
		{"id": "local", "name": "You", "kind": "human", "patron": "", "ship": {}, "tally": {}, "quota": {},
			"seen_unix": 1766660000.0, "asked": {}},
		{"id": "agent:ada", "name": "Ada", "kind": "agent", "patron": "",
			"ship": {"class": "miner", "seed": 7, "cargo": {"2": 12.5}, "pos": [10.0, 4.0, -30.0]},
			"tally": {"stahl": 84.0}, "quota": {"from": 3600.0, "units": 250.0}, "seen_unix": 1766660100.0,
			"asked": {"do": "guard", "until": 4800.0}},
	]


static func _shared() -> Dictionary:
	return {"v": 1, "realms": _realms(), "rocks": [], "news": [{"t_unix": 1.0, "who": "agent:ada", "k": "delivered", "n": 3.0, "item": "stahl"}]}


static func _world_state(seed_value := 5) -> GameState:
	var s := GameState.new_game(seed_value)
	s.shared = {"v": 1}
	return s


func _boot(state: GameState) -> void:
	StartScreen.shown = true
	Main.boot_state = state
	SaveGame.dir_override = _dir
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await _settle()


func _settle() -> void:
	for i in 10:
		await physics_frame
	await process_frame
	if current_scene is Main:
		_main = current_scene as Main
		_main.raid.peaceful = true


## The world's node: lane B's real one is taken out (after the merge), the stub put in.
func _stub(d: Dictionary) -> StubWorld:
	var old := _main.get_node_or_null(^"SharedWorld")
	if old != null:
		_main.remove_child(old)
		old.queue_free()
	var w := StubWorld.new()
	w.name = "SharedWorld"
	w.d = d
	_main.add_child(w)
	return w


func _version_of(slot: String) -> int:
	var v: Variant = JSON.parse_string(FileAccess.get_file_as_string(SaveGame.path_of(slot)))
	return int((v as Dictionary).get("version", 0) as float) if v is Dictionary else 0


func _keys_of(slot: String) -> Array:
	var v: Variant = JSON.parse_string(FileAccess.get_file_as_string(SaveGame.path_of(slot)))
	return (v as Dictionary).keys() if v is Dictionary else []


# --- GameState ----------------------------------------------------------------------------------

func _test_state() -> void:
	var s := GameState.new_game(3)
	var d := s.to_dict()
	_check("campaign: version 1 and no 'shared' key", _same(d["version"], 1) and not d.has("shared"), "%s %s" % [d["version"], d.has("shared")])
	s.shared = _shared()
	d = s.to_dict()
	_check("world: version 2", _same(d["version"], 2), str(d["version"]))
	_check("world: to_dict holds shared", d.has("shared") and _same(d["shared"], s.shared))
	var file := _json(d) as Dictionary
	_check("world: the file has the shape a load needs", GameState.check_shape(file) == "", GameState.check_shape(file))
	var back := GameState.from_dict(file)
	_check("world: shared comes back", _same(back.shared, s.shared), JSON.stringify(back.shared).left(200))
	_check("world: shared.v comes back as a whole number", typeof(back.shared.get("v")) == TYPE_INT, str(typeof(back.shared.get("v"))))
	_check("campaign: loads with empty shared", GameState.from_dict(_json(GameState.new_game(3).to_dict()) as Dictionary).shared.is_empty())


func _test_refusals() -> void:
	var s := _world_state()
	var good := _json(s.to_dict()) as Dictionary
	var cases := {
		"version 2 without a world": func(d: Dictionary) -> void: d.erase("shared"),
		"version 2 with an empty world": func(d: Dictionary) -> void: d["shared"] = {},
		"version 3": func(d: Dictionary) -> void: d["version"] = 3,
		"shared.v 2": func(d: Dictionary) -> void: d["shared"] = {"v": 2},
	}
	for name: String in cases:
		var d := good.duplicate(true)
		(cases[name] as Callable).call(d)
		var why := GameState.check_shape(d)
		# `SaveGame.read` keeps off the .bak for exactly this beginning.
		_check("refused as newer: " + name, why.begins_with("save file version") and why.contains("newer"), why)
	var bad := good.duplicate(true)
	bad["shared"] = "nothing"
	_check("refused: shared is not a dictionary", GameState.check_shape(bad) == "field 'shared' has the wrong type", GameState.check_shape(bad))

	var f := FileAccess.open(SaveGame.path_of("auto"), FileAccess.WRITE)
	var newer := good.duplicate(true)
	newer["shared"] = {"v": 2}
	f.store_string(JSON.stringify(newer))
	f.close()
	f = FileAccess.open(SaveGame.path_of("auto") + ".bak", FileAccess.WRITE)
	f.store_string(JSON.stringify(good))
	f.close()
	_check("a newer world is refused, the older .bak is not loaded instead", SaveGame.read(SaveGame.path_of("auto")) == null
			and SaveGame.last_error.contains("newer"), SaveGame.last_error)
	f = FileAccess.open(SaveGame.path_of("auto"), FileAccess.WRITE)
	f.store_string(JSON.stringify(good))
	f.close()
	_check("peek tells a world", SaveGame.peek(SaveGame.path_of("auto")).get("world") is bool and SaveGame.peek(SaveGame.path_of("auto"))["world"] as bool, str(SaveGame.peek(SaveGame.path_of("auto"))))
	f = FileAccess.open(SaveGame.path_of("auto"), FileAccess.WRITE)
	f.store_string(JSON.stringify(GameState.new_game(3).to_dict()))
	f.close()
	_check("peek tells a campaign", SaveGame.peek(SaveGame.path_of("auto")).get("world") is bool and not (SaveGame.peek(SaveGame.path_of("auto"))["world"] as bool), str(SaveGame.peek(SaveGame.path_of("auto"))))
	_wipe()


# --- Realm --------------------------------------------------------------------------------------

func _test_realm() -> void:
	var r := Realm.new()
	r.id = "agent:ada"
	r.display_name = "Ada"
	r.kind = "agent"
	r.patron = "local"
	r.ship = {"class": "miner", "seed": 7, "cargo": {Blocks.IRON: 12.5}, "pos": [1.0, 2.0, 3.0]}
	r.tally = {Economy.STEEL: 84.0}
	r.quota = {"from": 3600.0, "units": 250.0}
	r.seen_unix = 1766660100.0
	r.asked = {"do": "guard", "until": 4800.0}
	var d := r.to_dict()
	var back := Realm.from_dict(_json(d) as Dictionary) if not d.is_empty() else null
	_check("realm: comes back from a save", back != null)
	if back == null:
		return
	_check("realm: id, name, kind, patron", back.id == r.id and back.display_name == "Ada" and back.kind == "agent" and back.patron == "local",
			"%s %s %s %s" % [back.id, back.display_name, back.kind, back.patron])
	var cargo := back.ship.get("cargo", {}) as Dictionary
	_check("realm: the ship comes back with its cargo, keyed by block id", _same(cargo.get(Blocks.IRON, 0.0), 12.5), str(cargo))
	_check("realm: ship class, seed and place", str(back.ship.get("class")) == "miner" and typeof(back.ship.get("seed")) == TYPE_INT
			and _same(back.ship.get("seed"), 7) and _same(back.ship.get("pos"), [1.0, 2.0, 3.0]), str(back.ship))
	_check("realm: tally, quota, errand, last seen", _same(back.tally, r.tally) and _same(back.quota, r.quota)
			and _same(back.asked, r.asked) and back.seen_unix == r.seen_unix, "%s %s %s" % [back.tally, back.quota, back.asked])
	var later := _json(d) as Dictionary
	later["purse"] = {"ore": 3.0}
	var kept := Realm.from_dict(later)
	_check("realm: an unknown key survives", kept != null and _same(kept.to_dict().get("purse"), {"ore": 3.0}), str(kept.to_dict() if kept else {}))
	_check("realm: a row without an id is none", Realm.from_dict({}) == null and Realm.from_dict({"id": ""}) == null and Realm.from_dict({"id": 4}) == null)
	var odd := Realm.from_dict({"id": "x", "ship": 5, "tally": [1], "quota": "q", "asked": null, "name": 3, "seen_unix": "soon"})
	_check("realm: wrong types fall back to the defaults", odd != null and odd.ship.is_empty() and odd.tally.is_empty() and odd.quota.is_empty()
			and odd.asked.is_empty() and odd.seen_unix == 0.0 and odd.kind == "human")


# --- the running game ---------------------------------------------------------------------------

func _test_game_round_trip() -> void:
	_wipe()
	await _boot(GameState.new_game(3))
	_check("campaign: no SharedWorld node", _main.get_node_or_null(^"SharedWorld") == null)
	_check("campaign: saved", _main.save.write("quick") == OK, SaveGame.last_error)
	_check("campaign: written as version 1 without 'shared'", _version_of("quick") == 1 and not _keys_of("quick").has("shared"),
			"%d %s" % [_version_of("quick"), _keys_of("quick").has("shared")])
	await MpBoot.free_main(_main)

	_wipe()
	await _boot(_world_state())
	_stub(_shared())
	_check("world: saved", _main.save.write("quick") == OK, SaveGame.last_error)
	_check("world: written as version 2", _version_of("quick") == 2, str(_version_of("quick")))
	var first := SaveGame.read(SaveGame.path_of("quick"))
	_check("world: capture puts the node's dictionary into shared", first != null and _same(first.shared, _shared()),
			SaveGame.last_error if first == null else JSON.stringify(first.shared).left(300))
	await MpBoot.free_main(_main)
	if first == null:
		return
	# The real node from here on: load, save, load, save again.
	await _boot(SaveGame.read(SaveGame.path_of("quick")))
	_check("world: a loaded world gets its node", SharedWorld.of(_main) != null)
	_check("world: saved by the node", _main.save.write("auto") == OK, SaveGame.last_error)
	var second := SaveGame.read(SaveGame.path_of("auto"))
	await MpBoot.free_main(_main)
	if second == null:
		_check("world: the node's save reads back", false, SaveGame.last_error)
		return
	await _boot(SaveGame.read(SaveGame.path_of("auto")))
	_check("world: saved again", _main.save.write("auto") == OK, SaveGame.last_error)
	var third := SaveGame.read(SaveGame.path_of("auto"))
	_check("save, load, save again: shared equal but for clocks, the errand included", third != null
			and _same(_stable(third.shared), _stable(second.shared))
			and str((((third.shared["realms"] as Array)[1] as Dictionary)["asked"] as Dictionary)["do"]) == "guard",
			SaveGame.last_error if third == null else "%s | %s" % [JSON.stringify(_stable(second.shared)).left(400), JSON.stringify(_stable(third.shared)).left(400)])
	# A node that has nothing to say does not wipe the world.
	_stub({})
	_check("world: saved with an empty answer from the node", _main.save.write("auto") == OK, SaveGame.last_error)
	var fourth := SaveGame.read(SaveGame.path_of("auto"))
	_check("world: an empty answer does not wipe shared", fourth != null and third != null and _same(fourth.shared, third.shared)
			and _version_of("auto") == 2, str(_version_of("auto")))
	await MpBoot.free_main(_main)


## Without what moves with the clock: the save's and his realm's time stamps, and where his ship floats.
static func _stable(shared: Dictionary) -> Dictionary:
	var out := shared.duplicate(true)
	out.erase("saved_unix")
	for row: Dictionary in out.get("realms", []) as Array:
		row.erase("seen_unix")
		if row.get("id") == "local":
			(row.get("ship", {}) as Dictionary).erase("pos")
	return out


## Shoots a few plain cells off the station, never the core.
func _shoot(st: Station) -> int:
	var g := st.grid
	var cells: Array[Vector3i] = []
	for i in g.cells.size():
		if g.cells[i] == 0 or g.cells[i] == Blocks.CORE or Modules.find_anchor(g, g.coords(i)) != Modules.NONE:
			continue
		cells.append(g.coords(i))
		if cells.size() >= 6:
			break
	st.remove_cells(cells)
	return cells.size()


func _test_design() -> void:
	_wipe()
	await _boot(_world_state())
	var st := _main.station
	st.keep_design()   # what lane B does once, when the world is made
	var design := st.design.duplicate()
	_check("design: recorded", design.size() > 0, str(design.size()))
	_shoot(st)
	for i in 10:
		await physics_frame
	var standing := st.grid.count
	_check("design: the station is damaged and stands", st.is_alive() and standing < design.size(), "%d of %d" % [standing, design.size()])
	_check("design: saved", _main.save.write("quick") == OK, SaveGame.last_error)
	await MpBoot.free_main(_main)
	await _boot(SaveGame.read(SaveGame.path_of("quick")))
	st = _main.station
	_check("design: read back in a world", st.design == design, "%d of %d cells" % [st.design.size(), design.size()])
	_check("design: the damage is still there", st.grid.count == standing, "%d / %d" % [st.grid.count, standing])
	await MpBoot.free_main(_main)

	# A world whose save has no design does not take the damaged station for one.
	var bare := SaveGame.read(SaveGame.path_of("quick"))
	(bare.home["station"] as Dictionary).erase("design")
	await _boot(bare)
	_check("design: none saved, none made up", _main.station.design.is_empty(), str(_main.station.design.size()))
	await MpBoot.free_main(_main)

	# The campaign stays as it was: no design read back.
	_wipe()
	await _boot(GameState.new_game(3))
	_main.station.keep_design()
	_main.save.write("quick")
	await MpBoot.free_main(_main)
	await _boot(SaveGame.read(SaveGame.path_of("quick")))
	_check("design: not read back in a campaign", _main.station.design.is_empty(), str(_main.station.design.size()))
	await MpBoot.free_main(_main)


## R as `Main._process` does it.
func _press_r() -> void:
	_main._reset_statics()
	_main.save.restart()
	for i in 3:
		await process_frame
	await _settle()


func _test_restart_and_load() -> void:
	# A world that was just started and never saved: R starts it over, as a world.
	_wipe()
	await _boot(_world_state(9))
	var old := _main
	await _press_r()
	_check("R in a new world: still a world", _main != old and _main.state.shared.has("v") and _main.state.galaxy.seed == 9,
			"%s seed %s" % [_main.state.shared, _main.state.galaxy.seed])
	await MpBoot.free_main(_main)

	# With a save: R loads it.
	_wipe()
	await _boot(_world_state(9))
	_main.state.credits = 4242
	_main.save.write("quick")
	_main.state.credits = 1
	old = _main
	await _press_r()
	_check("R in a saved world: loads it", _main != old and _main.state.shared.has("v") and _main.state.credits == 4242,
			"%s credits %d" % [_main.state.shared, _main.state.credits])

	# F9.
	_main.state.credits = 2
	old = _main
	_main.save.quick_load()
	for i in 3:
		await process_frame
	await _settle()
	_check("F9 in a world: loads the world", _main != old and _main.state.shared.has("v") and _main.state.credits == 4242,
			"%s credits %d" % [_main.state.shared, _main.state.credits])

	# The save cannot be read: R stays, it never falls through to a new campaign in the world's folder.
	_main.state.credits = 3
	_main.save.write("quick")
	_wipe()
	var f := FileAccess.open(SaveGame.path_of("quick"), FileAccess.WRITE)
	f.store_string("{ damaged")
	f.close()
	old = _main
	await _press_r()
	_check("R with an unreadable save: the world stays", _main == old and _main.state.shared.has("v") and Main.boot_state == null,
			"reloaded %s, shared %s" % [_main != old, _main.state.shared])

	# A campaign save in the folder is not loaded over a world.
	_wipe()
	f = FileAccess.open(SaveGame.path_of("auto"), FileAccess.WRITE)
	f.store_string(JSON.stringify(GameState.new_game(3).to_dict()))
	f.close()
	old = _main
	await _press_r()
	_check("R with a campaign save: the world stays", _main == old and _main.state.shared.has("v"),
			"reloaded %s, shared %s" % [_main != old, _main.state.shared])
	await MpBoot.free_main(_main)


# --- the example world ---------------------------------------------------------------------------

## Written by a build of step 1 and committed: a change that breaks old worlds shows here.
func _test_example_world() -> void:
	_wipe()
	var s := SaveGame.read(EXAMPLE)
	_check("example world: loads", s != null, SaveGame.last_error)
	if s == null:
		return
	var file := JSON.parse_string(FileAccess.get_file_as_string(EXAMPLE)) as Dictionary
	_check("example world: is version 2 with shared.v 1", _same(file.get("version"), 2) and _same((file.get("shared") as Dictionary).get("v"), 1))
	var rows := s.shared.get("realms", []) as Array
	var ids: Array = []
	for row: Variant in rows:
		var r := Realm.from_dict(row as Dictionary)
		_check("example world: realm %s reads and writes back equal" % [r.id if r else "?"], r != null and _same(r.to_dict(), row), str(row).left(200))
		if r != null:
			ids.append(r.id)
	_check("example world: him, the deputy and a neighbour", ids.has("local") and ids.has("agent:own") and ids.size() >= 3, str(ids))
	var saved := SaveGame.restore_station(s).get("design", {}) as Dictionary
	_check("example world: holds a design", not saved.is_empty())
	await _boot(s)
	_check("example world: boots with the station and its design", _main.station.is_alive() and not _main.station.design.is_empty(),
			"design %d" % _main.station.design.size())
	_check("example world: saves again", _main.save.write("auto") == OK, SaveGame.last_error)
	var again := SaveGame.read(SaveGame.path_of("auto"))
	_check("example world: shared survives the trip", again != null and _same(again.shared, s.shared), SaveGame.last_error)
	await MpBoot.free_main(_main)
