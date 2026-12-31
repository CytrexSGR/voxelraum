#include "form_mesher.h"

#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/variant.hpp>

#include <cmath>
#include <cstring>
#include <vector>

using namespace godot;

// GDScript `float` is double, Vector3 and Color components are float32. A value is rounded where the twin stores it in a
// vector, a colour or a packed float array; every (float) and (double) below marks such a point.

namespace voxelcore {

namespace {

// FormMesher.Kind
enum Kind { VENT, HATCH, BOXES, PIPE_RUN, PIPE_END, WINDOW_PANE, LAMP, MAST_POLE, NUMBER, HAZARD, KIND_COUNT };
const int INSTANCE_FLOATS = 20;

// Mesh.ArrayType
const int ARRAY_VERTEX = 0;
const int ARRAY_NORMAL = 1;
const int ARRAY_COLOR = 3;
const int ARRAY_TEX_UV = 4;
const int ARRAY_CUSTOM0 = 6;
const int ARRAY_CUSTOM1 = 7;
const int ARRAY_INDEX = 12;
const int ARRAY_MAX = 13;

// Face order: +X, -X, +Y, -Y, +Z, -Z.
const int U_AXIS[6] = { 1, 2, 2, 0, 0, 1 };
const int V_AXIS[6] = { 2, 1, 0, 2, 1, 0 };
const Vector3 NORMAL[6] = { Vector3(1, 0, 0), Vector3(-1, 0, 0), Vector3(0, 1, 0), Vector3(0, -1, 0), Vector3(0, 0, 1), Vector3(0, 0, -1) };
const Vector3 TANGENT[6] = { Vector3(0, 0, -1), Vector3(0, 0, 1), Vector3(1, 0, 0), Vector3(1, 0, 0), Vector3(1, 0, 0), Vector3(-1, 0, 0) };

struct Edges {
	int f[12], g[12];
	int of[6][6]; // edge of two faces on different axes, -1 otherwise
	Edges() {
		for (int a = 0; a < 6; a++) {
			for (int b = 0; b < 6; b++) {
				of[a][b] = -1;
			}
		}
		const int pairs[3][2] = { { 0, 1 }, { 0, 2 }, { 1, 2 } };
		int e = 0;
		for (const auto &pair : pairs) {
			for (int a = 0; a < 2; a++) {
				for (int b = 0; b < 2; b++) {
					f[e] = pair[0] * 2 + a;
					g[e] = pair[1] * 2 + b;
					of[f[e]][g[e]] = of[g[e]][f[e]] = e;
					e++;
				}
			}
		}
	}
};
const Edges EDGES;

// -v, not 0 - v: GDScript negation gives -0.0 components.
inline Vector3 neg(const Vector3 &v) {
	return Vector3(-v.x, -v.y, -v.z);
}

inline double lerpd(double a, double b, double t) {
	return a + (b - a) * t;
}

inline double clamp01(double v) {
	return v < 0.0 ? 0.0 : (v > 1.0 ? 1.0 : v);
}

// Distance of the unit-cell point `v` from face `f`, inwards.
inline double face_dist(const Vector3 &v, int f) {
	const double c = (double)v[f >> 1];
	return (f & 1) == 0 ? 1.0 - c : c;
}

inline Vector3 edge_point(int f, double df, int g, double dg, int e_axis, double t) {
	Vector3 v;
	v[f >> 1] = (float)((f & 1) == 0 ? 1.0 - df : df);
	v[g >> 1] = (float)((g & 1) == 0 ? 1.0 - dg : dg);
	v[e_axis] = (float)t;
	return v;
}

// Keeps the part of `poly` with dist(f) + dist(g) >= w (Sutherland-Hodgman).
std::vector<Vector3> clip(const std::vector<Vector3> &poly, int f, int g, double w) {
	std::vector<Vector3> out;
	const size_t n = poly.size();
	for (size_t i = 0; i < n; i++) {
		const Vector3 a = poly[i];
		const Vector3 b = poly[(i + 1) % n];
		const double da = face_dist(a, f) + face_dist(a, g) - w;
		const double db = face_dist(b, f) + face_dist(b, g) - w;
		if (da >= -0.0001) {
			out.push_back(a);
		}
		if ((da > 0.0001 && db < -0.0001) || (da < -0.0001 && db > 0.0001)) {
			out.push_back(a.lerp(b, (float)(da / (da - db))));
		}
	}
	return out;
}

} // namespace

struct ChamferTemplate {
	struct Poly {
		int first = 0;
		int count = 0;
	};
	std::vector<Vector3> points;
	Poly face[6];
	Poly bevel[12]; // count 0: no bevel on that edge

	Poly add(const std::vector<Vector3> &poly) {
		Poly p;
		p.first = (int)points.size();
		p.count = (int)poly.size();
		points.insert(points.end(), poly.begin(), poly.end());
		return p;
	}
};

namespace {

// The polygons of a unit cube with the edges of `mask` chamfered by `w`.
ChamferTemplate *make_template(int mask, double w) {
	ChamferTemplate *t = new ChamferTemplate();
	for (int f = 0; f < 6; f++) {
		const int ua = U_AXIS[f];
		const int va = V_AXIS[f];
		std::vector<Vector3> poly;
		for (int k = 0; k < 4; k++) {
			Vector3 v;
			if ((f & 1) == 0) {
				v[f >> 1] = 1.0f;
			}
			v[ua] = (k == 1 || k == 2) ? 1.0f : 0.0f;
			v[va] = k >= 2 ? 1.0f : 0.0f;
			poly.push_back(v);
		}
		for (int e = 0; e < 12; e++) {
			if ((mask & (1 << e)) != 0) {
				poly = clip(poly, EDGES.f[e], EDGES.g[e], w);
			}
		}
		t->face[f] = t->add(poly);
	}
	for (int e = 0; e < 12; e++) {
		if ((mask & (1 << e)) == 0) {
			continue;
		}
		const int f = EDGES.f[e];
		const int g = EDGES.g[e];
		const int axis = 3 - (f >> 1) - (g >> 1);
		std::vector<Vector3> poly = { edge_point(f, 0.0, g, w, axis, 0.0), edge_point(f, w, g, 0.0, axis, 0.0),
			edge_point(f, w, g, 0.0, axis, 1.0), edge_point(f, 0.0, g, w, axis, 1.0) };
		for (int o = 0; o < 12; o++) {
			if (o != e && (mask & (1 << o)) != 0) {
				poly = clip(poly, EDGES.f[o], EDGES.g[o], w);
			}
		}
		if (poly.size() >= 3) {
			t->bevel[e] = t->add(poly);
		}
	}
	return t;
}

} // namespace

FormTables::FormTables(const FormParams &p_params) :
		params(p_params) {
	std::vector<float> widths;
	for (int id = 0; id < 256; id++) {
		const float w = params.chamfer[id];
		if (!(w > 0.0f)) {
			continue;
		}
		size_t k = 0;
		while (k < widths.size() && widths[k] != w) {
			k++;
		}
		if (k == widths.size()) {
			widths.push_back(w);
		}
		width_of_id[id] = (int)k;
	}
	cache_size = widths.size() * 4096;
	cache.reset(new std::atomic<const ChamferTemplate *>[cache_size]);
	for (size_t i = 0; i < cache_size; i++) {
		cache[i].store(nullptr, std::memory_order_relaxed);
	}
}

FormTables::~FormTables() {
	for (size_t i = 0; i < cache_size; i++) {
		delete cache[i].load(std::memory_order_relaxed);
	}
}

const ChamferTemplate &FormTables::chamfer_template(int id, int mask) const {
	std::atomic<const ChamferTemplate *> &slot = cache[(size_t)width_of_id[id] * 4096 + mask];
	const ChamferTemplate *t = slot.load(std::memory_order_acquire);
	if (t == nullptr) {
		const ChamferTemplate *made = make_template(mask, (double)params.chamfer[id]);
		if (slot.compare_exchange_strong(t, made, std::memory_order_acq_rel, std::memory_order_acquire)) {
			return *made;
		}
		delete made; // another job was first, `t` now holds its template
	}
	return *t;
}

namespace {

// Output of one chunk. One per thread, kept between calls, so a job allocates nothing once the buffers have grown.
struct Out {
	std::vector<Vector3> verts, norms;
	std::vector<Color> cols;
	std::vector<Vector2> uvs;
	std::vector<float> tex, edg;
	std::vector<int32_t> idx;
	std::vector<float> inst[KIND_COUNT];

	void clear() {
		verts.clear();
		norms.clear();
		cols.clear();
		uvs.clear();
		tex.clear();
		edg.clear();
		idx.clear();
		for (auto &list : inst) {
			list.clear();
		}
	}

	int32_t size() const { return (int32_t)verts.size(); }

	void vert(const Vector3 &v, const Vector3 &n, const Color &c, const Vector2 &glow, double u, double w, float layer) {
		verts.push_back(v);
		norms.push_back(n);
		cols.push_back(c);
		uvs.push_back(glow);
		tex.insert(tex.end(), { (float)u, (float)w, layer });
	}

	// CUSTOM1: face u, face v, edge code, AO.
	void edge(double u, double w, double code, double ao) {
		edg.insert(edg.end(), { (float)u, (float)w, (float)code, (float)ao });
	}

	// Triangle of the last vertices, wound so that it faces `n` (Godot: clockwise is the front).
	void tri(int32_t a, int32_t b, int32_t c, const Vector3 &n) {
		if ((verts[b] - verts[a]).cross(verts[c] - verts[a]).dot(n) > 0.0f) {
			idx.insert(idx.end(), { a, c, b });
		} else {
			idx.insert(idx.end(), { a, b, c });
		}
	}
};

// --- the deterministic hashes of the pattern (GDScript int is int64 with wrap-around) ---

inline int64_t wrap_mul(int64_t a, int64_t b) {
	return (int64_t)((uint64_t)a * (uint64_t)b);
}

inline int64_t cell_hash(int64_t a, int64_t b, int64_t c, int64_t salt) {
	int64_t h = wrap_mul(a, 73856093) ^ wrap_mul(b, 19349663) ^ wrap_mul(c, 83492791) ^ wrap_mul(salt, 2654435761LL);
	h &= 0x7fffffffffffLL;
	h = wrap_mul(h ^ (h >> 13), 1274126177) & 0x7fffffffLL;
	h = wrap_mul(h ^ (h >> 11), 668265263) & 0x7fffffffLL;
	return h ^ (h >> 15);
}

inline double cell_rand(int64_t a, int64_t b, int64_t c, int64_t salt) {
	return (double)(cell_hash(a, b, c, salt) & 0xffffff) / 16777216.0;
}

// Floor division and posmod, b > 0.
inline int64_t floor_div(int64_t a, int64_t b) {
	const int64_t q = a / b;
	return (a % b < 0) ? q - 1 : q;
}

inline int64_t pos_mod(int64_t a, int64_t b) {
	const int64_t m = a % b;
	return m < 0 ? m + b : m;
}

inline int32_t wrap_add(int32_t a, int32_t b) {
	return (int32_t)((uint32_t)a + (uint32_t)b);
}

struct Zone {
	int64_t cu, cv, w, h, hash;
};

// Where a plate ends on the border of a block while the next block's plate goes further: the step to close.
struct Cap {
	int d, e;
	double inset, top, next_inset, next_top;
};

// What one call works on.
struct Mesher {
	const FormTables &T;
	const FormParams &P;
	const FormInput &in;
	Out &out;
	int stride[3];
	int nst[6];
	float vs_f;

	Mesher(const FormTables &p_tables, const FormInput &p_in, Out &p_out) :
			T(p_tables), P(p_tables.params), in(p_in), out(p_out) {
		stride[0] = 1;
		stride[1] = in.px;
		stride[2] = in.pxy;
		for (int f = 0; f < 6; f++) {
			nst[f] = stride[f >> 1] * ((f & 1) == 0 ? 1 : -1);
		}
		vs_f = (float)in.vs;
	}

	bool solid(int i) const { return in.solid[in.cells[i]] != 0; }

	// The piece code of cell index `i`: 0 for air, a single block and every block that does not come as a piece.
	int code_of(int i) const { return in.piece_cells[in.cells[i]] > 0.0 ? in.rot[i] : 0; }

	// Whether the neighbour of cell `i` (piece code `pc`) along axis `a`, `sg` = +1 or -1, belongs to the same piece.
	bool same_piece(int i, int pc, int a, int sg) const {
		if (pc == 0) {
			return false;
		}
		const int n = piece_size(pc);
		const int to = piece_offset(pc)[a] + sg;
		if (to < 0 || to >= n) {
			return false;
		}
		const int j = i + stride[a] * sg;
		return in.cells[j] == in.cells[i] && in.rot[j] == pc + sg * (a == 0 ? 1 : (a == 1 ? n : n * n));
	}

	bool is_chamfered(int i, int f, int g) const {
		if (!(P.chamfer[in.cells[i]] > 0.0f)) {
			return false;
		}
		const int a = nst[f];
		const int b = nst[g];
		return !solid(i + a) && !solid(i + b) && !solid(i + a + b);
	}

	static double ao_at(const float *ao, int f, const Vector3 &v) {
		const double u = (double)v[U_AXIS[f]];
		const double w = (double)v[V_AXIS[f]];
		return lerpd(lerpd(ao[0], ao[1], u), lerpd(ao[3], ao[2], u), w);
	}

	void cell(int x, int y, int z, int i, const Vector3i &lat) {
		const int id = in.cells[i];
		int exposed = 0;
		for (int f = 0; f < 6; f++) {
			if (!solid(i + nst[f])) {
				exposed |= 1 << f;
			}
		}
		if (exposed == 0) {
			return;
		}
		const double shade_f = 0.82 + 0.36 * (double)in.shade[i] / 255.0;
		const double dmg = clamp01((double)in.hp[i] / P.hp[id]);
		const double k_col = shade_f * (0.35 + 0.65 * dmg);
		const Vector2 glow = in.glow[id];
		const Vector3 pos = Vector3((float)x, (float)y, (float)z) + Vector3((float)in.base.x, (float)in.base.y, (float)in.base.z);
		int32_t layer = in.role_layer_of[id];
		double tu0 = 0.0, tv0 = 0.0;
		const int pc = code_of(i);
		// What a cell of a piece adds to every edge code: the size of the piece (bit 8192 = 2, 16384 = 4).
		int nbits = 0;
		// Texture coordinate = (grid position) * scale + (tu0, tv0); of a piece the position counts from its low corner.
		double scale = 1.0;
		Vector3 from_low;
		if (pc != 0) {
			const int n = piece_size(pc);
			const Vector3i po = piece_offset(pc);
			nbits = n == 2 ? 8192 : 16384;
			from_low = Vector3((float)po.x, (float)po.y, (float)po.z);
			const PieceTile tile = piece_tile(in.piece_cells[id], n, piece_low(x, y, z, lat, po));
			scale = tile.scale;
			tu0 = tile.u;
			tv0 = tile.v;
			if (tile.variant > 0.0f && in.role_alt_of[id] >= 0) {
				layer = in.role_alt_of[id];
			}
		} else if (in.role_alt_of[id] >= 0) {
			const int64_t hv = cell_hash(((int64_t)x + in.base.x) / 4, ((int64_t)y + in.base.y) / 4, ((int64_t)z + in.base.z) / 4, 3);
			if ((hv & 1) != 0) {
				layer = in.role_alt_of[id];
			}
			tu0 = (double)((hv >> 1) & 255) * (4.0 / 255.0);
			tv0 = (double)((hv >> 9) & 255) * (4.0 / 255.0);
		}
		Color pcol(1, 1, 1);
		if (in.paint[i] != 0) {
			pcol = in.paint_lin[in.paint[i] < 16 ? in.paint[i] : 15];
		}
		const double w = (double)P.chamfer[id];
		int mask = 0;
		if (w > 0.0) {
			for (int e = 0; e < 12; e++) {
				const int f = EDGES.f[e];
				const int g = EDGES.g[e];
				if ((exposed & (1 << f)) != 0 && (exposed & (1 << g)) != 0 && is_chamfered(i, f, g)) {
					mask |= 1 << e;
				}
			}
		}
		const ChamferTemplate *tmpl = mask != 0 ? &T.chamfer_template(id, mask) : nullptr;
		float face_ao[6][4];
		static const float BRIGHT[4] = { (float)0.5, (float)0.68, (float)0.85, (float)1.0 };
		static const int CU[4] = { -1, 1, 1, -1 };
		static const int CV[4] = { -1, -1, 1, 1 };

		for (int f = 0; f < 6; f++) {
			if ((exposed & (1 << f)) == 0) {
				continue;
			}
			const int ai = i + nst[f];
			const int ua = U_AXIS[f];
			const int va = V_AXIS[f];
			const int us = stride[ua];
			const int vss = stride[va];
			float *ao = face_ao[f];
			for (int k = 0; k < 4; k++) {
				const int s1 = in.solid[in.cells[ai + CU[k] * us]];
				const int s2 = in.solid[in.cells[ai + CV[k] * vss]];
				const int sc = in.solid[in.cells[ai + CU[k] * us + CV[k] * vss]];
				ao[k] = BRIGHT[(s1 + s2 == 2) ? 0 : 3 - (s1 + s2 + sc)];
			}
			const Vector3 &n = NORMAL[f];
			Vector3 quad[4];
			const Vector3 *poly = quad;
			int count = 4;
			if (tmpl != nullptr) {
				poly = tmpl->points.data() + tmpl->face[f].first;
				count = tmpl->face[f].count;
			} else {
				for (int k = 0; k < 4; k++) {
					Vector3 q;
					if ((f & 1) == 0) {
						q[f >> 1] = 1.0f;
					}
					q[ua] = CU[k] > 0 ? 1.0f : 0.0f;
					q[va] = CV[k] > 0 ? 1.0f : 0.0f;
					quad[k] = q;
				}
			}
			if (count < 3) {
				continue;
			}
			int code = nbits;
			const int steps[4] = { -us, us, -vss, vss };
			const int sides[4] = { ua * 2 + 1, ua * 2, va * 2 + 1, va * 2 };
			for (int e = 0; e < 4; e++) {
				const int st = steps[e];
				int t = 0;
				if (solid(ai + st)) {
					t = 3;
				} else if (!solid(i + st)) {
					t = (mask & (1 << EDGES.of[f][sides[e]])) != 0 ? 4 : 2;
				} else if (same_piece(i, pc, e < 2 ? ua : va, (e & 1) == 0 ? -1 : 1)) {
					t = 5;
				} else if (in.cells[i + st] != id || in.paint[i + st] != in.paint[i] || pc != 0 || code_of(i + st) != 0) {
					t = 1;
				}
				code |= t << (e * 3);
			}
			const int32_t base = out.size();
			const double coded = (double)code + (mask != 0 ? w : 0.0);
			for (int k = 0; k < count; k++) {
				const Vector3 q = poly[k];
				const Vector3 vp = pos + q;
				const double br = mask != 0 ? ao_at(ao, f, q) : (double)ao[k];
				out.edge(q[ua], q[va], coded, br);
				const Vector3 at = pc == 0 ? vp : from_low + q;
				out.vert(vp * vs_f + in.off, n, Color(pcol.r, pcol.g, pcol.b, (float)(k_col * br * 0.8)), glow, (double)at[ua] * scale + tu0, (double)at[va] * scale + tv0, (float)layer);
			}
			if (mask == 0 && (double)ao[0] + (double)ao[2] < (double)ao[1] + (double)ao[3]) {
				out.tri(base + 1, base, base + 3, n);
				out.tri(base + 1, base + 3, base + 2, n);
			} else {
				for (int k = 1; k < count - 1; k++) {
					out.tri(base, base + k, base + k + 1, n);
				}
			}
		}

		if (mask != 0) {
			bevels(*tmpl, i, pc, nbits, pos, w, face_ao, pcol, k_col, glow, from_low, scale, tu0, tv0, layer);
			notches(i, exposed, mask, pc, nbits, pos, w, pcol, k_col, from_low, scale, tu0, tv0, layer);
		}

		if (P.detail[id] != 0) {
			const Vector3i l(wrap_add(x, lat.x), wrap_add(y, lat.y), wrap_add(z, lat.z));
			for (int f = 0; f < 6; f++) {
				if ((exposed & (1 << f)) == 0 || in.cells[i + nst[f]] != 0) {
					continue;
				}
				if (pc == 0) {
					detail_face(i, f, pos, l, mask, w, face_ao[f], layer, pcol, k_col);
				} else {
					piece_plate(i, f, pos, w, face_ao[f], layer, pcol, k_col, nbits, from_low - pos, scale, tu0, tv0, glow);
				}
			}
		}
	}

	void bevels(const ChamferTemplate &tmpl, int i, int pc, int nbits, const Vector3 &pos, double w, const float face_ao[6][4], const Color &pcol,
			double k_col, const Vector2 &glow, const Vector3 &from_low, double scale, double tu0, double tv0, int32_t layer) {
		const double bevel_bright = P.real[BEVEL_BRIGHT];
		const float bevel_round = (float)P.real[BEVEL_ROUND];
		for (int e = 0; e < 12; e++) {
			const ChamferTemplate::Poly &poly = tmpl.bevel[e];
			if (poly.count == 0) {
				continue;
			}
			const int f = EDGES.f[e];
			const int g = EDGES.g[e];
			const Vector3 mid = (NORMAL[f] + NORMAL[g]).normalized();
			const int ua = U_AXIS[f];
			const int va = V_AXIS[f];
			// A chamfer runs along one edge: its two ends say what comes next, like the sides of a face.
			int code = 4096 + nbits;
			const int along = 3 - (f >> 1) - (g >> 1);
			for (int end = 0; end < 2; end++) {
				const int sg = end == 0 ? -1 : 1;
				const int j = i + stride[along] * sg;
				if (same_piece(i, pc, along, sg)) {
					code |= 5 << (end * 3);
				} else if (solid(j) && (pc != 0 || code_of(j) != 0)) {
					code |= 1 << (end * 3);
				}
			}
			const int32_t base = out.size();
			for (int k = 0; k < poly.count; k++) {
				const Vector3 q = tmpl.points[poly.first + k];
				const Vector3 vp = pos + q;
				const double t = clamp01(face_dist(q, f) / w);
				const Vector3 n = mid.lerp(NORMAL[f] * (float)(1.0 - t) + NORMAL[g] * (float)t, bevel_round).normalized();
				const double br = lerpd(ao_at(face_ao[f], f, q), ao_at(face_ao[g], g, q), t) * bevel_bright;
				// u runs along the edge (seam between blocks), v stays mid face.
				out.edge(q[along], 0.5, (double)code, br / bevel_bright);
				const Vector3 at = pc == 0 ? vp : from_low + q;
				out.vert(vp * vs_f + in.off, n, Color(pcol.r, pcol.g, pcol.b, (float)(k_col * br * 0.8)), glow, (double)at[ua] * scale + tu0, (double)at[va] * scale + tv0, (float)layer);
			}
			for (int k = 1; k < poly.count - 1; k++) {
				out.tri(base, base + k, base + k + 1, mid);
			}
		}
	}

	// Where the notch of a chamfer ends in a cell that does not continue it, close it.
	void notches(int i, int exposed, int mask, int pc, int nbits, const Vector3 &pos, double w, const Color &pcol, double k_col,
			const Vector3 &from_low, double scale, double tu0, double tv0, int32_t layer) {
		for (int f = 0; f < 6; f++) {
			if ((exposed & (1 << f)) != 0) {
				continue;
			}
			const int ni = i + nst[f];
			const int a = f >> 1;
			for (int gs = 0; gs < 2; gs++) {
				for (int hs = 0; hs < 2; hs++) {
					const int g = ((a + 1) % 3) * 2 + gs;
					const int h = ((a + 2) % 3) * 2 + hs;
					if ((mask & (1 << EDGES.of[g][h])) == 0) {
						continue;
					}
					const double wn = is_chamfered(ni, g, h) ? (double)P.chamfer[in.cells[ni]] : 0.0;
					if (w <= wn + 0.001) {
						continue;
					}
					const double t = (f & 1) == 0 ? 1.0 : 0.0;
					const int32_t base = out.size();
					const Vector3 n = neg(NORMAL[f]);
					const Vector3 quad[4] = { edge_point(g, wn, h, 0.0, a, t), edge_point(g, w, h, 0.0, a, t),
						edge_point(g, 0.0, h, w, a, t), edge_point(g, 0.0, h, wn, a, t) };
					for (const Vector3 &q : quad) {
						const Vector3 vp = pos + q;
						out.edge(0.5, 0.5, (double)nbits, 0.55);
						const Vector3 at = pc == 0 ? vp : from_low + q;
						out.vert(vp * vs_f + in.off, n, Color(pcol.r, pcol.g, pcol.b, (float)(k_col * 0.55)), Vector2(), (double)at[U_AXIS[f]] * scale + tu0, (double)at[V_AXIS[f]] * scale + tv0, (float)layer);
					}
					out.tri(base, base + 1, base + 2, n);
					out.tri(base, base + 2, base + 3, n);
				}
			}
		}
	}

	// --- detail ---

	// A single block whose face `f` can carry detail: hull type with nothing at all in front of it. A piece has its own
	// plate, so the detail of the blocks around it stops at its border.
	bool open(int i, int f) const {
		return P.detail[in.cells[i]] != 0 && in.cells[i + nst[f]] == 0 && code_of(i) == 0;
	}

	// An open cell whose face `f` ends in a ledge towards `side` (index offset).
	bool ledge(int i, int f, int side) const {
		return open(i, f) && !solid(i + side) && !solid(i + side + nst[f]);
	}

	bool is_window(int f, const Vector3i &l, int64_t u, int64_t v) const {
		if ((f >> 1) == 1) {
			return false;
		}
		const int64_t every = P.integer[WINDOW_EVERY];
		if (pos_mod(v, every) != 1) {
			return false;
		}
		const int64_t seg = P.integer[WINDOW_SEGMENT];
		const int64_t plane = l[f >> 1];
		const int64_t uo = u + cell_hash(f, plane, floor_div(v, every), 11) % seg;
		const int64_t m = pos_mod(uo, seg);
		if (m == 0 || m == seg - 1) {
			return false;
		}
		return cell_rand(floor_div(uo, seg), floor_div(v, every), plane * 7 + f, 12) < P.real[WINDOW];
	}

	// The zone of a face plane that (u, v) lies in; false when calm or outside the zone's rectangle.
	bool zone(int f, const Vector3i &l, int64_t u, int64_t v, Zone &z) const {
		const int64_t zw = P.integer[ZONE_W];
		const int64_t zh = P.integer[ZONE_H];
		const int64_t plane = l[f >> 1];
		const int64_t by = floor_div(v, zh);
		const int64_t uo = u + cell_hash(f, plane, by, 31) % zw;
		const int64_t bx = floor_div(uo, zw);
		const int64_t salt = plane * 7 + f;
		const int64_t size = P.integer[CALM_SIZE];
		if (cell_rand(floor_div(l.x, size), floor_div(l.y, size), floor_div(l.z, size), 32) < P.real[CALM_REGION]) {
			return false;
		}
		if (cell_rand(bx, by, salt, 33) < P.real[CALM_ZONE]) {
			return false;
		}
		const int64_t h = cell_hash(bx, by, salt, 34);
		const int64_t rw = 2 + h % (zw - 1);
		const int64_t rh = 2 + (h >> 4) % (zh - 1);
		const int64_t ru = (h >> 8) % (zw - rw + 1);
		const int64_t rv = (h >> 12) % (zh - rh + 1);
		const int64_t cu = pos_mod(uo, zw) - ru;
		const int64_t cv = pos_mod(v, zh) - rv;
		if (cu < 0 || cv < 0 || cu >= rw || cv >= rh) {
			return false;
		}
		z = { cu, cv, rw, rh, cell_hash(bx, by, salt, 35) };
		return true;
	}

	void inst(int kind, const Vector3 &at, const Vector3 &x, const Vector3 &n, const Vector3 &scale, const Color &col, const Color &custom) {
		const Vector3 z = x.cross(n);
		const Vector3 bx = x * (float)((double)scale.x * in.vs);
		const Vector3 by = n * (float)((double)scale.y * in.vs);
		const Vector3 bz = z * (float)((double)scale.z * in.vs);
		const Vector3 o = at * vs_f + in.off;
		out.inst[kind].insert(out.inst[kind].end(), { bx.x, by.x, bz.x, o.x, bx.y, by.y, bz.y, o.y, bx.z, by.z, bz.z, o.z,
				col.r, col.g, col.b, col.a, custom.r, custom.g, custom.b, custom.a });
	}

	void detail_face(int i, int f, const Vector3 &pos, const Vector3i &l, int mask, double w, const float *ao, int32_t layer, const Color &pcol, double k_col) {
		const int a = f >> 1;
		const Vector3 n = NORMAL[f];
		const bool side = a != 1;
		const int u_axis = a == 0 ? 2 : 0;
		const int v_axis = side ? 1 : 2;
		const int64_t u = l[u_axis];
		const int64_t v = l[v_axis];
		const Vector3 tangent = TANGENT[f];
		const Vector3 centre = pos + Vector3(0.5f, 0.5f, 0.5f) + n * 0.5f;
		const Color tint((float)((double)pcol.r * k_col), (float)((double)pcol.g * k_col), (float)((double)pcol.b * k_col), 1.0f);
		const double rnd = cell_rand(l.x, l.y, l.z, 40 + f);
		const Color custom((float)layer, (float)u, (float)v, (float)rnd);
		const Vector3 one(1, 1, 1);
		Vector3 udir;
		udir[u_axis] = 1.0f;
		Vector3 vdir;
		vdir[v_axis] = 1.0f;
		// In-plane neighbours: +u, -u, +v, -v.
		const int step[4] = { stride[u_axis], -stride[u_axis], stride[v_axis], -stride[v_axis] };
		const Vector3 dirs[4] = { udir, neg(udir), vdir, neg(vdir) };
		bool convex[4] = {};
		bool concave[4] = {};
		const int fo = nst[f];
		for (int d = 0; d < 4; d++) {
			if (solid(i + step[d] + fo)) {
				concave[d] = true;
			} else if (!solid(i + step[d])) {
				convex[d] = true;
			}
		}
		bool interior = true;
		for (int d = 0; d < 4; d++) {
			interior = interior && open(i + step[d], f);
		}

		// Running lights on free corners, seen from above and below.
		if (a == 1 && mask != 0) {
			for (int du = 0; du < 2; du++) {
				for (int dv = 0; dv < 2; dv++) {
					if (!convex[du] || !convex[2 + dv]) {
						continue;
					}
					if (cell_rand((int64_t)l.x * 2 + du, (int64_t)l.y * 2 + f, (int64_t)l.z * 2 + dv, 41) >= P.real[LIGHT]) {
						continue;
					}
					const int64_t pick = cell_hash(l.x, l.z, du + dv * 2, 42) % 5;
					const Color lc = pick <= 1 ? Color((float)0.15, 1.0f, (float)0.35) : (pick == 2 ? Color((float)0.8, (float)0.9, 1.0f) : Color(1.0f, (float)0.12, (float)0.08));
					const float reach = (float)(0.5 - w - 0.09);
					const Vector3 at = centre + dirs[du] * reach + dirs[2 + dv] * reach;
					inst(LAMP, at, tangent, n, one, lc, Color(0, 0, 0, (float)cell_rand(l.x, l.y, l.z, 43 + du * 2 + dv)));
				}
			}
		}

		// Hazard stripe along a ledge.
		if (a == 1) {
			for (int d = 0; d < 4; d++) {
				if (!convex[d]) {
					continue;
				}
				const int run_step = d < 2 ? stride[v_axis] : stride[u_axis];
				if (!(ledge(i + run_step, f, step[d]) || ledge(i - run_step, f, step[d]))) {
					continue;
				}
				const int64_t along = d < 2 ? l[v_axis] : l[u_axis];
				const int64_t across = d < 2 ? l[u_axis] : l[v_axis];
				if (cell_rand(floor_div(along, P.integer[STRIPE_SEGMENT]), across * 5 + d, (int64_t)l.y * 3 + f, 44) >= P.real[STRIPE]) {
					continue;
				}
				const Vector3 at = centre + dirs[d] * (float)(0.5 - w - 0.11) + n * (float)0.006;
				inst(HAZARD, at, d < 2 ? vdir : udir, n, one, Color(1, 1, 1), Color(0, 0, 0, (float)rnd));
				return;
			}
		}

		if (side && !convex[0] && !convex[1] && (int)concave[0] + (int)concave[1] < 2 && is_window(f, l, u, v)) {
			inst(WINDOW_PANE, centre, tangent, n, one, tint, custom);
			return;
		}

		// Pipes where a floor or ledge meets a wall.
		for (int d = 0; d < 4; d++) {
			if (!concave[d]) {
				continue;
			}
			const int along_axis = d < 2 ? v_axis : u_axis;
			const int64_t across = d < 2 ? l[u_axis] : l[v_axis];
			const int64_t seg = P.integer[PIPE_SEGMENT];
			const int64_t shifted = l[along_axis] + cell_hash(across, l[a], f * 4 + d, 51) % seg;
			const int64_t run = floor_div(shifted, seg);
			if (cell_rand(run, across * 5 + d, (int64_t)l[a] * 7 + f, 52) >= P.real[PIPE]) {
				continue;
			}
			bool same[2] = {};
			for (int end = 0; end < 2; end++) {
				const int sg = end == 0 ? 1 : -1;
				const int j = i + stride[along_axis] * sg;
				same[end] = open(j, f) && solid(j + step[d] + fo) && floor_div(shifted + sg, seg) == run;
			}
			if (!same[0] && !same[1]) {
				continue;
			}
			Vector3 dir;
			dir[along_axis] = 1.0f;
			const Vector3 at = centre + dirs[d] * (float)0.31;
			// Turned so the thick pipe of the pair runs next to the wall (a turn, not a mirror: culling stays right).
			inst(PIPE_RUN, at, dir.cross(n).dot(dirs[d]) > 0.0f ? dir : neg(dir), n, one, tint, custom);
			for (int end = 0; end < 2; end++) {
				if (!same[end]) {
					inst(PIPE_END, at, end == 0 ? dir : neg(dir), n, one, tint, custom);
				}
			}
			return;
		}

		// Raised panel plates and what sits on them.
		Zone z;
		if (!zone(f, l, u, v, z)) {
			if (f == 2 && interior && cell_rand(l.x, l.y, l.z, 61) < P.real[MAST]) {
				const double tall = 0.6 + 0.6 * rnd;
				inst(MAST_POLE, centre, tangent, n, Vector3(1, (float)tall, 1), tint, custom);
				inst(LAMP, centre + n * (float)(1.3 * tall), tangent, n, Vector3((float)0.6, (float)0.6, (float)0.6), Color(1.0f, (float)0.12, (float)0.08), Color(0, 0, 0, (float)(0.56 + 0.4 * rnd)));
			}
			return;
		}
		const int64_t h = z.hash;
		double height = (h & 3) == 0 ? P.real[PLATE_HIGH] : P.real[PLATE_LOW];
		// Some big rectangles on top faces become a low deckhouse: the only plate that changes a flat silhouette.
		const bool house = f == 2 && z.w >= 3 && z.h >= 3 && (double)((h >> 18) & 255) / 255.0 < P.real[HOUSE];
		if (house) {
			height = P.real[HOUSE_HEIGHT];
		}
		// Small voxels (ships) need relief that still reads from the chase camera.
		if (in.vs < 0.75) {
			height *= P.real[SHIP_RELIEF];
		}
		// A plate continues into a neighbour that is open, in the same rectangle and not taken by a window.
		bool cont[4] = {};
		static const int DU[4] = { 1, -1, 0, 0 };
		static const int DV[4] = { 0, 0, 1, -1 };
		auto neighbour = [&](int d) {
			Vector3i nl = l;
			nl[u_axis] = wrap_add(nl[u_axis], DU[d]);
			nl[v_axis] = wrap_add(nl[v_axis], DV[d]);
			return nl;
		};
		for (int d = 0; d < 4; d++) {
			const int64_t nu = z.cu + DU[d];
			const int64_t nv = z.cv + DV[d];
			if (nu >= 0 && nv >= 0 && nu < z.w && nv < z.h && !convex[d] && !concave[d] && open(i + step[d], f)) {
				cont[d] = !(side && is_window(f, neighbour(d), u + DU[d], v + DV[d]));
			}
		}
		const double gap = P.real[PLATE_GAP];
		float inset[4] = {};
		// Where another plate starts right next door the two meet in a thin seam; a sloped pair of walls there
		// would be a wide dark V that reads as a hole.
		bool butt[4] = {};
		for (int d = 0; d < 4; d++) {
			if (cont[d]) {
				continue;
			}
			if (convex[d]) {
				inset[d] = (float)(w + 0.04);
			} else if (!concave[d]) {
				Zone other;
				if (open(i + step[d], f) && zone(f, neighbour(d), u + DU[d], v + DV[d], other)) {
					butt[d] = true;
					inset[d] = (float)(gap * 0.35);
				} else {
					inset[d] = (float)gap;
				}
			}
		}
		int32_t plate_layer = layer;
		const int64_t variant = (h >> 2) % 6;
		if (variant == 0) {
			plate_layer = in.plate_layer;
		} else if (variant == 1) {
			plate_layer = in.armor_layer;
		}
		const double bright = 0.86 + 0.30 * (double)((h >> 6) & 15) / 15.0;
		// A deckhouse has steep walls (superstructure), a plate a 45 degree edge.
		const double slope = house ? P.real[HOUSE_SLOPE] : 1.0;
		float run[4];
		for (int d = 0; d < 4; d++) {
			run[d] = (float)(height * (butt[d] ? 0.12 : slope));
		}
		const double shift = (double)(h % 7) * 0.5;
		plate(pos, f, u_axis, v_axis, inset, cont, height, run, ao, pcol, k_col * bright, plate_layer, 0, u_axis, v_axis, Vector3(), 1.0, shift, shift);

		const int64_t feature = (h >> 10) % 4;
		if ((double)((h >> 14) & 255) / 255.0 < P.real[FEATURE]) {
			const Vector3 at = centre + n * (float)height;
			const Color on_vent((float)plate_layer, (float)u, (float)v, (float)rnd);
			const Color bt((float)((double)tint.r * bright), (float)((double)tint.g * bright), (float)((double)tint.b * bright), 1.0f);
			if (feature == 0 && z.cu == z.w / 2 && z.cv == z.h / 2 && interior) {
				inst(HATCH, at, tangent, n, one, bt, on_vent);
			} else if (feature == 1 && z.cv == 0 && z.cu >= 1 && z.cu <= (z.w - 1 < 3 ? z.w - 1 : 3) && !convex[0] && !convex[1] && !convex[2] && !convex[3]) {
				inst(VENT, at, tangent, n, one, bt, on_vent);
			} else if (feature == 2 && z.cu == (h >> 3) % z.w && z.cv == (h >> 5) % z.h && interior) {
				inst(BOXES, at, (h & 8) == 0 ? tangent : neg(tangent), n, one, bt, on_vent);
			} else if (feature == 3 && z.cv == z.h - 1 && !convex[2] && !convex[3]) {
				const Vector3 thin(1, (float)0.7, (float)0.7);
				inst(PIPE_RUN, at, udir, n, thin, bt, on_vent);
				if (!cont[0]) {
					inst(PIPE_END, at, udir, n, thin, bt, on_vent);
				}
				if (!cont[1]) {
					inst(PIPE_END, at, neg(udir), n, thin, bt, on_vent);
				}
			}
		}
	}

	// Where the plate of cell `i` (piece code `pc`) ends towards one side of face `f`: -1 = it runs on into the next block
	// of the piece, else its inset from the block border (0 against a wall, `gap` at a joint, behind the chamfer at a free edge).
	double plate_end(int i, int pc, int f, int axis, int sg, double w, double gap) const {
		const int j = i + stride[axis] * sg;
		const int fo = nst[f];
		if (same_piece(i, pc, axis, sg) && in.cells[j + fo] == 0) {
			return -1.0;
		}
		if (solid(j + fo)) {
			return 0.0;
		}
		return !solid(j) ? (w + 0.04 > gap ? w + 0.04 : gap) : gap;
	}

	// One cell of the plate on an outer face of a piece: it runs on over the blocks of the piece, leaves a joint at its
	// border and ends in a sloped wall at a hole. A face inside a crater (not on the outside of the piece) stays bare.
	void piece_plate(int i, int f, const Vector3 &pos, double w, const float *ao, int32_t layer, const Color &pcol, double k_col,
			int nbits, const Vector3 &origin, double scale, double tu0, double tv0, const Vector2 &glow) {
		const int pc = code_of(i);
		const int n = piece_size(pc);
		const int a = f >> 1;
		if (piece_offset(pc)[a] != ((f & 1) == 0 ? n - 1 : 0)) {
			return;
		}
		const int u_axis = a == 0 ? 2 : 0;
		const int v_axis = a != 1 ? 1 : 2;
		const double gap = P.real[n == 2 ? PIECE_GAP_2 : PIECE_GAP_4];
		double height = P.real[n == 2 ? PIECE_HEIGHT_2 : PIECE_HEIGHT_4];
		if (in.vs < 0.75) {
			height *= P.real[SHIP_RELIEF];
		}
		// Sides: +u, -u, +v, -v.
		bool cont[4] = {};
		float inset[4] = {};
		float run[4] = {};
		int code = nbits;
		for (int d = 0; d < 4; d++) {
			const int axis = d < 2 ? u_axis : v_axis;
			const int sg = (d & 1) == 0 ? 1 : -1;
			run[d] = (float)height;
			if (same_piece(i, pc, axis, sg)) {
				code |= 5 << ((d ^ 1) * 3);
			}
			const double end = plate_end(i, pc, f, axis, sg, w, gap);
			if (end < 0.0) {
				cont[d] = true;
			} else {
				inset[d] = (float)end;
			}
		}
		// Around a hole the next block's plate may end earlier than this one: cap the step it leaves open on the border.
		Cap caps[8];
		int cap_count = 0;
		for (int d = 0; d < 4; d++) {
			if (!cont[d]) {
				continue;
			}
			const int j = i + stride[d < 2 ? u_axis : v_axis] * ((d & 1) == 0 ? 1 : -1);
			const int next = code_of(j);
			for (int e = d < 2 ? 2 : 0; e < (d < 2 ? 4 : 2); e++) {
				const double other = plate_end(j, next, f, e < 2 ? u_axis : v_axis, (e & 1) == 0 ? 1 : -1, w, gap);
				const double mine = cont[e] ? 0.0 : (double)inset[e] + height;
				const double theirs = other < 0.0 ? 0.0 : other + height;
				if (theirs > mine + 0.001) {
					caps[cap_count++] = { d, e, (double)inset[e], mine, other > 0.0 ? other : 0.0, theirs };
				}
			}
		}
		plate(pos, f, u_axis, v_axis, inset, cont, height, run, ao, pcol, k_col, layer, code, U_AXIS[f], V_AXIS[f], origin, scale, tu0, tv0, caps, cap_count, glow);
	}

	// One cell of a raised plate: top plus a sloped side wall wherever the plate ends. `code` is its edge code (the walls add
	// the bevel bit); its texture coordinate on the axes `ta`, `tb` is (position + `origin`) * `scale` + (tu, tv). `glow`
	// is for a plate that covers the block's own face (a piece), or its light strip would be lost.
	void plate(const Vector3 &pos, int f, int u_axis, int v_axis, const float *inset, const bool *cont, double height, const float *run,
			const float *ao, const Color &pcol, double k, int32_t layer, int code, int ta, int tb, const Vector3 &origin, double scale,
			double tu, double tv, const Cap *caps = nullptr, int cap_count = 0, const Vector2 &glow = Vector2()) {
		const Vector3 n = NORMAL[f];
		const double pu = pos[u_axis];
		const double pv = pos[v_axis];
		const double u0 = inset[1];
		const double u1 = 1.0 - (double)inset[0];
		const double v0 = inset[3];
		const double v1 = 1.0 - (double)inset[2];
		const double tu0 = u0 + (cont[1] ? 0.0 : (double)run[1]);
		const double tu1 = u1 - (cont[0] ? 0.0 : (double)run[0]);
		const double tv0 = v0 + (cont[3] ? 0.0 : (double)run[3]);
		const double tv1 = v1 - (cont[2] ? 0.0 : (double)run[2]);
		const double plane = (double)pos[f >> 1] + ((f & 1) == 0 ? 1.0 : 0.0);
		const double sgn = (f & 1) == 0 ? 1.0 : -1.0;
		auto make = [&](double lu, double lv, double lift) {
			Vector3 q;
			q[f >> 1] = (float)(plane + sgn * lift);
			q[u_axis] = (float)(pu + lu);
			q[v_axis] = (float)(pv + lv);
			return q;
		};
		auto put = [&](const Vector3 &q, const Vector3 &nn, double br, int bevel) {
			Vector3 local = q - pos;
			local[f >> 1] = 0.0f;
			const double lit = ao_at(ao, f, local);
			out.edge(local[u_axis], local[v_axis], (double)(code + bevel), lit);
			const Vector3 at = q + origin;
			out.vert(q * vs_f + in.off, nn, Color(pcol.r, pcol.g, pcol.b, (float)(k * lit * br * 0.8)), glow, (double)at[ta] * scale + tu, (double)at[tb] * scale + tv, (float)layer);
		};
		const Vector3 top[4] = { make(tu0, tv0, height), make(tu1, tv0, height), make(tu1, tv1, height), make(tu0, tv1, height) };
		const Vector3 bot[4] = { make(u0, v0, 0.004), make(u1, v0, 0.004), make(u1, v1, 0.004), make(u0, v1, 0.004) };
		int32_t base = out.size();
		for (const Vector3 &q : top) {
			put(q, n, 1.0, 0);
		}
		out.tri(base, base + 1, base + 2, n);
		out.tri(base, base + 2, base + 3, n);
		// Side k runs from corner k to k+1: -v, +u, +v, -u.
		static const int SIDE_DIR[4] = { 3, 0, 2, 1 };
		for (int s = 0; s < 4; s++) {
			const int d = SIDE_DIR[s];
			if (cont[d]) {
				continue;
			}
			const int j = (s + 1) % 4;
			Vector3 outward;
			outward[d < 2 ? u_axis : v_axis] = (d == 0 || d == 2) ? 1.0f : -1.0f;
			const Vector3 nn = (outward * (float)height + n * run[d]).normalized();
			base = out.size();
			put(bot[s], nn, 0.68, 0);
			put(bot[j], nn, 0.68, 0);
			put(top[j], nn, 1.12, 4096);
			put(top[s], nn, 1.12, 4096);
			out.tri(base, base + 1, base + 2, nn);
			out.tri(base, base + 2, base + 3, nn);
		}
		for (int c = 0; c < cap_count; c++) {
			const int d = caps[c].d;
			const int e = caps[c].e;
			const double border = (d & 1) == 0 ? 1.0 : 0.0;
			Vector3 nn;
			nn[d < 2 ? u_axis : v_axis] = (d & 1) == 0 ? 1.0f : -1.0f;
			base = out.size();
			// (inset from side e, lift); float32 like the Vector2 of the twin.
			const Vector2 points[4] = { Vector2((float)caps[c].next_inset, (float)0.004), Vector2((float)caps[c].next_top, (float)height),
				Vector2((float)caps[c].top, (float)height), Vector2((float)caps[c].inset, (float)0.004) };
			for (const Vector2 &point : points) {
				const double across = (e & 1) == 0 ? 1.0 - (double)point.x : (double)point.x;
				const Vector3 q = make(d < 2 ? border : across, d < 2 ? across : border, point.y);
				put(q, nn, (double)point.y < 0.01 ? 0.68 : 1.12, 4096);
			}
			out.tri(base, base + 1, base + 2, nn);
			out.tri(base, base + 2, base + 3, nn);
		}
	}
};

template <typename Packed, typename T>
Packed packed(const std::vector<T> &v) {
	Packed out;
	out.resize((int64_t)v.size());
	if (!v.empty()) {
		std::memcpy(out.ptrw(), v.data(), v.size() * sizeof(T));
	}
	return out;
}

} // namespace

Vector3i lattice(const Vector3 &off, double vs, const Vector3i &base) {
	const Vector3 cells_off = (off / (float)vs + Vector3((float)0.001, (float)0.001, (float)0.001)).floor();
	return Vector3i(wrap_add((int32_t)cells_off.x, base.x), wrap_add((int32_t)cells_off.y, base.y), wrap_add((int32_t)cells_off.z, base.z));
}

Vector3i piece_offset(int code) {
	if (code == 0) {
		return Vector3i();
	}
	const int n = piece_size(code);
	const int k = code - (n == 2 ? 1 : 9);
	return Vector3i(k % n, (k / n) % n, k / (n * n));
}

Vector3i piece_low(int x, int y, int z, const Vector3i &lat, const Vector3i &off) {
	return Vector3i(wrap_add(wrap_add(x, lat.x), -off.x), wrap_add(wrap_add(y, lat.y), -off.y), wrap_add(wrap_add(z, lat.z), -off.z));
}

PieceTile piece_tile(double cells, int n, const Vector3i &low) {
	const int64_t h = cell_hash(low.x, low.y, low.z, 71);
	const int panels = (int)(4.0 / cells + 0.5);
	// Three panels are the 3 x 3 lamps of the light tile: the middle one is the only one framed on every sheet.
	const int64_t u = panels == 3 ? 1 : h & (panels - 1);
	const int64_t v = panels == 3 ? 1 : (h >> 4) & (panels - 1);
	return { (float)(cells / (double)n), (float)((double)u * cells), (float)((double)v * cells), (float)((h >> 8) & 1) };
}

Dictionary form_mesh(const FormTables &tables, const FormInput &in) {
	static thread_local Out out;
	out.clear();
	Mesher m(tables, in, out);
	const Vector3i lat = lattice(in.off, in.vs, in.base);
	for (int z = 0; z < in.dims.z; z++) {
		for (int y = 0; y < in.dims.y; y++) {
			int i = in.px * (y + 1) + in.pxy * (z + 1);
			for (int x = 0; x < in.dims.x; x++) {
				i++;
				if (m.solid(i)) {
					m.cell(x, y, z, i, lat);
				}
			}
		}
	}

	Dictionary result;
	if (out.verts.empty()) {
		return result;
	}
	Array arrays;
	arrays.resize(ARRAY_MAX);
	arrays[ARRAY_VERTEX] = packed<PackedVector3Array>(out.verts);
	arrays[ARRAY_NORMAL] = packed<PackedVector3Array>(out.norms);
	arrays[ARRAY_COLOR] = packed<PackedColorArray>(out.cols);
	arrays[ARRAY_TEX_UV] = packed<PackedVector2Array>(out.uvs);
	arrays[ARRAY_CUSTOM0] = packed<PackedFloat32Array>(out.tex);
	arrays[ARRAY_INDEX] = packed<PackedInt32Array>(out.idx);
	arrays[ARRAY_CUSTOM1] = packed<PackedFloat32Array>(out.edg);
	Dictionary detail;
	for (int k = 0; k < KIND_COUNT; k++) {
		if (!out.inst[k].empty()) {
			detail[k] = packed<PackedFloat32Array>(out.inst[k]);
		}
	}
	result["arrays"] = arrays;
	result["faces"] = PackedVector3Array();
	result["detail"] = detail;
	return result;
}

} // namespace voxelcore
