class_name StationRaid
extends Node
## A raid on a faction's station (docs/plan-sandbox-7-plunder.md): declared by holding a key, or forced by taking a tenth
## of its condition. Its guns fall silent as the condition falls and at `OPEN_AT` the hold opens; the owner answers with
## two patrols and hunts him afterwards. A permanent child of `Main`. The simulation only learns of it through
## `EconSim.trade` and `add_station_hp`.

enum Phase { IDLE, DECLARED, OPEN, LEFT }

const ACTION := "raid_station"
const RANGE_M := 1500.0
## Farther than this from the station for so many seconds and the raid is over.
const LEAVE_M := 3000.0
const LEAVE_S := 30.0
const HOLD_S := 2.0
const COOLDOWN_S := 21600.0
const OPEN_AT := 0.3
## The damage to the condition while a raid runs is divided by this: small, large, landmark.
## A frigate or cruiser with good parts opens a small hold in about 35 s and a landmark's in about 80 s.
const DIVISOR: Array[float] = [12.0, 16.0, 24.0]
## Share of the condition that counts as a declaration without one.
const DECLARED_AT := 0.1
const HIT_REP := -5
## So long he may hit a station that is not his enemy before it takes it seriously: the autopilot leaves the crosshair on
## the station it flew to, and one press of the trigger there was a raid. A pause of `WARN_AGAIN_S` starts it anew.
const WARN_S := 3.0
const WARN_AGAIN_S := 20.0
static var warn_s := WARN_S   # tests that hit once and want the answer set 0
const RAID_REP := -20
## Goods of one raid: units in all, what the shelf keeps as a share of its target and the most taken of what is there.
const GOODS_MAX := 720.0
const KEEP_SHARE := 0.25
const TAKE_SHARE := 0.5
## Seconds after the declaration at which the first and the second patrol come.
const PATROL_S := 120.0
const PATROL2_S := 300.0
const GATE_SPACING := 40.0
## The panel stays this long after the key is let go.
const LINGER_S := 6.0
const SALT := 0x7a1d
## On a patrol ship: its wave and its place in it, so that a save knows who is left.
const ROW := &"raid_row"
## Frames a loaded raid waits for its station to stand.
const RESUME_FRAMES := 600


## A patrol ship of a raid: it fights like a ship in a battle, and goes for him wherever he is.
class Raider extends NpcPilot:
	func _pick_battle_target() -> VoxelBody:
		var best := super()
		if best != null or not _armed_cached:
			return best
		var p := _player_ship()
		if p != null and p.alive and Teams.hostile(ship.team, p.team) and Escape.targetable(p):
			return p
		return null


var main: Main
var phase := Phase.IDLE
var station: NpcStation = null
var station_id := ""
var faction_id := ""
var system_id := -1
## Seconds since the declaration.
var elapsed := 0.0
var _waves := 0
## Seconds he has been farther than `LEAVE_M` away.
var _away := 0.0
## Frames left to take up the raid of a save, 0 when there is none.
var _resume_in := RESUME_FRAMES
var _guns := 0
## Why the hold stays shut in a raid that was forced on him, "" when it opens.
var _hold_shut := ""
## The damage done in this raid as of the last tick (the station may be gone before it ends) and how many stations of the
## faction share it.
var _loss := 0.0
var _stations := 1
var _parts: Array[String] = []
var _crates: Array[LootContainer] = []
var _ships: Array[Ship] = []
## Per wave the blueprints of its ships, made off the main thread: [{"class", "seed", "task", "box"}].
var _prepared: Array = []
## Stations of this visit that he took condition off: they recover as the simulation repairs.
var _hurt: Array[NpcStation] = []
var _repaired_at := 0.0
var _hold_s := 0.0
var _pressed := false
var _show_s := 0.0
var _shown: NpcStation = null


func setup(m: Main) -> void:
	main = m
	process_mode = Node.PROCESS_MODE_PAUSABLE


## Raid commands, next to the other command sets.
static func install(cmds: Commands, m: Main) -> void:
	cmds.register("raid_station", {"level": "L1",
		"summary": "Declare a raid on a faction station within 1500 m (default: the targeted one). Its hold opens at 30 % condition; patrols come and the faction hunts you.",
		"args": {"station": {"type": "station"}}}, _v_raid.bind(m), _x_raid.bind(m))
	cmds.register("pay_fine", {"level": "L1", "summary": "Pay the fine at the Salvager station you are docked at: the faction stops hunting you.",
		"args": {"faction": {"type": "string", "required": true, "min": 1, "max": 32}}}, _v_fine.bind(m), _x_fine.bind(m))


static func _v_raid(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	if not CoreCommands.is_captain(m, seat):
		return CmdResult.fail("not_allowed", "Only the owner does that.")
	var st := m.station_raid.named(args.get("station", "") as String)
	var why := m.station_raid.refusal(st)
	return CmdResult.fail("refused", why) if why != "" else null


static func _x_raid(_seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	var st := m.station_raid.named(args.get("station", "") as String)
	var told := m.station_raid.estimate(st)
	var why := m.station_raid.declare(st)
	return CmdResult.fail("refused", why) if why != "" else CmdResult.success(told)


static func _v_fine(seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	var why := ShipCommands.refusal(m)
	if why != "":
		return CmdResult.fail("refused", why)
	if not CoreCommands.is_captain(m, seat):
		return CmdResult.fail("not_allowed", "Only the owner does that.")
	var entry := Trade.entry_of(m.state, seat.docked_at)
	if entry.is_empty() or not takes_fines(entry):
		return CmdResult.fail("refused", "Fines are paid at a Salvager station, docked.")
	var fid := args["faction"] as String
	if not m.state.is_wanted(fid):
		return CmdResult.fail("refused", "They do not hunt you.")
	var due := m.state.price(m.state.fine_of(fid))
	if due > m.state.credits:
		return CmdResult.fail("refused", "Not enough credits (%d Cr)" % due)
	return null


static func _x_fine(_seat: PlayerSession, args: Dictionary, m: Main) -> CmdResult:
	var why := m.state.pay_fine(args["faction"] as String)
	return CmdResult.fail("refused", why) if why != "" else CmdResult.success({"credits": m.state.credits})


## Whether fines are taken at `entry`: any Salvager station one can dock at.
static func takes_fines(entry: Dictionary) -> bool:
	var k := entry.get("kind", -1) as int
	return (entry.get("faction", "") as String) == "salvagers" and k != NpcStation.Kind.NEST and k != NpcStation.Kind.WRECK


# --- what a raid would be ------------------------------------------------------------------------

## The station of this system with `id`, without an id the targeted one; null when there is none.
func named(id: String) -> NpcStation:
	if id != "":
		return main.npc_station_by_id(id)
	return targeted()


func targeted() -> NpcStation:
	if main.nav == null or not main.nav.valid(main.state.current_system):
		return null
	var node := main.nav.node() as NpcStation
	return node if node != null else main.npc_station_by_id(main.nav.key.trim_prefix("station:"))


## True for a station that can be raided at all: one of a faction, standing in the world.
static func _raidable(st: NpcStation) -> bool:
	if st == null or not is_instance_valid(st) or st.faction_id == "" or st.faction_id == "pirates" or st.has_meta(Spawner.TAG):
		return false
	return st.kind != NpcStation.Kind.NEST and st.kind != NpcStation.Kind.WRECK


## Why `st` cannot be raided now, "" when it can.
func refusal(st: NpcStation) -> String:
	var why := ShipCommands.refusal(main)
	if why != "":
		return why
	if not _raidable(st):
		return "No faction station to raid."
	if running():
		return "A raid is running."
	var p := main.player
	if not is_instance_valid(p) or not p.alive or main.escape.active() or main.jump.state != JumpController.State.IDLE:
		return "Not now."
	var d := p.global_position.distance_to(st.global_position)
	if d > RANGE_M:
		return "Out of range: %d m, at most %d m." % [roundi(d), roundi(RANGE_M)]
	if main.docked_at != "":
		return "Undock first."
	why = _barred(st)
	if why != "":
		return why
	if goods_of(main.state, st.entry).is_empty() and parts_of(main.state, st.entry).is_empty():
		return "Nothing to take here."
	return ""


## Why the hold of `st` stays shut, raid or not.
func _barred(st: NpcStation) -> String:
	var state := main.state
	if state.current_system == state.galaxy.home_id:
		return "Not in your home system."
	if main.live != null and main.live.is_active():
		return "Not during a battle for this system."
	for mission: Dictionary in state.missions:
		if (mission.get("station", "") as String) == st.station_id:
			return "Not against a station you have a mission for."
	var key := str(state.current_system)
	if state.raided.has(key):
		var left := COOLDOWN_S - (state.world_time - (state.raided[key] as float))
		if left > 0.0:
			return "Raided not long ago: try again in %s." % clock(left)
	return ""


## What the hold holds now: per good what is above a quarter of its target and at most half of the stock, the dearest
## first, `GOODS_MAX` units in all.
static func goods_of(state: GameState, entry: Dictionary) -> Dictionary:
	var out := {}
	var site := Market.site_of(state, entry)
	if site == null:
		return out
	var sid := Trade.system_of(entry.get("id", "") as String)
	var stock := ((Market.econ_of(state).site_state.get(sid, {}) as Dictionary).get("stock", {})) as Dictionary
	var items: Array[String] = []
	for item: String in site.targets:
		if Economy.ITEMS.has(item) and not Tuning.g().econ_legacy_price_items.has(item):
			items.append(item)
	items.sort_custom(func(a: String, b: String) -> bool:
		var pa := Economy.BASE_PRICE[a] as float
		var pb := Economy.BASE_PRICE[b] as float
		return pa > pb or (pa == pb and a < b))
	var room := GOODS_MAX
	for item in items:
		var have := stock.get(item, 0.0) as float
		var units := floorf(minf(minf(have - KEEP_SHARE * (site.targets[item] as float), TAKE_SHARE * have), room))
		if units >= 1.0:
			out[item] = units
			room -= units
	return out


## One or two parts off the shop's shelf, the same for the same station and hour.
static func parts_of(state: GameState, entry: Dictionary) -> Array[String]:
	var ids: Array[String] = []
	for row: Dictionary in ItemShop.shelf(state, entry):
		if (row["left"] as int) > 0:
			ids.append(row["id"] as String)
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(Galaxy.mix(state.galaxy.seed, hash(entry.get("id", "") as String)),
		int(state.world_time / 3600.0)), SALT))
	var out: Array[String] = []
	var want := rng.randi_range(1, 2)
	while out.size() < want and not ids.is_empty():
		out.append(ids.pop_at(rng.randi() % ids.size()) as String)
	return out


## What the panel says before: {"cr", "guns", "patrol_s", "hunt_s", "guards", "rep": the standing it costs}.
func estimate(st: NpcStation) -> Dictionary:
	var goods: Dictionary = goods_of(main.state, st.entry)
	for id in parts_of(main.state, st.entry):
		goods[id] = (goods.get(id, 0.0) as float) + 1.0
	var had := main.state.rep(st.faction_id)
	return {"cr": roundi(Plunder.worth(goods)), "guns": st.turrets_online(), "patrol_s": PATROL_S,
		"rep": had - maxi(had + RAID_REP, mini(had, GameState.RAID_REP_FLOOR)),
		"hunt_s": main.state.next_hunt_s(st.faction_id), "guards": main.state.sim.owner(main.state.current_system) == ""}


## Two lines: what is there and who comes, then what it costs.
func estimate_text(st: NpcStation) -> String:
	var e := estimate(st)
	return "Raid: about %s of goods, guns %d, %s in %s\nCosts %d standing, %s will hunt you for %d h, no other raid here for %d h" % [
		Hud.format_credits(maxi(roundi((e["cr"] as int) / 500.0) * 500, 500)), e["guns"], "guard ships" if e["guards"] else "patrol",
		clock(e["patrol_s"] as float), e["rep"], Trade.faction_name(st.faction_id), roundi((e["hunt_s"] as float) / 3600.0),
		roundi(COOLDOWN_S / 3600.0)]


## "1:20", "1:58:00".
static func clock(seconds: float) -> String:
	var s := maxi(ceili(seconds), 0)
	if s >= 3600:
		return "%d:%02d:%02d" % [s / 3600, (s / 60) % 60, s % 60]
	return "%d:%02d" % [s / 60, s % 60]


static func size_class(entry: Dictionary) -> int:
	if entry.get("landmark", false) as bool:
		return 2
	return 1 if (entry.get("size", 0) as int) >= 1 else 0


# --- the raid ------------------------------------------------------------------------------------

func running() -> bool:
	return phase == Phase.DECLARED or phase == Phase.OPEN


## True while he is raiding `st`: his turrets and those of his wing may take it (`TurretSystem`).
func raiding(st: NpcStation) -> bool:
	return running() and st != null and st.raid_declared


## Declares the raid on `st`; "" or the reason it did not.
func declare(st: NpcStation) -> String:
	var why := refusal(st)
	if why == "":
		_declare(st, "")
	return why


func _declare(st: NpcStation, hold_shut: String) -> void:
	var state := main.state
	station = st
	station_id = st.station_id
	faction_id = st.faction_id
	system_id = state.current_system
	elapsed = 0.0
	_waves = 0
	_away = 0.0
	_guns = st.turrets_online()
	_hold_shut = hold_shut
	_crates.clear()
	_stations = 0
	for other in (main.system as SystemSpace).npc_stations():
		if _raidable(other) and other.faction_id == faction_id:
			_stations += 1
	_stations = maxi(_stations, 1)
	# Before he is wanted: a hostile station shows no shelf.
	_parts.clear()
	if hold_shut == "":
		_parts.assign(parts_of(state, st.entry))
	st.arm_against_raid()
	st.raid_charged = true
	st.raid_divisor = DIVISOR[size_class(st.entry)]
	if not _hurt.has(st):
		_hurt.append(st)
	if hold_shut == "":
		state.raided[str(system_id)] = state.world_time
	_answer(faction_id)
	phase = Phase.DECLARED
	_prepare()


## What a raid costs with `fid`, and the news of it.
func _answer(fid: String) -> void:
	main.state.raid_rep(fid, RAID_REP)
	var span := main.state.hunt(fid)
	_say("Raid declared: the %s hunt you for %d h." % [Trade.faction_name(fid), roundi(span / 3600.0)])
	main.sfx.alarm()


## A hit on `st` that took `lost` of its condition (0 on the shield), from `NpcStation`.
static func note_hit(st: NpcStation, source: Node, lost: float) -> void:
	if not _raidable(st) or not st.is_inside_tree():
		return
	var m := st.get_tree().current_scene as Main
	if m != null and m.station_raid != null and m.system != null and m.system.is_ancestor_of(st):
		m.station_raid._hit(st, source, lost)


func _hit(st: NpcStation, source: Node, lost: float) -> void:
	if ShipCommands.refusal(main) != "" or Wingmen.credited(main, source, main.player) != main.player:
		return
	# In a battle for the system the battle counts what he does.
	if main.live != null and main.live.is_active():
		return
	st.raid_loss += maxf(lost, 0.0)
	if lost > 0.0 and not _hurt.has(st):
		_hurt.append(st)
	if st.raid_declared:
		return
	if _only_warned(st):
		return
	if not st.raid_charged:
		st.raid_charged = true
		if main.state.standing(st.faction_id) != GameState.Standing.HOSTILE:
			main.state.raid_rep(st.faction_id, HIT_REP)
			_say("You fired on a %s station: %d standing." % [Trade.faction_name(st.faction_id), HIT_REP])
	if st.raid_loss < DECLARED_AT - 0.000001:
		return
	if running():
		# A second station while one raid runs: the faction takes note, its hold stays shut.
		st.arm_against_raid()
		_answer(st.faction_id)
	else:
		_declare(st, _barred(st))


## True while his hits on a peaceful station are still taken for a mistake; the first of them says so.
func _only_warned(st: NpcStation) -> bool:
	if warn_s <= 0.0 or st.raid_charged or main.state.standing(st.faction_id) == GameState.Standing.HOSTILE:
		return false
	var now := main.state.world_time
	if st.raid_warned_at < 0.0 or now - st.raid_hit_at > WARN_AGAIN_S:
		st.raid_warned_at = now
		_say("Cease fire! This is a peaceful %s station. Keep firing and it is a raid." % Trade.faction_name(st.faction_id))
	st.raid_hit_at = now
	return now - st.raid_warned_at < warn_s


func _physics_process(delta: float) -> void:
	if main == null or main.state == null or main.system == null:
		return
	if main.has_meta(StationMatch.LATCH):
		if phase != Phase.IDLE:
			stop()
		return
	if _resume_in > 0:
		_resume()
	_key(delta)
	_repair()
	if running():
		_tick(delta)
	elif phase == Phase.LEFT and _waves < 2:
		_after(delta)
	if not _ships.is_empty():
		_stand_down()


func _tick(delta: float) -> void:
	if _gone():
		_finish()
		return
	_away = _away + delta if _distance() > LEAVE_M else 0.0
	if _away >= LEAVE_S:
		_finish()
		return
	_loss = station.raid_loss
	_clock(delta)
	if phase == Phase.DECLARED and _hold_shut == "" and station.hp_pool <= OPEN_AT + 0.000001:
		_open()


## The seconds since the declaration, and the patrols that are due by them.
func _clock(delta: float) -> void:
	elapsed += delta
	if _waves == 0 and elapsed >= PATROL_S:
		_send(0)
	elif _waves == 1 and elapsed >= PATROL2_S:
		_send(1)


## The raid is over but he is still in the system: the patrols are on their way all the same.
func _after(delta: float) -> void:
	if not _here() or not main.state.is_wanted(faction_id):
		_waves = 2   # called off
	elif main.player.alive and not main.escape.active() and not (main.live != null and main.live.is_active()):
		_clock(delta)


## Whether the station of the raid still stands in the system he is in.
func _here() -> bool:
	return is_instance_valid(station) and station.is_inside_tree() and main.state.current_system == system_id \
			and is_instance_valid(main.player)


func _distance() -> float:
	return main.player.global_position.distance_to(station.global_position)


## Whether there is no raid to go on with: the station or he is gone, a battle took over, or nobody hunts him.
func _gone() -> bool:
	return not _here() or not main.player.alive or main.escape.active() or (main.live != null and main.live.is_active()) \
			or not main.state.is_wanted(faction_id)


## The hold opens: the goods leave the region's stock and drift in crates around the station.
func _open() -> void:
	phase = Phase.OPEN
	var state := main.state
	var goods: Dictionary = goods_of(state, station.entry)
	for item: String in goods:
		Market.econ_of(state).trade(system_id, item, -(goods[item] as float), "local")
	for id in _parts:
		ItemShop._take_from_shelf(state, station_id, id)
		goods[id] = (goods.get(id, 0.0) as float) + 1.0
	var crates := Plunder.split(goods)
	var cells := Vector3(station.grid.sx, station.grid.sy, station.grid.sz) * station.voxel_size
	var centre := station.to_global(station.origin_offset + cells * 0.5)
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(state.galaxy.seed, hash(station_id)), SALT))
	var turn := rng.randf() * TAU
	for i in crates.size():
		var a := turn + TAU * i / crates.size()
		var dir := Vector3(cos(a), rng.randf_range(-0.2, 0.2), sin(a)).normalized()
		var c := LootContainer.drop_many(main.system, centre + dir * (maxf(cells.x, cells.z) * 0.5 + rng.randf_range(10.0, 30.0)),
			crates[i], Plunder.HOARD_LIFE_S)
		c.drift = dir * 2.0
		_crates.append(c)
	state.add_raid_loot(faction_id, Plunder.worth(goods))
	_say("The hold is open: %d crates, about %s." % [crates.size(), Hud.format_credits(maxi(roundi(Plunder.worth(goods) / 100.0) * 100, 100))])


## The raid is over: the simulation gets the damage done, shared over the faction's stations here.
func _finish() -> void:
	phase = Phase.LEFT
	if is_instance_valid(station):
		_loss = station.raid_loss
		station.raid_loss = 0.0
		station.raid_divisor = 1.0
	if _loss > 0.0 and main.state.sim != null:
		main.state.sim.add_station_hp(system_id, -_loss / float(_stations))
	_loss = 0.0


## Ends a running raid as if he had left.
func stop() -> void:
	if running():
		_finish()
	for s in _ships:
		if is_instance_valid(s):
			s.queue_free()
	_ships.clear()
	_drop_prepared()
	phase = Phase.IDLE
	station = null


# --- a save in the middle of it --------------------------------------------------------------------

## Writes the raid and the condition of the stations here into `GameState.raid_now`; {} when there is nothing to keep.
func store() -> void:
	# A raid that was loaded and not yet taken up stays as it is.
	if _resume_in > 0 and not main.state.raid_now.is_empty():
		return
	main.state.raid_now = {}
	var space := main.system as SystemSpace
	if space == null or not space.is_inside_tree() or ShipCommands.refusal(main) != "":
		return
	var rows := {}
	for st in space.npc_stations():
		if _raidable(st) and (st.raid_charged or st.hp_pool < 1.0 and _hurt.has(st)):
			rows[st.station_id] = {"hp": st.hp_pool, "loss": st.raid_loss, "charged": st.raid_charged, "declared": st.raid_declared}
	var raid := {}
	if phase != Phase.IDLE and _here() and (running() or _waves < 2 or not ships().is_empty()):
		var left: Array = []
		for s in ships():
			var at := s.get_meta(ROW, Vector2i(-1, -1)) as Vector2i
			left.append([at.x, at.y])
		raid = {"station": station_id, "phase": phase, "elapsed": elapsed, "waves": _waves, "guns": _guns, "shut": _hold_shut,
			"stations": _stations, "parts": Array(_parts), "ships": left}
	if not rows.is_empty() or not raid.is_empty():
		main.state.raid_now = {"system": main.state.current_system, "rows": rows, "raid": raid}


## Takes up what `store` wrote, once the stations of the system stand. The ships of a patrol that was there come through
## the gate again.
func _resume() -> void:
	var kept := main.state.raid_now
	_resume_in -= 1
	if kept.is_empty() or int(kept.get("system", -1) as float) != main.state.current_system:
		_resume_in = 0
		main.state.raid_now = {}
		return
	var rows := kept.get("rows", {}) as Dictionary
	var raid := kept.get("raid", {}) as Dictionary
	for id: String in rows:
		if main.npc_station_by_id(id) == null:
			return
	if not raid.is_empty() and main.npc_station_by_id(raid["station"] as String) == null:
		return
	_resume_in = 0
	main.state.raid_now = {}
	for id: String in rows:
		var row := rows[id] as Dictionary
		var st := main.npc_station_by_id(id)
		st.set_condition(row["hp"] as float)
		st.raid_loss = row["loss"] as float
		st.raid_charged = row["charged"] as bool
		if row["declared"] as bool:
			st.arm_against_raid()
		_hurt.append(st)
	if raid.is_empty():
		return
	station = main.npc_station_by_id(raid["station"] as String)
	station_id = station.station_id
	faction_id = station.faction_id
	system_id = main.state.current_system
	phase = int(raid["phase"] as float) as Phase
	elapsed = raid["elapsed"] as float
	_waves = int(raid["waves"] as float)
	_guns = int(raid["guns"] as float)
	_hold_shut = raid["shut"] as String
	_stations = maxi(int(raid["stations"] as float), 1)
	_parts.assign(raid["parts"] as Array)
	_loss = station.raid_loss
	_away = 0.0
	if running():
		station.raid_divisor = DIVISOR[size_class(station.entry)]
	for n: Node in main.system.find_children("*", "LootContainer", true, false):
		if phase == Phase.OPEN and not n.is_queued_for_deletion() and not n.has_meta(Plunder.SMALL):
			_crates.append(n as LootContainer)
	_prepare()
	for wave in mini(_waves, 2):
		var ks: Array[int] = []
		for at: Array in raid["ships"] as Array:
			if int(at[0] as float) == wave:
				ks.append(int(at[1] as float))
		if not ks.is_empty():
			_bring(wave, ks)


func _repair() -> void:
	var now := main.state.world_time
	var step := now - _repaired_at
	if step < 1.0 and step >= 0.0:
		return
	_repaired_at = now
	for i in range(_hurt.size() - 1, -1, -1):
		var st := _hurt[i]
		if not is_instance_valid(st) or st.hp_pool >= 1.0:
			_hurt.remove_at(i)
		elif step > 0.0 and not (running() and st == station):
			st.set_condition(st.hp_pool + Tuning.g().station_repair_per_h * step / 3600.0)


func _say(text: String) -> void:
	main.events.notify.emit(text, WorldEvents.Level.INFO, "")


# --- the answer ------------------------------------------------------------------------------------

## Ships of patrol `wave` (0 or 1) of `fid` in a system of `ring`, `strength` its power against what it started with.
static func patrol_force(fid: String, ring: int, strength: float, wave: int) -> Array[String]:
	var def := Factions.get_def(fid)
	var has := def.ship_classes if def != null else PackedStringArray()
	var light := "fighter" if has.has("fighter") else "corvette"
	var mid := "corvette" if has.has("corvette") else light
	var heavy := "frigate" if has.has("frigate") else mid
	var out: Array[String] = []
	if ring <= 2:
		out.assign([light, light] if wave == 0 else [light, light, mid])
	elif ring <= 4:
		out.assign([mid, mid] if wave == 0 else [heavy, mid, mid])
	else:
		out.assign([heavy, mid, mid] if wave == 0 else [heavy, heavy, mid, mid])
		if wave == 1 and has.has("cruiser"):
			out[0] = "cruiser"
	if strength < 0.6:
		out.remove_at(out.size() - 1)
	elif strength > 1.4:
		out.append(light)
	return out


## Starts the blueprints of both patrols off the main thread, so their arrival does not stall a frame.
func _prepare() -> void:
	_drop_prepared()
	var state := main.state
	var st := state.sim.faction_state(faction_id)
	var strength := st.power() / st.start_power if st != null and st.start_power > 0.0 else 1.0
	var ring := state.galaxy.get_system(system_id).ring
	var fid := faction_id
	var kit := Fleet.kit_of(fid, Teams.of_faction(fid))
	var layers := FactionKits.get_kit(kit).role_layer()
	for wave in 2:
		var rows: Array = []
		for cls in patrol_force(fid, ring, strength, wave):
			var seed_value := Galaxy.mix(Galaxy.mix(Galaxy.mix(state.galaxy.seed, hash(station_id)), wave * 16 + rows.size()), SALT)
			var box := {}
			var task := WorkerThreadPool.add_task(func() -> void:
				var bp := Fleet.blueprint(cls, fid, seed_value)
				ShipPrep.hull(bp, kit, layers)
				box["bp"] = bp)
			rows.append({"class": cls, "seed": seed_value, "task": task, "box": box})
		_prepared.append(rows)


func _drop_prepared() -> void:
	for rows: Array in _prepared:
		for row: Dictionary in rows:
			if row.has("task"):
				WorkerThreadPool.wait_for_task_completion(row["task"] as int)
				row.erase("task")
	_prepared.clear()


## Patrol `wave` arrives.
func _send(wave: int) -> void:
	_waves = wave + 1
	if wave >= _prepared.size():
		return
	var all: Array[int] = []
	all.assign(range((_prepared[wave] as Array).size()))
	if _bring(wave, all):
		_say("A %s patrol is here: %d ships." % [Trade.faction_name(faction_id), all.size()])
	else:
		_say("Guard ships launch: %d." % all.size())
	main.sfx.alarm()


## Ships `ks` of patrol `wave` come through the gate nearest the station, without an owner as guard ships out of the
## station (then false).
func _bring(wave: int, ks: Array[int]) -> bool:
	var space := main.system as SystemSpace
	if space == null or wave >= _prepared.size():
		return false
	var gate: Gate = null
	if main.state.sim.owner(system_id) != "":
		for g in space.gates():
			if gate == null or g.global_position.distance_squared_to(station.global_position) < gate.global_position.distance_squared_to(station.global_position):
				gate = g
	var rows := _prepared[wave] as Array
	var team := Teams.of_faction(faction_id) if Teams.installed() else 0
	for k in ks:
		if k < 0 or k >= rows.size():
			continue
		var row := rows[k] as Dictionary
		if row.has("task"):
			WorkerThreadPool.wait_for_task_completion(row["task"] as int)
			row.erase("task")
		var bp := (row["box"] as Dictionary).get("bp", {}) as Dictionary
		if bp.is_empty():
			continue
		var side := (k - (rows.size() - 1) * 0.5)
		var xf: Transform3D
		if gate != null:
			xf = gate.exit_transform()
			xf.origin += xf.basis.x * side * GATE_SPACING + xf.basis.z * wave * GATE_SPACING
		else:
			var out_of := Vector3(cos(TAU * k / rows.size()), 0.2, sin(TAU * k / rows.size())).normalized()
			var cells := Vector3(station.grid.sx, station.grid.sy, station.grid.sz) * station.voxel_size
			xf = Transform3D(Basis.looking_at(out_of), station.to_global(station.origin_offset + cells * 0.5) + out_of * (maxf(cells.x, cells.z) * 0.5 + 80.0))
		var s := Fleet.spawn(space, bp, team, faction_id, xf)
		Fleet.make_room(s, space.ships())
		s.linear_velocity = -xf.basis.z * Tuning.g().gate_exit_speed
		s.set_meta(ROW, Vector2i(wave, k))
		s.died.connect(main._on_ship_died.bind(s))
		var pilot := Raider.new()
		pilot.name = "NpcPilot"
		s.add_child(pilot)
		pilot.arrival_gate = gate
		pilot.setup(s, NpcPilot.Mode.PATROL, space, row["seed"] as int)
		pilot.join_battle(NpcPilot.Mode.ASSAULT, station)
		pilot.departed.connect(func(_p: NpcPilot) -> void: s.queue_free())
		_ships.append(s)
	return gate != null


## The patrols that are still there.
func ships() -> Array[Ship]:
	var out: Array[Ship] = []
	for i in range(_ships.size() - 1, -1, -1):
		var s := _ships[i]
		if not is_instance_valid(s) or s.is_queued_for_deletion() or not s.alive:
			_ships.remove_at(i)
		else:
			out.push_front(s)
	return out


## Patrols turn away once their faction no longer hunts him, or he is gone.
func _stand_down() -> void:
	var gone := not main.player.alive or main.escape.active()
	for s in ships():
		var pilot := s.get_node_or_null("NpcPilot") as NpcPilot
		if pilot != null and pilot.mode != NpcPilot.Mode.FLEE and (gone or not main.state.is_wanted(s.faction_id)):
			pilot.leave_battle()
			pilot.flee_from(main.player)


func _exit_tree() -> void:
	_drop_prepared()


# --- the key and the HUD ----------------------------------------------------------------------------

## Whether the key flies the ship now and not a menu, the yard or a script.
func _key_free() -> bool:
	if Main.observer or main.autoplay_dir != "" or main.build.active or UiModal.is_open() or StartScreen.title_open or UiModal.typing(self):
		return false
	return is_instance_valid(main.player) and main.player.alive and main.jump.state == JumpController.State.IDLE


func _key(delta: float) -> void:
	var down := Input.is_action_pressed(ACTION) and _key_free()
	var st := targeted() if down else null
	if st != null and _raidable(st) and not running():
		_shown = st
		_show_s = LINGER_S
		if not _pressed:
			_hold_s += delta
			if _hold_s >= HOLD_S:
				_pressed = true
				_hold_s = 0.0
				_commit(st)
		return
	_hold_s = 0.0
	_show_s = maxf(_show_s - delta, 0.0)
	if not down:
		_pressed = false


func _commit(st: NpcStation) -> void:
	var cmds := Commands.of(main)
	if cmds == null:
		return
	var r := cmds.submit("local", "raid_station", {"station": st.station_id}, "ui")
	if r.ok:
		_show_s = 0.0
	else:
		_say(r.reason)


## The panel before a raid: {"text", "ok", "progress" 0..1 of the hold}, {} when there is nothing to show.
func panel() -> Dictionary:
	if _show_s <= 0.0 or running() or not _raidable(_shown):
		return {}
	var why := refusal(_shown)
	return {"text": estimate_text(_shown) if why == "" else "No raid: %s" % why, "ok": why == "", "progress": _hold_s / HOLD_S}


## "Hold [P]: raid" while a station that could be raided is the target and near, else "".
func hint() -> String:
	if running() or _show_s > 0.0 or not _key_free():
		return ""
	var st := targeted()
	if st == null or not _raidable(st) or refusal(st) != "":
		return ""
	return InputSetup.expand("Hold {%s}: raid" % ACTION)


## The HUD line of a running raid, or of the hunt after it; "" without either.
func line() -> String:
	if main == null or main.state == null:
		return ""
	if not running():
		if phase != Phase.LEFT or not main.state.is_wanted(faction_id):
			return ""
		var hunt := "%s hunt you for %s" % [Trade.faction_name(faction_id), clock(main.state.hunted_s(faction_id))]
		return hunt if _waves >= 2 else "%s, %s" % [hunt, _next_patrol()]
	var parts: Array[String] = []
	if _away > 0.0:
		return "Raid: too far away, over in %s" % clock(LEAVE_S - _away)
	if phase == Phase.OPEN:
		var left := 0
		for c: Variant in _crates:
			if is_instance_valid(c) and not (c as LootContainer).is_queued_for_deletion():
				left += 1
		parts.append("Raid: hold open, %d %s out" % [left, "crate" if left == 1 else "crates"])
	else:
		parts.append("Raid: guns %d of %d" % [station.turrets_online(), _guns])
		parts.append("the hold stays shut" if _hold_shut != "" else "hold opens at %d %%" % roundi(OPEN_AT * 100.0))
	if _waves < 2:
		parts.append(_next_patrol())
	return ", ".join(parts)


## "second patrol in 1:20".
func _next_patrol() -> String:
	var who := "guard ships" if main.state.sim.owner(system_id) == "" else ("patrol" if _waves == 0 else "second patrol")
	return "%s in %s" % [who, clock((PATROL_S if _waves == 0 else PATROL2_S) - elapsed)]
