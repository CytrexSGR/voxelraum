class_name LeadsPage
extends Control
## "Opportunities" (docs/plan-sandbox-10-leads.md): what can be done from here with this ship, best first. One row per
## lead with what, what to do, what it pays, how long, how far and how dangerous, and a "Go" that sets the route or the
## course; below, things of the game he has not tried yet. It reads `Leads` only, gathered a piece per frame and again
## every `REFRESH_S`; the boxes of the rows are kept and filled a few per frame. A UiModal, built in code. English only.

const GROUPS: Array[String] = ["All", "Trade", "Contracts", "Fight", "Find", "Build"]
const DANGER_WORD: Array[String] = ["calm", "a fight", "hard for this ship", "too strong for this ship"]
## In place of the words for trade: the danger of a run is the pirates on its way.
const PIRATE_SPACE := "through pirate space"
const DANGER_COL: Array[Color] = [Color(0.5, 1.0, 0.6), Color(0.95, 0.92, 0.65), Color(1.0, 0.6, 0.25), Color(1.0, 0.4, 0.35)]
const GROUP_COL := {"Trade": Color(1.0, 0.85, 0.4), "Contracts": Color(0.45, 0.8, 1.0), "Fight": Color(1.0, 0.45, 0.35),
	"Find": Color(0.75, 0.6, 1.0), "Build": Color(0.5, 1.0, 0.6)}
const COL_DIM := StationMenu.COL_DIM
const COL_MISSING := StationMenu.COL_BAD
const LOOKING := "Looking around ..."
const EMPTY_ALL := "Nothing pays here yet: dock at a station or visit another system, and leads show up here."
const EMPTY_GROUP := "Nothing under %s right now."
## Counted in `GameState.counters` once the page was open (the last step of `Goals`).
const SEEN_KEY := "leads_seen"
const REFRESH_S := 20.0
## Time one frame gives the gathering (microseconds).
const STEP_US := 800
## Rows filled in one frame: a whole new list at once is a long frame.
const ROWS_PER_FRAME := 4
const W := 1420.0
const H := 1056.0
const MARGIN := 12.0
const PAY_W := 280.0
const WHERE_W := 290.0
const GO_W := 76.0
const ROW_GAP := 4.0
## Room under the list for "n more below".
const MORE_H := 24.0

## The box of one row and the parts that change. Kept while the page lives.
class RowView:
	var key := ""
	var box: PanelContainer
	var stripe: ColorRect
	var title: Label
	var todo: Label
	var missing: Label
	var pay: Label
	var time: Label
	var gates: Label
	var danger: Label
	var place: Label
	var go: Button
	## In place of "Go" where there is nothing to choose.
	var gap: Control


## Stand in for `Leads` when set (tests, pictures): (page) -> {"rows", "firsts"}, no "rows" while still looking; and
## (main, row) -> line.
static var fake := Callable()
static var fake_go := Callable()

var main: Main

var _gather: Leads.Gather
var _rows: Array[Dictionary] = []
var _firsts: Array[Dictionary] = []
var _looked := false
var _age := 0.0
var _system := -1
var _group := "All"
var _selected := ""
## What can be chosen, top to bottom: [{"key", "row"}]; `row` is what `Leads.go` gets.
var _items: Array[Dictionary] = []
var _row_nodes := {}
var _go_buttons := {}
## The boxes of the leads and of the things not tried, top to bottom.
var _lead_views: Array[RowView] = []
var _first_views: Array[RowView] = []
## Rows still to be filled (func() -> void), and the frame the last ones were.
var _pending: Array[Callable] = []
var _filled_in := -1
## What the list shows now: it is only rebuilt when this changes.
var _signature := ""
## Frames until a rebuilt list has its final sizes.
var _settle := 0
var _restore := -1
var _follow := false

var _panel: PanelContainer
var _filters: Dictionary = {}   # group -> Button
var _area: Control
var _scroll: ScrollContainer
var _list: VBoxContainer
var _more: Label
var _empty: Label
var _later: VBoxContainer
var _foot: Label
var _plain: StyleBoxFlat
var _chosen: StyleBoxFlat


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_plain = _style(Color(1, 1, 1, 0.045), Color(0, 0, 0, 0))
	_chosen = _style(Color(0.28, 0.86, 0.92, 0.14), StartScreen.ACCENT)
	_build()
	_fit()
	get_viewport().size_changed.connect(_fit)


# --- open and close ------------------------------------------------------------------------------

## Not in a match or the lasting world, not while building, jumping or typing, and not over another screen.
func can_open() -> bool:
	var m := main
	if m == null or m.state == null or not is_instance_valid(m.player) or not Ambitions.active(m):
		return false
	if UiModal.is_open() or UiModal.typing(self) or StartScreen.title_open or (m.build != null and m.build.active):
		return false
	return m.jump == null or m.jump.state == JumpController.State.IDLE


func toggle() -> void:
	if visible:
		close()
	elif can_open():
		_open()


func _open() -> void:
	visible = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	UiModal.open(self)
	get_viewport().gui_release_focus()
	main.state.counters[SEEN_KEY] = 1
	_foot.text = InputSetup.expand("{ui_up} / {ui_down}: choose     {ui_left} / {ui_right}: filter     {ui_accept}: go     {leads} or {pause}: close")
	_group = "All"
	_selected = ""
	_looked = false
	_rows = []
	_firsts = []
	_signature = ""
	_scroll.scroll_vertical = 0
	_restore = -1
	for view in _lead_views + _first_views:
		view.box.visible = false
	_fit()
	_look()
	_show()


func close() -> void:
	if not visible:
		return
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_gather = null
	UiModal.close(self)


# --- gathering -----------------------------------------------------------------------------------

func _look() -> void:
	_age = 0.0
	_system = main.state.current_system
	if not fake.is_valid():
		_gather = Leads.start(main)
		return
	var d := fake.call(self) as Dictionary
	if d.has("rows"):
		_take(d["rows"] as Array, d.get("firsts", []) as Array)


func _take(rows: Array, firsts: Array) -> void:
	_rows.assign(rows)
	_firsts.assign(firsts)
	_looked = true
	_age = 0.0
	_show()


func _process(delta: float) -> void:
	if not visible:
		return
	if StartScreen.title_open or not Ambitions.active(main):
		close()
		return
	if _gather != null:
		if _gather.step(STEP_US):
			var done := _gather
			_gather = null
			_take(done.rows, Leads.firsts(main))
	else:
		_age += delta
		if _age >= REFRESH_S or main.state.current_system != _system:
			_look()
	_fill_some()
	_fit_list()


# --- what is shown -------------------------------------------------------------------------------

## True once a gathering is done.
func looked() -> bool:
	return _looked


## The leads of the chosen filter, in the order of the list.
func rows_shown() -> Array[Dictionary]:
	return Leads.shown(_rows, _group)


func selected_key() -> String:
	return _selected


## The box of a lead; "first:<key>" for one of "Not tried yet". Null when it is not shown.
func row_node(key: String) -> Control:
	return _row_nodes.get(key) as Control


func go_button(key: String) -> Button:
	return _go_buttons.get(key) as Button


static func danger_text(row: Dictionary) -> String:
	var d := clampi(row["danger"] as int, 0, DANGER_WORD.size() - 1)
	return PIRATE_SPACE if d > 0 and row["group"] == "Trade" else DANGER_WORD[d]


static func gates_text(gates: int) -> String:
	return "here" if gates <= 0 else ("1 gate" if gates == 1 else "%d gates" % gates)


## `Leads.go` takes a row: a thing not tried becomes one, with no numbers.
static func _as_row(f: Dictionary) -> Dictionary:
	var row := {"kind": "first", "group": "", "todo": f["why"], "pay": -1, "pay_text": f["cost_text"], "minutes": -1.0,
		"danger": 0, "missing": "", "score": 0.0}
	row.merge(f, true)
	return row


static func _time_text(minutes: float) -> String:
	return "" if minutes < 0.0 else "about %d min" % maxi(roundi(minutes), 1)


func _show() -> void:
	var shown := rows_shown()
	var counts: Array[int] = []
	for g in GROUPS:
		counts.append(Leads.shown(_rows, g).size())
	var said: Array = [_group, _looked, counts, _firsts.map(func(f: Dictionary) -> Array:
			return [f["key"], f["title"], f["why"], f["cost_text"], f["system"], f["gates"], f["place"]])]
	for r in shown:
		said.append([r["key"], r["group"], r["title"], r["todo"], r["place"], r["gates"], r["pay_text"], r["pay"] as int < 0,
				_time_text(r["minutes"] as float), danger_text(r), r["missing"], _can_go(r)])
	# The rows handed to `Leads.go` are always the newest, also when nothing is rebuilt.
	var was := _items.map(func(i: Dictionary) -> String: return i["key"] as String)
	var at := was.find(_selected)
	_items.clear()
	for r in shown:
		_items.append({"key": r["key"], "row": r})
	for f: Dictionary in _firsts.slice(0, 3):
		if (f["system"] as int) >= 0:   # without a place there is nothing to choose
			_items.append({"key": "first:" + (f["key"] as String), "row": _as_row(f)})
	if not _items.any(func(i: Dictionary) -> bool: return i["key"] == _selected):
		_selected = "" if _items.is_empty() else _items[clampi(at, 0, _items.size() - 1)]["key"] as String
	var signature := str(said)
	if signature == _signature:
		return
	_signature = signature
	_rebuild(shown, counts)


## Puts the new list into the boxes: the first rows at once, the rest in the next frames.
func _rebuild(shown: Array[Dictionary], counts: Array[int]) -> void:
	for i in GROUPS.size():
		var b := _filters[GROUPS[i]] as Button
		# The first list holds the best few of each kind, fewer than the others together: it is not called "all".
		var called := "Best" if GROUPS[i] == "All" else GROUPS[i]
		b.text = "%s (%d)" % [called, counts[i]] if _looked else called
		b.set_pressed_no_signal(GROUPS[i] == _group)
		b.modulate = Color(1, 1, 1, 0.55 if _looked and counts[i] == 0 and GROUPS[i] != _group else 1.0)
	# The list keeps its height until the new rows have theirs, so that the scroll position is not clamped away.
	_restore = _scroll.scroll_vertical
	_list.custom_minimum_size.y = _list.size.y
	_row_nodes.clear()
	_go_buttons.clear()
	_pending.clear()
	var firsts := _firsts.slice(0, 3)
	for i in range(shown.size(), _lead_views.size()):
		_lead_views[i].box.visible = false
	for i in range(firsts.size(), _first_views.size()):
		_first_views[i].box.visible = false
	for i in shown.size():
		_pending.append(_fill_lead.bind(i, shown[i]))
	for i in firsts.size():
		_pending.append(_fill_first.bind(i, firsts[i]))
	_later.visible = not firsts.is_empty()
	_empty.visible = shown.is_empty()
	_empty.text = LOOKING if not _looked else (EMPTY_ALL if _group == "All" else EMPTY_GROUP % _group)
	_settle = 3
	_fill_some()


func _fill_some() -> void:
	if _pending.is_empty() or _filled_in == Engine.get_process_frames():
		return
	_filled_in = Engine.get_process_frames()
	for i in mini(ROWS_PER_FRAME, _pending.size()):
		(_pending.pop_front() as Callable).call()
	_mark()


func _fill_lead(at: int, r: Dictionary) -> void:
	while _lead_views.size() <= at:
		_lead_views.append(_new_lead_view())
	var view := _lead_views[at]
	var pay := r["pay"] as int
	view.stripe.color = GROUP_COL.get(r["group"], Color.WHITE) as Color
	view.title.text = r["title"] as String
	view.todo.text = r["todo"] as String
	var missing := r["missing"] as String
	view.missing.visible = missing != ""
	view.missing.text = missing.left(1).to_upper() + missing.substr(1)
	view.pay.text = r["pay_text"] as String
	view.pay.modulate = Hud.COL_CREDITS if pay >= 0 else Color.WHITE
	_font_size(view.pay, 19 if pay >= 0 else 16)
	var time := _time_text(r["minutes"] as float)
	view.time.visible = time != ""
	view.time.text = time
	view.gates.text = gates_text(r["gates"] as int)
	view.danger.text = danger_text(r)
	view.danger.modulate = DANGER_COL[clampi(r["danger"] as int, 0, DANGER_COL.size() - 1)]
	view.place.text = r["place"] as String
	_show_view(view, r["key"] as String, _can_go(r))


func _can_go(row: Dictionary) -> bool:
	return Leads.can_go(main.state.current_system, row)


## A thing not tried. Without a known place there is no "Go", only where to look.
func _fill_first(at: int, f: Dictionary) -> void:
	while _first_views.size() <= at:
		_first_views.append(_new_first_view())
	var view := _first_views[at]
	var placed := (f["system"] as int) >= 0
	view.title.text = f["title"] as String
	view.todo.text = f["why"] as String
	view.pay.text = f["cost_text"] as String
	view.gates.visible = placed
	view.gates.text = gates_text(f["gates"] as int)
	view.place.text = f["place"] as String
	view.gap.visible = not placed
	_show_view(view, "first:" + (f["key"] as String), placed)


func _show_view(view: RowView, key: String, go: bool) -> void:
	view.key = key
	view.box.visible = true
	view.go.visible = go
	_row_nodes[key] = view.box
	if go:
		_go_buttons[key] = view.go


static func _font_size(label: Label, size_px: int) -> void:
	if label.get_theme_font_size("font_size") != size_px:
		label.add_theme_font_size_override("font_size", size_px)


func _new_lead_view() -> RowView:
	var view := RowView.new()
	var line := _new_box(view)
	var what := _column(line, 0.0)
	view.title = _wrapped("", 20, Color.WHITE)
	view.todo = _wrapped("", 16, COL_DIM)
	view.missing = _wrapped("", 16, COL_MISSING)
	for l: Label in [view.title, view.todo, view.missing]:
		what.add_child(l)
	var money := _column(line, PAY_W)
	view.pay = _wrapped("", 19, Color.WHITE)
	view.time = _label("", 15, COL_DIM)
	money.add_child(view.pay)
	money.add_child(view.time)
	var where := _column(line, WHERE_W)
	var far := HBoxContainer.new()
	far.add_theme_constant_override("separation", 14)
	view.gates = _label("", 17, Color.WHITE)
	view.danger = _label("", 17, Color.WHITE)
	far.add_child(view.gates)
	far.add_child(view.danger)
	where.add_child(far)
	view.place = _wrapped("", 15, COL_DIM)
	where.add_child(view.place)
	_go_in(line, view)
	_list.add_child(view.box)
	return view


func _new_first_view() -> RowView:
	var view := RowView.new()
	var line := _new_box(view)
	view.stripe.color = Color(1, 1, 1, 0.3)
	var what := _column(line, 0.0)
	view.title = _wrapped("", 17, Color.WHITE)
	view.todo = _wrapped("", 15, COL_DIM)
	what.add_child(view.title)
	what.add_child(view.todo)
	view.pay = _wrapped("", 16, Color.WHITE)
	_column(line, PAY_W).add_child(view.pay)
	var where := _column(line, WHERE_W)
	view.gates = _label("", 16, Color.WHITE)
	view.place = _wrapped("", 15, COL_DIM)
	where.add_child(view.gates)
	where.add_child(view.place)
	_go_in(line, view)
	view.gap = Control.new()
	view.gap.custom_minimum_size.x = GO_W
	view.gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.add_child(view.gap)
	_later.add_child(view.box)
	return view


## A box with the stripe of its group at the left; returns the line inside it.
func _new_box(view: RowView) -> HBoxContainer:
	view.box = PanelContainer.new()
	view.box.mouse_filter = Control.MOUSE_FILTER_PASS
	view.box.gui_input.connect(_on_row_input.bind(view))
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 16)
	view.box.add_child(line)
	view.stripe = ColorRect.new()
	view.stripe.name = "Stripe"
	view.stripe.custom_minimum_size.x = 5.0
	view.stripe.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.add_child(view.stripe)
	return line


func _column(line: HBoxContainer, width: float) -> VBoxContainer:
	var c := VBoxContainer.new()
	c.add_theme_constant_override("separation", 0)
	c.alignment = BoxContainer.ALIGNMENT_CENTER
	if width > 0.0:
		c.custom_minimum_size.x = width
	else:
		c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_child(c)
	return c


func _go_in(line: HBoxContainer, view: RowView) -> void:
	view.go = _button("Go", func() -> void: _go_key(view.key))
	view.go.custom_minimum_size = Vector2(GO_W, 36.0)
	view.go.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(view.go)


func _mark() -> void:
	for key: String in _row_nodes:
		(_row_nodes[key] as PanelContainer).add_theme_stylebox_override("panel", _chosen if key == _selected else _plain)


## The list is as high as the whole rows that fit, so that none is cut in two while it is at the top. A scrolled list
## keeps its height: a new one would move what is on screen.
func _fit_list() -> void:
	var room := _area.size
	var rows := _list.get_children().filter(func(c: Node) -> bool: return (c as Control).visible)
	var total := 0.0
	for c: Node in rows:
		total += (c as Control).size.y + ROW_GAP
	var height := room.y
	var long := total - ROW_GAP > room.y
	if long and _scroll.scroll_vertical > 0 and _scroll.size.y > 0.0 and _scroll.size.y <= room.y:
		height = _scroll.size.y
	elif long:
		var used := 0.0
		for c: Node in rows:
			var next := used + (c as Control).size.y + (ROW_GAP if used > 0.0 else 0.0)
			if next > room.y - MORE_H:
				break
			used = next
		if used > 0.0:
			height = used
	var want := Vector2(room.x, height)
	if _scroll.size != want:
		_scroll.size = want
	if _settle > 0:
		if _pending.is_empty():
			_settle -= 1
		if _settle == 0:
			_list.custom_minimum_size.y = 0.0
		if _restore >= 0:
			_scroll.scroll_vertical = _restore
	elif _follow and _pending.is_empty():
		_follow = false
		var node := row_node(_selected)
		if node != null and _list.is_ancestor_of(node):
			_scroll.ensure_control_visible(node)
	var below := 0
	for c: Node in rows:
		var row := c as Control
		if row.position.y + row.size.y > _scroll.scroll_vertical + height + 0.5:
			below += 1
	_more.visible = below > 0
	_more.text = "%d more below" % below
	_more.position = Vector2(0.0, height + 2.0)
	_more.size = Vector2(room.x - 8.0, MORE_H - 2.0)
	_empty.size = room


# --- input ---------------------------------------------------------------------------------------

## Only while it is the top screen: another one keeps its keys.
func _input(event: InputEvent) -> void:
	if not visible or UiModal.top() != self:
		return
	if event.is_action_pressed("pause") or (event.is_action_pressed("leads") and not event.is_echo()):
		close()
	elif event.is_action_pressed("ui_up", true):
		_move(-1)
	elif event.is_action_pressed("ui_down", true):
		_move(1)
	elif event.is_action_pressed("ui_left"):
		_choose_group(GROUPS[posmod(GROUPS.find(_group) - 1, GROUPS.size())])
	elif event.is_action_pressed("ui_right"):
		_choose_group(GROUPS[posmod(GROUPS.find(_group) + 1, GROUPS.size())])
	elif event.is_action_pressed("ui_accept") and not event.is_echo():
		_go_key(_selected)
	else:
		return
	get_viewport().set_input_as_handled()


func _move(step: int) -> void:
	if _items.is_empty():
		return
	var keys := _items.map(func(i: Dictionary) -> String: return i["key"] as String)
	_selected = keys[clampi(keys.find(_selected) + step, 0, keys.size() - 1)] as String
	_follow = true
	_mark()


func _on_row_input(event: InputEvent, view: RowView) -> void:
	var click := event as InputEventMouseButton
	if click != null and click.pressed and click.button_index == MOUSE_BUTTON_LEFT:
		_selected = view.key
		_mark()


func _choose_group(group: String) -> void:
	_group = group
	_selected = ""
	_signature = ""
	_scroll.scroll_vertical = 0
	_show()
	_restore = 0


func _go_key(key: String) -> void:
	for item in _items:
		if item["key"] == key:
			var row := item["row"] as Dictionary
			var line := fake_go.call(main, row) as String if fake_go.is_valid() else Leads.go(main, row)
			close()
			if line != "":
				main.events.notify.emit(line, WorldEvents.Level.INFO, "")
			return


# --- building ------------------------------------------------------------------------------------

func _fit() -> void:
	size = get_viewport_rect().size
	if _panel != null:
		_panel.size = Vector2(minf(W, size.x - 2.0 * MARGIN), minf(H, size.y - 2.0 * MARGIN))
		_panel.position = ((size - _panel.size) * 0.5).max(Vector2.ZERO)


func _build() -> void:
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.55)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(dim)
	_panel = PanelContainer.new()
	_panel.name = "Panel"
	var back := StyleBoxFlat.new()
	back.bg_color = Color(0.045, 0.055, 0.075, 0.94)
	back.set_corner_radius_all(4)
	back.set_content_margin_all(12)
	_panel.add_theme_stylebox_override("panel", back)
	add_child(_panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	_panel.add_child(box)

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 16)
	box.add_child(head)
	head.add_child(_label("Opportunities", 24, StartScreen.ACCENT))
	var what := _label("What pays near you, best first", 16, COL_DIM)
	what.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	what.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	head.add_child(what)
	var x := _button("Close", close)
	x.name = "Close"
	head.add_child(x)

	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 6)
	box.add_child(bar)
	for g in GROUPS:
		var b := _button(g, _choose_group.bind(g))
		b.name = "Filter_" + g
		b.toggle_mode = true
		b.custom_minimum_size = Vector2(130.0, 32.0)
		for which: String in ["font_pressed_color", "font_hover_pressed_color"]:
			b.add_theme_color_override(which, StartScreen.ACCENT)
		bar.add_child(b)
		_filters[g] = b

	_area = Control.new()
	_area.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_area.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(_area)
	_scroll = ScrollContainer.new()
	_scroll.name = "Scroll"
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_area.add_child(_scroll)
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", int(ROW_GAP))
	_scroll.add_child(_list)
	_more = _label("", 15, COL_DIM)
	_more.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_area.add_child(_more)
	_empty = _wrapped("", 18, COL_DIM)
	_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_area.add_child(_empty)

	_later = VBoxContainer.new()
	_later.add_theme_constant_override("separation", int(ROW_GAP))
	box.add_child(_later)
	_later.add_child(_label("Not tried yet", 20, StartScreen.ACCENT))
	_later.visible = false
	_foot = _label("", 15, COL_DIM)
	box.add_child(_foot)


static func _style(fill: Color, edge: Color) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = fill
	s.border_color = edge
	s.set_border_width_all(1)
	s.set_corner_radius_all(3)
	s.content_margin_left = 0.0
	s.content_margin_right = 8.0
	s.content_margin_top = 3.0
	s.content_margin_bottom = 3.0
	return s


func _label(text: String, font_size: int, col: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.modulate = col
	l.add_theme_font_size_override("font_size", font_size)
	return l


func _wrapped(text: String, font_size: int, col: Color) -> Label:
	var l := _label(text, font_size, col)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return l


## Buttons take no focus: the arrows and Enter belong to the list.
func _button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(cb)
	return b
