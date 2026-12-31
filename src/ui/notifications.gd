class_name Notifications
extends Control
## Toasts for `events.notify`: top right stack, at most `MAX_SHOWN`, colour by level, key hint from the
## action, 8 s (DANGER 15 s); the same text within 2 s merges (docs/plan-world-1.md, P2).

## A new toast is on screen (a merged repeat is not one).
signal toasted(level: int)

const MAX_SHOWN := 4
const LIFE_S := 8.0
const LIFE_DANGER_S := 15.0
const MERGE_S := 2.0
const FADE_S := 1.0
const WIDTH := 400.0
const TOP := 210.0
const PENDING_S := 90.0
const MARGIN := 28.0
## Action of a notice that points at a system: "map:<system id>"; J opens the map on it.
const MAP_PREFIX := "map:"
const FONT_SIZE := 17
const COL_INFO := Color(0.55, 0.85, 1.0)
const COL_WARN := Color(1.0, 0.75, 0.25)
const COL_DANGER := Color(1.0, 0.3, 0.28)

## Newest last: {"text", "level", "action", "left", "life", "born", "count"}.
var _items: Array[Dictionary] = []
var _clock := 0.0
## DANGER actions stay answerable after their toast is gone: action -> clock time until which the key answers it.
var _pending: Dictionary = {}
var _font: Font
## The build panel takes the right edge while it is open; the toasts move left of it.
var beside: BuildPanel


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	position = Vector2.ZERO
	_font = ThemeDB.fallback_font
	_fit()
	if get_viewport() != null:
		get_viewport().size_changed.connect(_fit)


func _fit() -> void:
	size = get_viewport_rect().size


func bind(events: WorldEvents) -> void:
	if not events.notify.is_connected(_on_notify):
		events.notify.connect(_on_notify)
	# One path for the simulation: the WorldDirector decides what is announced and pushes it through
	# events.notify; a repeat of the same kind inside notify_gap_s arrives as notify_folded. sim_event is not used here.
	if not events.notify_folded.is_connected(_on_folded):
		events.notify_folded.connect(_on_folded)


func _on_notify(text: String, level: int, action: String) -> void:
	push(text, level, action)


## Stage 2(a) track D: the notice for subsystems of the player's own ship that were lost ("Your thrusters: 2 of 6 lost").
static func own_text(kind: int, lost_total: int, total: int) -> String:
	return "Your %s: %d of %d lost" % [Subsystems.kind_name(kind, true), lost_total, total]


## The notice for subsystems of the ship in the reticle that were just destroyed ("Target: shield generator destroyed").
static func target_text(kind: int, n: int) -> String:
	if n <= 1:
		return "Target: %s destroyed" % Subsystems.kind_name(kind)
	return "Target: %d %s destroyed" % [n, Subsystems.kind_name(kind, true)]


## Adds a toast. Same text and level within `MERGE_S` of the earlier one: refreshes it and counts up.
func push(text: String, level: int, action := "") -> void:
	for it in _items:
		if (it["text"] as String) == text and (it["level"] as int) == level and _clock - (it["born"] as float) <= MERGE_S:
			it["count"] = (it["count"] as int) + 1
			it["left"] = it["life"] as float
			it["born"] = _clock
			queue_redraw()
			return
	if action != "" and (level == WorldEvents.Level.DANGER or action.begins_with(MAP_PREFIX)):
		_pending[action] = _clock + PENDING_S
	var life := LIFE_DANGER_S if level == WorldEvents.Level.DANGER else LIFE_S
	_items.append({"text": text, "level": level, "action": action, "left": life, "life": life, "born": _clock, "count": 1})
	while _items.size() > MAX_SHOWN:
		_items.pop_front()
	queue_redraw()
	toasted.emit(level)


## The toasts on screen, oldest first.
func items() -> Array[Dictionary]:
	return _items


## Advances the clock by `delta` seconds (what `_process` does).
func advance(delta: float) -> void:
	_clock += delta
	if UiModal.is_open():
		# Toasts wait while a modal screen is up, so they are still there to read afterwards.
		return
	var i := _items.size() - 1
	while i >= 0:
		_items[i]["left"] = (_items[i]["left"] as float) - delta
		if (_items[i]["left"] as float) <= 0.0:
			_items.remove_at(i)
		i -= 1
	queue_redraw()


## True when a DANGER toast with `action` is on screen; the toast is consumed (the key press answered it).
func take_action(action: String) -> bool:
	var pend := _pending.has(action) and (_pending[action] as float) >= _clock
	_pending.erase(action)
	for i in range(_items.size() - 1, -1, -1):
		if (_items[i]["level"] as int) == WorldEvents.Level.DANGER and (_items[i]["action"] as String) == action:
			_items.remove_at(i)
			queue_redraw()
			return true
	return pend


## The newest still answerable action that starts with `prefix` ("" when none); the key press consumes it and its toast.
func take_prefixed(prefix: String) -> String:
	var best := ""
	var best_t := -INF
	for k: Variant in _pending:
		var a := str(k)
		if a.begins_with(prefix) and (_pending[k] as float) >= _clock and (_pending[k] as float) > best_t:
			best = a
			best_t = _pending[k] as float
	for i in range(_items.size() - 1, -1, -1):
		var a := _items[i]["action"] as String
		if a.begins_with(prefix):
			if best == "":
				best = a
			_items.remove_at(i)
	if best != "":
		_pending.erase(best)
		queue_redraw()
	return best


## A repeat of a call for help (same kind) inside the gap: no second toast. The live toast takes the newest notice
## ("(+N more)" counts the folded ones) and its action, so J opens the newest system. Without a live toast
## (it has expired already) the notice is pushed as a toast of its own.
func _on_folded(old_action: String, text: String, action: String) -> void:
	for it in _items:
		if (it["action"] as String) == old_action:
			# The same system again is a refresh, a different one counts as one more call.
			var extra := (it.get("extra", 0) as int) + (0 if action == old_action else 1)
			it["extra"] = extra
			it["text"] = text if extra == 0 else "%s (+%d more)" % [text, extra]
			it["action"] = action
			it["left"] = it["life"] as float
			if _pending.has(old_action):
				_pending.erase(old_action)
			if action != "":
				_pending[action] = _clock + PENDING_S
			queue_redraw()
			return
	push(text, WorldEvents.Level.WARN, action)


func _process(delta: float) -> void:
	advance(delta)


static func level_colour(level: int) -> Color:
	match level:
		WorldEvents.Level.DANGER:
			return COL_DANGER
		WorldEvents.Level.WARN:
			return COL_WARN
	return COL_INFO


## "[J]" for an input action, "" when it has no key.
static func key_hint(action: String) -> String:
	if action.begins_with(MAP_PREFIX):
		action = "galaxy_map"
	var key := InputSetup.label(action) if action != "" else ""
	return "[%s]" % key if key != "" else ""


func _draw() -> void:
	if _items.is_empty() or _font == null:
		return
	var x := size.x - MARGIN - WIDTH - (beside.taken_width() if beside != null else 0.0)
	var y := TOP
	for k in range(_items.size() - 1, -1, -1):
		var it := _items[k]
		var col := level_colour(it["level"] as int)
		var a := clampf((it["left"] as float) / FADE_S, 0.0, 1.0)
		var text := it["text"] as String
		if (it["count"] as int) > 1:
			text += "  x%d" % (it["count"] as int)
		var hint := key_hint(it["action"] as String)
		var lines := _wrap(text, WIDTH - 24.0)
		var h := lines.size() * 22.0 + 14.0 + (20.0 if hint != "" else 0.0)
		draw_rect(Rect2(x, y, WIDTH, h), Color(0.03, 0.04, 0.07, 0.78 * a))
		draw_rect(Rect2(x, y, 4.0, h), Color(col, a))
		var ty := y + 22.0
		for ln in lines:
			_font.draw_string(get_canvas_item(), Vector2(x + 14.0, ty), ln, HORIZONTAL_ALIGNMENT_LEFT, WIDTH - 20.0, FONT_SIZE, Color(0.92, 0.96, 1.0, a))
			ty += 22.0
		if hint != "":
			_font.draw_string(get_canvas_item(), Vector2(x + 14.0, ty), hint, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 15, Color(col, a))
		y += h + 6.0


## Word wrap by measured width.
func _wrap(text: String, width: float) -> PackedStringArray:
	var out := PackedStringArray()
	var cur := ""
	for w in text.split(" "):
		var tryline := w if cur == "" else cur + " " + w
		if cur != "" and _font.get_string_size(tryline, HORIZONTAL_ALIGNMENT_LEFT, -1.0, FONT_SIZE).x > width:
			out.append(cur)
			cur = w
		else:
			cur = tryline
	out.append(cur)
	return out
