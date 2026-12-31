class_name MatchFeed
extends PanelContainer
## One side of a watched match in words, at the bottom of its half of the screen: what the commander thinks (only the person
## at this screen reads that), says aloud and orders, newest last. The mouse wheel reads back. The words come from players: they
## are cleaned and added as plain text, never as markup.

const WIDTH := 560.0   # clear of the result card at 1920
const HEIGHT := 330.0
const BOTTOM := 62.0
const FONT := 18
const COL_THOUGHT := Color(0.80, 0.86, 0.92)
const COL_LOUD := Color(1.0, 0.93, 0.55)
const COL_ORDER := Color(0.55, 0.95, 0.65)
const COL_REFUSED := Color(1.0, 0.45, 0.4)
const KEPT := 300

## Every line as shown: {"kind": "thinks" | "says" | "orders", "text"}.
var rows: Array[Dictionary] = []

var _game: StationMatch
var _side := 0
var _head := Label.new()
var _text := RichTextLabel.new()


static func make(game: StationMatch, side: int, who: String, col: Color) -> MatchFeed:
	var f := MatchFeed.new()
	f.name = "MatchFeed%d" % side
	f._game = game
	f._side = side
	f._build(who, col)
	return f


func _build(who: String, col: Color) -> void:
	var box := StyleBoxFlat.new()
	box.bg_color = Color(0.02, 0.04, 0.08, 0.78)
	box.border_color = Color(col, 0.55)
	box.set_border_width_all(1)
	box.border_width_top = 3
	box.set_content_margin_all(12.0)
	add_theme_stylebox_override("panel", box)
	anchor_left = float(_side)
	anchor_right = float(_side)
	anchor_top = 1.0
	anchor_bottom = 1.0
	offset_left = 24.0 if _side == 0 else -24.0 - WIDTH
	offset_right = 24.0 + WIDTH if _side == 0 else -24.0
	offset_top = -BOTTOM - HEIGHT
	offset_bottom = -BOTTOM
	var v := VBoxContainer.new()
	add_child(v)
	_head.text = who
	_head.add_theme_font_size_override("font_size", 22)
	_head.add_theme_color_override("font_color", col)
	v.add_child(_head)
	_text.bbcode_enabled = false
	_text.scroll_following = true
	_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_text.add_theme_font_size_override("normal_font_size", FONT)
	_text.add_theme_constant_override("line_separation", 3)
	v.add_child(_text)


## The commander's name: his seat has it only once he connected, after this window was made.
func set_who(who: String) -> void:
	if _head.text != who:
		_head.text = who


func shown_name() -> String:
	return _head.text


func _ready() -> void:
	var log := SeatLog.of(_game.main)
	if log == null:
		return
	var seat := _game.seat_ids[_side]
	for e in log.entries(seat, 60):
		_on_entry(seat, e)
	log.entry_added.connect(_on_entry)


func _on_entry(seat_id: String, e: Dictionary) -> void:
	if not is_instance_valid(_game) or seat_id != _game.seat_ids[_side]:
		return
	match str(e.get("k", "")):
		"thought":
			var loud := e.get("loud", false) as bool
			_add("says" if loud else "thinks", Observer.clean(str(e.get("text", "")), 500), COL_LOUD if loud else COL_THOUGHT)
		"command":
			if str(e.get("cmd", "")) == "ready":
				return
			var ok := e.get("ok", true) as bool
			var words := order_text(e)
			_add("orders", words if ok else "%s (refused: %s)" % [words, Observer.clean(str(e.get("reason", "")), 120)],
				COL_ORDER if ok else COL_REFUSED)


func _add(kind: String, words: String, col: Color) -> void:
	if words.strip_edges() == "":
		return
	rows.append({"kind": kind, "text": words})
	if rows.size() > KEPT:
		rows.pop_front()
		_text.remove_paragraph(0)
	var clock := MatchHud.clock_text(_game.facts()["ends"] as float - (_game.facts()["t"] as float))
	_text.push_color(Color(col, 0.6))
	_text.add_text("%s  %s  " % [clock, kind])
	_text.pop()
	_text.push_color(col)
	_text.add_text(("\"%s\"" % words) if kind == "says" else words)
	_text.pop()
	_text.newline()


## An order as a person would say it.
func order_text(e: Dictionary) -> String:
	var args: Dictionary = e.get("args", {})
	match str(e.get("cmd", "")):
		"attack":
			return "attack " + _target(args.get("body", 0))
		"fly_to":
			return "fly to " + (_target(args["body"]) if args.has("body") else "a point in space")
		"flee":
			return "break away"
		"hold":
			return "stop here"
		"cancel_intent":
			return "drop the last order"
		"fire_policy":
			return {"free": "guns: fire at will", "hold": "guns: silent", "return": "guns: only shoot back"}.get(
				str(args.get("policy", "")), "guns")
	return str(e.get("cmd", "?"))


func _target(body: Variant) -> String:
	if not (body is int or body is float):
		return "a target"
	var ids := NetIds.of(_game.main)
	for side in 2:
		var whose := "the own " if side == _side else "the enemy "
		if ids.id_of(_game.base_of(side)) == int(body as float):
			return whose + "base"
		var s := _game.ships[side]
		if s != null and is_instance_valid(s) and ids.id_of(s) == int(body as float):
			return whose + "ship"
	return "a target"
