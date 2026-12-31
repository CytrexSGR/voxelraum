extends SceneTree
## Time to kill: the player holds the combat beam on a frozen pirate. Run:
## godot --audio-driver Dummy --headless --path . --script tests/test_combat.gd
## Prints COMBAT lines (time to kill, voxels per second, hull at times) and checks the window.

const DT := 1.0 / 60.0
const DIST := 90.0

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	# Optional overrides for tuning sweeps: -- --radius=1.0 --dps=160 --only=3
	var only := -1
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--radius="):
			Tuning.g().combat_radius = a.substr(9).to_float()
		elif a.begins_with("--dps="):
			Tuning.g().combat_dps = a.substr(6).to_float()
		elif a.begins_with("--only="):
			only = a.substr(7).to_int()
	if only >= 0:
		var one := await _kill_run("only %d" % only, only)
		print("ONLY ", one["ttk"], " ", one["hit_s"])
		quit()
		return
	var core := await _kill_run("core aim", 0)
	var com := await _kill_run("centre of mass aim", 1)
	var nose := await _kill_run("nose aim", 2)
	var sweep := await _kill_run("sweeping aim", 3)
	var lo := 5.0  # 2026-11-28: hp-based hull bar + break at 65 %: steady on-target aim breaks the rival in ~7 s; humans track at ~50-95 %, so 10-25 s in play
	var hi := 25.0
	_check("core aim kills", core["killed"] as bool and (core["ttk"] as float) <= hi, str(core))
	_check("sweeping aim (a player on target) kills within the window", sweep["killed"] as bool and (sweep["ttk"] as float) >= lo and (sweep["ttk"] as float) <= hi, str(sweep))
	_check("fixed centre aim still hurts (hull below 90% after 10 s)", (com["killed"] as bool) or ((com["hull"] as Dictionary).get(10, 100) as int) < 90, str(com))
	# Nose bound was lo: the thick beam now drills a fixed nose aim to death in ~7 s.
	_check("nose aim does not kill instantly", not (nose["killed"] as bool) or (nose["ttk"] as float) >= 5.0, str(nose))
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## aim_kind: 0 = core cell, 1 = centre of mass, 2 = nose (front tip).
func _kill_run(label: String, aim_kind: int) -> Dictionary:
	var player := Ship.new()
	_holder.add_child(player)
	player.setup_ship(Blueprints.player(), 0)
	player.global_position = Vector3.ZERO
	player.mode = Ship.Mode.COMBAT
	player.reset_physics_interpolation()
	var pirate := Ship.new()
	_holder.add_child(pirate)
	pirate.setup_ship(Blueprints.pirate(), 1)
	pirate.global_transform = Transform3D(Basis(Vector3.UP, PI), Vector3(0, 0, -DIST))
	pirate.can_sleep = false
	pirate.reset_physics_interpolation()
	await physics_frame
	var vox0 := pirate.grid.count
	var ttk := -1.0
	var hit_s := 0.0
	var marks := {}
	var n := int(70.0 / DT)
	player.cmd_fire = true
	for i in n:
		if not is_instance_valid(pirate) or not pirate.alive:
			ttk = float(i) * DT
			break
		var sweep := Vector3(sin(float(i) * DT * 5.0), cos(float(i) * DT * 3.7), 0.0) * 2.5
		match aim_kind:
			0:
				player.aim_point = pirate.cell_world(pirate.anchor) if pirate.anchor >= 0 else pirate.com_world()
			1:
				player.aim_point = pirate.com_world()
			3:
				player.aim_point = pirate.com_world() + sweep
			_:
				player.aim_point = pirate.to_global(Vector3(0, 0, -6.0))
		for bm in player.beams:
			if (bm["hit"] as bool) and _is_enemy_part(bm.get("target"), pirate):
				hit_s += DT
				break
		var t_i := int(float(i) * DT)
		if i % 60 == 0 and not marks.has(t_i):
			marks[t_i] = roundi(pirate.hull_fraction() * 100.0)
		await physics_frame
	var vox1 := pirate.grid.count if is_instance_valid(pirate) else 0
	var killed := ttk >= 0.0
	var res := {"killed": killed, "ttk": ttk if killed else 70.0, "hit_s": hit_s, "vox_s": float(vox0 - vox1) / maxf(hit_s, 0.01), "hull": marks}
	print("COMBAT %s killed=%s ttk=%.1fs hit_s=%.1f vox/s=%.1f vox=%d->%d hull%%@s=%s" % [label, str(killed), res["ttk"], hit_s, res["vox_s"], vox0, vox1, str(marks)])
	# Free the ships and every chunk they shed, so the next run starts in an empty space.
	for nn: Node in _holder.get_children():
		nn.queue_free()
	await physics_frame
	await physics_frame
	return res


func _short(marks: Dictionary) -> String:
	var parts: Array[String] = []
	for k: int in marks:
		if k % 5 == 0:
			parts.append("%ds=%d" % [k, marks[k] as int])
	return " ".join(parts)


## The pirate itself or a chunk that broke off it.
func _is_enemy_part(o: Variant, pirate: Ship) -> bool:
	if o == null or not is_instance_valid(o as Object):
		return false
	if o == pirate:
		return true
	var vb := o as VoxelBody
	return vb != null and vb.source_body == pirate
