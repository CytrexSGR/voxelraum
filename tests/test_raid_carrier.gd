extends SceneTree
## Stage 2(a) track E, pirate carriers (docs/plan-hangar.md, D11): `ShipFitter.add_hangar`, the carrier of a raid wave from
## `raid_carrier_from` on (the largest non-raider ship of the wave, else a raider, no randomness) and the HANGAR_S of a pirate nest.
## Without track B the carrier only exists; it launches nothing.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_raid_carrier.gd

## `Fleet.blueprint(class, faction, 1)` grids before track E (cells hash, rot hash): the fitter must not change for ships without a hangar.
## Corvette, cruiser and capital include the one cargo module every armed hull keeps (`Loadouts.arm`).
## The shipwrights corvette and the pirates fighter are library hulls from data/world/fleet/*.vxh (rebuilt 2027-01-01).
## The pirates corvette changed with the turret rule: its one pair now always sits on the deck (seed 1 had it underneath).
const GOLDEN := {
	"shipwrights fighter": [3692099837, 2857523750], "shipwrights corvette": [3152585099, 3170153735],
	"shipwrights frigate": [508090626, 113768244], "shipwrights cruiser": [2808646819, 7768357],
	"shipwrights capital": [2153166747, 4062132299], "pirates fighter": [3673440854, 3273776102],
	"pirates corvette": [1900961660, 2196918023], "pirates frigate": [3709509160, 416720052],
	"pirates cruiser": [2938484835, 926556965], "pirates capital": [2388121528, 2157399755],
}
const GOLDEN_PLAYER := [292757572, 4069418565]
const GOLDEN_PIRATE := [2693397174, 580856069]

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_test_golden()
	_test_add_hangar()
	await _test_waves()
	_test_nest()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


static func _h(g: VoxelGrid) -> Array:
	return [g.cells.hex_encode().hash(), g.rot.hex_encode().hash()]


## The anchors of the hangar family in `g`.
static func _hangars(g: VoxelGrid) -> PackedInt32Array:
	return Modules.anchors(g, Blocks.HANGAR_S)   # the family: HANGAR_M counts too (FAMILY_ALSO)


## True when every cell of the launch lane of the hangar anchored at grid index `i` is free (cells outside the grid count as free).
static func _lane_free(g: VoxelGrid, i: int) -> bool:
	var c := g.coords(i)
	for o in Modules.clearance(g.cells[i], g.rot[i]):
		var p := c + o
		if g.inside(p.x, p.y, p.z) and g.cells[g.index(p.x, p.y, p.z)] != 0:
			return false
	return true


func _count_hangars(ships: Array) -> int:
	var n := 0
	for s: Ship in ships:
		n += _hangars(s.grid).size()
	return n


func _test_golden() -> void:
	var bad := ""
	for key: String in GOLDEN:
		var parts := key.split(" ")
		var bp := Fleet.blueprint(parts[1], parts[0], 1)
		if _h(bp["grid"] as VoxelGrid) != GOLDEN[key]:
			bad += " " + key
		if not _hangars(bp["grid"] as VoxelGrid).is_empty():
			bad += " hangar:" + key
	_check("Fleet.blueprint of the balance set is unchanged and has no hangar (hash before and after)", bad == "", bad)
	_check("Blueprints.player and pirate are unchanged and have no hangar",
		_h(Blueprints.player()["grid"] as VoxelGrid) == GOLDEN_PLAYER and _h(Blueprints.pirate()["grid"] as VoxelGrid) == GOLDEN_PIRATE
		and _hangars(Blueprints.player()["grid"] as VoxelGrid).is_empty() and _hangars(Blueprints.pirate()["grid"] as VoxelGrid).is_empty())


# --- ShipFitter.add_hangar ---------------------------------------------------------------------

func _test_add_hangar() -> void:
	var placed := 0
	var wrong := ""
	var cases: Array[Array] = [["fighter", "shipwrights"], ["corvette", "shipwrights"], ["frigate", "shipwrights"],
		["cruiser", "shipwrights"], ["capital", "shipwrights"], ["frigate", "pirates"], ["cruiser", "pirates"]]
	for cs in cases:
		var bp := Fleet.blueprint(cs[0] as String, cs[1] as String, 1)
		var g := bp["grid"] as VoxelGrid
		var before := g.count
		var ok := ShipFitter.add_hangar(bp, Blocks.HANGAR_S)
		var hs := _hangars(g)
		if not ok:
			wrong += " nofit:%s/%s" % [cs[1], cs[0]]
			continue
		placed += 1
		if hs.size() != 1 or g.cells[hs[0]] != Blocks.HANGAR_S or not _lane_free(g, hs[0]) or g.count <= before:
			wrong += " bad:%s/%s" % [cs[1], cs[0]]
		# The shell stands around the anchor and the report of the fitter stays clean for the clearance of other modules.
		var shell := g.cells.count(Blocks.HANGAR_SHELL)
		if shell != Modules.footprint(Blocks.HANGAR_S, 0).size() - 1:
			wrong += " shell:%s/%s=%d" % [cs[1], cs[0], shell]
		var rep: Array[String] = []
		ShipFitter._check_clearance(g, rep)
		if not rep.is_empty():
			wrong += " clearance:%s/%s" % [cs[1], cs[0]]
	_check("add_hangar puts exactly one HANGAR_S with a free launch lane and its shell on every class of the set", wrong == "", wrong)
	# A medium hangar goes on the big hulls, and is refused for a non-hangar id and an empty blueprint.
	var big := Fleet.blueprint("cruiser", "shipwrights", 1)
	_check("a HANGAR_M fits a cruiser, lane free", ShipFitter.add_hangar(big, Blocks.HANGAR_M)
		and _hangars(big["grid"] as VoxelGrid).size() == 1 and _lane_free(big["grid"] as VoxelGrid, _hangars(big["grid"] as VoxelGrid)[0]))
	_check("add_hangar refuses a block that is no hangar and a blueprint without a grid",
		not ShipFitter.add_hangar(Fleet.blueprint("fighter", "pirates", 1), Blocks.LASER_M) and not ShipFitter.add_hangar({}, Blocks.HANGAR_S))
	# The raider hull (Blueprints.pirate) is the usual carrier of the early raids.
	var raider := Blueprints.pirate()
	_check("add_hangar fits the raider hull, lane free", ShipFitter.add_hangar(raider, Blocks.HANGAR_S)
		and _hangars(raider["grid"] as VoxelGrid).size() == 1 and _lane_free(raider["grid"] as VoxelGrid, _hangars(raider["grid"] as VoxelGrid)[0]))
	# Deterministic: the same blueprint twice gives the same grid.
	var a := Fleet.blueprint("frigate", "pirates", 1)
	var b := Fleet.blueprint("frigate", "pirates", 1)
	ShipFitter.add_hangar(a, Blocks.HANGAR_S)
	ShipFitter.add_hangar(b, Blocks.HANGAR_S)
	_check("add_hangar is deterministic", _h(a["grid"] as VoxelGrid) == _h(b["grid"] as VoxelGrid))
	# A grid with no free surface refuses (a full box, nothing flat and free).
	var box := VoxelGrid.new(5, 5, 5)
	for z in 5:
		for y in 5:
			for x in 5:
				box.set_at(x, y, z, Blocks.HULL)
	_check("add_hangar returns false when no lane is free", not ShipFitter.add_hangar({"grid": box, "voxel_size": 1.0}, Blocks.HANGAR_S))


# --- the wave --------------------------------------------------------------------------------

func _make_director(pos: Vector3) -> RaidDirector:
	var g := VoxelGrid.new(15, 7, 15)
	for z in 15:
		for y in 6:
			for x in 15:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(7, 3, 7, Blocks.CORE)
	var st := VoxelBody.new()
	_holder.add_child(st)
	st.global_position = pos
	st.setup(g, 1.0, true)
	st.anchor = g.first_of(Blocks.CORE)
	var d := RaidDirector.new()
	d.station = st
	d.world = _holder
	d.spawn_pos = pos + Vector3(0, 0, 400)
	_holder.add_child(d)
	return d


## Spawns the wave of raid number `raid_no` (1-based) with `force`; returns the ships.
func _wave(d: RaidDirector, raid_no: int, force: Dictionary) -> Array[Ship]:
	d.raid_index = raid_no - 1
	d.wave_force = force
	d.wave_index = d.raid_index
	var got: Array[Ship] = []
	var f := func(_i: int, ships: Array[Ship]) -> void: got.assign(ships)
	d.wave_spawned.connect(f)
	d._spawn_wave()
	while d.arriving() > 0:
		d._arrive(1.0)  # they jump in one by one
	d.wave_spawned.disconnect(f)
	return got


func _free_wave(ships: Array[Ship]) -> void:
	for s in ships:
		s.free()


func _test_waves() -> void:
	var t := Tuning.g()
	_check("the default is raid 3", t.raid_carrier_from == 3 and t.npc_hangars == 1)
	var d := _make_director(Vector3(0, 0, 0))
	# No hangar before raid 3.
	var early_bad := ""
	for no: int in [1, 2]:
		var ships := _wave(d, no, {ClassPower.RAIDER: 2})
		if _count_hangars(ships) != 0:
			early_bad += " raid%d" % no
		_free_wave(ships)
	_check("no hangar in raid 1 and raid 2", early_bad == "", early_bad)
	# From raid 3 on exactly one carrier per wave, with a free lane; a wave of raiders only takes a raider.
	var late_bad := ""
	for no: int in [3, 4, 7, 12]:
		var ships := _wave(d, no, {ClassPower.RAIDER: 3})
		var hs := 0
		for s in ships:
			for i in _hangars(s.grid):
				hs += 1
				if not _lane_free(s.grid, i):
					late_bad += " lane%d" % no
		if hs != 1:
			late_bad += " raid%d=%d" % [no, hs]
		_free_wave(ships)
	_check("raid 3 and later: exactly one carrier with a free lane in a wave of raiders", late_bad == "", late_bad)
	# A mixed wave: the largest non-raider class carries it (frigate beats corvette beats fighter), the raiders none.
	var mixed := _wave(d, 3, {ClassPower.RAIDER: 2, "fighter": 1, "frigate": 1, "corvette": 1})
	var carriers: Array[String] = []
	for s in mixed:
		if not _hangars(s.grid).is_empty():
			carriers.append(s.class_id if s.class_id != "" else "raider")
	_check("a mixed wave: the frigate is the one carrier", carriers == ["frigate"], str(carriers))
	_free_wave(mixed)
	# Repeating the same wave gives the same carrier (no randomness).
	var rep_a := _wave(d, 5, {ClassPower.RAIDER: 2, "corvette": 2})
	var rep_b := _wave(d, 5, {ClassPower.RAIDER: 2, "corvette": 2})
	var slots_a: Array[int] = []
	var slots_b: Array[int] = []
	for k in rep_a.size():
		slots_a.append(_hangars(rep_a[k].grid).size())
		slots_b.append(_hangars(rep_b[k].grid).size())
	_check("the same wave has the same carrier slot twice", slots_a == slots_b and slots_a.count(1) == 1, "%s %s" % [slots_a, slots_b])
	_free_wave(rep_a)
	_free_wave(rep_b)
	# The knob: 0 = never, 1 = from the first raid.
	t.raid_carrier_from = 0
	var never := _wave(d, 9, {ClassPower.RAIDER: 2})
	_check("raid_carrier_from 0: never a carrier", _count_hangars(never) == 0)
	_free_wave(never)
	t.raid_carrier_from = 1
	var first := _wave(d, 1, {ClassPower.RAIDER: 1})
	_check("raid_carrier_from 1: the first raid already has one", _count_hangars(first) == 1)
	# The carrier sits in the tree with a HangarSystem (Combat.dress attaches it where the grid has a hangar).
	var sys_ok := false
	for s in first:
		if not _hangars(s.grid).is_empty():
			sys_ok = HangarSystem.of(s) != null
	_check("the carrier ship has its HangarSystem", sys_ok)
	_free_wave(first)
	t.raid_carrier_from = 3


# --- the nest --------------------------------------------------------------------------------

func _test_nest() -> void:
	var t := Tuning.g()
	var bad := ""
	var nests := 0
	for sd: int in [1, 2, 3]:
		for size: int in [0, 1]:
			var g := StationComposer.compose(NpcStation.Kind.NEST, "pirates", sd, size)
			var e := {"id": "nest_%d_%d" % [sd, size], "kind": NpcStation.Kind.NEST, "faction": "pirates", "size": size, "seed": sd,
				"pos": Vector3(2000, 0, 0), "yaw": 0.0}
			var n := NpcStation.new()
			_holder.add_child(n)
			n.setup_npc(e, g)
			nests += 1
			var hs := _hangars(n.grid)
			if hs.size() != t.npc_hangars or n.grid.cells[hs[0]] != Blocks.HANGAR_S:
				bad += " count:%d/%d=%d" % [sd, size, hs.size()]
			else:
				if not _lane_free(n.grid, hs[0]):
					bad += " lane:%d/%d" % [sd, size]
			if HangarSystem.of(n) == null:
				bad += " nosystem:%d/%d" % [sd, size]
			# Idempotent: the same call again adds nothing.
			NpcStation.apply_nest_hangars(e, n.grid)
			if _hangars(n.grid).size() != t.npc_hangars:
				bad += " twice:%d/%d" % [sd, size]
			n.free()
	_check("every nest (%d tried) has exactly npc_hangars HANGAR_S, a free lane and a HangarSystem" % nests, bad == "", bad)
	var post := StationComposer.compose(NpcStation.Kind.TRADE_POST, "shipwrights", 1, 0)
	var pe := {"id": "tp", "kind": NpcStation.Kind.TRADE_POST, "faction": "shipwrights", "size": 0, "seed": 1, "pos": Vector3.ZERO, "yaw": 0.0}
	var ps := NpcStation.new()
	_holder.add_child(ps)
	ps.setup_npc(pe, post)
	_check("a trade post gets no hangar", _hangars(ps.grid).is_empty())
	ps.free()
	var wreck_g := StationComposer.compose(NpcStation.Kind.WRECK, "salvagers", 1, 0)
	var we := {"id": "wr", "kind": NpcStation.Kind.WRECK, "faction": "salvagers", "size": 0, "seed": 1, "pos": Vector3.ZERO, "yaw": 0.0}
	var wr := NpcStation.new()
	_holder.add_child(wr)
	wr.setup_npc(we, wreck_g)
	_check("a wreck gets no hangar", _hangars(wr.grid).is_empty())
	wr.free()
