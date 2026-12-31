class_name Sfx
extends Node
## The sound bank: a file in `sound_dir` is the sound; a name without one is computed here (16 bit mono, 22050 Hz).
## Files: <name>.wav, loops <name>_loop.wav, variants <name>_1.wav and <name>_2.wav (docs/plan-sound.md).

## A name is about to sound (not the loops).
signal sounded(name: String)

const RATE := 22050
const POOL_2D := 8
const POOL_3D := 24
const LOOPS: Array[String] = ["engine", "laser_mining", "laser_combat", "laser_sizzle", "missile_loop"]
## Loops the Soundscape plays on players of its own.
const WORLD_LOOPS: Array[String] = ["ship_loop", "station_loop"]
## One action is one sound: a name cued again inside this time is the same action.
const CUE_S := 0.3
## At most one toast sound in this time.
const TOAST_S := 0.4
## A toast is silent this long after one of `LOUDER`.
const MOMENT_S := 0.25
const LOUDER: Array[String] = ["reward", "sell", "alarm"]
## Pause between the two strokes of the alarm. A file longer than `ALARM_LONG_S` is a whole siren and plays once.
const ALARM_GAP_S := 0.2
const ALARM_LONG_S := 2.5
## Names that come in bursts (cells breaking, ore coming in, point defence): not closer together than this, or they
## smear and crowd the long tails out of the pool.
const MIN_GAP_S: Dictionary = {"break": 0.09, "crunch": 0.15, "ore": 0.07, "pd_rattle": 0.25}

## Where the files are. ResourceLoader, not the file system: an export holds only the imported form.
static var sound_dir := "res://assets/sound/"

## name -> stream (the first variant where there are several).
var streams: Dictionary = {}
## name -> Array of streams, only for names with more than one file.
var _variants: Dictionary = {}
var _last_variant: Dictionary = {}
var _clock := 0.0
var _cued: Dictionary = {}
var _moment := -10.0
var _toasted := -10.0
var _toast_level := -1
var _alarm_again := 0.0
var _alarm_left := 0.0
var _pool_2d: Array[AudioStreamPlayer] = []
var _pool_3d: Array[AudioStreamPlayer3D] = []
var _next_2d := 0
var _next_3d := 0
## Per pool player the start and end of what it plays, in bank seconds.
var _span_2d: Array[Vector2] = []
var _span_3d: Array[Vector2] = []
var _sounded_at: Dictionary = {}
## The least part of a sound that had played when its player was taken for another one; 1.0 = none was cut.
var earliest_cut := 1.0
var _loop_players: Dictionary = {}
var _loop_target: Dictionary = {}
var _loop_level: Dictionary = {}
var _loop_pitch: Dictionary = {}
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	_rng.seed = 4242
	_load_files()
	_build_streams()
	Settings.ensure_buses()
	for i in POOL_2D:
		var p := AudioStreamPlayer.new()
		p.bus = Settings.EFFECTS
		add_child(p)
		_pool_2d.append(p)
		_span_2d.append(Vector2.ZERO)
	for i in POOL_3D:
		var p3 := AudioStreamPlayer3D.new()
		p3.bus = Settings.EFFECTS
		p3.unit_size = 12.0
		p3.max_distance = 600.0
		add_child(p3)
		_pool_3d.append(p3)
		_span_3d.append(Vector2.ZERO)
	for n in LOOPS:
		var lp := AudioStreamPlayer.new()
		lp.stream = streams[n]
		lp.bus = Settings.EFFECTS
		lp.volume_db = -80.0
		add_child(lp)
		_loop_players[n] = lp
		_loop_target[n] = 0.0
		_loop_level[n] = 0.0
		_loop_pitch[n] = 1.0


func play(sound: String, volume_db := 0.0, pitch := 1.0) -> void:
	if not streams.has(sound) or _pool_2d.is_empty() or _too_soon(sound):
		return
	var i := _voice(_span_2d, _next_2d)
	var p := _pool_2d[i]
	_next_2d = (i + 1) % _pool_2d.size()
	p.stream = pick(sound)
	_span_2d[i] = Vector2(_clock, _clock + p.stream.get_length() / maxf(pitch, 0.01))
	p.volume_db = volume_db
	p.pitch_scale = pitch
	sounded.emit(sound)
	p.play()


func play_at(sound: String, world_pos: Vector3, volume_db := 0.0, pitch := 1.0) -> void:
	if not streams.has(sound) or _pool_3d.is_empty() or _too_soon(sound):
		return
	var i := _voice(_span_3d, _next_3d)
	var p := _pool_3d[i]
	_next_3d = (i + 1) % _pool_3d.size()
	p.stream = pick(sound)
	_span_3d[i] = Vector2(_clock, _clock + p.stream.get_length() / maxf(pitch, 0.01))
	p.volume_db = volume_db
	p.pitch_scale = pitch
	p.global_position = world_pos
	sounded.emit(sound)
	p.play()


func _too_soon(sound: String) -> bool:
	var gap: float = MIN_GAP_S.get(sound, 0.0)
	if gap <= 0.0:
		return false
	if _clock - (_sounded_at.get(sound, -10.0) as float) < gap:
		return true
	_sounded_at[sound] = _clock
	return false


## The pool player for the next sound: the first one from `from` that is done, else the one whose sound is furthest
## along (the faintest tail). Never simply the next in turn: that cuts a long explosion for a short shot.
func _voice(spans: Array[Vector2], from: int) -> int:
	var best := from
	var most := -1.0
	for k in spans.size():
		var i := (from + k) % spans.size()
		var span := spans[i]
		if span.y <= _clock:
			return i
		var part := (_clock - span.x) / (span.y - span.x)
		if part > most:
			most = part
			best = i
	earliest_cut = minf(earliest_cut, most)
	return best


## The stream for one play of `sound`: a random variant, never the same one twice in a row.
func pick(sound: String) -> AudioStream:
	var all: Array = _variants.get(sound, [])
	if all.is_empty():
		return streams.get(sound) as AudioStream
	var last: int = _last_variant.get(sound, -1)
	var i := Rand.cosmetic().randi_range(0, all.size() - (1 if last < 0 else 2))
	if last >= 0 and i >= last:
		i += 1
	_last_variant[sound] = i
	return all[i] as AudioStream


## Seconds this bank has run.
func age() -> float:
	return _clock


## Once per action: five units sold are one "sell".
func cue(sound: String, volume_db := 0.0) -> void:
	if LOUDER.has(sound):
		_moment = _clock
	if _clock - (_cued.get(sound, -10.0) as float) < CUE_S:
		return
	_cued[sound] = _clock
	play(sound, volume_db)


## A new toast of `WorldEvents.Level`. Decided at the end of the frame: the loudest of the frame speaks, and none
## when the same moment already says it louder.
func toast(level: int) -> void:
	if _toast_level < 0:
		_flush_toast.call_deferred()
	_toast_level = maxi(_toast_level, level)


func _flush_toast() -> void:
	var level := _toast_level
	_toast_level = -1
	if _clock - _moment < MOMENT_S or _clock - _toasted < TOAST_S:
		return
	_toasted = _clock
	play("notify" if level == WorldEvents.Level.INFO else "notify_warn")


## A raid is announced or has arrived: two strokes (or one long siren). A call while they sound adds none.
func alarm() -> void:
	_moment = _clock
	if _alarm_left > 0.0 or not streams.has("alarm"):
		return
	var length := (streams["alarm"] as AudioStream).get_length()
	if length > ALARM_LONG_S:
		_alarm_left = length
	else:
		_alarm_again = length + ALARM_GAP_S
		_alarm_left = 2.0 * _alarm_again
	play("alarm")


## Level 0..1 sets the volume of a looping sound; it fades in and out, never cuts.
func set_loop(sound: String, level: float, pitch := 1.0) -> void:
	if not _loop_players.has(sound):
		return
	_loop_target[sound] = clampf(level, 0.0, 1.0)
	_loop_pitch[sound] = pitch


func _process(delta: float) -> void:
	_clock += delta
	_alarm_left = maxf(_alarm_left - delta, 0.0)
	if _alarm_again > 0.0:
		_alarm_again -= delta
		if _alarm_again <= 0.0:
			_moment = _clock
			play("alarm")
	for n: String in _loop_players:
		var lp: AudioStreamPlayer = _loop_players[n]
		var target: float = _loop_target[n]
		var cur: float = _loop_level[n]
		var rate := 6.0 if target > cur else 3.0
		cur = move_toward(cur, target, delta * rate)
		_loop_level[n] = cur
		if cur > 0.003:
			if not lp.playing:
				lp.play()
			lp.volume_db = linear_to_db(cur) + (Tuning.g().engine_volume_db if n == "engine" else 0.0)
			lp.pitch_scale = lerpf(lp.pitch_scale, _loop_pitch[n] as float, minf(delta * 10.0, 1.0))
		elif lp.playing:
			lp.stop()


# ---------------------------------------------------------------- files

## The file names of a sound folder, sorted. In the project (`res://`) the loader is asked: an export has no .wav
## and .ogg files, only their imported form. Elsewhere (tests) the folder itself is read.
static func list_files(dir: String) -> PackedStringArray:
	var files := PackedStringArray()
	if dir.begins_with("res://"):
		files = ResourceLoader.list_directory(dir)
	elif DirAccess.dir_exists_absolute(dir):
		files = DirAccess.get_files_at(dir)
	files.sort()
	return files


func _load_files() -> void:
	var files := Sfx.list_files(sound_dir)
	var found: Dictionary = {}
	for file: String in files:
		if file.get_extension() != "wav":
			continue
		var stem := file.get_basename()
		var cut := stem.rfind("_")
		if cut > 0 and stem.substr(cut + 1).is_valid_int():
			stem = stem.substr(0, cut)
		if LOOPS.has(stem.trim_suffix("_loop")):
			stem = stem.trim_suffix("_loop")
		var path := sound_dir.path_join(file)
		# Not imported (a test folder, a file dropped in since the last import): read the file itself.
		var w := (load(path) if ResourceLoader.exists(path) else AudioStreamWAV.load_from_file(path)) as AudioStreamWAV
		if w == null:
			continue
		if LOOPS.has(stem) or WORLD_LOOPS.has(stem):
			w.loop_mode = AudioStreamWAV.LOOP_FORWARD
			w.loop_begin = 0
			w.loop_end = roundi(w.get_length() * w.mix_rate)
		if not found.has(stem):
			found[stem] = []
		(found[stem] as Array).append(w)
	for n: String in found:
		var all: Array = found[n]
		streams[n] = all[0]
		if all.size() > 1:
			_variants[n] = all


# ---------------------------------------------------------------- synthesis

## Computes every name that no file has filled.
func _build_streams() -> void:
	_computed("engine", _synth_engine, true)
	_computed("laser_mining", _synth_laser_mining, true)
	_computed("laser_combat", _synth_laser_combat, true)
	_computed("break", _synth_break)
	_computed("hit", _synth_hit)
	_computed("switch", _synth_switch)
	_computed("explode", _synth_explode)
	_computed("ore", _synth_ore)
	_computed("laser_sizzle", _synth_sizzle, true)
	_computed("crunch", _synth_crunch)
	_computed("kill", _synth_kill)
	# Combat 2 sounds. Appended last so the noise sequence of the older sounds stays as it was.
	_computed("cannon", _synth_cannon)
	_computed("rail", _synth_rail)
	_computed("launch", _synth_launch)
	_computed("missile_loop", _synth_missile_loop, true)
	_computed("blast", _synth_blast)
	_computed("shield_hit", _synth_shield_hit)
	_computed("shield_down", _synth_shield_down)
	_computed("pd_rattle", _synth_pd_rattle)
	_computed("lock", _synth_lock)
	# Event and world sounds: short and quiet. Notes are [start s, length s, Hz].
	var notes := {
		"dock": [[0.0, 0.14, 330.0], [0.12, 0.22, 220.0]],
		"undock": [[0.0, 0.14, 220.0], [0.12, 0.22, 330.0]],
		"sell": [[0.0, 0.09, 880.0], [0.08, 0.16, 1175.0]],
		"buy": [[0.0, 0.09, 660.0], [0.08, 0.16, 523.0]],
		"reward": [[0.0, 0.12, 660.0], [0.11, 0.12, 880.0], [0.22, 0.35, 1320.0]],
		"notify": [[0.0, 0.12, 990.0]],
		"notify_warn": [[0.0, 0.1, 520.0], [0.14, 0.14, 520.0]],
		"alarm": [[0.0, 0.16, 740.0], [0.16, 0.16, 560.0], [0.32, 0.16, 740.0], [0.48, 0.2, 560.0]],
		"missile_warn": [[0.0, 0.06, 1600.0], [0.09, 0.06, 1600.0], [0.18, 0.06, 1600.0]],
		"pick": [[0.0, 0.05, 1400.0]],
	}
	for n: String in notes:
		_computed(n, _synth_notes.bind(notes[n] as Array))
	_computed("gate_spool", _synth_sweep.bind(1.0, 90.0, 520.0))
	_computed("gate_arrive", _synth_sweep.bind(0.7, 420.0, 60.0))
	_computed("ship_loop", _synth_hum.bind(56.0, 0.08), true)
	_computed("station_loop", _synth_hum.bind(48.0, 0.02), true)


func _computed(sound: String, synth: Callable, looped := false) -> void:
	if streams.has(sound):
		return
	var samples: PackedFloat32Array = synth.call()
	streams[sound] = _loop(samples) if looped else _oneshot(samples)


func _synth_notes(notes: Array) -> PackedFloat32Array:
	var end := 0.0
	for note: Array in notes:
		end = maxf(end, (note[0] as float) + (note[1] as float))
	var out := PackedFloat32Array()
	out.resize(int(RATE * end))
	for note: Array in notes:
		var start := int(RATE * (note[0] as float))
		var length: float = note[1]
		var hz: float = note[2]
		for j in mini(int(RATE * length), out.size() - start):
			var t := float(j) / RATE
			var env := minf(t * 300.0, 1.0) * (1.0 - t / length)
			out[start + j] += (sin(TAU * hz * t) + 0.25 * sin(TAU * 2.0 * hz * t)) * env * 0.2
	return out


func _synth_sweep(seconds: float, from_hz: float, to_hz: float) -> PackedFloat32Array:
	var n := int(RATE * seconds)
	var nz := _noise(n, 0.08)
	var out := PackedFloat32Array()
	out.resize(n)
	var ph := 0.0
	for i in n:
		var k := float(i) / n
		ph += TAU * lerpf(from_hz, to_hz, k * k) / RATE
		var env := minf(k * 12.0, 1.0) * (1.0 - smoothstep(0.7, 1.0, k))
		out[i] = (0.22 * sin(ph) + 0.09 * sin(ph * 1.5) + nz[i] * 0.5) * env
	return out


## Half a second of low hum, seamless: `hz` must be an even number.
func _synth_hum(hz: float, air: float) -> PackedFloat32Array:
	var n := RATE >> 1
	var nz := _loop_noise(n, air, 2000)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		out[i] = 0.14 * sin(TAU * hz * t) + 0.06 * sin(TAU * 2.0 * hz * t + 0.7) + nz[i] * 0.7
	return out


func _to_wav(samples: PackedFloat32Array) -> AudioStreamWAV:
	var data := PackedByteArray()
	data.resize(samples.size() * 2)
	for i in samples.size():
		data.encode_s16(i * 2, int(clampf(samples[i], -1.0, 1.0) * 32000.0))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = RATE
	w.stereo = false
	w.data = data
	return w


func _oneshot(samples: PackedFloat32Array) -> AudioStreamWAV:
	return _to_wav(samples)


func _loop(samples: PackedFloat32Array) -> AudioStreamWAV:
	var w := _to_wav(samples)
	w.loop_mode = AudioStreamWAV.LOOP_FORWARD
	w.loop_begin = 0
	w.loop_end = samples.size()
	return w


## White noise through a one pole low pass (k small = darker), n + extra samples.
func _noise(n: int, k: float) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(n)
	var s := 0.0
	for i in n:
		s += (_rng.randf_range(-1.0, 1.0) - s) * k
		out[i] = s
	return out


## Seamless noise of length n: the last `fade` samples are crossfaded into the start.
func _loop_noise(n: int, k: float, fade: int) -> PackedFloat32Array:
	var raw := _noise(n + fade, k)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		out[i] = raw[i]
	for i in fade:
		var w := float(i) / fade
		out[i] = raw[i] * w + raw[n + i] * (1.0 - w)
	return out


func _synth_engine() -> PackedFloat32Array:
	var n := RATE  # 1 s, all tones are whole cycles
	var rum := _loop_noise(n, 0.035, 4000)
	var raw := PackedFloat32Array()
	raw.resize(n)
	for i in n:
		var t := float(i) / RATE
		var v := 0.34 * sin(TAU * 40.0 * t) + 0.12 * sin(TAU * 80.0 * t + 0.6) + 0.025 * sin(TAU * 120.0 * t + 1.1)
		v *= 0.9 + 0.1 * sin(TAU * 3.0 * t)
		raw[i] = (v + rum[i] * 1.4) * 0.6
	# Soft one pole low pass, run twice around the loop so the seam stays closed.
	var out := PackedFloat32Array()
	out.resize(n)
	var y := 0.0
	for pass_i in 2:
		for i in n:
			y += (raw[i] - y) * 0.2
			out[i] = y
	return out


## Engine loop mix for a thrust level 0..1: x = loop level (0 below the gate), y = pitch.
## Quiet while coasting, narrow pitch swing; `engine_volume_db` is applied on top in `_process`.
static func engine_mix(thrust: float) -> Vector2:
	var t := Tuning.g()
	var x := clampf((thrust - t.engine_gate) / maxf(1.0 - t.engine_gate, 0.01), 0.0, 1.0)
	return Vector2(x, t.engine_pitch_base + t.engine_pitch_swing * thrust)


func _synth_laser_mining() -> PackedFloat32Array:
	var n := RATE
	var hiss := _loop_noise(n, 0.5, 3000)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var v := 0.32 * sin(TAU * 220.0 * t + 1.6 * sin(TAU * 11.0 * t)) + 0.14 * sin(TAU * 440.0 * t)
		out[i] = (v + hiss[i] * 0.22) * 0.7
	return out


func _synth_laser_combat() -> PackedFloat32Array:
	var n := RATE
	var hiss := _loop_noise(n, 0.7, 3000)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var saw := 2.0 * fmod(330.0 * t, 1.0) - 1.0
		var v := 0.2 * saw + 0.22 * sin(TAU * 660.0 * t + 2.5 * sin(TAU * 33.0 * t)) + 0.12 * sin(TAU * 990.0 * t)
		out[i] = (v + hiss[i] * 0.18) * 0.65
	return out


func _synth_break() -> PackedFloat32Array:
	var n := int(RATE * 0.4)
	var nz := _noise(n, 0.35)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var env := exp(-t * 11.0)
		out[i] = (nz[i] * 1.6 + 0.5 * sin(TAU * 140.0 * t * exp(-t * 4.0))) * env * 0.7
	return out


func _synth_hit() -> PackedFloat32Array:
	var n := int(RATE * 0.2)
	var nz := _noise(n, 0.5)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		out[i] = (nz[i] * 1.3 + 0.5 * sin(TAU * 260.0 * t)) * exp(-t * 24.0) * 0.7
	return out


func _synth_switch() -> PackedFloat32Array:
	var n := RATE  # 1 s rising sweep, phase integrated
	var out := PackedFloat32Array()
	out.resize(n)
	var ph := 0.0
	for i in n:
		var t := float(i) / RATE
		var f := 160.0 + 900.0 * t * t
		ph += TAU * f / RATE
		var env := minf(t * 12.0, 1.0) * (1.0 - smoothstep(0.85, 1.0, t))
		out[i] = (0.4 * sin(ph) + 0.15 * sin(ph * 2.0)) * env * (0.5 + 0.5 * t)
	return out


func _synth_explode() -> PackedFloat32Array:
	var n := int(RATE * 1.2)
	var nz := _noise(n, 0.12)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var env := exp(-t * 3.2) * minf(t * 200.0, 1.0)
		out[i] = (nz[i] * 3.0 + 0.6 * sin(TAU * 48.0 * t * exp(-t * 1.5))) * env * 0.8
	return out


func _synth_ore() -> PackedFloat32Array:
	var n := int(RATE * 0.3)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var env := exp(-t * 9.0)
		var v := (sin(TAU * 1320.0 * t) + 0.6 * sin(TAU * 1980.0 * t)) * env
		if t > 0.08:
			v += 0.8 * sin(TAU * 1760.0 * (t - 0.08)) * exp(-(t - 0.08) * 6.0)
		out[i] = v * 0.3
	return out


## Crackle for a beam burning a hull: hiss plus random sharp pops, seamless over 1 s.
func _synth_sizzle() -> PackedFloat32Array:
	var n := RATE
	var hiss := _loop_noise(n, 0.85, 3000)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		out[i] = hiss[i] * 0.16
	var pops := 46
	for k in pops:
		var start := _rng.randi_range(0, n - 1)
		var plen := _rng.randi_range(40, 160)
		var amp := _rng.randf_range(0.25, 0.8)
		var sgn := 1.0 if _rng.randf() < 0.5 else -1.0
		for j in plen:
			var t := float(j) / plen
			var v := sgn * amp * exp(-t * 7.0) * (_rng.randf_range(-1.0, 1.0) * 0.7 + 0.3 * sin(TAU * 2600.0 * j / RATE))
			var idx := (start + j) % n
			out[idx] += v
	for i in n:
		out[i] = clampf(out[i], -1.0, 1.0) * 0.8
	return out


## Heavy crunch for a chunk breaking off a hull: low thump, noise burst, gravel ticks.
func _synth_crunch() -> PackedFloat32Array:
	var n := int(RATE * 0.55)
	var nz := _noise(n, 0.28)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var thump := sin(TAU * 70.0 * t * exp(-t * 3.0)) * exp(-t * 9.0) * 1.1
		var grit := nz[i] * 2.2 * exp(-t * 8.0)
		out[i] = (thump + grit) * minf(t * 400.0, 1.0) * 0.75
	for k in 14:
		var start := _rng.randi_range(int(RATE * 0.03), int(RATE * 0.4))
		for j in 90:
			if start + j < n:
				out[start + j] += _rng.randf_range(-1.0, 1.0) * exp(-float(j) / 18.0) * 0.4
	for i in n:
		out[i] = clampf(out[i], -1.0, 1.0)
	return out


## Short rising two note confirmation for a kill.
func _synth_kill() -> PackedFloat32Array:
	var n := int(RATE * 0.45)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var f := 660.0 if t < 0.12 else 990.0
		var env := exp(-(t if t < 0.12 else t - 0.12) * 9.0) * minf(t * 500.0, 1.0)
		out[i] = (sin(TAU * f * t) + 0.4 * sin(TAU * f * 2.0 * t)) * env * 0.35
	return out


# ---------------------------------------------------------------- combat 2

## Heavy muzzle thump: low sine drop plus a dark noise crack.
func _synth_cannon() -> PackedFloat32Array:
	var n := int(RATE * 0.4)
	var nz := _noise(n, 0.25)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var env := exp(-t * 11.0) * minf(t * 500.0, 1.0)
		out[i] = (nz[i] * 2.2 + 0.9 * sin(TAU * (160.0 * exp(-t * 9.0) + 45.0) * t)) * env * 0.4
	return out


## Railgun: a bright zap that falls fast, then a short thud.
func _synth_rail() -> PackedFloat32Array:
	var n := int(RATE * 0.5)
	var nz := _noise(n, 0.6)
	var out := PackedFloat32Array()
	out.resize(n)
	var ph := 0.0
	for i in n:
		var t := float(i) / RATE
		ph += TAU * (2600.0 * exp(-t * 16.0) + 160.0) / RATE
		var env := exp(-t * 7.0) * minf(t * 800.0, 1.0)
		var crack := nz[i] * exp(-t * 40.0) * 1.5
		out[i] = (sin(ph) * 0.7 + crack + 0.5 * sin(TAU * 55.0 * t) * exp(-t * 10.0)) * env * 0.4
	return out


## Launcher: a rising whoosh with a clunk at the start.
func _synth_launch() -> PackedFloat32Array:
	var n := int(RATE * 0.7)
	var nz := _noise(n, 0.2)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var env := minf(t * 12.0, 1.0) * exp(-maxf(t - 0.15, 0.0) * 4.0)
		var clunk := sin(TAU * 90.0 * t) * exp(-t * 30.0)
		out[i] = (nz[i] * 2.4 * env + clunk * 0.8) * 0.6
	return out


## Missile flight: a soft hiss with a 140 Hz hum. Whole cycles, so the loop closes without a click.
func _synth_missile_loop() -> PackedFloat32Array:
	var n := RATE / 2
	var fade := 600
	var nz := _loop_noise(n, 0.3, fade)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		out[i] = (nz[i] * 1.2 + 0.25 * sin(TAU * 140.0 * t) + 0.1 * sin(TAU * 280.0 * t)) * 0.5
	return out


## Big detonation: longer and deeper than the mining "explode".
func _synth_blast() -> PackedFloat32Array:
	var n := int(RATE * 1.6)
	var nz := _noise(n, 0.08)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var env := exp(-t * 2.4) * minf(t * 300.0, 1.0)
		out[i] = (nz[i] * 3.4 + 0.8 * sin(TAU * 38.0 * t * exp(-t * 1.0))) * env * 0.4
	return out


## Shield absorbing a hit: a glassy ping with a shimmer.
func _synth_shield_hit() -> PackedFloat32Array:
	var n := int(RATE * 0.3)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var env := exp(-t * 14.0) * minf(t * 900.0, 1.0)
		var v := sin(TAU * 880.0 * t) + 0.6 * sin(TAU * 1320.0 * t + 0.3 * sin(TAU * 40.0 * t)) + 0.3 * sin(TAU * 2110.0 * t)
		out[i] = v * env * 0.3
	return out


## Shield collapse: a falling tone over noise.
func _synth_shield_down() -> PackedFloat32Array:
	var n := int(RATE * 0.9)
	var nz := _noise(n, 0.3)
	var out := PackedFloat32Array()
	out.resize(n)
	var ph := 0.0
	for i in n:
		var t := float(i) / RATE
		ph += TAU * (1400.0 * exp(-t * 4.5) + 70.0) / RATE
		var env := exp(-t * 3.0) * minf(t * 200.0, 1.0)
		out[i] = (sin(ph) * 0.6 + nz[i] * 0.8 * exp(-t * 6.0)) * env * 0.6
	return out


## Point defence: a fast burst of short ticks.
func _synth_pd_rattle() -> PackedFloat32Array:
	var n := int(RATE * 0.36)
	var nz := _noise(n, 0.7)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var ph := fmod(t, 0.06)
		out[i] = nz[i] * exp(-ph * 90.0) * 1.2 * (1.0 - t / 0.4) * 0.5
	return out


## Target lock: two short beeps.
func _synth_lock() -> PackedFloat32Array:
	var n := int(RATE * 0.3)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var on := 1.0 if (t < 0.08 or (t > 0.15 and t < 0.23)) else 0.0
		out[i] = sin(TAU * 1760.0 * t) * on * minf(fmod(t, 0.15) * 400.0, 1.0) * 0.25
	return out
