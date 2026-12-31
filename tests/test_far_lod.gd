extends SceneTree
## The far level (src/look/far_lod.gd): 2x2x2 cells to one block, the switch at one screen pixel per voxel with
## hysteresis, one mesh with the body's own material, built when a body first gets far, kept while it is undamaged,
## refreshed at a low rate when it is hit. The grid, the colliders and the damage stay as they are.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_far_lod.gd

const FarLod := preload("res://src/look/far_lod.gd")

var _failed := 0
var _world: Node3D
var _cam: Camera3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	await process_frame
	_run()


func _run() -> void:
	VoxelBody.async_meshing = false
	FarLod.pixel_height = 1440   # headless has no window
	_world = Node3D.new()
	root.add_child(_world)
	_cam = Camera3D.new()
	_cam.fov = 75.0
	_world.add_child(_cam)
	_cam.make_current()
	_test_merge_rule()
	_test_merge_glow()
	_test_fleet_glow()
	_test_merge_native()
	_test_switch_distance()
	_test_far_and_back()
	_test_hysteresis()
	_test_kept_and_refreshed()
	_test_damage_unchanged()
	_test_small_and_headless()
	_test_mounts()
	_test_split()
	await _test_pending_build_ages()
	await _test_by_itself()
	_world.queue_free()
	VoxelBody.async_meshing = true
	FarLod.pixel_height = 0
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## A solid block of hull, `n` cells.
func _block(n: Vector3i, vs := 0.5) -> VoxelBody:
	var g := VoxelGrid.new(n.x, n.y, n.z)
	for x in n.x:
		for y in n.y:
			for z in n.z:
				g.set_at(x, y, z, Blocks.HULL)
	var b := VoxelBody.new()
	_world.add_child(b)
	b.faction = FactionKits.PLAYER
	b.setup(g, vs, false)
	return b


## Puts the camera `d` metres from the surface of the body's bounding sphere and lets the far level look.
func _look_from(b: VoxelBody, d: float) -> void:
	var size := Vector3(b.grid.sx, b.grid.sy, b.grid.sz) * b.voxel_size
	var centre := b.to_global(b.origin_offset + size * 0.5)
	_cam.global_position = centre + Vector3(0, 0, size.length() * 0.5 + d)
	b.far_lod.check(_cam)


func _switch(b: VoxelBody) -> float:
	return FarLod.switch_distance(b.voxel_size, 1440.0, _cam.fov)


func _near_shown(b: VoxelBody) -> int:
	var n := 0
	for mi in b.chunk_meshes():
		if mi.visible:
			n += 1
	return n


## Coarse cell of a merge result at (x, y, z).
func _at(r: Dictionary, x: int, y: int, z: int, what := "cells") -> int:
	var dims := r["dims"] as Vector3i
	var px := dims.x + 2
	var i := (x + 1) + px * (y + 1) + px * (dims.y + 2) * (z + 1)
	if what == "hp":
		return roundi((r["hp"] as PackedFloat32Array)[i])
	return (r[what] as PackedByteArray)[i]


func _test_merge_rule() -> void:
	var g := VoxelGrid.new(9, 2, 2)
	# Coarse cell 0: one cell of eight (under a quarter). 1: two of eight. 2: three armour, two hull. 3: props only.
	g.set_at(0, 0, 0, Blocks.HULL)
	g.set_at(2, 0, 0, Blocks.HULL)
	g.set_at(3, 1, 1, Blocks.HULL)
	g.set_at(4, 0, 0, Blocks.HULL)
	g.set_at(5, 0, 0, Blocks.HULL)
	g.set_at(4, 1, 0, Blocks.ARMOR)
	g.set_at(5, 1, 0, Blocks.ARMOR)
	g.set_at(4, 0, 1, Blocks.ARMOR)
	for y in 2:
		for z in 2:
			g.set_at(6, y, z, Blocks.PIPE)
			g.set_at(7, y, z, Blocks.PIPE)
	g.set_at(8, 0, 0, Blocks.HULL)   # odd size: the last coarse cell has only the cells inside the grid
	g.set_at(8, 1, 0, Blocks.HULL)
	g.paint[g.index(4, 1, 0)] = 0
	g.paint[g.index(5, 1, 0)] = 4
	g.paint[g.index(4, 0, 1)] = 4
	g.hp[g.index(4, 1, 0)] = 10.0
	g.hp[g.index(5, 1, 0)] = 20.0
	g.hp[g.index(4, 0, 1)] = 60.0
	g.shade[g.index(4, 1, 0)] = 200
	var r := FarLod.merge_gd(g.cells, g.hp, g.shade, g.paint, Vector3i(g.sx, g.sy, g.sz))
	var dims := r["dims"] as Vector3i
	_check("merge: half the size, rounded up", dims == Vector3i(5, 1, 1), str(dims))
	_check("merge: one of eight is empty", _at(r, 0, 0, 0) == 0, str(_at(r, 0, 0, 0)))
	_check("merge: a quarter is filled", _at(r, 1, 0, 0) == Blocks.HULL, str(_at(r, 1, 0, 0)))
	_check("merge: the majority decides the block", _at(r, 2, 0, 0) == Blocks.ARMOR, str(_at(r, 2, 0, 0)))
	_check("merge: and the paint, of the winning block", _at(r, 2, 0, 0, "paint") == 4, str(_at(r, 2, 0, 0, "paint")))
	_check("merge: mean hit points of the winning block", _at(r, 2, 0, 0, "hp") == 30, str(_at(r, 2, 0, 0, "hp")))
	_check("merge: shade of its first cell", _at(r, 2, 0, 0, "shade") == 200, str(_at(r, 2, 0, 0, "shade")))
	_check("merge: props do not fill", _at(r, 3, 0, 0) == 0, str(_at(r, 3, 0, 0)))
	_check("merge: a quarter at the odd edge", _at(r, 4, 0, 0) == Blocks.HULL, str(_at(r, 4, 0, 0)))


## Lamps win the coarse blocks at every fourth position (x + y + z), LIGHT before the others; elsewhere they count as
## any block, so one lamp does not light up eight cells of hull.
func _test_merge_glow() -> void:
	var g := VoxelGrid.new(10, 4, 4)
	for x in g.sx:
		for y in g.sy:
			for z in g.sz:
				if x < 8:
					g.set_at(x, y, z, Blocks.HULL)
	# Coarse (0, 0, 0), a lamp position: one light in a hull.
	g.set_at(1, 1, 1, Blocks.LIGHT)
	g.paint[g.index(1, 1, 1)] = 3
	g.hp[g.index(1, 1, 1)] = 5.0
	# (1, 0, 0), not one: the same.
	g.set_at(3, 1, 1, Blocks.LIGHT)
	# (3, 1, 0): one light against four accents.
	for y in 2:
		for z in 2:
			g.set_at(6, 2 + y, z, Blocks.ACCENT)
	g.set_at(7, 2, 0, Blocks.LIGHT)
	# (2, 1, 1): a core.
	g.set_at(4, 2, 2, Blocks.CORE)
	# (1, 1, 0), no lamp position, mostly lights.
	for x in 2:
		for y in 2:
			g.set_at(2 + x, 2 + y, 0, Blocks.LIGHT)
	g.set_at(2, 2, 1, Blocks.LIGHT)
	# (4, 0, 0): a lone light.
	g.set_at(8, 0, 0, Blocks.LIGHT)
	var r := FarLod.merge_gd(g.cells, g.hp, g.shade, g.paint, Vector3i(g.sx, g.sy, g.sz))
	_check("glow: a light wins its block at a lamp position", _at(r, 0, 0, 0) == Blocks.LIGHT, str(_at(r, 0, 0, 0)))
	_check("glow: with its own paint and hit points", _at(r, 0, 0, 0, "paint") == 3 and _at(r, 0, 0, 0, "hp") == 5, "%d %d" % [_at(r, 0, 0, 0, "paint"), _at(r, 0, 0, 0, "hp")])
	_check("glow: elsewhere one lamp does not light a hull block", _at(r, 1, 0, 0) == Blocks.HULL, str(_at(r, 1, 0, 0)))
	_check("glow: LIGHT before the other glowing cells", _at(r, 3, 1, 0) == Blocks.LIGHT, str(_at(r, 3, 1, 0)))
	_check("glow: a core wins its block at a lamp position", _at(r, 2, 1, 1) == Blocks.CORE, str(_at(r, 2, 1, 1)))
	_check("glow: a block that is mostly lamps stays lit anywhere", _at(r, 1, 1, 0) == Blocks.LIGHT, str(_at(r, 1, 1, 0)))
	_check("glow: a lone cell still fills nothing", _at(r, 4, 0, 0) == 0, str(_at(r, 4, 0, 0)))


## Exposed area of the LIGHT cells of a grid, in cell faces.
func _light_faces(cells: PackedByteArray, dims: Vector3i, border: int) -> int:
	var solid := VoxelMesher.solid_table()
	var px := dims.x + 2 * border
	var py := dims.y + 2 * border
	var n := 0
	for x in dims.x:
		for y in dims.y:
			for z in dims.z:
				if cells[(x + border) + px * (y + border) + px * py * (z + border)] != Blocks.LIGHT:
					continue
				for d: Vector3i in [Vector3i.LEFT, Vector3i.RIGHT, Vector3i.UP, Vector3i.DOWN, Vector3i.FORWARD, Vector3i.BACK]:
					var q := Vector3i(x, y, z) + d
					if q.x < 0 or q.y < 0 or q.z < 0 or q.x >= dims.x or q.y >= dims.y or q.z >= dims.z \
							or solid[cells[(q.x + border) + px * (q.y + border) + px * py * (q.z + border)]] == 0:
						n += 1
	return n


## Over the whole fleet the far level glows about like the near one: exposed LIGHT area within 0.8..1.3 of near, no ship
## above twice its own, and no ship that has lights near and none far.
func _test_fleet_glow() -> void:
	Fleet.warm_up()
	var near := 0
	var far := 0
	var ships := 0
	var over := ""
	var dark := ""
	for cls in ShipClasses.all():
		for fac in Factions.all():
			var g := Fleet.blueprint(cls.id, fac.id, 1)["grid"] as VoxelGrid
			var dims := Vector3i(g.sx, g.sy, g.sz)
			var m := FarLod.merge_gd(g.cells, g.hp, g.shade, g.paint, dims)
			var a := _light_faces(g.cells, dims, 1)
			var b := 4 * _light_faces(m["cells"] as PackedByteArray, m["dims"] as Vector3i, 1)
			ships += 1
			near += a
			far += b
			if a > 0 and b == 0:
				dark += " %s/%s" % [cls.id, fac.id]
			if b > 2 * a:
				over += " %s/%s %d/%d" % [cls.id, fac.id, b, a]
	var ratio := float(far) / float(maxi(near, 1))
	print("INFO fleet glow: %d ships, near %d, far %d, ratio %.2f" % [ships, near, far, ratio])
	_check("fleet glow: far light area like near", ships == 40 and near > 0 and ratio >= 0.8 and ratio <= 1.3, "%.2f" % ratio)
	_check("fleet glow: no ship above twice", over == "", over)
	_check("fleet glow: no lit ship goes dark", dark == "", dark)


func _test_merge_native() -> void:
	if not NativeCore.available():
		print("SKIP merge: native equals GDScript (no library)")
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var ids := [0, 0, 0, Blocks.HULL, Blocks.ARMOR, Blocks.ROCK, Blocks.PIPE, Blocks.LIGHT, Blocks.ACCENT, Blocks.CORE]
	var bad := ""
	for dims: Vector3i in [Vector3i(1, 1, 1), Vector3i(2, 3, 5), Vector3i(17, 16, 15), Vector3i(33, 9, 20)]:
		var g := VoxelGrid.new(dims.x, dims.y, dims.z)
		for x in dims.x:
			for y in dims.y:
				for z in dims.z:
					var i := g.index(x, y, z)
					g.cells[i] = ids[rng.randi() % ids.size()]
					g.hp[i] = rng.randf() * 80.0
					g.shade[i] = rng.randi() % 256
					g.paint[i] = (rng.randi() % 4) * (rng.randi() % 2)
		var a := FarLod.merge_gd(g.cells, g.hp, g.shade, g.paint, dims)
		var b := NativeCore.merge_cells(g.cells, g.hp, g.shade, g.paint, dims)
		for key: String in ["dims", "cells", "hp", "shade", "paint"]:
			if a[key] != b.get(key):
				bad += " %s of %s" % [key, dims]
	_check("merge: native equals GDScript", bad == "", bad)


func _test_switch_distance() -> void:
	var d := FarLod.switch_distance(0.5, 1440.0, 75.0)
	_check("switch: 0.5 m blocks at 1440p and fov 75", absf(d - 469.2) < 0.5, str(d))
	_check("switch: twice the block, twice the distance", is_equal_approx(FarLod.switch_distance(1.0, 1440.0, 75.0), 2.0 * d), "")
	_check("switch: zoomed in, later", FarLod.switch_distance(0.5, 1440.0, 30.0) > 2.5 * d, str(FarLod.switch_distance(0.5, 1440.0, 30.0)))
	_check("switch: a lower window, sooner", is_equal_approx(FarLod.switch_distance(0.5, 720.0, 75.0), 0.5 * d), "")


func _test_far_and_back() -> void:
	var b := _block(Vector3i(20, 12, 34))
	var ds := _switch(b)
	_look_from(b, ds * 0.5)
	_check("near: no far mesh is built", b.far_lod.mesh_node() == null and not b.far_lod.showing, "")
	var near_shown := _near_shown(b)
	_look_from(b, ds * 2.0)
	var mi: MeshInstance3D = b.far_lod.mesh_node()
	_check("far: one mesh is drawn", b.far_lod.showing and mi != null and mi.visible and mi.mesh != null, "")
	_check("far: the chunks are hidden", _near_shown(b) == 0 and near_shown > 1, "%d of %d" % [_near_shown(b), near_shown])
	_check("far: the body's own material", mi.material_override == b.chunk_meshes()[0].material_override, "")
	var arrays := (mi.mesh as ArrayMesh).surface_get_arrays(0)
	var box := AABB(b.origin_offset, Vector3(20, 12, 34) * 0.5)
	var got := (mi.mesh as ArrayMesh).get_aabb()
	_check("far: the block is as big as before", got.position.is_equal_approx(box.position) and got.size.is_equal_approx(box.size), "%s, near %s" % [got, box])
	var tex := arrays[Mesh.ARRAY_CUSTOM0] as PackedFloat32Array
	var u := 0.0
	for i in range(0, tex.size(), 3):
		u = maxf(u, maxf(tex[i], tex[i + 1]))
	_check("far: texture coordinates stay in voxels of the body", u >= 34.0, str(u))
	var cust := arrays[Mesh.ARRAY_CUSTOM1] as PackedFloat32Array
	_check("far: edge data for the machined-block shader", cust.size() == (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() * 4, str(cust.size()))
	var far_tris := (arrays[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
	var near_tris := 0
	for m in b.chunk_meshes():
		near_tris += ((m.mesh as ArrayMesh).surface_get_arrays(0)[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
	_check("far: about a quarter of the triangles", far_tris * 3 < near_tris, "%d of %d" % [far_tris, near_tris])
	_look_from(b, ds * 0.9)
	_check("near again: chunks shown, far mesh hidden", not b.far_lod.showing and not mi.visible and _near_shown(b) == near_shown, "")
	b.free()


func _test_hysteresis() -> void:
	var b := _block(Vector3i(20, 12, 34))
	var ds := _switch(b)
	_look_from(b, ds * 1.05)
	_check("hysteresis: just beyond stays near", not b.far_lod.showing, "")
	_look_from(b, ds * 1.2)
	_check("hysteresis: well beyond goes far", b.far_lod.showing, "")
	_look_from(b, ds * 1.05)
	_check("hysteresis: just beyond stays far", b.far_lod.showing, "")
	_look_from(b, ds * 0.98)
	_check("hysteresis: under the distance comes near", not b.far_lod.showing, "")
	b.free()


func _test_kept_and_refreshed() -> void:
	var b := _block(Vector3i(20, 12, 34))
	var ds := _switch(b)
	_look_from(b, ds * 2.0)
	var mi: MeshInstance3D = b.far_lod.mesh_node()
	var first := mi.mesh
	_look_from(b, ds * 0.5)
	_look_from(b, ds * 2.0)
	_check("kept: an undamaged body keeps its far mesh", mi.mesh == first, "")
	var cut: Array[Vector3i] = []
	for y in 12:
		for z in 34:
			for x in range(16, 20):
				cut.append(Vector3i(x, y, z))
	b.remove_cells(cut)
	b.flush_meshing()
	_check("damaged: new chunk meshes stay hidden while far", _near_shown(b) == 0, str(_near_shown(b)))
	_look_from(b, ds * 2.0)
	_check("damaged: not rebuilt at once", mi.mesh == first, "")
	b.far_lod.age_ticks(FarLod.REFRESH_TICKS)
	_look_from(b, ds * 2.0)
	_check("damaged: rebuilt at a low rate", mi.mesh != first and mi.mesh.get_aabb().size.x < first.get_aabb().size.x, str(mi.mesh.get_aabb()))
	# Damaged while near, long ago built: the old state must not show when the body goes away.
	_look_from(b, ds * 0.5)
	b.far_lod.age_ticks(FarLod.REFRESH_TICKS)
	var second := mi.mesh
	var more: Array[Vector3i] = []
	for y in 12:
		for z in 34:
			for x in range(12, 16):
				more.append(Vector3i(x, y, z))
	b.remove_cells(more)
	_look_from(b, ds * 2.0)
	_check("damaged while near: far again with the new state", b.far_lod.showing and mi.mesh != second and mi.mesh.get_aabb().size.x < second.get_aabb().size.x, str(mi.mesh.get_aabb()))
	b.free()


func _test_damage_unchanged() -> void:
	var a := _block(Vector3i(20, 12, 34))
	var b := _block(Vector3i(20, 12, 34))
	_look_from(b, _switch(b) * 2.0)
	var shapes := PhysicsServer3D.body_get_shape_count(a.get_rid())
	_check("colliders: the same shapes while far", PhysicsServer3D.body_get_shape_count(b.get_rid()) == shapes and shapes > 0, "%d, near %d" % [PhysicsServer3D.body_get_shape_count(b.get_rid()), shapes])
	for body: VoxelBody in [a, b]:
		body.damage_typed(body.to_global(Vector3.ZERO), 2.5, 400.0, 0)
	_check("damage: the same cells and hit points", a.grid.cells == b.grid.cells and a.grid.hp == b.grid.hp and a.grid.count < 20 * 12 * 34, str(a.grid.count))
	a.free()
	b.free()


func _test_small_and_headless() -> void:
	var b := _block(Vector3i(5, 5, 5))
	_look_from(b, _switch(b) * 4.0)
	_check("small bodies stay as they are", not b.far_lod.showing and b.far_lod.mesh_node() == null, "")
	b.free()
	b = _block(Vector3i(20, 12, 34))
	FarLod.pixel_height = 0
	_look_from(b, 20000.0)
	_check("headless has no pixels: never far", not b.far_lod.showing, "")
	FarLod.pixel_height = 1440
	b.free()


func _test_mounts() -> void:
	var g := VoxelGrid.new(24, 10, 24)
	for z in 24:
		for x in 24:
			for y in 2:
				g.set_at(x, y, z, Blocks.HULL)
	Modules.stamp(g, Vector3i(5, 2, 5), Blocks.TURRET, 0)
	var b := VoxelBody.new()
	_world.add_child(b)
	b.faction = FactionKits.PLAYER
	b.setup(g, 0.5, false)
	var ms := MountSystem.attach(b)
	var ds := _switch(b)
	_look_from(b, ds * 1.3)
	_check("mounts: still there at the switch", b.far_lod.showing and not ms.far_hidden, "")
	_look_from(b, ds * 2.05)
	_check("mounts: still there just beyond twice the distance", not ms.far_hidden, "")
	_look_from(b, ds * 2.5)
	_check("mounts: left out at half a pixel per voxel", ms.far_hidden, "")
	_look_from(b, ds * 2.05)
	_check("mounts: stay out on the way back, no flicker", ms.far_hidden, "")
	_look_from(b, ds * 1.9)
	_check("mounts: there again under twice the distance", not ms.far_hidden, "")
	_look_from(b, ds * 2.5)
	_look_from(b, ds * 0.5)
	_check("mounts: back when near", not ms.far_hidden, "")
	b.free()


## A far body cut in two: its far mesh still has the part that now flies on its own.
func _test_split() -> void:
	var b := _block(Vector3i(20, 12, 34))
	var ds := _switch(b)
	_look_from(b, ds * 2.0)
	var cut: Array[Vector3i] = []
	var removed := PackedInt32Array()
	for y in 12:
		for z in 34:
			for x in range(10, 12):
				cut.append(Vector3i(x, y, z))
				removed.append(b.grid.index(x, y, z))
	b.remove_cells(cut)
	var before := _world.get_child_count()
	var sr := b._split_off(removed)
	_check("split: a piece breaks off", (sr["pieces"] as int) == 1 and _world.get_child_count() == before + 1, str(sr))
	_check("split: the severed part is not drawn twice", not b.far_lod.showing or b.far_lod.mesh_node().mesh.get_aabb().size.x <= 5.0,
			str(b.far_lod.mesh_node().mesh.get_aabb()))
	var mesh := b.far_lod.mesh_node().mesh
	_look_from(b, ds * 2.0)
	_check("split: no rebuild right after the last one", b.far_lod.mesh_node().mesh == mesh and not b.far_lod.showing, "")
	b.far_lod.age_ticks(FarLod.REFRESH_TICKS)
	_look_from(b, ds * 2.0)
	_check("split: then far again, without the piece", b.far_lod.showing and b.far_lod.mesh_node().mesh.get_aabb().size.x <= 5.0,
			str(b.far_lod.mesh_node().mesh.get_aabb()))
	# A crumbling body loses the next piece at once: still one build per REFRESH_TICKS.
	mesh = b.far_lod.mesh_node().mesh
	cut.clear()
	removed.clear()
	for y in 12:
		for z in 34:
			for x in range(6, 8):
				cut.append(Vector3i(x, y, z))
				removed.append(b.grid.index(x, y, z))
	b.remove_cells(cut)
	b._split_off(removed)
	_look_from(b, ds * 2.0)
	_check("split: crumbling on, not rebuilt at once", b.far_lod.mesh_node().mesh == mesh and not b.far_lod.showing, "")
	b.far_lod.age_ticks(FarLod.REFRESH_TICKS)
	_look_from(b, ds * 2.0)
	_check("split: crumbling on, rebuilt after its turn", b.far_lod.showing and b.far_lod.mesh_node().mesh != mesh
			and b.far_lod.mesh_node().mesh.get_aabb().size.x <= 3.0, str(b.far_lod.mesh_node().mesh.get_aabb()))
	while _world.get_child_count() > before:
		_world.get_child(_world.get_child_count() - 1).free()
	b.free()


## A build still pending when the body comes near is as old as its start, not as its take.
func _test_pending_build_ages() -> void:
	VoxelBody.async_meshing = true
	var b := _block(Vector3i(20, 12, 34))
	b.flush_meshing()
	var ds := _switch(b)
	_cam.global_position = Vector3(0, 0, 40)
	await physics_frame
	_look_from(b, ds * 2.0)
	_check("pending: a build is under way", b.far_lod.mesh_node() == null, "")
	_look_from(b, ds * 0.5)
	var cut: Array[Vector3i] = []
	for y in 12:
		for z in 34:
			for x in range(16, 20):
				cut.append(Vector3i(x, y, z))
	b.remove_cells(cut)
	b.flush_meshing()
	OS.delay_msec(100)
	await physics_frame
	b.far_lod.age_ticks(FarLod.REFRESH_TICKS)
	_look_from(b, ds * 2.0)
	var mi: MeshInstance3D = b.far_lod.mesh_node()
	_check("pending: the old build is taken", mi != null and mi.mesh != null, "")
	_check("pending: and not shown as fresh", not b.far_lod.showing or mi.mesh.get_aabb().size.x < 9.0, str(mi.mesh.get_aabb()))
	for i in 60:
		OS.delay_msec(5)
		await physics_frame
		_look_from(b, ds * 2.0)
		if b.far_lod.showing:
			break
	_check("pending: then far with the new state", b.far_lod.showing and mi.mesh.get_aabb().size.x < 9.0, str(mi.mesh.get_aabb()))
	b.free()


## Without a call: the far level looks at the camera by itself, also for a body whose own tick is off.
func _test_by_itself() -> void:
	VoxelBody.async_meshing = true
	var b := _block(Vector3i(20, 12, 34))
	b.flush_meshing()
	await physics_frame
	await physics_frame
	_check("settled body: its own tick is off", not b.is_physics_processing(), "")
	_cam.global_position = Vector3(0, 0, _switch(b) * 3.0)
	for i in 60:
		OS.delay_msec(5)
		await physics_frame
		if b.far_lod.showing:
			break
	_check("goes far by itself, built on a worker", b.far_lod.showing, "")
	_cam.global_position = Vector3(0, 0, 40)
	for i in 30:
		await physics_frame
		if not b.far_lod.showing:
			break
	_check("comes near by itself", not b.far_lod.showing and _near_shown(b) > 0, "")
	b.queue_free()
	await physics_frame
