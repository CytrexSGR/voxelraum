class_name ShieldDef
extends Resource
## One shield generator as data (data/combat/shields/<id>.tres), docs/plan-combat-2.md decision 2.

@export var id := ""
## Block enum identifier ("SHIELD_M").
@export var block_name := ""
@export var display_name := ""
## Hit points the bubble absorbs.
@export var capacity := 0.0
## Hit points regained per second once the recharge delay has passed.
@export var regen := 0.0
## Seconds without a hit before regeneration starts.
@export var delay_s := 5.0
## Seconds the bubble stays down after it collapsed.
@export var collapse_s := 8.0
@export var unlock_level := 1
