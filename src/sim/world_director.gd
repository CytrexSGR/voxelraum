class_name WorldDirector
extends Node
## Drives the faction simulation inside the game (docs/plan-faction-sim.md decisions 6, 7, 8; package F4): ticks
## `state.sim` on world time, builds its context, turns happenings into notifications and signals, installs the
## `Teams` relation function, hands battles over between the off-screen model and `LiveBattle`, forwards the home
## raid signals to the simulation and hands sieges to `RaidDirector`. It never writes simulation state itself: every
## change goes through a `FactionSim` function.
##
## `enabled` is off by default; `Main` switches it on when `Tuning.sim_enabled` is set and no autoplay runs, so the
## game plays exactly as before with the simulation off.

signal happened(h: Dictionary)

## Seconds of world time between refreshes of the cached home defence.
const DEFENCE_REFRESH_S := 60.0
## Without an edit of the station the cached defence is kept this long (turret damage does not always edit cells).
const DEFENCE_MAX_AGE_S := 600.0
## The player's kills of a faction pause its reputation recovery for this long.
const KILL_PAUSE_S := 600.0
## Seconds of world time between two syncs of the live shipment freighters (E4, Decision 6).
const LIVE_SYNC_S := 0.5
## World seconds between two shortage notices.
const SHORTAGE_GAP_S := 300.0
## A live battle ends itself at `battle_live_max_s`; one still live this long after that is handed back (S3).
const LIVE_OVERDUE_S := 60.0
## Reputation recovers up to this value (just above the hostile threshold).
const REP_RECOVER_TO := GameState.HOSTILE_BELOW

var main: Main
var sim: FactionSim
var enabled := false
## Count and cost of the ticks this director ran (budget tests, perf).
var ticks := 0
var tick_us_total := 0
var tick_us_max := 0
var tick_us_log: Array[int] = []

var _raid: RaidDirector
var _events: WorldEvents
var _synced := false
var _last_tick := 0.0
## World time of the last econ tick. Starts half a sim tick behind `_last_tick` (`_sync`), so the econ tick falls half a
## sim tick after each sim tick and never in the same frame (docs/plan-economy.md, Decision 3).
var _last_econ := 0.0
var _home_def: Dictionary = {}
var _home_def_t := -1.0e9
var _home_def_dirty := true
var _home_watched: VoxelBody
var _last_notify: Dictionary = {}
## Same key -> action of the toast that is live for it (`notify_folded` updates it).
var _last_action: Dictionary = {}
## Shortages not yet announced, "<system>|<item>" -> {"sid", "item"}, and when the last one was announced.
var _shortages: Dictionary = {}
var _shortage_at := -1.0e9
var _quiet := false
## Siege event ids that already got their `home_result` (an outcome is reported once).
var _sieges_done: Dictionary = {}
var _live_done: Dictionary = {}
var _last_kill: Dictionary = {}
var _rep_acc: Dictionary = {}
var _hostile_cache: Dictionary = {}
var _hostile_frame := -1
## Seconds (world time) of the last live-freighter sync (E4).
var _last_live := -1.0e9


func _ready() -> void:
	if main == null:
		main = get_parent() as Main
	if main == null:
		return
	if sim == null and main.state != null:
		sim = main.state.sim
	_events = main.events
	if _events != null:
		_events.system_entered.connect(_on_system_entered)
		_events.home_raid_resolved.connect(_on_home_raid_resolved)
		_events.ship_destroyed.connect(_on_ship_destroyed)
	if main.jump != null:
		main.jump.travel_started.connect(_on_travel_started)
		main.jump.travel_cancelled.connect(_on_travel_cancelled)
	if main.live != null:
		main.live.finished.connect(_on_live_finished)
	bind_raid(main.raid)


func _exit_tree() -> void:
	# A scene reload (load, restart) must not leave a live fight half counted.
	hand_back_live()


## Connects to the pirate raid director (tests swap it for a double).
func bind_raid(r: RaidDirector) -> void:
	if _raid != null and is_instance_valid(_raid):
		_raid.warning_started.disconnect(_on_raid_warning)
		_raid.wave_began.disconnect(_on_wave_began)
		_raid.wave_cleared.disconnect(_on_wave_cleared)
		_raid.station_lost.disconnect(_on_station_lost)
		_raid.attack_resolved.disconnect(_on_attack_resolved)
	_raid = r
	if _raid == null:
		return
	_raid.warning_started.connect(_on_raid_warning)
	_raid.wave_began.connect(_on_wave_began)
	_raid.wave_cleared.connect(_on_wave_cleared)
	_raid.station_lost.connect(_on_station_lost)
	_raid.attack_resolved.connect(_on_attack_resolved)


# --- Teams (decision 8) ---------------------------------------------------------------------------

## Installs the relation function: pirates hostile to all, a faction team vs the player iff the standing is HOSTILE,
## two faction teams iff at war, the same team never.
func install_teams() -> void:
	Teams.install(_team_hostile)


func _team_hostile(a: int, b: int) -> bool:
	if a == b:
		return false
	if a == Teams.PIRATES or b == Teams.PIRATES:
		return true
	var fa := Teams.faction_of(a)
	var fb := Teams.faction_of(b)
	if a == Teams.PLAYER or b == Teams.PLAYER:
		var f := fb if a == Teams.PLAYER else fa
		if f == "":
			return true
		return _hostile_to_player(f)
	if fa == "" or fb == "":
		return true
	return sim != null and sim.at_war(fa, fb)


## Standing lookups are cached per physics frame: turret scans ask this for every ship pair.
func _hostile_to_player(faction_id: String) -> bool:
	var fr := Engine.get_physics_frames()
	if fr != _hostile_frame:
		_hostile_frame = fr
		_hostile_cache.clear()
	if _hostile_cache.has(faction_id):
		return _hostile_cache[faction_id] as bool
	var v := main != null and main.state != null and main.state.standing(faction_id) == GameState.Standing.HOSTILE
	_hostile_cache[faction_id] = v
	return v


# --- ticking ----------------------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	var pt := PerfProbe.begin()
	var pm := PerfProbe.excl_mark()
	_director_tick(delta)
	PerfProbe.add_excl(PerfProbe.Slot.DIRECTOR, pt, pm)


func _director_tick(_delta: float) -> void:
	if not enabled or sim == null or main == null or main.state == null:
		return
	var now := main.state.world_time
	if not _synced:
		_sync(now)
	var tick_s := Tuning.g().sim_tick_s
	# The econ tick has its own due time and sits before the early return: frames without a sim tick are where it runs.
	if now - _last_econ >= tick_s:
		_last_econ = now
		var pe := PerfProbe.begin()
		_econ_tick(now)
		PerfProbe.add_nested(PerfProbe.Slot.ECON, pe)
	if now - _last_live >= LIVE_SYNC_S:
		_last_live = now
		guard_live()
		var pl := PerfProbe.begin()
		sync_live(now)
		PerfProbe.add_nested(PerfProbe.Slot.ECONLIVE, pl)
	if now - _last_tick < tick_s:
		return
	_last_tick = now
	# The timer includes the context: the defence scan (`RaidSim.defence_of`) is the one expensive part of a tick.
	var t0 := Time.get_ticks_usec()
	var ctx := home_context()
	var hs := sim.advance(now, ctx)
	_note_cost(Time.get_ticks_usec() - t0)
	_handle(hs)
	_recover_rep(tick_s)


## First frame after boot or load: no catch-up for the time the game was not running, fights that were live when the
## save was written go back off-screen, and a fight in the current system goes live again.
func _sync(now: float) -> void:
	_synced = true
	_last_tick = now
	_last_econ = now - 0.5 * Tuning.g().sim_tick_s
	if now - sim.t > 2.0 * Tuning.g().sim_tick_s:
		if sim.econ != null:
			sim.econ.shift(now - sim.t)
		sim.t = now
	_recover_stale_live(now)
	if main.state != null:
		_on_system_entered(main.state.current_system)


func _note_cost(us: int) -> void:
	ticks += 1
	tick_us_total += us
	tick_us_max = maxi(tick_us_max, us)
	tick_us_log.append(us)
	if tick_us_log.size() > 512:
		tick_us_log.remove_at(0)


## p95 of the logged tick costs in milliseconds (tests, perf notes).
func tick_ms_p95() -> float:
	if tick_us_log.is_empty():
		return 0.0
	var a: Array = tick_us_log.duplicate()
	a.sort()
	return (a[mini(a.size() - 1, int(float(a.size()) * 0.95))] as float) / 1000.0


## `current_system` changes only when a jump arrives, still in the tunnel. While the jump charges, spools or flies there
## the player is in no system: a battle falling due must not start where he just was.
func _between_systems() -> bool:
	var j := main.jump
	if j == null:
		return false
	match j.state:
		JumpController.State.CHARGE, JumpController.State.SPOOL:
			return true
		JumpController.State.TUNNEL:
			return main.state.current_system != j.target
	return false


## The `ctx` of `FactionSim.advance` for the running game.
func home_context() -> Dictionary:
	var sys := 0
	var rep := {}
	var level := 0
	if main != null and main.state != null:
		sys = -1 if _between_systems() else main.state.current_system
		for f in Factions.builders():
			rep[f.id] = main.state.rep(f.id)
		level = main.raid.pirate_level if main.raid != null else 0
	var ctx := {"home_defence": _home_defence(), "home_external": true, "player_system": sys, "rep": rep,
		"pirate_level": level}
	if sim != null and sim.heads != null and main != null and main.state != null:
		# A head asks the player for help only while a mission fits.
		ctx["mission_free"] = main.state.missions.size() < Tuning.g().missions_max_active
	return ctx


## `RaidSim.defence_of(station)`, refreshed every `DEFENCE_REFRESH_S` of world time, also while the player is away
## (the detached station is still in memory). {} without a station.
func _home_defence() -> Dictionary:
	if main == null or main.state == null:
		return {}
	var now := main.state.world_time
	var st := main.station
	if st != _home_watched:
		# A new station (load, rebuild): watch its edits so the scan runs when something changed, not on a timer.
		_home_watched = st
		_home_def_dirty = true
		if st != null and is_instance_valid(st):
			st.cells_edited.connect(func() -> void: _home_def_dirty = true)
	var age := now - _home_def_t
	if age < DEFENCE_REFRESH_S or (not _home_def_dirty and age < DEFENCE_MAX_AGE_S):
		return _home_def
	_home_def_t = now
	_home_def_dirty = false
	if st == null or not is_instance_valid(st) or st.grid == null:
		_home_def = {}
	else:
		_home_def = RaidSim.defence_of(st)
	return _home_def


## One sim tick at once (tests, playtests).
func tick_now() -> Array[Dictionary]:
	if sim == null:
		return [] as Array[Dictionary]
	var t0 := Time.get_ticks_usec()
	var ctx := home_context()
	var hs := sim.tick(ctx)
	_note_cost(Time.get_ticks_usec() - t0)
	if main != null and main.state != null:
		_last_tick = main.state.world_time
	_handle(hs)
	return hs


## Event id, -1 = none (playtests). `kind`: "border", "raid" (pirates), "counter", "nest", "expand", "siege".
func debug_force(kind: String, target: int, attacker: String, lead_s: float) -> int:
	if sim == null:
		return -1
	var k := -1
	match kind:
		"border":
			k = SimEvent.Kind.BORDER_ATTACK
		"raid", "pirate":
			k = SimEvent.Kind.PIRATE_RAID
		"counter":
			k = SimEvent.Kind.COUNTER
		"nest":
			k = SimEvent.Kind.NEST_STRIKE
		"expand":
			k = SimEvent.Kind.EXPAND
		"siege":
			k = SimEvent.Kind.HOME_SIEGE
	if k < 0:
		return -1
	var ev := sim.force_event(k, target, attacker, lead_s)
	if ev == null:
		return -1
	tick_now()
	return ev.id


## Fast-forwards the off-screen world (playtests), never the live scene: a fight in the current system is a LIVE
## event, the simulation does not step it. World time moves with it so the simulation clock stays in step; the
## notifications of the skipped time are not shown, but a warning of an event that is still coming (WARNED at the end
## of the skipped time) fires as it would after the same time in play.
func debug_advance(seconds: float) -> void:
	if sim == null or main == null or main.state == null or seconds <= 0.0:
		return
	main.state.world_time += seconds
	var now := main.state.world_time
	_quiet = true
	# Walk from the sim's own clock, one tick at a time, the economy ticking at its own due times in between. The
	# happenings are collected and handled once afterwards, as the old single `advance` call did.
	var tick_s := Tuning.g().sim_tick_s
	var collected: Array[Dictionary] = []
	_last_econ = maxf(_last_econ, sim.t)
	while sim.t + tick_s <= now + 0.0001:
		var before := sim.t
		collected.append_array(sim.advance(sim.t + tick_s, home_context()))
		while _last_econ + tick_s <= sim.t + 0.0001:
			_last_econ += tick_s
			_econ_tick(_last_econ)
		if sim.t <= before:
			break  # sim disabled: no clock movement, nothing more to walk
	while _last_econ + tick_s <= now + 0.0001:
		_last_econ += tick_s
		_econ_tick(_last_econ)
	_handle(collected)
	_quiet = false
	_last_tick = now
	_last_econ = now
	var pending: Array[SimEvent] = sim.events.duplicate()
	for e in pending:
		if e.phase == SimEvent.Phase.WARNED:
			_notify_warn({"event": e.id})


# --- happenings ---------------------------------------------------------------------------------------

func _handle(hs: Array[Dictionary]) -> void:
	for h in hs:
		happened.emit(h)
		if _events != null:
			_events.sim_event.emit(h)
		var type := h.get("type", "") as String
		match type:
			"warn":
				_notify_warn(h)
			"live":
				_on_live_happening(h)
			"end":
				_on_end(h)
			"flip":
				_on_flip(h)
			"war", "truce":
				_on_relation(h, type)
			"home_attack":
				_on_home_attack(h)
			"start":
				if _events != null and not _is_home_id(h.get("event", -1) as int):
					_events.battle_started.emit(h.get("event", -1) as int, h.get("system", -1) as int, false)


func _is_home_id(event_id: int) -> bool:
	var ev := sim.event(event_id) if sim != null else null
	return ev != null and ev.is_home()


func _now() -> float:
	return main.state.world_time if main != null and main.state != null else 0.0


func _say(text: String, level: int, action := "", key := "") -> void:
	if _events == null or _quiet:
		return
	if key != "":
		var last := _last_notify.get(key, -1.0e9) as float
		if _now() - last < Tuning.g().notify_gap_s:
			# Not dropped: the live toast learns the newest target (J opens it).
			var old := _last_action.get(key, "") as String
			if old != "" and action != "":
				_last_action[key] = action
				_events.notify_folded.emit(old, text, action)
			return
		_last_notify[key] = _now()
		_last_action[key] = action
	_events.notify.emit(text, level, action)


## Lane hops (every lane, locks ignored) from `a` to `b`, `max_hops + 1` when farther.
static func lane_hops(g: Galaxy, a: int, b: int, max_hops: int) -> int:
	if a == b:
		return 0
	var dist := {a: 0}
	var q: Array[int] = [a]
	while not q.is_empty():
		var u: int = q.pop_front()
		var d := dist[u] as int
		if d >= max_hops:
			continue
		for l in g.links_of(u):
			var v := g.other_end(l, u)
			if dist.has(v):
				continue
			if v == b:
				return d + 1
			dist[v] = d + 1
			q.append(v)
	return max_hops + 1


## "Cranefolk attack Vael Theta" without the defender tail of `SimEvent.label`.
func _plain_label(ev: SimEvent) -> String:
	var t := ev.label(main.state.galaxy if main != null and main.state != null else null, _home_word())
	if ev.defender != "" and ev.defender != "player":
		var i := t.rfind(" (")
		if i > 0:
			t = t.substr(0, i)
	return t


func _home_word() -> String:
	return main.state.home_title("your station") if main != null and main.state != null else "your station"


func _faction_friendly(faction_id: String) -> bool:
	return faction_id != "" and faction_id != "player" and main != null and main.state != null \
			and main.state.standing(faction_id) >= GameState.Standing.FRIENDLY


func _near_player(system_id: int) -> bool:
	if main == null or main.state == null:
		return false
	return lane_hops(main.state.galaxy, main.state.current_system, system_id, Tuning.g().notify_hops) <= Tuning.g().notify_hops


func _notify_warn(h: Dictionary) -> void:
	var ev := sim.event(h.get("event", -1) as int)
	if ev == null:
		return
	var left := maxi(int(roundf(ev.t_start - _now())), 0)
	var sys := ev.target
	if ev.kind == SimEvent.Kind.HOME_SIEGE:
		_say("%s fleet heading for %s" % [Trade.faction_name(ev.attacker), _home_word()], WorldEvents.Level.DANGER, "map")
		return
	if ev.kind == SimEvent.Kind.HOME_RAID:
		return
	var plain := _plain_label(ev)
	var action := "map:%d" % sys
	if _faction_friendly(ev.defender):
		_say("%s ask for help: %s in %d s" % [Trade.faction_name(ev.defender), plain, left], WorldEvents.Level.WARN,
				action, "help:%d:%s" % [ev.kind, ev.defender])
	elif _near_player(sys):
		_say("%s in %d s" % [plain, left], WorldEvents.Level.WARN, action, "near:%d" % ev.kind)


func _on_relation(h: Dictionary, type: String) -> void:
	var a := h.get("attacker", "") as String
	var b := h.get("defender", "") as String
	if _events != null:
		_events.relation_changed.emit(a, b, sim.rel_state(a, b))
	var text := h.get("text", "") as String
	if text == "":
		text = "%s and %s are at war" % [Trade.faction_name(a), Trade.faction_name(b)] if type == "war" \
				else "%s and %s agree to a truce" % [Trade.faction_name(a), Trade.faction_name(b)]
	_say(text, WorldEvents.Level.WARN if type == "war" else WorldEvents.Level.INFO,
			_relation_action(a, b, h.get("system", -1) as int))


## "map:<system id>" for war or truce news that concerns the player's surroundings (`notify_hops` around him and his
## home): the system of the news, else the closest one that `a` or `b` holds. "" when there is none.
func _relation_action(a: String, b: String, system_id: int) -> String:
	if main == null or main.state == null or sim == null:
		return ""
	var near := MarketReport.covered(main.state, Tuning.g().notify_hops)
	if near.has(system_id):
		return "map:%d" % system_id
	var best := -1
	var best_hops := 0
	for s in near:
		var f := sim.owner(s)
		if f != a and f != b:
			continue
		var hops := lane_hops(main.state.galaxy, main.state.current_system, s, main.state.galaxy.systems.size())
		if best < 0 or hops < best_hops:
			best = s
			best_hops = hops
	return "" if best < 0 else "map:%d" % best


func _on_flip(h: Dictionary) -> void:
	var sys := h.get("system", -1) as int
	var old_owner := h.get("defender", "") as String
	var new_owner := h.get("attacker", "") as String
	if main != null and main.state != null:
		_reset_market(sys)
		if sys == main.state.current_system and main.system != null:
			main.system.apply_owner(new_owner)
	if _events != null:
		_events.ownership_changed.emit(sys, old_owner, new_owner)
	if main != null and main.state != null and main.state.visited.has(sys):
		var text := h.get("text", "") as String
		if text == "":
			var info := main.state.galaxy.get_system(sys)
			text = "%s takes %s" % [Trade.faction_name(new_owner), info.name if info != null else "a system"]
		_say(text, WorldEvents.Level.INFO, "map:%d" % sys)


## A flipped system's stations restart their stock record (prices and targets come from the new owner).
func _reset_market(system_id: int) -> void:
	var g := main.state.galaxy
	var info := g.get_system(system_id)
	if info == null:
		return
	for e in SystemContent.describe(info, g).stations:
		main.state.market.erase(e["id"] as String)


func _on_end(h: Dictionary) -> void:
	var id := h.get("event", -1) as int
	# A live fight and a siege announce their own end (with player_present); only off-screen results come from here.
	if _events != null and not _sieges_done.has(id) and not _live_done.has(id):
		_events.battle_ended.emit(id, h.get("system", -1) as int, h.get("result", {}) as Dictionary)


# --- live battles and hand-over (decision 7) ----------------------------------------------------------

func _on_live_happening(h: Dictionary) -> void:
	var ev := sim.event(h.get("event", -1) as int)
	if ev == null or ev.is_home():
		return
	_begin_live(ev, true)


func _begin_live(ev: SimEvent, arriving: bool) -> void:
	if main == null or main.live == null or main.live.is_active():
		return
	ev.player_present = true
	var survivors := {} if arriving else sim.go_live(ev.id, _now())
	main.live.begin(ev, survivors, arriving)
	if _events != null:
		_events.battle_started.emit(ev.id, ev.target, true)


## Arrival: an off-screen fight running in this system goes live from its current state.
func _on_system_entered(system_id: int) -> void:
	if not enabled or sim == null:
		return
	for ev in sim.events_at(system_id):
		if ev.is_home() or ev.phase != SimEvent.Phase.ACTIVE:
			continue
		_begin_live(ev, false)
		break


## Leaving (gate charge or jump spool start), death, load: the live fight continues off-screen.
func _on_travel_started(_target: int) -> void:
	hand_back_live()


## A cancelled gate charge or jump spool: the player stays, so a fight that was handed back at the start of the
## travel runs live again from its stored state (same path as an arrival).
func _on_travel_cancelled(_reason: String) -> void:
	if main == null or main.state == null or main.player == null or not is_instance_valid(main.player) or not main.player.alive:
		return
	_on_system_entered(main.state.current_system)


## Safety net (sandbox S3): a live battle ends itself at `battle_live_max_s`. One that is still live `LIVE_OVERDUE_S` after
## that (its end handler failed half way, so it stays active and never ends) goes back off-screen like a battle the player left.
func guard_live() -> void:
	if main == null or main.live == null or not is_instance_valid(main.live) or not main.live.is_active():
		return
	var age := main.live.age_s()
	if age <= Tuning.g().battle_live_max_s + LIVE_OVERDUE_S:
		return
	push_warning("WorldDirector: live battle %d overdue (%.0f s), handed back off-screen" % [main.live.event_id(), age])
	hand_back_live()


func hand_back_live() -> void:
	if sim == null or main == null or main.live == null or not is_instance_valid(main.live) or not main.live.is_active():
		return
	var hb := main.live.hand_back()
	if hb.is_empty():
		return
	sim.back_offscreen(hb["event"] as int, _now(), hb.get("survivors", {}) as Dictionary)


## A save written during a live fight holds that event in phase LIVE although nothing is live after loading: it goes
## back off-screen with its stored battle state (empty survivors = unchanged).
func _recover_stale_live(now: float) -> void:
	for ev: SimEvent in sim.events.duplicate():
		if ev.phase == SimEvent.Phase.LIVE and not ev.is_home():
			sim.back_offscreen(ev.id, now, {})


func _on_live_finished(event_id: int, result: Dictionary) -> void:
	if sim == null:
		return
	var ev := sim.event(event_id)
	var res := result.duplicate(true)
	res["player_present"] = true
	_live_done[event_id] = true
	if ev != null:
		res["player_kills"] = ev.player_kills
	var sys := ev.target if ev != null else -1
	_handle(sim.finish(event_id, _now(), res))
	if _events != null:
		_events.battle_ended.emit(event_id, sys, res)


## Warned or active events of friendly factions within `notify_hops` (UI).
func help_requests() -> Array[SimEvent]:
	var out: Array[SimEvent] = []
	if sim == null or main == null or main.state == null:
		return out
	for ev in sim.events:
		if ev.is_home() or ev.phase < SimEvent.Phase.WARNED or ev.phase > SimEvent.Phase.LIVE:
			continue
		if _faction_friendly(ev.defender) and _near_player(ev.target):
			out.append(ev)
	return out


# --- home: pirate raids are recorded, sieges are handed over (decision 6) ---------------------------

func _siege_running() -> bool:
	return _raid != null and not _raid.current_attack().is_empty()


func _on_raid_warning(index: int, size: int, _seconds: float) -> void:
	if sim != null and not _siege_running():
		_handle(sim.note_home_raid(index, size, "warn", {}))


## With the first ship: the player may leave before the last has jumped in.
func _on_wave_began(index: int, size: int) -> void:
	if sim != null and not _siege_running():
		_handle(sim.note_home_raid(index, size, "live", {}))


func _on_wave_cleared(index: int) -> void:
	if sim != null and not _siege_running():
		_handle(sim.note_home_raid(index, 0, "cleared", {}))


func _on_station_lost() -> void:
	if sim != null and _raid != null:
		_handle(sim.note_home_raid(_raid.raid_index, 0, "lost", {}))


func _on_home_raid_resolved(result: Dictionary) -> void:
	if sim == null or not result.has("raid_index"):
		return
	_handle(sim.note_home_raid(result["raid_index"] as int, result.get("size", 0) as int, "away", result))


## A HOME_SIEGE became active: queue it with the home gate facing its staging system as spawn point.
func _on_home_attack(h: Dictionary) -> void:
	var id := h.get("event", -1) as int
	var ev := sim.event(id)
	if ev == null or _raid == null or _sieges_done.has(id):
		return
	var attack := sim.home_attack(id)
	if attack.is_empty():
		return
	attack["spawn_from"] = _spawn_from(ev.from_system)
	if not _raid.queue_attack(attack):
		if _raid.phase == RaidDirector.Phase.LOST:
			# The station is already gone: the siege cannot be repelled.
			_on_attack_resolved(id, {"win": false, "turrets_lost": 0, "core_lost": true, "skipped": true})
			return
		if _raid.queued_attacks().any(func(q: Dictionary) -> bool: return (q["event"] as int) == id) \
				or (_raid.current_attack().get("event", -1) as int) == id:
			return  # already queued or running: its own resolution will come
		# The raid director cannot take it (stub, sim off, or it is gone): report a repelled siege instead of leaving
		# the event active for ever.
		if not _raid.peaceful:
			push_warning("WorldDirector: siege %d was not accepted by RaidDirector" % id)
		_on_attack_resolved(id, {"win": true, "turrets_lost": 0, "core_lost": false, "skipped": true})


func _on_attack_resolved(event_id: int, result: Dictionary) -> void:
	if sim == null or _sieges_done.has(event_id):
		return
	_sieges_done[event_id] = true
	var res := result.duplicate(true)
	var ev := sim.event(event_id)
	var sys := ev.target if ev != null else -1
	_handle(sim.home_result(event_id, res))
	if _events != null:
		_events.battle_ended.emit(event_id, sys, res)
		# The away path toasts its own result (HomeKeeper); a siege fought live gets one here.
		if res.get("live", false) as bool and not res.get("skipped", false) as bool and not res.get("core_lost", false) as bool:
			var won := res.get("win", false) as bool
			_events.notify.emit(live_siege_text(res, _home_word()), WorldEvents.Level.INFO if won else WorldEvents.Level.WARN, "")


## Result toast of a siege fought live: who won, turrets lost, what was taken.
## "Cranefolk siege repelled: 1 turret lost, nothing taken" / "...: 2 turrets lost, 3 blocks and 20 % of the storage taken".
static func live_siege_text(res: Dictionary, station := "your station") -> String:
	var who := Trade.faction_name(str(res.get("faction", "")))
	var n_t := RaidDirector._i(res.get("turrets_lost", 0))
	var won := res.get("win", false) as bool
	var lost := "%d turret%s lost" % [n_t, "" if n_t == 1 else "s"]
	var n_b := RaidDirector._i(res.get("blocks_stolen", 0))
	var loot := roundi((res.get("loot_frac", 0.0) as float) * 100.0)
	var taken := PackedStringArray()
	if n_b > 0:
		taken.append("%d block%s" % [n_b, "" if n_b == 1 else "s"])
	if loot > 0:
		taken.append("%d %% of the storage" % loot)
	var tail := "nothing taken" if taken.is_empty() else " and ".join(taken) + " taken"
	return "%s %s: %s, %s" % [who, "siege repelled" if won else "sieged " + station, lost, tail]


## Home-local position of the home gate on the way to `from_system` (fewest lanes, locks ignored), ZERO when unknown.
func _spawn_from(from_system: int) -> Vector3:
	if main == null or main.state == null or from_system < 0:
		return Vector3.ZERO
	var g := main.state.galaxy
	var home := g.home_id
	var link := first_link_towards(g, home, from_system)
	if link < 0:
		return Vector3.ZERO
	var gid := Galaxy.gate_id(link, home)
	var root := main.home_root as SystemSpace
	if root == null:
		return Vector3.ZERO
	for gt in root.gates():
		if gt.gate_id == gid:
			return gt.position
	return Vector3.ZERO


## Link id of the first lane on the shortest path (lane hops, every lane) from `a` to `b`, -1 when none.
static func first_link_towards(g: Galaxy, a: int, b: int) -> int:
	if a == b:
		return -1
	var first := {}
	var q: Array[int] = [a]
	var seen := {a: true}
	while not q.is_empty():
		var u: int = q.pop_front()
		for l in g.links_of(u):
			var v := g.other_end(l, u)
			if seen.has(v):
				continue
			seen[v] = true
			first[v] = (l["id"] as int) if u == a else (first[u] as int)
			if v == b:
				return first[v] as int
			q.append(v)
	return -1


# --- reputation ---------------------------------------------------------------------------------------

func _on_ship_destroyed(_system_id: int, ship: Ship, killer: Node) -> void:
	if ship != null and ship.has_meta("shipment_id"):
		_on_shipment_ship_died(ship, killer)
	_spare_beaten_off(ship)
	if ship == null or killer == null or main == null:
		return
	if Wingmen.credited(main, killer, main.player) != main.player:   # a wingman's kill is the owner's (S14)
		return
	_last_kill[ship.faction_id] = _now()


## Only fighting changes a shipment's outcome: once every ship of a staged ambush is dead, the stored loss roll is cleared
## at once, so leaving before the freighter departs no longer applies it.
func _spare_beaten_off(ship: Ship) -> void:
	if ship == null or main == null or main.traffic == null or sim == null or sim.econ == null:
		return
	for id in main.traffic.shipment_ids():
		var ambush := main.traffic.ambush_ships(id)
		if ambush.has(ship) and ambush.all(func(s: Ship) -> bool: return not s.alive):
			sim.econ.spare_shipment(id)


# --- economy: the trade port, live freighters, notifications (E4, docs/plan-economy.md Decisions 6 and 8) -------------

## One econ tick: the home offers go in, the pickups are applied to the bases, losses and shortage changes become signals
## and, for the owner who hears of them (`EconView.notify_for`), a notification. With the economy off this is the old call.
func _econ_tick(now: float) -> void:
	var offers := home_offers()
	var res := sim.econ_tick({"now": now, "home_offers": offers})
	if res.is_empty() or main == null:
		return
	var pickups := res.get("pickups", {}) as Dictionary
	for b: String in pickups:
		if main.home_keeper != null:
			_apply_pickups(b, pickups[b] as Array)
	for l: Dictionary in res.get("losses", []) as Array:
		if _events != null:
			_events.shipment_lost.emit(l["id"] as int, l["sid"] as int, l["item"] as String, l["units"] as float, l["cause"] as String, l["base_id"] as String)
		_notify_loss(l)
	for c: Dictionary in res.get("shortages", []) as Array:
		if _events != null:
			_events.shortage_changed.emit(c["sid"] as int, c["item"] as String, c["short"] as bool)
		note_shortage(c)
	send_shortage()


## Applies the pickups of base `base_id`. A bought load can find the storage filled, or capacity lost, since it was
## ordered: the keeper clamps it, and the share that found no room is paid back.
func _apply_pickups(base_id: String, rows: Array) -> void:
	for row: Dictionary in rows:
		var stored := main.home_keeper.apply_pickups(base_id, [row])["units"] as float
		var units := row.get("units", 0.0) as float
		var paid := row.get("paid", 0) as int
		if base_id != Bases.HOME or units <= 0.0 or paid <= 0:
			continue
		var back := roundi(float(paid) * clampf((units - stored) / units, 0.0, 1.0))
		if back <= 0:
			continue
		# Straight to the wallet: a pickup row with credits would read as a filled sell order (`ObsEcon`).
		var seats := Seats.of(main)
		var wallet := seats.record if seats != null else PlayerRecord.new(main.state)
		wallet.add_credits(back)
		_say("%s storage full: %d %s found no room, %d credits paid back." % [main.state.home_title("Home"), roundi(units - stored),
			Economy.item_name(row["item"] as String), back], WorldEvents.Level.WARN, "", "ship%d" % (row["shipment"] as int))


## The `ctx["home_offers"]` of this tick (shape: `EconSim`): the base "home" when it has a trade port, from its storage,
## keep floors and standing orders. {} with the economy off, no port or no orders. `"credits"` (an added key) is the
## owner's balance, so a buy row never promises more than he can pay.
func home_offers() -> Dictionary:
	var out := {}
	if main == null or sim == null or sim.econ == null or not Tuning.g().econ_enabled:
		return out
	var st := FactoryCommands.station_of(main, Bases.HOME)
	if st == null or st.block_count(Blocks.TRADE_PORT) < 1:
		return out
	var ord := sim.econ.orders.get(Bases.HOME, {}) as Dictionary
	if ord.is_empty():
		return out
	var rows := {}
	var items: Array = ord.keys()
	items.sort()
	for item: String in items:
		var o := ord[item] as Dictionary
		var have := st.amount(item)
		var units := 0.0
		if (o["side"] as String) == "sell":
			units = maxf(have - maxf(o["units"] as float, st.reserve_of(item)), 0.0)
		else:
			units = maxf(minf(o["units"] as float, st.capacity()) - have, 0.0)
		if units > 0.0:
			rows[item] = {"side": o["side"], "units": units, "price": o["price"] as int}
	if rows.is_empty():
		return out
	var seats := Seats.of(main)
	var credits := float(seats.record.credits()) if seats != null else float(main.state.credits)
	out[Bases.HOME] = {"sys": main.state.galaxy.home_id, "rows": rows, "credits": credits}
	return out


func _local_owner() -> String:
	var seats := Seats.of(main) if main != null else null
	return seats.local_seat().owner_id if seats != null else Bases.LOCAL_OWNER


func _notify_loss(l: Dictionary) -> void:
	if not EconView.of(main).notify_for(_local_owner(), l):
		return
	var why := {"pirates": "pirates", "player": "a pilot", "blockade": "a blockade"}.get(l["cause"], "pirates") as String
	_say("Shipment lost to %s: %d %s." % [why, roundi(l["units"] as float), Economy.item_name(l["item"] as String)], WorldEvents.Level.WARN, "", "ship%d" % (l["id"] as int))


## Keeps one shortage change of the economy: a new one waits to be announced, an ended one is dropped.
func note_shortage(c: Dictionary) -> void:
	var key := "%d|%s" % [c["sid"] as int, c["item"] as String]
	if c["short"] as bool:
		_shortages[key] = {"sid": c["sid"], "item": c["item"]}
	else:
		_shortages.erase(key)


## Announces one waiting shortage, at most every `SHORTAGE_GAP_S`: the dearest one among the systems within
## `notify_hops` gates of the player or his home, with the station that pays most for the item there.
func send_shortage() -> void:
	if _events == null or _quiet or _shortages.is_empty() or _now() - _shortage_at < SHORTAGE_GAP_S:
		return
	var near := MarketReport.covered(main.state, Tuning.g().notify_hops)
	var best := {}
	var best_key := ""
	for key: String in _shortages:
		var c := _shortages[key] as Dictionary
		if not near.has(c["sid"] as int):
			continue
		var offer := _shortage_offer(c["sid"] as int, c["item"] as String)
		if not offer.is_empty() and (best.is_empty() or (offer["price"] as int) > (best["price"] as int)):
			best = offer
			best_key = key
	if best.is_empty():
		return
	_shortages.erase(best_key)
	_shortage_at = _now()
	_say("%s is short of %s and pays %d Cr each." % [best["title"], Economy.item_name(best["item"] as String), best["price"] as int],
			WorldEvents.Level.INFO, "map:%d" % (best["sid"] as int))


## Where in system `sid` the player gets most for `item`: {"sid", "item", "price", "title"}, {} when nobody there would
## buy it from him.
func _shortage_offer(sid: int, item: String) -> Dictionary:
	var st := main.state
	var info := st.galaxy.get_system(sid)
	var best := {}
	if info == null:
		return best
	for e in SystemContent.describe(info, st.galaxy).stations:
		if Market.site_of(st, e) == null or Trade.refusal(st, e) != "" or not Market.trades(e, st).has(item):
			continue
		var price := Market.sell_price(st, e, info, item)
		if price > 0 and (best.is_empty() or price > (best["price"] as int)):
			best = {"sid": sid, "item": item, "price": price, "title": Trade.station_title(st, e)}
	return best


## Live freighters of the occupied systems (`EconLive.occupied`) and what they report: a surviving freighter spares its
## shipment's staged loss, a freighter that got through earns the engaged owners `rep_escort_hop` with its faction.
func sync_live(now: float) -> void:
	if main == null or sim == null or sim.econ == null or main.traffic == null or not Tuning.g().econ_enabled:
		return
	for ev: Dictionary in main.traffic.sync_shipments(sim.econ, now, EconLive.occupied(main)):
		match ev["type"] as String:
			"spare":
				sim.econ.spare_shipment(ev["id"] as int)
			"survived":
				var fid := ev["faction"] as String
				var seats := Seats.of(main)
				if fid == "" or seats == null:
					continue
				for owner_id in ev["engaged"] as PackedStringArray:
					for seat in seats.all():
						if seat.owner_id == owner_id:
							seat.record.add_rep(fid, Tuning.g().rep_escort_hop)
							break


## A shipment freighter died: a seat's kill is a "player" loss (reputation with the owner faction for that seat's owner
## only, the cargo drops as a crate worth `econ_player_loot_share`), any other death is a pirate loss.
func _on_shipment_ship_died(ship: Ship, killer: Node) -> void:
	if sim == null or sim.econ == null or main == null:
		return
	var id := ship.get_meta("shipment_id") as int
	var seats := Seats.of(main)
	var seat := seats.seat_of_ship(killer as Ship) if (seats != null and killer is Ship) else null
	if seat == null:
		sim.econ.lose_shipment(id, "pirates", "")
		return
	sim.econ.lose_shipment(id, "player", seat.owner_id)
	if ship.faction_id != "":
		seat.record.add_rep(ship.faction_id, -Tuning.g().rep_freighter_kill)
	var host := ship.get_parent()
	if host == null:
		return
	for item: String in ship.goods:
		var units := (ship.goods[item] as float) * Tuning.g().econ_player_loot_share
		if units > 0.0:
			LootContainer.drop(host, ship.global_position, item, units)


## The player killed something of `faction_id` that is not a ship event (an escape shuttle): the faction's kill pause
## starts as it does for a ship.
func note_kill(faction_id: String) -> void:
	_last_kill[faction_id] = _now()


## A hostile phase ends unless the player keeps it going: reputation recovers `rep_recover_per_h` towards the hostile
## threshold while he kills none of that faction's ships.
func _recover_rep(dt: float) -> void:
	if main == null or main.state == null:
		return
	var per_s := Tuning.g().rep_recover_per_h / 3600.0
	for f in Factions.builders():
		if f.sim_role != "territorial":
			continue
		var r := main.state.rep(f.id)
		if r >= REP_RECOVER_TO:
			_rep_acc.erase(f.id)
			continue
		if _now() - (_last_kill.get(f.id, -1.0e9) as float) < KILL_PAUSE_S:
			continue
		var acc := (_rep_acc.get(f.id, 0.0) as float) + per_s * dt
		var whole := int(acc)
		if whole >= 1:
			main.state.add_rep(f.id, mini(whole, REP_RECOVER_TO - r))
			acc -= float(whole)
		_rep_acc[f.id] = acc
