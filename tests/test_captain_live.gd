extends SceneTree
## Stage 4, lane C2 (docs/plan-sandbox-4-captains.md): his captains' ships in the system he is in. A ship goes from the data
## into space and back 50 times without losing a block, part, unit or hit point; a loss reaches the data once; an escort
## jumps with him; a save with ships out keeps them; guards join a counted raid. The captains' rules (lane C1) are a fake
## behind `CaptainLive`'s data functions.
## Run: godot --headless --fixed-fps 60 --path . -s tests/test_captain_live.gd
##   (CAPTAIN_ONLY=roundtrip|changed|hop|loss|attack|budget|escort|guard|raid|save|label runs one part)

const DT := 1.0 / 60.0


## `CaptainLive` over a hand-made crew instead of `Captains`.
class Crew extends CaptainLive:
	## captain id -> its `Captains.in_system` row, plus "sys" (-1 = wherever he is).
	var rows := {}
	## captain id -> captain
	var men := {}
	var seen_ids: Array[int] = []
	var lost_log: Array = []
	var guard_rows: Array[Dictionary] = []
	var fallen: Array[int] = []

	func _listed(sys: int) -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		for id: int in rows:
			var r := rows[id] as Dictionary
			if (r["sys"] as int) == -1 or (r["sys"] as int) == sys:
				out.append(r.duplicate(true))
		return out

	func _captain(id: int) -> Dictionary:
		return men.get(id, {}) as Dictionary

	func _crew() -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		for c: Dictionary in men.values():
			out.append(c)
		return out

	func _write_seen(id: int, snap: Dictionary) -> void:
		var e := Hangar.find(main.state, (men[id] as Dictionary)["ship"] as int)
		e["snap"] = snap.duplicate(true)
		e["sheet"] = Hangar.sheet_of(snap)
		seen_ids.append(id)

	## The ship left as it came: nothing is written, but the hop counts as seen.
	func _write_passed(id: int) -> void:
		seen_ids.append(id)

	func _write_lost(id: int, cause: String) -> void:
		Hangar.find(main.state, (men[id] as Dictionary)["ship"] as int)["state"] = Hangar.LOST
		lost_log.append([id, cause])

	func _guard_data() -> Array[Dictionary]:
		return guard_rows

	func guards_lost(ids: Array[int]) -> void:
		fallen.append_array(ids)


var _failed := 0
var m: Main
var crew: Crew


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	InputSetup.install()
	var only := OS.get_environment("CAPTAIN_ONLY")
	for part: Array in [["roundtrip", _test_roundtrip], ["changed", _test_data_changed], ["hop", _test_hop_end],
			["loss", _test_loss], ["attack", _test_attack], ["budget", _test_budget], ["label", _test_label],
			["guard", _test_guard], ["raid", _test_counted_raid], ["save", _test_save], ["escort", _test_escort_jump]]:
		if only == "" or only == part[0]:
			await _boot()
			await (part[1] as Callable).call()
			await MpBoot.free_main(m)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------

func _boot() -> void:
	var scratch := OS.get_user_data_dir().path_join("captain_live_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	m = await MpBoot.boot(self, 1, "home", scratch)
	m.raid.process_mode = Node.PROCESS_MODE_DISABLED   # no raiders unless a test brings them
	crew = Crew.new()
	crew.name = "CrewFake"
	crew.use_worker = false
	m.remove_child(m.crew)
	m.crew.queue_free()
	m.crew = crew
	m.add_child(crew)
	crew.setup(m)
	await _ticks(3)


func _ticks(n: int) -> void:
	for i in n:
		await physics_frame


## Runs until `cond` is true, at most `max_s` seconds.
func _until(cond: Callable, max_s: float) -> bool:
	var t := 0.0
	while t < max_s:
		if cond.call() as bool:
			return true
		await physics_frame
		t += DT
	return false


## A captain with a ship of class `cls` of his own on the list: cargo, goods, a fitted part and some damage. Returns his id.
func _man(id: int, cls := "freighter", kind := Captains.TRADE, damaged := true) -> int:
	var bp := Fleet.blueprint(cls, "shipwrights", id + 3)
	var s := m.spawn_ship_here(bp, Teams.PLAYER, Transform3D(Basis.IDENTITY, Vector3(2000 + id * 200, 800, 2000)))
	s.load_design((bp["grid"] as VoxelGrid).copy())
	var g := s.grid
	for part: Array in [["thruster_m", Blocks.THRUSTER_M], ["thruster_l", Blocks.THRUSTER_L]]:
		var at := Modules.anchors(g, part[1] as int)
		if not at.is_empty() and g.items.is_empty():
			g.items[g.coords(at[0])] = Items.make_id(part[0] as String, 1, Items.variants(part[0] as String)[0])
	var hurt := 0
	for i in g.cells.size():
		if damaged and hurt < 6 and g.cells[i] == Blocks.HULL:
			g.hp[i] = g.hp[i] * 0.5
			hurt += 1
	s.load_hold({Blocks.IRON: 7.0}, {Economy.STEEL: 33.0})
	var snap := m.save._ship_snapshot(s)
	s.queue_free()
	var ship_id := Hangar.store(m.state, snap, "Long Haul %d" % id, m.state.current_system, "", FactionKits.PLAYER)
	Hangar.find(m.state, ship_id)["state"] = Hangar.OUT
	crew.men[id] = {"id": id, "name": "Mara Voss %d" % id, "ship": ship_id, "order": {"kind": kind}, "leg": {}, "at": ""}
	return id


## His `in_system` row: by default passing through between the first two gates, a long hop.
func _row(id: int, kind := Captains.TRADE, more := {}) -> Dictionary:
	var gates := (m.system as SystemSpace).gates()
	var now := m.state.world_time
	var r := {"captain": id, "ship": (crew.men[id] as Dictionary)["ship"], "kind": kind, "hop": 0,
		"prev_sys": gates[0].to_system, "next_sys": gates[gates.size() - 1].to_system, "enter": now - 30.0, "leave": now + 300.0,
		"station": "", "roll": "", "carries": {}, "text": "to Quotis with 180 Alloy", "sys": m.state.current_system}
	r.merge(more, true)
	(crew.men[id] as Dictionary)["leg"] = {"from": r["station"], "to": r["station"], "hop": r["hop"]}
	crew.rows[id] = r
	return r


## Everything a listed ship is made of, out of its snapshot.
func _parts(ship_id: int) -> Dictionary:
	var r := SaveGame.restore_snapshot(Hangar.find(m.state, ship_id)["snap"] as Dictionary)
	var g := r["grid"] as VoxelGrid
	var d := r["design"] as VoxelGrid
	var hp := 0.0
	for i in g.cells.size():
		if g.cells[i] != Blocks.AIR:
			hp += g.hp[i]
	return {"blocks": g.count, "cells": g.cells, "rot": g.rot, "paint": g.paint, "items": g.items, "hp": hp,
		"design": d.cells, "design_items": d.items, "cargo": r["cargo"], "goods": r["goods"], "mode": r["mode"]}


func _diff(a: Dictionary, b: Dictionary) -> String:
	for k: String in a:
		if k == "hp":
			if absf((a[k] as float) - (b[k] as float)) > 0.01:
				return "hp %f -> %f" % [a[k], b[k]]
		elif a[k] != b[k]:
			return k
	return ""


func _ship_of(id: int) -> int:
	return (crew.men[id] as Dictionary)["ship"] as int


## Captain ships among the ships of the system (by the pilot they carry).
func _in_space() -> int:
	var n := 0
	for s in m.system.ships():
		if s.has_node(^"CaptainPilot"):
			n += 1
	return n


# --- tests -----------------------------------------------------------------------------------

func _test_roundtrip() -> void:
	var id := _man(1)
	var row := _row(id)
	var first := _parts(_ship_of(id))
	_check("roundtrip: the test ship has damage, cargo, goods and a fitted part",
			(first["cargo"] as Dictionary).size() == 1 and (first["goods"] as Dictionary).size() == 1
			and not (first["items"] as Dictionary).is_empty(), str([first["cargo"], first["goods"], first["items"]]))
	var bad := ""
	var most := 0
	for i in 50:
		crew.rows[id] = row
		crew.sync()
		var s := crew.ship_of(id)
		if s == null:
			bad = "round %d: no ship" % i
			break
		await _ticks(2)
		crew.sync()   # listed twice, there once
		most = maxi(most, _in_space())
		if i % 2 == 0:
			crew.store_all()   # as before a save
		crew.rows.erase(id)
		crew.sync()   # the data says the hop is over
		if crew.ship_of(id) != null:
			bad = "round %d: the ship stays" % i
			break
		var d := _diff(first, _parts(_ship_of(id)))
		if d != "":
			bad = "round %d: %s" % [i, d]
			break
		await _ticks(1)
	_check("roundtrip: 50 times data -> ship -> data, nothing lost or doubled", bad == "", bad)
	_check("roundtrip: never twice in space", most == 1, str(most))
	_check("roundtrip: the entry stays out with him", Hangar.find(m.state, _ship_of(id))["state"] == Hangar.OUT
			and m.state.hangar.size() == 1, str(m.state.hangar.size()))
	_check("roundtrip: none left in space", _in_space() == 0, str(_in_space()))
	# What happens to the real ship counts.
	crew.rows[id] = row
	crew.sync()
	var live := crew.ship_of(id)
	await _ticks(2)
	var hit := -1
	for i in live.grid.cells.size():
		if live.grid.cells[i] == Blocks.HULL:
			hit = i
			break
	if live.shield != null:
		live.shield.value = 0.0
	var hp_was := live.grid.hp[hit]
	live.damage_sphere(live.cell_world(hit), 0.4, 200.0, 1.0, 1.0, null)
	await _ticks(2)
	_check("roundtrip: the live ship takes a hit", live.grid.hp[hit] < hp_was, "%f %f shield %s" % [hp_was, live.grid.hp[hit],
			"none" if live.shield == null else str(live.shield.value)])
	live.load_hold({Blocks.IRON: 5.0}, live.goods)
	crew.rows.erase(id)
	crew.sync()
	var after := _parts(_ship_of(id))
	_check("roundtrip: damage taken in space is in the data", (after["hp"] as float) < (first["hp"] as float) - 1.0,
			"%f %f" % [first["hp"], after["hp"]])
	_check("roundtrip: so is the hold", (after["cargo"] as Dictionary)[Blocks.IRON] == 5.0, str(after["cargo"]))


func _test_data_changed() -> void:
	var id := _man(1)
	_row(id)
	crew.sync()
	await _ticks(2)
	var live := crew.ship_of(id)
	# Repaired on the list while it flies here: the data counts and the old hull is not written over it.
	var e := Hangar.find(m.state, _ship_of(id))
	var snap := (e["snap"] as Dictionary).duplicate(true)
	snap["goods"] = {Economy.STEEL: 3.0}
	e["snap"] = snap
	crew.store_all()
	_check("changed: a newer entry is not written over", (e["snap"] as Dictionary)["goods"][Economy.STEEL] == 3.0,
			str((e["snap"] as Dictionary)["goods"]))
	crew.sync()
	var again := crew.ship_of(id)
	_check("changed: the ship is built anew from it", again != null and again != live
			and again.goods.get(Economy.STEEL, 0.0) == 3.0, str(again))
	await _ticks(2)
	_check("changed: once", _in_space() == 1, str(_in_space()))
	# Taken back into the dock: gone at once, not both on the list as HERE and in space.
	e["state"] = Hangar.HERE
	await _ticks(2)
	_check("changed: a ship that is HERE again is not in space", _in_space() == 0, str(_in_space()))


func _test_hop_end() -> void:
	var through := _man(1)
	_row(through, Captains.TRADE, {"leave": m.state.world_time + 4.0})
	var docking := _man(2)
	_row(docking, Captains.TRADE, {"next_sys": -1, "station": "home", "leave": m.state.world_time + 4.0})
	crew.sync()
	await _ticks(2)
	var s := crew.ship_of(through)
	var gates := (m.system as SystemSpace).gates()
	var to := gates[gates.size() - 1].global_position
	var d0 := s.global_position.distance_to(to)
	_check("hop: it starts between the gates", d0 > 20.0 and s.global_position.distance_to(gates[0].global_position) > 5.0,
			str(d0))
	await _ticks(150)
	_check("hop: it flies towards the gate it leaves by", is_instance_valid(s) and s.global_position.distance_to(to) < d0 - 10.0,
			"%f %f" % [d0, s.global_position.distance_to(to) if is_instance_valid(s) else -1.0])
	await _ticks(100)
	_check("hop: gone when the hop is over", crew.ship_of(through) == null, "")
	_check("hop: written once", crew.seen_ids.count(through) == 1, str(crew.seen_ids))
	_check("hop: the docking one rests at the dock", crew.ship_of(docking) != null and crew.seen_ids.count(docking) == 1,
			str(crew.seen_ids))
	# The data now has him waiting in that dock: the leg is empty and he is no longer listed.
	crew.rows.clear()
	(crew.men[docking] as Dictionary)["leg"] = {}
	(crew.men[docking] as Dictionary)["at"] = "home"
	await _ticks(70)
	_check("hop: still there while he waits", crew.ship_of(docking) != null, "")
	(crew.men[docking] as Dictionary)["at"] = "elsewhere"
	await _ticks(70)
	_check("hop: gone once he is elsewhere", crew.ship_of(docking) == null and _in_space() == 0, str(_in_space()))
	# A hop that is over is not flown again.
	_row(through, Captains.TRADE, {"leave": m.state.world_time - 1.0})
	crew.sync()
	_check("hop: a hop that is over brings no ship", crew.ship_of(through) == null, "")


func _test_loss() -> void:
	var id := _man(1)
	_row(id)
	crew.sync()
	await _ticks(2)
	var s := crew.ship_of(id)
	s.destroy()
	await _ticks(70)
	crew.store_all()
	crew.sync()
	_check("loss: told once", crew.lost_log.size() == 1 and crew.lost_log[0][0] == id, str(crew.lost_log))
	_check("loss: nothing written after it", not crew.seen_ids.has(id), str(crew.seen_ids))
	_check("loss: not built again", crew.ship_of(id) == null, "")


func _test_attack() -> void:
	var id := _man(1, "frigate", Captains.TRADE, false)
	var row := _row(id, Captains.TRADE, {"roll": "attack"})
	var before := (m.system as SystemSpace).pirates().size()
	crew.sync()
	await _ticks(2)
	var space := m.system as SystemSpace
	var n := space.pirates().size() - before
	_check("attack: two to four pirates come for it", n >= 2 and n <= 4, str(n))
	var s := crew.ship_of(id)
	var aimed := 0
	var near := 0
	for c in space.get_children():
		var ai := c as PirateAI
		if ai != null and ai.target == s:
			aimed += 1
			near += 1 if ai.ship.global_position.distance_to(s.global_position) < 1700.0 else 0
	_check("attack: they are after it, from near", aimed == n and near == n, "%d %d" % [aimed, near])
	var ans := await _until(func() -> bool: return is_instance_valid(s) and crew.label_of(s).get("doing", "") != row["text"], 20.0)
	var doing := crew.label_of(s).get("doing", "") as String if is_instance_valid(s) else "gone"
	_check("attack: he fights or flees", ans and (doing == "fighting" or doing == "fleeing"), doing)
	# Gone and back on the same hop: no second attack.
	crew.rows.clear()
	crew.sync()
	crew.rows[id] = row
	if Hangar.find(m.state, _ship_of(id))["state"] == Hangar.OUT:
		var count := space.pirates().size()
		crew.sync()
		await _ticks(2)
		_check("attack: no second one on the same hop", crew.ship_of(id) != null and space.pirates().size() == count,
				"%d -> %d" % [count, space.pirates().size()])


func _test_budget() -> void:
	for i in 12:
		var id := _man(i + 1, "freighter")
		_row(id, Captains.TRADE, {"enter": m.state.world_time - 20.0 - float(i) * 20.0})
	crew.sync()
	await _ticks(2)
	_check("budget: they come one a tick, so no frame stalls", _in_space() >= 1 and _in_space() <= 3, str(_in_space()))
	await _ticks(10)
	_check("budget: at most eight ships live", _in_space() == 8 and crew.ships().size() == 8, str(_in_space()))
	var p := m.player.global_position
	var far := 0.0
	for s in crew.ships():
		far = maxf(far, s.global_position.distance_to(p))
	var nearer_left := 0
	for id: int in crew.rows:
		if crew.ship_of(id) == null and crew._place(crew.rows[id] as Dictionary).distance_to(p) < far - 100.0:
			nearer_left += 1
	_check("budget: the nearest first", nearer_left == 0, str(nearer_left))
	_check("budget: the rest stay data", m.state.hangar.size() == 12, str(m.state.hangar.size()))
	# Eight that set out in the same second on the same way.
	crew.rows.clear()
	crew.sync()
	await _ticks(2)
	var when := m.state.world_time
	for i in 8:
		_row(i + 1, Captains.TRADE, {"enter": when - 20.0, "leave": when + 600.0})
	crew.sync()
	await _ticks(10)
	var inside: Array[String] = []
	var live := crew.ships()
	for a in live.size():
		for b in range(a + 1, live.size()):
			var d := live[a].com_world().distance_to(live[b].com_world())
			if d < 0.5 * (live[a].built_m + live[b].built_m):
				inside.append("%d/%d %.0f m, %.0f and %.0f long" % [a, b, d, live[a].built_m, live[b].built_m])
	_check("budget: eight on the same way do not stand inside each other", live.size() == 8 and inside.is_empty(),
			"%d %s" % [live.size(), inside])


func _test_label() -> void:
	var id := _man(1)
	_row(id)
	crew.sync()
	await _ticks(2)
	var s := crew.ship_of(id)
	var l := crew.label_of(s)
	_check("label: ship and captain", l.get("name", "") == "Long Haul 1, Mara Voss 1", str(l))
	_check("label: what he does", l.get("doing", "") == "to Quotis with 180 Alloy", str(l))
	_check("label: the marker says it", Hud.captain_label(m, s).get("name", "") == l["name"], "")
	_check("label: his side", s.team == Teams.PLAYER and s.faction_id == "" and not Teams.hostile(m.player.team, s.team),
			str([s.team, s.faction_id]))
	_check("label: none for other ships", crew.label_of(m.player).is_empty(), str(crew.label_of(m.player)))


func _test_guard() -> void:
	var id := _man(1, "frigate", Captains.GUARD, false)
	_row(id, Captains.GUARD, {"prev_sys": -1, "next_sys": -1, "station": "home", "enter": 0.0, "leave": 0.0, "text": ""})
	crew.sync()
	await _ticks(2)
	var s := crew.ship_of(id)
	_check("guard: at home", s != null, "")
	if s == null:
		return
	await _ticks(600)
	var d := s.global_position.distance_to(m.station.com_world())
	_check("guard: circles the station at 300 to 600 m", d > 250.0 and d < 660.0, str(d))
	_check("guard: says so", crew.label_of(s).get("doing", "") == "on guard", str(crew.label_of(s)))
	var at := m.station.com_world() + (s.global_position - m.station.com_world()).normalized().rotated(Vector3.UP, 0.4) * 500.0
	var raider := Fleet.spawn(m.system, Blueprints.pirate(), Teams.PIRATES, "pirates", Transform3D(Basis.IDENTITY, at))
	(m.system as SystemSpace).pirates().append(raider)
	var full := raider.hull_fraction()
	var shield := raider.shield.value if raider.shield != null else 0.0
	var hurt := await _until(func() -> bool:
		return not is_instance_valid(raider) or not raider.alive or raider.hull_fraction() < full \
				or (raider.shield != null and raider.shield.value < shield), 40.0)
	_check("guard: fights a raider", hurt, "")


func _test_counted_raid() -> void:
	var a := _man(1, "frigate", Captains.GUARD, false)
	var sheet := Hangar.find(m.state, _ship_of(a))["sheet"] as Dictionary
	crew.guard_rows = [{"class": sheet["class"], "hp": 4000.0, "dps": 400.0, "shield": 600.0}]
	_check("raid: a guard row finds its ship", crew.guards()[0]["ship"] == _ship_of(a), str(crew.guards()))
	var keeper := m.home_keeper
	keeper.station = m.station   # it is set when he leaves home
	var storage := m.station.storage.duplicate()
	var lost := keeper.lost
	# A wave the station loses alone but not with a strong guard.
	var force := {ClassPower.RAIDER: 14}
	var bare := RaidSim.resolve_force(RaidSim.defence_of(m.station), force, 1)
	_check("raid: without guards no defenders in the answer", not bare.has("defenders_left"), str(bare.keys()))
	var r := keeper.resolve(1, 14, force)
	_check("raid: the guards fight", (r["pirates_left"] as int) < (bare["pirates_left"] as int), "%d %d" % [
			r["pirates_left"], bare["pirates_left"]])
	_check("raid: a guard that stands is not lost", crew.fallen.is_empty(), str(crew.fallen))
	crew.guard_rows = [{"class": sheet["class"], "hp": 10.0, "dps": 1.0, "shield": 0.0}]
	m.station.storage = storage
	keeper.lost = lost
	keeper.resolve(2, 14, force)
	_check("raid: a fallen guard is told by its hangar id", crew.fallen == [_ship_of(a)], str(crew.fallen))


func _test_save() -> void:
	var id := _man(1)
	_row(id)
	crew.sync()
	await _ticks(2)
	var live := crew.ship_of(id)
	live.load_hold({Blocks.IRON: 4.0}, live.goods)
	var state := m.save.capture()
	_check("save: the ships out are written first", crew.seen_ids.has(id), str(crew.seen_ids))
	var want := _parts(_ship_of(id))
	_check("save: with what happened to them", (want["cargo"] as Dictionary)[Blocks.IRON] == 4.0, str(want["cargo"]))
	var loaded := GameState.from_dict(JSON.parse_string(JSON.stringify(state.to_dict())) as Dictionary)
	var e := Hangar.find(loaded, _ship_of(id))
	_check("save: still out after loading", e.get("state", "") == Hangar.OUT and loaded.hangar.size() == 1, str(e.get("state")))
	m.state.hangar = loaded.hangar
	crew.sync()
	await _ticks(2)
	crew.store_all()
	var d := _diff(want, _parts(_ship_of(id)))
	_check("save: the loaded ship flies as it was saved", d == "" and _in_space() == 1, "%s %d" % [d, _in_space()])


func _test_escort_jump() -> void:
	Tuning.g().jump_spool_s = 0.3
	Tuning.g().jump_tunnel_min_s = 1.0
	var id := _man(1, "corvette", Captains.ESCORT, false)
	_row(id, Captains.ESCORT, {"prev_sys": -1, "next_sys": -1, "enter": 0.0, "leave": 0.0, "text": "", "sys": -1})
	crew.sync()
	await _ticks(5)
	var s := crew.ship_of(id)
	_check("escort: beside him", s != null and s.global_position.distance_to(m.player.global_position) < 200.0,
			"" if s == null else str(s.global_position.distance_to(m.player.global_position)))
	await _ticks(300)
	_check("escort: stays with him", s.global_position.distance_to(m.player.global_position) < 200.0,
			str(s.global_position.distance_to(m.player.global_position)))
	var first := _parts(_ship_of(id))
	var gal := m.state.galaxy
	var to := gal.other_end(gal.links_of(gal.home_id)[0], gal.home_id)
	var home := m.system
	m.jump._begin(to, true, Tuning.g().jump_spool_s)
	var tunnel_twice := 0
	for i in 1500:
		await physics_frame
		await process_frame
		if m.jump.state == JumpController.State.TUNNEL:
			tunnel_twice = maxi(tunnel_twice, _in_space())
		if i > 3 and m.jump.state == JumpController.State.IDLE:
			break
	_check("escort: the jump went through", m.state.current_system == to, str(m.state.current_system))
	_check("escort: written back when the jump starts", crew.seen_ids.count(id) >= 1, str(crew.seen_ids))
	await _ticks(10)
	s = crew.ship_of(id)
	_check("escort: with him on arrival", s != null and s.global_position.distance_to(m.player.global_position) < 250.0,
			"" if s == null else str(s.global_position.distance_to(m.player.global_position)))
	var left := 0
	for c in home.find_children("*", "Ship", true, false):
		if (c as Node).has_node(^"CaptainPilot"):
			left += 1
	_check("escort: none left behind, one here", left == 0 and _in_space() == 1, "%d %d %d" % [left, _in_space(), tunnel_twice])
	crew.store_all()
	var d := _diff(first, _parts(_ship_of(id)))
	_check("escort: the same ship after the jump", d == "", d)
