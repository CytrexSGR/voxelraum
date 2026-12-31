## Every parameter of the look's hull: chamfered hull and armour plus automatic surface detail (docs/plan-look.md). Grid logic is
## unchanged (cells, damage, mass, colliders, blueprints); only what the chunk mesher draws changes. FormMesher and FormMeshes
## read `params()`; its native twin gets the same values once (NativeCore).
extends RefCounted

# --- chamfer (voxel units) ----------------------------------------------------------------
## Width per block id; ids not listed stay sharp cubes.
const CHAMFER := {
	Blocks.HULL: 0.17, Blocks.S_HULL: 0.16, Blocks.P_HULL: 0.17, Blocks.ACCENT: 0.14, Blocks.P_ACCENT: 0.14,
	Blocks.PLATE: 0.10, Blocks.GLASS: 0.22, Blocks.ARMOR: 0.22, Blocks.P_ARMOR: 0.22, Blocks.ARMOR_T: 0.24,
	Blocks.ANCHOR: 0.24, Blocks.CARGO: 0.12, Blocks.LIGHT: 0.08,
}
## Brightness of a chamfer face against its block (worn edge).
const BEVEL_BRIGHT := 1.18
## 0 = one flat 45 degree facet (machined), 1 = normals blended from face to face (rounded).
const BEVEL_ROUND := 0.2

# --- what may carry detail -----------------------------------------------------------------
const DETAIL_IDS: Array[int] = [Blocks.HULL, Blocks.S_HULL, Blocks.P_HULL, Blocks.ARMOR, Blocks.P_ARMOR,
	Blocks.ARMOR_T, Blocks.PLATE, Blocks.ACCENT, Blocks.P_ACCENT]

# --- layout (voxel units) -------------------------------------------------------------------
const ZONE_W := 6
const ZONE_H := 5
## Side of the 3D regions that are calm as a whole.
const CALM_SIZE := 9
const PLATE_LOW := 0.08
const PLATE_HIGH := 0.15
## Height of a deckhouse (large rectangle on a top face) and the factor on all relief of small voxels (ships).
const HOUSE_HEIGHT := 0.28
## Run of a deckhouse wall per height (plates use 1.0, a 45 degree edge).
const HOUSE_SLOPE := 0.35
const SHIP_RELIEF := 1.35
const PLATE_GAP := 0.045
## Rows of windows on side faces: every WINDOW_EVERY cells in height, segments of WINDOW_SEGMENT cells.
const WINDOW_EVERY := 4
const WINDOW_SEGMENT := 6
const PIPE_SEGMENT := 7
const STRIPE_SEGMENT := 4

# --- large pieces (docs/plan-parts.md) ------------------------------------------------------
## The one raised plate on each outer face of a 2x2x2 and a 4x4x4 piece: the joint around it and its height.
const PIECE_GAP_2 := 0.09
const PIECE_HEIGHT_2 := 0.14
const PIECE_GAP_4 := 0.14
const PIECE_HEIGHT_4 := 0.18

# --- density (probabilities 0..1) -----------------------------------------------------------
## Large top rectangles that become a deckhouse.
const HOUSE := 0.30
## Regions and, outside them, zones that stay plain.
const CALM_REGION := 0.28
const CALM_ZONE := 0.36
const WINDOW := 0.20
const PIPE := 0.28
const LIGHT := 0.18
const STRIPE := 0.035
## Plates that carry a hatch, vent, boxes or a pipe.
const FEATURE := 0.50
const MAST := 0.004

# --- materials ------------------------------------------------------------------------------
const WINDOW_ENERGY := 1.9
const LIGHT_ENERGY := 3.5
const WINDOW_LIT := 0.68
## Detail is not drawn beyond this distance from the chunk (m).
const DRAW_DISTANCE := 650.0


static func params() -> Dictionary:
	return {"chamfer": CHAMFER, "bevel_bright": BEVEL_BRIGHT, "bevel_round": BEVEL_ROUND, "detail_ids": DETAIL_IDS,
		"zone_w": ZONE_W, "zone_h": ZONE_H, "calm_size": CALM_SIZE, "calm_region": CALM_REGION, "calm_zone": CALM_ZONE,
		"plate_low": PLATE_LOW, "plate_high": PLATE_HIGH, "plate_gap": PLATE_GAP, "ship_relief": SHIP_RELIEF,
		"house": HOUSE, "house_height": HOUSE_HEIGHT, "house_slope": HOUSE_SLOPE,
		"piece_gap_2": PIECE_GAP_2, "piece_height_2": PIECE_HEIGHT_2, "piece_gap_4": PIECE_GAP_4, "piece_height_4": PIECE_HEIGHT_4,
		"window": WINDOW, "window_every": WINDOW_EVERY, "window_segment": WINDOW_SEGMENT,
		"pipe": PIPE, "pipe_segment": PIPE_SEGMENT, "stripe": STRIPE, "stripe_segment": STRIPE_SEGMENT,
		"light": LIGHT, "feature": FEATURE, "mast": MAST,
		"window_energy": WINDOW_ENERGY, "light_energy": LIGHT_ENERGY, "window_lit": WINDOW_LIT, "draw_distance": DRAW_DISTANCE}
