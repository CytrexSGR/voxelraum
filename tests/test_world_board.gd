extends SceneTree
## Lane F of docs/plan-server.md (section 5): the world board (F8), markers, the first message, news on entry.
## Run: tools/slot_godot.sh --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_world_board.gd
## Headless: nothing here shows what the screen looks like.

const HZ := 60
const ADA := "agent:ada"
const BO := "agent:bo"

var _failed := 0
var _main: Main
var _w: SharedWorld
var _board: CanvasLayer
var _scratch := ""
var _toasts: Array[String] = []


func _check(what: String, ok: Variant, detail := "") -> void:
	var good := ok as bool
	print("PASS " if good else "FAIL ", what, "" if detail == "" else ": " + detail)
	if not good:
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	_scratch = OS.get_user_data_dir().path_join("test_world_board")
	DirAccess.make_dir_recursive_absolute(_scratch)
	root.size = Vector2i(1920, 1080)   # headless opens a square window
	await _boot()
	if _board != null:
		await _welcome()
		await _closed_and_open()
		await _rows()
		await _held_press()
		await _buttons()
		await _covering()
		await _markers()
		await _waits()
		await _entry_news()
	print("failed: ", _failed)
	if _main != null:
		await MpBoot.free_main(_main)
	quit(1 if _failed > 0 else 0)


func _boot() -> void:
	StartScreen.shown = true
	Main.boot_state = SharedWorld.new_state(1)
	SaveGame.dir_override = _scratch
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await _frames(10)
	_w = SharedWorld.of(_main)
	if _w == null:
		_check("world: SharedWorld is there", false)
		return
	_main.events.notify.connect(func(text: String, _level: int, _action: String) -> void: _toasts.append(text))
	for pair: Array in [[ADA, "Ada\nof the very longest and tiresome name", "resident"], [BO, "Bo", "resident"]]:
		var seat := _main.seats.add_seat(pair[0] as String, PlayerSession.Kind.AGENT, pair[1] as String)
		seat.role = pair[2] as String
		seat.connected = true
	await _frames(HZ)
	_board = WorldBoard.make(_w)
	_check("make gives a board", _board != null)
	if _board != null:
		_w.add_child(_board)
		await _frames(5)


## A new world says once who lives here and how to open the board.
func _welcome() -> void:
	await _frames(5 * HZ)
	var said := _toasts.filter(func(t: String) -> bool: return t.begins_with("Neighbours: "))
	_check("first entry: one message", said.size() == 1, str(_toasts))
	var text := "" if said.is_empty() else said[0] as String
	_check("first entry: it names the neighbours and F8", text.contains("Ada") and text.contains("Bo") and text.contains("F8"), text)


func _closed_and_open() -> void:
	_check("closed at the start", not _board.visible and not UiModal.is_open())
	_check("F8 is an action", InputMap.has_action("world_board"))
	_press_action("world_board")
	await _frames(5)
	_check("F8 opens it as a modal", _board.visible and UiModal.top() == _board)
	_press_action("pause")
	await _frames(5)
	_check("Esc closes it, the game does not pause", not _board.visible and not UiModal.is_open() and not paused)
	_press_action("world_board")
	await _frames(5)


func _rows() -> void:
	var text := _text()
	_check("who is here", text.contains("You") and text.contains("Bo"), text.left(200))
	var name_label := _board.find_child("Name_agent_ada", true, false) as Label
	_check("names are cleaned and cut", name_label != null and not name_label.text.contains("\n") and name_label.text.length() <= 24
		and name_label.text.begins_with("Ada"), "-" if name_label == null else name_label.text)
	# This name is cut right after a space: no gap may be left behind it.
	_check("no space left at the cut", name_label != null and name_label.text == name_label.text.strip_edges(),
		"-" if name_label == null else "'%s'" % name_label.text)
	for errand: String in ["mine", "guard", "rest"]:
		_check("button " + errand, _board.find_child("Errand_agent_ada_" + errand, true, false) is Button)
	_check("none for him", _board.find_child("Errand_local_mine", true, false) == null)
	for i in 8:
		_w.call("_add_news", "agent:n%d" % i, "delivery", 10.0 + i, Economy.IRON_ORE)
	await _frames(HZ)
	var news := _board.find_child("News", true, false)
	_check("five news rows at most", news != null and news.get_child_count() == 5, "-" if news == null else str(news.get_child_count()))
	_w.realm(BO).tally[Economy.IRON_ORE] = 340.0
	await _frames(HZ)
	_check("tallies", _text().contains("340") and _text().to_lower().contains("iron"), _text().left(400))
	# Geometry only. `canvas_items` stretch lays 2560x1440 out like 1920x1080.
	for item: String in Economy.ORE_ITEM.values() + [Economy.STEEL]:
		_w.realm(BO).tally[item] = 99999.0
	await _frames(HZ)
	var panel := _board.find_child("BoardPanel", true, false) as Control
	var screen := root.get_visible_rect()
	_check("full tallies stay on the screen", panel != null and screen.size.y == 1080.0 and panel.size.x <= WorldBoard.WIDTH + 1.0
		and screen.encloses(panel.get_global_rect()), "-" if panel == null else "%s in %s" % [str(panel.get_global_rect()), str(screen)])


## The rows are rebuilt when something changed, and a miner at work changes the ore every half second: not under a held
## button, else the click is lost.
func _held_press() -> void:
	var b := _board.find_child("Errand_agent_ada_rest", true, false) as Button
	var at := b.get_global_rect().get_center()
	_mouse(at, true)
	await _frames(5)
	_w.realm(BO).tally["eisenerz"] = 777.0
	await _frames(HZ)
	_mouse(at, false)
	await _frames(5)
	_check("held press: it reaches the neighbour", _w.realm(ADA).asked.get("do") == "rest", str(_w.realm(ADA).asked))
	await _frames(HZ)
	_check("held press: the change shows afterwards", _text().contains("777"), _text().left(400))


func _mouse(at: Vector2, down: bool) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = down
	e.position = at
	e.global_position = at
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func _buttons() -> void:
	var b := _board.find_child("Errand_agent_ada_guard", true, false) as Button
	if b == null:
		return
	b.pressed.emit()
	await _frames(HZ)
	var told := false
	for ev: Dictionary in Observer.of(_main).events_since(ADA, 0):
		if ev.get("k") == "errand" and ev.get("do") == "guard":
			told = true
	_check("a press reaches the neighbour", told and _w.realm(ADA).asked.get("do") == "guard")
	# A resident in a frigate guards (docs/plan-server.md, lane E): no button that would do nothing.
	var was := _w.realm(BO).ship.get("class", "") as String
	_w.realm(BO).ship["class"] = "frigate"
	await _frames(HZ)
	var dig := _board.find_child("Errand_agent_bo_mine", true, false) as Button
	var other := _board.find_child("Errand_agent_bo_guard", true, false) as Button
	_check("no mine button for a frigate neighbour", dig != null and dig.disabled and other != null and not other.disabled)
	_check("nor the order", not _w.ask(BO, "mine").ok and _w.realm(BO).asked.get("do") != "mine", str(_w.realm(BO).asked))
	_w.realm(BO).ship["class"] = was
	await _frames(HZ)
	dig = _board.find_child("Errand_agent_bo_mine", true, false) as Button
	_check("a miner has it", was == "miner" and dig != null and not dig.disabled, was)
	var raid := _board.find_child("CallRaid", true, false) as Button
	_check("a raid can be called", raid != null and not raid.disabled)
	if raid != null:
		raid.pressed.emit()
		await _frames(2)
		_check("it calls", _main.raid.phase == RaidDirector.Phase.WARNING, str(_main.raid.phase))
		await _frames(HZ)
		raid = _board.find_child("CallRaid", true, false) as Button
		_check("not while one comes", raid != null and raid.disabled)
		_main.raid._revive()   # calm again for the rest of this script
	var sw := _board.find_child("DeputySwitch", true, false) as CheckButton
	_check("the deputy's switch", sw != null and sw.button_pressed)
	if sw != null:
		sw.button_pressed = false
		await _frames(HZ)
		_check("switch off takes the rights", not _w.deputy_rights)
		sw = _board.find_child("DeputySwitch", true, false) as CheckButton
		_check("the board shows it off", sw != null and not sw.button_pressed)
		if sw != null:
			sw.button_pressed = true
			await _frames(HZ)
			_check("and on again", _w.deputy_rights)


func _covering() -> void:
	paused = true
	await _frames_idle(3)
	_check("hidden under the pause menu", not _board.visible)
	paused = false
	await _frames_idle(3)
	_check("back after it", _board.visible)
	_main.hud.show_warning("RAID WARNING TEST", 5.0)
	await _frames(HZ)
	_check("a raid warning is on the board", _text().contains("RAID WARNING TEST"))
	_press_action("world_board")
	await _frames(5)
	_check("F8 closes", not _board.visible and not UiModal.is_open())
	_main.build.active = true
	_press_action("world_board")
	await _frames(5)
	_check("not in build mode", not _board.visible and not UiModal.is_open())
	_main.build.active = false


## In flight a neighbour's marker carries its name and what it does; other ships keep class and faction.
func _markers() -> void:
	var seat := _main.seats.get_seat(BO)
	if seat.ship == null:
		_check("marker: a ship", false)
		return
	var label := _main.hud.npc_label(_main, seat.ship)
	_check("marker: name and activity", label.begins_with("Bo · "), label)
	var other := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(0, 900, 0)))
	await _frames(2)
	_check("marker: another ship as before", not _main.hud.npc_label(_main, other).contains("·"), _main.hud.npc_label(_main, other))
	other.queue_free()
	_check("one row says who is what", (_board.find_child("Role_agent_bo", true, false) as Label) != null
		and (_board.find_child("Role_agent_bo", true, false) as Label).text.contains("mines"))


## A neighbour that may not mine: the row says why, the button does not stay down.
func _waits() -> void:
	var r := _w.realm(BO)
	var before := r.quota.duplicate()
	r.asked = {}
	r.quota = {"from": _main.state.world_time, "units": 100000.0}
	_press_action("world_board")
	await _frames(HZ)
	var why := _w.rocks().refusal(r)
	var wait := _board.find_child("Wait_agent_bo", true, false) as Label
	_check("row: why it does not mine", why != "" and wait != null and wait.text == why, "-" if wait == null else wait.text)
	var b := _board.find_child("Errand_agent_bo_mine", true, false) as Button
	if b != null:
		b.pressed.emit()
		await _frames(HZ)
		b = _board.find_child("Errand_agent_bo_mine", true, false) as Button
	_check("row: the Mine button does not stay down", b != null and not b.button_pressed and r.asked.is_empty(), str(r.asked))
	var status := _text()
	_check("row: the refusal is said", status.contains(why), status.left(300))
	r.quota = before
	await _frames(HZ)
	wait = _board.find_child("Wait_agent_bo", true, false) as Label
	_check("row: no reason once it may", wait == null or not wait.visible or wait.text == "")
	_press_action("world_board")
	await _frames(5)


## A second board over a world with news from before this session says it once.
func _entry_news() -> void:
	_toasts.clear()
	_w.entry_since = 1.0
	var again := WorldBoard.make(_w)
	_w.add_child(again)
	await _frames(HZ)
	# Toasts stack newest on top, so the heading is said last.
	_check("news on entry", not _toasts.is_empty() and _toasts[_toasts.size() - 1].begins_with("While you were away")
		and _toasts.size() <= 4, str(_toasts))
	var n := _toasts.size()
	await _frames(HZ)
	_check("only once", _toasts.size() == n)
	again.queue_free()


# --- helpers -------------------------------------------------------------------------------------

func _press_action(action: String) -> void:
	for down: bool in [true, false]:
		var e := InputEventAction.new()
		e.action = action
		e.pressed = down
		root.push_input(e)


func _text() -> String:
	var out := ""
	for n: Node in _board.find_children("*", "Label", true, false):
		out += (n as Label).text + " | "
	return out


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _frames_idle(n: int) -> void:
	for i in n:
		await process_frame
