extends SceneTree
const TimingCalib := preload("res://tests/timing_calib.gd")
## Sandbox track S2 (docs/plan-sandbox-track.md): live instrumentation. The probe slots (percentiles, exclusive and nested
## sections, the hull-split tag), the census row, the progress table, a scripted system for 60 game seconds in which every
## slot and every census field is read, and the cost per tick of the hooks.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_sandbox_probe.gd
## Optional: -- --only=unit | system | cost

const LIVE_SLOTS: Array[String] = ["DIRECTOR", "ECON", "TRAFFIC", "PILOT", "TURRET", "LIVEBATTLE", "ECONLIVE", "TICK"]
const ROW_FIELDS: Array[String] = ["t", "wall_s", "tick", "traffic", "battle_ships", "shuttles", "wrecks", "debris", "shipments",
	"raiders", "pilots", "rss_mb", "objects", "nodes", "orphans", "split_ticks", "stuck"]
const TABLE_FIELDS: Array[String] = ["id", "ship", "faction", "mode", "phase", "age_s", "path_m", "net_m", "window_s", "exempt", "stuck", "split"]

var _failed := 0
var _main: Main


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok:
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
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	if only == "" or only == "unit":
		await _test_off()
		await _test_math()
		await _test_split_tag()
		await _test_table_rules()
	if only == "" or only == "system":
		await _test_system()
	if only == "" or only == "cost":
		await _test_cost()
	PerfProbe.live_stop()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


## A section of `ms` milliseconds without waiting: `begin` taken that long ago.
func _ago(ms: float) -> int:
	return Time.get_ticks_usec() - int(ms * 1000.0)


func _near(v: float, want: float, rel: float) -> bool:
	return absf(v - want) <= want * rel


# --- the probe on its own --------------------------------------------------------------------------------------------

func _test_off() -> void:
	PerfProbe.live_stop()
	PerfProbe.live_reset()
	_check("off: live is false", not PerfProbe.live)
	_check("off: begin returns 0", PerfProbe.begin() == 0)
	await physics_frame
	PerfProbe.add(PerfProbe.Slot.PILOT, 0)
	PerfProbe.add_nested(PerfProbe.Slot.ECON, 0)
	PerfProbe.add_excl(PerfProbe.Slot.DIRECTOR, 0, PerfProbe.excl_mark())
	PerfProbe.note_split(5.0)
	var snap := PerfProbe.live_snapshot()
	var n := 0
	for k: String in snap["slots"]:
		n += (snap["slots"][k] as Dictionary)["n"] as int
	_check("off: no slot records anything", n == 0, str(n))
	_check("off: no split counted", ((snap["split"] as Dictionary)["count"] as int) == 0)
	var main_off := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(main_off)
	await physics_frame
	_check("off: Main adds no census node", main_off.get_node_or_null("SandboxCensus") == null)
	_check("off: and does not start the probe", not PerfProbe.live)
	main_off.queue_free()
	await process_frame
	await process_frame


func _test_math() -> void:
	PerfProbe.live_start()
	# 200 ticks: two pilots of 1 ms (2 ms per tick), every 40th tick a turret system of 20 ms on top.
	for i in 200:
		await physics_frame
		for k in 2:
			PerfProbe.add(PerfProbe.Slot.PILOT, _ago(1.0))
		if i % 40 == 0:
			PerfProbe.add(PerfProbe.Slot.TURRET, _ago(20.0))
	var snap := PerfProbe.live_snapshot()
	var s := snap["slots"] as Dictionary
	var pilot := s["PILOT"] as Dictionary
	var turret := s["TURRET"] as Dictionary
	var tick := s["TICK"] as Dictionary
	_check("math: PILOT n is the ticks it ran", pilot["n"] == 200, str(pilot["n"]))
	_check("math: PILOT p50 is the 2 ms sum of its two hooks", _near(pilot["p50"] as float, 2.0, 0.08), str(pilot))
	_check("math: PILOT p99 stays at 2 ms", _near(pilot["p99"] as float, 2.0, 0.08), str(pilot))
	_check("math: TURRET n counts the 5 ticks it ran", turret["n"] == 5, str(turret["n"]))
	_check("math: TURRET max is 20 ms", _near(turret["max"] as float, 20.0, 0.05), str(turret))
	_check("math: TICK is the sum over the physics slots (p50 2 ms, max 22 ms)",
		_near(tick["p50"] as float, 2.0, 0.08) and _near(tick["max"] as float, 22.0, 0.05), str(tick))
	_check("math: percentiles are ordered", (tick["p50"] as float) <= (tick["p95"] as float) and (tick["p95"] as float) <= (tick["p99"] as float)
		and (tick["p99"] as float) <= (tick["max"] as float))
	_check("math: mean per tick spreads the sum over every tick", _near(pilot["mean_tick_ms"] as float, 2.0, 0.1), str(pilot["mean_tick_ms"]))
	_check("math: ticks counts the physics frames", (snap["ticks"] as int) >= 200 and (snap["ticks"] as int) <= 210, str(snap["ticks"]))
	_check("math: a slot that never ran reads zero", ((s["ECON"] as Dictionary)["n"] as int) == 0 and ((s["ECON"] as Dictionary)["max"] as float) == 0.0)
	# Exclusive and nested: a 10 ms director tick with a 4 ms econ tick inside is 6 ms + 4 ms.
	PerfProbe.live_reset()
	await physics_frame
	var pt := _ago(10.0)
	var pm := PerfProbe.excl_mark()
	PerfProbe.add_nested(PerfProbe.Slot.ECON, _ago(4.0))
	PerfProbe.add_excl(PerfProbe.Slot.DIRECTOR, pt, pm)
	s = PerfProbe.live_snapshot()["slots"] as Dictionary
	_check("excl: ECON takes its 4 ms", _near((s["ECON"] as Dictionary)["max"] as float, 4.0, 0.1), str(s["ECON"]))
	_check("excl: DIRECTOR keeps 6 ms without it", _near((s["DIRECTOR"] as Dictionary)["max"] as float, 6.0, 0.1), str(s["DIRECTOR"]))
	_check("excl: TICK counts the director tick once (10 ms)", _near((s["TICK"] as Dictionary)["max"] as float, 10.0, 0.1), str(s["TICK"]))


func _test_split_tag() -> void:
	PerfProbe.live_start()
	await physics_frame
	PerfProbe.add(PerfProbe.Slot.PILOT, _ago(1.0))
	PerfProbe.note_split(300.0)
	await physics_frame
	PerfProbe.add(PerfProbe.Slot.PILOT, _ago(1.0))
	await physics_frame
	PerfProbe.add(PerfProbe.Slot.PILOT, _ago(1.0))
	var snap := PerfProbe.live_snapshot()
	var sp := snap["split"] as Dictionary
	_check("split: one tick is tagged", sp["count"] == 1, str(sp))
	_check("split: its cost is the split plus the slots (301 ms)", _near(sp["max_ms"] as float, 301.0, 0.03), str(sp["max_ms"]))
	_check("split: the log names the frame", (sp["log"] as Array).size() == 1 and ((sp["log"] as Array)[0] as Dictionary).has("frame"))
	_check("split: TICK holds only the 2 untagged ticks", (((snap["slots"] as Dictionary)["TICK"] as Dictionary)["n"] as int) == 2,
		str((snap["slots"] as Dictionary)["TICK"]))
	_check("split: PILOT still saw all 3 ticks", (((snap["slots"] as Dictionary)["PILOT"] as Dictionary)["n"] as int) == 3)


func _test_table_rules() -> void:
	# The pure part of the progress table, on a fabricated track: stuck, exempt phase, moving, short window.
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	await physics_frame
	var sp := _enter_outpost(m)
	m.traffic.use_worker = false
	m.traffic.populate(sp, sp.def, m.state)
	await _until(func() -> bool: return SandboxCensus.pilots_of(m).size() >= 2, 1800)
	var pilots := SandboxCensus.pilots_of(m)
	_check("table: the scene has pilots", pilots.size() >= 2, str(pilots.size()))
	if pilots.size() >= 2:
		var still: Array[Vector3] = []
		var moving: Array[Vector3] = []
		for i in 5:
			still.append(Vector3(10, 0, 0))
			moving.append(Vector3(100.0 * float(i), 0, 0))
		var track := {
			pilots[0].ship.get_instance_id(): {"born": 0.0, "pos": still},
			pilots[1].ship.get_instance_id(): {"born": 0.0, "pos": moving},
		}
		pilots[0].phase = NpcPilot.Phase.GO_GATE
		pilots[1].phase = NpcPilot.Phase.GO_GATE
		var rows := SandboxCensus.build_table(m, track, 100.0, false, 5.0, 20.0)
		var by := {}
		for r in rows:
			by[r["id"]] = r
		var a := by.get(pilots[0].ship.get_instance_id(), {}) as Dictionary
		var b := by.get(pilots[1].ship.get_instance_id(), {}) as Dictionary
		_check("table: rows carry every field", a.size() > 0 and TABLE_FIELDS.all(func(k: String) -> bool: return a.has(k)), str(a.keys()))
		_check("table: no movement in a full window is stuck", a.get("stuck", false) as bool, str(a))
		_check("table: path and net of the moving one", _near(b.get("path_m", 0.0) as float, 400.0, 0.01) and _near(b.get("net_m", 0.0) as float, 400.0, 0.01), str(b))
		_check("table: a moving ship is not stuck", not (b.get("stuck", true) as bool))
		_check("table: age is now minus born", _near(a.get("age_s", 0.0) as float, 100.0, 0.001))
		pilots[0].phase = NpcPilot.Phase.WAIT
		a = SandboxCensus.build_table(m, track, 100.0, false, 5.0, 20.0).filter(func(r: Dictionary) -> bool: return r["id"] == pilots[0].ship.get_instance_id())[0]
		_check("table: waiting at the dock is exempt, not stuck", (a["exempt"] as bool) and not (a["stuck"] as bool), str(a))
		pilots[0].phase = NpcPilot.Phase.GO_GATE
		a = SandboxCensus.build_table(m, track, 100.0, false, 5.0, 40.0).filter(func(r: Dictionary) -> bool: return r["id"] == pilots[0].ship.get_instance_id())[0]
		_check("table: a window shorter than asked is not judged", not (a["stuck"] as bool), str(a))
		a = SandboxCensus.build_table(m, track, 100.0, true, 5.0, 20.0).filter(func(r: Dictionary) -> bool: return r["id"] == pilots[0].ship.get_instance_id())[0]
		_check("table: the hull-split tag is carried", a["split"] as bool)
	var row := {"traffic": 13, "battle_ships": 16, "shuttles": 2, "wrecks": 7, "debris": 80, "shipments": 161, "raiders": 8}
	var bad := SandboxCensus.b1_violations(row)
	_check("b1: names exactly the fields above their bound", bad.size() == 3 and "traffic=13>12" in bad and "wrecks=7>6" in bad and "shipments=161>160" in bad, str(bad))
	m.queue_free()
	await process_frame
	await process_frame


# --- the scripted system ---------------------------------------------------------------------------------------------

func _enter_outpost(m: Main) -> SystemSpace:
	var gal := m.state.galaxy
	var info: SystemInfo = null
	for want: int in [SystemInfo.Type.FACTION_CORE, SystemInfo.Type.TRADE_HUB]:
		for s in gal.systems:
			if s.type == want and s.id != gal.home_id:
				info = s
				break
		if info != null:
			break
	info.faction = "salvagers"
	var d := SystemContent.describe(info, gal)
	var sp := SystemSpace.new()
	sp.main = m
	sp.plan_build(d)
	while not sp.step(INF, true):
		pass
	if m.system != null and is_instance_valid(m.system) and m.system != sp:
		m.system.visible = false
	m.add_child(sp)
	m.system = sp
	m.state.current_system = info.id
	if m.player != null:
		m.player.global_position = Vector3(0, 0, 3000)
	return sp


func _until(cond: Callable, max_frames: int) -> bool:
	for i in max_frames:
		if cond.call() as bool:
			return true
		await physics_frame
	return cond.call() as bool


func _test_system() -> void:
	OS.set_environment("VOXELRAUM_PROBE", "1")
	PerfProbe.live_stop()
	SandboxCensus.reset()
	Teams.reset()
	var econ_was := Tuning.g().econ_enabled
	Tuning.g().econ_enabled = true
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	await _frames(2)
	_main.live.use_worker = false
	_main.traffic.use_worker = false
	var census := _main.get_node_or_null("SandboxCensus") as SandboxCensus
	_check("system: the probe is on and the census node exists", PerfProbe.live and census != null)
	if census == null:
		OS.unset_environment("VOXELRAUM_PROBE")
		Tuning.g().econ_enabled = econ_was
		return
	census.census_s = 20.0
	census.progress_s = 2.0
	census.window_s = 20.0
	census._next_progress = -1.0
	var sp := _enter_outpost(_main)
	_main.traffic.populate(sp, sp.def, _main.state)
	var ev := SimEvent.new()
	ev.id = 901
	ev.kind = SimEvent.Kind.BORDER_ATTACK
	ev.attacker = "cranefolk"
	ev.defender = "salvagers"
	ev.target = _main.state.current_system
	ev.from_system = -1
	ev.force = {"corvette": 2, "fighter": 1}
	_main.live.begin(ev, {"attackers": {"corvette": 2, "fighter": 1}, "defenders": {"corvette": 1}, "turrets_left": 2, "shield": 1.0,
		"station_hp": 0.8, "elapsed": 0.0}, true)
	PerfProbe.live_reset()
	var t_start := _main.state.world_time
	await _frames(3600)
	var game_s := _main.state.world_time - t_start
	print("INFO scripted system: ", snappedf(game_s, 0.1), " game seconds, ", census.table().size(), " pilots in the table, ", SandboxCensus.rows.size(), " census rows")
	_check("system: ran 60 game seconds", game_s >= 59.0, str(game_s))
	var snap := PerfProbe.live_snapshot()
	print(PerfProbe.live_table())
	var slots := snap["slots"] as Dictionary
	for k in LIVE_SLOTS:
		var r := slots[k] as Dictionary
		_check("system: slot %s has samples and a full p50/p95/p99/max" % k,
			(r["n"] as int) > 0 and (r["max"] as float) > 0.0 and (r["p50"] as float) > 0.0
			and (r["p50"] as float) <= (r["p95"] as float) and (r["p95"] as float) <= (r["p99"] as float) and (r["p99"] as float) <= (r["max"] as float) * 1.0001,
			str(r))
	_check("system: the census ran on its own schedule (at least 2 rows in 60 s at 20 s)", SandboxCensus.rows.size() >= 2, str(SandboxCensus.rows.size()))
	var row := census.take(_main.state.world_time)
	for f in ROW_FIELDS:
		_check("system: census field %s is there" % f, row.has(f))
	_check("system: RSS is read", (row["rss_mb"] as float) > 50.0, str(row["rss_mb"]))
	_check("system: OBJECT_COUNT and OBJECT_NODE_COUNT are read", (row["objects"] as int) > 1000 and (row["nodes"] as int) > 100, str([row["objects"], row["nodes"]]))
	_check("system: the traffic and the battle are counted", (row["traffic"] as int) > 0 and (row["battle_ships"] as int) > 0, str(row))
	_check("system: pilots are counted", (row["pilots"] as int) >= (row["traffic"] as int), str(row))
	_check("system: a calm world is inside every B1 bound", SandboxCensus.b1_violations(row).is_empty(), str(SandboxCensus.b1_violations(row)))
	var table := census.table()
	_check("system: the progress table has a row per pilot", table.size() > 0, str(table.size()))
	if not table.is_empty():
		var first := table[0]
		_check("system: a table row has every field", TABLE_FIELDS.all(func(k: String) -> bool: return first.has(k)), str(first.keys()))
		var moved := table.filter(func(r: Dictionary) -> bool: return (r["path_m"] as float) > 1.0)
		_check("system: pilots moved in the window", moved.size() > 0, str(table))
		_check("system: every row has a mode and a phase name", table.all(func(r: Dictionary) -> bool: return (r["mode"] as String) != "" and (r["phase"] as String) != ""))
	_main.live.hand_back()
	_main.queue_free()
	await _frames(3)
	OS.unset_environment("VOXELRAUM_PROBE")
	Tuning.g().econ_enabled = econ_was
	PerfProbe.live_stop()
	Teams.reset()


# --- cost --------------------------------------------------------------------------------------------------------------

## What the hooks of one tick cost: 30 pilot hooks (6 traffic, 16 battle, 6 shuttle and the wingman) and eight others, the
## director section with its two nested ones, and the close of the tick. The census adds one position sample per pilot every
## 5 s and one row every 5 min, spread over the ticks below.
func _test_cost() -> void:
	const TICKS := 600
	const PILOTS := 30
	var on := PackedFloat64Array()
	var off := PackedFloat64Array()
	for pass_on: bool in [false, true]:
		PerfProbe.live_stop()
		if pass_on:
			PerfProbe.live_start()
		await _frames(3)
		for i in TICKS:
			await physics_frame
			var t0 := Time.get_ticks_usec()
			var pt := PerfProbe.begin()
			var pm := PerfProbe.excl_mark()
			var pe := PerfProbe.begin()
			PerfProbe.add_nested(PerfProbe.Slot.ECON, pe)
			var pl := PerfProbe.begin()
			PerfProbe.add_nested(PerfProbe.Slot.ECONLIVE, pl)
			PerfProbe.add_excl(PerfProbe.Slot.DIRECTOR, pt, pm)
			var pr := PerfProbe.begin()
			PerfProbe.add(PerfProbe.Slot.TRAFFIC, pr)
			for k in PILOTS:
				var pp := PerfProbe.begin()
				PerfProbe.add(PerfProbe.Slot.PILOT, pp)
			for k in 2:
				var ps := PerfProbe.begin()
				PerfProbe.add(PerfProbe.Slot.TURRET, ps)
			var pb := PerfProbe.begin()
			PerfProbe.add(PerfProbe.Slot.LIVEBATTLE, pb)
			var dt := float(Time.get_ticks_usec() - t0) * 0.001
			(on if pass_on else off).append(dt)
	on.sort()
	off.sort()
	var med_on := on[on.size() / 2]
	var med_off := off[off.size() / 2]
	var mean_on := 0.0
	for v in on:
		mean_on += v
	mean_on /= float(on.size())
	var over := med_on - med_off
	print("COST per tick, 38 hook pairs + the tick close: on median %.4f ms, mean %.4f ms, p95 %.4f ms; off median %.4f ms; overhead %.4f ms" % [
		med_on, mean_on, on[int(on.size() * 0.95)], med_off, over])
	var limit := TimingCalib.limit(0.05)
	_check("cost: the hooks of a full tick cost at most 0.05 ms (limit %.3f with the load factor)" % limit, over <= limit, "%.4f ms" % over)
	# The census: one position sample of 30 pilots every 5 s and a row every 5 min, in ms per call.
	PerfProbe.live_start()
	OS.set_environment("VOXELRAUM_PROBE", "1")
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	await _frames(2)
	OS.unset_environment("VOXELRAUM_PROBE")
	var cen := m.get_node("SandboxCensus") as SandboxCensus
	var t1 := Time.get_ticks_usec()
	for i in 20:
		cen.sample_progress(float(i) * 5.0)
	var sample_ms := float(Time.get_ticks_usec() - t1) * 0.001 / 20.0
	var t2 := Time.get_ticks_usec()
	for i in 20:
		SandboxCensus.census_row(m, 0.0)
	var row_ms := float(Time.get_ticks_usec() - t2) * 0.001 / 20.0
	print("COST census: sample_progress %.4f ms per 5 s (%.6f ms per tick), census row %.4f ms per 5 min (%.7f ms per tick)" % [
		sample_ms, sample_ms / 300.0, row_ms, row_ms / 18000.0])
	m.queue_free()
	await process_frame
	await process_frame
