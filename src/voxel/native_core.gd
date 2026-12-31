class_name NativeCore
extends RefCounted
## Bridge to the native voxel core (GDExtension `VoxelCore`, sources in `native/`, library in `bin/`).
## Meshing, collision faces and collision boxes run in C++ when the library is present and
## `Tuning.native_core` is on; otherwise (no .so, load failure, flag off, bad input) the GDScript
## originals in `VoxelMesher` and `FormMesher` run. Both produce bit-identical output (`tests/test_native_core.gd`,
## `tests/test_form_mesher.gd`).
##
## Thread safety: the native functions are pure functions of their arguments plus the block and form tables
## set once here at script load (main thread). No scene object, no mutable global state, so they run
## on WorkerThreadPool tasks. `enabled()` reads one static bool.

const LIB_PATH := "res://bin/voxelcore.gdextension"
## Must equal VoxelCore::api_version() of the library, else the library is not used.
const API_VERSION := 14
const _FormParams := preload("res://src/look/form_params.gd")

static var _tuning: Tuning = Tuning.g()
static var _loaded: bool = _load_or_warn()
static var _on: bool = _loaded and _wanted()
## Test hook: when true every native call is counted (main thread only, not synchronised).
static var count_calls := false
static var calls := 0


## True when the native path is used: library loaded and configured, and `Tuning.native_core` on.
static func enabled() -> bool:
	return _on


## True when the library is loaded (independent of the flag).
static func available() -> bool:
	return _loaded


## Switches the native path on or off at run time (tests, benchmarks). Writes `Tuning.native_core`
## too. Has no effect on `available()`; a missing library stays off.
static func set_enabled(on: bool) -> void:
	_tuning.native_core = on
	_on = _loaded and on


static func build_snap(s: MeshSnap, vs: float, off: Vector3, want_faces: bool, role_layer: PackedInt32Array) -> Dictionary:
	if count_calls:
		calls += 1
	var r: Variant = ClassDB.class_call_static(&"VoxelCore", &"build_snap", s.cells, s.hp, s.shade, s.paint, s.rot, s.px, s.pxy, Vector3i(s.w, s.h, s.d), s.base, vs, off, want_faces, role_layer)
	if r is Dictionary:
		return r as Dictionary
	return {"error": "native call failed"}


## `FarLod.merge_gd` in C++ (2x2x2 cells to one block); {} when the native side refuses its input.
static func merge_cells(cells: PackedByteArray, hp: PackedFloat32Array, shade: PackedByteArray, paint: PackedByteArray, dims: Vector3i) -> Dictionary:
	if count_calls:
		calls += 1
	var r: Variant = ClassDB.class_call_static(&"VoxelCore", &"merge_cells", cells, hp, shade, paint, dims, Blocks.LAMPS)
	if r is Dictionary:
		return r as Dictionary
	return {}


## `FormMesher.build` in C++; {"error": String} when the native side refuses its input (caller falls back).
static func build_form(s: MeshSnap, vs: float, off: Vector3, want_faces: bool, role_layer: PackedInt32Array) -> Dictionary:
	if count_calls:
		calls += 1
	var r: Variant = ClassDB.class_call_static(&"VoxelCore", &"build_form", s.cells, s.hp, s.shade, s.paint, s.rot, s.px, s.pxy, Vector3i(s.w, s.h, s.d), s.base, vs, off, want_faces, role_layer)
	if r is Dictionary:
		return r as Dictionary
	return {"error": "native call failed"}


static func collision_faces_snap(s: MeshSnap, vs: float, off: Vector3) -> PackedVector3Array:
	if count_calls:
		calls += 1
	var r: Variant = ClassDB.class_call_static(&"VoxelCore", &"collision_faces_snap", s.cells, s.px, s.pxy, Vector3i(s.w, s.h, s.d), s.base, vs, off)
	if r is PackedVector3Array:
		return r as PackedVector3Array
	return PackedVector3Array()


static func boxes_snap(s: MeshSnap) -> PackedInt32Array:
	if count_calls:
		calls += 1
	var r: Variant = ClassDB.class_call_static(&"VoxelCore", &"boxes_snap", s.cells, s.px, s.pxy, Vector3i(s.w, s.h, s.d), s.base)
	if r is PackedInt32Array:
		return r as PackedInt32Array
	return PackedInt32Array()


## Snapshot copy of `MeshSnap.take`; {} when the native side refuses the region (caller falls back).
static func take(g: VoxelGrid, x0: int, y0: int, z0: int, x1: int, y1: int, z1: int) -> Dictionary:
	if count_calls:
		calls += 1
	var r: Variant = ClassDB.class_call_static(&"VoxelCore", &"take", g.cells, g.hp, g.shade, g.paint, g.rot, g.px, g.pxy, Vector3i(x0, y0, z0), Vector3i(x1, y1, z1))
	if r is Dictionary:
		return r as Dictionary
	return {}


## `VoxelGrid.find_detached`; null when the native side refuses its input (caller falls back).
static func find_detached(g: VoxelGrid, removed: PackedInt32Array, anchor: int) -> Variant:
	if count_calls:
		calls += 1
	return ClassDB.class_call_static(&"VoxelCore", &"find_detached", g.cells, g.px, g.pxy, g.count, removed, anchor)


## `VoxelGrid.extract`: the part's new grid and the parent with the cells cleared; null when the native side refuses its
## input (caller falls back). Takes the cells out of `g` (arrays, count and mass sums) exactly like `extract_gd`.
static func extract(g: VoxelGrid, indices: PackedInt32Array) -> Variant:
	if count_calls:
		calls += 1
	var sums := PackedFloat64Array([g.m, g.mx, g.my, g.mz, g.mxx, g.myy, g.mzz])
	var r: Variant = ClassDB.class_call_static(&"VoxelCore", &"extract", g.cells, g.hp, g.shade, g.rot, g.paint, g.px, g.pxy, indices, sums)
	if not (r is Dictionary):
		return null
	var d := r as Dictionary
	var ps := d["sums"] as PackedFloat64Array
	var out := VoxelGrid.new(0, 0, 0)
	var mn := d["min"] as Vector3i
	var size := (d["max"] as Vector3i) - mn + Vector3i.ONE
	out.sx = size.x
	out.sy = size.y
	out.sz = size.z
	out.px = size.x + 2
	out.py = size.y + 2
	out.pz = size.z + 2
	out.pxy = out.px * out.py
	out.nb = PackedInt32Array([1, -1, out.px, -out.px, out.pxy, -out.pxy])
	out.cells = d["cells"] as PackedByteArray
	out.hp = d["hp"] as PackedFloat32Array
	out.shade = d["shade"] as PackedByteArray
	out.rot = d["rot"] as PackedByteArray
	out.paint = d["paint"] as PackedByteArray
	out.count = indices.size()
	out.m = ps[0]
	out.mx = ps[1]
	out.my = ps[2]
	out.mz = ps[3]
	out.mxx = ps[4]
	out.myy = ps[5]
	out.mzz = ps[6]
	var pp := d["parent_sums"] as PackedFloat64Array
	g.cells = d["parent_cells"] as PackedByteArray
	g.rot = d["parent_rot"] as PackedByteArray
	g.paint = d["parent_paint"] as PackedByteArray
	g.count -= indices.size()
	g.m = pp[0]
	g.mx = pp[1]
	g.my = pp[2]
	g.mz = pp[3]
	g.mxx = pp[4]
	g.myy = pp[5]
	g.mzz = pp[6]
	return {"grid": out, "min": mn, "max": d["max"] as Vector3i}


## Occupied cell range of a grid: [lox, loy, loz, hix, hiy, hiz] (inclusive), [] when empty; null when the native
## side refuses its input (caller falls back).
static func grid_bounds(g: VoxelGrid) -> Variant:
	if count_calls:
		calls += 1
	var r: Variant = ClassDB.class_call_static(&"VoxelCore", &"grid_bounds", g.cells, g.px, g.pxy, Vector3i(g.sx, g.sy, g.sz))
	if r is PackedInt32Array:
		return r as PackedInt32Array
	return null


## Bubble loop of `ShieldSystem.first_hit` (see `VoxelCore.first_hit`): Vector2(index, t), index -1 for a miss.
static func shield_first_hit(from: Vector3, to: Vector3, team: int, centres: PackedVector3Array, r2: PackedFloat32Array, teams: PackedInt32Array, inv: PackedVector3Array, semi: PackedVector3Array) -> Vector2:
	if count_calls:
		calls += 1
	var r: Variant = ClassDB.class_call_static(&"VoxelCore", &"first_hit", from, to, team, centres, r2, teams, inv, semi)
	if r is Vector2:
		return r as Vector2
	return Vector2(-1.0, 0.0)


## Point-defence refresh of `TurretSystem` (see `VoxelCore.pd_candidates`): [ids, pos, vel, time, order], [] for a miss of the
## contract (the caller then runs the GDScript twin).
static func pd_candidates(ids: PackedInt32Array, ps: PackedVector3Array, vs: PackedVector3Array, com: Vector3, owner_vel: Vector3, range_m: float, min_closing: float) -> Array:
	if count_calls:
		calls += 1
	var r: Variant = ClassDB.class_call_static(&"VoxelCore", &"pd_candidates", ids, ps, vs, com, owner_vel, range_m, min_closing)
	if r is Array:
		return r as Array
	return []


## Cell loop of sphere damage (see `VoxelCore.damage_cells`); [] for a miss of the contract (the caller then runs the
## GDScript twin, `VoxelBody._damage_cells_gd`).
static func damage_cells(g: VoxelGrid, c: Vector3, r: float, amount: float, mults: PackedFloat64Array, max_hp: PackedFloat64Array, hp_lost: float) -> PackedFloat64Array:
	if count_calls:
		calls += 1
	var out: Variant = ClassDB.class_call_static(&"VoxelCore", &"damage_cells", g.cells, g.hp, g.px, g.pxy, Vector3i(g.sx, g.sy, g.sz), c, r, amount, mults, max_hp, hp_lost)
	if out is PackedFloat64Array:
		return out as PackedFloat64Array
	return PackedFloat64Array()


## Thick beams against the voxel grids (see `VoxelCore.cast_beams`, arguments as in `BeamCast`); [] for a miss of the
## contract (the caller then runs the GDScript twin, `BeamCast.cast_gd`).
static func cast_beams(cells: Array, layout: PackedInt32Array, xforms: Array, vs: PackedFloat32Array, offs: PackedVector3Array, centres: PackedVector3Array, radii: PackedFloat32Array, ids: PackedInt64Array, from: PackedVector3Array, to: PackedVector3Array, radius: PackedFloat32Array, ex: PackedInt64Array, ex_end: PackedInt32Array) -> PackedFloat64Array:
	if count_calls:
		calls += 1
	var out: Variant = ClassDB.class_call_static(&"VoxelCore", &"cast_beams", cells, layout, xforms, vs, offs, centres, radii, ids, from, to, radius, ex, ex_end)
	if out is PackedFloat64Array:
		return out as PackedFloat64Array
	return PackedFloat64Array()


## The turrets' choice of target (see `VoxelCore.turret_candidates`, arguments as in `TurretSystem.candidates_gd`); null
## for a miss of the contract (the caller then runs the GDScript twin).
static func turret_candidates(pos: PackedVector3Array, flags: PackedByteArray, length: PackedFloat64Array, hostile: PackedInt32Array, attacked: PackedInt32Array, centre: Vector3, reach: float, from: Vector3, rng: float, family: int, defend: bool) -> Variant:
	if count_calls:
		calls += 1
	var out: Variant = ClassDB.class_call_static(&"VoxelCore", &"turret_candidates", pos, flags, length, hostile, attacked, centre, reach, from, rng, family, defend)
	if out is PackedInt32Array:
		return out
	return null


## `Theft.scan_gd` in C++: the outer cells with `plain[id]` 1 in the window, those near a protector only counted;
## {} when the native side refuses its input (caller falls back).
static func theft_scan(g: VoxelGrid, lo: Vector3i, hi: Vector3i, plain: PackedByteArray, protectors: Dictionary) -> Dictionary:
	if count_calls:
		calls += 1
	var t := Tuning.g()
	var r: Variant = ClassDB.class_call_static(&"VoxelCore", &"theft_scan", g.cells, g.px, g.pxy, Vector3i(g.sx, g.sy, g.sz), lo, hi, plain,
		protectors["anchors"], t.anchor_radius, protectors["turrets"], t.turret_cover_cells)
	if r is Dictionary:
		return r as Dictionary
	return {}


## Environment override for runs and tests: VOXELRAUM_NATIVE=0 forces the GDScript path, =1 the native
## one (if the library loads); unset follows `Tuning.native_core`.
static func _wanted() -> bool:
	var e := OS.get_environment("VOXELRAUM_NATIVE")
	if e == "0":
		_tuning.native_core = false
	elif e == "1":
		_tuning.native_core = true
	return _tuning.native_core


static func _load_or_warn() -> bool:
	var ok := _load()
	if not ok:
		push_warning("NativeCore: %s is missing, broken or not of version %d (tools/build_native.sh); meshing runs in GDScript, many times slower"
				% [LIB_PATH, API_VERSION])
	return ok


## Loads the extension if the editor/import step has not done it yet, checks its version and hands it
## the block and form tables. Any failure leaves the GDScript path in charge.
static func _load() -> bool:
	if not ClassDB.class_exists(&"VoxelCore"):
		if not FileAccess.file_exists(LIB_PATH):
			return false
		var st := GDExtensionManager.load_extension(LIB_PATH)
		if st != GDExtensionManager.LOAD_STATUS_OK and st != GDExtensionManager.LOAD_STATUS_ALREADY_LOADED:
			return false
		if not ClassDB.class_exists(&"VoxelCore"):
			return false
	var ver: Variant = ClassDB.class_call_static(&"VoxelCore", &"api_version")
	if not (ver is int) or (ver as int) != API_VERSION:
		return false
	return _configure() and _configure_form()


static func _configure() -> bool:
	var solid := PackedByteArray()
	var inv_hp := PackedFloat32Array()
	var glow := PackedVector2Array()
	var role := PackedInt32Array()
	for id in Blocks.COUNT:
		solid.append(0 if (id == 0 or Blocks.SHAPE[id] == Blocks.SHAPE_PROP) else 1)
		inv_hp.append(0.0 if id == 0 else 1.0 / Blocks.HP[id])
		glow.append(Blocks.GLOW[id])
		role.append(Blocks.ROLE[id])
	var role_alt := PackedInt32Array()
	role_alt.resize(Roles.ROLE_COUNT)
	role_alt.fill(-1)
	for k: int in Roles.ALT:
		role_alt[k] = Roles.ALT[k] as int
	var paint_lin := PackedColorArray()
	for c in Blocks.PAINT:
		paint_lin.append(c.srgb_to_linear())
	var mass := PackedFloat64Array()
	var piece_cells := PackedFloat64Array()
	var piece_cells_cube := PackedFloat64Array()
	for id in Blocks.COUNT:
		mass.append(Blocks.MASS[id])
		piece_cells.append(Pieces.tile_cells(id, false))
		piece_cells_cube.append(Pieces.tile_cells(id, true))
	var ok: Variant = ClassDB.class_call_static(&"VoxelCore", &"configure", solid, inv_hp, glow, role, role_alt, paint_lin, mass, piece_cells, piece_cells_cube)
	return ok is bool and ok as bool


## The values of `FormParams.params()` as flat arrays, in the order of FormReal and FormInt (native/src/form_mesher.h).
static func _configure_form() -> bool:
	var p := _FormParams.params()
	var widths: Dictionary = p["chamfer"]
	var detailed: Array = p["detail_ids"]
	var chamfer := PackedFloat32Array()
	var detail := PackedByteArray()
	var hp := PackedFloat64Array()
	for id in Blocks.COUNT:
		chamfer.append(widths.get(id, 0.0) as float)
		detail.append(1 if detailed.has(id) else 0)
		hp.append(Blocks.HP[id])
	var reals := PackedFloat64Array()
	for k: String in ["bevel_bright", "bevel_round", "plate_low", "plate_high", "plate_gap", "ship_relief", "house", "house_height",
			"house_slope", "calm_region", "calm_zone", "window", "pipe", "light", "stripe", "feature", "mast",
			"piece_gap_2", "piece_height_2", "piece_gap_4", "piece_height_4"]:
		reals.append(p[k] as float)
	var ints := PackedInt32Array()
	for k: String in ["zone_w", "zone_h", "calm_size", "window_every", "window_segment", "pipe_segment", "stripe_segment"]:
		ints.append(p[k] as int)
	ints.append(Roles.PLATE)
	ints.append(Roles.ARMOR)
	var ok: Variant = ClassDB.class_call_static(&"VoxelCore", &"configure_form", chamfer, detail, hp, reals, ints)
	return ok is bool and ok as bool
