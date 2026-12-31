## Greeble meshes of the "form" look (built once, in voxel units: x = along the face, y = outwards,
## z = down on side faces), their materials and how far each kind is drawn (detail_layer.gd draws them).
## Vertex colour: rgb = factor on the block's colour, a = material (MODE_*). UV2.x = the kind's share of the draw distance.
extends RefCounted

const FormMesher := preload("res://src/look/form_mesher.gd")

const MODE_HULL := 1.0
const MODE_METAL := 0.75
const MODE_PANE := 0.5
const MODE_LAMP := 0.25
const MODE_PAINT := 0.0
## Kinds that throw a shadow.
const CASTS: Array[int] = [FormMesher.Kind.VENT, FormMesher.Kind.HATCH, FormMesher.Kind.BOXES, FormMesher.Kind.PIPE,
	FormMesher.Kind.PIPE_END, FormMesher.Kind.MAST, FormMesher.Kind.WINDOW]
## Share of FormParams' draw distance per kind, in the order of FormMesher.Kind: small things go first, windows and masts last.
const CUT_SHARE: Array[float] = [0.35, 0.35, 0.5, 0.55, 0.45, 1.0, 0.4, 1.0, 0.7, 0.3]
## Factor on every distance at the REDUCED level.
const REDUCED_REACH := 0.5
const _META := &"detail_materials"

static var _meshes: Array[ArrayMesh] = []


class Builder:
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	var uvs := PackedVector2Array()
	var idx := PackedInt32Array()

	func face(pts: Array[Vector3], nn: Array[Vector3], col: Color, uv: Array[Vector2] = []) -> void:
		var base := verts.size()
		for k in pts.size():
			verts.append(pts[k])
			norms.append(nn[k if nn.size() > 1 else 0])
			cols.append(col)
			uvs.append(uv[k] if not uv.is_empty() else Vector2.ZERO)
		var n := nn[0]
		for k in range(1, pts.size() - 1):
			if (pts[k] - pts[0]).cross(pts[k + 1] - pts[0]).dot(n) > 0.0:
				idx.append_array([base, base + k + 1, base + k])
			else:
				idx.append_array([base, base + k, base + k + 1])

	## Box from y0 to y1 whose top is inset by `bev` (no bottom face).
	func box(x0: float, x1: float, y0: float, y1: float, z0: float, z1: float, col: Color, bev := 0.0) -> void:
		var b: Array[Vector3] = [Vector3(x0, y0, z0), Vector3(x1, y0, z0), Vector3(x1, y0, z1), Vector3(x0, y0, z1)]
		var t: Array[Vector3] = [Vector3(x0 + bev, y1, z0 + bev), Vector3(x1 - bev, y1, z0 + bev),
				Vector3(x1 - bev, y1, z1 - bev), Vector3(x0 + bev, y1, z1 - bev)]
		face(t, [Vector3.UP], col)
		var out: Array[Vector3] = [Vector3.FORWARD, Vector3.RIGHT, Vector3.BACK, Vector3.LEFT]
		for s in 4:
			var j := (s + 1) % 4
			var n := out[s]
			if bev > 0.0:
				n = (out[s] * (y1 - y0) + Vector3.UP * bev).normalized()
			face([b[s], b[j], t[j], t[s]], [n], col)

	## Cylinder along x (axis 0) or y (axis 1), smooth; `caps` closes both ends.
	func tube(axis: int, from: float, to: float, centre: Vector3, r: float, col: Color, caps := false, seg := 8) -> void:
		var along := Vector3.ZERO
		along[axis] = 1.0
		var e1 := Vector3.UP if axis == 0 else Vector3.RIGHT
		var e2 := along.cross(e1)
		var ring: Array[Vector3] = []
		for k in seg:
			var a := TAU * (float(k) + 0.5) / float(seg)
			ring.append(e1 * cos(a) + e2 * sin(a))
		var a0 := centre + along * from
		var a1 := centre + along * to
		for k in seg:
			var j := (k + 1) % seg
			face([a0 + ring[k] * r, a0 + ring[j] * r, a1 + ring[j] * r, a1 + ring[k] * r], [ring[k], ring[j], ring[j], ring[k]], col)
		if caps:
			var p0: Array[Vector3] = []
			var p1: Array[Vector3] = []
			for k in seg:
				p0.append(a0 + ring[k] * r)
				p1.append(a1 + ring[k] * r)
			face(p0, [-along], col)
			face(p1, [along], col)

	func mesh(share: float) -> ArrayMesh:
		var reach := PackedVector2Array()
		reach.resize(verts.size())
		reach.fill(Vector2(share, 0.0))
		var a := []
		a.resize(Mesh.ARRAY_MAX)
		a[Mesh.ARRAY_TEX_UV2] = reach
		a[Mesh.ARRAY_VERTEX] = verts
		a[Mesh.ARRAY_NORMAL] = norms
		a[Mesh.ARRAY_COLOR] = cols
		a[Mesh.ARRAY_TEX_UV] = uvs
		a[Mesh.ARRAY_INDEX] = idx
		var m := ArrayMesh.new()
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
		return m


static func _c(f: float, mode: float) -> Color:
	return Color(f, f, f, mode)


static func _quad(hx: float, hz: float, share: float) -> ArrayMesh:
	var b := Builder.new()
	b.face([Vector3(-hx, 0, -hz), Vector3(hx, 0, -hz), Vector3(hx, 0, hz), Vector3(-hx, 0, hz)], [Vector3.UP], Color.WHITE,
			[Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])
	return b.mesh(share)


static func _build_meshes() -> void:
	_meshes.resize(FormMesher.Kind.COUNT)
	# Vent: rim, dark recess, slats.
	var b := Builder.new()
	b.box(-0.39, 0.39, 0.0, 0.085, -0.31, -0.23, _c(1.05, MODE_HULL), 0.025)
	b.box(-0.39, 0.39, 0.0, 0.085, 0.23, 0.31, _c(1.05, MODE_HULL), 0.025)
	b.box(-0.39, -0.31, 0.0, 0.085, -0.23, 0.23, _c(1.05, MODE_HULL), 0.025)
	b.box(0.31, 0.39, 0.0, 0.085, -0.23, 0.23, _c(1.05, MODE_HULL), 0.025)
	b.box(-0.31, 0.31, 0.0, 0.015, -0.23, 0.23, _c(0.35, MODE_METAL))
	for k in 4:
		var zz := -0.165 + 0.11 * float(k)
		b.box(-0.31, 0.31, 0.015, 0.065, zz - 0.022, zz + 0.022, _c(2.2, MODE_METAL), 0.012)
	_meshes[FormMesher.Kind.VENT] = b.mesh(CUT_SHARE[FormMesher.Kind.VENT])
	# Hatch: a square lid with four corner bolts, one long hinge on the left and an upright handle right of the middle. No pair
	# of small parts stands over a bar, so no turn of it reads as a face.
	b = Builder.new()
	b.box(-0.37, 0.37, 0.0, 0.048, -0.37, 0.37, _c(0.9, MODE_HULL), 0.022)
	b.box(-0.29, 0.29, 0.048, 0.051, -0.29, 0.29, _c(0.45, MODE_HULL))
	b.box(-0.265, 0.265, 0.051, 0.08, -0.265, 0.265, _c(1.1, MODE_HULL), 0.014)
	for x: float in [-0.33, 0.33]:
		for z: float in [-0.33, 0.33]:
			b.box(x - 0.018, x + 0.018, 0.048, 0.062, z - 0.018, z + 0.018, _c(1.4, MODE_METAL), 0.006)
	b.box(-0.30, -0.245, 0.048, 0.098, -0.20, 0.20, _c(0.8, MODE_HULL), 0.014)
	for z: float in [-0.14, 0.06]:
		b.box(0.115, 0.145, 0.08, 0.108, z, z + 0.03, _c(1.3, MODE_METAL))
	b.box(0.11, 0.15, 0.108, 0.126, -0.15, 0.10, _c(2.2, MODE_METAL), 0.007)
	_meshes[FormMesher.Kind.HATCH] = b.mesh(CUT_SHARE[FormMesher.Kind.HATCH])
	# A cluster of machinery boxes.
	b = Builder.new()
	b.box(-0.38, 0.02, 0.0, 0.20, -0.34, 0.10, _c(0.92, MODE_HULL), 0.04)
	b.box(-0.30, -0.06, 0.20, 0.27, -0.26, 0.0, _c(0.55, MODE_HULL), 0.02)
	b.box(0.08, 0.36, 0.0, 0.11, -0.30, 0.34, _c(1.1, MODE_HULL), 0.03)
	b.tube(1, 0.0, 0.17, Vector3(-0.18, 0, 0.27), 0.11, _c(1.5, MODE_METAL), true)
	b.box(-0.12, 0.10, 0.02, 0.07, 0.24, 0.30, _c(1.0, MODE_METAL))
	b.box(0.12, 0.32, 0.11, 0.125, -0.22, -0.14, Color(0.9, 0.55, 0.05, MODE_PAINT))
	_meshes[FormMesher.Kind.BOXES] = b.mesh(CUT_SHARE[FormMesher.Kind.BOXES])
	# Pipe pair (thick at +z) over one cell, with its clamps.
	b = Builder.new()
	b.tube(0, -0.5, 0.5, Vector3(0, 0.125, 0.05), 0.09, _c(0.85, MODE_HULL))
	b.tube(0, -0.5, 0.5, Vector3(0, 0.075, -0.11), 0.048, _c(1.7, MODE_METAL))
	b.box(-0.045, 0.045, 0.0, 0.232, -0.055, 0.155, _c(0.55, MODE_HULL), 0.02)
	b.box(-0.03, 0.03, 0.0, 0.135, -0.17, -0.055, _c(0.55, MODE_HULL), 0.01)
	_meshes[FormMesher.Kind.PIPE] = b.mesh(CUT_SHARE[FormMesher.Kind.PIPE])
	b = Builder.new()
	b.box(0.36, 0.5, 0.0, 0.23, -0.18, 0.165, _c(5.0, MODE_METAL), 0.035)
	_meshes[FormMesher.Kind.PIPE_END] = b.mesh(CUT_SHARE[FormMesher.Kind.PIPE_END])
	# Window: a low frame with a dark reveal inside, so the pane reads as set back; a small sill; two panes, UV.x = pane number.
	b = Builder.new()
	var w := 0.45
	var h := 0.17
	b.box(-w, w, 0.0, 0.048, -h - 0.05, -h, _c(1.05, MODE_HULL), 0.022)
	b.box(-w - 0.015, w + 0.015, 0.0, 0.072, h, h + 0.05, _c(1.15, MODE_HULL), 0.022)
	b.box(-w, -w + 0.045, 0.0, 0.048, -h, h, _c(0.95, MODE_HULL), 0.018)
	b.box(w - 0.045, w, 0.0, 0.048, -h, h, _c(0.95, MODE_HULL), 0.018)
	var inner := w - 0.045
	# Reveal: wide under the lintel (its shadow), thin at the sides.
	b.box(-inner, inner, 0.0, 0.022, -h, -h + 0.035, _c(0.3, MODE_METAL))
	b.box(-inner, -inner + 0.018, 0.0, 0.022, -h + 0.035, h, _c(0.3, MODE_METAL))
	b.box(inner - 0.018, inner, 0.0, 0.022, -h + 0.035, h, _c(0.3, MODE_METAL))
	for k in 2:
		var x0 := -inner + inner * float(k)
		var x1 := x0 + inner
		b.face([Vector3(x0, 0.012, -h), Vector3(x1, 0.012, -h), Vector3(x1, 0.012, h), Vector3(x0, 0.012, h)], [Vector3.UP],
				_c(1.0, MODE_PANE), [Vector2(float(k), 0), Vector2(float(k) + 0.999, 0), Vector2(float(k) + 0.999, 1), Vector2(float(k), 1)])
	b.box(-0.016, 0.016, 0.0, 0.036, -h, h, _c(0.55, MODE_HULL))
	_meshes[FormMesher.Kind.WINDOW] = b.mesh(CUT_SHARE[FormMesher.Kind.WINDOW])
	# Running light: socket and lens.
	b = Builder.new()
	b.box(-0.065, 0.065, 0.0, 0.045, -0.065, 0.065, _c(1.0, MODE_METAL), 0.012)
	b.box(-0.04, 0.04, 0.045, 0.095, -0.04, 0.04, _c(1.0, MODE_LAMP), 0.015)
	_meshes[FormMesher.Kind.LIGHT] = b.mesh(CUT_SHARE[FormMesher.Kind.LIGHT])
	# Sensor mast: main rod, a short second one, a panel aerial.
	b = Builder.new()
	b.box(-0.18, 0.18, 0.0, 0.11, -0.15, 0.15, _c(0.9, MODE_HULL), 0.045)
	# Bright metal: thin rods in the hull's own tone vanish against space.
	b.tube(1, 0.11, 0.85, Vector3.ZERO, 0.034, _c(5.0, MODE_METAL))
	b.tube(1, 0.85, 1.28, Vector3.ZERO, 0.016, _c(5.0, MODE_METAL))
	b.tube(1, 0.11, 0.48, Vector3(0.11, 0, 0.07), 0.018, _c(3.8, MODE_METAL), true)
	b.box(-0.17, -0.03, 0.55, 0.78, -0.02, 0.02, _c(1.4, MODE_HULL), 0.02)
	_meshes[FormMesher.Kind.MAST] = b.mesh(CUT_SHARE[FormMesher.Kind.MAST])
	_meshes[FormMesher.Kind.NUMBER] = _quad(1.25, 0.40, CUT_SHARE[FormMesher.Kind.NUMBER])
	_meshes[FormMesher.Kind.STRIPE] = _quad(0.5, 0.085, CUT_SHARE[FormMesher.Kind.STRIPE])


static func mesh(kind: int) -> ArrayMesh:
	if _meshes.is_empty():
		_build_meshes()
	return _meshes[kind]


static func is_decal(kind: int) -> bool:
	return kind == FormMesher.Kind.NUMBER or kind == FormMesher.Kind.STRIPE


static func casts_shadow(kind: int) -> bool:
	return Look.full() and CASTS.has(kind)


## Distance in metres at which the longest-reaching kind is gone, for a body of voxel size `vs`: ships reach less than stations.
static func _reach(vs: float) -> float:
	return (FormMesher.p["draw_distance"] as float) * vs * (1.0 if Look.full() else REDUCED_REACH)


static func cut_distance(kind: int, vs: float) -> float:
	return _reach(vs) * CUT_SHARE[kind]


## [greeble material, decal material] that go with a hull material, filled from its parameters and the current level. They are
## kept on the hull material, so they live exactly as long as it does.
static func materials(hull: ShaderMaterial, kit_id: int, vs: float) -> Array[ShaderMaterial]:
	if not hull.has_meta(_META):
		var fresh: Array[ShaderMaterial] = [ShaderMaterial.new(), ShaderMaterial.new()]
		fresh[0].shader = load("res://src/look/greeble.gdshader") as Shader
		fresh[1].shader = load("res://src/look/decal.gdshader") as Shader
		hull.set_meta(_META, fresh)
	var pair: Array[ShaderMaterial] = hull.get_meta(_META)
	for m in pair:
		m.set_shader_parameter("reach", _reach(vs))
	var m := pair[0]
	for n: String in ["albedo_tex", "voxels_per_tile", "albedo_gain", "albedo_tint", "roughness_value", "specular_value"]:
		m.set_shader_parameter(n, hull.get_shader_parameter(n))
	m.set_shader_parameter("cool_light", FactionKits.get_kit(kit_id).light_colour)
	m.set_shader_parameter("window_energy", FormMesher.p["window_energy"])
	m.set_shader_parameter("window_lit", FormMesher.p["window_lit"])
	m.set_shader_parameter("lamp_energy", FormMesher.p["light_energy"])
	var dressed: bool = hull.get_shader_parameter("mat_surf") != null
	m.set_shader_parameter("hull_mat", dressed)
	if dressed:
		for n: String in ["mat_surf", "mat_tint", "albedo_ceiling"]:
			var val: Variant = hull.get_shader_parameter(n)
			if val != null:
				m.set_shader_parameter(n, val)
	return pair
