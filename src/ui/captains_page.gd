class_name CaptainsPage
extends HBoxContainer
## The page "Captains" of the Ships tab (docs/plan-sandbox-4-captains.md, lane C4): his captains with what they do, the order of
## the chosen one with what it brings, and who is for hire at this station. Everything it shows comes from `data()`, one plain
## dictionary; acting goes through `submit` with the commands of `CrewCommands`. The lists are only rebuilt when something but a
## running text changed. A great work is a place too: a haul or a supply run to it takes what its running stage lacks. A view
## with "order_to" (the id of a work) starts every order as a haul from home to it. English only.

const COL_RED := Color(1.0, 0.4, 0.35)
const SKILL_WORDS: Array[String] = ["steady", "good", "excellent"]
const KIND_TITLES := {Captains.TRADE: "Trade", Captains.HAUL: "Haul", Captains.SUPPLY: "Supply", Captains.SURPLUS: "Sell surplus",
	Captains.MINE: "Mine", Captains.GUARD: "Guard", Captains.ESCORT: "Escort"}
const NO_CAPTAIN := "You have no captain. Outposts have people for hire."
const KNOWS := "You know the prices of %d stations. Every station you visit gives your captains more to choose from."
const NEEDS_SHIP := "Captains fly a ship of yours. You have no second ship."
const NO_PAY := "Costs the wage, brings no money."
const HAULS_NEEDS := "Takes what the running stage lacks."
const BUYS_NEEDS := "Buys what the running stage lacks and brings it."
const LIST_W := 340.0
const ORDER_W := 440.0
const LOG_SHOWN := 8
const PURSE_STEP := 1000
const PURSE_MAX := 100000000
## What `update_rows` writes into the controls that are there: everything else rebuilds the columns.
const VOLATILE: Array[String] = ["doing", "credits", "stored", "quote"]
## How long the known stations and the nearest outpost hold: reading them is not for each second.
const CACHE_MS := 10000

## Stands in for `data` when set (tests, pictures): (page) -> Dictionary.
static var fake := Callable()

var _main: Main
var _state: GameState
var _station_id := ""
var _entry := {}
var _submit := Callable()
var _done := Callable()
## Kept by the menu over a refresh: which captain is chosen, the order being written, scroll positions.
var _view := {}

var _list: VBoxContainer
var _mid: VBoxContainer
var _order: VBoxContainer
var _scrolls: Array[ScrollContainer] = []
var _restore_frames := 0
var _shape_shown := ""
## (data) -> void, one per control that changes without a rebuild.
var _live: Array[Callable] = []


static func build(into: Control, main: Main, state: GameState, station_id: String, entry: Dictionary, submit: Callable, done: Callable,
		view: Dictionary) -> CaptainsPage:
	var p := CaptainsPage.new()
	p._main = main
	p._state = state
	p._station_id = station_id
	p._entry = entry
	p._submit = submit
	p._done = done
	p._view = view
	into.add_child(p)
	p.fill()
	return p


func fill() -> void:
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 16)
	_view.merge({"sel": 0, "confirm": 0, "drafts": {}, "scroll": {}, "cache": {}})
	_list = _column("list", LIST_W)
	_mid = _column("captain", 0.0)
	_order = _column("order", ORDER_W)
	_render(data())
	_restore_frames = 2


## Once a second, from the tab.
func update_rows() -> void:
	var d := data()
	if _shape(d) != _shape_shown and not _busy():
		_render(d)
		return
	for f in _live:
		f.call(d)


func _process(_delta: float) -> void:
	if _restore_frames <= 0:
		return
	# A scroll position holds only once the rows have their size.
	_restore_frames -= 1
	if _restore_frames > 0:
		return
	var kept := _view["scroll"] as Dictionary
	for sc in _scrolls:
		var key := sc.get_meta("key") as String
		sc.scroll_vertical = kept.get(key, 0) as int
		sc.get_v_scroll_bar().value_changed.connect(func(v: float) -> void: kept[key] = roundi(v))


# --- data ----------------------------------------------------------------------------------------

## Everything the page shows, as plain values:
## {"credits",
##  "captains": [{"id", "name", "licence", "skill", "wage", "ship", "ship_name", "doing", "waiting", "purse", "order",
##      "log": [texts, newest first], "home" (nothing to call back)}],
##  "hire_here", "hire": rows of `Captains.for_hire`,
##  "ships": [{"id", "name", "kind", "why"}]   (for the chosen captain),
##  "quote": `Captains.quote` of the order being written,
##  "goods": [{"item", "name", "stored"}], "stations": [{"id", "title"}], "systems": [{"id", "name", "gates", "ores": [items]}],
##  "places": [{"id", "title", "stored": {item: units}}] (home and the outposts), "works" and "sites": [{"id", "title"}] (great works and building sites not yet finished),
##  "nearest": {"title", "gates"} or {}, "no_ship"}
func data() -> Dictionary:
	if fake.is_valid():
		return fake.call(self) as Dictionary
	var d := {"credits": _state.credits, "captains": [], "hire_here": false, "hire": [], "ships": [], "quote": {}, "goods": [],
		"stations": [], "systems": [], "places": [], "works": [], "nearest": {}, "no_ship": Hangar.all(_state).is_empty()}
	var rows := d["captains"] as Array
	for c in _state.captains:
		rows.append(_captain_row(c))
	if not _entry.is_empty():
		d["hire"] = Captains.for_hire(_state, _entry)
		d["hire_here"] = Captains.hires_here(_entry) or not (d["hire"] as Array).is_empty()
	if rows.is_empty():
		if not d["hire_here"] as bool:
			d["nearest"] = _cached("nearest", _nearest_outpost)
		return d
	var chosen := _chosen(rows)
	var captain := Captains.find(_state, chosen["id"] as int)
	d["ships"] = _ship_choices(captain)
	var home: Station = _main.station if _main != null else null
	for item in Economy.ITEMS:
		(d["goods"] as Array).append({"item": item, "name": Economy.item_name(item),
			"stored": floori(home.amount(item)) if home != null else 0})
	d["places"] = _places()
	d["works"] = _works()
	d["sites"] = _sites()
	d["stations"] = _cached("stations", _known_stations)
	d["systems"] = _cached("systems", _ore_systems)
	d["quote"] = Captains.quote(_state, chosen["id"] as int, order_of(draft(chosen, d)))
	return d


## Home and the outposts, with what each holds.
func _places() -> Array:
	var ids: Array[String] = [CaptainRuns.HOME]
	for e in Outposts.all(_state):
		ids.append(e["id"] as String)
	var out: Array = []
	for sid in ids:
		var st: Station = _main.own_station(sid) if _main != null else null
		var stored := {}
		if st != null:
			for item in Economy.ITEMS:
				if st.amount(item) >= 1.0:
					stored[item] = floori(st.amount(item))
		var title := "Home" if sid == CaptainRuns.HOME else Outposts.entry(_state, sid)["name"] as String
		out.append({"id": sid, "title": title, "stored": stored})
	return out


## The great works that still take goods.
func _works() -> Array:
	var out: Array = []
	for w in GreatWorks.all(_state):
		if (w["stage"] as int) < GreatWorks.STAGES:
			var info := _state.galaxy.get_system(w["system"] as int)
			out.append({"id": w["id"], "title": "%s, %s" % [GreatWorks.title(w), info.name]})
	return out


## The building sites of the factions, as places like the great works.
func _sites() -> Array:
	var out: Array = []
	for site in FactionSites.list(_state):
		var info := _state.galaxy.get_system(site["system"] as int)
		out.append({"id": FactionSites.PLACE + (site["id"] as String), "title": "%s, %s" % [FactionSites.title(site), info.name]})
	return out


func _captain_row(c: Dictionary) -> Dictionary:
	var id := c["id"] as int
	var e := Hangar.find(_state, c["ship"] as int)
	var now := doing(_state, c)
	var log_shown: Array = []
	var lines := c.get("log", []) as Array
	for i in range(lines.size() - 1, maxi(lines.size() - LOG_SHOWN, 0) - 1, -1):
		log_shown.append((lines[i] as Dictionary).get("text", ""))
	return {"id": id, "name": c["name"], "licence": c["licence"], "skill": c["skill"], "wage": _state.price(Captains.wage(c, _state)),
		"ship": c["ship"], "ship_name": e.get("name", "No ship"), "doing": now["text"], "waiting": now["waiting"],
		"purse": c.get("purse", 0), "order": (c.get("order", {}) as Dictionary).duplicate(true), "log": log_shown,
		"home": is_home(c)}


## True when there is nothing to call back: no order, no way to fly, and he is at home.
static func is_home(c: Dictionary) -> bool:
	return (c.get("order", {}) as Dictionary).is_empty() and (c.get("leg", {}) as Dictionary).is_empty() \
			and (c.get("at", "") as String) == "home"


## What captain `c` does, in one short line: {"text", "waiting": he cannot go on}.
static func doing(state: GameState, c: Dictionary) -> Dictionary:
	var wait := c.get("wait", "") as String
	if wait != "":
		return {"text": wait, "waiting": true}
	var order := c.get("order", {}) as Dictionary
	var leg := c.get("leg", {}) as Dictionary
	var text := ""
	if not leg.is_empty():
		var route := leg.get("route", []) as Array
		var hop := leg.get("hop", 0) as int
		var from := _short_place(state, leg.get("from", "") as String)
		var to := _short_place(state, leg.get("to", "") as String)
		if to == "" and not route.is_empty():
			to = state.galaxy.get_system(route[route.size() - 1] as int).name
		text = "%s to %s" % [from, to] if from != "" else "To %s" % to
		if order.is_empty():
			text = "Coming back, %s" % text
		var cargo := _carried(state, c)
		if not cargo.is_empty():
			var what := cargo.get("what", "") as String   # a load for a work may be several goods
			text += ", %d %s" % [roundi(cargo["units"] as float), what if what != "" else Captains.haul_title(cargo["item"] as String)]
		# The time of this hop stands for each that is still to come.
		var enter := leg.get("enter", 0.0) as float
		var leave := leg.get("leave", 0.0) as float
		var left := maxf(leave - state.world_time, 0.0) + maxi(route.size() - 1 - hop, 0) * maxf(leave - enter, 0.0)
		text += ", %d min" % maxi(ceili(left / 60.0), 1)
		return {"text": text, "waiting": false}
	var at := c.get("at", "") as String
	var here := "home" if at == "home" else "at %s" % _short_place(state, at) if at != "" else "in the dock"
	if (c.get("ship", 0) as int) == 0:
		text = "No ship, %s" % here
	elif order.is_empty():
		text = "No order, %s" % here
	else:
		match order.get("kind", "") as String:
			Captains.GUARD:
				text = "Guards the home station"
			Captains.ESCORT:
				text = "Flies with you"
			_:
				text = "In the dock %s" % here if here != "in the dock" else "In the dock"
	return {"text": text, "waiting": false}


## {"item", "units"} of what he has aboard on the way, {} for nothing.
static func _carried(state: GameState, c: Dictionary) -> Dictionary:
	var leg := c.get("leg", {}) as Dictionary
	var route := leg.get("route", []) as Array
	var hop := leg.get("hop", 0) as int
	if hop < 0 or hop >= route.size():
		return {}
	for row in Captains.in_system(state, route[hop] as int):
		if (row["captain"] as int) == (c["id"] as int):
			var carries := row.get("carries", {}) as Dictionary
			var run := c.get("run", {}) as Dictionary
			if run.get("kind", "") == Captains.HAUL and not carries.is_empty():  # a group counts as one load
				return {"item": run["item"], "what": run.get("what", ""), "units": run.get("sold", 0.0)}
			return carries
	return {}


## "Home", the name of an outpost or a work, or the name of the system the station lies in, "" for none.
static func _short_place(state: GameState, station_id: String) -> String:
	if station_id == "home":
		return "Home"
	if CaptainRuns.is_work(station_id):
		return CaptainRuns.place(state, station_id)
	if Outposts.is_id(station_id):
		var own := Outposts.entry(state, station_id)
		if not own.is_empty():
			return own["name"] as String
	var info := state.galaxy.get_system(Trade.system_of(station_id))
	return info.name if info != null else ""


## The ships of the list, each with why the captain may not take it.
func _ship_choices(c: Dictionary) -> Array:
	var out: Array = []
	for e in Hangar.all(_state):
		var id := e["id"] as int
		var sheet := e.get("sheet", {}) as Dictionary
		var other := Captains.of_ship(_state, id)
		var needs := Captains.licence_for(sheet.get("class", "") as String)
		var why := ""
		if not other.is_empty() and (other["id"] as int) != (c["id"] as int):
			why = "%s has it." % other["name"]
		elif e["state"] == Hangar.LOST:
			why = "Lost, rebuild it first."
		elif e["state"] == Hangar.TRANSIT:
			why = "Still on its way."
		elif needs > (c["licence"] as int):
			why = "No licence for %s." % Captains.LICENCE_NAMES[needs].to_lower()
		out.append({"id": id, "name": e.get("name", "Ship"), "kind": ShipsTab._kind_line(sheet), "why": why})
	return out


func _known_stations() -> Array:
	var out: Array = []
	for s in PriceBook.stations(EconView.of(_main) if _main != null else EconView.new(_state), Bases.LOCAL_OWNER):
		out.append({"id": s["id"], "title": s["title"]})
	return out


## Known systems with rocks, nearest to home first.
func _ore_systems() -> Array:
	var out: Array = []
	var gates := PriceBook.reach(_state, _state.galaxy.home_id)
	for id in GalaxyMap.known_systems(_state):
		if not gates.has(id):
			continue
		var info := _state.galaxy.get_system(id)
		var ores: Array = []
		for block: int in SystemContent.ores_for_ring(info.ring):
			ores.append(Economy.ORE_ITEM[block])
		out.append({"id": id, "name": info.name, "gates": gates[id], "ores": ores})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if (a["gates"] as int) != (b["gates"] as int):
			return (a["gates"] as int) < (b["gates"] as int)
		return (a["id"] as int) < (b["id"] as int))
	return out


## The nearest known outpost with people for hire: {"title", "gates"}, {} for none.
func _nearest_outpost() -> Dictionary:
	var best := {}
	var gates := PriceBook.reach(_state, _state.current_system)
	for id in GalaxyMap.known_systems(_state):
		if not gates.has(id) or (not best.is_empty() and (gates[id] as int) >= (best["gates"] as int)):
			continue
		for e: Dictionary in SystemContent.describe(_state.galaxy.get_system(id), _state.galaxy).stations:
			if Captains.hires_here(e) and Trade.refusal(_state, e) == "":
				best = {"title": Trade.station_title(_state, e), "gates": gates[id]}
				break
	return best


func _cached(key: String, make: Callable) -> Variant:
	var cache := _view["cache"] as Dictionary
	var hit := cache.get(key, []) as Array
	if not hit.is_empty() and Time.get_ticks_msec() - (hit[0] as int) < CACHE_MS:
		return hit[1]
	var value: Variant = make.call()
	cache[key] = [Time.get_ticks_msec(), value]
	return value


# --- the order being written ---------------------------------------------------------------------

## The chosen row of `rows`; the first one when the choice is gone.
func _chosen(rows: Array) -> Dictionary:
	for r: Dictionary in rows:
		if r["id"] == _view["sel"]:
			return r
	# Sent here for a work: one with nothing to do comes first.
	if _view.get("order_to", "") != "":
		for r: Dictionary in rows:
			if (r.get("order", {}) as Dictionary).is_empty():
				_view["sel"] = r["id"]
				return r
	_view["sel"] = (rows[0] as Dictionary)["id"]
	return rows[0] as Dictionary


## The fields of the order being written for captain row `c`, started from the order he has.
func draft(c: Dictionary, d: Dictionary) -> Dictionary:
	var drafts := _view["drafts"] as Dictionary
	var id := c["id"] as int
	if not drafts.has(id):
		var order := c.get("order", {}) as Dictionary
		var f := {"kind": Captains.TRADE, "fixed": order.get("kind") == Captains.TRADE and order.has("item"), "gates": 4,
			"item": Economy.STEEL, "from": "", "to": "", "until": 200.0, "above": 200.0, "system": -1, "place": CaptainRuns.HOME,
			"haul_from": "", "haul_to": CaptainRuns.HOME, "keep": 0.0}
		f.merge(order, true)
		# The places of a haul are not the stations of a trade route: each has its own field.
		if order.get("kind") == Captains.HAUL:
			f.merge({"haul_from": order["from"], "haul_to": order["to"], "keep": order["above"], "from": "", "to": "", "above": 200.0}, true)
		var work := _view.get("order_to", "") as String
		if work != "":
			f.merge({"kind": Captains.HAUL, "haul_from": CaptainRuns.HOME, "haul_to": work, "keep": 0.0}, true)
		drafts[id] = f
	var out := drafts[id] as Dictionary
	_complete(out, d)
	return out


## What takes goods and has no dock: the great works and the building sites.
static func _targets(d: Dictionary) -> Array:
	return (d.get("works", []) as Array) + (d.get("sites", []) as Array)


## Gives every list of the order a choice that is on it.
func _complete(f: Dictionary, d: Dictionary) -> void:
	var stations := d.get("stations", []) as Array
	for i in 2:
		var key: String = ["from", "to"][i]
		if ShipsTab._find(stations, "id", f[key]).is_empty() and not stations.is_empty():
			f[key] = (stations[mini(i, stations.size() - 1)] as Dictionary)["id"]
	var places := d.get("places", []) as Array
	var works := _targets(d)
	# A work is a place to bring to, never one to take from.
	if ShipsTab._find(places + works if f["kind"] == Captains.SUPPLY else places, "id", f["place"]).is_empty():
		f["place"] = CaptainRuns.HOME
	for key: String in ["haul_from", "haul_to"]:
		var list: Array = places + works if key == "haul_to" else places
		if ShipsTab._find(list, "id", f[key]).is_empty() and not places.is_empty():
			# From an outpost to home is what a haul is mostly for.
			f[key] = (places[mini(1, places.size() - 1) if key == "haul_from" else 0] as Dictionary)["id"]
	# Without an outpost a haul can only go to a work.
	if places.size() == 1 and f["haul_to"] == f["haul_from"] and not works.is_empty():
		f["haul_to"] = (works[0] as Dictionary)["id"]
	if (f["kind"] != Captains.HAUL and (f["item"] == Captains.ALL_ORES or f["item"] == Captains.ALL_METALS)) or f["item"] == Captains.NEEDS:
		f["item"] = Economy.STEEL
	if f["kind"] == Captains.MINE:
		if not Economy.ORE_BLOCK.has(f["item"]):
			f["item"] = Economy.IRON_ORE
		var with_ore := _systems_with(d, f["item"] as String)
		if ShipsTab._find(with_ore, "id", f["system"]).is_empty() and not with_ore.is_empty():
			f["system"] = (with_ore[0] as Dictionary)["id"]


static func _systems_with(d: Dictionary, ore: String) -> Array:
	return (d.get("systems", []) as Array).filter(func(s: Dictionary) -> bool: return (s["ores"] as Array).has(ore))


## The order as `Captains` takes it: only the fields its kind needs.
static func order_of(f: Dictionary) -> Dictionary:
	var kind := f["kind"] as String
	var keys: Array = []
	match kind:
		Captains.TRADE:
			keys = ["item", "from", "to"] if (f["fixed"] as bool) else ["gates"]
		Captains.HAUL:
			var to := f.get("haul_to", "") as String
			return {"kind": kind, "item": Captains.NEEDS if CaptainRuns.is_work(to) else f["item"] as String,
				"from": f.get("haul_from", ""), "to": to, "above": f.get("keep", 0.0)}
		Captains.SUPPLY:
			var work := f.get("place", CaptainRuns.HOME) as String
			if CaptainRuns.is_work(work):
				return {"kind": kind, "item": Captains.NEEDS, "place": work}
			keys = ["item", "until"]
		Captains.SURPLUS:
			keys = ["item", "above"]
		Captains.MINE:
			keys = ["item", "system"]
	var out := {"kind": kind}
	for k: String in keys:
		out[k] = f[k]
	if kind != Captains.TRADE and f.get("place", CaptainRuns.HOME) != CaptainRuns.HOME:
		out["place"] = f["place"]
	return out


# --- drawing -------------------------------------------------------------------------------------

## `d` without what changes on its own, as one string.
static func _shape(v: Variant) -> String:
	if v is Dictionary:
		var out := "{"
		for k: Variant in v as Dictionary:
			if not VOLATILE.has(str(k)):
				out += "%s:%s," % [k, _shape((v as Dictionary)[k])]
		return out + "}"
	if v is Array:
		var out := "["
		for e: Variant in v as Array:
			out += _shape(e) + ","
		return out + "]"
	return str(v)


## A list that is open or a field being typed in: a rebuild would take it away.
func _busy() -> bool:
	for b in find_children("*", "OptionButton", true, false):
		if (b as OptionButton).get_popup().visible:
			return true
	var focus := get_viewport().gui_get_focus_owner() if is_inside_tree() else null
	return focus is LineEdit and is_ancestor_of(focus)


func _column(key: String, width: float) -> VBoxContainer:
	var sc := ScrollContainer.new()
	sc.set_meta("key", key)
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	if width > 0.0:
		sc.custom_minimum_size.x = width
	else:
		sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(sc)
	var box := VBoxContainer.new()
	box.name = key.capitalize()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc.add_child(box)
	_scrolls.append(sc)
	return box


func _render(d: Dictionary) -> void:
	var rows := d["captains"] as Array
	var chosen := {} if rows.is_empty() else _chosen(rows)
	_shape_shown = _shape(d)
	_live.clear()
	for box: VBoxContainer in [_list, _mid, _order]:
		ShipsTab._clear(box)
	_render_list(d, chosen)
	if chosen.is_empty():
		return
	_render_captain(d, chosen)
	_render_order(d, chosen)


func _render_list(d: Dictionary, chosen: Dictionary) -> void:
	var rows := d["captains"] as Array
	if rows.is_empty():
		_list.add_child(_wrapped(NO_CAPTAIN, ShipsTab.COL_DIM))
		var near := d.get("nearest", {}) as Dictionary
		if not near.is_empty():
			var gates := near["gates"] as int
			_list.add_child(_wrapped("Nearest: %s, %s." % [near["title"],
					"in this system" if gates == 0 else "%d gate%s" % [gates, "" if gates == 1 else "s"]], ShipsTab.COL_DIM))
		if d.get("no_ship", false) as bool:
			_list.add_child(_wrapped(NEEDS_SHIP, ShipsTab.COL_BAD))
	else:
		_list.add_child(_label("Your captains", ShipsTab.COL_DIM))
	for r: Dictionary in rows:
		var id := r["id"] as int
		var text := func(cur: Dictionary) -> String:
			return "%s\n%s, %s\n%s" % [cur["name"], Captains.LICENCE_NAMES[cur["licence"] as int], cur["ship_name"], cur["doing"]]
		var b := _button("Captain_%d" % id, text.call(r) as String, _on_select.bind(id))
		b.toggle_mode = true
		b.button_pressed = id == (chosen["id"] as int)
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART   # what he waits for is said in full
		if r["waiting"] as bool:
			for which: String in ["font_color", "font_pressed_color", "font_hover_color", "font_hover_pressed_color", "font_focus_color"]:
				b.add_theme_color_override(which, ShipsTab.COL_BAD)
		_list.add_child(b)
		_live.append(func(now: Dictionary) -> void:
			var cur := ShipsTab._find(now["captains"] as Array, "id", id)
			if not cur.is_empty():
				b.text = text.call(cur) as String)
	if d.get("hire_here", false) as bool:
		_render_hire(d)


func _render_hire(d: Dictionary) -> void:
	_list.add_child(HSeparator.new())
	_list.add_child(_label("For hire here", ShipsTab.COL_DIM))
	var hire := d["hire"] as Array
	if hire.is_empty():
		_list.add_child(_wrapped("Nobody is looking for work right now.", ShipsTab.COL_DIM))
	for i in hire.size():
		var h := hire[i] as Dictionary
		var needs := h["rep"] as int
		_list.add_child(_label(h["name"] as String))
		_list.add_child(_wrapped("%s\n%s, %s%s" % [Captains.LICENCE_NAMES[h["licence"] as int],
				SKILL_WORDS[(h["skill"] as int) - 1], pay_text(h["wage"] as int), ", standing %d" % needs if needs > 0 else ""], ShipsTab.COL_DIM))
		var b := _button("Hire_%d" % i, "Hire (%d Cr)" % (h["wage"] as int),
				_act.bind("hire_captain", {"key": h["key"]}, "%s works for you now." % h["name"]))
		_action(_list, b, h["why"] as String)


static func pay_text(wage: int) -> String:
	return "%d Cr an hour and a tenth of the profit" % wage if wage > 0 else "works without pay"


func _render_captain(d: Dictionary, c: Dictionary) -> void:
	var id := c["id"] as int
	var head := _label(c["name"] as String)
	head.add_theme_font_size_override("font_size", 22)
	head.clip_text = true
	head.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_mid.add_child(head)
	_mid.add_child(_wrapped("%s, %s, %s" % [Captains.LICENCE_NAMES[c["licence"] as int], SKILL_WORDS[(c["skill"] as int) - 1],
			pay_text(c["wage"] as int)], ShipsTab.COL_DIM))
	var now_line := _wrapped(c["doing"] as String, ShipsTab.COL_BAD if (c["waiting"] as bool) else Color(1, 1, 1))
	now_line.name = "Doing"
	_mid.add_child(now_line)
	_live.append(func(now: Dictionary) -> void:
		var cur := ShipsTab._find(now["captains"] as Array, "id", id)
		if not cur.is_empty():
			now_line.text = cur["doing"] as String)

	_mid.add_child(HSeparator.new())
	_mid.add_child(_label("Ship", ShipsTab.COL_DIM))
	var ships := d.get("ships", []) as Array
	if ships.is_empty():
		_mid.add_child(_wrapped(NEEDS_SHIP, ShipsTab.COL_BAD))
	else:
		var mine := c["ship"] as int
		var choices: Array = [{"id": 0, "name": "No ship", "kind": "", "why": ""}]
		choices.append_array(ships)
		for s: Dictionary in choices:
			var sid := s["id"] as int
			var said := "%s takes %s." % [c["name"], s["name"]] if sid > 0 else "%s has no ship now." % c["name"]
			var kind := s["kind"] as String
			var b := _button("Ship_%d" % sid, "%s%s" % [s["name"], "" if kind == "" else " (%s)" % kind],
					_act.bind("captain_ship", {"captain": id, "ship": sid}, said))
			b.toggle_mode = true
			b.button_pressed = sid == mine
			b.disabled = s["why"] != ""
			b.alignment = HORIZONTAL_ALIGNMENT_LEFT
			b.clip_text = true
			b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			# The one he has is not given a second time.
			if sid == mine:
				b.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_mid.add_child(b)
			if s["why"] != "":
				var why := _wrapped(s["why"] as String, ShipsTab.COL_BAD)
				why.name = "Why_Ship_%d" % sid
				_mid.add_child(why)

	_mid.add_child(HSeparator.new())
	_mid.add_child(_wrapped("May spend of your credits", ShipsTab.COL_DIM))
	var purse := c["purse"] as int
	var row := HBoxContainer.new()
	_mid.add_child(row)
	row.add_child(_button("PurseLess", "-%d" % PURSE_STEP, _set_purse.bind(id, purse - PURSE_STEP)))
	var edit := LineEdit.new()
	edit.name = "Purse"
	edit.text = str(purse)
	edit.max_length = 9
	edit.custom_minimum_size.x = 110.0
	# Enter leaves the field, and leaving it is what sends the number: once, however it was left.
	edit.text_submitted.connect(func(text: String) -> void:
		if edit.has_focus():
			edit.release_focus()
		else:
			_type_purse(id, edit, text))
	edit.focus_exited.connect(func() -> void:
		if edit.is_inside_tree() and not edit.is_queued_for_deletion() and edit.text != str(purse):
			_type_purse(id, edit, edit.text))
	row.add_child(edit)
	row.add_child(_button("PurseMore", "+%d" % PURSE_STEP, _set_purse.bind(id, purse + PURSE_STEP)))

	_mid.add_child(HSeparator.new())
	var back := _button("Recall", "Call back", _act.bind("captain_recall", {"captain": id}, "%s is called back." % c["name"]))
	_action(_mid, back, "Already home." if (c["home"] as bool) else "")
	if (_view["confirm"] as int) == id:
		var ask := HBoxContainer.new()
		ask.add_child(_button("DismissConfirm", "Really let go",
				_act.bind("dismiss_captain", {"captain": id}, "%s has left." % c["name"])))
		ask.add_child(_button("DismissKeep", "Keep", _set_confirm.bind(0)))
		_mid.add_child(ask)
	else:
		_action(_mid, _button("Dismiss", "Let go", _set_confirm.bind(id)), "")

	_mid.add_child(HSeparator.new())
	_mid.add_child(_label("Last reports", ShipsTab.COL_DIM))
	var lines := c["log"] as Array
	if lines.is_empty():
		_mid.add_child(_label("None yet.", ShipsTab.COL_DIM))
	for line: String in lines:
		_mid.add_child(_wrapped(line, Color(1, 1, 1)))


func _render_order(d: Dictionary, c: Dictionary) -> void:
	var f := draft(c, d)
	var kind := f["kind"] as String
	_order.add_child(_label("Order", ShipsTab.COL_DIM))
	var grid := GridContainer.new()
	grid.columns = 4
	_order.add_child(grid)
	for k in Captains.KINDS:
		var b := _choice("Kind_%s" % k, KIND_TITLES[k] as String, kind == k, _set_field.bind("kind", k))
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.add_child(b)
	var away: bool = f.get("place", CaptainRuns.HOME) != CaptainRuns.HOME
	match kind:
		Captains.TRADE:
			_trade_fields(d, f)
		Captains.HAUL:
			_haul_fields(d, f)
		Captains.SUPPLY:
			_place_pick(d, "Deliver to", f, _targets(d))
			if CaptainRuns.is_work(f["place"] as String):
				_order.add_child(_wrapped(BUYS_NEEDS, Color(1, 1, 1)))
			else:
				_goods_fields(d, f, "until", "Bring it there until the storage holds" if away else "Bring it home until the storage holds")
		Captains.SURPLUS:
			_place_pick(d, "Take from", f)
			_goods_fields(d, f, "above", "Sell what the storage holds above")
		Captains.MINE:
			_place_pick(d, "Deliver to", f)
			_mine_fields(d, f)
		Captains.GUARD:
			_order.add_child(_wrapped("Stays at the home station and fights in raids.", Color(1, 1, 1)))
		Captains.ESCORT:
			_order.add_child(_wrapped("Flies with you and fights what you fight.", Color(1, 1, 1)))

	_order.add_child(HSeparator.new())
	var box := VBoxContainer.new()
	box.name = "Quote"
	_order.add_child(box)
	_render_quote(box, d, c)
	_live.append(func(now: Dictionary) -> void: _render_quote(box, now, c))


func _trade_fields(d: Dictionary, f: Dictionary) -> void:
	var fixed := f["fixed"] as bool
	var mode := HBoxContainer.new()
	mode.add_child(_choice("Best", "Best run", not fixed, _set_field.bind("fixed", false)))
	mode.add_child(_choice("Fixed", "Fixed route", fixed, _set_field.bind("fixed", true)))
	_order.add_child(mode)
	if not fixed:
		var row := HBoxContainer.new()
		row.add_child(_label("Within", ShipsTab.COL_DIM))
		for n in range(1, 5):
			row.add_child(_choice("Gates_%d" % n, str(n), (f["gates"] as int) == n, _set_field.bind("gates", n)))
		row.add_child(_label("gates of home", ShipsTab.COL_DIM))
		_order.add_child(row)
		_order.add_child(_wrapped(KNOWS % (d["stations"] as Array).size(), ShipsTab.COL_DIM))
		return
	var stations := d["stations"] as Array
	if stations.is_empty():
		_order.add_child(_wrapped("You know no station with prices yet.", ShipsTab.COL_BAD))
		return
	_pick("Good", "item", d["goods"] as Array, "item", "name", f)
	_pick("From", "from", stations, "id", "title", f)
	_pick("To", "to", stations, "id", "title", f)


func _goods_fields(d: Dictionary, f: Dictionary, key: String, words: String) -> void:
	_pick("Good", "item", d["goods"] as Array, "item", "name", f)
	var item := f["item"] as String
	var sid := f.get("place", CaptainRuns.HOME) as String
	var stored := _label("", ShipsTab.COL_DIM)
	stored.name = "Stored"
	var say := func(now: Dictionary) -> void:
		var g := ShipsTab._find(now["goods"] as Array, "item", item)
		var units := g.get("stored", 0) as int
		if sid != CaptainRuns.HOME:
			units = (ShipsTab._find(now.get("places", []) as Array, "id", sid).get("stored", {}) as Dictionary).get(item, 0) as int
		stored.text = "%d in the storage now" % units
	say.call(d)
	_live.append(say)
	_order.add_child(stored)
	_order.add_child(_wrapped(words, ShipsTab.COL_DIM))
	_amount(f, key)


## The field "Amount" for `f[key]`: the quote follows while he types.
func _amount(f: Dictionary, key: String) -> void:
	var edit := LineEdit.new()
	edit.name = "Amount"
	edit.text = str(roundi(f[key] as float))
	edit.max_length = 6
	edit.custom_minimum_size.x = 110.0
	edit.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	edit.text_changed.connect(func(text: String) -> void:
		f[key] = float(maxi(text.to_int(), 0))
		var now := data()
		for call in _live:
			call.call(now))
	edit.text_submitted.connect(func(_text: String) -> void: edit.release_focus())
	_order.add_child(edit)


## Where an order other than a trade leaves or takes its goods; only asked when there is more than home.
func _place_pick(d: Dictionary, words: String, f: Dictionary, works: Array = []) -> void:
	var places := (d.get("places", []) as Array) + works
	if places.size() > 1:
		_pick(words, "place", places, "id", "title", f)


func _haul_fields(d: Dictionary, f: Dictionary) -> void:
	var places := d.get("places", []) as Array
	var works := _targets(d)
	if places.size() + works.size() < 2:
		_order.add_child(_wrapped("Haul runs between your home and an outpost. You have no outpost.", ShipsTab.COL_BAD))
		return
	_pick("From", "haul_from", places, "id", "title", f)
	_pick("To", "haul_to", places + works, "id", "title", f)
	if CaptainRuns.is_work(f["haul_to"] as String):
		_order.add_child(_wrapped(HAULS_NEEDS, Color(1, 1, 1)))
		# "there" would read as the work: name the place it stays at.
		var from := f["haul_from"] as String
		var at := "home" if from == CaptainRuns.HOME else ShipsTab._find(places, "id", from).get("title", "the source") as String
		_order.add_child(_wrapped("Keep this much of each at %s" % at, ShipsTab.COL_DIM))
		_amount(f, "keep")
		return
	var goods: Array = [{"item": Captains.ALL_ORES, "name": "All ore"}, {"item": Captains.ALL_METALS, "name": "Metals and crystal"}]
	goods.append_array(d["goods"] as Array)
	_pick("Good", "item", goods, "item", "name", f)
	var item := f["item"] as String
	var sid := f["haul_from"] as String
	var stored := _label("", ShipsTab.COL_DIM)
	stored.name = "Stored"
	var say := func(now: Dictionary) -> void:
		var held := ShipsTab._find(now.get("places", []) as Array, "id", sid).get("stored", {}) as Dictionary
		var units := 0
		for one in Captains.haul_items(item):
			units += held.get(one, 0) as int
		stored.text = "%d there now" % units
	say.call(d)
	_live.append(say)
	_order.add_child(stored)
	_order.add_child(_wrapped("Keep this much of each there" if item == Captains.ALL_ORES or item == Captains.ALL_METALS
			else "Keep this much there", ShipsTab.COL_DIM))
	_amount(f, "keep")


func _mine_fields(d: Dictionary, f: Dictionary) -> void:
	var ores: Array = []
	for item: String in Economy.ORE_BLOCK:
		ores.append({"item": item, "name": Economy.item_name(item)})
	_pick("Ore", "item", ores, "item", "name", f)
	var places: Array = []
	for s: Dictionary in _systems_with(d, f["item"] as String):
		var gates := s["gates"] as int
		places.append({"id": s["id"], "title": "%s, %d gate%s" % [s["name"], gates, "" if gates == 1 else "s"]})
	if places.is_empty():
		_order.add_child(_wrapped("You know no system with this ore.", ShipsTab.COL_BAD))
		return
	_pick("System", "system", places, "id", "title", f)


## A list of `rows` under `words`; the choice goes to `f[field]`.
func _pick(words: String, field: String, rows: Array, value_key: String, text_key: String, f: Dictionary) -> void:
	var row := HBoxContainer.new()
	var l := _label(words, ShipsTab.COL_DIM)
	l.custom_minimum_size.x = 70.0
	row.add_child(l)
	var list := OptionButton.new()
	list.name = "Pick_%s" % field
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.clip_text = true
	list.fit_to_longest_item = false
	for i in rows.size():
		var r := rows[i] as Dictionary
		list.add_item(r[text_key] as String)
		list.set_item_metadata(i, r[value_key])
		if r[value_key] == f[field]:
			list.select(i)
	list.item_selected.connect(func(i: int) -> void: _set_field(field, list.get_item_metadata(i)))
	row.add_child(list)
	_order.add_child(row)


func _render_quote(box: VBoxContainer, d: Dictionary, c: Dictionary) -> void:
	var id := c["id"] as int
	var order := order_of(draft(c, d))
	var q := d.get("quote", {}) as Dictionary
	var key := "%s|%s" % [q, order]
	if box.get_meta("key", "") == key:
		return
	box.set_meta("key", key)
	ShipsTab._clear(box)
	var kind := order["kind"] as String
	var why := q.get("why", "") as String
	var cr := q.get("per_hour", 0) as int
	if kind == Captains.GUARD or kind == Captains.ESCORT:
		box.add_child(_wrapped(NO_PAY, ShipsTab.COL_BAD))
	elif kind == Captains.HAUL or order.get("item") == Captains.NEEDS:   # carried for his own: what moves and what it costs
		var lot := q.get("lot", {}) as Dictionary
		if why == "" and not lot.is_empty():   # a great work uses it up: no income
			box.add_child(_wrapped("Brings about %d units, costs about %d Cr with the wage" % [lot["units"], lot["cost"]], Color(1, 1, 1)))
			if lot.has("pay"):
				box.add_child(_wrapped("The site pays about %d Cr for them" % (lot["pay"] as int), ShipsTab.COL_GOOD))
			else:
				box.add_child(_wrapped("Goods for about %d Cr go into the work" % (lot["worth"] as int), Color(1, 1, 1)))
		elif why == "" and (q.get("units", 0) as int) > 0:
			box.add_child(_wrapped("About %d units an hour, costs about %d Cr an hour" % [q["units"] as int, -cr], Color(1, 1, 1)))
			box.add_child(_wrapped("Worth about %d Cr an hour at base prices" % (q.get("worth", 0) as int), ShipsTab.COL_GOOD))
	elif why == "":
		box.add_child(_wrapped("About %d Cr an hour after wages" % cr if cr >= 0 else "Loses about %d Cr an hour" % -cr,
				ShipsTab.COL_GOOD if cr > 0 else ShipsTab.COL_BAD))
	if (q.get("text", "") as String) != "":
		box.add_child(_wrapped(q["text"] as String, Color(1, 1, 1)))
	var repairs := q.get("repairs", 0) as int
	if repairs > 0:
		var dear := repairs > (c["purse"] as int)
		box.add_child(_wrapped("Repairs first: %d Cr%s" % [repairs, ", more than this captain may spend" if dear else ""], ShipsTab.COL_BAD))
	if why == "":
		var risk := q.get("risk", "safe") as String
		var col: Color = ShipsTab.COL_GOOD if risk == "safe" else ShipsTab.COL_BAD if risk == "some pirates" else COL_RED
		var l := _label("Risk: %s" % risk, col)
		l.name = "Risk"
		box.add_child(l)
	var args := {"captain": id}
	args.merge(order)
	var b := _button("Give", "Give order", _act.bind("captain_order", args, "%s has a new order." % c["name"]))
	_action(box, b, why)


## A button, greyed with its reason beside it when `why` is not "".
func _action(into: Control, b: Button, why: String) -> void:
	var row := HBoxContainer.new()
	b.disabled = why != ""
	row.add_child(b)
	if why != "":
		var l := _wrapped(why, ShipsTab.COL_BAD)
		l.name = "Why_%s" % b.name
		row.add_child(l)
	into.add_child(row)


# --- acting --------------------------------------------------------------------------------------

func _act(cmd: String, args: Dictionary, said: String) -> void:
	_view["confirm"] = 0
	var r := _submit.call(cmd, args) as CmdResult
	_done.call(said if r.ok else r.reason, not r.ok)


func _set_purse(id: int, credits: int) -> void:
	var value := clampi(credits, 0, PURSE_MAX)
	_act("captain_purse", {"captain": id, "credits": value}, "May spend %d Cr." % value)


func _type_purse(id: int, edit: LineEdit, text: String) -> void:
	if text.strip_edges().is_valid_int():
		# Deferred: the answer rebuilds the menu, not from inside the field's own signal.
		_set_purse.call_deferred(id, text.strip_edges().to_int())


func _on_select(id: int) -> void:
	_view["sel"] = id
	_view["confirm"] = 0
	_render(data())


func _set_confirm(id: int) -> void:
	_view["confirm"] = id
	_render(data())


func _set_field(field: String, value: Variant) -> void:
	var rows := data()["captains"] as Array
	if rows.is_empty():
		return
	var f := (_view["drafts"] as Dictionary).get(_chosen(rows)["id"], {}) as Dictionary
	if f.is_empty():
		return
	f[field] = value
	_render(data())


# --- widgets -------------------------------------------------------------------------------------

func _label(text: String, col := Color(1, 1, 1)) -> Label:
	var l := Label.new()
	l.text = text
	l.modulate = col
	return l


func _wrapped(text: String, col: Color) -> Label:
	var l := _label(text, col)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return l


func _button(called: String, text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.name = called
	b.text = text
	b.pressed.connect(cb)
	return b


func _choice(called: String, text: String, on: bool, cb: Callable) -> Button:
	var b := _button(called, text, cb)
	b.toggle_mode = true
	b.button_pressed = on
	return b
