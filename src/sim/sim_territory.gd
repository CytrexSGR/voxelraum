class_name SimTerritory
extends RefCounted
## Territory rules of the faction simulation (docs/plan-faction-sim.md decision 3): who owns what, how control
## falls and regrows, when a system flips and which protections stop it, garrisons, repair, expansion targets.
## Pure functions over a `FactionSim`; no nodes. Everything iterates in sorted order (determinism).


## Multi-source BFS over every lane (locks ignored, third factions and nests are passable). Returns
## {"dist": PackedInt32Array (-1 = not reached within `max_hops`), "origin": PackedInt32Array (the start system a
## system was reached from)}. Starts must be sorted ascending; ties resolve to the earlier start.
static func bfs(adj: Array[PackedInt32Array], starts: Array[int], max_hops: int) -> Dictionary:
	var n := adj.size()
	var dist := PackedInt32Array()
	dist.resize(n)
	dist.fill(-1)
	var origin := PackedInt32Array()
	origin.resize(n)
	origin.fill(-1)
	var queue: Array[int] = []
	for s in starts:
		dist[s] = 0
		origin[s] = s
		queue.append(s)
	var head := 0
	while head < queue.size():
		var u := queue[head]
		head += 1
		if dist[u] >= max_hops:
			continue
		for v in adj[u]:
			if dist[v] < 0:
				dist[v] = dist[u] + 1
				origin[v] = origin[u]
				queue.append(v)
	return {"dist": dist, "origin": origin}


static func is_core(sim: FactionSim, system_id: int) -> bool:
	var s := sim.galaxy.get_system(system_id)
	return s != null and s.type == SystemInfo.Type.FACTION_CORE


static func is_home(sim: FactionSim, system_id: int) -> bool:
	return system_id == sim.galaxy.home_id


## Hours a flipped system is protected: `flip_protect_h`, or `v2_flip_protect_h` with `faction_balance_v2` on.
static func protect_h() -> float:
	var tu := Tuning.g()
	return tu.v2_flip_protect_h if tu.faction_balance_v2 else tu.flip_protect_h


## True while a system that changed hands is inside its protection (`protect_h`).
static func is_protected(sim: FactionSim, system_id: int) -> bool:
	var r := sim.record(system_id)
	return r != null and sim.t - r.flipped_at < protect_h() * 3600.0


## A territorial faction (the only kind that holds and takes systems).
static func is_territorial(faction_id: String) -> bool:
	var d := Factions.get_def(faction_id)
	return d != null and d.sim_role == "territorial"


static func owned_count(sim: FactionSim, faction_id: String) -> int:
	return (sim.owned_ids(faction_id)).size()


## Whether `attacker` may take the system when its control falls to 0: never a core, never the player's home, never
## the last `faction_min_systems` of its owner, never inside the flip protection, only for territorial attackers.
static func can_flip(sim: FactionSim, system_id: int, attacker: String) -> bool:
	if not is_territorial(attacker):
		return false
	var own := sim.owner(system_id)
	if own == "" or own == "pirates" or own == attacker or not is_territorial(own):
		return false
	if is_core(sim, system_id) or is_home(sim, system_id):
		return false
	if owned_count(sim, own) <= Tuning.g().faction_min_systems:
		return false
	return not is_protected(sim, system_id)


## Lowers control by `hit`. At 0 the system flips to `attacker` when `can_flip`, else control floors at 1.
## Returns true when it flipped.
static func hit_control(sim: FactionSim, system_id: int, hit: float, attacker: String) -> bool:
	var r := sim.record(system_id)
	if r == null:
		return false
	r.control = maxf(r.control - hit, 0.0)
	if r.control > 0.0:
		return false
	if not can_flip(sim, system_id, attacker):
		r.control = 1.0
		return false
	flip(sim, system_id, attacker)
	return true


## Changes the owner of a system (galaxy table, record, garrison of the old owner) and refreshes every cache.
static func flip(sim: FactionSim, system_id: int, new_owner: String) -> void:
	var s := sim.galaxy.get_system(system_id)
	var r := sim.record(system_id)
	var old := s.faction
	s.faction = new_owner
	r.prev_owner = old
	r.flipped_at = sim.t
	r.flips += 1
	r.control = Tuning.g().flip_control
	r.station_hp *= 0.5
	var old_state := sim.faction_state(old)
	if old_state != null:
		old_state.garrison.erase(system_id)
	sim.on_ownership_changed()


## Control regrows and stations repair where no event is planned, running or live. Repair costs the owner credits
## (`repair_cost_per_hp` per full hp); independents repair for free.
static func upkeep(sim: FactionSim, dt_h: float) -> void:
	var t := Tuning.g()
	var busy := {}
	for e in sim.events:
		busy[e.target] = true
	for r in sim.records:
		if busy.has(r.id):
			continue
		var own := sim.owner(r.id)
		if r.control < 100.0 and own != "" and own != "pirates":
			r.control = minf(r.control + t.control_regen_per_h * dt_h, 100.0)
		if r.station_hp < 1.0:
			var want := minf(t.station_repair_per_h * dt_h, 1.0 - r.station_hp)
			var st := sim.faction_state(own)
			if st != null and own != "pirates":
				var cost := t.repair_cost_per_hp
				if cost > 0.0:
					want = minf(want, st.resources / cost)
				st.resources = maxf(st.resources - want * cost, 0.0)
			r.station_hp = minf(r.station_hp + want, 1.0)


## Garrisons: `defend_share` of each faction's power spread over its systems by weight (decision 2).
static func assign_garrisons(sim: FactionSim) -> void:
	var t := Tuning.g()
	for fid in sim.faction_ids():
		var st := sim.faction_state(fid)
		var d := Factions.get_def(fid)
		st.garrison.clear()
		var owned := sim.owned_ids(fid)
		if owned.is_empty() or d == null:
			continue
		var weights: Array[float] = []
		var total := 0.0
		for sid in owned:
			var w := t.garrison_base_w
			if sim.is_border(sid):
				w += t.garrison_border_w
			if is_core(sim, sid):
				w += t.garrison_core_w
			var eq := sim.station_eq(sid)
			w += t.garrison_bare_w * maxf(t.garrison_bare_eq - eq, 0.0) / maxf(t.garrison_bare_eq, 0.001)
			weights.append(w)
			total += w
		var pool := st.power() * d.defend_share
		for i in owned.size():
			st.garrison[owned[i]] = pool * weights[i] / maxf(total, 0.001)


## Independent systems next to one of `faction_id`'s systems that it may claim (no home, no nest, no pending event, not
## inside a flip protection), ascending ids.
static func expansion_targets(sim: FactionSim, faction_id: String) -> Array[int]:
	var seen := {}
	for sid in sim.owned_ids(faction_id):
		for v in sim.adjacent(sid):
			seen[v] = true
	var ids: Array = seen.keys()
	ids.sort()
	var out: Array[int] = []
	for k: Variant in ids:
		var v := k as int
		var s := sim.galaxy.get_system(v)
		if s.faction != "" or s.type == SystemInfo.Type.HOME or s.type == SystemInfo.Type.PIRATE_NEST \
				or s.type == SystemInfo.Type.FACTION_CORE:
			continue
		if is_protected(sim, v) or not sim.events_at(v).is_empty():
			continue
		out.append(v)
	return out


## Natural logarithm (`FactionSim` has a member called `log`, which hides the built-in there).
static func ln(x: float) -> float:
	return log(x)
