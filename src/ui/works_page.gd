class_name WorksPage
extends HBoxContainer
## The page "Great works" of an own station (docs/plan-sandbox-6-works.md, lane W3): one card per kind with its picture,
## what it does, what it owes and how far it is. Goods go from the storage of the station in the work's system, a click
## per good or all at once; "Mark the place" closes the menu and hands over to `WorkPlacer`. Acting goes through `submit`
## with the commands of `WorkCommands`. A card names the captains who deliver and sends one to the captains page. English only.

const COL_DIM := Color(0.62, 0.68, 0.75)
const COL_WARN := Color(1.0, 0.65, 0.3)
const COL_GOOD := Color(0.55, 0.95, 0.6)
const CARD_W := 270.0
const PICTURE_W := 256
const PICTURE_H := 120

var _main: Main
var _submit := Callable()
var _done := Callable()
var _close := Callable()
## (work id) -> void: opens the captains page for it; empty where the menu has no such page.
var _send := Callable()
## Kept by the menu over a refresh: the gate's chosen other end and which take down waits for its second click.
var _view := {}
var _shape_shown := ""
## () -> void, one per control that changes without a rebuild.
var _live: Array[Callable] = []
var _pictures: Dictionary = {}   # kind -> TextureRect still waiting for its picture


static func build(into: Control, main: Main, submit: Callable, done: Callable, close: Callable, view: Dictionary,
		send := Callable()) -> WorksPage:
	var p := WorksPage.new()
	p.name = "WorksPage"
	p._main = main
	p._submit = submit
	p._done = done
	p._close = close
	p._view = view
	p._send = send
	into.add_child(p)
	p.fill()
	return p


func fill() -> void:
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 14)
	_view.merge({"to": "", "confirm": ""})
	_main.works.warm()
	_render()


## Once a second, from the menu.
func update_rows() -> void:
	if _shape() != _shape_shown:
		_render()
		return
	for f in _live:
		f.call()


func _process(_delta: float) -> void:
	for kind: String in _pictures.keys():
		var img := _main.works.picture(kind)
		if img != null:
			(_pictures[kind] as TextureRect).texture = ImageTexture.create_from_image(img)
			_pictures.erase(kind)


## Everything but the running clock that a card shows.
func _shape() -> String:
	var state := _main.state
	var rows: Array = [state.current_system, state.creative, _view["to"], _view["confirm"], state.outposts.size()]
	for w in GreatWorks.all(state):
		rows.append([w["id"], w["stage"], w["goods"], (w["weld"] as int) > 0, w["to"], delivering(state, w["id"] as String)])
		var station := _station_of(w)
		for item: String in GreatWorks.missing(w):
			rows.append(floori(station.amount(item)) if station != null else -1)
	return str(rows)


## The captains whose order brings goods to work `id`, each marked when waiting.
static func delivering(state: GameState, id: String) -> PackedStringArray:
	var out := PackedStringArray()
	for c in state.captains:
		var order := c.get("order", {}) as Dictionary
		var kind := order.get("kind", "") as String
		if (kind == Captains.HAUL and order.get("to", "") == id) or (kind == Captains.SUPPLY and order.get("place", "") == id):
			out.append("%s (waits)" % c["name"] if (c.get("wait", "") as String) != "" else c["name"] as String)
	return out


func _station_of(work: Dictionary) -> Station:
	var id := _main.works.dock_id(work["system"] as int)
	return null if id == "" else _main.own_station(id)


# --- the cards -----------------------------------------------------------------------------------

func _render() -> void:
	_shape_shown = _shape()
	_live.clear()
	_pictures.clear()
	for c in get_children():
		remove_child(c)
		c.queue_free()
	for kind in GreatWorks.KINDS:
		_card(kind)


func _card(kind: String) -> void:
	var frame := PanelContainer.new()
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(frame)
	var sc := ScrollContainer.new()
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sc.custom_minimum_size.x = CARD_W
	frame.add_child(sc)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 4)
	sc.add_child(box)
	var pic := TextureRect.new()
	pic.custom_minimum_size = Vector2(0, PICTURE_H)
	pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	box.add_child(pic)
	_pictures[kind] = pic
	var head := _text(box, GreatWorks.NAMES[kind] as String)
	head.add_theme_font_size_override("font_size", 20)
	_text(box, GreatWorks.USES[kind] as String, COL_DIM)
	box.add_child(HSeparator.new())
	var mine: Array[Dictionary] = []
	for w in GreatWorks.all(_main.state):
		if w["kind"] == kind:
			mine.append(w)
	for w in mine:
		_work(box, w)
	if kind == "gate":
		_gate_offer(box, mine)
	elif mine.is_empty():
		_bill(box, kind, 1.0)
		_mark(box, kind, "", "Mark the place")


## One work, or one end of a gate: where it is, how far it is, what its running stage still takes.
func _work(box: VBoxContainer, work: Dictionary) -> void:
	var id := work["id"] as String
	var stage := work["stage"] as int
	var system := work["system"] as int
	var where := _main.state.galaxy.get_system(system).name
	if stage >= GreatWorks.STAGES:
		_text(box, "Finished, in %s" % where, COL_GOOD)
		if work["kind"] == "gate" and not _other_done(work):
			_text(box, "The other end is not finished.", COL_WARN)
	else:
		_text(box, "In %s. Stage %d of %d: %s" % [where, stage + 1, GreatWorks.STAGES, GreatWorks.STAGE_NAMES[stage]])
		if (work["weld"] as int) > 0:
			var clock := _text(box, "", COL_GOOD)
			var write := func() -> void:
				var left := GreatWorks.record(_main.state, id).get("weld", 0) as int
				clock.text = "Welding, %d:%02d left" % [floori(left / 60.0), left % 60]
			write.call()
			_live.append(write)
		else:
			_goods(box, work)
		var who := delivering(_main.state, id)
		_text(box, "No captain delivers here." if who.is_empty() else "Delivering: %s" % ", ".join(who), COL_DIM)
		if _send.is_valid():
			var send := _button("Send a captain", _send.bind(id))
			send.name = "Send_%s" % id
			box.add_child(send)
	if _view["confirm"] == id:
		var what := "both ends" if work["kind"] == "gate" and work["to"] != "" else "it"
		_text(box, "Take %s down? All goods go to the storage." % what, COL_WARN)
		var row := HBoxContainer.new()
		box.add_child(row)
		row.add_child(_button("Take down", _take_down.bind(id)))
		row.add_child(_button("Keep", _confirm.bind("")))
	else:
		box.add_child(_button("Take down", _confirm.bind(id)))


func _other_done(work: Dictionary) -> bool:
	var other := GreatWorks.record(_main.state, work["to"] as String)
	return not other.is_empty() and (other["stage"] as int) >= GreatWorks.STAGES


func _goods(box: VBoxContainer, work: Dictionary) -> void:
	var id := work["id"] as String
	var station := _station_of(work)
	var creative := _main.state.creative
	var missing := GreatWorks.missing(work)
	var full := GreatWorks.share(work, work["stage"] as int)
	var any := false
	for item: String in full:
		var row := HBoxContainer.new()
		box.add_child(row)
		var need := full[item] as float
		var left := missing.get(item, 0.0) as float
		var l := _text(row, "%s %d / %d" % [Economy.item_name(item), floori(need - left), roundi(need)], COL_GOOD if left <= 0.0 else Color.WHITE)
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		if left <= 0.0:
			continue
		var there := left if creative else minf(left, floorf(station.amount(item)) if station != null else 0.0)
		any = any or there > 0.0
		var give := _button("Give %d" % floori(there) if there > 0.0 else "Give", _supply.bind(id, item))
		give.disabled = there <= 0.0
		row.add_child(give)
	if station == null:
		_text(box, "No station of yours there to send goods.", COL_WARN)
		return
	var all := _button("All from storage", _supply.bind(id, ""))
	all.disabled = not any
	box.add_child(all)
	_text(box, "Or fly within %d m and hand over from your hold." % roundi(GreatWorks.HOLD_M), COL_DIM)


## The whole bill of a work not yet marked.
func _bill(box: VBoxContainer, kind: String, price: float) -> void:
	var sum := {}
	for k in GreatWorks.STAGES:
		var rows := GreatWorks.bill(kind, k)
		for item: String in rows:
			sum[item] = (sum.get(item, 0.0) as float) + (rows[item] as float) * price
	var parts := PackedStringArray()
	for item: String in sum:
		parts.append("%d %s" % [roundi(sum[item] as float), Economy.item_name(item)])
	_text(box, "Needs %s, in five stages of ten minutes each." % ", ".join(parts))


func _gate_offer(box: VBoxContainer, mine: Array[Dictionary]) -> void:
	var state := _main.state
	for w in mine:
		if w["to"] == "" and w.get("far", "") != "":
			var there := _main.works.system_of_station(w["far"] as String)
			_text(box, "The other end belongs in %s." % state.galaxy.get_system(there).name if there >= 0
					else "The outpost for the other end is gone. Another place of yours will do.")
			_mark(box, "gate", w["id"] as String, "Mark the other end")
			return
	if not mine.is_empty():
		box.add_child(HSeparator.new())
		_text(box, "Another gate costs half as much again.", COL_DIM)
	_bill(box, "gate", _main.works.next_price("gate"))
	var places: Array[Array] = []   # [station id, label]
	if state.current_system != state.galaxy.home_id:
		places.append(["home", "Home"])
	for entry in Outposts.all(state):
		if Outposts.system_of(entry["id"] as String) != state.current_system:
			places.append([entry["id"], entry["name"]])
	if places.is_empty():
		_text(box, "Gates need two places: home or an outpost in another system.", COL_WARN)
		return
	if not places.any(func(p: Array) -> bool: return p[0] == _view["to"]):
		_view["to"] = places[0][0]
		_shape_shown = _shape()
	_text(box, "Other end at:")
	for place in places:
		var pick := _button(place[1] as String, _choose.bind(place[0] as String))
		pick.toggle_mode = true
		pick.button_pressed = place[0] == _view["to"]
		box.add_child(pick)
	_mark(box, "gate", _view["to"] as String, "Mark this end")


func _mark(box: VBoxContainer, kind: String, to: String, label: String) -> void:
	var why := _main.works.mark_refusal(kind, _main.state.current_system, to)
	var b := _button(label, _start.bind(kind, to))
	b.disabled = why != ""
	box.add_child(b)
	if why != "":
		_text(box, why, COL_WARN)


func _text(box: Control, text: String, col := Color.WHITE) -> Label:
	var l := Label.new()
	l.text = text
	l.modulate = col
	if box is VBoxContainer:
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.custom_minimum_size.x = CARD_W - 16.0
	box.add_child(l)
	return l


func _button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.pressed.connect(cb)
	return b


# --- acting --------------------------------------------------------------------------------------

func _supply(id: String, item: String) -> void:
	var work := GreatWorks.record(_main.state, id)
	if work.is_empty():
		return
	var args := {"work": id, "from": _main.works.dock_id(work["system"] as int)}
	if item != "":
		args["item"] = item
	var r := _submit.call("supply_work", args) as CmdResult
	_done.call("%s: %d units sent" % [GreatWorks.title(work), roundi(r.data["taken"] as float)] if r.ok else r.reason, not r.ok)


func _choose(to: String) -> void:
	_view["to"] = to
	_render()


func _confirm(id: String) -> void:
	_view["confirm"] = id
	_render()


func _take_down(id: String) -> void:
	_view["confirm"] = ""
	var name_of := GreatWorks.title(GreatWorks.record(_main.state, id))
	var r := _submit.call("take_down_work", {"work": id}) as CmdResult
	_done.call("%s taken down" % name_of if r.ok else r.reason, not r.ok)


func _start(kind: String, to: String) -> void:
	_close.call()
	_main.works.placer.start(kind, to)


# --- the picture ---------------------------------------------------------------------------------

## The finished work seen from above and to one side, one splash per cell, the nearest on top. Runs on a worker.
static func paint(plan: WorkShape.Plan) -> Image:
	var img := Image.create_empty(PICTURE_W, PICTURE_H, false, Image.FORMAT_RGBA8)
	var grid := plan.grid
	var lo := Vector2.INF
	var hi := -Vector2.INF
	for i in plan.order:
		var at := _flat(grid.coords(i))
		lo = lo.min(at)
		hi = hi.max(at)
	var span := (hi - lo).max(Vector2.ONE)
	var scale := minf((PICTURE_W - 8) / span.x, (PICTURE_H - 8) / span.y)
	var shift := (Vector2(PICTURE_W, PICTURE_H) - span * scale) * 0.5
	var dot := Vector2i.ONE * (ceili(scale * 1.4) + 1)
	var depth := PackedInt32Array()
	depth.resize(PICTURE_W * PICTURE_H)
	depth.fill(-1)
	for i in plan.order:
		var c := grid.coords(i)
		var near := c.x + c.y + c.z
		var col := Color(0.34, 0.42, 0.52)
		if c.y + 1 >= grid.sy or grid.cells[grid.index(c.x, c.y + 1, c.z)] == 0:
			col = Color(0.75, 0.85, 0.95)
		elif c.z + 1 >= grid.sz or grid.cells[grid.index(c.x, c.y, c.z + 1)] == 0:
			col = Color(0.5, 0.6, 0.72)
		var p := Vector2i((shift + (_flat(c) - lo) * scale).floor())
		for y in range(maxi(p.y, 0), mini(p.y + dot.y, PICTURE_H)):
			for x in range(maxi(p.x, 0), mini(p.x + dot.x, PICTURE_W)):
				if near > depth[y * PICTURE_W + x]:
					depth[y * PICTURE_W + x] = near
					img.set_pixel(x, y, col)
	return img


## Where a cell lands on the flat picture.
static func _flat(c: Vector3i) -> Vector2:
	return Vector2((c.x - c.z) * 0.866, (c.x + c.z) * 0.5 - c.y)
