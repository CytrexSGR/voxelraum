class_name UiModal
## Stack of open modal screens (galaxy map, station menu, ...). While any is open the mouse is visible
## and the ship controller is disabled; Esc closes the top one (each modal handles `pause` itself).

static var ctrl: PlayerController
## Called when a page really opens (the pick sound).
static var opened: Callable
static var _stack: Array[Node] = []
## Mouse mode before the first modal opened (build mode keeps the mouse visible; restored on the last close).
static var _prev_mouse := Input.MOUSE_MODE_CAPTURED


## Opens `n` as the top modal. The first open frees the mouse and zeroes the ship commands.
static func open(n: Node) -> void:
	_prune()
	if n == null or _stack.has(n):
		return
	var first := _stack.is_empty()
	_stack.append(n)
	if opened.is_valid():
		opened.call()
	if first:
		_prev_mouse = Input.mouse_mode
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		if ctrl != null and is_instance_valid(ctrl):
			ctrl.set_locked(true)


## Closes `n`. The last close restores the mouse mode from before and restores the controller.
static func close(n: Node) -> void:
	var was := _stack.size()
	_stack.erase(n)
	_prune()
	if was > 0 and _stack.is_empty():
		_release()


## True while a text field (LineEdit, TextEdit, SpinBox entry) of `n`'s viewport has the keyboard: game hotkeys, whether they
## arrive as events or are polled (`Input.is_action_just_pressed`), must not act then (letters typed into a name field are text).
static func typing(n: Node) -> bool:
	if n == null or not n.is_inside_tree():
		return false
	var f := n.get_viewport().gui_get_focus_owner()
	if f == null:
		return false
	return f is LineEdit or f is TextEdit or (f.get_parent() is SpinBox)


static func is_open() -> bool:
	_prune()
	return not _stack.is_empty()


## The topmost modal, null when none is open.
static func top() -> Node:
	_prune()
	return _stack.back() if not _stack.is_empty() else null


## Forgets every modal (scene reload, tests) and restores the controller.
static func reset() -> void:
	var had := not _stack.is_empty()
	_stack.clear()
	if had:
		_release()


static func _release() -> void:
	if ctrl != null and is_instance_valid(ctrl):
		ctrl.set_locked(false)
	Input.mouse_mode = _prev_mouse


static func _prune() -> void:
	var i := _stack.size() - 1
	while i >= 0:
		if not is_instance_valid(_stack[i]):
			_stack.remove_at(i)
		i -= 1
