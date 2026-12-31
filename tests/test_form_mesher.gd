extends SceneTree
## The form look's chunk mesher: the native VoxelCore.build_form against FormMesher.build_gd, bit for bit, and what both
## must keep (chunk borders, growth, the PLAIN path).
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_form_mesher.gd [-- --seeds=150]
## Without the library (bin/*.so missing) the equality part is skipped (SKIP) and the GDScript part runs.

const FormMesher := preload("res://src/look/form_mesher.gd")
const CHUNK := 16

var _failed := 0
var _checks := 0
var _seeds := 150
var _compared := 0
var _kinds := {}
var _rng := RandomNumberGenerator.new()


func _check(name: String, ok: bool, reason := "") -> void:
	_checks += 1
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--seeds="):
			_seeds = int(a.substr(8))
	_run()


func _run() -> void:
	_test_chunk_borders()
	_test_growth()
	_test_plain_untouched()
	_test_piece_seams()
	_test_piece_plates()
	_test_piece_tiles()
	_test_piece_borders_and_growth()
	if NativeCore.available():
		NativeCore.set_enabled(true)
		_test_comparison_bites()
		_test_random_grids()
		_test_real_structures()
		_test_empty_and_full()
		_test_bad_input()
		_test_dispatch_flag()
		await _test_threads()
		_test_all_kinds_seen()
	else:
		print("SKIP native equality: library not loaded (build it with tools/build_native.sh)")
	print("failed: ", _failed, " of ", _checks, " checks, ", _compared, " chunks compared")
	quit(1 if _failed > 0 else 0)


# --- comparison ------------------------------------------------------------------------------

## "" when both results are the same down to the bit pattern (-0.0 differs from 0.0), else the reason.
func _diff(a: Dictionary, b: Dictionary) -> String:
	if a.is_empty() or b.is_empty():
		return "" if (a.is_empty() and b.is_empty()) else "one empty (gd %d keys, native %d keys)" % [a.size(), b.size()]
	if a.keys() != b.keys():
		return "keys %s vs %s" % [a.keys(), b.keys()]
	var aa: Array = a["arrays"]
	var ba: Array = b["arrays"]
	if aa.size() != ba.size():
		return "arrays size %d vs %d" % [aa.size(), ba.size()]
	for k in aa.size():
		if typeof(aa[k]) != typeof(ba[k]):
			return "slot %d type %d vs %d" % [k, typeof(aa[k]), typeof(ba[k])]
		if aa[k] != null:
			var d := _diff_bytes(var_to_bytes(aa[k]), var_to_bytes(ba[k]))
			if d != "":
				return "slot %d %s" % [k, d]
	if var_to_bytes(a["faces"]) != var_to_bytes(b["faces"]):
		return "faces differ"
	var da: Dictionary = a["detail"]
	var db: Dictionary = b["detail"]
	if da.keys() != db.keys():
		return "detail kinds %s vs %s" % [da.keys(), db.keys()]
	for k: int in da:
		var d := _diff_bytes(var_to_bytes(da[k]), var_to_bytes(db[k]))
		if d != "":
			return "detail kind %d %s" % [k, d]
	return ""


func _diff_bytes(a: PackedByteArray, b: PackedByteArray) -> String:
	if a.size() != b.size():
		return "size %d vs %d bytes" % [a.size(), b.size()]
	if a == b:
		return ""
	for i in a.size():
		if a[i] != b[i]:
			return "bytes differ (first at %d)" % i
	return ""


## Twin against native for one snapshot, with and without faces. "" when equal.
func _compare(s: MeshSnap, vs: float, off: Vector3, role_layer := PackedInt32Array()) -> String:
	var rl := role_layer if not role_layer.is_empty() else _player_layers()
	_compared += 1
	for want_faces: bool in [false, true]:
		var gd := FormMesher.build_gd(s, vs, off, want_faces, rl)
		var nat := NativeCore.build_form(s, vs, off, want_faces, rl)
		if nat.has("error"):
			return "native error: %s" % nat["error"]
		var d := _diff(gd, nat)
		if d != "":
			return "faces=%s %s" % [want_faces, d]
		for k: int in nat.get("detail", {}):
			_kinds[k] = true
	return ""


func _compare_chunks(label: String, g: VoxelGrid, vs: float, off: Vector3, role_layer := PackedInt32Array()) -> void:
	var bad := ""
	var n := 0
	for s in _chunks(g):
		var d := _compare(s, vs, off, role_layer)
		n += 1
		if d != "":
			bad = "chunk at %s: %s" % [s.base, d]
			break
	_check("%s identical (%d chunks compared)" % [label, n], bad == "", bad)


# --- fixtures --------------------------------------------------------------------------------

func _player_layers() -> PackedInt32Array:
	return FactionKits.get_kit(FactionKits.PLAYER).role_layer()


func _chunks(g: VoxelGrid) -> Array[MeshSnap]:
	var out: Array[MeshSnap] = []
	for z in range(0, g.sz, CHUNK):
		for y in range(0, g.sy, CHUNK):
			for x in range(0, g.sx, CHUNK):
				out.append(MeshSnap.take(g, x, y, z, mini(x + CHUNK, g.sx), mini(y + CHUNK, g.sy), mini(z + CHUNK, g.sz)))
	return out


func _whole(g: VoxelGrid) -> MeshSnap:
	return MeshSnap.take(g, 0, 0, 0, g.sx, g.sy, g.sz)


## All block ids, props, holes, damage, paint and shade.
func _random_grid(seed_value: int) -> VoxelGrid:
	_rng.seed = seed_value
	var sx := _rng.randi_range(1, 20)
	var sy := _rng.randi_range(1, 20)
	var sz := _rng.randi_range(1, 20)
	if seed_value % 7 == 0:
		sx = CHUNK
		sy = CHUNK
		sz = CHUNK
	var g := VoxelGrid.new(sx, sy, sz)
	var densities := [0.04, 0.3, 0.6, 0.9, 1.0]
	var dens: float = densities[seed_value % densities.size()]
	# 0 = any id, 1 = one id, 2 = two ids, 3 = hull types only (most detail)
	var mode := (seed_value / 2) % 4
	var hulls: Array = FormMesher.p["detail_ids"]
	var only_a := _rng.randi_range(1, Blocks.COUNT - 1)
	var only_b: int = hulls[_rng.randi_range(0, hulls.size() - 1)]
	for z in sz:
		for y in sy:
			for x in sx:
				if _rng.randf() >= dens:
					continue
				var id := _rng.randi_range(1, Blocks.COUNT - 1)
				if mode == 1:
					id = only_a
				elif mode == 2:
					id = only_a if _rng.randf() < 0.3 else only_b
				elif mode == 3:
					id = hulls[_rng.randi_range(0, hulls.size() - 1)]
				var paint := _rng.randi_range(0, 15) if _rng.randf() < 0.3 else 0
				g.set_at(x, y, z, id, _rng.randi_range(0, 255), _rng.randi_range(0, Pieces.MAX_CODE), paint)
				var r := _rng.randf()
				if r < 0.15:
					g.hp[g.index(x, y, z)] = 0.0
				elif r < 0.4:
					g.hp[g.index(x, y, z)] = _rng.randf() * Blocks.HP[id] * 1.5
	return g


## Hull boxes of many sizes, some cut out again: flat decks, walls, ledges and inner corners, where the detail lives.
func _built_grid(seed_value: int, size: Vector3i) -> VoxelGrid:
	_rng.seed = seed_value
	var g := VoxelGrid.new(size.x, size.y, size.z)
	var ids: Array[int] = [Blocks.HULL, Blocks.HULL, Blocks.ARMOR, Blocks.S_HULL, Blocks.PLATE, Blocks.ACCENT]
	for n in 60:
		var a := Vector3i(_rng.randi_range(0, size.x - 1), _rng.randi_range(0, size.y - 1), _rng.randi_range(0, size.z - 1))
		var b := (a + Vector3i(_rng.randi_range(1, 12), _rng.randi_range(1, 8), _rng.randi_range(1, 12))).min(size)
		var id := 0 if n % 4 == 3 else ids[_rng.randi_range(0, ids.size() - 1)]
		var paint := 3 if n % 11 == 5 else 0
		for z in range(a.z, b.z):
			for y in range(a.y, b.y):
				for x in range(a.x, b.x):
					if id == 0:
						g.set_index(g.index(x, y, z), 0)
					else:
						g.set_at(x, y, z, id, 128, 0, paint)
	return g


## A large piece of block `id` with its low corner at `low`; what lies outside the grid is left out.
func _put_piece(g: VoxelGrid, low: Vector3i, id: int, n: int, paint := 0) -> void:
	var cells := Pieces.cube(low, n)
	var codes := Pieces.codes(n)
	for k in cells.size():
		var c := cells[k]
		if g.inside(c.x, c.y, c.z):
			g.set_at(c.x, c.y, c.z, id, 128, codes[k], paint)


## Pieces of every block and size strewn over `g`, some of them cut and shot into.
func _stamp_pieces(g: VoxelGrid, seed_value: int, count := 30) -> VoxelGrid:
	_rng.seed = seed_value
	for k in count:
		var n := 2 if k % 3 != 0 else 4
		var low := Vector3i(_rng.randi_range(-1, g.sx - 2), _rng.randi_range(-1, g.sy - 2), _rng.randi_range(-1, g.sz - 2))
		_put_piece(g, low, Pieces.BLOCKS[_rng.randi_range(0, Pieces.BLOCKS.size() - 1)], n, 3 if k % 7 == 0 else 0)
		for hole in _rng.randi_range(0, 3):
			var c := low + Vector3i(_rng.randi_range(0, n - 1), _rng.randi_range(0, n - 1), _rng.randi_range(0, n - 1))
			if g.inside(c.x, c.y, c.z):
				g.set_index(g.index(c.x, c.y, c.z), 0)
	return g


## The vertices of the form mesh of the whole grid (GDScript), one entry per vertex: {p, n, u, v, layer, fu, fv, flags}.
func _verts(r: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if r.is_empty():
		return out
	var a: Array = r["arrays"]
	var pos: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	var nrm: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
	var tex: PackedFloat32Array = a[Mesh.ARRAY_CUSTOM0]
	var edg: Variant = a[Mesh.ARRAY_CUSTOM1]
	for i in pos.size():
		var v := {"p": pos[i], "n": nrm[i], "u": tex[i * 3], "v": tex[i * 3 + 1], "layer": tex[i * 3 + 2]}
		if edg != null:
			var e: PackedFloat32Array = edg
			v["fu"] = e[i * 4]
			v["fv"] = e[i * 4 + 1]
			v["flags"] = floori(e[i * 4 + 2] + 0.001)
		out.append(v)
	return out


func _form(g: VoxelGrid) -> Dictionary:
	return FormMesher.build_gd(MeshSnap.take_gd(g, 0, 0, 0, g.sx, g.sy, g.sz), 1.0, Vector3.ZERO, false, _player_layers())


## The four edge types of a vertex's code: -u, +u, -v, +v.
func _types(flags: int) -> Array[int]:
	return [flags & 7, (flags >> 3) & 7, (flags >> 6) & 7, (flags >> 9) & 7]


# --- tests -----------------------------------------------------------------------------------

## No seam between the blocks of one piece (edge type 5), a joint (1) between two pieces or a piece and a single block,
## and every vertex of a piece says its size.
func _test_piece_seams() -> void:
	var g := VoxelGrid.new(6, 6, 6)
	_put_piece(g, Vector3i(2, 2, 2), Blocks.GLASS, 2)
	g.paint[g.index(2, 2, 2)] = 4
	var faces_ok := true
	var bevels_ok := true
	var sized := true
	var seen_bevel := false
	for v in _verts(_form(g)):
		var flags: int = v["flags"]
		var t := _types(flags)
		sized = sized and (flags & 8192) != 0 and (flags & 16384) == 0
		if (flags & 4096) != 0:
			seen_bevel = true
			var ends := [t[0], t[1]]
			ends.sort()
			bevels_ok = bevels_ok and ends == [0, 5]
		else:
			t.sort()
			faces_ok = faces_ok and t == [4, 4, 5, 5]
	_check("2x2x2: each block face runs on to the two next to it in the piece, also when painted apart", faces_ok)
	_check("2x2x2: a chamfer runs on along the piece", bevels_ok and seen_bevel)
	_check("2x2x2: every vertex carries the size", sized)

	var big := VoxelGrid.new(6, 6, 6)
	_put_piece(big, Vector3i(1, 1, 1), Blocks.GLASS, 4)
	big.set_index(big.index(2, 4, 2), 0)
	var seams := 0
	var runs := 0
	var ok := true
	for v in _verts(_form(big)):
		var flags: int = v["flags"]
		ok = ok and (flags & 16384) != 0 and (flags & 8192) == 0
		# Not the chamfers, nor the caps of their notches: those show only the middle of a face (u = v = 0.5).
		if (flags & 4096) == 0 and not (v["fu"] == 0.5 and v["fv"] == 0.5):
			for t in _types(flags):
				seams += int(t == 0 or t == 1)
				runs += int(t == 5)
	_check("shot 4x4x4: no seam and no joint left on any face", ok and seams == 0 and runs > 0, "seams %d, runs %d" % [seams, runs])

	for other: int in [2, 0]:
		var two := VoxelGrid.new(8, 6, 6)
		_put_piece(two, Vector3i(2, 2, 2), Blocks.GLASS, 2)
		if other == 2:
			_put_piece(two, Vector3i(4, 2, 2), Blocks.GLASS, 2)
		else:
			two.set_at(4, 2, 2, Blocks.GLASS, 128)
		var joints := 0
		for v in _verts(_form(two)):
			var p: Vector3 = v["p"]
			if (v["flags"] as int) & 4096 == 0 and absf(p.x - 4.0) < 0.001:
				for t in _types(v["flags"] as int):
					joints += int(t == 1)
		_check("a joint where a piece meets %s" % ("another piece" if other == 2 else "a single block"), joints > 0)

	var single := VoxelGrid.new(6, 6, 6)
	single.set_at(2, 2, 2, Blocks.GLASS, 128)
	single.set_at(3, 2, 2, Blocks.GLASS, 128)
	var plain := true
	for v in _verts(_form(single)):
		plain = plain and (v["flags"] as int) < 8192 and not _types(v["flags"] as int).has(5)
	_check("single blocks: no size bits, no type 5", plain)


## One raised plate per outer face of a piece and nothing else on it: no greeble, bare faces inside a crater, and the
## details of the single blocks around it stop at its border.
func _test_piece_plates() -> void:
	var g := VoxelGrid.new(8, 8, 8)
	_put_piece(g, Vector3i(2, 2, 2), Blocks.HULL, 4)
	var r := _form(g)
	var top := 0.0
	var runs_ok := true
	var lifted := 0
	for v in _verts(r):
		var p: Vector3 = v["p"]
		top = maxf(top, p.y)
		if p.y > 6.01 and (v["flags"] as int) & 4096 == 0 and (v["n"] as Vector3).y > 0.99:
			lifted += 1
			var t := _types(v["flags"] as int)
			runs_ok = runs_ok and t.count(5) >= 2 and t.count(5) + t.count(0) == 4
	_check("4x4x4 hull: a raised plate on the top face", top > 6.05 and top < 6.6 and lifted > 0, "top %s" % top)
	_check("4x4x4 hull: the plate runs on over its blocks", runs_ok and lifted > 0)
	_check("4x4x4 hull: no greebles", (r["detail"] as Dictionary).is_empty(), "%s" % [(r["detail"] as Dictionary).keys()])

	# The plate of a piece covers the tile, so it carries the block's own glow (the lit strips of accent hull).
	for n: int in [2, 4]:
		var lit := VoxelGrid.new(8, 8, 8)
		_put_piece(lit, Vector3i(2, 2, 2), Blocks.ACCENT, n)
		var arrays: Array = _form(lit)["arrays"]
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
		var plate := 0
		var dark := 0
		for k in verts.size():
			if verts[k].y > 2.01 + n:
				plate += 1
				dark += 1 if uvs[k] != Blocks.GLOW[Blocks.ACCENT] else 0
		_check("%dx%dx%d accent: the outer plate glows like the block" % [n, n, n], plate > 0 and dark == 0, "%d of %d dark" % [dark, plate])

	g.set_index(g.index(3, 5, 3), 0)
	var crater := 0
	for v in _verts(_form(g)):
		var p: Vector3 = v["p"]
		if p.x > 3.01 and p.x < 3.99 and p.z > 3.01 and p.z < 3.99 and p.y > 5.01 and p.y < 5.5:
			crater += 1
	_check("a face inside a crater of a piece stays bare", crater == 0, "%d vertices above the floor" % crater)

	var on_piece := 0
	var strays := 0
	var around := 0
	for sd in 6:
		var deck := VoxelGrid.new(14, 4, 14)
		for z in deck.sz:
			for y in deck.sy:
				for x in deck.sx:
					deck.set_at(x, y, z, Blocks.HULL, 128)
		_put_piece(deck, Vector3i(5, 0, 5), Blocks.HULL, 4)
		var rd := FormMesher.build_gd(MeshSnap.take_gd(deck, 0, 0, 0, deck.sx, deck.sy, deck.sz), 1.0, Vector3(sd * 11, 0, sd * 5), false, _player_layers())
		var off := Vector3(sd * 11, 0, sd * 5)
		var detail: Dictionary = rd["detail"]
		for kind: int in detail:
			var list: PackedFloat32Array = detail[kind]
			for i in range(0, list.size(), 20):
				around += 1
				var at := Vector3(list[i + 3], list[i + 7], list[i + 11]) - off
				if at.x > 5.01 and at.x < 8.99 and at.z > 5.01 and at.z < 8.99 and at.y > 3.9:
					on_piece += 1
		for v in _verts(rd):
			var p: Vector3 = (v["p"] as Vector3) - off
			if p.x > 5.01 and p.x < 8.99 and p.z > 5.01 and p.z < 8.99 and p.y > 4.01 and (v["flags"] as int) & 16384 == 0:
				strays += 1
	_check("in a deck of single blocks the greebles stay off the piece", on_piece == 0 and around > 0, "%d on the piece, %d in all" % [on_piece, around])
	_check("plates of single blocks do not run onto the piece", strays == 0, "%d vertices" % strays)


## One panel of the tile over the whole side of a piece (Pieces.TILE_CELLS), one tile layer, both meshers.
func _test_piece_tiles() -> void:
	var listed := true
	for id in Pieces.BLOCKS:
		# A light tile is 3 x 3 lamps: a light piece shows one of them.
		listed = listed and Pieces.TILE_CELLS.has(id) and (is_equal_approx(Pieces.TILE_CELLS[id] as float, 4.0 / 3.0) if id == Blocks.LIGHT
				else [1, 2, 4].has(Pieces.TILE_CELLS[id]))
	_check("every piece block says how many blocks its panel spans", listed)
	for id in Pieces.BLOCKS:
		for n: int in [2, 4]:
			var g := VoxelGrid.new(8, 8, 8)
			_put_piece(g, Vector3i(2, 2, 2), id, n)
			for look: bool in [true, false]:
				# A window of the form mesher is drawn by its shader from cell coordinates; the cube mesher has the tile alone,
				# whose pane spans 2 blocks.
				var t: float = 2.0 if id == Blocks.GLASS and not look else Pieces.TILE_CELLS[id]
				var s := MeshSnap.take_gd(g, 0, 0, 0, g.sx, g.sy, g.sz)
				var r := FormMesher.build_gd(s, 1.0, Vector3.ZERO, false, _player_layers()) if look else VoxelMesher.build_snap_gd(s, 1.0, Vector3.ZERO, false, _player_layers())
				var shifts := {}
				var layers := {}
				for v in _verts(r):
					layers[v["layer"]] = true
					if (v["n"] as Vector3).y > 0.99:
						var p: Vector3 = v["p"]
						# The top face lies in (z, x); what is left after the piece's own coordinates is the panel.
						var du: float = (v["u"] as float) - (p.z - 2.0) * t / n
						var dv: float = (v["v"] as float) - (p.x - 2.0) * t / n
						shifts[Vector2(snappedf(du, 0.001), snappedf(dv, 0.001))] = true
				var panel: Vector2 = shifts.keys()[0] if shifts.size() == 1 else Vector2(-1, -1)
				var whole := panel.x >= 0.0 and panel.y >= 0.0 and panel.x < 4.0 and panel.y < 4.0 and fmod(panel.x, t) == 0.0 and fmod(panel.y, t) == 0.0
				if id == Blocks.LIGHT:
					whole = panel.is_equal_approx(Vector2.ONE * snappedf(t, 0.001))  # the middle lamp
				_check("%s %dx%dx%d %s: one panel over the side, one layer" % [Blocks.NAME[id], n, n, n, "form" if look else "cube"],
						shifts.size() == 1 and whole and layers.size() == 1, "shifts %s, layers %s" % [shifts.keys(), layers.keys()])


## Pieces across chunk borders and after growth look the same: only the one-cell border is read, and the panel
## depends on the place in the lattice.
func _test_piece_borders_and_growth() -> void:
	var rl := _player_layers()
	var off := Vector3(-16, -8, -8)
	for sd in 3:
		var g := _stamp_pieces(_built_grid(400 + sd, Vector3i(CHUNK * 2, CHUNK, CHUNK)), 40 + sd)
		_put_piece(g, Vector3i(14, 5, 5), Blocks.HULL, 4)
		var split: Array[Dictionary] = []
		for s: MeshSnap in _chunks(g):
			split.append(FormMesher.build_gd(s, 1.0, off, false, rl))
		var joined: Array[Dictionary] = [FormMesher.build_gd(MeshSnap.take_gd(g, 0, 0, 0, g.sx, g.sy, g.sz), 1.0, off, false, rl)]
		var a := _soup(split)
		var b := _soup(joined)
		_check("pieces across a chunk border, grid %d" % sd, a == b and b.size() > 0, "split %d, joined %d" % [a.size(), b.size()])
	var g := _stamp_pieces(_built_grid(31, Vector3i(20, 12, 18)), 5)
	var shift := Vector3i(5, 2, 7)
	var big := g.grown(shift, Vector3i(g.sx, g.sy, g.sz) + shift + Vector3i(3, 1, 2))
	var vs := 0.5
	var low_off := Vector3(-5, -3, -4.5)
	var a := FormMesher.build_gd(MeshSnap.take_gd(g, 0, 0, 0, g.sx, g.sy, g.sz), vs, low_off, false, rl)
	var b := FormMesher.build_gd(MeshSnap.take_gd(big, 0, 0, 0, big.sx, big.sy, big.sz), vs, low_off - Vector3(shift) * vs, false, rl)
	var bad := ""
	for slot: int in [Mesh.ARRAY_VERTEX, Mesh.ARRAY_NORMAL, Mesh.ARRAY_COLOR, Mesh.ARRAY_INDEX, Mesh.ARRAY_CUSTOM1]:
		if not _close(a["arrays"][slot], b["arrays"][slot]):
			bad += " slot %d" % slot
	_check("growth keeps the pieces as they look", bad == "", "differs:" + bad)

## The comparison must see the smallest change: one block's hit points, one bit of one instance.
func _test_comparison_bites() -> void:
	var g := _built_grid(5, Vector3i(CHUNK, CHUNK, CHUNK))
	var rl := _player_layers()
	var before := NativeCore.build_form(_whole(g), 1.0, Vector3.ZERO, false, rl)
	for i in g.cells.size():
		if g.cells[i] == Blocks.HULL:
			g.hp[i] *= 0.5
	_check("comparison sees damage", _diff(before, NativeCore.build_form(_whole(g), 1.0, Vector3.ZERO, false, rl)) != "")
	var other := before.duplicate(true)
	var kind: int = (other["detail"] as Dictionary).keys()[0]
	var list: PackedFloat32Array = other["detail"][kind]
	list[0] = -0.0 if list[0] == 0.0 else list[0] + 0.001
	other["detail"][kind] = list
	_check("comparison sees one instance float", _diff(before, other) != "")


func _test_random_grids() -> void:
	var vss: Array[float] = [1.0, 0.5, 0.25, 0.3, 1.7, 2.0]
	var bad := ""
	for sd in range(1, _seeds + 1):
		var g := _random_grid(sd)
		var vs: float = vss[sd % vss.size()]
		var off := Vector3.ZERO if sd % 3 == 0 else Vector3(_rng.randf_range(-90, 90), _rng.randf_range(-90, 90), _rng.randf_range(-90, 90))
		var rl := FactionKits.get_kit(FactionKits.PIRATE).role_layer() if sd % 4 == 0 else PackedInt32Array()
		# Every third grid as a region inside it, so the border holds real neighbours and base is not zero.
		var s := _whole(g)
		if sd % 3 == 1 and g.sx > 3 and g.sy > 3 and g.sz > 3:
			s = MeshSnap.take(g, 1, 2, 1, g.sx - 1, g.sy - 1, g.sz - 2)
		var d := _compare(s, vs, off, rl)
		if d != "":
			bad = "seed %d: %s" % [sd, d]
			break
	_check("%d random grids identical" % _seeds, bad == "", bad)
	for sd in 6:
		var g := _built_grid(100 + sd, Vector3i(40, 24, 40))
		if sd >= 3:
			_stamp_pieces(g, 60 + sd, 200)
		_compare_chunks("built grid %d%s" % [sd, " with pieces" if sd >= 3 else ""], g, 0.5 if sd % 2 == 0 else 1.0, Vector3(-20, -12, -20) * (0.5 if sd % 2 == 0 else 1.0))


func _test_real_structures() -> void:
	for spec: Array in [["home station", Blueprints.station()], ["player ship", Blueprints.player()]]:
		var bp: Dictionary = spec[1]
		var g := bp["grid"] as VoxelGrid
		var vs := bp["voxel_size"] as float
		_compare_chunks(spec[0] as String, g, vs, -Vector3(g.sx, g.sy, g.sz) * 0.5 * vs)
	var npc := StationComposer.compose(1, "shipwrights", 101, 1)
	_compare_chunks("composed station", npc, 1.0, -Vector3(npc.sx, npc.sy, npc.sz) * 0.5)


## The triangles (all vertex attributes) and detail instances of some chunks as one sorted list.
func _soup(parts: Array[Dictionary]) -> PackedStringArray:
	var out := PackedStringArray()
	for r in parts:
		if r.is_empty():
			continue
		var a: Array = r["arrays"]
		var pos: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var nrm: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
		var col: PackedColorArray = a[Mesh.ARRAY_COLOR]
		var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
		var tex: PackedFloat32Array = a[Mesh.ARRAY_CUSTOM0]
		var edg: PackedFloat32Array = a[Mesh.ARRAY_CUSTOM1]
		var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX]
		for t in range(0, idx.size(), 3):
			var tri: Array = []
			for k in 3:
				var v := idx[t + k]
				tri.append_array([pos[v], nrm[v], col[v], uv[v], tex.slice(v * 3, v * 3 + 3), edg.slice(v * 4, v * 4 + 4)])
			out.append(var_to_bytes(tri).hex_encode())
		var detail: Dictionary = r["detail"]
		for kind: int in detail:
			var list: PackedFloat32Array = detail[kind]
			for i in range(0, list.size(), 20):
				out.append("%d:%s" % [kind, list.slice(i, i + 20).to_byte_array().hex_encode()])
	out.sort()
	return out


## Two chunks side by side must give exactly what meshing them as one region gives: no gap, no face twice, and every
## decision at the border (chamfer, plate, pipe, window) the same from both sides.
func _test_chunk_borders() -> void:
	var rl := _player_layers()
	var off := Vector3(-16, -8, -8)
	for sd in 4:
		var g := _built_grid(200 + sd, Vector3i(CHUNK * 2, CHUNK, CHUNK))
		var split: Array[Dictionary] = []
		for s in _chunks(g):
			split.append(FormMesher.build(s, 1.0, off, false, rl))
		var joined: Array[Dictionary] = [FormMesher.build(_whole(g), 1.0, off, false, rl)]
		var a := _soup(split)
		var b := _soup(joined)
		_check("chunk border, grid %d (%d triangles and instances)" % [sd, b.size()], a == b and b.size() > 0, "split %d, joined %d" % [a.size(), b.size()])


## A grid that grows (build mode) keeps its pattern: the same cells give the same mesh and detail at the same place.
## Cell coordinates shift, so float32 sums may round differently: compared to a tenth of a millimetre.
func _test_growth() -> void:
	var rl := _player_layers()
	var vs := 0.5
	var g := _built_grid(31, Vector3i(20, 12, 18))
	var off := Vector3(-5, -3, -4.5)
	var shift := Vector3i(5, 2, 7)
	var big := g.grown(shift, Vector3i(g.sx, g.sy, g.sz) + shift + Vector3i(3, 1, 2))
	var a := FormMesher.build(_whole(g), vs, off, false, rl)
	var b := FormMesher.build(_whole(big), vs, off - Vector3(shift) * vs, false, rl)
	var bad := ""
	for slot: int in [Mesh.ARRAY_VERTEX, Mesh.ARRAY_NORMAL, Mesh.ARRAY_COLOR, Mesh.ARRAY_TEX_UV, Mesh.ARRAY_INDEX, Mesh.ARRAY_CUSTOM1]:
		if not _close(a["arrays"][slot], b["arrays"][slot]):
			bad += " slot %d" % slot
	var da: Dictionary = a["detail"]
	var db: Dictionary = b["detail"]
	if da.keys() != db.keys():
		bad += " detail kinds"
	else:
		for kind: int in da:
			if not _close(da[kind], db[kind]):
				bad += " detail %d" % kind
	_check("growth keeps the pattern in place", bad == "" and da.size() > 0, "differs:" + bad)


func _close(a: Variant, b: Variant) -> bool:
	var x := _numbers(a)
	var y := _numbers(b)
	if x.size() != y.size():
		return false
	for i in x.size():
		if absf(x[i] - y[i]) > 0.0001:
			return false
	return true


## Any packed array of floats, vectors, colours or ints as a flat float list.
func _numbers(v: Variant) -> PackedFloat32Array:
	if v is PackedInt32Array:
		return PackedFloat32Array(Array(v as PackedInt32Array))
	if v is PackedVector3Array:
		return (v as PackedVector3Array).to_byte_array().to_float32_array()
	if v is PackedVector2Array:
		return (v as PackedVector2Array).to_byte_array().to_float32_array()
	if v is PackedColorArray:
		return (v as PackedColorArray).to_byte_array().to_float32_array()
	return v as PackedFloat32Array


## Headless and graphics "plain" snapshots carry look = false: the cube mesher's bytes, nothing added.
func _test_plain_untouched() -> void:
	var rl := _player_layers()
	var g := _built_grid(8, Vector3i(CHUNK, CHUNK, CHUNK))
	var s := _whole(g)
	s.look = false
	var plain := VoxelMesher.build_snap(s, 1.0, Vector3.ZERO, true, rl)
	var cube := VoxelMesher.build_snap_gd(s, 1.0, Vector3.ZERO, true, rl)
	var same := var_to_bytes(plain) == var_to_bytes(cube)
	_check("plain snapshot: cube mesher output, no detail, no CUSTOM1", same and not plain.has("detail") and plain["arrays"][Mesh.ARRAY_CUSTOM1] == null)
	s.look = true
	var form := VoxelMesher.build_snap(s, 1.0, Vector3.ZERO, true, rl)
	_check("look snapshot: form mesher output", form.has("detail") and form["arrays"][Mesh.ARRAY_CUSTOM1] != null)
	_check("colliders of the look are the plain cubes", (form["faces"] as PackedVector3Array) == (cube["faces"] as PackedVector3Array) and (form["faces"] as PackedVector3Array).size() > 0)


func _test_empty_and_full() -> void:
	var rl := _player_layers()
	var air := _whole(VoxelGrid.new(CHUNK, CHUNK, CHUNK))
	_check("empty chunk gives {}", NativeCore.build_form(air, 1.0, Vector3.ZERO, true, rl).is_empty() and FormMesher.build_gd(air, 1.0, Vector3.ZERO, true, rl).is_empty())
	var full := VoxelGrid.new(CHUNK * 3, CHUNK * 3, CHUNK * 3)
	for z in full.sz:
		for y in full.sy:
			for x in full.sx:
				full.set_at(x, y, z, Blocks.HULL)
	var inner := MeshSnap.take(full, CHUNK, CHUNK, CHUNK, CHUNK * 2, CHUNK * 2, CHUNK * 2)
	_check("buried chunk gives {}", NativeCore.build_form(inner, 1.0, Vector3.ZERO, false, rl).is_empty() and FormMesher.build_gd(inner, 1.0, Vector3.ZERO, false, rl).is_empty())
	var corner := MeshSnap.take(full, 0, 0, 0, CHUNK, CHUNK, CHUNK)
	var d := _compare(corner, 1.0, Vector3.ZERO)
	_check("full chunk at a corner identical", d == "", d)
	var alone := VoxelGrid.new(CHUNK, CHUNK, CHUNK)
	for z in CHUNK:
		for y in CHUNK:
			for x in CHUNK:
				alone.set_at(x, y, z, Blocks.ARMOR)
	d = _compare(_whole(alone), 0.25, Vector3(3, -2, 1))
	_check("free standing full chunk identical", d == "", d)


func _test_bad_input() -> void:
	var rl := _player_layers()
	var g := _built_grid(9, Vector3i(8, 8, 8))
	var good := NativeCore.build_form(_whole(g), 1.0, Vector3.ZERO, false, rl)
	var cut := _whole(g)
	cut.cells = cut.cells.slice(0, cut.cells.size() / 2)
	_check("truncated snapshot is refused", NativeCore.build_form(cut, 1.0, Vector3.ZERO, false, rl).has("error"))
	var short_hp := _whole(g)
	short_hp.hp = short_hp.hp.slice(0, 10)
	_check("short hp array is refused", NativeCore.build_form(short_hp, 1.0, Vector3.ZERO, false, rl).has("error"))
	var thin := _whole(g)
	thin.px = thin.w
	_check("bad stride is refused", NativeCore.build_form(thin, 1.0, Vector3.ZERO, false, rl).has("error"))
	_check("short role_layer is refused", NativeCore.build_form(_whole(g), 1.0, Vector3.ZERO, false, rl.slice(0, 2)).has("error"))
	var ok: Variant = ClassDB.class_call_static(&"VoxelCore", &"configure_form", PackedFloat32Array([0.1]), PackedByteArray(), PackedFloat64Array(), PackedFloat64Array(), PackedInt32Array())
	_check("bad form tables are refused", ok is bool and not (ok as bool))
	_check("refused tables leave the old ones", _diff(good, NativeCore.build_form(_whole(g), 1.0, Vector3.ZERO, false, rl)) == "")


func _test_dispatch_flag() -> void:
	var rl := _player_layers()
	var s := _whole(_built_grid(12, Vector3i(12, 12, 12)))
	NativeCore.count_calls = true
	NativeCore.calls = 0
	var on := FormMesher.build(s, 1.0, Vector3.ZERO, false, rl)
	_check("flag on: FormMesher.build runs native", NativeCore.calls == 1, "calls %d" % NativeCore.calls)
	NativeCore.set_enabled(false)
	NativeCore.calls = 0
	var off := FormMesher.build(s, 1.0, Vector3.ZERO, false, rl)
	_check("flag off: FormMesher.build runs GDScript", NativeCore.calls == 0, "calls %d" % NativeCore.calls)
	NativeCore.set_enabled(true)
	NativeCore.count_calls = false
	_check("same result either way", _diff(off, on) == "", _diff(off, on))


## Many jobs at once, on fresh template caches, give the bytes of one job at a time.
func _test_threads() -> void:
	var rl := _player_layers()
	var snaps: Array[MeshSnap] = []
	for sd in 12:
		snaps.append_array(_chunks(_built_grid(300 + sd, Vector3i(32, 16, 32))))
		snaps.append(_whole(_random_grid(sd + 1)))
	var serial: Array[Dictionary] = []
	for s in snaps:
		serial.append(NativeCore.build_form(s, 0.5, Vector3(-8, -4, -8), true, rl))
	var bad := ""
	for round_index in 4:
		_check("fresh form tables", NativeCore._configure_form())
		var results: Array = []
		results.resize(snaps.size() * 3)
		var job := func(k: int) -> void: results[k] = NativeCore.build_form(snaps[k % snaps.size()], 0.5, Vector3(-8, -4, -8), true, rl)
		var group := WorkerThreadPool.add_group_task(job, results.size(), -1, true)
		while not WorkerThreadPool.is_group_task_completed(group):
			await process_frame
		WorkerThreadPool.wait_for_group_task_completion(group)
		for k in results.size():
			var d := _diff(serial[k % snaps.size()], results[k] as Dictionary)
			if d != "":
				bad = "round %d job %d: %s" % [round_index, k, d]
	_check("%d jobs at once give the same bytes" % (snaps.size() * 3 * 4), bad == "", bad)


func _test_all_kinds_seen() -> void:
	var missing := []
	for k: int in FormMesher.Kind.COUNT:
		if k != FormMesher.Kind.NUMBER and not _kinds.has(k):
			missing.append(FormMesher.Kind.keys()[k])
	_check("every detail kind occurred in the comparisons", missing.is_empty(), "missing %s" % [missing])
