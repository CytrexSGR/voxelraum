class_name VoxelMesher
extends RefCounted
## Face-culling mesher with per-vertex ambient occlusion, plus a greedy box merger for colliders.
## Static functions only. Works on the padded cell array through index strides, no bounds checks.

const FormMesher := preload("res://src/look/form_mesher.gd")

const AO_BRIGHT: Array[float] = [0.5, 0.68, 0.85, 1.0]
## Edge (voxels) of the cells that pick between a block's two tiles (Roles.ALT) and shift the texture.
const VARIATION_CELL := 4
## COLOR.a holds the grey brightness divided by this, so it stays in [0, 1] at 8 bit; the shader multiplies it back.
const COLOR_A_SCALE := 0.8

# Face order: +X, -X, +Y, -Y, +Z, -Z. u x v = n for every face.
const _U_AXIS: Array[int] = [1, 2, 2, 0, 0, 1]
const _V_AXIS: Array[int] = [2, 1, 0, 2, 1, 0]


## Meshes the inner-coordinate region [x0,x1) x [y0,y1) x [z0,z1). Returns {} when nothing is
## visible, else {"arrays": Array, "faces": PackedVector3Array}. `role_layer` = Texture2DArray layer per
## visual role (`FactionKit.role_layer()`); empty = the player kit.
static func build(g: VoxelGrid, x0: int, y0: int, z0: int, x1: int, y1: int, z1: int, vs: float, off: Vector3, want_faces: bool, role_layer := PackedInt32Array()) -> Dictionary:
	return build_snap(MeshSnap.take(g, x0, y0, z0, x1, y1, z1), vs, off, want_faces, role_layer)


## Per block id: 1 where the cell is a cube (occludes neighbours, takes part in AO and colliders), 0 for
## air and props (Blocks.SHAPE_PROP are drawn as meshes by PropRenderer, no cube faces, no collision).
static func solid_table() -> PackedByteArray:
	var solid := PackedByteArray()
	solid.resize(Blocks.COUNT)
	for id in range(1, Blocks.COUNT):
		solid[id] = 0 if Blocks.SHAPE[id] == Blocks.SHAPE_PROP else 1
	return solid


## Same as `build` on a snapshot (thread safe: reads only `s`, touches no scene object). Native when
## `NativeCore.enabled()`, else (or when the native side refuses its input) `build_snap_gd`.
static func build_snap(s: MeshSnap, vs: float, off: Vector3, want_faces: bool, role_layer := PackedInt32Array()) -> Dictionary:
	if s.look:
		return FormMesher.build(s, vs, off, want_faces, role_layer)
	if NativeCore.enabled():
		if role_layer.is_empty():
			role_layer = FactionKits.get_kit(FactionKits.PLAYER).role_layer()
		var r := NativeCore.build_snap(s, vs, off, want_faces, role_layer)
		if not r.has("error"):
			return r
	return build_snap_gd(s, vs, off, want_faces, role_layer)


## The GDScript mesher: reference and fallback of the native one, output is bit-identical.
static func build_snap_gd(s: MeshSnap, vs: float, off: Vector3, want_faces: bool, role_layer := PackedInt32Array()) -> Dictionary:
	var x0 := 0
	var y0 := 0
	var z0 := 0
	var x1 := s.w
	var y1 := s.h
	var z1 := s.d
	var bf := Vector3(s.base)
	var cells := s.cells
	var hp := s.hp
	var shade := s.shade
	var paint := s.paint
	var px := s.px
	var pxy := s.pxy
	var axis_stride := PackedInt32Array([1, px, pxy])
	var axis_vec: Array[Vector3] = [Vector3.RIGHT, Vector3.UP, Vector3.BACK]

	var nst := PackedInt32Array([1, -1, px, -px, pxy, -pxy])
	var ust := PackedInt32Array()
	var vst := PackedInt32Array()
	var normals := PackedVector3Array()
	var corner_off := PackedVector3Array()  # 4 per face
	var cu := PackedInt32Array([-1, 1, 1, -1])
	var cv := PackedInt32Array([-1, -1, 1, 1])
	for f in 6:
		var ua: int = _U_AXIS[f]
		var va: int = _V_AXIS[f]
		ust.append(axis_stride[ua])
		vst.append(axis_stride[va])
		var na := f >> 1
		var n: Vector3 = axis_vec[na] * (1.0 if (f & 1) == 0 else -1.0)
		normals.append(n)
		var base := Vector3.ZERO
		if (f & 1) == 0:
			base = axis_vec[na]
		for k in 4:
			var o := base
			if cu[k] > 0:
				o += axis_vec[ua]
			if cv[k] > 0:
				o += axis_vec[va]
			corner_off.append(o)

	if role_layer.is_empty():
		role_layer = FactionKits.get_kit(FactionKits.PLAYER).role_layer()
	var solid := solid_table()
	var inv_hp := PackedFloat32Array()
	var glow := PackedVector2Array()
	var layer_of := PackedInt32Array()  # tile layer per block id (kit x role)
	var alt_of := PackedInt32Array()    # variant layer for big surfaces, -1 = none
	for id in Blocks.COUNT:
		inv_hp.append(0.0 if id == 0 else 1.0 / Blocks.HP[id])
		glow.append(Blocks.GLOW[id])
		var role: int = Blocks.ROLE[id]
		layer_of.append(role_layer[role])
		alt_of.append(role_layer[Roles.ALT[role] as int] if Roles.ALT.has(role) else -1)
	var paint_lin := PackedColorArray()
	for c in Blocks.PAINT:
		paint_lin.append(c.srgb_to_linear())
	var takes := PackedByteArray()
	takes.resize(Blocks.COUNT)
	for id in Pieces.BLOCKS:
		takes[id] = 1
	var rot := s.rot
	# Lattice position that survives a grid growth, as in FormMesher.
	var lat := Vector3i((off / vs + Vector3(0.001, 0.001, 0.001)).floor()) + s.base
	var bright := PackedFloat32Array([0.5, 0.68, 0.85, 1.0])
	var ua_axis := PackedInt32Array(_U_AXIS)
	var va_axis := PackedInt32Array(_V_AXIS)
	var sbx := s.base.x
	var sby := s.base.y
	var sbz := s.base.z

	# Upper bound: one quad per cell boundary plane along each axis. Arrays are cut to size at the end.
	var rw := maxi(x1 - x0, 0)
	var rh := maxi(y1 - y0, 0)
	var rd := maxi(z1 - z0, 0)
	var cap := (rw + 1) * rh * rd + rw * (rh + 1) * rd + rw * rh * (rd + 1)
	var verts := PackedVector3Array()
	verts.resize(cap * 4)
	var norms := PackedVector3Array()
	norms.resize(cap * 4)
	var cols := PackedColorArray()
	cols.resize(cap * 4)
	var uvs := PackedVector2Array()
	uvs.resize(cap * 4)
	# CUSTOM0 (RGB float): x,y = texture coordinate in voxels on the face plane (grid aligned, so panels
	# line up with voxel edges), z = tile layer in the shader's Texture2DArray.
	var tex := PackedFloat32Array()
	tex.resize(cap * 4 * 3)
	var idx := PackedInt32Array()
	idx.resize(cap * 6)
	var faces := PackedVector3Array()
	if want_faces:
		faces.resize(cap * 6)
	var ni := 0
	var nf := 0
	var ao := PackedInt32Array([0, 0, 0, 0])
	var nv := 0

	for z in range(z0, z1):
		for y in range(y0, y1):
			var i := (x0 + 1) + px * (y + 1) + pxy * (z + 1) - 1
			for x in range(x0, x1):
				i += 1
				var id := cells[i]
				if solid[id] == 0:
					continue
				var shade_f := 0.82 + 0.36 * float(shade[i]) / 255.0
				var dmg := clampf(hp[i] * inv_hp[id], 0.0, 1.0)
				var k_col := shade_f * (0.35 + 0.65 * dmg)
				var uv := glow[id]
				var pos := Vector3(x, y, z)
				var layer: int = layer_of[id]
				var tu0 := 0.0
				var tv0 := 0.0
				var alt: int = alt_of[id]
				var pcol := paint_lin[paint[i]] if paint[i] != 0 else Color(1, 1, 1)
				# Of a large piece (Pieces) one panel of the tile spans the whole side: coordinates count from its low corner.
				var pc := rot[i] if takes[id] != 0 else 0
				var scale := 1.0
				var from_low := Vector3.ZERO
				if pc != 0:
					var po := Pieces.offset_of(pc)
					from_low = Vector3(po)
					var tile := FormMesher.piece_tile(id, Pieces.size_of(pc), Vector3i(x, y, z) + lat - po, true)
					scale = tile.x
					tu0 = tile.y
					tv0 = tile.z
					if tile.w > 0.0 and alt >= 0:
						layer = alt
				elif alt >= 0:
					var hv := _cell_hash((x + sbx) / VARIATION_CELL, (y + sby) / VARIATION_CELL, (z + sbz) / VARIATION_CELL)
					if (hv & 1) != 0:
						layer = alt
					tu0 = float((hv >> 1) & 255) * (float(VARIATION_CELL) / 255.0)
					tv0 = float((hv >> 9) & 255) * (float(VARIATION_CELL) / 255.0)
				var fl := float(layer)
				for f in 6:
					var ai := i + nst[f]
					if solid[cells[ai]] != 0:
						continue
					var us := ust[f]
					var vss := vst[f]
					# Vertex AO in the air layer above the face.
					for k in 4:
						var s1 := solid[cells[ai + cu[k] * us]]
						var s2 := solid[cells[ai + cv[k] * vss]]
						var sc := solid[cells[ai + cu[k] * us + cv[k] * vss]]
						ao[k] = 0 if (s1 + s2 == 2) else 3 - (s1 + s2 + sc)
					var nrm := normals[f]
					var uax := ua_axis[f]
					var vax := va_axis[f]
					for k in 4:
						var vi := nv + k
						var vp := pos + bf + corner_off[f * 4 + k]
						verts[vi] = vp * vs + off
						var br := bright[ao[k]]
						cols[vi] = Color(pcol.r, pcol.g, pcol.b, k_col * br * COLOR_A_SCALE)
						norms[vi] = nrm
						uvs[vi] = uv
						var at := vp if pc == 0 else from_low + corner_off[f * 4 + k]
						tex[vi * 3] = at[uax] * scale + tu0
						tex[vi * 3 + 1] = at[vax] * scale + tv0
						tex[vi * 3 + 2] = fl
					# a=0 b=1 c=2 d=3; default diagonal a-c.
					var t0: int
					var t1: int
					var t2: int
					var t3: int
					var t4: int
					var t5: int
					if ao[0] + ao[2] < ao[1] + ao[3]:
						t0 = 1
						t1 = 0
						t2 = 3
						t3 = 1
						t4 = 3
						t5 = 2
					else:
						t0 = 0
						t1 = 2
						t2 = 1
						t3 = 0
						t4 = 3
						t5 = 2
					idx[ni] = nv + t0
					idx[ni + 1] = nv + t1
					idx[ni + 2] = nv + t2
					idx[ni + 3] = nv + t3
					idx[ni + 4] = nv + t4
					idx[ni + 5] = nv + t5
					ni += 6
					if want_faces:
						faces[nf] = verts[nv + t0]
						faces[nf + 1] = verts[nv + t1]
						faces[nf + 2] = verts[nv + t2]
						faces[nf + 3] = verts[nv + t3]
						faces[nf + 4] = verts[nv + t4]
						faces[nf + 5] = verts[nv + t5]
						nf += 6
					nv += 4

	if nv == 0:
		return {}
	verts.resize(nv)
	norms.resize(nv)
	cols.resize(nv)
	uvs.resize(nv)
	tex.resize(nv * 3)
	idx.resize(ni)
	faces.resize(nf)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_CUSTOM0] = tex
	arrays[Mesh.ARRAY_INDEX] = idx
	return {"arrays": arrays, "faces": faces}


## Collision triangles of the snapshot: the same surface as the `faces` of `build_snap`, but coplanar
## neighbouring faces are merged into rectangles (two triangles each, same winding, same corner order),
## ignoring block type, shade and damage. Flat hull needs far fewer triangles, which is what Jolt's
## mesh build time scales with. Thread safe.
static func collision_faces_snap(s: MeshSnap, vs: float, off: Vector3) -> PackedVector3Array:
	if NativeCore.enabled():
		return NativeCore.collision_faces_snap(s, vs, off)
	return collision_faces_snap_gd(s, vs, off)


## GDScript reference and fallback of `collision_faces_snap`.
static func collision_faces_snap_gd(s: MeshSnap, vs: float, off: Vector3) -> PackedVector3Array:
	var out := PackedVector3Array()
	var cells := s.cells
	var solid := solid_table()
	var dims := PackedInt32Array([s.w, s.h, s.d])
	var strides := PackedInt32Array([1, s.px, s.pxy])
	var bf := Vector3(s.base)
	var axis_vec: Array[Vector3] = [Vector3.RIGHT, Vector3.UP, Vector3.BACK]
	var used := PackedByteArray()
	for f in 6:
		var na := f >> 1
		var ua: int = _U_AXIS[f]
		var va: int = _V_AXIS[f]
		var nst := strides[na] * (1 if (f & 1) == 0 else -1)
		var du_n := dims[ua]
		var dv_n := dims[va]
		var us := strides[ua]
		var vs_ := strides[va]
		var plane_off := 1.0 if (f & 1) == 0 else 0.0
		var uvec: Vector3 = axis_vec[ua]
		var vvec: Vector3 = axis_vec[va]
		var nvec: Vector3 = axis_vec[na]
		used.resize(du_n * dv_n)
		for sl in dims[na]:
			used.fill(0)
			var base_i := strides[0] + strides[1] + strides[2] + strides[na] * sl
			var any := false
			for j in dv_n:
				for i in du_n:
					var ci := base_i + us * i + vs_ * j
					if solid[cells[ci]] != 0 and solid[cells[ci + nst]] == 0:
						used[i + du_n * j] = 1
						any = true
			if not any:
				continue
			for j in dv_n:
				var i := 0
				while i < du_n:
					if used[i + du_n * j] == 0:
						i += 1
						continue
					var w := 1
					while i + w < du_n and used[i + w + du_n * j] != 0:
						w += 1
					var h := 1
					while j + h < dv_n:
						var ok := true
						for k in w:
							if used[i + k + du_n * (j + h)] == 0:
								ok = false
								break
						if not ok:
							break
						h += 1
					for jj in h:
						for k in w:
							used[i + k + du_n * (j + jj)] = 0
					var a := (bf + nvec * (float(sl) + plane_off) + uvec * float(i) + vvec * float(j)) * vs + off
					var b := a + uvec * (float(w) * vs)
					var d := a + vvec * (float(h) * vs)
					var c := b + vvec * (float(h) * vs)
					out.append(a)
					out.append(c)
					out.append(b)
					out.append(a)
					out.append(d)
					out.append(c)
					i += w
	return out


## Mesh format flags for `ArrayMesh.add_surface_from_arrays` (CUSTOM0 = 3 floats, CUSTOM1 = 4 floats of the
## form mesher; the format bits of an absent array are ignored).
const SURFACE_FLAGS := (Mesh.ARRAY_CUSTOM_RGB_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)


## Deterministic integer hash of a cell, 31 bits.
static func _cell_hash(cx: int, cy: int, cz: int) -> int:
	var h := (cx * 73856093) ^ (cy * 19349663) ^ (cz * 83492791)
	h = ((h ^ (h >> 13)) * 1274126177) & 0x7fffffff
	return h ^ (h >> 16)


## Greedy 3D box merge of the filled cells in [x0,x1) x [y0,y1) x [z0,z1). Six ints per box:
## min x,y,z and size x,y,z (inner coordinates). Every filled cell is covered exactly once.
static func boxes(g: VoxelGrid, x0: int, y0: int, z0: int, x1: int, y1: int, z1: int) -> PackedInt32Array:
	return boxes_snap(MeshSnap.take(g, x0, y0, z0, x1, y1, z1))


## Same as `boxes` on a snapshot; box coordinates are grid inner coordinates (snapshot base added).
## Thread safe.
static func boxes_snap(s: MeshSnap) -> PackedInt32Array:
	if NativeCore.enabled():
		return NativeCore.boxes_snap(s)
	return boxes_snap_gd(s)


## GDScript reference and fallback of `boxes_snap`.
static func boxes_snap_gd(s: MeshSnap) -> PackedInt32Array:
	var out := PackedInt32Array()
	var cells := s.cells
	var solid := solid_table()
	var px := s.px
	var pxy := s.pxy
	var w := s.w
	var h := s.h
	var d := s.d
	var x0 := 0
	var y0 := 0
	var z0 := 0
	var x1 := w
	var y1 := h
	var z1 := d
	if w <= 0 or h <= 0 or d <= 0:
		return out
	var used := PackedByteArray()
	used.resize(w * h * d)
	for z in range(z0, z1):
		for y in range(y0, y1):
			for x in range(x0, x1):
				var li := (x - x0) + w * ((y - y0) + h * (z - z0))
				if used[li] != 0 or solid[cells[(x + 1) + px * (y + 1) + pxy * (z + 1)]] == 0:
					continue
				var dx := 1
				while x + dx < x1:
					var lj := li + dx
					if used[lj] != 0 or solid[cells[(x + dx + 1) + px * (y + 1) + pxy * (z + 1)]] == 0:
						break
					dx += 1
				var dy := 1
				while y + dy < y1:
					var ok := true
					for xx in range(x, x + dx):
						var lj := (xx - x0) + w * ((y + dy - y0) + h * (z - z0))
						if used[lj] != 0 or solid[cells[(xx + 1) + px * (y + dy + 1) + pxy * (z + 1)]] == 0:
							ok = false
							break
					if not ok:
						break
					dy += 1
				var dz := 1
				while z + dz < z1:
					var ok2 := true
					for yy in range(y, y + dy):
						for xx in range(x, x + dx):
							var lj := (xx - x0) + w * ((yy - y0) + h * (z + dz - z0))
							if used[lj] != 0 or solid[cells[(xx + 1) + px * (yy + 1) + pxy * (z + dz + 1)]] == 0:
								ok2 = false
								break
						if not ok2:
							break
					if not ok2:
						break
					dz += 1
				for zz in range(z, z + dz):
					for yy in range(y, y + dy):
						var base := (x - x0) + w * ((yy - y0) + h * (zz - z0))
						for xx in dx:
							used[base + xx] = 1
				out.append(x + s.base.x)
				out.append(y + s.base.y)
				out.append(z + s.base.z)
				out.append(dx)
				out.append(dy)
				out.append(dz)
	return out
