class_name StationPanel
extends Control
## Compact station readout: storage per item with production, shipyard level and the docking
## hint. Shown while the player is within `station_panel_range_mult` x dock range of the home station
## or of his outpost in the system he is in.

const COL_TEXT := Color(0.85, 0.93, 1.0, 0.95)
const COL_DIM := Color(0.85, 0.93, 1.0, 0.6)
const COL_GOOD := Color(0.5, 1.0, 0.6)
const COL_BAD := Color(1.0, 0.8, 0.3)
const COL_ACCENT := Color(0.35, 0.9, 1.0)
const MARGIN := 28.0
const WIDTH := 330.0
const ROW := 24.0
const TOP := 250.0   ## the radar disc ends at y 216 (HudRadar): the panel starts below it, like the mission log

var station: Station
var ship: Ship
var hud: Hud  ## set by main: the panel hides while building
## World 1: credits come from here (null = no credits line).
var state: GameState = null
## World 1: Callable returning the seconds until a raid hits the home station while the player is away,
## or a negative number when none is expected (P5 provides it; unset = never away).
var away_eta: Callable = Callable()

var _font: Font
var _def_at := -1.0
var _def_line := ""
var _prod_line := ""
var _rig_line := ""
var _rank_line := ""
var _rank_cells := -1
var _rank_at := 0.0
var _shown: Station = null  ## the station the cached lines are of
## Items whose stored number is lit after an unload -> seconds left.
var lit: Dictionary = {}


var _box := Rect2()


## Screen rectangle the panel covers, empty while it is hidden.
func block() -> Rect2:
	return _box if visible else Rect2()


## The raid on the home station while the player is away, "" when none is coming.
func away_text() -> String:
	return away_line(_away_eta())


## Lights the numbers of `items` for `unload_light_s` (the station just took them off the player's ship).
func light_up(items: Array[String]) -> void:
	for item in items:
		lit[item] = Tuning.g().unload_light_s


func _ready() -> void:
	var gate := TitleGate.new()
	gate.target = self
	add_child(gate)
	position = Vector2.ZERO
	_fit()
	get_viewport().size_changed.connect(_fit)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_font = ThemeDB.fallback_font


func _fit() -> void:
	size = get_viewport_rect().size


func _process(delta: float) -> void:
	for item: String in lit.keys():
		lit[item] = (lit[item] as float) - delta
		if (lit[item] as float) <= 0.0:
			lit.erase(item)
	# Not behind the title screen: it would show the default game's numbers, not the loaded one.
	visible = not StartScreen.title_open and (_near() or _away_eta() >= 0.0)
	if visible:
		queue_redraw()


## Seconds until the raid on the home station, -1 when none or when the provider is not set.
func _away_eta() -> float:
	if not away_eta.is_valid():
		return -1.0
	var v: Variant = away_eta.call()
	return (v as float) if (v is float or v is int) else -1.0


## "Away: raid in 150 s", "" for eta < 0.
static func away_line(eta: float) -> String:
	if eta < 0.0:
		return ""
	return "Away: raid in %d s" % ceili(eta)


## `s`, or its start with "..." when it is wider than `room` pixels.
static func cut_to(font: Font, s: String, fsize: int, room: float) -> String:
	if font.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize).x <= room:
		return s
	var out := s
	while out != "" and font.get_string_size(out + "...", HORIZONTAL_ALIGNMENT_LEFT, -1, fsize).x > room:
		out = out.left(-1)
	return out.strip_edges() + "..."


## "Credits 500 Cr".
static func credits_line(gs: GameState) -> String:
	return "Credits %d %s" % [gs.credits, Economy.CREDITS_NAME] if gs != null else ""


## Storage rows: the nine legacy items always, the four goods of the economy plan only while the station holds some
## (so the panel does not grow until the player has produced or bought one).
static func shown_items(st: Station) -> Array[String]:
	var out: Array[String] = []
	for item: String in Economy.ITEMS:
		if Economy.LEGACY_ITEMS.has(item) or (st != null and floori(st.amount(item)) > 0):
			out.append(item)
	return out


## "Rank: Yard, 310 of 450 to Bastion", "Rank: Wonder" at the top, "" without a game around it.
static func rank_line(st: Station, gs: GameState) -> String:
	if st == null or gs == null:
		return ""
	var r := HomeStanding.of(st, gs)
	if (r["next"] as int) == 0:
		return "Rank: %s" % (r["name"] as String)
	return "Rank: %s, %d of %d to %s" % [r["name"], r["score"] as int, r["next"] as int, HomeStanding.name_of((r["rank"] as int) + 1)]


## "Defense: 6 turrets (240 dmg/s), shield 7000" for a body with auto weapons or a shield generator,
## "Defense: none" without both.
static func defense_line(b: VoxelBody) -> String:
	if b == null or b.grid == null:
		return ""
	var turrets := 0
	for id in range(1, Blocks.COUNT):
		var d := Weapons.for_block(id)
		if d != null and d.control == "auto":
			turrets += b.grid.count_of(id)
	var st := Weapons.body_strength(b)
	var shield := roundi(st["shield"] as float)
	var drones := DesignSheet.drone_capacity(b.grid)
	if turrets == 0 and shield <= 0:
		return "Defense: none" if drones == 0 else "Defense: Drones %d" % drones
	var t := "Defense: %d turret%s (%d dmg/s)" % [turrets, "" if turrets == 1 else "s", roundi(st["dps"] as float)]
	if shield > 0:
		t += ", shield %d" % shield
	if drones > 0:
		t += " \u00b7 Drones %d" % drones
	return t


## Kits in storage as "Turret kit x2", in `Economy.KIT_ITEMS` order, only those with at least one.
static func kit_lines(st: Station) -> Array[String]:
	var out: Array[String] = []
	if st == null:
		return out
	for id: int in Economy.KIT_ITEMS:
		var item := Economy.KIT_ITEMS[id] as String
		var n := floori(st.amount(item) + 0.0001)
		if n > 0:
			out.append("%s x%d" % [Economy.item_name(item), n])
	return out


## The station the readout is of: home or his outpost, whichever is in range; null without one.
## Not while building: the build panel shows the stock.
func shown_station() -> Station:
	if hud != null and hud.build_mode:
		return null
	if is_instance_valid(station) and _within(station):
		return station
	var m := hud._main() if hud != null else null
	var own: Station = m.outposts.here() if m != null and m.outposts != null else null
	return own if own != null and _within(own) else null


func title_of(st: Station) -> String:
	var m := hud._main() if hud != null else null
	var id := m.outposts.id_of(st) if m != null and m.outposts != null else ""
	if id != "":
		return Outposts.entry(m.state, id).get("name", "Outpost") as String
	return state.home_title("Station") if state != null else "Station"


func _near() -> bool:
	return shown_station() != null


func _within(st: Station) -> bool:
	if not is_instance_valid(ship) or not st.is_alive() or not ship.alive:
		return false
	# The home station is detached from the tree while the player is in another system.
	if not st.is_inside_tree() or not ship.is_inside_tree():
		return false
	var d := st.com_world().distance_to(ship.centre_world())
	return d <= st.dock_range(ship) * Tuning.g().station_panel_range_mult


func _text(pos: Vector2, s: String, col: Color, fsize := 17, align := HORIZONTAL_ALIGNMENT_LEFT, width := -1.0) -> void:
	_font.draw_string(get_canvas_item(), pos + Vector2(1.5, 1.5), s, align, width, fsize, Color(0, 0, 0, 0.6))
	_font.draw_string(get_canvas_item(), pos, s, align, width, fsize, col)


func _draw() -> void:
	var away := away_line(_away_eta())
	var st := shown_station()
	if st == null:
		if away != "":
			_text(Vector2(MARGIN, TOP), away, COL_BAD, 20)
		_box = Rect2(MARGIN - 12, TOP - 22, WIDTH, 30) if away != "" else Rect2()
		return
	var home := is_same(st, station)
	if not is_same(st, _shown):
		# Another station: nothing cached is about this one.
		_shown = st
		_def_at = -1.0
		_prod_line = ""
		_rig_line = ""
		_rank_line = ""
		_rank_cells = -1
		_rank_at = 0.0
	var rates := st.production_rates()
	var x := MARGIN
	var y := TOP
	var kits := kit_lines(st)
	var extra := (1 if state != null else 0) + kits.size() + (1 if away != "" else 0) + 1 + (1 if _prod_line != "" else 0) \
			+ (1 if _rank_line != "" else 0) + (1 if _rig_line != "" else 0)
	var shown := shown_items(st)
	# An outpost has no "No shipyard" line: a yard is only named when it has one.
	var head := 2 if home or st.has_shipyard() else 1
	var h := ROW * (shown.size() + head + extra) + 22.0
	_box = Rect2(x - 12, y - 28, WIDTH, h)
	draw_rect(_box, Color(0, 0, 0, 0.35))
	var note := "Storage unlimited" if Tuning.g().unlimited_storage else "Storage per item %d" % roundi(st.capacity())
	var room := WIDTH - 24.0 - _font.get_string_size(note, HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x - 12.0
	_text(Vector2(x, y), cut_to(_font, title_of(st), 20, room), COL_ACCENT, 20)
	_text(Vector2(x, y), note, COL_DIM, 14, HORIZONTAL_ALIGNMENT_RIGHT, WIDTH - 24.0)
	y += ROW + 4.0
	for item in shown:
		var have := st.amount(item)
		var full := have >= st.capacity() - 0.01
		_text(Vector2(x, y), Economy.ITEM_NAME[item] as String, COL_TEXT)
		var num_col := COL_BAD if full else COL_TEXT
		if lit.has(item):
			# The number the unload just raised: a bar behind it and bright green, fading out at the end.
			var k := clampf(lit[item] as float, 0.0, 1.0)
			draw_rect(Rect2(x + 98.0, y - 16.0, 68.0, 21.0), Color(COL_GOOD, 0.3 * k))
			num_col = num_col.lerp(COL_GOOD, k)
		_text(Vector2(x + 100.0, y), "%d" % floori(have), num_col, 17, HORIZONTAL_ALIGNMENT_RIGHT, 60.0)
		var rate: float = rates.get(item, 0.0)
		if absf(rate) > 0.05:
			_text(Vector2(x + 172.0, y), "%+.0f / min" % rate, COL_GOOD if rate > 0.0 else COL_DIM, 15)
		y += ROW
	if st.has_shipyard():
		_text(Vector2(x, y + 4.0), "Shipyard level %d" % st.shipyard_level, COL_TEXT)
	elif home:
		_text(Vector2(x, y + 4.0), "No shipyard", COL_BAD)
	y += ROW + 4.0 if head == 2 else 4.0
	if state != null:
		_text(Vector2(x, y), credits_line(state), COL_ACCENT)
		y += ROW
	for line in kits:
		_text(Vector2(x, y), line, COL_GOOD, 15)
		y += ROW
	if _rank_line != "":
		_text(Vector2(x, y), _rank_line, COL_TEXT, 15)
		y += ROW
	# Counting blocks walks the grid: twice a second is plenty.
	var now := Time.get_ticks_msec() * 0.001
	if now >= _def_at:
		_def_at = now + 0.5
		_def_line = defense_line(st)
		_prod_line = ProductionTab.summary(st)
		_rig_line = MiningRig.line(st)
	# The beauty in the rank reads every cell: only after a change, and not at every block he places.
	if home and now >= _rank_at and _rank_cells != st.grid.count:
		_rank_at = now + 5.0
		_rank_cells = st.grid.count
		_rank_line = rank_line(st, state)
	_text(Vector2(x, y), _def_line, COL_DIM if _def_line == "Defense: none" else COL_TEXT, 15)
	y += ROW
	if _prod_line != "":
		_text(Vector2(x, y), _prod_line, COL_TEXT, 15)
		y += ROW
	if _rig_line != "":
		_text(Vector2(x, y), cut_to(_font, _rig_line, 15, WIDTH - 24.0), COL_GOOD, 15)
		y += ROW
	if away != "":
		_text(Vector2(x, y), away, COL_BAD)
	_draw_hint(st)


## Distance from the top of the hint box to its text baseline, and the box height (font size 26).
const HINT_ASCENT := 26.0
const HINT_HEIGHT := 34.0


## The box of the centre hint ("Docked", "Slow down to dock") on a window of `view`: screen modals (the raid report) keep clear of it.
static func hint_rect(view: Vector2) -> Rect2:
	return Rect2(view.x * 0.5 - 300.0, view.y * 0.64 - HINT_ASCENT, 600.0, HINT_HEIGHT)


## The line while docked. Only mined ore flows into storage by itself; goods stay aboard, so the line says what they
## are for. `full`: the storage cannot take the ore.
static func dock_hint(state: GameState, ship: Ship, full: bool) -> String:
	if ship.ore_used() > 0.01:
		return "Storage full" if full else "Docked: unloading cargo"
	var run := state.trade_run if state != null else {}
	var item := run.get("item", "") as String
	if ship.goods.get(item, 0.0) as float < 1.0:
		run = {}
		item = ""
		for k: String in ship.goods:
			if (ship.goods[k] as float) >= 1.0 and (item == "" or (ship.goods[k] as float) > (ship.goods[item] as float)):
				item = k
	if item == "":
		return "Docked"
	var line := "%d %s on board" % [floori(ship.goods[item] as float), Economy.item_name(item)]
	var sale := run.get("sell", "") as String
	var entry := Trade.entry_of(state, sale) if sale != "" else {}
	return line if entry.is_empty() else "%s for %s" % [line, Trade.station_title(state, entry)]


func _draw_hint(st: Station) -> void:
	var hint := ""
	var col := COL_GOOD
	if st.is_docked(ship):
		var full := ship.ore_used() > 0.01 and st.storage_blocks(ship)
		hint = dock_hint(state, ship, full)
		if full:
			col = COL_BAD
	elif st.in_dock_range(ship):
		var m := get_tree().current_scene as Main
		var helm := Helm.of(m) if m != null else null
		var flown := helm != null and helm.status_line() != ""
		hint = "Autopilot: docking" if flown else "Slow down to dock"
		col = COL_GOOD if flown else COL_BAD
	if hint != "":
		var r := hint_rect(size)
		var over := _font.get_string_size(hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 26).x - r.size.x
		if over > 0.0:
			r = r.grow_individual(over * 0.5, 0.0, over * 0.5, 0.0)   # a long station name stays whole
		_text(Vector2(r.position.x, r.position.y + HINT_ASCENT), hint, col, 26, HORIZONTAL_ALIGNMENT_CENTER, r.size.x)
