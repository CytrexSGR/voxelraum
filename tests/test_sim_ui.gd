extends SceneTree
## F5: faction simulation UI (docs/plan-faction-sim.md, "Player-facing (F5)"): map overlay helpers and panel lines,
## Fronts toggle, notification rules and `map:<id>`, HUD banner and side tags, Situation tab, mission log lines,
## English only.
## Run: tools/slot_godot.sh --headless --path . --script tests/test_sim_ui.gd

const GERMAN_WORDS: Array[String] = ["Angriff", "Schlacht", "Kampf", "Verteidig", "Belagerung", "Hilfe", "Fraktion",
	"Lieferung", "Begleit", "Waffenstillstand", "Krieg", "Frieden", "Zustand", "Besitzer"]

var _failed := 0
var _texts: Array[String] = []


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	InputSetup.install()
	_test_front_style()
	_test_events_and_labels()
	_test_banner_and_tags()
	_test_mission_log()
	_test_situation_tab()
	_test_notice_rules()
	await _test_map_scene()
	_test_english()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- fixtures ---------------------------------------------------------------------------------

func _fresh() -> GameState:
	var s := GameState.new_game(1)
	s.world_time = 1000.0
	return s


## A link between two different builder factions' systems (any seed 1 front candidate).
func _builder_link(g: Galaxy) -> Dictionary:
	for l in g.links:
		var a := g.get_system(l["a"] as int).faction
		var b := g.get_system(l["b"] as int).faction
		if a != "" and b != "" and a != b and a != "pirates" and b != "pirates" and a != "lumen" and b != "lumen":
			return l
	return {}


func _event(st: GameState, kind: int, attacker: String, defender: String, from_sys: int, target: int, phase: int, t_start: float) -> SimEvent:
	var e := SimEvent.new()
	st.sim.event_seq += 1
	e.id = st.sim.event_seq
	e.kind = kind
	e.attacker = attacker
	e.defender = defender
	e.from_system = from_sys
	e.target = target
	e.phase = phase
	e.t_start = t_start
	st.sim.events.append(e)
	return e


func _say(s: String) -> String:
	_texts.append(s)
	return s


# --- pure helpers -----------------------------------------------------------------------------

func _test_front_style() -> void:
	var st := _fresh()
	var g := st.galaxy
	var l := _builder_link(g)
	_check("fixture: a lane between two builder factions exists on seed 1", not l.is_empty())
	if l.is_empty():
		return
	var a := g.get_system(l["a"] as int).faction
	var b := g.get_system(l["b"] as int).faction
	var key := FactionSim.pair_key(a, b)
	var rel := st.sim.relations[key] as Dictionary
	rel["state"] = FactionSim.Rel.WAR
	_check("war lane is a WAR front", GalaxyMap.front_style(l, st.sim) == GalaxyMap.FrontStyle.WAR)
	rel["state"] = FactionSim.Rel.TRUCE
	_check("truce lane is a TRUCE front", GalaxyMap.front_style(l, st.sim) == GalaxyMap.FrontStyle.TRUCE)
	rel["state"] = FactionSim.Rel.PEACE
	_check("peace lane between two builders is a BORDER from t=0", GalaxyMap.front_style(l, st.sim) == GalaxyMap.FrontStyle.BORDER)
	rel["state"] = FactionSim.Rel.WAR
	var same := {}
	var nest := {}
	for k in g.links:
		var fa := g.get_system(k["a"] as int).faction
		var fb := g.get_system(k["b"] as int).faction
		if same.is_empty() and fa == fb and fa != "":
			same = k
		if nest.is_empty() and (fa == "pirates") != (fb == "pirates") and fa != "" and fb != "":
			nest = k
	_check("a lane inside one owner is no front", same.is_empty() or GalaxyMap.front_style(same, st.sim) == GalaxyMap.FrontStyle.NONE)
	_check("a lane to a nest is no front (pirates are not a front)", nest.is_empty() or GalaxyMap.front_style(nest, st.sim) == GalaxyMap.FrontStyle.NONE)
	_check("no simulation: no front", GalaxyMap.front_style(l, null) == GalaxyMap.FrontStyle.NONE)
	# the style follows front_links of the simulation
	var ids := st.sim.front_links()
	_check("WAR styles equal FactionSim.front_links", ids.has(l["id"] as int))


func _test_events_and_labels() -> void:
	var st := _fresh()
	var g := st.galaxy
	var now := st.world_time
	var target := _far_system(st)
	var from_sys := g.other_end(g.links_of(target)[0], target)
	var ev := _event(st, SimEvent.Kind.BORDER_ATTACK, "cranefolk", "salvagers", from_sys, target, SimEvent.Phase.PLANNED, now + 130.0)
	var known := {target: true, from_sys: true}
	_check("a planned event has no arrow (secret)", GalaxyMap.event_arrow(ev, g, now, known).is_empty())
	ev.phase = SimEvent.Phase.WARNED
	var ar := GalaxyMap.event_arrow(ev, g, now, known)
	_check("a warned event has an arrow from staging to target", not ar.is_empty() and (ar["from_id"] as int) == from_sys and (ar["to_id"] as int) == target
		and (ar["tail"] as bool) and (ar["from"] as Vector2) == g.get_system(from_sys).pos and (ar["to"] as Vector2) == g.get_system(target).pos)
	_check("arrow colour is the attacker's", (ar["colour"] as Color) == GalaxyMap.faction_colour("cranefolk"))
	_check("warned label counts down", (ar["label"] as String) == _say("Attack in 2:10"), str(ar["label"]))
	_check("label with 1 s left", GalaxyMap.event_label(ev, now + 129.0) == "Attack in 0:01", GalaxyMap.event_label(ev, now + 129.0))
	_check("an unknown target gets no arrow", GalaxyMap.event_arrow(ev, g, now, {from_sys: true, 9999: true}).is_empty())
	var tail_hidden := GalaxyMap.event_arrow(ev, g, now, {target: true})
	_check("an unknown staging system hides the tail only", not tail_hidden.is_empty() and not (tail_hidden["tail"] as bool))
	ev.phase = SimEvent.Phase.ACTIVE
	_check("an active event says Battle", GalaxyMap.event_label(ev, now) == "Battle")
	ev.phase = SimEvent.Phase.LIVE
	_check("a live event arrow is a battle", (GalaxyMap.event_arrow(ev, g, now, known)["battle"] as bool))
	ev.phase = SimEvent.Phase.DONE
	_check("a finished event has no arrow", GalaxyMap.event_arrow(ev, g, now, known).is_empty())
	ev.phase = SimEvent.Phase.WARNED
	ev.t_start = now - 5.0
	_check("warned but past t_start reads Battle", GalaxyMap.event_label(ev, now) == "Battle")
	var siege := _event(st, SimEvent.Kind.HOME_SIEGE, "cranefolk", "player", from_sys, g.home_id, SimEvent.Phase.ACTIVE, now - 1.0)
	_check("a siege reads Siege", GalaxyMap.event_label(siege, now) == "Siege")
	siege.phase = SimEvent.Phase.WARNED
	siege.t_start = now + 60.0
	_check("siege countdown", GalaxyMap.event_label(siege, now) == "Siege in 1:00", GalaxyMap.event_label(siege, now))
	var labels := PackedStringArray()
	for k in range(SimEvent.KIND_NAME.size()):
		var e2 := SimEvent.new()
		e2.kind = k
		e2.phase = SimEvent.Phase.WARNED
		e2.t_start = now + 61.0
		labels.append(GalaxyMap.event_label(e2, now))
	_check("every kind has a label with a clock", labels.size() == 7 and "".join(labels).contains("in 1:01"), str(labels))
	for t in labels:
		_say(t)
	# control and relation rows
	var rec := st.sim.record(target)
	rec.control = 40.0
	_check("control label", GalaxyMap.control_label(rec) == "control 40 %", GalaxyMap.control_label(rec))
	_check("no record: empty control label", GalaxyMap.control_label(null) == "")
	var l := _builder_link(g)
	var a := g.get_system(l["a"] as int).faction
	var b := g.get_system(l["b"] as int).faction
	var r := st.sim.relations[FactionSim.pair_key(a, b)] as Dictionary
	r["state"] = FactionSim.Rel.WAR
	r["since"] = now - 42.0 * 60.0
	r["state"] = FactionSim.Rel.PEACE
	var peace_row := ""
	for row in GalaxyMap.relation_rows(st.sim, now):
		if (row["text"] as String).begins_with("Peace:") and (row["text"] as String).contains(GalaxyMap.faction_name(a)) \
				and (row["text"] as String).contains(GalaxyMap.faction_name(b)):
			peace_row = row["text"] as String
	_check("legend shows the peace pair that shares a lane (nothing has happened yet)", peace_row != "", peace_row)
	r["state"] = FactionSim.Rel.WAR
	var rows := GalaxyMap.relation_rows(st.sim, now)
	var war_row := ""
	for row in rows:
		if (row["text"] as String).begins_with("At war:"):
			war_row = row["text"] as String
	_check("legend war row names both sides and the duration", war_row.contains(GalaxyMap.faction_name(a)) and war_row.contains(GalaxyMap.faction_name(b))
		and war_row.ends_with("(0:42)"), war_row)
	r["state"] = FactionSim.Rel.TRUCE
	var truce_row := ""
	for row in GalaxyMap.relation_rows(st.sim, now):
		if (row["text"] as String).begins_with("Truce:"):
			truce_row = row["text"] as String
	_check("legend truce row", truce_row.contains(GalaxyMap.faction_name(a)), truce_row)
	_say(war_row)
	_say(truce_row)
	_check("clock and hours_minutes", GalaxyMap.clock(130.0) == "2:10" and GalaxyMap.clock(-4.0) == "0:00" and GalaxyMap.hours_minutes(3725.0) == "1:02")
	# garrison words
	var own := st.sim.owner(target)
	var fs := st.sim.faction_state(own)
	if fs != null:
		fs.garrison[target] = 0.5
		var weak := GalaxyMap.garrison_label(st.sim, target)
		fs.garrison[target] = 3.0
		var medium := GalaxyMap.garrison_label(st.sim, target)
		fs.garrison[target] = 9.0
		var strong := GalaxyMap.garrison_label(st.sim, target)
		_check("garrison words weak/medium/strong", weak == "weak" and medium == "medium" and strong == "strong", "%s %s %s" % [weak, medium, strong])
	# hops
	var h := GalaxyMap.hops_from(g, g.home_id, 2)
	var near2 := true
	for id: int in h:
		if (h[id] as int) > 2:
			near2 = false
	_check("hops_from stays within the limit and includes the start", near2 and (h[g.home_id] as int) == 0 and h.size() > 1)


## A visited-far system owned by a builder faction, at least 3 hops from home.
func _far_system(st: GameState) -> int:
	var h := GalaxyMap.hops_from(st.galaxy, st.current_system, 2)
	for s in st.galaxy.systems:
		if not h.has(s.id) and s.faction != "" and s.faction != "pirates" and s.faction != "lumen" and not st.galaxy.links_of(s.id).is_empty():
			return s.id
	return 0


func _test_banner_and_tags() -> void:
	var st := _fresh()
	var sides := {"attacker": "cranefolk", "defender": "salvagers", "att_alive": 5, "att_total": 6, "def_alive": 7, "def_total": 8, "reserve": 0}
	var neutral := Hud.battle_banner(sides, st)
	_check("banner text for a neutral defender", neutral == _say("Battle: Cranefolk attack - Salvagers defend  5 vs 7"), neutral)
	st.add_rep("salvagers", 30)
	var friendly := Hud.battle_banner(sides, st)
	_check("banner adds the help note for a FRIENDLY defender", friendly == _say("Battle: Cranefolk attack - Salvagers defend  5 vs 7  (they ask for your help)"), friendly)
	var home := Hud.battle_banner({"attacker": "cranefolk", "defender": "player", "att_alive": 3, "def_alive": 2}, st)
	_check("home siege banner", home == _say("Battle: Cranefolk attack - your station defends  3 vs 2"), home)
	var raid := Hud.battle_banner({"attacker": "pirates", "defender": "salvagers", "att_alive": 4, "def_alive": 4}, st)
	_check("pirate attacker", raid.begins_with("Battle: Pirates attack - Salvagers defend"), raid)
	var idle := LiveBattle.new()
	_check("idle sides give no banner", Hud.battle_banner(idle.sides(), st) == "")
	idle.free()
	var atk_h := Hud.side_tag("attacker", true, "cranefolk")
	var atk_n := Hud.side_tag("attacker", false, "cranefolk")
	var def_n := Hud.side_tag("defender", false, "salvagers")
	var def_h := Hud.side_tag("defender", true, "salvagers")
	_check("hostile attacker is red-orange with ATK", (atk_h["tag"] as String) == "ATK" and (atk_h["col"] as Color) == Hud.COL_ATTACKER)
	_check("non-hostile attacker wears the faction colour with ATK", (atk_n["tag"] as String) == "ATK" and (atk_n["col"] as Color) == GalaxyMap.faction_colour("cranefolk"))
	_check("friendly defender wears the faction colour with DEF", (def_n["tag"] as String) == "DEF" and (def_n["col"] as Color) == GalaxyMap.faction_colour("salvagers"))
	_check("hostile defender is red", (def_h["tag"] as String) == "DEF" and (def_h["col"] as Color) == Hud.COL_ENEMY)
	_check("outside a battle there is no tag", Hud.side_tag("", true, "cranefolk").is_empty())
	_check("station condition text", Hud.condition_text(0.62) == _say("Condition 62 %") and Hud.condition_text(1.4) == "Condition 100 %")
	# the team rows use Teams.hostile
	Teams.install(func(a: int, b: int) -> bool: return a == 2 and b == 3 or a == 3 and b == 2)
	var hud := Hud.new()
	hud._font = ThemeDB.fallback_font
	_check("banner sits below the target panel (panel ends at MARGIN + 154)", Hud.banner_baseline(true) - 22.0 >= Hud.MARGIN + 154.0 and Hud.banner_baseline(false) < Hud.banner_baseline(true))
	var long_label := "Salvagers outpost with a very long name 977 m  Condition 50 %"
	_check("marker labels widen to fit their text", hud.label_width("Gate 5 m", 15) == 280.0 and hud.label_width(long_label, 15) > 280.0)
	var ship := Ship.new()
	ship.team = 2
	hud.ship = ship
	var other := Ship.new()
	other.team = 3
	var third := Ship.new()
	third.team = 1
	_check("HUD hostility follows Teams.hostile", hud._is_hostile_ship(other) and not hud._is_hostile_ship(third))
	third.faction_id = "pirates"
	_check("a pirate faction ship is hostile whatever the teams say", hud._is_hostile_ship(third))
	Teams.reset()
	third.faction_id = ""
	_check("default regime: team 1 is hostile to the player", hud._is_hostile_ship(third))
	ship.team = 0
	other.team = 0
	_check("default regime: own team is not hostile", not hud._is_hostile_ship(other))
	for n: Node in [hud, ship, other, third]:
		n.free()


func _test_mission_log() -> void:
	var st := _fresh()
	var g := st.galaxy
	var sys := _far_system(st)
	var nm := g.get_system(sys).name
	var defend := MissionLog.line({"kind": "defend", "system": sys, "progress": 2.0}, g)
	_check("defend line", defend == _say("Defend %s: 2 kills" % nm), defend)
	_check("defend line, one kill", MissionLog.line({"kind": "defend", "system": sys, "progress": 1.0}, g) == "Defend %s: 1 kill" % nm)
	var res := MissionLog.line({"kind": "resupply", "system": sys, "item": Economy.PARTS, "units": 40.0, "progress": 0.0}, g)
	_check("resupply line", res == _say("Resupply %s: bring 40 Parts" % nm), res)
	var esc := MissionLog.line({"kind": "escort", "system": sys}, g)
	_check("escort line", esc == _say("Escort convoy to %s outpost" % nm), esc)
	var strike := MissionLog.line({"kind": "strike", "system": sys, "spec": {"enemy": "cranefolk"}, "progress": 1.0, "kills": 3}, g)
	_check("strike line", strike == _say("Strike Cranefolk at %s: 1/3" % nm), strike)
	_check("the old kinds are unchanged", MissionLog.line({"kind": "clear", "system": sys, "progress": 1.0, "kills": 4}, g) == "Clear pirates in %s 1/4" % nm)
	_check("unknown kinds fall back to the title", MissionLog.line({"kind": "x", "title": "Odd job"}, g) == "Odd job")
	var m := {"kind": "strike", "progress": 1.0, "kills": 3}
	_check("station menu progress for strike", StationMenu.progress_text(m) == "1/3")


func _test_situation_tab() -> void:
	var st := _fresh()
	var g := st.galaxy
	var with_services := 0
	var with_tab := 0
	var tab_last := true
	for s in g.systems:
		for e in SystemContent.describe(s, g).stations:
			var tabs := StationMenu.tabs_for(e, e["id"] as String)
			var n := tabs.count(StationMenu.SITUATION_TAB)
			if tabs.is_empty():
				if n != 0:
					with_tab += 100
				continue
			with_services += 1
			with_tab += n
			if tabs[tabs.size() - 1] != StationMenu.SITUATION_TAB:
				tab_last = false
	_check("the Situation tab is listed once at every NPC station with services", with_services > 20 and with_tab == with_services, "%d %d" % [with_services, with_tab])
	_check("the Situation tab comes after the services", tab_last)
	var home_tabs := StationMenu.tabs_for({}, "home")
	_check("no Situation tab at home (Cargo, E5 Production, P3b Contracts)", not home_tabs.has(StationMenu.SITUATION_TAB) and home_tabs[0] == "Cargo" and home_tabs[home_tabs.size() - 2] == "Production" and home_tabs[home_tabs.size() - 1] == "Contracts", str(home_tabs))
	# content
	var sys := _far_system(st)
	var own := st.sim.owner(sys)
	var now := st.world_time
	var rec := st.sim.record(sys)
	rec.control = 62.0
	rec.station_hp = 0.55
	var target := g.other_end(g.links_of(sys)[0], sys)
	_event(st, SimEvent.Kind.BORDER_ATTACK, "cranefolk" if own != "cranefolk" else "salvagers", own, sys, target, SimEvent.Phase.WARNED, now + 90.0)
	_event(st, SimEvent.Kind.BORDER_ATTACK, "cranefolk", own, sys, sys, SimEvent.Phase.PLANNED, now + 30.0)
	var offers: Array[Dictionary] = [
		{"kind": "defend", "title": "Defend the outpost", "reward_cr": 600, "reward_rep": 8, "faction": own},
		{"kind": "clear", "title": "Clear pirates", "reward_cr": 300, "reward_rep": 3, "faction": own}]
	var lines := StationMenu.situation_lines(st, sys, offers)
	var text := ""
	for row in lines:
		text += (row["text"] as String) + "\n"
		_say(row["text"] as String)
	_check("Situation: owner and control", text.contains("Owner: %s (control 62 %%)" % GalaxyMap.faction_name(own)), text)
	_check("Situation: station condition", text.contains("Station condition: 55 %"), text)
	_check("Situation: the player's standing", text.contains("Your standing with %s: " % GalaxyMap.faction_name(own)), text)
	var all_rel := true
	for f in Factions.all():
		if f.id != own and not text.contains("   %s: " % f.display_name):
			all_rel = false
	_check("Situation: a relation line for every other faction", all_rel, text)
	_check("Situation: the warned event is listed with its time, the planned one is secret",
		text.contains("in 1:30") and not text.contains("in 0:30"), text)
	_check("Situation: situational offers only", text.contains("Defend the outpost") and not text.contains("Clear pirates"), text)
	var pirates := StationMenu.situation_lines(st, sys, [] as Array[Dictionary])
	_check("Situation without offers says so", (pirates[pirates.size() - 1]["text"] as String).contains("None"))
	var bare := _fresh()
	bare.sim = null
	_check("Situation without a simulation does not crash", StationMenu.situation_lines(bare, sys, [] as Array[Dictionary]).size() == 1)
	# read-only: the simulation fingerprint is unchanged
	var fp := st.sim.fingerprint()
	StationMenu.situation_lines(st, sys, offers)
	_check("the Situation tab never writes the simulation", st.sim.fingerprint() == fp)


func _test_notice_rules() -> void:
	# One path: the director pushes through events.notify, a repeat inside the gap arrives as notify_folded.
	var st := _fresh()
	var g := st.galaxy
	var near := g.other_end(g.links_of(st.current_system)[0], st.current_system)
	var second := g.other_end(g.links_of(near)[0], near)
	var events := WorldEvents.new()
	root.add_child(events)
	var note := Notifications.new()
	root.add_child(note)
	note.bind(events)
	var a1 := "map:%d" % near
	var a2 := "map:%d" % second
	events.notify.emit("Salvagers ask for help: Cranefolk attack A in 180 s", WorldEvents.Level.WARN, a1)
	_check("a call for help is one toast with a map action", note.items().size() == 1 and (note.items()[0]["action"] as String) == a1)
	_check("the toast shows the J key hint", Notifications.key_hint(a1) == Notifications.key_hint("galaxy_map"))
	events.notify_folded.emit(a1, "Salvagers ask for help: Cranefolk attack B in 150 s", a2)
	_check("a folded second call: no second toast, newest text, (+1 more)", note.items().size() == 1
		and (note.items()[0]["text"] as String) == "Salvagers ask for help: Cranefolk attack B in 150 s (+1 more)", str(note.items()))
	_check("a folded second call: the toast action is the newest system", (note.items()[0]["action"] as String) == a2)
	_check("J (take_prefixed) opens the newest system", note.take_prefixed(Notifications.MAP_PREFIX) == a2)
	_check("the answered toast is gone and the old target no longer answers", note.items().is_empty() and note.take_prefixed(Notifications.MAP_PREFIX) == "")
	# The same system again is a refresh, not another call.
	events.notify.emit("Cranefolk attack A in 100 s", WorldEvents.Level.WARN, a1)
	events.notify_folded.emit(a1, "Cranefolk attack A in 90 s", a1)
	_check("the same system again refreshes the text without counting", note.items().size() == 1
		and (note.items()[0]["text"] as String) == "Cranefolk attack A in 90 s", str(note.items()))
	# The toast expired inside the gap: the newest call still gets a toast.
	note.advance(Notifications.LIFE_S + 1.0)
	events.notify_folded.emit(a1, "Cranefolk attack C in 60 s", a2)
	_check("without a live toast the folded notice is pushed", note.items().size() == 1 and (note.items()[0]["action"] as String) == a2)
	_say(note.items()[0]["text"] as String)
	note.queue_free()
	events.queue_free()


# --- the map in a scene -----------------------------------------------------------------------

func _test_map_scene() -> void:
	UiModal.reset()
	var ctrl := PlayerController.new()
	root.add_child(ctrl)
	UiModal.ctrl = ctrl
	var st := _fresh()
	var g := st.galaxy
	var map := GalaxyMap.new()
	var note := Notifications.new()
	root.add_child(note)
	root.add_child(map)
	map.state = st
	map.notifications = note
	await process_frame
	# visit a few systems so the map draws them
	var far := _far_system(st)
	for id in GalaxyMap.route_any(g, g.home_id, far):
		st.visit(id)
	map.open()
	await process_frame
	await process_frame
	_check("Fronts default on", map.fronts and map._btn_fronts.text == "Fronts: on (F)", map._btn_fronts.text)
	# forced event, damaged system, flipped system
	var from_sys := g.other_end(g.links_of(far)[0], far)
	st.visit(from_sys)
	map._refresh_sets()
	var own := st.sim.owner(far)
	var att := "cranefolk" if own != "cranefolk" else "salvagers"
	var ev := _event(st, SimEvent.Kind.BORDER_ATTACK, att, own, from_sys, far, SimEvent.Phase.WARNED, st.world_time + 130.0)
	var rec := st.sim.record(far)
	rec.control = 40.0
	rec.station_hp = 0.62
	rec.flips = 1
	rec.flipped_at = st.world_time - 600.0
	rec.prev_owner = att
	var lines := map.sim_lines(far)
	var text := "\n".join(lines)
	for ln in lines:
		_say(ln)
	_check("panel: owner and control", text.contains("Owner: %s (control 40 %%)" % GalaxyMap.faction_name(own)), text)
	_check("panel: station condition", text.contains("Station condition: 62 %"), text)
	_check("panel: garrison word", text.contains("Garrison: weak") or text.contains("Garrison: medium") or text.contains("Garrison: strong"), text)
	_check("panel: the forced event with its time", text.contains("in 2:10") and text.contains(ev.label(g)), text)
	_check("panel: the flip", text.contains("Changed hands 0:10 ago (was %s)" % GalaxyMap.faction_name(att)), text)
	ev.phase = SimEvent.Phase.PLANNED
	_check("panel: a planned event is not listed", not "\n".join(map.sim_lines(far)).contains("in 2:10"))
	ev.phase = SimEvent.Phase.WARNED
	_check("system_lines carries the sim lines", "\n".join(map.system_lines(far)).contains("Station condition: 62 %"))
	# help wanted comes from the director
	var req := SimEvent.new()
	req.target = far
	req.defender = own
	var req_other := SimEvent.new()
	req_other.target = far + 1
	req_other.defender = "salvagers"
	var hl := GalaxyMap.help_lines([req, req_other], far)
	_check("help wanted: one line for the request that targets the system", hl.size() == 1 and hl[0] == _say("Help wanted: " + GalaxyMap.faction_name(own)), str(hl))
	_check("help wanted: none for a system without a request", GalaxyMap.help_lines([req], far + 2).is_empty())
	_check("panel works without a director", map.sim_lines(far).size() >= 4)
	# Fronts toggle
	map.set_fronts(false)
	_check("Fronts off hides the sim lines and relabels the button", map.sim_lines(far).is_empty() and map._btn_fronts.text == "Fronts: off (F)")
	var f := InputEventKey.new()
	f.keycode = KEY_F
	f.physical_keycode = KEY_F
	f.pressed = true
	map._unhandled_input(f)
	_check("F toggles Fronts back on in the map", map.fronts and not map.sim_lines(far).is_empty())
	map._unhandled_input(f)
	_check("F again switches off", not map.fronts)
	map._on_fronts()
	_check("the button toggles", map.fronts)
	for i in 3:
		await process_frame
	_check("drawing the overlay raised no error (a frame with fronts, events, flip, flame)", map.visible)
	map.close()
	# a notification with map:<id> opens the map on that system with the route set
	note.push("Cranefolk attack somewhere in 180 s", WorldEvents.Level.WARN, "map:%d" % far)
	_check("the map: action is pending", note.items().size() == 1)
	st.route_target = -1
	map.toggle()
	_check("J with a map:<id> toast opens the map on that system and sets the route", map.visible and map.selected == far and st.route_target == far,
		"sel %d route %d" % [map.selected, st.route_target])
	_check("the toast is consumed", note.items().is_empty())
	map.close()
	map.toggle()
	_check("a second J opens normally", map.visible and map.selected == st.current_system)
	map.close()
	# DANGER with galaxy_map still wins and keeps its behaviour
	note.push("Home station: raid in 150 s", WorldEvents.Level.DANGER, "galaxy_map")
	note.push("Cranefolk attack x", WorldEvents.Level.WARN, "map:%d" % far)
	st.current_system = far
	st.route_target = -1
	map.toggle()
	_check("the home raid action takes precedence", map.visible and map.selected == g.home_id and st.route_target == g.home_id)
	map.close()
	map.free()
	note.free()
	ctrl.free()
	UiModal.reset()


# --- English only -----------------------------------------------------------------------------

func _test_english() -> void:
	var bad := PackedStringArray()
	for t in _texts:
		for w in GERMAN_WORDS:
			if t.contains(w):
				bad.append("%s <- %s" % [t, w])
		for i in t.length():
			if t.unicode_at(i) > 127:
				bad.append("non-ASCII in: " + t)
				break
	_check("generated texts are English (%d checked)" % _texts.size(), bad.is_empty() and _texts.size() > 20, str(bad))
	# grep over the new strings of the five files and this test
	var files: Array[String] = ["res://src/ui/galaxy_map.gd", "res://src/ui/hud.gd", "res://src/ui/station_menu.gd",
		"res://src/ui/notifications.gd", "res://src/ui/mission_log.gd"]
	var offenders := PackedStringArray()
	for path in files:
		var f := FileAccess.open(path, FileAccess.READ)
		if f == null:
			offenders.append(path + " unreadable")
			continue
		var n := 0
		for line in f.get_as_text().split("\n"):
			n += 1
			for i in line.length():
				var c := line.unicode_at(i)
				if c == 0xE4 or c == 0xF6 or c == 0xFC or c == 0xC4 or c == 0xD6 or c == 0xDC or c == 0xDF:
					offenders.append("%s:%d" % [path, n])
					break
			for w: String in ["Angriff", "Schlacht", "Belagerung", "Verteidig", "Waffenstillstand", "Hilfe!"]:
				if line.contains(w):
					offenders.append("%s:%d %s" % [path, n, w])
	_check("no German strings or umlauts in the UI files", offenders.is_empty(), str(offenders))
