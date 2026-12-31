class_name RaidLog
extends Node
## The last `RaidReport.MAX_KEPT` raid reports of the home station (plan Builder 1, P6). A live raid is recorded from the
## director's signals, the turrets' shots and a grid snapshot taken when the wave spawns; an away raid is made by
## `HomeKeeper.resolve` from the `RaidSim` result and finished by `apply_begin` / `apply_end` when the player is back and the
## damage is really applied to the grid. Both ways give the same fields (`RaidReport`).

## A report is complete (live: the wave is over; away: the damage was applied).
signal reported(report: Dictionary)

var reports: Array[Dictionary] = []
var director: RaidDirector
## The station's turrets: who shot last at a raider is who gets its kill. Optional (without it kills are "other").
var turrets: TurretSystem

# The open live report and what belongs to it.
var _live: Dictionary = {}
var _snap: Dictionary = {}
var _roster: Dictionary = {}      # padded anchor index -> the entry of the report's "turrets"
var _roster_id: Dictionary = {}   # padded anchor index -> block id it had
var _shooter: Dictionary = {}     # Ship -> padded anchor index of the turret that fired at it last
var _clock := 0.0
var _close_in := -1.0
var _connected_turrets: TurretSystem


## Listens to `d` (the raid director of the home station).
func bind(d: RaidDirector) -> void:
	director = d
	d.wave_began.connect(_on_wave_began)
	d.raider_spawned.connect(_on_raider_spawned)
	d.raider_escaped.connect(_on_escaped)
	d.wave_cleared.connect(_on_cleared)
	d.blocks_stolen.connect(_on_stolen)
	d.station_lost.connect(_on_station_lost)
	d.besieger_spawned.connect(_on_besieger_spawned)
	d.attack_resolved.connect(_on_siege_resolved)


func newest() -> Dictionary:
	return reports[reports.size() - 1] if not reports.is_empty() else {}


## The losses of the raid that is still on, as a report that only carries its repair list; {} between raids.
func so_far() -> Dictionary:
	if _live.is_empty() or director == null or not is_instance_valid(director) or director.station == null:
		return {}
	var r := RaidReport.empty("live", _live["raid_index"] as int, {})
	RaidReport.set_fix(r, RaidReport.fix_fields(_snap, RaidReport.diff(_snap, director.station)))
	return r


## The reports to save (deep copies, oldest first).
func save() -> Array:
	var out: Array = []
	for r in reports:
		out.append(r.duplicate(true))
	return out


## Counterpart of `save`: replaces the kept reports (at most `MAX_KEPT`, the newest).
func load_saved(list: Array) -> void:
	reports.clear()
	for v: Variant in list:
		if v is Dictionary:
			var r := RaidReport.normalize(v as Dictionary)
			if not r.is_empty():
				reports.append(r)
	while reports.size() > RaidReport.MAX_KEPT:
		reports.pop_front()


func _push(r: Dictionary) -> void:
	r["text"] = RaidReport.summary(r)
	reports.append(r)
	while reports.size() > RaidReport.MAX_KEPT:
		reports.pop_front()


func _time() -> float:
	return director.game_time() if director != null and is_instance_valid(director) else 0.0


# --- live raids ---------------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if _live.is_empty():
		return
	_clock += delta
	if _close_in >= 0.0:
		_close_in -= delta
		if _close_in <= 0.0:
			_finish_live(_cleared_outcome())


## The turrets of `body` as report entries, keyed by anchor index: every TURRET family anchor and PD_S.
func _roster_of(body: VoxelBody) -> void:
	_roster.clear()
	_roster_id.clear()
	if body == null or not is_instance_valid(body) or body.grid == null:
		return
	var g := body.grid
	var all := Modules.anchors(g, Blocks.TURRET)
	all.append_array(Modules.anchors(g, Blocks.PD_S))
	all.sort()
	for i in all:
		_add_turret(g, i)


func _add_turret(g: VoxelGrid, i: int) -> Dictionary:
	var d := Weapons.for_block(g.cells[i])
	var c := g.coords(i)
	var e := {"cell": [c.x, c.y, c.z], "weapon": d.id if d != null else Blocks.NAME[g.cells[i]].to_lower(), "kills": 0, "lost": false}
	_roster[i] = e
	_roster_id[i] = g.cells[i]
	return e


## The report opens with the first ship: what the jump in already damages or loses belongs to it.
func _on_wave_began(index: int, size: int) -> void:
	_open_live(index, director.wave_force, size)


## A faction siege gets the same report as a raid, under its event id. It opens with the first ship too.
func _on_besieger_spawned(ship: Ship) -> void:
	var attack := director.current_attack()
	var id := RaidDirector._i(attack.get("event", -1))
	if not _is_siege(id):
		var force := siege_force(attack)
		_open_live(id, force, RaidBudget.ships(force))
		_live["siege"] = str(attack.get("faction", ""))
	_on_raider_spawned(ship, null)


func _is_siege(event_id: int) -> bool:
	return not _live.is_empty() and (_live["siege"] as String) != "" and (_live["raid_index"] as int) == event_id


func _on_siege_resolved(event_id: int, result: Dictionary) -> void:
	if not _is_siege(event_id):
		return
	_live["escaped"] = maxi((_live["ships"] as int) - (_live["killed"] as int), 0)
	var won := result.get("win", false) as bool
	var core_lost := result.get("core_lost", false) as bool
	_finish_live("station_lost" if core_lost else ("repelled" if won else "raided"))


## {class: count} of the groups of a siege.
static func siege_force(attack: Dictionary) -> Dictionary:
	var out := {}
	for g: Variant in attack.get("groups", []) as Array:
		var gd := g as Dictionary
		var c := str(gd.get("class", ""))
		var n := RaidDirector._i(gd.get("count", 0))
		if n > 0:
			out[c] = (out.get(c, 0) as int) + n
	return out


func _open_live(index: int, force: Dictionary, ships: int) -> void:
	if not _live.is_empty():
		_finish_live("interrupted")
	var st := director.station
	_live = RaidReport.empty("live", index, force)
	_live["ships"] = ships
	_snap = RaidReport.snapshot(st)
	_roster_of(st)
	_shooter.clear()
	_clock = 0.0
	_close_in = -1.0
	_watch_turrets()


func _watch_turrets() -> void:
	if turrets == _connected_turrets:
		return
	if _connected_turrets != null and is_instance_valid(_connected_turrets) and _connected_turrets.turret_fired.is_connected(_on_turret_fired):
		_connected_turrets.turret_fired.disconnect(_on_turret_fired)
	_connected_turrets = turrets
	if turrets != null:
		turrets.turret_fired.connect(_on_turret_fired)


func _on_turret_fired(k: int) -> void:
	if _live.is_empty() or turrets == null:
		return
	var s := turrets.target_of(k)
	if s != null:
		_shooter[s] = turrets.anchor_index_of(k)


func _on_raider_spawned(ship: Ship, _ai: PirateAI) -> void:
	ship.died.connect(_on_raider_died.bind(ship))


func _on_raider_died(ship: Ship) -> void:
	if _live.is_empty():
		return
	_live["killed"] = (_live["killed"] as int) + 1
	var by := ship.last_hit_by if is_instance_valid(ship.last_hit_by) else null
	var killer := _ship_of(by)
	if killer != null and killer == director.player:
		_live["kills_player"] = (_live["kills_player"] as int) + 1
		return
	var i := _shooter.get(ship, -1) as int
	if i >= 0:
		var e := (_roster.get(i) as Dictionary) if _roster.has(i) else _late_turret(i)
		if not e.is_empty():
			e["kills"] = (e["kills"] as int) + 1
			return
	_live["kills_other"] = (_live["kills_other"] as int) + 1


## A turret built after the wave came: it joins the roster at its first kill.
func _late_turret(i: int) -> Dictionary:
	var st := director.station
	if st == null or not is_instance_valid(st) or st.grid == null or i >= st.grid.cells.size() or st.grid.cells[i] == 0:
		return {}
	return _add_turret(st.grid, i)


static func _ship_of(o: Object) -> Ship:
	var vb := o as VoxelBody
	var hops := 0
	while vb != null and is_instance_valid(vb) and hops < 8:
		if vb is Ship:
			return vb as Ship
		vb = vb.source_body
		hops += 1
	return null


func _on_escaped(_ship: Ship) -> void:
	if not _live.is_empty():
		_live["escaped"] = (_live["escaped"] as int) + 1


func _on_stolen(count: int) -> void:
	if not _live.is_empty():
		var st := _live["stolen"] as Dictionary
		st["blocks"] = (st["blocks"] as int) + count


func _on_cleared(_index: int) -> void:
	# A short tail: the last beam, burning chunks and a split that follows the last hit still count.
	if not _live.is_empty():
		_close_in = Tuning.g().raid_end_delay


## How a cleared wave ended, by the same rule as an away raid (win = nobody got away): "raided" when a raider escaped or took
## blocks, else "repelled".
func _cleared_outcome() -> String:
	var took := ((_live["stolen"] as Dictionary)["blocks"] as int) > 0
	return "raided" if (_live["escaped"] as int) > 0 or took else "repelled"


func _on_station_lost() -> void:
	if not _live.is_empty():
		_finish_live("station_lost")


## The player leaves while the wave is on: the report so far is closed ("interrupted"), `alive` raiders go on as numbers.
func live_interrupted(alive: int) -> void:
	if _live.is_empty():
		return
	_live["survivors"] = alive
	_finish_live("interrupted")


func _finish_live(outcome: String) -> void:
	if _live.is_empty():
		return
	var r := _live
	_live = {}
	var st := director.station if director != null and is_instance_valid(director) else null
	var d := RaidReport.diff(_snap, st)
	RaidReport.set_loss(r, d["counts"] as Dictionary, d["exact"] as bool, d["part"] as Dictionary)
	# A destroyed station has nothing to repair; any other loss leaves the cells the repair button puts back.
	if outcome != "station_lost" and st != null:
		RaidReport.set_fix(r, RaidReport.fix_fields(_snap, d))
	r["outcome"] = outcome
	r["win"] = outcome == "repelled"
	r["seconds"] = _clock
	r["time"] = _time()
	var live_turrets: Array[Dictionary] = []
	var g: VoxelGrid = st.grid if st != null and is_instance_valid(st) and st.grid != null else null
	var idx: Array = _roster.keys()
	idx.sort()
	for k: Variant in idx:
		var e := _roster[k] as Dictionary
		var i := k as int
		e["lost"] = g == null or i >= g.cells.size() or g.cells[i] != (_roster_id[i] as int)
		live_turrets.append(e)
	r["turrets"] = live_turrets
	_roster.clear()
	_roster_id.clear()
	_shooter.clear()
	_snap = {}
	_push(r)
	reported.emit(r)


# --- away raids ---------------------------------------------------------------------------------

## A raid of `force` was resolved as numbers while the player is away (`HomeKeeper.resolve`). `res` is the `RaidSim` result
## (win, pirates_left, core_lost, seconds, blocks_stolen), `cells` the turrets that stood before it (outermost first), `gone`
## how many of them fell (the first ones), `goods` what was looted from the storage {item: units}. The damage waits for the
## player: the report is `pending` until `apply_end`. A siege passes its faction as `siege` (and its event id as index).
func away_resolved(raid_index: int, force: Dictionary, res: Dictionary, station: VoxelBody, cells: Array[Vector3i], gone: int,
		goods: Dictionary, siege := "") -> Dictionary:
	var r := RaidReport.empty("away", raid_index, force)
	r["siege"] = siege
	var ships := RaidBudget.ships(force)
	var left := RaidSim._i(res.get("pirates_left", 0))
	r["pending"] = true
	r["time"] = _time()
	var won := res.get("win", false) as bool
	var core_lost := res.get("core_lost", false) as bool
	r["win"] = won
	r["outcome"] = "station_lost" if core_lost else ("repelled" if won else "raided")
	r["seconds"] = RaidSim._f(res.get("seconds", 0.0))
	r["killed"] = maxi(ships - left, 0)
	r["survivors"] = left
	var g: VoxelGrid = station.grid if station != null and is_instance_valid(station) else null
	var roster: Array[Dictionary] = []
	for k in cells.size():
		var c := cells[k]
		var id := g.get_at(c.x, c.y, c.z) if g != null else 0
		var d := Weapons.for_block(id)
		roster.append({"cell": [c.x, c.y, c.z], "weapon": d.id if d != null else Blocks.NAME[id].to_lower(), "kills": 0, "lost": k < gone})
	_share_kills(roster, r["killed"] as int)
	r["turrets"] = roster
	r["stolen"] = {"blocks": 0, "goods": goods.duplicate()}
	r["stolen_req"] = RaidSim._i(res.get("blocks_stolen", 0))
	_push(r)
	return r


## The model fights with all turrets at once, so it has no kills per turret: the kills are shared out as evenly as
## possible, standing turrets first (`kills_exact` is false for such a report).
static func _share_kills(roster: Array[Dictionary], killed: int) -> void:
	if roster.is_empty() or killed <= 0:
		return
	var order: Array[Dictionary] = []
	for e in roster:
		if not (e["lost"] as bool):
			order.append(e)
	for e in roster:
		if e["lost"] as bool:
			order.append(e)
	for k in killed:
		var e := order[k % order.size()]
		e["kills"] = (e["kills"] as int) + 1


## The player is back and the keeper is about to apply the damage of the pending raids to `station`: takes the snapshot to
## diff against and the cells each pending raid will take (its lost turrets with their module cells). Returns the context
## for `apply_end`, {} when nothing is pending.
func apply_begin(station: VoxelBody) -> Dictionary:
	var pend: Array[Dictionary] = []
	var claims: Array[PackedInt32Array] = []
	for r in reports:
		if r["pending"] as bool:
			pend.append(r)
			var cl := PackedInt32Array()
			if station != null and is_instance_valid(station) and station.grid != null:
				var g := station.grid
				for t: Variant in r["turrets"] as Array:
					var td := t as Dictionary
					if not (td["lost"] as bool):
						continue
					var c := td["cell"] as Array
					var anchor := Vector3i(c[0] as int, c[1] as int, c[2] as int)
					var mc := Modules.module_cells(g, anchor)
					if mc.is_empty():
						mc.append(anchor)
					for m in mc:
						cl.append(g.index(m.x, m.y, m.z))
			claims.append(cl)
	if pend.is_empty():
		return {}
	return {"snap": RaidReport.snapshot(station), "reports": pend, "claims": claims}


## The damage is applied: `take` are the cells the keeper removed as theft (in the order of `Theft.candidates`). Diffs the grid
## against the snapshot and divides the loss between the pending raids: a cell belongs to the raid whose lost turret module
## or whose share of `take` it is (raid by raid in the order they came, each takes as many as it was due), the rest (a split
## off piece, the core) to the first raid that lost a turret or stole, else the first. The sum of the reports is the diff.
func apply_end(ctx: Dictionary, station: VoxelBody, take: Array[Vector3i]) -> void:
	if ctx.is_empty():
		return
	var pend := ctx["reports"] as Array
	var claims := ctx["claims"] as Array
	var d := RaidReport.diff(ctx["snap"] as Dictionary, station)
	var n := pend.size()
	var owner_of := {}
	var stolen_n: Array[int] = []
	var residual := -1
	var g: VoxelGrid = station.grid if station != null and is_instance_valid(station) and station.grid != null else null
	var off := 0
	for i in n:
		var r := pend[i] as Dictionary
		for c: int in claims[i] as PackedInt32Array:
			owner_of[c] = i
		var due := r.get("stolen_req", 0) as int
		var got := 0
		for k in range(off, mini(off + due, take.size())):
			if g != null:
				owner_of[g.index(take[k].x, take[k].y, take[k].z)] = i
			got += 1
		off += due
		stolen_n.append(got)
		if residual < 0 and ((claims[i] as PackedInt32Array).size() > 0 or due > 0):
			residual = i
	if residual < 0:
		residual = 0
	var counts: Array[Dictionary] = []
	var parts: Array[Dictionary] = []
	var picks: Array[PackedInt32Array] = []
	for i in n:
		counts.append({})
		parts.append({})
		picks.append(PackedInt32Array())
	if d["exact"] as bool:
		var idx := d["idx"] as PackedInt32Array
		var ids := d["ids"] as PackedByteArray
		var part_of := d["part_of"] as PackedByteArray
		for k in idx.size():
			var o := owner_of.get(idx[k], residual) as int
			counts[o][ids[k]] = (counts[o].get(ids[k], 0) as int) + 1
			picks[o].append(k)
			if part_of[k] != 0:
				parts[o][part_of[k]] = (parts[o].get(part_of[k], 0) as int) + 1
	else:
		counts[residual] = d["counts"] as Dictionary
	for i in n:
		var r := pend[i] as Dictionary
		RaidReport.set_loss(r, counts[i], d["exact"] as bool, parts[i])
		if (r["outcome"] as String) != "station_lost":
			RaidReport.set_fix(r, RaidReport.fix_fields(ctx["snap"] as Dictionary, d, picks[i], true))
		(r["stolen"] as Dictionary)["blocks"] = stolen_n[i]
		r["pending"] = false
		r["time"] = _time()
		r.erase("stolen_req")
		r["text"] = RaidReport.summary(r)
		reported.emit(r)
