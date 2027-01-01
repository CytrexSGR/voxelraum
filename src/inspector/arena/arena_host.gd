class_name ArenaHost
extends RefCounted
## Where an arena fight lives: the inspector stage (`stage` set), or a plain holder node with its own `Combat` exactly as
## tests/test_balance_combat.gd `_fresh` builds it (`stage` null, `root` = a node of the scene tree). The fight and bench
## code only talks to this class, so headless tests can run the same code with and without the stage.

var stage: InspectorStage
var root: Node
var holder: Node3D
var combat: Combat


static func on_stage(s: InspectorStage) -> ArenaHost:
	var h := ArenaHost.new()
	h.stage = s
	return h


static func on_holder(tree_root: Node) -> ArenaHost:
	var h := ArenaHost.new()
	h.root = tree_root
	return h


func _tree() -> SceneTree:
	return Engine.get_main_loop() as SceneTree


## An empty scene seeded with `seed_n`: stage = `clear()`, two physics frames, `Rand.seed_all`; holder = the `_fresh` of the
## balance test (free the old holder, two frames, seed, new holder with a Combat).
func fresh(seed_n: int) -> void:
	var tree := _tree()
	if stage != null:
		stage.clear()
		await tree.physics_frame
		await tree.physics_frame
		Rand.seed_all(seed_n)
		combat = stage.combat
		# The pools outlive a fight: its last shots are still in the air and its ships keep their numbers.
		combat.clear_shots()
		combat.projectiles.restart()
		# The holder's Combat is built right after the seed, so its projectile pool takes the first draw; the stage's Combat
		# exists already, give its pool that same draw (the spread dice would differ otherwise and so would a bench ttk).
		combat.projectiles.rng = Rand.make()
		return
	if holder != null and is_instance_valid(holder):
		holder.queue_free()
		await tree.physics_frame
		await tree.physics_frame
	Rand.seed_all(seed_n)
	holder = Node3D.new()
	root.add_child(holder)
	VoxelBody.debris_parent = holder
	combat = Combat.new()
	holder.add_child(combat)


## The node ships and stations go under.
func parent() -> Node3D:
	return stage.bodies if stage != null else holder


func spawn_ship(bp: Dictionary, team: int, faction_id: String, xf: Transform3D) -> Ship:
	if stage != null:
		return stage.spawn_ship(bp, team, faction_id, xf)
	return Fleet.spawn(holder, bp, team, faction_id, xf)


func spawn_station(kind: int, faction_id: String, seed_value: int, size: int, xf: Transform3D) -> NpcStation:
	if stage != null:
		return stage.spawn_station(kind, faction_id, seed_value, size, xf)
	var g := StationComposer.compose(kind, faction_id, seed_value, size)
	var s := NpcStation.new()
	holder.add_child(s)
	s.setup_npc({"id": "arena", "kind": kind, "faction": faction_id, "pos": Vector3.ZERO, "yaw": 0.0, "seed": seed_value, "size": size}, g)
	s.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	s.freeze = true
	s.global_transform = xf
	s.reset_physics_interpolation()
	s.flush_meshing()
	return s


## Frees what a holder run left behind (the stage is cleared by the next `fresh`).
func dispose() -> void:
	if stage == null and holder != null and is_instance_valid(holder):
		holder.queue_free()
		holder = null
