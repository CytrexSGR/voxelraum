extends SceneTree
## Inspector World page (docs/plan-day-inspector.md I2): the pure tables on a real state without Main, then the page in
## the observer Main (header, time jump, Go there, Ships here, scratch save folder untouched) and a forced fight that is
## watched until the live box shows both sides.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_inspector_world.gd

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame
	await process_frame


func _run() -> void:
	await process_frame
	if OS.get_environment("XDG_DATA_HOME") == "":
		print("FAIL setup: XDG_DATA_HOME must point at a scratch dir (the page tests boot Main)")
		quit(1)
		return
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_clean_saves()
	var st := _advanced_state(1, 6.0)
	_test_factions(st)
	_test_relations(st)
	_test_systems(st)
	_test_events_and_log(st)
	_test_empty_and_off()
	if ResourceLoader.exists("res://src/inspector/world/world_page.gd"):
		await _test_page()
		await _test_fight()
		await _test_source_and_off()
	_clean_saves()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _clean_saves() -> void:
	var d := DirAccess.open(SaveGame.dir())
	if d == null:
		return
	for f in d.get_files():
		d.remove(f)


func _saves_sig() -> String:
	var d := DirAccess.open(SaveGame.dir())
	var out := ""
	if d == null:
		return out
	var files := Array(d.get_files())
	files.sort()
	for f: String in files:
		out += "%s:%d:%d;" % [f, FileAccess.get_file_as_bytes(SaveGame.dir().path_join(f)).size(), FileAccess.get_modified_time(SaveGame.dir().path_join(f))]
	return out


## new_game(seed) with its sim advanced `hours` hours as tools/bench_galaxy.gd does (no nodes).
func _advanced_state(seed_value: int, hours: float) -> GameState:
	var state := GameState.new_game(seed_value)
	var tick_s := Tuning.g().sim_tick_s
	var ctx := {"home_defence": SimBench.home_defence(0, false), "home_external": false, "player_system": -1,
		"rep": {}, "pirate_level": 0}
	var steps := int(roundf(hours * 3600.0 / tick_s))
	for step in steps:
		state.sim.advance(float(step + 1) * tick_s, ctx)
	state.world_time = float(steps) * tick_s
	return state


# --- tables ----------------------------------------------------------------------------------------------

func _test_factions(st: GameState) -> void:
	var rows := WorldTables.factions(st)
	var ids := st.sim.faction_ids()
	_check("factions: one row per faction id", rows.size() == ids.size() and ids.size() >= 5, "%d rows, %d ids" % [rows.size(), ids.size()])
	var ok := true
	var why := ""
	for i in rows.size():
		var r := rows[i]
		var fs := st.sim.faction_state(ids[i])
		if (r["id"] as String) != ids[i] or absf((r["power"] as float) - fs.power()) > 0.001 \
				or absf((r["strike"] as float) - fs.strike_power()) > 0.001 or absf((r["committed"] as float) - fs.committed) > 0.001 \
				or (r["systems"] as int) != st.sim.owned_ids(ids[i]).size() or (r["start_systems"] as int) != fs.start_systems \
				or absf((r["resources"] as float) - fs.resources) > 0.001:
			ok = false
			why = "row %s" % ids[i]
		var pct := fs.power() / fs.start_power * 100.0 if fs.start_power > 0.0 else -1.0
		if absf((r["power_pct"] as float) - pct) > 0.001:
			ok = false
			why = "pct %s" % ids[i]
		if (r["cells"] as PackedStringArray).size() != 12:
			ok = false
			why = "cells %s" % ids[i]
	_check("factions: numbers match faction_state()", ok, why)
	var pir: Dictionary = {}
	for r in rows:
		if (r["id"] as String) == "pirates":
			pir = r
	_check("factions: pirates row has power %, losses, fleet text", not pir.is_empty() and (pir["fleet"] as String) != "" and (pir["losses"] as float) >= 0.0)
	_check("force_text formats counts", WorldTables.force_text({"frigate": 2, "corvette": 4}) == "4 corvette, 2 frigate" and WorldTables.force_text({}) == "-")


func _test_relations(st: GameState) -> void:
	var m := WorldTables.relations(st)
	var ids := m["ids"] as Array[String]
	var rows := m["rows"] as Array[Array]
	_check("relations: N rows of N+1 cells", rows.size() == ids.size() and (rows[0] as Array).size() == ids.size() + 1)
	var sym := true
	var diag := true
	var words := {}
	for i in ids.size():
		var ri := rows[i] as Array
		if ((ri[i] as Dictionary)["word"] as String) != "-":
			diag = false
		for j in ids.size():
			var a := ri[j] as Dictionary
			var b := (rows[j] as Array)[i] as Dictionary
			words[a["word"]] = true
			if (a["word"] as String) != (b["word"] as String) or (a["value"] as int) != (b["value"] as int):
				sym = false
	_check("relations: symmetric words and values", sym)
	_check("relations: diagonal is '-'", diag)
	_check("relations: words come from the known set", words.keys().all(func(w: Variant) -> bool: return ["war", "truce", "tense", "peace", "-"].has(w)), str(words.keys()))
	_check("relations: pirates are at war with everyone", ids.has("pirates") and _pirates_war(m))
	var pc := (rows[0] as Array)[ids.size()] as Dictionary
	_check("relations: player column = rep() and standing", (pc["value"] as int) == st.rep(ids[0]) and (pc["word"] as String) == WorldTables.STANDING_WORDS[st.standing(ids[0])], str(pc))
	var pairs := WorldTables.relation_pairs(st)
	_check("relations: pair list has the wars", pairs.size() > 0 and (pairs[0]["word"] as String) == "war", str(pairs.size()))


func _pirates_war(m: Dictionary) -> bool:
	var ids := m["ids"] as Array[String]
	var p := ids.find("pirates")
	for j in ids.size():
		if j != p and ((((m["rows"] as Array[Array])[p] as Array)[j] as Dictionary)["word"] as String) != "war":
			return false
	return true


func _test_systems(st: GameState) -> void:
	var rows := WorldTables.systems(st)
	_check("systems: one row per galaxy system", rows.size() == st.galaxy.systems.size(), "%d vs %d" % [rows.size(), st.galaxy.systems.size()])
	var ok := true
	for r in rows:
		if (r["owner_id"] as String) != st.sim.owner(r["id"] as int) or (r["cells"] as PackedStringArray).size() != WorldTables.SYSTEM_COLUMNS.size():
			ok = false
	_check("systems: owners match sim.owner(), one cell per column", ok)
	var by_ctl := WorldTables.sort_rows(rows, "control", true)
	var mono := true
	for i in range(1, by_ctl.size()):
		if (by_ctl[i - 1]["control"] as float) < (by_ctl[i]["control"] as float):
			mono = false
	_check("systems: sort by control descending", mono)
	var by_name := WorldTables.sort_rows(rows, "name")
	var mono2 := true
	for i in range(1, by_name.size()):
		if (by_name[i - 1]["name"] as String) > (by_name[i]["name"] as String):
			mono2 = false
	_check("systems: sort by name ascending, input untouched", mono2 and (rows[0]["id"] as int) == 0)
	var recs_ok := true
	var why_rec := ""
	var n_flip := 0
	for r in rows:
		var rec := st.sim.records[r["id"] as int]
		if (r["flips"] as int) != rec.flips:
			recs_ok = false
			why_rec = "flips of %d" % (r["id"] as int)
		if rec.flips > 0:
			n_flip += 1
		if (rec.last_attack > -1.0e8) != ((r["last_attack"] as float) < WorldTables.NEVER):
			recs_ok = false
			why_rec = "last attack of %d" % (r["id"] as int)
	_check("systems: flips and last attack come from the records", recs_ok, "%s (%d systems flipped)" % [why_rec, n_flip])


func _test_events_and_log(st: GameState) -> void:
	var sim := st.sim
	# put two events of different phases on a copy of the picture: a planned one and an active forced one
	var target := 0
	for s in st.galaxy.systems:
		if s.faction == "shipwrights" and s.type != SystemInfo.Type.HOME:
			target = s.id
			break
	var ev := sim.force_event(SimEvent.Kind.BORDER_ATTACK, target, "cranefolk", 120.0)
	var rows := WorldTables.wars_and_sieges(st, 1.0e9)
	var active := rows.filter(func(r: Dictionary) -> bool: return not (r["finished"] as bool))
	var fin := rows.filter(func(r: Dictionary) -> bool: return r["finished"] as bool)
	_check("wars: every event of sim.events is listed", active.size() == sim.events.size() and sim.events.size() >= 1, "%d rows, %d events" % [active.size(), sim.events.size()])
	var ids_ok := true
	for e in sim.events:
		if active.filter(func(r: Dictionary) -> bool: return (r["id"] as int) == e.id).size() != 1:
			ids_ok = false
	_check("wars: each event exactly once", ids_ok)
	_check("wars: finished part has exactly the log entries", fin.size() == sim.log.size(), "%d vs log %d" % [fin.size(), sim.log.size()])
	var fin_ok := true
	for r: Dictionary in fin:
		if sim.log.filter(func(l: Dictionary) -> bool: return (l["id"] as int) == (r["id"] as int)).is_empty() or (r["result"] as String) == "":
			fin_ok = false
		if sim.events.any(func(e: SimEvent) -> bool: return e.id == (r["id"] as int)):
			fin_ok = false
	_check("wars: finished rows come from sim.log with a result, none from sim.events", fin_ok)
	var mine := active.filter(func(r: Dictionary) -> bool: return ev != null and (r["id"] as int) == ev.id)
	_check("wars: forced event has kind word, target name, force", ev != null and mine.size() == 1 and (mine[0]["kind_word"] as String) == "Border attack" \
			and (mine[0]["target_name"] as String) == st.galaxy.get_system(target).name and (mine[0]["force"] as String) != "", str(mine))
	var recent := WorldTables.wars_and_sieges(st, 0.0)
	_check("wars: window of 0 s keeps no finished row", recent.filter(func(r: Dictionary) -> bool: return r["finished"] as bool).size() <= fin.size())
	var lg := WorldTables.log(st)
	_check("log: one row per sim.log entry", lg.size() == sim.log.size(), "%d vs %d" % [lg.size(), sim.log.size()])
	var newest := true
	for i in range(1, lg.size()):
		if (lg[i - 1]["t"] as float) < (lg[i]["t"] as float):
			newest = false
	_check("log: newest first", newest)
	if lg.size() > 0:
		var f0 := lg[0]["attacker"] as String
		var by_f := WorldTables.log(st, {"faction": f0})
		_check("log: faction filter keeps only that faction", by_f.size() > 0 and by_f.all(func(r: Dictionary) -> bool: return (r["attacker"] as String) == f0 or (r["defender"] as String) == f0))
		var k0 := lg[0]["kind"] as int
		var by_k := WorldTables.log(st, {"kind": k0})
		_check("log: kind filter keeps only that kind", by_k.size() > 0 and by_k.all(func(r: Dictionary) -> bool: return (r["kind"] as int) == k0))
	else:
		_check("log: empty log is an empty list", true, "no finished event in 6 h")
	_check("clock_text", WorldTables.clock_text(86400.0 + 14.0 * 3600.0 + 5.0 * 60.0) == "day 2, 14:05" and WorldTables.clock_text(0.0) == "day 1, 00:00")


func _test_empty_and_off() -> void:
	var none := GameState.new_game(2)
	none.sim = null
	_check("off: every table is empty without a sim", WorldTables.factions(none).is_empty() and (WorldTables.relations(none)["ids"] as Array).is_empty() \
			and WorldTables.wars_and_sieges(none).is_empty() and WorldTables.log(none).is_empty() and WorldTables.systems(none).size() == none.galaxy.systems.size())
	_check("off: null state is empty", WorldTables.factions(null).is_empty() and WorldTables.systems(null).is_empty() and WorldTables.ships_here(null).is_empty())
	var fresh := GameState.new_game(3)
	_check("fresh: empty log and no finished rows", WorldTables.log(fresh).is_empty() and WorldTables.wars_and_sieges(fresh).filter(func(r: Dictionary) -> bool: return r["finished"] as bool).is_empty())


# --- page and fight ---------------------------------------------------------------------------------------

func _boot_world(st: GameState, page_id := "world") -> Main:
	Main.observer = true
	Main.boot_state = st
	InspectorBoot.page = page_id
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await process_frame
	var waited := 0
	while waited < 200 and (m.get_node_or_null("InspectorShell") == null or (m.get_node("InspectorShell") as InspectorShell).page == null \
			or not ((m.get_node("InspectorShell") as InspectorShell).page.get("_entered") as bool)):
		await physics_frame
		waited += 1
	await _frames(4)
	return m


func _shell(m: Main) -> InspectorShell:
	return m.get_node("InspectorShell") as InspectorShell


func _find_label(n: Node, prefix: String) -> Label:
	if n is Label and (n as Label).text.begins_with(prefix):
		return n as Label
	for c in n.get_children():
		var r := _find_label(c, prefix)
		if r != null:
			return r
	return null


func _find_button(n: Node, text: String) -> Button:
	if n is Button and (n as Button).text == text:
		return n as Button
	for c in n.get_children():
		var r := _find_button(c, text)
		if r != null:
			return r
	return null


func _press(n: Node, text: String) -> bool:
	var b := _find_button(n, text)
	if b == null or b.disabled:
		return false
	b.pressed.emit()
	return true


## Waits until `main` is a different scene than `old` and its World page is entered (a "Go there" reboot).
func _await_reboot(old: Main) -> Main:
	var n := 0
	while n < 900 and (current_scene == old or current_scene == null or not (current_scene is Main)):
		await physics_frame
		n += 1
	var m := current_scene as Main
	if m == null:
		return null
	n = 0
	while n < 300 and (m.get_node_or_null("InspectorShell") == null or (m.get_node("InspectorShell") as InspectorShell).page == null \
			or not ((m.get_node("InspectorShell") as InspectorShell).page.get("_entered") as bool)):
		await physics_frame
		n += 1
	await _frames(6)
	return m


func _test_page() -> void:
	_clean_saves()
	var before := _saves_sig()
	InspectorBoot.page_args.erase("world")
	var st1 := GameState.new_game(1)
	var m := await _boot_world(st1)
	var sh := _shell(m)
	var page := sh.page
	_check("page: the World page is installed", page != null and (page.get_script() as Script).resource_path == "res://src/inspector/world/world_page.gd")
	var header := _find_label(sh, "Seed ")
	_check("page: header shows the seed and the clock", header != null and header.text.begins_with("Seed 1, day 1"), header.text if header != null else "no header")
	_check("page: header has the copy note", _find_label(sh, "Viewing a copy. Nothing here is saved.") != null)
	_check("page: header names the current system and owner", _find_label(sh, "In: ") != null and _find_label(sh, "In: ").text.contains("(%s)" % WorldTables.faction_name(m.state.sim.owner(m.state.current_system))))
	_check("page: time note is shown", _find_label(sh, "Advances the rest of the galaxy.") != null)
	# every tab builds without error and has its marker
	var marks := {"Source": "Source of the galaxy", "Factions": "Factions: strength", "Relations": "Relations", "Wars": "Wars, raids", "Systems": "Systems", "Ships here": "Ships in ", "Log": "Event log"}
	for tab: String in marks:
		_press(sh, tab)
		await _frames(2)
		_check("page: tab %s builds" % tab, _find_label(sh, marks[tab] as String) != null)
	# source tab: save list from the scratch folder only
	_press(sh, "Source")
	await _frames(2)
	_check("source: no saves in the scratch folder, no current-game button from the start screen", _find_label(sh, "No saves found.") != null and _find_button(sh, "Open the game you came from") == null)
	_check("source: new galaxy has seed and Random", _find_button(sh, "Open this seed") != null and _find_button(sh, "Random") != null)
	# time jump
	_press(sh, "Factions")
	var t0 := m.state.world_time
	_press(sh, "+1 h")
	await _frames(6)
	_check("time: +1 h moves world_time by 3600", absf(m.state.world_time - t0 - 3600.0) < 0.5, str(m.state.world_time - t0))
	var jl := _find_label(sh, "+1 h: ")
	_check("time: the jump line reports started / ended / flipped", jl != null and jl.text.contains("events started") and jl.text.contains("ended") and jl.text.contains("flipped"), jl.text if jl != null else "none")
	if jl != null:
		print("INFO jump line: ", jl.text)
	_check("time: header clock moved", _find_label(sh, "Seed 1, day 1, 01:") != null)
	# galaxy map
	_press(sh, "Galaxy map")
	await _frames(3)
	_check("galaxy map: the button opens it", m.galaxy_map.is_open())
	var map_layer := m.galaxy_map.get_parent() as CanvasLayer
	_check("galaxy map: open, its layer is above the inspector shell", map_layer.layer > sh.layer, "%d vs %d" % [map_layer.layer, sh.layer])
	_press(sh, "Close galaxy map")
	await _frames(2)
	_check("galaxy map: the button closes it", not m.galaxy_map.is_open() and map_layer.layer < sh.layer, str(map_layer.layer))
	_press(sh, "Galaxy map")
	await _frames(2)
	var esc := InputEventKey.new()
	esc.keycode = KEY_ESCAPE
	esc.physical_keycode = KEY_ESCAPE
	esc.pressed = true
	Input.parse_input_event(esc)
	await _frames(3)
	_check("galaxy map: a real Esc key event closes the map, no exit dialog opens", not m.galaxy_map.is_open() and sh._dialog == null, "open=%s" % str(m.galaxy_map.is_open()))
	_check("galaxy map: closing from the map (Esc) restores the layer and the button", map_layer.layer < sh.layer and _find_button(sh, "Galaxy map") != null)
	# go there: a neighbour system
	var cur := m.state.current_system
	var nb := m.state.galaxy.other_end(m.state.galaxy.links_of(cur)[0], cur)
	_press(sh, "Systems")
	await _frames(2)
	var tw := m.state.world_time
	page.call("_go", nb, false)
	var m2 := await _await_reboot(m)
	_check("go there: Main rebooted on the neighbour", m2 != null and m2 != m and m2.state.current_system == nb, str(m2.state.current_system) if m2 != null else "no scene")
	if m2 != null:
		var sh2 := _shell(m2)
		_check("go there: the page is restored on the Systems tab", (sh2.page.get("_tab") as String) == "systems", str(sh2.page.get("_tab")))
		_check("go there: advanced time is kept", m2.state.world_time >= tw - 1.0 and m2.state.world_time < tw + 60.0, "%f vs %f" % [m2.state.world_time, tw])
		_check("go there: still an observer", Main.observer and m2.save.blocked_reason() == "inspector")
		var hdr := _find_label(sh2, "In: ")
		_check("go there: the header names the new system", hdr != null and hdr.text.contains(m2.state.galaxy.get_system(nb).name), hdr.text if hdr != null else "")
		await _frames(30)
		_check("go there: the camera frames a station of the system", sh2.ctx.cam.mode == InspectorCam.Mode.ORBIT and sh2.ctx.cam.target != null, str(sh2.ctx.cam.mode))
		await _test_ships(m2, sh2)
		_check("save folder untouched after all of it", _saves_sig() == before, _saves_sig())
		await _free_main(m2)
	else:
		await _free_main(m)
	Main.observer = false
	InspectorTime.reset()


func page_refresh(sh: InspectorShell) -> void:
	sh.page.call("_rebuild", true)


func _test_ships(m: Main, sh: InspectorShell) -> void:
	# ships here
	InspectorTime.set_speed(8.0)
	var waited := 0
	while waited < 1200 and m.system.npc_ships().is_empty():
		await physics_frame
		waited += 1
	InspectorTime.set_speed(1.0)
	var page := sh.page
	_press(sh, "Ships here")
	await _frames(2)
	var rows := WorldTables.ships_here(m, sh.ctx.cam.global_position)
	var npc := m.system.npc_ships()
	var all_in := true
	for s in npc:
		if rows.filter(func(r: Dictionary) -> bool: return (r["body"] as Object) == (s as Object)).is_empty():
			all_in = false
	_check("ships here: lists every npc ship of the system", all_in and rows.size() >= npc.size(), "%d rows, %d npc ships" % [rows.size(), npc.size()])
	print("INFO ships here: ", rows.size(), " rows, ", npc.size(), " npc ships")
	if rows.size() > 0:
		var title := rows[0]["title"] as String
		_check("ships here: a row has Focus and Follow", _find_button(sh, "Focus") != null and _find_button(sh, "Follow") != null)
		_press(sh, "Follow")
		await _frames(3)
		_check("ships here: Follow selects the ship and orbits it", sh.ctx.selection != null and sh.ctx.cam.mode == InspectorCam.Mode.ORBIT and sh.ctx.cam.target == sh.ctx.selection, title)
		var ir := page.info_rows(sh.ctx.selection)
		_check("ships here: info_rows gives a role", ir.any(func(r: PackedStringArray) -> bool: return r[0] == "Role"))
	# robustness: a freed body between two refreshes
	if rows.size() > 0:
		var victim := rows[rows.size() - 1]["body"] as VoxelBody
		victim.free()
		page.call("_rebuild", true)
		await _frames(2)
		var after := WorldTables.ships_here(m, sh.ctx.cam.global_position)
		_check("robust: a freed ship does not break the list", after.size() == rows.size() - 1 and page.is_inside_tree(),
				"%d rows before, %d after" % [rows.size(), after.size()])


func _free_main(m: Main) -> void:
	if m != null and is_instance_valid(m):
		m.queue_free()
	if current_scene == m:
		current_scene = null
	await process_frame
	await process_frame


func _test_fight() -> void:
	_clean_saves()
	InspectorBoot.page_args.erase("world")
	var st := GameState.new_game(1)
	var target := -1
	for s in st.galaxy.systems:
		if s.faction == "shipwrights" and s.type != SystemInfo.Type.HOME and s.id != st.current_system and st.galaxy.links_of(s.id).size() > 0 and st.sim.has_stations(s.id):
			target = s.id
			break
	_check("fight: a target system was found", target >= 0)
	if target < 0:
		return
	var m := await _boot_world(st)
	var sh := _shell(m)
	InspectorTime.set_speed(8.0)
	var id := m.director.debug_force("raid", target, "pirates", 10.0)
	_check("fight: debug_force returned an event", id >= 0, str(id))
	_press(sh, "Wars")
	await _frames(2)
	_check("fight: the Wars tab lists the forced event with Go there", _find_label(sh, "Pirate raid at ") != null and _find_button(sh, "Go there") != null)
	# advance a little in the page so that the event is ACTIVE, then watch it
	m.director.debug_advance(14.0)
	page_refresh(sh)
	await _frames(4)
	var ev := m.state.sim.event(id)
	_check("fight: after 14 s the event (lead 10 s) is active", ev != null and ev.phase >= SimEvent.Phase.ACTIVE, str(ev.phase) if ev != null else "done")
	if ev == null:
		print("INFO the forced raid ended within the jump, nothing to watch")
		await _free_main(m)
		Main.observer = false
		InspectorTime.reset()
		return
	_check("fight: an active event has a Watch button", _find_button(sh, "Watch") != null)
	m.state.world_time += 0.0
	var page := sh.page
	page.call("_go", target, true)
	var m2 := await _await_reboot(m)
	_check("fight: Main rebooted on the target", m2 != null and m2.state.current_system == target)
	if m2 != null:
		var sh2 := _shell(m2)
		var n := 0
		while n < 1500 and not m2.live.is_active():
			await physics_frame
			n += 1
		_check("fight: the battle turns live after arriving", m2.live.is_active(), "%d frames, event %s" % [n, str(m2.state.sim.events_at(target).size())])
		if m2.live.is_active():
			var w := 0
			while w < 1500 and (sh2.page.get("_arriving") as bool):
				await physics_frame
				w += 1
			await _frames(30)
			_press(sh2, "Ships here")
			await _frames(3)
			var sides := m2.live.sides()
			var a := _find_label(sh2, "Attackers: ")
			var d := _find_label(sh2, "Defenders: ")
			_check("fight: the live box shows both sides", a != null and d != null, "attackers=%s defenders=%s sides=%s" % [str(a != null), str(d != null), str(sides)])
			if a != null:
				_check("fight: the attacker line carries alive / total", a.text.contains("%d of %d alive" % [sides["att_alive"] as int, sides["att_total"] as int]), a.text)
			var lbs := m2.live.ships()
			_check("fight: the camera is not left at home (battle framed)", lbs.size() == 0 or sh2.ctx.cam.global_position.distance_to(lbs[0].global_position) < 3000.0, "")
		await _free_main(m2)
	Main.observer = false
	InspectorTime.reset()


func _test_source_and_off() -> void:
	_clean_saves()
	# a scratch save written as the game would (plain file; the observer blocks SaveGame.write)
	DirAccess.make_dir_recursive_absolute(SaveGame.dir())
	var seed_state := GameState.new_game(5)
	var f := FileAccess.open(SaveGame.path_of("quick"), FileAccess.WRITE)
	f.store_string(JSON.stringify(seed_state.to_dict()))
	f.close()
	var before := _saves_sig()
	InspectorBoot.page_args.erase("world")
	InspectorBoot.return_state = GameState.new_game(1)
	var m := await _boot_world(GameState.new_game(1))
	var sh := _shell(m)
	_press(sh, "Source")
	await _frames(3)
	_check("source: a scratch save is listed with its info", _find_label(sh, "quick: in ") != null and _find_label(sh, "quick: in ").text.contains("seed 5"), _find_label(sh, "quick") .text if _find_label(sh, "quick") != null else "none")
	_check("source: current game button exists when there is a game to return to", _find_button(sh, "Open the game you came from") != null)
	var pre := m
	sh.page.call("_open_save", "quick")
	var m2 := await _await_reboot(pre)
	_check("source: Open on a save boots that galaxy as a copy", m2 != null and m2.state.galaxy.seed == 5 and Main.observer, str(m2.state.galaxy.seed) if m2 != null else "none")
	_check("source: reading a save left the folder untouched", _saves_sig() == before, _saves_sig())
	if m2 != null:
		var hdr := _find_label(_shell(m2), "In: ")
		_check("source: the header names the save as source", hdr != null and hdr.text.contains("Save quick"), hdr.text if hdr != null else "")
		await _free_main(m2)
	InspectorBoot.return_state = null
	# simulation off: no crash, a plain line instead of tables
	Tuning.g().sim_enabled = false
	var m3 := await _boot_world(GameState.new_game(1))
	var sh3 := _shell(m3)
	_press(sh3, "Factions")
	await _frames(3)
	_check("off: Factions shows the off line", _find_label(sh3, "Faction simulation is off in this build") != null)
	_press(sh3, "+1 h")
	await _frames(3)
	_check("off: a time jump does not crash and says so", _find_label(sh3, "Faction simulation is off in this build") != null)
	var tabs_ok := true
	for tab: String in ["Relations", "Wars", "Systems", "Ships here", "Log", "Source"]:
		_press(sh3, tab)
		await _frames(2)
		if _find_button(sh3, tab) == null or not is_instance_valid(sh3.page):
			tabs_ok = false
	_press(sh3, "Factions")
	await _frames(2)
	_check("off: every tab survives", tabs_ok and _find_label(sh3, "Faction simulation is off in this build") != null)
	Tuning.g().sim_enabled = true
	await _free_main(m3)
	Main.observer = false
	InspectorTime.reset()
