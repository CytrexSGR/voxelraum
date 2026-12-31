class_name BuildPlan
extends RefCounted
## The one plan of a box fill, a sized block, a matched face, a dragged line and a box clear (docs/plan-build-step.md
## rule 8): the preview and the action read the same cells, price, refusal and skipped count. Works on the build mode's
## current target and mirror planes and changes nothing.

var id := 0
## What gets built (or cleared), after connection and mirror images.
var cells: Array[Vector3i] = []
## The whole cubes of large pieces among them, [x, y, z of the low corner, blocks per side] each.
var pieces: Array[Vector4i] = []
## Every empty cell that was asked for, mirror images included: what a refused plan shows.
var found: Array[Vector3i] = []
var ids := PackedByteArray()
var rots := PackedByteArray()
var paints := PackedByteArray()
var cost: Dictionary = {}
## A matched face: the blocks of the flat face it covers (up to the cap), as keys.
var region: Dictionary = {}
## Empty cells left out because nothing connects them.
var skipped := 0
## Refused before the command ("" = fine).
var why := ""
## What the command would refuse: money, the ship's limits, another body, a split.
var host_why := ""
## Whether the storage held `cost` when the plan was made.
var affordable := true


func refusal() -> String:
	return why if why != "" else host_why


func skipped_text() -> String:
	return "%d skipped (not connected)" % skipped if skipped > 0 else ""


## The inclusive box [a, b] and its mirror images filled with `block` (plain blocks and props). With `n` above 1 the box
## is filled with pieces of `n` on the raster of its low corner (docs/plan-parts.md rule 7).
static func box(build: BuildMode, a: Vector3i, b: Vector3i, block: int, n := 1) -> BuildPlan:
	var p := _start(build, block)
	if p.why != "":
		return p
	# The box and its mirror images (one box without symmetry): every cell once, the first box that holds it wins.
	var boxes := build._sym_boxes(a, b)
	var cap := Tuning.g().build_max_cells
	var empties := 0
	for bx in boxes:
		if BuildMode._volume(bx[0] as Vector3i, bx[1] as Vector3i) > BuildMode.BOX_WALK_MAX:
			p.why = "Box too big"
			return p
		empties += build._count_empty(bx[0] as Vector3i, bx[1] as Vector3i)
	if empties == 0:
		p.why = "The box is already full"
		return p
	if boxes.size() == 1 and empties > cap:
		p.why = "Too many cells: %d (limit %d)" % [empties, cap]
		return p
	if n > 1:
		var low := a.min(b)
		p._add_pieces(build, BuildPieces.cut(build._walk_box(low, a.max(b), true), low, n))
		return p
	var base_rot := build.module_rot(build.place_normal) if Blocks.is_prop(block) else 0
	var cand: Array[Vector3i] = []
	var cand_rot := PackedByteArray()
	var seen := {}
	for bx in boxes:
		var rot := BuildMode.image_rot(base_rot, bx[2] as int) if Blocks.is_prop(block) else 0
		for c in build._walk_box(bx[0] as Vector3i, bx[1] as Vector3i, true):
			if not seen.has(c):
				seen[c] = true
				cand.append(c)
				cand_rot.append(rot)
	p._finish(build, cand, cand_rot)
	return p


## One large piece of `n` with its low corner at `low` (docs/plan-parts.md rule 2): whole or not at all.
static func piece(build: BuildMode, low: Vector3i, n: int, block: int) -> BuildPlan:
	var p := _start(build, block)
	var prim := Vector4i(low.x, low.y, low.z, n)
	if p.why == "":
		if not BuildPieces.is_free(build.target.grid, low, n):
			p.why = "No room for a %dx%dx%d piece" % [n, n, n]
		elif build._connected(Pieces.cube(low, n)).count(1) == 0:
			p.why = "Not connected"
	if p.why != "":
		p.pieces.append(prim)   # the red ghost
	else:
		p._add_pieces(build, [prim] as Array[Vector4i])
	return p


## One stretch of a dragged row of whole pieces: the free cubes of `n` at `lows`, and their mirror images.
static func row(build: BuildMode, lows: Array[Vector3i], n: int, block: int) -> BuildPlan:
	var p := _start(build, block)
	if p.why != "":
		return p
	var prims: Array[Vector4i] = []
	for low in lows:
		prims.append(Vector4i(low.x, low.y, low.z, n))
	p._add_pieces(build, prims)
	return p


## One layer per `depth` on the flat face of plain blocks around `hit` that looks along `normal`, plus mirror images. With
## `n` above 1 the layers are filled with pieces of `n`, on the raster of the piece at `hit`, else of the face's low corner.
static func face(build: BuildMode, hit: Vector3i, normal: Vector3i, depth: int, block: int, n := 1) -> BuildPlan:
	var p := _start(build, block)
	if p.why != "":
		return p
	var cap := Tuning.g().build_max_cells
	@warning_ignore("integer_division")
	var flat := BuildCursor.face_region(build.target.grid, hit, normal, cap / maxi(depth, 1))
	var wanted: Array[Vector3i] = []
	for c: Vector3i in flat["cells"]:
		p.region[c] = true
		for k in range(1, depth + 1):
			wanted.append(c + normal * k)
	if n > 1 and not (flat["over"] as bool):
		var g := build.target.grid
		var raster := Pieces.low_of(g, hit)
		if Pieces.code_at(g, hit) == 0:
			for c: Vector3i in flat["cells"]:
				raster = raster.min(c)
		var axis := normal.abs().max_axis_index()
		raster[axis] = hit[axis] + 1 if normal[axis] > 0 else hit[axis] - n   # flush on the face
		var empty: Array[Vector3i] = []
		empty.assign(wanted.filter(func(c: Vector3i) -> bool: return g.get_at(c.x, c.y, c.z) == 0))
		p._add_pieces(build, BuildPieces.cut(empty, raster, n))
		return p
	var cand := p._with_images(build, wanted)
	if flat["over"] as bool:
		p.found = cand
		p.why = "Too many cells: more than %d (limit %d)" % [cap, cap]
		return p
	var zero := PackedByteArray()
	zero.resize(cand.size())
	p._finish(build, cand, zero)
	return p


## The empty cells among `wanted` and their mirror images: one stretch of a dragged line.
static func line(build: BuildMode, wanted: Array[Vector3i], block: int) -> BuildPlan:
	var p := _start(build, block)
	if p.why != "":
		return p
	var cand := p._with_images(build, wanted)
	var zero := PackedByteArray()
	zero.resize(cand.size())
	p._finish(build, cand, zero)
	return p


## What clearing the inclusive box [a, b] and its mirror images takes (the CORE stays).
static func clearing(build: BuildMode, a: Vector3i, b: Vector3i) -> BuildPlan:
	var p := BuildPlan.new()
	var g := build.target.grid
	var core_seen := false
	var seen := {}
	for bx in build._sym_boxes(a, b):
		if BuildMode._volume(bx[0] as Vector3i, bx[1] as Vector3i) > BuildMode.BOX_WALK_MAX:
			p.why = "Box too big"
			return p
		for c in build._walk_box(bx[0] as Vector3i, bx[1] as Vector3i, false):
			if seen.has(c):
				continue
			seen[c] = true
			if g.get_at(c.x, c.y, c.z) == Blocks.CORE:
				core_seen = true
			else:
				p.cells.append(c)
	if p.cells.is_empty():
		p.why = "The core stays" if core_seen else "Nothing to clear"
	return p


## The split check of a clear plan, for the preview only (the command makes its own).
func check_split(build: BuildMode) -> void:
	if why == "" and build.target.would_disconnect_cells(build._removal_plan(cells)["cells"] as Array[Vector3i]):
		host_why = "That would split the structure"


static func _start(build: BuildMode, block: int) -> BuildPlan:
	var p := BuildPlan.new()
	p.id = block
	if build.target == null or build.station == null:
		p.why = "No target"
	elif BuildMode.is_unit(block) and not Blocks.is_prop(block):
		p.why = "Box fill takes plain blocks and props, not modules"
	elif not Economy.buildable(block):
		p.why = "Not buildable"
	elif build.is_locked(block):
		p.why = build.lock_text(block)
	return p


## The empty cells of `wanted` and of their mirror images, each once.
func _with_images(build: BuildMode, wanted: Array[Vector3i]) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var seen := {}
	var g := build.target.grid
	for w in wanted:
		var all := build._sym_images(w)
		all.push_front(w)
		for c in all:
			if not seen.has(c) and g.get_at(c.x, c.y, c.z) == 0:
				seen[c] = true
				out.append(c)
	return out


## The empty cubes `prims` ([x, y, z of the low corner, side]) and then their mirror images (rule 8): the image of a piece
## is a piece; where it overlaps what is already taken, its still free cells go in as single blocks.
func _add_pieces(build: BuildMode, prims: Array[Vector4i]) -> void:
	var g := build.target.grid
	var cand: Array[Vector3i] = []
	var cand_rot := PackedByteArray()
	var seen := {}
	var masks: Array[int] = [0]
	masks.append_array(build._sym_masks())
	var pivots := build._pivots(build.target)
	for m in masks:
		for prim in prims:
			var side := prim.w
			var low := Vector3i(prim.x, prim.y, prim.z)
			if m != 0:
				low = BuildMode._flip(low, m, pivots).min(BuildMode._flip(low + Vector3i.ONE * (side - 1), m, pivots))
			var cube := Pieces.cube(low, side)
			var free: Array[int] = []
			for k in cube.size():
				if not seen.has(cube[k]) and g.get_at(cube[k].x, cube[k].y, cube[k].z) == 0:
					free.append(k)
			var whole := free.size() == cube.size()
			var codes := Pieces.codes(side)
			for k in free:
				seen[cube[k]] = true
				cand.append(cube[k])
				cand_rot.append(codes[k] if whole else 0)
			if whole and side > 1:
				pieces.append(Vector4i(low.x, low.y, low.z, side))
	_finish(build, cand, cand_rot)
	if not cells.is_empty() and skipped > 0:
		var kept := {}
		for c in cells:
			kept[c] = true
		pieces.assign(pieces.filter(func(q: Vector4i) -> bool: return kept.has(Vector3i(q.x, q.y, q.z))))


## Keeps the candidates that connect to the body, prices them and asks what would refuse them.
func _finish(build: BuildMode, cand: Array[Vector3i], cand_rot: PackedByteArray) -> void:
	found = cand
	if cand.is_empty():
		why = "The box is already full"
		return
	var flags := build._connected(cand)
	for k in cand.size():
		if flags[k] == 1:
			cells.append(cand[k])
			rots.append(cand_rot[k])
	if cells.is_empty():
		why = "Not connected: %d cells skipped" % cand.size()
		return
	skipped = cand.size() - cells.size()
	ids.resize(cells.size())
	paints.resize(cells.size())
	ids.fill(id)
	paints.fill(build._paint() if Blocks.PAINTABLE[id] else 0)
	cost = build.plan_cost(cells, ids, rots)
	affordable = build.purse().can_afford(cost)
	var cap := Tuning.g().build_max_cells
	if cells.size() > cap:
		why = "Too many cells: %d (limit %d)" % [cells.size(), cap]
		return
	host_why = build._budget(cost, cells.size(), false, cells, null, ids)
	if host_why == "" and build._cells_blocked(cells):
		host_why = "Blocked"
