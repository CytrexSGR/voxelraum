extends SceneTree
## Creative mode (docs/plan-creative.md): everything unlocked and free, no attack until one is called, its own save slot,
## "Repair everything", the buttons of the title and pause screens.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_creative.gd

const DIR := "user://test_creative/"
const N := 44
const LO := 9    # the cube is cells 9..31 on every axis, the CORE sits in cell 20
const HI := 31

var _failed := 0
var _holder: Node3D
var _station: Station
var _ship: Ship
var _build: BuildMode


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
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	SaveGame.dir_override = DIR
	_clean_dir()
	_state()
	await _free_building()
	_free_prices()
	await _raids()
	await _design()
	_saves()
	await _game()
	await _repair_outside_raids()
	await _lost_station()
	await _title()
	_clean_dir()
	SaveGame.dir_override = ""
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _clean_dir() -> void:
	var d := DirAccess.open(DIR)
	if d == null:
		return
	for f in d.get_files():
		d.remove(f)


# --- state ---------------------------------------------------------------------------------------

func _state() -> void:
	var s := GameState.new_creative(777)
	var plain := GameState.new_game(777)
	_check("state: creative is on, with a million credits", s.creative and s.credits == 1000000, "%s %d" % [s.creative, s.credits])
	_check("state: a campaign is not creative and starts as before", not plain.creative and plain.credits == Economy.START_CREDITS)
	var closed := ""
	var later_open := ""
	var blueprint_rows := 0
	var plain_locked := 0
	for f in Factions.all():
		for row in f.unlocks:
			var what := "%s %s %s" % [f.id, row["kind"], row.get("ref", "")]
			if (row["kind"] as String) == "later":
				if s.unlocked(f.id, row):
					later_open += " " + what
				continue
			if (row["kind"] as String) == "blueprint":
				blueprint_rows += 1
			if not s.unlocked(f.id, row):
				closed += " " + what
			if not plain.unlocked(f.id, row):
				plain_locked += 1
	_check("state: every unlock row is open", closed == "" and plain_locked > 0, closed)
	_check("state: 'later' rows stay locked", later_open == "", later_open)
	var blocks := ""
	for id: int in Economy.SHIP_PALETTE + Economy.STATION_PALETTE:
		if not s.unlocked_block(id):
			blocks += " " + Blocks.NAME[id]
	for i in Blocks.PAINT.size():
		if not s.unlocked_paint(i):
			blocks += " paint %d" % i
	_check("state: every block and paint is open", blocks == "", blocks)
	var owned := BlueprintStore.owned_faction_blueprints(s)
	_check("state: every faction blueprint is in the library", blueprint_rows > 0 and owned.size() == blueprint_rows,
			"%d of %d" % [owned.size(), blueprint_rows])
	var back := GameState.from_dict(JSON.parse_string(JSON.stringify(s.to_dict())) as Dictionary)
	_check("state: creative survives a save", back.creative and back.credits == 1000000)
	var old := plain.to_dict()
	old.erase("creative")
	_check("state: a save without the field loads as a campaign", GameState.check_shape(old) == "" and not GameState.from_dict(old).creative)


# --- building ------------------------------------------------------------------------------------

func _cube() -> Dictionary:
	var g := VoxelGrid.new(N, N, N)
	for x in range(LO, HI + 1):
		for y in range(LO, HI + 1):
			for z in range(LO, HI + 1):
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(20, 20, 20, Blocks.CORE)
	return {"grid": g, "voxel_size": 1.0}


## A flat plate with the CORE in it: room on top for modules.
func _plate_ship() -> Dictionary:
	var g := VoxelGrid.new(32, 16, 32)
	for x in range(2, 30):
		for z in range(2, 30):
			g.set_at(x, 2, z, Blocks.HULL)
	g.set_at(15, 2, 15, Blocks.CORE)
	return {"grid": g, "voxel_size": 0.5, "cockpit": Vector3(15, 3, 3)}


## Station and ship with an empty storage and a build mode on them. `free` = a creative game.
func _fresh(free: bool) -> void:
	for n in _holder.get_children():
		_holder.remove_child(n)
		n.queue_free()
	_station = Station.new()
	_station.free_build = free
	_holder.add_child(_station)
	_station.setup_station(_cube())
	_ship = Ship.new()
	_holder.add_child(_ship)
	_ship.setup_ship(_plate_ship(), 0)
	_ship.global_position = Vector3(0, 0, 80)
	_build = BuildMode.new()
	_holder.add_child(_build)
	_build.setup(_station, _ship)
	_build.set_state(GameState.new_creative(1) if free else GameState.new_game(1))
	for item: String in Economy.ITEMS:
		_station.storage[item] = 0.0


func _empty() -> bool:
	for item: String in _station.storage:
		if absf(_station.storage[item] as float) > 1e-6:
			return false
	return true


func _most_expensive() -> int:
	var best := -1
	var best_cr := 0.0
	for id: int in Economy.STATION_PALETTE:
		var cr := Economy.value_cr(Economy.cost_of(id))
		if Economy.SHIP_PALETTE.has(id) and cr > best_cr:
			best = id
			best_cr = cr
	return best


## Places module `id` on top of the surface whose first free layer is `top`; returns the cells placed.
func _place(id: int, x: int, top: int, z: int) -> int:
	var low := 0
	for o in Modules.footprint(id, 0):
		low = mini(low, o.y)
	return _build.place_module(Vector3i(x, top - low, z), id, 0)


func _free_building() -> void:
	var dear := _most_expensive()
	var spots := {Blocks.HANGAR_S: Vector2i(7, 7), Blocks.TURRET: Vector2i(22, 7), dear: Vector2i(7, 22)}
	for target: String in ["station", "ship"]:
		_fresh(false)
		await physics_frame
		_build.target = _station if target == "station" else _ship
		var top := HI + 1 if target == "station" else 3
		var off := 8 if target == "station" else 0
		var got := _place(Blocks.TURRET, 22 + off, top, 7 + off)
		_check("%s: a campaign with an empty storage builds nothing" % target, got == 0 and _empty(), "%d" % got)
		_fresh(true)
		await physics_frame
		_build.target = _station if target == "station" else _ship
		var bad := ""
		for id: int in spots:
			var at := spots[id] as Vector2i
			var n := _place(id, at.x + off, top, at.y + off)
			if n != Modules.footprint_ids(id).size():
				bad += " %s: %d cells, %s" % [Blocks.NAME[id], n, _build.message]
		_check("%s: a hangar, a turret and the most expensive module stand with an empty storage" % target, bad == "", bad)
		_check("%s: the storage is as it was" % target, _empty(), str(_station.storage))
		var at_t := spots[Blocks.TURRET] as Vector2i
		var g := _build.target.grid
		var before := g.count_of(Blocks.TURRET)
		var anchors := Modules.anchors(g, Blocks.TURRET)
		if not anchors.is_empty():
			_build.remove_module_at(g.coords(anchors[0]))
		_check("%s: removing gives nothing back" % target, before == 1 and g.count_of(Blocks.TURRET) == 0 and _empty(),
				"turret at %s, %s" % [str(at_t), str(_station.storage)])

	_fresh(true)
	await physics_frame
	_check("yard: the creative station starts at the top shipyard level", _station.shipyard_level == Economy.SHIPYARD_MAX_LEVEL,
			str(_station.shipyard_level))
	_build.target = _ship
	var start := ShipClasses.max_for_level(1)
	var cells: Array[Vector3i] = []
	var ids := PackedByteArray()
	var want := ceili(start.length_max_m / _ship.voxel_size) + 4
	for z in range(30, want + 2):
		cells.append(Vector3i(15, 2, z))
		ids.append(Blocks.HULL)
	var res := _build.cmd_place("ship", cells, ids, PackedByteArray(), PackedByteArray())
	_check("yard: a ship longer than the start class allows is accepted",
			res.ok and _build.ship_extent_m([]) > start.length_max_m, "%s, %.1f m" % [res.reason, _build.ship_extent_m([])])


# --- the other prices ------------------------------------------------------------------------------

func _free_prices() -> void:
	_fresh(true)
	_build.target = _station
	var s := GameState.new_creative(3)
	s.credits = 0
	var entry := {"faction": "shipwrights", "id": "s0_0"}
	_ship.cargo_cap = 10.0
	var why := Trade.buy_kit(s, _ship, entry, Blocks.TURRET)
	_check("kits: bought for nothing", why == "" and s.credits == 0 and _ship.hold_units(Economy.kit_item(Blocks.TURRET)) == 1.0, why)
	_ship.drop_cells(PackedInt32Array([_ship.grid.index(5, 2, 5), _ship.grid.index(6, 2, 5)]))
	var count := _ship.grid.count
	_check("repair: the ship is repaired for nothing", ShipRepair.apply(s, _ship) and _ship.grid.count == count + 2 and s.credits == 0,
			"%d -> %d" % [count, _ship.grid.count])
	var cost := Tuning.g().drone_rebuild_cost
	Tuning.g().drone_rebuild_cost = {"steel": 5.0}
	var bays := HangarSystem.new()
	bays.body = _station
	var paid := bays._pay()
	_station.free_build = false
	var refused := not bays._pay()
	_station.free_build = true
	bays.free()
	Tuning.g().drone_rebuild_cost = cost
	_check("drones: rebuilt with an empty storage", paid and refused and _empty(), "%s %s" % [paid, refused])
	# The factory is not a player purchase: it keeps eating real stock.
	_check("factory: a refinery stands", _place(Blocks.REFINERY, 20, HI + 1, 20) > 0, _build.message)
	_station.tick_factory(0.1)
	_station.tick_factory(10.0)
	_check("factory: nothing comes out of an empty storage", _empty(), str(_station.storage))
	_station.storage[Economy.IRON_ORE] = 10.0
	_station.tick_factory(0.1)
	_check("factory: it takes real ore", _station.amount(Economy.IRON_ORE) < 10.0, str(_station.amount(Economy.IRON_ORE)))


# --- raids -----------------------------------------------------------------------------------------

func _director(peaceful: bool) -> RaidDirector:
	for n in _holder.get_children():
		_holder.remove_child(n)
		n.queue_free()
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station(Blueprints.station())
	var pl := Ship.new()
	_holder.add_child(pl)
	pl.setup_ship(Blueprints.player(), 0)
	pl.global_position = Vector3(0, 0, 80)
	var d := RaidDirector.new()
	d.station = st
	d.player = pl
	d.world = _holder
	_holder.add_child(d)
	d.set_physics_process(false)
	d.peaceful = peaceful
	return d


func _raids() -> void:
	var d := _director(false)
	await physics_frame
	var t0 := d.time_left
	d._physics_process(1.0)
	_check("raids: a campaign timer runs", d.time_left < t0, "%.1f" % d.time_left)
	d = _director(true)
	await physics_frame
	t0 = d.time_left
	for i in 1800:
		d._physics_process(1.0)
	_check("raids: the timer does not move for 30 game minutes",
			d.phase == RaidDirector.Phase.CALM and d.time_left == t0 and d.raiders().is_empty(), "phase %d, %.1f" % [d.phase, d.time_left])
	var siege := {"event": 1, "groups": [{}], "force": {"raider": 1}}
	_check("raids: no faction siege is taken", not d.queue_attack(siege) and d.queued_attacks().is_empty())
	var warned: Array[float] = []
	d.warning_started.connect(func(_i: int, _n: int, seconds: float) -> void: warned.append(seconds))
	_check("call: the warning starts with 10 s to go", d.can_call_raid() and d.call_raid() and d.phase == RaidDirector.Phase.WARNING
			and warned.size() == 1 and absf(warned[0] - 10.0) < 0.001, str(warned))
	var first := d.wave_budget
	_check("call: nothing to call while a raid runs", not d.can_call_raid() and not d.call_raid() and warned.size() == 1)
	for i in 9:
		d._physics_process(1.0)
	_check("call: no wave before the 10 s", d.phase == RaidDirector.Phase.WARNING and d.raiders().is_empty())
	d._physics_process(1.01)
	_check("call: the wave comes after 10 s", d.phase == RaidDirector.Phase.WAVE and not d.raiders().is_empty(),
			"phase %d, %d raiders" % [d.phase, d.raiders().size()])
	d.dismiss_raiders()
	d.end_wave()
	_check("call: the next call plans a larger budget", d.call_raid() and d.wave_budget > first, "%.2f then %.2f" % [first, d.wave_budget])
	d.end_wave()
	d.set_own_attacks(true)
	t0 = d.time_left
	d._physics_process(1.0)
	_check("raids: with attacks on the timer runs and takes sieges", d.time_left < t0 and d.queue_attack(siege), "%.1f" % d.time_left)


# --- saves -----------------------------------------------------------------------------------------

func _saver(s: GameState) -> SaveGame:
	var save := SaveGame.new()
	save.state = s
	return save


func _text(slot: String) -> String:
	return FileAccess.get_file_as_string(SaveGame.path_of(slot))


func _saves() -> void:
	_clean_dir()
	var campaign := _saver(GameState.new_game(11))
	var creative := _saver(GameState.new_creative(12))
	campaign.autosave()
	var stored := _text("auto")
	creative.autosave()
	_check("save: creative autosaves to its own slot", _text("auto") == stored and _text("creative") != "" and creative.last_refusal == "",
			creative.last_refusal)
	var mine := _text("creative")
	campaign.state.credits = 77
	campaign.autosave()
	_check("save: a campaign autosave leaves the creative one alone", _text("creative") == mine and _text("auto") != stored)
	var named := SaveGame.peek(SaveGame.path_of("creative"))
	var other := SaveGame.peek(SaveGame.path_of("auto"))
	_check("save: peek names the mode", named.get("creative", false) as bool and not (other.get("creative", true) as bool))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SaveGame.path_of("auto")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SaveGame.path_of("auto") + ".bak"))
	_check("save: the newest save may be the creative one", SaveGame.newest() == SaveGame.path_of("creative"), SaveGame.newest())
	campaign.quick_save()
	var quick := _text("quick")
	creative.quick_save()
	_check("save: a creative quick save leaves the campaign's alone", quick != "" and _text("quick") == quick
			and creative.last_refusal == "", creative.last_refusal)
	var own := SaveGame.path_of("quick_creative")
	_check("save: the creative quick save has its own slot and is the newest", SaveGame.peek(own).get("creative", false) as bool
			and SaveGame.newest() == own, SaveGame.newest())
	campaign.free()
	creative.free()
	_clean_dir()


# --- the station's design ------------------------------------------------------------------------

## A station has no design grid: creative keeps one, so damage that no raid lists can go back too.
func _design() -> void:
	_fresh(true)
	await physics_frame
	_build.target = _station
	_station.keep_design()
	_check("design: a turret is built", _place(Blocks.TURRET, 30, HI + 1, 30) > 0, _build.message)
	var g := _station.grid
	var gone := g.coords(g.first_of(Blocks.S_HULL))
	_check("design: a hull block is taken off", _build.remove_at(gone) == 1, _build.message)
	var built := _station.grid.cells.duplicate()
	var turned := _station.grid.rot.duplicate()
	_station.drop_cells(_damage(_station))
	_check("design: blocks are shot away", _station.grid.cells != built)
	RaidRepair.restore(_station, null, _build)
	_check("design: repair rebuilds exactly what the player built",
			_station.grid.cells == built and _station.grid.rot == turned, "%d cells off" % _short(built, _station.grid.cells))
	_check("design: and leaves what he took off himself off", _station.grid.get_at(gone.x, gone.y, gone.z) == 0)
	var anchors := Modules.anchors(_station.grid, Blocks.TURRET)
	var sockets := Modules.module_cells(_station.grid, _station.grid.coords(anchors[0]))
	_station.damage_sphere(_station.cell_center_world(sockets[sockets.size() - 1]), 0.1, 5.0, 1.0, 1.0)
	_build.remove_module_at(_station.grid.coords(anchors[0]))
	var without := _station.grid.cells.duplicate()
	RaidRepair.restore(_station, null, _build)
	_check("design: a damaged module he removes does not leave loose parts behind", _station.grid.cells == without,
			"%d cells off" % _short(without, _station.grid.cells))


# --- the game ----------------------------------------------------------------------------------------

## Damage no raid lists (the guns of a spawned ship), across a save, and a lost ship.
func _repair_outside_raids() -> void:
	_clean_dir()
	var m := await _boot(GameState.new_creative(3))
	var whole := m.station.grid.cells.duplicate()
	m.station.drop_cells(_damage(m.station))
	m.raid.repair_everything()
	await physics_frame
	_check("outside: repair rebuilds what was shot away without a raid", m.station.grid.cells == whole,
			"%d cells short" % _short(whole, m.station.grid.cells))
	m.station.drop_cells(_damage(m.station))
	m.save.autosave()
	_check("outside: the damaged station saves", m.save.last_refusal == "", m.save.last_refusal)
	await _close(m)
	m = await _boot(SaveGame.read(SaveGame.path_of("creative")))
	_check("outside: it loads still damaged", m.station.grid.cells != whole)
	m.raid.repair_everything()
	await physics_frame
	_check("outside: and repair still knows the design", m.station.grid.cells == whole,
			"%d cells short" % _short(whole, m.station.grid.cells))

	# The ship is gone and the player sits in the shuttle.
	var ship_cells := m.player.design.count
	_check("shuttle: the ship is lost", m.escape.request_eject() and m.player.is_escape)
	await physics_frame
	m.raid.repair_everything()
	await physics_frame
	await physics_frame
	_check("shuttle: repair gives the ship back as designed", not m.player.is_escape and m.player.grid.count == ship_cells,
			"escape %s, %d of %d" % [m.player.is_escape, m.player.grid.count, ship_cells])
	await _close(m)

## A lost home station: "Repair everything" brings it back, at once and out of a save that holds the wreck.
func _lost_station() -> void:
	_clean_dir()
	var m := await _boot(GameState.new_creative(3))
	var whole := m.station.grid.cells.duplicate()
	# A shot core on a station that still lives.
	var g := m.station.grid
	m.station.drop_cells(PackedInt32Array([g.first_of(Blocks.CORE)]))
	await _frames(3)
	m.raid.repair_everything()
	await _frames(3)
	_check("lost: a shot core cell comes back on a living station", m.station.grid.cells == whole,
			"%d cells short" % _short(whole, m.station.grid.cells))
	await _wave(m)
	await _destroy_core(m)
	_check("lost: the station is a wreck", not m.station.is_alive() and m.raid.phase == RaidDirector.Phase.LOST,
			"alive %s, phase %d" % [m.station.is_alive(), m.raid.phase])
	m.raid.repair_everything()
	await _frames(3)
	_check("lost: repair brings the station back as designed", m.station.is_alive() and m.station.grid.cells == whole,
			"alive %s, %d cells short" % [m.station.is_alive(), _short(whole, m.station.grid.cells)])
	_check("lost: calm again, no raiders left, a raid can be called", m.raid.phase == RaidDirector.Phase.CALM
			and m.raid.raiders().is_empty() and m.raid.can_call_raid(), "phase %d" % m.raid.phase)
	await _destroy_core(m)
	_check("lost: it can be lost again", not m.station.is_alive() and m.raid.phase == RaidDirector.Phase.LOST)
	m.save.autosave()
	await _close(m)
	m = await _boot(SaveGame.read(SaveGame.path_of("creative")))
	_check("lost: the save holds the wreck", not m.station.is_alive() and m.home_keeper.lost)
	m.raid.repair_everything()
	await _frames(3)
	_check("lost: repair brings it back after a load too", m.station.is_alive() and m.station.grid.cells == whole
			and not m.home_keeper.lost and m.raid.can_call_raid(),
			"alive %s, %d cells short, lost %s" % [m.station.is_alive(), _short(whole, m.station.grid.cells), m.home_keeper.lost])
	m.save.autosave()
	await _close(m)
	m = await _boot(SaveGame.read(SaveGame.path_of("creative")))
	await _frames(3)
	_check("lost: the next save holds a living station", m.station.is_alive() and m.raid.phase == RaidDirector.Phase.CALM
			and not m.home_keeper.lost, "alive %s, phase %d" % [m.station.is_alive(), m.raid.phase])
	await _close(m)


func _destroy_core(m: Main) -> void:
	var g := m.station.grid
	var gone := PackedInt32Array()
	for i in g.cells.size():
		if g.cells[i] == Blocks.CORE:
			gone.append(i)
	m.station.drop_cells(gone)
	await _frames(4)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _buttons(n: Node) -> Dictionary:
	var out := {}
	for c in n.find_children("*", "Button", true, false):
		out[(c as Button).text] = c
	return out


func _labels(n: Node) -> String:
	var out := ""
	for c in n.find_children("*", "Label", true, false):
		out += (c as Label).text + "\n"
	return out


func _boot(s: GameState) -> Main:
	StartScreen.shown = true
	Main.boot_state = s
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await physics_frame
	await physics_frame
	return m


func _close(m: Main) -> void:
	current_scene = null
	m.queue_free()
	await process_frame
	await process_frame
	Main.boot_state = null
	UiModal.reset()


## Hull cells and one turret module of the station, to shoot away.
func _damage(st: Station) -> PackedInt32Array:
	var g := st.grid
	var out := PackedInt32Array()
	var anchors := Modules.anchors(g, Blocks.TURRET)
	if not anchors.is_empty():
		for c in Modules.module_cells(g, g.coords(anchors[0])):
			out.append(g.index(c.x, c.y, c.z))
	var hull := 0
	for i in g.cells.size():
		if hull < 12 and g.cells[i] == Blocks.S_HULL and not out.has(i):
			out.append(i)
			hull += 1
	return out


## Calls a raid and lets its wave arrive.
func _wave(m: Main) -> void:
	m.raid.call_raid()
	m.raid.time_left = 0.01
	for i in 3:
		await physics_frame


func _game() -> void:
	_clean_dir()
	var m := await _boot(GameState.new_creative(1))
	var toasts := ""
	for t in m.notifications.items():
		toasts += (t["text"] as String) + "\n"
	_check("start: the first start explains itself with the real keys",
			toasts.contains("Creative: everything is unlocked and free. B builds, F2 spawns or changes your ship, Esc calls a raid."), toasts)
	var top := m.station.shipyard_level == Economy.SHIPYARD_MAX_LEVEL
	_check("start: top shipyard and no attack timer", m.station.free_build and top and m.raid.peaceful)

	# Damage of a raid that is still on.
	await _wave(m)
	_check("game: a called wave is on the field", m.raid.phase == RaidDirector.Phase.WAVE and not m.raid.raiders().is_empty())
	var whole := m.station.grid.cells.duplicate()
	var turned := m.station.grid.rot.duplicate()
	var shot := m.station.drop_cells(_damage(m.station))
	_check("game: the station lost blocks", shot > 12 and m.station.grid.cells != whole, str(shot))
	m.raid.dismiss_raiders()
	m.raid.repair_everything()
	await physics_frame
	_check("repair: the station is as designed again while the raid is still on",
			m.station.grid.cells == whole and m.station.grid.rot == turned, "%d cells short" % _short(whole, m.station.grid.cells))

	# Damage of a finished raid, listed in its report.
	for i in 1200:
		if m.raid.phase == RaidDirector.Phase.CALM and m.raid_log.newest().has("outcome"):
			break
		await physics_frame
	var reports := m.raid_log.reports.size()
	await _wave(m)
	m.station.drop_cells(_damage(m.station))
	_check("game: it lost blocks again", m.station.grid.cells != whole)
	m.raid_log.live_interrupted(0)
	m.raid.dismiss_raiders()
	m.player.drop_cells(PackedInt32Array([m.player.grid.first_of(Blocks.HULL)]))
	var ship_cells := m.player.design.count
	m.raid.repair_everything()
	await physics_frame
	_check("repair: the station is as designed again after the raid",
			m.raid_log.reports.size() > reports and m.station.grid.cells == whole, "%d cells short" % _short(whole, m.station.grid.cells))
	_check("repair: the ship too, and nothing was paid", m.player.grid.count == ship_cells and m.state.credits == 1000000,
			"%d of %d" % [m.player.grid.count, ship_cells])

	# The first build far from home: creative mode shows no hint at all, so none names a payer.
	m.player.global_position = m.station.com_world() + Vector3(0, 0, Tuning.g().dock_range * 6.0)
	await physics_frame
	_check("hint: build mode opens far from home", m.build.enter() and not m.build.station_in_reach(), m.build.message)
	await process_frame
	await process_frame
	var said := m.hud.hints.current_text()
	_check("hint: none in creative mode", said == "", said)
	m.build.leave()

	# The pause screen.
	m.raid.dismiss_raiders()
	m.raid.end_wave()
	var pause := StartScreen.make_pause()
	m.add_child(pause)
	var b := _buttons(pause)
	_check("pause: 'Creative' beside the seed, a button to call and one to repair",
			_labels(pause).contains("Creative") and b.has("Call a raid") and b.has("Repair everything"), str(b.keys()))
	if b.has("Call a raid"):
		var call := b["Call a raid"] as Button
		_check("pause: the call button is open in calm", not call.disabled)
		call.pressed.emit()
		_check("pause: it calls the raid and closes the screen", m.raid.phase == RaidDirector.Phase.WARNING and not paused
				and pause.is_queued_for_deletion(), "phase %d" % m.raid.phase)
	await process_frame
	pause = StartScreen.make_pause()
	m.add_child(pause)
	b = _buttons(pause)
	_check("pause: the call button is grey while a raid runs", b.has("Call a raid") and (b["Call a raid"] as Button).disabled)
	if b.has("Repair everything"):
		(b["Repair everything"] as Button).pressed.emit()
		_check("pause: repair closes the screen", not paused and pause.is_queued_for_deletion())
	await _close(m)

	m = await _boot(GameState.new_game(1))
	pause = StartScreen.make_pause()
	m.add_child(pause)
	b = _buttons(pause)
	_check("campaign: no creative buttons, no creative label, attacks on", not b.has("Call a raid") and not b.has("Repair everything")
			and not _labels(pause).contains("Creative") and not m.raid.peaceful and not m.station.free_build)
	paused = false
	await _close(m)


func _short(a: PackedByteArray, b: PackedByteArray) -> int:
	var n := 0
	for i in mini(a.size(), b.size()):
		if a[i] != b[i]:
			n += 1
	return n + absi(a.size() - b.size())


# --- the title screen --------------------------------------------------------------------------------

func _screen() -> StartScreen:
	var holder := Node.new()
	root.add_child(holder)
	var s := StartScreen.new()
	holder.add_child(s)
	return s


func _drop(s: StartScreen) -> void:
	var holder := s.get_parent()
	root.remove_child(holder)
	holder.free()
	paused = false


func _title() -> void:
	_clean_dir()
	var s := _screen()
	var b := _buttons(s)
	_check("title: 'Creative mode' without a creative save, no second button", b.has("Creative mode") and not b.has("New creative world"),
			str(b.keys()))
	_drop(s)
	var save := _saver(GameState.new_creative(5))
	save.autosave()
	save.free()
	s = _screen()
	b = _buttons(s)
	var names := str(b.keys())
	_check("title: with a creative save both buttons, and Continue names the mode",
			b.has("Creative mode") and b.has("New creative world") and names.contains("Continue  -  Creative, "), names)
	_drop(s)
	await process_frame
	StartScreen.shown = true
