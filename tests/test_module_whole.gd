extends SceneTree
## A module can not be taken apart (docs/plan-models.md, "A module breaks as a whole"): a hit on any of its cells goes to
## the module, the cells stay until its hit points are gone, then all of them go at once. The same without a model or a mount.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_module_whole.gd

## A journal that only counts what it is told.
class Log extends EditJournal:
	var bands := {}
	var removed := 0

	func register(_b: VoxelBody) -> int:
		return 0

	func on_band(_b: VoxelBody, idx: int, band: int) -> void:
		bands[idx] = band

	func on_removed(_b: VoxelBody, idx: PackedInt32Array, _split: bool = true) -> void:
		removed += idx.size()


const AT := Vector3i(5, 1, 5)

var _failed := 0
var _holder: Node3D
var _fx: Array[int] = []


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
	_holder = Node3D.new()
	root.add_child(_holder)
	var pieces := Node3D.new()
	root.add_child(pieces)
	VoxelBody.debris_parent = pieces
	VoxelBody.fx_hook = func(_at: Vector3, id: int, _b: VoxelBody) -> void: _fx.append(id)
	_test_footprints_are_one_piece()
	_test_a_hit_goes_to_the_module()
	_test_breaks_as_a_whole()
	_test_blast_over_more_cells()
	_test_line()
	_test_crumble()
	_test_edits()
	_test_small_module()
	await _test_listeners_hear_of_it()
	await _test_hanging_module_splits_off(pieces)
	VoxelBody.fx_hook = Callable()
	VoxelBody.debris_parent = null
	_holder.queue_free()
	pieces.queue_free()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## A 12x12x12 body with a hull floor and module `id` on it.
func _body(id := Blocks.TURRET) -> VoxelBody:
	var g := VoxelGrid.new(12, 12, 12)
	for z in 12:
		for x in 12:
			g.set_at(x, 0, z, Blocks.HULL)
	Modules.stamp(g, AT, id, 0)
	var b := VoxelBody.new()
	b.setup(g, 1.0, false)
	_holder.add_child(b)
	_fx.clear()
	return b


## Padded indices of the module's cells at AT, anchor first.
func _cells(b: VoxelBody) -> PackedInt32Array:
	var out := PackedInt32Array()
	for c in Modules.module_cells(b.grid, AT):
		out.append(b.grid.index(c.x, c.y, c.z))
	return out


## What a hit on a cell that is not the anchor counts for (docs/plan-models.md). The anchor's hit points are the module's.
const SIDE := 0.2


## The share of hit points of every cell is `share`.
func _shares(b: VoxelBody, cells: PackedInt32Array, share: float) -> bool:
	for i in cells:
		if b.grid.cells[i] == 0 or absf(b.grid.hp[i] / Blocks.HP[b.grid.cells[i]] - share) > 1e-4:
			return false
	return true


## A blast that reaches the one cell `i` only.
func _poke(b: VoxelBody, i: int, amount: float) -> PackedByteArray:
	return b.damage_sphere(b.cell_world(i), 0.1, amount, 1.0, 1.0)


func _test_footprints_are_one_piece() -> void:
	var loose: Array[int] = []
	for id in Modules.anchor_ids():
		var offs := Modules.footprint(id, 0)
		var left := {}
		for o in offs:
			left[o] = true
		var stack: Array[Vector3i] = [offs[0]]
		left.erase(offs[0])
		while not stack.is_empty():
			var c: Vector3i = stack.pop_back()
			for d: Vector3i in [Vector3i.RIGHT, Vector3i.LEFT, Vector3i.UP, Vector3i.DOWN, Vector3i.BACK, Vector3i.FORWARD]:
				if left.has(c + d):
					left.erase(c + d)
					stack.append(c + d)
		if not left.is_empty():
			loose.append(id)
	_check("every footprint is one piece, so a split can not part a module", loose.is_empty(), str(loose))


func _test_a_hit_goes_to_the_module() -> void:
	var b := _body()
	var log := Log.new()
	b.journal = log
	var cells := _cells(b)
	var sum := 0.0
	for i in cells:
		sum += b.grid.hp[i]
	var gone := _poke(b, cells[cells.size() - 1], 80.0)
	var share := 1.0 - 80.0 * SIDE / Blocks.HP[Blocks.TURRET]
	_check("a hit on a filler destroys nothing", gone.is_empty() and Modules.module_cells(b.grid, AT).size() == cells.size(), str(gone))
	_check("... and takes the same share from every cell of the module", _shares(b, cells, share),
		"%f, anchor %f" % [share, b.grid.hp[cells[0]] / Blocks.HP[Blocks.TURRET]])
	_check("... hp_lost counts what the cells lost", absf(b.hp_lost - sum * (1.0 - share)) < 0.01, "%f %f" % [b.hp_lost, sum * (1.0 - share)])
	_check("... the journal hears the band of every cell", log.bands.size() == cells.size() and log.removed == 0, str(log.bands))
	_check("the refund share falls with the damage", absf(Modules.intact_fraction(b.grid, AT) - share) < 1e-4,
		str(Modules.intact_fraction(b.grid, AT)))
	b.restore_hp_full()
	_check("repair heals the whole module", _shares(b, cells, 1.0) and Modules.intact_fraction(b.grid, AT) == 1.0)
	_poke(b, cells[0], 30.0)
	_check("a hit on the anchor counts in full", _shares(b, cells, 1.0 - 30.0 / Blocks.HP[Blocks.TURRET]),
		str(b.grid.hp[cells[0]]))
	b.free()


func _test_breaks_as_a_whole() -> void:
	var b := _body()
	var cells := _cells(b)
	var floor_hp := 0.0
	for i in b.grid.cells.size():
		if b.grid.cells[i] == Blocks.HULL:
			floor_hp += b.grid.hp[i]
	var hits := 0
	var gone := PackedByteArray()
	while gone.is_empty() and hits < 100:
		hits += 1
		gone = _poke(b, cells[cells.size() - 1], 30.0)
	var want := ceili(Blocks.HP[Blocks.TURRET] / (30.0 * SIDE))
	_check("the module breaks when its hit points are gone", hits == want, "%d hits, want %d" % [hits, want])
	_check("... with all cells at once", gone.size() == cells.size() and Modules.module_cells(b.grid, AT).is_empty()
		and b.grid.count == 144, "%d gone, %d cells left" % [gone.size(), b.grid.count])
	_check("... and one break effect, with the anchor's id", _fx == ([Blocks.TURRET] as Array[int]), str(_fx))
	var after := 0.0
	for i in b.grid.cells.size():
		if b.grid.cells[i] == Blocks.HULL:
			after += b.grid.hp[i]
	_check("... the hull below keeps its hit points", after == floor_hp, "%f %f" % [floor_hp, after])
	b.free()


func _test_blast_over_more_cells() -> void:
	var b := _body()
	var cells := _cells(b)
	var at := b.cell_world(cells[0])
	var r := 1.5
	var sq := 0.0
	var reached := 0
	for i in cells:
		var d := b.cell_world(i).distance_to(at)
		if d <= r:
			var dealt := 20.0 * (1.0 - 0.6 * d / r) * (1.0 if i == cells[0] else SIDE)
			sq += dealt * dealt
			reached += 1
	b.damage_sphere(at, r, 20.0, 1.0, 1.0)
	var share := 1.0 - sqrt(sq) / Blocks.HP[Blocks.TURRET]
	_check("a blast over %d cells takes the root of the sum of their squares" % reached, reached > 1 and _shares(b, cells, share),
		"%f, anchor %f" % [share, b.grid.hp[cells[0]] / Blocks.HP[Blocks.TURRET]])
	b.free()


## A kinetic line spends a cell's full hit points per module cell it walks through, into the module.
func _test_line() -> void:
	var b := _body()
	var cells := _cells(b)
	var from := b.to_global(b.origin_offset + Vector3(-1.0, 1.5, AT.z + 0.5))
	var one := Blocks.HP[Blocks.TURRET_BASE] as float
	var r := b.damage_line(from, Vector3.RIGHT, one + 30.0, Damage.Type.KINETIC)
	var share := 1.0 - (one * SIDE + 30.0) / Blocks.HP[Blocks.TURRET]
	_check("a line spends its budget into the module", (r["cells"] as int) == 2 and (r["left"] as float) < 1e-6
		and (r["destroyed"] as PackedByteArray).is_empty() and _shares(b, cells, share), "%s share %f" % [r, share])
	# The next cells in the line: a filler takes a full cell's worth (a fifth of it reaches the module), the anchor the rest.
	var spent := one + (share * Blocks.HP[Blocks.TURRET] - one * SIDE)
	var r2 := b.damage_line(from, Vector3.RIGHT, 100000.0, Damage.Type.KINETIC)
	_check("a line that empties the module breaks it and keeps the rest of its budget",
		(r2["destroyed"] as PackedByteArray).size() == cells.size() and absf((r2["left"] as float) - (100000.0 - spent)) < 0.01,
		"%s spent %f" % [r2, spent])
	_check("... with one break effect", _fx == ([Blocks.TURRET] as Array[int]), str(_fx))
	b.free()


func _test_crumble() -> void:
	var b := _body()
	var cells := _cells(b)
	var n := b.drop_cells(PackedInt32Array([cells[cells.size() - 1]]))
	_check("a crumbling cell takes its whole module", n == cells.size() and b.grid.count == 144, "%d, %d left" % [n, b.grid.count])
	_check("... without effects", _fx.is_empty(), str(_fx))
	b.free()


## The rule follows edits: a module built after a hit is one, too.
func _test_edits() -> void:
	var b := _body()
	_poke(b, _cells(b)[0], 1.0)
	var at := Vector3i(1, 1, 1)
	var list: Array[Vector3i] = []
	var ids := Modules.footprint_ids(Blocks.TURRET)
	for o in Modules.footprint(Blocks.TURRET, 0):
		list.append(at + o)
	b.place_cells(list, ids, PackedByteArray(), PackedByteArray())
	var i := b.grid.index(list[list.size() - 1].x, list[list.size() - 1].y, list[list.size() - 1].z)
	_check("a module placed later takes its hits as a whole, too",
		_poke(b, i, 100.0).is_empty() and b.grid.hp[b.grid.index(at.x, at.y, at.z)] < Blocks.HP[Blocks.TURRET])
	b.free()


## A one cell weapon is its anchor: no change to the block it was.
func _test_small_module() -> void:
	var b := _body(Blocks.CANNON_S)
	var i := b.grid.index(AT.x, AT.y, AT.z)
	var full := Blocks.HP[Blocks.CANNON_S] as float
	_poke(b, i, full * 0.5)
	_check("a one cell module keeps its hit points", absf(b.grid.hp[i] - full * 0.5) < 1e-4, str(b.grid.hp[i]))
	_check("... and breaks with the second half", _poke(b, i, full * 0.5 + 0.01).size() == 1 and _fx == ([Blocks.CANNON_S] as Array[int]), str(_fx))
	b.free()


## The hull under a module goes: it splits off whole, with no mounts anywhere near (server, debris).
## Whoever counts guns or engines reads the grid again only when `VoxelBody.lost_any` names one of its blocks.
func _test_listeners_hear_of_it() -> void:
	var b := _body()
	var turrets := Modules.family_ids(Blocks.TURRET)
	var heard: Array[bool] = []
	b.voxels_changed.connect(func() -> void: heard.append(b.lost_any(turrets)))
	_poke(b, b.grid.index(0, 0, 0), 1e6)
	for _i in 3:
		await physics_frame
	_check("a hole in the hull is no lost gun", heard == [false], str(heard))
	heard.clear()
	_poke(b, b.grid.index(2, 0, 0), 1e6)  # the same tick loses plain blocks as well
	_poke(b, _cells(b)[0], 1e6)
	for _i in 3:
		await physics_frame
	_check("a turret that breaks as a whole is one", heard == [true], str(heard))
	b.queue_free()


func _test_hanging_module_splits_off(pieces: Node3D) -> void:
	var g := VoxelGrid.new(12, 12, 12)
	for y in 4:
		g.set_at(AT.x, y, AT.z, Blocks.HULL)
	var at := Vector3i(AT.x, 4, AT.z)
	Modules.stamp(g, at, Blocks.TURRET, 0)
	var n := Modules.module_cells(g, at).size()
	var b := VoxelBody.new()
	b.setup(g, 1.0, false)
	_holder.add_child(b)
	b.anchor = b.grid.index(AT.x, 0, AT.z)
	b.damage_sphere(b.cell_center_world(Vector3i(AT.x, 2, AT.z)), 0.1, 100000.0, 1.0, 1.0)
	for k in 4:
		await physics_frame
	var piece := pieces.get_child(0) as VoxelBody if pieces.get_child_count() == 1 else null
	_check("a module that hangs on nothing splits off whole", piece != null and piece.grid.count == n + 1
		and Modules.units(piece.grid, Blocks.TURRET) == 1, "%d pieces" % pieces.get_child_count())
	b.free()
