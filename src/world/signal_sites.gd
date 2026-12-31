class_name SignalSites
extends Node
## What stands in space of the signal and the relic of his system (docs/plan-sandbox-9-signals.md, T3): bodies, ships and
## crates are there while he is, and what he did is written to `GameState.finds` as he does it. Grids and ships are built
## on a worker and come one body a frame. Nothing at home, in a match or in the lasting world.

## Within 700 m a signal says what it is, or a relic its name.
signal seen(sig: Dictionary)
## A signal is used up: `what` = {"credits", "rep", "faction", "item", "piece": the result of `Signals.add_piece` or {}}.
signal finished(sig: Dictionary, what: Dictionary)
signal spot_read(relic: Dictionary, spot: int, last: bool)

## Meta of a crate this class keeps itself, its row in the record (`Plunder.keep_crates` leaves it out).
const CRATE := &"signal_crate"
const SEEN_M := 700.0
const SPOT_M := 60.0
## A black box is held within this reach for this long; what was read runs back up to `BOX_FAR_M`, further off it stays.
## "Fly there" ends 111 to 132 m from it (`SignalInfo.APPROACH_M`): that has to be near enough.
const BOX_M := 150.0
const BOX_S := 6.0
const BOX_FAR_M := 400.0
const CACHE_M := 70.0
const RELIC_CRATE_M := 36.0
const RELIC_CRATES := 3
const RELIC_CR := 15000.0
const CACHE_CR := Vector2(1500.0, 1200.0)   # fixed and per ring
const THANKS_CR := 1000
const TRAP_LOOT_CR := 1000.0   # per ring, shared by the pirates
const REP_THANKS := 3
const REP_SHOT := 5
## Nobody hurts the freighter while he is further from it than this: the call waits for him.
const SAFE_M := 2000.0
## How long the freighter of a distress call holds with all its pirates at it, in every ring. Each one beaten or drawn off to him
## buys time. Not left to the shots: a frigate or cruiser broke it at a thin place at 91 % of its hull, after 11 to 38 s.
const FREIGHTER_HOLDS_S := 130.0
## The shots leave marks and no more.
const FREIGHTER_TOUGH := 40.0
## A pirate this near to the freighter, and not after him, is at it.
const AT_IT_M := 1500.0
const PIRATE_M := Vector2(300.0, 450.0)
## A pirate without guns counts as beaten and is gone once this far from him.
const GONE_M := 2500.0
## Radius of a rich rock in blocks and its ore over that of the ring's rocks. 14 to 18 with three times the ore held 19 000 Cr
## in ring 1 and 100 000 Cr in ring 5, ten times what the other signals bring.
const ROCK_R := Vector2i(10, 13)
const ROCK_ORE := 2.0
## Share of the radius of a rich rock that is the better ore.
const CORE := 0.3
## Seconds between two records of a rock being mined.
const ROCK_S := 0.4
const HOLES := 5
const LIFE_S := 1.0e9
const TEXT := {"cache": "Supply cache", "derelict": "Derelict", "distress": "Distress call", "rock": "Rich rock", "box": "Black box"}
const SALT := 0x517E5

var main: Main
## The freighter of a distress call, null when there is none.
var freighter: Ship
## The pirates of a distress call that are still to beat.
var pirates: Array[Ship] = []
var crates: Array[LootContainer] = []
var relic_crates: Array[LootContainer] = []
## The beacon, wreck, rock or probe of the signal, null when there is none.
var body: VoxelBody
var relic_body: WorkSite

var _state: GameState
var _system := -1
var _space_id := 0
## The epoch in which the signal was looked for last.
var _epoch := -1
var _sig: Dictionary = {}
## What is left of it, as `Signals.keep` has it.
var _left: Dictionary = {}
var _done := false
var _prep: ShipPrep
var _on_prep: Callable
## One body a frame.
var _arriving: Array[Callable] = []
var _ais: Array[PirateAI] = []
## Ships that are no longer part of the call but still here.
var _gone: Array[Ship] = []
var _total := 0   # pirates of the call, the beaten ones counted
var _faction := ""
var _arm_t := 0.0
var _hold_t := 0.0
var _full_t := 0.0
var _whole := PackedByteArray()   # the cells of the rock as it was made
var _whole_count := 0             # of the rock or of the wreck
var _rock_count := 0
var _rock_t := 0.0
var _relic: Dictionary = {}
var _plan: RelicShape.Relic
var _relic_rows: Array = []
var _relic_arriving: Array[Callable] = []
var _relic_said := false
## `RelicShape.plan` on a worker, one at a time: its cache is filled by nobody else meanwhile.
var _task := -1
var _task_relic := -1
var _planned: Dictionary = {}   # relic index -> true


func setup(m: Main) -> void:
	main = m
	process_physics_priority = 100   # after the weapons and the pick-up of the frame


## The signal or relic of this system as the screens show it, {} for nothing: {"signal": the dictionary of `Signals.at` or
## `Signals.relic_at`, "relic": bool, "seen": bool, "pos": Vector3, "text": String, "progress": 0..1 or -1}.
func current() -> Dictionary:
	if not _here():
		return {}
	var live := not _sig.is_empty() and not _done
	if live and _from_him(_sig["pos"] as Vector3) <= SEEN_M:
		return _signal_row()
	if not _relic.is_empty():
		var near := _from_him(_relic["pos"] as Vector3) <= SEEN_M + Signals.RELIC_REACH_M
		if near or not live or (_relic["charted"] as bool and not _found()):
			return _relic_entry()
	return _signal_row() if live else {}


## The three spots of a relic he has seen: {"pos": Vector3 in the world, "read": bool}.
func spots() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not _here() or _relic.is_empty() or _plan == null or not _relic_seen():
		return out
	var read := _read()
	for k in _plan.spots.size():
		out.append({"pos": _spot_pos(k), "read": read & (1 << k) != 0})
	return out


## What ships and the autopilot go round.
func solid_bodies() -> Array[WorkSite]:
	var out: Array[WorkSite] = []
	if relic_body != null and is_instance_valid(relic_body) and relic_body.get_parent() == main.system and relic_body.shown_cells() > 0:
		out.append(relic_body)
	return out


## True while something that is to stand here is still on its way.
func busy() -> bool:
	if main == null or ShipCommands.refusal(main) != "" or not _may_stand():
		return false
	if not _here() or _prep != null or not _arriving.is_empty() or not _relic_arriving.is_empty():
		return true
	return not _relic.is_empty() and (relic_body == null or not relic_body.settled(_plan.order.size()))


func _exit_tree() -> void:
	if _prep != null:
		_prep.drop()
		_prep = null
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


func _physics_process(delta: float) -> void:
	if main == null:
		return
	if _task >= 0 and WorkerThreadPool.is_task_completed(_task):
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		_planned[_task_relic] = true
	if ShipCommands.refusal(main) != "":
		_reset()
		return
	# Gone with the system, or the system built anew. A jump builds the new one before it says where he is.
	if _space_id != 0 and (main.state != _state or main.state.current_system != _system or main.system == null
			or main.system.get_instance_id() != _space_id):
		_reset()
	var idle := main.jump.state == JumpController.State.IDLE
	if _space_id == 0:
		if not idle or not _may_stand():
			return
		_enter()
	if idle:
		_look()
		_bring()
		_stand_relic()
	_tick_signal(delta)
	_tick_relic()


func _may_stand() -> bool:
	var space := main.system as SystemSpace
	return space != null and is_instance_valid(space) and space.is_inside_tree() and space.def != null and not main.is_home() \
			and space.def.info.id == main.state.current_system


func _here() -> bool:
	return _space_id != 0 and main.system != null and main.system.get_instance_id() == _space_id and main.state == _state


func _enter() -> void:
	_state = main.state
	_system = _state.current_system
	_space_id = main.system.get_instance_id()
	_prune_salvage()
	_relic = Signals.relic_at(_state, _system)


func _reset() -> void:
	if _space_id == 0:
		return
	_clear_signal()
	for c in relic_crates:
		_free(c)
	relic_crates.clear()
	_relic_arriving.clear()
	_relic_rows = []
	_free(relic_body)
	relic_body = null
	_relic = {}
	_plan = null
	_relic_said = false
	_space_id = 0
	_system = -1
	_state = null
	_epoch = -1


func _clear_signal() -> void:
	# Nothing of the cutting of a finished wreck is kept.
	if _done:
		_drop_salvage(_sig["id"] as String)
	if _prep != null:
		_prep.drop()
		_prep = null
	_arriving.clear()
	var space := main.system as SystemSpace
	for ai in _ais:
		_free(ai)
	_ais.clear()
	for list: Array[Ship] in [pirates, _gone]:
		for i in list.size():
			if is_instance_valid(list[i]):
				if space != null:
					space.pirates().erase(list[i])
				list[i].queue_free()
		list.clear()
	_free(freighter)
	freighter = null
	for c in crates:
		_free(c)
	crates.clear()
	if is_instance_valid(body) and space != null:
		space.rocks.erase(body)
	_free(body)
	body = null
	_sig = {}
	_left = {}
	_done = false
	_whole = PackedByteArray()
	_whole_count = 0
	_total = 0
	_faction = ""


static func _free(n: Variant) -> void:
	if is_instance_valid(n):
		(n as Node).queue_free()


## The signal of the epoch, looked for when he arrives and when a new one begins. One that stands and is not used up stays.
func _look() -> void:
	var epoch := Signals.epoch_of(_state, _system)
	if epoch == _epoch:
		return
	_epoch = epoch
	if not _sig.is_empty() and not _done:
		return
	var found := Signals.at(_state, _system)
	if found.is_empty() or found["id"] == _sig.get("id", ""):
		return
	_clear_signal()
	_spawn(found)


func _spawn(sig: Dictionary) -> void:
	_sig = sig
	_done = false
	_left = Signals.left(_state, sig["id"] as String)
	_left["pos"] = GridCodec.vec_out(sig["pos"] as Vector3)
	_write()
	var rng := Galaxy.make_rng(Galaxy.mix(sig["seed"] as int, SALT))
	match sig["kind"] as String:
		"cache":
			_spawn_cache(rng)
		"derelict":
			_prepare_wreck(rng)
		"distress":
			_prepare_call(rng)
		"rock":
			_prepare_rock(rng)
		"box":
			_arriving.append(_stand_probe)


func _write() -> void:
	if not _done:
		Signals.keep(_state, _sig["id"] as String, _left)


func _start(work: Callable, done: Callable) -> void:
	_prep = ShipPrep.start(work)
	_on_prep = done


func _bring() -> void:
	if _prep != null:
		if _prep.ready():
			var out := _prep.take()
			_prep = null
			_on_prep.call(out)
	elif not _arriving.is_empty():
		(_arriving.pop_front() as Callable).call()
	elif not _relic_arriving.is_empty():
		(_relic_arriving.pop_front() as Callable).call()


func _finish(what: Dictionary) -> void:
	_done = true
	Signals.finish(_state, _sig["id"] as String)
	var out := {"credits": 0, "rep": 0, "faction": "", "item": "", "piece": {}}
	out.merge(what, true)
	finished.emit(_sig.duplicate(), out)


func _tick_signal(delta: float) -> void:
	if _sig.is_empty():
		return
	var kind := _sig["kind"] as String
	if not _done and not _left.get("seen", false) as bool and _from_him(_sig["pos"] as Vector3) <= SEEN_M:
		_left["seen"] = true
		_write()
		seen.emit(_sig.duplicate())
	match kind:
		"cache":
			_tick_cache()
		"derelict":
			_tick_wreck()
		"distress":
			_tick_call(delta)
		"rock":
			_tick_rock(delta)
		"box":
			_tick_box(delta)


func _signal_row() -> Dictionary:
	var shown := _left.get("seen", false) as bool
	var text := "Unknown signal"
	if shown:
		text = "Ambush" if (_sig["trap"] as bool) else TEXT[_sig["kind"]] as String
	return {"signal": _sig.duplicate(), "relic": false, "seen": shown, "pos": _sig["pos"], "text": text, "progress": _progress()}


func _progress() -> float:
	match _sig["kind"] as String:
		"cache":
			var rows := _left.get("crates", []) as Array
			var empty := rows.filter(func(g: Dictionary) -> bool: return g.is_empty()).size()
			return float(empty) / maxi(rows.size(), 1)
		"derelict":
			if _whole_count > 0 and is_instance_valid(body):
				return 1.0 - float(body.grid.count) / _whole_count
		"distress":
			if _sig["trap"] as bool:
				return float(_left.get("dead", 0) as float) / maxi(_total, 1)
			if freighter != null and is_instance_valid(freighter):
				return _left.get("hull", 1.0) as float
		"rock":
			if _whole_count > 0 and is_instance_valid(body):
				return minf(float(_whole_count - body.grid.count) / (_whole_count * 2.0 / 3.0), 1.0)
		"box":
			return (_left.get("held", 0.0) as float) / BOX_S
	return -1.0


func _from_him(pos: Vector3) -> float:
	var p := main.player
	return INF if p == null or not is_instance_valid(p) else p.global_position.distance_to(pos)


# --- crates ----------------------------------------------------------------------------------------

## `value` Cr of the goods of `ring`, in `n` loads.
static func _share(value: float, ring: int, n: int, rng: RandomNumberGenerator) -> Array:
	var items := Plunder.goods_for(ring)
	var cheapest := items[0]
	for item in items:
		if (Economy.BASE_PRICE[item] as float) < (Economy.BASE_PRICE[cheapest] as float):
			cheapest = item
	var out: Array = []
	var owed := 0.0
	for i in n:
		var goods := {}
		for k in 2:
			var item := items[rng.randi() % items.size()]
			owed += value / (n * 2)
			var units := floorf(owed / (Economy.BASE_PRICE[item] as float))
			if units > 0.0:
				goods[item] = (goods.get(item, 0.0) as float) + units
				owed -= units * (Economy.BASE_PRICE[item] as float)
		if i == n - 1 or goods.is_empty():
			var units := maxf(ceilf(owed / (Economy.BASE_PRICE[cheapest] as float)), 1.0 if goods.is_empty() else 0.0)
			if units > 0.0:
				goods[cheapest] = (goods.get(cheapest, 0.0) as float) + units
				owed -= units * (Economy.BASE_PRICE[cheapest] as float)
		out.append(goods)
	return out


## A part as a ship of `class_id` of this system drops it, "" in creative mode or when there is none.
func _part(rng: RandomNumberGenerator, class_id: String) -> String:
	if _state.creative:
		return ""
	var info := _state.galaxy.get_system(_system)
	var tier := Items.drop_tier(rng, Items.row_for(class_id, info.ring), info.ring)
	for t in range(clampi(tier, 1, maxi(Items.max_drop_tier(info.ring), 1)), 0, -1):
		var pool := Items.pool(info.founder, info.ring, "drop", t)
		if not pool.is_empty():
			return pool[rng.randi() % pool.size()]
	return ""


## The crate of row `row` of `rows`, listed in `list`.
func _place_crate(rows: Array, row: int, at: Vector3, list: Array[LootContainer]) -> void:
	var c := LootContainer.drop_many(main.system, at, rows[row] as Dictionary, LIFE_S)
	c.set_meta(CRATE, row)
	c.emptied.connect(func() -> void: rows[row] = {})
	list.append(c)


## Writes what is left in the crates of `list` to `rows` and lets the emptied ones go; true when a row changed.
func _record(list: Array[LootContainer], rows: Array) -> bool:
	var changed := false
	for i in range(list.size() - 1, -1, -1):
		if not is_instance_valid(list[i]) or list[i].is_queued_for_deletion():
			list.remove_at(i)
			changed = true
			continue
		var row := list[i].get_meta(CRATE) as int
		if list[i].goods != rows[row]:
			rows[row] = list[i].goods.duplicate()
			changed = true
	return changed


# --- cache -----------------------------------------------------------------------------------------

func _spawn_cache(rng: RandomNumberGenerator) -> void:
	var ring := _sig["ring"] as int
	var pos := _sig["pos"] as Vector3
	if not _left.has("crates"):
		var rows := _share(CACHE_CR.x + CACHE_CR.y * ring, ring, rng.randi_range(4, 6), rng)
		var part := _part(rng, (SiteFights.RAIDS[clampi(ring, 1, 5)] as Array)[0] as String)
		if part != "":
			(rows[rng.randi() % rows.size()] as Dictionary)[part] = 1.0
		_left["crates"] = rows
		_left["item"] = part
		_write()
	_arriving.append(_stand_beacon)
	var rows := _left["crates"] as Array
	for i in rows.size():
		if not (rows[i] as Dictionary).is_empty():
			var a := TAU * i / rows.size()
			var at := pos + Vector3(cos(a), 0.15 * sin(a * 2.0), sin(a)) * CACHE_M
			_arriving.append(_place_crate.bind(rows, i, at, crates))


func _tick_cache() -> void:
	if not _left.has("crates"):
		return
	var rows := _left["crates"] as Array
	var changed := _record(crates, rows)
	if _done:
		return
	if rows.all(func(g: Dictionary) -> bool: return g.is_empty()):
		_finish({"item": _left.get("item", "")})
	elif changed:
		_write()


func _stand_beacon() -> void:
	var g := VoxelGrid.new(5, 11, 5)
	for y in 9:
		g.set_at(2, y, 2, Blocks.ARMOR if y < 3 else Blocks.HULL)
	for k in 5:
		g.set_at(k, 6, 2, Blocks.HULL)
		g.set_at(2, 6, k, Blocks.HULL)
	g.set_at(2, 9, 2, Blocks.GLASS)
	_stand_still("Beacon", g, 1.0)


## A small dead thing that cannot be hurt.
func _stand_still(node_name: String, g: VoxelGrid, voxel_m: float) -> void:
	var b := VoxelBody.new()
	b.name = node_name
	b.invulnerable = true
	b.setup(g, voxel_m, true)
	main.system.add_child(b)
	b.global_position = _sig["pos"] as Vector3
	b.reset_physics_interpolation()
	body = b


# --- derelict --------------------------------------------------------------------------------------

func _prepare_wreck(rng: RandomNumberGenerator) -> void:
	var cls := (SiteFights.RAIDS[clampi(_sig["ring"] as int, 1, 5)] as Array)[0] as String
	var info := _state.galaxy.get_system(_system)
	var faction := info.founder if Factions.get_def(info.founder) != null else "pirates"
	if not _left.has("item"):
		_left["item"] = _part(rng, cls)
		_write()
	var seed_value := _sig["seed"] as int
	Fleet.warm_up()
	var kit := Fleet.kit_of(faction, 0)
	var layers := FactionKits.get_kit(kit).role_layer()
	_start(func() -> Array:
		var bp := Fleet.blueprint(cls, faction, seed_value)
		bp["grid"] = SignalSites._torn(bp["grid"] as VoxelGrid, seed_value)
		ShipPrep.hull(bp, kit, layers)
		return [bp], _stand_wreck.bind(kit))


## A copy of `src` with a few holes in its plating. Safe on a worker.
static func _torn(src: VoxelGrid, seed_value: int) -> VoxelGrid:
	var g := src.copy()
	var rng := Galaxy.make_rng(seed_value)
	var plate := PackedInt32Array()
	var cells := g.cells
	for i in cells.size():
		if cells[i] == Blocks.HULL or cells[i] == Blocks.ARMOR:
			plate.append(i)
	for n in HOLES:
		if plate.is_empty():
			break
		var at := g.coords(plate[rng.randi() % plate.size()])
		var r := rng.randf_range(1.5, 3.0)
		for z in range(at.z - 3, at.z + 4):
			for y in range(at.y - 3, at.y + 4):
				for x in range(at.x - 3, at.x + 4):
					if g.inside(x, y, z) and Vector3(Vector3i(x, y, z) - at).length() <= r \
							and (g.get_at(x, y, z) == Blocks.HULL or g.get_at(x, y, z) == Blocks.ARMOR):
						g.set_at(x, y, z, Blocks.AIR)
	return g


func _stand_wreck(out: Array, kit: int) -> void:
	var bp := out[0] as Dictionary
	var w := Wreck.new()
	w.name = "Derelict"
	w.drop_detached = true
	w.life_left = LIFE_S
	w.voxel_size = bp["voxel_size"] as float
	w.faction = kit
	w.setup(bp["grid"] as VoxelGrid, w.voxel_size, false, true, null, bp.get("built") as HullBuild)
	main.system.add_child(w)
	var turn := Galaxy.make_rng(Galaxy.mix(_sig["seed"] as int, SALT + 1))
	w.global_transform = Transform3D(Basis.from_euler(Vector3(turn.randf_range(-0.6, 0.6), turn.randf_range(-PI, PI),
			turn.randf_range(-0.9, 0.9))), _sig["pos"] as Vector3)
	w.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	w.freeze = true
	w.reset_physics_interpolation()
	body = w
	# What it carries comes over the next frames; until then nobody counts its cells.
	_arriving.append(MountSystem.attach.bind(w))
	_arriving.append(PropRenderer.attach.bind(w))
	_arriving.append(func() -> void:
		_whole_count = w.grid.count
		Salvage.attach(w, _state, "sig_%s" % _sig["id"]))


## The part still on it comes free as the mounted part of an old hulk does, when more than half is stripped. Used up when
## it is taken or nothing is left of the wreck.
func _tick_wreck() -> void:
	if _done or _whole_count == 0:
		return
	var part := _left.get("item", "") as String
	var taken := part != "" and _state.destroyed_npc.has("salvage_hoard:sig_%s:%s" % [_sig["id"], part])
	var gone := not is_instance_valid(body) or body.grid.count == 0
	if gone and part != "" and not taken:   # his hold had no room for it: it is left floating there
		LootContainer.drop_many(main.system, _sig["pos"] as Vector3, {part: 1.0})
	if taken or gone:
		_finish({"item": part})
	elif part != "" and body.grid.count * 2 < _whole_count:
		Salvage.of(body).hoard[part] = 1.0


## `salvage_*:sig_<id>` keys of signals that are used up or over.
func _prune_salvage() -> void:
	var done := _state.finds.get("done", {}) as Dictionary
	for key: String in _state.destroyed_npc.keys():
		if not key.begins_with("salvage_") or not key.contains(":sig_g"):
			continue
		var id := key.get_slice(":sig_", 1).get_slice(":", 0)
		var system := id.substr(1).get_slice("_", 0).to_int()
		if done.has(id) or system >= _state.galaxy.systems.size() or id.get_slice("_", 1).to_int() < Signals.epoch_of(_state, system):
			_state.destroyed_npc.erase(key)


func _drop_salvage(id: String) -> void:
	for key: String in _state.destroyed_npc.keys():
		if key.begins_with("salvage_") and (key.ends_with(":sig_%s" % id) or key.contains(":sig_%s:" % id)):
			_state.destroyed_npc.erase(key)


# --- distress call ---------------------------------------------------------------------------------

## The faction whose freighter calls: the one of the system, else its founder, else the nearest that lives.
func _living_faction() -> String:
	var info := _state.galaxy.get_system(_system)
	var hops := GalaxyMap.hops_from(_state.galaxy, _system, _state.galaxy.systems.size())
	var near: Array = hops.keys()
	near.sort_custom(func(a: int, b: int) -> bool: return [hops[a], a] < [hops[b], b])
	var ids: Array[String] = [info.faction, info.founder]
	for s: int in near:
		ids.append(_state.galaxy.get_system(s).faction)
	for id in ids:
		var def := Factions.get_def(id)
		if def != null and not def.hostile:
			return id
	return Factions.builders()[0].id


func _prepare_call(rng: RandomNumberGenerator) -> void:
	var ring := _sig["ring"] as int
	var trap := _sig["trap"] as bool
	_total = 2 + rng.randi() % 2 + (1 if trap else 0)
	_faction = _left.get("faction", "") as String
	if _faction == "":
		_faction = _living_faction()
		_left["faction"] = _faction
		_write()
	var classes := SiteFights.RAIDS[clampi(ring - 1, 1, 5)] as Array
	var orders: Array[Array] = []   # [class, seed, faction, team]
	if not trap:
		var team := Teams.of_faction(_faction) if Teams.installed() else Teams.PLAYER
		orders.append(["freighter", rng.randi(), _faction, team])
	for k in range(int(_left.get("dead", 0) as float), _total):
		orders.append([classes[k % classes.size()], Galaxy.mix(_sig["seed"] as int, k), "pirates", Teams.PIRATES])
	Fleet.warm_up()
	var kits: Array[int] = []
	var layers: Array[PackedInt32Array] = []
	for o in orders:
		kits.append(Fleet.kit_of(o[2] as String, o[3] as int))
		layers.append(FactionKits.get_kit(kits[kits.size() - 1]).role_layer())
	_start(func() -> Array:
		var out: Array = []
		for i in orders.size():
			var bp := Fleet.blueprint(orders[i][0] as String, orders[i][2] as String, orders[i][1] as int)
			ShipPrep.hull(bp, kits[i], layers[i])
			out.append(bp)
		return out, _queue_ships.bind(orders))


func _queue_ships(built: Array, orders: Array[Array]) -> void:
	for i in orders.size():
		if orders[i][2] == "pirates":
			_arriving.append(_arrive_pirate.bind(built[i], i))
		else:
			_arriving.append(_arrive_freighter.bind(built[i], orders[i][3]))
	# All of them beaten before, the pay not yet given.
	_arriving.append(_check_call)


func _arrive_freighter(bp: Dictionary, team: int) -> void:
	var f := Fleet.spawn(main.system, bp, team, _faction, Transform3D(Basis(Vector3.UP, fmod(_sig["seed"] as int, TAU)), _sig["pos"] as Vector3))
	# It has nothing to fight back with that would decide this.
	_free(f.get_node_or_null("TurretSystem"))
	f.toughness *= FREIGHTER_TOUGH
	_show_hold(f)
	f.freeze = true   # dead in space: frigates bumping into it shoved it 24 km off, and the call never ended
	f.invulnerable = _from_him(f.global_position) > SAFE_M
	f.died.connect(_on_freighter_died.bind(f))
	main.track_lights(f)
	(main.system as SystemSpace).spawned.append(f)
	freighter = f


func _arrive_pirate(bp: Dictionary, k: int) -> void:
	var pos := _sig["pos"] as Vector3
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(_sig["seed"] as int, SALT + 2), k))
	var a := TAU * (k + rng.randf() * 0.5) / 4.0
	var from := pos + Vector3(cos(a), rng.randf_range(-0.3, 0.3), sin(a)) * rng.randf_range(PIRATE_M.x, PIRATE_M.y)
	var ai := (main.system as SystemSpace).add_pirate(bp, Transform3D(Steer.look_basis(pos - from, Basis.IDENTITY), from), pos, "signal")
	if freighter != null:
		ai.target = freighter
		ai.aggressive = true
	var s := ai.ship
	s.died.connect(_on_pirate_died.bind(s))
	_ais.append(ai)
	pirates.append(s)


## The hull others read off it is what it still holds: all of it at 1, the point where a ship breaks up (`Ship`) at 0.
func _show_hold(f: Ship) -> void:
	var limit := Tuning.g().enemy_break_hull if f.team != Teams.PLAYER else Tuning.g().player_disable_hull
	f.hp_lost = (1.0 - (_left.get("hull", 1.0) as float)) * (1.0 - limit) * f.initial_hp


## Pirates that are at the freighter now.
func _at_it() -> int:
	var n := 0
	for ai in _ais:
		if is_instance_valid(ai) and pirates.has(ai.ship) and not ai.on_player() \
				and ai.ship.global_position.distance_to(freighter.global_position) <= AT_IT_M:
			n += 1
	return n


func _on_freighter_died(f: Ship) -> void:
	if f != freighter:
		return
	# Not `Main._on_ship_died`: its loss is no matter of the factions.
	var at := f.com_world() if f.grid != null and f.grid.count > 0 else f.global_position
	main.fx.burst(at, Color(1.0, 0.6, 0.2), 60, 22.0)
	main.sfx.play_at("explode", at, 4.0)
	_gone.append(f)
	freighter = null
	if not _done:
		main.events.notify.emit("The freighter is lost.", WorldEvents.Level.WARN, "")
		_finish({"lost": true})


func _on_pirate_died(s: Ship) -> void:
	_beaten(s)


## `s` is out of the fight; the pirates of a trap leave what they carry.
func _beaten(s: Ship) -> void:
	var i := pirates.find(s)
	if i < 0:
		return
	pirates.remove_at(i)
	_gone.append(s)
	if _done:
		return
	_left["dead"] = int(_left.get("dead", 0) as float) + 1
	if _sig["trap"] as bool:
		var rng := Galaxy.make_rng(Galaxy.mix(_sig["seed"] as int, _left["dead"] as int))
		var goods := _share(TRAP_LOOT_CR * (_sig["ring"] as int) / _total, _sig["ring"] as int, 1, rng)[0] as Dictionary
		LootContainer.drop_many(main.system, s.global_position, goods)
	_write()
	_check_call()


## Over when the last pirate is beaten: the freighter, if there is one, thanks.
func _check_call() -> void:
	if _done or int(_left.get("dead", 0) as float) < _total:
		return
	if _sig["trap"] as bool:
		_finish({})
		return
	if freighter == null or not freighter.alive:
		return
	var cr := 0 if _state.creative else THANKS_CR * (_sig["ring"] as int)
	_state.credits += cr
	_state.add_rep(_faction, REP_THANKS)
	freighter.invulnerable = true
	_finish({"credits": cr, "rep": REP_THANKS, "faction": _faction})


func _tick_call(delta: float) -> void:
	_arm_t -= delta
	if _arm_t <= 0.0:
		_arm_t = 0.5
		for s: Ship in pirates.duplicate():
			if not is_instance_valid(s):
				continue
			if not Loadouts.has_guns(s) and not Loadouts.has_turrets(s):
				_beaten(s)   # it drops what it carries and limps off
		for i in range(_gone.size() - 1, -1, -1):
			if is_instance_valid(_gone[i]) and _gone[i].alive and _from_him(_gone[i].global_position) > GONE_M:
				_gone[i].queue_free()
				_gone.remove_at(i)
	if freighter == null or not is_instance_valid(freighter) or not freighter.alive:
		return
	var far := _from_him(freighter.global_position) > SAFE_M
	freighter.invulnerable = _done or far
	if _done:
		return
	var changed := false
	var hold := _left.get("hull", 1.0) as float
	if not far:
		hold = maxf(hold - delta / FREIGHTER_HOLDS_S * _at_it() / maxi(_total, 1), 0.0)
	if hold != (_left.get("hull", 1.0) as float):
		_left["hull"] = hold
		_hold_t -= delta
		if _hold_t <= 0.0:   # the record is copied whole
			_hold_t = ROCK_S
			changed = true
	_show_hold(freighter)
	if hold <= 0.0:
		freighter.destroy()
		return
	var by := freighter.last_hit_by if is_instance_valid(freighter.last_hit_by) else null
	if not _left.get("hit", false) as bool and by is Ship and (by == main.player or main.seats.seat_ships().has(by)):
		_left["hit"] = true
		changed = true
		_state.add_rep(_faction, -REP_SHOT)
		main.events.notify.emit("You fired on the freighter: %s standing -%d." % [Factions.get_def(_faction).display_name, REP_SHOT],
				WorldEvents.Level.WARN, "")
	if changed:
		_write()


# --- rich rock -------------------------------------------------------------------------------------

func _prepare_rock(rng: RandomNumberGenerator) -> void:
	var ring := _sig["ring"] as int
	var radius := rng.randi_range(ROCK_R.x, ROCK_R.y)
	var usual := SystemContent.ores_for_ring(ring)
	var ores := {}
	for id: int in usual:
		ores[id] = (usual[id] as float) * ROCK_ORE
	var next := SystemContent.ores_for_ring(ring + 1)
	var best := Blocks.IRIDIUM_ORE if next.has(Blocks.IRIDIUM_ORE) else Blocks.TITANIUM_ORE
	var seed_value := _sig["seed"] as int
	var mined := Marshalls.base64_to_raw(_left.get("gone", "") as String)
	Blocks.color(0)
	_start(func() -> Array: return [SignalSites._rich(radius, seed_value, ores, best, mined)], _stand_rock)


## The rock with `core` ore in its middle, without the cells mined before (`mined`: a packed byte per cell). Safe on a worker.
static func _rich(radius: int, seed_value: int, ores: Dictionary, core: int, mined: PackedByteArray) -> Dictionary:
	var g := AsteroidGen.make_with(radius, seed_value, ores)
	var mid := Vector3(g.sx, g.sy, g.sz) * 0.5
	var size := g.cells.size()   # with the air border: indices are those of the padded array
	var whole := PackedByteArray()
	whole.resize(size)
	for i in size:
		if g.cells[i] == 0:
			continue
		whole[i] = 1
		if (Vector3(g.coords(i)) + Vector3.ONE * 0.5).distance_to(mid) < radius * CORE:
			g.set_index(i, core)
	var count := g.count
	if not mined.is_empty():
		var gone := mined.decompress(size, FileAccess.COMPRESSION_DEFLATE)
		for i in gone.size():
			if gone[i] == 1:
				g.set_index(i, 0)
	return {"grid": g, "whole": whole, "count": count}


func _stand_rock(out: Array) -> void:
	var made := out[0] as Dictionary
	var space := main.system as SystemSpace
	var a := VoxelBody.new()
	a.name = "RichRock"
	space.add_child(a)
	a.position = _sig["pos"] as Vector3
	a.setup(made["grid"] as VoxelGrid, 1.0, true, false)
	a.reset_physics_interpolation()
	space.rocks.append(a)
	body = a
	_whole = made["whole"] as PackedByteArray
	_whole_count = made["count"] as int
	_rock_count = a.grid.count


## Records what was mined; used up when a third is left.
func _tick_rock(delta: float) -> void:
	_rock_t -= delta
	if _done or _whole_count == 0:
		return
	if not is_instance_valid(body):
		body = null
		_finish({})
		return
	var count := body.grid.count
	if count * 3 <= _whole_count:
		_finish({})
		return
	# At once while he jumps: the rock goes with the system.
	if count == _rock_count or (_rock_t > 0.0 and main.jump.state == JumpController.State.IDLE):
		return
	_rock_t = ROCK_S
	_rock_count = count
	var cells := body.grid.cells
	var mask := PackedByteArray()
	mask.resize(cells.size())
	for i in cells.size():
		if cells[i] == 0 and _whole[i] == 1:
			mask[i] = 1
	_left["gone"] = Marshalls.raw_to_base64(mask.compress(FileAccess.COMPRESSION_DEFLATE))
	_write()


# --- black box -------------------------------------------------------------------------------------

func _stand_probe() -> void:
	var g := VoxelGrid.new(5, 5, 9)
	for z in range(2, 6):
		for y in range(1, 4):
			for x in range(1, 4):
				g.set_at(x, y, z, Blocks.ARMOR if z == 2 else Blocks.HULL)
	g.set_at(2, 2, 6, Blocks.GLASS)
	for k in 5:
		g.set_at(k, 2, 3, Blocks.HULL)
	for z in 2:
		g.set_at(2, 2, z, Blocks.HULL)
	_stand_still("BlackBox", g, 0.5)


func _tick_box(delta: float) -> void:
	_full_t -= delta
	if _done or body == null:
		return
	var d := _from_him(_sig["pos"] as Vector3)
	var held := _left.get("held", 0.0) as float
	var now := held
	if d <= BOX_M:
		now = minf(held + delta, BOX_S)
	elif d <= BOX_FAR_M:
		now = maxf(held - delta, 0.0)
	if now != held:
		_left["held"] = now
		_write()
	if d > BOX_M or now < BOX_S - 0.001:
		return
	var p := main.player
	if p.goods_room() < 1.0 - 0.0001:
		if _full_t <= 0.0:
			_full_t = 4.0
			main.events.notify.emit("Hold full: free some space to store the scan data.", WorldEvents.Level.WARN, "")
		return
	p.put_goods(Economy.SCAN_DATA, 1.0)
	# As a wreck scan: `Trade` reads the system off the id and pays by its ring.
	_state.scans_unsold.append("s%d_box%s" % [_system, (_sig["id"] as String).get_slice("_", 1)])
	_finish({"item": Economy.SCAN_DATA, "piece": Signals.add_piece(_state)})


# --- relics ----------------------------------------------------------------------------------------

## The plan on a worker, then the body, then the crates he left.
func _stand_relic() -> void:
	if _relic.is_empty():
		return
	if relic_body != null:
		relic_body.follow(_plan.order.size(), 0, false)
		return
	var index := _relic["index"] as int
	if not _planned.has(index):
		if _task < 0:
			Blocks.color(0)  # the colour table the draft may read on the worker
			_task_relic = index
			_task = WorkerThreadPool.add_task(func() -> void: RelicShape.plan(index))
		return
	_plan = RelicShape.plan(index)
	var site := WorkSite.new()
	site.name = "Relic"
	main.system.add_child(site)
	# A dead thing: nothing of a building site.
	site.setup(_plan, null, true)
	site.place(_relic["pos"] as Vector3, _relic["yaw"] as float)
	site.follow(_plan.order.size(), 0, false)
	relic_body = site
	_queue_relic_crates()


func _queue_relic_crates() -> void:
	_relic_rows = Signals.open_of(_state, _relic["index"] as int)
	var heart := _spot_pos(Signals.heart(_state, _relic["index"] as int))
	for i in _relic_rows.size():
		if not (_relic_rows[i] as Dictionary).is_empty():
			var a := TAU * i / _relic_rows.size()
			_relic_arriving.append(_place_crate.bind(_relic_rows, i, heart + Vector3(cos(a), 0.0, sin(a)) * RELIC_CRATE_M, relic_crates))


func _spot_pos(k: int) -> Vector3:
	return (_relic["pos"] as Vector3) + Basis(Vector3.UP, _relic["yaw"] as float) * _plan.spots[k]


func _read() -> int:
	return int((_state.finds.get("read", {}) as Dictionary).get(str(_relic["index"]), 0) as float)


func _found() -> bool:
	return (_state.finds.get("relics", {}) as Dictionary).has(str(_relic["index"]))


func _relic_seen() -> bool:
	return _relic_said or _found() or (_state.finds.get("read", {}) as Dictionary).has(str(_relic["index"]))


func _relic_entry() -> Dictionary:
	var shown := _relic_seen()
	var read := _read()
	var n := 0
	for k in Signals.SPOTS:
		n += (read >> k) & 1
	return {"signal": Signals.relic_at(_state, _system), "relic": true, "seen": shown, "pos": _relic["pos"],
			"text": _relic["name"] if shown else "Unknown signal", "progress": float(n) / Signals.SPOTS}


func _tick_relic() -> void:
	if _relic.is_empty():
		return
	if not _relic_rows.is_empty() and _record(relic_crates, _relic_rows):
		Signals.set_open(_state, _relic["index"] as int, _relic_rows)
	if not _relic_said and _from_him(_relic["pos"] as Vector3) <= SEEN_M + Signals.RELIC_REACH_M:
		_relic_said = true
		# Kept as read with no spot: its spots are shown from now on.
		(_state.finds.get_or_add("read", {}) as Dictionary).get_or_add(str(_relic["index"]), 0)
		seen.emit(Signals.relic_at(_state, _system))
	if _plan == null or not _relic_said:
		return
	for k in _plan.spots.size():
		if _read() & (1 << k) != 0 or _from_him(_spot_pos(k)) > SPOT_M:
			continue
		var last := Signals.read_spot(_state, _relic["index"] as int, k)
		if last:
			Signals.set_heart(_state, _relic["index"] as int, k)
			_open_relic()
		spot_read.emit(Signals.relic_at(_state, _system), k, last)


## The part only this relic has and goods, in crates by the spot he read last. Once: a relic is found once.
func _open_relic() -> void:
	var index := _relic["index"] as int
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(_state.galaxy.seed, SALT + 3), index))
	var rows := _share(RELIC_CR, _state.galaxy.get_system(_system).ring, RELIC_CRATES, rng)
	(rows[0] as Dictionary)[_relic["part"]] = 1.0
	Signals.set_open(_state, index, rows)
	_queue_relic_crates()
