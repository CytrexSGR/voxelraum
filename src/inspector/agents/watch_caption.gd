class_name WatchCaption
extends PanelContainer
## What the agent says and does right now, large at the bottom of the inspector while it looks at a running game
## (`InspectorBoot.watch`). Also keeps the camera on the player's ship when that ship is a new one after a loss.
## In a duel (mp/duel.gd) it shows the last words of both sides and the score, and holds both ships in the picture until
## the person takes the camera.

var main: Main
var ctx: InspectorContext

var _said := Label.new()
var _doing := Label.new()
var _ship: Ship
var _duel: Duel
var _words := {}                       # duel: seat id -> "Name: its last words"
var _followed := false
var _pose := Transform3D.IDENTITY      # where the follow last put the camera


func _init(m: Main, c: InspectorContext) -> void:
	main = m
	ctx = c
	_ship = m.player
	_duel = Duel.of(m)


func _ready() -> void:
	name = "WatchCaption"
	add_theme_stylebox_override("panel", InspectorUi.panel_style())
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	anchor_left = 0.5
	anchor_right = 0.5
	anchor_top = 1.0
	anchor_bottom = 1.0
	grow_vertical = Control.GROW_DIRECTION_BEGIN
	offset_left = -390.0
	offset_right = 390.0
	offset_top = -100.0
	offset_bottom = -44.0
	var v := VBoxContainer.new()
	add_child(v)
	for l: Label in [_said, _doing]:
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		v.add_child(l)
	_said.add_theme_font_size_override("font_size", 21)
	_doing.add_theme_font_size_override("font_size", 15)
	_doing.add_theme_color_override("font_color", InspectorUi.DIM)
	var log := SeatLog.of(main)
	log.entry_added.connect(_on_entry)
	var seats := PackedStringArray([Wingmen.of(main).driving_seat()]) if _duel == null else _duel.seat_ids
	for seat in seats:
		for e in log.entries(seat, 60):
			_on_entry(seat, e)


func _process(_delta: float) -> void:
	if _duel != null:
		_doing.text = _duel.score_line()
		_frame_duel()
	elif main.player != _ship and is_instance_valid(main.player) and main.player.is_inside_tree():
		_ship = main.player
		ctx.select(_ship)
		ctx.cam.focus(_ship)


func _on_entry(seat_id: String, e: Dictionary) -> void:
	match str(e.get("k", "")):
		"thought":
			var seat := main.seats.get_seat(seat_id)
			var who := Observer.clean(seat.display_name, 24) if seat != null else seat_id
			if _duel == null:
				_said.text = "%s: %s" % [who, str(e.get("text", ""))]
				return
			_words[seat_id] = "%s: %s" % [who, Observer.clean(str(e.get("text", "")), Tuning.g().mp_heard_chars)]
			var lines: Array[String] = []
			for id in _duel.seat_ids:
				if _words.has(id):
					lines.append(str(_words[id]))
			_said.text = "\n".join(lines)
		"intent":
			if _duel == null:
				_doing.text = AgentsPage.entry_text(e)


## Side on to the line between the two ships (the first on the left), far enough that both fit.
func _frame_duel() -> void:
	var a := _duel.ships[0]
	var b := _duel.ships[1]
	var cam := ctx.cam
	if a == null or b == null or not is_instance_valid(a) or not is_instance_valid(b):
		return
	if cam.mode != InspectorCam.Mode.FREE or (_followed and not cam.global_transform.is_equal_approx(_pose)):
		return   # the person has the camera
	var pa := a.com_world()
	var pb := b.com_world()
	var side := (pb - pa).cross(Vector3.UP)
	side = side.normalized() if side.length() > 0.01 else Vector3.BACK
	var mid := (pa + pb) * 0.5
	cam.look_from(mid + (side + Vector3.UP * 0.35).normalized() * maxf(pa.distance_to(pb) * 0.75, 130.0), mid)
	_pose = cam.global_transform
	_followed = true
