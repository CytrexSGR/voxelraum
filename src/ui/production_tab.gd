class_name ProductionTab
extends VBoxContainer
## The Production tab of the home station menu (docs/plan-economy.md, Decision 8): one row per producer module with
## state, recipe, rate, the item it waits for and an On/Off button, then the base's reserve floors with - and +. Every
## button goes through `factory.set_enabled` / `factory.set_keep` with origin "ui" (rule MP2); rows update in place when
## `Station.factory_changed` fires, so a click is never lost to a rebuild. English only.

const COL_DIM := Color(0.85, 0.93, 1.0, 0.65)
const COL_GOOD := Color(0.5, 1.0, 0.6)
const COL_WAIT := Color(1.0, 0.75, 0.3)
const COL_FULL := Color(0.45, 0.65, 1.0)
const COL_OFF := Color(0.6, 0.6, 0.65)
const COL_BAD := Color(1.0, 0.45, 0.35)
const STATE_WORD := {"running": "Running", "waiting": "Waiting", "full": "Output full", "off": "Off"}
const STATE_COL := {"running": COL_GOOD, "waiting": COL_WAIT, "full": COL_FULL, "off": COL_OFF}
## Items whose floor is shown even when nothing sets it: the building stock the recipes protect.
const KEEP_ITEMS: Array[String] = [Economy.STEEL, Economy.CRYSTAL, Economy.PARTS]
const KEEP_STEP := 10.0

var home: Station
## The base id of `home` in the factory commands.
var base_id := Bases.HOME
var cmds: Commands
var seat_id := "local"
## Called after a refused command with its text (the menu shows it); optional.
var say: Callable = Callable()

var _rows: Dictionary = {}    # anchor cell -> {"state", "recipe", "rate", "missing", "button"}
var _keeps: Dictionary = {}   # item -> value Label
var _msg: Label
var _rig: Label   # what the mining rigs dig; hidden without one


## Fills `body` with the tab. `main` supplies the Commands node and the local seat (null in a bare test: the buttons
## then do nothing). `say` gets the text of a refused command. Returns the tab (already a child of `body`).
static func build(body: Control, station: Station, main: Main, say_cb := Callable()) -> ProductionTab:
	var t := ProductionTab.new()
	t.home = station
	t.say = say_cb
	if main != null:
		t.cmds = Commands.of(main)
		var own := main.outposts.id_of(station) if main.outposts != null else ""
		if own != "":
			t.base_id = own
		var seats := Seats.of(main)
		if seats != null:
			t.seat_id = seats.local_seat().id
	body.add_child(t)
	t.rebuild()
	return t


## "Production: 4 running, 1 waiting (Titanium ore)" for the station panel, "" without any producer module.
static func summary(st: Station) -> String:
	if st == null or st.grid == null:
		return ""
	var n := {"running": 0, "waiting": 0, "full": 0, "off": 0}
	var first_missing := ""
	for s in st.module_states():
		var k := s["state"] as String
		n[k] = (n[k] as int) + 1
		if k == "waiting" and first_missing == "":
			first_missing = s["missing"] as String
	if (n["running"] as int) + (n["waiting"] as int) + (n["full"] as int) + (n["off"] as int) == 0:
		return ""
	var parts: Array[String] = []
	if (n["running"] as int) > 0:
		parts.append("%d running" % (n["running"] as int))
	if (n["waiting"] as int) > 0:
		var w := "%d waiting" % (n["waiting"] as int)
		if first_missing != "":
			w += " (%s)" % Economy.item_name(first_missing)
		parts.append(w)
	if (n["full"] as int) > 0:
		parts.append("%d full" % (n["full"] as int))
	if (n["off"] as int) > 0:
		parts.append("%d off" % (n["off"] as int))
	return "Production: " + ", ".join(parts)


func _exit_tree() -> void:
	if home != null and is_instance_valid(home) and home.factory_changed.is_connected(update_rows):
		home.factory_changed.disconnect(update_rows)


func rebuild() -> void:
	for c in get_children():
		c.queue_free()
		remove_child(c)
	_rows.clear()
	_keeps.clear()
	add_theme_constant_override("separation", 4)
	_msg = Label.new()
	add_child(_msg)
	_rig = _label("", 0.0, COL_GOOD)
	_rig.name = "Rig"
	_rig.visible = false
	add_child(_rig)
	if home == null or not is_instance_valid(home) or home.grid == null:
		add_child(_label("No station.", 0.0, COL_DIM))
		return
	var states := home.module_states()
	if states.is_empty():
		add_child(_label(InputSetup.expand("No production modules yet. Build a Refinery, Assembler or one of the factory modules in build mode ({build_toggle})."), 0.0, COL_DIM))
	else:
		var head := HBoxContainer.new()
		for h: Array in [["Module", 210.0], ["State", 110.0], ["Makes", 150.0], ["Rate", 90.0], ["Waiting for", 170.0]]:
			head.add_child(_label(h[0] as String, h[1] as float, COL_DIM))
		add_child(head)
		for s in states:
			_add_row(s)
	add_child(_label("", 0.0))
	add_child(_label("Reserve floors: no factory takes these items below the amount", 0.0, COL_DIM))
	var items: Array[String] = KEEP_ITEMS.duplicate()
	for item: String in home.factory_keep:
		if not items.has(item) and Economy.ITEMS.has(item):
			items.append(item)
	for item in items:
		_add_keep(item)
	if not home.factory_changed.is_connected(update_rows):
		home.factory_changed.connect(update_rows)
	update_rows()


func _label(text: String, width := 0.0, col := Color(1, 1, 1)) -> Label:
	var l := Label.new()
	l.text = text
	if width > 0.0:
		l.custom_minimum_size.x = width
	l.modulate = col
	return l


func _add_row(s: Dictionary) -> void:
	var c := s["anchor"] as Vector3i
	var row := HBoxContainer.new()
	row.name = "Row_%d_%d_%d" % [c.x, c.y, c.z]
	row.add_child(_label("%s  (%d, %d, %d)" % [Blocks.NAME[s["block"] as int], c.x, c.y, c.z], 210.0))
	var state := _label("", 110.0)
	var recipe := _label("", 150.0)
	var rate := _label("", 90.0)
	var missing := _label("", 170.0)
	var b := Button.new()
	b.custom_minimum_size.x = 70.0
	b.pressed.connect(_on_toggle.bind(c))
	for n: Control in [state, recipe, rate, missing, b]:
		row.add_child(n)
	add_child(row)
	_rows[c] = {"state": state, "recipe": recipe, "rate": rate, "missing": missing, "button": b}


func _add_keep(item: String) -> void:
	var row := HBoxContainer.new()
	row.name = "Keep_%s" % item
	row.add_child(_label(Economy.item_name(item), 210.0))
	var minus := Button.new()
	minus.text = "-"
	minus.custom_minimum_size.x = 36.0
	minus.pressed.connect(_on_keep.bind(item, -KEEP_STEP))
	var value := _label("", 70.0)
	value.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var plus := Button.new()
	plus.text = "+"
	plus.custom_minimum_size.x = 36.0
	plus.pressed.connect(_on_keep.bind(item, KEEP_STEP))
	for n: Control in [minus, value, plus]:
		row.add_child(n)
	add_child(row)
	_keeps[item] = value


## Writes the current states into the rows (labels and button texts only).
func update_rows() -> void:
	if home == null or not is_instance_valid(home):
		return
	_rig.text = MiningRig.line(home)
	_rig.visible = _rig.text != ""
	var seen := 0
	for s in home.module_states():
		var c := s["anchor"] as Vector3i
		seen += 1
		if not _rows.has(c):
			rebuild()   # a module was built or removed while the tab is open
			return
		var r := _rows[c] as Dictionary
		var k := s["state"] as String
		var l := r["state"] as Label
		l.text = STATE_WORD[k] as String
		l.modulate = STATE_COL[k] as Color
		(r["recipe"] as Label).text = Economy.item_name(s["recipe"] as String)
		(r["rate"] as Label).text = "%d /min" % roundi((s["rate_h"] as float) / 60.0) if k == "running" else "-"
		var miss := s["missing"] as String
		(r["missing"] as Label).text = Economy.item_name(miss) if miss != "" else ""
		(r["button"] as Button).text = "On" if k != "off" else "Off"
	if seen != _rows.size():
		rebuild()
		return
	for item: String in _keeps:
		(_keeps[item] as Label).text = "%d" % roundi(home.reserve_of(item))


func _submit(cmd: String, args: Dictionary) -> void:
	if cmds == null:
		return
	var res := cmds.submit(seat_id, cmd, args, "ui")
	if not res.ok:
		_msg.text = res.reason
		_msg.modulate = COL_BAD
		if say.is_valid():
			say.call(res.reason, true)
	else:
		_msg.text = ""


func _on_toggle(cell: Vector3i) -> void:
	var s := home.module_state(cell)
	if s.is_empty():
		return
	_submit("factory.set_enabled", {"base": base_id, "anchor": [cell.x, cell.y, cell.z], "on": (s["state"] as String) == "off"})


func _on_keep(item: String, delta: float) -> void:
	_submit("factory.set_keep", {"base": base_id, "item": item, "units": maxf(home.reserve_of(item) + delta, 0.0)})
