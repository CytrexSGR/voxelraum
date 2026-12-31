extends SceneTree
## Warlords (docs/plan-sandbox-7-plunder.md, lane P2): five named pirates by the galaxy's seed, where they are, what is
## known of them, the ships in a system, the toll, the bounty and the part, the next name; and the nest the player destroys
## is down for the simulation too.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_warlords.gd

var _failed := 0
var _main: Main
var _said: Array[String] = []


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	SaveGame.dir_override = OS.get_user_data_dir().path_join("warlord_saves")
	_test_five()
	_test_save()
	_test_moves()
	_test_kill_and_successor()
	_test_toll_pay()
	_test_knowledge()
	_test_parts()
	_test_board_and_card()
	_test_hard()
	await _test_world()
	await _test_death()
	await _test_nest_down()
	print("failed: ", _failed)
	await _end()
	SaveGame.dir_override = ""
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _end() -> void:
	if _main != null and is_instance_valid(_main):
		await MpBoot.free_main(_main)
	_main = null
	current_scene = null
	Main.boot_state = null
	UiModal.reset()


func _boot(gs: GameState, system_id: int) -> void:
	await _end()
	gs.current_system = system_id
	gs.visit(system_id)
	Main.boot_state = gs
	_main = (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	current_scene = _main
	await _frames(3)
	_main.traffic.use_worker = false
	await _frames(4)
	_said.clear()
	_main.events.notify.connect(func(text: String, _level: int, _key: String) -> void: _said.append(text))


## A campaign as the save brings it back: through JSON, so numbers are floats and keys strings.
func _reload(gs: GameState) -> GameState:
	var d: Variant = JSON.parse_string(JSON.stringify(gs.to_dict()))
	return GameState.from_dict(d as Dictionary)


func _said_has(part: String) -> bool:
	for s in _said:
		if s.contains(part):
			return true
	return false


func _is_nest(gs: GameState, system_id: int) -> bool:
	return gs.galaxy.get_system(system_id).type == SystemInfo.Type.PIRATE_NEST


func _test_five() -> void:
	var names := {}
	var bys := {}
	for n in Warlords.NAMES:
		names[n] = true
	for n in Warlords.BYNAMES:
		bys[n] = true
	_check("forty names and forty by-names, each its own", names.size() == 40 and bys.size() == 40,
			"%d %d" % [names.size(), bys.size()])
	var bad := PackedStringArray()
	for seed_value: int in [1, 2, 3, 42, 100, 9999]:
		var gs := GameState.new_game(seed_value)
		var list := Warlords.list(gs)
		if list.size() != 5:
			bad.append("seed %d: %d" % [seed_value, list.size()])
		var seen_names := {}
		var seen_by := {}
		var lairs := {}
		for w in list:
			seen_names[w["name"]] = true
			seen_by[w["byname"]] = true
			lairs[w["lair"]] = true
			var ring := w["ring"] as int
			var lair := w["lair"] as int
			if not _is_nest(gs, lair) or ring < 3 or gs.galaxy.get_system(lair).ring != ring:
				bad.append("seed %d: lair %d ring %d" % [seed_value, lair, ring])
			var classes: Array = ["frigate", "cruiser"] if ring <= 4 else ["cruiser", "capital"]
			if not classes.has(w["class"]):
				bad.append("seed %d: %s in ring %d" % [seed_value, w["class"], ring])
			if (w["escorts"] as int) < 2 or (w["escorts"] as int) > 4:
				bad.append("seed %d: %d escorts" % [seed_value, w["escorts"]])
			if (w["bounty"] as int) < 5000 or (w["bounty"] as int) > 40000 or (w["toll"] as int) < 500 or (w["toll"] as int) > 4000:
				bad.append("seed %d: bounty %d toll %d" % [seed_value, w["bounty"], w["toll"]])
			var colours := w["colours"] as Array
			if colours.size() != 2 or (w["nest"] as String) == "":
				bad.append("seed %d: colours or nest" % seed_value)
		if seen_names.size() != list.size() or seen_by.size() != list.size() or lairs.size() != list.size():
			bad.append("seed %d: a name, by-name or lair twice" % seed_value)
	_check("five warlords, their nests from ring 3 on, each its own", bad.is_empty(), ", ".join(bad))
	_check("the toll rises with the ring", Warlords.toll(3) == 500 and Warlords.toll(6) == 4000
			and Warlords.toll(4) < Warlords.toll(5), "%d %d" % [Warlords.toll(3), Warlords.toll(6)])


func _test_save() -> void:
	var gs := GameState.new_game(1)
	gs.world_time = 100000.0
	var w := Warlords.list(gs)[1]
	Warlords.kill(gs, w["slot"] as int, true)
	Warlords.seen(gs, 0, 7)
	gs.world_time += 13.0 * 3600.0
	var back := _reload(gs)
	_check("the same five after save and load", str(Warlords.list(gs)) == str(Warlords.list(back)),
			"%s\n%s" % [Warlords.list(gs), Warlords.list(back)])
	_check("the sighting comes back", (Warlords.last_seen(back, 0).get("system", -1) as int) == 7,
			str(Warlords.last_seen(back, 0)))
	var fresh := GameState.new_game(1)
	Warlords.list(fresh)
	Warlords.where(fresh, Warlords.list(fresh)[0], 50000.0)
	_check("looking writes nothing into the save", fresh.warlords.is_empty(), str(fresh.warlords))


func _test_moves() -> void:
	var bad := PackedStringArray()
	for seed_value: int in [1, 3, 1234]:
		var gs := GameState.new_game(seed_value)
		for w in Warlords.list(gs):
			var lair := w["lair"] as int
			var ways := {}
			for l in gs.galaxy.links_of(lair):
				if (l["state"] as int) == Galaxy.Lane.OPEN:
					ways[gs.galaxy.other_end(l, lair)] = true
			var away := {}
			for k in 30 * 4:
				var t := float(k) * Warlords.STEP_S + 100.0
				var at := Warlords.where(gs, w, t)
				if at != Warlords.where(gs, w, t + Warlords.STEP_S - 200.0):
					bad.append("moved within a step")
				if k % 2 == 0 and at != lair:
					bad.append("%s not home at step %d" % [w["name"], k])
				if k % 2 == 1 and not (ways.has(at) or (ways.is_empty() and at == lair)):
					bad.append("%s off the lanes at step %d: %d" % [w["name"], k, at])
				if at == gs.galaxy.home_id:
					bad.append("%s at the home system" % w["name"])
				if k % 2 == 1:
					away[at] = true
			if ways.size() > 1 and away.size() < 2:
				bad.append("%s always takes the same lane" % w["name"])
	_check("thirty days of moves: home every second step, else one open lane away", bad.is_empty(),
			", ".join(bad.slice(0, 8)))
	var gs1 := GameState.new_game(1)
	var w1 := Warlords.list(gs1)[0]
	var found := Warlords.at(gs1, w1["lair"] as int, 10.0)
	_check("at() names who is in a system", found.any(func(x: Dictionary) -> bool: return x["slot"] == w1["slot"]), str(found))


func _test_kill_and_successor() -> void:
	var gs := GameState.new_game(1)
	gs.world_time = 1000.0
	var w := Warlords.list(gs)[2]
	var slot := w["slot"] as int
	var cr := gs.credits
	Warlords.seen(gs, slot, w["lair"] as int)
	var paid := Warlords.kill(gs, slot, true)
	_check("the bounty is paid on the kill", paid == (w["bounty"] as int) and gs.credits == cr + paid, "%d %d" % [paid, gs.credits - cr])
	_check("and once only", Warlords.kill(gs, slot, true) == 0 and gs.credits == cr + paid, str(gs.credits - cr))
	_check("the slot is empty for a while", Warlords.list(gs).size() == 4 and Warlords.of_slot(gs, slot).is_empty())
	_check("what was known of him is gone", Warlords.last_seen(gs, slot).is_empty())
	gs.world_time += Warlords.SUCCESSOR_S - 5.0
	_check("nobody new before twelve hours", Warlords.of_slot(_reload(gs), slot).is_empty())
	gs.world_time += 10.0
	var next := Warlords.of_slot(gs, slot)
	_check("after twelve hours another name takes the lair", not next.is_empty() and (next["name"] as String) != (w["name"] as String)
			and (next["byname"] as String) != (w["byname"] as String) and (next["lair"] as int) == (w["lair"] as int), "%s -> %s" % [w, next])
	_check("the successor is the same after a load", str(Warlords.of_slot(_reload(gs), slot)) == str(next))
	var other := Warlords.list(gs)[0]
	var cr2 := gs.credits
	Warlords.kill(gs, other["slot"] as int, false)
	_check("another pilot's kill pays nothing", gs.credits == cr2 and Warlords.of_slot(gs, other["slot"] as int).is_empty())


func _test_toll_pay() -> void:
	var gs := GameState.new_game(1)
	var w := Warlords.list(gs)[0]
	var slot := w["slot"] as int
	var price := w["toll"] as int
	gs.credits = price - 1
	var why := Warlords.pay(gs, slot)
	_check("too little money: refused, nothing taken", why != "" and gs.credits == price - 1 and not Warlords.paid(gs, slot), why)
	gs.credits = price + 30
	why = Warlords.pay(gs, slot)
	_check("paid: exactly the toll", why == "" and gs.credits == 30 and Warlords.paid(gs, slot), "%s %d" % [why, gs.credits])
	_check("paid twice: refused, nothing taken", Warlords.pay(gs, slot) != "" and gs.credits == 30, str(gs.credits))
	_check("paid survives a load", Warlords.paid(_reload(gs), slot))
	Warlords.leave(gs)
	_check("leaving the system ends the visit", not Warlords.paid(gs, slot))


func _test_knowledge() -> void:
	var gs := GameState.new_game(1)
	var w := Warlords.list(gs)[0]
	var slot := w["slot"] as int
	var lair := w["lair"] as int
	gs.world_time = 100.0
	gs.current_system = lair
	Warlords.observe(gs, false)
	_check("in his system: seen", (Warlords.last_seen(gs, slot).get("system", -1) as int) == lair, str(gs.warlords))
	var near := GalaxyMap.hops_from(gs.galaxy, lair, 3)
	var two := -1
	var three := -1
	for id: int in near:
		if (near[id] as int) == 2 and two < 0:
			two = id
		if (near[id] as int) == 3 and three < 0:
			three = id
	gs.warlords.clear()
	gs.current_system = two
	Warlords.observe(gs, false)
	_check("two gates away between steps: nothing", Warlords.last_seen(gs, slot).is_empty())
	Warlords.observe(gs, true)
	_check("two gates away as he moves: seen", (Warlords.last_seen(gs, slot).get("system", -1) as int) == lair, str(gs.warlords))
	gs.warlords.clear()
	gs.current_system = three
	Warlords.observe(gs, true)
	_check("three gates away: nothing", Warlords.last_seen(gs, slot).is_empty())
	# His deep array three gates off sees him there, step or not.
	gs.works.append({"id": "w1", "kind": "array", "system": three, "pos": [0, 0, 0], "yaw": 0.0, "stage": GreatWorks.STAGES, "goods": {}, "weld": 0,
		"to": "", "done": 0.0})
	Warlords.observe(gs, false)
	_check("in the reach of the deep array: seen", (Warlords.last_seen(gs, slot).get("system", -1) as int) == lair, str(gs.warlords))


func _test_parts() -> void:
	var low := {}
	var high := {}
	var bad := PackedStringArray()
	for seed_value in range(1, 61):
		var gs := GameState.new_game(seed_value)
		for w in Warlords.list(gs):
			var part := Items.parse(w["part"] as String)
			if part.is_empty():
				bad.append(str(w["part"]))
				continue
			var tier := part["tier"] as int
			var count: Dictionary = low if (w["ring"] as int) < 5 else high
			count[tier] = (count.get(tier, 0) as int) + 1
	_check("every warlord carries a part", bad.is_empty(), str(bad))
	_check("below ring 5 it is red", low.size() == 1 and low.has(3), str(low))
	var purple := float(high.get(4, 0) as int) / float((high.get(3, 0) as int) + (high.get(4, 0) as int))
	_check("from ring 5 on about four in ten are purple", high.size() == 2 and purple > 0.3 and purple < 0.5, "%s %.2f" % [high, purple])
	# What he carries is on his ship, and more of his mounts than one have a part.
	Fleet.warm_up()
	var gs1 := GameState.new_game(1)
	for w in Warlords.list(gs1):
		var bp := Warlords.blueprint(w, 0)
		var items := (bp["grid"] as VoxelGrid).items
		_check("%s (%s): the part is on the ship, with others" % [w["name"], w["class"]],
				items.values().has(w["part"]) and items.size() >= 3, str(items.values()))
		_check("%s: the same ship every time" % w["name"],
				(Warlords.blueprint(w, 0)["grid"] as VoxelGrid).items == items)


func _test_board_and_card() -> void:
	var gs := GameState.new_game(1)
	var post := {}
	for s in gs.galaxy.systems:
		for e in SystemContent.describe(s, gs.galaxy).stations:
			if post.is_empty() and (e["kind"] as int) == NpcStation.Kind.OUTPOST:
				post = e
	var board := MissionBoard.new()
	board.state = gs
	var line := board.wanted(post["id"] as String)
	_check("the board has a Wanted line without a sighting", (line.get("title", "") as String).begins_with("Wanted: ")
			and (line["title"] as String).ends_with("not seen yet") and (line["reward_cr"] as int) >= 5000, str(line))
	var w := Warlords.list(gs)[3]
	var here := Trade.system_of(post["id"] as String)
	Warlords.seen(gs, w["slot"] as int, here)
	line = board.wanted(post["id"] as String)
	_check("a warlord seen near by is the one listed", (line.get("slot", -1) as int) == (w["slot"] as int)
			and (line["title"] as String).ends_with("last seen at %s" % gs.galaxy.get_system(here).name), str(line))
	var card := "\n".join(Warlords.card_lines(gs, here))
	_check("a sighting of this moment reads as such", card.contains("seen just now"), card)
	_check("the card names the unit once", not card.contains("Cr Cr"), card)
	_check("the system card names him, with bounty and age", card.contains(w["name"] as String)
			and card.contains(Hud.format_credits(w["bounty"] as int)) and card.contains("seen"), card)
	_check("a system without a sighting has no line", Warlords.card_lines(gs, w["lair"] as int).is_empty()
			or (w["lair"] as int) == here)
	board.free()


## No factor on turret damage above 8 (more kills a player in one salvo); a capital warlord reaches as far as the
## guns that are fired at him, so his turrets take part.
func _test_hard() -> void:
	var high := PackedStringArray()
	for ring: int in Warlords.HARD:
		for cls: String in Warlords.HARD[ring]:
			if (Warlords.HARD[ring][cls] as Vector4).z > 8.0:
				high.append("ring %d %s" % [ring, cls])
	_check("no turret damage factor above 8", high.is_empty(), ", ".join(high))
	Fleet.warm_up()
	var holder := Node3D.new()
	root.add_child(holder)
	var seen := {}
	for seed_value in range(1, 20):
		var gs := GameState.new_game(seed_value)
		for w in Warlords.list(gs):
			var cls := w["class"] as String
			if seen.has(cls) or not (cls == "capital" or cls == "cruiser"):
				continue
			seen[cls] = true
			var ship := Fleet.spawn(holder, Warlords.blueprint(w, 0), Teams.PIRATES, "pirates", Transform3D.IDENTITY)
			var ai := PirateAI.new()
			Warlords.dress(ship, ai, w)
			ai.free()
			var ts := ship.get_node("TurretSystem") as TurretSystem
			var far := 0.0
			for k in ts.turret_count():
				if ts.def_of(k).id.begins_with("cannon"):
					far = maxf(far, ts.call("_range_of", k, ts.def_of(k)) as float)
			if cls == "capital":
				_check("a capital warlord's cannons reach as far as a rail", far >= 1300.0, str(far))
			else:
				_check("a cruiser warlord's cannons are the usual ones", far > 0.0 and far < 700.0, str(far))
	_check("both classes were looked at", seen.size() == 2, str(seen))
	holder.queue_free()


# --- in the world ----------------------------------------------------------------------------

func _watch() -> WarlordWatch:
	return WarlordWatch.of(_main)


## Waits until the ships of `slot` are all there (the worker builds them).
func _wait_for(slot: int) -> void:
	var w := Warlords.of_slot(_main.state, slot)
	for i in 1200:
		if _watch().ships_of(slot).size() == 1 + (w["escorts"] as int):
			return
		await process_frame


func _test_world() -> void:
	var gs := GameState.new_game(1)
	gs.world_time = 100.0
	var w := Warlords.list(gs)[0]
	var slot := w["slot"] as int
	await _boot(gs, w["lair"] as int)
	_check("the world has a watch", _watch() != null)
	await _wait_for(slot)
	var ships := _watch().ships_of(slot)
	_check("he and his escorts are in his system", ships.size() == 1 + (w["escorts"] as int), str(ships.size()))
	if ships.is_empty():
		return
	var lead := ships[0]
	var npc := _main.system.npc_ships()
	_check("radar and guns know them", ships.all(func(s: Ship) -> bool: return npc.has(s)))
	_check("his class, the pirates' side", lead.class_id == (w["class"] as String) and lead.faction_id == "pirates", lead.class_id)
	_check("a part is fitted", lead.grid.items.values().has(w["part"]), str(lead.grid.items.values()))
	var tag := Warlords.tag(lead)
	_check("the target panel knows his name and bounty", (tag.get("bounty", 0) as int) == (w["bounty"] as int) and (tag.get("name", "") as String) == (w["name"] as String)
			and _main.hud.target_title(lead) == (w["name"] as String).to_upper(), str(tag))
	var label := lead.get_node_or_null("WarlordLabel") as Label3D
	_check("his name stands over the ship", label != null and label.text.contains(w["name"] as String)
			and label.text.contains(w["byname"] as String), label.text if label != null else "no label")
	# A wingman of the player's leaves them alone while the toll stands.
	var wing := Fleet.spawn(_main.system, Fleet.blueprint("cruiser", "shipwrights", 3), Teams.PLAYER, "shipwrights",
		Transform3D(Basis.IDENTITY, lead.global_position + Vector3(0.0, 0.0, 700.0)))
	var pilot := NpcPilot.new()
	wing.add_child(pilot)
	pilot.setup(wing, NpcPilot.Mode.PATROL, null, 3)
	pilot.set_physics_process(false)
	pilot.join_battle(NpcPilot.Mode.ASSAULT, null)
	pilot.set("_armed_cached", true)
	var tgt := pilot.call("_pick_battle_target") as Ship
	_check("his wingman does not pick them", tgt == null or not ships.has(tgt), str(tgt))
	wing.free()   # no frame passes: he has not looked round yet
	var cmds := Commands.of(_main)
	var r := cmds.submit("local", "pay_toll", {}, "seat")
	_check("nothing to pay before he speaks", not r.ok, r.reason)
	# Out of reach: he has not seen the player yet.
	_move_player(lead.global_position + Vector3(Warlords.SEE_M + 800.0, 0, 0))
	await _frames(90)
	_check("beyond 4 km he says nothing", _watch().demand_slot() < 0 and not _said_has("Pay"), str(_said))
	_move_player(lead.global_position + Vector3(900.0, 0, 0))
	await _frames(90)
	_check("within 4 km he asks for the toll", _watch().demand_slot() == slot and _said_has(Hud.format_credits(w["toll"] as int)), str(_said))
	_check("the label counts the minute down", label.text.contains(Hud.format_credits(w["toll"] as int)), label.text)
	_check("toll line and label name the unit once", not label.text.contains("Cr Cr") and not _said_has("Cr Cr"),
			label.text + " | " + str(_said))
	var hull := _main.player.hull_fraction()
	await _frames(300)
	_check("he holds fire while the minute runs", _main.player.hull_fraction() == hull and lead.hull_fraction() == 1.0
			and _watch().mood_of(slot) == WarlordWatch.Mood.DEMAND, "%f %f" % [_main.player.hull_fraction(), lead.hull_fraction()])
	var away: Array = ships.map(func(s: Ship) -> int: return roundi(s.com_world().distance_to(lead.com_world())))
	_check("his escorts keep round him", away.all(func(d: int) -> bool: return d <= roundi(lead.length_m()) + 250), str(away))
	var index := TargetIndex.of(lead.get_parent())
	index.read_traits()
	_check("no gun of the player's picks them while the minute runs", ships.all(func(s: Ship) -> bool:
			return index.ships.has(s) and index.flags[index.ships.find(s)] & TargetIndex.USABLE == 0))
	_main.state.credits = 100
	r = cmds.submit("local", "pay_toll", {}, "seat")
	_check("pay_toll without the money is refused", not r.ok and _main.state.credits == 100, r.reason)
	_main.state.credits = 10000
	r = cmds.submit("local", "pay_toll", {}, "seat")
	_check("pay_toll takes the toll", r.ok and _main.state.credits == 10000 - (w["toll"] as int), "%s %d" % [r.reason, _main.state.credits])
	_check("and he says so", _watch().mood_of(slot) == WarlordWatch.Mood.PAID, str(_watch().mood_of(slot)))
	await _frames(int((Warlords.PAY_S + 10.0) * 60.0))
	_check("paid: nobody of his fires", _main.player.hull_fraction() == hull and _main.player.alive
			and _watch().mood_of(slot) == WarlordWatch.Mood.PAID, "%f" % _main.player.hull_fraction())
	_check("his own guns are held", ships.all(func(s: Ship) -> bool: return s.turret_mode == TurretSystem.Mode.DEFEND))
	# What the player did not aim leaves the truce alone: his turrets' stray rounds, his missiles' search, his captains.
	var cb := Combat.current
	var at := lead.com_world()
	cb.turret_hit = true
	cb.apply_hit(lead, at, Vector3.UP, Damage.Type.KINETIC, 1.0, 1.0, _main.player, Teams.PLAYER, at + Vector3.UP * 5000.0)
	cb.turret_hit = false
	await _frames(40)
	_check("a turret's stray round does not end the truce", _watch().mood_of(slot) == WarlordWatch.Mood.PAID)
	var mis := cb.missiles
	var from := at + Vector3(0, 0, 300.0)
	_check("a missile of the player's looks past him", not ships.has(mis._acquire(from, Vector3.FORWARD, Teams.PLAYER, 600.0)))
	lead.remove_meta(Warlords.TRUCE)
	_check("(and finds him without the truce)", ships.has(mis._acquire(from, Vector3.FORWARD, Teams.PLAYER, 600.0)))
	lead.set_meta(Warlords.TRUCE, true)
	var escort := CaptainLive.Pilot.new()
	escort.ship = _main.player
	_check("a captain's escort leaves him alone", not escort._hostile(lead))
	escort.free()
	_check("one line over him, his escort named as such", _main.hud.npc_label(_main, lead, true) == ""
			and _main.hud.npc_label(_main, ships[1], true).ends_with("Escort"), _main.hud.npc_label(_main, ships[1], true))
	# The player shoots anyway: the toll no longer counts.
	cb.apply_hit(lead, at, Vector3.UP, Damage.Type.KINETIC, 1.0, 1.0, _main.player, Teams.PLAYER, at + Vector3.UP * 5000.0)
	await _frames(40)
	_check("shooting him ends the truce for all of his", _watch().mood_of(slot) == WarlordWatch.Mood.HOSTILE
			and not lead.has_meta(Warlords.TRUCE))
	# Not paid.
	var gs2 := GameState.new_game(1)
	gs2.world_time = 100.0
	await _boot(gs2, w["lair"] as int)
	await _wait_for(slot)
	ships = _watch().ships_of(slot)
	_check("there again on the next visit", not ships.is_empty())
	if ships.is_empty():
		return
	_move_player(ships[0].global_position + Vector3(900.0, 0, 0))
	_main.player.toughness = 1000.0
	await _frames(90)
	_check("he asks again", _watch().demand_slot() == slot)
	await _frames(int(Warlords.PAY_S * 60.0) + 60)
	_check("the minute runs out: he attacks", _watch().mood_of(slot) == WarlordWatch.Mood.HOSTILE and _watch().demand_slot() < 0,
			str(_watch().mood_of(slot)))
	r = Commands.of(_main).submit("local", "pay_toll", {}, "seat")
	_check("too late to pay", not r.ok, r.reason)
	# The step change takes him to the next system; in a fight he stays.
	var gs3 := GameState.new_game(1)
	gs3.world_time = 100.0
	await _boot(gs3, w["lair"] as int)
	await _wait_for(slot)
	_main.state.world_time = Warlords.STEP_S + 10.0
	await _frames(120)
	_check("at the step he leaves for the next system", _watch().ships_of(slot).is_empty(), str(_watch().ships_of(slot).size()))


func _move_player(to: Vector3) -> void:
	_main.player.global_position = to
	_main.player.linear_velocity = Vector3.ZERO
	_main.player.reset_physics_interpolation()


func _test_death() -> void:
	var gs := GameState.new_game(1)
	gs.world_time = 100.0
	var w := Warlords.list(gs)[0]
	var slot := w["slot"] as int
	await _boot(gs, w["lair"] as int)
	await _wait_for(slot)
	var ships := _watch().ships_of(slot)
	if ships.is_empty():
		_check("he is there to die", false)
		return
	var lead := ships[0]
	_move_player(lead.global_position + Vector3(3000.0, 0, 0))
	var cr := _main.state.credits
	var lines := _main.state.chronicle.size()
	lead.last_hit_by = _main.player
	_main._on_ship_died(lead)
	await _frames(3)
	_check("bounty at once, with a notice", _main.state.credits == cr + (w["bounty"] as int)
			and _said_has(w["name"] as String) and _said_has(Hud.format_credits(w["bounty"] as int)), str(_said))
	var found := 0.0
	for n: Node in get_nodes_in_group("loot"):
		found += (n as LootContainer).goods.get(w["part"], 0.0) as float
	_check("his part drifts in a crate", found == 1.0, str(found))
	var told := false
	for i in range(lines, _main.state.chronicle.size()):
		told = told or (_main.state.chronicle[i]["text"] as String).contains(w["name"] as String)
	_check("the chronicle has it", told, str(_main.state.chronicle.slice(lines)))
	_check("he is dead in the state", Warlords.of_slot(_main.state, slot).is_empty())
	# The kill of a captain's ship is the player's too; a stranger's is not.
	var other := ships[1]
	_check("a stranger's kill is his own", not Plunder.side_of_player(_main, other))
	_main.crew._live[99] = {"ship": other}
	_check("a captain's kill counts for the player", Plunder.side_of_player(_main, other))
	_main.crew._live.erase(99)
	_main._on_ship_died(lead)
	_check("the bounty once", _main.state.credits == cr + (w["bounty"] as int), str(_main.state.credits - cr))


func _test_nest_down() -> void:
	var gs := GameState.new_game(1)
	gs.world_time = 500.0
	var w := Warlords.list(gs)[4]
	var lair := w["lair"] as int
	await _boot(gs, lair)
	var nest: NpcStation = null
	for st in _main.system.npc_stations():
		if st.station_id == w["nest"]:
			nest = st
	_check("the lair is a nest that stands", nest != null)
	if nest == null:
		return
	var down := _main.state.sim.timer("nest_down")
	_check("up for the simulation before", not down.has(lair))
	nest.destroyed.emit()
	await _frames(2)
	var until := _main.state.destroyed_npc.get(w["nest"], 0.0) as float
	_check("the nest the player destroyed is down for the simulation", down.has(lair) and (down[lair] as float) == until, str(down))
	_main.state.sim.t = until + 1.0
	_main.state.sim._respawn_nests()
	_check("and up again when it is rebuilt", not down.has(lair))
