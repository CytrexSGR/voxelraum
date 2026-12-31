class_name SignalInfo
extends RefCounted
## What the player reads about signals, relics and charts (docs/plan-sandbox-9-signals.md). `Main.signals` (a
## `SignalSites`) says what is here; where it is missing the UI shows nothing of it.

const UNKNOWN := "Unknown signal"
const KIND_NAMES := {"cache": "Cache", "derelict": "Derelict", "distress": "Distress call", "rock": "Rich rock",
		"box": "Black box"}
const COL := Color(0.82, 0.66, 1.0)
const COL_SPOT := Color(1.0, 0.84, 0.45)
## A marked course ends this far from what is there.
const APPROACH_M := 120.0
const RELIC_APPROACH_M := 500.0
const SIGNAL_SIZE_M := 20.0
const RELIC_SIZE_M := 300.0


## The node that knows what is here, null without one. The meta is how a test stands in for it.
static func sites(m: Main) -> Node:
	if m == null or ShipCommands.refusal(m) != "":
		return null
	return m.get_meta(&"signals") as Node if m.has_meta(&"signals") else m.signals   # a test puts its own stand-in there


static func current(m: Main) -> Dictionary:
	var s := sites(m)
	return {} if s == null else s.call("current") as Dictionary


static func spots(m: Main) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var s := sites(m)
	if s != null:
		out.assign(s.call("spots") as Array)
	return out


static func id_of(cur: Dictionary) -> String:
	return (cur["signal"] as Dictionary)["id"] as String


static func key(cur: Dictionary) -> String:
	return "signal:" + id_of(cur)


## "Unknown signal" until he was close, then what it is.
static func title(cur: Dictionary) -> String:
	if not (cur["seen"] as bool):
		return UNKNOWN
	var sig := cur["signal"] as Dictionary
	if cur["relic"] as bool:
		return sig["name"] as String
	return KIND_NAMES.get(sig.get("kind", ""), UNKNOWN) as String


## What there is to do at each kind, said once he was close.
const HINTS := {
	"cache": "Fly onto the crates to load them",
	"derelict": "Cut it up with the mining beam. One part is still on it.",
	"distress": "Beat the pirates or draw them off. The bar is how long the freighter still holds.",
	"rock": "Rich in ore, with rarer ore in its core",
	"box": "Stay within %d m until it is read" % int(SignalSites.BOX_M),
}
const TRAP_HINT := "Ambush: there is no freighter. Beat them or leave."


## What to do there, "" before he was close.
static func detail(cur: Dictionary) -> String:
	if not (cur["seen"] as bool):
		return ""
	var sig := cur["signal"] as Dictionary
	if cur["relic"] as bool:
		if sig["found"] as bool:
			return "You have read all that is written here"
		var read := sig["read"] as int
		var n := (read & 1) + (read >> 1 & 1) + (read >> 2 & 1)
		return "Something is written at three places: %d of 3 read. Fly close to the marks." % n
	if sig.get("trap", false) as bool:
		return TRAP_HINT
	return HINTS.get(sig.get("kind", ""), "") as String


static func progress_text(cur: Dictionary) -> String:
	var p := cur.get("progress", -1.0) as float
	return "" if p < 0.0 else "%d %%" % floori(clampf(p, 0.0, 1.0) * 100.0)


# --- maps ----------------------------------------------------------------------------------------

## The entry of the system map and the list; "Fly there" ends beside it.
static func map_items(m: Main, from: Vector3) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var cur := current(m)
	if cur.is_empty():
		return out
	var relic := cur["relic"] as bool
	var centre := cur["pos"] as Vector3
	var off := RELIC_APPROACH_M if relic else APPROACH_M
	var away := (from - centre).normalized() if from.distance_to(centre) > 1.0 else Vector3.UP
	var pos := centre + away * off
	var seen := cur["seen"] as bool
	var lines := PackedStringArray()
	if detail(cur) != "":
		lines.append(detail(cur))
	elif not seen:
		lines.append("Fly closer to see what it is")
	out.append({"kind": MapMath.K_STATION, "key": key(cur), "ref": null, "pos": pos, "heading": Vector2.ZERO,
			"name": title(cur), "kind_name": "Old place" if relic and seen else "Signal", "sub": "",
			"faction": "", "stance": MapMath.Stance.NEUTRAL, "col": COL_SPOT if relic and seen else COL, "mission": false,
			"mission_label": "", "next": false, "lane": 0, "radius": 0.0, "height": pos.y - from.y, "aim": centre,
			"size": RELIC_SIZE_M if relic and seen else SIGNAL_SIZE_M, "lines": lines, "signal": true})
	return out


# --- logs and charts -----------------------------------------------------------------------------

## The three lines of a relic's log in the order of the story, unread ones as "...".
static func log_rows(relic: Dictionary) -> Array[String]:
	var lines := relic["lines"] as Array
	var found := relic["found"] as bool
	var read := relic["read"] as int
	var out: Array[String] = []
	for i in lines.size():
		out.append(lines[i] as String if found or (read & (1 << i)) != 0 else "...")
	return out


static func pieces_of(state: GameState, index: int) -> int:
	return int((state.finds.get("pieces", {}) as Dictionary).get(str(index), 0) as float)


static func _system_name(state: GameState, id: int) -> String:
	var info := state.galaxy.get_system(id)
	return info.name if info != null else "unknown space"


## The charts and relics of the mission log: [{"head", "log": Array[String]}]. A relic has no name until it is
## charted, found or read.
static func chart_rows(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if state == null:
		return out
	for r in Signals.relics(state):
		var found := r["found"] as bool
		var started := (r["read"] as int) > 0
		var pieces := pieces_of(state, r["index"] as int)
		var where := _system_name(state, r["system"] as int)
		var head := ""
		if found:
			head = "%s, found in %s" % [r["name"], where]
		elif r["charted"] as bool:
			head = "%s, charted, in %s" % [r["name"], where]
		elif started:
			head = "%s, in %s" % [r["name"], where]
		elif pieces > 0:
			head = "Chart, %d of %d pieces" % [pieces, Signals.PIECES]
		if head == "":
			continue
		var none: Array[String] = []   # a found one's log is in the chronicle
		out.append({"head": head, "log": log_rows(r) if started and not found else none})
	return out


## The notice for what a signal gave, "" when it gave nothing.
static func finished_text(state: GameState, sig: Dictionary, what: Dictionary) -> String:
	var parts := PackedStringArray()
	var cr := what.get("credits", 0) as int
	if cr > 0:
		parts.append(Hud.format_credits(cr))
	var rep := what.get("rep", 0) as int
	var faction := what.get("faction", "") as String
	if rep != 0 and faction != "":
		parts.append("%s %+d" % [GalaxyMap.faction_name(faction), rep])
	var item := what.get("item", "") as String
	if item != "":
		parts.append(Items.name_of(item))
	var piece := what.get("piece", {}) as Dictionary
	if not piece.is_empty():
		var relics := Signals.relics(state)
		var i := piece["relic"] as int
		if piece["charted"] as bool and i < relics.size():
			parts.append("chart finished, something old in %s" % _system_name(state, relics[i]["system"] as int))
		else:
			parts.append("chart piece %d of %d" % [piece["pieces"], Signals.PIECES])
	if parts.is_empty():
		return ""
	var head := "Old place" if sig.has("name") else KIND_NAMES.get(sig.get("kind", ""), "Signal") as String
	return "%s: %s" % [head, ", ".join(parts)]


## `text` as rows no wider than `width`; a line break of its own starts a new row.
static func wrap(font: Font, text: String, fsize: int, width: float) -> Array[String]:
	var out: Array[String] = []
	for part in text.split("\n"):
		var row := ""
		for word in part.split(" "):
			var longer := word if row == "" else row + " " + word
			if row != "" and font.get_string_size(longer, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fsize).x > width:
				out.append(row)
				row = word
			else:
				row = longer
		out.append(row)
	return out


# --- rumours -------------------------------------------------------------------------------------

## The line of an outpost's rumour (`Signals.rumour`).
static func rumour_text(state: GameState, station_entry: Dictionary, row: Dictionary) -> String:
	var left := GalaxyMap.hours_minutes(row["left_s"] as float)
	if row["kind"] == "piece":
		return "Chart piece to something old, on offer for %s" % left
	var here := Trade.system_of(station_entry["id"] as String)
	var system := row["system"] as int
	var gates := GalaxyMap.hops_from(state.galaxy, here, Signals.RUMOUR_HOPS).get(system, 0) as int
	return "Signal in %s, %d gate%s away, gone in %s" % [_system_name(state, system), gates, "" if gates == 1 else "s", left]
