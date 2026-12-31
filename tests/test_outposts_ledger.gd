extends "res://tests/test_outposts.gd"
## A ledger over everything he owns: more than thirty random orders of fly, dock, move goods, build, save, load and
## bringing ships, with every block and unit of goods counted before and after each.

const KINDS: Array[String] = ["fly", "dock", "load", "hold", "build", "remove", "save", "bring", "board"]
const BLOCK := Blocks.HULL

var _m: Main
var _rng := RandomNumberGenerator.new()
var _systems: Array[int] = []
var _placed: Dictionary = {}  # station id -> Array[Vector3i]
var _done: Dictionary = {}  # what an order really changed -> times


func _did(what: String) -> void:
	_done[what] = (_done.get(what, 0) as int) + 1


func _run() -> void:
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("outposts_ledger_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	_rng.seed = 7
	await _ledger_run()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _quiet() -> void:
	# Nothing but the orders may change what he owns: no factory turns goods into others, no raid breaks blocks.
	_m.director.enabled = false
	for st in _stations():
		for id in Economy.producers():
			for c: Vector3i in st._anchors.get(id, []) as Array:
				st.factory_off[c] = true
		st.refresh_counts(true)


func _stations() -> Array[Station]:
	var out: Array[Station] = [_m.station]
	for rec in _m.state.outposts:
		out.append(_m.outposts.body(rec["id"] as String))
	return out


static func _add(sum: Dictionary, item: String, units: float) -> void:
	if units != 0.0:
		sum[item] = (sum.get(item, 0.0) as float) + units


static func _add_hold(sum: Dictionary, cargo: Dictionary, goods: Dictionary) -> void:
	for id: Variant in cargo:
		_add(sum, Economy.ORE_ITEM.get(str(id).to_int(), "block %s" % id) as String, cargo[id] as float)
	for item: String in goods:
		_add(sum, item, goods[item] as float)


## Every unit of goods: in storages, in blocks (at their price), in holds and drifting; and the ships.
func _count() -> Dictionary:
	var sum: Dictionary = {}
	for st in _stations():
		var stock := SaveGame.station_snapshot(st)["storage"] as Dictionary
		for item: String in stock:
			_add(sum, item, stock[item] as float)
		var built := Outposts.block_goods(st.grid)
		for item: String in built:
			_add(sum, item, built[item] as float)
	_add_hold(sum, _m.player.cargo, _m.player.goods)
	var blocks := _m.player.grid.count
	for e in _m.state.hangar:
		var bp := Hangar.blueprint(e)
		_add_hold(sum, bp["cargo"] as Dictionary, bp["goods"] as Dictionary)
		blocks += (bp["grid"] as VoxelGrid).count
	for c: Node in _m.system.find_children("*", "LootContainer", true, false):
		_add_hold(sum, {}, (c as LootContainer).goods)
	sum["(ships)"] = float(_m.state.hangar.size() + 1)
	sum["(ship blocks)"] = float(blocks)
	sum["(stations)"] = float(_stations().size())
	return sum


static func _difference(a: Dictionary, b: Dictionary) -> String:
	var out := ""
	var keys := a.keys()
	for k: String in b:
		if not keys.has(k):
			keys.append(k)
	for k: String in keys:
		if absf((a.get(k, 0.0) as float) - (b.get(k, 0.0) as float)) > 0.01:
			out += "%s %.3f -> %.3f; " % [k, a.get(k, 0.0) as float, b.get(k, 0.0) as float]
	return out


## The own station of the system he is in.
func _here() -> Station:
	return _m.station if _m.state.current_system == _m.state.galaxy.home_id else _m.outposts.here()


func _leave_dock() -> void:
	var st := _here()
	if st != null:
		_m.player.global_position = st.com_world() + st.global_transform.basis.z * 700.0
		_m.player.linear_velocity = Vector3.ZERO
		_m.player.reset_physics_interpolation()
	await _frames(4)


## True once he is docked at an own station (flying home when there is none here).
func _docked() -> bool:
	if _here() == null:
		await _fly(_m.state.galaxy.home_id)
	await _dock_at(_m, _here())
	return _m.docked_at != "" and _m.own_station(_m.docked_at) == _here()


func _fly(target: int) -> void:
	await _leave_dock()
	if target != _m.state.current_system:
		await _jump(_m, target)
		await _frames(4)


func _order(kind: String) -> String:
	match kind:
		"fly":
			var others := _systems.filter(func(s: int) -> bool: return s != _m.state.current_system)
			await _fly(others[_rng.randi() % others.size()] as int)
			_did("flew")
		"dock":
			if not await _docked():
				return "not docked"
		"load":
			# Ore from the storage into the hold, gone before the dock takes it back: it unloads at the next one.
			if not await _docked():
				return "not docked"
			var st := _here()
			var n := minf(minf(5.0, st.amount(Economy.IRON_ORE)), _m.player.units_room(Economy.IRON_ORE))
			var block := Economy.ORE_BLOCK[Economy.IRON_ORE] as int
			await _leave_dock()
			st.storage[Economy.IRON_ORE] = st.amount(Economy.IRON_ORE) - n
			_m.player.cargo[block] = (_m.player.cargo.get(block, 0.0) as float) + n
			if n > 0.0:
				_did("loaded ore")
		"hold":
			if not await _docked():
				return "not docked"
			var st := _here()
			var aboard := _m.player.goods.get(Economy.STEEL, 0.0) as float
			if aboard > 0.0:
				_m.player.goods.erase(Economy.STEEL)
				st.storage[Economy.STEEL] = st.amount(Economy.STEEL) + aboard
				_did("goods out of the hold")
			else:
				var put := _m.player.put_goods(Economy.STEEL, minf(5.0, st.amount(Economy.STEEL)))
				st.storage[Economy.STEEL] = st.amount(Economy.STEEL) - put
				if put > 0.0:
					_did("goods into the hold")
		"build":
			if _here() == null:
				await _fly(_systems[_rng.randi() % _systems.size()])
			return _build(_here())
		"remove":
			if _here() == null:
				await _fly(_systems[_rng.randi() % _systems.size()])
			var st := _here()
			var mine := _placed.get_or_add(_m.outposts.id_of(st), []) as Array
			if mine.is_empty():
				return _build(st)
			var c := mine.pop_back() as Vector3i
			if st.remove_cell(c) != BLOCK:
				return "nothing to remove at %s" % c
			st.refund(Economy.cost_of(BLOCK))
			_did("removed")
		"save":
			if _m.save.write("ledger") != OK:
				return SaveGame.last_error
			var saved := SaveGame.read(SaveGame.path_of("ledger"))
			if saved == null:
				return SaveGame.last_error
			await MpBoot.free_main(_m)
			_m = await _boot(saved)
			await _frames(6)
			_quiet()
			_did("loaded a save")
		"bring":
			if not await _docked():
				return "not docked"
			return await _bring()
		"board":
			if not await _docked():
				return "not docked"
			if Hangar.here(_m.state, _m.docked_at).is_empty():
				var why := await _bring()
				if why != "":
					return why
			var why := Hangar.board(_m, Hangar.here(_m.state, _m.docked_at)[0]["id"] as int)
			await _frames(5)
			if why == "":
				_did("boarded")
			return why
	return ""


func _build(st: Station) -> String:
	var g := st.grid
	for i in g.cells.size():
		if g.cells[i] != BLOCK:
			continue
		var c := g.coords(i) + Vector3i(0, 1, 0)
		if g.inside(c.x, c.y, c.z) and g.get_at(c.x, c.y, c.z) == 0:
			if not st.pay(Economy.cost_of(BLOCK)):
				return ""  # an empty storage builds nothing
			if not st.place_cell(c, BLOCK):
				st.refund(Economy.cost_of(BLOCK))
				return "cannot place at %s" % c
			(_placed.get_or_add(_m.outposts.id_of(st), []) as Array).append(c)
			_did("placed")
			return ""
	return "no free cell"


## Brings one ship that lies elsewhere to the dock he is at.
func _bring() -> String:
	for e in _m.state.hangar:
		if (e["station"] as String) != _m.docked_at:
			var why := Hangar.bring(_m.state, e["id"] as int, _m.state.current_system, _m.docked_at)
			if why != "":
				return why
			_m.state.world_time += 100000.0
			Hangar.tick(_m.state)
			_did("brought")
			return ""
	return ""


func _ledger_run() -> void:
	_m = await _boot(MpScenario.new_state(1, "home"))
	_m.state.credits = 1000000
	_systems = [_m.state.galaxy.home_id]
	var a := _foreign(_m.state)
	var ida := _found(_m, a, "Alpha")["id"] as String
	_systems.append(a)
	for s in _m.state.galaxy.systems.size():
		if not _systems.has(s):
			var res := _m.outposts.found(s, Vector3(0, 900, 0), Basis.IDENTITY, Blueprints.station(), "Beta")
			if res[0] != "":
				_systems.append(s)
				break
	_check("two outposts", ida != "" and _systems.size() == 3 and _m.state.outposts.size() == 2)
	for st in _stations():
		for item: String in [Economy.IRON_ORE, Economy.STEEL, Economy.PARTS]:
			st.storage[item] = 100.0
	_quiet()
	_m.player.cargo = {}
	_m.player.goods = {}
	var snap := _m.save._ship_snapshot(_m.player)
	for i in 3:
		Hangar.store(_m.state, snap, "Spare %d" % i, _systems[i], "home" if i == 0 else _m.state.outposts[i - 1]["id"] as String,
				FactionKits.PLAYER)

	# Every kind four times, in random order: 36 orders.
	var orders: Array[String] = []
	for i in 4:
		orders.append_array(KINDS)
	for i in range(orders.size() - 1, 0, -1):
		var j := _rng.randi() % (i + 1)
		var t := orders[i]
		orders[i] = orders[j]
		orders[j] = t

	var first := _count()
	var before := first
	var bad := 0
	for n in orders.size():
		var why: String = await _order(orders[n])
		await _frames(3)
		var after := _count()
		var diff := _difference(before, after)
		print("order %d %s in system %d docked '%s' %s" % [n + 1, orders[n], _m.state.current_system, _m.docked_at, why])
		if diff != "" or why != "":
			bad += 1
			_check("order %d %s" % [n + 1, orders[n]], false, why + " " + diff)
		before = after
	_check("%d orders, each keeps the count" % orders.size(), bad == 0, str(bad))
	_check("the count at the end is the count at the start", _difference(first, before) == "", _difference(first, before))
	print("counted: ", first)
	print("done: ", _done)
	_check("every kind of order really changed something", _done.size() == 9, str(_done))
	await MpBoot.free_main(_m)
