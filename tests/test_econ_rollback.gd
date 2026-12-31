extends SceneTree
## S13 rollback guard (docs/plan-sandbox-track.md S13, "Switch-on procedure and rollback"): with every knob that S13 flipped put back to its
## value on main before the switch-on (`ALL_OFF`), the economy and faction hashes are byte for byte those of main d5d2bed. A rollback of the
## defaults is therefore exactly one commit, and this test stays in the gate to keep it true.
## It also pins the flip list itself: every key of `ALL_OFF` must differ from the shipped default (except the ones named in `STAYS_OFF`),
## so a default that slides back unnoticed fails here, and the hash of the shipped defaults is pinned next to it.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_rollback.gd

## Main d5d2bed, default knobs: econ_hash of seed 1 after 720 ticks of 10 s (`EconSim.step` alone, the way test_econ_candidates steps it).
const MAIN_ECON_2H := 0x5919bd4ffeb58b54
## The same run on the S13 defaults (measured on the branch at the golden commit).
const S13_ECON_2H := 0x6f3954f4d2cf10bc
## Faction fingerprint and econ fingerprint after 20 h (7200 ticks, `advance` then `econ_tick`), measured on main e016e80 and still main's at d5d2bed.
const HASH_FACTION_S1 := 0x3574fb518748fc59
const HASH_FACTION_S7 := 0x43b2add3d564d78f
const HASH_ECON_OFF_S1 := 0x3a2084e7ecd5e1be
const HASH_ECON_ON_S1 := 0x73af4c8155e9d85c
const HOURS := 20.0
const TICK_S := 10.0

const AllOff := preload("res://tests/econ_all_off.gd")
const ALL_OFF := AllOff.KNOBS
## Knobs that stay at their main value after the flip. Empty since the S13 sync: the detour (arm v3, frac 0.5) joined the flip list (decisions.md 2026-12-15 S13 sync).
const STAYS_OFF: Array[String] = []

var _failed := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var snap := LabKnobs.resolved()
	_test_flip_list()
	_test_shipped_hash()
	_test_all_off_econ()
	_test_all_off_factions()
	LabKnobs.restore(snap)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _all_off() -> void:
	AllOff.apply()


func _econ_hash_2h() -> int:
	var sim := FactionSim.fresh(Galaxy.generate(1, Factions.all()), Factions.all())
	for k in 720:
		sim.econ.step(sim, {"now": float(k + 1) * TICK_S + 0.5 * TICK_S, "home_offers": {}})
	return sim.econ.fingerprint()


func _ctx() -> Dictionary:
	return {"home_defence": {"turrets": 5, "turret_cells": [] as Array[Vector3i], "unprotected_share": 1.0, "turret_eq": 5.0,
		"turret_eq_each": 1.0, "shield": 0.0}, "home_external": false, "player_system": -1, "rep": {}, "pirate_level": 0}


## `advance` and `econ_tick` for `HOURS` game hours, the way `SimBench.run` steps them.
func _run_hours(seed_value: int) -> FactionSim:
	var sim := FactionSim.fresh(Galaxy.generate(seed_value, Factions.all()), Factions.all())
	var ts := Tuning.g().sim_tick_s
	var ctx := _ctx()
	for k in int(roundf(HOURS * 3600.0 / ts)):
		var now := float(k + 1) * ts
		sim.advance(now, ctx)
		sim.econ_tick({"now": now + 0.5 * ts, "home_offers": {}})
	return sim


func _test_flip_list() -> void:
	var tu := Tuning.g()
	var same: Array[String] = []
	var missing: Array[String] = []
	for k: String in ALL_OFF:
		var cur: Variant = tu.get(k)
		if cur == null:
			missing.append(k)
		elif cur == ALL_OFF[k] and not STAYS_OFF.has(k):
			same.append(k)
	_check("flip list: every flipped knob sits at its S13 value, not at the old one (%s)" % str(same), same.is_empty() and missing.is_empty(), str(missing))
	_check("flip list: the economy itself is on by default", tu.econ_enabled)
	_check("flip list: the detour is on with frac 0.5, the route rebuilds are spread over 3 ticks", tu.econ_detour and tu.econ_detour_frac == 0.5 and tu.econ_route_spread == 3)
	_check("flip list: the income knobs and the fbal values sit at the arm values", tu.econ_price_v2 and tu.econ_price_premium == 0.4 and tu.econ_price_depth == 100.0
			and tu.v2_expand_fill == 1.4 and tu.v2_growth_cap_abs == 2.4 and tu.v2_expand_per_h == 0.05)
	_check("flip list: the S13 values are the arm v3 plus tau 0.25",
			tu.econ_margin == 1.25 and tu.econ_route_hops == 10 and tu.econ_fill_h == 2.0 and tu.econ_sink_tau_h == 0.25
			and tu.econ_specialist_mult == 1.0 and tu.econ_start_surplus == 1.0)


func _test_shipped_hash() -> void:
	var h := _econ_hash_2h()
	_check("shipped defaults: econ_hash of a 2 h seed-1 run is the S13 golden (%x)" % h, h == S13_ECON_2H, "%x vs %x" % [h, S13_ECON_2H])
	_check("shipped defaults: it is not main's (the switch-on moves behaviour)", h != MAIN_ECON_2H)


func _test_all_off_econ() -> void:
	var snap := LabKnobs.resolved()
	_all_off()
	var h := _econ_hash_2h()
	_check("all off: econ_hash of a 2 h seed-1 run is main's (%x)" % h, h == MAIN_ECON_2H, "%x vs %x" % [h, MAIN_ECON_2H])
	LabKnobs.restore(snap)


func _test_all_off_factions() -> void:
	var snap := LabKnobs.resolved()
	_all_off()
	var tu := Tuning.g()
	var a := _run_hours(1)
	_check("all off: faction hash of seed 1 after 20 h is main's", a.fingerprint() == HASH_FACTION_S1, "%x" % a.fingerprint())
	_check("all off: econ hash of seed 1 after 20 h (economy off) is main's", a.econ.fingerprint() == HASH_ECON_OFF_S1, "%x" % a.econ.fingerprint())
	var b := _run_hours(7)
	_check("all off: faction hash of seed 7 after 20 h is main's", b.fingerprint() == HASH_FACTION_S7, "%x" % b.fingerprint())
	tu.econ_enabled = true
	var c := _run_hours(1)
	_check("all off: faction hash of seed 1 with the economy on is the same", c.fingerprint() == HASH_FACTION_S1, "%x" % c.fingerprint())
	_check("all off: econ hash of seed 1 after 20 h (economy on) is main's", c.econ.fingerprint() == HASH_ECON_ON_S1, "%x" % c.econ.fingerprint())
	LabKnobs.restore(snap)
