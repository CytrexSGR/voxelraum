extends SceneTree
## Life around the player's station: home traffic (miners, a crossing freighter, a friendly patrol), the station rank
## (HomeStanding), the raid pace of a campaign and what a ship says it is doing.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_home_life.gd

var _failed := 0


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
	Settings.boot(false)
	_check("the raid pace of a new installation is the one of old: often", Settings.RAID_PACE_DEFAULT == "often")
	Settings.raid_pace = "rare"
	SaveGame.dir_override = OS.get_user_data_dir().path_join("home_life_saves") + "/"
	DirAccess.make_dir_recursive_absolute(SaveGame.dir_override)
	_test_def()
	_test_ranks()
	await _test_traffic()
	await _test_flee_and_visit()
	await _test_raid_pace()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _boot(gs: GameState) -> Main:
	StartScreen.shown = true
	Main.boot_state = gs
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await physics_frame
	await physics_frame
	return m


func _free(m: Main) -> void:
	current_scene = null
	m.free()
	Main.boot_state = null
	await process_frame


func _step(seconds: float) -> void:
	for i in int(seconds * 60.0):
		await physics_frame


func _test_def() -> void:
	for seed_value: int in [1, 11]:
		var g := GameState.new_game(seed_value).galaxy
		var home := g.get_system(g.home_id)
		var d := SystemContent.describe(home, g)
		var tr := d.traffic
		var friends: Array = tr.get("factions", []) as Array
		var patrols: Array = tr.get("patrols", []) as Array
		_check("seed %d: home has 2 miners, a freighter and one patrol" % seed_value,
				tr.get("home") == true and tr.get("miners") == 2 and tr.get("freighters") == 1 and patrols.size() == 1,
				str(tr))
		var near: Array[String] = []
		for l in g.links_of(home.id):
			near.append(g.get_system(g.other_end(l, home.id)).faction)
		var ok := not friends.is_empty()
		for f: String in friends:
			ok = ok and near.has(f) and f != "pirates"
		_check("seed %d: the factions are those of the neighbours, no pirates" % seed_value, ok, "%s of %s" % [str(friends), str(near)])


func _test_ranks() -> void:
	var names: Array[String] = []
	for score: int in [0, HomeStanding.STEPS[1], HomeStanding.STEPS[2], HomeStanding.STEPS[3], HomeStanding.STEPS[4]]:
		names.append(HomeStanding.name_of(HomeStanding.rank_for(score)))
	_check("five ranks", names == (["Post", "Yard", "Bastion", "Citadel", "Wonder"] as Array[String]), str(names))


## The distance of the station centre from the ship, minus the radius of the station's box.
func _hull_gap(m: Main, s: Ship) -> float:
	var st := m.station
	var r := 0.5 * Vector3(st.grid.sx, 0, st.grid.sz).length() * st.voxel_size
	return s.global_position.distance_to(st.com_world()) - r * 0.75


func _rock_cells(m: Main) -> int:
	var n := 0
	for r: Variant in m.system.rocks:
		if is_instance_valid(r):
			n += (r as VoxelBody).grid.count
	return n


func _test_traffic() -> void:
	var m := await _boot(GameState.new_game(1))
	var st := HomeStanding.of(m.station, m.state)
	_check("the starter station is a Post (score %d)" % (st["score"] as int), st["rank"] == 1 and st["name"] == "Post" and (st["next"] as int) > (st["score"] as int), str(st))
	var rocks0 := _rock_cells(m)
	var rep0 := m.state.reputation.duplicate()
	await _step(20.0)
	var near := 0
	for s in m.traffic.ships():
		if s.global_position.distance_to(m.player.global_position) < 800.0:
			near += 1
	_check("a ship is near the player within 20 s", near >= 1, "%d of %d" % [near, m.traffic.ships().size()])
	var closest := {}
	var gap := INF
	var most := 0
	var texts := {}
	for i in 240 * 4:
		await _step(0.25)
		var ships := m.traffic.ships()
		most = maxi(most, ships.size())
		for s in ships:
			gap = minf(gap, _hull_gap(m, s))
			var p := s.get_node_or_null("NpcPilot") as NpcPilot
			if p == null:
				continue
			texts[p.activity_text()] = true
			if p.role == "freighter":
				var id := s.get_instance_id()
				closest[id] = minf(closest.get(id, INF) as float, s.global_position.distance_to(m.station.global_position))
	var passes := 0
	var seen: Array[int] = []
	for id: int in closest:
		var d := closest[id] as float
		seen.append(int(d))
		if d >= 250.0 and d <= 650.0:
			passes += 1
	_check("a freighter passes 300 to 600 m from the station about once a minute (260 s)", passes >= 3, str(seen))
	_check("no traffic ship runs into the station (closest gap %.0f m)" % gap, gap > 15.0)
	_check("never more ships than a trade hub has bodies (%d)" % most, most >= 4 and most <= Traffic.HOME_CAP, str(most))
	_check("the miners leave the home rocks whole", _rock_cells(m) == rocks0, "%d of %d" % [_rock_cells(m), rocks0])
	_check("nobody lost reputation", m.state.reputation == rep0)
	var hostile := false
	for s in m.traffic.ships():
		hostile = hostile or Teams.hostile(s.team, m.player.team)
	_check("no traffic ship is a target of his turrets", not hostile)
	_check("activity says mining and patrol", texts.has("mining") and texts.has("patrol"), str(texts.keys()))
	var gate_text := false
	for t: String in texts:
		gate_text = gate_text or (t.begins_with("to ") and t.ends_with(" gate"))
	_check("activity names the gate a freighter flies to", gate_text, str(texts.keys()))
	await _free(m)


func _role_ship(m: Main, role: String) -> Ship:
	for s in m.traffic.ships():
		var p := s.get_node_or_null("NpcPilot") as NpcPilot
		if p != null and p.role == role:
			return s
	return null


func _test_flee_and_visit() -> void:
	var m := await _boot(GameState.new_game(1))
	m.player.invulnerable = true
	await _step(15.0)
	var lines: Array[String] = []
	m.events.notify.connect(func(text: String, _level: int, _action: String) -> void: lines.append(text))
	var cr0 := m.state.credits
	m.traffic.visit_now()
	var frames := 0
	while m.state.credits == cr0 and frames < 60 * 200:
		await physics_frame
		frames += 1
	_check("a visitor docks and pays 50 Cr x rank", m.state.credits == cr0 + 50, "%d after %.0f s" % [m.state.credits - cr0, frames / 60.0])
	var line := ""
	for l in lines:
		if l.contains("turrets") or l.contains("shipyard") or l.contains("blocks"):
			line = l
	_check("the visitor names something real about the station", line.contains("5 turrets") or line.contains("blocks") or line.contains("shipyard"), str(lines))
	var hauler := _role_ship(m, "freighter")
	if hauler != null:
		var carrier := Fleet.spawn(m.system, Fleet.blueprint("freighter", "salvagers", 5), 0, "salvagers", Transform3D(Basis.IDENTITY, Vector3(0, 600, 0)))
		carrier.put_goods(Economy.STEEL, 30.0)
		var run := ShipmentFreighter.new()
		run.name = "ShipmentFreighter"
		carrier.add_child(run)
		var gate := m.system.gates()[0]
		run.setup(carrier, m.system, 1, gate, null)
		var want := "30 %s to %s" % [Economy.item_name(Economy.STEEL), m.state.galaxy.get_system(gate.to_system).name]
		_check("a shipment says what it carries and where", NpcPilot.activity_of(carrier) == want, "%s / %s" % [NpcPilot.activity_of(carrier), want])
		carrier.queue_free()
	lines.clear()
	m.traffic._rank_to(4)
	var most := 0
	for i in 90 * 4:
		await _step(0.25)
		most = maxi(most, m.traffic.ships().size())
	var roles := {}
	for s in m.traffic.ships():
		var r := (s.get_node("NpcPilot") as NpcPilot).role
		roles[r] = (roles.get(r, 0) as int) + 1
	_check("a higher rank brings a tug and a second patrol ship", roles.get("tug", 0) == 1 and roles.get("patrol", 0) == 2, str(roles))
	_check("and stays within the cap (%d)" % most, most >= 6 and most <= Traffic.HOME_CAP, str(most))
	var told := 0
	for l in lines:
		told += 1 if l.begins_with("Your station is now a Citadel") else 0
	_check("one notification for the rank-up", told == 1, str(lines))
	var miner := _role_ship(m, "miner")
	_check("there is a miner", miner != null)
	if miner != null:
		var at := miner.global_position + Vector3(250, 0, 0)
		var ps := Fleet.spawn(m.system, Blueprints.pirate(), 1, "pirates", Transform3D(Basis.IDENTITY, at))
		m.system.pirates().append(ps)
		await _step(1.0)
		var p := miner.get_node("NpcPilot") as NpcPilot
		_check("a miner flees from a raider", p.mode == NpcPilot.Mode.FLEE and p.activity_text() == "fleeing", p.activity_text())
	await _free(m)


func _test_raid_pace() -> void:
	var t := Tuning.g()
	var m := await _boot(GameState.new_game(1))
	_check("rare: a campaign warns first after 20 minutes", m.raid.first_time == 1200.0 and m.raid.time_left > 1190.0, str(m.raid.time_left))
	m.raid.end_wave()
	_check("then every 25 to 35 minutes", m.raid.time_left >= 1500.0 and m.raid.time_left <= 2100.0, str(m.raid.time_left))
	Settings.raid_pace = "often"
	await _step(0.1)
	_check("often: today's numbers", m.raid.first_time == t.raid_first_time and m.raid.interval == t.raid_interval and m.raid.time_left <= t.raid_interval, str(m.raid.time_left))
	Settings.raid_pace = "off"
	await _step(0.1)
	_check("off: no raid, none to call", m.raid.peaceful and not m.raid.can_call_raid())
	Settings.raid_pace = "call"
	await _step(0.1)
	_check("when I call: no timer, but a raid to call", m.raid.peaceful and m.raid.can_call_raid())
	var line := StationPanel.rank_line(m.station, m.state)
	_check("the station panel names the rank and the way to the next", line.begins_with("Rank: Post, ") and line.ends_with(" of 260 to Yard"), line)
	Settings.raid_pace = "off"
	await _free(m)
	var gs := GameState.new_game(1)
	gs.creative = true
	var c := await _boot(gs)
	_check("creative keeps its own rule", c.raid.peaceful and c.raid.can_call_raid() and c.raid.first_time == t.raid_first_time)
	await _free(c)
	Settings.raid_pace = "rare"
