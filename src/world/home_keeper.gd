class_name HomeKeeper
extends Node
## Keeps the home system alive while the player is away (docs/plan-world-1.md decision 3): the home root is
## detached from the tree, the factory keeps ticking, raids are resolved as numbers (`RaidSim`) and their damage is
## applied when the player arrives again.

## The trade port's pickups were applied to the base's storage and credits (E9: the observation reads the order fills here).
signal pickups_applied(base_id: String, pickups: Array)

## World clock of the game; Main sets both, tests may leave them null.
var state: GameState
var events: WorldEvents

var away := false
var home_root: Node3D = null
var station: Station = null
var raid: RaidDirector = null
## The last raid reports (plan Builder 1, P6): a live wave the player leaves is closed here, an away raid adds its report, the
## damage of the pending ones is measured when it is applied. Optional.
var raid_log: RaidLog = null
## True once a raid took the core while away (or the station fell live): the home is gone.
var lost := false

var _parent: Node = null
## Accumulated result of raids resolved while away (see `pending`).
var _pending: Dictionary = {}
var _lost_cells: Array[Vector3i] = []


## The player leaves home: raiders of a live wave are resolved at once, the director switches to away mode, the home
## root is detached (kept in memory).
func leave(root: Node3D, st: Station, raid_director: RaidDirector) -> void:
	if away:
		return
	_bind()
	home_root = root
	station = st
	raid = raid_director
	if raid != null:
		var was_wave := raid.phase == RaidDirector.Phase.WAVE
		var idx := raid.raid_index
		var alive := raid.dismiss_raiders()
		if was_wave and raid_log != null:
			raid_log.live_interrupted(alive)
		if was_wave:
			if alive > 0:
				resolve(idx, alive, raid.dismissed_force)
			raid.end_wave()
		# A siege on the field: the ships that still live are resolved as numbers, once (resolve_attack ends it).
		var cur := raid.current_attack()
		if raid.attack_phase == RaidDirector.AttackPhase.WAVE and not cur.is_empty():
			var left := raid.dismiss_attack()
			if left.is_empty():
				raid.finish_attack(cur["event"] as int, {"win": true, "live": true, "turrets_lost": 0, "core_lost": false,
						"loot_frac": 0.0, "blocks_stolen": 0})
			else:
				if raid_log != null:
					var alive_ships := 0
					for n: Variant in left.values():
						alive_ships += n as int
					raid_log.live_interrupted(alive_ships)
				resolve_attack(_reduced(cur, left))
		raid.away = true
		if not raid.attack_due.is_connected(resolve_attack):
			raid.attack_due.connect(resolve_attack)
		if not raid.wave_resolved.is_connected(resolve):
			raid.wave_resolved.connect(resolve)
		if not raid.warning_started.is_connected(_on_warning):
			raid.warning_started.connect(_on_warning)
	away = true
	_parent = root.get_parent() if root != null else null
	if _parent != null:
		_parent.remove_child(root)


## The player is back: the root is attached again, damage and theft of the raids that came meanwhile are applied.
## Returns what was applied: {"turrets_lost", "blocks_stolen", "core_lost"} ({} when nothing was pending).
func arrive() -> Dictionary:
	if not away:
		return {}
	away = false
	if home_root != null and _parent != null and is_instance_valid(_parent) and home_root.get_parent() == null:
		_parent.add_child(home_root)
	_parent = null
	if raid != null:
		raid.away = false
	var out := _apply_pending()
	var m := get_parent() as Main
	if m != null and m.yard != null:   # the yard worked on while he was away
		m.yard.catch_up()
	return out


## Factory tick while away (call every physics tick).
func tick(delta: float) -> void:
	# A director that is switched off (process_mode DISABLED while the home is detached) would never reach the next
	# wave: the keeper carries its clock, so away raids come at the same world time as live ones.
	if away and raid != null and is_instance_valid(raid) and raid.process_mode == Node.PROCESS_MODE_DISABLED:
		raid._physics_process(delta)
	_listen()
	if away and not lost and station != null and is_instance_valid(station) and station.grid != null:
		station.tick_factory(delta)
		station.workshop.tick(delta)


## Shows what the workshop of the home station says. Checked every tick: the station can be replaced by a new body.
func _listen() -> void:
	_bind()
	var m := get_parent() as Main
	var st := m.station if m != null else station
	if st != null and is_instance_valid(st) and not st.workshop.notice.is_connected(_on_workshop):
		st.workshop.notice.connect(_on_workshop)


func _on_workshop(text: String) -> void:
	if events != null:
		events.notify.emit(text, WorldEvents.Level.INFO, "")


## Accumulated result of the raids resolved while away, {} when none:
## {"raids", "turrets_lost", "turret_cells", "blocks_stolen", "core_lost", "wins", "losses"}.
func pending() -> Dictionary:
	return _pending.duplicate(true)


## The home station stands again (creative repair): it is not lost, and no raid takes its core on arrival.
func forgive() -> void:
	lost = false
	_pending.erase("core_lost")


## `pending()` as plain JSON data for the save file ({} when nothing waits): turret cells as [x, y, z] arrays.
func pending_save() -> Dictionary:
	if _pending.is_empty():
		return {}
	var d := _pending.duplicate(true)
	d.erase("turret_cells")
	var cells: Array = []
	for c in _lost_cells:
		cells.append([c.x, c.y, c.z])
	d["cells"] = cells
	return d


## Counterpart of `pending_save` (a loaded game that was saved while raids waited for the player).
func pending_load(d: Dictionary) -> void:
	_pending = {}
	_lost_cells = []
	if d.is_empty():
		return
	for k: String in ["raids", "turrets_lost", "blocks_stolen", "wins", "losses"]:
		var v: Variant = d.get(k, 0)
		_pending[k] = int(v as float) if v is float else (v as int if v is int else 0)
	_pending["core_lost"] = d.get("core_lost", false) as bool
	for c: Variant in d.get("cells", []) as Array:
		var a := c as Array
		if a.size() == 3:
			_lost_cells.append(Vector3i(int(a[0] as float), int(a[1] as float), int(a[2] as float)))
	_pending["turret_cells"] = _lost_cells.duplicate()


## Runs `RaidSim` for a wave that came while away (RaidDirector.wave_resolved): loot comes out of the storage at once,
## turret losses and stolen blocks wait for `arrive`.
## The wave is `force` ({class: count}); without it the raid's planned mix (`RaidDirector.wave_force`, the one the
## warning showed), else `size` raiders.
func resolve(raid_index: int, size: int, force := {}) -> Dictionary:
	if lost or station == null or not is_instance_valid(station) or station.grid == null:
		return {}
	var level := raid.pirate_level if raid != null else 0
	var def := RaidSim.defence_of(station)
	var cells: Array[Vector3i] = []
	for c in def["turret_cells"] as Array[Vector3i]:
		if not _lost_cells.has(c):
			cells.append(c)
	def["turrets"] = cells.size()
	var wave := force
	if wave.is_empty() and raid != null and raid.wave_index == raid_index and RaidBudget.ships(raid.wave_force) == size:
		wave = raid.wave_force
	if wave.is_empty():
		wave = {ClassPower.RAIDER: size}
	var guards := _add_guards(def)
	var r := RaidSim.resolve_force(def, wave, level)
	_lose_guards(guards, r)
	var gone := mini(r["turrets_lost"] as int, cells.size())
	for k in gone:
		_lost_cells.append(cells[k])
	var loot := r["loot_frac"] as float
	var goods := station.take_share(loot)
	var p := _pending
	p["raids"] = (p.get("raids", 0) as int) + 1
	p["turrets_lost"] = (p.get("turrets_lost", 0) as int) + gone
	p["blocks_stolen"] = (p.get("blocks_stolen", 0) as int) + (r["blocks_stolen"] as int)
	p["core_lost"] = (p.get("core_lost", false) as bool) or (r["core_lost"] as bool)
	var won: bool = r["win"]
	p["wins"] = (p.get("wins", 0) as int) + (1 if won else 0)
	p["losses"] = (p.get("losses", 0) as int) + (0 if won else 1)
	p["turret_cells"] = _lost_cells.duplicate()
	var out := r.duplicate()
	out["raid_index"] = raid_index
	out["size"] = size
	out["force"] = wave.duplicate()
	out["strength"] = RaidBudget.strength(wave)
	out["turrets_lost"] = gone
	if raid_log != null:
		raid_log.away_resolved(raid_index, wave, r, station, cells, gone, goods)
	if r["core_lost"] as bool:
		lost = true
	_notify_result(out)
	if events != null:
		events.home_raid_resolved.emit(out)
	return out


## The same attack with the groups cut to the ships that are left per class.
static func _reduced(attack: Dictionary, left: Dictionary) -> Dictionary:
	var a := attack.duplicate(true)
	a.erase("state")
	var groups: Array[Dictionary] = []
	for g: Variant in a["groups"] as Array:
		var gd := (g as Dictionary).duplicate()
		var n := mini(RaidDirector._i(gd.get("count", 0)), RaidDirector._i(left.get(str(gd.get("class", "")), 0)))
		if n > 0:
			gd["count"] = n
			groups.append(gd)
	a["groups"] = groups
	return a


## Runs a faction siege that comes while away (`RaidDirector.attack_due`, or the live ships that are left when the
## player leaves): `RaidSim.resolve_battle` against the home defence without the turrets lost before, `core_immune`
## (never the core, never blocks), a storage tribute instead of theft. Damage waits for `arrive` like a pirate
## raid's. Ends the siege in the director once. Returns the result ({} when the home is gone).
func resolve_attack(attack: Dictionary) -> Dictionary:
	var id := RaidDirector._i(attack.get("event", -1))
	if lost or station == null or not is_instance_valid(station) or station.grid == null:
		if raid != null and is_instance_valid(raid):
			raid.finish_attack(id, {"win": false, "turrets_lost": 0, "core_lost": false, "loot_frac": 0.0, "blocks_stolen": 0})
		return {}
	var def := RaidSim.defence_of(station)
	var cells: Array[Vector3i] = []
	for c in def["turret_cells"] as Array[Vector3i]:
		if not _lost_cells.has(c):
			cells.append(c)
	def["turrets"] = cells.size()
	var groups: Array[Dictionary] = []
	for g: Variant in attack.get("groups", []) as Array:
		groups.append((g as Dictionary).duplicate())
	var opts := (attack.get("opts", {}) as Dictionary).duplicate()
	opts["core_immune"] = true
	opts["steal"] = false
	var guards := _add_guards(def)
	var r := RaidSim.resolve_battle(def, groups, opts)
	_lose_guards(guards, r)
	var gone := mini(r["turrets_lost"] as int, cells.size())
	for k in gone:
		_lost_cells.append(cells[k])
	var loot := r["loot_frac"] as float
	var goods := station.take_share(loot)
	var p := _pending
	p["raids"] = (p.get("raids", 0) as int) + 1
	p["turrets_lost"] = (p.get("turrets_lost", 0) as int) + gone
	p["blocks_stolen"] = p.get("blocks_stolen", 0) as int
	p["core_lost"] = p.get("core_lost", false) as bool
	var won: bool = r["win"]
	p["wins"] = (p.get("wins", 0) as int) + (1 if won else 0)
	p["losses"] = (p.get("losses", 0) as int) + (0 if won else 1)
	p["turret_cells"] = _lost_cells.duplicate()
	var out := r.duplicate()
	out["event"] = id
	out["turrets_lost"] = gone
	out["blocks_stolen"] = 0
	out["core_lost"] = false
	out["text"] = RaidDirector.attack_text(attack, out, state.home_title("your station") if state != null else "your station")
	if raid_log != null:
		raid_log.away_resolved(id, RaidLog.siege_force(attack), out, station, cells, gone, goods, str(attack.get("faction", "")))
	if events != null:
		events.notify.emit(out["text"] as String, WorldEvents.Level.WARN if not won else WorldEvents.Level.INFO, "")
	if raid != null and is_instance_valid(raid):
		raid.finish_attack(id, out)
	return out


## The captains' ships that guard the station join the defence, one group each. Returns {group name: hangar id}.
func _add_guards(def: Dictionary) -> Dictionary:
	var m := get_parent() as Main
	var ids := {}
	if m == null or m.crew == null:
		return ids
	var ships: Array[Dictionary] = []
	for g in m.crew.guards():
		var key := "guard %d" % ids.size()
		ships.append(RaidSim.guard_group(key, g))
		ids[key] = g["ship"]
	if not ships.is_empty():
		def["ships"] = ships
	return ids


## Tells the data which guards did not come through `r`.
func _lose_guards(ids: Dictionary, r: Dictionary) -> void:
	var gone: Array[int] = []
	for key: String in ids:
		if not (r.get("defenders_left", {}) as Dictionary).has(key) and (ids[key] as int) > 0:
			gone.append(ids[key] as int)
	if not gone.is_empty():
		(get_parent() as Main).crew.guards_lost(gone)


func _notify_result(r: Dictionary) -> void:
	if events == null:
		return
	if r["core_lost"] as bool:
		events.notify.emit("%s destroyed" % _title(), WorldEvents.Level.DANGER, "")
		return
	var n_t := r["turrets_lost"] as int
	var n_b := r["blocks_stolen"] as int
	var won: bool = r["win"]
	var head := "%s %s" % [_title(), "repelled a raid" if won else "was raided"]
	events.notify.emit("%s: %d turret%s lost, %d blocks stolen" % [head, n_t, "" if n_t == 1 else "s", n_b],
			WorldEvents.Level.WARN, "")


func _title() -> String:
	return state.home_title() if state != null else "Home station"


## Applies `_pending` to the (re-attached) station.
func _apply_pending() -> Dictionary:
	var p := _pending
	_pending = {}
	var cells := _lost_cells
	_lost_cells = []
	if p.is_empty() or station == null or not is_instance_valid(station) or station.grid == null:
		return {}
	var out := {"turrets_lost": 0, "blocks_stolen": 0, "core_lost": false}
	var ctx := raid_log.apply_begin(station) if raid_log != null else {}
	var taken: Array[Vector3i] = []
	# Turrets first (outermost first, as resolved): exactly the turret (it breaks as a whole), radius 0 (the sphere's 0.9 cell floor reaches
	# the cell itself and no neighbour; a 2.5 m blast took 65 blocks with 5 turrets, N5).
	for c in cells:
		var k := station.grid.index(c.x, c.y, c.z)
		if station.grid.cells[k] != 0:
			station.damage_sphere(station.cell_world(k), 0.0, 1.0e6, 1.0, 1.0, null)
			out["turrets_lost"] = (out["turrets_lost"] as int) + 1
	var n_stolen := p.get("blocks_stolen", 0) as int
	if n_stolen > 0:
		var take := Theft.safe_subset(station, Theft.candidates(station, n_stolen))
		taken = take
		if not take.is_empty():
			station.remove_cells(take)
		out["blocks_stolen"] = take.size()
		if state != null:
			state.stolen_total += take.size()
		if events != null and not take.is_empty():
			events.blocks_stolen.emit(take.size())
	if p.get("core_lost", false) as bool:
		var core := Theft.core_cell(station)
		station.damage_sphere(station.cell_world(station.grid.index(core.x, core.y, core.z)), 3.0, 1.0e7, 1.0, 1.0, null)
		out["core_lost"] = true
	if raid_log != null:
		raid_log.apply_end(ctx, station if is_instance_valid(station) else null, taken)
	return out


func _on_warning(_raid_index: int, _size: int, seconds: float) -> void:
	if not away or lost or events == null:
		return
	var hops := route_hops()
	var text := "%s: raid in %d s." % [_title(), int(roundf(seconds))]
	if raid != null and not raid.wave_force.is_empty():
		text += " Force: %s." % RaidBudget.text(raid.wave_force)
	if hops > 0:
		text += " Route home: %d gate%s" % [hops, "" if hops == 1 else "s"]
	events.notify.emit(text, WorldEvents.Level.DANGER, "map")


## Gates between the current system and home (0 when unknown).
func route_hops() -> int:
	if state == null or state.galaxy == null:
		return 0
	var path := state.galaxy.route(state.current_system, state.galaxy.home_id, state)
	return maxi(path.size() - 1, 0)


## Applies the trade port's pickups of `base_id` (`EconSim.step` result "pickups": [{"item", "units", "credits", "shipment"}])
## to the base's storage and the owner's credits, also while the player is away (the detached station keeps its storage).
## Units clamp at 0 and at the station's capacity, credits at 0 (`PlayerRecord`). Stage 1: the base is "home" and its owner
## is the local record. Returns {"units": net units, "credits": net credits} of what was applied.
func apply_pickups(base_id: String, pickups: Array) -> Dictionary:
	var out := {"units": 0.0, "credits": 0}
	if base_id != Bases.HOME or pickups.is_empty():
		return out
	_bind()
	var st := station
	var m := get_parent() as Main
	if (st == null or not is_instance_valid(st)) and m != null:
		st = m.station
	if st == null or not is_instance_valid(st):
		return out
	var rec: PlayerRecord = null
	var seats := Seats.of(m) if m != null else null
	if seats != null:
		rec = seats.record
	elif state != null:
		rec = PlayerRecord.new(state)
	for e: Dictionary in pickups:
		var item := str(e.get("item", ""))
		var units := e.get("units", 0.0) as float
		if item != "" and units != 0.0:
			var before := st.amount(item)
			st.storage[item] = clampf(before + units, 0.0, maxf(st.capacity(), before))
			out["units"] = (out["units"] as float) + (st.amount(item) - before)
		var credits := e.get("credits", 0) as int
		if credits != 0 and rec != null:
			var had := rec.credits()
			out["credits"] = (out["credits"] as int) + (rec.add_credits(credits) - had)
	pickups_applied.emit(base_id, pickups)
	return out


func _bind() -> void:
	var m := get_parent() as Main
	if m == null:
		return
	if state == null:
		state = m.state
	if events == null:
		events = m.events
