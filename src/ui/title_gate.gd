## Runs while the tree is paused (the title screen pauses it), where the owner's own _process does not,
## and keeps the owner hidden behind the title screen.
class_name TitleGate
extends Node

var target: CanvasItem
var show_after := false  ## true: also show the target once the title is gone (the HUD; the panel decides itself)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS


func _process(_d: float) -> void:
	if not is_instance_valid(target):
		return
	if StartScreen.title_open:
		target.visible = false
	elif show_after:
		target.visible = true
