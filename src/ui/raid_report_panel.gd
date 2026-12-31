class_name RaidReportPanel
extends Control
## The raid report on I: the newest of the last five reports in detail, the older ones as one line each, and the Repair
## button that rebuilds what the raids destroyed as one `build.place` (`RaidRepair`, P6b). Modal while open, so the mouse
## is free for the button; Esc or I closes it. No R key: R is the global restart action.
## Data and wording come from `RaidReport`, the reports from `Main.raid_log` (plan Builder 1, P6).

const MARGIN := 28.0
const TOP := 200.0
const WIDTH := 900.0
## The panel starts right of the station readout (`StationPanel`, left column, at the same height): it must not cover it.
const LEFT := StationPanel.MARGIN - 12.0 + StationPanel.WIDTH + 16.0
const MIN_WIDTH := 480.0
## Space kept free under the panel (the flight readout sits in the bottom corners).
const BOTTOM := 60.0
const FONT_SIZE := 17
const LINE_H := 24.0
## Clear space between the box and the centre hint above or below it.
const HINT_GAP := 8.0
const COL_TITLE := Color(0.55, 0.85, 1.0)
const COL_TEXT := Color(0.9, 0.95, 1.0)
const COL_DIM := Color(0.85, 0.93, 1.0, 0.6)
const COL_BAD := Color(1.0, 0.55, 0.35)

## Seconds between two looks at what the storage can pay while the panel is open.
const REFRESH := 1.0

var raid_log: RaidLog
var main: Main
var _font: Font
var _button: Button
var _plan: Dictionary = {}
var _note := ""
var _since := 0.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	position = Vector2.ZERO
	_font = ThemeDB.fallback_font
	visible = false
	_button = Button.new()
	_button.text = "Repair"
	_button.focus_mode = Control.FOCUS_NONE
	_button.size = Vector2(170, 30)
	_button.position = Vector2(_x() + _width() - 170.0 - 12.0, TOP - 34.0)
	_button.visible = false
	_button.pressed.connect(repair)
	add_child(_button)
	_fit()
	if get_viewport() != null:
		get_viewport().size_changed.connect(_fit)


func _fit() -> void:
	size = get_viewport_rect().size
	if _button != null:
		_button.position = Vector2(_x() + _width() - 170.0 - 12.0, TOP - 34.0)


## Left edge of the text and width of the panel box: right of the station readout, at most `WIDTH`, narrower on a small window.
func _x() -> float:
	return LEFT + 12.0


func _width() -> float:
	return clampf(size.x - LEFT - MARGIN, MIN_WIDTH, WIDTH)


## Lowest y the box may reach: above the bottom HUD corners and, where it shares columns with the centre hint ("Docked"), above that.
func bottom_limit() -> float:
	var limit := size.y - BOTTOM
	var hint := StationPanel.hint_rect(size)
	var box_l := _x() - 12.0
	if box_l < hint.end.x and box_l + _width() > hint.position.x:
		limit = minf(limit, hint.position.y - HINT_GAP)
	return limit


## Text rows that fit under TOP on this window with `extra_h` px of notes below them (the box ends at `bottom_limit`).
func max_rows(extra_h: float) -> int:
	return maxi(int((bottom_limit() - (TOP - 28.0) - 44.0 - extra_h) / LINE_H), 4)


## `text` cut to `width` px with "..." at the end when it is wider (a long line must not run out of the box).
static func ellipsize(font: Font, text: String, fs: int, width: float) -> String:
	if font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs).x <= width:
		return text
	var dots := "..."
	var lo := 0
	var hi := text.length()
	while lo < hi:
		var mid := (lo + hi + 1) / 2
		if font.get_string_size(text.substr(0, mid).strip_edges(false, true) + dots, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs).x <= width:
			lo = mid
		else:
			hi = mid - 1
	return text.substr(0, lo).strip_edges(false, true) + dots


func toggle() -> void:
	if visible:
		close()
	else:
		open()


func open() -> void:
	# Another modal screen (map, station menu) keeps the screen; the report does not stack on it.
	if UiModal.is_open() and UiModal.top() != self:
		return
	_bind()
	visible = true
	_note = ""
	_button.visible = true
	UiModal.open(self)
	refresh()


func close() -> void:
	visible = false
	_button.visible = false
	UiModal.close(self)
	queue_redraw()


func _exit_tree() -> void:
	UiModal.close(self)


func _bind() -> void:
	if main == null or not is_instance_valid(main):
		var n := get_parent()
		while n != null and not (n is Main):
			n = n.get_parent()
		main = n as Main
	if raid_log == null and main != null:
		raid_log = main.raid_log


## Looks again at what a repair can do now (the reports, the storage, the station) and sets the button.
func refresh() -> void:
	_since = 0.0
	_plan = {}
	if main != null and is_instance_valid(main) and main.station != null and raid_log != null:
		var open_reports := RaidRepair.open_reports(raid_log.reports)
		if not open_reports.is_empty():
			_plan = RaidRepair.plan_checked(main.station, raid_log.reports, main.build)
	_button.disabled = _plan.is_empty() or (_plan["count"] as int) == 0
	queue_redraw()


## The Repair button: one `build.place` for everything the storage pays, the answer as a toast and under the report.
func repair() -> void:
	if not visible or main == null or not is_instance_valid(main) or raid_log == null:
		return
	var res := RaidRepair.run(main, raid_log)
	_note = res["text"] as String
	var ok := res["ok"] as bool
	main.events.notify.emit(_note, WorldEvents.Level.INFO if ok else WorldEvents.Level.WARN, "")
	refresh()


func _unhandled_input(event: InputEvent) -> void:
	if not visible or UiModal.top() != self:
		return
	if event.is_action_pressed("pause"):
		close()
		get_viewport().set_input_as_handled()
		return


func _process(delta: float) -> void:
	if not visible:
		return
	_since += delta
	if _since >= REFRESH:
		refresh()
	queue_redraw()


## The text rows of the panel as {"text", "col"} (newest report in detail, then the older ones, newest first).
func rows() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if raid_log == null or raid_log.reports.is_empty():
		out.append({"text": "No raid yet", "col": COL_DIM})
		return out
	var newest := raid_log.reports[raid_log.reports.size() - 1]
	for t in RaidReport.lines(newest):
		out.append({"text": t, "col": COL_BAD if t.contains("LOST") or t.contains("DESTROYED") else COL_TEXT})
	if raid_log.reports.size() > 1:
		out.append({"text": "Before:", "col": COL_DIM})
		for k in range(raid_log.reports.size() - 2, -1, -1):
			out.append({"text": RaidReport.summary(raid_log.reports[k]), "col": COL_DIM})
	return out


## `rs` cut to `limit` rows: the rows after the cut collapse into one "... N more lines" row.
static func fit_rows(rs: Array[Dictionary], limit: int) -> Array[Dictionary]:
	if rs.size() <= limit:
		return rs
	var out: Array[Dictionary] = []
	for i in limit - 1:
		out.append(rs[i])
	out.append({"text": "... %d more lines" % (rs.size() - (limit - 1)), "col": COL_DIM})
	return out


## Height of the box for the rows and notes of the current state (the same numbers `_draw` uses).
func box_height() -> float:
	var extra_h := _extra_height()
	return float(fit_rows(rows(), max_rows(extra_h)).size()) * LINE_H + 44.0 + extra_h


func _extra_height() -> float:
	var extra := _extra_text()
	if extra == "" or _font == null:
		return 0.0
	return _font.get_multiline_string_size(extra, HORIZONTAL_ALIGNMENT_LEFT, _width() - 24.0, FONT_SIZE).y + 12.0


func _draw() -> void:
	if not visible or _font == null:
		return
	var extra := _extra_text()
	var extra_h := _extra_height()
	var rs := fit_rows(rows(), max_rows(extra_h))
	var h := float(rs.size()) * LINE_H + 44.0 + extra_h
	var x := _x()
	var w := _width()
	draw_rect(Rect2(x - 12, TOP - 28, w, h), Color(0.03, 0.04, 0.07, 0.85))
	_font.draw_string(get_canvas_item(), Vector2(x, TOP - 4), InputSetup.expand("Raid report ({raid_report})"), HORIZONTAL_ALIGNMENT_LEFT, -1.0, 19, COL_TITLE)
	var y := TOP + 26.0
	for r in rs:
		_font.draw_string(get_canvas_item(), Vector2(x, y), ellipsize(_font, r["text"] as String, FONT_SIZE, w - 24.0), HORIZONTAL_ALIGNMENT_LEFT, -1.0, FONT_SIZE, r["col"] as Color)
		y += LINE_H
	if extra != "":
		_font.draw_multiline_string(get_canvas_item(), Vector2(x, y + 8.0), extra, HORIZONTAL_ALIGNMENT_LEFT, w - 24.0, FONT_SIZE, -1, COL_TITLE)


## What the Repair button would do now, or what it just did.
func _extra_text() -> String:
	var parts: Array[String] = []
	if _note != "":
		parts.append(_note)
	if not _plan.is_empty() and (_note == "" or (_plan["count"] as int) > 0):
		parts.append("Repair: " + (_plan["text"] as String))
	return "\n".join(parts)
