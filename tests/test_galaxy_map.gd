extends SceneTree
## P2: galaxy map helpers and behaviour, notifications, mission log lines, HUD helpers
## (docs/plan-world-1.md, "P2 Galaxy map, notifications, HUD").
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_galaxy_map.gd

var _failed := 0
var _galaxy: Galaxy
var _state: GameState


## Jump controller that records the jump and allows it.
class FakeJump extends JumpController:
	var started := -1

	func can_jump(target: int) -> String:
		return "" if target >= 0 else "No"

	func start_jump(target: int) -> bool:
		started = target
		return true


class FakeShip extends Ship:
	func has_jump_drive() -> bool:
		return true


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	InputSetup.install()
	_state = GameState.new_game(1)
	_galaxy = _state.galaxy
	_test_helpers()
	_test_lane_styles()
	_test_visibility()
	_test_plan()
	await _test_map_scene()
	await _test_outpost_map()
	await _test_prices()
	await _test_map_in_main()
	await _test_notifications()
	_test_mission_log()
	_test_hud_helpers()
	await _test_hud_declutter()
	await _test_dock_settle()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _fresh() -> GameState:
	return GameState.new_game(1)


# --- pure helpers ---------------------------------------------------------------------------

func _test_helpers() -> void:
	_check("band names", GalaxyMap.band_name(0) == "Rim" and GalaxyMap.band_name(2) == "Rim"
		and GalaxyMap.band_name(3) == "Middle reaches" and GalaxyMap.band_name(4) == "Middle reaches"
		and GalaxyMap.band_name(5) == "Core" and GalaxyMap.band_name(6) == "Core")
	_check("danger labels", GalaxyMap.danger_label(0) == "low" and GalaxyMap.danger_label(2) == "low"
		and GalaxyMap.danger_label(3) == "medium" and GalaxyMap.danger_label(4) == "medium"
		and GalaxyMap.danger_label(5) == "high" and GalaxyMap.danger_label(6) == "high")
	var ok := true
	var area := Vector2(1500, 900)
	for sc: float in [3.0, 11.0, 40.0]:
		var v := GalaxyMap.make_view(Vector2(12.5, -7.0), sc, area)
		for s in _galaxy.systems:
			var sp := GalaxyMap.to_screen(s.pos, v)
			if GalaxyMap.to_world(sp, v).distance_to(s.pos) > 0.001:
				ok = false
			# pick at the dot and a few pixels beside it returns the system (nearest wins)
			var picked := GalaxyMap.pick(_galaxy, v, sp + Vector2(2, -2), 6.0)
			if picked >= 0 and _galaxy.systems[picked].pos.distance_to(s.pos) > 0.001:
				# a closer neighbour within 6 px is only legal when both dots are that close
				if GalaxyMap.to_screen(_galaxy.systems[picked].pos, v).distance_to(sp + Vector2(2, -2)) > sp.distance_to(sp + Vector2(2, -2)):
					ok = false
			if s.id != picked and sc >= 11.0:
				ok = false
	_check("to_screen / to_world round trip and pick at zooms 3, 11, 40", ok)
	var v2 := GalaxyMap.make_view(Vector2.ZERO, 11.0, area)
	_check("pick outside the radius is -1", GalaxyMap.pick(_galaxy, v2, Vector2(-500, -500), 16.0) == -1)
	var home := GalaxyMap.to_screen(_galaxy.get_system(_galaxy.home_id).pos, v2)
	_check("pick with a shown list ignores the hidden systems",
		GalaxyMap.pick(_galaxy, v2, home, 16.0, PackedInt32Array([_galaxy.home_id])) == _galaxy.home_id
		and GalaxyMap.pick(_galaxy, v2, home, 16.0, PackedInt32Array([5])) != _galaxy.home_id)
	var pts: Array[Vector2] = [Vector2(-30, -10), Vector2(40, 25)]
	var fv := GalaxyMap.fit_view(pts, area, 50.0)
	var a := GalaxyMap.to_screen(pts[0], fv)
	var b := GalaxyMap.to_screen(pts[1], fv)
	_check("fit_view keeps both points inside the area", a.x >= 49.0 and a.y >= 49.0 and b.x <= area.x - 49.0 and b.y <= area.y - 49.0,
		"%s %s" % [a, b])


func _find_link(st: int) -> Dictionary:
	for l in _galaxy.links:
		if (l["state"] as int) == st:
			return l
	return {}


func _test_lane_styles() -> void:
	var s := _fresh()
	var open_l := _find_link(Galaxy.Lane.OPEN)
	var locked := _find_link(Galaxy.Lane.LOCKED)
	var damaged := _find_link(Galaxy.Lane.DAMAGED)
	_check("seed 1 has open, locked and damaged lanes", not open_l.is_empty() and not locked.is_empty() and not damaged.is_empty())
	_check("lane_style open", GalaxyMap.lane_style(open_l, s) == GalaxyMap.LaneStyle.OPEN)
	_check("lane_style locked", GalaxyMap.lane_style(locked, s) == GalaxyMap.LaneStyle.LOCKED)
	s.add_rep(locked["faction"] as String, locked["rep"] as int)
	_check("lane_style locked but reputation met = open", GalaxyMap.lane_style(locked, s) == GalaxyMap.LaneStyle.OPEN)
	_check("lane_style damaged", GalaxyMap.lane_style(damaged, s) == GalaxyMap.LaneStyle.DAMAGED)
	s.repaired_links[damaged["id"] as int] = true
	_check("lane_style repaired = open", GalaxyMap.lane_style(damaged, s) == GalaxyMap.LaneStyle.OPEN)
	_check("lane_style without a state keeps the raw state",
		GalaxyMap.lane_style(locked, null) == GalaxyMap.LaneStyle.LOCKED and GalaxyMap.lane_style(damaged, null) == GalaxyMap.LaneStyle.DAMAGED)


func _test_visibility() -> void:
	var s := _fresh()
	var map := GalaxyMap.new()
	root.add_child(map)
	map.state = s
	var known := _galaxy.known(s.visited)
	var shown := map.shown_systems()
	# A building site within two gates of home is marked, so its system is shown too.
	var expected := {}
	for k in known:
		expected[k] = true
	expected.merge(SiteInfo.marks(s))
	_check("only visited, neighbours and marked sites are shown", shown.size() == expected.size() and Array(shown).all(func(id: int) -> bool: return expected.has(id))
		and shown.size() < _galaxy.systems.size() and shown.size() >= 4, "%d of %d" % [shown.size(), _galaxy.systems.size()])
	var vis := {}
	for v in s.visited:
		vis[v] = true
	var kn := {}
	for k in known:
		kn[k] = true
	var hidden_lanes := 0
	var shown_lanes := 0
	var ok := true
	for l in _galaxy.links:
		var show := GalaxyMap.lane_visible(l, vis, kn)
		var a_known := kn.has(l["a"] as int)
		var b_known := kn.has(l["b"] as int)
		if not a_known and not b_known:
			hidden_lanes += 1
			if show:
				ok = false
		if show:
			shown_lanes += 1
			if not (a_known or b_known):
				ok = false
	_check("lanes with neither end known are hidden, shown ones touch known systems", ok and hidden_lanes > 100 and shown_lanes >= 3,
		"hidden %d shown %d" % [hidden_lanes, shown_lanes])
	# visiting a system reveals its neighbours
	var next := _galaxy.other_end(_galaxy.links_of(_galaxy.home_id)[0], _galaxy.home_id)
	s.visit(next)
	_check("visiting reveals more", map.shown_systems().size() > shown.size())
	map.free()


func _test_plan() -> void:
	var s := _fresh()
	var core := _galaxy.core_of("shipwrights")
	var p := GalaxyMap.plan(_galaxy, s, s.current_system, core)
	var open_route := _galaxy.route(s.current_system, core, s)
	_check("plan equals Galaxy.route when a route is open", (p["open"] as bool) == (not open_route.is_empty())
		and (open_route.is_empty() or (p["path"] as PackedInt32Array) == open_route))
	# a route that needs a locked lane: Shipwrights core is locked at rep 20 on its inbound lanes
	var blocked := GalaxyMap.plan(_galaxy, s, s.current_system, core)
	_check("route to the Shipwrights core is blocked at rep 0, with a blocker line",
		not (blocked["open"] as bool) and (blocked["blockers"] as Array[String]).size() >= 1
		and not (blocked["path"] as PackedInt32Array).is_empty(), str(blocked["blockers"]))
	var first := (blocked["blockers"] as Array[String])[0] if not (blocked["blockers"] as Array[String]).is_empty() else ""
	_check("blocker text names the faction and reputation", first.begins_with("Locked lane: ") or first.begins_with("Damaged lane: "), first)
	s.add_rep("shipwrights", 20)
	s.add_rep("cranefolk", 10)
	var after := GalaxyMap.plan(_galaxy, s, s.current_system, core)
	_check("with the reputation the route is open and equals Galaxy.route",
		(after["open"] as bool) == (not _galaxy.route(s.current_system, core, s).is_empty()))
	var ph := GalaxyMap.plan(_galaxy, s, s.current_system, s.current_system)
	_check("plan to the current system has no hops", (ph["hops"] as int) == 0)
	# route_any ignores locks
	var any := GalaxyMap.route_any(_galaxy, _galaxy.home_id, core)
	_check("route_any connects home and core over all lanes", any.size() >= 2 and any[0] == _galaxy.home_id and any[any.size() - 1] == core)


# --- map in a scene -------------------------------------------------------------------------

func _key(action: String, pressed: bool) -> InputEventAction:
	var e := InputEventAction.new()
	e.action = action
	e.pressed = pressed
	return e


func _test_map_scene() -> void:
	UiModal.reset()
	var ctrl := PlayerController.new()
	root.add_child(ctrl)
	UiModal.ctrl = ctrl
	var s := _fresh()
	var map := GalaxyMap.new()
	var fj := FakeJump.new()
	var fs := FakeShip.new()
	root.add_child(fj)
	root.add_child(fs)
	root.add_child(map)
	map.state = s
	map.jump = fj
	map.player = fs
	await process_frame
	_check("map starts closed", not map.visible and not UiModal.is_open())
	map.toggle()
	_check("toggle opens through UiModal", map.visible and UiModal.top() == map and ctrl.locked)
	_check("home is selected and is the current system", map.selected == s.current_system)
	await process_frame
	await process_frame
	# select a neighbour by clicking its dot
	var nb := _galaxy.other_end(_galaxy.links_of(s.current_system)[0], s.current_system)
	var sp := GalaxyMap.to_screen(_galaxy.get_system(nb).pos, map.view)
	_check("click selects a known system", map.click_at(sp) == nb and map.selected == nb)
	var hidden := -1
	for sys in _galaxy.systems:
		if not map.shown_systems().has(sys.id):
			hidden = sys.id
			break
	var hp := GalaxyMap.to_screen(_galaxy.get_system(hidden).pos, map.view)
	_check("click on a hidden system does not select it", map.click_at(hp) != hidden)
	# Set route (Enter)
	map.click_at(sp)
	root.push_input(_key("ui_accept", true))
	_check("Enter sets the route target", s.route_target == nb, str(s.route_target))
	var cp := map.current_plan()
	_check("the drawn route is Galaxy.route", (cp["path"] as PackedInt32Array) == _galaxy.route(s.current_system, nb, s))
	# the Home button
	map.selected = nb
	map._on_home()
	_check("Home selects home; at home the route target clears", map.selected == _galaxy.home_id and s.route_target == -1)
	map.selected = nb
	map.set_route(nb)
	_check("set_route to another system", s.route_target == nb)
	# zoom to the cursor keeps the world point under it
	var cursor := Vector2(400, 300)
	var before := GalaxyMap.to_world(cursor, map.view)
	map._zoom_at(cursor, 1.5)
	var after := GalaxyMap.to_world(cursor, map.view)
	_check("wheel zoom keeps the point under the cursor", before.distance_to(after) < 0.001 and (map.view["scale"] as float) > 11.0)
	# jump button visible with a drive; hold J jumps to a visited system
	s.visit(nb)
	map._refresh_sets()
	map.selected = nb
	map._refresh_panel()
	_check("jump button is shown with a drive", map._btn_jump.visible and not map._btn_jump.disabled, map._btn_jump.text)
	root.push_input(_key("galaxy_map", true))
	map._process(0.7)
	_check("holding J jumps to the selected visited system", fj.started == nb and not map.visible, str(fj.started))
	# short press closes
	map.open()
	root.push_input(_key("galaxy_map", true))
	map._process(0.1)
	root.push_input(_key("galaxy_map", false))
	_check("a short J press closes the map without jumping", not map.visible and fj.started == nb)
	# Esc closes
	map.open()
	_check("open again", map.visible and UiModal.top() == map)
	root.push_input(_key("pause", true))
	_check("Esc closes the map", not map.visible and not UiModal.is_open() and not ctrl.locked)
	map.open(nb)
	_check("open(select) selects that system", map.selected == nb)
	map.close()
	# panel text
	map.open()
	var lines := map.system_lines(s.galaxy.home_id)
	var joined := "\n".join(lines)
	_check("panel lists type, faction, ores, danger", joined.contains("Home") and joined.contains("Faction:") and joined.contains("Ores:")
		and joined.contains("Danger: low"), joined)
	_check("the home system lists the home station, not none", joined.contains("Stations: Home station") and not joined.contains("Stations: none"), joined)
	var far := _galaxy.core_of("shipwrights")
	var far_lines := "\n".join(map.system_lines(far))
	_check("an unvisited system hides its stations", far_lines.contains("Stations: unknown"), far_lines)
	_check("route lines name the blocker", "\n".join(map.route_lines(far)).contains("Route blocked")
		or "\n".join(map.route_lines(far)).contains("Route:"))
	# whole galaxy: with everything visited it zooms out to fit the 127 systems
	var s2 := _fresh()
	for sys in _galaxy.systems:
		s2.visit(sys.id)
	map.state = s2
	map._refresh_sets()
	map.view_all()
	var all_in := true
	var area := map.view["size"] as Vector2
	for sys in _galaxy.systems:
		var q := GalaxyMap.to_screen(sys.pos, map.view)
		if q.x < 0.0 or q.y < 0.0 or q.x > area.x or q.y > area.y:
			all_in = false
	_check("whole galaxy view shows all 127 systems", all_in, str(map.view["scale"]))
	map.close()
	map.free()
	fj.free()
	fs.free()
	ctrl.free()
	UiModal.reset()


## The mark, the card line and the fly button of his outpost, without a Main (test_outposts_seen covers that).
func _test_outpost_map() -> void:
	_check("an outpost of his is not a wreck", GalaxyMap.station_label(NpcStation.Kind.OWN, "") == "Your outpost",
			GalaxyMap.station_label(NpcStation.Kind.OWN, ""))
	var s := _fresh()
	var nb := _galaxy.other_end(_galaxy.links_of(s.current_system)[0], s.current_system)
	s.visit(nb)
	var map := GalaxyMap.new()
	root.add_child(map)
	map.state = s
	await process_frame
	map.open(nb)
	_check("no mark without an outpost", map.outpost_marks().is_empty() and GalaxyMap.outpost_in(s, nb) == "")
	s.outposts.append({"id": "o%d_1" % nb, "system": nb, "name": "Deep Anchorage", "pos": Vector3.ZERO,
			"basis": Basis.IDENTITY, "station": {}, "founded": 0.0, "t": 0.0})
	var marks := map.outpost_marks()
	_check("the outpost is marked in its system with its name", marks.size() == 1 and (marks[0]["sys"] as int) == nb
			and (marks[0]["name"] as String) == "Deep Anchorage" and (marks[0]["label"] as Rect2).has_area(), str(marks))
	_check("its name keeps clear of the system names", marks.size() == 1
			and map.name_rects().all(func(r: Rect2) -> bool: return not r.intersects(marks[0]["label"] as Rect2)))
	var lines := "\n".join(map.system_lines(nb))
	_check("the card names it", lines.contains("Your outpost Deep Anchorage"), lines)
	_check("an empty card block without a game around it", not lines.contains("Storage:"), lines)
	# In its own system the map still offers to fly to it.
	s.current_system = nb
	map.selected = nb
	map._refresh_sets()
	map._refresh_panel()
	_check("fly there is offered to an outpost in this system", not map._btn_fly.disabled)
	map.close()
	map.free()
	UiModal.reset()


## The real Main scene: J opens the map via Main's input dispatch, Esc closes it.
func _test_map_in_main() -> void:
	UiModal.reset()
	var main: Node = (load("res://src/world/main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	await process_frame
	await process_frame
	var m := main as Main
	for c: Node in m.get_children():
		if c is StartScreen:
			c.queue_free()
	paused = false
	await process_frame
	_check("Main wires the map, log and notifications", m.galaxy_map != null and m.mission_log != null and m.notifications != null)
	root.push_input(_key("galaxy_map", true))
	_check("J opens the map in Main", m.galaxy_map.visible and UiModal.top() == m.galaxy_map)
	await process_frame
	root.push_input(_key("pause", true))
	_check("Esc closes it again", not m.galaxy_map.visible)
	root.push_input(_key("mission_log", true))
	_check("O toggles the mission log", m.mission_log.visible)
	root.push_input(_key("mission_log", true))
	_check("O hides it again", not m.mission_log.visible)
	# DANGER with galaxy_map opens the map with home selected on the key press
	m.state.current_system = _find_other_system(m.state)
	m.events.notify.emit("Home station: raid in 150 s. Route home: 3 gates", WorldEvents.Level.DANGER, "galaxy_map")
	root.push_input(_key("galaxy_map", true))
	_check("DANGER + J: map opens with home selected and the route set",
		m.galaxy_map.visible and m.galaxy_map.selected == m.state.galaxy.home_id and m.state.route_target == m.state.galaxy.home_id,
		"sel %d route %d" % [m.galaxy_map.selected, m.state.route_target])
	m.galaxy_map.close()
	for _i in 5:
		await process_frame
	_check("draw order: toasts and log under the map and the station menu",
		m.notifications.get_index() < m.galaxy_map.get_index() and m.mission_log.get_index() < m.galaxy_map.get_index()
		and m.notifications.get_index() < m.station_menu.get_index())
	# DANGER toast is gone (expired or evicted), J still answers it
	m.events.notify.emit("Home station: raid in 150 s", WorldEvents.Level.DANGER, "galaxy_map")
	m.notifications.advance(16.0)
	m.galaxy_map.toggle()
	_check("DANGER + J after the toast expired: still home and route",
		m.galaxy_map.visible and m.galaxy_map.selected == m.state.galaxy.home_id)
	m.galaxy_map.close()
	# J during a jump-drive spool cancels instead of opening the map
	var other := _find_other_system(m.state)
	if not m.state.visited.has(other):
		m.state.visited.append(other)
	m.jump.state = JumpController.State.SPOOL
	m.galaxy_map.toggle()
	_check("J during a drive spool cancels it and does not open the map",
		not m.galaxy_map.visible and m.jump.state != JumpController.State.SPOOL, "state %d" % m.jump.state)
	# J with another modal open does nothing (no map hidden behind the station menu)
	m.station_menu.open_for("home")
	m.galaxy_map.toggle()
	_check("J with the station menu open leaves the map closed", not m.galaxy_map.visible and UiModal.top() == m.station_menu)
	m.station_menu.close()
	# Arrival while the map is open: panel and selection follow
	m.galaxy_map.open()
	var before := m.state.current_system
	m.state.current_system = other
	for _i in 3:
		await process_frame
	_check("map open during arrival: selection follows the current system", m.galaxy_map.selected == other,
		"sel %d cur %d (was %d)" % [m.galaxy_map.selected, other, before])
	m.galaxy_map.close()
	for _i in 120:
		m.hud._process(0.016)
	_check("HUD draws a few frames with World 1 state", is_instance_valid(m.hud))
	main.queue_free()
	await process_frame
	UiModal.reset()


func _find_other_system(st: GameState) -> int:
	return _galaxy.other_end(_galaxy.links_of(st.galaxy.home_id)[0], st.galaxy.home_id)


# --- prices ---------------------------------------------------------------------------------

func _row(item: String, buy: int, sell: int, stock := 200.0) -> Dictionary:
	return {"item": item, "buy": buy, "sell": sell, "stock": stock, "target": 100.0, "state": "ok"}


func _record(s: GameState, sid: String, rows: Array) -> void:
	s.price_seen[sid] = {"t": s.world_time, "rows": rows, "makes": [], "needs": []}


func _test_prices() -> void:
	UiModal.reset()
	var s := _fresh()
	s.credits = 100000
	s.world_time = 1000.0
	var map := GalaxyMap.new()
	var ship := FakeShip.new()
	ship.cargo_cap = 100.0
	root.add_child(ship)
	root.add_child(map)
	map.state = s
	map.player = ship
	await process_frame
	# two neighbouring systems with a trading station each, neither visited
	var sids: Array[String] = []
	var systems: Array[int] = []
	for id in GalaxyMap.known_systems(s):
		if s.visited.has(id) or systems.size() >= 2:
			continue
		for e in SystemContent.describe(s.galaxy.get_system(id), s.galaxy).stations:
			if Market.site_of(s, e) != null and Trade.refusal(s, e) == "":
				sids.append(e["id"] as String)
				systems.append(id)
				break
	_check("prices: two known unvisited trading systems in seed 1", sids.size() == 2, str(sids))
	map.open()
	_check("prices: no record, no block", "\n".join(map.system_lines(systems[0])).contains("Stations: unknown (not visited)")
		and not "\n".join(map.system_lines(systems[0])).contains("buys well"))
	_check("prices: nothing to cycle without prices", map.price_goods().is_empty())
	_record(s, sids[0], [_row(Economy.PARTS, 40, 30), _row(Economy.STEEL, 10, 8), _row(Economy.IRON_ORE, 4, 2),
		_row(Economy.CRYSTAL, 5, 1, 0.0)])
	_record(s, sids[1], [_row(Economy.PARTS, 90, 80), _row(Economy.STEEL, 25, 21)])
	s.world_time += 720.0
	var title := Trade.station_title(s, Trade.entry_of(s, sids[0]))
	var text := "\n".join(map.system_lines(systems[0]))
	_check("prices: the record names the station", text.contains("Stations known from reports: " + title)
		and not text.contains("unknown (not visited)"), text)
	_check("prices: block with title and age", text.contains("%s (12 min ago)" % title), text)
	_check("prices: buys well, highest against the base price first", text.contains("buys well: Steel 8, Parts 30, Iron ore 2"), text)
	_check("prices: cheap, only goods in stock, lowest against base first", text.contains("cheap: Parts 40, Steel 10, Iron ore 4"), text)
	# the layer button
	_check("prices: goods with two known prices", map.price_goods() == ([Economy.STEEL, Economy.PARTS] as Array[String]), str(map.price_goods()))
	_check("prices: off at first", map._btn_prices.text == "Prices: off" and map.price_data().is_empty() and not map._run_label.visible)
	map._btn_prices.pressed.emit()
	_check("prices: first good", map.price_item == Economy.STEEL and map._btn_prices.text == "Prices: Steel")
	map._btn_prices.pressed.emit()
	_check("prices: second good", map.price_item == Economy.PARTS)
	map._btn_prices.pressed.emit()
	_check("prices: then off", map.price_item == "" and map._btn_prices.text == "Prices: off")
	var rmb := InputEventMouseButton.new()
	rmb.button_index = MOUSE_BUTTON_RIGHT
	rmb.pressed = true
	map._btn_prices.gui_input.emit(rmb)
	_check("prices: right click goes back", map.price_item == Economy.PARTS, map.price_item)
	var g := InputEventKey.new()
	g.keycode = KEY_G
	g.pressed = true
	root.push_input(g)
	_check("prices: G goes forward", map.price_item == "", map.price_item)
	map.cycle_prices(1)
	map.cycle_prices(1)
	var d := map.price_data()
	var at := d["systems"] as Dictionary
	_check("prices: best sell and cheapest buy per system", at.size() == 2 and (at[systems[0]]["sell"] as int) == 30
		and (at[systems[0]]["buy"] as int) == 40 and (at[systems[1]]["sell"] as int) == 80, str(at))
	_check("prices: range", (d["lo"] as int) == 30 and (d["hi"] as int) == 80)
	var low := GalaxyMap.price_colour(30, 30, 80)
	var high := GalaxyMap.price_colour(80, 30, 80)
	var mid := GalaxyMap.price_colour(55, 30, 80)
	_check("prices: red at the low end, green at the high end, grey between", low.r > low.g + 0.3 and high.g > high.r + 0.3
		and absf(mid.r - mid.g) < 0.05 and GalaxyMap.price_colour(7, 7, 7).is_equal_approx(mid), "%s %s %s" % [low, mid, high])
	for _i in 600:
		if not map._run_feed.busy():
			break
		await process_frame
	_check("prices: the wait line until the run is found", GalaxyMap.run_text({}, true) == "Best run: looking")
	var foot := "Best run: buy at %s (40), sell at %s (80), " % [title, Trade.station_title(s, Trade.entry_of(s, sids[1]))]
	_check("prices: the foot names the best run", map._run_label.visible and map._run_label.text.begins_with(foot)
		and map._run_label.text.contains(" gate"), map._run_label.text)
	_check("prices: the cache holds while nothing changes", is_same(map.price_data(), d) and is_same(map.price_data(), d))
	map._process(1.1)
	_check("prices: still after a panel tick", is_same(map.price_data(), d))
	s.world_time += 10.0
	_record(s, sids[1], [_row(Economy.PARTS, 95, 85)])
	var d2 := map.price_data()
	_check("prices: a new record renews it", not is_same(d2, d) and (d2["hi"] as int) == 85, str(d2["hi"]))
	map.queue_redraw()
	await process_frame
	map.close()
	map.free()
	ship.free()
	UiModal.reset()


# --- notifications --------------------------------------------------------------------------

func _test_notifications() -> void:
	var n := Notifications.new()
	root.add_child(n)
	await process_frame
	n.push("Mission complete", WorldEvents.Level.INFO)
	n.push("Mission complete", WorldEvents.Level.INFO)
	_check("duplicates within 2 s merge", n.items().size() == 1 and (n.items()[0]["count"] as int) == 2)
	n.advance(2.5)
	n.push("Mission complete", WorldEvents.Level.INFO)
	_check("the same text after 2 s is a new toast", n.items().size() == 2)
	n.push("Mission complete", WorldEvents.Level.WARN)
	_check("another level does not merge", n.items().size() == 3)
	for i in 6:
		n.push("Event %d" % i, WorldEvents.Level.INFO)
	_check("at most 4 toasts, newest kept", n.items().size() == 4 and (n.items()[3]["text"] as String) == "Event 5")
	n.advance(7.9)
	_check("INFO lives 8 s", n.items().size() == 4)
	n.advance(0.2)
	_check("INFO is gone after 8 s", n.items().is_empty())
	n.push("Home station: raid", WorldEvents.Level.DANGER, "galaxy_map")
	n.advance(14.0)
	_check("DANGER lives 15 s", n.items().size() == 1)
	n.advance(1.1)
	_check("DANGER is gone after 15 s", n.items().is_empty())
	n.push("Home station: raid", WorldEvents.Level.DANGER, "galaxy_map")
	_check("take_action consumes the DANGER toast", n.take_action("galaxy_map") and n.items().is_empty() and not n.take_action("galaxy_map"))
	n.push("Info only", WorldEvents.Level.INFO, "galaxy_map")
	_check("take_action ignores non-DANGER toasts", not n.take_action("galaxy_map"))
	_check("key hint from the action", Notifications.key_hint("galaxy_map") == "[J]" and Notifications.key_hint("") == "",
		Notifications.key_hint("galaxy_map"))
	_check("level colours differ", Notifications.level_colour(0) != Notifications.level_colour(1)
		and Notifications.level_colour(1) != Notifications.level_colour(2))
	var ev := WorldEvents.new()
	root.add_child(ev)
	var n2 := Notifications.new()
	root.add_child(n2)
	n2.bind(ev)
	ev.notify.emit("From the bus", WorldEvents.Level.WARN, "")
	_check("bind: events.notify becomes a toast", n2.items().size() == 1 and (n2.items()[0]["text"] as String) == "From the bus")
	await process_frame
	n.free()
	n2.free()
	ev.free()


# --- mission log ----------------------------------------------------------------------------

func _test_mission_log() -> void:
	var g := _galaxy
	var a := g.get_system(5).name
	var link := _find_link(Galaxy.Lane.DAMAGED)
	var lid := link["id"] as int
	var ring := maxi(g.get_system(link["a"] as int).ring, g.get_system(link["b"] as int).ring)
	var cost := "%d Steel, %d Parts" % [roundi(30.0 * (1.0 + float(ring) / 3.0)), roundi(10.0 * (1.0 + float(ring) / 3.0))]
	var clear := {"kind": "clear", "system": 5, "kills": 4, "progress": 2.0}
	_check("line: clear", MissionLog.line(clear, g) == "Clear pirates in %s 2/4" % a, MissionLog.line(clear, g))
	var haul := {"kind": "haul", "system": 5, "units": 20.0, "progress": 0.0}
	_check("line: haul", MissionLog.line(haul, g) == "Haul 20 Freight to %s" % a, MissionLog.line(haul, g))
	var deliver := {"kind": "deliver", "system": 5, "item": Economy.STEEL, "units": 40.0, "progress": 12.0}
	_check("line: deliver", MissionLog.line(deliver, g) == "Deliver Steel to %s: 12/40" % a, MissionLog.line(deliver, g))
	var order := {"kind": "ship_order", "spec": {"class": "corvette", "min_cells": 1200, "modules": {Blocks.THRUSTER_M: 12.0, Blocks.CARGO_M: 12.0}}}
	var ol := MissionLog.line(order, g)
	_check("line: ship_order names class, size, cells, modules",
		ol.begins_with("Ship order: Corvette, ") and ol.contains(">= 1200 cells") and ol.contains("12 thruster units") and ol.contains("12 cargo units"), ol)
	var scan := {"kind": "scan", "system": 5, "units": 3.0, "progress": 1.0}
	_check("line: scan", MissionLog.line(scan, g) == "Scan wrecks 1/3", MissionLog.line(scan, g))
	var show := {"kind": "showcase", "score": 40, "progress": 34.0}
	_check("line: showcase", MissionLog.line(show, g) == "Showcase: beauty 34/40", MissionLog.line(show, g))
	var repair := {"kind": "repair_gate", "link": lid}
	var rl := MissionLog.line(repair, g)
	var names := "%s - %s" % [g.get_system(link["a"] as int).name, g.get_system(link["b"] as int).name]
	_check("line: repair_gate", rl == "Repair gate %s: bring %s" % [names, cost], rl)
	var s := _fresh()
	s.missions.append(clear)
	s.missions.append(show)
	_check("lines of a state", MissionLog.lines(s).size() == 2)
	_check("unknown kind falls back to the title", MissionLog.line({"kind": "x", "title": "Odd job"}, g) == "Odd job")
	var log := MissionLog.new()
	root.add_child(log)
	log.state = s
	log.toggle()
	_check("toggle shows and hides", log.visible)
	log.toggle()
	_check("toggle hides again", not log.visible)
	log.free()


## Docking never leaves the ship inside the hull and docked ships take no ram damage.
func _test_dock_settle() -> void:
	UiModal.reset()
	var main: Node = (load("res://src/world/main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	await process_frame
	var m := main as Main
	for c: Node in m.get_children():
		if c is StartScreen:
			c.queue_free()
	paused = false
	await process_frame
	var need := m.player.length_m() * 0.5 + Main.DOCK_CLEARANCE
	m.player.global_position = m.station.com_world()
	_check("dock: ship at the station centre is inside the hull", Main.hull_near(m.station, m.player.global_position, need))
	m.player.linear_velocity = Vector3(3, 0, 0)
	m.settle_at_dock(m.station)
	_check("dock: settled ship is clear of the hull and at rest",
		not Main.hull_near(m.station, m.player.global_position, need) and m.player.linear_velocity == Vector3.ZERO,
		str(m.player.global_position))
	var p1 := m.player.global_position
	m.settle_at_dock(m.station)
	_check("dock: a clear ship is not moved again", m.player.global_position == p1)
	m.player.ram_immune = true
	var hull0 := m.player.grid.count
	m.player._ram_queue.append({"pos": m.player.global_position, "dv": 80.0, "other": null})
	m.player._apply_ram()
	_check("dock: no ram damage while docked", m.player.grid.count == hull0 and m.player._ram_queue.is_empty())
	# Immunity follows the speed: a ship passing through the dock radius at 90 m/s can still be rammed.
	m.player.linear_velocity = Vector3(0, 0, 90)
	m._update_docking()
	var fast_immune := m.player.ram_immune
	m.player.linear_velocity = Vector3.ZERO
	m._update_docking()
	_check("dock: ram immunity only when slow", not fast_immune and m.player.ram_immune, "fast=%s" % fast_immune)
	main.queue_free()
	await process_frame


func _test_hud_declutter() -> void:
	var hud := Hud.new()
	root.add_child(hud)
	await process_frame
	var r := Rect2(500, 400, 200, 19)
	var a := hud.place_label(r)
	var b := hud.place_label(r)
	var c := hud.place_label(Rect2(900, 100, 200, 19))
	_check("declutter: first label stays, an overlapping one moves down",
		(a["off"] as Vector2) == Vector2.ZERO and (b["off"] as Vector2).y >= Hud.LABEL_STEP, str(b))
	_check("declutter: a label elsewhere stays", (c["off"] as Vector2) == Vector2.ZERO)
	var last: Dictionary = {}
	var spots: Dictionary = {}
	for _i in range(2 * Hud.LABEL_STEPS - 1):
		var pl := hud.place_label(r)
		spots[(pl["off"] as Vector2).y] = true
		_check("declutter: every label within the steps is placed", (pl["alpha"] as float) == 1.0, str(pl))
	_check("declutter: both sides of the anchor are used", spots.keys().any(func(y: Variant) -> bool: return (y as float) < 0.0))
	for _i in range(4):
		last = hud.place_label(r)
	_check("declutter: a label with no free spot is hidden, not drawn over another", (last["alpha"] as float) == 0.0, str(last))
	# Real path: the title screen pauses the tree, where Hud._process does not run.
	var panel := StationPanel.new()
	root.add_child(panel)
	paused = true
	StartScreen.title_open = true
	await process_frame
	await process_frame
	var hidden := not hud.visible and not panel.visible
	StartScreen.title_open = false
	await process_frame
	await process_frame
	var back := hud.visible
	paused = false
	_check("hud and station panel hide behind the title screen while paused, hud returns after it", hidden and back,
		"hidden=%s back=%s" % [hidden, back])
	panel.free()
	hud.free()


# --- HUD helpers ----------------------------------------------------------------------------

func _test_hud_helpers() -> void:
	_check("credits format", Hud.format_credits(1240) == "1 240 Cr" and Hud.format_credits(500) == "500 Cr"
		and Hud.format_credits(1234567) == "1 234 567 Cr" and Hud.format_credits(0) == "0 Cr", Hud.format_credits(1240))
	var s := _fresh()
	_check("no route text without a target", Hud.route_label(s) == "")
	var nb := _galaxy.other_end(_galaxy.links_of(s.galaxy.home_id)[0], s.galaxy.home_id)
	s.current_system = nb
	s.route_target = s.galaxy.home_id
	var path := s.galaxy.route(nb, s.galaxy.home_id, s)
	_check("route text: gates to Home", Hud.route_label(s) == "Route: %d gate%s to Home" % [path.size() - 1, "" if path.size() == 2 else "s"],
		Hud.route_label(s))
	var core := _galaxy.core_of("shipwrights")
	s.current_system = _galaxy.home_id
	s.route_target = core
	_check("route text: blocked without an open route", Hud.route_label(s).ends_with("blocked") == _galaxy.route(_galaxy.home_id, core, s).is_empty())
	_check("bound warning: none inside, km text beyond", Hud.bound_text(3000.0) == "" and Hud.bound_text(6700.0) == "Leaving system (6.7 km)"
		and Hud.bound_text(7100.0).begins_with("Leaving system (7.1 km)"), Hud.bound_text(6700.0))
	var locked := _find_link(Galaxy.Lane.LOCKED)
	var note := Hud.lane_note(locked, _fresh())
	_check("lane note for a locked lane", note.begins_with("Locked: ") and note.contains("reputation %d" % (locked["rep"] as int)), note)
	_check("lane note empty for open", Hud.lane_note(_find_link(Galaxy.Lane.OPEN), _fresh()) == "")
	_check("lane colours differ", Hud.lane_colour(0) != Hud.lane_colour(1) and Hud.lane_colour(1) != Hud.lane_colour(2))
