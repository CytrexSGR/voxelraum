class_name ShieldSystem
extends Node3D
## Analytic shield bubble around a body (docs/plan-combat-2.md, decision 3). No collider: ships fly
## through it, shots and beams meet it by a segment-ellipsoid test (`first_hit`), `absorb` takes the damage
## with the matrix (beams 1.5, kinetic 0.5, explosive 1.0, ram passes) once per hit. States: UP absorbs and
## regenerates after `delay` seconds without a hit; value 0 -> DOWN for `collapse` seconds (nothing is
## absorbed) -> UP again from 0 with regeneration. Inert (no processing, no mesh) without a generator.

enum State { NONE, UP, DOWN }

signal collapsed
signal restored

const SHADER := preload("res://src/combat/shield.gdshader")
const RIPPLES := 4
## Seconds between two recomputations of the bubble shape while damage keeps removing cells.
const SHAPE_INTERVAL := 1.0
## Fade-out of the bubble after its visibility timer ran out.
const FADE_S := 0.5
## A risen bubble below this value is empty: it neither blocks nor takes hits until it has recharged.
const EMPTY := 0.0001
## Exponent of the generator stacking curve (`stack_factor`).
const STACK_EXP := 0.5

static var all: Array[ShieldSystem] = []
static var _shared_mesh: SphereMesh
static var _list_frame := -1
static var _l_sh: Array[ShieldSystem] = []
static var _l_c := PackedVector3Array()
static var _l_r2 := PackedFloat32Array()
static var _l_team := PackedInt32Array()
static var _l_inv := PackedVector3Array()   # 3 rows per bubble: the orthonormalized inverse of its world basis
static var _l_semi := PackedVector3Array()
static var _l_min := Vector3.ZERO
static var _l_max := Vector3.ZERO

var body: VoxelBody
var state: int = State.NONE
var capacity := 0.0
var value := 0.0

var _regen := 0.0
var _delay := 5.0
var _collapse := 8.0
var _since_hit := 0.0
var _down_left := 0.0
var _built := false       # the body had a working generator before
var _kept := 0.0          # charge when the last generator went, given back when one returns
var _vis_left := 0.0
var _recharging := false
## Ellipsoid in body-local space.
var _centre := Vector3.ZERO
var _semi := Vector3.ONE
var _shape_valid := false
var _shape_dirty := false
var _shape_age := 0.0
# World-space cache of the ellipsoid, refreshed once per physics frame (and by `refresh_all`).
var _cache_frame := -1
var _cw := Vector3.ZERO
var _basis := Basis.IDENTITY
var _r2 := 1.0
var _team := -1
# Visual.
var _mesh: MeshInstance3D
var _mat: ShaderMaterial
var _rip: PackedVector4Array = PackedVector4Array()
var _rip_s := Vector4.ZERO
var _rip_next := 0
var _clock := 0.0
var _frac := 0.0
var _pop_t0 := -100.0
var _inside := false


## Hooks a bubble to `b` (sets `b.shield`); it only comes alive while the body has a generator.
static func attach(b: VoxelBody) -> ShieldSystem:
	if b == null:
		return null
	if b.shield != null and is_instance_valid(b.shield):
		return b.shield
	var s := ShieldSystem.new()
	s.body = b
	s.name = "ShieldSystem"
	b.shield = s
	b.add_child(s)
	b.cells_edited.connect(s._on_cells_edited)
	b.voxels_changed.connect(s._on_voxels_changed)
	s.rescan()
	return s


## First hostile bubble that is up and that the segment enters from outside: {"shield", "t", "pos"} or {}.
## A segment that starts inside a bubble never hits it, unless the bubble has only just flown over its start
## (`swept_over`): that one enters at t = 0. Same-team bubbles are skipped. The bubbles that are
## up are collected once per physics frame (centre, radius, team, union box), so a segment far from every
## bubble costs one box test.
static func first_hit(from: Vector3, to: Vector3, team: int) -> Dictionary:
	var frame := Engine.get_physics_frames()
	if _list_frame != frame:
		_build_list(frame)
	var n := _l_sh.size()
	if n == 0:
		return {}
	var lo := from.min(to)
	var hi := from.max(to)
	if hi.x < _l_min.x or hi.y < _l_min.y or hi.z < _l_min.z or lo.x > _l_max.x or lo.y > _l_max.y or lo.z > _l_max.z:
		return {}
	var swept := _swept_hit(from, team)
	if not swept.is_empty():
		return swept
	var d := to - from
	var r := NativeCore.shield_first_hit(from, to, team, _l_c, _l_r2, _l_team, _l_inv, _l_semi) if NativeCore.enabled() else _first_hit_gd(from, to, team)
	var bi := int(r.x)
	var best_t := r.y
	if bi < 0:
		return {}
	var best := _l_sh[bi]
	return {"shield": best, "t": best_t, "pos": from + d * best_t}


## The bubble that has flown over `from` in this tick, as a hit at t = 0, or {}. The segment test takes such a point
## for "inside" and would let the shot through; neither the native test nor its GDScript twin knows about motion.
static func _swept_hit(from: Vector3, team: int) -> Dictionary:
	for i in _l_sh.size():
		if (team >= 0 and _l_team[i] == team) or from.distance_squared_to(_l_c[i]) > _l_r2[i]:
			continue
		var sh := _l_sh[i]
		if sh._in_list() and sh.swept_over(from):
			return {"shield": sh, "t": 0.0, "pos": from}
	return {}


## GDScript twin of `VoxelCore.first_hit` (reference and fallback): Vector2(index into the list, t), index -1 for a miss.
static func _first_hit_gd(from: Vector3, to: Vector3, team: int) -> Vector2:
	var d := to - from
	var dd := d.length_squared()
	var inv := 1.0 / dd if dd > 1e-12 else 0.0
	var best_t := 2.0
	var best := -1
	for i in _l_sh.size():
		if team >= 0 and _l_team[i] == team:
			continue
		var c := _l_c[i]
		var u := clampf((c - from).dot(d) * inv, 0.0, 1.0)
		if (from + d * u - c).length_squared() > _l_r2[i]:
			continue
		var ra := from - c
		var rb := to - c
		var m0 := _l_inv[i * 3]
		var m1 := _l_inv[i * 3 + 1]
		var m2 := _l_inv[i * 3 + 2]
		var h := _l_semi[i]
		var sa := Vector3(m0.dot(ra) / h.x, m1.dot(ra) / h.y, m2.dot(ra) / h.z)
		var sb := Vector3(m0.dot(rb) / h.x, m1.dot(rb) / h.y, m2.dot(rb) / h.z)
		var e := sb - sa
		var c0 := sa.dot(sa) - 1.0
		if c0 <= 0.0:
			continue
		var qa := e.dot(e)
		if qa < 1e-18:
			continue
		var qb := sa.dot(e)
		var disc := qb * qb - qa * c0
		if disc < 0.0:
			continue
		var t := (-qb - sqrt(disc)) / qa
		if t < 0.0 or t > 1.0:
			continue
		if t < best_t:
			best_t = t
			best = i
	return Vector2(float(best), best_t)


## Drops every world-space cache (tests that move bodies inside one physics frame call it).
static func refresh_all() -> void:
	_list_frame = -1
	for s in all:
		s._cache_frame = -1


static func _build_list(frame: int) -> void:
	_list_frame = frame
	_l_sh.clear()
	_l_c.clear()
	_l_r2.clear()
	_l_team.clear()
	_l_inv.clear()
	_l_semi.clear()
	var mn := Vector3(INF, INF, INF)
	var mx := Vector3(-INF, -INF, -INF)
	for s in all:
		if not s._in_list():
			continue
		s._refresh(frame)
		_l_sh.append(s)
		_l_c.append(s._cw)
		_l_r2.append(s._r2)
		_l_team.append(s._team)
		var tb := s._basis.orthonormalized().inverse().transposed()   # rows of the inverse
		_l_inv.append(tb.x)
		_l_inv.append(tb.y)
		_l_inv.append(tb.z)
		_l_semi.append(s._semi)
		var r := sqrt(s._r2)
		mn = mn.min(s._cw - Vector3(r, r, r))
		mx = mx.max(s._cw + Vector3(r, r, r))
	_l_min = mn
	_l_max = mx


# --- inspector (docs/plan-day-inspector.md) ---
## While set, an UP bubble is drawn all the time (never faded out, never put to sleep); DOWN keeps its collapse look.
static var always_visible := false


static func set_always_visible(tree: SceneTree, on: bool) -> void:
	always_visible = on
	for n: Node in tree.get_nodes_in_group("shield_systems"):
		var s := n as ShieldSystem
		if s == null or s.state == State.NONE:
			continue
		s.set_process(true)
		s.set_physics_process(true)
		s._ensure_mesh()
		s._apply_visibility()


func _ready() -> void:
	add_to_group("shield_systems")
# --- end inspector ---


func _enter_tree() -> void:
	_list_frame = -1
	if not all.has(self):
		all.append(self)


func _exit_tree() -> void:
	all.erase(self)
	_list_frame = -1


func _physics_process(delta: float) -> void:
	tick(delta)


func _process(delta: float) -> void:
	_frac += delta
	if _mat == null or not _mesh.visible:
		return
	_mat.set_shader_parameter("now", _clock + minf(_frac, 0.05))
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam != null:
		var ins := contains(cam.global_position)
		if ins != _inside:
			_inside = ins
			_mat.set_shader_parameter("inside", 1.0 if ins else 0.0)


func fraction() -> float:
	return clampf(value / capacity, 0.0, 1.0) if capacity > 0.0 else 0.0


func is_up() -> bool:
	return state == State.UP


## Seconds until a collapsed bubble rises again, 0 when it is not down.
func down_left() -> float:
	return _down_left if state == State.DOWN else 0.0


## True while the mesh is shown (idle bubbles are hidden).
func bubble_visible() -> bool:
	return _mesh != null and _mesh.visible


## Number of ripples still running (up to four are kept).
func ripple_count() -> int:
	var n := 0
	for r in _rip:
		if r.w >= 0.0 and _clock - r.w < 1.3:
			n += 1
	return n


## Semi-axes of the ellipsoid (body-local metres) and its centre; tests and the HUD read them.
func semi_axes() -> Vector3:
	return _semi


func centre_local() -> Vector3:
	return _centre


func contains(world_p: Vector3) -> bool:
	if state == State.NONE or not _shape_valid or body == null or not is_inside_tree():
		return false
	var l := (body.to_local(world_p) - _centre) / _semi
	return l.length_squared() <= 1.0


## True when `world_p` is inside now and was outside the moving bubble one physics tick ago.
func swept_over(world_p: Vector3) -> bool:
	if not contains(world_p):
		return false
	return not contains(world_p + body.linear_velocity / float(Engine.physics_ticks_per_second))


## True when a shot coming from `world_p` started under the bubble, so the bubble does not take it.
func holds(world_p: Vector3) -> bool:
	return contains(world_p) and not swept_over(world_p)


## Entry parameter t in [0,1] of the segment into the bubble, or -1 (also when it starts inside).
func segment_entry(from: Vector3, to: Vector3) -> float:
	if state == State.NONE or not _shape_valid or body == null or not is_inside_tree():
		return -1.0
	_refresh(Engine.get_physics_frames())
	return CombatMath.segment_ellipsoid(from, to, _cw, _basis, _semi)


## Takes `amount` of `dtype` damage; returns the nominal amount that passes through (the overflow of a
## breaking hit, everything while the bubble is down, empty or the damage passes shields like a ram).
func absorb(amount: float, dtype: int, world_pos: Vector3) -> float:
	if state != State.UP or amount <= 0.0:
		return amount
	var m := Damage.mult(dtype, Damage.Layer.SHIELD)
	if m <= 0.0:
		return amount
	if value <= EMPTY:
		# Risen from 0 and not yet recharged: nothing to give, no second collapse, and the hit does not
		# hold the regeneration back (first_hit skips such a bubble, so the shot reaches the hull).
		return amount
	_since_hit = 0.0
	var drain := amount * m
	_ripple(world_pos, clampf(drain / maxf(capacity * 0.04, 1.0), 0.45, 1.0))
	_vis_left = Tuning.g().shield_visible_s
	if drain < value:
		value -= drain
		_wake()
		return 0.0
	var left := (drain - value) / m
	value = 0.0
	_collapse_now()
	return left


## Factor on the summed capacity and regeneration of `n` generators: n^-STACK_EXP, 1 for 0 or 1.
static func stack_factor(n: int) -> float:
	return 1.0 if n <= 1 else pow(float(n), -STACK_EXP)


## Recomputes capacity, regeneration and the ellipsoid from the generators in the grid. A call from outside
## (`shield_scale` changed) charges along with the capacity.
func rescan() -> void:
	_rescan(true)


## A build edit never adds charge: taking a generator out and putting it back is no refill.
func _on_cells_edited() -> void:
	_rescan(false)


func _rescan(charge: bool) -> void:
	_update_stats(charge)
	if capacity > 0.0:
		# Build edits: the chunk meshes are not rebuilt yet (async meshing), so measure the grid itself.
		_update_shape(true)


func _on_voxels_changed() -> void:
	var generators: Array[int] = []
	for sd in Weapons.shields():
		generators.append(Blocks.id_by_name(sd.block_name))
	if body.lost_any(generators):
		_update_stats(false)
	if capacity > 0.0:
		# Damage removes cells every tick under fire: the shape follows once a second, not per tick.
		_shape_dirty = true
		_wake()


## One physics step of the state machine (also called directly by tests).
func tick(delta: float) -> void:
	if state == State.NONE:
		_apply_visibility()
		set_physics_process(false)
		return
	_clock += delta
	_frac = 0.0
	_since_hit += delta
	_shape_age += delta
	if _vis_left > 0.0:
		_vis_left -= delta
	if _shape_dirty and _shape_age >= SHAPE_INTERVAL:
		_update_shape()
	if state == State.DOWN:
		_down_left -= delta
		if _down_left <= 0.0:
			_down_left = 0.0
			state = State.UP
			_list_frame = -1
			value = 0.0
			_since_hit = _delay
			restored.emit()
	elif _since_hit >= _delay and value < capacity:
		value = minf(capacity, value + _regen * delta)
	if _recharging and state == State.UP and value >= capacity - 0.01:
		_recharging = false
	_apply_visibility()
	if state == State.UP and value >= capacity - 0.01 and _vis_left <= 0.0 and not _shape_dirty and not always_visible:
		set_physics_process(false)
		set_process(false)


func _wake() -> void:
	set_physics_process(true)
	set_process(true)


func _collapse_now() -> void:
	state = State.DOWN
	_list_frame = -1
	_down_left = _collapse
	_recharging = true
	_pop_t0 = _clock
	if _mat != null:
		_mat.set_shader_parameter("pop_t0", _pop_t0)
	_vis_left = maxf(_vis_left, Tuning.g().shield_visible_s)
	_wake()
	collapsed.emit()
	_apply_visibility()


func _update_stats(charge: bool) -> void:
	var cap := 0.0
	var reg := 0.0
	var delay := 0.0
	var coll := 0.0
	var g := body.grid if body != null else null
	var gens := 0
	if g != null:
		var mult := Tuning.g().shield_mult
		for sd in Weapons.shields():
			var n := g.count_of(Blocks.id_by_name(sd.block_name))
			if n == 0:
				continue
			gens += n
			var kit := body.faction
			cap += float(n) * sd.capacity * Weapons.flavour_mult("shield", "capacity", kit) * mult
			reg += float(n) * sd.regen * Weapons.flavour_mult("shield", "regen", kit) * mult
			delay = maxf(delay, sd.delay_s * Weapons.flavour_mult("shield", "delay_s", kit))
			coll = maxf(coll, sd.collapse_s * Weapons.flavour_mult("shield", "collapse_s", kit))
		if not g.items.is_empty():
			var kit := body.faction
			var plain := {}   # shield def -> generators of it without an item
			for sd in Weapons.shields():
				plain[sd] = g.count_of(Blocks.id_by_name(sd.block_name))
			delay = 0.0
			for c: Vector3i in g.items:
				var sd := Weapons.shield_def(g.get_at(c.x, c.y, c.z))
				if sd == null:
					continue
				plain[sd] = (plain[sd] as int) - 1
				var mod := Items.derive(g.items[c] as String)
				cap += sd.capacity * Weapons.flavour_mult("shield", "capacity", kit) * mult * (mod.mult("capacity") - 1.0)
				reg += sd.regen * Weapons.flavour_mult("shield", "regen", kit) * mult * (mod.mult("regen") - 1.0)
				delay = maxf(delay, sd.delay_s * Weapons.flavour_mult("shield", "delay_s", kit) * mod.mult("delay_s"))
			# The shortest delay an item gives counts only when no other generator makes the shield wait longer.
			for sd: ShieldDef in plain:
				if (plain[sd] as int) > 0:
					delay = maxf(delay, sd.delay_s * Weapons.flavour_mult("shield", "delay_s", kit))
	# Diminishing returns: the sum of n generators is scaled by n^-STACK_EXP (n = 1 unchanged; 4 generators give
	# 2x the capacity and 2x the regeneration of one, not 4x and 4x: durability grew with n^2 before).
	var stack := stack_factor(gens) * (body.shield_scale if body != null else 1.0)
	cap *= stack
	reg *= stack
	var old := capacity
	var listed := _in_list()
	capacity = cap
	_regen = reg
	if cap > 0.0:
		_delay = delay
		_collapse = coll
	if cap <= 0.0:
		if listed:
			_list_frame = -1
		if state != State.NONE:
			_kept = value
		state = State.NONE
		value = 0.0   # `_down_left` and `_recharging` stay: a collapsed bubble is still collapsed afterwards
		_vis_left = 0.0
		_shape_valid = false
		_apply_visibility()
		set_physics_process(false)
		set_process(false)
		return
	if state == State.NONE:
		if not _built:
			_built = true
			state = State.UP
			value = cap
			_since_hit = _delay
		elif _down_left > 0.0:
			state = State.DOWN
		else:
			state = State.UP
			value = minf(_kept, cap)
		_wake()
	elif state == State.UP:
		if charge and cap > old:
			value += cap - old
		value = minf(value, cap)
		if value < cap:
			_wake()
	# Every hull hit comes through here: the bubble list is only built again when this one joins or leaves it.
	if _in_list() != listed:
		_list_frame = -1


## Whether `_build_list` takes this bubble.
func _in_list() -> bool:
	return state == State.UP and _shape_valid and value > EMPTY


## Ellipsoid around the occupied cells: half extents x `shield_scale` + `shield_margin_m`.
func _update_shape(from_grid := false) -> void:
	_shape_dirty = false
	_shape_age = 0.0
	var mn := Vector3(INF, INF, INF)
	var mx := Vector3(-INF, -INF, -INF)
	if from_grid and body.grid != null:
		var gb := _grid_bounds(body.grid)
		if gb.size.x > 0.0:
			mn = body.origin_offset + gb.position * body.voxel_size
			mx = body.origin_offset + gb.end * body.voxel_size
	if mn.x == INF:
		for mi in body.chunk_meshes():
			if mi.mesh == null:
				continue
			var bb := mi.get_aabb()
			mn = mn.min(bb.position + mi.position)
			mx = mx.max(bb.end + mi.position)
	if mn.x == INF:
		var g := body.grid
		mn = body.origin_offset
		mx = body.origin_offset + Vector3(g.sx, g.sy, g.sz) * body.voxel_size
	var tg := Tuning.g()
	_centre = (mn + mx) * 0.5
	_semi = (mx - mn) * 0.5 * tg.shield_scale + Vector3.ONE * tg.shield_margin_m
	_shape_valid = true
	position = _centre
	_cache_frame = -1
	_list_frame = -1
	_ensure_mesh()
	_mesh.scale = _semi


## Occupied cell bounds in cell units (size zero when the grid is empty).
static func _grid_bounds(g: VoxelGrid) -> AABB:
	if NativeCore.enabled():
		var r: Variant = NativeCore.grid_bounds(g)
		if r is PackedInt32Array:
			return _bounds_aabb(r as PackedInt32Array)
	return _grid_bounds_gd(g)


static func _bounds_aabb(r: PackedInt32Array) -> AABB:
	if r.is_empty():
		return AABB()
	var lo := Vector3(r[0], r[1], r[2])
	return AABB(lo, Vector3(r[3], r[4], r[5]) - lo + Vector3.ONE)


## GDScript twin of `VoxelCore.grid_bounds` (reference and fallback).
static func _grid_bounds_gd(g: VoxelGrid) -> AABB:
	var lo := Vector3i(g.sx, g.sy, g.sz)
	var hi := Vector3i(-1, -1, -1)
	var cells := g.cells
	for z in g.sz:
		for y in g.sy:
			var base := g.index(0, y, z)
			for x in g.sx:
				if cells[base + x] != 0:
					lo = Vector3i(mini(lo.x, x), mini(lo.y, y), mini(lo.z, z))
					hi = Vector3i(maxi(hi.x, x), maxi(hi.y, y), maxi(hi.z, z))
	if hi.x < 0:
		return AABB()
	return AABB(Vector3(lo), Vector3(hi - lo + Vector3i.ONE))


func _refresh(frame: int) -> void:
	_cache_frame = frame
	_cw = body.to_global(_centre)
	_basis = body.global_basis
	var m := maxf(_semi.x, maxf(_semi.y, _semi.z))
	_r2 = m * m
	_team = Combat.team_of(body)
	if _team < 0 and "team" in body:
		# Stations are VoxelBodies with their own `team` that Combat.team_of does not read.
		_team = body.get("team") as int


func _ensure_mesh() -> void:
	if _mesh != null:
		return
	if _shared_mesh == null:
		_shared_mesh = SphereMesh.new()
		_shared_mesh.radius = 1.0
		_shared_mesh.height = 2.0
		_shared_mesh.radial_segments = 40
		_shared_mesh.rings = 20
	_mesh = MeshInstance3D.new()
	_mesh.name = "Bubble"
	_mesh.mesh = _shared_mesh
	_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mesh.visible = false
	_mat = ShaderMaterial.new()
	_mat.shader = SHADER
	_rip.resize(RIPPLES)
	for i in RIPPLES:
		_rip[i] = Vector4(0.0, 1.0, 0.0, -1.0)
	_mat.set_shader_parameter("rip", _rip)
	_mat.set_shader_parameter("rip_s", _rip_s)
	_mat.set_shader_parameter("pop_t0", _pop_t0)
	_mesh.material_override = _mat
	add_child(_mesh)


func _ripple(world_pos: Vector3, strength: float) -> void:
	if not _shape_valid:
		return
	_ensure_mesh()
	var dir := ((body.to_local(world_pos) - _centre) / _semi).normalized()
	_rip[_rip_next] = Vector4(dir.x, dir.y, dir.z, _clock)
	_rip_s[_rip_next] = strength
	_rip_next = (_rip_next + 1) % RIPPLES
	_mat.set_shader_parameter("rip", _rip)
	_mat.set_shader_parameter("rip_s", _rip_s)


## Idle bubbles are hidden; shown `shield_visible_s` after a hit, while collapsed and while recharging.
func _apply_visibility() -> void:
	if _mesh == null:
		return
	var g := 0.0
	if state == State.NONE:
		g = 0.0
	elif state == State.DOWN:
		g = 0.0 if always_visible else 0.85
	elif always_visible:
		# Overlay on: steady glow, a hit flashes up to full and fades back to the steady level.
		g = 0.6
		if _vis_left > 0.0:
			var f := clampf(_vis_left / FADE_S, 0.0, 1.0) if _vis_left < FADE_S else 1.0
			g = lerpf(0.6, 1.0, f)
	elif _vis_left > 0.0:
		g = clampf(_vis_left / FADE_S, 0.0, 1.0) if _vis_left < FADE_S else 1.0
	elif _recharging:
		g = 0.45
	_mesh.visible = g > 0.0
	if _mesh.visible:
		_mat.set_shader_parameter("glow", g)
		_mat.set_shader_parameter("level", fraction())
		_mat.set_shader_parameter("down", 1.0 if state == State.DOWN else 0.0)
