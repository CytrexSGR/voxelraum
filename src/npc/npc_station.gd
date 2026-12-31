class_name NpcStation
extends VoxelBody
## A station of an NPC faction (trade post, shipyard, outpost), a pirate nest or a wreck. Static trimesh body
## in the faction's kit, built by `StationComposer`. Invulnerable, except the NEST: it has turrets (team 1)
## and emits `destroyed` when its core is gone. A WRECK is scanned from a distance once per id.

## OWN is an outpost of the player (`Outposts`): no `NpcStation` is ever built with it, only entries carry it.
enum Kind { TRADE_POST, SHIPYARD, OUTPOST, NEST, WRECK, OWN }

signal destroyed

var station_id := ""
var kind := 0
var faction_id := ""
var system_id := -1
var entry: Dictionary = {}
## Large stations (entry "size" 1) offer more.
var large := false
var turrets: TurretSystem = null
## Team for `Combat` (docs/plan-faction-sim.md decision 8): nest 1, faction stations `Teams.of_faction`, -1 until
## `setup_npc` ran (no team, every team damages it like before).
var team := -1

## Injected by the world (P1); without them the wreck falls back to the running scene's `player`/`state`/`events`.
var scanner: Ship = null
var state: GameState = null
var events: WorldEvents = null

var _alive := true
var _scan_t := 0.0
var _scan_done := false


## K1: raises the turrets of a composed faction station grid to the sim's per-station floor (`entry["min_turrets"]`,
## `ClassPower.min_turrets_for` of the system owner), so the station you fly to defends like the one the sim raids.
## Nests and wrecks are left alone. Idempotent (a grid at the floor gets nothing); `entry["composed_turrets"]` keeps the count before the floor. Pure on
## the grid, so a worker may call it right after `StationComposer.compose`.
static func apply_floor(e: Dictionary, g: VoxelGrid) -> void:
	var k := e.get("kind", 0) as int
	if k == Kind.NEST or k == Kind.WRECK:
		return
	if not e.has("composed_turrets"):
		e["composed_turrets"] = Modules.anchors(g, Blocks.TURRET).size()   # the same for every rebuild of the seed
	StationComposer.add_floor_turrets(g, roundi(e.get("min_turrets", 0.0) as float), e.get("seed", 0) as int)


## Stage 2(a) (docs/plan-hangar.md D11): a pirate nest carries `npc_hangars` HANGAR_S blocks. Idempotent (a grid that has them gets
## nothing), deterministic and pure on the grid like `apply_floor`. Other kinds get none. Returns the number added.
static func apply_nest_hangars(e: Dictionary, g: VoxelGrid) -> int:
	if (e.get("kind", 0) as int) != Kind.NEST:
		return 0
	var have := Modules.anchors(g, Blocks.HANGAR_S).size()
	var added := 0
	while have + added < Tuning.g().npc_hangars:
		if not ShipFitter.place_hangar(g, Blocks.HANGAR_S):
			break
		added += 1
	return added


## The `StationComposer.compose` size of an entry. A landmark keeps its entry "size" (services, defence and the sim read
## that) and is only built bigger.
static func compose_size(e: Dictionary) -> int:
	return StationComposer.LANDMARK if (e.get("landmark", false) as bool) else (e.get("size", 0) as int)


## Takes an entry of `SystemDef.stations` and the composed grid.
func setup_npc(e: Dictionary, g: VoxelGrid) -> void:
	entry = e
	apply_floor(e, g)
	apply_nest_hangars(e, g)
	station_id = e.get("id", "") as String
	kind = e.get("kind", 0) as int
	faction_id = e.get("faction", "") as String
	large = (e.get("size", 0) as int) >= 1
	_alive = true
	faction = FactionKits.PIRATE if faction_id == "pirates" else Gate.kit_of(faction_id)
	transform = Transform3D(Basis(Vector3.UP, e.get("yaw", 0.0) as float), e.get("pos", Vector3.ZERO) as Vector3)
	# A landmark is built of bigger cells, and its thousand chunks over the next frames; anything smaller is there at once.
	var big := e.get("landmark", false) as bool
	setup(g, LandmarkComposer.VOXEL if big else 1.0, true, not big)
	anchor = g.first_of(Blocks.CORE)
	MountSystem.attach(self)
	# Props and beacons only dress the hull: on a landmark they cost as much again as the rest, so they follow a frame later.
	if big and is_inside_tree():
		get_tree().process_frame.connect(_dress, CONNECT_ONE_SHOT)
	else:
		_dress()
	team = Teams.PIRATES if kind == Kind.NEST else Teams.of_faction(faction_id)
	if kind == Kind.NEST and turrets == null:
		turrets = TurretSystem.new()
		turrets.name = "TurretSystem"
		turrets.owner_body = self
		turrets.team = 1
		add_child(turrets)
		# D11: the nest launches its drones at the player who comes near (HangarSystem, track B); inert without a hangar block.
		HangarSystem.attach(self)
		SubsystemWatch.attach(self)
	elif kind != Kind.NEST and kind != Kind.WRECK:
		_setup_defence()
	if kind == Kind.WRECK:
		set_physics_process(true)
	if state != null and kind == Kind.WRECK and state.scanned.has(station_id):
		_scan_done = true


func _dress() -> void:
	PropRenderer.attach(self)
	if kind != Kind.WRECK:
		StationBeacons.attach(self)


## Distance from the station centre within which `ship` counts as docked.
func dock_range(ship: Ship = null) -> float:
	return Tuning.g().dock_range + _radius() + Station.dock_extra(ship)


func _radius() -> float:
	if grid == null:
		return 0.0
	# Half the diagonal for a landmark: a quarter of it would end the dock range inside its hull.
	var share := 0.5 if (entry.get("landmark", false) as bool) else 0.25
	return Vector3(grid.sx, grid.sy, grid.sz).length() * share * voxel_size


func is_docked(ship: Ship) -> bool:
	# A spawned one (creative mode) is no place of the galaxy: no market, no menu, nothing to dock at.
	if ship == null or kind == Kind.NEST or kind == Kind.WRECK or has_meta(Spawner.TAG):
		return false
	return ship.centre_world().distance_to(global_position) <= dock_range(ship)


## Service names this station offers.
func services() -> PackedStringArray:
	var s := PackedStringArray()
	match kind:
		Kind.TRADE_POST:
			s.append("trade")
		Kind.SHIPYARD:
			s.append_array(PackedStringArray(["repair", "kits", "blueprints", "trade"]))
		Kind.OUTPOST:
			s.append_array(PackedStringArray(["missions", "blueprints"]))
			if large:
				s.append("trade")
	return s


# --- damage ------------------------------------------------------------------------------

func damage_sphere(world_pos: Vector3, radius: float, amount: float, mult_hull: float, mult_rock: float, source: Node = null) -> PackedByteArray:
	if kind != Kind.NEST:
		return PackedByteArray()
	return super.damage_sphere(world_pos, radius, amount, mult_hull, mult_rock, source)


## Typed damage (Combat 2 beams, blasts) bypasses `damage_sphere`; only a nest can be hurt.
func damage_typed(world_pos: Vector3, radius: float, amount: float, dtype: int, source: Node = null, rock_mult: float = -1.0) -> PackedByteArray:
	if kind != Kind.NEST:
		return PackedByteArray()
	return super.damage_typed(world_pos, radius, amount, dtype, source, rock_mult)


func _on_voxels_changed() -> void:
	if kind != Kind.NEST:
		return
	anchor = grid.first_of(Blocks.CORE)
	if _alive and anchor < 0:
		_alive = false
		destroyed.emit()


# --- wreck scan --------------------------------------------------------------------------

func _needs_tick() -> bool:
	return kind == Kind.WRECK and not _scan_done


func _physics_process(delta: float) -> void:
	super._physics_process(delta)
	if kind == Kind.WRECK and not _scan_done:
		tick_scan(delta)


## 0..1 progress of the wreck scan.
func scan_progress() -> float:
	if _scan_done:
		return 1.0
	return clampf(_scan_t / maxf(Tuning.g().scan_time_s, 0.01), 0.0, 1.0)


## Advances the scan by `delta` while the scanner is within `scan_range`; completes it once per id.
func tick_scan(delta: float) -> void:
	if kind != Kind.WRECK or _scan_done:
		return
	var ship := _scanner()
	if ship == null or not ship.alive:
		return
	var st := _state()
	if st != null and st.scanned.has(station_id):
		_scan_done = true
		return
	if ship.global_position.distance_to(global_position) > Tuning.g().scan_range:
		_scan_t = maxf(_scan_t - delta, 0.0)
		return
	_scan_t += delta
	if _scan_t < Tuning.g().scan_time_s:
		return
	if ship.goods_room() < 1.0 - 0.0001:
		_scan_t = Tuning.g().scan_time_s
		_notify("Hold full: free some space to store the scan data.")
		return
	ship.put_goods(Economy.SCAN_DATA, 1.0)
	_scan_done = true
	if st != null:
		st.scanned[station_id] = true
		st.scans_unsold.append(station_id)
	var ev := _events()
	if ev != null:
		ev.wreck_scanned.emit(station_id)
		ev.notify.emit("Wreck scanned: scan data stored.", 0, "")


var _full_note_t := 0.0


func _notify(text: String) -> void:
	var now := Time.get_ticks_msec() * 0.001
	if now - _full_note_t < 4.0:
		return
	_full_note_t = now
	var ev := _events()
	if ev != null:
		ev.notify.emit(text, 1, "")


func _scanner() -> Ship:
	if scanner != null:
		return scanner
	var sc := get_tree().current_scene if is_inside_tree() else null
	if sc != null:
		return sc.get("player") as Ship
	return null


func _state() -> GameState:
	if state != null:
		return state
	var sc := get_tree().current_scene if is_inside_tree() else null
	if sc != null:
		return sc.get("state") as GameState
	return null


func _events() -> WorldEvents:
	if events != null:
		return events
	var sc := get_tree().current_scene if is_inside_tree() else null
	if sc != null:
		return sc.get("events") as WorldEvents
	return null


# --- faction simulation (docs/plan-faction-sim.md decisions 4 and 8) ---------------------------------

## Hit points of the whole condition pool (all damage that is not shield): `hp_pool` falls by amount / POOL_HP.
## Proposed Tuning knob `station_pool_hp`, F7 sets it against the live fit set.
const POOL_HP := 2500.0
## Below this condition the station smokes and its lights flicker.
const SMOKE_BELOW := 0.5
## In a raid all guns of a station together fire as hard as this many, however many it carries: a dozen at full
## strength would let nobody through.
const RAID_FIRE := 1.0

## Turrets of a faction station: offline from the last index down as the pool falls (decision 4), silent unless the
## station defends (`set_defence_active`).
class OfflineTurrets extends TurretSystem:
	var online := -1
	var active := false

	## A raided station leaves no place to stand off: its guns reach as far as a raid is declared from.
	func _range_of(k: int, def: WeaponDef) -> float:
		var st := owner_body as NpcStation
		var reach := super(k, def)
		return maxf(reach, StationRaid.RANGE_M) if st != null and st.raid_declared else reach

	func _step(k: int, delta: float) -> void:
		if not active or (online >= 0 and k >= online):
			if _targets[k] != null:
				_drop(k)
			return
		super._step(k, delta)


## Condition pool of this station, 1 = intact (all NPC stations of a system together are `station_hp` in the sim).
var hp_pool := 1.0
var _combat_bound: Combat = null
var _smoke: CPUParticles3D = null
var _defend_forced := false
## Turrets that count for the condition model (-1 all). After an owner change the floor can drop (independent 6 ->
## owned 1): the turrets above max(composed, floor) stay in the hull but stay offline, as the sim no longer has them.
var turret_cap := -1
## A raid (`StationRaid`): the damage to the condition is divided by `raid_divisor` while it runs; what the player took
## off without a declared one, whether his first hit cost him standing, and whether he has raided it. All of this visit.
var raid_divisor := 1.0
var raid_loss := 0.0
var raid_charged := false
var raid_warned_at := -1.0   # world time of the warning for his first hits, and of his last hit
var raid_hit_at := -1.0
var raid_declared := false


## The sim's per-station floor changed (owner change, `ClassPower.min_turrets_for`): caps the online turrets.
func set_min_turrets(floor_turrets: float) -> void:
	entry["min_turrets"] = floor_turrets
	if kind == Kind.NEST or kind == Kind.WRECK:
		return
	turret_cap = maxi(entry.get("composed_turrets", 0) as int, roundi(floor_turrets))
	set_condition(hp_pool)


## Condition 0..1: turrets go offline (turret k of n below 1 - k/n), below `SMOKE_BELOW` smoke and fire show.
func set_condition(hp: float) -> void:
	hp_pool = clampf(hp, 0.0, 1.0)
	if turrets != null:
		(turrets as OfflineTurrets).online = _online_turrets()
	_update_smoke()


## A raid on this station was declared: for the rest of the visit its guns reach farther and fire as a raid meets them.
func arm_against_raid() -> void:
	raid_declared = true
	if turrets != null:
		var n := turret_total() if turret_cap < 0 else mini(turret_total(), turret_cap)
		(turrets as TurretSystem).dmg_scale = raid_gun_damage(n)


## The damage scale of each of `guns` turrets of a raided station.
static func raid_gun_damage(guns: int) -> float:
	return RAID_FIRE / maxi(guns, 1)


## Takes `amount` of damage off the pool.
func drain(amount: float) -> void:
	if kind == Kind.NEST or kind == Kind.WRECK or amount <= 0.0:
		return
	set_condition(hp_pool - amount / POOL_HP)


## Number of turret anchors the station has (0 without a turret system).
func turret_total() -> int:
	return turrets.turret_count() if turrets != null else 0


## Turrets still firing at the current condition: n - ceil(n (1 - hp)) + 1 (turret k of n, k = 1..n, is offline
## below 1 - k/n, so the last one holds until the pool is empty), 0 at an empty pool.
func _online_turrets() -> int:
	var n := turret_total() if turret_cap < 0 else mini(turret_total(), turret_cap)
	if n == 0 or hp_pool >= 1.0:
		return n
	if hp_pool <= 0.0:
		return 0
	return clampi(n - ceili(float(n) * (1.0 - hp_pool) - 1e-6) + 1, 0, n)


func turrets_online() -> int:
	return _online_turrets()


## Whether the station turrets shoot. They always do once `Teams` is installed (F4); before that only while a
## live battle holds them on (`LiveBattle`), with `side_team` as their team so they never shoot the player.
func set_defence_active(on: bool, side_team := -1) -> void:
	_defend_forced = on
	if turrets == null:
		return
	var ot := turrets as OfflineTurrets
	ot.active = on or Teams.installed()
	if side_team >= 0 and not Teams.installed():
		ot.team = side_team
	elif Teams.installed():
		ot.team = team
	ot.online = _online_turrets()
	ot.set_physics_process(ot.active)


func _setup_defence() -> void:
	Combat.dress(self)
	if Modules.anchors(grid, Blocks.TURRET).size() > 0 or grid.count_of(Blocks.PD_S) > 0:
		var ot := OfflineTurrets.new()
		ot.name = "TurretSystem"
		ot.owner_body = self
		ot.team = team
		ot.set_physics_process(false)
		turrets = ot
		add_child(ot)
		set_defence_active(false)
	_bind_combat()


func _bind_combat() -> void:
	var c := Combat.current
	if c == null or c == _combat_bound:
		return
	_combat_bound = c
	c.hit_landed.connect(_on_hit_landed)


func _exit_tree() -> void:
	if _combat_bound != null and is_instance_valid(_combat_bound) and _combat_bound.hit_landed.is_connected(_on_hit_landed):
		_combat_bound.hit_landed.disconnect(_on_hit_landed)
	_combat_bound = null


## Every hit counts: the shield holds it off the condition, not off the player's conscience (`StationRaid.note_hit`).
func _on_hit_landed(source: Node, target: VoxelBody, layer: int, amount: float, _pos: Vector3) -> void:
	if target != self or _turret_stray(source):
		return
	var before := hp_pool
	if layer != Damage.Layer.SHIELD:
		drain(amount / raid_divisor)
	StationRaid.note_hit(self, source, before - hp_pool)


## A shot of the player's side's turrets that hit while he does not raid this station: meant for somebody else, so it
## takes nothing off and is no first hit. In a battle for the system it counts as ever.
func _turret_stray(source: Node) -> bool:
	var ship := source as Ship
	var space := get_parent() as SystemSpace
	if ship == null or ship.team != Teams.PLAYER or Combat.current == null or not Combat.current.turret_hit or space == null \
			or space.main == null:
		return false
	var m := space.main
	return not (m.live != null and m.live.is_active()) and not (m.station_raid != null and m.station_raid.raiding(self))


func _update_smoke() -> void:
	var want := hp_pool < SMOKE_BELOW and kind != Kind.NEST and kind != Kind.WRECK
	if want and _smoke == null and is_inside_tree():
		_smoke = CPUParticles3D.new()
		_smoke.name = "Smoke"
		_smoke.amount = 40
		_smoke.lifetime = 4.0
		_smoke.direction = Vector3.UP
		_smoke.spread = 25.0
		_smoke.initial_velocity_min = 6.0
		_smoke.initial_velocity_max = 14.0
		_smoke.gravity = Vector3.ZERO
		_smoke.scale_amount_min = 3.0
		_smoke.scale_amount_max = 9.0
		_smoke.color = Color(0.25, 0.22, 0.2, 0.7)
		var m := SphereMesh.new()
		m.radius = 0.5
		m.height = 1.0
		m.radial_segments = 6
		m.rings = 3
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.vertex_color_use_as_albedo = true
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.material = mat
		_smoke.mesh = m
		add_child(_smoke)
		_smoke.position = Vector3.UP * _radius() * 0.5
	if _smoke != null:
		_smoke.emitting = want
