class_name LandmarkComposer
## The landmark station of a faction core or a trade hub (`StationComposer.LANDMARK`): a city or a fortress in cells of
## `VOXEL` m, 300-450 m along z and 150 m or more across, 40-80k cells, one silhouette per faction. Hollow hulls with
## bulkheads carry the mass, the faction's blueprint modules and small boxes carry the detail.
## Shipwrights: a citadel astern, ahead of it a dry dock with a half-built hull and a covered berth below. Cranefolk: a
## stepped mountain with cranes on its terraces, two hanging keels as a berth. Salvagers: wreck halves welded into walls
## and towers around a berth. Lumen: a glass nave into a bright core with rings around it.
## Every berth opens towards +z (`BAY`). Pure in (kind, faction, seed), safe on a worker after `StationComposer.warm_up`:
## the cells are collected in a dictionary around the origin and written into a grid of just the needed size at the end.

## Edge of a landmark's cell in metres.
const VOXEL := 2.0
## Local direction out of the berth.
const BAY := Vector3(0.0, 0.0, 1.0)
const PAD := 2
## Cells between two bulkheads of a hull, and between the bars of one.
const RIB := 24
const MESH := 5
## Cells per unit of the shapes below.
const SCALE := 0.76

var _f := ""
var _seed := 0
var _rng := RandomNumberGenerator.new()
## Cell -> id | rot << 8 | paint << 16.
var _cells: Dictionary = {}
var _core := Vector3i.ZERO
## [id, paint] of the plating, the bands and the ribs, and the paint of the windows.
var _skin := Vector2i(Blocks.HULL, 1)
var _trim := Vector2i(Blocks.ARMOR, 2)
var _frame := Vector2i(Blocks.PLATE, 2)
var _lit := 1
## Plating in patches of mixed paint (Salvagers).
var _patches: Array[Vector2i] = []


## `owner_id` ("" independent) sets the turret floor, `faction` the style.
static func compose(kind: int, faction: String, owner_id: String, seed_value: int) -> VoxelGrid:
	var c := LandmarkComposer.new()
	c._f = faction
	c._seed = hash("landmark|%d|%s|%d" % [kind, faction, seed_value])
	c._rng.seed = c._seed
	match faction:
		"cranefolk":
			c._cranefolk()
		"salvagers":
			c._salvagers()
		"lumen":
			c._lumen()
		_:
			c._shipwrights()
	var g := c._write()
	# As armed as its normal size, at least the floor of its owner: `NpcStation.apply_floor` then has nothing to add.
	var turrets := maxi(roundi(ClassPower.station_defence(kind, kind == NpcStation.Kind.OUTPOST, faction)["turrets"] as float),
			ceili(ClassPower.min_turrets_for(owner_id)))
	StationComposer.add_floor_turrets(g, turrets, seed_value, c._height_maps(g))
	# docking's index, here where it costs no frame
	g.set_meta(HullIndex.META, HullIndex.build(g))
	return g


# --- the four faction shapes ------------------------------------------------------------------

## White and gold.
func _shipwrights() -> void:
	_skin = Vector2i(Blocks.HULL, 1)
	_trim = Vector2i(Blocks.ARMOR, 2)
	_frame = Vector2i(Blocks.ARMOR, 2)
	_lit = 2
	var stern := -_rng.randi_range(104, 112)
	var bow := _rng.randi_range(96, 106)
	var front := -44
	# the citadel: a base, two terraces, towers
	_body(Vector3i(-34, -30, stern), Vector3i(34, 18, front), 2, 10)
	_body(Vector3i(-25, 18, stern + 6), Vector3i(25, 32, front - 8), 2, 6)
	_body(Vector3i(-15, 32, stern + 14), Vector3i(15, 42, front - 20), 2, 4)
	for side: int in [-1, 1]:
		_body(Vector3i(side * 34, -20, stern + 8), Vector3i(side * 44, 6, front - 10), 2, 4)
	_tower(Vector3i(0, 42, stern + 24), 1, _rng.randi_range(36, 46), 8)
	_tower(Vector3i(-19, 30, front - 18), 1, _rng.randi_range(22, 30), 5)
	_tower(Vector3i(19, 30, stern + 16), 1, _rng.randi_range(14, 20), 4)
	_tower(Vector3i(14, -30, stern + 20), -1, _rng.randi_range(18, 26), 5)
	_greebles(Vector3i(-34, -30, stern), Vector3i(34, 18, front), 70)
	# the dry dock: walls of three piers each, joined by rails
	var piers := 3
	var pitch := (bow - front) / piers
	for side: int in [-1, 1]:
		for i in piers:
			var z0 := front + i * pitch
			var top := 20 - i * 5 + _rng.randi_range(-2, 2)
			_body(Vector3i(side * 27, -30, z0 + 8), Vector3i(side * 37, top, z0 + pitch - 1), 2, 3)
			_tower(Vector3i(side * 32, top, z0 + 8 + (pitch - 8) / 2), 1, _rng.randi_range(6, 14), 3)
			_greebles(Vector3i(side * 27, -30, z0 + 8), Vector3i(side * 37, top, z0 + pitch - 1), 10)
		for y: int in [-28, -2, 6]:
			_body(Vector3i(side * 28, y, front - 2), Vector3i(side * 33, y + 4, bow - 1), 2, 1)
		_arm("dock_arm", 0 if side > 0 else 2, Vector3i(side * 36, -12, front + 8 + (pitch - 8) / 2), 2)
		_arm("pod", 0 if side > 0 else 2, Vector3i(side * 36, 2, front + pitch + 20), 2)
	# the dock floor, a deck of cross beams over the berth
	for z in range(front, bow - 6, 9):
		_solid(Vector3i(-28, -3, z), Vector3i(28, -1, z + 2), _frame)
	for x: int in [-14, 0, 14]:
		_solid(Vector3i(x - 2, -3, front), Vector3i(x + 2, -1, bow - 8), _trim)
	# the half-built hull: plated astern, bare frames forward
	var hull_end := front + _rng.randi_range(122, 132)
	var plated := front + _rng.randi_range(62, 74)
	_body(Vector3i(-17, 0, front - 1), Vector3i(17, 19, plated), 2, 7)
	_body(Vector3i(-9, 19, front + 6), Vector3i(9, 26, plated - 18), 2, 3)
	_body(Vector3i(-4, 26, front + 16), Vector3i(4, 31, front + 30), 2, 2)
	for z in range(plated + 6, hull_end, 7):
		var t := float(z - plated) / float(hull_end - plated)
		var hw := roundi(lerpf(17.0, 6.0, t * t))
		var hh := roundi(lerpf(19.0, 9.0, t * t))
		_hoop(Vector3i(-hw, 0, z), Vector3i(hw, hh, z + 1), 6, _trim)
	for x: int in [-9, 9]:
		_solid(Vector3i(x, 0, plated), Vector3i(x, 1, hull_end), _frame)
	_solid(Vector3i(-1, 0, plated), Vector3i(1, 2, hull_end + 4), _trim)
	_solid(Vector3i(-1, 12, plated), Vector3i(1, 13, plated + 24), _frame)
	# gantries over the dock
	for z: int in [front + 30, front + 76, bow - 12]:
		for side: int in [-1, 1]:
			_solid(Vector3i(side * 30, 0, z), Vector3i(side * 33, 36, z + 3), _trim)
		_solid(Vector3i(-33, 36, z), Vector3i(33, 39, z + 3), _trim)
		var hook := _rng.randi_range(-16, 16)
		_solid(Vector3i(hook, 29, z + 1), Vector3i(hook, 36, z + 1), _frame)
		_solid(Vector3i(hook - 3, 27, z), Vector3i(hook + 3, 29, z + 3), _frame)
		for x in range(-28, 29, 8):
			_lamp(Vector3i(x, 40, z + 1))
	_hub(Vector3i(0, 6, stern + 30))


## A stepped mountain.
func _cranefolk() -> void:
	_skin = Vector2i(Blocks.HULL, 14)
	_patches = [Vector2i(Blocks.HULL, 15), Vector2i(Blocks.PLATE, 15), Vector2i(Blocks.HULL, 3)]
	_trim = Vector2i(Blocks.ARMOR, 13)
	_frame = Vector2i(Blocks.PLATE, 3)
	_lit = 2
	var stern := -_rng.randi_range(94, 102)
	var bow := _rng.randi_range(94, 102)
	# the terraces close in on a peak a third from the stern, each narrower, shorter and higher than the one below
	var peak := stern + _rng.randi_range(66, 76)
	var steps: Array[Array] = [
		[38, -6, 8, stern, bow],
		[29, 8, 28, peak - 56, peak + _rng.randi_range(58, 66)],
		[20, 28, 48, peak - 40, peak + _rng.randi_range(32, 38)],
		[12, 48, 68, peak - 22, peak + _rng.randi_range(14, 20)],
	]
	for i in steps.size():
		var s := steps[i]
		var lo := Vector3i(-(s[0] as int), s[1] as int, s[3] as int)
		var hi := Vector3i(s[0] as int, s[2] as int, s[4] as int)
		_body(lo, hi, 2, 5)
		_greebles(lo, hi, 18)
		# container stacks along the edge of each terrace
		if i > 0:
			var below := steps[i - 1]
			var edge: int = below[0]
			for _k in 6:
				var side := -1 if _rng.randf() < 0.5 else 1
				var z := _rng.randi_range(below[3] as int, (below[4] as int) - 12)
				var tall := _rng.randi_range(2, 6)
				_box_shell(Vector3i(side * (edge - 6), lo.y, z), Vector3i(side * (edge - 1), lo.y + tall, z + _rng.randi_range(6, 12)),
						Vector2i(Blocks.HULL, _rng.randi_range(2, 5)))
	_tower(Vector3i(0, 68, peak - 6), 1, _rng.randi_range(18, 26), 6)
	# cranes: a mast on a terrace, the jib out over the side, a load on the rope
	var cranes: Array[Vector3i] = [
		Vector3i(-30, 8, bow - 40), Vector3i(34, 8, bow - 12), Vector3i(24, 28, peak - 34), Vector3i(-25, 28, peak + 40),
	]
	for i in cranes.size():
		var at := cranes[i] + Vector3i(0, 0, _rng.randi_range(-5, 5))
		var side := -1 if at.x < 0 else 1
		var top := at.y + _rng.randi_range(30, 48)
		var tip := at.x + side * _rng.randi_range(22, 32)
		_lattice(Vector3i(at.x, at.y, at.z), Vector3i(at.x, top, at.z), 3)
		_lattice(Vector3i(at.x - side * 14, top, at.z), Vector3i(tip, top, at.z), 2)
		_box_shell(Vector3i(at.x - side * 20, top - 5, at.z - 4), Vector3i(at.x - side * 13, top + 3, at.z + 4), _trim)
		_solid(Vector3i(tip, top - 26, at.z), Vector3i(tip, top, at.z), _frame)
		_box_shell(Vector3i(tip - 5, top - 34, at.z - 8), Vector3i(tip + 5, top - 26, at.z + 8),
				Vector2i(Blocks.HULL, _rng.randi_range(2, 5)))
		_lamp(Vector3i(at.x, top + 4, at.z))
		_lamp(Vector3i(tip, top + 3, at.z))
	# underneath the mountain again, upside down: two keels around the berth, shorter the deeper they reach
	for side: int in [-1, 1]:
		var out_x := 0 if side > 0 else 2
		_body(Vector3i(side * 27, -26, peak - 52), Vector3i(side * 37, -6, peak + 74), 2, 4)
		_body(Vector3i(side * 27, -48, peak - 30), Vector3i(side * 35, -26, peak + 30), 2, 4)
		_greebles(Vector3i(side * 27, -26, peak - 52), Vector3i(side * 37, -6, peak + 74), 12)
		_arm("dock_arm", out_x, Vector3i(side * 34, -36, peak), 2)
		_arm("pod", out_x, Vector3i(side * 36, -16, peak - 34), 2)
		_arm("pod", out_x, Vector3i(side * 36, -16, peak + 52), 2)
	_body(Vector3i(-27, -46, peak - 30), Vector3i(27, -6, peak - 8), 2, 6)
	_tower(Vector3i(0, -46, peak - 19), -1, _rng.randi_range(24, 34), 8)
	_hub(Vector3i(0, 72, peak + 6))


## Wreck halves welded together.
func _salvagers() -> void:
	_patches = [Vector2i(Blocks.HULL, 3), Vector2i(Blocks.HULL, 14), Vector2i(Blocks.PLATE, 15), Vector2i(Blocks.HULL, 4)]
	_trim = Vector2i(Blocks.ARMOR, 3)
	_frame = Vector2i(Blocks.PLATE, 14)
	_lit = 2
	var back := -_rng.randi_range(96, 108)
	var rust := Vector2i(Blocks.HULL, 3)
	var bone := Vector2i(Blocks.HULL, 15)
	var iron := Vector2i(Blocks.ARMOR, 14)
	var red := Vector2i(Blocks.HULL, 4)
	# two long hulls as the walls of the berth, noses to the mouth, one reaching far past the other
	_skin = bone
	_hulk(Vector3i(-36, -8, back + 24), 2, 1, _rng.randi_range(208, 220), 13, 18)
	_skin = rust
	_hulk(Vector3i(38, 4, back + 8), 2, 1, _rng.randi_range(158, 170), 12, 20)
	# the keep astern: hulls standing on end, noses up and one down, of very different height
	_skin = iron
	_hulk(Vector3i(-4, -44, back + 18), 1, 1, _rng.randi_range(136, 148), 16, 15)
	_skin = rust
	_hulk(Vector3i(26, 66, back + 34), 1, -1, _rng.randi_range(118, 128), 11, 11)
	_skin = bone
	_hulk(Vector3i(-32, 0, back + 44), 1, 1, _rng.randi_range(66, 78), 10, 10)
	# one across the stern, one lying over the berth, one slung below
	_skin = red
	_hulk(Vector3i(60, -20, back + 6), 0, -1, _rng.randi_range(120, 134), 12, 11)
	_skin = iron
	_hulk(Vector3i(-52, 30, _rng.randi_range(-6, 12)), 0, 1, _rng.randi_range(96, 110), 9, 8)
	_skin = rust
	_hulk(Vector3i(8, -48, back + 4), 2, 1, _rng.randi_range(92, 108), 14, 9)
	_skin = iron
	_solid(Vector3i(-8, -42, back + 14), Vector3i(8, -20, back + 34), _frame)
	_solid(Vector3i(-38, -14, back + 24), Vector3i(40, -11, back + 28), _trim)
	_solid(Vector3i(-38, -8, _rng.randi_range(-6, 4)), Vector3i(-36, 32, 8), _trim)
	_solid(Vector3i(38, 4, 0), Vector3i(40, 32, 8), _trim)
	# welded-on slabs, a few big ones and many small
	for i in 20:
		var side := -1 if _rng.randf() < 0.5 else 1
		var y := _rng.randi_range(-22, 10)
		var z := _rng.randi_range(back + 16, back + 140)
		var w := 8 if i < 4 else _rng.randi_range(2, 4)
		_box_shell(Vector3i(side * 42, y, z), Vector3i(side * (48 + w), y + 3 + w, z + 5 + w * 2), _patches[_rng.randi() % _patches.size()])
	_greebles(Vector3i(-20, -30, back + 4), Vector3i(12, 70, back + 34), 40)
	for side: int in [-1, 1]:
		_arm("dock_arm", 0 if side > 0 else 2, Vector3i(side * 48, -4, _rng.randi_range(-50, 30)), 3)
	_arm("pod", 0, Vector3i(50, 14, back + 50), 3)
	_tower(Vector3i(40, 25, back + 60), 1, _rng.randi_range(24, 34), 5)
	_tower(Vector3i(-36, 10, back + 140), 1, _rng.randi_range(16, 26), 4)
	_hub(Vector3i(-4, 8, back + 36))


## A cathedral of glass around a bright core.
func _lumen() -> void:
	_skin = Vector2i(Blocks.S_HULL, 1)
	_trim = Vector2i(Blocks.ACCENT, 8)
	_frame = Vector2i(Blocks.S_HULL, 15)
	_lit = 9
	var heart := -_rng.randi_range(30, 38)
	var mouth := _rng.randi_range(96, 108)
	var back := heart - _rng.randi_range(66, 74)
	# the core: a glass shell around a ball of light, held by six spokes
	_ball(Vector3i(0, 0, heart), 24, Vector2i(Blocks.GLASS, 0))
	_ball(Vector3i(0, 0, heart), 9, Vector2i(Blocks.LIGHT, 1))
	for d: Vector3i in [Vector3i.RIGHT, Vector3i.LEFT, Vector3i.UP, Vector3i.DOWN, Vector3i.FORWARD, Vector3i.BACK]:
		_solid_between(Vector3i(0, 0, heart) + d * 12, Vector3i(0, 0, heart) + d * 27, 1, _trim)
	# three rings: two upright around the core, one level beneath the nave
	_ring(Vector3i(0, 0, heart), 2, _rng.randi_range(52, 56), 4)
	_ring(Vector3i(0, 0, heart - 30), 2, _rng.randi_range(40, 45), 3)
	_ring(Vector3i(0, -30, heart), 1, _rng.randi_range(58, 62), 3)
	for d: Vector3i in [Vector3i.RIGHT, Vector3i.LEFT, Vector3i.UP, Vector3i.DOWN]:
		_solid_between(Vector3i(0, 0, heart) + d * 24, Vector3i(0, 0, heart) + d * 54, 1, _frame)
		_solid_between(Vector3i(0, 0, heart - 30), Vector3i(0, 0, heart - 30) + d * 43, 1, _frame)
	# the nave: side aisles, pointed arches over the berth, a buttress and a pinnacle at every arch
	var z0 := heart + 22
	_solid(Vector3i(-22, -27, z0), Vector3i(22, -25, mouth - 4), _frame)
	for side: int in [-1, 1]:
		_body(Vector3i(side * 23, -30, z0), Vector3i(side * 31, -4, mouth), 2, 3)
		_greebles(Vector3i(side * 23, -30, z0), Vector3i(side * 31, -4, mouth), 14)
	var bays := 6
	for i in bays + 1:
		var z := z0 + i * (mouth - z0 - 3) / bays
		for side: int in [-1, 1]:
			_solid(Vector3i(side * 27, -4, z), Vector3i(side * 29, 14, z + 2), _skin)
			_solid_between(Vector3i(side * 28, 14, z + 1), Vector3i(0, 34, z + 1), 1, _skin)
			_solid_between(Vector3i(side * 42, -18, z + 1), Vector3i(side * 28, 10, z + 1), 0, _trim)
			_tower(Vector3i(side * 42, -20, z + 1), 1, _rng.randi_range(10, 16) + (i % 2) * 8, 3)
			_solid(Vector3i(side * 30, -20, z), Vector3i(side * 42, -18, z + 2), _frame)
		_lamp(Vector3i(0, 36, z + 1))
		# glass panes of the walls and the roof between this arch and the next
		if i < bays:
			var next := z0 + (i + 1) * (mouth - z0 - 3) / bays
			for side: int in [-1, 1]:
				_solid(Vector3i(side * 28, -4, z + 3), Vector3i(side * 28, 6, next - 1), Vector2i(Blocks.GLASS, 0))
				_solid(Vector3i(side * 28, 12, z + 3), Vector3i(side * 28, 12, next - 1), Vector2i(Blocks.LIGHT, _lit))
			_solid(Vector3i(-1, 33, z + 3), Vector3i(1, 34, next - 1), _trim)
	# the west work behind the core: towers of light
	_body(Vector3i(-16, -18, back), Vector3i(16, 18, heart - 20), 2, 9)
	_solid_between(Vector3i(0, 0, heart - 24), Vector3i(0, 0, heart - 44), 2, _frame)
	_tower(Vector3i(0, 18, back + 16), 1, _rng.randi_range(56, 68), 9)
	_tower(Vector3i(0, -18, back + 16), -1, _rng.randi_range(36, 46), 8)
	for side: int in [-1, 1]:
		_body(Vector3i(side * 16, -10, back + 8), Vector3i(side * 30, 8, back + 30), 2, 5)
		_tower(Vector3i(side * 25, 8, back + 19), 1, _rng.randi_range(26, 38), 5)
		_arm("dock_arm", 0 if side > 0 else 2, Vector3i(side * 30, -20, z0 + 40), 2)
	_greebles(Vector3i(-16, -18, back), Vector3i(16, 18, heart - 20), 24)
	_hub(Vector3i(0, -22, back + 24))


# --- the shapes above are drawn in these units; here they become cells ------------------------

func _s(p: Vector3i) -> Vector3i:
	return Vector3i((Vector3(p) * SCALE).round())


func _n(x: int) -> int:
	return maxi(roundi(x * SCALE), 1)


func _body(a: Vector3i, b: Vector3i, axis: int, cut: int) -> void:
	_body_c(_s(a), _s(b), axis, _n(cut))


func _solid(a: Vector3i, b: Vector3i, m: Vector2i) -> void:
	_solid_c(_s(a), _s(b), m)


func _solid_between(a: Vector3i, b: Vector3i, w: int, m: Vector2i) -> void:
	_solid_between_c(_s(a), _s(b), w, m)


func _box_shell(a: Vector3i, b: Vector3i, m: Vector2i) -> void:
	_box_shell_c(_s(a), _s(b), m)


func _tower(foot: Vector3i, up: int, height: int, half: int) -> void:
	_tower_c(_s(foot), up, _n(height), _n(half))


func _greebles(a: Vector3i, b: Vector3i, n: int) -> void:
	_greebles_c(_s(a), _s(b), _n(n))


func _lattice(a: Vector3i, b: Vector3i, r: int) -> void:
	_lattice_c(_s(a), _s(b), r)


func _ball(centre: Vector3i, radius: int, m: Vector2i) -> void:
	_ball_c(_s(centre), _n(radius), m)


func _ring(centre: Vector3i, axis: int, radius: int, t: int) -> void:
	_ring_c(_s(centre), axis, _n(radius), maxi(_n(t), 2))


func _hulk(foot: Vector3i, axis: int, dir: int, length: int, hw: int, hh: int) -> void:
	_hulk_c(_s(foot), axis, dir, _n(length), _n(hw), _n(hh))


func _hoop(a: Vector3i, b: Vector3i, cut: int, m: Vector2i) -> void:
	_hoop_c(_s(a), _s(b), _n(cut), m)


func _arm(part: String, face: int, at: Vector3i, w: int) -> void:
	_arm_c(part, face, _s(at), w)


func _hub(centre: Vector3i) -> void:
	_hub_c(_s(centre))


func _lamp(p: Vector3i) -> void:
	_lamp_c(_s(p))


# --- building parts ---------------------------------------------------------------------------

func _put(p: Vector3i, id: int, paint: int = 0, rot: int = 0) -> void:
	_cells[p] = id | (rot << 8) | (paint << 16)


func _lamp_c(p: Vector3i) -> void:
	_put(p, Blocks.LIGHT, _lit)
	if not _cells.has(p + Vector3i.DOWN):
		_put(p + Vector3i.DOWN, Blocks.GIRDER, 0, Modules.from_face(Vector3i.UP, 0))


## A filled box between two opposite corners.
func _solid_c(a: Vector3i, b: Vector3i, m: Vector2i) -> void:
	var lo := a.min(b)
	var hi := a.max(b)
	var v := m.x | (m.y << 16)
	for z in range(lo.z, hi.z + 1):
		for y in range(lo.y, hi.y + 1):
			for x in range(lo.x, hi.x + 1):
				_cells[Vector3i(x, y, z)] = v


## A straight bar of half width `w`.
func _solid_between_c(a: Vector3i, b: Vector3i, w: int, m: Vector2i) -> void:
	var n := maxi(absi(b.x - a.x), maxi(absi(b.y - a.y), absi(b.z - a.z)))
	var h := Vector3i(w, w, w)
	var last := a
	for k in n + 1:
		var p := a + Vector3i((Vector3(b - a) * (float(k) / float(maxi(n, 1)))).round())
		_solid_c(p - h, p + h, m)
		# a thin slanted bar stays joined face to face
		if w == 0 and k > 0:
			_put(Vector3i(p.x, last.y, last.z), m.x, m.y)
			_put(Vector3i(p.x, p.y, last.z), m.x, m.y)
		last = p


## The plating at `p` on a wall (`upright`) or a deck: windows in rows, a band every second row.
func _plate_at(p: Vector3i, upright: bool) -> void:
	if upright:
		var row := posmod(p.y, 5)
		if row == 2 and posmod(p.x + p.z, 9) < 4 and posmod(_cell_hash(p.x / 9, p.y, p.z / 9), 4) != 0:
			_put(p, Blocks.LIGHT, _lit)
			return
		if _patches.is_empty() and row == 0 and posmod(p.y, 10) == 0:
			_put(p, _trim.x, _trim.y)
			return
	var m := _skin
	if not _patches.is_empty():
		var h := posmod(_cell_hash(floori(p.x / 9.0), floori(p.y / 7.0), floori(p.z / 13.0)), _patches.size() * 4)
		if h < _patches.size():
			m = _patches[h]
	_put(p, m.x, m.y)


func _cell_hash(x: int, y: int, z: int) -> int:
	return hash(Vector4i(x, y, z, _seed))


## The hollow hull in the box between `a` and `b` along `axis`, its four long edges cut by `cut` cells: plating, a
## bulkhead every `RIB` cells and a raised frame every 12.
func _body_c(a: Vector3i, b: Vector3i, axis: int, cut: int) -> void:
	var lo := a.min(b)
	var hi := a.max(b)
	var u := (axis + 1) % 3
	var v := (axis + 2) % 3
	var w := hi[axis] - lo[axis]
	var p := Vector3i.ZERO
	for i in range(lo[u], hi[u] + 1):
		var du := mini(i - lo[u], hi[u] - i)
		for j in range(lo[v], hi[v] + 1):
			var dv := mini(j - lo[v], hi[v] - j)
			if du + dv < cut:
				continue
			p[u] = i
			p[v] = j
			var rim := du == 0 or dv == 0 or du + dv <= cut + 1
			# which way this rim cell faces: the axis it is nearest the edge on
			var upright := (u if du <= dv else v) != 1
			for k in w + 1:
				p[axis] = lo[axis] + k
				if k == 0 or k == w:
					_plate_at(p, axis != 1)
				elif rim:
					_plate_at(p, upright)
				elif k % RIB == 0 and (posmod(i, MESH) == 0 or posmod(j, MESH) == 0):
					_put(p, _frame.x, _frame.y)
	if mini(hi[u] - lo[u], hi[v] - lo[v]) >= 12 and w >= 24:
		for k in range(6, w - 2, 12):
			var f0 := lo
			var f1 := hi
			f0[axis] = lo[axis] + k
			f1[axis] = lo[axis] + k
			f0[u] -= 1
			f0[v] -= 1
			f1[u] += 1
			f1[v] += 1
			_hoop_along(f0, f1, axis, cut, _frame if (k / 12) % 3 != 0 else _trim)


## The frame around the box in the x/y plane, its corners cut by `cut`.
func _hoop_c(a: Vector3i, b: Vector3i, cut: int, m: Vector2i) -> void:
	_hoop_along(a.min(b), a.max(b), 2, cut, m)


func _hoop_along(lo: Vector3i, hi: Vector3i, axis: int, cut: int, m: Vector2i) -> void:
	var u := (axis + 1) % 3
	var v := (axis + 2) % 3
	var p := Vector3i.ZERO
	var val := m.x | (m.y << 16)
	for i in range(lo[u], hi[u] + 1):
		var du := mini(i - lo[u], hi[u] - i)
		for j in range(lo[v], hi[v] + 1):
			var dv := mini(j - lo[v], hi[v] - j)
			var d := du + dv
			if d < cut or (du > 0 and dv > 0 and d > cut + 1):
				continue
			p[u] = i
			p[v] = j
			for k in range(lo[axis], hi[axis] + 1):
				p[axis] = k
				_cells[p] = val


## A small hollow box, all faces plain.
func _box_shell_c(a: Vector3i, b: Vector3i, m: Vector2i) -> void:
	var lo := a.min(b)
	var hi := a.max(b)
	var val := m.x | (m.y << 16)
	for z in range(lo.z, hi.z + 1):
		for y in range(lo.y, hi.y + 1):
			var edge := y == lo.y or y == hi.y or z == lo.z or z == hi.z
			for x in range(lo.x, hi.x + 1):
				if edge or x == lo.x or x == hi.x:
					_cells[Vector3i(x, y, z)] = val


## A tower of three shrinking storeys from `foot` upwards (`up` 1) or downwards (-1), `height` cells and `half` wide, with
## a mast and a lamp.
func _tower_c(foot: Vector3i, up: int, height: int, half: int) -> void:
	var y := foot.y
	var h := half
	var parts: Array[int] = [height * 5 / 10, height * 3 / 10, height * 2 / 10]
	for tall in parts:
		_body_c(Vector3i(foot.x - h, y, foot.z - h), Vector3i(foot.x + h, y + up * maxi(tall, 2), foot.z + h), 1, h / 2)
		y += up * maxi(tall, 2)
		h = maxi(h * 2 / 3, 1)
	var tip := y + up * maxi(height / 4, 3)
	_solid_c(Vector3i(foot.x, y, foot.z), Vector3i(foot.x, tip, foot.z), _frame)
	_put(Vector3i(foot.x, tip + up, foot.z), Blocks.LIGHT, _lit)


## `n` small boxes on the faces of the box between `a` and `b`: the small scale next to the big one.
func _greebles_c(a: Vector3i, b: Vector3i, n: int) -> void:
	var lo := a.min(b)
	var hi := a.max(b)
	var span := hi - lo
	for _i in n:
		var face := _rng.randi() % 6
		var axis := face / 2
		var u := (axis + 1) % 3
		var v := (axis + 2) % 3
		var su := _rng.randi_range(1, 6)
		var sv := _rng.randi_range(1, 6)
		var p := lo
		p[u] += _rng.randi_range(0, maxi(span[u] - su, 0))
		p[v] += _rng.randi_range(0, maxi(span[v] - sv, 0))
		p[axis] = hi[axis] if face % 2 == 0 else lo[axis]
		# only onto something: a cut corner or an open side holds nothing
		if not _cells.has(p):
			continue
		var q := p
		q[u] += su
		q[v] += sv
		q[axis] += (1 if face % 2 == 0 else -1) * _rng.randi_range(1, 3)
		var m := _frame if _rng.randf() < 0.55 else (_trim if _rng.randf() < 0.3 else _skin)
		if not _patches.is_empty():
			m = _patches[_rng.randi() % _patches.size()]
		_box_shell_c(p, q, m)


## A square lattice mast or jib between two points on one axis, half width `r`: four chords, rungs and diagonals.
func _lattice_c(a: Vector3i, b: Vector3i, r: int) -> void:
	var lo := a.min(b)
	var hi := a.max(b)
	var axis := (hi - lo).max_axis_index()
	var u := (axis + 1) % 3
	var v := (axis + 2) % 3
	var p := lo
	for k in hi[axis] - lo[axis] + 1:
		p[axis] = lo[axis] + k
		for i in range(-r, r + 1):
			var diag := absi(k % (4 * r) - 2 * r) - r
			for j in range(-r, r + 1):
				var edge_u := absi(i) == r
				var edge_v := absi(j) == r
				var brace := (edge_u and absi(j - diag) <= 0) or (edge_v and absi(i - diag) <= 0)
				if not ((edge_u and edge_v) or ((edge_u or edge_v) and (k % (2 * r) == 0 or brace))):
					continue
				var q := p
				q[u] += i
				q[v] += j
				_put(q, _trim.x, _trim.y)
				# a diagonal steps one cell per cell: the second cell joins it face to face
				if brace and not (edge_u and edge_v):
					var s := q
					if edge_u:
						s[v] = p[v] + clampi(j + 1, -r, r)
					else:
						s[u] = p[u] + clampi(i + 1, -r, r)
					_put(s, _trim.x, _trim.y)


## A hollow ball of radius `radius` around `centre`, ribbed with the trim along its great circles.
func _ball_c(centre: Vector3i, radius: int, m: Vector2i) -> void:
	var r2 := radius * radius
	var inner := (radius - 1) * (radius - 1)
	for z in range(-radius, radius + 1):
		for y in range(-radius, radius + 1):
			for x in range(-radius, radius + 1):
				var d := x * x + y * y + z * z
				# one and a bit thick, so that the steps join face to face
				if d > r2 + radius or d < inner - radius:
					continue
				var rib := m.x == Blocks.GLASS and (absi(x) <= 1 or absi(y) <= 1 or absi(z) <= 1)
				var k := _trim if rib else m
				_put(centre + Vector3i(x, y, z), k.x, k.y)


## A ring of radius `radius` in the plane across `axis`, cross section 2*t-1: hollow, glass and lamps along its rim.
func _ring_c(centre: Vector3i, axis: int, radius: int, t: int) -> void:
	var u := (axis + 1) % 3
	var v := (axis + 2) % 3
	var out := radius + t
	var r_lo := float(radius - t)
	var r_hi := float(out)
	for i in range(-out, out + 1):
		for j in range(-out, out + 1):
			var r := sqrt(float(i * i + j * j))
			if r < r_lo or r >= r_hi:
				continue
			var skin := r < r_lo + 1.5 or r >= r_hi - 1.5
			var ang := int((atan2(float(j), float(i)) + PI) / TAU * 96.0)
			for dk in range(-t + 1, t):
				if not (skin or absi(dk) == t - 1):
					continue
				var p := centre
				p[u] += i
				p[v] += j
				p[axis] += dk
				if absi(dk) <= 1 and (r >= r_hi - 1.5 or r < r_lo + 1.5):
					_put(p, Blocks.LIGHT if ang % 2 == 0 else Blocks.GLASS, _lit if ang % 2 == 0 else 0)
				elif ang % 12 == 0:
					_put(p, _trim.x, _trim.y)
				else:
					_put(p, _skin.x, _skin.y)


## Half width and height of a hull's section `k` of `length`, tapering to the nose.
func _hulk_half(k: int, length: int, hw: int, hh: int) -> Vector2i:
	var f := clampf(0.3 + float(length - 1 - k) / float(length) * 2.4, 0.3, 1.0)
	return Vector2i(maxi(roundi(float(hw) * f), 2), maxi(roundi(float(hh) * f), 2))


## A wreck half along `axis` from `foot` towards `dir`: a whole nose at the far end, torn open at the near one, with bare
## frames sticking out of the tear. `hw` x `hh` is its half section, x/y for a hull along z.
func _hulk_c(foot: Vector3i, axis: int, dir: int, length: int, hw: int, hh: int) -> void:
	var u := 2 if axis == 0 else 0
	var v := 2 if axis == 1 else 1
	var torn := 16
	for k in length:
		var now := _hulk_half(k, length, hw, hh)
		var a := now.x
		var b := now.y
		var cut := mini(a, b) * 2 / 3
		# plating one cell thick would hang on its edges only where the taper steps
		var next := _hulk_half(mini(k + 1, length - 1), length, hw, hh)
		var thick := maxi(a - next.x, b - next.y)
		for i in range(-a, a + 1):
			var du := a - absi(i)
			for j in range(-b, b + 1):
				var dv := b - absi(j)
				if du + dv < cut:
					continue
				var rim := du <= thick or dv <= thick or du + dv <= cut + 1 + thick
				var wall := k % RIB == torn % RIB and k >= torn or k == length - 1
				if not (rim or wall):
					continue
				var p := foot
				p[axis] += dir * k
				p[u] += i
				p[v] += j
				# the tear: ragged plating, frames every few cells carry on to the end
				if k < torn and posmod(_cell_hash(p.x / 3, p.y / 3, p.z / 3), torn) > k and not (rim and k % 6 == 0):
					continue
				if wall and not rim:
					if posmod(i, MESH) == 0 or posmod(j, MESH) == 0:
						_put(p, _frame.x, _frame.y)
				else:
					_plate_at(p, axis == 1 or (u if du <= dv else v) != 1)
		# the spine along the tear holds the frames together
		if k < torn + 2:
			for side: int in [-1, 1]:
				var p := foot
				p[axis] += dir * k
				p[v] += side * (b - 1)
				_put(p, _frame.x, _frame.y)
				p = foot
				p[axis] += dir * k
				p[u] += side * (a - 1)
				_put(p, _frame.x, _frame.y)
	# the superstructure the ship had
	var deck := foot
	deck[v] += hh if v == 1 else -hh
	var c0 := deck
	var c1 := deck
	c0[axis] += dir * (length * 3 / 10)
	c1[axis] += dir * (length * 5 / 10)
	c0[u] -= hw / 2
	c1[u] += hw / 2
	c1[v] += (5 if v == 1 else -5)
	_body_c(c0, c1, axis, 2)


## Writes the blueprint variant `v` with its min corner at `origin`.
func _stamp(v: Dictionary, origin: Vector3i) -> void:
	var pos: PackedInt32Array = v["pos"]
	var ids: PackedByteArray = v["id"]
	var rots: PackedByteArray = v["rot"]
	var paints: PackedByteArray = v["paint"]
	for k in ids.size():
		_put(origin + Vector3i(pos[k * 3], pos[k * 3 + 1], pos[k * 3 + 2]), ids[k], paints[k], rots[k])


## The faction hub with its middle at `centre`; its middle is the station's CORE.
func _hub_c(centre: Vector3i) -> void:
	var v := StationComposer._variant(_f + "/hub", 0, false)
	_stamp(v, centre - StationComposer._hub_centre(v))
	_core = centre


## The arm `part` on side `face` (0 +x, 2 -x) of the hull through `at` of half width `w`.
func _arm_c(part: String, face: int, at: Vector3i, w: int) -> void:
	var d: Vector3i = StationComposer._FACE_DIR[face]
	var v := StationComposer._variant(_f + "/" + part, StationComposer._FACE_TURNS[face], face == 2 and _f != "salvagers")
	var root: Vector3i = v["root"]
	_stamp(v, at + d * (w - 1) - root)
	# a collar, so that the arm also holds on to a hollow hull
	_solid_between_c(at - d * 2, at + d * (w + 1), 1, _frame)


# --- output -----------------------------------------------------------------------------------

## Drops what does not hang on the CORE face to face (a stray corner of a greeble or a blueprint).
func _prune() -> void:
	var seen := {_core: true}
	var todo: Array[Vector3i] = [_core]
	var steps: Array[Vector3i] = [Vector3i.RIGHT, Vector3i.LEFT, Vector3i.UP, Vector3i.DOWN, Vector3i.FORWARD, Vector3i.BACK]
	while not todo.is_empty():
		var p: Vector3i = todo.pop_back()
		for d in steps:
			var q := p + d
			if not seen.has(q) and _cells.has(q):
				seen[q] = true
				todo.append(q)
	if seen.size() == _cells.size():
		return
	for p: Vector3i in _cells.keys():
		if not seen.has(p):
			_cells.erase(p)


func _write() -> VoxelGrid:
	_cells[_core] = Blocks.CORE
	_prune()
	var lo := Vector3i(1 << 20, 1 << 20, 1 << 20)
	var hi := Vector3i(-(1 << 20), -(1 << 20), -(1 << 20))
	for p: Vector3i in _cells:
		lo = lo.min(p)
		hi = hi.max(p)
	var size := hi - lo + Vector3i.ONE + Vector3i(2 * PAD, 2 * PAD, 2 * PAD)
	var g := VoxelGrid.new(size.x, size.y, size.z)
	var shift := Vector3i(PAD, PAD, PAD) - lo
	for p: Vector3i in _cells:
		var c: int = _cells[p]
		var q := p + shift
		g.set_at(q.x, q.y, q.z, c & 0xFF, StationComposer._shade(q.x, q.y, q.z, false), (c >> 8) & 0xFF, c >> 16)
	return g


## Top and bottom cell of every column of `g` (-1 for none), as `ShipFitter` scans them. From the placed cells: a scan
## of a landmark's mostly empty grid would take seconds.
func _height_maps(g: VoxelGrid) -> Array[PackedInt32Array]:
	var top := PackedInt32Array()
	top.resize(g.sx * g.sz)
	top.fill(-1)
	var bottom := top.duplicate()
	var lo := Vector3i(1 << 20, 1 << 20, 1 << 20)
	for p: Vector3i in _cells:
		lo = lo.min(p)
	var shift := Vector3i(PAD, PAD, PAD) - lo
	for p: Vector3i in _cells:
		var q := p + shift
		var k := q.z * g.sx + q.x
		top[k] = maxi(top[k], q.y)
		bottom[k] = q.y if bottom[k] < 0 else mini(bottom[k], q.y)
	return [top, bottom]
