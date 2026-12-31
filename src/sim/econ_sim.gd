class_name EconSim
extends RefCounted
## The world's economy (docs/plan-economy.md, Decisions 2, 3, 10): sites with stock, shipments, loot values, the frozen
## balance factors `f`. Host-only world state, owned by `FactionSim` as field `econ` (shared save, time base and
## migration) but stepped on its own tick (`FactionSim.econ_tick`, half a sim tick after the sim tick). Node-free (MP10):
## no node, `Main`, seat or wall time in here; every draw goes through `Galaxy.mix`.
##
## E0 wrote the fields, `fresh`, the queries, `trade`, `shift`, save and migration. E1 fills `step` (Decisions 3 and 4:
## staggered closed-form production, crew rule, buckets, routes, dispatch, timeline, risk, loot, blockade),
## `lose_shipment`, `shipments_in`, `roll_at`, `flows` and `notify_audience`. E4 fills `orders` and "pickups".
##
## Reading choices of E1 (docs/decisions.md "2026-12-07 E1"): `export` rows are the player's outlet floor (E2/E4 read
## them for market rows), the step never drains them; a shipment's loss is rolled when it enters a system and applied
## when it leaves it (so a live freighter can be seen ambushed for its whole stay); a blockade loss is immediate;
## `lose_shipment` outside a step is reported by the next step's "losses".
##
## Frozen dict shapes (the fixture `tests/fixtures/econ_shapes.json` holds one example of each; adding keys is allowed,
## renaming a key or changing its meaning is not):
##   owners (every call that takes them): {system id: int -> faction id: String} ("" independent, "pirates" for nests).
##   ctx (econ_tick):     {"now": float, "home_offers": {base_id: Offer}}
##   Offer:               {"sys": int, "rows": {item: {"side": "sell"|"buy",
##                          "units": float,     # sell: storage - keep (>= 0, what may leave); buy: level - storage (>= 0)
##                          "price": int}}}     # sell: min price; buy: max price; 0 = any
##   step result:         {"pickups": {base_id: Array[{"item": String, "units": float,   # + into the base, - out of it
##                                                     "credits": int,                  # + to the base owner, - from him
##                                                     "shipment": int}]},
##                         "losses": Array[{"id": int, "sid": int, "item": String, "units": float,
##                                          "cause": "pirates"|"player"|"blockade", "base_id": String}],
##                         "shortages": Array[{"sid": int, "item": String, "short": bool}]}   # changes only
##                        ({} when econ_enabled is false; "pickups" is {} until E4)
##   shipment (in `shipments`): {"id": int, "item": String, "units": float, "owner": String, "from_sid": int,
##                         "to_sid": int, "route": Array[int] (system ids, first = from, last = to), "hop": int,
##                         "enter": float, "leave": float,   # world times of the current hop; E1 may add keys:
##                         "in": bool,    # false while still on the lane towards route[hop] (enter is in the future)
##                         "roll": bool}  # the risk roll made when it entered route[hop]; the loss lands at "leave"
##                         # (an event is due at "enter" while not "in", at "leave" while "in"; the last hop's leave is
##                         #  enter + econ_dwell_s / 2, the unloading). `shipments` is kept sorted by that event time.
##   shipments_in entry:  {"id": int, "item": String, "units": float, "owner": String,   # faction id, "" or base_id
##                         "from_sid": int, "to_sid": int, "hop": int, "prev_sys": int, "next_sys": int,  # -1 = docks here
##                         "enter": float, "leave": float, "loss_roll": bool}               # world times
##   flows entry:         {"a": int, "b": int, "item": String, "units_h": float, "lost_h": float}   # sys ids, a < b
##   site state (`site_state[sid]`): {"stock": {item: float}, "t": float, "made_v": Array[float] x6,
##                         "full_v": Array[float] x6, "nominal_v": Array[float] x6, "unmet": {item: float}}

const VERSION := 1
## Counter buckets of one game hour (Decision 3: 6 buckets of 10 minutes).
const BUCKETS := 6
const STOCK_STEP := 0.01
const TIME_STEP := 0.1
const STATE_KEYS: Array[String] = ["t", "made_v", "full_v", "nominal_v", "unmet"]
const COUNTER_KEYS: Array[String] = ["made_v", "full_v", "nominal_v"]
const SHIPMENT_INT_KEYS: Array[String] = ["id", "from_sid", "to_sid", "hop", "credits"]
const SHIPMENT_FLOAT_KEYS: Array[String] = ["units", "enter", "leave"]
const SHIPMENT_TIME_KEYS: Array[String] = ["enter", "leave"]
const SALT_ECON := 0xEC04
## A gap this long between the economy's clock and the world clock means the economy was not stepped meanwhile (switched off, or a
## save from before it was on): `rebase` moves it. Ordinary lag (a frame hitch, a stride of ticks) stays far under it.
const STALE_S := 600.0
## One game hour in world seconds; a counter bucket is a sixth of it.
const HOUR_S := 3600.0
const BUCKET_S := 600.0
## Route searches per econ tick (Decision 4: one consumer's BFS per tick).
const ROUTE_BUILDS_PER_TICK := 1
const CAUSES: Array[String] = ["pirates", "player", "blockade"]
## Trade port (E4, Decision 8): open home shipments one base may have at a time.
const HOME_OPEN_MAX := 2

## Site definitions by system id (derived data: rebuilt from the galaxy, the owners and `f`, not saved).
var sites: Dictionary = {}
## Mutable per-site state by system id (see the shape above); saved.
var site_state: Dictionary = {}
var shipments: Array[Dictionary] = []
## Loot value per nest system id (Decision 4); E1 fills it.
var loot_value: Dictionary = {}
## The 13 balance factors in `Economy.ITEMS` order, frozen at world creation (Decision 2 step 4).
var f := PackedFloat64Array()
## Standing orders per base: {base_id: {item: {"side", "units", "price"}}} (E4 fills the logic).
var orders: Dictionary = {}
var next_id := 1
var tick_no := 0
## World time the state is current to (moved by `shift`, set by `fresh`).
var t := 0.0

var _galaxy: Galaxy
var _owners: Dictionary = {}
## True only inside `fresh`: `rebuild` then builds the start state (`_warm` with the start surplus).
var _fresh_start := false
var _layouts: Array[Dictionary] = []
## The `econ_place_v2` hub placement (`EconSites.placement`), computed once per economy from the generated galaxy and reused by every
## rebuild and flip (the faction sim rewrites `galaxy.systems[].faction`, so nothing may place again from it). {} with the knob off.
var _placed: Dictionary = {}

# --- E1 scratch and caches: never saved, rebuilt from the sites and the shipments ---
var _router := EconRoutes.new()
## consumer sid -> {item: Array[{"p": producer sid, "path": Array[int] producer first, consumer last}]}.
var _route_cache: Dictionary = {}
## item -> producer sids (a line for it and a surplus), ascending.
var _producers: Dictionary = {}
## sid -> items the site eats or feeds into a line (what it asks the world for), in `Economy.ITEMS` order.
var _needs: Dictionary = {}
## ES1 (`econ_serve_v2`): producer sid * 16 + item index -> consumer sids whose cached rows for that item list the producer, ascending.
## Derived from `_route_cache` (kept in step with it by `_build_routes` and `_drop_routes`), never saved.
var _served_by: Dictionary = {}
## Steel plan (`econ_fill_h`), derived from the site defs, never saved: sid * 16 + item index -> units per hour the site eats of
## the item beyond what it makes (`max(eaten - made, 0)`), for every item the site lists in `_needs`.
var _net_need: Dictionary = {}
## Detour (`econ_detour`): the search around blocked systems, and the loads it sent since this economy was built (not saved, not in `fingerprint`).
var _detour_router := EconRoutes.new()
var detour_loads := 0
## sid * 16 + item index -> units of that item in flight to the site.
var _inbound: Dictionary = {}
## sid -> shipments in flight that left that site.
var _outbound: Dictionary = {}
## sid * 16 + item index -> true when every route of that need is blockaded (last dispatch look).
var _blocked_route: Dictionary = {}
## sid * 16 + item index -> the last reported shortage state.
var _short: Dictionary = {}
## Consumer sids whose route entry the saved economy had cached: rebuilt on the first tick after a load (see `step`), so a
## resumed run dispatches exactly like the continuing one (the cache decides which consumer gets its BFS this tick).
var _cache_pending: Array[int] = []
## Shortage changes of the sites stepped in the current tick.
var _tick_short: Array[Dictionary] = []
## owner id -> true when it is a faction (not "" and not a base id).
var _is_faction: Dictionary = {}
## Lab seam (docs/plan-sandbox.md, Decision B), not saved and not in `to_dict` / `fingerprint`: {"risk_mult": {sys: float},
## "blocked": {sys: true}}. `risk_at` multiplies by `risk_mult`; a `blocked` system is hostile to every owner (seizes in-flight
## shipments, no new dispatch through it). Empty = the code path of a world without a lab.
var lab_mod: Dictionary = {}
## sid -> crew factor of the site's last step.
var _crew: Dictionary = {}
var _pending_losses: Array[Dictionary] = []
## item -> index in `Economy.ITEMS`.
var _idx: Dictionary = {}
var _queue_dirty := true
var _builds_left := 0
## Breadth-first searches `_build_routes` has run since this economy was made (not saved, not in `fingerprint`): the unit of `econ_route_spread`.
var route_searches := 0
var _nests_up: Dictionary = {}
## Conservation ledger per item index (units): made by lines, used by lines and eats, lost, net sold to sites by `trade`.
var _made := PackedFloat64Array()
var _used := PackedFloat64Array()
var _lost := PackedFloat64Array()
var _traded := PackedFloat64Array()
## Units the off-map sink took per item index (a part of `_used`; lab and soak only, not saved, no hash).
var _sunk := PackedFloat64Array()
## ES1 (`econ_x3_exact`): per item index, the units the lines could not make because the output was at its cap (`limit - runs`, plan-economy
## Decision 5: "output-full time counts as produced") and the nominal units (rate x hp x time), both of every line step. Not saved, no hash.
## The X3 measurement divides (made + full) by nominal over the ledger deltas of its period; a 60 s snapshot of "stock at cap" cannot see a
## hub that eats its own output (the eats run after the lines, so a step ends at cap - eats x dt).
var _full_u := PackedFloat64Array()
var _nom_u := PackedFloat64Array()
## lane/item key -> {"a", "b", "i", "u": units[6], "l": lost[6], "s": bucket stamps[6]} (last game hour of traffic).
var _flow: Dictionary = {}
## Pickups of the running tick (base_id -> Array of entries), handed out by `step` (E4).
var _pickups: Dictionary = {}
## Section timers of `step` for `tools/bench_economy.gd --profile` (X7): off by default, then each section costs one bool check.
## `PROF` maps a section name to the microseconds of every step; a tick appends to all of them, so the series have equal length.
## The sim reads no wall clock (test_econ_sim pins that): the bench hands in the engine microsecond clock as `prof_clock` before it sets `prof`.
static var prof := false
static var prof_clock := Callable()
static var PROF: Dictionary = {}
## Per key (sid, idx) of a site that can ship the item (it has a load and a target for it): the target and the load, as `_is_spare_k` reads
## them instead of the site definition. `_index_site` writes them, `_flip` erases the flipped sites' keys before it indexes them again and
## `_rebuild_scratch` resets them. Cache rule: whatever changes an `EconSiteDef`'s targets or loads, or replaces `sites`, must go through
## `_flip` or `_rebuild_scratch`, or these keep the old numbers.
var _sp_tgt: Dictionary = {}
var _sp_load: Dictionary = {}
## The war lookups of the running step: {owner id: {other owner id: at war}}. Relations and system owners do not change inside
## `step` (a flip reads the galaxy's owners and starts no wars), so each pair is asked once per step instead of once per row.
## `step` resets it and sets `_in_step`; outside a step (`shipments_in`, tests) `_hostile` asks the sim every time. If the economy ever
## starts or ends a war itself, this memo has to be reset there.
var _war_memo: Dictionary = {}
var _in_step := false
## Per key (consumer, item index) of a site `_serve` may serve with the item (it holds a target for it and does not make it): a
## PackedFloat64Array [target, cap]. Same lifetime and cache rule as `_sp_tgt`: `_index_site` writes, `_flip` erases the flipped sites'
## keys first, `_rebuild_scratch` resets.
var _cons_tc: Dictionary = {}
## Per producer: the item indices that have a `_served_by` list (PackedInt32Array, ascending), built when `_serve` first needs it. Keys of
## `_served_by` are never removed except by a reset, so the set only grows: `_build_routes` erases the producer's entry when it creates a key,
## and every reset of `_served_by` resets this too.
var _serve_items: Dictionary = {}
## Route rows per consumer and item, kept across flips and cache drops: {c: {item: [producers (copy), route hops, reach, rows]}}. Rows
## depend on the consumer, its producer list, the hop limit and the reach only (a BFS over the fixed lane graph), so an equal key gives the
## rows a fresh build would give and `_build_routes` reuses the very same array; it searches only for items whose key changed. Reset by
## `_rebuild_scratch`.
var _rows_memo: Dictionary = {}
## Route entries a flip took out of `_route_cache` for the rebuild of the same step: {c: old entry}. The cache itself drops them at once, as
## before (a save between the flip and the rebuild lists them in `_cache_pending` and not in `rc`), but their places in `_served_by` stay
## until `_build_routes` swaps them for the new ones (or `_drop_routes` removes them).
var _pending_old: Dictionary = {}
## `EconSites._regional_pick`'s per-system memo (defaults arm, `econ_regional_works` without `econ_place_v2`): a flip re-measures the flipped
## systems only. It keys on the system's faction and the knobs it reads, so it needs no reset (a new `EconSim` starts empty).
var _regional_memo: Dictionary = {}
## Consumers whose route rows are entered in `_served_by` (reset with it; `_drop_routes` erases the consumer).
var _served_reg: Dictionary = {}
## Exact resume under `econ_routes_v2` (decisions "2026-12-15 exact econ resume with route spread"). `from_dict` cannot search (it has no faction sim), so the
## consumers whose rows the saved economy had cached wait here and the first `step` builds them without a budget (`_restore_boot`), exactly as the continuing run
## holds them; the consumers that were still waiting for their rebuild stay in `_cache_pending` and keep their place in the spread. `_boot_memo` is
## consumer sid -> bit mask of the items whose search memo (`_rows_memo`) was valid at the save beyond what the build gives, so the loaded run searches for the same
## consumers as the continuing one (a memo hit costs no budget). Empty except between a load and its first step; never in `fingerprint`.
var _boot_cached: Array[int] = []
var _boot_memo: Dictionary = {}


## A new economy: balance pass with the initial owners (f frozen), every site at target, no shipments.
static func fresh(galaxy: Galaxy, owners: Dictionary, now: float) -> EconSim:
	var e := EconSim.new()
	e._galaxy = galaxy
	e._layouts = EconSites.layouts(galaxy)
	e._placed = EconSites.placement(galaxy, e._layouts)
	e.f = EconSites.balance(galaxy, owners, e._layouts, e._placed)
	e.t = now
	e._fresh_start = true
	e.rebuild(owners)
	e._fresh_start = false
	return e


## Rebuilds the site definitions for new owners with the same `f` (an ownership flip: owner and specialist lines change,
## balance factors do not). Known sites keep their stock; items that are new to a site start at target; sites that
## vanished are dropped. `_galaxy` and `f` must be set.
func rebuild(owners: Dictionary) -> void:
	_owners = owners
	var built := EconSites.build(_galaxy, owners, f, _layouts, [], _placed, _regional_memo)
	sites = {}
	var keep := site_state
	site_state = {}
	for d in built:
		sites[d.sid] = d
		var old := keep.get(d.sid, {}) as Dictionary
		var stock_old := old.get("stock", {}) as Dictionary
		var st := _warm(d, _fresh_start)
		if not old.is_empty():
			for it: String in stock_old:
				if d.targets.has(it):
					(st["stock"] as Dictionary)[it] = stock_old[it] as float
			for k: String in STATE_KEYS:
				st[k] = old[k]
		site_state[d.sid] = st
	_rebuild_scratch()


## The starting state of a site: every item at its target. `start` (a fresh world only, `econ_start_surplus` s > 0): a made item that has
## a surplus starts at `min(target + s x load, cap)`, so the first consumer finds a spare producer on tick 1 (`_is_spare` wants target + load).
## The extra stock is part of the start stock the conservation law counts from.
func _warm(d: EconSiteDef, start := false) -> Dictionary:
	var stock := {}
	var s := Tuning.g().econ_start_surplus if start else 0.0
	for it in d.items():
		var v := d.targets[it] as float
		if s > 0.0 and d.made_rate(it) > 0.0 and d.surplus_rate(it) > 0.0 and d.loads.has(it):
			v = minf(v + s * (d.loads[it] as float), d.caps[it] as float)
		stock[it] = v
	return {"stock": stock, "t": t, "made_v": _zeros(), "full_v": _zeros(), "nominal_v": _zeros(), "unmet": {}}


func _zeros() -> Array[float]:
	var z: Array[float] = []
	z.resize(BUCKETS)
	z.fill(0.0)
	return z


# --- the tick (E1) ----------------------------------------------------------------------------------

static func _key(sid: int, idx: int) -> int:
	return sid * 16 + idx


func _rebuild_scratch() -> void:
	_idx = {}
	for i in Economy.ITEMS.size():
		_idx[Economy.ITEMS[i]] = i
	_route_cache = {}
	_served_by = {}
	_cache_pending = [] as Array[int]
	_producers = {}
	_needs = {}
	_blocked_route = {}
	_sp_tgt = {}
	_sp_load = {}
	_cons_tc = {}
	_serve_items = {}
	_rows_memo = {}
	_pending_old = {}
	_served_reg = {}
	_boot_cached = [] as Array[int]
	_boot_memo = {}
	_net_need = {}
	for it in Economy.ITEMS:
		_producers[it] = [] as Array[int]
	var ids: Array = sites.keys()
	ids.sort()
	for sid: int in ids:
		_index_site(sid)
	_size_ledger()
	_queue_dirty = true
	if Tuning.g().econ_routes_v2:
		# ES1: every consumer with needs gets its route entry on the first tick, without the 1-BFS-per-tick budget.
		for sid: int in ids:
			if not (_needs[sid] as Array[String]).is_empty():
				_cache_pending.append(sid)


## The producer and need lists of one site (its entries are appended; callers keep `_producers` sorted by sid).
func _index_site(sid: int) -> void:
	var d := sites[sid] as EconSiteDef
	var needs: Array[String] = []
	for i in Economy.ITEMS.size():
		var item := Economy.ITEMS[i]
		if d.loads.has(item) and d.targets.has(item):
			_sp_tgt[_key(sid, i)] = d.targets[item] as float
			_sp_load[_key(sid, i)] = d.loads[item] as float
		if d.targets.has(item) and not d.made_rate(item) > 0.0:
			_cons_tc[_key(sid, i)] = PackedFloat64Array([d.targets[item] as float, d.caps.get(item, 0.0) as float])
	for it in Economy.ITEMS:
		var eaten := d.eaten_rate(it)
		if eaten > 0.0 and d.targets.has(it):
			needs.append(it)
			_net_need[_key(sid, _idx[it] as int)] = maxf(eaten - d.made_rate(it), 0.0)
		if d.made_rate(it) > 0.0 and d.surplus_rate(it) > 0.0:
			(_producers[it] as Array[int]).append(sid)
	_needs[sid] = needs


func _size_ledger() -> void:
	if _made.size() != Economy.ITEMS.size():
		_made.resize(Economy.ITEMS.size())
		_used.resize(Economy.ITEMS.size())
		_lost.resize(Economy.ITEMS.size())
		_traded.resize(Economy.ITEMS.size())
		_sunk.resize(Economy.ITEMS.size())
		_full_u.resize(Economy.ITEMS.size())
		_nom_u.resize(Economy.ITEMS.size())
		_made.fill(0.0)
		_used.fill(0.0)
		_lost.fill(0.0)
		_traded.fill(0.0)
		_sunk.fill(0.0)
		_full_u.fill(0.0)
		_nom_u.fill(0.0)


## One econ tick at world time ctx["now"] (Decisions 3 and 4): ownership changes rebuild the sites, due shipment events
## run (arrivals, hop entries with their risk roll and blockade check, losses), the sites with
## `sid % econ_stride == tick_no % econ_stride` step in closed form, their needs are dispatched, shortage changes and the
## losses since the last tick are reported in the frozen shape ("pickups" stays {} until E4).
func step(sim: FactionSim, ctx: Dictionary) -> Dictionary:
	var pf := prof
	var t0 := 0
	var tq := 0
	if pf:
		t0 = prof_clock.call() as int
		tq = t0
	var tu := Tuning.g()
	_war_memo = {}
	_in_step = true
	var now := ctx.get("now", t) as float
	var stride := maxi(tu.econ_stride, 1)
	var slot := tick_no % stride
	var stepped: Array[int] = []
	for sid: int in sites:
		if sid % stride == slot:
			stepped.append(sid)
	stepped.sort()
	if pf:
		tq = _lap("pick", tq)
	_check_owners(sim, stepped)
	if pf:
		tq = _lap("owners", tq)
	_restore_routes(sim, tu)
	if pf:
		tq = _lap("restore", tq)
	_builds_left = ROUTE_BUILDS_PER_TICK
	_refresh_nests(sim)
	if pf:
		tq = _lap("nests", tq)
	if _queue_dirty:
		_resync_queue()
	if pf:
		tq = _lap("resync", tq)
	_run_events(sim, now)
	if pf:
		tq = _lap("events", tq)
	_tick_short = [] as Array[Dictionary]
	for sid in stepped:
		var rec := sim.record(sid)
		var hp := clampf(rec.station_hp, 0.0, 1.0) if rec != null else 1.0
		_step_site(sid, now, hp)
	if pf:
		tq = _lap("sites", tq)
	_dispatch(sim, now, stepped, tu)
	if pf:
		tq = _lap("dispatch", tq)
	if tu.econ_serve_v2:
		_serve(sim, now, stepped, tu)
	if pf:
		tq = _lap("serve", tq)
	_dispatch_home(sim, now, ctx.get("home_offers", {}) as Dictionary, tu)
	var shortages := _tick_short
	_tick_short = [] as Array[Dictionary]
	tick_no += 1
	t = now
	var losses := _pending_losses
	_pending_losses = [] as Array[Dictionary]
	var pickups := _pickups
	_pickups = {}
	_in_step = false
	if pf:
		_lap("home", tq)
		_lap("total", t0)
	return {"pickups": pickups, "losses": losses, "shortages": shortages}


## Appends the microseconds since `t0` to the per-tick series of section `key` (only called while `prof` is on); returns the new clock.
func _lap(key: String, t0: int) -> int:
	var now := prof_clock.call() as int
	if not PROF.has(key):
		PROF[key] = [] as Array[int]
	(PROF[key] as Array[int]).append(now - t0)
	return now


## The nests that are up now (`nest_down` timers read without creating them): loot goes to the nearest, pressure rises
## around them.
func _refresh_nests(sim: FactionSim) -> void:
	_nests_up = {}
	var down := (sim.stats.get("timers", {}) as Dictionary).get("nest_down", {}) as Dictionary
	for n in sim.nest_ids():
		if not down.has(n):
			_nests_up[n] = true


## Rebuilds the sites of systems whose owner changed (a flip): the owner and specialist lines change, `f` and the stock
## stay. Only the flipped sites are rebuilt (their definition depends on their own owner alone), so a flip tick costs
## about one site, not the whole galaxy.
func _check_owners(sim: FactionSim, stepped: Array[int]) -> void:
	for sid in stepped:
		if (_owners.get(sid, "") as String) != sim.owner(sid):
			var owners := {}
			var changed: Array[int] = []
			for info in _galaxy.systems:
				owners[info.id] = info.faction
				if sites.has(info.id) and (_owners.get(info.id, "") as String) != info.faction:
					changed.append(info.id)
			_flip(owners, changed)
			return


## The incremental `rebuild` of an ownership flip. Stock is kept where the site still holds the item; goods that vanish
## from a site's targets, and stock above a lowered cap, are written off to the ledger as lost; items that are new to a
## site start at target and count as traded, so the conservation law holds across flips.
func _flip(owners: Dictionary, changed: Array[int]) -> void:
	_owners = owners
	var v2 := Tuning.g().econ_routes_v2
	var old_producers := {}
	if v2:
		for it in Economy.ITEMS:
			old_producers[it] = (_producers[it] as Array[int]).duplicate()
	var built := EconSites.build(_galaxy, owners, f, _layouts, changed, _placed, _regional_memo)
	var gone := changed.duplicate()
	for d in built:
		gone.erase(d.sid)
		var old := site_state.get(d.sid, {}) as Dictionary
		var st := _warm(d)
		var stock_new := st["stock"] as Dictionary
		var stock_old := old.get("stock", {}) as Dictionary
		for it: String in stock_old:
			if not stock_new.has(it):
				_lost[_idx[it] as int] += stock_old[it] as float
		for it: String in stock_new:
			if stock_old.has(it):
				var v := stock_old[it] as float
				var cap := d.caps[it] as float
				if v > cap:
					_lost[_idx[it] as int] += v - cap
					v = cap
				stock_new[it] = v
			else:
				_traded[_idx[it] as int] += stock_new[it] as float
		if not old.is_empty():
			for k: String in STATE_KEYS:
				st[k] = old[k]
		sites[d.sid] = d
		site_state[d.sid] = st
	for sid: int in gone:
		var stock_old := (site_state.get(sid, {}) as Dictionary).get("stock", {}) as Dictionary
		for it: String in stock_old:
			_lost[_idx[it] as int] += stock_old[it] as float
		sites.erase(sid)
		site_state.erase(sid)
	for it in Economy.ITEMS:
		var list := _producers[it] as Array[int]
		var kept: Array[int] = []
		for sid in list:
			if not changed.has(sid):
				kept.append(sid)
		_producers[it] = kept
	for sid in changed:
		_needs.erase(sid)
		for i in Economy.ITEMS.size():
			_sp_tgt.erase(_key(sid, i))
			_sp_load.erase(_key(sid, i))
			_cons_tc.erase(_key(sid, i))
			_net_need.erase(_key(sid, i))
		if sites.has(sid):
			_index_site(sid)
	for it in Economy.ITEMS:
		(_producers[it] as Array[int]).sort()
	if v2:
		_refresh_routes_after_flip(changed, old_producers)
		return
	_route_cache = {}
	_served_by = {}
	_serve_items = {}
	_served_reg = {}
	_pending_old = {}
	_cache_pending = [] as Array[int]
	_blocked_route = {}


## ES1 (`econ_routes_v2`): the route cache after a flip. Paths do not depend on owners (`EconRoutes.bfs` reads the lane adjacency only), so
## the cache stays; the entries to redo are those of the flipped sites (their needs may differ) and of every cached consumer that needs an
## item whose producer list changed (its nearest producers may differ). They are queued in `_cache_pending`, which the next step builds
## without a budget, so no consumer waits for a BFS and a loaded run holds the same cache as the continuing one.
func _refresh_routes_after_flip(changed: Array[int], old_producers: Dictionary) -> void:
	var moved := {}
	for it in Economy.ITEMS:
		if (_producers[it] as Array[int]) != (old_producers[it] as Array[int]):
			moved[it] = true
	var redo := {}
	for c in _cache_pending:
		redo[c] = true
	for sid: int in changed:
		redo[sid] = true
	if not moved.is_empty():
		for c: int in _route_cache:
			for it: String in _needs.get(c, []) as Array[String]:
				if moved.has(it):
					redo[c] = true
					break
	var pend: Array[int] = []
	for c: int in redo:
		if sites.has(c) and not (_needs.get(c, []) as Array[String]).is_empty():
			pend.append(c)
			# rebuilt by `_restore_routes` in this step; `_build_routes` swaps the old entry (and its `_served_by` places) for the new one
			if _route_cache.has(c):
				_pending_old[c] = _route_cache[c]
				_route_cache.erase(c)
		else:
			_drop_routes(c)
	pend.sort()
	_cache_pending = pend


## First tick after a load: the route entries the saved economy had cached are rebuilt (no per-tick budget), so the
## cache holds what the continuing run's cache holds and the 1-BFS-per-tick budget falls on the same consumers.
func _restore_routes(sim: FactionSim, tu: Tuning) -> void:
	if not _boot_cached.is_empty() or not _boot_memo.is_empty():
		_restore_boot(sim, tu)
	if _cache_pending.is_empty():
		return
	var pending := _cache_pending
	_cache_pending = [] as Array[int]
	if tu.econ_route_spread > 0 and tu.econ_routes_v2:
		_restore_spread(sim, tu, pending)
		return
	for c in pending:
		if sites.has(c):
			_build_routes(sim, c, tu)
		else:
			_drop_routes(c)


## First step after a load that carried the exact route state (`rp` in the save): builds the entries the saved economy had cached, all at once (the
## rows are a function of the lane graph, the producer lists and the knobs, so they are the rows the continuing run holds), then enters the search
## memos the save listed beyond them. The searches are not counted against any tick's budget: `_restore_spread` counts from its own start.
func _restore_boot(sim: FactionSim, tu: Tuning) -> void:
	var cached := _boot_cached
	_boot_cached = [] as Array[int]
	for c in cached:
		if sites.has(c):
			_build_routes(sim, c, tu)
		else:
			_drop_routes(c)
	var extra := _boot_memo
	_boot_memo = {}
	var ids: Array = extra.keys()
	ids.sort()
	for c: int in ids:
		if sites.has(c):
			_seed_memo(sim, c, extra[c] as int, tu)


## The search memo of consumer `c` for the items in `mask` (bit = index in `Economy.ITEMS`) that it does not hold yet: the very entry `_build_routes` would
## have left, rows included, without touching the route cache or the reverse index.
func _seed_memo(sim: FactionSim, c: int, mask: int, tu: Tuning) -> void:
	var memo_v: Variant = _rows_memo.get(c)
	if memo_v == null:
		memo_v = {}
		_rows_memo[c] = memo_v
	var memo := memo_v as Dictionary
	var hops := tu.econ_route_hops
	var searched := false
	for i in Economy.ITEMS.size():
		var item: String = Economy.ITEMS[i]
		if (mask >> i) & 1 == 0 or memo.has(item):
			continue
		var prods := _producers[item] as Array[int]
		var reach := tu.econ_suppliers
		if tu.econ_supplier_mode == 1:
			reach = prods.size()
		if not searched:
			_router.bfs(sim, c, hops)
			searched = true
		var rows: Array[Dictionary] = []
		for p in _router.pick(prods, reach, c):
			rows.append({"p": p, "path": _router.path_from(p)})
		memo[item] = [prods.duplicate(), hops, reach, rows]


## Per consumer with a search memo, the mask of the items whose memo is valid now (same producers, hops and reach: a rebuild would not search for them),
## listed only where it differs from what a build of the cached entry leaves (the needs of a cached consumer, nothing for a waiting or uncached one).
## Flat [sid, mask, sid, mask, ...] in ascending sid order.
func _memo_extras() -> Array:
	var tu := Tuning.g()
	var out: Array = []
	var ids: Array = _rows_memo.keys()
	ids.sort()
	for c: int in ids:
		var memo := _rows_memo[c] as Dictionary
		var mask := 0
		for item: String in memo:
			var m := memo[item] as Array
			var prods := _producers[item] as Array[int]
			var reach := tu.econ_suppliers
			if tu.econ_supplier_mode == 1:
				reach = prods.size()
			if (m[1] as int) == tu.econ_route_hops and (m[2] as int) == reach and (m[0] as Array[int]) == prods:
				mask |= 1 << (_idx[item] as int)
		var base := 0
		if _route_cache.has(c):
			for item: String in _needs.get(c, []) as Array[String]:
				base |= 1 << (_idx[item] as int)
		if mask != base:
			out.append(c)
			out.append(mask)
	return out


## `econ_route_spread` N: rebuilds the queued route entries until N searches have run this tick and leaves the rest in `_cache_pending` for the next
## tick. The order is a function of the state only: the consumer whose next step comes first (`sid % econ_stride` against this tick's slot), the sid
## breaking ties, so a site stepped this tick is built before its dispatch whenever the budget covers the sites of its slot. A consumer whose rows
## need no search (its memo key is unchanged) costs no budget. A site that left the galaxy is dropped at once.
func _restore_spread(sim: FactionSim, tu: Tuning, pending: Array[int]) -> void:
	var stride := maxi(tu.econ_stride, 1)
	var slot := tick_no % stride
	var keys := PackedInt64Array()
	for c in pending:
		keys.append(((((c % stride) - slot + stride) % stride) << 24) | c)
	keys.sort()
	var start := route_searches
	var left: Array[int] = []
	for key in keys:
		var c := int(key & 0xFFFFFF)
		if route_searches - start >= tu.econ_route_spread:
			left.append(c)
		elif sites.has(c):
			_build_routes(sim, c, tu)
		else:
			_drop_routes(c)
	_cache_pending = left


func _resync_queue() -> void:
	_queue_dirty = false
	shipments.sort_custom(_ship_before)
	_inbound = {}
	_outbound = {}
	for s in shipments:
		_book(s, 1.0)


static func _ship_before(a: Dictionary, b: Dictionary) -> bool:
	var ta := _event_t(a)
	var tb := _event_t(b)
	return ta < tb or (ta == tb and (a["id"] as int) < (b["id"] as int))


## When the next thing happens to a shipment: its entry into route[hop] while it is still on the lane, else its leave.
static func _event_t(s: Dictionary) -> float:
	return (s["leave"] as float) if (s.get("in", true) as bool) else (s["enter"] as float)


## Adds (`sign` 1) or removes (-1) a shipment from the inbound and outbound books.
func _book(s: Dictionary, sign: float) -> void:
	var idx := (_idx[s["item"] as String] as int)
	var k := _key(s["to_sid"] as int, idx)
	_inbound[k] = maxf((_inbound.get(k, 0.0) as float) + sign * (s["units"] as float), 0.0)
	var o := s["from_sid"] as int
	_outbound[o] = maxi((_outbound.get(o, 0) as int) + int(sign), 0)


func _insert(s: Dictionary) -> void:
	# `_ship_before(shipments[mid], s)` with the time and id of `s` read once.
	var ts := _event_t(s)
	var ids := s["id"] as int
	var lo := 0
	var hi := shipments.size()
	while lo < hi:
		var mid := (lo + hi) >> 1
		var m := shipments[mid]
		var tm := _event_t(m)
		if tm < ts or (tm == ts and (m["id"] as int) < ids):
			lo = mid + 1
		else:
			hi = mid
	shipments.insert(lo, s)


func _run_events(sim: FactionSim, now: float) -> void:
	var tu := Tuning.g()
	while not shipments.is_empty():
		var s := shipments[0]
		var et := _event_t(s)
		if et > now:
			return
		shipments.remove_at(0)
		var route := s["route"] as Array[int]
		var k := s["hop"] as int
		if not (s.get("in", true) as bool):
			# Enters route[k]: a system at war with the owner seizes the goods, else the risk roll is made.
			if _hostile(sim, s["owner"] as String, route[k]):
				_finish_loss(s, "blockade", et)
				continue
			s["roll"] = _roll(sim, s["id"] as int, k, route[k])
			s["in"] = true
			_insert(s)
			continue
		if s.get("roll", false) as bool:
			_finish_loss(s, "pirates", et)
			continue
		if k >= route.size() - 1:
			_arrive(s)
			continue
		var leave := s["leave"] as float
		var enter := leave + _galaxy.distance_ly(route[k], route[k + 1]) * tu.econ_s_per_ly
		s["hop"] = k + 1
		s["enter"] = enter
		s["leave"] = enter + (tu.econ_dwell_s if k + 1 < route.size() - 1 else 0.5 * tu.econ_dwell_s)
		s["in"] = false
		s["roll"] = false
		_flow_add(route[k], route[k + 1], s["item"] as String, s["units"] as float, 0.0, leave)
		_insert(s)


func _arrive(s: Dictionary) -> void:
	_book(s, -1.0)
	var sid := s["to_sid"] as int
	var item := s["item"] as String
	if s.has("base") and (s.get("side", "") as String) == "buy":
		# Bought for a base: the goods leave the economy into the base's storage (the credits went at dispatch).
		_traded[(_idx[item] as int)] -= s["units"] as float
		_pickup(s["base"] as String, item, s["units"] as float, 0, s["id"] as int)
		# What the load cost: the base is paid back for what finds no room (`WorldDirector`).
		var row := (_pickups[s["base"] as String] as Array).back() as Dictionary
		row["paid"] = s.get("credits", 0) as int
		return
	if s.has("base"):
		_pickup(s["base"] as String, item, 0.0, s.get("credits", 0) as int, s["id"] as int)
	var stock_d := (site_state.get(sid, {}) as Dictionary).get("stock", {}) as Dictionary
	if stock_d.has(item):
		var v := (stock_d[item] as float) + (s["units"] as float)
		if Tuning.g().econ_arrival_cap and sites.has(sid):
			var cap := (sites[sid] as EconSiteDef).caps[item] as float
			if v > cap:
				_lost[(_idx[item] as int)] += v - cap   # ES1: the line filled the room while the load was in flight
				v = cap
		stock_d[item] = v
	else:
		_lost[(_idx[item] as int)] += s["units"] as float   # the site is gone: the goods are written off


## True when `sys` belongs to a faction at war with the shipment's owner. Independent and player shipments (owner "" or a
## base id) are never blockaded, and a system nobody owns blocks nobody.
func _hostile(sim: FactionSim, owner_id: String, sys: int) -> bool:
	if not lab_mod.is_empty() and (lab_mod.get("blocked", {}) as Dictionary).has(sys):
		return true
	if not _faction_owner(owner_id):
		return false
	var o := sim.owner(sys)
	if o == "" or o == owner_id:
		return false
	if not _in_step:
		return sim.at_war(owner_id, o)
	var m: Variant = _war_memo.get(owner_id)
	if m == null:
		m = {}
		_war_memo[owner_id] = m
	var w: Variant = (m as Dictionary).get(o)
	if w == null:
		w = sim.at_war(owner_id, o)
		(m as Dictionary)[o] = w
	return w as bool


func _faction_owner(owner_id: String) -> bool:
	if owner_id == "":
		return false
	if not _is_faction.has(owner_id):
		_is_faction[owner_id] = Factions.get_def(owner_id) != null
	return _is_faction[owner_id] as bool


## True when the shipment of `owner_id` along `path` (producer first) is blocked. The lab's closed systems (`lab_mod` "blocked") count from the first
## system, the producer's own: a producer inside a closed ring no longer exports (docs/plan-spiral.md; it used to count from the second). The war part
## starts at the second system: a producer's own system is never hostile to its owner.
func _path_blocked(sim: FactionSim, owner_id: String, path: Array[int]) -> bool:
	if not lab_mod.is_empty():
		var lab_blocked := lab_mod.get("blocked", {}) as Dictionary
		for i in path.size():
			if lab_blocked.has(path[i]):
				return true
	if not _faction_owner(owner_id):
		return false
	for i in range(1, path.size()):
		if _hostile(sim, owner_id, path[i]):
			return true
	return false


# --- risk (Decision 4) -----------------------------------------------------------------------------

func _draw(id: int, hop: int) -> float:
	return Galaxy.make_rng(Galaxy.mix(Galaxy.mix(Galaxy.mix(_galaxy.seed, SALT_ECON), id), hop)).randf()


## The loss probability of entering `sys` now: `econ_risk_base x pressure x (1 - 0.3 x control / 100)`, a garrison escort
## cuts it by up to 70 % (the system owner's garrison power there against 6).
func risk_at(sim: FactionSim, sys: int) -> float:
	var tu := Tuning.g()
	if tu.econ_risk_base <= 0.0:
		return 0.0
	var rec := sim.record(sys)
	var control := rec.control if rec != null else 100.0
	var p := tu.econ_risk_base * _pressure(sim, sys) * (1.0 - 0.3 * control / 100.0)
	var fs := sim.faction_state(sim.owner(sys))
	if fs != null:
		p *= 1.0 - 0.7 * minf(1.0, (fs.garrison.get(sys, 0.0) as float) / 6.0)
	if not lab_mod.is_empty():
		p *= (lab_mod.get("risk_mult", {}) as Dictionary).get(sys, 1.0) as float
	return p


## 1 baseline, 3 with an up nest in or next to the system, 1.5 two hops from one, 5 during a warned or active pirate raid
## there, 2 during a border attack (the largest applies).
func _pressure(sim: FactionSim, sys: int) -> float:
	var p := 1.0
	if not _nests_up.is_empty():
		if _nests_up.has(sys):
			p = 3.0
		else:
			for a in sim.adjacent(sys):
				if _nests_up.has(a):
					p = 3.0
					break
			if p < 3.0:
				for a in sim.adjacent(sys):
					for b in sim.adjacent(a):
						if _nests_up.has(b):
							p = 1.5
	for e in sim.events:
		if e.target != sys or e.phase == SimEvent.Phase.PLANNED or e.phase == SimEvent.Phase.DONE:
			continue
		if e.kind == SimEvent.Kind.PIRATE_RAID:
			p = maxf(p, 5.0)
		elif e.kind == SimEvent.Kind.BORDER_ATTACK:
			p = maxf(p, 2.0)
	return p


func _roll(sim: FactionSim, id: int, hop: int, sys: int) -> bool:
	return _draw(id, hop) < risk_at(sim, sys)


## The risk roll of shipment `id` at hop `hop`: the stored result for the hop it entered last, false for any other hop
## (the draw itself is `Galaxy.mix`-seeded per shipment and hop and nothing else).
func roll_at(id: int, hop: int) -> bool:
	for s in shipments:
		if (s["id"] as int) == id:
			return (s["hop"] as int) == hop and (s.get("in", false) as bool) and (s.get("roll", false) as bool)
	return false


# --- losses -------------------------------------------------------------------------------------------

## Removes a shipment as lost: the goods are written off, a pirate loss adds `units x BASE_PRICE x econ_loot_share` to the
## nearest up nest's `loot_value`, the lane's `lost_h` grows, and the loss is reported by the next step's "losses".
## `owner_id` is "" unless `cause` is "player".
func lose_shipment(id: int, cause: String, _owner_id: String) -> void:
	for i in shipments.size():
		if (shipments[i]["id"] as int) == id:
			var s := shipments[i]
			shipments.remove_at(i)
			_finish_loss(s, cause, t)
			return


## A live freighter survived the hop whose risk roll said "loss" (`WorldDirector`, docs/plan-economy.md Decision 6): the roll
## is cleared, so the shipment goes on instead of being lost at the end of the hop. Only fighting changes an outcome.
func spare_shipment(id: int) -> void:
	for s in shipments:
		if (s["id"] as int) == id:
			s["roll"] = false
			return


func _finish_loss(s: Dictionary, cause: String, at: float) -> void:
	_book(s, -1.0)
	var route := s["route"] as Array[int]
	var k := clampi(s["hop"] as int, 0, route.size() - 1)
	var entered := s.get("in", true) as bool
	var sid := route[k] if (entered or cause == "blockade") else route[maxi(k - 1, 0)]
	var item := s["item"] as String
	var units := s["units"] as float
	var idx := (_idx[item] as int)
	if idx >= 0:
		_lost[idx] += units
	if k > 0:
		_flow_add(route[k - 1], route[k], item, 0.0, units, at)
	if cause == "pirates":
		_add_loot(sid, item, units)
	var owner_id := s["owner"] as String
	var base_id := owner_id if (owner_id != "" and Factions.get_def(owner_id) == null) else ""
	_pending_losses.append({"id": s["id"] as int, "sid": sid, "item": item, "units": units, "cause": cause, "base_id": base_id})


func _add_loot(sid: int, item: String, units: float) -> void:
	var best := -1
	var best_d := 1.0e18
	for n: int in _nests_up:
		var dd := _galaxy.distance_ly(sid, n)
		if dd < best_d or (dd == best_d and n < best):
			best = n
			best_d = dd
	if best < 0:
		return
	loot_value[best] = (loot_value.get(best, 0.0) as float) + units * (Economy.BASE_PRICE.get(item, 0.0) as float) * Tuning.g().econ_loot_share


# --- production (Decision 3) -------------------------------------------------------------------------

## Closed-form step of one site from its last step to `now`: crew eats first (crew = taken / needed), then every line at
## `crew x hp`, limited by its inputs and by the room under the cap, then the other eats (habitat, yard) at `hp`.
func _step_site(sid: int, now: float, hp: float) -> void:
	var d := sites[sid] as EconSiteDef
	var st := site_state[sid] as Dictionary
	var t0 := st["t"] as float
	var dt := now - t0
	if dt <= 0.0:
		return
	st["t"] = now
	var dt_h := dt / HOUR_S
	var stock_d := st["stock"] as Dictionary
	var unmet := st["unmet"] as Dictionary
	var made_b := st["made_v"] as Array
	var full_b := st["full_v"] as Array
	var nom_b := st["nominal_v"] as Array
	var b1 := floori(now / BUCKET_S)
	var b0 := floori(t0 / BUCKET_S)
	for b in range(maxi(b0 + 1, b1 - BUCKETS + 1), b1 + 1):
		made_b[b % BUCKETS] = 0.0
		full_b[b % BUCKETS] = 0.0
		nom_b[b % BUCKETS] = 0.0
	if floori(now / HOUR_S) != floori(t0 / HOUR_S):
		unmet.clear()
	var bi := b1 % BUCKETS
	var crew := 1.0
	var restock := Tuning.g().econ_restock_h
	if restock > 0.0 and d.targets.has(Economy.SUPPLIES):
		var si := _idx[Economy.SUPPLIES] as int
		var have_s := stock_d.get(Economy.SUPPLIES, 0.0) as float
		var add := minf(restock * dt_h, maxf(Tuning.g().econ_short_frac * (d.targets[Economy.SUPPLIES] as float) - have_s, 0.0))
		if add > 0.0:
			stock_d[Economy.SUPPLIES] = have_s + add
			_made[si] += add
	if d.crew_h > 0.0:
		var need := d.crew_h * dt_h
		var have := stock_d.get(Economy.SUPPLIES, 0.0) as float
		var taken := minf(have, need)
		stock_d[Economy.SUPPLIES] = have - taken
		_used[(_idx[Economy.SUPPLIES] as int)] += taken
		crew = taken / need
		if taken < need:
			unmet[Economy.SUPPLIES] = (unmet.get(Economy.SUPPLIES, 0.0) as float) + need - taken
	_crew[sid] = crew
	for l in d.lines:
		var item := l["item"] as String
		var price := Economy.BASE_PRICE[item] as float
		var nominal := (l["rate_h"] as float) * hp * dt_h
		var limit := nominal * crew
		var inputs := l["in"] as Dictionary
		for k: String in inputs:
			limit = minf(limit, (stock_d.get(k, 0.0) as float) / (inputs[k] as float))
		limit = maxf(limit, 0.0)
		var room := maxf((d.caps[item] as float) - (stock_d[item] as float), 0.0)
		var runs := minf(limit, room)
		if runs > 0.0:
			for k: String in inputs:
				var take := runs * (inputs[k] as float)
				stock_d[k] = maxf((stock_d[k] as float) - take, 0.0)
				_used[(_idx[k] as int)] += take
			stock_d[item] = (stock_d[item] as float) + runs
			_made[(_idx[item] as int)] += runs
		var li := _idx[item] as int
		_full_u[li] += limit - runs
		_nom_u[li] += nominal
		nom_b[bi] = (nom_b[bi] as float) + nominal * price
		made_b[bi] = (made_b[bi] as float) + runs * price
		full_b[bi] = (full_b[bi] as float) + (limit - runs) * price
	for item: String in d.eats:
		var need := (d.eats[item] as float) * hp * dt_h
		var have := stock_d.get(item, 0.0) as float
		var taken := minf(have, need)
		stock_d[item] = have - taken
		_used[(_idx[item] as int)] += taken
		if taken < need:
			unmet[item] = (unmet.get(item, 0.0) as float) + need - taken
	var tau := Tuning.g().econ_sink_tau_h
	if tau > 0.0:
		# Off-map sink (lab candidate): the part of the stock above the cap (x `econ_sink_floor`) decays exponentially, booked as used.
		var keep := exp(-dt_h / tau)
		var floor_f := Tuning.g().econ_sink_floor
		for item: String in d.caps:
			var have := stock_d.get(item, 0.0) as float
			var over := have - (d.caps[item] as float) * floor_f
			if over > 0.0:
				var drain := over * (1.0 - keep)
				stock_d[item] = have - drain
				_used[(_idx[item] as int)] += drain
				_sunk[(_idx[item] as int)] += drain
	_after_step(sid, d, stock_d)


## Crew factor of the site's last step (1.0 when fully fed or never stepped).
func crew(sid: int) -> float:
	return _crew.get(sid, 1.0) as float


## After a step: shortage changes (stock under `econ_short_frac` of target) and the spare flags of made items.
func _after_step(sid: int, d: EconSiteDef, stock_d: Dictionary) -> void:
	var frac := Tuning.g().econ_short_frac
	for item: String in d.targets:
		var k := _key(sid, _idx[item] as int)
		var short := (stock_d[item] as float) < frac * (d.targets[item] as float)
		if (_short.get(k, false) as bool) != short:
			_short[k] = short
			_tick_short.append({"sid": sid, "item": item, "short": short})


## True while the producer holds a shipment's worth above its target: the cheap pre-filter of the dispatch scan. Computed
## from the stock on demand (never cached), so a loaded economy decides like the continuing one.
func _is_spare(sid: int, item: String) -> bool:
	return _is_spare_k(sid, _key(sid, _idx[item] as int), item, Tuning.g())


## `_is_spare` with the key (sid, item index) and the tuning in hand, for the dispatch and serve loops. The expression is the
## definition's: `stock - target >= load` (or `>= econ_load_floor` with `econ_spare_partial`).
func _is_spare_k(sid: int, k: int, item: String, tu: Tuning) -> bool:
	var tg: Variant = _sp_tgt.get(k)
	if tg == null:
		return false
	var spare := (((site_state[sid] as Dictionary)["stock"] as Dictionary)[item] as float) - (tg as float)
	if tu.econ_spare_partial:
		return spare >= tu.econ_load_floor
	return spare >= (_sp_load[k] as float)


# --- dispatch (Decision 4) -----------------------------------------------------------------------------

## Dispatch of the sites stepped this tick. The priority (lowest (stock + inbound) / target first) ranks only these
## stepped sites (about N / econ_stride of the galaxy), not the whole galaxy, and a stepped site without cached routes waits
## for its next step while the 1-BFS-per-tick budget is spent: Decision 3's order and Decision 4's priority hold locally
## (docs/decisions.md, E1 review fixes).
func _dispatch(sim: FactionSim, now: float, stepped: Array[int], tu: Tuning) -> void:
	var honest := tu.econ_blocked_v2
	if shipments.size() >= tu.econ_max_shipments and not honest:
		return
	var cands: Array[Array] = []
	var partial := tu.econ_spare_partial
	var lfloor := tu.econ_load_floor
	for c in stepped:
		var routes := _routes_of(sim, c, tu)
		if routes.is_empty():
			continue
		var d := sites[c] as EconSiteDef
		for item: String in _needs[c] as Array[String]:
			var idx := _idx[item] as int
			var tgt := d.targets[item] as float
			var have := stock(c, item) + (_inbound.get(_key(c, idx), 0.0) as float)
			if honest:
				# ES1 (`econ_blocked_v2`, plan-economy Decision 4): the flag of a need below target says whether every route of it is blocked,
				# looked at every step and over the rows of all producers, spare or not; at or above target there is nothing to be blocked.
				if have >= tgt:
					_blocked_route.erase(_key(c, idx))
				else:
					_blocked_route[_key(c, idx)] = _all_blocked(sim, routes[item] as Array)
			if have >= tgt:
				continue
			# cd[4]: the row of the first spare producer; the rows before it are not spare now and stay so (launches only lower stock).
			# `_is_spare_k` written out (the scan is the hot loop of the defaults arm: about 40 rows a tick); the expression is the definition's.
			var rows := routes[item] as Array
			var queued := false
			for ri in rows.size():
				var rp := (rows[ri] as Dictionary)["p"] as int
				var rk := rp * 16 + idx
				var tg: Variant = _sp_tgt.get(rk)
				if tg == null:
					continue
				var sp := (((site_state[rp] as Dictionary)["stock"] as Dictionary)[item] as float) - (tg as float)
				if (sp >= lfloor) if partial else (sp >= (_sp_load[rk] as float)):
					cands.append([have / tgt, c, idx, have, ri])
					queued = true
					break
			if not queued and tu.econ_detour and have < tu.econ_detour_frac * tgt and _any_blocked(sim, routes[item] as Array):
				# Detour candidate: no cached row is spare, so the scan in `_try_dispatch` starts at row 0 and finds none; `_detour` follows.
				cands.append([have / tgt, c, idx, have, 0])
	if cands.is_empty() or shipments.size() >= tu.econ_max_shipments:
		return
	cands.sort_custom(_cand_before)
	for cd in cands:
		if shipments.size() >= tu.econ_max_shipments:
			return
		_try_dispatch(sim, now, cd, tu)


static func _cand_before(a: Array, b: Array) -> bool:
	if a[0] != b[0]:
		return (a[0] as float) < (b[0] as float)
	if a[1] != b[1]:
		return (a[1] as int) < (b[1] as int)
	return (a[2] as int) < (b[2] as int)


func _routes_of(sim: FactionSim, c: int, tu: Tuning) -> Dictionary:
	if _route_cache.has(c):
		return _route_cache[c] as Dictionary
	if _builds_left <= 0:
		return {}
	if tu.econ_route_spread > 0 and tu.econ_routes_v2 and not (_needs.get(c, []) as Array[String]).is_empty():
		return {}   # a consumer with needs gets its rows from `_restore_spread` only: no search outside the budget
	_builds_left -= 1
	return _build_routes(sim, c, tu)


func _build_routes(sim: FactionSim, c: int, tu: Tuning) -> Dictionary:
	var memo_v: Variant = _rows_memo.get(c)
	if memo_v == null:
		memo_v = {}
		_rows_memo[c] = memo_v
	var memo := memo_v as Dictionary
	var hops := tu.econ_route_hops
	var searched := false
	var out := {}
	for item: String in _needs.get(c, []) as Array[String]:
		var prods := _producers[item] as Array[int]
		var reach := tu.econ_suppliers
		if tu.econ_supplier_mode == 1:
			reach = prods.size()
		var m: Variant = memo.get(item)
		if m != null and ((m as Array)[1] as int) == hops and ((m as Array)[2] as int) == reach and ((m as Array)[0] as Array[int]) == prods:
			out[item] = (m as Array)[3]
			continue
		if not searched:
			_router.bfs(sim, c, hops)
			route_searches += 1
			searched = true
		var rows: Array[Dictionary] = []
		for p in _router.pick(prods, reach, c):
			rows.append({"p": p, "path": _router.path_from(p)})
		out[item] = rows
		memo[item] = [prods.duplicate(), hops, reach, rows]
	var old := _route_cache.get(c, {}) as Dictionary
	if _pending_old.has(c):
		old = _pending_old[c] as Dictionary
		_pending_old.erase(c)
	_route_cache[c] = out
	# The reverse index: c leaves the lists of the (producer, item) pairs it no longer has and joins the new ones; the lists stay sorted
	# sets, as the drop-append-sort of a fresh build leaves them. An item whose rows are the very same array as before, with c already
	# entered, keeps its lists as they are.
	var reg := tu.econ_serve_v2 and _served_reg.has(c)
	var fresh := {}
	if tu.econ_serve_v2:
		for item: String in out:
			if reg and is_same(old.get(item), out[item]):
				continue
			var idx := _idx[item] as int
			for row: Dictionary in out[item] as Array:
				fresh[_key(row["p"] as int, idx)] = true
	if not _served_by.is_empty():
		for item: String in old:
			if reg and is_same(old[item], out.get(item)):
				continue
			var idx := _idx[item] as int
			for row: Dictionary in old[item] as Array:
				var key := _key(row["p"] as int, idx)
				if not fresh.has(key) and _served_by.has(key):
					(_served_by[key] as Array[int]).erase(c)
	for key: int in fresh:
		if not _served_by.has(key):
			_served_by[key] = [] as Array[int]
			_serve_items.erase(key >> 4)
		var list := _served_by[key] as Array[int]
		var at := list.bsearch(c)
		if at < list.size() and list[at] == c:
			continue
		list.insert(at, c)
	if tu.econ_serve_v2:
		_served_reg[c] = true
	else:
		_served_reg.erase(c)
	return out


## Drops the cached route entry of a consumer (or the one a flip set aside for its rebuild) and its place in the reverse index.
func _drop_routes(c: int) -> void:
	var old := _route_cache.get(c, {}) as Dictionary
	if _pending_old.has(c):
		old = _pending_old[c] as Dictionary
		_pending_old.erase(c)
	_route_cache.erase(c)
	_served_reg.erase(c)
	if _served_by.is_empty():
		return
	for item: String in old:
		var idx := _idx[item] as int
		for row: Dictionary in old[item] as Array:
			var key := _key(row["p"] as int, idx)
			if _served_by.has(key):
				(_served_by[key] as Array[int]).erase(c)


func _try_dispatch(sim: FactionSim, now: float, cd: Array, tu: Tuning) -> void:
	var c := cd[1] as int
	var idx := cd[2] as int
	var item := Economy.ITEMS[idx]
	var rows := (_route_cache[c] as Dictionary)[item] as Array
	var dc := sites[c] as EconSiteDef
	var room := (dc.caps[item] as float) - (cd[3] as float)
	var open := 0
	var looked := 0
	var launched := false
	for ri in range(cd[4] as int, rows.size()):
		var row := rows[ri] as Dictionary
		var p := row["p"] as int
		if not _is_spare_k(p, p * 16 + idx, item, tu):
			continue
		looked += 1
		var dp := sites[p] as EconSiteDef
		var path := row["path"] as Array[int]
		if _path_blocked(sim, dp.owner, path):
			continue
		open += 1
		var spare := stock(p, item) - (dp.targets[item] as float)
		if (not tu.econ_spare_partial and spare < (dp.loads[item] as float)) or (_outbound.get(p, 0) as int) >= _dock_slots(dp, tu):
			continue
		var units := minf(minf(tu.econ_load, spare), room)
		if tu.econ_fill_h > 0.0:
			units = minf(units, _fill_limit(c, idx, dc.targets[item] as float, cd[3] as float, tu))
		if tu.econ_spare_partial:
			units = minf(units, (dc.targets[item] as float) - (cd[3] as float))
		if units < tu.econ_load_floor:
			continue
		_launch(p, c, item, units, path, now, tu)
		launched = true
		break
	if looked > 0 and not tu.econ_blocked_v2:
		_blocked_route[_key(c, idx)] = open == 0
	if not launched and tu.econ_detour and _any_blocked(sim, rows):
		_detour(sim, c, idx, cd[3] as float, rows, now, tu)


## Steel plan step 9 (`econ_detour`), by producer owner (docs/plan-spiral.md): consumer `c` is below target, a route of it is blocked, and its cached suppliers
## sent nothing. The cache holds the shortest path of every producer in reach (`econ_supplier_mode` 1), blocked or not. This takes the producers of the
## blocked rows that have a spare load, groups them by owner, and for each owner searches from `c` around the systems that are hostile to THAT owner
## (`bfs_avoid`, within `econ_route_hops`). Owners go in sorted order; in a group the nearest producer that passes the checks wins (ties to the lower sid,
## `EconRoutes.pick`); across owners the shortest path wins (ties to the lower sid). One load of that producer goes out along the path around, sized like a
## cached supplier's (`econ_load`, spare, room, fill limit, load floor); dock slots and the final `_path_blocked` check with the sender's owner hold.
##
## Why by producer owner: a shipment is blocked by the war of the faction that sends it (`_path_blocked(owner_p, path)`). The first version searched around
## the systems hostile to the CONSUMER's owner. For an independent consumer (owner "", most hubs of the spiral cases) `_hostile` is always false, so that
## search was the plain shortest path again and the final check threw it out: the knob could only steer around systems the lab closed.
## Producers on open rows are not candidates (their row is served by `_try_dispatch`).
func _detour(sim: FactionSim, c: int, idx: int, have: float, rows: Array, now: float, tu: Tuning) -> bool:
	var item := Economy.ITEMS[idx]
	var dc := sites[c] as EconSiteDef
	if have >= tu.econ_detour_frac * (dc.targets[item] as float) or _hostile(sim, dc.owner, c):
		return false
	var groups := {}
	for row: Dictionary in rows:
		var rp := row["p"] as int
		var rd := sites[rp] as EconSiteDef
		if not _path_blocked(sim, rd.owner, row["path"] as Array[int]) or not _is_spare(rp, item):
			continue
		if not groups.has(rd.owner):
			groups[rd.owner] = [] as Array[int]
		(groups[rd.owner] as Array[int]).append(rp)
	if groups.is_empty():
		return false
	var owners := groups.keys()
	owners.sort()
	var best_p := -1
	var best_path: Array[int] = []
	var best_units := 0.0
	for own: String in owners:
		var group := groups[own] as Array[int]
		group.sort()
		_detour_router.bfs_avoid(sim, c, tu.econ_route_hops, func(sys: int) -> bool: return _hostile(sim, own, sys))
		for p in _detour_router.pick(group, group.size(), c):
			var dp := sites[p] as EconSiteDef
			var spare := stock(p, item) - (dp.targets[item] as float)
			if (not tu.econ_spare_partial and spare < (dp.loads[item] as float)) or (_outbound.get(p, 0) as int) >= _dock_slots(dp, tu):
				continue
			var units := minf(minf(tu.econ_load, spare), (dc.caps[item] as float) - have)
			if tu.econ_fill_h > 0.0:
				units = minf(units, _fill_limit(c, idx, dc.targets[item] as float, have, tu))
			if tu.econ_spare_partial:
				units = minf(units, (dc.targets[item] as float) - have)
			if units < tu.econ_load_floor:
				continue
			var path := _detour_router.path_from(p)
			if path.size() < 2 or _path_blocked(sim, dp.owner, path):
				continue
			if best_p < 0 or path.size() < best_path.size() or (path.size() == best_path.size() and p < best_p):
				best_p = p
				best_path = path
				best_units = units
			break
	if best_p < 0:
		return false
	_launch(best_p, c, item, best_units, best_path, now, tu)
	detour_loads += 1
	return true


## Steel plan (`econ_fill_h` > 0): the most one NPC shipment may bring consumer `c` of item index `idx` that holds `have` (stock + inbound) against
## `tgt`: it fills the consumer to its threshold, `tgt + econ_fill_h x net use`, no further, but never less than the smallest load (`econ_load_floor`).
## Net use is what the site eats beyond what its own line makes, so a hub with a small deficit is not topped up by 75-150 units it needs 8-15 h to use.
func _fill_limit(c: int, idx: int, tgt: float, have: float, tu: Tuning) -> float:
	return maxf(tgt + tu.econ_fill_h * (_net_need.get(_key(c, idx), 0.0) as float) - have, tu.econ_load_floor)


## Takes `units` of `item` out of producer `p` and sends them to consumer `c` along `path`.
func _launch(p: int, c: int, item: String, units: float, path: Array[int], now: float, tu: Tuning) -> void:
	var stock_p := (site_state[p] as Dictionary)["stock"] as Dictionary
	stock_p[item] = (stock_p[item] as float) - units
	var s := {"id": next_id, "item": item, "units": units, "owner": (sites[p] as EconSiteDef).owner, "from_sid": p, "to_sid": c,
		"route": path, "hop": 0, "enter": now, "leave": now + tu.econ_dwell_s, "in": true, "roll": false}
	next_id += 1
	_insert(s)
	_book(s, 1.0)
	_flow_add(path[0], path[1], item, units, 0.0, now + tu.econ_dwell_s)


## ES1 (`econ_serve_v2`, plan step 8): after the consumer-driven dispatch, every stepped producer with a spare load and a free dock slot
## serves, per item, the consumer on its reverse-index list with the lowest (stock + inbound) / target below 1.0 (ties to the lower sid):
## one load per (producer, item) per step. Consumers that make the item themselves are skipped (they cost the cap in the first try), and so
## are consumers whose path to the producer is blockaded. Fairness the first-come stride order of `_dispatch` does not give.
func _serve(sim: FactionSim, now: float, stepped: Array[int], tu: Tuning) -> void:
	var spread := tu.econ_route_spread > 0 and tu.econ_routes_v2 and not _cache_pending.is_empty()   # only a queued consumer can lack its rows: no lookup on the other ticks
	for p in stepped:
		var dp := sites.get(p) as EconSiteDef
		if dp == null:
			continue
		var live_v: Variant = _serve_items.get(p)
		if live_v == null:
			var built := PackedInt32Array()
			for i in Economy.ITEMS.size():
				if _served_by.has(_key(p, i)):
					built.append(i)
			_serve_items[p] = built
			live_v = built
		for idx in live_v as PackedInt32Array:
			if shipments.size() >= tu.econ_max_shipments:
				return
			var key := _key(p, idx)
			var list := _served_by[key] as Array[int]
			if list.is_empty():
				continue
			if (_outbound.get(p, 0) as int) >= _dock_slots(dp, tu):
				break
			var item := Economy.ITEMS[idx]
			if not _is_spare_k(p, key, item, tu):
				continue
			var spare := stock(p, item) - (dp.targets[item] as float)
			var best := -1
			var best_r := 1.0
			var best_path: Array[int] = []
			var best_units := 0.0
			for c in list:
				var tc_v: Variant = _cons_tc.get(c * 16 + idx)
				if tc_v == null or (spread and not _route_cache.has(c)):
					continue   # (a consumer waiting for its rebuild after a flip has no rows to serve along)
				var tc := tc_v as PackedFloat64Array
				var have := (((site_state[c] as Dictionary)["stock"] as Dictionary).get(item, 0.0) as float) + (_inbound.get(c * 16 + idx, 0.0) as float)
				var tgt := tc[0]
				var r := have / tgt
				if r >= best_r:
					continue
				var units := minf(minf(tu.econ_load, spare), tc[1] - have)
				if tu.econ_fill_h > 0.0:
					units = minf(units, _fill_limit(c, idx, tgt, have, tu))
				if tu.econ_spare_partial:
					units = minf(units, tgt - have)
				if units < tu.econ_load_floor:
					continue
				var path: Array[int] = []
				for row: Dictionary in (_route_cache[c] as Dictionary)[item] as Array:
					if (row["p"] as int) == p:
						path = row["path"] as Array[int]
						break
				if path.size() < 2 or _path_blocked(sim, dp.owner, path):
					continue
				best = c
				best_r = r
				best_path = path
				best_units = units
			if best >= 0:
				_launch(p, best, item, best_units, best_path, now, tu)


## True when the need has routes and every one of them passes a system of an enemy of its producer's owner (or a lab blockade).
func _all_blocked(sim: FactionSim, rows: Array) -> bool:
	if rows.is_empty():
		return false
	for row: Dictionary in rows:
		if not _path_blocked(sim, (sites[row["p"] as int] as EconSiteDef).owner, row["path"] as Array[int]):
			return false
	return true


## True when at least one of the rows passes a blocked system (a lab blockade or an enemy's system on its producer's side).
func _any_blocked(sim: FactionSim, rows: Array) -> bool:
	for row: Dictionary in rows:
		if _path_blocked(sim, (sites[row["p"] as int] as EconSiteDef).owner, row["path"] as Array[int]):
			return true
	return false


## Simultaneous shipments a producer may have out: its stations (at least one); mines and posts at least `econ_slots_min`.
static func _dock_slots(d: EconSiteDef, tu: Tuning) -> int:
	if d.kind == "mine" or d.kind == "post":
		return maxi(d.slots, maxi(tu.econ_slots_min, 1))
	return maxi(d.slots, 1)


# --- flows ---------------------------------------------------------------------------------------------

func _flow_add(a: int, b: int, item: String, units: float, lost: float, at: float) -> void:
	var lo := mini(a, b)
	var hi := maxi(a, b)
	var idx := (_idx[item] as int)
	var k := _key(lo * 1000 + hi, idx)
	var e := _flow.get(k, {}) as Dictionary
	if e.is_empty():
		var u := PackedFloat64Array()
		u.resize(BUCKETS)
		var l := PackedFloat64Array()
		l.resize(BUCKETS)
		var stamp := PackedInt64Array()
		stamp.resize(BUCKETS)
		stamp.fill(-1000000)
		e = {"a": lo, "b": hi, "i": idx, "u": u, "l": l, "s": stamp}
		_flow[k] = e
	var bk := floori(at / BUCKET_S)
	var slot := bk % BUCKETS
	# Packed arrays are values: take them out of the entry, change them, put them back.
	var stamps := e["s"] as PackedInt64Array
	var us := e["u"] as PackedFloat64Array
	var ls := e["l"] as PackedFloat64Array
	if stamps[slot] != bk:
		stamps[slot] = bk
		us[slot] = 0.0
		ls[slot] = 0.0
	us[slot] += units
	ls[slot] += lost
	e["s"] = stamps
	e["u"] = us
	e["l"] = ls


## The last game hour's traffic per lane and item, sorted by lane then item (units entered into the lane and units lost on
## it within the last six 10-minute buckets).
func flows() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var cur := floori(t / BUCKET_S)
	var keys: Array = _flow.keys()
	keys.sort()
	for k: int in keys:
		var e := _flow[k] as Dictionary
		var u := 0.0
		var l := 0.0
		var stamps := e["s"] as PackedInt64Array
		for i in BUCKETS:
			if stamps[i] > cur - BUCKETS and stamps[i] <= cur:
				u += (e["u"] as PackedFloat64Array)[i]
				l += (e["l"] as PackedFloat64Array)[i]
		if u > 0.0 or l > 0.0:
			out.append({"a": e["a"] as int, "b": e["b"] as int, "item": Economy.ITEMS[e["i"] as int], "units_h": u, "lost_h": l})
	return out


## The first step after the economy sat idle (`FactionSim.econ_tick`, S12): when the world clock is more than `STALE_S` ahead of
## `t`, every stored time moves by the gap, so the sites keep the stock they hold and no site step spans the idle time (a
## closed-form step over hours would book hours of production and eating at once). Returns true when it moved. Never a cap on
## `dt`: stepping closed form over a long dt stays normal (stride, `debug_advance`) and a cap would move `MAIN_HASH_2H`.
func rebase(now: float) -> bool:
	var gap := now - t
	if gap <= STALE_S:
		return false
	shift(gap)
	return true


## The world clock jumped by `dt` seconds (`WorldDirector._sync`, a resumed resting world): every stored time moves.
func shift(dt: float) -> void:
	t += dt
	for sid: int in site_state:
		var st := site_state[sid] as Dictionary
		st["t"] = (st["t"] as float) + dt
	for s in shipments:
		for k: String in SHIPMENT_TIME_KEYS:
			if s.has(k):
				s[k] = (s[k] as float) + dt
	var nb := roundi(dt / BUCKET_S)
	for k: int in _flow:
		var fe := _flow[k] as Dictionary
		var stamps := fe["s"] as PackedInt64Array
		for i in BUCKETS:
			stamps[i] += nb
		fe["s"] = stamps


# --- queries ----------------------------------------------------------------------------------------

func stock(sid: int, item: String) -> float:
	var st: Variant = site_state.get(sid)
	if st == null:
		return 0.0
	var sd: Variant = (st as Dictionary).get("stock")
	if sd == null:
		return 0.0
	return (sd as Dictionary).get(item, 0.0) as float


func target(sid: int, item: String) -> float:
	var d := sites.get(sid) as EconSiteDef
	return (d.targets.get(item, 0.0) as float) if d != null else 0.0


## Items below `econ_short_frac` of their target, in `Economy.ITEMS` order.
func short_items(sid: int) -> PackedStringArray:
	var out := PackedStringArray()
	var d := sites.get(sid) as EconSiteDef
	if d == null:
		return out
	var frac := Tuning.g().econ_short_frac
	for it in d.items():
		if stock(sid, it) < frac * (d.targets[it] as float):
			out.append(it)
	return out


## True when the site's line for `item` is held up (its output is at the cap, or one of its inputs is empty), or when the
## site needs `item` from outside and every route it has for it is blockaded (Decision 4; the look of its last dispatch).
func is_blocked(sid: int, item: String) -> bool:
	var d := sites.get(sid) as EconSiteDef
	if d == null:
		return false
	var l := d.line_of(item)
	if l.is_empty():
		return (_blocked_route.get(_key(sid, Economy.ITEMS.find(item)), false)) as bool
	if stock(sid, item) >= (d.caps.get(item, 0.0) as float):
		return true
	for k: String in l["in"] as Dictionary:
		if stock(sid, k) <= 0.0:
			return true
	return false


## Production index of the last game hour (Decision 5): `(made_v + full_v) / nominal_v`, 0..1, 1.0 for a site without lines
## or before any counter ran. Output that could not be made because the output was at its cap counts as made: the index
## measures starvation (missing inputs, a hungry crew), not oversupply. The consumer (E3) applies the 0.5 floor.
func production_index(sid: int) -> float:
	var st := site_state.get(sid, {}) as Dictionary
	var nominal := 0.0
	var made := 0.0
	for v: Variant in st.get("nominal_v", []) as Array:
		nominal += v as float
	for v: Variant in st.get("made_v", []) as Array:
		made += v as float
	for v: Variant in st.get("full_v", []) as Array:
		made += v as float
	return clampf(made / nominal, 0.0, 1.0) if nominal > 0.0 else 1.0


## A player (or a command on his behalf) sold (+) or bought (-) `units` at the site; the single write path for site
## stock (`Market.apply`, E2). `owner_id` is logged by the caller only: stock is world state. Items the site does not
## hold are ignored.
func trade(sid: int, item: String, units: float, _owner_id: String) -> void:
	var st := site_state.get(sid, {}) as Dictionary
	var stock_d := st.get("stock", {}) as Dictionary
	if not stock_d.has(item):
		return
	var was := stock_d[item] as float
	if units > 0.0 and Tuning.g().econ_site_cap_trade:
		var d := sites.get(sid) as EconSiteDef
		if d != null and d.caps.has(item):
			units = minf(units, maxf((d.caps[item] as float) - was, 0.0))
	stock_d[item] = maxf(was + units, 0.0)
	_traded[Economy.ITEMS.find(item)] += (stock_d[item] as float) - was


## Replaces the standing orders of `base_id` ({item: {"side", "units", "price"}}). Rows with an unknown item or side are
## dropped, numbers clamped (units >= 0, price >= 0); no rows left erases the base.
func set_orders(base_id: String, orders_of_base: Dictionary) -> void:
	var clean := {}
	for it: Variant in orders_of_base:
		var row: Variant = orders_of_base[it]
		if not (it is String) or not (row is Dictionary) or not Economy.ITEMS.has(it as String):
			continue
		var side := str((row as Dictionary).get("side", ""))
		if side != "sell" and side != "buy":
			continue
		clean[it] = {"side": side, "units": maxf(((row as Dictionary).get("units", 0.0) as float), 0.0),
			"price": maxi(((row as Dictionary).get("price", 0) as int), 0)}
	if clean.is_empty():
		orders.erase(base_id)
	else:
		orders[base_id] = clean


## Price per unit a port pays or charges at site `sid` before the fee: base price x the stock response of the market
## (`stock_resp`, 0.6..1.6), node-free (the market's ring and shortage terms need the world state). The dock (`Market._mid_at`)
## uses the same response, so the dock and the port quote the same price.
func site_price(sid: int, item: String) -> float:
	var d := sites.get(sid) as EconSiteDef
	var base := Economy.BASE_PRICE.get(item, 0.0) as float
	if d == null or not d.targets.has(item):
		return base
	return base * stock_resp(d, item, d.targets[item] as float, stock(sid, item))


## The stock response of a price (a factor 0.6..1.6) for a row a site holds: `target` and `stock` in units, `d` the site (its lines say whether it
## makes or eats `item`). Off (`econ_price_v2` false): exactly `clampf(sqrt(target / maxf(stock, 1.0)), 0.6, 1.6)`, the same float operations as before.
## On: in a working economy consumers sit at their target and producers at target + load, so the reference of a producer is target + load, and a
## consumer's price (the site eats the item and does not make it) is raised by `econ_price_premium`. Without that delivered-price premium, and a
## player-scale depth `econ_price_depth` on both sides of the ratio, hauling pays nothing (the 12 % spread eats the 15-30 % producer-to-consumer
## gradient) and one 100-unit hold crashes a shelf sized for NPC flow (target 9) into the clamp. Shortage, war and ring factors stay outside.
static func stock_resp(d: EconSiteDef, item: String, target: float, stock_units: float) -> float:
	var made := d != null and d.made_rate(item) > 0.0
	var eaten := d != null and not made and d.eaten_rate(item) > 0.0
	return resp_of(made, eaten, (d.loads.get(item, 0.0) as float) if made else 0.0, target, stock_units)


## `stock_resp` from what it needs of the site alone: whether it makes the item (with the size of one load), or only
## eats it. The price book estimates with this from a stored record (`Market.shelf_factor`).
static func resp_of(made: bool, eaten: bool, shipment: float, target: float, stock_units: float) -> float:
	var tu := Tuning.g()
	if not tu.econ_price_v2:
		return clampf(sqrt(target / maxf(stock_units, 1.0)), 0.6, 1.6)
	var ref := target
	var p := 1.0
	if made:
		ref += shipment
	elif eaten:
		p = 1.0 + tu.econ_price_premium
	var dep := tu.econ_price_depth
	return clampf(sqrt((ref + dep) / (maxf(stock_units, 0.0) + dep)) * p, 0.6, 1.6)


func _pickup(base_id: String, item: String, units: float, credits: int, shipment: int) -> void:
	if not _pickups.has(base_id):
		_pickups[base_id] = [] as Array[Dictionary]
	(_pickups[base_id] as Array).append({"item": item, "units": units, "credits": credits, "shipment": shipment})


## True when some site that needs `item` holds (stock + inbound) less than its target.
func _deficit(item: String) -> bool:
	var idx := _idx[item] as int
	for sid: int in sites:
		if (_needs[sid] as Array[String]).has(item):
			if stock(sid, item) + (_inbound.get(_key(sid, idx), 0.0) as float) < ((sites[sid] as EconSiteDef).targets[item] as float):
				return true
	return false


## Trade port (Decision 8): per base offer (sorted by id) and row (sorted by item), at most `HOME_OPEN_MAX` shipments of a
## base on the way. Sell rows go to the nearest site that eats the item and has room, paid on arrival at
## `site_price x (1 - fee)`; buy rows come from the nearest site with spare stock, charged at dispatch at
## `site_price x (1 + fee)`. A row dispatches only when its price limit holds (0 = any) and, for a buy, when the offer's
## optional "credits" cover the cost. Sold goods leave the base at dispatch (a pickup with negative units).
func _dispatch_home(sim: FactionSim, now: float, offers: Dictionary, tu: Tuning) -> void:
	if offers.is_empty():
		return
	var bases: Array = offers.keys()
	bases.sort()
	for b: String in bases:
		var offer := offers[b] as Dictionary
		var home := offer.get("sys", -1) as int
		var rows := offer.get("rows", {}) as Dictionary
		if rows.is_empty() or home < 0 or home >= _galaxy.systems.size():
			continue
		var open := 0
		for s in shipments:
			if str(s.get("base", "")) == b:
				open += 1
		var wallet := offer.get("credits", INF) as float
		var items: Array = rows.keys()
		items.sort()
		var searched := false
		for item: String in items:
			if open >= HOME_OPEN_MAX or shipments.size() >= tu.econ_max_shipments or not _idx.has(item):
				continue
			var row := rows[item] as Dictionary
			var want := row.get("units", 0.0) as float
			if (row.get("side", "") as String) == "buy":
				want -= _flying_home(b, item)   # the offer counts the storage only
			if want < tu.econ_load_floor:
				continue
			if not searched:
				_router.bfs(sim, home, tu.econ_route_hops)
				searched = true
			var limit := row.get("price", 0) as int
			var idx := _idx[item] as int
			var sell := (row.get("side", "") as String) == "sell"
			var cand: Array[int] = []
			if sell:
				for sid: int in sites:
					if sid != home and (_needs[sid] as Array[String]).has(item):
						cand.append(sid)
			else:
				for sid in _producers[item] as Array[int]:
					if sid != home:
						cand.append(sid)
			# The port buys surplus only: while a site still lacks the item (after what is already on its way) the surplus is
			# the NPC lanes' to ship, and a buy would drain the producer that feeds it (bench P: a consumer dry for 19 h).
			if not sell and _deficit(item):
				continue
			var picks := _router.pick(cand, 4, home)
			for c in picks:
				var d := sites[c] as EconSiteDef
				var units := minf(want, tu.econ_load)
				var unit_p := 0.0
				if sell:
					var have := stock(c, item) + (_inbound.get(_key(c, idx), 0.0) as float)
					# Up to the target only: the site's own lines may fill the room above it before the freighter lands.
					units = minf(units, (d.targets[item] as float) - have)
					unit_p = floorf(site_price(c, item) * (1.0 - tu.econ_port_fee))
					if limit > 0 and unit_p < float(limit):
						continue
				else:
					units = minf(units, stock(c, item) - (d.targets[item] as float))
					if (_outbound.get(c, 0) as int) >= maxi(d.slots, 1):
						continue
					unit_p = ceilf(site_price(c, item) * (1.0 + tu.econ_port_fee))
					if limit > 0 and unit_p > float(limit):
						continue
				units = floorf(units)
				if units < tu.econ_load_floor:
					continue
				var money := int(unit_p * units)
				if not sell and float(money) > wallet:
					continue
				var path := _router.path_from(c)
				if sell:
					path.reverse()
				var sh := {"id": next_id, "item": item, "units": units, "owner": b, "from_sid": home if sell else c,
					"to_sid": c if sell else home, "route": path, "hop": 0, "enter": now, "leave": now + tu.econ_dwell_s,
					"in": true, "roll": false, "base": b, "side": "sell" if sell else "buy", "credits": money}
				next_id += 1
				if sell:
					_traded[idx] += units
					_pickup(b, item, -units, 0, sh["id"] as int)
				else:
					var stock_c := (site_state[c] as Dictionary)["stock"] as Dictionary
					stock_c[item] = (stock_c[item] as float) - units
					wallet -= float(money)
					_pickup(b, item, 0.0, -money, sh["id"] as int)
				_insert(sh)
				_book(sh, 1.0)
				_flow_add(path[0], path[1], item, units, 0.0, now + tu.econ_dwell_s)
				open += 1
				break


## Units of `item` bought for `base` that are still on their way.
func _flying_home(base: String, item: String) -> float:
	var n := 0.0
	for s in shipments:
		if str(s.get("base", "")) == base and s.get("side", "") == "buy" and s.get("item", "") == item:
			n += s.get("units", 0.0) as float
	return n


## Shipments whose current hop is in `sys_id` at world time `now` (the shape is above). The timeline is walked forward from
## the last processed event, so a shipment that has entered the system since the last tick is already listed. `prev_sys`
## is -1 at the origin, `next_sys` -1 at the destination; `loss_roll` is the stored risk roll of that hop (false for a hop
## no tick has processed yet).
func shipments_in(sys_id: int, now: float) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var tu := Tuning.g()
	for s in shipments:
		var route := s["route"] as Array[int]
		var k := s["hop"] as int
		var enter := s["enter"] as float
		var leave := s["leave"] as float
		var entered := s.get("in", true) as bool
		var roll := entered and (s.get("roll", false) as bool)
		var here := -1
		var n := route.size() - 1
		while true:
			if not entered:
				if now < enter:
					break
				entered = true
			if now < leave:
				here = k
				break
			if k >= n or roll:
				break
			enter = leave + _galaxy.distance_ly(route[k], route[k + 1]) * tu.econ_s_per_ly
			k += 1
			leave = enter + (tu.econ_dwell_s if k < n else 0.5 * tu.econ_dwell_s)
			entered = false
			roll = false
		if here < 0 or route[here] != sys_id:
			continue
		out.append({"id": s["id"] as int, "item": s["item"] as String, "units": s["units"] as float, "owner": s["owner"] as String,
			"from_sid": s["from_sid"] as int, "to_sid": s["to_sid"] as int, "hop": here, "prev_sys": route[here - 1] if here > 0 else -1,
			"next_sys": route[here + 1] if here < n else -1, "enter": enter, "leave": leave, "loss_roll": roll})
	return out


## The base that should hear about `event` ("" for none): the "base_id" of a loss or pickup entry, else the "owner" of a
## shipment entry when it is a base id (not a faction). `EconView` (E6) decides who actually sees it.
func notify_audience(event: Dictionary) -> String:
	var b := str(event.get("base_id", ""))
	if b != "":
		return b
	var o := str(event.get("owner", ""))
	return o if (o != "" and Factions.get_def(o) == null) else ""


## The conservation ledger of the run so far (not saved): {item: {"made", "used", "lost", "traded", "full", "nominal"}} in units. Stock at
## the start + made + traded = stock now + in flight + used + lost. "full" and "nominal" (ES1, the exact X3 counters) are not part of it.
func ledger() -> Dictionary:
	var out := {}
	for i in Economy.ITEMS.size():
		out[Economy.ITEMS[i]] = {"made": _made[i], "used": _used[i], "lost": _lost[i], "traded": _traded[i], "full": _full_u[i], "nominal": _nom_u[i]}
	return out


## Units the off-map sink (`econ_sink_tau_h`) deleted so far, per item. The sink books to `_used`, so the ledger alone cannot tell
## it from consumption: conservation holds whatever it takes (soak layer A1 reports it separately). Not saved.
func sink_units() -> Dictionary:
	var out := {}
	for i in Economy.ITEMS.size():
		out[Economy.ITEMS[i]] = _sunk[i]
	return out


## Units of `item` in flight to `sid`.
func inbound(sid: int, item: String) -> float:
	return _inbound.get(_key(sid, Economy.ITEMS.find(item)), 0.0) as float


# --- save and migration (Decision 10) ---------------------------------------------------------------

## A number as the save or the fingerprint holds it. The fingerprint (`step_size` > 0) rounds. The save (step 0) keeps the
## exact double as its int64 bit pattern in a string, because JSON text cannot carry a double exactly (Godot prints 15
## digits and its parser is not exact) and the dispatch decisions are threshold decisions on the exact stock: a loaded run
## must decide like the continuing one.
static func _snap(v: float, step_size: float) -> Variant:
	if step_size > 0.0:
		return snappedf(v, step_size)
	return str(PackedFloat64Array([v]).to_byte_array().decode_s64(0))


## Reads a number written by `_snap` (an exact-bits string) or a plain number (older saves, hand-made dicts).
static func _dec(x: Variant) -> float:
	if x is String:
		var b := PackedByteArray()
		b.resize(8)
		b.encode_s64(0, (x as String).to_int())
		return b.decode_double(0)
	return x as float


static func _sparse(d: Dictionary, step_size: float) -> Dictionary:
	var out := {}
	for it: String in d:
		var i := Economy.ITEMS.find(it)
		if i >= 0:
			out[str(i)] = _snap(d[it] as float, step_size)
	return out


static func _dense(d: Dictionary) -> Dictionary:
	var out := {}
	for k: Variant in d:
		var i := (k as String).to_int() if k is String else (k as int)
		if i >= 0 and i < Economy.ITEMS.size():
			out[Economy.ITEMS[i]] = _dec(d[k])
	return out


## The save: exact values (see `_snap`). `fingerprint` hashes the rounded form of the same dict.
func to_dict() -> Dictionary:
	return EconSave.pack(_dict(false))


func _dict(rounded: bool) -> Dictionary:
	var stock_step := STOCK_STEP if rounded else 0.0
	var time_step := TIME_STEP if rounded else 0.0
	var ss := {}
	var ids: Array = site_state.keys()
	ids.sort()
	for sid: Variant in ids:
		var st := site_state[sid] as Dictionary
		var e := {"s": _sparse(st["stock"] as Dictionary, stock_step), "t": _snap(st["t"] as float, time_step)}
		var b: Array = []
		var any := false
		for k: String in COUNTER_KEYS:
			for v: Variant in st[k] as Array:
				b.append(_snap(v as float, time_step))
				any = any or (v as float) != 0.0
		if any:
			e["b"] = b
		if not (st["unmet"] as Dictionary).is_empty():
			e["u"] = _sparse(st["unmet"] as Dictionary, stock_step)
		ss[str(sid)] = e
	var sh: Array = []
	for s in shipments:
		var c := {}
		for k: String in s:
			var v: Variant = s[k]
			if k == "route":
				var parts := PackedStringArray()
				for x: Variant in v as Array:
					parts.append(str(x as int))
				c[k] = ".".join(parts)
			elif v is float:
				c[k] = _snap(v as float, time_step if SHIPMENT_TIME_KEYS.has(k) else stock_step)
			else:
				c[k] = v
		sh.append(c)
	var loot := {}
	var lk: Array = loot_value.keys()
	lk.sort()
	for k: Variant in lk:
		loot[str(k)] = _snap(loot_value[k] as float, time_step)
	var fa: Array = []
	for x in f:
		fa.append(x)
	# Dispatch state that is not derivable from the stock: the reported shortage flags ("sh": sid * 16 + item index of the
	# true ones) and the consumers whose routes are cached ("rc"), both sorted. Without them a resumed run diverges.
	var shorts: Array = []
	for k: Variant in _short:
		if _short[k] as bool:
			shorts.append(k as int)
	shorts.sort()
	var rc: Array = []
	var pend: Array[int] = _cache_pending.duplicate()
	for c: Variant in _route_cache:
		pend.append(c as int)
	pend.append_array(_boot_cached)
	pend.sort()
	for c in pend:
		rc.append(c)
	var out := {"version": VERSION, "f": fa, "t": _snap(t, time_step), "tick_no": tick_no, "next_id": next_id, "sites": ss,
		"shipments": sh, "loot": loot, "orders": orders.duplicate(true), "sh": shorts, "rc": rc}
	if not rounded:
		# Exact resume state, in the save only: the hash form above is what `econ_hash` and every golden are made of (a client's check, the
		# lab's seeds) and stays byte for byte as it was. "rp": the consumers still waiting for their rebuild (the rest of `rc` is cached),
		# "mm": `_memo_extras`, "ow": [sid, owner, ...] of the sites whose owner in the galaxy is not the one this economy has built (a flip it has not
		# noticed yet: it checks one stride slot a tick), "bk": the needs flagged as blocked for the mission board and the view.
		var tu := Tuning.g()
		if tu.econ_routes_v2:
			var rp: Array = _cache_pending.duplicate()
			rp.sort()
			out["rp"] = rp
			var mm := _memo_extras()
			if not mm.is_empty():
				out["mm"] = mm
		if _galaxy != null:
			var ow: Array = []
			for info in _galaxy.systems:
				if sites.has(info.id) and (_owners.get(info.id, "") as String) != info.faction:
					ow.append(info.id)
					ow.append(_owners.get(info.id, "") as String)
			if not ow.is_empty():
				out["ow"] = ow
		if tu.econ_blocked_v2:
			var bk: Array = []
			for k: Variant in _blocked_route:
				if _blocked_route[k] as bool:
					bk.append(k as int)
			bk.sort()
			if not bk.is_empty():
				out["bk"] = bk
	# Layout version (L5b, MP11): only when the layout differs from `DEFAULT_LV` (the pre-L6 layout; the shipped defaults differ since L6, so a normal save has it).
	var lv := EconSites.layout_version()
	if lv != EconSites.DEFAULT_LV:
		out["lv"] = lv
	return out


## Rebuilds the economy from `to_dict` output (also after a JSON round trip), Decision 10 paths 2 and 3:
## with a saved `"f"` (and a matching `"lv"`, see `EconSites.layout_version`) the sites are built with it (path 2), without it the balance pass runs once on the loaded owners
## (path 3, migration). Sites the galaxy no longer has are dropped, sites the save lacks are warm-started at target.
static func from_dict(save: Dictionary, galaxy: Galaxy, owners: Dictionary, now: float) -> EconSim:
	var d := EconSave.unpack(save)   # S10: the compact form (`"fmt": 2`) becomes the legacy dict; the old format passes through
	var e := EconSim.new()
	e._galaxy = galaxy
	e._layouts = EconSites.layouts(galaxy)
	e._placed = EconSites.placement(galaxy, e._layouts)
	var fa := d.get("f", []) as Array
	# The saved f counts only for the layout knobs it was frozen under (missing "lv" = today's defaults); else path 3.
	if fa.size() == Economy.ITEMS.size() and str(d.get("lv", EconSites.DEFAULT_LV)) == EconSites.layout_version():
		for x: Variant in fa:
			e.f.append(EconSites.canonical(x as float))
	else:
		e.f = EconSites.balance(galaxy, owners, e._layouts, e._placed)
	e.t = _dec(d.get("t", now))
	e.tick_no = int(d.get("tick_no", 0) as float)
	e.next_id = int(d.get("next_id", 1) as float)
	# Systems the galaxy gave to another owner that the saved economy had not noticed yet (`ow`, see `_dict`) are built with the owner the economy held, so the
	# next `_check_owners` flips them when the continuing run does.
	var ow := d.get("ow", []) as Array
	var held := owners
	if not ow.is_empty():
		held = owners.duplicate()
		for i in range(0, ow.size() - 1, 2):
			held[int(ow[i] as float)] = str(ow[i + 1])
	var raw := FactionSim.restore_keys(d.get("sites", {})) as Dictionary
	e.site_state = {}
	for sid: Variant in raw:
		var r := raw[sid] as Dictionary
		var b := r.get("b", []) as Array
		var st := {"stock": _dense(r.get("s", {}) as Dictionary), "t": _dec(r.get("t", e.t)),
			"made_v": e._zeros(), "full_v": e._zeros(), "nominal_v": e._zeros(), "unmet": _dense(r.get("u", {}) as Dictionary)}
		if b.size() == 3 * BUCKETS:
			for i in BUCKETS:
				(st["made_v"] as Array)[i] = _dec(b[i])
				(st["full_v"] as Array)[i] = _dec(b[BUCKETS + i])
				(st["nominal_v"] as Array)[i] = _dec(b[2 * BUCKETS + i])
		e.site_state[(sid as int)] = st
	e.rebuild(held)
	for sid: Variant in e.site_state.keys():
		if not e.sites.has(sid):
			e.site_state.erase(sid)
	for s: Variant in d.get("shipments", []) as Array:
		var c := (s as Dictionary).duplicate()
		var route: Array[int] = []
		var rv: Variant = c.get("route", "")
		if rv is String:
			for p in (rv as String).split(".", false):
				route.append(p.to_int())
		elif rv is Array:
			for p: Variant in rv as Array:
				route.append(p as int)
		c["route"] = route
		for k: String in SHIPMENT_INT_KEYS:
			if c.has(k):
				c[k] = int(c[k] as float)
		for k: String in SHIPMENT_FLOAT_KEYS:
			if c.has(k):
				c[k] = _dec(c[k])
		# A route runs through plain systems too; only its two ends must be sites, every system must exist.
		# A home shipment (key "base") has the base's system at one end, which need not be a site.
		var ok := route.size() >= 2 and (c.has("base") or (e.sites.has(route[0]) and e.sites.has(route[route.size() - 1])))
		for sid in route:
			ok = ok and sid >= 0 and sid < galaxy.systems.size()
		if ok:
			e.shipments.append(c)
	for k: Variant in (d.get("loot", {}) as Dictionary):
		e.loot_value[int(str(k))] = _dec((d["loot"] as Dictionary)[k])
	e._queue_dirty = true
	for k: Variant in d.get("sh", []) as Array:
		e._short[int(k as float)] = true
	if not Tuning.g().econ_routes_v2:
		for c: Variant in d.get("rc", []) as Array:
			e._cache_pending.append(int(c as float))
	elif d.has("rp"):
		e._load_route_state(d)
	for k: Variant in d.get("bk", []) as Array:
		e._blocked_route[int(k as float)] = true
	e.orders = (d.get("orders", {}) as Dictionary).duplicate(true)
	for base: String in e.orders:
		for it: String in e.orders[base] as Dictionary:
			var row := (e.orders[base] as Dictionary)[it] as Dictionary
			row["price"] = int(row.get("price", 0) as float)
	return e


## `econ_routes_v2`: the route cache of a save that carries `rp` (see `_dict`). The consumers that were cached are listed for the first step to build
## (`_boot_cached`), the ones that were waiting stay queued (`_cache_pending`), and a consumer that needs rows but is in neither list (a site the save lacks)
## is queued. A save without `rp` (written with `econ_routes_v2` off) keeps what `rebuild` queued: every consumer, spread or built at once.
func _load_route_state(d: Dictionary) -> void:
	var waiting := {}
	for c: Variant in d.get("rp", []) as Array:
		waiting[int(c as float)] = true
	var queued: Array[int] = []
	var cached: Array[int] = []
	var seen := {}
	for c: Variant in d.get("rc", []) as Array:
		var sid := int(c as float)
		seen[sid] = true
		if not sites.has(sid):
			continue
		if waiting.has(sid):
			if not (_needs.get(sid, []) as Array[String]).is_empty():
				queued.append(sid)
		else:
			cached.append(sid)
	for sid in _cache_pending:   # what `rebuild` queued: every consumer with needs
		if not seen.has(sid):
			queued.append(sid)
	queued.sort()
	cached.sort()
	_cache_pending = queued
	_boot_cached = cached
	var mm := d.get("mm", []) as Array
	for i in range(0, mm.size() - 1, 2):
		var sid := int(mm[i] as float)
		if sites.has(sid):
			_boot_memo[sid] = int(mm[i + 1] as float)


## Hash over everything `to_dict` holds (the client's desync check, stage 2). Rounded like the save, so a JSON round
## trip keeps it.
func fingerprint() -> int:
	return FactionSim._hash(Galaxy.mix(0xEC0, VERSION), _dict(true))
