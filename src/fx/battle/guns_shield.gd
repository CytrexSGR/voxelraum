extends "res://src/fx/battle/guns_effect.gd"
## The shield of one craft: one ellipsoid that holds up to eight hits and goes away when the last has faded.

const SHADER := preload("res://src/fx/battle/guns_shield.gdshader")
const HITS := 8

var craft: Node3D = null
var radii := Vector3.ONE * 10.0
var centre := Vector3.ZERO
var mesh: MeshInstance3D = null

var _mat: ShaderMaterial = null
var _hits := PackedVector4Array()
var _tints := PackedVector3Array()
var _next := 0
var _left := 0.0


func start(sphere: Mesh) -> void:
	mesh = MeshInstance3D.new()
	mesh.mesh = sphere
	_mat = ShaderMaterial.new()
	_mat.shader = SHADER
	_mat.render_priority = 4
	mesh.material_override = _mat
	mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mesh.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	craft.add_child(mesh)
	mesh.position = centre
	mesh.scale = radii
	_hits.resize(HITS)
	_tints.resize(HITS)
	for i in HITS:
		_hits[i] = Vector4(0.0, 0.0, 0.0, -1.0)
	var low := minf(radii.x, minf(radii.y, radii.z))
	var mid := (radii.x + radii.y + radii.z) / 3.0
	var hex := clampf(mid * 0.06, 0.55, 7.0)
	_mat.set_shader_parameter("radii", radii)
	_mat.set_shader_parameter("hex_m", hex)
	_mat.set_shader_parameter("reach_m", clampf(low * 0.5, hex * 3.4, hex * 4.8))


## A hit at `local` (craft space, anywhere: it is put onto the ellipsoid) at time `now`; returns that point.
func add_hit(local: Vector3, colour: Color, now: float) -> Vector3:
	var q := (local - centre) / radii
	var h := (q.normalized() if q.length() > 0.001 else Vector3.UP) * radii
	_hits[_next] = Vector4(h.x, h.y, h.z, now)
	_tints[_next] = Vector3(colour.r, colour.g, colour.b)
	_next = (_next + 1) % HITS
	_left = 1.5
	_mat.set_shader_parameter("hits", _hits)
	_mat.set_shader_parameter("tints", _tints)
	_mat.set_shader_parameter("fx_time", now)
	mesh.visible = true
	return centre + h


## The shield gives way from the point `local` (craft space): it shows whole once and breaks up. Returns that point on
## the ellipsoid. Hits after this start a new shield.
func give_way(local: Vector3, colour: Color, now: float) -> Vector3:
	var at := add_hit(local, colour, now)
	_mat.set_shader_parameter("collapse_at", now)
	_mat.set_shader_parameter("collapse_from", at - centre)
	_mat.set_shader_parameter("collapse_tint", Vector3(colour.r, colour.g, colour.b))
	_left = 0.85
	return at


func step(guns: BattleGuns, dt: float) -> bool:
	if craft == null or not is_instance_valid(craft) or not is_instance_valid(mesh):
		return false
	_left -= dt
	_mat.set_shader_parameter("fx_time", guns.clock)
	if _left <= 0.0:
		drop()
		return false
	return true


func drop() -> void:
	if mesh != null and is_instance_valid(mesh):
		mesh.queue_free()
	mesh = null
