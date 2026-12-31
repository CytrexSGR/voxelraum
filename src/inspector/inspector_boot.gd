class_name InspectorBoot
extends RefCounted
## Entry, exit and scene switching of the inspector (docs/plan-day-inspector.md, InspectorBoot). The inspector never
## saves: F12 from a running game makes one normal autosave first, then works on an in-memory copy.

const STAGE_SCENE := "res://src/inspector/inspector_stage.tscn"
const MAIN_SCENE := "res://src/world/main.tscn"

## Page to open after the scene change.
static var page := ""
## The game to go back to (F12 entry), null when the inspector was opened from the start screen.
static var return_state: GameState = null
## The copy the World page shows.
static var world_state: GameState = null
## Page id -> Dictionary, survives scene changes. The key "_last" holds the id of the page that was open last.
static var page_args: Dictionary = {}
## Set by `open_from_game` when the autosave was blocked: the exit dialog shows it instead of the usual line.
static var entry_note := ""
## True while the inspector looks at the running game itself, because an agent flies the player's ship (`watch`): nothing is
## copied, saved or rebooted, so only the pages in `WATCH_PAGES` are offered.
static var watching := false
const WATCH_PAGES: Array[String] = ["agents"]
## The shell of the running host (set by `attach`).
static var shell: InspectorShell = null
## `Wingmen.auto_handover_seat` of the game left with F12: the reboot back makes new `Wingmen`, which would not know it.
static var _handover_seat := ""


## A page id that exists: `prefer` when it is available, else the first available one, else "".
static func pick_page(prefer: String) -> String:
	if InspectorPages.get_entry(prefer).size() > 0:
		return prefer
	var av := InspectorPages.available()
	return av[0]["id"] as String if not av.is_empty() else ""


static func open_from_start(tree: SceneTree) -> void:
	StartScreen.title_open = false
	tree.paused = false
	return_state = null
	entry_note = ""
	var last := page_args.get("_last", "showroom") as String
	page = pick_page(last)
	InspectorTime.reset()
	_go_page(tree, page, GameState.new_game(Main.DEFAULT_SEED))


static func open_from_game(m: Main) -> void:
	if m == null or not is_instance_valid(m):
		return
	if m.has_meta(StationMatch.LATCH):   # a match is not saved and not copied (docs/plan-match.md)
		_toast(m, "The inspector is not available in a match")
		return
	var wm := Wingmen.of(m)
	if wm != null and wm.driving_seat() != "":
		watch(m)   # a copy would not have the agent in it
		return
	if m.jump != null and m.jump.state != JumpController.State.IDLE:
		_toast(m, "The inspector cannot open during a jump")
		return
	_handover_seat = wm.auto_handover_seat if wm != null else ""
	# Before anything observer-related: the normal autosave of the running game.
	var reason := m.save.blocked_reason()
	if reason == "":
		m.save.autosave()
		entry_note = ""
	else:
		entry_note = "Not saved: " + reason + ". Quitting from here loses play since your last save."
		_toast(m, entry_note)
	var st := m.save.capture()
	if st == null:
		_toast(m, "The inspector cannot open: no game state")
		return
	return_state = SaveGame.clone_state(st)
	world_state = SaveGame.clone_state(st)
	page = pick_page("world")
	var tree := m.get_tree()
	tree.paused = false
	InspectorTime.reset()
	# Always the World host from F12, also while no World page is installed (the shell then shows its placeholder).
	open_world(tree, world_state)


## Looks on while an agent flies the player's ship: free camera and panels over the running game. The shell counts as a modal
## screen, so no key reaches the ship and nobody takes the helm from the agent by accident.
static func watch(m: Main) -> void:
	watching = true
	entry_note = ""
	page = "agents"
	m.set_watched(true)
	var sh := attach(m, InspectorPages.HOST_WORLD)
	sh.add_child(WatchCaption.new(m, sh.ctx))
	UiModal.open(sh)


## Back to the cockpit of the same game.
static func end_watch(m: Main) -> void:
	watching = false
	InspectorTime.reset()
	if shell != null and is_instance_valid(shell):
		shell.frees_mouse_on_exit = false
		UiModal.close(shell)
		var ctx := shell.ctx
		ctx.cam.queue_free()
		if shell.lines != null:
			shell.lines.queue_free()
		shell.queue_free()
	m.set_watched(false)


## Opens page `id` (any host) on a fresh scene.
static func open_page(tree: SceneTree, page_id: String) -> void:
	page = page_id
	_go_page(tree, page_id, world_state if world_state != null else GameState.new_game(Main.DEFAULT_SEED))


static func _go_page(tree: SceneTree, page_id: String, st: GameState) -> void:
	var e := InspectorPages.get_entry(page_id)
	if not e.is_empty() and (e["host"] as int) == InspectorPages.HOST_WORLD:
		open_world(tree, st)
	else:
		Main.observer = false
		tree.change_scene_to_file(STAGE_SCENE)


## Reboots Main as an observer on a copy of `st`; `system_id` >= 0 puts the camera into that system.
static func open_world(tree: SceneTree, st: GameState, system_id := -1) -> void:
	Main.observer = true
	Main.boot_state = SaveGame.clone_state(st)
	if system_id >= 0:
		Main.boot_state.current_system = system_id
	world_state = st
	tree.paused = false
	tree.change_scene_to_file(MAIN_SCENE)


## Back into the game that was snapshotted at F12 (same fidelity as a quick save followed by a quick load).
static func exit_to_game(tree: SceneTree) -> void:
	Main.observer = false
	Main.boot_state = return_state
	InspectorTime.reset()
	return_state = null
	entry_note = ""
	if _handover_seat != "" and not tree.node_added.is_connected(_give_handover_back):
		tree.node_added.connect(_give_handover_back)
	tree.change_scene_to_file(MAIN_SCENE)


## The first `Wingmen` of the rebooted game gets the host's handover seat.
static func _give_handover_back(n: Node) -> void:
	var wm := n as Wingmen
	if wm == null:
		return
	wm.auto_handover_seat = _handover_seat
	_handover_seat = ""
	(Engine.get_main_loop() as SceneTree).node_added.disconnect(_give_handover_back)


static func exit_to_start(tree: SceneTree) -> void:
	Main.observer = false
	StartScreen.shown = false
	Main.boot_state = null
	return_state = null
	entry_note = ""
	_handover_seat = ""   # the game it belonged to is left
	if tree.node_added.is_connected(_give_handover_back):
		tree.node_added.disconnect(_give_handover_back)
	InspectorTime.reset()
	tree.change_scene_to_file(MAIN_SCENE)


## Adds tick counter, context, camera and shell to a host and opens `page`.
static func attach(host_root: Node, host: int) -> InspectorShell:
	InspectorTime.attach(host_root)
	var ctx := InspectorContext.new()
	ctx.host = host
	if host == InspectorPages.HOST_WORLD:
		ctx.main = host_root as Main
	else:
		ctx.stage = host_root as InspectorStage
	var cam := InspectorCam.new()
	cam.name = "InspectorCam"
	host_root.add_child(cam)
	cam.current = true
	ctx.cam = cam
	var sh := InspectorShell.new()
	sh.name = "InspectorShell"
	sh.ctx = ctx
	ctx.shell = sh
	host_root.add_child(sh)
	shell = sh
	# The page starts once the host finished its own `_ready` (Main builds on after `attach`).
	var want := page
	var entry := InspectorPages.get_entry(want)
	if entry.is_empty() or (entry["host"] as int) != host:
		want = ""
		for e in InspectorPages.available():
			if (e["host"] as int) == host:
				want = e["id"] as String
				break
	sh.begin.call_deferred(want)
	return sh


static func _toast(m: Main, text: String) -> void:
	if m.events != null and is_instance_valid(m.events):
		m.events.notify.emit(text, WorldEvents.Level.WARN, "")
