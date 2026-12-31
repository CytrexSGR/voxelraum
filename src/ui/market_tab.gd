class_name MarketTab
extends VBoxContainer
## The Market tab of the station menu (docs/plan-sandbox-2.md, step 1): at home where the stock and the hold sell best,
## everywhere the runs that pay most from here. All prices come from `PriceBook`, so each one has an age. Acting goes
## through the menu's callables: loading is the `move_cargo` command, a route is the HUD route. Rows are named
## `Sell_<item>` and `Run_<n>` so tests can find them. English only.

const COL_DIM := Color(0.85, 0.93, 1.0, 0.65)
const COL_GOOD := Color(0.5, 1.0, 0.6)
const COL_BAD := Color(1.0, 0.75, 0.3)
const MAX_SALES := 8
const NO_PRICES := "No prices yet, the first report comes in a moment."
const NO_RUN := "No run pays right now."
const LOOKING := "Looking for the best runs."
## Time the first step of a search may take while the tab is built (us); after that `RunFeed.STEP_US` a frame.
const FIRST_STEP_US := 6000
const SOURCE := "Prices from the market report, every 10 min, two gates around you and your home."

var _view: EconView
var _owner := ""
var _ship: Ship
## The home station, null at every other place.
var _home: Station
## (cmd, args) -> CmdResult
var _submit: Callable
## (text, bad): shows the message and rebuilds the menu.
var _done: Callable
## (system id): sets the HUD route, the current system clears it.
var _route: Callable
## The runs, searched over several frames; kept by the menu across rebuilds.
var _feed: PriceBook.RunFeed
## The box of the runs section and the runs it lists (without their ages).
var _runs_box: VBoxContainer
var _listed := ""


## Fills `body` with the tab. Returns it (already a child of `body`). `memory` outlives the tab: hand the same one to
## every rebuild so the runs of the last one show while the next are searched.
static func build(body: Control, view: EconView, owner_id: String, ship: Ship, home: Station, submit: Callable,
		done: Callable, route: Callable, memory := {}) -> MarketTab:
	var t := MarketTab.new()
	t._view = view
	t._owner = owner_id
	t._ship = ship
	t._home = home
	t._submit = submit
	t._done = done
	t._route = route
	if not memory.has("runs"):
		memory["runs"] = PriceBook.RunFeed.new()
	t._feed = memory["runs"] as PriceBook.RunFeed
	body.add_child(t)
	t.fill()
	return t


func fill() -> void:
	add_theme_constant_override("separation", 4)
	var known := PriceBook.stations(_view, _owner)
	if known.is_empty():
		add_child(_label(NO_PRICES, 0.0, COL_DIM))
	else:
		if _home != null:
			_sales(known)
			add_child(HSeparator.new())
		_runs()
	add_child(_label(SOURCE, 0.0, COL_DIM))


# --- where the own stock sells -------------------------------------------------------------------

## One row per good in storage or hold, highest total value first. The load is what is aboard plus what of the storage
## still fits the goods hold; ore cannot be loaded here, so only the ore already aboard counts.
func _sales(known: Array[Dictionary]) -> void:
	var st := _view.state
	var bests := best_known(_view, _owner, st.current_system, "", known)
	var rows: Array[Dictionary] = []
	for item: String in Economy.ITEMS:
		var aboard := floorf(_ship.hold_units(item))
		var stored := 0.0 if Economy.ORE_BLOCK.has(item) else floorf(_home.amount(item))
		if aboard < 1.0 and stored < 1.0:
			continue
		var load_n := floorf(minf(stored, _ship.goods_room()))
		var best := bests.get(item, {}) as Dictionary
		if best.is_empty():
			continue
		var units := aboard + load_n
		rows.append({"item": item, "units": units, "load": load_n, "stored": stored, "best": best,
			"total": PriceBook.sale_total(best["unit"] as float, best["stock"] as float, units, best["target"] as float, best["kind"] as int,
				best["room"] as float)})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if (a["total"] as int) != (b["total"] as int):
			return (a["total"] as int) > (b["total"] as int)
		return (a["item"] as String) < (b["item"] as String))
	add_child(_label("Your stock sells best at", 0.0, Color(1, 1, 1)))
	if rows.is_empty():
		add_child(_label("Nothing to sell in your storage or hold.", 0.0, COL_DIM))
		return
	add_child(_row([["Item", 120.0], ["Units", 60.0], ["Sell at", 250.0], ["Gates", 50.0], ["Each", 60.0], ["About", 90.0],
		["Price from", 100.0]]))
	var full := false
	for r: Dictionary in rows.slice(0, MAX_SALES):
		var item := r["item"] as String
		var best := r["best"] as Dictionary
		var units := r["units"] as float
		var load_n := r["load"] as float
		var row := _row([[Economy.item_name(item), 120.0], ["%d" % roundi(units), 60.0], [best["title"] as String, 250.0],
			["%d" % (best["gates"] as int), 50.0], ["%d Cr" % (best["price"] as int), 60.0],
			["%d Cr" % (r["total"] as int) if units >= 1.0 else "-", 90.0], [EconView.age_text(best["age_s"] as float), 100.0]], Color(1, 1, 1))
		row.name = "Sell_%s" % item
		if load_n >= 1.0:
			row.add_child(_button("Load + route", _load.bind(item, load_n, best["system"], best["title"], best["id"])))
		elif (r["stored"] as float) >= 1.0 and units < 1.0:
			full = true
		else:
			row.add_child(_button("Route", _go.bind(best["system"], "Sell at %s" % (best["title"] as String), item, best["id"])))
		add_child(row)
	if full:
		add_child(_label("Your goods hold is full.", 0.0, COL_BAD))


## item -> the best known sale with an open way to it: {"id", "title", "system", "system_name", "gates", "price", "unit", "stock",
## "target", "room", "kind" (`PriceBook.shelf_kind`), "age_s"}. The answer of `PriceBook.best_sales` for every good at once: the records are read once, not once per good,
## because the menu rebuilds every second. `skip` is a station id to leave out.
static func best_known(view: EconView, owner_id: String, from: int, skip := "",
		known: Array[Dictionary] = []) -> Dictionary:
	var out := {}
	var gates := PriceBook.reach(view.state, from)
	for s in (known if not known.is_empty() else PriceBook.stations(view, owner_id)):   # by id: of two equal offers the first stays
		var g := gates.get(s["system"], -1) as int
		if s["id"] == skip or g < 0:
			continue
		for r: Dictionary in s["rows"] as Array:
			var item := r["item"] as String
			var price := r["sell"] as int
			var old := out.get(item, {}) as Dictionary
			if old.is_empty() or price > (old["price"] as int) or (price == (old["price"] as int) and g < (old["gates"] as int)):
				out[item] = {"id": s["id"], "title": s["title"], "system": s["system"], "system_name": s["system_name"], "gates": g,
					"price": price, "unit": PriceBook.unit_price(r, "sell"), "stock": r["stock"], "target": r["target"],
					"room": r.get("room", 0.0), "kind": PriceBook.shelf_kind(item, s["makes"] as Array, s["needs"] as Array), "age_s": s["age_s"]}
	return out


func _load(item: String, units: float, system_id: int, title: String, station_id: String) -> void:
	var r := _submit.call("move_cargo", {"item": item, "units": units, "to": "ship"}) as CmdResult
	if not r.ok:
		_done.call(r.reason, true)
		return
	Trade.set_run(_view.state, item, station_id)
	_route.call(system_id)
	var where := "%s is in this system" % title if system_id == _view.state.current_system else "route set to %s" % title
	_done.call("Loaded %d %s, %s" % [roundi(r.data["units"] as float), Economy.item_name(item), where], false)


# --- runs ----------------------------------------------------------------------------------------

func _runs() -> void:
	add_child(_label("Best runs from here", 0.0, Color(1, 1, 1)))
	var st := _view.state
	var place := "%d|%d" % [st.get_instance_id(), st.current_system]
	var key := "%s|%d|%.0f" % [PriceBook.signature(st), st.credits, _ship.goods_room()]
	if _feed.wants(place, key):
		_feed.ask(place, key, PriceBook.RunSearch.new(_view, _owner, st.current_system, _ship.goods_room(), st.credits))
	_feed.step(FIRST_STEP_US)
	_runs_box = VBoxContainer.new()
	_runs_box.add_theme_constant_override("separation", 4)
	add_child(_runs_box)
	_list_runs()


## A step of the search a frame; the list follows when an answer differs from what it shows.
func _process(_delta: float) -> void:
	if _feed == null or _runs_box == null:
		return
	_feed.step()
	# Not under a held button: the row would be gone before the click lands.
	if _feed.ready and _listed != _runs_key(_feed.rows) and not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		var focus := get_viewport().gui_get_focus_owner()
		var held := String(focus.get_parent().name) if focus != null and _runs_box.is_ancestor_of(focus) else ""
		for c in _runs_box.get_children():
			_runs_box.remove_child(c)
			c.queue_free()
		_list_runs()
		var row := _runs_box.get_node_or_null(held) if held != "" else null
		if row != null:
			for c in row.get_children():
				if c is Button:
					(c as Button).grab_focus()


## What the list shows of `runs`, but for the ages (they follow with the menu's next rebuild).
func _runs_key(runs: Array[Dictionary]) -> String:
	var out := "%d" % runs.size()
	for r in runs:
		out += "|%s %s %s %d %d %.0f" % [r["item"], r["buy_station"], r["sell_station"], r["profit"], r["gates"], r["units"]]
	return out


func _list_runs() -> void:
	var st := _view.state
	if not _feed.ready:
		_listed = ""
		_runs_box.add_child(_label(LOOKING, 0.0, COL_DIM))
		return
	var runs := _feed.rows
	_listed = _runs_key(runs)
	if runs.is_empty():
		_runs_box.add_child(_label(NO_RUN, 0.0, COL_DIM))
		if _ship.goods_room() < 1.0:
			_runs_box.add_child(_label("Your goods hold is full.", 0.0, COL_BAD))
		return
	_runs_box.add_child(_row([["Cargo", 140.0], ["Buy at", 200.0], ["Sell at", 200.0], ["Trip", 110.0], ["Profit", 130.0],
		["Price from", 90.0]]))
	for i in runs.size():
		var r := runs[i]
		var row := _row([["%s x %d" % [Economy.item_name(r["item"] as String), roundi(r["units"] as float)], 140.0],
			[r["buy_title"] as String, 200.0], [r["sell_title"] as String, 200.0],
			["%d gate%s, %d min" % [r["gates"] as int, "" if (r["gates"] as int) == 1 else "s", roundi(r["minutes"] as float)], 110.0],
			["%d Cr, %d/min" % [r["profit"] as int, roundi(r["per_min"] as float)], 130.0],
			[EconView.age_text(r["age_s"] as float), 90.0]], Color(1, 1, 1))
		row.name = "Run_%d" % i
		var sell := st.current_system == (r["buy_system"] as int) and _ship.hold_units(r["item"] as String) >= 1.0
		var target := (r["sell_system"] if sell else r["buy_system"]) as int
		var what := "Sell at %s" % (r["sell_title"] as String) if sell else "Buy at %s" % (r["buy_title"] as String)
		row.add_child(_button("Route", _go.bind(target, what, r["item"], r["sell_station"], "" if sell else r["buy_station"])))
		_runs_box.add_child(row)


func _go(system_id: int, what: String, item: String, sell_id: String, buy_id := "") -> void:
	Trade.set_run(_view.state, item, sell_id, buy_id)
	_route.call(system_id)
	var here := system_id == _view.state.current_system
	_done.call("%s: %s" % [what, "it is in this system" if here else "route set"], false)


# --- widgets -------------------------------------------------------------------------------------

## A row of fixed-width cells [text, width]; a long text is cut so that no row widens the menu.
func _row(cells: Array, col := COL_DIM) -> HBoxContainer:
	var row := HBoxContainer.new()
	for c: Array in cells:
		var l := _label(c[0] as String, c[1] as float, col)
		l.clip_text = true
		l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		row.add_child(l)
	return row


func _label(text: String, width := 0.0, col := Color(1, 1, 1)) -> Label:
	var l := Label.new()
	l.text = text
	if width > 0.0:
		l.custom_minimum_size.x = width
	l.modulate = col
	return l


func _button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.pressed.connect(cb)
	return b
