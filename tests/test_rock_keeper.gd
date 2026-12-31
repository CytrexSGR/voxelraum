extends SceneTree
## The rocks of the lasting world (docs/plan-server.md, section 5, lane D): mined cells stay, an empty rock comes back,
## a drifted one returns, neighbours have a quota. No SharedWorld: the keeper is added and fed by the test.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_rock_keeper.gd

const FAR := Vector3(0, 0, 5000)

var _failed := 0
var _main: Main
var _keeper: RockKeeper
var _scratch := ""
var _cells: PackedByteArray   # the big rock as it was saved
var _hp: PackedFloat32Array
var _left := 0.0
var _full := 0.0


func _check(what: String, ok: Variant, detail := "") -> void:
	var good := ok as bool
	print("PASS " if good else "FAIL ", what, "" if detail == "" else ": " + detail)
	if not good:
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	_scratch = OS.get_user_data_dir().path_join("rock_keeper_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	var saved := await _test_mined_stays()
	await _test_load(saved)
	await _test_gone()
	await _test_return()
	await _test_worn_field()
	await _test_ship_near()
	await _test_drift()
	await _test_detached()
	await _test_refusals()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## A fresh home with a keeper on it; the player's ship stays where the game puts it unless `park` is true.
func _boot(saved: Array = [], away_s := 0.0, park := false) -> void:
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	_main.raid.process_mode = Node.PROCESS_MODE_DISABLED
	if park:
		_move_player(FAR)
	_keeper = RockKeeper.new()
	_keeper.name = "RockKeeper"
	_main.add_child(_keeper)
	_keeper.setup(_main, saved, away_s)


func _done() -> void:
	await MpBoot.free_main(_main)


func _frames(n := 10) -> void:
	for i in n:
		await physics_frame


func _move_player(at: Vector3) -> void:
	_main.player.global_position = at
	_main.player.linear_velocity = Vector3.ZERO
	_main.player.reset_physics_interpolation()


func _rock(i: int) -> VoxelBody:
	var r: Variant = _main.system.rocks[i]
	return r as VoxelBody if is_instance_valid(r) else null


func _ore_of(b: VoxelBody) -> int:
	return MineExec.ore_indices(b).size() if b != null else 0


func _strip_ore(i: int) -> void:
	var b := _rock(i)
	var cells: Array[Vector3i] = []
	for c in MineExec.ore_indices(b):
		cells.append(b.grid.coords(c))
	b.remove_cells(cells)


func _row(rows: Array, i: int) -> Dictionary:
	for r: Variant in rows:
		if int((r as Dictionary)["i"] as float) == i:
			return r as Dictionary
	return {}


func _test_mined_stays() -> Array:
	await _boot()
	var total := _ore_now()
	_check("fresh: nothing to save", _keeper.to_dict().is_empty(), str(_keeper.to_dict().size()))
	_check("fresh: the field is full", total > 0 and is_equal_approx(_keeper.ore_full(), total) and is_equal_approx(_keeper.ore_left(), total),
		"full %.0f left %.0f cells %d" % [_keeper.ore_full(), _keeper.ore_left(), total])
	var big := _main.big_asteroid
	var g := big.grid
	var cut: Array[Vector3i] = []
	for c in g.cells.size():
		if g.cells[c] != 0 and g.coords(c).x < g.sx / 2:
			cut.append(g.coords(c))
	big.remove_cells(cut)
	var ore := MineExec.ore_cell(big, big.global_position + Vector3(100, 0, 0))
	big.damage_sphere(big.cell_world(ore), 4.0, 5.0, 1.0, 1.0)
	await _frames()
	var saved := JSON.parse_string(JSON.stringify(_keeper.to_dict())) as Array
	_check("mined: one changed rock, the big one", saved.size() == 1 and not _row(saved, 0).is_empty(), str(saved.size()))
	_check("mined: less ore in the field", _keeper.ore_left() < total and is_equal_approx(_keeper.ore_left(), _ore_now()),
		"%.0f of %.0f" % [_keeper.ore_left(), _keeper.ore_full()])
	_cells = big.grid.cells.duplicate()
	_hp = big.grid.hp.duplicate()
	_left = _keeper.ore_left()
	_full = _keeper.ore_full()
	await _done()
	return saved


## Ore cells counted on the rocks themselves.
func _ore_now() -> int:
	var n := 0
	for i in _main.system.rocks.size():
		n += _ore_of(_rock(i))
	return n


func _test_load(saved: Array) -> void:
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	var fresh := _main.big_asteroid
	var fresh_id := fresh.get_instance_id()
	var n := _main.system.rocks.size()
	_check("load: a fresh boot brings the rock back whole", fresh.grid.cells != _cells)
	_keeper = RockKeeper.new()
	_main.add_child(_keeper)
	_keeper.setup(_main, saved, 0.0)
	await _frames()
	var big := _main.big_asteroid
	_check("load: a new body, not the living one set up again", big.get_instance_id() != fresh_id)
	_check("load: it stands where the old one stood in the list", _main.system.rocks.size() == n and _rock(0) == big)
	_check("load: mined cells stay mined, damage too", big.grid.cells == _cells and big.grid.hp == _hp,
		"%d cells" % big.grid.count)
	_check("load: the field holds what it held", is_equal_approx(_keeper.ore_left(), _left) and is_equal_approx(_keeper.ore_full(), _full),
		"%.0f/%.0f, saved %.0f/%.0f" % [_keeper.ore_left(), _keeper.ore_full(), _left, _full])
	_check("load: and it saves the same again", _keeper.to_dict().size() == 1)
	await _done()


func _test_gone() -> void:
	await _boot()
	var b := _rock(5)
	b.damage_sphere(b.to_global(b.center_of_mass), 100.0, 1.0e9, 1.0, 1.0)
	await _frames()
	_check("gone: damage to nothing frees the body", _rock(5) == null)
	_keeper.tick(1.0)
	var saved := JSON.parse_string(JSON.stringify(_keeper.to_dict())) as Array
	var row := _row(saved, 5)
	_check("gone: a rock mined to nothing is saved without a body", not row.is_empty() and not row.has("body"), str(row.keys()))
	await _done()
	await _boot(saved, 0.0, true)
	await _frames()
	_check("gone: it stays gone after a load", _rock(5) == null)
	_keeper.tick(1800.0)
	await _frames()
	_check("gone: and comes back when its time is up", _rock(5) != null and _ore_of(_rock(5)) > 0)
	await _done()


func _test_return() -> void:
	await _boot([], 0.0, true)
	var old := _rock(1)
	var old_id := old.get_instance_id()
	var cells := old.grid.cells.duplicate()
	var ore := _ore_of(old)
	var place := old.position
	_strip_ore(1)
	await _frames()
	var left := _keeper.ore_left()
	_keeper.tick(1.0)
	_check("return: an empty rock is not counted", is_equal_approx(left, _keeper.ore_full() - ore) and is_equal_approx(_keeper.ore_left(), left),
		"%.0f, full %.0f, rock %d" % [left, _keeper.ore_full(), ore])
	_keeper.tick(1100.0)
	_check("return: not before 20 minutes", _rock(1).get_instance_id() == old_id)
	_keeper.tick(100.0)
	await _frames()
	var now := _rock(1)
	_check("return: after 20 minutes it is a new body", now != null and now.get_instance_id() != old_id)
	_check("return: whole, at its place", now.grid.cells == cells and now.position.distance_to(place) < 0.1,
		"%d cells, %.1f m off" % [now.grid.count, now.position.distance_to(place)])
	_check("return: nothing left to save", _keeper.to_dict().is_empty() and is_equal_approx(_keeper.ore_left(), _keeper.ore_full()))
	_check("return: solid as before", now.use_trimesh and now.freeze)
	_strip_ore(0)
	await _frames()
	_keeper.tick(1800.0)
	await _frames()
	_check("return: the big rock stays main.big_asteroid", _main.big_asteroid == _rock(0) and _ore_of(_main.big_asteroid) > 0)
	await _done()


## Four hours of the world left five rocks at about a third each: the neighbours had stopped, and no rock was empty enough
## to come back (2026-12-25).
func _test_worn_field() -> void:
	await _boot([], 0.0, true)
	for i in _main.system.rocks.size():
		var b := _rock(i)
		var ore := MineExec.ore_indices(b)
		var cells: Array[Vector3i] = []
		for k in ore.size() * 7 / 10:
			cells.append(b.grid.coords(ore[k]))
		b.remove_cells(cells)
	await _frames()
	var r := Realm.new()
	r.id = "agent:worn"
	r.kind = "agent"
	_check("worn: a field worn down everywhere refuses the neighbours", _keeper.refusal(r) != "", _keeper.refusal(r))
	_keeper.tick(1200.0)
	_keeper.tick(1200.0)
	await _frames()
	_check("worn: it is whole again after 40 minutes", is_equal_approx(_keeper.ore_left(), _keeper.ore_full()),
		"%.0f of %.0f" % [_keeper.ore_left(), _keeper.ore_full()])
	_check("worn: and may be mined again", _keeper.refusal(r) == "", _keeper.refusal(r))
	await _done()


func _test_ship_near() -> void:
	await _boot()
	var from_station := _rock(2).global_position.distance_to(_main.station.global_position)
	_check("near: a docked ship is within 400 m of this rock", from_station < 400.0, "%.0f m" % from_station)
	var old_id := _rock(2).get_instance_id()
	var place := _rock(2).global_position
	_strip_ore(2)
	_move_player(place + Vector3(200, 0, 0))
	await _frames()
	_move_player(place + Vector3(200, 0, 0))
	_keeper.tick(1900.0)
	_check("near: not while a ship is within 400 m", _rock(2).get_instance_id() == old_id)
	_move_player(place + Vector3(15, 0, 0))
	_keeper.tick(2000.0)
	_check("near: never on top of a ship", _rock(2).get_instance_id() == old_id)
	_move_player(place + Vector3(200, 0, 0))
	_keeper.tick(1.0)
	await _frames()
	_check("near: after twice the time it comes back though a ship is in the field", _rock(2).get_instance_id() != old_id)
	await _done()


func _test_drift() -> void:
	await _boot([], 0.0, true)
	var i := _main.system.rocks.size() - 1
	var rock := _rock(i)
	var old_id := rock.get_instance_id()
	var place := rock.position
	var ore := _ore_of(rock)
	_check("drift: a small rock is loose and drifts", not rock.use_trimesh and rock.linear_velocity.length() > 0.0)
	rock.global_position = place + Vector3(500, 0, 0)
	_keeper.tick(2000.0)
	_check("drift: 500 m is still its place", _rock(i).get_instance_id() == old_id and is_equal_approx(_keeper.ore_left(), _keeper.ore_full()))
	rock.global_position = place + Vector3(700, 0, 0)
	_keeper.tick(1.0)
	_check("drift: past 600 m it counts as empty", is_equal_approx(_keeper.ore_left(), _keeper.ore_full() - ore),
		"%.0f of %.0f" % [_keeper.ore_left(), _keeper.ore_full()])
	_keeper.tick(1800.0)
	await _frames()
	var now := _rock(i)
	_check("drift: it is put back", now != null and now.get_instance_id() != old_id and now.position.distance_to(place) < 1.0,
		"%.1f m off" % (now.position.distance_to(place) if now != null else -1.0))
	_check("drift: and stays there", now.linear_velocity.length() < 0.01 and is_equal_approx(_keeper.ore_left(), _keeper.ore_full()))
	await _done()


## Away from home the home node is out of the tree: time counts, nothing is built into it.
func _test_detached() -> void:
	await _boot([], 0.0, true)
	var home := _rock(1).get_parent() as Node3D
	var old_id := _rock(1).get_instance_id()
	_strip_ore(1)
	await _frames()
	var host := home.get_parent()
	host.remove_child(home)
	_keeper.tick(1800.0)
	_check("away: nothing is made while home is out of the tree", _rock(1).get_instance_id() == old_id)
	_check("away: the empty rock is still saved", (_row(_keeper.to_dict(), 1).get("empty_t", -1.0) as float) >= 1800.0)
	host.add_child(home)
	_keeper.tick(1.0)
	await _frames()
	_check("away: it is made when he is back", _rock(1).get_instance_id() != old_id and _ore_of(_rock(1)) > 0)
	await _done()


func _test_refusals() -> void:
	await _boot()
	_strip_ore(1)
	await _frames()
	_keeper.tick(100.0)
	var saved := JSON.parse_string(JSON.stringify(_keeper.to_dict())) as Array
	var store := _main.station.storage
	var bot := Realm.new()
	bot.id = "agent:mirre"
	bot.kind = "bot"
	var him := Realm.new()
	him.id = "local"
	_check("refusal: a neighbour may mine a full field", _keeper.refusal(bot) == "", _keeper.refusal(bot))
	store[Economy.STEEL] = 2000.0
	store[Economy.IRON_ORE] = 1999.0
	_check("store: room below 3000 steel and half the iron", _keeper.refusal(bot) == "", _keeper.refusal(bot))
	store[Economy.IRON_ORE] = 2000.0
	_check("store: full refuses with a reason", "store" in _keeper.refusal(bot).to_lower(), _keeper.refusal(bot))
	_check("store: he has no limit", _keeper.refusal(him) == "")
	store[Economy.STEEL] = 0.0
	store[Economy.IRON_ORE] = 0.0
	_check("quota: 50 left at first", is_equal_approx(_keeper.quota_left(bot), 50.0), str(_keeper.quota_left(bot)))
	_keeper.note_mined(bot, 49.0)
	_check("quota: one unit left", _keeper.refusal(bot) == "" and is_equal_approx(_keeper.quota_left(bot), 1.0))
	_keeper.note_mined(bot, 1.0)
	_check("quota: 50 in 200 s, then a reason with the wait", "4 min" in _keeper.refusal(bot)
		and is_zero_approx(_keeper.quota_left(bot)), _keeper.refusal(bot))
	_keeper.note_mined(him, 5000.0)
	_check("quota: he has no limit", _keeper.refusal(him) == "" and _keeper.quota_left(him) < 0.0)
	_main.state.world_time += 170.0
	_check("quota: half a minute to go", "1 min" in _keeper.refusal(bot), _keeper.refusal(bot))
	_main.state.world_time += 30.0
	_check("quota: a new window after 200 s", _keeper.refusal(bot) == "" and is_equal_approx(_keeper.quota_left(bot), 50.0),
		_keeper.refusal(bot))
	_keeper.note_mined(bot, 50.0)
	_main.state.world_time -= 1000.0
	_check("quota: a clock set back holds nothing", is_equal_approx(_keeper.quota_left(bot), 50.0))
	_main.state.world_time += 1000.0
	var look := _keeper.ore_rock(0)
	_check("a rock to look at has ore", look != null and RockKeeper._ore_in(look) > 0.0 and _main.system.rocks.has(look))
	_check("and the next pick is another", _keeper.ore_rock(1) != look and _keeper.ore_rock(1) != null)
	for i in _main.system.rocks.size():
		if _keeper.ore_left() >= _keeper.ore_full() * 0.333:
			_strip_ore(i)
			await _frames(2)
	_check("floor: under a third of the field, a reason", "field" in _keeper.refusal(bot).to_lower(),
		"%s (%.0f of %.0f)" % [_keeper.refusal(bot), _keeper.ore_left(), _keeper.ore_full()])
	_check("floor: he has no limit", _keeper.refusal(him) == "")
	await _done()
	await _boot(saved, -100000.0, true)
	_check("clock: set back, nothing grows", is_equal_approx((_row(_keeper.to_dict(), 1).get("empty_t", -1.0) as float), 100.0), str(_row(_keeper.to_dict(), 1).get("empty_t")))
	await _done()
	await _boot(saved, 1099.0)
	_check("clock: time away counts, but 1199 s are not 20 minutes", not _row(_keeper.to_dict(), 1).is_empty())
	await _done()
	# His ship is at its start, inside 400 m: nobody saw the world sleep, so the rock is whole on entry.
	await _boot(saved, 1100.0)
	_check("clock: after 20 minutes away it is whole on entry", _keeper.to_dict().is_empty() and _ore_of(_rock(1)) > 0)
	await _done()
