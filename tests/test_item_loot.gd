extends SceneTree
## Items as loot (docs/plan-sandbox-2-items.md, lane L): the drop of a shot pirate, crates with parts, the hoard of a nest,
## what an old hulk carries, and no item back from a wreck of his own.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_item_loot.gd

var _failed := 0
var _main: Main
var _said: Array[String] = []


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	SaveGame.dir_override = OS.get_user_data_dir().path_join("item_loot_saves")
	var gs := GameState.new_game(1)
	await _boot(gs, gs.current_system)
	_test_drop_table()
	_test_hoard()
	await _test_pirates()
	await _test_crate()
	await _test_nest_panel()
	await _test_own_wreck()
	await _test_hulk()
	print("failed: ", _failed)
	await _end()
	SaveGame.dir_override = ""
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _end() -> void:
	if _main != null and is_instance_valid(_main):
		await MpBoot.free_main(_main)
	_main = null
	current_scene = null
	Main.boot_state = null
	UiModal.reset()


func _boot(gs: GameState, system_id: int) -> void:
	await _end()
	gs.current_system = system_id
	gs.visit(system_id)
	Main.boot_state = gs
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await _frames(3)
	_main.traffic.use_worker = false
	await _frames(4)
	_main.events.notify.connect(func(text: String, _level: int, _key: String) -> void: _said.append(text))


func _info(ring: int, founder := "pirates") -> SystemInfo:
	var info := SystemInfo.new()
	info.id = 4000 + ring
	info.ring = ring
	info.founder = founder
	info.faction = founder
	return info


static func _pieces(goods: Dictionary) -> Dictionary:
	var out := {}
	for key: String in goods:
		if Items.is_item(key):
			out[key] = goods[key]
	return out


static func _count(goods: Dictionary, tier: int) -> int:
	var n := 0
	for key: String in _pieces(goods):
		if Items.parse(key)["tier"] == tier:
			n += int(goods[key] as float)
	return n


func _test_drop_table() -> void:
	for row: Array in [["fighter", 1, 0.30 * 0.50], ["frigate", 1, 0.65 * 0.65], ["fighter", 3, 0.45 * 0.50], ["fighter", 5, 0.65 * 0.65]]:
		var hits := 0
		var bad := ""
		for i in 4000:
			var got := Plunder.items_of(row[0] as String, _info(row[1] as int), i * 7919 + 3)
			hits += 0 if got.is_empty() else 1
			for key: String in got:
				var item := Items.parse(key)
				if item.is_empty() or item["tier"] == 0 or (item["tier"] as int) > Items.max_drop_tier(row[1] as int) \
						or not Items.available(key, "pirates", row[1] as int, "drop"):
					bad = key
		_check("%s in ring %d: chance without grey %.3f" % [row[0], row[1], row[2]], absf(hits / 4000.0 - (row[2] as float)) < 0.02, str(hits / 4000.0))
		_check("%s in ring %d: only what the region drops there" % [row[0], row[1]], bad == "", bad)
	var two := 0
	for i in 200:
		var got := Plunder.items_of("capital", _info(5), i)
		var n := 0.0
		for v: float in got.values():
			n += v
		two += 1 if n == 2.0 else 0
	_check("a capital always leaves one and one more", two == 200, str(two))
	_check("the same seed, the same drop", Plunder.items_of("capital", _info(5), 9) == Plunder.items_of("capital", _info(5), 9))


func _test_hoard() -> void:
	var state := _main.state
	var bad := ""
	var purple := 0
	var relic := 0
	var large_deep := 0
	var deep := 0
	for ring: int in [1, 2, 3, 4, 5, 6]:
		for size in 2:
			for k in 200:
				var e := {"id": "h%d_%d_%d" % [ring, size, k], "kind": NpcStation.Kind.NEST, "size": size}
				var h := Plunder.hoard(state, _info(ring), e)
				var n := _count(h, 2) + _count(h, 3) + _count(h, 4)
				if n != ceili(ring / 2.0) or _count(h, 0) + _count(h, 1) != 0:
					bad = "%d items in ring %d: %s" % [n, ring, h]
				var p := _count(h, 4)
				if _count(h, 3) != (1 if ring >= 3 else 0):
					bad = "red in ring %d: %s" % [ring, h]
				if p > 0 and (ring < 5 or size == 0):
					bad = "purple in ring %d size %d" % [ring, size]
				if (h.get(Economy.PIRATE_TECH, 0.0) as float) != ring * 2.0:
					bad = "pirate tech in ring %d: %s" % [ring, h]
				if h.has(Economy.RELIC_CORE) and ring < 5:
					bad = "relic core in ring %d" % ring
				if ring >= 5:
					deep += 1
					relic += 1 if h.has(Economy.RELIC_CORE) else 0
					large_deep += size
					purple += p
	_check("a hoard: one item per two rings, yellow floor, one red from ring 3, pirate tech", bad == "", bad)
	_check("purple in a quarter of the large deep nests", absf(float(purple) / large_deep - 0.25) < 0.06, "%d of %d" % [purple, large_deep])
	_check("a relic core in about 15 % of the deep hoards", absf(float(relic) / deep - 0.15) < 0.04, "%d of %d" % [relic, deep])
	var e1 := {"id": "s9_0", "kind": NpcStation.Kind.NEST, "size": 1}
	var fresh := GameState.from_dict(JSON.parse_string(JSON.stringify(state.to_dict())) as Dictionary)
	var h1 := Plunder.hoard(state, _info(5), e1)
	_check("the same after a reload", h1 == Plunder.hoard(fresh, _info(5), e1))
	var owner := _info(5)
	owner.faction = "lumen"
	_check("a new owner of the system does not change it", h1 == Plunder.hoard(state, owner, e1))
	var sum := {}
	for c in Plunder.split(h1):
		for key: String in c:
			sum[key] = (sum.get(key, 0.0) as float) + (c[key] as float)
	_check("the crates carry every part", sum == h1, "%s %s" % [sum, h1])
	var line := Plunder.hoard_line({Economy.ALLOY: 1.0, "cannon_m:3:long": 1.0, "laser_s:2:long": 1.0})
	_check("the line names the best item", line.begins_with("Hoard: about ") and line.ends_with(" Cr, Red Cannon M"), line)
	_check("worth counts parts", Plunder.worth({"cannon_m:3:long": 2.0}) == 2.0 * Items.value_cr("cannon_m:3:long"))


func _pirate(at: Vector3, cls := "capital") -> Ship:
	var s := Fleet.spawn(_main.system, Fleet.blueprint(cls, "pirates", 3), Teams.PIRATES, "pirates", Transform3D(Basis.IDENTITY, at))
	s.freeze = true
	return s


func _crates() -> Array[LootContainer]:
	var out: Array[LootContainer] = []
	for n in get_nodes_in_group("loot"):
		if not n.is_queued_for_deletion():
			out.append(n as LootContainer)
	return out


func _clear_crates() -> void:
	for c in _crates():
		c.free()


## Kills one pirate in slot `slot` as the player and returns the parts in its crate.
func _shoot(slot: int) -> Dictionary:
	var s := _pirate(Vector3(3000, 500, 3000))
	s.set_meta(Plunder.SLOT, slot)
	s.last_hit_by = _main.player
	var c := Plunder.on_ship_died(_main, s, s.global_position)
	var got := {} if c == null else _pieces(c.goods)
	_clear_crates()
	s.free()
	return got


func _test_pirates() -> void:
	var before := _main.state.destroyed_npc.duplicate()
	var a := _shoot(1)
	_check("a shot capital leaves parts", not a.is_empty(), str(a))
	var others: Array[Dictionary] = []
	for i in 5:
		others.append(_shoot(1))
	_check("the next one of the slot rolls anew", others.any(func(d: Dictionary) -> bool: return d != a), str(others))
	_main.state.destroyed_npc = before.duplicate()
	_check("a reload does not reroll", _shoot(1) == a)
	_main.state.destroyed_npc = before.duplicate()
	var rolls: Array[Dictionary] = []
	for slot in 5:
		rolls.append(_shoot(10 + slot))
	_check("each pirate has its own roll", rolls.any(func(d: Dictionary) -> bool: return d != rolls[0]), str(rolls))
	_main.state.creative = true
	_check("no parts in creative", _shoot(20).is_empty())
	_main.state.creative = false
	# slots are numbered before a dead ship leaves the list
	_main.system.remove_meta(Plunder.SLOT_NEXT)
	var x := _pirate(Vector3(3200, 500, 3000), "frigate")
	var y := _pirate(Vector3(3400, 500, 3000), "frigate")
	_main.system._pirates.append(x)
	_main.system._pirates.append(y)
	var sx := Plunder._slot_of(_main, x)
	var sy := Plunder._slot_of(_main, y)
	x.free()
	_check("a pirate keeps its number when one before it is gone", sx != sy and Plunder._slot_of(_main, y) == sy, "%s %s" % [sx, sy])
	y.free()
	await physics_frame


func _test_crate() -> void:
	var p := _main.player
	var at := p.global_position
	var red := LootContainer.drop_many(_main.system, at + Vector3(500, 0, 0), {"cannon_m:3:long": 1.0})
	var green := LootContainer.drop_many(_main.system, at + Vector3(500, 0, 0), {"cannon_m:1:long": 1.0})
	_check("a crate with a red item lives three times as long", is_equal_approx(red.life_left, LootContainer.LIFETIME_S * 3.0)
		and is_equal_approx(green.life_left, LootContainer.LIFETIME_S), "%s %s" % [red.life_left, green.life_left])
	_clear_crates()
	p.goods.clear()
	var cap := p.cargo_cap
	p.cargo_cap = Items.volume("cannon_m:3:long") - 1.0
	_said.clear()
	var c := LootContainer.drop_many(_main.system, at, {"cannon_m:3:long": 1.0})
	await _frames(60)
	_check("an item that does not fit stays in the crate", is_instance_valid(c) and (c.goods.get("cannon_m:3:long", 0.0) as float) == 1.0
		and not p.goods.has("cannon_m:3:long"), str(p.goods))
	_check("with the message of a full hold", _said == (["Hold full: Red Cannon M, long stays in the crate."] as Array[String]), str(_said))
	p.cargo_cap = 500.0
	_said.clear()
	await _frames(60)
	_check("it is picked up once there is room", (p.goods.get("cannon_m:3:long", 0.0) as float) == 1.0 and not is_instance_valid(c), str(p.goods))
	_check("the notice names it with its tier", _said == (["Picked up: Red Cannon M, long"] as Array[String]), str(_said))
	p.goods.clear()
	_said.clear()
	LootContainer.drop_many(_main.system, at, {Economy.PIRATE_TECH: 4.0})
	await _frames(60)
	_check("materials are picked up too", (p.goods.get(Economy.PIRATE_TECH, 0.0) as float) == 4.0
		and _said == (["Picked up: 4 x Pirate tech"] as Array[String]), "%s %s" % [p.goods, _said])
	p.goods.clear()
	_said.clear()
	p.cargo_cap = Items.volume("cannon_m:3:long") + 5.0
	c = LootContainer.drop_many(_main.system, at, {"iron": 40.0, "cannon_m:3:long": 1.0})
	await _frames(60)
	_check("the part goes aboard before the goods", (p.goods.get("cannon_m:3:long", 0.0) as float) == 1.0
		and is_instance_valid(c) and is_equal_approx(c.total(), 35.0), "%s %s" % [p.goods, _said])
	p.goods.clear()
	p.cargo_cap = cap
	_clear_crates()


func _test_nest_panel() -> void:
	var gs := GameState.new_game(1)
	var info: SystemInfo = null
	for s in gs.galaxy.systems:
		if s.type == SystemInfo.Type.PIRATE_NEST and s.ring >= 3:
			info = s
			break
	await _boot(gs, info.id)
	await _frames(30)
	var nest: NpcStation = null
	for st in _main.system.npc_stations():
		if st.kind == NpcStation.Kind.NEST:
			nest = st
	_check("a nest is there", nest != null)
	if nest == null:
		return
	_check("no line while nothing is picked", _main.hud.site_lines().is_empty())
	_main.nav.set_node(MapMath.K_STATION, nest.station_id, nest, "Nest", info.id)
	var lines := _main.hud.site_lines()
	var want := Plunder.hoard_line(Plunder.hoard(_main.state, info, nest.entry))
	_check("the picked nest shows its hoard", lines.size() == 2 and lines[1] == want, str(lines))
	_main.nav.clear()


func _test_own_wreck() -> void:
	var p := _main.player
	var cell := Vector3i(-1, -1, -1)
	for i in p.grid.cells.size():
		if p.grid.cells[i] != 0 and Modules.is_anchor(p.grid.cells[i]):
			cell = p.grid.coords(i)
			break
	p.grid.items[cell] = "cannon_m:3:long"
	var w := Wreck.from_ship(p, 600.0, _main.system)
	var sv := Salvage.attach(w)
	_check("his wreck carries no items", sv.hoard.is_empty() and sv._mount.is_empty())
	var cap := p.cargo_cap
	p.cargo_cap = 1e6
	p.goods.clear()
	sv.cut(p, w, w.global_position, Vector3.UP, 500.0, 1e9)
	_check("cutting his own wreck gives goods only", not p.goods.is_empty() and _pieces(p.goods).is_empty(), str(p.goods))
	p.goods.clear()
	p.cargo_cap = cap
	p.grid.items.erase(cell)
	w.free()
	await physics_frame


static func _hulk_entry(gs: GameState, info: SystemInfo) -> Dictionary:
	for e in SystemContent.describe(info, gs.galaxy).stations:
		if (e.get("section", "") as String).begins_with(Salvage.HULK_PREFIX):
			return e
	return {}


## Cuts a slice of the hulk off.
func _slice(hulk: NpcStation) -> void:
	var sv := Salvage.of(hulk)
	sv.cut(_main.player, hulk, hulk.cell_world(sv.nearest_cell(hulk, _main.player.global_position)), Vector3.UP, 4.0, 1e9)


func _test_hulk() -> void:
	var gs := GameState.new_game(1)
	var info: SystemInfo = null
	var entry := {}
	for s in gs.galaxy.systems:
		var e := _hulk_entry(gs, s)
		if not e.is_empty():
			info = s
			entry = e
			break
	var id := entry["id"] as String
	var plans := 0
	var bad := ""
	for i in 500:
		var m := Salvage.mounted_of(gs.galaxy.seed, 4, "hulk%d" % i, "shipwrights")
		var item := Items.parse(m["item"] as String)
		if (item["tier"] as int) < 2 or (item["tier"] as int) > 3 or not Items.available(m["item"] as String, "shipwrights", 4, "wreck"):
			bad = m["item"] as String
		if m["plan"] != "":
			plans += 1
			if Items.parse(m["plan"] as String)["tier"] != item["tier"]:
				bad = "plan " + (m["plan"] as String)
	_check("a hulk carries a yellow or red part of its maker", bad == "", bad)
	_check("and in one of five a plan of that tier", absf(plans / 500.0 - 0.2) < 0.05, str(plans))
	var mount := Salvage.mounted_of(gs.galaxy.seed, info.ring, id, entry["faction"] as String)
	var part := mount["item"] as String
	gs.destroyed_npc["salvage_seen:%s" % id] = 1.0
	await _boot(gs, info.id)
	await _frames(30)
	var hulk := _main.npc_station_by_id(id)
	var sv := Salvage.of(hulk)
	_check("the hulk is there", sv != null)
	if sv == null:
		return
	_main.player.invulnerable = true
	_main.player.cargo_cap = 1e6
	_main.player.goods.clear()
	_main.nav.set_node(MapMath.K_STATION, id, hulk, "Old hulk", info.id)
	var lines := _main.hud.site_lines()
	_check("its line does not say what is on it", lines.size() == 2 and lines[1] == "Something is still mounted", str(lines))
	var plan := "laser_m:2:long"
	sv._mount = {"item": part, "plan": plan}
	_said.clear()
	var early := false
	var guard := 0
	while sv._cut * 2 <= sv._total and guard < 2000:
		guard += 1
		early = early or _main.player.goods.has(part) or _main.state.item_plans.has(plan)
		_slice(hulk)
	_check("nothing comes off before it is half stripped", not early)
	_check("then the part is in the hold", (_main.player.goods.get(part, 0.0) as float) == 1.0, str(_main.player.goods))
	_check("and the plan is his at once", _main.state.item_plans.has(plan) and _said.has("Plan recovered: %s" % Items.title(plan)), str(_said))
	await _frames(40)
	_check("the line is gone with the part", _main.hud.site_lines().is_empty(), str(_main.hud.site_lines()))
	var saved := GameState.from_dict(_main.state.to_dict())
	await _boot(saved, info.id)
	await _frames(30)
	hulk = _main.npc_station_by_id(id)
	sv = Salvage.of(hulk)
	_check("a reload gives neither a second time", sv != null and not sv.hoard.has(Salvage.mounted_of(saved.galaxy.seed, info.ring,
		id, entry["faction"] as String)["item"]) , str(sv.hoard if sv != null else {}))
	_main.player.invulnerable = true
	_main.player.cargo_cap = 1e6
	_main.player.goods.clear()
	# a plan he has: pirate tech instead
	sv._mount = {"item": "", "plan": plan}
	saved.destroyed_npc.erase("salvage_plan:%s" % id)
	_slice(hulk)
	_check("a plan he has becomes 3 pirate tech", (_main.player.goods.get(Economy.PIRATE_TECH, 0.0) as float) == 3.0
		and saved.item_plans.size() == 1, str(_main.player.goods))
	# a part no hold has room for waits on the hulk, and drifts free when nothing is left to cut
	saved.destroyed_npc.erase("salvage_hoard:%s:%s" % [id, part])
	sv.hoard.clear()
	sv._mount = {"item": part, "plan": ""}
	_main.player.goods.clear()
	_main.player.cargo_cap = 2.0
	_slice(hulk)
	_check("a part without room stays on the hulk", (sv.hoard.get(part, 0.0) as float) == 1.0 and not _main.player.goods.has(part), str(sv.hoard))
	_main.player.goods.clear()
	_clear_crates()
	sv.cut(_main.player, hulk, hulk.global_position, Vector3.UP, 2000.0, 1e9)
	var left := 0.0
	for c in _crates():
		left += c.goods.get(part, 0.0) as float
	_check("with nothing left it drifts free in a crate", left == 1.0 and not sv.hoard.has(part) and not _main.player.goods.has(part),
		"%s %s %d" % [sv.hoard, left, hulk.grid.count])
