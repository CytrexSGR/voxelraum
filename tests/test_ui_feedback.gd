extends SceneTree
## What the QA testers found on screen and in the log: the game says why and where, lists only keys that do something,
## keeps its texts clear of each other and raises no engine error.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_ui_feedback.gd

const VIEW := Vector2(1920, 1080)


class Errors extends Logger:
	var seen: Array[String] = []

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String, _notify: bool,
			_type: int, _traces: Array[ScriptBacktrace]) -> void:
		seen.append(rationale if rationale != "" else code)


var _failed := 0
var _errors := Errors.new()


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	OS.add_logger(_errors)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	root.size = Vector2i(1280, 720)
	var scratch := OS.get_user_data_dir().path_join("ui_feedback_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_test_help_keys()
	_test_missing_lab_dir()
	_test_edge_markers()
	await _test_blueprint_columns()
	var m := await MpBoot.boot(self, 1, "home", scratch)
	await _test_shuttle_out_of_tree(m)
	await _test_traffic_out_of_tree(m)
	_test_upgrade_too_far(m)
	await _test_repair_hint(m)
	await _test_hud_overlaps(m)
	_test_full_hint_queue()
	await _test_hint_rules()
	await _test_hint_places(m)
	await _test_hostile_arrows(m)
	await _test_five_keys(m)
	await _test_leads_hint(m)
	await MpBoot.free_main(m)
	await _test_inspector()
	OS.remove_logger(_errors)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _errors_since(n: int) -> String:
	return "; ".join(_errors.seen.slice(n))


func _test_help_keys() -> void:
	var listed: Array[String] = []
	for group: Array in InputSetup.GROUPS:
		for row: Array in group[1]:
			listed.append(row[0] as String)
	_check("help: the subsystem key has its row", listed.has("target_subsystem"))


func _test_missing_lab_dir() -> void:
	var n := _errors.seen.size()
	var found := LabScenario._files("user://no_such_scenario_dir")
	_check("inspector: a missing scenario folder is an empty list, not an error", found.is_empty() and _errors.seen.size() == n, _errors_since(n))


## An off-screen marker stays off the HUD text in the corners, and its label off the arrow.
func _test_edge_markers() -> void:
	var blocks := Hud.corner_blocks(VIEW, 4, 4)
	_check("markers: three corner blocks (top right, bottom right, bottom left)", blocks.size() >= 3, str(blocks))
	var margin := 60.0
	var bad: Array[String] = []
	var i := 0
	while i < 360:
		var d := Vector2.from_angle(deg_to_rad(float(i)))
		i += 1
		var half := VIEW * 0.5 - Vector2(margin, margin)
		var e := VIEW * 0.5 + d * minf(half.x / maxf(absf(d.x), 0.001), half.y / maxf(absf(d.y), 0.001))
		for b in blocks:
			e = Hud.slide_off(e, VIEW, b)
		var at := Hud.edge_label_at(e, d, 220.0, VIEW)
		var arrow := Rect2(e - Vector2(12, 12), Vector2(24, 24))
		var label := Rect2(at.x - 110.0, at.y + 6.0 - 16.0, 220.0, 20.0)
		for b in blocks:
			if b.intersects(arrow):
				bad.append("%d deg: arrow %s in %s" % [i - 1, e, b])
		if label.intersects(arrow):
			bad.append("%d deg: label %s over its arrow %s" % [i - 1, label, arrow])
		if label.position.x < 0.0 or label.end.x > VIEW.x:
			bad.append("%d deg: label off screen %s" % [i - 1, label])
	_check("markers: arrows keep out of the corner blocks, labels off their arrows", bad.is_empty(), "%d bad, first: %s" % [bad.size(), "; ".join(bad.slice(0, 4))])


func _test_blueprint_columns() -> void:
	var dialog := BlueprintDialog.new()
	root.add_child(dialog)
	await process_frame
	dialog.open()
	await _frames(3)
	var tree := dialog.find_children("*", "Tree", true, false)[0] as Tree
	var font := tree.get_theme_font("font")
	var fsize := tree.get_theme_font_size("font_size")
	var cut: Array[String] = []
	var rows := 0
	var it := tree.get_root().get_first_child()
	while it != null:
		rows += 1
		for col: int in [0, 3]:
			var need := font.get_string_size(it.get_text(col), HORIZONTAL_ALIGNMENT_LEFT, -1, fsize).x + 16.0
			if need > tree.get_column_width(col):
				cut.append("'%s' needs %d, column is %d" % [it.get_text(col), need, tree.get_column_width(col)])
		it = it.get_next()
	_check("blueprints: name and cost of the shipped examples fit their columns", rows > 0 and cut.is_empty(), "%d rows; %s" % [rows, "; ".join(cut)])
	dialog.queue_free()
	await process_frame


func _test_shuttle_out_of_tree(m: Main) -> void:
	var s := m.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(3000, 0, 0)))
	s.is_escape = true
	s.set_meta("escape_age", 1.0e9)
	m.escape._npc_shuttles.append(s)
	var parent := s.get_parent()
	parent.remove_child(s)   # its system is not the one on stage
	var n := _errors.seen.size()
	_check("shuttle out of the tree: not one of this system", not m.escape.npc_shuttles().has(s))
	m.escape._tick_npc_shuttles(0.1)
	_check("shuttle out of the tree: not destroyed, no engine error", s.alive and _errors.seen.size() == n, _errors_since(n))
	parent.add_child(s)
	_check("shuttle back in the tree: counted again", m.escape.npc_shuttles().has(s))
	m.escape._npc_shuttles.erase(s)
	parent.remove_child(s)
	s.queue_free()
	await process_frame


func _test_traffic_out_of_tree(m: Main) -> void:
	await _frames(5)
	var s := m.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(-3000, 0, 0)))
	_check("traffic: the test ship has mounts", s.mounts != null)
	var parent := s.get_parent()
	parent.remove_child(s)
	var slot := {"ship": s, "pilot": null}
	m.traffic._slots.append(slot)
	var n := _errors.seen.size()
	m.traffic._cull_mounts()
	_check("traffic ship out of the tree: no engine error", _errors.seen.size() == n, _errors_since(n))
	m.traffic._slots.erase(slot)
	s.queue_free()
	await process_frame


## Build mode opened away from the station: the upgrade says how to get there.
func _test_upgrade_too_far(m: Main) -> void:
	var home := m.station.com_world()
	var was := m.player.global_position
	var range_m := m.station.dock_range(m.player)
	m.player.global_position += home + Vector3(0, 0, range_m + 61.0) - m.player.centre_world()
	m.player.linear_velocity = Vector3.ZERO
	var b := m.build
	_check("upgrade: build mode opens away from the station", b.enter())
	var raised := b.upgrade_shipyard()
	var msg := b.message
	_check("upgrade too far: says how close to fly and how far you are", not raised
			and msg.contains("within %d m" % roundi(range_m)) and msg.contains("%d m away" % roundi(range_m + 61.0)), msg)
	b.leave()
	m.player.global_position = was


## Damage that took blocks: one hint says where they come back.
func _test_repair_hint(m: Main) -> void:
	var hints := m.hud.hints
	hints.clear()
	await _frames(5)
	_check("intact ship: no repair hint", not hints.seen("lost_blocks"))
	# A full queue drops what comes in: the repair hint waits for room instead.
	hints.show_once("filler", "filler")
	await _frames(5)  # on screen; the queue behind it stays full while it shows
	for n in Hints.MAX_QUEUE:
		hints.show_once("filler_%d" % n, "filler")
	var g := m.player.grid
	for i in g.cells.size():
		if g.cells[i] != 0 and g.cells[i] != Blocks.CORE:
			var c := g.coords(i)
			g.set_at(c.x, c.y, c.z, 0)
			break
	await _frames(5)
	_check("lost blocks, hint queue full: not used up", not hints.seen("lost_blocks"))
	hints.clear()
	var said := ""
	for i in 60:
		await process_frame
		if hints.current_text().contains("shipyard"):
			said = hints.current_text()
			break
	_check("lost blocks: a hint names build mode and the nearest shipyard", said.contains("build mode") and said.contains("shipyard in "), "hint '%s'" % said)
	var wide := ThemeDB.fallback_font.get_string_size(said, HORIZONTAL_ALIGNMENT_LEFT, -1, Hints.FONT_SIZE).x
	_check("lost blocks: the hint fits its line", wide <= 900.0, "%d px: %s" % [wide, said])


## Every edge arrow keeps off the controls box, the minimap and the corner readouts; no label is written over another text.
func _test_hud_overlaps(m: Main) -> void:
	var hud := m.hud
	hud.set("_intro", true)
	hud.set("_t", 1.0)
	hud.hints.clear()
	await _frames(3)
	_check("overlap: the controls box is on screen", hud.help_shown())
	var box := Hud.help_rect(hud.size, hud.radar.visible)
	var blocks := Hud.corner_blocks(hud.size, 0, 1)
	blocks.append(box)
	blocks.append(HudRadar.rect(hud.size))
	var bad: Array[String] = []
	for i in 360:
		var e := hud.edge_point(Vector2.from_angle(deg_to_rad(float(i))))
		var arrow := Rect2(e - Vector2(12, 12), Vector2(24, 24))
		for b in blocks:
			if b.intersects(arrow):
				bad.append("%d deg: %s in %s" % [i, e, b])
	_check("overlap: no edge arrow on the controls box, the minimap or the readouts", bad.is_empty(),
			"%d bad, first: %s" % [bad.size(), "; ".join(bad.slice(0, 4))])
	var f := ThemeDB.fallback_font
	var last_row := hud.size.y - Hud.MARGIN - 12.0   # "Lasers", 18 px
	_check("overlap: the frame rate stands under the last row", Hud.fps_y(hud.size.y) - f.get_ascent(Hud.FPS_FONT) >= last_row
			and Hud.fps_y(hud.size.y) + f.get_descent(Hud.FPS_FONT) <= hud.size.y, str(Hud.fps_y(hud.size.y)))
	hud.set("_intro", false)
	# A marker label gives way to a ship's bracket, and is checked where it is drawn.
	hud.set("_claimed", [] as Array[Rect2])
	var bracket := Rect2(600, 300, 56, 56)
	(hud.get("_claimed") as Array).append(bracket)
	var at := hud.label_rect(Vector2(628, 330), "Enemy base  800 m", 15)
	var pl := hud.place_label(at)
	_check("overlap: a label moves off a bracket", (pl["alpha"] as float) == 1.0
			and not Rect2(at.position + (pl["off"] as Vector2), at.size).intersects(bracket), str(pl))


## A hint that found no room is not used up.
func _test_full_hint_queue() -> void:
	var h := Hints.new()
	for n in Hints.MAX_QUEUE:
		h.show_once("q%d" % n, "filler")
	h.show_once("late", "late")
	_check("hints: dropped by a full queue, not used up", not h.seen("late"))
	h.clear()
	h.show_once("late", "late")
	_check("hints: it comes when asked again", h.seen("late"))
	h.free()


## A hint is kept in the save, waits while it is quiet, and comes only where it applies.
func _test_hint_rules() -> void:
	var counters := {}
	var store := func() -> Dictionary: return counters
	var hush := [false]
	var here := [false]
	var h := Hints.new()
	h.store = store
	h.quiet = func() -> bool: return hush[0] as bool
	h.applies = func(id: String) -> bool: return id != "there" or (here[0] as bool)
	root.add_child(h)
	h.show_once("a", "first")
	await _frames(2)
	_check("hints: a hint seen is kept in the save", h.current_text() == "first" and (counters.get("hints", {}) as Dictionary).has("a"), str(counters))
	var loaded := Hints.new()
	loaded.store = store
	_check("hints: not again after a load", loaded.seen("a"))
	loaded.free()
	hush[0] = true
	await _frames(2)
	_check("hints: the one on screen is put away while quiet", h.current_text() == "", h.current_text())
	hush[0] = false
	await _frames(2)
	_check("hints: and comes back", h.current_text() == "first", h.current_text())
	h.clear()
	hush[0] = true
	h.show_once("b", "second")
	await _frames(2)
	_check("hints: none comes up while quiet", h.current_text() == "" and not (counters.get("hints", {}) as Dictionary).has("b"), h.current_text())
	h.show_once("shuttle", "urgent")
	await _frames(2)
	_check("hints: the shuttle's orders come anyway", h.current_text() == "urgent", h.current_text())
	h.clear()
	hush[0] = false
	h.show_once("there", "here it is")
	await _frames(2)
	_check("hints: not away from where it applies, and not used up", h.current_text() == "" and not h.seen("there"), h.current_text())
	here[0] = true
	h.show_once("there", "here it is")
	await _frames(2)
	_check("hints: where it applies it comes", h.current_text() == "here it is", h.current_text())
	h.queue_free()
	await process_frame


## Mining by a rock with an empty hold at home, the gate by a gate, nothing in a fight or in creative mode.
func _test_hint_places(m: Main) -> void:
	var hud := m.hud
	var hints := hud.hints
	var p := m.player
	var was := p.global_position
	var far := was + Vector3(0, 20000, 0)
	var reset := func() -> void:
		hints.clear()
		# The blocks the repair test took stay gone; the key hints are another test's.
		hints.set("_seen", {"lost_blocks": true, "dock": true, "fly_keys": true, "boost": true, "pick_target": true, "combat_mode": true})
		m.state.counters.erase("hints")
	reset.call()
	p.cargo.clear()
	p.goods.clear()
	p.global_position = far
	p.linear_velocity = Vector3.ZERO
	await _frames(60)
	_check("mining hint: not away from every rock", not hints.seen("start"))
	var rock := m.system.rocks[0] as Node3D
	p.put_goods("steel", 4.0)
	p.global_position = rock.global_position + Vector3(0, 150, 0)
	p.linear_velocity = Vector3.ZERO
	await _frames(60)
	_check("mining hint: not with something in the hold", not hints.seen("start"), "hold %.1f" % p.cargo_used())
	p.goods.clear()
	await _frames(60)
	_check("mining hint: by a rock with an empty hold", hints.current_text().contains("with the laser"), "'%s'" % hints.current_text())
	_check("mining hint: kept in the game state", (m.state.counters.get("hints", {}) as Dictionary).has("start"), str(m.state.counters))

	reset.call()
	p.global_position = far
	p.linear_velocity = Vector3.ZERO
	await _frames(3)
	hints.show_once("gate", "to the gate")
	await _frames(3)
	_check("gate hint: not away from a gate", hints.current_text() == "" and not hints.seen("gate"), hints.current_text())
	var gate := m.system.all_gates()[0]
	p.global_position = gate.global_position + gate.global_transform.basis.z * 400.0
	p.linear_velocity = Vector3.ZERO
	await _frames(3)
	hints.show_once("gate", "to the gate")
	await _frames(3)
	_check("gate hint: near a gate it comes", hints.seen("gate"))

	reset.call()
	p.global_position = far
	p.linear_velocity = Vector3.ZERO
	await _frames(3)
	_check("fight: none while nothing happens", not hud.in_fight())
	hud._on_hit_landed(null, p, Damage.Layer.ARMOR, 1.0, Vector3.ZERO)
	_check("fight: being hit is one", hud.in_fight())
	hints.show_once("later", "later")
	await _frames(5)
	_check("fight: no hint", hints.current_text() == "", hints.current_text())
	await _frames(int(Hud.FIGHT_HOLD_S * 60.0) + 30)
	_check("fight over: the hint comes", not hud.in_fight() and hints.current_text() == "later", "%s '%s'" % [hud.in_fight(), hints.current_text()])
	reset.call()
	m.state.creative = true
	hints.show_once("c", "creative")
	await _frames(5)
	_check("creative mode: no hint", hints.current_text() == "", hints.current_text())
	m.state.creative = false
	reset.call()
	p.global_position = was
	p.linear_velocity = Vector3.ZERO


## A hostile ship outside the picture has a red arrow at the edge (the nearest three); the warning names the place.
func _test_hostile_arrows(m: Main) -> void:
	var hud := m.hud
	await _frames(30)
	var back := m.cam.global_transform.basis.z
	var foes: Array[Ship] = []
	for d: float in [900.0, 300.0, 1500.0, 700.0, 4000.0]:
		var foe := m.spawn_ship_here(Blueprints.player(), 1, Transform3D(Basis.IDENTITY, m.cam.global_position + back * d))
		m.system.pirates().append(foe)
		foes.append(foe)
	await _frames(5)
	var want: Array[Ship] = [foes[1], foes[3], foes[0]]
	var got := hud.foe_arrows
	_check("arrows: the nearest three hostile ships outside the picture", got == want,
			str(got.map(func(s: Ship) -> int: return roundi(s.global_position.distance_to(m.cam.global_position)))))
	_check("arrows: a hostile close by is a fight", hud.in_fight())
	for s in foes:
		m.system.pirates().erase(s)
		s.get_parent().remove_child(s)
		s.queue_free()
	await _frames(int(Hud.FIGHT_HOLD_S * 60.0) + 5)
	_check("arrows: none without hostile ships", hud.foe_arrows.is_empty() and not hud.in_fight())
	var line := Hud.raid_warning("Salvagers habitat", 27.2, 1500.0)
	_check("warning: place, time, distance", line == "Pirate signal detected\nAttack on Salvagers habitat in 28 s, 1.5 km", line)
	m._on_raid_warning(1, 1, 28.0)
	var said := "\n".join(hud.warning_lines())
	_check("warning at home: names the station", said.contains("Attack on Home station in 28 s, "), said)
	hud.show_warning("", 0.0)


## A new game shows five keys; each of the others comes as a hint when it is of use for the first time.
func _test_five_keys(m: Main) -> void:
	var said := InputSetup.expand("\n".join(Hud.HELP_LINES)).split("\n")
	var ok := said.size() == 5
	for action: String in ["fire", "thrust_forward", "fly_there", "help"]:
		ok = ok and "\n".join(said).contains(InputSetup.label(action))
	_check("controls box: aim, laser, fly, fly there, all keys", ok and said[0].contains("aim"), str(said))
	_check("controls box: small", Hud.help_rect(VIEW).size.x <= 320.0, str(Hud.help_rect(VIEW)))
	var hud := m.hud
	var hints := hud.hints
	var p := m.player
	var fresh := func() -> void:
		hints.clear()
		hints.set("_seen", {"lost_blocks": true, "dock": true, "start": true, "gate": true})
		m.state.counters.erase("hints")
	p.goods.clear()
	p.cargo.clear()
	p.global_position = m.station.global_position + Vector3(0, 60, 0)
	p.linear_velocity = Vector3.ZERO
	hud.set("_thrust_s", 0.0)
	fresh.call()
	await _frames(20)
	_check("key hints: none before they are of use", not hints.seen("fly_keys") and not hints.seen("boost")
			and not hints.seen("pick_target") and not hints.seen("combat_mode"), str(hints.get("_seen")))
	p.cargo[0] = 1.0
	await _frames(20)
	_check("key hints: with the first ore, up, down, roll and brake", hints.seen("fly_keys"))
	p.cargo.clear()
	fresh.call()
	Input.action_press("thrust_forward")
	await _frames(int(Hud.BOOST_AFTER_S * 60.0) + 20)
	Input.action_release("thrust_forward")
	_check("key hints: after a while of thrust, the boost", hints.seen("boost"))
	fresh.call()
	p.global_position = m.station.global_position + Vector3(0, Hud.AWAY_M + 200.0, 0)
	p.linear_velocity = Vector3.ZERO
	await _frames(20)
	_check("key hints: away from the station, picking a target and the system map", hints.seen("pick_target"))
	fresh.call()
	var foe := m.spawn_ship_here(Blueprints.player(), 1, Transform3D(Basis.IDENTITY, p.global_position + Vector3(1200, 0, 0)))
	m.system.pirates().append(foe)
	await _frames(20)
	_check("key hints: a hostile ship in range, the combat mode", hints.seen("combat_mode"))
	m.system.pirates().erase(foe)
	foe.get_parent().remove_child(foe)
	foe.queue_free()
	for id: String in Hud.KEY_HINTS:
		var line := InputSetup.expand(Hud.KEY_HINTS[id] as String)
		var wide := ThemeDB.fallback_font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, Hints.FONT_SIZE).x
		_check("key hints: %s fits its line" % id, wide <= 900.0, "%d px: %s" % [wide, line])


## The first docking names the opportunities page with its key, unless he has found it himself.
func _test_leads_hint(m: Main) -> void:
	var hints := m.hud.hints
	var fresh := func() -> void:
		hints.clear()
		hints.set("_seen", {"lost_blocks": true, "dock": true, "start": true, "gate": true, "fly_keys": true, "boost": true,
				"pick_target": true, "combat_mode": true})
		m.state.counters.erase("hints")
	fresh.call()
	m.state.counters[LeadsPage.SEEN_KEY] = 1
	m.events.docked.emit("home")
	_check("leads hint: not for a page he has opened", not hints.seen("leads"))
	m.state.counters.erase(LeadsPage.SEEN_KEY)
	m.events.docked.emit("home")
	await _frames(5)
	var said := hints.current_text()
	_check("leads hint: after docking, the page and its key", said.contains("opportunities") and said.begins_with(InputSetup.label("leads") + ":"), "'%s'" % said)
	hints.clear()
	m.events.docked.emit("home")
	_check("leads hint: once", (hints.get("_queue") as Array).is_empty())


func _test_inspector() -> void:
	Main.observer = true
	Main.boot_state = GameState.new_game(1)
	var m := (load(InspectorBoot.MAIN_SCENE) as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await _frames(30)
	var shell := m.get_node_or_null("InspectorShell") as InspectorShell
	_check("inspector: opens", shell != null)
	if shell != null:
		var view := root.get_visible_rect().size
		var top := shell.find_child("TopBar", true, false) as Control
		shell._readout.text = "speed 16x (measured 16.0x)"
		var need := top.get_combined_minimum_size().x
		_check("inspector: the toolbar fits the screen", need <= view.x, "needs %d of %d px" % [need, view.x])
		_test_labels(shell)
	m.queue_free()
	await process_frame
	Main.observer = false
	Main.boot_state = null


## World labels keep off the panels and off each other.
func _test_labels(shell: InspectorShell) -> void:
	var panel := Rect2(0, 0, 300, 600)
	var rects: Array[Rect2] = [Rect2(100, 100, 80, 20), Rect2(500, 100, 80, 20), Rect2(540, 110, 80, 20), Rect2(700, 100, 80, 20),
			Rect2(290, 300, 80, 20)]
	var keep := InspectorOverlay.clear_labels(rects, [panel])
	_check("inspector labels: under a panel or on an earlier label is left out", keep == [false, true, false, true, false], str(keep))
	_check("inspector labels: the shell tells the overlay its panels", shell.overlay.covered.is_valid() and not (shell.overlay.covered.call() as Array).is_empty())
