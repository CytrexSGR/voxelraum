class_name InspectorPage
extends Node
## Base class of an inspector page. The shell instantiates the script, adds it as its own child, sets `ctx`, calls
## `build_ui` and then `enter`. Pages that must run while the tree is paused set `process_mode = PROCESS_MODE_ALWAYS`.

var ctx: InspectorContext


## Fill the left panel (a VBoxContainer inside a ScrollContainer, 400 px wide). Use the InspectorUi helpers.
func build_ui(_panel: VBoxContainer) -> void:
	pass


## Called after `build_ui`, once the host is ready (stage built / Main finished `_ready`). May await.
func enter() -> void:
	pass


## Called before the page is freed (page switch, exit, scene change). Free what you spawned that is not under ctx.stage.bodies.
func leave() -> void:
	pass


## Extra rows for the info panel when `body` is selected: [label, value] pairs.
func info_rows(_body: VoxelBody) -> Array[PackedStringArray]:
	var none: Array[PackedStringArray] = []
	return none


## Bodies this page wants labelled and pickable in addition to `ctx.bodies()`.
func extra_bodies() -> Array[VoxelBody]:
	var none: Array[VoxelBody] = []
	return none
