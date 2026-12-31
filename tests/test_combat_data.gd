extends SceneTree
## Combat 2 foundation (docs/plan-combat-2.md, C0): damage matrix, block tables and footprints of the new
## weapons and shields, swap_anchor, typed and line damage, VoxelDDA, CombatMath, the Weapons registry,
## flavour, loadouts and economy rows.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_combat_data.gd

const NEW_IDS: Array[int] = [Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.PD_S, Blocks.CANNON_M, Blocks.MISSILE_M,
	Blocks.FLAK_M, Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L, Blocks.HEAVY_BASE, Blocks.SHIELD_M,
	Blocks.SHIELD_L, Blocks.SHIELD_COIL, Blocks.ARMOR_T]
const WEAPON_BLOCKS: Array[int] = [Blocks.LASER_M, Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.PD_S, Blocks.TURRET,
	Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M, Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L]

var _failed := 0
var _holder: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	await process_frame
	_run()


func _run() -> void:
	VoxelBody.async_meshing = false
	InputSetup.install()
	_holder = Node3D.new()
	root.add_child(_holder)
	_test_matrix()
	_test_tables()
	_test_footprints()
	_test_swap()
	_test_units()
	_test_damage_sphere_identical()
	_test_damage_typed()
	_test_damage_line()
	_test_dda()
	_test_combat_math()
	_test_weapons()
	_test_tuning_keys()
	_test_flavour()
	_test_loadouts()
	_test_economy()
	_test_apply_hit()
	_holder.queue_free()
	VoxelBody.async_meshing = true
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- matrix ------------------------------------------------------------------------------------

func _test_matrix() -> void:
	for dt: int in [Damage.Type.BEAM, Damage.Type.KINETIC, Damage.Type.EXPLOSIVE]:
		var strong := 0
		var weak := 0
		var ok := true
		for layer: int in [Damage.Layer.SHIELD, Damage.Layer.ARMOR, Damage.Layer.HULL]:
			var m := Damage.mult(dt, layer)
			if is_equal_approx(m, 1.5):
				strong += 1
			elif is_equal_approx(m, 0.5):
				weak += 1
			elif not is_equal_approx(m, 1.0):
				ok = false
		_check("matrix type %d: exactly one 1.5, at most one 0.5" % dt, ok and strong == 1 and weak <= 1, "strong=%d weak=%d" % [strong, weak])
	_check("matrix: RAM passes shields", is_zero_approx(Damage.mult(Damage.Type.RAM, Damage.Layer.SHIELD)))
	_check("matrix: rock column follows the caller", is_equal_approx(Damage.mult(Damage.Type.BEAM, Damage.Layer.ROCK, 0.3), 0.3))
	_check("layer_of: ARMOR / ARMOR_T / ANCHOR are armour, HULL hull, ROCK rock",
		Damage.layer_of(Blocks.ARMOR) == Damage.Layer.ARMOR and Damage.layer_of(Blocks.ARMOR_T) == Damage.Layer.ARMOR
		and Damage.layer_of(Blocks.ANCHOR) == Damage.Layer.ARMOR and Damage.layer_of(Blocks.HULL) == Damage.Layer.HULL
		and Damage.layer_of(Blocks.ROCK) == Damage.Layer.ROCK)
	var cm := Damage.cell_mults(Damage.Type.KINETIC, 1.0)
	_check("cell_mults: size, air 0, armour 1.5", cm.size() == Blocks.COUNT and cm[0] == 0.0 and is_equal_approx(cm[Blocks.ARMOR_T], 1.5))


# --- tables ------------------------------------------------------------------------------------

func _test_tables() -> void:
	var n := Blocks.COUNT
	_check("tables: every table has COUNT rows",
		Blocks.MASS.size() == n and Blocks.HP.size() == n and Blocks.CLASS.size() == n and Blocks.GLOW.size() == n
		and Blocks.SRGB.size() == n and Blocks.NAME.size() == n and Blocks.ROLE.size() == n and Blocks.SHAPE.size() == n
		and Blocks.PAINTABLE.size() == n, "COUNT=%d mass=%d hp=%d name=%d" % [n, Blocks.MASS.size(), Blocks.HP.size(), Blocks.NAME.size()])
	_check("ids: existing ones unchanged, new ones appended after NEON",
		Blocks.CANNON_S == Blocks.NEON + 1 and Blocks.ARMOR_T == Blocks.NEON + 14
		and Blocks.COUNT == Blocks.NEON + 27 and Blocks.LASER_M == 21)
	var bad := ""
	for id in NEW_IDS:
		if Blocks.MASS[id] <= 0.0 or Blocks.HP[id] <= 0.0 or (Blocks.NAME[id] as String) == "" \
				or Blocks.SRGB[id].a <= 0.0 or Blocks.id_by_name(_const_name(id)) != id:
			bad += " %d" % id
	_check("tables: new ids have mass, hp, name, colour and an enum name", bad == "", "bad ids:" + bad)
	_check("armour: ARMOR_T hp 160, mass 3.6, paintable", is_equal_approx(Blocks.HP[Blocks.ARMOR_T], 160.0)
		and is_equal_approx(Blocks.MASS[Blocks.ARMOR_T], 3.6) and Blocks.PAINTABLE[Blocks.ARMOR_T])
	_check("armour: is_armor", Blocks.is_armor(Blocks.ARMOR) and Blocks.is_armor(Blocks.ARMOR_T) and not Blocks.is_armor(Blocks.HULL))
	_check("default_shade: ARMOR_T darker", Blocks.default_shade(Blocks.ARMOR_T) < Blocks.default_shade(Blocks.HULL))
	var roles_ok := Blocks.ROLE[Blocks.CANNON_S] == Roles.WEAPON and Blocks.ROLE[Blocks.CANNON_M] == Roles.TURRET_SOCKET \
		and Blocks.ROLE[Blocks.RAIL_L] == Roles.TURRET_SOCKET and Blocks.ROLE[Blocks.HEAVY_BASE] == Roles.TURRET_SOCKET \
		and Blocks.ROLE[Blocks.SHIELD_M] == Roles.FABRICATOR and Blocks.ROLE[Blocks.ARMOR_T] == Roles.ARMOR
	_check("roles of the new ids", roles_ok)


func _const_name(id: int) -> String:
	var consts: Dictionary = (Blocks as GDScript).get_script_constant_map()
	for k: Variant in consts:
		if consts[k] is int and (consts[k] as int) == id and (k as String) == (k as String).to_upper() and (k as String) != "COUNT":
			if not (k as String).begins_with("CLASS_") and not (k as String).begins_with("SHAPE_"):
				return k as String
	return ""


# --- footprints --------------------------------------------------------------------------------

func _test_footprints() -> void:
	var sizes := {Blocks.CANNON_S: 1, Blocks.MISSILE_S: 1, Blocks.PD_S: 1, Blocks.CANNON_M: 9, Blocks.MISSILE_M: 9,
		Blocks.FLAK_M: 9, Blocks.LASER_L: 25, Blocks.RAIL_L: 25, Blocks.TORPEDO_L: 25, Blocks.SHIELD_M: 18,
		Blocks.SHIELD_L: 75}
	for id: int in sizes:
		var offs := Modules.footprint(id, 0)
		_check("footprint %s has %d cells" % [Blocks.NAME[id], sizes[id]], offs.size() == (sizes[id] as int), "got %d" % offs.size())
		var sym := true
		for o in offs:
			if not offs.has(Vector3i(-o.x, o.y, o.z)):
				sym = false
		_check("footprint %s is x-symmetric" % Blocks.NAME[id], sym)
		_check("footprint %s: first cell is the anchor" % Blocks.NAME[id], offs[0] == Vector3i.ZERO)
		var g := VoxelGrid.new(14, 10, 14)
		var anchor := Vector3i(6, 2, 6)
		var ok := Modules.stamp(g, anchor, id, 0)
		_check("stamp %s" % Blocks.NAME[id], ok and g.count == offs.size() and g.get_at(anchor.x, anchor.y, anchor.z) == id)
		var found := true
		for c in Modules.module_cells(g, anchor):
			if Modules.find_anchor(g, c) != anchor:
				found = false
		_check("find_anchor from every filler of %s" % Blocks.NAME[id], found)
		var ids := Modules.footprint_ids(id)
		var fillers_ok := true
		for k in range(1, ids.size()):
			if not Modules.is_filler(ids[k]):
				fillers_ok = false
		_check("fillers of %s are filler ids" % Blocks.NAME[id], fillers_ok)
	_check("mount keys",
		Modules.mount_key(Blocks.CANNON_S) == "cannon_s" and Modules.mount_key(Blocks.RAIL_L) == "rail_l"
		and Modules.mount_key(Blocks.SHIELD_L) == "shield_emitter" and Modules.mount_key(Blocks.TURRET) == "turret")
	var piv := true
	var piv_ids: Array[int] = WEAPON_BLOCKS.duplicate()
	piv_ids.append_array([Blocks.SHIELD_M, Blocks.SHIELD_L])
	for id in piv_ids:
		if Modules.mount_pivots(id).size() < 1:
			piv = false
	_check("mount pivots exist for every weapon and emitter", piv)
	_check("muzzle: L reaches further than M", Modules.muzzle(Blocks.RAIL_L, 0).length() > Modules.muzzle(Blocks.CANNON_M, 0).length())


# --- swap_anchor -------------------------------------------------------------------------------

func _test_swap() -> void:
	var g := VoxelGrid.new(16, 10, 16)
	var a := Vector3i(4, 2, 4)
	var rot := 5
	Modules.stamp(g, a, Blocks.TURRET, rot, 0)
	var ai := g.index(a.x, a.y, a.z)
	g.shade[ai] = 77
	g.hp[ai] = Blocks.HP[Blocks.TURRET] * 0.5
	var ok := Modules.swap_anchor(g, a, Blocks.CANNON_M)
	_check("swap TURRET -> CANNON_M", ok and g.get_at(a.x, a.y, a.z) == Blocks.CANNON_M)
	_check("swap keeps rot and shade", g.rot[ai] == rot and g.shade[ai] == 77)
	_check("swap keeps the hp share", absf(g.hp[ai] / Blocks.HP[Blocks.CANNON_M] - 0.5) < 1e-4, "ratio %f" % (g.hp[ai] / Blocks.HP[Blocks.CANNON_M]))
	_check("swap keeps the fillers", Modules.find_anchor(g, a + Modules.rotate(rot, Vector3i(1, 0, 0))) == a)
	var before := g.cells.duplicate()
	_check("swap refuses a different footprint", not Modules.swap_anchor(g, a, Blocks.RAIL_L) and g.cells == before)
	_check("swap refuses a non-anchor", not Modules.swap_anchor(g, a + Modules.rotate(rot, Vector3i(1, 0, 0)), Blocks.FLAK_M))
	var s := Vector3i(12, 2, 12)
	Modules.stamp(g, s, Blocks.LASER_M, 2, 0)
	_check("swap LASER_M -> PD_S (1x1x1 socket)", Modules.swap_anchor(g, s, Blocks.PD_S) and g.get_at(s.x, s.y, s.z) == Blocks.PD_S)
	var c := Vector3i(4, 2, 12)
	var g2 := VoxelGrid.new(16, 10, 20)
	Modules.stamp(g2, Vector3i(4, 2, 12), Blocks.CARGO_M, 0, 0)
	_check("swap CARGO_M -> SHIELD_M keeps the 3x2x3 footprint", Modules.swap_anchor(g2, c, Blocks.SHIELD_M)
		and g2.count == 18 and g2.count_of(Blocks.SHIELD_COIL) == 17)
	var cell_gone := c + Vector3i(1, 0, 1)
	g2.set_at(cell_gone.x, cell_gone.y, cell_gone.z, 0)
	var g3 := VoxelGrid.new(16, 10, 20)
	Modules.stamp(g3, Vector3i(4, 2, 12), Blocks.CARGO_M, 0, 0)
	g3.set_at(cell_gone.x, cell_gone.y, cell_gone.z, 0)
	Modules.swap_anchor(g3, c, Blocks.SHIELD_M)
	_check("swap leaves destroyed cells destroyed", g3.get_at(cell_gone.x, cell_gone.y, cell_gone.z) == 0 and g3.count == 17)
	var g5 := VoxelGrid.new(24, 10, 24)
	Modules.stamp(g5, Vector3i(8, 2, 8), Blocks.CARGO_L, 0, 0)
	_check("swap CARGO_L -> SHIELD_L", Modules.swap_anchor(g5, Vector3i(8, 2, 8), Blocks.SHIELD_L))


func _test_units() -> void:
	var g := VoxelGrid.new(40, 10, 40)
	Modules.stamp(g, Vector3i(4, 2, 4), Blocks.TURRET, 0, 0)
	Modules.stamp(g, Vector3i(10, 2, 4), Blocks.CANNON_M, 0, 0)
	Modules.stamp(g, Vector3i(16, 2, 4), Blocks.FLAK_M, 0, 0)
	Modules.stamp(g, Vector3i(24, 2, 6), Blocks.RAIL_L, 0, 0)
	Modules.stamp(g, Vector3i(4, 2, 20), Blocks.CANNON_S, 0, 0)
	var expect: int = (Modules.POWER.get(Blocks.TURRET, 1) as int) + (Modules.POWER.get(Blocks.CANNON_M, 1) as int) \
		+ (Modules.POWER.get(Blocks.FLAK_M, 1) as int) + (Modules.POWER.get(Blocks.RAIL_L, 1) as int)
	_check("units(TURRET) counts M and L weapons (not S)", Modules.units(g, Blocks.TURRET) == expect,
		"units %d expect %d" % [Modules.units(g, Blocks.TURRET), expect])
	_check("anchors(TURRET) lists M and L weapons", Modules.anchors(g, Blocks.TURRET).size() == 4)


# --- damage ------------------------------------------------------------------------------------

func _random_grid(seed_value: int) -> VoxelGrid:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var g := VoxelGrid.new(12, 9, 10)
	var palette: Array[int] = [Blocks.HULL, Blocks.ARMOR, Blocks.ROCK, Blocks.IRON, Blocks.CRYSTAL, Blocks.ACCENT, Blocks.GLASS]
	for z in 10:
		for y in 9:
			for x in 12:
				if rng.randf() < 0.85:
					g.set_at(x, y, z, palette[rng.randi() % palette.size()])
	return g


## The original `damage_sphere` loop (before the typed refactor), on a bare grid.
func _reference_sphere(g: VoxelGrid, vs: float, c: Vector3, radius: float, amount: float, mult_hull: float, mult_rock: float) -> void:
	var r := maxf(radius / vs, 0.9)
	var xa := maxi(int(floorf(c.x - r)), 0)
	var xb := mini(int(ceilf(c.x + r)), g.sx - 1)
	var ya := maxi(int(floorf(c.y - r)), 0)
	var yb := mini(int(ceilf(c.y + r)), g.sy - 1)
	var za := maxi(int(floorf(c.z - r)), 0)
	var zb := mini(int(ceilf(c.z + r)), g.sz - 1)
	var r2 := r * r
	for z in range(za, zb + 1):
		for y in range(ya, yb + 1):
			for x in range(xa, xb + 1):
				var i := g.index(x, y, z)
				var id := g.cells[i]
				if id == 0:
					continue
				var dx := float(x) + 0.5 - c.x
				var dy := float(y) + 0.5 - c.y
				var dz := float(z) + 0.5 - c.z
				var d2 := dx * dx + dy * dy + dz * dz
				if d2 > r2:
					continue
				var d := sqrt(d2)
				var mult := mult_hull if Blocks.CLASS[id] == Blocks.CLASS_HULL else mult_rock
				var h := g.hp[i] - amount * (1.0 - 0.6 * d / r) * mult
				if h <= 0.0:
					g.hp[i] = 0.0
					g.set_index(i, 0)
				else:
					g.hp[i] = h


func _body(g: VoxelGrid, vs := 1.0) -> VoxelBody:
	var b := VoxelBody.new()
	b.setup(g, vs, false)
	_holder.add_child(b)
	return b


func _test_damage_sphere_identical() -> void:
	var vs := 0.5
	var body := _body(_random_grid(7), vs)
	var ref := _random_grid(7)
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	var same := true
	var detail := ""
	for k in 40:
		var c := Vector3(rng.randf_range(0, 12), rng.randf_range(0, 9), rng.randf_range(0, 10))
		var radius := rng.randf_range(0.3, 2.5)
		var amount := rng.randf_range(5.0, 120.0)
		var mh := [1.0, 0.12, 0.7][k % 3] as float
		var mr := [0.3, 1.0, 1.7][(k / 3) % 3] as float
		var world := body.to_global(body.origin_offset + c * vs)
		var c_back := (body.to_local(world) - body.origin_offset) / vs   # the cell position the body itself computes
		_reference_sphere(ref, vs, c_back, radius * 1.0, amount, mh, mr)
		body.damage_sphere(world, radius * 1.0, amount, mh, mr)
		if body.grid.cells != ref.cells or body.grid.hp != ref.hp:
			same = false
			detail = "differs after hit %d" % k
			break
	_check("damage_sphere is bit-identical to the original loop on a fixed grid (40 hits)", same, detail)
	body.queue_free()


func _test_damage_typed() -> void:
	var gh := VoxelGrid.new(5, 5, 5)
	var ga := VoxelGrid.new(5, 5, 5)
	var gt := VoxelGrid.new(5, 5, 5)
	for z in 5:
		for y in 5:
			for x in 5:
				gh.set_at(x, y, z, Blocks.HULL)
				ga.set_at(x, y, z, Blocks.ARMOR)
				gt.set_at(x, y, z, Blocks.ARMOR_T)
	var bh := _body(gh)
	var ba := _body(ga)
	var bt := _body(gt)
	var p := Vector3(2.5, 2.5, 2.5)
	var i := gh.index(2, 2, 2)
	var h0 := gh.hp[i]
	var a0 := ga.hp[i]
	var t0 := gt.hp[i]
	for b: VoxelBody in [bh, ba, bt]:
		b.damage_typed(b.to_global(b.origin_offset + p), 1.0, 20.0, Damage.Type.BEAM)
	var lost_h := h0 - gh.hp[i]
	var lost_a := a0 - ga.hp[i]
	var lost_t := t0 - gt.hp[i]
	_check("damage_typed(BEAM) on ARMOR is 0.5 x the hull loss", lost_h > 0.0 and absf(lost_a - 0.5 * lost_h) < 1e-3, "hull %f armour %f" % [lost_h, lost_a])
	_check("damage_typed(BEAM) on ARMOR_T is 0.5 x the hull loss", absf(lost_t - 0.5 * lost_h) < 1e-3, "armor_t %f" % lost_t)
	var gk := VoxelGrid.new(5, 5, 5)
	var gk2 := VoxelGrid.new(5, 5, 5)
	for z in 5:
		for y in 5:
			for x in 5:
				gk.set_at(x, y, z, Blocks.HULL)
				gk2.set_at(x, y, z, Blocks.ARMOR)
	var bk := _body(gk)
	var bk2 := _body(gk2)
	bk.damage_typed(bk.to_global(bk.origin_offset + p), 1.0, 20.0, Damage.Type.KINETIC)
	bk2.damage_typed(bk2.to_global(bk2.origin_offset + p), 1.0, 20.0, Damage.Type.KINETIC)
	var kl_h := h0 - gk.hp[i]
	var kl_a := a0 - gk2.hp[i]
	_check("damage_typed(KINETIC): armour takes 1.5 x the hull loss", absf(kl_a - 1.5 * kl_h) < 1e-3, "hull %f armour %f" % [kl_h, kl_a])
	for b: VoxelBody in [bh, ba, bt, bk, bk2]:
		b.queue_free()


func _bar(n: int, id: int) -> VoxelGrid:
	var g := VoxelGrid.new(n, 3, 3)
	for z in 3:
		for y in 3:
			for x in n:
				g.set_at(x, y, z, id)
	return g


func _test_damage_line() -> void:
	var body := _body(_bar(14, Blocks.HULL))
	var from := body.to_global(body.origin_offset + Vector3(-1.0, 1.5, 1.5))
	var hp0 := Blocks.HP[Blocks.HULL]
	# Hull takes 1.0 x of KINETIC: a budget of 2.5 hulls removes two cells and wounds the third.
	var r := body.damage_line(from, Vector3.RIGHT, hp0 * 2.5, Damage.Type.KINETIC)
	_check("damage_line stops at the budget: 2 destroyed, 3 touched, nothing left",
		(r["destroyed"] as PackedByteArray).size() == 2 and (r["cells"] as int) == 3 and absf(r["left"] as float) < 1e-3,
		"destroyed %d cells %s left %s" % [(r["destroyed"] as PackedByteArray).size(), r["cells"], r["left"]])
	_check("damage_line: first cells gone, third wounded", body.grid.get_at(0, 1, 1) == 0 and body.grid.get_at(1, 1, 1) == 0
		and body.grid.get_at(2, 1, 1) == Blocks.HULL and body.grid.hp[body.grid.index(2, 1, 1)] < hp0)
	var ex: Vector3 = r["exit"]
	_check("damage_line: exit lies on the far face of the last cell", absf(body.to_local(ex).x - (body.origin_offset.x + 3.0)) < 1e-3,
		"exit x %f" % body.to_local(ex).x)
	body.queue_free()
	var big := _body(_bar(14, Blocks.HULL))
	var r2 := big.damage_line(big.to_global(big.origin_offset + Vector3(-1.0, 1.5, 1.5)), Vector3.RIGHT, 1.0e6, Damage.Type.KINETIC, null, 4)
	_check("damage_line stops at max_cells", (r2["cells"] as int) == 4 and (r2["destroyed"] as PackedByteArray).size() == 4 and big.grid.get_at(4, 1, 1) == Blocks.HULL)
	var rail := big.damage_line(big.to_global(big.origin_offset + Vector3(-1.0, 1.5, 1.5)), Vector3.RIGHT, 1.0e6, Damage.Type.KINETIC)
	_check("damage_line default max_cells is 24 (the bar ends first)", (rail["cells"] as int) == 10, "cells %s" % rail["cells"])
	var armour := _body(_bar(6, Blocks.ARMOR))
	var r3 := armour.damage_line(armour.to_global(armour.origin_offset + Vector3(-1.0, 1.5, 1.5)), Vector3.RIGHT, Blocks.HP[Blocks.ARMOR] / 1.5 * 1.0001, Damage.Type.KINETIC)
	_check("damage_line: armour costs hp / 1.5 of the budget", (r3["destroyed"] as PackedByteArray).size() == 1 and (r3["cells"] as int) == 2,
		"destroyed %d cells %s" % [(r3["destroyed"] as PackedByteArray).size(), r3["cells"]])
	var miss := big.damage_line(big.to_global(big.origin_offset + Vector3(-1.0, 10.0, 1.5)), Vector3.RIGHT, 100.0, Damage.Type.KINETIC)
	_check("damage_line: a ray that misses the grid does nothing", (miss["cells"] as int) == 0 and is_equal_approx(miss["left"] as float, 100.0))
	big.queue_free()
	armour.queue_free()


# --- DDA ---------------------------------------------------------------------------------------

## Cells of g a ray crosses in order, by exact slab intervals (no stepping): the reference for the DDA.
func _brute_walk(g: VoxelGrid, o: Vector3, d: Vector3, solid_only: bool) -> PackedInt32Array:
	var hits: Array = []
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				var lo := Vector3(x, y, z)
				var hi := lo + Vector3.ONE
				var t0 := 0.0
				var t1 := INF
				var ok := true
				for a in 3:
					if absf(d[a]) < 1e-12:
						if o[a] < lo[a] or o[a] >= hi[a]:
							ok = false
							break
					else:
						var ta := (lo[a] - o[a]) / d[a]
						var tb := (hi[a] - o[a]) / d[a]
						t0 = maxf(t0, minf(ta, tb))
						t1 = minf(t1, maxf(ta, tb))
				if not ok or t1 - t0 <= 1e-7:
					continue
				var i := g.index(x, y, z)
				if solid_only and (g.cells[i] == 0 or Blocks.SHAPE[g.cells[i]] == Blocks.SHAPE_PROP):
					continue
				hits.append([t0, i])
	hits.sort_custom(func(a: Array, b: Array) -> bool: return (a[0] as float) < (b[0] as float))
	var out := PackedInt32Array()
	for h: Array in hits:
		out.append(h[1] as int)
	return out


func _test_dda() -> void:
	var g := _random_grid(3)
	g.set_at(4, 4, 4, Blocks.LIGHT)   # a prop: skipped when solid_only
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	var bad_all := 0
	var bad_solid := 0
	var first_bad := ""
	for k in 1000:
		var o := Vector3(rng.randf_range(-6, 18), rng.randf_range(-5, 14), rng.randf_range(-5, 15))
		if k % 5 == 0:
			o = Vector3(rng.randf_range(0, 12), rng.randf_range(0, 9), rng.randf_range(0, 10))   # starts inside
		var d := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1))
		if d.length() < 0.05:
			continue
		d = d.normalized()
		var w_all := VoxelDDA.walk(g, o, d, 100000, false)
		var b_all := _brute_walk(g, o, d, false)
		if w_all != b_all:
			bad_all += 1
			if first_bad == "":
				first_bad = "ray %d all: walk %d cells vs brute %d" % [k, w_all.size(), b_all.size()]
		var w_sol := VoxelDDA.walk(g, o, d, 100000, true)
		var b_sol := _brute_walk(g, o, d, true)
		if w_sol != b_sol:
			bad_solid += 1
			if first_bad == "":
				first_bad = "ray %d solid: walk %d cells vs brute %d" % [k, w_sol.size(), b_sol.size()]
	_check("VoxelDDA.walk equals the exact slab sampler on 1000 seeded rays (all cells, same order)", bad_all == 0, "%d differ, first: %s" % [bad_all, first_bad])
	_check("VoxelDDA.walk equals the sampler for solid cells only", bad_solid == 0, "%d differ, first: %s" % [bad_solid, first_bad])
	var lim := VoxelDDA.walk(g, Vector3(-1, 4.5, 4.5), Vector3.RIGHT, 3, false)
	_check("VoxelDDA.walk honours max_cells", lim.size() == 3)
	_check("VoxelDDA.walk: zero direction gives nothing", VoxelDDA.walk(g, Vector3(1, 1, 1), Vector3.ZERO, 10).is_empty())
	_check("VoxelDDA.walk: a ray outside the box gives nothing", VoxelDDA.walk(g, Vector3(-5, 20, 5), Vector3.RIGHT, 10, false).is_empty())


# --- CombatMath --------------------------------------------------------------------------------

func _test_combat_math() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var worst := 0.0
	for k in 200:
		var p := Vector3(rng.randf_range(-50, 50), rng.randf_range(-50, 50), rng.randf_range(-50, 50))
		var v := Vector3(rng.randf_range(-40, 40), rng.randf_range(-40, 40), rng.randf_range(-40, 40))
		var tp := p + Vector3(rng.randf_range(-600, 600), rng.randf_range(-600, 600), rng.randf_range(-600, 600))
		var tv := Vector3(rng.randf_range(-60, 60), rng.randf_range(-60, 60), rng.randf_range(-60, 60))
		var speed := rng.randf_range(300, 900)
		var aim := CombatMath.intercept(p, v, tp, tv, speed)
		var dir := (aim - p).normalized()
		var t := (aim - p).length() / speed
		# The shot inherits the shooter's velocity: where is the shot, where is the target at time t?
		var shot := p + (v + dir * speed) * t
		var target := tp + tv * t
		worst = maxf(worst, shot.distance_to(target))
	_check("intercept: exact for constant velocities (inherited shooter velocity), worst miss %.4f m" % worst, worst < 0.01, "worst %f" % worst)
	var still := CombatMath.intercept(Vector3.ZERO, Vector3.ZERO, Vector3(0, 0, -300), Vector3.ZERO, 500.0)
	_check("intercept: a still target is aimed at directly", still.distance_to(Vector3(0, 0, -300)) < 1e-3)
	var fast := CombatMath.intercept(Vector3.ZERO, Vector3.ZERO, Vector3(300, 0, 0), Vector3(900, 0, 0), 500.0)
	_check("intercept: falls back to the target when unsolvable", fast.distance_to(Vector3(300, 0, 0)) < 1e-3)
	var acc := CombatMath.pn_accel(Vector3.ZERO, Vector3(0, 0, -200), Vector3(0, 0, -1000), Vector3(50, 0, 0), 4.0)
	_check("pn_accel turns towards a crossing target", acc.x > 0.0 and absf(acc.z) < absf(acc.x))
	var none := CombatMath.pn_accel(Vector3.ZERO, Vector3(0, 0, 100), Vector3(0, 0, -1000), Vector3.ZERO, 4.0)
	_check("pn_accel is zero when the target is not closing", none.length() < 1e-6)
	var t_hit := CombatMath.segment_ellipsoid(Vector3(-10, 0, 0), Vector3(10, 0, 0), Vector3.ZERO, Basis.IDENTITY, Vector3(2, 1, 1))
	_check("segment_ellipsoid: entry at the surface", absf(t_hit - 0.4) < 1e-4, "t %f" % t_hit)
	_check("segment_ellipsoid: miss is -1", CombatMath.segment_ellipsoid(Vector3(-10, 5, 0), Vector3(10, 5, 0), Vector3.ZERO, Basis.IDENTITY, Vector3(2, 1, 1)) == -1.0)
	_check("segment_ellipsoid: a segment starting inside is ignored", CombatMath.segment_ellipsoid(Vector3(0, 0, 0), Vector3(10, 0, 0), Vector3.ZERO, Basis.IDENTITY, Vector3(2, 1, 1)) == -1.0)
	_check("segment_ellipsoid: a segment that stops short is a miss", CombatMath.segment_ellipsoid(Vector3(-10, 0, 0), Vector3(-5, 0, 0), Vector3.ZERO, Basis.IDENTITY, Vector3(2, 1, 1)) == -1.0)


# --- Weapons registry --------------------------------------------------------------------------

func _test_weapons() -> void:
	var defs := Weapons.all()
	_check("Weapons loads 11 defs", defs.size() == 11, "got %d" % defs.size())
	var miss := ""
	for b in WEAPON_BLOCKS:
		var d := Weapons.for_block(b)
		if d == null or Blocks.id_by_name(d.block_name) != b and not (b == Blocks.LASER_M):
			miss += " " + Blocks.NAME[b]
		elif d != null and not Weapons.is_weapon(b):
			miss += " !" + Blocks.NAME[b]
	_check("for_block resolves every weapon block", miss == "", "missing:" + miss)
	_check("legacy LASER maps to laser_s", Weapons.for_block(Blocks.LASER) != null and Weapons.for_block(Blocks.LASER).id == "laser_s")
	_check("a hull block is not a weapon", Weapons.for_block(Blocks.HULL) == null and not Weapons.is_weapon(Blocks.HULL))
	var fam_ok := true
	for d in defs:
		if d.size != "S" and Modules.FAMILY_ALSO.get(Blocks.id_by_name(d.block_name), -1) != Blocks.TURRET and Blocks.id_by_name(d.block_name) != Blocks.TURRET:
			fam_ok = false
	_check("every M and L weapon belongs to the TURRET family", fam_ok)
	_check("shield defs: 2, by block", Weapons.shields().size() == 2 and Weapons.shield_def(Blocks.SHIELD_M) != null
		and Weapons.shield_def(Blocks.SHIELD_L).capacity > Weapons.shield_def(Blocks.SHIELD_M).capacity)
	var mounts_ok := true
	for d in defs:
		if d.mount_key != Modules.mount_key(Blocks.id_by_name(d.block_name)):
			mounts_ok = false
	_check("def mount_key matches Modules.mount_key", mounts_ok)
	var desc := Weapons.describe(Weapons.get_def("cannon_m"))
	_check("describe: 'Kinetic M - 100 dmg/s - 600 m - strong vs armor, weak vs shields'", desc == "Kinetic M - 100 dmg/s - 600 m - strong vs armor, weak vs shields", desc)
	# A 12th def through dir_override.
	var dir := "user://combat_data_test_defs/"
	DirAccess.make_dir_recursive_absolute(dir)
	for d in defs:
		ResourceSaver.save(d, dir + d.id + ".tres")
	var extra := Weapons.get_def("cannon_s").duplicate() as WeaponDef
	extra.id = "test_gun"
	extra.block_name = ""
	ResourceSaver.save(extra, dir + "test_gun.tres")
	Weapons.dir_override = dir
	_check("dir_override: a 12th def is loaded", Weapons.all().size() == 12 and Weapons.get_def("test_gun") != null)
	Weapons.dir_override = ""
	_check("dir_override cleared: back to 11", Weapons.all().size() == 11 and Weapons.get_def("test_gun") == null)
	for f in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir + f)
	DirAccess.remove_absolute(dir)


func _test_tuning_keys() -> void:
	var t := Tuning.g()
	var old_c := t.combat_dps
	var old_t := t.turret_dps
	var old_m := t.weapon_dmg_mult
	var ls := Weapons.get_def("laser_s")
	var lm := Weapons.get_def("laser_m")
	_check("tuning_key defs: laser_s follows combat_dps, laser_m turret_dps",
		ls.tuning_key == "combat_dps" and lm.tuning_key == "turret_dps"
		and is_equal_approx(Weapons.stat(ls, "amount", FactionKits.WORLD), old_c) and is_equal_approx(Weapons.stat(lm, "amount", FactionKits.WORLD), old_t))
	t.combat_dps = old_c + 37.0
	t.turret_dps = old_t + 11.0
	_check("tuning_key defs follow a Tuning change", is_equal_approx(Weapons.stat(ls, "amount", FactionKits.WORLD), old_c + 37.0)
		and is_equal_approx(Weapons.stat(lm, "amount", FactionKits.WORLD), old_t + 11.0))
	t.combat_dps = old_c
	t.turret_dps = old_t
	t.weapon_dmg_mult = 2.0
	_check("weapon_dmg_mult scales amount", is_equal_approx(Weapons.stat(Weapons.get_def("cannon_s"), "amount", FactionKits.WORLD), Weapons.get_def("cannon_s").amount * 2.0))
	t.weapon_dmg_mult = old_m
	_check("laser_s default amount is 200, turret_dps stays in the retuned band", is_equal_approx(old_c, 200.0) and old_t >= 95.0 and old_t <= 200.0, "%f %f" % [old_c, old_t])
	_check("RaidSim is decoupled from turret_dps (own sim_turret_dps knob)", is_equal_approx(t.sim_turret_dps, 95.0))


func _test_flavour() -> void:
	var fl := Weapons.flavour()
	var fac_ids: Array[String] = []
	for f in Factions.all():
		fac_ids.append(f.id)
	var ok := not fl.is_empty()
	var why := ""
	for fid: String in fl:
		if not fac_ids.has(fid):
			ok = false
			why = "unknown faction " + fid
		for fam: String in (fl[fid] as Dictionary):
			if not Weapons.FLAVOUR_FAMILIES.has(fam):
				ok = false
				why = "unknown family " + fam
			for st: String in ((fl[fid] as Dictionary)[fam] as Dictionary):
				var m: float = ((fl[fid] as Dictionary)[fam] as Dictionary)[st]
				if not Weapons.FLAVOUR_STATS.has(st):
					ok = false
					why = "unknown stat " + st
				if m < 0.9 - 1e-9 or m > 1.1 + 1e-9:
					ok = false
					why = "%s %s %s = %f" % [fid, fam, st, m]
	_check("flavour: known factions, families and stats, every factor within 0.9..1.1", ok, why)
	var cranefolk := Factions.get_def("cranefolk")
	var kit := cranefolk.kit.id if cranefolk != null and cranefolk.kit != null else -1
	var cannon := Weapons.get_def("cannon_s")
	_check("flavour: Cranefolk kinetic amount +10 %", kit >= 0
		and is_equal_approx(Weapons.stat(cannon, "amount", kit), Weapons.stat(cannon, "amount", FactionKits.WORLD) * 1.1))
	var stats_ok := true
	for k in Weapons.FLAVOUR_STATS:
		if not (k in ["amount", "rate", "range_m", "speed", "radius", "reload_s", "salvo_gap_s", "lifetime_s", "lock_s", "regen", "capacity", "delay_s", "collapse_s"]):
			stats_ok = false
	_check("flavour stat names are plain numbers", stats_ok)


func _test_loadouts() -> void:
	var f := FileAccess.open("res://data/combat/loadouts.json", FileAccess.READ)
	var data: Variant = JSON.parse_string(f.get_as_text()) if f != null else null
	_check("loadouts.json parses", data is Dictionary)
	if not (data is Dictionary):
		return
	var classes: Dictionary = (data as Dictionary).get("classes", {})
	var class_ids: Array[String] = []
	for c in ShipClasses.all():
		class_ids.append(c.id)
	var ok := not classes.is_empty()
	var why := ""
	for cid: String in classes:
		if not class_ids.has(cid):
			ok = false
			why = "unknown class " + cid
		var row: Dictionary = classes[cid]
		for key: String in row:
			if key in ["guns", "turrets"]:
				for wid: String in (row[key] as Array):
					if Weapons.get_def(wid) == null:
						ok = false
						why = "unknown weapon %s in %s" % [wid, cid]
			elif not (key in ["shields", "shields_l", "pd", "firepower", "toughness", "shield", "keep_cargo"]):
				ok = false
				why = "unknown key %s in %s" % [key, cid]
	_check("loadouts: only known defs, keys and ship classes", ok, why)
	var bias: Dictionary = (data as Dictionary).get("bias", {})
	var fac_ids: Array[String] = []
	for fd in Factions.all():
		fac_ids.append(fd.id)
	var bias_ok := true
	for fid: String in bias:
		if not fac_ids.has(fid):
			bias_ok = false
		for k: String in (bias[fid] as Dictionary):
			if k in ["shields", "armor"]:
				continue
			if k == "pod":
				for pc: String in ((bias[fid] as Dictionary)[k] as Array):
					if not class_ids.has(pc):
						bias_ok = false
				continue
			if Weapons.get_def(k) == null or Weapons.get_def((bias[fid] as Dictionary)[k] as String) == null:
				bias_ok = false
	_check("loadouts bias: known factions and defs", bias_ok)
	var cap_ok := true
	for c in ShipClasses.all():
		if not classes.has(c.id):
			cap_ok = false
	_check("loadouts: every ship class has a row", cap_ok)


func _all_blocks() -> Array[int]:
	var out: Array[int] = WEAPON_BLOCKS.duplicate()
	out.append_array([Blocks.SHIELD_M, Blocks.SHIELD_L, Blocks.ARMOR_T])
	return out


# --- economy -----------------------------------------------------------------------------------

func _test_economy() -> void:
	var bad := ""
	for d in Weapons.all():
		var b := Blocks.id_by_name(d.block_name)
		if b == Blocks.LASER_M or b == Blocks.TURRET:
			if (Economy.SHIP_UNLOCK.get(b, -1) as int) != d.unlock_level:
				bad += " " + d.id
			continue
		if (Economy.SHIP_UNLOCK.get(b, -1) as int) != d.unlock_level:
			bad += " " + d.id
	for sd in Weapons.shields():
		if (Economy.SHIP_UNLOCK.get(Blocks.id_by_name(sd.block_name), -1) as int) != sd.unlock_level:
			bad += " " + sd.id
	_check("SHIP_UNLOCK equals unlock_level of every def", bad == "", "differs:" + bad)
	var ship_listed: Array[int] = []
	for grp in Economy.SHIP_GROUPS:
		for id: int in (grp["ids"] as Array):
			ship_listed.append(id)
	var station_listed: Array[int] = []
	for grp in Economy.STATION_GROUPS:
		for id: int in (grp["ids"] as Array):
			station_listed.append(id)
	var miss_ship := ""
	for b in _all_blocks():
		if not ship_listed.has(b):
			miss_ship += " " + (Blocks.NAME[b] as String)
	_check("SHIP_GROUPS list every weapon, shield and ARMOR_T", miss_ship == "", "missing:" + miss_ship)
	var miss_station := ""
	for b: int in [Blocks.TURRET, Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M, Blocks.PD_S, Blocks.LASER_L, Blocks.RAIL_L,
			Blocks.TORPEDO_L, Blocks.SHIELD_M, Blocks.SHIELD_L, Blocks.ARMOR_T]:
		if not station_listed.has(b):
			miss_station += " " + (Blocks.NAME[b] as String)
	_check("STATION_GROUPS list the station weapons, shields and ARMOR_T", miss_station == "", "missing:" + miss_station)
	var names: Array[String] = []
	for grp in Economy.SHIP_GROUPS:
		names.append(grp["name"] as String)
	_check("SHIP_GROUPS: Modules, Weapons, Defense", names.has("Weapons") and names.has("Defense") and names.has("Modules"))
	var modules_ids: Array = []
	for grp in Economy.SHIP_GROUPS:
		if grp["name"] == "Modules":
			modules_ids = grp["ids"] as Array
	_check("SHIP_GROUPS Modules no longer lists LASER_M and TURRET", not modules_ids.has(Blocks.LASER_M) and not modules_ids.has(Blocks.TURRET))
	var flat := true
	var concat: Array[int] = []
	for grp in Economy.SHIP_GROUPS:
		for id: int in (grp["ids"] as Array):
			concat.append(id)
	for id in concat:
		if not Economy.SHIP_PALETTE.has(id):
			flat = false
	_check("SHIP_PALETTE is the concatenation of the groups", flat and concat.size() == Economy.SHIP_PALETTE.size())
	var sconcat: Array[int] = []
	for grp in Economy.STATION_GROUPS:
		for id: int in (grp["ids"] as Array):
			sconcat.append(id)
	_check("STATION_PALETTE is the concatenation of the groups", sconcat == Array(Economy.STATION_PALETTE))
	var cost_ok := true
	for b in _all_blocks():
		if not Economy.buildable(b):
			cost_ok = false
	_check("every weapon, shield and ARMOR_T has a COST row", cost_ok)
	_check("kits: one per weapon and shield", Economy.kit_item(Blocks.CANNON_S) != "" and Economy.kit_item(Blocks.SHIELD_L) != ""
		and Economy.item_name(Economy.kit_item(Blocks.RAIL_L)) != Economy.kit_item(Blocks.RAIL_L))
	_check("input actions fire_secondary and turret_mode exist", InputMap.has_action("fire_secondary") and InputMap.has_action("turret_mode"))


# --- Combat facade -----------------------------------------------------------------------------

func _test_apply_hit() -> void:
	var cb := Combat.new()
	_holder.add_child(cb)
	var g := _bar(8, Blocks.HULL)
	var body := _body(g)
	var landed: Array = []
	cb.hit_landed.connect(func(_s: Node, _t: VoxelBody, layer: int, amount: float, _p: Vector3) -> void: landed.append([layer, amount]))
	var p := body.to_global(body.origin_offset + Vector3(0.5, 1.5, 1.5))
	var i := g.index(0, 1, 1)
	var h0 := g.hp[i]
	cb.apply_hit(body, p, Vector3.LEFT, Damage.Type.BEAM, 10.0, 0.5, null, 1, p + Vector3(-50, 0, 0))
	_check("apply_hit: damages the body and emits hit_landed", g.hp[i] < h0 and landed.size() == 1 and ((landed[0] as Array)[0] as int) == Damage.Layer.HULL, "landed %s" % [landed])
	var s := Ship.new()
	_holder.add_child(s)
	s.setup_ship(Blueprints.pirate(), 1)
	var sp := s.com_world()
	var si := s.grid.hp.duplicate()
	cb.apply_hit(s, sp, Vector3.UP, Damage.Type.BEAM, 50.0, 2.0, null, 1, sp + Vector3(0, 50, 0))
	_check("apply_hit: same team does nothing", s.grid.hp == si)
	cb.apply_hit(s, sp, Vector3.UP, Damage.Type.BEAM, 50.0, 2.0, null, 0, sp + Vector3(0, 50, 0))
	_check("apply_hit: other team hurts", s.grid.hp != si)
	_check("Combat stubs: pools are empty", cb.projectile_count() == 0 and cb.missile_count() == 0
		and cb.hostile_missiles(0, Vector3.ZERO, 1000.0).is_empty() and cb.missiles_targeting(body) == 0)
	var sh := ShieldSystem.attach(body)
	_check("ShieldSystem stub: attach sets body.shield, never up", body.shield == sh and not sh.is_up() and sh.fraction() == 0.0
		and ShieldSystem.first_hit(Vector3.ZERO, Vector3(10, 0, 0), 0).is_empty())
	_check("Ship has weapons, soft_target, turret_mode, cmd_fire_secondary", s.weapons != null and s.soft_target == null
		and s.turret_mode == 0 and not s.cmd_fire_secondary and s.has_signal("weapon_fired"))
	_check("Combat.current is set while the node is in the tree", Combat.current == cb)
	s.queue_free()
	body.queue_free()
	cb.queue_free()
