class_name MeshSlots
## Mesh slot: a mount or prop mesh comes from a GLB if one is dropped in, else from a procedural
## placeholder builder (docs/plan-build-2.md, decision 2).
## Lookup: <DIR><kit.mesh_set>/<key>.glb, then <DIR><key>.glb, then the builder registered for `key`.
## GLB conventions: metres, +Y up, -Z = barrel forward, origin at the part's pivot, one mesh per part,
## <= 5k triangles. Materials in the GLB are ignored (the kit material is applied by surface name).
## Optional sidecar <key>.json {"scale": 1.0, "offset": [x, y, z]} fixes a GLB without code.

const DIR := "res://assets/meshes/"
## Tests: replaces DIR (with trailing slash) when not empty.
static var dir_override := ""

static var _builders: Dictionary = {}
static var _cache: Dictionary = {}


## `builder` is a Callable() -> Mesh producing the placeholder for `key`.
static func register(key: String, builder: Callable) -> void:
	_builders[key] = builder
	_forget(key)


## Removes a registered builder (tests register throwaway lambdas and must not leave them behind).
static func unregister(key: String) -> void:
	_builders.erase(key)
	_forget(key)


## Drops cached meshes (all of them, or those of one key).
static func clear_cache() -> void:
	_cache.clear()


static func _forget(key: String) -> void:
	for ck: String in _cache.keys():
		if ck.ends_with("|" + key):
			_cache.erase(ck)


## The mesh for `key` and `faction` (FactionKits.*); null when there is neither GLB nor builder.
static func get_mesh(key: String, faction: int) -> Mesh:
	var root := dir_override if dir_override != "" else DIR
	var set_name := FactionKits.get_kit(faction).mesh_set
	var ck := "%s|%s|%s" % [root, set_name, key]
	if _cache.has(ck):
		return _cache[ck] as Mesh
	var mesh: Mesh = null
	var candidates: Array[String] = []
	if set_name != "":
		candidates.append("%s%s/%s" % [root, set_name, key])
	candidates.append(root + key)
	for base_path in candidates:
		mesh = _load_glb(base_path + ".glb")
		if mesh != null:
			mesh = _apply_sidecar(mesh, base_path + ".json")
			break
	if mesh == null and _builders.has(key):
		mesh = (_builders[key] as Callable).call() as Mesh
	if mesh != null:
		_cache[ck] = mesh
	return mesh


## Role of a surface by its name: "glow" -> the mount's function role, "accent" -> ACCENT (hazard band; only the
## glow surface glows in the function colour), anything else -> MOUNT_METAL.
static func surface_role(mesh: Mesh, surface: int, function_role: int) -> int:
	var sname := ""
	if mesh is ArrayMesh:
		sname = (mesh as ArrayMesh).surface_get_name(surface).to_lower()
	if sname.contains("glow"):
		return function_role
	if sname.contains("accent"):
		return Roles.ACCENT
	return Roles.MOUNT_METAL


## True when surface `surface` of `mesh` is named "glow" (a GLB keeps the name of its material or mesh part).
static func surface_is_glow(mesh: Mesh, surface: int) -> bool:
	return mesh is ArrayMesh and (mesh as ArrayMesh).surface_get_name(surface).to_lower().contains("glow")


static func _load_glb(path: String) -> Mesh:
	var scene := load_scene(path)
	if scene == null:
		return null
	var mi := _first_mesh_instance(scene)
	var mesh: Mesh = null
	if mi != null and mi.mesh != null:
		mesh = mi.mesh
	scene.free()
	return mesh


## The scene of the GLB at `path`, imported or not; null when there is none. The caller frees it.
static func load_scene(path: String) -> Node:
	var scene: Node = null
	if path.begins_with("res://") and ResourceLoader.exists(path):
		var ps := load(path) as PackedScene
		if ps != null:
			scene = ps.instantiate()
	elif FileAccess.file_exists(path):
		var doc := GLTFDocument.new()
		var state := GLTFState.new()
		if doc.append_from_file(path, state) == OK:
			scene = doc.generate_scene(state)
	return scene


static func _first_mesh_instance(n: Node) -> MeshInstance3D:
	if n is MeshInstance3D:
		return n as MeshInstance3D
	for c in n.get_children():
		var r := _first_mesh_instance(c)
		if r != null:
			return r
	return null


static func _apply_sidecar(mesh: Mesh, path: String) -> Mesh:
	if not FileAccess.file_exists(path):
		return mesh
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not (parsed is Dictionary):
		push_warning("MeshSlots: bad sidecar " + path)
		return mesh
	var d: Dictionary = parsed
	var scale := 1.0
	var sv: Variant = d.get("scale", 1.0)
	if sv is int or sv is float:
		scale = sv
	var off := Vector3.ZERO
	var oa: Variant = d.get("offset", null)
	if oa is Array and (oa as Array).size() == 3:
		var a: Array = oa
		var comps: Array[float] = []
		for v: Variant in a:
			comps.append(v if (v is int or v is float) else 0.0)
		off = Vector3(comps[0], comps[1], comps[2])
	if scale == 1.0 and off == Vector3.ZERO:
		return mesh
	var out := ArrayMesh.new()
	for s in mesh.get_surface_count():
		var prim := Mesh.PRIMITIVE_TRIANGLES  # GLB parts are triangle meshes
		var arrays := mesh.surface_get_arrays(s)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		for i in verts.size():
			verts[i] = verts[i] * scale + off
		arrays[Mesh.ARRAY_VERTEX] = verts
		out.add_surface_from_arrays(prim, arrays)
		if mesh is ArrayMesh:
			out.surface_set_name(s, (mesh as ArrayMesh).surface_get_name(s))
	return out
