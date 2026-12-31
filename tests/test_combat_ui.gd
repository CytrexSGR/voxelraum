extends SceneTree
## Combat 2 UI (docs/plan-combat-2.md, K6): shield bar, weapon group lines, soft target and lock inputs,
## hit marker colour per layer, one-time hints, incoming missile warning, build panel stats lines,
## station defense line, English-only strings.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_combat_ui.gd

var _failed := 0
var _holder: Node3D


## ShieldSystem with settable numbers (the real one is K3's).
class FakeShield extends ShieldSystem:
	var frac := 0.0
	var left := 0.0

	func fraction() -> float:
		return frac

	func is_up() -> bool:
		return state == ShieldSystem.State.UP

	func down_left() -> float:
		return left


## ShipWeapons with settable group data and lock (the real one is K4's).
class FakeWeapons extends ShipWeapons:
	var data: Array[Dictionary] = []
	var lock := 0.0
	var ready_lock := false

	func groups() -> Array[Dictionary]:
		return data

	func lock_progress() -> float:
		return lock

	func lock_ready(_t: VoxelBody) -> bool:
		return ready_lock


## Combat with settable incoming missiles.
class FakeCombat extends Combat:
	var inbound: Array[Vector3] = []

	func missiles_targeting(_b: VoxelBody) -> int:
		return inbound.size()

	func hostile_missiles(_team: int, _origin: Vector3, _range_m: float) -> PackedInt32Array:
		var out := PackedInt32Array()
		for i in inbound.size():
			out.append(i)
		return out

	func missile_pos(id: int) -> Vector3:
		return inbound[id]


## Hud that records the line box of each text instead of drawing it.
class LogHud extends Hud:
	var boxes: Array[Dictionary] = []

	func _text(pos: Vector2, s: String, _col: Color, fsize := Hud.FONT_SIZE, _align := HORIZONTAL_ALIGNMENT_LEFT, _width := -1.0) -> void:
		var f := ThemeDB.fallback_font
		boxes.append({"s": s, "top": pos.y - f.get_ascent(fsize), "bottom": pos.y + f.get_descent(fsize)})


## BuildPanel that records its text instead of drawing it.
class LogPanel extends BuildPanel:
	var log: Array[String] = []

	func _text(_pos: Vector2, s: String, _col: Color, _fsize := 17, _align := HORIZONTAL_ALIGNMENT_LEFT, _width := -1.0) -> void:
		log.append(s)


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_test_shield_info()
	_test_group_rows()
	await _test_hit_marker()
	await _test_kill_confirm()
	await _test_hints()
	await _test_incoming()
	_test_missile_band()
	await _test_build_panel()
	_test_station_panel()
	_test_english()
	_holder.queue_free()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## A ship built from a hull bar with `extra` cells set to the given blocks: [[x, id], ...] at y=1, z=1.
func _ship(extra: Array, team := 0) -> Ship:
	var g := VoxelGrid.new(24, 3, 3)
	for z in 3:
		for y in 3:
			for x in 24:
				g.set_at(x, y, z, Blocks.HULL)
	for e: Array in extra:
		g.set_at(e[0] as int, 1, 1, e[1] as int)
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(12, 1, 1)}, team)
	return s


func _hud_for(s: Ship) -> Hud:
	var h := Hud.new()
	h.ship = s
	root.add_child(h)
	return h


# --- shield bar --------------------------------------------------------------------------------

func _test_shield_info() -> void:
	_check("shield bar: hidden without a generator", not (Hud.shield_info(null, false)["visible"] as bool)
		and not (Hud.shield_info(ShieldSystem.new(), false)["visible"] as bool))
	var sh := FakeShield.new()
	sh.state = ShieldSystem.State.UP
	sh.capacity = 2000.0
	sh.frac = 0.74
	var i := Hud.shield_info(sh, false)
	_check("shield bar: appears with a generator, 'Shield  74 %'", (i["visible"] as bool) and (i["text"] as String) == "Shield  74 %"
		and is_equal_approx(i["frac"] as float, 0.74) and not (i["down"] as bool) and (i["col"] as Color) == Hud.COL_SHIELD, str(i))
	_check("shield bar: no flicker while steady, flicker while recharging", not (i["flicker"] as bool) and (Hud.shield_info(sh, true)["flicker"] as bool))
	sh.frac = 1.0
	_check("shield bar: full bar does not flicker", not (Hud.shield_info(sh, true)["flicker"] as bool))
	sh.state = ShieldSystem.State.DOWN
	sh.left = 5.2
	i = Hud.shield_info(sh, false)
	_check("shield bar: DOWN shows 'Shield down  6 s' in amber", (i["down"] as bool) and (i["text"] as String) == "Shield down  6 s"
		and (i["col"] as Color) == Hud.COL_SHIELD_DOWN and (i["flicker"] as bool), str(i))
	sh.free()


# --- weapon groups -----------------------------------------------------------------------------

func _test_group_rows() -> void:
	var s := _ship([[2, Blocks.LASER_M], [3, Blocks.LASER_M], [4, Blocks.CANNON_S], [5, Blocks.CANNON_S],
		[6, Blocks.MISSILE_S], [7, Blocks.MISSILE_S], [8, Blocks.MISSILE_S], [9, Blocks.MISSILE_S],
		[10, Blocks.TURRET], [11, Blocks.TURRET], [12, Blocks.CANNON_M], [13, Blocks.FLAK_M],
		[14, Blocks.PD_S], [15, Blocks.PD_S]])
	var mix := Hud.weapon_mix(s)
	var gm := mix["mix"] as Dictionary
	_check("weapon mix: G1 Laser 2 Cannon 2, G2 Missile 4", (gm[1] as String) == "Laser 2  Cannon 2" and (gm[2] as String) == "Missile 4", str(mix))
	_check("weapon mix: 3 turrets, 3 point defence, kinetic guns fitted", (mix["turrets"] as int) == 3 and (mix["pd"] as int) == 3 and (mix["kinetic"] as bool), str(mix))
	# Derived from the blocks (ShipWeapons stub: no group data).
	var rows := Hud.group_rows(mix, [] as Array[Dictionary], 0, false, 0.0, false)
	var texts: Array[String] = []
	for r in rows:
		texts.append(r["text"] as String)
	_check("group lines: guns list the fitted weapons", texts.has("LMB  Guns  Laser 2  Cannon 2"), str(texts))
	_check("group lines: launchers, turrets with mode and count, PD", texts.has("RMB  Missiles 4  ready") and texts.has("Z  Turrets AUTO (3)") and texts.has("PD 3"), str(texts))
	# A ship that carries only point defence still has the mode switch (Z governs every auto weapon).
	var pd_only := _ship([[2, Blocks.LASER_M], [14, Blocks.PD_S], [15, Blocks.PD_S]])
	var pd_texts := _texts(Hud.group_rows(Hud.weapon_mix(pd_only), [] as Array[Dictionary], 0, false, 0.0, false))
	_check("group lines: a PD-only ship shows the Z line", pd_texts.has("Z  Auto weapons AUTO") and pd_texts.has("PD 2") and not pd_texts.has("Z  Turrets AUTO (2)"), str(pd_texts))
	var unarmed := _ship([[2, Blocks.LASER_M]])
	_check("group lines: no auto weapon, no Z line", not _texts(Hud.group_rows(Hud.weapon_mix(unarmed), [] as Array[Dictionary], 0, false, 0.0, false)).has("Z  Turrets AUTO (0)"))
	# Hostile ships are only "pirates" when they are: a hostile ship of another faction keeps its faction.
	var raider := _ship([[2, Blocks.LASER_M]])
	raider.team = 1
	raider.faction_id = "cranefolk"
	var corsair := _ship([[2, Blocks.LASER_M]])
	corsair.team = 1
	corsair.faction_id = "pirates"
	_check("pirate label: only the pirates faction (or a hostile ship without one)", Hud.is_pirate_ship(corsair) and not Hud.is_pirate_ship(raider)
		and not Hud.is_pirate_ship(null))
	pd_only.free()
	unarmed.free()
	raider.free()
	corsair.free()
	# With ShipWeapons data: reload, locking, LOCK, hold in mining mode.
	var g2: Array[Dictionary] = [{"group": 1, "name": "Guns", "count": 4, "ready": 4, "reload_left": 0.0},
		{"group": 2, "name": "Missiles", "count": 4, "ready": 0, "reload_left": 2.4}]
	texts = _texts(Hud.group_rows(mix, g2, 1, false, 0.0, false))
	_check("group lines: reload counts seconds up, DEFEND shows", texts.has("RMB  Missiles 4  reload 3 s") and texts.has("Z  Turrets DEFEND (3)"), str(texts))
	g2[1]["ready"] = 4
	texts = _texts(Hud.group_rows(mix, g2, 2, false, 0.5, false))
	_check("group lines: locking percent, HOLD", texts.has("RMB  Missiles 4  locking 50 %") and texts.has("Z  Turrets HOLD (3)"), str(texts))
	var rows2 := Hud.group_rows(mix, g2, 0, false, 1.0, true)
	_check("group lines: LOCK in the lock colour", (rows2[1]["text"] as String) == "RMB  Missiles 4  LOCK" and (rows2[1]["col"] as Color) == Hud.COL_LOCK, str(rows2))
	texts = _texts(Hud.group_rows(mix, g2, 0, true, 0.0, false))
	_check("group lines: mining mode holds launchers and says so", texts.has("RMB  Missiles 4  hold") and (texts[0] as String).ends_with("(mining beam only)"), str(texts))
	var bare := _ship([])
	_check("group lines: a ship without weapons has none", Hud.group_rows(Hud.weapon_mix(bare), [] as Array[Dictionary], 0, false, 0.0, false).is_empty())
	# Cost of the block count on a big ship (why the HUD caches it).
	var big := VoxelGrid.new(60, 40, 60)
	for z in 60:
		for y in 40:
			for x in 60:
				big.set_at(x, y, z, Blocks.HULL)
	var bb := VoxelBody.new()
	bb.setup(big, 0.5, false)
	_holder.add_child(bb)
	var t0 := Time.get_ticks_usec()
	for _i in 20:
		Hud.weapon_mix(bb)
	print("BUDGET weapon_mix on 144 000 cells: %.2f ms per call (HUD runs it 3 times a second)" % (float(Time.get_ticks_usec() - t0) / 20000.0))
	bb.queue_free()
	s.queue_free()
	bare.queue_free()


func _texts(rows: Array[Dictionary]) -> Array[String]:
	var out: Array[String] = []
	for r in rows:
		out.append(r["text"] as String)
	return out


# --- hit marker colour -------------------------------------------------------------------------

func _test_hit_marker() -> void:
	var cols: Array[Color] = [Hud.layer_colour(Damage.Layer.SHIELD), Hud.layer_colour(Damage.Layer.ARMOR), Hud.layer_colour(Damage.Layer.HULL)]
	_check("layer colours: shield cyan, armour pale grey, hull orange, all different",
		cols[0] == Hud.COL_SHIELD and cols[1] == Hud.COL_ARMOR_HIT and cols[2] == Hud.COL_HULL_HIT
		and cols[0] != cols[1] and cols[1] != cols[2] and cols[0] != cols[2])
	var me := _ship([], 0)
	var foe := _ship([], 1)
	var friend := _ship([], 0)
	var hud := _hud_for(me)
	var cb := Combat.new()
	root.add_child(cb)
	hud.combat = cb
	await process_frame
	_check("hit marker: no layer before any hit", hud.hit_layer() == -1 and hud.hit_marker_colour() == Color(1.0, 0.95, 0.8))
	for layer: int in [Damage.Layer.SHIELD, Damage.Layer.ARMOR, Damage.Layer.HULL]:
		cb.hit_landed.emit(me, foe, layer, 10.0, Vector3.ZERO)
		_check("hit marker: colour follows layer %d" % layer, hud.hit_layer() == layer and hud.hit_marker_colour() == Hud.layer_colour(layer))
	hud._hit_t = 0.0
	hud._update_marker(0.016)
	_check("hit marker: the layer clears with the marker", hud.hit_layer() == -1)
	cb.hit_landed.emit(me, friend, Damage.Layer.HULL, 10.0, Vector3.ZERO)
	cb.hit_landed.emit(foe, me, Damage.Layer.HULL, 10.0, Vector3.ZERO)
	cb.hit_landed.emit(me, foe, Damage.Layer.ROCK, 10.0, Vector3.ZERO)
	_check("hit marker: friends, hits on the player and rock hits do not set it", hud.hit_layer() == -1)
	cb.queue_free()
	hud.free()
	me.queue_free()
	foe.queue_free()
	friend.queue_free()
	await process_frame


# --- kill confirmation -------------------------------------------------------------------------

## True when the HUD shows a kill that happened after `since` (HUD time).
func _confirmed(hud: Hud, since: float) -> bool:
	return hud._kill_t > 0.0 and hud._pirate_done_at >= since


func _test_kill_confirm() -> void:
	var me := _ship([], 0)
	var hud := _hud_for(me)
	await process_frame
	# Leaving home drops the reference, an escaping raider is freed: neither is a kill.
	var left := _ship([], 1)
	hud.pirate = left
	await process_frame
	hud.pirate = null
	await process_frame
	await process_frame
	_check("kill: none when the followed pirate is dropped", hud._kill_t == 0.0 and hud._pirate_done_at < 0.0,
		"kill_t %.2f done_at %.2f" % [hud._kill_t, hud._pirate_done_at])
	var fled := _ship([], 1)
	hud.pirate = fled
	await process_frame
	fled.queue_free()
	await process_frame
	await process_frame
	_check("kill: none when the followed pirate gets away", hud._kill_t == 0.0 and hud._pirate_done_at < 0.0,
		"kill_t %.2f done_at %.2f" % [hud._kill_t, hud._pirate_done_at])
	# Every real kill is confirmed, not only the first one of the scene.
	for i in 3:
		var foe := _ship([], 1)
		hud.pirate = foe
		await process_frame
		hud._update_marker(20.0)  # the marker of the kill before has run out
		var since := hud._t
		foe.destroy()
		await process_frame
		await process_frame
		_check("kill: pirate %d of one scene is confirmed" % (i + 1), _confirmed(hud, since),
			"kill_t %.2f done_at %.2f since %.2f" % [hud._kill_t, hud._pirate_done_at, since])
		foe.queue_free()
	# A raider of the wave that the HUD does not follow: its own death counts.
	var director := RaidDirector.new()
	_check("kill: the HUD listens to the raid director", hud.has_method("bind_raid"))
	if hud.has_method("bind_raid"):
		hud.call("bind_raid", director)
	var followed := _ship([], 1)
	var other := _ship([], 1)
	director.raider_spawned.emit(followed, null)
	director.raider_spawned.emit(other, null)
	hud.pirate = followed
	await process_frame
	hud._update_marker(20.0)
	var t0 := hud._t
	other.destroy()
	await process_frame
	await process_frame
	_check("kill: a raider the HUD does not follow is confirmed", _confirmed(hud, t0),
		"kill_t %.2f done_at %.2f since %.2f" % [hud._kill_t, hud._pirate_done_at, t0])
	director.free()
	hud.free()
	me.queue_free()
	followed.queue_free()
	other.queue_free()
	await process_frame


# --- hints -------------------------------------------------------------------------------------

## Texts waiting or on screen in the HUD's hint line, and how many ids it has taken so far.
func _hint_state(hud: Hud) -> Array:
	var texts: Array[String] = []
	if hud.hints.current_text() != "":
		texts.append(hud.hints.current_text())
	for q in hud.hints._queue:
		texts.append(q["text"] as String)
	return [texts, hud.hints._seen.size()]


func _test_hints() -> void:
	var me := _ship([], 0)
	var foe := _ship([], 1)
	var hud := _hud_for(me)
	var cb := Combat.new()
	root.add_child(cb)
	hud.combat = cb
	await process_frame
	hud.hints.clear()
	var fw := FakeWeapons.new()
	fw.ship = me
	me.weapons.queue_free()
	me.weapons = fw
	me.add_child(fw)
	var cannon := Weapons.get_def("cannon_s")
	var n0: int = _hint_state(hud)[1]
	# Kinetic round, then a shield hit: the matrix hint, once.
	cb.fired.emit(me, cannon, Vector3.ZERO, Vector3.FORWARD)
	cb.hit_landed.emit(me, foe, Damage.Layer.SHIELD, 10.0, Vector3.ZERO)
	var st: Array = _hint_state(hud)
	_check("hint: kinetic on a shield", ((st[0] as Array[String]).has("Shields soak kinetic rounds. Lasers break shields.")) and (st[1] as int) == n0 + 1, str(st))
	cb.hit_landed.emit(me, foe, Damage.Layer.SHIELD, 10.0, Vector3.ZERO)
	_check("hint: kinetic on a shield fires once", (_hint_state(hud)[1] as int) == n0 + 1)
	# A cannon on armour is the right tool: no laser hint.
	hud._beam_hit = false
	cb.hit_landed.emit(me, foe, Damage.Layer.ARMOR, 10.0, Vector3.ZERO)
	_check("hint: cannon on armour teaches nothing", (_hint_state(hud)[1] as int) == n0 + 1)
	# Beam on armour (no recent kinetic shot).
	hud._kin_t = -100.0
	hud._beam_hit = true
	cb.hit_landed.emit(me, foe, Damage.Layer.ARMOR, 10.0, Vector3.ZERO)
	st = _hint_state(hud)
	_check("hint: laser on armour", ((st[0] as Array[String]).has("Armor resists lasers. Cannons punch through armor.")) and (st[1] as int) == n0 + 2, str(st))
	cb.hit_landed.emit(me, foe, Damage.Layer.ARMOR, 10.0, Vector3.ZERO)
	_check("hint: laser on armour fires once", (_hint_state(hud)[1] as int) == n0 + 2)
	# Lock.
	fw.lock = 0.6
	hud._update_combat_ui(0.016)
	_check("hint: no lock hint while the lock is building", (_hint_state(hud)[1] as int) == n0 + 2)
	fw.lock = 1.0
	hud._update_combat_ui(0.016)
	st = _hint_state(hud)
	_check("hint: first lock", ((st[0] as Array[String]).has("Keep a target in the reticle to lock. RMB fires missiles.")) and (st[1] as int) == n0 + 3, str(st))
	hud._update_combat_ui(0.016)
	_check("hint: first lock fires once", (_hint_state(hud)[1] as int) == n0 + 3)
	hud.hints.clear()   # the three above filled the queue; a hint that finds no room is not used up
	# Shield collapse of the player.
	var sh := FakeShield.new()
	sh.state = ShieldSystem.State.UP
	sh.capacity = 2000.0
	sh.frac = 0.5
	me.shield = sh
	hud._update_combat_ui(0.016)
	_check("hint: a standing shield says nothing", (_hint_state(hud)[1] as int) == n0 + 3)
	sh.state = ShieldSystem.State.DOWN
	sh.left = 8.0
	hud._update_combat_ui(0.016)
	st = _hint_state(hud)
	_check("hint: first collapse of the player's shield", (st[1] as int) == n0 + 4 and ((st[0] as Array[String]).size() > 0), str(st))
	sh.state = ShieldSystem.State.UP
	hud._update_combat_ui(0.016)
	sh.state = ShieldSystem.State.DOWN
	hud._update_combat_ui(0.016)
	_check("hint: the collapse hint fires once", (_hint_state(hud)[1] as int) == n0 + 4)
	# Incoming missile.
	var fc := FakeCombat.new()
	root.add_child(fc)
	hud.combat = fc
	hud.bind_combat()
	fc.inbound = [Vector3(0, 0, -300)]
	hud._update_combat_ui(0.016)
	st = _hint_state(hud)
	_check("hint: first incoming missile", ((st[1] as int) == n0 + 5), str(st))
	hud._update_combat_ui(0.016)
	_check("hint: first incoming missile fires once", (_hint_state(hud)[1] as int) == n0 + 5)
	fc.free()
	cb.free()
	sh.free()
	hud.free()
	me.queue_free()
	foe.queue_free()
	await process_frame


# --- incoming missiles -------------------------------------------------------------------------

func _test_incoming() -> void:
	var me := _ship([], 0)
	me.global_position = Vector3.ZERO
	var hud := _hud_for(me)
	var fc := FakeCombat.new()
	root.add_child(fc)
	hud.combat = fc
	await process_frame
	_check("missile warning: quiet without missiles", (hud.incoming_info()["count"] as int) == 0)
	fc.inbound = [Vector3(0, 0, -500), Vector3(0, 0, -100), Vector3(40, 0, 0)]
	var inc := hud.incoming_info()
	var ps := inc["pos"] as Array[Vector3]
	_check("missile warning: counts the missiles and sorts them nearest first", (inc["count"] as int) == 3 and ps[0].distance_to(me.global_position) <= ps[1].distance_to(me.global_position)
		and ps[1].distance_to(me.global_position) <= ps[2].distance_to(me.global_position), str(inc))
	hud._update_combat_ui(0.016)
	_check("missile warning: HUD state follows", hud._incoming_n == 3 and hud._incoming_pos.size() == 3)
	fc.inbound = []
	hud._update_combat_ui(0.016)
	_check("missile warning: clears when the missiles are gone", hud._incoming_n == 0)
	fc.queue_free()
	hud.free()
	me.queue_free()
	await process_frame


## The MISSILE tag has a band of its own: it overlaps neither the centre warning nor the line at 0.26 h.
func _test_missile_band() -> void:
	var hud := LogHud.new()
	hud.size = Vector2(1920, 1080)
	hud._warn_text = "Pirates: attack in 12 s"
	hud._warn_until = 1000.0
	hud._incoming_n = 1
	hud._draw_messages()
	hud._draw_threats()
	var f := ThemeDB.fallback_font
	var bound_top := 1080.0 * 0.26 - f.get_ascent(30)
	var bound_bottom := 1080.0 * 0.26 + f.get_descent(30)
	var warn: Dictionary = hud.boxes[0]
	var tag: Dictionary = hud.boxes[1]
	var clear := func(top: float, bottom: float) -> bool:
		return (tag["bottom"] as float) <= top or (tag["top"] as float) >= bottom
	_check("missile tag: clear of the centre warning line", tag["s"] == "MISSILE" and clear.call(warn["top"] as float, warn["bottom"] as float) as bool, str(hud.boxes))
	_check("missile tag: clear of the line at 0.26 h", clear.call(bound_top, bound_bottom) as bool,
		"tag %.0f..%.0f, line %.0f..%.0f" % [tag["top"], tag["bottom"], bound_top, bound_bottom])
	hud.free()


# --- build panel -------------------------------------------------------------------------------

func _test_build_panel() -> void:
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station(Blueprints.station())
	var sh := Ship.new()
	_holder.add_child(sh)
	sh.setup_ship(Blueprints.player(), 0)
	var bm := BuildMode.new()
	_holder.add_child(bm)
	bm.setup(st, sh)
	bm.target = sh
	bm.active = true
	var panel := LogPanel.new()
	panel.build = bm
	_holder.add_child(panel)
	await process_frame
	var groups := bm.groups()
	var wi := -1
	var di := -1
	for i in groups.size():
		if groups[i]["name"] == "Weapons":
			wi = i
		elif groups[i]["name"] == "Defense":
			di = i
	_check("build panel: groups Weapons and Defense exist", wi >= 0 and di >= 0)
	panel.click("group", wi)
	panel._dry = true
	panel.log.clear()
	panel._layout(100.0)
	var missing: Array[String] = []
	for v: Variant in groups[wi]["ids"] as Array:
		var id := v as int
		var d := Weapons.for_block(id)
		if d == null or not panel.log.has(Weapons.describe(d)):
			missing.append(Blocks.NAME[id])
	_check("build panel: every weapon row carries the describe line", missing.is_empty(), "missing %s" % [missing])
	panel.click("group", di)
	panel.log.clear()
	panel._layout(100.0)
	var shield_lines := 0
	for v: Variant in groups[di]["ids"] as Array:
		var id := v as int
		var sd := Weapons.shield_def(id)
		if sd != null and panel.log.has(BuildPanel.row_detail(id)) and BuildPanel.row_detail(id).contains("%d" % roundi(sd.capacity)):
			shield_lines += 1
	_check("build panel: shield rows show capacity and regen", shield_lines == 2, "lines %d" % shield_lines)
	# Key help: every line fits the panel inside its padding (WIDTH 440) at the base size, so none is clipped or runs out of the panel.
	var help_font := ThemeDB.fallback_font
	var help_inner := BuildPanel.WIDTH - 2.0 * BuildPanel.PAD
	var help_widest := 0.0
	for template in BuildPanel.HELP:
		var line := InputSetup.expand(template)
		help_widest = maxf(help_widest, help_font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x)
	_check("build panel: widest key help line fits the %d px inside the panel" % roundi(help_inner), help_widest <= help_inner, "widest %d px" % roundi(help_widest))
	print("MEASURE help line widest %d px of %d" % [roundi(help_widest), roundi(help_inner)])
	_check("build panel: non-weapon rows have no detail line", BuildPanel.row_detail(Blocks.HULL) == "" and BuildPanel.row_detail(Blocks.CARGO_M) == "")
	# Flavour line of the body's kit.
	var crane := Factions.get_def("cranefolk")
	sh.faction = crane.kit.id
	_check("build panel: Cranefolk flavour line", panel.target_flavour() == "Cranefolk style: +10 % kinetic damage", panel.target_flavour())
	panel.click("group", wi)
	panel.log.clear()
	panel._layout(100.0)
	_check("build panel: the flavour line is drawn under the weapon rows", panel.log.has("Cranefolk style: +10 % kinetic damage"))
	_check("build panel: other flavours read well",
		BuildPanel.flavour_line("salvagers") == "Salvagers style: 10 % faster missile reload"
		and BuildPanel.flavour_line("pirates").ends_with("+10 % kinetic fire rate, -10 % kinetic range") and BuildPanel.flavour_line("") == ""
		and BuildPanel.flavour_line("lumen") == "Lumen style: +10 % shield regen", BuildPanel.flavour_line("pirates"))
	sh.faction = FactionKits.PLAYER
	_check("build panel: no flavour for the player's own kit", panel.target_flavour() == "")
	# The panel stays on the screen: the compact help kicks in on a small viewport.
	panel._dry = true
	panel.size = Vector2(1920, 700)
	panel._compact = false
	var tall := panel._layout(100.0)
	panel._compact = true
	var short := panel._layout(100.0)
	_check("build panel: compact help is shorter", short < tall, "%f vs %f" % [short, tall])
	panel.queue_free()
	bm.queue_free()
	sh.queue_free()
	st.queue_free()
	await process_frame


# --- station panel -----------------------------------------------------------------------------

func _test_station_panel() -> void:
	var st := Station.new()
	_holder.add_child(st)
	st.setup_station(Blueprints.station())
	var before := StationPanel.defense_line(st)
	_check("station panel: a plain station states its defense", before.begins_with("Defense: ") and before != "", before)
	var g := st.grid
	var placed := 0
	var new_ids: Array[int] = [Blocks.CANNON_M, Blocks.SHIELD_L, Blocks.SHIELD_L]
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				if placed < 3 and g.get_at(x, y, z) == Blocks.S_HULL:
					g.set_at(x, y, z, new_ids[placed])
					placed += 1
	var stren := Weapons.body_strength(st)
	var line := StationPanel.defense_line(st)
	var tcount := 0
	for id in range(1, Blocks.COUNT):
		var d := Weapons.for_block(id)
		if d != null and d.control == "auto":
			tcount += g.count_of(id)
	var want := "Defense: %d turret%s (%d dmg/s), shield %d" % [tcount, "" if tcount == 1 else "s", roundi(stren["dps"] as float), roundi(stren["shield"] as float)]
	_check("station panel: 'Defense: N turrets (D dmg/s), shield S'", placed == 3 and line == want and line.contains("shield 8000"), "%s | %s" % [line, want])
	var bare := VoxelGrid.new(4, 3, 3)
	for z in 3:
		for y in 3:
			for x in 4:
				bare.set_at(x, y, z, Blocks.HULL)
	var body := VoxelBody.new()
	body.setup(bare, 1.0, false)
	_holder.add_child(body)
	_check("station panel: no weapons and no shield", StationPanel.defense_line(body) == "Defense: none")
	body.queue_free()
	st.queue_free()


# --- English only ------------------------------------------------------------------------------

const GERMAN: Array[String] = ["schild", "rakete", "raketen", "waffe", "waffen", "ziel", "treffer", "rüstung", "ruestung", "kanone",
	"hülle", "huelle", "gruppe", "feuer", "bereit", "nachladen", "verriegelt", "gesperrt", "panzerung", "schiff", "sperre",
	"abwehr", "geschütz", "geschuetz", "werfer", "auf", "und", "mit", "nicht", "kein", "keine", "wird", "ist"]


func _test_english() -> void:
	var strings: Array[String] = []
	for path: String in ["res://src/ui/hud.gd", "res://src/ui/build_panel.gd", "res://src/ui/station_panel.gd"]:
		var f := FileAccess.open(path, FileAccess.READ)
		var src := f.get_as_text()
		var rx := RegEx.new()
		rx.compile("\"((?:[^\"\\\\\\n]|\\\\.)*)\"")
		for m in rx.search_all(src):
			strings.append(m.get_string(1))
	# And what the helpers produce.
	var sh := FakeShield.new()
	sh.state = ShieldSystem.State.DOWN
	sh.capacity = 1.0
	sh.left = 3.0
	strings.append(Hud.shield_info(sh, false)["text"] as String)
	for d in Weapons.all():
		strings.append(BuildPanel.row_detail(Blocks.id_by_name(d.block_name)))
	for fid: String in ["shipwrights", "cranefolk", "salvagers", "lumen", "pirates"]:
		strings.append(BuildPanel.flavour_line(fid))
	strings.append(StationPanel.defense_line(null))
	var bad: Array[String] = []
	var wrx := RegEx.new()
	wrx.compile("[A-Za-zÄÖÜäöüß]+")
	for s in strings:
		for ch: String in ["ä", "ö", "ü", "Ä", "Ö", "Ü", "ß"]:
			if s.contains(ch):
				bad.append(s)
		for w in wrx.search_all(s):
			if GERMAN.has(w.get_string().to_lower()):
				bad.append("%s [%s]" % [s, w.get_string()])
	sh.free()
	_check("no German in the UI strings (%d checked)" % strings.size(), bad.is_empty(), str(bad))
