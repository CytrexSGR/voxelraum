class_name MissionBoard
extends Node
## Mission offers, progress and completion (docs/plan-world-1.md, P4). Offers are drawn per station and
## epoch from `mix(station seed, epoch)` and never stored; an accepted offer becomes a record in
## `state.missions`. Progress comes from `WorldEvents`. Seven kinds: clear, haul, deliver, ship_order,
## scan, showcase, repair_gate.

const REACH_HOPS := 3
const OFFERS := 3
const REPAIR_RANGE := 300.0
## ship_order: this times the material value of the design handed in, at most this much.
const ORDER_PAY_FACTOR := 1.25
const ORDER_PAY_MAX := 30000
## Key in `state.market` for offers taken this epoch (uid -> {"epoch", "owner"}; an older save holds the bare epoch int),
## so a taken offer does not come back.
const TAKEN_KEY := "_taken"
## Key in `state.market` for the highest beauty score a showcase has paid ({"paid": int}); a score pays once.
const SHOWCASE_KEY := "_showcase"
const SHOWCASE_SCORES: Array[int] = [20, 30, 40, 50]
## Situational offers per station (docs/plan-faction-sim.md, "Missions from the situation").
const SIM_OFFERS := 2
## Escort: the convoy counts as arrived this close to its station; the player must stay this close for this share.
const CONVOY_ARRIVE_M := 250.0
const CONVOY_NEAR_M := 800.0
const CONVOY_NEAR_SHARE := 0.6
## Resupply: offered below the first condition, lapses above the second.
const RESUPPLY_BELOW_HP := 0.7
const RESUPPLY_DONE_HP := 0.95
## Supply: units asked for (clamped), how long the offer stands (world seconds) and the stock share that ends it.
const SUPPLY_MIN := 10
const SUPPLY_MAX := 120
const SUPPLY_WINDOW_S := 14400.0
const SUPPLY_DONE_FRAC := 0.9

var state: GameState
var events: WorldEvents
## Tests: act on this ship / home station / gate list instead of Main's.
var ship_override: Ship = null
var home_override: Station = null
var gates_override: Array[Gate] = []
## Tests: the live battle that spawns convoys, and the point the convoy drives to.
var live_override: LiveBattle = null
var convoy_goal_override: Node3D = null

var _main: Main = null
var _docked := ""
var _wrecks := PackedStringArray()   # every wreck id of `_wrecks_of`
var _wrecks_of: Galaxy = null
var _t := 0.0
var _warned: Dictionary = {}
## Escort mission id -> Array[Ship] (runtime only; a loaded escort starts again).
var _convoys: Dictionary = {}


func _ready() -> void:
	_main = get_parent() as Main
	if _main != null and _main.state != null and _main.events != null:
		bind(_main.state, _main.events)


## Connects to the state and the event bus (Main does this through `_ready`, tests call it directly).
func bind(s: GameState, e: WorldEvents) -> void:
	if events != null and is_instance_valid(events):
		if events.pirate_killed.is_connected(_on_pirate_killed):
			events.pirate_killed.disconnect(_on_pirate_killed)
			events.docked.disconnect(_on_docked)
			events.undocked.disconnect(_on_undocked)
			events.wreck_scanned.disconnect(_on_wreck_scanned)
		if events.ship_destroyed.is_connected(_on_ship_destroyed):
			events.ship_destroyed.disconnect(_on_ship_destroyed)
			events.battle_ended.disconnect(_on_battle_ended)
			events.system_left.disconnect(_on_system_left)
	state = s
	events = e
	if events != null:
		events.pirate_killed.connect(_on_pirate_killed)
		events.docked.connect(_on_docked)
		events.undocked.connect(_on_undocked)
		events.wreck_scanned.connect(_on_wreck_scanned)
		events.ship_destroyed.connect(_on_ship_destroyed)
		events.battle_ended.connect(_on_battle_ended)
		events.system_left.connect(_on_system_left)
		Trade.events = events


func epoch() -> int:
	return floori(state.world_time / maxf(Tuning.g().mission_refresh_s, 1.0))


func _ship() -> Ship:
	if ship_override != null and is_instance_valid(ship_override):
		return ship_override
	if _main != null and is_instance_valid(_main.player):
		return _main.player
	return null


func _home() -> Station:
	if home_override != null and is_instance_valid(home_override):
		return home_override
	if _main != null and is_instance_valid(_main.station):
		return _main.station
	return null


func _gates() -> Array[Gate]:
	if not gates_override.is_empty():
		return gates_override
	if _main != null and _main.system != null:
		return _main.system.gates()
	return [] as Array[Gate]


func _notify(text: String, level: int = WorldEvents.Level.INFO) -> void:
	if events != null:
		events.notify.emit(text, level, "mission_log")


func _changed() -> void:
	if events != null:
		events.missions_changed.emit()


# --- offers --------------------------------------------------------------------------------------

## Systems within `max_hops` gates over open lanes: system id -> hops (the start is 0).
func reach(from: int, max_hops: int) -> Dictionary:
	var dist := {from: 0}
	var q: Array[int] = [from]
	while not q.is_empty():
		var u: int = q.pop_front()
		if (dist[u] as int) >= max_hops:
			continue
		for l in state.galaxy.links_of(u):
			if not state.galaxy.lane_open(l, state):
				continue
			var v := state.galaxy.other_end(l, u)
			if not dist.has(v):
				dist[v] = (dist[u] as int) + 1
				q.append(v)
	return dist


static func gate_cost(ring: int) -> Dictionary:
	var out := {}
	for item: String in Economy.GATE_REPAIR_COST:
		out[item] = float(roundi((Economy.GATE_REPAIR_COST[item] as float) * (1.0 + float(ring) / 3.0)))
	return out


## The (up to three) offers of NPC station `station_id` for the current epoch, deterministic per station and
## epoch, only kinds of the giving faction. Only outposts give missions.
func offers(station_id: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if state == null:
		return out
	var entry := Trade.entry_of(state, station_id)
	if entry.is_empty():
		return out
	# Situational offers of any station of an involved faction come first (at most `SIM_OFFERS`).
	out.append_array(sim_offers(entry))
	if (entry["kind"] as int) != NpcStation.Kind.OUTPOST:
		return out
	var fid := entry["faction"] as String
	var def := Factions.get_def(fid)
	if def == null or def.hostile or def.mission_kinds.is_empty() or state.standing(fid) == GameState.Standing.HOSTILE:
		return out
	var info := state.galaxy.get_system(Trade.system_of(station_id))
	var ep := epoch()
	var taken := _taken()
	for slot in OFFERS:
		var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(entry["seed"] as int, ep), 7300 + slot))
		var kinds := def.mission_kinds
		var first := rng.randi() % kinds.size()
		for k in kinds.size():
			var kind := kinds[(first + k) % kinds.size()]
			var o := _generate(kind, entry, info, def, rng)
			if o.is_empty():
				continue
			o["uid"] = "%s:%d:%d" % [station_id, ep, slot]
			if not taken.has(o["uid"]):
				out.append(o)
			break
	return out


## The standing line of the board: the nearest warlord (`Warlords.wanted`), {} when there is none. Nothing to accept and
## no deadline, so it is not an offer: the bounty is paid on the kill anyway.
func wanted(station_id: String) -> Dictionary:
	if state == null or not state.shared.is_empty() or (_main != null and ShipCommands.refusal(_main) != ""):
		return {}
	var system := Trade.system_of(station_id)
	return Warlords.wanted(state, system) if system >= 0 else {}


func _taken() -> Dictionary:
	return state.market.get(TAKEN_KEY, {}) as Dictionary


func _mark_taken(uid: String, owner_id := "") -> void:
	var t := _taken().duplicate()
	var ep := epoch()
	for k: String in t.keys():
		if _taken_epoch(t[k]) < ep - 2:
			t.erase(k)
	t[uid] = {"epoch": ep, "owner": owner_id}
	state.market[TAKEN_KEY] = t


## Epoch of a `_taken` value, in either format.
static func _taken_epoch(v: Variant) -> int:
	return (v as Dictionary).get("epoch", 0) as int if v is Dictionary else v as int


## Who took `uid`: the owner id ("" for an older save or an unnamed taker).
func taken_by(uid: String) -> String:
	var v: Variant = _taken().get(uid)
	return (v as Dictionary).get("owner", "") as String if v is Dictionary else ""


func _base(kind: String, entry: Dictionary, info: SystemInfo, def: FactionDef) -> Dictionary:
	return {"id": 0, "kind": kind, "giver": entry["id"], "faction": def.id, "title": "", "system": info.id,
		"station": entry["id"], "link": -1, "item": "", "units": 0.0, "kills": 0, "spec": {}, "score": 0,
		"progress": 0.0, "reward_cr": 0, "reward_rep": 0, "event": -1, "until": 0.0}


func _generate(kind: String, entry: Dictionary, info: SystemInfo, def: FactionDef, rng: RandomNumberGenerator) -> Dictionary:
	match kind:
		"clear":
			return _gen_clear(entry, info, def, rng)
		"haul":
			return _gen_haul(entry, info, def, rng)
		"deliver":
			return _gen_deliver(entry, info, def, rng)
		"ship_order":
			return _gen_ship_order(entry, info, def, rng)
		"scan":
			return _gen_scan(entry, info, def, rng)
		"showcase":
			return _gen_showcase(entry, info, def, rng)
		"repair_gate":
			return _gen_repair(entry, info, def, rng)
	return {}


func _gen_clear(entry: Dictionary, info: SystemInfo, def: FactionDef, rng: RandomNumberGenerator) -> Dictionary:
	var near := reach(info.id, REACH_HOPS)
	var ids: Array[int] = []
	for k: int in near.keys():
		var s := state.galaxy.get_system(k)
		if s.type == SystemInfo.Type.PIRATE_NEST or (s.type == SystemInfo.Type.MINING_BELT and s.ring >= 1):
			ids.append(k)
	if ids.is_empty():
		return {}
	ids.sort()
	var target := state.galaxy.get_system(ids[rng.randi() % ids.size()])
	var kills := 2 + target.ring / 2
	var o := _base("clear", entry, info, def)
	o["system"] = target.id
	o["kills"] = kills
	o["reward_cr"] = roundi(300.0 * kills * (1.0 + 0.3 * target.ring))
	o["reward_rep"] = 6
	o["title"] = "Clear pirates in %s" % target.name
	return o


func _gen_haul(entry: Dictionary, info: SystemInfo, def: FactionDef, rng: RandomNumberGenerator) -> Dictionary:
	var near := reach(info.id, REACH_HOPS)
	var posts: Array[Dictionary] = []
	var keys: Array[int] = []
	for k: int in near.keys():
		keys.append(k)
	keys.sort()
	for k in keys:
		var hops := near[k] as int
		if hops < 1:
			continue
		var s := state.galaxy.get_system(k)
		if s.type != SystemInfo.Type.TRADE_HUB and s.type != SystemInfo.Type.FACTION_CORE and s.type != SystemInfo.Type.MINING_BELT:
			continue
		for e in SystemContent.describe(s, state.galaxy).stations:
			if (e["kind"] as int) == NpcStation.Kind.TRADE_POST:
				posts.append({"entry": e, "hops": hops, "sys": k})
	if posts.is_empty():
		return {}
	var pick := posts[rng.randi() % posts.size()]
	var units := 10 + rng.randi() % 21
	var hops2 := pick["hops"] as int
	var tsys := state.galaxy.get_system(pick["sys"] as int)
	var o := _base("haul", entry, info, def)
	o["system"] = tsys.id
	o["station"] = (pick["entry"] as Dictionary)["id"]
	o["item"] = Economy.FREIGHT
	o["units"] = float(units)
	o["reward_cr"] = 15 * units * hops2
	o["reward_rep"] = 4
	o["title"] = "Haul %d Freight to %s" % [units, Trade.station_title(state, pick["entry"] as Dictionary)]
	return o


## What the receiving station can sell of `item`, counting what the player took off that shelf; 0 when it does not
## trade it. A goods job is only offered for more than this, so it cannot be filled from that shelf at once.
func _shelf(entry: Dictionary, item: String) -> float:
	if not Market.trades(entry, state).has(item):
		return 0.0
	return Market.stock(state, entry, item) + Market.bought(state, entry, item)


## Economy on: the reward follows the base price, never the going price (which the player can push up himself).
static func _goods_reward(factor: float, info: SystemInfo, item: String, units: int) -> int:
	return roundi(factor * (Economy.BASE_PRICE.get(item, 1.0) as float) * Market.ring_factor(info, item) * units)


func _gen_deliver(entry: Dictionary, info: SystemInfo, def: FactionDef, rng: RandomNumberGenerator) -> Dictionary:
	if def.deliver_items.is_empty():
		return {}
	var first := rng.randi() % def.deliver_items.size()
	var units := 20 + rng.randi() % 41
	var item := ""
	for k in def.deliver_items.size():
		var it := def.deliver_items[(first + k) % def.deliver_items.size()]
		if _shelf(entry, it) < units:
			item = it
			break
	if item == "":
		return {}
	var o := _base("deliver", entry, info, def)
	o["item"] = item
	o["units"] = float(units)
	o["reward_cr"] = roundi(1.6 * (Economy.BASE_PRICE.get(item, 1.0) as float) * units)
	if Tuning.g().econ_enabled:
		o["reward_cr"] = _goods_reward(1.5, info, item, units)
	o["reward_rep"] = 5
	o["title"] = "Deliver %d %s" % [units, Economy.item_name(item)]
	return o


## Material guess for the offer text; the real reward uses the delivered blueprint's own cost.
static func spec_cost(spec: Dictionary) -> Dictionary:
	var c := {Economy.STEEL: float(spec.get("min_cells", 0) as int)}
	var mods := spec.get("modules", {}) as Dictionary
	for k: Variant in mods:
		var fam := int(str(k))
		var units := float(mods[k] as int)
		var best := 0
		for m: int in Modules.FAMILY:
			if (Modules.FAMILY[m] as int) == fam and (Economy.cost_of(m).size() > 0):
				if best == 0 or (Modules.POWER.get(m, 1) as int) < (Modules.POWER.get(best, 1) as int):
					best = m
		if best == 0:
			continue
		var per := float(Modules.POWER.get(best, 1) as int)
		for item: String in Economy.cost_of(best):
			c[item] = (c.get(item, 0.0) as float) + (Economy.cost_of(best)[item] as float) * units / per
	return c


func _gen_ship_order(entry: Dictionary, info: SystemInfo, def: FactionDef, rng: RandomNumberGenerator) -> Dictionary:
	var opts: Array[ShipClassDef] = []
	for c in ShipClasses.all():
		if c.player_level >= 2 and c.player_level <= 3 and (c.military or c.id == "freighter") and def.ship_classes.has(c.id):
			opts.append(c)
	if opts.is_empty():
		return {}
	var cls := opts[rng.randi() % opts.size()]
	@warning_ignore("integer_division")
	var min_cells := roundi(float(cls.player_budget) * 0.3 / 100.0) * 100
	var mods := {Blocks.THRUSTER: cls.thruster_units_min}
	if cls.cargo_units > 0:
		mods[Blocks.CARGO] = cls.cargo_units
	var spec := {"class": cls.id, "min_cells": min_cells, "modules": mods}
	var o := _base("ship_order", entry, info, def)
	o["spec"] = spec
	o["reward_cr"] = order_pay(spec_cost(spec))
	o["reward_rep"] = 8
	o["title"] = order_text(spec)
	return o


## What a ship order pays for a design of bill `cost`: below what a yard asks for such a hull, so building for one is work, not
## a way to print money.
static func order_pay(cost: Dictionary) -> int:
	return mini(roundi(ORDER_PAY_FACTOR * Economy.value_cr(cost)), ORDER_PAY_MAX)


static func order_text(spec: Dictionary) -> String:
	var cls := ShipClasses.get_def(spec.get("class", "") as String)
	var t := "%s: %d-%d m, >= %d cells" % [cls.display_name if cls != null else "Ship",
		roundi(cls.length_min_m) if cls != null else 0, roundi(cls.length_max_m) if cls != null else 0,
		spec.get("min_cells", 0) as int]
	var mods := spec.get("modules", {}) as Dictionary
	for k: Variant in mods:
		var fam := int(str(k))
		var nm := "thruster" if fam == Blocks.THRUSTER else ("cargo" if fam == Blocks.CARGO else
			("laser" if fam == Blocks.LASER else ("turret" if fam == Blocks.TURRET else Blocks.NAME[fam].to_lower())))
		t += ", %d %s units" % [mods[k] as int, nm]
	return t


func _gen_scan(entry: Dictionary, info: SystemInfo, def: FactionDef, rng: RandomNumberGenerator) -> Dictionary:
	var n := 1 + rng.randi() % 3
	if _unscanned_wrecks() < n:
		return {}
	var o := _base("scan", entry, info, def)
	o["units"] = float(n)
	o["reward_cr"] = 250 * n
	o["reward_rep"] = 5
	o["title"] = "Scan %d wreck%s" % [n, "" if n == 1 else "s"]
	return o


## Wrecks of the whole galaxy that were not scanned yet (a wreck counts once).
func _unscanned_wrecks() -> int:
	if _wrecks_of != state.galaxy:
		_wrecks_of = state.galaxy
		_wrecks = PackedStringArray()
		for s in state.galaxy.systems:
			for e: Dictionary in SystemContent.describe(s, state.galaxy).stations:
				if (e["kind"] as int) == NpcStation.Kind.WRECK and not Salvage.is_hulk(e):   # a hulk is cut up, not scanned
					_wrecks.append(e["id"] as String)
	var n := 0
	for id in _wrecks:
		if not state.scanned.has(id):
			n += 1
	return n


func showcase_paid() -> int:
	return (state.market.get(SHOWCASE_KEY, {}) as Dictionary).get("paid", 0) as int


func _gen_showcase(entry: Dictionary, info: SystemInfo, def: FactionDef, rng: RandomNumberGenerator) -> Dictionary:
	var draw := rng.randi()
	var paid := showcase_paid()
	var open := SHOWCASE_SCORES.filter(func(score: int) -> bool: return score > paid)
	if open.is_empty():
		return {}
	var s := open[draw % open.size()] as int
	var o := _base("showcase", entry, info, def)
	o["score"] = s
	o["reward_cr"] = 600 + 40 * s
	o["reward_rep"] = 7
	o["title"] = "Showcase: beauty %d at your station" % s
	return o


func _gen_repair(entry: Dictionary, info: SystemInfo, def: FactionDef, rng: RandomNumberGenerator) -> Dictionary:
	var near := reach(info.id, REACH_HOPS)
	var cands: Array[Dictionary] = []
	var busy: Dictionary = {}
	for m in state.missions:
		if (m.get("kind", "") as String) == "repair_gate":
			busy[m.get("link", -1) as int] = true
	for l in state.galaxy.links:
		if (l["state"] as int) != Galaxy.Lane.DAMAGED or state.repaired_links.has(l["id"] as int) or busy.has(l["id"] as int):
			continue
		var a := l["a"] as int
		var b := l["b"] as int
		if near.has(a) or near.has(b):
			cands.append(l)
	if cands.is_empty():
		return {}
	var l := cands[rng.randi() % cands.size()]
	var sa := state.galaxy.get_system(l["a"] as int)
	var sb := state.galaxy.get_system(l["b"] as int)
	var ring := maxi(sa.ring, sb.ring)
	var cost := gate_cost(ring)
	var o := _base("repair_gate", entry, info, def)
	o["link"] = l["id"]
	o["system"] = sa.id if near.has(sa.id) else sb.id
	o["spec"] = {"cost": cost}
	o["reward_cr"] = roundi(600.0 * (1.0 + float(ring) / 3.0))
	o["reward_rep"] = 8
	o["title"] = "Repair gate %s - %s: bring %s" % [sa.name, sb.name, Economy.cost_text(cost)]
	return o


# --- situational offers (docs/plan-faction-sim.md, "Missions from the situation") -----------------

## The open situational offers of a station: kinds defend, resupply, escort, strike, in this order, at most
## `SIM_OFFERS`, only from a faction that is not hostile to the player and only while the situation holds. They
## carry the sim event id and `until` (world time, 0 = while the condition holds). Nothing here is stored.
func sim_offers(entry: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var sim := state.sim if state != null else null
	if sim == null:
		return out
	var fid := entry.get("faction", "") as String
	var def := Factions.get_def(fid)
	if fid == "" or def == null or def.hostile or def.sim_role != "territorial" \
			or state.standing(fid) == GameState.Standing.HOSTILE:
		return out
	var here := Trade.system_of(entry["id"] as String)
	if here < 0:
		return out
	var info := state.galaxy.get_system(here)
	var near := reach(here, REACH_HOPS)
	var taken := _taken()
	var active := {}
	for m in state.missions:
		active[m.get("uid", "") as String] = true
	var cands: Array[Dictionary] = []
	cands.append_array(_offers_defend(entry, info, def, near, sim))
	cands.append_array(_offers_resupply(entry, info, def, near, sim))
	cands.append_array(_offers_supply(entry, info, def, near, sim))
	cands.append_array(_offers_escort(entry, info, def, sim))
	cands.append_array(_offers_strike(entry, info, def, near, sim))
	for o in cands:
		var uid := o["uid"] as String
		if taken.has(uid) or active.has(uid):
			continue
		out.append(o)
		if out.size() >= SIM_OFFERS:
			break
	return out


func _sim_uid(kind: String, entry: Dictionary, key: String) -> String:
	return "sim:%s:%s:%s" % [kind, key, entry["id"] as String]


## Defend: the defender of a warned or running attack within reach.
func _offers_defend(entry: Dictionary, info: SystemInfo, def: FactionDef, near: Dictionary, sim: FactionSim) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for ev in sim.events:
		if ev.is_home() or ev.phase < SimEvent.Phase.WARNED or ev.phase > SimEvent.Phase.LIVE:
			continue
		if ev.defender != def.id or not near.has(ev.target):
			continue
		if ev.kind != SimEvent.Kind.PIRATE_RAID and ev.kind != SimEvent.Kind.BORDER_ATTACK and ev.kind != SimEvent.Kind.COUNTER:
			continue
		var tsys := state.galaxy.get_system(ev.target)
		var o := _base("defend", entry, info, def)
		o["system"] = ev.target
		o["event"] = ev.id
		o["until"] = ev.t_start + float(Tuning.g().battle_sim_max_s)
		o["spec"] = {"attacker": ev.attacker}
		# Per kill; a win without a kill still pays one.
		o["reward_cr"] = roundi(250.0 * (1.0 + float(tsys.ring) / 3.0))
		o["reward_rep"] = 8
		o["uid"] = _sim_uid("defend", entry, str(ev.id))
		o["title"] = "Defend %s against %s" % [tsys.name, Trade.faction_name(ev.attacker)]
		out.append(o)
	return out


## Resupply: a system of the faction within reach whose stations are below `RESUPPLY_BELOW_HP`.
func _offers_resupply(entry: Dictionary, info: SystemInfo, def: FactionDef, near: Dictionary, sim: FactionSim) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var ids: Array[int] = []
	for k: int in near.keys():
		ids.append(k)
	ids.sort()
	for sid in ids:
		var rec := sim.record(sid)
		if rec == null or sim.owner(sid) != def.id or rec.station_hp >= RESUPPLY_BELOW_HP:
			continue
		var dest := _dock_entry(sid, def.id)
		if dest.is_empty():
			continue
		var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(entry["seed"] as int, sid), 7400))
		var item := Economy.PARTS if rng.randi() % 2 == 0 else Economy.STEEL
		var units := 20 + rng.randi() % 41
		if _shelf(dest, item) >= units:
			item = Economy.STEEL if item == Economy.PARTS else Economy.PARTS
			if _shelf(dest, item) >= units:
				continue
		var o := _base("resupply", entry, info, def)
		o["system"] = sid
		o["station"] = dest["id"]
		o["item"] = item
		o["units"] = float(units)
		o["reward_cr"] = roundi(1.4 * (Economy.BASE_PRICE.get(item, 1.0) as float) * units)
		if Tuning.g().econ_enabled:
			o["reward_cr"] = _goods_reward(1.4, state.galaxy.get_system(sid), item, units)
		o["reward_rep"] = 5
		o["uid"] = _sim_uid("resupply", entry, str(sid))
		o["title"] = "Resupply %s: bring %d %s" % [state.galaxy.get_system(sid).name, units, Economy.item_name(item)]
		out.append(o)
	return out


## Supply (E4, docs/plan-economy.md Decision 13): a station of the giver's faction within reach is short of an item that
## is not held up and has nothing on the way; bring `N` units (half way to the target, 10..120) to its dock and get
## 1.3 x base price x ring factor. Only with the economy on.
func _offers_supply(entry: Dictionary, info: SystemInfo, def: FactionDef, near: Dictionary, sim: FactionSim) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var e := sim.econ
	if e == null or not Tuning.g().econ_enabled:
		return out
	var ids: Array[int] = []
	for k: int in near.keys():
		ids.append(k)
	ids.sort()
	for sid in ids:
		if not e.sites.has(sid) or sim.owner(sid) != def.id:
			continue
		var dest := _dock_entry(sid, def.id)
		if dest.is_empty():
			continue
		for item in e.short_items(sid):
			if e.is_blocked(sid, item) or e.inbound(sid, item) > 0.0:
				continue
			var shelf := _shelf(dest, item)
			var units := clampi(ceili(0.5 * e.target(sid, item) - shelf), SUPPLY_MIN, SUPPLY_MAX)
			if shelf >= units:
				continue
			var tsys := state.galaxy.get_system(sid)
			var o := _base("supply", entry, info, def)
			o["system"] = sid
			o["station"] = dest["id"]
			o["item"] = item
			o["units"] = float(units)
			o["reward_cr"] = _goods_reward(1.3, tsys, item, units)
			o["reward_rep"] = 5
			o["until"] = state.world_time + SUPPLY_WINDOW_S
			o["uid"] = _sim_uid("supply", entry, "%d_%s" % [sid, item])
			o["title"] = "Supply %s: bring %d %s" % [tsys.name, units, Economy.item_name(item)]
			out.append(o)
			break   # one item per site
	return out


## Escort: the giver's faction is at war and has an outpost in this system to drive a convoy to.
func _offers_escort(entry: Dictionary, info: SystemInfo, def: FactionDef, sim: FactionSim) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var lv := _live()
	var enemy := _enemy_of(sim, def.id)
	if lv == null or not lv.can_escort() or enemy == "" or sim.owner(info.id) != def.id:
		return out
	var dest := _dock_entry(info.id, def.id, NpcStation.Kind.OUTPOST)
	if dest.is_empty():
		return out
	var o := _base("escort", entry, info, def)
	o["system"] = info.id
	o["station"] = dest["id"]
	o["spec"] = {"enemy": enemy, "started": false, "samples": 0.0, "near": 0.0}
	o["reward_cr"] = roundi(400.0 * (1.0 + float(info.ring) / 3.0))
	o["reward_rep"] = 6
	o["uid"] = _sim_uid("escort", entry, str(info.id))
	o["title"] = "Escort convoy to %s" % Trade.station_title(state, dest)
	out.append(o)
	return out


## Strike: kill ships of the enemy in its staging system, for a faction at war or the victim of a pirate raid.
func _offers_strike(entry: Dictionary, info: SystemInfo, def: FactionDef, near: Dictionary, sim: FactionSim) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var enemy := ""
	var target := -1
	var ev_id := -1
	for ev in sim.events:
		if ev.is_home() or ev.phase < SimEvent.Phase.WARNED or ev.phase > SimEvent.Phase.LIVE or ev.defender != def.id:
			continue
		if ev.kind == SimEvent.Kind.PIRATE_RAID and ev.from_system >= 0 and sim.owner(ev.from_system) == "pirates":
			enemy = ev.attacker
			target = ev.from_system
			ev_id = ev.id
			break
		if ev.kind == SimEvent.Kind.BORDER_ATTACK and ev.from_system >= 0:
			enemy = ev.attacker
			target = ev.from_system
			ev_id = ev.id
			break
	if target < 0:
		enemy = _enemy_of(sim, def.id)
		if enemy == "":
			return out
		var best := 99
		for k: int in near.keys():
			if sim.owner(k) == enemy and ((near[k] as int) < best or ((near[k] as int) == best and k < target)):
				best = near[k] as int
				target = k
	if target < 0:
		return out
	out.append(strike_offer(entry, info, def, enemy, target, ev_id))
	return out


## A strike against `enemy` in system `target`: the offer of a station's board, and what a faction head's call for help
## becomes (docs/plan-heads.md; there `entry` only names the giver and `info` is the target).
func strike_offer(entry: Dictionary, info: SystemInfo, def: FactionDef, enemy: String, target: int, ev_id := -1) -> Dictionary:
	var tsys := state.galaxy.get_system(target)
	var n := 2 + tsys.ring / 2
	var o := _base("strike", entry, info, def)
	o["system"] = target
	o["event"] = ev_id
	o["kills"] = n
	o["spec"] = {"enemy": enemy}
	o["reward_cr"] = roundi(300.0 * n * (1.0 + 0.3 * tsys.ring))
	o["reward_rep"] = 7
	o["uid"] = _sim_uid("strike", entry, str(target))
	o["title"] = "Strike %s at %s: %d ships" % [Trade.faction_name(enemy), tsys.name, n]
	return o


## First builder faction (by id) `faction_id` is at war with, "" for none (pirates do not count).
func _enemy_of(sim: FactionSim, faction_id: String) -> String:
	var best := ""
	for w in sim.wars():
		var other := ""
		if (w["a"] as String) == faction_id:
			other = w["b"] as String
		elif (w["b"] as String) == faction_id:
			other = w["a"] as String
		if other != "" and (best == "" or other < best):
			best = other
	return best


## A station entry of system `system_id` of `faction_id` the player can dock at (`kind` -1 = any dockable kind).
func _dock_entry(system_id: int, faction_id: String, kind := -1) -> Dictionary:
	var g := state.galaxy
	for e in SystemContent.describe(g.get_system(system_id), g).stations:
		var k := e["kind"] as int
		if (e["faction"] as String) != faction_id or k == NpcStation.Kind.NEST or k == NpcStation.Kind.WRECK:
			continue
		if kind >= 0 and k != kind:
			continue
		return e
	return {}


static func is_sim_kind(kind: String) -> bool:
	return kind == "defend" or kind == "resupply" or kind == "escort" or kind == "strike" or kind == "supply"


## Strike missions keep their targets present (as `extra_pirates` does for `clear`): enemy faction id -> ships still
## to kill in system `system_id`. `LiveBattle.extra_garrison` reads this.
func extra_strike(system_id: int) -> Dictionary:
	var out := {}
	if state == null:
		return out
	for m in state.missions:
		if (m["kind"] as String) == "strike" and (m["system"] as int) == system_id:
			var enemy := (m["spec"] as Dictionary).get("enemy", "") as String
			out[enemy] = (out.get(enemy, 0) as int) + maxi(0, (m["kills"] as int) - int(m["progress"] as float))
	return out



# --- accept, abandon -----------------------------------------------------------------------------

func active_count() -> int:
	return state.missions.size()


func find(id: int) -> Dictionary:
	for m in state.missions:
		if (m["id"] as int) == id:
			return m
	return {}


static func freight_key(id: int) -> String:
	return "%s#%d" % [Economy.FREIGHT, id]


## Takes an offer. Returns "" on success, else the reason.
func accept(offer: Dictionary, owner_id := "") -> String:
	if state == null or offer.is_empty():
		return "No offer"
	if state.missions.size() >= Tuning.g().missions_max_active:
		return "Too many active missions (%d)" % Tuning.g().missions_max_active
	var fid := offer.get("faction", "") as String
	if state.standing(fid) == GameState.Standing.HOSTILE:
		return "Docking refused"
	var uid := offer.get("uid", "") as String
	if uid != "" and _taken().has(uid):
		var by := taken_by(uid)
		return "Taken by another pilot." if by != "" and owner_id != "" and by != owner_id else "Offer is gone"
	var m := offer.duplicate(true)
	var id := state.mission_seq + 1
	m["id"] = id
	if (m["kind"] as String) == "haul":
		var ship := _ship()
		if ship == null:
			return "No ship"
		var units := m["units"] as float
		if ship.goods_room() < units - 0.0001 or ship.put_goods(freight_key(id), units) < units - 0.001:
			return "Hold full"
	state.mission_seq = id
	if uid != "":
		_mark_taken(uid, owner_id)
	state.missions.append(m)
	_notify("Mission accepted: %s" % (m["title"] as String))
	_changed()
	return ""


## Gives the mission up: -2 reputation, freight out of the hold; goods handed in as a part come back.
func abandon(id: int) -> void:
	var m := find(id)
	if m.is_empty():
		return
	state.add_rep(m["faction"] as String, -2)
	_drop_freight(m)
	var back := _give_back(m)
	state.missions.erase(m)
	_notify("Mission abandoned: %s%s" % [m["title"], ". Back in the hold: %s" % amounts(back) if not back.is_empty() else ""], WorldEvents.Level.WARN)
	_changed()


## The goods of part deliveries (`m["given"]`) back aboard, over the cap if need be. Returns them.
func _give_back(m: Dictionary) -> Dictionary:
	var given := m.get("given", {}) as Dictionary
	var ship := _ship()
	if ship == null or given.is_empty():
		return {}
	for it: String in given:
		ship.give_back(it, given[it] as float)
	m["given"] = {}
	return given


func _drop_freight(m: Dictionary) -> void:
	if (m["kind"] as String) != "haul":
		return
	var ship := _ship()
	if ship != null:
		ship.take_hold(freight_key(m["id"] as int), 1.0e9)


## Pays and closes a mission. `cr` overrides the stored reward (ship orders pay by cost).
func _complete(m: Dictionary, cr := -1) -> void:
	var pay := cr if cr >= 0 else (m["reward_cr"] as int)
	var rp := m["reward_rep"] as int
	var fid := m["faction"] as String
	state.credits += pay
	state.add_rep(fid, rp)
	_drop_freight(m)
	state.missions.erase(m)
	if state.sim != null and state.sim.heads != null:
		state.sim.heads.note_deed(fid, "missions", 1)
	if events != null:
		events.rewarded.emit("mission")
	_notify("Mission complete: +%d Cr, %s +%d" % [pay, Trade.faction_name(fid), rp])
	_changed()


# --- progress ------------------------------------------------------------------------------------

func _on_pirate_killed(system_id: int, _s: Ship) -> void:
	var any := false
	for m: Dictionary in state.missions.duplicate():
		if (m["kind"] as String) == "clear" and (m["system"] as int) == system_id:
			m["progress"] = (m["progress"] as float) + 1.0
			any = true
			if (m["progress"] as float) >= float(m["kills"] as int) - 0.001:
				_complete(m)
				any = false
	if any:
		_changed()


func _on_wreck_scanned(_station_id: String) -> void:
	var any := false
	for m: Dictionary in state.missions.duplicate():
		if (m["kind"] as String) == "scan":
			m["progress"] = (m["progress"] as float) + 1.0
			any = true
			if (m["progress"] as float) >= (m["units"] as float) - 0.001:
				_complete(m)
				any = false
	if any:
		_changed()


func _on_undocked(_station_id: String) -> void:
	_docked = ""


func _on_docked(station_id: String) -> void:
	_docked = station_id
	var shows: Array[Dictionary] = []
	for m: Dictionary in state.missions.duplicate():
		match m["kind"] as String:
			"haul":
				if (m["station"] as String) == station_id:
					_try_haul(m)
			"showcase":
				shows.append(m)
	# Lowest first, so one dock pays every score the player holds a job for.
	shows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (a["score"] as int) < (b["score"] as int))
	for m in shows:
		_try_showcase(m, station_id)


func _try_haul(m: Dictionary) -> String:
	var ship := _ship()
	var key := freight_key(m["id"] as int)
	var units := m["units"] as float
	if ship == null or ship.hold_units(key) < units - 0.001:
		_notify("Freight missing: %s" % (m["title"] as String), WorldEvents.Level.WARN)
		return "Freight missing"
	_complete(m)
	return ""


func _try_showcase(m: Dictionary, station_id: String) -> void:
	var entry := Trade.entry_of(state, station_id)
	if entry.is_empty() or (entry["faction"] as String) != "lumen" or (entry["kind"] as int) != NpcStation.Kind.OUTPOST:
		return
	var want := m["score"] as int
	if want <= showcase_paid():
		_notify("Showcase closed: beauty %d is already paid for" % want, WorldEvents.Level.WARN)
		_lapse(m)
		return
	var home := _home()
	if home == null or home.grid == null:
		return
	var s := Beauty.score(home.grid)
	m["progress"] = float(s)
	if s >= want:
		state.market[SHOWCASE_KEY] = {"paid": want}
		_complete(m)
	else:
		_notify("Beauty %d/%d: your station needs more light and colour" % [s, want], WorldEvents.Level.WARN)
		_changed()


## Hands in what a mission wants at the station the player is docked at. Returns "" or the reason. `clip` is
## the chosen blueprint for a ship order.
func deliver(id: int, clip: VoxelClip = null, owner_id := "") -> String:
	var m := find(id)
	if m.is_empty():
		return "No such mission"
	var ship := _ship()
	if ship == null:
		return "No ship"
	match m["kind"] as String:
		"deliver":
			if _docked != (m["station"] as String):
				return "Dock at the giving station"
			var item := m["item"] as String
			var need := (m["units"] as float) - (m["progress"] as float)
			var n := minf(ship.hold_units(item), need)
			if n <= 0.0:
				return "Nothing to deliver"
			ship.take_hold(item, n)
			m["progress"] = (m["progress"] as float) + n
			if (m["progress"] as float) >= (m["units"] as float) - 0.001:
				_complete(m)
			else:
				_changed()
			return ""
		"resupply":
			if _docked != (m["station"] as String):
				return "Dock at the station to supply"
			var r_item := m["item"] as String
			var r_need := (m["units"] as float) - (m["progress"] as float)
			var r_n := minf(ship.hold_units(r_item), r_need)
			if r_n <= 0.0:
				return "Nothing to deliver"
			ship.take_hold(r_item, r_n)
			m["progress"] = (m["progress"] as float) + r_n
			if state.sim != null:
				state.sim.add_station_hp(m["system"] as int, r_n * 0.01)
			if (m["progress"] as float) >= (m["units"] as float) - 0.001:
				_complete(m)
			else:
				_changed()
			return ""
		"supply":
			if _docked != (m["station"] as String):
				return "Dock at the station to supply"
			var taker := taken_by(m.get("uid", "") as String)
			if owner_id != "" and taker != "" and taker != owner_id:
				return "Taken by another pilot."   # the reward is the taker's: another seat may not collect it
			var s_item := m["item"] as String
			var s_need := (m["units"] as float) - (m["progress"] as float)
			var s_n := minf(ship.hold_units(s_item), s_need)
			if s_n <= 0.0:
				return "Nothing to deliver"
			ship.take_hold(s_item, s_n)
			m["progress"] = (m["progress"] as float) + s_n
			if state.sim != null and state.sim.econ != null:
				state.sim.econ.trade(m["system"] as int, s_item, s_n, owner_id)
			if (m["progress"] as float) >= (m["units"] as float) - 0.001:
				_complete(m)
			else:
				_changed()
			return ""
		"haul":
			if _docked != (m["station"] as String):
				return "Not at the destination"
			return _try_haul(m)
		"ship_order":
			if _docked != (m["giver"] as String):
				return "Dock at the giving station"
			var why := check_order(m["spec"] as Dictionary, clip)
			if why != "":
				return why
			var cost := clip.cost()
			var taken := _hand_in(m, cost, ship)
			var left := m["missing"] as Dictionary
			if not left.is_empty():
				if not taken:
					return "Missing in hold: %s" % amounts(left)
				var spec := m["spec"] as Dictionary
				m["title"] = "%s, still needs %s" % [order_text(spec), amounts(left)]
				_notify("Order: handed in a part, still needs %s" % amounts(left), WorldEvents.Level.INFO)
				_changed()
				return ""
			# A part handed in for another design may be more than this one needs: that comes back.
			var given := m["given"] as Dictionary
			for it: String in given:
				ship.give_back(it, (given[it] as float) - (cost.get(it, 0.0) as float))
			_complete(m, order_pay(cost))
			return ""
	return "Nothing to deliver"


## Takes what `ship` holds of the rest of the bill `cost` into `m["given"]` (item -> units handed in so far) and
## sets `m["missing"]` to what is still open. True when something was taken.
func _hand_in(m: Dictionary, cost: Dictionary, ship: Ship) -> bool:
	var given := (m.get("given", {}) as Dictionary).duplicate()
	var left := {}
	var taken := false
	for it: String in cost:
		var need := (cost[it] as float) - (given.get(it, 0.0) as float)
		var n := minf(ship.hold_units(it), need)
		if n > 0.001:
			ship.take_hold(it, n)
			given[it] = (given.get(it, 0.0) as float) + n
			need -= n
			taken = true
		if need > 0.001:
			left[it] = need
	m["given"] = given
	m["missing"] = left
	return taken


## `Economy.cost_text` for open amounts: a part of a unit still counts as one.
static func amounts(units: Dictionary) -> String:
	var whole := {}
	for it: String in units:
		whole[it] = ceilf((units[it] as float) - 0.001)
	return Economy.cost_text(whole)


## Units of module family `family` in a clip (anchors x power), like `Modules.units` on a grid.
static func clip_units(clip: VoxelClip, family: int) -> int:
	var total := clip.ids.count(family) * (Modules.POWER.get(family, 1) as int)
	for m: int in Modules.FAMILY:
		if (Modules.FAMILY[m] as int) == family:
			total += clip.ids.count(m) * (Modules.POWER.get(m, 1) as int)
	return total


## "" when `clip` meets a ship order spec (length from its longest side at 0.5 m, cells, module units), else
## the first thing that is missing.
static func check_order(spec: Dictionary, clip: VoxelClip) -> String:
	if clip == null:
		return "Choose a blueprint"
	var cls := ShipClasses.get_def(spec.get("class", "") as String)
	if cls == null:
		return "Unknown ship class"
	var len_m := float(maxi(clip.size.x, maxi(clip.size.y, clip.size.z))) * 0.5
	if len_m < cls.length_min_m - 0.001 or len_m > cls.length_max_m + 0.001:
		return "Length %d m, needs %d-%d m" % [roundi(len_m), roundi(cls.length_min_m), roundi(cls.length_max_m)]
	var cells := clip.count()
	if cells < (spec.get("min_cells", 0) as int):
		return "%d cells, needs %d" % [cells, spec.get("min_cells", 0) as int]
	var mods := spec.get("modules", {}) as Dictionary
	for k: Variant in mods:
		var fam := int(str(k))
		var have := clip_units(clip, fam)
		if have < (mods[k] as int):
			return "%d %s units, needs %d" % [have, Blocks.NAME[fam].to_lower(), mods[k] as int]
	return ""


# --- gate repair ---------------------------------------------------------------------------------

## Hands in what `ship`'s hold has of the goods of the repair mission for lane `link_id`; with the last of them
## the lane is repaired for good. False when there is no such mission or goods are still missing.
func try_repair(link_id: int, ship: Ship) -> bool:
	var m := {}
	for x in state.missions:
		if (x["kind"] as String) == "repair_gate" and (x["link"] as int) == link_id:
			m = x
			break
	if m.is_empty() or ship == null:
		return false
	var cost := (m["spec"] as Dictionary)["cost"] as Dictionary
	if not _worth_a_part(m, cost, ship):
		m["missing"] = _open_of(m, cost)
		return false
	var taken := _hand_in(m, cost, ship)
	var left := m["missing"] as Dictionary
	if not left.is_empty():
		if taken:
			var l: Dictionary = state.galaxy.links[link_id]
			m["title"] = "Repair gate %s - %s: bring %s" % [state.galaxy.get_system(l["a"] as int).name,
					state.galaxy.get_system(l["b"] as int).name, amounts(left)]
			_notify("Gate repair: handed in a part, still needs %s" % amounts(left), WorldEvents.Level.INFO)
			_changed()
		return false
	state.repaired_links[link_id] = true
	if events != null:
		events.gate_repaired.emit(link_id)
	_complete(m)
	return true


## What a bill still needs after its part deliveries.
static func _open_of(m: Dictionary, cost: Dictionary) -> Dictionary:
	var given := m.get("given", {}) as Dictionary
	var out := {}
	for it: String in cost:
		var need := (cost[it] as float) - (given.get(it, 0.0) as float)
		if need > 0.001:
			out[it] = need
	return out


## The gate takes goods by itself when a ship comes near, so it takes a part only from a ship whose hold is too small for
## the whole rest: else he would lose goods he meant to sell.
static func _worth_a_part(m: Dictionary, cost: Dictionary, ship: Ship) -> bool:
	var sum := 0.0
	var all := true
	var open := _open_of(m, cost)
	for it: String in open:
		sum += open[it] as float
		all = all and ship.hold_units(it) >= (open[it] as float) - 0.001
	return all or sum > ship.cargo_cap


## Once per second: a ship within 300 m of a gate of a lane it has a repair mission for delivers the goods.
func check_repair_proximity() -> void:
	var ship := _ship()
	if ship == null or state == null:
		return
	for m: Dictionary in state.missions.duplicate():
		if (m["kind"] as String) != "repair_gate":
			continue
		var link := m["link"] as int
		var gid_here := Galaxy.gate_id(link, state.current_system)
		for g in _gates():
			if g.gate_id != gid_here or g.global_position.distance_to(ship.global_position) > REPAIR_RANGE:
				continue
			if not try_repair(link, ship):
				var id := m["id"] as int
				if not _warned.has(id):
					_warned[id] = true
					_notify("Gate repair needs %s in the hold" % amounts(m["missing"] as Dictionary), WorldEvents.Level.WARN)


func _physics_process(delta: float) -> void:
	if state == null:
		return
	_t += delta
	if _t >= 1.0:
		_t = 0.0
		check_repair_proximity()
		check_sim_missions()


## Pirates the missions want present in system `system_id` besides the natural ones: kills still to make.
func extra_pirates(system_id: int) -> int:
	var n := 0
	if state == null:
		return 0
	for m in state.missions:
		if (m["kind"] as String) == "clear" and (m["system"] as int) == system_id:
			n += maxi(0, (m["kills"] as int) - int(m["progress"] as float))
	return n


# --- situational missions: progress and lapse ------------------------------------------------------

func _is_of(ship: Ship, faction_id: String) -> bool:
	if ship == null:
		return false
	if faction_id == "pirates":
		return Hud.is_pirate_ship(ship)
	return ship.faction_id == faction_id


## Kills of the player count for defend (ships of the attacker in the event's system) and strike (ships of the enemy).
func _on_ship_destroyed(system_id: int, ship: Ship, killer: Node) -> void:
	killer = Wingmen.credited(_main, killer, _ship())   # a wingman's kill is the owner's (S14)
	if killer == null or killer != _ship():
		return
	var any := false
	for m: Dictionary in state.missions.duplicate():
		if (m["system"] as int) != system_id:
			continue
		var kind := m["kind"] as String
		var sp := m.get("spec", {}) as Dictionary
		if kind == "defend" and _is_of(ship, sp.get("attacker", "") as String):
			m["progress"] = (m["progress"] as float) + 1.0
			any = true
		elif kind == "strike" and _is_of(ship, sp.get("enemy", "") as String):
			m["progress"] = (m["progress"] as float) + 1.0
			any = true
			if (m["progress"] as float) >= float(m["kills"] as int) - 0.001:
				_complete(m)
				any = false
	if any:
		_changed()


## An event ended: a defend mission pays when the defender won and the player was there, else it lapses.
func _on_battle_ended(event_id: int, _system_id: int, result: Dictionary) -> void:
	for m: Dictionary in state.missions.duplicate():
		if (m["kind"] as String) != "defend" or (m["event"] as int) != event_id:
			continue
		if (result.get("win", false) as bool) and (result.get("player_present", false) as bool):
			var info := state.galaxy.get_system(m["system"] as int)
			var per := roundi(250.0 * (1.0 + float(info.ring) / 3.0))
			_complete(m, per * maxi(int(m["progress"] as float), 1))
		else:
			_lapse(m)


func _on_system_left(system_id: int) -> void:
	for m: Dictionary in state.missions:
		if (m["kind"] as String) == "escort" and (m["system"] as int) == system_id:
			_reset_escort(m)


func _reset_escort(m: Dictionary) -> void:
	var sp := m["spec"] as Dictionary
	sp["started"] = false
	sp["samples"] = 0.0
	sp["near"] = 0.0
	_convoys.erase(m["id"] as int)


## A situation that is over takes its missions with it, without a word and without a reputation loss.
func _lapse(m: Dictionary) -> void:
	_convoys.erase(m["id"] as int)
	state.missions.erase(m)
	_changed()


## Once per second: lapse what is over, start and follow convoys.
func check_sim_missions() -> void:
	if state == null or state.sim == null:
		return
	var sim := state.sim
	for m: Dictionary in state.missions.duplicate():
		var kind := m["kind"] as String
		if not is_sim_kind(kind):
			continue
		var until := m.get("until", 0.0) as float
		if until > 0.0 and state.world_time >= until:
			_lapse(m)
			continue
		var sp := m.get("spec", {}) as Dictionary
		match kind:
			"defend":
				if sim.event(m["event"] as int) == null:
					_lapse(m)
			"resupply":
				var rec := sim.record(m["system"] as int)
				if rec == null or rec.station_hp >= RESUPPLY_DONE_HP:
					_lapse(m)
			"supply":
				var se := sim.econ
				var ssid := m["system"] as int
				var sit := m["item"] as String
				if se == null or se.stock(ssid, sit) >= SUPPLY_DONE_FRAC * se.target(ssid, sit):
					_lapse(m)
			"escort":
				var lv := _live()
				if lv != null and not lv.can_escort():
					_notify("Escort called off: no convoy sails. No penalty.")
					_lapse(m)
				elif not sim.at_war(m["faction"] as String, sp.get("enemy", "") as String):
					_lapse(m)
				else:
					_tick_escort(m)
			"strike":
				var enemy := sp.get("enemy", "") as String
				var ok := sim.owner(m["system"] as int) == "pirates" if enemy == "pirates" \
						else sim.at_war(m["faction"] as String, enemy)
				if not ok:
					_lapse(m)


func _live() -> LiveBattle:
	if live_override != null and is_instance_valid(live_override):
		return live_override
	if _main != null and is_instance_valid(_main.live):
		return _main.live
	return null


func _convoy_goal(m: Dictionary) -> Node3D:
	if convoy_goal_override != null and is_instance_valid(convoy_goal_override):
		return convoy_goal_override
	if _main != null:
		return _main.npc_station_by_id(m["station"] as String)
	return null


## Spawns the convoy when the player is in the giver's system, then follows it: arrival with a freighter alive and
## the player near it for `CONVOY_NEAR_SHARE` of the way pays, a lost convoy ends the mission.
func _tick_escort(m: Dictionary) -> void:
	var sp := m["spec"] as Dictionary
	var id := m["id"] as int
	if state.current_system != (m["system"] as int):
		return
	if not (sp.get("started", false) as bool) or not _convoys.has(id):
		var lv := _live()
		if lv == null:
			return
		var ships := lv.spawn_escort(m)
		if ships.is_empty():
			return
		_convoys[id] = ships
		sp["started"] = true
		sp["samples"] = 0.0
		sp["near"] = 0.0
		return
	var alive: Array[Ship] = []
	for s: Ship in (_convoys[id] as Array):
		if is_instance_valid(s) and s.alive:
			alive.append(s)
	if alive.is_empty():
		_notify("Convoy lost: %s" % (m["title"] as String), WorldEvents.Level.WARN)
		_lapse(m)
		return
	var me := _ship()
	sp["samples"] = (sp["samples"] as float) + 1.0
	if me != null:
		for s in alive:
			if s.global_position.distance_to(me.global_position) <= CONVOY_NEAR_M:
				sp["near"] = (sp["near"] as float) + 1.0
				break
	var goal := _convoy_goal(m)
	if goal == null:
		return
	for s in alive:
		if s.global_position.distance_to(goal.global_position) <= CONVOY_ARRIVE_M:
			_finish_escort(m, alive.size())
			return


func _finish_escort(m: Dictionary, alive: int) -> void:
	var sp := m["spec"] as Dictionary
	var share := (sp["near"] as float) / maxf(sp["samples"] as float, 1.0)
	if alive < 1 or share < CONVOY_NEAR_SHARE:
		_notify("Escort failed: you stayed too far from the convoy", WorldEvents.Level.WARN)
		_lapse(m)
		return
	state.sim.add_station_hp(m["system"] as int, 0.15)
	_complete(m)
