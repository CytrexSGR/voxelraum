class_name InspectorContext
extends RefCounted
## What a page sees of its host: selection, the bodies of the scene, the game state (World host) and the status line.

signal selection_changed(body: VoxelBody)

var host := InspectorPages.HOST_STAGE
var shell: InspectorShell
var cam: InspectorCam
var stage: InspectorStage
var main: Main
var selection: VoxelBody


## Selects `body` (null deselects), refreshes the info panel and tells the listeners.
func select(body: VoxelBody) -> void:
	if body != null and not is_instance_valid(body):
		body = null
	if body == selection:
		return
	selection = body
	selection_changed.emit(body)
	if shell != null and is_instance_valid(shell):
		shell.refresh_info()


## Every body worth labelling and picking: stage = the children of `stage.bodies`; World = ships and stations of the
## current system, the home station, raiders and live battle ships; plus what the active page adds. Valid and unique.
func bodies() -> Array[VoxelBody]:
	var out: Array[VoxelBody] = []
	var seen := {}
	if host == InspectorPages.HOST_STAGE:
		if stage != null and is_instance_valid(stage) and stage.bodies != null:
			for c in stage.bodies.get_children():
				_take(out, seen, c as VoxelBody)
	elif main != null and is_instance_valid(main):
		if main.system != null and is_instance_valid(main.system):
			for c in main.system.get_children():
				var vb := c as VoxelBody
				if vb != null and vb != main.player:
					_take(out, seen, vb)
		if InspectorBoot.watching:
			_take(out, seen, main.player)
		if main.is_home() and main.station != null and is_instance_valid(main.station):
			_take(out, seen, main.station)
		if main.raid != null and is_instance_valid(main.raid):
			for r in main.raid.raiders():
				_take(out, seen, r)
		if main.live != null and is_instance_valid(main.live):
			for s in main.live.ships():
				_take(out, seen, s)
	if shell != null and is_instance_valid(shell) and shell.page != null:
		for e in shell.page.extra_bodies():
			_take(out, seen, e)
	return out


func state() -> GameState:
	return main.state if main != null and is_instance_valid(main) else null


func say(text: String) -> void:
	if shell != null and is_instance_valid(shell):
		shell.status(text)


static func _take(out: Array[VoxelBody], seen: Dictionary, b: VoxelBody) -> void:
	if b == null or not is_instance_valid(b) or b.is_queued_for_deletion() or not b.is_inside_tree():   # e.g. left behind in a jump
		return
	var id := b.get_instance_id()
	if seen.has(id):
		return
	seen[id] = true
	out.append(b)
