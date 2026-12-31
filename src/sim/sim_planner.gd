class_name SimPlanner
extends RefCounted
## Planning of the faction simulation's events (docs/plan-faction-sim.md, "Event rules" step 4): pirate raids, border
## attacks, counters, nest strikes, expansion, home sieges. Pure functions over a `FactionSim`; each plan commits the
## attacker's strike power and appends a PLANNED `SimEvent`. All draws come from `FactionSim.rng(salt)`.

## Smallest force power worth sending (one raider = 1.0).
const MIN_FORCE_POWER := 0.5
## Secret preparation before an event's warning, seconds (min, max). ANGENOMMEN (the plan names no value).
const PREP_S := Vector2(30.0, 120.0)
## Pirate raid power grows by this per nest ring ("ring factor" of the plan). ANGENOMMEN.
const RING_FACTOR_PER_RING := 0.1
## Retry delay after a plan found no target or no force, seconds.
const RETRY_S := 300.0
## A counter or nest strike needs this much more power than the target's defence estimate (plan: 1.2).
const COUNTER_BEATS := 1.2
const SALT_NEST := 1000
const SALT_PAIR := 2000
const SALT_EXPAND := 3000
const SALT_SIEGE := 4000
const SALT_COUNTER := 5000


## Plans everything due this tick.
static func plan(sim: FactionSim, ctx: Dictionary) -> void:
	_pirate_raids(sim)
	_border_attacks(sim)
	_expansions(sim)
	_sieges(sim, ctx)


# --- helpers -----------------------------------------------------------------------------------

## Classes of `faction_id` that may go on an attack: its attack classes; pirates by nest ring (World 1 table).
static func attack_classes(sim: FactionSim, faction_id: String, nest_ring := -1) -> PackedStringArray:
	var d := Factions.get_def(faction_id)
	var out := PackedStringArray()
	if d == null:
		return out
	if nest_ring >= 0:
		var ring_classes := PackedStringArray(["fighter", "corvette"])
		if nest_ring >= 5:
			ring_classes = PackedStringArray(["frigate", "cruiser"])
		elif nest_ring >= 3:
			ring_classes = PackedStringArray(["corvette", "frigate"])
		var avail := sim.available(faction_id)
		for c in ring_classes:
			if (avail.get(c, 0) as int) >= 1:
				out.append(c)
		if not out.is_empty():
			return out
	return d.attack_classes


## A force of about `power` from the ships `faction_id` has free (counts never above what is available).
static func pick(sim: FactionSim, faction_id: String, power: float, classes: PackedStringArray, salt: int) -> Dictionary:
	var avail := sim.available(faction_id)
	var usable := PackedStringArray()
	for c in classes:
		if (avail.get(c, 0) as int) >= 1:
			usable.append(c)
	if usable.is_empty() or power <= 0.0:
		return {}
	var f := ClassPower.pick_force(faction_id, power, usable, Galaxy.mix(sim.seed, salt))
	var out := {}
	var keys: Array = f.keys()
	keys.sort()
	for k: Variant in keys:
		var n := mini(f[k] as int, avail.get(str(k), 0) as int)
		if n > 0:
			out[str(k)] = n
	return out


static func _jitter(r: RandomNumberGenerator, lo: float, hi: float) -> float:
	return lo + (hi - lo) * r.randf()


static func _is_raider(faction_id: String) -> bool:
	var d := Factions.get_def(faction_id)
	return d == null or d.sim_role != "territorial"


## Whether a system can take a new event: none planned or running there and not inside a flip protection.
static func target_free(sim: FactionSim, system_id: int) -> bool:
	return sim.events_at(system_id).is_empty() and not SimTerritory.is_protected(sim, system_id)


# --- pirate raids ------------------------------------------------------------------------------

static func _pirate_raids(sim: FactionSim) -> void:
	var t := Tuning.g()
	var pst := sim.faction_state("pirates")
	if pst == null:
		return
	var next := sim.timer("nest_next")
	var down := sim.timer("nest_down")
	for nid in sim.nest_ids():
		if down.has(nid):
			if sim.t < (down[nid] as float):
				continue
			down.erase(nid)
		var r := sim.rng(SALT_NEST + nid)
		if not next.has(nid):
			next[nid] = sim.t + t.pirate_raid_interval_s * _jitter(r, 0.3, 1.0)
			continue
		if sim.t < (next[nid] as float):
			continue
		next[nid] = sim.t + t.pirate_raid_interval_s * _jitter(r, 0.7, 1.3)
		if not _plan_raid(sim, nid, r):
			next[nid] = sim.t + RETRY_S


static func _plan_raid(sim: FactionSim, nest: int, r: RandomNumberGenerator) -> bool:
	var t := Tuning.g()
	var pst := sim.faction_state("pirates")
	var pdef := Factions.get_def("pirates")
	var ring := sim.galaxy.systems[nest].ring
	var roll := _jitter(r, t.pirate_raid_power.x, t.pirate_raid_power.y) * (1.0 + RING_FACTOR_PER_RING * float(ring))
	var power := minf(roll, pst.strike_power() * pdef.aggression)
	if power < MIN_FORCE_POWER:
		return false
	var reach := sim.bfs_from([nest] as Array[int], t.pirate_raid_hops)
	var dist := reach["dist"] as PackedInt32Array
	var cands: Array[int] = []
	var weights: Array[float] = []
	var total := 0.0
	for sid in dist.size():
		if dist[sid] < 1:
			continue
		var own := sim.owner(sid)
		if own == "pirates" or SimTerritory.is_home(sim, sid) or not sim.has_stations(sid) or not target_free(sim, sid):
			continue
		var w := sim.system_value(sid) * roll / (roll + sim.defence_power(sid))
		cands.append(sid)
		weights.append(w)
		total += w
	if cands.is_empty() or total <= 0.0:
		return false
	var pick_at := r.randf() * total
	var target := cands[cands.size() - 1]
	var acc := 0.0
	for i in cands.size():
		acc += weights[i]
		if pick_at <= acc:
			target = cands[i]
			break
	var force := pick(sim, "pirates", power, attack_classes(sim, "pirates", ring), SALT_NEST + nest + sim.tick_no)
	if force.is_empty():
		return false
	sim.new_event(SimEvent.Kind.PIRATE_RAID, "pirates", sim.owner(target), nest, target, force, t.pirate_lead_s,
		_jitter(r, PREP_S.x, PREP_S.y))
	return true


# --- border attacks ----------------------------------------------------------------------------

static func _border_attacks(sim: FactionSim) -> void:
	var t := Tuning.g()
	var next := sim.timer("pair_next")
	var keys: Array = sim.relations.keys()
	keys.sort()
	for k: Variant in keys:
		var key := str(k)
		if sim.rel_state_key(key) != FactionSim.Rel.WAR:
			continue
		var ab := key.split("|")
		if _is_raider(ab[0]) or _is_raider(ab[1]):
			continue
		var r := sim.rng(SALT_PAIR + key.hash() % 1000)
		if not next.has(key):
			next[key] = sim.t + t.border_attack_interval_s * _jitter(r, 0.3, 1.0)
			continue
		if sim.t < (next[key] as float):
			continue
		next[key] = sim.t + t.border_attack_interval_s * _jitter(r, 0.8, 1.2) * (sim.heads.interval_mult(key) if sim.heads != null else 1.0)
		# The side with the better power ratio goes first; the other tries if the first has no force or target.
		var pa := ab[0]
		var pb := ab[1]
		var ra := sim.faction_state(pa).strike_power() / maxf(sim.faction_state(pb).power(), 0.1)
		var rb := sim.faction_state(pb).strike_power() / maxf(sim.faction_state(pa).power(), 0.1)
		var order: Array[String] = []
		order.append(pa if ra >= rb else pb)
		order.append(pb if ra >= rb else pa)
		var done := false
		for att in order:
			if _plan_border(sim, att, order[1] if att == order[0] else order[0], r):
				done = true
				break
		if not done:
			next[key] = sim.t + RETRY_S


static func _plan_border(sim: FactionSim, att: String, enemy: String, r: RandomNumberGenerator) -> bool:
	var t := Tuning.g()
	var st := sim.faction_state(att)
	var d := Factions.get_def(att)
	var power := t.attack_power_share * d.aggression * st.strike_power()
	if t.faction_balance_v2:
		power *= t.v2_attack_mult
	if power < MIN_FORCE_POWER:
		return false
	var reach := sim.bfs_from(sim.owned_ids(att), t.attack_hops)
	var target := best_target(sim, reach, enemy)
	if target < 0:
		return false
	var origin := (reach["origin"] as PackedInt32Array)[target]
	if t.faction_balance_v2:
		var raw := sim.timer("v2_repulses").get(target, 0) as int
		power *= 1.0 + t.v2_attack_escalation * float(mini(raw, t.v2_attack_repulses_max))
		var dst := sim.faction_state(enemy)
		var gaps := sim.timer("v2_siege_t")   # pair key -> world time of the last siege
		var pair := FactionSim.pair_key(att, enemy)
		var gap_ok := sim.t - (gaps.get(pair, -INF) as float) >= t.v2_siege_gap_h * 3600.0
		if t.v2_siege_after > 0 and raw >= t.v2_siege_after and gap_ok and dst != null \
				and dst.power() >= t.v2_siege_defender_min * dst.start_power and sim.owned_ids(enemy).size() >= t.v2_siege_min_systems:
			var need := t.v2_siege_margin * sim.defence_power(target)
			if need > power:
				if need > t.v2_siege_share * st.strike_power():
					return false   # cannot beat it with what it may commit: wait, do not throw the ships away
				power = need
				gaps[pair] = sim.t
	var force := pick(sim, att, power, d.attack_classes, SALT_PAIR + target + sim.tick_no)
	if force.is_empty():
		return false
	sim.new_event(SimEvent.Kind.BORDER_ATTACK, att, enemy, origin, target, force, t.event_lead_s,
		_jitter(r, PREP_S.x, PREP_S.y))
	return true


## The weakest free system of `enemy` in a BFS result: defence estimate x (1 + 0.25 per extra hop), cores x1.5.
static func best_target(sim: FactionSim, reach: Dictionary, enemy: String) -> int:
	var dist := reach["dist"] as PackedInt32Array
	var best := -1
	var best_score := INF
	for sid in dist.size():
		if dist[sid] < 1 or sim.owner(sid) != enemy or not target_free(sim, sid):
			continue
		var score := sim.defence_power(sid) * (1.0 + 0.25 * float(dist[sid] - 1)) * (1.5 if SimTerritory.is_core(sim, sid) else 1.0)
		if score < best_score:
			best_score = score
			best = sid
	return best


# --- counters and nest strikes (called when an event ends) ---------------------------------------

## The victim plans, after `counter_delay_s`, a counter against `target` (the attacker's staging system, or the lost
## system after a flip) when its strike share beats the target's defence by `COUNTER_BEATS`. NEST_STRIKE when
## `kind` says so. Returns true when planned.
static func plan_counter(sim: FactionSim, victim: String, target: int, kind: int) -> bool:
	var t := Tuning.g()
	var st := sim.faction_state(victim)
	var d := Factions.get_def(victim)
	if st == null or d == null or d.sim_role != "territorial" or target < 0 or not sim.events_at(target).is_empty():
		return false
	var owner := sim.owner(target)
	if kind == SimEvent.Kind.NEST_STRIKE:
		if owner != "pirates" or sim.timer("nest_down").has(target):
			return false
	elif owner == "" or owner == victim or _is_raider(owner) or not sim.at_war(victim, owner):
		return false
	var power := t.counter_power_share * st.strike_power()
	if power < MIN_FORCE_POWER or power < COUNTER_BEATS * sim.defence_power(target):
		return false
	var reach := sim.bfs_from(sim.owned_ids(victim), t.attack_hops)
	if (reach["dist"] as PackedInt32Array)[target] < 1:
		return false
	var origin := (reach["origin"] as PackedInt32Array)[target]
	var force := pick(sim, victim, power, d.attack_classes, SALT_COUNTER + target + sim.tick_no)
	if force.is_empty():
		return false
	var r := sim.rng(SALT_COUNTER + target)
	var delay := _jitter(r, t.counter_delay_s.x, t.counter_delay_s.y)
	var e := sim.new_event(kind, victim, owner, origin, target, force, t.event_lead_s, delay)
	# A freshly flipped system is not attacked inside its protection: the retake waits for it.
	var rec := sim.record(target)
	var free_at := rec.flipped_at + SimTerritory.protect_h() * 3600.0 + 1.0
	if e.t_start < free_at:
		e.t_start = free_at
		e.t_warn = free_at - t.event_lead_s
	return true


# --- expansion ---------------------------------------------------------------------------------

## `v2_expand_fill` (fbal): the territorial factions together hold at least this many times their start systems, so nothing more is
## claimed. Off (0, or `faction_balance_v2` off) never. `FactionSim._do_expand` asks too, which closes the overshoot of the up to
## three expansions that are pending when the ceiling is reached.
static func expand_full(sim: FactionSim) -> bool:
	var t := Tuning.g()
	if not t.faction_balance_v2 or t.v2_expand_fill <= 0.0:
		return false
	var held := 0
	var start := 0
	for f in sim.faction_ids():
		if SimTerritory.is_territorial(f):
			held += sim.owned_ids(f).size()
			start += sim.faction_state(f).start_systems
	return float(held) >= t.v2_expand_fill * float(start) - 1.0e-9


static func _expansions(sim: FactionSim) -> void:
	var t := Tuning.g()
	if expand_full(sim):
		return
	var dt_h := t.sim_tick_s / 3600.0
	var chance_h := t.v2_expand_per_h if t.faction_balance_v2 and t.v2_expand_per_h > 0.0 else t.expand_per_h
	var idx := 0
	for fid in sim.faction_ids():
		idx += 1
		if not SimTerritory.is_territorial(fid):
			continue
		var st := sim.faction_state(fid)
		var pw := st.power()
		if pw <= 0.0 or st.strike_power() <= 0.3 * pw or not sim.peaceful(fid):
			continue
		var r := sim.rng(SALT_EXPAND + idx)
		if r.randf() >= chance_h * dt_h:
			continue
		var busy := false
		for e in sim.events:
			if e.kind == SimEvent.Kind.EXPAND and e.attacker == fid:
				busy = true
		if busy:
			continue
		var targets := SimTerritory.expansion_targets(sim, fid)
		if targets.is_empty():
			continue
		var target := targets[r.randi() % targets.size()]
		var from := -1
		for v in sim.adjacent(target):
			if sim.owner(v) == fid:
				from = v
				break
		sim.new_event(SimEvent.Kind.EXPAND, fid, "", from, target, {}, t.expand_lead_s, 0.0)


# --- home sieges -------------------------------------------------------------------------------

static func _sieges(sim: FactionSim, ctx: Dictionary) -> void:
	var t := Tuning.g()
	var rep := ctx.get("rep", {}) as Dictionary
	if rep.is_empty():
		return
	for e in sim.events:
		if e.kind == SimEvent.Kind.HOME_SIEGE:
			return
	var last := sim.timer("last_siege")
	var idx := 0
	for fid in sim.faction_ids():
		idx += 1
		if not SimTerritory.is_territorial(fid) or (rep.get(fid, 0) as int) >= GameState.HOSTILE_BELOW:
			continue
		if sim.t - (last.get(fid, -1.0e9) as float) < t.siege_interval_s:
			continue
		var st := sim.faction_state(fid)
		var d := Factions.get_def(fid)
		var power := minf(t.siege_power_share * st.strike_power(), t.siege_max_power)
		if power < MIN_FORCE_POWER:
			continue
		var staging := siege_staging(sim, fid)
		if staging < 0:
			continue
		var force := pick(sim, fid, power, d.attack_classes, SALT_SIEGE + idx + sim.tick_no)
		if force.is_empty():
			continue
		var r := sim.rng(SALT_SIEGE + idx)
		sim.new_event(SimEvent.Kind.HOME_SIEGE, fid, "player", staging, sim.galaxy.home_id, force, t.event_lead_s,
			_jitter(r, PREP_S.x, PREP_S.y))
		last[fid] = sim.t
		return


## The nearest system of `faction_id` within `siege_hops` lanes of the player's home (every lane, locks ignored); -1 none.
static func siege_staging(sim: FactionSim, faction_id: String) -> int:
	var reach := sim.bfs_from([sim.galaxy.home_id] as Array[int], Tuning.g().siege_hops)
	var dist := reach["dist"] as PackedInt32Array
	var best := -1
	var best_d := 1000
	for sid in sim.owned_ids(faction_id):
		if dist[sid] >= 1 and dist[sid] < best_d:
			best_d = dist[sid]
			best = sid
	return best
