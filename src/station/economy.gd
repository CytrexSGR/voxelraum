class_name Economy
## Items, factory recipes, block costs and shipyard levels. Pure data plus small helpers; the
## station owns the storage, this file only says what things are worth and what turns into what.
## See docs/plan-station.md.

const IRON_ORE := "eisenerz"
const CRYSTAL_ORE := "kristallerz"
const STEEL := "stahl"
const CRYSTAL := "kristall"
const PARTS := "bauteile"
# World 1 (docs/plan-world-1.md): ores and metals of the deeper rings, mission cargo, scan data.
const TITANIUM_ORE := "titanerz"
const IRIDIUM_ORE := "iridiumerz"
const TITANIUM := "titan"
const IRIDIUM := "iridium"
const FREIGHT := "fracht"            # mission cargo, never unloaded or sold
const SCAN_DATA := "scandaten"       # one unit per scanned wreck, sold to the Salvagers
# Items (docs/design-items.md, 0a): two materials that only drop and go into the best parts. Not market goods.
const PIRATE_TECH := "pirate_tech"
const RELIC_CORE := "relic_core"
# Economy (docs/plan-economy.md, Decision 1): four tier-2 goods appended to ITEMS.
const ALLOY := "legierung"
const ELECTRONICS := "elektronik"
const SUPPLIES := "vorraete"
const MUNITIONS := "munition"
const CREDITS_NAME := "Cr"

## Display order and German names for the UI.
const ITEMS: Array[String] = [IRON_ORE, CRYSTAL_ORE, STEEL, CRYSTAL, PARTS, TITANIUM_ORE, IRIDIUM_ORE, TITANIUM, IRIDIUM,
	ALLOY, ELECTRONICS, SUPPLIES, MUNITIONS]
## The nine items of the market before the economy plan, in their old order. Market seeds draw over these only
## (`Market.trades`, `Market.target_stock`), so no old station changes what it trades or its target stock.
const LEGACY_ITEMS: Array[String] = [IRON_ORE, CRYSTAL_ORE, STEEL, CRYSTAL, PARTS, TITANIUM_ORE, IRIDIUM_ORE, TITANIUM,
	IRIDIUM]
## The four goods the economy plan appends (the last four of ITEMS).
const NEW_GOODS: Array[String] = [ALLOY, ELECTRONICS, SUPPLIES, MUNITIONS]
const ITEM_NAME := {
	IRON_ORE: "Iron ore", CRYSTAL_ORE: "Crystal ore", STEEL: "Steel", CRYSTAL: "Crystal", PARTS: "Parts",
	TITANIUM_ORE: "Titanium ore", IRIDIUM_ORE: "Iridium ore", TITANIUM: "Titanium", IRIDIUM: "Iridium",
	ALLOY: "Alloy plate", ELECTRONICS: "Electronics", SUPPLIES: "Supplies", MUNITIONS: "Munitions",
	FREIGHT: "Freight", SCAN_DATA: "Scan data", PIRATE_TECH: "Pirate tech", RELIC_CORE: "Relic core",
}

## Ship cargo is keyed by ore block id; this maps it to the storage item.
const ORE_ITEM := {Blocks.IRON: IRON_ORE, Blocks.CRYSTAL: CRYSTAL_ORE, Blocks.TITANIUM_ORE: TITANIUM_ORE,
	Blocks.IRIDIUM_ORE: IRIDIUM_ORE}
## Storage ore item -> the cell id a ship mines it as.
const ORE_BLOCK := {IRON_ORE: Blocks.IRON, CRYSTAL_ORE: Blocks.CRYSTAL, TITANIUM_ORE: Blocks.TITANIUM_ORE,
	IRIDIUM_ORE: Blocks.IRIDIUM_ORE}

## Recipes per factory block. `time` is seconds per batch for ONE block; n blocks run n batches in
## parallel. A batch starts only when all inputs are in storage and the output fits. Optional
## "keep": stock the recipe leaves untouched, so the assembler does not eat the steel meant for building.
const RECIPES := {
	Blocks.REFINERY: [
		{"in": {IRON_ORE: 2.0}, "out": {STEEL: 1.0}, "time": 2.0},
		{"in": {CRYSTAL_ORE: 2.0}, "out": {CRYSTAL: 1.0}, "time": 3.0},
		{"in": {TITANIUM_ORE: 2.0}, "out": {TITANIUM: 1.0}, "time": 4.0},
		{"in": {IRIDIUM_ORE: 2.0}, "out": {IRIDIUM: 1.0}, "time": 6.0},
	],
	Blocks.ASSEMBLER: [
		{"in": {STEEL: 2.0, CRYSTAL: 1.0}, "out": {PARTS: 1.0}, "time": 4.0, "keep": {STEEL: 200.0, CRYSTAL: 40.0}},
	],
	# Economy (docs/plan-economy.md, Decision 1): out/in value 1.37, 1.36, 1.44, 1.33 at base prices. The keep floors
	# leave the player's building stock alone, like the assembler's.
	Blocks.FOUNDRY: [
		{"in": {STEEL: 2.0, TITANIUM: 1.0}, "out": {ALLOY: 1.0}, "time": 6.0, "keep": {STEEL: 200.0}},
	],
	Blocks.ELECTRONICS_FAB: [
		{"in": {CRYSTAL: 2.0, IRIDIUM: 0.5}, "out": {ELECTRONICS: 1.0}, "time": 8.0, "keep": {CRYSTAL: 40.0}},
	],
	Blocks.GREENHOUSE: [
		{"in": {CRYSTAL: 1.0}, "out": {SUPPLIES: 4.0}, "time": 5.0, "keep": {CRYSTAL: 40.0}},
	],
	Blocks.MUNITIONS_WORKS: [
		{"in": {STEEL: 1.0, PARTS: 0.5}, "out": {MUNITIONS: 2.0}, "time": 4.0, "keep": {STEEL: 200.0, PARTS: 20.0}},
	],
}

## What a block costs to place (refunded when the build mode removes it again; a module is paid and
## refunded as a whole, its filler cells have no entry). Missing entry = not buildable (CORE, ores, rock,
## pirate blocks, fillers). LASER, THRUSTER and CARGO are the legacy single cells: still priced for the
## refund, no longer in the palettes.
const COST := {
	Blocks.S_HULL: {STEEL: 1.0},
	Blocks.HULL: {STEEL: 1.0},
	Blocks.ACCENT: {STEEL: 1.0},
	Blocks.GLASS: {CRYSTAL: 1.0},
	Blocks.ARMOR: {STEEL: 3.0},
	Blocks.CARGO: {STEEL: 2.0},
	Blocks.THRUSTER: {STEEL: 2.0, PARTS: 1.0},
	Blocks.LASER: {STEEL: 1.0, CRYSTAL: 2.0, PARTS: 1.0},
	Blocks.STORAGE: {STEEL: 8.0},
	Blocks.REFINERY: {STEEL: 14.0, PARTS: 2.0},
	Blocks.ASSEMBLER: {STEEL: 10.0, CRYSTAL: 4.0},
	# Economy: the four production modules and the trade port (plain steel, crystal and parts so the builder can
	# start at once; unlock rows by reputation come with E5).
	Blocks.FOUNDRY: {STEEL: 18.0, PARTS: 3.0},
	Blocks.ELECTRONICS_FAB: {STEEL: 10.0, CRYSTAL: 8.0, PARTS: 4.0},
	Blocks.GREENHOUSE: {STEEL: 12.0, CRYSTAL: 10.0},
	Blocks.MUNITIONS_WORKS: {STEEL: 14.0, PARTS: 3.0},
	Blocks.TRADE_PORT: {STEEL: 20.0, CRYSTAL: 6.0, PARTS: 6.0},
	Blocks.TURRET: {STEEL: 6.0, CRYSTAL: 4.0, PARTS: 4.0},
	Blocks.SHIPYARD: {STEEL: 20.0, PARTS: 6.0},
	Blocks.LASER_M: {STEEL: 2.0, CRYSTAL: 3.0, PARTS: 1.0},
	Blocks.THRUSTER_M: {STEEL: 10.0, PARTS: 4.0},
	Blocks.CARGO_M: {STEEL: 18.0},
	Blocks.LIGHT: {STEEL: 1.0, CRYSTAL: 1.0},
	Blocks.PLATE: {STEEL: 1.0},
	Blocks.PIPE: {STEEL: 1.0},
	Blocks.GIRDER: {STEEL: 1.0},
	Blocks.PANEL: {STEEL: 1.0},
	Blocks.ANTENNA: {STEEL: 1.0, PARTS: 1.0},
	Blocks.JUMP_DRIVE: {STEEL: 20.0, TITANIUM: 10.0, IRIDIUM: 10.0, PARTS: 12.0},
	Blocks.THRUSTER_L: {STEEL: 30.0, TITANIUM: 6.0, PARTS: 12.0},
	Blocks.CARGO_L: {STEEL: 50.0, TITANIUM: 4.0},
	Blocks.ANCHOR: {STEEL: 6.0, TITANIUM: 2.0},
	Blocks.BOOM: {STEEL: 2.0},
	Blocks.NEON: {STEEL: 1.0, CRYSTAL: 1.0},
	# Combat 2 (docs/plan-combat-2.md).
	Blocks.CANNON_S: {STEEL: 3.0, PARTS: 1.0},
	Blocks.MISSILE_S: {STEEL: 2.0, CRYSTAL: 1.0, PARTS: 2.0},
	Blocks.PD_S: {STEEL: 2.0, PARTS: 2.0},
	Blocks.CANNON_M: {STEEL: 8.0, PARTS: 4.0},
	Blocks.MISSILE_M: {STEEL: 6.0, CRYSTAL: 2.0, PARTS: 6.0},
	Blocks.FLAK_M: {STEEL: 6.0, PARTS: 4.0},
	Blocks.LASER_L: {STEEL: 16.0, CRYSTAL: 10.0, TITANIUM: 4.0, PARTS: 8.0},
	Blocks.RAIL_L: {STEEL: 20.0, TITANIUM: 8.0, PARTS: 10.0},
	Blocks.TORPEDO_L: {STEEL: 14.0, IRIDIUM: 4.0, PARTS: 12.0},
	Blocks.SHIELD_M: {STEEL: 6.0, CRYSTAL: 8.0, PARTS: 4.0},
	Blocks.SHIELD_L: {STEEL: 16.0, CRYSTAL: 20.0, IRIDIUM: 4.0, PARTS: 10.0},
	Blocks.ARMOR_T: {STEEL: 2.0, TITANIUM: 1.0},
	# Stage 2(a) (docs/plan-hangar.md, track F): hangars. Drones themselves are free (D1).
	Blocks.HANGAR_S: {STEEL: 10.0, PARTS: 6.0},
	Blocks.HANGAR_M: {STEEL: 24.0, CRYSTAL: 4.0, PARTS: 12.0},
	# Outposts (docs/plan-sandbox-5-outposts.md): a large buy, it pays itself in ore.
	Blocks.MINING_RIG: {STEEL: 200.0, PARTS: 60.0, ELECTRONICS: 20.0},
}

## Build palette groups (tabs). The flat palettes below are their concatenation.
const STATION_GROUPS: Array[Dictionary] = [
	{"name": "Structure", "ids": [Blocks.S_HULL, Blocks.PLATE, Blocks.ARMOR, Blocks.GLASS, Blocks.ACCENT, Blocks.LIGHT, Blocks.ANCHOR]},
	{"name": "Modules", "ids": [Blocks.STORAGE, Blocks.REFINERY, Blocks.ASSEMBLER, Blocks.SHIPYARD, Blocks.FOUNDRY,
		Blocks.ELECTRONICS_FAB, Blocks.GREENHOUSE, Blocks.MUNITIONS_WORKS, Blocks.TRADE_PORT,
		Blocks.MINING_RIG]},
	{"name": "Weapons", "ids": [Blocks.TURRET, Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M, Blocks.PD_S,
		Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L]},
	{"name": "Defense", "ids": [Blocks.ARMOR_T, Blocks.SHIELD_M, Blocks.SHIELD_L, Blocks.HANGAR_S, Blocks.HANGAR_M]},
	{"name": "Decor", "ids": [Blocks.PIPE, Blocks.GIRDER, Blocks.PANEL, Blocks.ANTENNA, Blocks.BOOM, Blocks.NEON]},
]
const SHIP_GROUPS: Array[Dictionary] = [
	{"name": "Structure", "ids": [Blocks.HULL, Blocks.PLATE, Blocks.ARMOR, Blocks.GLASS, Blocks.ACCENT, Blocks.LIGHT]},
	{"name": "Modules", "ids": [Blocks.CARGO_M, Blocks.THRUSTER_M, Blocks.THRUSTER_L, Blocks.CARGO_L,
		Blocks.JUMP_DRIVE, Blocks.HANGAR_S, Blocks.HANGAR_M]},
	{"name": "Weapons", "ids": [Blocks.LASER_M, Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.PD_S, Blocks.TURRET,
		Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M, Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L]},
	{"name": "Defense", "ids": [Blocks.ARMOR_T, Blocks.SHIELD_M, Blocks.SHIELD_L]},
	{"name": "Decor", "ids": [Blocks.PIPE, Blocks.GIRDER, Blocks.PANEL, Blocks.ANTENNA, Blocks.BOOM, Blocks.NEON]},
]

## Blocks the station build palette offers, in palette order (the groups concatenated).
const STATION_PALETTE: Array[int] = [
	Blocks.S_HULL, Blocks.PLATE, Blocks.ARMOR, Blocks.GLASS, Blocks.ACCENT, Blocks.LIGHT, Blocks.ANCHOR,
	Blocks.STORAGE, Blocks.REFINERY, Blocks.ASSEMBLER, Blocks.SHIPYARD, Blocks.FOUNDRY, Blocks.ELECTRONICS_FAB,
	Blocks.GREENHOUSE, Blocks.MUNITIONS_WORKS, Blocks.TRADE_PORT, Blocks.MINING_RIG,
	Blocks.TURRET, Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M, Blocks.PD_S, Blocks.LASER_L, Blocks.RAIL_L,
	Blocks.TORPEDO_L, Blocks.ARMOR_T, Blocks.SHIELD_M, Blocks.SHIELD_L, Blocks.HANGAR_S, Blocks.HANGAR_M,
	Blocks.PIPE, Blocks.GIRDER, Blocks.PANEL, Blocks.ANTENNA, Blocks.BOOM, Blocks.NEON,
]
## Ship palette in order (the groups concatenated); which of them are open depends on the shipyard level
## (SHIP_UNLOCK).
const SHIP_PALETTE: Array[int] = [
	Blocks.HULL, Blocks.PLATE, Blocks.ARMOR, Blocks.GLASS, Blocks.ACCENT, Blocks.LIGHT,
	Blocks.CARGO_M, Blocks.THRUSTER_M, Blocks.THRUSTER_L, Blocks.CARGO_L, Blocks.JUMP_DRIVE, Blocks.HANGAR_S, Blocks.HANGAR_M,
	Blocks.LASER_M, Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.PD_S, Blocks.TURRET, Blocks.CANNON_M,
	Blocks.MISSILE_M, Blocks.FLAK_M, Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L,
	Blocks.ARMOR_T, Blocks.SHIELD_M, Blocks.SHIELD_L,
	Blocks.PIPE, Blocks.GIRDER, Blocks.PANEL, Blocks.ANTENNA, Blocks.BOOM, Blocks.NEON,
]
## Shipyard level at which a ship block becomes placeable.
const SHIP_UNLOCK := {
	Blocks.HULL: 1, Blocks.ACCENT: 1, Blocks.GLASS: 1, Blocks.CARGO: 1,
	Blocks.ARMOR: 2, Blocks.THRUSTER: 2, Blocks.LASER: 3, Blocks.TURRET: 4,
	Blocks.PLATE: 1, Blocks.LIGHT: 1, Blocks.PIPE: 1, Blocks.GIRDER: 1, Blocks.PANEL: 1, Blocks.ANTENNA: 1,
	Blocks.CARGO_M: 1, Blocks.THRUSTER_M: 2, Blocks.LASER_M: 3,
	Blocks.JUMP_DRIVE: 5, Blocks.CARGO_L: 3, Blocks.THRUSTER_L: 4, Blocks.BOOM: 1, Blocks.NEON: 1,
	# Combat 2: each equals the def's `unlock_level` (tests/test_combat_data.gd checks it).
	Blocks.CANNON_S: 1, Blocks.MISSILE_S: 3, Blocks.PD_S: 2, Blocks.CANNON_M: 4, Blocks.MISSILE_M: 4,
	Blocks.FLAK_M: 4, Blocks.LASER_L: 5, Blocks.RAIL_L: 5, Blocks.TORPEDO_L: 5,
	Blocks.SHIELD_M: 2, Blocks.SHIELD_L: 5, Blocks.ARMOR_T: 3,
	# Stage 2(a): hangars.
	Blocks.HANGAR_S: 3, Blocks.HANGAR_M: 4,
}
const SHIPYARD_MAX_LEVEL := 5
## Blocks a ship may have beyond its starting size, per shipyard level.
const SHIP_BLOCKS_PER_LEVEL := 150
## What it costs to raise the shipyard from level 1, 2, 3, 4 to the next one; it may be delivered in parts (`YardJobs`).
const SHIPYARD_COSTS: Array[Dictionary] = [
	{STEEL: 120.0, PARTS: 40.0},
	{STEEL: 300.0, PARTS: 80.0, TITANIUM: 60.0, ALLOY: 30.0},
	{STEEL: 600.0, ALLOY: 120.0, ELECTRONICS: 60.0},
	{STEEL: 1200.0, ALLOY: 300.0, ELECTRONICS: 160.0, IRIDIUM: 80.0},
]


## Cost to raise the shipyard from `level` to `level + 1`, {} where there is none.
static func shipyard_upgrade_cost(level: int) -> Dictionary:
	if level < 1 or level > SHIPYARD_COSTS.size():
		return {}
	return SHIPYARD_COSTS[level - 1].duplicate()

## Storage: base capacity per item plus this much per STORAGE block.
const STORAGE_BASE := 200.0
const STORAGE_PER_BLOCK := 50.0
## What the station holds at the start, so the player can build right away.
const START_STOCK := {STEEL: 600.0, CRYSTAL: 120.0, PARTS: 60.0}

# --- World 1: credits, prices, kits, repair (docs/plan-world-1.md, data model) ---
const START_CREDITS := 500
const KIT_MARKUP := 1.3
const REPAIR_CELL_FACTOR := 0.6
const REPAIR_HP_CR := 0.02
## Delivered at a damaged gate, times (1 + ring / 3).
const GATE_REPAIR_COST := {STEEL: 30.0, PARTS: 10.0}
## Credits per unit.
const BASE_PRICE := {IRON_ORE: 4.0, CRYSTAL_ORE: 9.0, TITANIUM_ORE: 22.0, IRIDIUM_ORE: 55.0,
	STEEL: 12.0, CRYSTAL: 25.0, PARTS: 60.0, TITANIUM: 60.0, IRIDIUM: 150.0,
	ALLOY: 115.0, ELECTRONICS: 170.0, SUPPLIES: 9.0, MUNITIONS: 28.0}
## Ring from which an item is common; further in towards the core it is cheaper (P4's ring factor).
const ORE_RING := {IRON_ORE: 0, CRYSTAL_ORE: 0, TITANIUM_ORE: 2, IRIDIUM_ORE: 4,
	STEEL: 0, CRYSTAL: 0, PARTS: 0, TITANIUM: 2, IRIDIUM: 4, ALLOY: 2, ELECTRONICS: 4, SUPPLIES: 0, MUNITIONS: 0}
## Modules that can be bought as a kit (a station storage item, not in ITEMS).
const KIT_ITEMS := {Blocks.TURRET: "kit_turret", Blocks.LASER_M: "kit_laser", Blocks.THRUSTER_M: "kit_thruster",
	Blocks.CARGO_M: "kit_cargo", Blocks.THRUSTER_L: "kit_thruster_l", Blocks.CARGO_L: "kit_cargo_l",
	Blocks.JUMP_DRIVE: "kit_jump",
	Blocks.CANNON_S: "kit_cannon_s", Blocks.MISSILE_S: "kit_missile_s", Blocks.PD_S: "kit_pd_s",
	Blocks.CANNON_M: "kit_cannon_m", Blocks.MISSILE_M: "kit_missile_m", Blocks.FLAK_M: "kit_flak_m",
	Blocks.LASER_L: "kit_laser_l", Blocks.RAIL_L: "kit_rail_l", Blocks.TORPEDO_L: "kit_torpedo_l",
	Blocks.SHIELD_M: "kit_shield_m", Blocks.SHIELD_L: "kit_shield_l"}
const KIT_NAME := {"kit_turret": "Turret kit", "kit_laser": "Laser kit", "kit_thruster": "Thruster kit",
	"kit_cargo": "Cargo kit", "kit_thruster_l": "Large thruster kit", "kit_cargo_l": "Large cargo kit",
	"kit_jump": "Jump drive kit",
	"kit_cannon_s": "Cannon kit", "kit_missile_s": "Missile pod kit", "kit_pd_s": "Point defense kit",
	"kit_cannon_m": "Heavy cannon kit", "kit_missile_m": "Missile launcher kit", "kit_flak_m": "Flak kit",
	"kit_laser_l": "Heavy laser kit", "kit_rail_l": "Railgun kit", "kit_torpedo_l": "Torpedo kit",
	"kit_shield_m": "Shield generator kit", "kit_shield_l": "Large shield generator kit"}


## The factory blocks, in `RECIPES` order (refinery, assembler, then the economy modules).
static func producers() -> Array[int]:
	var out: Array[int] = []
	for id: int in RECIPES:
		out.append(id)
	return out


## Recipes of a factory block ([] for a block that is no factory), `{in, out, time, keep?}` each.
static func recipes_of(block_id: int) -> Array:
	return RECIPES.get(block_id, []) as Array


## The recipe that makes `ref` (an item id): a copy of its `RECIPES` row plus `"block"` (the factory block id), the
## first one in `RECIPES` order; `{}` for an item no factory makes (ores, kits). Inputs and outputs are per batch.
static func recipe(ref: String) -> Dictionary:
	for id: int in RECIPES:
		for r: Dictionary in RECIPES[id] as Array:
			if (r["out"] as Dictionary).has(ref):
				var c := r.duplicate(true)
				c["block"] = id
				return c
	return {}


static func cost_of(block_id: int) -> Dictionary:
	return COST.get(block_id, {}) as Dictionary


static func buildable(block_id: int) -> bool:
	return COST.has(block_id)


## "2 Steel, 1 Parts" for the UI.
static func cost_text(cost: Dictionary) -> String:
	var parts: Array[String] = []
	for item: String in ITEMS:
		if cost.has(item):
			parts.append("%d %s" % [roundi(cost[item] as float), ITEM_NAME[item] as String])
	for item: String in cost:
		if Items.volume(item) > 0:  # materials and parts are not in ITEMS
			parts.append("%d %s" % [roundi(cost[item] as float), Items.name_of(item)])
	return ", ".join(parts)


## Credit value of a cost dictionary (item -> units) at base prices.
static func value_cr(cost: Dictionary) -> float:
	var total := 0.0
	for item: String in cost:
		total += (cost[item] as float) * (BASE_PRICE.get(item, 0.0) as float)
	return total


## Kit item of a module anchor, "" when the module has no kit.
static func kit_item(block_id: int) -> String:
	return KIT_ITEMS.get(block_id, "") as String


## Display name of anything that can lie in a hold (`Items.name_of`), else the id itself.
static func item_name(item: String) -> String:
	return Items.name_of(item)
