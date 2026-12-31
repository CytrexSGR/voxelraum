#pragma once
// The chunk mesher of the "form" look, C++ twin of FormMesher.build_gd (src/look/form_mesher.gd): chamfered hull,
// raised plates and the instance lists of the detail. Output is bit-identical (tests/test_form_mesher.gd), so the
// rounding points (float32 vectors and colours, double scalars) and the emission order follow the GDScript body.
// Entry points for GDScript: VoxelCore::configure_form / VoxelCore::build_form (voxel_core.cpp).

#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector3i.hpp>

#include <atomic>
#include <cstdint>
#include <memory>

namespace voxelcore {

// The values of src/look/form_params.gd. NativeCore fills the two packed arrays in the order of these enums.
enum FormReal {
	BEVEL_BRIGHT,
	BEVEL_ROUND,
	PLATE_LOW,
	PLATE_HIGH,
	PLATE_GAP,
	SHIP_RELIEF,
	HOUSE,
	HOUSE_HEIGHT,
	HOUSE_SLOPE,
	CALM_REGION,
	CALM_ZONE,
	WINDOW,
	PIPE,
	LIGHT,
	STRIPE,
	FEATURE,
	MAST,
	PIECE_GAP_2,
	PIECE_HEIGHT_2,
	PIECE_GAP_4,
	PIECE_HEIGHT_4,
	FORM_REALS
};

enum FormInt {
	ZONE_W,
	ZONE_H,
	CALM_SIZE,
	WINDOW_EVERY,
	WINDOW_SEGMENT,
	PIPE_SEGMENT,
	STRIPE_SEGMENT,
	ROLE_PLATE, // Roles.PLATE, Roles.ARMOR: the two tiles some plates take instead of their block's
	ROLE_ARMOR,
	FORM_INTS
};

struct FormParams {
	float chamfer[256] = {}; // width per block id, 0 = sharp cube
	uint8_t detail[256] = {}; // 1 = the block's faces may carry detail
	double hp[256] = {}; // Blocks.HP
	double real[FORM_REALS] = {};
	int64_t integer[FORM_INTS] = {};
};

struct ChamferTemplate;

// Parameters plus the chamfer templates (unit cube cut at the edges of a 12 bit mask, per width). The parameters are
// immutable; a template is built by the first job that needs it and published with one compare-exchange.
class FormTables {
public:
	explicit FormTables(const FormParams &p_params);
	~FormTables();
	FormTables(const FormTables &) = delete;
	FormTables &operator=(const FormTables &) = delete;

	const FormParams params;
	const ChamferTemplate &chamfer_template(int id, int mask) const;

private:
	int width_of_id[256] = {}; // index into the distinct widths
	std::unique_ptr<std::atomic<const ChamferTemplate *>[]> cache; // [width][mask]
	size_t cache_size = 0;
};

// One padded snapshot (MeshSnap) with the block tables of the call; every pointer outlives the call.
struct FormInput {
	const uint8_t *cells;
	const float *hp;
	const uint8_t *shade;
	const uint8_t *paint;
	const uint8_t *rot; // the piece code on blocks that come as large pieces
	const double *piece_cells; // 256, Pieces.tile_cells per block id, 0 = no large pieces
	int px, pxy;
	godot::Vector3i dims;
	godot::Vector3i base;
	double vs;
	godot::Vector3 off;
	const uint8_t *solid; // 256
	const godot::Vector2 *glow; // per block id
	const int32_t *role_layer_of; // per block id: tile layer
	const int32_t *role_alt_of; // per block id: variant layer of big surfaces, -1 = none
	int32_t plate_layer, armor_layer;
	const godot::Color *paint_lin; // 16
};

// Lattice position of a snapshot's first cell: it survives a grid growth (origin_offset moves by the same whole cells).
godot::Vector3i lattice(const godot::Vector3 &off, double vs, const godot::Vector3i &base);

// Large pieces (src/voxel/pieces.gd): the code of a cell is 0 = single block, 1..8 = 1 + x + 2y + 4z (2 per side),
// 9..72 = 9 + x + 4y + 16z (4 per side).
inline int piece_size(int code) { return code == 0 ? 1 : (code <= 8 ? 2 : 4); }
godot::Vector3i piece_offset(int code);
// Lattice cell of the low corner of the piece: cell (x, y, z) of the snapshot, `off` from that corner.
godot::Vector3i piece_low(int x, int y, int z, const godot::Vector3i &lat, const godot::Vector3i &off);

// FormMesher.piece_tile, rounded like its Vector4.
struct PieceTile {
	float scale, u, v, variant;
};
PieceTile piece_tile(double cells, int n, const godot::Vector3i &low);

// {"arrays", "faces" (empty), "detail"}, or {} when nothing is visible.
godot::Dictionary form_mesh(const FormTables &tables, const FormInput &in);

} // namespace voxelcore
