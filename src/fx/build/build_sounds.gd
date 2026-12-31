extends RefCounted
## Short build sounds, synthesised like the others in Sfx and added to its stream table.

const Feel := preload("res://src/look/feel_params.gd")

var sfx: Sfx
var streak := 0
var _last := -100.0
## Ticks of a running wave: [time, pitch] pairs still to play.
var _queue: Array[Vector2] = []
var _painted := -100.0
var verbose := false


func setup(s: Sfx) -> void:
	sfx = s
	s.streams["build_place"] = _wav(_synth_place())
	s.streams["build_tick"] = _wav(_synth_tick())
	s.streams["build_remove"] = _wav(_synth_remove())
	s.streams["build_fill"] = _wav(_synth_fill())


## One block: the pitch climbs a pentatonic scale while blocks follow each other quickly.
func place(now: float) -> void:
	streak = streak + 1 if now - _last < Feel.STREAK_RESET else 0
	_last = now
	var step: int = Feel.STREAK_STEPS[mini(streak, Feel.STREAK_STEPS.size() - 1)]
	_play("build_place", Feel.DB_PLACE, pow(2.0, float(step) / 12.0))


## A box or layer: one low thump (lower when bigger) and a few rising ticks along the wave.
func fill(now: float, cells: int, wave: float) -> void:
	_last = now
	streak = 0
	_play("build_fill", Feel.DB_FILL, clampf(1.25 - 0.14 * log(float(cells)) / log(3.0), 0.6, 1.2))
	var ticks := clampi(cells / 6 + 3, 3, 9)
	for i in ticks:
		var f := float(i) / float(ticks - 1)
		var step: int = Feel.STREAK_STEPS[mini(i, Feel.STREAK_STEPS.size() - 1)]
		_queue.append(Vector2(now + 0.04 + f * wave, pow(2.0, float(step) / 12.0)))


func remove(cells: int) -> void:
	streak = 0
	_play("build_remove", Feel.DB_REMOVE, clampf(1.15 - 0.08 * log(float(maxi(cells, 1))), 0.65, 1.15))


## A short high tick; a brush drag paints many times a second.
func paint(now: float) -> void:
	if now - _painted < 0.08:
		return
	_painted = now
	_play("build_tick", Feel.DB_PAINT, 1.5)


## The shipyard grew: the thump of a fill and the scale running up.
func upgrade(now: float) -> void:
	_play("build_fill", Feel.DB_UPGRADE, 1.0)
	for i in 6:
		_queue.append(Vector2(now + 0.08 + 0.09 * float(i), pow(2.0, float(Feel.STREAK_STEPS[i + 2]) / 12.0)))


func clear() -> void:
	_queue.clear()


func update(now: float) -> void:
	while not _queue.is_empty() and _queue[0].x <= now:
		var q: Vector2 = _queue.pop_front()
		_play("build_tick", Feel.DB_TICK, q.y)


func _play(name: String, db: float, pitch: float) -> void:
	if verbose:
		print("SFX %s db=%.1f pitch=%.3f" % [name, db, pitch])
	if is_instance_valid(sfx):
		sfx.play(name, db, pitch)


func _wav(samples: PackedFloat32Array) -> AudioStreamWAV:
	var data := PackedByteArray()
	data.resize(samples.size() * 2)
	for i in samples.size():
		data.encode_s16(i * 2, int(clampf(samples[i], -1.0, 1.0) * 32000.0))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = Sfx.RATE
	w.stereo = false
	w.data = data
	return w


## Dry knock with a small metal click: body 190 -> 85 Hz, 3 ms of soft noise, two short partials.
func _synth_place() -> PackedFloat32Array:
	var n := int(Sfx.RATE * 0.16)
	var out := PackedFloat32Array()
	out.resize(n)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var ph := 0.0
	var soft := 0.0
	for i in n:
		var t := float(i) / Sfx.RATE
		ph += TAU * (85.0 + 105.0 * exp(-t * 45.0)) / Sfx.RATE
		var body := sin(ph) * exp(-t * 30.0) * 0.5
		soft += (rng.randf_range(-1.0, 1.0) - soft) * 0.5
		var click := soft * exp(-t * 700.0) * 0.4
		var ping := (sin(TAU * 1046.5 * t) * 0.14 + sin(TAU * 1568.0 * t) * 0.08) * exp(-t * 36.0)
		out[i] = (body + click + ping) * minf(t * 2000.0, 1.0)
	return out


func _synth_tick() -> PackedFloat32Array:
	var n := int(Sfx.RATE * 0.06)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / Sfx.RATE
		out[i] = (sin(TAU * 1046.5 * t) * 0.35 + sin(TAU * 2093.0 * t) * 0.12) * exp(-t * 80.0) * minf(t * 2000.0, 1.0)
	return out


## The place sound turned around: a falling zip with grit.
func _synth_remove() -> PackedFloat32Array:
	var n := int(Sfx.RATE * 0.22)
	var out := PackedFloat32Array()
	out.resize(n)
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var ph := 0.0
	for i in n:
		var t := float(i) / Sfx.RATE
		ph += TAU * (110.0 + 620.0 * exp(-t * 18.0)) / Sfx.RATE
		var env := exp(-t * 15.0) * minf(t * 500.0, 1.0)
		out[i] = (sin(ph) * 0.5 + rng.randf_range(-1.0, 1.0) * 0.22 * exp(-t * 14.0)) * env
	return out


func _synth_fill() -> PackedFloat32Array:
	var n := int(Sfx.RATE * 0.5)
	var out := PackedFloat32Array()
	out.resize(n)
	var ph := 0.0
	for i in n:
		var t := float(i) / Sfx.RATE
		ph += TAU * (58.0 + 90.0 * exp(-t * 20.0)) / Sfx.RATE
		var thump := sin(ph) * exp(-t * 9.0) * 0.7
		var shimmer := (sin(TAU * 523.25 * t) + sin(TAU * 784.0 * t) * 0.6) * 0.09 * exp(-t * 6.0) * minf(t * 30.0, 1.0)
		out[i] = (thump + shimmer) * minf(t * 900.0, 1.0)
	return out
