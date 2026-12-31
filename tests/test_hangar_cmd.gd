extends SceneTree
## Stage 2(a) track C (docs/plan-hangar.md): the player's control of the drones. The `hangar_mode` command (all three modes, an
## unknown mode and a seat without a ship refused, the mode reaches `HangarSystem.mode`), the G key through the controller, the
## HUD drone line, the radar marker placement and the observer's `self.hangar` key (present only on a ship with a hangar).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_hangar_cmd.gd

var _failed := 0
var _main: Main
var _cmds: Commands
var _obs: Observer
var _scratch := ""


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_run.call_deferred()


func _run() -> void:
	await process_frame
	_scratch = OS.get_user_data_dir().path_join("hangar_cmd_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	_test_pure()
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	_cmds = Commands.of(_main)
	_obs = Observer.of(_main)
	await _frames(30)
	_test_registry()
	await _test_no_hangar()
	await _test_command()
	await _test_key()
	_test_observer()
	_test_hud()
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _code(cmd: String, args: Dictionary, seat := "local", origin := "ui") -> String:
	return _cmds.submit(seat, cmd, args, origin).code


## Puts a HANGAR_S on the first free spot of the grid (no physics needed: only the anchor count matters here).
func _stamp_hangar(ship: Ship) -> bool:
	var g := ship.grid
	for y in range(g.sy - 4, -1, -1):
		for z in g.sz:
			for x in g.sx:
				if Modules.stamp(g, Vector3i(x, y, z), Blocks.HANGAR_S, 0):
					return true
	return false


# --- pure helpers --------------------------------------------------------------------------------

func _test_pure() -> void:
	var names: Array[String] = []
	for i in 3:
		names.append(UiCommands.hangar_mode_name(i))
	_check("mode names: auto, defend, dock", names == ["auto", "defend", "dock"], str(names))
	_check("mode names wrap around", UiCommands.hangar_mode_name(3) == "auto" and UiCommands.hangar_mode_name(-1) == "dock")
	# HUD line: "G  Drones AUTO 3/6 out", dimmer text in AUTO, the lead colour when the player changed it.
	var mix := {"mix": {1: "", 2: ""}, "count": {1: 0, 2: 0}, "kinetic": false, "turrets": 0, "pd": 0}
	var none := Hud.group_rows(mix, [] as Array[Dictionary], 0, false, 0.0, false)
	_check("group_rows without a drone dictionary keeps its old answer", none.is_empty())
	var rows := Hud.group_rows(mix, [] as Array[Dictionary], 0, false, 0.0, false, {"mode": 0, "out": 3, "cap": 6})
	_check("drone line AUTO: 'G  Drones AUTO 3/6 out'", rows.size() == 1 and (rows[0]["text"] as String) == "G  Drones AUTO 3/6 out",
		str(rows))
	_check("drone line AUTO uses the plain text colour", rows.size() == 1 and (rows[0]["col"] as Color) == Hud.COL_TEXT)
	rows = Hud.group_rows(mix, [] as Array[Dictionary], 0, false, 0.0, false, {"mode": 1, "out": 0, "cap": 4})
	_check("drone line DEFEND: 'G  Drones DEFEND 0/4 out' in the lead colour",
		(rows[0]["text"] as String) == "G  Drones DEFEND 0/4 out" and (rows[0]["col"] as Color) == Hud.COL_LEAD, str(rows))
	rows = Hud.group_rows(mix, [] as Array[Dictionary], 0, false, 0.0, false, {"mode": 2, "out": 0, "cap": 4})
	_check("drone line DOCK: 'G  Drones DOCK 0/4 out'", (rows[0]["text"] as String) == "G  Drones DOCK 0/4 out", str(rows))
	rows = Hud.group_rows(mix, [] as Array[Dictionary], 0, true, 0.0, false, {"mode": 0, "out": 1, "cap": 2})
	_check("drone line stays at full strength in mining mode (drones are not a hand weapon)",
		(rows[0]["col"] as Color) == Hud.COL_TEXT, str(rows))
	# Radar: a drone point is drawn inside the disc and keeps its glyph in.
	var near := HudRadar.drone_point(Vector3(30.0, 5.0, -20.0), 0.05, 100.0)
	_check("radar drone point: planar offset times the scale", near.is_equal_approx(Vector2(1.5, -1.0)), str(near))
	var far := HudRadar.drone_point(Vector3(900.0, 0.0, 0.0), 0.05, 100.0)
	_check("radar drone point: far drones stay inside the disc",
		far.length() <= 100.0 - HudRadar.DRONE_S and far.x > 0.0, str(far.length()))


# --- registry, refusals --------------------------------------------------------------------------

func _test_registry() -> void:
	var spec: Dictionary = {}
	for e in _cmds.catalog():
		if e["name"] == "hangar_mode":
			spec = e
	_check("registry: hangar_mode is registered at level L1", not spec.is_empty() and spec["level"] == "L1", str(spec))
	var vals: Array = ((spec.get("args", {}) as Dictionary).get("mode", {}) as Dictionary).get("values", [])
	_check("registry: its mode enum is auto, defend, dock", vals == ["auto", "defend", "dock"], str(vals))
	var before := _cmds.catalog().size()
	(load("res://src/mp/ui_commands.gd") as GDScript).call("install", _cmds, _main)
	_check("registry: install() twice changes nothing", _cmds.catalog().size() == before)


func _test_no_hangar() -> void:
	var ship := _main.player
	_check("the start ship has no hangar anchor", Modules.anchors(ship.grid, Blocks.HANGAR_S).is_empty())
	var r := _cmds.submit("local", "hangar_mode", {"mode": "dock"}, "ui")
	_check("hangar_mode on a ship without a hangar is refused", not r.ok and r.code == "refused", "%s %s" % [r.code, r.reason])
	var s2 := _main.seats.add_seat("agent:noship", PlayerSession.Kind.AGENT, "x")
	_check("hangar_mode: seat without ship -> no_ship",
		s2 != null and _code("hangar_mode", {"mode": "dock"}, "agent:noship", "seat") == "no_ship")
	var me: Dictionary = (_obs.observe("local")["self"] as Dictionary)
	_check("observer: no `hangar` key on a ship without a hangar", not me.has("hangar"), str(me.keys()))


# --- the command and the controller --------------------------------------------------------------

func _test_command() -> void:
	var ship := _main.player
	_check("setup: a HANGAR_S fits on the start ship", _stamp_hangar(ship))
	var hs := HangarSystem.of(ship)
	_check("setup: the ship has a HangarSystem in AUTO", hs != null and hs.mode == HangarSystem.Mode.AUTO)
	if hs == null:
		return
	var want := {"dock": HangarSystem.Mode.DOCK, "defend": HangarSystem.Mode.DEFEND, "auto": HangarSystem.Mode.AUTO}
	for name: String in ["dock", "defend", "auto"]:
		var r := _cmds.submit("local", "hangar_mode", {"mode": name}, "ui")
		_check("hangar_mode %s: ok, changed, and it reaches HangarSystem.mode" % name,
			r.ok and r.data["mode"] == name and r.data["changed"] == true and hs.mode == (want[name] as int),
			"%s %s mode %d" % [r.code, r.reason, hs.mode])
	var again := _cmds.submit("local", "hangar_mode", {"mode": "auto"}, "ui")
	_check("hangar_mode: the same mode again answers ok with changed false", again.ok and again.data["changed"] == false)
	_check("hangar_mode: an unknown mode -> bad_args", _code("hangar_mode", {"mode": "zz"}) == "bad_args")
	_check("hangar_mode: no mode -> bad_args", _code("hangar_mode", {}) == "bad_args")
	_check("hangar_mode: the refusals left the mode alone", hs.mode == HangarSystem.Mode.AUTO)
	var fz := MpContract.fuzz_args(_cmds, "hangar_mode", 40)
	_check("hangar_mode: 40 malformed argument sets all answer bad_args", fz == 0, "%d did not" % fz)


func _test_key() -> void:
	var ship := _main.player
	var hs := HangarSystem.of(ship)
	var ctrl := _main.ctrl
	_check("the main scene has the player controller", ctrl != null and ctrl.ship == ship)
	if ctrl == null or hs == null:
		return
	hs.set_mode(HangarSystem.Mode.AUTO)
	var seen: Array[String] = []
	var cb := func(_s: String, cmd: String, a: Dictionary, _r: CmdResult, _o: String) -> void:
		if cmd == "hangar_mode":
			seen.append(a["mode"] as String)
	_cmds.executed.connect(cb)
	for i in 3:
		var ev := InputEventAction.new()
		ev.action = "hangar_mode"
		ev.pressed = true
		ctrl._unhandled_input(ev)
	_cmds.executed.disconnect(cb)
	_check("key G: three presses go through the command, AUTO -> DEFEND -> DOCK -> AUTO",
		seen == ["defend", "dock", "auto"] and hs.mode == HangarSystem.Mode.AUTO, "%s mode %d" % [str(seen), hs.mode])
	# The key does nothing in a locked controller (docked, a modal screen).
	ctrl.set_locked(true)
	var ev2 := InputEventAction.new()
	ev2.action = "hangar_mode"
	ev2.pressed = true
	ctrl._unhandled_input(ev2)
	ctrl.set_locked(false)
	_check("key G: a locked controller ignores it", hs.mode == HangarSystem.Mode.AUTO)
	# A ship without a hangar: the key is silent and sends nothing.
	var ship2 := Ship.new()
	_main.add_child(ship2)
	ship2.setup_ship(Blueprints.player(), 0)
	var sent: Array[int] = [0]
	var cb2 := func(_s: String, cmd: String, _a: Dictionary, _r: CmdResult, _o: String) -> void:
		if cmd == "hangar_mode":
			sent[0] += 1
	_cmds.executed.connect(cb2)
	var saved := ctrl.ship
	ctrl.ship = ship2
	ctrl.cycle_hangar_mode()
	ctrl.ship = saved
	_cmds.executed.disconnect(cb2)
	_check("key G on a ship without a hangar sends nothing", sent[0] == 0, str(sent[0]))
	ship2.queue_free()


# --- observer ------------------------------------------------------------------------------------

func _test_observer() -> void:
	var ship := _main.player
	var hs := HangarSystem.of(ship)
	hs.set_mode(HangarSystem.Mode.DEFEND)
	var obs := _obs.observe("local")
	var me := obs["self"] as Dictionary
	_check("observer: `self.hangar` is present on a ship with a hangar", me.has("hangar"), str(me.keys()))
	var h: Dictionary = me.get("hangar", {})
	_check("observer: hangar carries mode, hangars, capacity, docked, out",
		h.get("mode", "") == "defend" and h.get("hangars", 0) == 1 and h.has("capacity") and h.has("docked") and h.has("out"), str(h))
	var round_trip: Variant = JSON.parse_string(JSON.stringify(obs))
	_check("observer: the observation with the hangar key is JSON-safe and inside the byte cap",
		round_trip is Dictionary and JSON.stringify(obs).length() <= Observer.MAX_BYTES)
	hs.set_mode(HangarSystem.Mode.AUTO)


# --- HUD info ------------------------------------------------------------------------------------

func _test_hud() -> void:
	var ship := _main.player
	var info := Hud.drone_info(ship)
	_check("Hud.drone_info on a ship with a hangar: mode, out, cap",
		info.has("mode") and info.has("out") and info.has("cap") and info["mode"] == HangarSystem.Mode.AUTO, str(info))
	var bare := Ship.new()
	_main.add_child(bare)
	bare.setup_ship(Blueprints.player(), 0)
	_check("Hud.drone_info on a ship without a hangar is empty", Hud.drone_info(bare).is_empty())
	bare.queue_free()
	_check("Hud.drone_info(null) is empty", Hud.drone_info(null).is_empty())
