extends SceneTree
## Multiplayer stage 1, package 1.3a: Commands registry, core commands, NetIds (docs/plan-mp-stage1.md, 3.3).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_commands.gd
## Optional: -- --only=<registry|eject|dock|...>   (see _run)

const TimingCalib := preload("res://tests/timing_calib.gd")
var _failed := 0
var _main: Main
var _cmds: Commands
var _ids: NetIds
var _scratch := ""
var _executed: Array = []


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
	_scratch = OS.get_user_data_dir().path_join("mp_commands_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	if only == "" or only == "core":
		await _boot("home")
		_test_registry()
		_test_schema()
		_test_owner_acts()
		_test_rate_limit()
		_test_gate_hook()
		_test_paused()
		_test_executed_signal()
		_test_status_catalog()
		await _test_dock_home()
		await _test_netids()
		await _test_netids_recycle()
		await _free()
	if only == "" or only == "eject":
		await _boot("home")
		await _test_eject()
		await _free()
	if only == "" or only == "jump":
		await _boot("home")
		await _test_jump_and_netids_jump()
		await _free()
	if only == "" or only == "dock_agent":
		await _boot("mine_sell")
		await _test_dock_agent()
		await _free()
	if only == "" or only == "cost":
		var warn := Tuning.g().raid_warn_time
		Tuning.g().raid_warn_time = 1.0   # read when the raid director starts: the wave comes after about 2 s
		await _boot("raid")
		await _test_netids_cost()
		await _free()
		Tuning.g().raid_warn_time = warn
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _boot(scenario: String) -> void:
	_main = await MpBoot.boot(self, 1, scenario, _scratch)
	_cmds = Commands.of(_main)
	_ids = NetIds.of(_main)
	_executed.clear()


func _free() -> void:
	await MpBoot.free_main(_main)
	_main = null
	_cmds = null
	_ids = null


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _agent(id: String, with_ship_at := Vector3.INF) -> PlayerSession:
	var s := _main.seats.add_seat(id, PlayerSession.Kind.AGENT, id)
	if with_ship_at != Vector3.INF and s != null:
		var ship := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, with_ship_at))
		_main.seats.set_ship(id, ship)
	return s


# --- registry, schema, gates -----------------------------------------------------------

func _test_registry() -> void:
	_check("registry: Commands and NetIds nodes", _cmds != null and _ids != null and Commands.of(_main) == _cmds)
	_check("registry: unknown command", _cmds.submit("local", "no_such_cmd", {}, "ui").code == "unknown_command")
	_check("registry: unknown seat", _cmds.submit("nobody", "status", {}, "ui").code == "no_seat")
	_check("registry: has_command", _cmds.has_command("eject") and not _cmds.has_command("zz"))
	var names: Array[String] = []
	for e in _cmds.catalog():
		names.append(e["name"] as String)
	var want: Array[String] = ["catalog", "dock", "eject", "jump", "status", "undock"]
	var all_six := true
	for w in want:
		all_six = all_six and names.has(w)
	_check("registry: catalog lists the six", all_six, str(names))
	var sorted := names.duplicate()
	sorted.sort()
	_check("registry: catalog sorted by name", names == sorted, str(names))
	var specs_ok := true
	for e in _cmds.catalog():
		var lv := e["level"] as String
		specs_ok = specs_ok and lv in ["L1", "meta", "query"] and (e["summary"] as String) != "" and e["args"] is Dictionary
	_check("registry: every catalog entry has level, summary, args", specs_ok)
	var r := CmdResult.fail("bad_args", "x")
	var d := r.to_dict()
	_check("registry: CmdResult json shape", d.keys() == ["ok", "code", "reason", "tick", "data", "est_s"] and d["ok"] == false and d["code"] == "bad_args", str(d))
	_check("registry: success shape", CmdResult.success({"a": 1}, 2.0).to_dict()["est_s"] == 2.0 and CmdResult.success().code == "ok")
	_check("registry: ERR_CODES complete", CmdResult.ERR_CODES.size() == 14 and "paused" in CmdResult.ERR_CODES)
	var bad_origin := _cmds.submit("local", "status", {}, "zz")
	_check("registry: unknown origin is bad_args", bad_origin.code == "bad_args", bad_origin.code)


func _test_schema() -> void:
	for c: String in ["eject", "dock", "undock", "jump", "status", "catalog"]:
		var n := MpContract.fuzz_args(_cmds, c, 200)
		_check("schema: fuzz %s -> 0 not bad_args" % c, n == 0, str(n))
	# Type rules through a scratch command that has one argument of every type.
	var spec := {"level": "meta", "summary": "test", "args": {
		"i": {"type": "int", "min": 0, "max": 10}, "f": {"type": "float", "min": -1.0, "max": 1.0},
		"s": {"type": "string"}, "b": {"type": "bool"}, "v": {"type": "vec3"},
		"e": {"type": "enum", "values": ["a", "b"]}, "c": {"type": "cells"}, "st": {"type": "station"},
		"id": {"type": "id"}, "d": {"type": "dict"}}}
	_cmds.register("t_types", spec, Callable(), func(_seat: PlayerSession, a: Dictionary) -> CmdResult:
		return CmdResult.success({"args": a}))
	var ok := _cmds.submit("local", "t_types", {"i": 3.0, "f": 1, "s": "x", "b": true, "v": [1, 2, 3], "e": "a", "c": [[1, 2, 3]], "st": "home"}, "ui")
	_check("schema: valid dict of every type passes", ok.ok, ok.reason)
	_check("schema: integral float becomes int", ok.ok and typeof((ok.data["args"] as Dictionary)["i"]) == TYPE_INT)
	_check("schema: int becomes float", ok.ok and typeof((ok.data["args"] as Dictionary)["f"]) == TYPE_FLOAT)
	for bad: Dictionary in [{"i": 11}, {"i": 1.5}, {"f": 2.0}, {"f": NAN}, {"s": 1}, {"b": 1}, {"v": [1, 2]}, {"v": [1, 2, "x"]},
			{"e": "c"}, {"c": [[1, 2]]}, {"c": [[1, 2, 3.5]]}, {"c": "x"}, {"st": ""}, {"st": "a b"}, {"id": 0}, {"id": "1"},
			{"zz": 1}]:
		var r := _cmds.submit("local", "t_types", bad, "ui")
		_check("schema: rejects %s" % [bad], r.code == "bad_args", r.code)
	var big: Array = []
	for i in 4097:
		big.append([0, 0, 0])
	_check("schema: cells over 4096 rejected from a seat", _cmds.submit("local", "t_types", {"c": big}, "seat").code == "bad_args")
	_check("schema: the local UI may send up to build_max_cells", _cmds.submit("local", "t_types", {"c": big}, "ui").code != "bad_args")
	for bad_d: Variant in [[1], "x", 3, null]:
		_check("schema: dict rejects %s" % [bad_d], _cmds.submit("local", "t_types", {"d": bad_d}, "ui").code == "bad_args")
	var dd := _cmds.submit("local", "t_types", {"d": {"a": [1, {"b": 2}]}}, "ui")
	_check("schema: dict passes a plain object", dd.ok, dd.reason)
	_check("schema: dict over MAX_DICT_JSON rejected", _cmds.submit("local", "t_types", {"d": {"k": "x".repeat(Commands.MAX_DICT_JSON)}}, "ui").code == "bad_args")
	_check("schema: unresolvable id is invalid_target", _cmds.submit("local", "t_types", {"id": 60000}, "ui").code == "invalid_target")
	_check("schema: resolvable id passes", _cmds.submit("local", "t_types", {"id": _ids.id_of(_main.player)}, "ui").ok)
	var raised := _cmds.submit("local", "t_missing_exec", {}, "ui")
	_check("schema: still unknown", raised.code == "unknown_command")
	_cmds.register("t_null_exec", {"level": "meta", "summary": "x", "args": {}}, Callable(), func(_s: PlayerSession, _a: Dictionary) -> Variant:
		return null)
	_check("schema: execute returning null is internal", _cmds.submit("local", "t_null_exec", {}, "ui").code == "internal")


func _test_owner_acts() -> void:
	var a := _agent("agent:own", _main.player.global_position + Vector3(0, 0, 800))
	_check("owner_acts: agent seat exists with ship", a != null and a.ship != null)
	_check("owner_acts: agent jump -> not_allowed", MpContract.expect(self, _cmds, "agent:own", "jump", {"system": 1}, "not_allowed"))
	_check("owner_acts: agent eject -> not_allowed", MpContract.expect(self, _cmds, "agent:own", "eject", {}, "not_allowed"))
	a.ship = _main.player
	a.driving_local = true
	_check("owner_acts: driving_local jump still not_allowed", MpContract.expect(self, _cmds, "agent:own", "jump", {"system": 1}, "not_allowed"))
	_check("owner_acts: driving_local eject still not_allowed", MpContract.expect(self, _cmds, "agent:own", "eject", {}, "not_allowed"))
	a.driving_local = false
	_main.seats.remove_seat("agent:own")


func _test_rate_limit() -> void:
	_cmds.register("t_intent", {"level": "L1", "summary": "test", "args": {}, "rate": "intent"}, Callable(),
		func(_s: PlayerSession, _a: Dictionary) -> CmdResult: return CmdResult.success())
	_agent("agent:rate")
	var ok := 0
	var limited := 0
	for i in 10:
		var r := _cmds.submit("agent:rate", "t_intent", {}, "seat")
		if r.ok:
			ok += 1
		elif r.code == "rate_limited":
			limited += 1
	_check("rate_limit: 4 ok / 6 limited", ok == 4 and limited == 6, "%d/%d" % [ok, limited])
	var free_ok := 0
	for o: String in ["ui", "system"]:
		for i in 10:
			if _cmds.submit("agent:rate", "t_intent", {}, o).ok:
				free_ok += 1
	_check("rate_limit: ui and system never limited", free_ok == 20, str(free_ok))
	var other := _agent("agent:rate2")
	_check("rate_limit: bucket is per seat", other != null and _cmds.submit("agent:rate2", "t_intent", {}, "seat").ok)
	_main.state.world_time += 1.0   # 2 tokens per second
	var after := 0
	for i in 5:
		if _cmds.submit("agent:rate", "t_intent", {}, "rule").ok:
			after += 1
	_check("rate_limit: refills with game time (rule origin counts too)", after == 2, str(after))
	_main.seats.remove_seat("agent:rate")
	_main.seats.remove_seat("agent:rate2")


func _test_gate_hook() -> void:
	_cmds.register("t_free", {"level": "meta", "summary": "test", "args": {}}, Callable(),
		func(_s: PlayerSession, _a: Dictionary) -> CmdResult: return CmdResult.success())
	_agent("agent:g1")
	_agent("agent:g2")
	_cmds.add_gate("block_g1", func(seat: PlayerSession, _c: String, _a: Dictionary, _o: String) -> CmdResult:
		return CmdResult.fail("parked", "Parked for the test.") if seat.id == "agent:g1" else null)
	_check("gate_hook: blocks the one seat", _cmds.submit("agent:g1", "t_free", {}, "seat").code == "parked")
	_check("gate_hook: other seat passes", _cmds.submit("agent:g2", "t_free", {}, "seat").ok)
	_check("gate_hook: ui skips gates", _cmds.submit("local", "t_free", {}, "ui").ok)
	_check("gate_hook: system skips gates", _cmds.submit("agent:g1", "t_free", {}, "system").ok)
	_cmds.remove_gate("block_g1")
	_check("gate_hook: remove_gate restores", _cmds.submit("agent:g1", "t_free", {}, "seat").ok)
	_main.seats.remove_seat("agent:g1")
	_main.seats.remove_seat("agent:g2")


func _test_paused() -> void:
	_agent("agent:pz")
	paused = true
	var seat_r := _cmds.submit("agent:pz", "t_free", {}, "seat")
	var rule_r := _cmds.submit("agent:pz", "t_free", {}, "rule")
	var ui_r := _cmds.submit("local", "t_free", {}, "ui")
	var sys_r := _cmds.submit("local", "t_free", {}, "system")
	paused = false
	_check("paused: seat -> paused", seat_r.code == "paused", seat_r.code)
	_check("paused: rule -> paused", rule_r.code == "paused", rule_r.code)
	_check("paused: ui executes", ui_r.ok, ui_r.code)
	_check("paused: system -> paused (only ui is exempt)", sys_r.code == "paused", sys_r.code)
	_main.seats.remove_seat("agent:pz")


func _test_executed_signal() -> void:
	var seen: Array = []
	var cb := func(seat_id: String, cmd: String, args: Dictionary, r: CmdResult, origin: String) -> void:
		seen.append([seat_id, cmd, args, r, origin])
	_cmds.executed.connect(cb)
	var r1 := _cmds.submit("local", "t_free", {}, "ui")
	var r2 := _cmds.submit("local", "t_free", {"zz": 1}, "ui")
	var r3 := _cmds.submit("local", "nope", {}, "ui")
	_cmds.executed.disconnect(cb)
	_check("executed_signal: once per submit", seen.size() == 3, str(seen.size()))
	_check("executed_signal: same result objects", seen.size() == 3 and seen[0][3] == r1 and seen[1][3] == r2 and seen[2][3] == r3)
	_check("executed_signal: carries seat, cmd, origin", seen.size() == 3 and seen[0][0] == "local" and seen[0][1] == "t_free" and seen[0][4] == "ui")
	var rec := _cmds.recent(3)
	_check("executed_signal: recent holds the last three", rec.size() == 3 and rec[0]["cmd"] == "t_free" and rec[2]["cmd"] == "nope" and rec[2]["result"]["code"] == "unknown_command", str(rec))
	_check("executed_signal: host_tick stamped", r1.host_tick == _main.host_tick() and rec[0]["tick"] == r1.host_tick)
	for i in 300:
		_cmds.submit("local", "t_free", {}, "ui")
	_check("executed_signal: ring of 256", _cmds.recent(1000).size() == 256)


func _test_status_catalog() -> void:
	var s := _cmds.submit("local", "status", {}, "ui")
	_check("status: ok with seat, credits, ship", s.ok and (s.data["seat"] as Dictionary)["id"] == "local" and s.data["credits"] == _main.state.credits and (s.data["ship"] as Dictionary).has("hull"), str(s.data))
	_check("status: json safe", JSON.stringify(s.to_dict()) != "")
	var c := _cmds.submit("local", "catalog", {}, "ui")
	_check("catalog: command returns the catalog", c.ok and (c.data["commands"] as Array).size() == _cmds.catalog().size())
	_check("catalog: json safe", JSON.stringify(c.to_dict()) != "")


# --- dock -------------------------------------------------------------------------------

func _test_dock_home() -> void:
	var m := _main
	var st := m.station
	var p := m.player
	var r := Tuning.g().dock_range
	p.global_position = st.com_world() + Vector3(0, 0, r * 0.4)
	p.linear_velocity = Vector3.ZERO
	var ok := _cmds.submit("local", "dock", {"station": "home"}, "ui")
	_check("dock_cmd: home in range -> ok", ok.ok, ok.reason)
	_check("dock_cmd: docked_at home", m.docked_at == "home" and m.local_seat().docked_at == "home", m.docked_at)
	_check("dock_cmd: again is ok (idempotent)", _cmds.submit("local", "dock", {"station": "home"}, "ui").ok)
	_check("dock_cmd: unknown station -> invalid_target", _cmds.submit("local", "dock", {"station": "zz_nowhere"}, "ui").code == "invalid_target")
	var und := _cmds.submit("local", "undock", {}, "ui")
	_check("undock_cmd: local undock ok", und.ok and m.docked_at == "" and m.local_seat().docked_at == "", und.reason)
	await _frames(3)
	_check("undock_cmd: stays undocked while still in range", m.docked_at == "", m.docked_at)
	_check("undock_cmd: not docked -> not_docked", _cmds.submit("local", "undock", {}, "ui").code == "not_docked")
	p.global_position = st.com_world() + Vector3(0, 0, r * 6.0)
	await _frames(3)
	_check("dock_cmd: far away -> not_in_range", _cmds.submit("local", "dock", {"station": "home"}, "ui").code == "not_in_range")
	p.global_position = st.com_world() + Vector3(0, 0, r * 0.4)
	p.linear_velocity = Vector3.ZERO
	await _frames(3)
	_check("dock_cmd: proximity docking unchanged (docks again after leaving and returning)", m.docked_at == "home", m.docked_at)


func _test_dock_agent() -> void:
	var m := _main
	var post: NpcStation = null
	for s in m.system.npc_stations():
		if s.kind == NpcStation.Kind.TRADE_POST and Trade.refusal(m.state, s.entry) == "":
			post = s
			break
	_check("dock_agent: scenario has a trade post", post != null)
	if post == null:
		return
	var at := post.com_world() + Vector3(0, 0, post.dock_range() * 0.4)
	var a := _agent("agent:dock", at)
	var ship := a.ship
	ship.linear_velocity = Vector3.ZERO
	var player_pos := m.player.global_position
	var seen: Array = []
	var cb := func(seat: PlayerSession, o: String, n: String) -> void: seen.append([seat.id, o, n])
	m.seats.docked_changed.connect(cb)
	var r := _cmds.submit("agent:dock", "dock", {"station": post.station_id}, "seat")
	_check("dock_agent: ok", r.ok, "%s %s" % [r.code, r.reason])
	_check("dock_agent: docked_at set", a.docked_at == post.station_id, a.docked_at)
	_check("dock_agent: docked_changed emitted once", seen.size() == 1 and seen[0] == ["agent:dock", "", post.station_id], str(seen))
	_check("dock_agent: the player's position unchanged", m.player.global_position.is_equal_approx(player_pos), "%s -> %s" % [player_pos, m.player.global_position])
	await _frames(3)
	_check("dock_agent: ram_immune while slow", ship.ram_immune, "ram_immune false")
	_check("dock_agent: stays docked while in range", a.docked_at == post.station_id)
	ship.global_position = post.com_world() + Vector3(0, 0, post.dock_range() * 4.0)
	await _frames(Seats.UNDOCK_TICKS + 3)
	_check("dock_agent: auto-clears after leaving range", a.docked_at == "", a.docked_at)
	_check("dock_agent: auto-clear emitted docked_changed", seen.size() == 2 and seen[1][2] == "", str(seen))
	var far := _cmds.submit("agent:dock", "dock", {"station": post.station_id}, "seat")
	_check("dock_agent: out of range -> not_in_range", far.code == "not_in_range", far.code)
	_check("dock_agent: undock without dock -> not_docked", _cmds.submit("agent:dock", "undock", {}, "seat").code == "not_docked")
	m.seats.docked_changed.disconnect(cb)
	var noship := _agent("agent:noship")
	_check("dock_agent: seat without ship -> no_ship", noship != null and _cmds.submit("agent:noship", "dock", {"station": "home"}, "seat").code == "no_ship")
	# A hostile faction refuses docking.
	var fid := post.entry.get("faction", "") as String
	if fid != "":
		var save_standing: int = m.state.reputation.get(fid, 0)
		m.state.reputation[fid] = -1000
		a.ship.global_position = at
		var refused := _cmds.submit("agent:dock", "dock", {"station": post.station_id}, "seat")
		_check("dock_agent: hostile station -> refused 'Docking refused'", refused.code == "refused" and refused.reason == "Docking refused", "%s %s" % [refused.code, refused.reason])
		m.state.reputation[fid] = save_standing


# --- eject -----------------------------------------------------------------------------

func _test_eject() -> void:
	var m := _main
	var p := m.player
	var st := m.station
	p.global_position = st.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)
	p.linear_velocity = Vector3.ZERO
	_check("eject_cmd: dock first", _cmds.submit("local", "dock", {"station": "home"}, "ui").ok)
	var why := m.escape.eject_block_reason()
	var r := _cmds.submit("local", "eject", {}, "ui")
	_check("eject_cmd: docked -> refused with Escape's reason", r.code == "refused" and r.reason == why and why != "", "%s | %s | %s" % [r.code, r.reason, why])
	_agent("agent:ej", p.global_position + Vector3(0, 0, 900))
	_check("eject_cmd: agent seat -> not_allowed", MpContract.expect(self, _cmds, "agent:ej", "eject", {}, "not_allowed"))
	p.global_position = st.com_world() + Vector3(0, 0, Tuning.g().dock_range * 5.0)
	await _frames(3)
	_check("eject_cmd: undocked now", m.docked_at == "", m.docked_at)
	var old := p
	var ok := _cmds.submit("local", "eject", {}, "ui")
	await _frames(5)
	_check("eject_cmd: local eject ok", ok.ok, "%s %s" % [ok.code, ok.reason])
	_check("eject_cmd: shuttle is the player (as S1a manual eject)", m.player != old and m.player.is_escape, "player is_escape=%s" % m.player.is_escape)


# --- jump -------------------------------------------------------------------------------

func _test_jump_and_netids_jump() -> void:
	var m := _main
	var gal := m.state.galaxy
	var tun := Tuning.g()
	var save := [tun.gate_charge_s, tun.jump_tunnel_min_s, tun.jump_spool_s]
	tun.gate_charge_s = 0.2
	tun.jump_tunnel_min_s = 0.3
	tun.jump_spool_s = 0.4
	var other := -1
	for l in gal.links_of(gal.home_id):
		if gal.lane_open(l, m.state):
			other = gal.other_end(l, gal.home_id)
			break
	_check("jump_cmd: have a neighbour", other >= 0)
	var no_drive := _cmds.submit("local", "jump", {"system": other}, "ui")
	_check("jump_cmd: no drive -> refused 'No jump drive'", no_drive.code == "refused" and no_drive.reason == "No jump drive", "%s %s" % [no_drive.code, no_drive.reason])
	var p := m.player
	var placed := false
	for z in p.grid.sz:
		for y in p.grid.sy:
			for x in p.grid.sx:
				if not placed and p.grid.get_at(x, y, z) == Blocks.AIR:
					p.grid.set_at(x, y, z, Blocks.JUMP_DRIVE)
					placed = true
	var nv := _cmds.submit("local", "jump", {"system": other}, "ui")
	_check("jump_cmd: not visited -> refused with can_jump text", nv.code == "refused" and nv.reason == m.jump.can_jump(other), nv.reason)
	m.state.visit(other)
	_check("jump_cmd: both system and gate -> bad_args", _cmds.submit("local", "jump", {"system": other, "gate": "x"}, "ui").code == "bad_args")
	_check("jump_cmd: neither -> bad_args", _cmds.submit("local", "jump", {}, "ui").code == "bad_args")
	_check("jump_cmd: unknown gate -> invalid_target", _cmds.submit("local", "jump", {"gate": "zz_none"}, "ui").code == "invalid_target")
	var old_home_ids: Array[int] = []
	var old_bodies: Array[VoxelBody] = [m.station]
	for b in old_bodies:
		old_home_ids.append(_ids.id_of(b))
	var started: Array = []
	m.jump.travel_started.connect(func(t: int) -> void: started.append(t))
	var ok := _cmds.submit("local", "jump", {"system": other}, "ui")
	_check("jump_cmd: valid jump ok", ok.ok, "%s %s" % [ok.code, ok.reason])
	_check("jump_cmd: travel_started emitted", started == [other], str(started))
	_check("jump_cmd: busy while travelling -> refused 'Travel in progress'", _cmds.submit("local", "jump", {"system": other}, "ui").reason == "Travel in progress")
	var i := 0
	while i < 2400 and (m.jump.state != JumpController.State.IDLE or i < 4):
		await physics_frame
		i += 1
	_check("jump_cmd: arrived", m.state.current_system == other, str(m.state.current_system))
	await _frames(3)
	# netids_jump
	var stale := true
	for id in old_home_ids:
		stale = stale and id > 0 and _ids.body(id) == null
	_check("netids_jump: old system's ids resolve to null", stale, str(old_home_ids))
	var fresh := true
	var n := 0
	for c in m.system.get_children():
		var vb := c as VoxelBody
		if vb != null:
			n += 1
			fresh = fresh and _ids.id_of(vb) > 0 and _ids.body(_ids.id_of(vb)) == vb
	_check("netids_jump: new system's bodies have ids", n > 0 and fresh, "bodies=%d" % n)
	_check("netids_jump: player has an id", _ids.id_of(m.player) > 0 and _ids.body(_ids.id_of(m.player)) == m.player)
	tun.gate_charge_s = save[0]
	tun.jump_tunnel_min_s = save[1]
	tun.jump_spool_s = save[2]


# --- net ids ----------------------------------------------------------------------------

func _test_netids() -> void:
	var m := _main
	var bodies: Array[VoxelBody] = []
	for c in m.system.get_children():
		var vb := c as VoxelBody
		if vb != null:
			bodies.append(vb)
	var all_ok := not bodies.is_empty()
	var seen := {}
	for vb in bodies:
		var id := _ids.id_of(vb)
		all_ok = all_ok and id >= 1 and id <= 65535 and _ids.body(id) == vb and not seen.has(id)
		seen[id] = true
	_check("netids: every body of the home system has a distinct id in 1..65535", all_ok, "n=%d" % bodies.size())
	_check("netids: ship, station, rock", _ids.id_of(m.player) > 0 and _ids.id_of(m.station) > 0 and _count_rocks() > 0)
	_check("netids: all_ids lists them", _ids.all_ids().size() >= bodies.size())
	_check("netids: id_of(non body) == 0", _ids.id_of(m) == 0 and _ids.id_of(null) == 0)
	_check("netids: body(0) and body(unknown) null", _ids.body(0) == null and _ids.body(65000) == null and _ids.body(-5) == null)
	var s1 := m.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(0, 0, 3000)))
	var id1 := _ids.id_of(s1)
	_check("netids: a new ship gets an id", id1 > 0 and _ids.body(id1) == s1)
	s1.queue_free()
	await _frames(2)
	_check("netids: freed body resolves to null", _ids.body(id1) == null and not _ids.all_ids().has(id1))
	var fresh_ids: Array[int] = []
	for i in 6:
		var s := m.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(0, 0, 3200 + i * 100)))
		fresh_ids.append(_ids.id_of(s))
	_check("netids: released id not reused within 600 ticks", not fresh_ids.has(id1) and not fresh_ids.has(0), "%d in %s" % [id1, str(fresh_ids)])


func _count_rocks() -> int:
	var n := 0
	for c in _main.system.get_children():
		if c is VoxelBody and not c is Ship and not c is Station and not c is NpcStation:
			n += 1
	return n


func _test_netids_recycle() -> void:
	var m := _main
	_ids._released.clear()
	_ids._next = NetIds.MAX_ID + 1   # the fresh range is used up
	var a := m.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(0, 0, 4000)))
	var b := m.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(0, 0, 4100)))
	_check("netids_recycle: exhausted range gives id 0", _ids.id_of(a) == 0 and _ids.id_of(b) == 0)
	# Free a body that does have an id: the local player's escort rock is not safe to free, use a fresh ship from before.
	var victim: VoxelBody = null
	for id in _ids.all_ids():
		var vb := _ids.body(id)
		if vb is Ship and vb != m.player and vb != a and vb != b:
			victim = vb
			break
	_check("netids_recycle: have a victim with an id", victim != null)
	if victim == null:
		return
	var vid := _ids.id_of(victim)
	victim.queue_free()
	await _frames(2)
	var c := m.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(0, 0, 4200)))
	_check("netids_recycle: not reused right away", _ids.id_of(c) == 0, str(_ids.id_of(c)))
	_ids._clock += NetIds.REUSE_TICKS - 10
	var d := m.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(0, 0, 4300)))
	_check("netids_recycle: not reused at 590 ticks", _ids.id_of(d) == 0)
	_ids._clock += 10
	var e := m.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(0, 0, 4400)))
	_check("netids_recycle: reused after 600 ticks", _ids.id_of(e) == vid and _ids.body(vid) == e, "%d vs %d" % [_ids.id_of(e), vid])


func _test_netids_cost() -> void:
	var m := _main
	m.raid.time_left = 1.0
	_ids.profile = true
	_ids.profile_usec = 0
	_ids.profile_calls = 0
	var t0 := Time.get_ticks_usec()
	await _frames(600)
	var wall := Time.get_ticks_usec() - t0
	_ids.profile = false
	var per_tick_ms := float(_ids.profile_usec) / 1000.0 / 600.0
	print("netids_cost: %d node_added calls, %d us total, %.5f ms/tick (600 ticks, %.1f s wall)" % [_ids.profile_calls, _ids.profile_usec, per_tick_ms, wall / 1.0e6])
	_check("netids_cost: handler <= 0.02 ms per tick", per_tick_ms <= TimingCalib.limit(0.02), "%.5f ms" % per_tick_ms)
	_check("netids_cost: the raid ran (not calm any more) and nodes were added", _main.raid.phase != RaidDirector.Phase.CALM and _ids.profile_calls > 5,
		"phase %d calls %d" % [_main.raid.phase, _ids.profile_calls])
	# Per body: 20 ships entering the tree in one tick.
	_ids.profile = true
	_ids.profile_usec = 0
	_ids.profile_calls = 0
	var ships: Array[Ship] = []
	for i in 20:
		ships.append(_main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(0, 0, 5000 + i * 80))))
	_ids.profile = false
	var per_call := float(_ids.profile_usec) / maxf(float(_ids.profile_calls), 1.0)
	print("netids_cost: 20 ships: %d node_added calls, %d us, %.2f us per call" % [_ids.profile_calls, _ids.profile_usec, per_call])
	var all_ids := true
	for sh in ships:
		all_ids = all_ids and _ids.id_of(sh) > 0
	_check("netids_cost: the 20 ships all got ids", all_ids)
	_check("netids_cost: under 200 us per node added even when registering", per_call < 200.0, "%.2f" % per_call)
