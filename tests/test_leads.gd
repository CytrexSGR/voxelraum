extends SceneTree
## Leads (docs/plan-sandbox-10-leads.md, T1): every kind appears when its thing is there and goes when it is done or
## unknown, nothing is said about a system he does not know, the pay of a run is what Trade pays, gathering leaves the
## simulation alone and stays in its budget, and `go` leads there.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_leads.gd
## With `-- list` it also prints the first twelve rows of three states (new game, mid game, rich).

const STEP_US := 800
const TimingCalib := preload("res://tests/timing_calib.gd")
const MAX_STEP_US := 1300   # one offer of a contract giver is one piece
const MAX_STEPS := 60
## With many givers known one step may be a single job offer of the board that takes longer (a haul reads the trade posts
## around its giver in one piece).
const MAX_OFFER_STEP_US := 2500

var _failed := 0
var _ran := false
var _t0 := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_t0 = Time.get_ticks_msec()
	_run.call_deferred()


func _run() -> void:
	var m := await _boot(GameState.new_game(1))
	_test_new_game(m)
	_test_mine(m)
	_test_goods(m)
	_test_work_time(m)
	_test_way_there(m)
	await _test_mine_pirates(m)
	_test_boards(m)
	_test_words(m)
	_test_trade(m)
	_test_missions(m)
	_test_sites_and_works(m)
	_test_fights(m)
	_test_finds(m)
	_test_captains_and_firsts(m)
	_test_shown(m)
	_test_off(m)
	await _test_go(m)
	await _test_states(m)
	_ran = true
	print("time ", (Time.get_ticks_msec() - _t0) / 1000, " s")
	print("failed: ", _failed)
	quit(1 if _failed > 0 or not _ran else 0)


# --- helpers ---------------------------------------------------------------------------------------

func _boot(state: GameState) -> Main:
	StartScreen.shown = true
	Main.boot_state = state
	SaveGame.dir_override = OS.get_user_data_dir() + "/test_leads"
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	for i in 8:
		await physics_frame
	return m


static func _copy(state: GameState) -> GameState:
	return GameState.from_dict(JSON.parse_string(JSON.stringify(state.to_dict())) as Dictionary)


## Swaps the state of the booted game for a copy, so one part leaves nothing for the next.
func _with(m: Main, state: GameState) -> void:
	m.state = state
	m.missions.bind(state, m.events)


func _rows(m: Main, kind: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for r in Leads.now(m):
		if r["kind"] == kind:
			out.append(r)
	return out


func _find(rows: Array[Dictionary], key: String) -> Dictionary:
	for r in rows:
		if r["key"] == key:
			return r
	return {}


## Step times in us of one gathering with the budget of the page, and the rows.
func _timed(m: Main) -> Dictionary:
	var times := PackedInt32Array()
	var g := Leads.start(m)
	while true:
		var t0 := Time.get_ticks_usec()
		var done := g.step(STEP_US)
		times.append(Time.get_ticks_usec() - t0)
		if done or times.size() > 1000:
			break
	return {"times": times, "rows": g.rows}


## The quietest of three gatherings: the machine runs other things. Limits grow with its load as everywhere in the tests.
func _budget(m: Main, label: String, max_step := MAX_STEP_US) -> void:
	var worst := 1 << 30
	var steps := 1 << 30
	var sum := 1 << 30
	var rows := 0
	for i in 3:
		var got := _timed(m)
		var times := got["times"] as PackedInt32Array
		var top := 0
		var all := 0
		for t in times:
			top = maxi(top, t)
			all += t
		worst = mini(worst, top)
		steps = mini(steps, times.size())
		sum = mini(sum, all)
		rows = (got["rows"] as Array).size()
	var f := TimingCalib.factor()
	print("steps %s: %d, worst %d us, total %d us, rows %d, machine factor %.2f" % [label, steps, worst, sum, rows, f])
	_check("budget %s: no step above %d us" % [label, max_step], worst <= max_step * f, "%d us" % worst)
	_check("budget %s: within %d frames" % [label, MAX_STEPS], steps <= MAX_STEPS * f, "%d steps" % steps)


func _prints(state: GameState) -> Array:
	return [state.sim.fingerprint(), state.sim.econ.fingerprint(), state.galaxy.fingerprint()]


## Systems he can know something about, by everything the maps show.
func _known(state: GameState) -> Dictionary:
	var out := {state.galaxy.home_id: true, state.current_system: true}
	for s in state.visited:
		out[s] = true
	for s in GalaxyMap.known_systems(state):
		out[s] = true
	for sid: String in state.price_seen:
		out[Trade.system_of(sid)] = true
	out.merge(SiteInfo.marks(state))
	out.merge(DeepArray.reach(state))
	for w in Warlords.list(state):
		var seen := Warlords.last_seen(state, w["slot"] as int)
		if not seen.is_empty():
			out[int(seen["system"] as float)] = true
	out.merge(Signals.known(state))
	return out


## "" when no row names a system outside `known`, by id or by name.
func _leaks(state: GameState, rows: Array[Dictionary], known: Dictionary) -> String:
	for r in rows:
		var sys := r["system"] as int
		if sys >= 0 and not known.has(sys):
			return "%s is in unknown system %d" % [r["key"], sys]
		var text := " ".join(PackedStringArray([str(r.get("title", "")), str(r.get("todo", "")), str(r.get("place", "")),
				str(r.get("pay_text", "")), str(r.get("missing", "")), str(r.get("why", "")), str(r.get("cost_text", ""))]))
		# A job's title is the board's own words: what an outpost he knows offers, he knows with it.
		if r.get("kind", "") == "contract":
			text = text.replace(r["title"] as String, "")
		for s in state.galaxy.systems:
			if known.has(s.id) or not text.contains(s.name):
				continue
			var inside := false
			for id: int in known:
				inside = inside or (id >= 0 and state.galaxy.get_system(id).name.contains(s.name))
			if not inside:
				return "%s names %s" % [r["key"], s.name]
	return ""


## Price records of every station within `gates` of home, as a visit would leave them.
func _see_prices(m: Main, gates: int) -> void:
	var view := EconView.of(m)
	var near := PriceBook.reach(m.state, m.state.galaxy.home_id, gates)
	for sys: int in near:
		view.note_system("local", sys)


## An hour of the economy: goods have moved and shelves differ.
func _age(state: GameState, seconds: float) -> void:
	var tick := Tuning.g().sim_tick_s
	var until := state.world_time + seconds
	while state.world_time + tick <= until:
		state.world_time += tick
		state.sim.advance(state.world_time, {"home_defence": SimBench.home_defence(5, false), "home_external": false, "player_system": -1,
				"rep": {}, "pirate_level": 0})
		state.sim.econ_tick({"now": state.world_time + 0.5 * tick, "home_offers": {}})


# --- parts -----------------------------------------------------------------------------------------

## True when the home station does not unload a ship that mines `rock`.
func _clear_of_dock(m: Main, rock: VoxelBody) -> bool:
	return rock.com_world().distance_to(m.station.com_world()) > m.station.dock_range(m.player) + 45.0


## The row `Leads` makes of a job offer of the first outpost on the price records or the map.
func _offer_row(m: Main, offer: Dictionary) -> Dictionary:
	var g := Leads.Gather.new()
	g.ctx = Leads._context(m)
	for s in m.state.galaxy.systems:
		for e in DeepArray.stations(m.state, s.id):
			if s.id == m.state.current_system or (e["kind"] as int) != NpcStation.Kind.OUTPOST or not (g.ctx.here as Dictionary).has(s.id):
				continue
			var full := {"uid": "t:1", "kind": "", "title": "Job", "reward_cr": 1400, "system": s.id}
			full.merge(offer, true)
			Leads._contract_row(g, e, full)
			return g.rows[0]
	return {}


## What he has to buy for a job comes off its pay.
func _test_goods(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	st.credits = 100_000
	var price := Economy.BASE_PRICE[Economy.STEEL] as float
	var dear := ceilf(2420.0 / price)
	var cheap := floorf(700.0 / price)
	var row := _offer_row(m, {"kind": "repair_gate", "spec": {"cost": {Economy.STEEL: dear}}})
	_check("goods: an offer whose goods cost more than it pays says so", str(row.get("missing", "")).contains("costs more than it pays")
			and (row.get("score", 1.0) as float) <= 0.0, str(row))
	var free := _offer_row(m, {"kind": "repair_gate"})
	row = _offer_row(m, {"kind": "repair_gate", "spec": {"cost": {Economy.STEEL: cheap}}})
	_check("goods: the cost comes off what the offer is worth", row["missing"] == "" and (row["score"] as float) < 0.8 * (free["score"] as float)
			and (row["todo"] as String).contains("cost about"), str([row, free]))
	m.player.put_goods(Economy.STEEL, minf(cheap, m.player.goods_room()))
	var have := _offer_row(m, {"kind": "repair_gate", "spec": {"cost": {Economy.STEEL: cheap}}})
	_check("goods: what he holds costs nothing", (have["score"] as float) > (row["score"] as float), str([have["score"], row["score"]]))
	m.player.goods.clear()
	st.credits = 0
	row = _offer_row(m, {"kind": "repair_gate", "spec": {"cost": {Economy.STEEL: cheap}}})
	_check("goods: an offer he cannot buy for says so", str(row["missing"]).begins_with("you need about"), str(row))
	st.credits = 100_000
	var link := st.galaxy.lanes_for(st.current_system, st)[0]
	st.missions.append({"id": 77, "kind": "repair_gate", "title": "Repair gate", "link": link["id"], "system": st.galaxy.other_end(link, st.current_system),
			"spec": {"cost": {Economy.STEEL: dear}}, "reward_cr": 1400})
	var mine := _find(_rows(m, "mission"), "mission:77")
	_check("goods: a taken repair says what it loses", str(mine.get("missing", "")).contains("costs more than it pays"), str(mine))
	(st.missions.back() as Dictionary)["given"] = {Economy.STEEL: dear}
	mine = _find(_rows(m, "mission"), "mission:77")
	_check("goods: handed in already, nothing to buy", mine["missing"] == "" and not (mine["todo"] as String).contains("cost about"), str(mine))
	var nav := mine["nav"] as Dictionary
	_check("goods: a taken repair has the gate for Go", nav["type"] == "gate" and mine["system"] == st.current_system, str(mine))
	m.nav.clear()
	var said := Leads.go(m, mine)
	_check("goods: go sets a course to the gate, not through it", m.nav.is_set() and m.nav.kind == MapMath.K_NAV and said.contains("Course")
			and Helm.of(m).goal().get("cmd", "") == "fly_to", "%s %s" % [said, Helm.of(m).goal()])
	m.nav.clear()
	_with(m, home)


## Scan and showcase jobs take time of their own, and a showcase says what his home station still lacks.
func _test_work_time(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	var plain := _offer_row(m, {"kind": "ship_order"})
	var scan := _offer_row(m, {"kind": "scan", "units": 3.0})
	_check("time: every wreck to scan takes its own", (scan["minutes"] as float) >= (plain["minutes"] as float) + 6.0, str([plain["minutes"], scan["minutes"]]))
	var have := Beauty.score(m.station.grid)
	var more := _offer_row(m, {"kind": "showcase", "score": have + 50})
	_check("time: a showcase he has not built says what it needs", str(more["missing"]) == "your home station has beauty %d, needs %d" % [have, have + 50]
			and (more["minutes"] as float) < 0.0, str(more))
	var done := _offer_row(m, {"kind": "showcase", "score": have})
	_check("time: one he has can be done now", done["missing"] == "" and (done["minutes"] as float) > 0.0, str(done))
	var wrecked := _system_with(st, NpcStation.Kind.WRECK, 6)
	st.visit(wrecked)
	st.missions.append({"id": 78, "kind": "scan", "title": "Scan", "units": 2.0, "progress": 0.0, "reward_cr": 500})
	var mine := _find(_rows(m, "mission"), "mission:78")
	var nav := mine["nav"] as Dictionary
	var known := _known(st)
	_check("time: a taken scan goes to a wreck he knows of", nav["type"] == "station" and known.has(mine["system"])
			and not st.scanned.has(nav["id"]) and (mine["minutes"] as float) >= 4.0, str(mine))
	_with(m, home)


## The way there: minutes as they fly, and "Go" only where it has something to set.
func _test_way_there(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	# Measured with "Fly there": 3.3 to 4.2 minutes for three gates and docking.
	var three := Leads._minutes(3)
	_check("way: three gates in the measured time, with a little to spare", three >= 4.0 and three <= 4.6, "%.2f" % three)
	st.captains.append(Captains.make(1, "Vera Okonjo", 0, 0, "home"))
	st.current_system = st.galaxy.home_id
	var hand := _find(_rows(m, "captain"), "captain:1")
	_check("way: a captain at home has the home station for Go", (hand["nav"] as Dictionary)["id"] == "home", str(hand))
	var script := load("res://src/trade/leads.gd") as GDScript
	var nowhere := {"system": st.current_system, "nav": Leads.NO_NAV}
	_check("way: no Go where there is nothing to set", script.call("can_go", st.current_system, nowhere) == false
			and script.call("can_go", st.current_system, hand) == true and script.call("can_go", st.current_system + 1, nowhere) == true)
	_with(m, home)


## In a system pirates roam, digging is dangerous and stands further down.
func _test_mine_pirates(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	var near := PriceBook.reach(st, st.current_system)
	var belt := -1
	for s in st.galaxy.systems:
		if s.ring == 2 and s.type == SystemInfo.Type.MINING_BELT and near.has(s.id):
			belt = s.id
			break
	_check("pirates: jumped to a mining belt", belt >= 0 and await _jump(m, belt), str(belt))
	_see_prices(m, 4)
	var rows := _rows(m, "mine")
	_check("pirates: a mining lead there", rows.size() == 1, str(rows))
	if rows.size() == 1:
		var row := rows[0]
		_check("pirates: it is dangerous and says so", (row["danger"] as int) >= 1 and (row["todo"] as String).contains("Pirates roam"), str(row))
		_check("pirates: and counts a fraction", (row["score"] as float) <= 0.25 * (row["pay"] as int) / (row["minutes"] as float),
				"score %.0f, pay %d, %.1f min" % [row["score"], row["pay"], row["minutes"]])
	_check("pirates: flew home", await _jump(m, st.galaxy.home_id))
	_with(m, home)

func _test_new_game(m: Main) -> void:
	var state := m.state
	var before := _prints(state)
	var rows := Leads.now(m)
	var firsts := Leads.firsts(m)
	var known := _known(state)
	_check("new game: something to do", rows.size() > 0, "no rows")
	_check("new game: rows stay with what he knows", _leaks(state, rows, known) == "", _leaks(state, rows, known))
	_check("new game: firsts stay with what he knows", _leaks(state, firsts, known) == "", _leaks(state, firsts, known))
	_check("new game: three things not tried", firsts.size() == 3, str(firsts.size()))
	var strict := {state.galaxy.home_id: true}
	strict.merge(SiteInfo.marks(state))
	for sid: String in state.price_seen:
		strict[Trade.system_of(sid)] = true
	strict.merge(GalaxyMap.hops_from(state.galaxy, state.galaxy.home_id, 0))
	for id in GalaxyMap.known_systems(state):
		strict[id] = true
	_check("new game: only home and what the map shows", _leaks(state, rows, strict) == "", _leaks(state, rows, strict))
	var fields := ["key", "kind", "group", "title", "todo", "system", "gates", "place", "pay", "pay_text", "minutes", "danger", "missing",
			"score", "nav"]
	var bad := ""
	for r in rows:
		for f: String in fields:
			if not r.has(f):
				bad = "%s lacks %s" % [r.get("key", "?"), f]
		if bad == "" and ((r["title"] as String) == "" or (r["todo"] as String) == "" or not Leads.GROUPS.has(r["group"])):
			bad = "%s has no words or no group" % r["key"]
		for t: String in [r["title"], r["todo"], r["pay_text"]]:
			if t.contains(char(0x2014)) or t.begins_with("A ") or t.contains(". A "):
				bad = "%s: %s" % [r["key"], t]
	_check("new game: rows are whole and in the house words", bad == "", bad)
	_check("new game: simulation untouched", _prints(state) == before, str([before, _prints(state)]))
	_budget(m, "new game")


## Mining the rocks here: the income of a new game, from what his lasers dig and his ore hold takes.
func _test_mine(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	st.price_seen.clear()
	var blind := _rows(m, "mine")
	_check("mine: listed without any price", blind.size() == 1 and (blind[0]["pay"] as int) == -1 and (blind[0]["missing"] as String) == ""
			and (blind[0]["todo"] as String).contains("trade post"), str(blind))
	_check("mine: on top for a new game", not Leads.shown(Leads.now(m), "All").is_empty() and (Leads.shown(Leads.now(m), "All")[0]["kind"] as String) == "mine",
			str(Leads.shown(Leads.now(m), "All", 3)))
	_see_prices(m, 2)
	var rows := _rows(m, "mine")
	var row := {} if rows.is_empty() else rows[0]
	_check("mine: one row, can be done now", rows.size() == 1 and (row["group"] as String) == "Trade" and (row["missing"] as String) == "" and (row["pay"] as int) > 0
			and (row["system"] as int) == st.current_system, str(rows))
	if not row.is_empty():
		var item := (row["key"] as String).trim_prefix("mine:")
		var rate := 0.0
		for k in mini(m.player.lasers_local.size(), m.player.max_lasers()):
			rate += m.player.laser_mod(k, true).mult("mining") * (CaptainRuns.ORE_PER_LASER_MIN[item] as float) / 60.0
		var block := Economy.ORE_ITEM.find_key(item) as int
		var there := 0
		var most := 0
		for rock: Variant in m.system.rocks:
			var v := rock as VoxelBody
			if _clear_of_dock(m, v):
				there += v.grid.count_of(block)
				most = maxi(most, v.grid.count_of(block))
		var nav := row["nav"] as Dictionary
		var units := nav.get("units", 0.0) as float
		var at := instance_from_id((nav["id"] as String).to_int()) as VoxelBody
		_check("mine: the rock is one no own station unloads at", at != null and _clear_of_dock(m, at),
				"%.0f m from the station" % (at.com_world().distance_to(m.station.com_world()) if at != null else -1.0))
		_check("mine: the richest such rock", at != null and at.grid.count_of(block) == most, "%d of %d" % [at.grid.count_of(block) if at != null else -1, most])
		_check("mine: as much as hold and those rocks give", units > 0.0 and units <= m.player.ore_room() and units <= there
				and units >= 0.85 * minf(m.player.ore_room(), there) and (row["todo"] as String).contains("%d %s" % [roundi(units), Economy.item_name(item)]),
				"%.0f, room %.0f, %d in the rocks, %s" % [units, m.player.ore_room(), there, row["todo"]])
		# Twice a captain's pace is more than the autopilot reaches.
		_check("mine: the digging is in the time", (row["minutes"] as float) >= units / (rate * 2.0) / 60.0 + PriceBook.RUN_BASE_S / 60.0,
				"%.1f min for %.0f at %.1f a second" % [row["minutes"], units, rate])
		_check("mine: a sale away from here is said where the place stands", (row["place"] as String).contains("gate") == (row["todo"] as String).contains("Trade post"),
				"%s | %s" % [row["place"], row["todo"]])
		m.nav.clear()
		m.player.mode = Ship.Mode.COMBAT
		var said := Leads.go(m, row)
		var order := Helm.of(m).goal()
		_check("mine: go and fly there dig that ore, in any mode", said.contains("mines") and order.get("cmd", "") == "mine"
				and (order.get("args", {}) as Dictionary).get("ore", "") == item, "%s %s" % [said, order])
		_check("mine: it will say where to sell", str(order.get("after", "")).begins_with("Sell it at "), str(order))
		var res := Helm.of(m).fly_there()
		_check("mine: the order keeps only that ore", res.ok and str(m.player.get("only_ore")) == str(block), "%s %s" % [res.reason, m.player.get("only_ore")])
		Helm.of(m).stop()
		_check("mine: taking over ends that", str(m.player.get("only_ore")) == "0", str(m.player.get("only_ore")))
		m.nav.clear()
		m.nav.set_node(MapMath.K_FIELD, "rock:x", at, "Asteroid", st.current_system)
		_check("mine: another target drops the errand", str(m.nav.get("ore")) == "", str(m.nav.get("ore")))
		m.nav.clear()
		var sold := false
		for sid: String in st.price_seen:
			sold = sold or (row["todo"] as String).contains(Trade.station_title(st, Trade.entry_of(st, sid)))
		_check("mine: says where it sells best", sold, row["todo"] as String)
	m.player.cargo[Blocks.IRON] = m.player.ore_cap
	var full := _rows(m, "mine")
	_check("mine: a full ore hold says so", full.size() == 1 and (full[0]["missing"] as String).contains("ore hold"), str(full))
	m.player.cargo.clear()
	var lasers := m.player.lasers_local.duplicate()
	m.player.lasers_local.clear()
	_check("mine: no laser, no mining", _rows(m, "mine").is_empty())
	m.player.lasers_local = lasers
	var rocks := m.system.rocks.duplicate()
	m.system.rocks.clear()
	_check("mine: no rocks here, no row", _rows(m, "mine").is_empty())
	m.system.rocks.assign(rocks)
	Tuning.g().econ_enabled = false
	_check("mine: economy off, no row", _rows(m, "mine").is_empty())
	Tuning.g().econ_enabled = true
	_with(m, home)


## Outposts the map shows but he never visited: that they have jobs, nothing about which.
func _test_boards(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	var rows := _rows(m, "board")
	var shown := GalaxyMap.known_systems(st)
	_check("boards: an outpost on the map of a new game", not rows.is_empty() and rows.size() <= Leads.BOARD_ROWS, str(rows))
	if rows.is_empty():
		_with(m, home)
		return
	var ok := true
	var said := ""
	for r in rows:
		var sys := r["system"] as int
		ok = ok and r["group"] == "Contracts" and shown.has(sys) and not st.visited.has(sys) and (r["pay"] as int) == -1 \
				and (r["title"] as String).contains("contracts") and r["missing"] == ""
		for e in DeepArray.stations(st, sys):
			if (e["kind"] as int) == NpcStation.Kind.OUTPOST:
				for offer in m.missions.offers(e["id"] as String):
					if (str(r["title"]) + str(r["todo"]) + str(r["pay_text"])).contains(offer["title"] as String):
						said = offer["title"] as String
	_check("boards: unvisited, shown by the map, no number", ok, str(rows))
	_check("boards: no offer is told", said == "", said)
	var first := rows[0]["system"] as int
	var in_first := func(r: Dictionary) -> bool: return r["system"] == first
	for e in DeepArray.stations(st, first):
		if (e["kind"] as int) == NpcStation.Kind.OUTPOST:
			st.add_rep(e["faction"] as String, -200)
	_check("boards: not where they are hostile", _rows(m, "board").filter(in_first).is_empty())
	var again := _copy(home)
	_with(m, again)
	again.visit(first)
	_check("boards: visited, the real offers instead", _rows(m, "board").filter(in_first).is_empty()
			and not _rows(m, "contract").filter(in_first).is_empty(), str(_rows(m, "contract")))
	_with(m, home)


## Words a player without any foreknowledge can read, and what cannot be done now stands below.
func _test_words(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	var all := Leads.shown(Leads.now(m), "All", 99)
	var below := false
	var order := true
	for r in all:
		if r["missing"] != "":
			below = true
		elif below:
			order = false
	_check("words: what cannot be done now stands below", below and order, str(all.map(func(r: Dictionary) -> String:
			return "%s:%s" % [r["kind"], r["missing"]])))
	var sys := _signal_system(st, 3)
	var sig := Signals.at(st, sys)
	(st.finds.get_or_add("rumours", {}) as Dictionary)[str(sys)] = sig["id"]
	var row := _find(_rows(m, "signal"), "signal:%s" % sig["id"])
	var todo := str(row.get("todo", ""))
	_check("words: a signal says how long in minutes or hours", todo.contains(" min") or todo.contains(" h"), todo)
	st.captains.append(Captains.make(1, "Vera Okonjo", 0, 0, "home"))
	var hand := _find(_rows(m, "captain"), "captain:1")
	_check("words: a captain's order, where to give it", str(hand.get("todo", "")).contains("Ships tab"), str(hand))
	_with(m, home)


func _test_trade(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	st.price_seen.clear()
	_check("trade: no records, no runs", _rows(m, "run").is_empty() and _rows(m, "sell").is_empty())
	_age(st, 3600.0)
	st.credits = 20_000
	_see_prices(m, 3)
	var view := EconView.of(m)
	var runs := _rows(m, "run")
	var want := PriceBook.runs(view, "local", st.current_system, m.player.goods_room() + m.player.goods_used(), st.credits, 6)
	_check("trade: runs are the price book's", runs.size() == want.size() and runs.size() > 0, "%d vs %d" % [runs.size(), want.size()])
	for w in want:
		var key := "run:%s:%s:%s" % [w["item"], w["buy_station"], w["sell_station"]]
		var row := _find(runs, key)
		if row.is_empty() or row["pay"] != w["profit"] or not is_equal_approx(row["minutes"] as float, w["minutes"] as float):
			_check("trade: run %s as the book has it" % key, false, str(row))
	# The first run that fits, done for real.
	var best := want[0] as Dictionary
	var item := best["item"] as String
	var units := best["units"] as float
	var t := _copy(st)
	var buy_at := Trade.entry_of(t, best["buy_station"] as String)
	var sell_at := Trade.entry_of(t, best["sell_station"] as String)
	var purse := t.credits
	var paid := Trade.buy(t, m.player, buy_at, t.galaxy.get_system(best["buy_system"] as int), item, units)
	var got := Trade.sell(t, m.player, sell_at, t.galaxy.get_system(best["sell_system"] as int), item, units)
	var real := t.credits - purse
	print("run %d %s: listed %d Cr, paid %d, got %d, really %d Cr" % [roundi(units), item, best["profit"], paid, got, real])
	# The listed pay is the price book's estimate (checked above); the stations price the load themselves (shortage, export
	# room), so the real trade only has to earn.
	_check("trade: the run listed first earns when it is done", paid > 0 and got > 0 and real > 0,
			"listed %d, real %d" % [best["profit"], real])
	m.player.goods.clear()
	# A full hold: the run is still there, and says what is missing.
	var room := m.player.goods_room()
	m.player.put_goods(Economy.STEEL, room)
	var full := _rows(m, "run")
	_check("trade: a full hold says so", not full.is_empty() and (full[0]["missing"] as String).contains("free") and (full[0]["missing"] as String).contains("hold"),
			str(full.slice(0, 1)))
	var sells := _rows(m, "sell")
	var sell := _find(sells, "sell:%s" % Economy.STEEL)
	_check("trade: goods in the hold have a place to go", not sell.is_empty() and (sell["pay"] as int) > 0, str(sells))
	m.player.goods.clear()
	_check("trade: sold goods are gone", _rows(m, "sell").is_empty())
	_see_prices(m, 99)
	st.credits = 500_000
	_budget(m, "all prices known")
	var t0 := Time.get_ticks_usec()
	var same := PriceBook.runs(EconView.of(m), "local", st.current_system, m.player.goods_room(), st.credits, 6)
	var mine := _rows(m, "run")
	print("price book alone on %d records: %d us" % [st.price_seen.size(), Time.get_ticks_usec() - t0])
	var ok := mine.size() == same.size()
	for w in same:
		var row := _find(mine, "run:%s:%s:%s" % [w["item"], w["buy_station"], w["sell_station"]])
		ok = ok and not row.is_empty() and row["pay"] == w["profit"]
	_check("trade: the same runs with all prices known", ok, "%d vs %d" % [mine.size(), same.size()])
	Tuning.g().econ_enabled = false
	_check("trade: economy off, no trade rows", _rows(m, "run").is_empty() and _rows(m, "sell").is_empty())
	Tuning.g().econ_enabled = true
	_with(m, home)


## A visited system within three gates whose outposts have work, -1 for none.
func _offer_system(m: Main) -> int:
	var near := PriceBook.reach(m.state, m.state.current_system, MissionBoard.REACH_HOPS)
	var ids: Array = near.keys()
	ids.sort()
	for sys: int in ids:
		for e in DeepArray.stations(m.state, sys):
			if (e["kind"] as int) == NpcStation.Kind.OUTPOST and not m.missions.offers(e["id"] as String).is_empty():
				return sys
	return -1


func _test_missions(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	var sys := _offer_system(m)
	_check("contracts: a system with work near home", sys >= 0)
	if sys < 0:
		_with(m, home)
		return
	if sys != st.current_system:
		_check("contracts: none from a system never seen", _rows(m, "contract").filter(
				func(r: Dictionary) -> bool: return r["system"] == sys).is_empty())
	if not st.visited.has(sys):
		st.visited.append(sys)
	var offers: Array[Dictionary] = []
	for e in DeepArray.stations(st, sys):
		if (e["kind"] as int) == NpcStation.Kind.OUTPOST:
			offers.append_array(m.missions.offers(e["id"] as String))
	var rows := _rows(m, "contract").filter(func(r: Dictionary) -> bool: return r["system"] == sys)
	_check("contracts: the offers of the board", rows.size() == offers.size(), "%d rows, %d offers" % [rows.size(), offers.size()])
	for o in offers:
		var row := _find(Leads.now(m), "contract:%s" % o["uid"])
		if row.is_empty() or (row["title"] as String) != (o["title"] as String) or ((o["reward_cr"] as int) > 0 and row["pay"] != o["reward_cr"]):
			_check("contracts: offer %s as it is" % o["uid"], false, str(row))
	var offer := offers[0]
	var why := m.missions.accept(offer)
	_check("contracts: taken", why == "", why)
	var key := "mission:%d" % (st.missions.back()["id"] as int)
	_check("contracts: a taken offer goes", _find(_rows(m, "contract"), "contract:%s" % offer["uid"]).is_empty())
	var mine := _find(_rows(m, "mission"), key)
	_check("missions: the taken one is listed", not mine.is_empty() and (mine["title"] as String) == (st.missions.back()["title"] as String), str(mine))
	_budget(m, "with a mission")
	m.missions.abandon(st.missions.back()["id"] as int)
	_check("missions: given up, gone", _rows(m, "mission").is_empty())
	_with(m, home)


func _test_sites_and_works(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	var marks := SiteInfo.marks(st)
	var rows := _rows(m, "site")
	var on_map := true
	for r in rows:
		on_map = on_map and marks.has(r["system"])
	_check("sites: those the map marks", not rows.is_empty() and on_map, "%d rows, marks %s" % [rows.size(), marks.keys()])
	if not rows.is_empty():
		var id := (rows[0]["key"] as String).trim_prefix("site:")
		var site: Dictionary = {}
		for s in FactionSites.list(st):
			if s["id"] == id:
				site = s
		var wanted := FactionSites.wanted(st, site)
		var cap := m.player.goods_room() + m.player.goods_used()
		var most := 0.0
		for item: String in wanted:
			most += (wanted[item] as float) * FactionSites.price(item)
		_check("sites: pays what fits his hold", (rows[0]["pay"] as int) > 0 and (rows[0]["pay"] as int) <= ceili(most), "%d of %.0f, hold %.0f" % [rows[0]["pay"], most, cap])
		var purse := st.credits
		st.credits = 0
		var poor := _find(_rows(m, "site"), "site:%s" % id)
		st.credits = 10_000_000
		var rich := _find(_rows(m, "site"), "site:%s" % id)
		st.credits = purse
		_check("sites: goods he cannot pay for are said", not poor.is_empty() and (poor["missing"] as String).contains("to buy the goods")
				and (rich["missing"] as String) == "" and (rich["score"] as float) > (poor["score"] as float), str([poor, rich]))
		st.add_rep(site["faction"] as String, -200)
		var refused := _find(_rows(m, "site"), "site:%s" % id)
		_check("sites: a faction that refuses him", not refused.is_empty() and (refused["missing"] as String).contains("refuse"), str(refused))
		((st.sites["slots"] as Dictionary)[str(site["slot"])] as Dictionary)["weld"] = 600
		((st.sites["slots"] as Dictionary)[str(site["slot"])] as Dictionary)["since"] = floori(st.world_time)
		_check("sites: nothing wanted while it is welded", _find(_rows(m, "site"), "site:%s" % id).is_empty())
	_check("works: none without one", _rows(m, "work").is_empty())
	st.works.append({"id": "w1", "kind": "exchange", "system": st.current_system, "pos": [3000.0, 0.0, 0.0], "yaw": 0.0, "stage": 0,
			"goods": {}, "weld": 0, "t": floori(st.world_time), "to": "", "done": 0})
	var work := _find(_rows(m, "work"), "work:w1")
	_check("works: what the stage lacks", not work.is_empty() and (work["todo"] as String).contains("Steel") and (work["pay"] as int) == -1, str(work))
	(st.works[0] as Dictionary)["stage"] = GreatWorks.STAGES
	_check("works: finished, gone", _rows(m, "work").is_empty())
	_with(m, home)


## The first system within `gates` of the current one (not itself) with a station of `kind`.
func _system_with(state: GameState, kind: int, gates := 3) -> int:
	var near := PriceBook.reach(state, state.current_system, gates)
	var ids: Array = near.keys()
	ids.sort()
	for sys: int in ids:
		if sys == state.current_system:
			continue
		for e in DeepArray.stations(state, sys):
			if (e["kind"] as int) == kind:
				return sys
	return -1


func _test_fights(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	_check("warlords: none unseen", _rows(m, "warlord").is_empty(), str(_rows(m, "warlord")))
	var w := Warlords.list(st)[0]
	var near := PriceBook.reach(st, st.current_system)
	var close := -1
	var far := -1
	for sys: int in near:
		if (near[sys] as int) == 2:
			close = sys
		if (near[sys] as int) > 5:
			far = sys
	Warlords.seen(st, w["slot"] as int, far)
	_check("warlords: not one seen more than five gates away", _rows(m, "warlord").is_empty())
	Warlords.seen(st, w["slot"] as int, close)
	var rows := _rows(m, "warlord")
	_check("warlords: a sighting", rows.size() == 1 and (rows[0]["system"] as int) == close and (rows[0]["pay"] as int) == (w["bounty"] as int), str(rows))
	_check("warlords: too much for the start ship", rows.size() == 1 and (rows[0]["danger"] as int) == 3 and (rows[0]["missing"] as String).begins_with("needs "),
			str(rows))
	var dead := st.warlords.get_or_add("dead", {}) as Dictionary
	var lives := st.warlords.get_or_add("lives", {}) as Dictionary
	dead[str(w["slot"])] = st.world_time
	lives[str(w["slot"])] = 1
	_check("warlords: beaten, gone", _rows(m, "warlord").is_empty())
	var nest := _system_with(st, NpcStation.Kind.NEST, 3)
	_check("nests: one near home", nest >= 0)
	if nest >= 0:
		var in_nest := func(r: Dictionary) -> bool: return r["system"] == nest
		_check("nests: none never visited", _rows(m, "nest").filter(in_nest).is_empty())
		st.visited.append(nest)
		var there := _rows(m, "nest").filter(in_nest)
		var yards := _rows(m, "hull").filter(in_nest)
		_check("nests: visited, listed", there.size() + yards.size() > 0, str(Leads.now(m)))
		for e in DeepArray.stations(st, nest):
			if (e["kind"] as int) == NpcStation.Kind.NEST:
				st.destroyed_npc[e["id"]] = st.world_time + 1000.0
		_check("nests: razed, gone", _rows(m, "nest").filter(in_nest).is_empty() and _rows(m, "hull").filter(in_nest).is_empty())
	_with(m, home)


## A system with a signal now, further than `beyond` gates from home.
func _signal_system(state: GameState, beyond := 0) -> int:
	var near := PriceBook.reach(state, state.galaxy.home_id)
	for s in state.galaxy.systems:
		if (near.get(s.id, 0) as int) > beyond and not Signals.at(state, s.id).is_empty():
			return s.id
	return -1


func _array(state: GameState, system: int) -> void:
	state.works.append({"id": "w9", "kind": "array", "system": system, "pos": [6000.0, 0.0, 0.0], "yaw": 0.0, "stage": GreatWorks.STAGES,
			"goods": {}, "weld": 0, "t": floori(state.world_time), "to": "", "done": floori(state.world_time)})


func _test_finds(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	var sys := _signal_system(st, 3)
	_check("signals: one far out", sys >= 0)
	var sig := Signals.at(st, sys)
	var key := "signal:%s" % sig["id"]
	_check("signals: unknown, unsaid", _find(_rows(m, "signal"), key).is_empty())
	(st.finds.get_or_add("rumours", {}) as Dictionary)[str(sys)] = sig["id"]
	var row := _find(_rows(m, "signal"), key)
	_check("signals: a bought rumour", not row.is_empty() and (row["system"] as int) == sys and (row["pay"] as int) == -1, str(row))
	var now := st.world_time
	st.world_time = (sig["until"] as float) - 10.0
	_check("signals: gone before he could be there, unsaid", _find(_rows(m, "signal"), key).is_empty())
	st.world_time = now
	(st.finds.get_or_add("done", {}) as Dictionary)[sig["id"]] = sig["until"]
	_check("signals: done, gone", _find(_rows(m, "signal"), key).is_empty())
	(st.finds["done"] as Dictionary).erase(sig["id"])
	(st.finds["rumours"] as Dictionary).erase(str(sys))
	_array(st, sys)
	_check("signals: the deep array sees it", not _find(_rows(m, "signal"), key).is_empty())
	_check("chart: nothing charted", _rows(m, "chart").is_empty())
	(st.finds.get_or_add("pieces", {}) as Dictionary)["0"] = Signals.PIECES
	var relic := Signals.relics(st)[0]
	var charted := _find(_rows(m, "chart"), "chart:relic_0")
	_check("chart: a charted place", not charted.is_empty() and (charted["system"] as int) == (relic["system"] as int)
			and not (charted["title"] as String).contains(relic["name"] as String), str(charted))
	(st.finds.get_or_add("relics", {}) as Dictionary)["0"] = 1
	_check("chart: found, gone", _rows(m, "chart").is_empty())
	# A hull adrift within the reach of the array.
	st.crates[str(sys)] = [{"hull": {"station": "x", "class": "frigate", "faction": "pirates", "seed": 3}, "until": st.world_time + 500.0}]
	var hulls := _rows(m, "hull").filter(func(r: Dictionary) -> bool: return r["system"] == sys)
	_check("hulls: one adrift", hulls.size() == 1 and (hulls[0]["title"] as String).contains("Frigate"), str(hulls))
	_budget(m, "with the array", MAX_OFFER_STEP_US)
	_check("array: rows stay within its reach and what he knows", _leaks(st, Leads.now(m), _known(st)) == "", _leaks(st, Leads.now(m), _known(st)))
	st.crates.erase(str(sys))
	_check("hulls: taken, gone", _rows(m, "hull").filter(func(r: Dictionary) -> bool: return r["system"] == sys).is_empty())
	_with(m, home)


func _test_captains_and_firsts(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	_check("captains: none", _rows(m, "captain").is_empty())
	var hand := Captains.make(1, "Vera Okonjo", 0, 0, "home")
	st.captains.append(hand)
	st.captain_seq = 1
	var row := _find(_rows(m, "captain"), "captain:1")
	_check("captains: one without an order", not row.is_empty() and (row["title"] as String).contains("Vera"), str(row))
	hand["wait"] = "Waiting for money"
	row = _find(_rows(m, "captain"), "captain:1")
	_check("captains: one who waits", not row.is_empty() and (row["todo"] as String).contains("Waiting for money"), str(row))
	hand["wait"] = ""
	hand["order"] = {"kind": "trade"}
	_check("captains: at work, gone", _rows(m, "captain").is_empty())
	st.captains.clear()
	st.captain_seq = 0
	var seen := {}
	var done := 0
	while done < 20:
		var rows := Leads.firsts(m)
		if rows.is_empty():
			break
		_check("firsts: at most three", rows.size() <= 3, str(rows.size()))
		var key := rows[0]["key"] as String
		var row0 := rows[0]
		if (row0["title"] as String) == "" or (row0["why"] as String) == "" or (row0["cost_text"] as String) == "" or (row0["place"] as String) == "":
			_check("firsts: %s is whole" % key, false, str(row0))
		seen[key] = true
		_try(st, key)
		done += 1
	_check("firsts: all nine come up and go once tried", seen.size() == 9 and Leads.firsts(m).is_empty(), str(seen.keys()))
	_with(m, home)


## Marks `key` as done, the way the game would.
func _try(state: GameState, key: String) -> void:
	match key:
		"captain":
			state.captain_seq = 1
		"ship":
			state.hangar_seq = 1
		"outpost":
			state.outpost_seq = 1
		"site":
			FactionSites.list(state)
			((state.sites["slots"] as Dictionary)["0"] as Dictionary)["his"] = 100.0
		"part":
			state.item_plans.append("any")
		"work":
			state.work_seq = 1
		"raid":
			state.raided["1"] = 0.0
		"warlord":
			(state.warlords.get_or_add("paid", {}) as Dictionary)["0"] = 1.0
		"rumour":
			(state.finds.get_or_add("sold", {}) as Dictionary)["x"] = 0


func _test_shown(m: Main) -> void:
	var rows: Array[Dictionary] = []
	for kind: String in ["run", "nest", "signal"]:
		for i in 7:
			rows.append({"key": "%s:%d" % [kind, i], "kind": kind, "group": "Trade" if kind == "run" else "Fight", "score": float(i * 10 + kind.length())})
	var all := Leads.shown(rows, "All")
	var per := {}
	var falling := true
	for k in all.size():
		per[all[k]["kind"]] = (per.get(all[k]["kind"], 0) as int) + 1
		falling = falling and (k == 0 or (all[k - 1]["score"] as float) >= (all[k]["score"] as float))
	_check("shown: twelve at most, best first", all.size() == 12 and falling, str(all.size()))
	_check("shown: four of a kind at most", (per.values().max() as int) == 4, str(per))
	var trade := Leads.shown(rows, "Trade")
	_check("shown: a filter shows all of its group", trade.size() == 7 and (trade[0]["key"] as String) == "run:6", str(trade.size()))
	_check("shown: a limit", Leads.shown(rows, "All", 3).size() == 3)
	_check("shown: danger words", Leads.DANGER_WORDS.size() == 4 and m != null)


func _test_off(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	st.shared["v"] = {}
	_check("lasting world: nothing", Leads.now(m).is_empty() and Leads.firsts(m).is_empty())
	_with(m, home)


func _jump(m: Main, target: int) -> bool:
	for i in 1200:
		if m.jump.state == JumpController.State.IDLE:
			break
		await physics_frame
	m.jump._begin(target, true, 0.05)
	for i in 3000:
		await physics_frame
		if m.jump.state == JumpController.State.IDLE and m.state.current_system == target:
			for k in 30:
				await physics_frame
			return true
	return false


## The first row of each kind: a route to another system, a course in this one.
func _go_all(m: Main, label: String, done: Dictionary) -> void:
	for r in Leads.now(m):
		var here := (r["system"] as int) == m.state.current_system
		var tag := "%s %s" % [r["kind"], "here" if here else "away"]
		if done.has(tag):
			continue
		done[tag] = true
		m.nav.clear()
		m.state.route_target = -1
		var text := Leads.go(m, r)
		if not here:
			_check("go %s %s: route set" % [label, tag], m.state.route_target == (r["system"] as int) and text.contains("Route"), "%s %d %s" % [text, m.state.route_target, r["key"]])
			if r["missing"] != Leads.NO_WAY:
				_fly(m, "%s %s" % [label, tag])
			continue
		var nav := r["nav"] as Dictionary
		if nav["type"] == "none":
			_check("go %s %s: says where" % [label, tag], text != "" and not m.nav.is_set(), text)
		else:
			_check("go %s %s: course set" % [label, tag], m.nav.is_set() and m.nav.system_id == m.state.current_system and text.contains("Course")
					and m.nav.key.ends_with(str(nav["id"]).get_slice(":", 0)), "%s key %s nav %s" % [text, m.nav.key, nav])
			_fly(m, "%s %s" % [label, tag])


## "Fly there" after "Go": the autopilot takes over.
func _fly(m: Main, label: String) -> void:
	var helm := Helm.of(m)
	var res := helm.fly_there()
	_check("go %s: fly there starts" % label, res.ok and helm.active(), "%s %s" % [res.reason, helm.goal()])
	helm.stop()


func _test_go(m: Main) -> void:
	var home := m.state
	var st := _copy(home)
	_with(m, st)
	st.credits = 200_000
	st.galaxy = home.galaxy
	var far := _signal_system(st, 3)
	var done := {}
	_go_all(m, "new", done)
	_array(st, far)
	_go_all(m, "from home", done)
	# Out to a system with a signal near a site, so that rows of this system have their places.
	var target := -1
	var marks := SiteInfo.marks(st)
	var ids: Array = marks.keys()
	ids.sort()
	for sys: int in ids:
		if sys != st.current_system:
			target = sys
			break
	for sys: int in ids:
		if sys != st.current_system and not Signals.at(st, sys).is_empty():
			target = sys
	_check("go: jumped to a system with a site", target >= 0 and await _jump(m, target), str(target))
	Warlords.seen(m.state, Warlords.list(m.state)[0]["slot"] as int, m.state.current_system)
	m.state.works.append({"id": "w1", "kind": "exchange", "system": target, "pos": [-5000.0, 200.0, 3000.0], "yaw": 0.0, "stage": 0,
			"goods": {}, "weld": 0, "t": floori(m.state.world_time), "to": "", "done": 0})
	m.state.captains.append(Captains.make(1, "Vera Okonjo", 0, 0, "home"))
	_see_prices(m, 4)
	_age(m.state, 600.0)
	for i in 30:
		await physics_frame
	var before := _prints(m.state)
	_go_all(m, "out", done)
	_check("go: simulation untouched by gathering and going", _prints(m.state) == before)
	print("go covered: ", done.keys())
	for kind: String in ["mine", "run", "board", "site", "signal", "contract", "warlord", "captain"]:
		_check("go: %s was tried" % kind, done.has(kind + " here") or done.has(kind + " away"), str(done.keys()))
	# A pirate nest refuses docking: "Fly there" flies up to it and does not order a dock.
	var nest := _system_with(m.state, NpcStation.Kind.NEST, 3)
	m.state.visit(nest)
	_check("go: jumped to a system with a nest", nest >= 0 and await _jump(m, nest), str(nest))
	var raids := _rows(m, "nest") + _rows(m, "hull")
	raids = raids.filter(func(r: Dictionary) -> bool: return r["system"] == nest)
	_check("go: a nest row in its system", not raids.is_empty(), str(nest))
	if not raids.is_empty():
		m.nav.clear()
		Leads.go(m, raids[0])
		_fly(m, "nest here")
	_check("go: flew home again", await _jump(m, m.state.galaxy.home_id))
	_with(m, home)


func _test_states(m: Main) -> void:
	var list := OS.get_cmdline_user_args().has("list")
	var start := Leads.strength_of(m.player)
	var words: Array = []
	for ring in [1, 2, 3, 4, 5] as Array[int]:
		words.append(Leads.danger_of(Leads.ring_force(ring), start))
	_check("danger: the start ship, ring 1 to 5", words == [1, 1, 2, 3, 3], "%s, strength %.1f" % [words, start])
	var st := _copy(m.state)
	_with(m, st)
	if list:
		_print_state(m, "new game")
	# Mid game: a bought frigate, 50 000 Cr, in ring 2.
	_age(st, 3600.0)
	st.credits = 50_000
	await _board(m, "frigate")
	var mid := Leads.strength_of(m.player)
	_check("danger: a bought frigate in ring 3 is a fight", Leads.danger_of(Leads.ring_force(3), mid) == 1, "strength %.1f" % mid)
	var ring2 := _ring_system(st, 2)
	await _jump(m, ring2)
	_see_prices(m, 4)
	if list:
		_print_state(m, "mid game, frigate, ring 2")
	_budget(m, "mid game")
	st.credits = 1_500_000
	await _board(m, "cruiser")
	var big := Leads.strength_of(m.player)
	_check("danger: a bought cruiser in ring 5 is a fight", Leads.danger_of(Leads.ring_force(5), big) == 1, "strength %.1f" % big)
	_age(st, 7200.0)
	_see_prices(m, 99)
	_array(st, st.galaxy.home_id)
	var ring4 := _ring_system(st, 4)
	await _jump(m, ring4)
	for s in st.galaxy.systems:
		if s.ring <= 4 and not st.visited.has(s.id):
			st.visited.append(s.id)
	for w in Warlords.list(st):
		Warlords.seen(st, w["slot"] as int, Warlords.where(st, w, st.world_time))
	if list:
		_print_state(m, "rich, cruiser, ring 4")
	_budget(m, "rich")


func _ring_system(state: GameState, ring: int) -> int:
	var near := PriceBook.reach(state, state.current_system)
	var best := -1
	for s in state.galaxy.systems:
		if s.ring == ring and near.has(s.id) and (best < 0 or (near[s.id] as int) < (near[best] as int)):
			best = s.id
	return best


## Puts him into a new hull of the shipwrights, as buying and boarding one does.
func _board(m: Main, cls: String) -> void:
	var rec := HullMarket._make(HullMarket._player_class(cls), "shipwrights", 11, false)[0] as Dictionary
	var kit := Fleet.kit_of("shipwrights", 0)
	var st := m.state
	var id := Hangar.store(st, HullMarket._snapshot(rec, kit), cls, st.current_system, "home", kit)
	var bp := Hangar.blueprint(Hangar.find(st, id))
	ShipPark.replace(m, bp, bp["kit"] as int, func(_from: Ship, to: Ship) -> void:
		to.load_design(bp["design"] as VoxelGrid)
		to.mode = bp["mode"] as int)
	st.hangar.clear()
	for i in 30:
		await physics_frame


func _print_state(m: Main, label: String) -> void:
	var rows := Leads.now(m)
	print("=== ", label, ": ", rows.size(), " rows, strength ", snappedf(Leads.strength_of(m.player), 0.1), ", ", m.state.credits, " Cr, ",
			m.state.galaxy.get_system(m.state.current_system).name)
	var i := 0
	for r in Leads.shown(rows, "All"):
		i += 1
		print("%2d %-8s %s | %s | %s %s | %s | %.1f min | %s | %s | score %.0f" % [i, r["kind"], r["title"], r["todo"], r["place"],
				"" if (r["gates"] as int) <= 0 else "(%d gates)" % r["gates"], r["pay_text"], r["minutes"], Leads.DANGER_WORDS[r["danger"] as int],
				r["missing"] if r["missing"] != "" else "can do now", r["score"]])
	print("--- not tried yet")
	for f in Leads.firsts(m):
		print("   %s | %s | %s | %s" % [f["title"], f["why"], f["cost_text"], f["place"]])
