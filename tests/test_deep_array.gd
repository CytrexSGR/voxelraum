extends SceneTree
## The deep array (docs/plan-sandbox-6-works.md, E1): its reach, the contacts in it and the prices the market report
## keeps fresh there. Pure state, no scene.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_deep_array.gd

const OWNER := "local"

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	Tuning.g().econ_enabled = true
	_reach()
	_wrecks_and_nests()
	_raids()
	_hulls()
	_prices()
	_map.call_deferred()


func _map() -> void:
	_map_checks()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _raise(st: GameState, sys: int, stage := GreatWorks.STAGES) -> void:
	st.works.append({"id": "w90", "kind": "array", "system": sys, "pos": [0.0, 0.0, 0.0], "yaw": 0.0, "stage": stage,
		"goods": {}, "weld": 0, "t": 0, "to": "", "done": 1 if stage >= GreatWorks.STAGES else 0})


## The first system with a station `wanted` returns true for, -1 if the galaxy has none.
func _system_with(st: GameState, wanted: Callable) -> int:
	for info in st.galaxy.systems:
		for e in SystemContent.describe(info, st.galaxy).stations:
			if wanted.call(e, info) as bool:
				return info.id
	return -1


func _of(list: Array[Dictionary], kind: String, sys := -1) -> Array[Dictionary]:
	return list.filter(func(c: Dictionary) -> bool: return c["kind"] == kind and (sys < 0 or c["system"] == sys))


func _entries(st: GameState, sys: int, kind: NpcStation.Kind) -> Array[Dictionary]:
	return SystemContent.describe(st.galaxy.get_system(sys), st.galaxy).stations.filter(
			func(e: Dictionary) -> bool: return (e["kind"] as int) == kind)


func _reach() -> void:
	var st := GameState.new_game(1)
	var at := st.galaxy.systems.size() - 1
	_check("no array: no reach, no contacts", DeepArray.reach(st).is_empty() and DeepArray.contacts(st, null).is_empty())
	_raise(st, at, GreatWorks.STAGES - 1)
	_check("an unfinished array reaches nothing", DeepArray.reach(st).is_empty())
	st.works.clear()
	_raise(st, at)
	var reach := DeepArray.reach(st)
	var far := 0
	for sys: int in reach:
		far = maxi(far, reach[sys] as int)
	_check("three gates round the array's system, not round him", reach == GalaxyMap.hops_from(st.galaxy, at, 3) \
			and (reach[at] as int) == 0 and far == 3 and at != st.current_system, str(reach))
	var closed := -1
	for sys: int in reach:
		for l in st.galaxy.links_of(sys):
			if not st.galaxy.lane_open(l, st) and (reach[sys] as int) < 3:
				closed = st.galaxy.other_end(l, sys)
	_check("over closed lanes too", closed < 0 or reach.has(closed), "%d" % closed)
	st.shared = {"v": 1}
	_check("not in the lasting world", DeepArray.reach(st).is_empty() and DeepArray.contacts(st, null).is_empty())


func _wrecks_and_nests() -> void:
	var st := GameState.new_game(1)
	var nest_sys := _system_with(st, func(e: Dictionary, _i: SystemInfo) -> bool: return (e["kind"] as int) == NpcStation.Kind.NEST)
	_raise(st, nest_sys)
	var reach := DeepArray.reach(st)
	var list := DeepArray.contacts(st, null)
	var wrecks: Array[Dictionary] = []
	var nests: Array[Dictionary] = []
	for sys: int in reach:
		for e in _entries(st, sys, NpcStation.Kind.WRECK):
			wrecks.append({"sys": sys, "id": e["id"]})
		for e in _entries(st, sys, NpcStation.Kind.NEST):
			nests.append({"sys": sys, "id": e["id"]})
	_check("every wreck in reach, no other", wrecks.size() > 0 and _of(list, "wreck").size() == wrecks.size() \
			and wrecks.all(func(w: Dictionary) -> bool: return not _of(list, "wreck", w["sys"] as int).is_empty()),
			"%d entries, %d marks" % [wrecks.size(), _of(list, "wreck").size()])
	_check("each with a line and a place", list.all(func(c: Dictionary) -> bool: return (c["text"] as String) != "" \
			and c.has("pos_known") and reach.has(c["system"])), str(list))
	_check("a nest without stolen goods is not marked", _of(list, "nest").is_empty(), str(_of(list, "nest")))
	st.sim.econ.loot_value[nest_sys] = 2500.0
	var marked := _of(DeepArray.contacts(st, null), "nest")
	_check("a nest with stolen goods is", marked.size() == 1 and marked[0]["system"] == nest_sys \
			and (marked[0]["text"] as String).contains("stolen goods") and marked[0]["pos_known"] as bool, str(marked))
	var nest_id := _entries(st, nest_sys, NpcStation.Kind.NEST)[0]["id"] as String
	st.destroyed_npc[nest_id] = st.world_time + 100.0
	_check("a nest that is down is not", _of(DeepArray.contacts(st, null), "nest", nest_sys).is_empty())
	st.destroyed_npc[nest_id] = st.world_time - 1.0
	_check("back after its respawn", _of(DeepArray.contacts(st, null), "nest", nest_sys).size() == 1)
	st.destroyed_npc["salvage_empty:%s:" % wrecks[0]["id"]] = 1.0
	_check("a wreck cut to nothing is gone", _of(DeepArray.contacts(st, null), "wreck").size() == wrecks.size() - 1)


func _raids() -> void:
	var st := GameState.new_game(1)
	var at := st.galaxy.systems.size() - 1
	_raise(st, at)
	var reach := DeepArray.reach(st)
	var inside: Array = reach.keys()
	var outside := -1
	for info in st.galaxy.systems:
		if not reach.has(info.id):
			outside = info.id
	st.sim.events.clear()
	var add := func(kind: int, phase: int, target: int) -> void:
		var ev := SimEvent.new()
		ev.id = st.sim.events.size() + 1
		ev.kind = kind
		ev.phase = phase
		ev.attacker = "pirates"
		ev.from_system = at
		ev.target = target
		ev.t_start = st.world_time + 130.0
		st.sim.events.append(ev)
	add.call(SimEvent.Kind.PIRATE_RAID, SimEvent.Phase.WARNED, inside[1] as int)
	add.call(SimEvent.Kind.PIRATE_RAID, SimEvent.Phase.PLANNED, inside[2] as int)
	add.call(SimEvent.Kind.PIRATE_RAID, SimEvent.Phase.DONE, inside[3] as int)
	add.call(SimEvent.Kind.BORDER_ATTACK, SimEvent.Phase.WARNED, inside[4] as int)
	add.call(SimEvent.Kind.PIRATE_RAID, SimEvent.Phase.WARNED, outside)
	var raids := _of(DeepArray.contacts(st, null), "raid")
	_check("a warned raid on its way, only that one", raids.size() == 1 and raids[0]["system"] == inside[1] \
			and (raids[0]["text"] as String).contains("2:10") and not raids[0]["pos_known"] as bool, str(raids))
	(st.sim.events[0] as SimEvent).phase = SimEvent.Phase.ACTIVE
	raids = _of(DeepArray.contacts(st, null), "raid")
	_check("a raid that arrived is still there", raids.size() == 1 and (raids[0]["text"] as String).contains("under way"), str(raids))


func _hulls() -> void:
	var st := GameState.new_game(1)
	var yard := func(e: Dictionary, _i: SystemInfo) -> bool:
		return (e["kind"] as int) == NpcStation.Kind.NEST and NestKinds.of_entry(e) == NestKinds.Kind.YARD
	var yard_sys := _system_with(st, yard)
	_check("the galaxy has a breakers' yard", yard_sys >= 0)
	_raise(st, yard_sys)
	var list := _of(DeepArray.contacts(st, null), "hull", yard_sys)
	_check("the hull in a breakers' yard", list.size() == 1 and (list[0]["text"] as String).contains("breakers' yard") \
			and list[0]["pos_known"] as bool, str(list))
	var id := _entries(st, yard_sys, NpcStation.Kind.NEST)[0]["id"] as String
	st.destroyed_npc[id] = st.world_time + 1000.0
	_check("no hull in a yard that is down", _of(DeepArray.contacts(st, null), "hull", yard_sys).is_empty())
	var spec := {"station": id, "class": "cruiser", "faction": "salvagers", "seed": 3}
	st.crates[str(yard_sys)] = [{"hull": spec, "xform": [], "until": st.world_time + 200.0},
			{"pos": [0.0, 0.0, 0.0], "goods": {}, "until": st.world_time + 200.0}]
	list = _of(DeepArray.contacts(st, null), "hull", yard_sys)
	_check("a hull he left adrift", list.size() == 1 and (list[0]["text"] as String).begins_with("Adrift "), str(list))
	st.world_time += 201.0
	_check("gone when its time is up", _of(DeepArray.contacts(st, null), "hull", yard_sys).is_empty())


## Trading stations of the array's reach, as the report sees them.
func _trading(st: GameState) -> Array[String]:
	var out: Array[String] = []
	for sys: int in DeepArray.reach(st):
		for e in SystemContent.describe(st.galaxy.get_system(sys), st.galaxy).stations:
			if Market.site_of(st, e) != null:
				out.append(e["id"] as String)
	return out


func _written(st: GameState, before: Dictionary) -> int:
	var n := 0
	for sid: String in st.price_seen:
		var t := (st.price_seen[sid] as Dictionary)["t"] as float
		if not before.has(sid) or (before[sid] as float) != t:
			n += 1
			before[sid] = t
	return n


func _prices() -> void:
	var st := GameState.new_game(1)
	var view := EconView.new(st)
	# The fullest reach there is, counting only what the report alone does not look at: the worst case for one a call.
	var near := MarketReport.covered(st, Tuning.g().market_report_gates)
	var at := -1
	var best := 0
	for info in st.galaxy.systems:
		var n := 0
		for sys: int in GalaxyMap.hops_from(st.galaxy, info.id, DeepArray.GATES):
			if not near.has(sys):
				n += DeepArray.stations(st, sys).filter(func(e: Dictionary) -> bool: return Market.site_of(st, e) != null).size()
		if n > best:
			best = n
			at = info.id
	_raise(st, at)
	var all := _trading(st)
	var far := all.filter(func(sid: String) -> bool: return not near.has(Trade.system_of(sid)))
	_check("there are stations only the array sees", far.size() >= 5, "%d of %d" % [far.size(), all.size()])
	var rep := MarketReport.new(st, view, OWNER)
	var seen := {}
	var oldest := 0.0
	var at_once := 0
	var usec: Array[int] = []
	var frames := 60 * 600
	for i in frames:
		st.world_time += 1.0 / 60.0
		var t0 := Time.get_ticks_usec()
		rep.tick()
		usec.append(Time.get_ticks_usec() - t0)
		at_once = maxi(at_once, _written(st, seen))
		if i >= 600 and i % 60 == 0:
			for sid in all:
				var age := view.age_of(OWNER, sid)
				oldest = maxf(oldest, age if age >= 0.0 else 1e9)
	usec.sort()
	var p50 := usec[frames / 2]
	var p99 := usec[frames * 99 / 100]
	var p999 := usec[frames * 999 / 1000]
	print("report: %d trading stations in reach, oldest %.0f s, call us p50 %d p99 %d p99.9 %d max %d" % [
			all.size(), oldest, p50, p99, p999, usec[-1]])
	_check("nothing in reach is older than 120 s", oldest <= 120.0, "%.0f s" % oldest)
	_check("still one station a call", at_once == 1, "%d" % at_once)
	_check("a call stays under half a millisecond", p99 <= 500, "p99 %d us" % p99)
	# An absence: everything is stale at once and comes back within seconds.
	st.world_time += 7200.0
	for _i in 600:
		rep.tick()
	oldest = 0.0
	for sid in all:
		oldest = maxf(oldest, view.age_of(OWNER, sid))
	_check("after an absence it is all fresh again", oldest <= 1.0, "%.0f s" % oldest)
	# Taken down: the array's systems grow old, what he knows stays.
	st.works.clear()
	var known := st.price_seen.size()
	st.world_time += 1000.0
	for _i in 1200:
		rep.tick()
	var probe := far[0] as String
	_check("taken down, it looks no more; what came in stays", view.age_of(OWNER, probe) >= 999.0 and st.price_seen.size() >= known,
			"%.0f s" % view.age_of(OWNER, probe))


func _map_checks() -> void:
	var st := GameState.new_game(1)
	# The fullest reach: the most contacts at once.
	var at := -1
	var best := 0
	for info in st.galaxy.systems:
		st.works.clear()
		_raise(st, info.id)
		var n := DeepArray.contacts(st, null).size()
		if n > best:
			best = n
			at = info.id
	st.works.clear()
	var map := GalaxyMap.new()
	root.add_child(map)
	map.state = st
	map.open()
	_check("map: no array, no marks", map.array_marks().is_empty())
	_raise(st, at)
	var unvisited := -1
	for c in DeepArray.contacts(st, null):
		var info := st.galaxy.get_system(c["system"] as int)
		if not st.visited.has(info.id) and c["kind"] == "wreck":
			unvisited = info.id
	_check("map: there is an unvisited system with a wreck in reach", unvisited >= 0)
	var visited := st.visited.duplicate()
	map.close()
	st.works.clear()
	map.open()
	var before := "\n".join(map.system_lines(unvisited))
	_raise(st, at)
	map.open_array_check()
	var lines := "\n".join(map.system_lines(unvisited))
	var shown := map.shown_systems()
	var reach := DeepArray.reach(st)
	_check("map: built while it is open, the whole reach shows", reach.keys().all(func(id: int) -> bool: return shown.has(id)))
	_check("map: but none of it counts as visited", st.visited == visited)
	_check("map: an unvisited system in reach names its stations and what the array sees",
			before.contains("unknown (not visited)") and not before.contains("Array:"), before)
	_check("map: ... with the array", lines.contains("Stations: ") and not lines.contains("unknown (not visited)") \
			and lines.contains("Array: ") and (lines.contains("Array: Wreck") or lines.contains("Array: Unknown signal")), lines.replace("\n", " | "))
	var marks := map.array_marks()
	var keys := {}
	for c in DeepArray.contacts(st, null):
		keys["%d %s" % [c["system"], c["kind"]]] = true
	_check("map: one mark a system and kind", marks.size() == keys.size() and marks.all(
			func(m: Dictionary) -> bool: return keys.has("%d %s" % [m["sys"], m["kind"]])), "%d / %d" % [marks.size(), keys.size()])
	var touching := 0
	for i in marks.size():
		for j in range(i + 1, marks.size()):
			if (marks[i]["at"] as Vector2).distance_to(marks[j]["at"] as Vector2) < GalaxyMap.MARK_PX - 1.0:
				touching += 1
	print("map: %d contacts, %d marks, %d touching at the home scale" % [best, marks.size(), touching])
	_check("map: the marks stand clear of each other", touching == 0, "%d" % touching)
	var rects := map.name_rects()
	_check("map: captains and outposts keep their labels off the marks", marks.all(func(m: Dictionary) -> bool:
		return rects.any(func(r: Rect2) -> bool: return r.has_point(m["at"] as Vector2))))
	var t0 := Time.get_ticks_usec()
	for _i in 100:
		DeepArray.contacts(st, null)
	print("map: contacts %d us a call" % ((Time.get_ticks_usec() - t0) / 100))
	# A warned raid: the arrow and its line say it while the Fronts overlay is on, the array's line with it off.
	var from := at
	var above := -1
	for sys: int in reach:
		if st.galaxy.get_system(sys).pos.y > st.galaxy.get_system(from).pos.y:
			above = sys
	var ev := SimEvent.new()
	ev.id = 9000
	ev.kind = SimEvent.Kind.PIRATE_RAID
	ev.phase = SimEvent.Phase.WARNED
	ev.attacker = "pirates"
	ev.from_system = from
	ev.target = above
	ev.t_start = st.world_time + 100.0
	st.sim.events.clear()
	st.sim.events.append(ev)
	map.open_array_check()
	map.close()
	map.open()
	var said := "\n".join(map.system_lines(above))
	_check("map: a raid is said once", said.count("Pirates raid") == 1, said.replace("\n", " | "))
	var dot := GalaxyMap.to_screen(st.galaxy.get_system(above).pos, map.view)
	var row := map.array_marks().filter(func(m: Dictionary) -> bool: return m["sys"] == above)
	_check("map: its marks keep clear of an arrow from above", not row.is_empty() and row.all(
			func(m: Dictionary) -> bool: return (m["at"] as Vector2).y > dot.y), str(row))
	map.set_fronts(false)
	said = "\n".join(map.system_lines(above))
	row = map.array_marks().filter(func(m: Dictionary) -> bool: return m["sys"] == above)
	_check("map: without the overlay the array says it", said.count("Pirates raid") == 1 and said.contains("Array: Pirates raid") \
			and row.all(func(m: Dictionary) -> bool: return (m["at"] as Vector2).y < dot.y), said.replace("\n", " | "))
	map.set_fronts(true)
	st.works.clear()
	map.open_array_check()
	_check("map: taken down, marks and lines go", map.array_marks().is_empty() and not "\n".join(map.system_lines(unvisited)).contains("Array:"))
	map.close()
