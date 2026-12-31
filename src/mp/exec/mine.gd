class_name MineExec
extends IntentExecutor
## `mine {rock = nearest known rock within 3 km, until_cargo = 0}`: fly to a hover point off the rock, switch to
## MINING mode (the `set_mode` command), aim at the nearest ore cell (the seat's aim profile adds its error) and fire
## until `until_cargo` units of ore are aboard or were mined since the start (beside the home station the hold empties into
## the storage all the time) (0 = until the hold is full). A rock that has no ore left is replaced by
## the nearest rock with ore within 1 km of it; none -> failed. Cell-level scan: the nearest ore cell is searched every
## 0.5 s (30 ticks), because a crude aim at the rock centre yields almost no ore (K10, docs/decisions.md).
## With `ore` (an ore item) only that ore is cut for and kept, the next rock is one that holds it and no own station
## unloads at (`unloads_at`), and the order is done when none is left.
## `rock` may also be a wreck (`Salvage`): it is cut until it holds nothing more or the goods hold is full, and
## `until_cargo` counts the units of goods got out of it.

const REACH_M := 3000.0
const NEXT_ROCK_M := 1000.0
const HOVER_EXTRA_M := 45.0
const ARRIVE_M := 25.0
const SCAN_TICKS := 30
## A target cell farther than this from the ship sends it back to the hover point.
const CELL_REACH_M := 150.0
## With another body in every beam for so many ticks the ship goes to a spot this far round the rock.
const BLOCKED_TICKS := 90
const ASIDE_RAD := 1.0


func validate(ctx: AutopilotCtx, args: Dictionary) -> CmdResult:
	if ctx.ship.lasers_local.size() == 0:
		return CmdResult.fail("refused", "This ship has no mining laser.")
	var only := block_of(args.get("ore", "") as String)
	if args.has("ore") and only == 0:
		return CmdResult.fail("invalid_args", "That is not an ore.")
	var wanted := {only: true} if only != 0 else {}
	if args.has("rock"):
		var r := ctx.body(args["rock"] as int)
		var salvage := Salvage.of(r)
		if salvage != null:
			if not Salvage.can_store(ctx.ship):
				return CmdResult.fail("refused", "Hold full.")
			if salvage.nearest_cell(r, ctx.ship.global_position) < 0:
				return CmdResult.fail("invalid_target", "That wreck holds nothing more.")
			return null
		if r == null or Sensors.kind_of(r) != "rock":
			return CmdResult.fail("invalid_target", "That body is not a rock or a wreck worth cutting.")
		if ore_cell(r, ctx.ship.global_position, wanted) < 0:
			return CmdResult.fail("invalid_target", "That rock holds no %s." % _ore_name(only))
		return null
	if _nearest_rock(ctx, ctx.ship.global_position, REACH_M, null, wanted) == null:
		return CmdResult.fail("invalid_target", "No rock with ore within 3 km.")
	return null


func start(ctx: AutopilotCtx, it: Intent) -> void:
	it.phase = "approach"
	var only := block_of(it.args.get("ore", "") as String)
	var wanted := {only: true} if only != 0 else {}
	var rock: VoxelBody
	if it.args.has("rock"):
		rock = ctx.body(it.args["rock"] as int)
	else:
		rock = _nearest_rock(ctx, ctx.ship.global_position, REACH_M, null, wanted)
	# Ore a friendly trader buys is mined first, so "mine, then go_sell ore" ends with an empty hold.
	it.scratch["wanted"] = wanted if only != 0 else _wanted_blocks(ctx)
	it.scratch["only"] = only
	ctx.ship.only_ore = only
	_set_rock(it, rock)
	it.scratch["scan"] = 0
	it.scratch["taken0"] = ctx.ship.ore_taken
	if Salvage.of(rock) != null:
		it.scratch["salvage"] = Salvage.of(rock)
		it.scratch["taken0"] = ctx.ship.salvage_taken
	it.progress = 0.0


func tick(ctx: AutopilotCtx, it: Intent, delta: float) -> void:
	var s := ctx.ship
	if it.scratch.has("salvage"):
		var got := s.salvage_taken - (it.scratch["taken0"] as float)
		var goal_units := it.args.get("until_cargo", 0.0) as float
		var wreck := FirePolicy.live(it.scratch.get("rock", null))
		if goal_units > 0.0 and got >= goal_units - 0.001:
			_finish(s, it, "Salvaged %.0f units." % got)
		elif not Salvage.can_store(s):
			_finish(s, it, "Hold full: salvaged %.0f units." % got)
		elif wreck == null or not wreck.is_inside_tree() or wreck.is_queued_for_deletion():
			_finish(s, it, "The wreck is gone: salvaged %.0f units." % got)
		else:
			_work(ctx, it, wreck, delta)
		return
	var ore := maxf(ore_units(s), s.ore_taken - (it.scratch["taken0"] as float))
	var want := it.args.get("until_cargo", 0.0) as float
	var only := it.scratch.get("only", 0) as int
	if s.ore_cap <= 0.0:
		_finish(s, it, "No ore hold: the ship needs a cargo bay.")
		return
	var full := s.ore_room() < 1.0 - 0.001
	if want > 0.0 and ore >= want - 0.001:
		_finish(s, it, "Mined %.0f ore." % ore)
		return
	if full:
		var aboard := "%.0f %s" % [s.cargo.get(only, 0.0), _ore_name(only)] if only != 0 else "%.0f ore" % ore
		_finish(s, it, "Hold full: %s aboard." % aboard)
		return
	var goal := want if want > 0.0 else s.ore_cap
	it.progress = clampf(ore / goal, 0.0, 1.0) if goal > 0.0 else 0.0
	var rock := FirePolicy.live(it.scratch.get("rock", null))
	if rock == null or not is_instance_valid(rock) or not rock.is_inside_tree() or rock.is_queued_for_deletion():
		_next_rock(ctx, it)
		rock = FirePolicy.live(it.scratch.get("rock", null))
		if rock == null:
			return
	_work(ctx, it, rock, delta)


func stop(ctx: AutopilotCtx, it: Intent) -> void:
	ctx.ship.only_ore = 0
	super(ctx, it)


## The ore block of the ore item `item`, 0 when it is none.
static func block_of(item: String) -> int:
	return Economy.ORE_BLOCK.get(item, 0) as int


static func _ore_name(block: int) -> String:
	return Economy.item_name(Economy.ORE_ITEM[block] as String) if block != 0 else "ore"


## True when `rock` sits so close to an own station of this system that a ship mining it is unloaded: the ore would go
## into its storage as it is mined and there would be nothing to sell.
static func unloads_at(m: Main, ship: Ship, rock: VoxelBody) -> bool:
	for own in _own_stations(m):
		if own.com_world().distance_to(rock.com_world()) <= own.dock_range(ship) + _radius(rock) + ARRIVE_M:
			return true
	return false


static func _own_stations(m: Main) -> Array[Station]:
	var out: Array[Station] = []
	for own: Station in [m.station, m.outposts.here() if m.outposts != null else null]:
		if own != null and is_instance_valid(own) and own.is_inside_tree():
			out.append(own)
	return out


## The hover point, moved to the far side of the rock when an own station would unload the ship there.
static func _clear_of_docks(m: Main, ship: Ship, rock: VoxelBody, hover: Vector3) -> Vector3:
	var c := rock.com_world()
	for own in _own_stations(m):
		if hover.distance_to(own.com_world()) <= own.dock_range(ship) + ARRIVE_M:
			return c + (c - own.com_world()).normalized() * (_radius(rock) + HOVER_EXTRA_M)
	return hover


## Fly to the hover point off `rock` (or the wreck), then cut at the nearest cell worth it.
func _work(ctx: AutopilotCtx, it: Intent, rock: VoxelBody, delta: float) -> void:
	var s := ctx.ship
	var salvage := it.scratch.get("salvage") as Salvage
	FirePolicy.ensure_mode(ctx, "mining")
	var pos := s.global_position
	var hover := rock.com_world() + it.scratch["aside"] as Vector3 if it.scratch.has("aside") else _hover_point(rock, pos)
	if it.scratch.get("only", 0) as int != 0:
		hover = _clear_of_docks(ctx.main, s, rock, hover)
	var working := it.phase == "mining"
	if not working:
		it.goal_dist_m = pos.distance_to(hover)
		if ctx.steer.wedges != it.scratch.get("wedges", 0) as int:
			it.scratch["wedges"] = ctx.steer.wedges   # it hung on something: from another side
			it.scratch["aside"] = _aside(s, hover - rock.com_world())
		ctx.fly_past(hover, AutopilotCtx.CRUISE_MPS, true, [rock])
		FirePolicy.cease(s)
		if it.goal_dist_m < ARRIVE_M:
			it.phase = "mining"
			it.scratch["scan"] = 0
			it.scratch.erase("aside")
		return
	if _blocked(s, it, rock):
		it.scratch["aside"] = _aside(s, hover - rock.com_world())
		it.phase = "approach"
		return
	# Working: hold, face the nearest ore cell, fire once the mining mode is up.
	var scan := it.scratch["scan"] as int
	if scan <= 0:
		it.scratch["scan"] = SCAN_TICKS
		var cell := salvage.nearest_cell(rock, pos) if salvage != null else _pick_cell(ctx, it, rock, pos)
		it.scratch["cell"] = cell
		if cell < 0 and salvage != null:
			_finish(s, it, "Wreck stripped: salvaged %.0f units." % (s.salvage_taken - (it.scratch["taken0"] as float)))
			return
		if cell < 0:
			if it.phase == "approach":
				return   # _pick_cell moved on to a rock with the wanted ore
			_next_rock(ctx, it)
			return
	else:
		it.scratch["scan"] = scan - 1
	var cell_i := it.scratch.get("cell", -1) as int
	if cell_i < 0 or rock.grid.cells[cell_i] == 0:
		it.scratch["scan"] = 0   # the cell is gone: look again next tick
		FirePolicy.cease(s)
		Steer.hold(s)
		return
	var tp := rock.cell_world(cell_i)
	it.goal_dist_m = 0.0
	if pos.distance_to(tp) > CELL_REACH_M and pos.distance_to(hover) > ARRIVE_M * 2.0:
		it.phase = "approach"
		return
	Steer.hold(s)
	var aim := ctx.aim.aim_at(pos, tp, delta)
	Steer.face(s, aim)
	s.aim_point = aim
	s.cmd_fire = s.mode == Ship.Mode.MINING and s.mode_timer <= 0.0 and s.alive
	s.cmd_fire_secondary = false


## The spot `off` (from the rock's middle), moved round the rock.
static func _aside(s: Ship, off: Vector3) -> Vector3:
	return off.rotated(s.global_transform.basis.y.normalized(), ASIDE_RAD)


## True once all beams have ended on something else than `rock` for `BLOCKED_TICKS`: another ship hangs in the way.
static func _blocked(s: Ship, it: Intent, rock: VoxelBody) -> bool:
	var other := s.cmd_fire and not s.beams.is_empty()
	for b in s.beams:
		if not (b["hit"] as bool) or b.get("target") == rock:
			other = false
	var n := (it.scratch.get("blocked", 0) as int) + 1 if other else 0
	it.scratch["blocked"] = 0 if n >= BLOCKED_TICKS else n
	return n >= BLOCKED_TICKS


func _finish(s: Ship, it: Intent, why: String) -> void:
	it.progress = 1.0
	it.reason = why
	it.state = Intent.State.DONE
	FirePolicy.cease(s)


func _set_rock(it: Intent, rock: VoxelBody) -> void:
	it.scratch["rock"] = rock
	# The ore cells of the rock, scanned once: the 0.5 s look for the nearest one then walks this list, not the grid.
	it.scratch["ore_idx"] = ore_indices(rock) if rock != null else PackedInt32Array()
	it.scratch["rock_pos"] = rock.com_world() if rock != null else Vector3.ZERO
	it.scratch["cell"] = -1


## The rock ran out (or is gone): the nearest rock with ore within 1 km of where it was, else the intent fails.
func _next_rock(ctx: AutopilotCtx, it: Intent) -> void:
	var old := FirePolicy.live(it.scratch.get("rock", null))
	if old != null and is_instance_valid(old) and old.is_inside_tree():
		it.scratch["rock_pos"] = old.com_world()
	var from := it.scratch["rock_pos"] as Vector3
	var wanted := it.scratch.get("wanted", {}) as Dictionary
	var only := it.scratch.get("only", 0) as int
	var next := _nearest_rock(ctx, from, NEXT_ROCK_M, old, wanted, only != 0)
	if only != 0:
		if next == null:
			_finish(ctx.ship, it, "No more %s here: %.0f aboard." % [_ore_name(only), ctx.ship.cargo.get(only, 0.0)])
			return
	elif next == null:
		next = _nearest_rock(ctx, from, NEXT_ROCK_M, old)
	if next == null:
		it.state = Intent.State.FAILED
		it.reason = "No more rock with ore within 1 km."
		FirePolicy.cease(ctx.ship)
		return
	_set_rock(it, next)
	it.phase = "approach"


## The nearest rock (by sensors) with ore within `max_m` of `from`, skipping `skip`.
## `wanted` (ore block ids as keys) limits the search to rocks that hold one of those ores; empty = any ore.
## `keep_clear` leaves out rocks an own station unloads at (`unloads_at`).
static func _nearest_rock(ctx: AutopilotCtx, from: Vector3, max_m: float, skip: VoxelBody, wanted: Dictionary = {}, keep_clear := false) -> VoxelBody:
	var best: VoxelBody = null
	var best_d := INF
	for r in Sensors.rocks(ctx.ship):
		if r == skip or (keep_clear and unloads_at(ctx.main, ctx.ship, r)):
			continue
		var d := Sensors.pos_of(r).distance_to(from)
		if d > max_m or d >= best_d:
			continue
		if ore_cell(r, from, wanted) >= 0:
			best = r
			best_d = d
	return best


## The cell to mine next: the nearest cell of an ore the trader buys; when this rock has none, a neighbouring rock
## with such ore (the intent switches to it, -1 is returned); only when there is none anywhere near, any ore here.
func _pick_cell(ctx: AutopilotCtx, it: Intent, rock: VoxelBody, pos: Vector3) -> int:
	var idx := it.scratch.get("ore_idx", PackedInt32Array()) as PackedInt32Array
	var wanted := it.scratch.get("wanted", {}) as Dictionary
	if wanted.is_empty():
		return ore_cell(rock, pos, {}, idx)
	var cell := ore_cell(rock, pos, wanted, idx)
	if cell >= 0 or it.scratch.get("only", 0) as int != 0:
		return cell
	var other := _nearest_rock(ctx, rock.com_world(), NEXT_ROCK_M, rock, wanted)
	if other != null:
		_set_rock(it, other)
		it.phase = "approach"
		return -1
	return ore_cell(rock, pos, {}, idx)


## Ore block ids the nearest trade station (friendly NPC station that does not refuse docking and buys some ore)
## takes; empty when there is none. `go_sell ore` goes to a station that buys the most of what is aboard, so a hold
## filled with exactly these ores is sold in one stop.
static func _wanted_blocks(ctx: AutopilotCtx) -> Dictionary:
	var best: NpcStation = null
	var best_d := INF
	var from := ctx.ship.global_position
	for b in Sensors.stations_in_system(ctx.ship):
		var ns := b as NpcStation
		if ns == null or ns.kind == NpcStation.Kind.WRECK or ns.entry.is_empty():
			continue
		if Sensors.is_hostile(ctx.ship, ns) or Trade.refusal(ctx.main.state, ns.entry) != "":
			continue
		var d := from.distance_to(ns.global_position)
		if d < best_d and not _ores_of(ctx.main.state, ns).is_empty():
			best_d = d
			best = ns
	return _ores_of(ctx.main.state, best) if best != null else {}


static func _ores_of(state: GameState, ns: NpcStation) -> Dictionary:
	var out := {}
	var trades := Market.trades(ns.entry, state)
	for block: int in Economy.ORE_ITEM:
		if trades.has(Economy.ORE_ITEM[block] as String):
			out[block] = true
	return out


## Hover point off the rock: on the ship's side, rock radius plus 45 m from the centre (inside beam range).
static func _hover_point(rock: VoxelBody, pos: Vector3) -> Vector3:
	var c := rock.com_world()
	var d := pos - c
	d = d.normalized() if d.length_squared() > 1e-6 else Vector3.BACK
	return c + d * (_radius(rock) + HOVER_EXTRA_M)


static func _radius(rock: VoxelBody) -> float:
	if rock.grid == null:
		return 0.0
	return float(maxi(rock.grid.sx, maxi(rock.grid.sy, rock.grid.sz))) * rock.voxel_size * 0.5


## Indices of all ore cells of `b`.
static func ore_indices(b: VoxelBody) -> PackedInt32Array:
	var out := PackedInt32Array()
	if b.grid == null:
		return out
	var cells := b.grid.cells
	for i in cells.size():
		if Blocks.is_ore(cells[i]):
			out.append(i)
	return out


## Index of the ore cell of `b` nearest to `from`, -1 when none is left. `wanted` (block ids as keys) restricts it to
## those ores; `idx` (from `ore_indices`) is a precomputed list of candidate cells, empty = scan the whole grid.
static func ore_cell(b: VoxelBody, from: Vector3, wanted: Dictionary = {}, idx: PackedInt32Array = PackedInt32Array()) -> int:
	if b.grid == null:
		return -1
	var cells := b.grid.cells
	var best := INF
	var bi := -1
	var any := wanted.is_empty()
	if idx.is_empty():
		idx = ore_indices(b)
	for i in idx:
		var id := cells[i]
		if not Blocks.is_ore(id) or (not any and not wanted.has(int(id))):
			continue
		var d := b.cell_world(i).distance_squared_to(from)
		if d < best:
			best = d
			bi = i
	return bi


## Ore units in the hold (mined ore only, goods excluded).
static func ore_units(s: Ship) -> float:
	var n := 0.0
	for k: Variant in s.cargo:
		n += s.cargo[k] as float
	return n
