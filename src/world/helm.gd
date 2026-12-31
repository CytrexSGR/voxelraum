class_name Helm
extends Node
## "Fly there" for the player: hands his own ship to an intent (`travel`, `go_dock`, `fly_to`, `mine`) under his own
## seat and takes it back. The goal is the navigation target (middle mouse button or system map), else the set route,
## else home. A course to a system with a station of his ends docked at it.
## Any flight key, or the key again, takes over at once; the camera stays free (`PlayerController.free_cam`).
## Child of `Autopilots`. The shuttle has its own way home (`Escape.fly_home`).

const SEAT := "local"
const SHIP_STOP_M := 200.0
const POINT_STOP_M := 50.0

var main: Main
var _intent: Intent
var _label := ""
## Said after the order's own report when it ends well (`NavTarget.after`).
var _after := ""


static func of(m: Main) -> Helm:
	var ap := Autopilots.of(m)
	return ap.get_node_or_null("Helm") as Helm if ap != null else null


## True while the autopilot flies the player's ship for him.
func active() -> bool:
	return _intent != null


## The intent it runs, null when none.
func intent() -> Intent:
	return _intent


func _unhandled_input(event: InputEvent) -> void:
	if Main.observer or main == null or not event.is_action_pressed(&"fly_there") or event.is_echo():
		return
	if UiModal.is_open() or StartScreen.title_open:
		return
	# The same key picks the next paint colour while building.
	if main.build != null and main.build.active:
		return
	var f := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	if f is LineEdit or f is TextEdit:
		return
	get_viewport().set_input_as_handled()
	if active():
		stop("Autopilot off")
	else:
		fly_there()


## Starts for the navigation target, else the set route. A refusal says why in a notice and changes nothing.
func fly_there() -> CmdResult:
	var why := _refusal()
	var order := {} if why != "" else goal()
	if why == "":
		why = order.get("why", "") as String
	if why != "":
		return _refuse(why)
	var r := _go(order)
	if r.ok and order.has("note"):
		_notice(order["note"] as String, WorldEvents.Level.INFO)
	return r


## The galaxy map's button: along the lanes to `system_id`, whatever the navigation target is.
func fly_route(system_id: int, station := "") -> CmdResult:
	var why := _refusal()
	if why != "":
		return _refuse(why)
	return _go(_route_order(system_id, station))


## The order the key would give now: {"cmd", "args", "label"} ("note" = what to say on the way), or {"why"} when
## there is nothing to fly to.
func goal() -> Dictionary:
	var nav := main.nav
	var cur := main.state.current_system
	if nav != null and nav.valid(cur):
		if nav.kind == MapMath.K_STATION and Autopilots.of(main).ctx_of(main.seats.get_seat(SEAT)).station_body(nav.key) != null:
			return _travel(cur, nav.key, nav.label)
		if nav.kind == MapMath.K_GATE:
			for g: Gate in main.system.all_gates():
				if g.gate_id == nav.key:
					return _route_order(g.to_system)
		var body := nav.node() as VoxelBody
		if body == null:
			var p := nav.pos()
			return {"cmd": "fly_to", "args": {"pos": [p.x, p.y, p.z], "stop_m": POINT_STOP_M}, "label": nav.label}
		var id := NetIds.of(main).id_of(body)
		if _errand(body):
			var item := Economy.item_name(nav.ore)
			return {"cmd": "mine", "args": {"rock": id, "ore": nav.ore}, "label": "mining " + item, "after": nav.after}
		if would_mine(body):
			return {"cmd": "mine", "args": {"rock": id}, "label": "mining " + nav.label}
		var args := {"body": id}
		if body is Ship:
			args["stop_m"] = SHIP_STOP_M
		return {"cmd": "fly_to", "args": args, "label": nav.label}
	# Goods for a buyer, or the way to the shop: a loaded save has no navigation target, the run is kept.
	var run := Trade.run_target(main.state, main.player)
	if run != "" and Trade.system_of(run) >= 0:
		var entry := Trade.entry_of(main.state, run)
		return _travel(Trade.system_of(run), run, Trade.station_title(main.state, entry) if not entry.is_empty() else "the buyer")
	var route := main.state.route_target
	if route >= 0 and route != cur:
		return _route_order(route)
	return _way_home()


## His own station in `system_id`: the home station, else his outpost there; "" without one.
func own_station(system_id: int) -> String:
	if system_id == main.state.galaxy.home_id:
		return "" if main.home_keeper != null and main.home_keeper.lost else "home"
	return GalaxyMap.outpost_in(main.state, system_id)


## Without a target the key means home.
func _way_home() -> Dictionary:
	var home := main.state.galaxy.home_id
	var station := own_station(home)
	var pick := InputSetup.expand("with {pick_target} or on the map, or set a route")
	if station == "":
		return {"why": "No target: pick one " + pick}
	if main.state.current_system == home and main.docked_at == station:
		return {"why": "No target: you are at home. Pick one " + pick}
	var order := _travel(home, station, "Home")
	order["note"] = "No target: flying home"
	return order


## True when the key would mine `body` instead of flying to it: a rock or a wreck in mining mode, or the rock of an
## ore errand in any mode.
func would_mine(body: VoxelBody) -> bool:
	if body == null:
		return false
	return _errand(body) or (main.player.mode == Ship.Mode.MINING and (Sensors.kind_of(body) == "rock" or Salvage.of(body) != null))


func _errand(body: VoxelBody) -> bool:
	return main.nav != null and main.nav.ore != "" and main.nav.node() == body and Sensors.kind_of(body) == "rock"


## Takes the ship back and ends the order. No-op when it is not flying.
func stop(note := "") -> void:
	if _intent == null:
		return
	_intent = null
	var ap := Autopilots.of(main)
	if ap != null and ap.current(SEAT) != null:
		ap.cancel(SEAT, "control taken back")
	if main.ctrl != null and main.ctrl.driver == SEAT:
		main.ctrl.set_driver("")
	if note != "":
		_notice(note, WorldEvents.Level.INFO)


## The HUD line while it flies, "" otherwise.
func status_line() -> String:
	if _intent == null:
		return ""
	var gates := 0
	var secs := -1.0
	if _intent.name == "travel":
		gates = TravelExec.gates_left(_intent)
		secs = TravelExec.eta_s(_intent)
	elif _intent.name == "fly_to" and _intent.goal_dist_m >= 0.0:
		secs = _intent.goal_dist_m / (Tuning.g().max_speed * 0.8)
	var text := "Autopilot: " + _label
	if gates > 0:
		text += ", %d gate%s" % [gates, "" if gates == 1 else "s"]
	if secs >= 0.0:
		text += ", less than a minute" if secs < 50.0 else ", about %d min" % maxi(roundi(secs / 60.0), 1)
	return text + ". Any flight key takes over."


## The order to system `system_id`, to dock at `station` there, else at his own station there if he has one.
func _route_order(system_id: int, station := "") -> Dictionary:
	if station == "":
		station = own_station(system_id)
	var label: String = main.state.galaxy.get_system(system_id).name
	if Outposts.is_id(station):
		label = Outposts.entry(main.state, station).get("name", label) as String
	return _travel(system_id, station, label)


func _travel(system_id: int, station: String, label: String) -> Dictionary:
	var args := {"system": system_id}
	if station != "":
		args["station"] = station
	return {"cmd": "travel", "args": args, "label": label}


func _refusal() -> String:
	if main == null or Autopilots.of(main) == null or main.seats == null or main.seats.get_seat(SEAT) == null:
		return "No autopilot here"
	var p := main.player
	if p == null or not is_instance_valid(p) or not p.alive:
		return "No ship to fly"
	if active():
		return "Already flying"
	if p.is_escape:
		return InputSetup.expand("The shuttle has its own autopilot ({shuttle_home})")
	if main.build != null and main.build.active:
		return "Leave build mode first"
	if main.jump != null and main.jump.state != JumpController.State.IDLE:
		return "Not during a jump"
	if main.ctrl == null or main.ctrl.driver != "" or not main.ctrl.auto.is_empty():
		return "The controls are not free"
	return ""


func _go(order: Dictionary) -> CmdResult:
	var cmd := order["cmd"] as String
	var cmds := Commands.of(main)
	# Everything but `travel` expects a ship that is out in space.
	if cmd != "travel" and main.docked_at != "":
		var out := cmds.submit(SEAT, "undock", {}, "ui")
		if not out.ok:
			return _refuse(out.reason)
	main.ctrl.set_driver(SEAT)
	if main.ctrl.driver != SEAT:
		return _refuse("The controls could not be handed over")
	main.ctrl.free_cam = true
	var r := cmds.submit(SEAT, cmd, order["args"] as Dictionary, "ui")
	if not r.ok:
		main.ctrl.set_driver("")
		return _refuse(r.reason)
	_intent = Autopilots.of(main).current(SEAT)
	_label = order["label"] as String
	_after = order.get("after", "") as String
	if not main.ctrl.takeover_requested.is_connected(_on_takeover):
		main.ctrl.takeover_requested.connect(_on_takeover)
	return r


func _on_takeover() -> void:
	stop("Autopilot off: you have the controls")


## The order ended by itself, or something else took the ship: the controls go back and he hears how it went.
func _process(_delta: float) -> void:
	if _intent == null:
		return
	if main.build != null and main.build.active:
		stop("Autopilot off")
		return
	var lost := main.ctrl.driver != SEAT or main.player == null or not is_instance_valid(main.player) or not main.player.alive \
			or main.player.is_escape
	if not lost and _intent.state == Intent.State.ACTIVE:
		return
	var it := _intent
	stop()
	match it.state:
		Intent.State.FAILED:
			_notice("Autopilot stopped: %s" % it.reason, WorldEvents.Level.WARN)
		Intent.State.DONE:
			var done := it.reason if it.reason != "" else "Arrived: %s." % _label
			_notice("Autopilot: %s" % (done if _after == "" else "%s %s" % [done, _after]), WorldEvents.Level.INFO)


func _refuse(why: String) -> CmdResult:
	_notice(why, WorldEvents.Level.INFO)
	return CmdResult.fail("refused", why)


func _notice(text: String, level: int) -> void:
	main.events.notify.emit(text, level, "")
