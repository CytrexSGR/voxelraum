class_name GameState
extends RefCounted
## Everything that persists, in one place (`main.state`; docs/plan-world-1.md decision 6). Live nodes are
## the truth while running; the save package copies them in and out. W0 owns the fields and the
## reputation and unlock logic; P5 completes `to_dict` / `from_dict`.

const VERSION := 1
## A save with a world in it (docs/plan-server.md, section 5): older builds refuse it instead of dropping `shared`.
const WORLD_VERSION := 2
## `shared.v` of this build.
const SHARED_VERSION := 1
enum Standing { HOSTILE, NEUTRAL, FRIENDLY, ALLIED }
const REP_MIN := -100
const REP_MAX := 100
const HOSTILE_BELOW := -25
const FRIENDLY_FROM := 25
const ALLIED_FROM := 60
const CREATIVE_CREDITS := 1000000
## A raid (`StationRaid`): seconds of world time the faction hunts him, the longer time for a second raid within a day.
const HUNT_S := 7200.0
const HUNT_AGAIN_S := 14400.0
const HUNT_DAY_S := 86400.0
## A raid takes standing down to here at most, and so does whatever he does to them while they hunt him: it stays above
## the hostile line, so a raid alone never brings a siege.
const RAID_REP_FLOOR := -20
const FINE_MIN := 1000
const FINE_SHARE := 1.0 / 3.0
## Rows `trade_log` keeps.
const TRADE_LOG_MAX := 60

var galaxy: Galaxy
var world_time := 0.0
var play_time := 0.0
var current_system := 0
var credits := 0  # per-player
## Creative mode (docs/plan-creative.md): everything unlocked and free, no attacks. Optional in a save.
var creative := false
## faction id -> int (-100..100).
var reputation: Dictionary = {}  # per-player
var visited := PackedInt32Array()  # per-player
## Mission records: {"id", "kind", "giver", "faction", "title", "system", "station", "link", "item", "units",
## "kills", "spec", "score", "progress", "reward_cr", "reward_rep", "event" (sim event id, -1 = none), "until" (world
## time the offer or mission lapses, 0 = never)} (logic: P4; "event" and "until" are written by the F4 mission kinds).
var missions: Array[Dictionary] = []  # per-player
var mission_seq := 0  # per-player
var owned_blueprints := PackedStringArray()  # per-player
## station id -> {"t": float, "stock": {item: float}}
var market: Dictionary = {}
## Trade reputation progress in credits: owner id -> {station id: float} (Trade._settled). Moved out of the market records by E2.
var rep_cr: Dictionary = {}  # per-player
## What the player last saw at a station while the economy runs (EconView, Decision 14): station id -> {"t": world time,
## "rows": [{"item", "buy", "sell", "stock", "target", "state"}], "makes": [item], "needs": [item]}. Optional in a save.
var price_seen: Dictionary = {}  # per-player
## What he paid for the goods he bought and still has: item -> {"units": float, "cr": float}. Optional in a save.
var cost_basis: Dictionary = {}  # per-player
## His trades, newest last, at most `TRADE_LOG_MAX`: {"t", "station", "item", "units" (+ sold, - bought), "credits",
## "profit" (sales only: credits minus what the units cost)}. Optional in a save.
var trade_log: Array[Dictionary] = []  # per-player
## Types he can make in a workshop beyond grey and green (`Items` ids). Optional in a save.
var item_plans := PackedStringArray()  # per-player
## What the long goals count and which are done (`Ambitions`). Optional in a save.
var counters: Dictionary = {}  # per-player
## What happened, newest last: {"t": world time, below 0 = before the records began, "text"} (`Chronicle`). Optional in a save.
var chronicle: Array[Dictionary] = []  # per-player
## What he bought off the shelves this hour (`ItemShop`): station id -> {"hour": int, "sold": {id: int}}. Optional in a save.
var shelf_sold: Dictionary = {}
## His other ships (`Hangar`), the running number of their ids and the ship he flies: {"id", "name", "debt"}. Optional in a save.
var hangar: Array[Dictionary] = []  # per-player
var hangar_seq := 0  # per-player
## His outposts (`Outposts`) and the running number of their ids. Optional in a save.
var outposts: Array[Dictionary] = []  # per-player
var outpost_seq := 0  # per-player
## His great works (`GreatWorks`) and the running number of their ids. Optional in a save.
var works: Array[Dictionary] = []  # per-player
var work_seq := 0  # per-player
## The building sites of the factions and his part in them (`FactionSites`). Optional in a save.
var sites: Dictionary = {}  # per-player
## What he did and knows of signals and relics (`Signals`). Optional in a save.
var finds: Dictionary = {}  # per-player
## Stages and sites finished, for the next `FactionSites.tick`. Never saved.
var site_news: Array[Dictionary] = []  # per-player
var flown: Dictionary = {}  # per-player
## The yard at home (`YardJobs`): {"jobs": [...], "level_goods": {item: units}}. Optional in a save.
var yard: Dictionary = {}
## The name he gave his station, "" = none.
const HOME_NAME_MAX := 40
var home_name := ""
## Hulls bought this epoch (`HullMarket`): station id -> {"epoch": int, "keys": [String]}. Optional in a save.
var hulls_sold: Dictionary = {}
## His captains (`Captains`) and the running number of their ids; names already hired, by outpost: station id -> {"epoch", "keys"}.
## Optional in a save.
var captains: Array[Dictionary] = []  # per-player
var captain_seq := 0  # per-player
var hired: Dictionary = {}
## Reports of the captains that the next `Captains.tick` hands out. Never saved.
var captain_news: Array[Dictionary] = []  # per-player
## The trading houses (`Houses`). Optional in a save.
var houses: Dictionary = {}
## Standing orders, purse, price memory and log of the trade exchange (`Exchange`). Optional in a save.
var exchange: Dictionary = {}
## Factions that hunt him for a raid (`StationRaid`): id -> {"until": t, "count": int, "last": t, "loot_cr": float}; systems he
## raided: system id as text -> t. Optional in a save.
var wanted: Dictionary = {}  # per-player
var raided: Dictionary = {}
## A raid as it stood when the game was saved (`StationRaid.store`), {} without one. Optional in a save.
var raid_now: Dictionary = {}
## What happened to the named pirates (`Warlords`): {"dead": {slot: t}, "seen": {slot: {"system", "t"}}, "paid": {slot: t}}. Who they
## are comes from the seed. Optional in a save.
var warlords: Dictionary = {}
## Runtime cache of `Market.trades` per station id while the economy is on; never saved, rebuilt on demand.
var trades_cache: Dictionary = {}
## station id -> world_time when it is back.
var destroyed_npc: Dictionary = {}
## Loot that drifts in a system, written when the game is saved or the player leaves (`Plunder.keep_crates`): system id as text ->
## [{"pos": [x, y, z], "goods": {item: units}, "until": world time}]. Optional in a save.
var crates: Dictionary = {}
## link id -> true.
var repaired_links: Dictionary = {}
## Build contracts delivered at the home station (`Contracts`): contract id -> world time of the delivery. Optional in a save.
var contracts_done: Dictionary = {}  # per-player
## System the HUD route leads to, -1 = none.
var route_target := -1  # per-player
## The sale he is on the way to: {"item", "sell": station id, "buy": where he still has to get it, "" for none}; {} for
## no run (`Trade.set_run`, `Trade.run_target`). Optional in a save.
var trade_run: Dictionary = {}  # per-player
## SaveGame snapshot of the ship; empty = Blueprints.player().
var ship: Dictionary = {}  # per-player
## Creative: the file in `user://ships/` the flown ship was taken from, "" for none (`ShipPark`). Optional in a save.
var parked_from := ""  # per-player
## Base-shuttle state while the player is out of his ship (`Escape.save_dict`); {} = flying his ship. Optional in a save.
var escape: Dictionary = {}  # per-player
## {"station": snapshot, "raid": {...}, "lost": bool}
var home: Dictionary = {}
## "station" / "ship" -> kit id.
var styles: Dictionary = {}
var scanned: Dictionary = {}  # per-player
var scans_unsold := PackedStringArray()  # per-player
var stolen_total := 0
var jump_cooldown_until := 0.0  # per-player
## First steps done (`Goals`), the HUD's "Next:" line. Optional in a save.
var goal_step := 0  # per-player
## The faction simulation (docs/plan-faction-sim.md decision 9); saved under "sim", optional on load.
var sim: FactionSim = null
## The lasting world (docs/plan-server.md): empty in a campaign, {"v": 1, ...} in a world. Saved only when it holds something.
var shared: Dictionary = {}


## A fresh game: generated galaxy, start credits, start reputation, standing at home.
static func new_game(seed_value: int) -> GameState:
	var s := GameState.new()
	s.galaxy = Galaxy.generate(seed_value, Factions.all())
	s.current_system = s.galaxy.home_id
	s.credits = Economy.START_CREDITS
	for f in Factions.all():
		if not f.hostile:
			s.reputation[f.id] = f.start_reputation
	s.styles = {"station": FactionKits.PLAYER, "ship": FactionKits.PLAYER}
	s.visit(s.current_system)
	s.sim = FactionSim.fresh(s.galaxy, Factions.all())
	return s


## A fresh creative game: `new_game` with money for the trade screens and every faction blueprint in the library.
static func new_creative(seed_value: int) -> GameState:
	var s := new_game(seed_value)
	s.creative = true
	s.credits = CREATIVE_CREDITS
	for f in Factions.all():
		for row in f.unlocks:
			if (row["kind"] as String) == "blueprint":
				s.owned_blueprints.append(Trade.blueprint_key(f.id, row["ref"] as String))
	return s


## What the player really pays for something that costs `credits_due`: nothing in creative mode.
func price(credits_due: int) -> int:
	return 0 if creative else credits_due


static func _hostile(faction_id: String) -> bool:
	var f := Factions.get_def(faction_id)
	return f != null and f.hostile


## Reputation with `faction_id`; hostile factions (pirates) are fixed at -100.
func rep(faction_id: String) -> int:
	if _hostile(faction_id):
		return REP_MIN
	return reputation.get(faction_id, _start_rep(faction_id)) as int


static func _start_rep(faction_id: String) -> int:
	var f := Factions.get_def(faction_id)
	return f.start_reputation if f != null else 0


## Changes reputation, clamped to -100..100; returns the new value. Pirates stay at -100.
func add_rep(faction_id: String, delta: int) -> int:
	if _hostile(faction_id):
		return REP_MIN
	var v := clampi(rep(faction_id) + delta, REP_MIN, REP_MAX)
	if delta < 0 and is_wanted(faction_id):
		v = maxi(v, mini(rep(faction_id), RAID_REP_FLOOR))
	reputation[faction_id] = v
	return v


## Standing a raid costs: `delta` off, but never below `RAID_REP_FLOOR` by it.
func raid_rep(faction_id: String, delta: int) -> int:
	if _hostile(faction_id):
		return REP_MIN
	var had := rep(faction_id)
	var v := maxi(had + delta, mini(had, RAID_REP_FLOOR))
	reputation[faction_id] = v
	return v


# --- wanted (docs/plan-sandbox-7-plunder.md) ------------------------------------------------------

## Seconds `faction_id` still hunts him for a raid, 0 when it does not.
func hunted_s(faction_id: String) -> float:
	var row := wanted.get(faction_id, {}) as Dictionary
	return maxf((row.get("until", 0.0) as float) - world_time, 0.0)


func is_wanted(faction_id: String) -> bool:
	return hunted_s(faction_id) > 0.0


## How long a raid on `faction_id` now would set it after him.
func next_hunt_s(faction_id: String) -> float:
	var row := wanted.get(faction_id, {}) as Dictionary
	if not row.is_empty() and world_time - (row.get("last", 0.0) as float) < HUNT_DAY_S:
		return HUNT_AGAIN_S
	return HUNT_S


## `faction_id` hunts him from now on (a raid). Returns the seconds.
func hunt(faction_id: String) -> float:
	var row := wanted.get(faction_id, {}) as Dictionary
	var again := next_hunt_s(faction_id) == HUNT_AGAIN_S
	var span := HUNT_AGAIN_S if again else HUNT_S
	wanted[faction_id] = {"until": world_time + maxf(span, hunted_s(faction_id)),
		"count": (int(row.get("count", 0) as float) + 1) if again else 1, "last": world_time,
		"loot_cr": (row.get("loot_cr", 0.0) as float) if is_wanted(faction_id) else 0.0}
	return hunted_s(faction_id)


## Worth of what a raid took from `faction_id`, on top of what it already hunts him for.
func add_raid_loot(faction_id: String, credits_worth: float) -> void:
	var row := wanted.get(faction_id, {}) as Dictionary
	if not row.is_empty():
		row["loot_cr"] = (row.get("loot_cr", 0.0) as float) + credits_worth


## What clears his name with `faction_id`: a third of the loot's worth, `FINE_MIN` at least, in hundreds.
func fine_of(faction_id: String) -> int:
	var row := wanted.get(faction_id, {}) as Dictionary
	return maxi(FINE_MIN, roundi((row.get("loot_cr", 0.0) as float) * FINE_SHARE / 100.0) * 100)


## Pays the fine; "" or the reason it did not. The count of the day stays.
func pay_fine(faction_id: String) -> String:
	if not is_wanted(faction_id):
		return "They do not hunt you."
	var due := price(fine_of(faction_id))
	if due > credits:
		return "Not enough credits (%d Cr)" % due
	credits -= due
	var row := wanted[faction_id] as Dictionary
	row["until"] = 0.0
	row["loot_cr"] = 0.0
	return ""


## A faction that hunts him for a raid is hostile as long as it does; its reputation stays what it is.
func standing(faction_id: String) -> int:
	if is_wanted(faction_id):
		return Standing.HOSTILE
	var r := rep(faction_id)
	if r < HOSTILE_BELOW:
		return Standing.HOSTILE
	if r >= ALLIED_FROM:
		return Standing.ALLIED
	if r >= FRIENDLY_FROM:
		return Standing.FRIENDLY
	return Standing.NEUTRAL


## True when `row` (an unlock row of `faction_id`) is reached. "later" rows never are.
func unlocked(faction_id: String, row: Dictionary) -> bool:
	if (row.get("kind", "") as String) == "later":
		return false
	if creative:
		return true
	return rep(faction_id) >= (row.get("rep", 0) as int)


## Kit ids the player may switch to: his own plus every unlocked kit row.
func unlocked_kits() -> PackedInt32Array:
	var out := PackedInt32Array([FactionKits.PLAYER])
	for f in Factions.all():
		for row in f.unlocks:
			if (row["kind"] as String) == "kit" and unlocked(f.id, row):
				var id := FactionKits.id_by_name(row["ref"] as String)
				if id >= 0 and not out.has(id):
					out.append(id)
	return out


## True unless a faction row locks the block and none of them is reached yet.
func unlocked_block(block_id: int) -> bool:
	var locked := false
	for f in Factions.all():
		for row in f.unlocks:
			if (row["kind"] as String) == "block" and Blocks.id_by_name(row["ref"] as String) == block_id:
				if unlocked(f.id, row):
					return true
				locked = true
	return not locked


## True unless a faction row locks paint `index` and none of them is reached yet.
func unlocked_paint(index: int) -> bool:
	var locked := false
	for f in Factions.all():
		for row in f.unlocks:
			if (row["kind"] as String) == "paint" and int(row["ref"] as String) == index:
				if unlocked(f.id, row):
					return true
				locked = true
	return not locked


## Why `ref` of `kind` is locked: "" when it is free, else "Cranefolk 25" (faction and reputation needed).
func unlock_reason(kind: String, ref: String) -> String:
	var reason := ""
	for f in Factions.all():
		for row in f.unlocks:
			if (row["kind"] as String) != kind or (row["ref"] as String) != ref:
				continue
			if unlocked(f.id, row):
				return ""
			if (row["kind"] as String) == "later":
				reason = "Coming later"
			elif reason == "":
				reason = "%s %d" % [f.display_name, row["rep"] as int]
	return reason


## What the player reads for his station: its name, or `unnamed` while it has none.
func home_title(unnamed := "Home station") -> String:
	return home_name if home_name != "" else unnamed


## Why block `id` is locked ("Cranefolk 25"), "" when it is free.
func block_lock(id: int) -> String:
	if unlocked_block(id):
		return ""
	for f in Factions.all():
		for row in f.unlocks:
			if (row["kind"] as String) == "block" and Blocks.id_by_name(row["ref"] as String) == id:
				return unlock_reason("block", row["ref"] as String)
	return ""


func visit(system_id: int) -> void:
	if not visited.has(system_id):
		visited.append(system_id)


# --- save format ---------------------------------------------------------------------------------
# JSON has no int keys and parses every number as a float: block-id keys of mission specs go out as strings,
# and from_dict turns them (and integral mission numbers) back. 64-bit seeds are strings inside the galaxy.

const _MISSION_INTS: Array[String] = ["id", "system", "link", "kills", "score", "reward_cr", "reward_rep", "event"]
const _MISSION_FLOATS: Array[String] = ["units", "progress", "until"]


static func _mission_out(m: Dictionary) -> Dictionary:
	var out := m.duplicate(true)
	var spec: Variant = out.get("spec")
	if spec is Dictionary and (spec as Dictionary).has("modules"):
		var mods := {}
		var src := (spec as Dictionary)["modules"] as Dictionary
		for k: Variant in src:
			mods[str(k)] = src[k]
		(spec as Dictionary)["modules"] = mods
	return out


static func _mission_in(m: Dictionary) -> Dictionary:
	var out := {}
	for k: Variant in m:
		var v: Variant = m[k]
		var key := str(k)
		if key in _MISSION_INTS:
			@warning_ignore("unsafe_call_argument")
			out[key] = int(v)
		elif key in _MISSION_FLOATS:
			@warning_ignore("unsafe_call_argument")
			out[key] = float(v)
		elif key == "spec" and v is Dictionary:
			var spec := (v as Dictionary).duplicate(true)
			if spec.has("min_cells"):
				@warning_ignore("unsafe_call_argument")
				spec["min_cells"] = int(spec["min_cells"])
			if spec.get("modules") is Dictionary:
				var mods := {}
				for mk: Variant in spec["modules"] as Dictionary:
					@warning_ignore("unsafe_call_argument")
					mods[int(str(mk))] = float((spec["modules"] as Dictionary)[mk])
				spec["modules"] = mods
			out[key] = spec
		elif v is float and is_equal_approx(v as float, roundf(v as float)) and absf(v as float) < 9.0e15:
			@warning_ignore("unsafe_call_argument")
			out[key] = int(v)
		else:
			out[key] = v
	return out


## One-time migration (E2): an old save kept the trade-reputation accumulator in `market[station]["rep_cr"]`. It is
## added to the local player's `rep_cr` and erased from the record, so a second call changes nothing.
func migrate_rep_cr() -> void:
	var mine := rep_cr.get("local", {}) as Dictionary
	for k: Variant in market.keys():
		var rec: Variant = market[k]
		if not (rec is Dictionary) or not (rec as Dictionary).has("rep_cr"):
			continue
		var id := str(k)
		mine[id] = (mine.get(id, 0.0) as float) + ((rec as Dictionary)["rep_cr"] as float)
		(rec as Dictionary).erase("rep_cr")
		rep_cr["local"] = mine


func to_dict() -> Dictionary:
	var vis: Array = []
	for v in visited:
		vis.append(v)
	var ms: Array = []
	for m in missions:
		ms.append(_mission_out(m))
	var d := {"version": VERSION, "galaxy": galaxy.to_dict(), "world_time": world_time, "play_time": play_time,
		"current_system": current_system, "credits": credits, "reputation": reputation.duplicate(),
		"visited": vis, "missions": ms, "mission_seq": mission_seq,
		"owned_blueprints": Array(owned_blueprints), "market": market.duplicate(true),
		"destroyed_npc": destroyed_npc.duplicate(), "repaired_links": _links_out(),
		"route_target": route_target, "ship": ship.duplicate(true), "home": home.duplicate(true),
		"styles": styles.duplicate(), "scanned": scanned.duplicate(), "scans_unsold": Array(scans_unsold),
		"stolen_total": stolen_total, "jump_cooldown_until": jump_cooldown_until,
		"sim": sim.to_dict() if sim != null else {}, "escape": escape.duplicate(true), "rep_cr": rep_cr.duplicate(true),
		"price_seen": price_seen.duplicate(true), "contracts_done": contracts_done.duplicate(), "creative": creative,
		"parked_from": parked_from, "goal_step": goal_step, "cost_basis": cost_basis.duplicate(true),
		"trade_log": trade_log.duplicate(true)}
	if not item_plans.is_empty():
		d["item_plans"] = Array(item_plans)
	if not shelf_sold.is_empty():
		d["shelf_sold"] = shelf_sold.duplicate(true)
	if not counters.is_empty():
		d["counters"] = counters.duplicate(true)
	if not chronicle.is_empty():
		d["chronicle"] = chronicle.duplicate(true)
	if not hangar.is_empty():
		d["hangar"] = hangar.duplicate(true)
	if home_name != "":
		d["home_name"] = home_name
	if not trade_run.is_empty():
		d["trade_run"] = trade_run.duplicate()
	if hangar_seq > 0:
		d["hangar_seq"] = hangar_seq
	if not outposts.is_empty():
		d["outposts"] = outposts.duplicate(true)
	if outpost_seq > 0:
		d["outpost_seq"] = outpost_seq
	if not works.is_empty():
		d["works"] = works.duplicate(true)
	if work_seq > 0:
		d["work_seq"] = work_seq
	if not sites.is_empty():
		d["sites"] = sites.duplicate(true)
	if not captains.is_empty():
		d["captains"] = captains.duplicate(true)
	if captain_seq > 0:
		d["captain_seq"] = captain_seq
	for key: Array in [["flown", flown], ["yard", yard], ["hulls_sold", hulls_sold], ["hired", hired], ["houses", houses],
			["exchange", exchange], ["wanted", wanted], ["raided", raided], ["raid_now", raid_now], ["warlords", warlords],
			["finds", finds]]:
		if not (key[1] as Dictionary).is_empty():
			d[key[0]] = (key[1] as Dictionary).duplicate(true)
	if not crates.is_empty():
		d["crates"] = crates.duplicate(true)
	# A campaign save carries neither the key nor the new version: its format stays as it was.
	if not shared.is_empty():
		d["version"] = WORLD_VERSION
		d["shared"] = shared.duplicate(true)
	return d


func _links_out() -> Dictionary:
	var out := {}
	for k: Variant in repaired_links:
		out[str(k)] = repaired_links[k]
	return out


## Field names and the JSON types `from_dict` expects ("number", "string", "array", "dict").
const _SHAPE := {"galaxy": "dict", "world_time": "number", "play_time": "number", "current_system": "number",
	"credits": "number", "reputation": "dict", "visited": "array", "missions": "array", "mission_seq": "number",
	"owned_blueprints": "array", "market": "dict", "destroyed_npc": "dict", "repaired_links": "dict",
	"route_target": "number", "ship": "dict", "home": "dict", "styles": "dict", "scanned": "dict",
	"scans_unsold": "array", "stolen_total": "number", "jump_cooldown_until": "number"}


## "" when `d` has the shape `from_dict` needs, else what is wrong (SaveGame.read uses it before it builds anything).
static func check_shape(d: Dictionary) -> String:
	if not (d.get("version") is float or d.get("version") is int):
		return "save file has no version"
	var world: Variant = d.get("shared")
	if d.has("shared") and not (world is Dictionary):
		return "field 'shared' has the wrong type"
	var has_world := world is Dictionary and (world as Dictionary).has("v")
	# Version 2 is the world's: without one in the file it is from a newer game, as for every build before this.
	var newest := WORLD_VERSION if has_world else VERSION
	@warning_ignore("unsafe_call_argument")
	if int(d["version"]) > newest:
		return "save file version %s is newer than this game (%d)" % [str(d["version"]), newest]
	if has_world:
		var v: Variant = (world as Dictionary)["v"]
		if not (v is float or v is int):
			return "field 'shared' has the wrong type"
		@warning_ignore("unsafe_call_argument")
		if int(v) > SHARED_VERSION:
			# Same beginning as above: `SaveGame.read` then keeps off the older .bak.
			return "save file version of the world (%s) is newer than this game (%d)" % [str(v), SHARED_VERSION]
	for k: String in _SHAPE:
		if not d.has(k):
			return "missing field '%s'" % k
		var v: Variant = d[k]
		var ok := false
		match _SHAPE[k] as String:
			"number":
				ok = v is float or v is int
			"string":
				ok = v is String
			"array":
				ok = v is Array
			"dict":
				ok = v is Dictionary
		if not ok:
			return "field '%s' has the wrong type" % k
	var g := d["galaxy"] as Dictionary
	if not (g.get("systems") is Array) or not (g.get("links") is Array) or (g["systems"] as Array).is_empty():
		return "galaxy table is damaged"
	@warning_ignore("unsafe_call_argument")
	if int(g.get("version", -1)) != Galaxy.VERSION:
		return "galaxy version %s is not supported" % str(g.get("version"))
	for sd: Variant in g["systems"] as Array:
		if not (sd is Dictionary) or not (sd as Dictionary).has("id") or not (sd as Dictionary).has("seed"):
			return "galaxy system row is damaged"
	for ld: Variant in g["links"] as Array:
		if not (ld is Dictionary) or not (ld as Dictionary).has("a") or not (ld as Dictionary).has("b") \
				or not (ld as Dictionary).has("id") or not (ld as Dictionary).has("state"):
			return "galaxy lane row is damaged"
	var n := (g["systems"] as Array).size()
	@warning_ignore("unsafe_call_argument")
	var cur := int(d["current_system"])
	if cur < 0 or cur >= n:
		return "current system is out of range"
	for m: Variant in d["missions"] as Array:
		if not (m is Dictionary):
			return "mission row is damaged"
	# "sim" is optional (a save from before the faction simulation has none) but must be a dictionary.
	if d.has("sim") and not (d["sim"] is Dictionary):
		return "field 'sim' has the wrong type"
	return ""


## JSON reads every number back as a float.
static func _round_keys(d: Dictionary, keys: Array[String]) -> void:
	for key in keys:
		if d.has(key):
			d[key] = roundi(d[key] as float)


static func from_dict(d: Dictionary) -> GameState:
	var s := GameState.new()
	s.galaxy = Galaxy.from_dict(d.get("galaxy", {}) as Dictionary)
	@warning_ignore("unsafe_call_argument")
	s.world_time = float(d.get("world_time", 0.0))
	@warning_ignore("unsafe_call_argument")
	s.play_time = float(d.get("play_time", 0.0))
	@warning_ignore("unsafe_call_argument")
	s.current_system = int(d.get("current_system", 0))
	@warning_ignore("unsafe_call_argument")
	s.credits = int(d.get("credits", 0))
	s.creative = d.get("creative", false) == true
	var rep_d := d.get("reputation", {}) as Dictionary
	for k: Variant in rep_d:
		@warning_ignore("unsafe_call_argument")
		s.reputation[str(k)] = int(rep_d[k])
	for v: Variant in d.get("visited", []) as Array:
		@warning_ignore("unsafe_call_argument")
		s.visited.append(int(v))
	for m: Variant in d.get("missions", []) as Array:
		s.missions.append(_mission_in(m as Dictionary))
	@warning_ignore("unsafe_call_argument")
	s.mission_seq = int(d.get("mission_seq", 0))
	for b: Variant in d.get("owned_blueprints", []) as Array:
		s.owned_blueprints.append(str(b))
	s.market = (d.get("market", {}) as Dictionary).duplicate(true)
	s.destroyed_npc = (d.get("destroyed_npc", {}) as Dictionary).duplicate()
	for k: Variant in (d.get("repaired_links", {}) as Dictionary):
		s.repaired_links[int(str(k))] = true
	@warning_ignore("unsafe_call_argument")
	s.route_target = int(d.get("route_target", -1))
	var run: Variant = d.get("trade_run")
	if run is Dictionary and (run as Dictionary).has("item"):
		var r := run as Dictionary
		s.trade_run = {"item": str(r["item"]), "sell": str(r.get("sell", "")), "buy": str(r.get("buy", ""))}
	s.ship = (d.get("ship", {}) as Dictionary).duplicate(true)
	s.parked_from = str(d.get("parked_from", ""))
	s.goal_step = int(d.get("goal_step", 0) as float)
	s.home = (d.get("home", {}) as Dictionary).duplicate(true)
	s.escape = (d.get("escape", {}) as Dictionary).duplicate(true)
	s.rep_cr = (d.get("rep_cr", {}) as Dictionary).duplicate(true)
	s.migrate_rep_cr()
	s.price_seen = (d.get("price_seen", {}) as Dictionary).duplicate(true)
	var basis := d.get("cost_basis", {}) as Dictionary
	for k: Variant in basis:
		var b := basis[k] as Dictionary
		s.cost_basis[str(k)] = {"units": b.get("units", 0.0) as float, "cr": b.get("cr", 0.0) as float}
	for v: Variant in d.get("trade_log", []) as Array:
		var row := (v as Dictionary).duplicate()
		# JSON reads every number back as a float.
		for key: String in ["credits", "profit"]:
			if row.has(key):
				row[key] = roundi(row[key] as float)
		s.trade_log.append(row)
	for id: Variant in d.get("item_plans", []) as Array:
		# A relic's part is no thing to have a plan of.
		if Items.available(str(id), "", 0, "craft") and not s.item_plans.has(str(id)):
			s.item_plans.append(str(id))
	s.shelf_sold = (d.get("shelf_sold", {}) as Dictionary).duplicate(true)
	s.counters = (d.get("counters", {}) as Dictionary).duplicate(true)
	for key: String in ["begun", "trade_cr", "nests", "large_nests", "designs", "ring", "rank", "yard"]:
		if s.counters.has(key):
			s.counters[key] = int(s.counters[key] as float)
	for row: Variant in d.get("chronicle", []) as Array:
		if row is Dictionary:
			var r := row as Dictionary
			s.chronicle.append({"t": float(r.get("t", -1.0) as float), "text": str(r.get("text", ""))})
	for v: Variant in d.get("hangar", []) as Array:
		if v is Dictionary:
			var ship := (v as Dictionary).duplicate(true)
			_round_keys(ship, ["id", "system", "style", "fee"])
			_round_keys(ship.get("sheet", {}) as Dictionary, ["blocks", "blocks_full", "weapons", "value_cr"])
			s.hangar.append(ship)
	s.hangar_seq = int(d.get("hangar_seq", 0) as float)
	for v: Variant in d.get("outposts", []) as Array:
		if v is Dictionary:
			var post := (v as Dictionary).duplicate(true)
			_round_keys(post, ["system"])
			s.outposts.append(post)
	s.outpost_seq = int(d.get("outpost_seq", 0) as float)
	for v: Variant in d.get("works", []) as Array:
		if v is Dictionary:
			var work := (v as Dictionary).duplicate(true)
			_round_keys(work, ["system", "stage", "weld", "t", "done"])
			s.works.append(work)
	s.work_seq = int(d.get("work_seq", 0) as float)
	s.sites = FactionSites.loaded(d.get("sites"))
	s.finds = Signals.loaded(d.get("finds"))
	s.flown = (d.get("flown", {}) as Dictionary).duplicate(true)
	_round_keys(s.flown, ["id"])
	s.home_name = str(d.get("home_name", "")).strip_edges().left(HOME_NAME_MAX)
	s.yard = (d.get("yard", {}) as Dictionary).duplicate(true)
	s.hulls_sold = (d.get("hulls_sold", {}) as Dictionary).duplicate(true)
	for v: Variant in d.get("captains", []) as Array:
		if v is Dictionary:
			s.captains.append(Captains.from_save(v as Dictionary))
	s.captain_seq = int(d.get("captain_seq", 0) as float)
	s.hired = (d.get("hired", {}) as Dictionary).duplicate(true)
	s.houses = (d.get("houses", {}) as Dictionary).duplicate(true)
	s.exchange = Exchange.loaded(d.get("exchange"))
	s.wanted = (d.get("wanted", {}) as Dictionary).duplicate(true)
	s.raided = (d.get("raided", {}) as Dictionary).duplicate(true)
	s.raid_now = (d.get("raid_now", {}) as Dictionary).duplicate(true)
	s.warlords = (d.get("warlords", {}) as Dictionary).duplicate(true)
	s.crates = (d.get("crates", {}) as Dictionary).duplicate(true)
	var cd := d.get("contracts_done", {}) as Dictionary
	for k: Variant in cd:
		@warning_ignore("unsafe_call_argument")
		s.contracts_done[str(k)] = float(cd[k])
	s.shared = (d.get("shared", {}) as Dictionary).duplicate(true)
	if s.shared.has("v"):
		@warning_ignore("unsafe_call_argument")
		s.shared["v"] = int(s.shared["v"])
	s.styles = (d.get("styles", {}) as Dictionary).duplicate()
	for k: Variant in s.styles:
		@warning_ignore("unsafe_call_argument")
		s.styles[k] = int(s.styles[k])
	s.scanned = (d.get("scanned", {}) as Dictionary).duplicate()
	for b: Variant in d.get("scans_unsold", []) as Array:
		s.scans_unsold.append(str(b))
	@warning_ignore("unsafe_call_argument")
	s.stolen_total = int(d.get("stolen_total", 0))
	@warning_ignore("unsafe_call_argument")
	s.jump_cooldown_until = float(d.get("jump_cooldown_until", 0.0))
	# A save without simulation state (or with an empty one) starts a fresh simulation at the saved world time.
	var sd: Variant = d.get("sim")
	if sd is Dictionary and not (sd as Dictionary).is_empty():
		s.sim = FactionSim.from_dict(sd as Dictionary)
		s.sim.bind(s.galaxy)
	else:
		s.sim = FactionSim.fresh(s.galaxy, Factions.all())
		s.sim.t = s.world_time
	return s
