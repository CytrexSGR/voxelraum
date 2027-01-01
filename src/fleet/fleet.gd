class_name Fleet
## NPC ships: blueprints per class and faction (library file or procedural hull, then the fitter) and spawning.


## Room between an arriving ship and the next one, and how `make_room` looks for it.
const ROOM_GAP_M := 8.0
const ROOM_STEP_M := 15.0
const ROOM_STEPS := 40

## `Loadouts.path_override` the tables of `warm_up` were made for.
static var _warm := "<cold>"


## Loads the library and touches the module tables on the main thread so `blueprint` is safe on a worker.
static func warm_up() -> void:
	FleetLibrary.warm_up()   # every time: the library can grow
	PartModels.ids()         # loads the models of the set in use (tests switch it)
	# The tables below are made once (10 ms a batch else); a test with its own loadouts file gets them again.
	if _warm == Loadouts.path_override:
		return
	_warm = Loadouts.path_override
	Blocks.color(0)  # the colour table the mesher reads (`HullBuild` on a worker)
	# Every anchor the fitter stamps in every orientation, so a worker only reads `Modules._fp_cache`.
	for id: int in [Blocks.TURRET, Blocks.LASER_M, Blocks.THRUSTER_M, Blocks.THRUSTER_L, Blocks.CARGO_M,
			Blocks.CARGO_L, Blocks.JUMP_DRIVE, Blocks.HANGAR_S, Blocks.HANGAR_M]:
		for rot in Modules.ORIENT_COUNT:
			Modules.footprint(id, rot)
			Modules.clearance(id, rot)
		Modules.footprint_ids(id)
	# The same for every modelled module: `HullBuild` leaves their cells out of the block mesh.
	for id in PartModels.ids():
		for rot in Modules.ORIENT_COUNT:
			Modules.footprint(id, rot)
		Modules.footprint_ids(id)
	ShipClasses.all()
	Loadouts.warm_up()


## The FactionKits entry a fleet ship of `faction_id` in `team` is built in.
static func kit_of(faction_id: String, team: int) -> int:
	var def := Factions.get_def(faction_id)
	if def != null and def.kit != null:
		return def.kit.id
	return FactionKits.PIRATE if team != 0 else FactionKits.PLAYER


## Blueprint (as `Blueprints`: "grid", "voxel_size", "cockpit") of `class_id` for `faction_id`, plus "class",
## "source" ("library:<file>" or "procedural"), "report" (what the fitter could not place) and "units".
static func blueprint(class_id: String, faction_id: String, seed_value: int) -> Dictionary:
	var cls := ShipClasses.get_def(class_id)
	if cls == null:
		var fallback := Blueprints.pirate() if faction_id == "pirates" else Blueprints.player()
		fallback["class"] = class_id
		fallback["source"] = "stub"
		return fallback
	# The faction's own entries when it has any, else the "any" ones; a file that does not load is skipped.
	var entries := FleetLibrary.preferred(class_id, faction_id)
	var hull: VoxelGrid = null
	var source := "procedural"
	var skin: SkinSource = null
	var toughness := 1.0
	for k in entries.size():
		var e := entries[(absi(seed_value) + k) % entries.size()]
		hull = FleetLibrary.load_grid(e)
		if hull != null:
			source = "library:%s" % [e.get("file", "")]
			skin = FleetLibrary.skin_of(e)
			toughness = e.get("toughness", 1.0) as float
			break
	if hull == null:
		hull = ShipGen.make(cls, faction_id, seed_value)
	ShipGen.running_lights(hull, cls.id)
	var fitted := ShipFitter.fit(hull, cls, seed_value)
	# Combat 2: weapons, shields and point defence per class and faction (data/combat/loadouts.json).
	var armed := Loadouts.arm(fitted["grid"] as VoxelGrid, cls, faction_id, seed_value)
	fitted["grid"] = armed["grid"]
	fitted["loadout_report"] = armed["report"]
	fitted["source"] = source
	fitted["skin"] = skin
	fitted["toughness"] = toughness
	return fitted


## Every gate lets its arrivals out at one spot. A ship that comes into the hull of another stays in it (two hollow voxel
## hulls do not push each other out), and both crawl from then on. So a newcomer `s` is put beside whoever of `others` is
## there: to a side, above, below or further ahead, never back into the ring.
static func make_room(s: Ship, others: Array[Ship]) -> void:
	var b := s.global_basis.orthonormalized()
	var mid := s.centre_world()
	var dirs: Array[Vector3] = [b.x, -b.x, b.y, -b.y, -b.z]
	for step in ROOM_STEPS:
		for d in dirs:
			var at := mid + d * (ROOM_STEP_M * step)
			if not _is_free(s, at, others):
				continue
			if step > 0:
				s.global_position += at - mid
				s.reset_physics_interpolation()
			return


## True when the middle of `s` at `at` keeps both half lengths and `ROOM_GAP_M` from every other ship.
static func _is_free(s: Ship, at: Vector3, others: Array[Ship]) -> bool:
	for o in others:
		if o != s and o.alive and o.is_inside_tree() and at.distance_to(o.centre_world()) < (s.built_m + o.built_m) * 0.5 + ROOM_GAP_M:
			return false
	return true


## Spawns a ship of `bp` under `parent` at `xf`; team 0 = player side, 1 = hostile. A ship with turret-family
## anchors (TURRET, M and L weapons) or PD_S gets a TurretSystem (team = ship team, `dmg_scale` =
## `npc_turret_scale`); every ship gets its shield bubble through `Combat.dress`.
static func spawn(parent: Node, bp: Dictionary, team: int, faction_id: String, xf: Transform3D) -> Ship:
	var s := Ship.new()
	s.faction_id = faction_id
	# Build the hull before the body enters the tree: Jolt rebuilds the whole compound shape on every box
	# added to a body that is already in the space (O(n^2), 280 ms for a cruiser's 1500 boxes); outside the
	# space the shapes are collected and built once on entry.
	# A fleet ship flies with NPC numbers unless the blueprint says it is one of the player's designs.
	s.setup_ship(bp.merged({"own_design": false, "kit": kit_of(faction_id, team)}), team)
	parent.add_child(s)
	s.global_transform = xf
	s.class_id = bp.get("class", "") as String
	# Combat 2 fixes: per-class firepower and hull robustness (data/combat/loadouts.json) on top of the NPC scales.
	var firepower := Loadouts.class_num(s.class_id, "firepower")
	s.dmg_scale = Tuning.g().npc_gun_scale * firepower
	# A library hull's own factor evens out its shape (tools/hulls/value_fleet.gd), so the class fights as before.
	s.toughness = maxf(Loadouts.class_num(s.class_id, "toughness") * (bp.get("toughness", 1.0) as float), 0.05)
	s.shield_scale = maxf(Loadouts.class_num(s.class_id, "shield"), 0.05)
	s.reset_physics_interpolation()
	MountSystem.attach(s)
	PropRenderer.attach(s)
	Combat.dress(s)
	if s.grid != null and (Modules.anchors(s.grid, Blocks.TURRET).size() > 0 or s.grid.count_of(Blocks.PD_S) > 0):
		var ts := TurretSystem.new()
		ts.name = "TurretSystem"
		ts.owner_body = s
		ts.team = team
		ts.dmg_scale = Tuning.g().npc_turret_scale * firepower
		s.add_child(ts)
	return s
