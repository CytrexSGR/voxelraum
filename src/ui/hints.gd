class_name Hints
extends Control
## Short contextual hints, bottom centre. Each id is shown once per game (the save keeps what was seen), one at a time,
## fades after SHOW_SECONDS or as soon as the player does what the hint says. None while `quiet`, none away from where
## it applies. H toggles hints off and on (action "hints_toggle").

const SHOW_SECONDS := 6.0
const FADE_SECONDS := 1.0
const FONT_SIZE := 20
const BOTTOM_OFFSET := 160.0
const MAX_QUEUE := 3
## Come even while it is quiet: the orders of a crew in the shuttle, and "" (the answer to the toggle key).
const URGENT: Array[String] = ["", "shuttle"]

var enabled := true
## Returns the save's counters (`GameState.counters`); what was seen stands under "hints". Unset: this run only.
var store := Callable()
## While it returns true no hint comes up and the one on screen is put away (a fight, a page, creative mode).
var quiet := Callable()
## (id) -> bool. False: this is not the place; the hint is not used up and may come again.
var applies := Callable()

var _t := 0.0
var _seen: Dictionary = {}
var _queue: Array[Dictionary] = []
var _text := ""
var _id := ""
var _hushed := false
var _dismiss := ""
var _until := -1.0
var _font: Font


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	position = Vector2.ZERO
	_font = ThemeDB.fallback_font


## Queues a hint unless this id was already shown. `dismiss_action` ends it early when pressed.
func show_once(id: String, text: String, dismiss_action := "") -> void:
	if seen(id):
		return
	if _queue.size() >= MAX_QUEUE:
		return   # not used up: it may come again
	_seen[id] = true
	_queue.append({"id": id, "text": text, "dismiss": dismiss_action})


## Whether this id was queued in this run or shown in this game.
func seen(id: String) -> bool:
	return _seen.has(id) or (store.is_valid() and ((store.call() as Dictionary).get("hints", {}) as Dictionary).has(id))


## False while the queue is full: show_once would drop the hint.
func has_room() -> bool:
	return _queue.size() < MAX_QUEUE


## Text of the hint on screen right now, "" when none.
func current_text() -> String:
	return _text if _t < _until and not (_hushed and not URGENT.has(_id)) else ""


## Drops the hint on screen and everything queued (build mode: a hint must match the active tool).
func clear() -> void:
	_queue.clear()
	_until = -1.0
	_text = ""


func toggle() -> void:
	enabled = not enabled
	if not enabled:
		_queue.clear()
		_until = -1.0
		_text = ""
	else:
		_text = InputSetup.expand("Hints on ({hints_toggle}: off)")
		_id = ""
		_dismiss = ""
		_until = _t + 2.5


func _process(delta: float) -> void:
	_hushed = quiet.is_valid() and quiet.call() as bool
	if not _hushed or URGENT.has(_id):
		_t += delta   # a hint put away keeps the rest of its time
	var host := get_parent() as Control
	if host != null:
		size = host.size
	var typing := UiModal.typing(self)
	if not typing and Input.is_action_just_pressed("hints_toggle"):
		toggle()
	if not typing and _t < _until and _dismiss != "" and Input.is_action_just_pressed(_dismiss):
		_until = minf(_until, _t + FADE_SECONDS)
	if enabled:
		_next()
	queue_redraw()


## Puts the next hint up when the line is free; while it is quiet only an urgent one, over the one put away.
func _next() -> void:
	if _t < _until and not (_hushed and not URGENT.has(_id)):
		return
	for i in _queue.size():
		var h := _queue[i]
		var id := h["id"] as String
		if _hushed and not URGENT.has(id):
			continue
		_queue.remove_at(i)
		if applies.is_valid() and not applies.call(id) as bool:
			_seen.erase(id)
			return
		# Expanded now, not when queued: the player may have changed a key in between.
		_text = InputSetup.expand(h["text"] as String)
		_id = id
		_dismiss = h["dismiss"] as String
		_until = _t + SHOW_SECONDS
		if store.is_valid():
			((store.call() as Dictionary).get_or_add("hints", {}) as Dictionary)[id] = 1
		return


func _draw() -> void:
	if current_text() == "":
		return
	var a := clampf((_until - _t) / FADE_SECONDS, 0.0, 1.0)
	var w := minf(size.x - 80.0, 900.0)
	var x := size.x * 0.5 - w * 0.5
	var y := size.y - BOTTOM_OFFSET
	var tw := _font.get_string_size(_text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE).x
	var bw := minf(tw + 40.0, w)
	draw_rect(Rect2(size.x * 0.5 - bw * 0.5, y - 28.0, bw, 42.0), Color(0, 0, 0, 0.4 * a))
	_font.draw_string(get_canvas_item(), Vector2(x + 1.5, y + 1.5), _text, HORIZONTAL_ALIGNMENT_CENTER, w, FONT_SIZE, Color(0, 0, 0, 0.6 * a))
	_font.draw_string(get_canvas_item(), Vector2(x, y), _text, HORIZONTAL_ALIGNMENT_CENTER, w, FONT_SIZE, Color(0.85, 0.93, 1.0, 0.95 * a))
