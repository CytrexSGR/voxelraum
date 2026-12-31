class_name AgentsPanel
extends CanvasLayer
## F7: what the agent seats are doing and why (docs/plan-mp-stage1.md 1.11). One block per non-local seat: name, kind,
## ship, dock, link state, current intent with phase and progress, rules, the last 8 thoughts and the last 8 command
## results with their codes, the parked or stuck flag. Read only (MP9); the one action is "Unpark", shown when a
## `SeatWatchdog` node exists (package 1.13) and a seat is parked: it calls the watchdog's `unpark`.
## Hidden until F7. The look is the inspector's (`InspectorUi`); text is English.

const ACTION := "agents_panel"
const REFRESH_S := 0.5
const WIDTH := 470.0
const LAST_N := 8
const THOUGHT_MAX := 140

var main: Main
var seat_log: SeatLog

var _panel: PanelContainer
var _scroll: ScrollContainer
var _body: VBoxContainer
var _since := 0.0
var _sig := ""


func setup(m: Main, source: SeatLog) -> void:
	main = m
	seat_log = source
	_ensure_action()
	layer = 30
	process_mode = Node.PROCESS_MODE_ALWAYS
	_panel = InspectorUi.panel()
	_panel.name = "Panel"
	_panel.anchor_left = 1.0
	_panel.anchor_right = 1.0
	_panel.offset_left = -WIDTH - 12.0
	_panel.offset_right = -12.0
	_panel.offset_top = 12.0
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.custom_minimum_size = Vector2(WIDTH - 20.0, 120.0)
	_panel.add_child(_scroll)
	_body = VBoxContainer.new()
	_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body.add_theme_constant_override("separation", 4)
	_scroll.add_child(_body)
	add_child(_panel)
	visible = false
	set_process(false)


## Node name of a seat's row: node names cannot hold `:`, so `agent:t1` becomes `Seat_agent_t1`.
static func node_key(prefix: String, seat_id: String) -> String:
	return "%s_%s" % [prefix, seat_id.replace(":", "_")]


## Registers F7 as the action `agents_panel` unless something already did (the panel owns no other input).
static func _ensure_action() -> void:
	if InputMap.has_action(ACTION):
		return
	InputMap.add_action(ACTION)
	var e := InputEventKey.new()
	e.physical_keycode = KEY_F7
	InputMap.action_add_event(ACTION, e)


func is_open() -> bool:
	return visible


func toggle() -> void:
	visible = not visible
	set_process(visible)
	if visible:
		_since = 0.0
		_rebuild()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(ACTION):
		toggle()
		get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	_since += delta
	if _since >= REFRESH_S:
		_since = 0.0
		_rebuild()
		_fit()   # again: a label that wraps knows its height only once it has a width


## Agent seats shown: every seat that is not the local one, without the opponent's (`opposed`).
func seats() -> Array[PlayerSession]:
	var out: Array[PlayerSession] = []
	if main != null and is_instance_valid(main) and main.seats != null:
		for s in main.seats.all():
			if not s.is_local() and not opposed(s.id):
				out.append(s)
	return out


## True for a seat on the other side of a match the owner plays: its thoughts and orders are the opponent's plans.
## Who only looks on holds no side and sees every seat.
func opposed(seat_id: String) -> bool:
	var game := StationMatch.of(main) if main != null and is_instance_valid(main) else null
	if game == null or main.seats == null:
		return false
	var mine := -1
	for s in main.seats.all():
		if s.is_local():
			mine = game.side_of(s.id)
	var side := game.side_of(seat_id)
	return mine >= 0 and side >= 0 and side != mine


## One-line text of a seat's intent: "fly_to: approach 42 % (active)", "none" without one.
static func intent_text(intent: Dictionary) -> String:
	if intent.is_empty():
		return "none"
	var t := "%s: %s" % [str(intent.get("name", "?")), str(intent.get("phase", "")) if str(intent.get("phase", "")) != "" else "-"]
	var p := intent.get("progress", -1.0) as float
	if p >= 0.0:
		t += " %d %%" % int(roundf(p * 100.0))
	t += " (%s)" % str(intent.get("state", "active"))
	var why := str(intent.get("reason", ""))
	if why != "":
		t += ": " + why
	return t


## One line of a rule row: "flee_low: hull_below 0.3 -> flee".
static func rule_text(rule: Dictionary) -> String:
	var cond := rule.get("when", {}) as Dictionary
	var act := rule.get("do", {}) as Dictionary
	var c := ""
	for k: Variant in cond:
		c += "%s %s " % [str(k), str(cond[k])]
	var once := rule.get("once", false) as bool
	return "%s: %s-> %s%s" % [str(rule.get("id", "?")), c, str(act.get("cmd", "?")), " (once)" if once else ""]


## One line of a command entry: "go_dock ok" / "fly_to refused: Too far".
static func result_text(e: Dictionary) -> String:
	var t := "%s  %s" % [str(e.get("cmd", "?")), str(e.get("code", "?"))]
	var why := str(e.get("reason", ""))
	if why != "" and not (e.get("ok", false) as bool):
		t += ": " + why
	return t


func _link_text(s: PlayerSession) -> String:
	var parts: Array[String] = [s.role if s.role != "" else "no role", "connected" if s.connected else "offline"]
	if s.driving_local:
		parts.append("driving your ship")
	return ", ".join(parts)


func _ship_text(s: PlayerSession) -> String:
	if s.ship == null or not is_instance_valid(s.ship):
		return "no ship"
	var def := ShipClasses.get_def(s.ship.class_id)
	return "%s%s" % [def.display_name if def != null else "Ship", ", docked" if s.docked_at != "" else ""]


## The watchdog node of package 1.13 when it is there and can unpark.
func _watchdog() -> Node:
	var w := main.mp_node("SeatWatchdog") if main != null else null
	return w if w != null and w.has_method("unpark") else null


func _unpark(seat_id: String) -> void:
	var w := _watchdog()
	if w != null:
		w.call("unpark", seat_id)
		_sig = ""
		_rebuild()


func _rebuild() -> void:
	if _body == null or seat_log == null:
		return
	var list := seats()
	var hidden := main != null and main.seats != null and main.seats.all().any(func(s: PlayerSession) -> bool: return opposed(s.id))
	var sig := "h%s;" % hidden   # never empty: a panel without a row to show is built too
	var rows: Dictionary = {}
	for s in list:
		var es := seat_log.entries(s.id, 500)
		rows[s.id] = es
		sig += "%s|%s|%s|%s|%s|%s|%d|%s;" % [s.id, intent_text(s.intent), s.parked, _ship_text(s), _link_text(s), str(s.rules), es.size(), str(_watchdog() != null)]
	if sig == _sig:
		return
	_sig = sig
	_fit.call_deferred()
	for c in _body.get_children():
		_body.remove_child(c)
		c.queue_free()
	_body.add_child(InspectorUi.heading(InputSetup.expand("Agents ({agents_panel})")))
	if hidden:
		_body.add_child(InspectorUi.label("Your opponent's plans stay hidden while you play."))
	if list.is_empty():
		if not hidden:
			_body.add_child(InspectorUi.label("No agent seats."))
		return
	for s in list:
		_add_seat(s, rows[s.id] as Array[Dictionary])


## The scroll area is as tall as its content, at most 80 % of the screen.
func _fit() -> void:
	if _scroll == null or not is_inside_tree():
		return
	var room := get_viewport().get_visible_rect().size.y * 0.8
	_scroll.custom_minimum_size.y = minf(_body.get_combined_minimum_size().y + 4.0, room)
	_panel.offset_bottom = _panel.offset_top + _scroll.custom_minimum_size.y + 20.0


func _add_seat(s: PlayerSession, es: Array[Dictionary]) -> void:
	_body.add_child(HSeparator.new())
	var head := InspectorUi.heading("%s  [%s]" % [s.display_name if s.display_name != "" else s.id, s.id])
	head.name = node_key("Seat", s.id)
	_body.add_child(head)
	_body.add_child(InspectorUi.label("Ship: %s   Link: %s" % [_ship_text(s), _link_text(s)]))
	var intent := InspectorUi.label("Intent: " + intent_text(s.intent))
	intent.name = node_key("Intent", s.id)
	_body.add_child(intent)
	if s.parked != "":
		_body.add_child(InspectorUi.label("PARKED (%s): the seat is not allowed to act." % s.parked))
		if _watchdog() != null:
			_body.add_child(InspectorUi.button("Unpark", _unpark.bind(s.id)))
	else:
		var stuck := 0
		for e in es:
			if str(e.get("ev", "")) == "stuck":
				stuck += 1
		if stuck > 0:
			_body.add_child(InspectorUi.label("Stuck alerts so far: %d" % stuck))
	if not s.rules.is_empty():
		_body.add_child(InspectorUi.label("Rules:"))
		for r in s.rules:
			_body.add_child(InspectorUi.label("  " + rule_text(r)))
	var thoughts: Array[String] = []
	var results: Array[String] = []
	for e in es:
		var k := str(e.get("k", ""))
		if k == "thought":
			thoughts.append(str(e.get("text", "")).left(THOUGHT_MAX))
		elif k == "command":
			results.append(result_text(e))
	_add_list("Thoughts", thoughts)
	_add_list("Results", results)


func _add_list(title: String, lines: Array[String]) -> void:
	_body.add_child(InspectorUi.label("%s:" % title))
	if lines.is_empty():
		_body.add_child(InspectorUi.label("  none yet"))
		return
	for i in range(maxi(lines.size() - LAST_N, 0), lines.size()):
		_body.add_child(InspectorUi.label("  " + lines[i]))
