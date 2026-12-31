class_name WeaponDef
extends Resource
## One weapon as data (data/combat/weapons/<id>.tres), docs/plan-combat-2.md decision 2. Stats live in the
## files; `Weapons.stat` adds the Tuning key and the faction flavour on top.

@export var id := ""
## Block enum identifier ("CANNON_M"), resolved with `Blocks.id_by_name`.
@export var block_name := ""
@export var display_name := ""
## "laser" "kinetic" "missile" "pd"
@export var family := ""
@export var size := "S"
## "manual" (ships: G1/G2; stations: auto) or "auto".
@export var control := "manual"
## 1 = guns, 2 = launchers.
@export var group := 1
## Damage.Type
@export var dtype := 0
## Per hit; beams per second.
@export var amount := 0.0
## "combat_dps" / "turret_dps": `amount` is read from Tuning.
@export var tuning_key := ""
## Shots per second (beams 0).
@export var rate := 0.0
@export var salvo := 1
@export var salvo_gap_s := 0.12
@export var reload_s := 0.0
@export var range_m := 450.0
## 0 = beam.
@export var speed := 0.0
@export var radius := 1.2
@export var beam_radius := 1.3
@export var pierce := 0.0
@export var impulse := 0.0
@export var spread_deg := 0.0
@export var prox_m := 0.0
@export var vs_ships := 1.0
@export var missile_hp := 0.0
@export var missile_accel := 0.0
@export var missile_turn_deg := 0.0
@export var lifetime_s := 0.0
@export var lock_s := 0.0
## "ships" "missiles" "fighters"
@export var targets: PackedStringArray = ["ships"]
@export var turn_deg := 540.0
@export var align_deg := 20.0
@export var mount_key := ""
## "beam" "tracer" "slug" "flak" "missile" "torpedo"
@export var visual := ""
@export var unlock_level := 1

## Set on the copy a fitted item makes (`Weapons.fitted`), 1 on a def from a file: what the item does to the numbers
## that come from Tuning instead of the fields.
var amount_mult := 1.0
var range_mult := 1.0
