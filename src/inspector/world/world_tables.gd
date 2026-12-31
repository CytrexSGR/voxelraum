class_name WorldTables
extends RefCounted
## Pure tables of the inspector World page (docs/plan-day-inspector.md, I2): they read a GameState / FactionSim (or
## the running Main for "Ships here") and return rows of strings plus colours. No nodes are created, nothing is
## changed. A row is a Dictionary: "cells" (PackedStringArray, one text per column), "colour" (Color) and the plain
## values the cells were made from, so tests and sorting never parse text.
## Finished events are NOT in `sim.events` (FactionSim._retire moves them into `sim.log`): they are read from the log.

const KIND_WORDS: Array[String] = ["Pirate raid", "Border attack", "Counter-attack", "Nest strike", "Expansion",
		"Raid on your home", "Siege of your home"]
const PHASE_WORDS: Array[String] = ["Planned", "Warned", "Active", "Live", "Done"]
const STANDING_WORDS: Array[String] = ["Hostile", "Neutral", "Friendly", "Allied"]
const COL_WAR := Color(1.0, 0.4, 0.1)
const COL_TRUCE := Color(0.62, 0.74, 0.95)
const COL_TENSE := Color(0.95, 0.78, 0.45)
const COL_PEACE := Color(0.45, 0.8, 0.55)
const COL_SELF := Color(0.35, 0.4, 0.45)
const COL_DIM := Color(0.62, 0.68, 0.74)
const SYSTEM_COLUMNS: Array[String] = ["name", "ring", "type", "owner", "control", "station", "garrison", "border", "last_attack", "flips"]
const SYSTEM_HEADERS: Array[String] = ["System", "Ring", "Type", "Owner", "Control", "Stations", "Garrison", "Border", "Last attack", "Flips"]
const NEVER := 1.0e9


# --- small helpers -------------------------------------------------------------------------------------------

## "day 2, 14:05" for world seconds (day 1 starts at 0).
static func clock_text(world_time: float) -> String:
	var s := maxi(int(world_time), 0)
	return "day %d, %02d:%02d" % [s / 86400 + 1, (s % 86400) / 3600, (s % 3600) / 60]


static func faction_name(id: String) -> String:
	if id == "player":
		return "You"
	return GalaxyMap.faction_name(id)


static func faction_colour(id: String) -> Color:
	return GalaxyMap.faction_colour(id)


## "4 corvette, 2 frigate" (class ids sorted); "-" when empty. Counts may be floats (the fleet pool): shown rounded.
static func force_text(force: Dictionary) -> String:
	var keys: Array = force.keys()
	keys.sort()
	var parts := PackedStringArray()
	for k: Variant in keys:
		var n := roundi(_f(force[k]))
		if n > 0:
			parts.append("%d %s" % [n, str(k)])
	return ", ".join(parts) if not parts.is_empty() else "-"


static func _system_name(g: Galaxy, id: int) -> String:
	var s := g.get_system(id) if g != null else null
	return s.name if s != null else "system %d" % id


static func _i(v: Variant) -> int:
	return int(v as float) if v is float else (v as int)


static func _f(v: Variant) -> float:
	return v as float if v is float else float(v as int)


static func _minutes(seconds: float) -> int:
	return maxi(int(seconds / 60.0), 0)


static func _cells(arr: Array[String]) -> PackedStringArray:
	return PackedStringArray(arr)


## True when the state has a faction simulation to show.
static func has_sim(state: GameState) -> bool:
	return state != null and state.sim != null


static func _credits(v: float) -> String:
	if v >= 10000.0:
		return "%.1fk" % (v / 1000.0)
	return "%d" % roundi(v)


# --- factions ------------------------------------------------------------------------------------------------

## One row per `sim.faction_ids()`. Keys: id, name, colour, systems, start_systems, power, power_pct (-1 without a
## start power), start_power, strike, resources, fleet (text), garrison, committed, losses (sum of war_losses),
## role, aggression, cells.
static func factions(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not has_sim(state):
		return out
	var sim := state.sim
	for id in sim.faction_ids():
		var st := sim.faction_state(id)
		if st == null:
			continue
		var def := Factions.get_def(id)
		var pw := st.power()
		var pct := pw / st.start_power * 100.0 if st.start_power > 0.0 else -1.0
		var gar := 0.0
		for k: Variant in st.garrison:
			gar += st.garrison[k] as float
		var loss := 0.0
		for k: Variant in st.war_losses:
			loss += st.war_losses[k] as float
		var owned := sim.owned_ids(id).size()
		var role := def.sim_role if def != null else "-"
		var aggr := def.aggression if def != null else 0.0
		var row := {"id": id, "name": faction_name(id), "colour": faction_colour(id), "systems": owned,
			"start_systems": st.start_systems, "power": pw, "power_pct": pct, "start_power": st.start_power,
			"strike": st.strike_power(), "resources": st.resources, "fleet": force_text(st.fleet), "garrison": gar,
			"committed": st.committed, "losses": loss, "role": role, "aggression": aggr}
		row["cells"] = _cells([faction_name(id), "%d (start %d)" % [owned, st.start_systems],
			"%d" % roundi(pw), ("%d %%" % roundi(pct)) if pct >= 0.0 else "-", "%d" % roundi(st.strike_power()),
			_credits(st.resources), force_text(st.fleet), "%d" % roundi(gar), "%d" % roundi(st.committed),
			"%d" % roundi(loss), role, "%.1f" % aggr])
		out.append(row)
	return out


# --- relations -----------------------------------------------------------------------------------------------

## Word of a faction pair: "war", "truce", "tense" (peace, but at or below half of the war threshold), "peace".
static func relation_word(sim: FactionSim, a: String, b: String) -> String:
	if a == b:
		return "-"
	if sim.at_war(a, b):
		return "war"
	if sim.rel_state(a, b) == FactionSim.Rel.TRUCE:
		return "truce"
	if float(sim.relation(a, b)) <= Tuning.g().war_at * 0.5:
		return "tense"
	return "peace"


static func relation_colour(word: String) -> Color:
	match word:
		"war":
			return COL_WAR
		"truce":
			return COL_TRUCE
		"tense":
			return COL_TENSE
		"peace":
			return COL_PEACE
	return COL_SELF


## The N x N matrix of `sim.faction_ids()` plus a last column for the player. Returns {"ids": Array[String],
## "names": PackedStringArray, "rows": Array[Array] of Dictionaries {"text", "word", "value", "colour"}}. Cell
## (i, j) and (j, i) carry the same word and value; the diagonal's word is "-". The player cell: value = rep,
## word = standing ("Hostile".."Allied").
static func relations(state: GameState) -> Dictionary:
	var ids: Array[String] = []
	var names := PackedStringArray()
	var rows: Array[Array] = []
	if has_sim(state):
		var sim := state.sim
		ids = sim.faction_ids().duplicate()
		for a in ids:
			names.append(faction_name(a))
			var r: Array[Dictionary] = []
			for b in ids:
				var w := relation_word(sim, a, b)
				var v := sim.relation(a, b)
				r.append({"text": "-" if a == b else "%d" % v, "word": w, "value": v, "colour": relation_colour(w)})
			var rep := state.rep(a)
			var sw := STANDING_WORDS[clampi(state.standing(a), 0, STANDING_WORDS.size() - 1)]
			var pc := COL_WAR if state.standing(a) == GameState.Standing.HOSTILE else (COL_PEACE if state.standing(a) >= GameState.Standing.FRIENDLY else COL_TENSE)
			r.append({"text": "%d" % rep, "word": sw, "value": rep, "colour": pc})
			rows.append(r)
	return {"ids": ids, "names": names, "rows": rows}


## Pair lines for the list under the matrix: {"a", "b", "text", "word", "colour"} for every pair that is not plain
## peace, wars first. Builder-vs-builder wars carry the duration.
static func relation_pairs(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not has_sim(state):
		return out
	var sim := state.sim
	var ids := sim.faction_ids()
	for i in ids.size():
		for j in range(i + 1, ids.size()):
			var w := relation_word(sim, ids[i], ids[j])
			if w == "peace":
				continue
			var t := "%s - %s: %s (%d)" % [faction_name(ids[i]), faction_name(ids[j]), w, sim.relation(ids[i], ids[j])]
			out.append({"a": ids[i], "b": ids[j], "text": t, "word": w, "colour": relation_colour(w)})
	var order := {"war": 0, "tense": 1, "truce": 2}
	out.sort_custom(func(x: Dictionary, y: Dictionary) -> bool:
		var ox := order.get(x["word"], 3) as int
		var oy := order.get(y["word"], 3) as int
		return ox < oy if ox != oy else (x["text"] as String) < (y["text"] as String))
	return out


# --- wars and sieges -----------------------------------------------------------------------------------------

## Result words of a finished log entry.
static func result_text(entry: Dictionary) -> String:
	var why := entry.get("cancelled", "") as String
	if why != "":
		return "Cancelled (%s)" % why
	var att := faction_name(entry.get("attacker", "") as String)
	var def_id := entry.get("defender", "") as String
	var def := faction_name(def_id) if def_id != "" else "Defenders"
	if entry.get("attacker_won", false) as bool:
		return "%s won%s" % [att, (", system flipped" if (entry.get("flipped", false) as bool) else "")]
	return "%s held" % def


## Active and planned events of `sim.events`, then finished ones of the last `recent_s` seconds FROM `sim.log`.
## Keys: finished, id, kind, kind_word, attacker, defender, attacker_name, defender_name, target (system id),
## target_name, phase (-1 for finished), phase_word, minutes (to start while not started, else since start; finished:
## since the end), timing (text), force (text), power, live (phase LIVE), watchable (ACTIVE or LIVE), result
## (finished), colour (attacker), cells.
static func wars_and_sieges(state: GameState, recent_s := 7200.0) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not has_sim(state):
		return out
	var sim := state.sim
	var g := sim.galaxy
	var now := state.world_time
	for e in sim.events:
		if e.phase == SimEvent.Phase.DONE:
			continue
		var kw := KIND_WORDS[clampi(e.kind, 0, KIND_WORDS.size() - 1)]
		var tn := _system_name(g, e.target)
		var before := e.phase < SimEvent.Phase.ACTIVE and e.t_start > now
		var mins := _minutes(e.t_start - now) if before else _minutes(now - e.t_start)
		var timing := ""
		if e.phase == SimEvent.Phase.LIVE:
			timing = "live fight, %d min" % mins
		elif before:
			timing = "starts in %d min" % mins
		else:
			timing = "running %d min" % mins
			if e.t_end > now:
				timing += ", ends in %d min" % _minutes(e.t_end - now)
		var def_id := e.defender
		var row := {"finished": false, "id": e.id, "kind": e.kind, "kind_word": kw, "attacker": e.attacker,
			"defender": def_id, "attacker_name": faction_name(e.attacker),
			"defender_name": faction_name(def_id) if def_id != "" else "Independent", "target": e.target,
			"target_name": tn, "phase": e.phase, "phase_word": PHASE_WORDS[clampi(e.phase, 0, PHASE_WORDS.size() - 1)],
			"minutes": mins, "timing": timing, "force": force_text(e.force), "power": e.power,
			"live": e.phase == SimEvent.Phase.LIVE,
			"watchable": e.phase == SimEvent.Phase.ACTIVE or e.phase == SimEvent.Phase.LIVE,
			"result": "", "colour": faction_colour(e.attacker)}
		row["cells"] = _cells([kw, "%s vs %s" % [row["attacker_name"], row["defender_name"]], tn,
			row["phase_word"] as String, timing, row["force"] as String, "%d" % roundi(e.power)])
		out.append(row)
	var fin: Array[Dictionary] = []
	for i in range(sim.log.size() - 1, -1, -1):
		var l := sim.log[i]
		var t := l.get("t", 0.0) as float
		if now - t > recent_s:
			continue
		var kind := _i(l.get("kind", 0))
		var kw2 := KIND_WORDS[clampi(kind, 0, KIND_WORDS.size() - 1)]
		var att := l.get("attacker", "") as String
		var dfn := l.get("defender", "") as String
		var target := _i(l.get("target", -1))
		var res := result_text(l)
		var ago := _minutes(now - t)
		var frow := {"finished": true, "id": _i(l.get("id", -1)), "kind": kind, "kind_word": kw2, "attacker": att,
			"defender": dfn, "attacker_name": faction_name(att),
			"defender_name": faction_name(dfn) if dfn != "" else "Independent", "target": target,
			"target_name": _system_name(g, target), "phase": -1, "phase_word": "Done", "minutes": ago,
			"timing": "ended %d min ago" % ago, "force": "-", "power": 0.0, "live": false, "watchable": false,
			"result": res, "colour": faction_colour(att)}
		frow["cells"] = _cells([kw2, "%s vs %s" % [frow["attacker_name"], frow["defender_name"]],
			frow["target_name"] as String, "Done", frow["timing"] as String, res, ""])
		fin.append(frow)
	out.append_array(fin)
	return out


# --- systems -------------------------------------------------------------------------------------------------

## One row per galaxy system. Keys (also the sort keys): id, name, ring, type, owner, owner_id, control (-1 without a
## record), station (condition %, -1 without stations), garrison (text), garrison_n, border (bool), last_attack
## (minutes ago, NEVER when none), flips, attacks, colour, cells.
static func systems(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if state == null or state.galaxy == null:
		return out
	var sim := state.sim
	var now := state.world_time
	for s in state.galaxy.systems:
		var owner_id := sim.owner(s.id) if sim != null else s.faction
		var rec := sim.record(s.id) if sim != null else null
		var gf := sim.garrison_force(s.id) if sim != null else {}
		var stations := sim != null and sim.has_stations(s.id)
		var ctl := rec.control if rec != null else -1.0
		var sta := rec.station_hp * 100.0 if rec != null and stations else -1.0
		var border := sim != null and sim.is_border(s.id)
		var last := NEVER
		if rec != null and rec.last_attack > -1.0e8:
			last = float(_minutes(now - rec.last_attack))
		var type_name := SystemInfo.TYPE_NAME[clampi(s.type, 0, SystemInfo.TYPE_NAME.size() - 1)]
		var gn := 0
		for k: Variant in gf:
			gn += _i(gf[k])
		var row := {"id": s.id, "name": s.name, "ring": s.ring, "type": type_name, "owner": faction_name(owner_id),
			"owner_id": owner_id, "control": ctl, "station": sta, "garrison": force_text(gf), "garrison_n": gn,
			"border": border, "last_attack": last, "flips": rec.flips if rec != null else 0,
			"attacks": rec.attacks if rec != null else 0, "colour": faction_colour(owner_id)}
		row["cells"] = _cells([s.name, "%d" % s.ring, type_name, faction_name(owner_id),
			("%d %%" % roundi(ctl)) if ctl >= 0.0 else "-", ("%d %%" % roundi(sta)) if sta >= 0.0 else "none",
			force_text(gf), "yes" if border else "no", ("%d min ago" % int(last)) if last < NEVER else "never",
			"%d" % (rec.flips if rec != null else 0)])
		out.append(row)
	return out


## `rows` sorted by `key` (a column key of SYSTEM_COLUMNS or "id"), ties by id. Does not change `rows`.
static func sort_rows(rows: Array[Dictionary], key: String, descending := false) -> Array[Dictionary]:
	var out := rows.duplicate()
	out.sort_custom(func(x: Dictionary, y: Dictionary) -> bool:
		var vx: Variant = x.get(key, 0)
		var vy: Variant = y.get(key, 0)
		if typeof(vx) != typeof(vy) or vx == vy:
			return (x.get("id", 0) as int) < (y.get("id", 0) as int)
		var less: bool = vx < vy
		return not less if descending else less)
	var typed: Array[Dictionary] = []
	for r: Variant in out:
		typed.append(r as Dictionary)
	return typed


# --- log -----------------------------------------------------------------------------------------------------

## sim.log newest first. `filter`: {"kind": int (-1 all), "faction": String ("" all; attacker or defender)}.
## Keys: time (text), t, kind, type (word), text (label and result), attacker, defender, target, colour, cells.
static func log(state: GameState, filter := {}) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not has_sim(state):
		return out
	var sim := state.sim
	var want_kind := _i(filter.get("kind", -1))
	var want_fac := str(filter.get("faction", ""))
	for i in range(sim.log.size() - 1, -1, -1):
		var l := sim.log[i]
		var kind := _i(l.get("kind", 0))
		var att := l.get("attacker", "") as String
		var dfn := l.get("defender", "") as String
		if want_kind >= 0 and kind != want_kind:
			continue
		if want_fac != "" and att != want_fac and dfn != want_fac:
			continue
		var t := l.get("t", 0.0) as float
		var kw := KIND_WORDS[clampi(kind, 0, KIND_WORDS.size() - 1)]
		var text := "%s: %s" % [l.get("text", "") as String, result_text(l)]
		out.append({"time": clock_text(t), "t": t, "kind": kind, "type": kw, "text": text, "attacker": att,
			"defender": dfn, "target": _i(l.get("target", -1)), "colour": faction_colour(att),
			"cells": _cells([clock_text(t), kw, text])})
	return out


# --- ships here ----------------------------------------------------------------------------------------------

## Words of an NpcPilot mode that tell what a traffic ship does.
const MODE_WORDS: Array[String] = ["Trade", "Mining", "Construct", "Patrol", "Fleeing", "Assault", "Defend"]


static func role_of(main: Main, b: VoxelBody) -> String:
	if InspectorInfo.is_wreck(b):
		return "Wreck"
	var ship := b as Ship
	if ship == null:
		return "-"
	if main.live != null and is_instance_valid(main.live) and main.live.is_active():
		var side := main.live.side_of(ship)
		if side != "":
			return "Battle " + side
	if main.raid != null and is_instance_valid(main.raid) and main.raid.raiders().has(ship):
		return "Raider"
	if main.system != null and is_instance_valid(main.system):
		var r := main.system.role_of(ship)
		if r != "":
			return "Pirate " + r
	var p := ship.get_node_or_null("NpcPilot") as NpcPilot
	if p != null:
		var w := MODE_WORDS[clampi(p.mode, 0, MODE_WORDS.size() - 1)]
		if p.mode == NpcPilot.Mode.PATROL and main.state != null and main.state.sim != null \
				and ship.faction_id == main.state.sim.owner(main.state.current_system):
			return "Garrison patrol"
		return w
	if InspectorInfo.name_of(ship) == "Wreck":
		return "Wreck"
	if ship.get("is_escape") == true or ship.class_id.contains("shuttle"):
		return "Escape shuttle"
	return "-"


## Ships (and wrecks, shuttles) of the current system: children of `main.system`, raiders and live battle ships,
## deduplicated, freed ones skipped. Keys: body, title, faction, faction_id, class, role, hull (percent), dist (m from
## `from`), colour, cells. Sorted by distance.
static func ships_here(main: Main, from := Vector3.ZERO) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if main == null or not is_instance_valid(main):
		return out
	var seen := {}
	var bodies: Array[VoxelBody] = []
	if main.system != null and is_instance_valid(main.system):
		for c in main.system.get_children():
			var vb := c as VoxelBody
			if vb != null and vb != main.player and not (vb is NpcStation) and not (vb is Station):
				bodies.append(vb)
	if main.raid != null and is_instance_valid(main.raid):
		for r in main.raid.raiders():
			bodies.append(r)
	if main.live != null and is_instance_valid(main.live):
		for s in main.live.ships():
			bodies.append(s)
	for b in bodies:
		if b == null or not is_instance_valid(b) or b.is_queued_for_deletion() or not b.is_inside_tree():
			continue
		var is_ship := b is Ship
		if not is_ship and not InspectorInfo.is_wreck(b):
			continue   # asteroids, debris
		if seen.has(b.get_instance_id()):
			continue
		seen[b.get_instance_id()] = true
		var ship := b as Ship
		var fid := ship.faction_id if ship != null else ""
		var cls := ""
		if ship != null:
			var cd := ShipClasses.get_def(ship.class_id) if ship.class_id != "" else null
			cls = cd.display_name if cd != null else ship.class_id
		var hull := ship.hull_fraction() * 100.0 if ship != null else 100.0
		var dist := b.global_position.distance_to(from)
		var role := role_of(main, b)
		var title := InspectorInfo.name_of(b)
		out.append({"body": b, "title": title, "faction": faction_name(fid) if fid != "" else "-", "faction_id": fid,
			"class": cls, "role": role, "hull": hull, "dist": dist, "colour": faction_colour(fid),
			"cells": _cells([title, faction_name(fid) if fid != "" else "-", cls, role, "%d %%" % roundi(hull),
				"%d m" % roundi(dist)])})
	out.sort_custom(func(x: Dictionary, y: Dictionary) -> bool: return (x["dist"] as float) < (y["dist"] as float))
	return out


# --- one system ----------------------------------------------------------------------------------------------

## Active (not finished) events targeting `system_id`.
static func events_at(state: GameState, system_id: int) -> Array[SimEvent]:
	if not has_sim(state):
		return [] as Array[SimEvent]
	return state.sim.events_at(system_id)


## Rows [label, value] for a station of the current system (owner, control, garrison, active event).
static func station_rows(state: GameState, system_id: int) -> Array[PackedStringArray]:
	var out: Array[PackedStringArray] = []
	if not has_sim(state):
		return out
	var sim := state.sim
	var rec := sim.record(system_id)
	out.append(PackedStringArray(["System owner", faction_name(sim.owner(system_id))]))
	if rec != null:
		out.append(PackedStringArray(["Control", "%d %%" % roundi(rec.control)]))
	out.append(PackedStringArray(["Garrison", force_text(sim.garrison_force(system_id))]))
	var evs := sim.events_at(system_id)
	if evs.is_empty():
		out.append(PackedStringArray(["Event here", "none"]))
	else:
		for e in evs:
			out.append(PackedStringArray(["Event here", "%s (%s)" % [e.label(sim.galaxy), PHASE_WORDS[clampi(e.phase, 0, PHASE_WORDS.size() - 1)]]]))
	return out
