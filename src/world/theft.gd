class_name Theft
## Which blocks of the home station pirates may rip out (docs/plan-world-1.md decision 4). Only plain outer
## blocks are taken. Protected: the CORE, module cells (anchors and fillers), cells within `anchor_radius` of an
## intact ANCHOR block and cells within `turret_cover_cells` of an intact turret anchor. Deterministic.


## Cell coordinates of the protectors of `station`: {"anchors": Array[Vector3i], "turrets": Array[Vector3i]}.
static func protectors(station: VoxelBody) -> Dictionary:
	var g := station.grid
	var anchors: Array[Vector3i] = []
	var i := g.cells.find(Blocks.ANCHOR)
	while i >= 0:
		anchors.append(g.coords(i))
		i = g.cells.find(Blocks.ANCHOR, i + 1)
	var turrets: Array[Vector3i] = []
	for k in Modules.anchors(g, Blocks.TURRET):
		turrets.append(g.coords(k))
	return {"anchors": anchors, "turrets": turrets}


static func _near(c: Vector3i, list: Array[Vector3i], r: int) -> bool:
	var r2 := r * r
	for p in list:
		if (c - p).length_squared() <= r2:
			return true
	return false


static func _is_protected(g: VoxelGrid, c: Vector3i, prot: Dictionary) -> bool:
	var id := g.get_at(c.x, c.y, c.z)
	if id == Blocks.CORE or Modules.is_anchor(id) or Modules.is_filler(id):
		return true
	var t := Tuning.g()
	return _near(c, prot["anchors"] as Array[Vector3i], t.anchor_radius) \
		or _near(c, prot["turrets"] as Array[Vector3i], t.turret_cover_cells)


## True for cells pirates leave alone.
static func protected(station: VoxelBody, c: Vector3i) -> bool:
	return _is_protected(station.grid, c, protectors(station))


static func _exposed(g: VoxelGrid, i: int) -> bool:
	for o in g.nb:
		if g.cells[i + o] == 0:
			return true
	return false


## Outer plain cells in the window [lo, hi] (cell coordinates, inclusive, clipped to the grid):
## {"free": Array[Vector3i] (stealable), "protected": int}. In C++ (`scan_gd` is the same walk, 100 ms for 40k cells).
static func scan(station: VoxelBody, lo: Vector3i, hi: Vector3i) -> Dictionary:
	if NativeCore.enabled():
		var r := NativeCore.theft_scan(station.grid, lo, hi, _plain(), protectors(station))
		if not r.is_empty():
			return r
	return scan_gd(station, lo, hi)


## Per block id 1 for what a raider may rip out: not air, not the CORE, no part of a module.
static func _plain() -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(256)
	for id in range(1, 256):
		out[id] = 0 if id == Blocks.CORE or Modules.is_anchor(id) or Modules.is_filler(id) else 1
	return out


static func scan_gd(station: VoxelBody, lo: Vector3i, hi: Vector3i) -> Dictionary:
	var g := station.grid
	var prot := protectors(station)
	var free: Array[Vector3i] = []
	var n_prot := 0
	var a := lo.max(Vector3i.ZERO)
	var b := hi.min(Vector3i(g.sx - 1, g.sy - 1, g.sz - 1))
	for z in range(a.z, b.z + 1):
		for y in range(a.y, b.y + 1):
			var i := g.index(a.x, y, z) - 1
			for x in range(a.x, b.x + 1):
				i += 1
				var id := g.cells[i]
				if id == 0 or id == Blocks.CORE or Modules.is_anchor(id) or Modules.is_filler(id):
					continue
				if not _exposed(g, i):
					continue
				var c := Vector3i(x, y, z)
				if _is_protected(g, c, prot):
					n_prot += 1
				else:
					free.append(c)
	return {"free": free, "protected": n_prot}


static func _scan_all(station: VoxelBody) -> Dictionary:
	var g := station.grid
	return scan(station, Vector3i.ZERO, Vector3i(g.sx - 1, g.sy - 1, g.sz - 1))


## Share of the outer plain cells pirates may take (0.0 when nothing is outer).
static func unprotected_share(station: VoxelBody) -> float:
	var r := _scan_all(station)
	var n_free := (r["free"] as Array[Vector3i]).size()
	var total := n_free + (r["protected"] as int)
	return float(n_free) / float(total) if total > 0 else 0.0


static func core_cell(station: VoxelBody) -> Vector3i:
	var g := station.grid
	var i := station.anchor if station.anchor >= 0 and g.cells[station.anchor] != 0 else g.first_of(Blocks.CORE)
	return g.coords(i) if i >= 0 else Vector3i(g.sx, g.sy, g.sz) / 2


## `list` by distance from `from`, ties by index. One int per cell (distance above index), so the engine sorts them:
## a comparison in GDScript took longer than the scan.
static func _sorted(station: VoxelBody, list: Array[Vector3i], from: Vector3i, far_first: bool) -> Array[Vector3i]:
	var g := station.grid
	var keys := PackedInt64Array()
	keys.resize(list.size())
	for k in list.size():
		var c := list[k]
		var d := (c - from).length_squared()
		keys[k] = ((-d if far_first else d) << 32) + g.index(c.x, c.y, c.z)
	keys.sort()
	var out: Array[Vector3i] = []
	out.resize(keys.size())
	for k in keys.size():
		out[k] = g.coords(keys[k] & 0xffffffff)
	return out


## Up to `n` stealable outer cells, farthest from the core first (ties by index), deterministic.
static func candidates(station: VoxelBody, n: int) -> Array[Vector3i]:
	if n <= 0 or station.grid == null:
		return []
	var all := _sorted(station, _scan_all(station)["free"] as Array[Vector3i], core_cell(station), true)
	var out: Array[Vector3i] = []
	for k in mini(n, all.size()):
		out.append(all[k])
	return out


## A cached list of stealable cells stays valid for a while. A scan walks the whole grid, so
## raiders share one result per station instead of scanning on every steal; removals are dropped from it at once.
## (`Tuning.theft_cache_ttl_s`). A different cell count than at scan time means the player built or something else
## edited the station: the list is dropped and rescanned, so a cell that became inner is never stolen.
static var _cache := {}


## Cached stealable cells of `station` (see `scan`); rescanned after the TTL, after an edit (cell count changed) or `invalidate`.
static func free_cells(station: VoxelBody) -> Array[Vector3i]:
	var key := station.get_instance_id()
	var now := Time.get_ticks_msec()
	var e: Variant = _cache.get(key)
	if e != null and float(now - ((e as Dictionary)["t"] as int)) < Tuning.g().theft_cache_ttl_s * 1000.0 \
			and (e as Dictionary)["n"] == station.grid.count:
		return (e as Dictionary)["free"] as Array[Vector3i]
	for k: int in _cache.keys():   # freed stations
		if not is_instance_id_valid(k):
			_cache.erase(k)
	var free := _scan_all(station)["free"] as Array[Vector3i]
	_cache[key] = {"t": now, "free": free, "n": station.grid.count}
	return free


## Forgets the cached list of `station` (after it was edited on purpose).
static func invalidate(station: VoxelBody) -> void:
	_cache.erase(station.get_instance_id())


## Drops `cells` from the cached list after they were removed.
static func forget(station: VoxelBody, cells: Array[Vector3i]) -> void:
	var e: Variant = _cache.get(station.get_instance_id())
	if e == null:
		return
	var free := (e as Dictionary)["free"] as Array[Vector3i]
	(e as Dictionary)["n"] = station.grid.count   # our own removal is not an outside edit
	for c in cells:
		var k := free.find(c)
		if k >= 0:
			free.remove_at(k)


## The stealable cell nearest to `world_pos` (the "hull" a raider closes in on): {"cell": Vector3i, "dist": metres to
## its centre}, {} when nothing can be stolen.
static func nearest_free(station: VoxelBody, world_pos: Vector3) -> Dictionary:
	var g := station.grid
	if g == null:
		return {}
	var p := station.world_to_cell(world_pos)
	var best := Vector3i.ZERO
	var best_d := INF
	for c in free_cells(station):
		if g.cells[g.index(c.x, c.y, c.z)] == 0:
			continue
		var d := float((c - p).length_squared())
		if d < best_d:
			best_d = d
			best = c
	if best_d == INF:
		return {}
	return {"cell": best, "dist": station.cell_center_world(best).distance_to(world_pos)}


## Up to `n` stealable outer cells within `radius` cells of `near`, nearest first (from the shared cache).
static func candidates_near(station: VoxelBody, near: Vector3i, radius: int, n: int) -> Array[Vector3i]:
	if n <= 0 or station.grid == null:
		return []
	var g := station.grid
	var inside: Array[Vector3i] = []
	for c in free_cells(station):
		if (c - near).length_squared() <= radius * radius and g.cells[g.index(c.x, c.y, c.z)] != 0:
			inside.append(c)
	# The cache may be older than the last build: protection is checked again on the few cells that matter.
	var prot := protectors(station)
	inside = inside.filter(func(c: Vector3i) -> bool: return not _is_protected(g, c, prot))
	var all := _sorted(station, inside, near, false)
	return all.slice(0, n)


## The cells of `cells` that can go together without splitting the station or removing its core: each one is
## added in order and kept only when the whole chosen set still leaves the body connected.
static func safe_subset(station: VoxelBody, cells: Array[Vector3i]) -> Array[Vector3i]:
	var chosen: Array[Vector3i] = []
	for c in cells:
		chosen.append(c)
		if station.would_disconnect_cells(chosen):
			chosen.pop_back()
	return chosen
