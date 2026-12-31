extends SceneTree
## A gate of his own (docs/plan-sandbox-6-works.md, lane E3): the lane of two finished gate works, asked for through
## `Galaxy.lanes_for` and never an entry of `Galaxy.links`; the route, the price reach and the market report that use it.

var _failed := 0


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


func _run() -> void:
	_lanes()
	_services()
	print("own gate: %d failed" % _failed)
	quit(1 if _failed > 0 else 0)


## The system `hops` lanes from home (every lane counted), the lowest id.
static func _away(g: Galaxy, hops: int) -> int:
	var near := GalaxyMap.hops_from(g, g.home_id, hops)
	var best := -1
	for id: int in near:
		if near[id] == hops and (best < 0 or id < best):
			best = id
	return best


## The two ends of a gate between home and `far`, both at `stage`.
static func _ends(state: GameState, far: int, stage := GreatWorks.STAGES) -> void:
	var home := state.galaxy.home_id
	var n := state.work_seq + 1
	var ids := ["w%d" % n, "w%d" % (n + 1)]
	state.work_seq += 2
	for k in 2:
		var rec := {"id": ids[k], "kind": "gate", "system": home if k == 0 else far, "pos": [0.0, 1600.0, 2500.0], "yaw": 0.3,
				"stage": stage, "goods": {}, "weld": 0, "t": 0, "to": ids[1 - k], "done": 0, "price": 1.0}
		if k == 0:
			rec["far"] = "home"
		state.works.append(rec)


func _lanes() -> void:
	var state := GameState.new_game(1)
	var gal := state.galaxy
	var home := gal.home_id
	var far := _away(gal, 4)
	var print0 := gal.fingerprint()
	var count := gal.links.size()
	_check("a system four gates away", far >= 0)
	_check("no lanes of his without works", Galaxy.own_lanes(state).is_empty() and Galaxy.own_lanes(null).is_empty())
	_check("lanes_for without a gate is links_of", gal.lanes_for(home, state) == gal.links_of(home))
	_ends(state, far, GreatWorks.STAGES - 1)
	_check("unfinished ends make no lane", Galaxy.own_lanes(state).is_empty())
	state.works[0]["stage"] = GreatWorks.STAGES
	_check("one finished end makes no lane", Galaxy.own_lanes(state).is_empty())
	state.works[1]["stage"] = GreatWorks.STAGES
	var own := Galaxy.own_lanes(state)
	_check("both finished: one lane", own.size() == 1)
	if own.size() != 1:
		return
	var l := own[0]
	_check("its id is 900 plus the first end's number", l["id"] == 901, str(l["id"]))
	_check("its ends, open, of nobody", l["a"] == home and l["b"] == far and l["state"] == Galaxy.Lane.OPEN and l["faction"] == ""
			and l["rep"] == 0 and l["own"] == true, str(l))
	_check("open without creative or standing", gal.lane_open(l, state))
	for sys: int in [home, far]:
		var ways := gal.lanes_for(sys, state)
		_check("lanes_for %d has it after the galaxy's" % sys, ways.size() == gal.links_of(sys).size() + 1 and ways[-1] == l)
	_check("lanes_for another system has not", gal.lanes_for(gal.other_end(gal.links_of(home)[0], home), state)
			== gal.links_of(gal.other_end(gal.links_of(home)[0], home)))
	_check("none without a state", gal.lanes_for(home, null) == gal.links_of(home))
	_check("lane by id: his", gal.lane(901, state) == l)
	_check("lane by id: the galaxy's", gal.lane(3, state) == gal.links[3])
	_check("lane by id: none", gal.lane(950, state).is_empty() and gal.lane(-1, state).is_empty()
			and gal.lane(901, null).is_empty())
	_check("the galaxy is untouched", gal.links.size() == count and gal.fingerprint() == print0)

	var way := gal.route(home, far, state)
	_check("the route takes his lane", way == PackedInt32Array([home, far]), str(way))
	_check("and back", gal.route(far, home, state) == PackedInt32Array([far, home]))
	_check("a route without a state does not", gal.route(home, far, null).size() != 2)
	_check("price reach counts one gate", PriceBook.reach(state, home).get(far, -1) == 1)
	_check("market report covers the other side", MarketReport.covered(state, 1).has(far))
	var plan := GalaxyMap.plan(gal, state, home, far)
	_check("the map's plan: one gate, open, the straight distance", plan["open"] == true and plan["hops"] == 1
			and plan["links"] == [901] and is_equal_approx(plan["ly"] as float, gal.distance_ly(home, far)), str(plan))

	var loaded := GameState.from_dict(JSON.parse_string(JSON.stringify(state.to_dict())) as Dictionary)
	_check("the lane survives a save", loaded != null and Galaxy.own_lanes(loaded) == own, str(Galaxy.own_lanes(loaded)))

	var map := GalaxyMap.new()
	map.state = state
	map.selected = far
	map._ensure_plan()
	_check("an open map plans through his lane", map._plan.get("links", []) == [901], str(map._plan))
	var known := map._book_signature()
	state.works.remove_at(1)
	map._ensure_plan()
	_check("and plans anew when an end is gone", map._plan.get("links", [901]) != [901], str(map._plan))
	_check("and reads the known prices anew", map._book_signature() != known)
	map.free()
	_check("an end taken down: the lane is gone", Galaxy.own_lanes(state).is_empty() and gal.lane(901, state).is_empty()
			and gal.route(home, far, state).size() != 2)
	state.works.clear()
	state.works.append({"id": "w9", "kind": "gate", "far": "home", "to": "w77", "stage": GreatWorks.STAGES, "system": home})
	state.works.append({"kind": "gate"})
	state.works.append({})
	_check("damaged records fall back quietly", Galaxy.own_lanes(state).is_empty())


## The hangar service and a captain over his lane, and what becomes of both when an end is taken down under way.
func _services() -> void:
	var state := GameState.new_game(1)
	var gal := state.galaxy
	var home := gal.home_id
	# A dock four gates out.
	var near := GalaxyMap.hops_from(gal, home, 4)
	var far := -1
	var dock := ""
	for id: int in near:
		if near[id] != 4 or (far >= 0 and id > far):
			continue
		for e in SystemContent.describe(gal.get_system(id), gal).stations:
			if (e["kind"] as int) != NpcStation.Kind.WRECK and Trade.refusal(state, e) == "":
				far = id
				dock = e["id"] as String
				break
	_check("a dock four gates away", far >= 0)
	for id: int in near:
		state.visit(id)
	state.credits = 100000
	var long := Hangar.tow_quote(state, home, far)
	_ends(state, far)
	var short := Hangar.tow_quote(state, home, far)
	_check("hangar: one gate over his lane", short["gates"] == 1 and short["seconds"] == Hangar.BRING_S_PER_GATE
			and (long["gates"] as int) >= 4 and (long["cr"] as int) == state.price((long["gates"] as int) * Hangar.BRING_CR_PER_GATE),
			"%s %s" % [long, short])

	var rec := HullMarket._make(HullMarket._player_class("freighter"), "cranefolk", 3, false)[0] as Dictionary
	var ship := Hangar.store(state, HullMarket._snapshot(rec, FactionKits.PLAYER), "", home, "home", FactionKits.PLAYER)
	state.captain_seq += 1
	var cid := state.captain_seq
	state.captains.append(Captains.make(cid, "Test", 2, 1, "home"))
	_check("setup: a captain with a freighter", Captains.assign(state, cid, ship) == "")
	var why := Hangar.bring(state, ship, far, dock)
	var entry := Hangar.find(state, ship)
	_check("hangar: a ship brought over it", why == "" and entry["state"] == Hangar.TRANSIT, why)
	state.works.clear()   # both ends taken down with the ship under way
	state.world_time += Hangar.BRING_S_PER_GATE + 1.0
	Hangar.tick(state)
	_check("hangar: it arrives all the same", entry["state"] == Hangar.HERE and entry["station"] == dock
			and entry["system"] == far and state.hangar.size() == 1, str(entry["state"]))

	_ends(state, far)
	var station := Station.new()
	var c := Captains.find(state, cid)
	_check("captain: called home from there", Captains.recall(state, cid) == "")
	var t := 0.0
	while (c["leg"] as Dictionary).is_empty() and t < 600.0:
		t += 10.0
		state.world_time += 10.0
		Captains.tick(state, station)
	var route := (c["leg"] as Dictionary).get("route", []) as Array
	_check("captain: one hop over his lane", route == [far, home], str(route))
	state.works.clear()
	t = 0.0
	while t < 7200.0:
		t += 10.0
		state.world_time += 10.0
		Captains.tick(state, station)
	_check("captain: the leg under way goes through, ship and captain are home", c["at"] == "home" and c["ship"] == ship
			and entry["state"] == Hangar.HERE and state.captains.size() == 1 and state.hangar.size() == 1,
			"%s %s %s" % [c["at"], c["ship"], entry["state"]])

	# A way that uses his lane further on: gone before the captain gets there, the way goes on over the others.
	_ends(state, far)
	c["at"] = dock
	entry["system"] = far
	entry["station"] = dock
	entry["state"] = Hangar.OUT
	var beyond := -1
	for l in gal.links_of(home):
		if gal.lane_open(l, state) and gal.route(far, gal.other_end(l, home), state).size() == 3:
			beyond = gal.other_end(l, home)
	var ctx := CaptainRuns.Ctx.new(state, station)
	CaptainRuns._new_run(c, state.world_time, CaptainRuns.HOME)
	CaptainRuns.fly(ctx, c, state.world_time, "", beyond, "home")
	c["leg"]["hop"] = 0
	_check("captain: two hops, his lane first", (c["leg"] as Dictionary)["route"] == [far, home, beyond], str(c["leg"]))
	state.works.clear()
	CaptainRuns._hop_end(ctx, c, state.world_time)
	var anew := (c["leg"] as Dictionary).get("route", []) as Array
	_check("captain: without it the way is planned anew over real lanes", anew.size() > 3 and anew[0] == far and anew[-1] == beyond
			and CaptainRuns._has_lane(state, anew[0] as int, anew[1] as int) and entry["system"] == anew[1], str(anew))
	station.free()
