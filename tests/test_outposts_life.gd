extends "res://tests/test_outposts.gd"
## Outposts over time: a long gap equals many short ones, ten of them away cost next to nothing, the factions and the
## markets never notice them, and a damaged one keeps its damage.


func _run() -> void:
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("outposts_life_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	await _gap()
	await _cost()
	await _factions()
	await _damage()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _stock(st: Station) -> void:
	for item: String in [Economy.IRON_ORE, Economy.CRYSTAL_ORE, Economy.STEEL]:
		st.storage[item] = 300.0


## Ten minutes of work of one outpost, the clock moved in steps of `step` seconds: its print at the end.
func _worked(step: float) -> String:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	m.state.world_time = 1000.0
	var id := _found(m, _foreign(m.state), "Gap")["id"] as String
	var st := m.outposts.body(id)
	_stock(st)
	var before := _print_of(st)
	for i in roundi(600.0 / step):
		m.state.world_time += step
		m.outposts.tick()
	var after := _print_of(st)
	_check("it worked (step %s)" % str(step), after != before)
	await MpBoot.free_main(m)
	return after


func _gap() -> void:
	var one := await _worked(600.0)
	var many := await _worked(0.25)
	_check("a long gap equals many short ones", one == many, "%s / %s" % [one, many])


## The station design filled up with hull to `blocks` blocks.
func _big(blocks: int) -> Dictionary:
	var bp := Blueprints.station()
	var g := (bp["grid"] as VoxelGrid).copy()
	for y in g.sy:
		for z in g.sz:
			for x in g.sx:
				if g.count < blocks and g.get_at(x, y, z) == 0 and (g.get_at(x - 1, y, z) != 0 or g.get_at(x, y - 1, z) != 0 or g.get_at(x, y, z - 1) != 0):
					g.set_at(x, y, z, Blocks.HULL)
	bp["grid"] = g
	return bp


func _cost() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	var bp := _big(3000)
	var mem := OS.get_static_memory_usage()
	var made: Array[Station] = []
	for sys in m.state.galaxy.systems.size():
		if made.size() == 10 or sys == m.state.galaxy.home_id:
			continue
		for k in 40:
			var pos := Vector3(0.0, 900.0 + 60.0 * k, 0.0).rotated(Vector3.FORWARD, 0.4 * k)
			var res := m.outposts.found(sys, pos, Basis.IDENTITY, bp, "Cost")
			if res[0] != "":
				made.append(m.outposts.body(res[0] as String))
				break
	_check("ten outposts", made.size() == 10, str(made.size()))
	print("blocks each: ", made[0].grid.count, ", static memory each MB: %.2f" % ((OS.get_static_memory_usage() - mem) / 10.0 / 1048576.0))
	for st in made:
		_stock(st)
	var spent := 0
	var worst := 0
	var ticks := 3600
	for i in ticks:
		m.state.world_time += 1.0 / 60.0
		var t0 := Time.get_ticks_usec()
		m.outposts.tick()
		var us := Time.get_ticks_usec() - t0
		spent += us
		worst = maxi(worst, us)
	var avg := spent / 1000.0 / ticks
	print("ten away, per physics tick: average %.4f ms, worst %.3f ms over %d ticks" % [avg, worst / 1000.0, ticks])
	_check("under 0.5 ms per tick on average", avg < 0.5, str(avg))
	await MpBoot.free_main(m)


## Twelve hours of the factions and the economy, with or without three outposts.
func _twelve_hours(with: bool) -> Dictionary:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	m.state.world_time = 1000.0
	if with:
		var made := 0
		for sys in m.state.galaxy.systems.size():
			if made == 3 or sys == m.state.galaxy.home_id:
				continue
			var pos := Vector3(0.0, 900.0, 0.0)
			var res := m.outposts.found(sys, pos, Basis.IDENTITY, Blueprints.station(), "Unseen")
			if res[0] != "":
				_stock(m.outposts.body(res[0] as String))
				made += 1
		_check("three outposts", made == 3, str(made))
	m.director.debug_advance(12.0 * 3600.0)
	await _frames(3)
	var world := m.save.capture().to_dict()
	world.erase("outposts")
	world.erase("outpost_seq")
	var out := {"faction": m.state.sim.fingerprint(), "econ": m.state.sim.econ.fingerprint(),
			"galaxy": m.state.galaxy.fingerprint(), "rest": JSON.stringify(world)}
	await MpBoot.free_main(m)
	return out


func _factions() -> void:
	var bare := await _twelve_hours(false)
	var with := await _twelve_hours(true)
	print("fingerprints without: ", bare["faction"], " ", bare["econ"], " ", bare["galaxy"])
	print("fingerprints with:    ", with["faction"], " ", with["econ"], " ", with["galaxy"])
	for key: String in ["faction", "econ", "galaxy"]:
		_check("same %s fingerprint after 12 h" % key, (bare[key] as int) == (with[key] as int))
	var a := JSON.parse_string(bare["rest"] as String) as Dictionary
	var b := JSON.parse_string(with["rest"] as String) as Dictionary
	var differs: Array[String] = []
	for key: String in a:
		if JSON.stringify(a[key]) != JSON.stringify(b.get(key)):
			differs.append(key)
	_check("the rest of the world is the same too", differs.is_empty(), str(differs))


func _damage() -> void:
	var w: Dictionary = await _at_outpost("Hurt")
	var m := w["m"] as Main
	var id := w["id"] as String
	var st := w["st"] as Station
	var whole := st.grid.count
	var core := st.grid.coords(st.anchor)
	var far := core
	for i in st.grid.cells.size():
		var c := st.grid.coords(i)
		if st.grid.cells[i] != 0 and Vector3(c - core).length() > Vector3(far - core).length():
			far = c
	st.damage_sphere(st.cell_center_world(far), 2.5, 100000.0, 1.0, 1.0, null)
	await _frames(5)
	var left := st.grid.count
	var design := st.design.size()
	_check("damaged, still there", left < whole and m.outposts.body(id) == st and st.is_alive(), "%d %d" % [whole, left])
	_check("save", m.save.write("hurt") == OK, SaveGame.last_error)
	var saved := SaveGame.read(SaveGame.path_of("hurt"))
	await MpBoot.free_main(m)
	m = await _boot(saved)
	await _frames(6)
	st = m.outposts.body(id)
	_check("loaded: the damage stays, the design is remembered",
			st != null and st.grid.count == left and st.design.size() == design and design > 0)
	await MpBoot.free_main(m)
