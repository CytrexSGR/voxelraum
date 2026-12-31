class_name Traffic
extends Node
## NPC traffic of the current system (docs/plan-world-1.md, P7): freighters, miners, tugs and faction patrols
## from `SystemDef.traffic`, staggered over the first 30 s, never above `traffic_max`; a ship that left through
## a gate comes back as a new one after `traffic_respawn_s`. Ships further than `npc_ship_visible_m` from
## the camera keep flying with their placeholder mounts hidden. A ship the player shot makes the faction lose 5 reputation
## once and flees (no faction wars).
## Faction simulation (docs/plan-faction-sim.md decisions 3 and 8): ships carry their faction team once `Teams` is
## installed; the owner of the system decides the faction of every entry (`rekit`), a patrol can be handed to a
## live battle (`release_patrols`), which then owns its hit penalty and its flight.
## The home system (`SystemDef.traffic["home"]`) has its own rules: the factions next door, miners that stay at his
## rocks with a beam that cuts nothing, a freighter on a lane past the station, a patrol around it, flight from
## raiders, and more of all of it (and visitors) as the station climbs the ranks of `HomeStanding`.
## Away from home, a ship of a system that is not hostile to him calls at his outpost there now and then.

const STAGGER_S := 30.0
const REP_HIT := -5
## Shipment freighters (E4): the sim's hop ends at `leave`; a staged loss is spared this many seconds before it, and the
## ambush pair appears this far from the freighter.
const SPARE_LEAD_S := 2.5
const AMBUSH_DIST := 700.0
const AMBUSH_PAIR := 2
## A destroyed ship comes back this long after `traffic_respawn_s`; a ship that left comes back at `traffic_respawn_s`.
## The plan (S3) wants every slot refilled within `traffic_respawn_s` + 30 s, the rest of the 30 s is the blueprint build.
const KILL_EXTRA_S := 15.0
## Home: ships at once, at most (a trade hub's six and its station).
const HOME_CAP := 7
## The lane freighter passes this far from the station, flies `LANE_M` to each side of that point and comes again
## this long after it jumped out.
const PASS_M := 450.0
const LANE_M := 2800.0
## A lane this far from every rock is clear.
const LANE_CLEAR_M := 90.0
const FREIGHTER_SPEED := 75.0
const FREIGHTER_GAP_S := 4.0
## Distance the first freighter of a visit to the system still has to the station's pass point.
const FIRST_RUN_M := 900.0
const PATROL_RING_M := 420.0
const TUG_RING_M := 180.0
## A raider this close sends a home ship away.
const FLEE_RADIUS_M := 700.0
const STANDING_S := 10.0
const VISIT_EVERY_MIN_S := 600.0
const VISIT_EVERY_MAX_S := 900.0
const VISIT_STAY_S := 60.0
const VISIT_FEE := 50
const VISIT_RANK := 3
## A visitor at his outpost: the first this long after he arrived, the next ones every VISIT_EVERY_*.
const OUTPOST_FIRST_MIN_S := 60.0
const OUTPOST_FIRST_MAX_S := 180.0
const OUTPOST_SALT := 1911
const RANK_LINES: Array[String] = ["", "Your station is now a Yard. A second freighter will call.",
	"Your station is now a Bastion. A tug joins and visitors will come.",
	"Your station is now a Citadel. The patrol has been reinforced.", "Your station is now a Wonder. Word of it travels."]

## Blueprints (hull draw + fitter, hundreds of ms for a cruiser) are built on a worker thread; tests that
## step `_process` by hand without real time set this false and get them synchronously.
var use_worker := true

var _space: SystemSpace
var _def: SystemDef
var _state: GameState
var _slots: Array[Dictionary] = []
var _t := 0.0
var _scan_t := 0.0
var _salt := 0
var _owner := ""
## Shipment id -> slot of a live freighter ({"entry", "ship", "pilot", "ambush": Array[Dictionary], "engaged": {owner: true}, ...}).
var _ship_slots: Dictionary = {}
var _engage_t := 0.0
## Home rules in force, the factions next door, the rank the station had last, and the clocks.
var _home := false
var _friends: Array[String] = []
var _rank := 0
var _ranked_state: GameState
var _standing_t := 0.0
var _visit_t := 0.0
## Seconds until the next visitor calls at his outpost (-1: not drawn yet), and how many times it was drawn.
var _outpost_t := -1.0
var _outpost_draws := 0
var _threat_near := false


func populate(space: SystemSpace, def: SystemDef, state: GameState) -> void:
	clear()
	_space = space
	_def = def
	_state = state
	_t = 0.0
	_outpost_t = -1.0
	_outpost_draws = 0
	if def == null:
		return
	if use_worker:
		Fleet.warm_up()
	_salt = def.info.seed if def.info != null else 0
	var f := def.info.faction if def.info != null else ""
	var tr := def.traffic
	_owner = f
	_home = false
	if tr.get("home", false) as bool:
		_populate_home(tr)
		return
	var want: Array[Dictionary] = []
	var freighters := tr.get("freighters", 0) as int
	var lead := -1
	for i in freighters:
		var e := _entry("freighter", f, NpcPilot.Mode.TRADE)
		# Every second freighter follows the one before it (a convoy of two or three).
		if i % 3 != 0 and lead >= 0:
			e["leader"] = lead
		else:
			lead = want.size()
		want.append(e)
	for i in (tr.get("miners", 0) as int):
		want.append(_entry("miner", f, NpcPilot.Mode.MINING))
	for i in (tr.get("tugs", 0) as int):
		want.append(_entry("tug", f if f != "" else "cranefolk", NpcPilot.Mode.CONSTRUCT))
	for p: Dictionary in (tr.get("patrols", []) as Array):
		for i in (p.get("count", 1) as int):
			want.append(_entry(p.get("class", "corvette") as String, p.get("faction", "") as String, NpcPilot.Mode.PATROL))
	var cap := Tuning.g().traffic_max
	while want.size() > cap:
		want.pop_back()
	for k in want.size():
		var e := want[k]
		e["at"] = STAGGER_S * float(k) / float(maxi(want.size(), 1))
		e["ship"] = null
		e["pilot"] = null
		e["slot"] = k
		e["hit"] = false
		_slots.append(e)


func _entry(class_id: String, faction_id: String, mode: int) -> Dictionary:
	var cls := ShipClasses.get_def(class_id)
	var fid := faction_id
	var cid := class_id
	if cls != null and fid != "" and not cls.factions.has(fid):
		if _owner != "" and fid == _owner:
			# An owned system never fields a ship without a faction (decision 3): the owner's civil class of the
			# same role, else the same hull in the owner's kit.
			for role in cls.sim_roles:
				var alt := ShipClasses.for_faction(fid, role)
				if not alt.is_empty():
					cid = alt[0].id
					break
		else:
			fid = ""
	return {"class": cid, "faction": fid, "mode": mode}


## The live object stored under `key` in slot `e`, or null. A stored ship may have been freed under us (the
## system space was freed on a jump); casting such a Variant with `as` is an error, so test it first.
static func _live(e: Dictionary, key: String) -> Object:
	var v: Variant = e.get(key)
	if v == null or not is_instance_valid(v):
		return null
	return v as Object


func clear() -> void:
	for id: int in _ship_slots.keys():
		_drop_shipment(id, true)
	for e in _slots:
		_finish_task(e)
		var s := _live(e, "ship") as Ship
		if s != null:
			s.queue_free()
	_slots.clear()


func _exit_tree() -> void:
	for e in _slots:
		_finish_task(e)
	for id: int in _ship_slots:
		_finish_task(_ship_slots[id] as Dictionary)


## Waits for the slot's blueprint task (if any) and returns its result ({} when none).
func _finish_task(e: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	if e.has("task"):
		WorkerThreadPool.wait_for_task_completion(e["task"] as int)
		out = (e["box"] as Dictionary).get("bp", {}) as Dictionary
		e.erase("task")
		e.erase("box")
	return out


## The ships flying now, his captains' (`CaptainLive`) among them: what draws, counts or aims at ships finds them here.
func ships() -> Array[Ship]:
	var out: Array[Ship] = []
	for e in _slots:
		var s := _live(e, "ship") as Ship
		if s != null and s.alive:
			out.append(s)
	for id: int in _ship_slots:
		var fs := _live(_ship_slots[id] as Dictionary, "ship") as Ship
		if fs != null and fs.alive:
			out.append(fs)
	if _space != null and is_instance_valid(_space) and _space.main != null and _space.main.crew != null:
		out.append_array(_space.main.crew.ships())
	return out


## Slots that fly a ship or wait for its blueprint; both count against `traffic_max`.
func _alive_count() -> int:
	var n := 0
	for e in _slots:
		var s := _live(e, "ship") as Ship
		if (s != null and s.alive) or e.has("task"):
			n += 1
	return n


func _process(delta: float) -> void:
	var pt := PerfProbe.begin()
	_step(delta)
	PerfProbe.add(PerfProbe.Slot.TRAFFIC, pt)


func _step(delta: float) -> void:
	# Between two systems the space these ships belong to is out of the tree: nothing has a position until the next
	# `populate`, which throws them away.
	if not is_instance_valid(_space) or not _space.is_inside_tree():
		return
	_t += delta
	_process_shipments(delta)
	if _home:
		_step_home(delta)
	else:
		_step_outpost(delta)
	for e in _slots:
		if e.has("task"):
			if WorkerThreadPool.is_task_completed(e["task"] as int):
				_spawn(e, _finish_task(e))
			continue
		if typeof(e.get("ship")) == TYPE_NIL:
			# A house's buyer comes on time, whatever else is about: only a raider or a lost station keeps him away.
			# The visitor of an outpost does not wait for room either.
			if e.has("outpost") and _outpost() == null:
				continue
			if _t >= (e["at"] as float) and (e.has("outpost") or _room() or (e.has("house") and not _threat_near and _station_stands())):
				_begin_spawn(e)
			continue
		var s := _live(e, "ship") as Ship
		if s == null or not s.alive:
			_retire(e, false)
	_scan_t -= delta
	if _scan_t <= 0.0:
		_scan_t = 0.5
		_watch_player()
		_cull_mounts()


func _seed_of(e: Dictionary) -> int:
	return Galaxy.mix(_salt, 700 + (e["slot"] as int) + (e.get("round", 0) as int) * 31)


## Starts the blueprint of slot `e` (on a worker unless `use_worker` is off); `_spawn` places the ship.
func _begin_spawn(e: Dictionary) -> void:
	if not is_instance_valid(_space):
		return
	var cls := e["class"] as String
	var seed_value := _seed_of(e)
	if e.has("role") and not e.has("house"):
		e["faction"] = _home_faction(cls, (e["slot"] as int) + (e.get("round", 0) as int))
	var fac := e["faction"] as String
	if not use_worker:
		_spawn(e, Fleet.blueprint(cls, fac, seed_value))
		return
	var kit := Fleet.kit_of(fac, _team_of(fac))
	var layers := FactionKits.get_kit(kit).role_layer()
	var box := {}
	e["box"] = box
	e["task"] = WorkerThreadPool.add_task(func() -> void:
		var bp := Fleet.blueprint(cls, fac, seed_value)
		ShipPrep.hull(bp, kit, layers)
		box["bp"] = bp)


func _spawn(e: Dictionary, bp: Dictionary) -> void:
	if e.has("shipment"):
		_spawn_shipment(e, bp)
		return
	if not is_instance_valid(_space) or bp.is_empty() or (_home and not _station_stands()) or (e.has("outpost") and _outpost() == null):
		return
	var k := e["slot"] as int
	var seed_value := _seed_of(e)
	var rng := Galaxy.make_rng(seed_value)
	var gates: Array[Gate] = _space.gates()
	var gate: Gate = null
	var xf := Transform3D(Basis.IDENTITY, Vector3(rng.randf_range(-1, 1), 0.0, rng.randf_range(-1, 1)).normalized() * 900.0)
	if not gates.is_empty():
		gate = gates[rng.randi() % gates.size()]
		xf = gate.exit_transform()
		xf.origin += xf.basis.x * rng.randf_range(-25.0, 25.0) + xf.basis.y * rng.randf_range(-10.0, 10.0)
	var leader_slot := e.get("leader", -1) as int
	var lead_e: Dictionary = _slots[leader_slot] if leader_slot >= 0 and leader_slot < _slots.size() else {}
	var lead_ship := _live(lead_e, "ship") as Ship
	var formation := Vector3.ZERO
	if lead_ship != null:
		formation = Vector3(40.0 if (k % 2) == 0 else -40.0, 6.0, 45.0)
		xf = lead_ship.global_transform
		xf.origin += formation
	var fac := e["faction"] as String
	var s := Fleet.spawn(_space, bp, _team_of(fac), fac, xf)
	Fleet.make_room(s, _space.ships())   # before the job: a home ship's setup may put it elsewhere
	if _space.main != null:
		s.died.connect(_space.main._on_ship_died.bind(s))
	var pilot := NpcPilot.new()
	pilot.name = "NpcPilot"
	s.add_child(pilot)
	pilot.arrival_gate = gate
	pilot.setup(s, e["mode"] as int, _space, seed_value)
	if _home:
		_setup_home(e, s, pilot, seed_value)
	elif e.has("outpost"):
		_setup_outpost_visit(e, s, pilot)
	pilot.formation = formation
	if lead_ship != null:
		var lp := lead_ship.get_node_or_null("NpcPilot") as NpcPilot
		if lp != null:
			pilot.station = lp.station
			pilot.exit_gate = lp.exit_gate
	pilot.departed.connect(_on_departed.bind(e))
	e["ship"] = s
	e["pilot"] = pilot
	e["hit"] = false
	e["battle"] = false
	_flash(s.global_position)


static func _team_of(fac: String) -> int:
	return Teams.of_faction(fac) if Teams.installed() and fac != "" else 0


func _on_departed(_pilot: NpcPilot, e: Dictionary) -> void:
	var s := _live(e, "ship") as Ship
	if s != null:
		_flash(s.global_position)
	_retire(e, true)
	match e.get("role", "") as String:
		"freighter":
			e["at"] = _t + FREIGHTER_GAP_S
		"visitor", "buyer":
			e["at"] = INF


## Frees the ship of slot `e`; it comes back after `traffic_respawn_s` (a destroyed one `KILL_EXTRA_S` later).
func _retire(e: Dictionary, departed: bool) -> void:
	var s := _live(e, "ship") as Ship
	if s != null:
		s.queue_free()
	e["ship"] = null
	e["pilot"] = null
	e["battle"] = false
	e["round"] = (e.get("round", 0) as int) + 1
	var back := Tuning.g().traffic_respawn_s + (0.0 if departed else KILL_EXTRA_S)
	var role := e.get("role", "") as String
	# A buyer who did not fly off takes his offer with him.
	if role == "buyer" and not departed and (e["seq"] as int) == (Houses.buyer(_state).get("seq", 0) as int):
		Houses.send_off(_state)
	e["at"] = INF if role in ["visitor", "buyer"] or e.has("outpost") else _t + back


## A ship the player hit: the faction loses reputation once, the ship flees.
func _watch_player() -> void:
	if get_parent() == null:
		return
	var pv: Variant = get_parent().get("player")
	if pv == null or not is_instance_valid(pv):
		return
	var player := pv as Ship
	for e in _slots:
		var s := _live(e, "ship") as Ship
		if s == null or (e["hit"] as bool) or (e.get("battle", false) as bool):
			continue
		if s.last_hit_by == player:
			e["hit"] = true
			var fid := e["faction"] as String
			if _state != null and fid != "":
				_state.add_rep(fid, REP_HIT)
			var pilot := _live(e, "pilot") as NpcPilot
			if pilot != null:
				pilot.flee_from(player)
			if e.has("house"):
				Houses.send_off(_state)


## Live patrol ships of `faction_id` (alive, not already in a battle). They are marked as handed over: Traffic stops
## watching them (the battle charges the hit penalty once) and keeps them when they are not retired.
func release_patrols(faction_id: String) -> Array[Ship]:
	var out: Array[Ship] = []
	for e in _slots:
		var s := _live(e, "ship") as Ship
		if s == null or not s.alive or (e["mode"] as int) != NpcPilot.Mode.PATROL or (e["faction"] as String) != faction_id:
			continue
		if e.get("battle", false) as bool:
			continue
		e["battle"] = true
		out.append(s)
	return out


## Pilots that may pick up a crew shuttle of `faction_id`: alive, same faction, on their route (not in a battle, a
## rescue, a flight or a fight, not leaving), not shuttles themselves.
func rescue_candidates(faction_id: String) -> Array[NpcPilot]:
	var out: Array[NpcPilot] = []
	if faction_id == "":
		return out
	for e in _slots:
		var s := _live(e, "ship") as Ship
		var p := _live(e, "pilot") as NpcPilot
		if s == null or p == null or not s.alive or s.is_escape or s.faction_id != faction_id or (e.get("battle", false) as bool):
			continue
		if p.engaged or p.phase == NpcPilot.Phase.DONE:
			continue
		match p.mode:
			NpcPilot.Mode.TRADE, NpcPilot.Mode.MINING, NpcPilot.Mode.CONSTRUCT, NpcPilot.Mode.PATROL:
				out.append(p)
	return out


## A battle is over: the patrol goes back to its route and Traffic watches it again. `charged`: the battle already
## charged the player's first hit on it, so Traffic must not charge it a second time.
func reclaim(ship: Ship, charged := false) -> void:
	for e in _slots:
		if _live(e, "ship") == ship:
			e["battle"] = false
			e["hit"] = charged or (e["hit"] as bool)
			var p := _live(e, "pilot") as NpcPilot
			if p != null:
				p.leave_battle()


## The owner of the system changed: every slot, live ship and pilot of `old_owner` (and every unowned entry of a
## system that now has an owner) takes `new_owner`'s faction, kit and, when `Teams` is installed, team.
func rekit(old_owner: String, new_owner: String) -> void:
	_owner = new_owner
	var kit := Gate.kit_of(new_owner)
	for e in _slots:
		var f := e["faction"] as String
		if f != old_owner and not (f == "" and new_owner != ""):
			continue
		var cls := ShipClasses.get_def(e["class"] as String)
		if cls != null and not cls.factions.has(new_owner):
			for role in cls.sim_roles:
				var alt := ShipClasses.for_faction(new_owner, role)
				if not alt.is_empty():
					e["class"] = alt[0].id
					break
		e["faction"] = new_owner
		var s := _live(e, "ship") as Ship
		if s != null:
			s.faction_id = new_owner
			s.set_faction(kit)
			if Teams.installed() and new_owner != "":
				var pilot := _live(e, "pilot") as NpcPilot
				if pilot == null or not pilot.engaged:
					s.team = Teams.of_faction(new_owner)
					var ts := s.get_node_or_null("TurretSystem") as TurretSystem
					if ts != null:
						ts.team = s.team


# --- the home system ----------------------------------------------------------------------------------------

func _populate_home(tr: Dictionary) -> void:
	var m := _space.main
	# A match and the lasting world bring their own traffic rules (none); the autoplay script flies an empty home.
	if m == null or _state == null or not _state.shared.is_empty() or m.autoplay_dir != "" or m.has_meta(StationMatch.LATCH):
		return
	_home = true
	_friends.assign(tr.get("factions", []) as Array)
	if _state != _ranked_state:
		_ranked_state = _state
		_rank = 0
	_standing_t = 0.0
	_visit_t = VISIT_EVERY_MIN_S
	for i in (tr.get("miners", 0) as int):
		_add_home("miner", "miner", NpcPilot.Mode.MINING, 0.2 * float(i))
	for p: Dictionary in (tr.get("patrols", []) as Array):
		for i in (p.get("count", 1) as int):
			_add_home("patrol", p.get("class", "corvette") as String, NpcPilot.Mode.PATROL, 0.5)
	for i in (tr.get("freighters", 0) as int):
		_add_home("freighter", "freighter", NpcPilot.Mode.TRADE, 1.0)


## A new slot of home traffic, due `delay` seconds from now.
func _add_home(role: String, class_id: String, mode: int, delay: float) -> Dictionary:
	var e := {"role": role, "class": class_id, "faction": "", "mode": mode, "at": _t + delay, "ship": null, "pilot": null,
		"slot": _slots.size(), "hit": false}
	_slots.append(e)
	return e


func _count_role(role: String) -> int:
	var n := 0
	for e in _slots:
		if (e.get("role", "") as String) == role:
			n += 1
	return n


## A neighbour that builds `class_id` and is not at war with the player, by turns; "" (an independent) without one.
func _home_faction(class_id: String, turn: int) -> String:
	var cls := ShipClasses.get_def(class_id)
	var fit: Array[String] = []
	for f in _friends:
		if cls != null and cls.factions.has(f) and _state.standing(f) != GameState.Standing.HOSTILE:
			fit.append(f)
	return fit[turn % fit.size()] if not fit.is_empty() else ""


## True while another ship may be spawned: under the cap, and at home with no raider about.
func _room() -> bool:
	if not _home:
		return _alive_count() < Tuning.g().traffic_max
	return not _threat_near and _station_stands() and _alive_count() + _ship_slots.size() < HOME_CAP


## False once the station is gone (lost to raiders): then nothing new flies here.
func _station_stands() -> bool:
	var m := _space.main if is_instance_valid(_space) else null
	return m != null and is_instance_valid(m.station) and m.station.grid != null


func _step_home(delta: float) -> void:
	var m := _space.main if is_instance_valid(_space) else null
	if m == null or m.has_meta(StationMatch.LATCH):
		clear()
		_home = false
		return
	_standing_t -= delta
	if _standing_t <= 0.0 and is_instance_valid(m.station) and m.station.grid != null:
		_standing_t = STANDING_S
		_rank_to(HomeStanding.of(m.station, _state)["rank"] as int)
	if not _station_stands():
		return
	if _scan_t - delta <= 0.0:
		_flee_raiders()
	_sync_buyer()
	if _rank >= VISIT_RANK:
		_visit_t -= delta
		if _visit_t <= 0.0:
			visit_now()


## The station reached `rank`: the traffic it brings, and one line when it went up while the player was here.
func _rank_to(rank: int) -> void:
	if rank > _rank and _rank > 0 and _space.main.events != null:
		var called := _space.main.state.home_title("Your station") if _space.main.state != null else "Your station"
		_space.main.events.notify.emit(RANK_LINES[rank - 1].replace("Your station", called), WorldEvents.Level.INFO, "")
	_rank = maxi(rank, _rank)
	if _rank >= 2 and _count_role("freighter") < 2:
		_add_home("freighter", "freighter", NpcPilot.Mode.TRADE, 40.0)
	if _rank >= VISIT_RANK and _count_role("tug") == 0:
		_add_home("tug", "tug", NpcPilot.Mode.PATROL, 2.0)
	if _rank >= 4 and _count_role("patrol") < 2:
		_add_home("patrol", "corvette", NpcPilot.Mode.PATROL, 2.0)


func _flee_raiders() -> void:
	var m := _space.main
	if m.station == null or not m.station.is_inside_tree():
		return   # the jump away has taken the station out already
	var threats: Array[Ship] = []
	threats.append_array(_space.pirates())
	if m.raid != null:
		threats.append_array(m.raid.raiders())
		threats.append_array(m.raid.attack_ships())
	var centre := m.station.global_position
	_threat_near = false
	for t in threats:
		if not is_instance_valid(t) or not t.alive or not t.is_inside_tree():
			continue
		_threat_near = _threat_near or t.global_position.distance_to(centre) < FLEE_RADIUS_M * 2.0
		for e in _slots:
			var s := _live(e, "ship") as Ship
			var p := _live(e, "pilot") as NpcPilot
			if s != null and p != null and p.mode != NpcPilot.Mode.FLEE and p.mode != NpcPilot.Mode.RESCUE and not p.engaged \
					and s.global_position.distance_to(t.global_position) < FLEE_RADIUS_M:
				p.flee_from(t)


## Places a fresh home ship and gives its pilot the job of its slot.
func _setup_home(e: Dictionary, s: Ship, pilot: NpcPilot, seed_value: int) -> void:
	var m := _space.main
	var centre := m.station.global_position
	var rng := Galaxy.make_rng(Galaxy.mix(seed_value, 31))
	var first := (e.get("round", 0) as int) == 0
	var role := e["role"] as String
	pilot.role = role
	match role:
		"miner":
			s.dmg_scale = 0.0   # the beam is for show: his rocks stay his
			pilot.home_rocks = _miner_rocks(_nth_of_role(e))
			if not pilot.home_rocks.is_empty():
				pilot.rock = pilot.home_rocks[0]
				if first:
					var at := pilot.rock.global_position
					var out := (at - centre).normalized()
					_place(s, at + out * 80.0, at)
				else:
					_place(s, pilot.rock.global_position + (pilot.rock.global_position - centre).normalized() * 700.0, centre)
		"patrol", "tug":
			var radius := PATROL_RING_M if role == "patrol" else TUG_RING_M
			var start := rng.randi() % 8 if role == "patrol" else 2
			start += _nth_of_role(e) * 4
			var ring: Array[Vector3] = []
			for i in 8:
				var a := TAU * float(start + i + 1) / 8.0
				ring.append(centre + Vector3(cos(a) * radius, 45.0 if role == "patrol" else 25.0, sin(a) * radius))
			pilot.route = ring
			if role == "tug":
				pilot.cruise_speed = 22.0
			if first:
				var a0 := TAU * float(start) / 8.0
				_place(s, centre + Vector3(cos(a0) * radius, 45.0, sin(a0) * radius), ring[0])
		"freighter":
			_setup_freighter(s, pilot, rng, centre, first and _nth_of_role(e) == 0)
		"visitor", "buyer":
			pilot.visit = m.station
			pilot.wait_s = VISIT_STAY_S if role == "visitor" else Houses.STAY_S + 60.0
			pilot.cruise_speed = 70.0
			var from := pilot.exit_gate.global_position if pilot.exit_gate != null else centre + Vector3(0, 0, -1000)
			var dir := (from - centre).normalized()
			if role == "buyer":
				dir = _buyer_way(centre, dir)
			var hull := 0.5 * Vector3(m.station.grid.sx, m.station.grid.sy, m.station.grid.sz).length() * m.station.voxel_size
			pilot.dock_point = centre + dir * clampf(hull + 30.0, 30.0, m.station.dock_range(s) * 0.9)
			_place(s, centre + dir * 1100.0, centre)
			if role == "visitor":
				pilot.arrived.connect(_on_visit.bind(e))
				return
			pilot.house = e["house"] as String
			# Already here for a while (he came home, or loaded a save): the ship is at the dock, not on its way.
			if (Houses.buyer(_state).get("until", 0.0) as float) - _state.world_time < Houses.STAY_S - 20.0:
				_place(s, pilot.dock_point, centre)


## The side a buyer comes in from: the one nearest his gate, a little above the plane, whose way to the dock stays clear
## of the rocks (else the clearest). Never the gate's own line, where a visitor may be.
func _buyer_way(centre: Vector3, gate_dir: Vector3) -> Vector3:
	var flat := Vector3(gate_dir.x, 0.0, gate_dir.z)
	flat = flat.normalized() if flat.length_squared() > 1e-4 else Vector3.FORWARD
	var best := flat
	var best_clear := -INF
	for turn: float in [0.6, -0.6, 1.2, -1.2, 1.8, -1.8, 2.4, -2.4, PI]:
		var dir := (flat.rotated(Vector3.UP, turn) + Vector3.UP * 0.35).normalized()
		var clear := LANE_CLEAR_M
		for r: Variant in _space.rocks:
			if is_instance_valid(r):
				var rock := r as VoxelBody
				if rock == null or rock.grid == null:
					continue
				var radius := 0.5 * Vector3(rock.grid.sx, rock.grid.sy, rock.grid.sz).length() * rock.voxel_size
				var near := Geometry3D.get_closest_point_to_segment(rock.global_position, centre, centre + dir * 1100.0)
				clear = minf(clear, near.distance_to(rock.global_position) - radius)
		if clear > best_clear:
			best_clear = clear
			best = dir
		if clear >= LANE_CLEAR_M:
			break
	return best


## A trading house's buyer (`Houses`): its ship comes to the dock, waits while the offer stands and leaves with it.
func _sync_buyer() -> void:
	var b := Houses.buyer(_state)
	var seq := b.get("seq", 0) as int
	var here := false
	var free: Dictionary = {}
	for e in _slots:
		if (e.get("role", "") as String) != "buyer":
			continue
		var busy := typeof(e.get("ship")) != TYPE_NIL or e.has("task")
		if (e["seq"] as int) == seq:
			here = true
			continue
		_send_away(e)
		if not busy:
			e["at"] = INF
			free = e
	if b.is_empty() or here:
		return
	if free.is_empty():
		free = _add_home("buyer", "corvette", NpcPilot.Mode.TRADE, 0.0)
	free["seq"] = seq
	free["house"] = b["name"]
	free["faction"] = b["faction"]
	free["leaving"] = false
	free["at"] = _t


## The buyer of slot `e` flies off, away from the station.
func _send_away(e: Dictionary) -> void:
	var s := _live(e, "ship") as Ship
	var p := _live(e, "pilot") as NpcPilot
	if s == null or p == null or (e["leaving"] as bool) or p.mode != NpcPilot.Mode.TRADE:
		return
	e["leaving"] = true
	p.via = [s.global_position + (s.global_position - _space.main.station.global_position).normalized() * 1500.0]
	p.jump_out = true
	p.phase = NpcPilot.Phase.GO_GATE


## A straight lane past the station, `PASS_M` beside it, heading from one gate's side to another's: the freighter
## jumps in at `LANE_M` already at speed (a heavy hull takes minutes to get there on its own) and out at the far end.
func _setup_freighter(s: Ship, pilot: NpcPilot, rng: RandomNumberGenerator, centre: Vector3, already_close: bool) -> void:
	var gates := _space.gates()
	if gates.is_empty():
		return
	var from := rng.randi() % gates.size()
	var to := from
	# The gate that lies most nearly opposite gives the lane its heading and the ship its destination.
	var best := INF
	for i in gates.size():
		var d := (gates[i].global_position - centre).normalized().dot((gates[from].global_position - centre).normalized())
		if i != from and d < best:
			best = d
			to = i
	var along := gates[to].global_position - gates[from].global_position
	along = along.normalized() if to != from else (centre - gates[from].global_position).normalized()
	var point := _pass_point(centre, along)
	pilot.cruise_speed = FREIGHTER_SPEED
	pilot.exit_gate = gates[to]
	pilot.via = [point, point + along * LANE_M]
	pilot.jump_out = true
	var at := point - along * (FIRST_RUN_M if already_close else LANE_M)
	_place(s, at, point)
	s.linear_velocity = along * FREIGHTER_SPEED * 1.3


## A point `PASS_M` beside the station, square to the lane: the side whose lane stays clear of the rocks, and of those
## the one ahead of and above the start view.
func _pass_point(centre: Vector3, along: Vector3) -> Vector3:
	var u := along.cross(Vector3.UP).normalized() if absf(along.y) < 0.99 else Vector3.RIGHT
	var v := along.cross(u).normalized()
	var ahead := Vector3(0.0, 0.6, -1.0).normalized()
	var best := centre + u * PASS_M
	var best_score := -INF
	for i in 16:
		var a := TAU * float(i) / 16.0
		var dir := u * cos(a) + v * sin(a)
		var p := centre + dir * PASS_M
		var clear := LANE_CLEAR_M
		for r: Variant in _space.rocks:
			if is_instance_valid(r):
				var at := (r as Node3D).global_position
				clear = minf(clear, Geometry3D.get_closest_point_to_segment(at, p - along * 700.0, p + along * 700.0).distance_to(at))
		var score := clear + dir.dot(ahead) * 20.0
		if score > best_score:
			best_score = score
			best = p
	return best


static func _place(s: Ship, at: Vector3, look_at: Vector3) -> void:
	var d := look_at - at
	var basis := Basis.looking_at(d, Vector3.UP) if d.cross(Vector3.UP).length_squared() > 1e-3 else Basis.IDENTITY
	s.global_transform = Transform3D(basis, WorkWay.out_of(s, at))   # nobody appears inside a great work


## Which one of its role the slot is (0, 1).
func _nth_of_role(e: Dictionary) -> int:
	var n := 0
	for other in _slots:
		if other == e:
			return n
		if other.get("role", "") == e.get("role", ""):
			n += 1
	return n


## The larger rocks away from the station and from the asteroid the player starts on, shared out between the miners;
## a miner changes between its rocks only where the way there stays clear of the station.
func _miner_rocks(n: int) -> Array[Node3D]:
	var m := _space.main
	var centre := m.station.global_position
	var found: Array[Node3D] = []
	for r: Variant in _space.rocks:
		if not is_instance_valid(r) or r == m.big_asteroid:
			continue
		var body := r as VoxelBody
		if body != null and body.grid != null and body.global_position.distance_to(centre) > 140.0:
			found.append(body)
	found.sort_custom(func(a: Node3D, b: Node3D) -> bool: return (a as VoxelBody).grid.count > (b as VoxelBody).grid.count)
	var out: Array[Node3D] = []
	if found.is_empty():
		return out
	out.append(found[n % found.size()])
	for i in range(n + 2, mini(found.size(), 6), 2):
		var leg := Geometry3D.get_closest_point_to_segment(centre, out[out.size() - 1].global_position, found[i].global_position)
		var back := Geometry3D.get_closest_point_to_segment(centre, found[i].global_position, out[0].global_position)
		if leg.distance_to(centre) > 110.0 and back.distance_to(centre) > 110.0:
			out.append(found[i])
	return out


## Sends a visitor now (the clock of the next one starts again).
func visit_now() -> void:
	if not _home:
		return
	_visit_t = randf_range(VISIT_EVERY_MIN_S, VISIT_EVERY_MAX_S)
	for e in _slots:
		if (e.get("role", "") as String) == "visitor":
			if _live(e, "ship") == null and not e.has("task"):
				e["at"] = _t
			return
	_add_home("visitor", "corvette", NpcPilot.Mode.TRADE, 0.0)


## The visitor is at the station: one line about something real there, and the docking fee.
func _on_visit(pilot: NpcPilot, e: Dictionary) -> void:
	var m := _space.main
	if not _station_stands():
		return
	pilot.via = [pilot.ship.global_position + (pilot.ship.global_position - m.station.global_position).normalized() * 1500.0]
	pilot.jump_out = true
	var facts := HomeStanding.facts(m.station)
	if facts.is_empty() or m.events == null:
		return
	var fee := VISIT_FEE * maxi(_rank, 1)
	_state.credits += fee
	var def := Factions.get_def(e["faction"] as String)
	var who := "%s surveyor" % def.display_name if def != null else "Independent surveyor"
	var seen := facts[0] if facts.size() < 2 else "%s and %s" % [facts[0], facts[1]]
	m.events.notify.emit("%s: %s. We will tell others. Docking fee: %d Cr." % [who, seen, fee], WorldEvents.Level.INFO, "")


# --- visitors at his outpost ----------------------------------------------------------------------------------

## His outpost in the system this traffic flies in, standing in it; null without one.
func _outpost() -> Station:
	var m := _space.main if is_instance_valid(_space) else null
	if _home or m == null or m.outposts == null:
		return null
	var own: Station = m.outposts.here()
	return own if own != null and own.get_parent() == _space and own.is_alive() else null


func _step_outpost(delta: float) -> void:
	if _outpost() == null:
		return
	for e in _slots:
		# One at a time: not while one is here or due.
		if e.has("outpost") and (typeof(e.get("ship")) != TYPE_NIL or e.has("task") or (e["at"] as float) < INF):
			return
	if _outpost_t < 0.0:
		var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(_salt, OUTPOST_SALT), _outpost_draws))
		var first := _outpost_draws == 0
		_outpost_t = rng.randf_range(OUTPOST_FIRST_MIN_S if first else VISIT_EVERY_MIN_S,
				OUTPOST_FIRST_MAX_S if first else VISIT_EVERY_MAX_S)
		_outpost_draws += 1
	_outpost_t -= delta
	if _outpost_t <= 0.0:
		_outpost_t = -1.0
		visit_outpost_now()


## Sends a ship of this system to his outpost here, unless one is there or on the way, or the owner of the system is
## hostile to him (pirates never call).
func visit_outpost_now() -> void:
	var own := _outpost()
	if own == null or _state == null:
		return
	if _owner != "":
		var def := Factions.get_def(_owner)
		if def == null or def.hostile or _state.standing(_owner) == GameState.Standing.HOSTILE:
			return
	var visitor := _entry("corvette", _owner, NpcPilot.Mode.TRADE)
	for e in _slots:
		if e.has("outpost"):
			if typeof(e.get("ship")) == TYPE_NIL and not e.has("task"):
				e.merge(visitor, true)
				e["at"] = _t
			return
	visitor.merge({"outpost": _space.main.outposts.id_of(own), "at": _t, "ship": null, "pilot": null,
			"slot": _slots.size(), "hit": false})
	_slots.append(visitor)


## Places the visitor on its way in from a gate, bound for the dock of his outpost.
func _setup_outpost_visit(e: Dictionary, s: Ship, pilot: NpcPilot) -> void:
	var own := _outpost()
	pilot.visit = own
	pilot.visit_name = Outposts.entry(_state, e["outpost"] as String).get("name", "your outpost") as String
	pilot.wait_s = VISIT_STAY_S
	pilot.cruise_speed = 70.0
	var centre := own.com_world()
	var from := pilot.exit_gate.global_position if pilot.exit_gate != null else centre + Vector3(0, 0, -1000)
	var dir := (from - centre).normalized()
	var hull := 0.5 * Vector3(own.grid.sx, own.grid.sy, own.grid.sz).length() * own.voxel_size
	pilot.dock_point = centre + dir * clampf(hull + 30.0, 30.0, own.dock_range(s) * 0.9)
	_place(s, centre + dir * 1100.0, centre)
	pilot.arrived.connect(_on_outpost_visit.bind(e))


## The visitor is at the outpost: one line, and on its way out after its stay.
func _on_outpost_visit(pilot: NpcPilot, e: Dictionary) -> void:
	var own := _outpost()
	if own == null:
		return
	pilot.via = [pilot.ship.global_position + (pilot.ship.global_position - own.com_world()).normalized() * 1500.0]
	pilot.jump_out = true
	var m := _space.main
	if m.events == null:
		return
	var def := Factions.get_def(e["faction"] as String)
	var who := "A %s ship" % def.display_name if def != null else "An independent ship"
	m.events.notify.emit("%s docked at %s." % [who, pilot.visit_name], WorldEvents.Level.INFO, "")


# --- shipment freighters (E4, docs/plan-economy.md Decision 6) -----------------------------------------------

## The id of the system this Traffic flies in (-1 when unknown).
func system_id() -> int:
	return _def.info.id if _def != null and _def.info != null else -1


## Keeps one freighter per economy shipment whose current hop is in this system while the system is occupied (`occupied`:
## `EconLive.occupied`, system id -> seat ids), at most `traffic_max` of them; the others stay numbers. A freighter
## flies the sim's schedule: it appears at the gate the shipment came by (or at the origin station), heads for the exit
## gate or docks, and is removed when the hop is over. A hop whose risk roll says "loss" gets an ambush pair that targets
## the freighter; shortly before the hop ends a surviving freighter spares the shipment. Returns the events the host
## applies: {"type": "spare", "id"} (`EconSim.spare_shipment`) and {"type": "survived", "id", "faction", "engaged":
## PackedStringArray of owner ids that damaged an attacker} (escort reputation, once per freighter: when the hop ends,
## or as soon as the ambush those owners fought is beaten off, so that leaving early keeps it). A freighter that died is
## not reported here, the host hears of it through `WorldEvents.ship_destroyed` (the ship carries the meta "shipment_id").
func sync_shipments(econ: EconSim, now: float, occupied: Dictionary) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	for id: int in _ship_slots:
		var slot := _ship_slots[id] as Dictionary
		if not (slot["paid"] as bool) and _beaten_off(slot):
			slot["paid"] = true
			events.append(_survived(id, slot))
	var sys := system_id()
	if econ == null or sys < 0 or not occupied.has(sys):
		for id: int in _ship_slots.keys():
			_drop_shipment(id, true)
		return events
	var here := {}
	for entry in econ.shipments_in(sys, now):
		var id := entry["id"] as int
		here[id] = true
		var e: Dictionary = _ship_slots.get(id, {})
		if e.is_empty():
			if _ship_slots.size() >= Tuning.g().traffic_max:
				continue
			e = _new_shipment_slot(entry)
			_ship_slots[id] = e
			_begin_spawn(e)
		elif (e["entry"] as Dictionary)["hop"] != entry["hop"]:
			_drop_shipment(id, true)   # a later hop of the same shipment in this system: a new freighter
			continue
		e["entry"] = entry
		if (entry["loss_roll"] as bool) and not (e["staged"] as bool) and _live(e, "ship") != null:
			_stage_ambush(e)
		var fs := _live(e, "ship") as Ship
		if fs != null and fs.alive and (e["staged"] as bool) and not (e["spared"] as bool) and now >= (entry["leave"] as float) - SPARE_LEAD_S:
			e["spared"] = true
			events.append({"type": "spare", "id": id})
	for id: int in _ship_slots.keys():
		if here.has(id):
			continue
		var e := _ship_slots[id] as Dictionary
		var fs := _live(e, "ship") as Ship
		if fs != null and fs.alive and (e["staged"] as bool) and not (e["paid"] as bool):
			events.append(_survived(id, e))
		_drop_shipment(id, false)
	return events


func _survived(id: int, e: Dictionary) -> Dictionary:
	return {"type": "survived", "id": id, "faction": e["faction"] as String, "engaged": _engaged_ids(e)}


## True when a seat fought the ambush of this slot, the freighter still flies and no attacker is left.
func _beaten_off(e: Dictionary) -> bool:
	var fs := _live(e, "ship") as Ship
	if fs == null or not fs.alive or not fs.is_inside_tree() or (e["engaged"] as Dictionary).is_empty() \
			or (e["ambush"] as Array).is_empty():
		return false
	for a: Dictionary in e["ambush"] as Array:
		var ps := _live(a, "ship") as Ship
		if ps != null and ps.alive:
			return false
	return true


## Ids of the shipments that have a slot now.
func shipment_ids() -> Array[int]:
	var out: Array[int] = []
	for id: int in _ship_slots:
		out.append(id)
	out.sort()
	return out


## The live freighter of shipment `id` (null when it has none).
func shipment_ship(id: int) -> Ship:
	return _live(_ship_slots.get(id, {}) as Dictionary, "ship") as Ship


## The attackers of a staged loss of shipment `id`.
func ambush_ships(id: int) -> Array[Ship]:
	var out: Array[Ship] = []
	for a: Dictionary in (_ship_slots.get(id, {}) as Dictionary).get("ambush", []) as Array:
		var s := _live(a, "ship") as Ship
		if s != null:
			out.append(s)
	return out


func _new_shipment_slot(entry: Dictionary) -> Dictionary:
	var owner := entry["owner"] as String
	var fac := owner if (owner != "" and Factions.get_def(owner) != null) else ""
	var e := _entry("freighter", fac, NpcPilot.Mode.TRADE)
	e["shipment"] = entry["id"] as int
	e["entry"] = entry
	e["slot"] = 100000 + (entry["id"] as int)
	e["ship"] = null
	e["pilot"] = null
	e["ambush"] = [] as Array[Dictionary]
	e["engaged"] = {}
	e["staged"] = false
	e["spared"] = false
	e["paid"] = false   # the escort reputation of this freighter was reported
	e["hit"] = false
	return e


func _gate_to(sys: int) -> Gate:
	for g in _space.gates():
		if g.to_system == sys:
			return g
	return null


## The station a shipment loads or docks at in this system: the player's home station at home, else the first trade post,
## shipyard or outpost (never a nest or a wreck).
func _dock_body() -> VoxelBody:
	var m := _space.main
	if m != null and m.state != null and m.state.current_system == m.state.galaxy.home_id and is_instance_valid(m.station) and m.station.grid != null:
		return m.station
	for st in _space.npc_stations():
		if st.kind != NpcStation.Kind.NEST and st.kind != NpcStation.Kind.WRECK:
			return st
	return null


func _spawn_shipment(e: Dictionary, bp: Dictionary) -> void:
	var entry := e["entry"] as Dictionary
	if not is_instance_valid(_space) or bp.is_empty() or not _ship_slots.has(entry["id"] as int):
		return
	var seed_value := _seed_of(e)
	var rng := Galaxy.make_rng(seed_value)
	var prev := entry["prev_sys"] as int
	var next := entry["next_sys"] as int
	var in_gate := _gate_to(prev) if prev >= 0 else null
	var out_gate := _gate_to(next) if next >= 0 else null
	var dock := _dock_body() if (next < 0 or prev < 0) else null
	var xf := Transform3D(Basis.IDENTITY, Vector3(rng.randf_range(-1, 1), 0.0, rng.randf_range(-1, 1)).normalized() * 900.0)
	if in_gate != null:
		xf = in_gate.exit_transform()
		xf.origin += xf.basis.x * rng.randf_range(-25.0, 25.0) + xf.basis.y * rng.randf_range(-10.0, 10.0)
	elif dock != null:
		xf.origin = ShipmentFreighter.dock_point(dock, xf.origin)
	elif not _space.gates().is_empty():
		xf = _space.gates()[0].exit_transform()
	if out_gate == null and next >= 0 and not _space.gates().is_empty():
		out_gate = _space.gates()[0]
	var fac := e["faction"] as String
	var s := Fleet.spawn(_space, bp, _team_of(fac), fac, xf)
	if _space.main != null:
		s.died.connect(_space.main._on_ship_died.bind(s))
	s.put_goods(entry["item"] as String, entry["units"] as float)
	var pilot := ShipmentFreighter.new()
	pilot.name = "ShipmentFreighter"
	s.add_child(pilot)
	pilot.setup(s, _space, entry["id"] as int, out_gate, dock if next < 0 else null)
	e["ship"] = s
	e["pilot"] = pilot
	Fleet.make_room(s, _space.ships())
	_flash(s.global_position)
	if (entry["loss_roll"] as bool) and not (e["staged"] as bool):
		_stage_ambush(e)


## The loss roll of this hop is set: an ambush pair appears and targets the freighter (`PirateAI.target`).
func _stage_ambush(e: Dictionary) -> void:
	e["staged"] = true
	var fs := _live(e, "ship") as Ship
	if fs == null or _space == null or (_space.main != null and _def != null
			and FactionSites.no_random_pirates(_space.main.state, _def.info.id)):
		return
	var rng := Galaxy.make_rng(Galaxy.mix(_seed_of(e), 77))
	var ring := _def.info.ring if _def != null and _def.info != null else 0
	var dir := Vector3(rng.randf_range(-1, 1), rng.randf_range(-0.2, 0.2), rng.randf_range(-1, 1)).normalized()
	for k in AMBUSH_PAIR:
		var p := fs.global_position + dir * AMBUSH_DIST + Vector3(float(k) * 40.0, 0.0, 0.0)
		var look := fs.global_position - p
		var ps := Fleet.spawn(_space, Blueprints.pirate(), 1, "pirates", Transform3D(Basis.looking_at(look, Vector3.UP), p))
		var ai := PirateAI.new()
		_space.add_child(ai)
		ai.ship = ps
		ai.target = fs
		ai.home = p
		ai.aggressive = true
		ai.level = ring
		_space.pirates().append(ps)
		if _space.main != null:
			ps.died.connect(_space.main._on_ship_died.bind(ps))
		(e["ambush"] as Array).append({"ship": ps, "ai": ai})


func _engaged_ids(e: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var ids: Array = (e["engaged"] as Dictionary).keys()
	ids.sort()
	for k: Variant in ids:
		out.append(k as String)
	return out


## Removes the slot of shipment `id`: its freighter goes (unless dead: the wreck stays), ambushers far from every seat go.
func _drop_shipment(id: int, kill_ship: bool) -> void:
	var e := _ship_slots.get(id, {}) as Dictionary
	_ship_slots.erase(id)
	if e.is_empty():
		return
	_finish_task(e)
	var fs := _live(e, "ship") as Ship
	if fs != null and fs.alive:
		fs.queue_free()
	var seats: Seats = Seats.of(_space.main) if _space != null and is_instance_valid(_space) and _space.main != null else null
	for a: Dictionary in e.get("ambush", []) as Array:
		var ps := _live(a, "ship") as Ship
		if ps == null:
			continue
		var near := false
		if seats != null and not kill_ship:
			for ss in seats.seat_ships():
				near = near or ss.global_position.distance_to(ps.global_position) < 1500.0
		if not near:
			ps.queue_free()
			var ai := _live(a, "ai") as Node
			if ai != null:
				ai.queue_free()
			if is_instance_valid(_space):
				_space.pirates().erase(ps)


## Every frame: finished blueprints become ships; every half second the engagement of the ambushers is read (a seat that
## damaged an attacker is "engaged" and earns the escort reputation when the freighter gets through) and a freighter
## whose ship died without ever spawning is dropped.
func _process_shipments(delta: float) -> void:
	if _ship_slots.is_empty():
		return
	for id: int in _ship_slots.keys():
		var e := _ship_slots.get(id, {}) as Dictionary
		if e.is_empty():
			continue
		if e.has("task") and WorkerThreadPool.is_task_completed(e["task"] as int):
			_spawn(e, _finish_task(e))
	_engage_t -= delta
	if _engage_t > 0.0:
		return
	_engage_t = 0.5
	var seats: Seats = Seats.of(_space.main) if is_instance_valid(_space) and _space.main != null else null
	for id: int in _ship_slots.keys():
		var e := _ship_slots.get(id, {}) as Dictionary
		if e.is_empty():
			continue
		var fs := _live(e, "ship") as Ship
		if fs != null and not fs.alive:
			_ship_slots.erase(id)   # the host handles the loss through ship_destroyed
			continue
		if seats == null:
			continue
		for a: Dictionary in e["ambush"] as Array:
			var ps := _live(a, "ship") as Ship
			if ps == null:
				continue
			var hitter := ps.last_hit_by as Ship if is_instance_valid(ps.last_hit_by) else null
			var seat := seats.seat_of_ship(hitter) if hitter != null else null
			if seat != null:
				(e["engaged"] as Dictionary)[seat.owner_id] = true


## Placeholder mounts of ships beyond `npc_ship_visible_m` from the camera are hidden; the ships keep flying. Models stay (they
## show their far mesh there): their cells are not in the block mesh.
func _cull_mounts() -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam == null:
		return
	var vis := Tuning.g().npc_ship_visible_m
	for s in ships():
		if s.is_inside_tree() and s.mounts != null and is_instance_valid(s.mounts):
			s.mounts.visible = s.mounts.draws_models() or s.global_position.distance_to(cam.global_position) <= vis


func _flash(at: Vector3) -> void:
	if not is_instance_valid(_space) or not _space.is_inside_tree():
		return
	var l := OmniLight3D.new()
	l.light_energy = 6.0
	l.omni_range = 90.0
	l.light_color = Color(0.7, 0.85, 1.0)
	_space.add_child(l)
	l.global_position = at
	var tw := l.create_tween()
	tw.tween_property(l, "light_energy", 0.0, 0.7)
	tw.tween_callback(l.queue_free)
