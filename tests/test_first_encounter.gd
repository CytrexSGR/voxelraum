extends SceneTree
## B1 day balance (docs/plan-day-balance.md): a fair first encounter for the starter ship without weaker pirates.
## Flying duels (E1-E6) with the real `Blueprints.player()` against pirates under `PirateAI`, the arrival grace against
## pirate turrets and pilots (E7a-E7c), the ring tables (E8). Median / counts over seeds 1-5. Run:
##   XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_first_encounter.gd
## Optional: -- --only=E1,E4,E7c (comma list of row ids). Prints one E row per scenario and `failed: N`.
## "Disabled" = hull <= 0.15 or core lost. The player is set up like `Main._spawn_ship`: `Fleet.spawn` dresses the ship with
## the class scales of `Loadouts` (a class-less player gets a default), so toughness / dmg_scale / shield_scale are set to
## what Main gives and the shield is `rescan()`ned (it reads the scale only on attach and on voxels_changed).
## A "hit" on the player counts shield damage too (the starter now carries a shield: a first hit empties the bubble, not the hull).

const DT := 1.0 / 60.0
const SEEDS := 5
const DISABLED_HULL := 0.15
## Ring tables of main before B1 for ring >= 3 (E8).
const RING3_4: Array[String] = ["corvette", "frigate"]
const RING5_UP: Array[String] = ["frigate", "cruiser"]

var _failed := 0
var _only := PackedStringArray()
var _holder: Node3D
var _ref_cap := 0.0
var _ref_scale := 1.0
var _main: Main


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name, "  ", reason)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _want(id: String) -> bool:
	return _only.is_empty() or _only.has(id)


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _fresh(seed_n: int) -> void:
	if _holder != null:
		_holder.queue_free()
		await physics_frame
		await physics_frame
	Rand.seed_all(seed_n)
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	var c := Combat.new()
	_holder.add_child(c)


## A ship dressed exactly as `Main._spawn_ship` does (setup_ship, MountSystem, PropRenderer, Combat.dress): the reference
## for the shield capacity and scale a new game's starter gets.
func _measure_main_dressed() -> void:
	await _fresh(1)
	var s := Ship.new()
	_holder.add_child(s)
	s.global_transform = Transform3D(Basis.IDENTITY, Vector3(9000, 0, 0))
	s.setup_ship(Blueprints.player(), 0)
	MountSystem.attach(s)
	PropRenderer.attach(s)
	Combat.dress(s)
	_ref_cap = s.shield.capacity if s.shield != null else 0.0
	_ref_scale = s.shield_scale
	print("REF main-dressed starter: shield capacity %.1f, shield_scale %.2f, toughness %.2f, dmg_scale %.2f" % [_ref_cap, _ref_scale, s.toughness, s.dmg_scale])


func _spawn_player(pos: Vector3, shield_mult := 1.0) -> Ship:
	var p := Fleet.spawn(_holder, Blueprints.player(), 0, "player", Transform3D(Basis.IDENTITY, pos))
	p.toughness = 1.0
	p.dmg_scale = 1.0
	p.shield_scale = _ref_scale * shield_mult
	if p.shield != null:
		p.shield.rescan()
	p.mode = Ship.Mode.COMBAT
	p.reset_physics_interpolation()
	return p


func _pirate(cls: String, seed_n: int, pos: Vector3, p: Ship, level: int) -> PirateAI:
	var e := Fleet.spawn(_holder, Fleet.blueprint(cls, "pirates", seed_n), 1, "pirates", Transform3D(Basis(Vector3.UP, PI), pos))
	e.reset_physics_interpolation()
	var ai := PirateAI.new()
	_holder.add_child(ai)
	ai.ship = e
	ai.player = p
	ai.home = e.global_position
	ai.level = level
	ai.aggressive = true
	return ai


func _shield_frac(p: Ship) -> float:
	return p.shield.fraction() if p.shield != null else 0.0


## One duel. o: cls, cls2 (""), level, mode (passive | human | flee), cap, seed, shield_mult.
## Result: res (won | disabled | timeout), t, hull, pirate_hull, dist, cap0 (shield capacity at t=0), shield_min, broke.
func _fight(o: Dictionary) -> Dictionary:
	var seed_n := o["seed"] as int
	await _fresh(seed_n)
	var p := _spawn_player(Vector3.ZERO, o.get("shield_mult", 1.0) as float)
	var cap0 := p.shield.capacity if p.shield != null else 0.0
	var ais: Array[PirateAI] = [_pirate(o["cls"] as String, seed_n, Vector3(0, 0, -250), p, o["level"] as int)]
	if (o.get("cls2", "") as String) != "":
		ais.append(_pirate(o["cls2"] as String, 10 + seed_n, Vector3(60, 0, -280), p, o["level"] as int))
	var e: Ship = ais[0].ship
	await physics_frame
	var mode := o["mode"] as String
	var cap := o["cap"] as float
	var t := 0.0
	var res := "timeout"
	var err := Vector3.ZERO
	var err_t := 0.0
	var rng := RandomNumberGenerator.new()
	rng.seed = 77 + seed_n - 1
	var shield_min := 1.0
	var broke := false
	while t < cap:
		if not p.alive or p.hull_fraction() <= DISABLED_HULL:
			res = "disabled"
			break
		var tgt: Ship = null
		for ai in ais:
			if is_instance_valid(ai.ship) and ai.ship.alive:
				tgt = ai.ship
				break
		if tgt == null:
			res = "won"
			break
		var to := tgt.com_world() - p.global_position
		match mode:
			"human":
				err_t -= DT
				if err_t <= 0.0:
					err_t = 0.7
					err = Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)).normalized() * tan(deg_to_rad(rng.randf_range(0.0, 3.5)))
				var d := (to.normalized() + err).normalized()
				p.cmd_target = Basis.looking_at(d, Vector3.UP)
				p.cmd_has_target = true
				p.aim_point = p.global_position + d * to.length()
				p.soft_target = tgt
				p.cmd_fire = (-p.global_transform.basis.z).angle_to(to) < deg_to_rad(8.0)
				p.cmd_fire_secondary = p.cmd_fire
			"flee":
				p.cmd_target = Basis.looking_at(-to.normalized(), Vector3.UP)
				p.cmd_has_target = true
				p.cmd_thrust = Vector3(0, 0, 1)
				p.cmd_boost = true
			_:
				pass
		await physics_frame
		t += DT
		var f := _shield_frac(p)
		shield_min = minf(shield_min, f)
		if f <= 0.001:
			broke = true
	var dist := -1.0
	if is_instance_valid(e):
		dist = p.global_position.distance_to(e.global_position)
	return {"res": res, "t": t, "hull": p.hull_fraction(), "pirate_hull": e.hull_fraction() if is_instance_valid(e) else 0.0,
		"dist": dist, "cap0": cap0, "shield_min": shield_min, "broke": broke}


func _median(a: Array[float]) -> float:
	var b := a.duplicate()
	b.sort()
	return b[b.size() / 2] if b.size() % 2 == 1 else (b[b.size() / 2 - 1] + b[b.size() / 2]) * 0.5


func _row(id: String, rs: Array[Dictionary]) -> String:
	var parts := PackedStringArray()
	for r in rs:
		parts.append("%s %.1fs hull %.2f ph %.2f sh_min %.2f%s" % [r["res"], r["t"], r["hull"], r["pirate_hull"], r["shield_min"], " BROKE" if r["broke"] else ""])
	return "ROW %s: %s" % [id, " | ".join(parts)]


func _series(o: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for k in SEEDS:
		var oo := o.duplicate()
		oo["seed"] = k + 1
		out.append(await _fight(oo))
	return out


func _count(rs: Array[Dictionary], pred: Callable) -> int:
	var n := 0
	for r in rs:
		if pred.call(r) as bool:
			n += 1
	return n


func _run() -> void:
	await process_frame
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			_only = a.substr(7).split(",")
	InputSetup.install()
	VoxelBody.async_meshing = false
	Fleet.warm_up()
	var t_all := Time.get_ticks_msec()
	await _measure_main_dressed()
	_check("E0 a main-dressed starter has a shield", _ref_cap > 0.0, "capacity %.1f" % _ref_cap)

	if _want("E1"):
		var rs := await _series({"cls": "fighter", "level": 1, "mode": "passive", "cap": 60.0})
		print(_row("E1 passive vs fighter L1 (60 s)", rs))
		_check("E1 passive vs ring-1 fighter: not disabled before 60 s (5 of 5)", _count(rs, func(r: Dictionary) -> bool: return r["res"] != "disabled") == SEEDS)
	if _want("E2"):
		var rs := await _series({"cls": "corvette", "level": 2, "mode": "passive", "cap": 90.0})
		print(_row("E2 passive vs corvette L2 (90 s)", rs))
		var ts: Array[float] = []
		for r in rs:
			ts.append(r["t"] as float if r["res"] == "disabled" else 999.0)
		var m := _median(ts)
		_check("E2 passive vs corvette L2: disabled in 35..90 s (median)", m >= 35.0 and m <= 90.0, "median %.1f" % m)
	if _want("E3"):
		var rs := await _series({"cls": "fighter", "level": 1, "mode": "human", "cap": 75.0})
		print(_row("E3 human vs fighter L1", rs))
		var n := _count(rs, func(r: Dictionary) -> bool: return r["res"] == "won" and (r["hull"] as float) >= 0.8)
		_check("E3 human vs fighter L1: wins with hull >= 0.8 in >= 4 of 5", n >= 4, "%d of 5" % n)
	if _want("E4"):
		var rs := await _series({"cls": "corvette", "level": 2, "mode": "human", "cap": 75.0})
		print(_row("E4 human vs corvette L2", rs))
		var n := _count(rs, func(r: Dictionary) -> bool: return r["res"] != "disabled")
		_check("E4 human vs corvette L2: wins or survives 75 s in >= 3 of 5", n >= 3, "%d of 5" % n)
		var cap_ok := _count(rs, func(r: Dictionary) -> bool: return (r["cap0"] as float) > 0.0 and absf((r["cap0"] as float) - _ref_cap) < 0.01)
		_check("E4s shield capacity at t=0 > 0 and equal to the Main-dressed value (5 of 5)", cap_ok == SEEDS, "ref %.1f, runs %s" % [_ref_cap, str(rs.map(func(r: Dictionary) -> float: return r["cap0"] as float))])
		var absorbed := _count(rs, func(r: Dictionary) -> bool: return (r["shield_min"] as float) < 0.999)
		_check("E4s the shield absorbs damage during the fight (5 of 5)", absorbed == SEEDS, "%d of 5" % absorbed)
		var mins: Array[float] = []
		for r in rs:
			mins.append(r["shield_min"] as float)
		print("E4s shield minimum fraction per run %s, broke in %d of 5" % [str(mins), _count(rs, func(r: Dictionary) -> bool: return r["broke"] as bool)])
		var half := await _series({"cls": "corvette", "level": 2, "mode": "human", "cap": 75.0, "shield_mult": 0.5})
		print(_row("E4s (report only) shield_scale x0.5", half))
		print("E4s half capacity at t=0: ", str(half.map(func(r: Dictionary) -> float: return r["cap0"] as float)), " (ref %.1f)" % _ref_cap)
	if _want("E5"):
		var rs := await _series({"cls": "corvette", "cls2": "fighter", "level": 2, "mode": "human", "cap": 75.0})
		print(_row("E5 human vs corvette+fighter L2", rs))
		var n := _count(rs, func(r: Dictionary) -> bool: return r["res"] == "disabled" or (r["hull"] as float) < 0.7)
		_check("E5 corvette + wingman: player disabled or below 0.7 hull in >= 3 of 5", n >= 3, "%d of 5" % n)
	if _want("E5b"):
		var rs := await _series({"cls": "frigate", "level": 3, "mode": "human", "cap": 120.0})
		print(_row("E5b human vs frigate L3 (120 s)", rs))
		# The measure of E5: one lucky hit on the core (seed 1 used to end at 0.67 hull) decides nothing.
		var n := _count(rs, func(r: Dictionary) -> bool: return r["res"] == "disabled" or (r["hull"] as float) < 0.7)
		_check("E5b frigate L3: player disabled or below 0.7 hull in >= 3 of 5", n >= 3, "%d of 5" % n)
	if _want("E6"):
		var rs := await _series({"cls": "corvette", "level": 2, "mode": "flee", "cap": 60.0})
		var parts := PackedStringArray()
		for r in rs:
			parts.append("%s hull %.2f dist %.0f" % [r["res"], r["hull"], r["dist"]])
		print("ROW E6 flee vs corvette L2 (60 s): ", " | ".join(parts))
		var n := _count(rs, func(r: Dictionary) -> bool: return r["res"] == "timeout" and (r["hull"] as float) >= 0.5 and (r["dist"] as float) > 1500.0)
		_check("E6 flee from a corvette L2: alive at 60 s, hull >= 0.5, > 1500 m away (5 of 5)", n == SEEDS, "%d of 5" % n)
	if _want("E7a") or _want("E7b"):
		await _test_grace_turrets()
	if _want("E7c"):
		await _test_arrival()
	if _want("E8"):
		_test_ring_tables()
	print("elapsed %.0f s" % (float(Time.get_ticks_msec() - t_all) / 1000.0))
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- E7a / E7b -------------------------------------------------------------------------------------------------

## A pirate corvette 250 m from a stationary starter (inside turret range 350 m and pirate_detect 300 m).
## mode: "control" (no grace), "grace", "provoke" (grace, the player hits the corvette at 2.0 s).
func _grace_run(mode: String) -> Dictionary:
	await _fresh(1)
	var p := _spawn_player(Vector3.ZERO)
	var ai := _pirate("corvette", 1, Vector3(0, 0, -250), p, 2)
	var e := ai.ship
	var prior := e.turret_mode
	if mode != "control":
		ai.start_grace(8.0)
	var start_hull := p.hull_fraction()
	var first_dmg := -1.0
	var first_hull := -1.0
	var hit_by_pirate_in_grace := false
	var dmg_in_grace := false
	var defend_ok := true
	var restored_ok := false
	var attack_t := -1.0
	var dmg_after := -1.0
	var prov_t := 2.0
	var prov := {}
	var t := 0.0
	var cap := 8.0 if mode == "control" else 18.0
	await physics_frame
	var ts := e.get_node_or_null("TurretSystem") as TurretSystem
	while t < cap:
		await physics_frame
		t += DT
		var hurt := _shield_frac(p) < 0.9999 or p.hull_fraction() < start_hull - 1e-4
		if hurt and first_dmg < 0.0:
			first_dmg = t
		if p.hull_fraction() < start_hull - 1e-4 and first_hull < 0.0:
			first_hull = t
		if mode == "control" and first_dmg >= 0.0:
			break
		if t < 8.0 and mode == "grace":
			if hurt:
				dmg_in_grace = true
			if p.last_hit_by != null and p.last_hit_by == e:
				hit_by_pirate_in_grace = true
		if mode == "grace" and t < 7.9 and (e.turret_mode != TurretSystem.Mode.DEFEND or (ts != null and ts.mode != TurretSystem.Mode.DEFEND)):
			defend_ok = false
		if mode == "provoke" and t < prov_t and hurt:
			dmg_in_grace = true
		if mode == "provoke" and t >= prov_t and prov.is_empty():
			e.damage_sphere(e.com_world(), 3.0, 12.0, 1.0, 1.0, p)
			prov = {"t": t, "last_hit_by_player": e.last_hit_by == p, "alive": e.alive}
			await physics_frame
			t += DT
			prov["grace_s"] = ai.player_grace_s
			prov["mode_restored"] = e.turret_mode == prior
			prov["state"] = ai.state
			prov["on_player"] = ai.current == p
			prov_t = t
			continue
		if mode == "grace" and t >= 8.0 and attack_t < 0.0 and ai.state == PirateAI.State.ATTACK and ai.current == p:
			attack_t = t - 8.0
		if mode == "provoke" and not prov.is_empty() and attack_t < 0.0 and ai.state == PirateAI.State.ATTACK and ai.current == p:
			attack_t = t - prov_t
		if mode == "grace" and t >= 8.2 and not restored_ok and e.turret_mode == prior and ai.player_grace_s == 0.0:
			restored_ok = true
		if mode == "grace" and t >= 8.0 and dmg_after < 0.0 and hurt:
			dmg_after = t - 8.0
		if mode == "provoke" and not prov.is_empty() and dmg_after < 0.0 and hurt and t > prov_t:
			dmg_after = t - prov_t
		if not p.alive or not e.alive:
			break
	return {"first_dmg": first_dmg, "first_hull": first_hull, "hit_by_pirate": hit_by_pirate_in_grace, "dmg_in_grace": dmg_in_grace,
		"defend_ok": defend_ok, "restored": restored_ok, "attack_t": attack_t, "dmg_after": dmg_after, "prov": prov, "t": t,
		"shield": _shield_frac(p), "hull": p.hull_fraction()}


func _test_grace_turrets() -> void:
	var c := await _grace_run("control")
	print("ROW E7a control (no grace): first damage (shield or hull) at %.2f s, first hull loss at %.2f s (-1 = none in 8 s)" % [c["first_dmg"], c["first_hull"]])
	var control_ok := (c["first_dmg"] as float) >= 0.0 and (c["first_dmg"] as float) < 8.0
	_check("E7a control valid: the pirate hurts the player before 8.0 s without grace", control_ok, "E7a control invalid" if not control_ok else "first damage %.2f s" % c["first_dmg"])
	if _want("E7a"):
		var g := await _grace_run("grace")
		print("ROW E7a grace: dmg_in_grace=%s hit_by_pirate=%s defend_ok=%s restored=%s attack %.2f s after grace, first damage after grace %.2f s, shield %.2f hull %.2f" % [
			g["dmg_in_grace"], g["hit_by_pirate"], g["defend_ok"], g["restored"], g["attack_t"], g["dmg_after"], g["shield"], g["hull"]])
		_check("E7a grace: no damage and no pirate hit on the player during 0..8 s", not (g["dmg_in_grace"] as bool) and not (g["hit_by_pirate"] as bool))
		_check("E7a grace: the corvette's turrets are on DEFEND during grace", g["defend_ok"] as bool)
		_check("E7a grace: turret_mode restored after grace", g["restored"] as bool)
		_check("E7a grace: ATTACK on the player within 4 s after grace", (g["attack_t"] as float) >= 0.0 and (g["attack_t"] as float) <= 4.0, "%.2f" % g["attack_t"])
		_check("E7a grace: the player is hurt within 10 s after grace (shield or hull)", (g["dmg_after"] as float) >= 0.0, "%.2f" % g["dmg_after"])
	if _want("E7b"):
		var b := await _grace_run("provoke")
		var pv := b["prov"] as Dictionary
		print("ROW E7b provocation at 2 s: %s attack %.2f s after, player hurt %.2f s after (shield %.2f hull %.2f)" % [str(pv), b["attack_t"], b["dmg_after"], b["shield"], b["hull"]])
		_check("E7b the hit registered (last_hit_by == player, corvette alive)", pv.get("last_hit_by_player", false) as bool and pv.get("alive", false) as bool)
		_check("E7b grace ends at once and turret_mode is restored", pv.get("grace_s", 1.0) as float == 0.0 and pv.get("mode_restored", false) as bool)
		_check("E7b ATTACK on the player within 4 s of the provocation", (b["attack_t"] as float) >= 0.0 and (b["attack_t"] as float) <= 4.0, "%.2f" % b["attack_t"])
		_check("E7b the player is hurt within 4 s of the provocation", (b["dmg_after"] as float) >= 0.0 and (b["dmg_after"] as float) <= 4.0, "%.2f" % b["dmg_after"])
		_check("E7b no damage on the player before the provocation", not (b["dmg_in_grace"] as bool))


# --- E7c -------------------------------------------------------------------------------------------------------

func _boot_main() -> void:
	if _main != null:
		_main.queue_free()
		await process_frame
		await process_frame
	StartScreen.shown = true
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	await physics_frame
	await physics_frame


func _plan(info: SystemInfo) -> SystemSpace:
	var sp := SystemSpace.new()
	sp.main = _main
	sp.plan_build(SystemContent.describe(info, _main.state.galaxy))
	return sp


func _ambush_has_turreted(sp: SystemSpace) -> bool:
	for it in sp._items:
		if (it["kind"] as String) == "ship" and (it["role"] as String) == "ambush" and (it["class"] as String) in ["corvette", "frigate", "cruiser", "capital"]:
			return true
	return false


func _finish(sp: SystemSpace) -> void:
	while not sp.step(INF, true):
		pass


## Builds `info`, enters it the way `JumpController` does (player at the gate's exit_transform, `gate_exit_speed` towards
## the system) and flies without input for `secs`. Returns first damage time and the notify count.
func _arrival_run(info: SystemInfo, gate_id: String, grace: bool, secs: float) -> Dictionary:
	var m := _main
	var sp := _plan(info)
	_finish(sp)
	var p := m.player
	p.reparent(m, true)
	if m.home_root.get_parent() == m:
		m.detach_home()
	m.clear_transients()
	m.system = sp
	m.add_child(sp)
	var xf := Transform3D()
	for g in sp.gates():
		if g.gate_id == gate_id:
			xf = g.exit_transform()
	p.reparent(sp, true)
	p.global_transform = xf
	p.linear_velocity = -xf.basis.z * Tuning.g().gate_exit_speed
	p.angular_velocity = Vector3.ZERO
	p.reset_physics_interpolation()
	for ai in sp._ais:
		ai.player = p
	var warns: Array[int] = [0]
	var cb := func(text: String, _lvl: int, _act: String) -> void:
		if text == "Pirate ambush ahead":
			warns[0] += 1
	m.events.notify.connect(cb)
	if grace:
		sp.start_arrival_grace(8.0, gate_id)
	var start_hull := p.hull_fraction()
	var t := 0.0
	var first := -1.0
	var min_d := INF
	while t < secs:
		await physics_frame
		t += DT
		for s in sp.pirates():
			if is_instance_valid(s):
				min_d = minf(min_d, s.global_position.distance_to(p.global_position))
		if first < 0.0 and (_shield_frac(p) < 0.9999 or p.hull_fraction() < start_hull - 1e-4):
			first = t
			if not grace:
				break
	var classes: Array[String] = []
	for s in sp.pirates_by_role("ambush"):
		classes.append(s.class_id)
	var out := {"first": first, "warns": warns[0], "space": sp, "min_dist": min_d, "ambush": classes, "t": t}
	m.events.notify.disconnect(cb)
	return out


func _test_arrival() -> void:
	var t0 := Time.get_ticks_msec()
	await _boot_main()
	var cap_main := _main.player.shield.capacity if _main.player.shield != null else -1.0
	_check("E7c the booted Main starter has a shield (Main._spawn_ship -> _dress -> Combat.dress)", cap_main > 0.0 and absf(cap_main - _ref_cap) < 0.01,
		"capacity %.1f, reference %.1f" % [cap_main, _ref_cap])
	var gal := _main.state.galaxy
	var pick: SystemInfo = null
	for ring: int in [2, 3]:
		for s in gal.systems:
			if s.ring != ring or s.type == SystemInfo.Type.HOME:
				continue
			var dd := SystemContent.describe(s, gal)
			if (dd.pirates["gate_ambush"] as int) <= 0:
				continue
			var sp := _plan(s)
			var ok := _ambush_has_turreted(sp)
			sp.abort()
			sp.free()
			if ok:
				pick = s
				break
		if pick != null:
			break
	_check("E7c a system with a turreted ambush exists", pick != null)
	if pick == null:
		return
	var d := SystemContent.describe(pick, gal)
	var gate_id := d.pirates["ambush_gate"] as String
	var other := ""
	for e in d.gates:
		if (e["id"] as String) != gate_id:
			other = e["id"] as String
	print("E7c system %d ring %d type %d, ambush gate %s, %d ambush ships" % [pick.id, pick.ring, pick.type, gate_id, d.pirates["gate_ambush"] as int])
	var g := await _arrival_run(pick, gate_id, true, 8.0)
	var gsp := g["space"] as SystemSpace
	print("ROW E7c grace: first hit %.2f s (-1 = none), ambush classes %s, closest pirate %.0f m, warnings %d" % [g["first"], str(g["ambush"]), g["min_dist"], g["warns"]])
	_check("E7c grace: no damage on the player during 0..8 s", (g["first"] as float) < 0.0, "first %.2f" % (g["first"] as float))
	_check("E7c the warning is emitted exactly once", (g["warns"] as int) == 1, str(g["warns"]))
	var warns2: Array[int] = [0]
	var cb2 := func(text: String, _l: int, _a: String) -> void:
		if text == "Pirate ambush ahead":
			warns2[0] += 1
	_main.events.notify.connect(cb2)
	gsp.start_arrival_grace(8.0, other if other != "" else "no-such-gate")
	gsp.start_arrival_grace(8.0, "")
	_main.events.notify.disconnect(cb2)
	_check("E7c a call with a non-ambush gate id and a drive arrival emit nothing", warns2[0] == 0, str(warns2[0]))
	# control: a fresh build of the same system, no grace
	await _boot_main()
	var c := await _arrival_run(pick, gate_id, false, 75.0)
	print("ROW E7c control (no grace): first hit at %.2f s (-1 = none in 75 s), ambush classes %s, closest pirate %.0f m" % [c["first"], str(c["ambush"]), c["min_dist"]])
	# a pirate spawned by a later build step gets the remaining grace
	await _boot_main()
	var sp3 := _plan(pick)
	sp3.step(0.0, true)
	var before := sp3.pirates().size()
	sp3.start_arrival_grace(8.0, gate_id)
	_finish(sp3)
	var late := 0
	var late_ok := true
	for i in sp3._ais.size():
		if i >= before:
			late += 1
			if not (sp3._ais[i].player_grace_s > 0.0):
				late_ok = false
	_check("E7c pirates spawned by a later step get the remaining grace", late > 0 and late_ok, "%d late pirates (%d before the call)" % [late, before])
	print("E7c elapsed %.0f s" % (float(Time.get_ticks_msec() - t0) / 1000.0))


# --- E8 --------------------------------------------------------------------------------------------------------

func _test_ring_tables() -> void:
	var facs := Factions.all()
	var r1_ok := true
	var r1_amb_ok := true
	var r2_corvette := false
	var r2_ok := true
	var hi_ok := true
	var n1 := 0
	var n2 := 0
	var n_hi := 0
	var detail := ""
	for seed_n: int in [1, 2, 3]:
		var g := Galaxy.generate(seed_n, facs)
		for s in g.systems:
			if s.type == SystemInfo.Type.HOME:
				continue
			var d := SystemContent.describe(s, g)
			var cls := d.pirates["classes"] as PackedStringArray
			var amb := d.pirates["gate_ambush"] as int
			if s.ring == 1:
				n1 += 1
				if cls != PackedStringArray(["fighter"]):
					r1_ok = false
					detail = "ring 1 classes %s" % str(cls)
				if amb > 1:
					r1_amb_ok = false
			elif s.ring == 2:
				n2 += 1
				if cls.has("corvette"):
					r2_corvette = true
				if cls != PackedStringArray(["fighter", "fighter", "corvette"]) or amb > 2:
					r2_ok = false
			else:
				n_hi += 1
				var want := RING5_UP if s.ring >= 5 else RING3_4
				if cls != PackedStringArray(want):
					hi_ok = false
					detail = "ring %d classes %s" % [s.ring, str(cls)]
	print("E8 systems checked (seeds 1-3): ring 1 %d, ring 2 %d, ring >= 3 %d" % [n1, n2, n_hi])
	_check("E8 ring 1 pirate classes == [fighter]", r1_ok and n1 > 0, detail)
	_check("E8 ring 1 gate_ambush <= 1", r1_amb_ok)
	_check("E8 ring 2 holds a corvette and fighter/fighter/corvette weights", r2_corvette and r2_ok)
	_check("E8 ring >= 3 unchanged (corvette+frigate, ring 5+ frigate+cruiser)", hi_ok and n_hi > 0, detail)
