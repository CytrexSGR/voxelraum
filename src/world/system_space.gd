class_name SystemSpace
extends Node3D
## Root of the current system's nodes (home: the old "World" node). `plan_build(def)` starts the grids
## on worker threads, `step(budget_ms)` creates the nodes on the main thread, a little at a time
## (docs/plan-world-1.md, P1). Rocks, gates, stations, wrecks and pirates of one system live below it.

## An ambush pirate turns aggressive when the player comes this close (m).
const AMBUSH_RADIUS := 400.0
const AMBUSH_CHECK_S := 0.25
## The ambush waits this far ahead of the gate (the arrival point is 120 m ahead): beyond AMBUSH_RADIUS plus the
## spread, so the player arrives unharmed and meets it a few seconds into the system.
const GATE_EXIT_AHEAD := 650.0

## The system's rock bodies.
var rocks: Array = []
## Ships of the creative spawn menu (`Spawner`); untyped, so a freed one never meets a typed variable.
var spawned: Array = []
var def: SystemDef
## Set by Main before `plan_build`: state, events, missions, traffic, lights.
var main: Main
## Milliseconds the workers spent in total, of the main-thread steps (sum, longest) and their count.
var worker_ms := 0.0
var step_sum_ms := 0.0
var step_max_ms := 0.0
var steps := 0

var _pirates: Array[Ship] = []
var _grace_left_s := 0.0   # arrival grace still owed to pirates spawned by a later build step
var _ais: Array[PirateAI] = []
## Ship classes whose spawn ends the step (like a gate or station setup).
const HEAVY_SHIP_CLASSES: Array[String] = ["cruiser", "capital"]

var _gates: Array[Gate] = []
## His own gates here (`Galaxy.own_lanes`), apart from `_gates`: traffic, patrols and raiders never take them.
var _own_gates: Array[Gate] = []
var _stations: Array[NpcStation] = []
var _items: Array[Dictionary] = []
var _tasks: Array[int] = []     # worker task id per item (kept out of the dicts the workers write)
var _next := 0
var _waited := 0               # tasks before this item are waited for
var _finished := false
var _ambush: Array[Dictionary] = []   # {"ai": PirateAI, "ship": Ship}
var _ambush_t := 0.0
var _prune_t := 0.0
var _roles: Dictionary = {}   # Ship -> "patrol" | "guard" | "ambush"


func npc_stations() -> Array[NpcStation]:
	return _stations


func gates() -> Array[Gate]:
	return _gates


func own_gates() -> Array[Gate]:
	return _own_gates


## Every gate the player, his ships and his autopilot may take.
func all_gates() -> Array[Gate]:
	var out := _gates.duplicate()
	out.append_array(_own_gates)
	return out


## His own gate to system `sys` here, null when none leads there.
func own_gate_to(sys: int) -> Gate:
	for g in _own_gates:
		if g.to_system == sys:
			return g
	return null


## Puts up and takes down the bodies of his own gates as his gate works are finished and taken down.
func sync_own_gates() -> void:
	if main == null or main.state == null or def == null or def.info == null:
		return
	var state := main.state
	var here := def.info.id
	var want := {}   # work id of the end that stands here -> entry of `Gate.setup_own`
	if ShipCommands.refusal(main) == "":
		for l in Galaxy.own_lanes(state):
			var work := GreatWorks.record(state, "w%d" % ((l["id"] as int) - Galaxy.OWN_ID))
			if (work["system"] as int) != here:
				work = GreatWorks.record(state, work["to"] as String)
			if (work["system"] as int) != here:
				continue
			var to := state.galaxy.other_end(l, here)
			# The mouth of a gate work lies in its middle and along its z (`WorkShape`); the front faces the system.
			var pos := GridCodec.vec_from(work["pos"])
			var basis := Basis(Vector3.UP, work["yaw"] as float)
			if basis.z.dot(pos) < 0.0:
				basis = basis * Basis(Vector3.UP, PI)
			var to_name := state.home_title("Home") if to == state.galaxy.home_id else state.galaxy.get_system(to).name
			want[work["id"]] = {"id": Galaxy.gate_id(l["id"] as int, here), "link": l["id"], "to": to, "work": work["id"],
					"pos": pos, "basis": basis, "label": "Gate to %s" % to_name}
	for i in range(_own_gates.size() - 1, -1, -1):
		var g := _own_gates[i]
		var e := want.get(g.work_id, {}) as Dictionary
		if e.is_empty() or (e["id"] as String) != g.gate_id:
			_own_gates.remove_at(i)
			g.get_parent().remove_child(g)
			g.queue_free()
		else:
			g.label = e["label"] as String
			want.erase(g.work_id)
	for id: String in want:
		var gate := Gate.new()
		add_child(gate)
		gate.setup_own(want[id] as Dictionary)
		_own_gates.append(gate)
		main.track_lights(gate)


func pirates() -> Array[Ship]:
	# Purged in place: callers hold and append to this very array.
	for i in range(_pirates.size() - 1, -1, -1):
		if not is_instance_valid(_pirates[i]):
			_pirates.remove_at(i)
	return _pirates


## Pirates, traffic and spawned ships of this system that still exist.
func npc_ships() -> Array[Ship]:
	var out: Array[Ship] = []
	out.append_array(pirates())
	if main != null and main.traffic != null:
		for s in main.traffic.ships():
			if is_instance_valid(s):
				out.append(s)
	for v: Variant in spawned:
		if is_instance_valid(v):
			out.append(v as Ship)
	return out


## Every ship that exists in this system now, the player's among them, each once, in a stable order: pirates, traffic,
## battle, raiders, siege, raid patrols, seats, shuttle, the followed raider, spawned ones (creative mode). What draws or sees ships reads this list.
func ships() -> Array[Ship]:
	var lists: Array = [pirates()]
	if main != null:
		if main.traffic != null:
			lists.append(main.traffic.ships())
		if main.live != null:
			lists.append(main.live.ships())
		if main.station_raid != null:
			lists.append(main.station_raid.ships())
		if main.raid != null:
			lists.append(main.raid.raiders())
			lists.append(main.raid.attack_ships())
		if main.seats != null:
			lists.append(main.seats.seat_ships())
		if main.escape != null:
			lists.append([main.escape.shuttle])
		lists.append([main.pirate])
	lists.append(spawned)
	var out: Array[Ship] = []
	var seen := {}
	for lst: Array in lists:
		# Untyped: a freed entry must not reach a typed variable.
		for v: Variant in lst:
			if not is_instance_valid(v):
				continue
			var s := v as Ship
			if seen.has(s) or not s.is_inside_tree() or not is_ancestor_of(s):
				continue
			seen[s] = true
			out.append(s)
	return out


## "patrol", "guard" or "ambush" for a pirate of this system, "" for any other ship.
func role_of(ship: Ship) -> String:
	return _roles.get(ship, "") as String


## Pirates spawned with `role`.
func pirates_by_role(role: String) -> Array[Ship]:
	var out: Array[Ship] = []
	for s in pirates():
		if role_of(s) == role:
			out.append(s)
	return out


## True when every item was created and traffic is populated.
func is_built() -> bool:
	return _finished


## Starts the work for `d`: warm-ups on the main thread, then one worker task per grid and per pirate
## ship blueprint. Nothing is added to the tree here.
func plan_build(d: SystemDef) -> void:
	def = d
	_items.clear()
	_tasks.clear()
	_next = 0
	_waited = 0
	_finished = false
	StationComposer.warm_up()
	Fleet.warm_up()
	_warm_modules()
	var state := main.state if main != null else null
	# Gates first: the arrival point lies at one of them.
	for e in d.gates:
		var damaged := false
		if state != null:
			var link: Dictionary = state.galaxy.links[e["link"] as int]
			damaged = (link["state"] as int) == Galaxy.Lane.DAMAGED and not state.repaired_links.has(e["link"] as int)
		_items.append({"kind": "gate", "entry": e, "damaged": damaged})
	var nest_alive := false
	for e in d.stations:
		var gone := state != null and (state.destroyed_npc.get(e["id"], -1.0) as float) > state.world_time
		if gone:
			continue
		if (e["kind"] as int) == NpcStation.Kind.NEST:
			nest_alive = true
			if main != null and ShipCommands.refusal(main) != "":
				e["nest"] = NestKinds.Kind.DEN   # the lasting world and a match know no kinds
		e["min_turrets"] = ClassPower.min_turrets_for(d.info.faction)
		_items.append({"kind": "station", "entry": e})
	for e in d.rocks:
		_items.append({"kind": "rock", "entry": e})
	_plan_pirates(nest_alive)
	for it in _items:
		_tasks.append(WorkerThreadPool.add_task(_work.bind(it), false, "system build"))


## Main-thread lookups that fill static caches the worker threads read (module footprints).
func _warm_modules() -> void:
	var g := VoxelGrid.new(8, 8, 8)
	for id: int in [Blocks.TURRET, Blocks.STORAGE, Blocks.CARGO_M, Blocks.THRUSTER_M]:
		Modules.stamp(g, Vector3i(2, 3, 2), id, 0)
	Blueprints.pirate()


func _plan_pirates(nest_alive: bool) -> void:
	var info := def.info
	var p := def.pirates
	var rng := Galaxy.make_rng(Galaxy.mix(info.seed, 900))
	var classes: PackedStringArray = p.get("classes", PackedStringArray()) as PackedStringArray
	var at: Vector3 = p.get("at", Vector3.ZERO) as Vector3
	var k := 0
	var extra := main.missions.extra_pirates(info.id) if main != null and main.missions != null else 0
	# A partner's bastion keeps the roaming ones and the ambush out; who was sent for, and a nest's own guards, stay.
	var kept_out := main != null and FactionSites.no_random_pirates(main.state, info.id)
	var patrols := 0 if kept_out else (p.get("patrols", 0) as int)
	var size := maxi(p.get("patrol_size", 1) as int, 1)
	for _i in patrols:
		var centre := at + _ring_offset(rng, 150.0, 500.0)
		for _j in size:
			_add_pirate(classes, rng, k, centre + _ring_offset(rng, 10.0, 40.0), centre, "patrol", "")
			k += 1
	# Own streams per group: a dead nest or mission extras must not move the other pirates between visits.
	var rng_extra := Galaxy.make_rng(Galaxy.mix(info.seed, 902))
	var rng_guard := Galaxy.make_rng(Galaxy.mix(info.seed, 903))
	var rng_amb := Galaxy.make_rng(Galaxy.mix(info.seed, 901))
	for _i in extra:
		_add_pirate(classes, rng_extra, k, at + _ring_offset(rng, 100.0, 450.0), at, "patrol", "")
		k += 1
	if nest_alive:
		var nest_pos := Vector3.ZERO
		for e in def.stations:
			if (e["kind"] as int) == NpcStation.Kind.NEST:
				nest_pos = e["pos"] as Vector3
		for _i in (p.get("guards", 0) as int):
			_add_pirate(classes, rng_guard, 20 + _i, nest_pos + _ring_offset(rng_guard, 60.0, 160.0), nest_pos, "guard", "")
	var amb := 0 if kept_out else (p.get("gate_ambush", 0) as int)
	var gid := p.get("ambush_gate", "") as String
	if amb > 0 and gid != "":
		for e in def.gates:
			if (e["id"] as String) == gid:
				var exit_pos := (e["pos"] as Vector3) - (e["basis"] as Basis).z * GATE_EXIT_AHEAD
				for _i in amb:
					_add_pirate(classes, rng_amb, 40 + _i, exit_pos + _ring_offset(rng_amb, 20.0, 60.0), exit_pos, "ambush", gid)


func _ring_offset(rng: RandomNumberGenerator, r_min: float, r_max: float) -> Vector3:
	var a := rng.randf() * TAU
	var r := rng.randf_range(r_min, r_max)
	return Vector3(cos(a) * r, rng.randf_range(-0.2, 0.2) * r, sin(a) * r)


func _add_pirate(classes: PackedStringArray, rng: RandomNumberGenerator, k: int, pos: Vector3, home: Vector3,
		role: String, gate_id: String) -> void:
	var cls := "fighter" if classes.is_empty() else classes[rng.randi() % classes.size()]
	var kit := Fleet.kit_of("pirates", 1)
	_items.append({"kind": "ship", "class": cls, "pos": pos, "home": home, "role": role, "gate": gate_id,
		"seed": Galaxy.mix(def.info.seed, 950 + k), "kit": kit, "layers": FactionKits.get_kit(kit).role_layer()})


## Worker thread: builds the grid or blueprint of one item.
func _work(it: Dictionary) -> void:
	var t0 := Time.get_ticks_usec()
	match it["kind"] as String:
		"gate":
			var e: Dictionary = it["entry"]
			it["grid"] = StationComposer.compose_gate(e["faction"] as String, e["seed"] as int, it["damaged"] as bool)
		"station":
			var e: Dictionary = it["entry"]
			if (e["kind"] as int) == NpcStation.Kind.WRECK:
				it["grid"] = StationComposer.compose_wreck(e.get("section", "") as String, e["seed"] as int)
			else:
				var sg := StationComposer.compose(e["kind"] as int, e["faction"] as String, e["seed"] as int, NpcStation.compose_size(e),
						NestKinds.of_entry(e))
				NpcStation.apply_floor(e, sg)
				NpcStation.apply_nest_hangars(e, sg)   # looks at every cell: 50 to 150 ms that no frame has
				it["grid"] = sg
		"rock":
			var e: Dictionary = it["entry"]
			it["grid"] = AsteroidGen.make_with(e["radius"] as int, e["seed"] as int, e["ores"] as Dictionary)
		"ship":
			var bp := Fleet.blueprint(it["class"] as String, "pirates", it["seed"] as int)
			ShipPrep.hull(bp, it["kit"] as int, it["layers"] as PackedInt32Array)
			it["bp"] = bp
	it["ms"] = float(Time.get_ticks_usec() - t0) / 1000.0


## Creates nodes for finished items until `budget_ms` is used up; a gate or station setup ends the
## call (at most one of them per call). Returns true when everything exists. `block` waits for the
## workers (boot, tests).
func step(budget_ms: float, block := false) -> bool:
	if _finished:
		return true
	var t0 := Time.get_ticks_usec()
	while _next < _items.size():
		var it := _items[_next]
		if _waited == _next:
			if not block and not WorkerThreadPool.is_task_completed(_tasks[_next]):
				break
			WorkerThreadPool.wait_for_task_completion(_tasks[_next])
			_waited += 1
			worker_ms += it["ms"] as float
		# The meshes of a ship's prepared hull are made a few per call.
		var left_us := maxi(int(budget_ms * 1000.0) - (Time.get_ticks_usec() - t0), 0)
		if not block and it["kind"] == "ship" and not ShipPrep.meshed(it["bp"] as Dictionary, left_us):
			break
		_next += 1
		var heavy := _setup_item(it)
		if heavy or float(Time.get_ticks_usec() - t0) / 1000.0 >= budget_ms:
			break
	if _next >= _items.size():
		_finished = true
		if main != null and main.traffic != null:
			main.traffic.populate(self, def, main.state)
	var ms := float(Time.get_ticks_usec() - t0) / 1000.0
	steps += 1
	step_sum_ms += ms
	step_max_ms = maxf(step_max_ms, ms)
	return _finished


## Waits for the workers and drops the plan (a cancelled jump).
func abort() -> void:
	for i in range(_waited, _items.size()):
		WorkerThreadPool.wait_for_task_completion(_tasks[i])
	_waited = _items.size()
	_next = _items.size()
	_finished = true


## True for the items that make a long frame (a gate or station body).
func _setup_item(it: Dictionary) -> bool:
	match it["kind"] as String:
		"gate":
			var gate := Gate.new()
			add_child(gate)
			gate.setup_gate(it["entry"] as Dictionary, it["grid"] as VoxelGrid)
			_gates.append(gate)
			if main != null:
				main.track_lights(gate)
			refresh_gates()
			return true
		"station":
			var e: Dictionary = it["entry"]
			var st := NpcStation.new()
			st.system_id = def.info.id
			add_child(st)
			st.setup_npc(e, it["grid"] as VoxelGrid)
			_stations.append(st)
			if (e["kind"] as int) == NpcStation.Kind.NEST:
				st.destroyed.connect(_on_nest_destroyed.bind(st))
				if main != null and NestKinds.of_entry(e) == NestKinds.Kind.YARD:
					_moor_hull(st)
			if main != null:
				main.track_lights(st)
			return true
		"rock":
			var e: Dictionary = it["entry"]
			var a := VoxelBody.new()
			add_child(a)
			a.position = e["pos"] as Vector3
			a.setup(it["grid"] as VoxelGrid, 1.0, e["static"] as bool)
			a.reset_physics_interpolation()
			if not (e["static"] as bool):
				var rng := Galaxy.make_rng(e["seed"] as int)
				a.linear_velocity = Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)) * 0.6
				a.angular_velocity = Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)) * 0.15
			rocks.append(a)
			return false
		"ship":
			_spawn_pirate(it)
			# A cruiser or capital builds its body in 350-400 ms: it gets a step of its own.
			return (it["class"] as String) in HEAVY_SHIP_CLASSES
	return false


func _spawn_pirate(it: Dictionary) -> void:
	var pos: Vector3 = it["pos"]
	var home: Vector3 = it["home"]
	var look := (home - pos) if pos.distance_to(home) > 1.0 else Vector3.FORWARD
	if absf(look.normalized().y) > 0.99:
		look = Vector3.FORWARD
	var ai := add_pirate(it["bp"] as Dictionary, Transform3D(Basis.looking_at(look, Vector3.UP), pos), home, it["role"] as String)
	if it["role"] == "ambush":
		_ambush.append({"ai": ai, "ship": ai.ship})


## A pirate ship of this system with its pilot, seen and shot like all of them; `role` as `role_of` says it.
func add_pirate(bp: Dictionary, xf: Transform3D, home: Vector3, role: String) -> PirateAI:
	var s := Fleet.spawn(self, bp, 1, "pirates", xf)
	var ai := PirateAI.new()
	add_child(ai)
	ai.ship = s
	ai.player = main.player if main != null else null
	ai.home = home
	ai.level = def.info.ring
	_pirates.append(s)
	_ais.append(ai)
	if _grace_left_s > 0.0:
		ai.start_grace(_grace_left_s)
	_roles[s] = role
	if main != null:
		main.track_lights(s)
		s.died.connect(main._on_ship_died.bind(s))
		s.mode_switch_started.connect(main._on_mode_switch.bind(s))
	return ai


## The player just arrived (gate or drive): every pirate here, built or still to be built, ignores him for `seconds`
## unless he hits one (docs/plan-day-balance.md). A gate arrival into an ambush gate also warns him.
func start_arrival_grace(seconds: float, arrival_gate_id: String) -> void:
	_grace_left_s = seconds
	for ai in _ais:
		if is_instance_valid(ai):
			ai.start_grace(seconds)
	if def != null and arrival_gate_id != "" and (def.pirates.get("gate_ambush", 0) as int) > 0 \
			and (def.pirates.get("ambush_gate", "") as String) == arrival_gate_id and main != null \
			and not FactionSites.no_random_pirates(main.state, def.info.id):
		main.events.notify.emit("Pirate ambush ahead", WorldEvents.Level.WARN, "")


## The captured hull in the gantry of a breakers' yard (`AdriftHull`), nose out.
func _moor_hull(st: NpcStation) -> void:
	var berth := StationComposer.yard_berth(st.entry["seed"] as int, NpcStation.compose_size(st.entry))
	var dir := berth["dir"] as Vector3
	var at := st.transform * (dir * (berth["from"] as float) + Vector3(0.5, 0.5, 0.5))
	AdriftHull.spawn(self, main, NestKinds.hull_of(main.state, st.entry, def.info.ring),
			Transform3D(Basis.looking_at(st.transform.basis * dir, Vector3.UP), at))


func _on_nest_destroyed(st: NpcStation) -> void:
	if main == null:
		return
	var state := main.state
	# Before the respawn time is set: the hoard is the one of this life of the nest.
	var crates := Plunder.spill(state, def.info, st, self)
	state.destroyed_npc[st.station_id] = state.world_time + Tuning.g().nest_respawn_s
	# Down for the simulation as well, until the same time: no raids from it, no loot to it. Only the own campaign's.
	if state.sim != null and ShipCommands.refusal(main) == "":
		state.sim.timer("nest_down")[def.info.id] = state.destroyed_npc[st.station_id]
		var rec := state.sim.record(def.info.id)
		if rec != null:
			rec.station_hp = 0.0
	var hull_line := ""
	for n: Node in find_children("*", "AdriftHull", true, false):
		var h := n as AdriftHull
		if h.moored and h.spec.get("station", "") == st.station_id:
			h.cast_off(state.world_time + AdriftHull.LIFE_S)
			hull_line = " Its hull is adrift for %d minutes." % roundi(AdriftHull.LIFE_S / 60.0)
	var reward := 1000 * maxi(def.info.ring, 1)
	state.credits += reward
	main.events.nest_destroyed.emit(def.info.id, (st.entry.get("size", 0) as int) >= 1)
	main.events.rewarded.emit("nest")
	main.events.notify.emit("%s destroyed: +%s. Its hoard drifts free: %d crates.%s" % [
		NestKinds.title(st.entry, st.kind, st.faction_id), Hud.format_credits(reward), crates, hull_line], WorldEvents.Level.INFO, "")


## Lane state and label of every gate (call after rep or repairs changed).
func refresh_gates() -> void:
	if main == null or main.jump == null:
		return
	sync_own_gates()
	for g in all_gates():
		if is_instance_valid(g):
			main.jump.apply_lane_state(g)


func _physics_process(delta: float) -> void:
	_grace_left_s = maxf(_grace_left_s - delta, 0.0)
	_ambush_t -= delta
	if _ambush_t <= 0.0 and not _ambush.is_empty():
		_ambush_t = AMBUSH_CHECK_S
		if main != null and is_instance_valid(main.player) and main.player.alive and main.player.is_inside_tree():
			var pp := main.player.global_position
			for e in _ambush:
				var sv: Variant = e["ship"]   # entries are never pruned: a jump or a kill leaves a freed ship in them
				if not is_instance_valid(sv):
					continue
				var s := sv as Ship
				if s.is_inside_tree() and s.global_position.distance_to(pp) < AMBUSH_RADIUS:
					(e["ai"] as PirateAI).aggressive = true
	_prune_t -= delta
	if _prune_t <= 0.0:
		_prune_t = 2.0
		var keep: Array[PirateAI] = []
		for ai in _ais:
			if is_instance_valid(ai) and is_instance_valid(ai.ship):
				keep.append(ai)
			elif is_instance_valid(ai):
				ai.queue_free()
		_ais = keep


## Sun, sky and fog of this system, written by the rig that owns `sun`. Home is left to `Main.apply_home_environment`.
func apply_environment(_env: Environment, sun: DirectionalLight3D) -> void:
	if def == null or sun == null:
		return
	var toward := def.sun_dir.normalized() if def.sun_dir.length_squared() > 1e-6 else Vector3(0.4, 0.5, 0.75).normalized()
	# A sun straight ahead of the arriving ship leaves it a black silhouette: mirror it behind the view.
	var ahead := -def.arrival_basis.z
	var along := toward.dot(ahead)
	if along > 0.35:
		toward = (toward - ahead * (2.0 * along)).normalized()
	var look := SystemSky.of(def.info)
	var colour := look.get("sun_colour", def.sun_colour) as Color
	(sun.get_parent() as LightRig).show_system(toward, colour, def.sky_tint, def.nebula, def.nebula_colour, look)


## Re-kits the stations, gates and patrols of the current system after an owner change (docs/plan-faction-sim.md
## decision 3): kit and faction of every gate and non-nest station, the live ships of the old owner (kit, faction,
## and their team while `Teams` is installed), lane labels. Layout (ids, positions, kinds) stays with the founder.
func apply_owner(faction_id: String) -> void:
	var old := ""
	if def != null and def.info != null:
		old = def.info.faction
		def.info.faction = faction_id
	var kit := Gate.kit_of(faction_id)
	for g in _gates:
		if is_instance_valid(g):
			g.faction_id = faction_id
			g.set_faction(kit)
	for st in _stations:
		if not is_instance_valid(st) or st.kind == NpcStation.Kind.NEST or st.kind == NpcStation.Kind.WRECK:
			continue
		st.faction_id = faction_id
		st.entry["faction"] = faction_id
		st.set_faction(kit)
		st.team = Teams.of_faction(faction_id)
		if st.turrets != null and Teams.installed():
			st.turrets.team = st.team
		st.set_min_turrets(ClassPower.min_turrets_for(faction_id))
	if main != null and main.traffic != null:
		main.traffic.rekit(old, faction_id)
	for e in def.gates if def != null else ([] as Array[Dictionary]):
		e["faction"] = faction_id
	for e in def.stations if def != null else ([] as Array[Dictionary]):
		if (e["kind"] as int) != NpcStation.Kind.NEST and (e["kind"] as int) != NpcStation.Kind.WRECK:
			e["faction"] = faction_id
	refresh_gates()
