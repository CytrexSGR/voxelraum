extends SceneTree
## Building the ship anywhere (docs/plan-build-anywhere.md). Real Main scene: B far from the station and in another system,
## who pays (station storage or cargo hold), the ship at rest, the damage line, the refusals, undo across a jump and the
## command path.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_build_anywhere.gd

var _failed := 0
var _main: Main
var _build: BuildMode
var _ship: Ship
var _station: Station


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
	Tuning.g().jump_spool_s = 0.3
	Tuning.g().jump_tunnel_min_s = 0.3
	var scratch := OS.get_user_data_dir().path_join("build_anywhere_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_main = await MpBoot.boot(self, 1, "home", scratch)
	_build = _main.build
	_ship = _main.player
	_station = _main.station
	_main.raid.process_mode = Node.PROCESS_MODE_DISABLED   # no raiders in the way
	await _test_home_far()
	await _test_damage()
	await _test_refusals()
	await _test_dock()
	await _test_no_shipyard()
	await _test_other_system()
	await _test_damaged_edit()
	await _test_damaged_support()
	await _test_full_purse()
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ----------------------------------------------------------------------------------

func _frames(n: int) -> void:
	for i in n:
		await physics_frame
		await process_frame


func _go(offset: Vector3) -> void:
	_ship.global_position = _station.com_world() + offset
	_ship.linear_velocity = Vector3.ZERO
	_ship.angular_velocity = Vector3.ZERO
	_ship.reset_physics_interpolation()
	await _frames(3)


func _far() -> void:
	await _go(Vector3(0, 250, Tuning.g().dock_range * 6.0))


func _near() -> void:
	await _go(Vector3(0, Tuning.g().dock_range * 0.6, 0))


## An empty cell of the ship where a hull block may go.
func _free_cell() -> Vector3i:
	var g := _ship.grid
	for y in g.sy:
		for z in g.sz:
			for x in g.sx:
				var c := Vector3i(x, y, z)
				if g.get_at(x, y, z) == 0 and _ship.can_place(c) and _build.check_cell(c, Blocks.S_HULL) == "":
					return c
	return Vector3i(-999, 0, 0)


func _place(c: Vector3i) -> int:
	_build.select(_build.palette().find(Blocks.S_HULL))
	return _build.place_at(c)


func _price() -> Dictionary:
	return Economy.cost_of(Blocks.S_HULL)


func _stock_station(v: float) -> void:
	for it in Economy.ITEMS:
		_station.storage[it] = v


func _storage() -> float:
	var s := 0.0
	for it: String in _price():
		s += _station.amount(it)
	return s


func _hold() -> float:
	var s := 0.0
	for it: String in _price():
		s += _ship.goods.get(it, 0.0) as float
	return s


func _cost_sum() -> float:
	var s := 0.0
	for it: String in _price():
		s += _price()[it] as float
	return s


func _warned() -> String:
	return _main.hud._warn_text if _main.hud._t < _main.hud._warn_until else ""


func _clear_warning() -> void:
	_main.hud._warn_until = -1.0


# --- home system, far from the station --------------------------------------------------------

func _test_home_far() -> void:
	_stock_station(500.0)
	await _far()
	var aim := _main.ctrl.aim
	_ship.linear_velocity = Vector3(0, 0, -25.0)
	_check("far: B opens build mode", _build.enter())
	_check("far: it opens on the ship", _build.active and _build.target == _ship)
	_check("far: no teleport of speed", _ship.speed() > 20.0, str(_ship.speed()))
	await _frames(400)
	_check("far: the ship brakes to rest", _ship.speed() < 0.01, str(_ship.speed()))
	var rest := _ship.global_position
	await _frames(60)
	_check("far: and stays there", _ship.global_position.distance_to(rest) < 0.05)
	_ship.apply_central_impulse(Vector3(1, 0, 0) * _ship.mass * 12.0)
	await _frames(120)
	_check("far: a hit does not move it off", _ship.global_position.distance_to(rest) < 1.0 and _ship.speed() < 0.01,
			"%.2f m, %.2f m/s" % [_ship.global_position.distance_to(rest), _ship.speed()])
	_check("far: the station storage pays at home", _build.purse().label() == "Station storage", _build.purse().label())
	var c := _free_cell()
	var before := _storage()
	var hold := _hold()
	_check("far: a block goes on the ship", _place(c) == 1, _build.message)
	_check("far: paid from the station storage", absf(before - _storage() - _cost_sum()) < 0.001 and _hold() == hold, "%f %f" % [before, _storage()])
	_check("far: remove pays it back there", _build.remove_at(c) == 1 and absf(before - _storage()) < 0.001, _build.message)
	_stock_station(0.0)
	_check("far: empty storage refuses with its name", _place(c) == 0 and _build.message.begins_with("Station storage: ")
			and _build.message.ends_with("Steel missing"), _build.message)
	_stock_station(500.0)
	_build.switch_target()
	_check("far: Tab says the station is out of range", _build.target == _ship and _build.message == "The station is out of range", _build.message)
	var why := _build.site_error("station")
	_check("far: the command path says the same", why != null and why.code == "not_in_range" and why.reason == "The station is out of range",
			"-" if why == null else why.reason)
	_check("far: the command path lets the ship be edited", _build.site_error("ship") == null)
	_build.leave()
	await _frames(2)
	_check("leave: the controls are back, aim unchanged", _main.ctrl.process_mode != Node.PROCESS_MODE_DISABLED
			and not _ship.cmd_brake and _main.ctrl.aim.is_equal_approx(aim))


# --- damage while building ----------------------------------------------------------------------

func _test_damage() -> void:
	await _far()
	_check("damage: enters", _build.enter())
	var c := _free_cell()
	_place(c)
	_build.remove_at(c)
	_clear_warning()
	await _frames(10)
	_check("damage: own edits raise no alarm", not _warned().begins_with("Under attack"), _warned())
	var cell := _ship.grid.coords(_ship.anchor)
	_ship.damage_sphere(_ship.cell_center_world(cell), 1.0, 2.0, 1.0, 1.0)
	await _frames(3)
	var line := InputSetup.expand("Under attack, {build_toggle}: fly")
	_check("damage: a hull hit gives the line", _warned() == line, _warned())
	var wait := _build._alarm_wait
	_ship.damage_sphere(_ship.cell_center_world(cell), 1.0, 2.0, 1.0, 1.0)
	await _frames(3)
	_check("damage: the sound waits 4 s", wait > 3.0 and _build._alarm_wait < wait, "%f %f" % [wait, _build._alarm_wait])
	var sh := ShieldSystem.attach(_ship)
	if sh.capacity <= 0.0:
		var sc := _free_cell()
		_ship.place_cells([sc] as Array[Vector3i], PackedByteArray([Blocks.id_by_name("SHIELD_M")]), PackedByteArray([0]), PackedByteArray([0]))
	await _frames(10)
	_clear_warning()
	await _frames(3)
	_check("damage: the ship has a shield", sh.capacity > 0.0 and sh.value > 0.0, "%f %f" % [sh.value, sh.capacity])
	_check("damage: still quiet", not _warned().begins_with("Under attack"), _warned())
	sh.absorb(20.0, Damage.Type.KINETIC, _ship.global_position)
	await _frames(3)
	_check("damage: a shield hit gives the line", _warned() == line, _warned())
	_build.leave()


# --- refusals -------------------------------------------------------------------------------------

func _refused(what: String, reason: String) -> void:
	_clear_warning()
	_check("%s: refused" % what, not _build.enter() and not _build.active)
	_check("%s: says why on screen" % what, _warned() == reason, _warned())
	var why := _build.site_error("ship")
	_check("%s: the command path says the same" % what, why != null and why.reason == reason, "-" if why == null else why.reason)


func _test_refusals() -> void:
	_ship.is_escape = true
	_refused("shuttle", "Rebuild your ship at a dock to build")
	_ship.is_escape = false
	_main.jump.state = JumpController.State.SPOOL
	_refused("jump charging", "No building while jumping")
	_main.jump.state = JumpController.State.TUNNEL
	_refused("jump running", "No building while jumping")
	_main.jump.state = JumpController.State.IDLE
	var screen := Control.new()
	root.add_child(screen)
	UiModal.open(screen)
	_check("modal screen: refused", not _build.enter() and not _build.active)
	_check("modal screen: says why on screen", _warned() == "Close the screen to build", _warned())
	_check("modal screen: commands still build (the repair screen is one)", _build.site_error("ship") == null)
	UiModal.close(screen)
	screen.queue_free()
	await _frames(2)


# --- at the dock ----------------------------------------------------------------------------------

func _meshes_faded(body: Node = _ship) -> int:
	var n := 0
	for g: Node in body.find_children("*", "GeometryInstance3D", true, false):
		if (g as GeometryInstance3D).transparency > 0.5:
			n += 1
	return n


func _test_dock() -> void:
	await _near()
	_check("dock: opens on the station", _build.enter() and _build.target == _station, _build.message)
	await _frames(3)
	_check("dock: the own ship stays as a faint ghost", _ship.visible and _meshes_faded() > 0, "%d" % _meshes_faded())
	_check("dock: the edited station is solid", _meshes_faded(_station) == 0, "%d" % _meshes_faded(_station))
	_build.switch_target()
	await _frames(3)
	_check("dock: Tab to the ship, solid again", _build.target == _ship and _meshes_faded() == 0, "%d" % _meshes_faded())
	var meshes := _station.find_children("*", "GeometryInstance3D", true, false).size()
	_check("dock: editing the ship, the station is a faint ghost", meshes > 0 and _meshes_faded(_station) == meshes, "%d of %d" % [_meshes_faded(_station), meshes])
	var core := _station.grid.coords(_station.grid.cells.find(Blocks.CORE))
	var at := _ship.global_transform.affine_inverse() * _station.cell_center_world(core)
	var in_ship := Vector3i(((at - _ship.origin_offset) / _ship.voxel_size).floor())
	_check("dock: the ghost station still blocks a placement", BuildMode.box_blocked(_ship, in_ship - Vector3i.ONE * 6, in_ship + Vector3i.ONE * 6))
	_build.switch_target()
	await _frames(3)
	_check("dock: and back to the station", _build.target == _station and _meshes_faded() > 0 and _meshes_faded(_station) == 0)
	_build.switch_target()
	_build.leave()
	await _frames(3)
	_check("dock: leaving makes both solid", _ship.visible and _meshes_faded() == 0 and _meshes_faded(_station) == 0)


# --- no shipyard ----------------------------------------------------------------------------------

func _test_no_shipyard() -> void:
	await _near()
	_station.shipyard_level = 2
	var cells: Array[Vector3i] = []
	var g := _station.grid
	for i in g.cells.size():
		var id := g.cells[i]
		if id != 0 and (id == Blocks.SHIPYARD or Modules.find_anchor(g, g.coords(i)) != g.coords(i) and g.get_at(Modules.find_anchor(g, g.coords(i)).x, Modules.find_anchor(g, g.coords(i)).y, Modules.find_anchor(g, g.coords(i)).z) == Blocks.SHIPYARD):
			cells.append(g.coords(i))
	_station.remove_cells(cells)
	_station.refresh_counts()
	await _frames(3)
	_check("no shipyard: it is gone", not _station.has_shipyard())
	_check("no shipyard: enters", _build.enter())
	if _build.target == _station:
		_build.switch_target()
	_check("no shipyard: the ship can be edited", _build.target == _ship, _build.message)
	await _frames(3)
	_check("no shipyard: and stays the target", _build.target == _ship, _build.message)
	_stock_station(500.0)
	var c := _free_cell()
	_check("no shipyard: a block goes on", _place(c) == 1, _build.message)
	_check("no shipyard: command path", _build.site_error("ship") == null)
	_check("no shipyard: the last level counts", _build.ship_block_limit() > 0 and not _build.is_locked(Blocks.id_by_name("SHIELD_M")),
			_build.lock_text(Blocks.id_by_name("SHIELD_M")))
	_check("no shipyard: no upgrade", not _build.upgrade_shipyard() and _station.shipyard_level == 2, _build.message)
	_build.remove_at(c)
	_build.leave()


# --- another system ---------------------------------------------------------------------------------

func _jump_to(id: int) -> bool:
	_main.state.jump_cooldown_until = 0.0
	if not _main.jump.start_jump(id):
		print("jump refused: ", _main.jump.can_jump(id))
		return false
	for i in 3000:
		await physics_frame
		await process_frame
		if i > 3 and _main.jump.state == JumpController.State.IDLE:
			break
	await _frames(5)
	return _main.state.current_system == id


func _neighbour() -> int:
	var gal := _main.state.galaxy
	for l in gal.links_of(gal.home_id):
		if gal.lane_open(l, _main.state):
			return gal.other_end(l, gal.home_id)
	return -1


func _test_other_system() -> void:
	var p := _ship
	var placed := false
	for z in p.grid.sz:
		for y in p.grid.sy:
			for x in p.grid.sx:
				if not placed and p.can_place(Vector3i(x, y, z)):   # on the hull: a floating block would confuse the later tests
					p.grid.set_at(x, y, z, Blocks.JUMP_DRIVE)
					p.design.set_at(x, y, z, Blocks.JUMP_DRIVE)
					placed = true
	var gal := _main.state.galaxy
	var other := _neighbour()
	_main.state.visit(gal.home_id)
	_main.state.visit(other)
	_station.shipyard_level = 3

	# A block paid by the station, far out at home.
	await _far()
	_stock_station(500.0)
	p.goods.clear()
	p.cargo.clear()
	_check("jump: build at home first", _build.enter() and _build.target == _ship)
	var c := _free_cell()
	_check("jump: the station pays at home", _place(c) == 1 and _storage() < 1000.0 * _price().size(), _build.message)
	var n := p.grid.count
	_build.leave()
	_check("jump: arrives in the other system", await _jump_to(other))
	var stored := _storage()   # the home factory runs while away: compare from here, with no frame in between

	_check("away: B opens on the ship", _build.enter() and _build.target == _ship, _build.message)
	_check("away: the cargo hold pays", _build.purse().label() == "Cargo hold", _build.purse().label())
	_check("away: the shipyard level of home counts", _build.ship_block_limit() > 0 and not _build.is_locked(Blocks.id_by_name("SHIELD_M")))
	# Undo of the block the station paid: the station is out of reach, the hold takes it.
	_check("away: undo across a jump", _build.step_history(false) and p.grid.count == n - 1, _build.message)
	_check("away: undo pays into the hold", absf(_hold() - _cost_sum()) < 0.001 and absf(_storage() - stored) < 0.001,
			"hold %f storage %f" % [_hold(), _storage()])
	_check("away: redo pays from the hold", _build.step_history(true) and p.grid.count == n and _hold() < 0.001, _build.message)

	# Empty hold refuses, ore does not count.
	var c2 := _free_cell()
	_check("away: empty hold refuses with its name", _place(c2) == 0 and _build.message.begins_with("Cargo hold: ")
			and _build.message.ends_with("Steel missing"), _build.message)
	p.cargo[Economy.ORE_BLOCK[Economy.IRON_ORE] as int] = 50.0
	_check("away: ore does not count", _place(c2) == 0, _build.message)
	for it: String in _price():
		p.put_goods(it, (_price()[it] as float) * 3.0)
	var hold := _hold()
	_check("away: goods in the hold pay", _place(c2) == 1 and absf(hold - _hold() - _cost_sum()) < 0.001, "%s %f %f" % [_build.message, hold, _hold()])
	_check("away: remove refunds into the hold", _build.remove_at(c2) == 1 and absf(hold - _hold()) < 0.001, _build.message)
	_check("away: the station storage is untouched", absf(_storage() - stored) < 0.001)
	_build.switch_target()
	_check("away: Tab says out of range", _build.target == _ship and _build.message == "The station is out of range", _build.message)

	var cmds := Commands.of(_main)
	var args := {"target": "ship", "cells": [[c2.x, c2.y, c2.z]], "ids": [Blocks.S_HULL]}
	var r := cmds.submit("local", "build.place", args, "ui")
	_check("away: build.place works on the ship", r.ok and absf(hold - _hold() - _cost_sum()) < 0.001, "%s %s" % [r.code, r.reason])
	r = cmds.submit("local", "build.remove", {"target": "ship", "cells": args["cells"]}, "ui")
	_check("away: build.remove refunds the hold", r.ok and absf(hold - _hold()) < 0.001, "%s %s" % [r.code, r.reason])
	r = cmds.submit("local", "build.place", {"target": "station", "cells": args["cells"], "ids": args["ids"]}, "ui")
	_check("away: build.place on the station says out of range", r.code == "not_in_range" and r.reason == "The station is out of range",
			"%s %s" % [r.code, r.reason])

	# A block paid by the hold, undone at home: back into the hold.
	_check("away: a hold-paid block", _place(c2) == 1, _build.message)
	var after := _hold()
	_build.leave()
	_check("jump: back home", await _jump_to(gal.home_id))
	await _far()
	_check("home again: the station pays", _build.enter() and _build.purse().label() == "Station storage", _build.purse().label())
	stored = _storage()
	_check("home again: undo pays into the hold that paid", _build.step_history(false) and absf(_hold() - after - _cost_sum()) < 0.001
			and absf(_storage() - stored) < 0.001, "%s hold %f storage %f" % [_build.message, _hold(), _storage()])
	_build.leave()

	# The station destroyed: the hold pays at home too, the last shipyard level stays.
	_station._alive = false
	_check("station lost: B still works", _build.enter() and _build.target == _ship, _build.message)
	await _frames(3)
	_check("station lost: the hold pays", _build.active and _build.purse().label() == "Cargo hold")
	_check("station lost: the last level counts", not _build.is_locked(Blocks.id_by_name("SHIELD_M")) and _build.ship_block_limit() > 0)
	_build.leave()
	_station._alive = true


# --- building on a damaged ship ----------------------------------------------------------------------
## An edit changes the design cell by cell: what damage took stays repairable and the hull bar stays low.

## Destroys exactly the block at `c`.
func _knock_out(c: Vector3i) -> void:
	_ship.damage_sphere(_ship.cell_center_world(c), 0.1, 100000.0, 1.0, 1.0)


## Stable names of cells: an edit may grow the grid and shift every index.
func _key(c: Vector3i) -> Vector3i:
	return c + BuildUndo.offset_of(_ship)


func _at(key: Vector3i) -> Vector3i:
	return key - BuildUndo.offset_of(_ship)


func _missing() -> int:
	return ShipRepair.quote(_ship)["cells"] as int


func _fresh_far() -> void:
	_stock_station(500.0)
	_ship.restore_hp_full()
	_ship.design = null   # the ship as it is now counts as whole: nothing an earlier test shot away
	_ship.rebuild_stats()
	await _far()


func _test_damaged_edit() -> void:
	await _fresh_far()
	var lost: Array[Vector3i] = []
	for i in _ship.grid.cells.size():
		var id := _ship.grid.cells[i]
		if lost.size() < 6 and id == Blocks.S_HULL and not _ship.would_disconnect(_ship.grid.coords(i)):
			lost.append(_key(_ship.grid.coords(i)))
			_knock_out(_ship.grid.coords(i))
			await _frames(2)
	if lost.size() < 6:
		for i in _ship.grid.cells.size():
			var id := _ship.grid.cells[i]
			var c := _ship.grid.coords(i)
			if lost.size() < 6 and id != 0 and id != Blocks.CORE and id != Blocks.THRUSTER and Modules.find_anchor(_ship.grid, c) == Modules.NONE \
					and not _ship.would_disconnect(c):
				lost.append(_key(c))
				_knock_out(c)
				await _frames(2)
	await _frames(5)
	var design := _ship.design.count
	var gone := _missing()
	var hull := _ship.hull_fraction()
	var price := ShipRepair.quote(_ship)["credits"] as int
	_check("damaged: six blocks are gone", gone >= 6 and hull < 0.999, "%d, hull %f" % [gone, hull])
	_check("damaged: enters", _build.enter())
	var free := _build.ship_blocks_free()
	_check("damaged: lost blocks still count against the class", free == _build.ship_block_limit() - design,
			"%d, limit %d, design %d" % [free, _build.ship_block_limit(), design])

	# A block beside the damage.
	var c := Vector3i(-999, 0, 0)
	var g := _ship.grid
	for i in g.cells.size():
		var p := g.coords(i)
		if c.x == -999 and g.cells[i] == 0 and _ship.design.cells[i] == 0 and _ship.can_place(p) and _build.check_cell(p, Blocks.S_HULL) == "":
			c = p
	var key := _key(c)
	_clear_warning()
	_check("damaged: a block goes on", _place(c) == 1, _build.message)
	_check("damaged: the lost blocks stay repairable", _missing() == gone and _ship.design.count == design + 1,
			"missing %d (%d), design %d (%d)" % [_missing(), gone, _ship.design.count, design])
	_check("damaged: the hull stays damaged", _ship.hull_fraction() < 0.999 and absf(_ship.hull_fraction() - hull) < 0.02,
			"%f, was %f" % [_ship.hull_fraction(), hull])
	_check("damaged: undo", _build.step_history(false) and _missing() == gone and _ship.design.count == design
			and is_equal_approx(_ship.hull_fraction(), hull), "missing %d, hull %f (%f) design %d (%d)" % [_missing(), _ship.hull_fraction(), hull, _ship.design.count, design])
	_check("damaged: redo and remove", _build.step_history(true) and _build.remove_at(_at(key)) == 1 and _missing() == gone
			and is_equal_approx(_ship.hull_fraction(), hull), "%s missing %d" % [_build.message, _missing()])

	# Patching a hole.
	var hole := _at(lost[0])
	var was := _ship.design.get_at(hole.x, hole.y, hole.z)
	_check("patch: placed into the hole", _place(hole) == 1, _build.message)
	_check("patch: one block less to repair", _missing() == gone - 1 and _ship.design.count == design, "missing %d" % _missing())
	_check("patch: it takes no room in the class", _build.ship_blocks_free() == free, "%d, was %d" % [_build.ship_blocks_free(), free])
	_clear_warning()
	await _frames(3)
	_check("patch: undo makes it a hole again", _build.step_history(false) and _missing() == gone
			and _ship.design.get_at(_at(lost[0]).x, _at(lost[0]).y, _at(lost[0]).z) == was and is_equal_approx(_ship.hull_fraction(), hull),
			"%s missing %d, hull %f" % [_build.message, _missing(), _ship.hull_fraction()])
	await _frames(3)
	_check("patch: undo raises no alarm", not _warned().begins_with("Under attack"), _warned())
	_check("patch: redo and undo again", _build.step_history(true) and _missing() == gone - 1 and _build.step_history(false)
			and _missing() == gone, "%s missing %d" % [_build.message, _missing()])

	# Painting.
	var painted: Array[Vector3i] = []
	for i in _ship.grid.cells.size():
		if painted.is_empty() and _ship.grid.cells[i] != 0 and Blocks.PAINTABLE[_ship.grid.cells[i]]:
			painted.append(_ship.grid.coords(i))
	_ship.set_paint(painted, 3)
	_check("paint: nothing is forgotten", _missing() == gone and is_equal_approx(_ship.hull_fraction(), hull)
			and _ship.design.paint[_ship.design.index(painted[0].x, painted[0].y, painted[0].z)] == 3, "missing %d" % _missing())
	_build.leave()
	_check("damaged: the repair price is what it was", ShipRepair.quote(_ship)["credits"] as int == price,
			"%d, was %d" % [ShipRepair.quote(_ship)["credits"] as int, price])
	_check("damaged: the rebuild fee counts the lost blocks", _main.escape._fee_of(_ship) > 0)

	# A save keeps the damage.
	_main.state.ship = _main.save._ship_snapshot(_ship)
	var loaded := Ship.new()
	root.add_child(loaded)
	SaveGame.apply_ship(loaded, SaveGame.restore_ship(_main.state))
	_check("damaged: a loaded ship is still damaged", absf(loaded.hull_fraction() - _ship.hull_fraction()) < 0.001,
			"%f, was %f" % [loaded.hull_fraction(), _ship.hull_fraction()])
	loaded.queue_free()

	_main.state.credits = 1000000
	_check("damaged: the repair brings everything back", ShipRepair.apply(_main.state, _ship) and _missing() == 0
			and _ship.grid.count == _ship.design.count and is_equal_approx(_ship.hull_fraction(), 1.0),
			"missing %d, grid %d design %d" % [_missing(), _ship.grid.count, _ship.design.count])
	await _frames(3)


## Removing what a destroyed block hung on drops it from the design (a repair would leave it floating); undo brings it back.
func _test_damaged_support() -> void:
	await _fresh_far()
	_check("support: enters", _build.enter())
	# Two blocks in a row, sticking out of the hull.
	var a := Vector3i(-999, 0, 0)
	var out := Vector3i.ZERO
	var g := _ship.grid
	for i in g.cells.size():
		if a.x != -999 or g.cells[i] != 0:
			continue
		var p := g.coords(i)
		for d: Vector3i in [Vector3i.RIGHT, Vector3i.LEFT, Vector3i.UP, Vector3i.DOWN, Vector3i.BACK, Vector3i.FORWARD]:
			if g.get_at(p.x - d.x, p.y - d.y, p.z - d.z) != 0 and _build.check_cell(p, Blocks.S_HULL) == "" and _lonely(p + d, p):
				a = p
				out = d
				break
	var ka := _key(a)
	_check("support: a row of two", _place(a) == 1 and _place(_at(ka) + out) == 1, _build.message)
	var design := _ship.design.count
	_knock_out(_at(ka) + out)
	await _frames(3)
	var hull := _ship.hull_fraction()
	_check("support: the tip is gone", _missing() == 1, "missing %d" % _missing())
	_check("support: remove the block it hung on", _build.remove_at(_at(ka)) == 1, _build.message)
	_check("support: the tip is no longer part of the design", _missing() == 0 and _ship.design.count == design - 2,
			"missing %d design %d (%d)" % [_missing(), _ship.design.count, design])
	_check("support: undo brings both back", _build.step_history(false) and _missing() == 1 and _ship.design.count == design
			and is_equal_approx(_ship.hull_fraction(), hull), "%s missing %d design %d" % [_build.message, _missing(), _ship.design.count])
	_build.leave()
	await _frames(2)
	await _test_damaged_module()


## A module damage has bitten into goes as a whole: no half of it stays behind in the design.
func _test_damaged_module() -> void:
	await _fresh_far()
	_check("module: enters", _build.enter())
	var id := 0
	for b: int in _build.palette():
		if id == 0 and Modules.footprint_ids(b).size() > 1 and not _build.is_locked(b):
			id = b
	var rot := _build.module_rot(Vector3i.UP)
	var a := Vector3i(-999, 0, 0)
	var g := _ship.grid
	for i in g.cells.size():
		if a.x == -999 and g.cells[i] == 0 and _build.check_module_space(g.coords(i), id, rot) == "":
			a = g.coords(i)
	var ka := _key(a)
	var n := _ship.design.count
	_check("module: placed", id != 0 and _build.place_module(a, id, rot) > 0, _build.message)
	var size := Modules.footprint_ids(id).size()
	# Damage goes to the module as a whole (docs/plan-models.md): a hit leaves every cell standing, the module wounded.
	var cells := Modules.module_cells(_ship.grid, _at(ka))
	_ship.damage_sphere(_ship.cell_center_world(cells[cells.size() - 1]), 0.1, 5.0, 1.0, 1.0)
	await _frames(3)
	_check("module: a hit wounds it and takes no cell", _missing() == 0 and _ship.design.count == n + size
			and Modules.intact_fraction(_ship.grid, _at(ka)) < 1.0, "missing %d" % _missing())
	_check("module: removed", _build.remove_at(_at(ka)) > 0, _build.message)
	_check("module: nothing of it is left to repair", _missing() == 0 and _ship.design.count == n, "missing %d design %d (%d)" % [_missing(), _ship.design.count, n])
	_check("module: undo brings it back", _build.step_history(false) and _missing() == 0 and _ship.design.count == n + size,
			"%s missing %d design %d" % [_build.message, _missing(), _ship.design.count])
	_build.leave()
	await _frames(2)


## True when `p` is free and touches no block: only `from` will hold it.
func _lonely(p: Vector3i, from: Vector3i) -> bool:
	if _ship.grid.get_at(p.x, p.y, p.z) != 0:
		return false
	for d: Vector3i in [Vector3i.RIGHT, Vector3i.LEFT, Vector3i.UP, Vector3i.DOWN, Vector3i.BACK, Vector3i.FORWARD]:
		if p + d != from and _ship.grid.get_at(p.x + d.x, p.y + d.y, p.z + d.z) != 0:
			return false
	return true


# --- a purse with no room ----------------------------------------------------------------------------
## The hold takes a refund even when full; a full station storage does not grow past its cap.

func _steel() -> float:
	return _ship.goods.get(Economy.STEEL, 0.0) as float


func _test_full_purse() -> void:
	await _fresh_far()
	Tuning.g().unlimited_hold = false
	_ship.rebuild_stats()
	_station._alive = false
	_ship.goods.clear()
	_ship.cargo.clear()
	_check("full hold: enters", _build.enter() and _build.purse().is_hold(), _build.purse().label())
	for it: String in _price():
		_ship.put_goods(it, (_price()[it] as float) * 2.0)
	var c := _free_cell()
	var key := _key(c)
	_check("full hold: a block goes on", _place(c) == 1, _build.message)
	_ship.put_goods(Economy.STEEL, _ship.cargo_cap - _ship.cargo_used())
	var steel := _steel()
	var price := _price().get(Economy.STEEL, 0.0) as float
	_clear_warning()
	_check("full hold: undo gives the material back over the cap", _build.step_history(false) and is_equal_approx(_steel(), steel + price)
			and _warned() == "", "%f %f '%s'" % [steel, _steel(), _warned()])
	_check("full hold: redo charges it again", _build.step_history(true) and is_equal_approx(_steel(), steel),
			"%s %f %f" % [_build.message, steel, _steel()])
	_check("full hold: remove returns it", _build.remove_at(_at(key)) == 1 and is_equal_approx(_steel(), steel + price), "%f %f" % [steel, _steel()])
	_check("full hold: undo of the remove charges it", _build.step_history(false) and is_equal_approx(_steel(), steel),
			"%s %f %f" % [_build.message, steel, _steel()])
	_build.leave()
	_station._alive = true

	# The station storage caps itself the same way.
	await _fresh_far()
	_check("full storage: enters", _build.enter() and not _build.purse().is_hold(), _build.purse().label())
	c = _free_cell()
	_check("full storage: a block goes on", _place(c) == 1, _build.message)
	var cap := _station.capacity()
	_stock_station(cap)
	_check("full storage: remove", _build.remove_at(c) == 1 and is_equal_approx(_station.amount(Economy.STEEL), cap))
	_check("full storage: undo of the remove is free", _build.step_history(false) and is_equal_approx(_station.amount(Economy.STEEL), cap),
			"%s %f %f" % [_build.message, cap, _station.amount(Economy.STEEL)])
	_build.leave()
	Tuning.g().unlimited_hold = true
	_ship.rebuild_stats()
