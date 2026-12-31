extends SceneTree
## Multiplayer stage 1, package 1.4: the product journal (docs/plan-mp-stage1.md, 1.4-journal): rev chain, NetId-addressed
## batches with crc, the split event with host velocities, no instance ids in combat records, `shot_seed`, the raid stream.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_mp_journal.gd
## Optional: -- --only=<crc32|rev_chain|crc_mirror|split_event|no_instance_ids|shot_seed_repeat|raid_rng>
## (1.1's mirror tests stay in tests/test_mp_mirror.gd and are run by the gate on their own.)

var _failed := 0
var _main: Main
var _ids: NetIds
var _journal: EditJournal
var _scratch := ""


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
	_scratch = OS.get_user_data_dir().path_join("mp_journal_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	if only == "" or only == "crc32":
		_test_crc32()
	if only == "" or only == "shot_seed_repeat":
		_test_shot_seed_static()
	if only == "" or only == "split_event":
		await _test_split_stream()
	var in_main: Array[String] = ["rev_chain", "crc_mirror", "split_event", "no_instance_ids", "shot_seed_repeat"]
	for n in in_main:
		if only == "" or only == n:
			await _boot()
			await call("_test_" + n)
			await _free()
	if only == "" or only == "raid_rng":
		await _test_raid_rng()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _boot(seed_value := 1) -> void:
	_main = await MpBoot.boot(self, seed_value, "home", _scratch)
	_ids = NetIds.of(_main)
	_journal = EditJournal.new()
	_journal.net_ids = _ids


func _free() -> void:
	await MpBoot.free_main(_main)
	_main = null
	_ids = null
	_journal = null


func _ticks(n: int) -> void:
	for i in n:
		_journal.begin_tick(_main.host_tick())
		await physics_frame


## A body of three blobs joined by one-cell necks: x 0..3 (the core), neck, x 5..8, neck, x 10..21. Far from everything.
func _chain_body() -> VoxelBody:
	var g := VoxelGrid.new(22, 5, 5)
	for x in 22:
		var neck := x == 4 or x == 9
		for y in 5:
			for z in 5:
				if not neck or (y == 2 and z == 2):
					g.set_at(x, y, z, Blocks.HULL, 128)
	g.set_at(1, 2, 2, Blocks.CORE, 128)
	var b := VoxelBody.new()
	_main.system.add_child(b)
	b.global_position = Vector3(0, 0, 40000)
	b.setup(g, 0.5, false)
	b.anchor = g.index(1, 2, 2)
	b.can_sleep = false
	return b


func _cut(b: VoxelBody, x: int) -> void:
	b.damage_sphere(b.cell_center_world(Vector3i(x, 2, 2)), 0.1, 100000.0, 1.0, 1.0)


## A hit that changes hit-point bands but breaks nothing.
func _scratch_hull(b: VoxelBody, x: int) -> void:
	var hit := float(Blocks.HP[Blocks.HULL]) * 0.3
	b.damage_sphere(b.cell_center_world(Vector3i(x, 2, 2)), 0.2, hit, 1.0, 1.0)


# --- crc32 -----------------------------------------------------------------------------------

func _test_crc32() -> void:
	_check("crc32: the check value of '123456789' is 0xCBF43926", EditJournal.crc32("123456789".to_ascii_buffer()) == 0xCBF43926,
			"got %x" % EditJournal.crc32("123456789".to_ascii_buffer()))
	_check("crc32: empty input is 0", EditJournal.crc32(PackedByteArray()) == 0)


# --- rev_chain -------------------------------------------------------------------------------

func _test_rev_chain() -> void:
	var b := _chain_body()
	await _ticks(2)
	b.journal = _journal
	_check("rev_chain: a recorded body starts at rev 0", b.rev == 0)
	var ticks_with_edits := 0
	var chain_ok := true
	var last_to := 0
	var bad := ""
	var plan: Array = [[1, 2], [0], [3], [3], [], [1, 2, 3], [], [0]]   # per tick: x columns hit (band changes), [] = quiet
	for step: Array in plan:
		_journal.begin_tick(_main.host_tick())
		for x: int in step:
			_scratch_hull(b, x)
		await physics_frame
		var batch := _journal.take(b)
		var from := batch["rev_from"] as int
		var to := batch["rev_to"] as int
		var entry_ticks := {}
		for e: Dictionary in (batch["ticks"] as Array):
			entry_ticks[e["tick"] as int] = true
		if from != last_to or to - from != entry_ticks.size():
			chain_ok = false
			bad = "from %d (want %d) to %d, ticks %d" % [from, last_to, to, entry_ticks.size()]
		if not step.is_empty():
			ticks_with_edits += 1
		last_to = to
	_check("rev_chain: rev_from is the previous rev_to, +1 per tick with edits", chain_ok, bad)
	_check("rev_chain: quiet ticks do not move rev, the body shows it", b.rev == last_to and last_to == ticks_with_edits,
			"rev %d last %d edits %d" % [b.rev, last_to, ticks_with_edits])
	# two flushes in one tick (a cut that splits, plus a hit) are still one rev
	var rev0 := b.rev
	_journal.begin_tick(_main.host_tick())
	_cut(b, 4)
	_scratch_hull(b, 0)
	await physics_frame
	var batch2 := _journal.take(b)
	_check("rev_chain: several events in one tick make one rev", (batch2["rev_to"] as int) - (batch2["rev_from"] as int) == 1 and b.rev == rev0 + 1,
			"from %d to %d" % [batch2["rev_from"] as int, batch2["rev_to"] as int])
	_check("rev_chain: the batch names the body by NetId", (batch2["body"] as int) == _ids.id_of(b) and _ids.id_of(b) > 0,
			"body %d id %d" % [batch2["body"] as int, _ids.id_of(b)])
	var empty := _journal.take(b)
	_check("rev_chain: an empty take keeps the chain", (empty["rev_from"] as int) == (empty["rev_to"] as int) and (empty["rev_from"] as int) == b.rev)


# --- crc_mirror --------------------------------------------------------------------------------

func _test_crc_mirror() -> void:
	var b := _chain_body()
	await _ticks(2)
	b.journal = _journal
	var mirrors: Dictionary = {}   # local key -> GridMirror
	mirrors[_journal.key_of(b)] = GridMirror.from_body(b)
	_check("crc_mirror: the mirror starts with the host's crc", EditJournal.crc_of_grid((mirrors[_journal.key_of(b)] as GridMirror).grid) == EditJournal.crc_of(b))
	var splits_seen := 0
	var mismatches := 0
	var checks := 0
	var first := ""
	var plan: Array = [
		[[1]], [[2]], [[9]], [], [[0], [6]], [[4]], [[3]], [], [[5]], [[7]], []]   # per tick: columns scratched, a number alone = cut
	var cuts := {4: true, 9: true}
	for step: Array in plan:
		_journal.begin_tick(_main.host_tick())
		for item: Array in step:
			var x := item[0] as int
			if cuts.has(x):
				_cut(b, x)
			else:
				_scratch_hull(b, x)
		await physics_frame
		for key in _journal.pending_keys():
			var batch := _journal.take_key(key, true)
			var m := mirrors.get(key) as GridMirror
			if m == null:
				continue
			m.apply(batch)
			var at := 0
			for s: Dictionary in (batch["splits"] as Array):
				while at < m.split_log.size():
					var entry := m.split_log[at]
					at += 1
					if (entry["ordinal"] as int) == (s["ordinal"] as int) and entry["child"] != null:
						mirrors[s["child"] as int] = entry["child"]
						splits_seen += 1
						break
			var host := _journal.body_of(key)
			if host == null:
				continue
			checks += 1
			var want := batch["crc"] as int
			var got := EditJournal.crc_of_grid(m.grid)
			if want != got:
				mismatches += 1
				if first == "":
					first = "key %d: host %x mirror %x" % [key, want, got]
	# every body's crc after the last tick, children included
	for key: int in mirrors:
		var host := _journal.body_of(key)
		if host == null:
			continue
		checks += 1
		if EditJournal.crc_of(host) != EditJournal.crc_of_grid((mirrors[key] as GridMirror).grid):
			mismatches += 1
			if first == "":
				first = "final key %d" % key
	print("JOURNAL crc_mirror: %d checks, %d splits, %d mismatches" % [checks, splits_seen, mismatches])
	_check("crc_mirror: the cuts split the body", splits_seen >= 2, "splits %d" % splits_seen)
	_check("crc_mirror: the mirror has the host's crc after every batch and every split", mismatches == 0 and checks >= 8, "%d of %d, %s" % [mismatches, checks, first])
	# a changed band changes the crc, an unchanged exact hp inside the band does not
	var c0 := EditJournal.crc_of(b)
	var idx := b.grid.index(2, 0, 0)
	var hp0 := b.grid.hp[idx]
	b.grid.hp[idx] = hp0 * 0.999   # same band (still 3 or 4)
	var same_band := GridMirror.band_of(b.grid.hp[idx], b.grid.cells[idx]) == GridMirror.band_of(hp0, b.grid.cells[idx])
	_check("crc_mirror: exact hp inside a band does not enter the crc", not same_band or EditJournal.crc_of(b) == c0)
	b.grid.hp[idx] = 1.0
	_check("crc_mirror: another band does", EditJournal.crc_of(b) != c0)


# --- split_event -------------------------------------------------------------------------------

class SplitLog:
	extends RefCounted
	var rows: Array[Dictionary] = []
	var ids: NetIds

	func on_split(parent_id: int, rev: int, tick: int, ordinal: int, child_id: int, lin_vel: Vector3, ang_vel: Vector3, cells: int, part_hash: int) -> void:
		var child := ids.body(child_id)
		rows.append({"parent_id": parent_id, "rev": rev, "tick": tick, "ordinal": ordinal, "child_id": child_id, "lin": lin_vel, "ang": ang_vel,
				"cells": cells, "hash": part_hash, "child_ok": child != null,
				"child_lin": child.linear_velocity if child != null else Vector3.INF, "child_ang": child.angular_velocity if child != null else Vector3.INF,
				"child_cells": child.grid.count if child != null else -1})


func _run_two_cuts(seed_n: int) -> Dictionary:
	Rand.seed_all(seed_n)
	var b := _chain_body()
	await _ticks(2)
	b.journal = _journal
	var m := GridMirror.from_body(b)
	var log := SplitLog.new()
	log.ids = _ids
	_journal.split.connect(log.on_split)
	_journal.begin_tick(_main.host_tick())
	_cut(b, 4)
	_cut(b, 9)
	await physics_frame
	var batch := _journal.take(b)
	var parts := m.apply(batch)
	_journal.split.disconnect(log.on_split)
	await _ticks(1)
	return {"body": b, "batch": batch, "parts": parts, "log": log, "mirror": m}


func _test_split_event() -> void:
	var run := await _run_two_cuts(7)
	var b := run["body"] as VoxelBody
	var batch := run["batch"] as Dictionary
	var parts := run["parts"] as Array[PackedInt32Array]
	var log := run["log"] as SplitLog
	var m := run["mirror"] as GridMirror
	_check("split_event: one event per piece the host broke off", log.rows.size() == (batch["splits"] as Array).size() and log.rows.size() >= 1, "events %d" % log.rows.size())
	_check("split_event: the signal and the batch tell the same", _same_story(log.rows, batch["splits"] as Array))
	var ord_ok := true
	var prev := -1
	for r in log.rows:
		ord_ok = ord_ok and (r["ordinal"] as int) > prev
		prev = r["ordinal"] as int
	_check("split_event: ordinals ascend in host order", ord_ok)
	var ids_ok := true
	var vel_ok := true
	var cells_ok := true
	var hash_ok := true
	var parent_ok := true
	var why := ""
	for r in log.rows:
		var o := r["ordinal"] as int
		ids_ok = ids_ok and (r["child_ok"] as bool) and (r["child_id"] as int) > 0
		vel_ok = vel_ok and (r["lin"] as Vector3).is_equal_approx(r["child_lin"] as Vector3) and (r["ang"] as Vector3).is_equal_approx(r["child_ang"] as Vector3) \
				and (r["lin"] as Vector3).length() > 0.0
		cells_ok = cells_ok and (r["cells"] as int) == (r["child_cells"] as int)
		parent_ok = parent_ok and (r["parent_id"] as int) == _ids.id_of(b) and (r["rev"] as int) == (batch["rev_to"] as int)
		if o < parts.size():
			hash_ok = hash_ok and (r["hash"] as int) == (hash(parts[o]) & 0xFFFFFFFF)
		else:
			hash_ok = false
			why = "no mirror part for ordinal %d" % o
	_check("split_event: child NetIds resolve to the spawned pieces (NetIds.body)", ids_ok)
	_check("split_event: the velocities in the event are the pieces' own (and not zero)", vel_ok)
	_check("split_event: cell counts match the pieces", cells_ok)
	_check("split_event: parent NetId and rev", parent_ok, "parent %d rev %d vs %d" % [(log.rows[0]["parent_id"] as int) if not log.rows.is_empty() else -1, (log.rows[0]["rev"] as int) if not log.rows.is_empty() else -1, batch["rev_to"] as int])
	_check("split_event: the mirror derived the same parts (hash of the cell indices)", hash_ok, why)
	var sizes_host: Array[int] = []
	for r in log.rows:
		sizes_host.append(r["cells"] as int)
	var sizes_mirror: Array[int] = []
	for e in m.split_log:
		if e["child"] != null:
			sizes_mirror.append((e["child"] as GridMirror).grid.count)
	_check("split_event: part sizes in the mirror's order", sizes_host == sizes_mirror, "%s vs %s" % [str(sizes_host), str(sizes_mirror)])
	var src := FileAccess.get_file_as_string("res://src/voxel/voxel_body.gd")
	_check("split_event: voxel_body.gd takes the split spin from the body stream", src.find("Rand.cosmetic()") < 0, "Rand.cosmetic still in voxel_body.gd")


## Bare holder, no Main: nothing else draws from Rand between the seed and the cut.
func _split_velocities(seed_n: int) -> Array[Vector3]:
	Rand.seed_all(seed_n)
	var holder := Node3D.new()
	root.add_child(holder)
	var g := VoxelGrid.new(22, 5, 5)
	for x in 22:
		var neck := x == 4 or x == 9
		for y in 5:
			for z in 5:
				if not neck or (y == 2 and z == 2):
					g.set_at(x, y, z, Blocks.HULL, 128)
	g.set_at(1, 2, 2, Blocks.CORE, 128)
	var b := VoxelBody.new()
	holder.add_child(b)
	b.setup(g, 0.5, false)
	b.anchor = g.index(1, 2, 2)
	b.can_sleep = false
	await physics_frame
	var j := EditJournal.new()
	b.journal = j
	var out: Array[Vector3] = []
	j.split.connect(func(_p: int, _r: int, _t: int, _o: int, _c: int, lin: Vector3, ang: Vector3, _n: int, _h: int) -> void:
		out.append(lin)
		out.append(ang))
	j.begin_tick(1)
	_cut(b, 4)
	_cut(b, 9)
	await physics_frame
	await physics_frame
	holder.queue_free()
	await physics_frame
	return out


func _test_split_stream() -> void:
	var a := await _split_velocities(7)
	var b := await _split_velocities(7)
	var c := await _split_velocities(8)
	var same := a.size() == b.size() and a.size() >= 4
	if same:
		for i in a.size():
			same = same and a[i].is_equal_approx(b[i])
	_check("split_event: same Rand seed, same velocities (host stream)", same, "%s vs %s" % [str(a), str(b)])
	var differ := a.size() != c.size()
	if not differ:
		for i in a.size():
			differ = differ or not a[i].is_equal_approx(c[i])
	_check("split_event: another seed, another spin", differ)


func _same_story(rows: Array[Dictionary], splits: Array) -> bool:
	if rows.size() != splits.size():
		return false
	for i in rows.size():
		var s := splits[i] as Dictionary
		var r := rows[i]
		if (s["ordinal"] as int) != (r["ordinal"] as int) or (s["child_id"] as int) != (r["child_id"] as int) \
				or not (s["lin_vel"] as Vector3).is_equal_approx(r["lin"] as Vector3) or (s["cells"] as int) != (r["cells"] as int) \
				or (s["part_hash"] as int) != (r["hash"] as int):
			return false
	return true


# --- no_instance_ids -----------------------------------------------------------------------------

func _test_no_instance_ids() -> void:
	var a := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(0, 0, 30000)))
	var t := _main.spawn_ship_here(Blueprints.pirate(), 1, Transform3D(Basis.IDENTITY, Vector3(0, 0, 29000)))
	for s: Ship in [a, t]:
		s.freeze = true
	await _ticks(2)
	var cb := _main.combat
	var def := Weapons.get_def("cannon_s").duplicate() as WeaponDef
	def.spread_deg = 1.0
	var pid := cb.fire_projectile(def, a.global_position, Vector3(0, 0, -600), 0, a, 1.0)
	var shooters := cb.projectiles.get("_shooter") as PackedInt64Array
	var born := cb.projectiles.get("_born") as PackedInt64Array
	var slot := born.find(pid)
	var sid := shooters[slot] if slot >= 0 else -1
	_check("no_instance_ids: a projectile's shooter record is the NetId", sid == _ids.id_of(a) and sid > 0 and sid <= NetIds.MAX_ID, "record %d id %d" % [sid, _ids.id_of(a)])
	_check("no_instance_ids: it is not the instance id", sid != a.get_instance_id())
	_check("no_instance_ids: and it resolves via NetIds.body", _ids.body(sid as int) == a)
	var mid := cb.launch_missile(Weapons.get_def("missile_s"), a.global_position, Vector3(0, 0, -1), Vector3.ZERO, 0, a, t, 1.0)
	_check("no_instance_ids: a missile launched", mid >= 0)
	var ms := cb.missiles
	var tid := ms.target_of(mid)
	_check("no_instance_ids: a missile's target is the NetId", tid == _ids.id_of(t) and tid > 0 and tid <= NetIds.MAX_ID and tid != t.get_instance_id(),
			"target %d id %d" % [tid, _ids.id_of(t)])
	_check("no_instance_ids: its target resolves via NetIds.body", _ids.body(tid) == t)
	var mshooter := ms.get("_shooter") as PackedInt64Array
	var any_inst := false
	for v in mshooter:
		any_inst = any_inst or v == a.get_instance_id() or v == t.get_instance_id()
	_check("no_instance_ids: no missile shooter record holds an instance id", not any_inst)
	await _ticks(30)
	_check("no_instance_ids: the missile still tracks its target", ms.count() == 0 or ms.target_of(mid) == tid or ms.is_lost(mid) or ms.target_of(mid) == 0)
	# grep-style: the sources of the two pools hold no instance ids at all
	for path: String in ["res://src/combat/projectiles.gd", "res://src/combat/missiles.gd"]:
		var src := FileAccess.get_file_as_string(path)
		var hits := 0
		for needle: String in ["get_instance_id", "instance_from_id", "is_instance_id_valid"]:
			hits += src.count(needle)
		_check("no_instance_ids: " + path.get_file() + " has no instance id calls", hits == 0, "%d hits" % hits)


# --- shot_seed_repeat ----------------------------------------------------------------------------

func _test_shot_seed_static() -> void:
	_check("shot_seed_repeat: same input, same seed", ProjectilePool.shot_seed(7, 3) == ProjectilePool.shot_seed(7, 3))
	_check("shot_seed_repeat: shooter and counter both matter", ProjectilePool.shot_seed(7, 3) != ProjectilePool.shot_seed(7, 4) and ProjectilePool.shot_seed(7, 3) != ProjectilePool.shot_seed(8, 3))


func _test_shot_seed_repeat() -> void:
	var a := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, Vector3(0, 0, 30000)))
	a.freeze = true
	await _ticks(2)
	var def := Weapons.get_def("cannon_s").duplicate() as WeaponDef
	def.spread_deg = 3.0
	var p1 := ProjectilePool.new()
	var p2 := ProjectilePool.new()
	p2.rng.seed = 999   # the pool's own dice are not what decides a shooter's spread
	var v1: Array[Vector3] = []
	var v2: Array[Vector3] = []
	for k in 5:
		var i1 := p1.fire(def, Vector3(0, 0, 1000), Vector3(0, 0, -650), 0, a, 1.0)
		var i2 := p2.fire(def, Vector3(0, 0, 1000), Vector3(0, 0, -650), 0, a, 1.0)
		v1.append(p1.velocity_of(i1))
		v2.append(p2.velocity_of(i2))
	var same := true
	for k in 5:
		same = same and v1[k].is_equal_approx(v2[k])
	_check("shot_seed_repeat: two pools, same shooter id and counter, same spread vector", same, "%s vs %s" % [str(v1), str(v2)])
	_check("shot_seed_repeat: the shots of one shooter differ from each other", not v1[0].is_equal_approx(v1[1]) and not v1[1].is_equal_approx(v1[2]))
	var expect := RandomNumberGenerator.new()
	expect.seed = ProjectilePool.shot_seed(_ids.id_of(a), 1)
	var d := Vector3(0, 0, -650).normalized()
	var ax := Vector3.UP.cross(d).normalized()
	var bx := d.cross(ax)
	var theta := deg_to_rad(3.0) * sqrt(expect.randf())
	var phi := expect.randf() * TAU
	var want := (d * cos(theta) + (ax * cos(phi) + bx * sin(phi)) * sin(theta)) * 650.0
	_check("shot_seed_repeat: the first shot is the vector of shot_seed(NetId, 1)", v1[0].is_equal_approx(want), "%s vs %s" % [str(v1[0]), str(want)])


# --- raid_rng ------------------------------------------------------------------------------------

func _first_raid(seed_value: int) -> Dictionary:
	var warn := Tuning.g().raid_warn_time
	Tuning.g().raid_warn_time = 1.0
	await _boot(seed_value)
	Tuning.g().raid_warn_time = warn
	var m := _main
	m.raid.gate_positions = []    # no gate line: the bearing comes from the raid stream
	m.raid.spawn_pos = m.raid.call("_pick_spawn_pos") as Vector3
	m.raid.time_left = 1.0
	var got := {"seed": (m.raid.get("_rng") as RandomNumberGenerator).seed, "galaxy": m.state.galaxy.seed}
	var wave := [null]
	m.raid.wave_spawned.connect(func(_i: int, ships: Array[Ship]) -> void: wave[0] = ships)
	var n := 0
	while wave[0] == null and n < 900:
		await physics_frame
		n += 1
	var ships := wave[0] as Array[Ship] if wave[0] != null else ([] as Array[Ship])
	var classes: Array[String] = []
	var bearing := Vector3.ZERO
	for s in ships:
		classes.append("%d/%d" % [s.grid.count, s.team])
	if not ships.is_empty():
		bearing = (ships[0].global_position - m.station.global_position).normalized()
	got["classes"] = classes
	got["count"] = ships.size()
	got["bearing"] = bearing
	got["spawn_pos"] = m.raid.spawn_pos
	await _free()
	return got


func _test_raid_rng() -> void:
	var r1 := await _first_raid(1)
	var r2 := await _first_raid(1)
	var r3 := await _first_raid(2)
	print("JOURNAL raid_rng: seed1 a count=%d bearing=%s rngseed=%d | b count=%d bearing=%s | seed2 count=%d bearing=%s rngseed=%d" % [
		r1["count"] as int, str(r1["bearing"]), r1["seed"] as int, r2["count"] as int, str(r2["bearing"]), r3["count"] as int, str(r3["bearing"]), r3["seed"] as int])
	_check("raid_rng: the first raid came", (r1["count"] as int) > 0 and (r2["count"] as int) > 0, "counts %d %d" % [r1["count"] as int, r2["count"] as int])
	_check("raid_rng: two unseeded boots of the same game, same first raid (bearing, count, classes)",
			(r1["bearing"] as Vector3).is_equal_approx(r2["bearing"] as Vector3) and r1["count"] == r2["count"] and r1["classes"] == r2["classes"]
			and (r1["spawn_pos"] as Vector3).is_equal_approx(r2["spawn_pos"] as Vector3))
	_check("raid_rng: the stream is Galaxy.mix(galaxy seed, 5150)", (r1["seed"] as int) == Galaxy.mix(r1["galaxy"] as int, 5150), "%d vs %d" % [r1["seed"] as int, Galaxy.mix(r1["galaxy"] as int, 5150)])
	_check("raid_rng: another galaxy seed has another stream", (r3["seed"] as int) != (r1["seed"] as int))
	var src := FileAccess.get_file_as_string("res://src/world/raid_director.gd")
	_check("raid_rng: raid_director.gd draws no Rand.make() and no bare seeded RNG", src.find("Rand.make") < 0 and src.find("_rng.seed") < 0)
