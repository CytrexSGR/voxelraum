extends SceneTree
## E6 (docs/plan-economy.md, "E6 UI and view model"): EconView (knowledge filter per owner, price_seen, notify_for), the
## Economy tab, the Makes/Needs columns of the trade tab, the Trade overlay data and the inspector page, built from a
## hand-made economy state. Economy off hides the tab, the overlay button and the page. English only.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_ui.gd

const OWNER := "local"

var _failed := 0
var _holder: Node3D
var _was_enabled := false


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _run() -> void:
	await process_frame
	_was_enabled = Tuning.g().econ_enabled
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.async_meshing = false
	VoxelBody.debris_parent = _holder
	_test_off()
	await _test_on()
	Tuning.g().econ_enabled = _was_enabled
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ------------------------------------------------------------------------------------------

func _state() -> GameState:
	var s := GameState.new_game(1)
	s.credits = 100000
	return s


## First trade post / shipyard / large outpost station entry with an economy site, with its system id.
func _site_station(st: GameState, after := -1) -> Dictionary:
	for sys in st.galaxy.systems:
		if sys.id <= after or not st.sim.econ.sites.has(sys.id):
			continue
		for e in SystemContent.describe(sys, st.galaxy).stations:
			var k := e["kind"] as int
			if k == NpcStation.Kind.TRADE_POST or k == NpcStation.Kind.SHIPYARD or (k == NpcStation.Kind.OUTPOST and (e["size"] as int) >= 1):
				return {"entry": e, "sys": sys.id, "id": e["id"] as String}
	return {}


func _ship() -> Ship:
	var g := VoxelGrid.new(16, 8, 12)
	for z in 12:
		for x in 16:
			g.set_at(x, 0, z, Blocks.S_HULL)
	g.set_at(0, 0, 0, Blocks.CORE)
	Modules.stamp(g, Vector3i(4, 1, 6), Blocks.CARGO_L, 0)
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship({"grid": g, "voxel_size": 0.5, "cockpit": Vector3(1, 3, 1)}, 0)
	return s


func _count(node: Node, prefix: String) -> int:
	var n := 0
	for c in node.get_children():
		if c.name.begins_with(prefix):
			n += 1
	return n


func _all_text(node: Node) -> String:
	var out := ""
	if node is Label:
		out += (node as Label).text + "\n"
	for c in node.get_children():
		out += _all_text(c)
	return out


# --- economy off ---------------------------------------------------------------------------------------

func _test_off() -> void:
	Tuning.g().econ_enabled = false
	var st := _state()
	var f := _site_station(st)
	var v := EconView.new(st)
	_check("off: the view is disabled", not v.enabled())
	_check("off: a station answers with nothing", not (v.station(OWNER, f["id"] as String)["known"] as bool))
	_check("off: dock writes nothing", not (v.dock(OWNER, f["id"] as String)["known"] as bool) and st.price_seen.is_empty())
	_check("off: overlay is empty", (v.overlay(OWNER)["lanes"] as Array).is_empty() and (v.overlay(OWNER)["short"] as Array).is_empty())
	_check("off: no Economy tab", not StationMenu.tabs_for(f["entry"] as Dictionary, f["id"] as String).has("Economy"))
	var ids: Array[String] = []
	for e in InspectorPages.all():
		ids.append(e["id"] as String)
	_check("off: the inspector page is not registered", not ids.has("economy"), str(ids))
	var map := GalaxyMap.new()
	map.state = st
	_check("off: the overlay button is hidden and the overlay cannot be switched on", not map.econ_on())
	map.set_trade_overlay(true)
	_check("off: set_trade_overlay stays off", not map.trade_overlay)
	map.free()


# --- economy on ----------------------------------------------------------------------------------------

func _test_on() -> void:
	Tuning.g().econ_enabled = true
	var st := _state()
	var econ := st.sim.econ
	var f := _site_station(st)
	var sid := f["id"] as String
	var sys := f["sys"] as int
	var entry := f["entry"] as Dictionary
	var site := econ.sites[sys] as EconSiteDef
	_check("on: found a station with a site", not f.is_empty())
	var v := EconView.new(st)
	_check("on: the view is enabled", v.enabled())

	# Unvisited system / unseen station: nothing for the owner.
	var far := _site_station(st, sys)
	while not far.is_empty() and st.visited.has(far["sys"] as int):
		far = _site_station(st, far["sys"] as int)
	var unseen := v.station(OWNER, far["id"] as String)
	_check("unseen station: nothing (no rows, not known)", not (unseen["known"] as bool) and (unseen["rows"] as Array).is_empty())
	_check("unseen station: nothing written", st.price_seen.is_empty())
	_check("unseen station: no live view without a seat", not v.is_here(OWNER, sid))
	_check("unvisited system: not known", not v.knows_system(OWNER, far["sys"] as int))

	# Dock: live rows, written to price_seen.
	var dock := v.dock(OWNER, sid)
	var trades := Market.trades(entry, st)
	_check("dock: live and known", (dock["live"] as bool) and (dock["known"] as bool))
	_check("dock: one row per traded item", (dock["rows"] as Array).size() == trades.size(), "%d vs %d" % [(dock["rows"] as Array).size(), trades.size()])
	_check("dock: makes lists the site's made items", (dock["makes"] as Array).size() == _made_items(site).size() and not (dock["makes"] as Array).is_empty())
	_check("dock: needs lists the site's eaten items", not (dock["needs"] as Array).is_empty())
	_check("dock: price_seen written with the world time", st.price_seen.has(sid) and (st.price_seen[sid]["t"] as float) == st.world_time)
	_check("dock: view reads the owner as here", v.is_here(OWNER, sid))
	var short_item := ""
	for it in site.items():
		short_item = it
		break
	var live_buy := _row(dock, short_item)["buy"] as int

	# price_seen ages: another view without a seat sees the stored record with its age.
	st.world_time += 1800.0
	var v2 := EconView.new(st)
	var old := v2.station(OWNER, sid)
	_check("price_seen: stored record is known, not live", (old["known"] as bool) and not (old["live"] as bool))
	_check("price_seen: same row count as at the dock", (old["rows"] as Array).size() == (dock["rows"] as Array).size())
	_check("price_seen: age is 1800 s", is_equal_approx(old["age_s"] as float, 1800.0), str(old["age_s"]))
	_check("price_seen: age_of agrees", is_equal_approx(v2.age_of(OWNER, sid), 1800.0))
	_check("price_seen: age text", EconView.age_text(1800.0) == "30 min ago" and EconView.age_text(5.0) == "just now" and EconView.age_text(7300.0) == "2 h ago")
	econ.trade(sys, short_item, -(econ.stock(sys, short_item) * 0.9), OWNER)   # the world moves on
	var stale := v2.station(OWNER, sid)
	_check("price_seen: values stay as last seen", _row(stale, short_item)["buy"] as int == live_buy)
	v2.seats = null
	v2.fixed_seats = [{"owner": OWNER, "system": sys, "docked_at": ""}]
	var in_sys := v2.station(OWNER, sid)
	_check("in-system: a seat in the system sees live values and writes them", (in_sys["live"] as bool)
		and (st.price_seen[sid]["t"] as float) == st.world_time and _row(in_sys, short_item)["buy"] as int != live_buy,
		"%d vs %d" % [_row(in_sys, short_item)["buy"] as int, live_buy])
	var v3 := EconView.new(st)
	v3.fixed_seats = [{"owner": "agent:b", "system": sys, "docked_at": ""}]
	_check("per owner: another owner's seat does not make it live for the local owner", not v3.is_here(OWNER, sid) and v3.is_here("agent:b", sid))

	# note_system records every site station of the system, also from a distance (the signal handler).
	st.price_seen.clear()
	var n := EconView.new(st).note_system(OWNER, sys)
	_check("note_system: writes the system's site stations", n >= 1 and st.price_seen.has(sid), str(n))
	_check("note_system: out of range system writes nothing", EconView.new(st).note_system(OWNER, 99999) == 0)

	# Save round trip keeps price_seen (optional field).
	var back := GameState.from_dict(JSON.parse_string(JSON.stringify(st.to_dict())) as Dictionary)
	var vb := EconView.new(back)
	var rec := vb.station(OWNER, sid)
	_check("save: price_seen survives a JSON round trip", (rec["known"] as bool) and (rec["rows"] as Array).size() == trades.size()
		and typeof(_row(rec, short_item)["buy"]) == TYPE_INT)
	var bare := GameState.from_dict(_without(st.to_dict(), "price_seen"))
	_check("save: a save without price_seen loads empty", bare.price_seen.is_empty())

	_test_notify(st, sys)
	await _test_menu(st, f)
	_test_overlay(st)
	await _test_page(st)


func _content_of(page: Node) -> Node:
	return page.get("_content") as Node


func _without(d: Dictionary, key: String) -> Dictionary:
	var c := (JSON.parse_string(JSON.stringify(d)) as Dictionary)
	c.erase(key)
	return c


func _made_items(site: EconSiteDef) -> Array[String]:
	var out: Array[String] = []
	for it in Economy.ITEMS:
		if site.made_rate(it) > 0.0:
			out.append(it)
	return out


func _row(view: Dictionary, item: String) -> Dictionary:
	for r in view["rows"] as Array[Dictionary]:
		if (r["item"] as String) == item:
			return r
	return {}


# --- notify_for truth table ----------------------------------------------------------------------------

func _test_notify(st: GameState, sys: int) -> void:
	var v := EconView.new(st)
	v.fixed_seats = [{"owner": OWNER, "system": sys, "docked_at": ""}, {"owner": "agent:b", "system": sys + 1, "docked_at": ""}]
	var other := sys + 5
	# member of the event's base, seat elsewhere
	_check("notify: member of the base hears it (seat elsewhere)", v.notify_for(OWNER, {"base_id": Bases.HOME, "sid": other}))
	_check("notify: base event with no system, member", v.notify_for(OWNER, {"base_id": Bases.HOME}))
	# not a member of the base, no seat in the system
	_check("notify: neither member nor seat -> no", not v.notify_for("agent:b", {"base_id": Bases.HOME, "sid": other}))
	# seat in the event's system, no base
	_check("notify: seat in the event's system hears it", v.notify_for(OWNER, {"sid": sys, "item": "stahl"}))
	_check("notify: seat in the system via the 'system' key", v.notify_for("agent:b", {"system": sys + 1}))
	_check("notify: other owner's seat is not enough", not v.notify_for("agent:b", {"sid": sys}))
	# a base that is not his, seat in the system
	_check("notify: not a member but a seat there -> yes", v.notify_for(OWNER, {"base_id": "otherbase", "sid": sys}))
	_check("notify: not a member, seat elsewhere -> no", not v.notify_for(OWNER, {"base_id": "otherbase", "sid": other}))
	_check("notify: an event without base or system is never global", not v.notify_for(OWNER, {"item": "stahl"}))
	_check("notify: unknown owner hears nothing", not v.notify_for("nobody", {"base_id": Bases.HOME, "sid": sys}))
	# an event of a shipment entry whose owner is a base id goes through notify_audience
	_check("notify: shipment entry owned by the base", v.notify_for(OWNER, {"owner": Bases.HOME, "sid": other}))
	_check("notify: shipment entry owned by a faction is not a base", not v.notify_for(OWNER, {"owner": "cranefolk", "sid": other}))


# --- station menu: Economy tab and trade columns -------------------------------------------------------

func _test_menu(st: GameState, f: Dictionary) -> void:
	var sid := f["id"] as String
	var sys := f["sys"] as int
	var econ := st.sim.econ
	var site := econ.sites[sys] as EconSiteDef
	var entry := f["entry"] as Dictionary
	var tabs := StationMenu.tabs_for(entry, sid)
	_check("menu: Economy tab present while on, after Trade", tabs.has("Economy") and tabs.find("Economy") == tabs.find("Trade") + 2, str(tabs))
	_check("menu: the home station has no Economy tab", not StationMenu.tabs_for({}, "home").has("Economy"))
	# A hand-made inbound and outbound shipment, more than SHIPMENT_ROWS inbound.
	var other := (sys + 1) % st.galaxy.systems.size()
	var route: Array[int] = [other, sys]
	var route_out: Array[int] = [sys, other]
	econ.shipments.clear()
	for i in EconView.SHIPMENT_ROWS + 2:
		econ.shipments.append({"id": 900 + i, "item": Economy.STEEL, "units": 10.0 + i, "owner": "", "from_sid": other, "to_sid": sys,
			"route": route, "hop": 0, "enter": st.world_time, "leave": st.world_time + 100.0 + i * 60.0, "in": true, "roll": false})
	econ.shipments.append({"id": 990, "item": Economy.CRYSTAL, "units": 7.0, "owner": "", "from_sid": sys, "to_sid": other,
		"route": route_out, "hop": 0, "enter": st.world_time, "leave": st.world_time + 50.0, "in": true, "roll": false})
	# the site's shortage: empty one item
	var short_it := site.items()[0] as String
	econ.trade(sys, short_it, -econ.stock(sys, short_it), OWNER)
	var menu := StationMenu.new()
	root.add_child(menu)
	menu.state = st
	menu.ship = _ship()
	await _frames(2)
	menu.open_for(sid)
	await _frames(1)
	_check("menu: opening it recorded the dock in price_seen", st.price_seen.has(sid))
	# trade tab: Makes / Needs columns and stock bars
	menu._on_tab("Trade")
	await _frames(1)
	var body := menu._body
	var rows := _count(body, "Row_")
	var traded := Market.trades(entry, st).size()
	_check("trade tab: one row per traded item", rows == traded, "%d vs %d" % [rows, traded])
	var makes := 0
	var needs := 0
	var bars := 0
	for c in body.get_children():
		if not c.name.begins_with("Row_"):
			continue
		var tip := (c.get_node("Bar") as Control).tooltip_text if c.has_node("Bar") else ""
		if tip.contains("Makes"):
			makes += 1
		if tip.contains("Needs"):
			needs += 1
		if c.has_node("Bar"):
			bars += 1
	_check("trade tab: Makes cells match the site's made items", makes == _made_items(site).size(), "%d vs %d" % [makes, _made_items(site).size()])
	var eaten := 0
	for it in Economy.ITEMS:
		if site.eaten_rate(it) > 0.0 and Market.trades(entry, st).has(it):
			eaten += 1
	_check("trade tab: Needs cells match the site's eaten items traded here", needs == eaten, "%d vs %d" % [needs, eaten])
	_check("trade tab: a stock bar on every row", bars == traded, "%d vs %d" % [bars, traded])
	# Economy tab
	menu._on_tab("Economy")
	await _frames(1)
	var tab: Node = null
	for c in body.get_children():
		if c is EconomyTab:
			tab = c
	_check("economy tab: built", tab != null)
	if tab != null:
		_check("economy tab: one line row per site line", _count(tab, "Line_") == site.lines.size(), "%d vs %d" % [_count(tab, "Line_"), site.lines.size()])
		_check("economy tab: inbound rows capped at SHIPMENT_ROWS", _count(tab, "In_") == EconView.SHIPMENT_ROWS, str(_count(tab, "In_")))
		_check("economy tab: inbound 'and 2 more'", _all_text(tab).contains("and 2 more"))
		_check("economy tab: one outbound row", _count(tab, "Out_") == 1, str(_count(tab, "Out_")))
		_check("economy tab: the emptied item is listed as short", _count(tab, "Short_") == econ.short_items(sys).size() and tab.has_node("Short_%s" % short_it))
		var text := _all_text(tab)
		var want_eta := EconomyTab.eta_text(100.0 + st.galaxy.distance_ly(other, sys) * Tuning.g().econ_s_per_ly)
		_check("economy tab: ETA text of the soonest inbound (%s)" % want_eta, text.contains(want_eta), text)
		_check("economy tab: English headers", text.contains("Inbound") and text.contains("Outbound") and text.contains("Shortages"))
	var d := EconView.new(st)
	d.dock(OWNER, sid)
	var detail := d.site_detail(OWNER, sid)
	var eta0 := (detail["inbound"] as Array[Dictionary])[0]["eta_s"] as float
	var want := 100.0 + st.galaxy.distance_ly(other, sys) * Tuning.g().econ_s_per_ly
	_check("detail: soonest inbound ETA = rest of its hop + the lane to the destination", is_equal_approx(eta0, want), "%f vs %f" % [eta0, want])
	_check("detail: inbound sorted soonest first", eta0 <= ((detail["inbound"] as Array[Dictionary])[1]["eta_s"] as float))
	_check("detail: no detail without being there", EconView.new(st).site_detail(OWNER, sid).is_empty())
	menu.close()
	menu.queue_free()
	econ.shipments.clear()


# --- overlay data ----------------------------------------------------------------------------------------

func _test_overlay(st: GameState) -> void:
	var econ := st.sim.econ
	econ.shipments.clear()
	var sim := st.sim
	# two game hours of the real economy: flows on lanes (one hour is too short at the shipped stride 48, L6)
	for k in 720:
		econ.step(sim, {"now": float(k + 1) * 10.0 + 5.0, "home_offers": {}})
	st.world_time = econ.t
	var flows := econ.flows()
	_check("overlay: the economy produced flows to draw", flows.size() > 5, str(flows.size()))
	for s in st.galaxy.systems:
		st.visit(s.id)
	var v := EconView.new(st)
	var o := v.overlay(OWNER)
	var lanes := o["lanes"] as Array[Dictionary]
	var pairs := {}
	for fl in flows:
		pairs["%d-%d" % [fl["a"], fl["b"]]] = true
	_check("overlay: one lane row per lane with flow (all known)", lanes.size() == pairs.size(), "%d vs %d" % [lanes.size(), pairs.size()])
	var total := 0.0
	var by_group := 0.0
	for l in lanes:
		total += l["units_h"] as float
		for g: String in l["groups"] as Dictionary:
			by_group += (l["groups"] as Dictionary)[g] as float
			_check("overlay: group %s is a known group" % g, EconView.GROUP_ORDER.has(g))
	var flow_total := 0.0
	for fl in flows:
		flow_total += fl["units_h"] as float
	_check("overlay: lane units sum to the flows", is_equal_approx(total, flow_total) and is_equal_approx(by_group, flow_total))
	var short_sites := 0
	for sid: int in econ.sites:
		if sid < st.galaxy.systems.size() and not econ.short_items(sid).is_empty():
			short_sites += 1
	_check("overlay: one shortage marker per short visited site", (o["short"] as Array).size() == short_sites, "%d vs %d" % [(o["short"] as Array).size(), short_sites])
	_check("overlay: widths grow with the flow", EconView.route_width(100.0) > EconView.route_width(4.0) and EconView.route_width(4.0) > EconView.route_width(0.0)
		and EconView.route_width(1.0e9) <= 7.5)
	# Known systems only: a fresh state that visited nothing but home draws only lanes with a visited or two known ends.
	var fresh := _state()
	fresh.sim.econ.shipments.clear()
	for k in 360:
		fresh.sim.econ.step(fresh.sim, {"now": float(k + 1) * 10.0 + 5.0, "home_offers": {}})
	var fv := EconView.new(fresh)
	var known := {}
	for k in fresh.galaxy.known(fresh.visited):
		known[k] = true
	var seen := {}
	for x in fresh.visited:
		seen[x] = true
	var fo := fv.overlay(OWNER)
	var ok := true
	for l in fo["lanes"] as Array[Dictionary]:
		var a := l["a"] as int
		var b := l["b"] as int
		if not (seen.has(a) or seen.has(b) or (known.has(a) and known.has(b))):
			ok = false
	_check("overlay: only known lanes", ok)
	_check("overlay: fewer lanes than the galaxy-wide view", (fo["lanes"] as Array).size() < lanes.size(), "%d vs %d" % [(fo["lanes"] as Array).size(), lanes.size()])
	var markers_visited := true
	for sh in fo["short"] as Array[Dictionary]:
		if not seen.has(sh["sid"] as int):
			markers_visited = false
	_check("overlay: shortage markers only on visited systems", markers_visited)
	# Blocked lanes: two owners at war.
	var blocked := 0
	for l in st.galaxy.links:
		var oa := sim.owner(l["a"] as int)
		var ob := sim.owner(l["b"] as int)
		if oa != "" and ob != "" and oa != ob and sim.at_war(oa, ob) and not (Factions.get_def(oa) == null or Factions.get_def(ob) == null) \
				and not (Factions.get_def(oa).sim_role == "raider" or Factions.get_def(oa).hostile or Factions.get_def(ob).sim_role == "raider" or Factions.get_def(ob).hostile):
			blocked += 1
	_check("overlay: blocked lanes are the lanes between owners at war", (o["blocked"] as Array).size() == blocked, "%d vs %d" % [(o["blocked"] as Array).size(), blocked])
	# Map: button visibility and draw without errors.
	var map := GalaxyMap.new()
	root.add_child(map)
	map.state = st
	map.open()
	_check("map: Trade button visible while on", map._btn_trade.visible and map._btn_trade.text == "Trade: off")
	map.set_trade_overlay(true)
	_check("map: overlay on", map.trade_overlay and map._btn_trade.text == "Trade: on")
	_check("map: overlay data cached and equal to the view's", (map.trade_data()["lanes"] as Array).size() == lanes.size())
	Tuning.g().econ_enabled = false
	map._update_fronts_button()
	_check("map: button hidden when the economy goes off", not map._btn_trade.visible and map.trade_data().is_empty())
	Tuning.g().econ_enabled = true
	map.queue_free()


# --- inspector page --------------------------------------------------------------------------------------

func _test_page(st: GameState) -> void:
	var ids: Array[String] = []
	for e in InspectorPages.all():
		ids.append(e["id"] as String)
	_check("page: registered while on", ids.has("economy"), str(ids))
	_check("page: script exists", ResourceLoader.exists(InspectorPages.get_entry("economy").get("path", "") as String))
	var v := EconView.new(st)
	var rows := v.spectator_sites("short", false)
	_check("page data: one row per site", rows.size() == st.sim.econ.sites.size(), "%d vs %d" % [rows.size(), st.sim.econ.sites.size()])
	var sorted_ok := true
	for i in range(1, rows.size()):
		if (rows[i - 1]["short"] as int) < (rows[i]["short"] as int):
			sorted_ok = false
	_check("page data: sorted by shortage count, most first", sorted_ok)
	var by_name := v.spectator_sites("name", false)
	var name_ok := true
	for i in range(1, by_name.size()):
		if (by_name[i - 1]["name"] as String) > (by_name[i]["name"] as String):
			name_ok = false
	_check("page data: sorted by name", name_ok)
	var rev := v.spectator_sites("name", true)
	_check("page data: reversed", rev[0]["sid"] == by_name[by_name.size() - 1]["sid"])
	var pi := v.spectator_sites("pi", false)
	_check("page data: sorted by production index, lowest first", (pi[0]["pi"] as float) <= (pi[pi.size() - 1]["pi"] as float))
	var items := v.spectator_items()
	_check("page data: one row per item", items.size() == Economy.ITEMS.size())
	var made := 0.0
	for r in items:
		made += r["made_h"] as float
	_check("page data: something is made per hour", made > 0.0)
	var page := (load("res://src/inspector/economy/economy_page.gd") as GDScript).new() as InspectorPage
	root.add_child(page)
	var ctx := InspectorContext.new()
	page.ctx = ctx
	page.set("state_override", st)
	var panel := VBoxContainer.new()
	root.add_child(panel)
	page.build_ui(panel)
	page.enter()
	var site_table := _content_of(page).get_node("SiteTable") as GridContainer
	var item_table := _content_of(page).get_node("ItemTable") as GridContainer
	var shown := mini(rows.size(), 60)
	_check("page: site table has header + one row per site (cap 60)", site_table.get_child_count() == site_table.columns * (shown + 1), str(site_table.get_child_count()))
	_check("page: item table has header + one row per item", item_table.get_child_count() == item_table.columns * (Economy.ITEMS.size() + 1))
	_check("page: English headers", (site_table.get_child(0) as Label).text == "System" and (item_table.get_child(1) as Label).text == "Made/h")
	page.call("_set_sort", "name")
	var first := (_content_of(page).get_node("SiteTable").get_child(site_table.columns) as Label).text
	_check("page: sorting by name puts the first name on top", first == by_name[0]["name"], first)
	var off_page := (load("res://src/inspector/economy/economy_page.gd") as GDScript).new() as InspectorPage
	root.add_child(off_page)
	off_page.ctx = InspectorContext.new()
	var panel2 := VBoxContainer.new()
	root.add_child(panel2)
	off_page.build_ui(panel2)
	off_page.enter()
	_check("page: without a world it shows nothing and does not crash", _content_of(off_page).get_child_count() == 0)
	page.queue_free()
	panel.queue_free()
	off_page.queue_free()
	panel2.queue_free()
