extends SceneTree
## Build undo/redo (docs/plan-builder-1.md P1): 20 mixed edits, 20 undos, 20 redos through the build.* commands on the home
## station; a refused undo changes nothing; per-target history, step cap, redo line, growth, journal mirror, key pair.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_build_undo.gd

var _failed := 0
var _main: Main
var _cmds: Commands
var _scratch := ""
var _tick := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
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
	_scratch = OS.get_user_data_dir().path_join("build_undo_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	_cmds = Commands.of(_main)
	_test_keys()
	await _test_station()
	await _free_main()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _free_main() -> void:
	await MpBoot.free_main(_main)
	_main = null
	_cmds = null


# --- helpers ---------------------------------------------------------------------------------------

## Order-independent hash of the cells in the stable frame (survives grid growth): position, id, rotation, paint.
func _grid_hash(body: VoxelBody) -> int:
	var g := body.grid
	var off := BuildUndo.offset_of(body)
	var h := 0
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				var i := g.index(x, y, z)
				var id := g.cells[i]
				if id != 0:
					h += hash([x + off.x, y + off.y, z + off.z, id, g.rot[i], g.paint[i]])
	return h


func _storage(st: Station) -> Dictionary:
	var out := {}
	for it: String in Economy.ITEMS:
		out[it] = st.amount(it)
	return out


func _storage_diff(a: Dictionary, b: Dictionary) -> float:
	var d := 0.0
	for it: String in a:
		d = maxf(d, absf((a[it] as float) - (b.get(it, 0.0) as float)))
	return d


func _cell(c: Vector3i) -> Array:
	return [c.x, c.y, c.z]


func _place(kind: String, c: Vector3i, id: int, extra: Array[Vector3i] = []) -> CmdResult:
	var cells: Array = [_cell(c)]
	var ids: Array = [id]
	for e in extra:
		cells.append(_cell(e))
		ids.append(id)
	return _cmds.submit("local", "build.place", {"target": kind, "cells": cells, "ids": ids}, "ui")


func _remove(kind: String, c: Vector3i) -> CmdResult:
	return _cmds.submit("local", "build.remove", {"target": kind, "cells": [_cell(c)]}, "ui")


func _paint(kind: String, c: Vector3i, colour: int) -> CmdResult:
	return _cmds.submit("local", "build.paint", {"target": kind, "cells": [_cell(c)], "paint": colour}, "ui")


func _free_box_spot(st: Station) -> Vector3i:
	var g := st.grid
	for x in range(1, g.sx - 4):
		for z in range(1, g.sz - 4):
			var top := -1
			var flat := true
			for dx in 3:
				for dz in 3:
					var h := -1
					for y in range(g.sy - 1, -1, -1):
						if g.get_at(x + dx, y, z + dz) != 0:
							h = y
							break
					if h < 0 or (top >= 0 and h != top):
						flat = false
					top = h
			if flat and top >= 0 and top + 4 < g.sy:
				return Vector3i(x, top + 1, z)
	return Vector3i(-1, -1, -1)


# --- key pair ----------------------------------------------------------------------------------------

func _key_event(code: Key, shift: bool, ctrl: bool) -> InputEventKey:
	var e := InputEventKey.new()
	e.physical_keycode = code
	e.pressed = true
	e.shift_pressed = shift
	e.ctrl_pressed = ctrl
	return e


func _test_keys() -> void:
	var z := _key_event(KEY_Z, false, false)
	var sz := _key_event(KEY_Z, true, false)
	_check("keys: Z is undo, Shift+Z is redo (exact match)",
		z.is_action("build_undo", true) and not sz.is_action("build_undo", true)
		and sz.is_action("build_redo", true) and not z.is_action("build_redo", true))
	# The pan keys of build mode (WASD, Space, Ctrl) do not carry either action.
	var clash := false
	for act: String in ["strafe_left", "strafe_right", "thrust_up", "thrust_down", "thrust_forward", "thrust_back"]:
		for ev: InputEvent in InputMap.action_get_events(act):
			for mine: String in ["build_undo", "build_redo"]:
				for mev: InputEvent in InputMap.action_get_events(mine):
					if ev.is_match(mev, true):
						clash = true
	_check("keys: undo/redo share no key with the Ctrl/WASD/Space pan", not clash)
	var ctrl_z := _key_event(KEY_Z, false, true)
	_check("keys: Ctrl+Z does nothing (Ctrl is pan down, a chord would move the camera)",
		not ctrl_z.is_action("build_undo", true) and not ctrl_z.is_action("build_redo", true))
	# Nothing else in build mode listens to plain Z or Shift+Z.
	var others := 0
	for act: StringName in InputMap.get_actions():
		if (act as String).begins_with("build_") and act != &"build_undo" and act != &"build_redo":
			if z.is_action(act, true) or sz.is_action(act, true):
				others += 1
	_check("keys: no other build action uses Z or Shift+Z", others == 0, str(others))


# --- the station ------------------------------------------------------------------------------------

func _test_station() -> void:
	var m := _main
	var b := m.build
	var st := m.station
	b.target = st
	m.player.global_position = st.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)
	m.player.linear_velocity = Vector3.ZERO
	for it in Economy.ITEMS:
		st.storage[it] = 100000.0
	var spot := _free_box_spot(st)
	_check("setup: a free spot on the station", spot.x >= 0, str(spot))
	if spot.x < 0:
		return
	await physics_frame
	var states_h: Array[int] = [_grid_hash(st)]
	var states_s: Array[Dictionary] = [_storage(st)]
	var stats := {"ok": 0, "fail": ""}

	var note := func(ok: bool, what: String) -> void:
		if ok:
			stats["ok"] = (stats["ok"] as int) + 1
		elif stats["fail"] == "":
			stats["fail"] = "edit %d (%s)" % [states_h.size(), what]
		states_h.append(_grid_hash(st))
		states_s.append(_storage(st))

	var hull := Blocks.S_HULL
	var col := spot + Vector3i(1, 3, 1)       # a column on top of the box
	# 1 fill_box (UI path, one build.place)
	note.call(b.fill_box(spot, spot + Vector3i(2, 2, 2), hull) == 27, "fill_box")
	# 2 paint the box top layer corner
	note.call(_paint("station", spot, 2).ok, "paint corner")
	for r in 4:
		var cell := col + Vector3i(0, r, 0)
		note.call(_place("station", cell, hull).ok, "column %d" % r)
		note.call(_paint("station", cell, 1 + r).ok, "paint column %d" % r)
		var row_a := cell + Vector3i(1, 0, 0)
		var row_b := cell + Vector3i(2, 0, 0)
		note.call(_place("station", row_a, hull, [row_b]).ok, "row %d" % r)
		note.call(_remove("station", row_b).ok, "remove row end %d" % r)
	# 19 clear a corner cell of the box top (UI clear_box), 20 fill it again (UI fill_box)
	var corner := spot + Vector3i(2, 2, 2)
	note.call(b.clear_box(corner, corner) == 1, "clear_box corner")
	note.call(b.fill_box(corner, corner, hull) == 1, "fill_box corner")
	_check("edits: 20 mixed edits all went through", (stats["ok"] as int) == 20 and states_h.size() == 21, "%d ok, %d states, %s" % [stats["ok"], states_h.size(), stats["fail"]])
	_check("edits: the edits changed the grid (hashes differ from the start)", states_h[20] != states_h[0])
	_check("log: 20 steps on the station, none on the ship", b.undo_log.undo_count("station", st) == 20 and b.undo_log.undo_count("ship", m.player) == 0,
		"%d / %d" % [b.undo_log.undo_count("station", st), b.undo_log.undo_count("ship", m.player)])

	# 20 undos, each one checked against the recorded state
	var undone := 0
	var worst := 0.0
	var diff_note := ""
	for k in 20:
		var ok := b.step_history(false)
		await physics_frame
		var want := 19 - k
		var h_ok := _grid_hash(st) == states_h[want]
		var d := _storage_diff(_storage(st), states_s[want])
		worst = maxf(worst, d)
		if ok and h_ok and d < 1e-6:
			undone += 1
		elif diff_note == "":
			diff_note = "undo %d: ok=%s hash=%s storage diff %f msg=%s" % [k + 1, ok, h_ok, d, b.message]
	_check("undo: 20 undos each restore the grid hash and storage of the step before", undone == 20, diff_note)
	_check("undo: the start grid hash is back", _grid_hash(st) == states_h[0])
	_check("undo: storage is exactly the start storage", _storage_diff(_storage(st), states_s[0]) < 1e-9, "max diff %.12f (worst over steps %.12f)" % [_storage_diff(_storage(st), states_s[0]), worst])
	print("MEASURE undo: worst storage deviation over 20 undos = ", worst)
	_check("undo: 20 steps on the redo line, none left to undo", b.undo_steps() == 0 and b.redo_steps() == 20, "%d / %d" % [b.undo_steps(), b.redo_steps()])

	# a refused undo changes nothing: the stack is empty
	var h0 := _grid_hash(st)
	var s0 := _storage(st)
	var r := _cmds.submit("local", "build.undo", {"target": "station"}, "ui")
	_check("refused: undo with nothing to undo is refused", not r.ok and r.code == "refused", "%s %s" % [r.code, r.reason])
	_check("refused: nothing changed (grid, storage, redo line)", _grid_hash(st) == h0 and _storage_diff(_storage(st), s0) == 0.0 and b.redo_steps() == 20)

	# 20 redos
	var redone := 0
	diff_note = ""
	for k in 20:
		var ok := b.step_history(true)
		await physics_frame
		var h_ok := _grid_hash(st) == states_h[k + 1]
		var d := _storage_diff(_storage(st), states_s[k + 1])
		if ok and h_ok and d < 1e-6:
			redone += 1
		elif diff_note == "":
			diff_note = "redo %d: ok=%s hash=%s storage diff %f msg=%s" % [k + 1, ok, h_ok, d, b.message]
	_check("redo: 20 redos each restore the state after that edit", redone == 20, diff_note)
	_check("redo: the end grid hash and storage are back", _grid_hash(st) == states_h[20] and _storage_diff(_storage(st), states_s[20]) < 1e-9)
	_check("redo: line is empty again, 20 steps to undo", b.redo_steps() == 0 and b.undo_steps() == 20)
	r = _cmds.submit("local", "build.redo", {"target": "station"}, "ui")
	_check("refused: redo with nothing to redo is refused", not r.ok and r.code == "refused")

	await _test_refusals(spot, hull)
	await _test_redo_line(spot, hull)
	await _test_cap(hull)
	await _test_growth(hull)
	await _test_ship()
	await _test_ship_end()
	await _test_journal(hull)


## Refusals leave grid, storage and both stacks as they were.
func _test_refusals(spot: Vector3i, hull: int) -> void:
	var m := _main
	var b := m.build
	var st := m.station
	var c := spot + Vector3i(0, 3, 0)
	_check("refusal setup: place a hull on top of the box", _place("station", c, hull).ok)
	var u0 := b.undo_steps()

	# 1. someone else removed the cell (a raid): undoing the placement must refuse
	st.remove_cells([c] as Array[Vector3i])
	var h := _grid_hash(st)
	var s := _storage(st)
	var r := _cmds.submit("local", "build.undo", {"target": "station"}, "ui")
	_check("refused: undo of a placement whose block is gone -> refused", not r.ok and r.code == "refused", "%s %s" % [r.code, r.reason])
	_check("refused: ...and nothing changed (grid, storage, steps)", _grid_hash(st) == h and _storage_diff(_storage(st), s) == 0.0 and b.undo_steps() == u0 and b.redo_steps() == 0)
	# clean up the log: undo the first step is impossible now, so start again with a fresh edit on top
	_check("refused setup: a new edit goes on top", _place("station", c, hull).ok and b.undo_steps() == u0 + 1)
	# the stale step below it is still there: the top one undoes fine
	_check("refused: the top step undoes", _cmds.submit("local", "build.undo", {"target": "station"}, "ui").ok)

	# 2. undo of a removal needs the storage: empty it, the undo is refused and nothing moves
	var cc := spot + Vector3i(2, 2, 2)
	_check("refused: remove a corner cell", _remove("station", cc).ok)
	var u1 := b.undo_steps()
	var saved := _storage(st)
	for it in Economy.ITEMS:
		st.storage[it] = 0.0
	h = _grid_hash(st)
	s = _storage(st)
	r = _cmds.submit("local", "build.undo", {"target": "station"}, "ui")
	_check("refused: undo of a removal with empty storage -> refused", not r.ok and r.code == "refused", "%s %s" % [r.code, r.reason])
	_check("refused: ...and nothing changed", _grid_hash(st) == h and _storage_diff(_storage(st), s) == 0.0 and b.undo_steps() == u1 and b.redo_steps() == 0)
	for it: String in saved:
		st.storage[it] = saved[it]
	_check("refused: with the storage back the same undo works", _cmds.submit("local", "build.undo", {"target": "station"}, "ui").ok and st.grid.get_at(cc.x, cc.y, cc.z) != 0)

	# 3. out of dock range: the validate step refuses
	var far := m.player.global_position
	m.player.global_position = st.com_world() + Vector3(0, 0, Tuning.g().dock_range * 8.0)
	h = _grid_hash(st)
	var u2 := b.undo_steps()
	r = _cmds.submit("local", "build.undo", {"target": "station"}, "ui")
	_check("refused: undo out of dock range -> not_in_range, nothing changed", r.code == "not_in_range" and _grid_hash(st) == h and b.undo_steps() == u2, r.code)
	m.player.global_position = far

	# 4. an agent seat may not undo
	var seat := m.seats.add_seat("agent:u", PlayerSession.Kind.AGENT, "u")
	r = _cmds.submit("agent:u", "build.undo", {"target": "station"}, "seat")
	_check("refused: agent seat -> not_allowed, nothing changed", seat != null and r.code == "not_allowed" and _grid_hash(st) == h and b.undo_steps() == u2, r.code)
	await physics_frame


## A new edit ends the redo line.
func _test_redo_line(spot: Vector3i, hull: int) -> void:
	var b := _main.build
	var st := _main.station
	var c := spot + Vector3i(0, 3, 0)
	var c2 := c + Vector3i(0, 1, 0)
	_check("redo line: two edits", _place("station", c, hull).ok and _place("station", c2, hull).ok)
	_check("redo line: two undos", b.step_history(false) and b.step_history(false) and b.redo_steps() >= 2)
	var before := b.redo_steps()
	_check("redo line: a new edit clears it", _place("station", c, hull).ok and b.redo_steps() == 0, "%d -> %d" % [before, b.redo_steps()])
	var r := _cmds.submit("local", "build.redo", {"target": "station"}, "ui")
	_check("redo line: redo is refused afterwards", not r.ok and r.code == "refused")
	_check("redo line: cleanup", b.step_history(false) and st.grid.get_at(c.x, c.y, c.z) == 0)
	await physics_frame


## At least 50 steps are kept (the cap is 100); more drops the oldest.
func _test_cap(hull: int) -> void:
	var b := _main.build
	var st := _main.station
	# Place and remove the same free cell over and over: each one a step, the grid stays small.
	var pivot := _free_box_spot(st)
	var base_h := _grid_hash(st)
	var n_edits := 120
	var okc := 0
	for i in n_edits:
		var r := _place("station", pivot, hull) if i % 2 == 0 else _remove("station", pivot)
		if r.ok:
			okc += 1
	_check("cap: 120 alternating place/remove edits went through", okc == n_edits, str(okc))
	_check("cap: the log keeps %d steps (at least 50)" % BuildUndo.MAX_STEPS, b.undo_steps() == BuildUndo.MAX_STEPS and BuildUndo.MAX_STEPS >= 50, str(b.undo_steps()))
	var undone := 0
	for i in 60:
		if b.step_history(false):
			undone += 1
	_check("cap: 60 undos in a row all go through", undone == 60, str(undone))
	var redone := 0
	for i in 60:
		if b.step_history(true):
			redone += 1
	_check("cap: 60 redos in a row all go through", redone == 60, str(redone))
	var all := 0
	while b.undo_steps() > 0 and b.step_history(false):
		all += 1
	_check("cap: all %d kept steps undo, back at the state after edit 20" % BuildUndo.MAX_STEPS, all == BuildUndo.MAX_STEPS and _grid_hash(st) == base_h, "%d undone" % all)
	print("MEASURE cap: steps kept = ", BuildUndo.MAX_STEPS, " of ", n_edits)
	await physics_frame


## Edits that grow the grid on the negative side shift every cell: steps recorded before the shift still undo.
func _test_growth(hull: int) -> void:
	var b := _main.build
	var st := _main.station
	# lowest filled x and a cell there
	var g := st.grid
	var low := Vector3i(1 << 20, 0, 0)
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				if g.get_at(x, y, z) != 0 and x < low.x:
					low = Vector3i(x, y, z)
	_check("growth: found the lowest filled cell", low.x < (1 << 20))
	var steps_before := b.undo_steps()
	var h0 := _grid_hash(st)
	var s0 := _storage(st)
	var size0 := Vector3i(g.sx, g.sy, g.sz)
	var off0 := BuildUndo.offset_of(st)
	# step A: a cell inside the grid, recorded before the grow
	var first := _free_box_spot(st)
	var rA := _place("station", first, hull)
	# step B: a row from the lowest cell out to x = -3: forces a negative-side grow
	var cells: Array[Vector3i] = []
	for x in range(low.x - 1, -4, -1):
		cells.append(Vector3i(x, low.y, low.z))
	var rB := _place("station", cells[0], hull, cells.slice(1))
	var gn := st.grid
	_check("growth: the grid really grew and shifted", rA.ok and rB.ok and gn.sx > size0.x, "%s %s %d->%d" % [rA.reason, rB.reason, size0.x, gn.sx])
	var moved := cells[0] + off0 - BuildUndo.offset_of(st)   # the same cell in the grown grid
	_check("growth: the stable offset moved (a negative-side shift happened)", BuildUndo.offset_of(st) != off0, str(off0))
	var rC := _paint("station", moved, 3)
	_check("growth: paint after the grow", rC.ok)
	var h_after := _grid_hash(st)
	var s_after := _storage(st)
	var ok := b.step_history(false) and b.step_history(false) and b.step_history(false)
	_check("growth: three undos across the grow", ok, b.message)
	_check("growth: hash and storage back to before step A", _grid_hash(st) == h0 and _storage_diff(_storage(st), s0) < 1e-9 and b.undo_steps() == steps_before,
		"%s steps %d vs %d" % [b.message, b.undo_steps(), steps_before])
	ok = b.step_history(true) and b.step_history(true) and b.step_history(true)
	_check("growth: three redos give the end state back", ok and _grid_hash(st) == h_after and _storage_diff(_storage(st), s_after) < 1e-9, b.message)
	await physics_frame


## The ship has its own history; the station's stays untouched.
func _test_ship() -> void:
	var m := _main
	var b := m.build
	var st := m.station
	var ship := m.player
	if not st.has_shipyard():
		print("SKIP ship history: the home station has no shipyard in this scenario")
		return
	var su := b.undo_log.undo_count("station", st)
	var sh := _grid_hash(ship)
	var hs := _grid_hash(st)
	# a free cell next to the ship
	var cell := Vector3i(-999, 0, 0)
	var g := ship.grid
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				if cell.x == -999 and g.get_at(x, y, z) == 0 and ship.can_place(Vector3i(x, y, z)):
					cell = Vector3i(x, y, z)
	var r := _place("ship", cell, Blocks.HULL)
	if not r.ok:
		print("NOTE ship placement refused: ", r.reason, " (ship history not exercised)")
		return
	_check("ship: one step on the ship, station untouched", b.undo_log.undo_count("ship", ship) == 1 and b.undo_log.undo_count("station", st) == su)
	var u := _cmds.submit("local", "build.undo", {"target": "ship"}, "ui")
	_check("ship: undo restores the ship, the station keeps its steps", u.ok and _grid_hash(ship) == sh and _grid_hash(st) == hs and b.undo_log.undo_count("station", st) == su, u.reason)
	await physics_frame


## The starter is longer than the class limit (18 m, Fighter 15 m): blocks taken off its end come back, by undo and by hand,
## and it still cannot grow past the length it had.
func _test_ship_end() -> void:
	var b := _main.build
	var ship := _main.player
	if not _main.station.has_shipyard():
		print("SKIP ship end: the home station has no shipyard in this scenario")
		return
	var before := b.ship_extent_m([])
	_check("ship end: the ship is longer than its class limit", before > b.ship_length_limit() and b.ship_length_limit() > 0.0,
		"%.1f m, limit %.1f m" % [before, b.ship_length_limit()])
	var bb := b._ship_bbox()
	var axis := (bb[1] - bb[0]).max_axis_index()
	var g := ship.grid
	var end_cells: Array[Vector3i] = []
	var out := Vector3i.ZERO
	var sh := _grid_hash(ship)
	var removed := false
	for side: int in [1, -1]:
		var at := bb[1][axis] if side > 0 else bb[0][axis]
		end_cells = []
		var plain := true
		for z in g.sz:
			for y in g.sy:
				for x in g.sx:
					var c := Vector3i(x, y, z)
					if c[axis] == at and g.get_at(x, y, z) != 0:
						end_cells.append(c)
						plain = plain and Modules.find_anchor(g, c) == Modules.NONE
		if not plain:
			continue
		out = Vector3i.ZERO
		out[axis] = side
		var wire: Array = []
		for c in end_cells:
			wire.append(_cell(c))
		var r := _cmds.submit("local", "build.remove", {"target": "ship", "cells": wire}, "ui")
		if r.ok:
			removed = true
			break
		print("NOTE ship end: removal refused on side ", side, ": ", r.reason)
	_check("ship end: an end of the ship can be taken off and it gets shorter", removed and b.ship_extent_m([]) < before,
		"%d cells, %.1f -> %.1f m" % [end_cells.size(), before, b.ship_extent_m([])])
	if not removed:
		return
	var u := _cmds.submit("local", "build.undo", {"target": "ship"}, "ui")
	_check("ship end: undo puts the end back", u.ok and _grid_hash(ship) == sh, u.reason)
	var cells: Array = []
	var ids: Array = []
	for c in end_cells:
		cells.append(_cell(c))
		ids.append(Blocks.HULL)   # plain hull: the starter's own end block needs shipyard level 2 to be bought
	var again_why := ""
	if u.ok:
		again_why = _cmds.submit("local", "build.remove", {"target": "ship", "cells": cells}, "ui").reason
	var p := _cmds.submit("local", "build.place", {"target": "ship", "cells": cells, "ids": ids}, "ui")
	_check("ship end: the blocks can be placed back by hand", p.ok and is_equal_approx(b.ship_extent_m([]), before),
		"%s %s, %.1f m" % [again_why, p.reason, b.ship_extent_m([])])
	if not p.ok:
		return
	var far := _place("ship", end_cells[0] + out, Blocks.HULL)
	_check("ship end: growing past the old length is still refused", not far.ok and far.reason.contains("too big"), far.reason)
	await physics_frame


## An undo goes through the edit journal: a mirror that replays the batches agrees with the host.
func _test_journal(hull: int) -> void:
	var b := _main.build
	var st := _main.station
	var j := EditJournal.new()
	st.journal = j
	var mir := GridMirror.from_body(st)
	var spot := _free_box_spot(st)
	var c := spot
	_tick += 1
	j.begin_tick(_tick)
	var a := _place("station", c, hull, [c + Vector3i(0, 1, 0), c + Vector3i(0, 2, 0)]).ok
	var p := _paint("station", c, 4).ok
	var rm := _remove("station", c + Vector3i(0, 2, 0)).ok
	await physics_frame
	_tick += 1
	j.begin_tick(_tick)
	var u1 := b.step_history(false)
	var u2 := b.step_history(false)
	var u3 := b.step_history(false)
	var rd := b.step_history(true)
	await physics_frame
	var applied := 0
	for key in j.pending_keys():
		mir.apply(j.take_key(key))
		applied += 1
	_check("journal: edits and undo steps all went through", a and p and rm and u1 and u2 and u3 and rd)
	_check("journal: the batches are not empty", applied > 0)
	var d := mir.diff(st, true)
	_check("journal: a mirror replaying the batches equals the host after undo/redo", d == "" and mir.errors.is_empty(), "%s %s" % [d, str(mir.errors)])
	st.journal = null
