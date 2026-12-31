class_name Contracts
extends RefCounted
## Build contracts at the home station (docs/plan-builder-1.md, P3b). Three contracts from `data/world/contracts/contracts.json`,
## cut to three templates (hauler, gunboat, shielded): each asks for a saved design whose `DesignSheet` meets a list of
## stat limits, pays a fixed amount of credits and faction reputation once, and the reputation opens faction unlocks
## (blocks, paint, styles, blueprints) that the build menu reads from the same `GameState`. No market is touched: the
## payout is the same with the economy off (legacy market) and on. Delivered ids live in `GameState.contracts_done`.
##
## `requires` rows are `{"stat", "min"?, "max"?}`; `STATS` names the stats: how to read them off a sheet, a label and a unit.

const PATH := "res://data/world/contracts/contracts.json"
const TEMPLATES: Array[String] = ["hauler", "gunboat", "shielded"]
## stat -> {"label", "unit", "digits"} (digits: decimals shown).
const STATS := {
	"blocks": {"label": "Blocks", "unit": "", "digits": 0},
	"length": {"label": "Length", "unit": " m", "digits": 1},
	"cargo": {"label": "Cargo", "unit": "", "digits": 0},
	"accel": {"label": "Acceleration", "unit": " m/s^2", "digits": 1},
	"hp": {"label": "Hull HP", "unit": "", "digits": 0},
	"turrets": {"label": "Turrets", "unit": "", "digits": 0},
	"dps": {"label": "Weapon damage", "unit": "/s", "digits": 0},
	"shield": {"label": "Shield", "unit": "", "digits": 0},
}
## Unlock kinds that a reward can open, as the faction rows name them.
const _UNLOCK_KINDS: Array[String] = ["block", "paint", "kit", "blueprint"]

static var _list: Array[Dictionary] = []
static var _loaded := false


## The contracts in file order. Rows with a bad shape are skipped with a warning.
static func all() -> Array[Dictionary]:
	if not _loaded:
		_loaded = true
		_list = _read(PATH)
	return _list


static func _read(path: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_warning("Contracts: %s is missing" % path)
		return out
	var v: Variant = JSON.parse_string(f.get_as_text())
	if not (v is Dictionary) or not ((v as Dictionary).get("contracts") is Array):
		push_warning("Contracts: %s has no contracts list" % path)
		return out
	for row_v: Variant in (v as Dictionary)["contracts"] as Array:
		var why := _row_error(row_v)
		if why != "":
			push_warning("Contracts: skipped a row: %s" % why)
			continue
		out.append(_clean(row_v as Dictionary))
	return out


## Forgets the loaded file (tests that rewrite it).
static func reload() -> void:
	_loaded = false
	_list = []


static func _row_error(row_v: Variant) -> String:
	if not (row_v is Dictionary):
		return "not a dictionary"
	var row := row_v as Dictionary
	for k: String in ["id", "template", "faction", "title"]:
		if not (row.get(k) is String) or (row[k] as String) == "":
			return "missing '%s'" % k
	if not (row.get("reward_cr") is float or row.get("reward_cr") is int) or not (row.get("reward_rep") is float or row.get("reward_rep") is int):
		return "%s: reward is not a number" % row["id"]
	if Factions.get_def(row["faction"] as String) == null:
		return "%s: unknown faction" % row["id"]
	if not (row.get("requires") is Array) or (row["requires"] as Array).is_empty():
		return "%s: no requirements" % row["id"]
	for r_v: Variant in row["requires"] as Array:
		if not (r_v is Dictionary) or not STATS.has((r_v as Dictionary).get("stat", "")):
			return "%s: unknown stat" % row["id"]
		if not (r_v as Dictionary).has("min") and not (r_v as Dictionary).has("max"):
			return "%s: a requirement without min or max" % row["id"]
	return ""


static func _clean(row: Dictionary) -> Dictionary:
	var req: Array[Dictionary] = []
	for r_v: Variant in row["requires"] as Array:
		var r := r_v as Dictionary
		var o := {"stat": r["stat"] as String}
		if r.has("min"):
			o["min"] = float(r["min"] as float)
		if r.has("max"):
			o["max"] = float(r["max"] as float)
		req.append(o)
	return {"id": row["id"], "template": row["template"], "faction": row["faction"], "title": row["title"],
		"text": row.get("text", "") as String, "reward_cr": int(row["reward_cr"] as float), "reward_rep": int(row["reward_rep"] as float),
		"requires": req}


static func find(id: String) -> Dictionary:
	for c in all():
		if (c["id"] as String) == id:
			return c
	return {}


# --- checking a design ---------------------------------------------------------------------------

## The value of `stat` on a sheet from `DesignSheet.measure`.
static func stat_value(sheet: Dictionary, stat: String) -> float:
	match stat:
		"blocks":
			return float(sheet.get("blocks", 0) as int)
		"length":
			var m := sheet.get("size_m", Vector3.ZERO) as Vector3
			return maxf(m.x, maxf(m.y, m.z))
		"cargo":
			return sheet.get("cargo", 0.0) as float
		"accel":
			return sheet.get("accel", 0.0) as float
		"hp":
			return sheet.get("hp", 0.0) as float
		"turrets":
			return float((sheet.get("turrets", {}) as Dictionary).get("total", 0) as int)
		"dps":
			return (sheet.get("turrets", {}) as Dictionary).get("dps", 0.0) as float
		"shield":
			return (sheet.get("shields", {}) as Dictionary).get("capacity", 0.0) as float
	return 0.0


static func _num(v: float, stat: String) -> String:
	var spec := STATS[stat] as Dictionary
	return ("%." + str(spec["digits"] as int) + "f%s") % [v, spec["unit"] as String]


## "Cargo 0, needs at least 40" style text of one requirement row.
static func requirement_text(r: Dictionary) -> String:
	var stat := r["stat"] as String
	var label := (STATS[stat] as Dictionary)["label"] as String
	if r.has("min") and r.has("max"):
		return "%s %s to %s" % [label, _num(r["min"] as float, stat), _num(r["max"] as float, stat)]
	if r.has("min"):
		return "%s at least %s" % [label, _num(r["min"] as float, stat)]
	return "%s at most %s" % [label, _num(r["max"] as float, stat)]


## Every requirement the sheet fails, as texts ("Cargo 0, needs at least 40"). Empty = the design meets the contract.
## An empty sheet (no design) fails with one text.
static func check_sheet(contract: Dictionary, sheet: Dictionary) -> Array[String]:
	var out: Array[String] = []
	if sheet.is_empty() or (sheet.get("blocks", 0) as int) == 0:
		out.append("Choose a saved blueprint")
		return out
	for r_v: Variant in contract["requires"] as Array:
		var r := r_v as Dictionary
		var stat := r["stat"] as String
		var have := stat_value(sheet, stat)
		var label := (STATS[stat] as Dictionary)["label"] as String
		if r.has("min") and have < (r["min"] as float) - 1e-6:
			out.append("%s %s, needs at least %s" % [label, _num(have, stat), _num(r["min"] as float, stat)])
		elif r.has("max") and have > (r["max"] as float) + 1e-6:
			out.append("%s %s, needs at most %s" % [label, _num(have, stat), _num(r["max"] as float, stat)])
	return out


## Same as `check_sheet` over a clip (`DesignSheet.measure`).
static func check(contract: Dictionary, clip: VoxelClip, flown := false) -> Array[String]:
	return check_sheet(contract, DesignSheet.measure(clip, flown))


# --- state ---------------------------------------------------------------------------------------

static func is_done(state: GameState, id: String) -> bool:
	return state != null and state.contracts_done.has(id)


## Hands a design in. "" on success: the credits and the reputation of the contract are paid and the contract is
## marked done. Else the reason (one line; every failed requirement joined with "; ") and nothing changes.
static func deliver(state: GameState, id: String, clip: VoxelClip) -> String:
	var c := find(id)
	if c.is_empty():
		return "No such contract"
	if state == null:
		return "No game state"
	if is_done(state, id):
		return "Already delivered"
	var fails := check(c, clip, DesignSheet.flies(state, clip))
	if not fails.is_empty():
		return "; ".join(fails)
	state.credits += c["reward_cr"] as int
	state.add_rep(c["faction"] as String, c["reward_rep"] as int)
	state.contracts_done[id] = state.world_time
	return ""


## Unlock rows of the contract's faction that its reputation reward opens, as ["Girder", "Foundry"] display names.
## `before_rep` is the reputation before the payout (pass `state.rep(faction)` before delivering, or after minus the
## reward for a delivered one). The rows are the faction's own rows (`FactionDef.unlocks`): nothing is listed twice.
static func opens(contract: Dictionary, before_rep: int) -> Array[String]:
	var out: Array[String] = []
	var f := Factions.get_def(contract["faction"] as String)
	if f == null:
		return out
	var after := clampi(before_rep + (contract["reward_rep"] as int), GameState.REP_MIN, GameState.REP_MAX)
	for row_v in f.unlocks:
		var row := row_v as Dictionary
		if not _UNLOCK_KINDS.has(row["kind"] as String):
			continue
		var need := row["rep"] as int
		if need > before_rep and need <= after:
			out.append(unlock_name(row))
	return out


## The first unlock row of `faction_id` above the current reputation: {"text": "Boom", "rep": 15, "faction": "Cranefolk"},
## {} when everything is open.
static func next_unlock(state: GameState, faction_id: String) -> Dictionary:
	var f := Factions.get_def(faction_id)
	if f == null or state == null:
		return {}
	var have := state.rep(faction_id)
	var best := {}
	for row_v in f.unlocks:
		var row := row_v as Dictionary
		if not _UNLOCK_KINDS.has(row["kind"] as String):
			continue
		var need := row["rep"] as int
		if need > have and (best.is_empty() or need < (best["rep"] as int)):
			best = {"text": unlock_name(row), "rep": need, "faction": f.display_name}
	return best


## "Girder", "Style Cranefolk", "Paint 5", "Blueprint Crane Spire" of an unlock row.
static func unlock_name(row: Dictionary) -> String:
	var ref := row["ref"] as String
	match row["kind"] as String:
		"block":
			var bid := Blocks.id_by_name(ref)
			return Blocks.NAME[bid].capitalize() if bid >= 0 else ref
		"paint":
			return "Paint %s" % ref
		"kit":
			return "Style %s" % ref.capitalize()
		"blueprint":
			return "Blueprint %s" % Trade.blueprint_title(ref)
	return ref
