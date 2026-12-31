class_name Goals
## The first steps of a new game, one at a time as the HUD's "Next:" line: without it a player is left alone after the
## first dock. `GameState.goal_step` counts the steps done. The steps after the basics leave a lasting fact each (a trade
## in the log, a shipyard level, a mission): any of them, or a second system seen, counts the basics as done, and a game
## that is further only gets the ones it has not done. With the economy off the two trade steps do not exist.

const STEPS: Array[String] = [
	"Mine an asteroid with {fire}",
	"Bring the ore back to your station",
	"Press {build_toggle} and put a turret on your station: it shoots at pirates by itself",
	"Press {station_menu} at home, open Market and load goods for the best buyer",
	"Follow the route through the gate and sell ({galaxy_map}: galaxy map)",
	"At the home station, upgrade your shipyard in build mode ({build_upgrade})",
	"Take a mission at a faction outpost ({galaxy_map} shows them)",
	"Press {leads} to see what pays near you",
]
const BASICS := 3   ## the steps before the first fact that stays true
const TURRET_STEP := 2
const TURRET_KEY := "turret_built"   ## in `GameState.counters`: a turret was built on a station of his
const SELL_STEP := 4
const HOME_STEPS: Array[int] = [1, 5]   ## done at the home station


## The line to show, "" when nothing is left (or in creative, where everything is open).
static func next_line(m: Main) -> String:
	var st := m.state
	if st.creative:
		return ""
	if st.goal_step < BASICS and _further(m):
		st.goal_step = BASICS
	while st.goal_step < STEPS.size() and _done(m, st.goal_step):
		st.goal_step += 1
		# With the economy off the two trade steps count as done by themselves: nothing was reached.
		if m.events != null and (Tuning.g().econ_enabled or not [SELL_STEP - 1, SELL_STEP].has(st.goal_step - 1)):
			m.events.rewarded.emit("goal")
	if st.goal_step >= STEPS.size():
		return ""
	var line := "Next: " + STEPS[st.goal_step]
	# A route to fly: a gate is far, and the autopilot is one key.
	var run := Trade.run_target(st, m.player)
	if st.goal_step == SELL_STEP and run != "" and Trade.system_of(run) == st.current_system:
		line = "Next: Dock at the buyer and sell your goods"
	var away := (st.route_target >= 0 and st.route_target != st.current_system) or (run != "" and m.docked_at != run)
	if HOME_STEPS.has(st.goal_step):
		# The key goes to the target, the buyer or the route first: only without any of them does it mean home.
		if not away and m.docked_at != "home" and (m.nav == null or not m.nav.valid(st.current_system)):
			line += "  ·  {fly_there}: fly home"
	elif away:
		line += "  ·  {fly_there}: fly there"
	return InputSetup.expand(line)


## Whether a fact that stays true says the player is past the basics. Goods aboard or a route are not such facts.
static func _further(m: Main) -> bool:
	return not m.state.trade_log.is_empty() or m.state.visited.size() > 1 or _done(m, SELL_STEP + 1) or _done(m, SELL_STEP + 2)


static func _done(m: Main, step: int) -> bool:
	match step:
		0:
			return m.player.cargo_used() > 0.0
		1:
			return m.docked_at == "home" and m.player.cargo_used() <= 0.0
		TURRET_STEP:
			return m.state.counters.has(TURRET_KEY)
		3:
			return not Tuning.g().econ_enabled or m.player.goods_used() > 0.0 or m.state.route_target >= 0 \
					or not m.state.trade_log.is_empty()
		SELL_STEP:
			return not Tuning.g().econ_enabled or m.state.trade_log.any(func(r: Dictionary) -> bool: return (r["units"] as float) > 0.0)
		5:
			return is_instance_valid(m.station) and m.station.shipyard_level > 1
		6:
			return m.state.mission_seq > 0 or not m.state.contracts_done.is_empty()
		_:   # the page of opportunities was open; a game without it has no such step
			return not Ambitions.active(m) or m.state.counters.has(LeadsPage.SEEN_KEY)
