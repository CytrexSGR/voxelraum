class_name InspectorStage
extends Node3D
## Clean sandbox for the Showroom and Arena pages: the home look (sky, sun, fill light), Combat with its effects, beams,
## debris and the light manager, no home system, no raids, no simulation (docs/plan-day-inspector.md, "InspectorStage").
## Effects here only draw from the cosmetic random stream: the stage never changes what a fight does.

const DEBRIS_CAP := 80
const BEAM_POOL := 6
const BEAM_POOL_MAX := 24
const BURSTS_PER_TICK := 8
const TURRET_BEAM_WIDTH := 0.11

var bodies: Node3D
var combat: Combat
var fx: Fx
var lights: LightManager
var sfx: Sfx
var combat_fx: CombatFx
var sun: DirectionalLight3D
var fill: DirectionalLight3D
var env: Environment

var _debris: Node3D
var _debris_list: Array[VoxelBody] = []
var _beam_root: Node3D
var _beams: Dictionary[int, Array] = {}   # instance id of the owner -> Array[MeshInstance3D] (ids: see Main._beams)
var _mat_combat: Material
var _mat_mining: Material
var _mat_pirate: Material
var _mat_turret: Material
var _bursts := 0
var _light: LightRig


func _ready() -> void:
	Teams.reset()
	_build_environment()
	fx = Fx.new()
	fx.name = "Fx"
	add_child(fx)
	sfx = Sfx.new()
	sfx.name = "Sfx"
	add_child(sfx)
	combat = Combat.new()
	combat.name = "Combat"
	add_child(combat)
	combat_fx = CombatFx.new()
	combat_fx.name = "CombatFx"
	add_child(combat_fx)
	combat_fx.setup(combat, fx, sfx)
	bodies = Node3D.new()
	bodies.name = "Bodies"
	add_child(bodies)
	_debris = Node3D.new()
	_debris.name = "Debris"
	add_child(_debris)
	_beam_root = Node3D.new()
	_beam_root.name = "Beams"
	add_child(_beam_root)
	lights = LightManager.new()
	lights.name = "LightManager"
	add_child(lights)
	_mat_combat = Fx.beam_material(Main.COL_COMBAT)
	_mat_mining = Fx.beam_material(Main.COL_MINING)
	_mat_pirate = Fx.beam_material(Main.COL_PIRATE)
	_mat_turret = Fx.beam_material(Main.COL_TURRET)
	VoxelBody.debris_parent = _debris
	VoxelBody.fx_hook = _on_voxel_destroyed
	VoxelBody.piece_hook = _on_piece
	Fleet.warm_up()
	StationComposer.warm_up()
	InspectorBoot.attach(self, InspectorPages.HOST_STAGE)


func _exit_tree() -> void:
	VoxelBody.fx_hook = Callable()
	VoxelBody.piece_hook = Callable()
	VoxelBody.debris_parent = null
	Teams.reset()


func _build_environment() -> void:
	_light = LightRig.new(600.0)
	_light.name = "LightRig"
	add_child(_light)
	sun = _light.sun
	fill = _light.rim
	env = _light.env


# --- spawning --------------------------------------------------------------------------------------------

## A ship of blueprint `bp` under `bodies`, with its beams and death burst.
func spawn_ship(bp: Dictionary, team: int, faction_id: String, xf: Transform3D) -> Ship:
	var s := Fleet.spawn(bodies, bp, team, faction_id, xf)
	lights.track(s)
	s.died.connect(_on_ship_died.bind(s))
	return s


## Fleet blueprint of `class_id` for `faction_id` (library hull or procedural), spawned at `xf`.
func spawn_class(class_id: String, faction_id: String, seed_value: int, team: int, xf: Transform3D) -> Ship:
	return spawn_ship(Fleet.blueprint(class_id, faction_id, seed_value), team, faction_id, xf)


## An NPC station as tools/look_npc_stations.gd builds it: static, meshed, defence silent.
func spawn_station(kind: int, faction_id: String, seed_value: int, size: int, xf: Transform3D) -> NpcStation:
	var g := StationComposer.compose(kind, faction_id, seed_value, size)
	var s := NpcStation.new()
	bodies.add_child(s)
	s.setup_npc({"id": "inspector", "kind": kind, "faction": faction_id, "pos": Vector3.ZERO, "yaw": 0.0, "seed": seed_value, "size": size}, g)
	s.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	s.freeze = true
	s.global_transform = xf
	s.reset_physics_interpolation()
	s.flush_meshing()
	lights.track(s)
	return s


## A static body (gate, wreck, the home station) from a grid.
func spawn_static(g: VoxelGrid, voxel_size: float, _faction_id: String, xf: Transform3D) -> VoxelBody:
	var b := VoxelBody.new()
	bodies.add_child(b)
	b.setup(g, voxel_size, true)
	b.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	b.freeze = true
	b.global_transform = xf
	PropRenderer.attach(b)
	b.reset_physics_interpolation()
	b.flush_meshing()
	lights.track(b)
	return b


## Frees every body, debris and beam; resets the teams. Await two physics frames before spawning again.
func clear() -> void:
	for c in bodies.get_children():
		bodies.remove_child(c)
		c.queue_free()
	for c in _debris.get_children():
		c.queue_free()
	_debris_list.clear()
	for id in _beams:
		for mi: MeshInstance3D in _beams[id]:
			mi.queue_free()
	_beams.clear()
	Teams.reset()


func set_studio_light(on: bool) -> void:
	_light.set_studio_light(on)


func set_ship_lights(on: bool) -> void:
	lights.visible = on
	lights.process_mode = Node.PROCESS_MODE_INHERIT if on else Node.PROCESS_MODE_DISABLED


## Half diagonal of the grid in metres (the framing distance of the camera is a multiple of it).
static func extent(b: VoxelBody) -> float:
	if b == null or not is_instance_valid(b) or b.grid == null:
		return 10.0
	return maxf(Vector3(b.grid.sx, b.grid.sy, b.grid.sz).length() * 0.5 * b.voxel_size, 1.0)


# --- effects ---------------------------------------------------------------------------------------------

func _physics_process(_delta: float) -> void:
	_bursts = 0


func _on_voxel_destroyed(world_pos: Vector3, block_id: int, _body: VoxelBody) -> void:
	if _bursts >= BURSTS_PER_TICK or fx == null:
		return
	_bursts += 1
	fx.burst(world_pos, Blocks.color(block_id).lightened(0.25), 5, 5.0)


func _on_piece(piece: VoxelBody) -> void:
	PropRenderer.attach(piece)
	_debris_list.append(piece)
	var live: Array[VoxelBody] = []
	for d in _debris_list:
		if is_instance_valid(d) and not d.is_queued_for_deletion():
			live.append(d)
	_debris_list = live
	while _debris_list.size() > DEBRIS_CAP:
		var old: VoxelBody = _debris_list.pop_front()
		if is_instance_valid(old):
			old.queue_free()


func _on_ship_died(s: Ship) -> void:
	if not is_instance_valid(s):
		return
	for mi: MeshInstance3D in (_beams.get(s.get_instance_id(), []) as Array):
		mi.visible = false
	var pos := s.com_world() if s.grid != null and s.grid.count > 0 else s.global_position
	fx.burst(pos, Color(1.0, 0.6, 0.2), 60, 22.0)
	fx.burst(pos, Color(1.0, 0.9, 0.6), 30, 10.0)
	sfx.play_at("explode", pos, 4.0)


func _process(_delta: float) -> void:
	for c in bodies.get_children():
		var s := c as Ship
		if s != null:
			_update_ship_beams(s)
		var ts := _turret_system_of(c)
		if ts != null:
			_update_turret_beams(c as VoxelBody, ts)
	if Engine.get_process_frames() % 120 == 0:
		_prune_beams()


static func _turret_system_of(n: Node) -> TurretSystem:
	if n is NpcStation:
		return (n as NpcStation).turrets
	for c in n.get_children():
		if c is TurretSystem:
			return c as TurretSystem
	return null


func _pool(key: Object, n: int) -> Array:
	var id := key.get_instance_id()
	var arr: Array = _beams.get(id, [])
	while arr.size() < maxi(n, BEAM_POOL):
		var mi := Fx.make_beam()
		mi.visible = false
		_beam_root.add_child(mi)
		arr.append(mi)
	_beams[id] = arr
	return arr


func _draw(key: Object, list: Array, xf: Transform3D, mat: Material, width: float, active: bool) -> void:
	var n := mini(list.size(), BEAM_POOL_MAX) if active else 0
	var pool := _pool(key, n)
	for i in pool.size():
		var mi: MeshInstance3D = pool[i]
		if i < n:
			var b: Dictionary = list[i]
			mi.material_override = mat
			Fx.place_beam(mi, xf * (b["from"] as Vector3), b["to"] as Vector3, width)
		else:
			mi.visible = false


func _update_ship_beams(s: Ship) -> void:
	if not s.is_inside_tree():
		return
	var combat_mode := s.mode == Ship.Mode.COMBAT
	var mat := _mat_combat if combat_mode else _mat_mining
	if s.faction_id == "pirates" or s.team == Teams.PIRATES:
		mat = _mat_pirate
	_draw(s, s.beams, s.get_global_transform_interpolated(), mat, 0.22 if combat_mode else 0.42, s.alive and s.grid != null)
	var ts := _turret_system_of(s)
	if ts != null:
		_draw(ts, ts.beams, s.get_global_transform_interpolated(), _mat_turret, TURRET_BEAM_WIDTH, s.alive and s.grid != null)


func _update_turret_beams(b: VoxelBody, ts: TurretSystem) -> void:
	if b is Ship or not b.is_inside_tree():
		return
	_draw(ts, ts.beams, b.get_global_transform_interpolated(), _mat_turret, TURRET_BEAM_WIDTH, b.grid != null)


func _prune_beams() -> void:
	for id: int in _beams.keys():
		if not is_instance_id_valid(id):
			for mi: MeshInstance3D in _beams[id]:
				mi.queue_free()
			_beams.erase(id)
