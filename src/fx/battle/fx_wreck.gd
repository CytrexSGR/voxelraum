extends RefCounted
## Breaks a voxel hull into solid pieces, cut along cells (`BattleFx.death`): where the hull is hollow near a break it
## gets decks and bulkheads first, so a piece shows an inside instead of a thin open shell. The broken edges are charred
## with glowing spots, the cells of the cut itself fly off as a few clumps of rubble.

const DECK_M := 6.0      # metres between two decks
const WALL_M := 15.0     # metres between two bulkheads
const DEPTH_M := 16.0    # the inside is built this far from a break; further in nobody can look
const JITTER_M := 6.0    # how far the break wanders from the straight cell border
const CLUMPS := 18

const PAINT_WARM := 1
const PAINT_EMBER := 3
const PAINT_DEEP_EMBER := 4
const PAINT_CHAR := 14


## Cuts `g` (a grid that may be changed freely) into the cells around `seeds` (cell coordinates). Returns
## {pieces, rubble}: arrays of {grid, min} as `VoxelGrid.extract` gives them.
static func cut(g: VoxelGrid, vs: float, seeds: PackedVector3Array, rng: RandomNumberGenerator) -> Dictionary:
	var noise := FastNoiseLite.new()
	noise.seed = rng.randi()
	noise.noise_type = FastNoiseLite.TYPE_VALUE
	noise.fractal_octaves = 2
	noise.frequency = vs / 7.0
	var jitter := JITTER_M / vs
	var gap := maxf(0.9 / vs, 0.7)
	var edge := maxf(3.5 / vs, 2.0)
	_fill_inside(g, vs, seeds, noise, jitter, rng)
	var lists: Array[PackedInt32Array] = []
	for s in seeds.size():
		lists.append(PackedInt32Array())
	var band := PackedInt32Array()
	var sx := g.sx
	var sy := g.sy
	for i in g.cells.size():
		if g.cells[i] == 0:
			continue
		var c := g.coords(i)
		var near := _nearest(Vector3(c), seeds, noise, jitter)
		var d := near.y
		if d < gap:
			band.append(i)
			continue
		if d < edge and c.x < sx and c.y < sy:
			var k := 1.0 - (d - gap) / maxf(edge - gap, 0.01)
			var roll := rng.randf()
			if roll < 0.06 * k:
				g.set_at(c.x, c.y, c.z, Blocks.LIGHT, 96, 0, PAINT_EMBER if rng.randf() < 0.75 else PAINT_DEEP_EMBER)
			elif roll < 0.85 * k:
				g.paint[i] = PAINT_CHAR
		var list := lists[int(near.x)]
		list.append(i)
		lists[int(near.x)] = list
	var rubble := _rubble(g, band, vs, rng)
	var pieces: Array[Dictionary] = []
	for list in lists:
		if list.size() >= 8:
			pieces.append(g.extract(list))
	var clumps: Array[Dictionary] = []
	for list in rubble:
		clumps.append(g.extract(list))
	return {"pieces": pieces, "rubble": clumps}


## (index of the nearest seed, how much further the second nearest is) of a cell.
static func _nearest(c: Vector3, seeds: PackedVector3Array, noise: FastNoiseLite, jitter: float) -> Vector2:
	var p := c + Vector3(noise.get_noise_3d(c.x, c.y, c.z), noise.get_noise_3d(c.y + 71.0, c.z, c.x),
			noise.get_noise_3d(c.z, c.x + 37.0, c.y)) * jitter * 2.0
	var best := 0
	var d1 := 1e18
	var d2 := 1e18
	for s in seeds.size():
		var d := p.distance_squared_to(seeds[s])
		if d < d1:
			d2 = d1
			d1 = d
			best = s
		elif d < d2:
			d2 = d
	return Vector2(best, sqrt(d2) - sqrt(d1))


## Decks (level in y) and bulkheads (across z and x) in the hollow of the hull, only near a break. A cell is inside when
## the hull has cells on both sides of it along its row and along its column.
static func _fill_inside(g: VoxelGrid, vs: float, seeds: PackedVector3Array, noise: FastNoiseLite, jitter: float,
		rng: RandomNumberGenerator) -> void:
	var x_lo := PackedInt32Array()
	var x_hi := PackedInt32Array()
	x_lo.resize(g.sy * g.sz)
	x_hi.resize(g.sy * g.sz)
	x_lo.fill(1 << 20)
	x_hi.fill(-1)
	var y_lo := PackedInt32Array()
	var y_hi := PackedInt32Array()
	y_lo.resize(g.sx * g.sz)
	y_hi.resize(g.sx * g.sz)
	y_lo.fill(1 << 20)
	y_hi.fill(-1)
	for i in g.cells.size():
		if g.cells[i] == 0:
			continue
		var c := g.coords(i)
		var a := c.y + g.sy * c.z
		x_lo[a] = mini(x_lo[a], c.x)
		x_hi[a] = maxi(x_hi[a], c.x)
		var b := c.x + g.sx * c.z
		y_lo[b] = mini(y_lo[b], c.y)
		y_hi[b] = maxi(y_hi[b], c.y)
	var deck := maxi(3, roundi(DECK_M / vs))
	var wall := maxi(5, roundi(WALL_M / vs))
	var depth := DEPTH_M / vs
	var lit := maxf(3.0 / vs, 1.5)
	for z in g.sz:
		var bulk := z % wall == wall / 2
		for y in g.sy:
			var floor_here := y % deck == deck / 2
			var a := y + g.sy * z
			if x_hi[a] < 0:
				continue
			for x in range(x_lo[a] + 1, x_hi[a]):
				if not (bulk or floor_here or x % wall == wall / 2):
					continue
				var b := x + g.sx * z
				if y <= y_lo[b] or y >= y_hi[b]:
					continue
				var i := g.index(x, y, z)
				if g.cells[i] != 0:
					continue
				var d := _nearest(Vector3(x, y, z), seeds, noise, jitter).y
				if d > depth:
					continue
				var roll := rng.randf()
				if d < lit and roll < 0.035:
					g.set_at(x, y, z, Blocks.LIGHT, 96, 0, PAINT_EMBER)
				elif floor_here and roll > 0.97:
					# a lit room in the dark of the deck
					g.set_at(x, y, z, Blocks.LIGHT, 128, 0, PAINT_WARM)
				else:
					# girders and plate: patches of darker paint break the flat face
					var patch := noise.get_noise_3d(x * 2.3, y * 2.3, z * 2.3)
					g.set_at(x, y, z, Blocks.HULL if patch > -0.15 else Blocks.ARMOR, 96 + int(roll * 64.0), 0,
							PAINT_CHAR if patch < 0.1 else 0)


## A few small clumps out of the cells of the cut.
static func _rubble(g: VoxelGrid, band: PackedInt32Array, vs: float, rng: RandomNumberGenerator) -> Array[PackedInt32Array]:
	var out: Array[PackedInt32Array] = []
	if band.is_empty():
		return out
	var taken := {}
	for n in CLUMPS:
		var at := g.coords(band[rng.randi() % band.size()])
		var reach := rng.randi_range(1, maxi(2, roundi(3.0 / vs)))
		var clump := PackedInt32Array()
		for dz in range(-reach, reach + 1):
			for dy in range(-reach, reach + 1):
				for dx in range(-reach, reach + 1):
					var c := at + Vector3i(dx, dy, dz)
					if g.inside(c.x, c.y, c.z) and g.cells[g.index(c.x, c.y, c.z)] != 0 and not taken.has(c) \
							and absi(dx) + absi(dy) + absi(dz) <= reach + rng.randi_range(0, 1):
						taken[c] = true
						clump.append(g.index(c.x, c.y, c.z))
		if clump.size() >= 3:
			out.append(clump)
	return out


## A drawn-only VoxelBody for one extracted part: no collision, no physics, detail visible as far as a film looks.
static func body(parent: Node3D, grid: VoxelGrid, origin: Vector3, vs: float, faction: int) -> VoxelBody:
	var b := VoxelBody.new()
	b.faction = faction
	b.origin_offset = origin
	b._offset_fixed = true
	b.collision_layer = 0
	b.collision_mask = 0
	parent.add_child(b)
	b.setup(grid, vs, false, true)
	b.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	b.freeze = true
	b.set_physics_process(false)
	if b.far_lod != null:
		b.far_lod.set_physics_process(false)
	MountSystem.attach(b)
	PropRenderer.attach(b)
	for child in b.get_children():
		var holder := child as Node3D
		if holder == null or not (holder is PropRenderer or holder.name == &"Detail"):
			continue
		if holder.has_method("flush"):
			holder.call("flush")
		for node in holder.get_children():
			var mmi := node as MultiMeshInstance3D
			if mmi != null and mmi.visibility_range_end > 0.0:
				mmi.visibility_range_end *= 7.0
	return b
