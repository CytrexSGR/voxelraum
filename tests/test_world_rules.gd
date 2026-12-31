extends SceneTree
## Lane C of the lasting world (docs/plan-server.md, section 5): the roles and the gate, raid.call, the free rebuild of
## the home, the raid rule, the factory ceilings and ramming. `SharedWorld` (lane B) and `RockKeeper` (lane D) are stubs
## here, and the design a restart reads back (lane A) is handed in by hand.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_world_rules.gd
## One part only: ... --script tests/test_world_rules.gd -- --only=gate|goods|build|home|restart|raid|ram

const ROLE_IDS := {"resident": "agent:ada", "deputy": "agent:own", "guest": "human:guest", "stranger": "agent:nobody"}

var _failed := 0
var _main: Main
var _cmds: Commands
var _world: StubWorld
var _scratch := ""


class StubRocks extends RockKeeper:
	var why := ""

	func refusal(_r: Realm) -> String:
		return why


class StubWorld extends SharedWorld:
	var table := {}
	var keeper := StubRocks.new()

	# The real node's life is not wanted here: nothing runs, and a save keeps `shared` as it is.
	func _physics_process(_delta: float) -> void:
		pass

	func to_dict() -> Dictionary:
		return {}

	func realm(owner_id: String) -> Realm:
		return table.get(owner_id) as Realm

	func rocks() -> RockKeeper:
		return keeper

	func add(id: String, kind: String, patron: String) -> Realm:
		var r := Realm.new()
		r.id = id
		r.kind = kind
		r.patron = patron
		table[id] = r
		return r


func _check(what: String, ok: Variant, detail := "") -> void:
	var good := ok as bool
	print("PASS " if good else "FAIL ", what, "" if detail == "" else ": " + detail)
	if not good:
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	_scratch = OS.get_user_data_dir().path_join("world_rules")
	DirAccess.make_dir_recursive_absolute(_scratch)
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	if only == "" or only == "gate":
		_test_tokens()
		_test_role_of()
		await _boot_world()
		_test_registry()
		await _free()
	if only == "" or only == "goods":
		await _boot_world()
		_test_goods()
		_test_raid_call()
		await _free()
	if only == "" or only == "build":
		await _boot_world()
		_test_deputy_build()
		await _free()
	if only == "" or only == "home":
		await _boot_world()
		await _test_rebuild()
		await _free()
		await _boot_world()
		_test_ceiling()
		await _free()
	if only == "" or only == "restart":
		await _test_restart(false)
		await _test_restart(true)
	if only == "" or only == "raid":
		await _boot_world()
		_test_quiet_and_call()
		await _free()
		await _boot_world()
		_test_jump_away()
		await _free()
	if only == "" or only == "ram":
		await _test_ram()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- world ---------------------------------------------------------------------------------

## The home system as a world: `shared` set, the stub world as Main child, the gate and the home guard installed.
func _make_world() -> HomeGuard:
	_main.state.shared = {"v": 1}
	if _main.station.design.is_empty() and _main.station.is_alive():
		_main.station.keep_design()   # as `SharedWorld` does for a new world
	_world = StubWorld.new()
	_world.name = "SharedWorld"
	_main.add_child(_world)
	_world.add("local", "human", "")
	_world.add("agent:ada", "agent", "")
	_world.add("agent:own", "agent", "local")
	_world.add("human:guest", "human", "")
	WorldGate.install(_world)
	var guard := HomeGuard.new()
	guard.name = "HomeGuard"
	_world.add_child(guard)
	guard.setup(_main)
	return guard


func _boot_world() -> void:
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	_cmds = Commands.of(_main)
	_make_world()


func _free() -> void:
	await MpBoot.free_main(_main)
	_main = null
	_cmds = null
	_world = null


func _guard() -> HomeGuard:
	return _world.get_node("HomeGuard") as HomeGuard


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


## A seat with a ship docked at home.
func _seat(id: String, role := "") -> PlayerSession:
	var seat := _main.seats.add_seat(id, PlayerSession.Kind.AGENT, id)
	seat.role = role
	var at := _main.station.com_world() + Vector3(0.0, 0.0, 45.0 + 25.0 * float(_main.seats.all().size()))
	var ship := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, at))
	_main.seats.set_ship(id, ship)
	_main.seats.set_docked(id, "home")
	return seat


## No ore and no crystal: the factory stays idle, so the storage is comparable.
func _quiet_stock(st: Station) -> void:
	for item: String in st.storage.keys():
		st.storage[item] = 0.0
	st.storage[Economy.STEEL] = 321.0
	st.storage[Economy.PARTS] = 17.0


func _closed(r: CmdResult) -> bool:
	return r.code == "not_allowed" and r.reason.begins_with("Not open")


# --- roles ---------------------------------------------------------------------------------

func _test_tokens() -> void:
	var path := _scratch.path_join("tokens.json")
	var rows: Array = []
	var i := 0
	for role: String in ["resident", "deputy", "guest", "pilot", "wingman", "captain", ""]:
		var row := {"token": "%024d" % i, "seat": "agent:t%d" % i, "kind": "agent", "name": "T"}
		if role != "":
			row["role"] = role
		rows.append(row)
		i += 1
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify({"seats": rows}))
	f.close()
	var got: Array[String] = []
	for e in SeatTokens.load_file(path).entries:
		got.append(e["role"] as String)
	var want: Array[String] = ["resident", "deputy", "guest", "pilot", "wingman", "pilot", "pilot"]
	_check("tokens: the three world roles are kept, an unknown one stays pilot", got == want, str(got))


func _test_role_of() -> void:
	var w := StubWorld.new()
	_check("role: local", WorldGate.role_of(w.add("local", "human", "")) == "local")
	_check("role: a neighbour is a resident", WorldGate.role_of(w.add("agent:ada", "agent", "")) == "resident")
	_check("role: his own agent is the deputy", WorldGate.role_of(w.add("agent:own", "agent", "local")) == "deputy")
	_check("role: a person is a guest", WorldGate.role_of(w.add("human:x", "human", "")) == "guest")
	_check("role: somebody else's agent is a guest", WorldGate.role_of(w.add("agent:x", "agent", "human:x")) == "guest")
	_check("role: no realm, no role", WorldGate.role_of(null) == "")
	_check("role: no realm, nothing open", WorldGate.refusal(null, "status", {}) != "")
	_check("role: nothing is closed to him", WorldGate.refusal(w.table["local"] as Realm, "jump", {}) == "")
	w.free()


# --- the gate over the whole registry ------------------------------------------------------

## Arguments the schema accepts, the required ones only.
func _args_for(spec: Dictionary) -> Dictionary:
	var out := {}
	for k: String in spec:
		var a := spec[k] as Dictionary
		if not (a.get("required", false) as bool):
			continue
		var lo := a.get("min", 1.0) as float
		match a["type"] as String:
			"int":
				out[k] = int(lo)
			"float":
				out[k] = lo
			"string":
				out[k] = "x".repeat(maxi(int(lo), 1))
			"bool":
				out[k] = true
			"vec3":
				out[k] = [0.0, 0.0, 0.0]
			"id":
				out[k] = NetIds.of(_main).id_of(_main.station)
			"station":
				out[k] = "home"
			"enum":
				out[k] = (a["values"] as Array)[0]
			"cells":
				out[k] = [[0, 0, 0]]
			"ints":
				out[k] = [int(lo)]
			"dict":
				out[k] = {}
	return out


func _test_registry() -> void:
	# A sweep of refusals parks a seat, and the watchdog's gate would answer in front of the world's.
	_cmds.remove_gate(SeatWatchdog.GATE_ID)
	for id: String in ROLE_IDS.values():
		_seat(id)
	var lists := WorldGate.rules()["roles"] as Dictionary
	var catalog := _cmds.catalog()
	var names: Array[String] = []
	for e in catalog:
		names.append(e["name"] as String)
	print("registry: %d commands: %s" % [names.size(), ", ".join(names)])
	_check("registry: raid.call is a command", names.has("raid.call"))
	var st := _main.station
	_quiet_stock(st)
	for role: String in ROLE_IDS:
		var id := ROLE_IDS[role] as String
		var open := lists.get(role, []) as Array
		var storage := st.storage.duplicate()
		var credits := _main.state.credits
		var refused := 0
		var allowed := 0
		var wrong: Array[String] = []
		for e in catalog:
			var cmd := e["name"] as String
			var args := _args_for(e["args"] as Dictionary)
			if open.has(cmd):   # where only some values are open to the role, one of those
				var only := ((WorldGate.rules().get("args", {}) as Dictionary).get(role, {}) as Dictionary).get(cmd, {}) as Dictionary
				for k: String in only:
					args[k] = (only[k] as Array)[0]
			for origin: String in ["ui", "seat", "rule"]:
				var r := _cmds.submit(id, cmd, args, origin)
				if open.has(cmd):
					allowed += 1
					if _closed(r):
						wrong.append("%s/%s closed: %s" % [cmd, origin, r.reason])
				else:
					refused += 1
					if not _closed(r):
						wrong.append("%s/%s got %s %s" % [cmd, origin, r.code, r.reason])
		_check("gate: %s: every command off its list is refused (%d refused, %d open submits)" % [role, refused, allowed],
			wrong.is_empty() and refused > 0, "; ".join(wrong.slice(0, 6)))
		# The resident ran every command there is: his storage and credits are as they were.
		if role == "resident":
			_check("gate: resident: storage and credits stay equal", st.storage == storage and _main.state.credits == credits,
				"%s / %d" % [str(st.storage), _main.state.credits])
	var local_closed: Array[String] = []
	for e in catalog:
		var cmd := e["name"] as String
		if cmd in ["eject", "jump", "dock", "undock"]:
			continue   # would move his ship away from under the test; no list is asked for him anyway
		var r := _cmds.submit("local", cmd, _args_for(e["args"] as Dictionary), "ui")
		if _closed(r):
			local_closed.append(cmd)
	_check("gate: nothing is closed to him", local_closed.is_empty(), ", ".join(local_closed))
	_check("gate: the system origin passes", _cmds.submit("agent:nobody", "status", {}, "system").ok)

	# A command nobody has heard of yet is closed until somebody opens it.
	_cmds.register("zz.new", {"level": "L1", "summary": "test"}, Callable(),
		func(_s: PlayerSession, _a: Dictionary) -> CmdResult: return CmdResult.success())
	for origin: String in ["ui", "seat", "rule"]:
		_check("gate: a new command is closed to the deputy (%s)" % origin, _closed(_cmds.submit("agent:own", "zz.new", {}, origin)))
	_check("gate: and open to him", _cmds.submit("local", "zz.new", {}, "ui").ok)

	# The narrower of the token's role and the realm's wins.
	var ada := _main.seats.get_seat("agent:ada")
	ada.role = "guest"
	_check("gate: a guest token gets nothing from a resident's realm", _closed(_cmds.submit("agent:ada", "status", {}, "seat")))
	ada.role = "resident"
	_check("gate: a resident token on a resident's realm", _cmds.submit("agent:ada", "status", {}, "seat").ok)
	ada.role = "deputy"
	_check("gate: a deputy token does not lift a resident",
		_closed(_cmds.submit("agent:ada", "build.place", _build_args("station"), "seat")))
	ada.role = ""
	# The switch on the board: the deputy without patron is a resident.
	var own := _world.table["agent:own"] as Realm
	_check("gate: the deputy may sell", not _closed(_cmds.submit("agent:own", "sell", {"item": Economy.STEEL}, "seat")))
	own.patron = ""
	_check("gate: without patron rights he may not", _closed(_cmds.submit("agent:own", "sell", {"item": Economy.STEEL}, "seat")))
	own.patron = "local"


func _build_args(target: String) -> Dictionary:
	return {"target": target, "cells": [[0, 0, 0]], "ids": [Blocks.S_HULL]}


# --- goods, rocks, raid call ---------------------------------------------------------------

func _test_goods() -> void:
	var st := _main.station
	_quiet_stock(st)
	var ada := _seat("agent:ada", "resident")
	var seen: Array[Dictionary] = []
	_cmds.executed.connect(func(seat_id: String, cmd: String, _args: Dictionary, result: CmdResult, _origin: String) -> void:
		if cmd == "move_cargo" and result.ok:
			seen.append({"seat": seat_id, "data": result.data}))
	ada.ship.cargo = {Blocks.IRON: 50.0}
	var r := _cmds.submit("agent:ada", "move_cargo", {"item": Economy.IRON_ORE, "to": "station"}, "seat")
	_check("goods: the resident delivers", r.ok and st.amount(Economy.IRON_ORE) == 50.0, "%s %s" % [r.code, r.reason])
	_check("goods: the delivery is told on executed",
		seen.size() == 1 and seen[0]["seat"] == "agent:ada" and (seen[0]["data"] as Dictionary)["units"] == 50.0, str(seen))
	var back := _cmds.submit("agent:ada", "move_cargo", {"item": Economy.IRON_ORE, "to": "ship"}, "seat")
	_check("goods: he takes nothing back", _closed(back) and st.amount(Economy.IRON_ORE) == 50.0, "%s %s" % [back.code, back.reason])

	var cap := (WorldGate.rules()["store"] as Dictionary)["ore_cap"] as float
	_check("goods: the store is bigger than the ore cap", st.capacity() > cap, str(st.capacity()))
	st.storage[Economy.IRON_ORE] = cap - 40.0
	st.storage[Economy.CRYSTAL_ORE] = 30.0
	ada.ship.cargo = {Blocks.IRON: 50.0}
	r = _cmds.submit("agent:ada", "move_cargo", {"item": Economy.IRON_ORE, "to": "station"}, "seat")
	_check("goods: a delivery is cut at the ore cap (all ores together)",
		r.ok and st.amount(Economy.IRON_ORE) == cap - 30.0 and ada.ship.cargo_used() == 40.0, "%s %s %.1f" % [r.code, r.reason, st.amount(Economy.IRON_ORE)])
	r = _cmds.submit("agent:ada", "move_cargo", {"item": Economy.IRON_ORE, "units": 1.0, "to": "station"}, "seat")
	_check("goods: a full ore store takes no more", r.code == "refused" and st.amount(Economy.IRON_ORE) == cap - 30.0, "%s %s" % [r.code, r.reason])
	_main.player.cargo = {Blocks.IRON: 5.0}
	_main.seats.set_docked("local", "home")
	r = _cmds.submit("local", "move_cargo", {"item": Economy.IRON_ORE, "to": "station"}, "ui")
	_check("goods: he has no cap", r.ok and st.amount(Economy.IRON_ORE) == cap - 25.0, "%s %s" % [r.code, r.reason])

	_world.keeper.why = "The field is nearly empty."
	r = _cmds.submit("agent:ada", "mine", {}, "seat")
	_check("rocks: the keeper's refusal stops a mining order", r.code == "refused" and r.reason == _world.keeper.why, "%s %s" % [r.code, r.reason])
	_world.keeper.why = ""
	r = _cmds.submit("agent:ada", "mine", {}, "seat")
	_check("rocks: without it the order goes through the gate", r.reason != "The field is nearly empty." and not _closed(r), "%s %s" % [r.code, r.reason])


func _test_raid_call() -> void:
	_seat("agent:own", "deputy")
	for id: String in ["agent:ada", "agent:own"]:
		_check("raid.call: closed to %s" % id, _closed(_cmds.submit(id, "raid.call", {}, "seat")))
	var r := _cmds.submit("local", "raid.call", {}, "ui")
	_check("raid.call: he calls one", r.ok and _main.raid.phase == RaidDirector.Phase.WARNING, "%s %s" % [r.code, r.reason])
	r = _cmds.submit("local", "raid.call", {}, "ui")
	_check("raid.call: not while one runs", not r.ok, r.code)


# --- the deputy builds ---------------------------------------------------------------------

## A free cell on top of an S_HULL or HULL block of the station; candidates in grid order.
func _free_cells(st: Station) -> Array[Vector3i]:
	var g := st.grid
	var out: Array[Vector3i] = []
	for i in g.cells.size():
		if g.cells[i] != Blocks.HULL and g.cells[i] != Blocks.S_HULL:
			continue
		var c := g.coords(i) + Vector3i(0, 1, 0)
		if g.inside(c.x, c.y, c.z) and g.get_at(c.x, c.y, c.z) == 0:
			out.append(c)
	return out


func _total(st: Station) -> float:
	var n := 0.0
	for item: String in st.storage:
		n += st.amount(item)
	return n


func _test_deputy_build() -> void:
	var st := _main.station
	_quiet_stock(st)
	_seat("agent:own", "deputy")
	_seat("agent:ada", "resident")
	var cells := _free_cells(st)
	var blocks := st.grid.count
	var before := _total(st)
	var placed := Vector3i.ZERO
	var last: CmdResult = null
	for c: Vector3i in cells.slice(0, 40):
		last = _cmds.submit("agent:own", "build.place", {"target": "station", "cells": [[c.x, c.y, c.z]], "ids": [Blocks.S_HULL]}, "seat")
		if last.ok:
			placed = c
			break
	_check("build: the deputy places a block on the station", last != null and last.ok and st.grid.count == blocks + 1,
		"%s %s" % [last.code if last != null else "none", last.reason if last != null else ""])
	_check("build: the storage pays", _total(st) < before, "%.1f -> %.1f" % [before, _total(st)])
	var r := _cmds.submit("agent:own", "build.paint", {"target": "station", "cells": [[placed.x, placed.y, placed.z]], "paint": 1}, "seat")
	_check("build: and paints it", r.ok, "%s %s" % [r.code, r.reason])
	for cmd: String in ["build.remove", "build.undo", "build.redo"]:
		r = _cmds.submit("agent:own", cmd, {"target": "station", "cells": [[placed.x, placed.y, placed.z]]} if cmd == "build.remove" else {"target": "station"}, "seat")
		_check("build: %s stays closed to him" % cmd, _closed(r), "%s %s" % [r.code, r.reason])
	r = _cmds.submit("agent:own", "build.place", {"target": "ship", "cells": [[0, 0, 0]], "ids": [Blocks.HULL]}, "seat")
	_check("build: his ship stays closed", _closed(r), "%s %s" % [r.code, r.reason])
	var c2 := cells[cells.size() - 1]
	var args := {"target": "station", "cells": [[c2.x, c2.y, c2.z]], "ids": [Blocks.S_HULL]}
	r = _cmds.submit("agent:ada", "build.place", args, "seat")
	_check("build: a resident places nothing", _closed(r), "%s %s" % [r.code, r.reason])
	_main.seats.set_docked("agent:own", "")
	var n := st.grid.count
	r = _cmds.submit("agent:own", "build.place", args, "seat")
	_check("build: the deputy builds from the dock only", r.code == "not_docked" and st.grid.count == n, "%s %s" % [r.code, r.reason])


# --- the home ------------------------------------------------------------------------------

func _standing(st: Station, design: Dictionary) -> int:
	var off := BuildUndo.offset_of(st)
	var g := st.grid
	var n := 0
	for s: Vector3i in design:
		var c := s - off
		var v := design[s] as Vector3i
		if g.get_at(c.x, c.y, c.z) == v.x:
			var i := g.index(c.x, c.y, c.z)
			if g.rot[i] == v.y and g.paint[i] == v.z:
				n += 1
	return n


## The core, every second module and every third plain cell, modules as a whole (as in probe 3).
func _shot(st: Station) -> Array[Vector3i]:
	var g := st.grid
	var out := {}
	var modules := 0
	var plain := 0
	for i in g.cells.size():
		var id := g.cells[i]
		if id == 0:
			continue
		var c := g.coords(i)
		var a := Modules.find_anchor(g, c)
		if a == Modules.NONE:
			plain += 1
			if id == Blocks.CORE or plain % 3 == 0:
				out[c] = true
		elif a == c:
			modules += 1
			if id == Blocks.CORE or modules % 2 == 0:
				for m in Modules.module_cells(g, a):
					out[m] = true
	var cells: Array[Vector3i] = []
	cells.assign(out.keys())
	return cells


## Shoots every cell away, the way a fight does: the body frees itself in its next tick.
func _destroy(st: Station) -> void:
	st.damage_sphere(st.com_world(), 1000.0, 1.0e9, 1.0, 1.0)


func _ship(s: Ship) -> Dictionary:
	var hp := 0.0
	for i in s.grid.cells.size():
		if s.grid.cells[i] != 0:
			hp += s.grid.hp[i]
	return {"blocks": s.grid.count, "hp": hp, "cargo": s.cargo.duplicate(), "goods": s.goods.duplicate()}


## Checks the home after its rebuild: whole, alive, storage and settings as before the loss, ship untouched.
func _check_home(what: String, design: Dictionary, storage: Dictionary, factory: Dictionary, ship: Dictionary) -> void:
	var st := _main.station
	if not is_instance_valid(st):
		_check(what + ": there is a station", false)
		return
	_check(what + ": it stands", st.is_alive(), "anchor %d" % st.anchor)
	_check(what + ": whole", _standing(st, design) == design.size(), "%d of %d cells" % [_standing(st, design), design.size()])
	_check(what + ": storage unchanged", st.storage == storage, "%s / %s" % [str(st.storage), str(storage)])
	_check(what + ": factory settings unchanged", st.factory_snapshot() == factory, str(st.factory_snapshot()))
	_check(what + ": his ship unchanged", _ship(_main.player) == ship, "%s / %s" % [str(_ship(_main.player)), str(ship)])
	_check(what + ": the raid clock is calm", _main.raid.phase == RaidDirector.Phase.CALM and not _main.home_keeper.lost,
		"phase %d" % _main.raid.phase)


func _wired(what: String) -> void:
	var st := _main.station
	_check(what + ": everything holds the new station",
		_main.raid.station == st and _main.save.station == st and _main.build.station == st and _main.hud.station == st
		and _main.station_panel.station == st and _main.turrets.get_parent() == st and _main.turrets.owner_body == st
		and _main.raid_log.turrets == _main.turrets)
	_check(what + ": a raid can be called", _main.raid.can_call_raid())


## Sets the storage and a factory setting up, returns what must come back.
func _prepare_home() -> Dictionary:
	var st := _main.station
	_quiet_stock(st)
	st.factory_keep[Economy.STEEL] = 111.0
	_main.player.cargo = {Blocks.IRON: 40.0}
	return {"design": st.design.duplicate(), "storage": st.storage.duplicate(), "factory": st.factory_snapshot(),
		"ship": _ship(_main.player)}


func _test_rebuild() -> void:
	var guard := _guard()
	var st := _main.station
	_check("home: the guard keeps a design", not st.design.is_empty())
	var want := _prepare_home()
	var design := want["design"] as Dictionary
	_check("home: the design holds the whole station", _standing(st, design) == design.size(), str(design.size()))
	_check("home: back after 120 s", (WorldGate.rules()["home"] as Dictionary)["rebuild_after_s"] == 120.0)

	st.remove_cells(_shot(st))
	await _frames(30)
	_check("home: lost with the core", not st.is_alive() and _standing(st, design) < design.size() * 3 / 4)
	guard._physics_process(110.0)
	await _frames(2)
	_check("home: not back before 120 s", not st.is_alive(), "%.1f s left" % guard.back_in_s())
	_check("home: the wait is told", guard.back_in_s() > 0.0 and guard.back_in_s() <= 10.0, str(guard.back_in_s()))
	guard._physics_process(15.0)
	await _frames(5)
	_check_home("home, core gone", design, want["storage"] as Dictionary, want["factory"] as Dictionary, want["ship"] as Dictionary)
	_check("home, core gone: the same body", _main.station == st)
	_check("home, core gone: nothing left to wait for", guard.back_in_s() == 0.0)

	# With the last cell the body goes too.
	_destroy(st)
	await _frames(30)
	_check("home: the last cell gone takes the body", not is_instance_valid(st))
	guard._physics_process(110.0)
	await _frames(2)
	_check("home, no body: not back before 120 s", not is_instance_valid(_main.station))
	guard._physics_process(15.0)
	await _frames(30)
	_check_home("home, no body", design, want["storage"] as Dictionary, want["factory"] as Dictionary, want["ship"] as Dictionary)
	if is_instance_valid(_main.station):
		_wired("home, no body")
		_check("home, no body: the ceiling came along", not _main.station.ceiling.is_empty())

	# Core first, the rest later: the body frees itself without a second loss signal.
	st = _main.station
	if not is_instance_valid(st):
		return
	var core: Array[Vector3i] = [st.grid.coords(st.anchor)]
	st.remove_cells(core)
	await _frames(30)
	_destroy(st)
	await _frames(30)
	_check("home: core first, then the rest", not is_instance_valid(st))
	guard._physics_process(125.0)
	await _frames(30)
	_check_home("home, core then rest", design, want["storage"] as Dictionary, want["factory"] as Dictionary, want["ship"] as Dictionary)


func _test_restart(no_body: bool) -> void:
	var what := "restart, no body" if no_body else "restart, core gone"
	await _boot_world()
	var want := _prepare_home()
	var design := want["design"] as Dictionary
	var st := _main.station
	if no_body:
		_destroy(st)
	else:
		st.remove_cells(_shot(st))
	await _frames(30)
	_check(what + ": lost", not is_instance_valid(st) if no_body else not st.is_alive())
	var ship := want["ship"] as Dictionary
	var err := _main.save.write("quick")
	_check(what + ": saved", err == OK, SaveGame.last_error)
	await _free()

	var state := SaveGame.read(SaveGame.path_of("quick"))
	_check(what + ": the save reads back", state != null, SaveGame.last_error)
	if state == null:
		return
	StartScreen.shown = true
	Main.boot_state = state
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await _frames(3)
	_cmds = Commands.of(_main)
	_check(what + ": the station loads lost", is_instance_valid(_main.station) and not _main.station.is_alive())
	if not is_instance_valid(_main.station):
		await _free()
		return
	# Lane A reads the design back in a world; here it is handed in.
	var saved := SaveGame.restore_station(state)
	_main.station.keep_design(saved.get("design", {}) as Dictionary)
	_check(what + ": the save holds the design", _main.station.design == design, "%d / %d" % [_main.station.design.size(), design.size()])
	_make_world()
	_guard()._physics_process(110.0)
	await _frames(2)
	_check(what + ": not back before 120 s", not _main.station.is_alive())
	_guard()._physics_process(15.0)
	await _frames(30)
	_check_home(what, design, want["storage"] as Dictionary, want["factory"] as Dictionary, ship)
	await _free()


# --- ceilings ------------------------------------------------------------------------------

func _run_factory(st: Station, seconds: int) -> void:
	for i in seconds:
		st.tick_factory(1.0)


func _test_ceiling() -> void:
	var st := _main.station
	_quiet_stock(st)
	_check("ceiling: the store is bigger than the ceilings", st.capacity() > 1000.0, str(st.capacity()))
	st.storage[Economy.STEEL] = 1500.0
	st.storage[Economy.CRYSTAL] = 600.0
	st.storage[Economy.PARTS] = 497.0
	_run_factory(st, 200)
	_check("ceiling: parts stop at 500", st.amount(Economy.PARTS) == 500.0, str(st.amount(Economy.PARTS)))
	_quiet_stock(st)
	st.storage[Economy.STEEL] = 1200.0
	st.storage[Economy.CRYSTAL] = 998.0
	st.storage[Economy.PARTS] = 500.0
	st.storage[Economy.CRYSTAL_ORE] = 100.0
	_run_factory(st, 200)
	_check("ceiling: crystal stops at 1000", st.amount(Economy.CRYSTAL) == 1000.0, str(st.amount(Economy.CRYSTAL)))
	_quiet_stock(st)
	st.storage[Economy.STEEL] = 1200.0
	st.storage[Economy.IRON_ORE] = 100.0
	_run_factory(st, 200)
	_check("ceiling: steel has none", st.amount(Economy.STEEL) == 1250.0, str(st.amount(Economy.STEEL)))


# --- raids ---------------------------------------------------------------------------------

func _test_quiet_and_call() -> void:
	var rd := _main.raid
	_check("raid rule: peaceful and by the base's worth", rd.peaceful and rd.world_rule)
	for i in 360:
		rd._physics_process(10.0)
	_check("raid rule: an hour without a call brings none", rd.phase == RaidDirector.Phase.CALM and rd.raid_index == 0 and rd.raiders().is_empty(),
		"phase %d raid %d" % [rd.phase, rd.raid_index])
	_main.state.world_time = 3600.0
	_check("raid rule: a call at 1 h", _cmds.submit("local", "raid.call", {}, "ui").ok)
	var budget := rd.wave_budget
	var force := rd.wave_force.duplicate()
	rd.end_wave()
	rd.raid_index = 7
	_main.state.world_time = 360000.0
	_check("raid rule: a call at 100 h", _cmds.submit("local", "raid.call", {}, "ui").ok)
	_check("raid rule: the same raid at 1 h and 100 h", rd.wave_budget == budget and rd.wave_force == force,
		"%.2f %s / %.2f %s" % [budget, str(force), rd.wave_budget, str(rd.wave_force)])
	var t := Tuning.g()
	var worth := RaidBudget.worth(_main.station)
	var want := minf(t.raid_budget_start + t.raid_budget_per_10k * maxf(worth - t.raid_worth_free, 0.0) / 10000.0, t.raid_budget_cap)
	_check("raid rule: start plus the base's share", is_equal_approx(budget, want), "%.3f / %.3f" % [budget, want])


func _test_jump_away() -> void:
	var rd := _main.raid
	var keeper := _main.home_keeper
	var st := _main.station
	_quiet_stock(st)
	# No turrets: a raid resolved as numbers would be lost.
	var guns: Array[Vector3i] = []
	for i in st.grid.cells.size():
		var c := st.grid.coords(i)
		if st.grid.cells[i] != 0 and Modules.family_ids(Blocks.TURRET).has(st.grid.cells[i]):
			guns.append(c)
	st.remove_cells(guns)
	var storage := st.storage.duplicate()
	var blocks := st.grid.count
	for stage: String in ["warning", "wave"]:
		_check("away (%s): a call" % stage, rd.call_raid())
		if stage == "wave":
			rd._physics_process(11.0)
			_check("away (wave): the wave is there", rd.phase == RaidDirector.Phase.WAVE, str(rd.phase))
		keeper.leave(_main.home_root, st, rd)
		for i in 60:
			rd._physics_process(10.0)
		_check("away (%s): the raid is over" % stage, rd.phase == RaidDirector.Phase.CALM and rd.raiders().is_empty(), str(rd.phase))
		_check("away (%s): nothing looted, nothing taken" % stage,
			st.storage == storage and st.grid.count == blocks and keeper.pending().is_empty() and not keeper.lost,
			"%s %s" % [str(keeper.pending()), str(st.storage)])
		keeper.arrive()
		_check("away (%s): still so on arrival" % stage, st.storage == storage and st.grid.count == blocks and st.is_alive())


# --- ramming -------------------------------------------------------------------------------

func _hp(b: VoxelBody) -> float:
	var n := 0.0
	for i in b.grid.cells.size():
		if b.grid.cells[i] != 0:
			n += b.grid.hp[i]
	return n


## Flies `s` from 30 m along `dir` into `target` at 40 m/s.
func _ram(s: Ship, target: Vector3, dir: Vector3) -> void:
	s.global_position = target + dir * 30.0
	s.linear_velocity = -dir * 40.0
	s.angular_velocity = Vector3.ZERO
	s.reset_physics_interpolation()
	for i in 90:
		await physics_frame


## Returns {"neighbour": hit points lost by the flier, "station": ..., "his": ..., "hit": ...}.
func _ram_case(world: bool) -> Dictionary:
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	_cmds = Commands.of(_main)
	if world:
		_make_world()
	else:
		_main.raid.peaceful = true
	var st := _main.station
	var far := st.com_world() + Vector3(0.0, 200.0, 0.0)
	var ada := _main.seats.add_seat("agent:ada", PlayerSession.Kind.AGENT, "ada")
	var ship := _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, far))
	_main.seats.set_ship("agent:ada", ship)
	await _frames(5)
	var out := {}
	var mine := _hp(ship)
	var its := _hp(st)
	await _ram(ship, st.com_world(), st.global_basis.y.normalized())
	out["neighbour"] = mine - _hp(ship)
	out["station"] = its - _hp(st)
	# His ship into a neighbour that rests, far from the station.
	ship = _main.spawn_ship_here(Blueprints.player(), 0, Transform3D(Basis.IDENTITY, far + Vector3(300.0, 0.0, 0.0)))
	_main.seats.set_ship("agent:ada", ship)
	await _frames(5)
	mine = _hp(_main.player)
	its = _hp(ship)
	_main.player.ram_immune = false
	await _ram(_main.player, ship.com_world(), Vector3(0.0, 0.0, 1.0))
	out["his"] = mine - _hp(_main.player)
	out["hit"] = its - _hp(ship)
	await _free()
	return out


func _test_ram() -> void:
	var campaign := await _ram_case(false)
	_check("ram: in a campaign it hurts (the test can fail)",
		(campaign["neighbour"] as float) + (campaign["station"] as float) > 0.0 and (campaign["his"] as float) + (campaign["hit"] as float) > 0.0, str(campaign))
	var w := await _ram_case(true)
	_check("ram: a neighbour into the station: no damage", w["neighbour"] == 0.0 and w["station"] == 0.0, str(w))
	_check("ram: his ship into a neighbour: no damage", w["his"] == 0.0 and w["hit"] == 0.0, str(w))
