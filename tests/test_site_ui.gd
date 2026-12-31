extends SceneTree
## What the player sees of the factions' building sites (docs/plan-sandbox-8-sites.md): the lines beside one and the
## delivery with the confirm key, the maps, the station menu, the news, the chronicle and the goal.

var _failed := 0
var _scratch := ""
var _said: Array[String] = []


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_run.call_deferred()


func _check(name: String, ok: Variant, reason := "") -> void:
	var good := ok as bool
	if not good:
		_failed += 1
	print(("ok   " if good else "FAIL ") + name + ("" if good or reason == "" else " (%s)" % reason))


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _boot(state: GameState) -> Main:
	StartScreen.shown = true
	Main.boot_state = state
	SaveGame.dir_override = _scratch
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await _frames(4)
	return m


func _run() -> void:
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("site_ui_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	_words()
	await _play()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _join(lines: PackedStringArray) -> String:
	return "\n".join(lines)


## Texts of the panel size (17 px) written centred on the screen, as the panel at the bottom writes them.
func _centre_rows(hud: Hud) -> int:
	var n := 0
	for r: Rect2 in hud.get("_claimed") as Array[Rect2]:
		if is_equal_approx(r.get_center().x, hud.size.x * 0.5) and is_equal_approx(r.size.y, 21.0):
			n += 1
	return n


func _panel(m: Main, r: Dictionary) -> String:
	var out := PackedStringArray()
	for row: Array in SiteInfo.panel_lines(m, r):
		out.append(row[0] as String)
	return _join(out)


func _words() -> void:
	var state := GameState.new_game(3)
	var marks := SiteInfo.marks(state)
	var near := marks.keys().filter(func(s: int) -> bool: return SiteInfo.near_home(state, s))
	_check("a site near home is marked", not near.is_empty(), str(marks.keys()))
	var far_unknown := FactionSites.list(state).filter(func(s: Dictionary) -> bool:
		return not marks.has(s["system"]) and SiteInfo.near_home(state, s["system"] as int))
	_check("none near home is left out", far_unknown.is_empty())
	var site := marks[near[0] as int] as Dictionary
	var text := _join(SiteInfo.detail_lines(state, SiteInfo.row(state, site)))
	_check("the map says stage, goods and reward", text.contains("Stage 2 of 5") and text.contains("Wants: ")
			and text.contains("Partners get: ") and text.contains("Your share: 0 %"), text)
	var r := SiteInfo.row(state, site)
	var worth := r["worth"] as float
	_check("what he can still bring is part of the whole", (r["open"] as float) > 0.0 and (r["open"] as float) < worth, "%.0f of %.0f" % [r["open"], worth])
	r["open"] = worth * 0.1
	_check("too late is said", SiteInfo.share_text(r) == "Your share: 0 %, too late to become a partner here", SiteInfo.share_text(r))
	r["his"] = worth * 0.12
	_check("with what he brought it can still be reached", SiteInfo.share_text(r) == "Your share: 12 %, partner from 20 %", SiteInfo.share_text(r))
	r["his"] = worth * 0.2
	_check("enough is said", SiteInfo.share_text(r) == "Your share: 20 %, enough for a partner", SiteInfo.share_text(r))
	state.shared = {"v": 1}
	_check("no marks in the lasting world", SiteInfo.marks(state).is_empty())


func _fly_to(m: Main, system: int) -> void:
	m.jump._begin(system, true, 0.05)
	for i in 3000:
		await physics_frame
		if m.jump.state == JumpController.State.IDLE and m.state.current_system == system:
			break


func _play() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	m.raid.process_mode = Node.PROCESS_MODE_DISABLED
	m.events.notify.connect(func(text: String, _level: int, _action: String) -> void: _said.append(text))
	var home := m.state.galaxy.home_id
	var sites := FactionSites.list(m.state)
	var gates := PriceBook.reach(m.state, home, SiteInfo.LIST_HOPS)
	var listed := sites.filter(func(s: Dictionary) -> bool: return gates.has(s["system"]))

	# The station menu at home.
	m.station_menu.open_for("home")
	m.station_menu._on_tab("Contracts")
	await _frames(3)
	var texts := _texts(m.station_menu)
	_check("the menu lists the sites near here", not listed.is_empty() and texts.contains("Building sites")
			and texts.contains(FactionSites.title(listed[0] as Dictionary)) and texts.contains("pays ") and texts.contains("Set route"), texts.left(600))
	var route := _button(m.station_menu, "Set route")
	_check("a route button", route != null)
	if route != null:
		route.pressed.emit()
		await _frames(2)
		_check("it sets the route", listed.any(func(s: Dictionary) -> bool: return s["system"] == m.state.route_target))
	m.station_menu.close()

	# Out there.
	var site := FactionSites.list(m.state)[0]
	var id := site["id"] as String
	m.state.world_time += 2.0 * 3600.0
	await _fly_to(m, site["system"] as int)
	for i in 3000:
		await physics_frame
		if m.sites.body(id) != null:
			break
	await _frames(70)
	var items := SiteInfo.map_items(m, m.player.centre_world())
	var mine := items.filter(func(it: Dictionary) -> bool: return it["key"] == "site:%s" % id)
	_check("on the system map", mine.size() == 1 and (mine[0]["name"] as String) == FactionSites.title(site))
	_check("among the scan items", m.scan.items(m).any(func(it: Dictionary) -> bool: return it["key"] == "site:%s" % id))
	var info := _join(m.system_map.item_lines(mine[0] as Dictionary, m))
	_check("its info lines", info.contains("Building site") and info.contains("Wants: ") and info.contains("fly there"), info)
	var picks := TargetPick.candidates(m).filter(func(c: Dictionary) -> bool: return c["key"] == "site:%s" % id)
	_check("can be picked in flight", picks.size() == 1 and (picks[0]["pos"] as Vector3) == (site["pos"] as Vector3))
	m.ctrl.aim = Basis.looking_at(((site["pos"] as Vector3) - m.cam.global_position).normalized(), Vector3.UP)
	_check("aimed at it takes it", TargetPick.pick(m) and m.nav.key == "site:%s" % id, m.nav.key)
	var here_now := m.state.current_system
	_check("a course there ends outside it", m.nav.valid(here_now) and m.nav.pos().distance_to(site["pos"] as Vector3) > m.sites.body(id).radius(),
			str(m.nav.pos()))
	m.nav.clear()

	var p := m.player
	p.global_position = (site["pos"] as Vector3) + Vector3.UP * (m.sites.body(id).radius() + 200.0)
	p.linear_velocity = Vector3.ZERO
	p.reset_physics_interpolation()
	p.goods.clear()
	await _frames(2)
	site = FactionSites.at(m.state, site["system"] as int)
	SiteInfo.forget()
	var here := SiteInfo.here(m)
	_check("one row for this system", here.size() == 1 and m.sites.in_reach(here[0]["site"] as Dictionary))
	_check("nothing aboard, nothing to hand over", _panel(m, here[0]).contains("Nothing in your hold") and SiteInfo.to_deliver(m).is_empty())
	var item: String = FactionSites.wanted(m.state, site).keys()[0]
	var put := p.put_goods(item, 8.0)
	SiteInfo.forget()
	var panel := _panel(m, SiteInfo.here(m)[0])
	_check("the lines say what is aboard and what it brings", put > 0.0 and panel.contains("in your hold") and panel.contains("deliver from your hold for ")
			and panel.contains("Stage 2 of 5") == false and panel.contains("stage 2 of 5"), panel)
	await _frames(3)
	var calm := _centre_rows(m.hud)
	m.hud._on_hit_landed(null, p, Damage.Layer.ARMOR, 1.0, Vector3.ZERO)
	await _frames(3)
	_check("in a fight the panel leaves the ship clear", calm >= 3 and _centre_rows(m.hud) <= calm - 3, "%d -> %d" % [calm, _centre_rows(m.hud)])
	m.hud.set("_fight_t", -100.0)
	await _frames(3)
	_check("and is back after it", _centre_rows(m.hud) == calm, "%d of %d" % [_centre_rows(m.hud), calm])
	var credits := m.state.credits
	var ev := InputEventAction.new()
	ev.action = "build_confirm"
	ev.pressed = true
	_said.clear()
	var used := m.works.placer.handle(ev)
	_check("the confirm key hands over", used and p.hold_units(item) == 0.0 and m.state.credits > credits)
	_check("and says the amount", _said.size() == 1 and _said[0].contains("delivered") and _said[0].contains("Cr paid"), str(_said))
	_check("his share counts", (SiteInfo.here(m)[0]["his"] as float) > 0.0)

	# A full stage is welded.
	m.state.creative = true
	m.sites.deliver_all(id)
	m.state.creative = false
	SiteInfo.forget()
	_check("welding shows the time left", _panel(m, SiteInfo.here(m)[0]).contains("Welding, "))

	# The galaxy map.
	m.galaxy_map.open()
	await _frames(70)
	var sys := site["system"] as int
	_check("marked on the galaxy map", m.galaxy_map.site_marks().any(func(x: Dictionary) -> bool: return x["sys"] == sys))
	var lines := _join(m.galaxy_map.system_lines(sys))
	_check("and in the system panel", lines.contains("Building site: %s" % FactionSites.title(site)) and lines.contains("Welding"), lines)
	m.galaxy_map.close()

	# He brings more than a fifth, then it finishes: news at once, told in one message.
	var guard := 0
	while (FactionSites.at(m.state, sys)["stage"] as int) < 2 and guard < 50:
		guard += 1
		m.state.world_time += 700.0
		m.state.creative = true
		m.sites.deliver_all(id)
		m.state.creative = false
	_said.clear()
	m.sites.tick()
	await _frames(3)
	_check("stages are told in one message", _said.filter(func(s: String) -> bool: return s.contains("of 5")).size() == 1
			and _said.any(func(s: String) -> bool: return s.contains("stage 2 of 5")), str(_said))
	_said.clear()
	m.state.world_time += 6.0 * 29400.0
	m.sites.tick()
	await _frames(3)
	var finished := FactionSites.finished(m.state)
	_check("all finished", finished.size() >= 4)
	_check("still one message", _said.filter(func(s: String) -> bool: return s.contains("finished")).size() == 1, str(_said))
	var told := m.state.chronicle.filter(func(e: Dictionary) -> bool: return (e["text"] as String).contains("%s finished in" % FactionSites.title(site)))
	_check("the chronicle keeps his part", told.size() == 1 and (told[0]["text"] as String).contains("Your share was ")
			and (told[0]["text"] as String).contains("you are a partner"), str(told))
	SiteInfo.forget()
	var done_row := SiteInfo.here(m).filter(func(r: Dictionary) -> bool: return r["site"]["id"] == id)
	_check("finished it says what he has of it", done_row.size() == 1 and _panel(m, done_row[0] as Dictionary).contains("You are a partner"))
	_check("the goal is met", Ambitions.have(m, "site_partner") >= 1)
	var far := {"system": -1}
	for s in finished:
		if not SiteInfo.concerns(m.state, s):
			far = s
	if (far["system"] as int) >= 0:
		var named := m.state.chronicle.filter(func(e: Dictionary) -> bool:
			return (e["text"] as String).contains("%s finished in %s" % [FactionSites.title(far), m.state.galaxy.get_system(far["system"] as int).name]))
		_check("a far one is not told", named.is_empty(), str(named))
	m.queue_free()
	await _frames(3)


func _texts(n: Node) -> String:
	var out := ""
	if n is Label:
		out += (n as Label).text + "\n"
	elif n is Button:
		out += (n as Button).text + "\n"
	for c in n.get_children():
		if not c.is_queued_for_deletion():
			out += _texts(c)
	return out


func _button(n: Node, text: String) -> Button:
	if n is Button and (n as Button).text == text and not (n as Button).disabled:
		return n as Button
	for c in n.get_children():
		if c.is_queued_for_deletion():
			continue
		var b := _button(c, text)
		if b != null:
			return b
	return null
