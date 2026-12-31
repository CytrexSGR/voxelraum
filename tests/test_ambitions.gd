extends SceneTree
## The long goals after the first steps (src/ui/ambitions.gd): every one reaches its need by the real path or by a set-up
## state, the "Next:" line, pinning, and the silent start of an old save. Real Main scene.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_ambitions.gd

var _failed := 0
var _main: Main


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
	var scratch := OS.get_user_data_dir().path_join("ambition_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_main = await MpBoot.boot(self, 1, "home", scratch)
	_main.raid.process_mode = Node.PROCESS_MODE_DISABLED
	await _frames(2)
	_test_list()
	_test_new_game()
	_test_first_steps()
	_test_trade()
	_test_ships()
	await _test_station()
	_test_danger()
	_test_next_and_pin()
	_test_save()
	_test_modes()
	await MpBoot.free_main(_main)
	await _test_old_save(scratch)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame
		await process_frame


func _have(id: String) -> int:
	return Ambitions.have(_main, id)


func _done(id: String) -> bool:
	return Ambitions.done(_main.state, id)


func _reached(id: String, what: String) -> void:
	_main.chronicle.poll()
	var need := Ambitions.find(id)["need"] as int
	_check("%s: %s" % [id, what], _have(id) >= need and _done(id), "have %d of %d, done %s" % [_have(id), need, _done(id)])


func _test_list() -> void:
	var all := Ambitions.list()
	_check("28 to 33 goals", all.size() >= 28 and all.size() <= 33, str(all.size()))
	var ids := {}
	var groups := {}
	for d in all:
		ids[d["id"]] = true
		groups[d["group"]] = true
	_check("ids are unique", ids.size() == all.size())
	_check("six groups, the near ones first", groups.keys() == ["First steps", "Trade", "Ships", "Station", "Danger", "Discovery"],
			str(groups.keys()))


func _test_new_game() -> void:
	_main.chronicle.poll()
	var done: Array = []
	for d in Ambitions.list():
		if _done(d["id"] as String):
			done.append(d["id"])
	_check("a new game has nothing done", done.is_empty() and _main.state.chronicle.is_empty(), "%s %s" % [done, _main.state.chronicle])


## The near goals of the first quarter hour pay at once: first sale, first gate, first hit on a pirate.
func _test_first_steps() -> void:
	var st := _main.state
	var upgrade := 0.0
	for item: String in Economy.SHIPYARD_COSTS[0]:
		upgrade += (Economy.SHIPYARD_COSTS[0][item] as float) * (Economy.BASE_PRICE[item] as float)
	for id: String in ["first_sale", "first_gate", "first_hit"]:
		var pay := Ambitions.find(id).get("reward", 0) as int
		_check("%s: a small reward" % id, pay > 0 and pay <= upgrade / 10.0, "%d of %d" % [pay, int(upgrade)])
	var before_counters := st.counters.duplicate(true)
	var before_log := st.trade_log.duplicate(true)
	var before_news := st.chronicle.duplicate(true)
	var before_visited := st.visited.duplicate()
	var before_credits := st.credits
	var was := st.current_system
	var said: Array[String] = []
	var hear := func(text: String, _level: int, _action: String) -> void: said.append(text)
	_main.events.notify.connect(hear)

	var buyer := _buyers(1)[0]
	st.current_system = (buyer["info"] as SystemInfo).id
	_main.player.goods[Economy.STEEL] = 5.0
	var credits := st.credits
	var cr := Trade.sell(st, _main.player, buyer["entry"] as Dictionary, buyer["info"] as SystemInfo, Economy.STEEL, 5.0)
	_reached("first_sale", "the first sale")
	var pay := Ambitions.find("first_sale").get("reward", 0) as int
	_check("first sale: paid at once", st.credits == credits + cr + pay, "%d, want %d + %d + %d" % [st.credits, credits, cr, pay])
	_check("first sale: the notice names the reward", said.any(func(t: String) -> bool:
			return t.begins_with("Goal reached: ") and t.ends_with("+%s" % Hud.format_credits(pay))), str(said))
	credits = st.credits
	_main.chronicle.poll()
	_check("first sale: paid once", st.credits == credits, "%d %d" % [st.credits, credits])
	st.current_system = was

	_check("first gate: not yet", not _done("first_gate"), str(st.visited))
	st.visit((buyer["info"] as SystemInfo).id if (buyer["info"] as SystemInfo).id != was else was + 1)
	_reached("first_gate", "a second system")
	_check("first gate: paid", st.credits == credits + (Ambitions.find("first_gate").get("reward", 0) as int),
			"%d %d" % [st.credits, credits])

	var at := _main.player.global_position + Vector3(0.0, 0.0, -200.0)
	var pirate := _main.spawn_ship_here(Blueprints.pirate(), Teams.PIRATES, Transform3D(Basis.IDENTITY, at))
	credits = st.credits
	_hit(_main.player, pirate, Teams.PIRATES)
	_hit(_main.station, _main.player, Teams.PLAYER)
	_main.chronicle.poll()
	_check("first hit: a hit by a pirate does not count, nor one on his own side", not _done("first_hit"))
	_hit(pirate, _main.player, Teams.PLAYER)
	_reached("first_hit", "his shot on a pirate")
	pay = Ambitions.find("first_hit").get("reward", 0) as int
	_check("first hit: paid", st.credits == credits + pay, "%d %d" % [st.credits, credits])
	_hit(pirate, _main.player, Teams.PLAYER)
	_check("first hit: paid once", st.credits == credits + pay, "%d %d" % [st.credits, credits])

	(st.counters["done"] as Dictionary).erase("first_hit")
	st.counters.erase("pirate_hit")
	_hit(pirate, _main.station, Teams.PLAYER)
	_reached("first_hit", "a turret of his station")

	(st.counters["done"] as Dictionary).erase("first_gate")
	credits = st.credits
	st.creative = true
	_reached("first_gate", "in creative")
	_check("creative: nothing is paid", st.credits == credits, "%d %d" % [st.credits, credits])
	st.creative = false

	_main.events.notify.disconnect(hear)
	pirate.queue_free()
	st.counters = before_counters
	st.trade_log = before_log
	st.chronicle = before_news
	st.visited = before_visited
	st.credits = before_credits
	_main.player.goods.clear()


## One shot of `by` that lands on `on`, through the path every weapon uses.
func _hit(on: VoxelBody, by: VoxelBody, team: int) -> void:
	_main.combat.apply_hit(on, on.com_world(), Vector3.UP, Damage.Type.KINETIC, 1.0, 0.5, by, team, by.com_world())


## A trade port that buys steel, from the real galaxy.
func _buyers(n: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var st := _main.state
	for info in st.galaxy.systems:
		for e in SystemContent.describe(info, st.galaxy).stations:
			if Trade.refusal(st, e) == "" and Market.trades(e, st).has(Economy.STEEL) and (e["kind"] as int) != NpcStation.Kind.NEST:
				out.append({"entry": e, "info": info})
				break
		if out.size() >= n:
			break
	return out


func _test_trade() -> void:
	var st := _main.state
	var buyers := _buyers(10)
	_check("ten systems buy steel", buyers.size() == 10, str(buyers.size()))
	var first := buyers[0]
	var was := st.current_system
	# What the exchange at home sells to a station elsewhere is no sale in that system.
	_main.events.traded.emit((first["entry"] as Dictionary)["id"] as String, Economy.STEEL, 5.0, 100)
	_check("a sale from afar does not count its system", _have("sell_10") == 0, str(_have("sell_10")))
	st.current_system = (first["info"] as SystemInfo).id
	_main.player.goods[Economy.STEEL] = 20.0
	var cr := Trade.sell(st, _main.player, first["entry"] as Dictionary, first["info"] as SystemInfo, Economy.STEEL, 20.0)
	_check("a real sale counts its profit", cr > 0 and _have("earn_10k") == cr, "%d %d" % [cr, _have("earn_10k")])
	_check("and its system", _have("sell_10") == 1, str(_have("sell_10")))
	# Bought and sold back: no profit, nothing earned.
	var before := _have("earn_10k")
	st.credits = 100000
	Trade.buy(st, _main.player, first["entry"] as Dictionary, first["info"] as SystemInfo, Economy.STEEL, 10.0)
	Trade.sell(st, _main.player, first["entry"] as Dictionary, first["info"] as SystemInfo, Economy.STEEL, 10.0)
	_check("selling back what was bought earns nothing", _have("earn_10k") <= before, "%d > %d" % [_have("earn_10k"), before])
	for b in buyers:
		st.current_system = (b["info"] as SystemInfo).id
		_main.player.goods[Economy.STEEL] = 5.0
		Trade.sell(st, _main.player, b["entry"] as Dictionary, b["info"] as SystemInfo, Economy.STEEL, 5.0)
	st.current_system = was
	_reached("sell_10", "ten sales in ten systems")
	for row: Array in [["earn_10k", 10000], ["earn_100k", 100000], ["earn_1m", 1000000]]:
		st.counters["trade_cr"] = (row[1] as int)
		_reached(row[0] as String, "the counter")
	_main.player.goods.clear()
	for f: String in st.reputation:
		st.reputation[f] = GameState.ALLIED_FROM
		break
	_reached("friend", "standing 60")
	# A finished building site with more than a fifth of it from him.
	(st.sites.get_or_add("done", []) as Array).append({"system": st.galaxy.home_id, "kind": "habitat", "faction": "lumen", "slot": 0,
			"life": 99, "pos": [0.0, 0.0, 0.0], "yaw": 0.0, "t": 0, "his": 50000.0, "worth": 90000.0})
	_reached("site_partner", "a partner of a site")


func _test_ships() -> void:
	var st := _main.state
	_check("one ship at the start", _have("ships_2") == 1, str(_have("ships_2")))
	var snap: Dictionary = _main.save._ship_snapshot(_main.player)
	Hangar.store(st, snap, "Two", st.current_system, "home", 0)
	_reached("ships_2", "a second ship on the list")
	for i in 3:
		Hangar.store(st, snap, "More %d" % i, st.current_system, "home", 0)
	_reached("ships_5", "five ships")
	for cls: String in ["freighter", "cruiser", "capital"]:
		var id := "fly_" + cls
		_check("%s: not yet" % id, _have(id) == 0, str(_have(id)))
		var def := ShipClasses.get_def(cls)
		var was := _main.player.design
		_main.player.design = _hull(def)
		_reached(id, "flying one")
		_main.player.design = was
	_main.events.ship_built.emit("Copy", false)
	_check("a copy is not an own design", _have("design") == 0)
	_main.events.ship_built.emit("Mine", true)
	_reached("design", "the yard finished his design")


## A plain bar of blocks of the length and block count of class `def` (0.5 m blocks).
func _hull(def: ShipClassDef) -> VoxelGrid:
	var length := ceili((def.length_min_m + 1.0) / _main.player.voxel_size)
	var g := VoxelGrid.new(length, 12, 12)
	for x in length:
		for y in 12:
			for z in 12:
				g.set_at(x, y, z, Blocks.HULL)
	# A freighter is told by its hold.
	if def.id == "freighter":
		for x in Ambitions.FREIGHTER_HOLD + 5:
			g.set_at(x, 0, 0, Blocks.CARGO)
	return g


func _test_station() -> void:
	var st := _main.state
	_main.station.shipyard_level = 3
	_reached("yard_3", "level 3")
	_main.station.shipyard_level = 5
	_reached("yard_5", "level 5")
	_check("rank: the starting station is no Bastion", not _done("bastion") or (HomeStanding.of(_main.station, st)["rank"] as int) >= 3)
	var g := _main.station.grid
	# A big, lit station: score by blocks alone.
	var want: int = HomeStanding.STEPS[3] * roundi(HomeStanding.BLOCKS_PER_POINT)
	var side := ceili(pow(float(want), 1.0 / 3.0)) + 1
	var big := VoxelGrid.new(maxi(g.sx, side), maxi(g.sy, side), maxi(g.sz, side))
	for x in big.sx:
		for y in big.sy:
			for z in big.sz:
				big.set_at(x, y, z, Blocks.HULL)
	var small: VoxelGrid = g
	_main.station.grid = big
	_reached("bastion", "a large station")
	_reached("citadel", "a large station")
	_main.station.grid = small
	_check("done stays done", _done("citadel"))
	var bare := VoxelGrid.new(24, 8, 8)
	bare.set_at(1, 1, 1, Blocks.HULL)
	_main.station.grid = bare
	_check("electronics: nothing yet", _have("electronics") == 0, str(_have("electronics")))
	var mod := VoxelGrid.new(24, 8, 8)
	mod.set_at(1, 1, 1, Blocks.REFINERY)
	mod.set_at(12, 1, 1, Blocks.ELECTRONICS_FAB)
	_main.station.grid = mod
	_reached("electronics", "refinery and fab")
	_main.station.grid = small
	st.item_plans.append(Items.make_id(Items.bases()[0], Workshop.PLAN_FROM_TIER, Items.variants(Items.bases()[0])[0]))
	_reached("plan", "a red plan")


func _fit(tier: int) -> void:
	_main.player.grid.items[Vector3i.ZERO] = Items.make_id(Items.bases()[0], tier, Items.variants(Items.bases()[0])[0])


func _test_danger() -> void:
	var st := _main.state
	_fit(2)
	_main.chronicle.poll()
	_check("a yellow part is not red", not _done("part_red"))
	_fit(3)
	_reached("part_red", "a red part fitted")
	_fit(4)
	_reached("part_purple", "a purple part fitted")
	_main.player.grid.items.clear()
	_main.events.nest_destroyed.emit(st.current_system, false)
	_reached("nest", "a nest")
	_check("small nest is not large", not _done("large_nest"))
	_main.events.nest_destroyed.emit(st.current_system, true)
	_reached("large_nest", "a large nest")
	st.destroyed_npc["salvage_stripped:s1_9"] = 1.0
	_reached("hulk", "a stripped hulk")
	for ring: int in [3, 5]:
		for info in st.galaxy.systems:
			if info.ring == ring:
				st.visit(info.id)
				break
		_reached("ring_%d" % ring, "visited")


func _test_next_and_pin() -> void:
	var st := _main.state
	var was := st.counters.duplicate(true)
	st.counters["done"] = {}
	st.counters["pin"] = ""
	st.counters["sold_in"] = {"1": 1, "2": 1, "3": 1, "4": 1}
	st.counters["trade_cr"] = 100
	st.counters["nests"] = 0
	st.counters["large_nests"] = 0
	st.counters["designs"] = 0
	Ambitions.pin(st, "sell_10")
	_check("the pinned goal is the line", Ambitions.next_line(_main) == "Next: Sell in 10 different systems, 4 of 10", Ambitions.next_line(_main))
	Ambitions.pin(st, "nest")
	_check("a yes or no goal has no numbers", Ambitions.next_line(_main) == "Next: Destroy a pirate nest", Ambitions.next_line(_main))
	Ambitions.pin(st, "nest")
	_check("pinning again lets go", (st.counters.get("pin", "") as String) == "", str(st.counters.get("pin")))
	var near := Ambitions.next_def(_main)
	var best := 0.0
	for d in Ambitions.list():
		if not _done(d["id"] as String):
			best = maxf(best, Ambitions.share(_main, d))
	_check("none picked: the nearest by share", is_equal_approx(Ambitions.share(_main, near), best), "%s %f" % [near["id"], best])
	(st.counters["done"] as Dictionary)["sell_10"] = 1.0
	Ambitions.pin(st, "sell_10")
	_check("a finished pin is passed over", not Ambitions.next_line(_main).contains("Sell in 10"), Ambitions.next_line(_main))
	st.counters = was
	_main.state.goal_step = Goals.STEPS.size()
	_main.hud._update_goal()
	_check("the HUD shows it after the first steps", _main.hud._goal.begins_with("Next: ") or _all_done(), _main.hud._goal)


func _all_done() -> bool:
	return Ambitions.list().all(func(d: Dictionary) -> bool: return _done(d["id"] as String))


func _test_save() -> void:
	var st := _main.state
	st.counters["pin"] = "sell_10"
	var back := GameState.from_dict(JSON.parse_string(JSON.stringify(st.to_dict())) as Dictionary)
	_check("counters survive a save", (back.counters.get("pin", "") as String) == "sell_10" and Ambitions.done(back, "nest")
			and (back.counters.get("trade_cr", 0) as int) == (st.counters.get("trade_cr", 0) as int), str(back.counters))
	_check("counted numbers come back as ints", back.counters.get("trade_cr") is int, str(typeof(back.counters.get("trade_cr"))))
	var fresh := GameState.new_game(1)
	var d := fresh.to_dict()
	_check("a fresh state writes neither", not d.has("counters") and not d.has("chronicle"))
	var old := GameState.from_dict(d)
	_check("and loads without them", old.counters.is_empty() and old.chronicle.is_empty())


func _test_modes() -> void:
	var st := _main.state
	st.creative = true
	_check("creative: no line", Ambitions.next_line(_main) == "")
	_check("creative: the pages are there", Ambitions.active(_main))
	st.creative = false
	st.shared["v"] = 1
	var n := st.chronicle.size()
	_check("lasting world: no goals", not Ambitions.active(_main) and Ambitions.next_line(_main) == "")
	_main.events.nest_destroyed.emit(st.current_system, false)
	_check("lasting world: no chronicle", st.chronicle.size() == n)
	st.shared.clear()


func _test_old_save(scratch: String) -> void:
	StartScreen.shown = true
	var s := GameState.new_game(1)
	s.trade_log.append({"t": 1.0, "station": "s1_0", "item": "steel", "units": 5.0, "credits": 20000, "profit": 20000})
	s.destroyed_npc["s2_0"] = 100.0
	for info in s.galaxy.systems:
		if info.ring == 3:
			s.visit(info.id)
			break
	s.world_time = 5000.0
	Main.boot_state = s
	SaveGame.dir_override = scratch
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	var toasts: Array[String] = []
	m.events.notify.connect(func(t: String, _l: int, _a: String) -> void: toasts.append(t))
	await _frames(4)
	m.chronicle.poll()
	_check("old save: what the state says is done", Ambitions.done(s, "earn_10k") and Ambitions.done(s, "nest")
			and Ambitions.done(s, "ring_3"), str(s.counters))
	_check("old save: no notices", not toasts.any(func(t: String) -> bool: return t.contains("Goal")), str(toasts))
	_check("old save: all before the records began", not s.chronicle.is_empty()
			and s.chronicle.all(func(r: Dictionary) -> bool: return (r["t"] as float) < 0.0), str(s.chronicle))
	await MpBoot.free_main(m)
