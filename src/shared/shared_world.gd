class_name SharedWorld
extends Node
## The lasting world (docs/plan-server.md, section 5): Main child "SharedWorld", only where `state.shared` has "v".
## Realms, bring and stow, loss and return, deliveries, errands, news. Rocks, gate and home guard are its helpers.
## Commands it registers: `errand {who, do}` (local seat and the deputy), `deputy {on}` (local seat); query `world {}`
## for agents: {"ore_left", "quota_left", "look" (NetId of a rock), "room": {item: units}, "asked": {"do", "until"},
## "here": [{"id", "name", "does"}]}. `raid.call {}` is registered by `WorldGate.install`.

## {"t_unix", "who", "k", "n", "item"}
signal happened(row: Dictionary)

const NODE := "SharedWorld"
const LOCAL := "local"
const RULES_PATH := "res://data/world/shared_rules.json"
const ERRANDS: Array[String] = ["mine", "guard", "rest"]
const KINDS: Array[String] = ["human", "agent", "bot"]   # PlayerSession.Kind
const NEWS_KEEP := 200
const POLL_TICKS := 30
const LOOK_S := 120.0   # how long a neighbour without quota is sent to one rock
## Intent name -> what the board says.
const DOES := {"mine": "mining", "go_dock": "flying home", "undock_out": "leaving the dock", "attack": "attacking",
	"fly_to": "flying", "follow": "following", "hold": "holding", "flee": "fleeing"}

var main: Main
var rules: Dictionary = {}
var deputy_rights := true
## News after this is what happened while he was away.
var entry_since := 0.0

var _realms: Array[Realm] = []          # local first
var _ships: Dictionary = {}             # neighbour realm id -> its flying Ship (his is main.player)
var _due: Dictionary = {}               # realm id -> host tick a lost ship comes back at
var _mined: Dictionary = {}             # realm id -> [ship instance id, ore_taken]
var _news: Array[Dictionary] = []
var _rocks: RockKeeper
var _gone: Dictionary = {}              # realm id -> stowed until the next start
var _parked_at: Dictionary = {}         # realm id -> host tick it was first seen parked
var _unparks: Dictionary = {}           # realm id -> Array of host ticks in the last hour
var _local_parked := false
var _home_lost_at := -1
var _entry_rows: Array[Dictionary] = []   # `news(entry_since)`, kept until the next row: the tags read the view per frame
var _entry_key := -1.0


## Null unless `state.shared` has "v": nothing else of the world runs in a campaign.
static func attach(m: Main) -> SharedWorld:
	if Main.observer or not m.state.shared.has("v"):
		return null
	var w := of(m)
	if w == null:
		w = SharedWorld.new()
		w.name = NODE
		m.add_child(w)
		w._setup(m)
	return w


## Null in a campaign.
static func of(m: Main) -> SharedWorld:
	return m.get_node_or_null(NODE) as SharedWorld


## A new game with `shared = {"v": 1}`.
static func new_state(seed_value: int) -> GameState:
	var s := GameState.new_game(seed_value)
	s.shared = {"v": 1}
	return s


## Null for a stranger. "local" is him.
func realm(owner_id: String) -> Realm:
	for r in _realms:
		if r.id == owner_id:
			return r
	return null


func realms() -> Array[Realm]:
	return _realms


func rocks() -> RockKeeper:
	return _rocks


## The realm's ship appears at the dock, with its cargo and damage; false = no room yet. Any realm, "local" too.
func bring(seat_id: String) -> bool:
	var seat := main.seats.get_seat(seat_id)
	if seat == null or not _home_open():
		return false
	if seat_id == LOCAL:
		return _bring_local()
	if _flying(seat_id) != null:
		return true
	if main.host_tick() < (_due.get(seat_id, 0) as int) or not ["resident", "deputy", "guest"].has(seat.role):
		return false
	var r := realm(seat_id)
	if r == null:
		r = _add_realm(seat)
	if not r.ship.has("class"):
		r.ship["class"] = _class_for(seat)
		r.ship["seed"] = absi(seat_id.hash()) % 1000
	var s := _spawn(r)
	if s == null:
		return false
	_ships[seat_id] = s
	main.seats.set_ship(seat_id, s)
	if main.station.is_docked(s):
		main.seats.set_docked(seat_id, "home")
	s.died.connect(_on_died.bind(seat_id, s))
	if _due.erase(seat_id):
		_add_news(seat_id, "back", 1.0, "")
	return true


## The ship goes into the realm, the body is freed. Any realm, "local" too (his body stays, parked out of the world:
## `Main` holds it everywhere).
func stow(seat_id: String) -> void:
	var r := realm(seat_id)
	if r == null:
		return
	if seat_id == LOCAL:
		_park_local(r)
		return
	var s := _flying(seat_id)
	if s == null:
		return
	_cancel_orders(seat_id, "stowed")
	if s.alive:
		_snapshot(r, s)
	_unbind(seat_id, s)
	s.queue_free()


## A resident in a frigate guards (the script gives him no mining errand); the deputy's frigate does mine.
func _digs(r: Realm) -> bool:
	if r.ship.get("class", "") != "frigate":
		return true
	var seat := main.seats.get_seat(r.id)
	return seat != null and seat.role == "deputy"


## His button: "mine" | "guard" | "rest", holds for 20 min.
func ask(who: String, errand: String) -> CmdResult:
	var r := realm(who)
	if r == null or who == LOCAL:
		return CmdResult.fail("invalid_target", "No such neighbour.")
	if not ERRANDS.has(errand):
		return CmdResult.fail("bad_args", "An errand is mine, guard or rest.")
	if errand == "mine":
		if not _digs(r):
			return CmdResult.fail("invalid_target", "%s guards and does not mine." % r.display_name)
		var why := _rocks.refusal(r)
		if why != "":
			return CmdResult.fail("refused", why)
	r.asked = {"do": errand, "until": main.state.play_time + _rule("errands", "hold_s")}
	var obs := Observer.of(main)
	if obs != null:
		obs.push_event(who, "errand", r.asked.duplicate())
	return CmdResult.success({"who": who, "do": errand})


## The flight marker of a neighbour's ship ("Name · does"), "" for every other ship.
func ship_label(s: Ship) -> String:
	for r in _realms:
		if r.id != LOCAL and _ship_here(r.id) == s:
			return "%s · %s" % [Observer.clean(r.display_name, 24).strip_edges(), _does(r.id)]
	return ""


## Merged, at most 5 rows.
func news(since_unix: float) -> Array[Dictionary]:
	var merged: Dictionary = {}
	for row in _news:
		if (row.get("t_unix", 0.0) as float) <= since_unix:
			continue
		var key := "%s|%s|%s" % [row.get("who"), row.get("k"), row.get("item")]
		if not merged.has(key):
			merged[key] = row.duplicate()
			continue
		var m := merged[key] as Dictionary
		m["n"] = (m["n"] as float) + (row.get("n", 0.0) as float)
		m["t_unix"] = maxf(m["t_unix"] as float, row.get("t_unix", 0.0) as float)
	var out: Array[Dictionary] = []
	for v: Dictionary in merged.values():
		out.append(v)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (a["t_unix"] as float) > (b["t_unix"] as float))
	out.resize(mini(out.size(), int(rules.get("news_rows", 5) as float)))
	return out


## All the board reads, one plain dictionary (it acts through commands only):
## {"realms": [{"id", "name", "kind", "patron", "here": bool, "does": String, "asked": {"do", "until"}, "can_mine": bool,
##              "wait": String (why it may not mine now, "" if it may),
##              "tally": {item: units}, "pos": [x, y, z] (only when here)}],
##  "ore_left": float, "ore_full": float, "raid_can_call": bool, "deputy_rights": bool,
##  "home_back_in_s": float (0 = it stands), "news": [rows of `news`]}
func board_view() -> Dictionary:
	var rows: Array = []
	for r in _realms:
		var s := _ship_here(r.id)
		var row := {"id": r.id, "name": r.display_name, "kind": r.kind, "patron": r.patron, "here": s != null,
			"does": _does(r.id), "asked": r.asked.duplicate(), "tally": r.tally.duplicate(), "can_mine": _digs(r),
			"wait": _rocks.refusal(r) if r.id != LOCAL and _digs(r) else ""}
		if s != null:
			var p := s.global_position
			row["pos"] = [snappedf(p.x, 0.1), snappedf(p.y, 0.1), snappedf(p.z, 0.1)]
		rows.append(row)
	var back := 0.0
	if _home_lost_at >= 0:
		back = maxf(0.0, _rule("home", "rebuild_after_s")
			- float(main.host_tick() - _home_lost_at) / Engine.physics_ticks_per_second)
	return {"realms": rows, "ore_left": _rocks.ore_left(), "ore_full": _rocks.ore_full(),
		"raid_can_call": Commands.of(main).has_command("raid.call") and main.raid.phase == RaidDirector.Phase.CALM
			and _home_open(),
		"deputy_rights": deputy_rights, "home_back_in_s": back, "news": _entry_news()}


func _entry_news() -> Array[Dictionary]:
	if _entry_key != entry_since:
		_entry_key = entry_since
		_entry_rows = news(entry_since)
	return _entry_rows.duplicate(true)


## `SaveGame.capture()` puts it into `state.shared`. Keys this build does not know stay.
func to_dict() -> Dictionary:
	var rows: Array = []
	for r in _realms:
		var s := _ship_here(r.id)
		if s != null:
			_snapshot(r, s)
		if r.id == LOCAL:
			r.seen_unix = Time.get_unix_time_from_system()
		rows.append(r.to_dict())
	var out := main.state.shared.duplicate()
	out.merge({"v": 1, "realms": rows, "rocks": _rocks.to_dict(), "news": _news.duplicate(true),
		"deputy": deputy_rights, "saved_unix": Time.get_unix_time_from_system()}, true)
	return out


func _setup(m: Main) -> void:
	main = m
	rules = JSON.parse_string(FileAccess.get_file_as_string(RULES_PATH)) as Dictionary
	var shared := m.state.shared
	for d: Variant in shared.get("realms", []) as Array:
		var r: Realm = Realm.from_dict(d as Dictionary) if d is Dictionary else null
		if r != null and r.id != "":
			_realms.append(r)
	var local := realm(LOCAL)
	if local == null:
		local = Realm.new()
		local.id = LOCAL
		local.display_name = "You"
	else:
		_realms.erase(local)
	_realms.push_front(local)
	entry_since = local.seen_unix
	for row: Variant in shared.get("news", []) as Array:
		if row is Dictionary:
			_news.append(row as Dictionary)
	deputy_rights = shared.get("deputy", true) as bool
	# The design the home is rebuilt from: a new world keeps what stands now, a loaded one has it already.
	if m.state.home.is_empty() and m.station.design.is_empty():
		m.station.keep_design()
	m.raid.peaceful = true
	m.raid.world_rule = true
	m.station.ceiling = (rules.get("store", {}) as Dictionary).get("factory_ceiling", {}) as Dictionary
	var now := Time.get_unix_time_from_system()
	_rocks = RockKeeper.new()
	_rocks.name = "RockKeeper"
	add_child(_rocks)
	_rocks.setup(m, shared.get("rocks", []) as Array, maxf(0.0, now - (shared.get("saved_unix", now) as float)))
	var guard := HomeGuard.new()
	guard.name = "HomeGuard"
	add_child(guard)
	guard.setup(m)
	_register()
	WorldGate.install(self)
	Commands.of(m).executed.connect(_on_executed)
	m.seats.seat_removed.connect(stow)
	m.events.system_left.connect(_on_system_left)
	var pilots := Autopilots.of(m)
	if pilots != null:
		pilots.intent_changed.connect(_on_intent)
	if DisplayServer.get_name() != "headless":
		var board := WorldBoard.make(self)
		if board != null:
			add_child(board)


func _register() -> void:
	var cmds := Commands.of(main)
	cmds.register("errand", {"level": "L1", "summary": "Ask a neighbour to mine, guard or rest for 20 minutes.",
		"rate": "intent", "args": {"who": {"type": "string", "required": true, "min": 1, "max": 64},
			"do": {"type": "enum", "required": true, "values": ERRANDS}}},
		func(seat: PlayerSession, _args: Dictionary) -> CmdResult:
			if seat.is_local() or (seat.role == "deputy" and deputy_rights):
				return null
			return CmdResult.fail("not_allowed", "Only the owner and his deputy give errands."),
		func(_seat: PlayerSession, args: Dictionary) -> CmdResult:
			return ask(args["who"] as String, args["do"] as String))
	cmds.register("deputy", {"level": "L1", "summary": "Give or take the deputy's rights.",
		"args": {"on": {"type": "bool", "required": true}}},
		func(seat: PlayerSession, _args: Dictionary) -> CmdResult:
			return null if seat.is_local() else CmdResult.fail("not_allowed", "Only the owner decides this."),
		func(_seat: PlayerSession, args: Dictionary) -> CmdResult:
			_set_deputy(args["on"] as bool)
			return CmdResult.success({"on": deputy_rights}))
	cmds.register("world", {"level": "query", "summary": "The lasting world: ore, store room, your errand, who is here.",
		"args": {}}, Callable(),
		func(seat: PlayerSession, _args: Dictionary) -> CmdResult:
			return CmdResult.success(_world_data(seat)))


func _physics_process(_delta: float) -> void:
	var tick := main.host_tick()
	for r in _realms:
		var s := _ship_here(r.id)
		if s == null:
			continue
		var last := _mined.get(r.id, []) as Array
		if not last.is_empty() and last[0] == s.get_instance_id() and s.ore_taken > (last[1] as float):
			_rocks.note_mined(r, s.ore_taken - (last[1] as float))
		_mined[r.id] = [s.get_instance_id(), s.ore_taken]
		# A miner that can no longer mine is as good as lost.
		if r.id != LOCAL and r.ship.get("class") == "miner" and s.lasers_local.is_empty():
			_cancel_orders(r.id, "lost")
			_lose(r.id, s)
			s.queue_free()
	if is_instance_valid(main.station) and main.station.is_alive():
		_home_lost_at = -1
	elif _home_lost_at < 0:
		_home_lost_at = tick
	if tick % POLL_TICKS == 0:
		_poll(tick)


func _poll(tick: int) -> void:
	for r in _realms:
		if not r.asked.is_empty() and main.state.play_time >= (r.asked.get("until", 0.0) as float):
			r.asked = {}
	for seat in main.seats.all():
		if seat.is_local() or not ["resident", "deputy"].has(seat.role):
			continue
		var r := realm(seat.id)
		if r != null:
			_sync_patron(r, seat)
		_tend_parked(seat, tick)
		if seat.connected and not _gone.has(seat.id) and _flying(seat.id) == null:
			bring(seat.id)


## A parked neighbour gets up again after a while; one that keeps parking is stowed until the next start.
func _tend_parked(seat: PlayerSession, tick: int) -> void:
	if seat.parked == "" or _gone.has(seat.id):
		_parked_at.erase(seat.id)
		return
	var since := _parked_at.get_or_add(seat.id, tick) as int
	var hz := Engine.physics_ticks_per_second
	if float(tick - since) < _rule("ships", "unpark_after_s") * hz:
		return
	_parked_at.erase(seat.id)
	var past := (_unparks.get(seat.id, []) as Array).filter(func(t: int) -> bool: return tick - t < 3600 * hz)
	if past.size() >= int(_rule("ships", "unpark_per_hour")):
		_gone[seat.id] = true
		stow(seat.id)
		_add_news(seat.id, "stowed", 1.0, "")
		return
	past.append(tick)
	_unparks[seat.id] = past
	var dog := SeatWatchdog.of(main)
	if dog != null:
		dog.unpark(seat.id)
	else:
		seat.parked = ""


func _on_executed(seat_id: String, cmd: String, args: Dictionary, result: CmdResult, _origin: String) -> void:
	if cmd != "move_cargo" or not result.ok or args.get("to") != "station":
		return
	var r := realm(seat_id)
	if r == null:
		return
	var item := args.get("item", "") as String
	var units := result.data.get("units", 0.0) as float
	r.tally[item] = (r.tally.get(item, 0.0) as float) + units
	_add_news(seat_id, "delivery", units, item)


## Nobody sits in these ships: their pilots free them when they hang on something (`SteerState.unwedge`).
func _on_intent(seat_id: String, _intent: Intent) -> void:
	var seat := main.seats.get_seat(seat_id)
	if seat != null:
		Autopilots.of(main).ctx_of(seat).steer.unwedge = true


func _on_system_left(_system_id: int) -> void:
	for id: String in _ships.keys():
		stow(id)


func _on_died(seat_id: String, s: Ship) -> void:
	if _flying(seat_id) == s:
		_lose(seat_id, s)


## Ship, cargo and damage are gone; class and seed stay, it comes back after the wait.
func _lose(seat_id: String, s: Ship) -> void:
	var r := realm(seat_id)
	r.ship = {"class": r.ship.get("class", ""), "seed": r.ship.get("seed", 0)}
	_unbind(seat_id, s)
	_due[seat_id] = main.host_tick() + int(_rule("ships", "return_after_s") * Engine.physics_ticks_per_second)
	_add_news(seat_id, "lost", 1.0, "")


func _unbind(seat_id: String, s: Ship) -> void:
	_ships.erase(seat_id)
	var seat := main.seats.get_seat(seat_id)
	if seat != null and seat.ship == s:
		main.seats.set_docked(seat_id, "")
		main.seats.set_ship(seat_id, null)


func _cancel_orders(seat_id: String, why: String) -> void:
	var pilots := Autopilots.of(main)
	if pilots != null:
		pilots.cancel(seat_id, why)


func _flying(seat_id: String) -> Ship:
	var v: Variant = _ships.get(seat_id)
	return v as Ship if is_instance_valid(v) else null


## The realm's ship when it is in the world, else null.
func _ship_here(id: String) -> Ship:
	var s: Ship = null
	if id != LOCAL:
		s = _flying(id)
	elif not _local_parked and is_instance_valid(main.player):
		s = main.player
	return s if s != null and s.alive and s.is_inside_tree() else null


func _home_open() -> bool:
	return main.is_home() and is_instance_valid(main.station) and main.station.is_inside_tree() \
		and main.station.is_alive()


func _add_realm(seat: PlayerSession) -> Realm:
	var r := Realm.new()
	r.id = seat.id
	r.display_name = seat.display_name
	r.kind = KINDS[seat.kind]
	_sync_patron(r, seat)
	_realms.append(r)
	_add_news(r.id, "join", 1.0, "")
	return r


func _sync_patron(r: Realm, seat: PlayerSession) -> void:
	r.patron = LOCAL if seat.role == "deputy" and deputy_rights else ""


func _set_deputy(on: bool) -> void:
	deputy_rights = on
	if not on:
		for r in _realms:
			r.patron = ""
		return
	for seat in main.seats.all():
		var r := realm(seat.id)
		if r != null and not seat.is_local():
			_sync_patron(r, seat)


## The deputy flies a frigate; of the residents the first two mine, the next ones guard.
func _class_for(seat: PlayerSession) -> String:
	if seat.role == "deputy":
		return "frigate"
	var miners := 0
	for r in _realms:
		if r.ship.get("class") == "miner":
			miners += 1
	return "miner" if miners < 2 else "frigate"


## A shipwright hull of the class; every neighbour can mine, so one without a laser gets one on its nose.
static func _blueprint(cls: String, seed_value: int) -> Dictionary:
	var bp := Fleet.blueprint(cls, "shipwrights", seed_value)
	var g := bp["grid"] as VoxelGrid
	if not Modules.anchors(g, Blocks.LASER).is_empty():
		return bp
	var best := Vector3i(-1, -1, -1)
	var best_k := INF
	for i in g.cells.size():
		if g.cells[i] == 0:
			continue
		var c := g.coords(i)
		if c.y + 1 >= g.sy or g.get_at(c.x, c.y + 1, c.z) != 0:
			continue
		var k := c.z * 10000.0 - c.y * 100.0 + absf(c.x - (g.sx - 1) * 0.5)   # foremost, then highest, then middle
		if k < best_k:
			best_k = k
			best = c
	if best.x >= 0:
		g.set_at(best.x, best.y + 1, best.z, Blocks.LASER)
	return bp


## The ship of `r`, damage and hold included, placed at the dock. Null when there is no room.
func _spawn(r: Realm) -> Ship:
	var bp := _blueprint(r.ship.get("class", "") as String, int(r.ship.get("seed", 0) as float))
	var pristine: VoxelGrid = null
	var body := r.ship.get("body", {}) as Dictionary
	if not body.is_empty():
		var hurt := GridCodec.decode(body.get("grid", {}) as Dictionary)
		var whole := bp["grid"] as VoxelGrid
		if hurt != null and hurt.sx == whole.sx and hurt.sy == whole.sy and hurt.sz == whole.sz:
			pristine = whole
			pristine.items.merge(hurt.items, true)  # the design as repair sees it has the items of the standing parts
			bp = bp.duplicate()
			bp["grid"] = hurt
	var s := Fleet.spawn(main.system, bp, 0, "", Transform3D(Basis.IDENTITY, main.station.com_world() + Vector3.UP * 600.0))
	if pristine != null:
		s.load_design(pristine)
	s.ejects = false
	main.track_lights(s)
	if not _place(s, maxi(_realms.find(r), 0)):
		s.queue_free()
		return null
	s.load_hold(r.ship.get("cargo", {}) as Dictionary, r.ship.get("goods", {}) as Dictionary)
	return s


## Moves `s` to a free dock position around the station, starting at slot `first`. False = none.
func _place(s: Ship, first: int) -> bool:
	var st := main.station
	var centre := st.com_world()
	for k in 8:
		var dir := Vector3.BACK.rotated(Vector3.UP, TAU * ((first + k) % 8) / 8.0)
		var pos := centre + dir * GoDockExec._standoff(s, st, dir)
		if Main.hull_near(st, pos, s.built_m * 0.5) or _crowded(s, pos):
			continue
		s.global_position = pos - (s.centre_world() - s.global_position)
		s.linear_velocity = Vector3.ZERO
		s.angular_velocity = Vector3.ZERO
		s.reset_physics_interpolation()
		return true
	return false


func _crowded(s: Ship, pos: Vector3) -> bool:
	for o in main.seats.seat_ships():
		if o != s and o.is_inside_tree() and not (o == main.player and _local_parked) \
				and o.centre_world().distance_to(pos) < (s.built_m + o.built_m) * 0.5:
			return true
	return false


func _bring_local() -> bool:
	var p := main.player
	if not is_instance_valid(p) or not p.alive or not p.is_inside_tree():
		return false
	if not _local_parked:
		return true
	if not _place(p, 0):
		return false
	_local_parked = false
	p.process_mode = Node.PROCESS_MODE_INHERIT
	p.visible = true
	if main.station.is_docked(p):
		main.seats.set_docked(LOCAL, "home")
	return true


func _park_local(r: Realm) -> void:
	var p := _ship_here(LOCAL)
	if p == null:
		return
	_snapshot(r, p)
	p.linear_velocity = Vector3.ZERO
	p.angular_velocity = Vector3.ZERO
	p.visible = false
	p.process_mode = Node.PROCESS_MODE_DISABLED   # takes the body out of the physics world
	_local_parked = true


## Plain data: class, seed, hold by block id (as `Realm.from_dict` hands it back from a save), position, and the body
## when it is damaged.
func _snapshot(r: Realm, s: Ship) -> void:
	var p := s.global_position if s.is_inside_tree() else s.position
	var snap := {"class": r.ship.get("class", s.class_id), "seed": r.ship.get("seed", 0), "cargo": s.cargo.duplicate(),
		"pos": [p.x, p.y, p.z]}
	if not s.goods.is_empty():
		snap["goods"] = s.goods.duplicate()
	if s.hull_fraction() < 0.9999:
		snap["body"] = GridCodec.body_snapshot(s)
	r.ship = snap


func _does(id: String) -> String:
	var seat := main.seats.get_seat(id)
	if id == LOCAL:
		if _local_parked:
			return "away"
		if main.build != null and main.build.active:
			return "building"
		return "docked" if seat != null and seat.docked_at != "" else "flying"
	var wait := (_due.get(id, 0) as int) - main.host_tick()
	if wait > 0:
		return "lost, back in %d s" % ceili(float(wait) / Engine.physics_ticks_per_second)
	if seat != null and seat.parked != "":
		return "parked"
	if seat == null or _flying(id) == null:
		return "stowed"
	var pilots := Autopilots.of(main)
	var it: Intent = pilots.current(id) if pilots != null else null
	if it != null and it.is_active():
		return DOES.get(it.name, it.name) as String
	if seat.docked_at != "":
		return "docked"
	var last := seat.intent   # the finished order; the autopilot itself keeps only a running one
	return "looking at a rock" if last.get("name") == "fly_to" and last.get("state") == "done" else "idle"


func _world_data(seat: PlayerSession) -> Dictionary:
	# While home is gone (its body freed, or its core) there is no room: nothing can be delivered.
	var st := main.station
	var stands := is_instance_valid(st) and st.is_alive()
	var store: Dictionary = st.storage if stands else {}
	var limits := (rules.get("store", {}) as Dictionary) if stands else {}
	var room := {Economy.STEEL: maxf(0.0, (limits.get("rest_at_steel", 0.0) as float)
		- (store.get(Economy.STEEL, 0.0) as float) - (store.get(Economy.IRON_ORE, 0.0) as float) * 0.5)}
	for item: String in Economy.ORE_BLOCK:
		room[item] = maxf(0.0, (limits.get("ore_cap", 0.0) as float) - (store.get(item, 0.0) as float))
	var me := realm(seat.id)
	var quota_left := _rule("rocks", "quota") if me == null else _rocks.quota_left(me)
	# Something to look at while there is nothing to mine: another rock every two minutes, another one for each seat.
	var look := _rocks.ore_rock(int(main.state.play_time / LOOK_S) + _realms.find(me))
	var here: Array = []
	for r in _realms:
		if _ship_here(r.id) != null:
			here.append({"id": r.id, "name": r.display_name, "does": _does(r.id)})
	return {"ore_left": _rocks.ore_left(), "quota_left": quota_left, "room": room,
		"asked": me.asked.duplicate() if me != null else {}, "here": here,
		"look": NetIds.of(main).id_of(look) if look != null else 0}


func _add_news(who: String, kind: String, n: float, item: String) -> void:
	var row := {"t_unix": Time.get_unix_time_from_system(), "who": who, "k": kind, "n": n, "item": item}
	_news.append(row)
	if _news.size() > NEWS_KEEP:
		_news.pop_front()
	_entry_key = -1.0
	happened.emit(row.duplicate())


func _rule(section: String, key: String) -> float:
	return (rules.get(section, {}) as Dictionary).get(key, 0.0) as float
