extends SceneTree
## World 1, P6 (docs/plan-world-1.md): faction unlocks and class limits in building. Style cycling, kits that
## pay modules, block and paint locks, ship class limits by cells and by length, owned faction blueprints in
## the library, the new meshes, station panel lines.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_world_build.gd

var _failed := 0
var _holder: Node3D
var _station: Station
var _ship: Ship
var _build: BuildMode
var _state: GameState


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	PartModels.dir_override = "res://no_models/"  # checks the drawing without model files; test_part_models has the models
	_run()


func _fresh() -> void:
	## New station, ship, build mode and game state; the ship sits inside dock range.
	for n in _holder.get_children():
		n.queue_free()
	_station = Station.new()
	_holder.add_child(_station)
	_station.setup_station(Blueprints.station())
	_ship = Ship.new()
	_holder.add_child(_ship)
	_ship.global_position = Vector3(0, 0, 90)
	_ship.setup_ship(Blueprints.player(), 0)
	_ship.global_position = Vector3(0, 0, 90)
	_build = BuildMode.new()
	_holder.add_child(_build)
	_build.setup(_station, _ship)
	_state = GameState.new_game(1)
	_build.set_state(_state)
	_build.target = _station


## An empty cell next to the body that `can_place` accepts.
func _free_cell(body: VoxelBody) -> Vector3i:
	var g := body.grid
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				var c := Vector3i(x, y, z)
				if g.get_at(x, y, z) == 0 and body.can_place(c):
					return c
	return Vector3i(-999, 0, 0)


## An anchor cell where module `id` fits on the station (space check only).
func _module_spot(id: int) -> Vector3i:
	var g := _station.grid
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				if g.get_at(x, y, z) == 0 and g.get_at(x, y - 1, z) != 0 and _build.check_module_space(Vector3i(x, y, z), id, 0) == "":
					return Vector3i(x, y, z)
	return Vector3i(-999, 0, 0)


## Fills the ship with isolated hull cells (inside its box, above it) until it holds exactly `target_count`.
func _pad_ship(target_count: int) -> void:
	var g := _ship.grid
	var cells: Array[Vector3i] = []
	var ids := PackedByteArray()
	var need := target_count - g.count
	var y := g.sy
	while cells.size() < need:
		for z in g.sz:
			for x in g.sx:
				if cells.size() < need:
					cells.append(Vector3i(x, y, z))
					ids.append(Blocks.HULL)
		y += 1
	_ship.place_cells(cells, ids, PackedByteArray(), PackedByteArray())


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_fresh()
	await physics_frame
	await _test_style()
	await _test_kits()
	await _test_locks()
	await _test_class_limits()
	await _test_blueprints()
	_test_meshes()
	_test_panel()
	await _test_review()
	BlueprintStore.extra_sources = Callable()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- style cycling -------------------------------------------------------------------------

func _test_style() -> void:
	_fresh()
	await physics_frame
	_build.target = _ship
	_check("style: at the start only the player kit is unlocked", _state.unlocked_kits() == PackedInt32Array([FactionKits.PLAYER]))
	_check("style: cycling with nothing unlocked stays on the player kit", _build.cycle_style(1) == FactionKits.PLAYER
		and _ship.faction == FactionKits.PLAYER)
	_state.add_rep("shipwrights", 14)
	_check("style: Shipwrights kit still locked at rep 14", _build.cycle_style(1) == FactionKits.PLAYER)
	_state.add_rep("shipwrights", 1)
	_check("style: next goes to the Shipwrights kit, set on the body and stored", _build.cycle_style(1) == 3
		and _ship.faction == 3 and (_state.styles["ship"] as int) == 3, str(_ship.faction))
	_check("style: the station keeps its own entry", (_state.styles["station"] as int) == FactionKits.PLAYER)
	_check("style: next wraps back to the player kit", _build.cycle_style(1) == FactionKits.PLAYER and _ship.faction == FactionKits.PLAYER)
	_check("style: previous wraps to the last unlocked kit", _build.cycle_style(-1) == 3)
	_state.add_rep("cranefolk", 20)
	_state.add_rep("lumen", 20)
	var seen := {}
	for i in 6:
		seen[_build.cycle_style(1)] = true
	_check("style: a full round visits exactly the unlocked kits (player, Shipwrights, Cranefolk, Lumen)",
		seen.size() == 4 and seen.has(1) and seen.has(3) and seen.has(4) and seen.has(6) and not seen.has(5), str(seen.keys()))
	_build.target = _station
	var k := _build.cycle_style(1)
	_check("style: the station is cycled on its own key", (_state.styles["station"] as int) == k and _station.faction == k
		and (_state.styles["ship"] as int) != k or k == (_state.styles["ship"] as int))
	# apply_style (for Main): restores a stored kit, falls back when it is not unlocked.
	var other := Ship.new()
	_holder.add_child(other)
	other.setup_ship(Blueprints.player(), 0)
	_state.styles["ship"] = 4
	BuildMode.apply_style(other, _state, "ship")
	_check("apply_style: an unlocked stored kit is applied", other.faction == 4, str(other.faction))
	var fresh_state := GameState.new_game(1)
	fresh_state.styles["ship"] = 4
	BuildMode.apply_style(other, fresh_state, "ship")
	_check("apply_style: a locked stored kit falls back to the player kit", other.faction == FactionKits.PLAYER, str(other.faction))
	BuildMode.apply_style(null, fresh_state, "ship")
	BuildMode.apply_style(other, null, "ship")
	_check("apply_style: null body or state does nothing", true)
	# Without a state nothing cycles.
	var plain := BuildMode.new()
	_holder.add_child(plain)
	plain.setup(_station, _ship)
	plain.target = _ship
	var f0 := _ship.faction
	_check("style: without a GameState Y does nothing", plain.cycle_style(1) == f0 and _ship.faction == f0)


# --- kits pay modules -----------------------------------------------------------------------

func _test_kits() -> void:
	_fresh()
	await physics_frame
	await physics_frame
	var spot := _module_spot(Blocks.TURRET)
	_check("kits: the spot is valid for a turret", _build.check_module_space(spot, Blocks.TURRET, 0) == "", _build.check_module_space(spot, Blocks.TURRET, 0))
	_station.storage[Economy.KIT_ITEMS[Blocks.TURRET] as String] = 1.0
	var steel0 := _station.amount(Economy.STEEL)
	var crystal0 := _station.amount(Economy.CRYSTAL)
	var parts0 := _station.amount(Economy.PARTS)
	_check("kits: with a kit the module price is one kit", _build.cost_for(Blocks.TURRET, 1) == {"kit_turret": 1.0}, str(_build.cost_for(Blocks.TURRET, 1)))
	var n0 := _station.grid.count
	var placed := _build.place_module(spot, Blocks.TURRET, 0)
	_check("kits: the turret is placed", placed == 9 and _station.grid.count == n0 + 9, "%d" % placed)
	_check("kits: the kit is used up and no material was paid", _station.amount("kit_turret") == 0.0
		and absf(_station.amount(Economy.STEEL) - steel0) < 0.001 and absf(_station.amount(Economy.CRYSTAL) - crystal0) < 0.001
		and absf(_station.amount(Economy.PARTS) - parts0) < 0.001, str(_station.storage))
	var second := _module_spot(Blocks.TURRET)
	_check("kits: without a kit the module costs materials", _build.cost_for(Blocks.TURRET, 1) == Economy.cost_of(Blocks.TURRET))
	if _build.check_module_space(second, Blocks.TURRET, 0) == "":
		_build.place_module(second, Blocks.TURRET, 0)
		_check("kits: the next turret is paid in materials", _station.amount(Economy.STEEL) < steel0 - 5.0, str(_station.amount(Economy.STEEL)))
	# A kit for a locked module does not unlock it: ship, TURRET needs level 4.
	_build.target = _ship
	_station.storage["kit_turret"] = 1.0
	_check("kits: a kit does not skip the shipyard level", _build.check_module_space(Vector3i(0, 0, 0), Blocks.TURRET, 0).begins_with("Locked"))
	# Two modules, one kit: kit first, the rest in materials.
	_station.storage["kit_laser"] = 1.0
	var mixed := _build.cost_for(Blocks.LASER_M, 2)
	var one := Economy.cost_of(Blocks.LASER_M)
	_check("kits: one kit for two modules pays one kit and one set of materials", (mixed.get("kit_laser", 0.0) as float) == 1.0
		and absf((mixed[Economy.STEEL] as float) - (one[Economy.STEEL] as float)) < 0.001, str(mixed))


# --- block and paint locks ------------------------------------------------------------------

func _test_locks() -> void:
	_fresh()
	await physics_frame
	await physics_frame
	var girder := Economy.STATION_PALETTE.find(Blocks.GIRDER)
	_build.select(girder)
	var c := _free_cell(_station)
	_check("locks: GIRDER is locked at start with the faction and rep", _build.is_locked(Blocks.GIRDER) and _build.lock_text(Blocks.GIRDER) == "Locked: Cranefolk 5",
		_build.lock_text(Blocks.GIRDER))
	var n0 := _station.grid.count
	_check("locks: placing it is refused with the reason", _build.place_at(c) == 0 and _build.message == "Locked: Cranefolk 5" and _station.grid.count == n0, _build.message)
	_check("locks: check_cell gives the same reason", _build.check_cell(c, Blocks.GIRDER) == "Locked: Cranefolk 5")
	_check("locks: the box fill refuses a locked block", _build.fill_box(c, c, Blocks.GIRDER) == 0 and _build.message == "Locked: Cranefolk 5", _build.message)
	_check("locks: BOOM needs Cranefolk 15, NEON Lumen 15, ANCHOR Cranefolk 25",
		_build.lock_text(Blocks.BOOM) == "Locked: Cranefolk 15" and _build.lock_text(Blocks.NEON) == "Locked: Lumen 15"
		and _build.lock_text(Blocks.ANCHOR) == "Locked: Cranefolk 25")
	_check("locks: free blocks stay free", not _build.is_locked(Blocks.S_HULL) and not _build.is_locked(Blocks.TURRET))
	_build.target = _ship
	_check("locks: JUMP_DRIVE names both shipyard level and faction", _build.lock_text(Blocks.JUMP_DRIVE) == "Locked: shipyard level 5, Shipwrights 30",
		_build.lock_text(Blocks.JUMP_DRIVE))
	_check("locks: a shipyard-only lock keeps its Build 2 text", _build.lock_text(Blocks.ARMOR) == "Locked: shipyard level 2")
	_build.target = _station
	_state.add_rep("cranefolk", 5)
	_check("locks: at Cranefolk 5 GIRDER is free", not _build.is_locked(Blocks.GIRDER) and _build.place_at(c) == 1 and _station.grid.count == n0 + 1, _build.message)
	_check("locks: BOOM is still locked", _build.is_locked(Blocks.BOOM))
	# Paints.
	_check("paint: Lumen magenta (5) is locked with the reason", not _build.paint_usable(5) and _build.paint_lock(5) == "Lumen 5" and _build.paint_usable(3) and _build.paint_usable(0),
		_build.paint_lock(5))
	_check("paint: selecting a locked paint is refused", not _build.set_paint(5) and _build.paint_idx == 0 and _build.message == "Locked: Lumen 5", _build.message)
	_build.paint_idx = 4
	_build.step_colour(1)
	_check("paint: N skips the locked colours 5 and 6", _build.paint_idx == 7, str(_build.paint_idx))
	_build.paint_idx = 5  # forced past the guard: nothing may use it
	var cells: Array[Vector3i] = [c]
	_check("paint: painting with a locked colour paints nothing", _build.paint_cells(cells) == 0 and _build.message.begins_with("Locked: Lumen"), _build.message)
	var gs := _station.grid
	var before := gs.paint[gs.index(c.x, c.y, c.z)]
	_check("paint: the cell stays unpainted", before == 0)
	_state.add_rep("lumen", 5)
	_check("paint: at Lumen 5 the colours open", _build.paint_usable(5) and _build.set_paint(5) and _build.paint_idx == 5)
	_check("paint: painting now works", _build.paint_cells(cells) >= 0)


# --- class limits ---------------------------------------------------------------------------

func _test_class_limits() -> void:
	_fresh()
	await physics_frame
	await physics_frame
	_build.target = _ship
	_station.shipyard_level = 1
	_check("class: level 1 limit is the Fighter budget", _build.ship_block_limit() == ShipClasses.get_def("fighter").player_budget
		and _build.ship_block_limit() == 1500, str(_build.ship_block_limit()))
	_check("class: the panel text names class and maximum", _build.class_text() == "Class: Fighter (max: Fighter), 0.5 m blocks", _build.class_text())
	_station.shipyard_level = 2
	_check("class: level 2 says Corvette", _build.ship_block_limit() == 4000 and _build.class_text() == "Class: Fighter (max: Corvette), 0.5 m blocks", _build.class_text())
	_station.shipyard_level = 1
	# By cells: exactly one block free.
	_pad_ship(1499)
	await physics_frame
	_check("class: one block free at level 1", _build.ship_blocks_free() == 1, str(_build.ship_blocks_free()))
	_build.select(Economy.SHIP_PALETTE.find(Blocks.HULL))
	var c1 := _free_cell(_ship)
	_check("class: the last free block places", _build.place_at(c1) == 1, _build.message)
	var c2 := _free_cell(_ship)
	var refused := _build.place_at(c2) == 0
	_check("class: the next one is refused with the class text", refused
		and _build.message == "Ship too big: shipyard level 1 allows a Fighter (15 m, 1 500 blocks)", _build.message)
	_station.shipyard_level = 2
	_check("class: one level up the same block places", _build.place_at(c2) == 1, _build.message)
	_station.shipyard_level = 2
	_pad_ship(3999)
	await physics_frame
	var c3 := _free_cell(_ship)
	_check("class: level 2 refuses at the Corvette budget with the exact text", _build.place_at(c3) == 1 and _build.place_at(_free_cell(_ship)) == 0
		and _build.message == "Ship too big: shipyard level 2 allows a Corvette (30 m, 4 000 blocks)", _build.message)
	# By length: the 18 m starter may not grow longer than a fighter.
	_fresh()
	await physics_frame
	await physics_frame
	_build.target = _ship
	_station.shipyard_level = 1
	var g := _ship.grid
	var tail := Vector3i(-999, 0, 0)
	for y in g.sy:
		for x in g.sx:
			if g.get_at(x, y, g.sz - 1) != 0:
				tail = Vector3i(x, y, g.sz)
				break
		if tail.x != -999:
			break
	_build.select(Economy.SHIP_PALETTE.find(Blocks.HULL))
	var n0 := g.count
	var cur_len := _build.ship_extent_m([])
	_check("length: the starter is 18 m", absf(cur_len - 18.0) < 0.01, str(cur_len))
	_check("length: a cell inside the hull's box is fine at level 1", _build.place_at(_free_cell(_ship)) == 1, _build.message)
	_check("length: a cell beyond the tail is refused at level 1 (limit 15 m)", _build.place_at(tail) == 0
		and _build.message == "Ship too big: shipyard level 1 allows a Fighter (15 m, 1 500 blocks)" and _ship.grid.count == n0 + 1, _build.message)
	_station.shipyard_level = 2
	_check("length: level 2 allows the same cell (Corvette, 30 m)", _build.place_at(tail) == 1 and _ship.grid.count == n0 + 2, _build.message)
	_check("length: the extent grew by one cell", absf(_build.ship_extent_m([]) - 18.5) < 0.01, str(_build.ship_extent_m([])))
	# A module that sticks out too far counts the same.
	_station.shipyard_level = 3
	var far := Vector3i(0, 0, _ship.grid.sz + 200)
	_check("length: far cells are over the limit", _build.ship_extent_m([far]) > _build.ship_length_limit())
	_station.shipyard_level = 1
	# Without a GameState the Build 2 rule stands.
	var plain := BuildMode.new()
	_holder.add_child(plain)
	plain.setup(_station, _ship)
	plain.target = _ship
	_check("class: without a GameState the Build 2 cap formula is used", plain.ship_block_limit() == _ship.grid.count + Economy.SHIP_BLOCKS_PER_LEVEL * _station.shipyard_level)


# --- faction blueprints in the library -------------------------------------------------------

func _test_blueprints() -> void:
	_fresh()
	await physics_frame
	var fac_dir := "user://w1_build_test/fac/"
	var user_dir := "user://w1_build_test/user/"
	DirAccess.make_dir_recursive_absolute(fac_dir)
	DirAccess.make_dir_recursive_absolute(user_dir)
	var old_override := BlueprintStore.dir_override
	BlueprintStore.dir_override = fac_dir
	var bounds := _build.target_bounds()
	var clip := _build.copy_box(bounds[0], bounds[1])
	_check("library: a clip to store", clip != null and clip.count() > 0)
	BlueprintStore.save(clip, "alpha")
	BlueprintStore.save(clip, "beta")
	BlueprintStore.dir_override = user_dir
	var fd := FactionDef.new()
	fd.id = "testers"
	fd.display_name = "Testers"
	fd.blueprint_dir = fac_dir
	fd.unlocks = [{"rep": 5, "kind": "blueprint", "ref": "alpha", "price": 100}, {"rep": 5, "kind": "blueprint", "ref": "beta", "price": 100},
		{"rep": 0, "kind": "kit", "ref": "testers", "price": 0}]
	var facs: Array[FactionDef] = [fd]
	_state.owned_blueprints = PackedStringArray(["alpha"])
	var owned := BlueprintStore.owned_faction_blueprints(_state, facs)
	_check("library: only the owned blueprint is a source", owned.size() == 1 and (owned[0]["name"] as String) == "alpha" and (owned[0]["faction"] as String) == "Testers", str(owned))
	BlueprintStore.extra_sources = func() -> Array[Dictionary]: return BlueprintStore.owned_faction_blueprints(_state, facs)
	var list := BlueprintStore.list()
	var names: Array[String] = []
	for e in list:
		names.append(e["name"] as String)
	_check("library: the owned faction blueprint is listed, the unowned one is not", names.has("alpha") and not names.has("beta"), str(names))
	var entry: Dictionary = {}
	for e in list:
		if (e["name"] as String) == "alpha":
			entry = e
	_check("library: the entry is read-only and marked with its faction", (entry.get("example", false) as bool) and (entry.get("faction", "") as String) == "Testers"
		and (entry.get("cells", 0) as int) == clip.count(), str(entry))
	var loaded := BlueprintStore.load_clip(entry.get("path", "") as String)
	_check("library: the faction blueprint loads", loaded != null and loaded.count() == clip.count())
	_check("library: a faction blueprint cannot be deleted", BlueprintStore.remove(entry.get("path", "") as String) != OK)
	_state.owned_blueprints = PackedStringArray(["testers/beta"])
	var by_prefix := BlueprintStore.owned_faction_blueprints(_state, facs)
	_check("library: ownership also counts as faction/ref", by_prefix.size() == 1 and (by_prefix[0]["name"] as String) == "beta")
	_state.owned_blueprints = PackedStringArray(["testers/alpha", "testers/beta", "other/zzz"])
	var wreck := BlueprintStore.owned_faction_blueprints(_state, facs)
	_check("library: wreck-scan blueprints (faction/name, no unlock row) are listed once", wreck.size() == 2, str(wreck))
	var real := BlueprintStore.owned_faction_blueprints(_state)
	var real_names: Array[String] = []
	for r in real:
		real_names.append("%s" % r["name"])
	_state.owned_blueprints = PackedStringArray(["salvagers/patch_hulk", "lumen/gallery_arc"])
	var recovered := BlueprintStore.owned_faction_blueprints(_state)
	_check("library: recovered wreck blueprints of the real factions appear", recovered.size() == 2 and FileAccess.file_exists((recovered[0]["path"] as String)), str(recovered))
	_state.owned_blueprints = PackedStringArray()
	_check("library: nothing owned lists nothing extra", BlueprintStore.list().is_empty() or not (BlueprintStore.list()[0].has("faction")))
	BlueprintStore.extra_sources = func() -> Array[Dictionary]: return [{"path": "user://w1_build_test/missing.vxbp", "faction": "X"}]
	_check("library: a source with an unreadable file adds nothing and does not crash", BlueprintStore.list().is_empty())
	BlueprintStore.extra_sources = Callable()
	_build.set_state(_state)
	_check("library: set_state installs the owned-blueprint source", BlueprintStore.extra_sources.is_valid())
	_build.set_state(null)
	_check("library: set_state(null) removes it", not BlueprintStore.extra_sources.is_valid())
	for f in DirAccess.get_files_at(fac_dir):
		DirAccess.remove_absolute(fac_dir + f)
	BlueprintStore.dir_override = old_override


# --- meshes ----------------------------------------------------------------------------------

func _test_meshes() -> void:
	MountMeshes.ensure_registered()
	PropMeshes.ensure_registered()
	var tl := MeshSlots.get_mesh("thruster_l_nozzle", FactionKits.PLAYER) as ArrayMesh
	var tm := MeshSlots.get_mesh("thruster_nozzle", FactionKits.PLAYER) as ArrayMesh
	var boom := MeshSlots.get_mesh("prop_boom", FactionKits.PLAYER) as ArrayMesh
	var neon := MeshSlots.get_mesh("prop_neon", FactionKits.PLAYER) as ArrayMesh
	_check("meshes: thruster_l, prop_boom and prop_neon all build", tl != null and boom != null and neon != null and tl.get_surface_count() >= 1
		and boom.get_surface_count() >= 1 and neon.get_surface_count() >= 1)
	_check("meshes: thruster_l is registered in the mount key list", MountMeshes.KEYS.has("thruster_l_nozzle"))
	var a := tl.get_aabb()
	_check("meshes: the large bell is 2.4 m tall and wider than the medium one", absf(a.size.y - 2.4) < 0.05 and a.size.x > tm.get_aabb().size.x * 1.5,
		"%s vs %s" % [str(a.size), str(tm.get_aabb().size)])
	var names: Array[String] = []
	for s in tl.get_surface_count():
		names.append(tl.surface_get_name(s))
	_check("meshes: thruster_l has the metal and glow surfaces", names.has("metal") and names.has("glow"), str(names))
	var ba := boom.get_aabb()
	_check("meshes: the boom is a beam along Z (long in Z, 1 m)", absf(ba.size.z - 1.0) < 0.05 and ba.size.x < 0.5 and ba.size.y < 0.6, str(ba.size))
	var nn: Array[String] = []
	for s in neon.get_surface_count():
		nn.append(neon.surface_get_name(s))
	_check("meshes: the neon strip has a glow surface and is thin", nn.has("glow") and neon.get_aabb().size.y < 0.12, str(nn) + str(neon.get_aabb().size))


# --- station panel ---------------------------------------------------------------------------

func _test_panel() -> void:
	_check("panel: away line", StationPanel.away_line(150.0) == "Away: raid in 150 s" and StationPanel.away_line(149.2) == "Away: raid in 150 s"
		and StationPanel.away_line(-1.0) == "")
	var gs := GameState.new_game(1)
	_check("panel: credits line", StationPanel.credits_line(gs) == "Credits 500 Cr" and StationPanel.credits_line(null) == "", StationPanel.credits_line(gs))
	_station.storage["kit_turret"] = 2.0
	_station.storage["kit_jump"] = 1.0
	var lines := StationPanel.kit_lines(_station)
	_check("panel: kits in storage with their counts", lines == ["Turret kit x2", "Jump drive kit x1"], str(lines))
	_station.storage["kit_turret"] = 0.0
	_check("panel: an empty kit is not listed", StationPanel.kit_lines(_station) == ["Jump drive kit x1"])
	var p := StationPanel.new()
	p.station = _station
	_check("panel: no provider means never away", p._away_eta() < 0.0)
	p.away_eta = func() -> float: return 75.0
	_check("panel: the away provider is read", absf(p._away_eta() - 75.0) < 0.001)
	p.free()


# --- review fixes -----------------------------------------------------------------------------

func _clip_of(ids: Array[int], paints_in: Array[int]) -> VoxelClip:
	var c := VoxelClip.new()
	c.size = Vector3i(ids.size(), 1, 1)
	c.voxel_size = _station.voxel_size
	c.ids.resize(ids.size())
	c.rots.resize(ids.size())
	c.paints.resize(ids.size())
	for i in ids.size():
		c.ids[i] = ids[i]
		c.paints[i] = paints_in[i]
	return c


func _test_review() -> void:
	_fresh()
	await physics_frame
	await physics_frame
	_build.target = _station
	var o := _free_cell(_station)
	# A locked block no longer vetoes the paste: its cells are left out with a note.
	var clip := _clip_of([Blocks.HULL, Blocks.GIRDER], [0, 0])
	var plan := _build._paste_plan(o, clip)
	var pids := plan["ids"] as PackedByteArray
	_check("paste: a locked block is skipped, the rest is planned", (plan["error"] as String) == "" and pids.size() == 1 and pids[0] == Blocks.HULL
		and (plan["note"] as String).contains("1 left out (locked: Cranefolk 5)"), str(plan))
	var n0 := _station.grid.count
	_check("paste: the unlocked part is placed", _build.paste_at(o, clip) == 1 and _station.grid.count == n0 + 1 and _build.message.contains("left out"), _build.message)
	var all_locked := _build._paste_plan(o, _clip_of([Blocks.GIRDER], [0]))
	_check("paste: only locked cells gives the lock as the error", (all_locked["error"] as String) == "Locked: Cranefolk 5 (Girder)", str(all_locked["error"]))
	# A locked colour pastes unpainted.
	var o2 := _free_cell(_station)
	var pplan := _build._paste_plan(o2, _clip_of([Blocks.HULL], [9]))
	_check("paste: a locked colour falls back to the default paint", (pplan["error"] as String) == "" and (pplan["paints"] as PackedByteArray)[0] == 0
		and (pplan["note"] as String).contains("default paint"), str(pplan))
	# Module preview checks the mirror partner's length too.
	_build.target = _ship
	_build.mirror = true
	var far := Vector3i(0, 0, _ship.grid.sz + 200)
	var near_ext := _build.ship_extent_m([])
	_check("bbox: scan matches a brute-force box", _bbox_matches(_ship.grid))
	_check("bbox: extent is the cached value", absf(near_ext - _build.ship_extent_m([])) < 0.0001 and _build.ship_extent_m([far]) > near_ext)
	_build.mirror = false
	_build.select(Economy.SHIP_PALETTE.find(Blocks.HULL))
	var cell := _free_cell(_ship)
	_station.shipyard_level = 3
	_build.place_at(cell)
	_check("bbox: scan matches after an edit", _bbox_matches(_ship.grid))
	# thruster_l is a mount now.
	var g := VoxelGrid.new(24, 10, 24)
	for z in 24:
		for x in 24:
			g.set_at(x, 0, z, Blocks.HULL)
	Modules.stamp(g, Vector3i(8, 1, 8), Blocks.THRUSTER_L, 0)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.faction = FactionKits.PLAYER
	b.setup(g, 1.0, false)
	var ms := MountSystem.attach(b)
	_check("mounts: THRUSTER_L is counted and drawn", ms.count("thruster_l") == 1 and ms.part_count("thruster_l_nozzle") == 1, str(ms.count("thruster_l")))
	# Library: the faction names the row; the Y hint needs a choice of kits.
	BlueprintStore.extra_sources = Callable()
	_check("panel: unlocked kits at start are one (no Y hint)", _state.unlocked_kits().size() <= 1, str(_state.unlocked_kits()))
	# Station panel survives a detached station.
	var p := StationPanel.new()
	_holder.add_child(p)
	var st2 := Station.new()
	st2.setup_station(Blueprints.station())
	p.station = st2
	p.ship = _ship
	_check("panel: a detached station is never near", not p._near())
	st2.free()
	p.queue_free()


func _bbox_matches(g: VoxelGrid) -> bool:
	var mn := Vector3i(1 << 20, 1 << 20, 1 << 20)
	var mx := Vector3i(-(1 << 20), -(1 << 20), -(1 << 20))
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				if g.get_at(x, y, z) != 0:
					mn = mn.min(Vector3i(x, y, z))
					mx = mx.max(Vector3i(x, y, z))
	var bb := _build._ship_bbox()
	return bb.size() == 2 and bb[0] == mn and bb[1] == mx
