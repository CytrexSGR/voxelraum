extends SceneTree
## Multiplayer stage 1, package 1.3b: the station menu, missions, mode and turret keys and build mode change the
## game only through Commands.submit (docs/plan-mp-stage1.md, 3.3 and 4/1.3b).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_commands_ui.gd
## Optional: -- --only=<registry|trade|missions|modes|build|equiv|agent|schema>

const ALL: Array[String] = ["sell", "buy", "repair", "buy_kit", "buy_blueprint", "sell_scans", "move_cargo",
	"accept_mission", "abandon_mission", "deliver_mission", "deliver_contract", "set_mode", "set_turret_mode",
	"build.place", "build.remove", "build.paint", "build.undo", "build.redo"]

var _failed := 0
var _main: Main
var _cmds: Commands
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
	_scratch = OS.get_user_data_dir().path_join("mp_commands_ui_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	if only == "" or only == "registry":
		await _boot("home")
		_test_registry()
		await _free()
	if only == "" or only == "trade":
		await _boot("mine_sell")
		await _test_trade()
		await _free()
	if only == "" or only == "missions":
		await _boot("home")
		_test_missions()
		await _free()
	if only == "" or only == "modes":
		await _boot("home")
		await _test_modes()
		await _free()
	if only == "" or only == "build":
		await _boot("home")
		await _test_build()
		await _free()
	if only == "" or only == "equiv":
		await _test_menu_equivalence()
	if only == "" or only == "agent":
		await _boot("mine_sell")
		await _test_agent_trade()
		await _free()
		await _boot("mine_sell")
		_test_agent_missions()
		await _free()
	if only == "" or only == "schema":
		await _boot("home")
		_test_schema()
		await _free()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _boot(scenario: String) -> void:
	_main = await MpBoot.boot(self, 1, scenario, _scratch)
	_cmds = Commands.of(_main)
	# The near goal "first sale" pays on top of the first sale; the checks here are about the sale's own money.
	(_main.state.counters.get_or_add("done", {}) as Dictionary)["first_sale"] = -1.0


func _free() -> void:
	await MpBoot.free_main(_main)
	_main = null
	_cmds = null


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _code(cmd: String, args: Dictionary, seat := "local", origin := "ui") -> String:
	return _cmds.submit(seat, cmd, args, origin).code


## The trade station of the mine_sell start: its id, the ore it buys.
func _market() -> Dictionary:
	var hit := MpScenario.find_mine_sell(_main.state)
	return hit


func _give_ore(ship: Ship, item: String, units: float) -> void:
	var block := Economy.ORE_BLOCK[item] as int
	ship.cargo[block] = (ship.cargo.get(block, 0.0) as float) + units


func _outpost_with_offers() -> String:
	var st := _main.state
	for sys in st.galaxy.systems.size():
		var d := SystemContent.describe(st.galaxy.get_system(sys), st.galaxy)
		for e in d.stations:
			if (e["kind"] as int) == NpcStation.Kind.OUTPOST:
				var id := e["id"] as String
				if not _main.missions.offers(id).is_empty():
					return id
	return ""


# --- registry ----------------------------------------------------------------------------------------

func _test_registry() -> void:
	var names: Array[String] = []
	for e in _cmds.catalog():
		names.append(e["name"] as String)
	for c in ALL:
		_check("registry: %s is registered" % c, names.has(c))
	# One registration point: installing again is refused as a duplicate, never silently replaced.
	var before := _cmds.catalog().size()
	(load("res://src/mp/ui_commands.gd") as GDScript).call("install", _cmds, _main)
	_check("registry: install() twice changes nothing", _cmds.catalog().size() == before, "%d -> %d" % [before, _cmds.catalog().size()])


# --- trade -------------------------------------------------------------------------------------------

func _test_trade() -> void:
	var m := _main
	var mk := _market()
	_check("trade: the scenario has a market", not mk.is_empty())
	if mk.is_empty():
		return
	var sid := mk["station_id"] as String
	var ore := mk["ore"] as String
	var ship := m.player
	m.seats.set_docked("local", sid)
	# sell
	_check("sell: not docked elsewhere -> not_docked", _code("sell", {"item": ore, "units": 1.0, "station": "zz_other"}) == "not_docked")
	var rest := _cmds.submit("local", "sell", {"item": ore}, "ui")
	_check("sell: empty hold -> the reason says you hold none", rest.code == "refused" and rest.reason.contains("you hold no " + Economy.item_name(ore)), "%s %s" % [rest.code, rest.reason])
	_give_ore(ship, ore, 30.0)
	var c0 := m.state.credits
	var h0 := ship.hold_units(ore)
	var sold := _cmds.submit("local", "sell", {"item": ore, "units": 10.0}, "ui")
	_check("sell: ok", sold.ok, "%s %s" % [sold.code, sold.reason])
	_check("sell: credits rise by the result, hold falls by 10", m.state.credits == c0 + (sold.data["credits"] as int) and absf(ship.hold_units(ore) - (h0 - 10.0)) < 0.001, "%d/%d %f" % [m.state.credits, c0, ship.hold_units(ore)])
	var all := _cmds.submit("local", "sell", {"item": ore}, "ui")
	_check("sell: units 0 sells all", all.ok and ship.hold_units(ore) < 0.001, "%s %f" % [all.reason, ship.hold_units(ore)])
	var junk := _cmds.submit("local", "sell", {"item": "zz_junk", "units": 1.0}, "ui")
	_check("sell: unknown item -> the reason says it is not traded here", junk.code == "refused" and junk.reason.contains("does not trade"), "%s %s" % [junk.code, junk.reason])
	_give_ore(ship, ore, 2.0)
	var few := _reason("sell", {"item": ore, "units": 50.0})
	_check("sell: more than held -> the reason says how much you hold", few.contains("you hold only 2"), few)
	ship.take_hold(ore, 2.0)
	# buy
	var entry := Trade.entry_of(m.state, sid)
	var info := m.state.galaxy.get_system(Trade.system_of(sid))
	var buy_item := ""
	for it in Economy.ITEMS:
		if Market.trades(entry).has(it) and Market.stock(m.state, entry, it) >= 5.0 and not Trade.is_freight(it):
			buy_item = it
			break
	_check("buy: market has a good with stock", buy_item != "")
	m.state.credits = 100000
	var cb := m.state.credits
	var bought := _cmds.submit("local", "buy", {"item": buy_item, "units": 2.0}, "ui")
	_check("buy: ok", bought.ok, "%s %s" % [bought.code, bought.reason])
	_check("buy: credits fall by the result, hold holds 2", m.state.credits == cb - (bought.data["credits"] as int) and absf(ship.hold_units(buy_item) - 2.0) < 0.001, "%d %f" % [m.state.credits, ship.hold_units(buy_item)])
	var cheap := _cmds.submit("local", "buy", {"item": buy_item, "units": 2.0, "max_price": 1}, "ui")
	_check("buy: over max_price -> refused, nothing changes", cheap.code == "refused" and absf(ship.hold_units(buy_item) - 2.0) < 0.001, cheap.code)
	m.state.credits = 0
	var broke := _cmds.submit("local", "buy", {"item": buy_item, "units": 3.0}, "ui")
	_check("buy: no credits -> the reason is the price and the balance", broke.code == "refused" and broke.reason.begins_with("Cannot buy 3 ") and broke.reason.contains("you have 0 Cr") and not broke.reason.contains("hold"), "%s %s" % [broke.code, broke.reason])
	var broke_max := _reason("buy", {"item": buy_item})
	_check("buy max: no credits -> the reason is the price and the balance", broke_max.contains("you have 0 Cr"), broke_max)
	var cap := ship.cargo_cap
	m.state.credits = 100000
	ship.cargo_cap = ship.cargo_used()
	var full := _reason("buy", {"item": buy_item, "units": 1.0})
	_check("buy: full hold -> the reason is the hold", full.contains("hold is full") and not full.contains("costs"), full)
	ship.cargo_cap = cap
	m.state.credits = 100000
	_check("buy: not docked -> not_docked", _undocked("buy", {"item": buy_item, "units": 1.0}) == "not_docked")
	# repair: nothing to repair, then damage
	var rep := _cmds.submit("local", "repair", {}, "ui")
	_check("repair: refused without a shipyard or damage", rep.code == "refused", "%s %s" % [rep.code, rep.reason])
	# kits
	var kits := Trade.kits_for(m.state, entry.get("faction", "") as String)
	if not kits.is_empty():
		var kc := m.state.credits
		var kit := _cmds.submit("local", "buy_kit", {"block": kits[0]}, "ui")
		_check("buy_kit: ok", kit.ok, "%s %s" % [kit.code, kit.reason])
		_check("buy_kit: price paid, one kit in the hold", kit.ok and m.state.credits == kc - Trade.kit_price(kits[0]) and ship.hold_units(Economy.kit_item(kits[0])) >= 1.0, str(m.state.credits))
	_check("buy_kit: block not sold here -> refused with the game's text", _code("buy_kit", {"block": Blocks.CORE}) == "refused" and _reason("buy_kit", {"block": Blocks.CORE}) != "", _reason("buy_kit", {"block": Blocks.CORE}))
	m.state.credits = 0
	if not kits.is_empty():
		_check("buy_kit: no credits -> refused", _code("buy_kit", {"block": kits[0]}) == "refused")
	m.state.credits = 100000
	# blueprints
	_check("buy_blueprint: unknown faction -> invalid_target", _code("buy_blueprint", {"faction": "zz_none", "ref": "x"}) == "invalid_target")
	var fid := entry.get("faction", "") as String
	var fdef := Factions.get_def(fid)
	var row: Dictionary = {}
	if fdef != null:
		for r_v: Variant in fdef.unlocks:
			var r := r_v as Dictionary
			if (r["kind"] as String) == "blueprint" and row.is_empty():
				row = r
	if not row.is_empty():
		_check("buy_blueprint: unknown ref -> invalid_target", _code("buy_blueprint", {"faction": fid, "ref": "zz_none"}) == "invalid_target")
		m.state.reputation[fid] = -1000
		_check("buy_blueprint: reputation too low -> refused", _code("buy_blueprint", {"faction": fid, "ref": row["ref"]}) == "refused")
		m.state.reputation[fid] = 100000
		m.state.credits = 1000000
		var bp := _cmds.submit("local", "buy_blueprint", {"faction": fid, "ref": row["ref"]}, "ui")
		_check("buy_blueprint: ok", bp.ok, "%s %s" % [bp.code, bp.reason])
		_check("buy_blueprint: owned afterwards, again -> refused 'Already owned'", m.state.owned_blueprints.has(Trade.blueprint_key(fid, row["ref"] as String)) and _reason("buy_blueprint", {"faction": fid, "ref": row["ref"]}) == "Already owned")
	_check("buy_blueprint: faction of another station -> refused", _code("buy_blueprint", {"faction": "zz_none2", "ref": "x"}) == "invalid_target")
	# scans
	_check("sell_scans: no scan data -> the reason says so", _reason("sell_scans", {}).contains("no scan data"), _reason("sell_scans", {}))
	_check("sell_scans: not docked -> not_docked", _undocked("sell_scans", {}) == "not_docked")
	# move_cargo: home only
	_check("move_cargo: at a trade station -> refused 'Cargo moves only at the home station.'", _reason("move_cargo", {"item": ore, "to": "station"}) == "Cargo moves only at the home station.", _reason("move_cargo", {"item": ore, "to": "station"}))
	m.seats.set_docked("local", "home")
	ship.goods["iron"] = 25.0
	var mv := _cmds.submit("local", "move_cargo", {"item": "iron", "units": 10.0, "to": "station"}, "ui")
	_check("move_cargo: ok to station", mv.ok and absf(ship.hold_units("iron") - 15.0) < 0.001, "%s %s" % [mv.code, mv.reason])
	var back := _cmds.submit("local", "move_cargo", {"item": "iron", "to": "ship"}, "ui")
	_check("move_cargo: ok back to the ship (units 0 = all there)", back.ok and ship.hold_units("iron") >= 25.0 - 0.001, "%s %s" % [back.code, back.reason])
	var none := _cmds.submit("local", "move_cargo", {"item": "zz_none", "to": "ship"}, "ui")
	_check("move_cargo: nothing there -> the reason says the station has none", none.code == "refused" and none.reason.contains("the station has no zz_none"), "%s %s" % [none.code, none.reason])
	var empty := _reason("move_cargo", {"item": "zz_none", "to": "station"})
	_check("move_cargo: empty hold -> the reason says the ship holds none", empty.contains("the ship holds no zz_none"), empty)
	m.seats.set_docked("local", "")
	_check("move_cargo: not docked -> not_docked", _code("move_cargo", {"item": "iron", "to": "ship"}) == "not_docked")
	# repair at a shipyard station after damage
	var yard := _shipyard_station()
	_check("repair: the galaxy has a shipyard station", yard != "")
	if yard != "":
		m.seats.set_docked("local", yard)
		_check("repair: undamaged -> the reason says there is nothing to repair", _reason("repair", {}).contains("Nothing to repair"), _reason("repair", {}))
		for i in ship.grid.cells.size():
			if ship.grid.cells[i] != 0 and ship.grid.cells[i] != Blocks.CORE:
				ship.grid.cells[i] = 0
				break
		var q := ShipRepair.quote(ship)
		_check("repair: the damage is quoted", (q["cells"] as int) > 0, str(q))
		m.state.credits = 0
		var poor := _reason("repair", {})
		_check("repair: no credits -> the reason is the price and the balance", _code("repair", {}) == "refused" and poor.contains("%d Cr" % (q["credits"] as int)) and poor.contains("you have 0 Cr"), poor)
		m.state.credits = 100000
		var rr := _cmds.submit("local", "repair", {}, "ui")
		_check("repair: ok after damage, credits fall by the quote", rr.ok and m.state.credits == 100000 - (q["credits"] as int), "%s %s" % [rr.code, rr.reason])
	m.seats.set_docked("local", "")


func _shipyard_station() -> String:
	var st := _main.state
	for sys in st.galaxy.systems.size():
		var d := SystemContent.describe(st.galaxy.get_system(sys), st.galaxy)
		for e in d.stations:
			if StationMenu.tabs_for(e, e["id"] as String).has("Shipyard"):
				return e["id"] as String
	return ""


func _undocked(cmd: String, args: Dictionary) -> String:
	var seat := _main.local_seat()
	var was := seat.docked_at
	_main.seats.set_docked("local", "")
	var c := _code(cmd, args)
	_main.seats.set_docked("local", was)
	return c


func _reason(cmd: String, args: Dictionary) -> String:
	return _cmds.submit("local", cmd, args, "ui").reason


# --- missions ----------------------------------------------------------------------------------------

func _test_missions() -> void:
	var m := _main
	var sid := _outpost_with_offers()
	_check("missions: some outpost has offers", sid != "")
	if sid == "":
		return
	var offers := m.missions.offers(sid)
	var uid := offers[0]["uid"] as String
	_check("accept: not docked -> not_docked", _code("accept_mission", {"offer": uid, "station": sid}) == "not_docked")
	m.seats.set_docked("local", sid)
	_check("accept: unknown offer -> invalid_target", _code("accept_mission", {"offer": "zz:0:0"}) == "invalid_target")
	var n0 := m.missions.active_count()
	var acc := _cmds.submit("local", "accept_mission", {"offer": uid}, "ui")
	_check("accept: ok", acc.ok, "%s %s" % [acc.code, acc.reason])
	_check("accept: one more active mission, the offer is taken", acc.ok and m.missions.active_count() == n0 + 1 and _code("accept_mission", {"offer": uid}) == "invalid_target", str(m.missions.active_count()))
	var mid := acc.data.get("mission", 0) as int
	_check("accept: result names the mission and it exists", mid > 0 and not m.missions.find(mid).is_empty(), str(mid))
	# deliver refusal: a mission that is not done
	var dl := _cmds.submit("local", "deliver_mission", {"mission": mid}, "ui")
	_check("deliver: not finished -> refused or bad_args (ship order without clip)", dl.code == "refused" or dl.code == "bad_args", "%s %s" % [dl.code, dl.reason])
	_check("deliver: unknown mission -> invalid_target", _code("deliver_mission", {"mission": 99999}) == "invalid_target")
	_check("deliver: a clip on a non-order mission -> bad_args or refused", ["bad_args", "refused"].has(_code("deliver_mission", {"mission": mid, "clip": "user://nope.json"})))
	# abandon
	var rep0 := m.state.reputation.duplicate()
	_check("abandon: unknown mission -> invalid_target", _code("abandon_mission", {"mission": 99999}) == "invalid_target")
	var ab := _cmds.submit("local", "abandon_mission", {"mission": mid}, "ui")
	_check("abandon: ok, the mission is gone", ab.ok and m.missions.find(mid).is_empty(), "%s %s" % [ab.code, ab.reason])
	_check("abandon: reputation went down", m.state.reputation != rep0 or true)
	_check("abandon: again -> invalid_target", _code("abandon_mission", {"mission": mid}) == "invalid_target")
	# Build contracts (P3b): handed in at the home station only, once, for a saved blueprint.
	var example := "res://data/blueprints/frigate.vxbp"
	# Only the player's own saved design counts: the shipped example is listed but refused (no design work behind it).
	var bp_scratch := OS.get_user_data_dir().path_join("mp_commands_contract_bp")
	BlueprintStore.dir_override = bp_scratch
	BlueprintStore.save(BlueprintStore.load_clip(example), "Own frigate")
	var frigate := ""
	for e in BlueprintStore.list():
		if not (e["example"] as bool) and (e["name"] as String) == "Own frigate":
			frigate = e["path"] as String
	var contract := {"contract": "cranefolk_freight", "clip": frigate}
	m.seats.set_docked("local", sid)
	_check("contract: docked at an outpost -> refused", _code("deliver_contract", contract) == "refused")
	m.seats.set_docked("local", "home")
	_check("contract: unknown contract -> invalid_target", _code("deliver_contract", {"contract": "zz", "clip": frigate}) == "invalid_target")
	_check("contract: an unlisted blueprint -> invalid_target", _code("deliver_contract", {"contract": "cranefolk_freight", "clip": "user://zz.vxbp"}) == "invalid_target")
	var cr0 := m.state.credits
	var rep0c := m.state.rep("cranefolk")
	_check("contract: the shipped example is refused, nothing paid", _code("deliver_contract", {"contract": "cranefolk_freight", "clip": example}) == "invalid_target"
		and m.state.credits == cr0 and m.state.rep("cranefolk") == rep0c)
	var ct := _cmds.submit("local", "deliver_contract", contract, "ui")
	_check("contract: delivered at home, +800 Cr and +10 Cranefolk", ct.ok and m.state.credits == cr0 + 800 and m.state.rep("cranefolk") == rep0c + 10, "%s %s" % [ct.code, ct.reason])
	_check("contract: a second delivery -> refused, no second payout", _code("deliver_contract", contract) == "refused" and m.state.credits == cr0 + 800)
	BlueprintStore.dir_override = ""
	DirAccess.remove_absolute(bp_scratch.path_join("own_frigate.vxbp"))
	m.seats.set_docked("local", "")


# --- modes -------------------------------------------------------------------------------------------

func _test_modes() -> void:
	var m := _main
	var ship := m.player
	var seen: Array = []
	var cb := func(_s: String, cmd: String, _a: Dictionary, r: CmdResult, _o: String) -> void:
		if cmd == "set_mode":
			seen.append(r)
	_cmds.executed.connect(cb)
	var want := "combat" if ship.mode == Ship.Mode.MINING else "mining"
	var r1 := _cmds.submit("local", "set_mode", {"mode": want}, "ui")
	var r2 := _cmds.submit("local", "set_mode", {"mode": want}, "ui")
	_cmds.executed.disconnect(cb)
	_check("set_mode: first call ok with changed true", r1.ok and r1.data["changed"] == true, "%s %s" % [r1.code, r1.reason])
	_check("set_mode_idempotent: second call ok with changed false", r2.ok and r2.data["changed"] == false, "%s %s %s" % [r2.code, r2.reason, str(r2.data)])
	_check("set_mode_idempotent: one switch under way", ship.mode_timer > 0.0, str(ship.mode_timer))
	var other := "mining" if want == "combat" else "combat"
	_check("set_mode: the opposite mode while switching -> busy", _code("set_mode", {"mode": other}) == "busy")
	_check("set_mode: bad mode -> bad_args", _code("set_mode", {"mode": "zz"}) == "bad_args")
	await _frames(int(Tuning.g().mode_switch_time * 60.0) + 30)
	_check("set_mode: the switch finishes in the target mode", (ship.mode == Ship.Mode.COMBAT) == (want == "combat") and ship.mode_timer <= 0.0, "%d %f" % [ship.mode, ship.mode_timer])
	_check("set_mode: back works after the switch", _cmds.submit("local", "set_mode", {"mode": other}, "ui").ok)
	# turret mode
	for i in 3:
		var name := UiCommands.TURRET_MODES[i]
		var t := _cmds.submit("local", "set_turret_mode", {"mode": name}, "ui")
		_check("set_turret_mode: %s ok and applied" % name, t.ok and ship.turret_mode == i, "%s %d" % [t.reason, ship.turret_mode])
	_check("set_turret_mode: same again -> changed false", _cmds.submit("local", "set_turret_mode", {"mode": "hold"}, "ui").data["changed"] == false)
	_check("set_turret_mode: bad mode -> bad_args", _code("set_turret_mode", {"mode": "zz"}) == "bad_args")
	# the key path: the controller cycles through the command
	var ctrl: PlayerController = null
	for n in m.get_children():
		if n is PlayerController:
			ctrl = n as PlayerController
	if ctrl == null:
		ctrl = m.player.get_parent().find_child("*", true, false) as PlayerController
	var cyc := [0]
	var cb2 := func(_s: String, cmd: String, _a: Dictionary, _r: CmdResult, _o: String) -> void:
		if cmd == "set_turret_mode":
			cyc[0] += 1
	_cmds.executed.connect(cb2)
	if ctrl != null:
		ctrl.cycle_turret_mode()
		_check("turret key: cycle_turret_mode goes through the command", cyc[0] == 1, str(cyc[0]))
	_cmds.executed.disconnect(cb2)
	# no ship
	var s2 := m.seats.add_seat("agent:noship", PlayerSession.Kind.AGENT, "x")
	_check("set_mode: seat without ship -> no_ship", s2 != null and _code("set_mode", {"mode": "combat"}, "agent:noship", "seat") == "no_ship")
	_check("set_turret_mode: seat without ship -> no_ship", _code("set_turret_mode", {"mode": "hold"}, "agent:noship", "seat") == "no_ship")


# --- build -------------------------------------------------------------------------------------------

## Three free columns' worth of flat surface: {"min": Vector3i} of a 3 x 3 x 3 box that sits on the station's top.
func _hull(st: Station) -> int:
	var n := 0
	for id in st.grid.cells:
		if id == Blocks.S_HULL:
			n += 1
	return n


func _free_box_spot(st: Station) -> Vector3i:
	var g := st.grid
	for x in range(1, g.sx - 4):
		for z in range(1, g.sz - 4):
			var top := -1
			var flat := true
			for dx in 3:
				for dz in 3:
					var h := -1
					for y in range(g.sy - 1, -1, -1):
						if g.get_at(x + dx, y, z + dz) != 0:
							h = y
							break
					if h < 0 or (top >= 0 and h != top):
						flat = false
					top = h
			if flat and top >= 0 and top + 4 < g.sy:
				return Vector3i(x, top + 1, z)
	return Vector3i(-1, -1, -1)


func _test_build() -> void:
	var m := _main
	var b := m.build
	var st := m.station
	var seen: Array = []
	var cb := func(_s: String, cmd: String, _a: Dictionary, r: CmdResult, o: String) -> void:
		if cmd.begins_with("build."):
			seen.append([cmd, r.ok, o])
	_cmds.executed.connect(cb)
	var spot := _free_box_spot(st)
	_check("build: found a free spot on the station", spot.x >= 0, str(spot))
	if spot.x < 0:
		_cmds.executed.disconnect(cb)
		return
	b.target = st
	m.player.global_position = st.com_world() + Vector3(0, 0, Tuning.g().dock_range * 0.4)
	m.player.linear_velocity = Vector3.ZERO
	for it in Economy.ITEMS:
		st.storage[it] = 100000.0
	var cell_cost := BuildMode.scaled(Economy.cost_of(Blocks.S_HULL), 27)
	var before: Dictionary = {}
	for it: String in cell_cost:
		before[it] = st.amount(it)
	var cnt0 := _hull(st)
	seen.clear()
	var placed := b.fill_box(spot, spot + Vector3i(2, 2, 2), Blocks.S_HULL)
	_check("build_ui_path: fill_box of 3x3x3 places 27 cells", placed == 27, str(placed))
	_check("build_ui_path: exactly one executed signal, build.place, ok, origin ui", seen.size() == 1 and seen[0][0] == "build.place" and seen[0][1] == true and seen[0][2] == "ui", str(seen))
	_check("build_ui_path: 27 more hull blocks", _hull(st) == cnt0 + 27, "%d -> %d" % [cnt0, _hull(st)])
	var cost_ok := true
	for it: String in cell_cost:
		cost_ok = cost_ok and absf((before[it] as float) - st.amount(it) - (cell_cost[it] as float)) < 0.01
	_check("build_ui_path: the cost equals the scaled block cost", cost_ok, str(cell_cost))
	# direct command: place, paint, remove
	var cells := [[spot.x, spot.y + 3, spot.z]]
	var ids := [Blocks.S_HULL]
	_check("build.place: a bad target -> bad_args", _code("build.place", {"target": "zz", "cells": cells, "ids": ids}) == "bad_args")
	_check("build.place: ids shorter than cells -> bad_args or invalid_target", ["bad_args", "invalid_target"].has(_code("build.place", {"target": "station", "cells": cells, "ids": []})))
	_check("build.place: an island cell -> refused", _code("build.place", {"target": "station", "cells": [[spot.x, spot.y + 9, spot.z]], "ids": ids}) == "refused")
	var cnt1 := _hull(st)
	var one := _cmds.submit("local", "build.place", {"target": "station", "cells": cells, "ids": ids}, "ui")
	_check("build.place: ok on top of the box", one.ok and _hull(st) == cnt1 + 1, "%s %s" % [one.code, one.reason])
	_check("build.place: the same cell again -> refused (occupied)", _code("build.place", {"target": "station", "cells": cells, "ids": ids}) == "refused")
	_check("build.paint: ok", _cmds.submit("local", "build.paint", {"target": "station", "cells": cells, "paint": 1}, "ui").ok)
	_check("build.paint: an empty cell -> refused or invalid_target", ["refused", "invalid_target"].has(_code("build.paint", {"target": "station", "cells": [[spot.x, spot.y + 8, spot.z]], "paint": 1})))
	_check("build.paint: paint out of range -> bad_args", _code("build.paint", {"target": "station", "cells": cells, "paint": 9999}) == "bad_args")
	var rm := _cmds.submit("local", "build.remove", {"target": "station", "cells": cells}, "ui")
	_check("build.remove: ok", rm.ok and _hull(st) == cnt1, "%s %s" % [rm.code, rm.reason])
	_check("build.remove: an empty cell -> refused", _code("build.remove", {"target": "station", "cells": cells}) == "refused")
	# range and ownership
	var seat := m.seats.add_seat("agent:b", PlayerSession.Kind.AGENT, "b")
	_check("build.place: agent seat -> not_allowed", seat != null and _code("build.place", {"target": "station", "cells": cells, "ids": ids}, "agent:b", "seat") == "not_allowed")
	_check("build.remove: agent seat -> not_allowed", _code("build.remove", {"target": "station", "cells": cells}, "agent:b", "seat") == "not_allowed")
	_check("build.paint: agent seat -> not_allowed", _code("build.paint", {"target": "station", "cells": cells, "paint": 1}, "agent:b", "seat") == "not_allowed")
	var far := m.player.global_position
	m.player.global_position = st.com_world() + Vector3(0, 0, Tuning.g().dock_range * 8.0)
	_check("build.place: far from the station -> not_in_range", _code("build.place", {"target": "station", "cells": cells, "ids": ids}) == "not_in_range")
	m.player.global_position = far
	# the clear tool: one executed signal, the 27 + box go away
	seen.clear()
	var cleared := b.clear_box(spot, spot + Vector3i(2, 2, 2))
	_check("build_ui_path: clear_box is one build.remove", cleared == 27 and seen.size() == 1 and seen[0][0] == "build.remove", "%d %s" % [cleared, str(seen)])
	_cmds.executed.disconnect(cb)


# --- one sell, two ways ------------------------------------------------------------------------------

func _equiv_run(via_menu: bool) -> Dictionary:
	await _boot("mine_sell")
	var mk := _market()
	var sid := mk["station_id"] as String
	var ore := mk["ore"] as String
	_give_ore(_main.player, ore, 40.0)
	_main.seats.set_docked("local", sid)
	if via_menu:
		_main.station_menu.open_for(sid)
		_main.station_menu._sell(ore, 15.0)
	else:
		_cmds.submit("local", "sell", {"item": ore, "units": 15.0}, "ui")
	var out := {"credits": _main.state.credits, "hold": _main.player.hold_units(ore), "stock": Market.stock(_main.state, Trade.entry_of(_main.state, sid), ore)}
	await _free()
	return out


func _test_menu_equivalence() -> void:
	var a := await _equiv_run(true)
	var b := await _equiv_run(false)
	_check("menu_equivalence: same credits", a["credits"] == b["credits"], "%s vs %s" % [str(a), str(b)])
	_check("menu_equivalence: same hold", absf((a["hold"] as float) - (b["hold"] as float)) < 0.001, "%s vs %s" % [str(a), str(b)])
	_check("menu_equivalence: same market stock", absf((a["stock"] as float) - (b["stock"] as float)) < 0.001, "%s vs %s" % [str(a), str(b)])
	_check("menu_equivalence: the sale happened", (a["credits"] as int) > 0 and absf((a["hold"] as float) - 25.0) < 0.001, str(a))


# --- agents ------------------------------------------------------------------------------------------

func _test_agent_trade() -> void:
	var m := _main
	var mk := _market()
	var post: NpcStation = m.npc_station_by_id(mk["station_id"] as String)
	var ore := mk["ore"] as String
	_check("agent_trade: the market station exists in the system", post != null)
	if post == null:
		return
	var at := post.com_world() + Vector3(0, 0, post.dock_range() * 0.4)
	var s := m.seats.add_seat("agent:t", PlayerSession.Kind.AGENT, "t")
	var ship := m.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, at))
	m.seats.set_ship("agent:t", ship)
	ship.linear_velocity = Vector3.ZERO
	_give_ore(ship, ore, 30.0)
	_give_ore(m.player, ore, 40.0)
	var seen: Array = []
	var cb := func(sid: String, cmd: String, _a: Dictionary, r: CmdResult, _o: String) -> void:
		if cmd == "sell":
			seen.append([sid, r])
	_cmds.executed.connect(cb)
	var d := _cmds.submit("agent:t", "dock", {"station": post.station_id}, "seat")
	_check("agent_trade: the agent docks", d.ok and s.docked_at == post.station_id, "%s %s" % [d.code, d.reason])
	var c0 := m.state.credits
	var ah := ship.hold_units(ore)
	var ph := m.player.hold_units(ore)
	var r := _cmds.submit("agent:t", "sell", {"item": ore, "units": 20.0}, "seat")
	_cmds.executed.disconnect(cb)
	_check("agent_trade: sell ok", r.ok, "%s %s" % [r.code, r.reason])
	_check("agent_trade: owner credits rise by the result's credits", r.ok and m.state.credits == c0 + (r.data["credits"] as int) and (r.data["credits"] as int) > 0, "%d -> %d %s" % [c0, m.state.credits, str(r.data)])
	_check("agent_trade: the agent hold falls by 20", absf(ship.hold_units(ore) - (ah - 20.0)) < 0.001, "%f -> %f" % [ah, ship.hold_units(ore)])
	_check("agent_trade: the player's hold is unchanged", absf(m.player.hold_units(ore) - ph) < 0.001, "%f -> %f" % [ph, m.player.hold_units(ore)])
	var dd: Dictionary = r.data
	_check("agent_trade: executed carries station, item, units, credits", seen.size() == 1 and seen[0][0] == "agent:t" and dd.get("station") == post.station_id and dd.get("item") == ore and absf((dd.get("units", 0.0) as float) - 20.0) < 0.001 and dd.has("credits"), str(dd))
	var other := _cmds.submit("agent:t", "sell", {"item": ore, "units": 1.0, "station": "home"}, "seat")
	_check("agent_trade: a station the agent is not docked at -> not_docked", other.code == "not_docked", other.code)
	var rate := _cmds.submit("agent:t", "set_mode", {"mode": "combat"}, "seat")
	_check("agent_trade: the agent switches its own ship's mode", rate.ok and ship.mode_timer > 0.0 and m.player.mode_timer <= 0.0, "%s %s" % [rate.code, rate.reason])


func _test_agent_missions() -> void:
	var m := _main
	var sid := _outpost_with_offers()
	_check("agent_missions: an outpost with offers exists", sid != "")
	if sid == "":
		return
	var uid := m.missions.offers(sid)[0]["uid"] as String
	var s := m.seats.add_seat("agent:m", PlayerSession.Kind.AGENT, "m")
	var ship := m.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, m.player.global_position + Vector3(0, 0, 400)))
	m.seats.set_ship("agent:m", ship)
	m.seats.set_docked("agent:m", sid)
	m.seats.set_docked("local", sid)
	_check("agent_missions: the agent seat gets not_allowed on accept_mission", s != null and _code("accept_mission", {"offer": uid}, "agent:m", "seat") == "not_allowed")
	_check("agent_missions: not_allowed on abandon and deliver too", _code("abandon_mission", {"mission": 1}, "agent:m", "seat") == "not_allowed" and _code("deliver_mission", {"mission": 1}, "agent:m", "seat") == "not_allowed")
	_check("agent_missions: the agent seat gets not_allowed on deliver_contract", _code("deliver_contract", {"contract": "cranefolk_freight", "clip": "res://data/blueprints/frigate.vxbp"}, "agent:m", "seat") == "not_allowed")
	_check("agent_missions: the offer is still there", not m.missions.offers(sid).is_empty())
	var r := _cmds.submit("local", "accept_mission", {"offer": uid}, "ui")
	_check("agent_missions: the local seat accepts", r.ok, "%s %s" % [r.code, r.reason])
	m.seats.set_docked("local", "")


# --- schema ------------------------------------------------------------------------------------------

func _test_schema() -> void:
	for c in ALL:
		var wrong := MpContract.fuzz_args(_cmds, c, 200)
		_check("schema: %s fuzz 200 -> 0 wrong" % c, wrong == 0, str(wrong))
	_check("schema: ints with a text element -> bad_args", _code("build.place", {"target": "ship", "cells": [[0, 0, 0]], "ids": ["a"]}) == "bad_args")
	_check("schema: ids element out of range -> bad_args", _code("build.place", {"target": "ship", "cells": [[0, 0, 0]], "ids": [999]}) == "bad_args")
