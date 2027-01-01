class_name StationMenu
extends Control
## Menu of the station the player is docked at (T): trade, shipyard, missions, blueprints, scan data, cargo
## (docs/plan-world-1.md, P4). A UiModal; built in code and rebuilt after every action. English only.

const COL_DIM := Color(0.85, 0.93, 1.0, 0.65)
const COL_GOOD := Color(0.5, 1.0, 0.6)
const COL_BAD := Color(1.0, 0.75, 0.3)
const COL_WARN := Color(1.0, 0.45, 0.35)
const STANDING_NAME: Array[String] = ["Hostile", "Neutral", "Friendly", "Allied"]
## Read-only tab at every NPC station with services (docs/plan-faction-sim.md, Player-facing).
const SITUATION_TAB := "Situation"
const ECONOMY_TAB := "Economy"
## Where goods sell best and which run pays (MarketTab), right after Trade, at home after Cargo; economy only.
const MARKET_TAB := "Market"
## Parts with tiers: fit, buy, make (PartsTab); at home and where a shelf stands.
const PARTS_TAB := "Parts"
## His own ships, hulls for sale and the yard at home (ShipsTab).
const SHIPS_TAB := "Ships"
## His great works (`WorksPage`), at his own stations.
const WORKS_TAB := "Great works"
const EXCHANGE_TAB := "Exchange"
## Home tab with the build contracts (docs/plan-builder-1.md, P3b).
const CONTRACTS_TAB := "Contracts"
## Mission kinds that come from the situation (F4); the Situation tab lists their offers.
const SITUATION_KINDS: Array[String] = ["defend", "resupply", "supply", "escort", "strike"]
const EVENT_HOPS := 3
## Commands that take the optional `station` argument.
const AT_STATION: Array[String] = ["sell", "buy", "repair", "buy_kit", "buy_blueprint", "sell_scans", "accept_mission", "item_buy", "item_sell",
	"plan_buy", "board_ship", "bring_ship", "sell_ship", "buy_hull", "hire_captain"]
## Stock, prices and offers move while the menu is open: look again this often.
const REFRESH_S := 1.0
## Trade and Market build a few hundred controls to compare with what is shown: less often, prices move slowly.
const REFRESH_SLOW_S := 3.0
## Width of the Trade tab's "Best elsewhere" column.
const ELSEWHERE_W := 230.0
const SELL_ALL_W := 80.0
const W := 1000.0
const H := 640.0
## The Ships tab is a list, a model and a sheet side by side: wider while it is open.
const SHIPS_W := 1440.0
const SHIPS_H := 860.0

## Explicit context for tests; empty fields are taken from Main when the menu sits under it.
var state: GameState
var ship: Ship
var home: Station
var board: MissionBoard

var _station_id := ""
var _entry: Dictionary = {}
var _foot: Label
var _info: SystemInfo
var _tab := ""
var _msg := ""
var _msg_bad := false
var _picking := 0
## Contract id whose blueprint picker is open ("" = the contract list).
var _contract_pick := ""
var _panel: PanelContainer
var _header: Label
var _name_edit: LineEdit
var _name_ok: Button
var _name_cancel: Button
var _name_button: Button
var _naming := false
var _take_down := false   # "Take down" was pressed: the outpost menu asks once more
var _tabs: HBoxContainer
var _msg_label: Label
var _body: VBoxContainer
var _built := false
var _events: WorldEvents
var _view_cache: EconView
## View, selection, filters and scroll positions of the Parts tab, kept while the menu is open.
var _parts_memory: Dictionary = {}
## Kept for the Market tab across its rebuilds (`MarketTab.build`).
var _market_memory: Dictionary = {}
var _works_view: Dictionary = {}
var _exchange_view: Dictionary = {}
var _refresh_t := 0.0
## The two numbers of a house rule that is not set yet: item -> {"above", "price"}.
var _rule_draft := {}


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fit()
	if is_inside_tree() and get_viewport() != null:
		get_viewport().size_changed.connect(_fit)
	_hook_econ_events.call_deferred()


func _fit() -> void:
	if get_viewport() != null:
		size = get_viewport_rect().size
	if _panel != null:
		_panel.position = ((size - _panel.size) * 0.5).max(Vector2.ZERO)


# --- context -------------------------------------------------------------------------------------

func _find_main() -> Main:
	var n: Node = self
	while n != null:
		if n is Main:
			return n as Main
		n = n.get_parent()
	return null


## The home station or one of his outposts.
static func _own(station_id: String) -> bool:
	return station_id == "home" or Outposts.is_id(station_id)


## Sets `home` to the own station the menu is open at, the home one elsewhere. An outpost's body is another after its
## blocks were packed, and gone after a raid took it.
func _point_home() -> void:
	var m := _find_main()
	if m != null:
		home = m.own_station(_station_id) if Outposts.is_id(_station_id) else m.station


func _resolve() -> bool:
	var m := _find_main()
	if m != null:
		if state == null:
			state = m.state
		if ship == null or not is_instance_valid(ship):
			ship = m.player
		if home == null or not is_instance_valid(home):
			home = m.station
		if board == null:
			board = m.missions
		_events = m.events
	return state != null and ship != null


## Services (tabs) of a station entry; "home" is the player's own station. Same table as the plan, computed
## from the entry so the menu works without the station node.
static func tabs_for(entry: Dictionary, station_id: String, with_port := false) -> PackedStringArray:
	var out := PackedStringArray()
	if station_id == "home":
		out.append("Cargo")
		if Tuning.g().econ_enabled:
			out.append(MARKET_TAB)
		out.append(PARTS_TAB)
		out.append("Production")
		if with_port:
			out.append("Port")
		out.append(CONTRACTS_TAB)
		return out
	if Outposts.is_id(station_id):   # his outpost: no market and no contracts
		out.append_array(["Cargo", PARTS_TAB, "Production"])
		return out
	var K := NpcStation.Kind
	var k := entry.get("kind", -1) as int
	var large := (entry.get("size", 0) as int) >= 1
	match k:
		K.TRADE_POST:
			out.append("Trade")
		K.SHIPYARD:
			out.append("Shipyard")
			out.append("Trade")
		K.OUTPOST:
			out.append("Missions")
			out.append("Blueprints")
			if large:
				out.append("Trade")
	if Tuning.g().econ_enabled and out.has("Trade"):
		out.insert(out.find("Trade") + 1, MARKET_TAB)
		out.append(ECONOMY_TAB)
	if ItemShop.open(entry):
		out.append(PARTS_TAB)
	if Trade.buys_scan_data(entry):
		out.append("Scan data")
	if not out.is_empty():
		out.append(SITUATION_TAB)
	return out


## The tabs of this station in this game: `tabs_for` plus Ships at home, where hulls are sold, where captains are
## for hire, and everywhere once he owns another ship, so that he can have it brought to any dock.
func _tabs_here(station_id: String) -> PackedStringArray:
	var m := _find_main()
	var out := tabs_for(_entry, station_id, PortTab.available(m))
	if ShipsTab.available(m) and (_own(station_id) or HullMarket.open(_entry) or not Hangar.all(state).is_empty()
			or Captains.hires_here(_entry) or not state.captains.is_empty()):
		out.insert(out.find(PARTS_TAB) + 1 if out.has(PARTS_TAB) else out.size(), SHIPS_TAB)
	if _own(station_id) and m != null and m.works != null and ShipCommands.refusal(m) == "":
		out.append(WORKS_TAB)
	if station_id == "home" and m != null and Exchange.stands(m.state) and ShipCommands.refusal(m) == "":
		out.append(EXCHANGE_TAB)
	return out


## True when he holds goods this station buys and none of its jobs asks for: then it opens where he sells them.
func _brings_goods() -> bool:
	if ship == null or _entry.is_empty():
		return false
	for m: Dictionary in state.missions:
		if ["deliver", "resupply", "supply"].has(m.get("kind", "")) and m.get("station", "") == _station_id \
				and ship.hold_units(m.get("item", "") as String) >= 1.0:
			return false
	for item in Market.trades(_entry, state):
		var held := floorf(ship.hold_units(item))
		if held >= 1.0 and Trade.sell_problem(state, ship, _entry, _info, item, held) == "":
			return true
	return false


func open_for(station_id: String) -> void:
	_naming = false
	if not _resolve():
		return
	_station_id = station_id
	_point_home()
	if Outposts.is_id(station_id) and (home == null or not is_instance_valid(home)):
		return
	_entry = {}
	_info = null
	if station_id != "home":
		_entry = Trade.entry_of(state, station_id)
		var sys := Trade.system_of(station_id)
		if sys >= 0 and sys < state.galaxy.systems.size():
			_info = state.galaxy.get_system(sys)
		if _entry.is_empty() or _info == null:
			return
	if not _built:
		_build()
	_foot.text = InputSetup.expand("{station_menu} or {pause}: close")
	if _events != null and not _events.undocked.is_connected(_on_undocked):
		_events.undocked.connect(_on_undocked)
	_view_cache = null
	_take_down = false
	if not _own(station_id):
		_view()   # creates the view and docks the owner in it: price_seen is written on dock
	var tabs := _tabs_here(station_id)
	_tab = tabs[0] if not tabs.is_empty() else ""
	if tabs.has("Trade") and _brings_goods():
		_tab = "Trade"
	_picking = 0
	_contract_pick = ""
	_parts_memory = {}
	_market_memory = {}
	_works_view = {}
	_exchange_view = {}
	_rule_draft = {}
	_msg = ""
	if _body.has_meta(ShipsTab.VIEW_KEY):
		_body.remove_meta(ShipsTab.VIEW_KEY)   # the Ships tab starts over at every docking
	visible = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	UiModal.open(self)
	_refresh()


func close() -> void:
	if not visible:
		return
	visible = false
	_view_cache = null
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	UiModal.close(self)


func is_open() -> bool:
	return visible


func _on_undocked(id: String) -> void:
	if visible and id == _station_id:
		close()


func _process(delta: float) -> void:
	if not visible:
		return
	_refresh_t += delta
	# Not under a held button: the row would be gone before the click lands.
	var every := REFRESH_SLOW_S if _tab == "Trade" or _tab == MARKET_TAB else REFRESH_S
	if _refresh_t >= every and not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		_refresh_t = 0.0
		_refresh_live()


## Brings the open tab up to date without moving it: rows are only replaced when something in them changed.
func _refresh_live() -> void:
	# The blueprint pickers read every saved file and change only by the player's own hand.
	if not _built or _picking != 0 or _contract_pick != "":
		return
	if Outposts.is_id(_station_id):
		var was := home
		_point_home()
		if home == null:
			close()
			return
		if home != was:
			_refresh()
			return
	_head()
	for c in _body.get_children():
		if c is ProductionTab:
			(c as ProductionTab).update_rows()
			return
		if c is PortTab:
			(c as PortTab).update_rows()
			return
		if c is PartsTab:
			(c as PartsTab).update_rows()
			return
		if c is ShipsTab:
			(c as ShipsTab).update_rows()
			return
		if c is WorksPage:
			(c as WorksPage).update_rows()
			return
		if c is ExchangePage:
			(c as ExchangePage).update_rows()
			return
	# Not while a number of a house rule is being typed: the field would be gone.
	var focus := get_viewport().gui_get_focus_owner()
	if focus is LineEdit and (focus as LineEdit).is_editing() and _body.is_ancestor_of(focus):
		return
	var shown := _body
	var fresh := VBoxContainer.new()
	_body = fresh
	_fill_body()
	_body = shown
	if _signature(fresh) != _signature(shown):
		for c in shown.get_children():
			shown.remove_child(c)
			c.queue_free()
		for c in fresh.get_children():
			fresh.remove_child(c)
			shown.add_child(c)
	fresh.free()


static func _signature(n: Node) -> String:
	var out := ""
	if n is Label:
		out = (n as Label).text
	elif n is Button:
		out = "%s %s" % [(n as Button).text, (n as Button).disabled]
	for c in n.get_children():
		out += "|" + _signature(c)
	return out


func _input(event: InputEvent) -> void:
	if visible and event.is_action_pressed("pause"):
		close()
		get_viewport().set_input_as_handled()


# --- layout --------------------------------------------------------------------------------------

func _build() -> void:
	_built = true
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.55)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(dim)
	_panel = PanelContainer.new()
	_panel.custom_minimum_size = Vector2(W, H)
	_panel.size = Vector2(W, H)
	# Labels of the world behind it must not mix with the lists.
	var back := StyleBoxFlat.new()
	back.bg_color = Color(0.045, 0.055, 0.075, 0.94)
	back.set_corner_radius_all(4)
	back.set_content_margin_all(8)
	_panel.add_theme_stylebox_override("panel", back)
	add_child(_panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	_panel.add_child(box)
	var head := HBoxContainer.new()
	box.add_child(head)
	_header = Label.new()
	_header.add_theme_font_size_override("font_size", 20)
	_header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(_header)
	_build_station_name(head)
	_tabs = HBoxContainer.new()
	box.add_child(_tabs)
	_msg_label = Label.new()
	box.add_child(_msg_label)
	var sc := ScrollContainer.new()
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	box.add_child(sc)
	_body = VBoxContainer.new()
	_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body.size_flags_vertical = Control.SIZE_EXPAND_FILL   # for a tab with scrolling columns of its own (Parts)
	_body.add_theme_constant_override("separation", 4)
	sc.add_child(_body)
	_foot = Label.new()
	_foot.modulate = COL_DIM
	box.add_child(_foot)
	_fit()


func _label(text: String, width := 0.0, col := Color(1, 1, 1)) -> Label:
	var l := Label.new()
	l.text = text
	if width > 0.0:
		l.custom_minimum_size.x = width
	l.modulate = col
	return l


func _btn(text: String, cb: Callable, enabled := true) -> Button:
	var b := Button.new()
	b.text = text
	b.disabled = not enabled
	b.pressed.connect(cb)
	return b


func _say(text: String, bad := false) -> void:
	_msg = text
	_msg_bad = bad


func _refresh() -> void:
	if not _built:
		return
	if Outposts.is_id(_station_id):
		_point_home()
		if home == null:   # packed up
			close()
			return
	_size_panel()
	_head()
	for c in _tabs.get_children():
		c.queue_free()
	var tabs := _tabs_here(_station_id)
	for t in tabs:
		var b := _btn(t, _on_tab.bind(t))
		b.toggle_mode = true
		b.button_pressed = (t == _tab)
		_tabs.add_child(b)
	_msg_label.text = _msg
	_msg_label.modulate = COL_BAD if _msg_bad else COL_GOOD
	for c in _body.get_children():
		c.queue_free()
		_body.remove_child(c)
	_fill_body()


func _size_panel() -> void:
	var want := Vector2(W, H)
	if size.x > 0.0:   # one size for every tab, that of the widest: the tab bar never moves under the mouse
		want = Vector2(clampf(size.x - 80.0, W, SHIPS_W), clampf(size.y - 80.0, H, SHIPS_H))
	_panel.custom_minimum_size = want
	_panel.size = want
	_fit()


func _fill_body() -> void:
	var tabs := _tabs_here(_station_id)
	_build_fines()   # above the refusal: a Salvager station that will not deal with him still takes its own fine
	if _station_id != "home" and Trade.refusal(state, _entry) != "":
		_body.add_child(_label("Docking refused: the %s will not deal with you." % Trade.faction_name(_entry["faction"] as String), 0.0, COL_WARN))
		return
	if tabs.is_empty():
		_body.add_child(_label("Nothing to do here.", 0.0, COL_DIM))
		return
	match _tab:
		"Trade":
			_build_trade()
		"Shipyard":
			_build_shipyard()
		"Missions":
			_build_missions()
		"Blueprints":
			_build_blueprints()
		"Scan data":
			_build_scan()
		"Cargo":
			_build_cargo()
		"Market":
			MarketTab.build(_body, _view(), Bases.LOCAL_OWNER, ship, home if _station_id == "home" else null, _submit, _done,
				_set_route, _market_memory)
		PARTS_TAB:
			_parts_memory["outpost"] = Outposts.is_id(_station_id)
			PartsTab.build(_body, state, ship, home if _own(_station_id) else null, {} if _own(_station_id) else _entry, _submit, _done,
				_parts_memory)
		SHIPS_TAB:
			ShipsTab.build(_body, _find_main(), state, ship, _station_id, {} if _own(_station_id) else _entry, _submit, _done)
		WORKS_TAB:
			WorksPage.build(_body, _find_main(), _submit, _done, close, _works_view,
				_send_captain if ShipsTab.available(_find_main()) else Callable())
		EXCHANGE_TAB:
			ExchangePage.build(_body, _find_main(), _submit, _done, _exchange_view)
		"Production":
			ProductionTab.build(_body, home, _find_main(), _say)
		"Port":
			PortTab.build(_body, home, _find_main(), _say)
		"Contracts":
			_build_contracts()
		"Economy":
			EconomyTab.build(_body, _view(), Bases.LOCAL_OWNER, _station_id)
		"Situation":
			_build_situation()


## The economy view of the open menu; the owner counts as docked while the menu is open (set in `open_for`).
func _view() -> EconView:
	if _view_cache == null:
		var m := _find_main()
		_view_cache = EconView.of(m) if m != null else EconView.new(state, null)
		if state != null and _view_cache.state == null:
			_view_cache.state = state
		if _station_id != "" and _station_id != "home":
			_view_cache.dock(Bases.LOCAL_OWNER, _station_id)
	return _view_cache


## Records what the player sees of a system's stations when he enters or leaves it (EconView.note_system).
func _hook_econ_events() -> void:
	var m := _find_main()
	if m == null or m.events == null:
		return
	if not m.events.system_entered.is_connected(_on_system_moved):
		m.events.system_entered.connect(_on_system_moved)
		m.events.system_left.connect(_on_system_moved)


func _on_system_moved(system_id: int) -> void:
	var m := _find_main()
	if m != null and m.state != null:
		EconView.of(m).note_system(Bases.LOCAL_OWNER, system_id)


## The HUD route, as the galaxy map's "Set route" writes it (the current system clears it).
func _set_route(system_id: int) -> void:
	var m := _find_main()
	if m != null and m.galaxy_map != null and m.galaxy_map.state == state:
		m.galaxy_map.set_route(system_id)
	else:
		state.route_target = -1 if system_id == state.current_system else system_id


## "Hold 120 / 450   Ore 0 / 1800": goods and mined ore have holds of their own; one plain count while unlimited.
func _hold_text() -> String:
	if ship.cargo_cap >= Tuning.UNLIMITED:
		return "Hold %d" % roundi(ship.cargo_used())
	return "Hold %d / %d   Ore %d / %d" % [roundi(ship.goods_used()), roundi(ship.cargo_cap), roundi(ship.ore_used()), roundi(ship.ore_cap)]


## His station's name is edited in the head itself. Built once: the refresh of the head must not take a field being typed in.
func _build_station_name(head: HBoxContainer) -> void:
	_name_edit = LineEdit.new()
	_name_edit.name = "StationNameEdit"
	_name_edit.max_length = GameState.HOME_NAME_MAX
	_name_edit.placeholder_text = "Station name"
	_name_edit.custom_minimum_size.x = 320.0
	_name_edit.text_submitted.connect(func(_text: String) -> void: _rename_station())
	head.add_child(_name_edit)
	_name_ok = _btn("OK", _rename_station)
	head.add_child(_name_ok)
	_name_cancel = _btn("Cancel", func() -> void:
		_naming = false
		_head())
	head.add_child(_name_cancel)
	_name_button = _btn("Rename", func() -> void:
		_naming = true
		var outpost := Outposts.is_id(_station_id)
		_name_edit.max_length = Outposts.NAME_MAX if outpost else GameState.HOME_NAME_MAX
		_name_edit.text = _entry_name() if outpost else state.home_name
		_head()
		_name_edit.grab_focus())
	_name_button.name = "StationRename"
	head.add_child(_name_button)


## The name of the outpost the menu is open at.
func _entry_name() -> String:
	return Outposts.entry(state, _station_id).get("name", "Outpost") as String


func _rename_station() -> void:
	_naming = false
	var called := _name_edit.text.strip_edges()
	if Outposts.is_id(_station_id):
		var done := _submit("rename_outpost", {"id": _station_id, "name": called})
		_done("The outpost is now %s." % called if done.ok else done.reason, not done.ok)
		return
	var r := _submit("rename_station", {"name": called})
	if r.ok:
		_done("The station has no name now." if called == "" else "The station is now %s." % called)
	else:
		_done(r.reason, true)


func _head() -> void:
	var own := _own(_station_id)
	_naming = _naming and own
	_name_edit.visible = _naming
	_name_ok.visible = _naming
	_name_cancel.visible = _naming
	_name_button.visible = own and not _naming and ShipCommands.refusal(_find_main()) == ""
	if own:
		var title := state.home_title() if _station_id == "home" else _entry_name()
		_header.text = "%s   |   %d Cr   |   %s" % [title, state.credits, _hold_text()]
		return
	var fid := _entry["faction"] as String
	var st := STANDING_NAME[state.standing(fid)] if fid != "" else "Independent"
	var fname := Trade.faction_name(fid) if fid != "" else "Independent"
	var rep := " (%d)" % state.rep(fid) if fid != "" else ""
	_header.text = "%s   |   %s: %s%s   |   %d Cr   |   %s" % [Trade.station_title(state, _entry), fname, st, rep, state.credits, _hold_text()]


func _on_tab(t: String) -> void:
	_tab = t
	_take_down = false
	_picking = 0
	_contract_pick = ""
	_refresh()


## The captains page with an order to the great work `work` filled in.
func _send_captain(work: String) -> void:
	_body.set_meta(ShipsTab.VIEW_KEY, {"sub": ShipsTab.CREW, "crew": {"order_to": work}})
	_on_tab(SHIPS_TAB)


## Salvager stations take the fines of every faction that hunts him for a raid (`StationRaid`).
func _build_fines() -> void:
	if _station_id == "home" or not StationRaid.takes_fines(_entry) or ShipCommands.refusal(_find_main()) != "":
		return
	for fid: String in state.wanted:
		if not state.is_wanted(fid):
			continue
		var due := state.price(state.fine_of(fid))
		_body.add_child(_btn("Clear your name with the %s: %s" % [Trade.faction_name(fid), Hud.format_credits(due)],
			_on_pay_fine.bind(fid), due <= state.credits))


func _on_pay_fine(fid: String) -> void:
	var r := _submit("pay_fine", {"faction": fid})
	_done("The %s no longer hunt you." % Trade.faction_name(fid) if r.ok else r.reason, not r.ok)


func _done(text: String, bad := false) -> void:
	_say(text, bad)
	_refresh()


## Every state change of the menu goes through a command (MP2): `Commands.submit("local", .., "ui")` when the menu sits
## under a Main, else (a menu in a test scene) the same execute code over the menu's own context.
func _submit(cmd: String, args: Dictionary) -> CmdResult:
	var m := _find_main()
	var cmds := Commands.of(m) if m != null else null
	if cmds != null and m.seats != null and ship == m.player:
		var a := args.duplicate()
		if cmd in AT_STATION:
			a["station"] = _station_id   # the menu belongs to one station: refused when the seat is docked elsewhere
		return cmds.submit("local", cmd, a, "ui")
	return UiCommands.run_direct(cmd, args, UiCommands.Ctx.new(state, ship, board, home, _station_id))


# --- situation -----------------------------------------------------------------------------------

## Lines of the Situation tab for the station in system `sys_id`: [{"text", "col"}]. `offers` are the board's offers
## at the station (only the situational kinds are listed). Reads the simulation, never writes it.
## With `list_offers` false the offer rows are left out (the menu draws them itself, with Accept buttons).
static func situation_lines(st: GameState, sys_id: int, offers: Array[Dictionary], list_offers := true) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var sim := st.sim
	var info := st.galaxy.get_system(sys_id)
	if sim == null or sim.galaxy == null or info == null:
		out.append({"text": "No reports from this region.", "col": COL_DIM})
		return out
	var own := sim.owner(sys_id)
	var rec := sim.record(sys_id)
	var now := st.world_time
	var control := GalaxyMap.control_label(rec)
	out.append({"text": "Owner: %s%s" % [GalaxyMap.faction_name(own), " (%s)" % control if control != "" and own != "" else ""],
		"col": Color(1, 1, 1)})
	if rec != null:
		var hp := rec.station_hp
		out.append({"text": "Station condition: %d %%" % roundi(hp * 100.0), "col": COL_GOOD if hp >= 0.7 else COL_BAD})
		if rec.flips > 0 and now - rec.flipped_at < GalaxyMap.FLIP_SHOW_S:
			out.append({"text": "Changed hands %s ago (was %s)" % [GalaxyMap.hours_minutes(now - rec.flipped_at),
				GalaxyMap.faction_name(rec.prev_owner)], "col": COL_BAD})
	if own != "":
		out.append({"text": "Your standing with %s: %s (%d)" % [GalaxyMap.faction_name(own),
			STANDING_NAME[st.standing(own)], st.rep(own)], "col": Color(1, 1, 1)})
		var rel_rows: Array[Dictionary] = []
		for other in Factions.all():
			if other.id == own:
				continue
			var rs: int = FactionSim.Rel.WAR if own == "pirates" or other.hostile else sim.rel_state(own, other.id)
			var word := "peace"
			var col := COL_DIM
			if rs == FactionSim.Rel.WAR:
				word = "war"
				col = COL_WARN
				var r: Variant = sim.relations.get(FactionSim.pair_key(own, other.id))
				if r is Dictionary and not (own == "pirates" or other.hostile):
					word += " (%s)" % GalaxyMap.hours_minutes(now - ((r as Dictionary)["since"] as float))
			elif rs == FactionSim.Rel.TRUCE:
				word = "truce"
				col = COL_BAD
			elif sim.heads != null and sim.heads.has_pact(own, other.id):
				word = "alliance"
			rel_rows.append({"text": "   %s: %s" % [GalaxyMap.faction_name(other.id), word], "col": col})
		out.append({"text": "Relations of %s:" % GalaxyMap.faction_name(own), "col": COL_DIM})
		out.append_array(rel_rows)
	var near := GalaxyMap.hops_from(st.galaxy, sys_id, EVENT_HOPS)
	var ev_rows: Array[Dictionary] = []
	for ev in sim.events:
		if ev.phase < SimEvent.Phase.WARNED or ev.phase >= SimEvent.Phase.DONE or not near.has(ev.target):
			continue
		ev_rows.append({"text": "   %s  -  %s" % [ev.label(st.galaxy, st.home_title("your station")), GalaxyMap.event_label(ev, now)], "col": COL_WARN})
	out.append({"text": "Events within %d gates:" % EVENT_HOPS, "col": COL_DIM})
	if ev_rows.is_empty():
		out.append({"text": "   None.", "col": COL_DIM})
	out.append_array(ev_rows)
	var offer_rows: Array[Dictionary] = []
	for o in situation_offers(offers):
		offer_rows.append({"text": "   %s  (%s)" % [o.get("title", "") as String, _reward_text(o)], "col": COL_GOOD})
	out.append({"text": "Offers from the situation:", "col": COL_DIM})
	if offer_rows.is_empty() and list_offers:
		out.append({"text": "   None.", "col": COL_DIM})
	if list_offers:
		out.append_array(offer_rows)
	return out


## The offers of the situational kinds (defend, resupply, escort, strike).
static func situation_offers(offers: Array[Dictionary]) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for o in offers:
		if SITUATION_KINDS.has(o.get("kind", "") as String):
			out.append(o)
	return out


func _build_situation() -> void:
	if _info == null:
		return
	if (_entry.get("kind", -1) as int) != NpcStation.Kind.OUTPOST:
		_build_talk()   # an outpost has it on its missions page
	var offers: Array[Dictionary] = []
	if board != null:
		offers = board.offers(_station_id)
	for row in situation_lines(state, _info.id, offers, false):
		_body.add_child(_label(row["text"] as String, 0.0, row["col"] as Color))
	# Only an outpost has a Missions tab: the situational offers can be accepted right here, also while the fight is on.
	var sit := situation_offers(offers)
	if sit.is_empty():
		_body.add_child(_label("   None.", 0.0, COL_DIM))
	for o in sit:
		var r := HBoxContainer.new()
		r.add_child(_label("   %s" % (o["title"] as String), 560.0, COL_GOOD))
		r.add_child(_label(_reward_text(o), 230.0, COL_GOOD))
		r.add_child(_btn("Accept", _accept.bind(o)))
		_body.add_child(r)


# --- trade ---------------------------------------------------------------------------------------

func _build_trade() -> void:
	var items := Market.trades(_entry, state)   # with the state: the economy site's own items join the rows (E2)
	if items.is_empty():
		_body.add_child(_label("This station does not trade.", 0.0, COL_DIM))
		return
	# Economy on: the station's site adds a stock bar against the target, with what it makes and needs in its tooltip
	# (EconView, MP9), and the best known sale of each good at another station (PriceBook).
	var seen := _view().station(Bases.LOCAL_OWNER, _station_id)
	var eco := (seen["known"] as bool) and (seen["live"] as bool)
	var by_item := {}
	for r in seen["rows"] as Array[Dictionary]:
		by_item[r["item"]] = r
	var elsewhere := MarketTab.best_known(_view(), Bases.LOCAL_OWNER, _info.id, _station_id) if eco else {}
	var head := HBoxContainer.new()
	var cols: Array = [["Item", 170.0], ["Stock", 70.0], ["Buy", 70.0], ["Sell", 70.0], ["Hold", 70.0]]
	if eco:
		cols = [["Item", 140.0], ["Stock", 52.0], ["vs target", 84.0], ["Buy", 52.0], ["Sell", 52.0], ["Hold", 52.0], ["Best elsewhere", ELSEWHERE_W]]
	for p: Array in cols:
		head.add_child(_label(p[0] as String, p[1] as float, COL_DIM))
	_body.add_child(head)
	var short := Market.shortage(state, _entry)
	for item in items:
		var row := HBoxContainer.new()
		row.name = "Row_%s" % item
		var nm := Economy.item_name(item)
		if item == short and not eco:
			nm += "  (shortage)"   # with the economy the red bar says it and the row keeps its columns
		var w := [140.0, 52.0, 52.0, 52.0, 52.0] if eco else [170.0, 70.0, 70.0, 70.0, 70.0]
		row.add_child(_label(nm, w[0] as float, COL_BAD if item == short else Color(1, 1, 1)))
		row.add_child(_label("%d" % roundi(Market.stock(state, _entry, item)), w[1] as float))
		if eco and by_item.has(item):
			var r := by_item[item] as Dictionary
			var bar := EconomyTab.stock_bar(r["stock"] as float, r["target"] as float, r["state"] as String)
			bar.name = "Bar"
			bar.tooltip_text = _rates_text(seen, item)
			row.add_child(bar)
		var buy := Market.buy_price(state, _entry, _info, item)
		var sell := Market.sell_price(state, _entry, _info, item)
		var best := elsewhere.get(item, {}) as Dictionary
		row.add_child(_label("%d" % buy, w[2] as float))
		# Green: he holds the good and no known place pays more.
		var best_here := ship.hold_units(item) > 0.0 and not best.is_empty() and sell >= (best["price"] as int)
		# Goods he took off this shelf today pay at most what they cost him: show what the next unit really brings.
		var pays := sell
		if ship.hold_units(item) >= 1.0 and Market.bought(state, _entry, item) >= 1.0:
			pays = mini(sell, floori(Market.batch_total(state, _entry, _info, item, 1.0, false)))
		var sell_label := _label("%d" % pays, w[3] as float, COL_GOOD if best_here and pays == sell else Color(1, 1, 1))
		if pays < sell:
			sell_label.tooltip_text = "You bought it here today: it pays what you paid. From elsewhere it brings %d." % sell
			sell_label.mouse_filter = Control.MOUSE_FILTER_STOP
		sell_label.name = "Sell"
		row.add_child(sell_label)
		row.add_child(_label("%d" % roundi(ship.hold_units(item)), w[4] as float))
		if eco:
			row.add_child(_elsewhere_cell(best, buy))
		# The same as -all, in words, on the goods he brought.
		if ship.hold_units(item) >= 1.0:
			var all := _btn("Sell all", _sell.bind(item, -1.0))
			all.custom_minimum_size.x = SELL_ALL_W
			row.add_child(all)
		else:
			var gap := Control.new()
			gap.custom_minimum_size.x = SELL_ALL_W
			row.add_child(gap)
		row.add_child(_btn("-all", _sell.bind(item, -1.0)))
		row.add_child(_btn("-10", _sell.bind(item, 10.0)))
		row.add_child(_btn("-1", _sell.bind(item, 1.0)))
		row.add_child(_btn("+1", _buy.bind(item, 1.0)))
		row.add_child(_btn("+10", _buy.bind(item, 10.0)))
		row.add_child(_btn("+max", _buy.bind(item, -1.0)))
		_body.add_child(row)
	_body.add_child(_label("Prices in credits per unit. Ore you mine is sold from the hold; bought goods go into the hold.", 0.0, COL_DIM))


## "86  Vael Theta, 2 gates", green when it pays more than a tenth over the price of buying it here.
func _elsewhere_cell(best: Dictionary, buy_here: int) -> Label:
	var text := "-"
	var col := COL_DIM
	if not best.is_empty():
		var gates := best["gates"] as int
		var way := "this system" if gates == 0 else "%d gate%s" % [gates, "" if gates == 1 else "s"]
		text = "%d  %s, %s" % [best["price"], best["system_name"], way]
		if float(best["price"] as int) > 1.1 * float(buy_here):
			col = COL_GOOD
	var l := _label(text, ELSEWHERE_W, col)
	l.name = "Elsewhere"
	l.clip_text = true
	l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	return l


## Tooltip of a stock bar: what the station makes and needs of the good per hour.
static func _rates_text(seen: Dictionary, item: String) -> String:
	var mk := (seen.get("makes_h", {}) as Dictionary).get(item, 0.0) as float
	var nd := (seen.get("needs_h", {}) as Dictionary).get(item, 0.0) as float
	var parts := PackedStringArray()
	if mk > 0.0:
		parts.append("Makes +%d/h" % roundi(mk))
	if nd > 0.0:
		parts.append("Needs -%d/h" % roundi(nd))
	return ", ".join(parts)


func _sell(item: String, n: float) -> void:
	var r := _submit("sell", {"item": item, "units": maxf(n, 0.0)})
	if r.ok:
		_done("Sold %d %s for %d Cr%s" % [roundi(r.data["units"] as float), Economy.item_name(item), r.data["credits"] as int,
			Trade.profit_note(state)])
	else:
		_done(r.reason, true)


## Units "+max" buys: what stock, credits and hold room allow. The batch price rises with the amount (stock
## pressure), so the linear estimate is lowered until the whole batch is affordable.
static func max_buy_units(gs: GameState, entry: Dictionary, info: SystemInfo, ship: Ship, item: String) -> float:
	var hi := minf(floorf(Market.stock(gs, entry, item)), floorf(ship.goods_room()))
	var lo := 0.0
	# The batch total grows with the amount: bisect on whole units for the largest affordable batch.
	while hi - lo >= 1.0:
		var mid := floorf((lo + hi + 1.0) * 0.5)
		if ceili(Market.batch_total(gs, entry, info, item, mid, true)) <= gs.credits:
			lo = mid
		else:
			hi = mid - 1.0
	return lo


func _buy(item: String, n: float) -> void:
	var r := _submit("buy", {"item": item, "units": maxf(n, 0.0)})
	if r.ok:
		_done("Bought %d %s for %d Cr" % [roundi(r.data["units"] as float), Economy.item_name(item), r.data["credits"] as int])
	else:
		_done(r.reason, true)


# --- shipyard ------------------------------------------------------------------------------------

func _build_shipyard() -> void:
	var q := ShipRepair.quote(ship)
	var row := HBoxContainer.new()
	if q.has("error"):
		row.add_child(_label("Repair: %s" % (q["error"] as String), 0.0, COL_BAD))
	elif (q["cells"] as int) == 0 and (q["hp"] as int) == 0:
		row.add_child(_label("Repair: your ship is intact.", 0.0, COL_DIM))
	else:
		var price := state.price(q["credits"] as int)
		row.add_child(_label("Repair: %d missing blocks, %d hit points: %d Cr" % [q["cells"] as int, q["hp"] as int, price], 520.0))
		row.add_child(_btn("Repair", _repair, price <= state.credits and ship.alive))
	_body.add_child(row)
	_body.add_child(HSeparator.new())
	_body.add_child(_label("Module kits (they go into your hold; unpack them at home in the Cargo tab)", 0.0, COL_DIM))
	for id in Trade.kits_for(state, _entry["faction"] as String):
		var item := Economy.kit_item(id)
		var r := HBoxContainer.new()
		r.add_child(_label(Economy.item_name(item), 260.0))
		var price := state.price(Trade.kit_price(id))
		r.add_child(_label("%d Cr" % price, 90.0))
		r.add_child(_label("in hold: %d" % roundi(ship.hold_units(item)), 110.0, COL_DIM))
		r.add_child(_btn("Buy", _buy_kit.bind(id), price <= state.credits))
		_body.add_child(r)
	_body.add_child(HSeparator.new())
	_blueprint_rows()


func _repair() -> void:
	var r := _submit("repair", {})
	if r.ok:
		_done("Ship repaired")
	else:
		_done(r.reason, true)


func _buy_kit(block_id: int) -> void:
	var r := _submit("buy_kit", {"block": block_id})
	if r.ok:
		_done("Bought %s" % Economy.item_name(Economy.kit_item(block_id)))
	else:
		_done(r.reason, true)


# --- blueprints and unlocks ----------------------------------------------------------------------

func _build_blueprints() -> void:
	_blueprint_rows()
	var f := Factions.get_def(_entry["faction"] as String)
	if f != null:
		_body.add_child(HSeparator.new())
		_body.add_child(_label(f.description, 0.0, COL_DIM))


func _blueprint_rows() -> void:
	var f := Factions.get_def(_entry["faction"] as String)
	if f == null or f.unlocks.is_empty():
		_body.add_child(_label("This station has nothing to teach.", 0.0, COL_DIM))
		return
	_body.add_child(_label("%s: what reputation unlocks (you: %d)" % [f.display_name, state.rep(f.id)], 0.0, COL_DIM))
	for row_d in f.unlocks:
		var row := row_d as Dictionary
		var kind := row["kind"] as String
		var ref := row["ref"] as String
		var r := HBoxContainer.new()
		var title := ""
		match kind:
			"kit":
				title = "Style: %s" % ref.capitalize()
			"block":
				var bid := Blocks.id_by_name(ref)
				title = "Block: %s" % (Blocks.NAME[bid].capitalize() if bid >= 0 else ref)
			"paint":
				title = "Paint colour %s" % ref
			"blueprint":
				title = "Blueprint: %s" % Trade.blueprint_title(ref)
			_:
				title = ref
		r.add_child(_label(title, 300.0))
		var done := state.unlocked(f.id, row)
		var owned := kind == "blueprint" and state.owned_blueprints.has(Trade.blueprint_key(f.id, ref))
		var status := ""
		if kind == "later":
			status = "Coming later"
		elif kind == "blueprint" and owned:
			status = "Owned"
		elif done:
			status = "Unlocked" if kind != "blueprint" else "%d Cr" % (row.get("price", 0) as int)
		else:
			status = "%s %d" % [f.display_name, row["rep"] as int]
		r.add_child(_label(status, 200.0, COL_GOOD if (done or owned) else COL_BAD))
		if kind == "blueprint" and not owned:
			r.add_child(_btn("Buy", _buy_blueprint.bind(f.id, row), done and (row.get("price", 0) as int) <= state.credits))
		_body.add_child(r)


func _buy_blueprint(faction_id: String, row: Dictionary) -> void:
	var r := _submit("buy_blueprint", {"faction": faction_id, "ref": row["ref"] as String})
	if r.ok:
		_done("Bought blueprint: %s (find it in the library, %s)" % [Trade.blueprint_title(row["ref"] as String), InputSetup.label("build_library")])
	else:
		_done(r.reason, true)


# --- missions ------------------------------------------------------------------------------------

func _build_missions() -> void:
	if board == null:
		_body.add_child(_label("No mission board.", 0.0, COL_DIM))
		return
	if _picking != 0:
		_build_picker()
		return
	_body.add_child(_label("Offers (%d of %d missions active)" % [state.missions.size(), Tuning.g().missions_max_active], 0.0, COL_DIM))
	var offers := board.offers(_station_id)
	if offers.is_empty():
		_body.add_child(_label("No offers right now.", 0.0, COL_DIM))
	var lines := {}
	for o in offers:
		var r := HBoxContainer.new()
		r.add_child(_label(o["title"] as String, 560.0))
		r.add_child(_label(_reward_text(o), 230.0, COL_GOOD))
		r.add_child(_btn("Accept", _accept.bind(o)))
		_body.add_child(r)
		var said := Lore.board_line(o["faction"] as String, o["kind"] as String)
		if said != "" and not lines.has(said):
			lines[said] = 1
			_body.add_child(_label("    " + said, 0.0, COL_DIM))
	var wanted := board.wanted(_station_id)
	if not wanted.is_empty():
		var r := HBoxContainer.new()
		r.add_child(_label(wanted["title"] as String, 560.0))
		r.add_child(_label(Hud.format_credits(wanted["reward_cr"] as int), 230.0, COL_GOOD))
		_body.add_child(r)
	_body.add_child(HSeparator.new())
	_body.add_child(_label("Active missions here", 0.0, COL_DIM))
	var any := false
	for m in state.missions:
		if (m["giver"] as String) != _station_id and not ((m["kind"] as String) in ["haul", "resupply", "supply"] and (m["station"] as String) == _station_id):
			continue
		any = true
		var r := HBoxContainer.new()
		r.add_child(_label("%s  [%s]" % [m["title"] as String, progress_text(m)], 560.0))
		r.add_child(_btn("Deliver", _deliver.bind(m["id"] as int)))
		r.add_child(_btn("Abandon", _abandon.bind(m["id"] as int)))
		_body.add_child(r)
	if not any:
		_body.add_child(_label("None.", 0.0, COL_DIM))
	_body.add_child(HSeparator.new())
	_build_talk()
	_build_rumours()
	_build_sites()


## What people say here (`Lore`), for nothing. Shown is heard.
func _build_talk() -> void:
	if state == null or _entry.is_empty() or not Ambitions.active(_find_main()):
		return
	var id := Lore.talk(state, _station_id)
	if id == "":
		return
	Lore.learn(state, id)
	_body.add_child(_label("Talk at the dock", 0.0, COL_DIM))
	_body.add_child(_label(Lore.text_of(id)))
	_body.add_child(HSeparator.new())


## What a faction's outpost has heard (docs/plan-sandbox-9-signals.md), bought as it is shown.
func _build_rumours() -> void:
	if state == null or SignalInfo.sites(_find_main()) == null or (_entry.get("kind", -1) as int) != NpcStation.Kind.OUTPOST:
		return
	_body.add_child(_label("Rumours", 0.0, COL_DIM))
	var row := Signals.rumour(state, _entry)
	if row.is_empty():
		_body.add_child(_label("Nothing new to tell.", 0.0, COL_DIM))
	else:
		var price := state.price(row["price"] as int)
		var r := HBoxContainer.new()
		r.add_child(_label(SignalInfo.rumour_text(state, _entry, row), 560.0))
		r.add_child(_label(Hud.format_credits(price), 230.0, COL_GOOD if price <= state.credits else COL_BAD))
		r.add_child(_btn("Buy", _buy_rumour.bind(row), price <= state.credits))
		_body.add_child(r)
	_body.add_child(HSeparator.new())


func _buy_rumour(row: Dictionary) -> void:
	var why := Signals.buy_rumour(state, _entry, row)
	if why != "":
		_done(why, true)
		return
	var m := _find_main()
	if m != null and m.sfx != null:
		m.sfx.cue("buy")
	if row["kind"] == "piece":
		_done("Chart piece bought")
	else:
		_done("Marked on the galaxy map")


static func _reward_text(o: Dictionary) -> String:
	var cr := "%d Cr" % (o["reward_cr"] as int)
	if (o["kind"] as String) == "ship_order":
		cr = "about %d Cr" % (o["reward_cr"] as int)
	return "%s, %s +%d" % [cr, Trade.faction_name(o["faction"] as String), o["reward_rep"] as int]


## "2/4" style progress of an active mission.
static func progress_text(m: Dictionary) -> String:
	match m["kind"] as String:
		"clear":
			return "%d/%d" % [int(m["progress"] as float), m["kills"] as int]
		"deliver", "scan":
			return "%d/%d" % [roundi(m["progress"] as float), roundi(m["units"] as float)]
		"showcase":
			return "beauty %d/%d" % [roundi(m["progress"] as float), m["score"] as int]
		"defend":
			return "%d kills" % int(m["progress"] as float)
		"resupply", "supply":
			return "%d/%d" % [roundi(m["progress"] as float), roundi(m["units"] as float)]
		"escort":
			return "convoy under way"
		"strike":
			return "%d/%d" % [int(m["progress"] as float), m["kills"] as int]
		"haul":
			return "carrying freight"
		"repair_gate":
			return "bring the goods to the gate"
	return "ready to hand in"


func _accept(o: Dictionary) -> void:
	var r := _submit("accept_mission", {"offer": o.get("uid", "") as String})
	if r.ok:
		_done("Mission accepted")
	else:
		_done(r.reason, true)


func _abandon(id: int) -> void:
	var r := _submit("abandon_mission", {"mission": id})
	_done("Mission abandoned (-2 reputation)" if r.ok else r.reason, true)


func _deliver(id: int) -> void:
	var m := board.find(id)
	if m.is_empty():
		return
	if (m["kind"] as String) == "ship_order":
		_picking = id
		_refresh()
		return
	var r := _submit("deliver_mission", {"mission": id})
	if r.ok:
		_done("Handed in")
	else:
		_done(r.reason, true)


func _build_picker() -> void:
	var m := board.find(_picking)
	if m.is_empty():
		_picking = 0
		_refresh()
		return
	_body.add_child(_label("Order: %s" % (m["title"] as String), 0.0, COL_GOOD))
	_body.add_child(_label("Pick a saved blueprint that meets it. Its material cost is taken from your hold.", 0.0, COL_DIM))
	_body.add_child(_btn("Back", _unpick))
	var list := BlueprintStore.list()
	if list.is_empty():
		_body.add_child(_label(InputSetup.expand("No blueprints saved yet. Build and save a ship at home ({build_toggle})."), 0.0, COL_DIM))
	for e in list:
		var clip := BlueprintStore.load_clip(e["path"] as String)
		var why := MissionBoard.check_order(m["spec"] as Dictionary, clip)
		var r := HBoxContainer.new()
		r.add_child(_label("%s (%d blocks)" % [e["name"] as String, e["cells"] as int], 380.0))
		r.add_child(_label(why if why != "" else "Meets the order", 360.0, COL_BAD if why != "" else COL_GOOD))
		r.add_child(_btn("Deliver", _deliver_clip.bind(e["path"] as String), why == ""))
		_body.add_child(r)


func _unpick() -> void:
	_picking = 0
	_refresh()


func _deliver_clip(path: String) -> void:
	var r := _submit("deliver_mission", {"mission": _picking, "clip": path})
	if r.ok:
		if r.data["completed"] as bool:
			_picking = 0
			_done("Order delivered")
		else:
			_done("Part handed in, the order stays open")
	else:
		_done(r.reason, true)


# --- scan data -----------------------------------------------------------------------------------

func _build_scan() -> void:
	var n := state.scans_unsold.size()
	var have := roundi(ship.hold_units(Economy.SCAN_DATA))
	_body.add_child(_label("Unsold scans: %d (hold carries data for %d), worth %d Cr plus reputation and recovered blueprints." % [
		n, have, Trade.scan_value(state)], 0.0))
	_body.add_child(_btn("Sell all", _sell_scans, n > 0 and have > 0))


func _sell_scans() -> void:
	var r := _submit("sell_scans", {})
	if r.ok:
		_done("Sold %d scans for %d Cr" % [r.data["count"] as int, r.data["credits"] as int])
	else:
		_done(r.reason, true)


# --- cargo (home) --------------------------------------------------------------------------------

func _build_cargo() -> void:
	if home == null or not is_instance_valid(home):
		_body.add_child(_label("The home station is gone.", 0.0, COL_WARN))
		return
	if _station_id == "home":
		_build_houses()
	var head := HBoxContainer.new()
	for p: Array in [["Item", 250.0], ["Hold", 80.0], ["Station", 80.0]]:
		head.add_child(_label(p[0] as String, p[1] as float, COL_DIM))
	_body.add_child(head)
	var items: Array[String] = []
	items.append_array(Economy.ITEMS)
	for k: String in Economy.KIT_NAME:
		items.append(k)
	for k: String in ship.goods:
		if not items.has(k) and not Trade.is_freight(k) and k != Economy.SCAN_DATA:
			items.append(k)
	for k: String in home.storage:
		if Items.volume(k) > 0 and not items.has(k):   # parts and materials that lie only in the storage
			items.append(k)
	for item in items:
		var h := ship.hold_units(item)
		var s := home.amount(item)
		if h < 0.5 and s < 0.5:
			continue
		var row := HBoxContainer.new()
		row.add_child(_label(Economy.item_name(item), 250.0))
		row.add_child(_label("%d" % roundi(h), 80.0))
		row.add_child(_label("%d" % roundi(s), 80.0))
		row.add_child(_label("to station", 80.0, COL_DIM))
		row.add_child(_btn("1", _move.bind(item, 1.0, true)))
		row.add_child(_btn("10", _move.bind(item, 10.0, true)))
		row.add_child(_btn("all", _move.bind(item, -1.0, true)))
		var ore := Economy.ORE_BLOCK.has(item)
		row.add_child(_label("to ship", 70.0, COL_DIM))
		row.add_child(_btn("1", _move.bind(item, 1.0, false), not ore))
		row.add_child(_btn("10", _move.bind(item, 10.0, false), not ore))
		row.add_child(_btn("all", _move.bind(item, -1.0, false), not ore))
		_body.add_child(row)
	var freight := 0.0
	for k: String in ship.goods:
		if Trade.is_freight(k):
			freight += ship.goods[k] as float
	if freight > 0.0:
		_body.add_child(_label("Mission freight in the hold: %d (cannot be unloaded)" % roundi(freight), 0.0, COL_DIM))
	_body.add_child(_label("Ore can only go into the station; the factory and your build menu use what is stored.", 0.0, COL_DIM))
	if Outposts.is_id(_station_id):
		_build_take_down()


## The bottom of an outpost's cargo: packing it up, said first and asked once more.
func _build_take_down() -> void:
	if ShipCommands.refusal(_find_main()) != "":
		return
	_body.add_child(HSeparator.new())
	var kit := OutpostKit.record(state, _station_id).get("kit", false) as bool
	var text := "Take down: the outpost goes once its storage is empty."
	if not home.free_build:
		text = "Take down: first its blocks become goods in its storage. Empty that, then take it down again%s." \
				% (" and the outpost kit goes into your hold" if kit else "")
	var said := _label(text, 0.0, COL_DIM)
	said.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body.add_child(said)
	var row := HBoxContainer.new()
	if _take_down:
		row.add_child(_btn("Yes, take it down", _on_take_down))
		row.add_child(_btn("Keep it", _ask_take_down.bind(false)))
	else:
		row.add_child(_btn("Take down", _ask_take_down.bind(true)))
	_body.add_child(row)


func _ask_take_down(ask: bool) -> void:
	_take_down = ask
	_refresh()


func _on_take_down() -> void:
	_take_down = false
	var r := _submit("take_down_outpost", {"id": _station_id})
	_done("The outpost is packed up." if r.ok else r.reason, not r.ok)


func _move(item: String, n: float, to_station: bool) -> void:
	var r := _submit("move_cargo", {"item": item, "units": maxf(n, 0.0), "to": "station" if to_station else "ship"})
	if r.ok:
		_done("Moved %d %s" % [roundi(r.data["units"] as float), Economy.item_name(item)])
	else:
		_done(r.reason, true)


# --- trading houses (home, Cargo) ----------------------------------------------------------------

## The buyer at the dock, the standing order, an open request and his name with each house (`Houses`). Nothing until a
## house has called, and nothing in the lasting world or a match.
func _build_houses() -> void:
	var m := _find_main()
	if m != null and ShipCommands.refusal(m) != "":
		return
	var offer := Houses.offer(state)
	var request := Houses.request(state)
	var rules := Houses.rules(state)
	if offer.is_empty() and request.is_empty() and rules.is_empty() and not Houses.met(state):
		return
	var ruled: Array[String] = []
	if offer.is_empty():
		var soon := m == null or not is_instance_valid(m.station) or Houses.tempting(state, m.station)
		_body.add_child(_label("Next buyer expected soon" if soon else "Buyers call when your storage holds enough to sell", 0.0, COL_DIM))
	else:
		var item := offer["item"] as String
		var price := offer["price"] as int
		var value := Houses.value(state, item)
		var left := ceili((offer["until"] as float) - state.world_time)
		ruled.append(item)
		_body.add_child(_label("Buyer at the dock", 0.0, COL_GOOD))
		_body.add_child(_label("%s wants %s: up to %d at %d Cr each (market value %d Cr, %+d %%)   %d:%02d left" % [offer["name"],
				Economy.item_name(item), offer["units"], price, roundi(value), roundi((float(price) / value - 1.0) * 100.0),
				floori(left / 60.0), left % 60]))
		var stored := floori(home.amount(item))
		var row := HBoxContainer.new()
		row.add_child(_label("In storage: %d" % stored, 250.0))
		row.add_child(_btn("Sell 10", _sell_to_house.bind("house_sell", 10.0, item), stored >= 1))
		row.add_child(_btn("Sell all", _sell_to_house.bind("house_sell", 0.0, item), stored >= 1))
		_body.add_child(row)
	for item: String in rules:
		if not ruled.has(item):
			ruled.append(item)
	for item in ruled:
		_body.add_child(_rule_line(item, offer.get("price", 0) as int))
	if not request.is_empty():
		var item := request["item"] as String
		var row := HBoxContainer.new()
		row.add_child(_label("%s asks for %d %s: %d delivered, %d Cr each, %d min left" % [request["name"], request["units"],
				Economy.item_name(item), request["given"], request["price"],
				ceili(((request["until"] as float) - state.world_time) / 60.0)]))
		row.add_child(_btn("Deliver", _sell_to_house.bind("house_deliver", 0.0, item), home.amount(item) >= 1.0))
		_body.add_child(row)
	for house in Houses.all(state):
		if Houses.name_of(state, house["id"] as String) <= 0.0:
			continue
		var text := "Known to %s: %s" % [house["name"], Houses.word(house["standing"] as int)]
		var off := Houses.discount(state, house["faction"] as String)
		if off > 0.0:
			text += " (%d %% off hulls at %s yards)" % [roundi(off * 100.0), Trade.faction_name(house["faction"] as String)]
		_body.add_child(_label(text, 0.0, COL_DIM))
	_body.add_child(HSeparator.new())


## "Sell <item> to houses above [ ] units at [ ] Cr or better" with its check box.
func _rule_line(item: String, offered: int) -> HBoxContainer:
	var rule := Houses.rules(state).get(item, {}) as Dictionary
	if not _rule_draft.has(item):
		_rule_draft[item] = {"above": 100.0, "price": offered}
	var draft := _rule_draft[item] as Dictionary
	if not rule.is_empty():
		draft["above"] = rule["above"] as float
		draft["price"] = rule["price"] as int
	var row := HBoxContainer.new()
	var check := CheckBox.new()
	check.text = "Sell %s to houses above" % Economy.item_name(item)
	check.button_pressed = not rule.is_empty()
	check.toggled.connect(_toggle_rule.bind(item))
	row.add_child(check)
	for part: Array in [["above", "units at"], ["price", "Cr or better"]]:
		var spin := SpinBox.new()
		spin.max_value = 100000.0
		spin.value = draft[part[0]] as float
		spin.value_changed.connect(_change_rule.bind(item, part[0] as String))
		row.add_child(spin)
		row.add_child(_label(part[1] as String))
	return row


func _toggle_rule(on: bool, item: String) -> void:
	var draft := _rule_draft[item] as Dictionary
	var r := _submit("house_rule", {"item": item, "above": draft["above"] as float if on else -1.0, "price": roundi(draft["price"] as float)})
	if not r.ok:
		_done(r.reason, true)
	elif on:
		_done("Standing order set for %s" % Economy.item_name(item))
	else:
		_done("Standing order for %s ended" % Economy.item_name(item))


## A number of the rule line changed: kept, and passed on when the rule is set (without a rebuild under his hand).
func _change_rule(value: float, item: String, key: String) -> void:
	var draft := _rule_draft[item] as Dictionary
	draft[key] = value
	if Houses.rules(state).has(item):
		_submit("house_rule", {"item": item, "above": draft["above"] as float, "price": roundi(draft["price"] as float)})


## "Sell 10", "Sell all" (`units` 0 = all) and "Deliver".
func _sell_to_house(cmd: String, units: float, item: String) -> void:
	var r := _submit(cmd, {"units": units if units > 0.0 else 1000000.0})
	if r.ok:
		_done("Sold %d %s: +%d Cr" % [r.data["units"] as int, Economy.item_name(item), r.data["cr"] as int])
	else:
		_done(r.reason, true)


# --- contracts (home) ----------------------------------------------------------------------------

## "Building sites": the running ones up to `SiteInfo.LIST_HOPS` gates from here, what each wants and pays, and a button that
## sets the route. Nothing without one.
func _build_sites() -> void:
	var m := _find_main()
	if state == null or (m != null and ShipCommands.refusal(m) != ""):
		return
	var gates := PriceBook.reach(state, state.current_system, SiteInfo.LIST_HOPS)
	var rows := FactionSites.list(state).filter(func(s: Dictionary) -> bool: return gates.has(s["system"]))
	if rows.is_empty():
		return
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (gates[a["system"]] as int) < (gates[b["system"]] as int))
	_body.add_child(_label("Building sites", 0.0, COL_DIM))
	for site: Dictionary in rows:
		var sys := site["system"] as int
		var away := gates[sys] as int
		var head := HBoxContainer.new()
		head.add_child(_label("%s, stage %d of %d" % [FactionSites.title(site), (site["stage"] as int) + 1, FactionSites.STAGES], 480.0))
		head.add_child(_label("%s, %s" % [state.galaxy.get_system(sys).name,
				"this system" if away == 0 else "%d gate%s" % [away, "" if away == 1 else "s"]], 300.0, COL_DIM))
		if away > 0:
			head.add_child(_btn("Route set" if state.route_target == sys else "Set route", _route_to_site.bind(sys),
					state.route_target != sys))
		_body.add_child(head)
		if (site["weld"] as int) > 0:
			_body.add_child(_label("   Welding, %s left" % SiteInfo.clock(site["weld"] as int), 0.0, COL_DIM))
		elif SiteInfo.hostile(state, site):
			_body.add_child(_label("   They take nothing from an enemy", 0.0, COL_WARN))
		else:
			_build_site_goods(site)
	_body.add_child(HSeparator.new())


func _build_site_goods(site: Dictionary) -> void:
	var wanted := FactionSites.wanted(state, site)
	for item: String in wanted:
		var pays := roundi(FactionSites.price(item))
		var best := PriceBook.best_sales(_view(), Bases.LOCAL_OWNER, item, state.current_system, 1)
		var r := HBoxContainer.new()
		r.add_child(_label("   %d %s" % [ceili(wanted[item] as float), Economy.item_name(item)], 260.0))
		r.add_child(_label("pays %d Cr each" % pays, 220.0,
				COL_GOOD if best.is_empty() or pays > (best[0]["price"] as int) else Color(1, 1, 1)))
		r.add_child(_label("no sale known" if best.is_empty() else "best known sale %d Cr" % (best[0]["price"] as int), 0.0, COL_DIM))
		_body.add_child(r)


func _route_to_site(system: int) -> void:
	_set_route(system)
	_done("Route set to %s." % state.galaxy.get_system(system).name)


func _build_contracts() -> void:
	if _contract_pick != "":
		_build_contract_picker()
		return
	_build_sites()
	_body.add_child(_label(InputSetup.expand("Build contracts: design a ship at home ({build_toggle}), save it as a blueprint, hand it in here. Each pays once; the reputation opens blocks in the build menu."), 0.0, COL_DIM))
	for c in Contracts.all():
		var id := c["id"] as String
		var fid := c["faction"] as String
		var fname := Trade.faction_name(fid)
		var done := Contracts.is_done(state, id)
		var head := HBoxContainer.new()
		head.add_child(_label("%s  (%s)" % [c["title"] as String, fname], 480.0, COL_GOOD if done else Color(1, 1, 1)))
		head.add_child(_label("%d Cr, %s +%d" % [c["reward_cr"] as int, fname, c["reward_rep"] as int], 300.0, COL_GOOD))
		if done:
			head.add_child(_label("Delivered", 120.0, COL_GOOD))
		else:
			head.add_child(_btn("Deliver...", _open_contract_picker.bind(id)))
		_body.add_child(head)
		_body.add_child(_wrapped(c["text"] as String, COL_DIM))
		var reqs: Array[String] = []
		for r_v: Variant in c["requires"] as Array:
			reqs.append(Contracts.requirement_text(r_v as Dictionary))
		_body.add_child(_wrapped("Needs: " + "; ".join(reqs), COL_DIM))
		_body.add_child(_wrapped(_unlock_line(c, done), COL_BAD if not done else COL_DIM))
		_body.add_child(HSeparator.new())


## What the contract opens ("Opens: Girder, Foundry") and the next unlock after it, or for a delivered one the next unlock.
func _unlock_line(c: Dictionary, done: bool) -> String:
	var fid := c["faction"] as String
	var rep_now := state.rep(fid)
	var before := rep_now - (c["reward_rep"] as int) if done else rep_now
	var opened := Contracts.opens(c, before)
	var line := ""
	if done:
		line = "Opened: " + ", ".join(opened) + ". " if not opened.is_empty() else ""
	else:
		line = "Opens: " + ", ".join(opened) + ". " if not opened.is_empty() else "Opens nothing new. "
	var nxt := Contracts.next_unlock(state, fid)
	if done:
		line += "Next unlock: %s at %s %d (you: %d)" % [nxt["text"] as String, nxt["faction"] as String, nxt["rep"] as int, rep_now] if not nxt.is_empty() else "Everything of this faction is open."
	else:
		var after := clampi(rep_now + (c["reward_rep"] as int), GameState.REP_MIN, GameState.REP_MAX)
		var n2 := _next_after(fid, after)
		line += "Then next: %s at %s %d" % [n2["text"] as String, n2["faction"] as String, n2["rep"] as int] if not n2.is_empty() else "Then the faction has nothing left to unlock."
	return line


## The first unlock of faction `fid` above reputation `rep` (Contracts.next_unlock for a hypothetical value).
func _next_after(fid: String, rep: int) -> Dictionary:
	var probe := GameState.new()
	probe.reputation[fid] = rep
	return Contracts.next_unlock(probe, fid)


func _wrapped(text: String, col: Color) -> Label:
	var l := _label(text, 0.0, col)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size.x = W - 60.0
	return l


func _open_contract_picker(id: String) -> void:
	_contract_pick = id
	_refresh()


func _build_contract_picker() -> void:
	var c := Contracts.find(_contract_pick)
	if c.is_empty() or Contracts.is_done(state, _contract_pick):
		_contract_pick = ""
		_refresh()
		return
	_body.add_child(_label("Contract: %s" % (c["title"] as String), 0.0, COL_GOOD))
	_body.add_child(_label("Pick a saved blueprint. Nothing is taken from the hold; the contract pays once.", 0.0, COL_DIM))
	_body.add_child(_btn("Back", _close_contract_picker))
	var list: Array[Dictionary] = []
	for e in BlueprintStore.list():
		if not (e["example"] as bool):
			list.append(e)
	if list.is_empty():
		_body.add_child(_label(InputSetup.expand("No blueprints of your own saved yet. Design a ship at home ({build_toggle}) and save it; the shipped examples do not count."), 0.0, COL_DIM))
	for e in list:
		var clip := BlueprintStore.load_clip(e["path"] as String)
		var fails := Contracts.check(c, clip, DesignSheet.flies(state, clip))
		var r := HBoxContainer.new()
		r.add_child(_label("%s (%d blocks)" % [e["name"] as String, e["cells"] as int], 300.0))
		r.add_child(_wrapped_in(("Fails: " + "; ".join(fails)) if not fails.is_empty() else "Meets the contract", 520.0, COL_BAD if not fails.is_empty() else COL_GOOD))
		r.add_child(_btn("Deliver", _deliver_contract.bind(e["path"] as String), fails.is_empty()))
		_body.add_child(r)


func _wrapped_in(text: String, width: float, col: Color) -> Label:
	var l := _label(text, width, col)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return l


func _close_contract_picker() -> void:
	_contract_pick = ""
	_refresh()


func _deliver_contract(path: String) -> void:
	var r := _submit("deliver_contract", {"contract": _contract_pick, "clip": path})
	if r.ok:
		_contract_pick = ""
		_done(r.data["text"] as String)
	else:
		_done(r.reason, true)
