class_name CaptainLive
extends Node
## His captains' ships in the system he is in (docs/plan-sandbox-4-captains.md, lane C2): a ship that is only a line of data
## elsewhere (`Captains`) flies here as a real one at the right place of its way, guards fight at home, escorts fly with him.
## A child of Main. Everything that happens to such a ship goes back into the data. A great work is a place too: a ship
## unloads at a berth in front of it, and none flies through one (`WorkWay`).
##
## The data stays the owner of the ship: it is written back when the ship leaves (hop over, jump, save), and a ship whose
## entry was changed meanwhile (repaired, taken back, lost) is built anew or removed instead of writing over it.

## Ships live at once, the rest stay data.
const MAX_LIVE := 8
## Checks of the data per second.
const CHECKS_PER_S := 2
## Cruise speed bounds: a ship is timed to reach its gate or dock when the hop is over.
const CRUISE_MIN := 25.0
const CRUISE_MAX := 90.0
## Pirates that come for a rolled attack, and from how near.
const ATTACK_MIN := 2
const ATTACK_MAX := 4
const ATTACK_GATE_MIN := 500.0
const ATTACK_GATE_MAX := 1500.0
const ATTACK_DIST := 900.0
const ATTACK_SALT := 0x43415054
## A guard circles home at its hull radius plus this, inside these bounds, and takes on what comes this near.
const GUARD_OVER := 250.0
const GUARD_MIN := 300.0
const GUARD_MAX := 600.0
const GUARD_REACH := 1200.0
## What the player has targeted or what attacks him is taken on this near to him.
const ESCORT_REACH := 1500.0

var main: Main
## Off: hulls are built where the ship is spawned (tests).
var use_worker := true

## captain id -> {"id", "ship_id", "data" (the `Captains.in_system` entry), "ship": Ship or null while it is built,
## "pilot", "prep": ShipPrep, "hash" (of the entry's snap as this ship knows it), "mode", "done" (docked, hop over),
## "state" (hull and hold at the last write), "foes": [{"ship", "ai"}]}
var _live := {}
## captain id -> "enter" of the hop whose attack was shown: no second one on the same hop.
var _shown := {}
var _space: Node3D
var _may_put := true
var _wait := 0


func setup(m: Main) -> void:
	main = m
	if m.events != null and not m.events.system_left.is_connected(_on_system_left):
		m.events.system_left.connect(_on_system_left)


## The live ship of captain `id`, null when it is not here.
func ship_of(id: int) -> Ship:
	var rec := _live.get(id, {}) as Dictionary
	return null if rec.is_empty() else _ship(rec)


## The captains' ships that fly here now.
func ships() -> Array[Ship]:
	var out: Array[Ship] = []
	for rec: Dictionary in _live.values():
		var s := _ship(rec)
		if s != null and s.alive:
			out.append(s)
	return out


## {"name": "ship name, captain", "doing": what he does} for a captain's ship, {} for any other.
func label_of(s: Ship) -> Dictionary:
	for id: int in _live:
		var rec := _live[id] as Dictionary
		if _ship(rec) != s:
			continue
		var data := rec["data"] as Dictionary
		var entry := Hangar.find(main.state, rec["ship_id"] as int)
		var doing := data.get("text", "") as String
		var pilot := rec["pilot"] as Pilot
		var work := CaptainRuns.work_of(main.state, data.get("station", "") as String)
		if pilot != null and pilot.task != "":
			doing = pilot.task
		elif rec["done"] as bool and not work.is_empty():
			doing = "unloading at the %s" % CaptainRuns.title_of(work)
		elif doing == "":
			var kind := data.get("kind", "") as String
			doing = "on guard" if kind == Captains.GUARD else ("escorting you" if kind == Captains.ESCORT else "")
		return {"name": "%s, %s" % [entry.get("name", "Ship"), _captain(id).get("name", "Captain")], "doing": doing}
	return {}


## Writes the ships that are here back into the data (before a save, before he leaves the system).
func store_all() -> void:
	for rec: Dictionary in _live.values():
		_write(rec)


## `Captains.guards` with the hangar id of each in "ship" (0 when none can be told).
func guards() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var taken := {}
	var list := _guard_data()
	for g in list:
		if g.has("ship"):
			taken[g["ship"] as int] = true
	for g in list:
		var d := g.duplicate()
		if not d.has("ship"):
			d["ship"] = 0
			# The row names no ship: the first guard ship of its class that no other row has.
			for c in _crew():
				var id := c["ship"] as int
				if (c["order"] as Dictionary).get("kind", "") != Captains.GUARD or taken.has(id):
					continue
				var sheet := Hangar.find(main.state, id).get("sheet", {}) as Dictionary
				if sheet.get("class", "") == d.get("class", ""):
					d["ship"] = id
					taken[id] = true
					break
		out.append(d)
	return out


func guards_lost(ids: Array[int]) -> void:
	Captains.guards_lost(main.state, ids)


# --- the data, in one place --------------------------------------------------------------------

func _listed(sys: int) -> Array[Dictionary]:
	return Captains.in_system(main.state, sys)


func _captain(id: int) -> Dictionary:
	return Captains.find(main.state, id)


func _crew() -> Array[Dictionary]:
	return main.state.captains


func _write_seen(id: int, snap: Dictionary) -> void:
	Captains.seen(main.state, id, snap)


func _write_passed(id: int) -> void:
	Captains.passed(main.state, id)


func _write_lost(id: int, cause: String) -> void:
	Captains.lost(main.state, id, cause)


func _guard_data() -> Array[Dictionary]:
	return Captains.guards(main.state)


# --- the loop --------------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if main == null or main.state == null or main.system == null:
		return
	if _in_tunnel():
		# The system he leaves is still here: the ships go back into the data before it does.
		_leave()
		return
	if main.system != _space:
		_drop_all()
		_space = main.system
		_wait = 0
	_may_put = true
	for id: int in _live.keys():
		_watch(id, delta)
	_wait -= 1
	if _wait <= 0:
		sync()


## Matches the ships here with the data: the check that runs twice a second.
func sync() -> void:
	@warning_ignore("integer_division")
	_wait = maxi(Engine.physics_ticks_per_second / CHECKS_PER_S, 1)
	if _in_tunnel():
		return
	_space = main.system
	var listed := {}
	for e in _listed(main.state.current_system):
		listed[e["captain"] as int] = e
	for id: int in _live.keys():
		var rec := _live[id] as Dictionary
		var ship_id := rec["ship_id"] as int
		var entry := Hangar.find(main.state, ship_id)
		var c := _captain(id)
		if entry.is_empty() or entry["state"] != Hangar.OUT or c.is_empty() or (c["ship"] as int) != ship_id \
				or (entry["snap"] as Dictionary).hash() != (rec["hash"] as int):
			# The data moved on without this ship: what it says counts.
			_free(id)
		elif listed.has(id) and ((listed[id] as Dictionary)["ship"] as int) == ship_id:
			var e := listed[id] as Dictionary
			if e["hop"] != (rec["data"] as Dictionary)["hop"] or e["enter"] != (rec["data"] as Dictionary)["enter"]:
				rec["done"] = false
				rec["data"] = e
				_aim(rec)
				_attack(rec)
			else:
				rec["data"] = e
		elif _rests(rec, c):
			if _state_of(_ship(rec)) != rec["state"]:
				_write(rec)
		else:
			_retire(id)
	var want: Array[Dictionary] = []
	for id: int in listed:
		if not _live.has(id) and _may_spawn(listed[id] as Dictionary):
			want.append(listed[id] as Dictionary)
	# Escorts first, then the nearest.
	var rank := {}
	for e in want:
		rank[e["captain"]] = -1.0 if e["kind"] == Captains.ESCORT else _place(e).distance_to(_player_pos())
	want.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if rank[a["captain"]] != rank[b["captain"]]:
			return (rank[a["captain"]] as float) < (rank[b["captain"]] as float)
		return (a["captain"] as int) < (b["captain"] as int))
	for e in want:
		if _live.size() >= MAX_LIVE:
			break
		_spawn(e)


## One ship, each tick: it is built, its hop ends, or its entry is no longer his.
func _watch(id: int, delta: float) -> void:
	var rec := _live[id] as Dictionary
	var entry := Hangar.find(main.state, rec["ship_id"] as int)
	if entry.is_empty() or entry["state"] != Hangar.OUT:
		_free(id)
		return
	var prep := rec["prep"] as ShipPrep
	if prep != null or rec.has("built"):
		# One a tick, and the meshes of one: eight in the same frame would stall it.
		if _may_put:
			_may_put = false
			if prep == null or prep.ready():
				var built := rec["built"] as Array if prep == null else prep.take()
				rec["prep"] = null
				rec.erase("built")
				_put(rec, built)
		return
	var s := _ship(rec)
	if s == null:
		_live.erase(id)
		return
	var data := rec["data"] as Dictionary
	if rec["done"] or _stays(data) or (data["leave"] as float) <= (data["enter"] as float):
		return
	# A step early: the runs of the data are worked in the same tick the hop ends.
	if main.state.world_time + 2.0 * delta < (data["leave"] as float):
		return
	if (data["next_sys"] as int) >= 0:
		_retire(id)
	else:
		rec["done"] = true
		_write(rec)


func _in_tunnel() -> bool:
	return main.jump != null and main.jump.state == JumpController.State.TUNNEL


## Guards and escorts that are where they belong have no hop to end.
func _stays(data: Dictionary) -> bool:
	return (data["kind"] == Captains.GUARD or data["kind"] == Captains.ESCORT) and (data["next_sys"] as int) < 0 \
			and (data["prev_sys"] as int) < 0


## Docked here and still waiting in this dock.
func _rests(rec: Dictionary, c: Dictionary) -> bool:
	var data := rec["data"] as Dictionary
	return rec["done"] as bool and _ship(rec) != null and (c.get("leg", {}) as Dictionary).is_empty() \
			and c.get("at", "") == data["station"]


func _may_spawn(e: Dictionary) -> bool:
	var entry := Hangar.find(main.state, e["ship"] as int)
	if entry.is_empty() or entry["state"] != Hangar.OUT or _captain(e["captain"] as int).get("ship", 0) != e["ship"]:
		return false
	# A hop through that is all but over is not worth a ship.
	return (e["next_sys"] as int) < 0 or (e["leave"] as float) <= (e["enter"] as float) \
			or (e["leave"] as float) > main.state.world_time + 1.0


func _ship(rec: Dictionary) -> Ship:
	var v: Variant = rec.get("ship")
	if not is_instance_valid(v):
		return null
	var s := v as Ship
	return s if s.is_inside_tree() else null


# --- leaving ----------------------------------------------------------------------------------

## Writes one ship back, unless it is gone or its entry was changed by someone else.
func _write(rec: Dictionary) -> void:
	var s := _ship(rec)
	if s == null or not s.alive:
		return
	var ship_id := rec["ship_id"] as int
	var entry := Hangar.find(main.state, ship_id)
	if entry.is_empty() or entry["state"] != Hangar.OUT or (entry["snap"] as Dictionary).hash() != (rec["hash"] as int):
		return
	# Writing a hull back costs a frame or more; most ships pass through as they came.
	if _state_of(s) == rec["state"]:
		_write_passed(rec["id"] as int)
		return
	var snap := main.save._ship_snapshot(s)
	snap["mode"] = rec["mode"]   # a fight switches it, the ship on the list keeps its own
	_write_seen(rec["id"] as int, snap)
	rec["hash"] = (Hangar.find(main.state, ship_id).get("snap", {}) as Dictionary).hash()
	rec["state"] = _state_of(s)


static func _state_of(s: Ship) -> Array:
	return [] if s == null else [s.grid.count, s.hull_fraction(), s.goods_used(), s.ore_used()]


## The hop is over (or the data dropped it): into the data, into the gate.
func _retire(id: int) -> void:
	var rec := _live[id] as Dictionary
	_write(rec)
	var s := _ship(rec)
	if s != null and s.alive:
		_flash(s.global_position)
	_free(id)


## Removes the ship without writing anything. The pirates of its attack stay behind unless the system is left.
func _free(id: int) -> void:
	var rec := _live.get(id, {}) as Dictionary
	_live.erase(id)
	if rec.is_empty():
		return
	var prep := rec["prep"] as ShipPrep
	if prep != null:
		prep.drop()
	var v: Variant = rec.get("ship")
	if is_instance_valid(v):
		(v as Ship).queue_free()


func _leave() -> void:
	if _live.is_empty():
		return
	store_all()
	_drop_all()


func _drop_all() -> void:
	for id: int in _live.keys():
		for f: Dictionary in (_live[id] as Dictionary)["foes"] as Array:
			for key: String in ["ship", "ai"]:
				if is_instance_valid(f[key]):
					(f[key] as Node).queue_free()
		_free(id)


## Only for a way out that passed no tunnel: the ships are out of the tree and cannot be read any more.
func _on_system_left(_system_id: int) -> void:
	_drop_all()


func _on_died(id: int, s: Ship) -> void:
	var rec := _live.get(id, {}) as Dictionary
	if rec.is_empty() or _ship(rec) != s:
		return
	var killer: Variant = s.last_hit_by
	var cause := "in a fight"
	if is_instance_valid(killer) and killer is Ship:
		cause = "pirates" if (killer as Ship).team == Teams.PIRATES else ("your fire" if killer == main.player else cause)
	_live.erase(id)
	_write_lost(id, cause)


# --- building -------------------------------------------------------------------------------------

func _spawn(e: Dictionary) -> void:
	var id := e["captain"] as int
	var entry := Hangar.find(main.state, e["ship"] as int)
	var rec := {"id": id, "ship_id": e["ship"], "data": e, "ship": null, "pilot": null, "prep": null,
		"hash": (entry["snap"] as Dictionary).hash(), "mode": Ship.Mode.MINING, "done": false, "state": [], "foes": []}
	_live[id] = rec
	Fleet.warm_up()
	var copy := entry.duplicate(true)
	var pirates := _attack_orders(rec)
	var kit := copy.get("style", FactionKits.PLAYER) as int
	var layers := FactionKits.get_kit(kit).role_layer()
	var pirate_kit := Fleet.kit_of("pirates", Teams.PIRATES)
	var pirate_layers := FactionKits.get_kit(pirate_kit).role_layer()
	var work := func() -> Array:
		var out: Array = []
		var bp := Hangar.blueprint(copy)
		if not bp.is_empty():
			ShipPrep.hull(bp, kit, layers)
		out.append(bp)
		for o: Array in pirates:
			var pbp := Fleet.blueprint(o[0] as String, "pirates", o[1] as int)
			ShipPrep.hull(pbp, pirate_kit, pirate_layers)
			out.append(pbp)
		return out
	if use_worker:
		rec["prep"] = ShipPrep.start(work)
	else:
		rec["built"] = work.call()
		_watch(id, 0.0)


## Puts the built ship (and the pirates of its attack) into the system.
func _put(rec: Dictionary, built: Array) -> void:
	var bp := built[0] as Dictionary
	var id := rec["id"] as int
	if bp.is_empty():
		_live.erase(id)
		return
	var e := rec["data"] as Dictionary
	var pos := _place(e)
	var escort: bool = e["kind"] == Captains.ESCORT and (e["next_sys"] as int) < 0 and is_instance_valid(main.player)
	var ends := _ends(e)
	var goal := ends["b"] as Vector3
	var basis_to := Basis.IDENTITY
	if escort:
		basis_to = main.player.global_transform.basis.orthonormalized()
	elif pos.distance_to(goal) > 1.0:
		basis_to = Steer.look_basis(goal - pos, Basis.IDENTITY)
	var s := main.spawn_ship_here(bp, Teams.PLAYER, Transform3D(basis_to, pos))
	s.load_design(bp["design"] as VoxelGrid)
	s.mode = bp["mode"] as int
	s.load_hold(bp["cargo"] as Dictionary, bp["goods"] as Dictionary)
	if TurretSystem.has_auto_weapons(s.grid):
		var ts := TurretSystem.new()
		ts.name = "TurretSystem"
		ts.owner_body = s
		ts.team = s.team
		s.add_child(ts)
	rec["ship"] = s
	rec["mode"] = bp["mode"]
	rec["state"] = _state_of(s)
	s.died.connect(main._on_ship_died.bind(s))
	s.died.connect(_on_died.bind(id, s))
	if escort:
		s.linear_velocity = main.player.linear_velocity
	elif (e["next_sys"] as int) >= 0 and pos.distance_to(goal) > 1.0:
		s.linear_velocity = (goal - pos).normalized() * _cruise(pos.distance_to(goal), e)
		_flash(pos)
	s.reset_physics_interpolation()
	var pilot := Pilot.new()
	pilot.name = "CaptainPilot"
	pilot.crew = self
	pilot.rec = rec
	pilot.ship = s
	pilot.space = _space as SystemSpace
	s.add_child(pilot)
	rec["pilot"] = pilot
	_aim(rec)
	if built.size() > 1:
		_send_pirates(rec, built.slice(1))


## Points the pilot at what the hop flies to.
func _aim(rec: Dictionary) -> void:
	var pilot := rec["pilot"] as Pilot
	if pilot == null or not is_instance_valid(pilot):
		return
	var ends := _ends(rec["data"] as Dictionary)
	pilot.exit_gate = ends["gate"] as Gate
	pilot.dock = ends["dock"] as VoxelBody
	pilot.goal = ends["b"] as Vector3
	pilot.phase = ShipmentFreighter.Phase.GO


# --- places ---------------------------------------------------------------------------------------

func _player_pos() -> Vector3:
	return main.player.global_position if is_instance_valid(main.player) and main.player.is_inside_tree() else Vector3.ZERO


func _gate_to(sys: int) -> Gate:
	var space := main.system as SystemSpace
	if space != null:
		var own := space.own_gate_to(sys)
		if own != null:
			return own
		for g in space.gates():
			if g.to_system == sys:
				return g
	return null


## The station of id `id` in this system, null when it is not here.
func _body(id: String) -> VoxelBody:
	if id == "home":
		return main.station if main.is_home() and is_instance_valid(main.station) and main.station.grid != null else null
	if id == "" or not main.system is SystemSpace:
		return null
	if Outposts.is_id(id):
		var own := main.outposts.body(id)
		return own if own != null and own.is_inside_tree() and own.grid != null else null
	return main.npc_station_by_id(id)


## The great work or building site of id `id` in this system, {} when it is none.
func _work(id: String) -> Dictionary:
	if main.works == null or not CaptainRuns.is_work(id):
		return {}
	var work := CaptainRuns.work_of(main.state, id)
	return work if not work.is_empty() and (work["system"] as int) == main.state.current_system else {}


## Where the hop of `e` begins ("a") and ends ("b") in this system, the "gate" it leaves by and the "dock" it flies to.
func _ends(e: Dictionary) -> Dictionary:
	var prev := e["prev_sys"] as int
	var next := e["next_sys"] as int
	var leg := _captain(e["captain"] as int).get("leg", {}) as Dictionary
	var here := e.get("station", "") as String
	var from_body := _body(leg.get("from", here) as String) if prev < 0 else null
	var to_body := _body(leg.get("to", here) as String) if next < 0 else null
	if to_body == null and next < 0:
		to_body = _body(here)
	if from_body == null and prev < 0:
		from_body = _body(here)
	var out_gate := _gate_to(next) if next >= 0 else null
	var in_gate := _gate_to(prev) if prev >= 0 else null
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(main.state.galaxy.seed, ATTACK_SALT), e["captain"] as int))
	var far := Vector3(rng.randf_range(-1, 1), 0.0, rng.randf_range(-1, 1)).normalized() * 900.0
	# A miner at work in one system flies out to a rock.
	var space := main.system as SystemSpace
	if e["kind"] == Captains.MINE and prev < 0 and next < 0 and here == "" and space != null and not space.rocks.is_empty():
		var rock := space.rocks[rng.randi() % space.rocks.size()] as Node3D
		far = rock.global_position + Vector3(0, 40.0, 60.0)
	var from_work := _work(leg.get("from", here) as String) if prev < 0 else {}
	var to_work := _work(leg.get("to", here) as String) if next < 0 else {}
	if to_work.is_empty() and next < 0:
		to_work = _work(here)
	if from_work.is_empty() and prev < 0:
		from_work = _work(here)
	var lane := e["captain"] as int
	var a := far
	if in_gate != null:
		a = in_gate.exit_transform().origin
	elif from_body != null:
		a = ShipmentFreighter.dock_point(from_body, far)
	elif not from_work.is_empty():   # on the side where the way leads
		var on := out_gate.global_position if out_gate != null else (to_body.global_position if to_body != null else far)
		a = WorkWay.berth(main, from_work, on, lane)
	var b := far
	if out_gate != null:
		b = out_gate.global_position
	elif to_body != null:
		b = ShipmentFreighter.dock_point(to_body, a)
	elif not to_work.is_empty():
		b = WorkWay.berth(main, to_work, a, lane)
	return {"a": a, "b": b, "gate": out_gate, "dock": to_body, "work": not from_work.is_empty() or not to_work.is_empty()}


## Where the ship of `e` is now.
func _place(e: Dictionary) -> Vector3:
	var id := e["captain"] as int
	@warning_ignore("integer_division")
	# Each in a lane of its own: two that set out together must not stand inside each other.
	var side := Vector3(float(id % 3 - 1) * 130.0, float((id / 3) % 3 - 1) * 100.0, float((id / 9) % 3) * 140.0)
	if e["kind"] == Captains.ESCORT and (e["next_sys"] as int) < 0 and is_instance_valid(main.player) \
			and main.player.is_inside_tree():
		return _wing_point(id, null)
	if e["kind"] == Captains.GUARD and _stays(e) and _body("home") != null:
		return _orbit_point(id)
	var ends := _ends(e)
	var share := 1.0
	var enter := e["enter"] as float
	var leave := e["leave"] as float
	if leave > enter:
		share = clampf((main.state.world_time - enter) / (leave - enter), 0.03, 0.97)
	if ends["work"] as bool:
		side = Vector3.ZERO   # the berths are apart already, and a lane beside one may run into the work
	return (ends["a"] as Vector3).lerp(ends["b"] as Vector3, share) + side


## The place beside the player of escort `id`, for a ship `s` (null before it is built).
func _wing_point(id: int, s: Ship) -> Vector3:
	var p := main.player
	var k := 0
	for other: int in _live:
		if other < id and (((_live[other] as Dictionary)["data"] as Dictionary)["kind"]) == Captains.ESCORT:
			k += 1
	@warning_ignore("integer_division")
	var rank := float(k / 2 + 1)
	var gap := 0.5 * (p.built_m + (s.built_m if s != null else p.built_m)) + 20.0
	# Beside and a little ahead, where he sees them and out of his line of fire.
	var off := Vector3((-1.0 if k % 2 == 0 else 1.0) * rank * gap, 0.0, -rank * gap * 0.5)
	return p.global_position + p.global_transform.basis.orthonormalized() * off


func _orbit_radius() -> float:
	var g := main.station.grid
	var r := 0.5 * Vector3(g.sx, g.sy, g.sz).length() * main.station.voxel_size
	return clampf(r + GUARD_OVER, GUARD_MIN, GUARD_MAX)


## The point on the guard ring where guard `id` should be now.
func _orbit_point(id: int) -> Vector3:
	var r := _orbit_radius()
	var a := float(id) * 2.4 + main.state.world_time * 35.0 / r
	return main.station.com_world() + Vector3(cos(a), 0.12 * sin(float(id)), sin(a)) * r


func _cruise(dist: float, e: Dictionary) -> float:
	var left := (e["leave"] as float) - main.state.world_time - 3.0
	return clampf(dist / maxf(left, 1.0), CRUISE_MIN, CRUISE_MAX)


func _flash(at: Vector3) -> void:
	if main.system == null or not main.system.is_inside_tree():
		return
	var l := OmniLight3D.new()
	l.light_energy = 6.0
	l.omni_range = 90.0
	l.light_color = Color(0.7, 0.85, 1.0)
	main.system.add_child(l)
	l.global_position = at
	var tw := l.create_tween()
	tw.tween_property(l, "light_energy", 0.0, 0.7)
	tw.tween_callback(l.queue_free)


# --- a rolled attack --------------------------------------------------------------------------

## [class, seed] of the pirates that come for this hop, [] when none do.
func _attack_orders(rec: Dictionary) -> Array[Array]:
	var out: Array[Array] = []
	var data := rec["data"] as Dictionary
	var id := rec["id"] as int
	var space := main.system as SystemSpace
	if data.get("roll", "") != "attack" or _shown.get(id) == data["enter"] or space == null or space.def == null:
		return out
	_shown[id] = data["enter"]
	var ring := space.def.info.ring if space.def.info != null else 0
	var classes := space.def.pirates.get("classes", PackedStringArray()) as PackedStringArray
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(main.state.galaxy.seed, ATTACK_SALT + id), int(data["enter"] as float)))
	for i in clampi(1 + ring, ATTACK_MIN, ATTACK_MAX):
		var cls := "fighter" if classes.is_empty() else classes[rng.randi() % classes.size()]
		out.append([cls, rng.randi()])
	return out


## A hop that brings an attack while its ship is already here.
func _attack(rec: Dictionary) -> void:
	if _ship(rec) == null:
		return
	var built: Array = []
	for o in _attack_orders(rec):
		built.append(Fleet.blueprint(o[0] as String, "pirates", o[1] as int))
	_send_pirates(rec, built)


## They come from the nearest gate when it is neither on top of the ship nor far off, else from out in the dark.
func _send_pirates(rec: Dictionary, blueprints: Array) -> void:
	var fs := _ship(rec)
	var space := main.system as SystemSpace
	if fs == null or space == null or blueprints.is_empty():
		return
	var at := fs.global_position
	var from := at + (at.normalized() if at.length_squared() > 1.0 else Vector3.BACK) * ATTACK_DIST
	var best := INF
	for g in space.gates():
		var d := g.global_position.distance_to(at)
		if d >= ATTACK_GATE_MIN and d <= ATTACK_GATE_MAX and d < best:
			best = d
			from = g.exit_transform().origin
	var ring := space.def.info.ring if space.def != null and space.def.info != null else 0
	var k := 0
	for bp: Dictionary in blueprints:
		var p := from + Vector3(float(k % 2) * 45.0, float(k / 2) * 30.0, float(k) * 20.0)
		var ps := Fleet.spawn(space, bp, Teams.PIRATES, "pirates", Transform3D(Steer.look_basis(at - p, Basis.IDENTITY), p))
		var ai := PirateAI.new()
		space.add_child(ai)
		ai.ship = ps
		ai.target = fs
		ai.home = p
		ai.aggressive = true
		ai.can_steal = false
		ai.level = ring
		space.pirates().append(ps)
		ps.died.connect(main._on_ship_died.bind(ps))
		(rec["foes"] as Array).append({"ship": ps, "ai": ai})
		k += 1
	_flash(from)


# --- the pilot --------------------------------------------------------------------------------

## Flies a captain's ship: a freighter's steering on its way, a wing beside the player, a ring round home, and in a fight
## the combat flight of `NpcPilot`.
class Pilot extends ShipmentFreighter:
	var crew: CaptainLive
	var rec: Dictionary
	## Where the hop ends (a miner's rock has neither gate nor dock).
	var goal := Vector3.ZERO
	## "fighting" or "fleeing", "" while it goes about its order.
	var task := ""
	var foe: VoxelBody = null
	var _fight: NpcPilot
	var _look := 0.0

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE and _fight != null:
			_fight.free()

	func think() -> void:
		if not ship.alive:
			ship.cmd_thrust = Vector3.ZERO
			ship.cmd_fire = false
			return
		ship.cmd_fire = false
		ship.cmd_fire_secondary = false
		ship.cmd_boost = false
		var delta := 1.0 / float(Engine.physics_ticks_per_second)
		var data := rec["data"] as Dictionary
		var escort: bool = data["kind"] == Captains.ESCORT and (data["next_sys"] as int) < 0
		var guard: bool = data["kind"] == Captains.GUARD and (data["next_sys"] as int) < 0 and crew._body("home") != null
		_look -= delta
		if _look <= 0.0 or (foe != null and not _hostile(foe)):
			_look = 0.5
			foe = _escort_foe() if escort else (_guard_foe() if guard else _travel_foe())
		if foe != null and is_instance_valid(foe) and Loadouts.has_guns(ship):
			task = "fighting"
			phase = Phase.GO
			_engage(delta, foe)
			return
		task = "fleeing" if foe != null and not escort and not guard else ""
		if escort:
			_fly_escort()
		elif guard:
			Steer.fly(ship, _steer, crew._orbit_point(rec["id"] as int), 45.0, false, [crew.main.station])
		elif dock == null and exit_gate == null:
			var aim := WorkWay.way(ship, goal)
			Steer.fly(ship, _steer, aim, crew._cruise(ship.global_position.distance_to(goal), data), aim == goal)
		else:
			var to := dock.global_position if dock != null and is_instance_valid(dock) else goal
			cruise_speed = crew._cruise(ship.global_position.distance_to(to), data) / (1.0 if dock != null else 1.4)
			if task == "fleeing":
				cruise_speed = CRUISE_MAX
			super.think()
			ship.cmd_boost = task == "fleeing"

	func _engage(delta: float, target: VoxelBody) -> void:
		if _fight == null:
			_fight = NpcPilot.new()   # never in the tree: only its combat flight is used
			_fight.ship = ship
		_fight._g1_speed = Loadouts.g1_speed(ship)
		_fight._engage_body(delta, target)

	func _hostile(v: Variant) -> bool:
		if not is_instance_valid(v) or not v is Ship:
			return false
		var s := v as Ship
		return s.alive and s.is_inside_tree() and Teams.hostile(ship.team, s.team) and not s.has_meta(Warlords.TRUCE)

	func _near(v: Variant, at: Vector3, reach: float) -> bool:
		return _hostile(v) and (v as Ship).global_position.distance_to(at) <= reach

	## The nearest hostile ship within `reach` of `at`.
	func _nearest(at: Vector3, reach: float) -> Ship:
		var best: Ship = null
		var space_now := crew.main.system as SystemSpace
		if space_now == null:
			return null
		for s in space_now.ships():
			if _near(s, at, reach):
				reach = s.global_position.distance_to(at)
				best = s
		return best

	## On its way it only looks after itself: who hit it, the pirates of its attack, a pirate close by.
	func _travel_foe() -> Ship:
		var pos := ship.global_position
		if _near(ship.last_hit_by, pos, ESCORT_REACH):
			return ship.last_hit_by as Ship
		for f: Dictionary in rec["foes"] as Array:
			if _near(f["ship"], pos, GUARD_REACH):
				return f["ship"] as Ship
		return _nearest(pos, 600.0)

	func _guard_foe() -> Ship:
		if _near(ship.last_hit_by, ship.global_position, GUARD_REACH):
			return ship.last_hit_by as Ship
		return _nearest(crew.main.station.com_world(), GUARD_REACH)

	## What hit it, what attacks the player, what he has targeted. In a dock it only defends itself.
	func _escort_foe() -> Ship:
		if _near(ship.last_hit_by, ship.global_position, ESCORT_REACH):
			return ship.last_hit_by as Ship
		var m := crew.main
		var p := m.player
		if m.docked_at != "" or not is_instance_valid(p):
			return null
		var at := p.global_position
		if _near(p.last_hit_by, at, ESCORT_REACH):
			return p.last_hit_by as Ship
		if _near(p.soft_target, at, ESCORT_REACH):
			return p.soft_target as Ship
		if m.nav != null and m.nav.is_set() and _near(m.nav.node(), at, ESCORT_REACH):
			return m.nav.node() as Ship
		for c: Node in m.system.get_children():
			var ai := c as PirateAI
			if ai != null and ai.current == p and _near(ai.ship, at, ESCORT_REACH):
				return ai.ship
		return null

	func _fly_escort() -> void:
		var m := crew.main
		var p := m.player
		if not is_instance_valid(p) or not p.is_inside_tree():
			Steer.hold(ship)
			return
		var st := crew._body(m.docked_at)
		if st != null:
			# He is in the dock: wait outside it.
			var wait := ShipmentFreighter.dock_point(st, p.global_position)
			wait += (wait - st.global_position).normalized() * 40.0
			wait += Vector3(0, float((rec["id"] as int) % 4) * 30.0, 0)
			if ship.global_position.distance_to(wait) < 15.0:
				Steer.hold(ship)
			else:
				Steer.fly(ship, _steer, wait, 40.0, true, [st])
			return
		var spot := crew._wing_point(rec["id"] as int, ship)
		spot = WorkWay.way(ship, spot)
		var v := p.linear_velocity
		var gap := ship.global_position.distance_to(spot)
		if gap < 8.0 and v.length() < 2.0:
			Steer.hold(ship)
			return
		Steer.fly(ship, _steer, spot + v * 0.5, v.length() + 0.4 * gap, false, [p])
		ship.cmd_boost = ship.cmd_boost or gap > 400.0
