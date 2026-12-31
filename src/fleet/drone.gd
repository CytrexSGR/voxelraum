class_name Drone
extends Ship
## A hangar drone: a small ship that fights near its carrier and docks again (docs/plan-hangar.md, stage 2(a), track B).
## Built in code (CORE, hull, two thrusters, one weapon of the kind in data/combat/drones.json), flown by a `DronePilot`,
## owned by the `HangarSystem` of its carrier. Never saved (D3), never counted for kill rewards of its own (an uncrewed hull
## has no shuttle), and a kill it makes is the owner's kill (`Wingmen.credited`, D7).

const DATA_PATH := "res://data/combat/drones.json"
const DEAD_LIFE_S := 6.0
const GROUP := "hangar_drones"

## The body whose hangar launched this drone.
var carrier: VoxelBody = null
## Key into data/combat/drones.json `kinds` ("combat", "interceptor").
var kind := ""
## The hangar system that owns the drone; null once it is gone or the drone is adrift.
var home: HangarSystem = null
## The anchor cell (grid index) of the bay the drone belongs to; follows a re-homing.
var bay_idx := -1
## Set by the hangar system: fly home and dock.
var recall := false
## Set by the hangar system when the bay is lost and no other hangar has room (D8): the drone fights on and breaks up.
var orphaned := false
var pilot: DronePilot = null

var _dead_t := 0.0

static var _data: Dictionary = {}
static var _data_loaded := false


## data/combat/drones.json: {"kinds": {...}, "hangars": {...}}.
static func data() -> Dictionary:
	if not _data_loaded:
		_data_loaded = true
		var f := FileAccess.open(DATA_PATH, FileAccess.READ)
		if f != null:
			var parsed: Variant = JSON.parse_string(f.get_as_text())
			if parsed is Dictionary:
				_data = parsed as Dictionary
	return _data


## The drones one hangar of `mount_key` ("hangar_s", "hangar_m") holds, one kind name per slot, kinds in file order
## (combat before interceptor). Empty for anything else.
static func mix(mount_key: String) -> Array[String]:
	var out: Array[String] = []
	var hangars: Variant = data().get("hangars", {})
	if not (hangars is Dictionary):
		return out
	var row: Variant = (hangars as Dictionary).get(mount_key, {})
	if not (row is Dictionary):
		return out
	for k: Variant in (row as Dictionary):
		var n := (row as Dictionary)[k] as int
		for i in n:
			out.append(str(k))
	return out


## The weapon def id of a drone kind ("cannon_s", "pd_s"), "" when the kind is unknown.
static func weapon_id(drone_kind: String) -> String:
	var kinds: Variant = data().get("kinds", {})
	if not (kinds is Dictionary):
		return ""
	var row: Variant = (kinds as Dictionary).get(drone_kind, null)
	if not (row is Dictionary):
		return ""
	return str((row as Dictionary).get("weapon", ""))


## The weapon block of a drone kind, 0 when the kind is unknown.
static func weapon_block(drone_kind: String) -> int:
	var def := Weapons.get_def(weapon_id(drone_kind))
	return Blocks.id_by_name(def.block_name) if def != null else 0


## The small blueprint of a drone kind (the same dictionary `Ship.setup_ship` takes): a 5 x 3 x 8 hull of 0.5 m voxels, nose at z = 0,
## the weapon on top at z = 2, the CORE amidships, two THRUSTER cells at the back of the wings. Empty for an unknown kind.
static func blueprint(drone_kind: String) -> Dictionary:
	var wid := weapon_block(drone_kind)
	if wid <= 0:
		return {}
	var g := VoxelGrid.new(5, 3, 8)
	for z in range(0, 7):
		_put(g, 2, 1, z, Blocks.ARMOR if z == 0 else Blocks.HULL)
	_put(g, 2, 1, 3, Blocks.CORE)
	for x: int in [1, 3]:
		_put(g, x, 1, 3, Blocks.HULL)
		_put(g, x, 1, 4, Blocks.HULL)
		_put(g, x, 1, 5, Blocks.THRUSTER)
	_put(g, 0, 1, 4, Blocks.ACCENT)
	_put(g, 4, 1, 4, Blocks.ACCENT)
	Modules.stamp(g, Vector3i(2, 2, 2), wid, 0)
	return {"grid": g, "voxel_size": 0.5, "cockpit": Vector3(2.5, 1.5, 3.5)}


static func _put(g: VoxelGrid, x: int, y: int, z: int, id: int) -> void:
	g.set_at(x, y, z, id, Blocks.default_shade(id))


## A drone of `drone_kind` for `carrier_body` under `parent` at `xf`, flying with `vel`. The team is the carrier's; the world cap and
## the slot are the hangar system's business. Null for an unknown kind.
static func spawn(parent: Node, carrier_body: VoxelBody, drone_kind: String, xf: Transform3D, vel: Vector3) -> Drone:
	var bp := blueprint(drone_kind)
	if bp.is_empty():
		return null
	var t := Tuning.g()
	var team_id := Combat.team_of(carrier_body)
	if team_id < 0:
		team_id = Teams.PLAYER
	var d := Drone.new()
	d.carrier = carrier_body
	d.kind = drone_kind
	if "faction_id" in carrier_body:
		d.faction_id = str(carrier_body.get("faction_id"))
	d.setup_ship(bp, team_id)   # before the tree: Jolt builds the compound shape once on entry (see Fleet.spawn)
	d.speed_mult = t.drone_speed_mult
	d.dmg_scale = t.pirate_dmg_scale
	d.mode = Ship.Mode.COMBAT
	d.class_id = "drone"
	parent.add_child(d)
	d.global_transform = xf
	d.linear_velocity = vel
	d.reset_physics_interpolation()
	d.add_to_group(GROUP)
	d.add_collision_exception_with(carrier_body)
	MountSystem.attach(d)
	PropRenderer.attach(d)
	Combat.dress(d)
	if d.grid.count_of(Blocks.PD_S) > 0:
		var ts := TurretSystem.new()
		ts.name = "TurretSystem"
		ts.owner_body = d
		ts.team = team_id
		ts.dmg_scale = t.npc_turret_scale
		d.add_child(ts)
	var p := DronePilot.new()
	p.name = "DronePilot"
	d.add_child(p)
	p.bind(d)
	d.pilot = p
	d.died.connect(d._on_died)
	return d


## Number of live drones in the tree of `n` (all carriers): the world cap of D9 counts these.
static func alive_count(n: Node) -> int:
	var c := 0
	for m: Node in n.get_tree().get_nodes_in_group(GROUP):
		var d := m as Drone
		if d != null and d.alive and not d.is_queued_for_deletion():
			c += 1
	return c


func _physics_process(delta: float) -> void:
	super._physics_process(delta)
	if not alive:
		_dead_t += delta
		if _dead_t >= DEAD_LIFE_S and not is_queued_for_deletion():
			queue_free()


## The death burst and bang, when a Main is there to draw them. No `Main._on_ship_died`: that one would eject a crew shuttle and
## report a ship kill for a hull that has no crew (and its victim side is reported by the ship the drone shot at).
func _on_died() -> void:
	recall = false
	cmd_fire = false
	var m := get_tree().current_scene as Main if is_inside_tree() else null
	if m == null or m.fx == null:
		return
	var pos := com_world() if grid != null and grid.count > 0 else global_position
	m.fx.burst(pos, Color(1.0, 0.6, 0.2), 24, 12.0)
	if m.sfx != null:
		m.sfx.play_at("explode", pos, 0.0)
