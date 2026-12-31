class_name ExchangePage
extends VBoxContainer
## The page "Exchange" of the home station once the trade exchange stands (docs/plan-sandbox-6-works.md, lane E2): one
## table of goods with what a lot brings and costs through the stations in reach with the log under it, and beside them
## the standing orders and their purse. The prices are worked out a little every frame. Acting goes through `submit` with the commands of
## `ExchangeCommands`. English only.

const COL_DIM := Color(0.62, 0.68, 0.75)
const COL_WARN := Color(1.0, 0.65, 0.3)
const COL_GOOD := Color(0.55, 0.95, 0.6)
const LOTS: Array[int] = [10, 100, 1000]
const SIDE_W := 340.0
## The price on a button may have moved this much by the click.
const SLACK := 0.02
const LOG_SHOWN := 12
## Time a frame for pricing while prices are still missing; after that `Exchange.STEP_US`.
const FILL_US := 1200

var _main: Main
var _submit := Callable()
var _done := Callable()
## Kept by the menu over a refresh: the lot and the order being written.
var _view := {}
var _goods: Array[String] = []
var _cells := {}    # item -> its controls
var _shown := {}    # "<item>|<buying>" -> quote result of the lot chosen
var _job: Exchange.Quote
var _orders_box: VBoxContainer
var _log_box: VBoxContainer
var _purse_label: Label
var _orders_shape := ""


static func build(into: Control, main: Main, submit: Callable, done: Callable, view: Dictionary) -> ExchangePage:
	var p := ExchangePage.new()
	p.name = "ExchangePage"
	p._main = main
	p._submit = submit
	p._done = done
	p._view = view
	into.add_child(p)
	p.fill()
	return p


func fill() -> void:
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 8)
	_view.merge({"lot": 100, "side": 0, "item": Economy.STEEL, "amount": 0, "price": 0, "purse": Exchange.purse(_main.state)})
	_goods = Exchange.goods(_main.state)
	var top := HBoxContainer.new()
	add_child(top)
	_text(top, "Lot")
	for lot in LOTS:
		var b := _button(str(lot), _choose_lot.bind(lot))
		b.name = "Lot_%d" % lot
		b.toggle_mode = true
		b.button_pressed = lot == (_view["lot"] as int)
		top.add_child(b)
	var note := _text(top, "   Stations within %d gates. Fee %d %% and %.1f %% a gate, in the prices." % [Exchange.REACH,
			roundi(Exchange.FEE * 100.0), Exchange.FEE_GATE * 100.0], COL_DIM)
	note.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	note.clip_text = true
	var columns := HBoxContainer.new()
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	columns.add_theme_constant_override("separation", 14)
	add_child(columns)
	_build_table(columns)
	_build_side(columns)
	_fill_cells()
	_render_orders()


## Once a second, from the menu.
func update_rows() -> void:
	if Exchange.goods(_main.state) != _goods:
		_rebuild()
		return
	_fill_cells()
	if _shape() != _orders_shape:
		_render_orders()


## How many prices of the lot chosen are there.
func priced() -> int:
	return _shown.size()


func _rebuild() -> void:
	for c in get_children():
		remove_child(c)
		c.queue_free()
	_cells.clear()
	_shown.clear()
	_job = null
	fill()


## Works out the prices that are missing or old, a little every frame.
func _process(_delta: float) -> void:
	if _main == null or _main.state == null:
		return
	var start := Time.get_ticks_usec()
	var lot := _view["lot"] as int
	var budget := FILL_US if _shown.size() < _goods.size() * 2 else Exchange.STEP_US
	while true:
		if _job == null:
			_job = _next_job(lot)
			if _job == null:
				return
		if _job.step():
			_take(_job.item, _job.buying, _job.result)
			_job = null
		if Time.get_ticks_usec() - start >= budget:
			return


func _next_job(lot: int) -> Exchange.Quote:
	var changed: Exchange.Quote = null
	for item in _goods:
		for buying: bool in [false, true]:
			var known := Exchange.cached(_main.state, item, lot, buying)
			if not known.is_empty():
				if not is_same(_shown.get(_key(item, buying)), known):
					_take(item, buying, known)
			elif changed == null:
				changed = Exchange.Quote.new(_main.state, item, lot, buying)
	return changed


static func _key(item: String, buying: bool) -> String:
	return "%s|%s" % [item, buying]


func _take(item: String, buying: bool, result: Dictionary) -> void:
	_shown[_key(item, buying)] = result
	_fill_cell(item)


# --- the table -----------------------------------------------------------------------------------

func _build_table(into: Control) -> void:
	var sc := ScrollContainer.new()
	sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	into.add_child(sc)
	var pad := MarginContainer.new()    # keeps the last column clear of the scroll bar
	pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pad.add_theme_constant_override("margin_right", 10)
	sc.add_child(pad)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	pad.add_child(box)
	var grid := GridContainer.new()
	grid.columns = 9
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 10)
	box.add_child(grid)
	for head: String in ["Good", "Stored", "Sell for", "To, gates", "", "Buy for", "From, gates", "", "In reach"]:
		_text(grid, head, COL_DIM)
	for item in _goods:
		var c := {}
		_text(grid, Economy.item_name(item))
		c["stored"] = _number(grid)
		c["sell"] = _number(grid)
		c["sell_at"] = _place(grid)
		var sell := _button("Sell", _deal.bind(item, false))
		sell.name = "Sell_" + item
		grid.add_child(sell)
		c["sell_btn"] = sell
		c["buy"] = _number(grid)
		c["buy_at"] = _place(grid)
		var buy := _button("Buy", _deal.bind(item, true))
		buy.name = "Buy_" + item
		grid.add_child(buy)
		c["buy_btn"] = buy
		c["reach"] = _number(grid)
		_cells[item] = c
	box.add_child(HSeparator.new())
	_head(box, "Log")
	_log_box = VBoxContainer.new()
	box.add_child(_log_box)


func _number(into: Control) -> Label:
	var l := _text(into, "")
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	l.mouse_filter = Control.MOUSE_FILTER_STOP
	return l


func _place(into: Control) -> Label:
	var l := _text(into, "", COL_DIM)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.clip_text = true
	l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	l.mouse_filter = Control.MOUSE_FILTER_STOP
	return l


func _fill_cells() -> void:
	for item in _goods:
		_fill_cell(item)


func _fill_cell(item: String) -> void:
	if not _cells.has(item):
		return
	var c := _cells[item] as Dictionary
	var home := _main.station
	var lot := _view["lot"] as int
	var stored := floori(home.amount(item) + 0.0001)
	(c["stored"] as Label).text = str(stored)
	for buying: bool in [false, true]:
		var key := "buy" if buying else "sell"
		var price := c[key] as Label
		var at := c[key + "_at"] as Label
		var button := c[key + "_btn"] as Button
		var q := _shown.get(_key(item, buying), {}) as Dictionary
		if q.is_empty() or (q["asked"] as int) != lot:
			price.text = "..."
			at.text = ""
			button.disabled = true
			continue
		if buying:
			(c["reach"] as Label).text = str(q["stock"])
		var units := q["units"] as int
		var total := q["total"] as int
		if units < lot or total < 1:
			price.text = "-"
			at.text = "only %d" % units if units > 0 else "nobody"
			at.tooltip_text = q["why"] as String
			button.disabled = true
			continue
		price.text = "%d Cr" % total
		price.tooltip_text = "%.1f Cr a unit" % (float(total) / units)
		var parts := q["parts"] as Array
		var first := parts[0] as Dictionary
		var gates := first["gates"] as int
		var where := Trade.station_title(_main.state, first["entry"] as Dictionary)
		at.text = "%s%s%s" % [where, ", here" if gates == 0 else ", %d" % gates, "" if parts.size() == 1 else " +%d" % (parts.size() - 1)]
		var lines: Array[String] = []
		for p: Dictionary in parts:
			lines.append("%d: %s, %d gates" % [p["units"], Trade.station_title(_main.state, p["entry"] as Dictionary), p["gates"]])
		at.tooltip_text = "\n".join(lines)
		if buying:
			button.disabled = total > _main.state.credits or home.room(item) < float(lot)
		else:
			button.disabled = stored < lot


func _choose_lot(lot: int) -> void:
	_view["lot"] = lot
	_shown.clear()
	_job = null
	_rebuild()


func _deal(item: String, buying: bool) -> void:
	var q := _shown.get(_key(item, buying), {}) as Dictionary
	if q.is_empty():
		return
	var total := q["total"] as int
	var limit := ceili(total * (1.0 + SLACK)) if buying else floori(total * (1.0 - SLACK))
	var r: CmdResult = _submit.call("exchange_trade", {"side": "buy" if buying else "sell", "item": item,
			"units": float(_view["lot"] as int), "limit": limit})
	if r.ok:
		_done.call("%s %d %s for %d Cr." % ["Bought" if buying else "Sold", r.data["units"], Economy.item_name(item), r.data["cr"]])
	else:
		_done.call(r.reason, true)


# --- orders and purse ----------------------------------------------------------------------------

func _build_side(into: Control) -> void:
	var sc := ScrollContainer.new()
	sc.custom_minimum_size.x = SIDE_W
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	into.add_child(sc)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 4)
	sc.add_child(box)
	_head(box, "Standing orders")
	_wrap(box, "Every %d minutes a trader calls and does one lot of at most %d Cr for each order. The trader keeps %d %% of a sale and buys only what a station has plenty of." % [
			roundi(Exchange.CALL_S / 60.0), roundi(Exchange.CALL_CR), roundi(Exchange.ORDER_CUT * 100.0)])
	_orders_box = VBoxContainer.new()
	box.add_child(_orders_box)
	var first := HBoxContainer.new()
	box.add_child(first)
	var side := OptionButton.new()
	side.name = "OrderSide"
	side.add_item("Sell above")
	side.add_item("Buy up to")
	side.selected = _view["side"] as int
	side.focus_mode = Control.FOCUS_NONE
	first.add_child(side)
	var amount := _spin(first, "amount", Exchange.AMOUNT_MAX)
	amount.name = "OrderAmount"
	var item := OptionButton.new()
	item.name = "OrderItem"
	item.focus_mode = Control.FOCUS_NONE
	item.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for good in _goods:
		item.add_item(Economy.item_name(good))
	item.selected = maxi(_goods.find(_view["item"] as String), 0)
	first.add_child(item)
	var second := HBoxContainer.new()
	box.add_child(second)
	var word := _text(second, "")
	word.custom_minimum_size.x = 90.0
	var price := _spin(second, "price", 100000.0)
	price.name = "OrderPrice"
	_text(second, "Cr a unit")
	var write := func() -> void:
		word.text = "at most" if (_view["side"] as int) == 1 else "at least"
	write.call()
	side.item_selected.connect(func(i: int) -> void:
		_view["side"] = i
		write.call())
	item.item_selected.connect(func(i: int) -> void: _view["item"] = _goods[i])
	var set_order := _button("Set order", _set_order)
	set_order.name = "SetOrder"
	second.add_child(set_order)
	box.add_child(HSeparator.new())
	_head(box, "Purse for standing purchases")
	_purse_label = _wrap(box, "")
	var row := HBoxContainer.new()
	box.add_child(row)
	var purse := _spin(row, "purse", float(Exchange.PURSE_MAX))
	purse.name = "Purse"
	purse.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var set_purse := _button("Set purse", _set_purse)
	set_purse.name = "SetPurse"
	row.add_child(set_purse)


func _spin(into: Control, key: String, most: float) -> SpinBox:
	var s := SpinBox.new()
	s.max_value = most
	s.step = 1.0
	s.value = float(_view[key] as int)
	s.value_changed.connect(func(v: float) -> void: _view[key] = roundi(v))
	into.add_child(s)
	return s


## Everything the orders, the purse and the log show.
func _shape() -> String:
	var state := _main.state
	var rows: Array = [Exchange.purse(state), Exchange.log_rows(state).size(), floori(state.world_time / 60.0)]
	for o in Exchange.orders(state):
		rows.append([o["id"], o["side"], o["amount"], o["price"], Exchange.earned(state, o)])
	return str(rows)


func _render_orders() -> void:
	_orders_shape = _shape()
	var state := _main.state
	for box: Control in [_orders_box, _log_box]:
		for c in box.get_children():
			box.remove_child(c)
			c.queue_free()
	for o in Exchange.orders(state):
		var row := HBoxContainer.new()
		_orders_box.add_child(row)
		var buying := (o["side"] as String) == "buy"
		var cr := Exchange.earned(state, o)
		var l := _wrap(row, "%s %s %s %d\n%s %d Cr a unit\nLast hour: %s%d Cr" % ["Buy" if buying else "Sell",
				Economy.item_name(o["item"] as String), "up to" if buying else "above", roundi(o["amount"] as float),
				"at most" if buying else "at least", o["price"], "+" if cr > 0 else "", cr], COL_GOOD if cr > 0 else Color.WHITE)
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var strike := _button("Strike", _strike.bind(o["id"] as int))
		strike.name = "Strike_%d" % (o["id"] as int)
		row.add_child(strike)
	if Exchange.orders(state).is_empty():
		_wrap(_orders_box, "None.")
	_purse_label.text = "%d Cr left to spend%s" % [Exchange.purse(state), "" if Exchange.purse(state) > 0 else ": nothing is bought"]
	var rows := Exchange.log_rows(state)
	for i in mini(rows.size(), LOG_SHOWN):
		var entry := rows[rows.size() - 1 - i] as Dictionary
		var age := floori(maxf(state.world_time - (entry["t"] as float), 0.0) / 60.0)
		_wrap(_log_box, "%s: %s" % ["now" if age < 1 else "%d min ago" % age if age < 120 else "%d h ago" % floori(age / 60.0), entry["text"]])
	if rows.is_empty():
		_wrap(_log_box, "Nothing yet.")


func _set_order() -> void:
	_said("exchange_order", {"side": "buy" if (_view["side"] as int) == 1 else "sell", "item": _view["item"],
			"amount": float(_view["amount"] as int), "price": _view["price"]}, "Order set.")


func _strike(id: int) -> void:
	_said("exchange_cancel", {"id": id}, "Order struck.")


func _set_purse() -> void:
	_said("exchange_purse", {"amount": _view["purse"]}, "Purse set.")


func _said(cmd: String, args: Dictionary, good: String) -> void:
	var r: CmdResult = _submit.call(cmd, args)
	if r.ok:
		_done.call(good)
	else:
		_done.call(r.reason, true)


# --- controls ------------------------------------------------------------------------------------

func _head(into: Control, text: String) -> void:
	_text(into, text).add_theme_font_size_override("font_size", 18)


func _text(into: Control, text: String, col := Color.WHITE) -> Label:
	var l := Label.new()
	l.text = text
	l.modulate = col
	into.add_child(l)
	return l


func _wrap(into: Control, text: String, col := COL_DIM) -> Label:
	var l := _text(into, text, col)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size.x = 200.0
	return l


func _button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(cb)
	return b
