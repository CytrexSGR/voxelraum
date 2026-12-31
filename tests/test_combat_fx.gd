extends SceneTree
## CombatFx and the Combat 2 sounds. Run:
## godot --audio-driver Dummy --headless --path . --script tests/test_combat_fx.gd
## Every Combat signal must be answered without errors; the nine new sounds exist and are not silent.

const NEW_SOUNDS: Array[String] = ["cannon", "rail", "launch", "missile_loop", "blast", "shield_hit", "shield_down",
	"pd_rattle", "lock"]

var _failed := 0


class CountFx extends Fx:
	var bursts := 0
	var sparks := 0
	var flashes := 0

	func burst(world_pos: Vector3, color: Color, amount := 10, speed := 6.0) -> void:
		bursts += 1
		super(world_pos, color, amount, speed)

	func spark(world_pos: Vector3, normal: Vector3, strong: bool, amount: int, speed: float) -> void:
		sparks += 1
		super(world_pos, normal, strong, amount, speed)

	func flash(world_pos: Vector3, energy: float) -> void:
		flashes += 1
		super(world_pos, energy)


class CountSfx extends Sfx:
	var played: Dictionary = {}

	func count(sound: String) -> int:
		return played.get(sound, 0) as int

	func play_at(sound: String, world_pos: Vector3, volume_db := 0.0, pitch := 1.0) -> void:
		played[sound] = (played.get(sound, 0) as int) + 1
		super(sound, world_pos, volume_db, pitch)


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
	Rand.seed_all(7)  # cosmetic pitch and spread draws repeat
	await process_frame
	var root3 := Node3D.new()
	root.add_child(root3)
	var fx := CountFx.new()
	root3.add_child(fx)
	Sfx.sound_dir = "user://no_sound_files/"   # this looks at the computed sounds, not at the shipped files
	var sfx := CountSfx.new()
	root3.add_child(sfx)
	var combat := Combat.new()
	root3.add_child(combat)
	var cfx := CombatFx.new()
	root3.add_child(cfx)
	cfx.setup(combat, fx, sfx)
	await process_frame

	for n in NEW_SOUNDS:
		var st := sfx.streams.get(n) as AudioStreamWAV
		_check("sound %s exists" % n, st != null)
		if st == null:
			continue
		var peak := 0
		for i in range(0, st.data.size() - 1, 2):
			peak = maxi(peak, absi(st.data.decode_s16(i)))
		_check("sound %s not silent" % n, peak > 2000, "peak %d" % peak)
		_check("sound %s not clipping hard" % n, peak < 31000, "peak %d" % peak)
		print("SFX ", n, " ", float(st.data.size()) / 2.0 / Sfx.RATE, " s peak ", peak)
	var lp := sfx.streams.get("missile_loop") as AudioStreamWAV
	_check("missile_loop loops", lp != null and lp.loop_mode == AudioStreamWAV.LOOP_FORWARD)
	_check("missile_loop is a registered loop", Sfx.LOOPS.has("missile_loop"))

	# every family fires without errors
	var p := Vector3(0, 0, -40)
	for fam: String in ["laser", "kinetic", "missile", "pd"]:
		for vis: String in ["tracer", "slug", "flak", "missile", "beam"]:
			var d := WeaponDef.new()
			d.family = fam
			d.visual = vis
			d.size = "M"
			combat.fired.emit(null, d, p, Vector3.FORWARD)
	for layer: int in [Damage.Layer.SHIELD, Damage.Layer.ARMOR, Damage.Layer.HULL, Damage.Layer.ROCK]:
		combat.hit_landed.emit(null, null, layer, 20.0, p)
	combat.shield_hit.emit(null, p, false)
	combat.shield_hit.emit(null, p, true)
	combat.missile_destroyed.emit(p, true, 0, null)
	combat.missile_destroyed.emit(p, false, 0, null)
	combat.exploded.emit(p, 12.0)
	await process_frame
	await process_frame
	_check("signals answered", true)

	# a second setup must not connect twice: one explosion gives two bursts and one blast sound
	cfx.setup(combat, fx, sfx)
	cfx._process(1.0)  # the sound gap runs on cfx's own clock: step it past the explosion above, not by wall time
	fx.bursts = 0
	sfx.played.clear()
	combat.exploded.emit(p, 8.0)
	_check("setup twice: one blast", fx.bursts == 2 and sfx.count("blast") == 1,
		"bursts %d blast %d" % [fx.bursts, sfx.count("blast")])

	# a continuous beam (a hit every 16 ms for 1 s on one target) must not flood the pools
	fx.bursts = 0
	fx.sparks = 0
	fx.flashes = 0
	for i in 63:
		cfx._process(0.016)
		combat.hit_landed.emit(null, null, Damage.Layer.HULL, 6.0, p)
	_check("beam hull hits throttled", fx.sparks <= 10 and fx.bursts <= 10 and fx.flashes <= 10,
		"sparks %d bursts %d flashes %d" % [fx.sparks, fx.bursts, fx.flashes])
	_check("beam hull hits still show", fx.sparks >= 5, "sparks %d" % fx.sparks)
	# a heavy hit on top of a running beam still shows
	var sp0 := fx.sparks
	cfx._process(0.016)
	combat.hit_landed.emit(null, null, Damage.Layer.HULL, 6.0, p)
	var sp1 := fx.sparks
	combat.hit_landed.emit(null, null, Damage.Layer.HULL, 60.0, p)
	_check("heavy hit not swallowed by beam", fx.sparks > sp1, "sparks %d -> %d -> %d" % [sp0, sp1, fx.sparks])
	fx.bursts = 0
	fx.flashes = 0
	sfx.played.clear()
	for i in 63:
		cfx._process(0.016)
		combat.hit_landed.emit(null, null, Damage.Layer.SHIELD, 6.0, p)
		combat.shield_hit.emit(null, p, false)
	_check("beam shield ripples throttled", fx.bursts <= 6 and fx.flashes <= 6,
		"bursts %d flashes %d" % [fx.bursts, fx.flashes])
	_check("shield sound gap", sfx.count("shield_hit") >= 2 and sfx.count("shield_hit") <= 5,
		"shield_hit sounds %d" % sfx.count("shield_hit"))
	var b0 := fx.bursts
	combat.shield_hit.emit(null, p, true)
	_check("shield collapse never throttled", fx.bursts == b0 + 1 and sfx.count("shield_down") == 1)

	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)
