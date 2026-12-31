class_name Combat
extends Node3D
## Facade of Combat 2: beam resolution, typed hits with shields, pooled projectiles and missiles
## (docs/plan-combat-2.md, decisions 1 and 5). C0: complete facade, the pools and shields are stubs.

static var current: Combat

signal hit_landed(source: Node, target: VoxelBody, layer: int, amount: float, pos: Vector3)

## True while a turret's shot is being fired (the pools remember it), and while such a shot lands (`turret_hit`): a
## turret's stray is no attack on a station in peace (`NpcStation`).
static var turret_firing := false
var turret_hit := false
signal fired(source: VoxelBody, def: WeaponDef, muzzle: Vector3, dir: Vector3)
signal missile_launched(source: VoxelBody, target: VoxelBody)
## `team` and `source` are the owner of the missile (source is null once the shooter is gone).
signal missile_destroyed(pos: Vector3, intercepted: bool, team: int, source: VoxelBody)
signal exploded(pos: Vector3, radius: float)
signal shield_hit(body: VoxelBody, pos: Vector3, collapsed: bool)

var projectiles: ProjectilePool = ProjectilePool.new()
var missiles: MissilePool = MissilePool.new()


func _enter_tree() -> void:
	current = self


func _exit_tree() -> void:
	if current == self:
		current = null


func _physics_process(delta: float) -> void:
	projectiles.step(delta)
	missiles.step(delta)


## Hooks a body into combat (shield bubble). Main._dress and Fleet.spawn call it.
static func dress(b: VoxelBody) -> void:
	ShieldSystem.attach(b)
	HangarSystem.attach(b)
	SubsystemWatch.attach(b)


## `BeamCast.sweep` result plus "shield": the ShieldSystem whose bubble is nearer than the hull contact.
func resolve_beam(world: World3D, from: Vector3, to: Vector3, radius: float, exclude: Array[RID], team: int) -> Dictionary:
	return shield_clip(BeamCast.sweep(world, from, to, radius, exclude), from, to, team)


## The hull contact `hit` of the beam from -> to, or the hostile bubble it meets before that.
func shield_clip(hit: Dictionary, from: Vector3, to: Vector3, team: int) -> Dictionary:
	var sh := ShieldSystem.first_hit(from, to, team)
	if sh.is_empty():
		return hit
	var span := from.distance_to(to)
	if not hit.is_empty() and from.distance_to(hit["position"] as Vector3) < (sh["t"] as float) * span:
		return hit
	var out: Dictionary = {"position": sh["pos"], "normal": ((sh["pos"] as Vector3) - (sh["shield"] as ShieldSystem).global_position).normalized(),
			"collider": (sh["shield"] as ShieldSystem).body, "shield": sh["shield"]}
	return out


## Team of the ship a body belongs to (split pieces follow their source), -1 for anything else.
static func team_of(b: Object) -> int:
	var vb := b as VoxelBody
	var hops := 0
	while vb != null and hops < 8:
		if vb is Ship:
			return (vb as Ship).team
		if "team" in vb:
			# Stations are VoxelBodies with their own `team`.
			return vb.get("team") as int
		vb = vb.source_body
		hops += 1
	return -1


## Typed damage on `target`: a bubble that is up and does not hold `from` takes it first
## (overflow passes), the rest goes through `damage_typed`. Same team: nothing. Emits `hit_landed`.
func apply_hit(target: VoxelBody, pos: Vector3, normal: Vector3, dtype: int, amount: float, radius: float, source: Node, team: int, from: Vector3, rock_mult := -1.0) -> PackedByteArray:
	if target == null or not is_instance_valid(target):
		return PackedByteArray()
	if team >= 0 and team_of(target) == team:
		return PackedByteArray()
	var left := amount
	var sh := target.shield
	if sh != null and is_instance_valid(sh) and sh.is_up() and not sh.holds(from):
		left = sh.absorb(amount, dtype, pos)
		if left < amount:
			hit_landed.emit(source, target, Damage.Layer.SHIELD, amount - left, pos)
			shield_hit.emit(target, pos, not sh.is_up())
		if left <= 0.0:
			return PackedByteArray()
	var layer := _layer_at(target, pos, normal)
	var destroyed := target.damage_typed(pos, radius, left, dtype, source, rock_mult)
	hit_landed.emit(source, target, layer, left, pos)
	return destroyed


## Layer of the cell at (or just behind) a hit point.
func _layer_at(b: VoxelBody, pos: Vector3, normal: Vector3) -> int:
	var g := b.grid
	if g == null:
		return Damage.Layer.HULL
	for off: float in [0.3, 0.0, 0.6]:
		var c := b.world_to_cell(pos - normal * off * b.voxel_size)
		var id := g.get_at(c.x, c.y, c.z)
		if id > 0:
			return Damage.layer_of(id)
	return Damage.Layer.HULL


func fire_projectile(def: WeaponDef, from: Vector3, vel: Vector3, team: int, shooter: VoxelBody, scale: float) -> int:
	var id := projectiles.fire(def, from, vel, team, shooter, scale)
	fired.emit(shooter, def, from, vel.normalized())
	return id


func launch_missile(def: WeaponDef, from: Vector3, dir: Vector3, inherit_v: Vector3, team: int, shooter: VoxelBody, target: VoxelBody, scale: float) -> int:
	var id := missiles.launch(def, from, dir, inherit_v, team, shooter, target, scale)
	if id >= 0:
		fired.emit(shooter, def, from, dir)
		missile_launched.emit(shooter, target)
	return id


func explode(pos: Vector3, radius: float, amount: float, team: int, source: Node) -> void:
	missiles.explode(pos, radius, amount, team, source)


func hostile_missiles(team: int, origin: Vector3, range_m: float) -> PackedInt32Array:
	return missiles.hostile(team, origin, range_m)


## [ids, positions, velocities] of the hostile missiles in range, slot order (see Missiles.hostile_state).
func hostile_missile_state(team: int, origin: Vector3, range_m: float) -> Array:
	return missiles.hostile_state(team, origin, range_m)


func missile_pos(id: int) -> Vector3:
	return missiles.pos(id)


func missile_vel(id: int) -> Vector3:
	return missiles.vel(id)


func damage_missile(id: int, amount: float) -> void:
	missiles.damage(id, amount)


func missiles_targeting(b: VoxelBody) -> int:
	return missiles.targeting(b)


## Nothing already fired arrives (mp/duel.gd ends a round).
func clear_shots() -> void:
	projectiles.clear()
	missiles.clear()


func projectile_count() -> int:
	return projectiles.count()


func missile_count() -> int:
	return missiles.count()
