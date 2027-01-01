class_name GunsPlume
extends Node3D
## An engine plume (`BattleGuns.plume`). It burns along its own +Z; `power` 0..1 is the throttle. `BattleGuns` draws all of
## them in one go, so this node only holds the numbers.

var power := 1.0
## Nozzle radius and length at full power, metres (the node's scale applies on top).
var radius := 1.0
var length := 12.0
var colour := Color(0.3, 0.6, 1.0)
var seed_value := 0.0
var light: OmniLight3D = null
