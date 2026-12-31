extends SceneTree
## The player's side of the faction heads (docs/plan-heads.md, H3, test T8): off by default, the words as toasts, the card
## of a message and every button once, twice, after expiry and without money. No model: the process gets a dead endpoint.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_heads_player.gd

var _failed := 0
var _main: Main
var _toasts: Array = []


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	OS.set_environment("VOXELRAUM_LLM_ENDPOINT", "http://127.0.0.1:9/none")
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var scratch := OS.get_user_data_dir().path_join("heads_player_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	await _test_off(scratch)
	await _test_on(scratch)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _reply(msg: int, choice: String) -> CmdResult:
	return Commands.of(_main).submit("local", "faction_reply", {"msg": msg, "choice": choice}, "ui")


func _key_list() -> String:
	var out := ""
	for column in KeyHelp.columns():
		for r: Array in column:
			out += "%s=%s\n" % [r[1], r[0]]
	return out


func _has_command(name: String) -> bool:
	for e in Commands.of(_main).catalog():
		if (e["name"] as String) == name:
			return true
	return false


func _test_off(scratch: String) -> void:
	_main = await MpBoot.boot(self, 1, "home", scratch)
	_check("off: no heads in the sim, no player side, no bridge", _main.state.sim.heads == null
		and _main.get_node_or_null("HeadsPlayer") == null and _main.find_child("HeadsBridge", true, false) == null)
	_check("off: faction_reply is not a command", _reply(1, "fine").code == "unknown_command" and not _has_command("faction_reply"))
	_check("off: no message key, none in the key list", not InputMap.has_action("faction_message")
		and not _key_list().contains("Faction message"), _key_list())
	_check("off: the director's context is as before", not _main.director.home_context().has("mission_free"))
	await MpBoot.free_main(_main)


## One new message of `fid`, as if its head had chosen it with the player at `at`. {} when the move was refused.
func _send(fid: String, move: String, x: String, at: int, say: String) -> Dictionary:
	var h := _main.state.sim.heads
	(h.data["cool"] as Dictionary).clear()
	(h.data["messages"] as Array).clear()
	var rep := {}
	for f in FactionHeads.HEADS:
		rep[f] = _main.state.rep(f)
	h._ctx = {"rep": rep, "player_system": at, "mission_free": true, "seat": "local"}
	var why := h.apply(fid, move, x, say)
	if why != "":
		print("  send refused: ", move, " ", why)
		return {}
	var open := h.open_messages("local")
	return open[0] if not open.is_empty() else {}


func _test_on(scratch: String) -> void:
	Tuning.g().heads_enabled = true
	_main = await MpBoot.boot(self, 1, "home", scratch)
	var m := _main
	var sim := m.state.sim
	var side := m.get_node_or_null("HeadsPlayer") as HeadsPlayer
	_check("on: heads, player side and bridge are there", sim.heads != null and side != null
		and m.find_child("HeadsBridge", true, false) != null)
	_check("on: the context says whether a mission fits", m.director.home_context().has("mission_free"))
	_check("on: faction_reply, the key U and its row in the key list", _has_command("faction_reply")
		and InputMap.has_action("faction_message") and _key_list().contains("Faction message=U\n"), _key_list())
	m.events.notify.connect(func(t: String, _l: int, a: String) -> void: _toasts.append([t, a]))
	var card := side.card
	var at := m.state.current_system

	# Words and the toast of a message.
	m.director.happened.emit({"type": "head_word", "text": "Salvagers: \"Nothing is [b]wasted[/b].\"", "level": 0})
	_check("words: a toast with the head's words, no key", _toasts.size() == 1 and "wasted" in str(_toasts[0][0])
		and str(_toasts[0][1]) == "", str(_toasts))
	m.director.happened.emit({"type": "head_message", "text": "Salvagers send you a message", "level": 0})
	_check("message toast: it carries the key action, U", str(_toasts[-1][1]) == "faction_message"
		and Notifications.key_hint("faction_message") == "[U]", str(_toasts[-1]) + Notifications.key_hint("faction_message"))

	# Peace for credits: without money, with money, twice.
	m.state.reputation["salvagers"] = -50
	var msg := _send("salvagers", "sell_peace", "", at, "Pay and we forget.")
	_check("sell_peace: a message with the price 1200", not msg.is_empty() and int(msg["price"] as float) == 1200, str(msg))
	var id := int(msg.get("id", -1) as float)
	m.state.credits = 10
	card.open()
	_check("card: open, two buttons, words in quotes, terms of the game", card.visible and card.buttons().size() == 2
		and UiModal.top() == card and card._words.text == "\"Pay and we forget.\"" and "1200" in card._terms.text)
	card.buttons()[0].pressed.emit()
	_check("pay without money: refused, card and message stay", card.visible and card._note.visible
		and m.state.credits == 10 and m.state.rep("salvagers") == -50 and not side.message().is_empty(), card._note.text)
	m.state.credits = 2000
	card.buttons()[0].pressed.emit()
	_check("pay: 1200 credits, reputation -20, card gone", not card.visible and not UiModal.is_open()
		and m.state.credits == 800 and m.state.rep("salvagers") == -20, "%d %d" % [m.state.credits, m.state.rep("salvagers")])
	_check("pay twice: the message is gone, nothing paid", _reply(id, "pay").code == "invalid_target" and m.state.credits == 800)

	# The reputation recovered while the message was open: paying would now lower it.
	m.state.reputation["salvagers"] = -50
	msg = _send("salvagers", "sell_peace", "", at, "Pay up.")
	m.state.reputation["salvagers"] = -10
	m.state.credits = 2000   # enough to pay: only the standing can refuse it
	var late := _reply(int(msg["id"] as float), "pay")
	_check("pay when no longer hostile: refused, nothing paid, message stays", late.code == "refused" and m.state.credits == 2000
		and m.state.rep("salvagers") == -10 and not side.message().is_empty(),
		"%s %d %d" % [late.code, m.state.credits, m.state.rep("salvagers")])
	m.state.credits = 800

	# Refuse costs nothing.
	m.state.reputation["salvagers"] = -50
	msg = _send("salvagers", "sell_peace", "", at, "Last chance.")
	_check("refuse: nothing changes", _reply(int(msg["id"] as float), "refuse").ok and m.state.credits == 800
		and m.state.rep("salvagers") == -50 and side.message().is_empty())

	# Thanks.
	m.state.reputation["cranefolk"] = 40
	(sim.heads.data["rep_thanked"] as Dictionary)["cranefolk"] = 30
	msg = _send("cranefolk", "thank_player", "", at, "Well done.")
	_check("thank: fine gives +3 once", _reply(int(msg.get("id", -1) as float), "fine").ok and m.state.rep("cranefolk") == 43
		and _reply(int(msg.get("id", -1) as float), "fine").code == "invalid_target" and m.state.rep("cranefolk") == 43,
		str(m.state.rep("cranefolk")))

	# A call for help.
	m.state.reputation["cranefolk"] = 0
	m.state.reputation["salvagers"] = 0
	sim.force_war("cranefolk", "salvagers")
	var near := sim.owned_ids("salvagers")[0]
	msg = _send("cranefolk", "ask_player", "salvagers", near, "Help us.")
	_check("ask: a message with three buttons", not msg.is_empty() and (msg["choices"] as Array).size() == 3, str(msg))
	_check("unknown button: refused, message stays", not _reply(int(msg["id"] as float), "pay").ok and not side.message().is_empty())
	_check("tell the enemy: -8 with the asker, +5 with the enemy", _reply(int(msg["id"] as float), "tell").ok
		and m.state.rep("cranefolk") == -8 and m.state.rep("salvagers") == 5)
	m.state.reputation["cranefolk"] = 0
	msg = _send("cranefolk", "ask_player", "salvagers", near, "Help us.")
	var before := m.state.missions.size()
	var target := int(msg["system"] as float)
	var ring := m.state.galaxy.get_system(target).ring
	var pay := roundi(float(roundi(300.0 * (2 + ring / 2) * (1.0 + 0.3 * ring))) * Tuning.g().heads_help_pay)
	var r := _reply(int(msg["id"] as float), "accept")
	var mission: Dictionary = m.state.missions[-1] if m.state.missions.size() > before else {}
	_check("accept: a strike mission against the enemy at that system, pay x1.25", r.ok and not mission.is_empty()
		and str(mission["kind"]) == "strike" and (mission["system"] as int) == target and str((mission["spec"] as Dictionary)["enemy"]) == "salvagers"
		and (mission["reward_cr"] as int) == pay, "%s %s" % [r.reason, mission])
	while m.state.missions.size() < Tuning.g().missions_max_active:
		m.state.missions.append(mission.duplicate(true))
	msg = _send("cranefolk", "ask_player", "salvagers", near, "Again.")
	var full := _reply(int(msg["id"] as float), "accept")
	_check("accept with no free slot: refused, message stays", full.code == "refused" and not side.message().is_empty(), full.reason)
	var rep0 := m.state.rep("cranefolk")
	_check("decline: nothing happens", _reply(int(msg["id"] as float), "decline").ok and m.state.rep("cranefolk") == rep0
		and m.state.missions.size() == Tuning.g().missions_max_active and side.message().is_empty())
	m.state.missions.clear()

	# The key opens the card, Esc closes it, expiry closes it.
	msg = _send("cranefolk", "ask_player", "salvagers", near, "Now or never.")
	m.build.active = true
	var key := InputEventAction.new()
	key.action = "faction_message"
	key.pressed = true
	side._unhandled_input(key)
	_check("key U in build mode: it upgrades the shipyard there, no card", not card.visible)
	m.build.active = false
	card.close()
	await _press("faction_message")
	_check("key U: the card opens", card.visible)
	await _press("pause")
	_check("Esc: the card closes, the message stays", not card.visible and not UiModal.is_open() and not side.message().is_empty())
	await _press("faction_message")
	sim.t += FactionHeads.MESSAGE_LIFE_S + 1.0
	await _frames(3)
	_check("expiry: the card closes by itself", not card.visible and not UiModal.is_open())
	_check("after expiry: invalid_target, nothing changes", _reply(int(msg["id"] as float), "accept").code == "invalid_target"
		and m.state.missions.is_empty())

	# Deeds.
	var foe := Ship.new()
	foe.faction_id = "salvagers"
	var home := sim.owned_ids("cranefolk")[0]
	side._on_ship_destroyed(home, foe, m.player)
	foe.free()
	var deeds := sim.heads.data["deeds"] as Dictionary
	_check("deeds: a kill counts against its faction and for the one whose space it was",
		((deeds.get("salvagers", {}) as Dictionary).get("killed", 0) as int) == 1
		and ((deeds.get("cranefolk", {}) as Dictionary).get("fought_for", 0) as int) == 1, str(deeds))
	m.missions._complete({"faction": "shipwrights", "reward_cr": 0, "reward_rep": 0, "kind": "clear", "id": 9999})
	_check("deeds: a finished mission counts", ((deeds.get("shipwrights", {}) as Dictionary).get("missions", 0) as int) == 1, str(deeds))
	Tuning.g().heads_enabled = false
	await MpBoot.free_main(_main)


func _press(action: String) -> void:
	for down: bool in [true, false]:
		var e := InputEventAction.new()
		e.action = action
		e.pressed = down
		Input.parse_input_event(e)
		await _frames(2)
