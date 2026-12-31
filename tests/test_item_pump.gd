extends SceneTree
## No loop of parts makes money or parts (docs/plan-sandbox-2-items.md): the prices of every type, and a long random walk
## over all commands (buy, sell, move, fit, take, make, cancel, take apart, build, remove, undo, redo, copy) against a
## ledger that says after each step how many of each part, material and credit there must be.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_item_pump.gd

const STEPS := 700
const RICH := 1000000

var _failed := 0
var _main: Main
var _cmds: Commands
var _rng := RandomNumberGenerator.new()
var _types: Array[String] = []
var _shops: Array[Dictionary] = []
var _done := {}    # op -> [tried, went through]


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
	Tuning.g().unlimited_hold = false
	_all_types()
	_test_prices()
	var scratch := OS.get_user_data_dir().path_join("pump_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_main = await MpBoot.boot(self, 1, "home", scratch)
	_cmds = Commands.of(_main)
	await _dock()
	_walk()
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _all_types() -> void:
	for base in Items.bases():
		_types.append(Items.make_id(base, 0))
		for tier in range(1, Items.TIERS):
			for v in Items.variants(base):
				var id := Items.make_id(base, tier, v)
				if id != "":
					_types.append(id)


## What a pile of goods is worth, materials of the table at what a shop pays.
func _worth(goods: Dictionary) -> float:
	var out := 0.0
	for k: String in goods:
		var p := Economy.BASE_PRICE.get(k, 0.0) as float
		out += (goods[k] as float) * (p if p > 0.0 else Items.value_cr(k) * ItemShop.PAY_ELSEWHERE)
	return out


# --- prices ----------------------------------------------------------------------------------------

func _test_prices() -> void:
	var resale: Array[String] = []
	var scrap: Array[String] = []
	var small: Array[String] = []
	for id in _types:
		var value := Items.value_cr(id)
		if value * ItemShop.BUY_FACTOR <= value * ItemShop.PAY_ELSEWHERE:
			resale.append(id)
		if _worth(Items.scrap(id)) >= value * ItemShop.BUY_FACTOR:
			scrap.append(id)
		for key: String in Items.scrap(id):
			if (Items.scrap(id)[key] as float) >= (Items.bill(id).get(key, 0.0) as float):
				small.append(id)
	_check("prices: %d types" % _types.size(), _types.size() > 100)
	_check("prices: bought and sold again loses", resale.is_empty(), str(resale))
	_check("prices: bought and taken apart loses", scrap.is_empty(), str(scrap))
	_check("prices: taken apart gives less of everything than it took", small.is_empty(), str(small))


# --- the walk --------------------------------------------------------------------------------------

func _dock() -> void:
	_main.station.shipyard_level = 5
	_main.player.global_position = _main.station.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)
	_main.player.linear_velocity = Vector3.ZERO
	for i in 30:
		await physics_frame


func _add(to: Dictionary, goods: Dictionary, sign := 1.0) -> void:
	for k: String in goods:
		to[k] = (to.get(k, 0.0) as float) + (goods[k] as float) * sign


## Every part, on hulls, in the hold and in the storage; `goods` the same for what is no part.
func _pile(parts: bool) -> Dictionary:
	var out := {}
	for source: Dictionary in [_main.player.goods, _main.station.storage]:
		for k: String in source:
			if Items.is_item(k) == parts:
				out[k] = (out.get(k, 0.0) as float) + (source[k] as float)
	if parts:
		for body: VoxelBody in [_main.player, _main.station]:
			for id: String in body.grid.items.values():
				out[id] = (out.get(id, 0.0) as float) + 1.0
	return out


## The first key on which the two piles differ, "" for none.
func _differs(have: Dictionary, want: Dictionary) -> String:
	for piles: Array in [[have, want], [want, have]]:
		for k: String in piles[0]:
			var a := have.get(k, 0.0) as float
			var b := want.get(k, 0.0) as float
			if absf(a - b) > 0.01:
				return "%s: %s, should be %s" % [k, a, b]
	return ""


func _pick(from: Array) -> Variant:
	return from[_rng.randi() % from.size()] if not from.is_empty() else null


func _cmd(cmd: String, args: Dictionary) -> CmdResult:
	return _cmds.submit("local", cmd, args, "ui")


func _cell(c: Vector3i) -> Array:
	return [[c.x, c.y, c.z]]


func _parts_in(source: Dictionary) -> Array:
	return source.keys().filter(func(k: String) -> bool: return Items.is_item(k) and (source[k] as float) >= 1.0)


## Free cells on plain hull on top of the ship.
func _spots() -> Array[Vector3i]:
	var g := _main.player.grid
	var out: Array[Vector3i] = []
	for x in range(0, g.sx, 2):
		for z in range(0, g.sz, 2):
			for y in range(g.sy - 2, -1, -1):
				if g.get_at(x, y, z) != 0:
					if g.get_at(x, y, z) == Blocks.HULL:
						out.append(Vector3i(x, y + 1, z))
					break
	return out


func _walk() -> void:
	_rng.seed = 20261230
	var ship := _main.player
	var home := _main.station
	var state := _main.state
	state.credits = RICH
	_main.build.enter()
	_main.build.set_target(ship)
	for item: String in Economy.ITEMS:
		home.storage[item] = 100000.0
	home.storage[Economy.PIRATE_TECH] = 500.0
	home.storage[Economy.RELIC_CORE] = 50.0
	for k in 60:
		var id := _pick(_types) as String
		home.storage[id] = home.amount(id) + 1.0
		if (Items.parse(id)["tier"] as int) >= 2 and not state.item_plans.has(id):
			state.item_plans.append(id)
	if home.workshop.benches() == 0:
		_check("walk: the home has a bench", false)
		return
	# Mounts of the usual kinds, so that fitting has somewhere to go.
	for block: int in [Blocks.LASER_M, Blocks.CARGO_M, Blocks.SHIELD_M, Blocks.THRUSTER_M, Blocks.CANNON_S, Blocks.LASER_M]:
		var spot: Variant = _pick(_spots())
		if spot != null:
			_cmd("build.place", {"target": "ship", "cells": _cell(spot as Vector3i), "ids": [block]})
	var ops: Array[String] = ["fit", "fit", "fit", "take", "station_fit", "move", "make", "cancel", "tick", "scrap", "place",
		"remove", "undo", "undo", "redo", "copy", "trade", "save"]
	var parts := _pile(true)
	var goods := _pile(false)
	var bad := ""
	for step in STEPS:
		var op := _pick(ops) as String
		var credits := state.credits
		var want := {"parts": parts.duplicate(), "goods": goods.duplicate(), "credits": credits, "building": false}
		var went := _do(op, want)
		var row := _done.get(op, [0, 0]) as Array
		_done[op] = [(row[0] as int) + 1, (row[1] as int) + (1 if went else 0)]
		parts = _pile(true)
		goods = _pile(false)
		var why := _differs(parts, want["parts"] as Dictionary)
		if why == "" and not (want["building"] as bool):
			why = _differs(goods, want["goods"] as Dictionary)
		if why == "" and state.credits != (want["credits"] as int):
			why = "credits %d, should be %d" % [state.credits, want["credits"]]
		if why != "":
			bad = "step %d, %s: %s" % [step, op, why]
			break
	_check("walk: %d steps, no part, material or credit from nowhere" % STEPS, bad == "", bad)
	for op: String in _done:
		_check("walk: %s went through %d of %d times" % [op, _done[op][1], _done[op][0]], (_done[op][1] as int) > 0 or bad != "")


## Does one step and writes into `want` what must be there after it; whether anything was done.
func _do(op: String, want: Dictionary) -> bool:
	var ship := _main.player
	var home := _main.station
	var parts := want["parts"] as Dictionary
	var goods := want["goods"] as Dictionary
	match op:
		"fit", "station_fit":
			var body: VoxelBody = ship if op == "fit" else (home as VoxelBody)
			var m: Variant = _pick(Fitting.mounts(body))
			if m == null:
				return false
			var cell := (m as Dictionary)["cell"] as Vector3i
			var id: Variant = _pick(Fitting.fitting(body, cell, Fitting.stock(body, ship, home)))
			if id == null:
				return false
			return _cmd("item_fit", {"target": "ship" if op == "fit" else "station", "cells": _cell(cell), "id": id}).ok
		"take":
			var on: Variant = _pick(ship.grid.items.keys())
			return on != null and _cmd("item_take", {"target": "ship", "cells": _cell(on as Vector3i)}).ok
		"move":
			var out := _rng.randf() < 0.6
			var id: Variant = _pick(_parts_in(home.storage if out else ship.goods))
			return id != null and _cmd("move_cargo", {"item": id, "units": 1.0, "to": "ship" if out else "station"}).ok
		"make":
			var id := _pick(Workshop.known(_main.state)) as String
			if not _cmd("item_make", {"id": id}).ok:
				return false
			_add(goods, Items.bill(id), -1.0)
			return true
		"cancel":
			if home.workshop.jobs.is_empty():
				return false
			var i := _rng.randi() % home.workshop.jobs.size()
			var id := home.workshop.jobs[i]["id"] as String
			if not _cmd("item_cancel", {"job": i}).ok:
				return false
			_add(goods, Items.bill(id))
			return true
		"tick":
			var before := home.workshop.jobs.map(func(j: Dictionary) -> String: return j["id"] as String)
			home.workshop.tick(_rng.randf_range(10.0, 400.0))
			var left := home.workshop.jobs.map(func(j: Dictionary) -> String: return j["id"] as String)
			for id: String in before:
				if left.has(id):
					left.erase(id)
				else:
					_add(parts, {id: 1.0})
			return not before.is_empty()
		"scrap":
			var id: Variant = _pick(_parts_in(home.storage))
			if id == null or not _cmd("item_scrap", {"id": id}).ok:
				return false
			_add(parts, {id: -1.0})
			_add(goods, Items.scrap(id as String))
			return true
		"place":
			want["building"] = true
			var spot: Variant = _pick(_spots())
			return spot != null and _cmd("build.place", {"target": "ship", "cells": _cell(spot as Vector3i),
					"ids": [_pick([Blocks.LASER_M, Blocks.CARGO_M, Blocks.CANNON_S])]}).ok
		"remove":
			want["building"] = true
			var at: Variant = _pick(ship.grid.items.keys())   # a mount that carries something
			return at != null and _cmd("build.remove", {"target": "ship", "cells": _cell(at as Vector3i)}).ok
		"undo", "redo":
			want["building"] = true
			return _cmd("build." + op, {"target": "ship"}).ok
		"copy":
			want["building"] = true
			var at: Variant = _pick(ship.grid.items.keys())
			var spot: Variant = _pick(_spots())
			if at == null or spot == null:
				return false
			var clip := _main.build.copy_box(at as Vector3i, at as Vector3i)
			var n := _main.build.paste_at(spot as Vector3i, clip) if clip != null else 0
			_main.build.set_tool(BuildMode.Tool.PLACE)
			return n > 0
		"trade":
			return _trade(want)
		"save":
			# The storage, the queue and the hull as a save keeps them.
			var kept := home.factory_snapshot().duplicate(true)
			home.workshop.from_dict(JSON.parse_string(JSON.stringify(kept.get("workshop", {}))) as Dictionary)
			return true
	return false


## Buys one part from a shelf somewhere or sells one out of the hold.
func _trade(want: Dictionary) -> bool:
	var state := _main.state
	var ship := _main.player
	if _shops.is_empty():
		for info in state.galaxy.systems:
			for e in SystemContent.describe(info, state.galaxy).stations:
				if ItemShop.open(e) and Trade.refusal(state, e) == "":
					_shops.append(e)
	var entry: Variant = _pick(_shops)
	if entry == null:
		return false
	state.world_time += 600.0
	var e := entry as Dictionary
	if _rng.randf() < 0.5:
		var row: Variant = _pick(ItemShop.shelf(state, e))
		if row == null:
			return false
		var id := (row as Dictionary)["id"] as String
		if ItemShop.buy(state, ship, e, id) != "":
			return false
		_add(want["parts"] as Dictionary, {id: 1.0})
		want["credits"] = (want["credits"] as int) - ((row as Dictionary)["price"] as int)
		return true
	var id: Variant = _pick(_parts_in(ship.goods))
	if id == null:
		return false
	var price := ItemShop.sell_price(state, e, id as String)
	if ItemShop.sell(state, ship, e, id as String, 1) != "":
		return false
	_add(want["parts"] as Dictionary, {id: -1.0})
	want["credits"] = (want["credits"] as int) + price
	return true
