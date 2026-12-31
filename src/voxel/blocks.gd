class_name Blocks
## Block table. One id per voxel; function, mass and toughness come from here.

enum {
	AIR, HULL, ARMOR, CORE, THRUSTER, LASER, CARGO, ROCK, IRON, CRYSTAL,
	ACCENT, GLASS, P_HULL, P_ARMOR, P_ACCENT,
	REFINERY, ASSEMBLER, STORAGE, TURRET, SHIPYARD, S_HULL,
	# Build 2 (docs/plan-build-2.md): ship module anchors, module fillers, cubes, props.
	LASER_M, THRUSTER_M, CARGO_M,
	TURRET_BASE, REF_SHELL, REF_BAND, FAB_SHELL, STORE_SHELL,
	YARD_FRAME, THRUSTER_RING, CARGO_SHELL,
	LIGHT, PLATE,
	PIPE, GIRDER, ANTENNA, PANEL,
	# World 1 (docs/plan-world-1.md): ores of the deeper rings, jump drive, faction modules and props.
	TITANIUM_ORE, IRIDIUM_ORE,
	JUMP_DRIVE, JUMP_COIL,
	THRUSTER_L, CARGO_L,
	ANCHOR,
	BOOM,
	NEON,
	# Combat 2 (docs/plan-combat-2.md): weapon anchors (S 1x1x1 gimbal socket, M 3x1x3 TURRET_BASE, L 5x1x5
	# HEAVY_BASE), shield generators with their coil filler, titanium armour.
	CANNON_S, MISSILE_S, PD_S,
	CANNON_M, MISSILE_M, FLAK_M,
	LASER_L, RAIL_L, TORPEDO_L,
	HEAVY_BASE,
	SHIELD_M, SHIELD_L, SHIELD_COIL,
	ARMOR_T,
	# Economy (docs/plan-economy.md, E0): production modules, the trade port and their fillers (placeholder looks,
	# E5 dresses them): FOUNDRY 3x4x3, ELECTRONICS_FAB 3x3x3, GREENHOUSE 5x2x5, MUNITIONS_WORKS 3x3x3, TRADE_PORT 5x3x5.
	FOUNDRY, ELECTRONICS_FAB, GREENHOUSE, MUNITIONS_WORKS, TRADE_PORT,
	FOUNDRY_SHELL, GREEN_GLASS, PORT_RING,
	# Stage 2(a) (docs/plan-hangar.md, track F): hangars. HANGAR_S 3x2x3 and HANGAR_M 5x3x5 are anchors, HANGAR_SHELL their filler.
	HANGAR_S, HANGAR_M, HANGAR_SHELL,
	# Outposts (docs/plan-sandbox-5-outposts.md): the mining rig, a frame of the yard fillers around its anchor.
	MINING_RIG,
	COUNT
}

const CLASS_HULL := 0
const CLASS_ROCK := 1

## Armour layer of the damage matrix (docs/plan-combat-2.md, decision 1).
const ARMOR_IDS: Array[int] = [ARMOR, P_ARMOR, ARMOR_T, ANCHOR]

## Density in t/m^3.
const MASS: Array[float] = [0.0, 2.0, 3.2, 3.0, 2.2, 2.0, 1.2, 2.6, 4.0, 2.4, 2.0, 1.4, 2.0, 3.2, 2.0,
	3.0, 2.6, 1.6, 2.4, 2.8, 2.0,
	2.0, 2.2, 1.2, 2.4, 3.0, 3.0, 2.6, 1.6, 2.8, 2.2, 1.2, 1.0, 2.6, 0.5, 0.8, 0.3, 0.5,
	# TITANIUM_ORE IRIDIUM_ORE JUMP_DRIVE JUMP_COIL THRUSTER_L CARGO_L ANCHOR BOOM NEON
	3.6, 4.4, 3.0, 2.6, 2.2, 1.2, 4.0, 0.8, 0.2,
	# CANNON_S MISSILE_S PD_S CANNON_M MISSILE_M FLAK_M LASER_L RAIL_L TORPEDO_L HEAVY_BASE SHIELD_M SHIELD_L SHIELD_COIL ARMOR_T
	2.4, 1.6, 1.4, 2.4, 1.6, 2.2, 2.6, 3.2, 2.0, 2.8, 1.8, 1.8, 1.4, 3.6,
	# FOUNDRY ELECTRONICS_FAB GREENHOUSE MUNITIONS_WORKS TRADE_PORT FOUNDRY_SHELL GREEN_GLASS PORT_RING
	3.0, 2.4, 1.4, 2.8, 2.2, 2.8, 1.0, 2.0,
	# HANGAR_S HANGAR_M HANGAR_SHELL
	2.4, 2.6, 1.8,
	# MINING_RIG
	2.8]
const HP: Array[float] = [0.0, 30.0, 85.0, 220.0, 25.0, 110.0, 22.0, 20.0, 34.0, 28.0, 30.0, 14.0, 30.0, 85.0, 30.0,
	60.0, 50.0, 40.0, 70.0, 60.0, 40.0,
	110.0, 40.0, 22.0, 70.0, 60.0, 60.0, 50.0, 40.0, 60.0, 40.0, 22.0, 14.0, 45.0, 12.0, 20.0, 8.0, 14.0,
	# TITANIUM_ORE IRIDIUM_ORE JUMP_DRIVE JUMP_COIL THRUSTER_L CARGO_L ANCHOR BOOM NEON
	40.0, 55.0, 90.0, 50.0, 60.0, 50.0, 260.0, 20.0, 8.0,
	# CANNON_S MISSILE_S PD_S CANNON_M MISSILE_M FLAK_M LASER_L RAIL_L TORPEDO_L HEAVY_BASE SHIELD_M SHIELD_L SHIELD_COIL ARMOR_T
	60.0, 60.0, 60.0, 70.0, 70.0, 70.0, 110.0, 110.0, 110.0, 80.0, 90.0, 90.0, 50.0, 160.0,
	# FOUNDRY ELECTRONICS_FAB GREENHOUSE MUNITIONS_WORKS TRADE_PORT FOUNDRY_SHELL GREEN_GLASS PORT_RING
	70.0, 50.0, 30.0, 60.0, 60.0, 60.0, 16.0, 50.0,
	# HANGAR_S HANGAR_M HANGAR_SHELL
	70.0, 90.0, 45.0,
	# MINING_RIG
	80.0]
const CLASS: Array[int] = [0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	# TITANIUM_ORE IRIDIUM_ORE (rock), then the modules, ANCHOR and props (hull)
	1, 1, 0, 0, 0, 0, 0, 0, 0,
	# the Combat 2 blocks (hull)
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	# the economy modules and fillers (hull)
	0, 0, 0, 0, 0, 0, 0, 0,
	# the hangars (hull)
	0, 0, 0, 0]
## The blocks that are there to glow: in the far level one of them wins some 2x2x2 blocks over the hull around it
## (FarLod.merge_gd), the first of the list before the others.
const LAMPS: PackedByteArray = [LIGHT, ACCENT, CORE]
## Emission strength (x = constant glow, y = glow that follows engine power), multiplies the tile's
## greyscale emission mask in the shader. The colour comes from function (Roles.GLOW_COLOUR) or the kit
## (Roles.KIT_GLOW) or the paint, never from the tile.
const GLOW: Array[Vector2] = [
	Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2(0.9, 0.0), Vector2(0.25, 0.5), Vector2(0.6, 0.0),
	Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2(0.45, 0.0), Vector2(0.7, 0.0), Vector2.ZERO,
	Vector2.ZERO, Vector2.ZERO, Vector2(0.8, 0.0),
	Vector2(0.7, 0.0), Vector2(0.3, 0.0), Vector2.ZERO, Vector2(0.6, 0.0), Vector2(0.7, 0.0), Vector2.ZERO,
	# LASER_M THRUSTER_M CARGO_M TURRET_BASE REF_SHELL REF_BAND FAB_SHELL STORE_SHELL YARD_FRAME THRUSTER_RING
	Vector2(0.6, 0.0), Vector2(0.25, 0.5), Vector2.ZERO, Vector2(0.6, 0.0), Vector2.ZERO, Vector2(0.7, 0.0),
	Vector2(0.8, 0.0), Vector2.ZERO, Vector2.ZERO, Vector2(0.25, 0.5),
	# CARGO_SHELL LIGHT PLATE PIPE GIRDER ANTENNA PANEL
	Vector2.ZERO, Vector2(1.0, 0.0), Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO,
	# TITANIUM_ORE IRIDIUM_ORE JUMP_DRIVE JUMP_COIL THRUSTER_L CARGO_L ANCHOR BOOM NEON
	Vector2.ZERO, Vector2(0.15, 0.0), Vector2(0.8, 0.0), Vector2(0.3, 0.0), Vector2(0.25, 0.5), Vector2.ZERO,
	Vector2.ZERO, Vector2.ZERO, Vector2(1.0, 0.0),
	# CANNON_S MISSILE_S PD_S CANNON_M MISSILE_M FLAK_M LASER_L RAIL_L TORPEDO_L HEAVY_BASE SHIELD_M SHIELD_L SHIELD_COIL ARMOR_T
	Vector2.ZERO, Vector2(0.4, 0.0), Vector2.ZERO, Vector2.ZERO, Vector2(0.4, 0.0), Vector2.ZERO,
	Vector2(0.6, 0.0), Vector2(0.6, 0.0), Vector2(0.4, 0.0), Vector2.ZERO,
	Vector2(0.7, 0.0), Vector2(0.7, 0.0), Vector2(0.8, 0.0), Vector2.ZERO,
	# FOUNDRY ELECTRONICS_FAB GREENHOUSE MUNITIONS_WORKS TRADE_PORT FOUNDRY_SHELL GREEN_GLASS PORT_RING
	Vector2(0.7, 0.0), Vector2(0.8, 0.0), Vector2(0.5, 0.0), Vector2(0.4, 0.0), Vector2(0.6, 0.0), Vector2.ZERO,
	Vector2(0.3, 0.0), Vector2(0.9, 0.0),
	# HANGAR_S HANGAR_M HANGAR_SHELL
	Vector2(0.5, 0.0), Vector2(0.5, 0.0), Vector2.ZERO,
	# MINING_RIG
	Vector2(0.7, 0.0),
]
const SRGB: Array[Color] = [
	Color(0, 0, 0), Color(0.62, 0.66, 0.70), Color(0.30, 0.33, 0.38), Color(1.0, 0.62, 0.18),
	Color(0.35, 0.70, 1.0), Color(0.95, 0.95, 0.75), Color(0.80, 0.66, 0.30), Color(0.36, 0.33, 0.31),
	Color(0.62, 0.36, 0.22), Color(0.30, 0.95, 0.90), Color(0.12, 0.62, 0.66), Color(0.10, 0.16, 0.26),
	Color(0.34, 0.12, 0.11), Color(0.12, 0.11, 0.12), Color(1.0, 0.16, 0.08),
	Color(0.95, 0.45, 0.15), Color(0.55, 0.60, 0.50), Color(0.70, 0.62, 0.40), Color(0.90, 0.90, 0.80),
	Color(0.25, 0.85, 0.75), Color(0.50, 0.53, 0.56),
	Color(0.95, 0.95, 0.75), Color(0.35, 0.70, 1.0), Color(0.80, 0.66, 0.30), Color(0.55, 0.55, 0.50),
	Color(0.62, 0.45, 0.35), Color(1.0, 0.45, 0.12), Color(0.45, 0.75, 0.70), Color(0.70, 0.62, 0.40),
	Color(0.50, 0.53, 0.56), Color(0.40, 0.55, 0.75), Color(0.70, 0.58, 0.28), Color(0.85, 0.93, 1.0),
	Color(0.45, 0.48, 0.52), Color(0.55, 0.45, 0.35), Color(0.50, 0.50, 0.52), Color(0.75, 0.75, 0.78),
	Color(0.40, 0.43, 0.47),
	Color(0.55, 0.62, 0.70), Color(0.42, 0.36, 0.50), Color(0.55, 0.40, 0.85), Color(0.45, 0.35, 0.70),
	Color(0.60, 0.72, 0.85), Color(0.78, 0.80, 0.70), Color(0.75, 0.62, 0.20), Color(0.66, 0.60, 0.45),
	Color(0.85, 0.30, 0.90),
	# CANNON_S MISSILE_S PD_S CANNON_M MISSILE_M FLAK_M LASER_L RAIL_L TORPEDO_L HEAVY_BASE SHIELD_M SHIELD_L SHIELD_COIL ARMOR_T
	Color(0.58, 0.58, 0.60), Color(0.80, 0.55, 0.25), Color(0.62, 0.64, 0.66), Color(0.55, 0.55, 0.58),
	Color(0.78, 0.52, 0.24), Color(0.64, 0.62, 0.58), Color(0.92, 0.80, 0.78), Color(0.45, 0.72, 0.85),
	Color(0.75, 0.50, 0.30), Color(0.40, 0.42, 0.46), Color(0.30, 0.78, 0.90), Color(0.30, 0.78, 0.90),
	Color(0.22, 0.55, 0.65), Color(0.38, 0.40, 0.46),
	# FOUNDRY ELECTRONICS_FAB GREENHOUSE MUNITIONS_WORKS TRADE_PORT FOUNDRY_SHELL GREEN_GLASS PORT_RING
	Color(0.90, 0.38, 0.12), Color(0.35, 0.65, 0.95), Color(0.35, 0.85, 0.40), Color(0.85, 0.75, 0.20),
	Color(0.90, 0.90, 0.80), Color(0.50, 0.46, 0.44), Color(0.30, 0.65, 0.45), Color(0.78, 0.80, 0.84),
	# HANGAR_S HANGAR_M HANGAR_SHELL
	Color(0.72, 0.62, 0.22), Color(0.72, 0.62, 0.22), Color(0.48, 0.50, 0.54),
	# MINING_RIG
	Color(0.95, 0.60, 0.15),
]
const NAME: Array[String] = [
	"", "Hull", "Armor", "Core", "Thruster", "Laser", "Cargo bay", "Rock", "Iron ore", "Crystal ore",
	"Hull", "Cockpit", "Hull", "Armor", "Hull",
	"Refinery", "Fabricator", "Storage", "Turret", "Shipyard", "Station hull",
	"Laser", "Thruster", "Cargo bay", "Turret socket", "Refinery shell", "Refinery band", "Fabricator shell",
	"Storage shell", "Shipyard frame", "Thruster ring", "Cargo shell", "Light", "Plate", "Pipe", "Girder",
	"Antenna", "Panel",
	"Titanium ore", "Iridium ore", "Jump drive", "Jump coil", "Large thruster", "Large cargo bay", "Anchor",
	"Boom", "Neon",
	"Cannon", "Missile launcher", "Point defense", "Cannon turret", "Missile turret", "Flak turret",
	"Heavy laser turret", "Railgun", "Torpedo launcher", "Heavy turret socket",
	"Shield generator", "Large shield generator", "Shield coil", "Titanium armor",
	"Foundry", "Electronics fab", "Greenhouse", "Munitions works", "Trade port", "Foundry shell", "Greenhouse glass",
	"Port ring",
	"Small hangar", "Medium hangar", "Hangar shell",
	"Mining rig",
]

## Visual role per id (Roles.*): the renderer resolves (role x body faction) to a texture layer.
const ROLE: Array[int] = [
	Roles.HULL, Roles.HULL, Roles.ARMOR, Roles.CORE, Roles.THRUSTER, Roles.WEAPON, Roles.CARGO, Roles.ROCK,
	Roles.IRON, Roles.CRYSTAL_ORE, Roles.ACCENT, Roles.GLASS, Roles.HULL, Roles.ARMOR, Roles.ACCENT,
	Roles.REFINERY, Roles.FABRICATOR, Roles.STORAGE, Roles.TURRET_SOCKET, Roles.SHIPYARD, Roles.STATION_HULL,
	Roles.WEAPON, Roles.THRUSTER, Roles.CARGO, Roles.TURRET_SOCKET, Roles.REFINERY, Roles.REF_BAND,
	Roles.FABRICATOR, Roles.STORAGE, Roles.SHIPYARD, Roles.THRUSTER_RING, Roles.CARGO_SHELL, Roles.LIGHT,
	Roles.PLATE, Roles.PIPE, Roles.GIRDER, Roles.ANTENNA, Roles.PANEL,
	Roles.TITANIUM_ORE, Roles.IRIDIUM_ORE, Roles.FABRICATOR, Roles.THRUSTER_RING, Roles.THRUSTER, Roles.CARGO,
	Roles.ARMOR, Roles.GIRDER, Roles.LIGHT,
	Roles.WEAPON, Roles.WEAPON, Roles.WEAPON,
	Roles.TURRET_SOCKET, Roles.TURRET_SOCKET, Roles.TURRET_SOCKET,
	Roles.TURRET_SOCKET, Roles.TURRET_SOCKET, Roles.TURRET_SOCKET, Roles.TURRET_SOCKET,
	Roles.FABRICATOR, Roles.FABRICATOR, Roles.FABRICATOR, Roles.ARMOR,
	Roles.REFINERY, Roles.FABRICATOR, Roles.FABRICATOR, Roles.FABRICATOR, Roles.SHIPYARD, Roles.REFINERY,
	Roles.GLASS, Roles.SHIPYARD,
	Roles.SHIPYARD, Roles.SHIPYARD, Roles.MOUNT_METAL,
	Roles.SHIPYARD,
]

const SHAPE_CUBE := 0
const SHAPE_PROP := 1
## Props are drawn as meshes (PropRenderer), not as cube faces; they have no collision.
const SHAPE: Array[int] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1,
	0, 0, 0, 0, 0, 0, 0, 1, 1,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0,
	0]
## Blocks that take a paint colour (HULL S_HULL ARMOR ACCENT LIGHT PLATE and the props).
const PAINTABLE: Array[bool] = [false, true, true, false, false, false, false, false, false, false,
	true, false, false, false, false, false, false, false, false, false, true,
	false, false, false, false, false, false, false, false, false, false, false, true, true,
	true, true, true, true,
	false, false, false, false, false, false, false, true, true,
	# the Combat 2 blocks: only ARMOR_T takes paint
	false, false, false, false, false, false, false, false, false, false, false, false, false, true,
	# the economy modules and fillers
	false, false, false, false, false, false, false, false,
	# the hangars
	false, false, false,
	# the mining rig
	false]
## 16 sRGB paint colours; [0] = unpainted (the mesher then leaves the tile colour alone).
const PAINT: Array[Color] = [
	Color(1.0, 1.0, 1.0), Color(1.0, 0.96, 0.86), Color(1.0, 0.72, 0.18), Color(1.0, 0.45, 0.08),
	Color(0.86, 0.10, 0.10), Color(0.85, 0.15, 0.55), Color(0.55, 0.25, 0.80), Color(0.10, 0.18, 0.55),
	Color(0.30, 0.60, 0.95), Color(0.10, 0.85, 0.90), Color(0.05, 0.50, 0.50), Color(0.15, 0.65, 0.25),
	Color(0.60, 0.85, 0.15), Color(0.97, 0.88, 0.10), Color(0.16, 0.17, 0.19), Color(0.80, 0.76, 0.66),
]

static var _linear: Array[Color] = []
static var _paint_linear: Array[Color] = []


static func color(id: int) -> Color:
	if _linear.is_empty():
		for c in SRGB:
			_linear.append(c.srgb_to_linear())
	return _linear[id]


static func is_armor(id: int) -> bool:
	return ARMOR_IDS.has(id)


## Shade a freshly placed cell starts with (128 = neutral). ARMOR_T is darker so it reads heavier.
static func default_shade(id: int) -> int:
	return 96 if id == ARMOR_T else 128


static func is_ore(id: int) -> bool:
	return id == IRON or id == CRYSTAL or id == TITANIUM_ORE or id == IRIDIUM_ORE


## Paint colour `idx` (0..15) in linear space, for vertex colours.
static func paint_linear(idx: int) -> Color:
	if _paint_linear.is_empty():
		for c in PAINT:
			_paint_linear.append(c.srgb_to_linear())
	return _paint_linear[clampi(idx, 0, PAINT.size() - 1)]


static func is_prop(id: int) -> bool:
	return id > 0 and id < COUNT and SHAPE[id] == SHAPE_PROP


static var _by_name: Dictionary = {}


## Block id of an enum identifier such as "THRUSTER_L" (faction unlock rows refer to blocks that way);
## -1 when there is none.
static func id_by_name(ident: String) -> int:
	if _by_name.is_empty():
		var consts: Dictionary = (Blocks as GDScript).get_script_constant_map()
		for k: Variant in consts:
			var v: Variant = consts[k]
			if v is int and (v as int) >= 0 and (v as int) < COUNT:
				_by_name[k] = v
		# Plain int constants that are not blocks.
		for k: String in ["CLASS_HULL", "CLASS_ROCK", "SHAPE_CUBE", "SHAPE_PROP", "COUNT"]:
			_by_name.erase(k)
	return _by_name.get(ident, -1) as int
