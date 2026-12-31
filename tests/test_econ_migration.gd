extends SceneTree
## S12 (docs/plan-sandbox-track.md): a world saved while the economy was off and loaded with it on. The economy keeps its own clocks
## (`EconSim.t`, one `t` per site, the shipment times); while `econ_enabled` is off nothing steps them, so after hours of faction
## time they sit hours behind the world clock. The closed-form site step has no dt cap, so the first step after the switch would
## eat or grow hours at once (crew drains the supplies, lines run empty). The fix is a rebase through `EconSim.shift` on the first
## econ tick after the switch and after the load, never a dt cap (that would move `MAIN_HASH_2H`).
## Also pins the `VOXELRAUM_ECON` override (`Tuning.g()` reads it once) and the previous-value restore helper.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_migration.gd

const TICK_S := 10.0
const PRE_HOURS := 3
const RUN_HOURS := 2
## Bounds of the plan row: after 2 h the stock stays within 10 % of the fresh stock, no site falls under 0.25 x its target.
const STOCK_BAND := 0.10
const SITE_FLOOR := 0.25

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
	var was := Tuning.g().econ_enabled
	for seed_value: int in [1, 2, 3]:
		_test_migration(seed_value)
	Tuning.g().econ_enabled = was
	_test_override()
	_test_rebase_bounds()
	print("econ migration: failed=%d" % _failed)
	quit(1 if _failed > 0 else 0)


static func _ctx() -> Dictionary:
	return {"home_defence": SimBench.home_defence(5, false), "home_external": false, "player_system": -1, "rep": {}, "pirate_level": 0}


## Price-weighted stock of every site over price-weighted target: {"sum_ratio", "min_site", "min_item"}.
func _levels(e: EconSim) -> Dictionary:
	var have := 0.0
	var want := 0.0
	var min_site := 1.0e9
	var min_item := 1.0e9
	var worst := ""
	for sid: int in e.sites:
		var d := e.sites[sid] as EconSiteDef
		var h := 0.0
		var w := 0.0
		for it in d.items():
			var price := Economy.BASE_PRICE[it] as float
			var tg := e.target(sid, it)
			h += e.stock(sid, it) * price
			w += tg * price
			if tg > 0.0 and e.stock(sid, it) / tg < min_item:
				min_item = e.stock(sid, it) / tg
				worst = "site %d %s" % [sid, it]
		have += h
		want += w
		if w > 0.0:
			min_site = minf(min_site, h / w)
	return {"have": have, "want": want, "min_site": min_site, "min_item": min_item, "worst": worst}


## Made and used units of the ledger, priced.
func _booked(e: EconSim) -> Dictionary:
	var led := e.ledger()
	var made := 0.0
	var used := 0.0
	for it in Economy.ITEMS:
		made += (led[it]["made"] as float) * (Economy.BASE_PRICE[it] as float)
		used += (led[it]["used"] as float) * (Economy.BASE_PRICE[it] as float)
	return {"made": made, "used": used}


## One world: `PRE_HOURS` of faction time with the economy off, saved through JSON, loaded, the economy switched on, `RUN_HOURS`
## stepped. The control is the same load with a fresh economy bound at the load time (what a new game would hold).
func _test_migration(seed_value: int) -> void:
	var tu := Tuning.g()
	tu.econ_enabled = false
	var g := Galaxy.generate(seed_value, Factions.all())
	var sim := FactionSim.fresh(g, Factions.all())
	var ctx := _ctx()
	for k in PRE_HOURS * 360:
		var now := float(k + 1) * TICK_S
		sim.advance(now, ctx)
		sim.econ_tick({"now": now + 0.5 * TICK_S, "home_offers": {}})
	_check("seed %d: with the economy off the econ clock did not move" % seed_value, sim.econ.t == 0.0 and sim.econ.tick_no == 0, "t %f" % sim.econ.t)
	var save := JSON.parse_string(JSON.stringify(sim.to_dict())) as Dictionary
	var mig := FactionSim.from_dict(save)
	mig.bind(g)
	var ctl := FactionSim.from_dict(save)
	ctl.bind(g)
	var owners := {}
	for info in g.systems:
		owners[info.id] = info.faction
	ctl.econ = EconSim.fresh(g, owners, ctl.t)
	var fresh_levels := _levels(ctl.econ)
	_check("seed %d: the loaded economy is %d h behind the world clock" % [seed_value, PRE_HOURS], mig.t - mig.econ.t >= float(PRE_HOURS) * 3600.0 - 1.0, "%f vs %f" % [mig.t, mig.econ.t])
	tu.econ_enabled = true
	for k in RUN_HOURS * 360:
		var now := mig.t + TICK_S
		mig.advance(now, ctx)
		mig.econ_tick({"now": now + 0.5 * TICK_S, "home_offers": {}})
		var now_c := ctl.t + TICK_S
		ctl.advance(now_c, ctx)
		ctl.econ_tick({"now": now_c + 0.5 * TICK_S, "home_offers": {}})
	tu.econ_enabled = false
	var lm := _levels(mig.econ)
	var lc := _levels(ctl.econ)
	var share_m := (lm["have"] as float) / (fresh_levels["have"] as float)
	var share_c := (lc["have"] as float) / (fresh_levels["have"] as float)
	var bm := _booked(mig.econ)
	var bc := _booked(ctl.econ)
	print("  seed %d after %d h: migrated %.3f of fresh stock (control %.3f), worst site %.3f of target (control %.3f), worst item %.3f (control %.3f)" % [
			seed_value, RUN_HOURS, share_m, share_c, lm["min_site"] as float, lc["min_site"] as float, lm["min_item"] as float, lc["min_item"] as float])
	print("  seed %d booked over %d h (priced): migrated made %.0f used %.0f, control made %.0f used %.0f; worst item %s (control %s)" % [
			seed_value, RUN_HOURS, bm["made"] as float, bm["used"] as float, bc["made"] as float, bc["used"] as float, lm["worst"] as String, lc["worst"] as String])
	_check("seed %d: the clock gap books no phantom production (made %.0f vs %.0f of the fresh control)" % [seed_value, bm["made"] as float, bc["made"] as float],
			absf((bm["made"] as float) / (bc["made"] as float) - 1.0) <= STOCK_BAND, "%f" % ((bm["made"] as float) / (bc["made"] as float)))
	_check("seed %d: the clock gap books no phantom consumption (used %.0f vs %.0f)" % [seed_value, bm["used"] as float, bc["used"] as float],
			absf((bm["used"] as float) / (bc["used"] as float) - 1.0) <= STOCK_BAND, "%f" % ((bm["used"] as float) / (bc["used"] as float)))
	_check("seed %d: no site stock under %.2f x its target after %d h (worst %.3f at %s)" % [seed_value, SITE_FLOOR, RUN_HOURS, lm["min_item"] as float, lm["worst"] as String],
			(lm["min_item"] as float) >= SITE_FLOOR, "%.3f" % (lm["min_item"] as float))
	_check("seed %d: the migrated stock is within %d %% of the fresh stock after %d h (%.3f)" % [seed_value, roundi(STOCK_BAND * 100.0), RUN_HOURS, share_m],
			absf(share_m - 1.0) <= STOCK_BAND, "%.3f" % share_m)
	_check("seed %d: no site under %.2f x its target after %d h (worst %.3f)" % [seed_value, SITE_FLOOR, RUN_HOURS, lm["min_site"] as float],
			(lm["min_site"] as float) >= SITE_FLOOR, "%.3f" % (lm["min_site"] as float))
	_check("seed %d: the clocks followed the world clock" % seed_value, mig.t - mig.econ.t < 2.0 * tu.sim_tick_s + float(tu.econ_stride) * tu.sim_tick_s, "%f vs %f" % [mig.t, mig.econ.t])



## `VOXELRAUM_ECON=0|1` decides the starting value of a Tuning instance, unset leaves it alone, anything else is ignored.
func _test_override() -> void:
	var prev := OS.get_environment("VOXELRAUM_ECON")
	for case: Array in [["1", false, true], ["0", true, false], ["", true, true], ["", false, false], ["x", false, false], ["x", true, true]]:
		var t := Tuning.new()
		t.econ_enabled = case[1] as bool
		if (case[0] as String) == "":
			OS.unset_environment("VOXELRAUM_ECON")
		else:
			OS.set_environment("VOXELRAUM_ECON", case[0] as String)
		Tuning._apply_env(t)
		_check("override VOXELRAUM_ECON=%s on a Tuning with econ_enabled=%s gives %s" % [case[0], str(case[1]), str(case[2])], t.econ_enabled == (case[2] as bool), str(t.econ_enabled))
	if prev == "":
		OS.unset_environment("VOXELRAUM_ECON")
	else:
		OS.set_environment("VOXELRAUM_ECON", prev)


## The rebase moves only a real gap (more than `EconSim.STALE_S`); `EconSim.step` itself has no cap and no rebase (`MAIN_HASH_2H`).
func _test_rebase_bounds() -> void:
	var g := Galaxy.generate(1, Factions.all())
	var sim := FactionSim.fresh(g, Factions.all())
	var e := sim.econ
	_check("rebase: a lag of one tick does nothing", not e.rebase(TICK_S) and e.t == 0.0)
	_check("rebase: a lag at the bound does nothing", not e.rebase(EconSim.STALE_S) and e.t == 0.0)
	var sid: int = e.sites.keys()[0]
	var t0 := (e.site_state[sid] as Dictionary)["t"] as float
	_check("rebase: a gap over the bound moves the clock and every site by the gap", e.rebase(3600.0) and e.t == 3600.0
			and ((e.site_state[sid] as Dictionary)["t"] as float) == t0 + 3600.0)
	_check("rebase: nothing left to move right after it", not e.rebase(3600.0 + TICK_S))
