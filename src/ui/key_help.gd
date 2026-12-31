class_name KeyHelp
extends Control
## The F1 list: every row of `InputSetup.GROUPS` with the key it has now, in four columns over the flying game.

const COL_W := 350.0
const KEY_W := 128.0
const ROW_H := 23.0
const PAD := 20.0
const TOP := 70.0
const FONT_SIZE := 17
## Rows of the Build group in the second column; the rest of it fills the third.
const BUILD_SPLIT := 18

var _font: Font


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	z_index = 50   # over the other panels of the HUD layer
	_font = ThemeDB.fallback_font


func _process(_delta: float) -> void:
	if visible:
		size = get_viewport_rect().size
		queue_redraw()


## Four columns of [key, text]; a row with an empty key is a heading.
static func columns() -> Array[Array]:
	var by_name := {}
	for g: Array in InputSetup.GROUPS:
		var rows: Array = []
		for r: Array in g[1]:
			var action := r[0] as String
			if not InputSetup.listed(action):
				continue
			var key := action.substr(1) if action.begins_with("=") else InputSetup.label(action)
			rows.append([key, r[1]])
		by_name[g[0]] = rows
	var build := by_name["Build"] as Array
	return [
		[["", "Fly"]] + (by_name["Fly"] as Array) + [["", "Fight"]] + (by_name["Fight"] as Array),
		[["", "Build"]] + build.slice(0, BUILD_SPLIT),
		[["", "Build, continued"]] + build.slice(BUILD_SPLIT),
		[["", "Screens"]] + (by_name["Screens"] as Array),
	]


## The box of the list on a canvas of this size.
static func box(view: Vector2) -> Rect2:
	var rows := 0
	for c in columns():
		rows = maxi(rows, c.size())
	var s := Vector2(COL_W * 4.0 + PAD * 2.0, (rows + 2) * ROW_H + PAD * 2.0)
	return Rect2(Vector2((view.x - s.x) * 0.5, TOP), s)


func _draw() -> void:
	var b := box(size)
	draw_rect(b, Color(0.04, 0.06, 0.09, 0.96))
	var cols := columns()
	var origin := b.position + Vector2(PAD, PAD + ROW_H - 6.0)
	_write(origin, InputSetup.expand("All keys     {help}: close     Change them: {pause}, then Options"), StartScreen.ACCENT, b.size.x)
	for i in cols.size():
		var at := origin + Vector2(i * COL_W, ROW_H * 2.0)
		for r: Array in cols[i]:
			if (r[0] as String) == "":
				_write(at, r[1] as String, StartScreen.ACCENT, COL_W)
			else:
				_write(at, r[0] as String, Hud.COL_TEXT, KEY_W - 8.0)
				_write(at + Vector2(KEY_W, 0.0), r[1] as String, Hud.COL_DIM, COL_W - KEY_W - 8.0)
			at.y += ROW_H


func _write(at: Vector2, text: String, col: Color, width: float) -> void:
	draw_string(_font, at, text, HORIZONTAL_ALIGNMENT_LEFT, width, FONT_SIZE, col)
