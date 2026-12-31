#pragma once
// Native hot paths of the voxel core (meshing, collision faces, collision boxes).
// Every function is a pure function of its arguments plus the immutable tables set once by
// configure() and configure_form(); no scene object, no mutable global state: safe on WorkerThreadPool tasks.
// The GDScript originals live in src/voxel/voxel_mesher.gd and src/look/form_mesher.gd; outputs must be
// bit-identical (tests/test_native_core.gd, tests/test_form_mesher.gd).

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/typed_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector3i.hpp>

namespace godot {

class VoxelCore : public RefCounted {
	GDCLASS(VoxelCore, RefCounted)

protected:
	static void _bind_methods();

public:
	// ABI/behaviour version of the native code; GDScript refuses a library with another number.
	static int64_t api_version();

	// Sets the immutable per-block tables (id 0..n-1) and per-role alt layer table. Idempotent;
	// safe to call again with equal data. Must be called before build_snap.
	//   solid: 1 = cube, 0 = air/prop; inv_hp: 1/Blocks.HP (0 for id 0); glow: Blocks.GLOW;
	//   role: Blocks.ROLE per id; role_alt: Roles.ALT per role (-1 = none);
	//   paint_lin: Blocks.PAINT in linear space (16 colours); mass: Blocks.MASS per id (double);
	//   piece_cells, piece_cells_cube: Pieces.tile_cells per id for the form and the cube mesher (0 = no large pieces).
	static bool configure(const PackedByteArray &p_solid, const PackedFloat32Array &p_inv_hp, const PackedVector2Array &p_glow, const PackedInt32Array &p_role, const PackedInt32Array &p_role_alt, const PackedColorArray &p_paint_lin, const PackedFloat64Array &p_mass, const PackedFloat64Array &p_piece_cells, const PackedFloat64Array &p_piece_cells_cube);
	static bool is_configured();

	// Same contract as VoxelMesher.build_snap. Returns {} for an empty chunk,
	// {"error": String} for invalid input (caller falls back), else {"arrays", "faces"}.
	static Dictionary build_snap(const PackedByteArray &p_cells, const PackedFloat32Array &p_hp, const PackedByteArray &p_shade, const PackedByteArray &p_paint, const PackedByteArray &p_rot, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims, const Vector3i &p_base, double p_vs, const Vector3 &p_off, bool p_want_faces, const PackedInt32Array &p_role_layer);

	// Sets the immutable parameters of the form look (src/look/form_params.gd), after configure().
	//   chamfer: width per block id (0 = sharp); detail: 1 = the block may carry detail; hp: Blocks.HP per id;
	//   reals, ints: the scalars in the order of FormReal / FormInt (form_mesher.h).
	static bool configure_form(const PackedFloat32Array &p_chamfer, const PackedByteArray &p_detail, const PackedFloat64Array &p_hp, const PackedFloat64Array &p_reals, const PackedInt32Array &p_ints);

	// Same contract as FormMesher.build. Returns {} when nothing is visible, {"error": String} for invalid input
	// (caller falls back), else {"arrays", "faces" (those of build_snap, only when wanted), "detail"}.
	static Dictionary build_form(const PackedByteArray &p_cells, const PackedFloat32Array &p_hp, const PackedByteArray &p_shade, const PackedByteArray &p_paint, const PackedByteArray &p_rot, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims, const Vector3i &p_base, double p_vs, const Vector3 &p_off, bool p_want_faces, const PackedInt32Array &p_role_layer);

	// Same contract as VoxelMesher.collision_faces_snap. Empty array on invalid input.
	static PackedVector3Array collision_faces_snap(const PackedByteArray &p_cells, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims, const Vector3i &p_base, double p_vs, const Vector3 &p_off);

	// Same contract as VoxelMesher.boxes_snap.
	static PackedInt32Array boxes_snap(const PackedByteArray &p_cells, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims, const Vector3i &p_base);

	// Same contract as MeshSnap.take: copies the inner region [x0,x1) x [y0,y1) x [z0,z1) of a padded grid
	// (grid strides g_px, g_pxy) with its one-cell border. Returns {"cells","hp","shade","paint","rot"}, or {} when
	// the region does not lie inside the arrays (caller falls back).
	static Dictionary take(const PackedByteArray &p_cells, const PackedFloat32Array &p_hp, const PackedByteArray &p_shade, const PackedByteArray &p_paint, const PackedByteArray &p_rot, int64_t p_gpx, int64_t p_gpxy, const Vector3i &p_min, const Vector3i &p_max);

	// Same contract as VoxelGrid.find_detached (identical parts, identical member order). `count` is the grid's
	// cell count, `anchor` a padded index or -1. Returns an Array of PackedInt32Array, or nil for invalid input
	// (caller falls back). Keeps its search labels in a per-thread scratch buffer.
	static Variant find_detached(const PackedByteArray &p_cells, int64_t p_px, int64_t p_pxy, int64_t p_count, const PackedInt32Array &p_removed, int64_t p_anchor);

	// Same contract as VoxelGrid.extract_gd: moves the listed cells out of the padded grid (arrays + strides px, pxy) into a
	// new tight padded grid. Same loop order as the GDScript (bounds first, then per index: copy cell/hp/shade/rot/paint,
	// piece mass sums += cell, parent sums -= cell, all in double from `sums` = [m, mx, my, mz, mxx, myy, mzz] of the
	// parent). Returns {"cells","hp","shade","rot","paint" (new grid), "min","max" (Vector3i), "sums" (piece),
	// "parent_sums", "parent_cells", "parent_rot", "parent_paint" (the parent arrays with the cells cleared)}, or nil for
	// invalid input (empty list, index out of range; caller falls back).
	static Variant extract(const PackedByteArray &p_cells, const PackedFloat32Array &p_hp, const PackedByteArray &p_shade, const PackedByteArray &p_rot, const PackedByteArray &p_paint, int64_t p_px, int64_t p_pxy, const PackedInt32Array &p_indices, const PackedFloat64Array &p_sums);

	// Same contract as ShieldSystem._grid_bounds_gd: inclusive occupied cell range of a padded grid with inner size
	// `dims`. Returns [lox, loy, loz, hix, hiy, hiz], [] when the grid is empty, nil for invalid input (caller falls back).
	static Variant grid_bounds(const PackedByteArray &p_cells, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims);

	// Same contract as the bubble loop of ShieldSystem.first_hit_gd: among the shields whose team differs from `team`
	// (team < 0: all), whose centre is within sqrt(r2) of the segment and that the segment enters from outside, the one with
	// the smallest entry parameter t. `inv` holds 3 Vector3 rows per shield (the orthonormalized inverse basis), `semi`
	// the half axes. Returns Vector2(index, t), index -1 when nothing is hit.
	static Vector2 first_hit(const Vector3 &p_from, const Vector3 &p_to, int64_t p_team, const PackedVector3Array &p_centres, const PackedFloat32Array &p_r2, const PackedInt32Array &p_teams, const PackedVector3Array &p_inv, const PackedVector3Array &p_semi);

	// Same contract as TurretSystem._pd_candidates_gd (K2): the hostile missiles within `range` of `com` that close on
	// the owner faster than `min_closing`, with their time to impact (float32) and the indices ordered by ascending
	// time. Returns [ids, pos, vel, time, order]; [] for inconsistent input (caller falls back).
	static Array pd_candidates(const PackedInt32Array &p_ids, const PackedVector3Array &p_pos, const PackedVector3Array &p_vel, const Vector3 &p_com, const Vector3 &p_owner_vel, double p_range, double p_min_closing);

	// Same contract as VoxelBody._damage_cells_gd (the cell loop of sphere damage): every solid cell of the padded grid
	// whose centre lies within `r` of `c` (both in cells, inner size `dims`) takes amount x falloff x mults[id]. Returns
	// [hp_lost after the hit, then per cell in loop order: its padded index (negated when its crack band changes), its new hp
	// (<= 0: destroyed)]; [] for invalid input (caller falls back). `max_hp` is Blocks.HP per id.
	static PackedFloat64Array damage_cells(const PackedByteArray &p_cells, const PackedFloat32Array &p_hp, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims, const Vector3 &p_c, double p_r, double p_amount, const PackedFloat64Array &p_mults, const PackedFloat64Array &p_max_hp, double p_hp_lost);

	// Same contract as TurretSystem.candidates_gd (a turret's choice of target): of the `hostile` indices into `pos`,
	// `flags` (TargetIndex bits) and `length` those the turret may engage, best score first, equal scores as listed.
	// Returns a PackedInt32Array, nil for inconsistent input (caller falls back).
	static Variant turret_candidates(const PackedVector3Array &p_pos, const PackedByteArray &p_flags, const PackedFloat64Array &p_length, const PackedInt32Array &p_hostile, const PackedInt32Array &p_attacked, const Vector3 &p_centre, double p_reach, const Vector3 &p_from, double p_range, int64_t p_family, bool p_defend);

	// Same contract as BeamCast.cast_gd (thick beams against the voxel grids). One entry per body in `cells` (its grid's
	// cell array), `layout` (px, pxy, sx, sy, sz), `xforms` (global Transform3D), `vs`, `offs` (origin_offset), `centres`
	// and `radii` (bounding sphere, world) and `ids` (rid). One entry per ray in `from`, `to`, `radius` and `ex_end`
	// (its end in `ex`, the rids it passes through). Returns STRIDE values per ray: body index (-1: miss), padded cell
	// index, t along the ray, contact point, normal. [] for inconsistent input (caller falls back).
	static PackedFloat64Array cast_beams(const Array &p_cells, const PackedInt32Array &p_layout, const Array &p_xforms, const PackedFloat32Array &p_vs, const PackedVector3Array &p_offs, const PackedVector3Array &p_centres, const PackedFloat32Array &p_radii, const PackedInt64Array &p_ids, const PackedVector3Array &p_from, const PackedVector3Array &p_to, const PackedFloat32Array &p_radius, const PackedInt64Array &p_ex, const PackedInt32Array &p_ex_end);
	// The far level (FarLod.merge_gd): 2x2x2 cells of a grid of `dims` cells to one block, padded arrays of half the size.
	static Dictionary merge_cells(const PackedByteArray &p_cells, const PackedFloat32Array &p_hp, const PackedByteArray &p_shade, const PackedByteArray &p_paint, const Vector3i &p_dims, const PackedByteArray &p_lamps);

	// Same contract as Theft.scan_gd: the cells of the window (inclusive, clipped) with plain[id] 1 and an empty
	// neighbour, in z, y, x order; those within a radius of an anchor or turret cell are only counted. Returns
	// {"free": Array[Vector3i], "protected": int}, or nil for invalid input (caller falls back).
	static Variant theft_scan(const PackedByteArray &p_cells, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims, const Vector3i &p_lo, const Vector3i &p_hi, const PackedByteArray &p_plain, const Array &p_anchors, int64_t p_anchor_radius, const Array &p_turrets, int64_t p_turret_radius);
};

} // namespace godot
