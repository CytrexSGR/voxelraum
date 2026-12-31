class_name BuildFeel
extends Node
## The feel of building while the look is on (docs/plan-look.md): every edit (`BuildMode.cells_changed`) gets light over its
## cells, sparks, drones and sound, and the build area its own mood. The hologram itself is BuildGhost's. No game logic here.
## Nothing here may cost more for a big edit than for a small one: a few cells stand for all of them.

const Feel := preload("res://src/look/feel_params.gd")
const Weld := preload("res://src/fx/build/build_weld.gd")
const Bursts := preload("res://src/fx/build/build_bursts.gd")
const Drones := preload("res://src/fx/build/build_drones.gd")
const Mood := preload("res://src/fx/build/build_mood.gd")
const Sounds := preload("res://src/fx/build/build_sounds.gd")
## Edits of at least this many blocks or large pieces sound like a fill, smaller ones like single blocks.
const _FILL_CELLS := 8

var main: Main
var build: BuildMode
var bursts: Bursts
var drones: Drones
var mood: Mood
var sounds: Sounds
## Seconds of effect time; `frozen` stops it (to measure a moment in the middle of a wave).
var now := 0.0
var frozen := false
## The lights of the edits that still glow, oldest first. Each is a child of its body and goes with it.
var welds: Array = []

var _weld_meshes: Dictionary = {}
## Flashes still to come: {"t", "at", "e"}.
var _later: Array[Dictionary] = []
var _message_t := 0.0
var _was_active := false


func setup(m: Main) -> void:
	main = m
	build = m.build
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF   # everything here moves per frame
	build.edit_voice = self
	build.cells_changed.connect(_on_cells)
	build.edited.connect(_on_edited)
	bursts = Bursts.new()
	add_child(bursts)
	drones = Drones.new()
	add_child(drones)
	drones.visible = false
	mood = Mood.new()
	add_child(mood)
	mood.setup()
	sounds = Sounds.new()
	sounds.setup(m.sfx)
	_warm_up()


## The renderer builds a shader's pipelines when it first meets it, tens of milliseconds: meet both welds now, not on the
## first block. Too small to be seen, gone half a second later.
func _warm_up() -> void:
	for mode: Weld.Mode in [Weld.Mode.PLACE, Weld.Mode.REMOVE]:
		var weld := Weld.new()
		add_child(weld)
		weld.start(mode, PackedVector3Array([Vector3.ZERO]), 1.0e-4, Vector3.ZERO, 0.0, 0.0, Vector3.UP, Color.WHITE,
			_weld_meshes, PackedByteArray([0]), PackedByteArray([0]))
		get_tree().create_timer(0.5).timeout.connect(weld.queue_free)


func _exit_tree() -> void:
	_clear()
	if build.edit_voice == self:
		build.edit_voice = null


func _process(delta: float) -> void:
	var dt := 0.0 if frozen else delta
	now += dt
	sounds.update(now)
	_run_later()
	bursts.update(dt)
	_advance_welds(dt)
	var active := build.active and is_instance_valid(build.target)
	if active and build.message_t > _message_t + 0.001 and not build.message_good:
		build.ghost().deny()
	_message_t = build.message_t
	_update_mood(active, dt)
	if active:
		drones.visible = true
		drones.update(now, dt)
		for r in drones.spark_requests:
			bursts.weld_sparks(r[0], r[1], 3)
	elif _was_active:
		_clear()
	_was_active = active


func _clear() -> void:
	for w: Variant in welds:
		if is_instance_valid(w):
			(w as Weld).queue_free()
	welds.clear()
	_later.clear()
	bursts.clear()
	drones.hide_all()
	sounds.clear()


func _update_mood(active: bool, delta: float) -> void:
	var has_plane := false
	if active and not build.pick_info.is_empty():
		var body := build.target
		var n := Vector3(build.pick_info["normal"] as Vector3i)
		var wn := (body.global_basis.orthonormalized() * n).normalized()
		var at := body.cell_center_world(build.pick_info["hit"] as Vector3i) + wn * body.voxel_size * 0.5
		mood.set_plane(at, wn, body.global_basis.orthonormalized(), body.voxel_size, delta)
		drones.set_anchor(at, wn)
		has_plane = true
	mood.update(active, build.cam, has_plane, now, delta)


# --- edits -----------------------------------------------------------------------------------

## The pieces the blocks with `codes` make (x) and whether one of them is not all there (y). Native calls only: an edit can
## be thousands of blocks.
static func _count_pieces(codes: PackedByteArray) -> Vector2i:
	var sorted := codes.duplicate()
	sorted.sort()
	var singles := sorted.bsearch(Pieces.code(Vector3i.ZERO, 2))
	var fours := sorted.size() - sorted.bsearch(Pieces.code(Vector3i.ZERO, 4))
	var twos := sorted.size() - singles - fours
	return Vector2i(singles + ceili(twos / 8.0) + ceili(fours / 64.0), 1 if twos % 8 != 0 or fours % 64 != 0 else 0)


func _on_edited(kind: String, _world_pos: Vector3, _id: int) -> void:
	if kind == "upgrade" and build.active:
		sounds.upgrade(now)


func _on_cells(kind: String, body: VoxelBody, locals: PackedVector3Array, ids: PackedByteArray) -> void:
	var n := locals.size()
	if n == 0 or not build.active or not is_instance_valid(body):
		return
	var mode := Weld.Mode.REMOVE if kind == "remove" else (Weld.Mode.PAINT if kind == "paint" else Weld.Mode.PLACE)
	var cell := body.voxel_size
	var grow := Vector3(build.place_normal) if build.place_normal != Vector3i.ZERO else Vector3.UP
	# A few cells spread over the batch, the first and the last among them.
	var picks := PackedInt32Array()
	var k := mini(n, Feel.SAMPLES)
	for i in k:
		picks.append(i * (n - 1) / maxi(k - 1, 1))
	# The wave starts where the drag started (else at the first cell of the batch).
	var from := build.ghost().drag_from
	if not from.is_finite():
		from = locals[0]
	var far := 0.0
	var bounds := AABB(locals[0], Vector3.ZERO)
	for i in picks:
		far = maxf(far, locals[i].distance_to(from) / cell)
		bounds = bounds.expand(locals[i])
	bounds = bounds.grow(cell * 0.45)   # the neighbour cell stays outside
	_end_overtaken(body, bounds, mode == Weld.Mode.REMOVE)
	var per := minf(Feel.WAVE_PER_CELL, Feel.WAVE_MAX / maxf(far, 0.001))
	var wave := far * per
	# A large piece lands and leaves as one: sound, ring and flash count pieces, the light draws them whole.
	var codes := build.changed_rots if build.changed_rots.size() == n else PackedByteArray()
	var count := _count_pieces(codes) if codes.count(0) < codes.size() else Vector2i(n, 0)
	var pieces := count.x
	if count.y > 0:
		codes = PackedByteArray()   # a piece was cut: its blocks show one by one
	# The middle and the side of the piece when the edit is just one.
	var side := 1
	var mid := locals[0]
	if pieces == 1 and not codes.is_empty():
		side = Pieces.size_of(codes[0])
		mid -= (Vector3(Pieces.offset_of(codes[0])) - Vector3.ONE * (float(side - 1) * 0.5)) * cell

	var weld := Weld.new()
	body.add_child(weld)
	var painting := mode == Weld.Mode.PAINT
	var paints := build.removed_paints if mode == Weld.Mode.REMOVE and build.removed_paints.size() == n else PackedByteArray()
	weld.start(mode, locals, cell, from, per, wave, Vector3.ONE / 3.0 if painting else grow,
		Blocks.PAINT[ids[0]] if painting else Color.WHITE, _weld_meshes, ids, paints, codes)
	weld.bounds = bounds
	welds.append(weld)
	if welds.size() > Feel.MAX_WELDS:
		var old: Variant = welds.pop_front()
		if is_instance_valid(old):
			(old as Weld).queue_free()

	var worlds: Array[Vector3] = []
	var delays := PackedFloat32Array()
	for i in picks:
		worlds.append(body.to_global(locals[i]))
		delays.append(locals[i].distance_to(from) / cell * per)
	var nw := (body.global_basis.orthonormalized() * grow).normalized()
	var up := nw * cell * 1.1 + build.cam.global_basis.z * cell * 0.8
	match mode:
		Weld.Mode.REMOVE:
			var chips := clampi(Feel.CHIPS_PER_EDIT / k, 2, 18)
			var own := Color.WHITE
			for j in k:
				var paint := paints[picks[j]] if not paints.is_empty() else 0
				own = Blocks.paint_linear(paint) if paint > 0 else Blocks.color(ids[picks[j]])
				bursts.chips(worlds[j], cell, own, chips, delays[j] + 0.05)
			bursts.flash(worlds[k / 2] + up, Feel.FLASH_ENERGY * 0.3, own.lerp(Color.WHITE, 0.4))
			sounds.remove(pieces)
		Weld.Mode.PAINT:
			sounds.paint(now)
		Weld.Mode.PLACE:
			var sparks := clampi(Feel.SPARKS_PER_EDIT / k, 1, Feel.SPARKS_PER_BLOCK)
			for j in k:
				bursts.seam_sparks(worlds[j], nw, cell, sparks, delays[j] + 0.02)
			if pieces == 1:
				var at := body.to_global(mid)
				bursts.flash(at + nw * cell * (float(side - 1) * 0.5) + up, Feel.FLASH_ENERGY)
				bursts.ring(at - nw * cell * float(side) * 0.47, nw, cell * float(side), Feel.FILL_TIME * 0.35)
			else:
				# Three flashes travel with the wave.
				for j: int in [0, k / 2, k - 1]:
					_later.append({"t": now + delays[j] + 0.04, "at": worlds[j] + up * 1.6, "e": Feel.FLASH_ENERGY * 0.45})
			if pieces < _FILL_CELLS:
				sounds.place(now)
			else:
				sounds.fill(now, pieces, wave)
			drones.weld(worlds, delays, now, cell, build.cam)
			build.ghost().settle()


## A wave the next edit overtakes ends at once: no light over emptied cells, no old dust over a new block.
func _end_overtaken(body: VoxelBody, bounds: AABB, removal: bool) -> void:
	for i in range(welds.size() - 1, -1, -1):
		var w: Variant = welds[i]
		if not is_instance_valid(w):
			continue
		var weld := w as Weld
		if weld.removal != removal and weld.get_parent() == body and weld.bounds.intersects(bounds):
			weld.queue_free()
			welds.remove_at(i)
			if removal:   # its flashes, ticks and torches go with it
				_later.clear()
				sounds.clear()
				drones.stop()


func _advance_welds(delta: float) -> void:
	for i in range(welds.size() - 1, -1, -1):
		var w: Variant = welds[i]
		if not is_instance_valid(w):
			welds.remove_at(i)
		elif not (w as Weld).advance(delta):
			(w as Weld).queue_free()
			welds.remove_at(i)


func _run_later() -> void:
	var i := 0
	while i < _later.size():
		if (_later[i]["t"] as float) <= now:
			bursts.flash(_later[i]["at"] as Vector3, _later[i]["e"] as float)
			_later.remove_at(i)
		else:
			i += 1
