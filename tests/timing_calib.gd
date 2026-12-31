extends RefCounted
## Load calibration for wall-clock guards in tests (N1-gate-solid).
## A guard like "tick <= 1.5 ms" is a regression catcher, but on a shared or loaded machine (a runner at load 30-100,
## the gate running 6-8 tests at once) the same code takes 2-5x longer and the guard goes red without any regression.
## `factor()` times a fixed GDScript workload IN THE SAME PROCESS right now and divides by its time on an idle machine
## (REF_MS): 1.0 when the machine is as fast as the reference or faster, more when it is slower, capped at CAP so a real
## 10x regression is still caught. A guard compares against `limit(x)` = x * factor() instead of a blindly raised number.
## Usage: const TimingCalib := preload("res://tests/timing_calib.gd") ... ms <= TimingCalib.limit(1.5)

## Median time of the workload on an idle PC (at load 2: min 4.20, median 4.2-4.5 ms; the earlier 7.4 was measured at load 7, i.e. already slowed).
const REF_MS := 4.3
## Largest slowdown the calibration may excuse. A 10x regression still fails at CAP 6.
const CAP := 6.0
const RUNS := 9


## One workload run in ms: float arithmetic over a packed array, dictionary inserts, Vector3 math (what the guarded code does).
static func _workload_ms() -> float:
	var t0 := Time.get_ticks_usec()
	var a := PackedFloat32Array()
	a.resize(2048)
	var acc := 0.0
	for r in 40:
		for i in 2048:
			a[i] = a[i] * 0.5 + float(i) * 0.001 + float(r)
			acc += a[i]
	var d := {}
	for i in 1500:
		d[i] = acc + float(i)
	var v := Vector3.ONE
	for i in 4000:
		v = (v + Vector3(float(i), 1.0, 2.0)).normalized() * 1.5
	if acc < -1.0 or d.size() != 1500 or v.length() < 0.0:  # keeps the work observable
		return -1.0
	return float(Time.get_ticks_usec() - t0) / 1000.0


## Machine-class slack from VOXELRAUM_TIMING_SLACK (default 1.0). The workload above runs out of cache; the guarded code
## (econ tick, turret system) does not, so on slower cores with smaller caches it slows more than the workload does.
## A runner on small cores (since 2026-12-12)
## measured factor 1.56-1.59 but econ tick p95 about 2x the reference figure, so its job sets 1.5. Budgets themselves are
## measured in the quiet window (plan-sandbox-track S9/Q1) and by the nightly soak, not by these regression catchers.
static func slack() -> float:
	var v := OS.get_environment("VOXELRAUM_TIMING_SLACK")
	return maxf(1.0, v.to_float()) if v.is_valid_float() else 1.0


## Current slowdown against the idle reference: 1.0 .. CAP, times the machine-class slack.
static func factor() -> float:
	var t: Array[float] = []
	for i in RUNS:
		t.append(_workload_ms())
	t.sort()
	return clampf(t[RUNS / 2] / REF_MS, 1.0, CAP) * slack()


## A guard limit in ms, scaled to the current machine load.
static func limit(ms: float) -> float:
	return ms * factor()
