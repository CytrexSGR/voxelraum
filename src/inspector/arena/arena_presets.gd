class_name ArenaPresets
extends RefCounted
## Preset list of the arena. The balance cells are read at run time from the gate's own constants
## (`tests/test_balance_combat.gd`: WINDOWS, PIRATE_WINDOWS, KNOWN_GAPS, CLASSES), so the presets never drift from the gate.
## When that script cannot be loaded the list is empty and `unavailable()` is true ("Balance presets unavailable").

const TEST_PATH := "res://tests/test_balance_combat.gd"
const INF_HI := 100000.0
const REF_FAC := "shipwrights"

static var _consts: Dictionary = {}
static var _loaded := false


## The test script's constant map ({} when it does not load).
static func constants() -> Dictionary:
	if _loaded:
		return _consts
	_loaded = true
	var scr := (load(TEST_PATH) as Script) if ResourceLoader.exists(TEST_PATH) else null   # a build has no tests
	if scr != null:
		_consts = scr.get_script_constant_map()
	if not (_consts.has("WINDOWS") and _consts.has("PIRATE_WINDOWS") and _consts.has("KNOWN_GAPS") and _consts.has("CLASSES")):
		_consts = {}
	return _consts


static func reload() -> void:
	_loaded = false
	_consts = {}


static func unavailable() -> bool:
	return constants().is_empty()


static func windows() -> Dictionary:
	return constants().get("WINDOWS", {}) as Dictionary


static func pirate_windows() -> Dictionary:
	return constants().get("PIRATE_WINDOWS", {}) as Dictionary


static func known_gaps() -> Array:
	return constants().get("KNOWN_GAPS", []) as Array


static func classes() -> Array[String]:
	var out: Array[String] = []
	for c: Variant in (constants().get("CLASSES", []) as Array):
		out.append(c as String)
	return out


# --- bench presets -----------------------------------------------------------------------------------------

## Every WINDOWS cell, every PIRATE_WINDOWS row and the information rows "Your ship vs <class>". Each entry:
## {"id", "title", "group", "setup"}.
static func bench_presets() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if unavailable():
		return out
	var cls := classes()
	var w := windows()
	for a in cls:
		var row := w.get(a, {}) as Dictionary
		for t in cls:
			if row.has(t):
				out.append({"id": "bench:%s>%s" % [a, t], "title": "%s vs %s" % [a.capitalize(), t.capitalize()], "group": "Shipwrights cells",
						"setup": ArenaSetup.bench(REF_FAC, a, REF_FAC, t)})
	var pw := pirate_windows()
	for c in cls:
		if pw.has(c):
			out.append({"id": "bench:pirate:%s" % c, "title": "Pirate %s vs your ship" % c, "group": "Pirates vs your ship",
					"setup": ArenaSetup.bench("pirates", c, "player", "player")})
	for c in cls:
		out.append({"id": "bench:player>%s" % c, "title": "Your ship vs %s" % c.capitalize(), "group": "Your ship (information)",
				"setup": ArenaSetup.bench("player", "player", REF_FAC, c)})
	return out


## Window [lo, hi] of a bench setup in seconds, [] for the information rows.
static func window_of(setup: Dictionary) -> Array:
	var a := setup["a"] as Dictionary
	var b := setup["b"] as Dictionary
	var af := a["faction"] as String
	var bf := b["faction"] as String
	if af == REF_FAC and bf == REF_FAC:
		return (windows().get(a["class"], {}) as Dictionary).get(b["class"], []) as Array
	if af == "pirates" and bf == "player":
		return pirate_windows().get(a["class"], []) as Array
	return []


## The KNOWN_GAPS key of a bench setup ("corvette>cruiser", "pirate:cruiser"), "" when it has none.
static func gap_key(setup: Dictionary) -> String:
	var a := setup["a"] as Dictionary
	var b := setup["b"] as Dictionary
	var af := a["faction"] as String
	var bf := b["faction"] as String
	if af == REF_FAC and bf == REF_FAC:
		return "%s>%s" % [a["class"], b["class"]]
	if af == "pirates" and bf == "player":
		return "pirate:%s" % a["class"]
	return ""


## The gate's time limit for a cell: test_balance_combat `_ttk`, `_pirate_rows`, `_player_rows`.
static func gate_limit(setup: Dictionary) -> float:
	var w := window_of(setup)
	var a := setup["a"] as Dictionary
	var b := setup["b"] as Dictionary
	if (a["faction"] as String) == REF_FAC and (b["faction"] as String) == REF_FAC:
		return 400.0 if w.is_empty() else minf(maxf((w[1] as float) * 2.5, 60.0), 500.0)
	if (a["faction"] as String) == "pirates" and (b["faction"] as String) == "player":
		return maxf((w[1] as float) * 3.0, 60.0) if not w.is_empty() else 300.0
	return 300.0


static func fmt_window(w: Array) -> String:
	if w.is_empty():
		return "no window (information)"
	var hi := w[1] as float
	return "%.0f to %.0f s" % [w[0] as float, hi] if hi < INF_HI else "at least %.0f s" % [w[0] as float]


## Verdict of a measured ttk against the window: {"state": "ok"|"out"|"gap"|"info", "text", "gap"}.
static func verdict(setup: Dictionary, ttk: float) -> Dictionary:
	var w := window_of(setup)
	if w.is_empty():
		return {"state": "info", "text": "Information only, no window", "gap": ""}
	var ok := ttk >= 0.0 and ttk >= (w[0] as float) and ttk <= (w[1] as float)
	var key := gap_key(setup)
	if ok:
		return {"state": "ok", "text": "In window (%s)" % fmt_window(w), "gap": key}
	if key != "" and known_gaps().has(key):
		return {"state": "gap", "text": "Known gap: %s (window %s)" % [key, fmt_window(w)], "gap": key}
	return {"state": "out", "text": "Out of window (%s)" % fmt_window(w), "gap": key}


static func verdict_colour(state: String) -> Color:
	match state:
		"ok":
			return Color(0.45, 0.9, 0.5)
		"out":
			return Color(1.0, 0.4, 0.38)
		"gap":
			return Color(1.0, 0.74, 0.28)
	return InspectorUi.DIM


# --- live presets ------------------------------------------------------------------------------------------

## Balance questions as live fights. Every setup passes `ArenaSetup.validate`.
static func live_presets() -> Array[Dictionary]:
	return [
		{"id": "live:raid", "title": "Pirate raid: 3 pirate corvettes vs 1 shipwrights frigate at a trade post", "group": "Live",
				"setup": ArenaSetup.make(ArenaSetup.side("pirates", "corvette", 3), ArenaSetup.side("shipwrights", "frigate", 1), 1, "trade_post")},
		{"id": "live:border", "title": "Border fight: 3 cranefolk corvettes vs 3 salvagers corvettes", "group": "Live",
				"setup": ArenaSetup.make(ArenaSetup.side("cranefolk", "corvette", 3), ArenaSetup.side("salvagers", "corvette", 3), 1)},
		{"id": "live:lumen", "title": "Pirates vs Lumen: 4 pirate fighters vs 2 lumen corvettes", "group": "Live",
				"setup": ArenaSetup.make(ArenaSetup.side("pirates", "fighter", 4), ArenaSetup.side("lumen", "corvette", 2), 1)},
		{"id": "live:player", "title": "Your ship vs 1 pirate corvette", "group": "Live",
				"setup": ArenaSetup.make(ArenaSetup.side("shipwrights", "corvette", 0, true), ArenaSetup.side("pirates", "corvette", 1), 1)},
		{"id": "live:heavy", "title": "Heavy clash: 1 shipwrights cruiser vs 1 pirate cruiser", "group": "Live",
				"setup": ArenaSetup.make(ArenaSetup.side("shipwrights", "cruiser", 1), ArenaSetup.side("pirates", "cruiser", 1), 1)},
		{"id": "live:balance", "title": "Pirates vs Shipwrights: 3 pirate frigates vs 2 shipwrights frigates", "group": "Live",
				"setup": ArenaSetup.make(ArenaSetup.side("pirates", "frigate", 3), ArenaSetup.side("shipwrights", "frigate", 2), 1)},
	]


static func by_id(id: String) -> Dictionary:
	for p in live_presets():
		if (p["id"] as String) == id:
			return p
	for p in bench_presets():
		if (p["id"] as String) == id:
			return p
	return {}
