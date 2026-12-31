class_name TargetPick
extends RefCounted
## Picks what the player looks at as his target (middle mouse button in flight): a ship, station, gate, wreck, crate, asteroid
## field, or the rock under the reticle. The result goes into `Main.nav`, the same target the system map sets. Nothing in the
## simulation reads it; the controller only prefers a picked hostile ship as its soft target.

## How far beside a thing the reticle may stand, in degrees from its edge.
const PICK_DEG := 4.0
## Two candidates closer together than this (degrees) count as equally well aimed at: then rank and distance decide.
const TIE_DEG := 0.25


## Picks along the reticle (along the camera while free look is held). The target picked a second time is dropped.
## True when the target changed.
static func pick(m: Main) -> bool:
	if m == null or m.system == null or m.scan == null or m.nav == null or not is_instance_valid(m.player) or not m.player.alive:
		return false
	if not is_instance_valid(m.cam) or not is_instance_valid(m.ctrl):
		return false
	var dir := -m.ctrl.aim.z
	if m.ctrl.free_look.length() > 0.02:
		dir = -m.cam.global_basis.z
	var list := candidates(m)
	var i := best(list, m.cam.global_position, dir)
	if i < 0:
		return false
	var it := list[i]
	var key := it["key"] as String
	var sys := m.state.current_system
	if m.nav.valid(sys) and m.nav.key == key:
		m.nav.clear()
		return true
	var ref := it["ref"] as WeakRef
	var node := ref.get_ref() as Node if ref != null else null
	if node != null:
		m.nav.set_node(it["kind"] as int, key, node, it["name"] as String, sys)
	else:
		m.nav.set_point(it["kind"] as int, key, it.get("to", it["pos"]) as Vector3, it["name"] as String, sys)
	return true


## Everything that can be picked now: {kind, key, ref, pos, name, size (radius in m), rank (lower wins a tie), exact (only
## when the reticle is on it)}.
static func candidates(m: Main) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	m.scan.dirty = true   # a ship may have moved since the radar last looked
	for it in m.scan.items(m):
		var ref := it["ref"] as WeakRef
		var node := ref.get_ref() as Node if ref != null else null
		if node is Drone and (it["stance"] as int) == MapMath.Stance.OWN:
			continue
		var kind := it["kind"] as int
		var at := it.get("aim", it["pos"]) as Vector3
		var size := size_of(node)
		if it.has("size"):   # a building site: never so wide that it takes every direction
			size = minf(it["size"] as float, m.cam.global_position.distance_to(at) * 0.5)
		out.append({"kind": kind, "key": it["key"], "ref": ref, "pos": at, "to": it["pos"], "name": label_of(it), "size": size,
			"rank": 0 if kind == MapMath.K_SHIP or (it["key"] as String).begins_with("loot:") else (3 if kind == MapMath.K_FIELD else 1), "exact": false})
	for ro: Variant in m.system.rocks:
		if not is_instance_valid(ro):
			continue
		var b := ro as VoxelBody
		if b == null or not b.is_inside_tree() or b.is_queued_for_deletion() or b.grid == null:
			continue
		out.append({"kind": MapMath.K_FIELD, "key": "rock:%d" % b.get_instance_id(), "ref": weakref(b), "pos": Sensors.pos_of(b),
			"name": "Asteroid", "size": size_of(b), "rank": 2, "exact": true})
	return out


## "Pirate", "Cranefolk Freighter", "Trade post": a ship says whose it is.
static func label_of(it: Dictionary) -> String:
	var name := it["name"] as String
	if (it["kind"] as int) != MapMath.K_SHIP:
		return name
	var whose := it.get("fname", "") as String
	if name == "Ship":
		return whose if whose != "" else name
	return "%s %s" % [whose, name] if whose != "" and whose != "Independent" else name


## Half of the longest side of a body in metres, 0 for anything without a grid.
static func size_of(node: Node) -> float:
	var b := node as VoxelBody
	if b == null or b.grid == null:
		return 0.0
	return maxi(b.grid.sx, maxi(b.grid.sy, b.grid.sz)) * 0.5 * b.voxel_size


## Index of the candidate the ray from `origin` along `dir` means, -1 when none is within `PICK_DEG`. What counts is the angle
## to the edge of a thing, so a big station is hit anywhere on it and a small ship in front of it still wins.
static func best(list: Array[Dictionary], origin: Vector3, dir: Vector3) -> int:
	var found := -1
	var found_off := INF
	var found_rank := 0
	var found_dist := INF
	for i in list.size():
		var it := list[i]
		var d := (it["pos"] as Vector3) - origin
		var dist := d.length()
		if dist < 0.01:
			continue
		var size := it["size"] as float
		var exact := it["exact"] as bool
		if size >= dist and exact:
			continue   # the camera is inside its circle: every direction would hit it
		var edge := rad_to_deg(asin(clampf(size / dist, 0.0, 1.0)))
		var off := maxf(rad_to_deg(dir.angle_to(d)) - edge, 0.0)
		if off > (0.0 if exact else PICK_DEG):
			continue
		var rank := it["rank"] as int
		var better := off < found_off - TIE_DEG
		if not better and absf(off - found_off) <= TIE_DEG:
			better = rank < found_rank or (rank == found_rank and dist < found_dist)
		if better:
			found = i
			found_off = off
			found_rank = rank
			found_dist = dist
	return found
