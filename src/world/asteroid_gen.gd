class_name AsteroidGen
extends RefCounted
## Lumpy potato asteroid with iron veins and crystal pockets, one connected body.

const IRON_FRACTION := 0.11
const CRYSTAL_FRACTION := 0.02


static func _noise(seed_value: int, freq: float, octaves: int) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX
	n.seed = seed_value
	n.frequency = freq
	if octaves > 1:
		n.fractal_type = FastNoiseLite.FRACTAL_FBM
		n.fractal_octaves = octaves
	else:
		n.fractal_type = FastNoiseLite.FRACTAL_NONE
	return n


## Pass 1 shared by `make` and `make_with`: the lumpy body of ROCK cells plus, per filled cell, the
## scores for ore placement ("idx" cell indices, "vein", "crys", "dist" = distance from the centre).
static func _carve(radius: int, seed_value: int) -> Dictionary:
	var size := 2 * radius + 3
	var g := VoxelGrid.new(size, size, size)
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var stretch := Vector3(rng.randf_range(0.75, 1.25), rng.randf_range(0.75, 1.25), rng.randf_range(0.75, 1.25))
	# Keep the volume roughly constant whatever the stretch is.
	stretch /= pow(stretch.x * stretch.y * stretch.z, 1.0 / 3.0)
	var base := float(radius) * 0.8
	var centre := Vector3(size, size, size) * 0.5
	var shape := _noise(seed_value, 0.7 / maxf(radius, 4.0), 4)
	var vein_noise := _noise(seed_value + 101, 0.085, 2)
	var crystal_noise := _noise(seed_value + 202, 0.16, 2)

	var idx := PackedInt32Array()
	var vein := PackedFloat32Array()
	var crys := PackedFloat32Array()
	var dist := PackedFloat32Array()
	for z in size:
		for y in size:
			for x in size:
				var p := Vector3(x + 0.5, y + 0.5, z + 0.5) - centre
				var d := (p / (stretch * base)).length()
				if d > 1.5:
					continue
				var n := shape.get_noise_3d(x * 1.0, y * 1.0, z * 1.0)
				if d + 0.42 * n > 1.0:
					continue
				var i := g.index(x, y, z)
				g.set_index(i, Blocks.ROCK)
				idx.append(i)
				# Veins: thin sheets where the noise crosses zero (low score = vein).
				vein.append(absf(vein_noise.get_noise_3d(x * 1.0, y * 1.0, z * 1.0)))
				# Crystal: noise blobs, favoured near the surface (d close to 1).
				crys.append(crystal_noise.get_noise_3d(x * 1.0, y * 1.0, z * 1.0) + 0.9 * d)
				dist.append(d)
	return {"g": g, "idx": idx, "vein": vein, "crys": crys, "dist": dist}


static func _shade(g: VoxelGrid, seed_value: int) -> void:
	var shade_noise := _noise(seed_value + 303, 0.05, 2)
	for i in g.cells.size():
		if g.cells[i] == 0:
			continue
		var c := g.coords(i)
		var sv := shade_noise.get_noise_3d(c.x * 1.0, c.y * 1.0, c.z * 1.0)
		g.shade[i] = clampi(int(135.0 + sv * 90.0), 70, 200)


static func make(radius: int, seed_value: int) -> VoxelGrid:
	var r := _carve(radius, seed_value)
	var g: VoxelGrid = r["g"]
	var idx: PackedInt32Array = r["idx"]
	var vein: PackedFloat32Array = r["vein"]
	var crys: PackedFloat32Array = r["crys"]

	# Pass 2: choose ore by percentile, so the fractions hold for every seed and radius.
	var n_cells := idx.size()
	if n_cells == 0:
		return g
	var sorted_v := vein.duplicate()
	sorted_v.sort()
	var iron_cut := sorted_v[int(n_cells * IRON_FRACTION)]
	var sorted_c := crys.duplicate()
	sorted_c.sort()
	var crystal_cut := sorted_c[int(n_cells * (1.0 - CRYSTAL_FRACTION))]
	var shade_noise := _noise(seed_value + 303, 0.05, 2)
	for k in n_cells:
		var i := idx[k]
		if crys[k] >= crystal_cut:
			g.set_index(i, Blocks.CRYSTAL)
		elif vein[k] <= iron_cut:
			g.set_index(i, Blocks.IRON)
		var c := g.coords(i)
		var sv := shade_noise.get_noise_3d(c.x * 1.0, c.y * 1.0, c.z * 1.0)
		g.shade[i] = clampi(int(135.0 + sv * 90.0), 70, 200)

	_keep_connected(g)
	return g


## Like `make` with the ores of `ores` (block id -> fraction of the rock cells; ids not in the table
## get nothing). Placement by percentile per ore in the order crystal, iridium, titanium, iron: every
## ore takes its share of the cells the earlier ones left. Deterministic in (radius, seed, ores).
static func make_with(radius: int, seed_value: int, ores: Dictionary) -> VoxelGrid:
	var r := _carve(radius, seed_value)
	var g: VoxelGrid = r["g"]
	var idx: PackedInt32Array = r["idx"]
	var n_cells := idx.size()
	if n_cells == 0:
		return g
	var scores: Dictionary = {
		Blocks.CRYSTAL: r["crys"] as PackedFloat32Array,
		Blocks.IRIDIUM_ORE: _blob_scores(g, idx, r["dist"] as PackedFloat32Array, seed_value + 404),
		Blocks.TITANIUM_ORE: _blob_scores(g, idx, r["dist"] as PackedFloat32Array, seed_value + 505),
	}
	var taken := PackedByteArray()
	taken.resize(n_cells)
	for block: int in [Blocks.CRYSTAL, Blocks.IRIDIUM_ORE, Blocks.TITANIUM_ORE]:
		_place(g, idx, scores[block] as PackedFloat32Array, taken, block, ores.get(block, 0.0) as float, true)
	# Iron: thin veins, low score first.
	_place(g, idx, r["vein"] as PackedFloat32Array, taken, Blocks.IRON, ores.get(Blocks.IRON, 0.0) as float, false)
	_shade(g, seed_value)
	_keep_connected(g)
	return g


static func _blob_scores(g: VoxelGrid, idx: PackedInt32Array, dist: PackedFloat32Array, noise_seed: int) -> PackedFloat32Array:
	var n := _noise(noise_seed, 0.14, 2)
	var out := PackedFloat32Array()
	out.resize(idx.size())
	for k in idx.size():
		var c := g.coords(idx[k])
		out[k] = n.get_noise_3d(c.x * 1.0, c.y * 1.0, c.z * 1.0) + 0.5 * dist[k]
	return out


## Gives `block` to the `fraction` of all cells with the highest (or lowest) score among those not taken.
static func _place(g: VoxelGrid, idx: PackedInt32Array, score: PackedFloat32Array, taken: PackedByteArray,
		block: int, fraction: float, highest: bool) -> void:
	if fraction <= 0.0:
		return
	var free := PackedFloat32Array()
	for k in idx.size():
		if taken[k] == 0:
			free.append(score[k])
	var want := mini(int(float(idx.size()) * fraction), free.size())
	if want <= 0:
		return
	free.sort()
	var cut := free[free.size() - want] if highest else free[want - 1]
	var left := want
	for k in idx.size():
		if left <= 0:
			break
		if taken[k] != 0:
			continue
		if (highest and score[k] >= cut) or (not highest and score[k] <= cut):
			g.set_index(idx[k], block)
			taken[k] = 1
			left -= 1


## Flood fill from the cell nearest the centre, remove everything not reached.
static func _keep_connected(g: VoxelGrid) -> void:
	var start := -1
	var best := 1 << 30
	var c := Vector3i(g.sx, g.sy, g.sz) / 2
	for i in g.cells.size():
		if g.cells[i] == 0:
			continue
		var p := g.coords(i) - c
		var d := p.x * p.x + p.y * p.y + p.z * p.z
		if d < best:
			best = d
			start = i
			if d == 0:
				break
	if start < 0:
		return
	var seen := PackedByteArray()
	seen.resize(g.cells.size())
	var queue := PackedInt32Array([start])
	seen[start] = 1
	var head := 0
	while head < queue.size():
		var i := queue[head]
		head += 1
		for o in g.nb:
			var j := i + o
			if g.cells[j] != 0 and seen[j] == 0:
				seen[j] = 1
				queue.append(j)
	if queue.size() == g.count:
		return
	for i in g.cells.size():
		if g.cells[i] != 0 and seen[i] == 0:
			g.set_index(i, 0)
