class_name MissionLog
extends Control
## The mission log, shown on O: active missions, one line each with its progress (docs/plan-world-1.md, P2; the record
## format is in `GameState`), and the pages "Goals", "Chronicle" and "Story" (`Lore`). The missions page is not modal; the others
## take the mouse, so he can click and scroll. Where a game keeps no records (`Ambitions.active`) there are no pages.

enum Page { MISSIONS, GOALS, CHRONICLE, STORY }

const PAGE_NAMES: Array[String] = ["Missions", "Goals", "Chronicle", "Story"]
const GOALS_WIDTH := 1180.0
const CHRONICLE_HEIGHT := 470.0
## The goals and the chronicle change slowly, and reading the progress looks at whole grids.
const REDRAW_S := 0.5

const MARGIN := 28.0
const TOP := 250.0   ## the radar disc ends at y 216 (HudRadar): the log starts 6 px below it
const WIDTH := 560.0
const FONT_SIZE := 17
const CHART_FONT := 15
const CHART_HEAD_H := 30.0
const CHART_ROW_H := 21.0

var state: GameState
## The station panel on the same edge (Main sets it): the log opens to its right.
var beside: StationPanel
var page: Page = Page.MISSIONS
var _font: Font
var _scroll := 0
var _since_draw := 0.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP   # `_has_point` says where
	position = Vector2.ZERO
	_font = ThemeDB.fallback_font
	visible = false
	_fit()
	if get_viewport() != null:
		get_viewport().size_changed.connect(_fit)


func _fit() -> void:
	size = get_viewport_rect().size


func _main() -> Main:
	var n := get_parent()
	while n != null and not (n is Main):
		n = n.get_parent()
	return n as Main


func toggle() -> void:
	if visible:
		close()
	else:
		_open(Page.MISSIONS)


func _open(to: Page) -> void:
	visible = true
	_resolve()
	_set_page(to)


func close() -> void:
	visible = false
	page = Page.MISSIONS
	UiModal.close(self)


func _set_page(to: Page) -> void:
	page = to
	_scroll = 0
	if page == Page.MISSIONS:
		UiModal.close(self)
	else:
		UiModal.open(self)
	queue_redraw()


func _resolve() -> void:
	if state == null:
		var m := _main()
		if m != null:
			state = m.state


## Whether this game has the two other pages.
func _records() -> bool:
	var m := _main()
	return m != null and m.chronicle != null and Ambitions.active(m)


func _process(delta: float) -> void:
	if not visible:
		return
	if page != Page.MISSIONS and not _records():
		_set_page(Page.MISSIONS)
	_since_draw += delta
	if page == Page.MISSIONS or _since_draw >= REDRAW_S:
		_since_draw = 0.0
		queue_redraw()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("log_page") and not event.is_echo():
		var m := _main()
		# In build mode the same key opens the build library; another modal screen keeps its keys.
		if not _records() or m.build.active or StartScreen.title_open or (UiModal.is_open() and UiModal.top() != self):
			return
		if visible:
			_set_page(((page + 1) % PAGE_NAMES.size()) as Page)
		else:
			_open(Page.GOALS)
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("pause") and visible and page != Page.MISSIONS and UiModal.top() == self:
		close()
		get_viewport().set_input_as_handled()


## On the missions page only the tabs take the mouse, and only while it is free.
func _has_point(point: Vector2) -> bool:
	if page != Page.MISSIONS:
		return block().has_point(point)
	return Input.mouse_mode != Input.MOUSE_MODE_CAPTURED and _records() \
			and tab_rects().any(func(r: Rect2) -> bool: return r.has_point(point))


func _gui_input(event: InputEvent) -> void:
	var click := event as InputEventMouseButton
	if click == null or not click.pressed or not visible or not _records():
		return
	var box := block()
	if click.button_index == MOUSE_BUTTON_LEFT:
		var tabs := tab_rects()
		for i in tabs.size():
			if tabs[i].has_point(click.position):
				_set_page(i as Page)
				accept_event()
				return
		if page == Page.GOALS:
			var rows := RecordsPage.goal_rects(box)
			for id: String in rows:
				if (rows[id] as Rect2).has_point(click.position) and not Ambitions.done(state, id):
					_main().chronicle.pin(id)
					queue_redraw()
	elif page in [Page.CHRONICLE, Page.STORY] and (click.button_index == MOUSE_BUTTON_WHEEL_UP or click.button_index == MOUSE_BUTTON_WHEEL_DOWN):
		var step := -3 if click.button_index == MOUSE_BUTTON_WHEEL_UP else 3
		var most := maxi((RecordsPage.chronicle_rows(state) if page == Page.CHRONICLE else RecordsPage.story_rows(state)).size() - RecordsPage.chronicle_fit(box), 0)
		_scroll = clampi(_scroll + step, 0, most)
		queue_redraw()
	accept_event()


## The tabs of the open log, by `Page`.
func tab_rects() -> Array[Rect2]:
	var out: Array[Rect2] = []
	var box := block()
	if not box.has_area() or _font == null:
		return out
	var x := box.position.x + 6.0
	for text in PAGE_NAMES:
		var w := _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 19).x + 14.0
		out.append(Rect2(x, box.position.y + 4.0, w, 26.0))
		x += w + 4.0
	return out


## One line for mission record `m`, e.g. "Clear pirates in Vael Theta 2/4".
static func line(m: Dictionary, galaxy: Galaxy) -> String:
	var kind := m.get("kind", "") as String
	var sysname := _system_name(galaxy, m.get("system", -1) as int)
	var progress := m.get("progress", 0.0) as float
	var units := m.get("units", 0.0) as float
	var item := m.get("item", "") as String
	var left := m.get("missing", {}) as Dictionary   # open amounts after a part was handed in
	match kind:
		"clear":
			return "Clear pirates in %s %d/%d" % [sysname, int(progress), m.get("kills", 0) as int]
		"haul":
			return "Haul %d Freight to %s" % [int(units), sysname]
		"deliver":
			return "Deliver %s to %s: %d/%d" % [Economy.item_name(item), sysname, int(progress), int(units)]
		"ship_order":
			return "Ship order: " + (spec_text(m.get("spec", {}) as Dictionary) if left.is_empty() else "still needs " + MissionBoard.amounts(left))
		"scan":
			var total := int(units) if units > 0.0 else (m.get("kills", 0) as int)
			return "Scan wrecks %d/%d" % [int(progress), total]
		"showcase":
			return "Showcase: beauty %d/%d" % [int(progress), m.get("score", 0) as int]
		"repair_gate":
			return "Repair gate %s: bring %s" % [_link_name(galaxy, m.get("link", -1) as int),
					repair_cost_text(galaxy, m) if left.is_empty() else MissionBoard.amounts(left)]
		# Situational kinds (docs/plan-faction-sim.md, F4): the record keys are `system`, `progress`, `units`,
		# `item`, `kills`, and `spec.enemy` (the faction a strike is aimed at).
		"defend":
			var k := int(progress)
			return "Defend %s: %d kill%s" % [sysname, k, "" if k == 1 else "s"]
		"resupply":
			return "Resupply %s: bring %d %s" % [sysname, maxi(roundi(units - progress), 0), Economy.item_name(item)]
		"supply":
			return "Supply %s: bring %d %s" % [sysname, maxi(roundi(units - progress), 0), Economy.item_name(item)]
		"escort":
			return "Escort convoy to %s outpost" % sysname
		"strike":
			# F4 stores the target faction in spec.enemy; a top-level "enemy" is accepted as a fallback.
			var spec := m.get("spec", {}) as Dictionary
			var enemy := GalaxyMap.faction_name(spec.get("enemy", m.get("enemy", "")) as String)
			var total := m.get("kills", 0) as int
			return "Strike %s at %s: %d/%d" % [enemy, sysname, int(progress), total]
	var title := m.get("title", "") as String
	return title if title != "" else "Mission"


## "Corvette, 20-30 m, >= 1200 cells, 12 thruster units, 12 cargo units" from a ship_order spec.
static func spec_text(spec: Dictionary) -> String:
	var parts := PackedStringArray()
	var cls := ShipClasses.get_def(spec.get("class", "") as String)
	if cls != null:
		parts.append(cls.display_name)
		parts.append("%d-%d m" % [roundi(cls.length_min_m), roundi(cls.length_max_m)])
	var cells := spec.get("min_cells", 0) as int
	if cells > 0:
		parts.append(">= %d cells" % cells)
	var mods := spec.get("modules", {}) as Dictionary
	for k: Variant in mods:
		var id := int(str(k))
		var n := mods[k] as float if mods[k] is float else float(mods[k] as int)
		if id >= 0 and id < Blocks.COUNT:
			var label := Blocks.NAME[id].to_lower()
			if id == Blocks.THRUSTER_M or id == Blocks.THRUSTER_L:
				label = "thruster"
			elif id == Blocks.CARGO_M or id == Blocks.CARGO_L:
				label = "cargo"
			parts.append("%d %s units" % [roundi(n), label])
	return ", ".join(parts)


## "30 Steel, 10 Parts": GATE_REPAIR_COST times (1 + ring / 3) of the lane's inner system.
static func repair_cost_text(galaxy: Galaxy, m: Dictionary) -> String:
	var ring := 0
	var lid := m.get("link", -1) as int
	if lid >= 0 and lid < galaxy.links.size():
		var l := galaxy.links[lid]
		ring = maxi(galaxy.get_system(l["a"] as int).ring, galaxy.get_system(l["b"] as int).ring)
	var parts := PackedStringArray()
	for item: String in Economy.GATE_REPAIR_COST:
		var n := (Economy.GATE_REPAIR_COST[item] as float) * (1.0 + float(ring) / 3.0)
		parts.append("%d %s" % [roundi(n), Economy.item_name(item)])
	return ", ".join(parts)


static func _system_name(galaxy: Galaxy, id: int) -> String:
	var s := galaxy.get_system(id) if galaxy != null else null
	return s.name if s != null else "unknown system"


static func _link_name(galaxy: Galaxy, link_id: int) -> String:
	if galaxy == null or link_id < 0 or link_id >= galaxy.links.size():
		return "?"
	var l := galaxy.links[link_id]
	return "%s - %s" % [_system_name(galaxy, l["a"] as int), _system_name(galaxy, l["b"] as int)]


## Lines of all active missions of `st`.
static func lines(st: GameState) -> PackedStringArray:
	var out := PackedStringArray()
	for m in st.missions:
		out.append(line(m, st.galaxy))
	return out


## Screen rectangle the log covers, empty while it is closed.
func block() -> Rect2:
	if not visible or state == null:
		return Rect2()
	var x := MARGIN
	if beside != null and beside.block().has_area():
		x = beside.block().end.x + 20.0
	var at := Vector2(x - 12, TOP - 28)
	var view := get_viewport_rect().size
	match page:
		Page.GOALS:
			return Rect2(at, Vector2(minf(GOALS_WIDTH, view.x - at.x - 4.0), RecordsPage.goals_height()))
		Page.CHRONICLE, Page.STORY:
			return Rect2(at, Vector2(WIDTH, minf(CHRONICLE_HEIGHT, view.y - at.y - 20.0)))
	var charts := chart_lines()
	return Rect2(at, Vector2(WIDTH, maxf(state.missions.size(), 1) * 24.0 + 44.0
			+ (0.0 if charts.is_empty() else CHART_HEAD_H + CHART_ROW_H * charts.size())))


## The rows under the missions: the charts and the logs he has begun to read, [{"text", "log": bool}].
func chart_lines() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if _font == null:
		return out
	for c in SignalInfo.chart_rows(state):
		out.append({"text": c["head"], "log": false})
		for line: String in c["log"] as Array[String]:
			for row in SignalInfo.wrap(_font, line, CHART_FONT, WIDTH - 40.0):
				out.append({"text": row, "log": true})
	return out


func _draw() -> void:
	var box := block()
	if not box.has_area() or _font == null:
		return
	var x := box.position.x + 12.0
	draw_rect(box, Color(0.03, 0.04, 0.07, 0.8 if page == Page.MISSIONS else 0.92))
	if _records():
		_draw_tabs(box)
	else:
		_font.draw_string(get_canvas_item(), Vector2(x, TOP - 4), InputSetup.expand("Missions ({mission_log})"), HORIZONTAL_ALIGNMENT_LEFT, -1.0, 19, Color(0.55, 0.85, 1.0))
	if page == Page.GOALS:
		RecordsPage.draw_goals(self, _font, box, _main())
		return
	if page == Page.CHRONICLE:
		RecordsPage.draw_rows(self, _font, box, RecordsPage.chronicle_rows(state), _scroll, "Nothing to tell yet")
		return
	if page == Page.STORY:
		RecordsPage.draw_rows(self, _font, box, RecordsPage.story_rows(state), _scroll, RecordsPage.NO_STORY)
		return
	var ls := lines(state)
	var y := TOP + 26.0
	if ls.is_empty():
		_font.draw_string(get_canvas_item(), Vector2(x, y), "No active missions", HORIZONTAL_ALIGNMENT_LEFT, -1.0, FONT_SIZE, Color(0.85, 0.93, 1.0, 0.6))
		y += 24.0
	for t in ls:
		_font.draw_string(get_canvas_item(), Vector2(x, y), t, HORIZONTAL_ALIGNMENT_LEFT, WIDTH - 24.0, FONT_SIZE, Color(0.9, 0.95, 1.0))
		y += 24.0
	var charts := chart_lines()
	if charts.is_empty():
		return
	_font.draw_string(get_canvas_item(), Vector2(x, y + 6.0), "Charts", HORIZONTAL_ALIGNMENT_LEFT, -1.0, FONT_SIZE, Color(0.55, 0.85, 1.0))
	y += CHART_HEAD_H
	for c in charts:
		var of_log := c["log"] as bool
		_font.draw_string(get_canvas_item(), Vector2(x + (16.0 if of_log else 0.0), y), c["text"] as String, HORIZONTAL_ALIGNMENT_LEFT,
				-1.0, CHART_FONT, Color(0.85, 0.93, 1.0, 0.75) if of_log else Color(0.9, 0.95, 1.0))
		y += CHART_ROW_H


func _draw_tabs(box: Rect2) -> void:
	var tabs := tab_rects()
	for i in tabs.size():
		if i == page:
			draw_rect(tabs[i], Color(0.55, 0.85, 1.0, 0.18))
		_font.draw_string(get_canvas_item(), Vector2(tabs[i].position.x + 7.0, TOP - 4), PAGE_NAMES[i], HORIZONTAL_ALIGNMENT_LEFT,
				-1.0, 19, Color(0.55, 0.85, 1.0, 1.0 if i == page else 0.6))
	var hint := InputSetup.expand("{mission_log}: close  {log_page}: next page")
	var w := _font.get_string_size(hint, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13).x
	_font.draw_string(get_canvas_item(), Vector2(box.end.x - w - 10.0, TOP - 5), hint, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13,
			Color(0.85, 0.93, 1.0, 0.6))
