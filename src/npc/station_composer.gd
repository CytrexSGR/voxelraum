class_name StationComposer
## Builds the voxel grids of NPC stations, gates and wrecks from the faction blueprints in
## `data/world/blueprints/<faction>/` (made by `tools/make_faction_blueprints.gd`).
##
## Pure functions of their arguments: the same (kind, faction, seed, size) gives byte-identical grids, also
## from a worker thread (own `RandomNumberGenerator`, clips and their turned variants are cached under a mutex).
## Station layout: a hub clip whose centre ARMOR marker becomes the CORE, arms (`pod`, `dock_arm`,
## `battery`) rooted on the hub rim with their 3x3 spine overlapped two layers into it, a spire standing on
## the hub top. Cell budgets steer how many optional sections are added (6k-9k small, 12k-16k large).

const DIR := "res://data/world/blueprints/"
const BUILDERS: PackedStringArray = ["shipwrights", "cranefolk", "salvagers", "lumen"]
## Cell windows of a composed station (small, large).
const MIN_CELLS: Array[int] = [6200, 12400]
const MAX_CELLS: Array[int] = [8800, 15700]
const PAD := 2
## Size of the landmark station of a faction core or trade hub (`LandmarkComposer`).
const LANDMARK := 2

static var _mutex := Mutex.new()
static var _clips: Dictionary = {}
static var _variants: Dictionary = {}
static var _flip_tables: Dictionary = {}
static var _rz_table: Array[PackedByteArray] = []


# --- public API ---------------------------------------------------------------------------------

## A station grid of `kind` (NpcStation.Kind) in `faction`'s style; `size` 0 (small), 1 (large) or `LANDMARK`. `nest` is
## what kind of pirate nest it is (`NestKinds.Kind`).
static func compose(kind: int, faction: String, seed_value: int, size: int, nest := 0) -> VoxelGrid:
	if kind == 4:
		var f4 := faction if BUILDERS.has(faction) else "salvagers"
		return compose_wreck(_default_section(f4), seed_value)
	if kind == 3 or faction == "pirates":
		return _compose_nest(seed_value, clampi(size, 0, 1), nest)
	var f := faction if BUILDERS.has(faction) else "shipwrights"
	if size >= LANDMARK:
		return LandmarkComposer.compose(kind, f, faction, seed_value)
	return _compose_station(kind, f, seed_value, clampi(size, 0, 1))


## Raises the TURRET count of a composed station grid to `want` (K1: the sim gives a small independent post a
## minimum defence, `ClassPower.min_turrets_for`; the live station gets the same number). New turrets stand on flat
## 3x3 plain-hull patches of the top and bottom surface with the module's clearance free, at least 4 cells apart,
## each as far as possible from the existing ones. Pure and deterministic in (grid, want, seed); worker safe after
## `Modules` was touched once. Returns the number added (fewer than asked when no patch is left).
## `maps`: the grid's top and bottom height map when the caller has them already (`ShipFitter._height_map`).
static func add_floor_turrets(g: VoxelGrid, want: int, seed_value: int, maps: Array[PackedInt32Array] = []) -> int:
	var have := Modules.anchors(g, Blocks.TURRET).size()
	if want <= have:
		return 0
	var rng := RandomNumberGenerator.new()
	rng.seed = Galaxy.mix(seed_value, 0x7F1)
	var spots: Array[Vector3i] = []   # existing turrets, (x, face, z) like the candidates
	for i in Modules.anchors(g, Blocks.TURRET):
		var c := g.coords(i)
		spots.append(Vector3i(c.x, 0 if Modules.rotate(g.rot[i], Vector3i.UP).y >= 0 else 1, c.z))
	var cands: Array[Vector3i] = []
	var cface: Array[int] = []
	for face in 2:
		var map := maps[face] if face < maps.size() else ShipFitter._height_map(g, face == 0)
		for z in range(1, g.sz - 1):
			for x in range(1, g.sx - 1):
				var y := map[z * g.sx + x]
				if y < 1 or y >= g.sy - 1 or not ShipFitter._flat_patch(g, map, x, z, y):
					continue
				cands.append(Vector3i(x, y, z))
				cface.append(face)
	var up_rot := Modules.from_face(Vector3i.UP, 0)
	var down_rot := Modules.from_face(Vector3i.DOWN, ShipFitter._forward_yaw(Vector3i.DOWN))
	var added := 0
	var centre := Vector3(g.sx, g.sy, g.sz) * 0.5
	while added < want - have:
		var best := -1
		var best_key := -1.0
		for k in cands.size():
			var c := cands[k]
			var face := cface[k]
			var rot := up_rot if face == 0 else down_rot
			var dmin := 1.0e9
			for sp in spots:
				if sp.y == face and absi(sp.x - c.x) < ShipFitter.TURRET_SPACING and absi(sp.z - c.z) < ShipFitter.TURRET_SPACING:
					dmin = -1.0
					break
				dmin = minf(dmin, Vector2(sp.x - c.x, sp.z - c.z).length())
			if dmin < 0.0:
				continue
			if spots.is_empty():
				dmin = 1000.0 - Vector3(c).distance_to(centre)
			var key := dmin + rng.randf() * 0.5
			if key > best_key and _turret_clear(g, c, rot):
				best_key = key
				best = k
		if best < 0:
			break
		var c2 := cands[best]
		var face2 := cface[best]
		cands.remove_at(best)
		cface.remove_at(best)
		if ShipFitter._put_module(g, c2, Blocks.TURRET, up_rot if face2 == 0 else down_rot):
			spots.append(Vector3i(c2.x, face2, c2.z))
			added += 1
	return added


## True when the module's clearance cells are air and inside the grid.
static func _turret_clear(g: VoxelGrid, anchor: Vector3i, rot: int) -> bool:
	for o in Modules.clearance(Blocks.TURRET, rot):
		var c := anchor + o
		if not g.inside(c.x, c.y, c.z) or g.get_at(c.x, c.y, c.z) != 0:
			return false
	return true


## The ring of a gate: 8-12 `gate_frame` segments on a ring of 35-55 cells inner radius (axis along z), pylons
## and a light rim; `damaged` leaves 2-3 neighbouring segments out and scorches the rest. `faction` "" is
## an independent lane (player kit frame), "pirates" the pirate frame.
static func compose_gate(faction: String, seed_value: int, damaged: bool) -> VoxelGrid:
	var key := "pirates/gate_frame"
	if BUILDERS.has(faction):
		key = faction + "/gate_frame"
	elif faction != "pirates":
		key = "player/gate_frame"
	var clip := _clip(key)
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("gate|%s|%d" % [key, seed_value])
	var r_in := rng.randi_range(35, 55)
	var depth := clip.size.z
	var band := clip.size.y
	var pylon := 12
	var n := 2 * (r_in + band + pylon) + 4
	var g := VoxelGrid.new(n, n, depth)
	var c := float(n) * 0.5
	var r_mid := float(r_in) + float(band) * 0.5
	var segs := clampi(roundi(TAU * r_mid / 31.0), 8, 12)
	var step := TAU / float(segs)
	var arc := step * r_mid
	var half_x := float(clip.size.x - 1) * 0.5
	var missing := {}
	var pylon_roll := rng.randi_range(0, 1)
	if damaged:
		var drng := RandomNumberGenerator.new()
		drng.seed = hash("gatedamage|%s|%d" % [key, seed_value])
		var m0 := drng.randi_range(0, segs - 1)
		for j in drng.randi_range(2, 3):
			missing[(m0 + j) % segs] = true
	var r_lo := float(r_in)
	var r_hi := float(r_in + band)
	var rz := _rz_quarter_table()
	var dark := damaged
	var cs := clip.size
	var cids := clip.ids
	var crots := clip.rots
	var cpaints := clip.paints
	for py in n:
		var dy := float(py) + 0.5 - c
		for px in n:
			var dx := float(px) + 0.5 - c
			var r := sqrt(dx * dx + dy * dy)
			if r < r_lo or r >= r_hi:
				continue
			var ang := atan2(dy, dx)
			var k := roundi(ang / step)
			var u := (ang - float(k) * step) * r_mid
			var seg := posmod(k, segs)
			if missing.has(seg):
				continue
			var cx := roundi(half_x + u * float(cs.x - 1) / arc)
			if cx < 0 or cx >= cs.x:
				continue
			var cy := clampi(int(r - r_lo), 0, cs.y - 1)
			var q := posmod(roundi((float(seg) * step - PI * 0.5) / (PI * 0.5)), 4)
			for z in depth:
				var ci := cx + cs.x * (cy + cs.y * z)
				var id := cids[ci]
				if id == 0:
					continue
				var rot_value := 0
				if Blocks.is_prop(id) or (Modules.is_anchor(id) and not Modules.FAMILY.values().has(id)):
					rot_value = rz[q * Modules.ORIENT_COUNT + crots[ci]]
				g.set_at(px, py, z, id, _shade(px, py, z, dark), rot_value, cpaints[ci])
	# pylons: radial 3x3 beams on the outer edge with a light at the tip
	var pylons := 4
	for j in pylons:
		var seg := (j * segs / pylons + pylon_roll) % segs
		if missing.has(seg):
			continue
		_pylon(g, c, float(seg) * step, r_hi - 3.0, r_hi + float(pylon), depth, dark)
	return g


## A wreck of the blueprint section "<faction>/<name>": 15-30 % of the cells removed in blobs, only the
## largest connected remainder kept, darkened. Never has a CORE. Thin lattices fall apart under blobs, so the
## cut is tried again with smaller blobs until at least 70 % of the section is left (best try wins).
static func compose_wreck(section: String, seed_value: int) -> VoxelGrid:
	if section.begins_with(Salvage.HULK_PREFIX):
		return _compose_hulk(section.trim_prefix(Salvage.HULK_PREFIX), seed_value)
	var clip := _clip(section)
	if clip == null:
		clip = _clip(_default_section("salvagers"))
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("wreck|%s|%d" % [section, seed_value])
	var best: VoxelGrid = null
	var best_n := -1
	for attempt in 8:
		var g := _wreck_cut(clip, rng, 1.0 - 0.1 * float(attempt))
		if g.count > best_n:
			best = g
			best_n = g.count
		if float(g.count) >= 0.70 * float(_clip_cells(clip)):
			break
	return best


## Paint index (`Blocks.PAINT`) of a hulk's scorched plating: the dark grey.
const HULK_PAINT := 14


## An old hulk "<class>/<faction>": the hull of the fleet blueprint, dark, without lights or core, either broken in two by
## a ragged gap across its longest side or with a third of its cells torn out.
static func _compose_hulk(what: String, seed_value: int) -> VoxelGrid:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("hulk|%s|%d" % [what, seed_value])
	var g := (Fleet.blueprint(what.get_slice("/", 0), what.get_slice("/", 1), seed_value)["grid"] as VoxelGrid).copy()
	for i in g.cells.size():
		var id := g.cells[i]
		if id == 0:
			continue
		if id == Blocks.CORE or id == Blocks.LIGHT or id == Blocks.NEON:
			g.set_index(i, Blocks.HULL)
		# Dead plating: dull and scorched in patches, so it reads as old next to the lit ships.
		g.shade[i] = (g.shade[i] * 9) / 20
		var at := g.coords(i)
		if hash(Vector4i(at.x / 3, at.y / 3, at.z / 3, seed_value)) % 4 != 0:
			g.paint[i] = HULK_PAINT
	var size := Vector3i(g.sx, g.sy, g.sz)
	if rng.randf() < 0.5:
		var axis := size.max_axis_index()
		var mid := float(size[axis]) * rng.randf_range(0.4, 0.6)
		var half := maxf(float(size[axis]) * 0.03, 1.5)
		for i in g.cells.size():
			if g.cells[i] != 0 and absf(float(g.coords(i)[axis]) - mid) < half + rng.randf() * 2.0:
				g.set_index(i, 0)
	else:
		var left := g.count - g.count / 3
		var guard := 0
		while g.count > left and guard < 2000:
			guard += 1
			var c := Vector3i(rng.randi_range(0, size.x - 1), rng.randi_range(0, size.y - 1), rng.randi_range(0, size.z - 1))
			if g.get_at(c.x, c.y, c.z) == 0:
				continue
			var rad := rng.randi_range(3, 6)
			for dz in range(-rad, rad + 1):
				for dy in range(-rad, rad + 1):
					for dx in range(-rad, rad + 1):
						if dx * dx + dy * dy + dz * dz <= rad * rad and g.get_at(c.x + dx, c.y + dy, c.z + dz) != 0:
							g.set_at(c.x + dx, c.y + dy, c.z + dz, 0)
		_keep_largest(g)
	_clear_broken_modules(g)
	return g


static func _clip_cells(clip: VoxelClip) -> int:
	var n := 0
	for id in clip.ids:
		if id != 0:
			n += 1
	return n


static func _wreck_cut(clip: VoxelClip, rng: RandomNumberGenerator, blob_scale: float) -> VoxelGrid:
	var sz := clip.size
	var g := VoxelGrid.new(sz.x + 2 * PAD, sz.y + 2 * PAD, sz.z + 2 * PAD)
	var off := Vector3i(PAD, PAD, PAD)
	var total := 0
	for z in sz.z:
		for y in sz.y:
			for x in sz.x:
				var i := x + sz.x * (y + sz.y * z)
				if clip.ids[i] != 0:
					g.set_at(x + off.x, y + off.y, z + off.z, clip.ids[i], _shade(x, y, z, true), clip.rots[i], clip.paints[i])
					total += 1
	var target := int(float(total) * rng.randf_range(0.15, 0.30) * blob_scale)
	var removed := 0
	var guard := 0
	while removed < target and guard < 200:
		guard += 1
		var c := Vector3i(rng.randi_range(0, sz.x - 1), rng.randi_range(0, sz.y - 1), rng.randi_range(0, sz.z - 1)) + off
		if g.get_at(c.x, c.y, c.z) == 0:
			continue
		var rad := rng.randf_range(2.0, 4.2) * maxf(blob_scale, 0.5)
		var ri := int(ceilf(rad))
		for dz in range(-ri, ri + 1):
			for dy in range(-ri, ri + 1):
				for dx in range(-ri, ri + 1):
					if float(dx * dx + dy * dy + dz * dz) > rad * rad * (0.7 + 0.3 * rng.randf()):
						continue
					if g.get_at(c.x + dx, c.y + dy, c.z + dz) != 0:
						g.set_at(c.x + dx, c.y + dy, c.z + dz, 0)
						removed += 1
	_keep_largest(g)
	_clear_broken_modules(g)
	return g


## Loads every blueprint and builds the turned variants ahead of the first jump.
static func warm_up() -> void:
	Modules.basis(0)
	ClassPower.station_defence(0, false, "shipwrights")  # loads the table a landmark reads on its worker
	_rz_quarter_table()
	for f in BUILDERS:
		for part: String in ["hub", "pod", "dock_arm", "battery", "spire", "gate_frame"]:
			_clip(f + "/" + part)
		_flip_table(0)
		_flip_table(2)
	for key: String in ["pirates/nest_core", "pirates/nest_battery", "pirates/gate_frame", "player/gate_frame", "lumen/light_garden"]:
		_clip(key)
	for key: String in SystemContent.WRECK_SECTIONS:
		_clip(key)
	for f in BUILDERS:
		for part: String in ["hub", "pod", "dock_arm", "battery", "spire"]:
			for t in 4:
				_variant(f + "/" + part, t, false)
				_variant(f + "/" + part, t, true)
	for t in 4:
		_variant("pirates/nest_core", t, false)
		_variant("pirates/nest_battery", t, false)
		_variant("pirates/nest_battery", t, true)
		_variant("lumen/light_garden", t, false)


# --- clips and variants -----------------------------------------------------------------------

static func _default_section(faction: String) -> String:
	for s in SystemContent.WRECK_SECTIONS:
		if s.begins_with(faction + "/"):
			return s
	return SystemContent.WRECK_SECTIONS[0]


static func _clip(key: String) -> VoxelClip:
	_mutex.lock()
	var c: VoxelClip = _clips.get(key)
	_mutex.unlock()
	if c != null:
		return c
	var loaded := BlueprintStore.load_clip(DIR + key + ".vxbp")
	if loaded == null:
		push_warning("StationComposer: blueprint missing: " + key)
		return null
	_mutex.lock()
	if not _clips.has(key):
		_clips[key] = loaded
	c = _clips[key]
	_mutex.unlock()
	return c


static func _shade(x: int, y: int, z: int, dark: bool) -> int:
	var s := 104 + ((x * 7 + y * 13 + z * 5) % 41)
	return (s * 11) / 20 if dark else s


## Orientation index table for a mirror across `axis` (0 x, 2 z): `M basis(rot) M`.
static func _flip_table(axis: int) -> PackedByteArray:
	_mutex.lock()
	var t: PackedByteArray = _flip_tables.get(axis, PackedByteArray())
	_mutex.unlock()
	if not t.is_empty():
		return t
	var m := Basis(Vector3(-1 if axis == 0 else 1, 0, 0), Vector3(0, 1, 0), Vector3(0, 0, -1 if axis == 2 else 1))
	t.resize(Modules.ORIENT_COUNT)
	for r in Modules.ORIENT_COUNT:
		var want := m * Modules.basis(r) * m
		t[r] = r
		for i in Modules.ORIENT_COUNT:
			if Modules.basis(i).is_equal_approx(want):
				t[r] = i
				break
	_mutex.lock()
	_flip_tables[axis] = t
	_mutex.unlock()
	return t


## rz[q * 24 + rot]: orientation after q quarter turns about the z axis.
static func _rz_quarter_table() -> PackedByteArray:
	_mutex.lock()
	var have := not _rz_table.is_empty()
	_mutex.unlock()
	if have:
		return _rz_table[0]
	var t := PackedByteArray()
	t.resize(4 * Modules.ORIENT_COUNT)
	for q in 4:
		var rzb := Basis(Vector3.BACK, float(q) * PI * 0.5)
		for r in Modules.ORIENT_COUNT:
			var want := rzb * Modules.basis(r)
			t[q * Modules.ORIENT_COUNT + r] = r
			for i in Modules.ORIENT_COUNT:
				if Modules.basis(i).is_equal_approx(want):
					t[q * Modules.ORIENT_COUNT + r] = i
					break
	_mutex.lock()
	if _rz_table.is_empty():
		_rz_table.append(t)
	_mutex.unlock()
	return t


static func _turns_rot(rot: int, id: int, t: int) -> int:
	if t == 0:
		return rot
	if Blocks.is_prop(id) or (Modules.is_anchor(id) and not Modules.FAMILY.values().has(id)):
		return Modules.yaw_turn(rot, t)
	return 0


## The clip turned `t` quarter turns about y (same turn as `VoxelClip.rotated_y`), optionally mirrored across
## the horizontal axis perpendicular to the arm direction. Dictionary: size, pos (x,y,z triplets), id, rot,
## paint (per cell), n, occ (dense occupancy), dir (arm direction, +x turned), root (centre of the root
## slice, local), base (centre of the y = 0 slice, local).
static func _variant(key: String, t: int, flip: bool) -> Dictionary:
	var vk := "%s|%d|%s" % [key, t, flip]
	_mutex.lock()
	var cached: Dictionary = _variants.get(vk, {})
	_mutex.unlock()
	if not cached.is_empty():
		return cached
	var clip := _clip(key)
	var sx := clip.size.x
	var sy := clip.size.y
	var sz := clip.size.z
	# size after the turns
	var w := sx
	var d := sz
	for _i in t:
		var tmp := w
		w = d
		d = tmp
	var dirs: Array[Vector3i] = [Vector3i.RIGHT, Vector3i.FORWARD, Vector3i.LEFT, Vector3i.BACK]
	var dir: Vector3i = dirs[t % 4]
	var flip_axis_z := dir.x != 0
	var ft := _flip_table(2 if flip_axis_z else 0) if flip else PackedByteArray()
	var pos := PackedInt32Array()
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	var occ := PackedByteArray()
	occ.resize(w * sy * d)
	for z in sz:
		for y in sy:
			for x in sx:
				var i := x + sx * (y + sy * z)
				var id := clip.ids[i]
				if id == 0:
					continue
				var cx := x
				var cz := z
				var cw := sx
				var cd := sz
				for _k in t:
					var nx := cz
					var nz := cw - 1 - cx
					cx = nx
					cz = nz
					var tmp2 := cw
					cw = cd
					cd = tmp2
				var r := _turns_rot(clip.rots[i], id, t)
				if flip:
					if flip_axis_z:
						cz = d - 1 - cz
					else:
						cx = w - 1 - cx
					if Blocks.is_prop(id) or (Modules.is_anchor(id) and not Modules.FAMILY.values().has(id)):
						r = ft[r]
				pos.append(cx)
				pos.append(y)
				pos.append(cz)
				ids.append(id)
				rots.append(r)
				paints.append(clip.paints[i])
				occ[cx + w * (y + sy * cz)] = 1
	var v := {"size": Vector3i(w, sy, d), "pos": pos, "id": ids, "rot": rots, "paint": paints, "n": ids.size(),
		"occ": occ, "dir": dir}
	# root slice: the layer at the hub end of the arm
	var root_plane := 0
	if dir.x < 0:
		root_plane = w - 1
	elif dir.z < 0:
		root_plane = d - 1
	v["root"] = _slice_centre(v, 0 if dir.x != 0 else 2, root_plane)
	v["base"] = _slice_centre(v, 1, 0)
	_mutex.lock()
	_variants[vk] = v
	_mutex.unlock()
	return v


## Centre (bounding box middle) of the occupied cells whose coordinate on `axis` is `plane`.
static func _slice_centre(v: Dictionary, axis: int, plane: int) -> Vector3i:
	var pos: PackedInt32Array = v["pos"]
	var lo := Vector3i(1 << 20, 1 << 20, 1 << 20)
	var hi := Vector3i(-(1 << 20), -(1 << 20), -(1 << 20))
	var found := false
	for k in pos.size() / 3:
		if pos[k * 3 + axis] != plane:
			continue
		found = true
		var c := Vector3i(pos[k * 3], pos[k * 3 + 1], pos[k * 3 + 2])
		lo = lo.min(c)
		hi = hi.max(c)
	if not found:
		var sz: Vector3i = v["size"]
		return Vector3i(sz.x / 2, sz.y / 2, sz.z / 2)
	var m := (lo + hi) / 2
	m[axis] = plane
	return m


# --- placement -------------------------------------------------------------------------------

## One section in the composition: variant, world origin (min corner), arm flag.
class Part:
	var key := ""
	var v: Dictionary = {}
	var origin := Vector3i.ZERO
	var own_hub := -1

	func box_lo() -> Vector3i:
		return origin

	func box_hi() -> Vector3i:
		return origin + (v["size"] as Vector3i) - Vector3i.ONE


class Plan:
	var parts: Array[Part] = []
	var hubs: Array[Part] = []
	var boxes: Array[Array] = []  # extra solid boxes {lo, hi} (tubes)
	var total := 0
	var core := Vector3i.ZERO


static func _overlaps(alo: Vector3i, ahi: Vector3i, blo: Vector3i, bhi: Vector3i) -> bool:
	return alo.x <= bhi.x and ahi.x >= blo.x and alo.y <= bhi.y and ahi.y >= blo.y and alo.z <= bhi.z and ahi.z >= blo.z


## Outermost occupied cell of `hub` along the line from `start` (hub-local) in direction `dir`.
static func _rim(v: Dictionary, start: Vector3i, dir: Vector3i) -> Vector3i:
	var sz: Vector3i = v["size"]
	var occ: PackedByteArray = v["occ"]
	var c := start
	var last := start
	while c.x >= 0 and c.y >= 0 and c.z >= 0 and c.x < sz.x and c.y < sz.y and c.z < sz.z:
		if occ[c.x + sz.x * (c.y + sz.y * c.z)] != 0:
			last = c
		c += dir
	return last


static func _hub_centre(v: Dictionary) -> Vector3i:
	var sz: Vector3i = v["size"]
	return Vector3i((sz.x - 1) / 2, (sz.y - 1) / 2, (sz.z - 1) / 2)


static func _fits(plan: Plan, part: Part) -> bool:
	var lo := part.box_lo()
	var hi := part.box_hi()
	for p in plan.parts:
		if _overlaps(lo, hi, p.box_lo(), p.box_hi()):
			return false
	for i in plan.hubs.size():
		if i == part.own_hub:
			continue
		var h := plan.hubs[i]
		if _overlaps(lo, hi, h.box_lo(), h.box_hi()):
			return false
	for b in plan.boxes:
		if _overlaps(lo, hi, b[0] as Vector3i, b[1] as Vector3i):
			return false
	return true


## Face index: 0 +x (E), 1 +z (S), 2 -x (W), 3 -z (N).
const _FACE_DIR: Array[Vector3i] = [Vector3i(1, 0, 0), Vector3i(0, 0, 1), Vector3i(-1, 0, 0), Vector3i(0, 0, -1)]
## Turns of the arm clip so that its +x axis points along the face direction.
const _FACE_TURNS: Array[int] = [0, 3, 2, 1]


## Tries to put arm `part_name` on `face` of hub `hub_i`, `offset` cells sideways of the hub centre line.
## Returns the cell count added (0 when it does not fit or exceeds `limit`).
static func _add_arm(plan: Plan, f: String, part_name: String, hub_i: int, face: int, offset: int, flip: bool, limit: int) -> int:
	var hub := plan.hubs[hub_i]
	var d := _FACE_DIR[face]
	var side := Vector3i(d.z, 0, -d.x)
	var key := f + "/" + part_name
	var v := _variant(key, _FACE_TURNS[face], flip)
	if plan.total + (v["n"] as int) > limit:
		return 0
	var hc := _hub_centre(hub.v)
	var rim := _rim(hub.v, hc + side * offset, d)
	var root: Vector3i = v["root"]
	var part := Part.new()
	part.key = key
	part.v = v
	part.own_hub = hub_i
	part.origin = hub.origin + rim - d - root
	if not _fits(plan, part):
		return 0
	plan.parts.append(part)
	plan.total += v["n"] as int
	return v["n"] as int


static func _add_hub(plan: Plan, f: String, origin: Vector3i) -> Part:
	var h := Part.new()
	h.key = f + "/hub"
	h.v = _variant(h.key, 0, false)
	h.origin = origin
	plan.hubs.append(h)
	plan.total += h.v["n"] as int
	return h


## Spire standing on the top of hub `hub_i`.
static func _add_spire(plan: Plan, f: String, hub_i: int, limit: int) -> int:
	var hub := plan.hubs[hub_i]
	var v := _variant(f + "/spire", 0, false)
	if plan.total + (v["n"] as int) > limit:
		return 0
	var hc := _hub_centre(hub.v)
	var sz: Vector3i = hub.v["size"]
	var occ: PackedByteArray = hub.v["occ"]
	var top := hc.y
	for y in range(sz.y - 1, -1, -1):
		if occ[hc.x + sz.x * (y + sz.y * hc.z)] != 0:
			top = y
			break
	var base: Vector3i = v["base"]
	var part := Part.new()
	part.key = f + "/spire"
	part.v = v
	part.own_hub = hub_i
	part.origin = hub.origin + Vector3i(hc.x, top - 1, hc.z) - base
	plan.parts.append(part)
	plan.total += v["n"] as int
	return v["n"] as int


static func _compose_station(kind: int, f: String, seed_value: int, size: int) -> VoxelGrid:
	var hubs_n := 1 if size == 0 else 2
	var bonus := 0
	var topper: Dictionary = {}
	if f == "lumen" and kind == 2:
		topper = _variant("lumen/light_garden", 0, false)
	var g: VoxelGrid = null
	var prev_total := -1
	# The plan counts sections, tubes and overlaps only approximately: when the written grid misses the cell
	# window, the same layout is planned again with the target moved by the miss.
	for attempt in 9:
		var rng := RandomNumberGenerator.new()
		rng.seed = hash("station|%d|%s|%d|%d" % [kind, f, seed_value, size])
		var plan := _station_plan(kind, f, size, hubs_n, rng, bonus)
		if plan.total < MIN_CELLS[size] and hubs_n < 4:
			hubs_n += 1
			continue
		g = _write_station(plan, f, kind, rng, hubs_n - 1, topper)
		if g.count < MIN_CELLS[size] and plan.total == prev_total and hubs_n < 4:
			# no more section fits: add a hub instead
			hubs_n += 1
			bonus = 0
			prev_total = -1
		elif g.count < MIN_CELLS[size]:
			prev_total = plan.total
			bonus += MIN_CELLS[size] - g.count + 250
		elif g.count > MAX_CELLS[size]:
			bonus -= g.count - MAX_CELLS[size] + 250
		else:
			break
	return g


## Fisher-Yates on the caller's generator (Array.shuffle would use the global one and break determinism).
static func _shuffled(arr: Array, rng: RandomNumberGenerator) -> Array:
	var out := arr.duplicate()
	for i in range(out.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t: Variant = out[i]
		out[i] = out[j]
		out[j] = t
	return out


## Puts `part` on the first free face of the first hub of `hub_order` where it fits; faces and sideways
## offsets are tried in a seeded random order. Returns the cell count added (0 when nothing fits).
static func _place(plan: Plan, f: String, part: String, hub_order: Array, used: Array[PackedByteArray], rng: RandomNumberGenerator, flip_bias: bool, big: bool, limit: int) -> int:
	var mirror := f != "salvagers"
	for hi: int in hub_order:
		for face: int in _shuffled([0, 1, 2, 3], rng):
			if used[hi][face] != 0:
				continue
			var offs: Array = _shuffled([0, -5, 5], rng) if big else (_shuffled([-8, 8], rng) + _shuffled([-5, 5, -14, 14], rng) + [0])
			for off: int in offs:
				var flip := ((face >= 2) != flip_bias) if mirror else rng.randf() < 0.5
				var jitter := 0 if mirror else rng.randi_range(-1, 1)
				var n := _add_arm(plan, f, part, hi, face, off + jitter, flip, limit)
				if n > 0:
					return n
	return 0


## Hubs joined by tubes in a staircase (every link goes +x or +z, chosen by the seed), required sections of
## the kind first, then optional sections until the cell target is reached. Which hub, face and sideways
## offset a section takes comes from the seed, so no two stations of a faction are the same building.
static func _station_plan(kind: int, f: String, size: int, hubs_n: int, rng: RandomNumberGenerator, bonus: int) -> Plan:
	var plan := Plan.new()
	var lo_n := MIN_CELLS[size]
	var hi_n := MAX_CELLS[size]
	var target := int(lerpf(float(lo_n) + 400.0, float(hi_n) - 500.0, rng.randf())) + bonus
	var flip_bias := rng.randf() < 0.5
	var a := _add_hub(plan, f, Vector3i.ZERO)
	var hc := _hub_centre(a.v)
	var hsz: Vector3i = a.v["size"]
	var used: Array[PackedByteArray] = [PackedByteArray([0, 0, 0, 0])]
	if f == "lumen" and kind == 2:
		plan.total += _variant("lumen/light_garden", 0, false)["n"] as int
	for i in range(1, hubs_n):
		var prev := plan.hubs[i - 1]
		var link := 0 if rng.randf() < 0.5 else 1  # face of `prev`: 0 = +x, 1 = +z
		var d := _FACE_DIR[link]
		var step := Vector3i(hsz.x + 12, 0, 0) if link == 0 else Vector3i(0, 0, hsz.z + 12)
		var rim_a := _rim(prev.v, hc, d)
		var b := _add_hub(plan, f, prev.origin + step)
		var rim_b := _rim(b.v, hc, -d)
		used[i - 1][link] = 1
		used.append(PackedByteArray([0, 0, 0, 0]))
		used[i][link + 2] = 1
		var c := prev.origin + hc
		var p0 := prev.origin + rim_a - d
		var p1 := b.origin + rim_b + d
		for w: int in [1, 2]:
			var lo_v := Vector3i(c.x - w, c.y - w, c.z - w)
			var hi_v := Vector3i(c.x + w, c.y + w, c.z + w)
			if d.x != 0:
				lo_v.x = p0.x
				hi_v.x = p1.x
			else:
				lo_v.z = p0.z
				hi_v.z = p1.z
			plan.boxes.append([lo_v, hi_v])
		plan.total += (absi(p1.x - p0.x) + absi(p1.z - p0.z) + 1) * 9
	var all_hubs: Array = range(hubs_n)
	match kind:
		0:  # TRADE_POST: hub, 2 dock arms, 4-6 pods; the second dock arm only when four pods still fit
			var pods := rng.randi_range(4, 6)
			var can_dock_first := plan.total + (_variant(f + "/dock_arm", 0, false)["n"] as int) * 2 + (_variant(f + "/pod", 0, false)["n"] as int) * 4 <= hi_n
			var snap_parts := plan.parts.size()
			var snap_total := plan.total
			var placed := 0
			# new random faces until the four pods fit beside the two dock arms; the last try puts the pods first
			for attempt in 8:
				plan.parts.resize(snap_parts)
				plan.total = snap_total
				var docks_first := can_dock_first and attempt < 7
				placed = 0
				_place(plan, f, "dock_arm", _shuffled(all_hubs, rng), used, rng, flip_bias, true, hi_n)
				if docks_first:
					_place(plan, f, "dock_arm", _shuffled(all_hubs, rng), used, rng, flip_bias, true, hi_n)
				for k in 4:
					if _place(plan, f, "pod", _shuffled(all_hubs, rng), used, rng, flip_bias, false, hi_n) > 0:
						placed += 1
				if not docks_first:
					_place(plan, f, "dock_arm", _shuffled(all_hubs, rng), used, rng, flip_bias, true, hi_n)
				if placed >= 4:
					break
			for k in range(placed, pods):
				_place(plan, f, "pod", _shuffled(all_hubs, rng), used, rng, flip_bias, false, hi_n)
		1:  # SHIPYARD: spire, 2-3 big dock arms
			_add_spire(plan, f, 0, hi_n)
			for i in range(1, hubs_n):
				if rng.randf() < 0.6:
					_add_spire(plan, f, i, hi_n)
			for k in rng.randi_range(2, 3):
				_place(plan, f, "dock_arm", _shuffled(all_hubs, rng), used, rng, flip_bias, true, hi_n)
		_:  # OUTPOST: spire, 2 batteries (+1)
			_add_spire(plan, f, 0, hi_n)
			for i in range(1, hubs_n):
				if rng.randf() < 0.6:
					_add_spire(plan, f, i, hi_n)
			for k in rng.randi_range(2, 3):
				_place(plan, f, "battery", _shuffled(all_hubs, rng), used, rng, flip_bias, false, hi_n)
	# optional sections until the target count is reached
	var tries := 0
	while plan.total < target and tries < 120:
		tries += 1
		var which := "pod"
		var r := rng.randf()
		match kind:
			0:  # trade posts keep their 4-6 pods
				var n_pods := 0
				for p in plan.parts:
					if p.key.ends_with("/pod"):
						n_pods += 1
				which = "pod" if (r < 0.8 and n_pods < 6) else "battery"
			1:
				which = "pod" if r < 0.45 else ("battery" if r < 0.85 else "dock_arm")
			_:
				which = "battery" if r < 0.5 else "pod"
		_place(plan, f, which, _shuffled(all_hubs, rng), used, rng, flip_bias, which == "dock_arm", hi_n)
	return plan


static func _write_station(plan: Plan, f: String, kind: int, rng: RandomNumberGenerator, mast_hub: int, topper: Dictionary) -> VoxelGrid:
	var lo := Vector3i(1 << 20, 1 << 20, 1 << 20)
	var hi := Vector3i(-(1 << 20), -(1 << 20), -(1 << 20))
	var all: Array[Part] = []
	all.append_array(plan.hubs)
	all.append_array(plan.parts)
	for p in all:
		lo = lo.min(p.box_lo())
		hi = hi.max(p.box_hi())
	for b in plan.boxes:
		lo = lo.min(b[0] as Vector3i)
		hi = hi.max(b[1] as Vector3i)
	if not topper.is_empty():
		hi.y += (topper["size"] as Vector3i).y
	# room for a mast on the top
	hi.y += 16
	var shift := Vector3i(PAD, PAD, PAD) - lo
	var size := hi - lo + Vector3i.ONE + Vector3i(2 * PAD, 2 * PAD, 2 * PAD)
	var g := VoxelGrid.new(size.x, size.y, size.z)
	for p in all:
		_stamp(g, p.v, p.origin + shift)
	for b in plan.boxes:
		var blo: Vector3i = (b[0] as Vector3i) + shift
		var bhi: Vector3i = (b[1] as Vector3i) + shift
		var inner := bhi.y - blo.y < 3
		for z in range(blo.z, bhi.z + 1):
			for y in range(blo.y, bhi.y + 1):
				for x in range(blo.x, bhi.x + 1):
					if inner:
						g.set_at(x, y, z, Blocks.ARMOR, _shade(x, y, z, false), 0, 2)
					elif ((x - blo.x) % 6 == 0 and (y == blo.y or y == bhi.y or z == blo.z or z == bhi.z)) if bhi.x - blo.x > bhi.z - blo.z \
							else ((z - blo.z) % 6 == 0 and (y == blo.y or y == bhi.y or x == blo.x or x == bhi.x)):
						g.set_at(x, y, z, Blocks.PLATE, _shade(x, y, z, false), 0, 2)
	var hub0: Part = plan.hubs[0]
	var hc := _hub_centre(hub0.v)
	var cc := hub0.origin + shift + hc
	if g.get_at(cc.x, cc.y, cc.z) == Blocks.ARMOR:
		g.set_at(cc.x, cc.y, cc.z, Blocks.CORE, 128, 0, 0)
	else:
		push_warning("StationComposer: hub %s has no centre marker" % f)
	# spires were placed in `parts`; the lumen garden crowns the hub, the outposts get a mast
	if not topper.is_empty():
		var h2: Part = plan.hubs[0]
		var occ: PackedByteArray = h2.v["occ"]
		var sz2: Vector3i = h2.v["size"]
		var top := hc.y
		for y in range(sz2.y - 1, -1, -1):
			if occ[hc.x + sz2.x * (y + sz2.y * hc.z)] != 0:
				top = y
				break
		var tb: Vector3i = _slice_centre(topper, 1, 0)
		_stamp(g, topper, h2.origin + shift + Vector3i(hc.x, top - 1, hc.z) - tb)
	if kind == 2:
		_mast(g, plan.hubs[mast_hub], shift)
	return g


## Writes the cells of variant `v` with its min corner at `origin` (grid coordinates).
static func _stamp(g: VoxelGrid, v: Dictionary, origin: Vector3i) -> void:
	var pos: PackedInt32Array = v["pos"]
	var ids: PackedByteArray = v["id"]
	var rots: PackedByteArray = v["rot"]
	var paints: PackedByteArray = v["paint"]
	for k in ids.size():
		var x := origin.x + pos[k * 3]
		var y := origin.y + pos[k * 3 + 1]
		var z := origin.z + pos[k * 3 + 2]
		g.set_at(x, y, z, ids[k], _shade(x, y, z, false), rots[k], paints[k])


## Antenna mast on the outer part of a hub's top: girders with an antenna at the tip.
static func _mast(g: VoxelGrid, hub: Part, shift: Vector3i) -> void:
	var hc := _hub_centre(hub.v)
	var sz: Vector3i = hub.v["size"]
	var occ: PackedByteArray = hub.v["occ"]
	var mx := hc.x + sz.x / 4
	var top := -1
	for y in range(sz.y - 1, -1, -1):
		if occ[mx + sz.x * (y + sz.y * hc.z)] != 0:
			top = y
			break
	if top < 0:
		return
	var up := Modules.from_face(Vector3i.UP, 0)
	var base := hub.origin + shift + Vector3i(mx, top + 1, hc.z)
	for k in 12:
		g.set_at(base.x, base.y + k, base.z, Blocks.GIRDER, 128, up, 0)
	g.set_at(base.x, base.y + 12, base.z, Blocks.ANTENNA, 128, up, 0)
	g.set_at(base.x, base.y + 13, base.z, Blocks.LIGHT, 128, 0, 6)


# --- nest ----------------------------------------------------------------------------------------

## By `NestKinds.Kind` (den, depot, gun nest, breakers' yard): the share of the den's rock shell a small and a large one
## has (its structures take the rest of the cell budget) and the cells its grid is wider than a den's on every side.
const NEST_SHELL: Array = [[1.0, 1.0], [0.27, 0.32], [0.55, 0.75], [0.65, 0.92]]
const NEST_EXTRA: Array[int] = [0, 6, 16, 17]
## TURRETs of a depot and of a gun nest by size: half and one and a half times what a den has on average.
const DEPOT_TURRETS: Array[int] = [4, 10]
const GUN_TURRETS: Array[int] = [13, 30]
## The batteries of a gun nest stand this far out of the shell, on masts.
const GUN_LIFT := 9
## The gantry of a breakers' yard: half its inner width and height, and how far it reaches past the shell (small, large).
## A hull of the player's block size is up to 14 m wide and 9 m high and lies along the gantry.
const YARD_HALF_W := 10
const YARD_HALF_H := 9
const YARD_REACH: Array[int] = [26, 30]
## Paint indices (`Blocks.PAINT`): the yellow of the gantry and the colours of a depot's containers.
const YARD_PAINT := 13
const CONTAINER_PAINTS: Array[int] = [3, 8, 10, 13, 15, 11]


## Where the hull of a breakers' yard hangs: "dir" (in the station's own axes), "from" m out of its middle to the hull's
## inner end. The grid's middle is the station's position, the core half a cell further along every axis.
static func yard_berth(seed_value: int, size: int) -> Dictionary:
	var shell_r := (23 if size == 0 else 33) + 2
	return {"dir": _FACE_DIR[_yard_face(seed_value)], "from": float(shell_r) + 4.0}


static func _yard_face(seed_value: int) -> int:
	return Galaxy.mix(seed_value, 0x59a2d) & 3


static func _compose_nest(seed_value: int, size: int, nest := 0) -> VoxelGrid:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("nest|%d|%d" % [seed_value, size])
	var core_v := _variant("pirates/nest_core", 0, false)
	var cs: Vector3i = core_v["size"]
	var radius := 23 if size == 0 else 33
	var thick := 2
	var margin := 14 if size == 0 else 16
	var half := radius + thick + margin + NEST_EXTRA[nest]
	var n := 2 * half + 2
	var g := VoxelGrid.new(n, n, n)
	var c := Vector3i(half + 1, half + 1, half + 1)
	var tl := c - _hub_centre(core_v)
	_stamp(g, core_v, tl)
	var yard_d := _FACE_DIR[_yard_face(seed_value)]
	# rock shell: the cells of a thick band around the core, thinned by noise to the cell budget
	var budget := 3200 if size == 0 else 5600
	budget += rng.randi_range(0, 700)
	budget = roundi(float(budget) * (NEST_SHELL[nest][size] as float))
	var noise := FastNoiseLite.new()
	noise.seed = int(hash("nestnoise|%d" % seed_value) & 0x7fffffff)
	noise.frequency = 0.07
	noise.fractal_octaves = 2
	var open_dir := Vector3(rng.randf_range(-1, 1), rng.randf_range(-0.3, 0.3), rng.randf_range(-1, 1)).normalized()
	if nest == NestKinds.Kind.YARD:
		open_dir = Vector3(yard_d)   # the shell opens where the gantry stands
	var band_lo := radius - thick
	var band_hi := radius + thick
	var blo2 := band_lo * band_lo
	var bhi2 := band_hi * band_hi
	var cand_idx := PackedInt32Array()
	var cand_off := PackedFloat32Array()
	var cand_nv := PackedFloat32Array()
	for dz in range(-band_hi, band_hi + 1):
		for dy in range(-band_hi, band_hi + 1):
			var yz := dy * dy + dz * dz
			if yz > bhi2:
				continue
			var xo := int(sqrt(float(bhi2 - yz)))
			var xi := int(ceilf(sqrt(float(maxi(blo2 - yz, 0)))))
			for dx in range(-xo, xo + 1):
				if dx > -xi and dx < xi:
					continue
				var r := sqrt(float(dx * dx + yz))
				if r < float(band_lo) or r > float(band_hi):
					continue
				var x := c.x + dx
				var y := c.y + dy
				var z := c.z + dz
				var openness := Vector3(float(dx), float(dy), float(dz)).dot(open_dir) / maxf(r, 1.0)
				cand_idx.append(g.index(x, y, z))
				cand_off.append(absf(r - float(radius)))
				cand_nv.append(noise.get_noise_3d(float(x), float(y), float(z)) * 2.0 - 1.6 * maxf(openness - 0.35, 0.0))
	# thickness of the shell follows the noise; a bias moves it until the cell budget is met
	var amp := 1.1
	var bias_lo := -1.0
	var bias_hi := float(thick) + 1.0
	for _it in 9:
		var mid := (bias_lo + bias_hi) * 0.5
		var cnt := 0
		for k in cand_idx.size():
			if cand_off[k] <= mid + amp * cand_nv[k]:
				cnt += 1
		if cnt < budget:
			bias_lo = mid
		else:
			bias_hi = mid
	var shell := PackedInt32Array()
	for k in cand_idx.size():
		if cand_off[k] <= bias_hi + amp * cand_nv[k]:
			shell.append(cand_idx[k])
	# keep the largest connected piece of the shell (the shell's own cells only)
	# the shell's pieces: every piece of some size stays, tethered to the core by a 3x3 strut
	var pieces := _components(g, shell)
	var ctr := _hub_centre(core_v)
	var struts := 0
	for comp in pieces:
		if comp.size() < (60 if nest == NestKinds.Kind.DEPOT else 90):   # the depot's thin shell keeps smaller rags
			continue
		var best := comp[0]
		var best_d := 1e30
		for i in comp:
			var dd := Vector3(g.coords(i) - c).length_squared()
			if dd < best_d:
				best_d = dd
				best = i
		for i in comp:
			var cc := g.coords(i)
			var roll := rng.randf()
			var id := Blocks.ROCK
			if roll < 0.04:
				id = Blocks.IRON
			elif roll < 0.055:
				id = Blocks.CRYSTAL
			else:
				# pirate plating: welded dark armour plates and red patches over the rock (hash, no rng draw)
				var ph := ((((cc.x / 3) * 73856093) ^ ((cc.y / 3) * 19349663) ^ ((cc.z / 3) * 83492791)) & 0xffff) % 100
				if ph < 34:
					id = Blocks.ARMOR
				elif ph < 44:
					id = Blocks.ACCENT
			g.set_at(cc.x, cc.y, cc.z, id, 100 + ((cc.x * 5 + cc.y * 3 + cc.z * 11) % 56), 0, 0)
		var target := Vector3(g.coords(best))
		var from := Vector3(c)
		var len := from.distance_to(target)
		var t := 0.0
		while t <= len:
			var p := from + (target - from) * (t / len)
			for a in range(-1, 2):
				for b in range(-1, 2):
					for k in range(-1, 2):
						if (absi(a) + absi(b) + absi(k)) > 2:
							continue
						var q := Vector3i(roundi(p.x), roundi(p.y), roundi(p.z)) + Vector3i(a, b, k)
						if g.get_at(q.x, q.y, q.z) == 0:
							g.set_at(q.x, q.y, q.z, Blocks.ARMOR, 110, 0, 2)
			t += 0.6
		struts += 1
	if struts == 0:
		push_warning("StationComposer: nest shell has no piece")
	# batteries on the shell's outside, one per quarter turn (large: also on both sides of it)
	var plan := Plan.new()
	var arms: Array = [[0, 0], [1, 0], [2, 0], [3, 0]]
	if size == 1:
		arms.append_array([[0, 18], [0, -18], [2, 18], [2, -18], [1, 18], [1, -18], [3, 18], [3, -18]])
	var lift := 0
	if nest == NestKinds.Kind.DEPOT:
		arms.clear()   # its few guns stand on the containers
	elif nest == NestKinds.Kind.GUNS:
		lift = GUN_LIFT
		if size == 1:
			arms.resize(10)
	elif nest == NestKinds.Kind.YARD:
		arms = arms.filter(func(a: Array) -> bool: return _FACE_DIR[a[0] as int] != yard_d)
	var placed := 0
	var lim := (7900 if size == 0 else (13900 if nest == NestKinds.Kind.YARD else 14500))
	var gcentre := c
	for a: Array in arms:
		var face := a[0] as int
		var d := _FACE_DIR[face]
		var side := Vector3i(d.z, 0, -d.x)
		var key := "pirates/nest_battery"
		var v := _variant(key, _FACE_TURNS[face], face >= 2)
		var rim := _rim_grid(g, gcentre + side * (a[1] as int), d)
		if lift > 0 and g.get_at(rim.x, rim.y, rim.z) == 0:
			continue   # nothing for its mast to stand on
		var origin := rim - d - (v["root"] as Vector3i) + d * lift
		var alo := origin
		var ahi := origin + (v["size"] as Vector3i) - Vector3i.ONE
		if ahi.x >= n or ahi.y >= n or ahi.z >= n or alo.x < 0 or alo.z < 0 or alo.y < 0:
			continue
		var clash := false
		for p in plan.parts:
			if _overlaps(alo, ahi, p.box_lo(), p.box_hi()):
				clash = true
		if clash or g.count + placed + (v["n"] as int) > lim:
			continue
		var part := Part.new()
		part.key = key
		part.v = v
		part.origin = origin
		plan.parts.append(part)
		placed += v["n"] as int
		if lift > 0:
			_gun_mast(g, rim - d * 2, rim + d * lift, side)
	for p in plan.parts:
		_stamp(g, p.v, p.origin)
	match nest:
		NestKinds.Kind.DEPOT:
			_depot_racks(g, c, radius + thick, size, seed_value)
			_nest_dress(g, c, radius + thick, false)
			add_floor_turrets(g, DEPOT_TURRETS[size], seed_value)
		NestKinds.Kind.GUNS:
			_gun_decks(g, c, radius + thick, size)
			_nest_dress(g, c, radius + thick, false, Vector3.ZERO, 1.9)
			add_floor_turrets(g, GUN_TURRETS[size], seed_value)
		NestKinds.Kind.YARD:
			_gantry(g, c, radius + thick, size, yard_d)
			_nest_dress(g, c, radius + thick, false, Vector3(yard_d))
		_:
			_nest_dress(g, c, radius + thick)
	var cc2 := tl + ctr
	if g.get_at(cc2.x, cc2.y, cc2.z) == Blocks.ARMOR:
		g.set_at(cc2.x, cc2.y, cc2.z, Blocks.CORE, 128, 0, 0)
	return g


## A nest block where the grid is still free, shaded like the rest of the plating.
static func _nest_put(g: VoxelGrid, q: Vector3i, id: int, paint := 0) -> void:
	if g.inside(q.x, q.y, q.z) and g.get_at(q.x, q.y, q.z) == 0:
		g.set_at(q.x, q.y, q.z, id, 105 + (q.x * 7 + q.y * 3 + q.z * 5) % 40, 0, paint)


## A straight beam `wide` cells thick from `a` to `b`, which differ along one axis.
static func _beam(g: VoxelGrid, a: Vector3i, b: Vector3i, id: int, paint := 0, wide := 1) -> void:
	var step := (b - a).sign()
	var across: Array[Vector3i] = []
	for axis: Vector3i in [Vector3i.RIGHT, Vector3i.UP, Vector3i.BACK]:
		if step != axis and step != -axis:
			across.append(axis)
	var q := a
	while true:
		for i in wide:
			for j in wide:
				_nest_put(g, q + across[0] * i + across[1] * j, id, paint)
		if q == b:
			return
		q += step


## A beam from `from` back along `-d` until it meets the nest.
static func _tie(g: VoxelGrid, from: Vector3i, d: Vector3i, id: int, paint := 0, wide := 1) -> void:
	var q := from
	for i in 60:
		if not g.inside(q.x - d.x, q.y - d.y, q.z - d.z) or g.get_at(q.x - d.x, q.y - d.y, q.z - d.z) != 0:
			return
		q -= d
		_beam(g, q, q, id, paint, wide)


## The mast a gun nest's battery stands out on.
static func _gun_mast(g: VoxelGrid, a: Vector3i, b: Vector3i, side: Vector3i) -> void:
	for i in range(-1, 2):
		for j in range(-1, 2):
			_beam(g, a + side * i + Vector3i.UP * j, b + side * i + Vector3i.UP * j, Blocks.ARMOR)


## A gun nest's decks over and under the shell: a mast with a round plate, for the guns the batteries do not carry.
static func _gun_decks(g: VoxelGrid, c: Vector3i, shell_r: int, size: int) -> void:
	var reach := shell_r + 10
	var r := 5 if size == 0 else 7
	for up: int in [1, -1]:
		var end := c + Vector3i(0, up * reach, 0)
		var out := Vector3i(0, up, 0)
		for x in range(-1, 2):
			for z in range(-1, 2):
				var foot := c + out * (shell_r - 6) + Vector3i(x, 0, z)
				_beam(g, foot, end + Vector3i(x, 0, z), Blocks.ARMOR)
				_tie(g, foot, out, Blocks.ARMOR)   # the shell may have no rock here
				if x != 0 and z != 0:   # red lamps up the mast, so the spike shows from far off
					for lamp in range(shell_r + 2, reach, 3):
						var q := c + out * lamp + Vector3i(x, 0, z)
						g.set_at(q.x, q.y, q.z, Blocks.LIGHT, 128, 0, 4)
		for x in range(-r, r + 1):
			for z in range(-r, r + 1):
				if x * x + z * z <= r * r + 1:
					_nest_put(g, end + Vector3i(x, up, z), Blocks.ACCENT if x * x + z * z > (r - 1) * (r - 1) else Blocks.ARMOR)
					_nest_put(g, end + Vector3i(x, 0, z), Blocks.ARMOR)


## The stacks of containers in frames that make a depot: hollow boxes of loot colours on three (small) or four (large)
## sides, held by girders tied back into the shell.
static func _depot_racks(g: VoxelGrid, c: Vector3i, shell_r: int, size: int, seed_value: int) -> void:
	var cols := 2 if size == 0 else 3
	var rows := 2
	var box := Vector3i(7, 6, 11)   # wide, high, long
	var width := cols * (box.x + 1)
	var height := rows * (box.y + 1)
	var skip := Galaxy.mix(seed_value, 0xc07) & 3
	for face in 4:
		if size == 0 and face == skip:
			continue
		var d := _FACE_DIR[face]
		var side := Vector3i(d.z, 0, -d.x)
		var base := c + d * (shell_r + 1) - side * (width / 2) + Vector3i.DOWN * (height / 2)
		for col in cols:
			for row in rows:
				var pick := Galaxy.mix(seed_value, face * 16 + col * 4 + row)
				var paint := CONTAINER_PAINTS[absi(pick) % CONTAINER_PAINTS.size()]
				var origin := base + side * (col * (box.x + 1) + 1) + Vector3i.UP * (row * (box.y + 1) + 1) + d
				for a in box.x:
					for b in box.y:
						for k in box.z:
							if a == 0 or a == box.x - 1 or b == 0 or b == box.y - 1 or k == 0 or k == box.z - 1:
								var q := origin + side * a + Vector3i.UP * b + d * k
								g.set_at(q.x, q.y, q.z, Blocks.HULL, 118 + (k % 3) * 10, 0, paint)
				# Lamps in the container's own colour along its top and across its outer end: they still show it where
				# the sun does not reach the paint.
				for k in range(1, box.z):
					var lid := origin + side * (box.x / 2) + Vector3i.UP * (box.y - 1) + d * k
					g.set_at(lid.x, lid.y, lid.z, Blocks.LIGHT, 128, 0, paint)
				for a in range(1, box.x - 1):
					var end := origin + side * a + Vector3i.UP * (box.y - 2) + d * (box.z - 1)
					g.set_at(end.x, end.y, end.z, Blocks.LIGHT, 128, 0, paint)
		var far := d * (box.z + 1)
		for col in cols:   # the runners the containers stand on
			for row in rows:
				for a: int in [1, box.x - 2]:
					var foot := base + side * (col * (box.x + 1) + 1 + a) + Vector3i.UP * (row * (box.y + 1))
					_beam(g, foot, foot + far, Blocks.ARMOR)
		for ix: int in [0, width]:
			for iy: int in [0, height]:
				var corner := base + side * ix + Vector3i.UP * iy
				_beam(g, corner, corner + far, Blocks.ARMOR)
				_tie(g, corner, d, Blocks.ARMOR)
		for end: Vector3i in [Vector3i.ZERO, far]:
			for iy in rows + 1:
				var left := base + end + Vector3i.UP * (iy * (box.y + 1))
				_beam(g, left, left + side * width, Blocks.ARMOR)
			for ix in cols + 1:
				var foot := base + end + side * (ix * (box.x + 1))
				_beam(g, foot, foot + Vector3i.UP * height, Blocks.ARMOR)
		_nest_put(g, base + far + d, Blocks.LIGHT)
		_nest_put(g, base + side * width + Vector3i.UP * height + far + d, Blocks.LIGHT)


## The cell of a gantry `k` out of the middle `c` along `d`, `lat` to the side and `up`.
static func _yard_cell(c: Vector3i, d: Vector3i, k: int, lat: int, up: int) -> Vector3i:
	return c + d * k + Vector3i(d.z, 0, -d.x) * lat + Vector3i.UP * up


## The gantry of a breakers' yard along `d`: four yellow rails, frames every few cells, and a crane holding the hull.
static func _gantry(g: VoxelGrid, c: Vector3i, shell_r: int, size: int, d: Vector3i) -> void:
	var w := YARD_HALF_W
	var h := YARD_HALF_H
	var inner := shell_r - 2
	var outer := shell_r + YARD_REACH[size]
	for lat: int in [-w - 1, w]:
		for up: int in [-h - 1, h]:
			_beam(g, _yard_cell(c, d, inner, lat, up), _yard_cell(c, d, outer, lat, up), Blocks.HULL, YARD_PAINT, 2)
	for lat: int in [-w - 1, w]:   # yellow work lamps along the rails: the cage shows on the night side too
		for up: int in [-h - 1, h]:
			for lamp in range(shell_r + 2, outer, 3):
				var q := _yard_cell(c, d, lamp, lat, up)
				g.set_at(q.x, q.y, q.z, Blocks.LIGHT, 128, 0, YARD_PAINT)
	# The backbone: a girder out of the core to a frame the four rails start at.
	_beam(g, _yard_cell(c, d, 1, 0, 0), _yard_cell(c, d, inner, 0, 0), Blocks.ARMOR, 0, 2)
	for lat: int in [-w - 1, w]:
		_beam(g, _yard_cell(c, d, inner, lat, -h - 1), _yard_cell(c, d, inner, lat, h), Blocks.ARMOR, 0, 2)
	for up: int in [-h - 1, 0, h]:
		_beam(g, _yard_cell(c, d, inner, -w - 1, up), _yard_cell(c, d, inner, w, up), Blocks.ARMOR, 0, 2)
	var frames: Array[int] = []
	var k := shell_r + 4
	while k < outer - 4:
		frames.append(k)
		k += 9
	frames.append(outer)
	for f in frames:
		for lat: int in [-w - 1, w]:
			_beam(g, _yard_cell(c, d, f, lat, -h - 1), _yard_cell(c, d, f, lat, h), Blocks.HULL, YARD_PAINT)
		_beam(g, _yard_cell(c, d, f, -w - 1, h), _yard_cell(c, d, f, w, h), Blocks.HULL, YARD_PAINT, 2)
		for lat: int in [-w - 1, w]:
			_nest_put(g, _yard_cell(c, d, f, lat, h + 2), Blocks.LIGHT)
	_beam(g, _yard_cell(c, d, outer, -w - 1, -h - 1), _yard_cell(c, d, outer, w, -h - 1), Blocks.HULL, YARD_PAINT, 2)
	# The crane: a rail along the top and a cable down to the hull's back.
	var hook := frames[mini(1, frames.size() - 1)]
	_beam(g, _yard_cell(c, d, inner, 0, h + 3), _yard_cell(c, d, outer, 0, h + 3), Blocks.HULL, YARD_PAINT, 2)
	for f in frames:
		_beam(g, _yard_cell(c, d, f, 0, h + 1), _yard_cell(c, d, f, 0, h + 3), Blocks.HULL, YARD_PAINT)
	_beam(g, _yard_cell(c, d, inner, 0, h), _yard_cell(c, d, inner, 0, h + 3), Blocks.ARMOR, 0, 2)
	_beam(g, _yard_cell(c, d, hook, 0, 5), _yard_cell(c, d, hook, 0, h), Blocks.ARMOR)


## Silhouette of the pirate nest: a tilted armour ring with red lights, spokes to the shell and a crown of
## spikes, so it no longer reads as a grey ball. Spokes and spikes are only built where they reach solid shell,
## so the nest stays one connected piece. Only empty cells are used.
static func _nest_dress(g: VoxelGrid, c: Vector3i, shell_r: int, ringed := true, keep_free := Vector3.ZERO,
		spike := 1.0) -> void:
	var put := func(q: Vector3i, id: int) -> void:
		if not g.inside(q.x, q.y, q.z) or g.get_at(q.x, q.y, q.z) != 0:
			return
		g.set_at(q.x, q.y, q.z, id, 105 + (q.x * 7 + q.y * 3 + q.z * 5) % 40, 0, 0)
	# 6-connected line between two cells: one axis at a time
	var link := func(a: Vector3i, b: Vector3i, id: int) -> void:
		var cur := a
		while cur != b:
			if cur.x != b.x:
				cur.x += signi(b.x - cur.x)
			elif cur.y != b.y:
				cur.y += signi(b.y - cur.y)
			else:
				cur.z += signi(b.z - cur.z)
			put.call(cur, id)
	var ring_r := float(shell_r) + 5.0
	var tilt := deg_to_rad(22.0)
	var u := Vector3(cos(tilt), sin(tilt), 0.0)
	var w := Vector3(0, 0, 1)
	var steps := int(TAU * ring_r * 1.6)
	var ring_prev := Vector3i.MAX
	for i in (steps if ringed else 0):
		var t := TAU * float(i) / float(steps)
		var radial := u * cos(t) + w * sin(t)
		var pt := Vector3(c) + radial * ring_r
		var id := Blocks.ARMOR
		if i % 22 == 0:
			id = Blocks.LIGHT
		elif i % 11 < 2:
			id = Blocks.ACCENT
		var cell := Vector3i(pt.round())
		put.call(cell, id)
		put.call(cell + Vector3i.UP, id)
		if ring_prev != Vector3i.MAX:
			link.call(ring_prev, cell, Blocks.ARMOR)
			link.call(ring_prev + Vector3i.UP, cell + Vector3i.UP, Blocks.ARMOR)
		ring_prev = cell
	for k in (12 if ringed else 0):
		var t := TAU * (float(k) + 0.5) / 12.0
		var dir := u * cos(t) + w * sin(t)
		var path: Array[Vector3i] = []
		var r := ring_r
		var hit := false
		while r > float(shell_r) - 8.0:
			var q := Vector3i((Vector3(c) + dir * r).round())
			if g.get_at(q.x, q.y, q.z) != 0 and r < ring_r - 1.5:
				hit = true
				break
			path.append(q)
			r -= 0.7
		if hit:
			var prev := path[0]
			for q in path:
				put.call(q, Blocks.ARMOR)
				link.call(prev, q, Blocks.ARMOR)
				prev = q
	var n_sp := 16
	for k in n_sp:
		var yy := 1.0 - 2.0 * (float(k) + 0.5) / float(n_sp)
		var rr := sqrt(maxf(1.0 - yy * yy, 0.0))
		var ph := float(k) * 2.399963
		var dir := Vector3(cos(ph) * rr, yy, sin(ph) * rr)
		var len := (9.0 + float(k % 4) * 2.0) * spike
		if keep_free != Vector3.ZERO and dir.dot(keep_free) > 0.35:
			continue
		var r0 := float(shell_r) + 2.0
		var rooted := false
		while r0 > float(shell_r) - 7.0:
			var q0 := Vector3i((Vector3(c) + dir * r0).round())
			if g.get_at(q0.x, q0.y, q0.z) != 0:
				rooted = true
				break
			r0 -= 0.7
		if not rooted:
			continue
		var r := r0
		var sprev := Vector3i((Vector3(c) + dir * r0).round())
		while r < float(shell_r) + len:
			var pt := Vector3(c) + dir * r
			var base := Vector3i(roundi(pt.x), roundi(pt.y), roundi(pt.z))
			link.call(sprev, base, Blocks.ARMOR)
			sprev = base
			var tip := r > float(shell_r) + len - 1.5
			put.call(base, Blocks.LIGHT if tip else Blocks.ARMOR)
			if (r - float(shell_r)) < len * 0.5:
				for d: Vector3i in [Vector3i.RIGHT, Vector3i.UP, Vector3i.BACK]:
					put.call(base + d, Blocks.ARMOR)
			r += 0.7


## Outermost occupied cell of `g` along the line from `start` in direction `dir`.
static func _rim_grid(g: VoxelGrid, start: Vector3i, dir: Vector3i) -> Vector3i:
	var c := start
	var last := start
	while g.inside(c.x, c.y, c.z):
		if g.cells[g.index(c.x, c.y, c.z)] != 0:
			last = c
		c += dir
	return last


## All 6-connected sets among the padded indices `cells`, biggest first is not guaranteed.
static func _components(g: VoxelGrid, cells: PackedInt32Array) -> Array[PackedInt32Array]:
	var member := {}
	for i in cells:
		member[i] = 0
	var out: Array[PackedInt32Array] = []
	for start in cells:
		if member[start] != 0:
			continue
		var comp := PackedInt32Array([start])
		member[start] = 1
		var head := 0
		while head < comp.size():
			var cur := comp[head]
			head += 1
			for d in g.nb:
				var nx := cur + d
				if member.get(nx, 1) == 0:
					member[nx] = 1
					comp.append(nx)
		out.append(comp)
	return out


## The biggest 6-connected set among the padded indices `cells` (cells of `g` need not be written yet).
static func _largest_component(g: VoxelGrid, cells: PackedInt32Array) -> PackedInt32Array:
	var member := {}
	for i in cells:
		member[i] = 0
	var best := PackedInt32Array()
	for start in cells:
		if member[start] != 0:
			continue
		var comp := PackedInt32Array([start])
		member[start] = 1
		var head := 0
		while head < comp.size():
			var cur := comp[head]
			head += 1
			for d in g.nb:
				var nx := cur + d
				if member.get(nx, 1) == 0:
					member[nx] = 1
					comp.append(nx)
		if comp.size() > best.size():
			best = comp
	return best


## Wreck helper: keeps only the largest 6-connected piece of the grid.
static func _keep_largest(g: VoxelGrid) -> void:
	var all := PackedInt32Array()
	for i in g.cells.size():
		if g.cells[i] != 0:
			all.append(i)
	var keep := _largest_component(g, all)
	var kept := {}
	for i in keep:
		kept[i] = true
	for i in all:
		if not kept.has(i):
			g.set_index(i, 0)


## Removes module anchors and fillers whose footprint was cut by the blobs (no half modules).
static func _clear_broken_modules(g: VoxelGrid) -> void:
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				var id := g.get_at(x, y, z)
				if id == 0 or not Modules.is_anchor(id) or Modules.FAMILY.values().has(id):
					continue
				var a := Vector3i(x, y, z)
				var offs := Modules.footprint(id, g.rot[g.index(x, y, z)])
				var fids := Modules.footprint_ids(id)
				var whole := true
				for k in offs.size():
					var p := a + offs[k]
					if g.get_at(p.x, p.y, p.z) != fids[k]:
						whole = false
						break
				if whole:
					continue
				for k in offs.size():
					var p := a + offs[k]
					if Modules.is_filler(g.get_at(p.x, p.y, p.z)):
						g.set_at(p.x, p.y, p.z, 0)
				g.set_at(x, y, z, 0)
	_keep_largest(g)


## A 3x3 beam along the radial direction at `angle` from radius `r0` to `r1` with a light at its tip.
static func _pylon(g: VoxelGrid, c: float, angle: float, r0: float, r1: float, depth: int, dark: bool) -> void:
	var dir := Vector2(cos(angle), sin(angle))
	var nrm := Vector2(-dir.y, dir.x)
	var zc := depth / 2
	var t := r0
	while t <= r1:
		for lat: float in [-1.0, 0.0, 1.0]:
			var p := dir * t + nrm * (lat as float)
			var px := int(floorf(c + p.x))
			var py := int(floorf(c + p.y))
			for z in range(zc - 1, zc + 2):
				if g.get_at(px, py, z) == 0:
					g.set_at(px, py, z, Blocks.ARMOR, _shade(px, py, z, dark), 0, 2)
		t += 0.7
	# crossbar and tip light
	var tip := dir * r1
	for lat in range(-3, 4):
		var p := tip - dir * 3.0 + nrm * float(lat)
		var px := int(floorf(c + p.x))
		var py := int(floorf(c + p.y))
		if g.get_at(px, py, zc) == 0:
			g.set_at(px, py, zc, Blocks.PLATE, _shade(px, py, zc, dark), 0, 2)
	var tp := dir * (r1 + 1.0)
	var tx := int(floorf(c + tp.x))
	var ty := int(floorf(c + tp.y))
	if not dark:
		g.set_at(tx, ty, zc, Blocks.LIGHT, 128, 0, 6)
