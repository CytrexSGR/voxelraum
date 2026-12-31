class_name MountMeshes
## Procedural placeholder meshes for mounts (docs/plan-build-2.md, decision 2), registered with MeshSlots so
## that a GLB dropped into assets/meshes/ replaces them without code.
## Surfaces are named `metal`, `accent`, `glow` (the kit material is chosen by name). Design scale: metres
## for a body voxel of `MountSystem.DESIGN_VS[key]` (turret 1.0 m, laser 0.5 m, thruster 1.0 m); the mount
## system scales by voxel_size / design voxel size. Barrel forward = -Z, origin at the part's pivot.
## The barrel tips sit where `Modules.muzzle` says (turret 1.8 voxels, laser 0.6 voxels from the pivot).

const KEYS: Array[String] = ["turret_base", "turret_barrel", "laser_base", "laser_barrel", "thruster_nozzle",
	"mining_laser_base", "mining_laser_barrel", "thruster_l_nozzle"]
## Combat 2 weapons (docs/plan-combat-2.md, K5): every key has its own base and barrel builder, readable by
## silhouette: laser = slender lens barrel, cannon = thick barrel with a cross muzzle brake, rail = twin rails
## with a cyan strip, launcher = box with a tube grid, torpedo = one big maw, PD = gatling cluster, flak = twin
## flared barrels with a drum. S sits on a 0.5 m voxel, M on 1 m, L on a 5 m socket. A GLB in assets/meshes/
## replaces any of them without code. Projectile and missile meshes (`proj_*`, `missile_*`, `torpedo`) are
## placeholders for the pools (K1, K2), forward = -Z, origin at the centre.
const COMBAT_KEYS: Array[String] = ["cannon_s", "missile_s", "pd_s", "cannon_m", "missile_m", "flak_m",
	"laser_l", "rail_l", "torpedo_l"]
const PROJECTILE_KEYS: Array[String] = ["proj_tracer", "proj_slug", "proj_flak", "missile_s", "missile_m", "torpedo"]
## Stage 2(a) hangars (docs/plan-hangar.md, track A): a frame (rim, deck with landing marks and guide lights) and two door leaves per
## size. The shell voxels draw the box of the bay; these parts sit on its open top face, origin at the bay mouth (`Modules.bay_mouth`),
## +Y out of the face. A leaf's origin is its OUTER edge and it reaches towards the middle, so the mount system opens it by scaling
## its X down (the leaf folds into the rim) and needs no negative scale. Design voxel 1.0 m: S is 3 m across, M is 5 m.
const HANGAR_KEYS: Array[String] = ["hangar_s", "hangar_m"]

static var _registered := false


## Registers every builder once (idempotent).
static func ensure_registered() -> void:
	if _registered:
		return
	_registered = true
	MeshSlots.register("turret_base", build_turret_base)
	MeshSlots.register("turret_barrel", build_turret_barrel)
	MeshSlots.register("laser_base", build_laser_base)
	MeshSlots.register("laser_barrel", build_laser_barrel)
	MeshSlots.register("thruster_nozzle", build_thruster_nozzle)
	MeshSlots.register("mining_laser_base", build_mining_base)
	MeshSlots.register("mining_laser_barrel", build_mining_barrel)
	MeshSlots.register("thruster_l_nozzle", build_thruster_l_nozzle)
	for k in COMBAT_KEYS:
		MeshSlots.register(k + "_base", build_weapon_base.bind(k))
		MeshSlots.register(k + "_barrel", build_weapon_barrel.bind(k))
	for k in PROJECTILE_KEYS:
		MeshSlots.register(k, build_projectile.bind(k))
	MeshSlots.register("shield_emitter", build_shield_emitter)
	for k in HANGAR_KEYS:
		MeshSlots.register(k + "_frame", build_hangar_frame.bind(k))
		MeshSlots.register(k + "_door_l", build_hangar_door.bind(k, -1.0))
		MeshSlots.register(k + "_door_r", build_hangar_door.bind(k, 1.0))


## Small hand-rolled mesh builder: every triangle is oriented by an outward hint, so shapes need no winding
## care. Three surfaces: metal, accent, glow (only those with triangles are emitted, in that order).
class Builder extends RefCounted:
	const SURFACES: Array[String] = ["metal", "accent", "glow"]
	## Faces that meet at less than this angle (degrees) read as one rounded surface: no edge between them.
	const SHARP_DEGREES := 35.0
	var _tris: Dictionary = {"metal": PackedVector3Array(), "accent": PackedVector3Array(), "glow": PackedVector3Array()}
	var _face_of: Dictionary = {"metal": PackedInt32Array(), "accent": PackedInt32Array(), "glow": PackedInt32Array()}
	## Outline of every triangle or quad as added (3 or 4 corners): the edges the look wears and rounds.
	var _faces: Array[PackedVector3Array] = []

	## One triangle; flipped when its front normal points against `hint`.
	func tri(surface: String, a: Vector3, b: Vector3, c: Vector3, hint: Vector3) -> void:
		_faces.append(PackedVector3Array([a, b, c]))
		_add(surface, a, b, c, hint)

	func _add(surface: String, a: Vector3, b: Vector3, c: Vector3, hint: Vector3) -> void:
		var face_of: PackedInt32Array = _face_of[surface]
		face_of.append(_faces.size() - 1)
		_face_of[surface] = face_of
		var arr: PackedVector3Array = _tris[surface]
		# Godot front faces are clockwise: the front normal is (c - a) x (b - a).
		var n := (c - a).cross(b - a)
		if n.dot(hint) < 0.0:
			arr.append(a)
			arr.append(c)
			arr.append(b)
		else:
			arr.append(a)
			arr.append(b)
			arr.append(c)
		_tris[surface] = arr

	## Planar quad a b c d (any winding), `hint` = outward direction.
	func quad(surface: String, a: Vector3, b: Vector3, c: Vector3, d: Vector3, hint: Vector3) -> void:
		_faces.append(PackedVector3Array([a, b, c, d]))
		_add(surface, a, b, c, hint)
		_add(surface, a, c, d, hint)

	## Axis-aligned box from `centre` and `size`.
	func box(surface: String, centre: Vector3, size: Vector3) -> void:
		var h := size * 0.5
		quad(surface, _c(centre, h, 1, -1, -1), _c(centre, h, 1, 1, -1), _c(centre, h, 1, 1, 1), _c(centre, h, 1, -1, 1), Vector3.RIGHT)
		quad(surface, _c(centre, h, -1, -1, -1), _c(centre, h, -1, 1, -1), _c(centre, h, -1, 1, 1), _c(centre, h, -1, -1, 1), Vector3.LEFT)
		quad(surface, _c(centre, h, -1, 1, -1), _c(centre, h, 1, 1, -1), _c(centre, h, 1, 1, 1), _c(centre, h, -1, 1, 1), Vector3.UP)
		quad(surface, _c(centre, h, -1, -1, -1), _c(centre, h, 1, -1, -1), _c(centre, h, 1, -1, 1), _c(centre, h, -1, -1, 1), Vector3.DOWN)
		quad(surface, _c(centre, h, -1, -1, 1), _c(centre, h, 1, -1, 1), _c(centre, h, 1, 1, 1), _c(centre, h, -1, 1, 1), Vector3.BACK)
		quad(surface, _c(centre, h, -1, -1, -1), _c(centre, h, 1, -1, -1), _c(centre, h, 1, 1, -1), _c(centre, h, -1, 1, -1), Vector3.FORWARD)

	static func _c(centre: Vector3, h: Vector3, sx: float, sy: float, sz: float) -> Vector3:
		return centre + Vector3(h.x * sx, h.y * sy, h.z * sz)

	## Box between two points (a beam), `w` thick; any direction.
	func beam(surface: String, a: Vector3, b: Vector3, w: float) -> void:
		var axis := (b - a)
		var len := axis.length()
		if len < 1e-6:
			return
		var z := axis / len
		var up := Vector3.UP if absf(z.dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
		var x := up.cross(z).normalized()
		var y := z.cross(x)
		var hw := w * 0.5
		var ring: Array[Vector3] = [x * hw + y * hw, -x * hw + y * hw, -x * hw - y * hw, x * hw - y * hw]
		for i in 4:
			var j := (i + 1) % 4
			var mid := (ring[i] + ring[j]) * 0.5
			quad(surface, a + ring[i], a + ring[j], b + ring[j], b + ring[i], mid)
		quad(surface, a + ring[0], a + ring[1], a + ring[2], a + ring[3], -z)
		quad(surface, b + ring[0], b + ring[1], b + ring[2], b + ring[3], z)

	## Frustum along an axis ("x", "y" or "z"): radius `r0` at `base` and `r1` at `base + h * axis`.
	## `caps`: close both ends. `inward`: the side faces look at the axis (inner skin of a bell).
	func frustum(surface: String, base: Vector3, r0: float, r1: float, h: float, sides: int, axis: String = "y",
			caps := true, inward := false) -> void:
		var ax := Vector3.UP
		var u := Vector3.RIGHT
		var v := Vector3.BACK
		if axis == "z":
			ax = Vector3.BACK
			v = Vector3.UP
		elif axis == "-z":
			ax = Vector3.FORWARD
			v = Vector3.UP
		elif axis == "x":
			ax = Vector3.RIGHT
			u = Vector3.UP
		var top := base + ax * h
		var dir_sign := -1.0 if inward else 1.0
		for i in sides:
			var a0 := TAU * float(i) / float(sides)
			var a1 := TAU * float(i + 1) / float(sides)
			var d0 := u * cos(a0) + v * sin(a0)
			var d1 := u * cos(a1) + v * sin(a1)
			var p0 := base + d0 * r0
			var p1 := base + d1 * r0
			var q0 := top + d0 * r1
			var q1 := top + d1 * r1
			var mid := (d0 + d1) * 0.5 * dir_sign
			quad(surface, p0, p1, q1, q0, mid)
			if caps:
				if r0 > 0.0:
					tri(surface, base, p0, p1, -ax)
				if r1 > 0.0:
					tri(surface, top, q0, q1, ax)

	## Annulus (flat ring) in the plane normal to `axis`, facing `facing` (+1 or -1 along the axis).
	func annulus(surface: String, centre: Vector3, r_in: float, r_out: float, sides: int, axis: String, facing: float) -> void:
		var ax := Vector3.UP
		var u := Vector3.RIGHT
		var v := Vector3.BACK
		if axis == "z":
			ax = Vector3.BACK
			v = Vector3.UP
		elif axis == "x":
			ax = Vector3.RIGHT
			u = Vector3.UP
		for i in sides:
			var a0 := TAU * float(i) / float(sides)
			var a1 := TAU * float(i + 1) / float(sides)
			var d0 := u * cos(a0) + v * sin(a0)
			var d1 := u * cos(a1) + v * sin(a1)
			quad(surface, centre + d0 * r_in, centre + d1 * r_in, centre + d1 * r_out, centre + d0 * r_out, ax * facing)

	## CUSTOM0 (4 floats per vertex) of a triangle list made elsewhere (PartModels): the edge distances `commit` writes.
	static func edge_custom(verts: PackedVector3Array) -> PackedFloat32Array:
		var b := Builder.new()
		for i in range(0, verts.size(), 3):
			b._faces.append(verts.slice(i, i + 3))
		var sharp := b._sharp_edges()
		var out := PackedFloat32Array()
		for i in verts.size():
			@warning_ignore("integer_division")
			var f := i / 3
			var d := b._edge_distances(verts[i], f, sharp[f])
			out.append_array(PackedFloat32Array([d.r, d.g, d.b, d.a]))
		return out

	func triangle_count() -> int:
		var n := 0
		for s in SURFACES:
			n += (_tris[s] as PackedVector3Array).size() / 3
		return n

	## ArrayMesh with one named surface per non-empty group, flat normals. CUSTOM0 (4 floats) = distance in metres to each
	## edge of the face plus 1, for surface_kit.gdshader; edges that are not sharp are far away.
	func commit() -> ArrayMesh:
		var sharp := _sharp_edges()
		var mesh := ArrayMesh.new()
		for s in SURFACES:
			var arr: PackedVector3Array = _tris[s]
			if arr.is_empty():
				continue
			var face_of: PackedInt32Array = _face_of[s]
			var st := SurfaceTool.new()
			st.begin(Mesh.PRIMITIVE_TRIANGLES)
			st.set_custom_format(0, SurfaceTool.CUSTOM_RGBA_FLOAT)
			st.set_smooth_group(-1)
			for i in arr.size():
				st.set_custom(0, _edge_distances(arr[i], face_of[i / 3], sharp[face_of[i / 3]]))
				st.add_vertex(arr[i])
			st.generate_normals()
			st.commit(mesh)
			mesh.surface_set_name(mesh.get_surface_count() - 1, s)
		return mesh

	## Per face a bit mask of its sharp edges (bit k = from corner k to the next).
	func _sharp_edges() -> PackedInt32Array:
		var normals := PackedVector3Array()
		var by_edge: Dictionary = {}   # edge -> faces that have it
		for f in _faces.size():
			var p := _faces[f]
			var n := (p[2] - p[0]).cross(p[1] - p[0])
			if p.size() == 4 and n.length_squared() < 1e-12:
				n = (p[3] - p[1]).cross(p[2] - p[1])
			normals.append(n.normalized())
			for k in p.size():
				var key := _edge_key(p[k], p[(k + 1) % p.size()])
				if not by_edge.has(key):
					by_edge[key] = PackedInt32Array()
				var list: PackedInt32Array = by_edge[key]
				list.append(f)
				by_edge[key] = list
		var limit := cos(deg_to_rad(SHARP_DEGREES))
		var out := PackedInt32Array()
		for f in _faces.size():
			var p := _faces[f]
			var mask := 0
			for k in p.size():
				var smooth := false
				for other: int in by_edge[_edge_key(p[k], p[(k + 1) % p.size()])] as PackedInt32Array:
					# The hint of a face may turn its winding either way, so only the angle between the planes counts.
					smooth = smooth or (other != f and absf(normals[f].dot(normals[other])) > limit)
				if not smooth:
					mask |= 1 << k
			out.append(mask)
		return out

	func _edge_distances(at: Vector3, face: int, mask: int) -> Color:
		var p := _faces[face]
		var d: Array[float] = [11.0, 11.0, 11.0, 11.0]
		for k in p.size():
			var along := p[(k + 1) % p.size()] - p[k]
			if mask & (1 << k) != 0 and along.length_squared() > 1e-10:
				d[k] = 1.0 + (at - p[k]).cross(along.normalized()).length()
		return Color(d[0], d[1], d[2], d[3])

	static func _edge_key(a: Vector3, b: Vector3) -> Array:
		var x := Vector3i((a * 2000.0).round())
		var y := Vector3i((b * 2000.0).round())
		return [x, y] if x < y else [y, x]


# --- turret (design voxel 1.0 m, socket 3x1x3, base pivot on the socket top) ----------------

static func build_turret_base() -> Mesh:
	var b := Builder.new()
	b.frustum("metal", Vector3.ZERO, 1.2, 1.05, 0.30, 8)           # armoured ring, 2.4 m wide
	b.frustum("accent", Vector3(0, 0.04, 0), 1.215, 1.215, 0.07, 8, "y", false)  # warning band
	b.frustum("metal", Vector3(0, 0.30, 0), 0.75, 0.6, 0.45, 8)    # pedestal
	b.box("metal", Vector3(-0.58, 1.0, 0), Vector3(0.2, 0.7, 0.62))  # yoke arms, barrel pivot at y 1.1
	b.box("metal", Vector3(0.58, 1.0, 0), Vector3(0.2, 0.7, 0.62))
	b.box("metal", Vector3(0, 0.82, 0.0), Vector3(1.0, 0.14, 0.5))   # yoke bridge
	return b.commit()


static func build_turret_barrel() -> Mesh:
	var b := Builder.new()
	b.box("metal", Vector3(0, 0, -0.1), Vector3(0.86, 0.5, 0.8))     # trunnion housing between the yoke arms
	for x: float in [-0.22, 0.22]:
		b.frustum("metal", Vector3(x, 0, -0.3), 0.1, 0.085, 1.3, 8, "-z", false)      # tube z -0.3 .. -1.6
		b.frustum("accent", Vector3(x, 0, -1.6), 0.125, 0.125, 0.12, 8, "-z", true)   # muzzle band
		b.frustum("glow", Vector3(x, 0, -1.72), 0.055, 0.055, 0.08, 6, "-z", true)    # tip glow, ends at -1.8
	return b.commit()


# --- ship laser (design voxel 0.5 m, 1x1x1 socket) ------------------------------------------

static func build_laser_base() -> Mesh:
	var b := Builder.new()
	b.frustum("metal", Vector3.ZERO, 0.22, 0.17, 0.08, 8)
	b.frustum("accent", Vector3(0, 0.02, 0), 0.225, 0.225, 0.025, 8, "y", false)
	b.box("metal", Vector3(-0.115, 0.125, 0), Vector3(0.05, 0.13, 0.14))   # yoke, barrel pivot at y 0.175
	b.box("metal", Vector3(0.115, 0.125, 0), Vector3(0.05, 0.13, 0.14))
	return b.commit()


static func build_laser_barrel() -> Mesh:
	var b := Builder.new()
	b.box("metal", Vector3(0, 0, -0.04), Vector3(0.14, 0.11, 0.2))
	b.frustum("metal", Vector3(0, 0, -0.07), 0.045, 0.035, 0.185, 8, "-z", false)  # tube z -0.07 .. -0.255
	b.frustum("accent", Vector3(0, 0, -0.255), 0.055, 0.055, 0.03, 8, "-z", true)
	b.frustum("glow", Vector3(0, 0, -0.285), 0.028, 0.028, 0.015, 6, "-z", true)   # tip at -0.3
	return b.commit()


# --- thruster (design voxel 1.0 m, socket 3x1x3, bell along +Y) -----------------------------

static func build_thruster_nozzle() -> Mesh:
	var b := Builder.new()
	b.frustum("metal", Vector3.ZERO, 1.25, 1.1, 0.14, 8)                           # flange on the 3 m socket
	b.frustum("accent", Vector3(0, 0.1, 0), 1.0, 0.98, 0.06, 8, "y", false)
	b.frustum("metal", Vector3(0, 0.14, 0), 0.45, 0.95, 1.26, 12, "y", false)      # outer bell, 1.4 m total
	b.annulus("metal", Vector3(0, 1.4, 0), 0.84, 0.95, 12, "y", 1.0)               # rim
	b.frustum("metal", Vector3(0, 0.3, 0), 0.34, 0.84, 1.1, 12, "y", false, true)  # inner skin, faces the axis
	b.frustum("glow", Vector3(0, 0.34, 0), 0.0, 0.34, 0.0, 12, "y", true)          # glowing throat
	return b.commit()


# --- large thruster (Shipwrights, THRUSTER_L: design voxel 1.0 m, socket 5x1x5, bell along +Y) ---

## The thruster bell grown to the 5 m socket: flange 2.4 m across, 2.4 m tall, same surfaces as `thruster_nozzle`.
static func build_thruster_l_nozzle() -> Mesh:
	var b := Builder.new()
	b.frustum("metal", Vector3.ZERO, 2.1, 1.9, 0.2, 10)                             # flange on the 5 m socket
	b.frustum("accent", Vector3(0, 0.16, 0), 1.7, 1.66, 0.08, 10, "y", false)
	b.frustum("metal", Vector3(0, 0.2, 0), 0.8, 1.6, 2.2, 14, "y", false)           # outer bell, 2.4 m total
	b.annulus("metal", Vector3(0, 2.4, 0), 1.42, 1.6, 14, "y", 1.0)                 # rim
	b.frustum("metal", Vector3(0, 0.5, 0), 0.6, 1.42, 1.9, 14, "y", false, true)    # inner skin, faces the axis
	b.frustum("glow", Vector3(0, 0.58, 0), 0.0, 0.6, 0.0, 14, "y", true)            # glowing throat
	return b.commit()


# --- mining laser (registered, no block yet; design voxel 1.0 m) ----------------------------

static func build_mining_base() -> Mesh:
	var b := Builder.new()
	b.frustum("metal", Vector3.ZERO, 0.9, 0.75, 0.25, 8)
	b.frustum("accent", Vector3(0, 0.03, 0), 0.91, 0.91, 0.06, 8, "y", false)
	b.box("metal", Vector3(-0.42, 0.75, 0), Vector3(0.14, 0.6, 0.5))
	b.box("metal", Vector3(0.42, 0.75, 0), Vector3(0.14, 0.6, 0.5))
	return b.commit()


static func build_mining_barrel() -> Mesh:
	var b := Builder.new()
	b.box("metal", Vector3(0, 0, -0.1), Vector3(0.6, 0.4, 0.6))
	b.frustum("metal", Vector3(0, 0, -0.4), 0.2, 0.14, 0.9, 8, "-z", false)
	b.frustum("accent", Vector3(0, 0, -1.3), 0.24, 0.24, 0.1, 8, "-z", true)
	b.frustum("glow", Vector3(0, 0, -1.4), 0.1, 0.1, 0.06, 8, "-z", true)
	return b.commit()


# --- shield emitter (design voxel 1.0 m, static; dome on a ring, origin on the generator top) ------

static func build_shield_emitter() -> Mesh:
	var b := Builder.new()
	b.frustum("metal", Vector3.ZERO, 1.1, 0.95, 0.2, 12)                           # ring
	b.frustum("accent", Vector3(0, 0.02, 0), 1.115, 1.115, 0.05, 12, "y", false)   # warning band
	for i in 4:                                                                     # four braces to the dome
		var a := TAU * (float(i) + 0.5) / 4.0
		var d := Vector3(cos(a), 0, sin(a))
		b.beam("metal", d * 1.0 + Vector3(0, 0.12, 0), d * 0.5 + Vector3(0, 0.55, 0), 0.14)
	b.frustum("metal", Vector3(0, 0.2, 0), 0.85, 0.6, 0.4, 12)                     # dome shoulder
	b.frustum("glow", Vector3(0, 0.6, 0), 0.6, 0.4, 0.3, 12)                       # glowing cap
	b.frustum("glow", Vector3(0, 0.9, 0), 0.4, 0.0, 0.3, 12)                       # glowing crown
	b.annulus("glow", Vector3(0, 0.405, 0), 0.86, 0.98, 12, "y", 1.0)              # lit seam round the shoulder
	return b.commit()


# --- Combat 2 weapons -----------------------------------------------------------------------------------
# Part pivots match Modules.mount_pivots: base origin on the socket top, barrel origin at the pitch pivot
# (S: 0.175 m above the base, M: 1.1 m, L: 1.8 m), barrel tips at Modules.muzzle (S -0.3, M -1.8, L -3.0 m).

static func build_weapon_base(key: String) -> Mesh:
	var b := Builder.new()
	match key:
		"cannon_s":
			_s_plinth(b, 0.23)
			b.box("metal", Vector3(-0.125, 0.125, 0.0), Vector3(0.07, 0.15, 0.2))   # heavier yoke slabs
			b.box("metal", Vector3(0.125, 0.125, 0.0), Vector3(0.07, 0.15, 0.2))
			b.box("metal", Vector3(0, 0.045, 0.1), Vector3(0.2, 0.05, 0.1))         # rear armour wedge
		"missile_s":
			_s_plinth(b, 0.25)
			b.box("metal", Vector3(-0.15, 0.115, 0.0), Vector3(0.05, 0.13, 0.18))   # low wide yoke
			b.box("metal", Vector3(0.15, 0.115, 0.0), Vector3(0.05, 0.13, 0.18))
		"pd_s":
			b.frustum("metal", Vector3.ZERO, 0.19, 0.15, 0.06, 8)                  # swivel drum
			b.frustum("accent", Vector3(0, 0.015, 0), 0.195, 0.195, 0.02, 8, "y", false)
			b.frustum("metal", Vector3(0, 0.06, 0), 0.08, 0.065, 0.07, 8)          # neck
			b.box("metal", Vector3(-0.1, 0.13, 0.0), Vector3(0.035, 0.1, 0.1))     # slim fork
			b.box("metal", Vector3(0.1, 0.13, 0.0), Vector3(0.035, 0.1, 0.1))
		"cannon_m", "missile_m", "flak_m":
			_turret_like_base(b, key)
		_:
			_heavy_base(b, key)
	return b.commit()


static func build_weapon_barrel(key: String) -> Mesh:
	var b := Builder.new()
	match key:
		"cannon_s":
			b.box("metal", Vector3(0, 0, -0.02), Vector3(0.17, 0.13, 0.2))           # breech
			b.frustum("metal", Vector3(0, 0, -0.1), 0.05, 0.043, 0.2, 8, "-z", false)  # thick barrel to -0.3
			b.frustum("accent", Vector3(0, 0, -0.17), 0.062, 0.062, 0.02, 8, "-z", true)
			b.box("metal", Vector3(0, 0, -0.26), Vector3(0.17, 0.035, 0.08))         # cross muzzle brake
			b.box("metal", Vector3(0, 0, -0.26), Vector3(0.035, 0.17, 0.08))
		"missile_s":
			b.box("metal", Vector3(0, 0, -0.15), Vector3(0.2, 0.15, 0.3))            # pod, front face at -0.3
			b.box("accent", Vector3(0, 0.0, -0.05), Vector3(0.205, 0.04, 0.04))      # hazard stripe
			for x: float in [-0.05, 0.05]:
				b.annulus("accent", Vector3(x, 0, -0.301), 0.026, 0.047, 8, "z", -1.0)
				b.frustum("glow", Vector3(x, 0, -0.303), 0.026, 0.026, 0.0, 8, "-z", true)
			b.box("glow", Vector3(-0.05, 0.078, -0.12), Vector3(0.05, 0.012, 0.07))  # amber hatch lights
			b.box("glow", Vector3(0.05, 0.078, -0.12), Vector3(0.05, 0.012, 0.07))
		"pd_s":
			b.frustum("metal", Vector3(0, 0, 0.02), 0.065, 0.06, 0.12, 8, "-z", true)  # drum housing
			b.frustum("accent", Vector3(0, 0, -0.08), 0.068, 0.068, 0.018, 8, "-z", false)
			for i in 6:                                                              # six rotary barrels to -0.3
				var a := TAU * float(i) / 6.0
				b.frustum("metal", Vector3(cos(a) * 0.04, sin(a) * 0.04, -0.1), 0.011, 0.01, 0.2, 4, "-z", true)
			b.frustum("metal", Vector3(0, 0, -0.2), 0.055, 0.055, 0.02, 8, "-z", false)   # clamp ring
		"cannon_m":
			b.box("metal", Vector3(0, 0, -0.1), Vector3(0.86, 0.55, 0.8))            # trunnion housing
			b.box("metal", Vector3(0, 0.05, 0.4), Vector3(0.5, 0.5, 0.4))            # breech
			b.frustum("metal", Vector3(0, 0, -0.5), 0.27, 0.27, 0.3, 10, "-z", true) # recoil sleeve
			b.frustum("accent", Vector3(0, 0, -0.62), 0.285, 0.285, 0.07, 10, "-z", false)
			b.frustum("metal", Vector3(0, 0, -0.8), 0.19, 0.16, 0.8, 10, "-z", false)  # thick barrel
			b.box("metal", Vector3(0, 0, -1.65), Vector3(0.66, 0.16, 0.3))           # cross muzzle brake, ends -1.8
			b.box("metal", Vector3(0, 0, -1.65), Vector3(0.16, 0.66, 0.3))
			b.frustum("metal", Vector3(0, 0, -1.5), 0.17, 0.17, 0.3, 10, "-z", false)
		"missile_m":
			b.box("metal", Vector3(0, 0, -0.65), Vector3(0.84, 0.82, 1.7))           # launcher box, front at -1.5
			b.box("metal", Vector3(0, 0, 0.1), Vector3(0.7, 0.6, 0.3))
			b.box("accent", Vector3(0, 0, -0.35), Vector3(0.86, 0.1, 0.12))          # hazard band
			for x: float in [-0.2, 0.2]:
				for y: float in [-0.2, 0.2]:
					b.frustum("metal", Vector3(x, y, -1.5), 0.16, 0.15, 0.3, 8, "-z", false)   # tube stubs to -1.8
					b.annulus("accent", Vector3(x, y, -1.8), 0.1, 0.16, 8, "z", -1.0)
					b.frustum("glow", Vector3(x, y, -1.78), 0.1, 0.1, 0.0, 8, "-z", true)
			b.box("glow", Vector3(-0.2, 0.42, -0.6), Vector3(0.14, 0.03, 0.4))       # amber hatch lights
			b.box("glow", Vector3(0.2, 0.42, -0.6), Vector3(0.14, 0.03, 0.4))
			b.box("glow", Vector3(-0.2, 0.42, -1.1), Vector3(0.14, 0.03, 0.2))
			b.box("glow", Vector3(0.2, 0.42, -1.1), Vector3(0.14, 0.03, 0.2))
		"flak_m":
			b.box("metal", Vector3(0, 0, -0.1), Vector3(0.86, 0.5, 0.8))
			b.box("metal", Vector3(0, 0.42, -0.15), Vector3(0.56, 0.36, 0.55))       # ammo drum
			b.box("accent", Vector3(0, 0.42, -0.15), Vector3(0.58, 0.07, 0.57))
			for x: float in [-0.23, 0.23]:
				b.frustum("metal", Vector3(x, 0, -0.4), 0.15, 0.13, 0.9, 8, "-z", false)       # fat short tubes to -1.3
				b.frustum("metal", Vector3(x, 0, -1.3), 0.13, 0.27, 0.5, 8, "-z", false)       # flared flash hider, ends -1.8
				b.frustum("metal", Vector3(x, 0, -1.3), 0.12, 0.25, 0.5, 8, "-z", false, true)  # its inner skin
				b.frustum("accent", Vector3(x, 0, -1.28), 0.165, 0.165, 0.06, 8, "-z", false)
		"laser_l":
			b.box("metal", Vector3(0, 0, -0.1), Vector3(1.8, 1.3, 1.6))               # housing
			b.box("metal", Vector3(0, 0.15, 0.95), Vector3(1.1, 1.0, 0.7))            # power pack
			b.frustum("metal", Vector3(0, 0, -0.9), 0.46, 0.4, 1.3, 12, "-z", false)  # tube to -2.2
			for z: float in [-1.05, -1.4, -1.75]:
				b.frustum("metal", Vector3(0, 0, z), 0.66, 0.66, 0.1, 12, "-z", true)   # cooling fins
			b.frustum("accent", Vector3(0, 0, -2.15), 0.5, 0.5, 0.07, 12, "-z", false)
			b.frustum("metal", Vector3(0, 0, -2.2), 0.4, 0.85, 0.7, 12, "-z", false)   # lens horn to -2.9
			b.frustum("metal", Vector3(0, 0, -2.2), 0.36, 0.8, 0.7, 12, "-z", false, true)
			b.frustum("glow", Vector3(0, 0, -2.9), 0.7, 0.7, 0.1, 12, "-z", true)     # emitter lens, tip at -3.0
		"rail_l":
			b.box("metal", Vector3(0, 0, -0.1), Vector3(1.8, 1.2, 1.4))
			b.box("metal", Vector3(0, 0.1, 0.9), Vector3(1.4, 1.0, 0.8))              # capacitor bank
			b.box("accent", Vector3(0, 0.1, 0.9), Vector3(1.42, 0.12, 0.82))
			for x: float in [-0.5, 0.5]:
				b.box("metal", Vector3(x, 0, -1.8), Vector3(0.34, 0.6, 2.4))          # twin rails, tips at -3.0
			b.box("glow", Vector3(0, 0, -1.9), Vector3(0.5, 0.14, 2.2))               # charge strip between the rails
			for z: float in [-0.95, -1.55, -2.15, -2.75]:
				b.box("accent", Vector3(0, 0.34, z), Vector3(1.4, 0.07, 0.14))        # coil bridges over the rails
			b.box("glow", Vector3(-0.68, 0.0, -1.8), Vector3(0.03, 0.12, 2.0))      # charge strips on the outer faces
			b.box("glow", Vector3(0.68, 0.0, -1.8), Vector3(0.03, 0.12, 2.0))
			b.box("glow", Vector3(-0.5, 0.31, -2.95), Vector3(0.12, 0.05, 0.1))
			b.box("glow", Vector3(0.5, 0.31, -2.95), Vector3(0.12, 0.05, 0.1))
		"torpedo_l":
			b.box("metal", Vector3(0, 0, 0.1), Vector3(1.7, 1.7, 2.0))                # breech block
			b.frustum("metal", Vector3(0, 0, -0.9), 0.95, 0.85, 2.0, 12, "-z", false)  # one big tube to -2.9
			b.frustum("metal", Vector3(0, 0, -1.2), 1.0, 1.0, 0.12, 12, "-z", false)  # reinforcing rings
			b.frustum("metal", Vector3(0, 0, -1.8), 1.0, 1.0, 0.12, 12, "-z", false)
			b.annulus("accent", Vector3(0, 0, -2.995), 0.55, 1.05, 12, "z", -1.0)     # hazard rim round the maw
			b.frustum("accent", Vector3(0, 0, -2.88), 1.04, 1.04, 0.12, 12, "-z", false)
			b.frustum("glow", Vector3(0, 0, -2.95), 0.5, 0.5, 0.0, 12, "-z", true)    # amber hatch in the maw
			b.box("metal", Vector3(0, 1.05, -0.2), Vector3(1.2, 0.5, 1.6))            # loader hump
			b.box("glow", Vector3(-0.8, 0.3, -1.0), Vector3(0.05, 0.1, 0.9))          # amber status strips
			b.box("glow", Vector3(0.8, 0.3, -1.0), Vector3(0.05, 0.1, 0.9))
	return b.commit()


## Low round plinth of an S gimbal (design voxel 0.5 m) with the warning band; `r` = outer radius.
static func _s_plinth(b: Builder, r: float) -> void:
	b.frustum("metal", Vector3.ZERO, r, r - 0.05, 0.08, 8)
	b.frustum("accent", Vector3(0, 0.02, 0), r + 0.005, r + 0.005, 0.025, 8, "y", false)


## The M turret base (1 m voxel) with a per-weapon touch: cannon = armour glacis, launcher = wide flat pedestal.
static func _turret_like_base(b: Builder, key: String) -> void:
	b.frustum("metal", Vector3.ZERO, 1.2, 1.05, 0.30, 8)
	b.frustum("accent", Vector3(0, 0.04, 0), 1.215, 1.215, 0.07, 8, "y", false)
	b.frustum("metal", Vector3(0, 0.30, 0), 0.75, 0.6, 0.45, 8)
	b.box("metal", Vector3(-0.58, 1.0, 0), Vector3(0.2, 0.7, 0.62))
	b.box("metal", Vector3(0.58, 1.0, 0), Vector3(0.2, 0.7, 0.62))
	b.box("metal", Vector3(0, 0.82, 0.0), Vector3(1.0, 0.14, 0.5))
	match key:
		"cannon_m":
			b.frustum("metal", Vector3(0, 0.3, 0), 1.0, 0.75, 0.25, 8)              # glacis ring: armoured look
		"missile_m":
			b.box("metal", Vector3(-0.58, 1.42, 0.0), Vector3(0.2, 0.14, 0.4))      # raised yoke caps for the tall pod
			b.box("metal", Vector3(0.58, 1.42, 0.0), Vector3(0.2, 0.14, 0.4))
		"flak_m":
			b.box("metal", Vector3(0, 0.5, 0.78), Vector3(0.7, 0.4, 0.3))           # ammo feed box behind the pedestal


## The L socket base (5 x 1 x 5 m): wide skirted ring with radial armour ribs, a glacis, a pedestal and tall
## yoke arms (barrel pivot 1.8 m above the base). Per-weapon touch on top.
static func _heavy_base(b: Builder, key: String) -> void:
	b.frustum("metal", Vector3.ZERO, 2.35, 2.1, 0.35, 10)                           # skirt ring
	b.frustum("accent", Vector3(0, 0.05, 0), 2.37, 2.37, 0.09, 10, "y", false)      # warning band
	for i in 8:                                                                      # radial armour ribs
		var a := TAU * (float(i) + 0.5) / 8.0
		var d := Vector3(cos(a), 0, sin(a))
		b.beam("metal", d * 1.1 + Vector3(0, 0.5, 0), d * 2.1 + Vector3(0, 0.42, 0), 0.38)
	b.frustum("metal", Vector3(0, 0.35, 0), 2.0, 1.25, 0.65, 10)                    # glacis
	b.frustum("metal", Vector3(0, 1.0, 0), 1.25, 1.0, 0.45, 10)                     # pedestal
	b.box("metal", Vector3(-1.2, 1.8, 0), Vector3(0.42, 1.9, 1.2))                  # yoke arms
	b.box("metal", Vector3(1.2, 1.8, 0), Vector3(0.42, 1.9, 1.2))
	b.box("metal", Vector3(0, 1.3, 0.0), Vector3(2.0, 0.4, 0.9))                    # yoke bridge
	match key:
		"laser_l":
			b.box("accent", Vector3(-1.2, 2.77, 0), Vector3(0.44, 0.06, 1.22))      # lit-up arm caps
			b.box("accent", Vector3(1.2, 2.77, 0), Vector3(0.44, 0.06, 1.22))
		"rail_l":
			b.box("metal", Vector3(0, 0.75, 1.55), Vector3(1.6, 0.6, 0.8))          # power conduit housing
		"torpedo_l":
			b.box("metal", Vector3(-1.2, 2.9, 0), Vector3(0.5, 0.2, 1.3))           # heavy arm caps
			b.box("metal", Vector3(1.2, 2.9, 0), Vector3(0.5, 0.2, 1.3))


# --- hangars (design voxel 1.0 m; S 3 x 3 m face with a 2 m opening, M 5 x 5 m face with a 3.6 m opening) -------------

## [half width of the opening, half width of the face, rim height, leaf thickness]. Shared by frame and doors.
static func hangar_dims(key: String) -> Array[float]:
	if key == "hangar_m":
		return [1.8, 2.5, 0.22, 0.08]
	return [1.0, 1.5, 0.16, 0.06]


## Rim, deck and guide lights. Everything sits at or above the mouth plane (y 0 = top face of the shell voxels); the deck is lifted
## by 0.02 m so it never z-fights with that face.
static func build_hangar_frame(key: String) -> Mesh:
	var b := Builder.new()
	var d := hangar_dims(key)
	var hw := d[0]
	var ho := d[1]
	var rh := d[2]
	var lip := ho - hw
	# four rim bars round the opening (the side bars span the full depth)
	b.box("metal", Vector3(0, rh * 0.5 - 0.02, -(hw + lip * 0.5)), Vector3(ho * 2.0, rh + 0.04, lip))
	b.box("metal", Vector3(0, rh * 0.5 - 0.02, hw + lip * 0.5), Vector3(ho * 2.0, rh + 0.04, lip))
	b.box("metal", Vector3(-(hw + lip * 0.5), rh * 0.5 - 0.02, 0), Vector3(lip, rh + 0.04, hw * 2.0))
	b.box("metal", Vector3(hw + lip * 0.5, rh * 0.5 - 0.02, 0), Vector3(lip, rh + 0.04, hw * 2.0))
	# warning chevrons on the four corners of the rim
	for sx: float in [-1.0, 1.0]:
		for sz: float in [-1.0, 1.0]:
			b.box("accent", Vector3(sx * (hw + lip * 0.5), rh + 0.01, sz * (hw + lip * 0.5)), Vector3(lip * 0.7, 0.03, lip * 0.7))
	# the deck inside the opening: dark plate, a landing cross and guide lights along the sides
	b.box("metal", Vector3(0, 0.03, 0), Vector3(hw * 2.0, 0.02, hw * 2.0))
	b.box("accent", Vector3(0, 0.045, 0), Vector3(hw * 1.3, 0.012, hw * 0.1))
	b.box("accent", Vector3(0, 0.045, 0), Vector3(hw * 0.1, 0.012, hw * 1.3))
	for sx: float in [-1.0, 1.0]:
		b.box("glow", Vector3(sx * hw * 0.82, 0.05, 0), Vector3(hw * 0.07, 0.02, hw * 1.5))
	for sz: float in [-1.0, 1.0]:
		b.box("glow", Vector3(0, 0.05, sz * hw * 0.82), Vector3(hw * 1.5, 0.02, hw * 0.07))
	return b.commit()


## One door leaf. `side` -1 is the leaf on the -X side (origin on its outer edge, the leaf reaches to +X), +1 the mirror image.
## Slab with an accent stripe and a lit seam on the inner edge; the slab is 0.02 m narrower than half the opening so the two
## leaves never touch and the rim never shares a plane with them.
static func build_hangar_door(key: String, side: float) -> Mesh:
	var b := Builder.new()
	var d := hangar_dims(key)
	var hw := d[0]
	var th := d[3]
	var y0 := d[2] * 0.5 - th * 0.5          # the slab hangs in the middle of the rim height
	var w := hw - 0.02                        # leaf width along X
	var zw := hw * 2.0 - 0.04                 # leaf depth along Z
	var xc := -side * w * 0.5                 # leaf centre: from the outer edge (0) towards the middle
	b.box("metal", Vector3(xc, y0 + th * 0.5, 0), Vector3(w, th, zw))
	b.box("accent", Vector3(xc, y0 + th + 0.005, 0), Vector3(w * 0.55, 0.012, zw * 0.12))
	b.box("glow", Vector3(-side * (w - 0.03), y0 + th + 0.006, 0), Vector3(0.05, 0.012, zw * 0.9))
	return b.commit()


# --- projectiles and missiles (placeholders for the pools; surfaces metal / accent / glow) -------------------

static func build_projectile(key: String) -> Mesh:
	var b := Builder.new()
	match key:
		"proj_tracer":
			# Needle: thin tail growing to a hot head; 0.7 m long on screen after the pool's own stretch.
			b.frustum("glow", Vector3(0, 0, 1.2), 0.0, 0.05, 1.2, 6, "-z", false)
			b.frustum("glow", Vector3(0, 0, 0.0), 0.05, 0.0, 0.45, 6, "-z", true)
		"proj_slug":
			# Rail slug: short dart with a long fading cyan trail.
			b.frustum("glow", Vector3(0, 0, 5.0), 0.0, 0.11, 4.2, 6, "-z", false)
			b.frustum("metal", Vector3(0, 0, 0.8), 0.11, 0.11, 0.8, 6, "-z", true)
			b.frustum("glow", Vector3(0, 0, 0.0), 0.11, 0.0, 0.4, 6, "-z", true)
		"proj_flak":
			# Shell: low-poly ball with a short tail.
			b.frustum("glow", Vector3(0, 0, 0.9), 0.0, 0.1, 0.9, 6, "-z", false)
			b.frustum("glow", Vector3(0, 0, 0.0), 0.1, 0.22, 0.1, 8, "-z", false)
			b.frustum("glow", Vector3(0, 0, -0.1), 0.22, 0.22, 0.1, 8, "-z", false)
			b.frustum("glow", Vector3(0, 0, -0.2), 0.22, 0.0, 0.14, 8, "-z", true)
		"missile_s":
			_missile(b, 0.12, 1.4, 0.2, 0.3)
		"missile_m":
			_missile(b, 0.16, 2.0, 0.28, 0.4)
		"torpedo":
			_missile(b, 0.45, 4.6, 0.7, 1.1)
			b.frustum("accent", Vector3(0, 0, -0.5), 0.46, 0.46, 0.18, 10, "-z", false)   # warning band
	return b.commit()


## Missile along -Z, centred: tail at +len/2 with an amber exhaust disc, four fins, a nose cone of 2.2 radii.
static func _missile(b: Builder, r: float, len: float, fin_span: float, fin_len: float) -> void:
	var tail := len * 0.5
	var nose := r * 2.4
	var sides := 10 if r > 0.3 else 8
	b.frustum("metal", Vector3(0, 0, tail), r, r, len - nose, sides, "-z", false)
	b.frustum("metal", Vector3(0, 0, tail - (len - nose)), r, 0.0, nose, sides, "-z", true)
	b.frustum("accent", Vector3(0, 0, tail - len * 0.3), r * 1.04, r * 1.04, len * 0.07, sides, "-z", false)
	b.frustum("glow", Vector3(0, 0, tail), r * 0.75, r * 0.75, 0.0, sides, "-z", true)   # exhaust, faces +Z
	var fz := tail - fin_len * 0.5
	var th := maxf(r * 0.12, 0.012)
	b.box("metal", Vector3(r + fin_span * 0.5 - 0.01, 0, fz), Vector3(fin_span, th, fin_len))
	b.box("metal", Vector3(-(r + fin_span * 0.5 - 0.01), 0, fz), Vector3(fin_span, th, fin_len))
	b.box("metal", Vector3(0, r + fin_span * 0.5 - 0.01, fz), Vector3(th, fin_span, fin_len))
	b.box("metal", Vector3(0, -(r + fin_span * 0.5 - 0.01), fz), Vector3(th, fin_span, fin_len))
