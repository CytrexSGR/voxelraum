class_name RigFx
extends Node3D
## What a mining rig looks like at work (docs/plan-sandbox-5-outposts.md): a glow on its head and a thin beam to the
## nearest rock it can see. Only a show: it takes nothing from the rock. A child of the station node, so a station that
## is away runs nothing; near or far, digging or full and the rock are looked at twice a second.

## The camera is closer than this (m), else the rig shows nothing.
const NEAR_M := 1500.0
## A rock further than this from a rig gets no beam.
const BEAM_M := 800.0
const RECHECK_S := 0.5
## The rocks tried, nearest first, when the station stands between a rig and the nearer ones.
const TRIES := 6
const COLOR := Color(1.5, 0.8, 0.2, 0.5)
const LIGHT_COLOR := Color(1.0, 0.65, 0.25)
## Cells of the rig: its head, and the free cell above it where the beam leaves.
const HEAD := Vector3i(0, 9, 0)
const MUZZLE := Vector3i(0, 10, 0)

var station: Station

var _heads: Array[MeshInstance3D] = []   # one glow per working rig
var _beams: Array[MeshInstance3D] = []
var _lights: Array[OmniLight3D] = []
var _ends: Array[Vector3] = []           # where a beam ends (world); Vector3.INF: no rock
var _on := false
var _wait := 0.0
var _clock := 0.0
var _mat: Material


func bind(st: Station) -> void:
	station = st
	_mat = Fx.beam_material(COLOR)
	station.factory_changed.connect(_on_changed)
	_on_changed()


## The rigs glow: the camera is near and they dig.
func lit() -> bool:
	return _on


func beam_count() -> int:
	var n := 0
	for b in _beams:
		n += 1 if b.visible else 0
	return n


## Where the beam of rig `i` ends (world), Vector3.INF without one.
func beam_end(i: int) -> Vector3:
	return _ends[i] if i < _ends.size() else Vector3.INF


func _on_changed() -> void:
	_wait = 0.0
	var some := not station.rig_cells.is_empty()
	if not some:
		_show(0)
	set_process(some)


func _process(delta: float) -> void:
	_wait -= delta
	if _wait <= 0.0:
		_wait = RECHECK_S
		recheck()
	if _on:
		_clock += delta
		_draw()


## Looks at what changes slowly: is the camera near, do the rigs dig, which rock does each see.
func recheck() -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var n := mini(station.rig_cells.size(), MiningRig.USEFUL)
	if cam == null or n == 0 or not _digs() or cam.global_position.distance_to(station.global_position) > NEAR_M:
		_show(0)
		return
	_show(n)
	for i in n:
		_ends[i] = _rock_point(station.rig_cells[i])
	_draw()


func _digs() -> bool:
	if not station.is_alive():
		return false
	for item: String in station.rig_field:
		if station.amount(item) < MiningRig._cap(station) - 0.001:
			return true
	return false


func _cell(anchor_cell: Vector3i, offset: Vector3i) -> Vector3:
	var g := station.grid
	return station.cell_center_world(anchor_cell + Modules.rotate(g.rot[g.index(anchor_cell.x, anchor_cell.y, anchor_cell.z)], offset))


## The first contact of a line from the rig to the nearest rock that the station does not stand in front of.
func _rock_point(c: Vector3i) -> Vector3:
	var space := station.get_parent() as SystemSpace
	if space == null:
		return Vector3.INF
	var from := _cell(c, MUZZLE)
	var near: Array[VoxelBody] = []
	for v: Variant in space.rocks:
		if is_instance_valid(v) and (v as VoxelBody).is_inside_tree() and (v as VoxelBody).com_world().distance_to(from) <= BEAM_M:
			near.append(v as VoxelBody)
	near.sort_custom(func(a: VoxelBody, b: VoxelBody) -> bool:
		return a.com_world().distance_squared_to(from) < b.com_world().distance_squared_to(from))
	var none: Array[RID] = []
	for rock: VoxelBody in near.slice(0, TRIES):
		var hit := BeamCast.sweep(get_world_3d(), from, rock.com_world(), 0.2, none)
		if hit.is_empty():
			return rock.com_world()   # a hollow middle: nothing is in the way
		if hit["collider"] != station:
			return hit["position"] as Vector3
	return Vector3.INF


## Glow, light and beam for `n` rigs, none when 0.
func _show(n: int) -> void:
	_on = n > 0
	while _heads.size() < n:
		var head := Fx.make_beam()   # a unit box, here the glow around the head
		head.material_override = _mat
		add_child(head)
		_heads.append(head)
		var beam := Fx.make_beam()
		beam.material_override = _mat
		beam.top_level = true
		add_child(beam)
		_beams.append(beam)
		var light := OmniLight3D.new()
		light.light_color = LIGHT_COLOR
		light.omni_range = 14.0
		light.shadow_enabled = false
		add_child(light)
		_lights.append(light)
		_ends.append(Vector3.INF)
	for i in _heads.size():
		_heads[i].visible = i < n
		_lights[i].visible = i < n
		if i >= n:
			_beams[i].visible = false
			_ends[i] = Vector3.INF


func _draw() -> void:
	var cam := get_viewport().get_camera_3d()
	var pulse := 1.0 + 0.2 * sin(_clock * 9.0)
	for i in mini(_heads.size(), station.rig_cells.size()):
		if not _heads[i].visible:
			continue
		var c := station.rig_cells[i]
		var head := _cell(c, HEAD)
		_heads[i].global_transform = Transform3D(station.global_basis.scaled_local(Vector3.ONE * station.voxel_size * 0.9 * pulse), head)
		_lights[i].global_position = _cell(c, MUZZLE)
		_lights[i].light_energy = 2.5 * pulse
		if _ends[i] == Vector3.INF:
			_beams[i].visible = false
			continue
		var from := _cell(c, MUZZLE)
		# Thinner next to the camera; wider far off, so the beam does not vanish into single pixels.
		var far := cam.global_position.distance_to(from) if cam != null else 50.0
		Fx.place_beam(_beams[i], from, _ends[i], clampf(far / 600.0, 0.06, 0.45) * pulse)
