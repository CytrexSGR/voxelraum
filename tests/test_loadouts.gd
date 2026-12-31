extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## Combat 2, package K8 (docs/plan-combat-2.md): NPC loadouts and AI. `Loadouts.arm` per class and faction
## (determinism, slot counts, L only where it fits, shields replace cargo, pirate bias, PD, heavy armour), Fleet
## wiring, PirateAI (lead aim, flee only when nothing is left to shoot with), hostile faction ships fighting the
## player while the others stay neutral, the raid simulation with strength and shield.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_loadouts.gd

const FACTION_IDS: Array[String] = ["shipwrights", "cranefolk", "salvagers", "lumen", "pirates"]
const GUN_IDS: Array[int] = [Blocks.LASER_M, Blocks.CANNON_S, Blocks.MISSILE_S]
const ALL_ARMED_IDS: Array[int] = [Blocks.LASER_M, Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.PD_S, Blocks.SHIELD_M, Blocks.SHIELD_L]

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	await process_frame
	await _run()


func _ticks(n: int) -> void:
	for i in n:
		await physics_frame


func _run() -> void:
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	Fleet.warm_up()
	_test_rows()
	_test_arm_all()
	_test_bias()
	_test_pd_and_armor()
	_test_already_armed()
	_test_fleet_blueprint()
	_test_raid_sim()
	_test_budget()
	await _test_spawn()
	await _test_lead_aim()
	await _test_laser_cannon_hull()
	await _test_flee()
	await _test_hostile()
	await _test_faction_team()
	_holder.queue_free()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ----------------------------------------------------------------------------

## A fitted, not yet armed grid of `class_id` in the style of `faction_id`.
func _fitted(class_id: String, faction_id: String, seed_value: int) -> VoxelGrid:
	var cls := ShipClasses.get_def(class_id)
	var hull := ShipGen.make(cls, faction_id, seed_value)
	return ShipFitter.fit(hull, cls, seed_value)["grid"] as VoxelGrid


func _anchors(g: VoxelGrid, ids: Array[int]) -> PackedInt32Array:
	var out := PackedInt32Array()
	for id in ids:
		var i := g.cells.find(id, 0)
		while i >= 0:
			out.append(i)
			i = g.cells.find(id, i + 1)
	out.sort()
	return out


func _same(a: VoxelGrid, b: VoxelGrid) -> bool:
	return a.sx == b.sx and a.sy == b.sy and a.sz == b.sz and a.cells == b.cells and a.rot == b.rot \
		and a.paint == b.paint and a.shade == b.shade


## Footprint and clearance of the module at `anchor` are intact and empty.
func _module_ok(g: VoxelGrid, anchor: Vector3i) -> bool:
	var i := g.index(anchor.x, anchor.y, anchor.z)
	var id := g.cells[i]
	var rot := g.rot[i]
	var offs := Modules.footprint(id, rot)
	var ids := Modules.footprint_ids(id)
	for k in offs.size():
		var c := anchor + offs[k]
		if g.get_at(c.x, c.y, c.z) != ids[k]:
			return false
	for o in Modules.clearance(id, rot):
		var c := anchor + o
		if g.inside(c.x, c.y, c.z) and g.get_at(c.x, c.y, c.z) != 0:
			return false
	return true


func _block(def_id: String) -> int:
	return Blocks.id_by_name(Weapons.get_def(def_id).block_name)


# --- data -------------------------------------------------------------------------------

func _test_rows() -> void:
	var ok := true
	var why := ""
	for cid: String in ["fighter", "corvette", "frigate", "cruiser", "capital", "freighter", "miner", "tug"]:
		var row := Loadouts.class_row(cid)
		if row.is_empty():
			ok = false
			why += " no row for %s;" % cid
	_check("loadouts.json has a row per class", ok, why)
	_check("pirate bias row present", str(Loadouts.bias_row("pirates").get("armor", "")) == "heavy")
	_check("unknown class and faction give empty rows", Loadouts.class_row("nope").is_empty() and Loadouts.bias_row("nope").is_empty())


# --- arm: every class x faction ---------------------------------------------------------

func _test_arm_all() -> void:
	var det_ok := true
	var det_why := ""
	var count_ok := true
	var count_why := ""
	var fit_ok := true
	var fit_why := ""
	var l_ok := true
	var l_why := ""
	var shield_ok := true
	var shield_why := ""
	var arms := 0
	var l_total := 0
	var l_fallback := 0
	var unmodified_ok := true
	for cls in ShipClasses.all():
		var row := Loadouts.class_row(cls.id)
		for fac in cls.factions:
			var seed_value := 11
			var src := _fitted(cls.id, fac, seed_value)
			var before := src.grown(Vector3i.ZERO, Vector3i(src.sx, src.sy, src.sz))
			var r1 := Loadouts.arm(src, cls, fac, seed_value)
			var r2 := Loadouts.arm(_fitted(cls.id, fac, seed_value), cls, fac, seed_value)
			var g := r1["grid"] as VoxelGrid
			var rep := r1["report"] as Array[String]
			arms += 1
			var tag := "%s/%s" % [cls.id, fac]
			if not _same(g, r2["grid"] as VoxelGrid):
				det_ok = false
				det_why += " %s differs;" % tag
			if not _same(src, before):
				unmodified_ok = false
			# Slot counts: the arm never moves or adds a slot; entries beyond the slots show up in the report.
			var bias := Loadouts.bias_row(fac)
			var guns_before := _anchors(before, GUN_IDS).size()
			var guns_after := _anchors(g, GUN_IDS).size()
			var turrets_before := Modules.anchors(before, Blocks.TURRET).size()
			var turrets_after := Modules.anchors(g, Blocks.TURRET).size()
			if guns_before != guns_after or turrets_before != turrets_after:
				count_ok = false
				count_why += " %s slots %d/%d guns %d/%d turrets;" % [tag, guns_before, guns_after, turrets_before, turrets_after]
			var n_guns := (row.get("guns", []) as Array).size()
			var n_turrets := (row.get("turrets", []) as Array).size()
			if guns_before < n_guns and not _has_line(rep, "guns:"):
				count_ok = false
				count_why += " %s no report for guns;" % tag
			if turrets_before < n_turrets and not _has_line(rep, "turrets:"):
				count_ok = false
				count_why += " %s no report for turrets;" % tag
			# Entry k goes to slot k (L entries may fall back to M, and say so).
			var gun_slots := _anchors(g, GUN_IDS)
			var gun_entries := _entries(row, "guns", bias)
			for k in mini(gun_slots.size(), gun_entries.size()):
				if g.cells[gun_slots[k]] != _block(gun_entries[k]):
					count_ok = false
					count_why += " %s gun %d is %s;" % [tag, k, Blocks.NAME[g.cells[gun_slots[k]]]]
			var t_slots := Modules.anchors(g, Blocks.TURRET)
			var t_entries := _entries(row, "turrets", bias)
			Loadouts.add_pod(cls.id, bias, gun_entries, t_entries)
			# L entries take any socket with room, M entries fill the rest: compare what is there as a multiset.
			var want_n: Dictionary[int, int] = {}
			var have_n: Dictionary[int, int] = {}
			for k in mini(t_slots.size(), t_entries.size()):
				var e := t_entries[k]
				var is_l := Weapons.get_def(e).size == "L"
				var w := _block(e)
				if is_l:
					l_total += 1
				want_n[w] = want_n.get(w, 0) + 1
			for k in t_slots:
				var hv := g.cells[k]
				have_n[hv] = have_n.get(hv, 0) + 1
			for e in t_entries:
				var wb := _block(e)
				if Weapons.get_def(e).size == "L" and have_n.get(wb, 0) < want_n.get(wb, 0):
					# Not stamped as L: it must have been reported and sit as its M counterpart.
					var fbb := _block(Loadouts.L_FALLBACK[e] as String)
					l_fallback += 1
					want_n[wb] -= 1
					want_n[fbb] = want_n.get(fbb, 0) + 1
					if not _has_line(rep, "stays M"):
						l_ok = false
						l_why += " %s silent L fallback;" % tag
			for w: int in want_n:
				if have_n.get(w, 0) != want_n[w] and t_slots.size() >= t_entries.size():
					count_ok = false
					count_why += " %s turret %s want %d have %d;" % [tag, Blocks.NAME[w], want_n[w], have_n.get(w, 0)]
			# L only where it fits: every weapon module of the grid is intact with its clearance empty.
			for k in Modules.anchors(g, Blocks.TURRET):
				if not _module_ok(g, g.coords(k)):
					l_ok = false
					l_why += " %s turret at %s misfit;" % [tag, str(g.coords(k))]
			for k in _anchors(g, ALL_ARMED_IDS):
				if not _module_ok(g, g.coords(k)):
					l_ok = false
					l_why += " %s %s at %s misfit;" % [tag, Blocks.NAME[g.cells[k]], str(g.coords(k))]
			# Shields replace cargo modules one for one; a carrier (keep_cargo) gets them next to its holds; every armed
			# hull ends with a cargo module.
			var want_sh := (bias.get("shields", row.get("shields", 0)) as int) + (bias.get("shields_l", row.get("shields_l", 0)) as int)
			var cargo_before := _anchors(before, [Blocks.CARGO_M, Blocks.CARGO_L]).size()
			var cargo_after := _anchors(g, [Blocks.CARGO_M, Blocks.CARGO_L]).size()
			var sh_after := _anchors(g, [Blocks.SHIELD_M, Blocks.SHIELD_L]).size()
			var taken := 0 if (row.get("keep_cargo", false) as bool) else sh_after
			if cargo_after != maxi(cargo_before - taken, 1) or sh_after > want_sh or (sh_after < want_sh and not _has_line(rep, "shields")):
				shield_ok = false
				shield_why += " %s cargo %d->%d shields %d of %d;" % [tag, cargo_before, cargo_after, sh_after, want_sh]
			if cargo_before > 0 and want_sh > 0 and sh_after == 0:
				shield_ok = false
				shield_why += " %s no shield though cargo exists;" % tag
	_check("arm is deterministic for every class x faction (%d grids)" % arms, det_ok, det_why)
	_check("arm leaves the input grid untouched", unmodified_ok)
	_check("slot counts and entry order match the class row (or a report line)", count_ok, count_why)
	_check("every weapon, PD and shield module is intact with clearance; L fallbacks are reported", l_ok, l_why)
	_check("shields replace cargo modules one for one, carriers keep theirs, no hull without one", shield_ok, shield_why)
	print("INFO L entries %d, stayed M (no room) %d" % [l_total, l_fallback])
	# L really appears somewhere (cruiser and capital hulls have room).
	var l_seen := 0
	for cid: String in ["cruiser", "capital"]:
		var g2 := Loadouts.arm(_fitted(cid, "shipwrights", 3), ShipClasses.get_def(cid), "shipwrights", 3)["grid"] as VoxelGrid
		l_seen += _anchors(g2, [Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L]).size()
	_check("L weapons are stamped on cruiser and capital", l_seen > 0, "none")


static func _has_line(rep: Array[String], needle: String) -> bool:
	for l in rep:
		if l.contains(needle):
			return true
	return false


## The class row entries with the faction bias applied (the test's own reading of the rules).
static func _entries(row: Dictionary, key: String, bias: Dictionary) -> Array[String]:
	var out: Array[String] = []
	for e: Variant in row.get(key, []) as Array:
		var id := str(e)
		out.append(bias.get(id, id) as String)
	return out


func _test_bias() -> void:
	# Pirates: no beam turret, no shield, cannons instead.
	var cls := ShipClasses.get_def("frigate")
	var src := _fitted("frigate", "pirates", 5)
	var pir := Loadouts.arm(src, cls, "pirates", 5)["grid"] as VoxelGrid
	var neutral := Loadouts.arm(src, cls, "", 5)["grid"] as VoxelGrid
	_check("pirate frigate: laser_m turret replaced by cannon_m", pir.count_of(Blocks.TURRET) == 0 and pir.count_of(Blocks.CANNON_M) >= 1,
			"turret=%d cannon_m=%d" % [pir.count_of(Blocks.TURRET), pir.count_of(Blocks.CANNON_M)])
	_check("neutral frigate keeps its laser_m turret", neutral.count_of(Blocks.TURRET) >= 1)
	_check("pirate frigate has a shield like the neutral one", _anchors(pir, [Blocks.SHIELD_M, Blocks.SHIELD_L]).size() >= 1
			and _anchors(neutral, [Blocks.SHIELD_M, Blocks.SHIELD_L]).size() >= 1)
	# Pirates corvette and up: a shield and a missile launcher each (the corvette row has no launcher of its own).
	for cid: String in ["corvette", "frigate", "cruiser", "capital"]:
		var pc := ShipClasses.get_def(cid)
		var pg := Loadouts.arm(_fitted(cid, "pirates", 3), pc, "pirates", 3)["grid"] as VoxelGrid
		var launchers := pg.count_of(Blocks.MISSILE_M) + pg.count_of(Blocks.MISSILE_S) + pg.count_of(Blocks.TORPEDO_L)
		var shields := _anchors(pg, [Blocks.SHIELD_M, Blocks.SHIELD_L]).size()
		_check("pirate %s carries a shield and a missile launcher" % cid, shields >= 1 and launchers >= 1, "shields %d launchers %d" % [shields, launchers])
	_check("pirate bias: heavy armour on the nose", pir.count_of(Blocks.ARMOR) > neutral.count_of(Blocks.ARMOR),
			"%d vs %d" % [pir.count_of(Blocks.ARMOR), neutral.count_of(Blocks.ARMOR)])
	# Armour only in the front third and only where it was HULL before.
	var z_min := pir.sz
	var z_max := -1
	for z in pir.sz:
		for y in pir.sy:
			for x in pir.sx:
				if pir.get_at(x, y, z) != 0:
					z_min = mini(z_min, z)
					z_max = maxi(z_max, z)
	var third_end := z_min + (z_max - z_min + 1) / 3
	var stray := 0
	for z in pir.sz:
		for y in pir.sy:
			for x in pir.sx:
				if pir.get_at(x, y, z) == Blocks.ARMOR and neutral.get_at(x, y, z) != Blocks.ARMOR and z >= third_end:
					stray += 1
	_check("heavy armour stays in the front third", stray == 0, "%d stray cells" % stray)
	var lumen := Loadouts.arm(_fitted("corvette", "lumen", 4), ShipClasses.get_def("corvette"), "lumen", 4)["grid"] as VoxelGrid
	var wright := Loadouts.arm(_fitted("corvette", "shipwrights", 4), ShipClasses.get_def("corvette"), "shipwrights", 4)["grid"] as VoxelGrid
	_check("lumen swaps cannon_s for laser_s", lumen.count_of(Blocks.CANNON_S) == 0 and wright.count_of(Blocks.CANNON_S) == 1,
			"lumen=%d wright=%d" % [lumen.count_of(Blocks.CANNON_S), wright.count_of(Blocks.CANNON_S)])
	var crane := Loadouts.arm(_fitted("frigate", "cranefolk", 4), ShipClasses.get_def("frigate"), "cranefolk", 4)["grid"] as VoxelGrid
	_check("cranefolk swap missile_m for flak_m", crane.count_of(Blocks.MISSILE_M) == 0 and crane.count_of(Blocks.FLAK_M) >= 2,
			"missile_m=%d flak_m=%d" % [crane.count_of(Blocks.MISSILE_M), crane.count_of(Blocks.FLAK_M)])
	var salv := Loadouts.arm(_fitted("corvette", "salvagers", 4), ShipClasses.get_def("corvette"), "salvagers", 4)["grid"] as VoxelGrid
	_check("salvagers swap cannon_m for missile_m", salv.count_of(Blocks.CANNON_M) == 0 and salv.count_of(Blocks.MISSILE_M) == 1)


func _test_pd_and_armor() -> void:
	var ok := true
	var why := ""
	var total := 0
	for cid: String in ["frigate", "cruiser", "capital", "freighter", "miner", "tug"]:
		var cls := ShipClasses.get_def(cid)
		var want := (Loadouts.class_row(cid).get("pd", 0) as int)
		var r := Loadouts.arm(_fitted(cid, cls.factions[0], 2), cls, cls.factions[0], 2)
		var g := r["grid"] as VoxelGrid
		var pds := _anchors(g, [Blocks.PD_S])
		total += pds.size()
		if pds.size() > want or (pds.size() < want and not _has_line(r["report"] as Array[String], "pd:")):
			ok = false
			why += " %s pd %d of %d;" % [cid, pds.size(), want]
		# Mirrored: every PD off the centre line has a partner at the mirror column, same z and face.
		for i in pds:
			var c := g.coords(i)
			var mx := g.sx - 1 - c.x
			if mx == c.x:
				continue
			var found := false
			for j in pds:
				var d := g.coords(j)
				if d.x == mx and d.z == c.z:
					found = true
			if not found:
				ok = false
				why += " %s pd %s has no mirror;" % [cid, str(c)]
	_check("PD_S placed (%d), clearance intact, mirrored, shortfalls reported" % total, ok and total > 0, why)


func _test_already_armed() -> void:
	var cls := ShipClasses.get_def("corvette")
	var armed := Loadouts.arm(_fitted("corvette", "shipwrights", 8), cls, "shipwrights", 8)
	var again := Loadouts.arm(armed["grid"] as VoxelGrid, cls, "shipwrights", 8)
	_check("arming an armed grid changes nothing and says so", _same(armed["grid"] as VoxelGrid, again["grid"] as VoxelGrid)
			and _has_line(again["report"] as Array[String], "already armed"))
	var nul := Loadouts.arm(_fitted("corvette", "shipwrights", 8), null, "", 1)
	_check("arm without a class is a copy", nul["grid"] != null and (nul["report"] as Array[String]).is_empty())


func _test_fleet_blueprint() -> void:
	var bp := Fleet.blueprint("frigate", "cranefolk", 21)
	var g := bp["grid"] as VoxelGrid
	_check("Fleet.blueprint arms the grid", g.count_of(Blocks.CANNON_S) == 2 and g.count_of(Blocks.CANNON_M) >= 1 and bp.has("loadout_report"),
			"cannon_s=%d cannon_m=%d" % [g.count_of(Blocks.CANNON_S), g.count_of(Blocks.CANNON_M)])
	var again := Fleet.blueprint("frigate", "cranefolk", 21)
	_check("Fleet.blueprint is deterministic with loadouts", _same(g, again["grid"] as VoxelGrid))


# --- raid simulation --------------------------------------------------------------------

func _test_raid_sim() -> void:
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station(Blueprints.station())
	var plain := RaidSim.defence_of(st)
	var n := plain["turrets"] as int
	_check("defence_of: turret_eq equals the turret count for laser towers", absf((plain["turret_eq"] as float) - float(n)) < 1e-3
			and absf((plain["turret_eq_each"] as float) - 1.0) < 1e-3 and (plain["shield"] as float) == 0.0,
			"turrets=%d eq=%s each=%s shield=%s" % [n, str(plain["turret_eq"]), str(plain["turret_eq_each"]), str(plain["shield"])])
	# A SHIELD_L on the station adds capacity to the defence.
	var g := st.grid
	var placed := false
	for z in range(1, g.sz - 6):
		for x in range(2, g.sx - 3):
			for y in range(0, g.sy - 3):
				if not placed and Modules.stamp(g, Vector3i(x, y, z), Blocks.SHIELD_L, 0):
					placed = true
	var shielded := RaidSim.defence_of(st)
	_check("defence_of reads the shield generator", placed and (shielded["shield"] as float) >= 4000.0 * Tuning.g().shield_mult - 1.0,
			"placed=%s shield=%s" % [str(placed), str(shielded["shield"])])
	var fixed := 0
	var not_weaker := true
	var why := ""
	for turrets: int in [1, 2, 4]:
		for pirates: int in [1, 2, 4]:
			for level: int in [0, 2]:
				var a := plain.duplicate()
				a["turrets"] = turrets
				var b := shielded.duplicate()
				b["turrets"] = turrets
				var ra := RaidSim.resolve(a, pirates, level)
				var rb := RaidSim.resolve(b, pirates, level)
				fixed += 1
				var left_a := turrets - (ra["turrets_lost"] as int)
				var left_b := turrets - (rb["turrets_lost"] as int)
				if (ra["win"] as bool and not rb["win"] as bool) or left_b < left_a \
						or ((rb["pirates_left"] as int) > (ra["pirates_left"] as int)):
					not_weaker = false
					why += " %dx%d L%d plain win=%s left=%d stolen=%d pl=%d | shield win=%s left=%d stolen=%d pl=%d;" % [turrets, pirates, level, str(ra["win"]), left_a, ra["blocks_stolen"] as int, ra["pirates_left"] as int, str(rb["win"]), left_b, rb["blocks_stolen"] as int, rb["pirates_left"] as int]
	_check("a shielded station is never weaker in the raid model (%d cases)" % fixed, not_weaker, why)
	var a1 := plain.duplicate()
	a1["turrets"] = 2
	var b1 := shielded.duplicate()
	b1["turrets"] = 2
	var r_plain := RaidSim.resolve(a1, 2, 1)
	var r_sh := RaidSim.resolve(b1, 2, 1)
	print("INFO raid 2 turrets vs 2 pirates L1: plain turrets_lost=%d seconds=%d | shield 7000 turrets_lost=%d seconds=%d shield_left=%.0f" % [
			r_plain["turrets_lost"], r_plain["seconds"], r_sh["turrets_lost"], r_sh["seconds"], r_sh["shield_left"]])
	# Stronger turrets (a mix of L weapons) kill faster than laser towers.
	var strong := plain.duplicate()
	strong["turrets"] = 2
	strong["turret_eq_each"] = 3.0
	var weak := plain.duplicate()
	weak["turrets"] = 2
	var rs := RaidSim.resolve(strong, 4, 0)
	var rw := RaidSim.resolve(weak, 4, 0)
	_check("turret strength per turret speeds the model up", (rs["seconds"] as float) < (rw["seconds"] as float) and (rs["pirates_left"] as int) <= (rw["pirates_left"] as int),
			"strong=%s weak=%s" % [str(rs["seconds"]), str(rw["seconds"])])
	# Old callers (no new keys): same numbers as before.
	var legacy := RaidSim.resolve({"turrets": 2, "unprotected_share": 1.0}, 2, 0)
	var calib := RaidSim.CALIBRATION[1]
	_check("a defence without the new keys still reproduces the calibration row 2x2",
			(legacy["win"] as bool) == (calib["win"] as bool) and 2 - (legacy["turrets_lost"] as int) == (calib["turrets_left"] as int))
	st.queue_free()


# --- timing -----------------------------------------------------------------------------

func _test_budget() -> void:
	print("--- arm time (ms, median of 5; fitter grid at the NPC voxel size) ---")
	var worst := 0.0
	for cls in ShipClasses.all():
		var fac := cls.factions[0]
		var src := _fitted(cls.id, fac, 6)
		var times: Array[float] = []
		for k in 5:
			var t0 := Time.get_ticks_usec()
			Loadouts.arm(src, cls, fac, 6)
			times.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		times.sort()
		worst = maxf(worst, times[2])
		print("BUDGET arm %-9s %-11s %7.2f ms  (%d x %d x %d)" % [cls.id, fac, times[2], src.sx, src.sy, src.sz])
	_check("arm stays under 100 ms on every class", worst < TimingCalib.limit(100.0), "worst %.1f ms" % worst)


# --- nodes ------------------------------------------------------------------------------

func _test_spawn() -> void:
	var t := Tuning.g()
	var old_scale := t.npc_turret_scale
	t.npc_turret_scale = 0.5
	var s := Loadouts.debug_spawn(_holder, "frigate", "shipwrights", Transform3D(Basis.IDENTITY, Vector3(0, 0, 2000)), 1)
	_check("debug_spawn returns an armed ship of the class", s != null and s.class_id == "frigate" and s.team == 1 and s.grid.count_of(Blocks.CANNON_S) == 2)
	var ts := s.get_node_or_null("TurretSystem") as TurretSystem
	_check("Fleet.spawn: TurretSystem with npc_turret_scale", ts != null and is_equal_approx(ts.dmg_scale, 0.5 * Loadouts.class_num("frigate", "firepower")) and ts.team == 1,
			"ts=%s" % str(ts))
	_check("Fleet.spawn: ship guns scaled by npc_gun_scale x class firepower, hull by class toughness",
			is_equal_approx(s.dmg_scale, t.npc_gun_scale * Loadouts.class_num("frigate", "firepower"))
			and is_equal_approx(s.toughness, Loadouts.class_num("frigate", "toughness")) and s.toughness > 1.0,
			"dmg %f tough %f" % [s.dmg_scale, s.toughness])
	var tug := Loadouts.debug_spawn(_holder, "tug", "cranefolk", Transform3D(Basis.IDENTITY, Vector3(0, 0, 2400)), 0)
	_check("a ship with only PD_S still gets a TurretSystem", tug.get_node_or_null("TurretSystem") != null and tug.grid.count_of(Blocks.PD_S) >= 1)
	t.npc_turret_scale = old_scale
	s.queue_free()
	tug.queue_free()
	await _ticks(2)


## Pilot ship that rotates with the AI but stands still, target body that crosses at a fixed velocity.
func _remove_all(b: Ship, ids: Array[int]) -> void:
	var cs: Array[Vector3i] = []
	for id in ids:
		var i := b.grid.cells.find(id, 0)
		while i >= 0:
			cs.append(b.grid.coords(i))
			i = b.grid.cells.find(id, i + 1)
	b.remove_cells(cs)


## A corvette with lasers AND cannons must still hit with its beams: the shared aim point sits on the target,
## not on a cannon lead point in empty space ahead of it. Live: beams on a crossing target.
func _test_laser_cannon_hull() -> void:
	var t := Tuning.g()
	var old_err := t.pirate_aim_error_deg
	t.pirate_aim_error_deg = 0.0
	var pirate := Loadouts.debug_spawn(_holder, "corvette", "pirates", Transform3D(Basis.looking_at(Vector3.BACK, Vector3.UP), Vector3(0, 0, -300)), 1)
	var has_both := pirate.grid.count_of(Blocks.CANNON_S) > 0 and Loadouts.has_lasers(pirate)
	_check("the pirate corvette carries lasers and cannons", has_both, "cannons=%d" % pirate.grid.count_of(Blocks.CANNON_S))
	_check("with beams aboard the AI does not lead for the cannons", Loadouts.g1_speed(pirate) == 0.0, "g1=%f" % Loadouts.g1_speed(pirate))
	var target := Ship.new()
	_holder.add_child(target)
	target.setup_ship(Blueprints.player(), 0)
	target.global_position = Vector3(-80, 0, 0)
	target.reset_physics_interpolation()
	var ai := PirateAI.new()
	_holder.add_child(ai)
	ai.ship = pirate
	ai.target = target
	ai.home = pirate.global_position
	ai.aggressive = true
	var hit_ticks := 0
	var fire_ticks := 0
	for k in 60 * 6:
		var phase := float(k) / 60.0
		target.linear_velocity = Vector3(40.0 if int(phase / 3.0) % 2 == 0 else -40.0, 0, 0)
		await physics_frame
		if pirate.cmd_fire:
			fire_ticks += 1
		for bm: Dictionary in pirate.beams:
			if (bm.get("hit", false) as bool) and bm.get("target") == target:
				hit_ticks += 1
				break
	_check("the beams of a laser+cannon corvette hit a crossing target", fire_ticks > 60 and hit_ticks * 2 > fire_ticks,
			"fire ticks=%d hit ticks=%d" % [fire_ticks, hit_ticks])
	t.pirate_aim_error_deg = old_err
	for n: Node in [ai, pirate, target]:
		n.queue_free()
	await _ticks(2)


func _test_lead_aim() -> void:
	var t := Tuning.g()
	var old_err := t.pirate_aim_error_deg
	t.pirate_aim_error_deg = 0.0
	var pirate := Loadouts.debug_spawn(_holder, "corvette", "shipwrights", Transform3D(Basis.looking_at(Vector3.BACK, Vector3.UP), Vector3(0, 0, -300)), 1)
	# The hull has lasers and cannons; with beams on board the AI aims at the target (see _test_laser_cannon_hull).
	# This test is about the cannon lead, so the lasers go.
	_remove_all(pirate, [Blocks.LASER_M, Blocks.LASER])
	var target := Ship.new()
	_holder.add_child(target)
	target.setup_ship(Blueprints.player(), 0)
	target.global_position = Vector3(-60, 0, 0)
	target.reset_physics_interpolation()
	var ai := PirateAI.new()
	_holder.add_child(ai)
	ai.ship = pirate
	ai.target = target
	ai.home = pirate.global_position
	ai.aggressive = true
	await _ticks(3)
	var speed := Loadouts.g1_speed(pirate)
	_check("a corvette with a cannon leads at the cannon's muzzle speed", absf(speed - 650.0) < 1.0, "speed=%f" % speed)
	var worst_miss := 0.0
	var attack_ticks := 0
	var tv := Vector3(40, 0, 0)
	for k in 90:
		# The target crosses at 40 m/s: set its velocity every tick so flight assist cannot slow it.
		target.linear_velocity = tv
		await physics_frame
		if ai.state != PirateAI.State.ATTACK:
			continue
		attack_ticks += 1
		# Fly the round the AI aims: from the pirate with its own velocity plus the muzzle speed along the aim.
		var pos := pirate.global_position
		var dir := (pirate.aim_point - pos).normalized()
		var rv := pirate.linear_velocity + dir * speed
		var miss := INF
		for i in 400:
			var tt := float(i) * 0.005
			miss = minf(miss, (pos + rv * tt).distance_to(target.com_world() + (target.linear_velocity) * tt))
		worst_miss = maxf(worst_miss, miss)
	_check("the AI attacked", attack_ticks > 30, "attack ticks=%d state=%d" % [attack_ticks, ai.state])
	# With the lead the round passes through the crossing target (ship half-length is several metres); without it
	# a 40 m/s crossing at 300 m is missed by about 18 m.
	var no_lead_miss := 40.0 * (300.0 / 650.0)
	_check("the aimed round meets the crossing target within 3 m (no lead would miss by %.0f m)" % no_lead_miss, worst_miss < 3.0, "worst miss %.2f m" % worst_miss)
	t.pirate_aim_error_deg = old_err
	# Live fire needs the projectile pool and ShipWeapons (K1/K4); report what this tree has.
	var live := Combat.current != null and Combat.current.projectile_count() >= 0 and pirate.weapons != null and pirate.weapons.groups().size() > 0
	print("INFO live cannon fire through the pools: %s" % ("available" if live else "not on this tree (K1/K4 are stubs), the aim was checked analytically"))
	for n: Node in [ai, pirate, target]:
		n.queue_free()
	await _ticks(2)


func _test_flee() -> void:
	var pirate := Loadouts.debug_spawn(_holder, "frigate", "pirates", Transform3D(Basis.looking_at(Vector3.BACK, Vector3.UP), Vector3(0, 0, -250)), 1)
	var target := Ship.new()
	_holder.add_child(target)
	target.setup_ship(Blueprints.player(), 0)
	target.reset_physics_interpolation()
	var ai := PirateAI.new()
	_holder.add_child(ai)
	ai.ship = pirate
	ai.target = target
	ai.home = pirate.global_position
	ai.aggressive = true
	await _ticks(60)
	_check("an armed pirate frigate attacks", ai.state == PirateAI.State.ATTACK or ai.state == PirateAI.State.BREAK, "state=%d" % ai.state)
	# Guns gone, turrets left: still fights.
	var guns: Array[Vector3i] = []
	for i in _anchors(pirate.grid, GUN_IDS):
		guns.append(pirate.grid.coords(i))
	var removed := pirate.remove_cells(guns)
	await _ticks(70)
	_check("guns gone but turrets left: no flight (%d guns removed)" % removed.size(), ai.state != PirateAI.State.FLEE and Modules.anchors(pirate.grid, Blocks.TURRET).size() > 0,
			"state=%d turrets=%d" % [ai.state, Modules.anchors(pirate.grid, Blocks.TURRET).size()])
	var turrets: Array[Vector3i] = []
	for i in Modules.anchors(pirate.grid, Blocks.TURRET):
		turrets.append(pirate.grid.coords(i))
	pirate.remove_cells(turrets)
	await _ticks(70)
	_check("no gun and no turret left: flee", ai.state == PirateAI.State.FLEE, "state=%d" % ai.state)
	for n: Node in [ai, pirate, target]:
		if is_instance_valid(n):
			n.queue_free()
	await _ticks(2)


## Faction ships of a patrol: hostile ones fight the player with their loadout, the others stay out of it.
func _test_hostile() -> void:
	var player := Ship.new()
	_holder.add_child(player)
	player.setup_ship(Blueprints.player(), 0)
	player.global_position = Vector3(0, 0, 0)
	player.reset_physics_interpolation()
	var hull0 := player.grid.count
	# Hostile by reputation (-50 < the hostile line).
	var st := GameState.new()
	st.reputation["shipwrights"] = -50
	st.reputation["cranefolk"] = 40
	st.reputation["lumen"] = 0
	var cases: Array[Dictionary] = [
		{"fac": "shipwrights", "cls": "corvette", "hostile": true},
		{"fac": "pirates", "cls": "corvette", "hostile": true},
		{"fac": "cranefolk", "cls": "corvette", "hostile": false},
		{"fac": "lumen", "cls": "corvette", "hostile": false},
	]
	var ships: Array[Ship] = []
	var pilots: Array[NpcPilot] = []
	for k in cases.size():
		var c := cases[k]
		var bp := Fleet.blueprint(c["cls"] as String, c["fac"] as String, 30 + k)
		var s := Fleet.spawn(_holder, bp, 0, c["fac"] as String, Transform3D(Basis.looking_at(Vector3.FORWARD, Vector3.UP), Vector3(-400 + 250.0 * k, 0, 1500)))
		var pilot := NpcPilot.new()
		s.add_child(pilot)
		pilot.setup(s, NpcPilot.Mode.PATROL, null, 5 + k)
		pilot.player = player
		pilot.state = st
		ships.append(s)
		pilots.append(pilot)
	# Far: nobody engages. 600 m is inside the engage range for the near ones only after they move.
	await _ticks(40)
	var calm := true
	for k in cases.size():
		calm = calm and not pilots[k].engaged and ships[k].team == (1 if (cases[k]["hostile"] as bool) else 0)
	_check("all patrols leave the player alone while far away (hostile ones already on team 1)", calm)
	# Bring the ships to 350 m of the player.
	for k in cases.size():
		var ang := TAU * float(k) / float(cases.size()) + 0.4
		ships[k].global_position = Vector3(cos(ang), 0.0, sin(ang)) * 350.0
		ships[k].look_at(player.global_position)
		ships[k].linear_velocity = Vector3.ZERO
		ships[k].reset_physics_interpolation()
	var fired: Array[bool] = [false, false, false, false]
	var last_hit_by_hostile := false
	for tick in 60 * 8:
		await physics_frame
		for k in cases.size():
			if ships[k].cmd_fire:
				fired[k] = true
		if player.last_hit_by == ships[0] or player.last_hit_by == ships[1]:
			last_hit_by_hostile = true
	for k in cases.size():
		var c := cases[k]
		var tag := "%s %s" % [c["fac"], c["cls"]]
		var host := c["hostile"] as bool
		_check("%s: hostile=%s engaged=%s" % [tag, str(host), str(host)], bool(pilots[k].engaged) == host and bool(pilots[k].hostile_to_player()) == host,
				"engaged=%s hostile=%s" % [str(pilots[k].engaged), str(pilots[k].hostile_to_player())])
		_check("%s: team %d, fires=%s" % [tag, 1 if host else 0, str(host)], int(ships[k].team) == (1 if host else 0) and fired[k] == host,
				"team=%d fired=%s" % [ships[k].team, str(fired[k])])
	_check("a hostile patrol hurt the player", last_hit_by_hostile or int(player.grid.count) < hull0 or float(player.hit_flash) > 0.0,
			"count=%d/%d last=%s" % [player.grid.count, hull0, str(player.last_hit_by)])
	# Away again: the ship returns to its team and stops shooting.
	for k in 2:
		ships[k].global_position = Vector3(2000, 0, 2000 + 100.0 * k)
		ships[k].reset_physics_interpolation()
	await _ticks(60)
	_check("beyond the release distance a hostile ship drops the fight and holds fire, its faction stays one team", not pilots[0].engaged and ships[0].team == 1 and not ships[0].cmd_fire)
	# An unarmed ship of a hostile faction does not attack.
	var tug_bp := Fleet.blueprint("tug", "cranefolk", 3)
	st.reputation["cranefolk"] = -80
	var tug := Fleet.spawn(_holder, tug_bp, 0, "cranefolk", Transform3D(Basis.IDENTITY, Vector3(0, 0, 200)))
	var tp := NpcPilot.new()
	tug.add_child(tp)
	tp.setup(tug, NpcPilot.Mode.CONSTRUCT, null, 1)
	tp.player = player
	tp.state = st
	await _ticks(70)
	_check("an unarmed ship of a hostile faction stays out of the fight", tp.hostile_to_player() and not tp.engaged and not tug.cmd_fire)
	for n: Node in ships:
		n.queue_free()
	tug.queue_free()
	player.queue_free()
	await _ticks(2)


## One hostile faction is one team: an engaged ship and its not-yet-engaged sister never shoot each other, and a
## faction that calms down gets team, damage scale and flight mode back. A flak-only hull never charges.
func _test_faction_team() -> void:
	var player := Ship.new()
	_holder.add_child(player)
	player.setup_ship(Blueprints.player(), 0)
	player.global_position = Vector3.ZERO
	player.reset_physics_interpolation()
	var st := GameState.new()
	st.reputation["shipwrights"] = -50
	var ships: Array[Ship] = []
	var pilots: Array[NpcPilot] = []
	for k in 2:
		var bp := Fleet.blueprint("corvette", "shipwrights", 70 + k)
		var s := Fleet.spawn(_holder, bp, 0, "shipwrights", Transform3D(Basis.looking_at(Vector3.FORWARD, Vector3.UP), Vector3(-348.0 * float(k), 0, 600.0 + 300.0 * float(k))))
		var pilot := NpcPilot.new()
		s.add_child(pilot)
		pilot.setup(s, NpcPilot.Mode.PATROL, null, 9 + k)
		pilot.player = player
		pilot.state = st
		ships.append(s)
		pilots.append(pilot)
	var scale0 := ships[0].dmg_scale
	await _ticks(40)
	_check("the sisters are on one team although only one is engaged", pilots[0].engaged and not pilots[1].engaged and ships[0].team == 1 and ships[1].team == 1,
			"engaged=%s/%s teams=%d/%d" % [str(pilots[0].engaged), str(pilots[1].engaged), ships[0].team, ships[1].team])
	var cells0 := ships[0].grid.count
	await _ticks(60 * 6)
	_check("no friendly fire inside the faction", ships[0].grid.count == cells0 or ships[0].last_hit_by == player,
			"A lost %d cells, last hit by %s" % [cells0 - ships[0].grid.count, str(ships[0].last_hit_by)])
	# The faction forgives: team, damage scale and mode come back.
	st.reputation["shipwrights"] = 40
	await _ticks(200)
	var back := true
	for k in 2:
		back = back and ships[k].team == 0 and not pilots[k].engaged and is_equal_approx(ships[k].dmg_scale, scale0)
	_check("a calmed faction returns to team 0 and its damage scale", back, "teams=%d/%d scale=%f/%f" % [ships[0].team, ships[1].team, ships[0].dmg_scale, scale0])
	_check("a calmed ship leaves combat mode", ships[0].mode == Ship.Mode.MINING, "mode=%d" % ships[0].mode)
	# A flak-only freighter does not charge.
	var fbp := Fleet.blueprint("freighter", "cranefolk", 5)
	st.reputation["cranefolk"] = -80
	var fr := Fleet.spawn(_holder, fbp, 0, "cranefolk", Transform3D(Basis.IDENTITY, Vector3(0, 0, 300)))
	var fp := NpcPilot.new()
	fr.add_child(fp)
	fp.setup(fr, NpcPilot.Mode.CONSTRUCT, null, 1)
	fp.player = player
	fp.state = st
	await _ticks(70)
	_check("a flak-only freighter of a hostile faction stays out of the fight", Loadouts.is_armed(fr) and not Loadouts.can_hit_ships(fr) and not fp.engaged and not fr.cmd_fire,
			"armed=%s hits=%s engaged=%s" % [str(Loadouts.is_armed(fr)), str(Loadouts.can_hit_ships(fr)), str(fp.engaged)])
	for n: Node in ships:
		n.queue_free()
	fr.queue_free()
	player.queue_free()
	await _ticks(2)
