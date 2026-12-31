extends SceneTree
## Fitting and build mode (docs/plan-sandbox-2-items.md, lane B): the exchange of items between storage, hold and parts,
## every build path that takes a part away or brings it back, the numbers with items, and the ship swap. An item is
## never made and never lost: its count over hulls + hold + storage is checked after every step.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_fitting.gd

var _failed := 0
var _main: Main
var _cmds: Commands
var _scratch := ""

var _laser := Items.make_id("laser_s", 1, "long")
var _laser2 := Items.make_id("laser_s", 3, "focus")
var _hold_m := Items.make_id("cargo_m", 3, "large")
var _drive := Items.make_id("thruster_m", 3, "sprint")
var _shield := Items.make_id("shield_m", 3, "deep")
var _miner := Items.make_id("mining_laser", 3, Items.variants("mining_laser")[0])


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
	_scratch = OS.get_user_data_dir().path_join("fitting_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	_wipe(_scratch.path_join("ships"))
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	_cmds = Commands.of(_main)
	_stock()
	await _dock()
	_test_fit()
	_test_build_paths()
	_test_station()
	_test_away()
	_test_numbers()
	await _test_panel()
	await _test_shot_off()
	_test_idle_lasers()
	_test_swap()
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------------

## The parked ships of an earlier run.
func _wipe(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for f in d.get_files():
		d.remove(f)
	for f in d.get_directories():
		d.remove(f)

## Beside the home station, at rest and docked, with a shipyard that sells every part.
func _dock() -> void:
	_main.station.shipyard_level = 5
	_main.player.global_position = _main.station.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)
	_main.player.linear_velocity = Vector3.ZERO
	for i in 30:
		await physics_frame


func _stock() -> void:
	for item: String in Economy.ITEMS:
		_main.station.storage[item] = 100000.0


## Units of item `id` anywhere: on a part of the ship or the station, in the hold, in the storage.
func _count(id: String) -> int:
	var n := 0.0
	for body: VoxelBody in [_main.player, _main.station]:
		n += float(body.grid.items.values().count(id))
	n += _main.player.goods.get(id, 0.0) as float
	n += _main.station.storage.get(id, 0.0) as float
	return roundi(n)


func _counts() -> String:
	var out: Array = []
	for id: String in [_laser, _laser2, _hold_m, _drive, _shield, _miner]:
		out.append(_count(id))
	return str(out)


## `n` free cells on the hull of the ship, apart from each other, for single-cell mounts.
func _spots(n: int) -> Array[Vector3i]:
	var s := _main.player
	var out: Array[Vector3i] = []
	for x in range(0, s.grid.sx, 2):
		for z in range(0, s.grid.sz, 2):
			for y in range(s.grid.sy - 2, -1, -1):
				if s.grid.get_at(x, y, z) != 0:
					if out.size() < n and s.grid.get_at(x, y, z) == Blocks.HULL:
						out.append(Vector3i(x, y + 1, z))
					break
	return out


func _cmd(cmd: String, args: Dictionary) -> CmdResult:
	return _cmds.submit("local", cmd, args, "ui")


func _cells(cells: Array[Vector3i]) -> Array:
	var out: Array = []
	for c in cells:
		out.append([c.x, c.y, c.z])
	return out


func _place(c: Vector3i, id: int, kind := "ship") -> CmdResult:
	return _cmd("build.place", {"target": kind, "cells": _cells([c]), "ids": [id]})


func _remove(c: Vector3i, kind := "ship") -> CmdResult:
	return _cmd("build.remove", {"target": kind, "cells": _cells([c])})


func _undo(kind := "ship") -> CmdResult:
	return _cmd("build.undo", {"target": kind})


func _redo(kind := "ship") -> CmdResult:
	return _cmd("build.redo", {"target": kind})


func _on(c: Vector3i) -> String:
	return _main.player.grid.items.get(c, "") as String


func _in_storage(id: String) -> int:
	return roundi(_main.station.amount(id))


# --- the exchange ----------------------------------------------------------------------------------

var _gun := Vector3i.ZERO
var _cargo := Vector3i.ZERO
var _thr := Vector3i.ZERO
var _gen := Vector3i.ZERO


func _test_fit() -> void:
	var ship := _main.player
	var home := _main.station
	_check("boot: the ship is docked at home", _main.docked_at == "home", _main.docked_at)
	var opened := _main.build.active or _main.build.enter()
	_main.build.set_target(ship)   # at the dock it opens on the station
	_check("build mode opens", opened and _main.build.target == ship, _main.build.refusal())
	var spots := _spots(6)
	_check("room for the parts", spots.size() == 6, str(spots.size()))
	_thr = spots[0]
	_cargo = spots[2]
	_gun = spots[3]
	# The starter's own generator: a fighter takes no second one.
	_gen = ship.grid.coords(ship.grid.cells.find(Blocks.SHIELD_M))
	for part: Array in [[_thr, Blocks.THRUSTER_M], [_cargo, Blocks.CARGO_M], [_gun, Blocks.LASER_M]]:
		var r := _place(part[0] as Vector3i, part[1] as int)
		_check("place %s" % Blocks.NAME[part[1] as int], r.ok, r.reason)
	var mounts := Fitting.mounts(ship)
	var mine: Array[int] = []
	var labels := {}
	for m in mounts:
		var at := m["cell"] as Vector3i
		if [_thr, _gen, _cargo, _gun].has(at):
			mine.append(m["block"] as int)
			labels[m["block"]] = m["label"]
	_check("mounts: weapons, shields, thrusters, cargo", mine == [Blocks.LASER_M, Blocks.SHIELD_M, Blocks.THRUSTER_M, Blocks.CARGO_M],
			str(mine))
	_check("mounts: a part is named by its kind", (labels.get(Blocks.LASER_M, "") as String) == Items.base_name(Items.bases_for_block(Blocks.LASER_M)[0]),
			str(labels))
	_check("mounts: a laser block takes gun and mining lasers", not (mounts[0]["base_ids"] as Array).is_empty()
			and Items.bases_for_block(Blocks.LASER_M).has("mining_laser"))

	var plain := mounts.filter(func(m: Dictionary) -> bool: return (m["block"] as int) == Blocks.LASER)
	_check("mounts: the plain lasers of the starter ship take the items of the small laser mount", plain.size() == 2
			and Items.fits(_laser, Blocks.LASER) and Items.fits(_miner, Blocks.LASER) and not Items.fits(_shield, Blocks.LASER), str(plain.size()))
	for id: String in [_laser, _laser2, _hold_m, _drive, _shield, _miner]:
		home.storage[id] = 1.0
	_check("fitting: what goes there, best first", Fitting.fitting(ship, _gun, home.storage) == [_laser2, _miner, _laser]
			or Fitting.fitting(ship, _gun, home.storage) == [_miner, _laser2, _laser], str(Fitting.fitting(ship, _gun, home.storage)))
	_check("fitting: nothing for a hull cell", Fitting.fitting(ship, _gun - Vector3i.UP, home.storage).is_empty())

	var before := _counts()
	var r := _cmd("item_fit", {"target": "ship", "cells": _cells([_gun]), "id": _hold_m})
	_check("fit: a wrong part refuses and changes nothing", not r.ok and _on(_gun) == "" and _in_storage(_hold_m) == 1 and _counts() == before, r.reason)
	r = _cmd("item_fit", {"target": "ship", "cells": _cells([_gun - Vector3i.UP]), "id": _laser})
	_check("fit: a hull cell refuses", not r.ok and _counts() == before, r.reason)
	_check("fit: an item nobody has refuses", Fitting.fit(ship, _gun, Items.make_id("laser_s", 4, "long"), ship, home) != ""
			and _on(_gun) == "")
	r = _cmd("item_fit", {"target": "ship", "cells": _cells([_gun]), "id": _laser})
	_check("fit: the item leaves the storage for the part", r.ok and _on(_gun) == _laser and _in_storage(_laser) == 0 and _counts() == before, r.reason)
	_check("fit: the design has it", ship.design.items.get(_gun, "") == _laser)
	r = _cmd("item_fit", {"target": "ship", "cells": _cells([_gun]), "id": _laser2})
	_check("fit: the old one goes back to the storage", r.ok and _on(_gun) == _laser2 and _in_storage(_laser) == 1
			and _in_storage(_laser2) == 0 and _counts() == before, r.reason)
	_check("fit: the same again is refused", Fitting.fit(ship, _gun, _laser2, ship, home) != "" and _counts() == before)
	r = _cmd("item_take", {"target": "ship", "cells": _cells([_gun])})
	_check("take: into the storage", r.ok and _on(_gun) == "" and _in_storage(_laser2) == 1 and _counts() == before, r.reason)
	_check("take: a plain part has nothing", Fitting.take(ship, _gun, ship, home) != "" and _counts() == before)

	# From the hold, at home: the old one goes where the new one came from.
	home.storage.erase(_laser2)
	ship.give_back(_laser2, 1.0)
	_check("fit: from the storage first", Fitting.fit(ship, _gun, _laser, ship, home) == "" and _in_storage(_laser) == 0)
	_check("fit: else from the hold, old one back into the hold", Fitting.fit(ship, _gun, _laser2, ship, home) == ""
			and (ship.goods.get(_laser, 0.0) as float) == 1.0 and not ship.goods.has(_laser2) and _counts() == before, str(ship.goods))
	ship.take_hold(_laser, 1.0)
	home.storage[_laser] = 1.0


# --- build paths -----------------------------------------------------------------------------------

func _test_build_paths() -> void:
	var ship := _main.player
	var home := _main.station
	var build := _main.build
	var all := _counts()

	# Remove, undo, redo, undo.
	var r := _remove(_gun)
	_check("remove: the item goes into the storage", r.ok and ship.grid.get_at(_gun.x, _gun.y, _gun.z) == 0
			and _in_storage(_laser2) == 1 and _counts() == all and not ship.design.items.has(_gun), r.reason + _counts())
	r = _undo()
	_check("undo remove: fitted again from the storage", r.ok and _on(_gun) == _laser2 and _in_storage(_laser2) == 0
			and _counts() == all and not r.data.has("note"), r.reason)
	r = _redo()
	_check("redo remove: into the storage again", r.ok and _in_storage(_laser2) == 1 and _counts() == all, r.reason)
	r = _undo()
	_check("undo again", r.ok and _on(_gun) == _laser2 and _counts() == all, r.reason)

	# The item is gone when the undo comes: the part returns grey, and says so.
	_remove(_gun)
	home.storage.erase(_laser2)
	_check("panel: undo says the part is standard", build.step_history(false) and build.message == BuildMode.ITEM_GONE, build.message)
	_check("undo without the item: grey, nothing made", ship.grid.get_at(_gun.x, _gun.y, _gun.z) == Blocks.LASER_M and _on(_gun) == ""
			and _count(_laser2) == 0, _counts())
	home.storage[_laser2] = 1.0

	# Undo of a placement takes a part fitted since; redo fits it again.
	var spot := _spots(6)[4]
	_place(spot, Blocks.LASER_M)
	_cmd("item_fit", {"target": "ship", "cells": _cells([spot]), "id": _laser})
	_check("placed and fitted", _on(spot) == _laser and _counts() == all, _counts())
	r = _undo()
	_check("undo place: the item goes into the storage", r.ok and ship.grid.get_at(spot.x, spot.y, spot.z) == 0
			and _in_storage(_laser) == 1 and _counts() == all, r.reason + _counts())
	r = _redo()
	_check("redo place: fitted again", r.ok and _on(spot) == _laser and _in_storage(_laser) == 0 and _counts() == all, r.reason)
	_undo()
	home.storage.erase(_laser)
	r = _redo()
	_check("redo without the item: grey with the note", r.ok and _on(spot) == "" and r.data.get("note", "") == BuildMode.ITEM_GONE
			and _count(_laser) == 0, str(r.data))
	_remove(spot)
	home.storage[_laser] = 1.0

	# Replace never takes a mount; copy and paste make grey parts.
	_cmd("item_fit", {"target": "ship", "cells": _cells([_gun]), "id": _laser})
	r = _cmd("build.replace", {"target": "ship", "cells": _cells([_gun]), "id": Blocks.ARMOR})
	_check("replace: a mount stays with its item", not r.ok and _on(_gun) == _laser and _counts() == all, r.reason)
	var clip := build.copy_box(_gun, _gun)
	_check("copy: a clip", clip != null)
	var to := _spots(6)[5]
	var pasted := build.paste_at(to, clip)
	_check("paste: the copy is grey", pasted > 0 and ship.grid.items.size() == 1 and _on(_gun) == _laser and _counts() == all,
			"%d %s %s" % [pasted, ship.grid.items, build.message])
	_undo()
	_check("undo paste: nothing made", _counts() == all, _counts())
	build.set_tool(BuildMode.Tool.PLACE)

	# Box clear and the keys of remove all go through the same removal.
	var n := build.clear_box(_gun, _gun)
	_check("box clear: the item goes into the storage", n > 0 and _in_storage(_laser) == 1 and _counts() == all, _counts())
	_undo()
	_check("box clear undone: fitted", _on(_gun) == _laser and _counts() == all, _counts())

	# A refused removal leaves the item where it is.
	r = _cmd("build.remove", {"target": "ship", "cells": _cells([ship.grid.coords(ship.grid.first_of(Blocks.CORE))])})
	_check("refused removal: nothing moved", not r.ok and _on(_gun) == _laser and _counts() == all)


# --- shot off and built again by hand ---------------------------------------------------------------

func _shoot(body: VoxelBody, c: Vector3i) -> void:
	body.drop_cells(PackedInt32Array([body.grid.index(c.x, c.y, c.z)]))
	await physics_frame


func _test_shot_off() -> void:
	var ship := _main.player
	var home := _main.station
	_main.build.set_target(ship)
	var block := ship.grid.get_at(_gun.x, _gun.y, _gun.z)
	if _on(_gun) != "":
		Fitting.take(ship, _gun, ship, home)
	home.storage[_laser2] = 1.0
	Fitting.fit(ship, _gun, _laser2, ship, home)
	await _shoot(ship, _gun)
	_check("shot: the part and its item are gone from the hull", ship.grid.get_at(_gun.x, _gun.y, _gun.z) == 0 and _on(_gun) == "")
	var r := _place(_gun, block)
	_check("shot: the same part built by hand has its item again", r.ok and _on(_gun) == _laser2 and _count(_laser2) == 1, "%s %s %s %s" % [r.reason, r.data, ship.grid.items, ship.design.items])
	r = _undo()
	_check("shot: undo sends it to the storage, once", r.ok and _in_storage(_laser2) == 1 and _count(_laser2) == 1, r.reason)
	r = _redo()
	_check("shot: redo fits it, once", r.ok and _on(_gun) == _laser2 and _count(_laser2) == 1, r.reason)
	await _shoot(ship, _gun)
	r = _place(_gun, Blocks.HULL)
	_check("shot: another block in its place sends the item to the storage", r.ok and _in_storage(_laser2) == 1 and _count(_laser2) == 1
			and not ship.design.items.values().has(_laser2), r.reason)
	_remove(_gun)
	_place(_gun, block)
	_check("shot: and it does not come twice", _count(_laser2) == 1 and _on(_gun) == "")

	# A gun of the station, remembered by a raid report.
	_main.build.set_target(home)
	var at := home.grid.coords(Modules.anchors(home.grid, Blocks.TURRET)[0])
	var gun := Items.make_id("laser_m", 2, "long")
	for other: Array in [[Blocks.TURRET, true], [Blocks.HULL, false]]:
		home.storage[gun] = 1.0
		_check("raid: fitted", Fitting.fit(home, at, gun, ship, home) == "")
		var stable := at + BuildUndo.offset_of(home)
		_remove(at, "station")
		home.storage.erase(gun)   # as shot: the gun with its item, and the report knows it
		_main.raid_log.reports.append({"fix_items": [[stable.x, stable.y, stable.z, gun]]})
		r = _place(at, other[0] as int, "station")
		_check("raid: %s built by hand, the item is %s" % [Blocks.NAME[other[0] as int], "on it" if other[1] else "in the storage"], r.ok
				and _count(gun) == 1 and (home.grid.items.get(at, "") == gun) == (other[1] as bool), r.reason)
		_check("raid: the report hands it out no more", RaidReport.held_items(_main.raid_log.reports).is_empty())
		_main.raid_log.reports.clear()
		if other[1] as bool:
			Fitting.take(home, at, ship, home)
		home.storage.erase(gun)
	_main.build.set_target(ship)


# --- more lasers than fire -------------------------------------------------------------------------

func _test_idle_lasers() -> void:
	var ship := _main.player
	var home := _main.station
	_main.build.set_target(ship)
	_main.state.creative = true   # no limit of mounts there: the only place where more lasers stand than fire
	for spot in _spots(24):
		if ship.lasers_local.size() < 10:
			_place(spot, Blocks.LASER)
	_main.state.creative = false
	var n := ship.lasers_local.size()
	var cap := ship.max_lasers()
	_check("lasers: more than fire", n > cap, "%d of %d" % [n, cap])
	var last := ship.grid.coords(ship.laser_cell[n - 1])
	var before := Fitting.numbers(ship)
	home.storage[_laser2] = 1.0
	_check("lasers: a part on the last one", Fitting.fit(ship, last, _laser2, ship, home) == "")
	var after := Fitting.numbers(ship)
	_check("lasers: the one with a part fires first and counts", ship.laser_cell.find(ship.grid.index(last.x, last.y, last.z)) < cap
			and (after["dps"] as float) > (before["dps"] as float), "%s %s" % [before["dps"], after["dps"]])
	var one := Weapons.dps(Weapons.for_block(Blocks.LASER_M), ship.faction)
	_check("lasers: only those that fire count", (before["dps"] as float) < one * float(cap) + 0.5 + _turret_dps(ship), str(before["dps"]))
	Fitting.take(ship, last, ship, home)


func _turret_dps(ship: Ship) -> float:
	var out := 0.0
	for block: int in Blocks.NAME.size():
		var d := Weapons.for_block(block)
		if d != null and not Modules.family_ids(Blocks.LASER).has(block):
			out += Weapons.dps(d, ship.faction) * float(ship.grid.count_of(block))
	return out


# --- the home station ------------------------------------------------------------------------------

func _test_station() -> void:
	var st := _main.station
	var turrets := Modules.anchors(st.grid, Blocks.TURRET)
	_check("station: has a turret", not turrets.is_empty())
	if turrets.is_empty():
		return
	var at := st.grid.coords(turrets[0])
	var gun := Items.make_id("laser_m", 2, "long")
	st.storage[gun] = 1.0
	_main.player.give_back(gun, 1.0)
	var r := _cmd("item_fit", {"target": "station", "cells": _cells([at]), "id": gun})
	_check("station gun: from the storage, not the hold", r.ok and st.grid.items.get(at, "") == gun and _count(gun) == 2
			and (_main.player.goods.get(gun, 0.0) as float) == 1.0 and _in_storage(gun) == 0, r.reason)
	_check("station gun: not from the hold at all", Fitting.fit(st, at, Items.make_id("laser_m", 2, "focus"), _main.player, st) != "")
	_main.build.set_target(st)
	r = _remove(at, "station")
	_check("station: remove a turret, item into the storage", r.ok and _in_storage(gun) == 1 and _count(gun) == 2, r.reason)
	r = _undo("station")
	_check("station: undo fits it again", r.ok and st.grid.items.get(at, "") == gun and _in_storage(gun) == 0 and _count(gun) == 2, r.reason)
	_check("station: take off", Fitting.take(st, at, _main.player, st) == "" and _in_storage(gun) == 1 and _count(gun) == 2)
	_main.player.take_hold(gun, 1.0)
	st.storage.erase(gun)
	_main.build.set_target(_main.player)


# --- away from home --------------------------------------------------------------------------------

func _test_away() -> void:
	var ship := _main.player
	var home := _main.station
	var all := _counts()
	_check("away: the station's guns are out of reach", Fitting.fit(home, Vector3i.ZERO, _laser, ship, null) != "")
	home.storage.erase(_laser2)
	ship.give_back(_laser2, 1.0)
	_check("away: from the hold, the old one into the hold", Fitting.fit(ship, _gun, _laser2, ship, null) == "" and _on(_gun) == _laser2
			and (ship.goods.get(_laser, 0.0) as float) == 1.0 and _counts() == all, _counts())
	_check("away: the storage is out of reach", Fitting.fit(ship, _cargo, _hold_m, ship, null) != "" and _counts() == all)
	var cap := ship.cargo_cap
	ship.cargo_cap = 0.0
	_check("away: no room to take it off", Fitting.take(ship, _gun, ship, null) != "" and _on(_gun) == _laser2 and _counts() == all)
	ship.cargo_cap = 100000.0
	_check("away: take off into the hold", Fitting.take(ship, _gun, ship, null) == "" and (ship.goods.get(_laser2, 0.0) as float) == 1.0
			and _counts() == all, _counts())
	ship.cargo_cap = cap
	for id: String in [_laser, _laser2]:
		if ship.take_hold(id, 1.0) > 0.0:
			home.storage[id] = 1.0


# --- numbers ---------------------------------------------------------------------------------------

func _test_numbers() -> void:
	var ship := _main.player
	var home := _main.station
	var plain := Fitting.numbers(ship)
	var sheet := DesignSheet.measure_grid(ship.grid, ship.voxel_size, false)
	var live := DesignSheet.live(ship.grid, ship.voxel_size, ship.drive_scale, ship.torque_scale, ship.cargo_scale)
	_check("numbers: keys", plain.keys() == ["dps", "mining", "shield", "shield_regen", "thrust", "goods_cap", "ore_cap", "mass"], str(plain.keys()))
	_check("numbers: without items as the ship has them", is_equal_approx(plain["thrust"] as float, ship.thrust_max())
			and is_equal_approx(plain["goods_cap"] as float, ship.cargo_cap), "%s / %s %s" % [plain, ship.thrust_max(), ship.cargo_cap])
	for pair: Array in [[_gun, _laser2], [_cargo, _hold_m], [_thr, _drive], [_gen, _shield]]:
		var why := Fitting.fit(ship, pair[0] as Vector3i, pair[1] as String, ship, home)
		_check("numbers: fit %s" % pair[1], why == "", why)
	var full := Fitting.numbers(ship)
	for key: String in ["dps", "shield", "thrust", "goods_cap", "ore_cap"]:
		_check("numbers: %s rises with its item" % key, (full[key] as float) > (plain[key] as float), "%s %s" % [plain[key], full[key]])
	_check("numbers: thrust is what the ship pushes with", is_equal_approx(full["thrust"] as float, ship.thrust_max()),
			"%s %s" % [full["thrust"], ship.thrust_max()])
	var s2 := DesignSheet.measure_grid(ship.grid, ship.voxel_size, false)
	_check("sheet: dps, shield, thrust and hold with items", (s2["turrets"]["dps"] as float) > (sheet["turrets"]["dps"] as float)
			and (s2["shields"]["capacity"] as float) > (sheet["shields"]["capacity"] as float)
			and (s2["thrust"] as float) > (sheet["thrust"] as float) and (s2["cargo"] as float) > (sheet["cargo"] as float))
	var l2 := DesignSheet.live(ship.grid, ship.voxel_size, ship.drive_scale, ship.torque_scale, ship.cargo_scale)
	_check("live: thrust, goods and shield with items", (l2["thrust"] as float) > (live["thrust"] as float)
			and (l2["goods"] as float) > (live["goods"] as float) and (l2["shield"] as float) > (live["shield"] as float), "%s %s" % [live, l2])
	var with_block := DesignSheet.live_with(l2, PackedByteArray([Blocks.HULL]))
	_check("live: a block in hand keeps the items' share", is_equal_approx(with_block["goods"] as float, l2["goods"] as float))

	var rows := InspectorInfo.rows(ship, null)
	var text := ""
	for row in rows:
		text += "%s=%s\n" % [row[0], row[1]]
	_check("inspector: names a fitted item", text.contains(Items.title(_laser2)) and text.contains(Items.title(_shield)), text)
	_check("inspector: numbers as fitted", text.contains("%d dps" % roundi(full["dps"] as float)), text)

	var first := ship.grid.coords(ship.grid.first_of(Blocks.LASER))
	var k := ship.laser_cell.find(ship.grid.index(first.x, first.y, first.z))
	var cut := ship.laser_mod(k, true).mult("mining")
	home.storage[_miner] = 1.0
	_check("plain laser: a mining item counts in its beam", Fitting.fit(ship, first, _miner, ship, home) == ""
			and cut == 1.0 and ship.laser_mod(ship.laser_cell.find(ship.grid.index(first.x, first.y, first.z)), true).mult("mining") > 1.0)
	var back := VoxelGrid.new(1, 1, 1)
	back = GridCodec.decode(GridCodec.encode(ship.grid))
	_check("plain laser: its item is saved", back != null and back.items.get(first, "") == _miner)
	Fitting.take(ship, first, ship, home)
	home.storage.erase(_miner)
	var mining_before := Fitting.numbers(ship)["mining"] as float
	home.storage[_miner] = 1.0
	_check("numbers: a mining laser counts for mining", Fitting.fit(ship, _gun, _miner, ship, home) == ""
			and (Fitting.numbers(ship)["mining"] as float) > mining_before, str(Fitting.numbers(ship)))
	for c: Vector3i in [_gun, _cargo, _thr, _gen]:
		Fitting.take(ship, c, ship, home)
	_check("numbers: without items as before", Fitting.numbers(ship) == plain, "%s %s" % [plain, Fitting.numbers(ship)])
	_check("sheet: without items as before", DesignSheet.measure_grid(ship.grid, ship.voxel_size, false) == sheet)


func _panel(node: Node) -> BuildPanel:
	for c in node.get_children():
		if c is BuildPanel:
			return c as BuildPanel
		var deeper := _panel(c)
		if deeper != null:
			return deeper
	return null


# --- the panel -------------------------------------------------------------------------------------

func _test_panel() -> void:
	var build := _main.build
	var ship := _main.player
	var all := _counts()
	_check("select: a mount", build.select_mount(_gun) and build.selected_mount() == _gun)
	_check("select: a hull cell selects nothing", not build.select_mount(_gun - Vector3i.UP) and build.selected_mount() == Modules.NONE)
	build.select_mount(_gun)
	_check("panel: a click fits through the command", build.exchange_item(_laser) and _on(_gun) == _laser and _counts() == all, build.message)
	_check("panel: take off", build.exchange_item("") and _on(_gun) == "" and _counts() == all, build.message)
	var panel := _panel(_main)
	_check("panel: found", panel != null)
	await process_frame
	await process_frame
	panel.queue_redraw()
	await process_frame
	var row := (panel.get("_fit_ids") as Array).find(_laser)
	_check("panel: lists what fits", row >= 0, str(panel.get("_fit_ids")))
	panel.click("fit", row)
	_check("panel: click on a row", _on(_gun) == _laser and _counts() == all, build.message)
	await process_frame
	panel.click("takeoff", 0)
	_check("panel: click on take off", _on(_gun) == "" and _counts() == all, build.message)
	panel.click("unselect", 0)
	_check("panel: back", build.selected_mount() == Modules.NONE)
	build.select_mount(_gun)
	var diffs := BuildPanel.fit_differences(_laser2, _laser)
	_check("panel: differences say better and worse", diffs.any(func(d: Dictionary) -> bool: return (d["better"] as int) != 0), str(diffs))
	_main.docked_at = ""
	_main.seats.local_seat().docked_at = ""
	_check("panel: refused away from the dock, with a reason", not build.exchange_item(_laser) and build.message != "" and _on(_gun) == "")
	_main.docked_at = "home"
	_main.seats.local_seat().docked_at = "home"
	build.set_tool(BuildMode.Tool.BOX)
	_check("select: another tool drops it", build.selected_mount() == Modules.NONE)
	build.set_tool(BuildMode.Tool.PLACE)
	ship.update_mass()


# --- the ship swap ---------------------------------------------------------------------------------

func _test_swap() -> void:
	var home := _main.station
	var old := _main.player
	ShipPark.dir_override = _scratch.path_join("ships")
	_main.state.creative = true
	_check("swap: fitted", Fitting.fit(old, _gun, _laser, old, home) == "")
	old.give_back(_laser2, 1.0)
	home.storage.erase(_laser2)
	var all := _counts()
	var design := old.design.copy()   # carries the item: a design is taken without
	var bp := {"grid": design, "voxel_size": old.voxel_size, "cockpit": (old.cockpit_local - old.origin_offset) / old.voxel_size,
			"own_design": true}

	# A folder where the temporary file would go: the park cannot write.
	var bare := old.design.copy()
	bare.items.clear()
	var blocker := ShipPark.user_dir() + ShipPark._key(bare, old.voxel_size) + ShipPark.EXT + ".tmp"
	DirAccess.make_dir_recursive_absolute(blocker)
	var storage := _in_storage(_laser)
	_check("swap: a park that fails changes nothing", ShipPark.swap(_main, bp, FactionKits.PLAYER) != "" and _main.player == old
			and old.grid.items.get(_gun, "") == _laser and _in_storage(_laser) == storage and _counts() == all, _counts())
	DirAccess.remove_absolute(blocker)

	var why := ShipPark.swap(_main, bp, FactionKits.PLAYER)
	_check("swap: goes through", why == "" and _main.player != old, why)
	_check("swap: the new ship is standard, the items are in storage or hold", _main.player.grid.items.is_empty()
			and _in_storage(_laser) == 1 and (_main.player.goods.get(_laser2, 0.0) as float) == 1.0 and _count(_laser) == 1
			and _count(_laser2) == 1, "%s %s %s" % [_counts(), _main.player.grid.items, _main.player.goods])
	var parked := ShipPark.list()
	_check("swap: the parked ship holds no item", parked.size() == 1 and (parked[0]["bp"]["grid"] as VoxelGrid).items.is_empty())
	_main.state.creative = false
	ShipPark.dir_override = ""
