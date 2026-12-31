class_name LightManager
extends Node3D
## Real light from a body's lamps and lit blocks without one light per block (docs/plan-build-2.md, P6). Cells are bucketed
## into cubes, each bucket is one candidate: LIGHT blocks always, with the look on also windows and lit modules
## (`LightRig.WINDOW_LIGHTS`). One pool serves them all. Every `light_reassign_s` the candidates that matter most to the camera
## get its lights; a candidate that keeps its place keeps its light, and lights follow their body.
## PLAIN: the `light_omni_max` nearest LIGHT clusters, no shadows (Tuning). With the look on: the budget of the level, picked by
## distance against brightness, lights fade in and out, and at FULL the strongest throw shadows.
## A body is rebuilt after its own signals, a slice per frame, so a big station under fire never stalls one.

## Time one frame spends on rebuilding candidates.
const SCAN_BUDGET_US := 400
const CHECK_EVERY := 16
const DIRS: Array[Vector3i] = [Vector3i.RIGHT, Vector3i.LEFT, Vector3i.UP, Vector3i.DOWN, Vector3i.BACK, Vector3i.FORWARD]


## One rebuild of a body's candidates, resumed frame by frame.
class Scan:
	var body: VoxelBody
	var grid: VoxelGrid
	var ids: PackedByteArray
	var k := 0
	var from := 0
	## LIGHT cube -> [sum of positions, sum of colours, count].
	var lamps := {}
	## [cube, block id] -> [sum of positions per open side (6), cells per open side (6)].
	var windows := {}


var _bodies: Array[VoxelBody] = []
var _cands: Dictionary = {}     # body instance id -> Array[Dictionary] {"key", "local", "colour", "block"}
var _built: Dictionary = {}     # body instance id -> [grid, faction] the candidates were read from
var _dirty: Dictionary = {}     # body instance id -> VoxelBody
var _scan: Scan = null
var _pool: Array[OmniLight3D] = []
var _assigned: Array = []       # parallel to _pool: null or {"body", "local", "id", "energy", "wanted"}
var _gain := PackedFloat32Array()   # fade of each pool light, 0 to 1
var _acc := 0.0
## Milliseconds the last assignment took, and the longest rebuild slice so far (for the measurement).
var last_reassign_ms := 0.0
var max_scan_ms := 0.0


func _ready() -> void:
	add_to_group(Look.GROUP)


## Starts watching the lit cells of `body`.
func track(body: VoxelBody) -> void:
	if _bodies.has(body):
		return
	_bodies.append(body)
	var dirty := _mark_dirty.bind(body)
	if not body.cells_edited.is_connected(dirty):
		body.cells_edited.connect(dirty)
	if not body.voxels_changed.is_connected(dirty):
		body.voxels_changed.connect(dirty)
	var gone := _forget.bind(body)
	if not body.tree_exiting.is_connected(gone):
		body.tree_exiting.connect(gone)
	_mark_dirty(body)


## The look was switched: other candidates and other lights.
func look_changed() -> void:
	for l in _pool:
		remove_child(l)
		l.queue_free()
	_pool.clear()
	_assigned.clear()
	_gain.clear()
	_cands.clear()
	_scan = null
	for b in _bodies:
		if is_instance_valid(b):
			_mark_dirty(b)


## Lights currently on (visible).
func active_lights() -> Array[OmniLight3D]:
	var out: Array[OmniLight3D] = []
	for l in _pool:
		if l.visible:
			out.append(l)
	return out


## Number of candidates (clusters) over all tracked bodies.
func candidate_count() -> int:
	_flush()
	var n := 0
	for b in _bodies:
		n += (_cands.get(b.get_instance_id(), []) as Array).size()
	return n


## Rebuilds what is pending and hands out the lights now.
func reassign() -> void:
	_flush()
	_assign()


func _mark_dirty(body: VoxelBody) -> void:
	_dirty[body.get_instance_id()] = body


func _forget(body: VoxelBody) -> void:
	var bid := body.get_instance_id()
	for i in _pool.size():
		var a: Variant = _assigned[i]
		if a != null and is_same((a as Dictionary)["body"], body):
			_release(i)
	_bodies.erase(body)
	_cands.erase(bid)
	_built.erase(bid)
	_dirty.erase(bid)
	if _scan != null and is_same(_scan.body, body):
		_scan = null


func _release(i: int) -> void:
	_assigned[i] = null
	_pool[i].visible = false
	_gain[i] = 0.0


func _process(delta: float) -> void:
	var rebuilt := _work(Time.get_ticks_usec() + SCAN_BUDGET_US)
	_acc += delta
	if rebuilt or _acc >= Tuning.g().light_reassign_s:
		_acc = 0.0
		_assign()
	for i in _pool.size():
		var a: Variant = _assigned[i]
		if a == null:
			continue
		var d: Dictionary = a
		var bv: Variant = d["body"]
		if not is_instance_valid(bv):
			_release(i)
			continue
		var wanted := d["wanted"] as bool
		var gain := move_toward(_gain[i], 1.0 if wanted else 0.0, delta / LightRig.LIGHT_FADE) if Look.on() else 1.0
		if gain <= 0.0 and not wanted:
			_release(i)
			continue
		var l := _pool[i]
		if gain != _gain[i]:
			_gain[i] = gain
			l.light_energy = (d["energy"] as float) * gain
		# Only when it moved: a light that is set again redraws its shadow.
		var b := bv as VoxelBody
		if b.is_inside_tree():
			var at := b.to_global(d["local"] as Vector3)
			if l.global_position != at:
				l.global_position = at


# --- rebuild -----------------------------------------------------------------------------

func _flush() -> void:
	_drop_freed()
	_find_changed()
	while _scan != null or not _dirty.is_empty():
		_work(Time.get_ticks_usec() + 1000000)


func _drop_freed() -> void:
	for k in range(_bodies.size() - 1, -1, -1):
		if not is_instance_valid(_bodies[k]):
			_bodies.remove_at(k)


## A new grid (load, growth without a signal) or another faction kit changes the candidates too.
func _find_changed() -> void:
	for b in _bodies:
		var was: Variant = _built.get(b.get_instance_id())
		if was != null and (not is_same((was as Array)[0], b.grid) or (was as Array)[1] != b.faction):
			_mark_dirty(b)


## Rebuilds pending bodies until `deadline_us`. True when at least one is done.
func _work(deadline_us: int) -> bool:
	var t0 := Time.get_ticks_usec()
	var done := false
	while _scan != null or not _dirty.is_empty():
		if _scan == null:
			var bid := _dirty.keys()[0] as int
			var bv: Variant = _dirty[bid]
			_dirty.erase(bid)
			if not is_instance_valid(bv) or (bv as VoxelBody).grid == null:
				continue
			_scan = _begin(bv as VoxelBody)
		if not is_instance_valid(_scan.body):
			_scan = null
			continue
		if not is_same(_scan.grid, _scan.body.grid):
			_scan = _begin(_scan.body)
		if not _step(_scan, deadline_us):
			break
		_finish(_scan)
		_scan = null
		done = true
		if Time.get_ticks_usec() >= deadline_us:
			break
	max_scan_ms = maxf(max_scan_ms, float(Time.get_ticks_usec() - t0) * 0.001)
	return done


func _begin(body: VoxelBody) -> Scan:
	var s := Scan.new()
	s.body = body
	s.grid = body.grid
	s.ids = PackedByteArray([Blocks.LIGHT])
	if Look.on():
		for id: int in LightRig.WINDOW_LIGHTS:
			s.ids.append(id)
	return s


## True when every lit cell of the grid is in a bucket.
func _step(s: Scan, deadline_us: int) -> bool:
	var g := s.grid
	var n := 0
	while s.k < s.ids.size():
		var id := s.ids[s.k]
		var i := g.cells.find(id, s.from)
		if i < 0:
			s.k += 1
			s.from = 0
		else:
			s.from = i + 1
			if id == Blocks.LIGHT:
				_add_lamp(s, i)
			else:
				_add_window(s, i, id)
		n += 1
		if (i < 0 or n % CHECK_EVERY == 0) and s.k < s.ids.size() and Time.get_ticks_usec() >= deadline_us:
			return false
	return true


func _add_lamp(s: Scan, i: int) -> void:
	var g := s.grid
	var vs := s.body.voxel_size
	var p := s.body.origin_offset + (Vector3(g.coords(i)) + Vector3(0.5, 0.5, 0.5)) * vs
	var key := Vector3i((p / maxf(Tuning.g().light_cluster_m, vs)).floor())
	var col := FactionKits.get_kit(s.body.faction).light_colour if g.paint[i] == 0 else Blocks.PAINT[g.paint[i]]
	var e: Array = s.lamps.get_or_add(key, [Vector3.ZERO, Vector3.ZERO, 0])
	e[0] = (e[0] as Vector3) + p
	e[1] = (e[1] as Vector3) + Vector3(col.r, col.g, col.b)
	e[2] = (e[2] as int) + 1


func _add_window(s: Scan, i: int, id: int) -> void:
	var g := s.grid
	var c := g.coords(i)
	var p := s.body.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * s.body.voxel_size
	var e: Array = []
	for d in DIRS.size():
		var n := c + DIRS[d]
		if g.get_at(n.x, n.y, n.z) != Blocks.AIR:
			continue
		if e.is_empty():
			var key := [Vector3i((p / LightRig.WINDOW_CLUSTER).floor()), id]
			if not s.windows.has(key):
				# Plain arrays: a packed one would be copied on the way out of the dictionary.
				var sums := []
				sums.resize(DIRS.size())
				sums.fill(Vector3.ZERO)
				var counts := []
				counts.resize(DIRS.size())
				counts.fill(0)
				s.windows[key] = [sums, counts]
			e = s.windows[key]
		var sums_of: Array = e[0]
		sums_of[d] = (sums_of[d] as Vector3) + p
		var counts_of: Array = e[1]
		counts_of[d] = (counts_of[d] as int) + 1


func _finish(s: Scan) -> void:
	var bid := s.body.get_instance_id()
	var out: Array = []
	for key: Vector3i in s.lamps:
		var e: Array = s.lamps[key]
		var n := float(e[2] as int)
		var c := (e[1] as Vector3) / n
		out.append({"key": "%d:%d:%d:%d" % [bid, key.x, key.y, key.z], "local": (e[0] as Vector3) / n,
			"colour": Color(c.x, c.y, c.z), "block": Blocks.LIGHT})
	# A window light sits in front of the side most of its cells are open to.
	for key: Array in s.windows:
		var e: Array = s.windows[key]
		var counts: Array = e[1]
		var side := 0
		for d in range(1, DIRS.size()):
			if (counts[d] as int) > (counts[side] as int):
				side = d
		var cube := key[0] as Vector3i
		var id := key[1] as int
		var local := ((e[0] as Array)[side] as Vector3) / float(counts[side] as int) + Vector3(DIRS[side]) * s.body.voxel_size * 1.6
		out.append({"key": "%d:%d:%d:%d:%d" % [bid, cube.x, cube.y, cube.z, id], "local": local,
			"colour": (LightRig.WINDOW_LIGHTS[id] as Array)[0] as Color, "block": id})
	_cands[bid] = out
	_built[bid] = [s.grid, s.body.faction]


# --- assignment --------------------------------------------------------------------------

## [energy, range] of a candidate at the current level.
static func _strength(block: int) -> Vector2:
	if not Look.on():
		return Vector2(Tuning.g().light_omni_energy, Tuning.g().light_omni_range)
	if block == Blocks.LIGHT:
		return Vector2(LightRig.LAMP_ENERGY, LightRig.LAMP_RANGE)
	var spec: Array = LightRig.WINDOW_LIGHTS[block]
	return Vector2(spec[1] as float, spec[2] as float)


static func _budget() -> int:
	if not Look.on():
		return maxi(Tuning.g().light_omni_max, 0)
	return LightRig.LIGHT_BUDGET_FULL if Look.full() else LightRig.LIGHT_BUDGET_REDUCED


func _assign() -> void:
	var t0 := Time.get_ticks_usec()
	_drop_freed()
	_find_changed()
	var look := Look.on()
	var cap := _budget()
	var cam_pos := Vector3.ZERO
	if is_inside_tree():
		var cam := get_viewport().get_camera_3d()
		if cam != null:
			cam_pos = cam.global_position
	var held := {}   # candidate key -> pool index
	for i in _pool.size():
		var a: Variant = _assigned[i]
		if a != null:
			held[(a as Dictionary)["id"]] = i
	# The `cap` best candidates by insertion into a short sorted list of [score, body, candidate].
	var best: Array = []
	var alive := {}   # keys of held lights whose candidate still exists
	var strengths := {}   # block id -> [energy, range]
	for b in _bodies:
		if not b.is_inside_tree():
			continue
		# Distances in the body's own space (bodies are never scaled): one transform per body, not per candidate.
		var from := b.to_local(cam_pos)
		for c: Dictionary in (_cands.get(b.get_instance_id(), []) as Array):
			var key: String = c["key"]
			var score := from.distance_squared_to(c["local"] as Vector3)
			if held.has(key):
				alive[key] = true
			if look:
				if score > LightRig.LIGHT_REACH * LightRig.LIGHT_REACH:
					continue
				var block := c["block"] as int
				if not strengths.has(block):
					strengths[block] = _strength(block)
				var s: Vector2 = strengths[block]
				score /= s.x * s.y * s.y
				if held.has(key):
					score *= LightRig.LIGHT_KEEP
			if cap == 0 or (best.size() >= cap and score >= (best[best.size() - 1] as Array)[0]):
				continue
			var at := best.size()
			while at > 0 and score < (best[at - 1] as Array)[0]:
				at -= 1
			best.insert(at, [score, b, c])
			if best.size() > cap:
				best.pop_back()
	while _pool.size() < cap:
		var l := OmniLight3D.new()
		l.visible = false
		if look:
			l.omni_attenuation = LightRig.LIGHT_ATTENUATION
			l.light_specular = LightRig.LIGHT_SPECULAR
			l.omni_shadow_mode = OmniLight3D.SHADOW_DUAL_PARABOLOID
			l.shadow_bias = 0.08
			l.shadow_blur = 1.5
			l.distance_fade_enabled = true
			l.distance_fade_begin = LightRig.LIGHT_REACH * 0.75
			l.distance_fade_length = LightRig.LIGHT_REACH * 0.25
		add_child(l)
		_pool.append(l)
		_assigned.append(null)
		_gain.append(0.0)
	var wanted := {}
	for e: Array in best:
		wanted[(e[2] as Dictionary)["key"]] = e
	# A light whose candidate is gone goes out at once; one that lost its place fades out (PLAIN: at once).
	for i in _pool.size():
		var a: Variant = _assigned[i]
		if a == null:
			continue
		var d: Dictionary = a
		var keep := i < cap and wanted.has(d["id"])
		d["wanted"] = keep
		if not keep and (not look or i >= cap or not alive.has(d["id"])):
			_release(i)
	var free: Array[int] = []
	for i in range(mini(cap, _pool.size()) - 1, -1, -1):
		if _assigned[i] == null:
			free.append(i)
	for e: Array in best:
		var c: Dictionary = e[2]
		var b := e[1] as VoxelBody
		var s := _strength(c["block"] as int)
		var i: int = held.get(c["key"], -1)
		if i < 0 or _assigned[i] == null:
			if free.is_empty():
				continue   # a light is still fading out; next time
			i = free.pop_back() as int
			_assigned[i] = {"id": c["key"], "wanted": true}
			_gain[i] = 0.0 if look else 1.0
		var d: Dictionary = _assigned[i]
		d["body"] = b
		d["local"] = c["local"]
		d["energy"] = s.x
		var l := _pool[i]
		l.visible = true
		l.light_color = c["colour"] as Color
		l.light_energy = s.x * _gain[i]
		l.omni_range = s.y
		l.global_position = b.to_global(c["local"] as Vector3)
	_assign_shadows(best)
	last_reassign_ms = float(Time.get_ticks_usec() - t0) * 0.001


## At FULL the `LIGHT_SHADOWS` best lights cast shadows; one that does keeps it until another is clearly better.
func _assign_shadows(best: Array) -> void:
	if not Look.full():
		return
	var by_score: Array = []   # [score, light]
	for i in _pool.size():
		var a: Variant = _assigned[i]
		if a == null or not ((a as Dictionary)["wanted"] as bool):
			_pool[i].shadow_enabled = false
			continue
		for e: Array in best:
			if (e[2] as Dictionary)["key"] == (a as Dictionary)["id"]:
				by_score.append([(e[0] as float) * (LightRig.LIGHT_KEEP if _pool[i].shadow_enabled else 1.0), _pool[i]])
				break
	by_score.sort_custom(func(x: Array, y: Array) -> bool: return (x[0] as float) < (y[0] as float))
	for i in by_score.size():
		(by_score[i][1] as OmniLight3D).shadow_enabled = i < LightRig.LIGHT_SHADOWS
