class_name Escape
extends Node
## The player's base shuttle and the wrecks (docs/plan-day-shuttle.md). When the player's ship is disabled (core gone,
## no thruster left, hull at `player_disable_hull`, or Backspace held) its crew leaves in the base shuttle: a
## small indestructible ship nobody auto-targets, without life support. The broken ship becomes a Wreck that
## dissolves after a while. Docked at a friendly station, the shuttle is replaced by the player's own design again for
## a fee; without the fee, or with another ship of his there, the lost one goes on his list (`Hangar`). Child of `Main` ("Escape"); without it (or with `Tuning.escape_enabled` off) the old death path runs.

## Seconds a "hostile station" notice stays quiet after the last one.
const NOTICE_GAP_S := 4.0
## The seat whose autopilot flies the shuttle home (the player's own).
const HOME_SEAT := "local"

var main: Main

## The live base shuttle while the player flies it (null otherwise).
var shuttle: Ship = null

var _fee := 0
var _design: VoxelGrid = null
var _cockpit := Vector3.ZERO
var _voxel := 0.5
var _mode := Ship.Mode.MINING
## `HullSkin.record` of the broken ship: the rebuilt one wears its skin again.
var _skin := {}
## Cargo of a ship lost at a friendly dock: carried straight into the rebuilt ship (no wreck is made).
var _carry_cargo: Dictionary = {}
var _carry_goods: Dictionary = {}
## The broken ship carried something (decides whether the notice says "cargo lost").
var _had_cargo := false
var _wreck: Wreck = null
## Units of ore and goods the player's ship left in its wreck at the eject (0 once rebuilt).
var _ejected_units := 0.0
## The go_dock intent of "fly home" while it runs (null otherwise) and the name of its dock.
var _home_intent: Intent = null
var _wrecks: Array[Wreck] = []
var _pending := ""
var _hold := 0.0
var _hold_was := false
var _old: Ship = null
var _old_left := 0.0
var _nocollide_left := 0.0
var _nocollide_pair: Array[Node] = []
var _notice_cd := 0.0
## S1b: live NPC crew shuttles of this system and the time to the next rescuer search.
var _npc_shuttles: Array[Ship] = []
var _rescue_scan := 0.0
var _npc_spawned := 0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	if main == null:
		main = get_parent() as Main
	if main != null and main.events != null and not main.events.docked.is_connected(_on_docked):
		main.events.docked.connect(_on_docked)
	if main != null and main.ctrl != null and not main.ctrl.takeover_requested.is_connected(_on_takeover):
		main.ctrl.takeover_requested.connect(_on_takeover)


## False for the shuttles (and any `is_escape` ship): no automatic picker may choose them.
static func targetable(target: Node) -> bool:
	if target == null:
		return false
	return not (target is Ship and (target as Ship).is_escape)


## True while the player flies the base shuttle.
func active() -> bool:
	return is_instance_valid(shuttle) and main != null and main.player == shuttle


## The reason of a disable that waits for the end of the jump tunnel, "" otherwise.
func pending_reason() -> String:
	return _pending


## 0..1 progress of the held eject key.
func hold_fraction() -> float:
	return clampf(_hold / maxf(Tuning.g().eject_hold_s, 0.01), 0.0, 1.0)


func rescue_fee() -> int:
	return _fee


## Wrecks alive in the tree of the current system (the player's too).
func wrecks() -> Array[Wreck]:
	_prune_wrecks()
	return _wrecks.duplicate()


## The player's wreck, null when there is none.
func player_wreck() -> Wreck:
	return _wreck if is_instance_valid(_wreck) else null


## Registers a wreck for the cap `wrecks_max`: past it the farthest other wreck starts to crumble. The player's wreck
## never counts.
func add_wreck(w: Wreck) -> void:
	if w == null:
		return
	_wrecks.append(w)
	_enforce_cap()


func _enforce_cap() -> void:
	_prune_wrecks()
	var others: Array[Wreck] = []
	for w in _wrecks:
		if not w.player_wreck and not w.crumbling:
			others.append(w)
	var over := others.size() - Tuning.g().wrecks_max
	if over <= 0:
		return
	if main != null and is_instance_valid(main.player) and main.player.is_inside_tree():
		var at := main.player.global_position
		others.sort_custom(func(a: Wreck, b: Wreck) -> bool:
			return a.global_position.distance_squared_to(at) > b.global_position.distance_squared_to(at))
	for i in over:
		others[i].crumble_now()


func _prune_wrecks() -> void:
	var keep: Array[Wreck] = []
	for w in _wrecks:
		if is_instance_valid(w) and not w.is_queued_for_deletion():
			keep.append(w)
	_wrecks = keep


# --- tick --------------------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if main == null:
		return
	_notice_cd = maxf(_notice_cd - delta, 0.0)
	if _pending != "" and main.jump != null and main.jump.state != JumpController.State.TUNNEL:
		var r := _pending
		_pending = ""
		_disable_now(r)
	_tick_hold(delta)
	_tick_home()
	_tick_old(delta)
	_tick_wrecks()
	_tick_system_wrecks(delta)
	_tick_npc_shuttles(delta)


func _tick_old(delta: float) -> void:
	if _old_left > 0.0:
		_old_left -= delta
		if _old_left <= 0.0:
			if is_instance_valid(_old):
				_old.queue_free()
			_old = null
	if _nocollide_left > 0.0:
		_nocollide_left -= delta
		if _nocollide_left <= 0.0:
			_clear_nocollide()


func _clear_nocollide() -> void:
	if _nocollide_pair.size() == 2 and is_instance_valid(_nocollide_pair[0]) and is_instance_valid(_nocollide_pair[1]):
		(_nocollide_pair[0] as PhysicsBody3D).remove_collision_exception_with(_nocollide_pair[1])
		(_nocollide_pair[1] as PhysicsBody3D).remove_collision_exception_with(_nocollide_pair[0])
	_nocollide_pair.clear()


func _tick_wrecks() -> void:
	_prune_wrecks()
	# A wreck that is no longer part of the current system (the player jumped) is gone with that system.
	if is_instance_valid(_wreck) and main.system != null and not main.system.is_ancestor_of(_wreck):
		_wreck.queue_free()
		_wreck = null
	elif not is_instance_valid(_wreck):
		_wreck = null


## Backspace held in the main ship: after `eject_hold_s` the crew leaves.
func _tick_hold(delta: float) -> void:
	var down := InputMap.has_action("eject") and Input.is_action_pressed("eject")
	var why := _manual_block() if down else ""
	if down and not _hold_was and why != "" and why != "silent":
		_notice(why, WorldEvents.Level.INFO)
	_hold_was = down
	if not down or why != "":
		_hold = 0.0
		return
	_hold += delta
	if _hold >= Tuning.g().eject_hold_s:
		_hold = 0.0
		var cmds := Commands.of(main)   # mp: the key goes through the command, like an agent's eject
		if cmds != null:
			cmds.submit("local", "eject", {}, "ui")
		else:
			request_eject("manual")


## "" when a manual eject is possible, else why not ("silent": no notice).
func _manual_block() -> String:
	if not Tuning.g().escape_enabled or not is_instance_valid(main.player):
		return "silent"
	if active() or main.player.is_escape:
		return "silent"
	if not main.player.alive or not main.player.ejects:
		return "silent"
	if main.docked_at != "":
		return "Cannot eject while docked"
	if main.build != null and main.build.active:
		return "Cannot eject in build mode"
	if main.jump != null and main.jump.state == JumpController.State.TUNNEL:
		return "Cannot eject in the jump tunnel"
	if UiModal.is_open():
		return "silent"
	var f := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	if f is LineEdit or f is TextEdit:
		return "silent"
	return ""


## "" when a manual eject is possible, "silent" when it is not and says nothing, else the notice text (the eject command).
func eject_block_reason() -> String:
	return _manual_block()


## Manual eject (Backspace held, tests). False with a notice when it is refused.
func request_eject(reason := "manual") -> bool:
	if main == null:
		return false
	var why := _manual_block()
	if why != "":
		if why != "silent":
			_notice(why, WorldEvents.Level.INFO)
		return false
	var s := main.player
	s.alive = false
	s.cmd_fire = false
	on_disabled(reason, s)
	return true


# --- disable -----------------------------------------------------------------------------------

## `Ship.disabled` of the player's main ship. Handled in every state: nothing is ever left in limbo.
func on_disabled(reason: String, s: Ship) -> void:
	if main == null or s != main.player or s.is_escape or active():
		return
	if main.jump != null and main.jump.state == JumpController.State.TUNNEL:
		_pending = reason
		return
	_disable_now(reason)


func _disable_now(reason: String) -> void:
	var s := main.player
	if not is_instance_valid(s) or s.is_escape:
		return
	if main.build != null and main.build.active:
		main.build.leave()
	if main.jump != null and (main.jump.state == JumpController.State.CHARGE or main.jump.state == JumpController.State.SPOOL):
		main.jump.cancel()
	var dock := main.docked_at
	if dock != "" and _dock_friendly(dock):
		_lose_at_dock(s, dock)
	else:
		_eject(s, reason)


func _fee_of(s: Ship) -> int:
	if s.grid == null or s.design == null:
		return 0
	var q := ShipRepair.quote_grids(s.grid, s.design)
	if q.has("error"):
		return 0
	return roundi(float(q["credits"] as int) * Tuning.g().rescue_fee_factor)


## Keeps what the rebuild needs: design copy, cockpit (cell units), voxel size, mode, fee, and the snapshot of the
## broken ship (cargo emptied) in `state.ship`.
func _keep_design(s: Ship) -> void:
	_fee = main.state.price(_fee_of(s))
	_design = s.design.grown(Vector3i.ZERO, Vector3i(s.design.sx, s.design.sy, s.design.sz)) if s.design != null \
			else s.grid.grown(Vector3i.ZERO, Vector3i(s.grid.sx, s.grid.sy, s.grid.sz))
	_cockpit = (s.cockpit_local - s.origin_offset) / s.voxel_size
	_voxel = s.voxel_size
	_mode = s.mode
	_skin = HullSkin.record(s)
	_had_cargo = false
	for id: Variant in s.cargo:
		if (s.cargo[id] as float) > 0.0:
			_had_cargo = true
	for item: Variant in s.goods:
		if (s.goods[item] as float) > 0.0:
			_had_cargo = true
	var snap := main.save._ship_snapshot(s)
	snap["cargo"] = {}
	snap["goods"] = {}
	main.state.ship = snap


## Hides the broken ship at once (collision off, no bubble that could still stop a beam); freed after the handoff.
func _hide_old(s: Ship) -> void:
	_hide_body(s)
	_old = s
	_old_left = Tuning.g().wreck_handoff_s


func _hide_body(s: Ship) -> void:
	s.visible = false
	s.collision_layer = 0
	s.collision_mask = 0
	s.cmd_thrust = Vector3.ZERO
	s.cmd_fire = false
	if s.shield != null and is_instance_valid(s.shield):
		var sh := s.shield
		if sh.get_parent() != null:
			sh.get_parent().remove_child(sh)
		sh.queue_free()
		s.shield = null


func _eject(s: Ship, reason: String) -> void:
	_keep_design(s)
	var up := s.global_basis.y.normalized()
	var pos := s.com_world() if s.grid != null and s.grid.count > 0 else s.global_position
	var half_h := float(s.grid.sy) * s.voxel_size * 0.5 if s.grid != null else 2.0
	var lv := s.linear_velocity
	var av := s.angular_velocity
	var basis := s.global_basis
	# The wreck first (it copies the grid as it is), then the old ship goes.
	var w: Wreck = null
	if s.grid != null and s.grid.count > 0:
		w = Wreck.from_ship(s, Tuning.g().wreck_life_s, main.system)
		w.player_wreck = true
		w.cargo = s.cargo.duplicate()
		w.goods = s.goods.duplicate()
		_wreck = w
		_wrecks.append(w)
		main.track_lights(w)
	_hide_old(s)
	var t := Tuning.g()
	var sh := main.spawn_ship_here(Blueprints.shuttle(), 0, Transform3D(basis, pos + up * (half_h + 3.0)))
	sh.is_escape = true
	sh.invulnerable = true
	sh.speed_mult = t.shuttle_speed_mult
	sh.linear_velocity = lv + up * t.eject_speed
	sh.angular_velocity = av * 0.5
	sh.reset_physics_interpolation()
	shuttle = sh
	if w != null:
		sh.add_collision_exception_with(w)
		w.add_collision_exception_with(sh)
		_nocollide_pair = [sh, w]
		_nocollide_left = t.eject_nocollide_s
	main.set_player(sh)
	main.fx.burst(pos, Color(1.0, 0.7, 0.3), 40, 14.0)
	main.sfx.play_at("explode", pos, 2.0)
	_notice("Base shuttle launched" if reason == "manual" else "Ship disabled: base shuttle launched", WorldEvents.Level.WARN)
	_ejected_units = _units_of(s.cargo, s.goods)
	if _ejected_units > 0.0:
		_notice(ShuttleAids.cargo_note(t.wreck_life_s), WorldEvents.Level.INFO)
	if main.hud != null and main.hud.hints != null:
		main.hud.hints.show_once("shuttle", InputSetup.expand("Base shuttle: press {shuttle_home} to fly to the rebuild dock, or dock at a friendly station."))
	main.state.escape = save_dict()


## Disabled at a friendly dock: wreck and fee as usual, then the ship is rebuilt on the spot (no shuttle). The wreck
## would be removed at once, so none is made; its cargo goes straight into the new ship.
func _lose_at_dock(s: Ship, dock: String) -> void:
	_keep_design(s)
	_carry_cargo = s.cargo.duplicate()
	_carry_goods = s.goods.duplicate()
	var xf := s.global_transform
	_hide_old(s)
	_wreck = null
	_rebuild(dock, xf, true)


# --- rebuild -----------------------------------------------------------------------------------

func _dock_friendly(id: String) -> bool:
	if main.own_station(id) != null:
		return id == "home" or main.own_station(id).is_alive()
	var st := main.npc_station_by_id(id)
	if st == null or st.kind == NpcStation.Kind.NEST or st.kind == NpcStation.Kind.WRECK:
		return false
	return main.state.standing(st.faction_id) != GameState.Standing.HOSTILE


func _on_docked(id: String) -> void:
	if not active():
		return
	if _dock_friendly(id):
		rescue(id, shuttle.global_transform)
	elif _notice_cd <= 0.0:
		_notice_cd = NOTICE_GAP_S
		_notice("Hostile station: no rescue", WorldEvents.Level.WARN)


## The player's ship is built again from its design at `at` (a friendly dock `where_id`); the shuttle goes.
func rescue(where_id: String, at: Transform3D) -> void:
	if main == null or _design == null:
		return
	_rebuild(where_id, at, false)


func _station_name(id: String) -> String:
	if id == "home":
		return main.state.home_title("home station")
	if Outposts.is_id(id):
		return Outposts.entry(main.state, id).get("name", "your outpost") as String
	var st := main.npc_station_by_id(id)
	return Trade.name_of_station(main.state, st.entry, st.kind, st.faction_id) if st != null else "the station"


func _rebuild(where_id: String, at: Transform3D, lost_at_dock: bool) -> void:
	stop_home("rebuilt")
	_ejected_units = 0.0
	var st := main.state
	# Rebuilt on the spot while the purse covers it and he has no other ship here. Else the lost one waits on the list. The
	# lasting world has no list of ships: there the rebuild always happens and takes what the purse holds.
	var listed := st.shared.is_empty()
	var waiting := Hangar.here(st, where_id)
	var at_once := not listed or (waiting.is_empty() and _fee <= maxi(st.credits, 0))
	var lost: Dictionary = {}
	var bp: Dictionary = {}
	var other := ""  # the name of the listed ship he boards, "" for the starter
	if at_once:
		if not listed:
			_fee = mini(_fee, maxi(st.credits, 0))
		st.credits -= _fee
		var g := _design.grown(Vector3i.ZERO, Vector3i(_design.sx, _design.sy, _design.sz))
		for i in g.cells.size():
			if g.cells[i] != 0:
				g.hp[i] = Blocks.HP[g.cells[i]]
		bp = {"grid": g, "voxel_size": _voxel, "cockpit": _cockpit}
		bp.merge(_skin)
	else:
		lost = Hangar.lose(st, _design, _voxel, _cockpit, _mode, _fee, _skin)
		if not waiting.is_empty():
			bp = Hangar.take(st, waiting[0])
		if not bp.is_empty():
			other = st.flown["name"] as String
		else:
			bp = Hangar.starter(st)
	var ns := main.spawn_ship_here(bp, 0, at)
	ns.ejects = true
	ns.mode = bp.get("mode", _mode) as int
	ns.linear_velocity = Vector3.ZERO
	if other != "":
		ns.load_design(bp["design"] as VoxelGrid)
		ns.load_hold(bp["cargo"] as Dictionary, bp["goods"] as Dictionary)
	var old_shuttle := shuttle
	shuttle = null
	main.set_player(ns)
	if is_instance_valid(old_shuttle):
		if old_shuttle.get_parent() != null:
			old_shuttle.get_parent().remove_child(old_shuttle)
		old_shuttle.queue_free()
	_clear_nocollide()
	# Cargo: the wreck's if it is still here, else what a dock loss carried; else lost.
	var had := _had_cargo
	var cargo := _carry_cargo
	var goods := _carry_goods
	var recovered := lost_at_dock
	if is_instance_valid(_wreck):
		cargo = _wreck.cargo
		goods = _wreck.goods
		recovered = true
	for id: Variant in cargo:
		if (cargo[id] as float) > 0.0:
			had = true
	for item: Variant in goods:
		if (goods[item] as float) > 0.0:
			had = true
	if recovered:
		# Onto what the ship carries already, even over its size: rescued stock is not thrown away.
		var ore := ns.cargo.duplicate()
		for id: Variant in cargo:
			ore[id] = (ore.get(id, 0.0) as float) + (cargo[id] as float)
		for item: String in goods:
			ns.give_back(item, goods[item] as float)
		ns.load_hold(ore, ns.goods)
	if is_instance_valid(_wreck):
		_wreck.queue_free()
	_wreck = null
	_carry_cargo = {}
	_carry_goods = {}
	_had_cargo = false
	var tail := ""
	if had:
		tail = ", cargo recovered" if recovered else ", cargo lost"
	var head := "Ship lost at the dock" if lost_at_dock else "Rescued at %s" % _station_name(where_id)
	if at_once:
		var done := "%s: rebuilt" % head if lost_at_dock else "%s: ship rebuilt" % head
		_notice("%s for %d Cr%s" % [done, _fee, tail], WorldEvents.Level.INFO)
	else:
		var now := "you fly a free starter hull" if other == "" else "you are aboard %s" % other
		_notice("%s: %s%s. %s waits in your list of ships, rebuild %d Cr" % [head, now, tail, lost["name"], lost["fee"]],
				WorldEvents.Level.WARN)
	_fee = 0
	st.escape = {}
	var body := main.dock_body(where_id)
	main.settle_at_dock(body)
	main.save.autosave()


# --- fly home (P5) -----------------------------------------------------------------------------

## The key "shuttle_home" (Home): the shuttle flies to the nearest rebuild dock by itself.
func _unhandled_input(event: InputEvent) -> void:
	if Main.observer or main == null or not event.is_action_pressed("shuttle_home") or event.is_echo():
		return
	if not active() or UiModal.is_open() or StartScreen.title_open:
		return
	var f := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	if f is LineEdit or f is TextEdit:
		return
	get_viewport().set_input_as_handled()
	if homing():
		stop_home("again")
		_notice("Autopilot off", WorldEvents.Level.INFO)
		return
	fly_home()


## True while the autopilot flies the shuttle to a dock.
func homing() -> bool:
	return _home_intent != null


## Hands the shuttle to the player's own seat and starts `go_dock` to the nearest rebuild dock (the same executor an
## agent's ship uses). Any flight key, mouse motion or a second press of the key takes the controls back. A refusal
## leaves everything as it was and says why in a notice.
func fly_home() -> CmdResult:
	var why := _home_refusal()
	var dock := nearest_dock() if why == "" else {}
	if why == "" and dock.is_empty():
		why = "No friendly dock in this system: take a gate"
	if why != "":
		_notice(why, WorldEvents.Level.INFO)
		return CmdResult.fail("refused", why)
	var ap := Autopilots.of(main)
	main.ctrl.set_driver(HOME_SEAT)
	if main.ctrl.driver != HOME_SEAT:
		return CmdResult.fail("refused", "The controls could not be handed over.")
	var args := {"station": dock["id"] as String}
	var cmds := Commands.of(main)
	var r: CmdResult
	if cmds != null:
		r = cmds.submit(HOME_SEAT, "go_dock", args, "ui")
	else:
		r = ap.start(main.seats.get_seat(HOME_SEAT), "go_dock", args)
	if not r.ok:
		main.ctrl.set_driver("")
		_notice("Cannot fly home: %s" % r.reason, WorldEvents.Level.INFO)
		return r
	_home_intent = ap.current(HOME_SEAT)
	_notice("Flying to %s. Any flight key takes over." % (dock["name"] as String), WorldEvents.Level.INFO)
	return r


func _home_refusal() -> String:
	if main == null or not active():
		return "Only the base shuttle flies home"
	if homing():
		return "Already flying home"
	if Autopilots.of(main) == null or main.seats == null or main.seats.get_seat(HOME_SEAT) == null:
		return "No autopilot here"
	if main.ctrl == null or main.ctrl.driver != "" or not main.ctrl.auto.is_empty():
		return "The controls are not free"
	if main.jump != null and main.jump.state != JumpController.State.IDLE:
		return "Not during a jump"
	if main.docked_at != "":
		return "Already docked"
	return ""


## Ends "fly home": the intent is cancelled and the controls are the player's again. No-op when it is not running.
func stop_home(reason := "cancelled") -> void:
	if _home_intent == null:
		return
	_home_intent = null
	var ap := Autopilots.of(main)
	if ap != null and ap.current(HOME_SEAT) != null:
		ap.cancel(HOME_SEAT, reason)
	if main.ctrl != null and main.ctrl.driver == HOME_SEAT:
		main.ctrl.set_driver("")


func _on_takeover() -> void:
	if _home_intent == null:
		return
	stop_home("control taken back")
	_notice("Autopilot off: you have the controls", WorldEvents.Level.INFO)


## The intent ended without the player's doing (dock refused, station gone, shuttle lost): the controls go back.
func _tick_home() -> void:
	if _home_intent == null:
		return
	var lost := not active() or main.ctrl.driver != HOME_SEAT
	if not lost and _home_intent.state == Intent.State.ACTIVE:
		return
	var failed := _home_intent.state == Intent.State.FAILED
	var reason := _home_intent.reason
	stop_home("ended")
	if failed and active():
		_notice("Autopilot stopped: %s" % reason, WorldEvents.Level.WARN)


# --- wreck countdown (P5) ----------------------------------------------------------------------

## Seconds until the player's wreck starts to crumble; -1 when there is none (any more).
func wreck_left() -> float:
	var w := player_wreck()
	if w == null or w.is_queued_for_deletion():
		return -1.0
	return maxf(w.life_left, 0.0)


## Units of ore and goods the player's wreck holds (what the rebuild gives back); 0 without a wreck.
func wreck_cargo() -> float:
	var w := player_wreck()
	return _units_of(w.cargo, w.goods) if w != null else 0.0


## The line about the cargo in the shuttle panel, "" when the ship carried nothing.
func cargo_line() -> String:
	var w := player_wreck()
	if w == null or w.is_queued_for_deletion():
		return ShuttleAids.cargo_line(_ejected_units, -1.0, false)
	return ShuttleAids.cargo_line(_units_of(w.cargo, w.goods), maxf(w.life_left, 0.0), w.crumbling)


static func _units_of(cargo: Dictionary, goods: Dictionary) -> float:
	var n := 0.0
	for id: Variant in cargo:
		n += maxf(cargo[id] as float, 0.0)
	for item: Variant in goods:
		n += maxf(goods[item] as float, 0.0)
	return n


# --- find a dock -------------------------------------------------------------------------------

## The nearest dock of this system where the shuttle is rebuilt (home station or a station that is not hostile):
## {"id", "pos", "name", "dist"}, {} when there is none.
func nearest_dock() -> Dictionary:
	if main == null or not is_instance_valid(main.player):
		return {}
	var from := main.player.global_position
	var best := {}
	if main.is_home() and is_instance_valid(main.station) and main.station.is_inside_tree() and main.station.is_alive():
		var p := main.station.com_world()
		best = {"id": "home", "pos": p, "name": main.state.home_title(), "dist": from.distance_to(p)}
	var post := main.outposts.here()
	if post != null and post.is_alive():
		var p := post.com_world()
		var id := main.outposts.id_of(post)
		best = {"id": id, "pos": p, "name": Outposts.entry(main.state, id).get("name", "Outpost"), "dist": from.distance_to(p)}
	for so: Variant in main.system.npc_stations():
		if not is_instance_valid(so):
			continue
		var ns := so as NpcStation
		if not ns.is_inside_tree() or not _dock_friendly(ns.station_id):
			continue
		var d := from.distance_to(ns.com_world())
		if best.is_empty() or d < (best["dist"] as float):
			best = {"id": ns.station_id, "pos": ns.com_world(),
					"name": Trade.name_of_station(main.state, ns.entry, ns.kind, ns.faction_id), "dist": d}
	return best


## What he flies on with after docking at `dock_id` ("" for any friendly dock), as `_rebuild` decides it.
func next_ship_line(dock_id: String) -> String:
	var fee := rescue_fee()
	if main == null or main.state == null or not main.state.shared.is_empty():
		return "Rebuild: %d Cr at a friendly station" % fee
	var waiting := Hangar.here(main.state, dock_id) if dock_id != "" else ([] as Array[Dictionary])
	if not waiting.is_empty():
		return "You board %s there. The lost ship stays on your list (%d Cr)" % [waiting[0]["name"], fee]
	if fee > maxi(main.state.credits, 0):
		return "Rebuild: %d Cr, too much now. A free starter takes you on" % fee
	return "Rebuild: %d Cr at a friendly station" % fee


# --- NPC crews (S1b) ---------------------------------------------------------------------------

## The live NPC crew shuttles of this system. One whose system is off the stage is out of the tree: it waits there.
func npc_shuttles() -> Array[Ship]:
	var keep: Array[Ship] = []
	var here: Array[Ship] = []
	for sh in _npc_shuttles:
		if is_instance_valid(sh) and sh.alive and not sh.is_queued_for_deletion():
			keep.append(sh)
			if sh.is_inside_tree():
				here.append(sh)
	_npc_shuttles = keep
	return here


## An NPC ship broke (`died`): its hull becomes a wreck and its crew leaves in a shuttle that flees to a station of its
## faction (pirates: the nest, else a gate). Nothing happens with `npc_eject` off, past `npc_shuttles_max`, or when the
## ship is not part of the current system.
func on_npc_broken(s: Ship) -> void:
	var t := Tuning.g()
	if main == null or s == null or s == main.player or s.is_escape or s.ejects or not t.npc_eject:
		return
	if main.system == null or not s.is_inside_tree() or not main.system.is_ancestor_of(s):
		return
	if npc_shuttles().size() >= t.npc_shuttles_max:
		return
	var has_hull := s.grid != null and s.grid.count > 0
	var up := s.global_basis.y.normalized()
	var pos := s.com_world() if has_hull else s.global_position
	var half_h := float(s.grid.sy) * s.voxel_size * 0.5 if s.grid != null else 2.0
	var basis := s.global_basis
	var lv := s.linear_velocity
	var av := s.angular_velocity
	var w: Wreck = null
	if has_hull:
		w = Wreck.from_ship(s, t.npc_wreck_life_s, main.system)
		if _salvageable(s):
			Salvage.attach(w)
		add_wreck(w)
		main.track_lights(w)
	_hide_body(s)
	s._death_left = 0
	_free_later(s, t.wreck_handoff_s)
	var sh := main.spawn_ship_here(Blueprints.shuttle(), s.team, Transform3D(basis, pos + up * (half_h + 3.0)))
	sh.is_escape = true
	sh.faction_id = s.faction_id
	sh.set_faction(s.faction)
	sh.linear_velocity = lv + up * t.eject_speed
	sh.angular_velocity = av * 0.5
	sh.reset_physics_interpolation()
	sh.set_meta("escape_age", 0.0)
	sh.died.connect(main._on_ship_died.bind(sh))
	if w != null:
		sh.add_collision_exception_with(w)
		w.add_collision_exception_with(sh)
		var ids := [sh.get_instance_id(), w.get_instance_id()]
		get_tree().create_timer(t.eject_nocollide_s).timeout.connect(func() -> void:
			var a := instance_from_id(ids[0] as int) as PhysicsBody3D
			var b := instance_from_id(ids[1] as int) as PhysicsBody3D
			if a != null and b != null:
				a.remove_collision_exception_with(b)
				b.remove_collision_exception_with(a))
	_npc_spawned += 1
	var pilot := NpcPilot.new()
	pilot.name = "NpcPilot"
	sh.add_child(pilot)
	pilot.setup(sh, NpcPilot.Mode.ESCAPE, main.system, Galaxy.mix(main.state.current_system, 9100 + _npc_spawned))
	pilot.cruise_speed = 40.0
	pilot.begin_escape()
	pilot.departed.connect(_on_shuttle_escaped)
	_npc_shuttles.append(sh)


## The wreck of this ship pays: never one of the player's side (no second pay for what is his), a free drone, a spawned
## ship or one of a duel or match.
func _salvageable(s: Ship) -> bool:
	return s.team != 0 and not s is Drone and not s.has_meta(Spawner.TAG) and Duel.of(main) == null \
		and StationMatch.of(main) == null


# --- galaxy wrecks and old hulks ---------------------------------------------------------------

## The wrecks of this system become worth cutting once they are built; hulks turn, are found by coming close, and their
## pirates show up.
func _tick_system_wrecks(delta: float) -> void:
	if main.system == null or not main.system.is_inside_tree():
		return
	var t := Tuning.g()
	for st: Variant in main.system.npc_stations():
		if not is_instance_valid(st):
			continue
		var ns := st as NpcStation
		if ns.kind != NpcStation.Kind.WRECK or ns.has_meta(Spawner.TAG) or ns.grid == null or ns.is_queued_for_deletion():
			continue
		var hulk := (ns.entry.get("section", "") as String).begins_with(Salvage.HULK_PREFIX)
		if Salvage.of(ns) == null:
			var hoard := Salvage.hoard_of(main.state.galaxy.seed, main.state.galaxy.get_system(ns.system_id).ring,
				ns.station_id) if hulk else {}
			Salvage.attach(ns, main.state, ns.station_id, hoard)
			if hulk:
				ns.set_physics_process(false)  # no scan off a hulk (its tick is only the scan): its worth is in the cutting
		if not hulk:
			continue
		var axis := Vector3(0.3, 1.0, 0.2).normalized()
		ns.global_basis = (Basis(axis, t.hulk_spin * delta) * ns.global_basis).orthonormalized()
		if Salvage.unknown_signal(main.state, ns.entry) and is_instance_valid(main.player) \
				and main.player.global_position.distance_to(ns.global_position) <= t.scan_range + ns._radius():
			main.state.destroyed_npc["salvage_seen:%s" % ns.station_id] = 1.0
			_notice("Old hulk found: cut it up with the mining beam", WorldEvents.Level.INFO)
		if (ns.entry.get("guards", 0) as int) > 0 and not ns.has_meta(&"guarded") and main.system.is_built():
			ns.set_meta(&"guarded", true)
			_post_guards(ns)


## Pirates by the hulk, spawned the way the system spawns its gate ambush.
func _post_guards(ns: NpcStation) -> void:
	var sys := main.system
	var classes := sys.def.pirates.get("classes", PackedStringArray()) as PackedStringArray
	var rng := Galaxy.make_rng(Galaxy.mix(ns.entry.get("seed", 0) as int, 40))
	for i in ns.entry.get("guards", 0) as int:
		var pos := ns.global_position + Vector3(cos(i * 2.4), 0.2, sin(i * 2.4)) * 140.0
		sys._add_pirate(classes, rng, 60 + i, pos, ns.global_position, "ambush", "")
		var it := sys._items.pop_back() as Dictionary
		sys._work(it)
		sys._spawn_pirate(it)


func _free_later(s: Ship, after_s: float) -> void:
	# By instance id: the ship may be freed by Traffic or a battle before the timer ends (a captured freed object errors).
	var id := s.get_instance_id()
	get_tree().create_timer(after_s).timeout.connect(func() -> void:
		var o := instance_from_id(id) as Node
		if o != null:
			o.queue_free())


## The crew shuttle reached its station or gate: flash, gone.
func _on_shuttle_escaped(pilot: NpcPilot) -> void:
	var sh := pilot.ship
	if not is_instance_valid(sh):
		return
	_flash(sh.global_position)
	_npc_shuttles.erase(sh)
	sh.alive = false
	sh.queue_free()


## An NPC shuttle was destroyed (shot, or its life support ran out): effects only. Killed by the player and not a pirate:
## reputation, notice, the faction's kill pause. Never `ship_destroyed` or `pirate_killed`.
func on_npc_shuttle_died(sh: Ship) -> void:
	_npc_shuttles.erase(sh)
	sh.visible = false
	sh.collision_layer = 0
	sh.collision_mask = 0
	sh.cmd_thrust = Vector3.ZERO
	sh._death_left = 0
	_free_later(sh, Tuning.g().wreck_handoff_s)
	var killer: Node = sh.last_hit_by if is_instance_valid(sh.last_hit_by) else null
	if killer == null or killer != main.player or Hud.is_pirate_ship(sh) or sh.faction_id == "":
		return
	var d := Tuning.g().rep_kill_escape
	main.state.add_rep(sh.faction_id, d)
	var f := Factions.get_def(sh.faction_id)
	_notice("Escape shuttle killed: %s %d" % [f.display_name if f != null else sh.faction_id, d], WorldEvents.Level.WARN)
	if main.director != null:
		main.director.note_kill(sh.faction_id)


func _tick_npc_shuttles(delta: float) -> void:
	if _npc_shuttles.is_empty():
		return
	var t := Tuning.g()
	for sh in npc_shuttles():
		var age := (sh.get_meta("escape_age", 0.0) as float) + delta
		sh.set_meta("escape_age", age)
		if age >= t.npc_shuttle_life_s:
			sh.destroy()
	_rescue_scan -= delta
	if _rescue_scan > 0.0 or main.traffic == null:
		return
	_rescue_scan = t.rescue_scan_s
	for sh in npc_shuttles():
		var sp := sh.get_node_or_null("NpcPilot") as NpcPilot
		if sp == null or (sp.rescued_by != null and is_instance_valid(sp.rescued_by)) or sh.faction_id == "":
			continue
		var best: NpcPilot = null
		var best_d := t.rescue_call_m * t.rescue_call_m
		for c in main.traffic.rescue_candidates(sh.faction_id):
			var d := c.ship.global_position.distance_squared_to(sh.global_position)
			if d < best_d:
				best_d = d
				best = c
		if best != null:
			best.rescue(sh)
			if not best.picked_up.is_connected(_on_picked_up):
				best.picked_up.connect(_on_picked_up)


func _on_picked_up(rescuer: NpcPilot) -> void:
	var sh := rescuer.rescue_target
	rescuer.leave_rescue()
	if sh == null or not is_instance_valid(sh):
		return
	_flash(sh.global_position)
	_npc_shuttles.erase(sh)
	sh.alive = false
	sh.queue_free()


func _flash(at: Vector3) -> void:
	if main == null or not is_instance_valid(main.system) or not main.system.is_inside_tree():
		return
	var l := OmniLight3D.new()
	l.light_energy = 6.0
	l.omni_range = 90.0
	l.light_color = Color(0.7, 0.85, 1.0)
	main.system.add_child(l)
	l.global_position = at
	var tw := l.create_tween()
	tw.tween_property(l, "light_energy", 0.0, 0.7)
	tw.tween_callback(l.queue_free)


# --- save --------------------------------------------------------------------------------------

## {} unless the player flies the shuttle: {"shuttle": {xform, lv}, "fee", "wreck"}.
func save_dict() -> Dictionary:
	if not active():
		return {}
	var wd := {}
	if is_instance_valid(_wreck) and _wreck.grid != null and _wreck.grid.count > 0:
		wd = _wreck.save_dict()
	return {"shuttle": {"xform": GridCodec.xform_to_array(shuttle.global_transform),
			"lv": GridCodec.vec_out(shuttle.linear_velocity)}, "fee": _fee, "wreck": wd}


## After `Main._ready` (and `_boot_away`): the shuttle and the wreck of a saved game fly again.
func restore(d: Dictionary) -> void:
	if d.is_empty() or main == null or not (d.get("shuttle") is Dictionary):
		return
	var rs := SaveGame.restore_ship(main.state)
	var design: VoxelGrid = null
	_skin = HullSkin.named_in(rs)
	if not rs.is_empty():
		design = rs["design"] as VoxelGrid
		if design == null:
			design = (rs["grid"] as VoxelGrid)
		_cockpit = rs["cockpit"] as Vector3
		_voxel = rs["voxel_size"] as float
		_mode = rs["mode"] as int
	if design == null:
		var bp := Blueprints.player()
		design = bp["grid"] as VoxelGrid
		_cockpit = bp["cockpit"] as Vector3
		_voxel = bp["voxel_size"] as float
	_design = design.grown(Vector3i.ZERO, Vector3i(design.sx, design.sy, design.sz))
	_fee = SaveGame._i(d.get("fee"), 0)
	var sd := d["shuttle"] as Dictionary
	var sh := main.spawn_ship_here(Blueprints.shuttle(), 0, GridCodec.xform_from(sd.get("xform")))
	sh.is_escape = true
	sh.invulnerable = true
	sh.speed_mult = Tuning.g().shuttle_speed_mult
	sh.linear_velocity = GridCodec.vec_from(sd.get("lv"))
	sh.reset_physics_interpolation()
	shuttle = sh
	var boot_ship := main.player
	main.set_player(sh)
	if is_instance_valid(boot_ship) and boot_ship != sh:
		if boot_ship.get_parent() != null:
			boot_ship.get_parent().remove_child(boot_ship)
		boot_ship.queue_free()
	var wd := d.get("wreck", {}) as Dictionary
	if not wd.is_empty():
		var w := Wreck.from_dict(wd, main.system)
		if w != null:
			_wreck = w
			_wrecks.append(w)
			main.track_lights(w)
	main.state.escape = d


# --- messages ----------------------------------------------------------------------------------

func _notice(text: String, level: int) -> void:
	if main != null and main.events != null:
		main.events.notify.emit(text, level, "")
