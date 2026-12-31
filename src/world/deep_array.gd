class_name DeepArray
extends RefCounted
## What the deep array sees (docs/plan-sandbox-6-works.md, E1): everything within `GATES` gates of the system the work
## stands in, over closed lanes and his own gate too. In that reach the market report keeps the prices fresh (`MarketReport`) and the
## galaxy map marks the contacts below. Without a finished array (`GreatWorks.has`), and in the lasting world, it sees
## nothing. It reads only: nothing is drawn from the simulation and nothing is saved.

const GATES := 3

## Station entries of a system as `SystemContent` describes them, kept for the galaxy they were read from.
static var _stations := {}
static var _galaxy_id := 0


## The system of the finished array, -1 without one. The work may stand at an outpost, so its own record says where.
static func system_of(state: GameState) -> int:
	if state == null or not state.shared.is_empty() or not GreatWorks.has(state, "array"):
		return -1
	for work in GreatWorks.all(state):
		if work["kind"] == "array" and (work["stage"] as int) >= GreatWorks.STAGES:
			return work["system"] as int
	return -1


## system id -> gates from the array, {} without one.
static func reach(state: GameState) -> Dictionary:
	var at := system_of(state)
	return {} if at < 0 else GalaxyMap.hops_from(state.galaxy, at, GATES, state)


## The stations of system `sys`: the same list `SystemContent.describe` builds when he arrives. Read only.
static func stations(state: GameState, sys: int) -> Array[Dictionary]:
	if _galaxy_id != state.galaxy.get_instance_id():
		_galaxy_id = state.galaxy.get_instance_id()
		_stations.clear()
	if not _stations.has(sys):
		_stations[sys] = SystemContent.describe(state.galaxy.get_system(sys), state.galaxy).stations
	return _stations[sys] as Array[Dictionary]


## What is in the reach, by system ascending: {"system", "kind": "raid" | "nest" | "wreck" | "hull" | "signal",
## "text", "pos_known": bool}. `main` (may be null) adds the hulls drifting in the system he is in. Only what he finds
## there when he arrives. A further kind of contact is added here; warlords are seen through `Warlords.observe`.
static func contacts(state: GameState, main: Main) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var seen := reach(state)
	if seen.is_empty() or (main != null and ShipCommands.refusal(main) != ""):
		return out
	var ids: Array = seen.keys()
	ids.sort()
	_add_raids(out, state, seen)
	var signals := SignalInfo.sites(main) != null
	for sys: int in ids:
		# `_roll` alone: that one is there needs no system built for its place.
		if signals and not Signals._roll(state, sys).is_empty():
			out.append(_contact(sys, "signal", SignalInfo.UNKNOWN, false))
		_add_stations(out, state, sys)
		_add_adrift(out, state, main, sys)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (a["system"] as int) < (b["system"] as int))
	return out


static func _contact(system: int, kind: String, text: String, pos_known: bool) -> Dictionary:
	return {"system": system, "kind": kind, "text": text, "pos_known": pos_known}


## Raids of the simulation that are announced or running: those that hunt shipments on the lanes and those on his home.
static func _add_raids(out: Array[Dictionary], state: GameState, seen: Dictionary) -> void:
	if state.sim == null:
		return
	for ev in state.sim.events:
		if ev.phase < SimEvent.Phase.WARNED or ev.phase >= SimEvent.Phase.DONE or not seen.has(ev.target):
			continue
		if ev.kind != SimEvent.Kind.PIRATE_RAID and not ev.is_home():
			continue
		var left := ev.t_start - state.world_time
		var when := "under way" if ev.phase >= SimEvent.Phase.ACTIVE or left <= 0.0 else "in %s" % GalaxyMap.clock(left)
		out.append(_contact(ev.target, "raid", "%s, %s" % [ev.label(state.galaxy), when], false))


## Nests that hold robbed goods, hulls hanging in breakers' yards, wrecks and old hulks.
static func _add_stations(out: Array[Dictionary], state: GameState, sys: int) -> void:
	var info := state.galaxy.get_system(sys)
	for e in stations(state, sys):
		var id := e["id"] as String
		if (state.destroyed_npc.get(id, 0.0) as float) > state.world_time:
			continue
		match e["kind"] as int:
			NpcStation.Kind.NEST:
				# The simulation keeps no owner of what was robbed: whatever a nest took off the lanes counts.
				var loot := Plunder.robbed(state, info, e)
				if loot >= 1.0:
					out.append(_contact(sys, "nest", "%s holds stolen goods (%s)" % [
							NestKinds.title(e, NpcStation.Kind.NEST, e.get("faction", "") as String),
							Hud.format_credits(roundi(loot))], true))
				if NestKinds.of_entry(e) == NestKinds.Kind.YARD:
					var held := NestKinds.hull_of(state, e, info.ring)
					out.append(_contact(sys, "hull", "%s hull in a breakers' yard" % _class_name_of(held), true))
			NpcStation.Kind.WRECK:
				if state.destroyed_npc.has("salvage_empty:%s:" % id):
					continue
				var label := Salvage.label_of(state, e)
				out.append(_contact(sys, "wreck", "Wreck" if label == "" else label, true))


## Hulls cast off and drifting: the record of a system he left, the live ones where he is.
static func _add_adrift(out: Array[Dictionary], state: GameState, main: Main, sys: int) -> void:
	var specs: Array[Dictionary] = []
	for v: Variant in state.crates.get(str(sys), []) as Array:
		var row := v as Dictionary
		if row.has("hull") and (row.get("until", 0.0) as float) > state.world_time:
			specs.append(row["hull"] as Dictionary)
	if main != null and main.system != null and sys == state.current_system:
		for n: Node in main.system.find_children("*", "AdriftHull", true, false):
			var h := n as AdriftHull
			if not h.is_queued_for_deletion() and not h.moored and h.until > state.world_time:
				specs.append(h.spec)
	for spec in specs:
		out.append(_contact(sys, "hull", "Adrift %s" % _class_name_of(spec).to_lower(), true))


static func _class_name_of(spec: Dictionary) -> String:
	var def := ShipClasses.get_def(str(spec.get("class", "")))
	return def.display_name if def != null else "Ship"
