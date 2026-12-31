extends SceneTree
## Nests worth finding (docs/plan-sandbox-7-plunder.md): the four kinds of pirate nests, what each holds and looks like,
## and the captured hull of a breakers' yard with its claim.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_nest_kinds.gd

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
	StartScreen.shown = true
	Main.boot_state = GameState.new_game(1)
	SaveGame.dir_override = OS.get_user_data_dir().path_join("nest_kinds_saves")
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	for i in 4:
		await physics_frame
	_test_kinds()
	_test_looks()
	_test_hoards()
	_test_hulls()
	await _test_yard()
	print("failed: ", _failed)
	await MpBoot.free_main(_main)
	SaveGame.dir_override = ""
	quit(1 if _failed > 0 else 0)


static func _nest_entry(d: SystemDef) -> Dictionary:
	for e in d.stations:
		if (e["kind"] as int) == NpcStation.Kind.NEST:
			return e
	return {}


## The first nest system of this galaxy whose nest is of `kind`.
func _find(kind: int, ring_min := 2) -> SystemInfo:
	for s in _main.state.galaxy.systems:
		if s.type != SystemInfo.Type.PIRATE_NEST or s.ring < ring_min:
			continue
		var e := _nest_entry(SystemContent.describe(s, _main.state.galaxy))
		if not e.is_empty() and NestKinds.of_entry(e) == kind:
			return s
	return null


func _test_kinds() -> void:
	var count: Array[int] = [0, 0, 0, 0]
	var near_home := 0
	var same := true
	for k in 2000:
		var seed_value := Galaxy.mix(k, 77)
		var kind := NestKinds.of(seed_value, 3)
		count[kind] += 1
		same = same and kind == NestKinds.of(seed_value, 3)
		near_home += NestKinds.of(seed_value, 0) + NestKinds.of(seed_value, 1)
	var ok := true
	var want: Array[float] = [0.45, 0.2, 0.2, 0.15]
	for k in 4:
		ok = ok and absf(count[k] / 2000.0 - want[k]) < 0.03
	_check("shares of the kinds: den 45 %, depot 20 %, gun nest 20 %, yard 15 %", ok, str(count))
	_check("rings 0 and 1 have dens only", near_home == 0, str(near_home))
	_check("the same seed, the same kind", same)
	# as the systems of many galaxies carry it
	var seen: Array[int] = [0, 0, 0, 0]
	var carried := true
	var inner := true
	var total := 0
	var g := 1
	while total < 200 and g < 100:
		var galaxy := Galaxy.generate(g, Factions.all())
		for s in galaxy.systems:
			if s.type != SystemInfo.Type.PIRATE_NEST:
				continue
			var e := _nest_entry(SystemContent.describe(s, galaxy))
			if e.is_empty():
				continue
			carried = carried and e.has("nest") and (e["nest"] as int) == NestKinds.of(e["seed"] as int, s.ring)
			if s.ring < 2:
				inner = inner and (e["nest"] as int) == NestKinds.Kind.DEN
			else:
				seen[e["nest"] as int] += 1
				total += 1
		g += 1
	_check("every nest entry carries its kind, by its own seed", carried)
	_check("dens only near home", inner)
	_check("200 nests from ring 2 on hold every kind", total >= 200 and seen[0] > seen[1] and (seen.min() as int) > 10, "%s of %d" % [seen, total])
	var deep := _find(NestKinds.Kind.DEPOT)
	_check("seed 1 has a depot", deep != null)
	if deep == null:
		return
	_main.state.shared = {"world": "x"}
	var sp := SystemSpace.new()
	sp.main = _main
	sp.plan_build(SystemContent.describe(deep, _main.state.galaxy))
	var kind_in_world := NestKinds.of_entry(_nest_entry(sp.def))
	sp.abort()
	sp.free()
	_main.state.shared = {}
	_check("in the lasting world every nest is a den", kind_in_world == NestKinds.Kind.DEN, str(kind_in_world))


func _test_looks() -> void:
	var plain := StationComposer.compose(NpcStation.Kind.NEST, "pirates", 4242, 0)
	var den := StationComposer.compose(NpcStation.Kind.NEST, "pirates", 4242, 0, NestKinds.Kind.DEN)
	_check("a den is the nest as it was", plain.cells == den.cells and plain.paint == den.paint)
	for kind: int in [NestKinds.Kind.DEPOT, NestKinds.Kind.GUNS, NestKinds.Kind.YARD]:
		for size in 2:
			var bad := ""
			for s in range(1, 9):
				var g := StationComposer.compose(NpcStation.Kind.NEST, "pirates", s * 104729, size, kind)
				var turrets := Modules.anchors(g, Blocks.TURRET).size()
				var guns_ok := turrets >= 4
				if kind == NestKinds.Kind.DEPOT:
					guns_ok = turrets == ([4, 10] as Array[int])[size]   # half a den's, by its mean
				elif kind == NestKinds.Kind.GUNS:
					guns_ok = turrets == ([13, 30] as Array[int])[size]   # one and a half times
				if g.count < StationComposer.MIN_CELLS[size] or g.count > StationComposer.MAX_CELLS[size]:
					bad += " seed %d: %d cells" % [s, g.count]
				if g.count_of(Blocks.CORE) != 1 or _pieces(g) != 1 or not guns_ok:
					bad += " seed %d: core %d, %d pieces, %d turrets" % [s, g.count_of(Blocks.CORE), _pieces(g), turrets]
			_check("%s size %d: one core, one piece, within the cell budget, its guns" % [NestKinds.NAMES[kind], size], bad == "", bad)


static func _pieces(g: VoxelGrid) -> int:
	var solid := PackedInt32Array()
	for i in g.cells.size():
		if g.cells[i] != 0:
			solid.append(i)
	return StationComposer._components(g, solid).size()


func _info(ring: int) -> SystemInfo:
	var info := SystemInfo.new()
	info.id = 4000 + ring
	info.ring = ring
	return info


static func _tiers(goods: Dictionary) -> Array[int]:
	var out: Array[int] = []
	for key: String in goods:
		var item := Items.parse(key)
		if not item.is_empty():
			for i in roundi(goods[key] as float):
				out.append(item["tier"] as int)
	out.sort()
	return out


## Worth of the goods of a load, without parts and kits.
static func _goods_worth(goods: Dictionary) -> float:
	var w := 0.0
	for key: String in goods:
		w += (goods[key] as float) * (Economy.BASE_PRICE.get(key, 0.0) as float)
	return w


func _test_hoards() -> void:
	var state := _main.state
	var depot_ok := true
	var crates_ok := true
	var guns_ok := true
	var yard_ok := true
	var bad_depot := ""
	var bad_crates := ""
	var bad_guns := ""
	for ring: int in [2, 3, 4, 5, 6]:
		var info := _info(ring)
		for size in 2:
			for k in 20:
				var e := {"id": "s%d_%d" % [ring, k], "kind": NpcStation.Kind.NEST, "size": size}
				var den := Plunder.hoard(state, info, e)
				e["nest"] = NestKinds.Kind.YARD
				yard_ok = yard_ok and Plunder.hoard(state, info, e) == den
				e["nest"] = NestKinds.Kind.DEPOT
				var depot := Plunder.hoard(state, info, e)
				var more := _goods_worth(depot) - _goods_worth(den)
				var changed := depot.keys().filter(func(key: String) -> bool: return depot[key] != den.get(key, 0.0))
				var units := (depot[changed[0]] as float) - (den.get(changed[0], 0.0) as float) if changed.size() == 1 else 0.0
				var want := _goods_worth(den)
				if changed.size() != 1 or units < 100.0 or units > 240.0 or absf(more - want) > 0.15 * want:
					depot_ok = false
					bad_depot = "ring %d size %d: %s more, %.0f of %.0f, %.0f units" % [ring, size, changed, more, want, units]
					continue
				var crates := Plunder.crates_of(state, info, e)
				var plain_crates := Plunder.split(den)
				var sum := {}
				for c in crates:
					var n := 0.0
					for item: String in c:
						n += 0.0 if Plunder.is_piece(item) else (c[item] as float)
						sum[item] = (sum.get(item, 0.0) as float) + (c[item] as float)
					if n > 125.0:
						crates_ok = false
						bad_crates = "crate %s" % [c]
				var more_two: Array = crates.slice(-2)
				if sum != depot or crates.size() != plain_crates.size() + 2 or crates.size() > 8 \
						or (more_two[0] as Dictionary).keys() != changed or (more_two[1] as Dictionary).keys() != changed:
					crates_ok = false
					bad_crates = "%d crates against %d: %s" % [crates.size(), plain_crates.size(), crates]
				e["nest"] = NestKinds.Kind.GUNS
				var guns := Plunder.hoard(state, info, e)
				var a := _tiers(den)
				var b := _tiers(guns)
				var cap := Items.max_drop_tier(ring)
				var sum_a := 0
				var sum_b := 0
				for t in a:
					sum_a += mini(t + 1, maxi(cap, t))
				for t in b:
					sum_b += t
				if a.size() != b.size() or sum_b != sum_a or (not b.is_empty() and b[-1] > maxi(cap, a[-1])):
					guns_ok = false
					bad_guns = "ring %d: %s against %s, cap %d" % [ring, b, a, cap]
				for key: String in den:
					if not Plunder.is_piece(key) and den[key] != guns.get(key, 0.0):
						guns_ok = false
						bad_guns = "goods moved: %s" % key
	_check("a yard's hoard is a den's", yard_ok)
	_check("a depot holds about twice the hoard, two crates of one good more", depot_ok, bad_depot)
	_check("its crates hold it all: a den's and two of the one good, about 120 units each", crates_ok, bad_crates)
	_check("a gun nest's parts are one tier higher, never above the ring's cap", guns_ok, bad_guns)


func _test_hulls() -> void:
	var state := _main.state
	var right := true
	var same := true
	var seen := {}
	for ring in 7:
		var allowed: Array[String] = ["fighter", "corvette", "miner"]
		if ring >= 5:
			allowed = ["frigate", "freighter", "cruiser"]
		elif ring >= 3:
			allowed = ["frigate", "freighter"]
		for k in 60:
			var e := {"id": "s%d_0" % k, "kind": NpcStation.Kind.NEST, "size": 0}
			var spec := NestKinds.hull_of(state, e, ring)
			right = right and allowed.has(spec["class"] as String)
			same = same and spec == NestKinds.hull_of(state, e, ring)
			seen[spec["class"]] = true
	_check("class of the captured hull by ring", right and seen.size() == 6, str(seen.keys()))
	_check("the same hull for the same life of the nest", same)
	var one := {"id": "s9_0", "kind": NpcStation.Kind.NEST, "size": 0}
	var first := NestKinds.hull_of(state, one, 3)
	state.destroyed_npc["s9_0"] = 5000.0
	_check("another one after a respawn", (NestKinds.hull_of(state, one, 3)["seed"] as int) != (first["seed"] as int))
	state.destroyed_npc.erase("s9_0")
	var bad := ""
	var lo := 1.0
	var hi := 0.0
	for cls: String in ["fighter", "corvette", "miner", "frigate", "freighter", "cruiser"]:
		var faction := "salvagers" if cls in ["fighter", "corvette", "miner"] else ("cranefolk" if cls == "freighter" else "shipwrights")
		for k in 3:
			var rec := HullMarket.captured({"station": "t%s%d" % [cls, k], "class": cls, "faction": faction, "seed": 100 + k}, true)
			var share := float((rec["grid"] as VoxelGrid).count) / float((rec["design"] as VoxelGrid).count)
			lo = minf(lo, share)
			hi = maxf(hi, share)
			if share < 0.4 or share > 0.6 or (rec["grid"] as VoxelGrid).first_of(Blocks.CORE) < 0:
				bad += " %s %d: %.2f" % [cls, k, share]
	_check("40 to 60 % of the hull is left, with its core", bad == "", bad + " (%.2f..%.2f)" % [lo, hi])


## Builds and enters a system as the current one (no jump), as test_plunder does.
func _enter(info: SystemInfo) -> SystemSpace:
	var sp := SystemSpace.new()
	sp.main = _main
	sp.plan_build(SystemContent.describe(info, _main.state.galaxy))
	while not sp.step(INF, true):
		pass
	_main.add_child(sp)
	_main.system = sp
	_main.state.current_system = info.id
	return sp


func _hulls(sp: Node) -> Array[AdriftHull]:
	var out: Array[AdriftHull] = []
	for n in get_nodes_in_group(AdriftHull.GROUP):
		if sp.is_ancestor_of(n) and not n.is_queued_for_deletion():
			out.append(n as AdriftHull)
	return out


func _claim() -> CmdResult:
	return Commands.of(_main).submit("local", "claim_hull", {}, "ui")


## His ship `dist` m from the hull, at its speed plus `speed`.
func _place(hull: AdriftHull, dist: float, speed := 0.0) -> void:
	var p := _main.player
	p.global_position = hull.com_world() + Vector3(0, dist, 0)
	p.linear_velocity = hull.drift + Vector3(speed, 0, 0)
	p.reset_physics_interpolation()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _test_yard() -> void:
	var info := _find(NestKinds.Kind.YARD, 3)
	_check("seed 1 has a yard in the outer rings", info != null)
	if info == null:
		return
	var state := _main.state
	var sp := _enter(info)
	var nest: NpcStation = null
	for st in sp.npc_stations():
		if st.kind == NpcStation.Kind.NEST:
			nest = st
	var hulls := _hulls(sp)
	_check("a hull hangs in the yard", nest != null and hulls.size() == 1)
	if nest == null or hulls.size() != 1:
		return
	var hull := hulls[0]
	hull.settle()
	await _frames(2)
	var at := hull.global_position
	_check("it is moored: no marker, no claim", hull.moored and hull.marker_text() == "" and hull.grid != null)
	_check("it does not hang inside the nest", hull.com_world().distance_to(nest.global_position) > 30.0)
	_main.player.reparent(sp)
	_main.player.freeze = true
	_main.docked_at = ""
	_place(hull, 30.0)
	state.credits = 100000
	var r := _claim()
	_check("no claim while the yard stands", not r.ok, r.reason)
	for ship in sp.pirates():
		ship.free()
	for i in nest.grid.cells.size():
		if nest.grid.cells[i] == Blocks.CORE:
			nest.grid.set_index(i, 0)
	var said: Array[String] = []
	var hear := func(text: String, _level: int, _kind: String) -> void: said.append(text)
	_main.events.notify.connect(hear)
	nest._on_voxels_changed()
	await _frames(2)
	_main.events.notify.disconnect(hear)
	_check("the message names the yard and the hull", said.any(func(t: String) -> bool:
		return t.begins_with("Breakers' yard destroyed: +") and t.ends_with("Its hull is adrift for 30 minutes.")), str(said))
	_check("the nest is down for the simulation too", state.sim != null
		and is_equal_approx(state.sim.timer("nest_down").get(info.id, 0.0) as float, state.destroyed_npc[nest.station_id] as float),
		str(state.sim.timer("nest_down")))
	_check("the hull drifts free for 30 minutes", not hull.moored and absf(hull.until - state.world_time - AdriftHull.LIFE_S) < 1.0)
	await _frames(60)
	_check("it moves off its mooring", hull.global_position.distance_to(at) > 0.3 and hull.global_position.distance_to(at) < 3.0,
		str(hull.global_position.distance_to(at)))
	var name := hull.marker_text()
	var pct := roundi(100.0 * hull.share())
	var cls := ShipClasses.get_def(hull.spec["class"] as String).display_name.to_lower()
	_check("its marker says what and how much is left", name == "Adrift: %s, %d %% left" % [cls, pct] and pct >= 40 and pct <= 60, name)
	nest.visible = false

	# --- refusals --------------------------------------------------------------------------------
	_place(hull, AdriftHull.CLAIM_M + 15.0)
	r = _claim()
	_check("too far", not r.ok and r.reason.contains("60 m"), r.reason)
	_place(hull, 30.0, AdriftHull.CLAIM_SPEED + 2.0)
	r = _claim()
	_check("too fast", not r.ok and r.reason.contains("5 m/s"), r.reason)
	_place(hull, 30.0)
	var fee := Hangar.tow_quote(state, info.id, state.galaxy.home_id)
	_check("the tow costs what bringing a ship costs", (fee.get("cr", 0) as int) == state.price((fee["gates"] as int) * Hangar.BRING_CR_PER_GATE)
		and (fee["cr"] as int) > 0, str(fee))
	state.credits = (fee["cr"] as int) - 1
	r = _claim()
	_check("too small a purse, with the reason", not r.ok and r.reason.contains("Towing"), r.reason)
	_check("nothing half done", state.credits == (fee["cr"] as int) - 1 and state.hangar.is_empty() and is_instance_valid(hull))
	state.credits = 100000
	var snap := _main.save._ship_snapshot(_main.player)
	while state.hangar.size() < Hangar.MAX_SHIPS:
		Hangar.store(state, snap, "Filler %d" % state.hangar.size(), state.galaxy.home_id, "home", 0, {}, {"class": "fighter"})
	r = _claim()
	_check("list full", not r.ok and r.reason.contains("full") and state.credits == 100000, r.reason)
	state.hangar.clear()
	state.shared = {"world": "x"}
	r = _claim()
	state.shared = {}
	_check("not in the lasting world", not r.ok and r.reason.contains("lasting world"), r.reason)

	# --- kept over a save and a trip away ---------------------------------------------------------
	var was := hull.global_position
	var until := hull.until
	var spec := hull.spec.duplicate()
	Plunder.keep_crates(state, info.id, sp)
	var again := GameState.from_dict(JSON.parse_string(JSON.stringify(state.to_dict())) as Dictionary)
	for c in get_nodes_in_group("loot"):
		c.free()
	hull.free()
	again.world_time += 100.0
	Plunder.put_back_crates(again, info.id, sp)
	hulls = _hulls(sp)
	_check("the hull is back where it was after a save", hulls.size() == 1 and hulls[0].global_position.distance_to(was) < 1.0
		and not hulls[0].moored and absf(hulls[0].until - until) < 0.1, str(hulls.size()))
	if hulls.size() != 1:
		return
	hull = hulls[0]
	hull.settle()
	_check("the same hull", hull.spec == spec and roundi(100.0 * hull.share()) == pct, "%s %s" % [hull.spec, spec])
	Plunder.put_back_crates(again, info.id, sp)
	_check("and only once", _hulls(sp).size() == 1)
	var late := GameState.from_dict(JSON.parse_string(JSON.stringify(state.to_dict())) as Dictionary)
	late.world_time = until + 1.0
	hull.visible = false
	Plunder.put_back_crates(late, info.id, sp)
	_check("gone when its time has run out while he was away", _hulls(sp).size() == 1)
	state.crates.clear()

	# --- the claim, by holding the dock key -------------------------------------------------------
	await _frames(2)
	_place(hull, 30.0)
	Input.action_press("station_menu")
	await _frames(60)
	_check("one second is not enough", is_instance_valid(hull) and state.hangar.is_empty() and hull.hold_share() > 0.4,
		str(hull.hold_share() if is_instance_valid(hull) else -1.0))
	await _frames(80)
	Input.action_release("station_menu")
	_check("two seconds of the dock key claim it", state.hangar.size() == 1 and _hulls(sp).is_empty(), str(state.hangar.size()))
	if state.hangar.size() != 1:
		return
	var e := state.hangar[0]
	_check("towed home for the fee", (e["state"] as String) == Hangar.TRANSIT and (e["station"] as String) == "home" and (e["system"] as int) == state.galaxy.home_id
		and (e["arrives"] as float) > state.world_time and state.credits == 100000 - (fee["cr"] as int), str([e["state"], e["station"], state.credits]))
	var debt := e["debt"] as Dictionary
	var sheet := e["sheet"] as Dictionary
	var rec := HullMarket.captured(spec, true)
	_check("with its damage and the debt of a used hull", not debt.is_empty() and (sheet["blocks"] as int) == (rec["grid"] as VoxelGrid).count
		and (sheet["blocks_full"] as int) == (rec["design"] as VoxelGrid).count, str([debt.size(), sheet.get("blocks"), sheet.get("blocks_full")]))
	r = _claim()
	_check("claimed once only", not r.ok and state.hangar.size() == 1)
	Plunder.keep_crates(state, info.id, sp)
	var rows := state.crates.get(str(info.id), []) as Array
	_check("off the record", rows.filter(func(row: Dictionary) -> bool: return row.has("hull")).is_empty(), str(rows))

	# --- its time runs out before his eyes --------------------------------------------------------
	var other := AdriftHull.spawn(sp, _main, spec, Transform3D(Basis.IDENTITY, was))
	other.cast_off(state.world_time + 0.5)
	await _frames(60)
	_check("after 30 minutes it is gone", not is_instance_valid(other) or other.is_queued_for_deletion())
