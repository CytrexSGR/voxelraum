extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## "Opportunities" (docs/plan-sandbox-10-leads.md, T2): the page on made-up rows for `Leads`, its key, its place among the
## other screens and the goal line that points at it. Real Main scene.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_leads_page.gd

var _failed := 0
var _main: Main
var _page: LeadsPage
var _data: Dictionary = {}
var _went: Array[Dictionary] = []
var _said: Array[String] = []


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
	var scratch := OS.get_user_data_dir().path_join("leads_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_main = await MpBoot.boot(self, 1, "home", scratch)
	_main.raid.process_mode = Node.PROCESS_MODE_DISABLED
	_main.events.notify.connect(func(text: String, _level: int, _action: String) -> void: _said.append(text))
	_page = _main.leads_page
	_test_key()
	await _test_goal()
	await _test_gathering()
	LeadsPage.fake = func(_p: LeadsPage) -> Dictionary: return _data.duplicate(true)
	LeadsPage.fake_go = func(_m: Main, row: Dictionary) -> String:
		_went.append(row)
		return "Course set: %s" % row["place"]
	await _test_rows()
	await _test_filters()
	await _test_keyboard()
	await _test_mouse()
	await _test_refresh()
	await _test_firsts_and_empty()
	await _test_layout()
	await _test_pieces()
	await _test_other_screens()
	await _test_not_offered()
	LeadsPage.fake = Callable()
	LeadsPage.fake_go = Callable()
	await _test_real_go()
	await _test_frame_times()
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for _i in n:
		await physics_frame
		await process_frame


func _row(key: String, kind: String, group: String, score: float, gates := 0, pay := 5000, danger := 0, missing := "") -> Dictionary:
	return {"key": key, "kind": kind, "group": group, "title": "Title of " + key, "todo": "What to do about %s, in one sentence." % key,
		"system": _main.state.current_system + gates, "gates": gates, "place": "Place " + key, "pay": pay,
		"pay_text": "%d Cr" % pay if pay >= 0 else "Salvage and a relic part", "minutes": 12.0 if pay >= 0 else -1.0,
		"danger": danger, "missing": missing, "score": score, "nav": {"type": "station", "id": "x", "pos": Vector3.ZERO}}


func _first(key: String, system: int) -> Dictionary:
	return {"key": key, "title": "Try " + key, "why": "Good for something.", "cost_text": "From 400 Cr", "system": system,
		"gates": 0 if system < 0 else absi(system - _main.state.current_system), "place": "" if system < 0 else "Old Dock",
		"nav": {"type": "none", "id": "", "pos": Vector3.ZERO}}


## Twelve rows of every group, long texts among them.
func _fill() -> void:
	var rows: Array[Dictionary] = [
		_row("run1", "run", "Trade", 900.0, 3, 12400, 1), _row("sell1", "sell", "Trade", 800.0, 1),
		_row("con1", "contract", "Contracts", 700.0, 2, 8000, 2), _row("mis1", "mission", "Contracts", 600.0),
		_row("war1", "warlord", "Fight", 500.0, 4, 45000, 3, "needs a cruiser or larger"),
		_row("nest1", "nest", "Fight", 400.0, 2, -1, 2), _row("sig1", "signal", "Find", 300.0, 0, -1, 1),
		_row("chart1", "chart", "Find", 250.0, 5, -1, 0, "needs a frigate or larger"), _row("hull1", "hull", "Find", 200.0, 1, -1),
		_row("site1", "site", "Build", 150.0, 2, 9600, 0, "needs 40 free hold"), _row("work1", "work", "Build", 100.0, 0, -1),
		_row("cap1", "captain", "Build", 50.0, 0, -1),
	]
	rows[0]["title"] = "400 Quantum processors to the Shipwrights Trade post at Upper Meridian Reach Delta"
	rows[0]["todo"] = "Buy 400 Quantum processors at the Home station of the Free Miners and sell them at Upper Meridian Reach."
	rows[4]["title"] = "Warlord Ysolde the Unforgiving of the Outer Lanes, last seen at Hollow Crown"
	rows[5]["pay_text"] = "Salvage, iridium ore and whatever the last raid left behind"
	rows[4]["missing"] = "needs a cruiser or larger and somebody who still wants to fly with you"
	# A row of this system with nothing to set a course to: no "Go".
	rows[10]["nav"] = {"type": "none", "id": "", "pos": Vector3.ZERO}
	_data = {"rows": rows, "firsts": [_first("captain", _main.state.current_system + 1), _first("outpost", _main.state.current_system),
		_first("rumour", -1)]}


func _open() -> void:
	_page.close()
	_went.clear()
	_said.clear()
	_page.toggle()
	await _frames(4)


func _tap(code: Key) -> void:
	for down: bool in [true, false]:
		var e := InputEventKey.new()
		e.keycode = code
		e.physical_keycode = code
		e.pressed = down
		root.push_input(e)
	await _frames(2)


func _press_leads() -> void:
	await _tap(InputSetup.primary("leads") as Key)


func _click(c: Control) -> void:
	var at := c.get_global_rect().get_center()
	var move := InputEventMouseMotion.new()
	move.position = at
	move.global_position = at
	root.push_input(move, true)
	for down: bool in [true, false]:
		var e := InputEventMouseButton.new()
		e.button_index = MOUSE_BUTTON_LEFT
		e.position = at
		e.global_position = at
		e.pressed = down
		root.push_input(e, true)
	await _frames(2)


func _text(n: Node) -> String:
	if n is CanvasItem and not (n as CanvasItem).visible:
		return ""
	var out := ""
	if n is Label:
		out = (n as Label).text + "\n"
	elif n is Button:
		out = (n as Button).text + "\n"
	for c in n.get_children():
		out += _text(c)
	return out


func _keys() -> Array[String]:
	var out: Array[String] = []
	for r in _page.rows_shown():
		out.append(r["key"] as String)
	return out


## The key of the only call of "Go", "" when there was none or more.
func _called() -> String:
	return _went[0]["key"] as String if _went.size() == 1 else ""


func _find(n: Node, called: String) -> Node:
	return n.find_child(called, true, false)


func _colour_of(n: Node, part: String) -> Color:
	for l in n.find_children("*", "Label", true, false):
		if (l as Label).text.contains(part):
			return (l as Label).modulate
	return Color.TRANSPARENT


func _test_key() -> void:
	_check("key: leads is bound", InputMap.has_action("leads") and InputSetup.primary("leads") != 0)
	_check("key: it shares nothing in flight", InputSetup.clash("leads", InputSetup.primary("leads")) == "",
			InputSetup.clash("leads", InputSetup.primary("leads")))
	_check("key: G stays the drones, the box tool and the price layer", InputSetup.primary("hangar_mode") == KEY_G
			and InputSetup.primary("build_tool_box") == KEY_G)
	var list := ""
	for column in KeyHelp.columns():
		for r: Array in column:
			list += "%s=%s\n" % [r[1], r[0]]
	_check("key: the key list names it", list.contains("Opportunities=%s" % InputSetup.label("leads")), list)
	_check("key: the key list still fits", Rect2(0, 0, 1920, 1080).encloses(KeyHelp.box(Vector2(1920, 1080))))
	InputSetup.world = true
	_check("key: not listed in the lasting world", not InputSetup.listed("leads"))
	InputSetup.world = false


func _test_goal() -> void:
	var st := _main.state
	var last := Goals.STEPS.size() - 1
	_check("goal: the last step points at the page", Goals.STEPS[last] == "Press {leads} to see what pays near you", Goals.STEPS[last])
	st.goal_step = last
	var line := Goals.next_line(_main)
	_check("goal: shown until the page was open", line == "Next: Press %s to see what pays near you" % InputSetup.label("leads"), line)
	await _press_leads()
	_check("key: opens the page", _page.visible and UiModal.top() == _page)
	_check("goal: opening is counted", st.counters.has("leads_seen"), str(st.counters))
	_check("goal: done then", Goals.next_line(_main) == "" and st.goal_step == Goals.STEPS.size(), Goals.next_line(_main))
	await _press_leads()
	_check("key: closes the page", not _page.visible and not UiModal.is_open())
	var back := GameState.from_dict(st.to_dict())
	_check("goal: saved", back.counters.has("leads_seen"))


## Without made-up data: the page asks `Leads` piece by piece and says so until it has everything.
func _test_gathering() -> void:
	_page.toggle()
	_check("gathering: says it is looking", _page.visible and not _page.looked() and _text(_page).contains("Looking around ..."),
			_text(_page))
	var frames := 0
	while not _page.looked() and frames < 90:
		await _frames(1)
		frames += 1
	await _frames(2)
	_check("gathering: done within 60 frames", _page.looked() and frames <= 60, str(frames))
	_check("gathering: the line is gone", not _text(_page).contains("Looking around"), _text(_page))
	_page.close()


func _test_rows() -> void:
	_fill()
	await _open()
	_check("rows: all twelve, best first", _keys().size() == 12 and _keys()[0] == "run1" and _keys()[8] == "cap1", str(_keys()))
	_check("rows: what cannot be done now stands below", _keys().slice(9) == ["war1", "chart1", "site1"], str(_keys()))
	var run := _page.row_node("run1")
	var t := _text(run)
	_check("rows: title, what to do, place, gates, pay, time and danger", t.contains("400 Quantum processors")
			and t.contains("Buy 400 Quantum processors") and t.contains("Place run1") and t.contains("3 gates") and t.contains("12400 Cr")
			and t.contains("about 12 min") and t.contains("through pirate space"), t)
	_check("rows: this system is here", _text(_page.row_node("mis1")).contains("here"), _text(_page.row_node("mis1")))
	_check("rows: one gate", _text(_page.row_node("sell1")).contains("1 gate\n"), _text(_page.row_node("sell1")))
	_check("rows: danger in words", _text(_page.row_node("sell1")).contains("calm")
			and _text(_page.row_node("sig1")).contains("a fight") and _text(_page.row_node("con1")).contains("hard for this ship")
			and _text(_page.row_node("war1")).contains("too strong for this ship"))
	_check("rows: danger has its colour", _colour_of(_page.row_node("war1"), "too strong") == LeadsPage.DANGER_COL[3]
			and _colour_of(_page.row_node("sell1"), "calm") == LeadsPage.DANGER_COL[0])
	var missing := _colour_of(_page.row_node("site1"), "Needs 40 free hold")
	_check("rows: what is missing, in yellow", missing == LeadsPage.COL_MISSING, str(missing))
	var nest := _text(_page.row_node("nest1"))
	_check("rows: words where there is no number, no time", nest.contains("Salvage, iridium ore") and not nest.contains("min"), nest)
	_check("rows: a stripe per group", (_find(run, "Stripe") as ColorRect).color == LeadsPage.GROUP_COL["Trade"]
			and (_find(_page.row_node("war1"), "Stripe") as ColorRect).color == LeadsPage.GROUP_COL["Fight"])
	_page.close()


func _test_filters() -> void:
	_fill()
	await _open()
	var want := {"All": 12, "Trade": 2, "Contracts": 2, "Fight": 2, "Find": 3, "Build": 3}
	for g: String in want:
		var b := _find(_page, "Filter_" + g) as Button
		_check("filter %s: with its number" % g, b.text == "%s (%d)" % ["Best" if g == "All" else g, want[g]], b.text)
	await _click(_find(_page, "Filter_Find") as Button)
	_check("filter: a click shows the group", _keys() == ["sig1", "hull1", "chart1"] and (_find(_page, "Filter_Find") as Button).button_pressed, str(_keys()))
	await _tap(KEY_RIGHT)
	_check("filter: right goes on", _keys() == ["work1", "cap1", "site1"], str(_keys()))
	await _tap(KEY_LEFT)
	await _tap(KEY_LEFT)
	_check("filter: left goes back", _keys() == ["nest1", "war1"], str(_keys()))
	await _click(_find(_page, "Filter_All") as Button)
	_check("filter: all again", _keys().size() == 12)
	_page.close()


func _test_keyboard() -> void:
	_fill()
	await _open()
	_check("keyboard: the best is chosen", _page.selected_key() == "run1", _page.selected_key())
	await _tap(KEY_DOWN)
	await _tap(KEY_DOWN)
	await _tap(KEY_UP)
	_check("keyboard: up and down choose", _page.selected_key() == "sell1", _page.selected_key())
	await _tap(KEY_ENTER)
	_check("keyboard: Enter goes", _called() == "sell1", str(_went))
	_check("keyboard: and closes", not _page.visible and not UiModal.is_open())
	_check("keyboard: the notice is shown", _said == ["Course set: Place sell1"], str(_said))
	await _open()
	await _tap(KEY_UP)
	_check("keyboard: up at the top stays", _page.selected_key() == "run1", _page.selected_key())
	for _i in 30:
		await _tap(KEY_DOWN)
	_check("keyboard: down ends at the last offer to try", _page.selected_key() == "first:outpost", _page.selected_key())
	await _tap(KEY_UP)
	await _tap(KEY_UP)
	_check("keyboard: and comes back to the list", _page.selected_key() == "site1", _page.selected_key())
	var sc := _find(_page, "Scroll") as ScrollContainer
	_check("keyboard: the chosen row is in sight", sc.get_global_rect().grow(1.0).encloses(_page.row_node("site1").get_global_rect()),
			"%s %s" % [sc.get_global_rect(), _page.row_node("site1").get_global_rect()])
	await _tap(KEY_ESCAPE)
	_check("keyboard: Esc closes and nothing is called", not _page.visible and _went.is_empty())
	_check("keyboard: and no pause menu opened", not paused)


func _test_mouse() -> void:
	_fill()
	await _open()
	await _click(_page.row_node("con1"))
	_check("mouse: a click on a row chooses it", _page.selected_key() == "con1" and _went.is_empty(), _page.selected_key())
	_check("go: none where a course cannot be set", _page.go_button("work1") == null and _page.go_button("mis1") != null)
	await _click(_page.go_button("mis1"))
	_check("mouse: Go calls with its row and closes", _called() == "mis1" and not _page.visible, str(_went))
	await _open()
	await _click(_find(_page, "Close") as Button)
	_check("mouse: Close closes", not _page.visible and not UiModal.is_open() and _went.is_empty())


func _test_refresh() -> void:
	_fill()
	await _open()
	for _i in 11:
		await _tap(KEY_DOWN)
	var sc := _find(_page, "Scroll") as ScrollContainer
	var at := sc.scroll_vertical
	var key := _page.selected_key()
	_check("refresh: scrolled down to begin with", at > 0, str(at))
	var rows := _data["rows"] as Array
	(rows[0] as Dictionary)["pay_text"] = "999 Cr"
	(rows[0] as Dictionary)["score"] = 10.0   # it moves to the end
	_page._age = LeadsPage.REFRESH_S
	await _frames(6)
	_check("refresh: the new numbers", _text(_page).contains("999 Cr") and _keys()[8] == "run1", str(_keys()))
	_check("refresh: the choice stays", _page.selected_key() == key, "%s %s" % [_page.selected_key(), key])
	_check("refresh: the scroll position stays", sc.scroll_vertical == at, "%d -> %d" % [at, sc.scroll_vertical])
	var node := _page.row_node(key)
	_page._age = LeadsPage.REFRESH_S
	await _frames(3)
	_check("refresh: nothing changed, nothing is rebuilt", is_instance_valid(node) and _page.row_node(key) == node)
	rows.remove_at(rows.find_custom(func(r: Variant) -> bool: return (r as Dictionary)["key"] == key))
	_page._age = LeadsPage.REFRESH_S
	await _frames(4)
	_check("refresh: a lead that is gone leaves a choice", _page.selected_key() != "" and _keys().size() == 11, _page.selected_key())
	_page.close()


func _test_firsts_and_empty() -> void:
	_fill()
	await _open()
	var t := _text(_page)
	_check("not tried: the block with what, why, cost and place", t.contains("Not tried yet") and t.contains("Try captain")
			and t.contains("Good for something.") and t.contains("From 400 Cr") and t.contains("Old Dock"), t)
	_check("not tried: no Go without a place", _page.go_button("first:rumour") == null and _page.go_button("first:captain") != null)
	_data["firsts"] = [_first("rumour", -1)]
	(_data["firsts"] as Array)[0]["place"] = "any outpost"
	await _open()
	_check("not tried: without a known place it says where to look", _text(_page.row_node("first:rumour")).contains("any outpost"),
			_text(_page))
	_fill()
	await _open()
	await _click(_page.go_button("first:captain"))
	_check("not tried: Go goes there", _called() == "captain" and not _page.visible, str(_went))
	# `Leads.go` takes a row: what it gets for a thing not tried has every field of one.
	var lacking := _row("x", "run", "Trade", 0.0).keys().filter(func(k: Variant) -> bool: return not _went[0].has(k))
	_check("not tried: Go gets a whole row", _went.size() == 1 and lacking.is_empty(), "lacks %s" % str(lacking))
	_data = {"rows": [] as Array[Dictionary], "firsts": [] as Array[Dictionary]}
	await _open()
	t = _text(_page)
	_check("empty: one sentence", t.contains(LeadsPage.EMPTY_ALL) and not t.contains("Looking around"), t)
	_check("empty: no block of things not tried", not t.contains("Not tried yet"), t)
	await _click(_find(_page, "Filter_Trade") as Button)
	_check("empty: a group says so", _text(_page).contains(LeadsPage.EMPTY_GROUP % "Trade"), _text(_page))
	await _tap(KEY_ENTER)
	_check("empty: Enter does nothing", _page.visible and _went.is_empty())
	_data = {}
	await _open()
	_check("looking: until the rows are there", _text(_page).contains("Looking around ...") and not _page.looked(), _text(_page))
	_page.close()


## Labels keep their text: none is squeezed below what it needs, nothing lies outside the panel, and at the top of the
## list no row is cut in two.
func _test_layout() -> void:
	_fill()
	for win: Vector2i in [Vector2i(1280, 720), Vector2i(1920, 1080)]:
		root.size = win
		await _open()
		await _frames(4)
		var view := _page.get_viewport_rect()
		var panel := (_find(_page, "Panel") as Control).get_global_rect()
		_check("%s: the panel is on the screen" % win, view.encloses(panel), "%s in %s" % [panel, view])
		var cut: Array[String] = []
		var sc := _find(_page, "Scroll") as ScrollContainer
		for n in _page.find_children("*", "Label", true, false) + _page.find_children("*", "Button", true, false):
			var c := n as Control
			if not c.is_visible_in_tree():
				continue
			var need := c.get_combined_minimum_size()
			if c.size.x + 0.5 < need.x or c.size.y + 0.5 < need.y:
				cut.append("%s %s < %s" % [c.name, c.size, need])
			var r := c.get_global_rect()
			if r.position.x < panel.position.x - 0.5 or r.end.x > panel.end.x + 0.5:
				cut.append("%s outside sideways %s" % [c.name, r])
			if not sc.is_ancestor_of(c) and (r.position.y < panel.position.y - 0.5 or r.end.y > panel.end.y + 0.5):
				cut.append("%s outside %s" % [c.name, r])
		_check("%s: no line is cut" % win, cut.is_empty(), "\n  " + "\n  ".join(cut))
		var box := sc.get_global_rect()
		var halved: Array[String] = []
		var whole := 0
		for key: String in _keys():
			var r := _page.row_node(key).get_global_rect()
			if r.end.y <= box.end.y + 0.5:
				whole += 1
			elif r.position.y < box.end.y - 0.5:
				halved.append("%s %s %s" % [key, r, box])
		_check("%s: no row is cut at the fold" % win, halved.is_empty(), str(halved))
		_check("%s: at least nine rows at once, even with long texts" % win, whole >= 9, str(whole))
		if whole < 12:
			_check("%s: says how many more there are" % win, _text(_page).contains("%d more below" % (12 - whole)), _text(_page))
		_page.close()


func _test_other_screens() -> void:
	_fill()
	_page.close()
	_main.galaxy_map.toggle()
	await _frames(2)
	await _press_leads()
	_check("others: not over the galaxy map", not _page.visible and UiModal.top() == _main.galaxy_map)
	await _tap(KEY_G)
	_check("others: G on the map is not ours", not _page.visible and UiModal.top() == _main.galaxy_map)
	_main.galaxy_map.close()
	_main.player.global_position = _main.station.global_position + Vector3(0, 25, 0)
	_main.player.linear_velocity = Vector3.ZERO
	await _frames(5)
	_check("others: docked at home", _main.docked_at == "home", _main.docked_at)
	_main.station_menu.open_for("home")
	await _frames(2)
	await _press_leads()
	_check("others: the station menu keeps its keys", not _page.visible and UiModal.top() == _main.station_menu)
	_main.station_menu.close()
	await _press_leads()
	_check("others: at the dock it opens", _page.visible)
	await _tap(InputSetup.primary("station_menu") as Key)
	await _tap(InputSetup.primary("galaxy_map") as Key)
	await _tap(InputSetup.primary("system_map") as Key)
	_check("others: no other screen opens over it", UiModal.top() == _page and not _main.station_menu.visible
			and not _main.galaxy_map.visible and not _main.system_map.visible)
	_check("others: attack warnings show over it", _main.hud.covered())
	_page.close()
	_main.build.enter()
	await _frames(3)
	await _press_leads()
	_check("others: not in build mode", not _page.visible and _main.build.active)
	await _tap(KEY_G)
	_check("others: G is still the box tool there", _main.build.tool == BuildMode.Tool.BOX, str(_main.build.tool))
	_main.build.leave()
	await _frames(3)


func _test_not_offered() -> void:
	_main.set_meta(StationMatch.LATCH, true)
	await _press_leads()
	_check("not offered: nothing in a match", not _page.visible and not UiModal.is_open())
	_main.remove_meta(StationMatch.LATCH)
	_main.state.shared["v"] = 1
	await _press_leads()
	_check("not offered: nothing in the lasting world", not _page.visible)
	var st := _main.state
	var step := st.goal_step
	st.goal_step = Goals.STEPS.size() - 1
	st.counters.erase("leads_seen")
	_check("not offered: no goal line there", Goals.next_line(_main) == "", Goals.next_line(_main))
	st.shared.erase("v")
	st.goal_step = step


## Without the stand-in for the call: a lead in another system sets the route.
func _test_real_go() -> void:
	var there := _main.state.current_system
	for l in _main.state.galaxy.links:
		if l["a"] == there:
			there = l["b"] as int
		elif l["b"] == there:
			there = l["a"] as int
		if there != _main.state.current_system:
			break
	_main.state.visited.append(there)
	_main.state.route_target = -1
	var row := _row("away", "run", "Trade", 1.0)
	row["system"] = there
	row["gates"] = 1
	_data = {"rows": [row] as Array[Dictionary], "firsts": [] as Array[Dictionary]}
	LeadsPage.fake = func(_p: LeadsPage) -> Dictionary: return _data.duplicate(true)
	await _open()
	await _click(_page.go_button("away"))
	_check("go: a lead elsewhere sets the route", _main.state.route_target == there and not _page.visible,
			"%d %d" % [_main.state.route_target, there])
	_check("go: and says so", _said.size() == 1 and _said[0] != "", str(_said))
	LeadsPage.fake = Callable()


## Rows that are filled now.
func _filled() -> int:
	return _keys().filter(func(k: String) -> bool: return _page.row_node(k) != null).size()


## A long list is filled over several frames, and its boxes are kept from one filling to the next.
func _test_pieces() -> void:
	_fill()
	_page.close()
	_page.toggle()
	var at_once := _filled()
	_check("pieces: not all rows in one frame", at_once <= LeadsPage.ROWS_PER_FRAME, str(at_once))
	var most := 0
	var before := at_once
	for i in 8:
		await process_frame
		most = maxi(most, _filled() - before)
		before = _filled()
	_check("pieces: a few a frame until all are there", before == 12 and most <= LeadsPage.ROWS_PER_FRAME, "%d rows, %d at most" % [before, most])
	var top := _page.row_node("run1")
	var boxes := _page.find_children("*", "PanelContainer", true, false).size()
	for r: Dictionary in _data["rows"] as Array:
		r["title"] = "New " + (r["title"] as String)
	_page._age = LeadsPage.REFRESH_S
	await _frames(8)
	_check("pieces: a changed list keeps its boxes", _page.row_node("run1") == top and _text(top).contains("New ")
			and _page.find_children("*", "PanelContainer", true, false).size() == boxes, _text(top))
	await _click(_find(_page, "Filter_Find") as Button)
	await _frames(4)
	_check("pieces: fewer rows, the others are put away", _filled() == 3 and not _text(_page).contains("Title of run1")
			and _page.row_node("run1") == null, _text(_page))
	await _click(_find(_page, "Filter_All") as Button)
	await _frames(4)
	_check("pieces: and come back", _filled() == 12 and _page.row_node("run1") != null and _page.go_button("run1") != null)
	await _click(_page.go_button("run1"))
	_check("pieces: a kept Go goes to its row", _called() == "run1", str(_went))


## The real page in the real game: no frame of opening it, of keeping it open or of looking again is long.
func _test_frame_times() -> void:
	var limit := TimingCalib.limit(12.0)
	var best := INF
	for turn in 3:
		_page.close()
		await _frames(30)
		var last := Time.get_ticks_usec()
		var worst := 0.0
		_page.toggle()
		for i in 150:
			if i == 90:
				_page._age = LeadsPage.REFRESH_S
			await process_frame
			var now := Time.get_ticks_usec()
			worst = maxf(worst, (now - last) / 1000.0)
			last = now
		best = minf(best, worst)
	_check("frame time: opening and looking again, no frame above %.1f ms" % limit, _page.looked() and best <= limit, "%.1f ms" % best)
	_page.close()
