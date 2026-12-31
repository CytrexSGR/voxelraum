class_name SandboxCensus
extends Node
## Live census and progress table of the sandbox track (S2, docs/plan-sandbox-track.md). A child of `Main`, added only
## while the live instrumentation is on (`PerfProbe.live`); with it off this node does not exist and nothing changes.
##
## Every `CENSUS_S` game seconds (5 game minutes) one row: the populations the layer-B bounds B1 talk about, RSS and the
## engine's `OBJECT_COUNT` / `OBJECT_NODE_COUNT`. Every `PROGRESS_S` game seconds one position sample per NPC pilot,
## from which the progress table says what each NPC did in the last `WINDOW_S`. Read-only: it never touches a ship.
## Rows are static, so a scene reload (save/load in a soak) keeps them; `reset()` empties them.

const CENSUS_S := 300.0
const PROGRESS_S := 5.0
## Window of the progress table (B2).
const WINDOW_S := 300.0
## Path length in the window below which an NPC counts as not moving (m). A ship at cruise speed 55 m/s covers 16 km.
const STUCK_PATH_M := 30.0
## Phases in which standing still is the job (B2 exempts WAIT, dock and HOLD): WAIT at the dock, WORK holds at the rock, DONE.
const EXEMPT_PHASES: Array[int] = [NpcPilot.Phase.WAIT, NpcPilot.Phase.WORK, NpcPilot.Phase.DONE]
## Population bounds of B1 that are not a Tuning value.
const LIMIT_SHUTTLES := 6
const LIMIT_DEBRIS := 80
const LIMIT_SHIPMENTS := 160

## All census rows since `reset()` (oldest first).
static var rows: Array[Dictionary] = []

var main: Main
## Cadences; tests set shorter ones.
var census_s := CENSUS_S
var progress_s := PROGRESS_S
var window_s := WINDOW_S
var _next_census := -1.0
var _next_progress := -1.0
## ship instance id -> {"born": world time first seen, "pos": Array[Vector3] ring (newest last), "t": last world time}
var _track: Dictionary = {}
var _split_seen := 0
var _split_since := false
var _last_table: Array[Dictionary] = []


static func reset() -> void:
	rows.clear()


## The B1 bounds as {field: limit}. Tuning values are read now, so a soak tuning shows up here. `traffic` counts every ship of `Traffic`: the
## regular slots (at most `traffic_max`) and the shipment freighters (`Traffic.sync_shipments`, at most `traffic_max` of their own), so the bound is twice
## `traffic_max` (S13: with the economy on and the start surplus, a shipment freighter flies next to a full set of regular traffic from the first minute).
static func limits() -> Dictionary:
	var t := Tuning.g()
	return {
		"traffic": 2 * t.traffic_max, "battle_ships": t.battle_live_max_ships, "shuttles": LIMIT_SHUTTLES,
		"wrecks": t.wrecks_max, "debris": LIMIT_DEBRIS, "shipments": LIMIT_SHIPMENTS, "raiders": t.raid_max_ships,
	}


## The fields of `row` that are above their B1 bound, as "field=value>limit".
static func b1_violations(row: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var lim := limits()
	for k: String in lim:
		if (row.get(k, 0) as int) > (lim[k] as int):
			out.append("%s=%d>%d" % [k, row[k] as int, lim[k] as int])
	return out


func _ready() -> void:
	name = "SandboxCensus"
	main = get_parent() as Main


func _physics_process(_delta: float) -> void:
	if main == null or main.state == null:
		return
	var now := main.state.world_time
	if _next_progress < 0.0:
		_next_progress = now + progress_s
		_next_census = now + census_s
		_split_seen = PerfProbe.live_split_count()
		return
	if now >= _next_progress:
		# A time jump (`debug_advance`, a load) makes the positions of the window meaningless: start over.
		if now - _next_progress > 3.0 * progress_s:
			_track.clear()
		_next_progress = now + progress_s
		sample_progress(now)
	if now >= _next_census:
		_next_census = now + census_s
		take(now)


## One census row now; appended to `rows` and printed as `CENSUS {...}`.
func take(now: float) -> Dictionary:
	var row := census_row(main, now)
	row["stuck"] = _last_table.filter(func(r: Dictionary) -> bool: return r["stuck"] as bool).size()
	rows.append(row)
	print("CENSUS ", JSON.stringify(row))
	return row


## The census row of `m` at world time `now` (no state of its own, tests call it directly).
static func census_row(m: Main, now: float) -> Dictionary:
	var row := {
		"t": now, "wall_s": float(Time.get_ticks_msec()) * 0.001, "tick": Engine.get_physics_frames(),
		"traffic": 0, "battle_ships": 0, "shuttles": 0, "wrecks": 0, "debris": 0, "shipments": 0, "raiders": 0, "pilots": 0,
		"rss_mb": rss_mb(), "objects": int(Performance.get_monitor(Performance.OBJECT_COUNT)),
		"nodes": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
		"orphans": int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)),
		"split_ticks": PerfProbe.live_split_count(),
	}
	if m == null or not is_instance_valid(m):
		return row
	if m.traffic != null:
		row["traffic"] = m.traffic.ships().size()
	if m.live != null:
		row["battle_ships"] = m.live.ships().size()
	if m.escape != null:
		row["shuttles"] = m.escape.npc_shuttles().size()
		var npc_wrecks := 0
		for w in m.escape.wrecks():
			if not w.player_wreck:
				npc_wrecks += 1
		row["wrecks"] = npc_wrecks
	var dp := VoxelBody.debris_parent
	if dp != null and is_instance_valid(dp):
		var d := 0
		for c in dp.get_children():
			var vb := c as VoxelBody
			if vb != null and vb.is_debris:
				d += 1
		row["debris"] = d
	if m.state != null and m.state.sim != null and m.state.sim.econ != null:
		row["shipments"] = m.state.sim.econ.shipments.size()
	if m.raid != null:
		row["raiders"] = m.raid.raiders().size()
	row["pilots"] = pilots_of(m).size()
	return row


## Resident set size of this process in MB (/proc/self/statm), 0.0 where that file does not exist.
static func rss_mb() -> float:
	var f := FileAccess.open("/proc/self/statm", FileAccess.READ)
	if f == null:
		return 0.0
	# /proc files report length 0, so get_as_text() is empty: read a line.
	var parts := f.get_line().split(" ")
	if parts.size() < 2:
		return 0.0
	return float(parts[1].to_int()) * 4096.0 / 1048576.0


## Every NPC pilot in the world: traffic, live battle and shuttle ships (freed ones skipped).
static func pilots_of(m: Main) -> Array[NpcPilot]:
	var ships: Array[Ship] = []
	if m.traffic != null:
		ships.append_array(m.traffic.ships())
	if m.live != null:
		ships.append_array(m.live.ships())
	if m.escape != null:
		ships.append_array(m.escape.npc_shuttles())
	var out: Array[NpcPilot] = []
	for s in ships:
		if s == null or not is_instance_valid(s):
			continue
		var p := s.get_node_or_null("NpcPilot") as NpcPilot
		if p != null and not out.has(p):
			out.append(p)
	return out


## One position sample per pilot at world time `now`; rebuilds the table (`table()`).
func sample_progress(now: float) -> void:
	var keep := {}
	var cap := int(window_s / progress_s) + 1
	for p in pilots_of(main):
		var id := p.ship.get_instance_id()
		keep[id] = true
		var tr := _track.get(id, {}) as Dictionary
		if tr.is_empty():
			tr = {"born": now, "pos": [] as Array[Vector3]}
			_track[id] = tr
		var ring := tr["pos"] as Array[Vector3]
		ring.append(p.ship.global_position)
		if ring.size() > cap:
			ring.pop_front()
	for id: int in _track.keys():
		if not keep.has(id):
			_track.erase(id)
	var sc := PerfProbe.live_split_count()
	_split_since = sc > _split_seen
	_split_seen = sc
	_last_table = build_table(main, _track, now, _split_since, progress_s, window_s)


## The progress table of the last sample: one row per NPC pilot {id, ship, faction, mode, phase, age_s, path_m, net_m,
## window_s, exempt, stuck, split}. `path_m` is the way flown in the window, `net_m` the distance between its first and last
## sample. `stuck` = a full window (age and samples), under STUCK_PATH_M of path, phase not exempt. `split` marks a
## sample taken in a tick span with a hull split (its 0.2 to 1.2 s hitch makes a sample unreliable).
func table() -> Array[Dictionary]:
	return _last_table


static func build_table(m: Main, track: Dictionary, now: float, split: bool, step_s := PROGRESS_S, win_s := WINDOW_S) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for p in pilots_of(m):
		var id := p.ship.get_instance_id()
		var tr := track.get(id, {}) as Dictionary
		if tr.is_empty():
			continue
		var ring := tr["pos"] as Array[Vector3]
		var path := 0.0
		for i in range(1, ring.size()):
			path += ring[i].distance_to(ring[i - 1])
		var net := ring[0].distance_to(ring[ring.size() - 1]) if ring.size() > 1 else 0.0
		var window := float(ring.size() - 1) * step_s
		var age := now - (tr["born"] as float)
		var exempt := EXEMPT_PHASES.has(int(p.phase))
		out.append({
			"id": id, "ship": p.ship.name, "faction": p.ship.faction_id, "mode": NpcPilot.Mode.keys()[p.mode],
			"phase": NpcPilot.Phase.keys()[p.phase], "age_s": age, "path_m": path, "net_m": net, "window_s": window,
			"exempt": exempt, "stuck": window >= win_s - 0.5 and path < STUCK_PATH_M and not exempt, "split": split,
		})
	return out
