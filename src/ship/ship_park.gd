class_name ShipPark
extends RefCounted
## "New ship" of creative mode (docs/plan-block-size.md): the ship he leaves goes into `user://ships/` as a full
## snapshot, then he flies another one. One file per design, so the same ship is never parked twice. The file the flown
## ship came from (`GameState.parked_from`) is replaced when he leaves it, so editing leaves no old copies behind.

const USER_DIR := "user://ships/"
const EXT := ".json"
## Kept clear between the new ship's box and the cells around it.
const GAP_M := 2.0
const RINGS := 80
## Half width and depth of the first-person view per metre ahead (16:9 at the default field of view), and its ray grid.
const EYE_VIEW_SIDE := 1.37
const EYE_VIEW_DOWN := 0.77
const EYE_RAYS_SIDE := 29
const EYE_RAYS_DOWN := 17

## Overrides `user://ships/` (tests); "" for the real folder.
static var dir_override := ""


static func user_dir() -> String:
	var d := dir_override if dir_override != "" else USER_DIR
	return d if d.ends_with("/") else d + "/"


# --- files -----------------------------------------------------------------------------------------

## "" when `s` is on file, else why not.
static func park(main: Main, s: Ship) -> String:
	const FAILED := "Could not park your ship"
	# A bigger grid would be written but never read back.
	var box := s.grid
	if maxi(box.sx, maxi(box.sy, box.sz)) > GridCodec.MAX_DIM or box.sx * box.sy * box.sz > GridCodec.MAX_CELLS:
		return "Your ship is too large to park"
	var snap := main.save._ship_snapshot(s)
	var file := _key(s.design if s.design != null else s.grid, s.voxel_size) + EXT
	var path := user_dir() + file
	if DirAccess.make_dir_recursive_absolute(user_dir()) != OK:
		return FAILED
	var f := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if f == null:
		return FAILED
	var text := JSON.stringify({"version": 1, "saved": Time.get_unix_time_from_system(), "ship": snap})
	f.store_string(text)
	f.close()
	# A full disk may only show when the file is closed: it is read back before it may replace the good one.
	if FileAccess.get_file_as_string(path + ".tmp") != text or DirAccess.rename_absolute(path + ".tmp", path) != OK:
		remove(path + ".tmp")
		return FAILED
	var from := main.state.parked_from
	if from != "" and from != file:
		remove(user_dir() + from)
	return ""


## The parked ships, newest first: {path, bp, style, length_m, voxel_size, blocks, saved}. `bp` is repaired and ready
## for `swap`. A damaged file is left out.
static func list() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var d := DirAccess.open(user_dir())
	if d == null:
		return out
	for file in d.get_files():
		if file.ends_with(EXT):
			var e := _read(user_dir() + file)
			if not e.is_empty():
				out.append(e)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (a["saved"] as float) > (b["saved"] as float))
	return out


static func remove(path: String) -> void:
	DirAccess.remove_absolute(path)


static func _read(path: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(path)) != OK or not json.data is Dictionary:
		return {}
	var data := json.data as Dictionary
	if not data.get("ship") is Dictionary:
		return {}
	var snap := data["ship"] as Dictionary
	var cells: Variant = snap.get("design", snap.get("grid"))
	var vs: Variant = snap.get("voxel_size")
	if not cells is Dictionary or not vs is float or (vs as float) <= 0.0:
		return {}
	var g := GridCodec.decode(cells as Dictionary)
	if g == null:
		return {}
	_repair(g)
	var built := ShieldSystem._grid_bounds(g).size
	var style: Variant = snap.get("faction")
	var saved: Variant = data.get("saved")
	var bp := {"grid": g, "voxel_size": vs as float, "cockpit": GridCodec.vec_from(snap.get("cockpit")), "own_design": true}
	bp.merge(HullSkin.named_in(snap))
	return {"path": path, "bp": bp, "style": roundi(style as float) if style is float else FactionKits.PLAYER,
		"length_m": built[built.max_axis_index()] * (vs as float), "voxel_size": vs as float, "blocks": g.count,
		"saved": saved as float if saved is float else 0.0}


static func _repair(g: VoxelGrid) -> void:
	for i in g.cells.size():
		if g.cells[i] != 0:
			g.hp[i] = Blocks.HP[g.cells[i]]


## Cells, rotation, paint and block size, wherever the ship lies in its grid.
static func _key(g: VoxelGrid, vs: float) -> String:
	var mn := Vector3i(g.sx, g.sy, g.sz)
	for i in g.cells.size():
		if g.cells[i] != 0:
			mn = mn.min(g.coords(i))
	var data := PackedInt32Array([roundi(vs * 1000.0)])
	for i in g.cells.size():
		if g.cells[i] != 0:
			var c := g.coords(i) - mn
			data.append_array([c.x, c.y, c.z, g.cells[i], g.rot[i], g.paint[i]])
	var bytes := data.to_byte_array()
	if not g.items.is_empty():  # other items, other ship; without items the file names stay as they were
		var held: Array = []
		for c: Vector3i in g.items:
			held.append([c.x - mn.x, c.y - mn.y, c.z - mn.z, g.items[c]])
		held.sort()
		bytes.append_array(var_to_bytes(held))
	var h := HashingContext.new()
	h.start(HashingContext.HASH_SHA1)
	h.update(bytes)
	return h.finish().hex_encode()


# --- the swap --------------------------------------------------------------------------------------

## "" when he may change ships now, else why not.
static func refusal(main: Main) -> String:
	if not main.state.creative:
		return "Only in creative mode"
	if not is_instance_valid(main.player) or not main.player.alive:
		return "There is no ship to change"
	if main.player.is_escape or (main.escape != null and main.escape.active()):
		return "Not from the escape shuttle"
	if main.jump != null and main.jump.state != JumpController.State.IDLE:
		return "Not while jumping"
	return ""


## Parks the ship he flies and puts him into a new one of `bp` with the kit `style`, where the old one was. Build mode
## is left and entered again. `from` names the parked file `bp` comes from. "" when done, else why nothing changed.
static func swap(main: Main, bp: Dictionary, style: int, from := "") -> String:
	var why := refusal(main)
	if why != "":
		return why
	var old := main.player
	# Its items go into the storage first: the parked file holds none, so taking that ship out again makes no second one.
	var purse := BuildPurse.of(main.station, old)
	var items := Fitting.strip(old, purse, main.station, old)
	why = park(main, old)
	if why != "":
		for at: Vector3i in items:
			if Fitting.unstow(purse, items[at] as String, main.station, old):
				old.fit_item(at, items[at] as String)
		return why
	var plain := (bp["grid"] as VoxelGrid).copy()   # a design is taken with its standard parts
	plain.items.clear()
	bp = bp.merged({"grid": plain, "cockpit": eye(plain, bp["cockpit"] as Vector3)}, true)
	replace(main, bp, style, _move_cargo)
	main.state.parked_from = from
	main.state.flown = {}  # a new ship: not one of the list, no name, no debt
	return ""


## Takes the ship he flies out of the world and puts a new one of `bp` with the kit `style` where it was: build mode is
## left and entered again, the old ship's drones go. `fill(old, new)` loads the new one while both exist. Checks nothing
## (the callers do); returns the new ship. Also how boarding works (`Hangar`).
static func replace(main: Main, bp: Dictionary, style: int, fill: Callable) -> Ship:
	var old := main.player
	var helm := Helm.of(main)
	if helm != null:
		helm.stop()
	var building := main.build.active
	# Build mode refuses to start under an open screen.
	var screen := UiModal.top() if building else null
	if building:
		if screen != null:
			UiModal.close(screen)
		main.build.leave()
	var s := main.spawn_ship_here(bp, 0, _place(main, old, bp))
	s.mode = old.mode
	s.ejects = old.ejects
	fill.call(old, s)
	main.state.styles["ship"] = style
	main.set_player(s)
	for n: Node in main.get_tree().get_nodes_in_group(Drone.GROUP):
		var carrier: Variant = (n as Drone).carrier
		if carrier == old:
			n.queue_free()
	old.get_parent().remove_child(old)
	old.queue_free()
	if building:
		if main.build.enter() and main.build.target != s:
			main.build.set_target(s)
		if screen != null:
			UiModal.open(screen)
	return s


## Where the first-person eye sits (cell units): at the cockpit, unless hull lies straight ahead of it (a cruiser's
## biggest pane is set back, a saved blueprint has only its core); then just above everything in front. From either
## spot it rises cell by cell while the lower view still looks through the own hull (a canopy set into the plating).
static func eye(g: VoxelGrid, at: Vector3) -> Vector3:
	var out := _clear_ahead(g, at)
	var solid := VoxelMesher.solid_table()
	while out.y < g.sy + 1.5 and _looks_through(g, out, solid):
		out.y += 1.0
	return out


static func _clear_ahead(g: VoxelGrid, at: Vector3) -> Vector3:
	var c := Vector3i(at.floor())
	var z := c.z
	# Seen from inside, the pane the eye sits in is not drawn.
	while z >= 0 and g.get_at(c.x, c.y, z) == Blocks.GLASS:
		z -= 1
	while z >= 0 and g.get_at(c.x, c.y, z) == 0:
		z -= 1
	if z < 0:
		return at
	var top := c.y
	for x in range(c.x - 1, c.x + 2):
		for k in c.z + 1:
			for y in range(top + 1, g.sy):
				if g.get_at(x, y, k) != 0:
					top = y
	return Vector3(at.x, top + 1.5, at.z)


## True when a ray of the forward-down view leaves a pane into a hull cell: the mesher builds no face between two solid
## cells and a pane seen from inside is not drawn, so such a ray shows the inside of the own ship.
static func _looks_through(g: VoxelGrid, from: Vector3, solid: PackedByteArray) -> bool:
	for i in EYE_RAYS_SIDE:
		for k in EYE_RAYS_DOWN:
			var side := lerpf(-EYE_VIEW_SIDE, EYE_VIEW_SIDE, float(i) / float(EYE_RAYS_SIDE - 1))
			if _ray_looks_through(g, from, Vector3(side, -EYE_VIEW_DOWN * float(k) / float(EYE_RAYS_DOWN - 1), -1.0), solid):
				return true
	return false


## Cell walk along `d` (d.z < 0) up to the first face that is drawn.
static func _ray_looks_through(g: VoxelGrid, from: Vector3, d: Vector3, solid: PackedByteArray) -> bool:
	var c := Vector3i(from.floor())
	var step := Vector3i(int(signf(d.x)), int(signf(d.y)), -1)
	var per := Vector3(absf(1.0 / d.x) if d.x != 0.0 else INF, absf(1.0 / d.y) if d.y != 0.0 else INF, absf(1.0 / d.z))
	var next := Vector3((c.x + maxi(step.x, 0) - from.x) / d.x if d.x != 0.0 else INF,
			(c.y + maxi(step.y, 0) - from.y) / d.y if d.y != 0.0 else INF, (c.z - from.z) / d.z)
	var was := g.get_at(c.x, c.y, c.z)
	while c.z >= 0 and c.y >= 0:
		if next.x < next.y and next.x < next.z:
			c.x += step.x
			next.x += per.x
		elif next.y < next.z:
			c.y += step.y
			next.y += per.y
		else:
			c.z += step.z
			next.z += per.z
		var id := g.get_at(c.x, c.y, c.z)
		if id != 0 and id != Blocks.GLASS and solid[id] != 0:
			return was == Blocks.GLASS
		if was == 0 and id == Blocks.GLASS:
			return false
		was = id
	return false


static func _move_cargo(from: Ship, to: Ship) -> void:
	# Everything comes along, over the size of the new hold if need be: freight of a mission is among it.
	to.load_hold(from.cargo, from.goods)


## Where the body of the new ship goes: facing as the old one, its middle where the old middle was, or in rings around
## it (sideways and up) until its box holds no cell of anything else.
static func _place(main: Main, old: Ship, bp: Dictionary) -> Transform3D:
	var g := bp["grid"] as VoxelGrid
	var vs := bp["voxel_size"] as float
	var box := _box(g)
	var half := box.size * vs * 0.5
	var offset := -Vector3(g.sx, g.sy, g.sz) * 0.5 * vs
	var basis := old.global_basis
	var middle := old.global_transform * (old.origin_offset + _box(old.grid).get_center() * old.voxel_size)
	var bodies: Array[Node] = main.system.get_children()
	if not bodies.has(main.station):
		bodies.append(main.station)
	var spot := middle
	var step := maxf(half.length() * 0.5, 4.0)
	for ring in RINGS:
		var around := maxi(ring * 6, 1)
		var found := false
		for k in around:
			var a := TAU * k / around
			spot = middle + (basis.x * cos(a) + basis.y * sin(a)) * (ring * step)
			if _free(bodies, old, Transform3D(basis, spot), half):
				found = true
				break
		if found:
			break
	return Transform3D(basis, spot - basis * (offset + box.get_center() * vs))


## The occupied cells of `g` as a box in cell units.
static func _box(g: VoxelGrid) -> AABB:
	var mn := Vector3i(g.sx, g.sy, g.sz)
	var mx := Vector3i.ZERO
	for i in g.cells.size():
		if g.cells[i] != 0:
			var c := g.coords(i)
			mn = mn.min(c)
			mx = mx.max(c + Vector3i.ONE)
	return AABB(Vector3(mn), Vector3(mx - mn))


## No cell of another body reaches into the box `half` around `at`.
static func _free(bodies: Array[Node], old: Ship, at: Transform3D, half: Vector3) -> bool:
	for n: Node in bodies:
		var b := n as VoxelBody
		if b == null or b == old or b.grid == null or not b.is_inside_tree() or b.is_queued_for_deletion():
			continue
		var reach := half + Vector3.ONE * (GAP_M + b.voxel_size * 0.5)
		# The box in the cells of `b`: only those are looked at.
		var local := (b.global_transform.affine_inverse() * at) * AABB(-reach, reach * 2.0)
		var lo := Vector3i(((local.position - b.origin_offset) / b.voxel_size).floor()).max(Vector3i.ZERO)
		var hi := Vector3i(((local.end - b.origin_offset) / b.voxel_size).floor()).min(Vector3i(b.grid.sx, b.grid.sy, b.grid.sz) - Vector3i.ONE)
		var to_box := at.affine_inverse() * b.global_transform
		for z in range(lo.z, hi.z + 1):
			for y in range(lo.y, hi.y + 1):
				for x in range(lo.x, hi.x + 1):
					if b.grid.cells[b.grid.index(x, y, z)] == 0:
						continue
					var p := (to_box * (b.origin_offset + (Vector3(x, y, z) + Vector3(0.5, 0.5, 0.5)) * b.voxel_size)).abs()
					if p.x <= reach.x and p.y <= reach.y and p.z <= reach.z:
						return false
	return true
