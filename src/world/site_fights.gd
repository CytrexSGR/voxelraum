class_name SiteFights
extends Node
## The ships a building site brings while he is in its system (docs/plan-sandbox-8-sites.md, T4): the pirates that come
## for a running stage, at most once a stage, and the faction's two guards, at such a raid or wherever its finished
## bastion keeps watch for its partner. A raid beaten pays him; one he leaves, or that has the site to itself for three
## minutes, costs the stage two hours. The mark in the slot's record: -(stage + 1) while it runs, stage + 1 afterwards.
## Ships live in the system and go with it: after loading, a raid is announced anew.

const WARN_S := 30.0
const LAST_STROKES := 5
const HOLD_S := 180.0
const REWARD_PER_RING := 800
const REP := 2
const LOST_HOURS := 2.0
const GUARDS := 2
## Ring -> the pirates that come. Set by fights of a ship a yard sells of the class the ring asks for (`HullMarket.ARMS`), flown by the
## autopilot with the guards at its side: the start ship in rings 1 and 2, a frigate in 3 and 4, a cruiser in 5.
const RAIDS := {
	1: ["fighter", "fighter"],
	2: ["fighter", "fighter", "fighter"],
	3: ["frigate", "frigate", "fighter", "fighter"],
	4: ["cruiser", "frigate", "fighter", "fighter"],
	5: ["cruiser", "frigate", "frigate", "frigate"],
}
## Ring -> the class of the guards.
const GUARD_CLASS := {1: "fighter", 2: "fighter", 3: "corvette", 4: "corvette", 5: "corvette"}
## Raiders circle the site here, and count as at it within `AT_M` of its middle.
const ORBIT_M := FactionSites.SITE_R + 90.0
const AT_M := FactionSites.SITE_R + 300.0
const START_M := 1100.0
## Guards at his side keep this far from him.
const SIDE_M := 130.0
## A pilot takes on what comes this near.
const ENGAGE_M := 700.0
## Nobody is chased further than this from what a pilot circles.
const LEASH_M := 2500.0
const LEAVE_S := 25.0
## One that leaves is gone once it is this far from him, at the latest after `LEAVE_MAX_S` more.
const GONE_M := 1200.0
const LEAVE_MAX_S := 60.0
## A pilot that has not moved `STUCK_M` in `STUCK_S` flies out for `FREE_S`: it hangs in the steel.
const STUCK_M := 8.0
const STUCK_S := 6.0
const FREE_S := 5.0
const SALT := 0x5A1D

var sites: FactionSites
var main: Main
## Seconds until the announced raid is here, 0 when none is announced.
var warn_left := 0.0
## Seconds the raiders had the site to themselves.
var calm_s := 0.0

var _space: SystemSpace
var _state: GameState
## The raid that is announced or running: {"id", "stage", "system", "faction", "title", "pos", "count"}.
var _raid: Dictionary = {}
var _prep: ShipPrep
## The guards of a bastion, on the worker, and who they are for.
var _guard_prep: ShipPrep
var _guard_faction := ""
## What is built comes in one ship a frame.
var _arriving: Array[Callable] = []
var _raiders: Array[Ship] = []
var _guards: Array[Ship] = []
var _leaving: Array[Ship] = []
## Raider -> the hit points it had lost when last looked at.
var _hurt: Dictionary = {}
## Guards of a bastion came once on this visit: the fallen do not come again.
var _watched := false
var _look_t := 0.0
var _warned := -1


func setup(s: FactionSites) -> void:
	sites = s
	main = s.main


func raiders() -> Array[Ship]:
	_drop_dead(_raiders)
	return _raiders


func guards() -> Array[Ship]:
	_drop_dead(_guards)
	return _guards


func _exit_tree() -> void:
	_drop_preps()


func _drop_preps() -> void:
	for p: ShipPrep in [_prep, _guard_prep]:
		if p != null:
			p.drop()
	_prep = null
	_guard_prep = null
	_arriving.clear()


func _physics_process(delta: float) -> void:
	if main == null or ShipCommands.refusal(main) != "":
		return
	var space := main.system as SystemSpace
	if main.state != _state or space != _space:
		_moved(space)
	# Gone from the site's system, a raid is lost.
	if not _raid.is_empty() and main.state.current_system != (_raid["system"] as int):
		_resolve(false)
	if space == null or space.def == null or not space.is_inside_tree():
		return
	# The same system built anew: the raid is announced again.
	if not _raid.is_empty() and (_raid["space"] as int) != space.get_instance_id():
		# A jump builds the new system before it says where he is: only when it is over is this the same one.
		if main.jump.state != JumpController.State.IDLE:
			return
		_raid = {}
	_look_t -= delta
	if _look_t <= 0.0:
		_look_t = 0.5
		_look()
	if warn_left > 0.0:
		_count_down(delta)
	elif not _raid.is_empty() and _prep == null and _arriving.is_empty():
		_fight(delta)


## A new system, or a new game: the ships are gone with the old one.
func _moved(space: SystemSpace) -> void:
	if main.state != _state:
		_raid = {}
	_state = main.state
	_space = space
	warn_left = 0.0
	calm_s = 0.0
	_watched = false
	_drop_preps()
	_raiders.clear()
	_guards.clear()
	_leaving.clear()
	_hurt.clear()


## Twice a second: whether a raid is due here, and whether a bastion's guards belong at his side.
func _look() -> void:
	var state := main.state
	var system := state.current_system
	if main.jump.state != JumpController.State.IDLE or not is_instance_valid(main.player) or not main.player.alive:
		return
	if FactionSites.no_random_pirates(state, system):
		if not _watched:
			_watched = true
			for e in FactionSites.finished(state):
				if e["kind"] == "bastion" and (e["system"] as int) == system and e["partner"] as bool:
					_guard_faction = e["faction"] as String
					_guard_prep = _build(_guard_orders(_guard_faction, system))
					break
		return
	if not _raid.is_empty() or Settings.raid_pace == "off" or Settings.raid_pace == "call" or FirstGrace.holds(main):
		return
	for site in FactionSites.list(state):
		if (site["system"] as int) != system or (site["weld"] as int) > 0:
			continue
		var rec := FactionSites._running(state, site["id"] as String)
		var stage := site["stage"] as int
		if (rec["raid"] as int) != stage + 1:
			_announce(site, rec)
			return


func _announce(site: Dictionary, rec: Dictionary) -> void:
	var stage := site["stage"] as int
	var ring := main.state.galaxy.get_system(site["system"] as int).ring
	rec["raid"] = -(stage + 1)
	_raid = {"id": site["id"], "stage": stage, "system": site["system"], "faction": site["faction"],
			"space": _space.get_instance_id(), "title": FactionSites.title(site), "pos": site["pos"], "ring": clampi(ring, 1, 5)}
	warn_left = WARN_S
	_warned = -1
	calm_s = 0.0
	_prep = _build(_orders() + _guard_orders(_raid["faction"] as String, site["system"] as int))
	main.events.notify.emit("Pirates are coming for the %s. If they win, its stage loses two hours" % _raid["title"], WorldEvents.Level.WARN, "")


## The group of this raid, [class, seed, faction, team] each: the same each time it is asked.
func _orders() -> Array[Array]:
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(main.state.galaxy.seed, SALT),
			(_raid["id"] as String).hash() + (_raid["stage"] as int)))
	var out: Array[Array] = []
	for cls: String in RAIDS[_raid["ring"]]:
		out.append([cls, rng.randi(), "pirates", Teams.PIRATES])
	return out


func _guard_orders(faction: String, system: int) -> Array[Array]:
	var out: Array[Array] = []
	for k in GUARDS:
		out.append([GUARD_CLASS[clampi(main.state.galaxy.get_system(system).ring, 1, 5)], k + 1, faction, Teams.PLAYER])
	return out


## The hulls are built on a worker while the warning runs.
static func _build(orders: Array[Array]) -> ShipPrep:
	Fleet.warm_up()
	var kits: Array[int] = []
	var layers: Array[PackedInt32Array] = []
	for o in orders:
		kits.append(Fleet.kit_of(o[2] as String, o[3] as int))
		layers.append(FactionKits.get_kit(kits[kits.size() - 1]).role_layer())
	return ShipPrep.start(func() -> Array:
		var out: Array = []
		for i in orders.size():
			var bp := Fleet.blueprint(orders[i][0] as String, orders[i][2] as String, orders[i][1] as int)
			ShipPrep.hull(bp, kits[i], layers[i])
			out.append(bp)
		return out)


func _count_down(delta: float) -> void:
	warn_left = maxf(warn_left - delta, 0.0)
	var left := ceili(warn_left)
	if left != _warned and left > 0:
		var first := _warned < 0
		_warned = left
		var names := {}
		for o in _orders():
			names[o[0]] = (names.get(o[0], 0) as int) + 1
		# The words of a raid at home, unless it has a class those do not name.
		var known := names.keys().all(func(c: String) -> bool: return c == ClassPower.RAIDER or RaidBudget.HEAVY.has(c))
		var force := RaidBudget.text(names) if known else " + ".join(names.keys().map(func(c: String) -> String:
			return "%d %s%s" % [names[c], c, "" if names[c] == 1 else "s"]))
		var dist := main.player.global_position.distance_to(_raid["pos"] as Vector3) if is_instance_valid(main.player) else 0.0
		main.hud.show_warning(Hud.raid_warning(_raid["title"] as String, left, dist, force), 1.2)
		# The alarm once, then quiet strokes for the last seconds: a loud one each second drowns everything.
		if first:
			main.sfx.alarm()
		elif left <= LAST_STROKES:
			main.sfx.play("pick", 4.0, 0.7)


func _fight(delta: float) -> void:
	var here := _raiders.size()
	_drop_dead(_raiders)
	var at_site := false
	for s: Ship in _raiders.duplicate():
		# One without guns limps off: beaten as well.
		if not (Loadouts.has_guns(s) or Loadouts.has_turrets(s)):
			_raiders.erase(s)
			_leaving.append(s)
			continue
		if s.hp_lost > (_hurt.get(s, 0.0) as float) and s.last_hit_by == main.player:
			calm_s = 0.0
		_hurt[s] = s.hp_lost
		at_site = at_site or s.global_position.distance_to(_raid["pos"] as Vector3) <= AT_M
	if here > 0 and _raiders.is_empty():
		_resolve(true)
		return
	if at_site:
		calm_s += delta
		if calm_s >= HOLD_S:
			_resolve(false)


func _resolve(won: bool) -> void:
	var state := _state
	var rec := FactionSites._running(state, _raid["id"] as String)
	if not rec.is_empty():
		rec["raid"] = (_raid["stage"] as int) + 1
	var title := _raid["title"] as String
	if won:
		var ring := state.galaxy.get_system(_raid["system"] as int).ring
		var cr := 0 if state.creative else REWARD_PER_RING * ring
		state.credits += cr
		state.add_rep(_raid["faction"] as String, REP)
		if cr > 0:
			main.events.rewarded.emit("defence")
		main.events.notify.emit("The pirates at the %s are beaten: %d Cr and better standing" % [title, cr], WorldEvents.Level.INFO, "")
	elif not rec.is_empty():
		sites.set_back(_raid["id"] as String, LOST_HOURS)
		main.events.notify.emit("The pirates had their way at the %s: its stage loses two hours" % title, WorldEvents.Level.WARN, "")
	_raid = {}
	warn_left = 0.0
	calm_s = 0.0
	_hurt.clear()
	_drop_preps()
	_send_off(_raiders)
	_send_off(_guards)


func _send_off(ships: Array[Ship]) -> void:
	for s in ships:
		if is_instance_valid(s):
			_leaving.append(s)
			var pilot := s.get_node_or_null("SitePilot") as SitePilot
			if pilot != null:
				pilot.leave(LEAVE_S)
	ships.clear()


static func _drop_dead(ships: Array[Ship]) -> void:
	for i in range(ships.size() - 1, -1, -1):
		if not is_instance_valid(ships[i]) or not ships[i].alive or ships[i].is_queued_for_deletion():
			ships.remove_at(i)


## The announced pirates arrive, and the guards with them, one ship a frame.
func _process(_delta: float) -> void:
	if _space == null or _space != main.system:
		return
	if not _arriving.is_empty():
		(_arriving.pop_front() as Callable).call()
	elif _prep != null and warn_left <= 0.0 and _prep.ready():
		var built := _prep.take()
		_prep = null
		_arrive(built)
	elif _guard_prep != null and _guard_prep.ready():
		var built := _guard_prep.take()
		_guard_prep = null
		for k in GUARDS:
			_arriving.append(_bastion_guard.bind(built[k] as Dictionary, k))


func _arrive(built: Array) -> void:
	var centre := _raid["pos"] as Vector3
	var out := centre.normalized() if centre.length_squared() > 1.0 else Vector3.BACK
	var count := (RAIDS[_raid["ring"]] as Array).size()
	for i in count:
		_arriving.append(_raider.bind(built[i] as Dictionary, centre, out, i, count))
	var faction := _raid["faction"] as String
	if main.state.standing(faction) != GameState.Standing.HOSTILE:
		_drop_dead(_guards)
		for k in GUARDS - _guards.size():
			_arriving.append(_site_guard.bind(built[count + k] as Dictionary, faction, centre, out, k))


func _raider(bp: Dictionary, centre: Vector3, out: Vector3, i: int, count: int) -> void:
	var p := centre + out * START_M + Vector3(float(i % 2) * 90.0, float(i / 2) * 60.0, float(i) * 40.0)
	var s := _ship(bp, Teams.PIRATES, "pirates", p, centre)
	_space.pirates().append(s)
	var pilot := _pilot(s, ORBIT_M, float(i) * TAU / count)
	pilot.centre = centre
	pilot.fires_at_centre = true
	pilot.foes = func() -> Array[Ship]:
		var near: Array[Ship] = []
		near.assign(guards())
		if is_instance_valid(main.player):
			near.append(main.player)
		return near
	_raiders.append(s)


func _site_guard(bp: Dictionary, faction: String, centre: Vector3, out: Vector3, k: int) -> void:
	var p := centre + out * (ORBIT_M - 60.0) + Vector3(float(k) * 60.0 - 30.0, 40.0, 0.0)
	_guard(_ship(bp, Teams.PLAYER, faction, p, p + out), float(k) * PI, centre, FactionSites.SITE_R + 40.0)


func _bastion_guard(bp: Dictionary, k: int) -> void:
	if not is_instance_valid(main.player):
		return
	var p := main.player.global_position + Vector3((float(k) * 2.0 - 1.0) * SIDE_M, 30.0, 40.0)
	_guard(_ship(bp, Teams.PLAYER, _guard_faction, p, p + Vector3.FORWARD), float(k) * PI, Vector3.INF, SIDE_M)


## A guard circles `centre`, or him with Vector3.INF, and takes on the pirates.
func _guard(s: Ship, angle: float, centre: Vector3, radius: float) -> void:
	var pilot := _pilot(s, radius, angle)
	pilot.centre = centre
	pilot.foes = func() -> Array[Ship]:
		var near: Array[Ship] = []
		for p: Variant in _space.pirates():
			if is_instance_valid(p) and (p as Ship).alive:
				near.append(p as Ship)
		return near
	_guards.append(s)


func _ship(bp: Dictionary, team: int, faction: String, pos: Vector3, toward: Vector3) -> Ship:
	var s := Fleet.spawn(_space, bp, team, faction, Transform3D(Steer.look_basis(toward - pos, Basis.IDENTITY), pos))
	main.track_lights(s)
	s.died.connect(main._on_ship_died.bind(s))
	return s


func _pilot(s: Ship, radius: float, angle: float) -> SitePilot:
	var pilot := SitePilot.new()
	pilot.name = "SitePilot"
	pilot.ship = s
	pilot.main = main
	pilot.radius = radius
	pilot.angle = angle
	pilot._steer.unwedge = true
	s.add_child(pilot)
	return pilot


## Flies one of these ships: circles its middle, fights who comes near with the combat flight of `NpcPilot`, and flies
## off when told to or without guns.
class SitePilot extends Node:
	var ship: Ship
	var main: Main
	## What it circles, Vector3.INF for the player.
	var centre := Vector3.INF
	var radius := 100.0
	var angle := 0.0
	## A raider that has nothing else to do shoots at what it circles: for the eye only, a site takes no harm.
	var fires_at_centre := false
	## -> Array[Ship], whom it may take on.
	var foes: Callable
	var _fight: NpcPilot
	var _steer := SteerState.new()
	var _foe: Ship
	var _look := 0.0
	var _armed := true
	var _leaving := false
	var _leave_left := 0.0
	var _spot := Vector3.INF
	var _still_s := 0.0
	var _free_left := 0.0

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE and _fight != null:
			_fight.free()

	## Flies away, and is gone after `seconds`.
	func leave(seconds: float) -> void:
		if not _leaving:
			_leaving = true
			_leave_left = seconds

	## True while it flies out of something it hung on.
	func _wedged(delta: float, pos: Vector3) -> bool:
		if _free_left > 0.0:
			_free_left -= delta
			return true
		if pos.distance_to(_spot) > STUCK_M:
			_spot = pos
			_still_s = 0.0
		_still_s += delta
		if _still_s >= STUCK_S:
			_still_s = 0.0
			_free_left = FREE_S
		return false

	func _physics_process(delta: float) -> void:
		if ship == null or not ship.alive or not is_instance_valid(main.player):
			return
		ship.cmd_fire = false
		ship.cmd_fire_secondary = false
		var at := centre if centre != Vector3.INF else main.player.global_position
		var pos := ship.global_position
		_look -= delta
		if _look <= 0.0:
			_look = 0.5
			_armed = Loadouts.has_guns(ship) or Loadouts.has_turrets(ship)
			_foe = null
			var best := ENGAGE_M
			for other: Ship in foes.call() as Array[Ship]:
				var d := pos.distance_to(other.global_position)
				if other.alive and d < best and at.distance_to(other.global_position) < LEASH_M and Teams.hostile(ship.team, other.team):
					best = d
					_foe = other
		if not _armed:
			leave(LEAVE_S)
		if _leaving:
			_leave_left -= delta
			if _leave_left < 0.0 and (pos.distance_to(main.player.global_position) > GONE_M or _leave_left < -LEAVE_MAX_S):
				ship.queue_free()
				return
		if _leaving or _wedged(delta, pos):
			var away := (pos - at).normalized() if pos.distance_squared_to(at) > 1.0 else Vector3.BACK
			Steer.fly(ship, _steer, pos + away * 500.0, 80.0, false)
			return
		if is_instance_valid(_foe) and _foe.alive:
			if _fight == null:
				_fight = NpcPilot.new()
				_fight.ship = ship
				_fight.player = main.player
				_fight._g1_speed = Loadouts.g1_speed(ship)
			_fight._engage_body(delta, _foe)
			return
		var near := pos.distance_to(at) < radius + 80.0
		if near:
			angle += delta * 30.0 / radius
		Steer.fly(ship, _steer, WorkWay.way(ship, at + Vector3(cos(angle), 0.15 * sin(angle * 2.0), sin(angle)) * radius), 70.0, false)
		if fires_at_centre and near:
			if ship.mode != Ship.Mode.COMBAT:
				ship.toggle_mode()
			ship.cmd_target = Steer.look_basis(at - pos, ship.global_transform.basis)
			ship.cmd_has_target = true
			ship.cmd_fire = (-ship.global_transform.basis.z).dot((at - pos).normalized()) > 0.95
