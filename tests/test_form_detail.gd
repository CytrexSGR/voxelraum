extends SceneTree
## The detail instances of the form look on the scene side (detail_layer.gd): what the nodes hold is what the mesher lists, through
## damage, emptying, a new setup, another faction, a switch of the look, leaving the tree and free. Run:
## godot --audio-driver Dummy --headless --path . --script tests/test_form_detail.gd

const FormMeshes := preload("res://src/look/form_meshes.gd")
const DetailLayer := preload("res://src/look/detail_layer.gd")
const Kind := preload("res://src/look/form_mesher.gd").Kind
const STRIDE := 20
const SECTOR := 4

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	PartModels.dir_override = "res://no_models/"  # checks the drawing without model files; test_part_models has the models
	_run.call_deferred()


## What the mesher lists for the body as it is now: Vector4i(sector, kind) -> instance buffer, in the layer's order.
func _expected(b: VoxelBody) -> Dictionary:
	var out := {}
	var g := b.grid
	var layers := FactionKits.get_kit(b.faction).role_layer()
	var n := Vector3i(g.sx + 15, g.sy + 15, g.sz + 15) / 16
	var sectors := (n + Vector3i.ONE * (SECTOR - 1)) / SECTOR
	for sz in sectors.z:
		for sy in sectors.y:
			for sx in sectors.x:
				for dz in SECTOR:
					for dy in SECTOR:
						for dx in SECTOR:
							var c := Vector3i(sx, sy, sz) * SECTOR + Vector3i(dx, dy, dz)
							if c.x >= n.x or c.y >= n.y or c.z >= n.z:
								continue
							var from := c * 16
							var snap := MeshSnap.take(g, from.x, from.y, from.z, mini(from.x + 16, g.sx), mini(from.y + 16, g.sy), mini(from.z + 16, g.sz))
							var res: Dictionary = MeshJobs.compute(snap, 0, 0, 1, b.voxel_size, b.origin_offset, false, false, layers)["res"]
							var detail: Dictionary = res.get("detail", {})
							for kind: int in detail:
								var key := Vector4i(sx, sy, sz, kind)
								var buf: PackedFloat32Array = out.get(key, PackedFloat32Array())
								buf.append_array(detail[kind] as PackedFloat32Array)
								out[key] = buf
	return out


func _layer(b: VoxelBody) -> Node3D:
	for c in b.get_children():
		if c is DetailLayer and not c.is_queued_for_deletion():
			return c as Node3D
	return null


func _nodes(b: VoxelBody) -> Array[MultiMeshInstance3D]:
	var out: Array[MultiMeshInstance3D] = []
	var layer := _layer(b)
	if layer != null:
		for c in layer.get_children():
			out.append(c as MultiMeshInstance3D)
	return out


func _kind_of(mmi: MultiMeshInstance3D) -> int:
	for k in Kind.COUNT:
		if mmi.multimesh.mesh == FormMeshes.mesh(k):
			return k
	return -1


## Empty string when the nodes hold exactly what the mesher lists.
func _mismatch(b: VoxelBody) -> String:
	var want := _expected(b)
	var have := _nodes(b)
	if have.size() != want.size():
		return "%d nodes, %d sector kinds" % [have.size(), want.size()]
	var side := SECTOR * 16.0 * b.voxel_size
	for mmi in have:
		var mm := mmi.multimesh
		var at := Vector3i(((mm.custom_aabb.get_center() - b.origin_offset) / side).floor())
		var key := Vector4i(at.x, at.y, at.z, _kind_of(mmi))
		if not want.has(key):
			return "node for %s not listed" % str(key)
		var buf: PackedFloat32Array = want[key]
		if mm.visible_instance_count != buf.size() / STRIDE:
			return "%s draws %d of %d" % [str(key), mm.visible_instance_count, buf.size() / STRIDE]
		if mm.buffer.slice(0, buf.size()) != buf:
			return "%s holds other instances" % str(key)
		for i in mm.visible_instance_count:
			var o := Vector3(buf[i * STRIDE + 3], buf[i * STRIDE + 7], buf[i * STRIDE + 11])
			if not mm.custom_aabb.has_point(o):
				return "%s: instance at %s outside its bounds" % [str(key), str(o)]
		want.erase(key)
	return ""


func _count(b: VoxelBody) -> int:
	var n := 0
	for mmi in _nodes(b):
		n += mmi.multimesh.visible_instance_count
	return n


func _ids(b: VoxelBody) -> Dictionary:
	var out := {}
	for mmi in _nodes(b):
		out[mmi.get_instance_id()] = true
	return out


func _body(g: VoxelGrid, vs: float, trimesh := true) -> VoxelBody:
	var b := VoxelBody.new()
	b.drop_detached = true
	b.faction = FactionKits.PLAYER
	root.add_child(b)
	b.setup(g, vs, trimesh)
	b.flush_meshing()
	return b


## Every cell of a box of the grid that is filled.
func _cells(g: VoxelGrid, from: Vector3i, to: Vector3i) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for x in range(from.x, mini(to.x, g.sx)):
		for y in range(from.y, mini(to.y, g.sy)):
			for z in range(from.z, mini(to.z, g.sz)):
				if g.get_at(x, y, z) != 0:
					out.append(Vector3i(x, y, z))
	return out


## A switch of the look as Look.set_level does it, without writing the settings file.
func _switch(to: Look.Level, b: VoxelBody = null) -> void:
	Look.boot()
	Look.level = to
	VoxelBody.refresh_materials()
	FactionKits.refresh_materials()
	if b != null:
		b.look_changed()


## A small deck with windows and one pipe.
func _props_grid() -> VoxelGrid:
	var g := VoxelGrid.new(8, 3, 8)
	for x in 8:
		for z in 8:
			g.set_at(x, 0, z, Blocks.HULL, 128)
			g.set_at(x, 1, z, Blocks.GLASS if x == 0 else Blocks.HULL, 128)
	g.set_at(3, 2, 3, Blocks.PIPE, 128, Modules.from_face(Vector3i.UP, 0))
	return g


## A hull several chunks long with windows.
func _ship_grid() -> VoxelGrid:
	var g := VoxelGrid.new(40, 6, 12)
	for x in 40:
		for y in 6:
			for z in 12:
				g.set_at(x, y, z, Blocks.GLASS if z == 0 and y == 3 else Blocks.HULL, 128)
	return g


func _surface(b: VoxelBody, ci: int) -> Array:
	var mi := b._chunk_mesh[ci] as MeshInstance3D
	return [] if mi == null or mi.mesh == null else (mi.mesh as ArrayMesh).surface_get_arrays(0)


func _station() -> VoxelGrid:
	return StationComposer.compose(1, "shipwrights", 101, 1)


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	_switch(Look.Level.FULL)
	var nodes_before := int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))

	var b := _body(_station(), 1.0)
	var total := _count(b)
	_check("a station carries detail", total > 500, str(total))
	_check("the nodes hold what the mesher lists", _mismatch(b) == "", _mismatch(b))
	var kinds := {}
	for mmi in _nodes(b):
		kinds[_kind_of(mmi)] = true
	_check("more than four kinds, far fewer nodes than chunk and kind pairs", kinds.size() > 4 and _nodes(b).size() < 120, "%d kinds, %d nodes" % [kinds.size(), _nodes(b).size()])
	var wrong := ""
	for mmi in _nodes(b):
		var k := _kind_of(mmi)
		var shadow := mmi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		if shadow != FormMeshes.casts_shadow(k) or mmi.visibility_range_end <= FormMeshes.cut_distance(k, 1.0):
			wrong += " %d" % k
		var reach := (mmi.material_override as ShaderMaterial).get_shader_parameter("reach") as float
		var share := (mmi.multimesh.mesh.surface_get_arrays(0)[Mesh.ARRAY_TEX_UV2] as PackedVector2Array)[0].x
		if not is_equal_approx(reach * share, FormMeshes.cut_distance(k, 1.0)):
			wrong += " %d(reach)" % k
	_check("shadows and distances per kind", wrong == "", wrong)
	_check("small things end before windows and masts, ships before stations",
		FormMeshes.cut_distance(Kind.LIGHT, 1.0) < FormMeshes.cut_distance(Kind.WINDOW, 1.0)
		and FormMeshes.cut_distance(Kind.HATCH, 1.0) < FormMeshes.cut_distance(Kind.MAST, 1.0)
		and FormMeshes.cut_distance(Kind.WINDOW, 0.5) < FormMeshes.cut_distance(Kind.WINDOW, 1.0))

	# Damage and building rewrite buffers, the nodes stay.
	var ids := _ids(b)
	b.remove_cells(_cells(b.grid, Vector3i(20, 20, 20), Vector3i(50, 60, 50)))
	b.flush_meshing()
	_check("after damage the nodes hold what the mesher lists", _mismatch(b) == "", _mismatch(b))
	var kept := 0
	for id: int in _ids(b):
		kept += 1 if ids.has(id) else 0
	_check("a rebuild keeps the nodes", kept == mini(ids.size(), _nodes(b).size()) and kept > 0, "%d of %d" % [kept, ids.size()])

	# Without flush_meshing the layer writes at the end of the frame, with the meshing on worker threads as in the game.
	VoxelBody.async_meshing = true
	b.remove_cells(_cells(b.grid, Vector3i(0, 0, 0), Vector3i(87, 30, 111)))
	var until := Time.get_ticks_msec() + 30000
	while (b._dirty_any or not b._inflight.is_empty() or not b._ready_results.is_empty()) and Time.get_ticks_msec() < until:
		OS.delay_msec(2)
		await physics_frame
	await process_frame
	await process_frame
	VoxelBody.async_meshing = false
	_check("worker meshing updates the nodes by itself", _mismatch(b) == "", _mismatch(b))

	# Emptied chunks leave nothing behind.
	b.remove_cells(_cells(b.grid, Vector3i(0, 0, 0), Vector3i(87, 78, 56)))
	b.flush_meshing()
	_check("an emptied half leaves no node", _mismatch(b) == "", _mismatch(b))

	# Another faction: other materials, same rule.
	var mat := _nodes(b)[0].material_override
	b.set_faction(FactionKits.PIRATE)
	b.flush_meshing()
	var stale := 0
	for mmi in _nodes(b):
		stale += 1 if mmi.material_override == mat else 0
	_check("set_faction restyles every node", stale == 0 and _mismatch(b) == "", "%d stale %s" % [stale, _mismatch(b)])

	# The body hides, moves, leaves the tree and comes back.
	b.visible = false
	var shown := 0
	for mmi in _nodes(b):
		shown += 1 if mmi.is_visible_in_tree() else 0
	_check("a hidden body hides its detail", shown == 0, str(shown))
	b.visible = true
	ids = _ids(b)
	root.remove_child(b)
	var holder := Node3D.new()
	root.add_child(holder)
	holder.add_child(b)
	await process_frame
	b.flush_meshing()
	_check("leaving and entering the tree keeps the detail", _ids(b) == ids and _mismatch(b) == "", _mismatch(b))
	_check("the nodes are interpolated with the body", _nodes(b)[0].is_physics_interpolated())

	# The levels of the look.
	var full_end := _nodes(b)[0].visibility_range_end
	var first_kind := _kind_of(_nodes(b)[0])
	var full_cut := FormMeshes.cut_distance(first_kind, 1.0)
	_switch(Look.Level.REDUCED, b)
	var shadows := 0
	for mmi in _nodes(b):
		shadows += 1 if mmi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF else 0
	_check("reduced: no shadows from detail", shadows == 0 and not _nodes(b).is_empty(), str(shadows))
	_check("reduced: half the distance", is_equal_approx(FormMeshes.cut_distance(first_kind, 1.0), full_cut * 0.5)
		and _nodes(b)[0].visibility_range_end < full_end)
	_switch(Look.Level.PLAIN, b)
	_check("plain: no detail", _nodes(b).is_empty(), str(_nodes(b).size()))
	_switch(Look.Level.FULL, b)
	_check("full again: the detail is back", _count(b) > 0 and _mismatch(b) == "", _mismatch(b))

	# Switched while out of the tree, as the home system is while the player is away.
	var away := _body(_props_grid(), 1.0)
	var props := PropRenderer.attach(away)
	for to: Look.Level in [Look.Level.PLAIN, Look.Level.FULL]:
		root.remove_child(away)
		_switch(to)
		root.add_child(away)
		await process_frame
		var on := to != Look.Level.PLAIN
		var mm := props.instance_of(Blocks.PIPE).multimesh
		_check("%s while away: the chunks are built for it on the way back" % Look.NAMES[to], (_count(away) > 0) == on and (_layer(away) == null or _mismatch(away) == "" or not on),
				"%d details" % _count(away))
		_check("%s while away: so are the props" % Look.NAMES[to], (mm.mesh.surface_get_material(0) is ShaderMaterial) == on, str(mm.mesh.surface_get_material(0)))
	away.free()

	# A second body of the same hull takes over what the first has built (a wreck of the ship that died).
	var first := _body(_ship_grid(), 0.5, false)
	var hit := _cells(first.grid, Vector3i(0, 0, 0), Vector3i(3, 3, 3))
	first.remove_cells(hit)  # not remeshed yet: those chunks must be built, not taken
	var twin := VoxelBody.new()
	twin.faction = first.faction
	twin.origin_offset = first.origin_offset
	root.add_child(twin)
	twin.setup(first.grid.copy(), 0.5, false, true, first)
	twin.flush_meshing()
	var fresh := _body(first.grid.copy(), 0.5, false)
	var shared := 0
	var wrong_chunks := 0
	for ci in fresh._chunk_mesh.size():
		var a := _surface(twin, ci)
		var f := _surface(fresh, ci)
		if a != f:
			wrong_chunks += 1
		var mine := twin._chunk_mesh[ci] as MeshInstance3D
		var theirs := first._chunk_mesh[ci] as MeshInstance3D
		shared += 1 if mine != null and theirs != null and mine.mesh != null and mine.mesh == theirs.mesh else 0
	_check("a twin shows what a fresh build shows", wrong_chunks == 0 and _mismatch(twin) == "", "%d chunks differ %s" % [wrong_chunks, _mismatch(twin)])
	_check("a twin shares the meshes of the chunks the first is up to date with", shared > 0, str(shared))
	_check("a twin has the colliders of a fresh build", twin.get_shape_owners().size() == fresh.get_shape_owners().size() and not fresh.get_shape_owners().is_empty(),
			"%d %d" % [twin.get_shape_owners().size(), fresh.get_shape_owners().size()])
	first.free()
	twin.free()
	fresh.free()

	# A second setup of the same body.
	var old_layer := _layer(b)
	b.setup(_station(), 0.5, false)
	b.flush_meshing()
	await process_frame
	_check("setup again replaces the layer", not is_instance_valid(old_layer) and _count(b) > total / 2 and _mismatch(b) == "", "%d %s" % [_count(b), _mismatch(b)])

	# Free: no node and no multimesh stays.
	var meshes: Array[WeakRef] = []
	for mmi in _nodes(b):
		meshes.append(weakref(mmi.multimesh))
	b.free()
	holder.free()
	await process_frame
	var alive := 0
	for w in meshes:
		alive += 1 if w.get_ref() != null else 0
	_check("free releases every multimesh", alive == 0 and not meshes.is_empty(), "%d of %d" % [alive, meshes.size()])
	var nodes_after := int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	_check("free leaves no node", nodes_after <= nodes_before, "%d -> %d" % [nodes_before, nodes_after])

	# Freed with a write still pending.
	var c := _body(_station(), 1.0)
	c.remove_cells(_cells(c.grid, Vector3i(20, 20, 20), Vector3i(40, 40, 40)))
	c.free()
	await process_frame
	_check("free with a pending write", int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)) <= nodes_before)

	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)
