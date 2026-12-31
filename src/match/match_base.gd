class_name MatchBase
extends RefCounted
## The station of one side of a match: the starter station plus the guns of `data/match/base.vxbp`. A blueprint file
## never carries a core, so it cannot hold the whole station: it is a `VoxelClip` of the added cells only, with its min
## corner in the extra key "origin" (cells of the starter station's grid). `tools/diag_siege.gd --write` makes it.

const FILE := "res://data/match/base.vxbp"
const CENTRE_CELL := Vector3i(Blueprints.ST_CX, Blueprints.ST_CY, Blueprints.ST_CZ)


## A fresh base blueprint (a station takes the grid as it is: one per base).
static func blueprint(path := FILE) -> Dictionary:
	var bp := Blueprints.station()
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	var dict := d as Dictionary if d is Dictionary else {}
	var clip := VoxelClip.from_dict(dict)
	var o := dict.get("origin", []) as Array
	if clip == null or o.size() != 3:
		push_error("MatchBase: cannot read " + path)
		return bp
	var g := bp["grid"] as VoxelGrid
	var placed := clip.cells_at(Vector3i(int(o[0] as float), int(o[1] as float), int(o[2] as float)))
	var cells := placed["cells"] as Array[Vector3i]
	var ids := placed["ids"] as PackedByteArray
	var rots := placed["rots"] as PackedByteArray
	var paints := placed["paints"] as PackedByteArray
	for k in cells.size():
		var c := cells[k]
		if not g.inside(c.x, c.y, c.z) or g.get_at(c.x, c.y, c.z) != 0:
			push_error("MatchBase: %s does not fit the starter station at %s" % [path, c])
			continue
		g.set_at(c.x, c.y, c.z, ids[k], Blocks.default_shade(ids[k]), rots[k], paints[k])
	return bp


## The starter station with one `cannon_m` per place (anchor cell from the station's centre).
static func with_guns(places: Array) -> Dictionary:
	var bp := Blueprints.station()
	var g := bp["grid"] as VoxelGrid
	for p: Vector3i in places:
		if not Modules.stamp(g, CENTRE_CELL + p, Blocks.CANNON_M, 0):
			push_error("MatchBase: no room for a gun at %s" % p)
	return bp


## Writes what `bp` adds to the starter station as the base file.
static func write(bp: Dictionary, path := FILE) -> Error:
	var plain := Blueprints.station()["grid"] as VoxelGrid
	var g := bp["grid"] as VoxelGrid
	var added := VoxelGrid.new(g.sx, g.sy, g.sz)
	var mn := Vector3i(g.sx, g.sy, g.sz)
	var mx := -Vector3i.ONE
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				var id := g.get_at(x, y, z)
				if id == 0 or plain.get_at(x, y, z) != 0:
					continue
				var i := g.index(x, y, z)
				added.set_at(x, y, z, id, g.shade[i], g.rot[i], g.paint[i])
				mn = mn.min(Vector3i(x, y, z))
				mx = mx.max(Vector3i(x, y, z))
	var clip := VoxelClip.from_region(added, mn, mx)
	if clip == null or clip.count() == 0:
		return ERR_INVALID_DATA
	clip.voxel_size = bp.get("voxel_size", 1.0) as float
	clip.kind = "station"
	var d := clip.to_dict()
	d["name"] = "Match base"
	d["origin"] = [mn.x, mn.y, mn.z]
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(d) + "\n")
	return OK


## Puts a base of `side` into the current system: own team, empty storage, turrets as on the home station.
static func spawn(m: Main, side: int, bp: Dictionary, xf: Transform3D) -> Station:
	var s := Station.new()
	s.name = "MatchBase%d" % side
	m.system.add_child(s)
	s.global_transform = xf
	s.setup_station(bp)
	s.team = Teams.FIRST_SIDE + side   # after setup_station, which sets 0
	for item: String in s.storage:
		s.storage[item] = 0.0
	s.reset_physics_interpolation()
	m._dress(s)
	var ts := TurretSystem.new()
	ts.name = "TurretSystem"
	ts.owner_body = s
	ts.team = s.team
	s.add_child(ts)
	return s
