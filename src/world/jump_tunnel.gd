class_name JumpTunnel
extends CanvasLayer
## The look of a jump: a full-rect shader layer above the 3D view (radial streaks that grow with the
## progress, white-blue flash in and out). `JumpController` drives it; nothing here knows the game.

const SHADER := preload("res://src/world/jump_tunnel.gdshader")
const JUMP_TINT := Color(0.55, 0.78, 1.0)

var _rect: ColorRect
var _mat: ShaderMaterial
var _time := 0.0
var strength := 0.0
var flash := 0.0


func _init() -> void:
	layer = 15
	process_mode = Node.PROCESS_MODE_ALWAYS
	_rect = ColorRect.new()
	_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_mat = ShaderMaterial.new()
	_mat.shader = SHADER
	_rect.material = _mat
	_rect.visible = false
	add_child(_rect)


func _process(delta: float) -> void:
	if _rect.visible:
		_time += delta
		_mat.set_shader_parameter("time", _time)


## `s` 0..1 tunnel strength, `f` 0..1 flash, `tint` the streak colour.
func set_look(s: float, f: float, tint: Color) -> void:
	strength = s
	flash = f
	_rect.visible = s > 0.001 or f > 0.001
	_mat.set_shader_parameter("progress", s)
	_mat.set_shader_parameter("flash", f)
	_mat.set_shader_parameter("tint", tint)


func hide_all() -> void:
	set_look(0.0, 0.0, JUMP_TINT)


func is_showing() -> bool:
	return _rect.visible
