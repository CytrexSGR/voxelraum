class_name WorldBoard
extends CanvasLayer
## The world board (F8, docs/plan-server.md, section 5): who is here, what each does, tallies, three errand buttons per
## neighbour, call a raid, the deputy's switch, news; the first message of a new world and the news on entry. It reads
## `SharedWorld.board_view()` and acts through commands only. `SharedWorld` adds it where there is a screen.

const ACTION := "world_board"
const REFRESH_S := 0.5
const NAME_MAX := 24
const WIDTH := 1100.0
const GREET_AFTER_S := 3.0   # once the first neighbour is here
const ERRANDS := {"mine": "Mine", "guard": "Guard", "rest": "Rest"}

var _w: SharedWorld
var _main: Main
var _open := false
var _root: ColorRect
var _warn: Label
var _body: VBoxContainer
var _status: Label
var _since := 0.0
var _sig := ""
var _away: Array[Dictionary] = []   # what happened while he was away, said once after the title screen
var _said := false
var _greet := false   # a new world: say once who lives here
var _greet_s := 0.0


static func make(w: SharedWorld) -> WorldBoard:
	var b := WorldBoard.new()
	b.name = "WorldBoard"
	b._w = w
	b._main = w.main
	if w.entry_since > 0.0:   # a new world has no "while you were away"
		b._away = w.news(w.entry_since)
	else:
		b._greet = true
	return b


func _ready() -> void:
	layer = 12   # over the HUD with its maps, under the pause menu
	process_mode = Node.PROCESS_MODE_ALWAYS
	_root = ColorRect.new()
	_root.color = Color(0.015, 0.025, 0.045, 0.96)
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_root)
	var panel := InspectorUi.panel()
	panel.name = "BoardPanel"
	panel.anchor_left = 0.5
	panel.anchor_right = 0.5
	panel.anchor_bottom = 1.0
	panel.offset_left = -WIDTH * 0.5
	panel.offset_right = WIDTH * 0.5
	panel.offset_top = 40.0
	panel.offset_bottom = -40.0
	_root.add_child(panel)
	var frame := VBoxContainer.new()
	frame.add_theme_constant_override("separation", 8)
	panel.add_child(frame)
	frame.add_child(InspectorUi.heading(InputSetup.expand("World ({world_board})")))
	_warn = InspectorUi.label("")
	_warn.add_theme_color_override("font_color", Hud.COL_WARN)
	frame.add_child(_warn)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	frame.add_child(scroll)
	_body = VBoxContainer.new()
	_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body.add_theme_constant_override("separation", 6)
	scroll.add_child(_body)
	_status = InspectorUi.label("")
	_status.add_theme_color_override("font_color", Hud.COL_WARN)
	frame.add_child(_status)
	visible = false


func _exit_tree() -> void:
	if _open:
		_close()


func toggle() -> void:
	if _open:
		_close()
	elif _can_open():
		_open = true
		visible = true
		UiModal.open(self)
		_status.text = ""
		_sig = ""
		_refresh()


func _close() -> void:
	_open = false
	visible = false
	UiModal.close(self)


func _can_open() -> bool:
	return not get_tree().paused and not StartScreen.title_open and not UiModal.is_open() and not _building()


func _building() -> bool:
	return _main.build != null and _main.build.active


func _input(event: InputEvent) -> void:
	if UiModal.typing(self) or get_tree().paused:
		return
	if event.is_action_pressed(ACTION) and (_open or _can_open()):
		toggle()
		get_viewport().set_input_as_handled()
	elif _open and UiModal.top() == self and event.is_action_pressed("pause"):
		_close()
		get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	if _open and (_building() or UiModal.top() != self):   # another screen opened over it: that one is wanted
		_close()
	var stopped := get_tree().paused
	visible = _open and not stopped   # the pause menu covers nothing of ours and we cover nothing of it
	if not stopped and not StartScreen.title_open:
		if not _said:
			_say_away()
		if _greet:
			_say_who(delta)
	if not _open:
		return
	_warn.text = "\n".join(_main.hud.warning_lines())
	_warn.visible = _warn.text != ""
	_since += delta
	# Never under a held button: a row rebuilt between press and release swallows the click.
	if _since >= REFRESH_S and not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		_refresh()


func _say_away() -> void:
	_said = true
	if _away.is_empty():
		return
	var view := _w.board_view()
	# Toasts stack newest on top, so: oldest first, the heading last. Four fit on screen.
	for i in range(mini(3, _away.size()) - 1, -1, -1):
		_main.events.notify.emit(_news_text(_away[i], view), WorldEvents.Level.INFO, "")
	_main.events.notify.emit(InputSetup.expand("While you were away ({world_board}: world board)"), WorldEvents.Level.INFO, "")


## The first entry into a new world: who lives here, what each does and how to open the board.
func _say_who(delta: float) -> void:
	var rows := _w.board_view()["realms"] as Array
	if not rows.any(func(r: Dictionary) -> bool: return r["id"] != SharedWorld.LOCAL and r["here"] as bool):
		return
	_greet_s += delta
	if _greet_s < GREET_AFTER_S:
		return
	_greet = false
	var miners: Array[String] = []
	var guards: Array[String] = []
	for r: Dictionary in rows:
		if r["id"] != SharedWorld.LOCAL and r["patron"] != SharedWorld.LOCAL:
			var list := miners if (r["can_mine"] as bool) else guards
			list.append(_name_of(r["name"] as String))
	var parts: Array[String] = []
	if not miners.is_empty():
		parts.append("%s %s for your store" % [" and ".join(miners), "mines" if miners.size() == 1 else "mine"])
	if not guards.is_empty():
		parts.append("%s %s guard" % [" and ".join(guards), "keeps" if guards.size() == 1 else "keep"])
	_main.events.notify.emit(InputSetup.expand("Neighbours: %s. {world_board}: world board" % ", ".join(parts)),
		WorldEvents.Level.INFO, "")


func _refresh() -> void:
	_since = 0.0
	var view := _w.board_view()
	var sig := _signature(view)
	if sig == _sig:
		return
	_sig = sig
	for c in _body.get_children():
		_body.remove_child(c)
		c.queue_free()
	var full := view.get("ore_full", 0.0) as float
	if full > 0.0:
		_body.add_child(InspectorUi.label("Home rocks: %d of %d ore" % [roundi(view["ore_left"] as float), roundi(full)]))
	var back := view.get("home_back_in_s", 0.0) as float
	if back > 0.0:
		_body.add_child(InspectorUi.label("The home station is gone, back in %d s" % ceili(back)))
	for r: Dictionary in view["realms"] as Array:
		_body.add_child(_realm_row(r))
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 24)
	var raid := InspectorUi.button("Call a raid", func() -> void: _submit("raid.call", {}))
	raid.name = "CallRaid"
	raid.disabled = not (view["raid_can_call"] as bool)
	actions.add_child(raid)
	var deputy := InspectorUi.toggle("My agent may act as my deputy", view["deputy_rights"] as bool,
		func(on: bool) -> void: _submit("deputy", {"on": on}))
	deputy.name = "DeputySwitch"
	actions.add_child(deputy)
	_body.add_child(actions)
	_body.add_child(InspectorUi.heading("News"))
	var news := VBoxContainer.new()
	news.name = "News"
	for row: Dictionary in view["news"] as Array:
		news.add_child(InspectorUi.label(_news_text(row, view)))
	if news.get_child_count() == 0:
		var none := InspectorUi.label("Nothing yet since you came in.")
		none.modulate.a = 0.7
		news.add_child(none)
	_body.add_child(news)


## Everything the board shows but positions, which change all the time.
static func _signature(view: Dictionary) -> String:
	var rest := view.duplicate(true)
	for r: Dictionary in rest["realms"] as Array:
		r.erase("pos")
	rest["home_back_in_s"] = ceili(rest.get("home_back_in_s", 0.0) as float)
	return JSON.stringify(rest)


## One row per realm: name over role, what it does, what it delivered, the errand buttons; under it why it may not mine.
func _realm_row(r: Dictionary) -> VBoxContainer:
	var id := r["id"] as String
	var box := VBoxContainer.new()
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	box.add_child(row)
	var names := VBoxContainer.new()
	names.add_theme_constant_override("separation", 0)
	var who := _cell(_name_of(r["name"] as String), 230.0)
	who.name = AgentsPanel.node_key("Name", id)
	names.add_child(who)
	if id != SharedWorld.LOCAL:
		var role := _cell(_role(r), 230.0)
		role.name = AgentsPanel.node_key("Role", id)
		role.add_theme_font_size_override("font_size", 13)
		role.modulate.a = 0.7
		names.add_child(role)
	row.add_child(names)
	row.add_child(_cell(r["does"] as String, 200.0))
	var tally: Array[String] = []
	var items := r["tally"] as Dictionary
	for item: String in items:
		tally.append("%d %s" % [roundi(items[item] as float), Economy.item_name(item)])
	var delivered := InspectorUi.label("" if tally.is_empty() else "delivered " + ", ".join(tally))
	delivered.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(delivered)
	if id == SharedWorld.LOCAL:
		return box
	var asked := (r["asked"] as Dictionary).get("do", "") as String
	for errand: String in ERRANDS:
		var b := InspectorUi.button(ERRANDS[errand] as String,
			func() -> void: _submit("errand", {"who": id, "do": errand}))
		b.name = "%s_%s" % [AgentsPanel.node_key("Errand", id), errand]
		b.toggle_mode = true
		b.button_pressed = asked == errand
		if errand == "mine" and not (r.get("can_mine", true) as bool):
			b.disabled = true
			b.tooltip_text = "Guards, does not mine."
		row.add_child(b)
	var why := r.get("wait", "") as String
	if why != "":
		var wait := InspectorUi.label(why)
		wait.name = AgentsPanel.node_key("Wait", id)
		wait.add_theme_font_size_override("font_size", 13)
		wait.modulate.a = 0.7   # a reason, not an alarm: a miner between two loads is the normal case
		box.add_child(wait)
	return box


static func _role(r: Dictionary) -> String:
	if r["patron"] == SharedWorld.LOCAL:
		return "your deputy"
	return "mines for your store" if (r.get("can_mine", true) as bool) else "guards you and the station"


static func _name_of(raw: String) -> String:
	return Observer.clean(raw, NAME_MAX).strip_edges()


static func _cell(text: String, width: float) -> Label:
	var l := InspectorUi.label(text)
	l.autowrap_mode = TextServer.AUTOWRAP_OFF
	l.clip_text = true
	l.custom_minimum_size.x = width
	return l


func _submit(cmd: String, args: Dictionary) -> void:
	var res := Commands.of(_main).submit(SharedWorld.LOCAL, cmd, args, "ui")
	_status.text = "" if res.ok else res.reason
	_sig = ""
	_since = REFRESH_S   # rebuilt next frame, not inside the button's own signal


static func _news_text(row: Dictionary, view: Dictionary) -> String:
	var who := row.get("who", "") as String
	for r: Dictionary in view.get("realms", []) as Array:
		if r["id"] == who:
			who = r["name"] as String
			break
	who = _name_of(who)
	var n := roundi(row.get("n", 0.0) as float)
	match row.get("k", "") as String:
		"delivery":
			return "%s delivered %d %s" % [who, n, Economy.item_name(row.get("item", "") as String)]
		"join":
			return "%s moved in" % who
		"lost":
			return "%s lost a ship" % who if n <= 1 else "%s lost %d ships" % [who, n]
		"back":
			return "%s is flying again" % who
		"stowed":
			return "%s stays in: the ship kept getting stuck" % who
	return "%s: %s" % [who, str(row.get("k", ""))]
