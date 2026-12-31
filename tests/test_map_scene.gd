extends SceneTree
## System map and HUD minimap in the real Main scene (docs/plan-map.md steps 5 and 6): M opens the map, a click picks the
## home station, the target shows on the HUD and the radar rim, J and M/Tab switch between the two maps without the modal
## stack ever emptying, build mode keeps its mirror keys, the radar follows its toggles and prefs. An engine Logger counts
## every error line (must be 0). Run:
## godot --audio-driver Dummy --headless --path . --script tests/test_map_scene.gd

var _failed := 0
var _log := ErrLog.new()
var _m: Main


class ErrLog extends Logger:
	var n := 0
	var lines: Array[String] = []
	var _mu := Mutex.new()

	func _log_error(function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool, error_type: int, bt: Array[ScriptBacktrace]) -> void:
		if error_type == Logger.ERROR_TYPE_WARNING:
			return
		_mu.lock()
		n += 1
		if lines.size() < 12:
			var where := ""
			if not bt.is_empty():
				where = " | " + bt[0].format().replace("\n", " / ")
			lines.append("%s:%d %s %s %s%s" % [file, line, function, code, rationale, where])
		_mu.unlock()


## Counts the unlock calls the modal stack makes on the controller (a flicker while switching maps would show up here).
class CountCtrl extends PlayerController:
	var unlocks := 0
	var locks := 0

	func set_locked(value: bool) -> void:
		if value:
			locks += 1
		else:
			unlocks += 1
		super(value)


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _action(action: String, pressed := true) -> void:
	var e := InputEventAction.new()
	e.action = action
	e.pressed = pressed
	root.push_input(e)


## A real key event (physical key), the way the keyboard delivers it.
func _real_key(code: Key) -> void:
	var e := InputEventKey.new()
	e.physical_keycode = code
	e.keycode = code
	e.pressed = true
	root.push_input(e)
	var u := InputEventKey.new()
	u.physical_keycode = code
	u.keycode = code
	u.pressed = false
	root.push_input(u)


func _frames(n: int) -> void:
	for _i in n:
		await process_frame


func _run() -> void:
	await process_frame
	OS.add_logger(_log)
	var xdg := "/tmp/vx-map-scene-%d" % OS.get_process_id()
	DirAccess.make_dir_recursive_absolute(xdg)
	UiModal.reset()
	_m = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_m)
	await _frames(2)
	for c: Node in _m.get_children():
		if c is StartScreen:
			c.queue_free()
	paused = false
	await _frames(3)
	var m := _m
	var prefs := "user://test_map_scene_prefs.cfg"
	DirAccess.remove_absolute(ProjectSettings.globalize_path(prefs))
	m.hud.radar.use_prefs(prefs)
	await _test_wiring_and_open(m)
	await _test_pick_and_target(m)
	await _test_switch(m)
	await _test_blocks(m)
	await _test_build_mode(m)
	await _test_radar(m)
	await _test_scan(m)
	await _test_panel_and_markers(m)
	await _test_polish(m)
	await _test_jump(m)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(prefs))
	_check("0 error lines from the engine", _log.n == 0, "\n".join(_log.lines))
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _test_wiring_and_open(m: Main) -> void:
	_check("Main wires the system map, scan and nav", m.system_map != null and m.scan != null and m.nav != null and m.hud.radar != null)
	_check("draw order: toasts and log under the system map",
		m.notifications.get_index() < m.system_map.get_index() and m.mission_log.get_index() < m.system_map.get_index())
	_check("the map starts closed", not m.system_map.visible and not UiModal.is_open())
	_check("the radar is on screen in flight", m.hud.radar.visible, "on %s" % m.hud.radar.on)
	_action("system_map")
	await _frames(1)
	_check("M opens the system map", m.system_map.visible and UiModal.top() == m.system_map)
	_check("the mouse is free and the controller locked", Input.mouse_mode == Input.MOUSE_MODE_VISIBLE and m.ctrl.locked)
	await _frames(2)
	_check("the radar hides while the map is open", not m.hud.radar.visible)
	_action("system_map")
	await _frames(1)
	_check("M closes it again, stack empty, controller free", not m.system_map.visible and not UiModal.is_open() and not m.ctrl.locked)
	await _frames(2)
	_check("the radar is back after closing", m.hud.radar.visible)


func _test_pick_and_target(m: Main) -> void:
	m.system_map.open()
	await _frames(2)
	var p := m.system_map.screen_pos_of("home")
	_check("the home station is listed and on screen", p.x > 0.0 and p.y > 0.0 and Rect2(Vector2.ZERO, m.system_map.view["size"] as Vector2).has_point(p), "pos %s" % p)
	var i := m.system_map.click_at(p)
	_check("a click on the home station selects it", i >= 0 and m.system_map.selected_key == "home", "i %d key %s" % [i, m.system_map.selected_key])
	var it := m.system_map.selected_item()
	_check("the selected item is the own station", not it.is_empty() and (it["kind"] as int) == MapMath.K_STATION
		and (it["stance"] as int) == MapMath.Stance.OWN)
	_check("set target works", m.system_map.set_target_selected() and m.nav.is_set() and m.nav.key == "home" and m.nav.kind == MapMath.K_STATION)
	await _frames(2)
	_check("the target is valid in this system", m.nav.valid(m.state.current_system) and m.nav.pos().distance_to(m.station.global_position) < 80.0,
		"%s vs %s" % [m.nav.pos(), m.station.global_position])
	m.system_map.clear_target()
	_check("clear target", not m.nav.is_set())
	# Enter on the selection sets the target through the key too
	_action("ui_accept")
	await _frames(1)
	_check("Enter sets the target of the selection", m.nav.is_set() and m.nav.key == "home")
	m.system_map.close()
	# the nav marker is drawn by the HUD in flight (no error, edge or on-screen)
	await _frames(3)
	_check("the nav target stays after closing the map", m.nav.is_set())
	m.nav.clear()


func _test_switch(m: Main) -> void:
	var cc := CountCtrl.new()
	var real := UiModal.ctrl
	UiModal.ctrl = cc
	m.system_map.open()
	await _frames(1)
	_check("the counting controller was locked once", cc.locks == 1 and cc.unlocks == 0, "locks %d unlocks %d" % [cc.locks, cc.unlocks])
	_action("galaxy_map")
	await _frames(1)
	_check("J in the system map switches to the galaxy map", m.galaxy_map.visible and not m.system_map.visible and UiModal.top() == m.galaxy_map)
	_check("the stack never emptied: no unlock call during the switch", cc.unlocks == 0 and cc.locks == 1, "locks %d unlocks %d" % [cc.locks, cc.unlocks])
	_action("system_map")
	await _frames(1)
	_check("M in the galaxy map switches back", m.system_map.visible and not m.galaxy_map.visible and UiModal.top() == m.system_map,
		"sys %s gal %s" % [m.system_map.visible, m.galaxy_map.visible])
	_check("still no unlock", cc.unlocks == 0, "unlocks %d" % cc.unlocks)
	_action("map_switch")
	await _frames(1)
	_check("Tab in the system map switches to the galaxy map", m.galaxy_map.visible and not m.system_map.visible)
	_action("map_switch")
	await _frames(1)
	_check("Tab in the galaxy map switches back", m.system_map.visible and not m.galaxy_map.visible)
	_check("never unlocked", cc.unlocks == 0, "unlocks %d" % cc.unlocks)
	_action("pause")
	await _frames(1)
	_check("Esc closes the system map, stack empty", not m.system_map.visible and not UiModal.is_open())
	_check("the controller was unlocked exactly once, at the end", cc.unlocks == 1, "unlocks %d" % cc.unlocks)
	UiModal.ctrl = real
	cc.free()
	_check("the real controller is free", not real.locked)


func _test_blocks(m: Main) -> void:
	m.station_menu.open_for("home")
	await _frames(1)
	_action("system_map")
	await _frames(1)
	_check("M with the station menu open does nothing", not m.system_map.visible and UiModal.top() == m.station_menu)
	m.station_menu.close()
	await _frames(1)
	# during a jump spool the map does not open
	m.jump.state = JumpController.State.SPOOL
	_action("system_map")
	await _frames(1)
	_check("M during a drive spool does not open the map", not m.system_map.visible)
	m.jump.state = JumpController.State.IDLE
	# the radar keys do nothing with a modal open
	m.galaxy_map.open()
	var before := m.hud.radar.on
	_real_key(KEY_COMMA)
	await _frames(1)
	_check("comma with a modal open does not toggle the radar", m.hud.radar.on == before)
	m.galaxy_map.close()
	await _frames(1)


func _test_build_mode(m: Main) -> void:
	# Enter build mode for real: the ship next to the station, then the build key's entry point.
	var home_pos := m.player.global_position
	if not m.build.can_enter():
		m.player.global_position = m.station.global_position + Vector3(0, 0, 30.0)
	_check("build mode can be entered", m.build.enter())
	await _frames(2)
	var axes0 := m.build.mirror_axes()
	_real_key(KEY_M)
	await _frames(1)
	_check("M in build mode does not open the map", not m.system_map.visible and not UiModal.is_open())
	_check("M in build mode still toggles the mirror (build_mirror)", m.build.mirror_axes() != axes0, "axes %d -> %d" % [axes0, m.build.mirror_axes()])
	_real_key(KEY_M)
	await _frames(1)
	_check("a second M toggles it back", m.build.mirror_axes() == axes0)
	var on := m.hud.radar.on
	var ri := m.hud.radar.range_i
	_real_key(KEY_COMMA)
	_real_key(KEY_PERIOD)
	await _frames(1)
	_check("comma and period in build mode do not touch the radar", m.hud.radar.on == on and m.hud.radar.range_i == ri)
	_check("the radar is hidden in build mode", not m.hud.radar.visible)
	m.build.leave()
	m.player.global_position = home_pos
	await _frames(2)
	_check("the radar is back after build mode", m.hud.radar.visible)


func _test_radar(m: Main) -> void:
	var r := m.hud.radar
	r.on = true
	r.range_i = 1
	_real_key(KEY_COMMA)
	await _frames(1)
	_check("comma switches the radar off", not r.on)
	await _frames(1)
	_check("the radar is hidden when off", not r.visible)
	_real_key(KEY_COMMA)
	await _frames(1)
	_check("comma switches it on again", r.on)
	await _frames(1)
	_check("the radar is visible again", r.visible)
	r.range_i = 1
	_real_key(KEY_PERIOD)
	await _frames(1)
	_check("period: 3 km to 10 km", r.range_i == 2 and is_equal_approx(HudRadar.range_m(r.range_i), 10000.0))
	_real_key(KEY_PERIOD)
	await _frames(1)
	_check("period: 10 km to 1 km", r.range_i == 0)
	_real_key(KEY_PERIOD)
	await _frames(1)
	_check("period: 1 km to 3 km", r.range_i == 1)
	# prefs round trip
	var path := "user://test_map_scene_prefs.cfg"
	r.range_i = 2
	r.on = true
	r.toggle()
	r.toggle()
	var p := HudRadar.read_prefs(path)
	_check("prefs written on every change", (p["on"] as bool) and (p["range_i"] as int) == 2, str(p))
	r.range_i = 1
	r.use_prefs(path)
	_check("use_prefs reads them back", r.range_i == 2 and r.on)
	r.range_i = 1
	r._save()
	# the nav target 20 km away sits on the rim, at 0.94 R
	var far := m.player.global_position + Vector3(0, 0, -20000.0)
	m.nav.set_point(MapMath.K_FIELD, "field:test", far, "Far field", m.state.current_system)
	await _frames(3)
	var found := false
	for e in r.last_rim:
		if (e["kind"] as int) == MapMath.K_NAV:
			found = absf((e["rim"] as Vector2).length() - HudRadar.R * MapMath.RIM_FRAC) < 0.6
	_check("a nav target 20 km away is pinned to the radar rim", found, str(r.last_rim))
	m.nav.clear()
	# the next gate beyond the range sits on the rim too
	var g := m.system.gates()
	var far_gate := false
	if not g.is_empty():
		var other := m.state.galaxy.other_end(m.state.galaxy.links_of(m.state.current_system)[0], m.state.current_system)
		m.state.route_target = other
		m.scan.dirty = true
		r.range_i = 0   # 1 km: every gate is beyond it
		for _i in 120:   # the next-gate lookup refreshes at 2 Hz
			await _frames(1)
			for e in r.last_rim:
				if (e["kind"] as int) == MapMath.K_NEXT:
					far_gate = true
			if far_gate:
				break
		m.state.route_target = -1
	_check("the next gate on the route sits on the rim when out of range", far_gate, str(r.last_rim))
	r.range_i = 1
	m.scan.dirty = true
	await _frames(2)


## The scan reads the shared world clock: set it, then ask.
func _scan_at(m: Main, t: float) -> Array[Dictionary]:
	m.state.world_time = t
	return m.scan.items(m, 0.125)


func _test_scan(m: Main) -> void:
	m.scan.dirty = true
	var items := _scan_at(m, 100.0)
	var stations := 0
	var gates := 0
	var fields := 0
	var named := true
	for it in items:
		match it["kind"] as int:
			MapMath.K_STATION:
				if (it["stance"] as int) == MapMath.Stance.OWN:
					stations += 1
			MapMath.K_GATE:
				gates += 1
				if (it["name"] as String) == "":
					named = false
			MapMath.K_FIELD:
				fields += 1
	_check("the scan lists the own station", stations >= 1, "stations %d" % stations)
	_check("the scan lists gates with names", gates >= 1 and named, "gates %d" % gates)
	_check("the scan lists at least one asteroid field", fields >= 1, "fields %d" % fields)
	_check("a second call within 0.1 s returns the same array", _scan_at(m, 100.05) == items and _scan_at(m, 100.05).size() == items.size())
	# loot: within the sensor range listed, beyond not
	var near := LootContainer.drop(m.system, m.player.global_position + Vector3(0, 0, -300.0), "iron", 5.0)
	var far := LootContainer.drop(m.system, m.player.global_position + Vector3(0, 0, -(Sensors.range_of(m.player) + 1500.0)), "iron", 5.0)
	m.scan.dirty = true
	var it2 := _scan_at(m, 101.0)
	var n_near := 0
	var n_far := 0
	for it in it2:
		if (it["kind"] as int) == MapMath.K_LOOT:
			var r := it["ref"] as WeakRef
			if r != null and r.get_ref() == near:
				n_near += 1
			elif r != null and r.get_ref() == far:
				n_far += 1
	_check("a loot crate in sensor range is listed", n_near == 1, "n %d" % n_near)
	_check("a loot crate beyond sensor range is not", n_far == 0, "n %d" % n_far)
	near.free()
	far.free()
	# next gate flag
	var links := m.state.galaxy.links_of(m.state.current_system)
	if not links.is_empty():
		m.state.route_target = m.state.galaxy.other_end(links[0], m.state.current_system)
		m.scan.dirty = true
		var nexts := 0
		for it in _scan_at(m, 200.0):
			if it["next"] as bool:
				nexts += 1
		_check("exactly one gate carries the next flag with a route set", nexts == 1, "nexts %d" % nexts)
		m.state.route_target = -1
	m.scan.dirty = true


func _test_jump(m: Main) -> void:
	m.system_map.open()
	m.system_map.click_at(m.system_map.screen_pos_of("home"))
	m.system_map.set_target_selected()
	await _frames(2)
	var links := m.state.galaxy.links_of(m.state.current_system)
	var other := m.state.galaxy.other_end(links[0], m.state.current_system)
	m.state.current_system = other
	await _frames(3)
	_check("the open system map closes when the system changes", not m.system_map.visible and not UiModal.is_open())
	_check("the nav target of the old system is gone", not m.nav.valid(m.state.current_system))
	await _frames(3)
	_check("the HUD clears the invalid target", not m.nav.is_set())


## Findings of the screenshot check: a gate's panel names "Gate" once, the NAV marker replaces the target's ordinary marker,
## and the minimap's rectangle is kept clear (labels claim it, edge arrows slide off it).
func _test_panel_and_markers(m: Main) -> void:
	m.scan.dirty = true
	var gate: Dictionary = {}
	for it in _scan_at(m, 300.0):
		if (it["kind"] as int) == MapMath.K_GATE:
			gate = it
			break
	_check("a gate is listed for the panel check", not gate.is_empty())
	if not gate.is_empty():
		var n_gate := 0
		for l in m.system_map.item_lines(gate, m):
			if l == "Gate":
				n_gate += 1
		_check("the gate panel says Gate once", n_gate == 1, str(m.system_map.item_lines(gate, m)))
	var blk := m.hud.radar_block()
	_check("the radar block contains the disc with a margin", blk.encloses(HudRadar.rect(m.hud.size)) and blk.size.x > 2.0 * HudRadar.R)
	_check("the radar block ends left of the help box", blk.end.x <= Hud.help_rect(m.hud.size, true).position.x + 1.0,
		"block end %.0f help %.0f" % [blk.end.x, Hud.help_rect(m.hud.size, true).position.x])
	var n0 := m.hud._pending.size()
	m.hud._nav_key = "g_test"
	m.hud._world_marker(m.player.global_position + Vector3(0, 0, -500.0), "Test  500 m", Color.WHITE, false, true, "g_test")
	_check("the marker of the navigation target is not queued twice", m.hud._pending.size() == n0)
	m.hud._world_marker(m.player.global_position + Vector3(0, 0, -500.0), "Other  500 m", Color.WHITE, false, true, "g_other")
	_check("other markers still queue", m.hud._pending.size() == n0 + 1)
	m.hud._pending.clear()
	m.hud._nav_key = ""


func _field_keys(items: Array[Dictionary]) -> Array[String]:
	var out: Array[String] = []
	for it in items:
		if (it["kind"] as int) == MapMath.K_FIELD:
			out.append(it["key"] as String)
	out.sort()
	return out


## Polish of 2026-12-15: stable field keys, one clock for every caller, gates on the rim, glyphs inside the disc, the cap.
func _test_polish(m: Main) -> void:
	# 4: a field keeps its key when a wreck appears (the key was the item's position in the snapshot).
	m.scan.dirty = true
	var keys0 := _field_keys(_scan_at(m, 400.0))
	_check("a field is listed with a key", keys0.size() >= 1 and keys0[0].begins_with("field:"), str(keys0))
	var w := Wreck.from_ship(m.player, 30.0, m.system)
	m.escape.add_wreck(w)
	m.scan.dirty = true
	var wrecks := 0
	for it in _scan_at(m, 401.0):
		if (it["kind"] as int) == MapMath.K_WRECK and (it["key"] as String).begins_with("wreck:"):
			wrecks += 1
	_check("the new wreck is in the snapshot", wrecks >= 1)
	_check("the field keys do not shift when a wreck appears", _field_keys(m.scan.current()) == keys0, "%s vs %s" % [_field_keys(m.scan.current()), keys0])
	w.queue_free()
	await _frames(2)
	# 6: one clock. The radar (0.125 s), the map (0.2 s) and the HUD ask in turn: still one gather and one route search per tick.
	m.state.world_time = 500.0
	m.scan.dirty = true
	m.scan.items(m, 0.125)
	var g0 := m.scan.gathers
	var n0 := m.scan.next_refreshes
	for _i in 6:
		m.scan.items(m, 0.125)
		m.scan.items(m, 0.2)
		m.scan.next_gate(m)
	_check("alternating callers within one tick do not regather", m.scan.gathers == g0, "%d vs %d" % [m.scan.gathers, g0])
	_check("alternating callers do not repeat the route search", m.scan.next_refreshes - n0 <= 1, "%d" % (m.scan.next_refreshes - n0))
	m.state.world_time = 500.13
	for _i in 4:
		m.scan.items(m, 0.2)
		m.scan.items(m, 0.125)
	_check("after 0.13 s there is exactly one more gather", m.scan.gathers == g0 + 1, "%d vs %d" % [m.scan.gathers, g0])
	# The packed arrays the radar reads match the item dictionaries, in order.
	var sc := m.scan
	var n_items := sc.current().size()
	var packed_ok := sc.pk_pos.size() == n_items and sc.pk_kind.size() == n_items and sc.pk_col.size() == n_items and sc.pk_flag.size() == n_items
	for i in n_items:
		var it0 := sc.current()[i]
		if not packed_ok:
			break
		if sc.pk_pos[i] != (it0["pos"] as Vector3) or sc.pk_kind[i] != (it0["kind"] as int) or sc.pk_col[i] != (it0["col"] as Color):
			packed_ok = false
		if ((sc.pk_flag[i] & SystemScan.F_NEXT) != 0) != (it0["next"] as bool) or sc.index_of(it0["key"] as String) != i:
			packed_ok = false
	_check("the packed arrays match the snapshot", packed_ok and n_items > 0, "%d items, pos %d" % [n_items, sc.pk_pos.size()])
	_check("an unknown key has no index", sc.index_of("no-such-key") == -1)
	# 3 and 5: the radar rim. Range 1 km puts every gate beyond it.
	var r := m.hud.radar
	r.on = true
	r.range_i = 0
	m.scan.dirty = true
	await _frames(3)
	var out_gates := 0
	var nav_free := not m.nav.is_set()
	for it in m.scan.current():
		if (it["kind"] as int) == MapMath.K_GATE and m.player.global_position.distance_to(it["pos"] as Vector3) > 1000.0:
			out_gates += 1
	var rim_gates := 0
	for e in r.last_rim:
		if (e["kind"] as int) == MapMath.K_GATE or (e["kind"] as int) == MapMath.K_NEXT:
			rim_gates += 1
	_check("every gate beyond the range sits on the rim", out_gates >= 1 and rim_gates == out_gates and nav_free, "gates %d rim %s" % [out_gates, str(r.last_rim)])
	_check("plain gates on the rim carry no label", r.last_labels.is_empty(), str(r.last_labels))
	var links := m.state.galaxy.links_of(m.state.current_system)
	if not links.is_empty():
		m.state.route_target = m.state.galaxy.other_end(links[0], m.state.current_system)
		m.scan.dirty = true
		for _i in 90:
			await _frames(1)
			if not r.last_labels.is_empty():
				break
		_check("the route gate on the rim carries its short name", r.last_labels.size() == 1 and r.last_labels[0].length() <= 8, str(r.last_labels))
		m.state.route_target = -1
	var far := m.player.global_position + Vector3(0, 0, -20000.0)
	m.nav.set_point(MapMath.K_FIELD, "field:far", far, "Faraway place", m.state.current_system)
	await _frames(3)
	_check("the target on the rim carries a short name", r.last_labels.has("Faraway "), str(r.last_labels))
	# 3: a target straight above beyond the range is out of range although its planar offset is zero.
	m.nav.set_point(MapMath.K_FIELD, "field:up", m.player.global_position + Vector3(0, 5000.0, 0), "Up there", m.state.current_system)
	r.range_i = 1
	await _frames(3)
	var up_rim := false
	for e in r.last_rim:
		if (e["kind"] as int) == MapMath.K_NAV:
			up_rim = true
	_check("a target 5 km straight above is on the rim at 3 km", up_rim, str(r.last_rim))
	# 2: no glyph leaks out of the disc, at any range, with a target near the rim and a height difference.
	m.nav.set_point(MapMath.K_FIELD, "field:edge", m.player.global_position + Vector3(0, 800.0, -2850.0), "Edge", m.state.current_system)
	var worst := 0.0
	for ri in 3:
		r.range_i = ri
		await _frames(3)
		worst = maxf(worst, r.last_reach)
	_check("no glyph reaches beyond the disc (reach %.2f of %.0f)" % [worst, HudRadar.R], worst <= HudRadar.R + 0.01 and worst > 0.0)
	m.nav.clear()
	# 1: more ships than the cap: at most MAX_DRAWN items are drawn, the hostiles stay.
	var crowd: Array[Ship] = []
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	for _i in 60:
		var sh := Ship.new()
		m.system.add_child(sh)
		sh.setup_ship(Blueprints.pirate(), 1)
		var ang := rng.randf() * TAU
		sh.global_position = m.player.global_position + Vector3(cos(ang), 0.0, sin(ang)) * rng.randf_range(150.0, 2000.0)
		crowd.append(sh)
		m.system.pirates().append(sh)
	r.range_i = 2
	m.scan.dirty = true
	await _frames(4)
	_check("the scan holds more than the cap", m.scan.current().size() > HudRadar.MAX_DRAWN, "%d" % m.scan.current().size())
	_check("the radar draws at most MAX_DRAWN items", r.last_drawn == HudRadar.MAX_DRAWN, "%d" % r.last_drawn)
	for sh in crowd:
		m.system.pirates().erase(sh)
		sh.free()
	r.range_i = 1
	m.scan.dirty = true
	await _frames(3)
