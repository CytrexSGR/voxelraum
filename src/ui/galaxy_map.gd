class_name GalaxyMap
extends Control
## The galaxy map (J): systems, gate lanes and their state, route planning, jump drive target, known prices
## (docs/plan-world-1.md, P2; docs/plan-sandbox-2.md, step 1). Full screen modal (`UiModal`). The pure helpers (`to_screen`, `pick`,
## `lane_style`, `plan`, ...) are static so tests and the HUD use them without a scene.

enum LaneStyle { OPEN, LOCKED, DAMAGED }
## Faction simulation overlay (docs/plan-faction-sim.md, Player-facing): how a lane is marked as a front.
enum FrontStyle { NONE, TRUCE, WAR, BORDER }  ## BORDER: two builder owners at peace (the contested lanes of a young galaxy)

const BAND_NAMES: Array[String] = ["Rim", "Middle reaches", "Core"]
const KIND_NAMES: Array[String] = ["Trade post", "Shipyard", "Outpost", "Pirate nest", "Wreck", "Your outpost"]
const STANDING_NAMES: Array[String] = ["Hostile", "Neutral", "Friendly", "Allied"]
const MIN_SCALE := 1.5
const MAX_SCALE := 70.0
const HOME_SCALE := 11.0
const PANEL_W := 360.0
const HOLD_JUMP_S := 0.6
const CLICK_SLOP_PX := 5.0
const PICK_RADIUS_PX := 16.0
const DOT_R := 7.0

const COL_BACKDROP := Color(0.02, 0.03, 0.06, 1.0)
const COL_RING := Color(0.45, 0.6, 0.8, 0.16)
const COL_BAND := Color(0.6, 0.75, 0.95, 0.4)
const COL_LANE := Color(0.42, 0.58, 0.74, 0.85)
const COL_ROUTE := Color(0.45, 0.95, 1.0, 1.0)
const COL_OWN_LANE := Color(0.5, 1.0, 0.65)   # his own gate's lane
const COL_DAMAGED := Color(1.0, 0.55, 0.15, 1.0)
const COL_INDEPENDENT := Color(0.62, 0.64, 0.68)
const COL_PIRATES := Color(0.95, 0.2, 0.18)
const COL_TEXT := Color(0.85, 0.93, 1.0, 0.95)
const COL_DIM := Color(0.85, 0.93, 1.0, 0.6)
const COL_CURRENT := Color(1.0, 1.0, 1.0)
const COL_SELECT := Color(1.0, 0.92, 0.5)
const COL_FRONT := Color(1.0, 0.4, 0.1, 0.95)
const COL_TRADE_LOSS := Color(1.0, 0.3, 0.28)
const COL_TRADE_BLOCKED := Color(1.0, 0.45, 0.25, 0.85)
const COL_TRUCE := Color(0.7, 0.8, 0.95, 0.7)
const COL_BORDER := Color(0.95, 0.78, 0.45, 0.8)
const COL_FLAME := Color(1.0, 0.55, 0.1)
## Overlay thresholds (ANGENOMMEN, display only): a partial ring below this control, a flame below this station
## condition, a flip ring for this long, garrison power (RaidSim units, raider = 1.0) for the weak/strong words.
const CONTROL_RING_BELOW := 50.0
const CONDITION_FLAME_BELOW := 0.7
const FLIP_SHOW_S := 3600.0
const GARRISON_WEAK_BELOW := 2.0
const GARRISON_STRONG_FROM := 5.0
## Price layer: the colour range over the known sell prices of the shown good, and the line of its best run.
const COL_PRICE_LOW := Color(1.0, 0.36, 0.3)
const COL_PRICE_MID := Color(0.72, 0.74, 0.78)
const COL_PRICE_HIGH := Color(0.35, 1.0, 0.45)
const COL_RUN := Color(1.0, 0.82, 0.25, 0.95)
## Price blocks in the system panel: stations per system and goods per line.
const PANEL_STATIONS := 2
const PANEL_GOODS := 3
## Goods of an outpost's storage on the system card.
const PANEL_STOCK := 4
## His captains: marker and label, in the colour of those on his side.
const COL_CAPTAIN := Hud.COL_ALLY
const CAPTAIN_FONT := 13
const NAME_FONT := 13

## The deep array (`DeepArray`): its lanes, and a mark per kind of contact drawn in lines, in this order in a row.
const COL_ARRAY := Color(0.7, 0.55, 1.0)
const MARK_KINDS: Array[String] = ["raid", "nest", "wreck", "hull", "signal"]
const MARK_NAMES := {"raid": "Raid", "nest": "Stolen goods", "wreck": "Wreck", "hull": "Hull", "signal": "Signal"}
const MARK_COLOURS := {"raid": Color(1.0, 0.36, 0.3), "nest": Color(1.0, 0.82, 0.3), "wreck": Color(0.86, 0.88, 0.92), "hull": Color(0.45, 1.0, 0.6),
		"signal": Color(0.82, 0.66, 1.0)}
## Width of a mark in the row.
const MARK_PX := 12.0
## Event kind (SimEvent.Kind) -> the word before the countdown.
const EVENT_VERB: Array[String] = ["Raid", "Attack", "Counter-attack", "Strike", "Expansion", "Raid", "Siege"]

var state: GameState
var jump: JumpController
var player: Ship
var events: WorldEvents
var notifications: Notifications
## The map area view: {"centre": Vector2 ly, "scale": px per ly, "size": Vector2 area in px}.
var view: Dictionary = {"centre": Vector2.ZERO, "scale": HOME_SCALE, "size": Vector2(1280, 720)}
var selected := -1
## Fronts overlay (F in the map); default on.
var fronts := true
## Trade overlay (button in the panel, no key; only offered while the economy runs); default off.
var trade_overlay := false
## Price layer: the good whose known prices the map shows, "" = off (button in the panel and G).
var price_item := ""

var _t := 0.0
var _visited: Dictionary = {}
var _known: Dictionary = {}
var _visited_n := -1
var _cur_n := -1
## The array's system and reach (system id -> gates) and what it sees, {} and empty without one.
var _array_n := -1
var _reach: Dictionary = {}
var _contacts: Array[Dictionary] = []
## System id -> the running building site marked there (`SiteInfo.marks`).
var _sites: Dictionary = {}
var _finds: Dictionary = {}   ## `Signals.known`: system id -> text
var _plan: Dictionary = {}
var _plan_key := ""
var _pan := false
var _press_pos := Vector2.ZERO
var _press_moved := false
var _hold := -1.0
var _font: Font
var _panel: PanelContainer
var _title: Label
var _info: Label
var _btn_route: Button
var _btn_fly: Button
var _btn_jump: Button
var _btn_home: Button
var _btn_all: Button
var _btn_fronts: Button
var _btn_trade: Button
var _btn_prices: Button
var _run_label: Label
var _book: Array[Dictionary] = []
var _book_key := ""
var _price_data: Dictionary = {}
## The best run of `price_item`, searched over several frames.
var _run_feed := PriceBook.RunFeed.new()
var _price_key := ""
var _trade_data: Dictionary = {}
var _trade_key := ""
var _danger_cache: Dictionary = {}
var _panel_t := 0.0


# --- pure helpers -------------------------------------------------------------------------

## Band name of a ring: Rim (0-2, home lies on the rim), Middle reaches (3-4), Core (5-6).
static func band_name(ring: int) -> String:
	if ring <= 2:
		return BAND_NAMES[0]
	return BAND_NAMES[1] if ring <= 4 else BAND_NAMES[2]


static func make_view(centre: Vector2, scale: float, area: Vector2) -> Dictionary:
	return {"centre": centre, "scale": scale, "size": area}


static func to_screen(p: Vector2, v: Dictionary) -> Vector2:
	return (v["size"] as Vector2) * 0.5 + (p - (v["centre"] as Vector2)) * (v["scale"] as float)


static func to_world(s: Vector2, v: Dictionary) -> Vector2:
	return (v["centre"] as Vector2) + (s - (v["size"] as Vector2) * 0.5) / (v["scale"] as float)


## The nearest system within `radius_px` of `screen_pos`, -1 when none. `shown` limits the candidates
## (hidden systems cannot be picked); empty = every system.
static func pick(galaxy: Galaxy, v: Dictionary, screen_pos: Vector2, radius_px: float,
		shown := PackedInt32Array()) -> int:
	var best := -1
	var best_d := radius_px
	if shown.is_empty():
		for s in galaxy.systems:
			var d := to_screen(s.pos, v).distance_to(screen_pos)
			if d <= best_d:
				best_d = d
				best = s.id
	else:
		for id in shown:
			var s := galaxy.get_system(id)
			if s == null:
				continue
			var d := to_screen(s.pos, v).distance_to(screen_pos)
			if d <= best_d:
				best_d = d
				best = s.id
	return best


## "low" / "medium" / "high" for a pirate level (ring based, 0-6).
static func danger_label(level: int) -> String:
	if level <= 2:
		return "low"
	return "medium" if level <= 4 else "high"


## How a lane is drawn right now: OPEN (also locked with the reputation met and repaired lanes),
## LOCKED, DAMAGED.
static func lane_style(link: Dictionary, st: GameState) -> int:
	var raw := link["state"] as int
	if raw == Galaxy.Lane.OPEN:
		return LaneStyle.OPEN
	if st == null:
		return LaneStyle.LOCKED if raw == Galaxy.Lane.LOCKED else LaneStyle.DAMAGED
	if st.creative:
		return LaneStyle.OPEN
	if raw == Galaxy.Lane.LOCKED:
		return LaneStyle.OPEN if st.rep(link["faction"] as String) >= (link["rep"] as int) else LaneStyle.LOCKED
	return LaneStyle.OPEN if st.repaired_links.has(link["id"] as int) else LaneStyle.DAMAGED


## A lane is drawn when one end was visited or both ends are known; with neither end known it is hidden.
static func lane_visible(link: Dictionary, visited: Dictionary, known: Dictionary) -> bool:
	var a := link["a"] as int
	var b := link["b"] as int
	if visited.has(a) or visited.has(b):
		return true
	return known.has(a) and known.has(b)


static func station_label(kind: int, faction_id: String, gallery := false) -> String:
	var kn := KIND_NAMES[clampi(kind, 0, KIND_NAMES.size() - 1)]
	if kind == 3 or kind == 4 or faction_id == "":
		return kn
	var f := Factions.get_def(faction_id)
	var fname := f.display_name if f != null else faction_id
	if gallery or (kind == 2 and faction_id == "lumen"):
		return "%s gallery" % fname
	return "%s %s" % [fname, kn.to_lower()]


## The id of his outpost in `system`, "" without one (there is one per system at most).
static func outpost_in(st: GameState, system: int) -> String:
	var there := Outposts.entries_in(st, system)
	return "" if there.is_empty() else there[0]["id"] as String


## The goods in store at `station`, the largest stock first, at most `n`: [[item, units]].
static func stored_top(station: Station, n: int) -> Array[Array]:
	var out: Array[Array] = []
	for item: String in Economy.ITEMS:
		var units := floori(station.amount(item) + 0.0001)
		if units > 0:
			out.append([item, units])
	out.sort_custom(func(a: Array, b: Array) -> bool:
		if (a[1] as int) != (b[1] as int):
			return (a[1] as int) > (b[1] as int)
		return Economy.ITEMS.find(a[0] as String) < Economy.ITEMS.find(b[0] as String))
	return out.slice(0, n)


## What the factories of `station` stand still for: [[module kind, item]], each item once.
static func lacking(station: Station) -> Array[Array]:
	var out: Array[Array] = []
	var seen := {}
	for s in station.module_states():
		var item := s["missing"] as String
		if (s["state"] as String) == "waiting" and item != "" and not seen.has(item):
			seen[item] = true
			out.append([s["kind"], item])
	return out


## The card's block for his outpost `title`; `station` is its live one (null: the name only).
static func outpost_lines(title: String, station: Station) -> PackedStringArray:
	var out := PackedStringArray(["Your outpost %s" % title])
	if station == null:
		return out
	var stock := PackedStringArray()
	for row in stored_top(station, PANEL_STOCK):
		stock.append("%s %s" % [Hud.format_units(row[1] as int), Economy.item_name(row[0] as String)])
	out.append("Storage: " + ("empty" if stock.is_empty() else ", ".join(stock)))
	if not station.module_states().is_empty():
		var lacks := PackedStringArray()
		for row in lacking(station):
			lacks.append(Economy.item_name(row[1] as String))
		out.append("Factories lack: " + ("nothing" if lacks.is_empty() else ", ".join(lacks)))
	return out


static func faction_colour(faction_id: String) -> Color:
	if faction_id == "":
		return COL_INDEPENDENT
	if faction_id == "pirates":
		return COL_PIRATES
	var f := Factions.get_def(faction_id)
	return f.map_colour if f != null else COL_INDEPENDENT


static func faction_name(faction_id: String) -> String:
	if faction_id == "":
		return "Independent"
	var f := Factions.get_def(faction_id)
	return f.display_name if f != null else faction_id


## Shortest path over all lanes, closed ones included (Dijkstra on ly); empty when unconnected.
static func route_any(galaxy: Galaxy, from: int, to: int, st: GameState = null) -> PackedInt32Array:
	var out := PackedInt32Array()
	var n := galaxy.systems.size()
	if from < 0 or to < 0 or from >= n or to >= n:
		return out
	var dist := PackedFloat32Array()
	dist.resize(n)
	dist.fill(INF)
	var prev := PackedInt32Array()
	prev.resize(n)
	prev.fill(-1)
	var done := PackedByteArray()
	done.resize(n)
	dist[from] = 0.0
	for _i in n:
		var u := -1
		var best := INF
		for k in n:
			if done[k] == 0 and dist[k] < best:
				best = dist[k]
				u = k
		if u < 0 or u == to:
			break
		done[u] = 1
		for l in galaxy.lanes_for(u, st):
			var v := galaxy.other_end(l, u)
			var nd := dist[u] + galaxy.distance_ly(u, v)
			if nd < dist[v]:
				dist[v] = nd
				prev[v] = u
	if from != to and prev[to] < 0:
		return out
	var cur := to
	while cur != -1:
		out.append(cur)
		cur = prev[cur]
	out.reverse()
	return out


static func _has_open(galaxy: Galaxy, st: GameState, a: int, b: int) -> bool:
	return galaxy.lanes_for(a, st).any(func(l: Dictionary) -> bool: return galaxy.other_end(l, a) == b and galaxy.lane_open(l, st))


## Route plan from `from` to `to`: {"path": PackedInt32Array (open route, else the shortest path through
## closed lanes), "open": bool, "hops": int, "blockers": Array[String], "links": Array[int] (lane ids of
## the path), "ly": float}.
static func plan(galaxy: Galaxy, st: GameState, from: int, to: int) -> Dictionary:
	var res: Dictionary = {"path": PackedInt32Array(), "open": false, "hops": 0, "blockers": [] as Array[String],
		"links": [] as Array[int], "ly": 0.0}
	if galaxy == null or from < 0 or to < 0:
		return res
	var path := galaxy.route(from, to, st)
	res["open"] = not path.is_empty()
	if path.is_empty():
		path = route_any(galaxy, from, to, st)
	res["path"] = path
	res["hops"] = maxi(path.size() - 1, 0)
	var blockers: Array[String] = []
	var links: Array[int] = []
	var ly := 0.0
	for i in range(path.size() - 1):
		ly += galaxy.distance_ly(path[i], path[i + 1])
		# Of a lane and his own gate beside it, the open one.
		for l in galaxy.lanes_for(path[i], st):
			if galaxy.other_end(l, path[i]) != path[i + 1] or (not galaxy.lane_open(l, st) and _has_open(galaxy, st, path[i], path[i + 1])):
				continue
			links.append(l["id"] as int)
			if not galaxy.lane_open(l, st):
				var names := "%s - %s" % [galaxy.get_system(path[i]).name, galaxy.get_system(path[i + 1]).name]
				if lane_style(l, st) == LaneStyle.LOCKED:
					blockers.append("Locked lane: %s %d" % [faction_name(l["faction"] as String), l["rep"] as int])
				else:
					blockers.append("Damaged lane: repair needed (%s)" % names)
			break
	res["blockers"] = blockers
	res["links"] = links
	res["ly"] = ly
	return res


## View that shows all `points` (ly) inside `area` with `pad` px of margin. `min_scale` is the lowest zoom the fit may reach
## (the galaxy's own by default; the system map passes its metre scale).
static func fit_view(points: Array[Vector2], area: Vector2, pad: float, max_scale := MAX_SCALE, min_scale := MIN_SCALE) -> Dictionary:
	if points.is_empty():
		return make_view(Vector2.ZERO, HOME_SCALE, area)
	var lo := points[0]
	var hi := points[0]
	for p in points:
		lo = Vector2(minf(lo.x, p.x), minf(lo.y, p.y))
		hi = Vector2(maxf(hi.x, p.x), maxf(hi.y, p.y))
	var ext := hi - lo
	var sc := max_scale
	if ext.x > 0.001:
		sc = minf(sc, (area.x - pad * 2.0) / ext.x)
	if ext.y > 0.001:
		sc = minf(sc, (area.y - pad * 2.0) / ext.y)
	return make_view((lo + hi) * 0.5, clampf(sc, min_scale, max_scale), area)


# --- faction simulation helpers (pure) -------------------------------------------------------

static func _is_raider(faction_id: String) -> bool:
	var d := Factions.get_def(faction_id)
	return d != null and (d.sim_role == "raider" or d.hostile)


## How the lane is marked as a front: WAR when its ends belong to two builder factions at war, TRUCE when they are in
## a truce, BORDER at peace (shown from the first minute), else NONE (one owner, independents, nests).
static func front_style(link: Dictionary, sim: FactionSim) -> int:
	if sim == null or sim.galaxy == null:
		return FrontStyle.NONE
	var a := sim.owner(link["a"] as int)
	var b := sim.owner(link["b"] as int)
	if a == "" or b == "" or a == b or _is_raider(a) or _is_raider(b):
		return FrontStyle.NONE
	match sim.rel_state(a, b):
		FactionSim.Rel.WAR:
			return FrontStyle.WAR
		FactionSim.Rel.TRUCE:
			return FrontStyle.TRUCE
	return FrontStyle.BORDER


## "2:10" for 130 s (minutes:seconds, never negative).
static func clock(seconds: float) -> String:
	var s := maxi(ceili(seconds), 0)
	return "%d:%02d" % [s / 60, s % 60]


## "0:42" for 42 minutes (hours:minutes).
static func hours_minutes(seconds: float) -> String:
	var m := maxi(int(seconds / 60.0), 0)
	return "%d:%02d" % [m / 60, m % 60]


## "Attack in 2:10" while the attackers are on their way, "Battle" (a siege: "Siege") once they are there.
static func event_label(ev: SimEvent, now: float) -> String:
	var kind := clampi(ev.kind, 0, EVENT_VERB.size() - 1)
	var left := ev.t_start - now
	if ev.phase >= SimEvent.Phase.ACTIVE or left <= 0.0:
		return "Siege" if ev.kind == SimEvent.Kind.HOME_SIEGE else "Battle"
	return "%s in %s" % [EVENT_VERB[kind], clock(left)]


## The arrow of a warned or running event: {"from": Vector2 ly, "to": Vector2 ly, "from_id", "to_id", "tail": bool,
## "colour": Color (the attacker's), "label": String, "battle": bool}. {} for a planned or finished event (planned
## events are secret), an unknown system, or (with `known` filled: system id -> true, visited ones included) a
## target the player does not know. The tail is only drawn when the staging system is known too.
static func event_arrow(ev: SimEvent, galaxy: Galaxy, now := 0.0, known := {}) -> Dictionary:
	if ev == null or galaxy == null or ev.phase < SimEvent.Phase.WARNED or ev.phase >= SimEvent.Phase.DONE:
		return {}
	var to_sys := galaxy.get_system(ev.target)
	if to_sys == null or (not known.is_empty() and not known.has(ev.target)):
		return {}
	var from_sys := galaxy.get_system(ev.from_system)
	var tail := from_sys != null and from_sys.id != to_sys.id and (known.is_empty() or known.has(from_sys.id))
	return {"from": from_sys.pos if tail else to_sys.pos, "to": to_sys.pos, "from_id": ev.from_system,
		"to_id": ev.target, "tail": tail, "colour": faction_colour(ev.attacker), "label": event_label(ev, now),
		"battle": ev.phase >= SimEvent.Phase.ACTIVE or ev.t_start - now <= 0.0}


## "control 40 %"; "" without a record.
static func control_label(rec: SystemRecord) -> String:
	if rec == null:
		return ""
	return "control %d %%" % roundi(rec.control)


## "strong" / "medium" / "weak" from the owner's garrison power at the system.
static func garrison_label(sim: FactionSim, system_id: int) -> String:
	var st := sim.faction_state(sim.owner(system_id)) if sim != null else null
	var p := st.garrison.get(system_id, 0.0) as float if st != null else 0.0
	if p < GARRISON_WEAK_BELOW:
		return "weak"
	return "medium" if p < GARRISON_STRONG_FROM else "strong"


## Relations for the legend: [{"text", "col"}], sorted by pair. "At war: Cranefolk - Salvagers (0:42)", "Truce: ...",
## and "Peace: ..." for builder pairs that share a lane, so the legend is not empty before the first war.
static func relation_rows(sim: FactionSim, now: float) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if sim == null:
		return out
	var keys: Array = sim.relations.keys()
	keys.sort()
	var bordering := {}
	if sim.galaxy != null:
		for l in sim.galaxy.links:
			var oa := sim.owner(l["a"] as int)
			var ob := sim.owner(l["b"] as int)
			if oa != "" and ob != "" and oa != ob:
				bordering[FactionSim.pair_key(oa, ob)] = true
	for k: Variant in keys:
		var ab := str(k).split("|")
		if ab.size() != 2 or _is_raider(ab[0]) or _is_raider(ab[1]):
			continue
		var r := sim.relations[k] as Dictionary
		var st := int(r["state"] as float)
		var names := "%s - %s" % [faction_name(ab[0]), faction_name(ab[1])]
		if st == FactionSim.Rel.WAR:
			out.append({"text": "At war: %s (%s)" % [names, hours_minutes(now - (r["since"] as float))], "col": COL_FRONT})
		elif st == FactionSim.Rel.TRUCE:
			out.append({"text": "Truce: %s" % names, "col": COL_TRUCE})
		elif bordering.has(str(k)):
			out.append({"text": "Peace: %s" % names, "col": COL_BORDER})
	return out


## System id -> lane hops from `from` over every lane, up to `max_hops`; with a state his own lanes too.
static func hops_from(galaxy: Galaxy, from: int, max_hops: int, st: GameState = null) -> Dictionary:
	var out := {from: 0}
	var queue: Array[int] = [from]
	var head := 0
	while head < queue.size():
		var u := queue[head]
		head += 1
		var d := out[u] as int
		if d >= max_hops:
			continue
		for l in galaxy.lanes_for(u, st):
			var v := galaxy.other_end(l, u)
			if not out.has(v):
				out[v] = d + 1
				queue.append(v)
	return out


# --- his captains ---------------------------------------------------------------------------

## Where each of his captains is now: [{"id", "name" (his ship, without one his own), "sys", "next" (system he flies to from
## there, -1 for none), "frac" (share of the hop done)}]. On a way the leg says it, else the dock he lies in.
static func captain_marks(st: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for c in st.captains:
		var leg := c.get("leg", {}) as Dictionary
		var sys := -1
		var next := -1
		var frac := 0.0
		var route := leg.get("route", []) as Array
		var hop := leg.get("hop", 0) as int
		if hop >= 0 and hop < route.size():
			sys = route[hop] as int
			if hop + 1 < route.size():
				next = route[hop + 1] as int
				var enter := leg.get("enter", 0.0) as float
				var span := (leg.get("leave", 0.0) as float) - enter
				frac = clampf((st.world_time - enter) / span, 0.0, 1.0) if span > 0.0 else 0.0
		elif (c.get("order", {}) as Dictionary).get("kind", "") == Captains.ESCORT:
			sys = st.current_system
		else:
			var at := c.get("at", "") as String
			sys = st.galaxy.home_id if at == "home" or at == "" else Trade.system_of(at)
		if st.galaxy.get_system(sys) == null:
			continue
		var e := Hangar.find(st, c["ship"] as int)
		out.append({"id": c["id"], "name": e.get("name", c["name"]), "sys": sys, "next": next, "frac": frac})
	return out


## The lines of the system card for his captains in system `id`: "Mara Voss, Long Haul: to Vael with 180 Alloy".
func captain_lines(id: int) -> PackedStringArray:
	var out := PackedStringArray()
	var there: Array[Dictionary] = []
	for m in captain_marks(state):
		if (m["sys"] as int) == id:
			there.append(m)
	if there.is_empty():
		return out
	var seen := Captains.in_system(state, id)
	for m in there:
		var c := Captains.find(state, m["id"] as int)
		var text := ""
		for row in seen:
			if row["captain"] == m["id"]:
				text = row.get("text", "") as String
		if text == "":
			text = CaptainsPage.doing(state, c)["text"] as String
		var has_ship := (c["ship"] as int) != 0
		out.append("%s%s: %s" % [c["name"], ", %s" % m["name"] if has_ship else "", text])
	return out


## The first place for a label of `area` beside a marker at `at` that covers nothing in `taken`; a rect without area when
## there is none.
static func free_label(at: Vector2, area: Vector2, taken: Array[Rect2]) -> Rect2:
	var right := at.x + 9.0
	var left := at.x - 9.0 - area.x
	var mid := at.x - area.x * 0.5
	var y := at.y - area.y * 0.5
	for p: Vector2 in [Vector2(right, y), Vector2(left, y), Vector2(mid, y - area.y - 4.0), Vector2(right, y - area.y),
			Vector2(left, y - area.y), Vector2(mid, y - area.y * 2.0 - 4.0), Vector2(right, y + area.y), Vector2(left, y + area.y)]:
		var r := Rect2(p, area)
		if taken.all(func(t: Rect2) -> bool: return not t.intersects(r)):
			return r
	return Rect2()


## The name the map writes under system `info`, "" when it writes none.
func _name_of(info: SystemInfo, sc: float) -> String:
	var label_all := sc >= 9.0 and (_visited.has(info.id) or _reach.has(info.id)) or sc >= 22.0
	if not (label_all or info.id == selected or info.id == state.current_system or info.id == state.galaxy.home_id
			or info.id == state.route_target):
		return ""
	return info.name + (" (home)" if info.id == state.galaxy.home_id else "")


func _name_pos(info: SystemInfo) -> Vector2:
	return to_screen(info.pos, view) + Vector2(-90, DOT_R + 17)


## What a captain's label must leave free: the system names and dots.
func name_rects() -> Array[Rect2]:
	var out: Array[Rect2] = []
	var sc := view["scale"] as float
	for id in _shown():
		var info := state.galaxy.get_system(id)
		out.append(Rect2(to_screen(info.pos, view) - Vector2(DOT_R, DOT_R), Vector2(DOT_R, DOT_R) * 2.0))
		var nm := _name_of(info, sc)
		if nm != "":
			var w := minf(_font.get_string_size(nm, HORIZONTAL_ALIGNMENT_LEFT, -1.0, NAME_FONT).x, 180.0)
			var p := _name_pos(info)
			out.append(Rect2(p.x + 90.0 - w * 0.5, p.y - _font.get_ascent(NAME_FONT), w, _font.get_height(NAME_FONT)))
	for m in array_marks():
		out.append(Rect2((m["at"] as Vector2) - Vector2(MARK_PX, MARK_PX) * 0.5, Vector2(MARK_PX, MARK_PX)))
	for m in site_marks():
		out.append(Rect2((m["at"] as Vector2) - Vector2(7, 7), Vector2(15, 14)))
	for sys: int in _finds:
		if is_shown(sys):
			out.append(Rect2(_find_at(sys) - Vector2(7, 7), Vector2(14, 14)))
	return out


## One mark per outpost of his in a shown system: [{"sys", "id", "name", "at", "label": Rect2}].
func outpost_marks() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if state == null or state.outposts.is_empty():
		return out
	var taken := name_rects()
	for e in Outposts.all(state):
		var sys := Outposts.system_of(e["id"] as String)
		if not is_shown(sys):
			continue
		var title := e["name"] as String
		var at := to_screen(state.galaxy.get_system(sys).pos, view) - Vector2(DOT_R + 5.0, DOT_R + 5.0)
		var label := free_label(at, Vector2(_font.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1.0, CAPTAIN_FONT).x,
				_font.get_height(CAPTAIN_FONT)), taken)
		if label.has_area():
			taken.append(label)
		out.append({"sys": sys, "id": e["id"], "name": title, "at": at, "label": label})
	return out


func _draw_outposts() -> void:
	for o in outpost_marks():
		var box := Rect2((o["at"] as Vector2) - Vector2(4.5, 4.5), Vector2(9.0, 9.0))
		draw_rect(box, MapMath.COL_OWN)
		draw_rect(box, Color(0, 0, 0, 0.8), false, 1.0)
		var r := o["label"] as Rect2
		if r.has_area():
			_text(r.position + Vector2(0, _font.get_ascent(CAPTAIN_FONT)), o["name"] as String, MapMath.COL_OWN, CAPTAIN_FONT)


## Marker and label of every captain to draw: [{"at", "dir" (the way he flies, up in a dock), "name", "label": Rect2}].
func captain_labels() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var marks := captain_marks(state)
	if marks.is_empty():
		return out
	var taken := name_rects()
	for o in outpost_marks():
		taken.append(o["label"] as Rect2)
	var docked := {}   # system -> captains marked there
	for m in marks:
		var sys := m["sys"] as int
		if not is_shown(sys):
			continue
		var p := to_screen(state.galaxy.get_system(sys).pos, view)
		var at := p
		var dir := Vector2.UP
		var next := m["next"] as int
		if next >= 0 and is_shown(next):
			var to := to_screen(state.galaxy.get_system(next).pos, view)
			# Never on top of either dot.
			at = p.lerp(to, clampf(m["frac"] as float, 0.2, 0.8))
			dir = (to - p).normalized()
		else:
			var n := docked.get(sys, 0) as int
			docked[sys] = n + 1
			at = p + Vector2(DOT_R + 7.0, -DOT_R - 7.0 - 14.0 * n)
		var area := Vector2(_font.get_string_size(m["name"] as String, HORIZONTAL_ALIGNMENT_LEFT, -1.0, CAPTAIN_FONT).x,
				_font.get_height(CAPTAIN_FONT))
		var label := free_label(at, area, taken)
		if label.has_area():
			taken.append(label)
		taken.append(Rect2(at - Vector2(6, 6), Vector2(12, 12)))
		out.append({"at": at, "dir": dir, "name": m["name"], "label": label})
	return out


## A small arrow head where each captain is, with the name of his ship where there is room.
func _draw_captains() -> void:
	for c in captain_labels():
		var at := c["at"] as Vector2
		var dir := c["dir"] as Vector2
		var side := dir.orthogonal() * 5.0
		var shape := PackedVector2Array([at + dir * 7.0, at - dir * 5.0 + side, at - dir * 2.0, at - dir * 5.0 - side])
		draw_colored_polygon(shape, COL_CAPTAIN)
		shape.append(shape[0])
		draw_polyline(shape, Color(0, 0, 0, 0.8), 1.0, true)
		var r := c["label"] as Rect2
		if r.has_area():
			_text(r.position + Vector2(0, _font.get_ascent(CAPTAIN_FONT)), c["name"] as String, COL_CAPTAIN, CAPTAIN_FONT)


# --- life cycle ---------------------------------------------------------------------------

func _ready() -> void:
	_font = ThemeDB.fallback_font
	visible = false
	position = Vector2.ZERO
	_fit()
	if get_viewport() != null:
		get_viewport().size_changed.connect(_fit)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build_panel()
	set_process(false)


func _exit_tree() -> void:
	UiModal.close(self)


func _fit() -> void:
	size = get_viewport_rect().size
	view["size"] = Vector2(maxf(size.x - PANEL_W - 24.0, 200.0), size.y)
	if _panel != null:
		_panel.position = Vector2(size.x - PANEL_W - 14.0, 14.0)
		_panel.size = Vector2(PANEL_W, size.y - 28.0)


func _build_panel() -> void:
	_panel = PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.05, 0.07, 0.11, 0.92)
	sb.border_color = Color(0.4, 0.55, 0.75, 0.5)
	sb.set_border_width_all(1)
	sb.set_content_margin_all(14)
	_panel.add_theme_stylebox_override("panel", sb)
	add_child(_panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	_panel.add_child(box)
	_title = Label.new()
	_title.add_theme_font_size_override("font_size", 26)
	_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_title)
	_info = Label.new()
	_info.add_theme_font_size_override("font_size", 16)
	_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# Long panels scroll: the buttons below stay on screen at 720p.
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.add_child(_info)
	box.add_child(scroll)
	_run_label = Label.new()
	_run_label.add_theme_font_size_override("font_size", 16)
	_run_label.add_theme_color_override("font_color", COL_RUN)
	_run_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_run_label.visible = false
	box.add_child(_run_label)
	_btn_route = _button(InputSetup.expand("Set route ({ui_accept})"), _on_route)
	_btn_fly = _button("Fly there", _on_fly)
	_btn_jump = _button(InputSetup.expand("Jump ({galaxy_map})"), _on_jump)
	_btn_home = _button("Home", _on_home)
	_btn_all = _button("Whole galaxy", _on_all)
	_btn_fronts = _button("", _on_fronts)
	var go := HBoxContainer.new()
	go.add_theme_constant_override("separation", 8)
	_btn_route.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_fly.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	go.add_child(_btn_route)
	go.add_child(_btn_fly)
	box.add_child(go)
	box.add_child(_btn_jump)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	_btn_home.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_all.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(_btn_home)
	row.add_child(_btn_all)
	box.add_child(row)
	box.add_child(_btn_fronts)
	_btn_trade = _button("", _on_trade)
	_btn_trade.visible = false
	_btn_prices = _button("", cycle_prices.bind(1))
	_btn_prices.visible = false
	_btn_prices.gui_input.connect(_on_prices_input)
	var layers := HBoxContainer.new()
	layers.add_theme_constant_override("separation", 8)
	_btn_trade.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_prices.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	layers.add_child(_btn_trade)
	layers.add_child(_btn_prices)
	box.add_child(layers)
	_update_fronts_button()
	_fit()


func _button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(cb)
	return b


# --- context ------------------------------------------------------------------------------

func _main() -> Main:
	var n := get_parent()
	while n != null and not (n is Main):
		n = n.get_parent()
	return n as Main


## Fills the references that were not set by hand from the Main scene.
func _resolve() -> void:
	var m := _main()
	if m == null:
		return
	if state == null:
		state = m.state
	if jump == null:
		jump = m.jump
	if player == null:
		player = m.player
	if events == null:
		events = m.events
	if notifications == null:
		notifications = m.notifications


func is_open() -> bool:
	return visible


func toggle() -> void:
	if visible:
		close()
		return
	_resolve()
	if jump != null and jump.state == JumpController.State.SPOOL:
		jump.cancel()
		return
	if UiModal.is_open():
		# Another modal (station menu, ...) is on top: the map would open invisibly behind it.
		return
	if notifications != null and notifications.take_action("galaxy_map") and state != null:
		open(state.galaxy.home_id)
		set_route(state.galaxy.home_id)
		return
	if notifications != null and state != null:
		# A notification with the action "map:<system id>": the map opens on that system with the route set.
		var act := notifications.take_prefixed("map:")
		var sid := int(act.substr(4)) if act != "" else -1
		if sid >= 0 and sid < state.galaxy.systems.size():
			open(sid)
			set_route(sid)
			return
	open()


## Opens the map with system `select` selected (-1 = the current one).
func open(select := -1) -> void:
	_resolve()
	if state == null or state.galaxy == null:
		return
	var cur := state.current_system
	selected = select if select >= 0 else cur
	_cur_n = cur
	_refresh_sets()
	_fit()
	if selected != cur:
		var pts: Array[Vector2] = [state.galaxy.get_system(cur).pos, state.galaxy.get_system(selected).pos]
		view = fit_view(pts, view["size"] as Vector2, 120.0, HOME_SCALE * 1.6)
	else:
		view = make_view(state.galaxy.get_system(cur).pos, HOME_SCALE, view["size"] as Vector2)
	_hold = -1.0
	visible = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	UiModal.open(self)
	set_process(true)
	_update_fronts_button()
	_refresh_panel()
	queue_redraw()


func close() -> void:
	if not visible:
		return
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hold = -1.0
	_pan = false
	set_process(false)
	UiModal.close(self)


## Whole galaxy in view.
func view_all() -> void:
	if state == null:
		return
	var pts: Array[Vector2] = []
	for id in _shown():
		pts.append(state.galaxy.get_system(id).pos)
	if pts.is_empty():
		pts.append(Vector2.ZERO)
	view = fit_view(pts, view["size"] as Vector2, 70.0, HOME_SCALE * 2.0)
	queue_redraw()


## Shows or hides the Fronts overlay.
func set_fronts(on: bool) -> void:
	fronts = on
	_update_fronts_button()
	_refresh_panel()
	queue_redraw()


func _on_fronts() -> void:
	set_fronts(not fronts)


## True while the economy runs: the Trade overlay and its button exist only then.
func econ_on() -> bool:
	return state != null and EconView.new(state).enabled()


## Shows or hides the Trade overlay (a no-op with the economy off).
func set_trade_overlay(on: bool) -> void:
	trade_overlay = on and econ_on()
	_trade_key = ""
	_update_fronts_button()
	queue_redraw()


func _on_trade() -> void:
	set_trade_overlay(not trade_overlay)


## The overlay data (EconView.overlay), cached per economy tick and visit count.
func trade_data() -> Dictionary:
	if not econ_on():
		return {}
	var view := EconView.new(state)
	var key := view.cache_key()
	if key != _trade_key:
		_trade_key = key
		_trade_data = view.overlay(Bases.LOCAL_OWNER)
	return _trade_data


# --- known prices ---------------------------------------------------------------------------

## Changes with every new or newer price record and with what decides which stations and ways count.
func _book_signature() -> String:
	return PriceBook.signature(state)


## `PriceBook.stations` with the world time "t" of each record, rebuilt only when the signature changes.
func book() -> Array[Dictionary]:
	if not econ_on():
		return []
	if _book_signature() != _book_key:
		_book = PriceBook.stations(EconView.new(state), Bases.LOCAL_OWNER)
		for st: Dictionary in _book:
			st["t"] = state.world_time - (st["age_s"] as float)
		# Taken after the read: a live station writes its record while it is read.
		_book_key = _book_signature()
	return _book


## The goods the layer can show: at least two known prices on systems the map draws, in the order of `Economy.ITEMS`.
func price_goods() -> Array[String]:
	var count := {}
	for st: Dictionary in book():
		if not is_shown(st["system"] as int):
			continue
		for r: Dictionary in st["rows"] as Array:
			count[r["item"]] = (count.get(r["item"], 0) as int) + 1
	var out: Array[String] = []
	for it in Economy.ITEMS:
		if (count.get(it, 0) as int) >= 2:
			out.append(it)
	return out


## Steps the layer through off and the goods (`step` 1 forward, -1 back).
func cycle_prices(step: int) -> void:
	if state == null:
		return
	var choices: Array[String] = [""]
	choices.append_array(price_goods())
	price_item = choices[posmod(maxi(choices.find(price_item), 0) + step, choices.size())]
	_update_fronts_button()
	_refresh_panel()
	queue_redraw()


func _on_prices_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb != null and mb.pressed and mb.button_index == MOUSE_BUTTON_RIGHT:
		cycle_prices(-1)


## The layer of `price_item`: {} when off, else {"systems": {system id: {"sell": best sell price, "buy": cheapest buy,
## -1 without stock}}, "lo", "hi" (range of the sell prices), "run" (the best run of the good, {} when none pays),
## "searching" (the run is still being looked for; `_process` steps the search)}.
## Cached: rebuilt only when the known prices, the purse or the hold change.
func price_data() -> Dictionary:
	if price_item == "" or not econ_on():
		return {}
	var known := book()
	var room := player.cargo_cap if player != null and is_instance_valid(player) else 0.0
	var key := "%s|%s|%d|%.0f" % [price_item, _book_key, state.credits, room]
	if key == _price_key:
		_ask_run(room)
		return _price_data
	_price_key = key
	var systems := {}
	var lo := 0
	var hi := 0
	for st: Dictionary in known:
		var sys := st["system"] as int
		if not is_shown(sys):
			continue
		for r: Dictionary in st["rows"] as Array:
			if r["item"] != price_item:
				continue
			var at := systems.get(sys, {"sell": 0, "buy": -1}) as Dictionary
			at["sell"] = maxi(at["sell"] as int, r["sell"] as int)
			if (r["stock"] as float) >= 1.0 and ((at["buy"] as int) < 0 or (r["buy"] as int) < (at["buy"] as int)):
				at["buy"] = r["buy"] as int
			systems[sys] = at
	for sys: int in systems:
		var v := (systems[sys] as Dictionary)["sell"] as int
		lo = v if lo == 0 else mini(lo, v)
		hi = maxi(hi, v)
	_price_data = {"systems": systems, "lo": lo, "hi": hi, "run": {}, "searching": true}
	_ask_run(room)
	_run_feed.step()
	_take_run()
	return _price_data


## Starts a search for the best run of `price_item` when what it hangs on has changed.
func _ask_run(room: float) -> void:
	var place := "%d|%d|%s" % [state.get_instance_id(), state.current_system, price_item]
	if not _run_feed.wants(place, _price_key):
		return
	var search := PriceBook.RunSearch.new(EconView.new(state), Bases.LOCAL_OWNER, state.current_system, room, state.credits, 1)
	search.only = price_item
	search.shown = is_shown
	_run_feed.ask(place, _price_key, search)


## Puts the feed's answer into the layer's data.
func _take_run() -> void:
	if _run_feed.ready:
		_price_data["run"] = {} if _run_feed.rows.is_empty() else _run_feed.rows[0]
		_price_data["searching"] = false


## Red at `lo` over grey to green at `hi`; grey when there is only one price.
static func price_colour(price: int, lo: int, hi: int) -> Color:
	var t := 0.5 if hi <= lo else clampf(float(price - lo) / float(hi - lo), 0.0, 1.0)
	if t < 0.5:
		return COL_PRICE_LOW.lerp(COL_PRICE_MID, t * 2.0)
	return COL_PRICE_MID.lerp(COL_PRICE_HIGH, t * 2.0 - 1.0)


static func run_text(run: Dictionary, searching := false) -> String:
	if run.is_empty() and searching:
		return "Best run: looking"
	if run.is_empty():
		return "Best run: none known that pays"
	var gates := run["gates"] as int
	return "Best run: buy at %s (%d), sell at %s (%d), %d gate%s" % [run["buy_title"], run["buy_price"], run["sell_title"],
		run["sell_price"], gates, "" if gates == 1 else "s"]


## Price records of system `id`, at most `PANEL_STATIONS`.
func _stations_in_book(id: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for st: Dictionary in book():
		if (st["system"] as int) == id:
			out.append(st)
	return out


## The panel block of a system with price records: per station what it pays well for and what is cheap there.
func price_lines(id: int) -> PackedStringArray:
	var out := PackedStringArray()
	for st: Dictionary in _stations_in_book(id).slice(0, PANEL_STATIONS):
		var age := 0.0 if (st["live"] as bool) else maxf(state.world_time - (st["t"] as float), 0.0)
		out.append("")
		out.append("%s (%s)" % [st["title"], EconView.age_text(age)])
		var rows := st["rows"] as Array
		var sells := _goods_text(rows, "sell", true)
		if sells != "":
			out.append("buys well: " + sells)
		var buys := _goods_text(rows.filter(func(r: Dictionary) -> bool: return (r["stock"] as float) >= 1.0), "buy", false)
		if buys != "":
			out.append("cheap: " + buys)
	return out


## "Parts 47, Steel 21": the goods of `rows` with the highest (or lowest) `side` price against the base price.
static func _goods_text(rows: Array, side: String, highest: bool) -> String:
	var sorted := rows.duplicate()
	sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ra := float(a[side] as int) / (Economy.BASE_PRICE[a["item"]] as float)
		var rb := float(b[side] as int) / (Economy.BASE_PRICE[b["item"]] as float)
		if ra != rb:
			return ra > rb if highest else ra < rb
		return (a["item"] as String) < (b["item"] as String))
	var parts := PackedStringArray()
	for r: Dictionary in sorted.slice(0, PANEL_GOODS):
		parts.append("%s %d" % [Economy.item_name(r["item"] as String), r[side]])
	return ", ".join(parts)


func _update_fronts_button() -> void:
	if _btn_trade != null:
		_btn_trade.visible = econ_on()
		_btn_trade.text = "Trade: %s" % ("on" if trade_overlay else "off")
	if _btn_prices != null:
		_btn_prices.visible = econ_on()
		_btn_prices.text = "Prices: %s" % (Economy.item_name(price_item) if price_item != "" else "off")
	if _btn_fronts != null:
		_btn_fronts.text = "Fronts: %s (F)" % ("on" if fronts else "off")


## Sets the HUD route to `system_id` (the current system clears it).
func set_route(system_id: int) -> void:
	if state == null:
		return
	state.route_target = -1 if system_id == state.current_system else system_id
	_plan_key = ""
	_refresh_panel()
	queue_redraw()


## The route plan shown right now (selected system, or the set route target).
func current_plan() -> Dictionary:
	_ensure_plan()
	return _plan


func _refresh_sets() -> void:
	_visited.clear()
	for v in state.visited:
		_visited[v] = true
	_known.clear()
	for k in known_systems(state):
		_known[k] = true
	_visited_n = state.visited.size()
	_refresh_array()
	for sys: int in _reach:
		_known[sys] = true   # drawn and named, not visited
	_refresh_sites()


func _refresh_sites() -> void:
	var m := _main()
	_sites = SiteInfo.marks(state) if m == null or ShipCommands.refusal(m) == "" else {}
	for sys: int in _sites:
		_known[sys] = true   # near home: drawn and named though not yet seen
	_finds = Signals.known(state) if SignalInfo.sites(m) != null else {}
	for sys: int in _finds:
		_known[sys] = true   # he was told of it


## Rumoured signals, charted and found relics: [{"sys", "at": Vector2, "text", "rumour": bool, "label": Rect2}].
func find_marks() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if _finds.is_empty():
		return out
	var taken := name_rects()
	for sys: int in _finds:
		if not is_shown(sys):
			continue
		var text := _finds[sys] as String
		var at := _find_at(sys)
		var label := free_label(at, Vector2(_font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, CAPTAIN_FONT).x,
				_font.get_height(CAPTAIN_FONT)), taken)
		if label.has_area():
			taken.append(label)
		out.append({"sys": sys, "at": at, "text": text, "rumour": text.begins_with("Rumoured"), "label": label})
	return out


func _find_at(sys: int) -> Vector2:
	return to_screen(state.galaxy.get_system(sys).pos, view) - Vector2(DOT_R + 10.0, 0.0)


## A diamond: hollow for a rumour, filled for an old place.
func _draw_find_mark(at: Vector2, rumour: bool) -> void:
	var r := 6.0
	var pts := PackedVector2Array([at + Vector2(0, -r), at + Vector2(r, 0), at + Vector2(0, r), at + Vector2(-r, 0),
			at + Vector2(0, -r)])
	draw_polyline(pts, Color(0, 0, 0, 0.85), 4.0, true)
	if rumour:
		draw_polyline(pts, SignalInfo.COL, 2.0, true)
	else:
		draw_colored_polygon(pts.slice(0, 4), SignalInfo.COL_SPOT)


func _draw_finds() -> void:
	for f in find_marks():
		var rumour := f["rumour"] as bool
		_draw_find_mark(f["at"] as Vector2, rumour)
		var r := f["label"] as Rect2
		if r.has_area():
			_text(r.position + Vector2(0, _font.get_ascent(CAPTAIN_FONT)), f["text"] as String,
					SignalInfo.COL if rumour else SignalInfo.COL_SPOT, CAPTAIN_FONT)


## One mark per system with a running building site: [{"sys", "at": Vector2, "col"}].
func site_marks() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for sys: int in _sites:
		if is_shown(sys):
			out.append({"sys": sys, "at": to_screen(state.galaxy.get_system(sys).pos, view) + Vector2(DOT_R + 11.0, 5.0),
					"col": faction_colour((_sites[sys] as Dictionary)["faction"] as String)})
	return out


## A small crane.
func _draw_site_mark(at: Vector2, col: Color) -> void:
	var foot := at + Vector2(-3.0, 6.0)
	var head := at + Vector2(-3.0, -6.0)
	var strokes: Array[PackedVector2Array] = [PackedVector2Array([foot, head]), PackedVector2Array([head, head + Vector2(10.0, 0.0)]),
			PackedVector2Array([head + Vector2(8.0, 0.0), head + Vector2(8.0, 6.0)]),
			PackedVector2Array([foot + Vector2(-3.0, 0.0), foot + Vector2(4.0, 0.0)])]
	for s in strokes:
		draw_line(s[0], s[1], Color(0, 0, 0, 0.8), 4.0)
	for s in strokes:
		draw_line(s[0], s[1], col.lightened(0.25), 2.0)


## The panel lines of the building site in system `id`, finished or running; none for a system the map does not tell of.
func site_lines(id: int) -> PackedStringArray:
	var out := PackedStringArray()
	var m := _main()
	if m != null and ShipCommands.refusal(m) != "":
		return out
	if not is_shown(id) and not SiteInfo.near_home(state, id):
		return out
	var site := FactionSites.at(state, id)
	if site.is_empty():
		return out
	out.append("Building site: %s" % FactionSites.title(site))
	out.append_array(SiteInfo.detail_lines(state, SiteInfo.row(state, site)))
	out.append("")
	return out


func _refresh_array() -> void:
	var m := _main()
	_array_n = DeepArray.system_of(state)
	_reach = DeepArray.reach(state) if m == null or ShipCommands.refusal(m) == "" else {}
	_contacts = DeepArray.contacts(state, m)


## The array was built or taken down while the map is open.
func open_array_check() -> void:
	if state == null or DeepArray.system_of(state) == _array_n:
		return
	_refresh_sets()
	_refresh_panel()


## One mark per system and kind of contact, in a row over the dot: [{"sys", "kind", "at": Vector2}].
func array_marks() -> Array[Dictionary]:
	var kinds := {}
	for c in _contacts:
		var sys := c["system"] as int
		if not kinds.has(sys):
			kinds[sys] = {}
		(kinds[sys] as Dictionary)[c["kind"]] = true
	var out: Array[Dictionary] = []
	for sys: int in kinds:
		var there := kinds[sys] as Dictionary
		var row: Array = MARK_KINDS.filter(func(k: String) -> bool: return there.has(k))
		var y := DOT_R + 30.0 if _arrow_from_above(sys) else -DOT_R - 10.0
		var at := to_screen(state.galaxy.get_system(sys).pos, view) + Vector2(-(row.size() - 1) * MARK_PX * 0.5, y)
		for i in row.size():
			out.append({"sys": sys, "kind": row[i], "at": at + Vector2(i * MARK_PX, 0.0)})
	return out


## True while the Fronts overlay draws an event arrow down onto system `id`: the row of marks goes below its name then.
func _arrow_from_above(id: int) -> bool:
	if not _events_on():
		return false
	var to := state.galaxy.get_system(id)
	for ev in state.sim.events_at(id):
		var from := state.galaxy.get_system(ev.from_system)
		if ev.phase >= SimEvent.Phase.WARNED and ev.phase < SimEvent.Phase.DONE and from != null and from.pos.y < to.pos.y:
			return true
	return false


func _events_on() -> bool:
	return fronts and state.sim != null and state.sim.galaxy != null


## The panel lines of what the array sees in system `id`, equal ones counted: "Array: Wreck x2". A raid the Fronts overlay
## already tells of (`sim_lines`) is not said twice.
func contact_lines(id: int) -> PackedStringArray:
	var count := {}
	for c in _contacts:
		if (c["system"] as int) == id and not (c["kind"] == "raid" and _events_on()):
			count[c["text"]] = (count.get(c["text"], 0) as int) + 1
	var out := PackedStringArray()
	for text: String in count:
		var n := count[text] as int
		out.append("Array: %s%s" % [text, "" if n == 1 else " x%d" % n])
	return out


## Systems the map knows: the visited ones and their lane neighbours, ascending. The one visibility rule, also used by
## `Observer.map` (docs/plan-mp-stage1.md 3.5). Creative shows the whole galaxy.
static func known_systems(st: GameState) -> PackedInt32Array:
	if st.creative:
		var all := PackedInt32Array()
		for s in st.galaxy.systems:
			all.append(s.id)
		return all
	return st.galaxy.known(st.visited)


## Systems drawn (visited and known), ascending.
func _shown() -> PackedInt32Array:
	var out := PackedInt32Array()
	for s in state.galaxy.systems:
		if _known.has(s.id) or _visited.has(s.id):
			out.append(s.id)
	return out


func shown_systems() -> PackedInt32Array:
	if state == null:
		return PackedInt32Array()
	if _visited_n != state.visited.size():
		_refresh_sets()
	return _shown()


func _ensure_plan() -> void:
	if state == null:
		_plan = {}
		return
	var target := state.route_target if state.route_target >= 0 else selected
	var key := "%d>%d|%d|%d|%d|%d" % [state.current_system, target, state.repaired_links.size(),
		state.rep("shipwrights") * 1000000 + state.rep("cranefolk") * 1000 + state.rep("salvagers"), state.visited.size(),
		hash(Galaxy.own_lanes(state))]
	if key == _plan_key:
		return
	_plan_key = key
	_plan = plan(state.galaxy, state, state.current_system, target) if target >= 0 else {}


# --- input --------------------------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if not visible:
		return
	if event.is_action_pressed("pause"):
		if UiModal.top() == self:
			close()
			get_viewport().set_input_as_handled()
		return
	if (event.is_action_pressed("system_map") or event.is_action_pressed("map_switch")) and not event.is_echo() and UiModal.top() == self:
		# M or Tab (pad Y) switches to the system map: open it first, then close this one, so the UiModal stack never empties.
		var sys := _main().system_map if _main() != null else null
		if sys != null and sys.can_open():
			sys.open()
			close()
			get_viewport().set_input_as_handled()
		return
	var key := event as InputEventKey
	if key != null and key.pressed and not key.echo and UiModal.top() == self \
			and (key.keycode == KEY_F or key.physical_keycode == KEY_F):
		_on_fronts()
		get_viewport().set_input_as_handled()
		return
	if key != null and key.pressed and not key.echo and UiModal.top() == self \
			and (key.keycode == KEY_G or key.physical_keycode == KEY_G):
		cycle_prices(-1 if key.shift_pressed else 1)
		get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("ui_accept") and UiModal.top() == self:
		_on_route()
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("galaxy_map") and not event.is_echo() and UiModal.top() == self:
		# Hold J to jump with a drive, a short press closes (Main would toggle; the map answers first).
		_hold = 0.0
		get_viewport().set_input_as_handled()
	elif event.is_action_released("galaxy_map") and _hold != -1.0 and UiModal.top() == self:
		var was := _hold
		_hold = -1.0
		if was >= 0.0:
			close()
		get_viewport().set_input_as_handled()


func _gui_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb != null:
		match mb.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				_zoom_at(mb.position, 1.18)
			MOUSE_BUTTON_WHEEL_DOWN:
				_zoom_at(mb.position, 1.0 / 1.18)
			MOUSE_BUTTON_LEFT:
				if mb.pressed:
					_press_pos = mb.position
					_press_moved = false
				elif not _press_moved:
					click_at(mb.position)
			MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE:
				_pan = mb.pressed
		accept_event()
		return
	var mm := event as InputEventMouseMotion
	if mm != null:
		if _pan:
			view["centre"] = (view["centre"] as Vector2) - mm.relative / (view["scale"] as float)
			queue_redraw()
		elif (mm.button_mask & MOUSE_BUTTON_MASK_LEFT) != 0 and mm.position.distance_to(_press_pos) > CLICK_SLOP_PX:
			_press_moved = true
			view["centre"] = (view["centre"] as Vector2) - mm.relative / (view["scale"] as float)
			queue_redraw()
		accept_event()


## Selects the system under `screen_pos` (LMB). Returns the picked id, -1 when nothing.
func click_at(screen_pos: Vector2) -> int:
	if state == null:
		return -1
	var id := pick(state.galaxy, view, screen_pos, PICK_RADIUS_PX, shown_systems())
	if id >= 0:
		selected = id
		_plan_key = ""
		_refresh_panel()
		queue_redraw()
	return id


## Zooms by `factor` keeping the world point under `screen_pos` fixed.
func _zoom_at(screen_pos: Vector2, factor: float) -> void:
	var before := to_world(screen_pos, view)
	view["scale"] = clampf((view["scale"] as float) * factor, MIN_SCALE, MAX_SCALE)
	var after := to_world(screen_pos, view)
	view["centre"] = (view["centre"] as Vector2) + (before - after)
	queue_redraw()


func _on_route() -> void:
	if state != null and selected >= 0:
		set_route(selected)


func _on_fly() -> void:
	var m := _main()
	if state == null or selected < 0 or Helm.of(m) == null:
		return
	var to := selected
	var outpost := outpost_in(state, to)
	if to == state.current_system and outpost == "":
		return
	set_route(to)
	close()
	Helm.of(m).fly_route(to, outpost)


func _on_home() -> void:
	if state == null:
		return
	selected = state.galaxy.home_id
	set_route(selected)
	var pts: Array[Vector2] = [state.galaxy.get_system(state.current_system).pos, state.galaxy.get_system(selected).pos]
	view = fit_view(pts, view["size"] as Vector2, 120.0, HOME_SCALE * 1.6)


func _on_all() -> void:
	view_all()


func _on_jump() -> void:
	if jump == null or state == null or selected < 0:
		return
	if jump.can_jump(selected) != "":
		return
	var cmds := Commands.of(jump.main) if jump.main != null else null   # mp: the button goes through the command
	var started := cmds.submit("local", "jump", {"system": selected}, "ui").ok if cmds != null else jump.start_jump(selected)
	if started:
		close()


func _process(delta: float) -> void:
	_t += delta
	_panel_t += delta
	if _panel_t >= 1.0:
		# Countdowns in the panel and the legend tick once a second.
		_panel_t = 0.0
		if not _reach.is_empty():
			_refresh_array()
		_refresh_sites()
		_refresh_panel()
	if _hold >= 0.0:
		_hold += delta
		if _hold >= HOLD_JUMP_S:
			# Held long enough: jump when possible (the map closes itself); else release closes the map.
			if jump != null and selected >= 0 and selected != state.current_system and _open_to(selected) \
					and is_instance_valid(player) and player.has_jump_drive() and jump.can_jump(selected) == "":
				_hold = -2.0
				_on_jump()
			else:
				_hold = HOLD_JUMP_S
	if state != null and _visited_n != state.visited.size():
		_refresh_sets()
	open_array_check()
	if _run_feed.busy() and price_item != "" and _run_feed.step():
		_take_run()
		_refresh_panel()
	if state != null and _cur_n != state.current_system:
		# Arrived somewhere while the map was open: selection and panel follow the new system.
		if _cur_n >= 0 and selected == _cur_n:
			selected = state.current_system
		_cur_n = state.current_system
		_refresh_sets()
		_refresh_panel()
	queue_redraw()


# --- panel --------------------------------------------------------------------------------

func _stations_text(info: SystemInfo) -> String:
	if not _open_to(info.id) and not _reach.has(info.id):
		var names := PackedStringArray()
		for st: Dictionary in _stations_in_book(info.id):
			names.append(st["title"] as String)
		if names.is_empty():
			return "Stations: unknown (not visited)"
		return "Stations known from reports: " + ", ".join(names)
	var d := SystemContent.describe(info, state.galaxy)
	var counts: Dictionary = {}
	if info.type == SystemInfo.Type.HOME:
		# SystemContent describes no stations for the home system: the player's own station stands there.
		var lost := state.home.get("lost", false) as bool
		counts[state.home_title() + (" (lost)" if lost else "")] = 1
	for st in d.stations:
		var hulk := Salvage.label_of(state, st)
		var lbl := hulk if hulk != "" else Trade.name_of_station(state, st, st.get("kind", 0) as int, st.get("faction", "") as String)
		counts[lbl] = (counts.get(lbl, 0) as int) + 1
	if counts.is_empty():
		return "Stations: none"
	var parts := PackedStringArray()
	for k: String in counts:
		var c := counts[k] as int
		parts.append(k if c == 1 else "%s x%d" % [k, c])
	return "Stations: " + ", ".join(parts)


func danger_level(info: SystemInfo) -> int:
	if _danger_cache.has(info.id):
		return _danger_cache[info.id] as int
	var lvl := 0
	if info.type != SystemInfo.Type.HOME:
		var d := SystemContent.describe(info, state.galaxy)
		lvl = d.pirates.get("level", 0) as int
	_danger_cache[info.id] = lvl
	return lvl


func _ores_text(ring: int) -> String:
	var names := PackedStringArray()
	var o := SystemContent.ores_for_ring(ring)
	for id: int in o:
		names.append(_ore_name(id))
	return ", ".join(names)


static func _ore_name(block_id: int) -> String:
	match block_id:
		Blocks.IRON:
			return "Iron"
		Blocks.CRYSTAL:
			return "Crystal"
		Blocks.TITANIUM_ORE:
			return "Titanium"
		Blocks.IRIDIUM_ORE:
			return "Iridium"
	return Blocks.NAME[block_id]


## Text lines of the right panel for system `id`.
func system_lines(id: int) -> PackedStringArray:
	var out := PackedStringArray()
	var info := state.galaxy.get_system(id)
	if info == null:
		return out
	out.append("%s, ring %d (%s)" % [SystemInfo.TYPE_NAME[info.type], info.ring, band_name(info.ring)])
	if info.faction == "":
		out.append("Faction: independent")
	elif info.faction == "pirates":
		out.append("Faction: Pirates (hostile)")
	else:
		out.append("Faction: %s (%s)" % [faction_name(info.faction), STANDING_NAMES[state.standing(info.faction)]])
	if info.gallery:
		out.append("Lumen gallery here")
	out.append_array(captain_lines(id))
	var m := _main()
	for e in Outposts.entries_in(state, id):
		var body: Station = m.outposts.body(e["id"] as String) if m != null and m.outposts != null else null
		out.append_array(outpost_lines(e["name"] as String, body))
	out.append_array(site_lines(id))
	if _finds.has(id):
		var found := _finds[id] as String
		var old := Signals.relic_at(state, id)
		out.append("Old place: " + found if old.get("name", "") == found else found)
	out.append(_stations_text(info))
	out.append_array(contact_lines(id))
	out.append_array(price_lines(id))
	if not _stations_in_book(id).is_empty():
		out.append("")
	out.append("Ores: " + _ores_text(info.ring))
	out.append("Danger: " + danger_label(danger_level(info)))
	out.append("Distance: %.1f ly" % state.galaxy.distance_ly(state.current_system, id))
	if id == state.current_system:
		out.append("You are here.")
	if id == state.galaxy.home_id and id != state.current_system:
		out.append("Your home station." if state.home_name == "" else "Your station %s is here." % state.home_name)
	out.append_array(sim_lines(id))
	out.append_array(Warlords.card_lines(state, id))
	return out


## True for a system whose stations he may read and the drive may reach: a visited one, in creative every one.
func _open_to(id: int) -> bool:
	return _visited.has(id) or (state != null and state.creative)


## True for a system the map draws (visited or known).
func is_shown(id: int) -> bool:
	return _known.has(id) or _visited.has(id)


## Panel lines from the faction simulation for system `id`: owner and control, station condition, garrison, events
## with times, a recent flip, help wanted. Empty without a simulation or with the overlay off.
func sim_lines(id: int) -> PackedStringArray:
	var out := PackedStringArray()
	var sim := state.sim if state != null else null
	if sim == null or sim.galaxy == null or not fronts:
		return out
	var rec := sim.record(id)
	var own := sim.owner(id)
	var now := state.world_time
	if own != "" and rec != null:
		out.append("Owner: %s (%s)" % [faction_name(own), control_label(rec)])
		if _visited.has(id):
			out.append("Station condition: %d %%" % roundi(rec.station_hp * 100.0))
			if own != "pirates":
				out.append("Garrison: " + garrison_label(sim, id))
	if rec != null and rec.flips > 0 and now - rec.flipped_at < FLIP_SHOW_S:
		out.append("Changed hands %s ago (was %s)" % [hours_minutes(now - rec.flipped_at), faction_name(rec.prev_owner)])
	for ev in sim.events_at(id):
		if ev.phase >= SimEvent.Phase.WARNED:
			out.append("%s - %s" % [ev.label(state.galaxy, state.home_title("your station")), event_label(ev, now)])
	var m := _main()
	if m != null and m.director != null:
		out.append_array(help_lines(m.director.help_requests(), id))
	return out


## "Help wanted: <defender>" for each request that targets system `id`.
static func help_lines(requests: Array, id: int) -> PackedStringArray:
	var out := PackedStringArray()
	for ev: SimEvent in requests:
		if ev.target == id:
			out.append("Help wanted: %s" % faction_name(ev.defender))
	return out


func route_lines(id: int) -> PackedStringArray:
	var out := PackedStringArray()
	if id == state.current_system:
		return out
	var p := plan(state.galaxy, state, state.current_system, id)
	var hops := p["hops"] as int
	if (p["path"] as PackedInt32Array).is_empty():
		out.append("No route")
		return out
	if p["open"] as bool:
		out.append("Route: %d gate%s, %.0f ly" % [hops, "" if hops == 1 else "s", p["ly"] as float])
	else:
		out.append("Route blocked (%d gates)" % hops)
		for b in p["blockers"] as Array[String]:
			out.append(b)
	return out


func _refresh_panel() -> void:
	if _title == null or state == null or selected < 0:
		return
	var info := state.galaxy.get_system(selected)
	if info == null:
		return
	_title.text = info.name
	var lines := system_lines(selected)
	lines.append("")
	lines.append_array(route_lines(selected))
	if state.route_target >= 0:
		lines.append("")
		lines.append("HUD route to %s" % state.galaxy.get_system(state.route_target).name)
	_info.text = "\n".join(lines)
	_run_label.visible = price_item != "" and econ_on()
	if _run_label.visible:
		var prices := price_data()
		_run_label.text = run_text(prices["run"] as Dictionary, prices["searching"] as bool)
	_btn_route.text = InputSetup.expand("Clear route ({ui_accept})" if selected == state.current_system else "Set route ({ui_accept})")
	_btn_fly.disabled = selected == state.current_system and outpost_in(state, selected) == ""
	var has_drive := player != null and is_instance_valid(player) and player.has_jump_drive()
	_btn_jump.visible = has_drive
	if has_drive:
		var reason := "Not visited yet" if not _open_to(selected) else (jump.can_jump(selected) if jump != null else "No jump drive")
		if selected == state.current_system:
			reason = "You are here"
		_btn_jump.disabled = reason != ""
		_btn_jump.text = InputSetup.expand("Jump (hold {galaxy_map})") if reason == "" else reason


# --- drawing ------------------------------------------------------------------------------

func _text(pos: Vector2, s: String, col: Color, fsize := 14, align := HORIZONTAL_ALIGNMENT_LEFT, width := -1.0) -> void:
	_font.draw_string(get_canvas_item(), pos + Vector2(1, 1), s, align, width, fsize, Color(0, 0, 0, 0.7))
	_font.draw_string(get_canvas_item(), pos, s, align, width, fsize, col)


func _draw() -> void:
	if not visible or state == null:
		return
	var area := view["size"] as Vector2
	draw_rect(Rect2(Vector2.ZERO, size), COL_BACKDROP)
	var sc := view["scale"] as float
	var origin := to_screen(Vector2.ZERO, view)
	for r in range(1, Galaxy.RING_COUNT):
		draw_arc(origin, Galaxy.RING_SPACING_LY * r * sc, 0.0, TAU, 128, COL_RING, 1.0, true)
	for b in 3:
		var rr := Galaxy.RING_SPACING_LY * (1.5 + 2.0 * b) * sc
		_text(origin + Vector2(-100, -rr + 4.0), BAND_NAMES[b].to_upper(), COL_BAND, 13, HORIZONTAL_ALIGNMENT_CENTER, 200.0)
	_ensure_plan()
	var on_route := {}
	if not _plan.is_empty():
		for lid in _plan["links"] as Array[int]:
			on_route[lid] = true
	for l in state.galaxy.links:
		if lane_visible(l, _visited, _known):
			_draw_lane(l, on_route.has(l["id"] as int))
			if fronts:
				_draw_front(l)
		if _reach.has(l["a"] as int) and _reach.has(l["b"] as int):
			_draw_reach(l)
	for l in Galaxy.own_lanes(state):
		if lane_visible(l, _visited, _known):
			_draw_lane(l, on_route.has(l["id"] as int))
	if trade_overlay and econ_on():
		_draw_trade(trade_data())
	var prices := price_data()
	if not prices.is_empty():
		_draw_run(prices["run"] as Dictionary)
	for id in _shown():
		_draw_system(state.galaxy.get_system(id), sc)
	if not prices.is_empty():
		_draw_prices(prices, sc)
	if fronts and state.sim != null and state.sim.galaxy != null:
		_draw_events(state.sim)
	_draw_outposts()
	for s in site_marks():
		_draw_site_mark(s["at"] as Vector2, s["col"] as Color)
	_draw_finds()
	_draw_captains()
	var marks := array_marks()
	for m in marks:
		_draw_mark(m["at"] as Vector2, m["kind"] as String)
	_draw_warlords(marks)
	_draw_legend(area)
	if trade_overlay and econ_on():
		_draw_trade_legend()
	if not prices.is_empty():
		_draw_price_legend()
	_draw_hold()


## Trade overlay: one stroke per item group on every lane that carried freight in the last game hour (width by flow), a
## hatched lane where the two owners are at war, a red "-N" where freight was lost, a red marker on a visited system short
## of something. Known lanes and systems only (EconView applies the knowledge filter).
func _draw_trade(d: Dictionary) -> void:
	var galaxy := state.galaxy
	for bl: Dictionary in d["blocked"] as Array[Dictionary]:
		var a := to_screen(galaxy.get_system(bl["a"] as int).pos, view)
		var b := to_screen(galaxy.get_system(bl["b"] as int).pos, view)
		var dir := (b - a).normalized()
		var perp := dir.orthogonal() * 6.0
		var n := floori(a.distance_to(b) / 12.0)
		for i in range(1, n):
			var p := a + dir * (12.0 * i)
			draw_line(p - perp + dir * 4.0, p + perp - dir * 4.0, COL_TRADE_BLOCKED, 1.5, true)
	for lane: Dictionary in d["lanes"] as Array[Dictionary]:
		var a := to_screen(galaxy.get_system(lane["a"] as int).pos, view)
		var b := to_screen(galaxy.get_system(lane["b"] as int).pos, view)
		var perp := (b - a).normalized().orthogonal()
		var groups := lane["groups"] as Dictionary
		var present: Array[String] = []
		for g in EconView.GROUP_ORDER:
			if groups.has(g):
				present.append(g)
		for i in present.size():
			var off := perp * ((i - (present.size() - 1) * 0.5) * 4.0)
			draw_line(a + off, b + off, Color(EconView.GROUP_COLOUR[present[i]] as Color, 0.9),
					EconView.route_width(groups[present[i]] as float), true)
		var lost := lane["lost_h"] as float
		if lost >= 0.5:
			_text((a + b) * 0.5 + perp * 14.0, "-%d" % roundi(lost), COL_TRADE_LOSS, 13)
	for sh: Dictionary in d["short"] as Array[Dictionary]:
		var p := to_screen(galaxy.get_system(sh["sid"] as int).pos, view) + Vector2(DOT_R + 4.0, -DOT_R - 4.0)
		draw_circle(p, 6.0, COL_TRADE_LOSS)
		draw_arc(p, 6.0, 0.0, TAU, 16, Color(0, 0, 0, 0.8), 1.0, true)
		_text(p + Vector2(-5, 5), "%d" % (sh["items"] as Array[String]).size(), Color(1, 1, 1), 11, HORIZONTAL_ALIGNMENT_CENTER, 10.0)


func _draw_trade_legend() -> void:
	var x := 22.0
	var y := 40.0
	draw_rect(Rect2(x - 10, y - 24, 250, (EconView.GROUP_ORDER.size() + 4) * 20.0 + 8), Color(0, 0, 0, 0.4))
	_text(Vector2(x, y - 6), "Trade, last game hour", COL_DIM, 14)
	for g in EconView.GROUP_ORDER:
		y += 20.0
		draw_line(Vector2(x, y - 5), Vector2(x + 14, y - 5), EconView.GROUP_COLOUR[g] as Color, 4.0)
		_text(Vector2(x + 22, y), EconView.GROUP_NAME[g] as String, COL_TEXT, 14)
	y += 20.0
	draw_circle(Vector2(x + 6, y - 5), 5.0, COL_TRADE_LOSS)
	_text(Vector2(x + 22, y), "Shortage", COL_TEXT, 14)
	y += 20.0
	for i in 3:
		var p := Vector2(x + 2.0 + i * 5.0, y - 5)
		draw_line(p + Vector2(0, 5), p + Vector2(3, -5), COL_TRADE_BLOCKED, 1.5)
	_text(Vector2(x + 22, y), "Blockaded lane (war)", COL_TEXT, 14)
	y += 20.0
	_text(Vector2(x, y), "-N  units lost on the lane", COL_TRADE_LOSS, 14)


## The best run of the shown good: a thick line along its lanes with arrow heads towards the selling system.
func _draw_run(run: Dictionary) -> void:
	if run.is_empty():
		return
	var path := state.galaxy.route(run["buy_system"] as int, run["sell_system"] as int, state)
	for i in range(path.size() - 1):
		if not (_visited.has(path[i]) or _visited.has(path[i + 1]) or (_known.has(path[i]) and _known.has(path[i + 1]))):
			continue
		var a := to_screen(state.galaxy.get_system(path[i]).pos, view)
		var b := to_screen(state.galaxy.get_system(path[i + 1]).pos, view)
		draw_line(a, b, Color(0, 0, 0, 0.7), 8.0, true)
		draw_line(a, b, COL_RUN, 5.0, true)
		var dir := (b - a).normalized()
		var tip := a.lerp(b, 0.6)
		var side := dir.orthogonal() * 9.0
		draw_colored_polygon(PackedVector2Array([tip + dir * 9.0, tip - dir * 7.0 + side, tip - dir * 7.0 - side]), COL_RUN)


## Right of every system with a record of the good: the best sell price, coloured, and under it the cheapest buy. The
## system names stay free below the dots.
func _draw_prices(d: Dictionary, sc: float) -> void:
	var systems := d["systems"] as Dictionary
	for id: int in systems:
		var at := systems[id] as Dictionary
		var p := to_screen(state.galaxy.get_system(id).pos, view) + Vector2(DOT_R + 10.0, 1.0)
		var sell := at["sell"] as int
		_text(p, str(sell), price_colour(sell, d["lo"] as int, d["hi"] as int), 17)
		if (at["buy"] as int) >= 0 and sc >= 6.0:
			_text(p + Vector2(0, 13), "b %d" % (at["buy"] as int), COL_DIM, 12)


func _draw_price_legend() -> void:
	var x := 22.0
	# Under the trade legend when both are on.
	var y := 40.0 + ((EconView.GROUP_ORDER.size() + 4) * 20.0 + 16.0 if trade_overlay else 0.0)
	draw_rect(Rect2(x - 10, y - 24, 300, 52), Color(0, 0, 0, 0.4))
	_text(Vector2(x, y - 6), "%s: sell price, highest green" % Economy.item_name(price_item), COL_TEXT, 14)
	_text(Vector2(x, y + 14), "b: cheapest buy", COL_DIM, 14)


func _draw_lane(l: Dictionary, bright: bool) -> void:
	var a := to_screen(state.galaxy.get_system(l["a"] as int).pos, view)
	var b := to_screen(state.galaxy.get_system(l["b"] as int).pos, view)
	var both_visited := _visited.has(l["a"] as int) and _visited.has(l["b"] as int)
	var st := lane_style(l, state)
	if bright:
		draw_line(a, b, Color(COL_ROUTE, 0.28), 9.0, true)
	var mid := (a + b) * 0.5
	match st:
		LaneStyle.OPEN:
			var col := COL_ROUTE if bright else COL_LANE
			var width := 4.0 if bright else 2.0
			if l.get("own", false) as bool:
				col = COL_OWN_LANE   # also on a route, where the glow under it says so
				width = 4.0 if bright else 3.0
			elif not bright and not both_visited:
				col = Color(col, 0.45)
			draw_line(a, b, col, width, true)
		LaneStyle.LOCKED:
			var fc := faction_colour(l["faction"] as String)
			draw_dashed_line(a, b, fc, 3.0 if bright else 2.0, 9.0, true, true)
			_draw_lock(mid, fc)
			_text(mid + Vector2(10, 5), "%d" % (l["rep"] as int), fc, 13)
		LaneStyle.DAMAGED:
			var d := b - a
			var p1 := a + d * 0.38
			var p2 := a + d * 0.62
			draw_line(a, p1, COL_DAMAGED, 3.0 if bright else 2.0, true)
			draw_line(p2, b, COL_DAMAGED, 3.0 if bright else 2.0, true)
			var perp := d.normalized().orthogonal() * 5.0
			draw_line(p1 - perp, p1 + perp, COL_DAMAGED, 2.0, true)
			draw_line(p2 - perp, p2 + perp, COL_DAMAGED, 2.0, true)


## Front lane: thick red-orange dashes with a small cross at the midpoint (truce: thin pale dashes).
func _draw_front(l: Dictionary) -> void:
	var fs := front_style(l, state.sim)
	if fs == FrontStyle.NONE:
		return
	var a := to_screen(state.galaxy.get_system(l["a"] as int).pos, view)
	var b := to_screen(state.galaxy.get_system(l["b"] as int).pos, view)
	if fs == FrontStyle.TRUCE:
		draw_dashed_line(a, b, COL_TRUCE, 2.0, 6.0, true, true)
		return
	if fs == FrontStyle.BORDER:
		draw_dashed_line(a, b, COL_BORDER, 2.5, 7.0, true, true)
		return
	draw_dashed_line(a, b, COL_FRONT, 5.0, 10.0, true, true)
	var mid := (a + b) * 0.5
	var d := (b - a).normalized()
	var perp := d.orthogonal()
	for sgn: float in [-1.0, 1.0]:
		var dir := (d + perp * sgn).normalized() * 6.0
		draw_line(mid - dir, mid + dir, Color(0, 0, 0, 0.8), 5.0, true)
		draw_line(mid - dir, mid + dir, COL_FRONT, 2.5, true)


## A lane within the array's reach: a thin line in its colour beside the lane.
func _draw_reach(l: Dictionary) -> void:
	var a := to_screen(state.galaxy.get_system(l["a"] as int).pos, view)
	var b := to_screen(state.galaxy.get_system(l["b"] as int).pos, view)
	var off := (b - a).normalized().orthogonal() * 4.0
	draw_line(a + off, b + off, Color(COL_ARRAY, 0.75), 1.5, true)


## A contact of the array, about ten pixels of lines on a dark edge: two chevrons for a raid, a chest for stolen goods,
## a ship broken in two for a wreck, a whole one seen from above, nose to the right, for a hull. None of them reads as
## a letter. A warlord in its reach has his crown (`_draw_warlords`).
func _draw_mark(p: Vector2, kind: String) -> void:
	var strokes: Array = []
	match kind:
		"raid":
			strokes = [[-5, -5, 0, -1, 5, -5], [-5, 0, 0, 4, 5, 0]]
		"nest":
			strokes = [[-5, -4, 5, -4, 5, 4, -5, 4, -5, -4], [-5, -1, 5, -1], [0, -1, 0, 2]]
		"wreck":
			strokes = [[-6, -3, -1, -3, -3, 0, -1, 3, -6, 3, -6, -3], [2, -2, 6, 1, 3, 5, 1, 5, 3, 2, 2, -2]]
		"hull":
			strokes = [[-4, -3, 1, -3, 5, 0, 1, 3, -4, 3, -4, -3], [-6, -1, -4, -1], [-6, 1, -4, 1]]
		"signal":
			strokes = [[-1, 0, 1, 0], [-3, -3, -5, 0, -3, 3], [3, -3, 5, 0, 3, 3]]
	var lines: Array[PackedVector2Array] = []
	for s: Array in strokes:
		var line := PackedVector2Array()
		for i in range(0, s.size(), 2):
			line.append(p + Vector2(s[i] as int, s[i + 1] as int))
		lines.append(line)
	for line in lines:
		draw_polyline(line, Color(0, 0, 0, 0.85), 4.0, true)
	for line in lines:
		draw_polyline(line, MARK_COLOURS[kind] as Color, 1.5, true)


## Warned and running events: arrow from the staging system to the target, pulsing ring and label at the target.
func _draw_events(sim: FactionSim) -> void:
	var seen := {}
	for id in _shown():
		seen[id] = true
	var now := state.world_time
	for ev in sim.events:
		var arrow := event_arrow(ev, state.galaxy, now, seen)
		if arrow.is_empty():
			continue
		var col := arrow["colour"] as Color
		var to_p := to_screen(arrow["to"] as Vector2, view)
		var pulse := 0.5 + 0.5 * sin(_t * 5.0)
		if arrow["tail"] as bool:
			var from_p := to_screen(arrow["from"] as Vector2, view)
			var dir := (to_p - from_p).normalized()
			var tip := to_p - dir * (DOT_R + 19.0)
			draw_line(from_p + dir * (DOT_R + 4.0), tip, Color(0, 0, 0, 0.6), 6.0, true)
			draw_line(from_p + dir * (DOT_R + 4.0), tip, col, 3.5, true)
			var side := dir.orthogonal() * 7.0
			draw_colored_polygon(PackedVector2Array([tip + dir * 11.0, tip - dir * 3.0 + side, tip - dir * 3.0 - side]), col)
		var rr := DOT_R + 19.0 + 3.0 * pulse
		draw_arc(to_p, rr, 0.0, TAU, 32, Color(col, 0.5 + 0.5 * pulse), 3.0, true)
		if arrow["battle"] as bool:
			draw_arc(to_p, rr + 6.0, 0.0, TAU, 32, Color(col, 0.35), 2.0, true)
		_text(to_p + Vector2(-100, -rr - 8.0), arrow["label"] as String, col.lightened(0.25), 15, HORIZONTAL_ALIGNMENT_CENTER, 200.0)


## Control ring, condition flame and flip ring of a system.
func _draw_status(info: SystemInfo, p: Vector2, r: float) -> void:
	var sim := state.sim
	if sim == null or sim.galaxy == null:
		return
	var rec := sim.record(info.id)
	if rec == null or info.faction == "":
		return
	var col := faction_colour(info.faction)
	if rec.control < CONTROL_RING_BELOW:
		var frac := clampf(rec.control / 100.0, 0.02, 1.0)
		draw_arc(p, r + 9.0, -PI * 0.5, -PI * 0.5 + TAU * frac, 24, Color(col.lightened(0.3), 0.95), 3.0, true)
	if rec.station_hp < CONDITION_FLAME_BELOW:
		var f := p + Vector2(-r - 10.0, -r - 10.0)
		draw_colored_polygon(PackedVector2Array([f + Vector2(0, -10), f + Vector2(6, 1), f + Vector2(0, 7), f + Vector2(-6, 1)]), COL_FLAME)
		draw_colored_polygon(PackedVector2Array([f + Vector2(0, -3), f + Vector2(3, 2), f + Vector2(0, 5), f + Vector2(-3, 2)]), Color(1.0, 0.9, 0.4))
	if rec.flips > 0 and state.world_time - rec.flipped_at < FLIP_SHOW_S:
		draw_arc(p, r + 14.0, 0.0, TAU, 32, col, 2.5, true)


func _draw_lock(p: Vector2, col: Color) -> void:
	draw_rect(Rect2(p + Vector2(-4, -2), Vector2(8, 6)), col)
	draw_arc(p + Vector2(0, -2), 3.0, PI, TAU, 8, col, 1.5, true)


## A crown where a warlord was last seen, right of the array's `marks` there, with his name and how long ago that was.
func _draw_warlords(marks: Array[Dictionary]) -> void:
	var row: Dictionary = {}   # system -> crowns already drawn there
	var wide := {}   # system -> half the width of its row of marks
	for m in marks:
		wide[m["sys"]] = (wide.get(m["sys"], 0.0) as float) + MARK_PX * 0.5
	for w in Warlords.list(state):
		var s := Warlords.last_seen(state, w["slot"] as int)
		if s.is_empty() or not is_shown(int(s["system"] as float)):
			continue
		var system := int(s["system"] as float)
		var n := row.get(system, 0) as int
		row[system] = n + 1
		var c := to_screen(state.galaxy.get_system(system).pos, view) \
				+ Vector2(maxf(DOT_R + 12.0, (wide.get(system, 0.0) as float) + 12.0), -DOT_R - 9.0 - n * 16.0)
		draw_polyline(PackedVector2Array([c + Vector2(-7, 5), c + Vector2(-7, -5), c + Vector2(-3, 0), c + Vector2(0, -6),
				c + Vector2(3, 0), c + Vector2(7, -5), c + Vector2(7, 5), c + Vector2(-7, 5)]), Hud.COL_ENEMY, 1.5, true)
		_text(c + Vector2(12, 5), "%s, %s" % [w["name"], Warlords.ago(state.world_time - (s["t"] as float))],
				Hud.COL_ENEMY, 12)


func _draw_system(info: SystemInfo, sc: float) -> void:
	var p := to_screen(info.pos, view)
	var vis := _visited.has(info.id)
	var col := faction_colour(info.faction)
	if not vis:
		col = Color(col.r * 0.6, col.g * 0.6, col.b * 0.6, 0.7)
	var r := DOT_R
	if info.id == state.current_system:
		var pr := r + 6.0 + 2.5 * sin(_t * 4.0)
		draw_arc(p, pr, 0.0, TAU, 32, COL_CURRENT, 2.0, true)
	if info.id == state.galaxy.home_id:
		draw_arc(p, r + 3.5, 0.0, TAU, 24, Color(0.5, 0.9, 1.0), 1.5, true)
	match info.type:
		SystemInfo.Type.HOME:
			draw_circle(p, r, col)
			draw_circle(p, r * 0.45, Color(0.02, 0.03, 0.06))
		SystemInfo.Type.MINING_BELT:
			draw_colored_polygon(PackedVector2Array([p + Vector2(0, -r), p + Vector2(r, 0), p + Vector2(0, r), p + Vector2(-r, 0)]), col)
		SystemInfo.Type.PIRATE_NEST:
			draw_colored_polygon(PackedVector2Array([p + Vector2(0, -r), p + Vector2(r, r * 0.8), p + Vector2(-r, r * 0.8)]), col)
		SystemInfo.Type.TRADE_HUB:
			draw_rect(Rect2(p - Vector2(r, r) * 0.85, Vector2(r, r) * 1.7), col)
		SystemInfo.Type.FACTION_CORE:
			var hex := PackedVector2Array()
			for k in 6:
				hex.append(p + Vector2.from_angle(k * PI / 3.0) * (r + 2.0))
			draw_colored_polygon(hex, col)
			draw_circle(p, r * 0.4, Color(0.02, 0.03, 0.06))
		_:
			draw_arc(p, r * 0.75, 0.0, TAU, 20, col, 2.0, true)
	if info.gallery:
		draw_circle(p + Vector2(r, -r), 2.5, faction_colour("lumen"))
	if fronts:
		_draw_status(info, p, r)
	if info.id == selected:
		draw_rect(Rect2(p - Vector2(r, r) - Vector2(5, 5), (Vector2(r, r) + Vector2(5, 5)) * 2.0), COL_SELECT, false, 1.5)
	if info.id == state.route_target:
		draw_arc(p, r + 9.0, 0.0, TAU, 24, COL_ROUTE, 2.0, true)
	var nm := _name_of(info, sc)
	if nm != "":
		_text(_name_pos(info), nm, COL_TEXT if vis else COL_DIM, NAME_FONT, HORIZONTAL_ALIGNMENT_CENTER, 180.0)


func _draw_legend(area: Vector2) -> void:
	var x := 22.0
	var rel: Array[Dictionary] = relation_rows(state.sim, state.world_time) if fronts else ([] as Array[Dictionary])
	var gate := not Galaxy.own_lanes(state).is_empty()
	# The array's block: a head line, then the kinds it sees right now, two a line.
	var kinds: Array = MARK_KINDS.filter(func(k: String) -> bool: return _contacts.any(func(c: Dictionary) -> bool: return c["kind"] == k))
	var array_rows := 0 if _reach.is_empty() else 1 + ceili(kinds.size() / 2.0)
	var sites := not site_marks().is_empty()
	var rumours := _finds.values().any(func(t: String) -> bool: return t.begins_with("Rumoured"))
	var old := _finds.values().any(func(t: String) -> bool: return not t.begins_with("Rumoured"))
	var rows := Factions.all().size() + 1 + rel.size() + (1 if gate else 0) + (1 if sites else 0) + int(rumours) + int(old) \
			+ array_rows
	var y := size.y - 24.0 - rows * 20.0
	draw_rect(Rect2(x - 10, y - 24, 300, rows * 20.0 + 56), Color(0, 0, 0, 0.4))
	_text(Vector2(x, y - 6), "Factions", COL_DIM, 14)
	for f in Factions.all():
		y += 20.0
		draw_rect(Rect2(x, y - 11, 11, 11), f.map_colour)
		var tail := "scattered" if f.scattered else STANDING_NAMES[state.standing(f.id)]
		if f.hostile:
			tail = "hostile"
		elif not f.scattered:
			tail += " %d" % state.rep(f.id)
		_text(Vector2(x + 18, y), "%s  %s" % [f.display_name, tail], COL_TEXT, 14)
	y += 20.0
	draw_rect(Rect2(x, y - 11, 11, 11), COL_INDEPENDENT)
	_text(Vector2(x + 18, y), "Independent", COL_TEXT, 14)
	if gate:
		y += 20.0
		draw_line(Vector2(x, y - 5), Vector2(x + 11, y - 5), COL_OWN_LANE, 3.0)
		_text(Vector2(x + 18, y), "Your gate", COL_TEXT, 14)
	if sites:
		y += 20.0
		_draw_site_mark(Vector2(x + 6, y - 6), COL_TEXT)
		_text(Vector2(x + 18, y), "Building site", COL_TEXT, 14)
	if rumours:
		y += 20.0
		_draw_find_mark(Vector2(x + 6, y - 5), true)
		_text(Vector2(x + 18, y), "Rumoured signal", COL_TEXT, 14)
	if old:
		y += 20.0
		_draw_find_mark(Vector2(x + 6, y - 5), false)
		_text(Vector2(x + 18, y), "Old place", COL_TEXT, 14)
	for rr in rel:
		y += 20.0
		draw_line(Vector2(x, y - 5), Vector2(x + 11, y - 5), rr["col"] as Color, 3.0)
		_text(Vector2(x + 18, y), rr["text"] as String, COL_TEXT, 14)
	if not _reach.is_empty():
		y += 20.0
		draw_line(Vector2(x, y - 5), Vector2(x + 11, y - 5), COL_ARRAY, 2.0)
		_text(Vector2(x + 18, y), "Deep array reach", COL_TEXT, 14)
		for i in kinds.size():
			if i % 2 == 0:
				y += 20.0
			var col_x := x + 140.0 * (i % 2)
			_draw_mark(Vector2(col_x + 5, y - 5), kinds[i] as String)
			_text(Vector2(col_x + 18, y), MARK_NAMES[kinds[i]] as String, COL_TEXT, 14)
	var help := InputSetup.expand("LMB select   RMB drag: pan   Wheel: zoom   {ui_accept}: set route   {galaxy_map} / {pause}: close")
	var w := _font.get_string_size(help, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 14).x
	# Centred on the map, but clear of the faction box in the corner.
	_text(Vector2(maxf(area.x * 0.5 - w * 0.5, 324.0), size.y - 14), help, COL_DIM, 14)


func _draw_hold() -> void:
	if _hold < 0.0 or _hold >= HOLD_JUMP_S:
		return
	var c := Vector2((view["size"] as Vector2).x * 0.5, size.y - 60.0)
	draw_arc(c, 18.0, -PI * 0.5, -PI * 0.5 + TAU * (_hold / HOLD_JUMP_S), 32, COL_ROUTE, 4.0, true)
