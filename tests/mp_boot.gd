class_name MpBoot
extends RefCounted
## Boots main.tscn for multiplayer tests (docs/plan-mp-stage1.md, 3.1): title screen off, start state from
## `MpScenario`, `current_scene` set (test boots do not), saves pointed at a scratch dir.
## Run the test with XDG_DATA_HOME=<scratch>: the owner's save dir is never read or written.


static func boot(tree: SceneTree, seed_value := 1, scenario := "home", scratch := "") -> Main:
	StartScreen.shown = true
	Main.boot_state = MpScenario.new_state(seed_value, scenario)
	if scratch != "":
		SaveGame.dir_override = scratch
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	tree.root.add_child(m)
	tree.current_scene = m
	await tree.physics_frame
	await tree.physics_frame
	return m


static func free_main(m: Main) -> void:
	if m == null or not is_instance_valid(m):
		return
	var tree := m.get_tree()
	if tree.current_scene == m:
		tree.current_scene = null
	m.queue_free()
	await tree.process_frame
	await tree.process_frame
	Main.boot_state = null
	UiModal.reset()
