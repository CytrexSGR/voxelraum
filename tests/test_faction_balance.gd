extends SceneTree
## Faction long-run balance S5 (docs/plan-sandbox-track.md row S5, knob `faction_balance_v2`): the build counters, the fallback to the
## next affordable class, the start credits knob and its bound, the growth bound, the capture factor, and the identity with the knob off (the faction and econ hashes of main).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_faction_balance.gd

## Faction fingerprint and econ fingerprint after 20 h (7200 ticks of 10 s, `advance` then `econ_tick`), measured on main e016e80
## before S5 touched `_build`. The faction hash does not depend on the economy (income coupling is off by default).
const AllOff := preload("res://tests/econ_all_off.gd")
const HASH_FACTION_S1 := 0x3574fb518748fc59
const HASH_FACTION_S7 := 0x43b2add3d564d78f
const HASH_ECON_OFF_S1 := 0x3a2084e7ecd5e1be
const HASH_ECON_ON_S1 := 0x73af4c8155e9d85c
## Faction hash of seed 1 after 20 h with `faction_balance_v2` on and the three fbal knobs at 0 (economy off), measured on main 7b76938 before
## the fbal knobs existed: the knobs at 0 must leave the v2 world byte for byte as it was.
const HASH_FACTION_V2_S1 := 0x7547626df546c705
const HOURS := 20.0
## Shipped defaults of the S5 levers (decisions.md 2026-12-13); a change is a new soak.
const FLIP_PROTECT := 4.0
const SIEGE_AFTER := 3
const SIEGE_MARGIN := 1.2
const SIEGE_SHARE := 0.9
const SIEGE_DEFENDER_MIN := 1.0
const SIEGE_GAP_H := 24.0
const SIEGE_MIN_SYSTEMS := 4
const BUILD_RESERVE := 0.1
## fbal: the three knobs ship at 0 (neutral) until the flip list takes them (decisions "faction balance out of sample").

var _failed := 0
var _snap := {}


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var tu := Tuning.g()
	_snap = {"v2": tu.faction_balance_v2, "econ": tu.econ_enabled}
	_test_identity_off()
	_test_counters_and_fallback()
	_test_fallback_cap()
	_test_no_alternative()
	_test_diag_not_saved()
	_test_start_share()
	_test_rebuild_discount()
	_test_attack_mult()
	_test_growth_cap()
	_test_escalation()
	_test_capture_mult()
	_test_flip_protect()
	_test_siege()
	_test_build_reserve()
	_test_fbal_zero_is_neutral()
	_test_expand_fill()
	_test_expand_rate()
	_test_growth_cap_abs()
	_test_defaults_pinned()
	_test_experiment_has_knob()
	_test_bench_band_cap_aware()
	_restore()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _restore() -> void:
	var tu := Tuning.g()
	tu.faction_balance_v2 = _snap["v2"] as bool
	tu.econ_enabled = _snap["econ"] as bool


func _ctx() -> Dictionary:
	return {"home_defence": {"turrets": 5, "turret_cells": [] as Array[Vector3i], "unprotected_share": 1.0, "turret_eq": 5.0,
		"turret_eq_each": 1.0, "shield": 0.0}, "home_external": false, "player_system": -1, "rep": {}, "pirate_level": 0}


func _fresh(seed_value: int) -> FactionSim:
	return FactionSim.fresh(Galaxy.generate(seed_value, Factions.all()), Factions.all())


## `advance` and `econ_tick` for `HOURS` game hours, the way `SimBench.run` steps them.
func _run_hours(sim: FactionSim) -> void:
	var ts := Tuning.g().sim_tick_s
	var ctx := _ctx()
	var steps := int(roundf(HOURS * 3600.0 / ts))
	for k in steps:
		var now := float(k + 1) * ts
		sim.advance(now, ctx)
		sim.econ_tick({"now": now + 0.5 * ts, "home_offers": {}})


## Every S13 knob off, explicitly: the hashes are main's (before S13; test_econ_rollback pins the same four).
func _test_identity_off() -> void:
	var tu := Tuning.g()
	var base := AllOff.apply()
	var a := _fresh(1)
	_run_hours(a)
	_check("off: faction hash of seed 1 after 20 h is main's", a.fingerprint() == HASH_FACTION_S1, "%x" % a.fingerprint())
	_check("off: econ hash of seed 1 after 20 h (economy off) is main's", a.econ.fingerprint() == HASH_ECON_OFF_S1, "%x" % a.econ.fingerprint())
	var b := _fresh(7)
	_run_hours(b)
	_check("off: faction hash of seed 7 after 20 h is main's", b.fingerprint() == HASH_FACTION_S7, "%x" % b.fingerprint())
	tu.econ_enabled = true
	var c := _fresh(1)
	_run_hours(c)
	_check("off: faction hash of seed 1 with the economy on is the same", c.fingerprint() == HASH_FACTION_S1, "%x" % c.fingerprint())
	_check("off: econ hash of seed 1 after 20 h (economy on) is main's", c.econ.fingerprint() == HASH_ECON_ON_S1, "%x" % c.econ.fingerprint())
	LabKnobs.restore(base)
	tu.econ_enabled = false
	_check("off: the build counters ran (hypothesis check is on in both worlds)", (c.build_diag.get("cranefolk", {}) as Dictionary).get("calls", 0) as int > 0)


## A faction state the build test works on: shipwrights with the order cruiser (0 of 1), corvette (3 of 4), frigate (3 of 3), credits
## for a corvette but not for a cruiser.
func _stall_world() -> Array:
	var sim := _fresh(1)
	var d := Factions.get_def("shipwrights")
	var st := sim.faction_state("shipwrights")
	st.fleet = {"frigate": 3.0, "corvette": 3.0, "cruiser": 0.0}
	st.resources = 300.0
	return [sim, d, st]


func _test_counters_and_fallback() -> void:
	var tu := Tuning.g()
	tu.faction_balance_v2 = false
	var w := _stall_world()
	var sim := w[0] as FactionSim
	var d := w[1] as FactionDef
	var st := w[2] as FactionState
	var fleet0 := st.fleet.duplicate()
	sim.build_diag.clear()
	sim._build(st, d, st.power())
	var dg := sim.build_diag["shipwrights"] as Dictionary
	_check("stall, off: nothing is built, the head (cruiser, 726) blocks", st.fleet == fleet0 and st.resources == 300.0, str(st.fleet))
	_check("stall, off: counted as a cost stall with an alternative", dg["calls"] == 1 and dg["stall_cost"] == 1 and dg["stall_cost_alt"] == 1
		and dg["built"] == 0 and dg["fallback"] == 0, str(dg))
	tu.faction_balance_v2 = true
	var price := 96.0 * sim.rebuild_price_factor(st)   # the fleet is below its start power: the knob's discount applies too
	sim.build_diag.clear()
	sim._build(st, d, st.power())
	dg = sim.build_diag["shipwrights"] as Dictionary
	var built := ""
	for c: Variant in st.fleet:
		if (st.fleet[c] as float) > (fleet0[c] as float):
			built = str(c)
	_check("stall, on: the next class in the order of the shortfall is built (corvette, ratio 0.75, 96)", built == "corvette", built + " " + str(st.fleet))
	_check("stall, on: its cost is paid", is_equal_approx(st.resources, 300.0 - price), str(st.resources))
	_check("stall, on: counted as a fallback build", dg["built"] == 1 and dg["fallback"] == 1 and dg["stall_cost"] == 1, str(dg))
	# Head affordable: both settings build the head and neither counts a stall.
	st.fleet = {"frigate": 3.0, "corvette": 3.0, "cruiser": 0.0}
	st.resources = 900.0
	for v2: bool in [false, true]:
		tu.faction_balance_v2 = v2
		var s2 := FactionState.new()
		s2.id = st.id
		s2.fleet = st.fleet.duplicate()
		s2.resources = st.resources
		sim.build_diag.clear()
		sim._build(s2, d, s2.power())
		_check("head affordable (v2 %s): the cruiser is built, no stall counted" % str(v2), s2.fleet["cruiser"] == 1.0
			and (sim.build_diag["shipwrights"] as Dictionary)["stall_cost"] == 0, str(s2.fleet))
	tu.faction_balance_v2 = false


## The head costs a fitting amount but its power would pass `fleet_cap`; a cheaper-power class fits.
func _test_fallback_cap() -> void:
	var tu := Tuning.g()
	var w := _stall_world()
	var sim := w[0] as FactionSim
	var d := w[1] as FactionDef
	var st := w[2] as FactionState
	st.resources = 3000.0
	st.fleet = {"frigate": 3.0, "corvette": 3.0, "cruiser": 0.0}
	var room := (ClassPower.row("corvette", st.id)["power"] as float) + 0.5   # a corvette fits, a cruiser (5.2) does not
	var capped := FactionDef.new()
	capped.id = d.id
	capped.start_fleet = d.start_fleet
	capped.fleet_cap = st.power() + room
	for v2: bool in [false, true]:
		tu.faction_balance_v2 = v2
		var s2 := FactionState.new()
		s2.id = st.id
		s2.fleet = st.fleet.duplicate()
		s2.resources = st.resources
		sim.build_diag.clear()
		sim._build(s2, capped, s2.power())
		var dg := sim.build_diag["shipwrights"] as Dictionary
		var n := 0.0
		for c: Variant in s2.fleet:
			n += s2.fleet[c] as float
		_check("cap stall (v2 %s): %s" % [str(v2), "a corvette is built in the cruiser's place" if v2 else "nothing is built"],
			(n == 7.0) == v2 and dg["stall_cap"] == 1 and dg["stall_cap_alt"] == 1, str(s2.fleet) + " " + str(dg))
	tu.faction_balance_v2 = false


func _test_no_alternative() -> void:
	var tu := Tuning.g()
	tu.faction_balance_v2 = true
	var w := _stall_world()
	var sim := w[0] as FactionSim
	var d := w[1] as FactionDef
	var st := w[2] as FactionState
	st.resources = 20.0   # not even a corvette (96)
	var fleet0 := st.fleet.duplicate()
	sim.build_diag.clear()
	sim._build(st, d, st.power())
	var dg := sim.build_diag["shipwrights"] as Dictionary
	_check("no class affordable (v2 on): nothing built, a stall without alternative", st.fleet == fleet0 and dg["stall_cost"] == 1
		and dg["stall_cost_alt"] == 0 and dg["built"] == 0, str(dg))
	tu.faction_balance_v2 = false


## The counters are diagnostics: not in `to_dict`, so no hash and no save sees them.
func _test_diag_not_saved() -> void:
	var sim := _fresh(1)
	for k in 60:
		sim.advance(float(k + 1) * Tuning.g().sim_tick_s, _ctx())
	var txt := JSON.stringify(sim.to_dict())
	_check("diag: the counters ran", not sim.build_diag.is_empty())
	_check("diag: nothing of them is in the save", not txt.contains("build_diag") and not txt.contains("stall_cost"))


func _test_start_share() -> void:
	var tu := Tuning.g()
	var keep := tu.v2_start_share
	tu.faction_balance_v2 = false
	tu.v2_start_share = 0.5
	var a := _fresh(1)
	_check("start credits, off: the share of res_cap main always had, whatever v2_start_share says",
		is_equal_approx(a.faction_state("cranefolk").resources, tu.res_cap * FactionSim.START_RESOURCES_SHARE), str(a.faction_state("cranefolk").resources))
	tu.faction_balance_v2 = true
	var b := _fresh(1)
	_check("start credits, on: v2_start_share x res_cap for every faction", is_equal_approx(b.faction_state("cranefolk").resources, tu.res_cap * 0.5)
		and is_equal_approx(b.faction_state("pirates").resources, tu.res_cap * 0.5), str(b.faction_state("cranefolk").resources))
	tu.v2_start_share = 0.9
	var hi := _fresh(1)
	_check("start credits, on: 0.9 is clamped to the upper bound 0.5", is_equal_approx(hi.faction_state("cranefolk").resources, tu.res_cap * 0.5),
		str(hi.faction_state("cranefolk").resources / tu.res_cap))
	tu.v2_start_share = 0.0
	var lo := _fresh(1)
	_check("start credits, on: 0.0 is clamped to the lower bound 0.05", is_equal_approx(lo.faction_state("pirates").resources, tu.res_cap * 0.05),
		str(lo.faction_state("pirates").resources / tu.res_cap))
	tu.faction_balance_v2 = false
	var off_hi := _fresh(1)
	_check("start credits, off: an out-of-range v2_start_share changes nothing", is_equal_approx(off_hi.faction_state("cranefolk").resources, tu.res_cap * FactionSim.START_RESOURCES_SHARE))
	tu.faction_balance_v2 = true
	tu.v2_start_share = keep
	var c := _fresh(1)
	_check("start credits, on: the shipped v2_start_share (%.2f) stays inside its bound 0.05..0.5" % keep,
		is_equal_approx(c.faction_state("salvagers").resources, tu.res_cap * keep) and keep >= 0.05 and keep <= 0.5)
	var prop: Dictionary = {}
	for pr: Dictionary in tu.get_property_list():
		if pr["name"] == "v2_start_share":
			prop = pr
	_check("start credits: the editor range of the knob matches the runtime bound (0.05..0.5)", str(prop.get("hint_string", "")).begins_with("0.05,0.5"),
		str(prop.get("hint_string", "")))
	tu.faction_balance_v2 = false


## The rebuild discount: nothing off, nothing at or above start power, `v2_rebuild_discount` of the deficit below it, raiders never.
func _test_rebuild_discount() -> void:
	var tu := Tuning.g()
	var sim := _fresh(1)
	var st := sim.faction_state("shipwrights")
	tu.faction_balance_v2 = false
	st.fleet = {}
	_check("discount, off: full price at zero power", sim.rebuild_price_factor(st) == 1.0)
	tu.faction_balance_v2 = true
	_check("discount, on: at zero power the whole discount", is_equal_approx(sim.rebuild_price_factor(st), 1.0 - tu.v2_rebuild_discount),
		str(sim.rebuild_price_factor(st)))
	var d := Factions.get_def("shipwrights")
	st.fleet = d.start_fleet.duplicate()
	_check("discount, on: start fleet pays full price", sim.rebuild_price_factor(st) == 1.0, str(sim.rebuild_price_factor(st)))
	var half := st.start_power * 0.5
	st.fleet = {"frigate": 1.0}
	var deficit := 1.0 - st.power() / st.start_power
	_check("discount, on: in between it follows the deficit (power %.1f of %.1f)" % [st.power(), st.start_power],
		is_equal_approx(sim.rebuild_price_factor(st), 1.0 - tu.v2_rebuild_discount * deficit) and half > 0.0, str(sim.rebuild_price_factor(st)))
	st.fleet = {"frigate": 1.0}
	_check("discount, on: raiders pay full price", sim.rebuild_price_factor(sim.faction_state("pirates")) == 1.0)
	# The build pays the discounted price: an empty fleet, ties by class name put the corvette (96) at the head.
	st.fleet = {}
	st.resources = 300.0
	sim.build_diag.clear()
	sim._build(st, d, 0.0)
	_check("discount, on: the head is paid at the discounted price", is_equal_approx(st.resources, 300.0 - 96.0 * (1.0 - tu.v2_rebuild_discount)),
		str(st.resources))
	tu.faction_balance_v2 = false
	st.fleet = {}
	st.resources = 300.0
	sim._build(st, d, 0.0)
	_check("discount, off: the same build pays 96", is_equal_approx(st.resources, 300.0 - 96.0), str(st.resources))


## The border attack commits `v2_attack_mult` times the force while the knob is on.
func _test_attack_mult() -> void:
	var tu := Tuning.g()
	var powers := {}
	for v2: bool in [false, true]:
		tu.faction_balance_v2 = v2
		var sim := _fresh(1)
		var st := sim.faction_state("shipwrights")
		st.fleet = {"frigate": 40.0, "corvette": 40.0, "cruiser": 10.0}
		var made := false
		for enemy: String in ["cranefolk", "salvagers"]:
			var before := sim.events.size()
			made = SimPlanner._plan_border(sim, "shipwrights", enemy, sim.rng(5)) or made
			if sim.events.size() > before:
				var e := sim.events[sim.events.size() - 1]
				var p := 0.0
				for c: Variant in e.force:
					p += ClassPower.row(str(c), "shipwrights")["power"] as float * float(e.force[c] as int)
				powers[v2] = p
				break
		_check("attack (v2 %s): a border attack was planned" % str(v2), made)
	if powers.has(false) and powers.has(true):
		_check("attack: the force with the knob on is larger (%.1f vs %.1f)" % [powers[true], powers[false]],
			(powers[true] as float) > (powers[false] as float))
	else:
		_check("attack: both settings planned a force", false, str(powers))
	tu.faction_balance_v2 = false


## A target whose attacks were repulsed is attacked with more force next time (knob on), and the count is saved with the timers.
func _test_escalation() -> void:
	var tu := Tuning.g()
	tu.faction_balance_v2 = true
	var sim := _fresh(1)
	sim.faction_state("shipwrights").fleet = {"frigate": 40.0, "corvette": 40.0, "cruiser": 10.0}
	var reach := sim.bfs_from(sim.owned_ids("shipwrights"), tu.attack_hops)
	var target := SimPlanner.best_target(sim, reach, "salvagers")
	_check("escalation: the test world has a target", target >= 0)
	var powers: Array[float] = []
	for repulses: int in [0, 4]:
		var s2 := _fresh(1)
		s2.faction_state("shipwrights").fleet = {"frigate": 40.0, "corvette": 40.0, "cruiser": 10.0}
		if repulses > 0:
			s2.timer("v2_repulses")[target] = repulses
		var before := s2.events.size()
		SimPlanner._plan_border(s2, "shipwrights", "salvagers", s2.rng(5))
		var p := 0.0
		if s2.events.size() > before:
			var e := s2.events[s2.events.size() - 1]
			for c: Variant in e.force:
				p += ClassPower.row(str(c), "shipwrights")["power"] as float * float(e.force[c] as int)
		powers.append(p)
		if repulses > 0:
			var back := FactionSim.from_dict(JSON.parse_string(JSON.stringify(s2.to_dict())) as Dictionary)
			_check("escalation: the repulse count survives a save", (back.timer("v2_repulses").get(target, 0) as int) == repulses,
				str(back.timer("v2_repulses")))
	_check("escalation: four repulses commit more force (%.1f vs %.1f)" % [powers[1], powers[0]], powers[1] > powers[0] and powers[0] > 0.0)
	tu.faction_balance_v2 = false
	var s3 := _fresh(1)
	s3.timer("v2_repulses")[target] = 4
	s3.faction_state("shipwrights").fleet = {"frigate": 40.0, "corvette": 40.0, "cruiser": 10.0}
	var s4 := _fresh(1)
	s4.faction_state("shipwrights").fleet = {"frigate": 40.0, "corvette": 40.0, "cruiser": 10.0}
	SimPlanner._plan_border(s3, "shipwrights", "salvagers", s3.rng(5))
	SimPlanner._plan_border(s4, "shipwrights", "salvagers", s4.rng(5))
	_check("escalation: off, the count changes nothing", s3.events.size() == s4.events.size() and (s3.events.is_empty()
		or (s3.events[s3.events.size() - 1] as SimEvent).force == (s4.events[s4.events.size() - 1] as SimEvent).force))


## A won border attack takes `v2_capture_mult` x as much control as before (knob on); knob off the factor is ignored.
func _test_capture_mult() -> void:
	var tu := Tuning.g()
	var keep := tu.v2_capture_mult
	var lost := {}
	for case_name: String in ["one", "mult", "off"]:
		tu.faction_balance_v2 = case_name != "off"
		tu.v2_capture_mult = 1.0 if case_name == "one" else 1.5
		var sim := _fresh(1)
		sim.faction_state("shipwrights").fleet = {"frigate": 40.0, "corvette": 40.0, "cruiser": 10.0}
		var before := sim.events.size()
		SimPlanner._plan_border(sim, "shipwrights", "salvagers", sim.rng(5))
		if sim.events.size() == before:
			_check("capture (%s): a border attack was planned" % case_name, false)
			continue
		var e := sim.events[sim.events.size() - 1]
		var c0 := sim.record(e.target).control
		sim._conclude(e, {"win": false}, sim.t + 1.0)   # win = the defence's: false = the attackers prevail
		lost[case_name] = c0 - sim.record(e.target).control
	if lost.size() == 3:
		_check("capture: x1.5 takes 1.5 times the control (%.2f vs %.2f)" % [lost["mult"], lost["one"]],
			(lost["one"] as float) > 0.0 and is_equal_approx(lost["mult"] as float, 1.5 * (lost["one"] as float)), str(lost))
		_check("capture: knob off, the factor is ignored", is_equal_approx(lost["off"] as float, lost["one"] as float), str(lost))
	tu.faction_balance_v2 = false
	tu.v2_capture_mult = keep


## The protection of a flipped system: `flip_protect_h` with the knob off, `v2_flip_protect_h` with it on (a counter-attack waits for it).
func _test_flip_protect() -> void:
	var tu := Tuning.g()
	var keep := tu.v2_flip_protect_h
	tu.v2_flip_protect_h = 1.0
	var sim := _fresh(1)
	var sid := 1
	var rec := sim.record(sid)
	rec.flipped_at = 100.0
	sim.t = 100.0 + 0.5 * 3600.0
	tu.faction_balance_v2 = true
	_check("flip protect, on: protected inside v2_flip_protect_h", SimTerritory.is_protected(sim, sid))
	sim.t = 100.0 + 1.1 * 3600.0
	_check("flip protect, on: free after v2_flip_protect_h (%.1f h)" % SimTerritory.protect_h(),
		not SimTerritory.is_protected(sim, sid) and is_equal_approx(SimTerritory.protect_h(), 1.0))
	tu.faction_balance_v2 = false
	_check("flip protect, off: still protected after 1.1 h, `flip_protect_h` rules (%.1f h)" % SimTerritory.protect_h(),
		SimTerritory.is_protected(sim, sid) and is_equal_approx(SimTerritory.protect_h(), tu.flip_protect_h))
	tu.v2_flip_protect_h = keep


## Force a `_plan_border` of shipwrights on salvagers commits (0.0 when nothing was planned); `repulses` is the count on the target.
func _siege_power(repulses: int, setup: Callable = Callable()) -> Array:
	var sim := _fresh(1)
	sim.faction_state("shipwrights").fleet = {"frigate": 40.0, "corvette": 40.0, "cruiser": 10.0}
	for sys: int in sim.owned_ids("salvagers"):
		sim.faction_state("salvagers").garrison[sys] = 60.0   # a defence worth sieging: margin x 60 is more than the plain force
	var reach := sim.bfs_from(sim.owned_ids("shipwrights"), Tuning.g().attack_hops)
	var target := SimPlanner.best_target(sim, reach, "salvagers")
	if repulses > 0:
		sim.timer("v2_repulses")[target] = repulses
	if setup.is_valid():
		setup.call(sim)
	var before := sim.events.size()
	var sent := SimPlanner._plan_border(sim, "shipwrights", "salvagers", sim.rng(5))
	var p := 0.0
	if sim.events.size() > before:
		var e := sim.events[sim.events.size() - 1]
		for c: Variant in e.force:
			p += ClassPower.row(str(c), "shipwrights")["power"] as float * float(e.force[c] as int)
	return [p, sent, sim.defence_power(target), sim]


## After `v2_siege_after` repulses the attack is sized against the defence (margin), at most one per pair and gap, never on a small
## or weak defender, and it is not sent when it would take more than `v2_siege_share` of the strike power.
func _test_siege() -> void:
	var tu := Tuning.g()
	var keep := [tu.v2_siege_after, tu.v2_siege_margin, tu.v2_siege_share, tu.v2_siege_gap_h, tu.v2_siege_min_systems, tu.v2_siege_defender_min]
	tu.faction_balance_v2 = true
	tu.v2_siege_after = 3
	tu.v2_siege_margin = 1.5
	tu.v2_siege_share = 1.0
	tu.v2_siege_gap_h = 4.0
	tu.v2_siege_min_systems = 0
	tu.v2_siege_defender_min = 0.0
	tu.v2_siege_after = 0
	var base: Array = _siege_power(3)   # the same repulse count with the siege off: the plain, escalated attack
	var early: Array = _siege_power(2)
	tu.v2_siege_after = 3
	var below: Array = _siege_power(2)
	var sieged: Array = _siege_power(3)
	var defence := sieged[2] as float
	_check("siege: the test world has a defended target (defence %.1f)" % defence, defence > 0.0 and (base[0] as float) > 0.0)
	_check("siege: the plain attack is below margin x defence (%.1f < %.1f), so the siege has work" % [base[0], 1.5 * defence],
		(base[0] as float) < 1.5 * defence)
	_check("siege: under 3 repulses it is the plain attack (%.1f)" % below[0], is_equal_approx(below[0] as float, early[0] as float))
	# Whole ships: the force may fall a ship short of the sized power, never far.
	var reach_min := 1.5 * defence * 0.9
	_check("siege: after 3 repulses the force reaches about margin x defence (%.1f of %.1f)" % [sieged[0], 1.5 * defence],
		(sieged[0] as float) >= reach_min and (sieged[0] as float) > (base[0] as float))
	var gaps := (sieged[3] as FactionSim).timer("v2_siege_t")
	_check("siege: the pair's last siege is on the timer", gaps.has(FactionSim.pair_key("shipwrights", "salvagers")), str(gaps))
	# Gap: a siege 1 h ago blocks the next one, one 5 h ago does not.
	var key := FactionSim.pair_key("shipwrights", "salvagers")
	var blocked: Array = _siege_power(3, func(sim: FactionSim) -> void: sim.timer("v2_siege_t")[key] = sim.t - 3600.0)
	_check("siege: inside the gap the attack stays plain (%.1f vs %.1f)" % [blocked[0], base[0]], is_equal_approx(blocked[0] as float, base[0] as float))
	var free: Array = _siege_power(3, func(sim: FactionSim) -> void: sim.timer("v2_siege_t")[key] = sim.t - 5.0 * 3600.0)
	_check("siege: after the gap it sieges again (%.1f)" % free[0], (free[0] as float) >= reach_min and (free[0] as float) > (base[0] as float))
	# A defender with fewer systems than the minimum is not besieged.
	tu.v2_siege_min_systems = 99
	var small: Array = _siege_power(3)
	_check("siege: a defender under v2_siege_min_systems is not besieged", is_equal_approx(small[0] as float, base[0] as float))
	tu.v2_siege_min_systems = 0
	# A defender under v2_siege_defender_min x start power is not besieged.
	tu.v2_siege_defender_min = 1.5
	var weak: Array = _siege_power(3, func(sim: FactionSim) -> void: sim.faction_state("salvagers").fleet = {"corvette": 1.0})
	_check("siege: a weakened defender is not besieged (%.1f)" % weak[0], is_equal_approx(weak[0] as float, base[0] as float))
	tu.v2_siege_defender_min = 0.0
	# Needing more than the share it may commit: not sent at all.
	tu.v2_siege_margin = 2.0
	tu.v2_siege_share = 0.1
	var cant: Array = _siege_power(3)
	_check("siege: more than v2_siege_share of the strike power is needed, nothing is sent", cant[1] == false and is_equal_approx(cant[0] as float, 0.0), str(cant[0]))
	# Off: the count never sieges.
	tu.faction_balance_v2 = false
	tu.v2_siege_margin = 1.5
	tu.v2_siege_share = 1.0
	var off: Array = _siege_power(3)
	var off0: Array = _siege_power(0)
	_check("siege, off: the repulse count changes nothing", is_equal_approx(off[0] as float, off0[0] as float))
	tu.v2_siege_after = keep[0]
	tu.v2_siege_margin = keep[1]
	tu.v2_siege_share = keep[2]
	tu.v2_siege_gap_h = keep[3]
	tu.v2_siege_min_systems = keep[4]
	tu.v2_siege_defender_min = keep[5]


## Growth above the start power leaves `v2_build_reserve` x res_cap in the treasury; rebuilding below it and raiders do not.
func _test_build_reserve() -> void:
	var tu := Tuning.g()
	var keep := tu.v2_build_reserve
	tu.v2_build_reserve = 0.1
	var sim := _fresh(1)
	var st := sim.faction_state("shipwrights")
	var d := Factions.get_def("shipwrights")
	tu.faction_balance_v2 = true
	var reserve := 0.1 * tu.res_cap
	_check("reserve, on: below the start power nothing is held back", sim.build_reserve(st, st.start_power * 0.5) == 0.0)
	_check("reserve, on: at the start power %.0f credits are held back" % reserve, is_equal_approx(sim.build_reserve(st, st.start_power), reserve))
	_check("reserve, on: raiders hold nothing back", sim.build_reserve(sim.faction_state("pirates"), 1000.0) == 0.0)
	tu.faction_balance_v2 = false
	_check("reserve, off: nothing is held back", sim.build_reserve(st, st.start_power) == 0.0)
	# A build above the start power does not touch the reserve.
	tu.faction_balance_v2 = true
	st.fleet = d.start_fleet.duplicate()
	var pw := st.power()
	st.resources = reserve + 1.0
	var fleet0 := st.fleet.duplicate()
	sim._build(st, d, pw)
	_check("reserve, on: with the reserve plus 1 credit nothing is built", st.fleet == fleet0 and st.resources == reserve + 1.0, str(st.resources))
	st.resources = reserve + 5000.0
	sim._build(st, d, pw)
	_check("reserve, on: with a surplus it builds and keeps the reserve (%.0f)" % st.resources, st.fleet != fleet0 and st.resources >= reserve - 0.001)
	tu.faction_balance_v2 = false
	tu.v2_build_reserve = keep


## The shipped defaults of the S5 levers (the soak was run with these): a change here is a new soak.
func _test_defaults_pinned() -> void:
	var tu := Tuning.new()
	_check("defaults: v2_flip_protect_h %.2f" % tu.v2_flip_protect_h, is_equal_approx(tu.v2_flip_protect_h, FLIP_PROTECT))
	_check("defaults: siege after %d, margin %.2f, share %.2f, defender_min %.2f, gap %.2f h, min systems %d" % [tu.v2_siege_after,
		tu.v2_siege_margin, tu.v2_siege_share, tu.v2_siege_defender_min, tu.v2_siege_gap_h, tu.v2_siege_min_systems],
		tu.v2_siege_after == SIEGE_AFTER and is_equal_approx(tu.v2_siege_margin, SIEGE_MARGIN) and is_equal_approx(tu.v2_siege_share, SIEGE_SHARE)
		and is_equal_approx(tu.v2_siege_defender_min, SIEGE_DEFENDER_MIN) and is_equal_approx(tu.v2_siege_gap_h, SIEGE_GAP_H)
		and tu.v2_siege_min_systems == SIEGE_MIN_SYSTEMS)
	_check("defaults: v2_build_reserve %.2f" % tu.v2_build_reserve, is_equal_approx(tu.v2_build_reserve, BUILD_RESERVE))
	# S13 sync (2026-12-15): the fbal knobs ship at the cell of the arm fbal (docs/decisions.md 2026-12-14 faction balance out of sample); main ships them at 0.
	_check("defaults: the fbal knobs ship at the arm fbal (fill %.2f, per_h %.3f, abs %.2f)" % [tu.v2_expand_fill, tu.v2_expand_per_h, tu.v2_growth_cap_abs],
		is_equal_approx(tu.v2_expand_fill, 1.4) and is_equal_approx(tu.v2_expand_per_h, 0.05) and is_equal_approx(tu.v2_growth_cap_abs, 2.4))


## Every arm of the nightly soak runs with the knob on (docs/plan-sandbox-track.md: the lab and the layers run with it).
func _test_experiment_has_knob() -> void:
	var exp := JSON.parse_string(FileAccess.get_file_as_string("res://data/lab/soak-a.json")) as Dictionary
	var ok := true
	for arm_v: Variant in [exp["control"]] + (exp["treatments"] as Array):
		var tun := ((arm_v as Dictionary).get("overrides", {}) as Dictionary).get("tuning", {}) as Dictionary
		ok = ok and tun.get("faction_balance_v2", false) == true
	_check("soak-a.json: the knob is on in every arm", ok)


## W15 in the bench is cap-aware like layer A: a power above 2.5 x start but within the faction's fleet cap is in band.
func _test_bench_band_cap_aware() -> void:
	var run := SimBench.run(1, 0.25, 5, false, "")
	var caps := run["cap_ratio"] as Dictionary
	var terr := run["territorial"] as Array
	var f := "shipwrights"   # fleet cap 2.8 x start power on seed 1
	var over := 2.5 + 0.5 * maxf((caps[f] as float) - 2.5, 0.0)
	_check("bench: the run records fleet_cap / start power per territorial faction", caps.size() == terr.size() and (caps[f] as float) > 0.0, str(caps))
	_check("bench: a test faction has room between 2.5 x start and its cap", (caps[f] as float) > 2.5, str(caps))
	for s: Variant in run["samples"] as Array:
		((s as Dictionary)["power"] as Dictionary)[f] = over
	var m := SimBench.seed_metrics(run)
	var share_in := 100.0 * float(terr.size() - 1) / float(terr.size())
	_check("bench: above 2.5 x start but under the cap counts as in band", (m["faction_band_pct"] as float) >= share_in - 1.0e-6 and over > 2.5,
		str(m["faction_band_pct"]))
	var cap_was := caps[f] as float   # `caps` is the run's own dictionary: read the value before it is overwritten below
	(run["cap_ratio"] as Dictionary)[f] = 2.0
	var m2 := SimBench.seed_metrics(run)
	_check("bench: a cap below 2.5 x start leaves the old top of the band", cap_was > 2.5 and (m2["faction_band_pct"] as float) < (m["faction_band_pct"] as float),
		"cap %.2f, band %s -> %s" % [cap_was, str(m["faction_band_pct"]), str(m2["faction_band_pct"])])


## The growth bound: a territorial faction stops building at `v2_growth_cap` x its start power when that is below its fleet cap.
func _test_growth_cap() -> void:
	var tu := Tuning.g()
	var keep := tu.v2_growth_cap
	var keep_abs := tu.v2_growth_cap_abs
	tu.v2_growth_cap_abs = 0.0   # the absolute bound (2.4 since the S13 sync) is the case of _test_growth_cap_abs; this one tests the relative bound alone
	var sim := _fresh(1)
	var st := sim.faction_state("shipwrights")
	var d := Factions.get_def("shipwrights")
	tu.faction_balance_v2 = false
	_check("growth cap, off: the fleet cap", sim.growth_cap(st, d) == d.fleet_cap)
	tu.faction_balance_v2 = true
	tu.v2_growth_cap = 2.0
	_check("growth cap, on: %.1f x start power (%.1f) under the fleet cap (%.1f)" % [tu.v2_growth_cap, sim.growth_cap(st, d), d.fleet_cap],
		is_equal_approx(sim.growth_cap(st, d), 2.0 * st.start_power) and sim.growth_cap(st, d) < d.fleet_cap)
	tu.v2_growth_cap = 4.0
	_check("growth cap, on: never above the fleet cap", sim.growth_cap(st, d) == d.fleet_cap)
	_check("growth cap, on: raiders keep their fleet cap", sim.growth_cap(sim.faction_state("pirates"), Factions.get_def("pirates"))
		== Factions.get_def("pirates").fleet_cap)
	# A faction between the bound and its fleet cap builds nothing with the knob on, and builds with it off.
	tu.v2_growth_cap = 2.0
	var fp := ClassPower.row("frigate", "shipwrights")["power"] as float
	st.fleet = {"frigate": ceilf(2.1 * st.start_power / fp)}
	var fleet0 := st.fleet.duplicate()
	var pw := st.power()
	_check("growth cap: the test fleet sits between the bound and the fleet cap (%.1f in %.1f..%.1f)" % [pw, 2.0 * st.start_power, d.fleet_cap],
		pw > 2.0 * st.start_power and pw + 5.0 < d.fleet_cap)
	st.resources = 3000.0
	sim._build(st, d, pw)
	_check("growth cap, on: nothing is built above the bound", st.fleet == fleet0 and st.resources == 3000.0, str(st.fleet))
	tu.faction_balance_v2 = false
	sim._build(st, d, pw)
	_check("growth cap, off: the same faction builds", st.fleet != fleet0, str(st.fleet))
	tu.faction_balance_v2 = false
	tu.v2_growth_cap = keep
	tu.v2_growth_cap_abs = keep_abs


# --- fbal: the expansion ceiling, the expansion rate and the absolute growth bound ------------------------------------------

## The ceiling's inputs: systems held by the territorial factions and the sum of their start systems.
func _held_and_start(sim: FactionSim) -> Vector2i:
	var held := 0
	var start := 0
	for f in sim.faction_ids():
		if SimTerritory.is_territorial(f):
			held += sim.owned_ids(f).size()
			start += sim.faction_state(f).start_systems
	return Vector2i(held, start)


func _expand_events(sim: FactionSim) -> Array[SimEvent]:
	var out: Array[SimEvent] = []
	for e in sim.events:
		if e.kind == SimEvent.Kind.EXPAND:
			out.append(e)
	return out


## The three knobs at 0 with the faction knob on: the world is the one before they existed.
func _test_fbal_zero_is_neutral() -> void:
	var tu := Tuning.g()
	tu.faction_balance_v2 = true
	tu.econ_enabled = false
	tu.v2_expand_fill = 0.0
	tu.v2_expand_per_h = 0.0
	tu.v2_growth_cap_abs = 0.0
	var a := _fresh(1)
	_run_hours(a)
	_check("fbal zero: v2 on, the three knobs at 0, faction hash of seed 1 after 20 h is unchanged", a.fingerprint() == HASH_FACTION_V2_S1, "%x" % a.fingerprint())
	tu.faction_balance_v2 = false


## `v2_expand_fill`: no EXPAND is planned at the ceiling, one is planned just under it, and an expansion that was already
## pending when the ceiling was reached ends as 'full' without flipping anything.
func _test_expand_fill() -> void:
	var tu := Tuning.g()
	tu.faction_balance_v2 = true
	tu.v2_expand_per_h = 1000.0   # a chance of 1 per tick: every peaceful faction plans one
	tu.v2_expand_fill = 0.0
	var sim := _fresh(1)
	SimPlanner._expansions(sim)
	var free := _expand_events(sim)
	_check("fill off: every peaceful faction plans an expansion (%d)" % free.size(), free.size() >= 1)
	var hs := _held_and_start(sim)
	_check("fresh: the territorial factions hold exactly their start systems", hs.x == hs.y and hs.y > 0, str(hs))
	var sim2 := _fresh(1)
	tu.v2_expand_fill = 1.0
	SimPlanner._expansions(sim2)
	_check("fill 1.0 at the start (held == start): no expansion is planned", _expand_events(sim2).is_empty())
	var sim3 := _fresh(1)
	tu.v2_expand_fill = 1.0 + 1.0 / float(hs.y) + 1.0e-6   # room for exactly one more system
	SimPlanner._expansions(sim3)
	_check("fill one system above the start: expansions are planned", not _expand_events(sim3).is_empty())
	# In flight: planned under a roomy ceiling, the ceiling falls to the held count before the event resolves.
	var sim4 := _fresh(1)
	tu.v2_expand_fill = 3.0
	SimPlanner._expansions(sim4)
	var evs := _expand_events(sim4)
	_check("in flight: an expansion is pending", not evs.is_empty())
	var e := evs[0]
	var target_owner_before := sim4.owner(e.target)
	tu.v2_expand_fill = 1.0
	sim4._do_expand(e)
	_check("in flight: past the ceiling the pending expansion ends 'full'", (e.result as Dictionary).get("cancelled", "") == "full" and e.phase == SimEvent.Phase.DONE,
		str(e.result))
	_check("in flight: nothing changed hands", sim4.owner(e.target) == target_owner_before and int(sim4.stats.get("expansions", 0) as int) == 0)
	# Knob on but fill 0 (off): the same event resolves as before and flips the system.
	var sim5 := _fresh(1)
	tu.v2_expand_fill = 3.0
	SimPlanner._expansions(sim5)
	var e5 := _expand_events(sim5)[0]
	tu.v2_expand_fill = 0.0
	sim5._do_expand(e5)
	_check("in flight, fill off: the expansion flips the system", (e5.result as Dictionary).get("flipped", false) == true and int(sim5.stats.get("expansions", 0) as int) == 1,
		str(e5.result))
	# The knob acts only with faction_balance_v2.
	tu.faction_balance_v2 = false
	tu.v2_expand_fill = 1.0
	var keep_rate := tu.expand_per_h
	tu.expand_per_h = 1000.0
	var sim6 := _fresh(1)
	SimPlanner._expansions(sim6)
	_check("fill with faction_balance_v2 off does nothing", not _expand_events(sim6).is_empty())
	tu.expand_per_h = keep_rate
	tu.v2_expand_fill = 0.0
	tu.v2_expand_per_h = 0.0
	tu.faction_balance_v2 = false


## `v2_expand_per_h`: with the faction knob on and the value above 0 it is the chance per hour; at 0 `expand_per_h` stays; off, never.
func _test_expand_rate() -> void:
	var tu := Tuning.g()
	var keep := tu.expand_per_h
	tu.v2_expand_fill = 0.0
	tu.expand_per_h = 0.0
	tu.v2_expand_per_h = 1000.0
	tu.faction_balance_v2 = true
	var on := _fresh(1)
	SimPlanner._expansions(on)
	_check("rate: v2 on and v2_expand_per_h set: expansions are planned although expand_per_h is 0", not _expand_events(on).is_empty())
	tu.faction_balance_v2 = false
	var off := _fresh(1)
	SimPlanner._expansions(off)
	_check("rate: v2 off: v2_expand_per_h is ignored", _expand_events(off).is_empty())
	tu.faction_balance_v2 = true
	tu.expand_per_h = 1000.0
	tu.v2_expand_per_h = 0.0
	var fall := _fresh(1)
	SimPlanner._expansions(fall)
	_check("rate: v2 on and v2_expand_per_h 0: expand_per_h is used", not _expand_events(fall).is_empty())
	tu.expand_per_h = keep
	tu.v2_expand_per_h = 0.0
	tu.faction_balance_v2 = false


## `v2_growth_cap_abs`: min(fleet cap, v2_growth_cap x start, max(start, abs x the smallest territorial start power)).
func _test_growth_cap_abs() -> void:
	var tu := Tuning.g()
	var keep := tu.v2_growth_cap
	tu.faction_balance_v2 = true
	tu.v2_growth_cap = 1.6
	tu.v2_growth_cap_abs = 0.0
	var sim := _fresh(1)
	var lo := INF
	for f in sim.faction_ids():
		if SimTerritory.is_territorial(f):
			lo = minf(lo, sim.faction_state(f).start_power)
	var ship := sim.faction_state("shipwrights")
	var ds := Factions.get_def("shipwrights")
	var before := sim.growth_cap(ship, ds)
	_check("abs off: the shipwrights stop at 1.6 x start (%.1f)" % before, is_equal_approx(before, minf(ds.fleet_cap, 1.6 * ship.start_power)))
	tu.v2_growth_cap_abs = 2.2
	var want := minf(minf(ds.fleet_cap, 1.6 * ship.start_power), maxf(ship.start_power, 2.2 * lo))
	_check("abs 2.2: the shipwrights stop at 2.2 x the smallest start power (%.1f of %.1f, was %.1f)" % [sim.growth_cap(ship, ds), 2.2 * lo, before],
		is_equal_approx(sim.growth_cap(ship, ds), want) and sim.growth_cap(ship, ds) < before)
	_check("abs 2.2: with the start powers 18 and 30 that is 39.6", not is_equal_approx(lo, 18.0) or is_equal_approx(sim.growth_cap(ship, ds), 39.6),
		"lo %.2f cap %.2f" % [lo, sim.growth_cap(ship, ds)])
	for f: String in ["cranefolk", "salvagers"]:
		var st := sim.faction_state(f)
		var d := Factions.get_def(f)
		_check("abs 2.2: %s keep 1.6 x start (%.1f)" % [f, sim.growth_cap(st, d)], is_equal_approx(sim.growth_cap(st, d), minf(d.fleet_cap, 1.6 * st.start_power)))
	tu.v2_growth_cap_abs = 1.0
	_check("abs 1.0: never below the faction's own start power", sim.growth_cap(ship, ds) >= ship.start_power - 1.0e-9)
	tu.faction_balance_v2 = false
	tu.v2_growth_cap_abs = 2.2
	_check("abs with faction_balance_v2 off: the fleet cap", sim.growth_cap(ship, ds) == ds.fleet_cap)
	_check("abs: raiders keep their fleet cap", sim.growth_cap(sim.faction_state("pirates"), Factions.get_def("pirates")) == Factions.get_def("pirates").fleet_cap)
	tu.v2_growth_cap_abs = 0.0
	tu.v2_growth_cap = keep
