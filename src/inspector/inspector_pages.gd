class_name InspectorPages
extends RefCounted
## Registry of the inspector pages (docs/plan-day-inspector.md, "Registration"). A page registers by creating its script
## at the path below with `extends InspectorPage`; `available()` leaves out the ones whose file does not exist yet.

const HOST_STAGE := 0
const HOST_WORLD := 1


## Every page: {"id", "title", "path", "host"}.
static func all() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	_add(out, "showroom", "Showroom", "res://src/inspector/showroom/showroom_page.gd", HOST_STAGE)   # I1
	_add(out, "world", "World", "res://src/inspector/world/world_page.gd", HOST_WORLD)   # I2
	_add(out, "arena", "Arena", "res://src/inspector/arena/arena_page.gd", HOST_STAGE)   # I3
	_add(out, "agents", "Agents", "res://src/inspector/agents/agents_page.gd", HOST_WORLD)   # MP 1.11
	_add(out, "lab", "Lab", "res://src/inspector/lab/lab_page.gd", HOST_STAGE)   # economy lab, always listed (it forces econ on in its own world)
	if Tuning.g().econ_enabled: _add(out, "economy", "Economy", "res://src/inspector/economy/economy_page.gd", HOST_WORLD)   # E6, hidden with the economy off
	return out


## `all()` without the pages whose script does not exist.
static func available() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in all():
		if ResourceLoader.exists(e["path"] as String):
			out.append(e)
	return out


## The entry of page `id`, {} when unknown or missing.
static func get_entry(id: String) -> Dictionary:
	for e in available():
		if (e["id"] as String) == id:
			return e
	return {}


static func _add(out: Array[Dictionary], id: String, title: String, path: String, host: int) -> void:
	out.append({"id": id, "title": title, "path": path, "host": host})
