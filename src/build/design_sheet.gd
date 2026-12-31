class_name DesignSheet
extends RefCounted
## Design sheet (docs/plan-builder-1.md, P3a): what a design is worth, measured from its blocks alone. A pure
## function of the cells and the voxel size, so the blueprint library, the contracts (P3b) and tests read the same
## numbers. Reads the block tables (`Blocks.MASS`, `Blocks.HP`), the module tables (`Modules.POWER`, `FAMILY`,
## `FAMILY_ALSO`), the weapon and shield defs and `Tuning`; changes nothing.
##
## `measure` returns:
##   "blocks"      non-air cells (module fillers count: they are cells)
##   "counts"      block id -> cells
##   "size_cells"  Vector3i, bounding box of the occupied cells
##   "voxel_size"  metres per cell (`voxel_size_known` false when the clip does not say: 0.5 m is assumed)
##   "size_m"      Vector3, bounding box in metres
##   "cargo_units" strength of the cargo bays (legacy cell 1, CARGO_M 12, CARGO_L 45), "cargo" = x cargo_per_block,
##                 x the hold scale of the block size for a design the player flies (`flown`, see `flies`)
##   "hp"          sum of the block table hit points (the design as new, not a damaged grid)
##   "mass"        t, sum of block density x voxel volume, empty cargo
##   "thruster_units", "thrust" (`Ship.thrust_of`, with the drive scale of the block size for `flown`) and "accel" (thrust / mass, m/s^2)
##   "turrets"     {"s", "m", "l", "total", "dps"}: every weapon block by socket size, dps from `Weapons.dps`
##   "shields"     {"generators", "capacity", "regen"}: as ShieldSystem sums them (stack factor, shield_mult), no kit
##   "modules"     anchor id -> count for the module anchors (weapons and legacy single cells included)
##   "cores"       CORE cells (a clip never carries one, a ship grid does)
##   "hangars"     {"count", "drones", "by_kind"}: hangar anchors, the drones they hold and the split by drone kind
##                 (data/combat/drones.json), stage 2(a) track A
##   "exposed"     `Subsystems.exposed` of the design: Kind -> [exposed, total]; {} for a design without module anchors
##                 (and while that function is a stub)
##   "ship"        a clip that is a ship design (only `measure`): its sheet names the hardpoints
##
## Items fitted to a live grid (`measure_grid`, `live`) count in dps, shields, thrust and holds; a clip has none.
##
## `live` is the short form for build mode, worked out from the grid's own accounts so that it costs no frame:
##   "mass", "thrusters" (units), "thrust", "accel", "turn" (yaw, deg/s^2: torque over inertia), "goods", "ore" (hold),
##   "shield" (capacity), "points" (hardpoints), "beams" (lasers built, of which "beam_cap" fire)

const DEFAULT_VOXEL_SIZE := 0.5
const DRONES_PATH := "res://data/combat/drones.json"
## "Exposed" line order and names (Subsystems.Kind -> text).
const EXPOSED_ORDER: Array[int] = [Subsystems.Kind.SHIELD, Subsystems.Kind.THRUSTER, Subsystems.Kind.WEAPON,
	Subsystems.Kind.HANGAR, Subsystems.Kind.JUMP, Subsystems.Kind.CORE]
const EXPOSED_NAME := {Subsystems.Kind.SHIELD: "shield", Subsystems.Kind.THRUSTER: "thrusters", Subsystems.Kind.WEAPON: "weapons",
	Subsystems.Kind.HANGAR: "hangar", Subsystems.Kind.JUMP: "jump drive", Subsystems.Kind.CORE: "core"}

static var _drones: Dictionary = {}
static var _drones_loaded := false


## Whether the player can fly this design himself: only then does a sheet show the forces and the hold of its block size.
## In a campaign he cannot, and contracts measure the design as they always did.
static func flies(state: GameState, clip: VoxelClip) -> bool:
	return state != null and state.creative and clip != null and clip.is_ship()


## Sheet of a blueprint clip. Its voxel size is used when it has one.
static func measure(clip: VoxelClip, flown := false) -> Dictionary:
	if clip == null:
		return {}
	var s := _measure(clip.ids, clip.size, clip.voxel_size, flown)
	if _has_anchor(s["counts"] as Dictionary):
		s["exposed"] = Subsystems.exposed(_grid_of(clip))
	s["ship"] = clip.is_ship()
	return s


## Sheet of a live grid (a ship or station body). `voxel_size` is the body's. Padded cells are skipped.
static func measure_grid(g: VoxelGrid, voxel_size: float, flown := false) -> Dictionary:
	if g == null:
		return {}
	var ids := PackedByteArray()
	ids.resize(g.sx * g.sy * g.sz)
	var i := 0
	for z in g.sz:
		for y in g.sy:
			var row := g.index(0, y, z)
			for x in g.sx:
				ids[i] = g.cells[row + x]
				i += 1
	var s := _measure(ids, Vector3i(g.sx, g.sy, g.sz), voxel_size, flown)
	if not g.items.is_empty():
		_add_items(s, g, flown)
	if _has_anchor(s["counts"] as Dictionary):
		s["exposed"] = Subsystems.exposed(g)
	return s


## What the items on the parts of `g` add to a sheet of its blocks.
static func _add_items(s: Dictionary, g: VoxelGrid, flown: bool) -> void:
	var vs := s["voxel_size"] as float
	var thrust := Ship.thrust_of(float(s["thruster_units"] as int) + item_units(g, Blocks.THRUSTER, "thrust"),
			Ship.drive_scale_of(vs) if flown else 1.0)
	s["mass"] = maxf((s["mass"] as float) + item_mass(g) * vs * vs * vs, 0.01)
	s["thrust"] = thrust
	s["accel"] = thrust / maxf(s["mass"] as float, 0.01)
	s["cargo"] = (s["cargo"] as float) + item_units(g, Blocks.CARGO, "units") * Tuning.g().cargo_per_block \
			* (Ship.cargo_scale_of(vs) if flown else 1.0)
	var turrets := s["turrets"] as Dictionary
	turrets["dps"] = (turrets["dps"] as float) + item_dps(g, 0)
	var shields := s["shields"] as Dictionary
	var add := item_shield(g, 0)
	var stack := ShieldSystem.stack_factor(shields["generators"] as int)
	shields["capacity"] = (shields["capacity"] as float) + add.x * stack
	shields["regen"] = (shields["regen"] as float) + add.y * stack


## Module units of `family` that the items add to (or take from) the blocks' own, through stat `key`.
static func item_units(g: VoxelGrid, family: int, key: String) -> float:
	var total := 0.0
	var ids := Modules.family_ids(family)
	for c: Vector3i in g.items:
		var block := g.get_at(c.x, c.y, c.z)
		if ids.has(block):
			total += float(Modules.POWER.get(block, 1) as int) * (Items.derive(g.items[c] as String).mult(key) - 1.0)
	return total


## Block mass (per cell volume) the items add to or take from the parts they sit on ("light", "large").
static func item_mass(g: VoxelGrid) -> float:
	var total := 0.0
	for at: Vector3i in g.items:
		var f := Items.derive(g.items[at] as String).mult("mass")
		if f == 1.0:
			continue
		for o in Modules.footprint(g.get_at(at.x, at.y, at.z), g.rot[g.index(at.x, at.y, at.z)]):
			var c := at + o
			total += (f - 1.0) * Blocks.MASS[g.get_at(c.x, c.y, c.z)]
	return total


## Damage per second the items on the weapons add, with the kit `kit_id`. A mining laser leaves the gun as it is.
static func item_dps(g: VoxelGrid, kit_id: int) -> float:
	var total := 0.0
	for c: Vector3i in g.items:
		var d := Weapons.for_block(g.get_at(c.x, c.y, c.z))
		if d != null:
			total += Weapons.dps(Weapons.fitted(d, g.items[c] as String), kit_id) - Weapons.dps(d, kit_id)
	return total


## (capacity, regeneration) the items on the generators add, before stacking, with the kit `kit_id`.
static func item_shield(g: VoxelGrid, kit_id: int) -> Vector2:
	var add := Vector2.ZERO
	var mult := Tuning.g().shield_mult
	for c: Vector3i in g.items:
		var sd := Weapons.shield_def(g.get_at(c.x, c.y, c.z))
		if sd != null:
			var mod := Items.derive(g.items[c] as String)
			add.x += sd.capacity * Weapons.flavour_mult("shield", "capacity", kit_id) * mult * (mod.mult("capacity") - 1.0)
			add.y += sd.regen * Weapons.flavour_mult("shield", "regen", kit_id) * mult * (mod.mult("regen") - 1.0)
	return add


## True when a count table holds a module anchor (subsystems are modules; a design without one skips the exposure walk).
static func _has_anchor(counts: Dictionary) -> bool:
	for k: Variant in counts:
		if Modules.is_anchor(k as int):
			return true
	return false


## A throw-away grid with the cells and orientations of a clip, for the exposure walk.
static func _grid_of(clip: VoxelClip) -> VoxelGrid:
	var g := VoxelGrid.new(clip.size.x, clip.size.y, clip.size.z)
	var i := 0
	for z in clip.size.z:
		for y in clip.size.y:
			for x in clip.size.x:
				var id := clip.ids[i]
				if id != 0:
					g.set_at(x, y, z, id, 128, clip.rots[i] if i < clip.rots.size() else 0)
				i += 1
	return g


# --- hardpoints and live numbers ------------------------------------------------------------------

## What counts against the hardpoint caps of a ship class, from a block count table: {"s", "m", "l", "shield"}.
static func hardpoints(counts: Dictionary) -> Dictionary:
	var t := _turrets(counts)
	return {"s": t["s"], "m": t["m"], "l": t["l"], "shield": _shields(counts)["generators"]}


## True for a block that takes a weapon or shield mount.
static func is_hardpoint(id: int) -> bool:
	if Weapons.for_block(id) != null:
		return true
	for sd in Weapons.shields():
		if Blocks.id_by_name(sd.block_name) == id:
			return id > 0
	return false


## The numbers of a grid as it stands (see the class doc). Mass and inertia are kept by the grid; of the cells only the
## few block kinds that matter are counted, each by one native scan. The scales are the ship's own.
static func live(g: VoxelGrid, voxel_size: float, drive_scale := 1.0, torque_scale := 1.0, cargo_scale := 1.0) -> Dictionary:
	var counts := {}
	for id in _live_ids():
		var n := g.count_of(id)
		if n > 0:
			counts[id] = n
	var k := voxel_size * voxel_size * voxel_size
	var longest := float(maxi(g.sx, maxi(g.sy, g.sz))) * voxel_size
	var out := {"counts": counts, "mass": (g.m + item_mass(g)) * k, "beam_cap": Ship.lasers_for(longest, g.count), "drive_scale": drive_scale, "torque_scale": torque_scale,
		"cargo_scale": cargo_scale, "voxel_size": voxel_size, "inertia": g.inertia_diag().y * k * voxel_size * voxel_size,
		"item_thrust": item_units(g, Blocks.THRUSTER, "thrust"), "item_cargo": item_units(g, Blocks.CARGO, "units"),
		"item_shield": item_shield(g, 0).x}
	return _derive(out)


## `l` (from `live`) with the blocks `ids` added: what the block in hand would change. The inertia stays: where the
## blocks go is not said.
static func live_with(l: Dictionary, ids: PackedByteArray) -> Dictionary:
	var out := l.duplicate()
	var counts := (l["counts"] as Dictionary).duplicate()
	var vs := l["voxel_size"] as float
	for id in ids:
		counts[id] = (counts.get(id, 0) as int) + 1
		out["mass"] = (out["mass"] as float) + Blocks.MASS[id] * vs * vs * vs
	out["counts"] = counts
	return _derive(out)


## Every block id a live number depends on.
static func _live_ids() -> Array[int]:
	var ids: Array[int] = []
	for family: int in [Blocks.THRUSTER, Blocks.CARGO, Blocks.LASER]:
		ids.append_array(Modules.family_ids(family))
	for id in Blocks.NAME.size():
		if Weapons.for_block(id) != null and not ids.has(id):
			ids.append(id)
	for sd in Weapons.shields():
		var id := Blocks.id_by_name(sd.block_name)
		if id > 0 and not ids.has(id):
			ids.append(id)
	return ids


static func _derive(out: Dictionary) -> Dictionary:
	var counts := out["counts"] as Dictionary
	var thr := _units(counts, Blocks.THRUSTER)
	var thrust := Ship.thrust_of(thr + (out["item_thrust"] as float), out["drive_scale"] as float)
	var torque := float(thr) * Tuning.g().torque_per_thruster * (out["torque_scale"] as float)
	var goods := (float(_units(counts, Blocks.CARGO)) + (out["item_cargo"] as float)) * Tuning.g().cargo_per_block \
			* (out["cargo_scale"] as float)
	out["thrusters"] = thr
	out["thrust"] = thrust
	out["accel"] = thrust / maxf(out["mass"] as float, 0.01)
	out["turn"] = rad_to_deg(torque / maxf(out["inertia"] as float, 0.01))
	out["goods"] = goods
	out["ore"] = goods * Tuning.g().ore_hold_mult
	var shields := _shields(counts)
	out["shield"] = (shields["capacity"] as float) \
			+ (out["item_shield"] as float) * ShieldSystem.stack_factor(shields["generators"] as int)
	out["points"] = hardpoints(counts)
	var beams := 0
	for id in Modules.family_ids(Blocks.LASER):
		beams += counts.get(id, 0) as int
	out["beams"] = beams
	return out


# --- drones ---------------------------------------------------------------------------------------

## data/combat/drones.json "hangars": {mount key: {drone kind: count}}, read once.
static func _drone_rows() -> Dictionary:
	if not _drones_loaded:
		_drones_loaded = true
		if FileAccess.file_exists(DRONES_PATH):
			var f := FileAccess.open(DRONES_PATH, FileAccess.READ)
			if f != null:
				var parsed: Variant = JSON.parse_string(f.get_as_text())
				if parsed is Dictionary and (parsed as Dictionary).get("hangars", null) is Dictionary:
					_drones = (parsed as Dictionary)["hangars"] as Dictionary
	return _drones


## The drones one hangar anchor `id` holds, kind -> count ({} for anything that is no hangar). Insertion order of the file.
static func drone_mix(id: int) -> Dictionary:
	var row: Variant = _drone_rows().get(Modules.mount_key(id), null)
	var out := {}
	if row is Dictionary:
		for k: Variant in (row as Dictionary):
			out[k as String] = (row as Dictionary)[k] as int
	return out


## Drones all the hangar anchors of a grid hold (what the station panel and the sheet call "Drones"); 0 without hangars.
static func drone_capacity(g: VoxelGrid) -> int:
	if g == null:
		return 0
	var n := 0
	for id: int in Modules.HANGARS:
		var c := g.count_of(id)
		if c > 0:
			for k: Variant in drone_mix(id):
				n += c * (drone_mix(id)[k] as int)
	return n


static func _measure(ids: PackedByteArray, size: Vector3i, voxel_size: float, flown: bool) -> Dictionary:
	var known := voxel_size > 0.0
	var vs := voxel_size if known else DEFAULT_VOXEL_SIZE
	var counts := {}
	var mn := size
	var mx := Vector3i(-1, -1, -1)
	var sxy := size.x * size.y
	var n := ids.size()
	var i := 0
	while i < n:
		var id := ids[i]
		if id == 0:
			i += 1
			continue
		counts[id] = (counts.get(id, 0) as int) + 1
		var x := i % size.x
		var y := (i / size.x) % size.y
		var z := i / sxy
		mn = Vector3i(mini(mn.x, x), mini(mn.y, y), mini(mn.z, z))
		mx = Vector3i(maxi(mx.x, x), maxi(mx.y, y), maxi(mx.z, z))
		i += 1
	var blocks := 0
	var hp := 0.0
	var density := 0.0
	for k: Variant in counts:
		var id := k as int
		var c := counts[k] as int
		blocks += c
		hp += Blocks.HP[id] * float(c)
		density += Blocks.MASS[id] * float(c)
	var tg := Tuning.g()
	var mass := density * vs * vs * vs
	var thr := _units(counts, Blocks.THRUSTER)
	var thrust := Ship.thrust_of(thr, Ship.drive_scale_of(vs) if flown else 1.0)
	var cargo_units := _units(counts, Blocks.CARGO)
	var box := (mx - mn + Vector3i.ONE) if blocks > 0 else Vector3i.ZERO
	return {
		"blocks": blocks,
		"counts": counts,
		"size_cells": box,
		"voxel_size": vs,
		"voxel_size_known": known,
		"size_m": Vector3(box) * vs,
		"cargo_units": cargo_units,
		"cargo": float(cargo_units) * tg.cargo_per_block * (Ship.cargo_scale_of(vs) if flown else 1.0),
		"hp": hp,
		"mass": mass,
		"thruster_units": thr,
		"thrust": thrust,
		"accel": thrust / maxf(mass, 0.01),
		"turrets": _turrets(counts),
		"shields": _shields(counts),
		"modules": _modules(counts),
		"cores": counts.get(Blocks.CORE, 0) as int,
		"hangars": _hangars(counts),
		"exposed": {},
	}


## Same rule as `Modules.units` (count x POWER over a family), on a count table instead of a grid.
static func _units(counts: Dictionary, family: int) -> int:
	var total := (counts.get(family, 0) as int) * (Modules.POWER.get(family, 1) as int)
	for m: int in Modules.FAMILY:
		if Modules.FAMILY[m] == family:
			total += (counts.get(m, 0) as int) * (Modules.POWER.get(m, 1) as int)
	for m: int in Modules.FAMILY_ALSO:
		if Modules.FAMILY_ALSO[m] == family:
			total += (counts.get(m, 0) as int) * (Modules.POWER.get(m, 1) as int)
	return total


static func _turrets(counts: Dictionary) -> Dictionary:
	var out := {"s": 0, "m": 0, "l": 0, "total": 0, "dps": 0.0}
	for k: Variant in counts:
		var def := Weapons.for_block(k as int)
		if def == null:
			continue
		var c := counts[k] as int
		var key := def.size.to_lower()
		if out.has(key):
			out[key] = (out[key] as int) + c
		out["total"] = (out["total"] as int) + c
		out["dps"] = (out["dps"] as float) + Weapons.dps(def, 0) * float(c)
	return out


## Capacity and regeneration of the generators as `ShieldSystem._update_stats` sums them for a body of scale 1
## and no faction kit.
static func _shields(counts: Dictionary) -> Dictionary:
	var cap := 0.0
	var reg := 0.0
	var gens := 0
	var mult := Tuning.g().shield_mult
	for sd in Weapons.shields():
		var n := counts.get(Blocks.id_by_name(sd.block_name), 0) as int
		if n == 0:
			continue
		gens += n
		cap += float(n) * sd.capacity * mult
		reg += float(n) * sd.regen * mult
	var stack := ShieldSystem.stack_factor(gens)
	return {"generators": gens, "capacity": cap * stack, "regen": reg * stack}


## Hangar anchors and the drones they hold, from the counts and data/combat/drones.json.
static func _hangars(counts: Dictionary) -> Dictionary:
	var out := {"count": 0, "drones": 0, "by_kind": {}}
	var by_kind := out["by_kind"] as Dictionary
	for id: int in Modules.HANGARS:
		var c := counts.get(id, 0) as int
		if c == 0:
			continue
		out["count"] = (out["count"] as int) + c
		var mix := drone_mix(id)
		for k: Variant in mix:
			var n := c * (mix[k] as int)
			by_kind[k] = (by_kind.get(k, 0) as int) + n
			out["drones"] = (out["drones"] as int) + n
	return out


static func _modules(counts: Dictionary) -> Dictionary:
	var out := {}
	for k: Variant in counts:
		if Modules.is_anchor(k as int):
			out[k] = counts[k]
	return out


# --- text -----------------------------------------------------------------------------------------

## The sheet as display lines for the library panel (empty for an empty sheet).
static func lines(s: Dictionary) -> Array[String]:
	var out: Array[String] = []
	if s.is_empty() or (s["blocks"] as int) == 0:
		return out
	var sz := s["size_m"] as Vector3
	var cells := s["size_cells"] as Vector3i
	out.append("%d blocks, %dx%dx%d cells (%.1f x %.1f x %.1f m)" % [s["blocks"], cells.x, cells.y, cells.z, sz.x, sz.y, sz.z])
	out.append("Hull %d HP, mass %.1f t, cargo %d" % [roundi(s["hp"] as float), s["mass"] as float, roundi(s["cargo"] as float)])
	var thr := s["thruster_units"] as int
	if thr > 0:
		out.append("Thrust %d N (%d units), acceleration %.1f m/s2" % [roundi(s["thrust"] as float), thr, s["accel"] as float])
	else:
		out.append("No thrusters")
	var t := s["turrets"] as Dictionary
	if (t["total"] as int) > 0:
		out.append("Weapons %d (S %d, M %d, L %d), %d dmg/s" % [t["total"], t["s"], t["m"], t["l"], roundi(t["dps"] as float)])
	else:
		out.append("No weapons")
	var sh := s["shields"] as Dictionary
	if (sh["generators"] as int) > 0:
		out.append("Shield %d generators, %d capacity, %d/s" % [sh["generators"], roundi(sh["capacity"] as float), roundi(sh["regen"] as float)])
	else:
		out.append("No shield")
	if s.get("ship", false) as bool:
		var box := s["size_m"] as Vector3
		var cls := ShipClasses.hull_class(maxf(box.x, maxf(box.y, box.z)), s["blocks"] as int)
		if cls != null:
			var p := hardpoints(s["counts"] as Dictionary)
			out.append("Hardpoints (%s): S %d/%d, M %d/%d, L %d/%d, shields %d/%d" % [cls.display_name, p["s"], cls.hp_s,
				p["m"], cls.hp_m, p["l"], cls.hp_l, p["shield"], cls.shield_max])
	var hg: Variant = s.get("hangars", null)
	if hg is Dictionary and (hg as Dictionary).get("count", 0) as int > 0:
		out.append(hangar_line(hg as Dictionary))
	var ex := exposed_line(s.get("exposed", {}) as Dictionary)
	if ex != "":
		out.append(ex)
	var mods := s["modules"] as Dictionary
	var parts: Array[String] = []
	var ids: Array = mods.keys()
	ids.sort()
	for k: Variant in ids:
		var id := k as int
		if Weapons.for_block(id) != null or id == Blocks.LASER or id == Blocks.THRUSTER or id == Blocks.CARGO \
				or Modules.HANGARS.has(id):
			continue
		parts.append("%d %s" % [mods[k], Blocks.NAME[id]])
	if not parts.is_empty():
		out.append("Modules: " + ", ".join(parts))
	return out


## "Hangars 2 · Drones 8 (6 combat, 2 interceptor)" from the "hangars" entry of a sheet.
static func hangar_line(hg: Dictionary) -> String:
	var kinds: Array[String] = []
	var by_kind := hg.get("by_kind", {}) as Dictionary
	for k: Variant in by_kind:
		kinds.append("%d %s" % [by_kind[k], k])
	return "Hangars %d \u00b7 Drones %d (%s)" % [hg["count"], hg["drones"], ", ".join(kinds)]


## "Exposed: shield 1/2, thrusters 3/6, hangar 0/1" (a subsystem is exposed when no armour stands in front of it) from the
## "exposed" entry of a sheet; "" for an empty entry or one without any subsystem.
static func exposed_line(ex: Dictionary) -> String:
	var parts: Array[String] = []
	for kind in EXPOSED_ORDER:
		var row: Variant = ex.get(kind, null)
		if not (row is Array):
			continue
		var pair := row as Array
		if pair.size() < 2:
			continue
		var open_n: int = pair[0]
		var total: int = pair[1]
		if total <= 0:
			continue
		parts.append("%s %d/%d" % [EXPOSED_NAME[kind], open_n, total])
	return "" if parts.is_empty() else "Exposed: " + ", ".join(parts)
