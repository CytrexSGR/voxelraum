extends SceneTree
## Economy foundation E0 (docs/plan-economy.md, "E0 Foundation"): items, recipes, blocks, palette, the frozen legacy
## market, the balance report on seeds 1-8, `EconSim` save and migration, the gated tick, the director's due check.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_data.gd

## Digest of `Market.trades` (the nine legacy items only) and `target_stock` for the first 200 station entries of seeds
## 1-8, measured on the start commit a64d4f1 (before any economy change) with the same loop as `_legacy_digest`.
const LEGACY_DIGEST := 5181830955874732955
const NINE: Array[String] = ["eisenerz", "kristallerz", "stahl", "kristall", "bauteile", "titanerz", "iridiumerz", "titan", "iridium"]
const NEW_MODULES: Array[int] = [Blocks.FOUNDRY, Blocks.ELECTRONICS_FAB, Blocks.GREENHOUSE, Blocks.MUNITIONS_WORKS, Blocks.TRADE_PORT]
const NEW_BLOCKS: Array[int] = [Blocks.FOUNDRY, Blocks.ELECTRONICS_FAB, Blocks.GREENHOUSE, Blocks.MUNITIONS_WORKS,
	Blocks.TRADE_PORT, Blocks.FOUNDRY_SHELL, Blocks.GREEN_GLASS, Blocks.PORT_RING]

## A simulation that records what the director asks of it (no faction logic).
class StubSim extends FactionSim:
	var advances: Array[float] = []
	var econ_ticks: Array[float] = []

	func advance(now: float, _ctx: Dictionary) -> Array[Dictionary]:
		advances.append(now)
		t = now
		return [] as Array[Dictionary]

	func econ_tick(ctx: Dictionary) -> Dictionary:
		econ_ticks.append(ctx["now"] as float)
		return {}

var _failed := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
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
	_test_items()
	_test_blocks_and_palette()
	_test_legacy_market()
	_test_balance_report()
	_test_fresh_and_flip()
	_test_save_and_size()
	_test_migration()
	_test_gated_tick()
	_test_bases()
	_test_shapes_fixture()
	await _test_station_snapshot()
	await _test_director_due_check()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- items, recipes, blocks ------------------------------------------------------------------------------

func _test_items() -> void:
	var n := Economy.ITEMS.size()
	_check("13 market items, today's nine first in their old order", n == 13 and Economy.ITEMS.slice(0, 9) == NINE
			and Economy.LEGACY_ITEMS == NINE, str(Economy.ITEMS))
	_check("the four new goods are appended in order", Economy.NEW_GOODS == Economy.ITEMS.slice(9)
			and str(Economy.NEW_GOODS) == str(["legierung", "elektronik", "vorraete", "munition"]))
	var named := true
	for it in Economy.ITEMS:
		named = named and Economy.ITEM_NAME.has(it) and Economy.BASE_PRICE.has(it) and Economy.ORE_RING.has(it)
	_check("every item has a name, a base price and an ore ring", named)
	_check("base prices of the new goods 115 / 170 / 9 / 28", Economy.BASE_PRICE["legierung"] == 115.0
			and Economy.BASE_PRICE["elektronik"] == 170.0 and Economy.BASE_PRICE["vorraete"] == 9.0
			and Economy.BASE_PRICE["munition"] == 28.0)
	var refs := true
	var why := ""
	for id: int in Economy.RECIPES:
		for r: Dictionary in Economy.recipes_of(id):
			for part: String in ["in", "out", "keep"]:
				for it: String in r.get(part, {}) as Dictionary:
					if not Economy.ITEMS.has(it):
						refs = false
						why = "%s %s" % [Blocks.NAME[id], it]
	_check("every recipe references only items", refs, why)
	_check("the four new modules have recipes and are producers", Economy.producers().has(Blocks.FOUNDRY)
			and Economy.producers().has(Blocks.ELECTRONICS_FAB) and Economy.producers().has(Blocks.GREENHOUSE)
			and Economy.producers().has(Blocks.MUNITIONS_WORKS))
	var worth_ok := true
	for g in Economy.NEW_GOODS:
		var rc := Economy.recipe(g)
		var vin := 0.0
		for it: String in rc["in"] as Dictionary:
			vin += (rc["in"][it] as float) * (Economy.BASE_PRICE[it] as float)
		var ratio := (rc["out"][g] as float) * (Economy.BASE_PRICE[g] as float) / vin
		worth_ok = worth_ok and ratio >= 1.25 and ratio <= 1.45
	_check("output is worth 1.25-1.45x its inputs for every new good", worth_ok)


func _test_blocks_and_palette() -> void:
	var n := Blocks.COUNT
	_check("COUNT 73 (the hangars of stage 2(a) and the mining rig after the eight economy ids) and the eight new ids follow the Combat 2 ids", n == 73 and Blocks.COUNT == Blocks.NEON + 27
			and Blocks.FOUNDRY == Blocks.NEON + 15 and Blocks.PORT_RING == Blocks.NEON + 22, str(n))
	var rows := true
	for id in NEW_BLOCKS:
		rows = rows and id < Blocks.MASS.size() and id < Blocks.HP.size() and id < Blocks.CLASS.size() \
				and id < Blocks.GLOW.size() and id < Blocks.SRGB.size() and id < Blocks.NAME.size() \
				and id < Blocks.ROLE.size() and id < Blocks.SHAPE.size() and id < Blocks.PAINTABLE.size()
	_check("every new block has a row in every COUNT-sized table",
			rows and Blocks.MASS.size() == n and Blocks.HP.size() == n and Blocks.CLASS.size() == n and Blocks.GLOW.size() == n
			and Blocks.SRGB.size() == n and Blocks.NAME.size() == n and Blocks.ROLE.size() == n and Blocks.SHAPE.size() == n
			and Blocks.PAINTABLE.size() == n)
	var st: Array[int] = []
	for grp in Economy.STATION_GROUPS:
		st.append_array(grp["ids"] as Array[int])
	_check("STATION_PALETTE equals the groups", st == Economy.STATION_PALETTE)
	var mods: Array[int] = []
	for grp in Economy.STATION_GROUPS:
		if grp["name"] == "Modules":
			mods.assign(grp["ids"] as Array)
	var all_in := true
	for id in NEW_MODULES:
		all_in = all_in and mods.has(id) and Economy.STATION_PALETTE.has(id) and Economy.buildable(id)
	_check("the five new modules are in the Modules group, the palette, priced and modules", all_in)


func _legacy_digest() -> int:
	var acc := 0
	var n := 0
	for sd: int in [1, 2, 3, 4, 5, 6, 7, 8]:
		var g := Galaxy.generate(sd, Factions.all())
		for info in g.systems:
			if info.type == SystemInfo.Type.HOME:
				continue
			for e in SystemContent.describe(info, g).stations:
				if n >= 200:
					break
				if Salvage.is_hulk(e):
					continue   # stands behind the old stations of its system and trades nothing
				var tr := PackedStringArray()
				for it in Market.trades(e):
					if NINE.has(it):
						tr.append(it)
				acc = Galaxy.mix(acc, hash(",".join(tr)))
				for it in NINE:
					acc = Galaxy.mix(acc, int(Market.target_stock(e, it) * 1000.0))
				n += 1
	return acc


func _test_legacy_market() -> void:
	var d := _legacy_digest()
	_check("trades and target_stock of the nine legacy items are identical to the start commit (200 entries)",
			d == LEGACY_DIGEST, "%d vs %d" % [d, LEGACY_DIGEST])
	var g := Galaxy.generate(3, Factions.all())
	var post_ok := true
	var yard_ok := true
	var seen := 0
	for info in g.systems:
		if info.type == SystemInfo.Type.HOME:
			continue
		for e in SystemContent.describe(info, g).stations:
			var rows := Market.new_good_rows(e)
			var kind := e["kind"] as int
			if kind == NpcStation.Kind.TRADE_POST:
				post_ok = post_ok and rows.size() == 4 and Market.trades(e).size() == Market.legacy_trades(e).size() + 4
				seen += 1
			elif kind == NpcStation.Kind.SHIPYARD:
				yard_ok = yard_ok and rows.size() == 2 and rows.has("legierung") and rows.has("elektronik")
				seen += 1
			else:
				post_ok = post_ok and rows.is_empty()
	_check("posts trade the four new goods, shipyards alloy and electronics (%d stations)" % seen, post_ok and yard_ok and seen > 10)


# --- balance ------------------------------------------------------------------------------------------------

func _owners_of(g: Galaxy) -> Dictionary:
	var o := {}
	for s in g.systems:
		o[s.id] = s.faction
	return o


func _test_balance_report() -> void:
	var tu := Tuning.g()
	for sd: int in [1, 2, 3, 4, 5, 6, 7, 8]:
		var g := Galaxy.generate(sd, Factions.all())
		var owners := _owners_of(g)
		var f := EconSites.balance(g, owners)
		var sites := EconSites.build(g, owners, f)
		var rep := EconSites.balance_report(sites, f)
		var errors := rep["errors"] as PackedStringArray
		var fmax := 0.0
		for v in f:
			fmax = maxf(fmax, v)
		var ratio_lo := 9.0
		var ratio_hi := 0.0
		for k: String in rep["ratio"] as Dictionary:
			ratio_lo = minf(ratio_lo, (rep["ratio"] as Dictionary)[k] as float)
			ratio_hi = maxf(ratio_hi, (rep["ratio"] as Dictionary)[k] as float)
		var ml := rep["min_line"] as Dictionary
		print("seed %d: %d sites %s, %d stations, f max %.2f, S/D %.3f-%.3f, thinnest line %s %.3f/h at site %d, producers %s" % [
				sd, rep["sites"] as int, str(rep["kinds"]), rep["stations"] as int, fmax, ratio_lo, ratio_hi,
				ml["item"] as String, ml["rate"] as float, ml["sid"] as int, str(rep["producers"])])
		# Dispatch intervals (Decision 4): load / surplus rate per (producer, item); ECON_PAIRS=1 lists every pair.
		var pairs := rep["pairs"] as Array[Dictionary]
		var worst: Dictionary = {"interval": 0.0, "sid": -1, "item": ""}
		var with_surplus := 0
		var dump := OS.get_environment("ECON_PAIRS") == "1"
		for pr in pairs:
			var iv := pr["interval"] as float
			if dump:
				print("  pair seed %d site %d %s made %.3f surplus %.3f load %.0f interval %.2f h" % [sd, pr["sid"] as int,
						pr["item"] as String, pr["made"] as float, pr["surplus"] as float, pr["load"] as float, iv])
			if is_finite(iv):
				with_surplus += 1
				if iv > (worst["interval"] as float):
					worst = pr
		print("seed %d dispatch: %d pairs, %d with surplus, %d net consumers (never dispatch), %d thin (surplus < %.3f/h), worst interval %.2f h (%s at site %d, bound %.1f h)" % [
				sd, pairs.size(), with_surplus, rep["net_consumers"] as int, rep["thin"] as int, tu.econ_load_floor / tu.econ_need_h,
				worst["interval"] as float, worst["item"] as String, worst["sid"] as int, tu.econ_need_h])
		var bad := 0
		for pr in pairs:
			if (pr["surplus"] as float) >= tu.econ_load_floor / tu.econ_need_h - 1.0e-9 and (pr["interval"] as float) > tu.econ_need_h + 1.0e-9:
				bad += 1
		_check("seed %d: every pair with a surplus dispatches within econ_need_h (load / surplus rate)" % sd, bad == 0 and with_surplus > 0, "%d over" % bad)
		_check("seed %d: balance report has no errors" % sd, errors.is_empty(), "; ".join(errors.slice(0, 4)))
		_check("seed %d: f_i <= 3.75 (E0 target as moved at S13) and above 0, S/D in 1.15-1.30, every line >= econ_rate_min" % sd,
				fmax <= EconSites.F_TARGET and fmax <= tu.econ_f_max and ratio_lo >= EconSites.BAND_LO - 1.0e-9 and ratio_hi <= EconSites.BAND_HI + 1.0e-9 and (ml["rate"] as float) >= tu.econ_rate_min)
		var again := EconSites.build(g, owners, EconSites.balance(g, owners))
		_check("seed %d: build is deterministic" % sd, again.size() == sites.size() and str(again[0].lines) == str(sites[0].lines)
				and str(again[again.size() - 1].targets) == str(sites[sites.size() - 1].targets))


func _test_fresh_and_flip() -> void:
	var g := Galaxy.generate(2, Factions.all())
	var owners := _owners_of(g)
	var a := EconSim.fresh(g, owners, 100.0)
	var b := EconSim.fresh(g, owners, 100.0)
	_check("fresh is deterministic", a.fingerprint() == b.fingerprint() and a.f == b.f and not a.sites.is_empty())
	_check("fresh differs between galaxies", EconSim.fresh(Galaxy.generate(3, Factions.all()), _owners_of(Galaxy.generate(3, Factions.all())), 100.0).fingerprint() != a.fingerprint())
	var at_target := true
	for sid: int in a.sites:
		for it in (a.sites[sid] as EconSiteDef).items():
			# S13: start_surplus 1.0 lets a made item with a surplus start up to one load above its target (never below it).
			var st := a.stock(sid, it)
			at_target = at_target and st >= a.target(sid, it) - 1.0e-9 and st <= a.target(sid, it) + Tuning.g().econ_start_surplus * Tuning.g().econ_load + 1.0e-9
	_check("every site starts at target (or one start-surplus load above it), no shipments", at_target and a.shipments.is_empty())
	# A flip: an owned hub goes independent. The factors stay, the lines change, the stock stays.
	var flipped := -1
	for sid: int in a.sites:
		var d := a.sites[sid] as EconSiteDef
		if d.kind == "hub" and d.owner != "":
			flipped = sid
			break
	_check("a faction-owned hub exists to flip", flipped >= 0)
	var f0 := a.f.duplicate()
	var before := str((a.sites[flipped] as EconSiteDef).lines)
	var marker := a.stock(flipped, "stahl") + 1.5
	a.trade(flipped, "stahl", 1.5, "local")
	var owners2 := owners.duplicate()
	owners2[flipped] = ""
	a.rebuild(owners2)
	_check("f is frozen across a flip", a.f == f0)
	_check("the flipped site changes owner and lines", (a.sites[flipped] as EconSiteDef).owner == "" and str((a.sites[flipped] as EconSiteDef).lines) != before)
	_check("the flipped site keeps its stock", is_equal_approx(a.stock(flipped, "stahl"), marker), "%f vs %f" % [a.stock(flipped, "stahl"), marker])
	_check("trade moves stock, never below 0", a.stock(flipped, "stahl") > 0.0 and (func() -> bool:
		a.trade(flipped, "stahl", -1.0e9, "local")
		return a.stock(flipped, "stahl") == 0.0).call())
	_check("queries: short_items lists an emptied item, target is positive, an unknown site is quiet",
			a.short_items(flipped).has("stahl") and a.target(flipped, "stahl") > 0.0 and a.stock(-5, "stahl") == 0.0
			and a.short_items(-5).is_empty() and a.production_index(flipped) == 1.0)


func _synthetic_shipments(e: EconSim, n: int) -> void:
	var ids: Array = e.sites.keys()
	ids.sort()
	for i in n:
		var route: Array[int] = []
		for k in 6:
			route.append(ids[(i * 7 + k * 3) % ids.size()] as int)
		e.shipments.append({"id": e.next_id, "item": Economy.ITEMS[i % 13], "units": 37.5 + float(i) * 0.37,
				"owner": ["cranefolk", "", "home", "salvagers"][i % 4], "from_sid": route[0], "to_sid": route[5],
				"route": route, "hop": i % 5, "enter": 12345.6 + float(i), "leave": 12435.6 + float(i)})
		e.next_id += 1


func _test_save_and_size() -> void:
	var g := Galaxy.generate(1, Factions.all())
	var owners := _owners_of(g)
	var e := EconSim.fresh(g, owners, 5000.0)
	_synthetic_shipments(e, 160)
	for s in e.shipments:   # the live rows always carry these two (the frozen shape lists the required keys only)
		s["in"] = true
		s["roll"] = false
	e.loot_value[3] = 120.5
	e.set_orders("home", {"stahl": {"side": "buy", "units": 50.0, "price": 12}})
	e.tick_no = 77
	var d := e.to_dict()
	var txt := JSON.stringify(d)
	print("econ JSON with 160 shipments: %d bytes (%.1f KB)" % [txt.length(), float(txt.length()) / 1024.0])
	_check("econ JSON is at most 40 KB with 160 shipments (S10: the compact form, was 64 KB)", EconSave.is_packed(d) and txt.length() <= 40 * 1024, str(txt.length()))
	var back := EconSim.from_dict(JSON.parse_string(txt) as Dictionary, g, owners, 5000.0)
	_check("a JSON round trip keeps the econ fingerprint", back.fingerprint() == e.fingerprint(), "%d vs %d" % [back.fingerprint(), e.fingerprint()])
	_check("the round trip keeps shipments (routes, ints), loot, orders, f and counters",
			back.shipments.size() == 160 and (back.shipments[5]["route"] as Array) == (e.shipments[5]["route"] as Array)
			and back.shipments[5]["hop"] is int and back.loot_value.get(3, 0.0) == 120.5 and back.f == e.f
			and back.tick_no == 77 and back.next_id == e.next_id and (back.orders["home"]["stahl"]["price"] as int) == 12,
			"n %d route %s hop %s loot %s f %s tick %d next %d orders %s" % [back.shipments.size(), str(back.shipments[5]["route"]), str(typeof(back.shipments[5]["hop"])), str(back.loot_value), str(back.f == e.f), back.tick_no, back.next_id, str(back.orders)])
	var shifted := EconSim.from_dict(JSON.parse_string(txt) as Dictionary, g, owners, 5000.0)
	shifted.shift(600.0)
	_check("shift moves the times and nothing else", is_equal_approx(shifted.t, back.t + 600.0)
			and is_equal_approx(shifted.shipments[0]["enter"] as float, (back.shipments[0]["enter"] as float) + 600.0)
			and shifted.stock(back.sites.keys()[0] as int, "stahl") == back.stock(back.sites.keys()[0] as int, "stahl"))


func _test_migration() -> void:
	var g := Galaxy.generate(4, Factions.all())
	var sim := FactionSim.fresh(g, Factions.all())
	_check("path 1: a new sim carries a balanced economy", sim.econ != null and sim.econ.f.size() == 13 and not sim.econ.sites.is_empty())
	var fp := sim.fingerprint()
	var saved := JSON.parse_string(JSON.stringify(sim.to_dict())) as Dictionary
	_check("the save holds an econ block", saved.has("econ") and (saved["econ"] as Dictionary).has("f"))
	# The galaxy changes owners between save and load: a saved f must win (path 2).
	var g2 := Galaxy.generate(4, Factions.all())
	var moved := -1
	for s in g2.systems:
		if s.type == SystemInfo.Type.TRADE_HUB and s.faction != "":
			s.faction = ""
			moved = s.id
			break
	var loaded := FactionSim.from_dict(saved)
	_check("path 2: a loaded sim keeps the dict until bind", loaded.econ == null and loaded.to_dict().has("econ"))
	loaded.bind(g2)
	_check("path 2: bind builds the economy with the saved f and the loaded owners",
			loaded.econ.f == sim.econ.f and (loaded.econ.sites[moved] as EconSiteDef).owner == "" and loaded.fingerprint() == fp,
			"f %s moved %d owner '%s' fp %s" % [str(loaded.econ.f == sim.econ.f), moved, (loaded.econ.sites[moved] as EconSiteDef).owner if loaded.econ.sites.has(moved) else "none", str(loaded.fingerprint() == fp)])
	var via_dict := EconSim.from_dict(saved["econ"] as Dictionary, g, _owners_of(g), 0.0)
	_check("path 2: the saved econ round trips to the same fingerprint", via_dict.fingerprint() == sim.econ.fingerprint())
	saved.erase("econ")
	var old := FactionSim.from_dict(saved)
	old.bind(g2)
	_check("path 3: a save without econ runs the balance pass once on the loaded owners",
			old.econ != null and old.econ.f == EconSites.balance(g2, _owners_of(g2)) and old.econ.f != sim.econ.f)
	_check("the simulation fingerprint ignores the economy", old.fingerprint() == fp)
	# Path 4: the director's jump, `shift`, is covered in the save test and the due-check test below.
	var tick_before := sim.tick_no
	sim.econ.shift(3600.0)
	_check("path 4: shift leaves the sim's own clock alone", sim.tick_no == tick_before and sim.fingerprint() == fp)


func _test_gated_tick() -> void:
	var g := Galaxy.generate(5, Factions.all())
	var sim := FactionSim.fresh(g, Factions.all())
	var tu := Tuning.g()
	var was := tu.econ_enabled
	tu.econ_enabled = false
	var fp := sim.econ.fingerprint()
	var tn := sim.econ.tick_no
	var r := sim.econ_tick({"now": 100.0, "home_offers": {}})
	_check("econ_tick returns {} and touches nothing while econ_enabled is off", r.is_empty() and sim.econ.fingerprint() == fp and sim.econ.tick_no == tn)
	tu.econ_enabled = true
	var on := sim.econ_tick({"now": 100.0, "home_offers": {}})
	tu.econ_enabled = was
	var fx := _fixture()
	var step_keys := (fx["step_result"] as Dictionary).keys()
	step_keys.sort()
	var on_keys := on.keys()
	on_keys.sort()
	_check("with econ_enabled the tick returns the frozen step shape and counts", on_keys == step_keys and sim.econ.tick_no == tn + 1, str(on_keys))
	_check("econ_enabled is on by default (S13)", was)


func _test_bases() -> void:
	_check("Bases.may_edit truth table", Bases.may_edit("local", "home") and not Bases.may_edit("local", "other")
			and not Bases.may_edit("remote", "home") and not Bases.may_edit("", "") and not Bases.may_edit("", "home")
			and Bases.HOME == "home" and Bases.LOCAL_OWNER == "local")


func _fixture() -> Dictionary:
	return JSON.parse_string(FileAccess.get_file_as_string("res://tests/fixtures/econ_shapes.json")) as Dictionary


func _test_shapes_fixture() -> void:
	var fx := _fixture()
	_check("the shapes fixture parses and holds every frozen shape", fx.has("ctx") and fx.has("offer") and fx.has("step_result")
			and fx.has("shipment") and fx.has("shipments_in_entry") and fx.has("flows_entry") and fx.has("site_state"))
	var g := Galaxy.generate(1, Factions.all())
	var e := EconSim.fresh(g, _owners_of(g), 0.0)
	var sid := e.sites.keys()[0] as int
	var st := e.site_state[sid] as Dictionary
	var fs := (fx["site_state"] as Dictionary).keys()
	fs.sort()
	var ks := st.keys()
	ks.sort()
	_check("a site state has the fixture's keys", ks == fs, str(ks))
	var ship_keys := (fx["shipment"] as Dictionary).keys()
	ship_keys.sort()
	_synthetic_shipments(e, 1)
	var sk := e.shipments[0].keys()
	sk.sort()
	_check("a shipment has the fixture's keys", sk == ship_keys, str(sk))
	_check("the E1 stubs answer with the frozen empty shapes", e.shipments_in(0, 0.0).is_empty() and e.flows().is_empty()
			and not e.roll_at(1, 0) and e.notify_audience({}) == "")
	e.lose_shipment(e.shipments[0]["id"] as int, "pirates", "")
	_check("lose_shipment removes the shipment", e.shipments.is_empty())


# --- station snapshot, director -----------------------------------------------------------------------------

func _test_station_snapshot() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var st := Station.new()
	holder.add_child(st)
	st.setup_station(Blueprints.station())
	var legacy := {}
	for it in NINE:
		legacy[it] = 7.0
	var r := {"bp": Blueprints.station(), "origin_offset": Vector3.ZERO, "xform": Transform3D.IDENTITY, "storage": legacy,
			"shipyard_level": 2, "factory": {}}   # `restore_station` fills in what an old file lacks
	var st2 := Station.new()
	holder.add_child(st2)
	SaveGame.apply_station(st2, r)
	var all := true
	for it in Economy.ITEMS:
		all = all and st2.storage.has(it)
	_check("a home snapshot without the new items loads, the new goods start at 0", all and st2.amount("stahl") == 7.0
			and st2.amount("legierung") == 0.0 and st2.amount("munition") == 0.0 and st2.shipyard_level == 2)
	holder.queue_free()
	await process_frame


func _test_director_due_check() -> void:
	var tu := Tuning.g()
	tu.sim_enabled = true
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	await physics_frame
	await physics_frame
	var dir := m.director
	var real := m.state.sim
	var sim := StubSim.new()
	sim.galaxy = real.galaxy
	sim.seed = real.seed
	sim.factions = real.factions
	sim.records = real.records
	sim.relations = real.relations
	m.state.sim = sim
	dir.sim = sim
	dir.enabled = true
	dir._synced = false
	var tick := tu.sim_tick_s
	var t0 := 100000.0
	m.state.world_time = t0
	var both := 0
	var frames := int(3.0 * tick) + 4
	for i in frames:
		var na := sim.advances.size()
		var ne := sim.econ_ticks.size()
		dir._physics_process(0.016)
		if sim.advances.size() > na and sim.econ_ticks.size() > ne:
			both += 1
		m.state.world_time += 1.0
	_check("the econ tick fires on frames without a sim tick, never on the same frame (fake clock)",
			both == 0 and sim.econ_ticks.size() >= 2 and sim.advances.size() >= 2, "both %d econ %d sim %d" % [both, sim.econ_ticks.size(), sim.advances.size()])
	var offset := (sim.econ_ticks[0] - sim.advances[0]) if not sim.advances.is_empty() and not sim.econ_ticks.is_empty() else -1.0
	_check("the econ tick falls half a sim tick after a sim tick", absf(offset - 0.5 * tick) <= 1.5 or absf(sim.econ_ticks[0] - t0 - 0.5 * tick) <= 1.5,
			"first econ %f first sim %f" % [sim.econ_ticks[0] if not sim.econ_ticks.is_empty() else -1.0, sim.advances[0] if not sim.advances.is_empty() else -1.0])
	m.queue_free()
	await process_frame
