class_name ShipsTab
extends VBoxContainer
## The Ships tab of the station menu (docs/plan-sandbox-3-ships.md, lane H4): his ships, hulls for sale, the yard at home. Acting
## goes through `submit` with the commands of `ShipCommands`. Everything it shows comes from `data()`, one plain dictionary.
## The menu calls `update_rows` once a second: the lists are only rebuilt when something but a clock or an amount changed.
## Selection, sub page and scroll are kept on the menu's body, so they outlast the rebuild after an action. English only.

const COL_DIM := Color(0.85, 0.93, 1.0, 0.65)
const COL_GOOD := Color(0.5, 1.0, 0.6)
const COL_BAD := Color(1.0, 0.75, 0.3)
const SHIPS := "ships"
const SALE := "sale"
const CREW := "crew"
const YARD := "yard"
const EMPTY := "You have no other ship. Yards sell hulls, your own yard builds them."
const SECTION_NOTE := "Station sections are placed in build mode, not here."
## [group of a row, its heading], in the order of the list.
const GROUPS: Array = [["here", "Here"], ["captain", "With a captain"], ["elsewhere", "Elsewhere"], ["transit", "On the way"], ["lost", "Lost"]]
## [sheet key, its row]; more is better in every one.
const SHEET: Array = [["blocks", "Blocks"], ["hp_share", "Hull"], ["goods_cap", "Cargo hold"], ["ore_cap", "Ore hold"],
	["accel", "Acceleration"], ["shield", "Shield"], ["weapons", "Weapons"], ["value_cr", "Value"]]
## What `update_rows` writes into the controls that are there: everything else rebuilds the lists.
const VOLATILE: Array[String] = ["left_s", "done", "have", "stored", "credits", "bp", "where", "doing"]
## How long "where is it sold" holds: reading every known price is not for each second.
const SELLERS_MS := 10000
const LIST_W := 340.0
const DETAIL_W := 460.0
const VIEW_KEY := "ships_view"

## Replaces `data()` (tests, pictures): (tab) -> Dictionary.
static var fake: Callable = Callable()
## path|mtime -> what `_starter_row` worked out of a starting design.
static var _starters: Dictionary = {}

var _main: Main
var _state: GameState
var _ship: Ship
var _station_id := ""
## The station entry, {} at home.
var _entry: Dictionary = {}
## (cmd, args) -> CmdResult
var _submit: Callable
## (text, bad): shows the message and rebuilds the menu.
var _done: Callable

## {"sub", "sel", "offer", "confirm", "renaming", "cargo", "scroll", "cache"}
var _view: Dictionary = {}
var _list: VBoxContainer
var _detail: VBoxContainer
var _title: VBoxContainer
var _crew: CaptainsPage
var _model: Turntable
var _scrolls: Array[ScrollContainer] = []
var _restore_frames := 0
var _shape_shown := ""
## The Yard page measures designs it has not seen for so long (ms) per frame; the others follow in the next ones.
const ROWS_MS := 20
var _rows_from := 0
var _rows_late := false
## (data) -> void, one per control that changes without a rebuild.
var _live: Array[Callable] = []


## Not in a match and not in the lasting world: both have rules of their own for ships.
static func available(m: Main) -> bool:
	return m != null and ShipCommands.refusal(m) == ""


static func build(body: Control, main: Main, state: GameState, ship: Ship, station_id: String, entry: Dictionary, submit: Callable,
		done: Callable) -> ShipsTab:
	var t := ShipsTab.new()
	t._main = main
	t._state = state
	t._ship = ship
	t._station_id = station_id
	t._entry = entry
	t._submit = submit
	t._done = done
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	if not body.has_meta(VIEW_KEY):
		body.set_meta(VIEW_KEY, {})
	t._view = body.get_meta(VIEW_KEY) as Dictionary
	body.add_child(t)
	t.fill()
	return t


func fill() -> void:
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 8)
	_view.merge({"sub": SHIPS, "sel": 0, "offer": "", "confirm": -1, "renaming": false, "cargo": true, "scroll": {}, "cache": {}})
	var d := data()
	if (_view["sub"] == SALE and not d["sale_open"] as bool) or (_view["sub"] == YARD and not d["home"] as bool):
		_view["sub"] = SHIPS
		d = data()
	var subs := HBoxContainer.new()
	add_child(subs)
	var pages: Array = [[SHIPS, "Ships", true], [SALE, "For sale", d["sale_open"]], [YARD, "Yard", d["home"]], [CREW, "Captains", true]]
	for p: Array in pages:
		if p[2] as bool:
			var b := _button("Sub_%s" % p[0], p[1] as String, _on_sub.bind(p[0] as String))
			b.toggle_mode = true
			b.button_pressed = _view["sub"] == p[0]
			subs.add_child(b)
	var content := HBoxContainer.new()
	content.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_theme_constant_override("separation", 16)
	add_child(content)
	if _view["sub"] == CREW:
		if not _view.has("crew"):
			_view["crew"] = {}
		_crew = CaptainsPage.build(content, _main, _state, _station_id, _entry, _submit, _done, _view["crew"] as Dictionary)
		return
	if _view["sub"] == YARD:
		_list = _column(content, "left", 0.0)
		_detail = _column(content, "yard_right", 0.0)
	else:
		_list = _column(content, "%s_list" % _view["sub"], LIST_W)
		var middle := VBoxContainer.new()
		middle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		content.add_child(middle)
		_title = VBoxContainer.new()
		middle.add_child(_title)
		_model = Turntable.new()
		_model.name = "Model"
		middle.add_child(_model)
		_detail = _column(content, "%s_detail" % _view["sub"], DETAIL_W)
	_render(d)
	_restore_frames = 2


## A column that scrolls by itself; `width` 0 takes its share of the room.
func _column(into: Control, key: String, width: float) -> VBoxContainer:
	var sc := ScrollContainer.new()
	sc.set_meta("key", key)
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	if width > 0.0:
		sc.custom_minimum_size.x = width
	else:
		sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	into.add_child(sc)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc.add_child(box)
	_scrolls.append(sc)
	return box


func _process(_delta: float) -> void:
	if _rows_late:
		update_rows()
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


## Once a second, from the menu.
func update_rows() -> void:
	if _crew != null:
		_crew.update_rows()
		return
	var d := data()
	if _shape(d) != _shape_shown and not _view["renaming"] as bool:
		_render(d)
		return
	for f in _live:
		f.call(d)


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


# --- data ----------------------------------------------------------------------------------------

## Everything the tab shows, as plain values:
## {"home", "sale_open", "credits",
##  "flown": {"id": 0, "name", "sheet", "bp"},
##  "ships": [{"id", "group", "name", "sheet", "place", "gates", "left_s", "fee", "board", "bring": {"cr", "seconds", "gates"},
##      "bring_why", "sell_cr", "sell_why", "rebuild_why", "bp", and with a captain "captain" (id), "who", "doing",
##      "recall_why"}],
##  "offers": [{"key", "class", "used", "faction", "colour", "price", "rep", "sheet", "why", "bp"}],   (on "For sale")
##  "yard": {"level", "jobs": [{"name", "kind", "done", "blocks", "left_s", "missing", "goods": [goods]}],
##      "next": {"level", "goods": [goods]} or {}, "designs": [build], "copies": [build]}}   (on "Yard")
## goods = {"item", "name", "need", "have", "stored", "where"}; build = {"path", "id", "name", "sheet", "bill": [goods], "why"}.
## "why" texts are "" when the button works; "bp" is () -> {"grid", "voxel_size", "kit"}.
func data() -> Dictionary:
	if fake.is_valid():
		return fake.call(self) as Dictionary
	var home := _station_id == "home"
	var sale := not home and HullMarket.open(_entry)
	var sub := _view.get("sub", SHIPS) as String
	var d := {"home": home, "sale_open": sale, "credits": _state.credits, "flown": _flown(), "ships": _ships(sale),
		"offers": [], "coming": false, "yard": {}}
	if sub == SALE and sale:
		d["offers"] = _offers()
		d["coming"] = HullMarket.pending(_state, _entry) > 0
	elif sub == YARD and home:
		d["yard"] = _yard()
	return d


func _flown() -> Dictionary:
	var sheet := {}
	if is_instance_valid(_ship) and _ship.grid != null:
		var cache := _view["cache"] as Dictionary
		var at := "%d %d %d %d %d" % [_ship.get_instance_id(), _ship.shape_rev, _ship.grid.count, roundi(_ship.hull_fraction() * 200.0),
				_ship.grid.items.hash()]
		if cache.get("flown_at", "") != at:
			cache["flown_at"] = at
			cache["flown_sheet"] = Hangar.sheet_of_ship(_ship)
		sheet = cache["flown_sheet"] as Dictionary
	var called := _state.flown.get("name", "") as String
	return {"id": 0, "name": called if called != "" else "Your ship", "sheet": sheet, "bp": _live_blueprint}


func _live_blueprint() -> Dictionary:
	var s := _main.player if _main != null else _ship
	if not is_instance_valid(s):
		return {}
	var bp := {"grid": s.grid, "voxel_size": s.voxel_size, "kit": s.faction}
	bp.merge(HullSkin.record(s))
	return bp


func _ships(sale: bool) -> Array:
	var out: Array = []
	var here_system := _state.galaxy.home_id if _station_id == "home" else _state.current_system
	for e in Hangar.all(_state):
		var id := e["id"] as int
		var state_now := e["state"] as String
		var at := e.get("station", "") as String
		var group := "lost" if state_now == Hangar.LOST else "transit" if state_now == Hangar.TRANSIT else \
				"captain" if state_now == Hangar.OUT else "here" if at == _station_id else "elsewhere"
		var row := {"id": id, "group": group, "name": e.get("name", "Ship"), "sheet": e.get("sheet", {}), "place": _place(at),
			"gates": -1, "left_s": maxf((e.get("arrives", 0.0) as float) - _state.world_time, 0.0), "fee": e.get("fee", 0),
			"board": "", "bring": {}, "bring_why": "", "sell_cr": 0, "sell_why": "", "rebuild_why": "",
			"bp": _stored_blueprint.bind(e)}
		var captain := Captains.of_ship(_state, id)
		if not captain.is_empty():
			row.merge({"captain": captain["id"], "who": captain["name"], "doing": CaptainsPage.doing(_state, captain)["text"],
				"recall_why": "Already home." if CaptainsPage.is_home(captain) else ""})
		match group:
			"here":
				row["board"] = Hangar.board_refusal(_main, id)
				row["sell_cr"] = Hangar.sell_quote(_state, id)
				row["sell_why"] = Hangar.sell_refusal(_state, id, _entry) if sale else "Only a yard buys ships"
			"elsewhere":
				var q := Hangar.bring_quote(_state, id, here_system)
				row["bring"] = q
				row["gates"] = q.get("gates", -1)
				row["bring_why"] = "No way leads from there to here." if q.is_empty() else _short_of(q.get("cr", 0) as int)
				row["sell_cr"] = Hangar.sell_quote(_state, id)
				row["sell_why"] = "Sell it at a yard where it lies."
			"lost":
				row["rebuild_why"] = _short_of(e.get("fee", 0) as int)
		out.append(row)
	return out


func _short_of(cr: int) -> String:
	return "" if _state.credits >= cr else "Needs %d Cr more." % (cr - _state.credits)


func _place(station_id: String) -> String:
	if station_id == "home":
		return _state.home_title("Home")
	var e := Trade.entry_of(_state, station_id)
	return Trade.station_title(_state, e) if not e.is_empty() else "an unknown station"


func _stored_blueprint(e: Dictionary) -> Dictionary:
	var bp := Hangar.blueprint(e)
	if not bp.is_empty():
		bp = bp.duplicate()
		bp["kit"] = e.get("style", FactionKits.PLAYER)
	return bp


func _offers() -> Array:
	var out: Array = []
	for o in HullMarket.offers(_state, _entry):
		var f := Factions.get_def(o.get("faction", "") as String)
		out.append({"key": o["key"], "class": o.get("class", ""), "used": o.get("used", false),
			"faction": f.display_name if f != null else "Salvagers", "colour": f.map_colour if f != null else COL_DIM,
			"price": o.get("price", 0), "rep": o.get("rep", 0), "sheet": o.get("sheet", {}),
			"why": HullMarket.refusal(_state, _entry, o["key"] as String), "bp": _offer_blueprint.bind(o)})
	return out


func _offer_blueprint(offer: Dictionary) -> Dictionary:
	var bp := HullMarket.blueprint(offer)
	if not bp.is_empty() and not bp.has("kit"):
		bp = bp.duplicate()
		var f := Factions.get_def(offer.get("faction", "") as String)
		bp["kit"] = f.kit.id if f != null and f.kit != null else FactionKits.PLAYER
	return bp


# --- the yard's data -----------------------------------------------------------------------------

func _yard() -> Dictionary:
	var jobs_node := YardJobs.of(_main)
	var home: Station = _main.station if _main != null else null
	var out := {"level": home.shipyard_level if home != null else 0, "ring": GreatWorks.has(_state, "yard"), "jobs": [], "next": {},
			"designs": [], "copies": []}
	if jobs_node == null:
		return out
	for j in jobs_node.view():
		var row := j.duplicate()
		var bill := j.get("bill", {}) as Dictionary
		var taken := j.get("taken", {}) as Dictionary
		var goods: Array = []
		for item: String in bill:
			if (bill[item] as float) - (taken.get(item, 0.0) as float) >= 0.5:
				goods.append(_goods(item, bill[item] as float, taken.get(item, 0.0) as float, home, true))
		row.erase("bill")
		row.erase("taken")
		row["goods"] = goods
		(out["jobs"] as Array).append(row)
	var next := jobs_node.level_progress()
	if not next.is_empty():
		var goods: Array = []
		var need := next.get("need", {}) as Dictionary
		for item: String in need:
			goods.append(_goods(item, need[item] as float, (next.get("given", {}) as Dictionary).get(item, 0.0) as float, home, true))
		out["next"] = {"level": next.get("level", 0), "goods": goods}
	_rows_from = Time.get_ticks_msec()
	_rows_late = false
	out["designs"] = _designs(jobs_node, home)
	out["copies"] = _copies(jobs_node, home)
	return out


func _goods(item: String, need: float, have: float, home: Station, with_sellers: bool) -> Dictionary:
	var stored := floorf(home.amount(item)) if home != null else 0.0
	var short := stored < need - have - 0.5
	# "met", "short" and "can" change seldom: they rebuild the rows, the amounts beside them do not.
	return {"item": item, "name": Economy.item_name(item), "need": need, "have": have, "stored": stored,
		"met": have >= need - 0.5, "short": short, "can": stored >= 1.0,
		"where": _sellers(item) if with_sellers and short else ""}


## "Sold at: <station>, 2 gates, 14 Cr", the two cheapest known.
func _sellers(item: String) -> String:
	var cache := _view["cache"] as Dictionary
	var key := "sell_%s" % item
	var hit := cache.get(key, []) as Array
	if not hit.is_empty() and Time.get_ticks_msec() - (hit[0] as int) < SELLERS_MS:
		return hit[1] as String
	var parts: Array[String] = []
	var rows := PriceBook.best_buys(EconView.of(_main), Bases.LOCAL_OWNER, item, _state.galaxy.home_id, 2)
	for r in rows:
		var gates := r["gates"] as int
		var far := "" if gates < 0 else ", %d gate%s" % [gates, "" if gates == 1 else "s"]
		parts.append("%s%s, %d Cr" % [r["title"] as String, far, r["price"] as int])
	var text := "Sold at: " + "; ".join(parts) if not parts.is_empty() else "No known seller."
	cache[key] = [Time.get_ticks_msec(), text]
	return text


## What building a design takes, kept per design: files and grids are not decoded every second. {} for one that cannot be read
## or whose turn comes in the next frame.
func _build_row(jobs_node: YardJobs, home: Station, key: String, grid_of: Callable) -> Dictionary:
	var cache := _view["cache"] as Dictionary
	var hit := cache.get(key, {}) as Dictionary
	if hit.is_empty():
		if _rows_from > 0 and Time.get_ticks_msec() - _rows_from > ROWS_MS:
			_rows_late = true
			return {}
		var got := grid_of.call() as Array   # [VoxelGrid or null, voxel size]
		var g := got[0] as VoxelGrid
		if g == null:
			return {}
		var box := ShieldSystem._grid_bounds(g).size
		var length := box[box.max_axis_index()] * (got[1] as float)
		var cls := ShipClasses.hull_class(length, g.count)
		hit = {"grid": g, "vs": got[1], "sheet": {"class": cls.id if cls != null else "", "length_m": length, "blocks": g.count},
			"bill": YardJobs.bill(g)}
		cache[key] = hit
	var bill: Array = []
	for item: String in hit["bill"] as Dictionary:
		bill.append(_goods(item, (hit["bill"] as Dictionary)[item] as float, 0.0, home, false))
	# Measuring a large design takes a while: again only when the yard or his standing changed.
	var at := "%d %s %d" % [YardJobs.size_level(_state, home.shipyard_level) if home != null else 0, _state.creative, _state.reputation.hash()]
	if hit.get("at", "") != at:
		hit["at"] = at
		hit["why"] = jobs_node.problem(hit["grid"] as VoxelGrid, hit["vs"] as float)
	return {"sheet": hit["sheet"], "bill": bill, "why": hit["why"]}


## His saved ship designs, then the starting designs by class; the other shipped examples are not his.
func _designs(jobs_node: YardJobs, home: Station) -> Array:
	var out: Array = []
	var starters: Array = []
	for e in BlueprintStore.list():
		if e.has("class"):
			var made := _starter_row(jobs_node, home, e)
			if not made.is_empty():
				starters.append(made)
			continue
		if e["example"] as bool and not e.has("faction"):
			continue
		var path := e["path"] as String
		var key := "file_%s_%d" % [path, e["saved"] as int]
		var cache := _view["cache"] as Dictionary
		if cache.has(key + "_station"):
			continue
		var row := _build_row(jobs_node, home, key, func() -> Array:
			var clip := BlueprintStore.load_clip(path)
			if clip == null or not clip.is_ship():
				cache[key + "_station"] = true
				return [null, 0.0]
			return [clip.mesh_grid(), clip.voxel_size if clip.voxel_size > 0.0 else 0.5])
		if not row.is_empty():
			row.merge({"path": path, "id": -1, "name": e["name"], "group": ""})
			out.append(row)
	return out + starters


## A starting design. Its file says what it is; bill and grid are worked out once per file version, over every docking,
## and the yard's answer once per yard level (and with or without the ring yard).
func _starter_row(jobs_node: YardJobs, home: Station, e: Dictionary) -> Dictionary:
	var path := e["path"] as String
	var key := "%s|%d" % [path, FileAccess.get_modified_time(path)]
	var hit := _starters.get(key, {}) as Dictionary
	if hit.is_empty():
		var clip := BlueprintStore.load_clip(path)
		if clip == null:
			return {}
		var g := clip.mesh_grid()
		hit = {"grid": g, "vs": clip.voxel_size, "bill": YardJobs.bill(g), "why": {},
			"sheet": {"class": e["class"], "length_m": e["length_m"], "blocks": e["blocks"]}}
		_starters[key] = hit
	var at := "%d|%d|%s" % [home.shipyard_level, YardJobs.size_level(_state, home.shipyard_level), home.free_build] if home != null else ""
	var known := hit["why"] as Dictionary
	if not known.has(at):
		known[at] = jobs_node.problem(hit["grid"] as VoxelGrid, hit["vs"] as float)
	var bill: Array = []
	for item: String in hit["bill"] as Dictionary:
		bill.append(_goods(item, (hit["bill"] as Dictionary)[item] as float, 0.0, home, false))
	return {"path": path, "id": -1, "name": e["name"], "group": BlueprintStore.heading_of(e), "sheet": hit["sheet"], "bill": bill,
		"why": known[at]}


func _copies(jobs_node: YardJobs, home: Station) -> Array:
	var out: Array = []
	if is_instance_valid(_ship) and _ship.design != null:
		var flown := _flown()
		var row := _build_row(jobs_node, home, "flown_%d" % _ship.design.count, func() -> Array: return [_ship.design, _ship.voxel_size])
		if not row.is_empty():
			row.merge({"path": "", "id": 0, "name": flown["name"]})
			out.append(row)
	for e in Hangar.all(_state):
		var snap := e.get("snap", {}) as Dictionary
		var blocks: Variant = (e.get("sheet", {}) as Dictionary).get("blocks_full", 0)
		var row := _build_row(jobs_node, home, "ship_%d_%s" % [e["id"] as int, blocks], func() -> Array:
			var cells: Variant = snap.get("design", snap.get("grid"))
			return [GridCodec.decode(cells as Dictionary) if cells is Dictionary else null, snap.get("voxel_size", 0.5)])
		if not row.is_empty():
			row.merge({"path": "", "id": e["id"], "name": e.get("name", "Ship")})
			out.append(row)
	return out


# --- drawing -------------------------------------------------------------------------------------

func _render(d: Dictionary) -> void:
	_shape_shown = _shape(d)
	_live.clear()
	_clear(_list)
	_clear(_detail)
	match _view["sub"]:
		SALE:
			_render_sale(d)
		YARD:
			_render_yard(d)
		_:
			_render_ships(d)


static func _clear(n: Node) -> void:
	for c in n.get_children():
		n.remove_child(c)
		c.queue_free()


func _render_ships(d: Dictionary) -> void:
	var flown := d["flown"] as Dictionary
	var ships := d["ships"] as Array
	var chosen := {}
	for r: Dictionary in ships:
		if r["id"] == _view["sel"]:
			chosen = r
	if chosen.is_empty():
		_view["sel"] = 0
	_list.add_child(_list_row("Row_0", "%s\nYou fly it. %s" % [flown["name"], _kind_line(flown["sheet"] as Dictionary)],
			chosen.is_empty(), _on_select.bind(0)))
	for g: Array in GROUPS:
		var head := false
		for r: Dictionary in ships:
			if r["group"] != g[0]:
				continue
			if not head:
				head = true
				_list.add_child(_label(g[1] as String, COL_DIM))
			var id := r["id"] as int
			var row := _list_row("Row_%d" % id, _row_text(r), (r["id"] as int) == (_view["sel"] as int), _on_select.bind(id))
			_list.add_child(row)
			if g[0] == "transit" or g[0] == "captain":
				_live.append(func(now: Dictionary) -> void:
					var cur := _find(now["ships"] as Array, "id", id)
					if not cur.is_empty():
						row.text = _row_text(cur))
	if ships.is_empty():
		_list.add_child(_wrapped(EMPTY, COL_DIM))
	var shown := flown if chosen.is_empty() else chosen
	_render_title(shown["name"] as String, shown["sheet"] as Dictionary, shown["id"] as int)
	_model.show_ship("flown_%s" % (flown["sheet"] as Dictionary).get("blocks", 0) if chosen.is_empty() else "ship_%d" % (chosen["id"] as int),
			shown["bp"] as Callable)
	_render_sheet(shown["sheet"] as Dictionary, {} if chosen.is_empty() else flown["sheet"] as Dictionary)
	_detail.add_child(HSeparator.new())
	if chosen.is_empty():
		_detail.add_child(_label("You fly this ship.", COL_DIM))
	else:
		_render_actions(chosen)


func _row_text(r: Dictionary) -> String:
	var second := _kind_line(r["sheet"] as Dictionary)
	if r["group"] == "here" and r.has("who"):
		second = "%s has it" % r["who"]
	match r["group"]:
		"captain":
			second = "%s: %s" % [r.get("who", "Captain"), r.get("doing", "")]
		"elsewhere":
			var gates := r["gates"] as int
			second = "%s%s" % [r["place"], "" if gates < 0 else ", %d gate%s" % [gates, "" if gates == 1 else "s"]]
		"transit":
			second = "to %s, %s left" % [r["place"], _clock(r["left_s"] as float)]
		"lost":
			second = "rebuild for %d Cr" % (r["fee"] as int)
	if r.has("who") and not (r["group"] in ["here", "captain"]):
		second += ", %s has it" % r["who"]
	return "%s\n%s" % [r["name"], second]


func _render_title(called: String, sheet: Dictionary, id: int) -> void:
	_clear(_title)
	var row := HBoxContainer.new()
	_title.add_child(row)
	if _view["renaming"] as bool:
		var edit := LineEdit.new()
		edit.name = "RenameEdit"
		edit.text = called
		edit.max_length = ShipCommands.NAME_MAX
		edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		edit.text_submitted.connect(func(text: String) -> void: _rename(id, text))
		row.add_child(edit)
		row.add_child(_button("RenameOk", "OK", func() -> void: _rename(id, edit.text)))
		row.add_child(_button("RenameCancel", "Cancel", _set_renaming.bind(false)))
		(func() -> void:
			if is_instance_valid(edit) and edit.is_inside_tree():
				edit.grab_focus()).call_deferred()
	else:
		var l := _label(called)
		l.add_theme_font_size_override("font_size", 22)
		l.clip_text = true
		l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(l)
		row.add_child(_button("Rename", "Rename", _set_renaming.bind(true)))
	_title.add_child(_label(_kind_line(sheet), COL_DIM))


## The sheet of the shown ship, beside the one of the flown ship when `mine` is given.
func _render_sheet(sheet: Dictionary, mine: Dictionary) -> void:
	var grid := GridContainer.new()
	grid.name = "Sheet"
	grid.columns = 2 if mine.is_empty() else 3
	grid.add_theme_constant_override("h_separation", 24)
	_detail.add_child(grid)
	if not mine.is_empty():
		for head: String in ["", "This one", "You fly"]:
			grid.add_child(_label(head, COL_DIM))
	for s: Array in SHEET:
		var key := s[0] as String
		if not sheet.has(key):
			continue
		var col := Color(1, 1, 1)
		var here := _value(sheet, key)
		if mine.has(key):
			var there := _value(mine, key)
			if here != there:
				col = COL_GOOD if (sheet[key] as float) > (mine[key] as float) else COL_BAD
		grid.add_child(_label(s[1] as String, COL_DIM))
		var v := _label(here, col)
		v.name = "Value_%s" % key
		v.custom_minimum_size.x = 110.0
		grid.add_child(v)
		if not mine.is_empty():
			grid.add_child(_label(_value(mine, key) if mine.has(key) else "-"))


static func _value(sheet: Dictionary, key: String) -> String:
	var v := sheet[key] as float
	match key:
		"hp_share":
			return "%d %%" % roundi(v * 100.0)
		"accel":
			return "%.1f m/s2" % v
		"value_cr":
			return "%d Cr" % roundi(v)
		"goods_cap", "ore_cap":
			if v >= Tuning.UNLIMITED:
				return "Unlimited"
		"blocks":
			var full := sheet.get("blocks_full", v) as float
			if full > v:
				return "%d of %d" % [roundi(v), roundi(full)]
	return "%d" % roundi(v)


static func _kind_line(sheet: Dictionary) -> String:
	if not sheet.has("class"):
		return ""
	var id := sheet["class"] as String
	var def := ShipClasses.get_def(id)
	var what := def.display_name if def != null else id.capitalize()
	return "%s, %d m" % [what, roundi(sheet.get("length_m", 0.0) as float)]


func _render_actions(r: Dictionary) -> void:
	var id := r["id"] as int
	var called := r["name"] as String
	if r.has("who") and r["group"] != "captain":
		_detail.add_child(_label("%s has it." % r["who"], COL_BAD))
	match r["group"]:
		"captain":
			var who := r.get("who", "Captain") as String
			var line := _wrapped("", Color(1, 1, 1))
			var say := func(cur: Dictionary) -> void: line.text = "%s: %s" % [who, cur.get("doing", "")]
			say.call(r)
			_live.append(func(now: Dictionary) -> void:
				var cur := _find(now["ships"] as Array, "id", id)
				if not cur.is_empty():
					say.call(cur))
			_detail.add_child(line)
			_action(_button("Recall", "Call back", _act.bind("captain_recall", {"captain": r.get("captain", 0)}, "%s is called back." % who)),
					r.get("recall_why", "") as String)
		"here":
			_action(_button("Board", "Board", _board.bind(id, called)), r["board"] as String)
			var box := CheckBox.new()
			box.name = "Cargo"
			box.text = "Take the cargo along"
			box.button_pressed = _view["cargo"] as bool
			box.toggled.connect(func(on: bool) -> void: _view["cargo"] = on)
			_detail.add_child(box)
			_sell_button(r)
		"elsewhere":
			var q := r["bring"] as Dictionary
			var text := "Bring here" if q.is_empty() else "Bring here (%s, %s)" % [
					"free" if (q["cr"] as int) == 0 else "%d Cr" % (q["cr"] as int), _clock(q["seconds"] as float)]
			_action(_button("Bring", text, _act.bind("bring_ship", {"ship": id}, "%s is on the way." % called)), r["bring_why"] as String)
			_sell_button(r)
		"transit":
			var l := _label("")
			var say := func(cur: Dictionary) -> void:
				l.text = "On the way to %s, %s left." % [cur["place"], _clock(cur["left_s"] as float)]
			say.call(r)
			_live.append(func(now: Dictionary) -> void:
				var cur := _find(now["ships"] as Array, "id", id)
				if not cur.is_empty():
					say.call(cur))
			_detail.add_child(l)
		"lost":
			_action(_button("Rebuild", "Rebuild (%d Cr)" % (r["fee"] as int), _act.bind("rebuild_ship", {"ship": id}, "%s is being rebuilt." % called)),
					r["rebuild_why"] as String)
			if _view["confirm"] == id:
				var row := HBoxContainer.new()
				row.add_child(_button("GiveUpConfirm", "Really give it up, parts and all", _act.bind("give_up_ship", {"ship": id}, "%s is off your list." % called)))
				row.add_child(_button("GiveUpKeep", "Keep it", _set_confirm.bind(-1)))
				_detail.add_child(row)
			else:
				_action(_button("GiveUp", "Give it up", _set_confirm.bind(id)), "")


func _sell_button(r: Dictionary) -> void:
	var id := r["id"] as int
	var cr := r["sell_cr"] as int
	if _view["confirm"] == id and r["sell_why"] == "":
		var row := HBoxContainer.new()
		row.add_child(_button("SellConfirm", "Really sell for %d Cr" % cr,
				_act.bind("sell_ship", {"ship": id}, "Sold %s for %d Cr." % [r["name"], cr])))
		row.add_child(_button("SellKeep", "Keep it", _set_confirm.bind(-1)))
		_detail.add_child(row)
	else:
		var text := "Sell (%d Cr)" % cr if r["sell_why"] == "" else "Sell"
		_action(_button("Sell", text, _set_confirm.bind(id)), r["sell_why"] as String)


## A button, greyed with its reason beside it when `why` is not "".
func _action(b: Button, why: String) -> void:
	var row := HBoxContainer.new()
	b.disabled = why != ""
	row.add_child(b)
	if why != "":
		var l := _wrapped(why, COL_BAD)
		l.name = "Why_%s" % b.name
		row.add_child(l)
	_detail.add_child(row)


func _render_sale(d: Dictionary) -> void:
	var offers := d["offers"] as Array
	if offers.is_empty():
		_list.add_child(_wrapped("The hulls are being brought out." if (d.get("coming", false) as bool) else "Nothing is for sale right now.", COL_DIM))
		_clear(_title)
		_model.show_ship("", Callable())
		return
	var chosen := _find(offers, "key", _view["offer"])
	if chosen.is_empty():
		chosen = offers[0] as Dictionary
		_view["offer"] = chosen["key"]
	for i in offers.size():
		var o := offers[i] as Dictionary
		var row := HBoxContainer.new()
		var swatch := ColorRect.new()
		swatch.color = o["colour"] as Color
		swatch.custom_minimum_size = Vector2(8, 0)
		row.add_child(swatch)
		var needs := o["rep"] as int
		var text := "%s%s\n%d Cr%s" % [_kind_line(o["sheet"] as Dictionary) if (o["sheet"] as Dictionary).has("class") else str(o["class"]).capitalize(),
				", used" if (o["used"] as bool) else "", o["price"] as int, ", standing %d" % needs if needs > 0 else ""]
		var b := _list_row("Offer_%d" % i, text, (o["key"] as String) == (_view["offer"] as String), _on_offer.bind(o["key"] as String))
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(b)
		_list.add_child(row)
	if d.get("coming", false) as bool:
		_list.add_child(_wrapped("More hulls are being brought out.", COL_DIM))
	var sheet := chosen["sheet"] as Dictionary
	var what := str(chosen["class"]).capitalize() + (", used" if (chosen["used"] as bool) else "")
	_clear(_title)
	var head := _label(what)
	head.add_theme_font_size_override("font_size", 22)
	_title.add_child(head)
	var line := _label("%s. %s" % [chosen["faction"], _kind_line(sheet)], (chosen["colour"] as Color).lightened(0.3))
	_title.add_child(line)
	_model.show_ship("offer_%s" % chosen["key"], chosen["bp"] as Callable)
	_render_sheet(sheet, (d["flown"] as Dictionary)["sheet"] as Dictionary)
	_detail.add_child(HSeparator.new())
	_action(_button("Buy", "Buy (%d Cr)" % (chosen["price"] as int),
			_act.bind("buy_hull", {"key": chosen["key"]}, "Bought. It lies here, on your list of ships.")), chosen["why"] as String)


func _render_yard(d: Dictionary) -> void:
	var y := d["yard"] as Dictionary
	var jobs := y.get("jobs", []) as Array
	var level := y.get("level", 0) as int
	var ring := y.get("ring", false) as bool
	_list.add_child(_label("Your yard, level %d" % level))
	if ring:
		_list.add_child(_wrapped("Ring yard: three times as fast, two jobs at once%s." % (
				", hulls one size up" if level < Economy.SHIPYARD_MAX_LEVEL else ""), COL_GOOD))
	if jobs.is_empty():
		_list.add_child(_label("Nothing is being built.", COL_DIM))
	for i in jobs.size():
		_job_rows(jobs[i] as Dictionary, i, i < (YardJobs.RING_JOBS if ring else 1))
	_list.add_child(HSeparator.new())
	var next := y.get("next", {}) as Dictionary
	if next.is_empty():
		_list.add_child(_label("Your yard is at its top level.", COL_DIM))
	else:
		_level_rows(next)
	_list.add_child(HSeparator.new())
	_list.add_child(_wrapped(SECTION_NOTE, COL_DIM))

	_detail.add_child(_label("Build a ship"))
	var designs := y.get("designs", []) as Array
	var copies := y.get("copies", []) as Array
	_detail.add_child(_label("Your saved designs", COL_DIM))
	if designs.all(func(d: Dictionary) -> bool: return str(d.get("group", "")) != ""):
		_detail.add_child(_wrapped("No saved ship design. Save one in build mode.", COL_DIM))
	var group := ""
	for i in designs.size():
		var under := str((designs[i] as Dictionary).get("group", ""))
		if under != group:
			group = under
			_detail.add_child(_label(under, COL_DIM))
		_build_rows(designs[i] as Dictionary, "designs", i)
	if not copies.is_empty():
		_detail.add_child(_label("Copies of your ships", COL_DIM))
	for i in copies.size():
		_build_rows(copies[i] as Dictionary, "copies", i)


## Job `i` of the queue; a `running` one with its bar, what it waits for and what it still needs.
func _job_rows(j: Dictionary, i: int, running: bool) -> void:
	var head := HBoxContainer.new()
	var called := j["name"] as String
	var what := _label("%s%s" % [called, "" if running else "  (queued, %d blocks)" % (j["blocks"] as int)])
	what.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	what.clip_text = true
	what.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	head.add_child(what)
	head.add_child(_button("Cancel_%d" % i, "Cancel", _act.bind("yard_cancel", {"job": i}, "Cancelled %s, what it took is back." % called)))
	_list.add_child(head)
	if not running:
		return
	var tail := "" if i == 0 else "_%d" % i
	var bar := ProgressBar.new()
	bar.name = "JobBar" + tail
	bar.max_value = maxi(j["blocks"] as int, 1)
	bar.show_percentage = false
	bar.custom_minimum_size.y = 14.0
	_list.add_child(bar)
	var line := _label("")
	line.name = "JobLine" + tail
	_list.add_child(line)
	var say := func(cur: Dictionary) -> void:
		bar.value = cur["done"] as int
		var missing := cur.get("missing", "") as String
		line.text = "%d of %d blocks, %s" % [cur["done"] as int, cur["blocks"] as int,
				"waiting for %s" % Economy.item_name(missing) if missing != "" else "%s left" % _clock(cur.get("left_s", 0.0) as float)]
		line.modulate = COL_BAD if missing != "" else COL_DIM
	say.call(j)
	_live.append(func(now: Dictionary) -> void:
		var all := (now["yard"] as Dictionary).get("jobs", []) as Array
		if i < all.size():
			say.call(all[i]))
	for g: Dictionary in j.get("goods", []) as Array:
		_goods_line(g, func(now: Dictionary) -> Dictionary:
			var all := (now["yard"] as Dictionary).get("jobs", []) as Array
			return _find((all[i] as Dictionary).get("goods", []) as Array, "item", g["item"]) if i < all.size() else {}, tail)


## "Steel: still needs 40, 12 in storage", amber when the storage does not hold enough, with where it is sold.
func _goods_line(g: Dictionary, current: Callable, tail := "") -> void:
	var line := _label("")
	line.name = "Goods_%s%s" % [g["item"], tail]
	_list.add_child(line)
	var seller := _wrapped("", COL_DIM)
	_list.add_child(seller)
	var say := func(cur: Dictionary) -> void:
		var left := maxf((cur["need"] as float) - (cur["have"] as float), 0.0)
		var short := (cur["stored"] as float) < left - 0.5
		line.text = "  %s: still needs %d, %d in storage" % [cur["name"], ceili(left), floori(cur["stored"] as float)]
		line.modulate = COL_BAD if short else Color(1, 1, 1)
		seller.text = "    %s" % cur["where"]
		seller.visible = short and cur["where"] != ""
	say.call(g)
	_live.append(func(now: Dictionary) -> void:
		var cur := current.call(now) as Dictionary
		if not cur.is_empty():
			say.call(cur))


func _level_rows(next: Dictionary) -> void:
	var level := next["level"] as int
	_list.add_child(_label("Next yard level: %d" % level))
	var ready: Array[String] = []
	for g: Dictionary in next["goods"] as Array:
		var item := g["item"] as String
		var left := maxf((g["need"] as float) - (g["have"] as float), 0.0)
		var row := HBoxContainer.new()
		var what := _label("%s: %d of %d delivered" % [g["name"], floori(g["have"] as float), ceili(g["need"] as float)],
				COL_GOOD if left < 0.5 else Color(1, 1, 1))
		what.name = "Level_%s" % item
		what.custom_minimum_size.x = 300.0
		row.add_child(what)
		_list.add_child(row)
		if left < 0.5:
			continue
		var can := (g["stored"] as float) >= 1.0
		if can:
			ready.append(item)
		var one: Array[String] = [item]
		var b := _button("Deliver_%s" % item, "Deliver", _deliver.bind(one))
		b.disabled = not can
		row.add_child(b)
		_goods_line(g, func(now: Dictionary) -> Dictionary:
			var cur := (now["yard"] as Dictionary).get("next", {}) as Dictionary
			return _find(cur.get("goods", []) as Array, "item", item))
	var all_b := _button("DeliverAll", "Deliver all", _deliver.bind(ready))
	all_b.disabled = ready.is_empty()
	all_b.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_list.add_child(all_b)


func _build_rows(row: Dictionary, group: String, i: int) -> void:
	var head := HBoxContainer.new()
	var called := row["name"] as String
	var sheet := row["sheet"] as Dictionary
	var what := _label("%s  (%s, %d blocks)" % [called, _kind_line(sheet), sheet.get("blocks", 0) as int])
	what.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	what.clip_text = true
	what.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	head.add_child(what)
	var args := {"clip": row["path"], "name": called} if group == "designs" else {"ship": row["id"], "name": called}
	var b := _button("Build_%s_%d" % [group, i], "Build", _act.bind("yard_build", args, "Your yard has %s on its list." % called))
	b.disabled = row["why"] != ""
	head.add_child(b)
	_detail.add_child(head)
	var bill := HFlowContainer.new()
	bill.add_theme_constant_override("h_separation", 16)
	_detail.add_child(bill)
	for g: Dictionary in row["bill"] as Array:
		var l := _label("")
		l.name = "Bill_%s" % g["item"]
		var say := func(cur: Dictionary) -> void:
			l.text = "%s %d / %d" % [cur["name"], floori(cur["stored"] as float), ceili(cur["need"] as float)]
			l.modulate = COL_BAD if (cur["stored"] as float) < (cur["need"] as float) - 0.5 else COL_DIM
		say.call(g)
		var item := g["item"] as String
		_live.append(func(now: Dictionary) -> void:
			var rows := (now["yard"] as Dictionary).get(group, []) as Array
			if i < rows.size():
				var cur := _find((rows[i] as Dictionary)["bill"] as Array, "item", item)
				if not cur.is_empty():
					say.call(cur))
		bill.add_child(l)
	if row["why"] != "":
		_detail.add_child(_wrapped(row["why"] as String, COL_BAD))


static func _find(rows: Array, key: String, value: Variant) -> Dictionary:
	for r: Dictionary in rows:
		if r.get(key) == value:
			return r
	return {}


# --- acting --------------------------------------------------------------------------------------

func _act(cmd: String, args: Dictionary, said: String) -> void:
	_view["confirm"] = -1
	var r := _submit.call(cmd, args) as CmdResult
	_done.call(said if r.ok else r.reason, not r.ok)


## The message says what stayed behind: the hold belongs to the ship.
func _board(id: int, called: String) -> void:
	var take := _view["cargo"] as bool
	var before: Array[int] = []
	for e in Hangar.all(_state):
		before.append(e["id"] as int)
	var r := _submit.call("board_ship", {"ship": id, "cargo": take}) as CmdResult
	if not r.ok:
		_done.call(r.reason, true)
		return
	_view["sel"] = 0
	_view["confirm"] = -1
	var old := {}
	for e in Hangar.all(_state):
		if not before.has(e["id"] as int):
			old = e
	if old.is_empty():
		old = Hangar.find(_state, id)
	var snap := old.get("snap", {}) as Dictionary
	var stayed := 0.0
	for hold: String in ["cargo", "goods"]:
		for units: float in (snap.get(hold, {}) as Dictionary).values():
			stayed += units
	var said := "You are flying %s." % called
	if roundi(stayed) > 0:
		said += " %d units of cargo stayed in the old ship." % roundi(stayed)
	_done.call(said, false)


func _rename(id: int, text: String) -> void:
	_view["renaming"] = false
	var called := text.strip_edges()
	if called == "":
		update_rows()
		return
	_act("rename_ship", {"ship": id, "name": called}, "Renamed to %s." % called)


func _deliver(items: Array[String]) -> void:
	var said: Array[String] = []
	var why := ""
	for item in items:
		var r := _submit.call("yard_deliver", {"item": item}) as CmdResult
		if r.ok:
			said.append("%d %s" % [roundi(r.data.get("units", 0.0) as float), Economy.item_name(item)])
		else:
			why = r.reason
	if said.is_empty():
		_done.call(why, true)
	else:
		_done.call("Delivered " + ", ".join(said) + ".", false)


func _on_sub(sub: String) -> void:
	_view["sub"] = sub
	_view["confirm"] = -1
	_view["renaming"] = false
	_clear(self)
	_scrolls.clear()
	_live.clear()
	_crew = null
	fill()


func _on_select(id: int) -> void:
	_view["sel"] = id
	_view["confirm"] = -1
	_view["renaming"] = false
	_render(data())


func _on_offer(key: String) -> void:
	_view["offer"] = key
	_render(data())


func _set_confirm(id: int) -> void:
	_view["confirm"] = id
	_render(data())


func _set_renaming(on: bool) -> void:
	_view["renaming"] = on
	_render(data())


# --- widgets -------------------------------------------------------------------------------------

static func _clock(seconds: float) -> String:
	var s := ceili(maxf(seconds, 0.0))
	@warning_ignore("integer_division")
	var h := s / 3600
	@warning_ignore("integer_division")
	var m := s / 60 % 60
	return "%d:%02d:%02d" % [h, m, s % 60] if h > 0 else "%d:%02d" % [m, s % 60]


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


func _list_row(called: String, text: String, chosen: bool, cb: Callable) -> Button:
	var b := _button(called, text, cb)
	b.toggle_mode = true
	b.button_pressed = chosen
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.clip_text = true
	b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	return b


# --- the turning model ---------------------------------------------------------------------------

## One ship turning in a world of its own, built as the game builds it (mesh, mounts, props). Rendered only while it is
## on screen; a new ship replaces the old one, the same key is left alone.
class Turntable extends SubViewportContainer:
	const TURN_S := 0.35
	const FOV := 32.0

	var key := ""
	var body: VoxelBody
	var _source := Callable()
	var _pending := false
	var _vp: SubViewport
	var _pivot: Node3D
	var _cam: Camera3D

	func _init() -> void:
		stretch = true
		size_flags_vertical = Control.SIZE_EXPAND_FILL
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		custom_minimum_size = Vector2(200, 200)
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		_vp = SubViewport.new()
		_vp.own_world_3d = true
		_vp.msaa_3d = Viewport.MSAA_4X
		_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
		add_child(_vp)
		_pivot = Node3D.new()
		_vp.add_child(_pivot)
		_cam = Camera3D.new()
		_cam.fov = FOV
		_cam.current = true
		var env := Environment.new()
		env.background_mode = Environment.BG_COLOR
		env.background_color = Color(0.025, 0.035, 0.06)
		var sky := Sky.new()
		sky.sky_material = ProceduralSkyMaterial.new()
		sky.radiance_size = Sky.RADIANCE_SIZE_64
		env.sky = sky
		env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
		env.ambient_light_energy = 0.9
		env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
		env.tonemap_mode = Environment.TONE_MAPPER_AGX
		env.tonemap_white = LightRig.WHITE
		env.tonemap_agx_contrast = LightRig.AGX_CONTRAST
		_cam.environment = env
		_vp.add_child(_cam)
		var sun := DirectionalLight3D.new()
		sun.light_energy = LightRig.SUN_ENERGY
		sun.basis = Basis.from_euler(Vector3(deg_to_rad(-45.0), deg_to_rad(-25.0), 0.0))
		_vp.add_child(sun)

	## `source` -> {"grid": VoxelGrid or its encoded form, "voxel_size", "kit"}; it is asked in the next frame on screen.
	func show_ship(new_key: String, source: Callable) -> void:
		if new_key == key:
			return
		key = new_key
		_source = source
		_pending = true

	func _process(delta: float) -> void:
		if not is_visible_in_tree():
			_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
			return
		_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		if _pending:
			_pending = false
			_make()
		_pivot.rotate_y(TURN_S * delta)

	func _make() -> void:
		if body != null:
			_pivot.remove_child(body)
			body.queue_free()
			body = null
		var bp := _source.call() as Dictionary if _source.is_valid() else {}
		var cells: Variant = bp.get("grid")
		var g: VoxelGrid = GridCodec.decode(cells as Dictionary) if cells is Dictionary else cells as VoxelGrid
		if g == null or g.count == 0:
			return
		var vs := bp.get("voxel_size", 0.5) as float
		if vs <= 0.0:
			vs = 0.5
		body = VoxelBody.new()
		body.process_mode = Node.PROCESS_MODE_DISABLED   # no physics, nothing ticks
		body.faction = bp.get("kit", FactionKits.PLAYER) as int
		body.freeze = true
		body.collision_layer = 0
		_pivot.add_child(body)
		body.setup(g.copy(), vs, false)
		MountSystem.attach(body)
		PropRenderer.attach(body)
		var skin := HullSkin.attach_from(body, bp)
		if skin != null:
			skin.flush()   # the picture does not tick: built now, shown for good
		var box := ShieldSystem._grid_bounds(g)
		body.position = -(body.origin_offset + box.get_center() * vs)
		# Far enough that the hull fits whichever way it has turned.
		var radius := box.size.length() * vs * 0.5
		var half := deg_to_rad(FOV * 0.5)
		if size.x > 0.0 and size.y > size.x:
			half = atan(tan(half) * size.x / size.y)   # a tall picture: the width is what limits
		var away := radius / sin(half)
		_cam.basis = Basis.from_euler(Vector3(deg_to_rad(-24.0), 0.0, 0.0))
		_cam.position = _cam.basis.z * away
		_cam.far = away + radius * 4.0
