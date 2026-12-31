extends SceneTree
## The factions' building sites (docs/plan-sandbox-8-sites.md): bills, where they stand, the clock in one go and in steps,
## the ledger over random deliveries, saves, the factions' simulation untouched, and a site in space.

var _failed := 0
var _scratch := ""


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_run.call_deferred()


## `ok` is a Variant: a comparison with a value out of a record is one to the type check.
func _check(name: String, ok: Variant, reason := "") -> void:
	var good := ok as bool
	if not good:
		_failed += 1
	print(("ok   " if good else "FAIL ") + name + ("" if good or reason == "" else " (%s)" % reason))


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _boot(state: GameState) -> Main:
	StartScreen.shown = true
	Main.boot_state = state
	SaveGame.dir_override = _scratch
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await _frames(4)
	return m


func _drop(m: Main) -> void:
	m.queue_free()
	await _frames(3)


func _until(done: Callable) -> void:
	var t0 := Time.get_ticks_msec()
	while not done.call() and Time.get_ticks_msec() - t0 < 30000:
		await physics_frame
	await _frames(2)


func _copy(state: GameState) -> GameState:
	return GameState.from_dict(JSON.parse_string(JSON.stringify(state.to_dict())) as Dictionary)


func _text(state: GameState) -> String:
	return JSON.stringify(state.to_dict().get("sites", {}), "", true)


## Rules without a scene: enough of `Main` for deliveries from a captain's ship.
func _bare(state: GameState) -> FactionSites:
	var s := FactionSites.new()
	var m := Main.new()
	m.state = state
	s.main = m
	return s


func _free_bare(s: FactionSites) -> void:
	s.main.free()
	s.free()


func _run() -> void:
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("sites_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	_shapes()
	_bills()
	_places()
	_absence()
	_ledger()
	_saves()
	await _factions()
	await _in_space()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _shapes() -> void:
	for kind in FactionSites.KINDS:
		var p := SiteShape.plan(kind)
		var stages := p.stage_end.size() == 5
		for k in p.stage_end.size():
			stages = stages and p.stage_end[k] > (p.stage_end[k - 1] if k > 0 else 0)
		_check("%s has five stages" % kind, stages, str(p.stage_end))
		_check("%s stays inside the room a spot keeps" % kind, p.radius_m <= FactionSites.SITE_R, str(p.radius_m))


func _bills() -> void:
	var sizes := true
	var worths := true
	var scarce := true
	for kind in FactionSites.KINDS:
		for ring in range(1, 6):
			var total := 0.0
			for stage in 5:
				var b := FactionSites.bill(3, kind, ring, 1, 2, stage)
				sizes = sizes and b.size() >= 3 and b.size() <= 5
				total += Economy.value_cr(b)
				for item: String in (FactionSites.CORE_GOODS[kind] as Array) + (FactionSites.MORE_GOODS[kind] as Array):
					if (Economy.ORE_RING[item] as int) > ring:
						scarce = scarce and b.has(item)
			worths = worths and absf(total - FactionSites.WORTH[ring]) < FactionSites.WORTH[ring] * 0.02
	_check("3 to 5 goods a stage", sizes)
	_check("the five stages are worth 90k to 160k by ring", worths)
	_check("what is scarce there is in every bill", scarce)


## A new game whose four sites begin now, without the head start.
func _new(seed_value: int) -> GameState:
	var state := GameState.new_game(seed_value)
	var slots := {}
	for slot in FactionSites.SLOTS:
		slots[str(slot)] = FactionSites._empty(0, floori(state.world_time))
	state.sites["slots"] = slots
	return state


func _hops(g: Galaxy, to: int) -> int:
	var seen := {g.home_id: 0}
	var queue: Array[int] = [g.home_id]
	while not queue.is_empty():
		var a: int = queue.pop_front()
		for l in g.links_of(a):
			var b := g.other_end(l, a)
			if not seen.has(b):
				seen[b] = (seen[a] as int) + 1
				queue.append(b)
	return seen.get(to, 99) as int


func _places() -> void:
	var four := true
	var near := true
	var apart := true
	var allowed := true
	var free := true
	var alive := true
	var ahead := true
	var why := ""
	var worst := 0
	for seed_value in range(1, 26):
		var state := GameState.new_game(seed_value)
		var t0 := Time.get_ticks_usec()
		var rows := FactionSites.list(state)
		worst = maxi(worst, Time.get_ticks_usec() - t0)
		four = four and rows.size() == 4
		var systems := {}
		for site in rows:
			var sys := site["system"] as int
			var info := state.galaxy.get_system(sys)
			systems[sys] = true
			apart = apart and sys != state.galaxy.home_id and info.ring >= 1 and info.ring <= 5
			if site["slot"] == 0:
				near = near and _hops(state.galaxy, sys) <= 2
			allowed = allowed and FactionSites.KINDS.has(site["kind"]) and not (site["kind"] == "bastion" and site["faction"] == "lumen") \
					and (site["kind"] != "dockyard" or FactionSites.DOCKYARD_BUILDERS.has(site["faction"]))
			var def := SystemContent.describe(info, state.galaxy)
			var pos := site["pos"] as Vector3
			for e in def.gates:
				if pos.distance_to(e["pos"] as Vector3) < 1200.0:
					free = false
					why = "seed %d gate" % seed_value
			for e in def.rocks:
				if pos.distance_to(e["pos"] as Vector3) < FactionSites.SITE_R + (e["radius"] as int):
					free = false
					why = "seed %d rock" % seed_value
			for e in def.stations:
				if pos.distance_to(e["pos"] as Vector3) < 700.0:
					free = false
					why = "seed %d station or wreck" % seed_value
			alive = alive and def.stations.any(func(e: Dictionary) -> bool: return not [NpcStation.Kind.WRECK, NpcStation.Kind.NEST].has(e["kind"]))
			ahead = ahead and site["stage"] == [1, 2, 0, 3][site["slot"] as int]
		apart = apart and systems.size() == rows.size()
		ahead = ahead and state.site_news.is_empty()
	print("first pick of four sites, worst of 25 seeds: %.2f ms" % (worst / 1000.0))
	_check("four run in every galaxy", four)
	_check("one within two gates of home", near)
	_check("never home, never two in a system, rings 1 to 5", apart)
	_check("kinds as the faction builds them", allowed)
	_check("they stand clear of gates, stations, wrecks and rocks", free, why)
	_check("each by a station that lives", alive)
	_check("the first four are well on their way, and that is no news", ahead)
	_check("the same seed gives the same sites", JSON.stringify(FactionSites.list(GameState.new_game(7))) == JSON.stringify(FactionSites.list(GameState.new_game(7))))


## The clock in one go and in many steps, with a delivery on the way.
func _absence() -> void:
	for hours: float in [1.0, 9.0, 41.0, 72.0, 720.0]:
		var a := GameState.new_game(2)
		var b := GameState.new_game(2)
		for state: GameState in [a, b]:
			state.world_time = 500.0
			var s := _bare(state)
			var site := FactionSites.list(state)[0]
			var item: String = FactionSites.wanted(state, site).keys()[0]
			s.deliver_from_ship(site["id"] as String, item, 200.0)
			_free_bare(s)
		var end := 500.0 + hours * 3600.0
		a.world_time = end
		FactionSites.list(a)
		var rng := RandomNumberGenerator.new()
		rng.seed = 11
		while b.world_time < end:
			b.world_time = minf(b.world_time + rng.randf_range(1.0, 1800.0), end)
			FactionSites.list(b)
		_check("%.0f h away is the same as watched" % hours, _text(a) == _text(b), "%s\n%s" % [_text(a), _text(b)])
	var state := _new(2)
	var first := FactionSites.list(state)[0]
	var full := FactionSites.wanted(state, first)
	state.world_time += 4.0 * 3600.0
	var half := FactionSites.wanted(state, first)
	var halves := true
	for item: String in full:
		halves = halves and absf((half[item] as float) - (full[item] as float) * 0.5) <= 1.0
	_check("after four hours half of the bill is still wanted", halves, "%s %s" % [full, half])
	_check("share is half", absf((FactionSites.list(state)[0]["share"] as float) - 0.5) < 0.01)
	state.world_time += 4.0 * 3600.0
	var done := FactionSites.list(state)[0]
	_check("after eight hours it is welded, nothing wanted", (done["weld"] as int) == 600 and FactionSites.wanted(state, done).is_empty(), str(done))
	state.world_time += 600.0
	_check("then the next stage runs", (FactionSites.list(state)[0]["stage"] as int) == 1)
	# Alone: five stages of 8 h and 10 min each, then 12 h until the slot starts another elsewhere.
	var old_system := first["system"] as int
	state.world_time = 5.0 * 29400.0 + 1.0
	_check("finished after five stages", FactionSites.finished(state).size() == 4 and FactionSites.at(state, old_system)["stage"] == 5,
			str(FactionSites.finished(state)))
	_check("nothing runs in the pause", FactionSites.list(state).is_empty())
	state.world_time += 43205.0
	var again := FactionSites.list(state)
	_check("then four others elsewhere", again.size() == 4 and again[0]["life"] == 1 and again[0]["system"] != old_system, str(again))
	_check("alone he is no partner", not FactionSites.partner(state, old_system, first["kind"] as String))


## Random loads until a site stands: nothing paid or counted twice, the bill is the limit.
func _ledger() -> void:
	var state := _new(4)
	var s := _bare(state)
	var site := FactionSites.list(state)[0]
	var id := site["id"] as String
	var faction := site["faction"] as String
	var credits := state.credits
	var rep := state.reputation.get(faction, 0) as int
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var base := 0.0
	var over := false
	var news: Array[String] = []
	s.stage_done.connect(func(x: Dictionary) -> void: news.append("stage %d" % (x["stage"] as int)))
	s.site_done.connect(func(_x: Dictionary, partner: bool) -> void: news.append("done %s" % partner))
	for i in 4000:
		var now := FactionSites.at(state, site["system"] as int)
		if (now["stage"] as int) == 5:
			break
		var rows := FactionSites.wanted(state, now)
		if rows.is_empty():
			state.world_time += 600.0
			s.tick()
			continue
		var item: String = rows.keys()[rng.randi() % rows.size()]
		var load_units := float(rng.randi_range(1, 60))
		var taken := s.deliver_from_ship(id, item, load_units)
		over = over or taken > (rows[item] as float) or taken > load_units
		base += taken * (Economy.BASE_PRICE[item] as float)
		state.world_time += rng.randf_range(0.0, 20.0)
		s.tick()
	_check("never more taken than wanted or brought", not over)
	_check("paid by the piece at the price it names, to the credit", state.credits - credits == floori(base * FactionSites.PAY + 0.001),
			"%d %f" % [state.credits - credits, base * FactionSites.PAY])
	_check("standing is capped at 12 a site", (state.reputation[faction] as int) - rep == 12, str((state.reputation[faction] as int) - rep))
	_check("five stages told, then the site with the partner", news == ["stage 1", "stage 2", "stage 3", "stage 4", "stage 5", "done true"], str(news))
	_check("partner of that kind there", FactionSites.partner(state, site["system"] as int, site["kind"] as String))
	_check("a finished one takes nothing", s.deliver_from_ship(id, Economy.STEEL, 5.0) == 0.0 and s.deliver(id, Economy.STEEL, 5.0)[2] == "It is finished")
	var next := FactionSites.list(state)[0]
	var theirs := next["faction"] as String
	state.reputation[theirs] = -100
	var res := s.deliver(next["id"] as String, FactionSites.wanted(state, next).keys()[0] as String, 5.0)
	_check("an enemy is refused", res[0] == 0.0 and (res[2] as String).ends_with("will not take goods from an enemy"), str(res))
	_free_bare(s)


func _saves() -> void:
	var state := _new(3)
	state.world_time = 40000.0
	var s := _bare(state)
	var site := FactionSites.list(state)[1]
	s.deliver_from_ship(site["id"] as String, FactionSites.wanted(state, site).keys()[0] as String, 37.0)
	var copy := _copy(state)
	_check("a save round trip keeps the sites", _text(state) == _text(copy), "%s\n%s" % [_text(state), _text(copy)])
	for x: GameState in [state, copy]:
		x.world_time += 200000.0
		FactionSites.list(x)
	_check("and they go on the same", _text(state) == _text(copy) and not FactionSites.finished(copy).is_empty())
	_free_bare(s)
	var d := GameState.new_game(3).to_dict()
	_check("a new game writes no field", not d.has("sites"))
	var old := GameState.from_dict(JSON.parse_string(JSON.stringify(d)) as Dictionary)
	old.world_time = 90000.0
	_check("an old save gets its sites", FactionSites.list(old).size() + FactionSites.finished(old).size() >= 4)
	var shared := GameState.new_game(3)
	shared.shared = {"v": 1}
	_check("none in the lasting world", FactionSites.list(shared).is_empty() and shared.sites.is_empty())


## Twelve hours of the factions and the economy, with or without the sites.
func _twelve_hours(with: bool) -> Dictionary:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	m.state.world_time = 1000.0
	if not with:
		m.sites.free()
		m.sites = null
		m.state.sites = {}
	m.director.debug_advance(12.0 * 3600.0)
	await _frames(3)
	if with:
		m.sites.tick()
		_check("the sites did build", (FactionSites.list(m.state)[0]["stage"] as int) >= 1)
	var out := {"faction": m.state.sim.fingerprint(), "econ": m.state.sim.econ.fingerprint(), "galaxy": m.state.galaxy.fingerprint()}
	await _drop(m)
	return out


func _factions() -> void:
	var bare := await _twelve_hours(false)
	var with := await _twelve_hours(true)
	for key: String in ["faction", "econ", "galaxy"]:
		_check("same %s fingerprint with and without sites" % key, (bare[key] as int) == (with[key] as int))


func _in_space() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	var site := FactionSites.list(m.state)[0]
	var id := site["id"] as String
	m.state.world_time += 1.0 * 3600.0
	m.jump._begin(site["system"] as int, true, 0.05)
	for i in 3000:
		await physics_frame
		if m.jump.state == JumpController.State.IDLE and m.state.current_system == site["system"]:
			break
	await _until(func() -> bool: return m.sites.body(id) != null and m.sites.body(id).shown_cells() > 0)
	var b := m.sites.body(id)
	_check("a body stands there", b != null and b.is_inside_tree() and b.shown_cells() > 0)
	if b == null:
		await _drop(m)
		return
	var half := b.shown_cells()
	_check("ships go round it", m.sites.solid_bodies().has(b) and WorkWay.solid(m).has(b))
	var p := m.player
	p.global_position = Vector3.ZERO
	p.reset_physics_interpolation()
	await _frames(2)
	site = FactionSites.at(m.state, site["system"] as int)
	var item: String = FactionSites.wanted(m.state, site).keys()[0]
	p.goods.clear()
	var put := p.put_goods(item, 8.0)
	_check("goods in the hold", put > 0.0, item)
	_check("too far to hand over", not m.sites.in_reach(site) and m.sites.deliver(id, item, put)[2] == "Fly within 400 m to hand over from your hold")
	p.global_position = (site["pos"] as Vector3) + Vector3.UP * (b.radius() + 200.0)
	p.linear_velocity = Vector3.ZERO
	p.reset_physics_interpolation()
	await _frames(2)
	var credits := m.state.credits
	var r := Commands.of(m).submit("local", "deliver_site", {"site": id, "item": item}, "ui")
	_check("handed over by command", r.ok and p.hold_units(item) == 0.0 and m.state.credits > credits, r.reason)
	var before := FactionSites.wanted(m.state, site)[item] as float
	m.sites.set_back(id, 2.0)
	var after := FactionSites.wanted(m.state, site)[item] as float
	var bill := FactionSites.bill(m.state.galaxy.seed, site["kind"] as String, m.state.galaxy.get_system(site["system"] as int).ring, 0, 0, site["stage"] as int)
	_check("a raid costs two hours, never goods", absf(after - before - (bill[item] as float) * 0.25) <= 1.0, "%f %f %s" % [before, after, bill])
	m.state.world_time += 5.0 * 3600.0
	await _frames(70)
	_check("it grows", m.sites.body(id).shown_cells() > half)
	var worst_tick := 0
	var worst_sync := 0
	for i in 600:
		m.state.world_time += 30.0
		var t0 := Time.get_ticks_usec()
		m.sites.tick()
		worst_tick = maxi(worst_tick, Time.get_ticks_usec() - t0)
		t0 = Time.get_ticks_usec()
		m.sites._sync_bodies()
		worst_sync = maxi(worst_sync, Time.get_ticks_usec() - t0)
	print("per call, worst of 600 over five world hours: tick %.3f ms, bodies %.3f ms" % [worst_tick / 1000.0, worst_sync / 1000.0])
	_check("no call over 4 ms", worst_tick < 4000 and worst_sync < 4000, "%d %d" % [worst_tick, worst_sync])
	var whole := SiteShape.plan(site["kind"] as String).order.size()
	m.state.world_time += 40.0 * 3600.0
	await _until(func() -> bool: return m.sites.body(id) != null and m.sites.body(id).shown_cells() == whole)
	_check("finished it stands whole", m.sites.body(id) != null and m.sites.body(id).shown_cells() == whole)
	m.jump._begin(m.state.galaxy.home_id, true, 0.05)
	for i in 3000:
		await physics_frame
		if m.jump.state == JumpController.State.IDLE and m.state.current_system == m.state.galaxy.home_id:
			break
	await _frames(3)
	_check("out of the tree elsewhere", m.sites.body(id) == null or not m.sites.body(id).is_inside_tree())
	await _drop(m)
