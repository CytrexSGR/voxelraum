class_name MountSystem
extends Node3D
## Mount meshes of one body (docs/plan-build-2.md, decision 2). One per body, attached as a child.
## Tracks the mount anchors (turret, laser, thruster), draws their meshes (kit material per surface, shared
## meshes from `MeshSlots`), turns base (yaw about the socket
## up axis) and barrel (pitch) towards the aim point at `mount_aim_hz` (staggered per mount, turn rate
## `mount_turn_deg`), sweeps idle turrets slowly, and gives the exact muzzle from the current aim.
## Nothing is moved beyond `mount_visible_m` from the camera: the state still advances for aimed mounts
## (so `muzzle_world` and `aim_error_deg` stay exact), only the instance transforms are not written.
## All bodies of a world draw a part (mesh and kit material) from one MultiMesh (`Batch`), so a fleet costs one
## draw per part, not one per part and ship. Its instances stand in world space: a system holds slots in it, writes
## them when it is told its body moved (the server interpolates them between physics ticks) and gives them back
## when the body is hidden, leaves the world or is freed. A MultiMesh is culled as a whole, so the batches are cut
## into sectors: a single one for the map would be drawn whatever the camera looks at.
## A faded body (the build mode's ghost, see `_fade`) has batches of its own.
## An anchor with a model (`PartModels`) is drawn from its parts instead, and shows its far mesh from a distance.
## `anchor_index` is the padded grid index as returned by `Modules.anchors`; after a growth the system
## finds a mount again by its body-local position.

## Anchor ids that carry a mount mesh.
const MOUNT_IDS: Array[int] = [Blocks.TURRET, Blocks.LASER_M, Blocks.THRUSTER_M, Blocks.THRUSTER_L,
	Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.PD_S, Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M,
	Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L, Blocks.SHIELD_M, Blocks.SHIELD_L,
	Blocks.HANGAR_S, Blocks.HANGAR_M]

var body: VoxelBody
## Engine power 0..1 (thruster glow).
var engine_level := 0.0
## Set by the far level of the body (src/look/far_lod.gd) where nobody can see a mount: they leave the batches.
var far_hidden := false:
	set(on):
		if on != far_hidden:
			far_hidden = on
			_redraw()

## Design voxel size (metres) the placeholder and GLB meshes of a key are made for.
const DESIGN_VS := {"turret": 1.0, "laser": 0.5, "thruster": 1.0, "thruster_l": 1.0,
	"cannon_s": 0.5, "missile_s": 0.5, "pd_s": 0.5, "cannon_m": 1.0, "missile_m": 1.0, "flak_m": 1.0,
	"laser_l": 1.0, "rail_l": 1.0, "torpedo_l": 1.0, "shield_emitter": 1.0, "hangar_s": 1.0, "hangar_m": 1.0}
## Mesh keys per mount key: [base, barrel] (static mounts: [base]).
const PARTS := {"turret": ["turret_base", "turret_barrel"], "laser": ["laser_base", "laser_barrel"],
	"thruster": ["thruster_nozzle"], "thruster_l": ["thruster_l_nozzle"],
	"cannon_s": ["cannon_s_base", "cannon_s_barrel"], "missile_s": ["missile_s_base", "missile_s_barrel"],
	"pd_s": ["pd_s_base", "pd_s_barrel"], "cannon_m": ["cannon_m_base", "cannon_m_barrel"],
	"missile_m": ["missile_m_base", "missile_m_barrel"], "flak_m": ["flak_m_base", "flak_m_barrel"],
	"laser_l": ["laser_l_base", "laser_l_barrel"], "rail_l": ["rail_l_base", "rail_l_barrel"],
	"torpedo_l": ["torpedo_l_base", "torpedo_l_barrel"], "shield_emitter": ["shield_emitter"],
	"hangar_s": ["hangar_s_frame", "hangar_s_door_l", "hangar_s_door_r"],
	"hangar_m": ["hangar_m_frame", "hangar_m_door_l", "hangar_m_door_r"]}
## Function role of the glow surfaces.
const FUNCTION_ROLE := {"turret": Roles.WEAPON, "laser": Roles.WEAPON, "thruster": Roles.THRUSTER, "thruster_l": Roles.THRUSTER,
	"cannon_s": Roles.WEAPON, "missile_s": Roles.CORE, "pd_s": Roles.WEAPON, "cannon_m": Roles.WEAPON,
	"missile_m": Roles.CORE, "flak_m": Roles.WEAPON, "laser_l": Roles.WEAPON, "rail_l": Roles.FABRICATOR,
	"torpedo_l": Roles.CORE, "shield_emitter": Roles.FABRICATOR, "hangar_s": Roles.SHIPYARD, "hangar_m": Roles.SHIPYARD}
## Extra mesh scale per anchor id on top of voxel size / design size: the one emitter mesh also crowns the 5 m
## SHIELD_L generator (its ring would otherwise be 2.2 m on a 5 m module).
const ID_SCALE := {Blocks.SHIELD_L: 1.8}
## Combat 2 weapon and emitter keys that get the solid function-colour glow; the older laser, turret and mining
## parts keep the kit glow material as before.
const GLOW_KEYS: Array[String] = ["cannon_s", "missile_s", "pd_s", "cannon_m", "missile_m", "flak_m", "laser_l",
	"rail_l", "torpedo_l", "shield_emitter", "hangar_s", "hangar_m"]
## Hangar mount keys (stage 2(a), docs/plan-hangar.md track A): a frame and two door leaves each, no aim. The doors fold open
## when a drone launches or docks (`open_bay`): seconds the fold takes, seconds a door stays open after the last call, and the
## X scale a leaf has when fully open (it folds into the rim; 0 would make the transform singular).
const HANGAR_KEYS: Array[String] = ["hangar_s", "hangar_m"]
const DOOR_FOLD_S := 0.5
const DOOR_HOLD_S := 1.5
const DOOR_FOLDED := 0.06
## Idle turret sweep: yaw speed and resting pitch.
const SWEEP_DEG_S := 14.0
const SWEEP_PITCH_DEG := 18.0
## What a weapon model may take up under its barrel, per size in design metres (PartModels.DESIGN_VS): [how high anything
## under the barrel may stand over the yaw pivot, half width of the barrel, how far from the yaw axis it may stand that high].
## Further out only the module's own top is under the barrel. The M turntable is narrow so that the barrel reaches 30 degrees
## down: at 25 a first raider under the starter station did three times the damage (tests/test_raid_first.gd). The
## pitch minima of LIMITS follow from it (tests/test_weapon_arc.gd computes them back); docs/plan-models.md hands it to the
## modellers.
const BARREL_ENVELOPE := {"S": [0.0, 0.05, 0.25], "M": [0.10, 0.09, 0.50], "L": [0.25, 0.16, 1.25]}
## Pitch and yaw limits of a mount key in degrees: [pitch min, pitch max, yaw limit (180 = free)].
## Keys with a row here are aimable; the others (thrusters, shield emitter) are static.
## S weapons rest like the laser, M and L weapons sweep like the turret.
## The hand laser is fired within a cone around the nose wherever the player put it, so it turns all round and up to the
## zenith of its socket: on the nose that is straight ahead.
## The one place for the arc: `in_arc` and `aim_error_deg` answer from it, and whoever picks a target or fires asks them.
const LIMITS := {"turret": [-30.0, 85.0, 180.0], "laser": [-25.0, 90.0, 180.0],
	"cannon_s": [-25.0, 60.0, 70.0], "missile_s": [-25.0, 60.0, 70.0], "pd_s": [-25.0, 60.0, 180.0],
	"cannon_m": [-30.0, 85.0, 180.0], "missile_m": [-30.0, 85.0, 180.0], "flak_m": [-30.0, 85.0, 180.0],
	"laser_l": [-20.0, 85.0, 180.0], "rail_l": [-20.0, 85.0, 180.0], "torpedo_l": [-20.0, 85.0, 180.0]}
## Slack of the arc test, so a point exactly on a limit counts as inside.
const ARC_SLACK_DEG := 0.5
## Aimable keys that rest at the neutral pose when idle (the rest sweep like the turret).
const REST_KEYS: Array[String] = ["laser", "cannon_s", "missile_s", "pd_s"]
const _SETTLED_RAD := 1e-4
## Edge of the cubes the shared batches are cut into (metres), and how far past its cube a body may drift before it
## moves to the next one.
const SECTOR_M := 600.0
const SECTOR_SLACK_M := 100.0
## The engine glow is written in these steps: a smaller change does not show.
const ENGINE_STEP := 1.0 / 256.0

const _ENGINE_SHADER := """
shader_type spatial;
uniform vec3 glow_colour : source_color = vec3(0.6, 0.82, 1.0);
uniform float energy = 2.5;
varying float engine;  // 0..1, per instance (0 on a plain MeshInstance3D)
void vertex() {
	engine = INSTANCE_CUSTOM.x;
}
void fragment() {
	ALBEDO = vec3(0.04);
	EMISSION = glow_colour * energy * (0.15 + 0.85 * engine);
}
"""
static var _engine_shader: Shader = null
static var _engine_mats: Dictionary = {}  # faction -> ShaderMaterial
static var _glow_mats: Dictionary = {}    # "role_kit_energy" -> StandardMaterial3D
static var _batches: Dictionary = {}      # Batch.key -> Batch

## Mount aim updates written to the instance transforms (one per mount update), for the throttle test.
var transform_writes := 0

var _counts: Dictionary = {}   # key -> int
var _anchors: Dictionary = {}  # key -> PackedInt32Array of padded indices
var _aims: Dictionary = {}     # position key (Vector3i) -> world point (Vector3)
var _mounts: Dictionary = {}   # group (mount key, or "model<id>") -> Array[Mount]; a group draws the same parts
var _by_pos: Dictionary = {}   # position key -> Mount
var _drawn: Dictionary = {}    # part key -> the Batch this body's instances of the part are in
var _xf := Transform3D.IDENTITY     # body transform the instances stand at
var _prev := Transform3D.IDENTITY   # and the one of the physics tick before, if it moved in this tick
var _moved_tick := -1
var _sector := Vector3i.ZERO
var _engine_shown := 0.0       # engine level as written to the thruster instances
## Mesh-less geometry child: BuildMode fades a ship by setting `transparency` on all of its geometry.
var _fade := MeshInstance3D.new()
var _faded := 0.0
var _spawned := 0
var _aimable_any := false      # some mount key with a row in LIMITS is present: the physics tick runs for the aim
var _doors_active := false     # some hangar door is moving or waiting to close: the physics tick runs for them
var _hangar_mounts: Array[Mount] = []
var _modelled := false         # some mount is drawn from a model: the camera distance picks near or far
var _far := false


## State of one mount: orientation, pivots (body-local) and the current turn.
class Mount extends RefCounted:
	var pos_key := Vector3i.ZERO
	var key := ""
	var group := ""
	var model: PartModels.Model = null
	var parts: Array = []         # part keys drawn: PARTS[key], or the model's near or far ones
	var engine := false           # the glow follows the engine level
	var index := 0
	var id := 0
	var rot := 0
	var basis := Basis.IDENTITY   # orientation of the socket (local +Y = up out of the face)
	var base_pos := Vector3.ZERO  # yaw pivot, body-local metres
	var barrel_pos := Vector3.ZERO  # pitch pivot
	var barrel_len := 0.0         # pivot to tip, metres
	var scale := 1.0              # mesh scale (voxel size / design voxel size)
	var yaw := 0.0
	var pitch := 0.0
	var written_yaw := 1e9        # last values written to the instances (1e9 = never)
	var written_pitch := 1e9
	var acc := 0.0                # time since the last update
	var slot: Array[int] = [-1, -1, -1, -1, -1]  # per part: instance index in the part's batch (-1: not drawn)
	## Per part, body-local: base and barrel, a hangar's frame, left and right leaf, or a model's objects.
	var xf: Array[Transform3D] = [Transform3D.IDENTITY, Transform3D.IDENTITY, Transform3D.IDENTITY, Transform3D.IDENTITY,
		Transform3D.IDENTITY]
	var open := 0.0               # hangar door, 0 closed .. 1 open
	var open_target := 0.0
	var hold := 0.0               # seconds the door stays open before it closes again


## One MultiMesh holding every body's instances of one mount part in one world and sector. It has exactly as many
## instances as are in use: the server takes its culling box over every allocated one. So after slots were taken or
## given back, `fit` resizes it, which empties it, and everyone writes again.
class Batch extends RefCounted:
	var key: Array = []
	var mm := MultiMesh.new()
	var instance := RID()
	var systems: Array[MountSystem] = []  # per slot: whose it is, which mount, which of its parts
	var mounts: Array[Mount] = []
	var parts := PackedInt32Array()
	var changed := false  # slots were taken or given back since the last `fit`

	func _init(batch_key: Array, mesh: Mesh, scenario: RID, glows: bool) -> void:
		key = batch_key
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = glows
		RenderingServer.multimesh_set_physics_interpolated(mm.get_rid(), true)
		mm.mesh = mesh
		instance = RenderingServer.instance_create2(mm.get_rid(), scenario)
		RenderingServer.instance_geometry_set_flag(instance, RenderingServer.INSTANCE_FLAG_USE_BAKED_LIGHT, true)

	func take(system: MountSystem, m: Mount, part: int) -> void:
		m.slot[part] = systems.size()
		systems.append(system)
		mounts.append(m)
		parts.append(part)
		changed = true

	func give_back(m: Mount, part: int) -> void:
		var i := m.slot[part]
		var last := systems.size() - 1
		m.slot[part] = -1
		if i != last:
			systems[i] = systems[last]
			mounts[i] = mounts[last]
			parts[i] = parts[last]
			mounts[i].slot[parts[i]] = i
		systems.resize(last)
		mounts.resize(last)
		parts.resize(last)
		changed = true

	func fit() -> void:
		if not changed:
			return
		changed = false
		mm.instance_count = systems.size()
		for i in systems.size():
			systems[i]._start(self, mounts[i], parts[i])


func _init() -> void:
	add_child(_fade)
	set_notify_transform(true)


## One system per body: returns the existing one when the body already has it.
static func attach(b: VoxelBody) -> MountSystem:
	MountMeshes.ensure_registered()
	if b.mounts != null and is_instance_valid(b.mounts):
		return b.mounts
	var ms := MountSystem.new()
	ms.name = "MountSystem"
	ms.body = b
	b.mounts = ms
	b.add_child(ms)
	b.cells_edited.connect(ms.rescan)
	b.voxels_changed.connect(ms._on_damage)
	ms.rescan()
	return ms


## A damage tick: only a lost mount or modelled module is a reason to read the grid again.
func _on_damage() -> void:
	if body.lost_any(MOUNT_IDS) or body.lost_any(PartModels.ids()):
		rescan()


## Scans the grid for mount anchors, forgets aims whose mount is gone, keeps the turn of mounts that
## survive (also across a growth: they are found again by body-local position) and rebuilds the instances.
func rescan() -> void:
	MountMeshes.ensure_registered()
	_counts.clear()
	_anchors.clear()
	var alive := {}
	var old_by_pos := _by_pos
	_by_pos = {}
	_mounts.clear()
	_hangar_mounts.clear()
	if body == null or body.grid == null:
		for m: Mount in old_by_pos.values():
			_release(m)
		_aims.clear()
		_sync_instances()
		return
	var g := body.grid
	_modelled = false
	var ids := MOUNT_IDS.duplicate()
	for id in PartModels.ids():
		if not ids.has(id):
			ids.append(id)
	for id: int in ids:
		var model := PartModels.get_model(id)
		var key := Modules.mount_key(id)  # "" for a modelled module that is no mount
		var group := key if model == null else "%s%d" % [PartModels.PREFIX, id]
		var list: PackedInt32Array = _anchors.get(key, PackedInt32Array())
		var mlist: Array = _mounts.get(group, [])
		var i := g.cells.find(id, 0)
		while i >= 0:
			list.append(i)
			_modelled = _modelled or model != null
			var pk := _pos_key(i)
			alive[pk] = true
			var m: Mount = old_by_pos.get(pk, null)
			var redraw := m == null and model != null  # the body may have meshed it as blocks
			if m == null:
				m = Mount.new()
				m.acc = float((_spawned * 7) % 16) / 16.0 * (1.0 / maxf(Tuning.g().mount_aim_hz, 1.0))
				_spawned += 1
			elif m.group != group or m.model != model:
				_release(m)
				if m.model != model:
					_redraw_module(m)
					redraw = model != null
			_configure(m, i, id, key, pk, model)
			if redraw:
				_redraw_module(m)
			mlist.append(m)
			_by_pos[pk] = m
			if HANGAR_KEYS.has(key):
				_hangar_mounts.append(m)
			i = g.cells.find(id, i + 1)
		if key != "":
			_anchors[key] = list
			_counts[key] = list.size()
		_mounts[group] = mlist
	for k: Vector3i in old_by_pos.keys():
		if not alive.has(k):
			var gone: Mount = old_by_pos[k]
			_release(gone)
			_redraw_module(gone)
	for k: Vector3i in _aims.keys():
		if not alive.has(k):
			_aims.erase(k)
	_sync_instances()


## The grid cells the models stand for: the block mesh leaves them out.
func hidden_cells() -> PackedInt32Array:
	var anchors := PackedInt32Array()
	for group: String in _mounts.keys():
		if group.begins_with(PartModels.PREFIX):
			for m: Mount in (_mounts[group] as Array):
				anchors.append(m.index)
	return PartModels.hidden_cells(body.grid, anchors)


## True while something here is drawn from a model (its cells are not in the block mesh).
func draws_models() -> bool:
	return _modelled


## A crumbling wreck only loses cells: from here on a mount leaves with its anchor cell and nothing searches the grid.
func follow_crumble() -> void:
	body.cells_edited.disconnect(rescan)
	body.voxels_changed.disconnect(_on_damage)
	body.voxels_changed.connect(_prune)


## Number of living mount anchors of `key` ("turret", "laser", "thruster").
func count(key: String) -> int:
	return _counts.get(key, 0) as int


## Padded indices of the living anchors of `key`.
func anchors_of(key: String) -> PackedInt32Array:
	return _anchors.get(key, PackedInt32Array()) as PackedInt32Array


## Aim the mount at `anchor_index` at a world point. Ignored for static mounts (thruster) and non-mounts.
func set_aim(anchor_index: int, world_point: Vector3) -> void:
	if not _aimable(anchor_index):
		return
	_aims[_pos_key(anchor_index)] = world_point


## Back to idle: slow sweep (turret) or rest (laser).
func clear_aim(anchor_index: int) -> void:
	_aims.erase(_pos_key(anchor_index))


## True when the mount at `anchor_index` can point at `world_point` at all: within the pitch and yaw limits of its key.
## Always true without an aimable mount.
func in_arc(anchor_index: int, world_point: Vector3) -> bool:
	var m := _mount_at(anchor_index)
	return m == null or not LIMITS.has(m.key) or _in_limits(LIMITS[m.key] as Array, _wanted_local(m, world_point))


static func _in_limits(lim: Array, d: Vector3) -> bool:
	if d.length_squared() < 1e-12:
		return true
	var pitch := rad_to_deg(atan2(d.y, Vector2(d.x, d.z).length()))
	if pitch < (lim[0] as float) - ARC_SLACK_DEG or pitch > (lim[1] as float) + ARC_SLACK_DEG:
		return false
	return absf(rad_to_deg(atan2(-d.x, -d.z))) <= (lim[2] as float) + ARC_SLACK_DEG


## Angle between the barrel and the wanted direction (0 when no aim is set, or for a non-mount). A direction outside the arc
## counts as 180: the barrel stops at its limit and is never lined up with it.
func aim_error_deg(anchor_index: int) -> float:
	var m := _mount_at(anchor_index)
	if m == null:
		return 0.0
	var aim: Variant = _aims.get(m.pos_key, null)
	if aim == null:
		return 0.0
	var d := _wanted_local(m, aim as Vector3)
	if d.length_squared() < 1e-12:
		return 0.0
	if LIMITS.has(m.key) and not _in_limits(LIMITS[m.key] as Array, d):
		return 180.0
	return rad_to_deg(_barrel_dir(m).angle_to(d))


## True while an aim point is set for the mount.
func has_aim(anchor_index: int) -> bool:
	return _aims.has(_pos_key(anchor_index))


## The wanted aim point of a mount, or null (no aim set). For P6 and tests.
func aim_point(anchor_index: int) -> Variant:
	return _aims.get(_pos_key(anchor_index), null)


## Barrel tip in world space from the current aim (exact, also while the mesh is not drawn). Anchors
## without a mount (legacy LASER) and unknown indices give the rest muzzle.
func muzzle_world(anchor_index: int) -> Vector3:
	var m := _mount_at(anchor_index)
	if m != null and m.barrel_len > 0.0:
		var dir := m.basis * (Basis(Vector3.UP, m.yaw) * Basis(Vector3.RIGHT, m.pitch) * Vector3(0, 0, -1))
		return body.to_global(m.barrel_pos + dir * m.barrel_len)
	var g := body.grid
	var id := g.cells[anchor_index]
	var local := _centre_local(anchor_index) + Modules.muzzle(id, g.rot[anchor_index]) * body.voxel_size
	return body.to_global(local)


## Current yaw and pitch of a mount in degrees (Vector2(yaw, pitch)); zero for non-mounts.
func turn_deg(anchor_index: int) -> Vector2:
	var m := _mount_at(anchor_index)
	if m == null:
		return Vector2.ZERO
	return Vector2(rad_to_deg(m.yaw), rad_to_deg(m.pitch))


## The transform last handed to the base (part 0) or barrel (part 1) instance of a mount, body-local. A hangar has frame (0),
## left leaf (1) and right leaf (2).
## (The dummy renderer of headless runs does not keep MultiMesh data, so tests read it here.)
func drawn_transform(anchor_index: int, part: int) -> Transform3D:
	var m := _mount_at(anchor_index)
	return Transform3D.IDENTITY if m == null else m.xf[part]


## Where that instance stands in the world, as last written.
func drawn_world(anchor_index: int, part: int) -> Transform3D:
	return _xf * drawn_transform(anchor_index, part)


## The mesh this body's `part_key` (e.g. "turret_barrel") is drawn with, or null.
func part_mesh(part_key: String) -> Mesh:
	var b := _drawn.get(part_key, null) as Batch
	return null if b == null else b.mm.mesh


## The shared MultiMesh this body's `part_key` is drawn in, or null.
func part_multimesh(part_key: String) -> MultiMesh:
	var b := _drawn.get(part_key, null) as Batch
	return null if b == null else b.mm


## Instances of `part_key` this body holds.
func part_count(part_key: String) -> int:
	if not _drawn.has(part_key):
		return 0
	var n := 0
	for group: String in _mounts.keys():
		for m: Mount in (_mounts[group] as Array):
			var part := m.parts.find(part_key)
			n += 1 if part >= 0 and m.slot[part] >= 0 else 0
	return n


## Opens the bay door of the hangar anchored at `anchor_index` (a drone launches or docks) and lets it close again `hold_s` seconds
## after the last call. The fold takes `DOOR_FOLD_S`. Ignored for an index that is no hangar.
func open_bay(anchor_index: int, hold_s := DOOR_HOLD_S) -> void:
	var m := _mount_at(anchor_index)
	if m == null or not HANGAR_KEYS.has(m.key):
		return
	m.open_target = 1.0
	m.hold = maxf(hold_s, 0.0)
	_doors_active = true
	set_physics_process(true)


## Puts the door of a hangar at `level` (0 closed, 1 open) at once and keeps it there (no hold, no animation). For tests and looks.
func set_bay_open(anchor_index: int, level: float) -> void:
	var m := _mount_at(anchor_index)
	if m == null or not HANGAR_KEYS.has(m.key):
		return
	m.open = clampf(level, 0.0, 1.0)
	m.open_target = m.open
	m.hold = 0.0
	_write(m)


## How far the door of the hangar at `anchor_index` is open now (0 for an index that is no hangar).
func bay_open(anchor_index: int) -> float:
	var m := _mount_at(anchor_index)
	return m.open if m != null and HANGAR_KEYS.has(m.key) else 0.0


## The bay mouth of the hangar at `anchor_index` in world space (where the drones leave); the body's position for a non-hangar.
func bay_mouth_world(anchor_index: int) -> Vector3:
	var m := _mount_at(anchor_index)
	if m == null or not HANGAR_KEYS.has(m.key):
		return body.global_position if body != null else Vector3.ZERO
	return body.to_global(m.base_pos)


## Thruster glow 0..1; written to the instances only when it changes by a visible step.
func set_engine(level: float) -> void:
	engine_level = clampf(level, 0.0, 1.0)
	var shown := snappedf(engine_level, ENGINE_STEP)
	if shown == _engine_shown:
		return
	_engine_shown = shown
	for group: String in _mounts.keys():
		for m: Mount in (_mounts[group] as Array):
			if not m.engine:
				break  # a group glows as one
			for part in m.parts.size():
				if m.slot[part] >= 0:
					(_drawn[m.parts[part]] as Batch).mm.set_instance_custom_data(m.slot[part], Color(shown, 0.0, 0.0))


## The engine level the thruster instances glow with.
func drawn_engine() -> float:
	return _engine_shown


func _aimable(anchor_index: int) -> bool:
	if body == null or body.grid == null or anchor_index < 0 or anchor_index >= body.grid.cells.size():
		return false
	var id := body.grid.cells[anchor_index]
	return LIMITS.has(Modules.mount_key(id))


## Anchor cell centre in body-local metres.
func _centre_local(i: int) -> Vector3:
	var c := body.grid.coords(i)
	return body.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * body.voxel_size


## Body-local position as a hashable key: stable across grid growth.
func _pos_key(i: int) -> Vector3i:
	var p := _centre_local(i) * 8.0
	return Vector3i(roundi(p.x), roundi(p.y), roundi(p.z))


func _mount_at(anchor_index: int) -> Mount:
	if body == null or body.grid == null or anchor_index < 0 or anchor_index >= body.grid.cells.size():
		return null
	return _by_pos.get(_pos_key(anchor_index), null) as Mount


## Takes out the mounts whose anchor cell is gone.
func _prune() -> void:
	var gone := false
	for group: String in _mounts.keys():
		var list: Array = _mounts[group]
		for k in range(list.size() - 1, -1, -1):
			var m: Mount = list[k]
			if body.grid.cells[m.index] == m.id:
				continue
			_release(m)
			list.remove_at(k)
			_by_pos.erase(m.pos_key)
			_aims.erase(m.pos_key)
			_hangar_mounts.erase(m)
			if m.key != "":
				_counts[m.key] = count(m.key) - 1
				var anchors := anchors_of(m.key)
				anchors.remove_at(anchors.find(m.index))
				_anchors[m.key] = anchors
			_redraw_module(m)
			gone = true
	if gone:
		_sync_instances()


## Fills the geometry of a mount from its anchor cell (after a rescan or a growth).
func _configure(m: Mount, i: int, id: int, key: String, pk: Vector3i, model: PartModels.Model) -> void:
	m.index = i
	m.pos_key = pk
	m.group = key if model == null else "%s%d" % [PartModels.PREFIX, id]
	m.engine = key.begins_with("thruster")
	_place(m, id, key, body.grid.rot[i], _centre_local(i), body.voxel_size, model)
	if model != null:
		m.parts = model.far if _far else model.near
	else:
		m.parts = PARTS[key]


## Orientation, pivots and mesh scale of anchor `id` on a cell centred at `centre`.
static func _place(m: Mount, id: int, key: String, rot: int, centre: Vector3, vs: float, model: PartModels.Model) -> void:
	m.id = id
	m.key = key
	m.rot = rot
	m.basis = Modules.basis(rot)
	m.model = model
	var pivots := Modules.mount_pivots(id)  # zero for a module without a mount
	m.base_pos = centre + m.basis * (pivots[0] * vs)
	m.barrel_pos = m.base_pos + m.basis * (pivots[1] * vs)
	m.barrel_len = -Modules.muzzle(id, 0).z * vs if key != "" else 0.0
	if model != null:
		m.scale = vs / PartModels.DESIGN_VS
	else:
		m.scale = vs / (DESIGN_VS[key] as float) * (ID_SCALE.get(id, 1.0) as float)
	if HANGAR_KEYS.has(key):
		# the "pivot" of a hangar is its bay mouth, so the frame and the leaves sit on the open top face
		m.base_pos = centre + m.basis * (Modules.bay_mouth(id, 0) * vs)
		m.barrel_pos = m.base_pos
		m.barrel_len = 0.0


## Direction from the barrel pivot to `world_point`, in the mount's own axes.
func _wanted_local(m: Mount, world_point: Vector3) -> Vector3:
	return m.basis.transposed() * (body.to_local(world_point) - m.barrel_pos)


## Where the barrel points now, in the mount's own axes.
func _barrel_dir(m: Mount) -> Vector3:
	return Basis(Vector3.UP, m.yaw) * Basis(Vector3.RIGHT, m.pitch) * Vector3(0, 0, -1)


# --- instances --------------------------------------------------------------------------------

## Poses every mount, joins and leaves the shared batches to match the mounts and writes every transform.
func _sync_instances() -> void:
	if body == null:
		return
	var aimable := false
	for group: String in _mounts.keys():
		for m: Mount in (_mounts[group] as Array):
			aimable = aimable or LIMITS.has(m.key)
			m.written_yaw = 1e9
			_pose(m)
	_aimable_any = aimable
	set_physics_process(aimable or _doors_active)
	_redraw()


## The body wears another faction kit: its parts move to that kit's batches.
func restyle() -> void:
	_redraw()


## Brings the batches this body is in up to date with its mounts and with where and how it shows (world, sector,
## kit, hidden, faded): gives out the missing slots and writes every transform. A body that is out of the world
## or hidden is in no batch.
func _redraw() -> void:
	var need := {}  # part key -> a mount of the group that draws it
	if body != null and is_inside_tree() and is_visible_in_tree() and not far_hidden:
		for group: String in _mounts.keys():
			var list: Array = _mounts[group]
			if not list.is_empty():
				for pk: String in (list[0] as Mount).parts:
					need[pk] = list[0]
	if not need.is_empty():
		if _drawn.is_empty():
			_xf = global_transform
			_moved_tick = -1
			_sector = _sector_of(_xf.origin)
		elif not _in_sector(_xf.origin):
			_sector = _sector_of(_xf.origin)
	var wanted := {}  # part key -> [batch key, source mesh]
	for pk: String in need.keys():
		var m: Mount = need[pk]
		var src := MeshSlots.get_mesh(pk, body.faction) if m.model == null else m.model.mesh_of(pk)
		if src != null:
			var owner_id := get_instance_id() if _faded > 0.0 else 0
			wanted[pk] = [[get_world_3d().scenario, _sector, pk, body.faction, src, owner_id], src]
	for pk: String in _drawn.keys():
		if not wanted.has(pk) or (_drawn[pk] as Batch).key != wanted[pk][0]:
			_leave(pk)
	for pk: String in wanted.keys():
		_join(pk, need[pk] as Mount, wanted[pk][0] as Array, wanted[pk][1] as Mesh)
	_write_instances()


## Takes a slot in the batch of `batch_key` for every mount of `first`'s group that has none for this part yet.
func _join(part_key: String, first: Mount, batch_key: Array, src: Mesh) -> void:
	var b := _batches.get(batch_key, null) as Batch
	if b == null:
		var dup := src.duplicate() as Mesh
		if first.model == null:
			_apply_materials(dup, src, first.key)
		else:
			dup.surface_set_material(0, PartModels.material(first.id, body.faction))
		b = Batch.new(batch_key, dup, get_world_3d().scenario, first.engine)
		_batches[batch_key] = b
	_drawn[part_key] = b
	RenderingServer.instance_geometry_set_transparency(b.instance, _faded)  # 0 in a shared batch
	var part := first.parts.find(part_key)
	for m: Mount in (_mounts[first.group] as Array):
		if m.slot[part] < 0:
			b.take(self, m, part)
	b.fit()


## Writes a slot of a resized batch, which holds nothing yet, with the movement of this tick so that it is interpolated like the rest.
func _start(b: Batch, m: Mount, part: int) -> void:
	var i := m.slot[part]
	if b.mm.use_custom_data:
		b.mm.set_instance_custom_data(i, Color(_engine_shown, 0.0, 0.0))
	var from := _prev if _moved_tick == Engine.get_physics_frames() else _xf
	b.mm.set_instance_transform(i, from * m.xf[part])
	b.mm.reset_instance_physics_interpolation(i)
	b.mm.set_instance_transform(i, _xf * m.xf[part])


## Gives back every slot of `part_key`; the last one out removes the batch.
func _leave(part_key: String) -> void:
	var b := _drawn[part_key] as Batch
	for group: String in _mounts.keys():
		for m: Mount in (_mounts[group] as Array):
			var part := m.parts.find(part_key)
			if part >= 0 and m.slot[part] >= 0:
				b.give_back(m, part)
	_drawn.erase(part_key)
	b.fit()
	_drop_if_empty(b)


## Gives back the slots of a mount that is gone (or became another one).
func _release(m: Mount) -> void:
	for part in m.parts.size():
		if m.slot[part] >= 0:
			(_drawn[m.parts[part]] as Batch).give_back(m, part)


## A modelled module came or went: its cells leave or join the block mesh, also in chunks the edit did not touch.
func _redraw_module(m: Mount) -> void:
	var at := Vector3i(((Vector3(m.pos_key) / 8.0 - body.origin_offset) / body.voxel_size - Vector3(0.5, 0.5, 0.5)).round())
	var mn := at
	var mx := at
	for o in Modules.footprint(m.id, m.rot):
		mn = mn.min(at + o)
		mx = mx.max(at + o)
	body.redraw_cells(mn, mx)


static func _drop_if_empty(b: Batch) -> void:
	if b.systems.is_empty() and _batches.erase(b.key):
		RenderingServer.free_rid(b.instance)


func _sector_of(p: Vector3) -> Vector3i:
	return Vector3i((p / SECTOR_M).round())


func _in_sector(p: Vector3) -> bool:
	var d := (p - Vector3(_sector) * SECTOR_M).abs()
	return maxf(d.x, maxf(d.y, d.z)) <= SECTOR_M * 0.5 + SECTOR_SLACK_M


## Hands every transform of this body to its batches; `jumped` shows them there at once, without interpolation.
func _write_instances(jumped := false) -> void:
	for group: String in _mounts.keys():
		var list: Array = _mounts[group]
		if list.is_empty():
			continue
		var parts: Array = (list[0] as Mount).parts
		for part in parts.size():
			var b := _drawn.get(parts[part] as String, null) as Batch
			if b != null:
				var mm := b.mm
				for m: Mount in list:
					mm.set_instance_transform(m.slot[part], _xf * m.xf[part])
					if jumped:
						mm.reset_instance_physics_interpolation(m.slot[part])


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_TRANSFORM_CHANGED:
			if _drawn.is_empty():
				return
			if _moved_tick != Engine.get_physics_frames():
				_moved_tick = Engine.get_physics_frames()
				_prev = _xf
			_xf = global_transform
			if _in_sector(_xf.origin):
				_write_instances()
			else:
				_redraw()
		NOTIFICATION_RESET_PHYSICS_INTERPOLATION:
			if not _drawn.is_empty():
				_xf = global_transform
				_moved_tick = -1
				_write_instances(true)
		NOTIFICATION_ENTER_WORLD, NOTIFICATION_VISIBILITY_CHANGED:
			_redraw()
		NOTIFICATION_EXIT_WORLD:
			for pk: String in _drawn.keys():
				_leave(pk)


## The build mode fades and unfades the ship it looks past; transparency changes send no notification.
func _process(_delta: float) -> void:
	if _fade.transparency != _faded:
		_faded = _fade.transparency
		_redraw()
	if _modelled:
		_check_far()


## Near or far meshes of the modelled parts, by the camera's distance to the body's hull (all of a body at once).
func _check_far() -> void:
	if not is_inside_tree() or body == null or body.grid == null:
		return
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var half := Vector3(body.grid.sx, body.grid.sy, body.grid.sz) * body.voxel_size * 0.5
	var d := cam.global_position.distance_to(body.to_global(body.origin_offset + half)) - half.length()
	var far := d > PartModels.FAR_M + (-PartModels.FAR_SLACK_M if _far else PartModels.FAR_SLACK_M)
	if far == _far:
		return
	for pk: String in _drawn.keys():
		if pk.begins_with(PartModels.PREFIX):
			_leave(pk)
	_far = far
	for group: String in _mounts.keys():
		for m: Mount in (_mounts[group] as Array):
			if m.model != null:
				m.parts = m.model.far if far else m.model.near
				_pose(m)
	_redraw()


## Kit material per surface by name (metal, accent, glow); thruster glow gets the engine-driven shader.
func _apply_materials(dup: Mesh, src: Mesh, key: String) -> void:
	for s in src.get_surface_count():
		dup.surface_set_material(s, part_material(src, s, key, body.faction))


## Material of surface `surface` of a part mesh of mount `key` for kit `faction` (also used by the look sheets).
static func part_material(src: Mesh, surface: int, key: String, faction: int) -> Material:
	var kit := FactionKits.get_kit(faction)
	var function_role: int = FUNCTION_ROLE[key]
	var role := MeshSlots.surface_role(src, surface, function_role)
	if role == function_role and key.begins_with("thruster"):
		return _engine_material(faction)
	if role == function_role and GLOW_KEYS.has(key) and MeshSlots.surface_is_glow(src, surface):
		return _glow_material(function_role, kit)
	return kit.mesh_material(role)


## Solid lit material of a weapon or emitter glow surface in the function colour (laser lens red, rail strip and
## shield cap cyan, launcher hatches amber). The kit tile's sparse glow mask is too faint for a small lens. HDR
## capped: energy 2.0 at most, so bloom stays a halo (docs/plan-combat-2.md, risks "visual noise").
static func _glow_material(role: int, kit: FactionKit) -> Material:
	var energy := clampf(1.6 * Tuning.g().look_emission_energy * kit.emission_energy / FactionKit.REFERENCE_ENERGY / 2.5, 0.8, 2.0)
	var ck := "%d_%d_%.2f" % [role, kit.id, energy]
	if _glow_mats.has(ck):
		return _glow_mats[ck] as Material
	var c: Color = Roles.GLOW_COLOUR.get(role, Color(1, 1, 1)) as Color
	var m := StandardMaterial3D.new()
	m.albedo_color = c.darkened(0.75)
	m.emission_enabled = true
	m.emission = c
	m.emission_energy_multiplier = energy
	m.roughness = 0.5
	_glow_mats[ck] = m
	return m


static func _engine_material(faction: int) -> Material:
	if _engine_mats.has(faction):
		return _engine_mats[faction] as Material
	if _engine_shader == null:
		_engine_shader = Shader.new()
		_engine_shader.code = _ENGINE_SHADER
	var kit := FactionKits.get_kit(faction)
	var m := ShaderMaterial.new()
	m.shader = _engine_shader
	m.set_shader_parameter("glow_colour", Roles.GLOW_COLOUR[Roles.THRUSTER] as Color)
	m.set_shader_parameter("energy", kit.emission_energy)
	_engine_mats[faction] = m
	return m


## Poses one mount and hands its transforms to the batches.
func _write(m: Mount) -> void:
	_pose(m)
	for part in m.parts.size():
		if m.slot[part] >= 0:
			(_drawn[m.parts[part]] as Batch).mm.set_instance_transform(m.slot[part], _xf * m.xf[part])
	m.written_yaw = m.yaw
	m.written_pitch = m.pitch


## Body-local transforms of the parts from the mount's turn (or a hangar's door).
func _pose(m: Mount) -> void:
	if m.model != null:
		_pose_model(m)
		return
	if HANGAR_KEYS.has(m.key):
		_pose_hangar(m)
		return
	var sc := Vector3(m.scale, m.scale, m.scale)
	var base_basis := m.basis * Basis(Vector3.UP, m.yaw)
	m.xf[0] = Transform3D(base_basis.scaled_local(sc), m.base_pos)
	if (PARTS[m.key] as Array).size() > 1:
		var bb := base_basis * Basis(Vector3.RIGHT, m.pitch)
		m.xf[1] = Transform3D(bb.scaled_local(sc), m.barrel_pos)


## The parts of a mount's model by their object name.
func _pose_model(m: Mount) -> void:
	for part in m.parts.size():
		m.xf[part] = _model_xf(m, (m.parts[part] as String).get_slice("/", 1), _centre_local(m.index))


## Transform of model object `name` of a mount whose anchor cell is centred at `centre`: "base" and "far" stand on the cell,
## "yaw" turns on the pivot, "pitch" also tips on its own, a door leaf folds about its outer edge like a hangar's.
static func _model_xf(m: Mount, name: String, centre: Vector3) -> Transform3D:
	var sc := Vector3(m.scale, m.scale, m.scale)
	var yawed := m.basis * Basis(Vector3.UP, m.yaw)
	match name:
		"yaw":
			return Transform3D(yawed.scaled_local(sc), m.base_pos)
		"pitch":
			return Transform3D((yawed * Basis(Vector3.RIGHT, m.pitch)).scaled_local(sc), m.barrel_pos)
		"door_l", "door_r":
			var side := -1.0 if name == "door_l" else 1.0
			var fold := m.basis.scaled_local(Vector3(m.scale * lerpf(1.0, DOOR_FOLDED, m.open), m.scale, m.scale))
			var edge := Vector3(side * PartModels.door_x(m.id) * m.scale, 0.0, 0.0)
			return Transform3D(fold, m.base_pos + m.basis * edge)
	return Transform3D(m.basis.scaled_local(sc), centre)


## The near objects of anchor `id`'s model at rest as [mesh, transform around the centre of its anchor cell]: what the build
## mode's ghost shows.
static func model_at_rest(id: int, rot: int, vs: float) -> Array[Array]:
	var model := PartModels.get_model(id)
	var m := Mount.new()
	_place(m, id, Modules.mount_key(id), rot, Vector3.ZERO, vs, model)
	var out: Array[Array] = []
	for part in model.near:
		out.append([model.mesh_of(part), _model_xf(m, part.get_slice("/", 1), Vector3.ZERO)])
	return out


## Frame and leaves of a hangar. A leaf's origin is its outer edge on the opening; the fold scales its X about that edge.
func _pose_hangar(m: Mount) -> void:
	var sc := Vector3(m.scale, m.scale, m.scale)
	m.xf[0] = Transform3D(m.basis.scaled_local(sc), m.base_pos)
	var hw: float = MountMeshes.hangar_dims(m.key)[0]
	var fold := lerpf(1.0, DOOR_FOLDED, m.open)
	var lb := m.basis.scaled_local(Vector3(m.scale * fold, m.scale, m.scale))
	m.xf[1] = Transform3D(lb, m.base_pos + m.basis * Vector3(-hw * m.scale, 0.0, 0.0))
	m.xf[2] = Transform3D(lb, m.base_pos + m.basis * Vector3(hw * m.scale, 0.0, 0.0))


## Moves the doors towards their target; closes a door whose hold ran out. Keeps the physics tick on only while something moves.
func _step_doors(delta: float) -> void:
	var busy := false
	var step := delta / DOOR_FOLD_S
	for m: Mount in _hangar_mounts:
		if m.hold > 0.0:
			m.hold -= delta
			if m.hold <= 0.0:
				m.open_target = 0.0
		if absf(m.open - m.open_target) > 1e-5:
			m.open = move_toward(m.open, m.open_target, step)
			_write(m)
		if m.open_target > 0.0 or absf(m.open - m.open_target) > 1e-5:
			busy = true
	_doors_active = busy
	if not busy and not _aimable_any:
		set_physics_process(false)


# --- aiming -----------------------------------------------------------------------------------

## Aiming runs on the physics tick: the mount MultiMeshes are physics-interpolated like their body, and
## writing their transforms from _process triggers Godot's "interpolation triggered from outside physics
## process" warning (and would fight the interpolation).
func _physics_process(delta: float) -> void:
	advance(delta)


## Moves every aimable mount whose update is due (`mount_aim_hz`, staggered by the initial phase).
## Public so tests can step deterministically.
func advance(delta: float) -> void:
	if body == null or body.grid == null:
		return
	if _doors_active:
		_step_doors(delta)
	var t := Tuning.g()
	var period := 1.0 / maxf(t.mount_aim_hz, 1.0)
	var have_cam := false
	var cam_pos := Vector3.ZERO
	if is_inside_tree():
		var cam := get_viewport().get_camera_3d()
		if cam != null:
			have_cam = true
			cam_pos = cam.global_position
	var vis2 := t.mount_visible_m * t.mount_visible_m
	var rate := deg_to_rad(t.mount_turn_deg)
	for group: String in _mounts.keys():
		var list: Array = _mounts[group]
		if list.is_empty() or not LIMITS.has((list[0] as Mount).key):
			continue
		var key: String = (list[0] as Mount).key
		for m: Mount in list:
			m.acc += delta
			if m.acc < period - 1e-6:
				continue
			var dt := m.acc
			m.acc = 0.0
			var shown := true
			if have_cam:
				shown = cam_pos.distance_squared_to(body.to_global(m.base_pos)) <= vis2
			var aim: Variant = _aims.get(m.pos_key, null)
			var step := rate * dt
			if not body.grid.items.is_empty():
				var item := body.grid.items.get(body.grid.coords(m.index), "") as String
				if item != "":
					step *= Items.derive(item).mult("turn_deg")
			if aim == null:
				if not shown:
					continue
				if not REST_KEYS.has(key):
					m.yaw = wrapf(m.yaw + deg_to_rad(SWEEP_DEG_S) * dt, -PI, PI)
					m.pitch = move_toward(m.pitch, deg_to_rad(SWEEP_PITCH_DEG), step)
				else:
					if absf(m.yaw) < _SETTLED_RAD and absf(m.pitch) < _SETTLED_RAD and absf(m.written_yaw - m.yaw) < _SETTLED_RAD:
						continue
					m.yaw = move_toward(m.yaw, 0.0, step)
					m.pitch = move_toward(m.pitch, 0.0, step)
			else:
				var d := _wanted_local(m, aim as Vector3)
				if d.length_squared() > 1e-12:
					var lim: Array = LIMITS[key]
					var flat := Vector2(d.x, d.z).length()
					var want_pitch := clampf(atan2(d.y, flat), deg_to_rad(lim[0] as float), deg_to_rad(lim[1] as float))
					var ylim := deg_to_rad(lim[2] as float)
					var want_yaw := clampf(atan2(-d.x, -d.z), -ylim, ylim) if ylim < PI else atan2(-d.x, -d.z)
					if flat < 0.02 * d.y:
						want_yaw = m.yaw  # straight out of the socket every turn points the same way: noise would pick one
					m.yaw = wrapf(m.yaw + clampf(angle_difference(m.yaw, want_yaw), -step, step), -PI, PI)
					m.pitch += clampf(want_pitch - m.pitch, -step, step)
			if shown and (absf(m.yaw - m.written_yaw) > _SETTLED_RAD or absf(m.pitch - m.written_pitch) > _SETTLED_RAD):
				_write(m)
				transform_writes += 1
