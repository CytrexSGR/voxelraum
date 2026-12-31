extends SceneTree
## Stage-1 multiplayer spike 1.1 (docs/plan-mp-stage1.md, 1.1-mirror): an EditJournal recorded on the host and applied
## to GridMirror copies reproduces every body exactly (cells, orientation, paint, hit-point bands, anchor, split parts
## in host order, a hull estimate) through real fights. The mirror is compared with the live body after EVERY physics
## tick (cheap checks) and with a full band walk every FULL_EVERY ticks and at the end.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_mp_mirror.gd -- [--only=<name>]
## Prints MIRROR lines (ticks, diffs, events, bytes), PASS / FAIL per test and `failed: N`.

const FULL_EVERY := 5
const FAC := "shipwrights"
## Beam damage is turned up so a 60 s fight breaks hulls apart (the reference ships hold much longer at 1.0).
const DMG := 4.0
## Hull robustness of the fight ships, so both stand for most of 60 s.
const TOUGH := 3.0

var _failed := 0
var _holder: Node3D
var _combat: Combat
var _rig: Rig
var _pieces := 0


## One journal, the mirrors of every body it knows, and the comparison after each tick.
class Rig:
	extends RefCounted
	var journal := EditJournal.new()
	var mirrors: Dictionary = {}   # local key -> GridMirror
	var tick := 0
	var diffs := 0
	var first_diff := ""
	var checks := 0
	var splits := 0          # bodies that broke off
	var split_cells := 0
	var bytes := 0
	var batches := 0
	var removed_cells := 0
	var band_events := 0
	var errors: Array[String] = []

	func watch(b: VoxelBody) -> void:
		b.journal = journal
		mirrors[journal.key_of(b)] = GridMirror.from_body(b)

	## Call before the frame in which the host acts.
	func begin() -> void:
		tick += 1
		journal.begin_tick(tick)

	## Call after the frame: apply what was recorded, then compare every live body with its mirror.
	func sync(full: bool) -> void:
		for key in journal.pending_keys():
			var batch := journal.take_key(key)
			bytes += EditJournal.encoded_size(batch)
			batches += 1
			var m := mirrors.get(key) as GridMirror
			if m == null:
				errors.append("tick %d: no mirror for body key %d" % [tick, key])
				continue
			for e: Dictionary in (batch["ticks"] as Array):
				removed_cells += (e.get("removed", PackedInt32Array()) as PackedInt32Array).size()
				band_events += (e.get("hp_band", PackedInt32Array()) as PackedInt32Array).size() / 2
			m.apply(batch)
			if not m.errors.is_empty():
				errors.append("tick %d key %d: %s" % [tick, key, m.errors[0]])
				m.errors.clear()
			# Bind the children the host created to the ones the mirror derived, ordinal by ordinal, in order.
			var at := 0
			for s: Dictionary in (batch["splits"] as Array):
				var found := false
				while at < m.split_log.size():
					var entry := m.split_log[at]
					at += 1
					if (entry["ordinal"] as int) == (s["ordinal"] as int) and entry["child"] != null:
						var child := entry["child"] as GridMirror
						mirrors[s["child"] as int] = child
						splits += 1
						split_cells += child.grid.count
						found = true
						break
				if not found:
					errors.append("tick %d: host split ordinal %d has no mirror part" % [tick, s["ordinal"] as int])
		for key: int in mirrors:
			var b := journal.body_of(key)
			if b == null:
				continue
			checks += 1
			var d := (mirrors[key] as GridMirror).diff(b, full)
			if d != "":
				diffs += 1
				if first_diff == "":
					first_diff = "tick %d body %d: %s" % [tick, key, d]

	func hull_err() -> float:
		var e := 0.0
		for key: int in mirrors:
			e = maxf(e, (mirrors[key] as GridMirror).hull_err_max)
		return e


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	Fleet.warm_up()
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	# hook_inert first: the numbers recorded on main are those of the first fight in a process.
	var names: Array[String] = ["hook_inert", "mirror_beams", "mirror_torpedo", "mirror_core_small_half",
			"mirror_two_splits_3_ticks", "mirror_grow_mid_fight", "mirror_repair_build", "mirror_destroy_replace"]
	for n in names:
		if only == "" or only == n:
			await call(n)
	await _fresh()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- scene helpers ---------------------------------------------------------------------------

func _on_piece(_p: VoxelBody) -> void:
	_pieces += 1


func _fresh(seed_n := 1) -> void:
	if _holder != null:
		_holder.queue_free()
		await physics_frame
		await physics_frame
	Rand.seed_all(seed_n)
	_pieces = 0
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	VoxelBody.piece_hook = _on_piece
	_combat = Combat.new()
	_holder.add_child(_combat)
	_rig = Rig.new()


func _spawn(cls: String, team: int, at: Vector3, dmg := DMG, tough := TOUGH) -> Ship:
	var bp := Fleet.blueprint(cls, FAC, 1)
	var basis := Basis(Vector3.UP, PI) if team == 1 else Basis.IDENTITY
	var s := Fleet.spawn(_holder, bp, team, FAC, Transform3D(basis, at))
	s.mode = Ship.Mode.COMBAT
	s.freeze = true
	s.can_sleep = false
	s.dmg_scale = dmg
	if tough > 0.0:
		s.toughness = tough
	s.reset_physics_interpolation()
	return s


func _aim(a_in: Variant, b_in: Variant, fire: bool, secondary := false, sweep := true) -> void:
	if not is_instance_valid(a_in):
		return
	var a := a_in as Ship
	if not is_instance_valid(b_in) or not (b_in as Ship).alive:
		a.cmd_fire = false
		a.cmd_fire_secondary = false
		return
	var b := b_in as Ship
	# The ships are frozen and their lasers fire along the nose, so the whole ship yaws and pitches slowly: the beams
	# sweep over the target's hull instead of boring into one spot (a fixed aim shoots the core first).
	var t := float(_rig.tick)
	var base := Basis(Vector3.UP, PI) if a.team == 1 else Basis.IDENTITY
	if sweep:
		var yaw := 0.16 * sin(t * 0.021 + float(a.team) * 1.7)
		var pitch := 0.07 * sin(t * 0.034 + float(a.team))
		a.global_transform = Transform3D(base * Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, pitch), a.global_position)
	a.aim_point = b.com_world()
	a.soft_target = b
	a.cmd_fire = fire
	a.cmd_fire_secondary = secondary and a.weapons != null and a.weapons.lock_ready(b)


## Runs `ticks` physics ticks of a mutual fight with the rig attached; `extra` is called with the tick number.
func _fight(a: Ship, b: Ship, ticks: int, torpedoes := false, extra := Callable()) -> void:
	for t in ticks:
		_rig.begin()
		_aim(a, b, true, torpedoes)
		_aim(b, a, true, torpedoes)
		if extra.is_valid():
			extra.call(t)
		await physics_frame
		_rig.sync(t % FULL_EVERY == 0)
	_rig.sync(true)


func _report(name: String, _ticks: int) -> void:
	var r := _rig
	var ticks := r.tick
	var secs := float(ticks) / 60.0
	print("MIRROR %s: ticks=%d checks=%d diffs=%d bodies=%d splits=%d removed=%d band_events=%d bytes=%d (%.0f B/s) hull_err=%.3f" % [
		name, ticks, r.checks, r.diffs, r.mirrors.size(), r.splits, r.removed_cells, r.band_events, r.bytes,
		float(r.bytes) / maxf(secs, 0.001), r.hull_err()])
	_check(name + ": 0 diffs", r.diffs == 0, r.first_diff)
	_check(name + ": no bookkeeping errors", r.errors.is_empty(), "" if r.errors.is_empty() else r.errors[0])


# --- the tests -----------------------------------------------------------------------------------

func mirror_beams() -> void:
	await _fresh()
	var a := _spawn("frigate", 0, Vector3.ZERO)
	var b := _spawn("frigate", 1, Vector3(0, 0, -300))
	await physics_frame
	_rig.watch(a)
	_rig.watch(b)
	await _fight(a, b, 3600)
	_report("mirror_beams", 3600)
	_check("mirror_beams: the fight broke cells and parts off", _rig.removed_cells > 100 and _rig.splits > 0,
			"removed %d splits %d" % [_rig.removed_cells, _rig.splits])


func mirror_torpedo() -> void:
	await _fresh()
	var a := _spawn("capital", 0, Vector3.ZERO)
	var b := _spawn("capital", 1, Vector3(0, 0, -400))
	for s: Ship in [a, b]:
		if s.weapons != null:
			s.weapons.set_manual_launchers(true)
	var launched := [0]
	_combat.missile_launched.connect(func(_src: VoxelBody, _t: VoxelBody) -> void: launched[0] += 1)
	var blasts := [0, 0.0]
	_combat.exploded.connect(func(_pos: Vector3, radius: float) -> void:
		blasts[0] += 1
		blasts[1] = maxf(blasts[1] as float, radius))
	await physics_frame
	_rig.watch(a)
	_rig.watch(b)
	await _fight(a, b, 3600, true)
	_report("mirror_torpedo", 3600)
	print("MIRROR mirror_torpedo: missiles launched %d, explosions %d, largest radius %.1f m" % [launched[0] as int, blasts[0] as int, blasts[1] as float])
	_check("mirror_torpedo: launchers fired and exploded", (launched[0] as int) > 0 and (blasts[0] as int) > 0, "launched %d" % (launched[0] as int))


## A body of three blobs joined by one-cell necks: x 0..3 (the core), neck, x 5..8, neck, x 10..21.
func _chain_body(core_left := true) -> VoxelBody:
	var g := VoxelGrid.new(22, 5, 5)
	for x in 22:
		var neck := x == 4 or x == 9
		for y in 5:
			for z in 5:
				if not neck or (y == 2 and z == 2):
					g.set_at(x, y, z, Blocks.HULL, 128)
	var core_x := 1 if core_left else 15
	g.set_at(core_x, 2, 2, Blocks.CORE, 128)
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 0.5, false)
	b.anchor = g.index(core_x, 2, 2)
	b.can_sleep = false
	return b


func _cut(b: VoxelBody, x: int) -> void:
	b.damage_sphere(b.cell_center_world(Vector3i(x, 2, 2)), 0.1, 100000.0, 1.0, 1.0)


func _quiet(ticks: int) -> void:
	for t in ticks:
		_rig.begin()
		await physics_frame
		_rig.sync(true)


func mirror_core_small_half() -> void:
	await _fresh()
	var b := _chain_body(true)   # core on the 4-wide left blob, the other 18 columns hang behind two necks
	await physics_frame
	_rig.watch(b)
	await _quiet(2)
	var parts_before := _rig.splits
	# both necks in one tick: two parts, both bigger than the part that holds the core
	_rig.begin()
	_cut(b, 4)
	_cut(b, 9)
	await physics_frame
	_rig.sync(true)
	await _quiet(3)
	var kids: Array[VoxelBody] = []
	for n in _holder.get_children():
		if n is VoxelBody and n != b:
			kids.append(n as VoxelBody)
	_report("mirror_core_small_half", 6)
	_check("mirror_core_small_half: the core part stayed the parent", b.grid.count < 4 * 25 + 5 and b.anchor >= 0 and b.grid.cells[b.anchor] == Blocks.CORE,
			"count %d" % b.grid.count)
	_check("mirror_core_small_half: the bigger parts broke off", _rig.splits - parts_before == kids.size() and kids.size() >= 1,
			"mirror splits %d bodies %d" % [_rig.splits - parts_before, kids.size()])
	var sizes_host: Array[int] = []
	for k in kids:
		sizes_host.append(k.grid.count)
	var sizes_mirror: Array[int] = []
	for key: int in _rig.mirrors:
		if _rig.journal.body_of(key) != b:
			sizes_mirror.append((_rig.mirrors[key] as GridMirror).grid.count)
	print("MIRROR mirror_core_small_half: part cells host %s, mirror %s" % [str(sizes_host), str(sizes_mirror)])
	_check("mirror_core_small_half: part order and sizes identical", sizes_host == sizes_mirror, "%s vs %s" % [str(sizes_host), str(sizes_mirror)])


func mirror_two_splits_3_ticks() -> void:
	await _fresh()
	var b := _chain_body(true)
	await physics_frame
	_rig.watch(b)
	await _quiet(2)
	_rig.begin()
	_cut(b, 4)          # tick 3: the two right blobs leave as one piece
	await physics_frame
	_rig.sync(true)
	await _quiet(1)
	_rig.begin()        # tick 5, three ticks after the first cut: the piece itself splits at its neck
	var piece: VoxelBody = null
	for key: int in _rig.mirrors:
		var pb := _rig.journal.body_of(key)
		if pb != null and pb != b:
			piece = pb
	_check("mirror_two_splits_3_ticks: the first cut made a piece", piece != null)
	if piece != null:
		piece.damage_sphere(piece.cell_center_world(Vector3i(4, 2, 2)), 0.1, 100000.0, 1.0, 1.0)
	await physics_frame
	_rig.sync(true)
	await _quiet(4)
	_report("mirror_two_splits_3_ticks", 9)
	_check("mirror_two_splits_3_ticks: two pieces in the mirror, as on the host", _rig.splits == 2, "splits %d" % _rig.splits)


func mirror_grow_mid_fight() -> void:
	await _fresh()
	var a := _spawn("frigate", 0, Vector3.ZERO)
	var b := _spawn("frigate", 1, Vector3(0, 0, -300))
	await physics_frame
	_rig.watch(a)
	_rig.watch(b)
	var grew := [0]
	var grow := func(t: int) -> void:
		if t == 120 or t == 400 or t == 700:
			# outside the grid on the low side, then on the high side, while the beams keep hitting
			var s := b if t != 400 else a
			var c := Vector3i(-3, 4, 4) if t != 700 else Vector3i(s.grid.sx + 2, 3, s.grid.sz + 1)
			var cells: Array[Vector3i] = [c, c + Vector3i(0, 1, 0), c + Vector3i(0, 1, 1)]
			var size0 := s.grid.sx * 1000000 + s.grid.sy * 1000 + s.grid.sz
			var n := s.place_cells(cells, PackedByteArray([Blocks.HULL, Blocks.HULL, Blocks.HULL]), PackedByteArray(), PackedByteArray())
			if n > 0 and s.grid.sx * 1000000 + s.grid.sy * 1000 + s.grid.sz != size0:
				grew[0] += 1
	await _fight(a, b, 900, false, grow)
	_report("mirror_grow_mid_fight", 900)
	_check("mirror_grow_mid_fight: the grid grew three times under fire", (grew[0] as int) == 3, "grew %d" % (grew[0] as int))


func mirror_repair_build() -> void:
	await _fresh()
	var a := _spawn("frigate", 0, Vector3.ZERO, 1.0, 1.0)
	var b := _spawn("frigate", 1, Vector3(0, 0, -300), 1.0, 1.0)
	await physics_frame
	_rig.watch(a)
	_rig.watch(b)
	# Hits on the target (the damage entry point, away from the core, so it stands): strong ones that destroy cells and
	# part the hull, weak ones that only move bands.
	var core_c := b.grid.coords(b.anchor)
	var hits := 0
	var k := 0
	for t in 120:
		_rig.begin()
		if t % 6 == 0 and hits < 16:
			while hits < 16:
				k += 131
				var i := (k * 7919) % b.grid.cells.size()
				if b.grid.cells[i] == 0 or b.grid.cells[i] == Blocks.CORE:
					continue
				var c := b.grid.coords(i)
				if Vector2(c.x - core_c.x, c.z - core_c.z).length() < 12.0:
					continue
				b.damage_sphere(b.cell_center_world(c), 2.0, 900.0 if hits % 3 != 2 else 80.0, 1.0, 1.0)
				hits += 1
				break
		await physics_frame
		_rig.sync(t % FULL_EVERY == 0)
	_check("mirror_repair_build: the target is damaged and alive", b.alive and b.grid.count < b.initial_count, "alive %s cells %d/%d" % [b.alive, b.grid.count, b.initial_count])
	await _quiet(3)
	# a build edit on the damaged ship: the host's hull fraction keeps the damage, the mirror's estimate must too
	var spot := Vector3i(-1, -1, -1)
	for i in b.grid.cells.size():
		if spot.x < 0 and b.grid.cells[i] == 0 and b.design.cells[i] == 0 and b.can_place(b.grid.coords(i)):
			spot = b.grid.coords(i)
	var damaged := b.hull_fraction()
	_rig.begin()
	b.place_cell(spot, Blocks.HULL)
	await physics_frame
	_rig.sync(true)
	_check("mirror_repair_build: an edit does not heal the damaged ship", damaged < 0.95 and absf(b.hull_fraction() - damaged) < 0.02,
			"%f then %f" % [damaged, b.hull_fraction()])
	await _quiet(3)
	var state := GameState.new_game(1234)
	state.credits = 10000000
	var lost := b.design.count - b.grid.count
	_rig.begin()
	var ok := ShipRepair.apply(state, b)
	await physics_frame
	_rig.sync(true)
	_check("mirror_repair_build: repair paid and placed the cells back", ok and b.grid.count == b.initial_count, "ok %s cells %d (lost %d)" % [ok, b.grid.count, lost])
	await _quiet(3)
	# builder-style edits: place, remove, paint, one after the other, each in its own tick
	var c := Vector3i(2, 2, 2)
	_rig.begin()
	var edge := b.grid.first_of(Blocks.HULL)
	var ec := b.grid.coords(edge)
	b.remove_cell(ec)
	await physics_frame
	_rig.sync(true)
	_rig.begin()
	b.place_cell(ec, Blocks.ARMOR)
	await physics_frame
	_rig.sync(true)
	_rig.begin()
	var painted: Array[Vector3i] = [ec, c]
	b.set_paint(painted, 3)
	await physics_frame
	_rig.sync(true)
	var many: Array[Vector3i] = [ec, ec + Vector3i(1, 0, 0), ec + Vector3i(0, 1, 0)]
	_rig.begin()
	b.remove_cells(many)
	await physics_frame
	_rig.sync(true)
	await _quiet(3)
	_report("mirror_repair_build", 1800)


func mirror_destroy_replace() -> void:
	await _fresh()
	var b := _chain_body(true)
	await physics_frame
	_rig.watch(b)
	await _quiet(2)
	# A cell destroyed and set again in the same tick, before the flush: the mirror must keep it (EditJournal `kept`).
	var c := Vector3i(12, 1, 1)
	var idx := b.grid.index(c.x, c.y, c.z)
	_rig.begin()
	b.damage_sphere(b.cell_center_world(c), 0.1, 100000.0, 1.0, 1.0)
	var gone := b.grid.cells[idx] == 0
	b.place_cell(c, Blocks.ARMOR)
	await physics_frame
	_rig.sync(true)
	_check("mirror_destroy_replace: the cell was destroyed, then placed again", gone and b.grid.cells[idx] == Blocks.ARMOR, "gone %s now %d" % [gone, b.grid.cells[idx]])
	await _quiet(3)
	_report("mirror_destroy_replace", 1)


func _inert_fight(with_journal: bool) -> Dictionary:
	await _fresh()
	var a := _spawn("frigate", 0, Vector3.ZERO, 4.0, -1.0)   # -1: the toughness Fleet.spawn set, as on main
	var b := _spawn("frigate", 1, Vector3(0, 0, -300), 4.0, -1.0)
	await physics_frame
	if with_journal:
		_rig.watch(a)
		_rig.watch(b)
	var ca := 0
	var cb := 0
	for i in 600:
		_rig.begin()
		if is_instance_valid(a) and is_instance_valid(b):
			a.aim_point = b.com_world()
			a.soft_target = b
			a.cmd_fire = true
			b.aim_point = a.com_world()
			b.soft_target = a
			b.cmd_fire = true
		if is_instance_valid(a):
			ca = a.grid.count
		if is_instance_valid(b):
			cb = b.grid.count
		await physics_frame
		if with_journal:
			_rig.sync(i % FULL_EVERY == 0)
	if with_journal:
		_rig.sync(true)
	var total := 0
	var nb := 0
	for n in _holder.get_children():
		if n is VoxelBody:
			nb += 1
			total += (n as VoxelBody).grid.count
	return {"cells_a": ca, "cells_b": cb, "pieces": _pieces, "bodies": nb, "total": total}


## With `journal == null` the fight is what main produced before the hook existed (recorded on main: cells_a 7,
## cells_b 2932, pieces 2, bodies 3, total 5781, seed 1, 600 ticks, DMG 4); and a recorded run gives the same numbers.
## Re-pinned in 1.4 (cells_b 2937, total 5785): a shooter's spread now comes from `shot_seed(NetId, counter)` instead of the pool's dice.
## Re-pinned 2026-12-23 (cells_a 2929, cells_b 2, pieces 1, total 5776): point defence looks for missiles at 15 Hz, so its
## shots fall in other ticks, and every shot of a ship moves that counter on: the later spreads of its cannons differ.
func hook_inert() -> void:
	var plain := await _inert_fight(false)
	print("MIRROR hook_inert: journal null ", plain)
	_check("hook_inert: journal == null reproduces the numbers recorded on main",
			plain == {"cells_a": 2929, "cells_b": 2, "pieces": 1, "bodies": 3, "total": 5776}, str(plain))
	var again := await _inert_fight(false)
	print("MIRROR hook_inert: null again   ", again)
	var rec := await _inert_fight(true)
	print("MIRROR hook_inert: journal on   ", rec, " diffs ", _rig.diffs, " bytes ", _rig.bytes)
	# A second fight in one process is not the first (the same seeds give another outcome, measured on main as well:
	# process state such as shape caches and the physics frame counter), so the journal run is compared with the
	# plain run in the same position.
	_check("hook_inert: recording changes nothing on the host (same position)", rec == again, "%s vs %s" % [str(rec), str(again)])
	_check("hook_inert: the recorded run mirrors with 0 diffs", _rig.diffs == 0 and _rig.errors.is_empty(), _rig.first_diff)
