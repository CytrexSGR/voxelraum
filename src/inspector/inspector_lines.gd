class_name InspectorLines
extends MeshInstance3D
## 3D lines of the inspector: weapon range circles of the selection (Ranges) and who attacks whom (Targets).
## Rebuilt at most 20 times a second from real time, so it also follows while the tree is paused.

const SEGMENTS := 48
const INTERVAL_US := 50000
const COL_G1 := Color(1.0, 0.45, 0.25)
const COL_G2 := Color(1.0, 0.85, 0.3)
const COL_TURRET := Color(0.4, 1.0, 0.6)

var ctx: InspectorContext
var ranges_on := false
var targets_on := false

var _im := ImmediateMesh.new()
var _last_us := 0


func _ready() -> void:
	top_level = true
	global_transform = Transform3D.IDENTITY
	mesh = _im
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	process_mode = Node.PROCESS_MODE_ALWAYS
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.vertex_color_use_as_albedo = true
	m.no_depth_test = true
	m.render_priority = 10
	material_override = m
	extra_cull_margin = 16384.0


func _process(_delta: float) -> void:
	var now := Time.get_ticks_usec()
	if now - _last_us < INTERVAL_US:
		return
	_last_us = now
	rebuild()


## Vertices of the last rebuild (tests).
var last_vertex_count := 0
var _buf := PackedVector3Array()
var _cols := PackedColorArray()


func rebuild() -> void:
	_im.clear_surfaces()
	last_vertex_count = 0
	if not (ranges_on or targets_on) or ctx == null:
		return
	_buf.clear()
	_cols.clear()
	if ranges_on:
		_add_ranges(ctx.selection)
	if targets_on:
		_add_targets()
	last_vertex_count = _buf.size()
	if last_vertex_count == 0:
		return
	_im.surface_begin(Mesh.PRIMITIVE_LINES)
	for i in _buf.size():
		_im.surface_set_color(_cols[i])
		_im.surface_add_vertex(_buf[i])
	_im.surface_end()


func _line(a: Vector3, b: Vector3, c: Color) -> void:
	_buf.append(a)
	_buf.append(b)
	_cols.append(c)
	_cols.append(c)


func _circle(centre: Vector3, radius: float, basis: Basis, c: Color) -> void:
	var prev := centre + basis * Vector3(radius, 0, 0)
	for i in range(1, SEGMENTS + 1):
		var a := TAU * float(i) / float(SEGMENTS)
		var p := centre + basis * Vector3(cos(a) * radius, sin(a) * radius, 0)
		_line(prev, p, c)
		prev = p


## Three great circles (one per plane).
func _sphere(centre: Vector3, radius: float, c: Color) -> void:
	if radius <= 0.5:
		return
	_circle(centre, radius, Basis.IDENTITY, c)
	_circle(centre, radius, Basis(Vector3.UP, PI * 0.5), c)
	_circle(centre, radius, Basis(Vector3.RIGHT, PI * 0.5), c)


func _add_ranges(b: VoxelBody) -> void:
	if b == null or not is_instance_valid(b):
		return
	var centre := b.com_world()
	var s := b as Ship
	if s != null and s.weapons != null and is_instance_valid(s.weapons):
		_sphere(centre, s.weapons.max_range(1), COL_G1)
		_sphere(centre, s.weapons.max_range(2), COL_G2)
	var ts := InspectorStage._turret_system_of(b)
	if ts != null and is_instance_valid(ts):
		var best := 0.0
		for id in ts.weapon_ids:
			var d := Weapons.get_def(id)
			if d != null:
				best = maxf(best, d.range_m)
		_sphere(centre, best, COL_TURRET)


func _add_targets() -> void:
	for b in ctx.bodies():
		var s := b as Ship
		if s == null or not s.alive:
			continue
		var t := _target_of(s)
		if t == null or not is_instance_valid(t) or t.grid == null:
			continue
		_line(s.com_world(), t.com_world(), _colour_of(s))


func _target_of(s: Ship) -> VoxelBody:
	var p := s.get_node_or_null("NpcPilot") as NpcPilot
	if p != null and p.battle_target != null and is_instance_valid(p.battle_target):
		return p.battle_target
	if ctx.main != null and is_instance_valid(ctx.main):
		for root: Node in [ctx.main.system, ctx.main.raid]:
			if root == null:
				continue
			for c in root.get_children():
				var ai := c as PirateAI
				if ai != null and ai.ship == s and ai.current != null and is_instance_valid(ai.current):
					return ai.current
	return null


func _colour_of(s: Ship) -> Color:
	var f := Factions.get_def(s.faction_id) if s.faction_id != "" else null
	if f != null:
		return f.map_colour
	return Color(1.0, 0.3, 0.3)
