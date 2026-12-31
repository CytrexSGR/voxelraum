class_name Autoplay
extends Node
## Scripted run for off-screen checks. Counts physics ticks (60 per game second), drives the
## player through PlayerController.auto, saves screenshots and prints one summary line.

const HARD_CAP := 12000
const FIGHT_TICKS := 4500
const APPROACH_MAX := 1000
const MINE_MAX := 3600
const WARN_SHOT_DELAY := 40
const SETTLE_TICKS := 150
const SURFACE_STOP := 70.0

enum Phase { APPROACH, MINE, TURN, FIGHT, END }

var main: Main
var out_dir := ""

var _phase := Phase.APPROACH
var _tick := 0
var _phase_tick := 0
var _delta_sum := 0.0
var _delta_n := 0
var _shots := 0
var _done_shots := {}
var _end_tick := -1
var _finished := false
var _fight_start := -1
var _closeup_busy := false
var _last_pirate_pos := Vector3.ZERO
var _warn_tick := -1
var _kill_tick := -1
var _fight_vox0 := 0
var _fight_vox_last := 0
var _hit_ticks := 0
var _hit_vox_start := 0


func _ready() -> void:
	AudioServer.set_bus_mute(0, true)
	DirAccess.make_dir_recursive_absolute(out_dir)
	PerfProbe.phase = Phase.keys()[_phase]


func _process(delta: float) -> void:
	_delta_sum += delta
	_delta_n += 1


func _physics_process(_delta: float) -> void:
	if _finished:
		return
	_tick += 1
	_phase_tick += 1
	var ctrl: PlayerController = main.ctrl
	var player: Ship = main.player
	var pirate: Ship = main.pirate if is_instance_valid(main.pirate) else null
	if not is_instance_valid(ctrl) or not is_instance_valid(player):
		_finish()
		return
	var auto := {
		"thrust": Vector3.ZERO, "turn": Vector2.ZERO, "roll": 0.0,
		"fire": false, "boost": false, "brake": false,
	}
	var asteroid_c: Vector3 = main.big_asteroid.global_position
	var pirate_valid := is_instance_valid(pirate) and pirate.alive
	var pirate_pos := pirate.global_position if is_instance_valid(pirate) else Vector3.ZERO
	if pirate_valid:
		_last_pirate_pos = pirate.com_world()

	if _tick == 90:
		_shot("start")

	match _phase:
		Phase.APPROACH:
			var d := player.global_position.distance_to(asteroid_c) - float(Main.BIG_RADIUS)
			auto["aim_at"] = asteroid_c
			if d > SURFACE_STOP + 8.0:
				auto["thrust"] = Vector3(0, 0, clampf((d - SURFACE_STOP) / 200.0, 0.1, 1.0))
			else:
				auto["brake"] = true
			if d < 130.0:
				_shot("approach")
			if (d <= SURFACE_STOP + 12.0 and player.speed() < 6.0) or _phase_tick > APPROACH_MAX:
				_next(Phase.MINE)
		Phase.MINE:
			# Sweep the beam over the rock so it keeps finding fresh voxels.
			var t := _phase_tick / 60.0
			auto["aim_at"] = asteroid_c + Vector3(sin(t * 1.3) * 9.0, cos(t * 1.1) * 7.0, 0.0)
			auto["fire"] = true
			auto["brake"] = player.speed() > 3.0
			if _phase_tick == 90:
				_shot("mining")
			if _phase_tick == 200:
				main.cam.toggle()
			if _phase_tick == 280:
				_shot("first_person")
			# The pirate is announced by the ore in the hold; keep mining until it has arrived.
			if _warn_tick < 0 and main.pirate_phase != Main.PiratePhase.WAITING:
				_warn_tick = _tick
			if _warn_tick >= 0 and _tick - _warn_tick == WARN_SHOT_DELAY:
				_shot("pirate_warning")
			if pirate != null or _phase_tick >= MINE_MAX:
				player.toggle_mode()
				_next(Phase.TURN)
		Phase.TURN:
			auto["aim_at"] = pirate_pos if pirate != null else main.pirate_spawn_pos
			auto["brake"] = player.speed() > 3.0
			if _phase_tick == 90:
				_shot("combat_mode")
			if _phase_tick >= SETTLE_TICKS:
				_next(Phase.FIGHT)
				_fight_start = _tick
				if pirate != null:
					_fight_vox0 = pirate.grid.count
					_fight_vox_last = _fight_vox0
		Phase.FIGHT:
			var fight_t := (_tick - _fight_start) / 60.0
			if is_instance_valid(pirate):
				_fight_vox_last = pirate.grid.count
				var on_pirate := false
				for bm in player.beams:
					var tv: Variant = bm.get("target")
					var tb: VoxelBody = tv as VoxelBody if (tv != null and is_instance_valid(tv)) else null
					if bm["hit"] and tb != null and (tb == pirate or tb.source_body == pirate):
						on_pirate = true
				if on_pirate:
					_hit_ticks += 1
					if _hit_ticks == 40:
						_shot_once("beam_on_pirate")
					if _hit_ticks == 120:
						_closeup_once("impact_closeup", pirate.com_world())
					if _hit_ticks == 300:
						_shot_once("beam_on_pirate_2")
					if _hit_ticks == 700:
						_shot_once("beam_on_pirate_3")
			if _kill_tick < 0 and not pirate_valid:
				_kill_tick = _tick
			if not player.alive or not pirate_valid:
				if _end_tick < 0:
					_end_tick = _tick
				if _tick - _end_tick == 20 and _last_pirate_pos != Vector3.ZERO:
					_closeup_once("wreck", _last_pirate_pos)
				auto["brake"] = true
				if _tick - _end_tick > 150:
					_next(Phase.END)
			else:
				var to := pirate_pos - player.global_position
				var dist := to.length()
				var want := 110.0 if fight_t < 35.0 else 55.0
				auto["aim_at"] = pirate.cell_world(pirate.anchor) if pirate.anchor >= 0 and pirate.grid.cells[pirate.anchor] != 0 else pirate.com_world()
				var ang := rad_to_deg(player.forward().angle_to(to))
				auto["fire"] = ang < 6.0 and dist < Tuning.g().combat_range
				if dist > want + 25.0:
					auto["thrust"] = Vector3(0, 0, clampf((dist - want) / 150.0, 0.2, 1.0))
					auto["boost"] = dist > 260.0
				elif dist < want - 25.0:
					auto["thrust"] = Vector3(0, 0, -0.5)
				# Weave sideways a little so the pirate does not get a free line.
				auto["thrust"].x = sin(fight_t * 0.9) * 0.5
				if _tick % 120 == 0:
					var hits := 0
					for bm in player.beams:
						if bm["hit"]:
							hits += 1
					print("AUTOPLAY_TRACE t=%.0f dist=%.0f ang=%.1f fire=%s beams=%d hits=%d p_hull=%d e_hull=%d spd=%.0f" % [fight_t, dist, ang, str(auto["fire"]), player.beams.size(), hits, roundi(player.hull_fraction() * 100.0), roundi(pirate.hull_fraction() * 100.0), player.speed()])
				if dist < 300.0 and ang < 25.0:
					_shot_once("pirate_in_view")
				if pirate.hull_fraction() < 0.9:
					_closeup_once("pirate_damage", pirate.com_world())
				var k := int(fight_t / 12.0)
				if fight_t > 3.0 and k >= 1 and k <= 5:
					_shot_once("fight_%d" % k)
			if _tick - _fight_start >= FIGHT_TICKS:
				_next(Phase.END)
		Phase.END:
			ctrl.auto = {"brake": true, "thrust": Vector3.ZERO, "turn": Vector2.ZERO, "roll": 0.0}
			_finish()
			return
	ctrl.auto = auto
	if _tick >= HARD_CAP:
		_finish()


func _next(p: int) -> void:
	_phase = p
	PerfProbe.phase = Phase.keys()[p]
	_phase_tick = 0


## Extra screenshot from a temporary camera 30 m from `target` on the sun-lit side.
func _closeup_once(shot_name: String, target: Vector3) -> void:
	if _done_shots.has(shot_name) or _closeup_busy:
		return
	_closeup_busy = true
	var lit: Vector3 = -(main.sun as DirectionalLight3D).global_transform.basis.z
	lit = -Vector3(lit.x, 0.0, lit.z).normalized()
	var c := Camera3D.new()
	c.fov = 50.0
	main.add_child(c)
	c.global_position = target + lit * 30.0 + Vector3.UP * 8.0
	c.look_at(target, Vector3.UP)
	c.current = true
	await get_tree().process_frame
	await get_tree().process_frame
	await _shot(shot_name)
	c.queue_free()
	if is_instance_valid(main.cam):
		main.cam.current = true
	_closeup_busy = false


func _shot_once(shot_name: String) -> void:
	if not _done_shots.has(shot_name):
		_shot(shot_name)


func _shot(shot_name: String) -> void:
	if _done_shots.has(shot_name):
		return
	_done_shots[shot_name] = true
	_shots += 1
	var idx := _shots
	var path := "%s/%02d_%s.png" % [out_dir, idx, shot_name]
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.save_png(path)
	PerfProbe.mark = shot_name
	print("AUTOPLAY_MARK ", shot_name)


func _finish() -> void:
	if _finished:
		return
	_finished = true
	# Wait for pending screenshot coroutines, then take the end state.
	_shots += 1
	var path := "%s/%02d_end.png" % [out_dir, _shots]
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(path)
	PerfProbe.mark = "end"
	print("AUTOPLAY_MARK end")
	var p: Ship = main.player if is_instance_valid(main.player) else null
	var e: Ship = main.pirate if is_instance_valid(main.pirate) else null
	var p_ok := is_instance_valid(p)
	var e_ok := is_instance_valid(e)
	var cargo := p.cargo_used() if p_ok else 0.0
	if _fight_start >= 0:
		var end_t := _kill_tick if _kill_tick >= 0 else _tick
		var removed := _fight_vox0 - _fight_vox_last
		var hit_s := float(_hit_ticks) / 60.0
		print("AUTOPLAY_COMBAT killed=%s ttk_s=%.1f beam_on_pirate_s=%.1f voxels_removed=%d of %d vox_per_s_on_target=%.1f player_hull=%d%%" % [
			str(_kill_tick >= 0), float(end_t - _fight_start) / 60.0, hit_s, removed, _fight_vox0,
			float(removed) / maxf(hit_s, 0.01), roundi(p.hull_fraction() * 100.0) if p_ok and p.alive else 0])
	print("AUTOPLAY ticks=%d avg_delta=%.4f player_hull=%d%% pirate_hull=%d%% pirate_alive=%s cargo=%.1f debris=%d shots=%d" % [
		_tick,
		_delta_sum / maxf(_delta_n, 1),
		roundi(p.hull_fraction() * 100.0) if p_ok and p.alive else 0,
		roundi(e.hull_fraction() * 100.0) if e_ok and e.alive else 0,
		str(e_ok and e.alive),
		cargo,
		main.debris_count(),
		_shots,
	])
	if PerfProbe.active and PerfProbe.inst != null:
		PerfProbe.inst.finish(out_dir)
	get_tree().quit()
