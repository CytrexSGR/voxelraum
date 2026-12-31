extends SceneTree
## The name of his station: kept in the save, set by the owner from the station menu, and shown wherever the station is.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_station_name.gd

var _failed := 0
var _m: Main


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
	var scratch := OS.get_user_data_dir().path_join("station_name")
	DirAccess.make_dir_recursive_absolute(scratch)
	_test_state()
	_test_texts()
	_m = await MpBoot.boot(self, 1, "home", scratch)
	_test_command()
	_test_places()
	await _test_menu()
	await MpBoot.free_main(_m)
	await _test_other_stations()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _test_state() -> void:
	var st := GameState.new_game(1)
	_check("state: unnamed", st.home_name == "" and st.home_title() == "Home station" and st.home_title("your station") == "your station")
	_check("state: an unnamed save has no key", not st.to_dict().has("home_name"))
	st.home_name = "Deep Anchor"
	_check("state: named", st.home_title() == "Deep Anchor" and st.home_title("Home") == "Deep Anchor")
	var back := GameState.from_dict(st.to_dict())
	_check("state: the save keeps it", back != null and back.home_name == "Deep Anchor")
	var d := st.to_dict()
	d["home_name"] = "  " + "x".repeat(60) + "  "
	_check("state: a loaded name is trimmed and at most 40", GameState.from_dict(d).home_name == "x".repeat(40))


func _test_texts() -> void:
	var st := GameState.new_game(1)
	var att := {"faction": "cranefolk"}
	st.route_target = st.galaxy.home_id
	st.current_system = st.galaxy.home_id + 1
	_check("route: unnamed says Home", Hud.route_label(st).contains("Home"), Hud.route_label(st))
	var sides := {"attacker": "pirates", "defender": "player"}
	_check("banner: unnamed", Hud.battle_banner(sides, st).contains("your station defends"), Hud.battle_banner(sides, st))
	_check("raid report: unnamed", RaidDirector.attack_text(att, {"core_lost": true}).ends_with("destroyed your station"))
	st.home_name = "Deep Anchor"
	_check("route: named", Hud.route_label(st).contains("Deep Anchor"), Hud.route_label(st))
	_check("banner: named", Hud.battle_banner(sides, st).contains("Deep Anchor defends"), Hud.battle_banner(sides, st))
	_check("raid report: named", RaidDirector.attack_text(att, {"core_lost": true}, st.home_title("your station")).ends_with("destroyed Deep Anchor"))
	_check("raid report: named, sieged", RaidDirector.attack_text(att, {}, "Deep Anchor").contains("sieged Deep Anchor:"))
	_check("live siege: named", WorldDirector.live_siege_text({"faction": "cranefolk", "core_lost": true}, "Deep Anchor").contains("Deep Anchor"))
	var ev := SimEvent.new()
	ev.kind = SimEvent.Kind.HOME_SIEGE
	ev.attacker = "cranefolk"
	_check("event: unnamed", ev.label(st.galaxy).ends_with("besiege your station"), ev.label(st.galaxy))
	_check("event: named", ev.label(st.galaxy, "Deep Anchor").ends_with("besiege Deep Anchor"))
	_check("ships: the place, unnamed", Hangar.place_name(GameState.new_game(1), "home") == "home station")
	_check("ships: the place, named", Hangar.place_name(st, "home") == "Deep Anchor")
	# The panel's heading line holds the storage note on its right: a long name is cut short before it.
	var font := ThemeDB.fallback_font
	var room := 150.0
	var cut := StationPanel.cut_to(font, "W".repeat(40), 20, room)
	_check("panel: a long name is cut to its room", cut.ends_with("...") and font.get_string_size(cut, HORIZONTAL_ALIGNMENT_LEFT, -1, 20).x <= room, cut)
	_check("panel: a short name is left alone", StationPanel.cut_to(font, "Deep", 20, room) == "Deep")


func _call(args: Dictionary) -> CmdResult:
	return Commands.of(_m).submit("local", "rename_station", args, "ui")


func _test_command() -> void:
	var st := _m.state
	var r := _call({"name": "  Deep Anchor "})
	_check("command: the owner names it", r.ok and st.home_name == "Deep Anchor", r.reason)
	_check("command: at most 40", not _call({"name": "x".repeat(41)}).ok and st.home_name == "Deep Anchor")
	_check("command: empty takes the name away", _call({"name": ""}).ok and st.home_name == "")
	st.shared = {"world": true}
	r = _call({"name": "Anchor"})
	_check("command: not in the lasting world", not r.ok and st.home_name == "", r.reason)
	st.shared = {}
	_m.set_meta(StationMatch.LATCH, true)
	r = _call({"name": "Anchor"})
	_check("command: not in a match", not r.ok and st.home_name == "", r.reason)
	_m.remove_meta(StationMatch.LATCH)


func _test_places() -> void:
	var st := _m.state
	st.home_name = "Deep Anchor"
	var home := st.galaxy.get_system(st.galaxy.home_id)
	_m.galaxy_map.open()
	_m.galaxy_map.close()
	var text: String = _m.galaxy_map._stations_text(home)
	_check("galaxy map: the card", text == "Stations: Deep Anchor", text)
	_check("escape: the dock", (_m.escape.nearest_dock()["name"] as String) == "Deep Anchor", str(_m.escape.nearest_dock()))
	_check("inspector: the name", InspectorInfo.name_of(_m.station) == "Deep Anchor", InspectorInfo.name_of(_m.station))
	var seen: Array[String] = []
	var note := func(text_: String, _level: int, _key: String) -> void: seen.append(text_)
	_m.events.notify.connect(note)
	_m.home_keeper._notify_result({"core_lost": true})
	_m.events.notify.disconnect(note)
	_check("raid notice", seen == ["Deep Anchor destroyed"], str(seen))
	st.home_name = ""
	seen.clear()
	_m.events.notify.connect(note)
	_m.home_keeper._notify_result({"core_lost": true})
	_m.events.notify.disconnect(note)
	_check("raid notice: unnamed", seen == ["Home station destroyed"], str(seen))


func _find(n: Node, named: String) -> Node:
	for c in n.get_children():
		if c.name == named and not c.is_queued_for_deletion():
			return c
		var f := _find(c, named)
		if f != null:
			return f
	return null


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _test_menu() -> void:
	_m.docked_at = "home"
	var menu := _m.station_menu
	menu.open_for("home")
	await _frames(2)
	_check("menu: the head, unnamed", menu._header.text.begins_with("Home station   |   "), menu._header.text)
	var button := _find(menu, "StationRename") as Button
	_check("menu: a rename button at home", button != null and button.visible)
	if button == null:
		return
	button.pressed.emit()
	await _frames(2)
	var edit := _find(menu, "StationNameEdit") as LineEdit
	_check("menu: the name is edited in place", edit != null and edit.visible and edit.max_length == 40 and edit.has_focus())
	if edit == null:
		return
	edit.text = "Deep"
	menu._head()
	_check("menu: the refresh leaves the typing alone", edit.visible and edit.text == "Deep")
	edit.text = " Deep Anchor "
	edit.text_submitted.emit(edit.text)
	await _frames(2)
	_check("menu: named", _m.state.home_name == "Deep Anchor" and menu._header.text.begins_with("Deep Anchor   |   "), menu._header.text)
	_check("menu: the field is gone", not edit.visible and menu._header.visible)
	menu.close()
	_m.state.home_name = ""


## A station that is not his has one name, on its marker, the maps and in the menu; the station he carries goods to stays
## marked there.
func _test_other_stations() -> void:
	StartScreen.shown = true
	var st := MpScenario.new_state(1, "home")
	var sid := ""
	for s in st.galaxy.systems:
		for e in SystemContent.describe(s, st.galaxy).stations:
			if sid == "" and (e["kind"] as int) == NpcStation.Kind.OUTPOST and (e.get("faction", "") as String) != "lumen":
				sid = e["id"] as String
	st.current_system = Trade.system_of(sid)
	st.visited.append(st.current_system)
	Trade.set_run(st, Economy.STEEL, sid)
	Main.boot_state = st
	_m = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_m)
	current_scene = _m
	await _frames(20)
	var entry := Trade.entry_of(st, sid)
	var title := Trade.station_title(st, entry)
	var named := ""
	for it: Dictionary in _m.scan.items(_m, 0.0):
		if (it["key"] as String) == sid:
			named = it["name"] as String
	_check("name: the system map and radar", named == title, "%s / %s" % [named, title])
	_m.galaxy_map.open()
	_m.galaxy_map.close()
	var card: String = _m.galaxy_map._stations_text(st.galaxy.get_system(st.current_system))
	_check("name: the galaxy card", card.contains(title) and not card.contains("Salvagers outpost"), card)
	_check("name: the ship's place", Hangar.place_name(st, sid) == title, Hangar.place_name(st, sid))
	var hud := _m.hud
	var marks := func() -> Array:
		hud._pending.clear()
		hud._draw_npc_stations(_m)
		var out: Array = []
		for d: Dictionary in hud._pending:
			if (d["key"] as String) == sid:
				out.append(d)
		return out
	var got := marks.call() as Array
	_check("name: the marker; without the good aboard no sale mark", got.size() == 1
			and (got[0]["label"] as String).begins_with(title + "  "), str(got))
	_m.player.goods[Economy.STEEL] = 450.0
	got = marks.call() as Array
	_check("target: the seller is marked, at the screen edge too", got.size() == 1
			and (got[0]["label"] as String).begins_with("SELL  %s  " % title) and got[0]["emphasis"] as bool and got[0]["edge"] as bool, str(got))
	_m.nav.clear()
	_m.events.system_entered.emit(st.current_system)
	_check("target: on arrival it is the navigation target", _m.nav.key == sid and _m.nav.label == title, "%s %s" % [_m.nav.key, _m.nav.label])
	_m.nav.set_point(MapMath.K_FIELD, "mine", Vector3(100, 0, 0), "Own mark", st.current_system)
	_m.events.system_entered.emit(st.current_system)
	_check("target: a target he set is left alone", _m.nav.key == "mine", _m.nav.key)
	hud._pending.clear()
	st.trade_run = {}
	Leads.go(_m, {"key": "sell:%s" % Economy.STEEL, "system": st.current_system, "place": title,
			"nav": {"type": "station", "id": sid, "pos": Vector3.ZERO}})
	_check("target: Go on a sale lead marks its station", Trade.run_target(st, _m.player) == sid, str(st.trade_run))
	await MpBoot.free_main(_m)
