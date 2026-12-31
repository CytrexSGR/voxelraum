extends SceneTree
## The contract of the large building pieces (docs/plan-parts.md): the code in `VoxelGrid.rot`, finding a piece from any of
## its cells, turning and mirroring the code.
## Run: tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_pieces.gd

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_test_codes()
	_test_allowed()
	_test_find()
	_test_maps()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _test_codes() -> void:
	var seen := {}
	var same := true
	for n: int in [2, 4]:
		var cube := Pieces.cube(Vector3i.ZERO, n)
		var codes := Pieces.codes(n)
		same = same and cube.size() == n * n * n and codes.size() == n * n * n
		for k in cube.size():
			seen[codes[k]] = true
			same = same and Pieces.code(cube[k], n) == codes[k] and Pieces.size_of(codes[k]) == n and Pieces.offset_of(codes[k]) == cube[k]
	_check("72 codes, each its own size and place", same and seen.size() == Pieces.MAX_CODE and seen.has(1) and seen.has(72))
	_check("0 is a single block", Pieces.size_of(0) == 1 and Pieces.offset_of(0) == Vector3i.ZERO and Pieces.codes(1) == PackedByteArray([0])
		and Pieces.code(Vector3i.ZERO, 1) == 0)


func _test_allowed() -> void:
	_check("plain blocks come as pieces, the rest does not", Pieces.takes(Blocks.HULL) and Pieces.takes(Blocks.GLASS)
		and not Pieces.takes(Blocks.CORE) and not Pieces.takes(Blocks.THRUSTER_M) and not Pieces.takes(Blocks.PIPE)
		and not Pieces.takes(Blocks.ANCHOR) and not Pieces.takes(Blocks.ROCK) and not Pieces.takes(0))
	_check("rot limits", Pieces.allows(Blocks.HULL, 72) and not Pieces.allows(Blocks.HULL, 73)
		and Pieces.allows(Blocks.PIPE, 23) and not Pieces.allows(Blocks.PIPE, 24))


func _put(g: VoxelGrid, low: Vector3i, n: int, id: int) -> void:
	var codes := Pieces.codes(n)
	var cube := Pieces.cube(low, n)
	for k in cube.size():
		g.set_at(cube[k].x, cube[k].y, cube[k].z, id, 128, codes[k])


func _test_find() -> void:
	var g := VoxelGrid.new(12, 6, 6)
	_put(g, Vector3i(1, 1, 1), 4, Blocks.HULL)
	_put(g, Vector3i(5, 1, 1), 4, Blocks.HULL)
	_put(g, Vector3i(9, 1, 1), 2, Blocks.HULL)
	g.set_at(9, 3, 1, Blocks.HULL)
	var whole := true
	for c in Pieces.cube(Vector3i(1, 1, 1), 4):
		whole = whole and Pieces.low_of(g, c) == Vector3i(1, 1, 1) and Pieces.cells(g, c) == Pieces.cube(Vector3i(1, 1, 1), 4)
	_check("every cell finds its piece, not the one beside it", whole)
	_check("the small piece", Pieces.cells(g, Vector3i(10, 2, 2)) == Pieces.cube(Vector3i(9, 1, 1), 2))
	_check("a single block is itself", Pieces.cells(g, Vector3i(9, 3, 1)) == [Vector3i(9, 3, 1)] and Pieces.low_of(g, Vector3i(9, 3, 1)) == Vector3i(9, 3, 1))
	_check("air has no cells", Pieces.cells(g, Vector3i(0, 0, 0)).is_empty() and Pieces.cells(g, Vector3i(-3, 0, 0)).is_empty())
	# Damage: the corner is shot away and a single block stands in its place.
	g.set_index(g.index(1, 1, 1), 0)
	g.set_index(g.index(2, 1, 1), 0)
	g.set_at(2, 1, 1, Blocks.HULL)
	var rest := Pieces.cells(g, Vector3i(4, 4, 4))
	_check("damaged: the cells still standing", rest.size() == 62 and not rest.has(Vector3i(1, 1, 1)) and not rest.has(Vector3i(2, 1, 1)), str(rest.size()))
	var all := Pieces.whole(g, [Vector3i(4, 4, 4), Vector3i(9, 3, 1), Vector3i(3, 3, 3), Vector3i(0, 0, 0)] as Array[Vector3i])
	_check("whole: every piece once, singles and air as given", all.size() == 64 and all.has(Vector3i(9, 3, 1)) and all.has(Vector3i(0, 0, 0)), str(all.size()))
	# The low corner of a remnant may lie outside the grid (a part split off).
	var part := VoxelGrid.new(1, 1, 2)
	part.set_at(0, 0, 0, Blocks.HULL, 128, Pieces.code(Vector3i(3, 3, 2), 4))
	part.set_at(0, 0, 1, Blocks.HULL, 128, Pieces.code(Vector3i(3, 3, 3), 4))
	_check("a remnant whose corner is outside the grid", Pieces.low_of(part, Vector3i.ZERO) == Vector3i(-3, -3, -2) and Pieces.cells(part, Vector3i.ZERO).size() == 2)
	# A light with a code is a piece, never the lamp of a module beside it.
	var yard := VoxelGrid.new(24, 24, 24)
	var at := Vector3i(12, 12, 12)
	var lamp := Modules.NONE
	var offs := Modules.footprint(Blocks.SHIPYARD, 0)
	var ids := Modules.footprint_ids(Blocks.SHIPYARD)
	for k in offs.size():
		var c := at + offs[k]
		yard.set_at(c.x, c.y, c.z, ids[k])
		if ids[k] == Blocks.LIGHT:
			lamp = c
	_check("the lamp of a shipyard belongs to it", lamp != Modules.NONE and Modules.find_anchor(yard, lamp) == at)
	yard.rot[yard.index(lamp.x, lamp.y, lamp.z)] = 1
	_check("a light piece does not", Modules.find_anchor(yard, lamp) == Modules.NONE)


## The code of a cell after the piece is turned or mirrored is the code of the place where the cell lands.
func _test_maps() -> void:
	var turn := true
	var mirror := true
	for n: int in [2, 4]:
		for c in Pieces.cube(Vector3i.ZERO, n):
			# VoxelClip.rotated_y: (x, y, z) goes to (z, y, size.x - 1 - x).
			turn = turn and Pieces.turned(Pieces.code(c, n)) == Pieces.code(Vector3i(c.z, c.y, n - 1 - c.x), n)
			for axes in 8:
				var to := c
				for a in 3:
					if (axes & (1 << a)) != 0:
						to[a] = n - 1 - c[a]
				mirror = mirror and Pieces.mirrored(Pieces.code(c, n), axes) == Pieces.code(to, n)
	_check("a quarter turn", turn and Pieces.turned(0) == 0)
	_check("mirrored on every set of axes", mirror and Pieces.mirrored(0, 7) == 0)
