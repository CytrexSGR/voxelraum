class_name OutpostPlacer
extends Node
## Founding an outpost from build mode (docs/plan-sandbox-5-outposts.md): the ghost of the station the kit unfolds into
## follows the cursor 150 to 400 m out, turns with the keys of pasting and says why a spot will not do. A click founds
## it through the "found_outpost" command. Outside build mode it tells once that the kit is aboard.

const STEP_M := 25.0
const START_M := 225.0
const CHECK_GAP := 0.15
const HINT_GAP := 1.0
const COL_OK := Color(0.3, 1.0, 0.45, 0.45)
const COL_NO := Color(1.0, 0.3, 0.25, 0.45)

var build: BuildMode
var active := false
## Metres from the ship to the middle of the platform.
var distance := START_M
## A `Modules` orientation, 0..23.
var turn := 0
## Index into `designs`.
var design := 0
var designs: Array[Dictionary] = []
## Why the spot under the cursor will not do, "" when a click founds there.
var why := ""
var spot := Vector3.ZERO

## What the shown design takes from the hold beyond the kit.
var extra: Dictionary = {}

var _blueprint: Dictionary = {}
var _ghost: MeshInstance3D
var _mat: StandardMaterial3D
var _wait := 0.0
var _hint_wait := 0.0


func _main() -> Main:
	return build.get_parent() as Main


## The kit is aboard (creative: none needed) and this system may hold an outpost: the panel offers to found one.
func offered() -> bool:
	var m := _main()
	if m == null or m.outposts == null or OutpostKit.ready_refusal(m) != "":
		return false
	var state := m.state
	if state.current_system == state.galaxy.home_id or not Outposts.entries_in(state, state.current_system).is_empty():
		return false
	var owner := state.galaxy.get_system(state.current_system).faction
	return owner == "" or state.standing(owner) != GameState.Standing.HOSTILE


func design_name() -> String:
	return designs[design]["name"] as String if design < designs.size() else ""


func start() -> bool:
	if active or not build.active or not build.target_is_ship() or not offered():
		return false
	active = true
	if is_instance_valid(build.hud):
		build.hud.hints.clear()   # the hint about clicking a face is not for the ghost
	designs = OutpostKit.designs()
	distance = START_M
	turn = 0
	_show_design(0)
	return true


func stop() -> void:
	active = false
	if _ghost != null:
		_ghost.queue_free()
		_ghost = null
	_blueprint = {}


func step_design() -> void:
	_show_design((design + 1) % maxi(designs.size(), 1))


func _show_design(i: int) -> void:
	design = i
	_blueprint = OutpostKit.design_of(designs[design]["path"] as String)
	if _ghost != null:
		_ghost.queue_free()
		_ghost = null
	_wait = 0.0
	extra = {}
	if _blueprint.is_empty():
		return
	var g := _blueprint["grid"] as VoxelGrid
	extra = OutpostKit.extra_of(designs[design]["path"] as String, g)
	var vs := _blueprint["voxel_size"] as float
	var res := VoxelMesher.build_snap(MeshSnap.take(g, 0, 0, 0, g.sx, g.sy, g.sz), vs, -Vector3(g.sx, g.sy, g.sz) * 0.5 * vs, false)
	if res.is_empty():
		return
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, res["arrays"] as Array, [], {}, VoxelMesher.SURFACE_FLAGS)
	_mat = ghost_material()
	_ghost = MeshInstance3D.new()
	_ghost.name = "OutpostGhost"
	_ghost.mesh = mesh
	_ghost.material_override = _mat
	_ghost.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ghost.top_level = true
	add_child(_ghost)
	_tint(false)


func _tint(ok: bool) -> void:
	tint(_mat, ok)


## The look of a placing ghost (`WorkPlacer` shows its own with it); `tint` colours it.
static func ghost_material() -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_ALWAYS
	mat.emission_enabled = true
	return mat


## Green where the ghost may be put down, red where it may not.
static func tint(mat: StandardMaterial3D, ok: bool) -> void:
	var col := COL_OK if ok else COL_NO
	mat.albedo_color = col
	mat.emission = Color(col, 1.0) * 0.35


## The point on the ray (`from`, `dir`) that lies `distance` metres from `centre`; the ray starts inside that sphere.
static func on_sphere(from: Vector3, dir: Vector3, centre: Vector3, radius: float) -> Vector3:
	var oc := from - centre
	var b := oc.dot(dir)
	return from + dir * (-b + sqrt(maxf(b * b - oc.length_squared() + radius * radius, 0.0)))


## Each frame of build mode while placing: the ghost follows the cursor and the spot is judged.
func follow(delta: float) -> void:
	var m := _main()
	var cam := build.cam
	if not build.target_is_ship() or OutpostKit.ready_refusal(m) != "":
		stop()
		return
	if not is_instance_valid(cam):
		return
	var at := on_sphere(cam.project_ray_origin(build.cursor), cam.project_ray_normal(build.cursor), m.player.centre_world(), distance)
	_wait -= delta
	var moved := at.distance_squared_to(spot) > 4.0
	spot = at
	if _ghost != null:
		_ghost.global_transform = Transform3D(Modules.basis(turn), spot)
	if _wait <= 0.0 or (moved and _wait < CHECK_GAP * 0.5):
		judge()


func judge() -> void:
	_wait = CHECK_GAP
	why = OutpostKit.refusal(_main(), spot, designs[design]["path"] as String, _blueprint)
	if _ghost != null:
		_tint(why == "")


func found() -> bool:
	var m := _main()
	var r := Commands.of(m).submit("local", "found_outpost",
			{"pos": [spot.x, spot.y, spot.z], "turn": turn, "design": designs[design]["path"]}, "ui")
	if not r.ok:
		build.say(r.reason, false)
		return false
	stop()
	build.say("Outpost founded. Fly there to build on it.", true)
	return true


## The input of build mode while placing. False: build mode handles it (the camera: right and middle button).
func handle(event: InputEvent) -> bool:
	var mb := event as InputEventMouseButton
	if mb != null:
		if mb.button_index == MOUSE_BUTTON_RIGHT or mb.button_index == MOUSE_BUTTON_MIDDLE:
			return false
		if mb.pressed:
			match mb.button_index:
				MOUSE_BUTTON_LEFT:
					build.cursor = mb.position
					follow(0.0)
					if active:
						judge()
						found()
				MOUSE_BUTTON_WHEEL_UP:
					distance = minf(distance + STEP_M, OutpostKit.FAR_M)
				MOUSE_BUTTON_WHEEL_DOWN:
					distance = maxf(distance - STEP_M, OutpostKit.NEAR_M)
		return true
	if event.is_action_pressed("pause"):
		stop()
	elif event.is_action_pressed("build_confirm"):
		judge()
		found()
	elif event.is_action_pressed("build_rotate_left", false, true):
		turn = Modules.yaw_turn(turn, 1)
	elif event.is_action_pressed("build_rotate_right", false, true):
		turn = Modules.yaw_turn(turn, -1)
	elif event.is_action_pressed("build_tumble"):
		var keys := event as InputEventWithModifiers
		var axis := 2 if keys != null and keys.shift_pressed else 0
		turn = Modules.compose(VoxelClip.axis_turn(axis, 1), turn)
	elif event.is_action_pressed("build_flip"):
		turn = Modules.compose(VoxelClip.axis_turn(2, 2), turn)
	elif event.is_action_pressed("build_group_next"):
		step_design()
	else:
		return event is InputEventKey
	return true


## Outside build mode: says once that the kit can be unfolded here.
func _process(delta: float) -> void:
	_hint_wait -= delta
	if _hint_wait > 0.0 or build.active or not is_instance_valid(build.hud) or not is_instance_valid(build.player):
		return
	_hint_wait = HINT_GAP
	if build.player.hold_units(OutpostKit.ID) >= 1.0 and offered():
		build.hud.hints.show_once("outpost_kit",
				InputSetup.expand("Outpost kit aboard: {build_toggle}, then \"Found an outpost here\""), "build_toggle")
