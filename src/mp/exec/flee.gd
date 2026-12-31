class_name FleeExec
extends IntentExecutor
## `flee {from = nearest hostile}`: boost away from the threat. If a friendly dock lies in the half-space away from the
## threat the ship runs for it (the `go_dock` executor) and is done when docked; otherwise it flies straight away.
## Done at 2500 m from the threat, when docked, or when the threat is gone. Fire is off while it runs. A duel has no dock to run to,
## and there flee also ends before the arena does.

const SAFE_M := 2500.0
const RUN_M := 1500.0
const RESCAN_TICKS := 30
## Boost only while the heading is this close to the wanted one (cosine).
const BOOST_ALIGN := 0.8

var _dock := GoDockExec.new()


func validate(ctx: AutopilotCtx, args: Dictionary) -> CmdResult:
	if args.has("from"):
		var b := ctx.body(args["from"] as int)
		return null if b != null and b != ctx.ship else CmdResult.fail("invalid_target", "No such body (ids change after a jump).")
	return null if _threat_of(ctx, args) != null else CmdResult.fail("invalid_target", "There is nothing to flee from.")


func start(ctx: AutopilotCtx, it: Intent) -> void:
	it.phase = "away"
	it.scratch["threat"] = _threat_of(ctx, it.args)
	it.scratch["scan"] = 0


func tick(ctx: AutopilotCtx, it: Intent, delta: float) -> void:
	var t := FirePolicy.live(it.scratch.get("threat", null))
	var ts := t as Ship
	if t == null or not is_instance_valid(t) or not t.is_inside_tree() or (ts != null and not ts.alive):
		it.reason = "The threat is gone."
		it.state = Intent.State.DONE
		return
	var s := ctx.ship
	if ctx.seat.docked_at != "":
		it.reason = "Docked."
		it.progress = 1.0
		it.state = Intent.State.DONE
		return
	FirePolicy.cease(s)
	var pos := s.global_position
	var tpos := Sensors.pos_of(t)
	var dist := pos.distance_to(tpos)
	if dist >= SAFE_M:
		it.reason = "Clear of the threat."
		it.progress = 1.0
		it.state = Intent.State.DONE
		return
	it.progress = clampf(dist / SAFE_M, 0.0, 1.0)
	it.goal_dist_m = SAFE_M - dist
	var away := (pos - tpos) / maxf(dist, 1e-3)
	if Duel.at_edge(ctx.main, ctx.seat.id, pos, away):
		it.reason = "The arena ends here: turn and fight."
		it.state = Intent.State.DONE
		return
	var scan := it.scratch["scan"] as int
	if scan <= 0:
		it.scratch["scan"] = RESCAN_TICKS
		if it.scratch.get("sub", null) == null:
			_pick_dock(ctx, it, pos, away)
	else:
		it.scratch["scan"] = scan - 1
	var sub := it.scratch.get("sub", null) as Intent
	if sub != null:
		_dock.tick(ctx, sub, delta)
		if sub.state == Intent.State.FAILED:
			it.scratch["sub"] = null   # the dock is no way out: just run
		elif sub.state == Intent.State.DONE:
			it.reason = "Docked."
			it.state = Intent.State.DONE
			return
		else:
			it.phase = "to dock"
			s.cmd_boost = sub.goal_dist_m > 400.0 and _aligned(s, sub, ctx)
			return
	it.phase = "away"
	ctx.fly_past(pos + away * RUN_M, 160.0, false, [t])
	s.cmd_boost = (-s.global_transform.basis.z).dot(away) > BOOST_ALIGN


## The threat: `from`, else the nearest hostile ship in sight, else whoever hit the ship last.
func _threat_of(ctx: AutopilotCtx, args: Dictionary) -> VoxelBody:
	if args.has("from"):
		return ctx.body(args["from"] as int)
	var s := ctx.ship
	for b in Sensors.contacts(s):
		if b is Ship and Sensors.is_hostile(s, b) and (b as Ship).alive:
			return b
	var by: Variant = s.last_hit_by   # may be freed by now: it is checked before it is cast
	if is_instance_valid(by):
		var last := by as Ship
		if last != null and last.alive and last.is_inside_tree() and last != s:
			return last
	return null


## The nearest friendly dock in the half-space away from the threat starts a go_dock sub-intent.
func _pick_dock(ctx: AutopilotCtx, it: Intent, pos: Vector3, away: Vector3) -> void:
	if Duel.holds(ctx.main, ctx.seat.id):
		return
	var best := ""
	var best_d := INF
	for b in Sensors.stations_in_system(ctx.ship):
		var ns := b as NpcStation
		var sid: String = ctx.main.outposts.id_of(b as Station) if b is Station and ctx.main.outposts != null else ""
		if sid == "":
			sid = "home"
		if ns != null:
			if ns.kind == NpcStation.Kind.WRECK or Sensors.is_hostile(ctx.ship, ns) \
					or Trade.refusal(ctx.main.state, ns.entry) != "":
				continue
			sid = ns.station_id
		var off := Sensors.pos_of(b) - pos
		var d := off.length()
		if d < 1.0 or off.dot(away) <= 0.0:
			continue
		if d < best_d:
			best_d = d
			best = sid
	if best == "":
		return
	var sub := Intent.new()
	sub.name = "go_dock"
	sub.args = {"station": best}
	sub.seat_id = ctx.seat.id
	_dock.start(ctx, sub)
	it.scratch["sub"] = sub


func _aligned(s: Ship, _sub: Intent, _ctx: AutopilotCtx) -> bool:
	return s.cmd_has_target and (-s.global_transform.basis.z).dot(-s.cmd_target.z) > BOOST_ALIGN
