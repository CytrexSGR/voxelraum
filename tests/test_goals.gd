extends SceneTree
## The "Next:" line of a new game (src/ui/goals.gd): one step after the other, done steps stay done, a player who is
## already further sees nothing. Real Main scene.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_goals.gd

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
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var scratch := OS.get_user_data_dir().path_join("goal_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	_main = await MpBoot.boot(self, 1, "home", scratch)
	_main.raid.process_mode = Node.PROCESS_MODE_DISABLED
	await _test_first_rock()
	await _test_steps()
	_test_further()
	_test_creative()
	_test_save()
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame
		await process_frame


func _line() -> String:
	return Goals.next_line(_main)


## A rock with ore stands in the crosshair of a new game, 90 to 130 m out, clear of the station: the home layout does
## not hang on the seed of the game. The ship of a new game starts closer to the big rock than any other.
func _test_first_rock() -> void:
	_check("another game starts where it did", _main.player.global_position.distance_to(Main.PLAYER_START) < 1.0,
			str(_main.player.global_position))
	await MpBoot.free_main(_main)
	for seed_value: int in [1, 7]:
		var m := await _boot_new(seed_value)
		await _check_rock(m, "new game, seed %d" % seed_value)
		await MpBoot.free_main(m)
	_main = await MpBoot.boot(self, 1, "home", OS.get_user_data_dir().path_join("goal_saves"))
	_main.raid.process_mode = Node.PROCESS_MODE_DISABLED


## A game started the way the title screen starts one (`FirstGrace.new_game`), in the real Main scene.
func _boot_new(seed_value: int) -> Main:
	StartScreen.shown = true
	Main.boot_state = FirstGrace.new_game(seed_value)
	SaveGame.dir_override = OS.get_user_data_dir().path_join("goal_saves_new_%d" % seed_value)
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await _frames(2)
	m.raid.process_mode = Node.PROCESS_MODE_DISABLED
	return m


func _check_rock(m: Main, tag: String) -> void:
	await _frames(10)
	var p := m.player
	_check("%s: the title's camera is clear of the ship" % tag, Main.TITLE_VIEW.distance_to(Main.FIRST_START) > p.built_m * 0.5 + 2.0, str(p.built_m))
	var muzzle := p.laser_muzzle_world(0)
	var dir := (p.aim_point - muzzle).normalized()
	var query := PhysicsRayQueryParameters3D.create(muzzle, muzzle + dir * 600.0)
	query.exclude = [p.get_rid()]
	var hit := p.get_world_3d().direct_space_state.intersect_ray(query)
	var rock: VoxelBody = null
	if not hit.is_empty() and m.system.rocks.has(hit["collider"]):
		rock = hit["collider"] as VoxelBody
	_check("%s: a rock is in the crosshair at the start" % tag, rock != null)
	if rock == null:
		return
	var d := muzzle.distance_to(hit["position"] as Vector3)
	_check("%s: 90 to 130 m out" % tag, d >= 90.0 and d <= 130.0, "%.0f m" % d)
	# A shot along the edge eats through in a moment and reaches whatever is behind, out of range.
	var depth := 0.0
	for i in 60:
		var at := rock.world_to_cell(muzzle + dir * (d + 0.25 + i * 0.5))
		if rock.grid.get_at(at.x, at.y, at.z) != 0:
			depth += 0.5
	_check("%s: the crosshair is well on it, not on its edge" % tag, depth >= 10.0, "%.1f m of rock under it" % depth)
	var ores := 0
	var radius := 0.0
	var centre := rock.com_world()
	for c in _solid_cells(rock):
		radius = maxf(radius, rock.cell_center_world(c).distance_to(centre))
		if Blocks.is_ore(rock.grid.get_at(c.x, c.y, c.z)):
			ores += 1
	_check("%s: it carries ore" % tag, ores >= 20, "%d ore cells" % ores)
	var nearest := INF
	for c in _solid_cells(rock):
		nearest = minf(nearest, rock.cell_center_world(c).distance_to(p.global_position))
	_check("%s: the ship starts well clear of it" % tag, nearest >= 80.0, "nearest cell %.0f m" % nearest)
	var reach := m.station.dock_range(p)
	var from_station := centre.distance_to(m.station.com_world())
	_check("%s: it lies beyond the reach that unloads" % tag, from_station - radius > reach,
			"centre %.1f m, radius %.1f m, reach %.1f m" % [from_station, radius, reach])
	_check("%s: the ship starts out of that reach too" % tag, not m.station.in_dock_range(p),
			"%.1f m from the station" % p.centre_world().distance_to(m.station.com_world()))
	var free := true
	for other: VoxelBody in m.system.rocks:
		if other != rock and is_instance_valid(other) and other.com_world().distance_to(centre) < radius + 8.0:
			free = false
	_check("%s: no other rock sits in it" % tag, free)


func _solid_cells(b: VoxelBody) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for z in b.grid.sz:
		for y in b.grid.sy:
			for x in b.grid.sx:
				if b.grid.get_at(x, y, z) != 0:
					out.append(Vector3i(x, y, z))
	return out


func _test_steps() -> void:
	_main.docked_at = ""
	_check("new game: mine first", _line().begins_with("Next: Mine"), _line())
	_check("the line names the key", not _line().contains("{"), _line())
	_main.player.cargo[Blocks.IRON] = 5.0
	_check("ore aboard: bring it home", _line().contains("station"), _line())
	_main.player.cargo.clear()
	_check("away from the station with an empty hold: still the same", _main.state.goal_step == 1, str(_main.state.goal_step))
	_main.docked_at = "home"
	_check("unloaded at home: build a turret", _line().contains("build") or _line().contains("turret"), _line())
	_check("and what it does", _line().contains("turret") and _line().contains("pirates"), _line())
	# Docked: in reach of the station, so build mode opens on it.
	_main.player.global_position = _main.station.com_world() + Vector3(0.0, 0.0, 45.0)
	_main.player.reset_physics_interpolation()
	await _frames(2)
	_main.build.enter()
	await _frames(3)
	_check("build mode opened: the turret is in hand", _main.build.selected_block() == Blocks.TURRET, _main.build.block_label(_main.build.selected_block()))
	_check("and it says what it does", _main.build.message.contains("fires at pirates"), _main.build.message)
	_check("looking is not building", _line().contains("turret"), _line())
	var turrets := _main.turrets.turret_count()
	_check("the storage holds what it takes", _place_turret(), _main.build.message)
	await _frames(3)
	_check("placed: the message says what it does", _main.build.message.contains("fires at pirates by itself"), _main.build.message)
	_check("placed: one more turret on the station", _main.turrets.turret_count() == turrets + 1, str(_main.turrets.turret_count()))
	_check("turret placed: load goods at home", _line().contains("load goods") and _line().contains("Market"), _line())
	_check("the trade line names the key", not _line().contains("{"), _line())
	_main.build.leave()
	await _frames(3)
	_main.player.goods["steel"] = 5.0
	_check("goods aboard: follow the route and sell", _line().contains("sell") and _line().contains("gate"), _line())
	_main.player.goods.clear()
	_log_trade(-5.0)
	_check("bought but not sold: still the sale", _line().contains("sell"), _line())
	_log_trade(5.0)
	_check("a sale logged: upgrade the shipyard", _line().contains("shipyard"), _line())
	_main.station.shipyard_level = 2
	_check("shipyard up: a mission at a faction outpost", _line().contains("mission") and _line().contains("faction outpost"), _line())
	_check("the mission line names the key", not _line().contains("{"), _line())
	_main.state.mission_seq = 1
	_main.state.missions.append({"id": 1})
	_check("a mission taken: what pays near him", _line().contains("see what pays near you") and not _line().contains("{"), _line())
	_main.state.counters[LeadsPage.SEEN_KEY] = 1
	_check("the page was open: nothing left", _line() == "", _line())
	_main.state.missions.clear()
	_check("the mission is over: nothing comes back", _line() == "", _line())
	_reset_progress()
	# A route set or a trade of any kind also ends the loading step.
	_main.state.goal_step = 3
	_main.state.route_target = _main.state.current_system + 1
	_check("a route set: the loading step is done", _line().contains("sell"), _line())
	var fly := InputSetup.expand("{fly_there}: fly there")
	_check("with a route the line names the key that flies it", _line().contains(fly), _line())
	_main.state.goal_step = 5
	var home := InputSetup.expand("{fly_there}: fly home")
	_main.docked_at = ""
	_check("a step at home while a route leads elsewhere: no key, it would fly away from there", _line().contains("shipyard")
			and not _line().contains(fly) and not _line().contains(home), _line())
	_main.state.route_target = -1
	_check("a step at home, no target: the key that flies home", _line().contains(home), _line())
	_main.docked_at = "home"
	_check("at home already: no key", not _line().contains(home), _line())
	_main.docked_at = ""
	_main.state.goal_step = 4
	_main.state.route_target = _main.state.current_system
	_check("a route to where he is: nothing to fly", not _line().contains(fly), _line())
	_main.state.route_target = -1
	_check("without a route: no such key", not _line().contains(fly), _line())
	var buyer := "s%d_0" % _main.state.current_system
	Trade.set_run(_main.state, "steel", "s999_0", buyer)
	_check("the run ends in this system: dock and sell, with the key", _line().contains("Dock at the buyer") and _line().contains(fly), _line())
	_main.state.trade_run = {}
	_main.state.goal_step = 3
	_log_trade(-1.0)
	_check("a purchase logged: the loading step is done", _line().contains("sell"), _line())
	_reset_progress()
	var was := Tuning.g().econ_enabled
	Tuning.g().econ_enabled = false
	_main.state.goal_step = 3
	_check("economy off: the trade steps are skipped", _line().contains("shipyard"), _line())
	_main.state.goal_step = 0
	_check("economy off: skipped trade steps are no progress", _line().begins_with("Next: Mine"), _line())
	Tuning.g().econ_enabled = was


## A click on the first free face of the station's top, with what is in hand.
func _place_turret() -> bool:
	var g := _main.station.grid
	_main.build.place_normal = Vector3i.UP
	for y in range(g.sy - 1, -1, -1):
		for z in g.sz:
			for x in g.sx:
				if g.get_at(x, y, z) == 0 and _main.station.can_place(Vector3i(x, y, z)) \
						and _main.build.place_at(Vector3i(x, y, z)) > 0:
					return true
	return false


func _log_trade(units: float) -> void:
	_main.state.trade_log.append({"t": 0.0, "station": "s1_0", "item": "steel", "units": units, "credits": 10})


func _reset_progress() -> void:
	_main.state.counters.erase(Goals.TURRET_KEY)
	_main.state.counters.erase(LeadsPage.SEEN_KEY)
	_main.station.shipyard_level = 1
	_main.state.visited.resize(1)
	_main.state.mission_seq = 0
	_main.state.contracts_done.clear()
	_main.state.trade_log.clear()
	_main.state.route_target = -1


## A game that is already far (a save from before the line): no first steps.
func _test_further() -> void:
	_main.state.goal_step = 0
	_main.docked_at = ""
	_main.state.contracts_done["x"] = 1.0
	_check("further: the basics are skipped", _line().contains("load goods"), _line())
	_reset_progress()
	_main.state.goal_step = 0
	_main.state.visited.append(_main.state.current_system + 1)
	_check("another system seen: the basics are skipped", _line().contains("load goods"), _line())
	_reset_progress()
	# A route or freight aboard is nothing lasting.
	_main.state.goal_step = 0
	_main.state.route_target = _main.state.current_system + 1
	_check("a route alone does not skip the basics", _line().begins_with("Next: Mine"), _line())
	_reset_progress()
	# Finished missions leave no record but the count (`mission_seq`).
	_main.state.goal_step = 0
	_main.station.shipyard_level = 3
	_log_trade(5.0)
	_main.state.mission_seq = 2
	_check("far, missions done long ago: only the opportunities", _line().contains("pays near you"), _line())
	_main.state.counters[LeadsPage.SEEN_KEY] = 1
	_check("far and seen them: nothing", _line() == "", _line())
	_main.state.goal_step = 0
	_main.state.mission_seq = 0
	_check("far, never took a mission: only that step", _line().contains("mission"), _line())
	_reset_progress()


func _test_creative() -> void:
	_main.state.goal_step = 0
	_main.state.creative = true
	_check("creative: no line", _line() == "", _line())
	_main.state.creative = false


func _test_save() -> void:
	_main.state.goal_step = 3
	var back := GameState.from_dict(_main.state.to_dict())
	_check("the steps done are saved", back.goal_step == 3, str(back.goal_step))
	var d := _main.state.to_dict()
	d.erase("goal_step")
	_check("a save without them starts at the first", GameState.from_dict(d).goal_step == 0)
