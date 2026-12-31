class_name WorkPlacer
extends Node
## "Mark the place" of a great work, in flight (docs/plan-sandbox-6-works.md): the ghost of the finished thing stands before
## the ship, turns with it and says why a spot will not do; the confirm key puts it down through "place_work". Beside a
## work that still takes goods the same key hands them over from the hold. `WorkHud` writes what it says.

const CHECK_GAP := 0.2
## The ghost stands this many of its radii ahead, and a little more.
const AHEAD := 1.6
const AHEAD_MORE_M := 150.0

var works: GreatWorks
var active := false
var kind := ""
## The other end of a gate (`GreatWorks.place_refusal`), "" for the others.
var to := ""
var spot := Vector3.ZERO
var yaw := 0.0
## Why the spot will not do, "" when the key puts the work down there.
var why := ""

var _ghost: WorkSite
var _mat: StandardMaterial3D
var _wait := 0.0


func start(p_kind: String, p_to: String) -> void:
	stop()
	if ShipCommands.refusal(works.main) != "" or not GreatWorks.NAMES.has(p_kind):
		return
	kind = p_kind
	to = p_to
	why = ""
	active = true
	_wait = 0.0
	works.warm()


func stop() -> void:
	active = false
	if _ghost != null:
		_ghost.queue_free()
		_ghost = null


func _process(delta: float) -> void:
	if active:
		follow(delta)


func follow(delta: float) -> void:
	var p := works.main.player
	if p == null or not is_instance_valid(p) or not p.alive:
		stop()
		return
	if not works.ready_to_draw():
		return
	var plan := works.plan(kind)
	if _ghost == null:
		_ghost = WorkSite.new()
		_ghost.name = "WorkGhost"
		_mat = OutpostPlacer.ghost_material()
		OutpostPlacer.tint(_mat, false)
		_ghost.setup(plan, _mat)
		add_child(_ghost)
		_wait = 0.0
	var ahead := -p.global_basis.z
	spot = p.centre_world() + ahead * (plan.radius_m * AHEAD + AHEAD_MORE_M)
	if Vector2(ahead.x, ahead.z).length_squared() > 0.01:   # straight up or down it keeps the heading it had
		yaw = atan2(-ahead.x, -ahead.z)
	_ghost.place(spot, yaw)
	_ghost.follow(plan.order.size(), GreatWorks.STAGES, false)
	_wait -= delta
	if _wait <= 0.0:
		judge()


func judge() -> void:
	_wait = CHECK_GAP
	why = works.place_refusal(kind, works.main.state.current_system, spot, to)
	if _mat != null:
		OutpostPlacer.tint(_mat, why == "")


func confirm() -> bool:
	judge()
	if why != "":
		return false
	var args := {"kind": kind, "pos": [spot.x, spot.y, spot.z], "yaw": yaw}
	if to != "":
		args["to"] = to
	var r := Commands.of(works.main).submit("local", "place_work", args, "ui")
	if not r.ok:
		why = r.reason
		return false
	var name_of := GreatWorks.NAMES[kind] as String
	stop()
	_say("%s marked. Bring goods: the station menu lists them." % name_of, true)
	return true


## The work the confirm key would supply from the hold: in reach, still taking something that is aboard; {} when none.
func to_supply() -> Dictionary:
	var m := works.main
	if m.state.works.is_empty() or not works.ready_to_draw():
		return {}
	for work in GreatWorks.all(m.state):
		if not works.in_reach(work):
			continue
		for item: String in GreatWorks.missing(work):
			if m.state.creative or m.player.hold_units(item) > 0.0:
				return work
	return {}


## The keys of placing and of handing over. True when the event was one of them.
func handle(event: InputEvent) -> bool:
	if active:
		if event.is_action_pressed("pause"):
			stop()
			return true
		if event.is_action_pressed("build_confirm"):
			confirm()
			return true
		return false
	if not event.is_action_pressed("build_confirm") or ShipCommands.refusal(works.main) != "":
		return false
	var work := to_supply()
	if work.is_empty():
		return _deliver_to_site()
	var r := Commands.of(works.main).submit("local", "supply_work", {"work": work["id"], "from": "hold"}, "ui")
	if not r.ok:
		_say(r.reason, false)
	else:
		_say("%s: %d units handed over" % [GreatWorks.title(work), roundi(r.data["taken"] as float)], true)
	return true


## The same key at a faction's building site sells it what its stage takes.
func _deliver_to_site() -> bool:
	var m := works.main
	var site := SiteInfo.to_deliver(m)
	if site.is_empty():
		return false
	var r := Commands.of(m).submit("local", "deliver_site", {"site": site["id"]}, "ui")
	SiteInfo.forget()
	if not r.ok:
		_say(r.reason, false)
	else:
		_say("%s: %d units delivered, %s paid" % [FactionSites.title(site), roundi(r.data["taken"] as float),
				Hud.format_credits(r.data["credits"] as int)], true)
	return true


func _say(text: String, good: bool) -> void:
	works.main.events.notify.emit(text, WorldEvents.Level.INFO if good else WorldEvents.Level.WARN, "")


func _unhandled_input(event: InputEvent) -> void:
	var m := works.main
	if (m.build != null and m.build.active) or UiModal.is_open() or m.autoplay_dir != "" or m.observer:
		return
	if handle(event):
		get_viewport().set_input_as_handled()
