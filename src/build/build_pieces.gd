class_name BuildPieces
## Where large pieces go in the build mode (docs/plan-parts.md rules 5 and 6): the corner a piece has on a face, the raster
## it takes over and how it slides out of a wall. Pure functions on a grid; `Pieces` knows the pieces themselves.


## The piece code of every block of an edit (0: a single block): `rots` without the orientations of other blocks.
static func codes_of(ids: PackedByteArray, rots: PackedByteArray) -> PackedByteArray:
	var out := rots.duplicate()
	for k in out.size():
		if out[k] != 0 and not Pieces.takes(ids[k]):
			out[k] = 0
	return out


## The same, read from the blocks standing at `cells`.
static func codes_at(g: VoxelGrid, cells: Array[Vector3i]) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(cells.size())
	for k in cells.size():
		out[k] = Pieces.code_at(g, cells[k])
	return out


## Low corner of the piece of `n` on the reference cell `c` of a face with `normal`: flush along the normal, centred in the
## plane (an even side reaches one further in the positive direction). `c` itself for n = 1.
static func centred(c: Vector3i, normal: Vector3i, n: int) -> Vector3i:
	var low := c
	for a in 3:
		if normal[a] < 0:
			low[a] = c[a] - n + 1
		elif normal[a] == 0:
			@warning_ignore("integer_division")
			low[a] = c[a] - (n - 1) / 2
	return low


## Rule 5: pointing at a large piece at `hit`, the new one takes over its raster in the plane of the face and still holds `c`.
static func aligned(g: VoxelGrid, hit: Vector3i, c: Vector3i, normal: Vector3i, n: int) -> Vector3i:
	var low := centred(c, normal, n)
	var m := Pieces.size_of(Pieces.code_at(g, hit))
	if m == 1 or n == 1:
		return low
	var base := Pieces.low_of(g, hit)
	var step := mini(n, m)
	for a in 3:
		if normal[a] != 0:
			continue
		var at := base[a] + floori(float(low[a] - base[a]) / float(step) + 0.5) * step
		while at > c[a]:
			at -= step
		while at + n <= c[a]:
			at += step
		low[a] = at
	return low


## Whether every cell of the cube of `n` at `low` is empty.
static func is_free(g: VoxelGrid, low: Vector3i, n: int) -> bool:
	for c in Pieces.cube(low, n):
		if g.get_at(c.x, c.y, c.z) != 0:
			return false
	return true


## The place of cell `c` counted in pieces of `n` from the piece whose low corner is `first`.
static func index(c: Vector3i, first: Vector3i, n: int) -> Vector3i:
	var d := Vector3(c - first) / float(n)
	return Vector3i(d.floor())


## Rule 7: `cells` as cubes [x, y, z of the low corner, side] on the raster through `raster`: a cube of `n` where all its
## cells are wanted, else its eight halves, down to single blocks.
static func cut(cells: Array[Vector3i], raster: Vector3i, n: int) -> Array[Vector4i]:
	var want := {}
	for c in cells:
		want[c] = true
	var out: Array[Vector4i] = []
	var seen := {}
	for c in cells:
		var low := raster + index(c, raster, n) * n
		if not seen.has(low):
			seen[low] = true
			_cut_cube(want, low, n, out)
	return out


static func _cut_cube(want: Dictionary, low: Vector3i, n: int, out: Array[Vector4i]) -> void:
	var cube := Pieces.cube(low, n)
	var held := 0
	for c in cube:
		if want.has(c):
			held += 1
	if held == cube.size():
		out.append(Vector4i(low.x, low.y, low.z, n))
	elif held > 0:
		@warning_ignore("integer_division")
		var half := n / 2
		for o in Pieces.cube(Vector3i.ZERO, 2):
			_cut_cube(want, low + o * half, half, out)


## Rule 6: the free low corner nearest to `want` in the plane of the face whose piece still holds `c`; `want` when there
## is none (the plan then says there is no room).
static func slid(g: VoxelGrid, want: Vector3i, c: Vector3i, normal: Vector3i, n: int) -> Vector3i:
	if is_free(g, want, n):
		return want
	var u := (normal.abs().max_axis_index() + 1) % 3
	var v := (u + 1) % 3
	var best := want
	var near := 1 << 30
	for i in n:
		for j in n:
			var low := want
			low[u] = c[u] - i
			low[v] = c[v] - j
			var far := (low - want).length_squared()
			if far < near and is_free(g, low, n):
				near = far
				best = low
	return best
