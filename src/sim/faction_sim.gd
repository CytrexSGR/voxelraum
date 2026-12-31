class_name FactionSim
extends RefCounted
## The faction simulation's state and queries (docs/plan-faction-sim.md, Data model): pure data, no nodes, saved under
## "sim" in the save. S0 completes fields, `fresh`, queries and save; the logic bodies below are stubs that F1 fills.
## Determinism: every draw comes from `Galaxy.make_rng(Galaxy.mix(Galaxy.mix(seed, tick_no), salt))`, never `randomize()`.

const VERSION := 1
const LOG_MAX := 64
## Start credits of a fresh faction, as a share of `Tuning.res_cap` (ANGENOMMEN in S0, F1 and F7 tune).
const START_RESOURCES_SHARE := 0.25
## Bound of `Tuning.v2_start_share` with `faction_balance_v2` on, enforced in `fresh` (the editor range alone is not a bound at runtime).
const V2_START_SHARE_MIN := 0.05
const V2_START_SHARE_MAX := 0.5
## Contact search stops at this many hops (`contacts` only keeps pairs within `Tuning.contact_hops`).
const CONTACT_SCAN_HOPS := 9
enum Rel { PEACE, WAR, TRUCE }

## Not saved; `bind` sets it.
var galaxy: Galaxy
var seed := 0
## World time of the last tick.
var t := 0.0
var tick_no := 0
## Id -> FactionState.
var factions: Dictionary = {}
## One per galaxy system, index = system id.
var records: Array[SystemRecord] = []
## "a|b" (a < b) -> {"value": float, "state": Rel, "since": float, "power0": {a: float, b: float}}.
var relations: Dictionary = {}
## Not DONE, sorted by id.
var events: Array[SimEvent] = []
## Last LOG_MAX finished events as summaries (UI).
var log: Array[Dictionary] = []
var event_seq := 0
## Bench only (home_external false): world time of the next modelled home raid.
var home_next := 0.0
## Bench: next wave index; game: mirrors `RaidDirector.raid_index` via `note_home_raid`.
var home_raid_index := 0
## "a|b" -> {"hops": int, "lanes": int}; not saved, rebuilt by `bind` and on flips.
var contacts: Dictionary = {}
## Counters for the bench (F6). F1 keeps its own timers under "timers" (nest, pair and build clocks, nests that are
## down, last sieges), so they are saved and restored with everything else.
var stats: Dictionary = {}
## Not saved, not hashed: counters of `_build` per faction (S5). Empty after `from_dict`; a measuring tool reads it.
var build_diag: Dictionary = {}

# --- caches and scratch (not saved, rebuilt lazily by `_ensure`) ---
var _cache_ok := false
var _adj: Array[PackedInt32Array] = []
var _owned: Dictionary = {}
var _nests: Array[int] = []
var _fids: Array[String] = []
var _gallery_n := 0
var _rel_start: Dictionary = {}
var _sys_cache: Dictionary = {}
var _garrison_dirty := true
var _buf: Array[Dictionary] = []
## The economy (docs/plan-economy.md, Decision 3): world state saved under "econ", stepped by `econ_tick`, never part
## of `fingerprint()`. Built by `fresh` and `bind`; null on a sim that was only `from_dict`ed.
var econ: EconSim
## A model as head of each faction (docs/plan-heads.md). Null while off: every hook is `if heads != null`.
var heads: FactionHeads = null
## The saved "heads" block of a loaded sim, kept and written back while the heads are off.
var _heads_raw: Dictionary = {}
## The saved "econ" dict of a loaded sim, kept until `bind` builds the economy from it (migration path 2).
var _econ_raw: Dictionary = {}


## A new simulation: one FactionState per faction from `start_fleet`, a record per system, relations per decision 1,
## contacts per decision 1a, `home_next` = `raid_first_time + raid_warn_time`.
static func fresh(g: Galaxy, defs: Array[FactionDef]) -> FactionSim:
	var s := FactionSim.new()
	var tu := Tuning.g()
	s.galaxy = g
	s.seed = Galaxy.mix(g.seed, 0xFAC7)
	for d in defs:
		var st := FactionState.new()
		st.id = d.id
		var cls: Array = d.start_fleet.keys()
		cls.sort()
		for c: Variant in cls:
			st.fleet[str(c)] = d.start_fleet[c] as float
		st.resources = tu.res_cap * (clampf(tu.v2_start_share, V2_START_SHARE_MIN, V2_START_SHARE_MAX) if tu.faction_balance_v2 else START_RESOURCES_SHARE)
		st.start_power = st.power()
		for si in g.systems:
			if si.faction == d.id:
				st.start_systems += 1
		s.factions[d.id] = st
	for sys in g.systems:
		var r := SystemRecord.new()
		r.id = sys.id
		s.records.append(r)
	var ids: Array[String] = []
	for d in defs:
		ids.append(d.id)
	ids.sort()
	for i in ids.size():
		for j in range(i + 1, ids.size()):
			var a := ids[i]
			var b := ids[j]
			var da := _def_in(defs, a)
			var db := _def_in(defs, b)
			var raider := da.sim_role == "raider" or db.sim_role == "raider" or da.hostile or db.hostile
			var v := -100.0
			if not raider:
				v = clampf(0.5 * (float(da.relations.get(b, 0) as int) + float(db.relations.get(a, 0) as int)), -100.0, 100.0)
			s.relations[pair_key(a, b)] = {"value": v, "state": Rel.WAR if raider else Rel.PEACE, "since": 0.0,
				"power0": {a: (s.factions[a] as FactionState).power(), b: (s.factions[b] as FactionState).power()}}
	s.home_next = tu.raid_first_time + tu.raid_warn_time
	s.rebuild_contacts()
	s._ensure()   # the adjacency and owner caches are built here, not inside the first tick
	for sid in g.systems.size():   # the per-system defence kits (a pure cache) too: otherwise tick 1 pays ~6 ms for them
		s._base_defence(sid)
	s._bind_econ()   # migration path 1: the balance pass runs here, once, with the initial owners
	return s


static func _def_in(defs: Array[FactionDef], id: String) -> FactionDef:
	for d in defs:
		if d.id == id:
			return d
	return null


## "a|b" with a < b.
static func pair_key(a: String, b: String) -> String:
	return "%s|%s" % [a, b] if a < b else "%s|%s" % [b, a]


## Attaches the galaxy table (not saved), completes missing records and rebuilds the contact cache.
func bind(g: Galaxy) -> void:
	galaxy = g
	while records.size() < g.systems.size():
		var r := SystemRecord.new()
		r.id = records.size()
		records.append(r)
	rebuild_contacts()
	_refresh_wars()
	_bind_econ()


## Builds `econ` (docs/plan-economy.md, Decision 10): from the saved dict with its frozen `f` (path 2), or fresh with the
## loaded owners when the save has none (path 3; path 1 is `fresh`). Does nothing when `econ` already exists.
func _bind_econ() -> void:
	if econ != null or galaxy == null:
		return
	var owners := {}
	for info in galaxy.systems:
		owners[info.id] = info.faction
	if _econ_raw.is_empty():
		econ = EconSim.fresh(galaxy, owners, t)
	else:
		econ = EconSim.from_dict(_econ_raw, galaxy, owners, t)
	_econ_raw = {}


## One econ tick, half a sim tick after the sim tick (`WorldDirector`, `SimBench.advance`). `{}` and no change at all
## while `econ_enabled` is off; otherwise the frozen step result of `EconSim.step`.
func econ_tick(ctx: Dictionary) -> Dictionary:
	if not Tuning.g().econ_enabled or econ == null:
		return {}
	econ.rebase(ctx.get("now", econ.t) as float)   # S12: switched on after idle time, or loaded from a save written with it off
	return econ.step(self, ctx)


## Switches the faction heads on (once); a saved "heads" block is taken up again.
func enable_heads() -> void:
	if heads != null:
		return
	heads = FactionHeads.create(self) if _heads_raw.is_empty() else FactionHeads.from_dict(_heads_raw, self)
	_heads_raw = {}


# --- contacts (decision 1a) --------------------------------------------------------------------

## Minimum lane hops between any system of `a` and any of `b` through every lane (third factions' systems and nests
## are passable, as in the plan's measured table; lane locks ignored), and the number of lanes with one end in each. {"hops": 99,
## "lanes": 0} when they never meet within `CONTACT_SCAN_HOPS`.
func contact_between(a: String, b: String) -> Dictionary:
	var lanes := 0
	for l in galaxy.links:
		var oa := galaxy.systems[l["a"] as int].faction
		var ob := galaxy.systems[l["b"] as int].faction
		if (oa == a and ob == b) or (oa == b and ob == a):
			lanes += 1
	var n := galaxy.systems.size()
	var dist := PackedInt32Array()
	dist.resize(n)
	dist.fill(-1)
	var queue: Array[int] = []
	for s in galaxy.systems:
		if s.faction == a:
			dist[s.id] = 0
			queue.append(s.id)
	var best := 99
	var head := 0
	while head < queue.size():
		var u := queue[head]
		head += 1
		if dist[u] >= CONTACT_SCAN_HOPS or dist[u] + 1 >= best:
			continue
		for l in galaxy.links_of(u):
			var v := galaxy.other_end(l, u)
			var ov := galaxy.systems[v].faction
			if ov == b:
				best = mini(best, dist[u] + 1)
			elif dist[v] < 0:
				dist[v] = dist[u] + 1
				queue.append(v)
	return {"hops": best, "lanes": lanes}


## Recomputes `contacts` for every pair of territorial factions (after a flip or an expansion).
func rebuild_contacts() -> void:
	contacts.clear()
	_cache_ok = false
	if galaxy == null:
		return
	var ids: Array[String] = []
	for k: Variant in factions:
		var d := Factions.get_def(str(k))
		if d != null and d.sim_role == "territorial":
			ids.append(str(k))
	ids.sort()
	var cap := Tuning.g().contact_hops
	for i in ids.size():
		for j in range(i + 1, ids.size()):
			var c := contact_between(ids[i], ids[j])
			if (c["hops"] as int) <= cap:
				contacts[pair_key(ids[i], ids[j])] = c


# --- queries (S0 complete) ---------------------------------------------------------------------

## Current owner of a system ("" independent, "pirates" a nest).
func owner(system_id: int) -> String:
	var s := galaxy.get_system(system_id)
	return s.faction if s != null else ""


func record(system_id: int) -> SystemRecord:
	if system_id < 0 or system_id >= records.size():
		return null
	return records[system_id]


func faction_state(id: String) -> FactionState:
	return factions.get(id) as FactionState


## Relation value of a pair, rounded. A faction with itself is 100, an unknown pair 0.
func relation(a: String, b: String) -> int:
	if a == b:
		return 100
	var r: Variant = relations.get(pair_key(a, b))
	return roundi((r as Dictionary)["value"] as float) if r is Dictionary else 0


func rel_state(a: String, b: String) -> int:
	var r: Variant = relations.get(pair_key(a, b))
	return int((r as Dictionary)["state"] as float) if r is Dictionary else Rel.PEACE


func at_war(a: String, b: String) -> bool:
	return a != b and rel_state(a, b) == Rel.WAR


## The wars between builder factions, {"a", "b", "since"}, sorted by pair. Pirates are at war with everyone by rule
## (`at_war` says so) but are not a front: they are not listed here.
func wars() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var keys: Array = relations.keys()
	keys.sort()
	for k: Variant in keys:
		var r := relations[k] as Dictionary
		if int(r["state"] as float) != Rel.WAR:
			continue
		var ab := str(k).split("|")
		if _is_raider(ab[0]) or _is_raider(ab[1]):
			continue
		out.append({"a": ab[0], "b": ab[1], "since": r["since"] as float})
	return out


static func _is_raider(faction_id: String) -> bool:
	var d := Factions.get_def(faction_id)
	return d != null and (d.sim_role == "raider" or d.hostile)


## The event with `id`; null when unknown or done.
func event(id: int) -> SimEvent:
	for e in events:
		if e.id == id:
			return e if e.phase != SimEvent.Phase.DONE else null
	return null


## Planned, warned, active or live events targeting the system.
func events_at(system_id: int) -> Array[SimEvent]:
	var out: Array[SimEvent] = []
	for e in events:
		if e.target == system_id and e.phase != SimEvent.Phase.DONE:
			out.append(e)
	return out


## The ACTIVE or LIVE event at the system, else null.
func active_in(system_id: int) -> SimEvent:
	for e in events:
		if e.target == system_id and (e.phase == SimEvent.Phase.ACTIVE or e.phase == SimEvent.Phase.LIVE):
			return e
	return null


## Owned by a faction or the pirates, with a lane to a system of another faction (independents are nobody's).
func is_border(system_id: int) -> bool:
	var own := owner(system_id)
	if own == "":
		return false
	for l in galaxy.links_of(system_id):
		var o := owner(galaxy.other_end(l, system_id))
		if o != "" and o != own:
			return true
	return false


## Link ids whose two ends belong to builder factions at war.
func front_links() -> PackedInt32Array:
	var out := PackedInt32Array()
	for l in galaxy.links:
		var a := owner(l["a"] as int)
		var b := owner(l["b"] as int)
		if a != "" and b != "" and a != b and not _is_raider(a) and not _is_raider(b) and at_war(a, b):
			out.append(l["id"] as int)
	return out


## The owner's garrison at the system as ships: class -> int count (power from `FactionState.garrison`, picked from
## the classes still in its pool).
func garrison_force(system_id: int) -> Dictionary:
	var own := owner(system_id)
	var st := faction_state(own)
	if st == null:
		return {}
	var p := st.garrison.get(system_id, 0.0) as float
	if p <= 0.0:
		return {}
	var pool := PackedStringArray()
	var cls: Array = st.fleet.keys()
	cls.sort()
	for c: Variant in cls:
		if (st.fleet[c] as float) >= 1.0:
			pool.append(str(c))
	return ClassPower.pick_force(own, p, pool, Galaxy.mix(seed, system_id))


# --- save ----------------------------------------------------------------------------------------

func to_dict() -> Dictionary:
	return _to_dict(true)


func _to_dict(with_econ: bool) -> Dictionary:
	var fs := {}
	var fk: Array = factions.keys()
	fk.sort()
	for k: Variant in fk:
		fs[str(k)] = (factions[k] as FactionState).to_dict()
	var rs: Array = []
	for r in records:
		rs.append(r.to_dict())
	var rel := {}
	var rk: Array = relations.keys()
	rk.sort()
	for k: Variant in rk:
		var r := relations[k] as Dictionary
		var p0 := {}
		var pk: Array = (r["power0"] as Dictionary).keys()
		pk.sort()
		for q: Variant in pk:
			p0[str(q)] = (r["power0"] as Dictionary)[q] as float
		rel[str(k)] = {"value": r["value"] as float, "state": int(r["state"] as float), "since": r["since"] as float, "power0": p0}
	var ev: Array = []
	var sorted_events := events.duplicate()
	sorted_events.sort_custom(func(x: SimEvent, y: SimEvent) -> bool: return x.id < y.id)
	for e: SimEvent in sorted_events:
		ev.append(e.to_dict())
	# The income and garrison caches refresh only hourly or when something changed; a restored sim must carry the same
	# (possibly stale) values, or loading would change the game.
	var inc := {}
	var ik: Array = _income_h.keys()
	ik.sort()
	for k: Variant in ik:
		inc[str(k)] = _income_h[k] as float
	var out := {"version": VERSION, "seed": str(seed), "t": t, "tick_no": tick_no, "factions": fs, "records": rs,
		"relations": rel, "events": ev, "log": log.duplicate(true), "event_seq": event_seq, "home_next": home_next,
		"home_raid_index": home_raid_index, "stats": stats.duplicate(true),
		"caches": {"income": inc, "garrison_dirty": _garrison_dirty}}
	if heads != null:
		out["heads"] = heads.to_dict()
	elif not _heads_raw.is_empty():
		out["heads"] = _heads_raw.duplicate(true)
	if with_econ:
		if econ != null:
			out["econ"] = econ.to_dict()
		elif not _econ_raw.is_empty():
			out["econ"] = _econ_raw.duplicate(true)
	return out


## Rebuilds a simulation from `to_dict` output (also after a JSON round trip). Call `bind` afterwards.
static func from_dict(d: Dictionary) -> FactionSim:
	var s := FactionSim.new()
	s.seed = int(str(d.get("seed", "0")))
	s.t = d.get("t", 0.0) as float
	s.tick_no = int(d.get("tick_no", 0) as float)
	var fs := d.get("factions", {}) as Dictionary
	var fk: Array = fs.keys()
	fk.sort()
	for k: Variant in fk:
		s.factions[str(k)] = FactionState.from_dict(fs[k] as Dictionary)
	for r: Variant in d.get("records", []) as Array:
		s.records.append(SystemRecord.from_dict(r as Dictionary))
	var rel := d.get("relations", {}) as Dictionary
	for k: Variant in rel:
		var r := rel[k] as Dictionary
		var p0 := {}
		for q: Variant in r.get("power0", {}) as Dictionary:
			p0[str(q)] = (r["power0"] as Dictionary)[q] as float
		s.relations[str(k)] = {"value": r.get("value", 0.0) as float, "state": int(r.get("state", 0) as float),
			"since": r.get("since", 0.0) as float, "power0": p0}
	for e: Variant in d.get("events", []) as Array:
		s.events.append(SimEvent.from_dict(e as Dictionary))
	for l: Variant in d.get("log", []) as Array:
		s.log.append((l as Dictionary).duplicate(true))
	s.event_seq = int(d.get("event_seq", 0) as float)
	s.home_next = d.get("home_next", 0.0) as float
	s.home_raid_index = int(d.get("home_raid_index", 0) as float)
	s.stats = restore_keys(d.get("stats", {}) as Dictionary) as Dictionary
	if d.get("heads") is Dictionary:
		s._heads_raw = (d["heads"] as Dictionary).duplicate(true)
	if d.get("econ") is Dictionary:
		s._econ_raw = (d["econ"] as Dictionary).duplicate(true)
	if d.has("caches"):
		var c := d["caches"] as Dictionary
		for k: Variant in c.get("income", {}) as Dictionary:
			s._income_h[str(k)] = (c["income"] as Dictionary)[k] as float
		s._garrison_dirty = c.get("garrison_dirty", true) as bool
	return s


## Deep copy of a JSON-parsed value with integer-looking string keys turned back into ints (decision 9: JSON turns
## `{1: x}` into `{"1": x}`). Faction ids and other names are never integer-looking.
static func restore_keys(v: Variant) -> Variant:
	if v is Dictionary:
		var out := {}
		for k: Variant in v as Dictionary:
			var nk: Variant = k
			if k is String and (k as String).is_valid_int():
				nk = (k as String).to_int()
			out[nk] = restore_keys((v as Dictionary)[k])
		return out
	if v is Array:
		var arr: Array = []
		for x: Variant in v as Array:
			arr.append(restore_keys(x))
		return arr
	return v


## Hash over everything the save holds except the economy, keys in sorted order (determinism tests). Numbers count to 1/1000, so a JSON
## round trip (ints come back as floats) keeps it.
func fingerprint() -> int:
	return _hash(Galaxy.mix(seed, VERSION), _to_dict(false))   # the economy has its own `EconSim.fingerprint`


static func _hash(acc: int, v: Variant) -> int:
	var a := acc
	if v is Dictionary:
		var d := v as Dictionary
		var by_name := {}
		for k: Variant in d:
			by_name[str(k)] = d[k]
		var names: Array = by_name.keys()
		names.sort()
		a = Galaxy.mix(a, 1000 + names.size())
		for k: Variant in names:
			a = _hash_text(a, str(k))
			a = _hash(a, by_name[k])
	elif v is Array:
		var arr := v as Array
		a = Galaxy.mix(a, 2000 + arr.size())
		for x: Variant in arr:
			a = _hash(a, x)
	elif v is String:
		a = _hash_text(a, v as String)
	elif v is bool:
		a = Galaxy.mix(a, 3001 if (v as bool) else 3000)
	elif v is int or v is float:
		# The bias keeps a value a hair under x.5 (float noise, JSON text) in the same bucket as x.5.
		a = Galaxy.mix(a, floori((v as float) * 1000.0 + 0.5001))
	else:
		a = Galaxy.mix(a, 4000)
	return a


static func _hash_text(acc: int, text: String) -> int:
	var a := acc
	for i in text.length():
		a = Galaxy.mix(a, text.unicode_at(i))
	return Galaxy.mix(a, text.length())




# =====================================================================================================
# F1: logic. Everything below is pure (no nodes). Planning is `SimPlanner`, territory rules are `SimTerritory`.
# =====================================================================================================

## Seconds between two ships a faction builds (ANGENOMMEN, F7 may promote it to Tuning).
const BUILD_GAP_S := 120.0
## Control regrowth and repair run every this many ticks with the summed time (keeps the tick cheap).
const UPKEEP_EVERY := 6
## At most this many off-screen battles are stepped per tick (plan, "Budget").
const MAX_BATTLES_PER_TICK := 32
## `advance` never runs more than this many ticks in one call (about 11 h); the rest of a longer gap is skipped.
const MAX_CATCHUP_TICKS := 4000
## A coupled loot-rate window: shorter gaps between refreshes keep the previous rate (see `_loot_rates`).
const LOOT_WINDOW_S := 3500.0
## Share of a scrapped ship's cost that comes back.
const SCRAP_REFUND := 0.5
const SALT_REL := 6000
const SALT_TRUCE := 7000

# Per-tick scratch and caches (not saved).
var _income_h: Dictionary = {}
var _warring: Dictionary = {}
var _def_cache: Dictionary = {}
var _base_def_cache: Dictionary = {}
var _ctx: Dictionary = {}


## The standard stats structure (F6 reads these; missing keys are never needed).
static func empty_stats() -> Dictionary:
	return {"events": {}, "wins": {}, "flips": 0, "expansions": 0,
		"home": {"attacks": 0, "held": 0, "core_lost": 0},
		"home_raid": {"attacks": 0, "held": 0, "core_lost": 0},
		"home_siege": {"attacks": 0, "held": 0, "core_lost": 0},
		"per_faction": {}, "timers": {}}


func _stats_ready() -> void:
	if stats.is_empty():
		stats = empty_stats()
	for k: Variant in empty_stats():
		if not stats.has(k):
			stats[k] = (empty_stats()[k] as Variant)


func _bump(group: String, key: Variant, amount := 1) -> void:
	_stats_ready()
	var d := stats[group] as Dictionary
	d[key] = (d.get(key, 0) as int) + amount


func _bump_faction(faction_id: String, what: String) -> void:
	_stats_ready()
	var pf := stats["per_faction"] as Dictionary
	if not pf.has(faction_id):
		pf[faction_id] = {"raids": 0, "attacks": 0, "won": 0}
	var row := pf[faction_id] as Dictionary
	row[what] = (row.get(what, 0) as int) + 1


# --- caches and cheap queries used by the planner and territory helpers ------------------------------

func _ensure() -> void:
	if _cache_ok or galaxy == null:
		return
	_cache_ok = true
	var n := galaxy.systems.size()
	_adj.clear()
	var tmp: Array = []
	for i in n:
		tmp.append([] as Array[int])
	for l in galaxy.links:
		(tmp[l["a"] as int] as Array[int]).append(l["b"] as int)
		(tmp[l["b"] as int] as Array[int]).append(l["a"] as int)
	for i in n:
		var p := PackedInt32Array()
		var lst := tmp[i] as Array[int]
		lst.sort()
		for v in lst:
			p.append(v)
		_adj.append(p)
	_owned.clear()
	_nests.clear()
	for s in galaxy.systems:
		if s.faction != "":
			if not _owned.has(s.faction):
				_owned[s.faction] = [] as Array[int]
			(_owned[s.faction] as Array[int]).append(s.id)
		if s.type == SystemInfo.Type.PIRATE_NEST and s.faction == "pirates":
			_nests.append(s.id)
	_fids.clear()
	var keys: Array = factions.keys()
	keys.sort()
	for k: Variant in keys:
		_fids.append(str(k))


## Called by `SimTerritory.flip` and expansions: caches, contacts and garrisons are stale.
func on_ownership_changed() -> void:
	rebuild_contacts()
	_garrison_dirty = true


func faction_ids() -> Array[String]:
	_ensure()
	return _fids


## Systems owned by the faction, ascending ids. The array is shared: callers must not change it.
func owned_ids(faction_id: String) -> Array[int]:
	_ensure()
	if not _owned.has(faction_id):
		return [] as Array[int]
	return _owned[faction_id] as Array[int]


func nest_ids() -> Array[int]:
	_ensure()
	return _nests


## The whole lane adjacency (index = system id), for loops that would call `adjacent` per node.
func adjacency() -> Array[PackedInt32Array]:
	_ensure()
	return _adj


func adjacent(system_id: int) -> PackedInt32Array:
	_ensure()
	return _adj[system_id]


func bfs_from(starts: Array[int], hops: int) -> Dictionary:
	_ensure()
	return SimTerritory.bfs(_adj, starts, hops)


func rng(salt: int) -> RandomNumberGenerator:
	return Galaxy.make_rng(Galaxy.mix(Galaxy.mix(seed, tick_no), salt))


## The saved clock table `group` of F1's own state (nest, pair and build clocks), see `stats["timers"]`.
func timer(group: String) -> Dictionary:
	_stats_ready()
	var tm := stats["timers"] as Dictionary
	if not tm.has(group):
		tm[group] = {}
	return tm[group] as Dictionary


func rel_state_key(key: String) -> int:
	var r: Variant = relations.get(key)
	return int((r as Dictionary)["state"] as float) if r is Dictionary else Rel.PEACE


## No war of `faction_id` against another builder faction.
func peaceful(faction_id: String) -> bool:
	for w in wars():
		if w["a"] == faction_id or w["b"] == faction_id:
			return false
	return true


## The founder-layout description of a system, cached (stations, ids and positions do not change with the owner).
func system_def(system_id: int) -> SystemDef:
	if not _def_cache.has(system_id):
		_def_cache[system_id] = SystemContent.describe(galaxy.systems[system_id], galaxy)
	return _def_cache[system_id] as SystemDef


## `ClassPower.system_defence` of the current owner at station_hp 1, cached per owner.
func _base_defence(system_id: int) -> Dictionary:
	var own := owner(system_id)
	var key := "%d|%s" % [system_id, own]
	if not _base_def_cache.has(key):
		# Independent stations keep the kit of the faction that founded the system.
		var kit := own if own != "" else galaxy.systems[system_id].founder
		if kit == "":
			var sts := system_def(system_id).stations
			kit = sts[0]["faction"] as String if not sts.is_empty() and (sts[0]["faction"] as String) != "" else "lumen"
		_base_def_cache[key] = ClassPower.system_defence(system_def(system_id), kit,
				ClassPower.min_turrets_for(own))
	return _base_def_cache[key] as Dictionary


func has_stations(system_id: int) -> bool:
	for s in system_def(system_id).stations:
		if (s["kind"] as int) != NpcStation.Kind.WRECK:
			return true
	return false


## Turret strength (laser_m units) of the system's stations at its present condition.
func station_eq(system_id: int) -> float:
	return (_base_defence(system_id)["turret_eq"] as float)


## Sim power of the system's defence: standing turrets, shield and the garrison (in raider power units).
func defence_power(system_id: int) -> float:
	var tu := Tuning.g()
	var d := _base_defence(system_id)
	var rec := records[system_id]
	var n := d["turrets"] as int
	var alive := ceili(float(n) * clampf(rec.station_hp, 0.0, 1.0) - 0.0001)
	var turret_p := sqrt((tu.sim_turret_hp / tu.sim_pirate_hp) * (tu.sim_turret_dps * tu.sim_turret_eff / tu.sim_pirate_dps))
	var p := (d["turret_eq_each"] as float) * float(alive) * turret_p + (d["shield"] as float) * rec.station_hp / tu.sim_pirate_hp
	var st := faction_state(owner(system_id))
	if st != null:
		p += st.garrison.get(system_id, 0.0) as float
	return p


## What a system is worth to a raider or a conqueror: its income plus a bit per station.
func system_value(system_id: int) -> float:
	var tu := Tuning.g()
	var s := galaxy.systems[system_id]
	var v := 0.0
	match s.type:
		SystemInfo.Type.FACTION_CORE:
			v = tu.income_core
		SystemInfo.Type.TRADE_HUB:
			v = tu.income_hub
		SystemInfo.Type.MINING_BELT:
			v = tu.income_belt
		SystemInfo.Type.PIRATE_NEST:
			v = tu.income_nest
		_:
			v = tu.income_empty
	# An old hulk is scrap to be found, it makes no system worth more to a faction.
	var places := system_def(system_id).stations.filter(func(s: Dictionary) -> bool: return not Salvage.is_hulk(s))
	return v + 2.0 * float(places.size())


## Ships a faction can send: its pool minus the garrison share and minus ships already on events, per class.
func available(faction_id: String) -> Dictionary:
	var st := faction_state(faction_id)
	var out := {}
	if st == null:
		return out
	var pw := st.power()
	var g := 0.0
	for k: Variant in st.garrison:
		g += st.garrison[k] as float
	var free := 1.0 - minf(g / maxf(pw, 0.001), 1.0)
	var used := {}
	for e in events:
		if e.attacker == faction_id and e.kind != SimEvent.Kind.HOME_RAID and e.phase != SimEvent.Phase.DONE:
			for c: Variant in e.force:
				used[c] = (used.get(c, 0) as int) + (e.force[c] as int)
	var cls: Array = st.fleet.keys()
	cls.sort()
	for c: Variant in cls:
		out[str(c)] = maxi(floori((st.fleet[c] as float) * free) - (used.get(c, 0) as int), 0)
	return out


## A planned event: commits the force's power, appends it, counts it. Times: warning after `prep` seconds, start `lead`
## seconds after the warning.
func new_event(kind: int, attacker: String, defender: String, from_system: int, target: int, force: Dictionary,
		lead: float, prep: float) -> SimEvent:
	var e := SimEvent.new()
	event_seq += 1
	e.id = event_seq
	e.kind = kind
	e.attacker = attacker
	e.defender = defender
	e.from_system = from_system
	e.target = target
	e.t_plan = t
	e.t_warn = t + maxf(prep, 0.0)
	e.t_start = e.t_warn + maxf(lead, 0.0)
	e.force = force.duplicate()
	e.power = ClassPower.force_power(force, attacker)
	e.phase = SimEvent.Phase.PLANNED
	var st := faction_state(attacker)
	if st != null and kind != SimEvent.Kind.HOME_RAID:
		st.committed += e.power
	events.append(e)
	_bump("events", kind)
	if kind == SimEvent.Kind.PIRATE_RAID:
		_bump_faction(attacker, "raids")
	elif kind == SimEvent.Kind.BORDER_ATTACK or kind == SimEvent.Kind.COUNTER or kind == SimEvent.Kind.NEST_STRIKE:
		_bump_faction(attacker, "attacks")
	_say("planned", e, "%s planned" % e.label(galaxy), WorldEvents.Level.INFO)
	return e


func _say(type: String, e: SimEvent, text: String, level: int) -> void:
	_buf.append({"type": type, "event": e.id if e != null else -1, "system": e.target if e != null else -1,
		"attacker": e.attacker if e != null else "", "defender": e.defender if e != null else "", "text": text,
		"level": level})


func _say_pair(type: String, a: String, b: String, text: String, level: int) -> void:
	_buf.append({"type": type, "event": -1, "system": -1, "attacker": a, "defender": b, "text": text, "level": level})


static func _fname(faction_id: String) -> String:
	var f := Factions.get_def(faction_id)
	return f.display_name if f != null else faction_id.capitalize()


# --- clock -------------------------------------------------------------------------------------------

## Old saves and new games: the sim starts at world time `now` (nothing is simulated for the time before); the
## bench home clock moves with it. Only before the first tick.
func start_at(now: float) -> void:
	if tick_no > 0:
		return
	home_next += now - t
	t = now


## Whole ticks up to `now`; returns the happenings.
func advance(now: float, ctx: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not Tuning.g().sim_enabled:
		return out
	var step := Tuning.g().sim_tick_s
	var n := 0
	while t + step <= now + 0.0001 and n < MAX_CATCHUP_TICKS:
		out.append_array(tick(ctx))
		n += 1
	if t + step <= now + 0.0001:
		t = now
	return out


## One `sim_tick_s` step: economy, garrisons, relations, planning, phases.
func tick(ctx: Dictionary) -> Array[Dictionary]:
	var tu := Tuning.g()
	_ctx = ctx
	_buf.clear()
	_stats_ready()
	_ensure()
	t += tu.sim_tick_s
	tick_no += 1
	var dt_h := tu.sim_tick_s / 3600.0
	_respawn_nests()
	var hourly := tick_no % maxi(roundi(3600.0 / tu.sim_tick_s), 1) == 0
	if _garrison_dirty or hourly:
		SimTerritory.assign_garrisons(self)
		_refresh_income()
		_garrison_dirty = false
	_economy(dt_h)
	_relations(dt_h)
	if heads != null:
		heads.step(ctx)
	SimPlanner.plan(self, ctx)
	_home_bench(ctx)
	_phases(ctx)
	if tick_no % UPKEEP_EVERY == 0:
		SimTerritory.upkeep(self, dt_h * float(UPKEEP_EVERY))
	var out: Array[Dictionary] = []
	out.assign(_buf)
	return out


# --- economy -----------------------------------------------------------------------------------------

func _econ_active(faction_id: String) -> bool:
	var d := Factions.get_def(faction_id)
	return d != null and (d.sim_role == "territorial" or d.sim_role == "raider")


## Decision 5 (docs/plan-economy.md): income follows the economy only with `econ_enabled` and `econ_income_weight` > 0.
## Otherwise `_refresh_income` is the flat model and writes nothing new (guard G1).
func _econ_coupled() -> bool:
	return Tuning.g().econ_enabled and Tuning.g().econ_income_weight > 0.0 and econ != null


## Loot value per hour each nest gained since the last coupled refresh (`econ.loot_value` is a running total). State lives
## in the saved timers "loot_prev" / "loot_rate" / "loot_clock", so a reload continues the same numbers. Keys are nest ids
## as ints (`restore_keys` turns them back to ints after JSON). A refresh less than about an hour after the last (a
## garrison-dirty one) keeps the previous rate: the rate is always "the last full hour". Before the first full hour a nest
## has no rate; `_refresh_income` then pays the flat nest income.
func _loot_rates() -> Dictionary:
	var prev := timer("loot_prev")
	var rate := timer("loot_rate")
	var clock := timer("loot_clock")
	var last := clock.get("t", t) as float
	var dt := t - last
	if not clock.has("t") or dt >= LOOT_WINDOW_S:
		for n in nest_ids():
			var cur := econ.loot_value.get(n, 0.0) as float
			if clock.has("t"):
				rate[n] = maxf(cur - (prev.get(n, cur) as float), 0.0) / (dt / 3600.0)
			prev[n] = cur
		clock["t"] = t
	return rate


func _refresh_income() -> void:
	var tu := Tuning.g()
	_income_h.clear()
	var down := timer("nest_down")
	var coupled := _econ_coupled()
	var cw := tu.econ_income_weight
	var loot := _loot_rates() if coupled else {}
	for fid in faction_ids():
		if not _econ_active(fid):
			continue
		var d := Factions.get_def(fid)
		var inc := 0.0
		for sid in owned_ids(fid):
			var base := 0.0
			match galaxy.systems[sid].type:
				SystemInfo.Type.FACTION_CORE:
					base = tu.income_core
				SystemInfo.Type.TRADE_HUB:
					base = tu.income_hub
				SystemInfo.Type.MINING_BELT:
					base = tu.income_belt
				SystemInfo.Type.PIRATE_NEST:
					base = 0.0 if down.has(sid) else tu.income_nest
					if coupled and not down.has(sid) and loot.has(sid):
						base = tu.income_nest * (1.0 - cw) + cw * (loot[sid] as float) * tu.econ_loot_income
				_:
					base = tu.income_empty
			if coupled and galaxy.systems[sid].type != SystemInfo.Type.PIRATE_NEST:
				base *= clampf(1.0 + cw * (econ.production_index(sid) - tu.econ_pi_ref), 0.5, 1.1)
			inc += base * clampf(records[sid].station_hp, 0.0, 1.0)
		_income_h[fid] = inc * d.income_mult
	_warring.clear()
	for w in wars():
		_warring[w["a"] as String] = true
		_warring[w["b"] as String] = true


func _economy(dt_h: float) -> void:
	var tu := Tuning.g()
	var next := timer("build_next")
	for fid in faction_ids():
		if not _econ_active(fid):
			continue
		var st := factions[fid] as FactionState
		var d := Factions.get_def(fid)
		var income := (_income_h.get(fid, 0.0) as float) * (tu.war_income_mult if _warring.has(fid) else 1.0)
		var pw := st.power()
		if tu.faction_balance_v2:
			income *= 1.0 + tu.v2_weak_income_bonus * power_deficit(st)
		if heads != null:
			income *= heads.income_mult(fid)
		var net := (income - tu.upkeep_per_power_h * pw) * dt_h
		st.resources = clampf(st.resources + net, 0.0, tu.res_cap)
		if st.resources <= 0.0 and net < 0.0:
			_scrap(st)
		if t < (next.get(fid, 0.0) as float):
			continue
		next[fid] = t + BUILD_GAP_S
		_build(st, d, pw)


## Adds one ship of the class the pool lacks most against its start proportions, when it can be paid and fits `fleet_cap`.
## With `Tuning.faction_balance_v2` a head of the queue that cannot be paid or does not fit hands over to the next class (in the
## order of the shortfall) that can and does; off, the head blocks the build as it always did. Every call is counted in `build_diag`.
func _build(st: FactionState, d: FactionDef, pw: float) -> void:
	var cls: Array = d.start_fleet.keys()
	cls.sort()
	var order: Array[Dictionary] = []   # {"c": class, "ratio": have / want}, ascending ratio, ties by class name
	for c: Variant in cls:
		var want := d.start_fleet[c] as float
		if want <= 0.0:
			continue
		var row := {"c": str(c), "ratio": (st.fleet.get(c, 0.0) as float) / want}
		var at := order.size()   # stable insertion: a tie keeps the class-name order, the head is what the old scan picked
		while at > 0 and (order[at - 1]["ratio"] as float) > (row["ratio"] as float):
			at -= 1
		order.insert(at, row)
	if order.is_empty():
		return
	var dg := _diag_of(st.id)
	dg["calls"] = (dg["calls"] as int) + 1
	if st.resources >= Tuning.g().res_cap - 0.001:
		dg["res_full"] = (dg["res_full"] as int) + 1
	var discount := rebuild_price_factor(st)
	var cap := growth_cap(st, d)
	var reserve := build_reserve(st, pw)
	var best := ""
	var best_row := {}
	var head_blocked := ""   # "" = the head was built, "cost" or "cap" = why it was not
	var alt := false         # a later class in the order could have been built in the head's place
	for i in order.size():
		var c := (order[i] as Dictionary)["c"] as String
		var row := ClassPower.row(c, st.id)
		var why := ""
		if discount < 1.0:
			row = row.duplicate()
			row["cost"] = (row["cost"] as float) * discount
		if (row["cost"] as float) + reserve > st.resources:
			why = "cost"
		elif pw + (row["power"] as float) > cap:
			why = "cap"
		if i == 0:
			head_blocked = why
			if why == "":
				best = c
				best_row = row
				break
		elif why == "":
			alt = true
			if Tuning.g().faction_balance_v2:
				best = c
				best_row = row
			break
	if head_blocked != "":
		var k := "stall_" + head_blocked
		dg[k] = (dg[k] as int) + 1
		if alt:
			dg[k + "_alt"] = (dg[k + "_alt"] as int) + 1
	if best == "":
		return
	dg["built"] = (dg["built"] as int) + 1
	dg["built_power"] = (dg["built_power"] as float) + (best_row["power"] as float)
	if head_blocked != "":
		dg["fallback"] = (dg["fallback"] as int) + 1
	st.resources -= best_row["cost"] as float
	st.fleet[best] = (st.fleet.get(best, 0.0) as float) + 1.0


## Price factor of a ship for `st`: 1.0 with the knob off; on, `1 - v2_rebuild_discount * deficit`, the deficit being how far the
## faction's power is below its start power (0 at or above it, 1 with nothing left). Raiders keep full price.
func rebuild_price_factor(st: FactionState) -> float:
	var tu := Tuning.g()
	if not tu.faction_balance_v2:
		return 1.0
	return 1.0 - tu.v2_rebuild_discount * power_deficit(st)


## Credits a build must leave in the treasury: 0 with the knob off, for raiders and below the start power (rebuilding); else
## `v2_build_reserve` x `res_cap` (growth above the start power comes from a surplus, never from the last credits).
func build_reserve(st: FactionState, pw: float) -> float:
	var tu := Tuning.g()
	if not tu.faction_balance_v2 or st.start_power <= 0.0 or _is_raider(st.id) or pw < st.start_power:
		return 0.0
	return tu.v2_build_reserve * tu.res_cap


## The power a faction may build up to: its `fleet_cap`; with the knob on a territorial faction also stops at `v2_growth_cap` x its
## start power, so the strongest does not run away from the weakest (A4). With `v2_growth_cap_abs` > 0 it also stops at that many
## times the smallest territorial start power (never below its own start power): A4 compares absolute powers, and 1.6 x 30 = 48
## against cranefolk at 18 trips it after an 11 % loss.
func growth_cap(st: FactionState, d: FactionDef) -> float:
	var tu := Tuning.g()
	if not tu.faction_balance_v2 or st.start_power <= 0.0 or _is_raider(st.id):
		return d.fleet_cap
	var cap := minf(d.fleet_cap, tu.v2_growth_cap * st.start_power)
	if tu.v2_growth_cap_abs > 0.0:
		var lo := INF
		for f2: Variant in factions:
			var s2 := factions[f2] as FactionState
			if s2.start_power > 0.0 and SimTerritory.is_territorial(s2.id):
				lo = minf(lo, s2.start_power)
		if lo < INF:
			cap = minf(cap, maxf(st.start_power, tu.v2_growth_cap_abs * lo))
	return cap


## How far a territorial faction's power is below its start power, 0 (at or above it) to 1 (nothing left); 0 for raiders.
func power_deficit(st: FactionState) -> float:
	if st.start_power <= 0.0 or _is_raider(st.id):
		return 0.0
	return clampf(1.0 - st.power() / st.start_power, 0.0, 1.0)


## The unsaved counters of `_build` of one faction (hypothesis check of S5; never part of `to_dict`, so no hash sees them):
## calls, built, res_full (resources at the cap at the call), stall_cost / stall_cap (the head could not be paid / did not fit
## `fleet_cap`), `*_alt` (of those, a later class in the order could have been built), fallback (built by the knob in its place),
## built_power / lost_power (power built, power lost in any fight) and scrapped (ships scrapped for lack of credits).
func _diag_of(faction_id: String) -> Dictionary:
	if not build_diag.has(faction_id):
		build_diag[faction_id] = {"calls": 0, "built": 0, "res_full": 0, "stall_cost": 0, "stall_cap": 0, "stall_cost_alt": 0,
			"stall_cap_alt": 0, "fallback": 0, "built_power": 0.0, "lost_power": 0.0, "scrapped": 0}
	return build_diag[faction_id] as Dictionary


## No credits and a negative balance: the cheapest ship is scrapped (half its cost comes back).
func _scrap(st: FactionState) -> void:
	var cls: Array = st.fleet.keys()
	cls.sort()
	var pick := ""
	var cost := INF
	for c: Variant in cls:
		if (st.fleet[c] as float) < 1.0:
			continue
		var cc := ClassPower.row(str(c), st.id)["cost"] as float
		if cc < cost:
			cost = cc
			pick = str(c)
	if pick == "":
		return
	st.fleet[pick] = (st.fleet[pick] as float) - 1.0
	var dg := _diag_of(st.id)
	dg["scrapped"] = (dg["scrapped"] as int) + 1
	st.resources = minf(st.resources + cost * SCRAP_REFUND, Tuning.g().res_cap)


func _respawn_nests() -> void:
	var down := timer("nest_down")
	if down.is_empty():
		return
	var ids: Array = down.keys()
	ids.sort()
	for k: Variant in ids:
		if t >= (down[k] as float):
			down.erase(k)
			var r := record(k as int)
			if r != null:
				r.station_hp = 1.0
				r.control = 100.0
			_garrison_dirty = true


# --- relations ---------------------------------------------------------------------------------------

## Start value of a pair: the mean of both faction files' entries (decision 1).
func _start_value(a: String, b: String) -> float:
	var key := pair_key(a, b)
	if not _rel_start.has(key):
		var da := Factions.get_def(a)
		var db := Factions.get_def(b)
		var v := 0.0
		if da != null and db != null:
			v = clampf(0.5 * (float(da.relations.get(b, 0) as int) + float(db.relations.get(a, 0) as int)), -100.0, 100.0)
		_rel_start[key] = v
	return _rel_start[key] as float


func _is_territorial_pair(a: String, b: String) -> bool:
	return SimTerritory.is_territorial(a) and SimTerritory.is_territorial(b)


## Relation pressure per hour of a pair from its contact (decision 1a); 0 without contact.
func pair_pressure(key: String) -> float:
	var tu := Tuning.g()
	if not contacts.has(key):
		return 0.0
	var lanes := (contacts[key] as Dictionary)["lanes"] as int
	if lanes > 0:
		return tu.rel_border_per_h * float(mini(lanes, tu.rel_border_cap))
	return tu.rel_contact_per_h


## Hours until a drifting relation reaches `war_at` from `from_value`, closed form without incidents; INF when it never does.
static func hours_to_war(start: float, from_value: float, pressure: float) -> float:
	var tu := Tuning.g()
	var k := tu.rel_relax_k
	var eq := start - pressure / k
	if from_value <= tu.war_at:
		return 0.0
	if eq >= tu.war_at:
		return INF
	return SimTerritory.ln((from_value - eq) / (tu.war_at - eq)) / k


func _relations(dt_h: float) -> void:
	var tu := Tuning.g()
	var keys: Array = relations.keys()
	keys.sort()
	var idx := 0
	var changed := false
	for k: Variant in keys:
		idx += 1
		var key := str(k)
		var ab := key.split("|")
		if not _is_territorial_pair(ab[0], ab[1]):
			continue
		var r := relations[key] as Dictionary
		var state := int(r["state"] as float)
		var v := r["value"] as float
		if state == Rel.TRUCE:
			if t - (r["since"] as float) >= tu.truce_h * 3600.0:
				r["state"] = Rel.PEACE
				r["since"] = t
				changed = true
				_say_pair("truce", ab[0], ab[1], "The truce between %s and %s has ended" % [_fname(ab[0]), _fname(ab[1])],
					WorldEvents.Level.INFO)
			continue
		var start := _start_value(ab[0], ab[1])
		var pressure := pair_pressure(key)
		if heads != null and heads.has_pact(ab[0], ab[1]):
			start = FactionHeads.PACT_VALUE
			pressure = 0.0
		v += (tu.rel_relax_k * (start - v) - pressure) * dt_h
		var rg := rng(SALT_REL + idx)
		if contacts.has(key) and rg.randf() < tu.incident_per_h * dt_h:
			v -= tu.incident_hit
		v = clampf(v, -100.0, 100.0)
		r["value"] = v
		if state == Rel.PEACE:
			if v <= tu.war_at and contacts.has(key) and (heads == null or not heads.defer(key, "war")):
				_start_war(key, ab[0], ab[1], r)
				changed = true
		elif state == Rel.WAR:
			if _war_over(key, ab[0], ab[1], r, dt_h, rng(SALT_TRUCE + idx)):
				changed = true
	if changed:
		_refresh_wars()


func _refresh_wars() -> void:
	_warring.clear()
	for w in wars():
		_warring[w["a"] as String] = true
		_warring[w["b"] as String] = true


func _start_war(_key: String, a: String, b: String, r: Dictionary) -> void:
	r["state"] = Rel.WAR
	r["since"] = t
	r["power0"] = {a: (factions[a] as FactionState).power(), b: (factions[b] as FactionState).power()}
	(factions[a] as FactionState).war_losses[b] = 0.0
	(factions[b] as FactionState).war_losses[a] = 0.0
	_say_pair("war", a, b, "%s and %s are at war" % [_fname(a), _fname(b)], WorldEvents.Level.WARN)


## Starts a war between builder factions `a` and `b` now (what `EconWindows` does for bench scenario W). False when it
## cannot: the same faction, an unknown pair, or a pair already at war. Public so the lab's `war` event (docs/plan-sandbox.md)
## is a named call (MP2); the war then runs on by this sim's own rules.
func force_war(a: String, b: String) -> bool:
	if a == b or not factions.has(a) or not factions.has(b):
		return false
	var key := pair_key(a, b)
	if not relations.has(key) or at_war(a, b):
		return false
	var ab := key.split("|")
	_start_war(key, ab[0], ab[1], relations[key] as Dictionary)
	_refresh_wars()
	return true


func _war_over(key: String, a: String, b: String, r: Dictionary, dt_h: float, rg: RandomNumberGenerator) -> bool:
	var tu := Tuning.g()
	if t - (r["since"] as float) < tu.war_min_h * 3600.0:
		return false
	var weary := false
	var p0 := r["power0"] as Dictionary
	for pair: Array in [[a, b], [b, a]]:
		var me := pair[0] as String
		var other := pair[1] as String
		var lost := (factions[me] as FactionState).war_losses.get(other, 0.0) as float
		if lost >= tu.war_weariness * (p0.get(me, 0.0) as float) and (p0.get(me, 0.0) as float) > 0.0:
			weary = true
	if not weary and rg.randf() >= tu.truce_chance_per_h * dt_h:
		return false
	if heads != null and heads.defer(key, "truce"):
		return false
	_make_truce(key, a, b, r)
	return key != ""


## The truce of today's rules: `truce_h` without attacks, pending attacks cancelled. A head's peace is the same.
func _make_truce(key: String, a: String, b: String, r: Dictionary) -> void:
	var tu := Tuning.g()
	r["state"] = Rel.TRUCE
	r["value"] = tu.truce_rel
	r["since"] = t
	_cancel_pending(a, b)
	_say_pair("truce", a, b, "%s and %s agree to a truce" % [_fname(a), _fname(b)], WorldEvents.Level.INFO)


## A truce stops attacks between the pair that are not under way yet.
func _cancel_pending(a: String, b: String) -> void:
	var current: Array[SimEvent] = events.duplicate() # _cancel retires (erases from `events`): iterate a copy
	for e in current:
		if (e.phase == SimEvent.Phase.PLANNED or e.phase == SimEvent.Phase.WARNED) \
				and ((e.attacker == a and e.defender == b) or (e.attacker == b and e.defender == a)):
			_cancel(e, "truce")


func _cancel(e: SimEvent, why: String) -> void:
	var st := faction_state(e.attacker)
	if st != null and e.kind != SimEvent.Kind.HOME_RAID:
		st.committed = maxf(st.committed - e.power, 0.0)
	e.phase = SimEvent.Phase.DONE
	e.t_end = t
	e.result = {"cancelled": why, "attacker_won": false, "flipped": false}
	_retire(e)


## Moves a DONE event from `events` into the log.
func _retire(e: SimEvent) -> void:
	var sm := {"id": e.id, "kind": e.kind, "attacker": e.attacker, "defender": e.defender, "target": e.target,
		"t": e.t_end, "attacker_won": e.result.get("attacker_won", false) as bool, "flipped": e.result.get("flipped", false) as bool,
		"cancelled": e.result.get("cancelled", "") as String, "text": e.label(galaxy)}
	log.append(sm)
	while log.size() > LOG_MAX:
		log.pop_front()
	events.erase(e)
	timer("stepped").erase(e.id)


# --- home (bench cadence, sieges, records of the game's raids) ------------------------------------------

func _siege_running() -> bool:
	for e in events:
		if e.kind == SimEvent.Kind.HOME_SIEGE and e.phase != SimEvent.Phase.PLANNED and e.phase != SimEvent.Phase.DONE:
			return true
	return false


## Bench only: the home raids with today's away cadence (decision 6). While a siege runs, the raid clock waits.
func _home_bench(ctx: Dictionary) -> void:
	if ctx.get("home_external", true) as bool:
		return
	var tu := Tuning.g()
	if _siege_running():
		home_next += tu.sim_tick_s
		for e in events:
			if e.kind == SimEvent.Kind.HOME_RAID and e.phase != SimEvent.Phase.DONE:
				e.t_warn += tu.sim_tick_s
				e.t_start += tu.sim_tick_s
		return
	for e in events:
		if e.kind == SimEvent.Kind.HOME_RAID:
			return
	if t < home_next - tu.raid_warn_time_away:
		return
	var size := RaidDirector.wave_size(home_raid_index)
	var ev := new_event(SimEvent.Kind.HOME_RAID, "pirates", "player", -1, galaxy.home_id, {ClassPower.RAIDER: size},
		tu.raid_warn_time_away, home_next - tu.raid_warn_time_away - t)
	ev.battle = {"index": home_raid_index}


func _home_defence(ctx: Dictionary) -> Dictionary:
	return (ctx.get("home_defence", {}) as Dictionary).duplicate(true)


# --- phases ------------------------------------------------------------------------------------------

func _phases(ctx: Dictionary) -> void:
	var player_system := ctx.get("player_system", -1) as int
	var stepped := 0
	var current: Array[SimEvent] = events.duplicate()
	for e in current:
		if e.phase == SimEvent.Phase.DONE:
			continue
		if e.battle.get("noted", false) as bool:
			continue # a record of the game's own raid: only note_home_raid moves it
		if e.phase == SimEvent.Phase.PLANNED and t >= e.t_warn:
			e.phase = SimEvent.Phase.WARNED
			_say("warn", e, "Warning: %s" % e.label(galaxy), WorldEvents.Level.DANGER if e.is_home() else WorldEvents.Level.WARN)
		if e.phase == SimEvent.Phase.WARNED and t >= e.t_start:
			_begin(e, ctx, player_system)
			continue
		if e.phase == SimEvent.Phase.ACTIVE and stepped < MAX_BATTLES_PER_TICK:
			stepped += 1
			_step_to(e, t) # to world time t, not a fixed tick: a hand-over `now` need not be tick-aligned
			if RaidSim.battle_done(e.battle):
				_conclude(e, RaidSim.battle_result(e.battle), t)


## The event's time has come: expansions take effect, home raids resolve at once (bench), the rest become battles.
func _begin(e: SimEvent, ctx: Dictionary, player_system: int) -> void:
	var tu := Tuning.g()
	if e.kind == SimEvent.Kind.EXPAND:
		_do_expand(e)
		return
	if e.kind == SimEvent.Kind.HOME_RAID:
		var idx := e.battle.get("index", home_raid_index) as int
		var res := RaidSim.resolve(_home_defence(ctx), e.force.get(ClassPower.RAIDER, 1) as int, ctx.get("pirate_level", 0) as int)
		home_raid_index = idx + 1
		home_next += tu.raid_interval + tu.raid_warn_time
		_conclude(e, res, t)
		return
	if (e.kind == SimEvent.Kind.BORDER_ATTACK or e.kind == SimEvent.Kind.COUNTER) and _is_territorial_pair(e.attacker, e.defender):
		var key := pair_key(e.attacker, e.defender)
		if relations.has(key):
			var r := relations[key] as Dictionary
			r["value"] = maxf((r["value"] as float) - tu.rel_attack_hit, -100.0)
	e.t_start = t
	var level := ctx.get("pirate_level", 0) as int if e.attacker == "pirates" else 0
	var defence: Dictionary = {}
	if e.is_home():
		defence = _home_defence(ctx)
	elif owner(e.target) == "":
		defence = _independent_defence(e.target)
	else:
		defence = RaidSim.defence_of_system(self, e.target, system_def(e.target))
	var groups: Array[Dictionary] = []
	var cls: Array = e.force.keys()
	cls.sort()
	for c: Variant in cls:
		groups.append(ClassPower.group(str(c), e.attacker, e.force[c] as int, level))
	var opts := {"level": level, "core_immune": e.is_home() or SimTerritory.is_core(self, e.target), "steal": false,
		"siege_s": tu.sim_siege_s, "max_s": tu.battle_sim_max_s}
	e.battle = RaidSim.battle_start(defence, groups, opts)
	timer("stepped")[e.id] = t
	if e.is_home() and ctx.get("home_external", true) as bool:
		e.phase = SimEvent.Phase.LIVE
		_say("home_attack", e, "%s" % e.label(galaxy), WorldEvents.Level.DANGER)
	elif e.target == player_system:
		e.phase = SimEvent.Phase.LIVE
		e.player_present = true
		_say("live", e, "%s: it is happening here" % e.label(galaxy), WorldEvents.Level.DANGER)
	else:
		e.phase = SimEvent.Phase.ACTIVE
		_say("start", e, "%s has begun" % e.label(galaxy), WorldEvents.Level.INFO)


## Defence of an independent system in `RaidSim.defence_of` shape: the founder's kit at the present station condition.
func _independent_defence(system_id: int) -> Dictionary:
	var d := _base_defence(system_id).duplicate(true)
	var hp := clampf(records[system_id].station_hp, 0.0, 1.0)
	var alive := ceili(float(d["turrets"] as int) * hp - 0.0001)
	d["turrets"] = alive
	d["turret_eq"] = (d["turret_eq_each"] as float) * float(alive)
	d["shield"] = (d["shield"] as float) * hp
	d["ships"] = [] as Array[Dictionary]
	d["regen"] = 0.0
	return d


func _do_expand(e: SimEvent) -> void:
	var s := galaxy.get_system(e.target)
	var ok := s != null and s.faction == "" and s.type != SystemInfo.Type.HOME and s.type != SystemInfo.Type.PIRATE_NEST \
		and s.type != SystemInfo.Type.FACTION_CORE and SimTerritory.is_territorial(e.attacker)
	if ok:
		for other in events_at(e.target):
			if other != e and other.kind == SimEvent.Kind.PIRATE_RAID and other.phase != SimEvent.Phase.PLANNED:
				ok = false
	e.t_end = t
	var full := ok and SimPlanner.expand_full(self)   # fbal: the ceiling was reached while this one was pending
	if not ok or full:
		e.phase = SimEvent.Phase.DONE
		e.result = {"cancelled": "full" if full else "blocked", "attacker_won": false, "flipped": false}
		_retire(e)
		return
	SimTerritory.flip(self, e.target, e.attacker)
	stats["expansions"] = (stats.get("expansions", 0) as int) + 1
	e.phase = SimEvent.Phase.DONE
	e.result = {"attacker_won": true, "flipped": true, "expansion": true}
	_say("flip", e, "%s claim %s" % [_fname(e.attacker), galaxy.get_system(e.target).name], WorldEvents.Level.INFO)
	_say("end", e, "%s: done" % e.label(galaxy), WorldEvents.Level.INFO)
	_retire(e)


# --- conclusion --------------------------------------------------------------------------------------

## Attacker ships lost: class -> float. Real battle results carry `attackers_left` per class; the S0 stub counts
## pirates only, so a result whose keys are not the force's scales every class by the share left.
func _attacker_losses(e: SimEvent, res: Dictionary) -> Dictionary:
	var left := res.get("attackers_left", {}) as Dictionary
	var total := 0.0
	for c: Variant in e.force:
		total += e.force[c] as float
	var keys_ok := true
	for c: Variant in left:
		if not e.force.has(c):
			keys_ok = false
	var lost := {}
	var ratio := 0.0
	if not keys_ok:
		var n_left := 0.0
		for c: Variant in left:
			n_left += left[c] as float
		ratio = clampf(n_left / maxf(total, 1.0), 0.0, 1.0)
	for c: Variant in e.force:
		var n := e.force[c] as float
		var l := n * (1.0 - ratio) if not keys_ok else n - minf(left.get(c, 0.0) as float, n)
		lost[str(c)] = maxf(l, 0.0)
	return lost


## Garrison ships lost: class -> float. A result without `defenders_left` (a stub, not a fought battle) loses all of them on
## an attacker win and none on a defender win; an empty one means that none is left.
func _defender_losses(e: SimEvent, res: Dictionary, attacker_won: bool) -> Dictionary:
	var out := {}
	if e.is_home() or owner(e.target) == "":
		return out
	var gf := garrison_force(e.target)
	var left := res.get("defenders_left", {}) as Dictionary
	for c: Variant in gf:
		var n := gf[c] as float
		if not res.has("defenders_left"):
			out[str(c)] = n if attacker_won else 0.0
		else:
			out[str(c)] = maxf(n - minf(left.get(c, 0.0) as float, n), 0.0)
	return out


func _lose(faction_id: String, lost: Dictionary, against: String) -> float:
	var st := faction_state(faction_id)
	if st == null:
		return 0.0
	var power := 0.0
	for c: Variant in lost:
		var n := minf(lost[c] as float, st.fleet.get(c, 0.0) as float)
		if n <= 0.0:
			continue
		st.fleet[c] = (st.fleet[c] as float) - n
		power += n * (ClassPower.row(str(c), faction_id)["power"] as float)
	var dg := _diag_of(faction_id)
	dg["lost_power"] = (dg["lost_power"] as float) + power
	if against != "" and power > 0.0:
		st.war_losses[against] = (st.war_losses.get(against, 0.0) as float) + power
	return power


## A battle is over: apply the consequences (losses, station, control, flips, loot, relations, counters), count and log.
func _conclude(e: SimEvent, result: Dictionary, now: float) -> void:
	var tu := Tuning.g()
	var res := result.duplicate(true)
	var attacker_won := not (res.get("win", true) as bool)
	var home := e.is_home()
	if home and e.kind == SimEvent.Kind.HOME_SIEGE:
		res["core_lost"] = false
	var flipped := false
	var def_pw := 0.0
	if not home:
		def_pw = defence_power(e.target)
	var att_loss := _attacker_losses(e, res)
	var def_loss := _defender_losses(e, res, attacker_won)
	var st := faction_state(e.attacker)
	if st != null and e.kind != SimEvent.Kind.HOME_RAID:
		st.committed = maxf(st.committed - e.power, 0.0)
	if e.kind != SimEvent.Kind.HOME_RAID:
		_lose(e.attacker, att_loss, e.defender)
		_lose(e.defender, def_loss, e.attacker)
	var dmg := 0.0
	var rec := record(e.target)
	if not home and rec != null:
		rec.last_attack = now
		rec.attacks += 1
		dmg = tu.station_dmg_win if attacker_won else tu.station_dmg_loss
		dmg = res.get("station_dmg", dmg) as float
		rec.station_hp = maxf(rec.station_hp - dmg, 0.0)
		var own := owner(e.target)
		if e.kind == SimEvent.Kind.NEST_STRIKE:
			if attacker_won:
				timer("nest_down")[e.target] = now + tu.nest_respawn_s
				rec.station_hp = 0.0
		elif attacker_won and own != "" and own != "pirates":
			var hit := tu.capture_hit * clampf(e.power / maxf(def_pw, 0.1), 0.5, 1.5)
			if tu.faction_balance_v2:
				hit *= tu.v2_capture_mult   # a won battle takes more of the control: more flips for the same win rate (A6, W4)
			flipped = SimTerritory.hit_control(self, e.target, hit, e.attacker)
		if attacker_won and e.kind == SimEvent.Kind.PIRATE_RAID and own != "" and st != null:
			var victim := faction_state(own)
			if victim != null:
				var loot := victim.resources * clampf(res.get("loot_frac", tu.sim_loot_frac) as float, 0.0, 1.0)
				victim.resources -= loot
				st.resources = minf(st.resources + loot, tu.res_cap)
				res["loot"] = loot
	if tu.faction_balance_v2 and e.kind == SimEvent.Kind.BORDER_ATTACK:
		var repulses := timer("v2_repulses")   # target -> consecutive repulsed border attacks (saved with the timers)
		if attacker_won or flipped:
			repulses.erase(e.target)
		else:
			repulses[e.target] = (repulses.get(e.target, 0) as int) + 1
	res["attacker_won"] = attacker_won
	res["flipped"] = flipped
	res["station_dmg"] = dmg
	res["attacker_lost"] = att_loss
	e.result = res
	e.t_end = now
	e.phase = SimEvent.Phase.DONE
	e.player_present = e.player_present or (res.get("player_present", false) as bool)
	e.player_kills = res.get("player_kills", e.player_kills) as int
	_count(e, res, attacker_won, flipped)
	var verdict := "the attackers prevail" if attacker_won else "the defence holds"
	_say("end", e, "%s: %s" % [e.label(galaxy), verdict], WorldEvents.Level.INFO)
	if flipped:
		_say("flip", e, "%s took %s from %s" % [_fname(e.attacker), galaxy.get_system(e.target).name, _fname(e.defender)],
			WorldEvents.Level.WARN)
	_aftermath(e, attacker_won, flipped)
	_garrison_dirty = _garrison_dirty or not def_loss.is_empty() or attacker_won
	_retire(e)


func _count(e: SimEvent, res: Dictionary, attacker_won: bool, flipped: bool) -> void:
	if attacker_won:
		_bump("wins", e.kind)
		if _econ_active(e.attacker) and e.kind != SimEvent.Kind.HOME_RAID:
			_bump_faction(e.attacker, "won")
	if flipped:
		stats["flips"] = (stats.get("flips", 0) as int) + 1
	if e.is_home():
		var sub := "home_raid" if e.kind == SimEvent.Kind.HOME_RAID else "home_siege"
		for grp: String in ["home", sub]:
			var h := stats[grp] as Dictionary
			h["attacks"] = (h["attacks"] as int) + 1
			if not attacker_won:
				h["held"] = (h["held"] as int) + 1
			if res.get("core_lost", false) as bool:
				h["core_lost"] = (h["core_lost"] as int) + 1


## What follows a finished event: the victim's counter-attack, the nest strike after a pirate raid.
func _aftermath(e: SimEvent, attacker_won: bool, flipped: bool) -> void:
	if e.is_home() or e.kind == SimEvent.Kind.NEST_STRIKE or e.kind == SimEvent.Kind.EXPAND:
		return
	var victim := e.defender
	if victim == "" or not SimTerritory.is_territorial(victim):
		return
	if e.kind == SimEvent.Kind.PIRATE_RAID:
		if e.from_system >= 0:
			SimPlanner.plan_counter(self, victim, e.from_system, SimEvent.Kind.NEST_STRIKE)
		return
	if flipped:
		SimPlanner.plan_counter(self, victim, e.target, SimEvent.Kind.COUNTER)
	elif attacker_won and e.from_system >= 0:
		SimPlanner.plan_counter(self, victim, e.from_system, SimEvent.Kind.COUNTER)


# --- hand-over (decision 7) ------------------------------------------------------------------------------

func _step_to(e: SimEvent, now: float) -> void:
	if e.battle.is_empty() or RaidSim.battle_done(e.battle):
		return
	var sd := timer("stepped")
	var from := sd.get(e.id, now) as float
	var secs := int(now - from)
	if secs > 0:
		RaidSim.battle_step(e.battle, secs)
		sd[e.id] = from + float(secs)


## The battle at `now`: its survivors, phase LIVE. The caller (LiveBattle) spawns them and later calls `finish` or
## `back_offscreen`. The live stations count turrets differently from the battle model, so no turret count goes over:
## "station_hp" is the standing share.
func go_live(event_id: int, now: float) -> Dictionary:
	var e := event(event_id)
	if e == null or e.battle.is_empty():
		return {}
	_step_to(e, now)
	e.phase = SimEvent.Phase.LIVE
	e.player_present = true
	var out := RaidSim.battle_survivors(e.battle)
	out.erase("turrets_left")
	return out


## The player left: the live survivors continue off-screen. "turrets_share" and "shield_share" (of the turrets that stood
## and the shields that were up when the live fight began, how much still is) take the same share off the battle's.
func back_offscreen(event_id: int, now: float, survivors: Dictionary) -> void:
	var e := event(event_id)
	if e == null or e.battle.is_empty():
		return
	var taken := survivors.duplicate()
	var was := RaidSim.battle_survivors(e.battle)
	if survivors.has("turrets_share"):
		taken["turrets_left"] = ceili(float(was["turrets_left"] as int) * clampf(survivors["turrets_share"] as float, 0.0, 1.0) - 0.0001)
	if survivors.has("shield_share"):
		taken["shield"] = (was["shield"] as float) * clampf(survivors["shield_share"] as float, 0.0, 1.0)
	RaidSim.battle_set_survivors(e.battle, taken)
	e.phase = SimEvent.Phase.ACTIVE
	timer("stepped")[e.id] = now


## A live fight ended with `result` (`RaidSim.battle_result` format): consequences.
func finish(event_id: int, now: float, result: Dictionary) -> Array[Dictionary]:
	var e := event(event_id)
	var out: Array[Dictionary] = []
	if e == null:
		return out
	_buf.clear()
	_conclude(e, result, now)
	out.assign(_buf)
	return out


## A siege of the home ended (`RaidDirector.attack_resolved`).
func home_result(event_id: int, result: Dictionary) -> Array[Dictionary]:
	var e := event(event_id)
	var out: Array[Dictionary] = []
	if e == null or not e.is_home():
		return out
	_buf.clear()
	_conclude(e, result, t)
	out.assign(_buf)
	return out


## Game only: `RaidDirector` runs the pirate raids on its own clock; this keeps a HOME_RAID record of each (log, stats,
## map). It changes no pool, no record and no relation.
func note_home_raid(raid_index: int, size: int, phase: String, result: Dictionary) -> Array[Dictionary]:
	_buf.clear()
	_stats_ready()
	var map := timer("home_raids")
	var e: SimEvent = null
	if map.has(raid_index):
		e = event(map[raid_index] as int)
	if e == null:
		e = SimEvent.new()
		event_seq += 1
		e.id = event_seq
		e.kind = SimEvent.Kind.HOME_RAID
		e.attacker = "pirates"
		e.defender = "player"
		e.target = galaxy.home_id
		e.from_system = -1
		e.t_plan = t
		e.t_warn = t
		e.t_start = t
		e.force = {ClassPower.RAIDER: size}
		e.power = float(size)
		e.phase = SimEvent.Phase.WARNED
		e.battle = {"index": raid_index, "noted": true}
		events.append(e)
		map[raid_index] = e.id
		_bump("events", e.kind)
	home_raid_index = maxi(home_raid_index, raid_index + 1)
	match phase:
		"warn":
			e.phase = SimEvent.Phase.WARNED
		"live":
			e.phase = SimEvent.Phase.LIVE
			e.player_present = true
			e.t_start = t
		"away", "cleared", "lost":
			var res := result.duplicate(true)
			if phase == "cleared":
				res["win"] = true
			elif phase == "lost":
				res["win"] = false
				res["core_lost"] = true
			var won := not (res.get("win", true) as bool)
			res["attacker_won"] = won
			res["flipped"] = false
			e.result = res
			e.t_end = t
			e.phase = SimEvent.Phase.DONE
			_count(e, res, won, false)
			map.erase(raid_index)
			_retire(e)
	var out: Array[Dictionary] = []
	out.assign(_buf)
	return out


## The `RaidDirector.queue_attack` dictionary of a HOME_SIEGE (without `spawn_from`, which `WorldDirector` adds).
func home_attack(event_id: int) -> Dictionary:
	var e := event(event_id)
	if e == null or e.kind != SimEvent.Kind.HOME_SIEGE:
		return {}
	var tu := Tuning.g()
	var level := _ctx.get("pirate_level", 0) as int
	var groups: Array[Dictionary] = []
	var cls: Array = e.force.keys()
	cls.sort()
	for c: Variant in cls:
		groups.append(ClassPower.group(str(c), e.attacker, e.force[c] as int, 0))
	return {"event": e.id, "kind": "siege", "faction": e.attacker, "level": level, "force": e.force.duplicate(),
		"groups": groups, "opts": {"core_immune": true, "steal": false, "siege_s": tu.sim_siege_s, "max_s": tu.battle_sim_max_s},
		"spawn_from": Vector3.ZERO, "seed": Galaxy.mix(seed, e.id)}


## Resupply, escort: station condition up (clamped 0..1).
func add_station_hp(system_id: int, amount: float) -> void:
	var r := record(system_id)
	if r != null:
		r.station_hp = clampf(r.station_hp + amount, 0.0, 1.0)


## Debug and playtests: a planned event right now (warning at once, start after `lead_s`), ignoring relations and
## targets' protections. The force is the attacker's strike share, or one ship of its first attack class.
func force_event(kind: int, target: int, attacker: String, lead_s: float) -> SimEvent:
	_ensure()
	var d := Factions.get_def(attacker)
	if d == null or galaxy.get_system(target) == null:
		return null
	var tu := Tuning.g()
	var from := -1
	var starts: Array[int] = []
	if kind == SimEvent.Kind.HOME_SIEGE or kind == SimEvent.Kind.HOME_RAID:
		starts = [galaxy.home_id] as Array[int]
	else:
		starts = owned_ids(attacker)
	if not starts.is_empty() and kind != SimEvent.Kind.HOME_RAID:
		var reach := bfs_from(starts, 99)
		var dist := reach["dist"] as PackedInt32Array
		var best := 1 << 30
		for sid in owned_ids(attacker):
			var dd := dist[sid] if kind == SimEvent.Kind.HOME_SIEGE else 0
			if kind == SimEvent.Kind.HOME_SIEGE and dd >= 1 and dd < best:
				best = dd
				from = sid
		if kind != SimEvent.Kind.HOME_SIEGE:
			from = (reach["origin"] as PackedInt32Array)[target]
	var force := {}
	if kind == SimEvent.Kind.HOME_RAID:
		force = {ClassPower.RAIDER: RaidDirector.wave_size(home_raid_index)}
	elif kind != SimEvent.Kind.EXPAND:
		var st := faction_state(attacker)
		var power := maxf(st.strike_power() * 0.3, SimPlanner.MIN_FORCE_POWER)
		force = SimPlanner.pick(self, attacker, power, d.attack_classes, int(tu.sim_tick_s) + target)
		if force.is_empty() and not d.attack_classes.is_empty():
			force = {d.attack_classes[0]: 1}
	var defender := "player" if kind == SimEvent.Kind.HOME_SIEGE or kind == SimEvent.Kind.HOME_RAID else owner(target)
	return new_event(kind, attacker, defender, from, target, force, lead_s, 0.0)
