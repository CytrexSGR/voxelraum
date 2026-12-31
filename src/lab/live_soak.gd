class_name LiveSoak
extends RefCounted
## Soak layer B, the live soak (docs/plan-sandbox-track.md row S4). The pure parts of `tools/soak_live.gd`: the soak tuning, the
## three fixture bases, the fingerprint of a state, the route targets and the verdict of one probe window. Static, no state;
## `tools/soak_live.gd` runs the game, `tools/soak_live.py` plans the night and writes the summary.

const KINDS: Array[String] = ["starter", "fortress40", "fortress80"]
## Hull slab per fixture kind: {turrets, w (x and z), layers}. About 3000 blocks in all (hull + core + the 9 cells of every M turret).
const FORTRESS := {
	"fortress40": {"turrets": 40, "w": 26, "layers": 4},
	"fortress80": {"turrets": 80, "w": 28, "layers": 3},
}
## Turret pitch on the two big faces (cells). A 3x1x3 base plus one empty cell, so no turret stands in another's arc.
const PITCH := 4
## Window of the probe in game seconds, and how long after the start of a fight its cost is reported apart (B6).
const WINDOW_S := 60.0
const FIGHT_ONSET_S := 90.0
const KNOBS: Array[String] = ["faction_balance_v2", "econ_place_v2"]


## The soak tuning (docs/plan-sandbox-track.md S4): economy on, both v2 knobs on where they exist, P7 grace 0 (raids stay big from the
## first second, also after a load), the drive without range limit or cooldown so the route can hop. Returns what was changed
## ({"prior": {name: old value}, "knobs_on": [...], "knobs_missing": [...]}) for `restore_tuning`.
static func apply_tuning(t: Tuning) -> Dictionary:
	var prior := {}
	var on: Array[String] = []
	var missing: Array[String] = []
	var set_values := {"econ_enabled": true, "raid_grace_s": 0.0, "raid_load_grace_s": 0.0, "jump_drive_range_ly": 1.0e6,
		"jump_drive_cooldown_s": 0.0}
	for k: String in set_values:
		prior[k] = t.get(k)
		t.set(k, set_values[k])
	for k in KNOBS:
		if _has_property(t, k):
			prior[k] = t.get(k)
			t.set(k, true)
			on.append(k)
		else:
			missing.append(k)
	return {"prior": prior, "knobs_on": on, "knobs_missing": missing}


static func restore_tuning(t: Tuning, changed: Dictionary) -> void:
	var prior := changed.get("prior", {}) as Dictionary
	for k: String in prior:
		t.set(k, prior[k])


static func _has_property(o: Object, name: String) -> bool:
	for p in o.get_property_list():
		if (p as Dictionary)["name"] == name:
			return true
	return false


# --- fixtures ------------------------------------------------------------------------------------------------------------

## The hull of a fortress with `turrets` mixed M weapons (turret, cannon, missile, flak in turn) on the two big faces.
## Returns null for a kind that is not a fortress.
static func fortress_grid(kind: String) -> VoxelGrid:
	if not FORTRESS.has(kind):
		return null
	var spec := FORTRESS[kind] as Dictionary
	var w := spec["w"] as int
	var layers := spec["layers"] as int
	var want := spec["turrets"] as int
	var margin := 3
	var g := VoxelGrid.new(w, layers + 2 * margin + 1, w)
	var y0 := margin
	for z in w:
		for y in range(y0, y0 + layers):
			for x in w:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(w / 2, y0 + layers / 2, w / 2, Blocks.CORE)
	var kinds: Array[int] = [Blocks.TURRET, Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M]
	var down := Modules.from_face(Vector3i(0, -1, 0), 0)
	var placed := 0
	# Top face first, then the bottom face (turrets pointing down), alternating so both carry the same number.
	var slots_up: Array[Vector3i] = []
	var slots_down: Array[Vector3i] = []
	for zi in range(1, w - 2, PITCH):
		for xi in range(1, w - 2, PITCH):
			slots_up.append(Vector3i(xi + 1, y0 + layers, zi + 1))
			slots_down.append(Vector3i(xi + 1, y0 - 1, zi + 1))
	var i := 0
	while placed < want and (i < slots_up.size() or i < slots_down.size()):
		if i < slots_up.size() and placed < want and Modules.stamp(g, slots_up[i], kinds[placed % 4], 0):
			placed += 1
		if i < slots_down.size() and placed < want and Modules.stamp(g, slots_down[i], kinds[placed % 4], down):
			placed += 1
		i += 1
	return g


## Turret units of the family TURRET (every M weapon counts) in `g`.
static func turret_count(g: VoxelGrid) -> int:
	return Modules.anchors(g, Blocks.TURRET).size()


## A new game of `seed_value` whose home station is the fixture `kind` ("starter" keeps the game's own base). `host` is a node in the
## tree (the station is built there for a moment, to take the snapshot the save format wants).
static func fixture_state(kind: String, seed_value: int, host: Node) -> GameState:
	var state := GameState.new_game(seed_value)
	if kind == "starter" or not FORTRESS.has(kind):
		return state
	var st := Station.new()
	host.add_child(st)
	var tilt := Main.STATION_TILT_DEG
	st.global_transform = Transform3D(Basis.from_euler(Vector3(deg_to_rad(tilt.x), deg_to_rad(tilt.y), deg_to_rad(tilt.z))), Main.STATION_POS)
	var g := fortress_grid(kind)
	st.setup_station({"grid": g, "voxel_size": 1.0})
	st.anchor = g.first_of(Blocks.CORE)
	var snap := GridCodec.body_snapshot(st)
	snap["storage"] = st.storage.duplicate()
	snap["shipyard_level"] = st.shipyard_level
	snap["factory"] = st.factory_snapshot()
	state.home = {"station": snap, "lost": false,
		"raid": {"phase": RaidDirector.Phase.CALM, "time_left": Tuning.g().raid_first_time, "raid_index": 0}}
	host.remove_child(st)
	st.free()
	return state


# --- fingerprints and route ------------------------------------------------------------------------------------------------

## {"econ", "faction"}: the two hashes B5 compares before and after a save and a load ("" when the state has no sim).
static func fingerprint(state: GameState) -> Dictionary:
	var out := {"econ": "", "faction": ""}
	if state == null or state.sim == null:
		return out
	out["faction"] = "%016x" % state.sim.fingerprint()
	if state.sim.econ != null:
		out["econ"] = "%016x" % state.sim.econ.fingerprint()
	return out


## The system of `type` nearest to the home system (hops over the lanes, ties by id); -1 when there is none.
static func nearest_of_type(state: GameState, type: int) -> int:
	var gal := state.galaxy
	var seen := {gal.home_id: true}
	var layer: Array[int] = [gal.home_id]
	while not layer.is_empty():
		var next: Array[int] = []
		for id in layer:
			for l in gal.links_of(id):
				var o := gal.other_end(l, id)
				if not seen.has(o):
					seen[o] = true
					next.append(o)
		next.sort()
		for id in next:
			if gal.get_system(id).type == type:
				return id
		layer = next
	return -1


## The route legs of a night in order: {"name", "system"} for each wanted leg. "core" is the nearest faction core, "trade" the
## nearest system where a bot can mine and sell ore (`MpScenario.find_mine_sell`, else the nearest trade hub), "pirate" the nearest
## pirate nest, "home" the home system. A leg without a system is left out and named in `missing`.
static func route(state: GameState, names: PackedStringArray) -> Dictionary:
	var legs: Array[Dictionary] = []
	var missing: Array[String] = []
	for n in names:
		var sid := -1
		match n:
			"home":
				sid = state.galaxy.home_id
			"core":
				sid = nearest_of_type(state, SystemInfo.Type.FACTION_CORE)
			"trade":
				var f := MpScenario.find_mine_sell(state)
				sid = f["system_id"] as int if not f.is_empty() else nearest_of_type(state, SystemInfo.Type.TRADE_HUB)
			"pirate":
				sid = nearest_of_type(state, SystemInfo.Type.PIRATE_NEST)
		if sid < 0:
			missing.append(n)
		else:
			legs.append({"name": n, "system": sid, "type": SystemInfo.TYPE_NAME[state.galaxy.get_system(sid).type]})
	return {"legs": legs, "missing": missing}


# --- probe windows -----------------------------------------------------------------------------------------------------------

## Percentiles of `samples` (ms) by nearest rank: {"n", "p50", "p95", "p99", "max"}, zeros for no samples. The input is left as it is.
static func percentiles(samples: PackedFloat64Array) -> Dictionary:
	var n := samples.size()
	if n == 0:
		return {"n": 0, "p50": 0.0, "p95": 0.0, "p99": 0.0, "max": 0.0}
	var s := samples.duplicate()
	s.sort()
	var out := {"n": n}
	for q: float in [0.5, 0.95, 0.99]:
		out["p%d" % roundi(q * 100.0)] = s[clampi(ceili(q * float(n)) - 1, 0, n - 1)]
	out["max"] = s[n - 1]
	return out


## One window of the probe as a small row: the TICK slot (the per-tick sum of the seven instrumented slots, about a fifth of a frame:
## diagnosis and B8) and the p95/max of every other live slot, plus the split ticks. B6 is judged on `wall`: the wall time of a
## whole physics frame (`wall_ok`, ms, the frames without a hull split); the split frames are counted apart (`wall_split`, B7).
## `fight_onset` says a fight began less than `FIGHT_ONSET_S` before the window ended (B6 reports those apart).
static func window_row(snap: Dictionary, game_t0: float, game_t1: float, fight_onset: bool, fighting: bool,
		wall_ok := PackedFloat64Array(), wall_split := PackedFloat64Array()) -> Dictionary:
	var slots := snap["slots"] as Dictionary
	var tick := slots.get("TICK", {}) as Dictionary
	var per := {}
	for k: String in slots:
		if k == "TICK":
			continue
		var r := slots[k] as Dictionary
		per[k] = {"n": r["n"], "p95": r["p95"], "max": r["max"]}
	var sp := snap["split"] as Dictionary
	return {"t0": game_t0, "t1": game_t1, "ticks": snap["ticks"], "onset": fight_onset, "fighting": fighting,
		"tick": {"n": tick.get("n", 0), "p50": tick.get("p50", 0.0), "p95": tick.get("p95", 0.0), "p99": tick.get("p99", 0.0),
			"max": tick.get("max", 0.0)},
		"wall": percentiles(wall_ok), "wall_split": {"n": wall_split.size(), "max": percentiles(wall_split)["max"]},
		"slots": per, "split": {"count": sp["count"], "max_ms": sp["max_ms"], "tick_max_ms": sp.get("tick_max_ms", 0.0), "checks": sp.get("checks", 0),
			"drops": sp.get("drops", 0), "pieces": sp.get("pieces", 0), "log": sp["log"]}}
