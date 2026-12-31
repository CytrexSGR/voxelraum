extends InspectorPage
## World page of the inspector (docs/plan-day-inspector.md, I2): the live galaxy of a copy of a game state, read only.
## Runs inside the real Main booted as an observer. Tables come from WorldTables; this file is the UI, the jumps
## (reboot of Main on a copy with another current system) and the time buttons. Nothing here saves: SaveGame.write is
## blocked by the observer, and this page only calls SaveGame.read / peek / clone_state / capture.

const REFRESH_MS := 2000
const TABS: Array = [["source", "Source"], ["factions", "Factions"], ["relations", "Relations"], ["wars", "Wars"],
		["systems", "Systems"], ["ships", "Ships here"], ["log", "Log"]]
const TIME_NOTE := "Advances the rest of the galaxy. A fight in this system keeps running live."
const COPY_NOTE := "Viewing a copy. Nothing here is saved."
const SIM_OFF := "Faction simulation is off in this build"
const SHIP_LIST_MAX := 40
const TIP_ARRIVE_FRAMES := 240
const TIP_LIVE_FRAMES := 600

var _tab := "factions"
var _scroll: ScrollContainer
var _header: Label
var _where: Label
var _content: VBoxContainer
var _tab_btns: Dictionary = {}
var _jump_line: Label
var _map_btn: Button
var _sig := ""
var _last_ms := 0
var _sys_sort := "id"
var _sys_desc := false
var _sys_owner := ""
var _log_kind := -1
var _log_fac := ""
var _seed_spin: SpinBox
var _source_label := ""
var _map_hud_was := false
var _map_layer_was := 10
var _map_close: Button
var _entered := false
## True from the jump until the arrival framing is done (tests wait on it).
var _arriving := false


# --- construction --------------------------------------------------------------------------------------------

func build_ui(panel: VBoxContainer) -> void:
	_scroll = panel.get_parent() as ScrollContainer
	var a := _args()
	_tab = a.get("tab", "factions") as String
	_sys_sort = a.get("sys_sort", "id") as String
	_sys_desc = a.get("sys_desc", false) as bool
	_sys_owner = a.get("sys_owner", "") as String
	_log_kind = a.get("log_kind", -1) as int
	_log_fac = a.get("log_fac", "") as String
	_source_label = a.get("source", "") as String
	if _source_label == "":
		_source_label = "Current game (copy)" if InspectorBoot.return_state != null else "New galaxy"
	panel.add_child(InspectorUi.heading("World"))
	_header = InspectorUi.label("")
	panel.add_child(_header)
	_where = InspectorUi.label("")
	panel.add_child(_where)
	var note := InspectorUi.label(COPY_NOTE)
	note.add_theme_color_override("font_color", InspectorUi.DIM)
	panel.add_child(note)
	var r1: Array = []
	var r2: Array = []
	for i in TABS.size():
		var t := TABS[i] as Array
		var id := t[0] as String
		var b := InspectorUi.button(t[1] as String, _set_tab.bind(id))
		_tab_btns[id] = b
		(r1 if i < 4 else r2).append(b)
	panel.add_child(InspectorUi.row(r1))
	panel.add_child(InspectorUi.row(r2))
	panel.add_child(HSeparator.new())
	panel.add_child(InspectorUi.heading("Time"))
	panel.add_child(InspectorUi.row([InspectorUi.button("+10 min", _advance.bind(600.0, "+10 min")),
			InspectorUi.button("+1 h", _advance.bind(3600.0, "+1 h")),
			InspectorUi.button("+6 h", _advance.bind(21600.0, "+6 h"))]))
	var tn := InspectorUi.label(TIME_NOTE)
	tn.add_theme_color_override("font_color", InspectorUi.DIM)
	panel.add_child(tn)
	_jump_line = InspectorUi.label("")
	panel.add_child(_jump_line)
	_map_btn = InspectorUi.button("Galaxy map", _toggle_map)
	panel.add_child(_map_btn)
	panel.add_child(HSeparator.new())
	_content = VBoxContainer.new()
	_content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content.add_theme_constant_override("separation", 6)
	panel.add_child(_content)
	_style_tabs()


func enter() -> void:
	_entered = true
	var a := _args()
	_refresh_header()
	_rebuild(false)
	var sv := a.get("scroll", 0) as int
	if sv > 0:
		await _restore_scroll(sv)
	if a.has("arrive"):
		var watch := a.get("watch", false) as bool
		a.erase("arrive")
		a.erase("watch")
		await _arrive(watch)


func leave() -> void:
	_close_map()
	_remember({})


# --- state of the page across scene changes ------------------------------------------------------------------

static func _args_dict() -> Dictionary:
	if not InspectorBoot.page_args.has("world") or not (InspectorBoot.page_args["world"] is Dictionary):
		InspectorBoot.page_args["world"] = {}
	return InspectorBoot.page_args["world"] as Dictionary


func _args() -> Dictionary:
	return _args_dict()


## Writes the page state into `InspectorBoot.page_args["world"]`; `extra` is merged (arrive, watch, source).
func _remember(extra: Dictionary) -> void:
	var a := _args()
	a["tab"] = _tab
	a["sys_sort"] = _sys_sort
	a["sys_desc"] = _sys_desc
	a["sys_owner"] = _sys_owner
	a["log_kind"] = _log_kind
	a["log_fac"] = _log_fac
	a["source"] = _source_label
	if _scroll != null and is_instance_valid(_scroll):
		a["scroll"] = _scroll.scroll_vertical
	for k: Variant in extra:
		a[k] = extra[k]


func _restore_scroll(v: int) -> void:
	for i in 2:
		if not is_inside_tree():
			return
		await get_tree().process_frame
	if _scroll != null and is_instance_valid(_scroll):
		_scroll.scroll_vertical = v


# --- header, tabs, refresh -----------------------------------------------------------------------------------

func _state() -> GameState:
	return ctx.state() if ctx != null else null


func _sim_off() -> bool:
	var m := ctx.main
	return m == null or not is_instance_valid(m) or m.director == null or _state() == null or _state().sim == null \
			or not Tuning.g().sim_enabled


func _refresh_header() -> void:
	var st := _state()
	if st == null or _header == null:
		return
	_header.text = "Seed %d, %s" % [st.galaxy.seed, WorldTables.clock_text(st.world_time)]
	var sys := st.galaxy.get_system(st.current_system)
	var owner_id := st.sim.owner(st.current_system) if st.sim != null else (sys.faction if sys != null else "")
	_where.text = "In: %s (%s)   Source: %s" % [sys.name if sys != null else "-", WorldTables.faction_name(owner_id), _source_label]


func _process(_delta: float) -> void:
	if not _entered or ctx == null or ctx.main == null or not is_instance_valid(ctx.main):
		return
	var now := Time.get_ticks_msec()
	if now - _last_ms >= REFRESH_MS:
		_last_ms = now
		_refresh_header()
		_rebuild(false)


func _set_tab(id: String) -> void:
	if id == _tab:
		_rebuild(true)
		return
	_tab = id
	_style_tabs()
	_remember({})
	_rebuild(true)
	_restore_scroll(0)


func _style_tabs() -> void:
	for k: String in _tab_btns:
		var b := _tab_btns[k] as Button
		if k == _tab:
			var sb := StyleBoxFlat.new()
			sb.bg_color = Color(InspectorUi.ACCENT, 0.35)
			sb.border_color = InspectorUi.ACCENT
			sb.set_border_width_all(2)
			sb.set_corner_radius_all(3)
			sb.content_margin_left = 10
			sb.content_margin_right = 10
			b.add_theme_stylebox_override("normal", sb)
			b.add_theme_color_override("font_color", Color.WHITE)
		else:
			InspectorUi.style_button(b)


## Rebuilds the content of the active tab when its data changed (or `force`); keeps the scroll position.
func _rebuild(force: bool) -> void:
	if _content == null or ctx == null:
		return
	var sig := _tab + "#" + _data_sig()
	if not force and sig == _sig:
		return
	_sig = sig
	var sv := _scroll.scroll_vertical if _scroll != null and is_instance_valid(_scroll) else 0
	for c in _content.get_children():
		_content.remove_child(c)
		c.queue_free()
	if _tab != "source" and _sim_off():
		_content.add_child(InspectorUi.label(SIM_OFF))
		return
	match _tab:
		"source":
			_build_source()
		"factions":
			_build_factions()
		"relations":
			_build_relations()
		"wars":
			_build_wars()
		"systems":
			_build_systems()
		"ships":
			_build_ships()
		"log":
			_build_log()
	if not force and sv > 0:
		_restore_scroll(sv)


func _rows_sig(rows: Array[Dictionary]) -> String:
	var parts := PackedStringArray()
	for r in rows:
		parts.append("|".join(r["cells"] as PackedStringArray))
	return "\n".join(parts)


func _data_sig() -> String:
	var st := _state()
	if st == null:
		return ""
	var extra := "%s%s%s%d%s" % [_sys_sort, str(_sys_desc), _sys_owner, _log_kind, _log_fac]
	match _tab:
		"source":
			return str(InspectorBoot.return_state != null) + _save_sig()
		"factions":
			return _rows_sig(WorldTables.factions(st))
		"relations":
			return str(WorldTables.relations(st)["rows"]) + str(WorldTables.relation_pairs(st).size())
		"wars":
			return _rows_sig(WorldTables.wars_and_sieges(st)) + str(_sim_off())
		"systems":
			return extra + _rows_sig(WorldTables.systems(st))
		"ships":
			var parts := PackedStringArray()
			for r in WorldTables.ships_here(ctx.main, _cam_pos()):
				parts.append("%s %s %s %d %d" % [r["title"], r["role"], r["faction"], roundi((r["hull"] as float) / 5.0), roundi((r["dist"] as float) / 50.0)])
			return "\n".join(parts) + _live_sig()
		"log":
			return extra + _rows_sig(WorldTables.log(st, {"kind": _log_kind, "faction": _log_fac}))
	return ""


func _cam_pos() -> Vector3:
	return ctx.cam.global_position if ctx != null and ctx.cam != null else Vector3.ZERO


func _live_sig() -> String:
	var m := ctx.main
	if m.live == null or not is_instance_valid(m.live) or not m.live.is_active():
		return "nolive"
	return str(m.live.sides())


# --- small widgets -------------------------------------------------------------------------------------------

func _line(text: String, colour := InspectorUi.DIM) -> Label:
	var l := InspectorUi.label(text)
	l.add_theme_color_override("font_color", colour)
	return l


func _title_row(colour: Color, text: String, buttons: Array = []) -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 6)
	h.add_child(InspectorUi.colour_chip(colour))
	var l := InspectorUi.label(text)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.custom_minimum_size.x = 120.0
	h.add_child(l)
	for b: Variant in buttons:
		h.add_child(b as Control)
	return h


func _go_btn(system_id: int, text := "Go there") -> Button:
	return InspectorUi.button(text, _go.bind(system_id, false))


func _watch_btn(system_id: int) -> Button:
	return InspectorUi.button("Watch", _go.bind(system_id, true))


func _pct_colour(pct: float) -> Color:
	if pct < 0.0:
		return InspectorUi.TEXT
	if pct < 75.0:
		return Color(1.0, 0.45, 0.35)
	if pct < 95.0:
		return Color(0.95, 0.78, 0.45)
	if pct > 105.0:
		return Color(0.5, 0.9, 0.6)
	return InspectorUi.TEXT


# --- tab: factions -------------------------------------------------------------------------------------------

func _build_factions() -> void:
	var rows := WorldTables.factions(_state())
	_content.add_child(InspectorUi.heading("Factions: strength and losses"))
	_content.add_child(_line("Power is the whole fleet pool. The percent compares it to the start of the game."))
	var t: Array[PackedStringArray] = []
	for r in rows:
		var pct := r["power_pct"] as float
		t.append(PackedStringArray([r["name"] as String, "%d" % (r["systems"] as int),
				"%d (%s)" % [roundi(r["power"] as float), ("%d %%" % roundi(pct)) if pct >= 0.0 else "-"],
				"%d" % roundi(r["losses"] as float)]))
	var grid := InspectorUi.table(PackedStringArray(["Faction", "Sys", "Power", "War loss"]), t)
	for i in 4:
		(grid.get_child(i) as Label).autowrap_mode = TextServer.AUTOWRAP_OFF
	_content.add_child(grid)
	_content.add_child(HSeparator.new())
	for r in rows:
		var pct := r["power_pct"] as float
		_content.add_child(_title_row(r["colour"] as Color, r["name"] as String))
		var cells := r["cells"] as PackedStringArray
		_content.add_child(_line("Power %s, %s of start, power lost in the current or last war per opponent %s" % [cells[2], cells[3], cells[9]], _pct_colour(pct)))
		_content.add_child(_line("Systems %s, strike power %s, garrisons %s, committed %s, credits %s" % [cells[1], cells[4], cells[7], cells[8], cells[5]]))
		_content.add_child(_line("Fleet: %s" % cells[6]))
		_content.add_child(_line("Role %s, aggression %s" % [cells[10], cells[11]]))


# --- tab: relations ------------------------------------------------------------------------------------------

func _abbr(name: String) -> String:
	return name.substr(0, 3).to_upper()


func _cell(text: String, colour: Color, tip: String) -> PanelContainer:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(colour, 0.38)
	sb.set_corner_radius_all(3)
	sb.content_margin_left = 2
	sb.content_margin_right = 2
	sb.content_margin_top = 4
	sb.content_margin_bottom = 4
	p.add_theme_stylebox_override("panel", sb)
	p.custom_minimum_size = Vector2(42, 30)
	p.tooltip_text = tip
	var l := InspectorUi.label(text)
	l.autowrap_mode = TextServer.AUTOWRAP_OFF
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	p.add_child(l)
	return p


func _build_relations() -> void:
	var st := _state()
	var m := WorldTables.relations(st)
	var ids := m["ids"] as Array[String]
	var names := m["names"] as PackedStringArray
	var rows := m["rows"] as Array[Array]
	_content.add_child(InspectorUi.heading("Relations"))
	_content.add_child(_line("Row against column. Number is the relation value (-100 to 100). Last column: your reputation."))
	var g := GridContainer.new()
	g.columns = ids.size() + 2
	g.add_theme_constant_override("h_separation", 3)
	g.add_theme_constant_override("v_separation", 3)
	g.add_child(Control.new())
	for i in ids.size():
		g.add_child(_head_cell(ids[i], names[i]))
	g.add_child(_head_cell("", "You"))
	for i in ids.size():
		g.add_child(_head_cell(ids[i], names[i]))
		var row := rows[i]
		for j in row.size():
			var c := row[j] as Dictionary
			var other := names[j] if j < ids.size() else "You"
			var tip := "%s - %s: %s" % [names[i], other, c["word"] as String]
			if (c["word"] as String) != "-":
				tip += " (%d)" % (c["value"] as int)
			g.add_child(_cell(c["text"] as String, c["colour"] as Color, tip))
	_content.add_child(g)
	var legend := HBoxContainer.new()
	legend.add_theme_constant_override("separation", 8)
	for w: String in ["war", "tense", "truce", "peace"]:
		var chip := InspectorUi.colour_chip(WorldTables.relation_colour(w))
		chip.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		legend.add_child(chip)
		var wl := _line(w)
		wl.autowrap_mode = TextServer.AUTOWRAP_OFF
		legend.add_child(wl)
	_content.add_child(legend)
	_content.add_child(HSeparator.new())
	_content.add_child(InspectorUi.heading("Not at peace"))
	var pairs := WorldTables.relation_pairs(st)
	if pairs.is_empty():
		_content.add_child(_line("All pairs are at peace."))
	for p in pairs:
		_content.add_child(_line(p["text"] as String, (p["colour"] as Color).lightened(0.25)))
	var rel := GalaxyMap.relation_rows(st.sim, st.world_time)
	if not rel.is_empty():
		_content.add_child(HSeparator.new())
		_content.add_child(InspectorUi.heading("Fronts (as on the galaxy map)"))
		for r in rel:
			_content.add_child(_line(r["text"] as String, (r["col"] as Color).lightened(0.2)))
	_content.add_child(HSeparator.new())
	_content.add_child(InspectorUi.heading("You"))
	for i in ids.size():
		var c := (rows[i] as Array)[ids.size()] as Dictionary
		if ids[i] == "player":
			continue
		_content.add_child(_line("%s: %s (reputation %d)" % [names[i], c["word"] as String, c["value"] as int]))


func _head_cell(id: String, name: String) -> Control:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 3)
	if id != "":
		h.add_child(InspectorUi.colour_chip(WorldTables.faction_colour(id)))
	var l := InspectorUi.label(_abbr(name))
	l.autowrap_mode = TextServer.AUTOWRAP_OFF
	l.tooltip_text = name
	l.mouse_filter = Control.MOUSE_FILTER_PASS
	h.add_child(l)
	h.tooltip_text = name
	return h


# --- tab: wars -----------------------------------------------------------------------------------------------

func _build_wars() -> void:
	var rows := WorldTables.wars_and_sieges(_state())
	var active := rows.filter(func(r: Dictionary) -> bool: return not (r["finished"] as bool))
	var fin := rows.filter(func(r: Dictionary) -> bool: return r["finished"] as bool)
	_content.add_child(InspectorUi.heading("Wars, raids and sieges"))
	if active.is_empty():
		_content.add_child(_line("Nothing is planned or running right now."))
	for r: Dictionary in active:
		var btns: Array = [_go_btn(r["target"] as int)]
		if r["watchable"] as bool:
			btns.append(_watch_btn(r["target"] as int))
		_content.add_child(_title_row(r["colour"] as Color, "%s at %s" % [r["kind_word"] as String, r["target_name"] as String], btns))
		_content.add_child(_line("%s vs %s" % [r["attacker_name"] as String, r["defender_name"] as String], InspectorUi.TEXT))
		_content.add_child(_line("%s, %s" % [r["phase_word"] as String, r["timing"] as String]))
		_content.add_child(_line("Force: %s (power %d)" % [r["force"] as String, roundi(r["power"] as float)]))
	_content.add_child(HSeparator.new())
	_content.add_child(InspectorUi.heading("Finished in the last 2 hours"))
	if fin.is_empty():
		_content.add_child(_line("No finished event in that time."))
	for r: Dictionary in fin:
		_content.add_child(_title_row(r["colour"] as Color, "%s at %s" % [r["kind_word"] as String, r["target_name"] as String], [_go_btn(r["target"] as int)]))
		_content.add_child(_line("%s, %s" % [r["result"] as String, r["timing"] as String]))


# --- tab: systems --------------------------------------------------------------------------------------------

func _build_systems() -> void:
	var st := _state()
	_content.add_child(InspectorUi.heading("Systems"))
	var sort_names := PackedStringArray()
	var sort_sel := 0
	for i in WorldTables.SYSTEM_COLUMNS.size():
		sort_names.append(WorldTables.SYSTEM_HEADERS[i])
		if WorldTables.SYSTEM_COLUMNS[i] == _sys_sort:
			sort_sel = i
	var sort_keys := WorldTables.SYSTEM_COLUMNS
	var sort_opt := InspectorUi.option(sort_names, sort_sel if _sys_sort != "id" else -1, func(i: int) -> void:
		_sys_sort = sort_keys[i]
		_remember({})
		_rebuild(true))
	var owner_ids: Array[String] = [""]
	var owner_names := PackedStringArray(["All owners"])
	for id in st.sim.faction_ids():
		owner_ids.append(id)
		owner_names.append(WorldTables.faction_name(id))
	owner_ids.append("none")
	owner_names.append("Independent")
	var o_sel := maxi(owner_ids.find(_sys_owner), 0)
	var owner_opt := InspectorUi.option(owner_names, o_sel, func(i: int) -> void:
		_sys_owner = owner_ids[i]
		_remember({})
		_rebuild(true))
	_content.add_child(InspectorUi.row([InspectorUi.label("Sort by"), sort_opt]))
	_content.add_child(InspectorUi.row([InspectorUi.toggle("Descending", _sys_desc, func(on: bool) -> void:
		_sys_desc = on
		_remember({})
		_rebuild(true)), owner_opt]))
	var rows := WorldTables.sort_rows(WorldTables.systems(st), _sys_sort, _sys_desc)
	var shown := 0
	for r in rows:
		var oid := r["owner_id"] as String
		if _sys_owner != "" and (oid if oid != "" else "none") != _sys_owner:
			continue
		shown += 1
		var c := r["cells"] as PackedStringArray
		_content.add_child(_title_row(r["colour"] as Color, "%s (ring %s, %s)" % [c[0], c[1], c[2]], [_go_btn(r["id"] as int)]))
		_content.add_child(_line("%s, control %s, stations %s, garrison %s, border %s, last attack %s, flips %s" % [c[3], c[4], c[5], c[6], c[7], c[8], c[9]]))
	if shown == 0:
		_content.add_child(_line("No system matches."))


# --- tab: ships here -----------------------------------------------------------------------------------------

func _build_ships() -> void:
	var m := ctx.main
	var st := _state()
	var sys := st.galaxy.get_system(st.current_system)
	_content.add_child(InspectorUi.heading("Ships in %s" % (sys.name if sys != null else "-")))
	if m.live != null and is_instance_valid(m.live) and m.live.is_active():
		_content.add_child(_live_box())
	var rows := WorldTables.ships_here(m, _cam_pos())
	if rows.is_empty():
		_content.add_child(_line("No ships here right now."))
	var n := 0
	for r in rows:
		n += 1
		if n > SHIP_LIST_MAX:
			_content.add_child(_line("%d more not listed (the nearest %d are shown)" % [rows.size() - SHIP_LIST_MAX, SHIP_LIST_MAX]))
			break
		var b := r["body"] as VoxelBody
		_content.add_child(_title_row(r["colour"] as Color, r["title"] as String, [
				InspectorUi.button("Focus", _focus_body.bind(b)), InspectorUi.button("Follow", _follow_body.bind(b))]))
		_content.add_child(_line("%s, hull %d %%, %d m away" % [r["role"] as String, roundi(r["hull"] as float), roundi(r["dist"] as float)]))


func _live_box() -> Control:
	var m := ctx.main
	var s := m.live.sides()
	var box := InspectorUi.panel()
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 3)
	box.add_child(v)
	v.add_child(InspectorUi.heading("Live battle"))
	var ev := _state().sim.event(m.live.event_id())
	if ev != null:
		v.add_child(_line(ev.label(_state().galaxy), InspectorUi.TEXT))
	v.add_child(_title_row(WorldTables.faction_colour(s["attacker"] as String), "Attackers: %s, %d of %d alive" % [
			WorldTables.faction_name(s["attacker"] as String), s["att_alive"] as int, s["att_total"] as int]))
	v.add_child(_title_row(WorldTables.faction_colour(s["defender"] as String), "Defenders: %s, %d of %d alive" % [
			WorldTables.faction_name(s["defender"] as String) if (s["defender"] as String) != "" else "Independent", s["def_alive"] as int, s["def_total"] as int]))
	v.add_child(_line("Still to enter: %d" % (s["reserve"] as int)))
	var stn := m.live.station()
	if stn != null and is_instance_valid(stn):
		v.add_child(_line("%s attack %s" % [WorldTables.faction_name(s["attacker"] as String), InspectorInfo.name_of(stn)], InspectorUi.TEXT))
	v.add_child(InspectorUi.button("Frame the battle", func() -> void: _frame_battle()))
	return box


func _focus_body(b: VoxelBody) -> void:
	if b == null or not is_instance_valid(b):
		ctx.say("That ship is gone")
		return
	ctx.select(b)
	ctx.cam.focus(b)


func _follow_body(b: VoxelBody) -> void:
	if b == null or not is_instance_valid(b):
		ctx.say("That ship is gone")
		return
	ctx.select(b)
	ctx.cam.orbit(b)
	ctx.say("Following %s. Drag with the right mouse button to turn, wheel to zoom." % InspectorInfo.name_of(b))


# --- tab: log ------------------------------------------------------------------------------------------------

func _build_log() -> void:
	var st := _state()
	_content.add_child(InspectorUi.heading("Event log"))
	_content.add_child(_line("Finished events, newest first. The game keeps the last %d." % FactionSim.LOG_MAX))
	var kinds := PackedStringArray(["All types"])
	for k in WorldTables.KIND_WORDS:
		kinds.append(k)
	var type_opt := InspectorUi.option(kinds, _log_kind + 1, func(i: int) -> void:
		_log_kind = i - 1
		_remember({})
		_rebuild(true))
	var fac_ids: Array[String] = [""]
	var fac_names := PackedStringArray(["All factions"])
	for id in st.sim.faction_ids():
		fac_ids.append(id)
		fac_names.append(WorldTables.faction_name(id))
	var fac_opt := InspectorUi.option(fac_names, maxi(fac_ids.find(_log_fac), 0), func(i: int) -> void:
		_log_fac = fac_ids[i]
		_remember({})
		_rebuild(true))
	_content.add_child(InspectorUi.row([type_opt, fac_opt]))
	var rows := WorldTables.log(st, {"kind": _log_kind, "faction": _log_fac})
	if rows.is_empty():
		_content.add_child(_line("The log is empty. Advance time to see events."))
	for r in rows:
		var btns: Array = []
		if (r["target"] as int) >= 0:
			btns.append(_go_btn(r["target"] as int))
		_content.add_child(_title_row(r["colour"] as Color, "%s, %s" % [r["time"] as String, r["type"] as String], btns))
		_content.add_child(_line(r["text"] as String))


# --- tab: source ---------------------------------------------------------------------------------------------

func _save_sig() -> String:
	var out := ""
	for f in _save_slots():
		out += f
	return out


## Slots found in the save folder (names without .json), "auto" and "quick" first. Read only.
func _save_slots() -> PackedStringArray:
	var out := PackedStringArray()
	var d := DirAccess.open(SaveGame.dir())
	if d == null:
		return out
	for f in d.get_files():
		if f.ends_with(".json"):
			out.append(f.get_basename())
	out.sort()
	for first: String in ["quick", "auto"]:
		var i := out.find(first)
		if i > 0:
			out.remove_at(i)
			out.insert(0, first)
	return out


func _build_source() -> void:
	_content.add_child(InspectorUi.heading("Source of the galaxy"))
	_content.add_child(_line("Every source opens as a copy. This page never writes a save."))
	if InspectorBoot.return_state != null:
		_content.add_child(InspectorUi.heading("Current game"))
		_content.add_child(InspectorUi.button("Open the game you came from", _open_current))
	_content.add_child(InspectorUi.heading("New galaxy"))
	var st := _state()
	var start_seed := st.galaxy.seed if st != null else Main.DEFAULT_SEED
	_seed_spin = InspectorUi.spin(1.0, 999999.0, 1.0, float(start_seed), Callable())
	_content.add_child(InspectorUi.row([InspectorUi.label("Seed"), _seed_spin]))
	_content.add_child(InspectorUi.row([InspectorUi.button("Open this seed", func() -> void: _open_new(int(_seed_spin.value))),
			InspectorUi.button("Random", _open_random)]))
	_content.add_child(InspectorUi.heading("Load save"))
	var slots := _save_slots()
	if slots.is_empty():
		_content.add_child(_line("No saves found."))
	for slot in slots:
		var path := SaveGame.path_of(slot)
		var info := SaveGame.peek(path)
		var text := slot
		if info["ok"] as bool:
			text = "%s: in %s, played %s, seed %s" % [slot, info["system"] as String, _play_time(info["play_time"] as float), info["seed"] as String]
		else:
			text = "%s: cannot be read" % slot
		var open_b := InspectorUi.button("Open", _open_save.bind(slot))
		open_b.disabled = not (info["ok"] as bool)
		_content.add_child(_title_row(InspectorUi.ACCENT, text, [open_b]))


static func _play_time(seconds: float) -> String:
	var s := maxi(int(seconds), 0)
	return "%d h %02d min" % [s / 3600, (s % 3600) / 60]


func _open_state(st: GameState, label: String) -> void:
	if st == null:
		ctx.say("Could not open: no state")
		return
	_close_map()
	_source_label = label   # `leave` writes the page state again: it must already carry the new label
	_remember({"scroll": 0})
	_args().erase("arrive")
	InspectorBoot.open_world(get_tree(), st, -1)


func _open_current() -> void:
	if InspectorBoot.return_state == null:
		return
	_open_state(SaveGame.clone_state(InspectorBoot.return_state), "Current game (copy)")


func _open_new(seed_value: int) -> void:
	_open_state(GameState.new_game(seed_value), "New galaxy (seed %d)" % seed_value)


func _open_random() -> void:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var s := rng.randi_range(1, 999999)
	_seed_spin.value = float(s)
	_open_new(s)


func _open_save(slot: String) -> void:
	var st := SaveGame.read(SaveGame.path_of(slot))
	if st == null:
		ctx.say("Cannot read save %s: %s" % [slot, SaveGame.last_error])
		return
	_open_state(st, "Save %s (copy)" % slot)


# --- go there, watch, frame ------------------------------------------------------------------------------------

## Camera into system `system_id`: the same game state (time kept) is booted again with that current system.
func _go(system_id: int, watch: bool) -> void:
	var m := ctx.main
	if m == null or not is_instance_valid(m) or _state() == null:
		return
	if system_id < 0 or system_id >= _state().galaxy.systems.size():
		return
	if system_id == _state().current_system:
		ctx.say("You are already in %s" % _state().galaxy.get_system(system_id).name)
		_frame_system()
		return
	var snap := SaveGame.clone_state(m.save.capture())
	if snap == null:
		ctx.say("Could not copy the state")
		return
	_close_map()
	_remember({"arrive": system_id, "watch": watch})
	ctx.say("Going to %s ..." % _state().galaxy.get_system(system_id).name)
	InspectorBoot.open_world(get_tree(), snap, system_id)


func _alive() -> bool:
	return is_inside_tree() and ctx != null and ctx.main != null and is_instance_valid(ctx.main) and ctx.main.is_inside_tree()


## After a jump: wait (bounded) until the system is built, with `watch` also until a fight there is live, then frame.
func _arrive(watch: bool) -> void:
	_arriving = true
	var m := ctx.main
	var frames := 0
	while _alive() and frames < TIP_ARRIVE_FRAMES and (m.system == null or m.system.npc_stations().is_empty()):
		await get_tree().process_frame
		frames += 1
	frames = 0
	while watch and _alive() and frames < TIP_LIVE_FRAMES and not (m.live != null and m.live.is_active()):
		await get_tree().process_frame
		frames += 1
	frames = 0
	while watch and _alive() and frames < TIP_ARRIVE_FRAMES and m.live != null and m.live.is_active() and m.live.ships().is_empty():
		await get_tree().process_frame
		frames += 1
	if not _alive():
		return
	_frame_system()
	_arriving = false
	if watch and not (m.live != null and m.live.is_active()):
		ctx.say("No fight is live here yet. Advance time or wait for the attackers to arrive.")
	_refresh_header()
	_rebuild(true)


## A live battle when there is one, else the main station of the system.
func _frame_system() -> void:
	var m := ctx.main
	if m.live != null and is_instance_valid(m.live) and m.live.is_active() and _frame_battle():
		return
	var best: NpcStation = null
	if m.system != null and is_instance_valid(m.system):
		for s in m.system.npc_stations():
			if not is_instance_valid(s) or s.kind == NpcStation.Kind.WRECK:
				continue
			if best == null or (s.large and not best.large):
				best = s
	if best != null:
		ctx.select(best)
		ctx.cam.focus(best)
	elif m.is_home() and m.station != null and is_instance_valid(m.station):
		ctx.cam.focus(m.station)
	else:
		ctx.say("No station in this system")


## Camera on the middle of the live ships. False when nobody flies.
func _frame_battle() -> bool:
	var ships := ctx.main.live.ships()
	if ships.is_empty():
		ctx.say("No ships in the battle yet")
		return false
	var centre := Vector3.ZERO
	for s in ships:
		centre += s.global_position
	centre /= float(ships.size())
	var spread := 0.0
	for s in ships:
		spread = maxf(spread, s.global_position.distance_to(centre))
	var eye := centre + Vector3(0.6, 0.45, 1.0).normalized() * maxf(spread * 1.8 + 90.0, 160.0)
	ctx.cam.look_from(eye, centre)
	return true


# --- time ----------------------------------------------------------------------------------------------------

func _counts() -> Dictionary:
	var st := _state()
	var sim := st.sim
	var ids := {}
	for l in sim.log:
		ids[(l["id"] as int)] = true
	var flips := 0
	for r in sim.records:
		flips += r.flips
	return {"seq": sim.event_seq, "log_ids": ids, "flips": flips}


func _advance(seconds: float, label: String) -> void:
	var m := ctx.main
	if _sim_off():
		ctx.say(SIM_OFF)
		_jump_line.text = SIM_OFF
		return
	ctx.say("Advancing %s ..." % label)
	await get_tree().process_frame
	if not _alive():
		return
	var before := _counts()
	m.director.debug_advance(seconds)
	var after := _counts()
	var started := (after["seq"] as int) - (before["seq"] as int)
	var ended := 0
	var old := before["log_ids"] as Dictionary
	for k: Variant in after["log_ids"] as Dictionary:
		if not old.has(k):
			ended += 1
	var flipped := (after["flips"] as int) - (before["flips"] as int)
	_jump_line.text = "%s: %d events started, %d ended, %d systems flipped. Jumps resolve fights at once; to watch one, run 1x to 16x until a raid is planned." % [label, started, ended, flipped]
	ctx.say(_jump_line.text)
	_refresh_header()
	_rebuild(true)


# --- galaxy map ----------------------------------------------------------------------------------------------

func _map_layer() -> CanvasLayer:
	var m := ctx.main
	return m.galaxy_map.get_parent() as CanvasLayer if m != null and m.galaxy_map != null else null


## The map lives on the HUD layer, which the observer hides: show the layer (without the HUD itself) while it is open.
func _toggle_map() -> void:
	var m := ctx.main
	if m == null or m.galaxy_map == null or not is_instance_valid(m.galaxy_map):
		ctx.say("The galaxy map is not available")
		return
	if m.galaxy_map.is_open():
		_close_map()
		return
	var layer := _map_layer()
	if layer != null:
		layer.visible = true
		# Above the inspector shell (layer 30), so panels and labels cannot bleed through the map.
		_map_layer_was = layer.layer
		layer.layer = 40
		if _map_close == null or not is_instance_valid(_map_close):
			_map_close = InspectorUi.button("Close galaxy map", _close_map)
			_map_close.position = Vector2(16, 16)
		if _map_close.get_parent() == null:
			layer.add_child(_map_close)
		_map_close.visible = true
	if not m.galaxy_map.visibility_changed.is_connected(_on_map_visibility):
		m.galaxy_map.visibility_changed.connect(_on_map_visibility)
	_map_hud_was = m.hud.visible if m.hud != null else false
	if m.hud != null:
		m.hud.visible = false
	m.galaxy_map.toggle()
	if not m.galaxy_map.is_open():
		_close_map()
		return
	if _map_btn != null:
		_map_btn.text = "Close galaxy map" if m.galaxy_map.is_open() else "Galaxy map"


## The map can also close by itself (Esc, J): put the layers back.
func _on_map_visibility() -> void:
	var m := ctx.main if ctx != null else null
	if m != null and is_instance_valid(m) and m.galaxy_map != null and not m.galaxy_map.is_open():
		_close_map()


func _close_map() -> void:
	var m := ctx.main if ctx != null else null
	if m == null or not is_instance_valid(m) or m.galaxy_map == null or not is_instance_valid(m.galaxy_map):
		return
	if m.galaxy_map.is_open():
		m.galaxy_map.close()
	var layer := _map_layer()
	if layer != null:
		layer.visible = false
		layer.layer = _map_layer_was
	if _map_close != null and is_instance_valid(_map_close):
		_map_close.visible = false
	if m.hud != null:
		m.hud.visible = _map_hud_was
	if _map_btn != null and is_instance_valid(_map_btn):
		_map_btn.text = "Galaxy map"


# --- info panel ----------------------------------------------------------------------------------------------

func info_rows(body: VoxelBody) -> Array[PackedStringArray]:
	var out: Array[PackedStringArray] = []
	var st := _state()
	if body == null or not is_instance_valid(body) or st == null or st.sim == null or ctx == null or ctx.main == null:
		return out
	var m := ctx.main
	var live_on := m.live != null and is_instance_valid(m.live) and m.live.is_active()
	if body is Ship:
		var ship := body as Ship
		if live_on:
			var side := m.live.side_of(ship)
			if side != "":
				out.append(PackedStringArray(["Battle side", side]))
				var ev := st.sim.event(m.live.event_id())
				if ev != null:
					out.append(PackedStringArray(["Event", ev.label(st.galaxy)]))
		out.append(PackedStringArray(["Role", WorldTables.role_of(m, ship)]))
	elif body is NpcStation:
		out.append_array(WorldTables.station_rows(st, st.current_system))
	return out
