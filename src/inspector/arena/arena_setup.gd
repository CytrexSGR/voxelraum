class_name ArenaSetup
extends RefCounted
## Pure data of an arena fight (docs/plan-day-inspector.md, decision 8, package I3).
## A setup is a plain Dictionary so it survives scene changes in `InspectorBoot.page_args["arena"]`:
##   {"mode": "live"|"bench", "seed": int, "distance_m": float, "a": side, "b": side,
##    "at_station": ""|"trade_post"|"shipyard"|"outpost"|"nest", "limit_s": float}
## side (live) = {"faction": id, "class": id, "count": 0..8, "player_ship": bool}
## side (bench) = {"faction": id | "player", "class": id | "player"}; bench has no count and no distance.

const MODE_LIVE := "live"
const MODE_BENCH := "bench"
const DIST_DEFAULT := 1000.0
const DIST_MIN := 200.0
const DIST_MAX := 1400.0
const COUNT_MAX := 8
const LIMIT_DEFAULT := 300.0
## The team of a side whose faction shares the other side's team.
const TEAM_SECOND := 21
## Station kind names as the setup stores them, in `NpcStation.Kind` order.
const STATION_IDS: Array[String] = ["trade_post", "shipyard", "outpost", "nest"]
const STATION_NAMES: Array[String] = ["Trade post", "Shipyard", "Outpost", "Pirate nest"]


static func station_kind(id: String) -> int:
	return STATION_IDS.find(id)


static func station_name(id: String) -> String:
	var k := station_kind(id)
	return STATION_NAMES[k] if k >= 0 else "None"


static func side(faction: String, cls: String, count := 1, player_ship := false) -> Dictionary:
	return {"faction": faction, "class": cls, "count": count, "player_ship": player_ship}


static func make(a: Dictionary, b: Dictionary, seed_value := 1, at_station := "", distance_m := DIST_DEFAULT, mode := MODE_LIVE, limit_s := LIMIT_DEFAULT) -> Dictionary:
	return {"mode": mode, "seed": seed_value, "distance_m": distance_m, "a": a.duplicate(), "b": b.duplicate(), "at_station": at_station, "limit_s": limit_s}


static func default_setup() -> Dictionary:
	return make(side("salvagers", "fighter", 2), side("pirates", "fighter", 2))


## A bench (balance cell) setup: the gate's reference ships. `limit_s` <= 0 asks `ArenaPresets` for the gate's limit.
static func bench(att_faction: String, att_class: String, tgt_faction: String, tgt_class: String, seed_value := 1, limit_s := 0.0) -> Dictionary:
	return {"mode": MODE_BENCH, "seed": seed_value, "distance_m": 300.0, "a": {"faction": att_faction, "class": att_class},
			"b": {"faction": tgt_faction, "class": tgt_class}, "at_station": "", "limit_s": limit_s}


static func is_bench(setup: Dictionary) -> bool:
	return (setup.get("mode", MODE_LIVE) as String) == MODE_BENCH


## Classes `faction` flies (FactionDef.ship_classes), [] for an unknown faction.
static func classes_of(faction: String) -> PackedStringArray:
	var def := Factions.get_def(faction)
	return def.ship_classes if def != null else PackedStringArray()


## Station ids (`STATION_IDS`) the faction owns (FactionDef.station_kinds).
static func stations_of(faction: String) -> PackedStringArray:
	var out := PackedStringArray()
	var def := Factions.get_def(faction)
	if def == null:
		return out
	for k in def.station_kinds:
		if k >= 0 and k < STATION_IDS.size():
			out.append(STATION_IDS[k])
	return out


static func faction_name(id: String) -> String:
	if id == "player":
		return "Your ship"
	var def := Factions.get_def(id)
	return def.display_name if def != null else id


static func class_name_of(id: String) -> String:
	if id == "player":
		return "Your ship"
	var c := ShipClasses.get_def(id) if id != "" else null
	return c.display_name if c != null else id.capitalize()


## "" when the setup can run, else a readable reason. LIVE setups are checked against the faction data; BENCH setups
## only for shape (they use the gate's reference ships, whatever the class).
static func validate(setup: Dictionary) -> String:
	var a := setup.get("a", {}) as Dictionary
	var b := setup.get("b", {}) as Dictionary
	if a.is_empty() or b.is_empty():
		return "Both sides need a faction and a class."
	if is_bench(setup):
		for s: Dictionary in [a, b]:
			if (s.get("class", "") as String) == "" or (s.get("faction", "") as String) == "":
				return "Pick a faction and a class for both sides."
		return ""
	var dist := setup.get("distance_m", DIST_DEFAULT) as float
	if dist < DIST_MIN - 0.001 or dist > DIST_MAX + 0.001:
		return "Distance must be between %d and %d m." % [int(DIST_MIN), int(DIST_MAX)]
	for k: String in ["a", "b"]:
		var s := setup[k] as Dictionary
		var label := "Side " + k.to_upper()
		var fac := s.get("faction", "") as String
		var cls := s.get("class", "") as String
		var count := s.get("count", 1) as int
		var player := s.get("player_ship", false) as bool
		var def := Factions.get_def(fac)
		if def == null:
			return "%s: unknown faction." % label
		if count < 0 or count > COUNT_MAX:
			return "%s: the number of ships must be between 1 and %d." % [label, COUNT_MAX]
		if count == 0 and not player:
			return "%s needs at least one ship." % label
		if count > 0 and not (cls in def.ship_classes):
			return "%s has no %s class." % [def.display_name, class_name_of(cls).to_lower()]
	var at := setup.get("at_station", "") as String
	if at != "":
		var kind := station_kind(at)
		var bdef := Factions.get_def((b.get("faction", "") as String))
		if kind < 0:
			return "Unknown station kind."
		if bdef != null and not (kind in bdef.station_kinds):
			return "%s has no %s." % [bdef.display_name, station_name(at).to_lower()]
	var lim := setup.get("limit_s", LIMIT_DEFAULT) as float
	if lim < 10.0 or lim > 1800.0:
		return "Time limit must be between 10 and 1800 s."
	return ""


## Teams of side A and B: each side's faction team, 0 for a side with the player's ship, B moves to 21 on a clash.
static func teams(setup: Dictionary) -> Vector2i:
	var a := setup["a"] as Dictionary
	var b := setup["b"] as Dictionary
	var ta := 0 if (a.get("player_ship", false) as bool) else Teams.of_faction(a.get("faction", "") as String)
	var tb := 0 if (b.get("player_ship", false) as bool) else Teams.of_faction(b.get("faction", "") as String)
	if ta == tb:
		tb = TEAM_SECOND
	return Vector2i(ta, tb)


## One line for the history and the headings: "3 Pirates Corvette vs 1 Shipwrights Frigate at a Trade post (seed 7)".
static func describe(setup: Dictionary) -> String:
	if is_bench(setup):
		return "%s vs %s (seed %d)" % [_bench_side(setup["a"] as Dictionary), _bench_side(setup["b"] as Dictionary), setup.get("seed", 1) as int]
	var txt := "%s vs %s" % [_side_text(setup["a"] as Dictionary), _side_text(setup["b"] as Dictionary)]
	var at := setup.get("at_station", "") as String
	if at != "":
		txt += " at a " + station_name(at).to_lower()
	return "%s (seed %d)" % [txt, setup.get("seed", 1) as int]


static func _side_text(s: Dictionary) -> String:
	var n := s.get("count", 1) as int
	var parts: Array[String] = []
	if (s.get("player_ship", false) as bool):
		parts.append("your ship")
	if n > 0:
		parts.append("%d %s %s" % [n, faction_name(s.get("faction", "") as String), class_name_of(s.get("class", "") as String).to_lower()])
	return " + ".join(parts)


static func _bench_side(s: Dictionary) -> String:
	var f := s.get("faction", "") as String
	if f == "player":
		return "your ship"
	return "%s %s" % [faction_name(f), class_name_of(s.get("class", "") as String).to_lower()]


## Keeps a setup that came back from `page_args` usable: missing keys filled with defaults, numbers typed.
static func normalise(setup: Dictionary) -> Dictionary:
	var d := default_setup()
	var out := {}
	out["mode"] = setup.get("mode", MODE_LIVE) as String
	out["seed"] = setup.get("seed", 1) as int
	out["distance_m"] = setup.get("distance_m", DIST_DEFAULT) as float
	out["at_station"] = setup.get("at_station", "") as String
	out["limit_s"] = setup.get("limit_s", LIMIT_DEFAULT) as float
	for k: String in ["a", "b"]:
		var s := setup.get(k, d[k]) as Dictionary
		var n := {"faction": s.get("faction", "") as String, "class": s.get("class", "") as String}
		if not is_bench(out):
			n["count"] = s.get("count", 1) as int
			n["player_ship"] = s.get("player_ship", false) as bool
		out[k] = n
	return out


## For `InspectorBoot.page_args`: a deep copy made of plain values.
static func to_args(setup: Dictionary) -> Dictionary:
	return normalise(setup)


static func from_args(args: Dictionary) -> Dictionary:
	if args.is_empty():
		return default_setup()
	return normalise(args)
