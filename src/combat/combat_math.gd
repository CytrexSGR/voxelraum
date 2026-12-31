class_name CombatMath
## Pure aiming and guidance maths for Combat 2 (no scene access, unit-tested).


## Aim point for a shot of muzzle speed `speed` (relative to the shooter) from `p`, while the shooter moves
## with `v` and the target at `tp` moves with `tv`: the projectile flies with `v + speed * dir`, so firing
## along `(result - p)` hits a target that keeps its velocity. For `v == 0` the result is the plain
## intercept point. Falls back to `tp` when there is no solution (target outruns the shot, no speed).
static func intercept(p: Vector3, v: Vector3, tp: Vector3, tv: Vector3, speed: float) -> Vector3:
	if speed <= 0.0:
		return tp
	var r := tp - p
	var w := tv - v
	# |r + w t| = speed t  ->  (w.w - s^2) t^2 + 2 (r.w) t + r.r = 0
	var a := w.dot(w) - speed * speed
	var b := 2.0 * r.dot(w)
	var c := r.dot(r)
	var t := -1.0
	if absf(a) < 1e-9:
		if absf(b) > 1e-12:
			t = -c / b
	else:
		var disc := b * b - 4.0 * a * c
		if disc >= 0.0:
			var sq := sqrt(disc)
			var t1 := (-b - sq) / (2.0 * a)
			var t2 := (-b + sq) / (2.0 * a)
			var lo := minf(t1, t2)
			var hi := maxf(t1, t2)
			t = lo if lo > 0.0 else hi
	if t <= 0.0 or is_nan(t) or is_inf(t):
		return tp
	return p + r + w * t


## True proportional navigation: lateral acceleration `n * closing_speed * (los_rate x los)`, zero when the
## target is not closing or the missile sits on it. `n` is the navigation constant (4 in Combat 2).
static func pn_accel(mp: Vector3, mv: Vector3, tp: Vector3, tv: Vector3, n: float) -> Vector3:
	var r := tp - mp
	var d2 := r.length_squared()
	if d2 < 1e-9:
		return Vector3.ZERO
	var d := sqrt(d2)
	var los := r / d
	var vr := tv - mv
	var vc := -r.dot(vr) / d
	if vc <= 0.0:
		return Vector3.ZERO
	var omega := r.cross(vr) / d2
	return omega.cross(los) * (n * vc)


## First parameter t in [0, 1] at which the segment `a` -> `b` enters the ellipsoid (centre, axes = columns
## of `basis`, half extents `semi`), or -1 when it misses or starts inside (a shot that starts inside a
## bubble never hits it).
static func segment_ellipsoid(a: Vector3, b: Vector3, centre: Vector3, basis: Basis, semi: Vector3) -> float:
	var inv := basis.orthonormalized().inverse()
	var sa := inv * (a - centre)
	var sb := inv * (b - centre)
	sa = Vector3(sa.x / semi.x, sa.y / semi.y, sa.z / semi.z)
	sb = Vector3(sb.x / semi.x, sb.y / semi.y, sb.z / semi.z)
	var d := sb - sa
	var c := sa.dot(sa) - 1.0
	if c <= 0.0:
		return -1.0
	var qa := d.dot(d)
	if qa < 1e-18:
		return -1.0
	var qb := sa.dot(d)
	var disc := qb * qb - qa * c
	if disc < 0.0:
		return -1.0
	var t := (-qb - sqrt(disc)) / qa
	if t < 0.0 or t > 1.0:
		return -1.0
	return t
