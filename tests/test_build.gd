extends SceneTree
## Build mode logic: picking, placement rules, costs, gating, size cap, mirror, upgrade, overlap,
## enter/leave. Run: godot --audio-driver Dummy --headless --path . --script tests/test_build.gd

var _failed := 0
var _holder: Node3D
var _station: Station
var _ship: Ship
var _build: BuildMode


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _steel() -> float:
	return _station.amount(Economy.STEEL)


func _fresh() -> void:
	## New station, ship and build mode; station at the origin, ship 30 m away (inside dock range).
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
	_build.target = _station


## An empty cell next to the body that `can_place` accepts and that is not `skip`.
func _free_cell(body: VoxelBody, skip := Vector3i(-999, 0, 0)) -> Vector3i:
	var g := body.grid
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				var c := Vector3i(x, y, z)
				if c != skip and g.get_at(x, y, z) == 0 and body.can_place(c):
					return c
	return Vector3i(-999, 0, 0)


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_fresh()
	await physics_frame

	# --- pick -------------------------------------------------------------------------------
	var g := _station.grid
	var top := Vector3i(-1, -1, -1)
	for x in g.sx:
		for z in g.sz:
			for y in range(g.sy - 1, -1, -1):
				if g.get_at(x, y, z) != 0:
					if top.y < y:
						top = Vector3i(x, y, z)
					break
	var above := _station.cell_center_world(top) + Vector3(0, 40, 0)
	var pk := BuildMode.pick(_station, above, Vector3.DOWN, 200.0)
	_check("pick: straight down hits the highest cell", not pk.is_empty() and (pk["hit"] as Vector3i) == top, str(pk) + " want " + str(top))
	_check("pick: place cell is on top of it, normal up", not pk.is_empty() and (pk["normal"] as Vector3i) == Vector3i.UP and (pk["place"] as Vector3i) == top + Vector3i.UP, str(pk))
	_check("pick: miss returns empty", BuildMode.pick(_station, above, Vector3.UP, 200.0).is_empty())
	_check("pick: too short returns empty", BuildMode.pick(_station, above, Vector3.DOWN, 5.0).is_empty())
	var core_w := _station.cell_center_world(_station.grid.coords(_station.anchor))
	var diag := (core_w - Vector3(63.0, 38.0, 12.0)).normalized()
	var pd := BuildMode.pick(_station, Vector3(63.0, 38.0, 12.0), diag, 400.0)
	_check("pick: diagonal ray reaches a cell", not pd.is_empty() and (pd["normal"] as Vector3i) != Vector3i.ZERO, str(pd))
	var sampled := 0
	for i in 60:
		var tgt := Vector3(-20.0 + float(i % 10) * 4.0, -10.0 + float(i / 10) * 4.0, 0.0)
		if not BuildMode.pick(_station, Vector3(63.0, 38.0, 12.0), (tgt - Vector3(63.0, 38.0, 12.0)).normalized(), 400.0).is_empty():
			sampled += 1
	_check("pick: a sweep over the station hits plenty", sampled > 8, str(sampled))
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var mismatches := 0
	var compared := 0
	for i in 150:
		var o_w := Vector3(rng.randf_range(-60, 60), rng.randf_range(-40, 40), rng.randf_range(-60, 60))
		var tgt_w := Vector3(rng.randf_range(-25, 25), rng.randf_range(-14, 14), rng.randf_range(-20, 20))
		var dd := (tgt_w - o_w).normalized()
		var oc0 := _station.world_to_cell(o_w)
		if g.get_at(oc0.x, oc0.y, oc0.z) != 0:
			continue  # starting inside a block: no face to pick
		var got := BuildMode.pick(_station, o_w, dd, 400.0)
		var ref := Vector3i(-9999, 0, 0)
		var tt := 0.0
		while tt < 200.0:
			var pc := _station.world_to_cell(o_w + dd * tt)
			if g.get_at(pc.x, pc.y, pc.z) != 0:
				ref = pc
				break
			tt += 0.02
		compared += 1
		var gh: Vector3i = got["hit"] if not got.is_empty() else Vector3i(-9999, 0, 0)
		# Grazing a corner can differ by one cell: the walk is exact, the 2 cm march can skip a sliver.
		var off := absi(gh.x - ref.x) + absi(gh.y - ref.y) + absi(gh.z - ref.z)
		if gh != ref and ref.x != -9999 and (gh.x == -9999 or off > 2):
			mismatches += 1
	_check("pick: agrees with fine ray marching on random rays", mismatches == 0, "%d of %d differ" % [mismatches, compared])
	_station.rotation = Vector3(0.4, 0.9, -0.3)
	_station.position = Vector3(10, 5, -7)
	var from := _station.cell_center_world(top) + _station.global_transform.basis * Vector3(0, 30, 0)
	var dir := -(_station.global_transform.basis * Vector3(0, 1, 0))
	pk = BuildMode.pick(_station, from, dir, 200.0)
	_check("pick: works on a rotated, moved body", not pk.is_empty() and (pk["hit"] as Vector3i) == top, str(pk))
	_station.rotation = Vector3.ZERO
	_station.position = Vector3.ZERO

	# --- placement rules and costs --------------------------------------------------------------
	var hull_idx := Economy.STATION_PALETTE.find(Blocks.S_HULL)
	_build.select(hull_idx)
	var c := _free_cell(_station)
	_check("check_cell: attached empty cell is fine", _build.check_cell(c, Blocks.S_HULL) == "", _build.check_cell(c, Blocks.S_HULL))
	_check("check_cell: far cell has no connection", _build.check_cell(Vector3i(500, 500, 500), Blocks.S_HULL) == "Not connected")
	_check("check_cell: filled cell is taken", _build.check_cell(_station.grid.coords(_station.anchor), Blocks.S_HULL) == "Occupied")
	_check("check_cell: ore is not buildable", _build.check_cell(c, Blocks.IRON) == "Not buildable")
	var n0 := _station.grid.count
	var s0 := _steel()
	var placed := _build.place_at(c)
	_check("place_at: one block, count +1", placed == 1 and _station.grid.count == n0 + 1, "%d %d" % [placed, _station.grid.count - n0])
	_check("place_at: pays the cost from storage", absf(_steel() - (s0 - 1.0)) < 0.001, str(_steel()))
	_check("place_at: cell now holds the block", _station.grid.get_at(c.x, c.y, c.z) == Blocks.S_HULL)
	var removed := _build.remove_at(c)
	_check("remove_at: refunds the cost", removed == 1 and absf(_steel() - s0) < 0.001 and _station.grid.count == n0, "%d %f" % [removed, _steel()])

	_station.storage[Economy.STEEL] = 0.0
	var c2 := _free_cell(_station)
	var broke := _build.place_at(c2)
	_check("place_at: refused without money", broke == 0 and _build.message == "Station storage: 1 Steel missing" and _station.grid.count == n0, _build.message)
	_station.storage[Economy.STEEL] = 40.0
	_check("expensive block: turret costs steel, crystal and parts",
		_build.check_budget(Blocks.TURRET, 1) == "" and absf((BuildMode.scaled(Economy.cost_of(Blocks.TURRET), 2)[Economy.PARTS] as float) - 8.0) < 0.001)
	_station.storage[Economy.PARTS] = 1.0
	_check("budget names the missing item", _build.check_budget(Blocks.TURRET, 1) == "Station storage: 3 Parts missing", _build.check_budget(Blocks.TURRET, 1))
	_station.storage[Economy.PARTS] = 6.0

	# CORE and disconnect.
	var core_c := _station.grid.coords(_station.anchor)
	_check("remove_at: the CORE stays", _build.remove_at(core_c) == 0 and _station.grid.get_at(core_c.x, core_c.y, core_c.z) == Blocks.CORE)
	# A two-block spur: the first one is a bridge.
	_build.select(hull_idx)
	var a := _free_cell(_station)
	_build.place_at(a)
	var b := a
	var dirs: Array[Vector3i] = [Vector3i.RIGHT, Vector3i.LEFT, Vector3i.UP, Vector3i.DOWN, Vector3i.BACK, Vector3i.FORWARD]
	for d: Vector3i in dirs:
		var cand := a + d
		if _station.grid.get_at(cand.x, cand.y, cand.z) != 0 or _build.check_cell(cand, Blocks.S_HULL) != "":
			continue
		var touching := 0
		for e: Vector3i in dirs:
			var nb := cand + e
			if _station.grid.get_at(nb.x, nb.y, nb.z) != 0:
				touching += 1
		if touching == 1:  # only `a` holds it: `a` is its bridge
			b = cand
			break
	_check("bridge setup found a spur cell", b != a)
	_build.place_at(b)
	var count_two := _station.grid.count
	var s_before := _steel()
	_check("remove_at: a bridge cell is refused, nothing refunded",
		_build.remove_at(a) == 0 and _station.grid.count == count_two and absf(_steel() - s_before) < 0.001, _build.message)
	_check("remove_at: the free end goes", _build.remove_at(b) == 1)
	_build.remove_at(a)

	# Growth: place outside the grid.
	var edge := Vector3i(-1, -1, -1)
	for z in g.sz:
		for y in g.sy:
			if _station.grid.get_at(0, y, z) != 0:
				edge = Vector3i(0, y, z)
				break
		if edge.x >= 0:
			break
	if edge.x >= 0:
		var w_edge := _station.cell_center_world(edge)
		var outside := edge + Vector3i.LEFT
		_check("growth: cell outside the grid is placeable", _build.check_cell(outside, Blocks.S_HULL) == "")
		_check("growth: place_at works across the grid edge", _build.place_at(outside) == 1)
		_check("growth: old cells keep their world position", _station.cell_center_world(_station.world_to_cell(w_edge)).distance_to(w_edge) < 0.001
			and _station.grid.get_at(_station.world_to_cell(w_edge).x, _station.world_to_cell(w_edge).y, _station.world_to_cell(w_edge).z) != 0)

	# --- overlap with another body --------------------------------------------------------------------
	var oc := _free_cell(_station)
	var rock := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var sph := SphereShape3D.new()
	sph.radius = 0.6
	cs.shape = sph
	rock.add_child(cs)
	_holder.add_child(rock)
	rock.global_position = _station.cell_center_world(oc)
	await physics_frame
	await physics_frame
	_check("check_cell: another body in the cell blocks it", _build.check_cell(oc, Blocks.S_HULL) == "Blocked", _build.check_cell(oc, Blocks.S_HULL))
	_check("place_at: refuses and charges nothing when blocked", _build.place_at(oc) == 0 and _build.message == "Blocked")
	rock.queue_free()
	await physics_frame
	await physics_frame
	_check("check_cell: free again after the body is gone", _build.check_cell(oc, Blocks.S_HULL) == "")

	# --- ship: gating, cap, upgrade -------------------------------------------------------------
	_fresh()
	await physics_frame
	_build.target = _ship
	_check("ship palette gating: armor needs level 2, hull level 1", _build.is_locked(Blocks.ARMOR) and not _build.is_locked(Blocks.HULL) and _build.is_locked(Blocks.LASER))
	var sc := _free_cell(_ship)
	_build.select(Economy.SHIP_PALETTE.find(Blocks.ARMOR))
	_check("ship: locked block is refused with the level", _build.place_at(sc) == 0 and _build.message == "Locked: shipyard level 2", _build.message)
	_build.select(Economy.SHIP_PALETTE.find(Blocks.HULL))
	var sn := _ship.grid.count
	var ss := _steel()
	_check("ship: level 1 block is placed and paid", _build.place_at(sc) == 1 and _ship.grid.count == sn + 1 and absf(_steel() - (ss - 1.0)) < 0.001)
	_check("ship: stats rebuilt after the edit", _ship.initial_count == _ship.grid.count and _ship.hull_fraction() == 1.0)
	_check("ship: remove refunds", _build.remove_at(sc) == 1 and absf(_steel() - ss) < 0.001)
	# Size cap: exactly one block free.
	_build.ship_base_count = _ship.grid.count - Economy.SHIP_BLOCKS_PER_LEVEL * _station.shipyard_level + 1
	_check("cap: one block free", _build.ship_blocks_free() == 1)
	var k1 := _free_cell(_ship)
	_check("cap: the last free block places", _build.place_at(k1) == 1)
	var k2 := _free_cell(_ship)
	_check("cap: the next one is refused", _build.place_at(k2) == 0 and _build.message.begins_with("Ship too big"), _build.message)
	# Upgrade.
	_station.storage[Economy.STEEL] = 150.0
	_station.storage[Economy.PARTS] = 3.0
	var lv0 := _station.shipyard_level
	_check("upgrade: refused without parts, level unchanged", not _build.upgrade_shipyard() and _station.shipyard_level == lv0 and absf(_steel() - 150.0) < 0.001, _build.message)
	_station.storage[Economy.PARTS] = 50.0
	var up_cost := Economy.shipyard_upgrade_cost(lv0)
	_check("upgrade: pays Economy cost and raises the level", _build.upgrade_shipyard() and _station.shipyard_level == lv0 + 1
		and absf(_steel() - (150.0 - (up_cost[Economy.STEEL] as float))) < 0.001 and absf(_station.amount(Economy.PARTS) - (50.0 - (up_cost[Economy.PARTS] as float))) < 0.001, str(_station.storage))
	_check("upgrade: opens armor and lifts the cap", not _build.is_locked(Blocks.ARMOR) and _build.ship_blocks_free() == Economy.SHIP_BLOCKS_PER_LEVEL, str(_build.ship_blocks_free()))
	_build.select(Economy.SHIP_PALETTE.find(Blocks.ARMOR))
	_check("upgrade: armor now places", _build.place_at(_free_cell(_ship)) == 1)
	# The key of the yard works at once, whichever of the two is edited.
	_build.target = _station
	for item: String in Economy.ITEMS:
		_station.storage[item] = 1000.0
	var lv1 := _station.shipyard_level
	_check("upgrade: at once while the station is edited too", _build.upgrade_shipyard() and _station.shipyard_level == lv1 + 1, _build.message)
	_build.target = _ship
	_station.shipyard_level = Economy.SHIPYARD_MAX_LEVEL
	_check("upgrade: stops at the maximum level", not _build.upgrade_shipyard())
	_station.shipyard_level = 1

	# --- mirror -------------------------------------------------------------------------------
	_fresh()
	await physics_frame
	_build.target = _ship
	_build.select(Economy.SHIP_PALETTE.find(Blocks.HULL))
	_build.toggle_mirror()
	_check("mirror: toggles on at the ship", _build.mirror and _build.mirror_active())
	var mc := Vector3i(-999, 0, 0)
	var gs := _ship.grid
	for z in gs.sz:
		for y in gs.sy:
			for x in range(0, gs.sx / 2 - 1):
				var cc := Vector3i(x, y, z)
				var mm := _build.mirror_cell(cc)
				if gs.get_at(x, y, z) == 0 and _ship.can_place(cc) and mm != cc and gs.get_at(mm.x, mm.y, mm.z) == 0 and _ship.can_place(mm):
					mc = cc
					break
			if mc.x != -999:
				break
		if mc.x != -999:
			break
	_check("mirror: found a symmetric spot", mc.x != -999)
	var pair_w := [_ship.cell_center_world(mc), _ship.cell_center_world(_build.mirror_cell(mc))]
	var steel_m := _steel()
	var n_m := _ship.grid.count
	_check("mirror: one click places two blocks", _build.place_at(mc) == 2 and _ship.grid.count == n_m + 2)
	_check("mirror: both are paid", absf(_steel() - (steel_m - 2.0)) < 0.001, str(_steel()))
	var lp0 := _ship.to_local(pair_w[0] as Vector3)
	var lp1 := _ship.to_local(pair_w[1] as Vector3)
	_check("mirror: partner sits at the mirrored x, same y and z", absf(lp0.y - lp1.y) < 0.001 and absf(lp0.z - lp1.z) < 0.001 and absf((lp0.x + lp1.x) * 0.5 - _build._mirror_plane) < 0.001,
		"%s %s plane %f" % [lp0, lp1, _build._mirror_plane])
	_check("mirror: ship axis lies at the CORE middle", absf(_ship.to_local(_ship.com_world()).x - _build._mirror_plane) < 1.0)
	_check("mirror: removing one removes both and refunds both", _build.remove_at(_ship.world_to_cell(pair_w[0] as Vector3)) == 2 and _ship.grid.count == n_m and absf(_steel() - steel_m) < 0.001)
	# Poor: two blocks cost two steel.
	_station.storage[Economy.STEEL] = 1.0
	_check("mirror: refused when the pair is unaffordable", _build.place_at(mc) == 0 and _ship.grid.count == n_m, _build.message)
	_station.storage[Economy.STEEL] = 40.0
	# Mirror across a grid edge (both sides grow).
	var left_edge := Vector3i(-1, -1, -1)
	for z in gs.sz:
		for y in gs.sy:
			if _ship.grid.get_at(0, y, z) != 0 and left_edge.x < 0:
				left_edge = Vector3i(0, y, z)
	if left_edge.x >= 0:
		var out_c := left_edge + Vector3i.LEFT
		var w_out := _ship.cell_center_world(out_c)
		var got := _build.place_at(out_c)
		var ml := _ship.to_local(w_out)
		_check("mirror: pair across the grid edge", got == 2, "got %d %s" % [got, _build.message])
		var w_m := Vector3(2.0 * _build._mirror_plane - ml.x, ml.y, ml.z)
		var mcell := _ship.world_to_cell(_ship.to_global(w_m))
		_check("mirror: partner exists after growth", _ship.grid.get_at(mcell.x, mcell.y, mcell.z) == Blocks.HULL)
	_build.toggle_mirror()
	_build.target = _station
	_check("mirror: the ship's plane is not the station's (each target keeps its own)", not _build.mirror_active() and not _build.mirror)
	_build.target = _ship
	_build.toggle_mirror_axis(1)
	_check("mirror: the ship has the left-right plane only", not _build.mirror_active() and _build.mirror_axes() == 0 and _build.message.contains("left-right only"), _build.message)
	_build.target = _station

	# --- enter, hold still, leave -----------------------------------------------------------------
	_fresh()
	var ctrl := PlayerController.new()
	_holder.add_child(ctrl)
	var cam := ShipCamera.new()
	_holder.add_child(cam)
	cam.ship = _ship
	cam.ctrl = ctrl
	ctrl.ship = _ship
	_build.ctrl = ctrl
	_build.cam = cam
	_ship.global_position = Vector3(0, 0, 40)
	_ship.linear_velocity = Vector3(0, 0, -20)
	await physics_frame
	_ship.global_position = Vector3(0, 0, 900)
	var far_ok := _build.enter()
	_check("enter: far away it opens on the ship", far_ok and _build.target == _ship, _build.message)
	_build.leave()
	_ship.global_position = Vector3(0, 0, 40)
	_ship.linear_velocity = Vector3(0, 0, -20)
	var ev := InputEventKey.new()
	ev.physical_keycode = KEY_B
	ev.keycode = KEY_B
	ev.pressed = true
	_build._unhandled_input(ev)
	_check("enter: B opens the mode", _build.active and _build.target == _station)
	_check("enter: flight controller is switched off", ctrl.process_mode == Node.PROCESS_MODE_DISABLED)
	for i in 120:
		await physics_frame
	_check("enter: ship brakes to a stop", _ship.speed() < 1.0, "speed %.2f" % _ship.speed())
	_ship.cmd_fire = true
	await physics_frame
	_check("enter: ship does not fire", not _ship.cmd_fire and _ship.cmd_brake)
	for i in 60:
		await process_frame
	var dc := cam.global_position.distance_to(_station.com_world())
	_check("camera: orbits the station at its orbit distance", absf(dc - cam.orbit_dist) < 0.5, "%.2f vs %.2f" % [dc, cam.orbit_dist])
	var side := ShipCamera.built_extent(_station)
	_check("camera: starts close enough to see single blocks", cam.orbit_dist <= maxf(side, ShipCamera.ORBIT_START_MIN)
			and cam.orbit_dist > side * 0.5, "%.1f m away, %.1f m built" % [cam.orbit_dist, side])
	_build.cursor = get_root().get_visible_rect().size * 0.5
	await process_frame
	_check("camera: the cursor picks a face of the station", not _build.pick_info.is_empty(), "%s cam %s com %s grid %d/%d/%d off %s fwd %s" % [_build.pick_info, cam.global_position, _station.com_world(), _station.grid.sx, _station.grid.sy, _station.grid.sz, _station.origin_offset, -cam.global_transform.basis.z])
	# Keys and wheel.
	var k3 := InputEventKey.new()
	k3.physical_keycode = KEY_3
	k3.pressed = true
	_build._unhandled_input(k3)
	_check("palette: key 3 selects the third entry", _build.palette_idx == 2)
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_DOWN
	wheel.pressed = true
	wheel.shift_pressed = true
	_build._unhandled_input(wheel)
	_check("palette: shift+wheel steps on", _build.palette_idx == 3)
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	_build._unhandled_input(wheel)
	_build._unhandled_input(wheel)
	_check("palette: shift+wheel wraps and steps back", _build.palette_idx == 1)
	var dist0 := cam.orbit_dist
	wheel.shift_pressed = false
	wheel.position = _build.cursor
	Input.action_release("build_toggle")
	_build._unhandled_input(wheel)
	_check("camera: wheel zooms in", cam.orbit_dist < dist0)

	# Pick from a screen position: the picked block lies under the cursor, not under the centre.
	var vp := get_root().get_visible_rect().size
	var centre := vp * 0.5
	var spots: Array[Vector2] = [centre, centre + Vector2(vp.x * 0.04, 0.0), centre + Vector2(-vp.x * 0.04, vp.y * 0.03), centre + Vector2(vp.x * 0.02, -vp.y * 0.04)]
	cam._fov_now = Tuning.g().fov  # the FOV glides after entering; the screen maths below needs it settled
	# Pin the camera instead of trusting where the wheel zoom left it (it zooms toward the cursor and its focus
	# depends on the frame deltas): look straight at the station centre, no glide pending.
	cam._goal_on = false
	cam.orbit_focus = Vector3.ZERO
	cam._blend_t = 1.0
	for i in 3:
		await process_frame
	var hit_cells: Array[Vector3i] = []
	var near_all := true
	var info := ""
	for sp in spots:
		var spk := _build.pick_at(sp)
		if spk.is_empty():
			continue
		var hc: Vector3i = spk["hit"]
		hit_cells.append(hc)
		var scr := cam.unproject_position(_station.cell_center_world(hc))
		var px := _station.voxel_size / (2.0 * tan(deg_to_rad(cam.fov) * 0.5) * cam.orbit_dist) * vp.y
		info += " %s->%s(%.0f px, cell %.0f px)" % [sp, hc, scr.distance_to(sp), px]
		if scr.distance_to(sp) > maxf(px * 2.0, 6.0):
			near_all = false
	_check("pick: rays through the cursor hit blocks under it", hit_cells.size() >= 3 and near_all, info)
	var distinct := {}
	for hc in hit_cells:
		distinct[hc] = true
	_check("pick: different screen positions pick different blocks", distinct.size() >= 2, info)
	_build.cursor = spots[1]
	await process_frame
	_check("pick: pick_info follows the cursor", _build.pick_info == _build.pick_at(spots[1]) and not _build.pick_info.is_empty())

	# Wheel zoom: towards the cursor, limits.
	var zp := _build.zoom_point()
	var scr0 := cam.unproject_position(zp)
	var d_before := cam.orbit_dist
	wheel.position = spots[1]
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	_build._unhandled_input(wheel)
	await process_frame
	await process_frame
	var scr1 := cam.unproject_position(zp)
	_check("zoom: closer after wheel", cam.orbit_dist < d_before)
	_check("zoom: the point under the cursor stays under it", scr0.distance_to(scr1) < 3.0, "%s -> %s" % [scr0, scr1])
	for i in 80:
		_build._unhandled_input(wheel)
	_check("zoom: stops at the minimum distance", is_equal_approx(cam.orbit_dist, ShipCamera.ORBIT_DIST_MIN) and ShipCamera.ORBIT_DIST_MIN <= 4.0, str(cam.orbit_dist))
	wheel.button_index = MOUSE_BUTTON_WHEEL_DOWN
	for i in 80:
		_build._unhandled_input(wheel)
	_check("zoom: stops at the maximum distance", is_equal_approx(cam.orbit_dist, ShipCamera.ORBIT_DIST_MAX), str(cam.orbit_dist))
	cam.orbit_dist = dist0
	cam.orbit_focus = Vector3.ZERO
	for i in 3:
		await process_frame

	# Focus: F moves the orbit centre onto the block under the cursor, smoothly.
	_build.cursor = spots[1]
	await process_frame
	var want := _station.cell_center_world(_build.pick_info["hit"] as Vector3i)
	var centre0 := _station.com_world() + cam.orbit_focus
	var fk := InputEventKey.new()
	fk.physical_keycode = KEY_F
	fk.keycode = KEY_F
	fk.pressed = true
	_build._unhandled_input(fk)
	await process_frame
	var mid := _station.com_world() + cam.orbit_focus
	_check("focus: glides, not a jump", mid.distance_to(centre0) > 0.0 and mid.distance_to(want) > 0.01 or centre0.distance_to(want) < 0.05, "%s" % mid)
	for i in 900:
		if not cam._goal_on:
			break
		await process_frame
	var centre1 := _station.com_world() + cam.orbit_focus
	_check("focus: F centres the orbit on the block under the cursor", centre1.distance_to(want) < 0.1, "%s vs %s" % [centre1, want])
	_check("focus: moves in close", cam.orbit_dist <= BuildMode.FOCUS_DIST + 0.1 and cam.orbit_dist >= ShipCamera.ORBIT_DIST_MIN, str(cam.orbit_dist))
	var cx := InputEventMouseButton.new()
	cx.button_index = MOUSE_BUTTON_LEFT
	cx.pressed = true
	cx.double_click = true
	cx.position = _build.cursor
	var cnt_dc := _station.grid.count
	# F1 of docs/plan-build-step.md: the double click focus is gone (a second quick click built nothing), F focuses.
	_build._update_pick()
	var placed_dc: Vector3i = _build.pick_info["place"]
	_build._unhandled_input(cx)
	_check("focus: a double click builds and does not move the view", _station.grid.count == cnt_dc + 1 and not cam._goal_on, _build.message)
	cx.pressed = false
	_build._unhandled_input(cx)
	_build.remove_at(placed_dc)
	_build.cursor = centre
	_build._update_pick()

	# Middle drag pans the focus in the view plane.
	var mid_ev := InputEventMouseButton.new()
	mid_ev.button_index = MOUSE_BUTTON_MIDDLE
	mid_ev.pressed = true
	mid_ev.position = centre
	_build._unhandled_input(mid_ev)
	var f_before := cam.orbit_focus
	var mm := InputEventMouseMotion.new()
	mm.position = centre + Vector2(40, 0)
	mm.relative = Vector2(40, 0)
	_build._input(mm)
	mid_ev.pressed = false
	_build._unhandled_input(mid_ev)
	var shift := cam.orbit_focus - f_before
	var right_axis := cam.global_transform.basis.x
	_check("pan: middle drag right moves the focus left in the view plane", shift.length() > 0.01 and shift.normalized().dot(-right_axis) > 0.99, "%s" % shift)
	var f_after := cam.orbit_focus
	mm.relative = Vector2(30, 0)
	_build._input(mm)
	_check("pan: no movement after the button is released", cam.orbit_focus == f_after)

	# Right button: click removes, drag orbits.
	_build.select(Economy.STATION_PALETTE.find(Blocks.S_HULL))
	_build.cursor = spots[1]
	await process_frame
	var cnt_r := _station.grid.count
	var place_ev := InputEventMouseButton.new()
	place_ev.button_index = MOUSE_BUTTON_LEFT
	place_ev.pressed = true
	place_ev.position = spots[1]
	_build._unhandled_input(place_ev)
	place_ev.pressed = false
	_build._unhandled_input(place_ev)
	_check("click: LMB at the cursor places one block", _station.grid.count == cnt_r + 1, _build.message)
	await process_frame
	var under := _build.pick_info
	_check("click: the new block is now under the cursor", not under.is_empty() and _station.grid.get_at((under["hit"] as Vector3i).x, (under["hit"] as Vector3i).y, (under["hit"] as Vector3i).z) == Blocks.S_HULL)
	var rc := under["hit"] as Vector3i
	var yaw0 := cam.orbit_yaw
	var rmb := InputEventMouseButton.new()
	rmb.button_index = MOUSE_BUTTON_RIGHT
	rmb.pressed = true
	rmb.position = spots[1]
	_build._unhandled_input(rmb)
	var jitter := InputEventMouseMotion.new()
	jitter.position = spots[1] + Vector2(2, 1)
	jitter.relative = Vector2(2, 1)
	_build._input(jitter)
	rmb.pressed = false
	_build._unhandled_input(rmb)
	_check("rmb: a click (moved under 5 px) removes the block under the cursor", _station.grid.get_at(rc.x, rc.y, rc.z) == 0 and _station.grid.count == cnt_r, _build.message)
	_check("rmb: a click does not orbit", is_equal_approx(cam.orbit_yaw, yaw0))
	# Drag.
	await process_frame
	_build.cursor = spots[1]
	await process_frame
	var pre := _station.grid.count
	var tgt := _build.pick_info.duplicate()
	rmb.pressed = true
	_build._unhandled_input(rmb)
	jitter.position = spots[1] + Vector2(40, 0)
	jitter.relative = Vector2(40, 0)
	_build._input(jitter)
	rmb.pressed = false
	_build._unhandled_input(rmb)
	_check("rmb: a drag orbits and removes nothing", not is_equal_approx(cam.orbit_yaw, yaw0) and _station.grid.count == pre and not tgt.is_empty(), "yaw %.3f -> %.3f" % [yaw0, cam.orbit_yaw])
	_check("mouse: cursor stays visible in build mode", Input.mouse_mode == Input.MOUSE_MODE_VISIBLE, str(Input.mouse_mode))

	# Place via a click on the current pick.
	_build.select(Economy.STATION_PALETTE.find(Blocks.S_HULL))
	_build.cursor = spots[2]
	await process_frame
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	click.position = spots[2]
	var want_place: Vector3i = _build.pick_info["place"]
	var cnt := _station.grid.count
	var st0 := _steel()
	_build._unhandled_input(click)
	_check("click: LMB under the cursor places one block", _station.grid.count == cnt + 1, _build.message)
	_check("click: it landed in the cell the cursor showed", _station.grid.get_at(want_place.x, want_place.y, want_place.z) == Blocks.S_HULL)
	_check("click: storage went down by the block cost", absf(_steel() - (st0 - 1.0)) < 0.001, str(_steel()))
	click.pressed = false
	_build._unhandled_input(click)
	# Holding LMB without moving places exactly one block; moving the cursor while held adds more.
	_build.select(Economy.STATION_PALETTE.find(Blocks.S_HULL))
	_build.cursor = spots[3]
	await process_frame
	var cnt_h := _station.grid.count
	click.pressed = true
	click.position = spots[3]
	_build._unhandled_input(click)
	for i in 20:
		await physics_frame
		await process_frame
	_check("hold: standing still places one block, not a run", _station.grid.count == cnt_h + 1, "%d msg %s pick %s" % [_station.grid.count - cnt_h, _build.message, _build.pick_info])
	for k in 20:
		var hm := InputEventMouseMotion.new()
		hm.position = spots[3] + Vector2(7.0 * float(k + 1), 2.0 * float(k + 1))
		hm.relative = Vector2(7, 2)
		_build._input(hm)
		for i in 4:
			await physics_frame
			await process_frame
	click.pressed = false
	_build._unhandled_input(click)
	_check("hold: moving the cursor while held paints more, in the same layer", _station.grid.count > cnt_h + 1, "%d" % (_station.grid.count - cnt_h))
	# Tab without a shipyard.
	var yards := _station.grid.count_of(Blocks.SHIPYARD)
	_check("tab: the station has a shipyard", yards > 0)
	_build.switch_target()
	_check("tab: switches to the ship", _build.target_is_ship())
	_build.switch_target()
	_check("tab: and back", _build.target == _station)
	# Esc leaves.
	var esc := InputEventKey.new()
	esc.physical_keycode = KEY_ESCAPE
	esc.keycode = KEY_ESCAPE
	esc.pressed = true
	_build._unhandled_input(esc)
	_check("esc: leaves build mode", not _build.active and ctrl.process_mode == Node.PROCESS_MODE_INHERIT and cam.orbit_target == null)

	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)
