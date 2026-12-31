class_name LabWorld
extends RefCounted
## The one advance loop of the economy lab (docs/plan-sandbox.md, Decision C.1), used by headless runs and (later) the Lab page.
## A world is a `GameState` of one seed with the scenario's knob overrides applied and `econ_enabled` forced on; `step_ticks`
## runs the bench's loop (sim tick, then the econ tick half a tick later) with the scenario's events and the collector in
## between. The sim ctx is the bench's (`EconWindows._run`: 5 turrets, player away, pirate level 0, the start reputations), so a
## baseline run is comparable with `bench_economy`. No randomness of its own (MP5), no static state (MP8); nothing here writes
## a save. `close()` puts `Tuning` and the faction roles back.

const HOUR_S := 3600.0
## A sell actor that placed less than this share of what it asked for fails the run ("event no-op").
const TAKEN_MIN := 0.9
const SCHEMA := 1

var state: GameState
var collector: LabCollector
var scenario: Dictionary = {}
var seed_value := 0
## World seconds since the start of the run (the sim tick time of the last step).
var t := 0.0
var error := ""
var sample_s := 600.0
var tick_s := 10.0
## Wall seconds spent in `create` and `step_ticks` (perf only, not part of any hash).
var wall_s := 0.0
## Event id -> {"systems": [...], "station": entry id, "pairs": [...]}: what each selector resolved to in this seed.
var where: Dictionary = {}
var actors: Array[LabActor] = []

var _snapshot: Dictionary = {}
var _closed := false
var _k := 0
var _events: Array[Dictionary] = []
var _active: Dictionary = {}
var _defence: Dictionary = {}
var _rep: Dictionary = {}
var _knobs: Dictionary = {}
var _raid: Dictionary = {}


## Applies the scenario's overrides, forces `econ_enabled`, builds the seed's world and resolves every event's selector. Any
## failure (invalid scenario or knobs, a selector that matches nothing in this seed) comes back as `.error` on the returned
## world, with `Tuning` already restored.
static func create(scenario_d: Dictionary, seed_value_in: int, sample_s_in: float = 600.0) -> LabWorld:
	var wall0 := Time.get_ticks_usec()
	var w := LabWorld.new()
	w.scenario = scenario_d
	w.seed_value = seed_value_in
	w.sample_s = sample_s_in
	var tu := Tuning.g()
	w.tick_s = tu.sim_tick_s
	var ratio := sample_s_in / w.tick_s
	if sample_s_in <= 0.0 or absf(ratio - roundf(ratio)) > 1.0e-9:
		w.error = "sample_s %s is not a multiple of the sim tick %s" % [str(sample_s_in), str(w.tick_s)]
		return w
	var errs := LabScenario.validate(scenario_d)
	if not errs.is_empty():
		w.error = "invalid scenario: " + "; ".join(errs)
		return w
	var snap := LabKnobs.apply(scenario_d.get("overrides", {}) as Dictionary)
	if snap.has("error"):
		var parts := PackedStringArray()
		for e: Variant in snap["error"] as Array:
			parts.append(str(e))
		w.error = "invalid knobs: " + "; ".join(parts)
		return w
	w._snapshot = snap
	tu.econ_enabled = true
	w._knobs = LabKnobs.resolved()
	w.state = GameState.new_game(seed_value_in)
	var sim := w.state.sim
	w._defence = SimBench.home_defence(5, false)
	for d in Factions.all():
		if not d.hostile:
			w._rep[d.id] = w.state.rep(d.id)
	for ev_v: Variant in scenario_d.get("events", []) as Array:
		var ev := ev_v as Dictionary
		var id := str(ev["id"])
		var type := str(ev["type"])
		var r := LabScenario.resolve_where(ev, w.state)
		if r.has("error"):
			w.error = "event '%s': %s" % [id, str(r["error"])]
			w.close()
			return w
		var info := {"systems": r.get("systems", [])}
		if r.has("entry"):
			info["station"] = (r["entry"] as Dictionary).get("id", "")
		if r.has("pairs"):
			info["pairs"] = r["pairs"]
		w.where[id] = info
		var at_s := _num(ev.get("at_h", 0.0)) * HOUR_S
		var until_s := _num(ev["until_h"]) * HOUR_S if ev.has("until_h") else INF
		w._events.append({"id": id, "type": type, "ev": ev, "at_s": at_s, "until_s": until_s, "res": r})
		w._active[id] = false
		if type == "player_sell":
			w.actors.append(LabSellActor.new(id, r["entry"] as Dictionary, str(ev["item"]), _num(ev["units_h"]), at_s, until_s))
	w.collector = LabCollector.new()
	w.collector.setup(w, sample_s_in)
	w.wall_s = float(Time.get_ticks_usec() - wall0) / 1.0e6
	return w


func is_active(event_id: String) -> bool:
	return _active.get(event_id, false) as bool


func hours() -> float:
	return t / HOUR_S


## `n` ticks: events due, `sim.advance`, actors, `sim.econ_tick` half a tick later, collector.
func step_ticks(n: int) -> void:
	if _closed or error != "" or state == null:
		return
	var wall0 := Time.get_ticks_usec()
	var sim := state.sim
	for i in n:
		_k += 1
		var now := float(_k) * tick_s
		t = now
		_events_due(now)
		var ctx := {"home_defence": _defence, "home_external": false, "player_system": -1, "rep": _rep.duplicate(), "pirate_level": 0}
		var t0 := Time.get_ticks_usec()
		var happenings := sim.advance(now, ctx)
		collector.tick_ms.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		state.world_time = now
		collector.on_sim(self, happenings)
		for a in actors:
			a.on_econ_tick(self, now)
		var e0 := Time.get_ticks_usec()
		var res := sim.econ_tick({"now": now + 0.5 * tick_s, "home_offers": {}})
		collector.econ_ms.append(float(Time.get_ticks_usec() - e0) / 1000.0)
		collector.on_econ(self, now, res)
		_raid_tick()
	wall_s += float(Time.get_ticks_usec() - wall0) / 1.0e6


func run_hours(h: float) -> void:
	step_ticks(roundi(h * HOUR_S / tick_s))


func _events_due(now: float) -> void:
	var dirty := false
	for rec in _events:
		var id := rec["id"] as String
		var on := now >= (rec["at_s"] as float) and now < (rec["until_s"] as float)
		if on == (_active[id] as bool):
			continue
		_active[id] = on
		match rec["type"] as String:
			"war":
				if on:
					for pair: Variant in (rec["res"] as Dictionary).get("pairs", []) as Array:
						state.sim.force_war((pair as Array)[0] as String, (pair as Array)[1] as String)
			"pirates", "blockade":
				dirty = true
			"raid_route":
				_raid.erase(id)
	if dirty:
		_apply_mod()


## `EconSim.lab_mod` from the active pirates and blockade events; empty (today's code path) when none is active.
func _apply_mod() -> void:
	var risk := {}
	var blocked := {}
	for rec in _events:
		if not (_active[rec["id"] as String] as bool):
			continue
		var systems := (rec["res"] as Dictionary).get("systems", []) as Array
		match rec["type"] as String:
			"pirates":
				var mult := _num((rec["ev"] as Dictionary)["mult"])
				for sid: Variant in systems:
					risk[sid as int] = (risk.get(sid as int, 1.0) as float) * mult
			"blockade":
				for sid: Variant in systems:
					blocked[sid as int] = true
	var e := state.sim.econ
	if risk.is_empty() and blocked.is_empty():
		e.lab_mod = {}
	else:
		e.lab_mod = {"risk_mult": risk, "blocked": blocked}


## raid_route while active: every shipment of the item into the destination of its busiest route (fixed when the raid starts)
## is lost (`lose_shipment`, cause pirates), as bench scenario R.
func _raid_tick() -> void:
	var e := state.sim.econ
	for rec in _events:
		var id := rec["id"] as String
		if rec["type"] != "raid_route" or not (_active[id] as bool):
			continue
		var item := str((rec["ev"] as Dictionary)["item"])
		if not _raid.has(id):
			var route := EconWindows.busiest(collector.route_units.get(item, {}) as Dictionary)
			if route.is_empty():
				continue
			_raid[id] = route
		var dest := (_raid[id] as Array[int])[1]
		for s: Dictionary in e.shipments.duplicate():
			if (s["item"] as String) == item and (s["to_sid"] as int) == dest:
				e.lose_shipment(s["id"] as int, "pirates", "")


## Sets one knob of the schema now. "" = ok, else the reason. `world` knobs only apply before the world exists; `build` and
## `cache` knobs rebuild the economy's sites with the current owners (stock stays).
func set_knob(key: String, value: Variant) -> String:
	if _closed or state == null:
		return "the world is closed"
	var errs := LabKnobs.validate({"tuning": {key: value}})
	if not errs.is_empty():
		return errs[0]
	var applies := LabKnobs.applies_of(key)
	if applies == "world":
		return "knob '%s' applies at world creation only (Reset)" % key
	var snap := LabKnobs.apply({"tuning": {key: value}})
	if snap.has("error"):
		return str((snap["error"] as Array)[0])
	if applies == "build" or applies == "cache":
		var owners := {}
		for info in state.galaxy.systems:
			owners[info.id] = info.faction
		var e := state.sim.econ
		e.rebuild(owners)
		collector.cap_grace_until_s = t + 0.5 * tick_s + 2.0 * HOUR_S
		# `rebuild` keeps stock above a lowered cap: take the excess out through the trade path (ledger `traded`, conservation holds)
		for sid: int in e.sites:
			var d := e.sites[sid] as EconSiteDef
			for it: String in d.caps:
				var over := e.stock(sid, it) - (d.caps[it] as float)
				if over > 0.0:
					e.trade(sid, it, -over, "lab")
	_knobs = LabKnobs.resolved()
	return ""


## Puts `Tuning` and the faction roles back as they were before `create`. Idempotent. `Tuning` is process-global and there is no
## static registry (MP8): worlds that overlap must be closed newest first, else the older snapshot overwrites the newer state.
func close() -> void:
	if _closed:
		return
	_closed = true
	LabKnobs.restore(_snapshot)


# --- the run JSON -----------------------------------------------------------------------------------------

## The run JSON of plan C.4. `meta`: "experiment", "arm", "commit", "days_required" (default: whole game days of the run, 1..7).
func run_json(meta: Dictionary = {}) -> Dictionary:
	var hrs := _num(scenario.get("hours", 0.0))
	var out := {"schema": SCHEMA, "status": "ok", "error": error, "experiment": meta.get("experiment", ""), "arm": meta.get("arm", ""),
		"seed": seed_value, "hours": hrs, "sample_s": sample_s, "commit": meta.get("commit", ""), "knobs_digest": "", "knobs": {},
		"scenario": scenario, "where": where, "econ_hash": "", "conservation_error": 0.0, "violations": [], "days": [],
		"survived_days": 0, "spiral": false, "recovery_h": {}, "stable": false, "actors": {}, "lines": {}, "finals": {},
		"soak": {}, "perf": {"econ_p50_ms": 0.0, "econ_p95_ms": 0.0, "econ_max_ms": 0.0, "tick_p95_ms": 0.0, "json_bytes": 0, "wall_s": wall_s}}
	if state == null or collector == null:
		out["status"] = "failed"
		return out
	out["knobs"] = _knobs
	out["knobs_digest"] = LabKnobs.digest(_knobs)
	out["econ_hash"] = "%016x" % state.sim.econ.fingerprint()
	var cons := collector.conservation(self)
	out["conservation_error"] = cons
	var body := collector.summary()
	for key: String in ["days", "survived_days", "spiral", "recovery_h", "lines", "finals", "perf"]:
		out[key] = body[key]
	(out["perf"] as Dictionary)["wall_s"] = wall_s
	(out["perf"] as Dictionary)["detour_loads"] = state.sim.econ.detour_loads   # loads `econ_detour` sent (0 with the knob off); not in the econ hash
	out["soak"] = collector.soak.record(self, body["days"] as Array, body["spiral"] as bool, cons)
	var viol: Array = (body["violations"] as Array).duplicate()
	if cons > 1.0e-6:
		viol.append("conservation error %s over 1e-6" % String.num_scientific(cons))
	out["violations"] = viol
	var actors_ok := true
	var acts := {}
	for a in actors:
		var d := a.describe()
		if a is LabSellActor:
			var sa := a as LabSellActor
			acts[sa.event_id] = {"asked": sa.asked, "taken": sa.taken}
			if sa.taken < TAKEN_MIN * sa.asked:
				actors_ok = false
				out["status"] = "failed"
				out["error"] = "event '%s' is a no-op: took %s of %s units asked" % [sa.event_id, str(snappedf(sa.taken, 0.01)), str(snappedf(sa.asked, 0.01))]
		else:
			acts[str(d.get("id", "actor"))] = d
	out["actors"] = acts
	var days_req := roundi(_num(meta.get("days_required", clampi(floori(hrs / 24.0), 1, 7))))
	out["stable"] = (body["survived_days"] as int) >= days_req and not (body["spiral"] as bool) and cons <= 1.0e-6 \
		and viol.is_empty() and actors_ok
	return out


static func _num(v: Variant) -> float:
	if v is float:
		return v as float
	if v is int:
		return float(v as int)
	return 0.0
