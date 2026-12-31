extends SceneTree
## Fix wave 1, lane A: every ship is seen. `SystemSpace.ships()` is the one list behind the beams, the HUD markers and
## the radar. Real Main scene, headless. Run (scratch save folder, never the real one):
## XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_ship_list.gd

const DIR := "/tmp/voxelraum_test_ship_list/"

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
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	DirAccess.make_dir_recursive_absolute(DIR)
	SaveGame.dir_override = DIR
	await _test_one_list()
	await _test_siege()
	await _test_npc_turrets()
	await _test_frame_walk()
	await _test_reused_addresses()
	await _test_frozen()
	await _test_raid_hint()
	await _end()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------

func _boot() -> Main:
	await _end()
	Main.boot_state = GameState.new_game(1)
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await _ticks(4)
	_main.traffic.set_process(false)
	return _main


func _end() -> void:
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
		_main = null
		await process_frame
		await process_frame


func _ticks(n: int) -> void:
	for i in n:
		await physics_frame


## A ship of the current system near the player, held still.
func _ship(k: int, faction := "pirates", team := Teams.PIRATES) -> Ship:
	var at := _main.player.global_position + Vector3(40.0 * float(k) - 160.0, 60.0, -250.0)
	var s := _main.spawn_ship_here(Blueprints.pirate(), team, Transform3D(Basis.IDENTITY, at))
	s.faction_id = faction
	s.freeze = true
	return s


## One ship of each source the game has: {source name: ship}.
func _one_of_each() -> Dictionary:
	var out := {}
	var pirate := _ship(0)
	_main.system.pirates().append(pirate)
	out["pirate"] = pirate
	var trader := _ship(1, "", Teams.PLAYER)
	_main.traffic._ship_slots[-1] = {"ship": trader}
	out["traffic"] = trader
	var fighter := _ship(2, "cranefolk", Teams.PLAYER)
	_main.live._units.append({"ship": fighter, "side": "defender", "state": "alive"})
	out["battle"] = fighter
	_main.raid.spawn_pos = _main.station.global_position + Vector3(0, 0, -700)
	_main.raid._spawn_wave()
	out["raider"] = _main.raid.raiders()[0]
	_main.raid._attack = {"faction": "cranefolk", "force": {"fighter": 1}, "event": 1}
	_main.raid._spawn_siege()
	out["siege"] = _main.raid.attack_ships()[0]
	var mate := _ship(3, "", Teams.PLAYER)
	_main.seats.add_seat("agent:t", PlayerSession.Kind.AGENT, "t")
	_main.seats.set_ship("agent:t", mate)
	out["seat"] = mate
	var shuttle := _ship(4, "", Teams.PLAYER)
	_main.escape.shuttle = shuttle
	out["shuttle"] = shuttle
	var followed := _ship(5)
	_main.pirate = followed
	out["followed"] = followed
	return out


func _radar_keys() -> Dictionary:
	_main.scan.dirty = true
	var keys := {}
	for it in _main.scan.items(_main, 0.0):
		keys[it["key"] as String] = true
	return keys


func _missing(list: Array[Ship], want: Dictionary, skip: Array[String]) -> Array[String]:
	var out: Array[String] = []
	for name: String in want:
		if not skip.has(name) and list.count(want[name] as Ship) != 1:
			out.append("%s x%d" % [name, list.count(want[name] as Ship)])
	return out


# --- A1 / A2 ---------------------------------------------------------------------------------

func _test_one_list() -> void:
	await _boot()
	var want := _one_of_each()
	await _ticks(2)
	await process_frame
	var list := _main.system.ships()
	var gone := _missing(list, want, ["player"])
	_check("list: one ship of each source, each once", gone.is_empty(), str(gone))
	_check("list: the player's ship once", list.count(_main.player) == 1, str(list.count(_main.player)))
	var hud := Sensors.hud_ships(_main, _main.player.global_position, _main.pirate, _main.player, Sensors.range_of(_main.player))
	gone = _missing(hud, want, ["followed"])   # the followed raider has its own HUD arrow
	_check("hud: a marker for every ship", gone.is_empty(), str(gone))
	var keys := _radar_keys()
	gone.clear()
	for name: String in want:
		if not keys.has("ship:%d" % (want[name] as Ship).get_instance_id()):
			gone.append(name)
	_check("radar: a blip for every ship", gone.is_empty(), str(gone))
	gone.clear()
	for name: String in want:
		if not _main._beams.has((want[name] as Ship).get_instance_id()):
			gone.append(name)
	_check("beams: a pool for every ship", gone.is_empty(), str(gone))

	# A ship of the followed lists freed the hard way, with nothing told.
	var lost_pirate := want["pirate"] as Ship
	var lost_trader := want["traffic"] as Ship
	lost_pirate.free()
	lost_trader.free()
	want.erase("pirate")
	want.erase("traffic")
	await _ticks(2)
	await process_frame
	list = _main.system.ships()
	_check("freed: the list holds only living entries", list.all(func(s: Variant) -> bool: return is_instance_valid(s)) \
			and _missing(list, want, []).is_empty(), str(list))
	var raw: Array = _main.system.pirates()
	_check("freed: pirates() never returns one", raw.all(func(s: Variant) -> bool: return is_instance_valid(s)), str(raw))
	var hud_after := Sensors.hud_ships(_main, _main.player.global_position, _main.pirate, _main.player, Sensors.range_of(_main.player))
	_check("freed: the HUD keeps the others", _missing(hud_after, want, ["followed"]).is_empty(), str(hud_after))
	keys = _radar_keys()
	_check("freed: the radar keeps the others", keys.has("ship:%d" % (want["battle"] as Ship).get_instance_id()), str(keys.keys()))
	var seen_by_seat := Sensors.ships_in_system(_main.player)
	_check("freed: a seat sees the others", _missing(seen_by_seat, want, []).is_empty(), str(seen_by_seat))


# --- A3 --------------------------------------------------------------------------------------

## True when `sig` of a ship calls `method` of the game.
func _wired(sig: Signal, method: String) -> bool:
	for c: Dictionary in sig.get_connections():
		var call := c["callable"] as Callable
		if call.get_object() == _main and call.get_method() == method:
			return true
	return false


func _test_siege() -> void:
	await _boot()
	var destroyed: Array[Node] = []
	_main.events.ship_destroyed.connect(func(_sys: int, ship: Node, _killer: Node) -> void: destroyed.append(ship))
	_main.raid._attack = {"faction": "cranefolk", "force": {"fighter": 2}, "event": 1}
	_main.raid._spawn_siege()
	while _main.raid.arriving() > 0:
		_main.raid._arrive(1.0)  # they jump in one by one
	var siege := _main.raid.attack_ships()
	_check("siege: two ships spawned", siege.size() == 2, str(siege.size()))
	_check("siege: died is wired", siege.all(func(s: Ship) -> bool: return _wired(s.died, "_on_ship_died")))
	_check("siege: the mode switch is wired", siege.all(func(s: Ship) -> bool: return _wired(s.mode_switch_started, "_on_mode_switch")))
	_check("siege: the warning names the attacker", _main.hud._warn_text == "Cranefolk ships are attacking the station" \
			and _main.hud._t < _main.hud._warn_until, _main.hud._warn_text)
	var first := siege[0]
	first.died.emit()
	_check("siege: a kill is reported", destroyed.has(first), str(destroyed))


# --- A4 --------------------------------------------------------------------------------------

## True while any mesh of the beam pool of `key` shows.
func _shown(key: Object) -> bool:
	for mi: MeshInstance3D in (_main._beams.get(key.get_instance_id(), []) as Array):
		if mi.visible:
			return true
	return false


func _visible_beams() -> int:
	var n := 0
	for c in _main._beam_root.get_children():
		if (c as MeshInstance3D).visible:
			n += 1
	return n


## Gives the TurretSystem of `body` one shot in flight and draws a frame; false without a TurretSystem.
func _shoot(body: VoxelBody) -> bool:
	var ts := body.get_node_or_null("TurretSystem") as TurretSystem
	if ts == null:
		return false
	ts.beams.clear()
	ts.beams.append({"from": Vector3.ZERO, "to": body.global_position + Vector3(0, 0, 100), "hit": false})
	_main._process(0.0)
	return true


## `Main._process` builds the ship list once for beams, impacts and sound: each of the three still sees another ship.
func _test_frame_walk() -> void:
	await _boot()
	var s := _ship(2)
	_main.system.pirates().append(s)
	s.mode = Ship.Mode.COMBAT
	var to := _main.player.global_position
	s.beams.assign([{"from": Vector3.ZERO, "to": to, "hit": true, "normal": Vector3.UP, "target": _main.player}])
	_main._process(0.0)
	_check("frame: another ship's beam is drawn", _shown(s))
	_check("frame: its impact is seen", _main._spark_t.has(s.get_instance_id()))
	_check("frame: it is heard", (_main.sfx._loop_target.get("laser_combat", 0.0) as float) > 0.0, str(_main.sfx._loop_target))
	_check("frame: its burn crackles", (_main.sfx._loop_target.get("laser_sizzle", 0.0) as float) > 0.0, str(_main.sfx._loop_target))


func _test_npc_turrets() -> void:
	await _boot()
	var at := _main.player.global_position + Vector3(0, 80, -300)
	var team := Teams.of_faction("cranefolk")
	var warship := Fleet.spawn(_main.system, Fleet.blueprint("corvette", "cranefolk", 1), team, "cranefolk", Transform3D(Basis.IDENTITY, at))
	warship.freeze = true
	_main.system.pirates().append(warship)
	var before := _visible_beams()
	_check("turrets: the corvette has turrets", _shoot(warship))
	# Beam, core and muzzle.
	_check("turrets: an NPC ship's turret shot is drawn", _visible_beams() == before + 3, "%d -> %d" % [before, _visible_beams()])
	var ts := warship.get_node("TurretSystem") as TurretSystem
	ts.beams.clear()
	_main._process(0.0)
	_check("turrets: the drawn shot goes away", _visible_beams() == before and not _shown(ts), str(_visible_beams()))

	# The home system has no NPC station of its own: a nest, built as the system builds one.
	var nest := NpcStation.new()
	_main.system.add_child(nest)
	nest.setup_npc({"id": "t", "kind": NpcStation.Kind.NEST, "faction": "pirates", "pos": at + Vector3(300, 0, 0), "yaw": 0.0,
			"seed": 5, "size": 0}, StationComposer.compose(NpcStation.Kind.NEST, "pirates", 5, 0))
	_main.system.npc_stations().append(nest)
	_check("turrets: the nest has turrets", _shoot(nest))
	_check("turrets: a nest's turret shot is drawn", _shown(nest.get_node("TurretSystem")))

	# The body goes: its pools go with it.
	var meshes := _main._beam_root.get_child_count()
	warship.free()
	_main._prune_beam_pools()
	await process_frame
	_check("turrets: a freed ship's turret pools are freed", _main._beam_root.get_child_count() <= meshes - 4 * Main.BEAM_POOL, \
			"%d -> %d" % [meshes, _main._beam_root.get_child_count()])


## Bodies that die one after the other get the same memory address. Freed objects at one address are equal as dictionary
## keys: a walk over pools keyed by the object never ended and the game froze.
func _test_reused_addresses() -> void:
	await _boot()
	var before := _main._beams.size()
	for i in 40:
		var body := Node.new()
		_main._beam_pool(body, 0)
		body.free()
	_main._hide_undrawn_beams()
	_check("beams: the walk over pools of dead bodies ends", _main._beams.size() == before + 40, str(_main._beams.size() - before))
	_main._prune_beam_pools()
	_check("beams: every pool of a dead body is freed", _main._beams.size() == before, str(_main._beams.size() - before))


# --- A6 --------------------------------------------------------------------------------------

func _test_frozen() -> void:
	await _boot()
	var ship := _ship(0)
	_main.system.pirates().append(ship)
	ship.beams.append({"from": Vector3.ZERO, "to": ship.global_position + Vector3(0, 0, 100), "hit": false})
	_main._process(0.0)
	_check("frozen: the ship's beam is drawn", _shown(ship))
	_main.system.remove_child(ship)
	_main._process(0.0)
	_check("frozen: no beam stays when the ship leaves the tree", not _shown(ship))
	ship.free()

	_main.turrets.beams.clear()
	_main.turrets.beams.append({"from": Vector3.ZERO, "to": _main.station.global_position + Vector3(0, 0, 200), "hit": false})
	_main._process(0.0)
	_check("frozen: the station's shot is drawn", _shown(_main.station) and _shown(_main.turrets) and _shown(_main._beam_root))
	# Away from home, as a boot into another system does it.
	var gal := _main.state.galaxy
	_main.state.current_system = gal.other_end(gal.links_of(gal.home_id)[0], gal.home_id)
	_main._boot_away()
	_main._process(0.0)
	_check("frozen: home is gone from the tree", not _main.station.is_inside_tree())
	_check("frozen: no beam mesh stays behind", _visible_beams() == 0, "%d visible" % _visible_beams())


# --- A7 --------------------------------------------------------------------------------------

func _test_raid_hint() -> void:
	await _boot()
	_main._on_raid_warning(0, 1, 30.0)
	var queued := _main.hud.hints._queue.map(func(h: Dictionary) -> String: return h["text"] as String)
	queued.append(_main.hud.hints.current_text())
	var want := "Raid incoming: turrets defend the station. Build more turrets in build mode (B)."
	_check("hint: the raid warning says how to build turrets", queued.has(want), str(queued))
	var keys := InputMap.action_get_events("build_toggle").map(func(e: InputEvent) -> String: return (e as InputEventKey).as_text_physical_keycode())
	_check("hint: B is the build key", keys.has("B"), str(keys))

