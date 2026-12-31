extends SceneTree
## The chronicle (src/ui/chronicle.gd): one plain line per event, saved, capped, and its two pages in the mission log.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_chronicle.gd

var _failed := 0
var _main: Main


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var scratch := OS.get_user_data_dir().path_join("chronicle_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_main = await MpBoot.boot(self, 1, "home", scratch)
	_main.raid.process_mode = Node.PROCESS_MODE_DISABLED
	await _frames(2)
	_test_cap_and_days()
	await _test_events()
	await _test_pages()
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame
		await process_frame


func _texts() -> Array[String]:
	var out: Array[String] = []
	for r in _main.state.chronicle:
		out.append(r["text"] as String)
	return out


func _has(part: String) -> bool:
	return _texts().any(func(t: String) -> bool: return t.contains(part))


func _test_cap_and_days() -> void:
	var st := GameState.new_game(1)
	for i in Chronicle.CAP + 5:
		st.world_time = float(i)
		Chronicle.add(st, "line %d" % i)
	_check("at most 200 lines, newest last", st.chronicle.size() == 200 and (st.chronicle[0]["text"] as String) == "line 5"
			and (st.chronicle[-1]["text"] as String) == "line 204", str(st.chronicle.size()))
	_check("day 1 is the first 24 h", Chronicle.day(0.0) == 1 and Chronicle.day(86399.0) == 1 and Chronicle.day(86400.0) == 2)
	_check("clock within the day", Chronicle.clock(86400.0 + 3720.0) == "01:02", Chronicle.clock(86400.0 + 3720.0))
	var back := GameState.from_dict(JSON.parse_string(JSON.stringify(st.to_dict())) as Dictionary)
	_check("saved and loaded", back.chronicle.size() == 200 and (back.chronicle[-1]["text"] as String) == "line 204"
			and is_equal_approx(back.chronicle[-1]["t"] as float, 204.0))


func _test_events() -> void:
	var st := _main.state
	_main.events.nest_destroyed.emit(st.current_system, false)
	_check("nest", _has("Destroyed a pirate nest in %s" % st.galaxy.get_system(st.current_system).name), str(_texts()))
	_main.events.nest_destroyed.emit(st.current_system, true)
	_check("large nest", _has("Destroyed a large pirate nest"), str(_texts()))
	_check("an ambition reached has its line", _has("Reached: Destroy a pirate nest") or _poll_has("Reached: Destroy a pirate nest"), str(_texts()))
	_main.events.ship_built.emit("Copy", false)
	_check("ship built", _has("Built the Copy at your yard"), str(_texts()))
	# A hull bought at a yard, by the real path.
	st.credits = 1000000
	st.creative = true
	var bought := ""
	var where := ""
	for info in st.galaxy.systems:
		if bought != "":
			break
		for e in SystemContent.describe(info, st.galaxy).stations:
			if not HullMarket.open(e) or Trade.refusal(st, e) != "":
				continue
			for w in 600:
				if HullMarket.offers(st, e).is_empty() or HullMarket.pending(st, e) > 0:
					await process_frame
			for o in HullMarket.offers(st, e):
				if HullMarket.buy(st, e, o["key"] as String) == "":
					bought = st.hangar.back()["name"] as String
					where = Trade.station_title(st, e)
					break
			if bought != "":
				break
	HullMarket.settle()
	st.creative = false
	_check("ship bought, with names", bought != "" and _has("Bought the %s at %s" % [bought, where]), "%s / %s / %s" % [bought, where, _texts()])
	var snap: Dictionary = _main.save._ship_snapshot(_main.player)
	st.flown = {"id": 77, "name": "Old Mule", "debt": {}}
	_main.chronicle.poll()
	Hangar.lose(st, _main.player.grid, _main.player.voxel_size, Vector3.ZERO, 0, 100)
	_main.chronicle.poll()
	_main.chronicle.poll()
	_check("ship lost, once", _texts().count("Lost the Old Mule in %s" % st.galaxy.get_system(st.current_system).name) == 1, str(_texts()))
	_main.raid.wave_cleared.emit(1)
	_main.events.home_raid_resolved.emit({"win": true, "core_lost": false})
	_check("raid fought off, once", _texts().count("Fought off a raid on your station") == 1, str(_texts()))
	_main.events.home_raid_resolved.emit({"win": false, "core_lost": false})
	_check("raid lost", _has("Raiders hit your station"), str(_texts()))
	_main.raid.station_lost.emit()
	_check("station lost", _has("Your station was destroyed"), str(_texts()))
	_main.station.shipyard_level = 2
	_main.chronicle.poll()
	_check("yard level", _has("Shipyard level 2"), str(_texts()))
	var far := -1
	for info in st.galaxy.systems:
		if info.ring == 1:
			far = info.id
			break
	st.visit(far)
	_main.events.system_entered.emit(far)
	_check("first visit of a ring", _has("First time in ring 1: %s" % st.galaxy.get_system(far).name), str(_texts()))
	var n := st.chronicle.size()
	_main.events.system_entered.emit(far)
	_check("only the first time", st.chronicle.size() == n)


func _poll_has(part: String) -> bool:
	_main.chronicle.poll()
	return _has(part)


func _key(action: String) -> InputEventAction:
	var e := InputEventAction.new()
	e.action = action
	e.pressed = true
	return e


func _click(at: Vector2) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = true
	e.position = at
	_main.mission_log._gui_input(e)


func _test_pages() -> void:
	var log_ := _main.mission_log
	root.push_input(_key("mission_log"))
	_check("the log opens on missions, not modal", log_.visible and log_.page == MissionLog.Page.MISSIONS and not UiModal.is_open())
	await _frames(2)
	root.push_input(_key("log_page"))
	_check("next page: goals, with the mouse", log_.page == MissionLog.Page.GOALS and UiModal.top() == log_)
	await _frames(3)
	var box := log_.block()
	var view := log_.get_viewport_rect().size
	_check("goals fit the screen", box.end.x <= view.x and box.end.y <= view.y, "%s in %s" % [box, view])
	_check("and beside the station panel", not box.intersects(_main.station_panel.block()), "%s %s" % [box, _main.station_panel.block()])
	var rects := RecordsPage.goal_rects(box)
	_check("every goal has a row inside the page", rects.size() == Ambitions.list().size()
			and rects.values().all(func(r: Rect2) -> bool: return box.encloses(r)), str(rects.size()))
	_main.state.counters["pin"] = ""
	_click((rects["sell_10"] as Rect2).get_center())
	_check("a click pins the goal", (_main.state.counters.get("pin", "") as String) == "sell_10" and _main.chronicle.next_line.contains("Sell in 10"),
			_main.chronicle.next_line)
	var tabs := log_.tab_rects()
	_click(tabs[MissionLog.Page.CHRONICLE].get_center())
	_check("a click on the tab: chronicle", log_.page == MissionLog.Page.CHRONICLE)
	await _frames(2)
	_click(log_.tab_rects()[MissionLog.Page.MISSIONS].get_center())
	_check("back to missions: the mouse is free again", log_.page == MissionLog.Page.MISSIONS and not UiModal.is_open())
	root.push_input(_key("log_page"))
	root.push_input(_key("pause"))
	_check("Esc closes the log", not log_.visible and not UiModal.is_open())
	root.push_input(_key("log_page"))
	root.push_input(_key("mission_log"))
	_check("the log key closes it too", not log_.visible and not UiModal.is_open())
	_main.state.shared["v"] = 1
	root.push_input(_key("log_page"))
	_check("lasting world: no pages", not log_.visible)
	_main.state.shared.clear()
