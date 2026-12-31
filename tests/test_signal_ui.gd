extends SceneTree
## What the player sees of signals, relics and charts (docs/plan-sandbox-9-signals.md). `Main.signals` is stood in for by
## `Stand`, hung on Main as a meta.

var _failed := 0
var _scratch := ""
var _said: Array[String] = []


class Stand extends Node:
	signal seen(sig: Dictionary)
	signal finished(sig: Dictionary, what: Dictionary)
	signal spot_read(relic: Dictionary, spot: int, last: bool)
	var here := {}
	var marks: Array[Dictionary] = []

	func current() -> Dictionary:
		return here

	func spots() -> Array[Dictionary]:
		return marks


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_run.call_deferred()


func _check(name: String, ok: Variant, reason := "") -> void:
	var good := ok as bool
	if not good:
		_failed += 1
	print(("ok   " if good else "FAIL ") + name + ("" if good or reason == "" else " (%s)" % reason))


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


## The HUD draws with the screen's frames.
func _draws(n: int) -> void:
	for i in n:
		await process_frame


func _boot(state: GameState) -> Main:
	StartScreen.shown = true
	Main.boot_state = state
	SaveGame.dir_override = _scratch
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await _frames(4)
	return m


func _run() -> void:
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("signal_ui_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	_words()
	_rumour_rules()
	await _play()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _words() -> void:
	var sig := {"id": "g3_1", "system": 3, "kind": "box"}
	var cur := {"signal": sig, "relic": false, "seen": false, "pos": Vector3.ZERO, "text": "A recorder, still calling", "progress": -1.0}
	_check("unknown until close", SignalInfo.title(cur) == "Unknown signal" and SignalInfo.detail(cur) == "")
	cur["seen"] = true
	_check("then its kind and what there is to do", SignalInfo.title(cur) == "Black box" and SignalInfo.detail(cur) == "Stay within 150 m until it is read", SignalInfo.detail(cur))
	_check("no progress is nothing", SignalInfo.progress_text(cur) == "")
	cur["progress"] = 0.4
	_check("progress in percent", SignalInfo.progress_text(cur) == "40 %", SignalInfo.progress_text(cur))
	var relic := {"lines": ["one", "two", "three"] as Array[String], "read": 5, "found": false}
	_check("unread lines are dots, in the order of the story", SignalInfo.log_rows(relic) == (["one", "...", "three"] as Array[String]),
			str(SignalInfo.log_rows(relic)))
	relic["found"] = true
	_check("found: the whole log", SignalInfo.log_rows(relic) == (["one", "two", "three"] as Array[String]))
	var state := GameState.new_game(3)
	_check("no charts in a new game", SignalInfo.chart_rows(state).is_empty())
	Signals.add_piece(state)
	Signals.add_piece(state)
	var rows := SignalInfo.chart_rows(state)
	_check("an unfinished chart has no name", rows.size() == 1 and rows[0]["head"] == "Chart, 2 of 3 pieces", str(rows))
	Signals.add_piece(state)
	rows = SignalInfo.chart_rows(state)
	var name := Signals.RELICS[0]["name"] as String
	var all_names := Signals.RELICS.map(func(r: Dictionary) -> String: return r["name"] as String)
	_check("a finished one is named", rows.size() == 1 and (rows[0]["head"] as String).contains(", charted, in ")
			and all_names.any(func(n: String) -> bool: return (rows[0]["head"] as String).begins_with(n)), "%s %s" % [name, rows])
	var text := SignalInfo.finished_text(state, {"id": "g3_1", "kind": "cache"},
			{"credits": 900, "rep": 0, "faction": "", "item": "", "piece": {"relic": 0, "pieces": 2, "charted": false}})
	_check("what a signal gave is said", text.begins_with("Cache: ") and text.contains("900") and text.contains("chart piece 2 of 3"), text)
	var box := SignalInfo.finished_text(state, {"id": "g3_1", "kind": "box"}, {"item": Economy.SCAN_DATA})
	_check("a good by its name", box.ends_with(": Scan data"), box)
	_check("nothing given, nothing said", SignalInfo.finished_text(state, {"kind": "rock"}, {}) == "")
	var group := Ambitions.list().filter(func(d: Dictionary) -> bool: return d["group"] == "Discovery")
	_check("five goals of discovery", group.size() == 5, str(group.size()))


## An outpost of a faction with a rumour of a signal: [entry, row].
func _find_rumour(state: GameState) -> Array:
	for info in state.galaxy.systems:
		for e in SystemContent.describe(info, state.galaxy).stations:
			if (e["kind"] as int) == NpcStation.Kind.OUTPOST:
				var row := Signals.rumour(state, e)
				if row.get("kind", "") == "signal":
					return [e, row]
	return []


func _rumour_rules() -> void:
	var state := GameState.new_game(3)
	state.credits = 100000
	var got := _find_rumour(state)
	_check("an outpost has a rumour", not got.is_empty())
	if got.is_empty():
		return
	var entry := got[0] as Dictionary
	var row := got[1] as Dictionary
	Signals.finish(state, row["id"] as String)
	_check("gone before he bought it", Signals.buy_rumour(state, entry, row) == "That is old news by now" and state.credits == 100000)
	state = GameState.new_game(3)
	state.credits = 100000
	got = _find_rumour(state)
	entry = got[0]
	row = got[1]
	_check("bought as shown", Signals.buy_rumour(state, entry, row) == "" and state.credits == 100000 - (row["price"] as int)
			and (state.finds["rumours"] as Dictionary).get(str(row["system"]), "") == row["id"], str(state.finds))
	_check("once only", Signals.buy_rumour(state, entry, row) != "" and state.credits == 100000 - (row["price"] as int))


func _items(m: Main) -> Array:
	return m.scan.items(m).filter(func(it: Dictionary) -> bool: return (it["key"] as String).begins_with("signal:"))


func _play() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	m.raid.process_mode = Node.PROCESS_MODE_DISABLED
	m.events.notify.connect(func(text: String, _level: int, _action: String) -> void: _said.append(text))
	var st := m.state
	var target := -1
	for info in st.galaxy.systems:
		if not Signals.at(st, info.id).is_empty() and Signals.relic_at(st, info.id).is_empty():
			target = info.id
			break
	m.jump._begin(target, true, 0.05)
	for i in 3000:
		await physics_frame
		if m.jump.state == JumpController.State.IDLE and st.current_system == target:
			break
	await _frames(10)
	var sig := Signals.at(st, target)
	var at := sig["pos"] as Vector3
	m.player.global_position = at + Vector3(0, 100, 3000)
	m.player.linear_velocity = Vector3.ZERO
	m.player.reset_physics_interpolation()
	var stand := Stand.new()
	stand.here = {"signal": sig, "relic": false, "seen": false, "pos": at, "text": "", "progress": -1.0}
	_check("without Main.signals nothing is shown", _items(m).is_empty() or m.get(&"signals") != null)
	m.add_child(stand)
	m.set_meta(&"signals", stand)
	await _frames(70)
	var items := _items(m)
	_check("among the scan items", items.size() == 1 and items[0]["name"] == "Unknown signal", str(items))
	var item := items[0] as Dictionary
	_check("a course there ends beside it", (item["pos"] as Vector3).distance_to(at) > 60.0 and (item["aim"] as Vector3) == at)
	var info := "\n".join(m.system_map.item_lines(item, m))
	_check("its info lines", info.contains("Signal") and info.contains("fly there") and info.contains("Distance: ")
			and not info.contains("Stance"), info)
	m.nav.set_point(MapMath.K_STATION, item["key"] as String, item["pos"] as Vector3, item["name"] as String, target)
	stand.here["seen"] = true
	stand.here["text"] = "A recorder, still calling"
	stand.here["progress"] = 0.4
	await _draws(5)
	_check("the course takes the name", m.nav.label == _kind_name(sig), m.nav.label)
	_check("close by its text stands on screen", m.hud.signal_box.has_area(), str(m.hud.signal_box))
	_check("clear of the reticle", not m.hud.signal_box.has_point(m.hud.size * 0.5))
	_check("the log waits for a spot", m.hud.log_text == "")
	var relic := Signals.relics(st)[0]
	stand.spot_read.emit(relic, 1, false)
	await _draws(5)
	_check("the line of the spot is shown", m.hud.log_text == (relic["lines"] as Array[String])[1], m.hud.log_text)
	_check("calm and large, over nothing", m.hud.log_box.has_area() and not m.hud.log_box.has_point(m.hud.size * 0.5)
			and not m.hud.log_box.intersects(m.hud.signal_box), "%s %s" % [m.hud.log_box, m.hud.signal_box])
	m.hud._log_left = 0.01
	await _draws(10)
	_check("after its time it goes", m.hud.log_text == "")

	# Used up: counted, said, and no course is left to it.
	_said.clear()
	stand.finished.emit(sig, {"credits": 900, "rep": 0, "faction": "", "item": "", "piece": {}})
	stand.here = {}
	await _draws(5)
	_check("counted", (st.counters.get("signals", 0) as int) == 1, str(st.counters.get("signals")))
	_check("and said", _said.any(func(s: String) -> bool: return s.contains("900")), str(_said))
	_check("the first goal is met", Ambitions.done(st, "signal_1"))
	_check("the course is dropped", not m.nav.is_set(), m.nav.key)
	_check("gone from the list", _items(m).is_empty())

	# Rumour, chart and relic on the galaxy map.
	var all := Signals.relics(st)
	for i in 3:
		Signals.add_piece(st)
	var charted := Signals.relics(st).filter(func(r: Dictionary) -> bool: return r["charted"] as bool)[0] as Dictionary
	var other := all.filter(func(r: Dictionary) -> bool: return r["index"] != charted["index"])[0] as Dictionary
	for i in 3:
		(st.finds.get_or_add("read", {}) as Dictionary)[str(other["index"])] = 7
	(st.finds.get_or_add("relics", {}) as Dictionary)[str(other["index"])] = st.world_time
	var heard := -1
	for info2 in st.galaxy.systems:
		if info2.id != target and info2.id != charted["system"] and info2.id != other["system"] and not Signals.at(st, info2.id).is_empty():
			heard = info2.id
			break
	var told_id := Signals.at(st, heard)["id"] as String   # first: `at` prunes empty rows away
	(st.finds.get_or_add("rumours", {}) as Dictionary)[str(heard)] = told_id
	await _frames(80)
	var told := st.chronicle.filter(func(e: Dictionary) -> bool: return (e["text"] as String).begins_with("Found %s in " % other["name"]))
	_check("the chronicle keeps name and log", told.size() == 1 and (told[0]["text"] as String).contains((other["lines"] as Array[String])[2]), str(told))
	_check("and the finished chart", st.chronicle.any(func(e: Dictionary) -> bool: return (e["text"] as String).begins_with("Chart finished: ")))
	m.chronicle.poll()
	_check("told once", st.chronicle.filter(func(e: Dictionary) -> bool: return (e["text"] as String).begins_with("Found ")).size() == 1)
	_check("goals of chart and relic", Ambitions.done(st, "chart") and Ambitions.done(st, "relic_1") and not Ambitions.done(st, "relic_5"))
	m.galaxy_map.open()
	await _frames(70)
	var marks := m.galaxy_map.find_marks()
	_check("marked on the galaxy map", marks.size() == 3, str(marks))
	_check("rumour with its time", "\n".join(m.galaxy_map.system_lines(heard)).contains("Rumoured signal, "))
	_check("charted: something old", "\n".join(m.galaxy_map.system_lines(charted["system"] as int)).contains("Something old"))
	_check("found: its name", "\n".join(m.galaxy_map.system_lines(other["system"] as int)).contains("Old place: %s" % other["name"]))
	m.galaxy_map.close()

	# The mission log and the pages of goals and chronicle.
	m.mission_log.toggle()
	await _draws(3)
	var lines := m.mission_log.chart_lines()
	_check("charts in the mission log", lines.any(func(l: Dictionary) -> bool: return (l["text"] as String).contains("charted, in")), str(lines))
	var box := m.mission_log.block()
	_check("and inside its box", box.size.y >= 24.0 + MissionLog.CHART_HEAD_H + MissionLog.CHART_ROW_H * lines.size(), str(box))
	_check("long chronicle lines are wrapped", RecordsPage.chronicle_rows(st).size() > st.chronicle.size() + 3)
	m.mission_log.close()

	# The outpost's rumour in the station menu.
	st.credits = 100000
	var got := _find_rumour(st)
	m.station_menu.open_for(got[0]["id"] as String)
	m.station_menu._on_tab("Missions")
	await _frames(3)
	var texts := _texts(m.station_menu)
	_check("the outpost tells a rumour", texts.contains("Rumours") and texts.contains("Signal in "), texts.left(900))
	var buy := _button(m.station_menu, "Buy")
	_check("with a button", buy != null)
	if buy != null:
		buy.pressed.emit()
		await _frames(2)
		_check("bought", st.credits < 100000 and _texts(m.station_menu).contains("Nothing new to tell."), str(st.credits))
	m.station_menu.close()

	# The deep array.
	st.works.append({"id": "w1", "kind": "array", "system": st.current_system, "stage": GreatWorks.STAGES, "pos": [0, 0, 0]})
	var seen := DeepArray.contacts(st, m).filter(func(c: Dictionary) -> bool: return c["kind"] == "signal")
	_check("the deep array counts signals", not seen.is_empty() and seen[0]["text"] == "Unknown signal", str(seen.size()))
	m.queue_free()
	await _frames(3)


func _kind_name(sig: Dictionary) -> String:
	return SignalInfo.KIND_NAMES[sig["kind"]]


func _texts(n: Node) -> String:
	var out := ""
	if n is Label:
		out += (n as Label).text + "\n"
	elif n is Button:
		out += (n as Button).text + "\n"
	for c in n.get_children():
		if not c.is_queued_for_deletion():
			out += _texts(c)
	return out


func _button(n: Node, text: String) -> Button:
	if n is Button and (n as Button).text == text and not (n as Button).disabled:
		return n as Button
	for c in n.get_children():
		if c.is_queued_for_deletion():
			continue
		var b := _button(c, text)
		if b != null:
			return b
	return null
