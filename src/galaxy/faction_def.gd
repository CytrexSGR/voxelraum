class_name FactionDef
extends Resource
## One faction as data (data/world/factions/<id>.tres). `id` is the save key and never changes once shipped.

@export var id := ""
@export var display_name := ""
@export_multiline var description := ""
@export var kit: FactionKit
@export var map_colour := Color()
@export var home_ring := 2
@export var scattered := false
@export var hostile := false
@export var start_reputation := 0
## NpcStation.Kind values.
@export var station_kinds: Array[int] = []
## "clear" "haul" "deliver" "ship_order" "scan" "showcase" "repair_gate"
@export var mission_kinds: PackedStringArray = []
@export var deliver_items: PackedStringArray = []
## Classes it fields (mirror of ShipClassDef.factions, checked by test).
@export var ship_classes: PackedStringArray = []
## Reputation needed to pass the lanes it locks.
@export var gate_lock_rep := 0
## Rows {"rep": int, "kind": "kit"|"blueprint"|"block"|"paint"|"later", "ref": String, "price": int}.
@export var unlocks: Array[Dictionary] = []
## res://data/world/blueprints/<id>/
@export var blueprint_dir := ""

# --- faction simulation (docs/plan-faction-sim.md, Data model; rows tuned by F7) ---
## "territorial" | "scattered" | "raider".
@export var sim_role := "territorial"
## Other faction id -> start relation -100..100 (a pair starts at the mean of both files, missing = 0).
@export var relations: Dictionary = {}
## Class id -> count at game start.
@export var start_fleet: Dictionary = {}
## Max fleet power.
@export var fleet_cap := 40.0
## Military classes it sends on attacks (subset of `ship_classes`).
@export var attack_classes: PackedStringArray = []
## 0..1: share of the strike pool it commits per attack.
@export var aggression := 0.5
## Share of the fleet kept as garrisons.
@export var defend_share := 0.5
## Character of the faction's head (docs/plan-heads.md), English, part of the model's system prompt.
@export_multiline var head_creed := ""
@export var income_mult := 1.0

# --- economy (docs/plan-economy.md, Decision 2) ---
## Specialist lines, run at 2x the generalist rate (`data/world/econ/roles.json` names the tokens: "alloy",
## "electronics", "munitions", "salvage", "yard_x2", "gallery_supplies", "gallery_electronics").
@export var econ_roles := PackedStringArray()
