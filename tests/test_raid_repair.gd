extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## One-click repair (docs/plan-builder-1.md P6b): snapshot cost for 3000 blocks, 100+ damaged cells repaired back to the
## pre-raid hash at exactly the reported cost, partial repair in priority order (turrets before hull) with the shortfall
## named, one undo step, host refusals (occupied cell), the batch cap, the report round trip.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_raid_repair.gd

var _failed := 0
var _main: Main
var _cmds: Commands
var _scratch := ""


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
	VoxelBody.async_meshing = false
	_test_snapshot_cost()
	_test_fix_record()
	_scratch = OS.get_user_data_dir().path_join("raid_repair_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	_cmds = Commands.of(_main)
	await _test_station()
	await MpBoot.free_main(_main)
	_main = null
	_cmds = null
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers -------------------------------------------------------------------------------------------

func _key_event(code: Key, pressed: bool) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.physical_keycode = code
	ev.pressed = pressed
	return ev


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


## Largest difference per item between two storages.
func _storage_diff(a: Dictionary, b: Dictionary) -> float:
	var d := 0.0
	for it: String in a:
		d = maxf(d, absf((a[it] as float) - (b.get(it, 0.0) as float)))
	return d


## What `before` lost against `after`, per item (the money the repair took).
func _paid(before: Dictionary, after: Dictionary) -> Dictionary:
	var out := {}
	for it: String in before:
		var d := (before[it] as float) - (after.get(it, 0.0) as float)
		if absf(d) > 1e-9:
			out[it] = d
	return out


func _cost_diff(a: Dictionary, b: Dictionary) -> float:
	var d := 0.0
	var keys := {}
	for k: String in a:
		keys[k] = true
	for k: String in b:
		keys[k] = true
	for k: String in keys:
		d = maxf(d, absf((a.get(k, 0.0) as float) - (b.get(k, 0.0) as float)))
	return d


func _fill_storage(st: Station, amount: float) -> void:
	for it: String in Economy.ITEMS:
		st.storage[it] = amount
	for id: int in Economy.KIT_ITEMS:
		st.storage[Economy.KIT_ITEMS[id] as String] = 0.0


# --- snapshot cost ---------------------------------------------------------------------------------------

func _median_us(body: VoxelBody, runs: int) -> Array:
	var t: Array[int] = []
	var snap := {}
	for i in runs:
		var t0 := Time.get_ticks_usec()
		snap = RaidReport.snapshot(body)
		t.append(Time.get_ticks_usec() - t0)
	t.sort()
	return [t[runs / 2], t[runs - 1], snap]


func _test_snapshot_cost() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var st := Station.new()
	holder.add_child(st)
	st.setup_station(Blueprints.station())
	var g := st.grid
	var filled := 0
	for v in g.cells:
		if v != 0:
			filled += 1
	var res := _median_us(st, 40)
	var snap := res[2] as Dictionary
	var lim := int(TimingCalib.limit(5.0) * 1000.0)
	print("MEASURE snapshot starter station: %d blocks, padded %d per plane, median %d us, worst %d us, %d bytes packed (limit %d us, 204800 bytes)"
			% [filled, g.cells.size(), res[0] as int, res[1] as int, snap["bytes"] as int, lim])
	_check("snapshot: starter station (%d blocks) under 5 ms (median of 40, scaled to the machine)" % filled, filled >= 3000 and (res[0] as int) < lim, "%d us" % (res[0] as int))
	_check("snapshot: under 200 KB for it", (snap["bytes"] as int) < 200 * 1024, str(snap["bytes"]))
	# Stress: 3000 cells of random blocks, rotations and paints (compresses badly), in a grid the size of the station.
	var rg := VoxelGrid.new(g.sx, g.sy, g.sz)
	var rng := RandomNumberGenerator.new()
	rng.seed = 6
	var ids: Array[int] = [Blocks.S_HULL, Blocks.ARMOR, Blocks.GLASS, Blocks.CARGO, Blocks.PLATE, Blocks.PIPE, Blocks.GIRDER, Blocks.PANEL]
	var put := 0
	while put < 3000:
		var x := rng.randi_range(0, g.sx - 1)
		var y := rng.randi_range(0, g.sy - 1)
		var z := rng.randi_range(0, g.sz - 1)
		if rg.get_at(x, y, z) == 0:
			rg.set_at(x, y, z, ids[rng.randi_range(0, ids.size() - 1)], 128, rng.randi_range(0, 23), rng.randi_range(0, 15))
			put += 1
	var rb := VoxelBody.new()
	holder.add_child(rb)
	rb.setup(rg, 1.0, true)
	var rres := _median_us(rb, 40)
	var rsnap := rres[2] as Dictionary
	print("MEASURE snapshot noise: 3000 random blocks with random rotation and paint, median %d us, worst %d us, %d bytes packed"
			% [rres[0] as int, rres[1] as int, rsnap["bytes"] as int])
	_check("snapshot: 3000 random blocks under 5 ms and 200 KB too", (rres[0] as int) < lim and (rsnap["bytes"] as int) < 200 * 1024,
			"%d us %d bytes" % [rres[0] as int, rsnap["bytes"] as int])
	# The packed snapshot gives the planes back byte for byte.
	var pl := RaidReport.planes(rsnap)
	_check("snapshot: the planes come back unchanged", pl["cells"] == rg.cells and pl["rot"] == rg.rot and pl["paint"] == rg.paint)
	holder.queue_free()


# --- the fix record --------------------------------------------------------------------------------------

func _test_fix_record() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var g := VoxelGrid.new(6, 6, 6)
	for z in 6:
		for y in 6:
			for x in 6:
				g.set_at(x, y, z, Blocks.S_HULL, 128, 0, (x + y + z) % 4)
	var b := VoxelBody.new()
	holder.add_child(b)
	b.setup(g, 1.0, true)
	var snap := RaidReport.snapshot(b)
	b.remove_cells([Vector3i(0, 0, 0), Vector3i(5, 5, 5), Vector3i(2, 3, 4)] as Array[Vector3i])
	var d := RaidReport.diff(snap, b)
	var f := RaidReport.fix_fields(snap, d)
	_check("fix: three lost cells are three records", (f["fix_n"] as int) == 3 and (f["fix_raw"] as int) == 45, str(f["fix_n"]))
	var r := RaidReport.empty("live", 0, {})
	RaidReport.set_fix(r, f)
	var back := RaidReport.normalize(JSON.parse_string(JSON.stringify(r)) as Dictionary)
	var u := RaidReport.fix_unpack(back)
	var cells := u["cells"] as PackedInt32Array
	var off := BuildUndo.offset_of(b)
	var pos := {}
	for k in 3:
		pos[Vector3i(cells[k * 3], cells[k * 3 + 1], cells[k * 3 + 2]) - off] = (u["paints"] as PackedByteArray)[k]
	_check("fix: the record survives the JSON round trip with positions, ids and paint",
			pos.size() == 3 and pos[Vector3i(2, 3, 4)] == (2 + 3 + 4) % 4 and pos[Vector3i(5, 5, 5)] == 15 % 4
			and (u["ids"] as PackedByteArray).count(Blocks.S_HULL) == 3 and (back["fix_n"] as int) == 3, str(pos))
	_check("fix: a broken record decodes to nothing", RaidReport.fix_unpack({"fix": "AAAA", "fix_n": 3, "fix_raw": 45}).is_empty()
			and RaidReport.fix_unpack({"fix": "", "fix_n": 0, "fix_raw": 0}).is_empty())
	# A grid that changed size during the raid gives no exact diff: no record.
	var inexact := RaidReport.fix_fields(snap, {"exact": false, "idx": PackedInt32Array([1]), "ids": PackedByteArray([1])})
	_check("fix: a diff that is not exact gives no record", (inexact["fix_n"] as int) == 0 and inexact["fix"] == "")
	_check("fix: no snapshot, no record", (RaidReport.fix_fields({}, d)["fix_n"] as int) == 0)
	holder.queue_free()


# --- the home station ----------------------------------------------------------------------------------

## Turret anchors of the station, in grid order.
func _turret_anchors(g: VoxelGrid) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				if g.get_at(x, y, z) == Blocks.TURRET:
					out.append(Vector3i(x, y, z))
	return out


## Outermost plain hull cells, top layer first.
func _hull_cells(g: VoxelGrid, n: int, skip: Dictionary) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for y in range(g.sy - 1, -1, -1):
		for z in g.sz:
			for x in g.sx:
				if g.get_at(x, y, z) == Blocks.S_HULL and not skip.has(Vector3i(x, y, z)):
					out.append(Vector3i(x, y, z))
					if out.size() >= n:
						return out
	return out


## A report of the damage between `snap` and the station now, as a live raid would write it, the only one in the log.
func _make_report(snap: Dictionary, st: Station) -> Dictionary:
	var d := RaidReport.diff(snap, st)
	var r := RaidReport.empty("live", 0, {})
	RaidReport.set_loss(r, d["counts"] as Dictionary, d["exact"] as bool, d["part"] as Dictionary)
	RaidReport.set_fix(r, RaidReport.fix_fields(snap, d))
	_main.raid_log.reports.clear()
	_main.raid_log._push(r)
	return r


func _undo() -> CmdResult:
	return _cmds.submit("local", "build.undo", {"target": "station"}, "ui")


func _test_station() -> void:
	var m := _main
	var b := m.build
	var st := m.station
	var g := st.grid
	b.target = st
	m.player.global_position = st.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)
	m.player.linear_velocity = Vector3.ZERO
	_fill_storage(st, 100000.0)
	await physics_frame
	var turrets := _turret_anchors(g)
	_check("setup: the station has at least three turrets", turrets.size() >= 3, str(turrets.size()))
	if turrets.size() < 3:
		return
	# Paint 20 hull cells before the raid, so the hash proves paint comes back too.
	var hull := _hull_cells(g, 150, {})
	_check("setup: 150 plain hull cells to lose", hull.size() == 150, str(hull.size()))
	var painted: Array[Vector3i] = []
	for k in 20:
		painted.append(hull[k])
	var colour := 0
	for i in range(1, Blocks.PAINT.size()):
		if b.paint_usable(i):
			colour = i
			break
	_check("setup: a paint colour the player may use", colour > 0)
	st.set_paint(painted, colour)
	var hash0 := _grid_hash(st)
	var snap := RaidReport.snapshot(st)
	# The raid: two turrets whole, three sockets of a third (anchor stands), 150 hull cells.
	var gone: Array[Vector3i] = []
	var t0_cells := Modules.module_cells(g, turrets[0])
	gone.append_array(t0_cells)
	gone.append_array(Modules.module_cells(g, turrets[1]))
	var sockets := Modules.module_cells(g, turrets[2])
	sockets.erase(turrets[2])
	var third := 3
	for k in third:
		gone.append(sockets[k])
	gone.append_array(hull)
	st.remove_cells(gone)
	var damaged := _grid_hash(st)
	var s_damaged := _storage(st)
	var r := _make_report(snap, st)
	var lost_total := (r["lost"] as Dictionary)["total"] as int
	var cost := (r["repair"] as Dictionary)["cost"] as Dictionary
	print("MEASURE damage: %d cells lost, report repair %s, fix record %d bytes raw, %d chars" % [lost_total, Economy.cost_text(cost), r["fix_raw"] as int, (r["fix"] as String).length()])
	_check("damage: at least 100 cells lost and each is a record", lost_total >= 100 and (r["fix_n"] as int) == lost_total, "%d / %d" % [lost_total, r["fix_n"] as int])
	_check("damage: the grid really differs", damaged != hash0)
	var p := RaidRepair.plan(st, m.raid_log.reports, b)
	_check("plan: every lost cell is in the batch at the report's price",
			(p["count"] as int) == lost_total and _cost_diff(p["cost"] as Dictionary, cost) < 1e-6,
			"count %d of %d, cost %s vs %s" % [p["count"] as int, lost_total, Economy.cost_text(p["cost"] as Dictionary), Economy.cost_text(cost)])
	_check("plan: the text names the turrets and the price", (p["text"] as String).contains("turrets") and (p["text"] as String).contains("Steel"), p["text"] as String)

	# --- full repair ------------------------------------------------------------------------------------------
	var steps0 := b.undo_steps()
	var s0 := _storage(st)
	var res := RaidRepair.run(m, m.raid_log)
	var paid := _paid(s0, _storage(st))
	_check("repair: ok, all lost cells placed", res["ok"] as bool and (res["placed"] as int) == lost_total, "%s %s" % [res["text"] as String, res["placed"]])
	_check("repair: the grid hash is the pre-raid hash again (ids, rotation, paint)", _grid_hash(st) == hash0)
	print("MEASURE repair: reported %s, paid %s, max deviation %.12f" % [Economy.cost_text(cost), Economy.cost_text(paid), _cost_diff(paid, cost)])
	_check("repair: the storage paid exactly the reported cost", _cost_diff(paid, cost) < 1e-6, "paid %s reported %s" % [paid, cost])
	_check("repair: one undo step", b.undo_steps() == steps0 + 1, "%d -> %d" % [steps0, b.undo_steps()])
	_check("repair: the report keeps nothing open and counts what came back",
			(r["fix_n"] as int) == 0 and (r["repaired"] as int) == lost_total, "%s / %s" % [r["fix_n"], r["repaired"]])
	_check("repair: the text says what was done", (res["text"] as String).begins_with("Repaired %d blocks" % lost_total), res["text"] as String)
	var again := RaidRepair.run(m, m.raid_log)
	_check("repair again: nothing to do, nothing paid", not (again["ok"] as bool) and _storage_diff(_storage(st), _storage_after(s0, paid)) < 1e-9
			and b.undo_steps() == steps0 + 1, again["text"] as String)
	var ur := _undo()
	_check("undo: one build.undo takes the whole repair back (grid and storage)",
			ur.ok and _grid_hash(st) == damaged and _storage_diff(_storage(st), s_damaged) < 1e-9, "%s %s" % [ur.code, ur.reason])

	# --- a lack of Steel: all turrets first, hull with what is left ------------------------------------------
	var t_steel := 2.0 * (Economy.cost_of(Blocks.TURRET)[Economy.STEEL] as float) + (Economy.cost_of(Blocks.TURRET)[Economy.STEEL] as float) * 3.0 / 9.0
	_make_report(snap, st)
	_fill_storage(st, 100000.0)
	st.storage[Economy.STEEL] = t_steel + 40.0
	var s1 := _storage(st)
	var res1 := RaidRepair.run(m, m.raid_log)
	var tiers1 := (res1["plan"] as Dictionary)["tiers"] as Dictionary
	var left1 := (res1["plan"] as Dictionary)["left"] as Dictionary
	var short1 := (res1["plan"] as Dictionary)["short"] as Dictionary
	_check("Steel short: every turret cell is back, the hull only in part",
			res1["ok"] as bool and (tiers1.get("turrets", 0) as int) > 0 and not left1.has("turrets") and left1.has("hull")
			and (tiers1.get("hull", 0) as int) + (tiers1.get("core path", 0) as int) == 40, "%s | left %s" % [tiers1, left1])
	_check("Steel short: the turret modules stand whole again",
			Modules.module_cells(g, turrets[0]).size() == Modules.footprint_ids(Blocks.TURRET).size()
			and Modules.module_cells(g, turrets[1]).size() == Modules.footprint_ids(Blocks.TURRET).size()
			and Modules.module_cells(g, turrets[2]).size() == Modules.footprint_ids(Blocks.TURRET).size())
	_check("Steel short: the shortfall is named (Steel, hull) with its amount",
			short1.has(Economy.STEEL) and absf((short1[Economy.STEEL] as float) - float(hull.size() - 40)) < 1e-6
			and (res1["text"] as String).contains("hull") and (res1["text"] as String).contains("%d Steel" % (hull.size() - 40)), "%s | %s" % [short1, res1["text"] as String])
	_check("Steel short: the Steel is used up, not wasted", (st.amount(Economy.STEEL)) < 1.0, str(st.amount(Economy.STEEL)))
	_check("Steel short: the open rest stays in the report", (m.raid_log.reports[0]["fix_n"] as int) == hull.size() - 40, str(m.raid_log.reports[0]["fix_n"]))
	# A second press with enough Steel finishes it; both presses together paid the reported price.
	var steel_left := st.amount(Economy.STEEL)
	st.storage[Economy.STEEL] = 100000.0
	var res1b := RaidRepair.run(m, m.raid_log)
	_check("Steel short: the second press completes the repair to the pre-raid hash", res1b["ok"] as bool and _grid_hash(st) == hash0, res1b["text"] as String)
	var paid_both := _paid(s1, _storage(st))
	# Steel was topped up between the presses: take the top-up out of the comparison.
	paid_both[Economy.STEEL] = (paid_both.get(Economy.STEEL, 0.0) as float) + (100000.0 - steel_left)
	_check("Steel short: two presses together cost exactly the reported price", _cost_diff(paid_both, cost) < 1e-6, "%s vs %s" % [paid_both, cost])
	_undo()
	_undo()
	_check("Steel short: two undos restore the damaged grid", _grid_hash(st) == damaged)

	# --- half of everything: turrets first, the shortfall named --------------------------------------------------
	_make_report(snap, st)
	for it: String in cost:
		st.storage[it] = (cost[it] as float) / 2.0
	var half := _storage(st)
	var res2 := RaidRepair.run(m, m.raid_log)
	var plan2 := res2["plan"] as Dictionary
	var tiers2 := plan2["tiers"] as Dictionary
	var left2 := plan2["left"] as Dictionary
	var short2 := plan2["short"] as Dictionary
	print("MEASURE half storage: %s" % res2["text"])
	_check("half storage: ok, partly repaired", res2["ok"] as bool and (res2["placed"] as int) > 0 and (res2["placed"] as int) < lost_total, res2["text"] as String)
	_check("half storage: a turret is rebuilt before any hull cell is paid", (tiers2.get("turrets", 0) as int) > 0, str(tiers2))
	var whole := Modules.footprint_ids(Blocks.TURRET).size()
	_check("half storage: a lost turret stands whole again before sockets of a standing one are paid",
			Modules.module_cells(g, turrets[0]).size() == whole or Modules.module_cells(g, turrets[1]).size() == whole,
			"%d %d" % [Modules.module_cells(g, turrets[0]).size(), Modules.module_cells(g, turrets[1]).size()])
	_check("half storage: nothing chosen cost more than half", _storage_ok(st, half), "")
	_check("half storage: the shortfall is named with the scarce items",
			not short2.is_empty() and (res2["text"] as String).contains("Not rebuilt for lack of storage") and (res2["text"] as String).contains("short"), res2["text"] as String)
	# Priority: every cell left over is of a tier at or after the last tier that got anything.
	var left_first := -1
	var last_done := -1
	for t in RaidRepair.TIER_NAMES.size():
		if left2.has(RaidRepair.TIER_NAMES[t]) and left_first < 0:
			left_first = t
		if tiers2.has(RaidRepair.TIER_NAMES[t]):
			last_done = t
	_check("half storage: the turrets are served before the hull (hull cells are chosen only after the turret tier was tried)",
			tiers2.has("turrets") and (left_first < 0 or left_first >= 1), "%s | %s" % [tiers2, left2])
	_check("half storage: whatever was left is still open in the report", (m.raid_log.reports[0]["fix_n"] as int) == lost_total - (res2["placed"] as int),
			"%s of %d, placed %d" % [m.raid_log.reports[0]["fix_n"], lost_total, res2["placed"]])
	_undo()

	# --- not enough Parts for a turret: no turret, the hull still comes ---------------------------------------------
	_make_report(snap, st)
	_fill_storage(st, 100000.0)
	st.storage[Economy.PARTS] = 1.0
	var res3 := RaidRepair.run(m, m.raid_log)
	var plan3 := res3["plan"] as Dictionary
	var tiers3 := plan3["tiers"] as Dictionary
	var hull3 := (tiers3.get("hull", 0) as int) + (tiers3.get("core path", 0) as int)
	_check("Parts short: no turret affordable, named; the hull is rebuilt in full",
			res3["ok"] as bool and not (plan3["tiers"] as Dictionary).has("turrets") and (plan3["left"] as Dictionary).has("turrets")
			and (plan3["short"] as Dictionary).has(Economy.PARTS) and (res3["text"] as String).contains("Parts") and hull3 == hull.size(),
			"%s | %s" % [plan3["tiers"], res3["text"] as String])
	_undo()

	# --- another block sits in a lost cell ---------------------------------------------------------------------------
	_make_report(snap, st)
	_fill_storage(st, 100000.0)
	var blocker := hull[0]
	_check("occupied: the host takes a different block into a lost cell",
			_cmds.submit("local", "build.place", {"target": "station", "cells": [[blocker.x, blocker.y, blocker.z]], "ids": [Blocks.ARMOR]}, "ui").ok)
	var steps4 := b.undo_steps()
	var res4 := RaidRepair.run(m, m.raid_log)
	_check("occupied: the rest is repaired, the one cell is named as skipped",
			res4["ok"] as bool and (res4["placed"] as int) == lost_total - 1 and (res4["text"] as String).contains("Skipped: 1 block (%s): another block sits there now" % Blocks.NAME[Blocks.S_HULL])
			and b.undo_steps() == steps4 + 1, res4["text"] as String)
	_check("occupied: the report keeps that cell", (m.raid_log.reports[0]["fix_n"] as int) == 1, str(m.raid_log.reports[0]["fix_n"]))
	var res4b := RaidRepair.run(m, m.raid_log)
	_check("occupied: a second press changes nothing and says why", not (res4b["ok"] as bool) and (res4b["text"] as String).contains("another block sits there now"), res4b["text"] as String)
	_undo()
	_undo()

	# --- bodies sit in lost cells (wreckage next to a lost turret): plan, button, repair and undo ---------------------------
	_make_report(snap, st)
	_fill_storage(st, 100000.0)
	var t0_socket := t0_cells[t0_cells.size() - 1]
	var t2_socket := sockets[1]
	var blockers: Array[StaticBody3D] = []
	for bc: Vector3i in [t0_socket, t2_socket, hull[5]]:
		blockers.append(_blocker_at(st, bc))
	await physics_frame
	await physics_frame
	_check("blocked: setup, the three cells are held by other bodies",
			BuildMode.cell_blocked(st, t0_socket) and BuildMode.cell_blocked(st, t2_socket) and BuildMode.cell_blocked(st, hull[5]))
	var lost_before := _grid_hash(st)
	_check("blocked: setup, the grid is the damaged one", lost_before == damaged)
	var s_before := _storage(st)
	var want := lost_total - t0_cells.size() - 2   # the whole lost turret waits (one socket blocked), one socket, one hull cell
	var pb := RaidRepair.plan_checked(st, m.raid_log.reports, b)
	print("MEASURE blocked plan: %d of %d cells, %s" % [pb["count"] as int, lost_total, pb["text"] as String])
	_check("blocked: the plan leaves out the blocked cells and the turret they belong to (no crippled turret at full price)",
			(pb["count"] as int) == want and (pb["text"] as String).contains("something is in the way"), "%d want %d | %s" % [pb["count"] as int, want, pb["text"] as String])
	var turret_cell_in_plan := false
	for pc in pb["cells"] as Array[Vector3i]:
		if t0_cells.has(pc):
			turret_cell_in_plan = true
	_check("blocked: no cell of the blocked turret is in the batch", not turret_cell_in_plan)
	var panel_b := m.raid_report_panel
	panel_b.open()
	_check("blocked: the Repair button is on while something can be rebuilt and its text counts the blocked cells",
			not panel_b._button.disabled and (panel_b._extra_text() as String).contains("Rebuilds %d blocks" % want), panel_b._extra_text() as String)
	var steps_b := b.undo_steps()
	var rb := RaidRepair.run(m, m.raid_log)
	_check("blocked: one press rebuilds all that can be, in one undo step",
			rb["ok"] as bool and (rb["placed"] as int) == want and b.undo_steps() == steps_b + 1 and (rb["text"] as String).contains("something is in the way"), rb["text"] as String)
	_check("blocked: the report keeps exactly the blocked cells", (m.raid_log.reports[0]["fix_n"] as int) == t0_cells.size() + 2, str(m.raid_log.reports[0]["fix_n"]))
	_check("blocked: afterwards the cells stay empty, the rest stands", st.grid.get_at(t0_socket.x, t0_socket.y, t0_socket.z) == 0
			and st.grid.get_at(hull[5].x, hull[5].y, hull[5].z) == 0 and st.grid.get_at(turrets[0].x, turrets[0].y, turrets[0].z) == 0)
	var plan_rest := RaidRepair.plan_checked(st, m.raid_log.reports, b)
	panel_b.refresh()
	_check("blocked: nothing left that can be built: the plan is empty and the button is OFF (not a click that finds out)",
			(plan_rest["count"] as int) == 0 and panel_b._button.disabled, "%d | %s" % [plan_rest["count"] as int, plan_rest["text"] as String])
	var repair_hash := _grid_hash(st)
	var steps_c := b.undo_steps()
	var s_c := _storage(st)
	var rc := RaidRepair.run(m, m.raid_log)
	_check("blocked: a press with only blocked cells left changes nothing (no step, no payment, no grid change)",
			not (rc["ok"] as bool) and b.undo_steps() == steps_c and _grid_hash(st) == repair_hash and _storage_diff(_storage(st), s_c) == 0.0, rc["text"] as String)
	var ub := _undo()
	_check("blocked: undo of the partial repair restores exactly the pre-repair grid and storage",
			ub.ok and _grid_hash(st) == lost_before and _storage_diff(_storage(st), s_before) < 1e-9, "%s %s" % [ub.code, ub.reason])
	var redo := _cmds.submit("local", "build.redo", {"target": "station"}, "ui")
	_check("blocked: redo brings the partial repair back, undo again restores the damaged grid",
			redo.ok and _grid_hash(st) == repair_hash and _undo().ok and _grid_hash(st) == lost_before)
	# The report does not follow an undo (it lists what was lost in the raid): make it again, the wreckage drifts off.
	_make_report(snap, st)
	for bl in blockers:
		bl.queue_free()
	await physics_frame
	await physics_frame
	var rf := RaidRepair.run(m, m.raid_log)
	_check("blocked: once the cells are free one press rebuilds everything, the grid is the pre-raid grid",
			rf["ok"] as bool and (rf["placed"] as int) == lost_total and _grid_hash(st) == hash0, rf["text"] as String)
	_undo()
	_check("blocked: undo brings the damaged grid back exactly", _grid_hash(st) == damaged and _storage_diff(_storage(st), s_before) < 1e-9)
	panel_b.close()

	# --- the batch cap ---------------------------------------------------------------------------------------------
	_make_report(snap, st)
	_fill_storage(st, 100000.0)
	var cap0 := Tuning.g().build_max_cells
	Tuning.g().build_max_cells = 60
	var res5 := RaidRepair.run(m, m.raid_log)
	_check("cap: one press places at most the cap and says a second press follows",
			res5["ok"] as bool and (res5["placed"] as int) <= 60 and (res5["placed"] as int) > 0 and (res5["text"] as String).contains("second press"), res5["text"] as String)
	var presses := 1
	while (m.raid_log.reports[0]["fix_n"] as int) > 0 and presses < 8:
		var more := RaidRepair.run(m, m.raid_log)
		if not (more["ok"] as bool):
			break
		presses += 1
	Tuning.g().build_max_cells = cap0
	_check("cap: a few presses bring the pre-raid hash back (%d presses)" % presses, _grid_hash(st) == hash0 and presses >= 3, "%d presses" % presses)
	for k in presses:
		_undo()
	_check("cap: every press was one undo step", _grid_hash(st) == damaged)

	# --- the host still checks: out of dock range ----------------------------------------------------------------------
	_make_report(snap, st)
	m.player.global_position = st.com_world() + Vector3(0, 0, Tuning.g().dock_range * 8.0)
	var s6 := _storage(st)
	var res6 := RaidRepair.run(m, m.raid_log)
	_check("range: out of dock range the host refuses, nothing changes",
			not (res6["ok"] as bool) and _grid_hash(st) == damaged and _storage_diff(_storage(st), s6) == 0.0 and (m.raid_log.reports[0]["fix_n"] as int) == lost_total,
			res6["text"] as String)
	m.player.global_position = st.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)

	# --- a report from before a save and load repairs too -------------------------------------------------------------
	var saved := m.raid_log.save()
	m.raid_log.reports.clear()
	m.raid_log.load_saved(saved)
	_fill_storage(st, 100000.0)
	var res7 := RaidRepair.run(m, m.raid_log)
	_check("save: a report that went through the save format repairs to the pre-raid hash", res7["ok"] as bool and _grid_hash(st) == hash0, res7["text"] as String)
	_undo()

	# --- the panel: I, the Repair button, R (restart, not ours), Esc -----------------------------------------------------------------
	_make_report(snap, st)
	_fill_storage(st, 100000.0)
	var panel := m.raid_report_panel
	panel.toggle()
	var btn: Button = panel._button
	_check("panel: I opens it as a modal screen with a live Repair button", panel.visible and UiModal.top() == panel and btn.visible and not btn.disabled)
	_check("panel: it shows what the repair would do", (panel._extra_text() as String).contains("Rebuilds %d blocks" % lost_total), panel._extra_text() as String)
	var steps8 := b.undo_steps()
	btn.pressed.emit()
	_check("panel: the button repairs to the pre-raid hash in one undo step", _grid_hash(st) == hash0 and b.undo_steps() == steps8 + 1)
	_check("panel: afterwards the button is off and the panel says what was done", btn.disabled and (panel._note as String).begins_with("Repaired %d blocks" % lost_total), panel._note as String)
	panel.toggle()
	_check("panel: I closes it and frees the mouse (no modal left)", not panel.visible and not UiModal.is_open())
	_undo()
	_make_report(snap, st)
	panel.toggle()
	# R is the global restart action (main._process polls it, ignoring set_input_as_handled): through the real Input
	# path, with the panel open, it must neither restart the game nor repair (the panel owns no R key).
	var main_id := _main.get_instance_id()
	var damaged_hash := _grid_hash(st)
	Input.use_accumulated_input = false
	Input.parse_input_event(_key_event(KEY_R, true))
	await process_frame
	await process_frame
	Input.parse_input_event(_key_event(KEY_R, false))
	await process_frame
	_check("panel: R through Input does not restart the game", is_instance_valid(_main) and _main.get_instance_id() == main_id and _main.is_inside_tree()
			and not _main.is_queued_for_deletion())
	_check("panel: R does not repair either (the button is the one way)", is_instance_valid(_main) and _grid_hash(st) == damaged_hash and damaged_hash != hash0)
	Input.use_accumulated_input = true
	_check("panel: the button label promises no key", not btn.text.contains("(R)"), btn.text)
	var esc := InputEventAction.new()
	esc.action = "pause"
	esc.pressed = true
	panel._unhandled_input(esc)
	_check("panel: Esc closes it", not panel.visible and not UiModal.is_open())
	# Esc in build mode with the report open closes only the report (the playtest left build mode and kept the panel).
	_check("esc: build mode opens", b.enter() and b.active)
	panel.open()
	_check("esc: the report is open on top of build mode", panel.visible and UiModal.top() == panel)
	Input.use_accumulated_input = false
	Input.parse_input_event(_key_event(KEY_ESCAPE, true))
	await process_frame
	Input.parse_input_event(_key_event(KEY_ESCAPE, false))
	await process_frame
	_check("esc: the first Esc (real input) closes the report and build mode stays", not panel.visible and not UiModal.is_open() and b.active
			and not paused)
	Input.parse_input_event(_key_event(KEY_ESCAPE, true))
	await process_frame
	Input.parse_input_event(_key_event(KEY_ESCAPE, false))
	await process_frame
	Input.use_accumulated_input = true
	_check("esc: the second Esc leaves build mode, no pause screen", not b.active and not paused)
	panel.close()
	_undo()
	_make_report(snap, st)
	_fill_storage(st, 0.0)
	panel.toggle()
	_check("panel: with an empty storage the button is off and the reason is shown", btn.disabled and (panel._extra_text() as String).contains("lack of storage"), panel._extra_text() as String)
	panel.toggle()


## A small static body in the middle of cell `c` of `st` (wreckage, a drifting rock): `BuildMode.cell_blocked` sees it.
func _blocker_at(st: Station, c: Vector3i) -> StaticBody3D:
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var sph := SphereShape3D.new()
	sph.radius = 0.3 * st.voxel_size
	cs.shape = sph
	body.add_child(cs)
	_main.add_child(body)
	body.global_position = st.cell_center_world(c)
	return body


func _storage_after(before: Dictionary, paid: Dictionary) -> Dictionary:
	var out := before.duplicate()
	for it: String in paid:
		out[it] = (before[it] as float) - (paid[it] as float)
	return out


## No item of the storage went below zero.
func _storage_ok(st: Station, half: Dictionary) -> bool:
	for it: String in half:
		if st.amount(it) < -1e-9 or st.amount(it) > (half[it] as float) + 1e-9:
			return false
	return true
