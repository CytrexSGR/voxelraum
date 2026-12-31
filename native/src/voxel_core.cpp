#include "voxel_core.h"
#include "form_mesher.h"

#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <godot_cpp/variant/vector2.hpp>

#include <atomic>
#include <cmath>
#include <cstdint>
#include <algorithm>
#include <cstring>
#include <memory>
#include <utility>
#include <vector>

using namespace godot;

// The mirrored GDScript uses Variant arithmetic: Vector3 components are float32 (real_t), plain `float`
// is double. Every expression below follows the GDScript operand order and rounding points; see the
// comments at each step. Mesh.ARRAY_* indices are fixed by the engine.
static const int ARRAY_VERTEX = 0;
static const int ARRAY_NORMAL = 1;
static const int ARRAY_COLOR = 3;
static const int ARRAY_TEX_UV = 4;
static const int ARRAY_CUSTOM0 = 6;
static const int ARRAY_INDEX = 12;
static const int ARRAY_MAX = 13;

static const double COLOR_A_SCALE = 0.8;
static const int VARIATION_CELL = 4;
static const int FAR_MIN_FILL = 2; // FarLod.MIN_FILL: cubes of a coarse block's eight that fill it
static const int FAR_LAMP_EVERY = 4; // FarLod.LAMP_EVERY: coarse positions (x+y+z) that show their lamps
static const int API_VERSION = 14;

namespace {

struct Tables {
	int count = 0;
	std::vector<uint8_t> solid;
	std::vector<float> inv_hp;
	std::vector<Vector2> glow;
	std::vector<int32_t> role;
	std::vector<int32_t> role_alt;
	std::vector<Color> paint_lin;
	std::vector<double> mass;
	// Pieces.tile_cells per id, 256 entries, 0 = the block has no large pieces.
	double piece_cells[256] = {};
	double piece_cells_cube[256] = {};
};

std::shared_ptr<const Tables> g_tables;
std::shared_ptr<const voxelcore::FormTables> g_form;

struct V3 {
	float x, y, z;
};
inline V3 v_add(const V3 &a, const V3 &b) { return { a.x + b.x, a.y + b.y, a.z + b.z }; }
inline V3 v_mul(const V3 &a, float s) { return { a.x * s, a.y * s, a.z * s }; }

const int U_AXIS[6] = { 1, 2, 2, 0, 0, 1 };
const int V_AXIS[6] = { 2, 1, 0, 2, 1, 0 };
const V3 AXIS_VEC[3] = { { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 } };

inline float comp(const V3 &v, int a) { return a == 0 ? v.x : (a == 1 ? v.y : v.z); }

// GDScript _cell_hash: int64 arithmetic with wrap-around (uint64 multiplication).
inline int64_t cell_hash(int64_t cx, int64_t cy, int64_t cz) {
	int64_t h = (int64_t)((uint64_t)cx * 73856093ULL) ^ (int64_t)((uint64_t)cy * 19349663ULL) ^ (int64_t)((uint64_t)cz * 83492791ULL);
	h = (int64_t)((uint64_t)(h ^ (h >> 13)) * 1274126177ULL) & 0x7fffffffLL;
	return h ^ (h >> 16);
}

// Validates the padded snapshot layout; the highest index the meshers touch is
// (w+1) + px*(h+1) + pxy*(d+1).
bool layout_ok(int64_t px, int64_t pxy, const Vector3i &dims, int64_t sizes_min) {
	if (dims.x < 0 || dims.y < 0 || dims.z < 0) {
		return false;
	}
	if (px < (int64_t)dims.x + 2 || pxy < px * ((int64_t)dims.y + 2)) {
		return false;
	}
	int64_t need = (int64_t)(dims.x + 1) + px * (int64_t)(dims.y + 1) + pxy * (int64_t)(dims.z + 1) + 1;
	return sizes_min >= need;
}

// Tile layer per block id (kit x role) and the variant layer for big surfaces (-1 = none).
bool tile_layers(const Tables &T, const PackedInt32Array &role_layer, std::vector<int32_t> &layer_of, std::vector<int32_t> &alt_of) {
	layer_of.resize(T.count);
	alt_of.resize(T.count);
	const int64_t nrl = role_layer.size();
	const int32_t *rl = role_layer.ptr();
	for (int id = 0; id < T.count; id++) {
		const int32_t role = T.role[id];
		if (role < 0 || role >= nrl) {
			return false;
		}
		layer_of[id] = rl[role];
		const int32_t ar = (role < (int32_t)T.role_alt.size()) ? T.role_alt[role] : -1;
		if (ar >= nrl) {
			return false;
		}
		alt_of[id] = ar >= 0 ? rl[ar] : -1;
	}
	return true;
}

// FarLod._majority: the most frequent value at the indices `at`; the first of them on a tie.
inline uint8_t majority(const uint8_t *values, const int64_t *at, int n) {
	uint8_t best = 0;
	int best_n = 0;
	for (int i = 0; i < n; i++) {
		const uint8_t v = values[at[i]];
		int count = 0;
		for (int j = 0; j < n; j++) {
			count += values[at[j]] == v;
		}
		if (count > best_n) {
			best_n = count;
			best = v;
		}
	}
	return best;
}

} // namespace

void VoxelCore::_bind_methods() {
	ClassDB::bind_static_method("VoxelCore", D_METHOD("api_version"), &VoxelCore::api_version);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("configure", "solid", "inv_hp", "glow", "role", "role_alt", "paint_lin", "mass", "piece_cells", "piece_cells_cube"), &VoxelCore::configure);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("is_configured"), &VoxelCore::is_configured);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("build_snap", "cells", "hp", "shade", "paint", "rot", "px", "pxy", "dims", "base", "vs", "off", "want_faces", "role_layer"), &VoxelCore::build_snap);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("configure_form", "chamfer", "detail", "hp", "reals", "ints"), &VoxelCore::configure_form);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("build_form", "cells", "hp", "shade", "paint", "rot", "px", "pxy", "dims", "base", "vs", "off", "want_faces", "role_layer"), &VoxelCore::build_form);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("collision_faces_snap", "cells", "px", "pxy", "dims", "base", "vs", "off"), &VoxelCore::collision_faces_snap);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("boxes_snap", "cells", "px", "pxy", "dims", "base"), &VoxelCore::boxes_snap);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("take", "cells", "hp", "shade", "paint", "rot", "gpx", "gpxy", "min", "max"), &VoxelCore::take);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("find_detached", "cells", "px", "pxy", "count", "removed", "anchor"), &VoxelCore::find_detached);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("extract", "cells", "hp", "shade", "rot", "paint", "px", "pxy", "indices", "sums"), &VoxelCore::extract);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("grid_bounds", "cells", "px", "pxy", "dims"), &VoxelCore::grid_bounds);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("first_hit", "from", "to", "team", "centres", "r2", "teams", "inv", "semi"), &VoxelCore::first_hit);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("pd_candidates", "ids", "pos", "vel", "com", "owner_vel", "range", "min_closing"), &VoxelCore::pd_candidates);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("merge_cells", "cells", "hp", "shade", "paint", "dims", "lamps"), &VoxelCore::merge_cells);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("damage_cells", "cells", "hp", "px", "pxy", "dims", "c", "r", "amount", "mults", "max_hp", "hp_lost"), &VoxelCore::damage_cells);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("turret_candidates", "pos", "flags", "length", "hostile", "attacked", "centre", "reach", "from", "range", "family", "defend"), &VoxelCore::turret_candidates);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("cast_beams", "cells", "layout", "xforms", "vs", "offs", "centres", "radii", "ids", "from", "to", "radius", "ex", "ex_end"), &VoxelCore::cast_beams);
	ClassDB::bind_static_method("VoxelCore", D_METHOD("theft_scan", "cells", "px", "pxy", "dims", "lo", "hi", "plain", "anchors", "anchor_radius", "turrets", "turret_radius"), &VoxelCore::theft_scan);
}

int64_t VoxelCore::api_version() {
	return API_VERSION;
}

bool VoxelCore::configure(const PackedByteArray &p_solid, const PackedFloat32Array &p_inv_hp, const PackedVector2Array &p_glow, const PackedInt32Array &p_role, const PackedInt32Array &p_role_alt, const PackedColorArray &p_paint_lin, const PackedFloat64Array &p_mass, const PackedFloat64Array &p_piece_cells, const PackedFloat64Array &p_piece_cells_cube) {
	int64_t n = p_solid.size();
	if (n <= 0 || n > 256 || p_mass.size() != n || p_inv_hp.size() != n || p_glow.size() != n || p_role.size() != n || p_paint_lin.size() != 16 || p_piece_cells.size() != n || p_piece_cells_cube.size() != n) {
		return false;
	}
	std::shared_ptr<Tables> t = std::make_shared<Tables>();
	t->count = (int)n;
	t->solid.assign(p_solid.ptr(), p_solid.ptr() + n);
	t->inv_hp.assign(p_inv_hp.ptr(), p_inv_hp.ptr() + n);
	t->glow.assign(p_glow.ptr(), p_glow.ptr() + n);
	t->role.assign(p_role.ptr(), p_role.ptr() + n);
	if (p_role_alt.size() > 0) {
		t->role_alt.assign(p_role_alt.ptr(), p_role_alt.ptr() + p_role_alt.size());
	}
	t->paint_lin.assign(p_paint_lin.ptr(), p_paint_lin.ptr() + 16);
	t->mass.assign(p_mass.ptr(), p_mass.ptr() + n);
	std::memcpy(t->piece_cells, p_piece_cells.ptr(), (size_t)n * sizeof(double));
	std::memcpy(t->piece_cells_cube, p_piece_cells_cube.ptr(), (size_t)n * sizeof(double));
	std::atomic_store(&g_tables, std::shared_ptr<const Tables>(t));
	return true;
}

bool VoxelCore::is_configured() {
	return std::atomic_load(&g_tables) != nullptr;
}

Dictionary VoxelCore::build_snap(const PackedByteArray &p_cells, const PackedFloat32Array &p_hp, const PackedByteArray &p_shade, const PackedByteArray &p_paint, const PackedByteArray &p_rot, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims, const Vector3i &p_base, double p_vs, const Vector3 &p_off, bool p_want_faces, const PackedInt32Array &p_role_layer) {
	Dictionary result;
	std::shared_ptr<const Tables> tp = std::atomic_load(&g_tables);
	if (!tp) {
		result["error"] = "not configured";
		return result;
	}
	const Tables &T = *tp;
	int64_t smin = p_cells.size();
	if (p_hp.size() < smin) smin = p_hp.size();
	if (p_shade.size() < smin) smin = p_shade.size();
	if (p_paint.size() < smin) smin = p_paint.size();
	if (p_rot.size() < smin) smin = p_rot.size();
	if (!layout_ok(p_px, p_pxy, p_dims, smin)) {
		result["error"] = "bad snapshot layout";
		return result;
	}
	std::vector<int32_t> layer_of, alt_of;
	if (!tile_layers(T, p_role_layer, layer_of, alt_of)) {
		result["error"] = "role_layer too short";
		return result;
	}

	const int w = p_dims.x, h = p_dims.y, d = p_dims.z;
	const int px = (int)p_px, pxy = (int)p_pxy;
	const uint8_t *cells = p_cells.ptr();
	const float *hp = p_hp.ptr();
	const uint8_t *shade = p_shade.ptr();
	const uint8_t *paint = p_paint.ptr();
	const uint8_t *rot = p_rot.ptr();
	const uint8_t *solid_t = T.solid.data();
	const int nid = T.count;
	// solid lookup for any byte value; ids beyond the table count as not solid.
	uint8_t solid[256];
	for (int i = 0; i < 256; i++) {
		solid[i] = i < nid ? solid_t[i] : 0;
	}

	const int axis_stride[3] = { 1, px, pxy };
	const int nst[6] = { 1, -1, px, -px, pxy, -pxy };
	int ust[6], vst[6];
	V3 normals[6];
	V3 corner_off[24];
	const int cu[4] = { -1, 1, 1, -1 };
	const int cv[4] = { -1, -1, 1, 1 };
	for (int f = 0; f < 6; f++) {
		int ua = U_AXIS[f];
		int va = V_AXIS[f];
		ust[f] = axis_stride[ua];
		vst[f] = axis_stride[va];
		int na = f >> 1;
		// axis * (1.0 or -1.0): keeps the -0.0 components GDScript produces for odd faces.
		normals[f] = v_mul(AXIS_VEC[na], (f & 1) == 0 ? 1.0f : -1.0f);
		V3 base = { 0, 0, 0 };
		if ((f & 1) == 0) {
			base = AXIS_VEC[na];
		}
		for (int k = 0; k < 4; k++) {
			V3 o = base;
			if (cu[k] > 0) {
				o = v_add(o, AXIS_VEC[ua]);
			}
			if (cv[k] > 0) {
				o = v_add(o, AXIS_VEC[va]);
			}
			corner_off[f * 4 + k] = o;
		}
	}
	static const float BRIGHT[4] = { 0.5f, 0.68f, 0.85f, 1.0f };

	// Pass 1: exact quad count, so the output arrays are allocated once at their final size.
	int64_t nquads = 0;
	for (int z = 0; z < d; z++) {
		for (int y = 0; y < h; y++) {
			int i = 1 + px * (y + 1) + pxy * (z + 1) - 1;
			for (int x = 0; x < w; x++) {
				i++;
				if (solid[cells[i]] == 0) {
					continue;
				}
				for (int f = 0; f < 6; f++) {
					if (solid[cells[i + nst[f]]] == 0) {
						nquads++;
					}
				}
			}
		}
	}
	if (nquads == 0) {
		return result; // {}
	}
	const int64_t nv_total = nquads * 4;
	PackedVector3Array verts;
	verts.resize(nv_total);
	PackedVector3Array norms;
	norms.resize(nv_total);
	PackedColorArray cols;
	cols.resize(nv_total);
	PackedVector2Array uvs;
	uvs.resize(nv_total);
	PackedFloat32Array tex;
	tex.resize(nv_total * 3);
	PackedInt32Array idx;
	idx.resize(nquads * 6);
	PackedVector3Array faces;
	if (p_want_faces) {
		faces.resize(nquads * 6);
	}
	Vector3 *o_verts = verts.ptrw();
	Vector3 *o_norms = norms.ptrw();
	Color *o_cols = cols.ptrw();
	Vector2 *o_uvs = uvs.ptrw();
	float *o_tex = tex.ptrw();
	int32_t *o_idx = idx.ptrw();
	Vector3 *o_faces = p_want_faces ? faces.ptrw() : nullptr;

	const float vs_f = (float)p_vs; // Vector3 * float casts the double to real_t
	const V3 off = { p_off.x, p_off.y, p_off.z };
	const V3 bf = { (float)p_base.x, (float)p_base.y, (float)p_base.z };
	const int sbx = p_base.x, sby = p_base.y, sbz = p_base.z;
	const double var_scale = (double)VARIATION_CELL / 255.0;
	const Vector3i lat = voxelcore::lattice(p_off, p_vs, p_base);

	int64_t ni = 0, nf = 0, nv = 0;
	int ao[4];
	for (int z = 0; z < d; z++) {
		for (int y = 0; y < h; y++) {
			int i = 1 + px * (y + 1) + pxy * (z + 1) - 1;
			for (int x = 0; x < w; x++) {
				i++;
				const int id = cells[i];
				if (solid[id] == 0) {
					continue;
				}
				// all in double, like GDScript float
				const double shade_f = 0.82 + 0.36 * (double)shade[i] / 255.0;
				double dmg = (double)hp[i] * (double)T.inv_hp[id];
				// clampf(dmg, 0.0, 1.0) = CLAMP: NaN passes through
				dmg = dmg < 0.0 ? 0.0 : (dmg > 1.0 ? 1.0 : dmg);
				const double k_col = shade_f * (0.35 + 0.65 * dmg);
				const Vector2 uv = T.glow[id];
				const V3 pos = { (float)x, (float)y, (float)z };
				int layer = layer_of[id];
				double tu0 = 0.0, tv0 = 0.0;
				const int alt = alt_of[id];
				Color pcol(1, 1, 1);
				if (paint[i] != 0) {
					if (paint[i] >= 16) {
						pcol = T.paint_lin[15]; // out of range in GDScript (error); clamp, never read past the table
					} else {
						pcol = T.paint_lin[paint[i]];
					}
				}
				// Of a large piece one panel of the tile spans the whole side: coordinates count from its low corner.
				const int pc = T.piece_cells_cube[id] > 0.0 ? rot[i] : 0;
				double scale = 1.0;
				V3 from_low = { 0, 0, 0 };
				if (pc != 0) {
					const Vector3i po = voxelcore::piece_offset(pc);
					from_low = { (float)po.x, (float)po.y, (float)po.z };
					const voxelcore::PieceTile tile = voxelcore::piece_tile(T.piece_cells_cube[id], voxelcore::piece_size(pc), voxelcore::piece_low(x, y, z, lat, po));
					scale = tile.scale;
					tu0 = tile.u;
					tv0 = tile.v;
					if (tile.variant > 0.0f && alt >= 0) {
						layer = alt;
					}
				} else if (alt >= 0) {
					int64_t hv = cell_hash((int64_t)(x + sbx) / VARIATION_CELL, (int64_t)(y + sby) / VARIATION_CELL, (int64_t)(z + sbz) / VARIATION_CELL);
					if ((hv & 1) != 0) {
						layer = alt;
					}
					tu0 = (double)((hv >> 1) & 255) * var_scale;
					tv0 = (double)((hv >> 9) & 255) * var_scale;
				}
				const float fl = (float)layer;
				for (int f = 0; f < 6; f++) {
					const int ai = i + nst[f];
					if (solid[cells[ai]] != 0) {
						continue;
					}
					const int us = ust[f];
					const int vss = vst[f];
					for (int k = 0; k < 4; k++) {
						const int s1 = solid[cells[ai + cu[k] * us]];
						const int s2 = solid[cells[ai + cv[k] * vss]];
						const int sc = solid[cells[ai + cu[k] * us + cv[k] * vss]];
						ao[k] = (s1 + s2 == 2) ? 0 : 3 - (s1 + s2 + sc);
					}
					const V3 &nrm = normals[f];
					const int uax = U_AXIS[f];
					const int vax = V_AXIS[f];
					for (int k = 0; k < 4; k++) {
						const int64_t vi = nv + k;
						// vp = pos + bf + corner; verts = vp * vs + off (float32 ops, this order)
						const V3 vp = v_add(v_add(pos, bf), corner_off[f * 4 + k]);
						const V3 pv = v_mul(vp, vs_f);
						o_verts[vi] = Vector3(pv.x + off.x, pv.y + off.y, pv.z + off.z);
						const double br = (double)BRIGHT[ao[k]];
						o_cols[vi] = Color(pcol.r, pcol.g, pcol.b, (float)(k_col * br * COLOR_A_SCALE));
						o_norms[vi] = Vector3(nrm.x, nrm.y, nrm.z);
						o_uvs[vi] = uv;
						const V3 at = pc == 0 ? vp : v_add(from_low, corner_off[f * 4 + k]);
						o_tex[vi * 3] = (float)((double)comp(at, uax) * scale + tu0);
						o_tex[vi * 3 + 1] = (float)((double)comp(at, vax) * scale + tv0);
						o_tex[vi * 3 + 2] = fl;
					}
					int t0, t1, t2, t3, t4, t5;
					if (ao[0] + ao[2] < ao[1] + ao[3]) {
						t0 = 1; t1 = 0; t2 = 3; t3 = 1; t4 = 3; t5 = 2;
					} else {
						t0 = 0; t1 = 2; t2 = 1; t3 = 0; t4 = 3; t5 = 2;
					}
					o_idx[ni] = (int32_t)(nv + t0);
					o_idx[ni + 1] = (int32_t)(nv + t1);
					o_idx[ni + 2] = (int32_t)(nv + t2);
					o_idx[ni + 3] = (int32_t)(nv + t3);
					o_idx[ni + 4] = (int32_t)(nv + t4);
					o_idx[ni + 5] = (int32_t)(nv + t5);
					ni += 6;
					if (o_faces) {
						o_faces[nf] = o_verts[nv + t0];
						o_faces[nf + 1] = o_verts[nv + t1];
						o_faces[nf + 2] = o_verts[nv + t2];
						o_faces[nf + 3] = o_verts[nv + t3];
						o_faces[nf + 4] = o_verts[nv + t4];
						o_faces[nf + 5] = o_verts[nv + t5];
						nf += 6;
					}
					nv += 4;
				}
			}
		}
	}

	Array arrays;
	arrays.resize(ARRAY_MAX);
	arrays[ARRAY_VERTEX] = verts;
	arrays[ARRAY_NORMAL] = norms;
	arrays[ARRAY_COLOR] = cols;
	arrays[ARRAY_TEX_UV] = uvs;
	arrays[ARRAY_CUSTOM0] = tex;
	arrays[ARRAY_INDEX] = idx;
	result["arrays"] = arrays;
	result["faces"] = faces;
	return result;
}

bool VoxelCore::configure_form(const PackedFloat32Array &p_chamfer, const PackedByteArray &p_detail, const PackedFloat64Array &p_hp, const PackedFloat64Array &p_reals, const PackedInt32Array &p_ints) {
	const int64_t n = p_chamfer.size();
	if (n <= 0 || n > 256 || p_detail.size() != n || p_hp.size() != n || p_reals.size() != voxelcore::FORM_REALS || p_ints.size() != voxelcore::FORM_INTS) {
		return false;
	}
	voxelcore::FormParams fp;
	for (int i = 0; i < n; i++) {
		fp.chamfer[i] = p_chamfer[i];
		fp.detail[i] = p_detail[i];
		fp.hp[i] = p_hp[i];
	}
	for (int i = 0; i < voxelcore::FORM_REALS; i++) {
		fp.real[i] = p_reals[i];
	}
	for (int i = 0; i < voxelcore::FORM_INTS; i++) {
		fp.integer[i] = p_ints[i];
	}
	// The pattern divides by these.
	for (int i : { voxelcore::CALM_SIZE, voxelcore::WINDOW_EVERY, voxelcore::WINDOW_SEGMENT, voxelcore::PIPE_SEGMENT, voxelcore::STRIPE_SEGMENT }) {
		if (fp.integer[i] <= 0) {
			return false;
		}
	}
	if (fp.integer[voxelcore::ZONE_W] < 2 || fp.integer[voxelcore::ZONE_H] < 2) {
		return false;
	}
	std::atomic_store(&g_form, std::shared_ptr<const voxelcore::FormTables>(std::make_shared<voxelcore::FormTables>(fp)));
	return true;
}

Dictionary VoxelCore::build_form(const PackedByteArray &p_cells, const PackedFloat32Array &p_hp, const PackedByteArray &p_shade, const PackedByteArray &p_paint, const PackedByteArray &p_rot, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims, const Vector3i &p_base, double p_vs, const Vector3 &p_off, bool p_want_faces, const PackedInt32Array &p_role_layer) {
	Dictionary result;
	std::shared_ptr<const Tables> tp = std::atomic_load(&g_tables);
	std::shared_ptr<const voxelcore::FormTables> form = std::atomic_load(&g_form);
	if (!tp || !form) {
		result["error"] = "not configured";
		return result;
	}
	const Tables &T = *tp;
	int64_t smin = p_cells.size();
	if (p_hp.size() < smin) smin = p_hp.size();
	if (p_shade.size() < smin) smin = p_shade.size();
	if (p_paint.size() < smin) smin = p_paint.size();
	if (p_rot.size() < smin) smin = p_rot.size();
	if (!layout_ok(p_px, p_pxy, p_dims, smin)) {
		result["error"] = "bad snapshot layout";
		return result;
	}
	std::vector<int32_t> layer_of, alt_of;
	const int64_t plate_role = form->params.integer[voxelcore::ROLE_PLATE];
	const int64_t armor_role = form->params.integer[voxelcore::ROLE_ARMOR];
	if (plate_role < 0 || armor_role < 0 || plate_role >= p_role_layer.size() || armor_role >= p_role_layer.size() || !tile_layers(T, p_role_layer, layer_of, alt_of)) {
		result["error"] = "role_layer too short";
		return result;
	}
	uint8_t solid[256];
	for (int i = 0; i < 256; i++) {
		solid[i] = i < T.count ? T.solid[i] : 0;
	}
	voxelcore::FormInput in;
	in.cells = p_cells.ptr();
	in.hp = p_hp.ptr();
	in.shade = p_shade.ptr();
	in.paint = p_paint.ptr();
	in.rot = p_rot.ptr();
	in.piece_cells = T.piece_cells;
	in.px = (int)p_px;
	in.pxy = (int)p_pxy;
	in.dims = p_dims;
	in.base = p_base;
	in.vs = p_vs;
	in.off = p_off;
	in.solid = solid;
	in.glow = T.glow.data();
	in.role_layer_of = layer_of.data();
	in.role_alt_of = alt_of.data();
	in.plate_layer = p_role_layer[plate_role];
	in.armor_layer = p_role_layer[armor_role];
	in.paint_lin = T.paint_lin.data();
	result = voxelcore::form_mesh(*form, in);
	if (p_want_faces && !result.is_empty()) {
		// The collision faces are those of the plain cubes.
		const Dictionary plain = build_snap(p_cells, p_hp, p_shade, p_paint, p_rot, p_px, p_pxy, p_dims, p_base, p_vs, p_off, true, p_role_layer);
		result["faces"] = plain["faces"];
	}
	return result;
}

PackedVector3Array VoxelCore::collision_faces_snap(const PackedByteArray &p_cells, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims, const Vector3i &p_base, double p_vs, const Vector3 &p_off) {
	PackedVector3Array result;
	std::shared_ptr<const Tables> tp = std::atomic_load(&g_tables);
	if (!tp || !layout_ok(p_px, p_pxy, p_dims, p_cells.size())) {
		return result;
	}
	const Tables &T = *tp;
	uint8_t solid[256];
	for (int i = 0; i < 256; i++) {
		solid[i] = i < T.count ? T.solid[i] : 0;
	}
	const uint8_t *cells = p_cells.ptr();
	const int dims[3] = { p_dims.x, p_dims.y, p_dims.z };
	const int strides[3] = { 1, (int)p_px, (int)p_pxy };
	const V3 bf = { (float)p_base.x, (float)p_base.y, (float)p_base.z };
	const V3 off = { p_off.x, p_off.y, p_off.z };
	const float vs_f = (float)p_vs;
	std::vector<Vector3> out;
	std::vector<uint8_t> used;
	for (int f = 0; f < 6; f++) {
		const int na = f >> 1;
		const int ua = U_AXIS[f];
		const int va = V_AXIS[f];
		const int nst = strides[na] * ((f & 1) == 0 ? 1 : -1);
		const int du_n = dims[ua];
		const int dv_n = dims[va];
		const int us = strides[ua];
		const int vs_ = strides[va];
		const double plane_off = (f & 1) == 0 ? 1.0 : 0.0;
		const V3 uvec = AXIS_VEC[ua];
		const V3 vvec = AXIS_VEC[va];
		const V3 nvec = AXIS_VEC[na];
		used.assign((size_t)du_n * dv_n, 0);
		for (int sl = 0; sl < dims[na]; sl++) {
			std::fill(used.begin(), used.end(), 0);
			const int base_i = strides[0] + strides[1] + strides[2] + strides[na] * sl;
			bool any = false;
			for (int j = 0; j < dv_n; j++) {
				for (int i = 0; i < du_n; i++) {
					const int ci = base_i + us * i + vs_ * j;
					if (solid[cells[ci]] != 0 && solid[cells[ci + nst]] == 0) {
						used[i + du_n * j] = 1;
						any = true;
					}
				}
			}
			if (!any) {
				continue;
			}
			for (int j = 0; j < dv_n; j++) {
				int i = 0;
				while (i < du_n) {
					if (used[i + du_n * j] == 0) {
						i++;
						continue;
					}
					int w = 1;
					while (i + w < du_n && used[i + w + du_n * j] != 0) {
						w++;
					}
					int h = 1;
					while (j + h < dv_n) {
						bool ok = true;
						for (int k = 0; k < w; k++) {
							if (used[i + k + du_n * (j + h)] == 0) {
								ok = false;
								break;
							}
						}
						if (!ok) {
							break;
						}
						h++;
					}
					for (int jj = 0; jj < h; jj++) {
						for (int k = 0; k < w; k++) {
							used[i + k + du_n * (j + jj)] = 0;
						}
					}
					// a = (bf + nvec*(sl+plane) + uvec*i + vvec*j) * vs + off
					V3 a0 = v_add(bf, v_mul(nvec, (float)((double)sl + plane_off)));
					a0 = v_add(a0, v_mul(uvec, (float)(double)i));
					a0 = v_add(a0, v_mul(vvec, (float)(double)j));
					a0 = v_mul(a0, vs_f);
					const V3 a = v_add(a0, off);
					const V3 b = v_add(a, v_mul(uvec, (float)((double)w * p_vs)));
					const V3 dd = v_add(a, v_mul(vvec, (float)((double)h * p_vs)));
					const V3 c = v_add(b, v_mul(vvec, (float)((double)h * p_vs)));
					out.push_back(Vector3(a.x, a.y, a.z));
					out.push_back(Vector3(c.x, c.y, c.z));
					out.push_back(Vector3(b.x, b.y, b.z));
					out.push_back(Vector3(a.x, a.y, a.z));
					out.push_back(Vector3(dd.x, dd.y, dd.z));
					out.push_back(Vector3(c.x, c.y, c.z));
					i += w;
				}
			}
		}
	}
	if (!out.empty()) {
		result.resize((int64_t)out.size());
		std::memcpy(result.ptrw(), out.data(), out.size() * sizeof(Vector3));
	}
	return result;
}

PackedInt32Array VoxelCore::boxes_snap(const PackedByteArray &p_cells, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims, const Vector3i &p_base) {
	PackedInt32Array result;
	std::shared_ptr<const Tables> tp = std::atomic_load(&g_tables);
	if (!tp) {
		return result;
	}
	const int w = p_dims.x, h = p_dims.y, d = p_dims.z;
	if (w <= 0 || h <= 0 || d <= 0 || !layout_ok(p_px, p_pxy, p_dims, p_cells.size())) {
		return result;
	}
	const Tables &T = *tp;
	uint8_t solid[256];
	for (int i = 0; i < 256; i++) {
		solid[i] = i < T.count ? T.solid[i] : 0;
	}
	const uint8_t *cells = p_cells.ptr();
	const int px = (int)p_px, pxy = (int)p_pxy;
	std::vector<uint8_t> used((size_t)w * h * d, 0);
	std::vector<int32_t> out;
	for (int z = 0; z < d; z++) {
		for (int y = 0; y < h; y++) {
			for (int x = 0; x < w; x++) {
				const int li = x + w * (y + h * z);
				if (used[li] != 0 || solid[cells[(x + 1) + px * (y + 1) + pxy * (z + 1)]] == 0) {
					continue;
				}
				int dx = 1;
				while (x + dx < w) {
					const int lj = li + dx;
					if (used[lj] != 0 || solid[cells[(x + dx + 1) + px * (y + 1) + pxy * (z + 1)]] == 0) {
						break;
					}
					dx++;
				}
				int dy = 1;
				while (y + dy < h) {
					bool ok = true;
					for (int xx = x; xx < x + dx; xx++) {
						const int lj = xx + w * (y + dy + h * z);
						if (used[lj] != 0 || solid[cells[(xx + 1) + px * (y + dy + 1) + pxy * (z + 1)]] == 0) {
							ok = false;
							break;
						}
					}
					if (!ok) {
						break;
					}
					dy++;
				}
				int dz = 1;
				while (z + dz < d) {
					bool ok2 = true;
					for (int yy = y; yy < y + dy && ok2; yy++) {
						for (int xx = x; xx < x + dx; xx++) {
							const int lj = xx + w * (yy + h * (z + dz));
							if (used[lj] != 0 || solid[cells[(xx + 1) + px * (yy + 1) + pxy * (z + dz + 1)]] == 0) {
								ok2 = false;
								break;
							}
						}
					}
					if (!ok2) {
						break;
					}
					dz++;
				}
				for (int zz = z; zz < z + dz; zz++) {
					for (int yy = y; yy < y + dy; yy++) {
						const int base = x + w * (yy + h * zz);
						for (int xx = 0; xx < dx; xx++) {
							used[base + xx] = 1;
						}
					}
				}
				out.push_back(x + p_base.x);
				out.push_back(y + p_base.y);
				out.push_back(z + p_base.z);
				out.push_back(dx);
				out.push_back(dy);
				out.push_back(dz);
			}
		}
	}
	if (!out.empty()) {
		result.resize((int64_t)out.size());
		std::memcpy(result.ptrw(), out.data(), out.size() * sizeof(int32_t));
	}
	return result;
}


Dictionary VoxelCore::take(const PackedByteArray &p_cells, const PackedFloat32Array &p_hp, const PackedByteArray &p_shade, const PackedByteArray &p_paint, const PackedByteArray &p_rot, int64_t p_gpx, int64_t p_gpxy, const Vector3i &p_min, const Vector3i &p_max) {
	Dictionary result;
	const int64_t w = p_max.x - p_min.x > 0 ? p_max.x - p_min.x : 0;
	const int64_t h = p_max.y - p_min.y > 0 ? p_max.y - p_min.y : 0;
	const int64_t d = p_max.z - p_min.z > 0 ? p_max.z - p_min.z : 0;
	const int64_t len = w + 2;
	const int64_t total = len * (h + 2) * (d + 2);
	const int64_t asize = p_cells.size();
	if (p_hp.size() != asize || p_shade.size() != asize || p_paint.size() != asize || p_rot.size() != asize || p_gpx <= 0 || p_gpxy <= 0 || p_min.x < 0 || p_min.y < 0 || p_min.z < 0) {
		return result;
	}
	// every row start and end must lie inside the arrays
	const int64_t first = p_min.x + p_gpx * p_min.y + p_gpxy * p_min.z;
	const int64_t last = p_min.x + p_gpx * (p_min.y + h + 1) + p_gpxy * (p_min.z + d + 1) + len;
	if (first < 0 || last > asize) {
		return result;
	}
	PackedByteArray o_cells, o_shade, o_paint, o_rot;
	PackedFloat32Array o_hp;
	o_cells.resize(total);
	o_hp.resize(total);
	o_shade.resize(total);
	o_paint.resize(total);
	o_rot.resize(total);
	uint8_t *dr = o_rot.ptrw();
	const uint8_t *sr = p_rot.ptr();
	uint8_t *dc = o_cells.ptrw();
	float *dh = o_hp.ptrw();
	uint8_t *ds = o_shade.ptrw();
	uint8_t *dp = o_paint.ptrw();
	const uint8_t *sc = p_cells.ptr();
	const float *sh = p_hp.ptr();
	const uint8_t *ss = p_shade.ptr();
	const uint8_t *sp = p_paint.ptr();
	int64_t o = 0;
	for (int64_t zz = 0; zz < d + 2; zz++) {
		for (int64_t yy = 0; yy < h + 2; yy++) {
			const int64_t src = p_min.x + p_gpx * (p_min.y + yy) + p_gpxy * (p_min.z + zz);
			std::memcpy(dc + o, sc + src, (size_t)len);
			std::memcpy(dh + o, sh + src, (size_t)len * sizeof(float));
			std::memcpy(ds + o, ss + src, (size_t)len);
			std::memcpy(dp + o, sp + src, (size_t)len);
			std::memcpy(dr + o, sr + src, (size_t)len);
			o += len;
		}
	}
	result["cells"] = o_cells;
	result["hp"] = o_hp;
	result["shade"] = o_shade;
	result["paint"] = o_paint;
	result["rot"] = o_rot;
	return result;
}

namespace {
// VoxelGrid._account: mass sums of one cell in double, operand order as in GDScript.
struct Sums {
	double m, mx, my, mz, mxx, myy, mzz;
};
inline void account(Sums &s, int64_t i, double mass, double sgn, int64_t px, int64_t pxy) {
	const double w = mass * sgn;
	const double x = (double)(i % px) - 0.5;
	const double y = (double)((i / px) % (pxy / px)) - 0.5;
	const double z = (double)(i / pxy) - 0.5;
	s.m += w;
	s.mx += w * x;
	s.my += w * y;
	s.mz += w * z;
	s.mxx += w * x * x;
	s.myy += w * y * y;
	s.mzz += w * z * z;
}
inline PackedFloat64Array sums_out(const Sums &s) {
	PackedFloat64Array a;
	a.resize(7);
	double *d = a.ptrw();
	d[0] = s.m;
	d[1] = s.mx;
	d[2] = s.my;
	d[3] = s.mz;
	d[4] = s.mxx;
	d[5] = s.myy;
	d[6] = s.mzz;
	return a;
}
} // namespace

Variant VoxelCore::extract(const PackedByteArray &p_cells, const PackedFloat32Array &p_hp, const PackedByteArray &p_shade, const PackedByteArray &p_rot, const PackedByteArray &p_paint, int64_t p_px, int64_t p_pxy, const PackedInt32Array &p_indices, const PackedFloat64Array &p_sums) {
	std::shared_ptr<const Tables> tp = std::atomic_load(&g_tables);
	const int64_t asize = p_cells.size();
	const int64_t n = p_indices.size();
	if (!tp || n <= 0 || p_px < 3 || p_pxy < p_px * 3 || p_pxy % p_px != 0 || asize <= 0 || asize % p_pxy != 0 || p_hp.size() != asize || p_shade.size() != asize || p_rot.size() != asize || p_paint.size() != asize || p_sums.size() != 7) {
		return Variant();
	}
	const Tables &T = *tp;
	const int64_t py = p_pxy / p_px;
	const int32_t *idx = p_indices.ptr();
	// bounds first, in input order: inner cells only (a padded border cell never belongs to a part)
	int64_t mn[3] = { 1 << 20, 1 << 20, 1 << 20 };
	int64_t mx[3] = { -1, -1, -1 };
	for (int64_t k = 0; k < n; k++) {
		const int64_t i = idx[k];
		if (i < 0 || i >= asize) {
			return Variant();
		}
		const int64_t c[3] = { i % p_px - 1, (i / p_px) % py - 1, i / p_pxy - 1 };
		for (int a = 0; a < 3; a++) {
			mn[a] = std::min(mn[a], c[a]);
			mx[a] = std::max(mx[a], c[a]);
		}
	}
	const int64_t sx = mx[0] - mn[0] + 1, sy = mx[1] - mn[1] + 1, sz = mx[2] - mn[2] + 1;
	const int64_t npx = sx + 2, npy = sy + 2, npz = sz + 2, npxy = npx * npy;
	const int64_t total = npxy * npz;

	PackedByteArray o_cells, o_shade, o_rot, o_paint;
	PackedFloat32Array o_hp;
	o_cells.resize(total);
	o_hp.resize(total);
	o_shade.resize(total);
	o_rot.resize(total);
	o_paint.resize(total);
	std::memset(o_cells.ptrw(), 0, (size_t)total);
	std::memset(o_hp.ptrw(), 0, (size_t)total * sizeof(float));
	std::memset(o_shade.ptrw(), 128, (size_t)total);
	std::memset(o_rot.ptrw(), 0, (size_t)total);
	std::memset(o_paint.ptrw(), 0, (size_t)total);
	uint8_t *dc = o_cells.ptrw();
	float *dh = o_hp.ptrw();
	uint8_t *ds = o_shade.ptrw();
	uint8_t *dr = o_rot.ptrw();
	uint8_t *dp = o_paint.ptrw();

	// the parent arrays are copied once (copy-on-write), cleared in place and handed back
	PackedByteArray q_cells = p_cells, q_rot = p_rot, q_paint = p_paint;
	uint8_t *qc = q_cells.ptrw();
	uint8_t *qr = q_rot.ptrw();
	uint8_t *qp = q_paint.ptrw();
	const float *sh = p_hp.ptr();
	const uint8_t *ss = p_shade.ptr();
	const double *ps = p_sums.ptr();
	Sums parent = { ps[0], ps[1], ps[2], ps[3], ps[4], ps[5], ps[6] };
	Sums piece = { 0, 0, 0, 0, 0, 0, 0 };
	for (int64_t k = 0; k < n; k++) {
		const int64_t i = idx[k];
		const int64_t c[3] = { i % p_px - 1 - mn[0], (i / p_px) % py - 1 - mn[1], i / p_pxy - 1 - mn[2] };
		const int64_t j = (c[0] + 1) + npx * (c[1] + 1) + npxy * (c[2] + 1);
		const uint8_t id = qc[i];
		dc[j] = id;
		dh[j] = sh[i];
		ds[j] = ss[i];
		dr[j] = qr[i];
		dp[j] = qp[i];
		const double mass = id < T.mass.size() ? T.mass[id] : 0.0;
		account(piece, j, mass, 1.0, npx, npxy);
		account(parent, i, mass, -1.0, p_px, p_pxy);
		qc[i] = 0;
		qr[i] = 0;
		qp[i] = 0;
	}
	Dictionary result;
	result["cells"] = o_cells;
	result["hp"] = o_hp;
	result["shade"] = o_shade;
	result["rot"] = o_rot;
	result["paint"] = o_paint;
	result["min"] = Vector3i((int32_t)mn[0], (int32_t)mn[1], (int32_t)mn[2]);
	result["max"] = Vector3i((int32_t)mx[0], (int32_t)mx[1], (int32_t)mx[2]);
	result["sums"] = sums_out(piece);
	result["parent_sums"] = sums_out(parent);
	result["parent_cells"] = q_cells;
	result["parent_rot"] = q_rot;
	result["parent_paint"] = q_paint;
	return result;
}

namespace {
// Search labels, kept per thread between calls (labels below `base` count as unvisited, so stale values
// from earlier calls or other grids never matter). Mirrors VoxelGrid._label / _label_base.
struct LabelScratch {
	std::vector<int32_t> label;
	int64_t base = 1;
};
thread_local LabelScratch t_scratch;
} // namespace

Variant VoxelCore::find_detached(const PackedByteArray &p_cells, int64_t p_px, int64_t p_pxy, int64_t p_count, const PackedInt32Array &p_removed, int64_t p_anchor) {
	Array out;
	const int64_t csize = p_cells.size();
	if (p_count == 0) {
		return out;
	}
	if (p_px < 3 || p_pxy < p_px * 3 || csize <= 0 || p_pxy > csize) {
		return Variant();
	}
	const uint8_t *cells = p_cells.ptr();
	const int nb[6] = { 1, -1, (int)p_px, -(int)p_px, (int)p_pxy, -(int)p_pxy };
	const int64_t nrem = p_removed.size();
	const int32_t *removed = p_removed.ptr();
	for (int64_t k = 0; k < nrem; k++) {
		// a removed cell is an inner cell: all six neighbours lie inside the padded array
		const int64_t r = removed[k];
		if (r - p_pxy < 0 || r + p_pxy >= csize) {
			return Variant();
		}
	}
	if (p_anchor >= csize) {
		return Variant();
	}

	LabelScratch &L = t_scratch;
	if ((int64_t)L.label.size() < csize) {
		L.label.resize((size_t)csize, 0);
	}
	if (L.base > 1000000000) {
		std::fill(L.label.begin(), L.label.end(), 0);
		L.base = 1;
	}
	int32_t *label = L.label.data();
	const int64_t base = L.base;
	std::vector<int32_t> seeds;
	for (int64_t k = 0; k < nrem; k++) {
		for (int o = 0; o < 6; o++) {
			const int32_t j = removed[k] + nb[o];
			if (cells[j] != 0 && label[j] < base) {
				label[j] = (int32_t)(base + (int64_t)seeds.size());
				seeds.push_back(j);
			}
		}
	}
	const int n = (int)seeds.size();
	L.base = base + n + 1;
	if (n <= 1) {
		return out;
	}

	std::vector<int> parent(n), heads(n, 0);
	std::vector<uint8_t> state(n, 0); // 0 running, 1 ran dry (separated), 2 merged
	std::vector<std::vector<int32_t>> queues(n), members(n);
	for (int g = 0; g < n; g++) {
		parent[g] = g;
		queues[g].push_back(seeds[g]);
		members[g].push_back(seeds[g]);
	}
	int live = n;
	while (live > 1) {
		for (int g = 0; g < n; g++) {
			if (live <= 1) {
				break;
			}
			if (state[g] != 0) {
				continue;
			}
			std::vector<int32_t> &q = queues[g];
			std::vector<int32_t> &mem = members[g];
			size_t head = (size_t)heads[g];
			const int32_t lab = (int32_t)(base + g);
			int steps = 0;
			while (head < q.size() && steps < 48) {
				const int32_t i = q[head];
				head++;
				steps++;
				for (int o = 0; o < 6; o++) {
					const int32_t j = i + nb[o];
					if (cells[j] == 0) {
						continue;
					}
					const int32_t lj = label[j];
					if (lj < base) {
						label[j] = lab;
						q.push_back(j);
						mem.push_back(j);
					} else if (lj != lab) {
						int other = (int)(lj - base);
						while (parent[other] != other) {
							other = parent[other];
						}
						if (other != g) {
							parent[other] = g;
							std::vector<int32_t> &oq = queues[other];
							for (size_t k = (size_t)heads[other]; k < oq.size(); k++) {
								q.push_back(oq[k]);
							}
							std::vector<int32_t> &om = members[other];
							mem.insert(mem.end(), om.begin(), om.end());
							std::vector<int32_t>().swap(queues[other]);
							std::vector<int32_t>().swap(members[other]);
							if (state[other] == 0) {
								live--;
							}
							state[other] = 2;
						}
					}
				}
			}
			heads[g] = (int)head;
			if (head >= q.size()) {
				state[g] = 1;
				live--;
			}
		}
	}

	int anchor_group = -1;
	if (p_anchor >= 0 && cells[p_anchor] != 0 && label[p_anchor] >= base) {
		int ag = (int)(label[p_anchor] - base);
		if (ag >= n) {
			return Variant();
		}
		while (parent[ag] != ag) {
			ag = parent[ag];
		}
		if (state[ag] == 1) {
			anchor_group = ag;
		}
	}
	auto to_packed = [](const std::vector<int32_t> &v) {
		PackedInt32Array a;
		if (!v.empty()) {
			a.resize((int64_t)v.size());
			std::memcpy(a.ptrw(), v.data(), v.size() * sizeof(int32_t));
		}
		return a;
	};
	if (anchor_group < 0) {
		for (int g = 0; g < n; g++) {
			if (state[g] == 1) {
				out.push_back(to_packed(members[g]));
			}
		}
		return out;
	}

	// Rare: the part holding the anchor is the small one. Keep it, split off everything else.
	const int64_t keep = L.base;
	L.base += 1;
	for (int32_t i : members[anchor_group]) {
		label[i] = (int32_t)keep;
	}
	std::vector<int32_t> comp;
	for (int64_t start = 0; start < csize; start++) {
		if (cells[start] == 0 || label[start] >= keep) {
			continue;
		}
		const int32_t lab2 = (int32_t)L.base;
		L.base += 1;
		comp.clear();
		comp.push_back((int32_t)start);
		label[start] = lab2;
		size_t h = 0;
		while (h < comp.size()) {
			const int32_t i2 = comp[h];
			h++;
			for (int o = 0; o < 6; o++) {
				const int32_t j2 = i2 + nb[o];
				if (cells[j2] != 0 && label[j2] < keep) {
					label[j2] = lab2;
					comp.push_back(j2);
				}
			}
		}
		out.push_back(to_packed(comp));
	}
	return out;
}

Variant VoxelCore::grid_bounds(const PackedByteArray &p_cells, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims) {
	if (!layout_ok(p_px, p_pxy, p_dims, p_cells.size())) {
		return Variant();
	}
	const uint8_t *cells = p_cells.ptr();
	const int sx = p_dims.x, sy = p_dims.y, sz = p_dims.z;
	int lox = sx, loy = sy, loz = sz, hix = -1, hiy = -1, hiz = -1;
	for (int z = 0; z < sz; z++) {
		for (int y = 0; y < sy; y++) {
			const uint8_t *row = cells + 1 + p_px * (y + 1) + p_pxy * (z + 1);
			int first = -1, last = -1;
			int x0 = 0;
			// skip empty bytes eight at a time (hollow hulls are mostly empty rows)
			while (x0 + 8 <= sx) {
				uint64_t w;
				std::memcpy(&w, row + x0, 8);
				if (w != 0) {
					break;
				}
				x0 += 8;
			}
			for (int x = x0; x < sx; x++) {
				if (row[x] != 0) {
					first = x;
					break;
				}
			}
			if (first < 0) {
				continue;
			}
			for (int x = sx - 1; x >= first; x--) {
				if (row[x] != 0) {
					last = x;
					break;
				}
			}
			lox = lox < first ? lox : first;
			hix = hix > last ? hix : last;
			loy = loy < y ? loy : y;
			hiy = hiy > y ? hiy : y;
			loz = loz < z ? loz : z;
			hiz = hiz > z ? hiz : z;
		}
	}
	PackedInt32Array out;
	if (hix < 0) {
		return out;
	}
	out.push_back(lox);
	out.push_back(loy);
	out.push_back(loz);
	out.push_back(hix);
	out.push_back(hiy);
	out.push_back(hiz);
	return out;
}

Vector2 VoxelCore::first_hit(const Vector3 &p_from, const Vector3 &p_to, int64_t p_team, const PackedVector3Array &p_centres, const PackedFloat32Array &p_r2, const PackedInt32Array &p_teams, const PackedVector3Array &p_inv, const PackedVector3Array &p_semi) {
	const int64_t n = p_centres.size();
	if (n == 0 || p_r2.size() < n || p_teams.size() < n || p_semi.size() < n || p_inv.size() < n * 3) {
		return Vector2(-1.0f, 0.0f);
	}
	const Vector3 *cs = p_centres.ptr();
	const float *r2 = p_r2.ptr();
	const int32_t *teams = p_teams.ptr();
	const Vector3 *inv = p_inv.ptr();
	const Vector3 *semi = p_semi.ptr();
	const Vector3 d = p_to - p_from;
	const double dd = d.length_squared();
	const double invd = dd > 1e-12 ? 1.0 / dd : 0.0;
	double best_t = 2.0;
	int64_t best = -1;
	for (int64_t i = 0; i < n; i++) {
		if (p_team >= 0 && teams[i] == p_team) {
			continue;
		}
		const Vector3 c = cs[i];
		double u = (double)(c - p_from).dot(d) * invd;
		u = u < 0.0 ? 0.0 : (u > 1.0 ? 1.0 : u);
		if ((p_from + d * (float)u - c).length_squared() > r2[i]) {
			continue;
		}
		const Vector3 *m = inv + i * 3;
		const Vector3 ra = p_from - c;
		const Vector3 rb = p_to - c;
		Vector3 sa(m[0].dot(ra), m[1].dot(ra), m[2].dot(ra));
		Vector3 sb(m[0].dot(rb), m[1].dot(rb), m[2].dot(rb));
		const Vector3 h = semi[i];
		sa = Vector3(sa.x / h.x, sa.y / h.y, sa.z / h.z);
		sb = Vector3(sb.x / h.x, sb.y / h.y, sb.z / h.z);
		const Vector3 e = sb - sa;
		const double c0 = (double)sa.dot(sa) - 1.0;
		if (c0 <= 0.0) {
			continue;
		}
		const double qa = e.dot(e);
		if (qa < 1e-18) {
			continue;
		}
		const double qb = sa.dot(e);
		const double disc = qb * qb - qa * c0;
		if (disc < 0.0) {
			continue;
		}
		const double t = (-qb - std::sqrt(disc)) / qa;
		if (t < 0.0 || t > 1.0) {
			continue;
		}
		if (t < best_t) {
			best_t = t;
			best = i;
		}
	}
	return best < 0 ? Vector2(-1.0f, 0.0f) : Vector2((float)best, best_t);
}

// Mirrors FarLod.merge_gd: the far level of a body. 2x2x2 cells of a padded grid of `dims` cells become one block, filled
// when at least FAR_MIN_FILL of them are cubes (props do not count), with the most frequent id, the most frequent paint of
// that id's cells, the shade of its first cell and the mean of its hit points. Where x+y+z of the coarse position divides by
// FAR_LAMP_EVERY, cells whose id is in `lamps` come first: `lamps[0]` if the block has it, else the most frequent of them.
// {} for input it refuses.
Dictionary VoxelCore::merge_cells(const PackedByteArray &p_cells, const PackedFloat32Array &p_hp, const PackedByteArray &p_shade, const PackedByteArray &p_paint, const Vector3i &p_dims, const PackedByteArray &p_lamps) {
	Dictionary result;
	std::shared_ptr<const Tables> tp = std::atomic_load(&g_tables);
	const int64_t gpx = (int64_t)p_dims.x + 2;
	const int64_t gpxy = gpx * ((int64_t)p_dims.y + 2);
	const int64_t size = gpxy * ((int64_t)p_dims.z + 2);
	if (!tp || p_dims.x < 0 || p_dims.y < 0 || p_dims.z < 0 || p_cells.size() != size || p_hp.size() != size || p_shade.size() != size || p_paint.size() != size) {
		return result;
	}
	const Tables &T = *tp;
	uint8_t solid[256];
	for (int i = 0; i < 256; i++) {
		solid[i] = i < T.count ? T.solid[i] : 0;
	}
	bool lamp[256] = {};
	for (int64_t i = 0; i < p_lamps.size(); i++) {
		lamp[p_lamps[i]] = true;
	}
	const Vector3i half((p_dims.x + 1) / 2, (p_dims.y + 1) / 2, (p_dims.z + 1) / 2);
	const int64_t px = (int64_t)half.x + 2;
	const int64_t pxy = px * ((int64_t)half.y + 2);
	const int64_t total = pxy * ((int64_t)half.z + 2);
	PackedByteArray o_cells, o_shade, o_paint;
	PackedFloat32Array o_hp;
	o_cells.resize(total);
	o_hp.resize(total);
	o_shade.resize(total);
	o_paint.resize(total);
	uint8_t *dc = o_cells.ptrw();
	float *dh = o_hp.ptrw();
	uint8_t *ds = o_shade.ptrw();
	uint8_t *dp = o_paint.ptrw();
	std::memset(dc, 0, (size_t)total);
	std::memset(dh, 0, (size_t)total * sizeof(float));
	std::memset(ds, 128, (size_t)total);
	std::memset(dp, 0, (size_t)total);
	const uint8_t *cells = p_cells.ptr();
	const float *hp = p_hp.ptr();
	const uint8_t *shade = p_shade.ptr();
	const uint8_t *paint = p_paint.ptr();
	for (int64_t z = 0; z < half.z; z++) {
		for (int64_t y = 0; y < half.y; y++) {
			for (int64_t x = 0; x < half.x; x++) {
				// The border is air, so an odd size needs no bounds check.
				const int64_t first = (2 * x + 1) + gpx * (2 * y + 1) + gpxy * (2 * z + 1);
				int64_t at[8];
				int n = 0;
				for (int k = 0; k < 8; k++) {
					const int64_t i = first + (k & 1) + gpx * ((k >> 1) & 1) + gpxy * (k >> 2);
					if (solid[cells[i]] != 0) {
						at[n++] = i;
					}
				}
				if (n < FAR_MIN_FILL) {
					continue;
				}
				uint8_t id = 0;
				if ((x + y + z) % FAR_LAMP_EVERY == 0) {
					int64_t lit[8];
					int l = 0;
					bool first_lamp = false;
					for (int k = 0; k < n; k++) {
						if (lamp[cells[at[k]]]) {
							lit[l++] = at[k];
							first_lamp = first_lamp || cells[at[k]] == p_lamps[0];
						}
					}
					if (l > 0) {
						id = first_lamp ? p_lamps[0] : majority(cells, lit, l);
					}
				}
				if (id == 0) {
					id = majority(cells, at, n);
				}
				int64_t of_id[8];
				int m = 0;
				double sum = 0.0;
				for (int k = 0; k < n; k++) {
					if (cells[at[k]] == id) {
						of_id[m++] = at[k];
						sum += hp[at[k]];
					}
				}
				const int64_t o = (x + 1) + px * (y + 1) + pxy * (z + 1);
				dc[o] = id;
				dh[o] = (float)(sum / (double)m);
				ds[o] = shade[of_id[0]];
				dp[o] = majority(paint, of_id, m);
			}
		}
	}
	result["dims"] = half;
	result["cells"] = o_cells;
	result["hp"] = o_hp;
	result["shade"] = o_shade;
	result["paint"] = o_paint;
	return result;
}

// Mirrors VoxelBody._damage_cells_gd. `c` is float32 (Vector3), everything else double, in the GDScript operand order;
// the stored hp is float32, so it is widened before every use.
PackedFloat64Array VoxelCore::damage_cells(const PackedByteArray &p_cells, const PackedFloat32Array &p_hp, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims, const Vector3 &p_c, double p_r, double p_amount, const PackedFloat64Array &p_mults, const PackedFloat64Array &p_max_hp, double p_hp_lost) {
	PackedFloat64Array out;
	const int64_t size = p_cells.size();
	if (p_hp.size() != size || !layout_ok(p_px, p_pxy, p_dims, size) || p_max_hp.size() < p_mults.size()) {
		return out;
	}
	const uint8_t *cells = p_cells.ptr();
	const float *hp = p_hp.ptr();
	const double *mults = p_mults.ptr();
	const double *max_hp = p_max_hp.ptr();
	const int64_t ids = p_mults.size();
	const double cx = p_c.x;
	const double cy = p_c.y;
	const double cz = p_c.z;
	const double r = p_r;
	const int64_t xa = std::max((int64_t)std::floor(cx - r), (int64_t)0);
	const int64_t xb = std::min((int64_t)std::ceil(cx + r), (int64_t)p_dims.x - 1);
	const int64_t ya = std::max((int64_t)std::floor(cy - r), (int64_t)0);
	const int64_t yb = std::min((int64_t)std::ceil(cy + r), (int64_t)p_dims.y - 1);
	const int64_t za = std::max((int64_t)std::floor(cz - r), (int64_t)0);
	const int64_t zb = std::min((int64_t)std::ceil(cz + r), (int64_t)p_dims.z - 1);
	const double r2 = r * r;
	double lost = p_hp_lost;
	std::vector<double> touched;
	for (int64_t z = za; z <= zb; z++) {
		for (int64_t y = ya; y <= yb; y++) {
			int64_t i = (xa + 1) + p_px * (y + 1) + p_pxy * (z + 1);
			for (int64_t x = xa; x <= xb; x++, i++) {
				const int64_t id = cells[i];
				if (id == 0) {
					continue;
				}
				const double dx = (double)x + 0.5 - cx;
				const double dy = (double)y + 0.5 - cy;
				const double dz = (double)z + 0.5 - cz;
				const double d2 = dx * dx + dy * dy + dz * dz;
				if (d2 > r2) {
					continue;
				}
				if (id >= ids) {
					return out;
				}
				const double d = std::sqrt(d2);
				const double full = max_hp[id];
				const double before = hp[i];
				const double h = before - p_amount * (1.0 - 0.6 * d / r) * mults[id];
				lost += before - (h > 0.0 ? h : 0.0);
				const bool banded = h > 0.0 && std::floor(4.0 * h / full) != std::floor(4.0 * before / full);
				touched.push_back(banded ? -(double)i : (double)i);
				touched.push_back(h);
			}
		}
	}
	out.resize((int64_t)touched.size() + 1);
	double *w = out.ptrw();
	w[0] = lost;
	if (!touched.empty()) {
		std::memcpy(w + 1, touched.data(), touched.size() * sizeof(double));
	}
	return out;
}

// Mirrors TurretSystem._pd_candidates_gd (one point-defence refresh): from the hostile missiles keep those within `range`
// of `com` (MissilePool.hostile_state: float32 squared distance against the double r2), then those closing on the
// owner faster than `min_closing`. Arithmetic follows the GDScript operand order: Vector3 parts are float32, `float`
// is double, the time to impact is stored as float32. Returns [ids, pos, vel, time, order] where `order` lists the
// indices by ascending time (ties by index); an empty Array for inconsistent input (caller falls back).
Array VoxelCore::pd_candidates(const PackedInt32Array &p_ids, const PackedVector3Array &p_pos, const PackedVector3Array &p_vel, const Vector3 &p_com, const Vector3 &p_owner_vel, double p_range, double p_min_closing) {
	Array out;
	const int64_t n = p_ids.size();
	if (p_pos.size() != n || p_vel.size() != n) {
		return out;
	}
	const int32_t *ids = p_ids.ptr();
	const Vector3 *ps = p_pos.ptr();
	const Vector3 *vs = p_vel.ptr();
	const double r2 = p_range * p_range;
	std::vector<float> times;
	std::vector<int32_t> keep;
	for (int64_t j = 0; j < n; j++) {
		const Vector3 p = ps[j];
		if (double(p_com.distance_squared_to(p)) > r2) {
			continue;
		}
		const Vector3 v = vs[j];
		const Vector3 d = p - p_com;
		const double dist = double(d.length());
		const double closing = -double(d.dot(v - p_owner_vel)) / std::max(dist, 0.01);
		if (closing <= p_min_closing) {
			continue;
		}
		keep.push_back(int32_t(j));
		times.push_back(float(dist / closing));
	}
	const int64_t m = int64_t(keep.size());
	PackedInt32Array o_ids;
	PackedVector3Array o_pos;
	PackedVector3Array o_vel;
	PackedFloat32Array o_time;
	PackedInt32Array o_order;
	o_ids.resize(m);
	o_pos.resize(m);
	o_vel.resize(m);
	o_time.resize(m);
	o_order.resize(m);
	std::vector<int32_t> idx(m);
	for (int64_t i = 0; i < m; i++) {
		o_ids.set(i, ids[keep[i]]);
		o_pos.set(i, ps[keep[i]]);
		o_vel.set(i, vs[keep[i]]);
		o_time.set(i, times[i]);
		idx[i] = int32_t(i);
	}
	std::stable_sort(idx.begin(), idx.end(), [&](int32_t a, int32_t b) { return times[a] < times[b]; });
	for (int64_t i = 0; i < m; i++) {
		o_order.set(i, idx[i]);
	}
	out.push_back(o_ids);
	out.push_back(o_pos);
	out.push_back(o_vel);
	out.push_back(o_time);
	out.push_back(o_order);
	return out;
}

// Mirrors TurretSystem.candidates_gd. Distances are float32 as in Vector3 and compared and scored in double, as GDScript
// does; the sort is stable, so equal scores stay in the order of `hostile`. nil for inconsistent input.
Variant VoxelCore::turret_candidates(const PackedVector3Array &p_pos, const PackedByteArray &p_flags, const PackedFloat64Array &p_length, const PackedInt32Array &p_hostile, const PackedInt32Array &p_attacked, const Vector3 &p_centre, double p_reach, const Vector3 &p_from, double p_range, int64_t p_family, bool p_defend) {
	const int64_t n = p_pos.size();
	if (p_flags.size() != n || p_length.size() != n) {
		return Variant();
	}
	const Vector3 *pos = p_pos.ptr();
	const uint8_t *flags = p_flags.ptr();
	const double *length = p_length.ptr();
	const int32_t *hostile = p_hostile.ptr();
	const int32_t *attacked = p_attacked.ptr();
	const int32_t *attacked_end = attacked + p_attacked.size();
	const double reach2 = p_reach * p_reach;
	std::vector<std::pair<double, int32_t>> found;
	for (int64_t k = 0; k < p_hostile.size(); k++) {
		const int32_t i = hostile[k];
		if (i < 0 || i >= n) {
			return Variant();
		}
		const int f = flags[i];
		if ((f & 1) == 0 || double(p_centre.distance_squared_to(pos[i])) > reach2) {
			continue;
		}
		const double dist = double(p_from.distance_to(pos[i]));
		if (dist > p_range || (p_family == 3 && (f & 2) == 0)) {
			continue;
		}
		const bool hot = std::find(attacked, attacked_end, i) != attacked_end;
		if (p_defend && !hot) {
			continue;
		}
		double sc = dist / std::max(p_range, 1.0);
		if (hot) {
			sc -= 0.5;
		}
		if ((p_family == 0 && (f & 4) != 0) || (p_family == 1 && (f & 4) == 0)) {
			sc -= 0.3;
		} else if (p_family == 2) {
			sc -= 0.4 * std::min(std::max(length[i] / 80.0, 0.0), 1.0);
		}
		found.push_back({ sc, i });
	}
	std::stable_sort(found.begin(), found.end(), [](const std::pair<double, int32_t> &a, const std::pair<double, int32_t> &b) { return a.first < b.first; });
	PackedInt32Array out;
	out.resize((int64_t)found.size());
	int32_t *w = out.ptrw();
	for (size_t i = 0; i < found.size(); i++) {
		w[i] = found[i].second;
	}
	return out;
}

// --- beam cast (BeamCast.cast_gd) ------------------------------------------------------------

namespace {

const int BEAM_STRIDE = 9;
const int BEAM_LAYOUT = 6; // values per body, BeamCast.LAYOUT

// Smallest t in [0,1] at which a sphere of radius `r` at a + d t touches the unit cube at `lo`, 2 when it does not before
// `limit`. The sphere is clear of the cube at t = 0. The squared distance of a moving point to a box is convex and
// quadratic between the crossings of the face planes, so the pieces are solved in order.
double sphere_cube_toi(const double *a, const double *d, const double *lo, double r, double limit) {
	double bp[8];
	int n = 0;
	bp[n++] = 0.0;
	for (int i = 0; i < 3; i++) {
		if (d[i] == 0.0) {
			continue;
		}
		for (int face = 0; face < 2; face++) {
			const double t = (lo[i] + face - a[i]) / d[i];
			if (t > 0.0 && t < 1.0) {
				// Insertion keeps the list sorted.
				int at = n++;
				while (bp[at - 1] > t) {
					bp[at] = bp[at - 1];
					at--;
				}
				bp[at] = t;
			}
		}
	}
	bp[n++] = 1.0;
	for (int k = 0; k + 1 < n; k++) {
		const double t0 = bp[k];
		const double t1 = bp[k + 1];
		if (t0 >= limit) {
			break;
		}
		const double mid = (t0 + t1) * 0.5;
		double qa = 0.0, qb = 0.0, qc = -r * r;
		for (int i = 0; i < 3; i++) {
			const double p = a[i] + d[i] * mid;
			double c, e;
			if (p < lo[i]) {
				c = lo[i] - a[i];
				e = -d[i];
			} else if (p > lo[i] + 1.0) {
				c = a[i] - (lo[i] + 1.0);
				e = d[i];
			} else {
				continue;
			}
			qa += e * e;
			qb += c * e;
			qc += c * c;
		}
		if (qa == 0.0) {
			if (qc <= 0.0) {
				return t0;
			}
			continue;
		}
		const double disc = qb * qb - qa * qc;
		if (disc < 0.0) {
			continue;
		}
		const double t = (-qb - std::sqrt(disc)) / qa;
		if (t > t1) {
			continue;
		}
		if (t >= t0) {
			return t;
		}
		if (qa * t0 * t0 + 2.0 * qb * t0 + qc <= 0.0) {
			return t0;
		}
	}
	return 2.0;
}

struct BeamGrid {
	const uint8_t *cells;
	int64_t px, pxy;
	int64_t dims[3];
	const uint8_t *solid;
	int ids;

	bool full(int64_t x, int64_t y, int64_t z) const {
		const int id = cells[(x + 1) + px * (y + 1) + pxy * (z + 1)];
		return id < ids && solid[id] != 0;
	}
};

// True when `a` (cells) lies in a solid cell; that cell into `hit`.
bool beam_centre_inside(const BeamGrid &g, const double *a, int64_t *hit) {
	int64_t c[3];
	for (int i = 0; i < 3; i++) {
		c[i] = (int64_t)std::floor(a[i]);
		if (c[i] < 0 || c[i] >= g.dims[i]) {
			return false;
		}
	}
	if (!g.full(c[0], c[1], c[2])) {
		return false;
	}
	for (int i = 0; i < 3; i++) {
		hit[i] = c[i];
	}
	return true;
}

// True when the sphere at `a` (cells) reaches into a solid cell.
bool beam_starts_inside(const BeamGrid &g, const double *a, double r) {
	int64_t lo[3], hi[3];
	for (int i = 0; i < 3; i++) {
		lo[i] = std::max((int64_t)std::floor(a[i] - r), (int64_t)0);
		hi[i] = std::min((int64_t)std::floor(a[i] + r), g.dims[i] - 1);
		if (lo[i] > hi[i]) {
			return false;
		}
	}
	for (int64_t z = lo[2]; z <= hi[2]; z++) {
		for (int64_t y = lo[1]; y <= hi[1]; y++) {
			for (int64_t x = lo[0]; x <= hi[0]; x++) {
				if (!g.full(x, y, z)) {
					continue;
				}
				const double dx = a[0] - std::min(std::max(a[0], (double)x), (double)x + 1.0);
				const double dy = a[1] - std::min(std::max(a[1], (double)y), (double)y + 1.0);
				const double dz = a[2] - std::min(std::max(a[2], (double)z), (double)z + 1.0);
				if (dx * dx + dy * dy + dz * dz < r * r) {
					return true;
				}
			}
		}
	}
	return false;
}

// First solid cell the sphere touches along a + d t before `best`: lowers `best` and sets `hit`. The cells are walked in
// layers across the axis the beam mostly runs along, each layer only where the beam is while it can touch it.
void beam_walk(const BeamGrid &g, const double *a, const double *d, double r, double &best, int64_t *hit) {
	double c0 = 0.0, c1 = 1.0;
	for (int i = 0; i < 3; i++) {
		const double lo = -r;
		const double hi = (double)g.dims[i] + r;
		if (d[i] == 0.0) {
			if (a[i] < lo || a[i] > hi) {
				return;
			}
			continue;
		}
		const double ta = (lo - a[i]) / d[i];
		const double tb = (hi - a[i]) / d[i];
		c0 = std::max(c0, std::min(ta, tb));
		c1 = std::min(c1, std::max(ta, tb));
	}
	if (c0 > c1) {
		return;
	}
	int m = 0;
	if (std::abs(d[1]) > std::abs(d[m])) {
		m = 1;
	}
	if (std::abs(d[2]) > std::abs(d[m])) {
		m = 2;
	}
	const int u = (m + 1) % 3;
	const int v = (m + 2) % 3;
	const double m0 = a[m] + d[m] * c0;
	const double m1 = a[m] + d[m] * c1;
	const int64_t first = std::max((int64_t)std::ceil(std::min(m0, m1) - r) - 1, (int64_t)0);
	const int64_t last = std::min((int64_t)std::floor(std::max(m0, m1) + r), g.dims[m] - 1);
	const int64_t step = d[m] >= 0.0 ? 1 : -1;
	int64_t k = step > 0 ? first : last;
	for (int64_t n = last - first + 1; n > 0; n--, k += step) {
		const double s0 = ((double)k - r - a[m]) / d[m];
		const double s1 = ((double)k + 1.0 + r - a[m]) / d[m];
		const double ta = std::max(c0, std::min(s0, s1));
		const double tb = std::min(c1, std::max(s0, s1));
		if (ta >= best) {
			return;
		}
		if (ta > tb) {
			continue;
		}
		const double u0 = a[u] + d[u] * ta, u1 = a[u] + d[u] * tb;
		const double v0 = a[v] + d[v] * ta, v1 = a[v] + d[v] * tb;
		const int64_t ua = std::max((int64_t)std::ceil(std::min(u0, u1) - r) - 1, (int64_t)0);
		const int64_t ub = std::min((int64_t)std::floor(std::max(u0, u1) + r), g.dims[u] - 1);
		const int64_t va = std::max((int64_t)std::ceil(std::min(v0, v1) - r) - 1, (int64_t)0);
		const int64_t vb = std::min((int64_t)std::floor(std::max(v0, v1) + r), g.dims[v] - 1);
		int64_t c[3];
		c[m] = k;
		for (c[v] = va; c[v] <= vb; c[v]++) {
			for (c[u] = ua; c[u] <= ub; c[u]++) {
				if (!g.full(c[0], c[1], c[2])) {
					continue;
				}
				const double lo[3] = { (double)c[0], (double)c[1], (double)c[2] };
				const double t = sphere_cube_toi(a, d, lo, r, best);
				if (t < best) {
					best = t;
					hit[0] = c[0];
					hit[1] = c[1];
					hit[2] = c[2];
				}
			}
		}
	}
}

} // namespace

PackedFloat64Array VoxelCore::cast_beams(const Array &p_cells, const PackedInt32Array &p_layout, const Array &p_xforms, const PackedFloat32Array &p_vs, const PackedVector3Array &p_offs, const PackedVector3Array &p_centres, const PackedFloat32Array &p_radii, const PackedInt64Array &p_ids, const PackedVector3Array &p_from, const PackedVector3Array &p_to, const PackedFloat32Array &p_radius, const PackedInt64Array &p_ex, const PackedInt32Array &p_ex_end) {
	PackedFloat64Array out;
	std::shared_ptr<const Tables> tp = std::atomic_load(&g_tables);
	const int64_t bodies = p_cells.size();
	const int64_t rays = p_from.size();
	if (!tp || p_layout.size() != bodies * BEAM_LAYOUT || p_xforms.size() != bodies || p_vs.size() != bodies || p_offs.size() != bodies
			|| p_centres.size() != bodies || p_radii.size() != bodies || p_ids.size() != bodies
			|| p_to.size() != rays || p_radius.size() != rays || p_ex_end.size() != rays) {
		return out;
	}
	const int32_t *layout = p_layout.ptr();
	const float *vss = p_vs.ptr();
	const Vector3 *offs = p_offs.ptr();
	const Vector3 *centres = p_centres.ptr();
	const float *radii = p_radii.ptr();
	const int64_t *ids = p_ids.ptr();
	const int64_t *ex = p_ex.ptr();
	const int32_t *ex_end = p_ex_end.ptr();
	out.resize(rays * BEAM_STRIDE);
	double *w = out.ptrw();
	std::vector<std::pair<double, int64_t>> near;
	for (int64_t ray = 0; ray < rays; ray++) {
		double *o = w + ray * BEAM_STRIDE;
		for (int i = 0; i < BEAM_STRIDE; i++) {
			o[i] = 0.0;
		}
		o[0] = -1.0;
		const Vector3 from = p_from[ray];
		const Vector3 to = p_to[ray];
		const double f[3] = { from.x, from.y, from.z };
		const double dir[3] = { (double)to.x - f[0], (double)to.y - f[1], (double)to.z - f[2] };
		const double len2 = dir[0] * dir[0] + dir[1] * dir[1] + dir[2] * dir[2];
		if (len2 < 1e-8) {
			continue;
		}
		const double len = std::sqrt(len2);
		const double radius = std::max((double)p_radius[ray], 0.01);
		const int64_t ex0 = ray > 0 ? ex_end[ray - 1] : 0;
		const int64_t ex1 = ex_end[ray];
		if (ex0 < 0 || ex1 < ex0 || ex1 > p_ex.size()) {
			return PackedFloat64Array();
		}
		// Bodies whose bounding sphere the beam passes, nearest first.
		near.clear();
		for (int64_t b = 0; b < bodies; b++) {
			const double cx = (double)centres[b].x - f[0];
			const double cy = (double)centres[b].y - f[1];
			const double cz = (double)centres[b].z - f[2];
			const double reach = (double)radii[b] + radius;
			const double along = (cx * dir[0] + cy * dir[1] + cz * dir[2]) / len;
			const double side2 = cx * cx + cy * cy + cz * cz - along * along;
			if (side2 > reach * reach) {
				continue;
			}
			const double half = std::sqrt(reach * reach - std::max(side2, 0.0));
			if (along + half < 0.0 || along - half > len) {
				continue;
			}
			bool skip = false;
			for (int64_t e = ex0; e < ex1; e++) {
				skip = skip || ex[e] == ids[b];
			}
			if (!skip) {
				near.push_back({ (along - half) / len, b });
			}
		}
		std::sort(near.begin(), near.end());
		double best = 2.0;
		for (const std::pair<double, int64_t> &n : near) {
			if (n.first >= best) {
				break;
			}
			const int64_t b = n.second;
			const int32_t *l = layout + b * BEAM_LAYOUT;
			const PackedByteArray cells = p_cells[b];
			const Vector3i dims(l[2], l[3], l[4]);
			if (dims.x <= 0 || dims.y <= 0 || dims.z <= 0 || !layout_ok(l[0], l[1], dims, cells.size())) {
				continue;
			}
			const BeamGrid g = { cells.ptr(), l[0], l[1], { dims.x, dims.y, dims.z }, tp->solid.data(), tp->count };
			const Transform3D xf = p_xforms[b];
			const double vs = vss[b];
			const double off[3] = { offs[b].x, offs[b].y, offs[b].z };
			const double org[3] = { xf.origin.x, xf.origin.y, xf.origin.z };
			// Into the grid's cell space: the body's basis is a rotation, its inverse the transpose.
			double a[3], d[3];
			for (int i = 0; i < 3; i++) {
				const double ax = xf.basis.rows[0][i], ay = xf.basis.rows[1][i], az = xf.basis.rows[2][i];
				a[i] = ((f[0] - org[0]) * ax + (f[1] - org[1]) * ay + (f[2] - org[2]) * az - off[i]) / vs;
				d[i] = (dir[0] * ax + dir[1] * ay + dir[2] * az) / vs;
			}
			const double r = radius / vs;
			int64_t c[3] = { 0, 0, 0 };
			const double before = best;
			// A body the sphere touches where it starts is passed over, all of it, unless it is a trimesh body with the
			// beam's centre in one of its cells: hit at travel 0.
			if (l[5] != 0 && beam_centre_inside(g, a, c)) {
				best = 0.0;
			} else {
				if (beam_starts_inside(g, a, r)) {
					continue;
				}
				beam_walk(g, a, d, r, best, c);
			}
			if (best >= before) {
				continue;
			}
			double q[3], nl[3];
			double nn = 0.0;
			for (int i = 0; i < 3; i++) {
				const double p = a[i] + d[i] * best;
				q[i] = std::min(std::max(p, (double)c[i]), (double)c[i] + 1.0);
				nl[i] = p - q[i];
				nn += nl[i] * nl[i];
			}
			if (nn <= 0.0) {
				const double back = std::sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
				for (int i = 0; i < 3; i++) {
					nl[i] = -d[i] / back;
				}
				nn = 1.0;
			}
			const double s = std::sqrt(nn);
			o[0] = (double)b;
			o[1] = (double)((c[0] + 1) + (int64_t)l[0] * (c[1] + 1) + (int64_t)l[1] * (c[2] + 1));
			o[2] = best;
			for (int i = 0; i < 3; i++) {
				const double bx = xf.basis.rows[i][0], by = xf.basis.rows[i][1], bz = xf.basis.rows[i][2];
				o[3 + i] = org[i] + bx * (off[0] + q[0] * vs) + by * (off[1] + q[1] * vs) + bz * (off[2] + q[2] * vs);
				o[6 + i] = (bx * nl[0] + by * nl[1] + bz * nl[2]) / s;
			}
		}
	}
	return out;
}

Variant VoxelCore::theft_scan(const PackedByteArray &p_cells, int64_t p_px, int64_t p_pxy, const Vector3i &p_dims, const Vector3i &p_lo, const Vector3i &p_hi, const PackedByteArray &p_plain, const Array &p_anchors, int64_t p_anchor_radius, const Array &p_turrets, int64_t p_turret_radius) {
	if (!layout_ok(p_px, p_pxy, p_dims, p_cells.size()) || p_plain.size() != 256) {
		return Variant();
	}
	struct Guard {
		Vector3i at;
		int64_t r2;
	};
	std::vector<Guard> guards;
	guards.reserve(p_anchors.size() + p_turrets.size());
	for (int64_t i = 0; i < p_anchors.size(); i++) {
		guards.push_back({ p_anchors[i], p_anchor_radius * p_anchor_radius });
	}
	for (int64_t i = 0; i < p_turrets.size(); i++) {
		guards.push_back({ p_turrets[i], p_turret_radius * p_turret_radius });
	}
	const uint8_t *cells = p_cells.ptr();
	const uint8_t *plain = p_plain.ptr();
	const Vector3i a(std::max(p_lo.x, 0), std::max(p_lo.y, 0), std::max(p_lo.z, 0));
	const Vector3i b(std::min(p_hi.x, p_dims.x - 1), std::min(p_hi.y, p_dims.y - 1), std::min(p_hi.z, p_dims.z - 1));
	TypedArray<Vector3i> free_cells;
	int64_t n_protected = 0;
	for (int z = a.z; z <= b.z; z++) {
		for (int y = a.y; y <= b.y; y++) {
			const uint8_t *row = cells + 1 + p_px * (y + 1) + p_pxy * (z + 1);
			for (int x = a.x; x <= b.x; x++) {
				const uint8_t *c = row + x;
				if (!plain[*c]) {
					continue;
				}
				// exposed: an empty neighbour (the pad cells are empty)
				if (c[1] != 0 && c[-1] != 0 && c[p_px] != 0 && c[-p_px] != 0 && c[p_pxy] != 0 && c[-p_pxy] != 0) {
					continue;
				}
				bool guarded = false;
				for (const Guard &gd : guards) {
					const int64_t dx = x - gd.at.x, dy = y - gd.at.y, dz = z - gd.at.z;
					if (dx * dx + dy * dy + dz * dz <= gd.r2) {
						guarded = true;
						break;
					}
				}
				if (guarded) {
					n_protected++;
				} else {
					free_cells.push_back(Vector3i(x, y, z));
				}
			}
		}
	}
	Dictionary out;
	out["free"] = free_cells;
	out["protected"] = n_protected;
	return out;
}
