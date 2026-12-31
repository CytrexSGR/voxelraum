extends "res://tests/test_outposts.gd"
## Outposts are seen (docs/plan-sandbox-5-outposts.md): the galaxy map and its card, "Fly there", the line on arrival,
## the scan, the pick, the HUD marker and station readout, the observer, and friendly ships that call.

## Error lines that ask a node outside the tree for its transform.
class TreeErrors extends Logger:
	var n := 0
	var first := ""
	var _mu := Mutex.new()

	func _log_error(_function: String, _file: String, _line: int, code: String, _rationale: String, _editor_notify: bool,
			error_type: int, bt: Array[ScriptBacktrace]) -> void:
		if error_type == Logger.ERROR_TYPE_WARNING or not code.contains("is_inside_tree"):
			return
		_mu.lock()
		n += 1
		if first == "" and not bt.is_empty():
			first = bt[0].format().replace("\n", " / ")
		_mu.unlock()


var _notes: Array[String] = []


func _run() -> void:
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("outposts_seen_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	await _seen()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## A visited foreign system whose owner is not hostile, with gates and rocks.
func _target(state: GameState) -> int:
	for i in state.galaxy.systems.size():
		var info := state.galaxy.get_system(i)
		if i == state.galaxy.home_id or info.faction == "pirates":
			continue
		if info.faction != "" and state.standing(info.faction) == GameState.Standing.HOSTILE:
			continue
		var d := SystemContent.describe(info, state.galaxy)
		if not d.gates.is_empty() and not d.rocks.is_empty() and (d.traffic.get("miners", 0) as int) > 0:
			return i
	return _foreign(state)


## Only the refineries run, and they have no ore: what the outpost lacks stays the same while the test runs.
func _idle_refinery(st: Station) -> void:
	for id in Economy.producers():
		if id == Blocks.REFINERY:
			continue
		for c: Vector3i in st._anchors.get(id, []) as Array:
			st.factory_off[c] = true
	st.refresh_counts(true)


func _scan_items(m: Main) -> Array[Dictionary]:
	var scan := SystemScan.new()
	return scan.items(m, 0.0)


func _item(items: Array[Dictionary], key: String) -> Dictionary:
	for it in items:
		if (it["key"] as String) == key:
			return it
	return {}


func _visitors(m: Main, st: Station) -> Array[Ship]:
	var out: Array[Ship] = []
	for s in m.traffic.ships():
		var p := s.get_node_or_null("NpcPilot") as NpcPilot
		if p != null and p.visit == st:
			out.append(s)
	return out


func _marker(m: Main) -> Hud.StationMarker:
	for c in m.hud.get_children():
		var mk := c as Hud.StationMarker
		if mk != null and mk.outpost:
			return mk
	return null


func _seen() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	var sys := _target(m.state)
	var info := m.state.galaxy.get_system(sys)
	m.state.visit(sys)
	_check("an owned outpost is never called a wreck", GalaxyMap.station_label(NpcStation.Kind.OWN, "") == "Your outpost",
			GalaxyMap.station_label(NpcStation.Kind.OWN, ""))
	var made := _found(m, sys, "Far Reach")
	var id := made["id"] as String
	var st := m.outposts.body(id)
	_check("founded", st != null, str(made))
	if st == null:
		return
	_idle_refinery(st)
	st.storage[Economy.TITANIUM] = 1200.0
	st.storage[Economy.STEEL] = 340.0
	st.storage[Economy.PARTS] = 80.0
	st.storage[Economy.CRYSTAL] = 30.0
	st.storage[Economy.SUPPLIES] = 5.0

	# The galaxy map: mark, card, buttons.
	var map := m.galaxy_map
	map.open(sys)
	await _frames(3)
	var lines := "\n".join(map.system_lines(sys))
	_check("card names the outpost", lines.contains("Your outpost Far Reach"), lines)
	_check("card shows the four largest stocks", lines.contains("Storage: 1 200 Titanium, 340 Steel, 80 Parts, 30 Crystal\n"), lines)
	_check("card says what the factories lack", lines.contains("Factories lack: Iron ore"), lines)
	var marks := map.outpost_marks()
	_check("one mark, in its system, with its name", marks.size() == 1 and (marks[0]["sys"] as int) == sys and (marks[0]["name"] as String) == "Far Reach"
			and (marks[0]["label"] as Rect2).has_area(), str(marks))
	_check("fly there is offered", not map._btn_fly.disabled)
	map._on_fly()
	await _frames(2)
	var intent := Autopilots.of(m).current("local")
	_check("fly there orders the travel to the outpost by its id", intent != null and intent.name == "travel"
			and (intent.args.get("station", "") as String) == id and (intent.args.get("system", -1) as int) == sys, str(intent.args if intent != null else {}))
	Helm.of(m).stop()
	m.state.route_target = sys
	m.nav.clear()
	var goal := Helm.of(m).goal()
	_check("a set route leads to the outpost", ((goal.get("args", {}) as Dictionary).get("station", "") as String) == id, str(goal))
	m.state.route_target = -1

	# The line on arrival, and no errors from the home's traffic while the home is out of the tree.
	var line := Hud.outpost_line("Far Reach", st)
	_check("arrival line", line == "Your outpost Far Reach: 1 200 titanium, refinery waits for iron ore", line)
	m.events.notify.connect(func(text: String, _level: int, _key: String) -> void: _notes.append(text))
	var errors := TreeErrors.new()
	OS.add_logger(errors)
	await _jump(m, sys)
	await _frames(20)
	OS.remove_logger(errors)
	_check("no !is_inside_tree errors by the jump", errors.n == 0, "%d, first: %s" % [errors.n, errors.first])
	_check("said on arrival, once", _notes.count(line) == 1, str(_notes))
	_check("in the tree there", m.outposts.here() == st)

	# Seen in space: scan (radar, list, pick), marker, readout, observer.
	m.player.global_position = st.com_world() + Vector3(0.0, 40.0, st.dock_range(m.player) * 4.0)
	m.player.linear_velocity = Vector3.ZERO
	m.player.reset_physics_interpolation()
	await _frames(5)
	var items := _scan_items(m)
	var it := _item(items, id)
	_check("on the scan under its id", (it.get("name", "") as String) == "Far Reach"
			and (it.get("sub", "") as String) == "Your outpost" and (it.get("stance", -1) as int) == MapMath.Stance.OWN
			and (it.get("kind", -1) as int) == MapMath.K_STATION, str(it))
	_check("not taken for the home station", _item(items, "home").is_empty())
	var picks := TargetPick.candidates(m).filter(func(c: Dictionary) -> bool: return (c.get("key", "") as String) == id)
	_check("the middle button can pick it", picks.size() == 1 and (picks[0]["name"] as String) == "Far Reach", str(picks))
	var mk := _marker(m)
	_check("its marker shows from afar", mk != null and mk._wanted() and mk.label_text().begins_with("Far Reach  "),
			"" if mk == null else mk.label_text())
	_check("no readout far away", m.station_panel.shown_station() == null)
	var obs := Observer.of(m).observe("local")
	var rows := ((obs["nav"] as Dictionary)["stations"] as Array).filter(
			func(r: Dictionary) -> bool: return (r.get("sid", "") as String) == id)
	_check("observer lists it as his own place", rows.size() == 1 and (rows[0]["kind"] as String) == "outpost" and (rows[0]["name"] as String) == "Far Reach"
			and ((rows[0]["storage"] as Dictionary).get(Economy.TITANIUM, 0) as int) == 1200 and (rows[0]["dock_m"] as float) > 0.0
			and (rows[0]["dist"] as float) > 0.0, str(rows))
	_check("observer: no home station there", ((obs["nav"] as Dictionary)["stations"] as Array).all(
			func(r: Dictionary) -> bool: return (r.get("sid", "") as String) != "home"))
	var contacts := (obs["contacts"] as Array).filter(func(r: Dictionary) -> bool: return (r.get("name", "") as String) == "Far Reach")
	_check("observer: the contact has its name", contacts.size() == 1, str(obs["contacts"]))
	var sysrow: Dictionary = {}
	for r: Dictionary in Observer.of(m).map("local")["systems"] as Array:
		if (r["id"] as int) == sys:
			sysrow = r
	var own := sysrow.get("outposts", []) as Array
	_check("observer map lists the outpost", own.size() == 1 and (own[0]["sid"] as String) == id and (own[0]["name"] as String) == "Far Reach"
			and ((own[0]["storage"] as Dictionary).get(Economy.STEEL, 0) as int) == 340, str(sysrow))

	await _dock_at(m, st)
	_check("docked", m.docked_at == id, m.docked_at)
	_check("the readout is the outpost's when near", m.station_panel.shown_station() == st and m.station_panel.visible)
	_check("readout title", m.station_panel.title_of(st) == "Far Reach", m.station_panel.title_of(st))
	_check("marker gives way to the dock prompts", mk != null and not mk._wanted())

	# A friendly ship calls, one at a time, and nobody shoots.
	m.traffic.use_worker = false
	if info.faction != "":
		m.state.add_rep(info.faction, -10000)
		m.traffic.visit_outpost_now()
		await _frames(10)
		_check("no visit from a hostile owner", _visitors(m, st).is_empty())
		m.state.add_rep(info.faction, 10000)
	m.traffic.visit_outpost_now()
	await _frames(10)
	var ships := _visitors(m, st)
	_check("a ship calls at the outpost", ships.size() == 1, str(ships.size()))
	m.traffic.visit_outpost_now()
	await _frames(10)
	_check("at most one at a time", _visitors(m, st).size() == 1)
	if ships.size() == 1:
		var s := ships[0]
		var p := s.get_node("NpcPilot") as NpcPilot
		_check("its line names the outpost", p.activity_text() == "docking at Far Reach", p.activity_text())
		_check("no enemy of the outpost", not Teams.hostile(s.team, st.team) and not Teams.hostile(st.team, s.team))
		var st_hp := st.grid.count
		for i in 3600:
			await physics_frame
			if not is_instance_valid(s) or p.phase == NpcPilot.Phase.WAIT:
				break
		_check("it arrives at the dock", is_instance_valid(s) and p.phase == NpcPilot.Phase.WAIT
				and s.com_world().distance_to(st.com_world()) <= st.dock_range(s) + 18.0, "" if not is_instance_valid(s) else p.activity_text())
		_check("neither was shot", is_instance_valid(s) and s.hull_fraction() >= 1.0 and st.grid.count == st_hp)
		_check("the visit is said", _notes.any(func(t: String) -> bool: return t.contains("Far Reach") and t.contains("docked")), str(_notes))
	MpBoot.free_main(m)
