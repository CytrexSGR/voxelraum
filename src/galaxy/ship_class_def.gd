class_name ShipClassDef
extends Resource
## One ship class as data (data/world/ship_classes/<id>.tres), docs/plan-world-1.md decision 5.

@export var id := ""
@export var display_name := ""
@export var military := true
@export var length_min_m := 10.0
@export var length_max_m := 15.0
@export var voxel_size := 0.5
@export var npc_cells_max := 1200
## Shipyard level that allows it (0 = never for the player).
@export var player_level := 1
## Cells at the player's 0.5 m voxel.
@export var player_budget := 1500
## Mount slots the fitter fills.
@export var turrets := 0
@export var lasers := 0
@export var mining_lasers := 0
@export var thruster_units_min := 6
@export var cargo_units := 0
@export var jump_drive := false
## Hardpoint caps (docs/design-items.md 3.1): weapon blocks by socket size and shield generators a hull of this class
## may carry. Point defense counts as S, a flak as M.
@export var hp_s := 0
@export var hp_m := 0
@export var hp_l := 0
@export var shield_max := 0
## Lasers of a player's hull of this class that fire (`Ship.max_lasers`).
@export var laser_cap := 6
## "patrol" "raid" "escort" "guard" "ambush" "trade" "mining" "construct"
@export var sim_roles: PackedStringArray = []
@export var factions: PackedStringArray = []
## ShipGen shape family: "dart" "wedge" "brick" "spine" "slab" "hauler" "drill" "crane".
@export var hull_grammar := ""


## Middle of the length range, used to draw class boundaries.
func length_mid_m() -> float:
	return 0.5 * (length_min_m + length_max_m)
