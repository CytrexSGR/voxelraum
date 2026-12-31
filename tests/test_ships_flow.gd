extends SceneTree
## Ships, market, yard and parts together, through the commands the Ships tab sends (docs/plan-sandbox-3-ships.md): buy a hull,
## bring it home, board it and board the old one again, have a copy built, sell, save. No part, unit or credit appears.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_ships_flow.gd

var _failed := 0
var _main: Main
var _part := Items.make_id("shield_m", 3, "deep")
var _loose := Items.make_id("cannon_s", 1, Items.variants("cannon_s")[0])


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
	var scratch := OS.get_user_data_dir().path_join("ships_flow_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_main = await MpBoot.boot(self, 1, "home", scratch)
	await _dock()
	await _test_flow()
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _dock() -> void:
	_main.player.global_position = _main.station.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)
	_main.player.linear_velocity = Vector3.ZERO
	await _frames(30)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _do(cmd: String, args: Dictionary, at := "home") -> CmdResult:
	return ShipCommands.run(cmd, args, _main, at)


## The first station that sells hulls and has one he can pay: [entry, offer].
func _find_offer() -> Array:
	var st := _main.state
	for info in st.galaxy.systems:
		for e in SystemContent.describe(info, st.galaxy).stations:
			if not HullMarket.open(e) or Trade.refusal(st, e) != "":
				continue
			for wait in 200:
				if HullMarket.offers(st, e).is_empty() or HullMarket.pending(st, e) > 0:
					await process_frame
			for o in HullMarket.offers(st, e):
				if HullMarket.refusal(st, e, o["key"] as String) == "":
					return [e, o]
	return []


## Every piece of `id` on the ship he flies, in its hold, in the storage and in the ships of the list.
func _count(id: String) -> int:
	var n := float(_main.player.grid.items.values().count(id)) + (_main.player.goods.get(id, 0.0) as float) + _main.station.amount(id)
	n += float(_main.station.grid.items.values().count(id))
	for e in _main.state.hangar:
		var bp := Hangar.blueprint(e)
		n += float((bp["grid"] as VoxelGrid).items.values().count(id)) + ((bp["goods"] as Dictionary).get(id, 0.0) as float)
	return roundi(n)


func _test_flow() -> void:
	var st := _main.state
	var home := _main.station
	st.credits = 400000
	var found: Array = await _find_offer()
	_check("market: a hull he can buy", not found.is_empty())
	if found.is_empty():
		return
	var entry := found[0] as Dictionary
	var offer := found[1] as Dictionary
	var at := entry["id"] as String

	# Bought and sold at once loses money.
	var before := st.credits
	var r := _do("buy_hull", {"key": offer["key"]}, at)
	_check("buy: %s for %d Cr" % [offer["name"], offer["price"]], r.ok and st.hangar.size() == 1 and st.credits == before - (offer["price"] as int), r.reason)
	_check("buy: the same offer is gone", not _do("buy_hull", {"key": offer["key"]}, at).ok)
	var ship_id := st.hangar[0]["id"] as int
	var quote := Hangar.sell_quote(st, ship_id)
	_check("sell: at once for less than it cost", quote < (offer["price"] as int), "%d of %d" % [quote, offer["price"]])
	_check("sell: not at home, not elsewhere", not _do("sell_ship", {"ship": ship_id}).ok and not _do("sell_ship", {"ship": ship_id}, "s0_9").ok)

	# With a ship elsewhere every dock has the Ships tab, so that he can have it brought there.
	var menu := StationMenu.new()
	_main.add_child(menu)
	var other := ""
	for e in SystemContent.describe(st.galaxy.get_system(st.galaxy.home_id + 1), st.galaxy).stations:
		if not HullMarket.open(e) and Trade.refusal(st, e) == "" and (e["id"] as String) != at:
			other = e["id"] as String
	if other != "":
		menu.open_for(other)
		_check("tab: ships at a dock that sells none", menu._tabs_here(other).has(StationMenu.SHIPS_TAB), str(menu._tabs_here(other)))
	else:
		print("SKIP tab: no such dock next door")
	menu.queue_free()

	# Home, by way of the lanes.
	r = _do("board_ship", {"ship": ship_id})
	_check("board: not from afar", not r.ok, r.reason)
	r = _do("bring_ship", {"ship": ship_id})
	_check("bring: on its way", r.ok and st.hangar[0]["state"] != Hangar.LOST, r.reason)
	st.world_time += 7200.0
	Hangar.tick(st)
	_check("bring: it lies at home", st.hangar[0]["state"] == Hangar.HERE and st.hangar[0]["station"] == "home", str(st.hangar[0]["state"]))

	# The old ship carries a fitted part and loose goods; he changes over and back.
	home.storage[_part] = 1.0
	var mount := Modules.NONE
	for m: Dictionary in Fitting.mounts(_main.player):
		if (m["block"] as int) == Blocks.SHIELD_M:
			mount = m["cell"] as Vector3i
	_check("part: fitted to the old ship", mount != Modules.NONE and Fitting.fit(_main.player, mount, _part, _main.player, home) == "")
	_main.player.put_goods(_loose, 2.0)
	_main.player.put_goods(Economy.STEEL, 30.0)
	var cells := _main.player.grid.count
	var steel := _main.player.goods[Economy.STEEL] as float
	r = _do("board_ship", {"ship": ship_id, "cargo": true})
	await _frames(5)
	_check("board: he flies the new hull, the old one lies there", r.ok and _main.player.grid.count != cells and st.hangar.size() == 1
			and _main.docked_at == "home", "%s docked %s" % [r.reason, _main.docked_at])
	_check("board: the part stayed on the old ship, the loose ones came along", _count(_part) == 1 and not _main.player.grid.items.values().has(_part)
			and _count(_loose) == 2 and (_main.player.goods.get(_loose, 0.0) as float) > 0.0, "%d %d %s" % [_count(_part), _count(_loose), _main.player.goods])
	var old_id := st.hangar[0]["id"] as int
	r = _do("board_ship", {"ship": old_id, "cargo": true})
	await _frames(5)
	_check("board: back on the old ship, whole and with its part", r.ok and _main.player.grid.count == cells
			and _main.player.grid.items.get(mount, "") == _part and _count(_part) == 1 and _count(_loose) == 2, "%s %s" % [r.reason, _main.player.grid.items])
	_check("board: the steel is still there", is_equal_approx(_main.player.goods.get(Economy.STEEL, 0.0) as float, steel), str(_main.player.goods))

	# The yard builds a copy: no part with it, and it costs its bill.
	for item: String in Economy.ITEMS:
		home.storage[item] = 100000.0
	home.shipyard_level = 5   # level 1 builds nothing longer than 15 m
	var stock := _worth(home.storage)
	r = _do("yard_build", {"ship": 0, "name": "Second"})
	_check("yard: a copy is started", r.ok, r.reason)
	for k in 2000:
		if st.hangar.size() == 2:
			break
		_main.yard.work(10.0)
	_check("yard: it is finished and lies at home", st.hangar.size() == 2 and st.hangar[-1]["name"] == "Second" and st.hangar[-1]["station"] == "home",
			str(_main.yard.view()))
	var paid := stock - _worth(home.storage)
	_check("yard: it was paid with goods, no part was copied", paid > 0.0 and _count(_part) == 1, "%s %d" % [paid, _count(_part)])
	var back := Hangar.sell_quote(st, st.hangar[-1]["id"] as int)
	_check("yard: building to sell loses", float(back) < paid, "%d of %d" % [back, paid])

	# A sold ship pays for the part on it, once.
	r = _do("board_ship", {"ship": st.hangar[-1]["id"], "cargo": true})
	await _frames(5)
	var with_part := {}
	for e in st.hangar:
		if (Hangar.blueprint(e)["grid"] as VoxelGrid).items.values().has(_part):
			with_part = e
	var plain := roundi(Hangar.SELL_SHARE * ((with_part["sheet"] as Dictionary)["value_cr"] as float))
	_check("sell: the part on it is paid", absi(Hangar.sell_quote(st, with_part["id"] as int) - plain - roundi(Items.value_cr(_part) * ItemShop.PAY_MADE)) <= 1,
			"%d, hull %d" % [Hangar.sell_quote(st, with_part["id"] as int), plain])

	# Saved and read.
	var d := JSON.parse_string(JSON.stringify(_main.save.capture().to_dict())) as Dictionary
	var again := GameState.from_dict(d)
	_check("save: the list comes back", again.hangar.size() == st.hangar.size() and again.hangar.map(func(e: Dictionary) -> String: return e["name"] as String)
			== st.hangar.map(func(e: Dictionary) -> String: return e["name"] as String))
	var kept := 0
	for e in again.hangar:
		kept += (Hangar.blueprint(e)["grid"] as VoxelGrid).items.values().count(_part)
	_check("save: with the part on it", kept == 1, str(kept))


func _worth(goods: Dictionary) -> float:
	var out := 0.0
	for k: String in goods:
		out += (goods[k] as float) * (Economy.BASE_PRICE.get(k, 0.0) as float)
	return out
