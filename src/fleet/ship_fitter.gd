class_name ShipFitter
extends RefCounted
## Turns a hull (shape only: HULL, ARMOR, ACCENT, GLASS, LIGHT cells) into a ship with function
## (docs/plan-world-1.md, P7): CORE in the interior, thrusters on the stern, turrets and lasers on the
## surface, cargo and jump drive in the hollow interior, cockpit at the windows. Everything goes through
## `Modules.stamp`, so `MountSystem` shows aiming mounts. Pure: no nodes, safe on a worker after the module
## tables were touched once (`Modules.footprint` on the main thread, `Fleet.warm_up`).
##
## `fit(g, cls, seed) -> {"grid", "voxel_size", "cockpit", "class", "report", "units"}`; `report` lists
## what could not be placed (empty when everything fitted). The input grid is not modified.

## Blocks a mount may replace (plain hull surface).
const PLAIN: Array[int] = [Blocks.HULL, Blocks.ARMOR, Blocks.ACCENT, Blocks.S_HULL]
const TURRET_SPACING := 4


static func fit(src: VoxelGrid, cls: ShipClassDef, seed_value: int) -> Dictionary:
	var g := src.grown(Vector3i.ZERO, Vector3i(src.sx, src.sy, src.sz))
	var report: Array[String] = []
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var units := {"thruster": 0, "turrets": 0, "lasers": 0, "cargo": 0, "jump": 0}
	_keep_largest(g, report)
	var interior := _interior(g)
	var core := _place_core(g, interior, cls, report)
	units["thruster"] = _place_thrusters(g, cls, report)
	var lasers_wanted := cls.lasers + cls.mining_lasers
	units["lasers"] = _place_lasers(g, lasers_wanted, report)
	units["turrets"] = _place_turrets(g, cls.turrets, rng, report)
	units["cargo"] = _place_cargo(g, interior, cls.cargo_units, report)
	if cls.jump_drive:
		units["jump"] = _place_jump(g, interior, report)
	_connect_all(g, core, report)
	_check_clearance(g, report)
	if g.count > cls.npc_cells_max:
		report.append("over budget: %d cells > %d" % [g.count, cls.npc_cells_max])
	if units["thruster"] < cls.thruster_units_min:
		report.append("thrusters: %d of %d units" % [units["thruster"], cls.thruster_units_min])
	return {"grid": g, "voxel_size": cls.voxel_size, "cockpit": _cockpit(g), "class": cls.id, "report": report,
		"units": units, "mining_lasers": cls.mining_lasers}


# --- helpers ----------------------------------------------------------------------------

static func _is_plain(id: int) -> bool:
	return PLAIN.has(id)


## Padded indices of the solid cells connected to `start` (6-neighbour).
static func _flood_solid(g: VoxelGrid, starts: PackedInt32Array) -> PackedByteArray:
	var seen := PackedByteArray()
	seen.resize(g.cells.size())
	var q := PackedInt32Array()
	for s in starts:
		if g.cells[s] != 0 and seen[s] == 0:
			seen[s] = 1
			q.append(s)
	var head := 0
	var nb := g.nb
	var cells := g.cells
	while head < q.size():
		var i := q[head]
		head += 1
		for o in nb:
			var j := i + o
			if cells[j] != 0 and seen[j] == 0:
				seen[j] = 1
				q.append(j)
	return seen


## Keeps only the largest connected part of the hull (stray cells of a library file or a generator).
static func _keep_largest(g: VoxelGrid, report: Array[String]) -> void:
	if g.count == 0:
		return
	var label := PackedByteArray()
	label.resize(g.cells.size())
	var best := PackedInt32Array()
	var all_parts := 0
	var cells := g.cells
	for start in cells.size():
		if cells[start] == 0 or label[start] != 0:
			continue
		var q := PackedInt32Array([start])
		label[start] = 1
		var head := 0
		while head < q.size():
			var i := q[head]
			head += 1
			for o in g.nb:
				var j := i + o
				if cells[j] != 0 and label[j] == 0:
					label[j] = 1
					q.append(j)
		all_parts += 1
		if q.size() > best.size():
			best = q
	if all_parts <= 1:
		return
	var keep := PackedByteArray()
	keep.resize(cells.size())
	for i in best:
		keep[i] = 1
	var dropped := 0
	for i in cells.size():
		if cells[i] != 0 and keep[i] == 0:
			g.set_index(i, 0)
			dropped += 1
	report.append("hull: dropped %d cells in %d detached parts" % [dropped, all_parts - 1])


## 1 where the cell is air that cannot reach the outside (the hollow of the hull).
static func _interior(g: VoxelGrid) -> PackedByteArray:
	var n := g.cells.size()
	var out := PackedByteArray()
	out.resize(n)
	var seen := PackedByteArray()
	seen.resize(n)
	var cells := g.cells
	var q := PackedInt32Array([0])
	seen[0] = 1
	var head := 0
	var nb := g.nb
	while head < q.size():
		var i := q[head]
		head += 1
		for o in nb:
			var j := i + o
			if j < 0 or j >= n or seen[j] != 0 or cells[j] != 0:
				continue
			seen[j] = 1
			q.append(j)
	for z in g.sz:
		for y in g.sy:
			var i := g.index(0, y, z)
			for x in g.sx:
				if cells[i + x] == 0 and seen[i + x] == 0:
					out[i + x] = 1
	return out


## Writes a module with its footprint cleared first (the surface cells it replaces). False when a footprint
## cell lies outside the grid or is not plain hull / interior air.
static func _module_fits(g: VoxelGrid, anchor: Vector3i, id: int, rot: int, replace_plain: bool) -> bool:
	for o in Modules.footprint(id, rot):
		var c := anchor + o
		if not g.inside(c.x, c.y, c.z):
			return false
		var cid := g.cells[g.index(c.x, c.y, c.z)]
		if cid != 0 and not (replace_plain and _is_plain(cid)):
			return false
	return true


static func _put_module(g: VoxelGrid, anchor: Vector3i, id: int, rot: int) -> bool:
	if not _module_fits(g, anchor, id, rot, true):
		return false
	for o in Modules.footprint(id, rot):
		var c := anchor + o
		g.set_at(c.x, c.y, c.z, 0)
	return Modules.stamp(g, anchor, id, rot)


static func _mirror(g: VoxelGrid, x: int) -> int:
	return g.sx - 1 - x


# --- core ---------------------------------------------------------------------------------

static func _place_core(g: VoxelGrid, interior: PackedByteArray, cls: ShipClassDef, report: Array[String]) -> Vector3i:
	var com := g.com()
	var best := -1
	var best_d := INF
	for z in g.sz:
		for y in g.sy:
			var i := g.index(0, y, z)
			for x in g.sx:
				if interior[i + x] == 0:
					continue
				var d := (Vector3(x, y, z) + Vector3(0.5, 0.5, 0.5) - com).length_squared()
				if d < best_d:
					best_d = d
					best = i + x
	if best < 0:
		# No interior: the most enclosed shell cell nearest the centre of mass.
		best_d = INF
		for z in g.sz:
			for y in g.sy:
				var i := g.index(0, y, z)
				for x in g.sx:
					if g.cells[i + x] == 0:
						continue
					var enclosed := 0
					for o in g.nb:
						if g.cells[i + x + o] != 0:
							enclosed += 1
					var d := (Vector3(x, y, z) + Vector3(0.5, 0.5, 0.5) - com).length_squared() - 2.0 * float(enclosed)
					if d < best_d:
						best_d = d
						best = i + x
		report.append("core: no hollow interior, core sits in the shell")
	if best < 0:
		return Vector3i(-1, -1, -1)
	var c0 := g.coords(best)
	# A 2x2x2 (0.5 m voxels: 2x1x2) cluster when the cells are free interior, else one cell.
	var dims := Vector3i(2, 2, 2) if cls.voxel_size >= 1.0 else Vector3i(2, 1, 2)
	var cluster: Array[Vector3i] = []
	for dz in dims.z:
		for dy in dims.y:
			for dx in dims.x:
				var c := c0 + Vector3i(dx, dy, dz)
				if g.inside(c.x, c.y, c.z) and interior[g.index(c.x, c.y, c.z)] == 1:
					cluster.append(c)
	if cluster.size() != dims.x * dims.y * dims.z:
		cluster = [c0]
	var starts := PackedInt32Array()
	for c in cluster:
		g.set_at(c.x, c.y, c.z, Blocks.CORE, 128)
		starts.append(g.index(c.x, c.y, c.z))
	# The core floats in the hollow: bridge it to the shell with an armour strut (shortest air path).
	_bridge(g, starts, Blocks.CORE)
	return c0


## Shortest air path from the cells in `starts` to any solid cell that is not `skip_id` and not reached
## from `starts` yet; the path cells become ARMOR. Returns the number of cells written (0 = none needed or
## none possible).
static func _bridge(g: VoxelGrid, starts: PackedInt32Array, skip_id: int) -> int:
	var n := g.cells.size()
	var prev := PackedInt32Array()
	prev.resize(n)
	prev.fill(-2)
	var q := PackedInt32Array()
	for s in starts:
		prev[s] = -1
		q.append(s)
	var head := 0
	var nb := g.nb
	var cells := g.cells
	var inner := g.px * g.py * g.pz
	while head < q.size():
		var i := q[head]
		head += 1
		for o in nb:
			var j := i + o
			if j < 0 or j >= inner or prev[j] != -2:
				continue
			var cid := cells[j]
			if cid == 0:
				if not g.inside(g.coords(j).x, g.coords(j).y, g.coords(j).z):
					continue
				prev[j] = i
				q.append(j)
			elif cid != skip_id:
				# Reached the body: write the path back to the start.
				var written := 0
				var k := i
				while k >= 0 and cells[k] == 0:
					var c := g.coords(k)
					g.set_at(c.x, c.y, c.z, Blocks.ARMOR, 128)
					written += 1
					k = prev[k]
				return written
			else:
				if prev[j] == -2:
					prev[j] = i
					q.append(j)
	return 0


# --- thrusters --------------------------------------------------------------------------

## Rear-most solid z per (x, y) in a flat array y * sx + x, -1 where the column is empty.
static func _rear_map(g: VoxelGrid) -> PackedInt32Array:
	var m := PackedInt32Array()
	m.resize(g.sx * g.sy)
	m.fill(-1)
	for z in range(g.sz - 1, -1, -1):
		for y in g.sy:
			var i := g.index(0, y, z)
			for x in g.sx:
				if m[y * g.sx + x] < 0 and g.cells[i + x] != 0:
					m[y * g.sx + x] = z
	return m


## Top-most (up = true) or bottom-most solid y per (x, z), flat array z * sx + x, -1 where empty.
static func _height_map(g: VoxelGrid, up: bool) -> PackedInt32Array:
	var m := PackedInt32Array()
	m.resize(g.sx * g.sz)
	m.fill(-1)
	var ys: Array = range(g.sy - 1, -1, -1) if up else range(g.sy)
	for z in g.sz:
		for y: int in ys:
			var i := g.index(0, y, z)
			for x in g.sx:
				if m[z * g.sx + x] < 0 and g.cells[i + x] != 0:
					m[z * g.sx + x] = y
	return m


## Number of thruster units placed (THRUSTER_L for voxel >= 1 m, else THRUSTER_M, then single THRUSTER cells).
static func _place_thrusters(g: VoxelGrid, cls: ShipClassDef, report: Array[String]) -> int:
	var big := cls.voxel_size >= 1.0
	var id := Blocks.THRUSTER_L if big else Blocks.THRUSTER_M
	var r := 2 if big else 1
	var power := Modules.POWER[id] as int
	var rot := Modules.from_face(Vector3i.BACK, 0)
	var rear := _rear_map(g)
	var cands: Array[Vector3i] = []   # (cx, cy, z0)
	var cx_mid := float(g.sx - 1) * 0.5
	var cy_mid := float(g.sy - 1) * 0.5
	for cy in range(r, g.sy - r):
		for cx in range(r, g.sx - r):
			var z0 := rear[cy * g.sx + cx]
			if z0 < 1:
				continue
			var ok := true
			for dy in range(-r, r + 1):
				for dx in range(-r, r + 1):
					if rear[(cy + dy) * g.sx + cx + dx] != z0:
						ok = false
						break
				if not ok:
					break
			if not ok:
				continue
			# Plain surface cells with some hull in front of them.
			if _module_fits(g, Vector3i(cx, cy, z0), id, rot, true) and g.get_at(cx, cy, z0 - 1) != 0:
				cands.append(Vector3i(cx, cy, z0))
	cands.sort_custom(func(a: Vector3i, b: Vector3i) -> bool:
		var ka := absf(float(a.x) - cx_mid) * 2.0 + absf(float(a.y) - cy_mid)
		var kb := absf(float(b.x) - cx_mid) * 2.0 + absf(float(b.y) - cy_mid)
		if ka != kb:
			return ka < kb
		return a.y * 100000 + a.x < b.y * 100000 + b.x)
	var have := 0
	var mrot := Modules.mirror_x(rot)
	for c in cands:
		if have >= cls.thruster_units_min:
			break
		var mx := _mirror(g, c.x)
		if mx == c.x:
			if _put_module(g, c, id, rot):
				have += power
			continue
		if c.x > mx:
			continue   # handled with its mirror image
		var m := Vector3i(mx, c.y, c.z)
		if _module_fits(g, c, id, rot, true) and _module_fits(g, m, id, mrot, true) and mx - c.x > 2 * r:
			_put_module(g, c, id, rot)
			_put_module(g, m, id, mrot)
			have += 2 * power
	if have < cls.thruster_units_min:
		# No room for modules: single thruster cells on the rear faces, mirrored, from the centre out.
		var cells: Array[Vector3i] = []
		for cy in g.sy:
			for cx in g.sx:
				var z := rear[cy * g.sx + cx]
				if z >= 0 and _is_plain(g.get_at(cx, cy, z)):
					cells.append(Vector3i(cx, cy, z))
		cells.sort_custom(func(a: Vector3i, b: Vector3i) -> bool:
			var ka := absf(float(a.x) - cx_mid) * 2.0 + absf(float(a.y) - cy_mid)
			var kb := absf(float(b.x) - cx_mid) * 2.0 + absf(float(b.y) - cy_mid)
			return ka < kb)
		var placed := 0
		for c in cells:
			if have >= cls.thruster_units_min:
				break
			g.set_at(c.x, c.y, c.z, Blocks.THRUSTER, 128)
			have += 1
			placed += 1
		report.append("thrusters: no flat stern for modules, %d single thruster cells" % placed)
	return have


# --- weapons ----------------------------------------------------------------------------

## Yaw that turns the rest barrel (local -Z) of `face` closest to the nose (-z).
static func _forward_yaw(face: Vector3i) -> int:
	var best := 0
	var best_dot := -2.0
	for q in 4:
		var d := Modules.basis(Modules.from_face(face, q)) * Vector3(0, 0, -1)
		if d.z < best_dot or best_dot == -2.0:
			pass
		var dot := -d.z
		if dot > best_dot:
			best_dot = dot
			best = q
	return best


## LASER_M (single cell, 2 cells of clearance above) on the top surface near the nose, in mirrored pairs
## flanking the centre line. Returns the number placed.
static func _place_lasers(g: VoxelGrid, wanted: int, report: Array[String]) -> int:
	if wanted <= 0:
		return 0
	var top := _height_map(g, true)
	var have := 0
	var rot := 0
	var mrot := Modules.mirror_x(rot)
	var half_w := _half_width(g)
	var spread := 0
	var z_max := int(float(g.sz) * 0.5)
	for z in z_max:
		if have >= wanted:
			break
		for dx in range(2, maxi(int(half_w), 3)):
			if have >= wanted:
				break
			var x := (g.sx - 1) / 2 - dx
			var mx := _mirror(g, x)
			if x < 0 or mx >= g.sx or mx == x:
				continue
			var ya := top[z * g.sx + x]
			var yb := top[z * g.sx + mx]
			if ya < 1 or yb < 1:
				continue
			# Spaced from earlier lasers along the nose.
			if spread > 0 and z < spread:
				continue
			var a := Vector3i(x, ya, z)
			var b := Vector3i(mx, yb, z)
			if _module_fits(g, a, Blocks.LASER_M, rot, true) and _module_fits(g, b, Blocks.LASER_M, mrot, true) \
					and _clear_above(g, a, 2) and _clear_above(g, b, 2):
				_put_module(g, a, Blocks.LASER_M, rot)
				_put_module(g, b, Blocks.LASER_M, mrot)
				have += 2
				spread = z + 3
				break
	if have < wanted:
		report.append("lasers: %d of %d" % [have, wanted])
	return have


static func _clear_above(g: VoxelGrid, c: Vector3i, n: int) -> bool:
	for k in range(1, n + 1):
		if g.get_at(c.x, c.y + k, c.z) != 0:
			return false
	return true


## Largest half width of the hull in cells.
static func _half_width(g: VoxelGrid) -> float:
	var lo := g.sx
	var hi := -1
	for z in g.sz:
		for y in g.sy:
			var i := g.index(0, y, z)
			for x in g.sx:
				if g.cells[i + x] != 0:
					lo = mini(lo, x)
					hi = maxi(hi, x)
	return float(hi - lo + 1) * 0.5


## TURRET (3x3 base, 3 cells of clearance) on flat top and bottom surface patches, spaced >= 4 cells,
## mirrored pairs spread along the hull, alternating top and bottom (a single pair starts on top, several pairs on a
## face drawn from the seed); an odd count puts one on the centre line (top). Returns the number placed.
static func _place_turrets(g: VoxelGrid, wanted: int, rng: RandomNumberGenerator, report: Array[String]) -> int:
	if wanted <= 0:
		return 0
	var maps := [_height_map(g, true), _height_map(g, false)]
	var placed_at: Array[Vector3i] = []   # (x, face, z) for spacing: face 0 top, 1 bottom
	var have := 0
	var pairs := wanted / 2
	var z_lo := float(g.sz) * 0.18
	var z_hi := float(g.sz) * 0.78
	var cx_mid := float(g.sx - 1) * 0.5
	var half_w := _half_width(g)
	var first_face := rng.randi() % 2
	if pairs == 1:
		first_face = 0   # a single pair (the corvette's) sits on the deck: the belly only when there is no room on top
	var order: Array[int] = []
	# Pair slots first, then the centre single.
	for k in pairs:
		order.append(k)
	if wanted % 2 == 1:
		order.append(-1)
	for k in order:
		var single := k < 0
		var target := (z_lo + z_hi) * 0.5 if single else z_lo + (z_hi - z_lo) * (float(k) + 0.5) / float(pairs)
		var done := false
		for attempt in 2:
			var face := (first_face + k + attempt) % 2 if not single else 0
			if single and attempt == 1:
				face = 1
			var up := face == 0
			var cell_map: PackedInt32Array = maps[face]
			var best := Vector3i(-1, -1, -1)
			var best_k := INF
			for z in range(1, g.sz - 1):
				var dz := absf(float(z) - target)
				if dz > best_k:
					continue
				for x in range(1, g.sx - 1):
					var d := absf(float(x) - cx_mid)
					if single and d > 0.6:
						continue
					if not single and (d < 2.0 or d > half_w - 2.0):
						continue
					if not single and x > g.sx / 2:
						continue   # one half; the mirror is checked below
					var y := cell_map[z * g.sx + x]
					if y < 1 or y >= g.sy - 1 and up:
						continue
					if not _flat_patch(g, cell_map, x, z, y):
						continue
					var key := dz + absf(d - half_w * 0.45) * 0.3
					if key >= best_k:
						continue
					if _too_close(placed_at, x, face, z) or (not single and _too_close(placed_at, _mirror(g, x), face, z)):
						continue
					if not single:
						var mx := _mirror(g, x)
						if mx - x < 4 or not _flat_patch(g, cell_map, mx, z, y):
							continue
					best = Vector3i(x, y, z)
					best_k = key
			if best.x < 0:
				continue
			var rot := Modules.from_face(Vector3i.UP if up else Vector3i.DOWN, 0)
			if not up:
				rot = Modules.from_face(Vector3i.DOWN, _forward_yaw(Vector3i.DOWN))
			if not _put_module(g, best, Blocks.TURRET, rot):
				continue
			placed_at.append(Vector3i(best.x, face, best.z))
			have += 1
			if not single:
				var mx2 := _mirror(g, best.x)
				if _put_module(g, Vector3i(mx2, best.y, best.z), Blocks.TURRET, Modules.mirror_x(rot)):
					placed_at.append(Vector3i(mx2, face, best.z))
					have += 1
			done = true
			break
		if not done:
			continue
	if have < wanted:
		report.append("turrets: %d of %d" % [have, wanted])
	return have


## A 3x3 patch around (x, z) whose top (or bottom) cell is at the same y everywhere and plain hull, with
## solid hull below it.
static func _flat_patch(g: VoxelGrid, map: PackedInt32Array, x: int, z: int, y: int) -> bool:
	if x < 1 or z < 1 or x > g.sx - 2 or z > g.sz - 2:
		return false
	var below := 0
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			if map[(z + dz) * g.sx + x + dx] != y:
				return false
			if not _is_plain(g.get_at(x + dx, y, z + dz)):
				return false
			if g.get_at(x + dx, y - 1, z + dz) != 0 or g.get_at(x + dx, y + 1, z + dz) != 0:
				below += 1
	return below >= 5


static func _too_close(placed: Array[Vector3i], x: int, face: int, z: int) -> bool:
	for p in placed:
		if p.y == face and absi(p.x - x) < TURRET_SPACING and absi(p.z - z) < TURRET_SPACING:
			return true
	return false


# --- hangars (stage 2(a), docs/plan-hangar.md D11) ------------------------------------------

## Surface blocks a hangar may replace: the plain hull of fitted ships and the dark pirate hull of `Blueprints.pirate`.
const HANGAR_SURFACE: Array[int] = [Blocks.HULL, Blocks.ARMOR, Blocks.ACCENT, Blocks.S_HULL, Blocks.P_HULL, Blocks.P_ARMOR, Blocks.P_ACCENT]
## Modules whose clearance box a hangar must not grow into.
const CLEARANCE_MODULES: Array[int] = [Blocks.TURRET, Blocks.LASER_M, Blocks.THRUSTER_M, Blocks.THRUSTER_L, Blocks.HANGAR_S, Blocks.HANGAR_M]


## Stamps one hangar `id` (HANGAR_S or HANGAR_M) on the hull of the blueprint `bp` ({"grid", ...}) where its launch lane
## (the clearance box above the footprint, see `Modules.HANGARS`) is free. False when `id` is no hangar, `bp` has no grid
## or no surface patch fits. Deterministic: no randomness, the first best patch in z, x order.
static func add_hangar(bp: Dictionary, id: int) -> bool:
	var g := bp.get("grid") as VoxelGrid
	if g == null or not Modules.HANGARS.has(id):
		return false
	return place_hangar(g, id)


## `add_hangar` on a grid. The patch is a flat square of surface blocks (3x3 for HANGAR_S, 5x5 for HANGAR_M) on the top
## face, else on the bottom face, nearest to the centre line and a little aft of the middle; the footprint and the launch
## lane must stay clear of every other module's clearance box. Worker safe, like the rest of the fitter.
static func place_hangar(g: VoxelGrid, id: int) -> bool:
	var half := 0
	for o in Modules.footprint(id, 0):
		half = maxi(half, maxi(absi(o.x), absi(o.z)))
	var blocked := _clearance_cells(g)
	var cx := float(g.sx - 1) * 0.5
	var zt := float(g.sz) * 0.55
	var best := Vector3i(-1, -1, -1)
	var best_rot := 0
	var best_key := INF
	for face in 2:
		if best.x >= 0:
			break   # the top face is preferred; the bottom map (a full pass over the grid) is only built when the top has no room
		var up := face == 0
		var rot := Modules.from_face(Vector3i.UP, 0) if up else Modules.from_face(Vector3i.DOWN, _forward_yaw(Vector3i.DOWN))
		var map := _height_map(g, up)
		for z in range(half, g.sz - half):
			for x in range(half, g.sx - half):
				var y := map[z * g.sx + x]
				if y < 1 or y >= g.sy - 1:
					continue
				var key := absf(float(x) - cx) + absf(float(z) - zt) * 0.6
				if key >= best_key:
					continue
				if not _surface_patch(g, map, x, z, y, half, up):
					continue
				var c := Vector3i(x, y, z)
				if not _hangar_room(g, c, id, rot, blocked):
					continue
				best = c
				best_rot = rot
				best_key = key
	if best.x < 0:
		return false
	for o in Modules.footprint(id, best_rot):
		var c := best + o
		g.set_at(c.x, c.y, c.z, 0)
	return Modules.stamp(g, best, id, best_rot)


## A (2 half + 1)^2 patch around (x, z) whose outermost cell is at `y` everywhere, made of surface blocks, with solid hull
## behind it under at least 3 of 5 cells.
static func _surface_patch(g: VoxelGrid, map: PackedInt32Array, x: int, z: int, y: int, half: int, up: bool) -> bool:
	var behind := 0
	var all := 0
	var step := -1 if up else 1
	for dz in range(-half, half + 1):
		for dx in range(-half, half + 1):
			if map[(z + dz) * g.sx + x + dx] != y or not HANGAR_SURFACE.has(g.get_at(x + dx, y, z + dz)):
				return false
			all += 1
			if g.get_at(x + dx, y + step, z + dz) != 0:
				behind += 1
	return behind * 5 >= all * 3


## The footprint fits (plain cells or air), the launch lane is free and none of the new solid cells lies in the clearance
## box of another module.
static func _hangar_room(g: VoxelGrid, anchor: Vector3i, id: int, rot: int, blocked: Dictionary) -> bool:
	for o in Modules.footprint(id, rot):
		var c := anchor + o
		if not g.inside(c.x, c.y, c.z):
			return false
		var cid := g.cells[g.index(c.x, c.y, c.z)]
		if cid != 0 and not HANGAR_SURFACE.has(cid):
			return false
		if blocked.has(c):
			return false
	for o in Modules.clearance(id, rot):
		var p := anchor + o
		if g.inside(p.x, p.y, p.z) and g.cells[g.index(p.x, p.y, p.z)] != 0:
			return false
	return true


## Cells (as a set) inside the clearance box of every module of CLEARANCE_MODULES in `g`.
static func _clearance_cells(g: VoxelGrid) -> Dictionary:
	var out := {}
	for id in CLEARANCE_MODULES:
		var i := g.cells.find(id, 0)
		while i >= 0:
			var c := g.coords(i)
			for o in Modules.clearance(id, g.rot[i]):
				out[c + o] = true
			i = g.cells.find(id, i + 1)
	return out


# --- cargo and jump drive ---------------------------------------------------------------

## Stamps CARGO_L / CARGO_M into the interior, mirrored pairs where possible. Returns units placed.
static func _place_cargo(g: VoxelGrid, interior: PackedByteArray, units: int, report: Array[String]) -> int:
	if units <= 0:
		return 0
	var have := 0
	var l_count := units / (Modules.POWER[Blocks.CARGO_L] as int)
	var rest := units - l_count * (Modules.POWER[Blocks.CARGO_L] as int)
	var m_count := ceili(float(rest) / float(Modules.POWER[Blocks.CARGO_M] as int))
	var plan: Array[int] = []
	for k in l_count:
		plan.append(Blocks.CARGO_L)
	for k in m_count:
		plan.append(Blocks.CARGO_M)
	var k := 0
	while k < plan.size():
		var id := plan[k]
		var pair := k + 1 < plan.size() and plan[k + 1] == id
		var spot := _find_interior_spot(g, interior, id, pair)
		if spot.x < 0 and pair:
			pair = false
			spot = _find_interior_spot(g, interior, id, false)
		if spot.x < 0:
			break
		_put_module(g, spot, id, 0)
		have += Modules.POWER[id] as int
		k += 1
		if pair and _mirror(g, spot.x) != spot.x:
			_put_module(g, Vector3i(_mirror(g, spot.x), spot.y, spot.z), id, 0)
			have += Modules.POWER[id] as int
			k += 1
	if have < units:
		report.append("cargo: %d of %d units (no interior room)" % [have, units])
	return have


## First anchor (z from the middle outwards, floor first, x from the centre out) whose footprint lies in the
## interior with the floor under it solid; with `pair` its mirror image must fit too and not overlap.
static func _find_interior_spot(g: VoxelGrid, interior: PackedByteArray, id: int, pair: bool) -> Vector3i:
	var offs := Modules.footprint(id, 0)
	var w := 5 if id == Blocks.CARGO_L or id == Blocks.THRUSTER_L else 3
	var zs: Array[int] = []
	var mid := g.sz / 2
	for d in g.sz:
		if mid + d < g.sz:
			zs.append(mid + d)
		if d > 0 and mid - d >= 0:
			zs.append(mid - d)
	var cx := (g.sx - 1) / 2
	for z in zs:
		for y in g.sy:
			for dxx in g.sx:
				for sgn: int in [1, -1]:
					if dxx == 0 and sgn == -1:
						continue
					var x := cx + dxx * sgn
					if pair and x > cx:
						continue
					if x < 0 or x >= g.sx:
						continue
					if _interior_fits(g, interior, Vector3i(x, y, z), offs):
						if not pair:
							return Vector3i(x, y, z)
						var mx := _mirror(g, x)
						if mx - x >= w and _interior_fits(g, interior, Vector3i(mx, y, z), offs):
							return Vector3i(x, y, z)
	return Vector3i(-1, -1, -1)


static func _interior_fits(g: VoxelGrid, interior: PackedByteArray, a: Vector3i, offs: Array[Vector3i]) -> bool:
	var floor_ok := false
	for o in offs:
		var c := a + o
		if not g.inside(c.x, c.y, c.z):
			return false
		var i := g.index(c.x, c.y, c.z)
		if interior[i] == 0 or g.cells[i] != 0:
			return false
		if o.y == 0 and g.cells[i - g.px] != 0:
			floor_ok = true
	return floor_ok


static func _place_jump(g: VoxelGrid, interior: PackedByteArray, report: Array[String]) -> int:
	var spot := _find_interior_spot(g, interior, Blocks.JUMP_DRIVE, false)
	if spot.x < 0:
		report.append("jump drive: no interior room")
		return 0
	_put_module(g, spot, Blocks.JUMP_DRIVE, 0)
	return 1


# --- cockpit, connectivity, validation --------------------------------------------------

## Centroid (voxel coordinates, cell centres) of the largest GLASS cluster in the front half; else the top of
## the hull at the front on the centre line.
static func _cockpit(g: VoxelGrid) -> Vector3:
	var seen := PackedByteArray()
	seen.resize(g.cells.size())
	var best := Vector3.ZERO
	var best_n := 0
	for z in range(0, (g.sz + 1) / 2):
		for y in g.sy:
			for x in g.sx:
				var s := g.index(x, y, z)
				if g.cells[s] != Blocks.GLASS or seen[s] != 0:
					continue
				var q := PackedInt32Array([s])
				seen[s] = 1
				var head := 0
				var sum := Vector3.ZERO
				while head < q.size():
					var i := q[head]
					head += 1
					sum += Vector3(g.coords(i)) + Vector3(0.5, 0.5, 0.5)
					for o in g.nb:
						var j := i + o
						if g.cells[j] == Blocks.GLASS and seen[j] == 0:
							seen[j] = 1
							q.append(j)
				if q.size() > best_n:
					best_n = q.size()
					best = sum / float(q.size())
	if best_n > 0:
		return best
	var cx := (g.sx - 1) / 2
	for z in range(g.sz / 5, g.sz):
		for y in range(g.sy - 1, -1, -1):
			if g.get_at(cx, y, z) != 0:
				return Vector3(float(cx) + 0.5, float(y) + 1.5, float(z) + 0.5)
	return g.com()


## Everything solid must hang on the CORE: bridges leftovers with armour struts (a few rounds), prunes what
## still floats.
static func _connect_all(g: VoxelGrid, core: Vector3i, report: Array[String]) -> void:
	if core.x < 0:
		return
	var start := g.index(core.x, core.y, core.z)
	for round in 3:
		var seen := _flood_solid(g, PackedInt32Array([start]))
		var rest := PackedInt32Array()
		var left := 0
		for i in g.cells.size():
			if g.cells[i] != 0 and seen[i] == 0:
				left += 1
				rest.append(i)
		if left == 0:
			return
		# Bridge from the main body to the nearest leftover cell: multi-source from the main body's surface.
		var main := PackedInt32Array()
		for i in g.cells.size():
			if seen[i] == 1:
				main.append(i)
		if round < 2:
			var w := _bridge_to(g, main, seen)
			if w == 0:
				break
		else:
			break
	var seen2 := _flood_solid(g, PackedInt32Array([start]))
	var pruned := 0
	for i in g.cells.size():
		if g.cells[i] != 0 and seen2[i] == 0:
			g.set_index(i, 0)
			pruned += 1
	if pruned > 0:
		report.append("connect: pruned %d floating cells" % pruned)


## Air path from any cell of `main` (mask `seen`) to a solid cell outside it; the path becomes ARMOR.
static func _bridge_to(g: VoxelGrid, main: PackedInt32Array, seen: PackedByteArray) -> int:
	var n := g.cells.size()
	var prev := PackedInt32Array()
	prev.resize(n)
	prev.fill(-2)
	var q := PackedInt32Array()
	for s in main:
		prev[s] = -1
		q.append(s)
	var head := 0
	while head < q.size():
		var i := q[head]
		head += 1
		for o in g.nb:
			var j := i + o
			if j < 0 or j >= n or prev[j] != -2:
				continue
			if g.cells[j] != 0:
				if seen[j] == 0:
					var written := 0
					var k := i
					while k >= 0 and g.cells[k] == 0:
						var c := g.coords(k)
						g.set_at(c.x, c.y, c.z, Blocks.ARMOR, 128)
						written += 1
						k = prev[k]
					return written
				continue
			var c2 := g.coords(j)
			if not g.inside(c2.x, c2.y, c2.z):
				continue
			prev[j] = i
			q.append(j)
	return 0


static func _check_clearance(g: VoxelGrid, report: Array[String]) -> void:
	var bad := 0
	for id: int in [Blocks.TURRET, Blocks.LASER_M, Blocks.THRUSTER_M, Blocks.THRUSTER_L]:
		var i := g.cells.find(id, 0)
		while i >= 0:
			var c := g.coords(i)
			for o in Modules.clearance(id, g.rot[i]):
				var p := c + o
				if g.inside(p.x, p.y, p.z) and g.cells[g.index(p.x, p.y, p.z)] != 0:
					bad += 1
					break
			i = g.cells.find(id, i + 1)
	if bad > 0:
		report.append("clearance: %d mounts without free space" % bad)
