class_name Roles
## Visual roles: what a block looks like, separate from what it does (docs/plan-build-2.md, decision 3).
## `Blocks.ROLE[id]` maps a block id to a role; the renderer resolves (role x faction kit) to a tile.
## Sheet order = enum order: 6 rows x 4 columns per faction sheet, then the world sheet.

enum {
	HULL, PLATE, ARMOR, STATION_HULL,
	GLASS, ACCENT, LIGHT, CORE,
	THRUSTER, THRUSTER_RING, WEAPON, TURRET_SOCKET,
	CARGO, CARGO_SHELL, STORAGE, REFINERY,
	REF_BAND, FABRICATOR, SHIPYARD, MOUNT_METAL,
	PIPE, GIRDER, ANTENNA, PANEL,
	# world sheet (always from kit "world")
	ROCK, ROCK_ALT, IRON, CRYSTAL_ORE, SCORCHED, MOLTEN,
	# World 1 ores (slots 30, 31)
	TITANIUM_ORE, IRIDIUM_ORE,
}

## Roles on a faction sheet (rows 1-6).
const FACTION_ROLES := 24
const ROLE_COUNT := 32
## Fixed weapon accent (sRGB), the same for every faction.
const WARNING := Color(1.0, 0.76, 0.10)
## Glow colour comes from function, not from the tile (sRGB). Missing role = no functional glow.
const GLOW_COLOUR := {
	CORE: Color(1.0, 0.62, 0.18), THRUSTER: Color(0.60, 0.82, 1.0), THRUSTER_RING: Color(0.60, 0.82, 1.0),
	WEAPON: Color(1.0, 0.28, 0.14), TURRET_SOCKET: Color(1.0, 0.28, 0.14), CRYSTAL_ORE: Color(0.30, 0.95, 0.90),
	FABRICATOR: Color(0.30, 0.95, 0.90), REF_BAND: Color(1.0, 0.45, 0.12), MOLTEN: Color(1.0, 0.40, 0.10),
	IRIDIUM_ORE: Color(0.75, 0.55, 1.0),
}
## Decorative glow: uses the kit's emissive colour (or the paint colour).
const KIT_GLOW: Array[int] = [ACCENT, LIGHT, ANTENNA]
## Big-surface variant (replaces Blocks.TILE_ALT).
const ALT := {ROCK: ROCK_ALT}
## For tools and the style sheet.
const NAME: Array[String] = [
	"HULL", "PLATE", "ARMOR", "STATION_HULL", "GLASS", "ACCENT", "LIGHT", "CORE",
	"THRUSTER", "THRUSTER_RING", "WEAPON", "TURRET_SOCKET", "CARGO", "CARGO_SHELL", "STORAGE", "REFINERY",
	"REF_BAND", "FABRICATOR", "SHIPYARD", "MOUNT_METAL", "PIPE", "GIRDER", "ANTENNA", "PANEL",
	"ROCK", "ROCK_ALT", "IRON", "CRYSTAL_ORE", "SCORCHED", "MOLTEN", "TITANIUM_ORE", "IRIDIUM_ORE",
]
## Visual role names of the fleet import (docs/plan-world-1.md, decision 5): library cells carry these.
const ROLE_BY_NAME := {"hull": HULL, "armor": ARMOR, "accent": ACCENT, "glow": LIGHT, "window": GLASS}

## Factory status lamps (docs/plan-economy.md, Decision 8). Running takes the colour of the recipe (key = the module's
## main output item id, plain strings because `Economy` sits above this file), the other states one colour each (linear
## RGB for the lamp shader, so they read as light and not as paint).
const FACTORY_RUN_COL := {
	"stahl": Color(1.0, 0.45, 0.12), "bauteile": Color(0.30, 0.95, 0.90), "legierung": Color(1.0, 0.62, 0.18),
	"elektronik": Color(0.35, 0.65, 1.0), "vorraete": Color(0.45, 1.0, 0.35), "munition": Color(1.0, 0.85, 0.15),
}
const FACTORY_RUN_DEFAULT := Color(0.6, 0.9, 1.0)
const FACTORY_WAIT_COL := Color(1.0, 0.62, 0.05)
const FACTORY_FULL_COL := Color(0.25, 0.45, 1.0)
const FACTORY_OFF_COL := Color(0.03, 0.03, 0.035)
## Pulse rate of a running lamp in Hz (batch rhythm), 0 = steady.
const FACTORY_PULSE_HZ := 1.2
