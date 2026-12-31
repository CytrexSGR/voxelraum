class_name PerfProbe
extends Node
## Measure-only performance probe, active with the user arg `--perf`. Records one row per rendered
## frame (engine timings, render CPU/GPU, draw stats, per-system millisecond counters from hooks)
## and, at the end of an autoplay run, writes perf.json and prints `PERF ` summary lines.
## Without `--perf` every hook costs one bool check.
##
## Live instrumentation (sandbox track S2, docs/plan-sandbox-track.md): the slots DIRECTOR to ECONLIVE are timed per
## physics tick and kept as p50/p95/p99/max (`live_snapshot`), without a window and without the `--perf` node, so a
## headless soak can run with it. Off by default (`live` false): then `begin` returns 0 and every hook is a no-op, so
## nothing in the simulation changes. Switch on with the user arg `--probe`, `VOXELRAUM_PROBE=1`, or `live_start()`.

enum Slot {
	REMESH, COLLIDER, SPLIT, AI, CTRL, CHUNKS, WORKER,
	## Live slots. DIRECTOR is exclusive of ECON and ECONLIVE (it is the sim tick and the rest of the director).
	DIRECTOR, ECON, TRAFFIC, PILOT, TURRET, LIVEBATTLE, ECONLIVE,
	## Pseudo slot, not a hook: the per-tick sum of the physics slots (all but TRAFFIC, which runs in `_process`) over
	## the ticks without a hull split (a tick in which a split made a piece body). Those are counted apart (`live_snapshot()["split"]`).
	TICK,
}
const FIRST_LIVE := Slot.DIRECTOR
const LAST_LIVE := Slot.ECONLIVE

## Set by main before the probe is added; hooks do nothing while false.
static var active := false
## Coarse run phase label (set by Autoplay).
static var phase := "boot"
## Last AUTOPLAY_MARK name (set by Autoplay).
static var mark := ""
static var inst: PerfProbe

## Live instrumentation on (see the header). Independent of `active`.
static var live := false

## Per-frame accumulators, reset every rendered frame. Milliseconds, except CHUNKS (count).
static var _acc := _zeros()

const COLUMNS: Array[String] = [
	"frame_ms", "script_ms", "draw_ms", "idle_ms", "process_ms", "physics_ms", "physics_total_ms", "ticks",
	"render_cpu_ms", "render_gpu_ms", "draw_calls", "objects", "primitives",
	"remesh_ms", "collider_ms", "split_ms", "ai_ms", "ctrl_ms", "chunks", "worker_mesh_ms", "jobs_in_flight",
]
## Columns shown in the per-phase tables.
const SUMMARY: Array[String] = [
	"frame_ms", "script_ms", "physics_total_ms", "draw_ms", "idle_ms", "process_ms", "render_cpu_ms", "render_gpu_ms",
	"draw_calls", "primitives", "ticks",
	"remesh_ms", "collider_ms", "split_ms", "ai_ms", "ctrl_ms", "chunks", "worker_mesh_ms", "jobs_in_flight",
]

var _rows: Array[Dictionary] = []
var _last_us := 0
var _last_phys := 0
var _vp: RID
var _first_us := 0
var _pre_draw_us := 0
var _draw_us := 0
var _first: PerfFirst


static func _zeros() -> PackedFloat64Array:
	var a := PackedFloat64Array()
	a.resize(Slot.size())
	return a


## Start of a timed section; 0 while the probe is inactive.
static func begin() -> int:
	return Time.get_ticks_usec() if (active or live) else 0


## Adds the time since `t0` (from `begin`) to `slot`.
static func add(slot: int, t0: int) -> void:
	if t0 != 0:
		var ms := float(Time.get_ticks_usec() - t0) * 0.001
		_acc[slot] += ms
		if live and slot >= FIRST_LIVE:
			_tick_add(slot, ms)


## `add` for a section that runs inside a `begin`/`excl_mark`/`add_excl` section: the outer one leaves this time out.
static func add_nested(slot: int, t0: int) -> void:
	if t0 != 0:
		var us := Time.get_ticks_usec() - t0
		_child_us += us
		var ms := float(us) * 0.001
		_acc[slot] += ms
		if live and slot >= FIRST_LIVE:
			_tick_add(slot, ms)


## Taken at the start of an exclusive section, handed to `add_excl`.
static func excl_mark() -> int:
	return _child_us


## Like `add`, minus what `add_nested` sections inside it took (`m` is the `excl_mark` from its start).
static func add_excl(slot: int, t0: int, m: int) -> void:
	if t0 != 0:
		var total := Time.get_ticks_usec() - t0
		var ms := float(total - (_child_us - m)) * 0.001
		_child_us = m + total
		_acc[slot] += ms
		if live and slot >= FIRST_LIVE:
			_tick_add(slot, ms)


static func count(slot: int, n: float = 1.0) -> void:
	if active:
		_acc[slot] += n


## Time spent so far in the nested slots, for exclusive timings.
static func nested_ms() -> float:
	return _acc[Slot.REMESH] + _acc[Slot.COLLIDER]


static func has_arg() -> bool:
	return "--perf" in OS.get_cmdline_user_args()


# --- live instrumentation (sandbox track S2) -----------------------------------------------------------------------------
# Per physics tick every live slot is summed (several pilots, several turret systems), and the sum goes into a log
# histogram: bucket i holds sums up to HIST_MIN_MS * HIST_RATIO^i, so a percentile is exact to within 3 % and memory is
# fixed however long the run is (8 h soak). A tick is one physics frame; a hook that runs in `_process` (TRAFFIC) lands in
# the tick that ran last. A bucket is closed when the next tick's first hook or a snapshot comes, so no node is needed.

const HIST_N := 560
const HIST_MIN_MS := 0.001
const HIST_RATIO := 1.03
const SPLIT_LOG_MAX := 64

## Time of the sections that ended inside an open exclusive section (`add_nested`, `add_excl`), microseconds.
static var _child_us := 0
static var _tk := _zeros()
static var _tk_frame := -1
static var _tk_split := 0.0
static var _tk_pieces := 0
static var _tk_parts := 0
static var _tk_cells_max := 0
static var _tk_dropped := 0
static var _tk_checked := false
static var _start_frame := 0
static var _hist: Array[PackedInt32Array] = []
static var _n := PackedInt32Array()
static var _sum := PackedFloat64Array()
static var _max := PackedFloat64Array()
static var _split_count := 0
static var _split_max := 0.0
static var _split_tick_max := 0.0
static var _split_checks := 0
static var _split_drops := 0
static var _split_pieces := 0
static var _split_log: Array[Dictionary] = []


## True when the user arg `--probe` or `VOXELRAUM_PROBE=1` asks for the live instrumentation.
static func live_wanted() -> bool:
	return "--probe" in OS.get_cmdline_user_args() or OS.get_environment("VOXELRAUM_PROBE") == "1"


## Starts (or restarts) the live instrumentation with empty statistics.
static func live_start() -> void:
	live_reset()
	live = true


static func live_stop() -> void:
	live_flush()
	live = false


## Empties the statistics and starts counting ticks from the current physics frame.
static func live_reset() -> void:
	_tk = _zeros()
	_tk_frame = -1
	_tk_split = 0.0
	_tk_pieces = 0
	_tk_parts = 0
	_tk_cells_max = 0
	_tk_dropped = 0
	_tk_checked = false
	_child_us = 0
	_start_frame = Engine.get_physics_frames()
	_hist.clear()
	for i in Slot.size():
		var h := PackedInt32Array()
		h.resize(HIST_N)
		_hist.append(h)
	_n = PackedInt32Array()
	_n.resize(Slot.size())
	_sum = _zeros()
	_max = _zeros()
	_split_count = 0
	_split_max = 0.0
	_split_tick_max = 0.0
	_split_checks = 0
	_split_drops = 0
	_split_pieces = 0
	_split_log.clear()


## Opens the bucket of the current physics tick (closing the previous one).
static func _open_tick() -> void:
	var fr := Engine.get_physics_frames()
	if fr != _tk_frame:
		live_flush()
		_tk_frame = fr


## A body ran its split check this tick (it had lost cells), whether or not anything separated (`VoxelBody._physics_process`).
## `checks` counts ticks, not bodies.
static func note_check() -> void:
	if not live:
		return
	_open_tick()
	_tk_checked = true


## Records that a hull split made `pieces` piece bodies out of `parts` separated parts in the current tick, `ms` being the
## INCLUSIVE wall time of the split (search, extract, piece set-up with its nested mesh and collider work). Only a tick with a
## piece is a split tick (B7); a call adds up over the bodies of the tick. `cells_max` is the biggest part. The default of one piece
## keeps a bare `note_split(ms)` counting as one split tick.
static func note_split(ms: float, pieces := 1, parts := 1, cells_max := 0) -> void:
	if not live:
		return
	_open_tick()
	_tk_split += ms
	_tk_pieces += pieces
	_tk_parts += parts
	_tk_cells_max = maxi(_tk_cells_max, cells_max)


## Records that a split this tick separated `n` parts that made no body (a Wreck's crumble, parts of under 3 cells that go to fx).
## Counted in `drops`, never a split tick.
static func note_drop(n: int) -> void:
	if not live:
		return
	_open_tick()
	_tk_dropped += n


static func _tick_add(slot: int, ms: float) -> void:
	var fr := Engine.get_physics_frames()
	if fr != _tk_frame:
		live_flush()
		_tk_frame = fr
	_tk[slot] += ms


static func _bucket(ms: float) -> int:
	if ms <= HIST_MIN_MS:
		return 0
	return mini(int(ceilf(log(ms / HIST_MIN_MS) / log(HIST_RATIO))), HIST_N - 1)


static func _record(slot: int, ms: float) -> void:
	if _hist.is_empty():
		return
	_hist[slot][_bucket(ms)] += 1
	_n[slot] += 1
	_sum[slot] += ms
	if ms > _max[slot]:
		_max[slot] = ms


## Closes the open tick bucket.
static func live_flush() -> void:
	if _tk_frame < 0:
		return
	var total := 0.0
	for s in range(FIRST_LIVE, LAST_LIVE + 1):
		var v := _tk[s]
		if v > 0.0:
			_record(s, v)
			if s != Slot.TRAFFIC:
				total += v
			_tk[s] = 0.0
	if _tk_checked:
		_split_checks += 1
	if _tk_dropped > 0:
		_split_drops += 1
	var piece_tick := _tk_pieces > 0
	if piece_tick:
		_split_count += 1
		_split_pieces += _tk_pieces
		var tick_ms := total + _tk_split
		_split_max = maxf(_split_max, _tk_split)
		_split_tick_max = maxf(_split_tick_max, tick_ms)
		if _split_log.size() < SPLIT_LOG_MAX:
			_split_log.append({"frame": _tk_frame, "ms": tick_ms, "split_ms": _tk_split, "parts": _tk_parts, "pieces": _tk_pieces, "cells_max": _tk_cells_max})
	elif total > 0.0:
		_record(Slot.TICK, total)
	_tk_split = 0.0
	_tk_pieces = 0
	_tk_parts = 0
	_tk_cells_max = 0
	_tk_dropped = 0
	_tk_checked = false
	_tk_frame = -1


## Split ticks (ticks in which a hull split made a piece body) closed so far (an open tick is not counted yet).
static func live_split_count() -> int:
	return _split_count


## Percentile `q` (0..1) of `slot` in ms: the upper edge of the bucket that holds it, never above the maximum.
static func live_percentile(slot: int, q: float) -> float:
	if _n.is_empty() or _n[slot] == 0:
		return 0.0
	var n := _n[slot]
	var need := maxi(int(ceilf(q * float(n))), 1)
	var acc := 0
	var h := _hist[slot]
	for i in HIST_N:
		acc += h[i]
		if acc >= need:
			return minf(HIST_MIN_MS * pow(HIST_RATIO, float(i)), _max[slot])
	return _max[slot]


## Everything the live slots recorded since `live_start`:
## {"ticks": physics frames since the start, "slots": {NAME: {n, sum_ms, mean_tick_ms, p50, p95, p99, max}},
##  "split": {count, max_ms, tick_max_ms, checks, drops, pieces, log}}.
## `n` counts the ticks in which the slot ran, `mean_tick_ms` is the slot's cost spread over all ticks. TICK covers the
## ticks without a split tick. "split" (B7, since S15): `count` = ticks in which a split made a piece body, `max_ms` the biggest
## INCLUSIVE split cost of such a tick (summed over the bodies), `tick_max_ms` the biggest sum of all slots of such a tick (the old
## meaning of `max_ms`), `checks` = ticks in which a body ran its split search (any removed cell), `drops` = ticks in which a part
## separated without making a body, `pieces` = piece bodies made; each log entry has frame, ms (all slots), split_ms, parts, pieces,
## cells_max.
static func live_snapshot() -> Dictionary:
	if _n.is_empty():
		live_reset()
	live_flush()
	var ticks := maxi(Engine.get_physics_frames() - _start_frame, 1)
	var slots := {}
	for s in range(FIRST_LIVE, Slot.size()):
		slots[Slot.keys()[s]] = {
			"n": _n[s], "sum_ms": _sum[s], "mean_tick_ms": _sum[s] / float(ticks),
			"p50": live_percentile(s, 0.5), "p95": live_percentile(s, 0.95), "p99": live_percentile(s, 0.99), "max": _max[s],
		}
	return {"ticks": ticks, "slots": slots, "split": {"count": _split_count, "max_ms": _split_max, "tick_max_ms": _split_tick_max,
		"checks": _split_checks, "drops": _split_drops, "pieces": _split_pieces, "log": _split_log.duplicate(true)}}


## The snapshot as text lines, one per slot (soak logs).
static func live_table() -> String:
	var snap := live_snapshot()
	var lines := PackedStringArray()
	var sp := snap["split"] as Dictionary
	lines.append("PROBE ticks=%d split_ticks=%d split_max_ms=%.1f checks=%d drops=%d pieces=%d" % [snap["ticks"], sp["count"], sp["max_ms"], sp["checks"], sp["drops"], sp["pieces"]])
	lines.append("PROBE %-10s %8s %9s %9s %9s %9s %9s" % ["slot", "n", "p50", "p95", "p99", "max", "mean/tick"])
	var slots := snap["slots"] as Dictionary
	for k: String in slots:
		var r := slots[k] as Dictionary
		lines.append("PROBE %-10s %8d %9.4f %9.4f %9.4f %9.4f %9.4f" % [k, r["n"], r["p50"], r["p95"], r["p99"], r["max"], r["mean_tick_ms"]])
	return "\n".join(lines)


func _ready() -> void:
	inst = self
	process_priority = 1000
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	_vp = get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(_vp, true)
	_last_us = Time.get_ticks_usec()
	RenderingServer.frame_pre_draw.connect(_on_pre_draw)
	RenderingServer.frame_post_draw.connect(_on_post_draw)
	_first = PerfFirst.new()
	_first.probe = self
	get_parent().add_child.call_deferred(_first)
	print("PERF vsync_mode=%d" % DisplayServer.window_get_vsync_mode())
	_last_phys = Engine.get_physics_frames()


func _on_pre_draw() -> void:
	_pre_draw_us = Time.get_ticks_usec()


func _on_post_draw() -> void:
	_draw_us = Time.get_ticks_usec() - _pre_draw_us


func _process(_delta: float) -> void:
	var now := Time.get_ticks_usec()
	var phys_now := Engine.get_physics_frames()
	var ticks := phys_now - _last_phys
	var row := {
		"phase": phase,
		"mark": mark,
		"frame_ms": float(now - _last_us) * 0.001,
		"script_ms": float(now - _first_us) * 0.001 if _first_us > 0 else 0.0,
		"draw_ms": float(_draw_us) * 0.001,
		"process_ms": Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
		"physics_ms": Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
		"ticks": ticks,
		"render_cpu_ms": RenderingServer.viewport_get_measured_render_time_cpu(_vp),
		"render_gpu_ms": RenderingServer.viewport_get_measured_render_time_gpu(_vp),
		"draw_calls": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
		"objects": Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME),
		"primitives": Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME),
		"remesh_ms": _acc[Slot.REMESH],
		"collider_ms": _acc[Slot.COLLIDER],
		"split_ms": _acc[Slot.SPLIT],
		"ai_ms": _acc[Slot.AI],
		"ctrl_ms": _acc[Slot.CTRL],
		"chunks": _acc[Slot.CHUNKS],
		"worker_mesh_ms": _acc[Slot.WORKER],
		"jobs_in_flight": VoxelBody.jobs_in_flight,
	}
	# TIME_PHYSICS_PROCESS is the cost of one tick; a frame may have run several.
	row["physics_total_ms"] = (row["physics_ms"] as float) * float(ticks)
	row["idle_ms"] = maxf((row["frame_ms"] as float) - (row["script_ms"] as float) - (row["physics_total_ms"] as float) - (row["draw_ms"] as float), 0.0)
	_acc.fill(0.0)
	_last_us = now
	_last_phys = phys_now
	_rows.append(row)


## Writes `<out_dir>/perf.json` and prints the summary. Call once at the end of a run.
func finish(out_dir: String) -> void:
	var f := FileAccess.open(out_dir.path_join("perf.json"), FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(_rows))
		f.close()
	var size := DisplayServer.window_get_size()
	print("PERF run frames=%d window=%dx%d adapter=%s" % [_rows.size(), size.x, size.y, RenderingServer.get_video_adapter_name()])
	print("PERF note: script_ms = first _process of the frame to probe _process; draw_ms = frame_pre_draw to frame_post_draw; idle_ms = frame - script - physics - draw (waiting, present, engine overhead); process_ms/physics/render values are the engine's last measured value (up to 1-2 frames old); remesh/collider include nested piece setup, split_ms excludes it")
	var order: Array[String] = []
	for r in _rows:
		if not (r["phase"] in order):
			order.append(r["phase"])
	for p in order:
		_print_block(p, _rows.filter(func(r: Dictionary) -> bool: return r["phase"] == p))
	_print_block("TOTAL", _rows)


func _print_block(label: String, rows: Array) -> void:
	if rows.is_empty():
		return
	print("PERF == %s  frames=%d" % [label, rows.size()])
	print("PERF %-18s %9s %9s %9s %9s %9s" % ["metric", "mean", "p50", "p95", "p99", "max"])
	for c in SUMMARY:
		var v := PackedFloat64Array()
		for r: Dictionary in rows:
			v.append((r[c] as float))
		var s := _stats(v)
		print("PERF %-18s %9.2f %9.2f %9.2f %9.2f %9.2f" % [c, s[0], s[1], s[2], s[3], s[4]])
	var frame := _mean(rows, "frame_ms")
	if frame > 0.0:
		print("PERF share of mean frame time: script %.0f%%  physics %.0f%%  draw(pre->post, incl. present) %.0f%%  idle/wait %.0f%%  | render_gpu %.0f%%  render_cpu %.0f%%  (fps %.1f)" % [
			100.0 * _mean(rows, "script_ms") / frame, 100.0 * _mean(rows, "physics_total_ms") / frame,
			100.0 * _mean(rows, "draw_ms") / frame, 100.0 * _mean(rows, "idle_ms") / frame,
			100.0 * _mean(rows, "render_gpu_ms") / frame, 100.0 * _mean(rows, "render_cpu_ms") / frame, 1000.0 / frame])


func _mean(rows: Array, c: String) -> float:
	var s := 0.0
	for r: Dictionary in rows:
		s += (r[c] as float)
	return s / maxf(rows.size(), 1.0)


## [mean, p50, p95, p99, max]
func _stats(v: PackedFloat64Array) -> Array[float]:
	var n := v.size()
	var sum := 0.0
	for x in v:
		sum += x
	v.sort()
	return [sum / n, _pct(v, 0.5), _pct(v, 0.95), _pct(v, 0.99), v[n - 1]]


func _pct(sorted: PackedFloat64Array, q: float) -> float:
	return sorted[clampi(int(ceilf(q * sorted.size())) - 1, 0, sorted.size() - 1)]


## Stamps the start of the frame's script phase (lowest process priority runs first).
class PerfFirst extends Node:
	var probe: PerfProbe

	func _ready() -> void:
		process_priority = -1000

	func _process(_delta: float) -> void:
		probe._first_us = Time.get_ticks_usec()
