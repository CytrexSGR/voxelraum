class_name BuildPanel
extends Control
## Build mode overlay: reason beside the cursor a block cannot go there, group tabs, palette rows with
## costs and locks, tool bar, move / mirror / size / match face switches, paint colours, box depth and clipboard info, storage,
## shipyard level, key help; the block size and the refusal beside the cursor. Everything on the panel is clickable; the panel area swallows presses so a click on it never
## builds, the rest of the screen stays free for the world. L (or the Library button) opens the
## BlueprintDialog. Outside build mode it only shows "B: Build" near the station.
## Scales with the viewport height (1.0 at 1080p, at most 2.0). On a small screen the help shrinks first, then the palette rows.

const COL_TEXT := Color(0.85, 0.93, 1.0, 0.95)
const COL_DIM := Color(0.85, 0.93, 1.0, 0.55)
const COL_GOOD := Color(0.5, 1.0, 0.6)
const COL_BAD := Color(1.0, 0.45, 0.35)
## Cursor text of an amber (partial) paste ghost: what is left out. The same amber as `BuildGhost.COL_PARTIAL`.
const COL_PART := Color(1.0, 0.78, 0.2)
const COL_ACCENT := Color(0.35, 0.9, 1.0)
const COL_SEL := Color(0.35, 0.9, 1.0, 0.22)
const COL_HOVER := Color(1.0, 1.0, 1.0, 0.10)
const COL_BTN := Color(1.0, 1.0, 1.0, 0.07)
const MARGIN := 28.0
const WIDTH := 440.0
const PAD := 14.0
const ROW := 25.0
const TOP := 56.0
const SWATCH := 22.0
const HINT_DELAY := 0.8
## The pointer has to stay within AIM_SLACK px for AIM_REST s before the ghost under it counts as aimed at.
const AIM_REST := 0.15
const AIM_SLACK := 3.0
## Second line of a weapon, shield or armour row (stats), and the vertical room it takes.
const DETAIL := 15.0
const DETAIL_SIZE := 12
## Height of a palette row without its second line, and side of the block's picture in it.
const BLOCK_ROW := 38.0
const ICON := 40.0
## Left edge of the names, right of the pictures.
const NAME_X := 62.0
## Dark enough that the text reads over a sunlit hull.
const COL_BACK := Color(0.015, 0.025, 0.04, 0.8)
## Flavour stats that are better when the multiplier is below 1 (times, delays).
const FLAVOUR_INVERSE: Array[String] = ["reload_s", "salvo_gap_s", "delay_s", "collapse_s", "lock_s"]
const FLAVOUR_STAT_NAME := {
	"amount": "damage", "rate": "fire rate", "range_m": "range", "speed": "shot speed", "radius": "blast radius",
	"reload_s": "reload", "salvo_gap_s": "salvo gap", "lifetime_s": "flight time", "lock_s": "lock time",
	"regen": "regen", "capacity": "capacity", "delay_s": "recharge delay", "collapse_s": "recovery",
}
const FLAVOUR_FAMILY_NAME := {"laser": "laser", "kinetic": "kinetic", "missile": "missile", "pd": "point defense", "shield": "shield"}
## Tool bar: tool, label, action whose key it shows. "{action}" in the hints and help is filled in by `InputSetup.expand`.
const TOOLS: Array[Dictionary] = [
	{"tool": BuildMode.Tool.PLACE, "label": "Place", "action": "build_place"},
	{"tool": BuildMode.Tool.BOX, "label": "Box", "action": "build_tool_box"},
	{"tool": BuildMode.Tool.COPY, "label": "Copy", "action": "build_tool_copy"},
	{"tool": BuildMode.Tool.PASTE, "label": "Paste", "action": "build_tool_paste"},
	{"tool": BuildMode.Tool.PAINT, "label": "Paint", "action": "build_tool_paint"},
	{"tool": BuildMode.Tool.REPLACE, "label": "Replace", "action": "build_tool_replace"},
]
const TOOL_HINT := {
	BuildMode.Tool.PLACE: "Place: left click builds, right click removes. {build_rotate_left}/{build_rotate_right} roll the view, or turn a module. Shift+click a part to fit items.",
	BuildMode.Tool.BOX: "Box: drag on a layer to fill it, Shift+drag clears. {build_depth_less} and {build_depth_more} set the depth.",
	BuildMode.Tool.COPY: "Copy: drag a box around a part. Letting go copies it and switches to paste.",
	BuildMode.Tool.PASTE: "Paste: click places, {build_rotate_left}/{build_rotate_right} turn, {build_flip} flips, {build_tumble} tumbles (+Shift). {build_library}: library",
	BuildMode.Tool.PAINT: "Paint: click or drag over blocks. Shift+click picks a colour, {build_colour_next} cycles colours.",
	BuildMode.Tool.REPLACE: "Replace with the picked block: click an area, drag a box, Shift+click all",
}
const HELP: Array[String] = [
	"Left click: place (drag: row)   Right click: remove   +Shift: one block",
	"Shift+click a weapon, shield, thruster or cargo block: fit items",
	"Right drag: rotate   {build_rotate_left}/{build_rotate_right}: roll   Wheel: zoom",
	"{arrows}, {build_step_up}, {build_step_down}: move the ghost one cell",
	"  with Shift: size   with Alt: lock axis   {build_size_reset}: reset   {build_piece}: piece size 1 2 4",
	"{build_confirm}: place   {build_delete}: remove   {build_face}: match face",
	"{build_mirror} {build_mirror_y} {build_mirror_z}: mirror x y z   with Shift: move plane   {build_radial}: x4",
	"{build_tool_replace}: replace   pasting: {build_flip} flip, {build_tumble} tumble",
	"1-9 block   0 group   Shift+wheel: all   {build_rotate_left}/{build_rotate_right}: turn module",
	"{build_focus}: focus   {thrust_forward}{strafe_left}{thrust_back}{strafe_right}, middle drag: move view   {build_switch}: station / ship",
	"{build_undo} undo   {build_redo} redo   {build_upgrade} upgrade",
	"{pause}: back, then leave   {build_toggle}: leave build mode",
]
## The help of a small screen.
const HELP_SHORT: Array[String] = [
	"{arrows} move   +Shift size   +Alt lock   {build_confirm} place",
	"{pause}: back, then leave   {build_toggle}: leave build mode",
]
## The help of the tight form: the one line he cannot do without.
const HELP_TIGHT: Array[String] = [
	"{build_confirm} place   {pause}: back   {build_toggle}: leave build mode",
]
## Row height of the small-screen palette.
const ROW_TIGHT := 20.0
## Rows of the list of items that fit the selected part; the rest is counted.
const FIT_ROWS := 6
const NOTHING_FITS := "Nothing in the %s fits here. Shops, hoards and your workshop have parts."
## A screen position no ray through it can hit anything from.
## The live numbers are worked out at most 4 times a second.
const STATS_MS := 250
const NOWHERE := Vector2(-100000.0, -100000.0)

var build: BuildMode

var _font: Font
var _k := 1.0
var _area: Control
var _dialog: BlueprintDialog
var _icons: BlockIcons
var _hooked: BuildMode = null
var _hits: Array[Dictionary] = []  # {rect: Rect2, kind: String, arg: int}
var _hover := -1
var _panel_rect := Rect2()
var _dry := false
## True when the full panel would be taller than the screen: only the short key help is shown.
var _compact := false
## True when that is still too tall: lower rows, stats and a second price line only for the selected block.
var _tight := false
## Body-local metres of the cell the panel's lock switches lock at (INF: none aimed at yet), and the body it is on.
var _aim_spot := Vector3.INF
var _aim_body := 0
var _rest_at := NOWHERE
var _rest_t := 0.0
var _hint_tool := -1
var _hint_wait := 0.0
var _stats: Dictionary = {}
var _stats_key: Array = []
var _stats_msec := 0
## The items the list of the selected part shows, in row order (the "fit" hits index into it).
var _fit_ids: Array[String] = []


func _ready() -> void:
	position = Vector2.ZERO
	_fit()
	get_viewport().size_changed.connect(_fit)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_font = ThemeDB.fallback_font
	# The press catcher: PASS so releases still reach BuildMode (a drag ending over the panel must end).
	_area = Control.new()
	_area.name = "PanelArea"
	_area.mouse_filter = Control.MOUSE_FILTER_PASS
	_area.gui_input.connect(_on_area_input)
	_area.mouse_exited.connect(func() -> void: _hover = -1)
	add_child(_area)
	_dialog = BlueprintDialog.new()
	_dialog.name = "BlueprintDialog"
	add_child(_dialog)
	_icons = BlockIcons.new()
	add_child(_icons)
	_hook()


func _fit() -> void:
	size = get_viewport_rect().size
	_k = clampf(size.y / 1080.0, 1.0, 2.0)


## Stats line under a palette row: `Weapons.describe` for weapons, capacity and regen for shield
## generators, one line for titanium armour, "" for everything else.
static func row_detail(id: int) -> String:
	var wd := Weapons.for_block(id)
	if wd != null:
		return Weapons.describe(wd)
	var sd := Weapons.shield_def(id)
	if sd != null:
		return "Shield %d - regen %d/s - %d s down if broken" % [roundi(sd.capacity), roundi(sd.regen), roundi(sd.collapse_s)]
	if id == Blocks.ARMOR_T:
		return "Titanium armor - lasers do half damage"
	if Modules.HANGARS.has(id):
		return hangar_detail(id)
	if id == Blocks.MINING_RIG:
		return "Digs %d-%d ore an hour, %dx in a belt, %d at home - %d fill the claim" % [roundi(MiningRig.RATE),
			roundi(MiningRig.INNER_RATE), roundi(MiningRig.BELT_MULT), roundi(MiningRig.HOME_RATE), MiningRig.USEFUL]
	return ""


## Stats line of a hangar row: the drones it holds and the free lane above it ("Drones 4 combat, 2 interceptor - keep 3 cells free above").
static func hangar_detail(id: int) -> String:
	var mix := DesignSheet.drone_mix(id)
	var kinds: Array[String] = []
	for k: Variant in mix:
		kinds.append("%d %s" % [mix[k], k])
	var ys := {}
	for o in Modules.clearance(id, 0):
		ys[o.y] = true
	return "Drones %s - keep %d cells free above" % [", ".join(kinds), ys.size()]


## "Cranefolk style: +10 % kinetic damage" for a faction with a flavour row, "" otherwise.
static func flavour_line(faction_id: String) -> String:
	var row: Variant = Weapons.flavour().get(faction_id, null)
	if faction_id == "" or not (row is Dictionary):
		return ""
	var parts: Array[String] = []
	for fam: String in (row as Dictionary):
		var stats: Variant = (row as Dictionary)[fam]
		if not (stats is Dictionary):
			continue
		for key: String in (stats as Dictionary):
			var m: float = (stats as Dictionary)[key] as float
			var pct := roundi((m - 1.0) * 100.0)
			if pct == 0:
				continue
			var fam_s := FLAVOUR_FAMILY_NAME.get(fam, fam) as String
			var what := FLAVOUR_STAT_NAME.get(key, key) as String
			if FLAVOUR_INVERSE.has(key):
				# times and delays: below 1 is better, "10 % faster missile reload"
				parts.append("%d %% %s %s %s" % [absi(pct), "faster" if m < 1.0 else "slower", fam_s, what])
			else:
				parts.append("%s%d %% %s %s" % ["+" if m > 1.0 else "-", absi(pct), fam_s, what])
	if parts.is_empty():
		return ""
	var fd := Factions.get_def(faction_id)
	var nm := fd.display_name if fd != null and fd.display_name != "" else faction_id.capitalize()
	return "%s style: %s" % [nm, ", ".join(parts)]


## Flavour line of the body being edited ("" when its kit has none).
func target_flavour() -> String:
	if not is_instance_valid(build) or not is_instance_valid(build.target):
		return ""
	return flavour_line(Weapons.faction_of_kit(build.target.faction))


## Connects to the BuildMode (it is set after construction).
func _hook() -> void:
	if build == _hooked:
		return
	if is_instance_valid(_hooked):
		_hooked.library_requested.disconnect(open_library)
		_hooked.tool_changed.disconnect(_on_tool_changed)
		_hooked.left.disconnect(_clear_hints)
	_hooked = build
	if is_instance_valid(build):
		build.library_requested.connect(open_library)
		build.tool_changed.connect(_on_tool_changed)
		build.left.connect(_clear_hints)
		_dialog.build = build


func open_library() -> void:
	if is_instance_valid(build) and build.active:
		_dialog.open()


func library_open() -> bool:
	return _dialog != null and _dialog.visible


func dialog() -> BlueprintDialog:
	return _dialog


## Clicking through the tools must not use up their hints. The hint of a tool is therefore queued only after the tool stayed selected for HINT_DELAY seconds.
func _clear_hints() -> void:
	_hint_tool = -1
	var hud := build.hud if is_instance_valid(build) else null
	if hud != null and hud.hints != null:
		hud.hints.clear()


func _on_tool_changed(t: int) -> void:
	var hud := build.hud if is_instance_valid(build) else null
	if hud != null and hud.hints != null:
		hud.hints.clear()  # the old tool's hint must not stay up while the new tool is active
	_hint_tool = t
	_hint_wait = HINT_DELAY


func _tick_hint(delta: float) -> void:
	if _hint_tool < 0:
		return
	_hint_wait -= delta
	if _hint_wait > 0.0:
		return
	var t := _hint_tool
	_hint_tool = -1
	var hud := build.hud if is_instance_valid(build) else null
	if hud != null and hud.hints != null and TOOL_HINT.has(t) and is_instance_valid(build) and build.tool == t:
		hud.hints.show_once("build_tool_%d" % t, InputSetup.expand(TOOL_HINT[t] as String))


func _process(delta: float) -> void:
	_hook()
	ProductionView.sync(build)
	_tick_hint(delta)
	var on := is_instance_valid(build) and build.active and is_instance_valid(build.station)
	_area.visible = on
	if on:
		_area.position = _panel_rect.position
		_area.size = _panel_rect.size
		_track_aim(delta)
	queue_redraw()


## Keeps the stepped cell, else the one the ghost showed when the pointer last rested on the world: what it crosses on
## the way to a switch does not count.
func _track_aim(delta: float) -> void:
	var body := build.target
	if not is_instance_valid(body):
		return
	if body.get_instance_id() != _aim_body:
		_aim_body = body.get_instance_id()
		_aim_spot = Vector3.INF
		_rest_t = 0.0
	if build.stepper.stepped:
		_aim_spot = BuildCursor.cell_to_metres(body, build.stepper.cell(body))
		_rest_at = build.cursor
		_rest_t = 0.0
	elif build.cursor.distance_to(_rest_at) > AIM_SLACK:
		_rest_at = build.cursor
		_rest_t = 0.0
	else:
		_rest_t += delta
		if _rest_t >= AIM_REST and not build.pick_info.is_empty() and not _panel_rect.has_point(build.cursor):
			_aim_spot = BuildCursor.cell_to_metres(body, build.pick_info["place"] as Vector3i)


# --- drawing helpers -----------------------------------------------------------------------

func _text(pos: Vector2, s: String, col: Color, fsize := 17, align := HORIZONTAL_ALIGNMENT_LEFT, width := -1.0) -> void:
	if _dry:
		return
	var fs := roundi(float(fsize) * _k)
	_font.draw_string(get_canvas_item(), pos + Vector2(1.5, 1.5), s, align, width, fs, Color(0, 0, 0, 0.65))
	_font.draw_string(get_canvas_item(), pos, s, align, width, fs, col)


func _box(r: Rect2, col: Color) -> void:
	if not _dry:
		draw_rect(r, col)


func _frame(r: Rect2, col: Color, w := 2.0) -> void:
	if not _dry:
		draw_rect(r, col, false, w * _k)


## Registers a clickable rect (real pass only) and draws its hover highlight.
func _hit(r: Rect2, kind: String, arg: int) -> void:
	if _dry:
		return
	_hits.append({"rect": r, "kind": kind, "arg": arg})
	if _hover == _hits.size() - 1:
		draw_rect(r, COL_HOVER)


func _draw() -> void:
	if not is_instance_valid(build) or not is_instance_valid(build.station) or not is_instance_valid(build.player):
		return
	if not build.active:
		if build.can_enter() and build.station_in_reach():
			_text(Vector2(size.x * 0.5 - 200.0 * _k, size.y - 70.0 * _k), InputSetup.expand("{build_toggle}: Build"), COL_ACCENT, 22, HORIZONTAL_ALIGNMENT_CENTER, 400.0 * _k)
		return
	_draw_cursor_hint()
	_draw_panel()
	_draw_message()


## No crosshair in build mode: the mouse cursor picks. Beside it float the block size when it is not 1 x 1 x 1, and the
## reason a block cannot go there (red) or what a partial plan leaves out (amber).
func _draw_cursor_hint() -> void:
	if build.pick_info.is_empty() and not build.placer.active:
		return
	var lines := cursor_lines()
	if lines.is_empty():
		return
	var fs := roundi(17.0 * _k)
	var all := "\n".join(lines)
	var r := hint_rect(_font, all, fs, build.cursor, _k, size, _panel_rect.position.x)
	var wrap := hint_width(_k, size, _panel_rect.position.x)
	var y := r.position.y + _font.get_ascent(fs)
	for i in lines.size():
		var is_size := i == 0 and lines[0] == build.cursor_size_text() and not build.placer.active
		var good := build.placer.why == "" if build.placer.active else build.ghost_good
		var col := COL_TEXT if is_size else (COL_GOOD if good else cursor_hint_colour(build.ghost_partial))
		var base := Vector2(r.position.x, y)
		_font.draw_multiline_string(get_canvas_item(), base + Vector2(1.5, 1.5), lines[i], HORIZONTAL_ALIGNMENT_LEFT, wrap, fs, -1, Color(0, 0, 0, 0.65))
		_font.draw_multiline_string(get_canvas_item(), base, lines[i], HORIZONTAL_ALIGNMENT_LEFT, wrap, fs, -1, col)
		y += _font.get_multiline_string_size(lines[i], HORIZONTAL_ALIGNMENT_LEFT, wrap, fs).y


## What the cursor text says, top to bottom: the size, then the reason; either may be missing. The size is left out while
## the message in the middle of the screen says the same.
func cursor_lines() -> Array[String]:
	var out: Array[String] = []
	if build.placer.active:
		out.append(build.placer.why if build.placer.why != "" else "Click: found the outpost here")
		return out
	var size_line := build.cursor_size_text()
	if build.message_t > 0.0 and build.message == "Size " + size_line:
		size_line = ""
	for line: String in [size_line, build.ghost_reason]:
		if line != "":
			out.append(line)
	return out


## Colour of the cursor text: amber for a partial paste (what is left out), red for every refusal.
static func cursor_hint_colour(partial: bool) -> Color:
	return COL_PART if partial else COL_BAD


## Wrap width of the cursor text: at most 360 px (scaled), and never wider than the space left of the build panel.
static func hint_width(k: float, view: Vector2, panel_left: float) -> float:
	var edge := 8.0 * k
	return clampf(minf(360.0 * k, minf(panel_left, view.x) - 2.0 * edge), 40.0, 360.0 * k)


## Where the cursor text goes: beside the cursor, wrapped to at most 360 px (scaled), pushed left so it ends before the build
## panel (`panel_left`) and never leaves the viewport `view`. Returns the box of the wrapped text.
static func hint_rect(font: Font, text: String, fs: int, cursor: Vector2, k: float, view: Vector2, panel_left: float) -> Rect2:
	var edge := 8.0 * k
	var right := minf(panel_left, view.x) - edge
	var max_w := hint_width(k, view, panel_left)
	var tsize := font.get_multiline_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, max_w, fs)
	var x := cursor.x + 18.0 * k
	x = minf(x, right - tsize.x)
	x = maxf(x, edge)
	var y := cursor.y + 30.0 * k - font.get_ascent(fs)
	y = clampf(y, edge, maxf(view.y - tsize.y - edge, edge))
	return Rect2(Vector2(x, y), tsize)


func _draw_message() -> void:
	if build.message_t <= 0.0 or build.message == "":
		return
	var a := clampf(build.message_t / 0.6, 0.0, 1.0)
	var col := COL_GOOD if build.message_good else COL_BAD
	col.a = a
	# A refusal that names the way out is longer than a line: it wraps, clear of the panel.
	var wide := minf(900.0 * _k, size.x - 2.0 * taken_width() - 40.0 * _k)
	var at := Vector2(size.x * 0.5 - wide * 0.5, size.y * 0.72)
	var fs := roundi(24.0 * _k)
	_font.draw_multiline_string(get_canvas_item(), at + Vector2(1.5, 1.5), build.message, HORIZONTAL_ALIGNMENT_CENTER, wide, fs, -1, Color(0, 0, 0, 0.65 * a))
	_font.draw_multiline_string(get_canvas_item(), at, build.message, HORIZONTAL_ALIGNMENT_CENTER, wide, fs, -1, col)


## Width the open panel covers at the right edge, 0 while build mode is off.
func taken_width() -> float:
	return size.x - _panel_rect.position.x if build != null and build.active and _panel_rect.size.x > 0.0 else 0.0


func _draw_panel() -> void:
	var k := _k
	var left := size.x - (WIDTH + MARGIN) * k
	var height := _fit_form(left)
	_panel_rect = Rect2(left, (TOP - 30.0) * k, WIDTH * k, height + 24.0 * k)
	draw_rect(_panel_rect, COL_BACK)
	draw_rect(Rect2(_panel_rect.position, Vector2(2.0 * k, _panel_rect.size.y)), Color(COL_ACCENT, 0.55))
	_hits.clear()
	_layout(left)


## Picks the longest form of the panel that fits the screen and returns its content height.
func _fit_form(left: float) -> float:
	_dry = true
	_compact = false
	_tight = false
	var height := _layout(left)
	if TOP * _k + height > size.y:
		_compact = true
		height = _layout(left)
	if TOP * _k + height > size.y:
		_tight = true
		height = _layout(left)
	_dry = false
	return height


func _groups() -> Array[Dictionary]:
	return build.groups()


## Group index shown: group_idx clamped to the groups of the current target.
func _group_index() -> int:
	return clampi(build.group_idx, 0, maxi(_groups().size() - 1, 0))


## Lays the panel out (and draws it unless `_dry`). Returns the content height in pixels.
func _layout(left: float) -> float:
	var k := _k
	var st := build.station
	var ship_mode := build.target_is_ship()
	var x := left + PAD * k
	var inner := (WIDTH - 2.0 * PAD) * k
	var y0 := TOP * k
	var y := y0
	var row := ROW * k
	# Title
	_text(Vector2(x, y), "Build mode: " + ("Ship" if ship_mode else ("Station" if build.site == st else "Outpost")), COL_ACCENT, 21)
	if st.free_build:   # creative: the title row has room, so the panel gets no taller
		var fresh := Rect2(x + inner - 110.0 * k, y - 18.0 * k, 110.0 * k, 24.0 * k)
		_box(fresh, COL_BTN)
		_hit(fresh, "newship", 0)
		_text(Vector2(fresh.position.x, y - 1.0 * k), "New ship", COL_TEXT, 15, HORIZONTAL_ALIGNMENT_CENTER, fresh.size.x)
	y += (22.0 * k) if _tight else row + 2.0 * k
	if build.placer.active:
		return _placing_view(x, y, inner) - y0 + 6.0 * k
	if ship_mode and build.placer.offered():
		var found := Rect2(x, y - 18.0 * k, inner, 28.0 * k)
		_box(found, COL_SEL)
		_frame(found, COL_ACCENT, 1.5)
		_hit(found, "found", 0)
		_text(Vector2(x, y + 1.0 * k), "Found an outpost here", COL_ACCENT, 17, HORIZONTAL_ALIGNMENT_CENTER, inner)
		y += (30.0 if _tight else 36.0) * k
	if build.selected_mount() != Modules.NONE:
		return _mount_view(x, y, inner) - y0 + 6.0 * k
	# The purse in use and its stock: items flow left to right and wrap at the panel edge (four-digit stocks do not fit one line)
	var purse := build.purse()
	var line_h := (15.0 if _tight else 19.0) * k
	var stock_size := 12 if _tight else 15
	var from := "Creative:" if st.free_build else purse.label() + ":"
	_text(Vector2(x, y), from, COL_DIM, stock_size)
	var cx := x + _font.get_string_size(from, HORIZONTAL_ALIGNMENT_LEFT, -1, roundi(float(stock_size) * k)).x + (12.0 if _tight else 18.0) * k
	var gratis := st.free_build
	if gratis:
		_text(Vector2(cx, y), "everything is free", COL_GOOD, stock_size)
	for item: String in Economy.ITEMS:
		if gratis:
			break
		var have := floorf(purse.amount(item))
		if have <= 0.0 and (item == Economy.IRON_ORE or item == Economy.CRYSTAL_ORE or not Economy.LEGACY_ITEMS.has(item)):
			continue
		var label := "%s %d" % [Economy.ITEM_NAME[item] as String, int(have)]
		var w := _font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, roundi(float(stock_size) * k)).x
		if cx > x and cx + w > x + inner:
			cx = x
			y += line_h
		_text(Vector2(cx, y), label, COL_TEXT, stock_size)
		cx += w + (12.0 if _tight else 18.0) * k
	y += row - 2.0 * k
	# Group tabs
	var groups := _groups()
	var gi := _group_index()
	var tab_w := inner / float(maxi(groups.size(), 1))
	for g in groups.size():
		var r := Rect2(x + tab_w * float(g), y - 18.0 * k, tab_w - 4.0 * k, 26.0 * k)
		_box(r, COL_SEL if g == gi else COL_BTN)
		if g == gi:
			_frame(r, COL_ACCENT, 1.5)
		_hit(r, "group", g)
		_text(Vector2(r.position.x, y - 1.0 * k), groups[g]["name"] as String, COL_TEXT if g == gi else COL_DIM, 15, HORIZONTAL_ALIGNMENT_CENTER, r.size.x)
	y += (26.0 * k) if _tight else row + 4.0 * k
	# Palette rows of the group
	var ids := _group_ids(gi)
	var sel := build.selected_block()
	if not _dry and _icons != null and is_instance_valid(build.target):
		_icons.show_blocks(ids, build.target.faction, build.paint_idx)
	for i in ids.size():
		var id := ids[i]
		var locked := build.is_locked(id)
		var cost := Economy.cost_of(id)
		var detail := row_detail(id) if not _tight or id == sel else ""
		var label := build.block_label(id)
		var kit := Economy.kit_item(id)
		var price := Economy.cost_text(cost) if not gratis else ""
		var price_col := COL_TEXT if purse.can_afford(cost) else COL_BAD
		if locked:
			var why := build.lock_text(id).trim_prefix("Locked: ")
			price = why.substr(0, 1).to_upper() + why.substr(1)
			price_col = COL_BAD
		elif kit != "" and not gratis and purse.amount(kit) >= 1.0:
			price = "1 " + Economy.item_name(kit)
			price_col = COL_GOOD
		# A price that would run into the name gets a line of its own; on a small screen only the selected one, the rest shrink.
		var wide := not price_beside_name(label, price, _k)
		var under := wide and (not _tight or id == sel)
		var price_size := 14
		if wide and not under:
			var name_w := _font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, roundi(16.0 * k)).x
			price_size = _fit_size(price, inner - (NAME_X + 10.0) * k - name_w, 14)
		var extra := DETAIL * k if under else 0.0
		var lines := (ROW_TIGHT if _tight else ROW) * k + extra + (DETAIL * k if detail != "" else 0.0)
		var rh := lines if _tight else maxf(lines, BLOCK_ROW * k)
		var rr := Rect2(x - 8.0 * k, y - (16.0 if _tight else 18.0) * k, inner + 16.0 * k, rh)
		if id == sel:
			_box(rr, COL_SEL)
		_hit(rr, "row", i)
		var ty := y + (rh - lines) * 0.5
		_text(Vector2(x, ty), str(i + 1), COL_DIM, 15)
		_draw_icon(id, Vector2(x + 37.0 * k, rr.get_center().y), locked)
		_text(Vector2(x + NAME_X * k, ty), label, COL_DIM if locked else COL_TEXT, 16)
		_text(Vector2(x, ty + extra), price, price_col, price_size, HORIZONTAL_ALIGNMENT_RIGHT, inner)
		if detail != "":
			var avail := inner - NAME_X * k
			_text(Vector2(x + NAME_X * k, ty + extra + 13.0 * k), detail, COL_DIM, _fit_size(detail, avail, DETAIL_SIZE))
		y += rh
	var flav := target_flavour() if not _tight and gi < groups.size() and _group_has_detail(ids) else ""
	if flav != "":
		_text(Vector2(x, y - 4.0 * k), flav, COL_GOOD, _fit_size(flav, inner, 13))
		y += row - 6.0 * k
	y += 6.0 * k
	# Tool bar
	var tw := inner / float(TOOLS.size())
	for t in TOOLS.size():
		var tool_id := TOOLS[t]["tool"] as int
		var r := Rect2(x + tw * float(t), y - 18.0 * k, tw - 4.0 * k, 38.0 * k)
		var active := build.tool == tool_id
		var usable := tool_id != BuildMode.Tool.PASTE or build.clipboard != null
		_box(r, COL_SEL if active else COL_BTN)
		if active:
			_frame(r, COL_ACCENT, 1.5)
		_hit(r, "tool", tool_id)
		_text(Vector2(r.position.x, y - 2.0 * k), TOOLS[t]["label"] as String, COL_TEXT if usable else COL_DIM, 15, HORIZONTAL_ALIGNMENT_CENTER, r.size.x)
		_text(Vector2(r.position.x, y + 13.0 * k), InputSetup.label(TOOLS[t]["action"] as String), COL_ACCENT if active else COL_DIM, 12, HORIZONTAL_ALIGNMENT_CENTER, r.size.x)
	y += (40.0 if _tight else 44.0) * k
	y = _switches(x, y, inner)
	# Paint colours
	_text(Vector2(x, y), InputSetup.expand("Colour ({build_colour_next})" if build.paint_idx == 0 else "Colour %d ({build_colour_next})" % build.paint_idx), COL_DIM, 13)
	var lib := Rect2(x + inner - 104.0 * k, y - 17.0 * k, 104.0 * k, 22.0 * k)
	_box(lib, COL_BTN)
	_hit(lib, "library", 0)
	_text(Vector2(lib.position.x, y - 1.0 * k), InputSetup.expand("{build_library}  Library"), COL_TEXT, 15, HORIZONTAL_ALIGNMENT_CENTER, lib.size.x)
	y += 8.0 * k
	var swatch := (16.0 if _tight else SWATCH) * k
	var n := Blocks.PAINT.size()
	var sw := inner / float(n)
	for c in n:
		var r := Rect2(x + sw * float(c), y, sw - 2.0 * k, swatch)
		if c == 0:
			_box(r, Color(0.08, 0.09, 0.11))
			if not _dry:
				draw_line(r.position + Vector2(2, r.size.y - 2), r.position + Vector2(r.size.x - 2, 2), COL_BAD, 1.5 * k)
		elif build.paint_usable(c):
			_box(r, Blocks.PAINT[c])
		else:
			_box(r, Blocks.PAINT[c].darkened(0.65))
			if not _dry:
				draw_line(r.position + Vector2(3, 3), r.position + r.size - Vector2(3, 3), COL_BAD, 1.5 * k)
				draw_line(r.position + Vector2(r.size.x - 3, 3), r.position + Vector2(3, r.size.y - 3), COL_BAD, 1.5 * k)
		if c == build.paint_idx:
			_frame(r.grow(2.0 * k), Color.WHITE, 2.0)
		_hit(r, "paint", c)
	y += swatch + (14.0 if _tight else 20.0) * k
	# Box depth and clipboard
	if build.tool == BuildMode.Tool.BOX or build.tool == BuildMode.Tool.COPY:
		_text(Vector2(x, y), InputSetup.expand(build.depth_text() + "  ({build_depth_less} {build_depth_more} changes)"), COL_TEXT, 15)
		y += row - 3.0 * k
	if build.clipboard != null and build.tool == BuildMode.Tool.PASTE:
		var cs := build.clipboard.size
		var turned := "" if build.paste_turns % 4 == 0 else "  turned %d deg" % (posmod(build.paste_turns, 4) * 90)
		turned += ("  flipped" if build.paste_flip else "") + ("  tumbled" if build.paste_tip != 0 else "")
		_text(Vector2(x, y), "Clipboard %dx%dx%d, %d cells%s" % [cs.x, cs.y, cs.z, build.clipboard.count(), turned], COL_TEXT, 15)
		y += row - 3.0 * k
		if not gratis:
			var cc := build.clipboard.cost()
			_text(Vector2(x, y), "Costs " + (Economy.cost_text(cc) if not cc.is_empty() else "nothing"), COL_TEXT if purse.can_afford(cc) else COL_BAD, 14)
			y += row - 3.0 * k
	elif build.tool == BuildMode.Tool.PASTE:
		_text(Vector2(x, y), InputSetup.expand("Clipboard empty: copy a box ({build_tool_copy}) or load one ({build_library})"), COL_BAD, 14)
		y += row - 3.0 * k
	# Ship / station status; the tight form has no air around it
	var gap := 0.0 if _tight else 4.0 * k
	y += gap
	if _tight:
		row = ROW_TIGHT * k
	y = _strip(x, y, inner)
	if ship_mode:
		var used := build.ship_blocks_used()
		var lim := build.ship_block_limit()
		var ct := build.class_text()
		var blocks := "Ship %d / %d blocks" % [used, lim]
		if _tight and ct != "":
			blocks += "   " + ct
			ct = ""
		_text(Vector2(x, y), blocks, COL_BAD if used >= lim else COL_TEXT, _fit_size(blocks, inner, 16))
		y += row
		if ct != "":
			_text(Vector2(x, y), ct, COL_TEXT, 15)
			y += row
	y = _yard(x, y, inner, row)
	if build.state != null and build.state.unlocked_kits().size() > 1:
		_text(Vector2(x, y), InputSetup.expand("{build_style_next}: Style ") + FactionKits.get_kit(build.target.faction).display_name if is_instance_valid(build.target) else "", COL_TEXT, 15)
		y += row
	y += gap
	for line in (HELP_TIGHT if _tight else (HELP_SHORT if _compact else HELP)):
		var shown := InputSetup.expand(line)
		_text(Vector2(x, y), shown, COL_DIM, _fit_size(shown, inner, 13))
		y += (ROW - 6.0) * k
	return y - y0 + 6.0 * k


## The shipyard's line, the same whether ship or station is edited: its level, or the key and price of the next one.
func _yard(x: float, y: float, inner: float, row: float) -> float:
	var st := build.station
	var lv := st.shipyard_level
	if build.upgrade_refusal() != "":
		_text(Vector2(x, y), "Shipyard level %d (at home)" % lv, COL_TEXT, 15)
	elif not st.has_shipyard():
		_text(Vector2(x, y), "No shipyard: level %d stays" % lv, COL_TEXT, 15)
	elif not build.station_in_reach():
		_text(Vector2(x, y), "Shipyard level %d" % lv, COL_TEXT, 15)
	elif lv >= Economy.SHIPYARD_MAX_LEVEL:
		_text(Vector2(x, y), "Shipyard level %d (max)" % lv, COL_TEXT, 16)
	else:
		# What is delivered already is off the price.
		var uc := Economy.shipyard_upgrade_cost(lv) if build.state == null else YardJobs.level_left(lv, YardJobs.level_goods(build.state))
		var head := "%s: Shipyard level %d" % [InputSetup.label("build_upgrade"), lv + 1]
		var price := Economy.cost_text(uc)
		var col := COL_TEXT if st.can_afford(uc) else COL_BAD
		if _fit_size(head + "  " + price, inner, 15) < 15:   # a long price gets its own row
			_text(Vector2(x, y), head, col, 15)
			y += row
			_text(Vector2(x, y), price, col, _fit_size(price, inner, 15))
		else:
			_text(Vector2(x, y), head + "  " + price, col, 15)
	return y + row


# --- founding an outpost ----------------------------------------------------------------------

## In place of the palette while an outpost's ghost is out: which design, what it takes, and the keys.
func _placing_view(x: float, y: float, inner: float) -> float:
	var k := _k
	var placer := build.placer
	_text(Vector2(x, y), "Found an outpost", COL_TEXT, 19)
	y += 28.0 * k
	_text(Vector2(x, y), placer.design_name(), COL_TEXT, _fit_size(placer.design_name(), inner, 16))
	y += 22.0 * k
	_text(Vector2(x, y), "%d m ahead" % roundi(placer.distance), COL_DIM, 15)
	y += 22.0 * k
	if not placer.extra.is_empty() and not build.station.free_build:
		var takes := "Takes from your hold: " + Economy.cost_text(placer.extra)
		_text(Vector2(x, y), takes, COL_TEXT, _fit_size(takes, inner, 14))
		y += 22.0 * k
	y += 10.0 * k
	var keys: Array[String] = ["Move the cursor to aim, click to found",
			"Wheel: distance   {build_rotate_left}/{build_rotate_right}: turn",
			"{build_tumble}: tip (+Shift)   {build_flip}: upside down", "Right drag: look around   {pause} or right click: cancel"]
	if placer.designs.size() > 1:
		keys.insert(1, "{build_group_next}: another design")
	for line in keys:
		var shown := InputSetup.expand(line)
		_text(Vector2(x, y), shown, COL_DIM, _fit_size(shown, inner, 14))
		y += 20.0 * k
	y += 10.0 * k
	var bw := (inner - 8.0 * k) * 0.5
	var cancel := Rect2(x, y - 18.0 * k, bw, 28.0 * k)
	_box(cancel, COL_BTN)
	_hit(cancel, "found_cancel", 0)
	_text(Vector2(x, y + 1.0 * k), "Cancel", COL_TEXT, 15, HORIZONTAL_ALIGNMENT_CENTER, bw)
	if placer.designs.size() > 1:
		var other := Rect2(x + bw + 8.0 * k, y - 18.0 * k, bw, 28.0 * k)
		_box(other, COL_BTN)
		_hit(other, "found_design", 0)
		_text(Vector2(other.position.x, y + 1.0 * k), "Next design", COL_TEXT, 15, HORIZONTAL_ALIGNMENT_CENTER, bw)
	return y + 22.0 * k


# --- the selected part ------------------------------------------------------------------------

## In place of the palette while a part is picked: what is on it, and what of the storage and hold goes there.
func _mount_view(x: float, y: float, inner: float) -> float:
	var k := _k
	var body := build.target
	var at := build.selected_mount()
	var home := build.docked_home()
	var block := body.grid.get_at(at.x, at.y, at.z)
	var fitted := body.grid.items.get(at, "") as String
	_text(Vector2(x, y), Blocks.NAME[block], COL_DIM, 15)
	y += 24.0 * k
	var head := "Fitted: " + (Items.title(fitted) if fitted != "" else "standard part")
	_text(Vector2(x, y), head, _tier_colour(fitted), _fit_size(head, inner, 17))
	y += 8.0 * k
	y = _pips(x, y, fitted)
	if fitted != "":
		for line in Items.lines(fitted):
			_text(Vector2(x, y), line, COL_TEXT, _fit_size(line, inner, 14))
			y += 18.0 * k
		var off := Rect2(x, y - 10.0 * k, 110.0 * k, 26.0 * k)
		_box(off, COL_BTN)
		_hit(off, "takeoff", 0)
		_text(Vector2(off.position.x, y + 8.0 * k), "Take off", COL_TEXT, 15, HORIZONTAL_ALIGNMENT_CENTER, off.size.x)
		y += 30.0 * k
	y += 12.0 * k
	var stock := Fitting.stock(body, build.player, home)
	_fit_ids = Fitting.fitting(body, at, stock)
	var where := "hold" if home == null else ("storage" if body == home else "storage or hold")
	if _fit_ids.is_empty():
		var none := NOTHING_FITS % where
		var fs := roundi(14.0 * k)
		var tall := _font.get_multiline_string_size(none, HORIZONTAL_ALIGNMENT_LEFT, inner, fs).y
		if not _dry:
			_font.draw_multiline_string(get_canvas_item(), Vector2(x, y), none, HORIZONTAL_ALIGNMENT_LEFT, inner, fs, -1, COL_DIM)
		y += tall + 6.0 * k
	else:
		_text(Vector2(x, y), "In the %s:" % where, COL_DIM, 14)
		y += 24.0 * k
		for i in mini(_fit_ids.size(), FIT_ROWS):
			y = _fit_row(x, y, inner, i, fitted, stock)
		if _fit_ids.size() > FIT_ROWS:
			_text(Vector2(x, y), "%d more" % (_fit_ids.size() - FIT_ROWS), COL_DIM, 14)
			y += 20.0 * k
	y += 10.0 * k
	var back := Rect2(x, y - 10.0 * k, inner, 28.0 * k)
	_box(back, COL_BTN)
	_hit(back, "unselect", 0)
	var label := InputSetup.expand("Back to blocks ({pause})")
	_text(Vector2(x, y + 9.0 * k), label, COL_TEXT, 15, HORIZONTAL_ALIGNMENT_CENTER, inner)
	return y + 26.0 * k


## One item that goes on the part: its name, then what changes against the fitted one, better green and worse amber.
func _fit_row(x: float, y: float, inner: float, i: int, fitted: String, stock: Dictionary) -> float:
	var k := _k
	var id := _fit_ids[i]
	var diffs := fit_differences(id, fitted)
	var line := 17.0 * k
	# Lay the differences out first: the row's box needs its height.
	var at: Array[Vector2] = []
	var cx := 0.0
	var cy := 0.0
	for d in diffs:
		var w := _font.get_string_size(d["text"] as String, HORIZONTAL_ALIGNMENT_LEFT, -1, roundi(13.0 * k)).x
		if cx > 0.0 and cx + w > inner:
			cx = 0.0
			cy += line
		at.append(Vector2(cx, cy))
		cx += w + 12.0 * k
	var height := 26.0 * k + (cy + line if not diffs.is_empty() else 0.0)
	var r := Rect2(x - 8.0 * k, y - 17.0 * k, inner + 16.0 * k, height)
	_box(r, COL_BTN)
	_hit(r, "fit", i)
	var name := Items.title(id)
	_text(Vector2(x, y), name, _tier_colour(id), _fit_size(name, inner - 40.0 * k, 15))
	_text(Vector2(x, y), "x%d" % floori((stock[id] as float) + Fitting.EPS), COL_DIM, 14, HORIZONTAL_ALIGNMENT_RIGHT, inner)
	for n in diffs.size():
		var col := COL_GOOD if (diffs[n]["better"] as int) > 0 else (COL_PART if (diffs[n]["better"] as int) < 0 else COL_DIM)
		_text(Vector2(x, y + line) + at[n], diffs[n]["text"] as String, col, 13)
	return y + height + 4.0 * k


## [{"text": "damage +12 %", "better": 1}] for `id` against the item `fitted` ("" or another kind of item: the standard part).
static func fit_differences(id: String, fitted: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var base := Items.parse(id)["base"] as String
	var against := fitted
	if against == "" or (Items.parse(against)["base"] as String) != base:
		against = Items.make_id(base, 0)
	for row in Items.compare(id, against):
		var better := row["better"] as int
		if better == 0:
			continue
		var a := row["a"] as float
		var b := row["b"] as float
		# Factors compare as a ratio, counted amounts (missiles per salvo) as a difference.
		var counted := not (row["text_a"] as String).ends_with("%")
		var text := "%+d %s" % [roundi(a - b), row["label"]] if counted else "%s %+d %%" % [row["label"], roundi((a / b - 1.0) * 100.0)]
		out.append({"text": text, "better": better})
	return out


func _tier_colour(id: String) -> Color:
	return COL_TEXT if id == "" else Items.tier_color(Items.parse(id)["tier"] as int)


## The pips of an item's tier under its name; returns the y below them.
func _pips(x: float, y: float, id: String) -> float:
	var k := _k
	var n := 0 if id == "" else Items.pips(Items.parse(id)["tier"] as int)
	for i in n:
		_box(Rect2(x + 10.0 * k * float(i), y, 6.0 * k, 6.0 * k), _tier_colour(id))
	return y + 24.0 * k


# --- live numbers ----------------------------------------------------------------------------

## The strip's rows, [text, colour]: what the design is as it stands. `cls` is the class whose hardpoint caps count
## (null: none, as in creative and for a station); `ship` adds the flight numbers and the holds.
static func stat_rows(l: Dictionary, cls: ShipClassDef, ship: bool) -> Array:
	var out: Array = []
	var p := l["points"] as Dictionary
	var mounts: Array[String] = []
	var over := false
	for kind in ShipClasses.HARDPOINTS:
		var have := p[kind] as int
		var s := str(have)
		if cls != null:
			var cap := ShipClasses.hardpoint_cap(cls, kind)
			s = "%d/%d" % [have, cap]
			over = over or have > cap
		mounts.append(s)
	var weapons := "Weapons S %s  M %s  L %s   Shields %s" % [mounts[0], mounts[1], mounts[2], mounts[3]]
	if ship:
		out.append(["Mass %.1f t  accel %.1f m/s2  Turn %d deg/s2" % [l["mass"], l["accel"], roundi(l["turn"] as float)], COL_TEXT])
		var hold := "Goods hold unlimited, ore hold unlimited"
		if not (l.get("unlimited", false) as bool):
			hold = "Goods hold %d, ore hold %d" % [roundi(l["goods"] as float), roundi(l["ore"] as float)]
		out.append(["%s   Shield %d" % [hold, roundi(l["shield"] as float)], COL_TEXT])
	else:
		out.append(["Mass %.1f t   Shield %d" % [l["mass"], roundi(l["shield"] as float)], COL_TEXT])
	out.append([weapons, COL_BAD if over else COL_TEXT])
	# One row for the warnings: the small screen has no room for two.
	var warn: Array[String] = []
	if ship and (l["thrusters"] as int) == 0:
		warn.append("Thrusters 0")
	if ship and (l["beams"] as int) > (l["beam_cap"] as int):
		warn.append("Laser %d of %d fire" % [l["beam_cap"], l["beams"]])
	if not warn.is_empty():
		out.append(["   ".join(warn), COL_PART])
	return out


## "+2.1 t, acceleration 14.2 to 13.6": what the block in hand would change, `l` to `after`.
static func delta_text(l: Dictionary, after: Dictionary, ship: bool) -> String:
	var out := "+%.1f t" % ((after["mass"] as float) - (l["mass"] as float))
	if ship:
		# A single block too light to show in one decimal says nothing about the acceleration.
		if "%.1f" % (l["accel"] as float) != "%.1f" % (after["accel"] as float):
			out += ", acceleration %.1f to %.1f" % [l["accel"], after["accel"]]
		if not (l.get("unlimited", false) as bool) and roundi(after["goods"] as float) != roundi(l["goods"] as float):
			out += ", goods hold %d to %d" % [roundi(l["goods"] as float), roundi(after["goods"] as float)]
	if roundi(after["shield"] as float) != roundi(l["shield"] as float):
		out += ", shield %d to %d" % [roundi(l["shield"] as float), roundi(after["shield"] as float)]
	return out


## `DesignSheet.live` of the body being built, worked out again when its blocks change and at most 4 times a second.
func live_stats() -> Dictionary:
	var body := build.target
	if not is_instance_valid(body):
		return {}
	var ship := build.target_is_ship()
	var g := build.ship_plan() if ship else body.grid
	var key := [body.get_instance_id(), g.count, g.m, g.mxx, g.myy, g.mzz, g.sx, g.items.hash()]
	var now := Time.get_ticks_msec()
	if key == _stats_key or (now - _stats_msec < STATS_MS and not _stats.is_empty() and _stats_key[0] == key[0]):
		return _stats
	_stats_key = key
	_stats_msec = now
	var p := build.player
	if ship:
		_stats = DesignSheet.live(g, body.voxel_size, p.drive_scale, p.torque_scale, p.cargo_scale)
		_stats["unlimited"] = Tuning.g().unlimited_hold
	else:
		_stats = DesignSheet.live(g, body.voxel_size)
	return _stats


## The ids one click with the selected block would add, mirror copies counted when the pointer is on the body.
func _held_ids() -> PackedByteArray:
	var id := build.selected_block()
	var out := PackedByteArray()
	if id <= 0:
		return out
	var copies := 1
	if not build.pick_info.is_empty() and build.pick_info.has("place"):
		copies += build._sym_images(build.pick_info["place"] as Vector3i).size()
	var one := PackedByteArray(Modules.footprint_ids(id))
	if Pieces.takes(id):
		var n := build.piece_size()
		one.resize(n * n * n)
		one.fill(id)
	for i in copies:
		out.append_array(one)
	return out


## Draws the strip from `y` down and returns the next free line.
func _strip(x: float, y: float, inner: float) -> float:
	var l := live_stats()
	if l.is_empty():
		return y
	var k := _k
	var ship := build.target_is_ship()
	var cls: ShipClassDef = null
	if ship and build.state != null and not build.state.creative:
		cls = ShipClasses.hull_class(build.ship_extent_m([]), build.ship_blocks_used())
	var rows := stat_rows(l, cls, ship)
	var held := _held_ids()
	if not held.is_empty() and build.tool != BuildMode.Tool.PASTE:
		rows.append([delta_text(l, DesignSheet.live_with(l, held), ship), COL_DIM])
	var line := (15.0 if _tight else 19.0) * k
	for r: Variant in rows:
		var s := (r as Array)[0] as String
		_text(Vector2(x, y), s, (r as Array)[1] as Color, _fit_size(s, inner, 14))
		y += line
	return y + (0.0 if _tight else 6.0) * k


## The picture of a block centred at `at`; a square of its colour where there are no pictures.
func _draw_icon(id: int, at: Vector2, locked: bool) -> void:
	if _dry:
		return
	var src := _icons.region(id) if _icons != null else Rect2()
	if not src.has_area():
		_box(Rect2(at - Vector2(7.0, 7.0) * _k, Vector2(14.0, 14.0) * _k), Blocks.SRGB[id])
		return
	var side := (ROW_TIGHT if _tight else ICON) * _k
	draw_texture_rect_region(_icons.get_texture(), Rect2(at - Vector2(side, side) * 0.5, Vector2(side, side)), src, Color(1, 1, 1, 0.4 if locked else 1.0))


## True when `price` fits right of the block name `label` in a palette row at UI scale `k`.
func price_beside_name(label: String, price: String, k: float) -> bool:
	var name_w := _font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, roundi(16.0 * k)).x
	var price_w := _font.get_string_size(price, HORIZONTAL_ALIGNMENT_LEFT, -1, roundi(14.0 * k)).x
	return NAME_X * k + name_w + 10.0 * k + price_w <= (WIDTH - 2.0 * PAD) * k


## The rows under the tool bar: free axes, mirror planes (the ship has only X), block size and match face, piece size.
func _switches(x: float, y: float, inner: float) -> float:
	var k := _k
	var step := (22.0 if _tight else 27.0) * k
	var planes := 1 if build.target_is_ship() else 3
	_text(Vector2(x, y), "Move", COL_TEXT, 15)
	for a in 3:
		_axis_switch(Vector2(x + (64.0 + 46.0 * float(a)) * k, y), "lock", a, build.axis_free(a), BuildMode.PLANE_COLOURS[a], BuildGhost.COL_LOCKED)
	_text(Vector2(x, y), InputSetup.expand("Alt + {arrows}"), COL_DIM, 12, HORIZONTAL_ALIGNMENT_RIGHT, inner)
	y += step
	_text(Vector2(x, y), "Mirror", COL_TEXT, 15)
	for a in planes:
		_axis_switch(Vector2(x + (64.0 + 46.0 * float(a)) * k, y), "mirror", a, (build.mirror_axes() & (1 << a)) != 0, BuildMode.PLANE_COLOURS[a], COL_BTN)
	_axis_switch(Vector2(x + (64.0 + 46.0 * float(planes)) * k, y), "radial", 0, build.radial(), COL_ACCENT, COL_BTN, "x4")
	var keys := "{build_mirror}" if planes == 1 else "{build_mirror} {build_mirror_y} {build_mirror_z}"
	_text(Vector2(x, y), InputSetup.expand(keys + " {build_radial}  (Shift: move)"), COL_DIM, 12, HORIZONTAL_ALIGNMENT_RIGHT, inner)
	y += step
	_text(Vector2(x, y), "Size " + build.size_text(), COL_TEXT, 15)
	var face := Rect2(x + inner - 140.0 * k, y - 16.0 * k, 140.0 * k, 21.0 * k)
	var paused := build.face_paused() != ""
	var lit := build.match_face and not paused
	_box(face, COL_SEL if lit else COL_BTN)
	if build.match_face:
		_frame(face, COL_PART if paused else COL_ACCENT, 1.5)
	_hit(face, "face", 0)
	var col := COL_PART if paused else (COL_TEXT if lit else COL_DIM)
	_text(Vector2(face.position.x, y), face_text(), col, 15, HORIZONTAL_ALIGNMENT_CENTER, face.size.x)
	y += step
	var takes := Pieces.takes(build.selected_block())
	_text(Vector2(x, y), "Piece", COL_TEXT if takes else COL_DIM, 15)
	for i in Pieces.SIZES.size():
		var n: int = Pieces.SIZES[i]
		var r := Rect2(x + (64.0 + 46.0 * float(i)) * k, y - 16.0 * k, 40.0 * k, 21.0 * k)
		var chosen := takes and build.stepper.piece == n
		_box(r, COL_SEL if chosen else COL_BTN)
		if chosen:
			_frame(r, COL_ACCENT, 1.5)
		_hit(r, "piece", n)
		_text(Vector2(r.position.x, y), str(n), COL_TEXT if chosen else COL_DIM, 15, HORIZONTAL_ALIGNMENT_CENTER, r.size.x)
	_text(Vector2(x, y), piece_text(), COL_DIM, 12, HORIZONTAL_ALIGNMENT_RIGHT, inner)
	return y + step + 2.0 * k


## The key beside the Piece row, for a large piece with its blocks: "R  (8 blocks)".
func piece_text() -> String:
	var n := build.piece_size()
	var key := InputSetup.label("build_piece")
	return key if n == 1 else "%s  (%d blocks)" % [key, n * n * n]


## The label of the match face switch.
func face_text() -> String:
	return InputSetup.expand("{build_face}  " + ("Face paused" if build.face_paused() != "" else "Match face"))


## One axis button: filled in its plane colour while lit, framed in `off` otherwise.
func _axis_switch(pos: Vector2, kind: String, axis: int, lit: bool, col: Color, off: Color, name := "") -> void:
	var k := _k
	var r := Rect2(pos.x, pos.y - 16.0 * k, 40.0 * k, 21.0 * k)
	_box(r, Color(col, 0.45) if lit else COL_BTN)
	_frame(r, col if lit else off, 1.5)
	_hit(r, kind, axis)
	_text(Vector2(r.position.x, pos.y), name if name != "" else "XYZ"[axis], COL_TEXT if lit else COL_DIM, 15, HORIZONTAL_ALIGNMENT_CENTER, r.size.x)


func _group_has_detail(ids: Array[int]) -> bool:
	for id in ids:
		if row_detail(id) != "":
			return true
	return false


## Largest font size (at most `base`, at least 9) at which `s` fits in `avail` pixels, before the UI scale.
func _fit_size(s: String, avail: float, base: int) -> int:
	var fs := base
	while fs > 9 and _font.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, roundi(float(fs) * _k)).x > avail:
		fs -= 1
	return fs


func _group_ids(g: int) -> Array[int]:
	var groups := _groups()
	var out: Array[int] = []
	if g < 0 or g >= groups.size():
		return out
	for v: Variant in groups[g]["ids"] as Array:
		out.append(v as int)
	return out


# --- clicks --------------------------------------------------------------------------------

func _hit_at(pos: Vector2) -> int:
	var p := pos + _area.position
	for i in _hits.size():
		if (_hits[i]["rect"] as Rect2).has_point(p):
			return i
	return -1


func _on_area_input(event: InputEvent) -> void:
	if not is_instance_valid(build) or not build.active:
		return
	if event is InputEventMouseMotion:
		_hover = _hit_at((event as InputEventMouseMotion).position)
		_area.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if _hover >= 0 else Control.CURSOR_ARROW
		_area.accept_event()  # a drag that crosses the panel must not keep building under it
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed:
			if mb.button_index == MOUSE_BUTTON_LEFT:
				var i := _hit_at(mb.position)
				if i >= 0:
					click(_hits[i]["kind"] as String, _hits[i]["arg"] as int)
			_area.accept_event()  # a press or wheel on the panel never reaches the world


## What a click on a panel element does (also used by tests): kind is "group", "row", "tool", "paint", "library",
## "lock", "mirror" (arg: axis), "radial", "face", "piece" (arg: blocks per side), "newship", "fit" (arg: row of the
## list of the selected part), "takeoff", "unselect", "found", "found_cancel" or "found_design".
func click(kind: String, arg: int) -> void:
	if not is_instance_valid(build):
		return
	match kind:
		"group":
			select_row(arg, 0)
		"row":
			select_row(_group_index(), arg)
		"tool":
			if arg == BuildMode.Tool.PASTE and build.clipboard == null:
				build.message = InputSetup.expand("Nothing to paste: copy a box ({build_tool_copy}) or load a blueprint ({build_library})")
				build.message_good = false
				build.message_t = BuildMode.MESSAGE_TIME
				return
			build.set_tool(arg)
		"paint":
			build.set_paint(clampi(arg, 0, Blocks.PAINT.size() - 1))
		"library":
			build.library_requested.emit()
		"newship":
			var main := build.get_parent() as Main
			if main != null and main.spawn_menu != null:
				main.spawn_menu.open(SpawnMenu.MY_TAB)
		"lock":
			if is_instance_valid(build.target):
				var spot := _aim_spot if _aim_spot != Vector3.INF else BuildCursor.cell_to_metres(build.target, build.remembered_cell())
				build.toggle_axis_lock(arg, spot)
		"mirror":
			build.toggle_mirror_axis(arg)
		"radial":
			build.toggle_radial()
		"face":
			build.toggle_match_face()
		"piece":
			build.set_piece(arg)
		"fit":
			if arg >= 0 and arg < _fit_ids.size():
				build.exchange_item(_fit_ids[arg])
		"takeoff":
			build.exchange_item("")
		"unselect":
			build.select_mount(Vector3i(-1, -1, -1))
		"found":
			build.placer.start()
		"found_cancel":
			build.placer.stop()
		"found_design":
			build.placer.step_design()


## Selects row `row` of group `group`. Copy, paste and paint switch back to Place; Box keeps filling
## with the new block and Replace replaces with it.
func select_row(group: int, row: int) -> void:
	var ids := _group_ids(group)
	if row < 0 or row >= ids.size():
		return
	# BuildMode counts in the flat palette; select_in_group maps (group, row) and syncs group_idx.
	build.group_idx = group
	build.select_in_group(row)
	if build.tool != BuildMode.Tool.PLACE and build.tool != BuildMode.Tool.BOX and build.tool != BuildMode.Tool.REPLACE:
		build.set_tool(BuildMode.Tool.PLACE)
