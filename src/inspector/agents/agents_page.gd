class_name AgentsPage
extends InspectorPage
## Agents page of the inspector (docs/plan-mp-stage1.md 1.11): the logs `SeatLog` wrote, as a timeline. A session picker
## over the folders of `SeatLog.log_dir()`, a seat picker, filters intent / command / thought / event, and a button that
## selects the seat's ship in the 3D view when the observed world has it. Read only (MP9): the files are the source, so the
## page also works for a session of another process.

const REFRESH_MS := 2000
const ROWS_MAX := 200
const HEADERS: Array[String] = ["Time s", "Kind", "What"]
## Filter name -> the entry kinds it shows (budget entries count as events).
const FILTERS := {"intent": ["intent"], "command": ["command"], "thought": ["thought"], "event": ["event", "budget"]}

## Test seam: read this folder instead of `SeatLog.log_dir()`.
var dir_override := ""

var _sessions := PackedStringArray()
var _seats := PackedStringArray()
var _session := ""
var _seat := ""
var _on := {"intent": true, "command": true, "thought": true, "event": true}
var _header: Label
var _session_opt: OptionButton
var _seat_opt: OptionButton
var _timeline: VBoxContainer
var _last_ms := 0
var _sig := ""


func build_ui(panel: VBoxContainer) -> void:
	panel.add_child(InspectorUi.heading("Agents"))
	_header = InspectorUi.label("")
	panel.add_child(_header)
	if InspectorBoot.watching:
		_timeline = VBoxContainer.new()
		_timeline.name = "Live"
		panel.add_child(HSeparator.new())
		panel.add_child(_timeline)
		return
	_session_opt = InspectorUi.option(PackedStringArray(), -1, _pick_session)
	_session_opt.name = "SessionPicker"
	panel.add_child(InspectorUi.label("Session"))
	panel.add_child(_session_opt)
	_seat_opt = InspectorUi.option(PackedStringArray(), -1, _pick_seat)
	_seat_opt.name = "SeatPicker"
	panel.add_child(InspectorUi.label("Seat"))
	panel.add_child(_seat_opt)
	var toggles: Array = []
	for f: String in FILTERS:
		toggles.append(InspectorUi.toggle(f.capitalize(), true, _set_filter.bind(f)))
	panel.add_child(InspectorUi.row(toggles))
	panel.add_child(InspectorUi.row([InspectorUi.button("Refresh", _refresh.bind(true)),
		InspectorUi.button("Select ship", select_ship)]))
	panel.add_child(HSeparator.new())
	_timeline = VBoxContainer.new()
	_timeline.name = "Timeline"
	_timeline.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.add_child(_timeline)


func enter() -> void:
	if InspectorBoot.watching:
		_refresh_live()
	else:
		_refresh(true)


func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	if now - _last_ms >= REFRESH_MS:
		_last_ms = now
		if InspectorBoot.watching:
			_refresh_live()
		else:
			_refresh(false)


# --- live: the agent that flies in this very game (InspectorBoot.watch) ------------------------------

const LIVE_ROWS := 40


## What a person wants to read of `e`: words, orders and how they ended; "" for the rest (progress, protocol).
static func live_text(e: Dictionary) -> String:
	match str(e.get("k", "")):
		"thought":
			return "\"%s\"" % str(e.get("text", ""))
		"command":
			if e.get("ok", false) as bool:
				return "Order: " + str(e.get("cmd", "?"))
			return "Refused: %s. %s" % [str(e.get("cmd", "?")), str(e.get("reason", ""))]
		"intent":
			if str(e.get("state", "")) in ["done", "failed"]:
				return ("%s %s. %s" % [str(e.get("intent", "?")), str(e.get("state", "")), str(e.get("reason", ""))]).strip_edges()
	return ""


func _refresh_live() -> void:
	var m := ctx.main
	var wm := Wingmen.of(m)
	if wm == null or m.player == null or not is_instance_valid(m.player):
		return
	if wm.driving_seat() != "":
		_seat = wm.driving_seat()
	var duel := Duel.of(m)
	var shown: Array[String] = [_seat]
	if duel != null:
		shown.assign(Array(duel.seat_ids))
		_header.text = duel.score_line()
	else:
		var hold := m.player.cargo_used()
		_header.text = "%s, %d credits, %d units in the hold" % [m.state.galaxy.get_system(m.state.current_system).name, m.state.credits, roundi(hold)]
	var es: Array[Dictionary] = []
	for id in shown:
		var seat := m.seats.get_seat(id)
		var who := Observer.clean(seat.display_name, 24) + ": " if seat != null and shown.size() > 1 else ""
		for e in SeatLog.of(m).entries(id, 300):
			var row := e.duplicate()
			row["who"] = who
			row["n"] = es.size()
			es.append(row)
	es.sort_custom(func(x: Dictionary, y: Dictionary) -> bool:
		return x["n"] < y["n"] if x.get("tick", 0) == y.get("tick", 0) else x.get("tick", 0) < y.get("tick", 0))
	var sig := "%s|%d|%s" % [str(shown), es.size(), str(es.back()) if not es.is_empty() else ""]
	if sig == _sig:
		return
	_sig = sig
	for c in _timeline.get_children():
		_timeline.remove_child(c)
		c.queue_free()
	es.reverse()
	for e in es:
		var text := live_text(e)
		if text == "":
			continue
		var t := e.get("t", 0.0) as float
		var l := InspectorUi.label("%d:%02d  %s%s" % [int(t) / 60, int(t) % 60, str(e["who"]), text])
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		if str(e["k"]) != "thought":
			l.add_theme_color_override("font_color", InspectorUi.DIM)
		_timeline.add_child(l)
		if _timeline.get_child_count() >= LIVE_ROWS:
			break


func _dir() -> String:
	return dir_override if dir_override != "" else SeatLog.log_dir()


# --- state the tests read ----------------------------------------------------------------------

func sessions() -> PackedStringArray:
	return _sessions


func seats() -> PackedStringArray:
	return _seats


func session() -> String:
	return _session


func seat() -> String:
	return _seat


func set_session(folder: String) -> void:
	_session = folder
	_seat = ""
	_refresh(true)


func set_seat(id: String) -> void:
	_seat = id
	_refresh(true)


func set_filter(filter: String, on: bool) -> void:
	_set_filter(on, filter)


## The timeline rows as currently filtered, oldest first: [game seconds, kind, text].
func timeline_rows() -> Array[PackedStringArray]:
	var out: Array[PackedStringArray] = []
	if _session == "" or _seat == "":
		return out
	for e in SeatLog.read_seat(_session, _seat, ROWS_MAX * 4, _dir()):
		if _shown(e):
			out.append(PackedStringArray([str(e.get("t", 0.0)), str(e.get("k", "?")), entry_text(e)]))
	return out.slice(maxi(out.size() - ROWS_MAX, 0))


## The text of one log entry.
static func entry_text(e: Dictionary) -> String:
	match str(e.get("k", "")):
		"intent":
			var t := "%s %s" % [str(e.get("intent", "?")), str(e.get("state", ""))]
			if str(e.get("phase", "")) != "":
				t += ", " + str(e.get("phase", ""))
			if (e.get("progress", -1.0) as float) >= 0.0:
				t += " %d %%" % int(roundf((e.get("progress", 0.0) as float) * 100.0))
			if str(e.get("reason", "")) != "":
				t += ": " + str(e.get("reason", ""))
			return t
		"command":
			var c := "%s %s" % [str(e.get("cmd", "?")), str(e.get("code", "?"))]
			if str(e.get("reason", "")) != "":
				c += ": " + str(e.get("reason", ""))
			return c
		"thought":
			return str(e.get("text", ""))
		_:
			var skip := ["tick", "t", "k", "ev", "seq"]
			var s := str(e.get("ev", e.get("k", "?")))
			for key: Variant in e:
				if not skip.has(key):
					s += " %s=%s" % [str(key), str(e[key])]
			return s


func _shown(e: Dictionary) -> bool:
	var k := str(e.get("k", ""))
	for f: String in FILTERS:
		if (_on[f] as bool) and (FILTERS[f] as Array).has(k):
			return true
	return false


# --- UI ------------------------------------------------------------------------------------------

func _pick_session(i: int) -> void:
	if i >= 0 and i < _sessions.size():
		set_session(_sessions[i])


func _pick_seat(i: int) -> void:
	if i >= 0 and i < _seats.size():
		set_seat(_seats[i])


func _set_filter(on: bool, filter: String) -> void:
	_on[filter] = on
	_sig = ""
	_refresh(true)


## Selects the seat's ship in the 3D view when the observed world has it (a log from another process has no ship here).
func select_ship() -> void:
	if ctx == null or ctx.main == null or not is_instance_valid(ctx.main) or ctx.main.seats == null:
		return
	var s := ctx.main.seats.get_seat(_seat)
	if s != null and s.ship != null and is_instance_valid(s.ship):
		ctx.select(s.ship)
	else:
		ctx.say("Seat %s has no ship in this world." % _seat)


func _refresh(force: bool) -> void:
	if _timeline == null:
		return
	_sessions = SeatLog.list_sessions(_dir())
	if _session == "" or not _sessions.has(_session):
		_session = _sessions[0] if not _sessions.is_empty() else ""
	_seats = SeatLog.list_seats(_session, _dir()) if _session != "" else PackedStringArray()
	if _seat == "" or not _seats.has(_seat):
		_seat = _seats[0] if not _seats.is_empty() else ""
	var rows := timeline_rows()
	var sig := "%s|%s|%s|%s|%d|%s" % [_session, _seat, str(_sessions), str(_seats), rows.size(), str(_on)]
	if rows.size() > 0:
		sig += "|" + "/".join(rows[rows.size() - 1])
	if sig == _sig and not force:
		return
	_sig = sig
	_fill_picker(_session_opt, _sessions, _session)
	_fill_picker(_seat_opt, _seats, _seat)
	for c in _timeline.get_children():
		_timeline.remove_child(c)
		c.queue_free()
	if _sessions.is_empty():
		_header.text = "No agent logs in %s" % _dir()
		return
	_header.text = "Sessions: %d, seats in this one: %d, rows: %d" % [_sessions.size(), _seats.size(), rows.size()]
	if rows.is_empty():
		_timeline.add_child(InspectorUi.label("Nothing to show for this seat and filter."))
		return
	var t := InspectorUi.table(PackedStringArray(HEADERS), rows)
	t.name = "TimelineTable"
	_timeline.add_child(t)


func _fill_picker(o: OptionButton, items: PackedStringArray, selected: String) -> void:
	o.clear()
	for it in items:
		o.add_item(it)
	var at := items.find(selected)
	if at >= 0:
		o.select(at)
