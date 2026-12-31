class_name MiningReadout
extends Control
## The mining text at the crosshair (docs/plan-mining-feedback.md, 2 and 3): "+n Iron ore" summed over the running stream,
## "Ore hold full", a short label of what the beam aims at, and "Out of range" when it is fired at rock too far. A child of the HUD; also holds the flash of the cargo line.

const COL_ROCK := Color(0.72, 0.74, 0.78)
const COL_FULL := Color(1.0, 0.8, 0.3)
const COL_FLASH := Color(1.0, 0.88, 0.35)
const SIZE_SUM := 22
const SIZE_AIM := 20
const COL_BACK := Color(0.02, 0.03, 0.05, 0.6)
## Offsets from the crosshair (px): the sum beside it, the aim label under it.
const SUM_AT := Vector2(44.0, -14.0)
const SUM_ROW := 24.0
const AIM_DOWN := 46.0

var ship: Ship
## Aim lookups made, for the test.
var lookups := 0

var _sums: Dictionary = {}  ## ore block id or goods item -> [units, seconds since the last one], in order of appearance
var _full_age := -1.0  ## seconds since ore was lost to a full hold, < 0 = not shown
var _flash := 0.0
var _aim := -1
var _aim_wait := 0.0
var _far := -1.0  ## metres to the rock being fired at beyond the laser's reach, -1 none
var _since_ore := 0.0  ## seconds of lookups since the last one that found ore
var _font: Font


## What the mining beam of `s` aims at: -1 no rock in range (or not in mining mode), 0 rock, else the ore block id in the
## aimed cell or within the beam's radius of it.
static func aim_ore(s: Ship) -> int:
	var hit := _aim_hit(s)
	var t := Tuning.g()
	if hit.is_empty() or (hit["distance"] as float) > t.mining_range:
		return -1
	var p: Vector3 = hit["position"]
	var body := hit["collider"] as VoxelBody
	var n: Vector3 = hit["normal"]
	var deep := p - n * 0.3 * body.voxel_size
	var at := body.world_to_cell(deep)
	var id := body.grid.get_at(at.x, at.y, at.z)
	if Blocks.is_ore(id):
		return id
	# Empty: the sweep touched an edge, or the beam has just eaten this cell. The cells around it say what is there.
	var rock := _is_rock(id)
	if id != 0 and not rock:
		return -1
	var reach := ceili(t.mining_radius / body.voxel_size)
	var best := -1
	var best_d := t.mining_radius * t.mining_radius
	for z in range(-reach, reach + 1):
		for y in range(-reach, reach + 1):
			for x in range(-reach, reach + 1):
				var c := at + Vector3i(x, y, z)
				var other := body.grid.get_at(c.x, c.y, c.z)
				var ore := Blocks.is_ore(other)
				if not ore:
					rock = rock or _is_rock(other)
					continue
				var d := body.cell_center_world(c).distance_squared_to(deep)
				if d <= best_d:
					best = other
					best_d = d
	if best >= 0:
		return best
	return 0 if rock else -1


## Metres from the laser of `s` to the rock it aims at beyond the laser's reach, -1 when there is none.
static func far_rock_m(s: Ship) -> float:
	var hit := _aim_hit(s)
	if hit.is_empty() or (hit["distance"] as float) <= Tuning.g().mining_range:
		return -1.0
	var body := hit["collider"] as VoxelBody
	var deep := (hit["position"] as Vector3) - (hit["normal"] as Vector3) * 0.3 * body.voxel_size
	var at := body.world_to_cell(deep)
	var id := body.grid.get_at(at.x, at.y, at.z)
	return hit["distance"] as float if _is_rock(id) or Blocks.is_ore(id) else -1.0


## The sweep of the mining beam of `s` to what it aims at, however far, with the "distance" from the laser; {} for none.
static func _aim_hit(s: Ship) -> Dictionary:
	if not is_instance_valid(s) or not s.alive or not s.is_inside_tree() or s.mode != Ship.Mode.MINING or s.mode_timer > 0.0:
		return {}
	if s.lasers_local.is_empty():
		return {}
	var from := s.laser_muzzle_world(0)
	var dir := s.aim_point - from
	if dir.length_squared() < 1e-6:
		return {}
	var hit := BeamCast.sweep(s.get_world_3d(), from, s.aim_point + dir.normalized() * 2.0,
		maxf(Tuning.g().mining_beam_radius, 0.35), [s.get_rid()])
	if hit.is_empty() or not (hit["collider"] is VoxelBody):
		return {}
	hit["distance"] = from.distance_to(hit["position"] as Vector3)
	return hit


static func _is_rock(id: int) -> bool:
	return id > 0 and id < Blocks.CLASS.size() and Blocks.CLASS[id] == Blocks.CLASS_ROCK


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_font = ThemeDB.fallback_font


func add(block_id: int) -> void:
	_full_age = -1.0
	var e: Array = _sums.get(block_id, [0, 0.0])
	e[0] = (e[0] as int) + 1
	e[1] = 0.0
	_sums[block_id] = e


## Goods cut out of a wreck, summed like ore.
func add_goods(item: String, units: int) -> void:
	_full_age = -1.0
	var e: Array = _sums.get(item, [0, 0.0])
	e[0] = (e[0] as int) + units
	e[1] = 0.0
	_sums[item] = e


## Ore was freed with a full ore hold, or without one: a line that says so takes the place of the sums.
func hold_full() -> void:
	_full_age = 0.0
	_sums.clear()


func flash_cargo() -> void:
	_flash = Tuning.g().cargo_flash_s


## The colour of the cargo line, `base` lit up for a moment after a chunk arrived.
func cargo_colour(base: Color) -> Color:
	if _flash <= 0.0:
		return base
	return base.lerp(COL_FLASH, clampf(_flash / maxf(Tuning.g().cargo_flash_s, 0.01), 0.0, 1.0))


func clear() -> void:
	_sums.clear()
	_full_age = -1.0
	_flash = 0.0
	_aim = -1
	_far = -1.0
	queue_redraw()


## The lines beside the crosshair: {"text", "col", "alpha"}.
func lines() -> Array:
	var out: Array = []
	if _full_age >= 0.0:
		out.append({"text": "Ore hold full" if ship == null or ship.ore_cap > 0.0 else "No ore hold", "col": COL_FULL, "alpha": _alpha(_full_age)})
	for key: Variant in _sums:
		var e: Array = _sums[key]
		var goods := key is String
		var what := Economy.item_name(key as String) if goods else Blocks.NAME[key as int]
		out.append({"text": "+%d %s" % [e[0] as int, what], "col": OreStream.colour(Blocks.HULL if goods else key as int),
			"alpha": _alpha(e[1] as float)})
	return out


func aim_text() -> String:
	if _far >= 0.0:
		return "Out of range: %d m, the laser reaches %d m" % [roundi(_far), roundi(Tuning.g().mining_range)]
	if _aim < 0:
		return ""
	return "Rock" if _aim == 0 else Blocks.NAME[_aim]


func aim_colour() -> Color:
	if _far >= 0.0:
		return COL_FULL
	return COL_ROCK if _aim <= 0 else OreStream.colour(_aim)


func _alpha(age: float) -> float:
	var t := Tuning.g()
	return clampf(1.0 - (age - t.mine_sum_hold_s) / maxf(t.mine_sum_fade_s, 0.01), 0.0, 1.0)


func _process(delta: float) -> void:
	advance(delta)
	queue_redraw()


func advance(delta: float) -> void:
	var t := Tuning.g()
	var gone := t.mine_sum_hold_s + t.mine_sum_fade_s
	_flash = maxf(_flash - delta, 0.0)
	if is_instance_valid(ship) and not ship.alive:
		clear()
		return
	for id: Variant in _sums.keys():
		var e: Array = _sums[id]
		e[1] = (e[1] as float) + delta
		if (e[1] as float) >= gone:
			_sums.erase(id)
	if _full_age >= 0.0:
		_full_age += delta
		if _full_age >= gone:
			_full_age = -1.0


func _physics_process(delta: float) -> void:
	_since_ore += delta
	_aim_wait -= delta
	if _aim_wait > 0.0:
		return
	var t := Tuning.g()
	_aim_wait = 1.0 / maxf(t.mine_aim_hz, 0.1)
	lookups += 1
	var shown := not _hidden() and is_instance_valid(ship)
	var found := aim_ore(ship) if shown else -1
	_far = far_rock_m(ship) if shown and found < 0 and ship.cmd_fire else -1.0
	if found > 0:
		_since_ore = 0.0
	elif found == 0 and _aim > 0 and _since_ore < t.mine_aim_hold_s:
		return
	_aim = found


## Build mode, a jump tunnel or an open menu: no mining text.
func _hidden() -> bool:
	var hud := get_parent() as Hud
	if hud == null:
		return false
	var m := hud.get_tree().current_scene as Main
	return hud.build_mode or UiModal.is_open() \
		or (m != null and m.jump != null and m.jump.state == JumpController.State.TUNNEL)


func _crosshair() -> Vector2:
	var hud := get_parent() as Hud
	if hud != null and is_instance_valid(hud.cam) and is_instance_valid(hud.ctrl):
		var at := hud.cam.global_position - hud.ctrl.aim.z * 1000.0
		if not hud.cam.is_position_behind(at):
			return hud.cam.unproject_position(at)
	return get_viewport_rect().size * 0.5


func _text(pos: Vector2, s: String, col: Color, fsize: int, align := HORIZONTAL_ALIGNMENT_LEFT, width := -1.0) -> void:
	_font.draw_string_outline(get_canvas_item(), pos, s, align, width, fsize, 4, Color(0, 0, 0, 0.55 * col.a))
	_font.draw_string(get_canvas_item(), pos, s, align, width, fsize, col)


func _draw() -> void:
	if not is_instance_valid(ship) or not ship.alive or _hidden():
		return
	var shown := lines()
	var label := aim_text()
	if shown.is_empty() and label == "":
		return
	var at := _crosshair()
	var y := at.y + SUM_AT.y
	for l: Dictionary in shown:
		var col: Color = l["col"]
		col.a = l["alpha"]
		_text(Vector2(at.x + SUM_AT.x, y), l["text"] as String, col, SIZE_SUM)
		y += SUM_ROW
	if label != "":
		var wide := _font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, SIZE_AIM).x
		var base := Vector2(at.x - wide * 0.5, at.y + AIM_DOWN)
		draw_rect(Rect2(base + Vector2(-8.0, -_font.get_ascent(SIZE_AIM) - 3.0), Vector2(wide + 16.0, _font.get_height(SIZE_AIM) + 6.0)), COL_BACK)
		_text(base, label, aim_colour(), SIZE_AIM)
