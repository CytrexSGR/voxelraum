extends Node3D
## The build area's own mood: a cool vignette, a faint grid on the plane in use and a small warm work light over the cursor.

const Feel := preload("res://src/look/feel_params.gd")
const GRID := preload("res://src/fx/build/grid.gdshader")
const VIGNETTE := preload("res://src/fx/build/vignette.gdshader")

var amount := 0.0
var _grid: MeshInstance3D
var _grid_mat: ShaderMaterial
var _grid_amount := 0.0
var _layer: CanvasLayer
var _vig: ShaderMaterial
var _work: OmniLight3D
var _focus := Vector3.ZERO
var _normal := Vector3.UP


func setup() -> void:
	top_level = true
	_grid = MeshInstance3D.new()
	var q := QuadMesh.new()
	q.size = Vector2(Feel.GRID_SIZE, Feel.GRID_SIZE)
	_grid.mesh = q
	_grid_mat = ShaderMaterial.new()
	_grid_mat.shader = GRID
	_grid_mat.set_shader_parameter("size_m", Feel.GRID_SIZE)
	_grid_mat.set_shader_parameter("radius", Feel.GRID_RADIUS)
	_grid_mat.set_shader_parameter("tint", Feel.GRID_COLOUR)
	_grid_mat.set_shader_parameter("energy", Feel.GRID_ENERGY)
	_grid.material_override = _grid_mat
	_grid.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_grid.visible = false
	add_child(_grid)
	_layer = CanvasLayer.new()
	_layer.layer = 5   # above the 3D view, under the HUD (layer 10)
	var rect := ColorRect.new()
	rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_vig = ShaderMaterial.new()
	_vig.shader = VIGNETTE
	_vig.set_shader_parameter("strength", Feel.VIGNETTE)
	rect.material = _vig
	_layer.add_child(rect)
	_layer.visible = false
	add_child(_layer)
	_work = OmniLight3D.new()
	_work.light_color = Feel.WORK_LIGHT_COLOUR
	_work.omni_range = Feel.WORK_LIGHT_RANGE
	_work.omni_attenuation = 1.2
	_work.shadow_enabled = false
	_work.visible = false
	add_child(_work)


## The plane the tool works on: centre of the hovered cell's face, its normal and the body's axes.
func set_plane(at: Vector3, normal: Vector3, basis: Basis, cell: float, delta: float) -> void:
	var x := basis.x if absf(basis.x.dot(normal)) < 0.5 else basis.z
	x = x.normalized()
	var want := Basis(x, normal.cross(x), normal)
	var pos := at + normal * 0.018
	if _grid.visible and want.is_equal_approx(_grid.global_basis) and absf((pos - _grid.global_position).dot(normal)) < 0.1:
		pos = _grid.global_position.lerp(pos, 1.0 - exp(-delta * Feel.GHOST_GLIDE))
	_grid.global_transform = Transform3D(want, pos)
	_grid_mat.set_shader_parameter("cell", cell)
	_focus = at
	_normal = normal
	_grid.visible = true


func update(active: bool, cam: Camera3D, has_plane: bool, now: float, delta: float) -> void:
	amount = move_toward(amount, 1.0 if active else 0.0, delta * Feel.MOOD_SPEED)
	_layer.visible = amount > 0.0
	_vig.set_shader_parameter("amount", amount)
	_grid_amount = move_toward(_grid_amount, 1.0 if has_plane else 0.0, delta * 8.0)
	_grid_mat.set_shader_parameter("amount", _grid_amount * amount)
	_grid_mat.set_shader_parameter("now", now)
	if _grid_amount <= 0.0 or not active:
		_grid.visible = false
	_work.visible = amount > 0.0
	_work.light_energy = Feel.WORK_LIGHT_ENERGY * amount
	if not active or cam == null:
		return
	var want := _focus + _normal * 3.6 + cam.global_basis.x * 2.6 + cam.global_basis.z * 1.5
	_work.global_position = want if _work.global_position.distance_to(want) > 30.0 else _work.global_position.lerp(want, 1.0 - exp(-delta * 8.0))
