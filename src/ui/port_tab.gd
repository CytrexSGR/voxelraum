class_name PortTab
extends VBoxContainer
## The Port tab of the home station menu (docs/plan-economy.md, Decision 11): one row per item with the stock in the
## base, its standing order and buttons to sell the surplus above a level, to buy up to a level, to change the level
## and the price limit, or to clear the order. Every button goes through `port.set_order` / `port.clear_order` with
## origin "ui" (rule MP2); the rows are refreshed after each command. English only.

const COL_DIM := Color(0.85, 0.93, 1.0, 0.65)
const COL_SELL := Color(0.5, 1.0, 0.6)
const COL_BUY := Color(0.45, 0.65, 1.0)
const COL_BAD := Color(1.0, 0.45, 0.35)
const UNITS_STEP := 10.0   # 10-unit steps; the level goes up to the command's cap
const PRICE_STEP := 5
const DEFAULT_UNITS := 50.0
## Shown when Lvl or Price is pressed for an item without an order.
const NEED_ORDER := "Choose Sell or Buy for an item first, then change its level and price."

var home: Station
var cmds: Commands
var seat_id := "local"
var econ: EconSim
var say: Callable = Callable()

var _rows: Dictionary = {}   # item -> {"stock", "order"} Labels
var _msg: Label


## True when the base has a trade port and the economy runs: the tab only exists then.
static func available(main: Main) -> bool:
	if main == null or not Tuning.g().econ_enabled or main.state == null or main.state.sim == null or main.state.sim.econ == null:
		return false
	var st := FactoryCommands.station_of(main, Bases.HOME)
	return st != null and st.block_count(Blocks.TRADE_PORT) >= 1


static func build(body: Control, station: Station, main: Main, say_cb := Callable()) -> PortTab:
	var t := PortTab.new()
	t.home = station
	t.say = say_cb
	if main != null:
		t.cmds = Commands.of(main)
		t.econ = main.state.sim.econ if main.state != null and main.state.sim != null else null
		var seats := Seats.of(main)
		if seats != null:
			t.seat_id = seats.local_seat().id
	body.add_child(t)
	t.rebuild()
	return t


## "Port: 2 orders" for a panel line, "" without orders.
static func summary(e: EconSim) -> String:
	if e == null:
		return ""
	var n := (e.orders.get(Bases.HOME, {}) as Dictionary).size()
	return "" if n == 0 else "Port: %d order%s" % [n, "" if n == 1 else "s"]


func rebuild() -> void:
	for c in get_children():
		c.queue_free()
		remove_child(c)
	_rows.clear()
	add_theme_constant_override("separation", 4)
	_msg = Label.new()
	_msg.text = NEED_ORDER
	_msg.modulate = COL_DIM
	add_child(_msg)
	if home == null or not is_instance_valid(home) or home.grid == null or econ == null:
		add_child(_label("No trade port.", 0.0, COL_DIM))
		return
	add_child(_label("Sell sends the stock above the level to stations that need it; Buy fetches goods up to the level. Freighters carry both, and pirates may attack them.", 0.0, COL_DIM))
	var head := HBoxContainer.new()
	for h: Array in [["Item", 150.0], ["In base", 80.0], ["Order", 260.0]]:
		head.add_child(_label(h[0] as String, h[1] as float, COL_DIM))
	add_child(head)
	for item in Economy.ITEMS:
		_add_row(item)
	update_rows()


func _label(text: String, width := 0.0, col := Color(1, 1, 1)) -> Label:
	var l := Label.new()
	l.text = text
	if width > 0.0:
		l.custom_minimum_size.x = width
	l.modulate = col
	return l


func _btn(text: String, cb: Callable, nm := "", tip := "") -> Button:
	var b := Button.new()
	b.text = text
	b.tooltip_text = tip
	b.custom_minimum_size.x = 56.0
	if nm != "":
		b.name = nm
	b.pressed.connect(cb)
	return b


func _add_row(item: String) -> void:
	var row := HBoxContainer.new()
	row.name = "Order_%s" % item
	row.add_child(_label(Economy.item_name(item), 150.0))
	var stock := _label("", 80.0)
	var order := _label("", 260.0)
	row.add_child(stock)
	row.add_child(order)
	row.add_child(_btn("Sell", _on_side.bind(item, "sell"), "Sell", "Send the stock above the level to stations that need it"))
	row.add_child(_btn("Buy", _on_side.bind(item, "buy"), "Buy", "Fetch goods from stations until the base holds the level"))
	row.add_child(_btn("Lvl -", _on_units.bind(item, -UNITS_STEP), "UnitsMinus", "Lower the level by %d units" % roundi(UNITS_STEP)))
	row.add_child(_btn("Lvl +", _on_units.bind(item, UNITS_STEP), "UnitsPlus", "Raise the level by %d units" % roundi(UNITS_STEP)))
	row.add_child(_btn("Price -", _on_price.bind(item, -PRICE_STEP), "PriceMinus", "Lower the price limit by %d (0 = any price)" % PRICE_STEP))
	row.add_child(_btn("Price +", _on_price.bind(item, PRICE_STEP), "PricePlus", "Raise the price limit by %d (sell: minimum, buy: maximum)" % PRICE_STEP))
	row.add_child(_btn("Clear", _on_clear.bind(item), "Clear", "Remove the order of this item"))
	add_child(row)
	_rows[item] = {"stock": stock, "order": order}


static func order_text(o: Dictionary) -> String:
	if o.is_empty():
		return "-"
	var side := o["side"] as String
	var price := o["price"] as int
	var lim := "any price" if price <= 0 else ("min %d" % price if side == "sell" else "max %d" % price)
	return ("Sell above %d, %s" if side == "sell" else "Buy up to %d, %s") % [roundi(o["units"] as float), lim]


func update_rows() -> void:
	if home == null or not is_instance_valid(home) or econ == null:
		return
	var ord := econ.orders.get(Bases.HOME, {}) as Dictionary
	for item: String in _rows:
		var r := _rows[item] as Dictionary
		(r["stock"] as Label).text = "%d" % roundi(home.amount(item))
		var o := ord.get(item, {}) as Dictionary
		var l := r["order"] as Label
		l.text = order_text(o)
		l.modulate = Color(1, 1, 1) if o.is_empty() else (COL_SELL if (o["side"] as String) == "sell" else COL_BUY)


func _order(item: String) -> Dictionary:
	return (econ.orders.get(Bases.HOME, {}) as Dictionary).get(item, {}) as Dictionary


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
	update_rows()



func _on_side(item: String, side: String) -> void:
	var o := _order(item)
	_submit("port.set_order", {"base": Bases.HOME, "item": item, "side": side,
		"units": (o["units"] as float) if not o.is_empty() else DEFAULT_UNITS,
		"price": (o["price"] as int) if not o.is_empty() else 0})


func _on_units(item: String, delta: float) -> void:
	var o := _order(item)
	if o.is_empty():
		_msg.text = NEED_ORDER
		_msg.modulate = COL_DIM
		return
	_submit("port.set_order", {"base": Bases.HOME, "item": item, "side": o["side"],
		"units": maxf((o["units"] as float) + delta, 0.0), "price": o["price"]})


func _on_price(item: String, delta: int) -> void:
	var o := _order(item)
	if o.is_empty():
		_msg.text = NEED_ORDER
		_msg.modulate = COL_DIM
		return
	_submit("port.set_order", {"base": Bases.HOME, "item": item, "side": o["side"],
		"units": o["units"], "price": maxi((o["price"] as int) + delta, 0)})


func _on_clear(item: String) -> void:
	_submit("port.clear_order", {"base": Bases.HOME, "item": item})
