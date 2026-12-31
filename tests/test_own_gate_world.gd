extends SceneTree
## A gate of his own in space (lane E3): the body in the mouth of the finished gate work at both ends, ships flying
## through the mouth with nothing in the way, the jump both ways with saves on either side.
## Optional: -- --only=mouth | jump | auto | down | sim

const FAR_POS := Vector3(900.0, 1400.0, 2200.0)
const YAW := 0.4

var _failed := 0
var _scratch := ""
var _far := -1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_run.call_deferred()


## `ok` is a Variant: a comparison with a value out of a record is one to the type check.
func _check(name: String, ok: Variant, reason := "") -> void:
	var good := ok as bool
	if not good:
		_failed += 1
	print(("ok   " if good else "FAIL ") + name + ("" if good or reason == "" else " (%s)" % reason))


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _until(done: Callable) -> bool:
	var t0 := Time.get_ticks_msec()
	while not done.call() and Time.get_ticks_msec() - t0 < 30000:
		await physics_frame
	await _frames(2)
	return done.call() as bool


func _boot(state: GameState) -> Main:
	StartScreen.shown = true
	Main.boot_state = state
	SaveGame.dir_override = _scratch
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await _frames(4)
	return m


func _drop(m: Main) -> void:
	m.queue_free()
	await _frames(3)


## The save of `m`, read back and booted.
func _reload(m: Main) -> Main:
	_check("saved", m.save.write("own_gate") == OK, SaveGame.last_error)
	await _drop(m)
	var state := SaveGame.read(SaveGame.path_of("own_gate"))
	_check("read back", state != null, SaveGame.last_error)
	return await _boot(state)


## A campaign with a finished gate between home and the system four lanes away, every system on the way visited.
func _state() -> GameState:
	var state := GameState.new_game(1)
	var gal := state.galaxy
	var near := GalaxyMap.hops_from(gal, gal.home_id, 4)
	_far = -1
	for id: int in near:
		if near[id] == 4 and (_far < 0 or id < _far):
			_far = id
	for id: int in near:
		state.visit(id)
	var at := Vector3(0.0, 1700.0, 2600.0)
	for k in 2:
		var rec := {"id": "w%d" % (k + 1), "kind": "gate", "system": gal.home_id if k == 0 else _far,
				"pos": GridCodec.vec_out(at if k == 0 else FAR_POS), "yaw": YAW, "stage": GreatWorks.STAGES, "goods": {}, "weld": 0,
				"t": 0, "to": "w%d" % (2 - k), "done": 0, "price": 1.0}
		if k == 0:
			rec["far"] = "home"
		state.works.append(rec)
	state.work_seq = 2
	return state


func _run() -> void:
	await process_frame
	_scratch = OS.get_user_data_dir() + "/own_gate_test"
	Tuning.g().gate_charge_s = 0.4
	Tuning.g().jump_tunnel_min_s = 0.3
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	if only == "" or only == "mouth":
		await _mouth()
	if only == "" or only == "jump":
		await _jumps()
	if only == "" or only == "auto":
		await _autopilot()
	if only == "" or only == "freight":
		await _freighter()
	if only == "" or only == "down":
		await _taken_down()
	if only == "" or only == "sim":
		await _simulation()
	print("own gate world: %d failed" % _failed)
	quit(1 if _failed > 0 else 0)


func _own(m: Main) -> Gate:
	var list := m.system.own_gates()
	return list[0] if not list.is_empty() else null


## The work of the gate end here, built and solid.
func _built(m: Main, id: String) -> WorkSite:
	await _until(func() -> bool: return m.works.site(id) != null)
	var site := m.works.site(id)
	if site != null:
		var all := m.works.plan("gate").order.size()
		_check("work %s stands" % id, await _until(func() -> bool: return site.settled(all)))
	return site


## Smallest distance from the gate's axis to any collision box of the work.
func _clear_radius(site: WorkSite, g: Gate) -> float:
	var best := INF
	var into := g.global_transform.affine_inverse()
	for body: Node in site.find_children("*", "StaticBody3D", false, false):
		for c: Node in body.get_children():
			var shape := c as CollisionShape3D
			if shape == null:
				continue
			var half := (shape.shape as BoxShape3D).size * 0.5
			var box := (into * shape.global_transform) * AABB(-half, half * 2.0)
			var p := Vector2(clampf(0.0, box.position.x, box.end.x), clampf(0.0, box.position.y, box.end.y))
			best = minf(best, p.length())
	return best


## Flies the player's ship straight along the gate's axis, `off` beside it, from `side` (-1 front, 1 back). Returns
## {"hit": bodies it touched, "past": it came out the other side, "drift": metres off its line at the end}.
func _fly(m: Main, g: Gate, side: float, off: Vector2) -> Dictionary:
	var p := m.player
	var xf := g.global_transform
	var dir := -xf.basis.z * side
	var from := xf.origin + xf.basis.z * side * 220.0 + xf.basis.x * off.x + xf.basis.y * off.y
	p.global_transform = Transform3D(Steer.look_basis(dir, Basis.IDENTITY), from)
	p.angular_velocity = Vector3.ZERO
	p.linear_velocity = dir * 80.0
	p.reset_physics_interpolation()
	p.contact_monitor = true
	p.max_contacts_reported = 8
	var hit := {}
	for i in 360:
		p.linear_velocity = dir * 80.0
		await physics_frame
		for b in p.get_colliding_bodies():
			hit[b.name] = true
		if (p.global_position - xf.origin).dot(dir) > 200.0:
			break
	var d := p.global_position - from
	return {"hit": hit.size(), "past": (p.global_position - xf.origin).dot(dir) > 150.0,
			"drift": (d - dir * d.dot(dir)).length()}


func _mouth() -> void:
	var m: Main = await _boot(_state())
	var gal := m.state.galaxy
	m.system.refresh_gates()
	var g := _own(m)
	_check("his gate stands at home", g != null and m.system.own_gates().size() == 1)
	if g == null:
		return
	var w := m.state.works[0]
	_check("in the mouth of the work", g.global_position.is_equal_approx(GridCodec.vec_from(w["pos"])))
	_check("the plan's mouth is the work's middle", (m.works.plan("gate").mouth.origin
			- Vector3(m.works.plan("gate").grid.sx, m.works.plan("gate").grid.sy, m.works.plan("gate").grid.sz) * 2.0).length() < 0.01)
	_check("along the work's axis", absf(g.global_transform.basis.z.dot(Basis(Vector3.UP, YAW).z)) > 0.999)
	_check("its front faces the system", g.global_transform.basis.z.dot(g.global_position) >= 0.0)
	_check("lane and target", g.link_id == 901 and g.to_system == _far and g.gate_id == Galaxy.gate_id(901, gal.home_id) and g.own)
	_check("named after where it leads", g.label == "Gate to %s" % gal.get_system(_far).name, g.label)
	_check("no ring of its own", g.grid.count == 0 and g.get_shape_owners().is_empty())
	_check("apart from the lane gates that traffic and raiders use", not m.system.gates().has(g)
			and m.system.all_gates().size() == m.system.gates().size() + 1 and m.system.own_gate_to(_far) == g)
	_check("open", m.jump.lane_block(g) == "" and g.lane_state == Galaxy.Lane.OPEN)
	_check("next gate on the route is his", _next_is(m, g))
	m.scan.dirty = true
	var rows := m.scan.items(m).filter(func(r: Dictionary) -> bool: return r["key"] == g.gate_id)
	_check("in the system scan like any gate", rows.size() == 1 and rows[0]["name"] == gal.get_system(_far).name
			and rows[0]["lane"] == GalaxyMap.LaneStyle.OPEN, str(rows))
	var watch := Observer.of(m)
	var seen := ((watch.observe("local")["nav"] as Dictionary)["gates"] as Array).filter(
			func(r: Dictionary) -> bool: return r["gid"] == g.gate_id)
	_check("an agent sees it, open", seen.size() == 1 and seen[0]["open"] == true and seen[0]["to_id"] == _far, str(seen))
	var here := (watch.map("local")["systems"] as Array).filter(func(r: Dictionary) -> bool: return r["id"] == gal.home_id)
	var lanes := (here[0]["gates"] as Array) if not here.is_empty() else []
	_check("and the lane on the agent's map", lanes.any(func(r: Dictionary) -> bool: return r["to"] == _far and r["open"] == true),
			str(lanes))
	var site := await _built(m, "w1")
	if site == null:
		return
	var clear := _clear_radius(site, g)
	_check("nothing of the work within the opening", clear < INF and clear >= g.ring_radius() * 0.9 - 0.5, "%.1f m" % clear)
	m.jump.set_physics_process(false)   # the flight is what is tried here, not the jump
	var half := 0.5 * Vector2(m.player.grid.sx, m.player.grid.sy).length() * m.player.voxel_size
	var reach := g.ring_radius() * 0.9 - half - 2.0
	var cells := m.player.grid.count
	for side: float in [-1.0, 1.0]:
		for off: Vector2 in [Vector2.ZERO, Vector2(reach, 0), Vector2(-reach, 0), Vector2(0, reach), Vector2(0, -reach),
				Vector2(reach, reach) * 0.7071, Vector2(-reach, -reach) * 0.7071]:
			var res := await _fly(m, g, side, off)
			_check("through from side %d at %s" % [side, off.round()], res["hit"] == 0 and res["past"] == true
					and (res["drift"] as float) < 3.0, str(res))
	_check("not a block lost", m.player.grid.count == cells)
	var bad := await _fly(m, g, -1.0, Vector2(108.0, 0.0))
	_check("(the same flight into the ring is noticed)", (bad["hit"] as int) > 0 or (bad["drift"] as float) > 3.0, str(bad))
	await _drop(m)


func _next_is(m: Main, g: Gate) -> bool:
	m.state.route_target = _far
	var ok := m.next_gate() == g
	m.state.route_target = -1
	return ok


## Puts the player `ahead` metres before the mouth on `side` and lets the ship fly in.
func _enter(m: Main, g: Gate, side: float) -> void:
	var p := m.player
	var xf := g.global_transform
	var dir := -xf.basis.z * side
	p.global_transform = Transform3D(Steer.look_basis(dir, Basis.IDENTITY), xf.origin + xf.basis.z * side * 60.0)
	p.linear_velocity = dir * 80.0
	p.angular_velocity = Vector3.ZERO
	p.reset_physics_interpolation()
	for i in 240:
		p.linear_velocity = dir * 80.0 if m.jump.state == JumpController.State.IDLE else p.linear_velocity
		await physics_frame
		if m.jump.state != JumpController.State.IDLE:
			return


func _idle(m: Main) -> void:
	for i in 3000:
		await physics_frame
		if m.jump.state == JumpController.State.IDLE:
			return


## The player has just come out of `g`: in front of the mouth, facing and flying away, clear of the work.
func _arrived(m: Main, g: Gate, what: String) -> void:
	var p := m.player
	var fwd := -g.global_transform.basis.z
	var d := p.global_position - g.global_position
	var ahead := d.dot(fwd)
	_check("%s: in front of the mouth" % what, ahead >= Gate.OWN_DEPTH_M * 0.5 + p.built_m and (d - fwd * ahead).length() < 10.0,
			"%.0f m ahead, %.1f beside" % [ahead, (d - fwd * ahead).length()])
	_check("%s: facing away" % what, (-p.global_transform.basis.z).dot(fwd) > 0.99, "%.3f %s %s" % [(-p.global_transform.basis.z).dot(fwd), -p.global_transform.basis.z, fwd])
	_check("%s: flying away" % what, p.linear_velocity.dot(fwd) > 0.0)


func _jumps() -> void:
	var m: Main = await _boot(_state())
	var home := m.state.galaxy.home_id
	m = await _reload(m)   # a save at home with the gate standing
	m.system.refresh_gates()
	var g := _own(m)
	_check("loaded at home: the gate stands", g != null)
	if g == null:
		return
	var passed: Array[String] = []
	m.events.gate_passed.connect(func(id: String) -> void: passed.append(id))
	await _enter(m, g, -1.0)
	_check("flying in from the front charges the gate", m.jump.state == JumpController.State.CHARGE and m.jump.target == _far,
			"%d %d" % [m.jump.state, m.jump.target])
	await _idle(m)
	_check("arrived at the other end", m.state.current_system == _far)
	_check("the gate was passed", passed == [Galaxy.gate_id(901, home)], str(passed))
	var there := _own(m)
	_check("the other gate stands here", there != null and there.to_system == home and there.gate_id == Galaxy.gate_id(901, _far))
	if there == null:
		return
	_check("named Home", there.label == "Gate to Home", there.label)
	_arrived(m, there, "arrival")
	await _frames(240)
	_check("no jump back by itself", m.jump.state == JumpController.State.IDLE and m.state.current_system == _far)
	var site := await _built(m, "w2")
	_check("the far mouth is clear too", site != null and _clear_radius(site, there) >= there.ring_radius() * 0.9 - 0.5)

	# Saved just arrived, and loaded in the system of the far end.
	m.jump.enter_gate(there)
	await _idle(m)
	_check("back home by the other gate", m.state.current_system == home)
	await _enter(m, _own(m), 1.0)
	_check("flying in from behind charges it too", m.jump.state == JumpController.State.CHARGE and m.jump.target == _far,
			"%d %d" % [m.jump.state, m.jump.target])
	await _idle(m)
	var at := m.player.global_position
	m = await _reload(m)
	m.system.refresh_gates()
	there = _own(m)
	_check("loaded just arrived: same place, gate there", m.state.current_system == _far and there != null
			and m.player.global_position.distance_to(at) < 30.0, "%s %s" % [m.player.global_position, at])
	await _frames(240)
	_check("and no jump by itself", m.jump.state == JumpController.State.IDLE and m.state.current_system == _far)
	if there == null:
		return
	await _enter(m, there, 1.0)
	await _idle(m)
	_check("home again", m.state.current_system == home and _own(m) != null)
	_arrived(m, _own(m), "at home")
	await _drop(m)


## The autopilot's order to the far system, from the dock, from behind the gate and from beside its work.
## A captain's ship on its way through his gate: it lines up before the mouth and touches nothing of the work.
func _freighter() -> void:
	var m: Main = await _boot(_state())
	m.raid.process_mode = Node.PROCESS_MODE_DISABLED
	m.system.refresh_gates()
	var g := _own(m)
	_check("captains find his gate", m.crew._gate_to(_far) == g and g != null)
	await _built(m, g.work_id)
	for off: Vector3 in [Vector3(500.0, 80.0, 60.0), Vector3(-200.0, 0.0, -700.0)]:
		var s := Fleet.spawn(m.system as SystemSpace, Fleet.blueprint("freighter", "cranefolk", 3), Teams.of_faction("cranefolk"), "cranefolk",
				Transform3D(Basis.IDENTITY, g.global_transform * off))
		var pilot := ShipmentFreighter.new()
		s.add_child(pilot)
		pilot.setup(s, m.system as SystemSpace, 9000, g, null)
		var hull := s.hull_fraction()
		# Counted in game time: a slow machine flies no slower.
		var took := 0
		while took < 60 * 600 and pilot.phase != ShipmentFreighter.Phase.HOLD:
			took += 1
			await physics_frame
		print("MEASURE a freighter from %s: %.0f s" % [off, took / 60.0])
		await _frames(2)
		var through := pilot.phase == ShipmentFreighter.Phase.HOLD
		_check("a freighter from %s flies through it unhurt" % off, through and s.hull_fraction() >= hull - 0.0005,
				"%s, hull %.3f, %.0f m away" % [through, s.hull_fraction(), s.global_position.distance_to(g.global_position)])
		s.queue_free()
		await _frames(2)
	await _drop(m)


func _autopilot() -> void:
	var m: Main = await _boot(_state())
	var home := m.state.galaxy.home_id
	m.raid.process_mode = Node.PROCESS_MODE_DISABLED
	var passed: Array[String] = []
	m.events.gate_passed.connect(func(id: String) -> void: passed.append(id))
	m.ctrl.set_driver("local")
	await _travel(m, "from the dock", _far, Galaxy.gate_id(901, home), passed)
	for case: Array in [["from behind the gate", Vector3(0.0, 0.0, 700.0)], ["from beside the work", Vector3(420.0, 0.0, 30.0)]]:
		m.system.refresh_gates()
		var g := _own(m)
		var to := home if m.state.current_system == _far else _far
		if g == null:
			_check("%s: a gate here" % case[0], false)
			break
		var back := 1.0 if g.global_transform.basis.z.dot(g.global_position) >= 0.0 else -1.0
		var off := case[1] as Vector3
		var at := g.global_transform * Vector3(off.x, off.y, off.z * back)
		await _built(m, g.work_id)
		m.player.global_position = at
		m.player.linear_velocity = Vector3.ZERO
		m.player.angular_velocity = Vector3.ZERO
		m.player.reset_physics_interpolation()
		await _travel(m, case[0] as String, to, Galaxy.gate_id(901, m.state.current_system), passed)
	await _drop(m)


## Gives the order and waits: it must pass exactly his gate, touch nothing and end done in `to`.
func _travel(m: Main, what: String, to: int, gate_id: String, passed: Array[String]) -> void:
	passed.clear()
	var p := m.player
	var cells := p.grid.count
	p.contact_monitor = true
	p.max_contacts_reported = 8
	var r := Commands.of(m).submit("local", "travel", {"system": to}, "system")
	_check("%s: order taken" % what, r.ok, r.reason)
	if not r.ok:
		return
	var it := Autopilots.of(m).current("local")
	var hit := {}
	var n := 0
	var far_m := 0.0
	while it.is_active() and n < 60 * 240:
		await physics_frame
		n += 1
		for b in p.get_colliding_bodies():
			hit[b.name] = true
		var g := _own(m)
		if g != null and m.jump.state == JumpController.State.IDLE:
			far_m = maxf(far_m, p.global_position.distance_to(g.global_position))
	print("MEASURE %s: %.0f s, up to %.0f m from the gate" % [what, n / 60.0, far_m])
	_check("%s: done" % what, it.state == Intent.State.DONE and m.state.current_system == to,
			"%s %s %s" % [Intent.STATE_NAMES[it.state], it.reason, it.phase])
	_check("%s: through his gate" % what, passed == [gate_id], str(passed))
	_check("%s: nothing touched" % what, hit.is_empty() and p.grid.count == cells, str(hit.keys()))


## An end taken down under a plotted route, and while the gate charges with the player at it.
func _taken_down() -> void:
	var state := _state()
	state.creative = true   # no goods to take back: only what becomes of the lane is tried
	var m: Main = await _boot(state)
	var home := state.galaxy.home_id
	m.system.refresh_gates()
	var g := _own(m)
	state.route_target = _far
	_check("down: the route leads through his gate", g != null and m.next_gate() == g)
	if g == null:
		return
	var why := m.works.take_down("w1")
	_check("down: an end is taken down", why == "", why)
	m.system.refresh_gates()
	await _frames(2)
	_check("down: its body is gone", not is_instance_valid(g) and m.system.own_gates().is_empty()
			and m.system.all_gates().size() == m.system.gates().size())
	var next := m.next_gate()
	var way := state.galaxy.route(home, _far, state)
	_check("down: the route goes the long way", way.size() > 2 and next != null and next.to_system == way[1], str(way))
	await _drop(m)

	state = _state()
	state.creative = true
	Tuning.g().gate_charge_s = 1.2
	m = await _boot(state)
	m.system.refresh_gates()
	g = _own(m)
	var cells := m.player.grid.count
	await _enter(m, g, -1.0)
	_check("down: the gate charges", m.jump.state == JumpController.State.CHARGE)
	why = m.works.take_down("w1")
	m.system.refresh_gates()
	_check("down: taken down while it charges", why == "" and m.system.own_gates().is_empty()
			and m.jump.state == JumpController.State.CHARGE, why)
	await _idle(m)
	_check("down: the travel under way goes through", state.current_system == _far and m.player.alive
			and m.player.grid.count == cells and m.system.own_gates().is_empty())
	Tuning.g().gate_charge_s = 0.4
	await _drop(m)


## One simulated day ends the same with a finished gate as without one.
func _simulation() -> void:
	var prints: Array[Array] = []
	for with_gate: bool in [false, true]:
		var state := _state()
		if not with_gate:
			state.works.clear()
			state.work_seq = 0
		var m: Main = await _boot(state)
		_check("sim: %s gate" % ("his" if with_gate else "no"), Galaxy.own_lanes(state).size() == (1 if with_gate else 0))
		var start := [state.sim.fingerprint(), state.sim.econ.fingerprint()]
		m.director.debug_advance(86400.0)
		var day := [state.sim.fingerprint(), state.sim.econ.fingerprint()]
		_check("sim: a day went by", day[0] != start[0] and day[1] != start[1], "%s %s" % [start, day])
		print("MEASURE sim day %s the gate: factions %d, economy %d" % ["with" if with_gate else "without", day[0], day[1]])
		prints.append(day)
		await _drop(m)
	_check("sim: the day is the same with his gate", prints[0] == prints[1], str(prints))
