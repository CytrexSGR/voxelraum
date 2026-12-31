extends SceneTree
## Faction simulation S0 (docs/plan-faction-sim.md): data model, determinism, JSON shape, founder rule, class power,
## station defence table, contacts, teams, RaidSim stubs, traffic death event.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --path . --script tests/test_sim_data.gd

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
	_run()


func _run() -> void:
	await process_frame
	_test_faction_files()
	_test_fresh_and_roundtrip()
	_test_filled_roundtrip()
	_test_no_sim_in_save()
	_test_founder()
	_test_class_power()
	_test_station_defence()
	_test_contacts()
	_test_teams()
	_test_raid_stubs()
	await _test_traffic_death()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- data ---------------------------------------------------------------------------------

func _test_faction_files() -> void:
	var ids: Array[String] = []
	for f in Factions.all():
		ids.append(f.id)
	var ok := true
	var why := ""
	for f in Factions.all():
		if not ["territorial", "scattered", "raider"].has(f.sim_role):
			ok = false
			why += " %s role %s;" % [f.id, f.sim_role]
		for c: Variant in f.start_fleet:
			if ShipClasses.get_def(str(c)) == null:
				ok = false
				why += " %s start class %s;" % [f.id, str(c)]
		for c in f.attack_classes:
			var d := ShipClasses.get_def(c)
			if d == null or not d.military or not f.ship_classes.has(c):
				ok = false
				why += " %s attack class %s;" % [f.id, c]
		for k: Variant in f.relations:
			if not ids.has(str(k)):
				ok = false
				why += " %s relation to %s;" % [f.id, str(k)]
	_check("faction files carry valid sim rows", ok, why)
	var def := func(a: String, b: String) -> int:
		return ((Factions.get_def(a) as FactionDef).relations.get(b, 0) as int)
	var want := {["cranefolk", "salvagers"]: -40, ["salvagers", "shipwrights"]: -25, ["cranefolk", "shipwrights"]: 30,
		["lumen", "shipwrights"]: 15, ["lumen", "cranefolk"]: 10, ["lumen", "salvagers"]: 10}
	var g := Galaxy.generate(1, Factions.all())
	var sim := FactionSim.fresh(g, Factions.all())
	var sym := true
	var why2 := ""
	for k: Array in want:
		var v := sim.relation(k[0] as String, k[1] as String)
		if v != (want[k] as int) or sim.relation(k[1] as String, k[0] as String) != v:
			sym = false
			why2 += " %s|%s %d want %d;" % [k[0], k[1], v, want[k]]
	for f: String in ["shipwrights", "cranefolk", "salvagers", "lumen"]:
		if sim.relation("pirates", f) != -100 or not sim.at_war("pirates", f):
			sym = false
			why2 += " pirates|%s;" % f
	_check("start relations per decision 1, symmetric, pirates -100 and at war", sym, why2)
	_check("def relations helper readable", def.call("lumen", "cranefolk") is int)


func _test_fresh_and_roundtrip() -> void:
	var g1 := Galaxy.generate(1, Factions.all())
	var g2 := Galaxy.generate(2, Factions.all())
	var a := FactionSim.fresh(g1, Factions.all())
	var b := FactionSim.fresh(g1, Factions.all())
	var c := FactionSim.fresh(g2, Factions.all())
	_check("fresh is deterministic", a.fingerprint() == b.fingerprint())
	_check("fresh differs per seed", a.fingerprint() != c.fingerprint())
	_check("one record per system", a.records.size() == g1.systems.size())
	_check("home_next = raid_first_time + raid_warn_time",
		is_equal_approx(a.home_next, Tuning.g().raid_first_time + Tuning.g().raid_warn_time),
		str(a.home_next))
	var d := a.to_dict()
	var r := FactionSim.from_dict(d)
	r.bind(g1)
	_check("to_dict / from_dict keeps the fingerprint", r.fingerprint() == a.fingerprint(),
		"%d vs %d" % [r.fingerprint(), a.fingerprint()])
	var parsed: Variant = JSON.parse_string(JSON.stringify(d))
	var ok := parsed is Dictionary
	var j: FactionSim = null
	if ok:
		j = FactionSim.from_dict(parsed as Dictionary)
		j.bind(g1)
	_check("a JSON round trip keeps the fingerprint", ok and j.fingerprint() == a.fingerprint())
	var st := GameState.new_game(5)
	var gd := st.to_dict()
	var parsed2: Variant = JSON.parse_string(JSON.stringify(gd))
	_check("GameState with sim passes check_shape and round trips",
		parsed2 is Dictionary and GameState.check_shape(parsed2 as Dictionary) == ""
		and GameState.from_dict(parsed2 as Dictionary).sim.fingerprint() == st.sim.fingerprint())


func _test_filled_roundtrip() -> void:
	var g := Galaxy.generate(1, Factions.all())
	var a := FactionSim.fresh(g, Factions.all())
	a.stats = {"events": {SimEvent.Kind.BORDER_ATTACK: 3, SimEvent.Kind.EXPAND: 1}, "flips": 2,
		"per_faction": {"cranefolk": {"raids": 1, "attacks": 2, "won": 1}}}
	var e := SimEvent.new()
	e.id = 4
	e.kind = SimEvent.Kind.BORDER_ATTACK
	e.attacker = "cranefolk"
	e.defender = "salvagers"
	e.force = {"frigate": 2, "corvette": 3}
	e.battle = {"t": 12.5, "ships": {3: 1.5, 7: 0.5}}
	e.result = {"win": true, "losses": {2: 1}}
	a.events.append(e)
	var parsed: Variant = JSON.parse_string(JSON.stringify(a.to_dict()))
	var b := FactionSim.from_dict(parsed as Dictionary)
	b.bind(g)
	var ev: Dictionary = b.stats["events"] as Dictionary
	_check("filled stats keep int keys after JSON", ev.has(SimEvent.Kind.BORDER_ATTACK) and not ev.has("1"), str(ev))
	var be: SimEvent = b.events[0]
	_check("event battle/result keep int keys after JSON", (be.battle["ships"] as Dictionary).has(3)
		and (be.result["losses"] as Dictionary).has(2), str(be.battle) + str(be.result))
	_check("filled structures keep the fingerprint over JSON", a.fingerprint() == b.fingerprint())
	_check("per_faction string keys stay strings", (b.stats["per_faction"] as Dictionary).has("cranefolk"))


func _test_no_sim_in_save() -> void:
	var st := GameState.new_game(5)
	var gd: Dictionary = (JSON.parse_string(JSON.stringify(st.to_dict())) as Dictionary)
	gd.erase("sim")
	_check("a save without sim passes check_shape", GameState.check_shape(gd) == "", GameState.check_shape(gd))
	var back := GameState.from_dict(gd)
	_check("a save without sim gets a fresh sim", back.sim != null and back.sim.records.size() == back.galaxy.systems.size())


# --- founder rule -----------------------------------------------------------------------

func _test_founder() -> void:
	var g := Galaxy.generate(3, Factions.all())
	var all_default := true
	for s in g.systems:
		if s.founder != s.faction:
			all_default = false
	_check("generate sets founder = faction", all_default)
	var s0 := g.systems[0]
	var back := SystemInfo.from_dict(s0.to_dict())
	s0.founder = "lumen"
	var back2 := SystemInfo.from_dict(s0.to_dict())
	var legacy := s0.to_dict()
	legacy.erase("founder")
	var back3 := SystemInfo.from_dict(legacy)
	_check("founder round trips, default is faction", back.founder == back.faction and back2.founder == "lumen"
		and back3.founder == back3.faction)
	s0.founder = s0.faction
	var ok := true
	var why := ""
	var owners: Array[String] = ["shipwrights", "cranefolk", "salvagers", "lumen"]
	for sys in g.systems:
		if sys.faction == "" or sys.faction == "pirates":
			continue
		var base := SystemContent.describe(sys, g)
		var orig := sys.faction
		for o in owners:
			if o == orig:
				continue
			sys.faction = o
			var d := SystemContent.describe(sys, g)
			if not _same_layout(base, d):
				ok = false
				why += " sys %d %s->%s;" % [sys.id, orig, o]
			for p: Dictionary in (d.traffic.get("patrols", []) as Array):
				if (p["faction"] as String) == "" or ShipClasses.get_def(p["class"] as String) == null:
					ok = false
					why += " sys %d empty patrol;" % sys.id
			for st: Dictionary in d.stations:
				if (st["faction"] as String) != o and (st["faction"] as String) != "lumen" \
						and (st["kind"] as int) != NpcStation.Kind.WRECK and (st["kind"] as int) != NpcStation.Kind.NEST:
					ok = false
					why += " sys %d station faction %s;" % [sys.id, st["faction"]]
			break
		sys.faction = orig
		if why.length() > 300:
			break
	_check("describe layout is invariant under an owner change, patrols stay owned", ok, why)


func _same_layout(a: SystemDef, b: SystemDef) -> bool:
	if a.stations.size() != b.stations.size() or a.rocks.size() != b.rocks.size() or a.gates.size() != b.gates.size():
		return false
	for i in a.stations.size():
		var x := a.stations[i]
		var y := b.stations[i]
		if x["kind"] != y["kind"] or x["pos"] != y["pos"] or x["size"] != y["size"] or x["id"] != y["id"]:
			return false
	for k: String in ["freighters", "miners", "tugs"]:
		if a.traffic.get(k, 0) != b.traffic.get(k, 0):
			return false
	return (a.traffic.get("patrols", []) as Array).size() == (b.traffic.get("patrols", []) as Array).size()


# --- class power ------------------------------------------------------------------------

func _test_class_power() -> void:
	_check("raider power is 1.0", is_equal_approx(ClassPower.row("raider", "pirates")["power"] as float, 1.0))
	var ok := true
	var why := ""
	for f in Factions.builders():
		for c in f.ship_classes:
			var p := ClassPower.row(c, f.id)
			if (p["hp"] as float) <= 0.0 or (p["dps"] as float) <= 0.0 and ShipClasses.get_def(c).military:
				ok = false
				why += " %s/%s;" % [f.id, c]
	_check("class power covers every faction x class it fields", ok, why)
	var order: Array[String] = ["fighter", "corvette", "frigate", "cruiser", "capital"]
	var mono := true
	for f in Factions.builders():
		var last := 0.0
		for c: String in order:
			var p := ClassPower.row(c, f.id)["power"] as float
			if p <= last:
				mono = false
			last = p
	_check("class power rises with the class", mono)
	var worst := 0.0
	var ok2 := true
	for f in Factions.builders():
		var pool := f.attack_classes
		if pool.is_empty():
			continue
		for target: float in [6.0, 8.0, 15.0, 40.0]:  # 3.0 is below two of the smallest attack-class ships (cranefolk corvette 1.97)
			for sd in 8:
				var force := ClassPower.pick_force(f.id, target, pool, sd)
				var err: float = absf(ClassPower.force_power(force, f.id) - target) / target
				worst = maxf(worst, err)
				if err > 0.15:
					ok2 = false
	_check("pick_force lands within 15 percent (worst %.3f)" % worst, ok2)
	_check("pick_force is deterministic", ClassPower.pick_force("lumen", 10.0, Factions.get_def("lumen").attack_classes, 4)
		== ClassPower.pick_force("lumen", 10.0, Factions.get_def("lumen").attack_classes, 4))


func _test_station_defence() -> void:
	var missing := ""
	var checked := 0
	var table := (JSON.parse_string(FileAccess.get_file_as_string(ClassPower.DEFENCE_PATH)) as Dictionary)["stations"] as Dictionary
	for seed_value in range(1, 9):
		var g := Galaxy.generate(seed_value, Factions.all())
		for s in g.systems:
			var d := SystemContent.describe(s, g)
			for st: Dictionary in d.stations:
				var kind := st["kind"] as int
				if kind == NpcStation.Kind.WRECK:
					continue
				var f := "pirates" if kind == NpcStation.Kind.NEST else st["faction"] as String
				if f == "":
					continue   # an independent trade post has no kit, nothing to defend in the sim
				checked += 1
				var kname := str(NpcStation.Kind.keys()[kind])
				var fk: Variant = table.get(f)
				var kk: Variant = (fk as Dictionary).get(kname) if fk is Dictionary else null
				if not (kk is Dictionary) or not (kk as Dictionary).has(str(mini(st["size"] as int, 1))):
					missing += " %s/%s/%s;" % [f, kname, str(st["size"])]
	_check("station defence covers every generated station (%d checked)" % checked, missing == "", missing)
	# A cell against a fresh recount.
	var cells := [["shipwrights", NpcStation.Kind.OUTPOST, 0], ["cranefolk", NpcStation.Kind.OUTPOST, 1]]
	var ok := true
	var why := ""
	for c: Array in cells:
		var counts: Array[float] = []
		for sd in 10:
			var gr := StationComposer.compose(c[1] as int, c[0] as String, sd, c[2] as int)
			counts.append(float(Modules.anchors(gr, Blocks.TURRET).size()))
		counts.sort()
		var med := 0.5 * (counts[4] + counts[5])
		var row := ClassPower.station_defence(c[1] as int, (c[2] as int) >= 1, c[0] as String)
		if not is_equal_approx(med, row["turrets"] as float):
			ok = false
			why += " %s recount %.1f table %.1f;" % [c[0], med, row["turrets"]]
	_check("station defence cells equal a fresh recount", ok, why)
	# N5: an independent small trade post is not free loot (the table says 0 turrets for it).
	var sd := SystemDef.new()
	sd.stations = [{"id": "t", "kind": NpcStation.Kind.TRADE_POST, "faction": "", "size": 0},
			{"id": "n", "kind": NpcStation.Kind.NEST, "faction": "pirates", "size": 0}] as Array[Dictionary]
	var bare := ClassPower.system_defence(sd, "salvagers")
	var floored := ClassPower.system_defence(sd, "salvagers", ClassPower.INDEPENDENT_MIN_TURRETS)
	var nest := ClassPower.station_defence(NpcStation.Kind.NEST, false, "pirates")
	_check("a small independent post gets the minimum turrets, a nest keeps its table row, no floor changes nothing",
			(floored["turrets"] as int) == roundi(ClassPower.INDEPENDENT_MIN_TURRETS + (nest["turrets"] as float))
			and (bare["turrets"] as int) == roundi(nest["turrets"] as float)
			and is_equal_approx(floored["turret_eq"] as float, ClassPower.INDEPENDENT_MIN_TURRETS + (nest["turret_eq"] as float)),
			"%s vs %s" % [str(floored), str(bare)])


# --- contacts ---------------------------------------------------------------------------

func _test_contacts() -> void:
	var lanes_want: Array[int] = [4, 5, 2, 1, 1, 4, 4, 1]
	var lanes_got: Array[int] = []
	var sal_got: Array[int] = []
	var cs_got: Array[int] = []
	for seed_value in range(1, 9):
		var g := Galaxy.generate(seed_value, Factions.all())
		var sim := FactionSim.fresh(g, Factions.all())
		var k1: Dictionary = sim.contacts.get(FactionSim.pair_key("cranefolk", "salvagers"), {})
		var k2: Dictionary = sim.contacts.get(FactionSim.pair_key("salvagers", "shipwrights"), {})
		var k3: Dictionary = sim.contacts.get(FactionSim.pair_key("cranefolk", "shipwrights"), {})
		lanes_got.append(k1.get("lanes", 0) as int)
		sal_got.append(k2.get("hops", 99) as int)
		cs_got.append(k3.get("hops", 99) as int)
	print("contacts cranefolk/salvagers lanes ", lanes_got, " want ", lanes_want)
	print("contacts salvagers/shipwrights hops ", sal_got)
	print("contacts cranefolk/shipwrights hops ", cs_got)
	_check("contacts: cranefolk/salvagers lanes of seeds 1-8 equal decision 1", lanes_got == lanes_want)
	# Plan table (decision 1a): hops measured through every lane.
	var sal_want: Array[int] = [3, 3, 2, 3, 2, 3, 3, 3]
	_check("contacts: salvagers/shipwrights min hops of seeds 1-8 equal the plan table", sal_got == sal_want, str(sal_got))
	var cs_ok := true
	for i in cs_got.size():
		var in_contact := cs_got[i] <= Tuning.g().contact_hops
		if in_contact != (i == 6):
			cs_ok = false
	_check("contacts: cranefolk/shipwrights are in contact on seed 7 only", cs_ok, str(cs_got))
	var every := true
	var why := ""
	for seed_value in range(1, 9):
		var sm := FactionSim.fresh(Galaxy.generate(seed_value, Factions.all()), Factions.all())
		for f: String in ["shipwrights", "cranefolk", "salvagers"]:
			var has := false
			for k: Variant in sm.contacts:
				if (k as String).split("|").has(f):
					has = true
			if not has:
				every = false
				why += " seed %d %s;" % [seed_value, f]
	_check("contacts: every territorial faction has a contact pair on seeds 1-8", every, why)
	var g := Galaxy.generate(1, Factions.all())
	var sim := FactionSim.fresh(g, Factions.all())
	var cap_ok := true
	for k: Variant in sim.contacts:
		if ((sim.contacts[k] as Dictionary)["hops"] as int) > Tuning.g().contact_hops:
			cap_ok = false
	_check("contacts hold only pairs within contact_hops", cap_ok)


# --- teams ------------------------------------------------------------------------------

func _test_teams() -> void:
	Teams.reset()
	var ok := true
	for a in 7:
		for b in 7:
			if Teams.hostile(a, b) != (a != b):
				ok = false
	_check("Teams.hostile defaults to a != b", ok)
	var rt := true
	for f in Factions.all():
		var t := Teams.of_faction(f.id)
		if f.hostile:
			rt = rt and t == Teams.PIRATES
		else:
			rt = rt and t >= Teams.FIRST_FACTION and Teams.faction_of(t) == f.id
	_check("Teams of_faction and faction_of round trip", rt)
	_check("Teams: independent is PLAYER, PIRATES maps to pirates", Teams.of_faction("") == Teams.PLAYER
		and Teams.faction_of(Teams.PIRATES) == "pirates" and Teams.faction_of(Teams.PLAYER) == "")
	Teams.install(func(_a: int, _b: int) -> bool: return false)
	var inst := Teams.installed() and not Teams.hostile(0, 1)
	Teams.reset()
	_check("Teams install and reset", inst and not Teams.installed() and Teams.hostile(0, 1))


# --- RaidSim stubs ----------------------------------------------------------------------

func _test_raid_stubs() -> void:
	var ok := true
	var why := ""
	for c in RaidSim.CALIBRATION:
		var def := {"turrets": c["turrets"], "unprotected_share": 1.0}
		var n := c["pirates"] as int
		var want := RaidSim.resolve(def, n, 0)
		var atk: Array[Dictionary] = [RaidSim.pirate_group(n, 0)]
		var got := RaidSim.resolve_battle(def, atk, {"level": 0})
		for k: String in ["win", "core_lost", "turrets_lost", "pirates_left"]:
			if got[k] != want[k]:
				ok = false
				why += " %dx%d %s;" % [c["turrets"], n, k]
	_check("resolve_battle with pirate_group equals resolve for the calibration rows", ok, why)
	var b := RaidSim.battle_start({"turrets": 2, "unprotected_share": 1.0}, [RaidSim.pirate_group(4, 0)] as Array[Dictionary], {"level": 0})
	_check("battle is resumable: not done at the start", not RaidSim.battle_done(b))
	RaidSim.battle_step(b, 1)
	_check("battle: one second is not the end of a 4 pirate raid", not RaidSim.battle_done(b))
	RaidSim.battle_run(b)
	_check("battle: done after the run and the result carries attackers_left", RaidSim.battle_done(b) and RaidSim.battle_result(b).has("attackers_left"))


# --- traffic death event ----------------------------------------------------------------

func _test_traffic_death() -> void:
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	await physics_frame
	await physics_frame
	var ship: Ship = null
	# The start system may have no traffic: populate a fixed one the way SystemSpace does.
	var def := SystemDef.new()
	def.info = SystemInfo.new()
	def.info.faction = "shipwrights"
	def.info.founder = "shipwrights"
	def.info.seed = 77
	def.traffic = {"freighters": 3, "miners": 0, "tugs": 0, "patrols": []}
	_main.traffic.use_worker = false
	_main.traffic.populate(_main.system, def, _main.state)
	for i in 600:
		_main.traffic._process(1.5)
		if not _main.traffic.ships().is_empty():
			ship = _main.traffic.ships()[0]
			break
	_check("headless Main has a traffic ship", ship != null)
	_check("director and live battle exist", _main.director != null and _main.live != null and _main.state.sim != null)
	if ship != null:
		var hits: Array[int] = [0]
		_main.events.ship_destroyed.connect(func(_sys: int, s: Ship, _k: Node) -> void:
			if s == ship:
				hits[0] += 1)
		ship.died.emit()
		await physics_frame
		_check("a traffic ship's death emits ship_destroyed exactly once", hits[0] == 1, str(hits[0]))
	_main.queue_free()
	await process_frame
