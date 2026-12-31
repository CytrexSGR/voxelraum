class_name RaidSim
extends RefCounted
## A raid on the home station as numbers, for the time the player is away (docs/plan-world-1.md decision 3).
## Deterministic 1 s step model: pirates arrive `sim_stagger_s` apart; all turrets focus the first arrived pirate
## that still lives; each pirate fires at one standing turret (round robin); with no turret left they siege
## the core and steal blocks until `sim_siege_s` is over or the core falls. Knobs: Tuning group "World", fitted to
## live raids by `tests/test_raid.gd --only=fit` against `CALIBRATION`.

## Live measurements of the merged Build 2 tree (`tests/test_raid.gd --only=calibrate`, 3 real-time runs per
## case, big test station with `turrets` turrets): did the turrets break the wave (majority of the runs), how many
## turrets were left (median over the won runs), was the core lost (majority of the runs). Rows 4x2 and 4x4 are pooled
## from the review re-measurement (HEAD, 11 + 4 and 3 more runs, see decisions.md); the live outcome of 4x4 is a
## distribution (about 4 wins in 5), the model takes its mode. The model must reproduce them (`tests/test_offscreen.gd`).
const CALIBRATION: Array[Dictionary] = [
	{"turrets": 2, "pirates": 1, "win": true, "turrets_left": 2, "core_lost": false},
	{"turrets": 2, "pirates": 2, "win": true, "turrets_left": 1, "core_lost": false},
	{"turrets": 2, "pirates": 4, "win": false, "turrets_left": 0, "core_lost": true},
	{"turrets": 4, "pirates": 1, "win": true, "turrets_left": 4, "core_lost": false},
	{"turrets": 4, "pirates": 2, "win": true, "turrets_left": 4, "core_lost": false},
	{"turrets": 4, "pirates": 4, "win": true, "turrets_left": 2, "core_lost": false},
]

const MAX_SECONDS := 3600

## What the station has against a raid: {"turrets": n, "turret_cells": Array[Vector3i] (outermost first),
## "unprotected_share": float, "turret_eq": strength of its auto weapons in units of one laser_m,
## "turret_eq_each": that per turret (callers that drop lost turrets from "turrets" keep the mix),
## "shield": capacity of its shield generators} (the last three from `Weapons.body_strength`, Combat 2).
static func defence_of(station: VoxelBody) -> Dictionary:
	var g := station.grid
	var core := Theft.core_cell(station)
	var keyed: Array = []
	for k in Modules.anchors(g, Blocks.TURRET):
		var c := g.coords(k)
		keyed.append([(c - core).length_squared(), k, c])
	keyed.sort_custom(func(p: Array, q: Array) -> bool:
		if (p[0] as int) != (q[0] as int):
			return (p[0] as int) > (q[0] as int)
		return (p[1] as int) < (q[1] as int))
	var cells: Array[Vector3i] = []
	for e: Array in keyed:
		cells.append(e[2] as Vector3i)
	var strength := Weapons.body_strength(station)
	return {"turrets": cells.size(), "turret_cells": cells, "unprotected_share": Theft.unprotected_share(station),
		"turret_eq": strength["turret_eq"], "turret_eq_each": (strength["turret_eq"] as float) / maxf(float(cells.size()), 1.0),
		"shield": strength["shield"]}


## Raiders fire beams, which a shield takes at the matrix multiplier (Decision 1 of the Combat 2 plan).
const SHIELD_BEAM_MULT := 1.5
## A station shield regenerates this share of its capacity per second in `defence_of_system` (ANGENOMMEN: the composed
## stations carry no shield today).
const SHIELD_REGEN_FRAC := 0.02

## Runs a wave of `pirates` ships of pirate level `level` against `defence` (see `defence_of`; "turrets",
## "unprotected_share", and when present "turret_eq_each" and "shield" are read). The turret count sets how many
## can be shot; their summed strength is the count times `turret_eq_each` (1.0 for a laser_m tower). The shield is one pool that takes the raiders' fire (beams at x1.5) before any turret or the core,
## without regeneration, so a shielded station is never weaker than the same station without.
## Returns {"win", "turrets_lost", "pirates_left", "core_lost", "shield_left", "seconds", "loot_frac",
## "blocks_stolen"}.
## Faction simulation (decision 5): the special case of `resolve_battle` with one pirate group and no options; the
## numbers are bit-identical to the model before the battle engine (tests/test_battle_sim.gd keeps the old code as a
## reference and compares 200 random defences).
static func resolve(defence: Dictionary, pirates: int, level: int) -> Dictionary:
	var atk: Array[Dictionary] = [pirate_group(maxi(pirates, 0), level)]
	var r := resolve_battle(defence, atk, {"level": level})
	return {"win": r["win"], "turrets_lost": r["turrets_lost"], "pirates_left": r["pirates_left"], "core_lost": r["core_lost"],
		"shield_left": r["shield_left"], "seconds": r["seconds"], "loot_frac": r["loot_frac"], "blocks_stolen": r["blocks_stolen"]}


## The attacker groups of a pirate force ({class id: count}, the raid's class mix, `RaidBudget.plan`): raiders as
## `pirate_group`, any other class from `ClassPower` (faction "pirates"). Order: raiders first, then by class id.
static func force_groups(force: Dictionary, level: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var n_raiders := _i(force.get(ClassPower.RAIDER, 0))
	if n_raiders > 0:
		out.append(pirate_group(n_raiders, level))
	var names: Array = force.keys()
	names.sort()
	for c: Variant in names:
		if str(c) != ClassPower.RAIDER and _i(force[c]) > 0:
			out.append(ClassPower.group(str(c), RaidBudget.FACTION, _i(force[c]), level))
	return out


## `resolve` for a mixed pirate force; for raiders only it is the same call (same numbers, bit for bit).
static func resolve_force(defence: Dictionary, force: Dictionary, level: int) -> Dictionary:
	var r := resolve_battle(defence, force_groups(force, level), {"level": level})
	var out := {"win": r["win"], "turrets_lost": r["turrets_lost"], "pirates_left": r["pirates_left"], "core_lost": r["core_lost"],
		"shield_left": r["shield_left"], "seconds": r["seconds"], "loot_frac": r["loot_frac"], "blocks_stolen": r["blocks_stolen"]}
	# With defending ships (`guard_group`) also which of them stand.
	if defence.has("ships"):
		out["defenders_left"] = r["defenders_left"]
	return out


## A guard ship as a defending group of one (`Captains.guards`): its shield counts as the hit points it saves against beams.
## `name` is its key in "defenders_left".
static func guard_group(name: String, guard: Dictionary) -> Dictionary:
	return {"class": name, "count": 1, "hp": _f(guard.get("hp")) + _f(guard.get("shield")) / SHIELD_BEAM_MULT,
		"dps": _f(guard.get("dps"))}


# --- the battle engine (docs/plan-faction-sim.md decision 5) -------------------------------------------------------
# A battle is a plain JSON-clean Dictionary (Arrays of floats/strings, no Objects, int fields may come back as floats
# after a save: every read goes through `_i`/`_f`). It steps in whole seconds, one loop turn per second, so it can be
# stopped at any second, handed to the live scene (`battle_survivors`) and taken back (`battle_set_survivors`).
# Fields: "t" (seconds elapsed), "done", "opts", attackers as parallel arrays "ac" class / "ahp" hp / "amhp" max hp /
# "adps" dps / "aarr" arrival second, defender ships "sc" / "shp" / "smhp" / "sdps", turrets "tur_hp" and "eq_each",
# shield "shield" / "shield_cap" / "regen", "core_hp", "siege", "stolen", "share", "station_hp", "n_full".

## An attacker group of `n` pirates of level `level` (per-ship hp and dps).
static func pirate_group(n: int, level: int) -> Dictionary:
	var t := Tuning.g()
	return {"class": ClassPower.RAIDER, "count": n, "hp": t.sim_pirate_hp,
		"dps": t.sim_pirate_dps * (1.0 + t.pirate_level_dmg * float(level))}


static func _i(v: Variant) -> int:
	if v is float:
		return int(v as float)
	return v as int if v is int else 0


static func _f(v: Variant) -> float:
	if v is int:
		return float(v as int)
	return v as float if v is float else 0.0


static func _floats(v: Variant) -> Array[float]:
	var out: Array[float] = []
	if v is Array:
		for x: Variant in v as Array:
			out.append(_f(x))
	return out


static func _strings(v: Variant) -> Array[String]:
	var out: Array[String] = []
	if v is Array:
		for x: Variant in v as Array:
			out.append(str(x))
	return out


## Starts a battle. `defence` is `defence_of` shaped plus optional "ships" (defending groups), "regen" (shield per
## second), "station_hp" and "turrets_full"; `attackers` are groups {"class", "count", "hp", "dps"} (arrival in group
## order, `sim_stagger_s` apart). `opts`: "core_immune" (default false: the core ends the siege when it falls; true:
## the siege only ends after `siege_s`, the core is untouched), "steal" (true), "siege_s" (`sim_siege_s`), "max_s"
## (3600), "level" (unused here: the groups carry their dps).
static func battle_start(defence: Dictionary, attackers: Array[Dictionary], opts: Dictionary) -> Dictionary:
	var t := Tuning.g()
	var ac: Array[String] = []
	var ahp: Array[float] = []
	var adps: Array[float] = []
	var aarr: Array[float] = []
	var k := 0
	for g in attackers:
		for _n in maxi(_i(g.get("count", 0)), 0):
			ac.append(str(g.get("class", ClassPower.RAIDER)))
			ahp.append(_f(g.get("hp", t.sim_pirate_hp)))
			adps.append(_f(g.get("dps", t.sim_pirate_dps)))
			aarr.append(float(k) * t.sim_stagger_s)
			k += 1
	var sc: Array[String] = []
	var shp: Array[float] = []
	var sdps: Array[float] = []
	var ships: Variant = defence.get("ships", [])
	if ships is Array:
		for g: Variant in ships as Array:
			var gd := g as Dictionary
			for _n in maxi(_i(gd.get("count", 0)), 0):
				sc.append(str(gd.get("class", "")))
				shp.append(_f(gd.get("hp", 0.0)))
				sdps.append(_f(gd.get("dps", 0.0)))
	var n_turrets := _i(defence.get("turrets", 0))
	var tur_hp: Array[float] = []
	tur_hp.resize(maxi(n_turrets, 0))
	tur_hp.fill(t.sim_turret_hp)
	var shield := _f(defence.get("shield", 0.0))
	var n_full := _i(defence.get("turrets_full", n_turrets))
	var o := {"core_immune": opts.get("core_immune", false) as bool, "steal": opts.get("steal", true) as bool,
		"siege_s": _i(opts.get("siege_s", int(t.sim_siege_s))), "max_s": _i(opts.get("max_s", MAX_SECONDS)),
		"level": _i(opts.get("level", 0))}
	return {"t": 0, "done": false, "opts": o,
		"ac": ac, "ahp": ahp.duplicate(), "amhp": ahp, "adps": adps, "aarr": aarr,
		"sc": sc, "shp": shp.duplicate(), "smhp": shp, "sdps": sdps,
		"tur_hp": tur_hp, "eq_each": _f(defence.get("turret_eq_each", 1.0)), "n_full": n_full,
		"shield": shield, "shield_cap": shield, "regen": maxf(_f(defence.get("regen", 0.0)), 0.0),
		"core_hp": t.sim_core_hp, "core_max": t.sim_core_hp, "siege": 0, "stolen": 0.0,
		"share": _f(defence.get("unprotected_share", 1.0)), "station_hp": _f(defence.get("station_hp", 1.0))}


static func _any_alive(hp: Array[float]) -> bool:
	for h in hp:
		if h > 0.0:
			return true
	return false


## Steps `seconds` whole seconds (one loop turn each; nothing for 0 or less, nothing once done). Returns `b`.
static func battle_step(b: Dictionary, seconds: int) -> Dictionary:
	if seconds <= 0 or (b["done"] as bool):
		return b
	var t := Tuning.g()
	var o := b["opts"] as Dictionary
	var core_immune := o["core_immune"] as bool
	var steal := o["steal"] as bool
	var siege_s := _i(o["siege_s"])
	var max_s := _i(o["max_s"])
	var ac := _strings(b["ac"])
	var a_hp := _floats(b["ahp"])
	var a_dps := _floats(b["adps"])
	var a_arr := _floats(b["aarr"])
	var s_hp := _floats(b["shp"])
	var s_dps := _floats(b["sdps"])
	var tur_hp := _floats(b["tur_hp"])
	var n_tur := tur_hp.size()
	var eq_per := _f(b["eq_each"])
	var shield := _f(b["shield"])
	var shield_cap := _f(b["shield_cap"])
	var regen := _f(b["regen"])
	var core_hp := _f(b["core_hp"])
	var siege := _i(b["siege"])
	var stolen := _f(b["stolen"])
	var sec := _i(b["t"])
	var turret_dps := t.sim_turret_dps * t.sim_turret_eff
	var done := false
	var turns := 0
	while sec < max_s and turns < seconds:
		if not _any_alive(a_hp):
			done = true
			break
		turns += 1
		var arrived: Array[int] = []
		for i in a_hp.size():
			if a_hp[i] > 0.0 and a_arr[i] <= float(sec):
				arrived.append(i)
		sec += 1
		if arrived.is_empty():
			continue
		var alive_t := 0
		for h in tur_hp:
			if h > 0.0:
				alive_t += 1
		var ship_dps := 0.0
		var alive_s := 0
		for k in s_hp.size():
			if s_hp[k] > 0.0:
				alive_s += 1
				ship_dps += s_dps[k]
		# Same dps for every arrived ship (pirates): n x dps keeps the old float result bit for bit.
		var d0 := a_dps[arrived[0]]
		var incoming := float(arrived.size()) * d0
		for j in arrived.size():
			if a_dps[arrived[j]] != d0:
				incoming = 0.0
				for q in arrived:
					incoming += a_dps[q]
				break
		if alive_t > 0 or alive_s > 0:
			a_hp[arrived[0]] -= pow(float(alive_t) * eq_per + ship_dps / t.sim_turret_dps, t.sim_focus_exp) * turret_dps
			# Each attacker picks one standing defender (the n-th the n-th, round robin over turrets, then ships).
			var standing: Array[int] = []
			for k in n_tur:
				if tur_hp[k] > 0.0:
					standing.append(k)
			for k in s_hp.size():
				if s_hp[k] > 0.0:
					standing.append(n_tur + k)
			for j in arrived.size():
				var dps := a_dps[arrived[j]]
				var tgt := standing[j % standing.size()]
				if tgt >= n_tur:
					s_hp[tgt - n_tur] -= dps
					continue
				var through := dps
				if shield > 0.0:
					var soak := minf(shield, dps * SHIELD_BEAM_MULT)
					shield -= soak
					through = dps - soak / SHIELD_BEAM_MULT
				tur_hp[tgt] -= through
		else:
			var through_all := incoming
			if shield > 0.0:
				var soak_all := minf(shield, incoming * SHIELD_BEAM_MULT)
				shield -= soak_all
				through_all = incoming - soak_all / SHIELD_BEAM_MULT
			if not core_immune:
				core_hp -= through_all
			siege += 1
			if steal:
				stolen += float(arrived.size()) * t.sim_steal_per_min / 60.0
			if core_hp <= 0.0 or siege >= siege_s:
				done = true
				break
		if regen > 0.0 and shield < shield_cap:
			shield = minf(shield_cap, shield + regen)
	if not done and (sec >= max_s or not _any_alive(a_hp)):
		done = true
	b["ahp"] = a_hp
	b["shp"] = s_hp
	b["tur_hp"] = tur_hp
	b["shield"] = shield
	b["core_hp"] = core_hp
	b["siege"] = siege
	b["stolen"] = stolen
	b["t"] = sec
	b["done"] = done
	return b


## Runs the battle to its end (bounded by "max_s").
static func battle_run(b: Dictionary) -> Dictionary:
	return battle_step(b, 1 << 30)


static func battle_done(b: Dictionary) -> bool:
	return b["done"] as bool


static func _counts(classes: Array[String], hp: Array[float]) -> Dictionary:
	var out := {}
	for i in hp.size():
		if hp[i] > 0.0:
			out[classes[i]] = (out.get(classes[i], 0) as int) + 1
	return out


static func _standing(hp: Array[float]) -> int:
	var n := 0
	for h in hp:
		if h > 0.0:
			n += 1
	return n


## `resolve`'s keys + "attackers_left" {class: int}, "defenders_left" {class: int}, "turrets_left", "done". Of a
## battle that is not done it is the state so far (no outcome forced).
static func battle_result(b: Dictionary) -> Dictionary:
	var t := Tuning.g()
	var a_hp := _floats(b["ahp"])
	var tur_hp := _floats(b["tur_hp"])
	var left := _standing(a_hp)
	var turrets_left := _standing(tur_hp)
	var win := left == 0
	var siege := _i(b["siege"])
	var core_hp := _f(b["core_hp"])
	var o := b["opts"] as Dictionary
	return {"win": win, "turrets_lost": tur_hp.size() - turrets_left, "pirates_left": left, "core_lost": core_hp <= 0.0,
		"shield_left": _f(b["shield"]), "seconds": float(_i(b["t"])),
		"loot_frac": 0.0 if (win or siege == 0) else t.sim_loot_frac,
		"blocks_stolen": 0 if (win or not (o["steal"] as bool)) else int(roundf(_f(b["stolen"]) * _f(b["share"]))),
		"attackers_left": _counts(_strings(b["ac"]), a_hp), "defenders_left": _counts(_strings(b["sc"]), _floats(b["shp"])),
		"turrets_left": turrets_left, "done": b["done"] as bool}


## {"attackers": {class: int}, "defenders": {class: int}, "turrets_left": int, "shield": float, "station_hp": float,
## "elapsed": float}: who stands now. "station_hp" is turrets standing over the full count (the defence's
## "turrets_full"), or the start value when the station has no turrets.
static func battle_survivors(b: Dictionary) -> Dictionary:
	var tur_hp := _floats(b["tur_hp"])
	var left := _standing(tur_hp)
	var full := _i(b["n_full"])
	var hp := clampf(float(left) / float(full), 0.0, 1.0) if full > 0 else _f(b["station_hp"])
	return {"attackers": _counts(_strings(b["ac"]), _floats(b["ahp"])), "defenders": _counts(_strings(b["sc"]), _floats(b["shp"])),
		"turrets_left": left, "shield": _f(b["shield"]), "station_hp": hp, "elapsed": float(_i(b["t"]))}


## Takes the live fight back: per class no more ships than stand now (the weakest of a class are the ones that
## died), no more turrets than stand (the weakest fall), the shield as given, the clock never backwards. Survivors
## taken from `battle_survivors` of the same battle change nothing.
static func battle_set_survivors(b: Dictionary, survivors: Dictionary) -> void:
	var ac := _strings(b["ac"])
	var a_hp := _floats(b["ahp"])
	if survivors.has("attackers"):
		_trim_classes(ac, a_hp, survivors["attackers"] as Dictionary)
	b["ahp"] = a_hp
	var sc := _strings(b["sc"])
	var s_hp := _floats(b["shp"])
	if survivors.has("defenders"):
		_trim_classes(sc, s_hp, survivors["defenders"] as Dictionary)
	b["shp"] = s_hp
	var tur_hp := _floats(b["tur_hp"])
	var want := _i(survivors.get("turrets_left", tur_hp.size()))
	while _standing(tur_hp) > maxi(want, 0):
		var lowest := -1
		for k in tur_hp.size():
			if tur_hp[k] > 0.0 and (lowest < 0 or tur_hp[k] < tur_hp[lowest]):
				lowest = k
		tur_hp[lowest] = 0.0
	b["tur_hp"] = tur_hp
	if survivors.has("shield"):
		b["shield"] = clampf(_f(survivors["shield"]), 0.0, maxf(_f(b["shield_cap"]), _f(b["shield"])))
	if survivors.has("elapsed"):
		b["t"] = maxi(_i(b["t"]), int(_f(survivors["elapsed"])))
	if not _any_alive(a_hp):
		b["done"] = true


## Kills the weakest ships of each class until the count per class is `keep[class]` (missing = 0).
static func _trim_classes(classes: Array[String], hp: Array[float], keep: Dictionary) -> void:
	var alive_by: Dictionary = {}
	for i in hp.size():
		if hp[i] > 0.0:
			if not alive_by.has(classes[i]):
				alive_by[classes[i]] = [] as Array[int]
			(alive_by[classes[i]] as Array[int]).append(i)
	var names: Array = alive_by.keys()
	names.sort()
	for c: Variant in names:
		var idx := alive_by[c] as Array[int]
		var n_keep := mini(_i(keep.get(c, 0)), idx.size())
		# weakest first; the later one of equal strength dies first
		idx.sort_custom(func(p: int, q: int) -> bool:
			if hp[p] != hp[q]:
				return hp[p] < hp[q]
			return p > q)
		for k in idx.size() - n_keep:
			hp[idx[k]] = 0.0


## Runs a whole battle (see `battle_start`) and returns `battle_result`.
static func resolve_battle(defence: Dictionary, attackers: Array[Dictionary], opts: Dictionary) -> Dictionary:
	return battle_result(battle_run(battle_start(defence, attackers, opts)))


## `ClassPower.system_defence` scaled by the system's station condition (turret k of n is offline below 1 - k/n)
## plus the garrison as defending groups. Keys of `defence_of` plus "ships" (groups), "regen", "station_hp" and
## "turrets_full" (the turret count at full condition).
static func defence_of_system(sim: FactionSim, system_id: int, def: SystemDef) -> Dictionary:
	var own := sim.owner(system_id)
	var kit := own
	if kit == "":
		# An independent system keeps the kit its stations were generated with.
		for s in def.stations:
			if (s["kind"] as int) != NpcStation.Kind.WRECK and str(s.get("faction", "")) != "":
				kit = str(s["faction"])
				break
	var d := ClassPower.system_defence(def, kit, ClassPower.min_turrets_for(own))
	var rec := sim.record(system_id)
	var hp := clampf(rec.station_hp, 0.0, 1.0) if rec != null else 1.0
	var n := d["turrets"] as int
	var alive := ceili(float(n) * hp - 0.0001)
	var each := d["turret_eq_each"] as float
	d["turrets_full"] = n
	d["turrets"] = alive
	d["turret_eq"] = each * float(alive)
	d["shield"] = (d["shield"] as float) * hp
	d["station_hp"] = hp
	var ships: Array[Dictionary] = []
	var gf := sim.garrison_force(system_id)
	var cls: Array = gf.keys()
	cls.sort()
	for c: Variant in cls:
		ships.append(ClassPower.group(str(c), own, gf[c] as int))
	d["ships"] = ships
	# ANGENOMMEN: a station shield regenerates 2 % of its capacity per second (the composed stations carry none today).
	d["regen"] = (d["shield"] as float) * SHIELD_REGEN_FRAC
	return d
