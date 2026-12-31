class_name SimBench
extends RefCounted
## Engine and metrics of the headless galaxy bench (docs/plan-faction-sim.md F6). `tools/bench_galaxy.gd` is the command
## line around it, `tests/test_bench_galaxy.gd` the test. No nodes: a `GameState`, its `FactionSim`, a synthetic home.
##
## A **run** is a plain Dictionary (so hand-made logs can feed the metric functions, see the test):
##   "seed", "hours", "tick_s", "ticks", "scenario", "hash", "log_hash", "sim_hash", "wall_s",
##   "tick_ms": PackedFloat64Array (one entry per advance call),
##   "econ_ms": PackedFloat64Array (one entry per econ tick, half a sim tick after each advance; ~0 while econ_enabled is off),
##   "ends": Array of end records {"id", "kind", "attacker", "defender", "target", "t", "war": bool, "force",
##           "has_result": bool, "win": bool (the DEFENDER held, `RaidSim.resolve` semantics), "turrets_lost": int,
##           "core_lost": bool, "cmp": Dictionary (the resolve keys the result carries)},
##   "flips": Array of {"t", "system"}, "samples": Array of {"t", "power": {faction: ratio to start},
##           "power_abs": {faction: float}, "res": {faction: float}, "systems": {faction: int}, "owned_total": int,
##           "station_hp": float, "pirate_ratio": float},
##   "ticks_total", "war_ticks", "pair_war_ticks": {"a|b": int}, "cores": PackedInt32Array, "targets_pool": PackedInt32Array
##   (owned non-core systems of the territorial factions at the start), "territorial": Array of ids, "home_ref": Array of
##   {"i", "t", "size", "result"}, "violations": Array of strings, "happenings": {type: count}, "untracked_ends": int,
##   "contacts": Dictionary, "reach": Dictionary, optional "cap_ratio": {faction: fleet_cap / start power} (W15 band, see below).

## Samples of ownership, power and resources are taken this often (world seconds); the war clock runs every tick.
const SAMPLE_S := 60.0
const ATTACK_KINDS: Array[int] = [SimEvent.Kind.BORDER_ATTACK, SimEvent.Kind.COUNTER, SimEvent.Kind.NEST_STRIKE]
## W4b counts a faction only with at least this many border defences pooled over the seeds (a rate of 7 events is noise).
const DEF_MIN_N := 20.0
const KIND_KEYS: Array[String] = ["pirate_raid", "border_attack", "counter", "nest_strike", "expand", "home_raid", "home_siege"]
const RESOLVE_KEYS: Array[String] = ["win", "turrets_lost", "core_lost", "loot_frac", "blocks_stolen"]
const MAX_VIOLATIONS := 24


# --- synthetic home ---------------------------------------------------------------------------------

## `RaidSim.defence_of` shape for a home with `turrets` laser_m turrets (turret_eq = turrets) and, with `shield`, a
## SHIELD_L generator's capacity (data/combat/shields/shield_l.tres). `unprotected_share` 0.5 only scales loot.
static func home_defence(turrets: int, shield: bool) -> Dictionary:
	var cap := 0.0
	if shield:
		var def := load("res://data/combat/shields/shield_l.tres") as ShieldDef
		cap = def.capacity if def != null else 4000.0
	var cells: Array[Vector3i] = []
	for i in turrets:
		cells.append(Vector3i(i, 0, 0))
	return {"turrets": turrets, "turret_cells": cells, "unprotected_share": 0.5, "turret_eq": float(turrets),
		"turret_eq_each": 1.0, "shield": cap}


## The home raid sequence of decision 6 through `RaidSim.resolve` directly: raid i resolves at `raid_first_time +
## raid_warn_time + i x (raid_interval + raid_warn_time)`, size `RaidDirector.wave_size(i)`; only those whose tick
## boundary lies inside `hours`. Every raid meets the restored defence, so the results are a function of the size.
static func home_reference(defence: Dictionary, hours: float, level: int) -> Array[Dictionary]:
	var tu := Tuning.g()
	var out: Array[Dictionary] = []
	var total := hours * 3600.0
	var by_size := {}
	var i := 0
	while true:
		var t := tu.raid_first_time + tu.raid_warn_time + float(i) * (tu.raid_interval + tu.raid_warn_time)
		if ceilf(t / tu.sim_tick_s) * tu.sim_tick_s > total + 0.001:
			break
		var n := RaidDirector.wave_size(i)
		if not by_size.has(n):
			by_size[n] = RaidSim.resolve(defence, n, level)
		out.append({"i": i, "t": t, "size": n, "result": by_size[n]})
		i += 1
	return out


# --- decision 1a: reachability of war ---------------------------------------------------------------

## Hours until a pair's relation, starting at `r0` and drifting `d rel = k x (start - rel) - pressure`, reaches
## `war_at`; 0 when it starts at or below, INF when the equilibrium stays above.
static func hours_to_war(r0: float, start: float, pressure: float, k: float, war_at: float) -> float:
	if r0 <= war_at:
		return 0.0
	var eq := start - pressure / k
	if eq >= war_at:
		return INF
	return -log((war_at - eq) / (r0 - eq)) / k


## The reachability rule of decision 1a for the contacts of `sim` (call on a fresh simulation): per territorial faction
## the best contact pair, whether war is reached within `war_reach_h` from the start value and from `truce_rel`.
## Returns {"ok": bool, "factions": {id: {"ok", "pair", "h_start", "h_truce", "lanes", "hops"}}}.
static func reachability(sim: FactionSim) -> Dictionary:
	var tu := Tuning.g()
	var per := {}
	var all_ok := true
	var ids: Array[String] = []
	for k: Variant in sim.factions:
		var d := Factions.get_def(str(k))
		if d != null and d.sim_role == "territorial":
			ids.append(str(k))
	ids.sort()
	for f in ids:
		var best := {"ok": false, "pair": "", "h_start": INF, "h_truce": INF, "lanes": 0, "hops": 99}
		var best_score := INF
		var keys: Array = sim.contacts.keys()
		keys.sort()
		for k: Variant in keys:
			var ab := str(k).split("|")
			if ab[0] != f and ab[1] != f:
				continue
			var c := sim.contacts[k] as Dictionary
			var lanes := c["lanes"] as int
			var pressure := tu.rel_border_per_h * float(mini(lanes, tu.rel_border_cap)) if lanes > 0 else tu.rel_contact_per_h
			var start := _start_relation(ab[0], ab[1])
			var h0 := hours_to_war(start, start, pressure, tu.rel_relax_k, tu.war_at)
			var h1 := hours_to_war(tu.truce_rel, start, pressure, tu.rel_relax_k, tu.war_at)
			var score := maxf(h0, h1)
			if score < best_score:
				best_score = score
				best = {"ok": h0 <= tu.war_reach_h and h1 <= tu.war_reach_h, "pair": str(k), "h_start": h0, "h_truce": h1,
					"lanes": lanes, "hops": c["hops"] as int}
		per[f] = best
		if not (best["ok"] as bool):
			all_ok = false
	return {"ok": all_ok, "factions": per}


static func _start_relation(a: String, b: String) -> float:
	var da := Factions.get_def(a)
	var db := Factions.get_def(b)
	if da == null or db == null or da.hostile or db.hostile or da.sim_role == "raider" or db.sim_role == "raider":
		return -100.0
	return clampf(0.5 * (float(da.relations.get(b, 0) as int) + float(db.relations.get(a, 0) as int)), -100.0, 100.0)


# --- the run ------------------------------------------------------------------------------------------

static func _mix_text(acc: int, text: String) -> int:
	var a := acc
	for i in text.length():
		a = Galaxy.mix(a, text.unicode_at(i))
	return Galaxy.mix(a, text.length())


static func _is_builder(faction_id: String) -> bool:
	if faction_id == "":
		return false
	var d := Factions.get_def(faction_id)
	return d != null and not d.hostile and d.sim_role != "raider"


static func _violate(run: Dictionary, text: String) -> void:
	var v := run["violations"] as Array
	if v.size() < MAX_VIOLATIONS:
		v.append(text)


## Advances `hours` game hours of seed `seed_value` in `sim_tick_s` steps. `home` turrets, `shield` SHIELD_L,
## `hostile` = id of a faction the player is held hostile to from hour 0 ("" = neutral player). The player is away from
## every system (`player_system` -1), the sim models the pirate raids on the home itself (`home_external` false).
## `sim_hook` (tests): called with the fresh simulation, returns the one to run (a scripted stand-in).
static func run(seed_value: int, hours: float, home: int, shield: bool, hostile: String, sim_hook := Callable()) -> Dictionary:
	var wall0 := Time.get_ticks_usec()
	var tu := Tuning.g()
	var state := GameState.new_game(seed_value)
	var sim := state.sim
	if sim_hook.is_valid():
		sim = sim_hook.call(sim) as FactionSim
		state.sim = sim
	var g := state.galaxy
	var tick_s := tu.sim_tick_s
	var steps := int(roundf(hours * 3600.0 / tick_s))
	var defs := Factions.all()
	var territorial: Array[String] = []
	for d in defs:
		if d.sim_role == "territorial":
			territorial.append(d.id)
	territorial.sort()
	var cores := PackedInt32Array()
	var core_owner := {}
	var pool := PackedInt32Array()
	for s in g.systems:
		if s.type == SystemInfo.Type.FACTION_CORE:
			cores.append(s.id)
			core_owner[s.id] = s.faction
		elif territorial.has(s.faction) and s.type != SystemInfo.Type.HOME:
			pool.append(s.id)
	var defence := home_defence(home, shield)
	var level := 0
	var run_d := {"seed": seed_value, "hours": hours, "tick_s": tick_s, "ticks": steps,
		"scenario": SimWindows.scenario_of(home, shield, hostile), "tick_ms": PackedFloat64Array(), "econ_ms": PackedFloat64Array(), "ends": [], "flips": [],
		"samples": [], "ticks_total": 0, "war_ticks": 0, "pair_war_ticks": {}, "cores": cores, "targets_pool": pool,
		"territorial": territorial, "violations": [], "happenings": {}, "untracked_ends": 0, "siege_started": 0, "owners": PackedStringArray(), "flip_seen": 0, "contacts": sim.contacts.duplicate(true),
		"reach": reachability(sim), "home_ref": home_reference(defence, hours, level)}
	var seen := {}
	var log_hash := Galaxy.mix(seed_value, 0xBE7C)
	var rep := {}
	for d in defs:
		if not d.hostile:
			rep[d.id] = state.rep(d.id)
	var sample_every := maxi(1, roundi(SAMPLE_S / tick_s))
	var start_power := {}
	for k: Variant in sim.factions:
		start_power[str(k)] = maxf((sim.factions[k] as FactionState).start_power, 0.0001)
	var cap_ratio := {}
	for f in territorial:
		cap_ratio[f] = Factions.get_def(f).fleet_cap / (start_power[f] as float)
	run_d["cap_ratio"] = cap_ratio
	_sample(run_d, sim, start_power, territorial, 0.0)
	_check_flips(run_d, g)
	var pair_keys: Array[String] = []
	for i in territorial.size():
		for j in range(i + 1, territorial.size()):
			pair_keys.append(FactionSim.pair_key(territorial[i], territorial[j]))
	var home_owner := g.systems[g.home_id].faction
	var tick_ms := run_d["tick_ms"] as PackedFloat64Array
	var econ_ms := run_d["econ_ms"] as PackedFloat64Array
	for step in steps:
		var now := float(step + 1) * tick_s
		if hostile != "":
			state.reputation[hostile] = -60
			rep[hostile] = -60
		var ctx := {"home_defence": home_defence(home, shield), "home_external": false, "player_system": -1,
			"rep": rep.duplicate(), "pirate_level": level}
		var t0 := Time.get_ticks_usec()
		var happenings := sim.advance(now, ctx)
		tick_ms.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		# The econ tick falls half a sim tick after the sim tick and has its own timing: W17 stays the faction sim.
		var e0 := Time.get_ticks_usec()
		sim.econ_tick({"now": now + 0.5 * tick_s, "home_offers": {}})
		econ_ms.append(float(Time.get_ticks_usec() - e0) / 1000.0)
		run_d["ticks_total"] = (run_d["ticks_total"] as int) + 1
		for e in sim.events:
			if not seen.has(e.id):
				seen[e.id] = e
		var wars_now := sim.wars().size() > 0
		if wars_now:
			run_d["war_ticks"] = (run_d["war_ticks"] as int) + 1
		var pw := run_d["pair_war_ticks"] as Dictionary
		for pk in pair_keys:
			var ab := pk.split("|")
			if sim.at_war(ab[0], ab[1]):
				pw[pk] = (pw.get(pk, 0) as int) + 1
		for h in happenings:
			log_hash = _hash_happening(log_hash, h)
			var typ := str(h.get("type", ""))
			var hc := run_d["happenings"] as Dictionary
			hc[typ] = (hc.get(typ, 0) as int) + 1
			var ev := seen.get(h.get("event", -1)) as SimEvent
			match typ:
				"start":
					if ev != null and ev.kind == SimEvent.Kind.HOME_SIEGE:
						run_d["siege_started"] = (run_d["siege_started"] as int) + 1
					if ev != null and ATTACK_KINDS.has(ev.kind) and not sim.at_war(ev.attacker, ev.defender):
						_violate(run_d, "t=%.0f attack %s by %s on %s while not at war (state %d)" % [sim.t, SimEvent.KIND_NAME[ev.kind], ev.attacker, ev.defender, sim.rel_state(ev.attacker, ev.defender)])
				"end":
					if ev == null:
						run_d["untracked_ends"] = (run_d["untracked_ends"] as int) + 1
						_violate(run_d, "t=%.0f end happening of event %s has no event object in sim.events" % [sim.t, str(h.get("event", -1))])
					else:
						var rec := end_record(ev, sim.t, wars_now)
						(run_d["ends"] as Array).append(rec)
						_check_end(run_d, ev)
				"flip":
					(run_d["flips"] as Array).append({"t": sim.t, "system": h.get("system", -1) as int})
		if (step + 1) % sample_every == 0:
			_sample(run_d, sim, start_power, territorial, sim.t)
			_check_world(run_d, g, cores, core_owner, territorial, home_owner)
			_check_flips(run_d, g)
	_check_flips(run_d, g)
	run_d["tick_ms"] = tick_ms
	run_d["econ_ms"] = econ_ms
	run_d["log_hash"] = log_hash
	run_d["sim_hash"] = sim.fingerprint()
	run_d["hash"] = Galaxy.mix(log_hash, run_d["sim_hash"] as int)
	run_d["wall_s"] = float(Time.get_ticks_usec() - wall0) / 1.0e6
	return run_d


static func _hash_happening(acc: int, h: Dictionary) -> int:
	var a := acc
	a = _mix_text(a, str(h.get("type", "")))
	a = Galaxy.mix(a, h.get("event", -1) as int)
	a = Galaxy.mix(a, h.get("system", -1) as int)
	a = _mix_text(a, str(h.get("attacker", "")))
	a = _mix_text(a, str(h.get("defender", "")))
	return _mix_text(a, str(h.get("text", "")))


## End record of a finished event (see the run format).
static func end_record(ev: SimEvent, t: float, war: bool) -> Dictionary:
	var r := ev.result
	var cmp := {}
	for k in RESOLVE_KEYS:
		if r.has(k):
			cmp[k] = r[k]
	return {"id": ev.id, "kind": ev.kind, "attacker": ev.attacker, "defender": ev.defender, "target": ev.target,
		"t": ev.t_end if ev.t_end > 0.0 else t, "war": war, "force": ev.force.duplicate(), "has_result": r.has("win"),
		"win": r.get("win", false) as bool, "turrets_lost": int(r.get("turrets_lost", 0) as float),
		"core_lost": r.get("core_lost", false) as bool, "cmp": cmp}


## Survivors never exceed what was sent (per class), when the result carries them.
static func _check_end(run: Dictionary, ev: SimEvent) -> void:
	var left: Variant = ev.result.get("attackers_left")
	if not (left is Dictionary):
		return
	for k: Variant in left as Dictionary:
		var sent := float(ev.force.get(k, 0) as float)
		if float((left as Dictionary)[k] as float) > sent + 0.001:
			_violate(run, "event %d: %s survivors %s > sent %s" % [ev.id, str(k), str((left as Dictionary)[k]), str(sent)])


static func _sample(run: Dictionary, sim: FactionSim, start_power: Dictionary, territorial: Array[String], t: float) -> void:
	var power := {}
	var power_abs := {}
	var res := {}
	var systems := {}
	for f in territorial:
		var st := sim.faction_state(f)
		power[f] = st.power() / (start_power[f] as float)
		power_abs[f] = st.power()
		res[f] = st.resources
		systems[f] = 0
	var owned := 0
	var hp := 0.0
	for s in sim.galaxy.systems:
		if systems.has(s.faction):
			systems[s.faction] = (systems[s.faction] as int) + 1
		if _is_builder(s.faction):
			owned += 1
		if s.id < sim.records.size():
			hp += sim.records[s.id].station_hp
	var pr := 1.0
	var pst := sim.faction_state("pirates")
	if pst != null:
		pr = pst.power() / (start_power["pirates"] as float)
	(run["samples"] as Array).append({"t": t, "power": power, "power_abs": power_abs, "res": res, "systems": systems,
		"owned_total": owned, "station_hp": hp / maxf(float(sim.galaxy.systems.size()), 1.0), "pirate_ratio": pr})


## Invariants of the plan's F6 test list that read the world: cores keep their owner, every territorial faction keeps
## >= faction_min_systems, pirates own only nests, the home is never captured.
static func _check_world(run: Dictionary, g: Galaxy, cores: PackedInt32Array, core_owner: Dictionary, territorial: Array[String], home_owner: String) -> void:
	var t := ((run["samples"] as Array).back() as Dictionary)["t"] as float
	for c in cores:
		if g.systems[c].faction != (core_owner[c] as String):
			_violate(run, "t=%.0f core %d flipped to '%s'" % [t, c, g.systems[c].faction])
	var counts := {}
	for s in g.systems:
		counts[s.faction] = (counts.get(s.faction, 0) as int) + 1
		if s.faction == "pirates" and s.type != SystemInfo.Type.PIRATE_NEST:
			_violate(run, "t=%.0f pirates own non-nest system %d" % [t, s.id])
	for f in territorial:
		if (counts.get(f, 0) as int) < Tuning.g().faction_min_systems:
			_violate(run, "t=%.0f %s owns %d systems" % [t, f, counts.get(f, 0)])
	if g.systems[g.home_id].faction != home_owner:
		_violate(run, "t=%.0f the home system changed owner" % t)


## Ownership against the flip log: every system whose owner changed since the last call needs a "flip" happening for it.
static func _check_flips(run: Dictionary, g: Galaxy) -> void:
	var prev := run["owners"] as PackedStringArray
	var flips := run["flips"] as Array
	var flipped := {}
	for i in range(run["flip_seen"] as int, flips.size()):
		flipped[(flips[i] as Dictionary)["system"] as int] = true
	run["flip_seen"] = flips.size()
	var now := PackedStringArray()
	for s in g.systems:
		now.append(s.faction)
		if prev.size() > s.id and prev[s.id] != s.faction and not flipped.has(s.id):
			_violate(run, "system %d changed owner %s -> %s without a flip happening" % [s.id, prev[s.id], s.faction])
	run["owners"] = now


# --- metrics ---------------------------------------------------------------------------------------------

static func _pct(num: float, den: float) -> float:
	return 100.0 * num / den if den > 0.0 else NAN


## Per-seed scalars (NAN = no data) and the counts the pooled metrics sum. Keys `def_n|<faction>` / `def_win|<faction>`
## count border attacks on (defence wins in) that faction's systems; `ev|<kind>|<faction>` counts ended events.
static func seed_metrics(run: Dictionary) -> Dictionary:
	var tu := Tuning.g()
	var hours := run["hours"] as float
	var ends := run["ends"] as Array
	var m := {}
	var raid_n := 0
	var raid_aw := 0
	var border_n := 0
	var border_aw := 0
	var war_attacks := 0
	var raids := 0
	var home_n := 0
	var home_held := 0
	var home_core := 0
	var home_tl := 0
	var siege_n := 0
	var siege_ended := 0
	var siege_held := 0
	var siege_core := 0
	var siege_tl := 0
	var attacked := {}
	var home_raids: Array[Dictionary] = []
	for e: Variant in ends:
		var d := e as Dictionary
		var kind := d["kind"] as int
		var att := str(d["attacker"])
		var key := "ev|%s|%s" % [KIND_KEYS[kind], att]
		m[key] = (m.get(key, 0) as int) + 1
		var has := d["has_result"] as bool
		var attacker_won := has and not (d["win"] as bool)
		match kind:
			SimEvent.Kind.PIRATE_RAID:
				raids += 1
				attacked[d["target"] as int] = true
				if has:
					raid_n += 1
					raid_aw += 1 if attacker_won else 0
			SimEvent.Kind.BORDER_ATTACK, SimEvent.Kind.COUNTER, SimEvent.Kind.NEST_STRIKE:
				attacked[d["target"] as int] = true
				if d["war"] as bool:
					war_attacks += 1
				if kind == SimEvent.Kind.BORDER_ATTACK and has:
					border_n += 1
					border_aw += 1 if attacker_won else 0
					var def := str(d["defender"])
					if def != "":
						m["def_n|" + def] = (m.get("def_n|" + def, 0) as int) + 1
						m["def_win|" + def] = (m.get("def_win|" + def, 0) as int) + (0 if attacker_won else 1)
			SimEvent.Kind.HOME_RAID:
				home_raids.append(d)
				if has:
					home_n += 1
					home_held += 1 if (d["win"] as bool) else 0
					home_core += 1 if (d["core_lost"] as bool) else 0
					home_tl += d["turrets_lost"] as int
			SimEvent.Kind.HOME_SIEGE:
				siege_ended += 1
				if has:
					siege_n += 1
					siege_held += 1 if (d["win"] as bool) else 0
					siege_core += 1 if (d["core_lost"] as bool) else 0
					siege_tl += d["turrets_lost"] as int
	m["pirate_raids_per_h"] = float(raids) / hours
	var war_h := float(run["war_ticks"] as int) * (run["tick_s"] as float) / 3600.0
	m["faction_attacks_per_war_h"] = float(war_attacks) / war_h if war_h > 0.0 else NAN
	m["war_share_pct"] = _pct(float(run["war_ticks"] as int), float(run["ticks_total"] as int))
	m["raid_n"] = raid_n
	m["raid_att_wins"] = raid_aw
	m["border_n"] = border_n
	m["border_att_wins"] = border_aw
	# flips
	var flips := run["flips"] as Array
	var per_sys := {}
	var last_t := {}
	var in_protect := 0
	var core_flips := 0
	var core_set := run["cores"] as PackedInt32Array
	for f: Variant in flips:
		var d := f as Dictionary
		var sid := d["system"] as int
		per_sys[sid] = (per_sys.get(sid, 0) as int) + 1
		var t := d["t"] as float
		if last_t.has(sid) and t - (last_t[sid] as float) < SimTerritory.protect_h() * 3600.0 - 0.001:
			in_protect += 1
		last_t[sid] = t
		if core_set.has(sid):
			core_flips += 1
	var max_f := 0
	for k: Variant in per_sys:
		max_f = maxi(max_f, per_sys[k] as int)
	m["flips"] = flips.size()
	m["flips_per_h"] = float(flips.size()) / hours
	m["max_flips_one_system"] = max_f
	m["flips_in_protect"] = in_protect
	m["cores_flipped"] = core_flips
	var targets := run["targets_pool"] as PackedInt32Array
	var hit := 0
	for sid in targets:
		if attacked.has(sid):
			hit += 1
	m["attacked_share_pct"] = _pct(float(hit), float(targets.size()))
	# samples
	var samples := run["samples"] as Array
	var terr := run["territorial"] as Array
	var cap_ratio := run.get("cap_ratio", {}) as Dictionary
	var viol := 0
	var band_in := 0
	var band_n := 0
	var dom := 0
	var out_range := 0
	var pr_min := INF
	var pr_max := -INF
	var hp_sum := 0.0
	var stuck := {}
	var stuck_max := 0
	for s: Variant in samples:
		var sd := s as Dictionary
		var power := sd["power"] as Dictionary
		var pabs := sd["power_abs"] as Dictionary
		var res := sd["res"] as Dictionary
		var systems := sd["systems"] as Dictionary
		var lo := INF
		var hi := 0.0
		for f: Variant in terr:
			if (systems[f] as int) < tu.faction_min_systems:
				viol += 1
			var r := power[f] as float
			band_n += 1
			# W15, cap-aware (S5, decisions.md 2026-12-12): the top of the band is the larger of 2.5 x start and the faction's fleet cap
			# (a faction that grew to the cap the sim allows is not out of band for it); same rule as `LabSoak.band_cap_ok`.
			band_in += 1 if (r >= 0.4 and r <= maxf(2.5, cap_ratio.get(f, 0.0) as float) + 1.0e-9) else 0
			lo = minf(lo, pabs[f] as float)
			hi = maxf(hi, pabs[f] as float)
			var rv := res[f] as float
			if rv < 0.0 or rv > tu.res_cap + 0.001:
				out_range += 1
			if rv <= 0.0:
				stuck[f] = (stuck.get(f, 0) as int) + 1
				stuck_max = maxi(stuck_max, stuck[f] as int)
			else:
				stuck[f] = 0
		if not terr.is_empty() and (lo <= 0.0 or hi / lo > 3.0):
			dom += 1
		var pr := sd["pirate_ratio"] as float
		pr_min = minf(pr_min, pr)
		pr_max = maxf(pr_max, pr)
		hp_sum += sd["station_hp"] as float
	m["min_systems_violations"] = viol
	m["faction_band_pct"] = _pct(float(band_in), float(band_n))
	m["dominance_pct"] = _pct(float(dom), float(samples.size()))
	m["resources_out_of_range"] = out_range
	m["resources_stuck_max_h"] = float(stuck_max) * SAMPLE_S / 3600.0
	m["pirate_power_ratio_min"] = pr_min if not samples.is_empty() else NAN
	m["pirate_power_ratio_max"] = pr_max if not samples.is_empty() else NAN
	m["station_hp_mean"] = hp_sum / float(samples.size()) if not samples.is_empty() else NAN
	if samples.size() >= 2:
		m["owned_total_pct"] = _pct(float((samples.back() as Dictionary)["owned_total"] as int), float((samples[0] as Dictionary)["owned_total"] as int))
	else:
		m["owned_total_pct"] = NAN
	# home
	m["home_raid_n"] = home_n
	m["home_raid_held"] = home_held
	m["home_raid_core_lost"] = home_core
	m["home_raid_turrets_lost"] = home_tl
	# every siege counts, also one that ended without a result or is still running: ended or started, whichever is more
	var siege_all := maxi(siege_ended, run.get("siege_started", 0) as int)
	m["siege_n"] = siege_n
	m["siege_all"] = siege_all
	m["siege_per_h"] = float(siege_all) / hours
	m["siege_held"] = siege_held
	m["siege_core_lost"] = siege_core
	m["siege_turrets_lost"] = siege_tl
	var ref := run["home_ref"] as Array
	var compared := 0
	var same := 0
	var size_bad := 0
	for i in mini(home_raids.size(), ref.size()):
		var rd := (ref[i] as Dictionary)
		var ed := home_raids[i]
		var fr := ed["force"] as Dictionary
		if fr.has("raider") and (fr["raider"] as int) != (rd["size"] as int):
			size_bad += 1
		var cmp := ed["cmp"] as Dictionary
		compared += 1
		var rres := rd["result"] as Dictionary
		var ok := true
		# every key the reference carries must be in the sim's result too: a missing key is a mismatch (W10)
		for k in RESOLVE_KEYS:
			if not rres.has(k):
				continue
			if not cmp.has(k):
				ok = false
				continue
			var a: Variant = cmp[k]
			var b: Variant = rres[k]
			if a is bool or b is bool:
				if (a as bool) != (b as bool):
					ok = false
			elif not is_equal_approx(a as float, b as float):
				ok = false
		same += 1 if ok else 0
	m["home_ref_compared"] = compared
	m["home_ref_identical"] = same
	m["home_cadence_diff"] = absi(home_raids.size() - ref.size()) + size_bad
	var ref_held := 0
	for r: Variant in ref:
		var rr := (r as Dictionary)["result"] as Dictionary
		ref_held += 1 if (rr["win"] as bool) else 0
	m["home_ref_n"] = ref.size()
	m["home_ref_held"] = ref_held
	# ticks and wall time
	var ticks := run["tick_ms"] as PackedFloat64Array
	m["tick_p50_ms"] = percentile(ticks, 0.5)
	m["tick_p95_ms"] = percentile(ticks, 0.95)
	m["tick_max_ms"] = percentile(ticks, 1.0)
	m["wall_s"] = run.get("wall_s", NAN) as float
	return m


## `q` quantile (0..1, nearest rank) of the values; NAN when empty.
static func percentile(values: PackedFloat64Array, q: float) -> float:
	if values.is_empty():
		return NAN
	var s := values.duplicate()
	s.sort()
	return s[clampi(int(ceilf(q * float(s.size()))) - 1, 0, s.size() - 1)]


## Median ignoring NAN; NAN when nothing is left.
static func median(values: Array) -> float:
	var v := PackedFloat64Array()
	for x: Variant in values:
		var f := x as float
		if not is_nan(f):
			v.append(f)
	if v.is_empty():
		return NAN
	v.sort()
	var n := v.size()
	return v[n / 2] if n % 2 == 1 else 0.5 * (v[n / 2 - 1] + v[n / 2])


static func _col(sms: Array[Dictionary], key: String) -> Array:
	var out: Array = []
	for m in sms:
		out.append(m.get(key, NAN))
	return out


static func _sum(sms: Array[Dictionary], key: String) -> float:
	var s := 0.0
	for m in sms:
		s += float(m.get(key, 0) as float)
	return s


static func _ext(values: Array, want_min: bool) -> float:
	var best := NAN
	for x: Variant in values:
		var f := x as float
		if is_nan(f):
			continue
		if is_nan(best) or (f < best if want_min else f > best):
			best = f
	return best


## The pooled metrics `SimWindows` rows read (names there), over the runs of one scenario.
static func pool(runs: Array[Dictionary], min_def_n := DEF_MIN_N) -> Dictionary:
	var sms: Array[Dictionary] = []
	var ticks := PackedFloat64Array()
	for r in runs:
		sms.append(seed_metrics(r))
		ticks.append_array(r["tick_ms"] as PackedFloat64Array)
	var p := {}
	p["pirate_raids_per_h_median"] = median(_col(sms, "pirate_raids_per_h"))
	p["faction_attacks_per_war_h_median"] = median(_col(sms, "faction_attacks_per_war_h"))
	p["war_share_pct_min_seed"] = _ext(_col(sms, "war_share_pct"), true)
	p["war_share_pct_max_seed"] = _ext(_col(sms, "war_share_pct"), false)
	p["attacker_win_pct_raid"] = _pct(_sum(sms, "raid_att_wins"), _sum(sms, "raid_n"))
	p["attacker_win_pct_border"] = _pct(_sum(sms, "border_att_wins"), _sum(sms, "border_n"))
	var rates: Array = []
	for m in sms:
		for k: Variant in m:
			if str(k).begins_with("def_n|"):
				var f := str(k).substr(6)
				if not rates.has(f):
					rates.append(f)
	var lo := NAN
	var hi := NAN
	var counted := 0
	for f: Variant in rates:
		var n := _sum(sms, "def_n|" + str(f))
		if n < min_def_n:
			continue   # fewer border defences than this is no rate (cranefolk: 100 % of 7)
		var w := 100.0 * _sum(sms, "def_win|" + str(f)) / n
		lo = w if is_nan(lo) else minf(lo, w)
		hi = w if is_nan(hi) else maxf(hi, w)
		counted += 1
		p["defender_win_pct|" + str(f)] = w
		p["defender_n|" + str(f)] = n
	p["defender_win_spread_pts"] = hi - lo if counted >= 1 else NAN
	p["flips_per_h_median"] = median(_col(sms, "flips_per_h"))
	p["flips_min_seed"] = _ext(_col(sms, "flips"), true)
	p["max_flips_one_system_max_seed"] = _ext(_col(sms, "max_flips_one_system"), false)
	p["flips_in_protect_total"] = _sum(sms, "flips_in_protect")
	p["attacked_share_pct_median"] = median(_col(sms, "attacked_share_pct"))
	p["cores_flipped_total"] = _sum(sms, "cores_flipped")
	p["min_systems_violations_total"] = _sum(sms, "min_systems_violations")
	p["owned_total_pct_min_seed"] = _ext(_col(sms, "owned_total_pct"), true)
	p["owned_total_pct_max_seed"] = _ext(_col(sms, "owned_total_pct"), false)
	p["home_cadence_diff_total"] = _sum(sms, "home_cadence_diff")
	p["sieges_total"] = _sum(sms, "siege_all")
	p["home_ref_identical_pct"] = _pct(_sum(sms, "home_ref_identical"), _sum(sms, "home_ref_compared"))
	p["raid_held_pct"] = _pct(_sum(sms, "home_raid_held"), _sum(sms, "home_raid_n"))
	p["raid_held_pct_ref"] = _pct(_sum(sms, "home_ref_held"), _sum(sms, "home_ref_n"))
	p["raid_held_pct_vs_ref"] = absf((p["raid_held_pct"] as float) - (p["raid_held_pct_ref"] as float))
	p["raid_core_lost_pct"] = _pct(_sum(sms, "home_raid_core_lost"), _sum(sms, "home_raid_n"))
	p["raid_turrets_lost_per_attack"] = _sum(sms, "home_raid_turrets_lost") / maxf(_sum(sms, "home_raid_n"), 1.0)
	p["siege_core_lost_total"] = _sum(sms, "siege_core_lost")
	p["sieges_per_h_median"] = median(_col(sms, "siege_per_h"))
	p["siege_held_pct"] = _pct(_sum(sms, "siege_held"), _sum(sms, "siege_n"))
	p["siege_turrets_lost_per_attack"] = _sum(sms, "siege_turrets_lost") / maxf(_sum(sms, "siege_n"), 1.0)
	p["pirate_power_ratio_min_seed"] = _ext(_col(sms, "pirate_power_ratio_min"), true)
	p["pirate_power_ratio_max_seed"] = _ext(_col(sms, "pirate_power_ratio_max"), false)
	p["station_hp_mean_min_seed"] = _ext(_col(sms, "station_hp_mean"), true)
	p["faction_band_pct_median"] = median(_col(sms, "faction_band_pct"))
	p["dominance_pct_median"] = median(_col(sms, "dominance_pct"))
	p["resources_out_of_range_total"] = _sum(sms, "resources_out_of_range")
	p["resources_stuck_max_h"] = _ext(_col(sms, "resources_stuck_max_h"), false)
	p["tick_p50_ms"] = percentile(ticks, 0.5)
	p["tick_p95_ms"] = percentile(ticks, 0.95)
	p["tick_max_ms"] = percentile(ticks, 1.0)
	p["wall_s_max_seed"] = _ext(_col(sms, "wall_s"), false)
	return p
