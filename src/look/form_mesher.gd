## Chunk mesher of the "form" look: the cube mesher's surface with chamfers on free edges, raised panel plates
## baked into the same arrays (so they carry the block's tile, paint and damage), and the instance lists of the
## greebles (vents, hatches, pipes, windows, lights, decals). Pure function of the MeshSnap (one cell border):
## every decision reads only the 3x3x3 neighbourhood and the cell's lattice position, so a placed or removed
## block changes the detail around it with the normal chunk remesh, and the pattern never flickers.
## The blocks of one large piece (Pieces) read as one: no seam between them, one panel of the tile over its side
## and one raised plate per outer face.
## `build_gd` is the reference and fallback of the native twin (native/src/form_mesher.cpp): a change here goes into
## both, tests/test_form_mesher.gd holds them bit-identical.
extends RefCounted

const FormParams := preload("res://src/look/form_params.gd")

enum Kind { VENT, HATCH, BOXES, PIPE, PIPE_END, WINDOW, LIGHT, MAST, NUMBER, STRIPE, COUNT }

const _U_AXIS: Array[int] = [1, 2, 2, 0, 0, 1]
const _V_AXIS: Array[int] = [2, 1, 0, 2, 1, 0]
const _NORMAL: Array[Vector3] = [Vector3.RIGHT, Vector3.LEFT, Vector3.UP, Vector3.DOWN, Vector3.BACK, Vector3.FORWARD]
## Screen-right direction of each face seen from outside (grid y is up).
const _TANGENT: Array[Vector3] = [Vector3.FORWARD, Vector3.BACK, Vector3.RIGHT, Vector3.RIGHT, Vector3.RIGHT, Vector3.LEFT]
const _BRIGHT: Array[float] = [0.5, 0.68, 0.85, 1.0]

static var _edges: Array[Vector2i] = _make_edges()
## Every parameter of the look (form_params.gd), set once at load: worker threads read it.
static var p: Dictionary = FormParams.params()


## The 12 edges of a cube as pairs of faces.
static func _make_edges() -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for pair: Array in [[0, 1], [0, 2], [1, 2]]:
		for a in 2:
			for b in 2:
				out.append(Vector2i((pair[0] as int) * 2 + a, (pair[1] as int) * 2 + b))
	return out


static func _hash(a: int, b: int, c: int, salt: int) -> int:
	var h := (a * 73856093) ^ (b * 19349663) ^ (c * 83492791) ^ (salt * 2654435761)
	h &= 0x7fffffffffff
	h = ((h ^ (h >> 13)) * 1274126177) & 0x7fffffff
	h = ((h ^ (h >> 11)) * 668265263) & 0x7fffffff
	return h ^ (h >> 15)


static func _rand(a: int, b: int, c: int, salt: int) -> float:
	return float(_hash(a, b, c, salt) & 0xffffff) / 16777216.0


static func _div(a: int, b: int) -> int:
	return floori(float(a) / float(b))


## Output arrays of one chunk.
class Out:
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	var uvs := PackedVector2Array()
	var tex := PackedFloat32Array()
	var idx := PackedInt32Array()
	## CUSTOM1 for material.gdshader (CUSTOM1): face u, face v, edge code, AO.
	var edg := PackedFloat32Array()

	func edge(u: float, w: float, code: float, ao: float) -> void:
		edg.append(u)
		edg.append(w)
		edg.append(code)
		edg.append(ao)

	func vert(v: Vector3, n: Vector3, c: Color, glow: Vector2, u: float, w: float, layer: float) -> void:
		verts.append(v)
		norms.append(n)
		cols.append(c)
		uvs.append(glow)
		tex.append(u)
		tex.append(w)
		tex.append(layer)

	## Triangle of the last vertices, wound so that it faces `n` (Godot: clockwise is the front).
	func tri(a: int, b: int, c: int, n: Vector3) -> void:
		if (verts[b] - verts[a]).cross(verts[c] - verts[a]).dot(n) > 0.0:
			idx.append(a)
			idx.append(c)
			idx.append(b)
		else:
			idx.append(a)
			idx.append(b)
			idx.append(c)


## Everything the per-cell helpers need of one chunk.
class Ctx:
	var cells: PackedByteArray
	var rot: PackedByteArray
	## 1 per block id that comes as large pieces.
	var takes: PackedByteArray
	var solid: PackedByteArray
	var chamfer: PackedFloat32Array
	var detail: PackedByteArray
	var stride: PackedInt32Array
	var vs := 1.0
	var off := Vector3.ZERO
	var out := Out.new()
	var inst: Array[Array] = []
	var templates := {}


## Distance of the unit-cell point `v` from face `f`, inwards.
static func _dist(v: Vector3, f: int) -> float:
	var a := f >> 1
	return 1.0 - v[a] if (f & 1) == 0 else v[a]


## The piece code of cell index `i`: 0 for air, a single block and every block that does not come as a piece.
static func _code(c: Ctx, i: int) -> int:
	return c.rot[i] if c.takes[c.cells[i]] != 0 else 0


## Whether the neighbour of cell `i` (piece code `pc`) along axis `a`, `sg` = +1 or -1, belongs to the same piece: the same
## block with the next code on that axis, still inside the piece. Only the one-cell border is read.
static func _same_piece(c: Ctx, i: int, pc: int, a: int, sg: int) -> bool:
	if pc == 0:
		return false
	var n := Pieces.size_of(pc)
	var to := Pieces.offset_of(pc)[a] + sg
	if to < 0 or to >= n:
		return false
	var j := i + c.stride[a] * sg
	return c.cells[j] == c.cells[i] and c.rot[j] == pc + sg * (1 if a == 0 else (n if a == 1 else n * n))


## How the piece of block `id` with `n` cells per side and its low corner at lattice cell `low` shows its tile: (tile cells per
## grid cell, u and v of its panel, 1 for the variant tile). Picked by a hash of the corner, so a piece keeps it when the grid grows.
static func piece_tile(id: int, n: int, low: Vector3i, cube := false) -> Vector4:
	var t := Pieces.tile_cells(id, cube)
	var h := _hash(low.x, low.y, low.z, 71)
	var panels := int(VoxelMesher.VARIATION_CELL / t + 0.5)
	# Three panels are the 3 x 3 lamps of the light tile: the middle one is the only one framed on every sheet.
	var u := 1 if panels == 3 else h & (panels - 1)
	var v := 1 if panels == 3 else (h >> 4) & (panels - 1)
	return Vector4(t / float(n), float(u) * t, float(v) * t, float((h >> 8) & 1))


## Keeps the part of `poly` with dist(f) + dist(g) >= w (Sutherland-Hodgman).
static func _clip(poly: PackedVector3Array, f: int, g: int, w: float) -> PackedVector3Array:
	var out := PackedVector3Array()
	var n := poly.size()
	for i in n:
		var a := poly[i]
		var b := poly[(i + 1) % n]
		var da := _dist(a, f) + _dist(a, g) - w
		var db := _dist(b, f) + _dist(b, g) - w
		if da >= -0.0001:
			out.append(a)
		if (da > 0.0001 and db < -0.0001) or (da < -0.0001 and db > 0.0001):
			out.append(a.lerp(b, da / (da - db)))
	return out


static func _point(f: int, df: float, g: int, dg: float, e_axis: int, t: float) -> Vector3:
	var v := Vector3.ZERO
	v[f >> 1] = 1.0 - df if (f & 1) == 0 else df
	v[g >> 1] = 1.0 - dg if (g & 1) == 0 else dg
	v[e_axis] = t
	return v


## Polygons of a unit cube with the edges of `mask` chamfered by `w`: [6 face polygons, {edge index: polygon}].
static func _template(mask: int, w: float) -> Array:
	var faces: Array[PackedVector3Array] = []
	for f in 6:
		var ua: int = _U_AXIS[f]
		var va: int = _V_AXIS[f]
		var poly := PackedVector3Array()
		for k in 4:
			var v := Vector3.ZERO
			if (f & 1) == 0:
				v[f >> 1] = 1.0
			v[ua] = 1.0 if (k == 1 or k == 2) else 0.0
			v[va] = 1.0 if k >= 2 else 0.0
			poly.append(v)
		for e in 12:
			if (mask & (1 << e)) != 0:
				poly = _clip(poly, _edges[e].x, _edges[e].y, w)
		faces.append(poly)
	var bevels := {}
	for e in 12:
		if (mask & (1 << e)) == 0:
			continue
		var f := _edges[e].x
		var g := _edges[e].y
		var axis := 3 - (f >> 1) - (g >> 1)
		var poly := PackedVector3Array([_point(f, 0.0, g, w, axis, 0.0), _point(f, w, g, 0.0, axis, 0.0),
				_point(f, w, g, 0.0, axis, 1.0), _point(f, 0.0, g, w, axis, 1.0)])
		for o in 12:
			if o != e and (mask & (1 << o)) != 0:
				poly = _clip(poly, _edges[o].x, _edges[o].y, w)
		if poly.size() >= 3:
			bevels[e] = poly
	return [faces, bevels]


static func _face_offset(c: Ctx, f: int) -> int:
	return c.stride[f >> 1] * (1 if (f & 1) == 0 else -1)


static func _is_chamfered(c: Ctx, i: int, f: int, g: int) -> bool:
	if c.chamfer[c.cells[i]] <= 0.0:
		return false
	var a := _face_offset(c, f)
	var b := _face_offset(c, g)
	return c.solid[c.cells[i + a]] == 0 and c.solid[c.cells[i + b]] == 0 and c.solid[c.cells[i + a + b]] == 0


static func _ao_at(ao: PackedFloat32Array, f: int, v: Vector3) -> float:
	var u := v[_U_AXIS[f]]
	var w := v[_V_AXIS[f]]
	return lerpf(lerpf(ao[0], ao[1], u), lerpf(ao[3], ao[2], u), w)


## The chunk's {"arrays", "faces", "detail"} ({} when nothing is visible). Native when `NativeCore.enabled()`, else
## (or when the native side refuses its input) `build_gd`. Thread safe.
static func build(s: MeshSnap, vs: float, off: Vector3, want_faces: bool, role_layer := PackedInt32Array()) -> Dictionary:
	if role_layer.is_empty():
		role_layer = FactionKits.get_kit(FactionKits.PLAYER).role_layer()
	if NativeCore.enabled():
		var r := NativeCore.build_form(s, vs, off, want_faces, role_layer)
		if not r.has("error"):
			return r
	return build_gd(s, vs, off, want_faces, role_layer)


static func build_gd(s: MeshSnap, vs: float, off: Vector3, want_faces: bool, role_layer := PackedInt32Array()) -> Dictionary:
	if role_layer.is_empty():
		role_layer = FactionKits.get_kit(FactionKits.PLAYER).role_layer()
	var c := Ctx.new()
	c.cells = s.cells
	c.rot = s.rot
	c.takes.resize(Blocks.COUNT)
	for id in Pieces.BLOCKS:
		c.takes[id] = 1
	c.solid = VoxelMesher.solid_table()
	c.stride = PackedInt32Array([1, s.px, s.pxy])
	c.vs = vs
	c.off = off
	c.chamfer.resize(Blocks.COUNT)
	c.detail.resize(Blocks.COUNT)
	var chamfer_cfg := p["chamfer"] as Dictionary
	for id: int in chamfer_cfg:
		c.chamfer[id] = chamfer_cfg[id] as float
	for id: int in (p["detail_ids"] as Array):
		c.detail[id] = 1
	for k in Kind.COUNT:
		c.inst.append([])
	var bevel_bright := p["bevel_bright"] as float
	var bevel_round := p["bevel_round"] as float
	var paint_lin := PackedColorArray()
	for col in Blocks.PAINT:
		paint_lin.append(col.srgb_to_linear())
	# Lattice position that survives a grid growth (origin_offset moves by the same whole cells).
	var lat := Vector3i((off / vs + Vector3(0.001, 0.001, 0.001)).floor()) + s.base
	var cu := PackedInt32Array([-1, 1, 1, -1])
	var cv := PackedInt32Array([-1, -1, 1, 1])
	var ao := PackedFloat32Array([1, 1, 1, 1])
	var out := c.out

	for z in s.d:
		for y in s.h:
			for x in s.w:
				var i := (x + 1) + s.px * (y + 1) + s.pxy * (z + 1)
				var id := s.cells[i]
				if c.solid[id] == 0:
					continue
				var exposed := 0
				for f in 6:
					if c.solid[s.cells[i + _face_offset(c, f)]] == 0:
						exposed |= 1 << f
				if exposed == 0:
					continue
				var shade_f := 0.82 + 0.36 * float(s.shade[i]) / 255.0
				var dmg := clampf(s.hp[i] / Blocks.HP[id], 0.0, 1.0)
				var k_col := shade_f * (0.35 + 0.65 * dmg)
				var glow := Blocks.GLOW[id]
				var pos := Vector3(x, y, z) + Vector3(s.base)
				var role: int = Blocks.ROLE[id]
				var layer: int = role_layer[role]
				var tu0 := 0.0
				var tv0 := 0.0
				var pc := _code(c, i)
				# What a cell of a piece adds to every edge code: the size of the piece (bit 8192 = 2, 16384 = 4).
				var nbits := 0
				# Texture coordinate = (grid position) * scale + (tu0, tv0); of a piece the position counts from its low corner.
				var scale := 1.0
				var from_low := Vector3.ZERO
				if pc != 0:
					var n := Pieces.size_of(pc)
					var po := Pieces.offset_of(pc)
					nbits = 8192 if n == 2 else 16384
					from_low = Vector3(po)
					var tile := piece_tile(id, n, Vector3i(x, y, z) + lat - po)
					scale = tile.x
					tu0 = tile.y
					tv0 = tile.z
					if tile.w > 0.0 and Roles.ALT.has(role):
						layer = role_layer[Roles.ALT[role] as int]
				elif Roles.ALT.has(role):
					var hv := _hash((x + s.base.x) / 4, (y + s.base.y) / 4, (z + s.base.z) / 4, 3)
					if (hv & 1) != 0:
						layer = role_layer[Roles.ALT[role] as int]
					tu0 = float((hv >> 1) & 255) * (4.0 / 255.0)
					tv0 = float((hv >> 9) & 255) * (4.0 / 255.0)
				var pcol := paint_lin[s.paint[i]] if s.paint[i] != 0 else Color(1, 1, 1)
				var w: float = c.chamfer[id]
				var mask := 0
				if w > 0.0:
					for e in 12:
						var f := _edges[e].x
						var g := _edges[e].y
						if (exposed & (1 << f)) != 0 and (exposed & (1 << g)) != 0 and _is_chamfered(c, i, f, g):
							mask |= 1 << e
				var tmpl: Array = []
				if mask != 0:
					var key := mask + 4096 * roundi(w * 1000.0)
					if not c.templates.has(key):
						c.templates[key] = _template(mask, w)
					tmpl = c.templates[key]
				var face_ao: Array[PackedFloat32Array] = []
				face_ao.resize(6)

				for f in 6:
					if (exposed & (1 << f)) == 0:
						continue
					var ai := i + _face_offset(c, f)
					var ua: int = _U_AXIS[f]
					var va: int = _V_AXIS[f]
					var us := c.stride[ua]
					var vss := c.stride[va]
					for k in 4:
						var s1 := c.solid[s.cells[ai + cu[k] * us]]
						var s2 := c.solid[s.cells[ai + cv[k] * vss]]
						var sc := c.solid[s.cells[ai + cu[k] * us + cv[k] * vss]]
						ao[k] = _BRIGHT[0 if (s1 + s2 == 2) else 3 - (s1 + s2 + sc)]
					face_ao[f] = ao.duplicate()
					var n := _NORMAL[f]
					var poly: PackedVector3Array
					if mask != 0:
						poly = (tmpl[0] as Array)[f]
					else:
						poly = PackedVector3Array()
						for k in 4:
							var q := Vector3.ZERO
							if (f & 1) == 0:
								q[f >> 1] = 1.0
							q[ua] = 1.0 if cu[k] > 0 else 0.0
							q[va] = 1.0 if cv[k] > 0 else 0.0
							poly.append(q)
					if poly.size() < 3:
						continue
					var code := nbits
					var steps := PackedInt32Array([-us, us, -vss, vss])
					var sides := PackedInt32Array([ua * 2 + 1, ua * 2, va * 2 + 1, va * 2])
					for e in 4:
						var st := steps[e]
						var t := 0
						if c.solid[s.cells[ai + st]] != 0:
							t = 3
						elif c.solid[s.cells[i + st]] == 0:
							t = 4 if (mask & (1 << _edges.find(Vector2i(mini(f, sides[e]), maxi(f, sides[e]))))) != 0 else 2
						elif _same_piece(c, i, pc, ua if e < 2 else va, -1 if (e & 1) == 0 else 1):
							t = 5
						elif s.cells[i + st] != id or s.paint[i + st] != s.paint[i] or pc != 0 or _code(c, i + st) != 0:
							t = 1
						code |= t << (e * 3)
					var base := out.verts.size()
					for q in poly:
						var vp := pos + q
						var br := _ao_at(ao, f, q) if mask != 0 else ao[out.verts.size() - base]
						out.edge(q[ua], q[va], float(code) + (w if mask != 0 else 0.0), br)
						var at := vp if pc == 0 else from_low + q
						out.vert(vp * vs + off, n, Color(pcol.r, pcol.g, pcol.b, k_col * br * 0.8), glow, at[ua] * scale + tu0, at[va] * scale + tv0, float(layer))
					if mask == 0 and ao[0] + ao[2] < ao[1] + ao[3]:
						out.tri(base + 1, base, base + 3, n)
						out.tri(base + 1, base + 3, base + 2, n)
					else:
						for k in range(1, poly.size() - 1):
							out.tri(base, base + k, base + k + 1, n)

				if mask != 0:
					var bevels := tmpl[1] as Dictionary
					for e: int in bevels:
						var f := _edges[e].x
						var g := _edges[e].y
						var poly: PackedVector3Array = bevels[e]
						var mid := (_NORMAL[f] + _NORMAL[g]).normalized()
						var ua: int = _U_AXIS[f]
						var va: int = _V_AXIS[f]
						# A chamfer runs along one edge: its two ends say what comes next, like the sides of a face.
						var code := 4096 + nbits
						var along := 3 - (f >> 1) - (g >> 1)
						for end in 2:
							var sg := -1 if end == 0 else 1
							var j := i + c.stride[along] * sg
							if _same_piece(c, i, pc, along, sg):
								code |= 5 << (end * 3)
							elif c.solid[s.cells[j]] != 0 and (pc != 0 or _code(c, j) != 0):
								code |= 1 << (end * 3)
						var base := out.verts.size()
						for q in poly:
							var vp := pos + q
							var t := clampf(_dist(q, f) / w, 0.0, 1.0)
							var n := mid.lerp(_NORMAL[f] * (1.0 - t) + _NORMAL[g] * t, bevel_round).normalized()
							var br := lerpf(_ao_at(face_ao[f], f, q), _ao_at(face_ao[g], g, q), t) * bevel_bright
							# u runs along the edge (seam between blocks), v stays mid face.
							out.edge(q[along], 0.5, float(code), br / bevel_bright)
							var at := vp if pc == 0 else from_low + q
							out.vert(vp * vs + off, n, Color(pcol.r, pcol.g, pcol.b, k_col * br * 0.8), glow, at[ua] * scale + tu0, at[va] * scale + tv0, float(layer))
						for k in range(1, poly.size() - 1):
							out.tri(base, base + k, base + k + 1, mid)
					# Where the notch of a chamfer ends in a cell that does not continue it, close it.
					for f in 6:
						if (exposed & (1 << f)) != 0:
							continue
						var ni := i + _face_offset(c, f)
						var a := f >> 1
						for gs in 2:
							for hs in 2:
								var g := ((a + 1) % 3) * 2 + gs
								var h := ((a + 2) % 3) * 2 + hs
								var e := _edges.find(Vector2i(mini(g, h), maxi(g, h)))
								if (mask & (1 << e)) == 0:
									continue
								var wn: float = c.chamfer[s.cells[ni]] if _is_chamfered(c, ni, g, h) else 0.0
								if w <= wn + 0.001:
									continue
								var t := 1.0 if (f & 1) == 0 else 0.0
								var base := out.verts.size()
								var n := -_NORMAL[f]
								for q: Vector3 in [_point(g, wn, h, 0.0, a, t), _point(g, w, h, 0.0, a, t), _point(g, 0.0, h, w, a, t), _point(g, 0.0, h, wn, a, t)]:
									var vp := pos + q
									out.edge(0.5, 0.5, float(nbits), 0.55)
									var at := vp if pc == 0 else from_low + q
									out.vert(vp * vs + off, n, Color(pcol.r, pcol.g, pcol.b, k_col * 0.55), Vector2.ZERO, at[_U_AXIS[f]] * scale + tu0, at[_V_AXIS[f]] * scale + tv0, float(layer))
								out.tri(base, base + 1, base + 2, n)
								out.tri(base, base + 2, base + 3, n)

				if c.detail[id] != 0:
					for f in 6:
						if (exposed & (1 << f)) == 0 or s.cells[i + _face_offset(c, f)] != 0:
							continue
						if pc == 0:
							_detail_face(c, i, f, pos, Vector3i(x, y, z) + lat, mask, w, face_ao[f], role_layer, layer, pcol, k_col)
						else:
							_piece_plate(c, i, f, pos, w, face_ao[f], layer, pcol, k_col, nbits, from_low - pos, scale, tu0, tv0, Blocks.GLOW[id])

	if out.verts.is_empty():
		return {}
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = out.verts
	arrays[Mesh.ARRAY_NORMAL] = out.norms
	arrays[Mesh.ARRAY_COLOR] = out.cols
	arrays[Mesh.ARRAY_TEX_UV] = out.uvs
	arrays[Mesh.ARRAY_CUSTOM0] = out.tex
	arrays[Mesh.ARRAY_INDEX] = out.idx
	arrays[Mesh.ARRAY_CUSTOM1] = out.edg
	# Colliders stay the plain cubes: chamfers and plates are drawn, never collided with or built on.
	var faces := PackedVector3Array()
	if want_faces:
		faces = VoxelMesher.build_snap_gd(s, vs, off, true, role_layer)["faces"]
	var detail := {}
	for k in Kind.COUNT:
		if not c.inst[k].is_empty():
			detail[k] = PackedFloat32Array(c.inst[k])
	return {"arrays": arrays, "faces": faces, "detail": detail}


# --- detail --------------------------------------------------------------------------------

## A single block whose face `f` can carry detail: hull type with nothing at all in front of it. A piece has its own plate,
## so the detail of the blocks around it stops at its border.
static func _open(c: Ctx, i: int, f: int) -> bool:
	return c.detail[c.cells[i]] != 0 and c.cells[i + _face_offset(c, f)] == 0 and _code(c, i) == 0


## An open cell whose face `f` ends in a ledge towards `side` (index offset).
static func _ledge(c: Ctx, i: int, f: int, side: int) -> bool:
	return _open(c, i, f) and c.solid[c.cells[i + side]] == 0 and c.solid[c.cells[i + side + _face_offset(c, f)]] == 0


static func _is_window(f: int, l: Vector3i, u: int, v: int) -> bool:
	if (f >> 1) == 1:
		return false
	var every := p["window_every"] as int
	if posmod(v, every) != 1:
		return false
	var seg := p["window_segment"] as int
	var plane: int = l[f >> 1]
	var uo := u + _hash(f, plane, _div(v, every), 11) % seg
	var m := posmod(uo, seg)
	if m == 0 or m == seg - 1:
		return false
	return _rand(_div(uo, seg), _div(v, every), plane * 7 + f, 12) < (p["window"] as float)


## The zone of a face plane that (u, v) lies in: {} when calm or outside the zone's rectangle.
static func _zone(f: int, l: Vector3i, u: int, v: int) -> Dictionary:
	var zw := p["zone_w"] as int
	var zh := p["zone_h"] as int
	var plane: int = l[f >> 1]
	var by := _div(v, zh)
	var uo := u + _hash(f, plane, by, 31) % zw
	var bx := _div(uo, zw)
	var salt := plane * 7 + f
	var size := p["calm_size"] as int
	if _rand(_div(l.x, size), _div(l.y, size), _div(l.z, size), 32) < (p["calm_region"] as float):
		return {}
	if _rand(bx, by, salt, 33) < (p["calm_zone"] as float):
		return {}
	var h := _hash(bx, by, salt, 34)
	var rw := 2 + h % (zw - 1)
	var rh := 2 + (h >> 4) % (zh - 1)
	var ru := (h >> 8) % (zw - rw + 1)
	var rv := (h >> 12) % (zh - rh + 1)
	var cu := posmod(uo, zw) - ru
	var cv := posmod(v, zh) - rv
	if cu < 0 or cv < 0 or cu >= rw or cv >= rh:
		return {}
	return {"cu": cu, "cv": cv, "w": rw, "h": rh, "hash": _hash(bx, by, salt, 35)}


static func _inst(c: Ctx, kind: int, at: Vector3, x: Vector3, n: Vector3, scale: Vector3, col: Color, custom: Color) -> void:
	var z := x.cross(n)
	var bx := x * (scale.x * c.vs)
	var by := n * (scale.y * c.vs)
	var bz := z * (scale.z * c.vs)
	var o := at * c.vs + c.off
	c.inst[kind].append_array([bx.x, by.x, bz.x, o.x, bx.y, by.y, bz.y, o.y, bx.z, by.z, bz.z, o.z,
			col.r, col.g, col.b, col.a, custom.r, custom.g, custom.b, custom.a])


## Detail on one open face.
static func _detail_face(c: Ctx, i: int, f: int, pos: Vector3, l: Vector3i, mask: int, w: float, ao: PackedFloat32Array,
		role_layer: PackedInt32Array, layer: int, pcol: Color, k_col: float) -> void:
	var a := f >> 1
	var n := _NORMAL[f]
	var side := a != 1
	var u_axis := 2 if a == 0 else 0
	var v_axis := 1 if side else 2
	var u: int = l[u_axis]
	var v: int = l[v_axis]
	var tangent := _TANGENT[f]
	var centre := pos + Vector3(0.5, 0.5, 0.5) + n * 0.5
	var tint := Color(pcol.r * k_col, pcol.g * k_col, pcol.b * k_col, 1.0)
	var rnd := _rand(l.x, l.y, l.z, 40 + f)
	var custom := Color(float(layer), float(u), float(v), rnd)
	var udir := Vector3.ZERO
	udir[u_axis] = 1.0
	var vdir := Vector3.ZERO
	vdir[v_axis] = 1.0
	# In-plane neighbours: +u, -u, +v, -v.
	var step := PackedInt32Array([c.stride[u_axis], -c.stride[u_axis], c.stride[v_axis], -c.stride[v_axis]])
	var dirs: Array[Vector3] = [udir, -udir, vdir, -vdir]
	var convex := PackedByteArray([0, 0, 0, 0])
	var concave := PackedByteArray([0, 0, 0, 0])
	var fo := _face_offset(c, f)
	for d in 4:
		if c.solid[c.cells[i + step[d] + fo]] != 0:
			concave[d] = 1
		elif c.solid[c.cells[i + step[d]]] == 0:
			convex[d] = 1
	var interior := true
	for d in 4:
		interior = interior and _open(c, i + step[d], f)

	# Running lights on free corners, seen from above and below.
	if a == 1 and mask != 0:
		for du in 2:
			for dv in 2:
				if convex[du] == 0 or convex[2 + dv] == 0:
					continue
				if _rand(l.x * 2 + du, l.y * 2 + f, l.z * 2 + dv, 41) >= (p["light"] as float):
					continue
				var pick := _hash(l.x, l.z, du + dv * 2, 42) % 5
				var lc := Color(0.15, 1.0, 0.35) if pick <= 1 else (Color(0.8, 0.9, 1.0) if pick == 2 else Color(1.0, 0.12, 0.08))
				var at := centre + dirs[du] * (0.5 - w - 0.09) + dirs[2 + dv] * (0.5 - w - 0.09)
				_inst(c, Kind.LIGHT, at, tangent, n, Vector3.ONE, lc, Color(0, 0, 0, _rand(l.x, l.y, l.z, 43 + du * 2 + dv)))

	# Hazard stripe along a ledge.
	if a == 1:
		for d in 4:
			if convex[d] == 0:
				continue
			var run_step := c.stride[v_axis] if d < 2 else c.stride[u_axis]
			if not (_ledge(c, i + run_step, f, step[d]) or _ledge(c, i - run_step, f, step[d])):
				continue
			var along: int = l[v_axis] if d < 2 else l[u_axis]
			var across: int = l[u_axis] if d < 2 else l[v_axis]
			var seg := p["stripe_segment"] as int
			if _rand(_div(along, seg), across * 5 + d, l.y * 3 + f, 44) >= (p["stripe"] as float):
				continue
			var at := centre + dirs[d] * (0.5 - w - 0.11) + n * 0.006
			_inst(c, Kind.STRIPE, at, vdir if d < 2 else udir, n, Vector3.ONE, Color(1, 1, 1), Color(0, 0, 0, rnd))
			return

	if side and convex[0] + convex[1] == 0 and concave[0] + concave[1] < 2 and _is_window(f, l, u, v):
		_inst(c, Kind.WINDOW, centre, tangent, n, Vector3.ONE, tint, custom)
		return

	# Pipes where a floor or ledge meets a wall.
	for d in 4:
		if concave[d] == 0:
			continue
		var along_axis := v_axis if d < 2 else u_axis
		var across: int = l[u_axis] if d < 2 else l[v_axis]
		var seg := p["pipe_segment"] as int
		var along: int = l[along_axis]
		var shifted := along + _hash(across, l[a], f * 4 + d, 51) % seg
		var run := _div(shifted, seg)
		if _rand(run, across * 5 + d, l[a] * 7 + f, 52) >= (p["pipe"] as float):
			continue
		var same := PackedByteArray([0, 0])
		for end in 2:
			var sg := 1 if end == 0 else -1
			var j := i + c.stride[along_axis] * sg
			if _open(c, j, f) and c.solid[c.cells[j + step[d] + fo]] != 0 and _div(shifted + sg, seg) == run:
				same[end] = 1
		if same[0] + same[1] == 0:
			continue
		var dir := Vector3.ZERO
		dir[along_axis] = 1.0
		var at := centre + dirs[d] * 0.31
		# Turned so the thick pipe of the pair runs next to the wall (a turn, not a mirror: culling stays right).
		_inst(c, Kind.PIPE, at, dir if dir.cross(n).dot(dirs[d]) > 0.0 else -dir, n, Vector3.ONE, tint, custom)
		for end in 2:
			if same[end] == 0:
				_inst(c, Kind.PIPE_END, at, dir if end == 0 else -dir, n, Vector3.ONE, tint, custom)
		return

	# Raised panel plates and what sits on them.
	var zone := _zone(f, l, u, v)
	if zone.is_empty():
		if a == 1 and f == 2 and interior and _rand(l.x, l.y, l.z, 61) < (p["mast"] as float):
			var tall := 0.6 + 0.6 * rnd
			_inst(c, Kind.MAST, centre, tangent, n, Vector3(1, tall, 1), tint, custom)
			_inst(c, Kind.LIGHT, centre + n * (1.3 * tall), tangent, n, Vector3(0.6, 0.6, 0.6), Color(1.0, 0.12, 0.08), Color(0, 0, 0, 0.56 + 0.4 * rnd))
		return
	var h: int = zone["hash"]
	var cu: int = zone["cu"]
	var cv: int = zone["cv"]
	var zw: int = zone["w"]
	var zh: int = zone["h"]
	var height: float = (p["plate_high"] if (h & 3) == 0 else p["plate_low"]) as float
	# Some big rectangles on top faces become a low deckhouse: the only plate that changes a flat silhouette.
	var house := f == 2 and zw >= 3 and zh >= 3 and float((h >> 18) & 255) / 255.0 < (p["house"] as float)
	if house:
		height = p["house_height"] as float
	# Small voxels (ships) need relief that still reads from the chase camera.
	if c.vs < 0.75:
		height *= p["ship_relief"] as float
	# A plate continues into a neighbour that is open, in the same rectangle and not taken by a window.
	var cont := PackedByteArray([0, 0, 0, 0])
	var du_ := PackedInt32Array([1, -1, 0, 0])
	var dv_ := PackedInt32Array([0, 0, 1, -1])
	for d in 4:
		var nu := cu + du_[d]
		var nv := cv + dv_[d]
		if nu >= 0 and nv >= 0 and nu < zw and nv < zh and convex[d] == 0 and concave[d] == 0 and _open(c, i + step[d], f):
			var nl := l
			nl[u_axis] += du_[d]
			nl[v_axis] += dv_[d]
			if not (side and _is_window(f, nl, u + du_[d], v + dv_[d])):
				cont[d] = 1
	var gap := p["plate_gap"] as float
	var inset := PackedFloat32Array([0, 0, 0, 0])
	# Where another plate starts right next door the two meet in a thin seam; a sloped pair of walls there
	# would be a wide dark V that reads as a hole.
	var butt := PackedByteArray([0, 0, 0, 0])
	for d in 4:
		if cont[d] != 0:
			continue
		if convex[d] != 0:
			inset[d] = w + 0.04
		elif concave[d] == 0:
			var nl := l
			nl[u_axis] += du_[d]
			nl[v_axis] += dv_[d]
			if _open(c, i + step[d], f) and not _zone(f, nl, u + du_[d], v + dv_[d]).is_empty():
				butt[d] = 1
				inset[d] = gap * 0.35
			else:
				inset[d] = gap
	var plate_layer := layer
	var variant := (h >> 2) % 6
	if variant == 0:
		plate_layer = role_layer[Roles.PLATE]
	elif variant == 1:
		plate_layer = role_layer[Roles.ARMOR]
	var bright := 0.86 + 0.30 * float((h >> 6) & 15) / 15.0
	# A deckhouse has steep walls (superstructure), a plate a 45 degree edge.
	var slope := p["house_slope"] as float if house else 1.0
	var run := PackedFloat32Array([0, 0, 0, 0])
	for d in 4:
		run[d] = height * (0.12 if butt[d] != 0 else slope)
	var shift := float(h % 7) * 0.5
	_plate(c, pos, f, u_axis, v_axis, inset, cont, height, run, ao, pcol, k_col * bright, plate_layer, 0, u_axis, v_axis, Vector3.ZERO, 1.0, shift, shift)

	var feature := (h >> 10) % 4
	if float((h >> 14) & 255) / 255.0 < (p["feature"] as float):
		var at := centre + n * height
		var on_vent := Color(float(plate_layer), float(u), float(v), rnd)
		var bt := Color(tint.r * bright, tint.g * bright, tint.b * bright, 1.0)
		if feature == 0 and cu == zw / 2 and cv == zh / 2 and interior:
			_inst(c, Kind.HATCH, at, tangent, n, Vector3.ONE, bt, on_vent)
		elif feature == 1 and cv == 0 and cu >= 1 and cu <= mini(3, zw - 1) and convex[0] + convex[1] + convex[2] + convex[3] == 0:
			_inst(c, Kind.VENT, at, tangent, n, Vector3.ONE, bt, on_vent)
		elif feature == 2 and cu == (h >> 3) % zw and cv == (h >> 5) % zh and interior:
			_inst(c, Kind.BOXES, at, tangent if (h & 8) == 0 else -tangent, n, Vector3.ONE, bt, on_vent)
		elif feature == 3 and cv == zh - 1 and convex[2] + convex[3] == 0:
			var thin := Vector3(1, 0.7, 0.7)
			_inst(c, Kind.PIPE, at, udir, n, thin, bt, on_vent)
			if cont[0] == 0:
				_inst(c, Kind.PIPE_END, at, udir, n, thin, bt, on_vent)
			if cont[1] == 0:
				_inst(c, Kind.PIPE_END, at, -udir, n, thin, bt, on_vent)


## Where the plate of cell `i` (piece code `pc`) ends towards one side of face `f`: -1 = it runs on into the next block of
## the piece, else its inset from the block border (0 against a wall, `gap` at a joint, behind the chamfer at a free edge).
static func _plate_end(c: Ctx, i: int, pc: int, f: int, axis: int, sg: int, w: float, gap: float) -> float:
	var j := i + c.stride[axis] * sg
	var fo := _face_offset(c, f)
	if _same_piece(c, i, pc, axis, sg) and c.cells[j + fo] == 0:
		return -1.0
	if c.solid[c.cells[j + fo]] != 0:
		return 0.0
	return maxf(w + 0.04, gap) if c.solid[c.cells[j]] == 0 else gap


## One cell of the plate on an outer face of a piece: it runs on over the blocks of the piece, leaves a joint at its border and
## ends in a sloped wall at a hole. A face inside a crater (not on the outside of the piece) stays bare.
static func _piece_plate(c: Ctx, i: int, f: int, pos: Vector3, w: float, ao: PackedFloat32Array, layer: int, pcol: Color, k_col: float,
		nbits: int, origin: Vector3, scale: float, tu0: float, tv0: float, glow: Vector2) -> void:
	var pc := _code(c, i)
	var n := Pieces.size_of(pc)
	var a := f >> 1
	if Pieces.offset_of(pc)[a] != (n - 1 if (f & 1) == 0 else 0):
		return
	var u_axis := 2 if a == 0 else 0
	var v_axis := 1 if a != 1 else 2
	var gap := p["piece_gap_2" if n == 2 else "piece_gap_4"] as float
	var height := p["piece_height_2" if n == 2 else "piece_height_4"] as float
	if c.vs < 0.75:
		height *= p["ship_relief"] as float
	# Sides: +u, -u, +v, -v.
	var cont := PackedByteArray([0, 0, 0, 0])
	var inset := PackedFloat32Array([0, 0, 0, 0])
	var run := PackedFloat32Array([0, 0, 0, 0])
	var code := nbits
	for d in 4:
		var axis := u_axis if d < 2 else v_axis
		var sg := 1 if (d & 1) == 0 else -1
		run[d] = height
		if _same_piece(c, i, pc, axis, sg):
			code |= 5 << ((d ^ 1) * 3)
		var end := _plate_end(c, i, pc, f, axis, sg, w, gap)
		if end < 0.0:
			cont[d] = 1
		else:
			inset[d] = end
	# Around a hole the next block's plate may end earlier than this one: cap the step it leaves open on the border.
	var caps: Array[PackedFloat64Array] = []
	for d in 4:
		if cont[d] == 0:
			continue
		var j := i + c.stride[u_axis if d < 2 else v_axis] * (1 if (d & 1) == 0 else -1)
		var next := _code(c, j)
		for e: int in ([2, 3] if d < 2 else [0, 1]):
			var other := _plate_end(c, j, next, f, u_axis if e < 2 else v_axis, 1 if (e & 1) == 0 else -1, w, gap)
			var mine := 0.0 if cont[e] != 0 else inset[e] + height
			var theirs := 0.0 if other < 0.0 else other + height
			if theirs > mine + 0.001:
				# (side of the border, side the step is on, inset and top edge of this plate, then of the next one)
				caps.append(PackedFloat64Array([d, e, inset[e], mine, maxf(other, 0.0), theirs]))
	_plate(c, pos, f, u_axis, v_axis, inset, cont, height, run, ao, pcol, k_col, layer, code, _U_AXIS[f], _V_AXIS[f], origin, scale, tu0, tv0, caps, glow)


## One cell of a raised plate: top plus a sloped side wall wherever the plate ends. `code` is its edge code (the walls add the
## bevel bit); its texture coordinate on the axes `ta`, `tb` is (position + `origin`) * `scale` + (tu, tv). `glow` is for a
## plate that covers the block's own face (a piece), or its light strip would be lost.
static func _plate(c: Ctx, pos: Vector3, f: int, u_axis: int, v_axis: int, inset: PackedFloat32Array, cont: PackedByteArray,
		height: float, run: PackedFloat32Array, ao: PackedFloat32Array, pcol: Color, k: float, layer: int, code: int,
		ta: int, tb: int, origin: Vector3, scale: float, tu: float, tv: float, caps: Array[PackedFloat64Array] = [], glow := Vector2.ZERO) -> void:
	var n := _NORMAL[f]
	var pu := pos[u_axis]
	var pv := pos[v_axis]
	var out := c.out
	var u0 := inset[1]
	var u1 := 1.0 - inset[0]
	var v0 := inset[3]
	var v1 := 1.0 - inset[2]
	var tu0 := u0 + (run[1] if cont[1] == 0 else 0.0)
	var tu1 := u1 - (run[0] if cont[0] == 0 else 0.0)
	var tv0 := v0 + (run[3] if cont[3] == 0 else 0.0)
	var tv1 := v1 - (run[2] if cont[2] == 0 else 0.0)
	var plane := pos[f >> 1] + (1.0 if (f & 1) == 0 else 0.0)
	var sgn := 1.0 if (f & 1) == 0 else -1.0
	var make := func(lu: float, lv: float, lift: float) -> Vector3:
		var q := Vector3.ZERO
		q[f >> 1] = plane + sgn * lift
		q[u_axis] = pu + lu
		q[v_axis] = pv + lv
		return q
	var put := func(q: Vector3, nn: Vector3, br: float, bevel: int) -> void:
		var local := q - pos
		local[f >> 1] = 0.0
		out.edge(local[u_axis], local[v_axis], float(code + bevel), _ao_at(ao, f, local))
		var at := q + origin
		out.vert(q * c.vs + c.off, nn, Color(pcol.r, pcol.g, pcol.b, k * _ao_at(ao, f, local) * br * 0.8), glow,
				at[ta] * scale + tu, at[tb] * scale + tv, float(layer))
	var top: Array[Vector3] = [make.call(tu0, tv0, height), make.call(tu1, tv0, height), make.call(tu1, tv1, height), make.call(tu0, tv1, height)]
	var bot: Array[Vector3] = [make.call(u0, v0, 0.004), make.call(u1, v0, 0.004), make.call(u1, v1, 0.004), make.call(u0, v1, 0.004)]
	var base := out.verts.size()
	for q in top:
		put.call(q, n, 1.0, 0)
	out.tri(base, base + 1, base + 2, n)
	out.tri(base, base + 2, base + 3, n)
	# Side k runs from corner k to k+1: -v, +u, +v, -u.
	var side_dir := PackedInt32Array([3, 0, 2, 1])
	for s in 4:
		if cont[side_dir[s]] != 0:
			continue
		var j := (s + 1) % 4
		var outward := Vector3.ZERO
		var d := side_dir[s]
		outward[u_axis if d < 2 else v_axis] = 1.0 if (d == 0 or d == 2) else -1.0
		var nn := (outward * height + n * run[d]).normalized()
		base = out.verts.size()
		put.call(bot[s], nn, 0.68, 0)
		put.call(bot[j], nn, 0.68, 0)
		put.call(top[j], nn, 1.12, 4096)
		put.call(top[s], nn, 1.12, 4096)
		out.tri(base, base + 1, base + 2, nn)
		out.tri(base, base + 2, base + 3, nn)
	for cap in caps:
		var d := int(cap[0])
		var e := int(cap[1])
		var border := 1.0 if (d & 1) == 0 else 0.0
		var nn := Vector3.ZERO
		nn[u_axis if d < 2 else v_axis] = 1.0 if (d & 1) == 0 else -1.0
		base = out.verts.size()
		for point: Vector2 in [Vector2(cap[4], 0.004), Vector2(cap[5], height), Vector2(cap[3], height), Vector2(cap[2], 0.004)]:
			var across := 1.0 - point.x if (e & 1) == 0 else point.x
			var q: Vector3 = make.call(border if d < 2 else across, across if d < 2 else border, point.y)
			put.call(q, nn, 0.68 if point.y < 0.01 else 1.12, 4096)
		out.tri(base, base + 1, base + 2, nn)
		out.tri(base, base + 2, base + 3, nn)
