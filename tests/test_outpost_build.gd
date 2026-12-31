extends "res://tests/test_outposts.gd"
## Outposts, building and menu (docs/plan-sandbox-5-outposts.md, lane O2): the kit from the home workshop, founding
## with it, building at the outpost out of its own storage, its menu's commands and taking it down, with a ledger over
## every unit of goods and the home station byte for byte the same.

const KIT := "outpost_kit"
## A free spot of the foreign system, far from gates, stations and rocks (searched in `_spot`).
var _rng := RandomNumberGenerator.new()


func _run() -> void:
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("outpost_build_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	_rng.seed = 11
	_platform()
	await _kit()
	await _founding()
	await _placing()
	await _building()
	await _taking_down()
	await _design()
	await _menu()
	await _ledger()
	await _creative()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _cmd(m: Main, cmd: String, args: Dictionary) -> CmdResult:
	return Commands.of(m).submit("local", cmd, args, "ui")


static func _v(p: Vector3) -> Array:
	return [p.x, p.y, p.z]


## A spot `m` metres from the ship where a kit platform can stand, Vector3.INF when there is none.
func _spot(m: Main, metres := 250.0) -> Vector3:
	var bp := OutpostPlatform.blueprint()
	for k in 200:
		var dir := Vector3(sin(k * 0.7), sin(k * 0.31) * 0.6, cos(k * 0.7)).normalized()
		var pos := m.player.centre_world() + dir * metres
		if m.outposts.found_refusal(m.state.current_system, pos, bp) == "":
			return pos
	return Vector3.INF


## Puts the ship into empty space of the system it is in.
func _away(m: Main) -> void:
	for k in 60:
		var at := Vector3(600.0, 800.0 + 120.0 * k, 600.0).rotated(Vector3.UP, 0.9 * k)
		m.player.global_position = at
		m.player.linear_velocity = Vector3.ZERO
		m.player.angular_velocity = Vector3.ZERO
		m.player.reset_physics_interpolation()
		await _frames(4)
		if m.docked_at == "" and _spot(m) != Vector3.INF:
			return


func _quiet(m: Main) -> void:
	m.director.enabled = false
	var all: Array[Station] = [m.station]
	for rec in m.state.outposts:
		all.append(m.outposts.body(rec["id"] as String))
	for st in all:
		for id in Economy.producers():
			for c: Vector3i in st._anchors.get(id, []) as Array:
				st.factory_off[c] = true
		st.refresh_counts(true)


## A game in a foreign system with a kit in the hold, the ship in empty space: {"m", "sys"}.
func _abroad(kit := true) -> Dictionary:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	m.state.credits = 100000
	_quiet(m)
	var sys := _foreign(m.state)
	await _jump(m, sys)
	_quiet(m)
	await _away(m)
	if kit:
		m.player.put_goods(KIT, 1.0)
	return {"m": m, "sys": sys}


## Founds by command and docks there: {"m", "sys", "id", "st"}.
func _founded(title := "Far Reach") -> Dictionary:
	var w: Dictionary = await _abroad()
	var m := w["m"] as Main
	var pos := _spot(m)
	var r := _cmd(m, "found_outpost", {"pos": _v(pos), "turn": 0, "name": title})
	_check("founded for the test", r.ok, r.reason)
	if not r.ok:
		return w
	w["id"] = r.data["id"]
	w["st"] = m.outposts.body(w["id"] as String)
	_quiet(m)
	await _dock_at(m, w["st"] as Station)
	return w


static func _platform_goods() -> Dictionary:
	return Outposts.block_goods(OutpostPlatform.blueprint()["grid"] as VoxelGrid)


func _platform() -> void:
	var bp := OutpostPlatform.blueprint()
	var g := bp["grid"] as VoxelGrid
	_check("platform: one core", g.count_of(Blocks.CORE) == 1)
	_check("platform: two storage modules", g.count_of(Blocks.STORAGE) == 2, str(g.count_of(Blocks.STORAGE)))
	_check("platform: two turrets", g.count_of(Blocks.TURRET) == 2, str(g.count_of(Blocks.TURRET)))
	_check("platform: lamps", g.count_of(Blocks.LIGHT) >= 8, str(g.count_of(Blocks.LIGHT)))
	var lo := Vector3i(999, 999, 999)
	var hi := Vector3i(-1, -1, -1)
	var strange: Array[int] = []
	for i in g.cells.size():
		var id := g.cells[i]
		if id == 0:
			continue
		lo = lo.min(g.coords(i))
		hi = hi.max(g.coords(i))
		if id != Blocks.CORE and not Modules.is_filler(id) and not Economy.STATION_PALETTE.has(id) and not strange.has(id):
			strange.append(id)
	var size := hi - lo + Vector3i.ONE
	var longest := maxi(size.x, maxi(size.y, size.z))
	_check("platform: 60 to 90 m", longest >= 60 and longest <= 90, str(size))
	_check("platform: station blocks only", strange.is_empty(), str(strange))
	# In one piece: every filled cell reached from the core.
	var seen := {g.coords(g.first_of(Blocks.CORE)): true}
	var todo: Array[Vector3i] = [g.coords(g.first_of(Blocks.CORE))]
	while not todo.is_empty():
		var c: Vector3i = todo.pop_back()
		for d: Vector3i in [Vector3i.UP, Vector3i.DOWN, Vector3i.LEFT, Vector3i.RIGHT, Vector3i.FORWARD, Vector3i.BACK]:
			var n := c + d
			if not seen.has(n) and g.inside(n.x, n.y, n.z) and g.get_at(n.x, n.y, n.z) != 0:
				seen[n] = true
				todo.append(n)
	_check("platform: in one piece", seen.size() == g.count, "%d of %d" % [seen.size(), g.count])


func _kit() -> void:
	_check("kit: 120 units, its name, no price", Items.volume(KIT) == 120 and Items.name_of(KIT) == "Outpost kit" and Items.value_cr(KIT) == 0)
	_check("kit: no market good, no part", not Economy.ITEMS.has(KIT) and not Items.is_item(KIT))
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	_quiet(m)
	var home := m.station
	await _dock_at(m, home)
	for item: String in OutpostKit.BILL:
		home.storage[item] = (OutpostKit.BILL[item] as float) + 5.0
	var r := _cmd(m, "item_make", {"id": KIT})
	_check("kit: made in the home workshop", r.ok, r.reason)
	_check("kit: the bill left the storage", OutpostKit.BILL.keys().all(func(i: String) -> bool: return absf(home.amount(i) - 5.0) < 0.001),
			str(home.storage))
	r = _cmd(m, "item_cancel", {"job": 0})
	_check("kit: a cancelled job gives the bill back", r.ok and absf(home.amount(Economy.STEEL) - 305.0) < 0.001, r.reason)
	r = _cmd(m, "item_make", {"id": KIT})
	_check("kit: started again", r.ok, r.reason)
	_check("kit: a waiting job is saved", m.save.write("kit") == OK)
	home.workshop.tick(OutpostKit.SECONDS * 0.5)
	_check("kit: not ready at half time", home.amount(KIT) < 1.0)
	home.workshop.tick(OutpostKit.SECONDS)
	_check("kit: ready in the storage", absf(home.amount(KIT) - 1.0) < 0.001, str(home.amount(KIT)))
	r = _cmd(m, "move_cargo", {"item": KIT, "to": "ship"})
	_check("kit: into the hold", r.ok and absf(m.player.hold_units(KIT) - 1.0) < 0.001, r.reason)
	_check("kit: takes 120 units", absf(m.player.goods_used() - 120.0) < 0.001, str(m.player.goods_used()))
	_check("kit: the stock list shows it", (PartsTab._counts(m.player.goods).get(KIT, 0) as int) == 1)
	_check("kit: a save keeps it", m.save.write("kit") == OK)
	var saved := SaveGame.read(SaveGame.path_of("kit"))
	await MpBoot.free_main(m)
	m = await _boot(saved)
	await _frames(4)
	_check("kit: loaded in the hold", absf(m.player.hold_units(KIT) - 1.0) < 0.001, str(m.player.goods))
	# Not sold anywhere.
	var station_entry: Dictionary = {}
	for e: Dictionary in SystemContent.describe(m.state.galaxy.get_system(m.state.galaxy.home_id), m.state.galaxy).stations:
		station_entry = e
		break
	if not station_entry.is_empty():
		var why := Trade.sell_problem(m.state, m.player, station_entry, m.state.galaxy.get_system(m.state.galaxy.home_id), KIT, 1.0)
		_check("kit: no station buys it", why != "", why)
		_check("kit: nor its parts shelf", ItemShop.sell(m.state, m.player, station_entry, KIT, 1) != "")
	await MpBoot.free_main(m)


func _founding() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	_quiet(m)
	m.player.put_goods(KIT, 1.0)
	await _away(m)
	var r := _cmd(m, "found_outpost", {"pos": _v(m.player.centre_world() + Vector3(0, 0, 250))})
	_check("found: not in the home system", not r.ok and r.reason == "Your home station is in this system", r.reason)
	var sys := _foreign(m.state)
	await _jump(m, sys)
	_quiet(m)
	await _away(m)
	m.player.take_hold(KIT, 1.0)
	var pos := _spot(m)
	_check("found: a free spot exists", pos != Vector3.INF)
	r = _cmd(m, "found_outpost", {"pos": _v(pos)})
	_check("found: not without a kit", not r.ok and r.reason == "No outpost kit in your hold", r.reason)
	m.player.put_goods(KIT, 1.0)
	m.player.put_goods(Economy.STEEL, 30.0)
	var near := m.player.centre_world() + (pos - m.player.centre_world()).normalized() * 40.0
	r = _cmd(m, "found_outpost", {"pos": _v(near)})
	_check("found: not out of reach", not r.ok, r.reason)
	var home_before := _home_of(m)
	r = _cmd(m, "found_outpost", {"pos": _v(pos), "turn": 1, "name": "Far Reach"})
	_check("found: with the kit", r.ok, r.reason)
	if r.ok:
		var id := r.data["id"] as String
		var st := m.outposts.body(id)
		_check("found: the kit left the hold, nothing else", m.player.hold_units(KIT) == 0.0 and m.player.hold_units(Economy.STEEL) == 30.0)
		_check("found: there, turned, named", st != null and st.is_inside_tree() and st.global_position.distance_to(pos) < 0.1
				and st.global_transform.basis.is_equal_approx(Modules.basis(1)) and (Outposts.entry(m.state, id)["name"] as String) == "Far Reach")
		_check("found: the platform", st.grid.count == (OutpostPlatform.blueprint()["grid"] as VoxelGrid).count)
		var rec := OutpostKit.record(m.state, id)
		_check("found: its blocks are owed", (rec.get("kit", false) as bool) and (rec.get("debt", {}) as Dictionary) == _platform_goods(), str(rec.get("debt")))
		_check("found: home untouched", _home_of(m) == home_before)
		m.player.put_goods(KIT, 1.0)
		r = _cmd(m, "found_outpost", {"pos": _v(pos + Vector3(0, 100, 0))})
		_check("found: one per system", not r.ok and r.reason == "You have an outpost in this system", r.reason)
		r = _cmd(m, "rename_outpost", {"id": id, "name": "Cold Harbour"})
		_check("rename", r.ok and (Outposts.entry(m.state, id)["name"] as String) == "Cold Harbour", r.reason)
		r = _cmd(m, "take_down_outpost", {"id": id})
		_check("take down: only docked there", not r.ok and r.code == "not_docked", r.reason)
	m.state.shared["v"] = 1
	r = _cmd(m, "found_outpost", {"pos": _v(pos)})
	_check("found: not in the lasting world", not r.ok and r.reason == "Not in the lasting world.", r.reason)
	m.state.shared.clear()
	await MpBoot.free_main(m)


## Founding as the player does it: the button on the build panel, the ghost under the cursor, a click.
func _placing() -> void:
	var w: Dictionary = await _abroad()
	var m := w["m"] as Main
	var build := m.build
	var panel: BuildPanel = m.find_children("*", "BuildPanel", true, false)[0]
	var placer := build.placer
	_check("placer: offered with the kit aboard", placer.offered())
	m.hud.hints.clear()
	await _frames(90)
	_check("placer: the hint in flight", m.hud.hints.seen("outpost_kit"))
	_check("placer: build mode on the ship", build.enter() and build.target == m.player)
	await _frames(4)
	_check("placer: the panel has the button", panel.cursor_lines().is_empty() and _has_hit(panel, "found"))
	panel.click("found", 0)
	_check("placer: placing", placer.active and placer.design_name() == "Outpost platform", placer.design_name())
	build.cursor = m.get_viewport().get_visible_rect().size * 0.5
	await _frames(20)
	var d := placer.spot.distance_to(m.player.centre_world())
	_check("placer: the ghost is as far out as set", absf(d - placer.distance) < 3.0, "%.1f m" % d)
	_check("placer: the ghost is shown", placer.get_node_or_null("OutpostGhost") != null)
	_check("placer: the cursor says what a click does or why not", panel.cursor_lines() == [placer.why if placer.why != ""
			else "Click: found the outpost here"], str(panel.cursor_lines()))
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	for i in 20:
		placer.handle(wheel)
	_check("placer: the wheel stops at 400 m", placer.distance == OutpostKit.FAR_M, str(placer.distance))
	wheel.button_index = MOUSE_BUTTON_WHEEL_DOWN
	for i in 20:
		placer.handle(wheel)
	_check("placer: and at 150 m", placer.distance == OutpostKit.NEAR_M, str(placer.distance))
	placer.distance = 250.0
	_act(placer, "build_rotate_left")
	_check("placer: the paste keys turn it", placer.turn == Modules.yaw_turn(0, 1), str(placer.turn))
	_act(placer, "build_tumble")
	_check("placer: and tip it", placer.turn != Modules.yaw_turn(0, 1), str(placer.turn))
	var blocks := m.player.grid.count
	var right := InputEventMouseButton.new()
	right.button_index = MOUSE_BUTTON_RIGHT
	_check("placer: the right button stays the camera's", not placer.handle(right))
	_act(placer, "pause")
	_check("placer: Esc puts the ghost away, build mode stays", not placer.active and build.active)
	panel.click("found", 0)
	# A click on a spot that will do: the ship is taken out to where everything around it is clear.
	var bp := OutpostPlatform.blueprint()
	for k in 60:
		var at := Vector3(600.0, 1500.0 + 120.0 * k, 600.0).rotated(Vector3.UP, 0.9 * k)
		var free := [Vector3.UP, Vector3.DOWN, Vector3.LEFT, Vector3.RIGHT, Vector3.FORWARD, Vector3.BACK].all(
				func(v: Vector3) -> bool: return m.outposts.found_refusal(m.state.current_system, at + v * 300.0, bp) == "")
		if free:
			m.player.global_position = at
			break
	await _frames(20)
	placer.judge()
	_check("placer: a clear spot", placer.why == "", placer.why)
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	click.position = build.cursor
	placer.handle(click)
	_check("placer: the click founds it", m.state.outposts.size() == 1 and not placer.active, "%d, %s" % [m.state.outposts.size(), build.message])
	_check("placer: the kit is gone and the ship untouched", m.player.hold_units(KIT) < 0.5 and m.player.grid.count == blocks)
	_check("placer: nothing more is offered here", not placer.offered() and not placer.start())
	build.leave()
	await MpBoot.free_main(m)


func _act(placer: OutpostPlacer, action: String) -> void:
	var e := InputEventAction.new()
	e.action = action
	e.pressed = true
	placer.handle(e)


func _has_hit(panel: BuildPanel, kind: String) -> bool:
	panel.queue_redraw()
	return panel._hits.any(func(h: Dictionary) -> bool: return h["kind"] == kind)


## A free cell of `st` on top of a PLATE cell, else beside any block (a packed platform is only its core), as [x, y, z].
func _free_cell(st: Station, taken: Array = []) -> Array:
	var g := st.grid
	for plates: bool in [true, false]:
		for i in g.cells.size():
			if g.cells[i] == 0 or (plates and g.cells[i] != Blocks.PLATE):
				continue
			for d: Vector3i in [Vector3i.UP] if plates else [Vector3i.UP, Vector3i.LEFT, Vector3i.RIGHT]:
				var c := g.coords(i) + d
				if g.inside(c.x, c.y, c.z) and g.get_at(c.x, c.y, c.z) == 0 and not taken.has([c.x, c.y, c.z]):
					return [c.x, c.y, c.z]
	return []


## Takes one plain lamp off `st` with the build command; null when it has none.
func _lamp_off(m: Main, st: Station) -> CmdResult:
	for i in st.grid.cells.size():
		var c := st.grid.coords(i)
		if st.grid.cells[i] == Blocks.LIGHT and Modules.find_anchor(st.grid, c) == Modules.NONE:
			return _cmd(m, "build.remove", {"target": "station", "cells": [[c.x, c.y, c.z]]})
	return null


func _place(m: Main, cells: Array, id: int) -> CmdResult:
	var ids: Array = []
	ids.resize(cells.size())
	ids.fill(id)
	return _cmd(m, "build.place", {"target": "station", "cells": cells, "ids": ids})


func _building() -> void:
	var w: Dictionary = await _founded()
	if not w.has("st"):
		return
	var m := w["m"] as Main
	var id := w["id"] as String
	var st := w["st"] as Station
	var home := m.station
	var home_before := _home_of(m)
	_check("site: the outpost he lies at", m.build.site == st and m.build.station == home)
	for item: String in [Economy.STEEL, Economy.CRYSTAL, Economy.PARTS]:
		home.storage[item] = 999.0
	home_before = _home_of(m)
	m.player.put_goods(Economy.STEEL, 10.0)
	st.storage[Economy.STEEL] = 3.0
	var cells: Array = []
	for i in 5:
		cells.append(_free_cell(st, cells))
	var r := _place(m, cells, Blocks.PLATE)
	_check("build: placed at the outpost", r.ok, r.reason)
	_check("build: its storage first, then the hold", st.amount(Economy.STEEL) == 0.0 and absf(m.player.hold_units(Economy.STEEL) - 8.0) < 0.001,
			"%s / %s" % [st.amount(Economy.STEEL), m.player.hold_units(Economy.STEEL)])
	_check("build: home untouched", _home_of(m) == home_before)
	r = _cmd(m, "build.remove", {"target": "station", "cells": cells})
	_check("remove: what he put in comes back, into its storage", r.ok and absf(st.amount(Economy.STEEL) - 5.0) < 0.001,
			"%s %s" % [r.reason, st.amount(Economy.STEEL)])
	r = _cmd(m, "build.undo", {"target": "station"})
	_check("undo: at the same site", r.ok and absf(st.amount(Economy.STEEL)) < 0.001, "%s %s" % [r.reason, st.amount(Economy.STEEL)])
	r = _cmd(m, "build.redo", {"target": "station"})
	_check("redo", r.ok and absf(st.amount(Economy.STEEL) - 5.0) < 0.001, r.reason)

	# The platform itself gives nothing back while it is owed.
	var wing: Array = []
	var g := st.grid
	for i in g.cells.size():
		var c := g.coords(i)
		if g.cells[i] == Blocks.LIGHT and Modules.find_anchor(g, c) == Modules.NONE:
			wing = [c.x, c.y, c.z]
			break
	var crystal := st.amount(Economy.CRYSTAL)
	var steel := st.amount(Economy.STEEL)
	r = _cmd(m, "build.remove", {"target": "station", "cells": [wing]})
	_check("remove: a platform block gives nothing back", r.ok and st.amount(Economy.STEEL) == steel and st.amount(Economy.CRYSTAL) == crystal,
			"%s %s %s" % [r.reason, st.amount(Economy.STEEL), st.amount(Economy.CRYSTAL)])
	var debt := OutpostKit.record(m.state, id)["debt"] as Dictionary
	_check("remove: that much less is owed", absf((debt[Economy.STEEL] as float) - ((_platform_goods()[Economy.STEEL] as float) - 1.0)) < 0.001, str(debt))
	r = _cmd(m, "build.undo", {"target": "station"})
	debt = OutpostKit.record(m.state, id)["debt"] as Dictionary
	_check("undo: owed again, nothing paid", r.ok and debt == _platform_goods() and st.amount(Economy.STEEL) == steel, str(debt))

	# The yard is the home's.
	var level := home.shipyard_level
	m.build.enter()
	_check("build mode: at the outpost", m.build.site == st and m.build.purse().label() != "")
	var why: String = m.build.upgrade_refusal()
	_check("upgrade: refused there", why == "The yard is at home: upgrade it there" and home.shipyard_level == level, why)
	m.build.leave()

	# Undo belongs to the site it was made at.
	r = _place(m, [_free_cell(st)], Blocks.PLATE)
	_check("build: one more", r.ok, r.reason)
	await _jump(m, m.state.galaxy.home_id)
	_quiet(m)
	await _dock_at(m, home)
	_check("site: home again", m.build.site == home)
	var home_stock := JSON.stringify(home.storage)
	var n := home.grid.count
	r = _cmd(m, "build.undo", {"target": "station"})
	_check("undo: not across a change of site", not r.ok, r.reason)
	_check("undo: home as it was", JSON.stringify(home.storage) == home_stock and home.grid.count == n)
	await MpBoot.free_main(m)


func _empty(st: Station) -> void:
	for item: String in st.storage.keys():
		st.storage[item] = 0.0


func _taking_down() -> void:
	var w: Dictionary = await _founded("Packed Up")
	if not w.has("st"):
		return
	var m := w["m"] as Main
	var id := w["id"] as String
	var st := w["st"] as Station
	var home_before := _home_of(m)
	st.storage[Economy.STEEL] = 7.0
	var cells: Array = [_free_cell(st)]
	_check("build one", _place(m, cells, Blocks.PLATE).ok)
	var r := _cmd(m, "take_down_outpost", {"id": id})
	_check("take down: first the blocks", not r.ok and r.reason.begins_with("Its blocks are in its storage"), r.reason)
	st = m.outposts.body(id)
	var steel := 7.0
	_check("take down: only what he put in is there, the platform is paid", st != null and absf(st.amount(Economy.STEEL) - steel) < 0.001
			and st.amount(Economy.CRYSTAL) == 0.0 and st.amount(Economy.PARTS) == 0.0, str(st.storage) if st != null else "gone")
	_check("take down: nothing owed any more", not OutpostKit.record(m.state, id).has("debt"))
	await _frames(3)
	_check("take down: still docked there", m.docked_at == id and m.build.site == st, m.docked_at)
	r = _cmd(m, "take_down_outpost", {"id": id})
	_check("take down: not while it holds goods", not r.ok and r.reason == "Empty its storage first", r.reason)
	m.player.put_goods(Economy.SUPPLIES, m.player.units_room(Economy.SUPPLIES) - 100.0)
	_empty(st)
	r = _cmd(m, "take_down_outpost", {"id": id})
	_check("take down: not without room for the kit", not r.ok and r.reason.contains("No room") and m.outposts.body(id) != null, r.reason)
	m.player.take_hold(Economy.SUPPLIES, 100000.0)
	r = _cmd(m, "take_down_outpost", {"id": id})
	await _frames(3)
	_check("take down: gone, the kit in the hold", r.ok and m.state.outposts.is_empty() and m.player.hold_units(KIT) == 1.0 and m.docked_at == "",
			"%s %s" % [r.reason, m.player.goods])
	_check("take down: home untouched", _home_of(m) == home_before)
	await MpBoot.free_main(m)

	# A platform shot to pieces: the kit is packed once he makes up the loss.
	w = await _founded("Damaged")
	if not w.has("st"):
		return
	m = w["m"] as Main
	id = w["id"] as String
	st = w["st"] as Station
	var lamps: Array[Vector3i] = []
	for i in st.grid.cells.size():
		if st.grid.cells[i] == Blocks.LIGHT and Modules.find_anchor(st.grid, st.grid.coords(i)) == Modules.NONE and lamps.size() < 3:
			lamps.append(st.grid.coords(i))
	st.remove_cells(lamps)   # as a raid does: gone without anybody paid
	r = _cmd(m, "take_down_outpost", {"id": id})
	_check("damaged: says what is missing", not r.ok and r.reason.begins_with("Its platform is damaged: put 3 "), r.reason)
	_check("damaged: nothing changed", st == m.outposts.body(id) and OutpostKit.record(m.state, id).has("debt"))
	st.storage[Economy.STEEL] = 3.0
	st.storage[Economy.CRYSTAL] = 3.0
	r = _cmd(m, "take_down_outpost", {"id": id})
	st = m.outposts.body(id)
	_check("damaged: made up, the blocks become goods", not r.ok and st != null and st.grid.count < 100, r.reason)
	_check("damaged: paid in full", st.storage.values().all(func(v: float) -> bool: return absf(v) < 0.001), str(st.storage))
	r = _cmd(m, "take_down_outpost", {"id": id})
	_check("damaged: packed", r.ok and m.player.hold_units(KIT) == 1.0, r.reason)
	await MpBoot.free_main(m)


## A station design of his library instead of the platform: the hold pays for what the kit does not.
func _design() -> void:
	var g := VoxelGrid.new(14, 3, 14)
	for x in 14:
		for z in 14:
			for y in 2:
				g.set_at(x, y, z, Blocks.PLATE, 128)
	var clip := VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(13, 1, 13))
	clip.kind = "station"
	clip.voxel_size = 1.0
	var w: Dictionary = await _abroad()
	var m := w["m"] as Main
	_check("design: saved", BlueprintStore.save(clip, "Slab") == OK)
	var path := ""
	for e in OutpostKit.designs():
		if (e["name"] as String) == "Slab":
			path = e["path"] as String
	_check("design: offered", path != "" and (OutpostKit.designs()[0]["path"] as String) == "")
	var pos := _spot(m)
	var home_before := _home_of(m)
	var r := _cmd(m, "found_outpost", {"pos": _v(pos), "design": path})
	_check("design: the kit does not pay it all", not r.ok and r.reason.begins_with("The design needs"), r.reason)
	_check("design: refused without taking anything", m.player.hold_units(KIT) == 1.0 and m.state.outposts.is_empty())
	var worth := Outposts.block_goods(OutpostKit.design_of(path)["grid"] as VoxelGrid)
	var more := (worth[Economy.STEEL] as float) - 300.0
	m.player.put_goods(Economy.STEEL, more + 4.0)
	r = _cmd(m, "found_outpost", {"pos": _v(pos), "design": path})
	_check("design: founded with kit and hold", r.ok and m.player.hold_units(KIT) == 0.0 and absf(m.player.hold_units(Economy.STEEL) - 4.0) < 0.001,
			"%s %s" % [r.reason, m.player.goods])
	if r.ok:
		var id := r.data["id"] as String
		_quiet(m)
		await _dock_at(m, m.outposts.body(id))
		_cmd(m, "take_down_outpost", {"id": id})
		var st := m.outposts.body(id)
		_check("design: taking down returns what the hold paid", absf(st.amount(Economy.STEEL) - more) < 0.001, "%s of %s" % [st.amount(Economy.STEEL), more])
		_empty(st)
		r = _cmd(m, "take_down_outpost", {"id": id})
		_check("design: and the kit", r.ok and m.player.hold_units(KIT) == 1.0, r.reason)
		_check("design: home untouched", _home_of(m) == home_before)
	for e in BlueprintStore.list():
		if (e["name"] as String) == "Slab":
			DirAccess.remove_absolute(e["path"] as String)
	await MpBoot.free_main(m)


func _menu() -> void:
	var w: Dictionary = await _founded("Cold Harbour")
	if not w.has("st"):
		return
	var m := w["m"] as Main
	var id := w["id"] as String
	var st := w["st"] as Station
	var home_stock := JSON.stringify(m.station.storage)
	m.player.put_goods(Economy.STEEL, 9.0)
	var r := _cmd(m, "move_cargo", {"item": Economy.STEEL, "to": "station"})
	_check("cargo: into its storage", r.ok and st.amount(Economy.STEEL) == 9.0, r.reason)
	r = _cmd(m, "move_cargo", {"item": Economy.STEEL, "units": 4.0, "to": "ship"})
	_check("cargo: and back", r.ok and st.amount(Economy.STEEL) == 5.0 and m.player.hold_units(Economy.STEEL) == 4.0, r.reason)
	_check("cargo: home untouched", JSON.stringify(m.station.storage) == home_stock)
	r = _cmd(m, "item_make", {"id": KIT})
	_check("workshop: the kit is made at home", not r.ok and r.reason == "The outpost kit is made at the home station.", r.reason)
	r = _cmd(m, "item_make", {"id": "cannon_m:0:standard"})
	_check("workshop: none without an assembler", not r.ok and r.reason.begins_with("No assembler"), r.reason)

	var menu := m.station_menu
	menu.open_for(id)
	await _frames(3)
	_check("menu: opens with its name", menu.is_open() and menu._header.text.begins_with("Cold Harbour"), menu._header.text)
	var tabs: Array[String] = []
	for b: Node in menu._tabs.get_children():
		if not b.is_queued_for_deletion():
			tabs.append((b as Button).text)
	_check("menu: cargo, parts, production, ships, no market or contracts", tabs.has("Cargo") and tabs.has("Parts") and tabs.has("Production")
			and tabs.has("Ships") and not tabs.has("Market") and not tabs.has("Contracts") and not tabs.has("Trade") and not tabs.has("Port"), str(tabs))
	_check("menu: can be renamed", menu._name_button.visible)
	var texts := _texts(menu._body)
	_check("menu: take down at the bottom of cargo", texts.has("Take down"), str(texts))
	_button(menu._body, "Take down").pressed.emit()
	await _frames(2)
	_check("menu: asks once more", _button(menu._body, "Yes, take it down") != null and m.outposts.body(id).grid.count > 500)
	_button(menu._body, "Yes, take it down").pressed.emit()
	await _frames(3)
	_check("menu: the first step", m.outposts.body(id).grid.count < 100 and menu._msg.begins_with("Its blocks"), menu._msg)
	_check("menu: shows the new storage", menu.is_open() and menu.home == m.outposts.body(id))
	menu._on_tab("Parts")
	await _frames(2)
	_check("menu: no workshop without an assembler", _button(menu._body, "Workshop") == null, str(_texts(menu._body)))
	menu._on_tab("Production")
	await _frames(2)
	menu._on_tab("Ships")
	await _frames(2)
	menu.close()
	await MpBoot.free_main(m)


func _texts(n: Node) -> Array[String]:
	var out: Array[String] = []
	for b: Node in n.find_children("*", "Button", true, false):
		if not b.is_queued_for_deletion():
			out.append((b as Button).text)
	return out


func _button(n: Node, text: String) -> Button:
	for b: Node in n.find_children("*", "Button", true, false):
		if (b as Button).text == text and not b.is_queued_for_deletion():
			return b as Button
	return null


# --- ledger ------------------------------------------------------------------------------------

## Every unit of goods: storages, holds, blocks at their price less what is owed for them; a kit as its bill, and an
## outpost made from one as that bill. So founding, building, moving and taking down change nothing.
func _count(m: Main) -> Dictionary:
	var sum := {}
	var add := func(item: String, units: float) -> void:
		var parts := OutpostKit.BILL if item == KIT else {item: 1.0}
		for k: String in parts:
			sum[k] = (sum.get(k, 0.0) as float) + (parts[k] as float) * units
	var stations: Array[Station] = [m.station]
	for rec in m.state.outposts:
		stations.append(m.outposts.body(rec["id"] as String))
		if rec.get("kit", false):
			add.call(KIT, 1.0)
		var debt := rec.get("debt", {}) as Dictionary
		for item: String in debt:
			add.call(item, -(debt[item] as float))
	for st in stations:
		for item: String in st.storage:
			add.call(item, st.amount(item))
		var built := Outposts.block_goods(st.grid)
		for item: String in built:
			add.call(item, built[item] as float)
	for item: String in m.player.goods:
		add.call(item, m.player.goods[item] as float)
	for k: Variant in m.player.cargo:
		add.call(Economy.ORE_ITEM.get(str(k).to_int(), "ore") as String, m.player.cargo[k] as float)
	return sum


static func _differs(a: Dictionary, b: Dictionary) -> String:
	var out := ""
	var keys := {}
	keys.merge(a)
	keys.merge(b)
	for k: String in keys:
		var d := (b.get(k, 0.0) as float) - (a.get(k, 0.0) as float)
		if absf(d) > 0.01:
			out += "%s %+.2f; " % [k, d]
	return out


func _ledger() -> void:
	var w: Dictionary = await _abroad()
	var m := w["m"] as Main
	var sys := w["sys"] as int
	for item: String in [Economy.STEEL, Economy.CRYSTAL, Economy.PARTS]:
		m.station.storage[item] = 200.0
	m.player.put_goods(Economy.STEEL, 60.0)
	m.player.put_goods(Economy.CRYSTAL, 10.0)
	var want := _count(m)
	var home_before := _home_of(m)
	var cells: Array = []
	var did := {}
	var bad: Array[String] = []
	var orders: Array[String] = ["found", "place", "remove", "undo", "redo", "down", "up", "platform", "take", "save"]
	for step in 90:
		var id := (m.state.outposts[0]["id"] as String) if not m.state.outposts.is_empty() else ""
		var st := m.outposts.body(id) if id != "" else null
		var op := orders[_rng.randi_range(0, orders.size() - 1)]
		if st == null and op != "save":
			op = "found"
		var r: CmdResult = null
		match op:
			"found":
				if st == null:
					r = _cmd(m, "undock", {}) if m.docked_at != "" else null
					await _away(m)
					var pos := _spot(m)
					r = _cmd(m, "found_outpost", {"pos": _v(pos)})
					if r.ok:
						_quiet(m)
						cells = []
						var fresh := m.outposts.body(r.data["id"] as String)
						await _dock_at(m, fresh)
						# A lamp of the platform comes off while it still stands: what the kit is owed.
						if (_lamp_off(m, fresh) as CmdResult).ok:
							did["platform"] = (did.get("platform", 0) as int) + 1
			"place":
				var c := _free_cell(st, cells)
				r = _place(m, [c], Blocks.PLATE)
				if r.ok:
					cells.append(c)
			"remove":
				if not cells.is_empty():
					var at := _rng.randi_range(0, cells.size() - 1)
					r = _cmd(m, "build.remove", {"target": "station", "cells": [cells[at]]})
					if r.ok:
						cells.remove_at(at)
			"undo", "redo":
				r = _cmd(m, "build." + op, {"target": "station"})
			"down", "up":
				var item: String = [Economy.STEEL, Economy.CRYSTAL, Economy.PARTS][_rng.randi_range(0, 2)]
				r = _cmd(m, "move_cargo", {"item": item, "units": float(_rng.randi_range(1, 25)), "to": "station" if op == "down" else "ship"})
			"platform":
				r = _lamp_off(m, st)
			"take":
				r = _cmd(m, "take_down_outpost", {"id": id})
				if m.outposts.body(id) != st:
					cells = []
				if m.outposts.body(id) != null and r.reason == "Empty its storage first":
					for item: String in m.outposts.body(id).storage.keys():
						_cmd(m, "move_cargo", {"item": item, "to": "ship"})
					var left := m.outposts.body(id)
					r = _cmd(m, "take_down_outpost", {"id": id})
					if m.outposts.body(id) != left:
						cells = []
			"save":
				_check("ledger: save", m.save.write("ledger") == OK, SaveGame.last_error)
				var saved := SaveGame.read(SaveGame.path_of("ledger"))
				await MpBoot.free_main(m)
				m = await _boot(saved)
				await _frames(6)
				_quiet(m)
				if not m.state.outposts.is_empty():
					await _dock_at(m, m.outposts.body(m.state.outposts[0]["id"] as String))
				else:
					await _away(m)
				home_before = _home_of(m)
		if r != null and r.ok:
			did[op] = (did.get(op, 0) as int) + 1
		# A cell he placed and then took back with undo is not his any more.
		if not m.state.outposts.is_empty():
			var now := m.outposts.body(m.state.outposts[0]["id"] as String)
			cells = cells.filter(func(c: Array) -> bool: return now.grid.get_at(c[0] as int, c[1] as int, c[2] as int) != 0)
		var diff := _differs(want, _count(m))
		if diff != "":
			bad.append("step %d %s (%s): %s" % [step, op, "" if r == null else r.reason, diff])
			want = _count(m)
		if op != "save" and _home_of(m) != home_before:
			bad.append("step %d %s: home changed" % [step, op])
			home_before = _home_of(m)
	_check("ledger: nothing lost or doubled", bad.is_empty(), "\n  ".join(bad.slice(0, 8)))
	_check("ledger: founding, building and moving happened", ["found", "place", "remove", "down", "up", "take", "save", "platform"].all(
			func(k: String) -> bool: return k == "save" or (did.get(k, 0) as int) > 0), str(did))
	print("     ledger orders: ", did)

	# An hour of work at the outpost: the home station is byte for byte the same.
	if m.state.outposts.is_empty():
		m.player.take_hold(KIT, 1.0)
		m.player.put_goods(KIT, 1.0)
		await _away(m)
		var r := _cmd(m, "found_outpost", {"pos": _v(_spot(m))})
		_check("hour: founded", r.ok, r.reason)
		_quiet(m)
	var out := m.outposts.body(m.state.outposts[0]["id"] as String)
	if m.state.current_system == sys:
		await _dock_at(m, out)
	home_before = _home_of(m)
	for i in 60:
		out.storage[Economy.STEEL] = out.amount(Economy.STEEL) + 2.0
		var c := _free_cell(out)
		var placed := _place(m, [c], Blocks.PLATE)
		if i % 3 == 0 and placed.ok:
			_cmd(m, "build.remove", {"target": "station", "cells": [c]})
		m.state.world_time += 60.0
		await _frames(2)
	_check("hour: the home station is byte for byte the same", _home_of(m) == home_before)
	await MpBoot.free_main(m)


func _creative() -> void:
	var state := MpScenario.new_state(1, "home")
	state.creative = true
	var m: Main = await _boot(state)
	_quiet(m)
	var sys := _foreign(m.state)
	await _jump(m, sys)
	_quiet(m)
	await _away(m)
	var r := _cmd(m, "found_outpost", {"pos": _v(_spot(m))})
	_check("creative: no kit needed", r.ok, r.reason)
	if r.ok:
		var id := r.data["id"] as String
		await _dock_at(m, m.outposts.body(id))
		var rec := OutpostKit.record(m.state, id)
		_check("creative: nothing owed", not rec.has("kit") and not rec.has("debt"), str(rec.keys()))
		for item: String in m.outposts.body(id).storage.keys():
			m.outposts.body(id).storage[item] = 0.0
		r = _cmd(m, "take_down_outpost", {"id": id})
		_check("creative: taken down, no kit", r.ok and m.player.hold_units(KIT) == 0.0, r.reason)
	await MpBoot.free_main(m)
