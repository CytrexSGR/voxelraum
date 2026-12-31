extends SceneTree
## The screens over the flight view: the maps keep the attack warnings in sight, the panels on the left do not print
## over each other or under the edge arrows, and the station menu follows the station while it is open.
## Run: tools/slot_godot.sh --headless --path . --script tests/test_screens.gd

var _failed := 0
var _m: Main


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	SaveGame.dir_override = "user://test_screens_saves/"
	StartScreen.shown = true
	Main.boot_state = GameState.new_game(777)
	_m = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_m)
	current_scene = _m
	await _frames(3)
	_m.player.global_position = _m.station.global_position + Vector3(0, 25, 0)
	_m.player.linear_velocity = Vector3.ZERO
	await _frames(5)
	await _test_map_warnings()
	await _test_covered_hud()
	await _test_left_panels()
	await _test_station_menu_refresh()
	_m.queue_free()
	current_scene = null
	await _frames(2)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _test_map_warnings() -> void:
	var hud := _m.hud
	var over := hud.map_warnings
	for map: Control in [_m.system_map, _m.galaxy_map]:
		var who := "system map" if map == _m.system_map else "galaxy map"
		hud.show_warning("Pirates: attack in 30 s", 60.0)
		map.call("toggle")
		await _frames(2)
		_check("%s: opens" % who, map.visible)
		_check("%s: the warning shows on top of it" % who, over.visible and over.get_index() > map.get_index()
				and over.lines().has("Pirates: attack in 30 s"), "%s %s" % [over.visible, over.lines()])
		# The lines are centred on the box: a box without a width cuts them off at the left edge.
		_check("%s: the warning box spans the screen" % who, over.size.is_equal_approx(over.get_viewport_rect().size),
				"%s of %s" % [over.size, over.get_viewport_rect().size])
		hud._incoming_n = 2
		_check("%s: and a missile warning" % who, over.lines().has("MISSILE  x2"), str(over.lines()))
		hud._incoming_n = 0
		map.call("close")
		await _frames(2)
		_check("%s: closed, only the flight view warns" % who, not over.visible)
	hud.show_warning("", 0.0)
	var long := "Attack in 13 s: 2 frigates + 2 fighters, strength 12.4"
	var wide := hud._font.get_string_size(long, HORIZONTAL_ALIGNMENT_LEFT, -1.0, hud.warn_size(long)).x
	_check("warning: a long line gets smaller, not cut off", hud.warn_size(long) < 40 and wide <= Hud.WARN_W, "%d: %.0f" % [hud.warn_size(long), wide])
	_check("warning: a short one stays large", hud.warn_size("Pirate signal detected") == 40)


## A page or the pause screen is open: the HUD draws nothing across it, the countdown is one small line at the top edge.
func _test_covered_hud() -> void:
	var hud := _m.hud
	var over := hud.map_warnings
	hud.show_warning("Pirate signal detected\nAttack on Home station in 28 s, 1.5 km", 60.0)
	await _frames(2)
	_check("flight: the HUD is drawn, no line at the top", hud.modulate.a == 1.0 and not over.visible, "%.1f %s" % [hud.modulate.a, over.visible])
	var page := Control.new()
	hud.get_parent().add_child(page)
	UiModal.open(page)
	await _frames(2)
	_check("page: nothing of the HUD across it", hud.modulate.a == 0.0, str(hud.modulate.a))
	_check("page: the countdown is one small line at the top edge", over.visible
			and over.text() == "Pirate signal detected  ·  Attack on Home station in 28 s, 1.5 km"
			and Hud.MapWarnings.SIZE <= 18 and Hud.MapWarnings.LINE_Y <= 30.0, "%s %s" % [over.visible, over.text()])
	UiModal.close(page)
	page.free()
	await _frames(2)
	_check("page closed: the HUD is back", hud.modulate.a == 1.0 and not over.visible)
	var pause := StartScreen.make_pause()
	_m.add_child(pause)
	await _frames(3)
	_check("pause: nothing of the HUD across it", hud.modulate.a == 0.0, str(hud.modulate.a))
	_check("pause: the line stands above the pause screen", over.visible and over.over_layer() > pause.layer,
			"%s %d / %d" % [over.visible, over.over_layer(), pause.layer])
	pause.start()
	await _frames(3)
	_check("resumed: the HUD is back", hud.modulate.a == 1.0 and not over.visible)
	hud.show_warning("", 0.0)


func _test_left_panels() -> void:
	var panel := _m.station_panel
	var log_ := _m.mission_log
	var hud := _m.hud
	await _frames(3)
	_check("panels: the station panel is up at home", panel.visible and panel.block().has_area(), str(panel.block()))
	log_.toggle()
	await _frames(3)
	var a := panel.block()
	var b := log_.block()
	_check("panels: the mission log opens beside the station panel", b.has_area() and not a.intersects(b), "%s %s" % [a, b])
	_check("panels: and stays on the screen", b.end.x <= log_.size.x, str(b))
	for r: Rect2 in [a, b]:
		var p := Vector2(60.0, r.get_center().y)
		var q := hud.clear_of_panels(p, 60.0)
		var at := Rect2(q - Vector2(60, 8), Vector2(120, 16))
		_check("panels: an edge label keeps off them", not at.intersects(a) and not at.intersects(b), "%s -> %s" % [p, q])
	var free := Vector2(hud.size.x - 60.0, a.get_center().y)
	_check("panels: the other edge is untouched", hud.clear_of_panels(free, 60.0) == free)
	log_.toggle()
	await _frames(2)
	_check("panels: a closed log takes no room", not log_.block().has_area())


func _texts(n: Node, out: PackedStringArray) -> PackedStringArray:
	if n is Label:
		out.append((n as Label).text)
	for c in n.get_children():
		_texts(c, out)
	return out


func _test_station_menu_refresh() -> void:
	var menu := _m.station_menu
	_m.station.set_physics_process(false)   # the factory would move the numbers on its own
	_m.station.storage[Economy.IRON_ORE] = 11.0
	menu.open_for("home")
	await _frames(2)
	_check("menu: shows the stock", _texts(menu._body, PackedStringArray()).has("11"), str(_texts(menu._body, PackedStringArray())))
	var sc := menu._body.get_parent() as ScrollContainer
	sc.custom_minimum_size.y = 0.0
	var first := menu._body.get_child(1)
	await create_timer(1.3).timeout
	_check("menu: nothing changed, nothing is rebuilt", is_instance_valid(first) and menu._body.get_child(1) == first)
	_m.station.storage[Economy.IRON_ORE] = 57.0
	await create_timer(1.3).timeout
	await _frames(2)
	_check("menu: the stock follows while it is open", _texts(menu._body, PackedStringArray()).has("57"), str(_texts(menu._body, PackedStringArray())))
	# A long tab keeps its place.
	for k: String in Economy.ITEMS:
		_m.station.storage[k] = 20.0
	for k: String in Economy.KIT_NAME:
		_m.station.storage[k] = 2.0
	await create_timer(1.3).timeout
	await _frames(2)
	sc.scroll_vertical = 40
	await _frames(2)
	var at := sc.scroll_vertical
	_m.station.storage[Economy.IRON_ORE] = 63.0
	await create_timer(1.3).timeout
	await _frames(3)
	_check("menu: a refresh keeps the scroll position", at > 0 and sc.scroll_vertical == at, "%d -> %d" % [at, sc.scroll_vertical])
	menu.close()
