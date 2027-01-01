class_name SpawnMenu
extends Control
## Creative mode's spawn panel (F2, docs/plan-creative.md): one click spawns, the last choices stay selected. It only
## presses the buttons of `Spawner`. Looks like `StationMenu`, but sits at the left edge so that what appears in front
## of the camera stays in sight while the game runs on.

const W := 636.0   # ends left of the HUD's centre hint line at 1920x1080
const H := 760.0
const MARGIN := 24.0
const ROW_H := 36.0
const LABEL_W := 80.0
const CONTENT_W := 600.0
## The panel sits this far above the middle: below it are the HUD's shield and hull bars.
const LIFT := 40.0
const REFRESH_S := 0.25
const NUMBERS := 10
const MY_TAB := "My ship"
const TABS: Array[String] = [MY_TAB, "Ship", "Station", "Rock", "Crate"]
const SIDES: Array = [[Spawner.Side.HOSTILE, "Hostile"], [Spawner.Side.FRIENDLY, "Friendly"], [Spawner.Side.TARGET, "Target"]]
const KINDS: Array = [[NpcStation.Kind.TRADE_POST, "Trade post"], [NpcStation.Kind.SHIPYARD, "Shipyard"],
	[NpcStation.Kind.OUTPOST, "Outpost"], [NpcStation.Kind.NEST, "Pirate nest"], [NpcStation.Kind.WRECK, "Wreck"]]
const SIZES: Array = [[0, "Small"], [1, "Medium"], [2, "Large"]]
const SIZES_M: Array = [[0.5, "0.5 m fine"], [1.0, "1 m"], [2.0, "2 m large"]]
const SPAWNED_NOTE := "Spawned things are not saved and vanish on a jump."
const ORES: Array = [[Blocks.IRON, "Iron"], [Blocks.CRYSTAL, "Crystal"], [Blocks.TITANIUM_ORE, "Titanium"],
	[Blocks.IRIDIUM_ORE, "Iridium"]]

var spawner: Spawner

var _panel: PanelContainer
var _body: VBoxContainer
var _scroll: ScrollContainer
var _count: Label
var _status: Label
var _note: Label
var _fly: Label
## The switches and buttons about spawned things; not on "My ship", whose lists need the room.
var _tools: VBoxContainer
## A refusal in the status line, shown red.
var _bad := false
## The parked ship whose "x" was clicked once.
var _doomed := ""
## Picks the hull of the next "Take a hull".
var _seed := 0
var _message := ""
var _tab := "Ship"
## The last choices: they stay selected.
var _picked := {"side": Spawner.Side.HOSTILE, "number": 1, "faction": "pirates", "hull": "", "station_faction": "shipwrights",
	"kind": -1, "size": 1, "ore": -1, "item": "", "voxel": 0.5}
## [button, choice key, value] of the current tab, for the highlight.
var _marks: Array = []
var _switches: Dictionary = {}   # property -> CheckButton
var _raid: Button
var _refresh_t := 0.0


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build()
	_fit()
	get_viewport().size_changed.connect(_fit)


func _fit() -> void:
	size = get_viewport_rect().size
	if _panel != null:
		var h := minf(H, size.y - 2.0 * MARGIN)
		_panel.position = Vector2(MARGIN, maxf((size.y - h) * 0.5 - LIFT, MARGIN))
		_panel.size = Vector2(W, h)


func open(tab := "") -> void:
	if tab != "":
		_tab = tab
	visible = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	UiModal.open(self)
	_message = ""
	_bad = false
	_show_tab(_tab)   # anew: saved blueprints may have changed
	_fit()


func close() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	UiModal.close(self)


func _input(event: InputEvent) -> void:
	if visible and event.is_action_pressed("pause") and UiModal.top() == self:
		close()
		get_viewport().set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	if not event.is_action_pressed("spawn_menu"):
		return
	if visible:
		close()
	elif not UiModal.is_open():
		open()
	get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	if not visible:
		return
	_refresh_t -= delta
	if _refresh_t <= 0.0:
		_refresh()


## The panel's button with this text, null when the shown tab has none.
func button(text: String) -> Button:
	for n in find_children("*", "Button", true, false):
		var b := n as Button
		if b.text == text and not b.is_queued_for_deletion():
			return b
	return null


func status_text() -> String:
	return _status.text


## The "You fly" line of the "My ship" tab.
func fly_text() -> String:
	return _fly.text


# --- layout --------------------------------------------------------------------------------------

func _build() -> void:
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.2)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE   # this control takes the clicks
	add_child(dim)
	_panel = PanelContainer.new()
	var back := StyleBoxFlat.new()
	back.bg_color = Color(0.04, 0.06, 0.09, 0.96)
	back.set_content_margin_all(14.0)
	back.set_corner_radius_all(4)
	_panel.add_theme_stylebox_override("panel", back)
	add_child(_panel)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 8)
	_panel.add_child(v)

	var head := HBoxContainer.new()
	var title := _label("Spawn", 0.0, Color.WHITE)
	title.add_theme_font_size_override("font_size", 20)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	_count = _label("", 0.0, StationMenu.COL_DIM)
	head.add_child(_count)
	v.add_child(head)
	_note = _label(SPAWNED_NOTE, 0.0, StationMenu.COL_DIM)
	v.add_child(_note)

	var tabs := HBoxContainer.new()
	for t in TABS:
		var b := _btn(t, _show_tab.bind(t))
		_selectable(b)
		b.custom_minimum_size.x = 110.0
		b.name = "Tab" + t
		tabs.add_child(b)
	v.add_child(tabs)

	_scroll = ScrollContainer.new()
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	v.add_child(_scroll)
	_body = VBoxContainer.new()
	_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body.add_theme_constant_override("separation", 8)
	_scroll.add_child(_body)

	_fly = _label("", CONTENT_W, Color.WHITE)
	v.add_child(_fly)
	v.add_child(HSeparator.new())
	_tools = VBoxContainer.new()
	_tools.add_theme_constant_override("separation", 8)
	v.add_child(_tools)
	_add_switch(_tools, "god_ship", "My ship takes no damage", func(on: bool) -> void: spawner.god_ship = on)
	_add_switch(_tools, "god_station", "My station takes no damage", func(on: bool) -> void: spawner.god_station = on)
	_add_switch(_tools, "attacks_on", "Attacks on their own", func(on: bool) -> void: spawner.set_attacks(on))
	var actions := GridContainer.new()
	actions.columns = 2
	var fill := _btn("Fill storage", func() -> void:
		spawner.fill_storage()
		_say("Storage filled"))
	_raid = _btn("Call a raid", func() -> void: _say("Raid called" if spawner.call_raid() else "No raid now"))
	var repair := _btn("Repair everything", func() -> void:
		spawner.repair_everything()
		_say("Everything repaired"))
	var clear := _btn("Remove everything spawned", func() -> void:
		spawner.remove_all()
		_say("Spawned things removed"))
	for b: Button in [fill, _raid, repair, clear]:
		b.custom_minimum_size.x = (CONTENT_W - 4.0) * 0.5
		actions.add_child(b)
	_tools.add_child(actions)
	_status = _label("", CONTENT_W, StationMenu.COL_GOOD)
	v.add_child(_status)
	v.add_child(_label("F2 or Esc: close", 0.0, StationMenu.COL_DIM))


func _add_switch(parent: Control, key: String, text: String, cb: Callable) -> void:
	var c := CheckButton.new()
	c.text = text
	c.focus_mode = Control.FOCUS_NONE
	c.toggled.connect(cb)
	_switches[key] = c
	parent.add_child(c)


static func _label(text: String, width: float, col: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.custom_minimum_size.x = width
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART if width > 0.0 else TextServer.AUTOWRAP_OFF
	l.modulate = col
	return l


## Mouse only: a focused button would take the space bar from the ship.
static func _btn(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size.y = ROW_H
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(cb)
	return b


## A button that stays marked, the way the build panel marks its selection.
static func _selectable(b: Button) -> void:
	b.toggle_mode = true
	var mark := StyleBoxFlat.new()
	mark.bg_color = BuildPanel.COL_SEL
	mark.border_color = BuildPanel.COL_ACCENT
	mark.set_border_width_all(2)
	mark.set_corner_radius_all(3)
	mark.set_content_margin_all(4.0)
	b.add_theme_stylebox_override("pressed", mark)
	b.add_theme_stylebox_override("hover_pressed", mark)


# --- tabs ----------------------------------------------------------------------------------------

func _show_tab(tab: String) -> void:
	_tab = tab
	_marks.clear()
	for c in _body.get_children():
		_body.remove_child(c)
		c.queue_free()
	for t in TABS:
		(find_child("Tab" + t, true, false) as Button).button_pressed = t == tab
	_fly.visible = tab == MY_TAB
	_tools.visible = tab != MY_TAB
	_note.text = "The ship you leave is parked, nothing is lost." if tab == MY_TAB else SPAWNED_NOTE
	match tab:
		MY_TAB:
			_build_my_ship()
		"Ship":
			_build_ship()
		"Station":
			_row("Faction", "station_faction", _factions(Factions.builders()), 4)
			var kinds := _grid("Spawn", 3)
			for k: Array in KINDS:
				_one_click(kinds, k[1] as String, "kind", k[0], _spawn_station)
			_body.add_child(_label("Spawned stations cannot be docked at.", 0.0, StationMenu.COL_DIM))
		"Rock":
			_row("Size", "size", SIZES, 3)
			var ores := _grid("Spawn", 2)
			for o: Array in ORES:
				_one_click(ores, o[1] as String + " rock", "ore", o[0], _spawn_rock)
		"Crate":
			var goods := _grid("Spawn", 3)
			for item in Economy.ITEMS:
				_one_click(goods, Economy.item_name(item), "item", item, _spawn_crate)
	_scroll.scroll_vertical = 0
	_refresh()


func _build_ship() -> void:
	_row("Side", "side", SIDES, 3)
	var numbers: Array = []
	for i in range(1, NUMBERS + 1):
		numbers.append([i, str(i)])
	_row("Number", "number", numbers, NUMBERS)
	_row("Faction", "faction", _factions(Factions.all()), 3)
	var hulls := _grid("Spawn", 3)
	for h in spawner.hulls():
		var b := _one_click(hulls, h["name"] as String, "hull", h["id"], _spawn_ships)
		b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		b.clip_text = true
		b.tooltip_text = h["name"] as String


# --- my ship ---------------------------------------------------------------------------------------

func _build_my_ship() -> void:
	_row("Block size", "voxel", SIZES_M, 3)
	var fresh := _grid("New ship", 2)
	_action(fresh, "Bare frame", _bare_frame)
	_action(fresh, "My design", _my_design)
	_row("Faction", "faction", _factions(Factions.all()), 3)
	var hulls := _grid("Take a hull", 3)
	for c in ShipClasses.all():
		# A hull keeps its own block size, whatever the row above says.
		_action(hulls, "%s, %s m" % [c.display_name, _num(c.voxel_size)], _take_hull.bind(c.id))
	var parked := _grid("Parked ships", 1)
	# The one he flies is on file until he leaves it: it is not offered to him a second time.
	var flown := ShipPark.user_dir() + spawner.main.state.parked_from
	for e in ShipPark.list():
		var path := e["path"] as String
		if path == flown:
			continue
		var row := HBoxContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		parked.add_child(row)
		_action(row, "%s m, %s m blocks, %s blocks" % [_num(e["length_m"] as float), _num(e["voxel_size"] as float), _thousands(e["blocks"] as int)],
				_fly_ship.bind(e["bp"], e["style"], path.get_file()))
		var x := _btn("Delete?" if path == _doomed else "x", _delete.bind(path))
		x.custom_minimum_size.x = ROW_H
		row.add_child(x)
	if parked.get_child_count() == 0:
		parked.add_child(_label("None yet.", 0.0, StationMenu.COL_DIM))
	var prints: Array[Dictionary] = spawner.hulls().filter(func(h: Dictionary) -> bool:
		return (h["id"] as String).ends_with(BlueprintStore.EXT))
	if prints.is_empty():
		return
	var saved := _grid("Blueprints", 3)
	for h in prints:
		var b := _action(saved, h["name"] as String, _fly_blueprint.bind(h["id"]))
		b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		b.clip_text = true
		b.tooltip_text = h["name"] as String


func _action(parent: Control, text: String, cb: Callable) -> Button:
	var b := _btn(text, cb)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(b)
	return b


## He flies `bp` from now on; the panel stays and shows it. False with the reason in the status line.
func _fly_ship(bp: Dictionary, style: int, from := "") -> bool:
	var why := ShipPark.swap(spawner.main, bp, style, from)
	_doomed = ""
	if why == "":
		_show_tab(MY_TAB)
		_say("New ship" if from == "" else "Back in your parked ship")
	else:
		_say(why, true)
	return why == ""


## The frame is for building: the panel goes and build mode opens.
func _bare_frame() -> void:
	var bp := Blueprints.frame()
	bp["voxel_size"] = _picked["voxel"]
	bp["own_design"] = true
	if not _fly_ship(bp, FactionKits.PLAYER):
		return
	close()
	spawner.main.build.enter()


## The same blocks at the picked size.
func _my_design() -> void:
	var p := spawner.main.player
	if not is_instance_valid(p) or p.grid == null:
		return
	var g := (p.design if p.design != null else p.grid).copy()
	for i in g.cells.size():
		if g.cells[i] != 0:
			g.hp[i] = Blocks.HP[g.cells[i]]
	var bp := {"grid": g, "voxel_size": _picked["voxel"], "own_design": true,
			"cockpit": (p.cockpit_local - p.origin_offset) / p.voxel_size}
	bp.merge(HullSkin.record(p))
	_fly_ship(bp, p.faction)


## A class hull of the picked faction as his own ship, in his paint kit and at its own block size.
func _take_hull(class_id: String) -> void:
	_seed += 1
	var bp := Fleet.blueprint(class_id, _picked["faction"] as String, _seed)
	bp["own_design"] = true
	_fly_ship(bp, FactionKits.PLAYER)


func _fly_blueprint(path: String) -> void:
	var bp := spawner.own_blueprint(path)
	if bp.is_empty():
		_say("This blueprint cannot fly", true)
		return
	_fly_ship(bp, FactionKits.PLAYER)


## The first click asks, the second one deletes.
func _delete(path: String) -> void:
	if path == _doomed:
		ShipPark.remove(path)
		_doomed = ""
	else:
		_doomed = path
	var at := _scroll.scroll_vertical
	_show_tab(MY_TAB)
	_scroll.set_deferred("scroll_vertical", at)


## 72, 0.5: no trailing zero.
static func _num(v: float) -> String:
	return str(roundi(v)) if is_equal_approx(v, roundf(v)) else "%.1f" % v


static func _thousands(n: int) -> String:
	var s := str(n)
	for at in range(s.length() - 3, 0, -3):
		s = s.insert(at, " ")
	return s


static func _factions(list: Array[FactionDef]) -> Array:
	var out: Array = []
	for f in list:
		out.append([f.id, f.display_name])
	return out


## A labelled grid of `columns` equal buttons.
func _grid(text: String, columns: int) -> GridContainer:
	var h := HBoxContainer.new()
	var l := _label(text, LABEL_W, StationMenu.COL_DIM)
	l.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	l.custom_minimum_size.y = ROW_H
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	h.add_child(l)
	var g := GridContainer.new()
	g.columns = columns
	g.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(g)
	_body.add_child(h)
	return g


## A row of choices: `options` are [value, text].
func _row(text: String, key: String, options: Array, columns: int) -> void:
	var g := _grid(text, columns)
	for o: Array in options:
		_choice(g, o[1] as String, key, o[0], func() -> void:
			_picked[key] = o[0]
			_refresh())


## A button that picks `value` and spawns at once.
func _one_click(parent: Control, text: String, key: String, value: Variant, spawn: Callable) -> Button:
	return _choice(parent, text, key, value, func() -> void:
		_picked[key] = value
		spawn.call()
		_refresh())


func _choice(parent: Control, text: String, key: String, value: Variant, cb: Callable) -> Button:
	var b := _btn(text, cb)
	_selectable(b)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(b)
	_marks.append([b, key, value])
	return b


func _refresh() -> void:
	_refresh_t = REFRESH_S
	for m: Array in _marks:
		(m[0] as Button).set_pressed_no_signal(is_same(_picked[m[1]], m[2]))
	var alive := spawner.alive_count()
	_count.text = "Ships alive: %d" % alive
	for key: String in _switches:
		(_switches[key] as CheckButton).set_pressed_no_signal(spawner.get(key) as bool)
	_raid.disabled = not spawner.can_call_raid()
	var warn := alive >= Spawner.MANY_SHIPS and _tab == "Ship"
	_status.text = "%d ships alive: the game may stutter." % alive if warn else _message
	_status.modulate = StationMenu.COL_BAD if warn or _bad else StationMenu.COL_GOOD
	var p := spawner.main.player
	if is_instance_valid(p) and p.grid != null:
		_fly.text = "You fly: %s m, %s m blocks, %s blocks" % [_num(p.built_m), _num(p.voxel_size), _thousands(p.grid.count)]


func _say(text: String, bad := false) -> void:
	_bad = bad
	_message = text
	_refresh()


# --- spawning ------------------------------------------------------------------------------------

func _spawn_ships() -> void:
	var want := _picked["number"] as int
	var got := spawner.spawn_ships(_picked["hull"] as String, _picked["faction"] as String, _picked["side"] as int, want)
	if got == want:
		_say("Spawned %d" % got)
	else:
		_say("That design cannot fly: it has no plain hull for a core.")


func _spawn_station() -> void:
	spawner.spawn_station(_picked["kind"] as int, _picked["station_faction"] as String)
	_say("Station spawned")


func _spawn_rock() -> void:
	spawner.spawn_rock(_picked["ore"] as int, _picked["size"] as int)
	_say("Rock spawned")


func _spawn_crate() -> void:
	spawner.spawn_crate(_picked["item"] as String)
	_say("Crate spawned")
