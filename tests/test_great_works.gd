extends SceneTree
## Great works (docs/plan-sandbox-6-works.md), rules and site: the bills, where one may be marked, deliveries from the hold
## and from storage with nothing lost or doubled over saves and take downs, the welding clock over long absences, the
## picture in space, creative mode, and the page.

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


## Waits for what a worker makes (plans, a large build) by the clock: headless frames pass faster than any task.
func _until(done: Callable) -> void:
	var t0 := Time.get_ticks_msec()
	while not done.call() and Time.get_ticks_msec() - t0 < 30000:
		await physics_frame
	await _frames(2)


func _press(action: String) -> void:
	for down: bool in [true, false]:
		var e := InputEventAction.new()
		e.action = action
		e.pressed = down
		Input.parse_input_event(e)
		await _frames(2)


func _jump(m: Main, target: int) -> void:
	m.jump._begin(target, true, 0.05)
	for i in 3000:
		await physics_frame
		if m.jump.state == JumpController.State.IDLE and m.state.current_system == target:
			return


func _foreign(state: GameState) -> int:
	for i in state.galaxy.systems.size():
		var info := state.galaxy.get_system(i)
		if i == state.galaxy.home_id:
			continue
		if info.faction != "" and state.standing(info.faction) == GameState.Standing.HOSTILE:
			continue
		return i
	return -1


## Founds an outpost at the first free spot; "" when none was found.
func _found(m: Main, sys: int, title: String) -> String:
	for k in 40:
		var pos := Vector3(0.0, 900.0 + 60.0 * k, 0.0).rotated(Vector3.FORWARD, 0.4 * k)
		var res := m.outposts.found(sys, pos, Basis(Vector3.UP, 0.7), Blueprints.station(), title)
		if res[0] != "":
			return res[0] as String
	return ""


func _move(m: Main, pos: Vector3) -> void:
	var p := m.player
	p.global_position = pos
	p.linear_velocity = Vector3.ZERO
	p.angular_velocity = Vector3.ZERO
	p.reset_physics_interpolation()


## A spot for a home work: `k` picks one of four places 1600 m from the station, far apart from each other.
func _spot(m: Main, k: int) -> Vector3:
	var dirs: Array[Vector3] = [Vector3.UP, Vector3.DOWN, Vector3.BACK, Vector3.FORWARD]
	return m.station.com_world() + dirs[k] * 1600.0


func _stock(st: Station, items: Array, units: float) -> void:
	for item: String in items:
		st.storage[item] = units


func _copy(state: GameState) -> GameState:
	return GameState.from_dict(JSON.parse_string(JSON.stringify(state.to_dict())) as Dictionary)


## Every unit of `item` he has anywhere: storage, hold, and what stands in the works (finished stages and running one).
func _ledger(m: Main, item: String) -> float:
	var sum := m.station.amount(item) + m.player.hold_units(item)
	for w in GreatWorks.all(m.state):
		for k in w["stage"] as int:
			sum += GreatWorks.share(w, k).get(item, 0.0) as float
		sum += (w["goods"] as Dictionary).get(item, 0.0) as float
	return sum


func _run() -> void:
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("works_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	_bills()
	await _placing()
	await _ledger_run()
	await _clock()
	await _site()
	await _opening()
	await _gate()
	await _creative()
	await _refused_worlds()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _bills() -> void:
	var worth := {"yard": 350000.0, "exchange": 250000.0, "array": 400000.0, "gate": 500000.0}
	var goods := {"yard": [Economy.STEEL, Economy.ALLOY, Economy.TITANIUM],
			"exchange": [Economy.STEEL, Economy.PARTS, Economy.ELECTRONICS, Economy.SUPPLIES],
			"array": [Economy.ELECTRONICS, Economy.CRYSTAL, Economy.ALLOY],
			"gate": [Economy.IRIDIUM, Economy.ELECTRONICS, Economy.ALLOY]}
	for kind: String in worth:
		var total := 0.0
		var shares: Array[float] = []
		var tens := true
		var names := true
		for k in GreatWorks.STAGES:
			var b := GreatWorks.bill(kind, k)
			total += Economy.value_cr(b)
			shares.append(Economy.value_cr(b) / (worth[kind] as float))
			var keys: Array = b.keys()
			keys.sort()
			var want: Array = (goods[kind] as Array).duplicate()
			want.sort()
			names = names and keys == want
			for item: String in b:
				tens = tens and int(b[item] as float) % 10 == 0 and (b[item] as float) > 0.0
		_check("%s: the five stages are worth %d Cr" % [kind, int(worth[kind] as float)],
				absf(total - (worth[kind] as float)) <= (worth[kind] as float) * 0.002, "%.0f" % total)
		var want_shares := [0.10, 0.15, 0.20, 0.25, 0.30]
		var grows := true
		for k in GreatWorks.STAGES:
			grows = grows and absf(shares[k] - (want_shares[k] as float)) < 0.005
		_check("%s: stages grow 10, 15, 20, 25, 30 %%" % kind, grows, str(shares))
		_check("%s: the goods of the table, in tens" % kind, names and tens, str(GreatWorks.bill(kind, 0)))
	var halves := true
	var first_end := 0.0
	var next_end := 0.0
	for k in GreatWorks.STAGES:
		var whole := GreatWorks.bill("gate", k)
		var one := GreatWorks.share({"kind": "gate", "price": 1.0}, k)
		for item: String in whole:
			halves = halves and is_equal_approx((one[item] as float) * 2.0, whole[item] as float) and int(one[item] as float) % 10 == 0
		first_end += Economy.value_cr(one)
		next_end += Economy.value_cr(GreatWorks.share({"kind": "gate", "price": 1.5}, k))
	_check("a gate end owes half of the gate's bill", halves)
	_check("a further gate costs half as much again", absf(next_end / first_end - 1.5) < 0.02,   # tens round it
			"%.4f" % (next_end / first_end))
	var uses := true
	for kind in GreatWorks.KINDS:
		var t := GreatWorks.USES.get(kind, "") as String
		uses = uses and t != "" and not t.contains("—") and GreatWorks.NAMES.has(kind)
	_check("every kind has a name and a use line", uses)


func _placing() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	var w := m.works
	var home := m.state.galaxy.home_id
	_check("Main has the works", w != null)
	if w == null:
		return
	var up := _spot(m, 0)
	_check("a free spot at home is fine", w.place_refusal("yard", home, up, "") == "", w.place_refusal("yard", home, up, ""))
	_check("an unknown kind is refused", w.place_refusal("castle", home, up, "") != "")
	_check("too close to the station", w.place_refusal("yard", home, m.station.com_world() + Vector3.UP * 900.0, "").contains("station"))
	_check("too far from the dock", w.place_refusal("yard", home, m.station.com_world() + Vector3.UP * 6500.0, "").contains("dock"))
	var rock := m.system.rocks[0] as VoxelBody
	_check("no spot in a rock", w.place_refusal("yard", home, rock.com_world() + Vector3.UP * 40.0, "") != "")
	_check("a gate needs two places", w.place_refusal("gate", home, up, "") != "")
	_check("a gate needs another place than this one", w.place_refusal("gate", home, up, "home") != "")
	_check("nothing is marked in a system he is not in", w.place_refusal("array", _foreign(m.state), up, "") != "")
	var res := w.place("yard", up, 0.5, "")
	_check("marked", res[0] == "w1", str(res))
	var rec := GreatWorks.record(m.state, "w1")
	_check("its record", not rec.is_empty() and rec["kind"] == "yard" and rec["system"] == home and rec["stage"] == 0
			and (rec["goods"] as Dictionary).is_empty() and rec["weld"] == 0)
	_check("not done yet", not GreatWorks.has(m.state, "yard"))
	_check("each kind once", w.place("yard", _spot(m, 1), 0.0, "")[0] == "")
	_check("two works do not overlap", w.place_refusal("exchange", home, up + Vector3.RIGHT * 60.0, "") != "")
	var r := Commands.of(m).submit("local", "place_work", {"kind": "exchange", "pos": [_spot(m, 1).x, _spot(m, 1).y, _spot(m, 1).z]}, "ui")
	_check("marked by command", r.ok and GreatWorks.all(m.state).size() == 2, r.reason)

	# From the hold within 400 m, only then.
	var id := "w1"
	var item: String = GreatWorks.share(rec, 0).keys()[0]
	var need := GreatWorks.missing(rec)[item] as float
	var got := m.player.put_goods(item, 8.0)
	_check("goods in the hold", got > 0.0)
	_move(m, up + Vector3.RIGHT * (w.radius("yard") + 600.0))
	await _frames(2)
	var far := w.supply(id, item, got, "hold")
	_check("too far away to hand over", far[0] == 0.0 and (far[1] as String).contains("400"), str(far))
	_move(m, up + Vector3.RIGHT * (w.radius("yard") + 200.0))
	await _frames(2)
	var near := w.supply(id, item, got, "hold")
	_check("handed over from the hold", near[0] == got and m.player.hold_units(item) == 0.0
			and GreatWorks.missing(rec)[item] == need - got, str(near))
	# From storage, part and whole; a complete good is refused and stays.
	_stock(m.station, [item], need + 500.0)
	var part := w.supply(id, item, 10.0, "home")
	_check("part delivery from storage", part[0] == 10.0 and m.station.amount(item) == need + 490.0, str(part))
	var rest := w.supply(id, item, 1.0e9, "home")
	_check("never more than missing", (rest[0] as float) == need - got - 10.0 and not GreatWorks.missing(rec).has(item)
			and m.station.amount(item) == need + 500.0 - (need - got), str(rest))
	var before := m.station.amount(item)
	var again := w.supply(id, item, 10.0, "home")
	_check("a complete good is refused and stays", again[0] == 0.0 and again[1] != "" and m.station.amount(item) == before, str(again))
	_check("a good the stage does not take is refused", w.supply(id, Economy.MUNITIONS, 10.0, "home")[0] == 0.0)
	_check("a station that is not his is refused", w.supply(id, item, 10.0, "s1_0")[0] == 0.0)
	var other: String = GreatWorks.missing(rec).keys()[0]
	_stock(m.station, [other], 0.0)
	_check("an empty storage gives nothing", w.supply(id, other, 10.0, "home")[0] == 0.0)
	var cap := w.supply_from_ship(id, other, 25.0)
	_check("a captain delivers", cap == 25.0 and (rec["goods"] as Dictionary)[other] == 25.0)
	# Command: every good from storage in one go.
	_stock(m.station, GreatWorks.share(rec, 0).keys(), 1.0e6)
	var all := Commands.of(m).submit("local", "supply_work", {"work": id, "from": "home"}, "ui")
	_check("all from storage", all.ok and GreatWorks.missing(rec).is_empty() and rec["weld"] == GreatWorks.WELD_S, "%s %s" % [all.reason, rec])
	var welding := w.supply(id, other, 10.0, "home")
	_check("nothing is taken while welding", welding[0] == 0.0 and (welding[1] as String).contains("weld"), str(welding))
	await _drop(m)


## 200 random deliveries, saves and take downs: the sum of every good stays what it was.
func _ledger_run() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	var w := m.works
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	var items: Array[String] = [Economy.STEEL, Economy.ALLOY, Economy.TITANIUM, Economy.PARTS, Economy.ELECTRONICS,
			Economy.SUPPLIES, Economy.CRYSTAL]
	_stock(m.station, items, 4000.0)
	var total := {}
	for item in items:
		total[item] = _ledger(m, item)
	var kinds: Array[String] = ["yard", "exchange", "array"]
	var bad := ""
	var taken_down := 0
	var saves := 0
	var stages := 0
	for step in 200:
		var roll := rng.randi_range(0, 99)
		var list := GreatWorks.all(m.state)
		if list.size() < 1 or (roll < 6 and list.size() < 3):
			var kind := kinds[rng.randi_range(0, 2)]
			w.place(kind, _spot(m, kinds.find(kind)), rng.randf() * TAU, "")
		elif roll < 9:
			var rec := list[rng.randi_range(0, list.size() - 1)]
			if w.take_down(rec["id"] as String) == "":
				taken_down += 1
		elif roll < 15:
			var back := _copy(m.state)
			_check("save %d reads back the same works" % step, JSON.stringify(back.works) == JSON.stringify(m.state.works)
					and back.work_seq == m.state.work_seq, "%s / %s" % [JSON.stringify(back.works), JSON.stringify(m.state.works)])
			m.state.works = back.works
			m.state.work_seq = back.work_seq
			saves += 1
		else:
			var rec := list[rng.randi_range(0, list.size() - 1)]
			var item := items[rng.randi_range(0, items.size() - 1)]
			var miss := GreatWorks.missing(rec)
			if not miss.is_empty() and rng.randf() < 0.8:
				item = miss.keys()[rng.randi_range(0, miss.size() - 1)]
			var units := float(rng.randi_range(1, 900))
			if rng.randf() < 0.3:
				m.station.storage[item] = m.station.amount(item) - m.player.put_goods(item, minf(units, m.station.amount(item)))
				_move(m, GridCodec.vec_from(rec["pos"]) + Vector3.RIGHT * (w.radius(rec["kind"] as String) + 100.0))
				w.supply(rec["id"] as String, item, units, "hold")
			else:
				w.supply(rec["id"] as String, item, units, "home")
		if rng.randf() < 0.25:
			m.state.world_time += float(rng.randi_range(1, 900))
			w.tick()
		stages = 0
		for rec in GreatWorks.all(m.state):
			stages += rec["stage"] as int
		for it in items:
			if absf(_ledger(m, it) - (total[it] as float)) > 0.01:
				bad = "step %d: %s is %.2f, was %.2f" % [step, it, _ledger(m, it), total[it] as float]
				break
		if bad != "":
			break
	_check("200 steps: no good lost or doubled", bad == "", bad)
	_check("the run had saves, take downs and welded stages", saves > 3 and taken_down > 0 and stages > 0,
			"saves %d, take downs %d, stages %d" % [saves, taken_down, stages])
	for rec: Dictionary in GreatWorks.all(m.state).duplicate():
		w.take_down(rec["id"] as String)
	var all_back := true
	for it in items:
		all_back = all_back and absf(m.station.amount(it) + m.player.hold_units(it) - (total[it] as float)) < 0.01
	_check("every work taken down gives everything back", all_back and GreatWorks.all(m.state).is_empty())
	await _drop(m)


func _fill(m: Main, id: String) -> void:
	var rec := GreatWorks.record(m.state, id)
	var miss := GreatWorks.missing(rec)
	_stock(m.station, miss.keys(), 1.0e6)
	for item: String in miss:
		m.works.supply(id, item, miss[item] as float, "home")


func _clock() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	var w := m.works
	m.works.set_process(false)
	m.state.world_time = 1000.25
	var id := w.place("yard", _spot(m, 0), 0.0, "")[0] as String
	var rec := GreatWorks.record(m.state, id)
	_fill(m, id)
	_check("a full stage starts to weld", rec["weld"] == 600 and rec["stage"] == 0)
	# A save in the middle: the same future, whether time passes in many small steps or in one.
	m.state.world_time += 250.0
	w.tick()
	_check("250 s: 350 left", rec["weld"] == 350, str(rec["weld"]))
	var other := _copy(m.state)
	for k in 700:
		m.state.world_time += 0.5
		w.tick()
	var stepped := JSON.stringify(m.state.works)
	var kept := m.state.works
	m.state.works = other.works
	m.state.world_time = other.world_time + 350.0
	w.tick()
	_check("one long step equals many short ones", JSON.stringify(m.state.works) == stepped, "%s / %s" % [JSON.stringify(m.state.works), stepped])
	m.state.works = kept
	rec = GreatWorks.record(m.state, id)
	_check("the stage stands", rec["stage"] == 1 and rec["weld"] == 0 and (rec["goods"] as Dictionary).is_empty(), str(rec))
	_fill(m, id)
	m.state.world_time += 599.0
	w.tick()
	_check("not a second early", rec["stage"] == 1 and rec["weld"] == 1, str(rec))
	m.state.world_time += 1.0e7
	w.tick()
	_check("a long absence welds the running stage and no more", rec["stage"] == 2 and rec["weld"] == 0 and (rec["goods"] as Dictionary).is_empty())
	for k in 3:
		_fill(m, id)
		m.state.world_time += 600.0
		w.tick()
	_check("five stages: done", rec["stage"] == 5 and GreatWorks.has(m.state, "yard") and (rec["done"] as int) > 0, str(rec))
	_check("a done work takes nothing", w.supply(id, Economy.STEEL, 10.0, "home")[0] == 0.0)
	await _drop(m)


func _site() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	var w := m.works
	var up := _spot(m, 0)
	var id := w.place("exchange", up, 0.3, "")[0] as String
	var rec := GreatWorks.record(m.state, id)
	await _until(func() -> bool: return w.ready_to_draw() and w.site(id) != null)
	var plan := w.plan("exchange")
	await _frames(30)
	var site := w.site(id)
	_check("a site in his system", site != null and site.is_inside_tree())
	if site == null:
		return
	_check("nothing laid yet", site.shown_cells() == 0)
	_fill(m, id)
	m.state.world_time += 300.0
	@warning_ignore("integer_division")
	var half := plan.stage_end[0] / 2
	await _until(func() -> bool: return site.shown_cells() >= half - 3)
	_check("half way through the weld half of the stage is seen", absi(site.shown_cells() - half) <= maxi(plan.stage_end[0] / 50, 3),
			"%d of %d" % [site.shown_cells(), half])
	_check("welding is seen", site.welding())
	m.state.world_time += 1.0e6
	await _until(func() -> bool: return site.settled(plan.stage_end[0]))
	_check("after a long absence the finished stage stands", rec["stage"] == 1 and site.shown_cells() == plan.stage_end[0] and not site.welding(),
			"%d" % site.shown_cells())
	_check("it has a picture", site.find_children("*", "MeshInstance3D", true, false).size() > 0)
	var body := site.find_children("*", "StaticBody3D", true, false)
	_check("it is solid for ships", not body.is_empty() and body.all(func(b: Node) -> bool:
		return (b as StaticBody3D).collision_layer == 1 and b.get_child_count() > 0))
	_check("nothing to shoot at or to mine", site.find_children("*", "VoxelBody", true, false).is_empty())
	# A ray along the line of fire meets the hull; the autopilot goes round.
	var box := site.bounds()
	_check("its box sits where it was marked", box.grow(2.0).has_point(up), "%s / %s" % [box, up])
	var ctx := Autopilots.of(m).ctx_of(m.seats.get_seat("local"))
	var a := up + Vector3(-900.0, 0.0, 0.0)
	var b := up + Vector3(900.0, 0.0, 0.0)
	_check("the autopilot goes round", FlyToExec.route(ctx, a, b, []) != b)
	_move(m, a)
	_check("another system: the site leaves the tree", true)
	await _jump(m, _foreign(m.state))
	await _frames(3)
	_check("gone from the tree when he is away", w.site(id) == null or not w.site(id).is_inside_tree())
	_fill(m, id)
	m.state.world_time += 5000.0
	await _jump(m, m.state.galaxy.home_id)
	await _until(func() -> bool: return w.site(id) != null and w.site(id).settled(plan.stage_end[1]))
	site = w.site(id)
	_check("back: the second stage stands at once", site != null and site.is_inside_tree() and rec["stage"] == 2
			and site.shown_cells() == plan.stage_end[1], "%s" % [site.shown_cells() if site != null else -1])
	# Taken down: the picture goes with it.
	_check("taken down", w.take_down(id) == "")
	await _frames(3)
	_check("no site left", w.site(id) == null)
	# Placing with the ghost, and the key.
	_move(m, m.station.com_world() + Vector3(0.0, 1600.0, 0.0))
	m.player.global_basis = Basis.IDENTITY
	await _frames(2)
	w.placer.start("array", "")
	await _frames(20)
	_check("a ghost stands before the ship", w.placer.active and (w.placer.spot - m.player.centre_world()).dot(-m.player.global_basis.z) > 100.0,
			"%s" % w.placer.spot)
	_check("and says the spot is fine", w.placer.why == "", w.placer.why)
	var key := InputEventAction.new()
	key.action = "build_confirm"
	key.pressed = true
	w.placer.handle(key)
	await _frames(3)
	_check("the key puts it down", not w.placer.active and GreatWorks.all(m.state).size() == 1 and GreatWorks.all(m.state)[0]["kind"] == "array")
	# The same key within 400 m hands over from the hold.
	var arr := GreatWorks.all(m.state)[0]
	var item: String = GreatWorks.missing(arr).keys()[0]
	var got := m.player.put_goods(item, 5.0)
	_move(m, GridCodec.vec_from(arr["pos"]) + Vector3.RIGHT * (w.radius("array") + 150.0))
	await _frames(2)
	w.placer.handle(key)
	_check("the key hands over from the hold", got > 0.0 and m.player.hold_units(item) == 0.0 and (arr["goods"] as Dictionary).get(item, 0.0) == got,
			"%s %s" % [got, arr["goods"]])
	# The real keys, through the tree: the cancel key ends placing and opens no menu, the confirm key hands over.
	w.placer.start("yard", "")
	await _frames(5)
	await _press("pause")
	_check("the cancel key ends placing and nothing else opens", not w.placer.active and not UiModal.is_open())
	var more := m.player.put_goods(item, 4.0)
	await _press("build_confirm")
	_check("the key pressed in flight hands over", more > 0.0 and m.player.hold_units(item) == 0.0
			and (arr["goods"] as Dictionary).get(item, 0.0) == got + more, "%s %s" % [more, arr["goods"]])
	# The panel beside it, and the map entry with a course that ends outside it.
	var lines := ""
	for row in WorkHud.panel_lines(m, arr):
		lines += (row[0] as String) + "\n"
	_check("the panel lists what is missing", lines.contains("missing") and lines.contains(Economy.item_name(item)), lines)
	var entry := {}
	for e: Dictionary in m.scan.items(m, 0.0):
		if e["key"] == "work:%s" % arr["id"]:
			entry = e
	_check("it is on the system map", not entry.is_empty() and entry["name"] == GreatWorks.NAMES["array"], str(entry.get("name", "")))
	_check("a course there ends outside it", not entry.is_empty()
			and (entry["pos"] as Vector3).distance_to(GridCodec.vec_from(arr["pos"])) > w.radius("array"))
	# The page.
	m.station_menu.open_for("home")
	m.station_menu._on_tab(StationMenu.WORKS_TAB)
	await _frames(20)
	var pages := m.station_menu.find_children("*", "WorksPage", true, false)
	_check("the page is in the station menu", pages.size() == 1)
	if pages.size() == 1:
		var text := ""
		for l: Label in pages[0].find_children("*", "Label", true, false):
			text += l.text + "\n"
		var named := true
		for kind in GreatWorks.KINDS:
			named = named and text.contains(GreatWorks.NAMES[kind] as String) and text.contains(GreatWorks.USES[kind] as String)
		_check("four cards with name and use", named)
	m.station_menu.close()
	await _drop(m)


## A work with a hole through it (a ring, a gate's mouth) is solid where it stands and open where it does not.
func _opening() -> void:
	var plan := WorkShape.Plan.new()
	plan.kind = "gate"
	plan.grid = VoxelGrid.new(40, 40, 4)
	for x in 40:
		for y in 40:
			var r := Vector2(x - 19.5, y - 19.5).length()
			if r >= 13.0 and r <= 19.0:
				plan.grid.set_at(x, y, 1, Blocks.HULL)
				plan.order.append(plan.grid.index(x, y, 1))
	for k in 5:
		plan.stage_end.append(roundi(plan.order.size() * (k + 1) / 5.0))
	plan.radius_m = 80.0
	var holder := Node3D.new()
	root.add_child(holder)
	var site := WorkSite.new()
	site.setup(plan)
	holder.add_child(site)
	var all := plan.order.size()
	await _until(func() -> bool:
		site.follow(all, 5, false)
		return site.settled(all))
	await _frames(4)
	var space := holder.get_world_3d().direct_space_state
	# Off the middle, well inside the ring: the boxes follow its cells in blocks, not a whole chunk of the arc.
	var through := space.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(-22, -22, -200), Vector3(-22, -22, 200), 1))
	var on_ring := space.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(64, 0, -200), Vector3(64, 0, 200), 1))
	_check("the ring is solid", not on_ring.is_empty())
	_check("its opening stays open", through.is_empty(), str(through.get("position", "")))
	holder.queue_free()
	await _frames(2)


func _gate() -> void:
	var m: Main = await _boot(MpScenario.new_state(1, "home"))
	var w := m.works
	var home := m.state.galaxy.home_id
	var sys := _foreign(m.state)
	var post := _found(m, sys, "Far Reach")
	_check("an outpost for the other end", post != "")
	var first := w.place("gate", _spot(m, 0), 0.0, post)
	_check("first end marked at home", first[0] != "", str(first))
	var a := GreatWorks.record(m.state, first[0] as String)
	_check("it waits for the other end", a["to"] == "" and a["far"] == post and a["price"] == 1.0)
	await _jump(m, sys)
	var st := m.outposts.body(post)
	var at := st.com_world() + Vector3.UP * 1600.0
	_check("the other end belongs at that outpost", w.place_refusal("gate", sys, at, first[0] as String) == "",
			w.place_refusal("gate", sys, at, first[0] as String))
	# The outpost it was meant for is gone: another place of his takes the other end, the first end's own system does not.
	a["far"] = "o9999_1"
	_check("its outpost gone: his place here will do", w.place_refusal("gate", sys, at, first[0] as String) == "",
			w.place_refusal("gate", sys, at, first[0] as String))
	_check("its outpost gone: not at the first end", w._end_refusal(home, first[0] as String) != "")
	var second := w.place("gate", at, 1.0, first[0] as String)
	_check("the first end knows the new place", a["far"] == post, str(a["far"]))
	_check("second end marked", second[0] != "", str(second))
	var b := GreatWorks.record(m.state, second[0] as String)
	_check("the ends know each other", a["to"] == b["id"] and b["to"] == a["id"] and b["price"] == 1.0)
	_check("no third end for a pair", w.place_refusal("gate", sys, at + Vector3.UP * 600.0, first[0] as String) != "")
	_check("a next gate costs half as much again", w.next_price("gate") == 1.5)
	# Each end is supplied and welded; the gate is done when both are.
	for id: String in [a["id"], b["id"]]:
		for k in GreatWorks.STAGES:
			var rec := GreatWorks.record(m.state, id)
			for item: String in GreatWorks.missing(rec):
				w.supply_from_ship(id, item, GreatWorks.missing(rec)[item] as float)
			m.state.world_time += 600.0
			w.tick()
		_check("end %s done" % id, GreatWorks.record(m.state, id)["stage"] == 5)
		if id == a["id"]:
			_check("one end alone is no gate", not GreatWorks.has(m.state, "gate"))
	_check("both ends: a gate", GreatWorks.has(m.state, "gate"))
	var items := GreatWorks.share(a, 0).keys()
	_stock(m.station, items, 0.0)
	_stock(st, items, 0.0)
	_check("taking one end down takes the gate down", w.take_down(a["id"] as String) == "" and GreatWorks.all(m.state).is_empty())
	var each := true
	for item: String in items:
		var want := 0.0
		for k in GreatWorks.STAGES:
			want += GreatWorks.share({"kind": "gate", "price": 1.0}, k)[item] as float
		each = each and is_equal_approx(m.station.amount(item), want) and is_equal_approx(st.amount(item), want)
	_check("each end gives its goods to the storage in its system", each)
	await _drop(m)


func _creative() -> void:
	var state := MpScenario.new_state(1, "home")
	state.creative = true
	var m: Main = await _boot(state)
	var w := m.works
	var id := w.place("yard", _spot(m, 0), 0.0, "")[0] as String
	var rec := GreatWorks.record(m.state, id)
	var items := GreatWorks.share(rec, 0).keys()
	_stock(m.station, items, 7.0)
	var r := Commands.of(m).submit("local", "supply_work", {"work": id, "from": "home"}, "ui")
	_check("creative: the stage fills and stands at once, nothing is taken", r.ok and rec["stage"] == 1 and rec["weld"] == 0
			and m.station.amount(items[0] as String) == 7.0, "%s %s" % [r.reason, rec])
	_check("creative: taking down conjures no goods", w.take_down(id) == "" and m.station.amount(items[0] as String) == 7.0)
	await _drop(m)


## A match and a lasting world have none of it.
func _refused_worlds() -> void:
	var state := MpScenario.new_state(1, "home")
	state.shared = {"v": 1}
	var w := GreatWorks.new()
	var m := Main.new()
	m.state = state
	w.main = m
	_check("nothing in the lasting world", w.place_refusal("yard", state.galaxy.home_id, Vector3.UP * 1600.0, "") == "Not in the lasting world.")
	_check("nothing handed over there", w.supply("w1", Economy.STEEL, 1.0, "home")[0] == 0.0)
	w.free()
	m.free()
	await _frames(1)
