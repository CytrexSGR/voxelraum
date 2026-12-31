class_name Loadouts
extends RefCounted
## Arms NPC ship grids from data/combat/loadouts.json (docs/plan-combat-2.md, decision 6, package K8).
## `arm` runs after `ShipFitter.fit` and is deterministic: the fitter's LASER_M slots get the class's `guns`,
## its TURRET slots the `turrets` (an L entry only where a 5x1x5 socket and its clearance fit around the M
## socket, else the M counterpart of the same family), CARGO modules become shield generators, PD_S sits on free
## top/bottom surface cells (mirrored), pirates get heavy armour on the front third. Faction `bias` swaps
## entries. Pure grid work (no nodes), safe on a worker once `warm_up` ran on the main thread.

const PATH := "res://data/combat/loadouts.json"
## Tests point this at another file; the next call reloads when it changed.
static var path_override := ""

## L entry that does not fit stays as the M weapon of its family.
const L_FALLBACK := {"laser_l": "laser_m", "rail_l": "cannon_m", "torpedo_l": "missile_m"}
## The blocks that mark a grid as armed already (`arm` leaves such a grid alone).
const ARMED_MARKERS: Array[int] = [Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.PD_S, Blocks.CANNON_M, Blocks.MISSILE_M,
	Blocks.FLAK_M, Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L, Blocks.SHIELD_M, Blocks.SHIELD_L]

static var _cfg: Dictionary = {}
static var _loaded_path := "<unloaded>"


static func _load() -> Dictionary:
	var p := path_override if path_override != "" else PATH
	if _loaded_path == p:
		return _cfg
	_loaded_path = p
	_cfg = {}
	var f := FileAccess.open(p, FileAccess.READ)
	if f != null:
		var parsed: Variant = JSON.parse_string(f.get_as_text())
		if parsed is Dictionary:
			_cfg = parsed as Dictionary
	return _cfg


## Touches everything `arm` reads lazily (JSON, weapon registry, footprints of the new anchors) so a worker
## thread only reads. Call on the main thread (`Fleet.warm_up` does).
static func warm_up() -> void:
	_load()
	Weapons.all()
	Weapons.shields()
	var ids: Array[int] = []
	ids.append_array(ARMED_MARKERS)
	ids.append_array([Blocks.LASER_M, Blocks.TURRET, Blocks.CARGO_M, Blocks.CARGO_L])
	for id in ids:
		for rot in Modules.ORIENT_COUNT:
			Modules.footprint(id, rot)
			Modules.clearance(id, rot)
		Modules.footprint_ids(id)


## The class row of `class_id` ({} when the class has none).
static func class_row(class_id: String) -> Dictionary:
	var classes: Variant = _load().get("classes", {})
	if classes is Dictionary:
		var row: Variant = (classes as Dictionary).get(class_id, {})
		if row is Dictionary:
			return row as Dictionary
	return {}


## A number of the class row (`firepower`: damage factor of the class's guns and turrets, `toughness`: hull robustness,
## see VoxelBody.toughness); `fallback` when the row or the key is missing.
static func class_num(class_id: String, key: String, fallback := 1.0) -> float:
	var v: Variant = class_row(class_id).get(key, fallback)
	if v is float or v is int:
		@warning_ignore("unsafe_call_argument")
		return float(v)
	return fallback


## The faction's bias row ({} when none).
static func bias_row(faction_id: String) -> Dictionary:
	var bias: Variant = _load().get("bias", {})
	if bias is Dictionary:
		var row: Variant = (bias as Dictionary).get(faction_id, {})
		if row is Dictionary:
			return row as Dictionary
	return {}


## After `ShipFitter.fit`, deterministic. Returns {"grid", "report"}; the input grid is not modified. `report`
## lists what did not fit or was skipped (empty when the whole row was applied).
static func arm(g: VoxelGrid, cls: ShipClassDef, faction_id: String, seed_value: int) -> Dictionary:
	var report: Array[String] = []
	var out := g.grown(Vector3i.ZERO, Vector3i(g.sx, g.sy, g.sz))
	if cls == null:
		return {"grid": out, "report": report}
	for id in ARMED_MARKERS:
		if out.count_of(id) > 0:
			report.append("already armed")
			return {"grid": out, "report": report}
	var row := class_row(cls.id)
	if row.is_empty():
		return {"grid": out, "report": report}
	var bias := bias_row(faction_id)
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value * 7919 + 17
	var guns := _entries(row, "guns", bias)
	var turrets := _entries(row, "turrets", bias)
	add_pod(cls.id, bias, guns, turrets)
	var shields := _count(row, "shields", bias)
	var shields_l := _count(row, "shields_l", bias)
	var pd := _count(row, "pd", bias)
	_arm_guns(out, guns, report)
	_arm_turrets(out, turrets, report)
	if row.get("keep_cargo", false) as bool:
		_add_shields(out, shields, shields_l, report)   # a ship made to carry keeps its holds
	else:
		_arm_shields(out, shields, shields_l, report)
	# Every armed hull carries something.
	if Modules.units(out, Blocks.CARGO) < (Modules.POWER[Blocks.CARGO_M] as int) and _add_inside(out, Blocks.CARGO_M, 1) < 1:
		report.append("cargo: no interior room for a module")
	_arm_pd(out, pd, rng, report)
	if bias.get("armor", "") == "heavy":
		_heavy_armor(out)
	return {"grid": out, "report": report}


## Spawns an armed ship for tests and the integration run: the class blueprint of the faction (the fitter and
## `arm` ran inside `Fleet.blueprint`), then `Fleet.spawn`. Seed 1, the reference ships of decision 7.
static func debug_spawn(parent: Node, class_id: String, faction_id: String, at: Transform3D, team: int) -> Ship:
	var bp := Fleet.blueprint(class_id, faction_id, 1)
	return Fleet.spawn(parent, bp, team, faction_id, at)


# --- what an armed body has (shared by PirateAI and NpcPilot) ---------------------------------

## True when `b` still has a G1 gun: laser blocks (single cell or gimbal socket) or cannons.
static func has_guns(b: VoxelBody) -> bool:
	if b == null or b.grid == null:
		return false
	var g := b.grid
	return g.count_of(Blocks.LASER_M) > 0 or g.count_of(Blocks.LASER) > 0 or g.count_of(Blocks.CANNON_S) > 0


## True when `b` still has an auto turret of any size (TURRET, M and L weapons).
static func has_turrets(b: VoxelBody) -> bool:
	return _count_any(b, TURRET_IDS) > 0


## Weapons that can hurt a ship (a flak-only hull cannot): guns, turrets other than FLAK_M, small launchers.
static func can_hit_ships(b: VoxelBody) -> bool:
	if has_guns(b):
		return true
	return _count_any(b, SHIP_TURRET_IDS) > 0 or (b != null and b.grid != null and b.grid.count_of(Blocks.MISSILE_S) > 0)


## Anything that can hurt a ship: a G1 gun, a turret or a launcher.
static func is_armed(b: VoxelBody) -> bool:
	if has_guns(b) or has_turrets(b):
		return true
	return b != null and b.grid != null and b.grid.count_of(Blocks.MISSILE_S) > 0


## Cheap presence test (`PackedByteArray.count` per id, no anchor list): the AIs ask twice a second.
static func _count_any(b: VoxelBody, ids: Array[int]) -> int:
	if b == null or b.grid == null:
		return 0
	var n := 0
	for id in ids:
		n += b.grid.count_of(id)
	return n


const TURRET_IDS: Array[int] = [Blocks.TURRET, Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M, Blocks.LASER_L,
	Blocks.RAIL_L, Blocks.TORPEDO_L]
const SHIP_TURRET_IDS: Array[int] = [Blocks.TURRET, Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.LASER_L,
	Blocks.RAIL_L, Blocks.TORPEDO_L]


## True when `b` has laser blocks: beams hit where the aim point is, so the AI aims at the target itself and
## does not lead for the cannons on the same hull.
static func has_lasers(b: VoxelBody) -> bool:
	return b != null and b.grid != null and (b.grid.count_of(Blocks.LASER_M) > 0 or b.grid.count_of(Blocks.LASER) > 0)


## Muzzle speed (m/s, relative to the shooter) of the dominant G1 projectile weapon of `b`; 0 when its guns
## are beams (aim at the target itself) or it has none. Lasers win over cannons: the shared aim point drives the
## beams, which cut at its depth, so a hull with both aims at the target and the cannons fire along the nose.
static func g1_speed(b: VoxelBody) -> float:
	if b == null or b.grid == null or b.grid.count_of(Blocks.CANNON_S) == 0 or has_lasers(b):
		return 0.0
	var d := Weapons.for_block(Blocks.CANNON_S)
	return Weapons.stat(d, "speed", b.faction) if d != null else 0.0


# --- row reading ------------------------------------------------------------------------

static func _entries(row: Dictionary, key: String, bias: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var v: Variant = row.get(key, [])
	if v is Array:
		for e: Variant in (v as Array):
			var id := str(e)
			var b: Variant = bias.get(id, id)
			out.append(b as String if b is String else id)
	return out


## Faction bias `pod`: classes that carry a missile pod (a MISSILE_M turret, the same launcher the frigate row has) when
## neither their guns nor their turrets hold a missile launcher; the pod takes the place of the last turret.
static func add_pod(class_id: String, bias: Dictionary, guns: Array[String], turrets: Array[String]) -> void:
	var cls_list: Variant = bias.get("pod", [])
	if turrets.is_empty() or not (cls_list is Array) or not (cls_list as Array).has(class_id):
		return
	for id in guns + turrets:
		if id.begins_with("missile"):
			return
	turrets[turrets.size() - 1] = "missile_m"


static func _count(row: Dictionary, key: String, bias: Dictionary) -> int:
	var v: Variant = bias.get(key, row.get(key, 0))
	if v is float or v is int:
		@warning_ignore("unsafe_call_argument")
		return int(v)
	return 0


static func _block_of(def_id: String) -> int:
	var d := Weapons.get_def(def_id)
	return Blocks.id_by_name(d.block_name) if d != null else 0


## Padded indices of every anchor whose id is in `ids`, ascending.
static func _slots(g: VoxelGrid, ids: Array[int]) -> PackedInt32Array:
	var out := PackedInt32Array()
	for id in ids:
		var i := g.cells.find(id, 0)
		while i >= 0:
			out.append(i)
			i = g.cells.find(id, i + 1)
	out.sort()
	return out


# --- guns, turrets ----------------------------------------------------------------------

static func _arm_guns(g: VoxelGrid, guns: Array[String], report: Array[String]) -> void:
	if guns.is_empty():
		return
	var slots := _slots(g, [Blocks.LASER_M])
	var used := 0
	for k in mini(slots.size(), guns.size()):
		var bid := _block_of(guns[k])
		if bid == 0:
			report.append("guns: unknown weapon %s" % guns[k])
			continue
		if Modules.swap_anchor(g, g.coords(slots[k]), bid):
			used += 1
		else:
			report.append("guns: %s does not fit slot %d" % [guns[k], k])
	if slots.size() < guns.size():
		report.append("guns: %d of %d (no slot)" % [slots.size(), guns.size()])
	if used == 0 and slots.size() > 0:
		report.append("guns: none applied")


static func _arm_turrets(g: VoxelGrid, turrets: Array[String], report: Array[String]) -> void:
	if turrets.is_empty():
		return
	var slots := _slots(g, [Blocks.TURRET])
	var taken: Array[bool] = []
	taken.resize(slots.size())
	taken.fill(false)
	var rest: Array[String] = []
	# L entries first: each takes the first free socket that has the room for it.
	for def_id in turrets:
		var d := Weapons.get_def(def_id)
		if d == null:
			report.append("turrets: unknown weapon %s" % def_id)
			continue
		if d.size != "L":
			rest.append(def_id)
			continue
		var placed := false
		for k in slots.size():
			if not taken[k] and _stamp_large(g, g.coords(slots[k]), Blocks.id_by_name(d.block_name)):
				taken[k] = true
				placed = true
				break
		if not placed:
			var fb := L_FALLBACK.get(def_id, "laser_m") as String
			report.append("turrets: %s stays M (%s), no room" % [def_id, fb])
			rest.append(fb)
	# The M entries (and fallbacks) fill the remaining sockets in index order.
	var n := 0
	for k in slots.size():
		if taken[k]:
			continue
		if n >= rest.size():
			break
		var bid := _block_of(rest[n])
		n += 1
		if bid != Blocks.TURRET and not Modules.swap_anchor(g, g.coords(slots[k]), bid):
			report.append("turrets: %s does not fit slot %d" % [rest[n - 1], k])
	if n < rest.size() or slots.size() < turrets.size():
		report.append("turrets: %d of %d (no slot)" % [slots.size(), turrets.size()])


## Replaces the M socket at `anchor` by the L weapon `l_id` (5x1x5 HEAVY_BASE) when its footprint holds only
## plain hull or air (or the M socket itself), most of it rests on solid cells and its 5x4x5 clearance is empty.
## False and nothing written otherwise.
static func _stamp_large(g: VoxelGrid, anchor: Vector3i, l_id: int) -> bool:
	var ai := g.index(anchor.x, anchor.y, anchor.z)
	var rot := g.rot[ai]
	var paint := g.paint[ai]
	var own := {}
	for c in Modules.module_cells(g, anchor):
		own[c] = true
	var offs := Modules.footprint(l_id, rot)
	var down := Modules.rotate(rot, Vector3i.DOWN)
	var supported := 0
	for o in offs:
		var c := anchor + o
		if not g.inside(c.x, c.y, c.z):
			return false
		var id := g.get_at(c.x, c.y, c.z)
		if id != 0 and not own.has(c) and not ShipFitter.PLAIN.has(id):
			return false
		var b := c + down
		if g.inside(b.x, b.y, b.z) and g.get_at(b.x, b.y, b.z) != 0 and not own.has(b):
			supported += 1
	if supported * 3 < offs.size() * 2:
		return false
	for o in Modules.clearance(l_id, rot):
		var c := anchor + o
		if g.inside(c.x, c.y, c.z) and g.get_at(c.x, c.y, c.z) != 0:
			return false
	for o in offs:
		var c := anchor + o
		g.set_at(c.x, c.y, c.z, 0)
	return Modules.stamp(g, anchor, l_id, rot, paint)


# --- shields ----------------------------------------------------------------------------

## CARGO modules become generators of the same footprint: `n` from CARGO_M first, then CARGO_L; `n_l` from CARGO_L.
static func _arm_shields(g: VoxelGrid, n: int, n_l: int, report: Array[String]) -> void:
	if n <= 0 and n_l <= 0:
		return
	var m_slots := _slots(g, [Blocks.CARGO_M])
	var l_slots := _slots(g, [Blocks.CARGO_L])
	var done := 0
	var done_l := 0
	for i in l_slots:
		if done_l >= n_l:
			break
		if Modules.swap_anchor(g, g.coords(i), Blocks.SHIELD_L):
			done_l += 1
	var rest_l: Array[int] = []
	for i in l_slots:
		if g.cells[i] == Blocks.CARGO_L:
			rest_l.append(i)
	for i in m_slots:
		if done >= n:
			break
		if Modules.swap_anchor(g, g.coords(i), Blocks.SHIELD_M):
			done += 1
	for i in rest_l:
		if done >= n:
			break
		if Modules.swap_anchor(g, g.coords(i), Blocks.SHIELD_L):
			done += 1
	if done < n:
		report.append("shields: %d of %d (no cargo module)" % [done, n])
	if done_l < n_l:
		report.append("shields_l: %d of %d (no large cargo module)" % [done_l, n_l])


## `n` SHIELD_M and `n_l` SHIELD_L in the hollow of the hull, next to the cargo modules.
static func _add_shields(g: VoxelGrid, n: int, n_l: int, report: Array[String]) -> void:
	var done_l := _add_inside(g, Blocks.SHIELD_L, n_l)
	if done_l < n_l:
		report.append("shields_l: %d of %d (no interior room)" % [done_l, n_l])
	var done := _add_inside(g, Blocks.SHIELD_M, n)
	if done < n:
		report.append("shields: %d of %d (no interior room)" % [done, n])


## Stamps up to `n` modules `id` on free interior floor; returns how many fitted.
static func _add_inside(g: VoxelGrid, id: int, n: int) -> int:
	for k in n:
		var spot := ShipFitter._find_interior_spot(g, ShipFitter._interior(g), id, false)
		if spot.x < 0 or not ShipFitter._put_module(g, spot, id, 0):
			return k
	return n


# --- point defence ----------------------------------------------------------------------

## `n` PD_S on flat 3x3 patches of plain hull on the top and bottom surface, 2 cells of clearance, spaced >= 3
## cells; pairs mirrored over the centre plane, alternating top and bottom, an odd one on the centre line (top).
static func _arm_pd(g: VoxelGrid, n: int, rng: RandomNumberGenerator, report: Array[String]) -> void:
	if n <= 0:
		return
	var maps := [_height_map(g, true), _height_map(g, false)]
	var placed: Array[Vector3i] = []   # (x, face, z)
	var have := 0
	var pairs := n / 2
	var order: Array[int] = []
	for k in pairs:
		order.append(k)
	if n % 2 == 1:
		order.append(-1)
	var first_face := rng.randi() % 2
	var cx := float(g.sx - 1) * 0.5
	var half_w := float(g.sx) * 0.5
	var z_lo := float(g.sz) * 0.15
	var z_hi := float(g.sz) * 0.85
	for k in order:
		var single := k < 0
		var target := (z_lo + z_hi) * 0.5 if single else z_lo + (z_hi - z_lo) * (float(k) + 0.5) / float(pairs)
		var done := false
		for attempt in 2:
			var face := 0 if single else (first_face + k + attempt) % 2
			if single and attempt == 1:
				face = 1
			var best := Vector3i(-1, -1, -1)
			var best_key := INF
			var cell_map: PackedInt32Array = maps[face]
			for z in range(1, g.sz - 1):
				var dz := absf(float(z) - target)
				if dz >= best_key:
					continue
				for x in range(1, g.sx - 1):
					var d := absf(float(x) - cx)
					if single and d > 0.6:
						continue
					if not single and (d < 1.5 or x > g.sx / 2):
						continue
					var y := cell_map[z * g.sx + x]
					var key := dz + (0.0 if single else absf(d - half_w * 0.35) * 0.3)
					if key >= best_key or not _pd_fits(g, x, y, z, face == 0) or _near(placed, x, face, z):
						continue
					if not single:
						var mx := g.sx - 1 - x
						var my := cell_map[z * g.sx + mx]
						if mx - x < 3 or not _pd_fits(g, mx, my, z, face == 0) or _near(placed, mx, face, z):
							continue
					best = Vector3i(x, y, z)
					best_key = key
			if best.x < 0:
				continue
			var rot := Modules.from_face(Vector3i.UP if face == 0 else Vector3i.DOWN, 0)
			if not _put_pd(g, best, rot):
				continue
			placed.append(Vector3i(best.x, face, best.z))
			have += 1
			if not single:
				var mx2 := g.sx - 1 - best.x
				var my2 := cell_map[best.z * g.sx + mx2]
				if _put_pd(g, Vector3i(mx2, my2, best.z), Modules.mirror_x(rot)):
					placed.append(Vector3i(mx2, face, best.z))
					have += 1
			done = true
			break
		if not done:
			continue
	if have < n:
		report.append("pd: %d of %d" % [have, n])


static func _near(placed: Array[Vector3i], x: int, face: int, z: int) -> bool:
	for p in placed:
		if p.y == face and absi(p.x - x) < 3 and absi(p.z - z) < 3:
			return true
	return false


## True when (x, y, z) is the plain top (bottom) surface cell of a flat 3x3 patch whose 2 clearance cells are empty.
static func _pd_fits(g: VoxelGrid, x: int, y: int, z: int, up: bool) -> bool:
	if y < 0 or x < 1 or z < 1 or x > g.sx - 2 or z > g.sz - 2:
		return false
	if not ShipFitter.PLAIN.has(g.get_at(x, y, z)):
		return false
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			var id := g.get_at(x + dx, y, z + dz)
			if not ShipFitter.PLAIN.has(id):
				return false
	var step := 1 if up else -1
	for k in range(1, 3):
		var cy := y + step * k
		if g.inside(x, cy, z) and g.get_at(x, cy, z) != 0:
			return false
	return true


## Top-most (up) or bottom-most solid y per (x, z), flat z * sx + x, -1 where the column is empty.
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


static func _put_pd(g: VoxelGrid, at: Vector3i, rot: int) -> bool:
	if not _pd_fits(g, at.x, at.y, at.z, Modules.rotate(rot, Vector3i.UP) == Vector3i.UP):
		return false
	g.set_at(at.x, at.y, at.z, 0)
	return Modules.stamp(g, at, Blocks.PD_S, rot)


# --- armour -----------------------------------------------------------------------------

## Pirates: exposed HULL and S_HULL cells of the front third (low z, the nose) become ARMOR, keeping rotation,
## shade, paint and their share of hit points.
static func _heavy_armor(g: VoxelGrid) -> void:
	var z_min := g.sz
	var z_max := -1
	for z in g.sz:
		for y in g.sy:
			var base := g.index(0, y, z)
			for x in g.sx:
				if g.cells[base + x] != 0:
					z_min = mini(z_min, z)
					z_max = maxi(z_max, z)
	if z_max < 0:
		return
	var z_end := z_min + (z_max - z_min + 1) / 3
	var faces: Array[Vector3i] = [Vector3i.UP, Vector3i.DOWN, Vector3i.RIGHT, Vector3i.LEFT, Vector3i.BACK, Vector3i.FORWARD]
	for z in range(z_min, z_end):
		for y in g.sy:
			for x in g.sx:
				var i := g.index(x, y, z)
				var id := g.cells[i]
				if id != Blocks.HULL and id != Blocks.S_HULL:
					continue
				var exposed := false
				for f in faces:
					var c := Vector3i(x, y, z) + f
					if not g.inside(c.x, c.y, c.z) or g.get_at(c.x, c.y, c.z) == 0:
						exposed = true
						break
				if not exposed:
					continue
				var ratio := g.hp[i] / Blocks.HP[id]
				g.set_index(i, Blocks.ARMOR)
				g.hp[i] = Blocks.HP[Blocks.ARMOR] * ratio
