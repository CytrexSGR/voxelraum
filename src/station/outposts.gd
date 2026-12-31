class_name Outposts
extends Node
## His outposts (docs/plan-sandbox-5-outposts.md): second stations of his own in other systems. `GameState.outposts`
## is the truth; this node keeps one live `Station` per record, in the tree only while he is in its system, and works
## the factories of the ones away with the clock of the world. `Main.station` stays the home station.
## The factions' simulation does not know outposts: they are not in `SystemContent.describe`, `entries_in` gives them
## in the same shape to whoever shows or steers to stations.

const PREFIX := "o"
## Metres from gates and the stations of others.
const CLEAR_M := 1500.0
## Metres between the outpost's hull and a rock.
const ROCK_CLEAR_M := 30.0
## Away outposts are worked in steps of this many seconds: a long gap equals many short ones.
const STEP_S := 1.0
const NAME_MAX := 32
const TRADE_REFUSAL := "Nobody trades here"

var main: Main
var _live: Dictionary = {}  # id -> Station


func setup(m: Main) -> void:
	main = m
	for rec in m.state.outposts:
		_spawn(rec)


## Stations outside the tree are not freed with the scene.
func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		for v: Variant in _live.values():
			if is_instance_valid(v) and not (v as Station).is_inside_tree():
				(v as Station).free()
		_live.clear()


func _physics_process(_delta: float) -> void:
	tick()


# --- records (static: a state is enough) -------------------------------------------------------

static func is_id(id: String) -> bool:
	return system_of(id) >= 0


## The system of an outpost id ("o<system>_<n>"), -1 for any other string.
static func system_of(id: String) -> int:
	if not id.begins_with(PREFIX):
		return -1
	var parts := id.substr(PREFIX.length()).split("_")
	if parts.size() != 2 or not parts[0].is_valid_int() or not parts[1].is_valid_int():
		return -1
	return parts[0].to_int()


static func all(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for rec in state.outposts:
		out.append(_entry_of(rec))
	return out


static func entries_in(state: GameState, system: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for rec in state.outposts:
		if (rec["system"] as int) == system:
			out.append(_entry_of(rec))
	return out


## The outpost in the shape of a `SystemContent` station entry, {} when there is none with this id.
static func entry(state: GameState, id: String) -> Dictionary:
	var rec := _record(state, id)
	return {} if rec.is_empty() else _entry_of(rec)


static func _entry_of(rec: Dictionary) -> Dictionary:
	var basis := _basis_from(rec.get("basis"))
	return {"id": rec["id"], "kind": NpcStation.Kind.OWN, "faction": "", "name": rec["name"],
			"pos": GridCodec.vec_from(rec.get("pos")), "yaw": basis.get_euler().y,
			"seed": hash(rec["id"]), "size": 0, "section": ""}


static func _record(state: GameState, id: String) -> Dictionary:
	for rec in state.outposts:
		if (rec["id"] as String) == id:
			return rec
	return {}


static func _basis_from(a: Variant) -> Basis:
	if a is Array and (a as Array).size() == 12:
		return GridCodec.xform_from(a).basis
	return Basis.IDENTITY


# --- live stations ---------------------------------------------------------------------------

## The live station of an outpost, in the tree or not; null when there is none.
func body(id: String) -> Station:
	var v: Variant = _live.get(id)
	return v as Station if v != null and is_instance_valid(v) else null


## The outpost of the system he is in, null when there is none.
func here() -> Station:
	for v: Variant in _live.values():
		if is_instance_valid(v) and (v as Station).is_inside_tree():
			return v as Station
	return null


func id_of(st: Station) -> String:
	for id: String in _live:
		if is_same(_live[id], st):
			return id
	return ""


## Puts the outpost of `system` into `space`, worked up to now.
func enter(system: int, space: Node) -> void:
	for rec in main.state.outposts:
		if (rec["system"] as int) != system:
			continue
		var st := body(rec["id"] as String)
		if st == null or st.get_parent() != null:
			continue
		_catch_up(rec, st, false)  # in the tree it runs by itself: the time before is not to be lost
		space.add_child(st)
		st.reset_physics_interpolation()
		main.track_lights(st)


## Takes every outpost out of the tree (the system it is in is being left) and writes it into the state.
func leave() -> void:
	for rec in main.state.outposts:
		var st := body(rec["id"] as String)
		if st == null or st.get_parent() == null:
			continue
		st.flush_meshing()
		_store(rec, st)
		var turrets := st.get_node_or_null(^"TurretSystem") as TurretSystem
		if turrets != null:
			turrets.beams.clear()
		st.get_parent().remove_child(st)


## Writes every outpost into the state (before a save and a jump).
func store_all() -> void:
	for rec in main.state.outposts:
		var st := body(rec["id"] as String)
		if st != null:
			_catch_up(rec, st)
			_store(rec, st)


func _store(rec: Dictionary, st: Station) -> void:
	if st.is_alive():
		rec["station"] = SaveGame.station_snapshot(st)


## The station of outpost `id` worked up to the world time of now, for who takes from or adds to its storage; null when
## there is none.
func worked(id: String) -> Station:
	var rec := _record(main.state, id)
	var st := body(id)
	if rec.is_empty() or st == null:
		return null
	_catch_up(rec, st)
	return st


## Works the outposts away up to now; the one in the tree runs by itself.
func tick() -> void:
	if main == null or main.state == null:
		return
	for rec in main.state.outposts:
		var st := body(rec["id"] as String)
		if st != null:
			_catch_up(rec, st)


## `Captains.tick` runs before this node in a frame, but not in every frame: an outpost is never worked past what a captain
## still has to load or unload there (`waits`), so one long step equals many small ones.
func _catch_up(rec: Dictionary, st: Station, waits := true) -> void:
	var now := main.state.world_time
	if waits and ShipCommands.refusal(main) == "":
		now = minf(now, Captains.holds_until(main.state, rec["id"] as String))
	if st.is_inside_tree():
		rec["t"] = main.state.world_time
		return
	var due := floori((now - (rec["t"] as float)) / STEP_S)
	if due <= 0:
		return
	rec["t"] = (rec["t"] as float) + due * STEP_S
	if not st.is_alive():
		return
	for i in due:
		st.tick_factory(STEP_S)
		st.workshop.tick(STEP_S)


func _spawn(rec: Dictionary) -> Station:
	var id := rec["id"] as String
	var r := SaveGame.station_record(rec.get("station", {}) as Dictionary)
	if r.is_empty():
		push_warning("Outposts: cannot read " + id)   # the record stays: nothing of it is thrown away
		return null
	var st := Station.new()
	st.name = "Outpost_" + id
	st.free_build = main.state.creative
	SaveGame.apply_station(st, r)
	st.keep_design(r["design"] as Dictionary)
	_adopt(id, st)
	return st


## The fittings of a station of his own, as the home gets them from `Main`.
func _adopt(id: String, st: Station) -> void:
	_live[id] = st
	main._dress(st)
	st.set_rig_field(main.state.galaxy.get_system(system_of(id)))
	var turrets := TurretSystem.new()
	turrets.name = "TurretSystem"
	turrets.owner_body = st
	turrets.team = st.team
	st.add_child(turrets)
	st.destroyed.connect(_on_destroyed.bind(id), CONNECT_DEFERRED)
	st.workshop.notice.connect(_on_workshop.bind(id))


func _on_workshop(text: String, id: String) -> void:
	main.events.notify.emit("%s: %s" % [_record(main.state, id).get("name", "Outpost"), text], WorldEvents.Level.INFO, "")


# --- founding, renaming, taking down ---------------------------------------------------------

## Why no outpost can be founded at `pos` in `system` with this design ("" = it can).
func found_refusal(system: int, pos: Vector3, blueprint: Dictionary) -> String:
	var why := ShipCommands.refusal(main)
	if why != "":
		return why
	var state := main.state
	if system < 0 or system >= state.galaxy.systems.size():
		return "No such system"
	if system == state.galaxy.home_id:
		return "Your home station is in this system"
	if not entries_in(state, system).is_empty():
		return "You have an outpost in this system"
	var info := state.galaxy.get_system(system)
	if info.faction != "" and state.standing(info.faction) == GameState.Standing.HOSTILE:
		return "The owners of this system are hostile"
	var grid := blueprint.get("grid") as VoxelGrid
	if grid == null or grid.first_of(Blocks.CORE) < 0:
		return "The design has no core"
	var radius := Vector3(grid.sx, grid.sy, grid.sz).length() * 0.5 * (blueprint.get("voxel_size", 1.0) as float)
	if pos.length() + radius > Tuning.g().system_hard_bound:
		return "Outside the system"
	if FactionSites.in_the_way(state, system, pos, radius):
		return "A building site is in the way"
	if Signals.in_the_way(state, system, pos, radius):
		return "Something old is in the way"
	var def := SystemContent.describe(info, state.galaxy)
	for e: Dictionary in def.gates:
		if pos.distance_to(e["pos"] as Vector3) < CLEAR_M:
			return "Too close to a gate"
	for e: Dictionary in def.stations:
		if pos.distance_to(e["pos"] as Vector3) < CLEAR_M:
			return "Too close to a station"
	for e: Dictionary in def.rocks:
		if pos.distance_to(e["pos"] as Vector3) < radius + (e["radius"] as float) + ROCK_CLEAR_M:
			return "Too close to a rock"
	return ""


## Founds an outpost with the design `blueprint` ({"grid", "voxel_size"}), its storage empty. Returns [id, ""] or
## ["", reason]. It takes neither the kit nor goods: the caller does.
func found(system: int, pos: Vector3, basis: Basis, blueprint: Dictionary, title: String) -> Array:
	var why := found_refusal(system, pos, blueprint)
	if why != "":
		return ["", why]
	var state := main.state
	state.outpost_seq += 1
	var id := "%s%d_%d" % [PREFIX, system, state.outpost_seq]
	var st := Station.new()
	st.name = "Outpost_" + id
	st.free_build = state.creative
	st.transform = Transform3D(basis.orthonormalized(), pos)
	st.setup_station({"grid": (blueprint["grid"] as VoxelGrid).copy(), "voxel_size": blueprint.get("voxel_size", 1.0)})
	for item: String in st.storage:
		st.storage[item] = 0.0   # the start stock belongs to the home of a new game
	st.keep_design()
	var rec := {"id": id, "system": system, "name": _clean(title, "Outpost"), "pos": GridCodec.vec_out(pos),
			"basis": GridCodec.xform_to_array(Transform3D(st.transform.basis, Vector3.ZERO)),
			"station": SaveGame.station_snapshot(st), "founded": state.world_time, "t": state.world_time}
	state.outposts.append(rec)
	_adopt(id, st)
	_enter_if_here(system)
	return [id, ""]


func _enter_if_here(system: int) -> void:
	if system == main.state.current_system and main.system != main.home_root and main.system.is_inside_tree():
		enter(system, main.system)


func rename(id: String, title: String) -> String:
	var rec := _record(main.state, id)
	if rec.is_empty():
		return "No such outpost"
	var clean := _clean(title, "")
	if clean == "":
		return "Give it a name"
	rec["name"] = clean
	return ""


static func _clean(title: String, fallback: String) -> String:
	var t := title.strip_edges().left(NAME_MAX)
	return fallback if t == "" else t


## Takes an outpost down, in two steps so that nothing is lost: while blocks beyond the core stand, they become
## goods in its storage (with the parts fitted to them) and the reason says so; once the storage is empty, the
## outpost goes. "" when it is gone: the caller gives the kit back.
func take_down(id: String) -> String:
	var rec := _record(main.state, id)
	var st := body(id)
	if rec.is_empty() or st == null:
		return "No such outpost"
	if not Hangar.lying_at(main.state, id).is_empty():
		return "Your ships lie there: bring them away first"
	_catch_up(rec, st)
	if not st.workshop.jobs.is_empty():
		return "Its workshop is still at work"
	if not st.free_build and _has_blocks(st.grid):
		_strip(rec, st)
		return "Its blocks are in its storage now: empty it, then take it down"
	var stock := SaveGame.station_snapshot(st)["storage"] as Dictionary
	for item: String in stock:
		if (stock[item] as float) > 0.001:
			return "Empty its storage first"
	_remove(id)
	st.queue_free()
	return ""


static func _core_cells(g: VoxelGrid) -> Dictionary:
	var out := {}
	var at := g.first_of(Blocks.CORE)
	if at < 0:
		return out
	var c := g.coords(at)
	out[c] = true
	var anchor := Modules.find_anchor(g, c)
	if anchor != Modules.NONE:
		for m in Modules.module_cells(g, anchor):
			out[m] = true
	return out


static func _has_blocks(g: VoxelGrid) -> bool:
	return g.count > _core_cells(g).size()


## What the blocks of `g` but its core give back, as removing them in build mode would: a block its cost, a module
## the share still there, a fitted part itself.
static func block_goods(g: VoxelGrid) -> Dictionary:
	var out: Dictionary = {}
	var keep := _core_cells(g)
	var seen := {}
	for i in g.cells.size():
		var id := g.cells[i]
		if id == 0:
			continue
		var c := g.coords(i)
		if keep.has(c) or seen.has(c):
			continue
		var share := 1.0
		var priced := id
		var anchor := Modules.find_anchor(g, c)
		if anchor != Modules.NONE:
			priced = g.get_at(anchor.x, anchor.y, anchor.z)
			share = Modules.intact_fraction(g, anchor)
			for m in Modules.module_cells(g, anchor):
				seen[m] = true
		elif Modules.is_filler(id):
			continue
		var cost := Economy.cost_of(priced)
		for item: String in cost:
			out[item] = (out.get(item, 0.0) as float) + (cost[item] as float) * share
	for c: Vector3i in g.items:
		var part := g.items[c] as String
		out[part] = (out.get(part, 0.0) as float) + 1.0
	return out


## Replaces the station by one that is only its core, the worth of the rest in its storage.
func _strip(rec: Dictionary, st: Station) -> void:
	var snap := SaveGame.station_snapshot(st)
	var stock := snap["storage"] as Dictionary
	var goods := block_goods(st.grid)
	for item: String in goods:
		stock[item] = (stock.get(item, 0.0) as float) + (goods[item] as float)
	var keep := _core_cells(st.grid)
	var bare := st.grid.copy()
	bare.items = {}
	for i in bare.cells.size():
		if bare.cells[i] != 0 and not keep.has(bare.coords(i)):
			bare.set_index(i, 0)
	snap["grid"] = GridCodec.encode(bare)
	snap.erase("design")
	rec["station"] = snap
	var id := rec["id"] as String
	var space := st.get_parent()
	if space != null:
		space.remove_child(st)
	_live.erase(id)
	st.queue_free()
	_spawn(rec)
	_enter_if_here(rec["system"] as int)


func _remove(id: String) -> void:
	main.state.outposts.erase(_record(main.state, id))
	_live.erase(id)


## The core is gone: the outpost is lost. What it held drifts where it stood, ships lying there go home; the wreck
## stays until he leaves the system.
func _on_destroyed(id: String) -> void:
	var rec := _record(main.state, id)
	var st := body(id)
	if rec.is_empty() or st == null:
		return
	var title := rec["name"] as String
	if st.is_inside_tree():
		var stock := SaveGame.station_snapshot(st)["storage"] as Dictionary
		var load := {}
		for item: String in stock:
			if (stock[item] as float) > 0.0:
				load[item] = stock[item]
		if not load.is_empty():
			LootContainer.drop_many(st.get_parent(), st.com_world(), load)
	Hangar.send_home(main.state, id)
	var turrets := st.get_node_or_null(^"TurretSystem")
	if turrets != null:
		turrets.queue_free()
	_remove(id)
	if not st.is_inside_tree():
		st.queue_free()
	main.events.notify.emit("Outpost %s is lost" % title, WorldEvents.Level.DANGER, "")
