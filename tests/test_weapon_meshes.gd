extends SceneTree
## Weapon mesh rules (Combat 2, K5): every weapon key has a base and a barrel with named surfaces, <= 2k triangles,
## the warning accent on the base, the barrel tip where `Modules.muzzle` says, an emitter, and projectile and
## missile meshes. Run: godot --audio-driver Dummy --headless --path . --script tests/test_weapon_meshes.gd

const TRI_MAX := 2000
## Weapon block per mount key, to compare the barrel tip with the muzzle of the block.
const BLOCK_OF := {"cannon_s": Blocks.CANNON_S, "missile_s": Blocks.MISSILE_S, "pd_s": Blocks.PD_S,
	"cannon_m": Blocks.CANNON_M, "missile_m": Blocks.MISSILE_M, "flak_m": Blocks.FLAK_M,
	"laser_l": Blocks.LASER_L, "rail_l": Blocks.RAIL_L, "torpedo_l": Blocks.TORPEDO_L}

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()
	print("failed: ", _failed)
	quit(_failed)


static func _tris(m: Mesh) -> int:
	var n := 0
	for s in m.get_surface_count():
		n += (m.surface_get_arrays(s)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
	return n


static func _surfaces(m: Mesh) -> PackedStringArray:
	var out := PackedStringArray()
	for s in m.get_surface_count():
		out.append((m as ArrayMesh).surface_get_name(s))
	return out


func _run() -> void:
	MountMeshes.ensure_registered()
	var kit := FactionKits.PLAYER
	var worst := 0
	for key: String in MountMeshes.COMBAT_KEYS:
		var base := MeshSlots.get_mesh(key + "_base", kit)
		var barrel := MeshSlots.get_mesh(key + "_barrel", kit)
		_check(key + ": base and barrel exist", base != null and barrel != null)
		if base == null or barrel == null:
			continue
		var tris := _tris(base) + _tris(barrel)
		worst = maxi(worst, tris)
		_check("%s: <= %d triangles (%d)" % [key, TRI_MAX, tris], tris <= TRI_MAX)
		var bs := _surfaces(base)
		_check(key + ": base has the warning accent surface", bs.has("accent") and bs.has("metal"), str(bs))
		var ok_names := true
		for m: Mesh in [base, barrel]:
			for sn in _surfaces(m):
				if not ["metal", "accent", "glow"].has(sn):
					ok_names = false
		_check(key + ": only metal/accent/glow surfaces", ok_names)
		# Barrel tip: the lowest z of the barrel is the muzzle (Modules.muzzle gives its distance, in voxels).
		var id: int = BLOCK_OF[key]
		var want := Modules.muzzle(id, 0).z * (MountSystem.DESIGN_VS[key] as float)   # metres, negative
		var minz := 0.0
		var base_top := 0.0
		for s in barrel.get_surface_count():
			for v in (barrel.surface_get_arrays(s)[Mesh.ARRAY_VERTEX] as PackedVector3Array):
				minz = minf(minz, v.z)
		for s in base.get_surface_count():
			for v in (base.surface_get_arrays(s)[Mesh.ARRAY_VERTEX] as PackedVector3Array):
				base_top = maxf(base_top, v.y)
		_check("%s: barrel tip %.3f m within 5%% of the muzzle %.3f m" % [key, minz, want], absf(minz - want) <= 0.05 * absf(want))
		var pv := Modules.mount_pivots(id)
		var pivot_y := (pv[1] as Vector3).y * (MountSystem.DESIGN_VS[key] as float)
		_check("%s: base rises to the barrel pivot (%.2f vs %.2f m)" % [key, base_top, pivot_y], base_top >= pivot_y * 0.9 and base_top <= pivot_y * 2.4)
		# The base stays inside its socket: no vertex further out than the socket half-width plus 25 %.
		var half := 0.0
		for s in base.get_surface_count():
			for v in (base.surface_get_arrays(s)[Mesh.ARRAY_VERTEX] as PackedVector3Array):
				half = maxf(half, maxf(absf(v.x), absf(v.z)))
		var cells := 5.0 if key.ends_with("_l") else (3.0 if key.ends_with("_m") else 1.0)
		var socket := 0.5 * cells * (MountSystem.DESIGN_VS[key] as float)
		_check("%s: footprint %.2f m inside socket half-width %.2f m +25%%" % [key, half, socket], half <= socket * 1.25)
	print("WEAPON_TRIS worst ", worst)
	# Existing laser and turret keep their meshes; the emitter is richer than the C0 fallback.
	for key: String in ["turret_base", "turret_barrel", "laser_base", "laser_barrel", "shield_emitter"]:
		_check(key + " exists", MeshSlots.get_mesh(key, kit) != null)
	var em := MeshSlots.get_mesh("shield_emitter", kit)
	_check("shield emitter has glow and accent", _surfaces(em).has("glow") and _surfaces(em).has("accent"))
	for key: String in MountMeshes.PROJECTILE_KEYS:
		var m := MeshSlots.get_mesh(key, kit)
		_check("projectile mesh " + key, m != null and m.get_surface_count() > 0 and _surfaces(m).has("glow") and _tris(m) <= 400, key)
	# Glow rows: every weapon key has a function role, S/M/L share DESIGN_VS rows.
	for key: String in MountMeshes.COMBAT_KEYS:
		_check(key + ": mount rows (DESIGN_VS, PARTS, FUNCTION_ROLE)", MountSystem.DESIGN_VS.has(key) and MountSystem.PARTS.has(key) and MountSystem.FUNCTION_ROLE.has(key))
