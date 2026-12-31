extends SceneTree
## Raiding a faction's station (docs/plan-sandbox-7-plunder.md, P1): being wanted, the fine, the first shot, the
## refusals, the raid with its hold, the patrols that answer it, and that no siege of the home follows.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_station_raid.gd

var _failed := 0
var _main: Main


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	StartScreen.shown = true
	Main.boot_state = GameState.new_game(1)
	SaveGame.dir_override = OS.get_user_data_dir().path_join("raid_saves")
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	for i in 4:
		await physics_frame
	_test_wanted()
	_test_siege()
	_test_hud_place()
	StationRaid.warn_s = StationRaid.WARN_S
	await _test_warning()
	StationRaid.warn_s = 0.0   # the other tests hit once and look at the answer
	await _test_first_hit()
	await _test_refusals()
	await _test_raid()
	await _test_patrols()
	await _test_after_leaving()
	await _test_barred()
	await _test_save(false)
	await _test_save(true)
	await _test_guards()
	await _test_fine()
	await _test_turrets_on_stations()
	await _test_turrets_on_a_nest()
	print("failed: ", _failed)
	await MpBoot.free_main(_main)
	SaveGame.dir_override = ""
	quit(1 if _failed > 0 else 0)


func _wait(frames: int) -> void:
	for i in frames:
		await physics_frame


## Clears what a test left behind: standing, hunts, raids and the system.
func _reset() -> void:
	var state := _main.state
	state.wanted.clear()
	state.raided.clear()
	state.reputation["salvagers"] = 0
	state.reputation["cranefolk"] = 0
	state.reputation["lumen"] = 0
	state.shelf_sold.clear()
	state.missions.clear()
	state.shared = {}
	state.credits = 100000
	_dock("")


## Builds and enters a system as the current one (no jump), as test_live_battle does.
func _enter(sid: int) -> SystemSpace:
	var sp := SystemSpace.new()
	sp.main = _main
	sp.plan_build(SystemContent.describe(_main.state.galaxy.get_system(sid), _main.state.galaxy))
	while not sp.step(INF, true):
		pass
	var old := _main.system
	_main.add_child(sp)
	_main.system = sp
	_main.state.current_system = sid
	if old != null and is_instance_valid(old) and old != sp:
		old.visible = false
		# The first one holds the player ship; the others go.
		if not old.is_ancestor_of(_main.player):
			old.queue_free()
	return sp


func _station(sp: SystemSpace, id: String) -> NpcStation:
	for st in sp.npc_stations():
		if st.station_id == id:
			return st
	return null


## Puts the player `dist` metres off the station, sturdy enough to sit out its guns.
func _near(st: NpcStation, dist := 900.0) -> void:
	var p := _main.player
	p.toughness = 100000.0
	p.shield_scale = 100000.0
	p.linear_velocity = Vector3.ZERO
	p.angular_velocity = Vector3.ZERO
	p.global_position = st.global_position + Vector3(0.0, 0.0, dist)
	p.reset_physics_interpolation()


func _hit(st: NpcStation, amount: float, source: Node = null) -> void:
	Combat.current.hit_landed.emit(source if source != null else _main.player, st, Damage.Layer.HULL, amount, st.global_position)


## Docks him as `Main` would.
func _dock(id: String) -> void:
	_main.docked_at = id
	Seats.of(_main).set_docked("local", id)


func _submit(cmd: String, args: Dictionary) -> CmdResult:
	return Commands.of(_main).submit("local", cmd, args, "ui")


func _crates(sp: Node) -> Array[LootContainer]:
	var out: Array[LootContainer] = []
	for n in get_nodes_in_group("loot"):
		if sp.is_ancestor_of(n) and not n.is_queued_for_deletion():
			out.append(n as LootContainer)
	return out


func _test_wanted() -> void:
	_reset()
	var state := _main.state
	var t0 := state.world_time
	_check("not wanted to begin with", not state.is_wanted("cranefolk") and state.hunted_s("cranefolk") == 0.0)
	_check("a first raid sets two hours", is_equal_approx(state.hunt("cranefolk"), 7200.0), str(state.hunted_s("cranefolk")))
	_check("wanted means hostile", state.standing("cranefolk") == GameState.Standing.HOSTILE)
	_check("the reputation stays", state.rep("cranefolk") == 0)
	_check("others stay as they are", state.standing("salvagers") == GameState.Standing.NEUTRAL)
	state.world_time = t0 + 7201.0
	_check("it ends by itself", not state.is_wanted("cranefolk") and state.standing("cranefolk") == GameState.Standing.NEUTRAL)
	_check("a second raid within a day sets four hours", is_equal_approx(state.hunt("cranefolk"), 14400.0), str(state.hunted_s("cranefolk")))
	state.world_time = t0 + 7201.0 + 90000.0
	_check("after a day it is two hours again", is_equal_approx(state.hunt("cranefolk"), 7200.0), str(state.hunted_s("cranefolk")))
	# standing costs
	state.reputation["cranefolk"] = 0
	_check("a raid costs 20", state.raid_rep("cranefolk", -20) == -20)
	_check("but never goes below -20", state.raid_rep("cranefolk", -20) == -20)
	_check("nor does what he does while hunted", state.add_rep("cranefolk", -5) == -20)
	state.reputation["cranefolk"] = 40
	_check("from a good standing it costs 20", state.raid_rep("cranefolk", -20) == 20)
	state.reputation["cranefolk"] = -60
	_check("who is hostile already stays where he is", state.raid_rep("cranefolk", -20) == -60 and state.add_rep("cranefolk", -5) == -60)
	# the fine
	_reset()
	state.hunt("cranefolk")
	_check("the fine is 1 000 at least", state.fine_of("cranefolk") == 1000)
	state.add_raid_loot("cranefolk", 9200.0)
	_check("a third of the loot, in hundreds", state.fine_of("cranefolk") == 3100, str(state.fine_of("cranefolk")))
	var back := GameState.from_dict(JSON.parse_string(JSON.stringify(state.to_dict())) as Dictionary)
	_check("wanted is saved", back.is_wanted("cranefolk") and back.fine_of("cranefolk") == 3100)
	state.credits = 100
	_check("no credits, no pardon", state.pay_fine("cranefolk").begins_with("Not enough credits") and state.is_wanted("cranefolk") and state.credits == 100)
	state.credits = 5000
	var due := state.price(3100)
	_check("the fine ends the hunt", state.pay_fine("cranefolk") == "" and not state.is_wanted("cranefolk") and state.credits == 5000 - due)
	_check("nothing to pay twice", state.pay_fine("cranefolk") != "" and state.credits == 5000 - due)
	_check("the next raid the same day still counts as the second", is_equal_approx(state.next_hunt_s("cranefolk"), 14400.0))
	state.world_time = t0
	_reset()


## A raid alone never leads to a siege of the home: a day of simulation with the standing raids leave behind.
func _test_siege() -> void:
	_reset()
	var state := _main.state
	for i in 4:
		state.hunt("cranefolk")
		state.raid_rep("cranefolk", StationRaid.RAID_REP)
		state.add_rep("cranefolk", -5)
		state.hunt("salvagers")
		state.raid_rep("salvagers", StationRaid.RAID_REP)
	_check("four raids leave -20", state.rep("cranefolk") == -20 and state.rep("salvagers") == -20, "%d %d" % [state.rep("cranefolk"), state.rep("salvagers")])
	_check("no siege after raids in 24 h", _sieges({"cranefolk": state.rep("cranefolk"), "salvagers": state.rep("salvagers")}) == 0)
	_check("control: a hostile standing does bring sieges", _sieges({"cranefolk": -60, "salvagers": -60}) > 0)
	_reset()


func _sieges(rep: Dictionary) -> int:
	var sim := FactionSim.fresh(Galaxy.generate(1, Factions.all()), Factions.all())
	var ctx := {"home_defence": {"turrets": 5, "turret_cells": [] as Array[Vector3i], "unprotected_share": 1.0, "turret_eq": 5.0,
		"turret_eq_each": 1.0, "shield": 0.0}, "home_external": false, "player_system": -1, "rep": rep, "pirate_level": 0}
	while sim.t + Tuning.g().sim_tick_s <= 86400.0:
		sim.tick(ctx)
	return (sim.stats["events"] as Dictionary).get(SimEvent.Kind.HOME_SIEGE, 0) as int


func _test_hud_place() -> void:
	for h: float in [720.0, 1080.0]:
		var top := Hud.raid_baseline(h) - 22.0
		_check("the raid lines sit under the middle of a %d px screen, clear of the top blocks" % int(h), top >= h * 0.6)
		_check("and end above the \"Next:\" line (%d px)" % int(h), top + 42.0 <= h - Hud.GOAL_UP - 16.0)


## One press of the trigger is a mistake: it is warned of, and nothing else happens until he goes on.
func _test_warning() -> void:
	_reset()
	var state := _main.state
	var sp := _enter(1)
	await _wait(3)
	var st := _station(sp, "s1_1")
	_near(st)
	await _wait(2)
	var said: Array[String] = []
	var hear := func(text: String, _level: int, _key: String) -> void: said.append(text)
	_main.events.notify.connect(hear)
	_hit(st, NpcStation.POOL_HP * 0.2)
	_check("warning: a first volley, even a hard one, is no raid", not st.raid_declared and not st.raid_charged
			and state.rep("salvagers") == 0 and not state.is_wanted("salvagers"), str(state.rep("salvagers")))
	_check("warning: he is told", said.any(func(t: String) -> bool: return t.contains("Cease fire")), str(said))
	state.world_time += StationRaid.WARN_AGAIN_S + 1.0
	_hit(st, 1.0)
	_check("warning: after a pause it is a mistake again", not st.raid_charged and not st.raid_declared)
	state.world_time += StationRaid.WARN_S + 0.1
	_hit(st, 1.0)
	_check("warning: who goes on after it means it", st.raid_charged and st.raid_declared and state.is_wanted("salvagers"),
			"%s %s" % [st.raid_charged, st.raid_declared])
	_main.events.notify.disconnect(hear)
	_main.station_raid.stop()
	_reset()


func _test_first_hit() -> void:
	_reset()
	var state := _main.state
	var sp := _enter(1)
	await _wait(3)
	var st := _station(sp, "s1_1")
	_check("a small salvager station is there", st != null and st.faction_id == "salvagers" and st.turret_total() > 0)
	_near(st)
	await _wait(2)
	_hit(st, 20.0, st)
	_check("a hit that is not his costs nothing", state.rep("salvagers") == 0)
	_hit(st, 20.0)
	_check("his first hit costs 5 standing", state.rep("salvagers") == -5, str(state.rep("salvagers")))
	_hit(st, 20.0)
	_check("once per visit", state.rep("salvagers") == -5, str(state.rep("salvagers")))
	_check("not declared yet", not st.raid_declared and not state.is_wanted("salvagers"))
	_hit(st, NpcStation.POOL_HP * 0.1)
	await _wait(2)
	_check("a tenth of the condition counts as declared", st.raid_declared and state.is_wanted("salvagers") and state.raided.has("1"),
		"declared %s wanted %s loss %.0f" % [st.raid_declared, state.is_wanted("salvagers"), st.raid_loss])
	_check("and costs 20, -20 at most", state.rep("salvagers") == -20, str(state.rep("salvagers")))
	_check("the raid runs", _main.station_raid.phase == StationRaid.Phase.DECLARED and _main.station_raid.station == st)
	_check("damage is divided from then on", is_equal_approx(st.raid_divisor, StationRaid.DIVISOR[0]), str(st.raid_divisor))
	_main.station_raid.stop()
	_reset()


func _test_refusals() -> void:
	_reset()
	var state := _main.state
	var raid := _main.station_raid
	var sp := _enter(1)
	await _wait(3)
	var st := _station(sp, "s1_1")
	_near(st, 2500.0)
	_check("too far", raid.refusal(st).begins_with("Out of range"), raid.refusal(st))
	_near(st)
	await _wait(2)
	_check("in range it can be raided", raid.refusal(st) == "", raid.refusal(st))
	_main.docked_at = "s1_1"
	_check("not while docked", raid.refusal(st) == "Undock first.", raid.refusal(st))
	_main.docked_at = ""
	state.missions.append({"station": "s1_1"})
	_check("not against a station with a mission of his", raid.refusal(st).contains("mission"), raid.refusal(st))
	state.missions.clear()
	state.raided["1"] = state.world_time - 100.0
	_check("not again within six hours", raid.refusal(st).contains("Raided"), raid.refusal(st))
	state.raided["1"] = state.world_time - StationRaid.COOLDOWN_S - 1.0
	_check("after six hours again", raid.refusal(st) == "", raid.refusal(st))
	state.shared = {"world": 1}
	_check("not in the lasting world", raid.refusal(st) != "")
	state.shared = {}
	_main.set_meta(StationMatch.LATCH, true)
	_check("not in a match", raid.refusal(st) != "")
	_main.remove_meta(StationMatch.LATCH)
	var home := state.galaxy.home_id
	st.system_id = home
	var was := state.current_system
	state.current_system = home
	_check("not in the home system", raid.refusal(st).contains("home"), raid.refusal(st))
	state.current_system = was
	st.system_id = 1
	var fac := st.faction_id
	st.faction_id = ""
	_check("not a station without a faction", raid.refusal(st) != "")
	st.faction_id = fac
	_check("the command says why", not _submit("raid_station", {"station": "s1_9"}).ok)
	_reset()


func _test_raid() -> void:
	_reset()
	var state := _main.state
	var raid := _main.station_raid
	var sp := _enter(9)
	await _wait(3)
	var st := _station(sp, "s9_1")
	_check("a cranefolk station that trades", st != null and Market.site_of(state, st.entry) != null)
	_near(st)
	await _wait(2)
	var guns := st.turrets as TurretSystem
	var calm := guns._range_of(0, guns.def_of(0))
	var econ := state.sim.econ
	var site := Market.site_of(state, st.entry)
	var stock := (econ.site_state[9] as Dictionary)["stock"] as Dictionary
	var before := stock.duplicate()
	var shelf_before := {}
	for row: Dictionary in ItemShop.shelf(state, st.entry):
		shelf_before[row["id"]] = row["left"]
	var sim_before := JSON.stringify(state.sim.to_dict())
	var told := raid.estimate(st)
	_check("the estimate names loot, guns, patrol and hunt", (told["cr"] as int) > 0 and (told["guns"] as int) == st.turrets_online()
		and is_equal_approx(told["patrol_s"] as float, 120.0) and is_equal_approx(told["hunt_s"] as float, 7200.0), str(told))
	_check("asking changes nothing", JSON.stringify(state.sim.to_dict()) == sim_before and not state.is_wanted("cranefolk"))
	_check("the panel text", raid.estimate_text(st).begins_with("Raid: about ") and raid.estimate_text(st).contains("patrol in 2:00")
		and raid.estimate_text(st).contains("Costs 20 standing, Cranefolk will hunt you for 2 h, no other raid here for 6 h"), raid.estimate_text(st))
	var r := _submit("raid_station", {"station": "s9_1"})
	_check("the command declares it", r.ok and raid.phase == StationRaid.Phase.DECLARED, r.reason)
	_check("declaring costs 20 and sets the hunt", state.rep("cranefolk") == -20 and is_equal_approx(state.hunted_s("cranefolk"), 7200.0))
	_check("its guns turn on him", Teams.hostile(st.team, _main.player.team))
	_check("and reach as far as a raid can be declared from: no standing off", calm < 600.0
		and guns._range_of(0, guns.def_of(0)) >= StationRaid.RANGE_M, "%.0f then %.0f" % [calm, guns._range_of(0, guns.def_of(0))])
	_check("its guns share the fire of one: a small station can be raided whatever it carries", guns.turret_count() == 3
		and is_equal_approx(guns.dmg_scale, NpcStation.RAID_FIRE / 3.0), "%d guns, %.2f" % [guns.turret_count(), guns.dmg_scale])
	_check("however many it has", is_equal_approx(NpcStation.raid_gun_damage(1), NpcStation.RAID_FIRE)
		and is_equal_approx(NpcStation.raid_gun_damage(12), NpcStation.RAID_FIRE / 12.0))
	_check("a second raid at once is refused", not _submit("raid_station", {"station": "s9_1"}).ok)
	var hp0 := st.hp_pool
	_hit(st, 1000.0)
	_check("a small station takes its share of the damage", is_equal_approx(hp0 - st.hp_pool, 1000.0 / StationRaid.DIVISOR[0] / NpcStation.POOL_HP), str(hp0 - st.hp_pool))
	_check("the HUD line counts guns and patrol", raid.line().begins_with("Raid: guns ") and raid.line().contains("hold opens at 30 %")
		and raid.line().contains("patrol in "), raid.line())
	await _wait(2)
	_check("the hold is shut above 30 %", _crates(sp).is_empty())
	_hit(st, NpcStation.POOL_HP * StationRaid.DIVISOR[0] * (st.hp_pool - 0.29))
	await _wait(3)
	_check("at 30 % the hold opens", raid.phase == StationRaid.Phase.OPEN and not _crates(sp).is_empty(), str(st.hp_pool))
	var got := {}
	for c in _crates(sp):
		for k: String in c.goods:
			got[k] = (got.get(k, 0.0) as float) + (c.goods[k] as float)
	var total := 0.0
	var parts := 0
	var rules := true
	var booked := true
	var why := ""
	for k: String in got:
		if Economy.BASE_PRICE.has(k):
			var units := got[k] as float
			total += units
			var had := before[k] as float
			if units > had * 0.5 + 0.001 or had - units < 0.25 * (site.targets[k] as float) - 1.0:
				rules = false
				why = "%s %.0f of %.0f, target %.0f" % [k, units, had, site.targets[k]]
			# The site goes on producing and consuming meanwhile, a little.
			if absf((had - (stock[k] as float)) - units) > 2.0:
				booked = false
				why += " %s stock %.1f -> %.1f, took %.0f" % [k, had, stock[k], units]
		else:
			parts += roundi(got[k] as float)
	_check("goods by the rule, 720 at most", total > 0.0 and total <= 720.0 and rules, "%.0f %s" % [total, why])
	_check("booked out of the region's stock", booked, why)
	_check("one or two parts", parts >= 1 and parts <= 2, str(got))
	var gone := 0
	var left := {}
	state.wanted["cranefolk"]["until"] = 0.0
	for row: Dictionary in ItemShop.shelf(state, st.entry):
		left[row["id"]] = row["left"]
	state.wanted["cranefolk"]["until"] = state.world_time + 7200.0
	for id: String in shelf_before:
		gone += (shelf_before[id] as int) - (left.get(id, 0) as int)
	_check("the parts are gone from the shelf", gone == parts, "%d %d" % [gone, parts])
	_check("the fine follows the loot", state.fine_of("cranefolk") >= roundi(Plunder.worth(got) / 3.0 / 100.0) * 100 - 100,
		"%d for %.0f" % [state.fine_of("cranefolk"), Plunder.worth(got)])
	_check("the crates are told in the line", raid.line().contains("hold open") and raid.line().contains("crate"), raid.line())
	var units_out := total
	_hit(st, 400.0)
	await _wait(3)
	var again := 0.0
	for c in _crates(sp):
		for k: String in c.goods:
			if Economy.BASE_PRICE.has(k):
				again += c.goods[k] as float
	_check("the hold opens once", is_equal_approx(again, units_out), "%.0f %.0f" % [again, units_out])
	var rec_hp := state.sim.record(9).station_hp
	var lost := 1.0 - st.hp_pool
	_near(st, 3500.0)
	await _wait(3)
	_check("too far away: a warning first", raid.running() and raid.line().begins_with("Raid: too far away, over in 0:"), raid.line())
	_near(st)
	await _wait(3)
	_check("back in time it goes on", raid.running() and raid.line().contains("hold open"), raid.line())
	_near(st, 3500.0)
	raid._away = StationRaid.LEAVE_S - 0.05
	await _wait(6)
	_check("staying away ends it", raid.phase == StationRaid.Phase.LEFT, str(raid.phase))
	var n := 0
	for other in sp.npc_stations():
		if other.kind != NpcStation.Kind.NEST and other.kind != NpcStation.Kind.WRECK and other.faction_id == "cranefolk":
			n += 1
	_check("the simulation gets the damage", state.sim.record(9).station_hp < rec_hp
		and absf(rec_hp - state.sim.record(9).station_hp - lost / float(n)) < 0.01, "%.3f -> %.3f, lost %.3f of %d" % [rec_hp, state.sim.record(9).station_hp, lost, n])
	_check("the line tells the hunt and who is still coming", raid.line().begins_with("Cranefolk hunt you for ")
		and raid.line().contains(", patrol in "), raid.line())
	var hp_left := st.hp_pool
	await _wait(200)
	_check("the station recovers as the simulation repairs", st.hp_pool > hp_left and st.hp_pool < hp_left + 0.001, "%.6f %.6f" % [hp_left, st.hp_pool])
	raid.stop()
	_reset()


func _test_patrols() -> void:
	_reset()
	var state := _main.state
	var raid := _main.station_raid
	var sp := _enter(9)
	await _wait(3)
	var st := _station(sp, "s9_1")
	_near(st)
	await _wait(2)
	_check("declared", raid.declare(st) == "", raid.refusal(st))
	await _wait(30)
	_check("no patrol yet", raid.ships().is_empty())
	raid.elapsed = StationRaid.PATROL_S - 0.1
	await _wait(30)
	var first := raid.ships().size()
	_check("a patrol after two minutes", first >= 1, str(first))
	var gates := sp.gates()
	var at_gate := true
	var hostile := true
	var listed := true
	var all := sp.ships()
	for s in raid.ships():
		var d := INF
		for g in gates:
			d = minf(d, s.global_position.distance_to(g.exit_transform().origin))
		at_gate = at_gate and d < 250.0
		hostile = hostile and s.faction_id == "cranefolk" and Teams.hostile(s.team, _main.player.team)
		listed = listed and all.has(s)
	_check("it comes through a gate", at_gate)
	_check("it is the owner's and after him", hostile)
	_check("and counts as ships of the system", listed)
	raid.elapsed = StationRaid.PATROL2_S - 0.1
	await _wait(30)
	_check("a second, larger one three minutes later", raid.ships().size() - first > first - 1 and raid.ships().size() >= first * 2,
		"%d then %d" % [first, raid.ships().size()])
	var far := raid.ships()[0]
	var d0 := far.global_position.distance_to(_main.player.global_position)
	await _wait(240)
	_check("they close in on him", is_instance_valid(far) and far.global_position.distance_to(_main.player.global_position) < d0 - 20.0,
		"%.0f -> %.0f" % [d0, far.global_position.distance_to(_main.player.global_position) if is_instance_valid(far) else -1.0])
	_check("the fine stands them down", state.pay_fine("cranefolk") == "")
	await _wait(5)
	var fleeing := true
	for s in raid.ships():
		var pilot := s.get_node_or_null("NpcPilot") as NpcPilot
		fleeing = fleeing and pilot != null and pilot.mode == NpcPilot.Mode.FLEE
	_check("they turn away", fleeing)
	raid.stop()
	_reset()


## He takes what he can and flies off: the patrols come for him all the same, as long as he is in the system.
func _test_after_leaving() -> void:
	_reset()
	var raid := _main.station_raid
	var sp := _enter(9)
	await _wait(3)
	var st := _station(sp, "s9_1")
	_near(st)
	await _wait(2)
	_check("declared again", raid.declare(st) == "", raid.refusal(st))
	_near(st, 3500.0)
	raid._away = StationRaid.LEAVE_S
	await _wait(6)
	_check("he has left the raid", raid.phase == StationRaid.Phase.LEFT, str(raid.phase))
	raid.elapsed = StationRaid.PATROL_S - 0.1
	await _wait(30)
	_check("the patrol comes after him", not raid.ships().is_empty())
	raid._waves = 1
	_main.state.pay_fine("cranefolk")
	await _wait(3)
	_check("once they do not hunt him no other is sent", raid._waves == 2 and raid.line() == "", raid.line())
	raid.stop()
	_reset()


## A station he may not raid now, shot to pieces: he is hunted for it, and the hold stays shut.
func _test_barred() -> void:
	_reset()
	var state := _main.state
	var raid := _main.station_raid
	var sp := _enter(9)
	await _wait(3)
	var st := _station(sp, "s9_1")
	_near(st)
	await _wait(2)
	state.raided["9"] = state.world_time
	_hit(st, NpcStation.POOL_HP * 0.11)
	_check("barred: still a raid, and he is hunted", raid.running() and state.is_wanted("cranefolk") and state.rep("cranefolk") == -20,
		"%s %d" % [raid.phase, state.rep("cranefolk")])
	_hit(st, NpcStation.POOL_HP * 20.0)
	await _wait(3)
	_check("the hold stays shut", raid.phase == StationRaid.Phase.DECLARED and _crates(sp).is_empty() and raid.line().contains("the hold stays shut"), raid.line())
	raid.stop()
	_reset()


## Saved in the middle and loaded: the raid goes on where it was, with the condition, the clock and who is left.
func _test_save(opened: bool) -> void:
	var what := "saved with the hold %s: " % ("open" if opened else "shut")
	_reset()
	var state := _main.state
	var raid := _main.station_raid
	var sp := _enter(9)
	await _wait(3)
	var st := _station(sp, "s9_1")
	_near(st)
	await _wait(2)
	_check(what + "declared", raid.declare(st) == "", raid.refusal(st))
	_hit(st, NpcStation.POOL_HP * StationRaid.DIVISOR[0] * (0.75 if opened else 0.4))
	raid.elapsed = StationRaid.PATROL_S - 0.1
	await _wait(30)
	var there := raid.ships().size()
	raid.ships()[0].free()
	var hp := st.hp_pool
	var loss := st.raid_loss
	var phase := raid.phase
	var elapsed := raid.elapsed
	raid.store()
	Plunder.keep_crates(state, 9, sp)
	var crates := _crates(sp).size()
	var saved := JSON.stringify(state.to_dict())
	# What a load is to the raid: new stations, a new node, the state out of the file.
	raid.stop()
	raid.phase = StationRaid.Phase.IDLE
	raid._waves = 0
	raid.elapsed = 0.0
	sp = _enter(9)
	var back := GameState.from_dict(JSON.parse_string(saved) as Dictionary)
	_check(what + "kept in the file", not back.raid_now.is_empty())
	state.raid_now = back.raid_now
	state.crates = back.crates
	Plunder.put_back_crates(state, 9, sp)
	raid._crates.clear()
	raid._resume_in = StationRaid.RESUME_FRAMES
	await _wait(3)
	st = _station(sp, "s9_1")
	_near(st)
	_check(what + "the station is as it was", absf(st.hp_pool - hp) < 0.001 and absf(st.raid_loss - loss) < 0.001 and st.raid_declared, "%.3f %.3f" % [st.hp_pool, hp])
	_check(what + "the raid goes on", raid.phase == phase and raid.station == st and absf(raid.elapsed - elapsed) < 0.5
		and is_equal_approx(st.raid_divisor, StationRaid.DIVISOR[0]), "%s %.1f %.1f" % [raid.phase, raid.elapsed, elapsed])
	_check(what + "who is left of the patrol is back", raid.ships().size() == there - 1, "%d of %d" % [raid.ships().size(), there])
	_check(what + "crates are counted", (crates > 0) == opened and raid._crates.size() == crates, "%d %d" % [raid._crates.size(), crates])
	raid.elapsed = StationRaid.PATROL2_S - 0.1
	await _wait(30)
	_check(what + "the second patrol comes", raid.ships().size() > there, str(raid.ships().size()))
	if not opened:
		_hit(st, NpcStation.POOL_HP * StationRaid.DIVISOR[0] * 0.4)
		await _wait(3)
		_check(what + "its hold opens", raid.phase == StationRaid.Phase.OPEN and not _crates(sp).is_empty(), "%s %.2f" % [raid.phase, st.hp_pool])
	raid.store()
	raid.stop()
	raid.store()
	_check(what + "nothing is kept of a raid that is over", (state.raid_now.get("raid", {}) as Dictionary).is_empty(), str(state.raid_now))
	for c in _crates(sp):
		c.free()
	state.crates.clear()
	state.raid_now = {}
	_reset()


## A system without an owner: the station's own guard ships come instead of a patrol.
func _test_guards() -> void:
	_reset()
	var state := _main.state
	var raid := _main.station_raid
	var sid := -1
	var st_id := ""
	for i in state.galaxy.systems.size():
		if state.sim.owner(i) != "" or i == state.galaxy.home_id:
			continue
		for e in SystemContent.describe(state.galaxy.get_system(i), state.galaxy).stations:
			if (e.get("faction", "") as String) != "" and (e["kind"] as int) == NpcStation.Kind.OUTPOST:
				sid = i
				st_id = e["id"] as String
				break
		if sid >= 0:
			break
	_check("a station in a system without an owner", sid >= 0)
	var sp := _enter(sid)
	await _wait(3)
	var st := _station(sp, st_id)
	_near(st)
	await _wait(2)
	_hit(st, NpcStation.POOL_HP * 0.11)
	_check("forced declared", raid.phase == StationRaid.Phase.DECLARED and raid.station == st)
	_check("the line says guards", raid.line().contains("guard ships in "), raid.line())
	raid.elapsed = StationRaid.PATROL_S - 0.1
	await _wait(30)
	var near := not raid.ships().is_empty()
	for s in raid.ships():
		near = near and s.global_position.distance_to(st.global_position) < 600.0
	_check("guard ships launch from the station", near, str(raid.ships().size()))
	_main.set_meta(StationMatch.LATCH, true)
	await _wait(3)
	_check("a match takes over: no raid and no guard ships stay", not raid.running() and raid.ships().is_empty())
	_main.remove_meta(StationMatch.LATCH)
	raid.stop()
	_reset()


func _button(n: Node, starts: String) -> Button:
	if n is Button and (n as Button).text.begins_with(starts) and not n.is_queued_for_deletion():
		return n as Button
	for c in n.get_children():
		var found := _button(c, starts)
		if found != null:
			return found
	return null


func _test_fine() -> void:
	_reset()
	var state := _main.state
	var sp := _enter(1)
	await _wait(3)
	state.hunt("cranefolk")
	state.add_raid_loot("cranefolk", 9000.0)
	var st := _station(sp, "s1_1")
	_near(st, 30.0)
	await _wait(2)
	var credits := state.credits
	_dock("")
	_check("not without docking", not _submit("pay_fine", {"faction": "cranefolk"}).ok and state.credits == credits)
	_dock("s1_1")
	_check("no fine where nobody hunts him", not _submit("pay_fine", {"faction": "lumen"}).ok and state.credits == credits)
	var r := _submit("pay_fine", {"faction": "cranefolk"})
	_check("a salvager station takes the fine", r.ok and not state.is_wanted("cranefolk") and state.credits == credits - state.price(3000), r.reason)
	state.hunt("salvagers")
	_dock("s1_1")
	var r2 := _submit("pay_fine", {"faction": "salvagers"})
	_check("their own stations take it too", r2.ok and not state.is_wanted("salvagers"), r2.reason)
	state.hunt("cranefolk")
	_dock("s9_1")
	_check("no other station does", not _submit("pay_fine", {"faction": "cranefolk"}).ok and state.is_wanted("cranefolk"))
	# the block in the station menu, also where the station refuses him
	state.hunt("salvagers")
	state.wanted["cranefolk"]["loot_cr"] = 9300.0
	_dock("s1_1")
	_main.station_menu.open_for("s1_1")
	var button := _button(_main.station_menu, "Clear your name with the Cranefolk: ")
	_check("the menu offers the fine", button != null and button.text == "Clear your name with the Cranefolk: %s" % Hud.format_credits(state.price(3100)),
		button.text if button != null else "no button")
	_check("and the Salvagers their own, though they refuse him", _button(_main.station_menu, "Clear your name with the Salvagers: ") != null)
	if button != null:
		button.pressed.emit()
		_check("pressing it pays", not state.is_wanted("cranefolk") and _button(_main.station_menu, "Clear your name with the Cranefolk: ") == null)
	_main.station_menu.close()
	_reset()


## A wing ship of his with turrets only, `dist` metres off `st`, that nothing hurts.
func _gunship(sp: SystemSpace, st: NpcStation, dist: float, cls := "cruiser") -> Ship:
	var at := st.global_position + Vector3(0.0, 0.0, dist)
	var s := Fleet.spawn(sp, Fleet.blueprint(cls, "shipwrights", 3), Teams.PLAYER, "shipwrights", Transform3D(Basis.IDENTITY, at))
	s.toughness = 100000.0
	s.shield_scale = 100000.0
	s.shield.rescan()
	s.freeze = true
	return s


func _on_site(ts: TurretSystem, st: NpcStation) -> int:
	var n := 0
	for k in ts.turret_count():
		n += 1 if ts.site_of(k) == st else 0
	return n


## One hand-fired or turret-fired cannon shot of his side into the station.
func _shot(s: Ship, st: NpcStation, by_turret: bool) -> void:
	var from := st.global_position + Vector3(0.0, 0.0, 200.0)
	Combat.turret_firing = by_turret
	Combat.current.fire_projectile(Weapons.get_def("cannon_m"), from, (st.com_world() - from).normalized() * 700.0, s.team, s, 1.0)
	Combat.turret_firing = false


func _test_turrets_on_stations() -> void:
	_reset()
	var state := _main.state
	var sp := _enter(1)
	await _wait(3)
	var st := _station(sp, "s1_1")
	_near(st, 2500.0)
	var s := _gunship(sp, st, 300.0)
	var ts := s.get_node("TurretSystem") as TurretSystem
	await _wait(120)
	_check("turrets leave a station in peace", _on_site(ts, st) == 0 and st.hp_pool >= 1.0 and state.rep("salvagers") == 0,
		"%d %f %d" % [_on_site(ts, st), st.hp_pool, state.rep("salvagers")])
	ts.mode = TurretSystem.Mode.HOLD
	_shot(_main.player, st, true)
	await _wait(60)
	_check("a turret's stray shot is no first hit", state.rep("salvagers") == 0 and not st.raid_charged and st.hp_pool >= 1.0,
		"%d %f" % [state.rep("salvagers"), st.hp_pool])
	_shot(_main.player, st, false)
	await _wait(60)
	_check("a shot by hand is one", state.rep("salvagers") == -5, str(state.rep("salvagers")))
	_reset()
	sp = _enter(1)
	await _wait(3)
	st = _station(sp, "s1_1")
	_near(st, 900.0)
	s = _gunship(sp, st, 300.0)
	ts = s.get_node("TurretSystem") as TurretSystem
	_check("the raid is declared", _main.station_raid.declare(st) == "" and _main.station_raid.raiding(st))
	await _wait(120)
	_check("in a raid his wing's turrets take the station", _on_site(ts, st) >= 3, str(_on_site(ts, st)))
	_check("and wear it down", st.hp_pool < 1.0, str(st.hp_pool))
	var at_parts := 0
	for k in ts.turret_count():
		if ts.site_of(k) == st and st.to_global(st.turrets.turrets_local[0]).distance_to(ts.aim_of(k)) < 0.1:
			at_parts += 1
		for j in st.turrets_online():
			if j > 0 and ts.site_of(k) == st and st.to_global(st.turrets.turrets_local[j]).distance_to(ts.aim_of(k)) < 0.1:
				at_parts += 1
	_check("they aim at what it shoots with", at_parts > 0, str(at_parts))
	ts.mode = TurretSystem.Mode.HOLD
	await _wait(30)
	_check("HOLD: not the station", _on_site(ts, st) == 0, str(_on_site(ts, st)))
	st.turrets.set_physics_process(false)
	var fresh := _gunship(sp, st, -300.0)
	var ft := fresh.get_node("TurretSystem") as TurretSystem
	ft.mode = TurretSystem.Mode.DEFEND
	await _wait(60)
	_check("DEFEND: not before it has hit him", _on_site(ft, st) == 0, str(_on_site(ft, st)))
	Combat.current.hit_landed.emit(st, fresh, Damage.Layer.SHIELD, 1.0, fresh.global_position)
	await _wait(60)
	_check("DEFEND: after it hit him", _on_site(ft, st) > 0, str(_on_site(ft, st)))
	ft.mode = TurretSystem.Mode.AUTO
	var foe := Fleet.spawn(sp, Fleet.blueprint("frigate", "pirates", 4), Teams.PIRATES, "pirates",
		Transform3D(Basis.IDENTITY, fresh.global_position + Vector3(250.0, 0.0, 0.0)))
	foe.freeze = true
	foe.toughness = 100000.0
	await _wait(60)
	var on_ship := 0
	for k in ft.turret_count():
		on_ship += 1 if ft.target_of(k) == foe else 0
	_check("a hostile ship comes first", on_ship >= 3, "%d on the ship, %d on the station" % [on_ship, _on_site(ft, st)])
	foe.queue_free()
	_main.station_raid.stop()
	await _wait(60)
	_check("the raid over: his turrets let go", _on_site(ft, st) == 0, str(_on_site(ft, st)))
	s.queue_free()
	fresh.queue_free()
	_reset()


func _clear_pirates(sp: SystemSpace, keep: Ship) -> void:
	for c in sp.get_children():
		if c is Ship and c != keep and c != _main.player and (c as Ship).team == Teams.PIRATES:
			c.queue_free()


func _test_turrets_on_a_nest() -> void:
	_reset()
	var nest_system := -1
	for info in _main.state.galaxy.systems:
		if info.type == SystemInfo.Type.PIRATE_NEST and nest_system < 0:
			nest_system = info.id
	var sp := _enter(nest_system)
	await _wait(3)
	var nest: NpcStation = null
	for st in sp.npc_stations():
		if st.kind == NpcStation.Kind.NEST:
			nest = st
	_check("a nest is there", nest != null)
	if nest == null:
		return
	_near(nest, 900.0)
	nest.turrets.set_physics_process(false)
	# No drones: they are ships in range too, and each test says which ships there are.
	var hangar := nest.get_node_or_null("HangarSystem")
	if hangar != null:
		hangar.process_mode = Node.PROCESS_MODE_DISABLED
	# Only the ship the test puts there: the nest's own pirates would be in range too.
	_clear_pirates(sp, null)
	await _wait(3)
	var s := _gunship(sp, nest, 300.0)
	var ts := s.get_node("TurretSystem") as TurretSystem
	var foe := Fleet.spawn(sp, Fleet.blueprint("frigate", "pirates", 4), Teams.PIRATES, "pirates",
		Transform3D(Basis.IDENTITY, s.global_position + Vector3(250.0, 0.0, 0.0)))
	foe.freeze = true
	foe.toughness = 100000.0
	# It must not attack him: an attacker comes first.
	for part: String in ["TurretSystem", "ShipWeapons"]:
		foe.get_node(part).process_mode = Node.PROCESS_MODE_DISABLED
	await _wait(90)
	_check("a nest waits behind a ship in range", _on_site(ts, nest) == 0, str(_on_site(ts, nest)))
	_clear_pirates(sp, foe)   # whatever the nest has sent out since
	await _wait(3)
	_main.nav.set_node(0, "station:" + nest.station_id, nest, "nest", _main.state.current_system)
	await _wait(90)
	_check("unless he has picked it", _on_site(ts, nest) >= 3, str(_on_site(ts, nest)))
	_main.nav.clear()
	foe.queue_free()
	_clear_pirates(sp, null)
	await _wait(90)
	_check("or nothing else is in range", _on_site(ts, nest) >= 3, str(_on_site(ts, nest)))
	s.queue_free()
	_reset()
