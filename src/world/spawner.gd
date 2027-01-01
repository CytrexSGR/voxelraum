class_name Spawner
extends Node
## Creative mode's spawn menu, the world side (docs/plan-creative.md, "Spawn menu"): what appears and where, without
## any UI. Everything lives under the current system's node, is not saved, and goes on a jump or `remove_all`.
## Ships fight with `NpcPilot`'s battle mode, armed like the inspector arena's (`ArenaFight`).

enum Side { HOSTILE, FRIENDLY, TARGET }

## Spawned ships alive at once (frame rate).
## From here on the panel says that the game may stutter; no limit (measured 2026-12-22: 60 fighting ships are at the 60 Hz budget).
const MANY_SHIPS := 40
## Things appear this far in front of the camera, plus their own radius.
const AHEAD_M := 250.0
const FREE_GAP_M := 5.0
## `hull` of `spawn_ships`: a class id, this, or the path of a saved ship blueprint.
const MY_SHIP := "my_ship"
## Block size of a blueprint file that does not name one.
const SHIP_VOXEL_M := 0.5
const ROCK_RADII: Array[int] = [5, 10, 20]
## Ore block id -> share of the rock's cells.
const ORES := {Blocks.IRON: 0.2, Blocks.CRYSTAL: 0.12, Blocks.TITANIUM_ORE: 0.15, Blocks.IRIDIUM_ORE: 0.1}
const CRATE_UNITS := 50.0
const CRATE_RADIUS_M := 3.0
## "Fill storage" when the storage has no limit.
const FILL_UNITS := 10000.0
## Meta of everything spawned and of what came off it (debris, drones).
const TAG := "spawned"

var main: Main
var god_ship := false
var god_station := false
var attacks_on := false

# Untyped on purpose: a freed entry must never meet a typed variable.
var _stations: Array = []
var _rocks: Array = []
var _crates: Array = []
var _seed := 0
## Ships still to appear, one per frame and not before their hull is built on a worker: {"prep": ShipPrep, "spawn":
## Callable taking its blueprint}. A cruiser is most of a second of work, ten at once would freeze the picture.
var _queue: Array[Dictionary] = []
## The bodies whose `invulnerable` this node set (and therefore takes back).
var _shielded_ship: Variant = null
var _shielded_station: Variant = null


func _ready() -> void:
	main.events.system_left.connect(_on_system_left)
	VoxelBody.debris_parent.child_entered_tree.connect(_on_debris)


func _physics_process(_delta: float) -> void:
	_prune()
	_shielded_ship = _shield(_shielded_ship, main.player if god_ship and is_instance_valid(main.player) else null)
	_shielded_station = _shield(_shielded_station, main.station if god_station and is_instance_valid(main.station) else null)
	for d: Node in get_tree().get_nodes_in_group(Drone.GROUP):
		var carrier: Variant = (d as Drone).carrier
		if is_instance_valid(carrier) and (carrier as Node).has_meta(TAG):
			d.set_meta(TAG, true)


func _process(_delta: float) -> void:
	if not _queue.is_empty() and (_queue[0]["prep"] as ShipPrep).ready():
		var next: Dictionary = _queue.pop_front()
		(next["spawn"] as Callable).call((next["prep"] as ShipPrep).take()[0])


# --- what is there -------------------------------------------------------------------------------

## Spawned ships that still exist, dead hulks included.
func ships() -> Array[Ship]:
	var out: Array[Ship] = []
	for v: Variant in main.system.spawned:
		if is_instance_valid(v) and not (v as Node).is_queued_for_deletion():
			out.append(v as Ship)
	return out


func alive_count() -> int:
	var n := 0
	for s in ships():
		if s.alive:
			n += 1
	return n


func stations() -> Array:
	return _stations.filter(func(v: Variant) -> bool: return is_instance_valid(v))


func rocks() -> Array:
	return _rocks.filter(func(v: Variant) -> bool: return is_instance_valid(v))


func crates() -> Array:
	return _crates.filter(func(v: Variant) -> bool: return is_instance_valid(v))


## {"id", "name"} of every hull `spawn_ships` takes: the classes, the player's ship, his saved ship blueprints.
func hulls() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for d in ShipClasses.all():
		out.append({"id": d.id, "name": d.display_name})
	out.append({"id": MY_SHIP, "name": "Copy of my ship"})
	for e in BlueprintStore.list():
		if e["example"] as bool or e.has("faction"):
			continue
		var clip := BlueprintStore.load_clip(e["path"] as String)
		if clip != null and clip.is_ship():
			out.append({"id": e["path"], "name": e["name"]})
	return out


# --- spawning ------------------------------------------------------------------------------------

## `count` ships of `hull` in `faction`'s colours, one per frame as soon as their hull is built. Returns how many come (0: a
## blueprint that cannot fly).
func spawn_ships(hull: String, faction: String, side: int, count: int) -> int:
	_seed += 1
	var own := hull == MY_SHIP or hull.ends_with(BlueprintStore.EXT)
	var bp := own_blueprint(hull) if own else {}
	if own and bp.is_empty():
		return 0
	var team := Teams.PLAYER if side == Side.FRIENDLY else Teams.PIRATES
	var cam := _camera()
	# Hostiles and targets face the player, friends look where he looks.
	var basis := Basis.looking_at(-cam.global_basis.z if side == Side.FRIENDLY else cam.global_basis.z, cam.global_basis.y)
	var kit := Fleet.kit_of(faction, team)
	var layers := FactionKits.get_kit(kit).role_layer()
	var design_seed := _seed
	Fleet.warm_up()
	var prep := ShipPrep.start(func() -> Array[Dictionary]:
		var design := bp if own else Fleet.blueprint(hull, faction, design_seed)
		ShipPrep.hull(design, kit, layers)
		return [design])
	for i in count:
		_queue.append({"prep": prep, "spawn": _spawn_one.bind(faction, side, own, team, basis, _seed * 100 + i)})
	return count


func _spawn_one(bp: Dictionary, faction: String, side: int, own: bool, team: int, basis: Basis, seed_value: int) -> void:
	var grid: VoxelGrid = bp["grid"]
	var each := bp.duplicate()
	each["grid"] = grid.copy()
	var spot := free_spot(_radius(grid, bp["voxel_size"] as float))
	var s := Fleet.spawn(main.system, each, team, faction, Transform3D(basis, spot))
	_centre_on(s, spot)
	# Red on the HUD goes by the pirates' name, whatever the team: a friendly pirate hull drops it.
	if side == Side.FRIENDLY and faction == "pirates":
		s.faction_id = ""
	s.set_meta(TAG, true)
	main.system.spawned.append(s)
	main.track_lights(s)
	s.died.connect(_on_ship_died.bind(s))
	_arm(s, side, own, seed_value)


func spawn_station(kind: int, faction: String) -> NpcStation:
	var f := "pirates" if kind == NpcStation.Kind.NEST else faction
	_seed += 1
	var grid := StationComposer.compose(kind, f, _seed, 0)
	var spot := free_spot(_radius(grid, 1.0))
	var st := NpcStation.new()
	main.system.add_child(st)
	st.state = main.state
	st.events = main.events
	# Not "s...": that prefix is a place of the galaxy to `Trade`. World time keeps a scanned wreck's id unique in the save.
	var id := "creative_%d_%d" % [int(main.state.world_time), _seed]
	st.setup_npc({"id": id, "kind": kind, "faction": f, "pos": spot, "yaw": 0.0, "seed": _seed, "size": 0}, grid)
	_centre_on(st, spot)
	st.set_meta(TAG, true)
	_stations.append(st)
	main.system.npc_stations().append(st)
	main.track_lights(st)
	return st


## A static rock with `ore` (a key of `ORES`), `size` 0 small, 1 medium, 2 large.
func spawn_rock(ore: int, size: int) -> VoxelBody:
	_seed += 1
	var grid := AsteroidGen.make_with(ROCK_RADII[clampi(size, 0, 2)], _seed, {ore: ORES[ore]})
	var spot := free_spot(_radius(grid, 1.0))
	var rock := VoxelBody.new()
	main.system.add_child(rock)
	rock.position = spot
	rock.setup(grid, 1.0, true)
	_centre_on(rock, spot)
	rock.set_meta(TAG, true)
	_rocks.append(rock)
	main.system.rocks.append(rock)
	return rock


func spawn_crate(item: String) -> LootContainer:
	var c := LootContainer.drop(main.system, free_spot(CRATE_RADIUS_M), item, CRATE_UNITS)
	_crates.append(c)
	return c


## The centre for a thing of `radius`: `AHEAD_M` plus that in front of the camera, stepped aside (rings in the view
## plane) until it touches no other body.
func free_spot(radius: float) -> Vector3:
	var cam := _camera()
	var base := cam.global_position - cam.global_basis.z * (AHEAD_M + radius)
	var taken := _balls()
	var step := maxf(radius, 10.0)
	for ring in 60:
		var around := maxi(ring * 6, 1)
		for k in around:
			var a := TAU * k / around
			var at := base + (cam.global_basis.x * cos(a) + cam.global_basis.y * sin(a)) * (ring * step)
			if taken.all(func(b: Array) -> bool: return at.distance_to(b[0] as Vector3) >= radius + (b[1] as float) + FREE_GAP_M):
				return at
	return base


## [centre, radius] of everything a new thing must stay out of.
func _balls() -> Array[Array]:
	var bodies: Array[Node] = main.system.get_children()
	bodies.append_array([main.station, main.player])
	var out: Array[Array] = []
	for n: Node in bodies:
		var b := n as VoxelBody
		if b != null and b.grid != null and b.is_inside_tree() and not b.is_queued_for_deletion():
			var size := Vector3(b.grid.sx, b.grid.sy, b.grid.sz) * b.voxel_size
			out.append([b.global_transform * (b.origin_offset + size * 0.5), size.length() * 0.5])
		elif n is LootContainer:
			out.append([(n as LootContainer).global_position, CRATE_RADIUS_M])
	return out


static func _radius(grid: VoxelGrid, voxel: float) -> float:
	return Vector3(grid.sx, grid.sy, grid.sz).length() * voxel * 0.5


## Moves a fresh body (its origin is its centre of mass) so that the middle of its grid sits on `spot`.
func _centre_on(b: VoxelBody, spot: Vector3) -> void:
	var middle := b.origin_offset + Vector3(b.grid.sx, b.grid.sy, b.grid.sz) * b.voxel_size * 0.5
	b.global_position = spot - b.global_basis * middle
	b.reset_physics_interpolation()


func _camera() -> Camera3D:
	var cam := main.get_viewport().get_camera_3d()
	return cam if cam != null else main.cam


## The player's ship as designed, or a saved blueprint, as a ship blueprint; {} when it cannot fly as one.
func own_blueprint(hull: String) -> Dictionary:
	var grid: VoxelGrid = null
	var voxel := SHIP_VOXEL_M
	var skin := {}
	if hull == MY_SHIP:
		var p := main.player
		voxel = p.voxel_size
		grid = (p.design if p.design != null else p.grid).copy()
		skin = HullSkin.record(p)
	else:
		var clip := BlueprintStore.load_clip(hull)
		if clip == null:
			return {}
		grid = clip.mesh_grid()
		if clip.voxel_size > 0.0:
			voxel = clip.voxel_size
	var core := grid.first_of(Blocks.CORE)
	if core < 0:
		core = _add_core(grid)
	if core < 0:
		return {}
	var cls := ShipClasses.classify(grid.sz * voxel)
	var bp := {"grid": grid, "voxel_size": voxel, "own_design": true, "cockpit": Vector3(grid.coords(core)) + Vector3(0.5, 0.5, 0.5),
		"class": cls.id if cls != null else ""}
	bp.merge(skin)
	return bp


## Blueprints carry no core: the plain hull cells nearest the centre of mass become one. -1 without plain hull.
static func _add_core(grid: VoxelGrid) -> int:
	const PLAIN: Array[int] = [Blocks.HULL, Blocks.ARMOR, Blocks.P_HULL, Blocks.P_ARMOR, Blocks.ACCENT, Blocks.ARMOR_T]
	var com := grid.com()
	var cells: Array[int] = []
	for i in grid.cells.size():
		if PLAIN.has(grid.cells[i]):
			cells.append(i)
	cells.sort_custom(func(a: int, b: int) -> bool:
		return Vector3(grid.coords(a)).distance_squared_to(com) < Vector3(grid.coords(b)).distance_squared_to(com))
	for i in mini(cells.size(), 4):
		grid.set_index(cells[i], Blocks.CORE)
	return cells[0] if not cells.is_empty() else -1


func _arm(s: Ship, side: int, own_hull: bool, seed_value: int) -> void:
	s.can_sleep = false
	s.mode = Ship.Mode.COMBAT
	if side == Side.TARGET:
		# Nothing that flies it or shoots for it, and no physics that could push it away.
		for part: Node in [s.get_node_or_null("TurretSystem"), HangarSystem.of(s)]:
			if part != null:
				s.remove_child(part)
				part.queue_free()
		s.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
		s.freeze = true
	else:
		var pilot := NpcPilot.new()
		pilot.name = "NpcPilot"
		s.add_child(pilot)
		pilot.setup(s, NpcPilot.Mode.PATROL, main.system, seed_value)
		pilot.join_battle(NpcPilot.Mode.ASSAULT, null)
	if own_hull:
		# The player's design is as strong as the player's ship (after `join_battle`, which sets the NPC gun scale).
		s.toughness = 1.0
		s.shield_scale = 1.0
		s.dmg_scale = 1.0
		if s.shield != null:
			s.shield.rescan()


## Burst and bang only: no `Main._on_ship_died`, which counts a kill and ejects a crew shuttle.
func _on_ship_died(s: Ship) -> void:
	s.beams.clear()
	var at := s.com_world() if s.grid != null and s.grid.count > 0 else s.global_position
	main.fx.burst(at, Color(1.0, 0.6, 0.2), 80, 25.0)
	main.sfx.play_at("explode", at, 4.0)


# --- switches and buttons ------------------------------------------------------------------------

func set_attacks(on: bool) -> void:
	attacks_on = on
	main.raid.set_own_attacks(on)


func can_call_raid() -> bool:
	return main.raid.can_call_raid()


func call_raid() -> bool:
	return main.raid.call_raid()


func repair_everything() -> void:
	main.raid.repair_everything()


func fill_storage() -> void:
	var cap := main.station.capacity()
	var units := FILL_UNITS if cap >= Tuning.UNLIMITED else cap
	for item in Economy.ITEMS:
		main.station.storage[item] = maxf(main.station.amount(item), units)


func _shield(held: Variant, want: VoxelBody) -> Variant:
	if is_instance_valid(held) and held != want:
		(held as VoxelBody).invulnerable = false
	if want == null:
		return null
	# A flag someone else set (the escape shuttle's) is not ours to take back.
	if not is_instance_valid(held) or held != want:
		if want.invulnerable:
			return null
	want.invulnerable = true
	return want


# --- going away ----------------------------------------------------------------------------------

func remove_all() -> void:
	for q in _queue:
		(q["prep"] as ShipPrep).drop()
	_queue.clear()
	for s in ships():
		s.queue_free()
	main.system.spawned.clear()
	for v: Variant in stations():
		var st := v as NpcStation
		main.system.npc_stations().erase(st)
		st.queue_free()
	for v: Variant in rocks():
		main.system.rocks.erase(v)
		(v as Node).queue_free()
	for v: Variant in crates():
		(v as Node).queue_free()
	_stations.clear()
	_rocks.clear()
	_crates.clear()
	for d: Node in get_tree().get_nodes_in_group(Drone.GROUP):
		if d.has_meta(TAG):
			d.queue_free()
	for d in main.debris_bodies():
		if d.has_meta(TAG):
			d.queue_free()


## The old system is still `main.system` here (`JumpController._swap`).
func _on_system_left(_id: int) -> void:
	remove_all()


## Debris of spawned things is theirs too. Looked up at the end of the frame: the piece knows its source then, and a
## ship that died in this very frame still exists.
func _on_debris(piece: Node) -> void:
	_tag_piece.call_deferred(piece)


func _tag_piece(piece: Variant) -> void:
	if not is_instance_valid(piece):
		return
	var b := piece as VoxelBody
	if b != null and is_instance_valid(b.source_body) and b.source_body.has_meta(TAG):
		b.set_meta(TAG, true)


func _prune() -> void:
	var listed: Array = main.system.spawned
	var named: Array = main.system.npc_stations()   # typed: erase freed entries by index
	for list: Array in [listed, named, _stations, _rocks, _crates]:
		for i in range(list.size() - 1, -1, -1):
			if not is_instance_valid(list[i]):
				list.remove_at(i)
