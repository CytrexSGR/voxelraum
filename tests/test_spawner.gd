extends SceneTree
## Creative mode's spawn menu (docs/plan-creative.md, "Spawn menu"): `Spawner` puts ships, stations, rocks and crates
## into the current system and takes them out again, `SpawnMenu` is the panel on F2.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_spawner.gd

var _failed := 0
var _main: Main
var _scratch := ""
## Hits counted by the battle test: [source team is the hostile one, target team] per hit.
var _hostile_hits := 0
var _friendly_hits := 0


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
	_scratch = OS.get_user_data_dir().path_join("spawner_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	BlueprintStore.dir_override = _scratch.path_join("blueprints")
	DirAccess.make_dir_recursive_absolute(BlueprintStore.dir_override)
	for f in DirAccess.get_files_at(BlueprintStore.dir_override):
		DirAccess.remove_absolute(BlueprintStore.dir_override.path_join(f))

	await _boot(false)
	await _test_campaign_has_no_menu()
	await MpBoot.free_main(_main)

	await _boot(true)
	await _test_menu_opens_and_closes()
	await _test_prepared_off_the_frame()
	await _test_kinds_appear_at_free_places()
	await _test_sides()
	await _test_dummies_stay_still()
	await _test_own_designs()
	await _test_many()
	await _test_remove_all()
	await _test_switches_and_buttons()
	await _test_jump_clears()
	await _test_battle()
	await MpBoot.free_main(_main)
	BlueprintStore.dir_override = ""
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _boot(creative: bool) -> void:
	StartScreen.shown = true
	var st := MpScenario.new_state(1, "home")
	st.creative = creative
	Main.boot_state = st
	SaveGame.dir_override = _scratch
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	for i in 4:
		await physics_frame
	# This suite counts what the menu spawns: no home traffic beside it.
	_main.traffic.clear()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _press(code: Key) -> void:
	for down: bool in [true, false]:
		var ev := InputEventKey.new()
		ev.physical_keycode = code
		ev.keycode = code
		ev.pressed = down
		root.push_input(ev)
		await process_frame


func _spawner() -> Spawner:
	return _main.spawner


func _menu() -> SpawnMenu:
	return _main.spawn_menu


# --- helpers ----------------------------------------------------------------------------------

## [centre, radius] of the box around a body's grid, computed here on its own (not by the code under test).
func _ball(b: VoxelBody) -> Array:
	var size := Vector3(b.grid.sx, b.grid.sy, b.grid.sz) * b.voxel_size
	return [b.global_transform * (b.origin_offset + size * 0.5), size.length() * 0.5]


## Every body in the world a new thing must not be inside: ships, rocks, stations, gates' grids, the home station.
func _bodies() -> Array[VoxelBody]:
	var out: Array[VoxelBody] = []
	for n in _main.system.get_children():
		var b := n as VoxelBody
		if b != null and b.grid != null and not b.is_queued_for_deletion():
			out.append(b)
	if not out.has(_main.station):
		out.append(_main.station)
	if not out.has(_main.player):
		out.append(_main.player)
	return out


func _overlaps(a: VoxelBody) -> String:
	var mine := _ball(a)
	for b in _bodies():
		if b == a or b.is_debris:
			continue
		var other := _ball(b)
		var d := (mine[0] as Vector3).distance_to(other[0] as Vector3)
		if d < (mine[1] as float) + (other[1] as float):
			return "%s is inside %s (%.0f m apart)" % [a.name, b.name, d]
	return ""


func _ahead(b: VoxelBody) -> String:
	var cam := _main.get_viewport().get_camera_3d()
	var mine := _ball(b)
	var rel := (mine[0] as Vector3) - cam.global_position
	if rel.dot(-cam.global_basis.z) <= 0.0:
		return "behind the camera"
	if rel.length() < 250.0 + (mine[1] as float) - 2.0:
		return "only %.0f m away (radius %.0f)" % [rel.length(), mine[1] as float]
	return ""


## Shoots a slice out of the middle of a ship, so that a piece breaks off.
func _cut_in_two(s: Ship) -> void:
	var g := s.grid
	for x in range(0, g.sx, 2):
		for y in range(0, g.sy, 2):
			var cell := Vector3(x, y, g.sz >> 1) + Vector3(0.5, 0.5, 0.5)
			s.damage_sphere(s.to_global(s.origin_offset + cell * s.voxel_size), 1.5, 1.0e6, 1.0, 1.0, _main.player)


func _spawned_ships() -> Array[Ship]:
	return _spawner().ships()


## Until everything ordered has appeared: the hulls are built on workers.
func _arrived() -> void:
	var until := Time.get_ticks_msec() + 120000
	while not _spawner()._queue.is_empty() and Time.get_ticks_msec() < until:
		await process_frame
	await _frames(2)


func _loot_count() -> int:
	return get_nodes_in_group("loot").size()


# --- tests ------------------------------------------------------------------------------------

func _test_campaign_has_no_menu() -> void:
	_check("campaign: F2 is an action", InputMap.has_action("spawn_menu"))
	await _press(KEY_F2)
	_check("campaign: F2 opens nothing", not UiModal.is_open(), str(UiModal.top()))
	_check("campaign: there is no spawner", _main.spawner == null and _main.spawn_menu == null)


func _test_menu_opens_and_closes() -> void:
	_check("creative: spawner and menu exist", _spawner() != null and _menu() != null)
	await _press(KEY_F2)
	_check("menu: F2 opens it", _menu().visible and UiModal.top() == _menu())
	var t0 := _main.state.world_time
	await _frames(10)
	_check("menu: the game keeps running behind it", _main.state.world_time > t0 and not paused)
	await _press(KEY_F2)
	_check("menu: F2 closes it", not _menu().visible and not UiModal.is_open())
	await _press(KEY_F2)
	await _press(KEY_ESCAPE)
	_check("menu: Esc closes it", not _menu().visible and not UiModal.is_open())
	_check("menu: that Esc opens no pause screen", not paused)
	_main.player.global_position = _main.station.com_world() + Vector3(0.0, 0.0, _main.station.dock_range() - 5.0)
	_main.player.linear_velocity = Vector3.ZERO
	await _frames(2)
	_check("menu: build mode starts", _main.build.enter())
	await _press(KEY_F2)
	_check("menu: F2 opens it in build mode", _menu().visible)
	await _press(KEY_ESCAPE)
	_check("menu: Esc closes it and build mode stays", not _menu().visible and _main.build.active)
	_main.build.leave()
	await _frames(5)


## The hull is built on a worker: nothing is made in the call itself, and the ships of one order share one build.
func _test_prepared_off_the_frame() -> void:
	var sp := _spawner()
	sp.spawn_ships("cruiser", "lumen", Spawner.Side.TARGET, 2)
	_check("prepared: nothing is built in the call", sp.ships().is_empty(), str(sp.ships().size()))
	await _arrived()
	var shown: Array = []
	for s in _spawned_ships():
		shown.append(s.chunk_meshes().map(func(mi: MeshInstance3D) -> Mesh: return mi.mesh))
	_check("prepared: both are there and show the same meshes", shown.size() == 2 and shown[0] == shown[1]
			and (shown[0] as Array).any(func(m: Variant) -> bool: return m != null), "%d ships" % shown.size())
	sp.remove_all()
	await _frames(3)


func _test_kinds_appear_at_free_places() -> void:
	var sp := _spawner()
	_check("kinds: one ship", sp.spawn_ships("fighter", "pirates", Spawner.Side.TARGET, 1) == 1)
	var st := sp.spawn_station(NpcStation.Kind.TRADE_POST, "lumen")
	var rock := sp.spawn_rock(Blocks.IRON, 1)
	var rock2 := sp.spawn_rock(Blocks.CRYSTAL, 1)
	var crate := sp.spawn_crate(Economy.STEEL)
	await _arrived()
	var ship := _spawned_ships()[0]
	_check("kinds: a ship, a station, two rocks and a crate", st != null and rock != null and rock2 != null and crate != null)
	_check("kinds: the ship is listed by the system", _main.system.npc_ships().has(ship))
	_check("kinds: the station shows on the system's station list", _main.system.npc_stations().has(st))
	_check("kinds: the station is of the chosen kind and faction", st.kind == NpcStation.Kind.TRADE_POST and st.faction_id == "lumen")
	_check("kinds: the rock is mineable like any other", _main.system.rocks.has(rock) and rock.grid.count_of(Blocks.IRON) > 0)
	_check("kinds: the second rock has its ore", rock2.grid.count_of(Blocks.CRYSTAL) > 0)
	_check("kinds: the crate holds goods", crate.total() > 0.0 and crate.is_in_group("loot"))
	for b: VoxelBody in [ship, st, rock, rock2]:
		_check("kinds: %s is ahead, 250 m and its radius away" % b.get_class(), _ahead(b) == "", _ahead(b))
		_check("kinds: %s is inside nothing" % b.get_class(), _overlaps(b) == "", _overlaps(b))
	for b in _bodies():
		if b.grid == null or b.is_debris:
			continue
		var ball := _ball(b)
		_check_quiet(crate.global_position.distance_to(ball[0] as Vector3) >= (ball[1] as float), "kinds: the crate is inside " + b.name)
	# A pirate nest is a pirate's, whatever faction is picked.
	var nest := sp.spawn_station(NpcStation.Kind.NEST, "lumen")
	_check("kinds: a nest is a pirate nest", nest.faction_id == "pirates" and nest.team == Teams.PIRATES)
	var wreck := sp.spawn_station(NpcStation.Kind.WRECK, "salvagers")
	_check("kinds: a wreck appears", wreck != null and wreck.kind == NpcStation.Kind.WRECK)
	# It is no place of the galaxy (no market, nothing saved), so flying up to it does not dock there.
	var back := _main.player.global_position
	_main.player.global_position = st.global_position + Vector3(0.0, st.dock_range() - 1.0, 0.0)
	_main.player.linear_velocity = Vector3.ZERO
	await _frames(3)
	_check("kinds: a spawned station has no dock", not st.is_docked(_main.player) and _main.docked_at == "", _main.docked_at)
	_main.player.global_position = back
	_main.player.linear_velocity = Vector3.ZERO
	sp.remove_all()
	await _frames(3)


func _check_quiet(ok: bool, reason: String) -> void:
	if not ok:
		_check(reason, false, "overlap")


func _test_sides() -> void:
	var sp := _spawner()
	var me := _main.player.team
	sp.spawn_ships("corvette", "cranefolk", Spawner.Side.HOSTILE, 1)
	sp.spawn_ships("corvette", "pirates", Spawner.Side.FRIENDLY, 1)
	sp.spawn_ships("corvette", "salvagers", Spawner.Side.TARGET, 1)
	await _arrived()
	var s := _spawned_ships()
	_check("sides: three ships", s.size() == 3, str(s.size()))
	if s.size() != 3:
		return
	_check("sides: the hostile one is hostile", Teams.hostile(me, s[0].team) and _main.hud._is_hostile_ship(s[0]))
	_check("sides: it keeps its faction", s[0].faction_id == "cranefolk")
	_check("sides: the friendly one is on the player's side", s[1].team == me and not Teams.hostile(me, s[1].team))
	_check("sides: a friendly pirate hull does not read as hostile", not _main.hud._is_hostile_ship(s[1]))
	_check("sides: the target can be locked and shot", Teams.hostile(me, s[2].team))
	for k in 2:
		var p := s[k].get_node_or_null("NpcPilot") as NpcPilot
		_check("sides: ship %d fights at once" % k, p != null and p.in_battle())
	_check("sides: all on the radar list", _main.system.npc_ships().has(s[0]) and _main.system.npc_ships().has(s[1]))
	# A freed ship leaves the list.
	s[1].free()
	await _frames(2)
	_check("sides: a freed ship leaves the system's list", _main.system.npc_ships().size() == 2 and sp.ships().size() == 2,
			"%d listed, %d spawned" % [_main.system.npc_ships().size(), sp.ships().size()])
	sp.remove_all()
	await _frames(3)


func _test_dummies_stay_still() -> void:
	var sp := _spawner()
	sp.spawn_ships("frigate", "pirates", Spawner.Side.TARGET, 1)
	await _arrived()
	var d := _spawned_ships()[0]
	var at := d.global_position
	_check("dummy: no pilot, no turrets, no drones", d.get_node_or_null("NpcPilot") == null
			and d.get_node_or_null("TurretSystem") == null and HangarSystem.of(d) == null)
	await _frames(120)
	_check("dummy: does not move", d.global_position.distance_to(at) < 0.1, "%.2f m" % d.global_position.distance_to(at))
	var before := d.grid.count
	for i in 6:
		d.damage_sphere(_ball(d)[0] as Vector3, 3.0, 4000.0, 1.0, 1.0, _main.player)
		await _frames(2)
	_check("dummy: can be shot", not is_instance_valid(d) or d.grid.count < before)
	if is_instance_valid(d):
		_check("dummy: still does not move when shot", d.global_position.distance_to(at) < 2.0,
				"%.2f m" % d.global_position.distance_to(at))
	sp.remove_all()
	await _frames(3)


func _test_own_designs() -> void:
	var sp := _spawner()
	var g := _main.player.grid
	var clip := VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(g.sx - 1, g.sy - 1, g.sz - 1))
	clip.voxel_size = _main.player.voxel_size
	BlueprintStore.save(clip, "My design")
	var part := VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(g.sx - 1, g.sy - 1, g.sz - 1))
	part.voxel_size = 1.0
	BlueprintStore.save(part, "Station part")
	var names: Array[String] = []
	var path := ""
	for h in sp.hulls():
		names.append(h["name"] as String)
		if (h["name"] as String) == "My design":
			path = h["id"] as String
	_check("designs: every class is offered", names.size() >= ShipClasses.all().size() + 2, str(names))
	_check("designs: my ship and the saved ship design are offered", names.has("Copy of my ship") and path != "", str(names))
	_check("designs: a station blueprint is no ship", not names.has("Station part"), str(names))
	for hull: String in [Spawner.MY_SHIP, path]:
		_check("designs: %s spawns" % hull.get_file(), sp.spawn_ships(hull, "pirates", Spawner.Side.HOSTILE, 1) == 1)
	sp.god_ship = true
	await _arrived()
	await _frames(30)
	var s := _spawned_ships()
	for ship in s:
		_check("designs: the hull flies and lives", ship.alive and ship.grid.first_of(Blocks.CORE) >= 0
				and ship.grid.count > _main.player.grid.count / 2, "%d cells" % ship.grid.count)
		_check("designs: it is as tough as mine", is_equal_approx(ship.toughness, 1.0) and is_equal_approx(ship.shield_scale, 1.0))
	sp.god_ship = false
	sp.remove_all()
	await _frames(3)


## No limit: the ships come one per frame at most, and from MANY_SHIPS on the panel says that it may stutter.
func _test_many() -> void:
	var sp := _spawner()
	_check("many: ten ordered", sp.spawn_ships("fighter", "pirates", Spawner.Side.TARGET, 10) == 10)
	var last := 0
	var burst := 0
	var until := Time.get_ticks_msec() + 120000
	while sp.alive_count() < 10 and Time.get_ticks_msec() < until:
		await process_frame
		burst = maxi(burst, sp.alive_count() - last)
		last = sp.alive_count()
	_check("many: all ten there, one per frame", sp.alive_count() == 10 and burst == 1, "%d, %d in one frame" % [sp.alive_count(), burst])
	for i in 4:
		sp.spawn_ships("fighter", "pirates", Spawner.Side.TARGET, 8)
	await _arrived()
	_check("many: more than forty live", sp.alive_count() == 42, str(sp.alive_count()))
	_menu().open()
	await _frames(2)
	var hull := _menu().button("Fighter")
	_check("many: the panel warns and still spawns", hull != null and not hull.disabled
			and _menu().status_text().contains("stutter"), _menu().status_text())
	_menu().close()
	sp.remove_all()
	await _frames(3)


func _test_remove_all() -> void:
	var sp := _spawner()
	# Let whatever the earlier tests shed leave first.
	sp.remove_all()
	await _frames(70)
	var children := _main.system.get_child_count()
	var rocks := _main.system.rocks.size()
	var stations := _main.system.npc_stations().size()
	var ships := _main.system.npc_ships().size()
	var loot := _loot_count()
	var debris := _main.debris_bodies().size()
	sp.spawn_ships("cruiser", "lumen", Spawner.Side.HOSTILE, 2)
	sp.spawn_ships("fighter", "lumen", Spawner.Side.TARGET, 1)
	sp.spawn_station(NpcStation.Kind.NEST, "pirates")
	sp.spawn_rock(Blocks.IRIDIUM_ORE, 0)
	sp.spawn_crate(Economy.STEEL)
	_menu().open()
	await _arrived()
	await _frames(20)
	# Shoot bits off a ship so that there is debris, and kill another.
	_cut_in_two(_spawned_ships()[1])
	await _frames(2)
	_spawned_ships()[0].destroy()
	await _frames(30)
	_check("remove: there is debris to clean", _main.debris_bodies().size() > debris)
	var clear := _menu().button("Remove everything spawned")
	_check("remove: the button is there", clear != null and not clear.disabled)
	clear.pressed.emit()
	_menu().close()
	await _frames(70)
	_check("remove: no spawned thing is left", sp.ships().is_empty() and sp.stations().is_empty() and sp.rocks().is_empty()
			and sp.crates().is_empty())
	_check("remove: ships, stations, rocks and crates are back to before", _main.system.npc_ships().size() == ships
			and _main.system.npc_stations().size() == stations and _main.system.rocks.size() == rocks and _loot_count() == loot)
	_check("remove: no debris of theirs is left", _main.debris_bodies().size() <= debris,
			"%d before, %d after" % [debris, _main.debris_bodies().size()])
	_check("remove: the system node is as it was", _main.system.get_child_count() <= children,
			"%d before, %d after" % [children, _main.system.get_child_count()])


func _test_switches_and_buttons() -> void:
	var sp := _spawner()
	_check("switches: off by default", not sp.god_ship and not sp.god_station and not sp.attacks_on)
	sp.god_ship = true
	sp.god_station = true
	await _frames(2)
	var n := _main.player.grid.count
	var m := _main.station.grid.count
	_main.player.damage_sphere(_ball(_main.player)[0] as Vector3, 4.0, 9000.0, 1.0, 1.0)
	_main.station.damage_sphere(_ball(_main.station)[0] as Vector3, 6.0, 9000.0, 1.0, 1.0)
	_check("switches: my ship takes no damage", _main.player.invulnerable and _main.player.grid.count == n)
	_check("switches: my station takes no damage", _main.station.invulnerable and _main.station.grid.count == m)
	sp.god_ship = false
	sp.god_station = false
	await _frames(2)
	_check("switches: off again, both can be hurt", not _main.player.invulnerable and not _main.station.invulnerable)
	_main.station.storage[Economy.STEEL] = 0.0
	sp.fill_storage()
	_check("buttons: fill storage", _main.station.amount(Economy.STEEL) >= minf(_main.station.capacity(), Spawner.FILL_UNITS),
			str(_main.station.amount(Economy.STEEL)))
	_menu().open()
	await _frames(2)
	var raid := _menu().button("Call a raid")
	var repair := _menu().button("Repair everything")
	_check("buttons: raid and repair are there and on", raid != null and repair != null and not raid.disabled and not repair.disabled)
	sp.set_attacks(true)
	_check("switches: attacks on their own reach the raid director", not _main.raid.peaceful)
	sp.set_attacks(false)
	_check("switches: and off again", _main.raid.peaceful)
	if raid != null and repair != null:
		_main.player.damage_sphere(_ball(_main.player)[0] as Vector3, 3.0, 9000.0, 1.0, 1.0)
		repair.pressed.emit()
		_check("buttons: repair everything restores the ship", _main.player.grid.count == n, "%d of %d" % [_main.player.grid.count, n])
		raid.pressed.emit()
		await _frames(30)
		_check("buttons: call a raid starts the warning", _main.raid.phase == RaidDirector.Phase.WARNING)
		_check("buttons: raid is off while one runs", raid.disabled)
		_main.raid.end_wave()
	_menu().close()


func _test_jump_clears() -> void:
	var sp := _spawner()
	sp.spawn_ships("fighter", "pirates", Spawner.Side.HOSTILE, 1)
	sp.spawn_rock(Blocks.IRON, 0)
	await _arrived()
	_main.events.system_left.emit(_main.state.current_system)
	await _frames(3)
	_check("jump: spawned things vanish", sp.ships().is_empty() and sp.rocks().is_empty() and _main.system.npc_ships().is_empty())


func _test_battle() -> void:
	var sp := _spawner()
	# Far from home, so the station's turrets take no part; the player takes no damage while he watches.
	_main.player.global_position = Vector3(6000.0, 0.0, 6000.0)
	_main.player.linear_velocity = Vector3.ZERO
	await _frames(10)
	sp.god_ship = true
	sp.spawn_ships("corvette", "pirates", Spawner.Side.HOSTILE, 2)
	sp.spawn_ships("corvette", "shipwrights", Spawner.Side.FRIENDLY, 2)
	Combat.current.hit_landed.connect(_count_hit)
	var frames := 0
	while frames < 3600 and (_hostile_hits == 0 or _friendly_hits == 0):
		await physics_frame
		frames += 1
	Combat.current.hit_landed.disconnect(_count_hit)
	_check("battle: hostile ships hurt friendly ones within a minute", _hostile_hits > 0, "%d frames" % frames)
	_check("battle: friendly ships hurt hostile ones within a minute", _friendly_hits > 0, "%d frames" % frames)
	sp.god_ship = false
	sp.remove_all()
	await _frames(3)


## Hits between spawned ships only (the player's own side is not the friendly ships here).
func _count_hit(source: Node, target: VoxelBody, _layer: int, amount: float, _pos: Vector3) -> void:
	var a := source as Ship
	var b := target as Ship
	if a == null or b == null or amount <= 0.0 or a == _main.player or b == _main.player:
		return
	if a.team == Teams.PIRATES and b.team == Teams.PLAYER:
		_hostile_hits += 1
	elif a.team == Teams.PLAYER and b.team == Teams.PIRATES:
		_friendly_hits += 1
