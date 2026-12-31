extends SceneTree
## Plunder (docs/plan-sandbox-2.md): nest hoards, the crates a destroyed nest leaves and the cargo of shot pirates.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_plunder.gd

var _failed := 0
var _main: Main


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


## Goods as text in one order: a save sorts the keys.
static func _sorted(goods: Dictionary) -> String:
	var keys := goods.keys()
	keys.sort()
	return ", ".join(keys.map(func(k: String) -> String: return "%s %.1f" % [k, goods[k]]))


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	StartScreen.shown = true
	Main.boot_state = GameState.new_game(1)
	SaveGame.dir_override = OS.get_user_data_dir().path_join("plunder_saves")
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	for i in 4:
		await physics_frame
	_test_hoard()
	_test_split()
	_test_cargo()
	await _test_nest()
	await _test_pirates()
	await _test_hold_full()
	print("failed: ", _failed)
	await MpBoot.free_main(_main)
	SaveGame.dir_override = ""
	quit(1 if _failed > 0 else 0)


static func _worth(goods: Dictionary) -> float:
	var w := 0.0
	for item: String in goods:
		w += (goods[item] as float) * (Economy.BASE_PRICE.get(item, 0.0) as float)
	return w


func _entry(id: String, size: int) -> Dictionary:
	return {"id": id, "kind": NpcStation.Kind.NEST, "size": size}


func _info(ring: int) -> SystemInfo:
	var info := SystemInfo.new()
	info.id = 4000 + ring
	info.ring = ring
	return info


func _test_hoard() -> void:
	var state := _main.state
	var same := true
	var in_range := true
	var bad := ""
	var goods_ok := true
	var ores_ok := true
	var kits := {}
	var kit_hoards := 0
	var deep := 0
	for ring: int in [1, 2, 3, 4, 5, 6]:
		for size in 2:
			var target := 1500.0 * ring * (2.5 if size == 1 else 1.0)
			for k in 40:
				var e := _entry("s%d_%d" % [ring, k], size)
				var h := Plunder.hoard(state, _info(ring), e)
				if h != Plunder.hoard(state, _info(ring), e):
					same = false
				var plain := {}
				for item: String in h:
					if Plunder.is_piece(item):
						continue
					if Economy.KIT_NAME.has(item):
						kits[item] = true
						kit_hoards += 1
						if ring < 4:
							bad = "kit in ring %d" % ring
					else:
						plain[item] = h[item]
				if ring >= 4:
					deep += 1
				var w := _worth(plain)
				if absf(w - target) > 0.25 * target:
					in_range = false
					bad = "ring %d size %d: %.0f, target %.0f" % [ring, size, w, target]
				if plain.size() < 3 or plain.size() > 5:
					goods_ok = false
				if (plain.has(Economy.IRIDIUM) and ring < 4) or (plain.has(Economy.TITANIUM) and ring < 2):
					ores_ok = false
	_check("the hoard is the same when asked again", same)
	_check("its worth is within 25 % of the target", in_range, bad)
	_check("three to five goods", goods_ok)
	_check("titanium and iridium only where their ore is", ores_ok)
	var share := float(kit_hoards) / float(deep)
	_check("a module kit in about a third of the deep hoards, never outside", share > 0.2 and share < 0.5 and bad == "", "%.2f %s" % [share, bad])
	var fresh := GameState.from_dict(JSON.parse_string(JSON.stringify(state.to_dict())) as Dictionary)
	var e1 := _entry("s9_0", 0)
	_check("the same after a reload", Plunder.hoard(state, _info(3), e1) == Plunder.hoard(fresh, _info(3), e1))
	var before := Plunder.hoard(state, _info(3), e1)
	state.destroyed_npc["s9_0"] = 5000.0
	_check("another one after a respawn", Plunder.hoard(state, _info(3), e1) != before)
	state.destroyed_npc.erase("s9_0")
	# what the nest really robbed, capped, and only once
	var info := _info(2)
	var base := _worth(Plunder.hoard(state, info, _entry("s8_0", 0)))
	state.sim.econ.loot_value[info.id] = 4000.0
	var with_loot := _worth(Plunder.hoard(state, info, _entry("s8_0", 0)))
	_check("robbed goods are in the hoard", absf(with_loot - base - 4000.0) < 600.0, "%.0f %.0f" % [base, with_loot])
	state.sim.econ.loot_value[info.id] = 50000.0
	var capped := _worth(Plunder.hoard(state, info, _entry("s8_0", 0)))
	_check("the robbed share is capped at 10,000", absf(capped - base - Plunder.LOOT_CAP) < 800.0, "%.0f %.0f" % [base, capped])
	_check("asking takes nothing out", is_equal_approx(Plunder.robbed(state, info, _entry("s8_0", 0)), Plunder.LOOT_CAP))
	state.sim.econ.loot_value.erase(info.id)


func _test_split() -> void:
	var ok := true
	var bad := ""
	for ring: int in [1, 3, 6]:
		for size in 2:
			for k in 60:
				var info := _info(ring)
				_main.state.sim.econ.loot_value[info.id] = 20000.0 if k % 2 == 0 else 0.0
				var h := Plunder.hoard(_main.state, info, _entry("p%d_%d" % [ring, k], size))
				var crates := Plunder.split(h)
				var sum := {}
				for c in crates:
					var n := 0.0
					var kinds := 0
					for item: String in c:
						if not Plunder.is_piece(item):
							n += c[item] as float
							kinds += 1
						sum[item] = (sum.get(item, 0.0) as float) + (c[item] as float)
					if kinds < 1 or kinds > 2 or n > 125.0:
						ok = false
						bad = "crate %s" % [c]
				if crates.size() < 3 or crates.size() > 6 or sum != h:
					ok = false
					bad = "%d crates, %s of %s" % [crates.size(), sum, h]
				_main.state.sim.econ.loot_value.erase(info.id)
	_check("3 to 6 crates of one or two goods, about 120 units at most, nothing lost", ok, bad)


func _test_cargo() -> void:
	var r := RandomNumberGenerator.new()
	r.seed = 11
	for row: Array in [["fighter", 0.3, 60.0], ["corvette", 0.5, 150.0], ["frigate", 1.0, 500.0], ["cruiser", 1.0, 1800.0],
			["capital", 1.0, 6000.0]]:
		var cls := row[0] as String
		var n := 0
		var sum := 0.0
		for i in 1000:
			var g := Plunder.cargo_of(cls, 4, r)
			if not g.is_empty():
				n += 1
				sum += _worth(g)
		var share := n / 1000.0
		var worth := sum / maxf(n, 1.0)
		var target := (row[2] as float) * 1.6
		_check("%s: chance %.1f, worth %.0f" % [cls, row[1], target], absf(share - (row[1] as float)) < 0.05 and absf(worth - target) < 0.25 * target,
			"share %.2f worth %.0f" % [share, worth])


func _find_nest(ring_min: int) -> SystemInfo:
	for s in _main.state.galaxy.systems:
		if s.type == SystemInfo.Type.PIRATE_NEST and s.ring >= ring_min:
			return s
	return null


## Builds and enters a system as the current one (no jump), as test_live_battle does.
func _enter(info: SystemInfo) -> SystemSpace:
	var sp := SystemSpace.new()
	sp.main = _main
	sp.plan_build(SystemContent.describe(info, _main.state.galaxy))
	while not sp.step(INF, true):
		pass
	if _main.system != null and is_instance_valid(_main.system) and _main.system != sp:
		_main.system.visible = false
	_main.add_child(sp)
	_main.system = sp
	_main.state.current_system = info.id
	return sp


func _crates(sp: Node) -> Array[LootContainer]:
	var out: Array[LootContainer] = []
	for n in get_nodes_in_group("loot"):
		if sp.is_ancestor_of(n) and not n.is_queued_for_deletion():
			out.append(n as LootContainer)
	return out


func _test_nest() -> void:
	var rim := SystemContent.describe(_find_nest(1), _main.state.galaxy)
	var info := _find_nest(4)
	_check("a deep nest system exists", info != null)
	if info == null:
		return
	var sp := _enter(info)
	var nest: NpcStation = null
	for st in sp.npc_stations():
		if st.kind == NpcStation.Kind.NEST:
			nest = st
	_check("nest present", nest != null)
	if nest == null:
		return
	_check("large nest from ring 4 on, small below", nest.large and (rim.stations[0]["size"] as int) == (1 if _find_nest(1).ring >= 4 else 0))
	nest.turrets.rescan()
	_check("the large nest has its turrets", Modules.anchors(nest.grid, Blocks.TURRET).size() >= 14, str(Modules.anchors(nest.grid, Blocks.TURRET).size()))
	_main.state.sim.econ.loot_value[info.id] = 3000.0
	var hoard := Plunder.hoard(_main.state, info, nest.entry)
	var credits := _main.state.credits
	var said: Array[String] = []
	# A goal reached by it is told as well (Ambitions); here only the nest's own message counts.
	var on_say := func(text: String, _level: int, _key: String) -> void:
		if not text.begins_with("Goal reached: "):
			said.append(text)
	_main.events.notify.connect(on_say)
	for i in nest.grid.cells.size():
		if nest.grid.cells[i] == Blocks.CORE:
			nest.grid.set_index(i, 0)
	nest._on_voxels_changed()
	await physics_frame
	_main.events.notify.disconnect(on_say)
	var crates := _crates(sp)
	_check("the hoard drifts free in 3 to 6 crates", crates.size() >= 3 and crates.size() <= 6, str(crates.size()))
	var sum := {}
	var near := true
	var long_lived := true
	var half := nest.grid.sx * 0.5 * nest.voxel_size
	var centre := nest.to_global(nest.origin_offset + Vector3(nest.grid.sx, nest.grid.sy, nest.grid.sz) * 0.5 * nest.voxel_size)
	for c in crates:
		for item: String in c.goods:
			sum[item] = (sum.get(item, 0.0) as float) + (c.goods[item] as float)
		var d := c.global_position.distance_to(centre)
		near = near and d > half and d < half + 80.0
		long_lived = long_lived and c.life_left > Plunder.HOARD_LIFE_S - 5.0
	_check("the crates hold the hoard", sum == hoard, "%s / %s" % [sum, hoard])
	_check("around the wreck, outside it", near)
	_check("they live 30 minutes", long_lived)
	_check("reward and message", _main.state.credits == credits + 1000 * info.ring and said.size() == 1
		and said[0] == "Pirate nest destroyed: +%s. Its hoard drifts free: %d crates." % [Hud.format_credits(1000 * info.ring), crates.size()], str(said))
	_check("what it robbed is taken out", is_equal_approx(Plunder.robbed(_main.state, info, nest.entry), 0.0)
		and is_equal_approx(_main.state.sim.econ.loot_value[info.id] as float, 3000.0))
	# as after a jump: the player in this system, 1 km from the wreck
	var home := _main.player.get_parent()
	var home_pos := _main.player.global_position
	_main.player.reparent(sp)
	_main.player.global_position = centre + Vector3(0, 0, 1000.0)
	_main.player.reset_physics_interpolation()
	_main.scan.dirty = true
	var listed: Array[Dictionary] = []
	for it in TargetPick.candidates(_main):
		if (it["key"] as String).begins_with("loot:"):
			listed.append(it)
	_check("radar, map and middle mouse button know them from 1 km", listed.size() == crates.size(), str(listed.size()))
	# the guards are dead: a ship in the line of sight is picked before a crate
	for ship in _main.system.pirates():
		ship.free()
	var eye := _main.player.global_position
	var picked := 0
	var front := 0
	var all := TargetPick.candidates(_main)
	for c in crates:
		if c.global_position.distance_to(eye) >= centre.distance_to(eye):
			continue   # behind the wreck: the wreck in front of it is what gets picked
		front += 1
		var i := TargetPick.best(all, eye, (c.global_position - eye).normalized())
		picked += 1 if i >= 0 and (all[i]["key"] as String).begins_with("loot:") else 0
	_check("the reticle on a crate before the wreck picks it", front > 0 and picked == front, "%d of %d" % [picked, front])
	_main.player.reparent(home)
	_main.player.global_position = home_pos
	_main.player.reset_physics_interpolation()
	# Saved, loaded and entered again: the crates are where they were, with what was left in them and less time.
	(crates[0].goods as Dictionary)[crates[0].goods.keys()[0]] = 1.0
	Plunder.keep_crates(_main.state, info.id, sp)
	var was: Array[String] = []
	var longest := 0.0
	for c in crates:
		was.append("%s %s" % [_sorted(c.goods), c.global_position.round()])
		longest = maxf(longest, c.life_left)
		c.free()
	var again := GameState.from_dict(JSON.parse_string(JSON.stringify(_main.state.to_dict())) as Dictionary)
	again.world_time += 100.0
	var back := Plunder.put_back_crates(again, info.id, sp)
	var now: Array[String] = []
	var less := true
	for c in _crates(sp):
		now.append("%s %s" % [_sorted(c.goods), c.global_position.round()])
		less = less and c.life_left < longest - 99.0 and c.life_left > Plunder.HOARD_LIFE_S - 200.0
	_check("crates come back after a save, with what was left in them", back == was.size() and now == was and less, "%s / %s" % [now, was])
	_check("they are off the record then, so nothing is doubled", again.crates.is_empty() and Plunder.put_back_crates(again, info.id, sp) == 0)
	again = GameState.from_dict(JSON.parse_string(JSON.stringify(_main.state.to_dict())) as Dictionary)
	again.world_time += longest
	_check("their time runs out while he is away", Plunder.put_back_crates(again, info.id, sp) == 0)
	_main.state.crates.clear()
	for c in _crates(sp):
		c.free()


func _pirate(sp: Node, cls: String, at: Vector3) -> Ship:
	var s := Fleet.spawn(sp, Fleet.blueprint(cls, "pirates", 3), Teams.PIRATES, "pirates", Transform3D(Basis.IDENTITY, at))
	s.freeze = true
	s.died.connect(_main._on_ship_died.bind(s))
	return s


func _kill(s: Ship, by: Node) -> void:
	s.last_hit_by = by
	s.destroy()


func _test_pirates() -> void:
	var sp := _main.system
	var at := Vector3(3000, 500, 3000)
	for cls: String in ["frigate", "cruiser", "capital"]:
		var s := _pirate(sp, cls, at)
		_kill(s, _main.player)
		var crates := _crates(sp)
		_check("a %s drops one crate" % cls, crates.size() == 1 and crates[0].total() > 0.0, str(crates.size()))
		for c in crates:
			c.free()
		s.free()
	var f := _pirate(sp, "frigate", at)
	_kill(f, _main.station)
	_check("the station's kill drops too", _crates(sp).size() == 1)
	for c in _crates(sp):
		c.free()
	f.free()
	var other := _pirate(sp, "frigate", at + Vector3(200, 0, 0))
	for by: Variant in [null, other]:
		var s := _pirate(sp, "frigate", at)
		_kill(s, by as Node)
		_check("no drop for a kill that is not the player's (%s)" % ["nobody" if by == null else "another ship"], _crates(sp).is_empty())
		s.free()
	other.free()
	var t := _pirate(sp, "frigate", at)
	t.set_meta(Spawner.TAG, true)
	_kill(t, _main.player)
	_check("none for a ship of the spawn menu", _crates(sp).is_empty())
	t.free()
	var sh := _pirate(sp, "frigate", at)
	sh.is_escape = true
	_kill(sh, _main.player)
	_check("none for an escape shuttle", _crates(sp).is_empty())
	sh.free()
	var drone := Drone.spawn(sp, _main.station, "combat", Transform3D(Basis.IDENTITY, at), Vector3.ZERO)
	if drone != null:
		drone.faction_id = "pirates"
		drone.last_hit_by = _main.player
		_check("none for a drone", Plunder.on_ship_died(_main, drone, at) == null and _crates(sp).is_empty())
		drone.free()
	# the cap: 24 crates per system, the oldest small one goes
	var big := LootContainer.drop_many(sp, at, {Economy.PARTS: 5.0}, Plunder.HOARD_LIFE_S)
	var first: LootContainer = null
	_main.state.creative = true   # crates without parts: one with an item is never taken by the cap
	for i in 26:
		var s := _pirate(sp, "frigate", at)
		_kill(s, _main.player)
		s.free()
		if i == 0:
			for c in _crates(sp):
				if c != big:
					first = c
					c.life_left -= 100.0
		await process_frame
	_main.state.creative = false
	_check("at most 24 crates", _crates(sp).size() == Plunder.CRATE_CAP, str(_crates(sp).size()))
	_check("the oldest small one went first, the big one stays", not is_instance_valid(first) and is_instance_valid(big))
	for c in _crates(sp):
		c.free()


func _test_hold_full() -> void:
	var p := _main.player
	var said: Array[String] = []
	var on_say := func(text: String, _level: int, _key: String) -> void: said.append(text)
	_main.events.notify.connect(on_say)
	p.goods.clear()
	var room := p.goods_room()
	var c := LootContainer.drop_many(_main.system, p.global_position, {Economy.PARTS: room + 7.0, "kit_turret": 1.0})
	for i in 90:
		await physics_frame
	_main.events.notify.disconnect(on_say)
	_check("what does not fit stays in the crate, a kit stays whole", is_instance_valid(c) and is_equal_approx(c.total(), 8.0)
		and is_equal_approx(c.goods["kit_turret"] as float, 1.0), str(c.goods if is_instance_valid(c) else {}))
	_check("the full hold is said once", said == (["Hold full: 8 units stay in the crate."] as Array[String]), str(said))
	p.goods.clear()
	c.free()
