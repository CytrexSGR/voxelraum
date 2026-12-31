class_name EconomyTab
extends VBoxContainer
## The Economy tab of an NPC station menu (docs/plan-economy.md, E6): what the station's site makes (lines with rate and
## state), shipments on the way in and out with their ETA, and the items it is short of. Read only: every value comes from
## `EconView.site_detail` (rule MP9), nothing here changes the economy. English only. Rows are named `Line_<n>`,
## `In_<n>`, `Out_<n>`, `Short_<item>` so tests can count them.

const COL_DIM := Color(0.85, 0.93, 1.0, 0.65)
const COL_GOOD := Color(0.5, 1.0, 0.6)
const COL_WAIT := Color(1.0, 0.75, 0.3)
const COL_BAD := Color(1.0, 0.45, 0.35)


## Fills `body` with the tab for `station_id` as seen by `owner_id`. Returns the tab (already a child of `body`).
static func build(body: Control, view: EconView, owner_id: String, station_id: String) -> EconomyTab:
	var t := EconomyTab.new()
	body.add_child(t)
	t.fill(view.site_detail(owner_id, station_id))
	return t


## "5 min", "1 h 10 min", "docking" for an ETA in seconds.
static func eta_text(eta_s: float) -> String:
	if eta_s < 30.0:
		return "docking"
	var m := roundi(eta_s / 60.0)
	if m < 60:
		return "%d min" % maxi(m, 1)
	return "%d h %02d min" % [m / 60, m % 60]


func fill(d: Dictionary) -> void:
	for c in get_children():
		c.queue_free()
		remove_child(c)
	add_theme_constant_override("separation", 4)
	if d.is_empty():
		add_child(_label("No economy data for this station.", 0.0, COL_DIM))
		return
	add_child(_label("Production at %d%% of full output" % roundi((d["pi"] as float) * 100.0), 0.0, COL_DIM))
	add_child(_head("Lines", [["Item", 170.0], ["Rate per hour", 120.0], ["State", 110.0], ["Needs per unit", 300.0]]))
	var lines := d["lines"] as Array[Dictionary]
	if lines.is_empty():
		add_child(_label("This site makes nothing; it only trades.", 0.0, COL_DIM))
	for i in lines.size():
		var l := lines[i]
		var row := HBoxContainer.new()
		row.name = "Line_%d" % i
		var blocked := l["blocked"] as bool
		row.add_child(_label(Economy.item_name(l["item"] as String), 170.0))
		row.add_child(_label("%.0f" % (l["rate_h"] as float), 120.0))
		row.add_child(_label("Held up" if blocked else "Running", 110.0, COL_WAIT if blocked else COL_GOOD))
		row.add_child(_label(_inputs_text(l["inputs"] as Dictionary), 300.0, COL_DIM))
		add_child(row)
	_shipments("Inbound", "In_", d["inbound"] as Array[Dictionary], d["inbound_more"] as int, "from")
	_shipments("Outbound", "Out_", d["outbound"] as Array[Dictionary], d["outbound_more"] as int, "to")
	add_child(_head("Shortages", [["Item", 170.0], ["Stock", 120.0], ["Target", 110.0]]))
	var short := d["short"] as Array[Dictionary]
	if short.is_empty():
		add_child(_label("None.", 0.0, COL_GOOD))
	for s in short:
		var row := HBoxContainer.new()
		row.name = "Short_%s" % (s["item"] as String)
		row.add_child(_label(Economy.item_name(s["item"] as String), 170.0, COL_BAD))
		row.add_child(_label("%d" % roundi(s["stock"] as float), 120.0))
		row.add_child(_label("%d" % roundi(s["target"] as float), 110.0))
		add_child(row)


func _shipments(title: String, prefix: String, list: Array[Dictionary], more: int, dir: String) -> void:
	add_child(_head(title, [["Item", 170.0], ["Units", 120.0], ["Arrives in" if prefix == "In_" else "Delivered in", 110.0], [dir.capitalize(), 200.0]]))
	if list.is_empty():
		add_child(_label("Nothing on the way.", 0.0, COL_DIM))
	for i in list.size():
		var s := list[i]
		var row := HBoxContainer.new()
		row.name = "%s%d" % [prefix, i]
		row.add_child(_label(Economy.item_name(s["item"] as String), 170.0))
		row.add_child(_label("%d" % roundi(s["units"] as float), 120.0))
		row.add_child(_label(eta_text(s["eta_s"] as float), 110.0))
		row.add_child(_label(s[dir] as String, 200.0, COL_DIM))
		add_child(row)
	if more > 0:
		add_child(_label("and %d more" % more, 0.0, COL_DIM))


static func _inputs_text(inputs: Dictionary) -> String:
	if inputs.is_empty():
		return "-"
	var parts := PackedStringArray()
	for it: String in Economy.ITEMS:
		if inputs.has(it):
			parts.append("%s %.1f" % [Economy.item_name(it), inputs[it] as float])
	return ", ".join(parts)


func _head(title: String, cols: Array) -> Control:
	var box := VBoxContainer.new()
	box.add_child(_label(title, 0.0, Color(1, 1, 1)))
	var row := HBoxContainer.new()
	for c: Array in cols:
		row.add_child(_label(c[0] as String, c[1] as float, COL_DIM))
	box.add_child(row)
	return box


func _label(text: String, width := 0.0, col := Color(1, 1, 1)) -> Label:
	var l := Label.new()
	l.text = text
	if width > 0.0:
		l.custom_minimum_size.x = width
	l.modulate = col
	return l


## A small bar of `stock` against `target` (the tick marks the target at half the bar): red when short, blue when at the cap.
static func stock_bar(stock: float, target: float, row_state: String) -> Control:
	var bar := StockBar.new()
	bar.stock = stock
	bar.target = target
	bar.row_state = row_state
	bar.custom_minimum_size = Vector2(80.0, 12.0)
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return bar


class StockBar extends Control:
	var stock := 0.0
	var target := 1.0
	var row_state := EconView.STATE_OK

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color(1, 1, 1, 0.12))
		var frac := clampf(stock / maxf(target * 2.0, 1.0e-9), 0.0, 1.0)
		var col := Color(0.5, 1.0, 0.6)
		if row_state == EconView.STATE_SHORT:
			col = Color(1.0, 0.45, 0.35)
		elif row_state == EconView.STATE_FULL:
			col = Color(0.45, 0.65, 1.0)
		draw_rect(Rect2(Vector2.ZERO, Vector2(size.x * frac, size.y)), col)
		draw_line(Vector2(size.x * 0.5, 0.0), Vector2(size.x * 0.5, size.y), Color(1, 1, 1, 0.9), 1.0)
