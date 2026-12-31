class_name FactoryFx
extends Node3D
## Visible work of the producer modules (docs/plan-economy.md, Decision 8, rule MP10): one status lamp per module (a thin
## emissive band along its top front rim, one shared `ShaderMaterial`, `state_col` and `pulse_hz` as instance
## uniforms) and a capped set of particle emitters on the running ones. A child of the station node; the voxel mesh is
## never touched, so a state change is one instance-uniform write per lamp, never a remesh.
##
## Refresh happens when `Station.factory_changed` fires (batch rhythm, edits, settings), applied once on the next frame,
## never every frame. The nearest-first choice of emitters is re-checked once a second, and only while more modules run
## than the cap allows.

const LAMP_SHADER: Shader = preload("res://src/station/factory_lamp.gdshader")
const LAMP_THICK := 0.22   # cells
const LAMP_DEPTH := 0.30   # cells, across the rim
const LAMP_LEN := 0.92     # share of the module width
const BOOST := 2.6
const NEAR_RECHECK_S := 1.0

var station: Station
## Instance-uniform writes since creation (tests: a state change costs exactly one write per lamp that changed).
var writes := 0
## Build mode "Production view": lamps brighter.
var boost := false:
	set(v):
		boost = v
		if _mat != null:
			_mat.set_shader_parameter("boost", BOOST if v else 1.0)

var _lamps: Dictionary = {}       # anchor cell -> MeshInstance3D
var _lamp_key: Dictionary = {}    # anchor cell -> state key last written
var _parts: Dictionary = {}       # anchor cell -> GPUParticles3D
var _rev := -1
var _dirty := true
var _capped := false
var _near_t := 0.0
var _mat: ShaderMaterial
var _quad: QuadMesh
var _pmats: Dictionary = {}       # main output item -> ParticleProcessMaterial
var _pdraw: StandardMaterial3D


func bind(st: Station) -> void:
	station = st
	_mat = ShaderMaterial.new()
	_mat.shader = LAMP_SHADER
	_mat.set_shader_parameter("boost", 1.0)
	station.factory_changed.connect(_on_changed)
	_dirty = true
	set_process(true)


func lamp_count() -> int:
	return _lamps.size()


func particle_count() -> int:
	return _parts.size()


func lamp_of(cell: Vector3i) -> MeshInstance3D:
	return _lamps.get(cell) as MeshInstance3D


func particles_of(cell: Vector3i) -> GPUParticles3D:
	return _parts.get(cell) as GPUParticles3D


func _on_changed() -> void:
	_dirty = true
	set_process(true)


func _process(delta: float) -> void:
	if _dirty:
		refresh()
	if _capped:
		_near_t += delta
		if _near_t >= NEAR_RECHECK_S:
			_near_t = 0.0
			_update_particles(_states())
	else:
		set_process(false)


## Applies the station's module states: lays the lamps out again when the producers changed, writes the instance
## uniform of every lamp whose state changed, starts and stops emitters.
func refresh() -> void:
	_dirty = false
	if station == null or station.grid == null:
		return
	if station.layout_rev != _rev:
		_rev = station.layout_rev
		_layout()
	var states := _states()
	for st in states:
		var c := st["anchor"] as Vector3i
		var lamp := _lamps.get(c) as MeshInstance3D
		if lamp == null:
			continue
		var key := _key(st)
		if _lamp_key.get(c, "") != key:
			_lamp_key[c] = key
			_write(lamp, st)
	_update_particles(states)


## The module states, with the assemblers that have a workshop job on their bench shown as running.
func _states() -> Array[Dictionary]:
	var states := station.module_states()
	var busy := mini(station.workshop.jobs.size(), station.workshop.benches())
	for st in states:
		if busy <= 0:
			break
		if st["block"] == Blocks.ASSEMBLER:
			busy -= 1
			if st["state"] != "running":
				st["state"] = "running"
				st["recipe"] = "workshop"
	return states


func _key(st: Dictionary) -> String:
	var s := st["state"] as String
	return s + (st["recipe"] as String) if s == "running" else s


func _write(lamp: MeshInstance3D, st: Dictionary) -> void:
	var col := Roles.FACTORY_OFF_COL
	var hz := 0.0
	match st["state"] as String:
		"running":
			col = Roles.FACTORY_RUN_COL.get(st["recipe"], Roles.FACTORY_RUN_DEFAULT) as Color
			hz = Roles.FACTORY_PULSE_HZ
		"waiting":
			col = Roles.FACTORY_WAIT_COL
		"full":
			col = Roles.FACTORY_FULL_COL
	lamp.set_instance_shader_parameter("state_col", Vector3(col.r, col.g, col.b))
	lamp.set_instance_shader_parameter("pulse_hz", hz)
	writes += 1


# --- lamps -----------------------------------------------------------------------------------

## One lamp per producer module, at most `factory_lamp_max`; lamps of modules that are gone are freed.
func _layout() -> void:
	var want: Dictionary = {}
	var cap := Tuning.g().factory_lamp_max
	for id in Economy.producers():
		for c in station.producer_anchors(id):
			if want.size() >= cap:
				break
			want[c] = id
	for c: Vector3i in _lamps.keys():
		if not want.has(c):
			(_lamps[c] as MeshInstance3D).queue_free()
			_lamps.erase(c)
			_lamp_key.erase(c)
	for c: Vector3i in want:
		var lamp := _lamps.get(c) as MeshInstance3D
		if lamp == null:
			lamp = MeshInstance3D.new()
			lamp.name = "Lamp_%d_%d_%d" % [c.x, c.y, c.z]
			lamp.mesh = BoxMesh.new()
			lamp.material_override = _mat
			lamp.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(lamp)
			_lamps[c] = lamp
			_lamp_key.erase(c)   # a new lamp gets its state written
		_place(lamp, c, want[c] as int)


## Module frame in body axes: {"centre": local position of the box centre, "half": half extents (m), "up": Vector3i,
## "front": Vector3i}.
func _frame(c: Vector3i, id: int) -> Dictionary:
	var g := station.grid
	var rot := g.rot[g.index(c.x, c.y, c.z)] as int
	var mn := Vector3i(1 << 20, 1 << 20, 1 << 20)
	var mx := Vector3i(-(1 << 20), -(1 << 20), -(1 << 20))
	for o in Modules.footprint(id, rot):
		mn = mn.min(o)
		mx = mx.max(o)
	var vs := station.voxel_size
	var base := station.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * vs
	return {"centre": base + Vector3(mn + mx) * 0.5 * vs, "half": Vector3(mx - mn + Vector3i.ONE) * 0.5 * vs,
		"up": Modules.rotate(rot, Vector3i.UP), "front": Modules.rotate(rot, Vector3i(0, 0, -1))}


func _axis(v: Vector3i) -> int:
	return 0 if v.x != 0 else (1 if v.y != 0 else 2)


func _place(lamp: MeshInstance3D, c: Vector3i, id: int) -> void:
	var f := _frame(c, id)
	var vs := station.voxel_size
	var up := f["up"] as Vector3i
	var front := f["front"] as Vector3i
	var half := f["half"] as Vector3
	var a := _axis(up)
	var cc := _axis(front)
	var b := 3 - a - cc
	var size := Vector3.ZERO
	size[a] = LAMP_THICK * vs
	size[cc] = LAMP_DEPTH * vs
	size[b] = half[b] * 2.0 * LAMP_LEN
	var pos := f["centre"] as Vector3
	pos += Vector3(up) * (half[a] + size[a] * 0.5)
	pos += Vector3(front) * (half[cc] - size[cc] * 0.5 - 0.02 * vs)
	(lamp.mesh as BoxMesh).size = size
	lamp.position = pos


# --- particles -------------------------------------------------------------------------------

func _update_particles(states: Array[Dictionary]) -> void:
	var running: Array[Dictionary] = []
	for st in states:
		if st["state"] == "running":
			running.append(st)
	var cap := Tuning.g().factory_fx_max
	_capped = running.size() > cap
	if _capped:
		var cam := get_viewport().get_camera_3d() if is_inside_tree() and get_viewport() != null else null
		var from := cam.global_position if cam != null else Vector3.ZERO
		var dist: Dictionary = {}
		for st in running:
			var c := st["anchor"] as Vector3i
			var centre := _frame(c, st["block"] as int)["centre"] as Vector3
			dist[c] = station.to_global(centre).distance_squared_to(from) if is_inside_tree() else 0.0
		running.sort_custom(func(x: Dictionary, y: Dictionary) -> bool:
			return (dist[x["anchor"]] as float) < (dist[y["anchor"]] as float))
		running = running.slice(0, cap)
		set_process(true)
	var keep: Dictionary = {}
	for st in running:
		var c := st["anchor"] as Vector3i
		keep[c] = true
		var p := _parts.get(c) as GPUParticles3D
		if p == null:
			p = _make_particles(c, st)
			_parts[c] = p
		elif (p.get_meta("recipe") as String) != (st["recipe"] as String):
			p.process_material = _pmat(st["recipe"] as String)
			p.set_meta("recipe", st["recipe"])
	for c: Vector3i in _parts.keys():
		if not keep.has(c):
			(_parts[c] as GPUParticles3D).queue_free()
			_parts.erase(c)


func _make_particles(c: Vector3i, st: Dictionary) -> GPUParticles3D:
	if _quad == null:
		_quad = QuadMesh.new()
		_quad.size = Vector2(0.16, 0.16)
		_pdraw = StandardMaterial3D.new()
		_pdraw.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_pdraw.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
		_pdraw.vertex_color_use_as_albedo = true
		_pdraw.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		_quad.material = _pdraw
	var f := _frame(c, st["block"] as int)
	var up := f["up"] as Vector3i
	var half := f["half"] as Vector3
	var p := GPUParticles3D.new()
	p.name = "Fx_%d_%d_%d" % [c.x, c.y, c.z]
	p.amount = 10
	p.lifetime = 1.8
	p.local_coords = true
	p.draw_pass_1 = _quad
	p.process_material = _pmat(st["recipe"] as String)
	p.set_meta("recipe", st["recipe"])
	p.visibility_aabb = AABB(-half * 2.0 - Vector3.ONE * 3.0, half * 4.0 + Vector3.ONE * 6.0)
	p.position = (f["centre"] as Vector3) + Vector3(up) * (half[_axis(up)] + 0.3 * station.voxel_size)
	p.basis = Basis(Quaternion(Vector3.UP, Vector3(up)))
	add_child(p)
	return p


func _pmat(item: String) -> ParticleProcessMaterial:
	if _pmats.has(item):
		return _pmats[item] as ParticleProcessMaterial
	var m := ParticleProcessMaterial.new()
	var col := Roles.FACTORY_RUN_COL.get(item, Roles.FACTORY_RUN_DEFAULT) as Color
	m.color = Color(col.r, col.g, col.b, 0.8)
	m.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	m.emission_box_extents = Vector3(0.9, 0.05, 0.9)
	m.direction = Vector3.UP
	m.spread = 25.0
	m.initial_velocity_min = 0.4
	m.initial_velocity_max = 0.9
	m.gravity = Vector3.ZERO
	m.scale_min = 0.5
	m.scale_max = 1.0
	_pmats[item] = m
	return m
