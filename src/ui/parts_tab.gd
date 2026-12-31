class_name PartsTab
extends VBoxContainer
## The Parts tab of the station menu (docs/plan-sandbox-2-items.md, lane U): the mounts of the ship and what fits them, the
## shelf of a shop, the bench at home, and the stock of parts. Everything shown comes out of `data()`; acting goes through
## `submit` with the commands of `ItemCommands`. The menu calls `update_rows` while it is open: the tab rebuilds only when
## something shown changed, and the job bars move on their own. Which view, selection, filters and scroll positions live
## in `memory`, which the menu keeps across rebuilds. English only.

const COL_DIM := Color(0.85, 0.93, 1.0, 0.65)
const COL_GOOD := Color(0.5, 1.0, 0.6)
const COL_BAD := Color(1.0, 0.75, 0.3)
const EMPTY := "Shops, pirate hoards, old hulks and your workshop have parts."
const VIEWS: Array[String] = ["Fit", "Shop", "Workshop", "Stock"]
## Workshop filter button -> families of `Items.family_of`.
const FAMILIES := {"Weapons": ["laser", "kinetic", "missile", "pd"], "Shields": ["shield"], "Engines": ["thruster"],
	"Cargo": ["cargo"], "Mining": ["mining"]}
## Key of `Fitting.numbers` -> [label, unit, lower is better].
const NUMBERS := {"dps": ["DPS", "", false], "mining": ["Mining", "/s", false], "shield": ["Shield", "", false],
	"shield_regen": ["Recharge", "/s", false], "thrust": ["Thrust", "", false], "goods_cap": ["Hold", "", false],
	"ore_cap": ["Ore", "", false], "mass": ["Mass", "", true]}
## A selection of a whole group of mounts, not of one kind of item in it.
const ALL := "*"
## The most one `item_sell` or `item_make` takes.
const MAX_PER_COMMAND := 100

## (tab) -> Dictionary: tests and pictures put their own data in place of the game's.
static var source := Callable()

var _state: GameState
var _ship: Ship
## The home station, null at every other place.
var _home: Station
## The station entry, {} at home.
var _entry: Dictionary = {}
## (cmd, args) -> CmdResult
var _submit: Callable
## (text, bad): shows the message and rebuilds the menu.
var _done: Callable
var _memory: Dictionary = {}

var _data: Dictionary = {}
var _key := ""
var _shown_view := ""
var _bar_row: HBoxContainer
var _top: HFlowContainer
var _columns: HBoxContainer
## Column name -> its content; the scroll containers around them live as long as the view does.
var _cols: Dictionary = {}
## Job index -> [ProgressBar, Label]
var _job_bars: Array[Array] = []


static func build(body: Control, state: GameState, ship: Ship, home: Station, entry: Dictionary, submit: Callable,
		done: Callable, memory: Dictionary = {}) -> PartsTab:
	var t := PartsTab.new()
	t._state = state
	t._ship = ship
	t._home = home
	t._entry = entry
	t._submit = submit
	t._done = done
	t._memory = memory
	body.add_child(t)
	t.fill()
	return t


# --- data ------------------------------------------------------------------------------------------

## Everything the tab shows. "fitting" (cell) -> ids from the hold and the storage, "preview" (cell, id) -> numbers with
## that item fitted, "sell_price" (id) -> Cr, "problem" (id) -> why it cannot be made, "seconds" (id) -> job time (0 =
## unknown), "taken" (id) -> pieces taken apart towards the plan (-1 = unknown).
func data() -> Dictionary:
	if source.is_valid():
		return source.call(self) as Dictionary
	var at_home := _home != null and is_instance_valid(_home)
	var shop := not at_home and not _entry.is_empty() and ItemShop.open(_entry)
	var hold := _counts(_ship.goods)
	var storage := _counts(_home.storage) if at_home else {}
	var body := _body()
	var d := {"home": at_home, "shop_open": shop, "hold": hold, "storage": storage,
		"mounts": Fitting.mounts(body), "numbers": Fitting.numbers(body), "lasers_fire": _ship.max_lasers() if body == _ship else 0,
		"fitting": func(cell: Vector3i) -> Array[String]: return Fitting.fitting(body, cell, _merged(hold, storage)),
		"preview": _preview,
		"credits": _state.credits, "room": _ship.goods_room(), "plans_known": Array(_state.item_plans),
		"shelf": [] as Array[Dictionary], "plans": [] as Array[Dictionary],
		"sell_price": func(id: String) -> int: return ItemShop.sell_price(_state, _entry, id) if shop else 0,
		"known": [] as Array[String], "jobs": [] as Array[Dictionary], "benches": 0,
		"amount": func(item: String) -> float: return _home.available(item) if at_home else 0.0,
		"problem": func(id: String) -> String: return _home.workshop.problem(_state, id) if at_home else "No workshop",
		"seconds": _job_seconds, "taken": _taken_apart}
	if shop:
		d["shelf"] = ItemShop.shelf(_state, _entry)
		d["plans"] = ItemShop.plans(_state, _entry)
	d["workshop"] = at_home
	if at_home:
		d["known"] = Workshop.known(_state)
		if _memory.get("outpost", false) as bool:
			d["workshop"] = _home.workshop.benches() > 0 or not _home.workshop.jobs.is_empty()   # none without assemblers
		else:
			(d["known"] as Array).push_front(OutpostKit.ID)   # made at home only
		d["jobs"] = _home.workshop.jobs
		d["benches"] = _home.workshop.benches()
	return d


## What the Fit view works on: the ship, or at home the station and its guns.
func _body() -> VoxelBody:
	return _home as VoxelBody if _on_station() else _ship as VoxelBody


func _on_station() -> bool:
	return (_memory.get("body", "ship") as String) == "station" and _home != null and is_instance_valid(_home)


## Switches the Fit view between the ship and the station.
func work_on(what: String) -> void:
	_memory["body"] = what
	_memory.erase("block")
	_memory["item"] = ALL
	_rebuild(data())


## Whole units of the items and materials in a hold or a storage.
static func _counts(goods: Dictionary) -> Dictionary:
	var out := {}
	for k: String in goods:
		var n := floori((goods[k] as float) + 0.0001)
		if n > 0 and (Items.is_item(k) or k == Economy.PIRATE_TECH or k == Economy.RELIC_CORE or k == OutpostKit.ID):
			out[k] = n
	return out


static func _merged(a: Dictionary, b: Dictionary) -> Dictionary:
	var out := a.duplicate()
	for k: String in b:
		out[k] = (out.get(k, 0) as int) + (b[k] as int)
	return out


## The numbers with `id` on the mount at `cell`: the item is put there for the count and taken off again, without a signal.
func _preview(cell: Vector3i, id: String) -> Dictionary:
	var body := _body()
	var items := body.grid.items
	var had := items.has(cell)
	var old := items.get(cell, "") as String
	items[cell] = id
	var out := Fitting.numbers(body)
	if had:
		items[cell] = old
	else:
		items.erase(cell)
	return out


func _job_seconds(id: String) -> float:
	return Workshop.time_of(id)


func _taken_apart(id: String) -> int:
	return _home.workshop.taken_apart(id) if _home != null else -1


# --- frame -----------------------------------------------------------------------------------------

func fill() -> void:
	add_theme_constant_override("separation", 6)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	_bar_row = HBoxContainer.new()
	add_child(_bar_row)
	_top = HFlowContainer.new()
	_top.add_theme_constant_override("h_separation", 16)
	add_child(_top)
	_columns = HBoxContainer.new()
	_columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_columns.add_theme_constant_override("separation", 12)
	add_child(_columns)
	_rebuild(data())


## Brings the open tab up to date: a rebuild when something shown changed, else only the job bars move.
func update_rows() -> void:
	var d := data()
	if _structure(d) != _key:
		_rebuild(d)
		return
	_data = d
	var jobs := d["jobs"] as Array
	for i in mini(_job_bars.size(), jobs.size()):
		_set_job(i, jobs[i] as Dictionary)


## The views that apply here; the first one opens.
func views() -> Array[String]:
	var out: Array[String] = ["Fit"]
	if _data["shop_open"] as bool:
		out.append("Shop")
	if _data.get("workshop", _data["home"]) as bool:
		out.append("Workshop")
	out.append("Stock")
	return out


func view() -> String:
	var v := _memory.get("view", "") as String
	var all := views()
	if all.has(v):
		return v
	return "Shop" if not (_data["home"] as bool) and all.has("Shop") else all[0]


func show_view(v: String) -> void:
	_memory["view"] = v
	_rebuild(data())


## What the current view shows, as a string: equal strings need no rebuild.
func _structure(d: Dictionary) -> String:
	var parts: Array = [d["home"], d["shop_open"], _memory.get("view", "")]
	var old := _data
	_data = d
	var v := view()
	_data = old
	match v:
		"Fit":
			parts.append_array([d["mounts"], d["numbers"], d["hold"], d["storage"]])
		"Shop":
			parts.append_array([d["shelf"], d["plans"], d["plans_known"], d["hold"], d["credits"], d["room"], d["mounts"]])
		"Workshop":
			parts.append_array([d["known"], d["storage"], d["benches"], d["plans_known"]])
			for job: Dictionary in d["jobs"] as Array:
				parts.append(job["id"])
			# Only what the bills show: more than five times the need reads the same.
			var amount := d["amount"] as Callable
			for id: String in d["known"] as Array:
				var bill := OutpostKit.bill_of(id)
				for item: String in bill:
					parts.append(floori(minf(amount.call(item) as float, (bill[item] as float) * 5.0)))
				parts.append((d["problem"] as Callable).call(id))
		"Stock":
			parts.append_array([d["hold"], d["storage"], d["room"]])
	return str(parts)


func _rebuild(d: Dictionary) -> void:
	_key = _structure(d)
	_data = d
	_job_bars.clear()
	var v := view()
	_clear(_bar_row)
	_clear(_top)
	for name_v in views():
		var b := _button(name_v, show_view.bind(name_v))
		b.name = "View_%s" % name_v
		b.toggle_mode = true
		b.button_pressed = name_v == v
		_bar_row.add_child(b)
	if v != _shown_view:
		_shown_view = v
		_cols.clear()
		_clear(_columns)
	else:
		for c: VBoxContainer in _cols.values():
			_clear(c)
	match v:
		"Fit":
			_build_fit()
		"Shop":
			_build_shop()
		"Workshop":
			_build_workshop()
		"Stock":
			_build_stock()


## A scrolling column of the current view, `ratio` wide against the others; its scroll position is remembered.
func _column(column: String, ratio := 1.0) -> VBoxContainer:
	if _cols.has(column):
		return _cols[column] as VBoxContainer
	var sc := ScrollContainer.new()
	sc.name = "Scroll_%s" % column
	sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.size_flags_stretch_ratio = ratio
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_columns.add_child(sc)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 4)
	sc.add_child(box)
	_cols[column] = box
	_keep_scroll(sc, "%s/%s" % [_shown_view, column])
	return box


## Restores the remembered position once the column has its height, then keeps recording it.
func _keep_scroll(sc: ScrollContainer, key: String) -> void:
	var bar := sc.get_v_scroll_bar()
	var want := _memory.get(key, 0) as int
	var pending := [want > 0]
	bar.changed.connect(func() -> void:
		if pending[0] as bool and bar.max_value > bar.page:
			pending[0] = false
			sc.set_deferred("scroll_vertical", want))
	bar.value_changed.connect(func(value: float) -> void:
		if not (pending[0] as bool) and sc.is_inside_tree():
			_memory[key] = roundi(value))


# --- fit -------------------------------------------------------------------------------------------

## Mounts of one block, in the order `Fitting.mounts` gives them: [{"block", "label", "base_ids", "mounts"}].
func groups() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var at := {}
	for m: Dictionary in _data["mounts"] as Array:
		var block := m["block"] as int
		if not at.has(block):
			at[block] = out.size()
			out.append({"block": block, "label": m["label"], "base_ids": m["base_ids"], "mounts": [] as Array[Dictionary]})
		(out[at[block] as int]["mounts"] as Array).append(m)
	return out


## The selected group, {} without mounts. The first one until he picks another.
func _group() -> Dictionary:
	var all := groups()
	for g in all:
		if (g["block"] as int) == (_memory.get("block", -1) as int):
			return g
	return all[0] if not all.is_empty() else {}


## The selected kind of item in the group ("" = standard), `ALL` for the whole group.
func _selected_item() -> String:
	var want := _memory.get("item", ALL) as String
	var g := _group()
	if want != ALL and not g.is_empty():
		for m: Dictionary in g["mounts"] as Array:
			if (m["item"] as String) == want:
				return want
	return ALL


## Cells of the selection that do not carry `id` yet, the weakest first: what "Fit" and "Fit all" replace.
func targets(id: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var g := _group()
	if g.is_empty():
		return out
	var sel := _selected_item()
	for tier in range(-1, Items.TIERS):
		for m: Dictionary in g["mounts"] as Array:
			var on := m["item"] as String
			if on != id and not _is_standard(m, id) and (sel == ALL or on == sel) and (-1 if on == "" else Items.parse(on).get("tier", 0) as int) == tier:
				out.append(m)
	return out


## Whether `id` is the standard part the bare mount `m` already is: fitting it would only use up a piece.
static func _is_standard(m: Dictionary, id: String) -> bool:
	var bases := m["base_ids"] as Array
	return (m["item"] as String) == "" and not bases.is_empty() and id == Items.make_id(bases[0] as String, 0)


func select(block: int, item := ALL) -> void:
	_memory["block"] = block
	_memory["item"] = item
	_rebuild(data())


func _build_fit() -> void:
	_numbers_line({})
	var left := _column("mounts", 0.62)
	var right := _column("fitting")
	if _data["home"] as bool:
		var pick := HBoxContainer.new()
		for what: Array in [["ship", "Ship"], ["station", "Station"]]:
			var b := _button(what[1] as String, work_on.bind(what[0]))
			b.name = "On_%s" % what[0]
			b.toggle_mode = true
			b.button_pressed = _on_station() == (what[0] == "station")
			pick.add_child(b)
		left.add_child(pick)
	var all := groups()
	if all.is_empty():
		left.add_child(_note("No part of this %s takes an item." % ("station" if _on_station() else "ship")))
		right.add_child(_note(EMPTY))
		return
	var g := _group()
	var sel := _selected_item()
	for group in all:
		var block := group["block"] as int
		var chosen := block == (g["block"] as int)
		var head := _button("%s x%d" % [group["label"], (group["mounts"] as Array).size()], select.bind(block))
		head.name = "Group_%d" % block
		head.alignment = HORIZONTAL_ALIGNMENT_LEFT
		head.toggle_mode = true
		head.button_pressed = chosen and sel == ALL
		left.add_child(head)
		var count := {}
		for m: Dictionary in group["mounts"] as Array:
			count[m["item"]] = (count.get(m["item"], 0) as int) + 1
		for item: String in count:
			var row := HBoxContainer.new()
			row.add_child(_stripe(item))
			var b := _button("%dx %s%s" % [count[item], _short(item), _pip_text(item)], select.bind(block, item))
			b.name = "Item_%d_%s" % [block, item.replace(":", "_") if item != "" else "standard"]
			b.alignment = HORIZONTAL_ALIGNMENT_LEFT
			b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b.clip_text = true
			b.toggle_mode = true
			b.button_pressed = chosen and sel == item
			if item != "":
				b.tooltip_text = _tooltip(item)
			row.add_child(b)
			left.add_child(row)
	var lasers := 0
	for m: Dictionary in _data["mounts"] as Array:
		lasers += 1 if Modules.family_ids(Blocks.LASER).has(m["block"] as int) else 0
	var fire := _data.get("lasers_fire", 0) as int
	if fire > 0 and lasers > fire:
		left.add_child(_note("%d of %d small lasers fire on a hull of this size, those with a part first." % [fire, lasers]))
	if not _on_station():
		_homeless(left, all)
	_candidates(right, g, sel)


## Parts he owns that no mount of this ship takes, and the block that would.
func _homeless(box: VBoxContainer, all: Array[Dictionary]) -> void:
	var bases := {}
	for g in all:
		for b: String in g["base_ids"] as Array:
			bases[b] = true
	var owned := _merged(_data["hold"] as Dictionary, _data["storage"] as Dictionary)
	var ids := owned.keys().filter(func(k: String) -> bool: return Items.is_item(k) and not bases.has(Items.parse(k)["base"]))
	if ids.is_empty():
		return
	box.add_child(_note(InputSetup.expand("No mount on this ship. Place one in build mode ({build_toggle}):")))
	for id: String in ids:
		var row := HBoxContainer.new()
		row.add_child(_stripe(id))
		row.add_child(_title(id))
		box.add_child(row)


## What fits the selected mounts, with the difference to what is on them.
func _candidates(box: VBoxContainer, g: Dictionary, sel: String) -> void:
	var first := (g["mounts"] as Array)[0] as Dictionary
	var head := HBoxContainer.new()
	head.add_child(_cut("Fits %s" % (g["label"] as String)))
	var take_b := _button("Take off", take_off)
	take_b.name = "TakeOff"
	take_b.disabled = sel == ALL or sel == ""
	take_b.tooltip_text = "Select a fitted part on the left first." if take_b.disabled else "Take one %s off." % Items.title(sel)
	head.add_child(take_b)
	box.add_child(head)
	var counts := _merged(_data["hold"] as Dictionary, _data["storage"] as Dictionary)
	var found := (_data["fitting"] as Callable).call(first["cell"] as Vector3i) as Array
	if found.is_empty():
		box.add_child(_note("Nothing aboard or in storage fits here." if (_data["home"] as bool) else "Nothing aboard fits here."))
		box.add_child(_note(EMPTY))
		return
	for id: String in found:
		var cells := targets(id)
		var card := PanelContainer.new()
		card.name = "Fit_%s" % id.replace(":", "_")
		card.tooltip_text = _tooltip(id)
		var row := HBoxContainer.new()
		card.add_child(row)
		row.add_child(_stripe(id))
		var text := VBoxContainer.new()
		text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		text.add_theme_constant_override("separation", 0)
		row.add_child(text)
		var line := HBoxContainer.new()
		line.add_child(_title(id))
		line.add_child(_label("x%d" % (counts.get(id, 0) as int), 0.0, COL_DIM))
		text.add_child(line)
		var flow := HFlowContainer.new()
		flow.add_theme_constant_override("h_separation", 12)
		if not cells.is_empty():
			var on := cells[0]["item"] as String
			for diff in differences(id, on):
				flow.add_child(_label(diff["text"] as String, 0.0, COL_GOOD if (diff["good"] as bool) else COL_BAD))
		else:
			flow.add_child(_label("Fitted", 0.0, COL_DIM))
		text.add_child(flow)
		var one := _button("Fit", fit.bind(id, 1))
		one.name = "FitOne"
		one.disabled = cells.is_empty()
		row.add_child(one)
		var n := mini(cells.size(), counts.get(id, 0) as int)
		var all := _button("Fit all", fit.bind(id, n))
		all.name = "FitAll"
		all.disabled = n < 2
		all.tooltip_text = "Fit %d at once." % n if n > 1 else ""
		row.add_child(all)
		if not cells.is_empty():
			var cell := cells[0]["cell"] as Vector3i
			card.mouse_entered.connect(func() -> void: _numbers_line((_data["preview"] as Callable).call(cell, id) as Dictionary))
			card.mouse_exited.connect(func() -> void: _numbers_line({}))
		box.add_child(card)


## What changes when `id` replaces `on` ("" = the standard part): [{"text", "good"}], equal numbers left out. Another
## base on the same mount (a mining laser for a gun) has no common numbers: then the lines of the new item.
static func differences(id: String, on: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var base := Items.parse(id).get("base", "") as String
	var against := on if on != "" else Items.make_id(base, 0)
	if (Items.parse(against).get("base", "") as String) != base:
		out.append({"text": "Changes to %s" % Items.base_name(base), "good": false})
		return out
	for row in Items.compare(id, against):
		var better := row["better"] as int
		if better == 0:
			continue
		var a := row["a"] as float
		var b := row["b"] as float
		# Added amounts count from 0, factors on the standard part from 1.
		var added := not (row["text_a"] as String).ends_with("%")
		var text := "%+d" % roundi(a - b) if added else "%+d %%" % roundi((a / b - 1.0) * 100.0)
		out.append({"text": "%s %s" % [text, row["label"]], "good": better > 0})
	return out


## The ship's numbers; with `after` (the numbers with a hovered item) the change in brackets.
func _numbers_line(after: Dictionary) -> void:
	_clear(_top)
	var now := _data["numbers"] as Dictionary
	for key: String in NUMBERS:
		if not now.has(key):
			continue
		var value := now[key] as float
		var change := (after.get(key, value) as float) - value
		if value >= Tuning.UNLIMITED or (is_zero_approx(value) and is_zero_approx(change)):
			continue
		var row := NUMBERS[key] as Array
		var cell := HBoxContainer.new()
		cell.name = "Num_%s" % key
		cell.add_child(_label("%s %s%s" % [row[0], _number(value), row[1]]))
		if absf(change) >= 0.05:
			var good := (change < 0.0) == (row[2] as bool)
			cell.add_child(_label("(%s%s)" % ["+" if change > 0.0 else "-", _number(absf(change))], 0.0, COL_GOOD if good else COL_BAD))
		_top.add_child(cell)


static func _number(v: float) -> String:
	return "%d" % roundi(v) if absf(v) >= 10.0 or is_equal_approx(v, roundf(v)) else "%.1f" % v


## Fits up to `n` of `id` to the selection. At home a piece that lies only in the hold goes to the storage first.
func fit(id: String, n: int) -> void:
	var cells := targets(id)
	var fitted := 0
	var why := ""
	for m: Dictionary in cells.slice(0, n):
		if _data["home"] as bool and source.is_null() and floori(_home.amount(id) + 0.0001) < 1:
			var moved := _call("move_cargo", {"item": id, "units": 1.0, "to": "station"})
			if not moved.ok:
				why = moved.reason
				break
		var c := m["cell"] as Vector3i
		var r := _call("item_fit", {"id": id, "target": "station" if _on_station() else "ship", "cells": [[c.x, c.y, c.z]]})
		if not r.ok:
			why = r.reason
			break
		fitted += 1
	if why != "":
		_done.call(why if fitted == 0 else "Fitted %d x %s. %s" % [fitted, Items.title(id), why], true)
	else:
		_done.call("Fitted %s%s" % ["%d x " % fitted if fitted > 1 else "", Items.title(id)], false)


func take_off() -> void:
	var sel := _selected_item()
	for m: Dictionary in _group()["mounts"] as Array:
		if (m["item"] as String) == sel:
			var c := m["cell"] as Vector3i
			_act("item_take", {"target": "station" if _on_station() else "ship", "cells": [[c.x, c.y, c.z]]}, "Took off %s" % Items.title(sel))
			return


# --- shop ------------------------------------------------------------------------------------------

## Whether `id` is a higher tier than what sits on one of the ship's mounts of its base.
func better_than_fitted(id: String) -> bool:
	var item := Items.parse(id)
	for m: Dictionary in _data["mounts"] as Array:
		var on := m["item"] as String
		var bases := m["base_ids"] as Array
		if bases.is_empty():
			continue
		var base := (Items.parse(on)["base"] if on != "" else bases[0]) as String
		var tier := (Items.parse(on)["tier"] if on != "" else 0) as int
		if base == (item["base"] as String) and (item["tier"] as int) > tier:
			return true
	return false


func _build_shop() -> void:
	var box := _column("shop")
	var shelf := _data["shelf"] as Array
	var credits := _data["credits"] as int
	box.add_child(_label("On the shelf"))
	if shelf.is_empty():
		box.add_child(_note("The shelf is empty this hour."))
		box.add_child(_note(EMPTY))
	for row: Dictionary in shelf:
		var id := row["id"] as String
		var price := row["price"] as int
		var left := row["left"] as int
		var why := row["why"] as String
		if why == "" and left <= 0:
			why = "Sold out"
		if why == "" and price > credits:
			why = "Not enough credits"
		if why == "" and (_data["room"] as float) < float(Items.volume(id)):
			why = "No room in the hold"
		var mark := "fits your ship, better" if better_than_fitted(id) else ""
		var r := _part_row(id, ", ".join(Items.lines(id)), mark)
		r.name = "Shelf_%s" % id.replace(":", "_")
		r.add_child(_right("%d Cr" % price, 80.0))
		r.add_child(_right("%d left" % left, 55.0, COL_DIM))
		var reason := _cut(why, 195.0, COL_BAD)
		reason.name = "Why"
		reason.tooltip_text = why
		r.add_child(reason)
		var buy_b := _button("Buy", buy.bind(id))
		buy_b.name = "Buy"
		buy_b.disabled = why != ""
		buy_b.tooltip_text = why
		r.add_child(buy_b)
		box.add_child(r)
	box.add_child(HSeparator.new())
	_your_parts(box)
	_plan_rows(box)


func _your_parts(box: VBoxContainer) -> void:
	var hold := _data["hold"] as Dictionary
	var price_of := _data["sell_price"] as Callable
	var head := HBoxContainer.new()
	head.add_child(_cut("Your parts"))
	box.add_child(head)
	var rows := 0
	var low := 0
	for id: String in hold:
		var price := price_of.call(id) as int
		if not Items.is_item(id):
			_material_row(box, id, price, hold[id] as int)
			continue
		rows += 1
		if (Items.parse(id)["tier"] as int) <= 1:
			low += price * (hold[id] as int)
		var r := _part_row(id, ", ".join(Items.lines(id)), "")
		r.name = "Own_%s" % id.replace(":", "_")
		r.add_child(_right("%d Cr" % price if price > 0 else "-", 80.0))
		r.add_child(_right("x%d" % (hold[id] as int), 55.0, COL_DIM))
		var sell_b := _button("Sell", sell.bind(id, 1))
		sell_b.name = "Sell"
		sell_b.disabled = price <= 0
		sell_b.tooltip_text = "Not bought here" if price <= 0 else ""
		r.add_child(sell_b)
		box.add_child(r)
	if rows == 0:
		box.add_child(_note("No parts in your hold. " + EMPTY))
		return
	var all := _button("Sell all grey and green (%d Cr)" % low, sell_low)
	all.name = "SellLow"
	all.disabled = low <= 0
	head.add_child(all)


## Pirate tech and relic cores: wanted by the workshop, and by every shop.
func _material_row(box: VBoxContainer, id: String, price: int, have: int) -> void:
	var row := HBoxContainer.new()
	row.name = "Own_%s" % id
	row.add_child(_cut(Economy.item_name(id)))
	row.add_child(_right("%d Cr" % price if price > 0 else "-", 80.0))
	row.add_child(_right("x%d" % have, 55.0, COL_DIM))
	for n: int in [1, mini(have, MAX_PER_COMMAND)]:
		var b := _button("Sell" if n == 1 else "Sell %d" % n, sell.bind(id, n))
		b.disabled = price <= 0
		b.tooltip_text = "Not bought here" if price <= 0 else "The workshop needs it for red and purple parts."
		row.add_child(b)
		if have == 1:
			break
	box.add_child(row)


func _plan_rows(box: VBoxContainer) -> void:
	var plans := _data["plans"] as Array
	if plans.is_empty():
		return
	box.add_child(HSeparator.new())
	box.add_child(_label("Plans (make the part in your workshop as often as you like)"))
	for row: Dictionary in plans:
		var id := row["id"] as String
		var price := row["price"] as int
		var why := row["why"] as String
		if (_data["plans_known"] as Array).has(id):
			why = "You have it"
		elif why == "" and price > (_data["credits"] as int):
			why = "Not enough credits"
		var r := _part_row(id, ", ".join(Items.lines(id)), "")
		r.name = "Plan_%s" % id.replace(":", "_")
		r.add_child(_right("%d Cr" % price, 80.0))
		r.add_child(_cut(why, 195.0, COL_BAD))
		var b := _button("Buy plan", buy_plan.bind(id))
		b.name = "BuyPlan"
		b.disabled = why != ""
		b.tooltip_text = why
		r.add_child(b)
		box.add_child(r)


func buy(id: String) -> void:
	var r := _call("item_buy", {"id": id})
	_report(r, "Bought %s for %d Cr" % [Items.title(id), -(r.data.get("credits", 0) as int)])


func sell(id: String, n: int) -> void:
	var r := _call("item_sell", {"id": id, "units": n})
	_report(r, "Sold %s%s for %d Cr" % ["%d x " % n if n > 1 else "", Items.name_of(id), r.data.get("credits", 0) as int])


## Every grey and green part in the hold the station takes.
func sell_low() -> void:
	var hold := _data["hold"] as Dictionary
	var sold := 0
	var credits := 0
	for id: String in hold.keys():
		if not Items.is_item(id) or (Items.parse(id)["tier"] as int) > 1 or ((_data["sell_price"] as Callable).call(id) as int) <= 0:
			continue
		var left := hold[id] as int
		while left > 0:
			var n := mini(left, MAX_PER_COMMAND)
			var r := _call("item_sell", {"id": id, "units": n})
			if not r.ok:
				_done.call(r.reason, true)
				return
			credits += r.data.get("credits", 0) as int
			sold += n
			left -= n
	_done.call("Sold %d parts for %d Cr" % [sold, credits], false)


func buy_plan(id: String) -> void:
	_act("plan_buy", {"id": id}, "Bought the plan for %s" % Items.title(id))


# --- workshop --------------------------------------------------------------------------------------

## The known types that pass the two filters, in the order the workshop lists them.
func shown_known() -> Array[String]:
	var out: Array[String] = []
	var family := _memory.get("family", "") as String
	var tier := _memory.get("tier", -1) as int
	for id: String in _data["known"] as Array:
		if id == OutpostKit.ID:   # of no family and no tier: shown while nothing is filtered
			if family == "" and tier < 0:
				out.append(id)
			continue
		var item := Items.parse(id)
		if family != "" and not (FAMILIES[family] as Array).has(Items.family_of(item["base"] as String)):
			continue
		if tier >= 0 and (item["tier"] as int) != tier:
			continue
		out.append(id)
	return out


## Sets a filter of the workshop; pressing the active one again clears it.
func filter(kind: String, value: Variant) -> void:
	if _memory.get(kind) == value:
		_memory.erase(kind)
	else:
		_memory[kind] = value
	_memory.erase("Workshop/make")
	_rebuild(data())


func _build_workshop() -> void:
	for f: String in FAMILIES:
		var b := _button(f, filter.bind("family", f))
		b.name = "Family_%s" % f
		b.toggle_mode = true
		b.button_pressed = (_memory.get("family", "") as String) == f
		_top.add_child(b)
	_top.add_child(VSeparator.new())
	for tier in Items.TIERS:
		var b := _button(Items.tier_name(tier), filter.bind("tier", tier))
		b.name = "Tier_%d" % tier
		b.toggle_mode = true
		b.button_pressed = (_memory.get("tier", -1) as int) == tier
		for colour: String in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color", "font_focus_color"]:
			b.add_theme_color_override(colour, Items.tier_color(tier))
		_top.add_child(b)
	_make_rows(_column("make", 1.35))
	var right := _column("queue")
	_queue_rows(right)
	right.add_child(HSeparator.new())
	_scrap_rows(right)


func _make_rows(box: VBoxContainer) -> void:
	var shown := shown_known()
	if shown.is_empty():
		box.add_child(_note("Nothing to make here yet."))
		box.add_child(_note("Grey and green need no plan. For the others buy a plan, find one, or take three of a kind apart."))
		return
	var amount := _data["amount"] as Callable
	for id in shown:
		var row := HBoxContainer.new()
		row.name = "Make_%s" % id.replace(":", "_")
		row.add_child(_stripe(id))
		var text := VBoxContainer.new()
		text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		text.add_theme_constant_override("separation", 0)
		var head := HBoxContainer.new()
		head.add_child(_title(id))
		var secs := (_data["seconds"] as Callable).call(id) as float
		if secs > 0.0:
			head.add_child(_label(_time(secs), 0.0, COL_DIM))
		text.add_child(head)
		var bill := OutpostKit.bill_of(id)
		var flow := HFlowContainer.new()
		flow.add_theme_constant_override("h_separation", 12)
		var enough_five := true
		for item: String in bill:
			var need := bill[item] as float
			var have := amount.call(item) as float
			enough_five = enough_five and have >= need * 5.0 - 0.0001
			if have >= need - 0.0001:
				flow.add_child(_label("%d %s" % [roundi(need), Economy.item_name(item)], 0.0, COL_DIM))
			else:
				flow.add_child(_label("%s %d / %d" % [Economy.item_name(item), floori(have), roundi(need)], 0.0, COL_BAD))
		text.add_child(flow)
		row.add_child(text)
		var why := (_data["problem"] as Callable).call(id) as String
		var one := _button("Make", make.bind(id, 1))
		one.name = "Make"
		one.disabled = why != ""
		one.tooltip_text = why
		row.add_child(one)
		var five := _button("x5", make.bind(id, 5))
		five.name = "Make5"
		five.disabled = why != "" or not enough_five
		five.tooltip_text = why
		row.add_child(five)
		box.add_child(row)


func _queue_rows(box: VBoxContainer) -> void:
	var jobs := _data["jobs"] as Array
	var benches := _data["benches"] as int
	box.add_child(_label("Queue (%d %s)" % [benches, "bench" if benches == 1 else "benches"]))
	if benches == 0:
		box.add_child(_note("Each assembler of your station is a bench."))
	if jobs.is_empty():
		box.add_child(_note("Nothing in the making."))
	for i in jobs.size():
		var id := (jobs[i] as Dictionary)["id"] as String
		var row := VBoxContainer.new()
		row.name = "Job_%d" % i
		row.add_theme_constant_override("separation", 0)
		var head := HBoxContainer.new()
		head.add_child(_stripe(id))
		head.add_child(_title(id))
		var cancel_b := _button("Cancel", cancel.bind(i))
		cancel_b.name = "Cancel"
		cancel_b.tooltip_text = "The goods come back."
		head.add_child(cancel_b)
		row.add_child(head)
		var line := HBoxContainer.new()
		var bar := ProgressBar.new()
		bar.name = "Bar"
		bar.max_value = 1.0
		bar.step = 0.001
		bar.show_percentage = false
		bar.custom_minimum_size = Vector2(0, 8)
		bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		line.add_child(bar)
		var left := _right("", 70.0, COL_DIM)
		left.name = "Left"
		line.add_child(left)
		row.add_child(line)
		box.add_child(row)
		_job_bars.append([bar, left])
		_set_job(i, jobs[i] as Dictionary)


func _set_job(i: int, job: Dictionary) -> void:
	var total := job["total_s"] as float
	var left := job["left_s"] as float
	(_job_bars[i][0] as ProgressBar).value = 1.0 - left / total if total > 0.0 else 0.0
	(_job_bars[i][1] as Label).text = _time(left) if i < (_data["benches"] as int) else "waiting"


static func _time(seconds: float) -> String:
	var s := ceili(seconds)
	if s < 60:
		return "%d s" % s
	if s < 3600:
		return "%d:%02d min" % [floori(s / 60.0), s % 60]
	return "%d:%02d h" % [floori(s / 3600.0), floori(s / 60.0) % 60]


func _scrap_rows(box: VBoxContainer) -> void:
	box.add_child(_label("Parts in storage"))
	var storage := _data["storage"] as Dictionary
	var rows := 0
	for id: String in storage:
		if not Items.is_item(id):
			continue
		rows += 1
		var row := HBoxContainer.new()
		row.name = "Scrap_%s" % id.replace(":", "_")
		row.add_child(_stripe(id))
		row.add_child(_title(id))
		row.add_child(_label("x%d" % (storage[id] as int), 0.0, COL_DIM))
		var b := _button("Take apart", take_apart.bind(id))
		b.name = "TakeApart"
		b.tooltip_text = scrap_text(id)
		row.add_child(b)
		box.add_child(row)
	if rows == 0:
		box.add_child(_note("No parts in storage. " + EMPTY))


## What taking one apart gives: its goods and, for red and purple, the way to the plan.
func scrap_text(id: String) -> String:
	var back := Items.scrap(id)
	var parts := PackedStringArray()
	for item: String in back:
		parts.append("%d %s" % [roundi(back[item] as float), Economy.item_name(item)])
	var out := "Gives back: %s" % (", ".join(parts) if not parts.is_empty() else "nothing")
	if (Items.parse(id)["tier"] as int) >= 3:
		var taken := (_data["taken"] as Callable).call(id) as int
		if (_data["plans_known"] as Array).has(id):
			out += "\nYou have its plan."
		elif taken >= 0:
			out += "\nThis one makes %d of 3 for its plan." % (taken + 1)
		else:
			out += "\nThree of this kind taken apart teach its plan."
	return out


func make(id: String, n: int) -> void:
	_act("item_make", {"id": id, "units": n}, "Making %s%s" % ["%d x " % n if n > 1 else "", Items.name_of(id)])


func cancel(i: int) -> void:
	_act("item_cancel", {"job": i}, "Job cancelled, the goods are back")


func take_apart(id: String) -> void:
	_act("item_scrap", {"id": id}, "Took apart %s" % Items.title(id))


# --- stock -----------------------------------------------------------------------------------------

func _build_stock() -> void:
	var box := _column("stock")
	var at_home := _data["home"] as bool
	var hold := _data["hold"] as Dictionary
	var storage := _data["storage"] as Dictionary
	var keys := _merged(hold, storage).keys()
	keys.sort()
	if keys.is_empty():
		box.add_child(_note("No parts or materials. " + EMPTY))
		return
	var head := HBoxContainer.new()
	var title := _cut("Part or material", 0.0, COL_DIM)
	head.add_child(title)
	var cols: Array = [["Hold", 50.0]]
	if at_home:
		cols.append(["Station", 60.0])
	cols.append_array([["Volume", 60.0], ["Value", 90.0]])
	if at_home:
		cols.append(["", 230.0])
	for c: Array in cols:
		head.add_child(_right(c[0] as String, c[1] as float, COL_DIM))
	box.add_child(head)
	for key: String in keys:
		var row := HBoxContainer.new()
		row.name = "Stock_%s" % key.replace(":", "_")
		var item := Items.is_item(key)
		row.add_child(_stripe(key))
		if item:
			row.add_child(_title(key))
		else:
			row.add_child(_cut(Items.name_of(key)))
		row.add_child(_right("%d" % (hold.get(key, 0) as int), 50.0))
		if at_home:
			row.add_child(_right("%d" % (storage.get(key, 0) as int), 60.0))
		row.add_child(_right("%d" % Items.volume(key), 60.0, COL_DIM))
		row.add_child(_right("%d Cr" % Items.value_cr(key), 90.0, COL_DIM))
		if at_home:
			var buttons := HBoxContainer.new()
			buttons.custom_minimum_size.x = 230.0
			buttons.alignment = BoxContainer.ALIGNMENT_END
			var in_hold := (hold.get(key, 0) as int) > 0
			var stored := (storage.get(key, 0) as int) > 0
			for spec: Array in [["Load", "ship", 1.0, stored], ["all", "ship", 0.0, stored], ["Unload", "station", 1.0, in_hold],
					["all", "station", 0.0, in_hold]]:
				var b := _button(spec[0] as String, move.bind(key, spec[2] as float, spec[1] as String))
				b.name = "%s%s" % ["Load" if spec[1] == "ship" else "Unload", "All" if spec[0] == "all" else ""]
				b.disabled = not (spec[3] as bool)
				buttons.add_child(b)
			row.add_child(buttons)
		box.add_child(row)


## `units` 0 moves all of it.
func move(key: String, units: float, to: String) -> void:
	var r := _call("move_cargo", {"item": key, "units": units, "to": to})
	_report(r, "%s %d %s" % ["Loaded" if to == "ship" else "Unloaded", roundi(r.data.get("units", 0.0) as float), Items.name_of(key)])


# --- acting ----------------------------------------------------------------------------------------

func _call(cmd: String, args: Dictionary) -> CmdResult:
	return _submit.call(cmd, args) as CmdResult


func _act(cmd: String, args: Dictionary, said: String) -> void:
	_report(_call(cmd, args), said)


func _report(r: CmdResult, said: String) -> void:
	_done.call(said if r.ok else r.reason, not r.ok)


# --- widgets ---------------------------------------------------------------------------------------

static func _clear(n: Node) -> void:
	for c in n.get_children():
		n.remove_child(c)
		c.queue_free()


func _label(text: String, width := 0.0, col := Color(1, 1, 1)) -> Label:
	var l := Label.new()
	l.text = text
	if width > 0.0:
		l.custom_minimum_size.x = width
	l.modulate = col
	return l


## A label that is cut instead of widening its column; without a width it takes the free room.
func _cut(text: String, width := 0.0, col := Color(1, 1, 1)) -> Label:
	var l := _label(text, width, col)
	l.clip_text = true
	l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	if width <= 0.0:
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return l


func _right(text: String, width: float, col := Color(1, 1, 1)) -> Label:
	var l := _label(text, width, col)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	return l


func _note(text: String) -> Label:
	var l := _label(text, 0.0, COL_DIM)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return l


func _button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.pressed.connect(cb)
	return b


## The tier colour as a bar; grey for the standard part, nothing for a material.
func _stripe(id: String) -> ColorRect:
	var c := ColorRect.new()
	c.custom_minimum_size = Vector2(4, 0)
	var item := Items.parse(id)
	if not item.is_empty():
		c.color = Items.tier_color(item["tier"] as int)
	else:
		c.color = Items.tier_color(0) if id == "" else Color(0, 0, 0, 0)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c


static func _pip_text(id: String) -> String:
	var n := Items.pips(Items.parse(id).get("tier", 0) as int)
	return "" if n == 0 else " " + "•".repeat(n)


## "standard", "Green long"
static func _short(id: String) -> String:
	var item := Items.parse(id)
	if item.is_empty() or (item["tier"] as int) == 0:
		return "standard"
	return "%s %s" % [Items.tier_name(item["tier"] as int), item["variant"]]


## Pips and title in the tier colour, cut to the room there is, with the whole story in the tooltip.
func _title(id: String) -> Label:
	if not Items.is_item(id):   # the outpost kit
		return _cut(Items.name_of(id))
	var tier := Items.parse(id)["tier"] as int
	var l := _cut((_pip_text(id) + " " + Items.title(id)).strip_edges(), 0.0, Items.tier_color(tier).lightened(0.25))
	l.mouse_filter = Control.MOUSE_FILTER_PASS
	l.tooltip_text = _tooltip(id)
	return l


static func _tooltip(id: String) -> String:
	var item := Items.parse(id)
	var out: Array[String] = [Items.title(id), Items.tier_label(item["tier"] as int)]
	out.append_array(Items.lines(id))
	out.append_array(Items.sources(id))
	return "\n".join(out)


## Stripe, title over a short line of what it does, and `mark` beside the title.
func _part_row(id: String, what: String, mark: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_child(_stripe(id))
	var text := VBoxContainer.new()
	text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text.add_theme_constant_override("separation", 0)
	var head := HBoxContainer.new()
	head.add_child(_title(id))
	if mark != "":
		var m := _label(mark, 0.0, COL_GOOD)
		m.name = "Mark"
		m.add_theme_font_size_override("font_size", 13)
		head.add_child(m)
	text.add_child(head)
	var line := _cut(what, 0.0, COL_DIM)
	line.add_theme_font_size_override("font_size", 13)
	line.mouse_filter = Control.MOUSE_FILTER_PASS
	line.tooltip_text = what
	text.add_child(line)
	row.add_child(text)
	return row
