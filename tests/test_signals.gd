extends SceneTree
## Signals, relics, chart pieces and rumours (docs/plan-sandbox-9-signals.md, lane T1): rules and state, no scene.

const E := 10800
const CHANCE := {1: 0.30, 2: 0.30, 3: 0.40, 4: 0.40, 5: 0.50, 6: 0.50}
const PARTS := ["shield_l:4:relic", "cargo_l:4:relic", "laser_l:4:relic", "rail_l:4:relic", "thruster_l:4:relic"]

var _failed := 0


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_run.call_deferred()


func _check(name: String, ok: Variant, reason := "") -> void:
	var good := ok as bool
	if not good:
		_failed += 1
	print(("ok   " if good else "FAIL ") + name + ("" if good or reason == "" else " (%s)" % reason))


func _run() -> void:
	Settings.raid_pace = "normal"
	_same()
	_shares()
	_never()
	_positions()
	_done_and_part()
	_raid_pace()
	_cheap()
	_relics()
	_pieces()
	_reading()
	_stored_position()
	_in_the_way()
	_rumours()
	_rumour_once()
	_saves()
	_part_items()
	_fingerprints()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _copy(state: GameState) -> GameState:
	return GameState.from_dict(JSON.parse_string(JSON.stringify(state.to_dict())) as Dictionary)


## A time and system with a signal, of `kind` when one is asked for: [system, signal]. The clock of `state` is left there.
func _find(state: GameState, kind := "", trap := false) -> Array:
	for step in 400:
		state.world_time = 1000.0 + step * E
		for info in state.galaxy.systems:
			# Early in the system's epoch, so that there is time left.
			var sig := Signals.at(state, info.id)
			if not sig.is_empty() and (kind == "" or sig["kind"] == kind) and (not trap or sig["trap"] as bool) \
					and (sig["until"] as float) > state.world_time + 600.0:
				return [info.id, sig]
	return []


func _same() -> void:
	var a := GameState.new_game(7)
	var b := GameState.new_game(7)
	a.world_time = 50000.0
	b.world_time = 50000.0
	var first := {}
	for info in a.galaxy.systems:
		first[info.id] = str(Signals.at(a, info.id))
	Signals.forget()
	var same := true
	var any := 0
	for i in range(b.galaxy.systems.size() - 1, -1, -1):
		var s := str(Signals.at(b, i))
		same = same and s == (first[i] as String)
		any += 0 if s == "{ }" else 1
	_check("same answer in two fresh states, in any order", same and any > 10, str(any))
	var row := _find(a)
	var sig := row[1] as Dictionary
	_check("a signal says what it is", sig["id"] == "g%d_%d" % [row[0], Signals.epoch_of(a, row[0] as int)]
			and sig["system"] == row[0] and Signals.KINDS.has(sig["kind"]) and sig["pos"] is Vector3
			and sig["ring"] == a.galaxy.get_system(row[0] as int).ring and sig.has("seed") and sig.has("trap"), str(sig))
	_check("it is there for 100 to 170 minutes of its epoch", _spans(a))


func _spans(state: GameState) -> bool:
	var ok := true
	var seen := 0
	for info in state.galaxy.systems:
		if info.id == state.galaxy.home_id:
			continue
		state.world_time = 100000.0
		var start := Signals.epoch_of(state, info.id) * E - Signals.shift_of(state.galaxy, info.id)
		state.world_time = float(start)
		var sig := Signals.at(state, info.id)
		if sig.is_empty():
			continue
		seen += 1
		var length := (sig["until"] as float) - start
		ok = ok and length >= 6000.0 and length <= 10200.0
		state.world_time = (sig["until"] as float) - 1.0
		ok = ok and Signals.at(state, info.id).get("id", "") == sig["id"]
		state.world_time = sig["until"] as float
		ok = ok and Signals.at(state, info.id).is_empty()
	return ok and seen > 20


## The roll itself, without places, so that many epochs cost little.
func _shares() -> void:
	var have := {}
	var all := {}
	var kinds := {}
	var traps := 0
	var astray := false   # a trap that is no distress call
	for seed_value in range(1, 26):
		var state := GameState.new_game(seed_value)
		for ep in 100:
			for info in state.galaxy.systems:
				if info.id == state.galaxy.home_id:
					continue
				# The first second of this system's epoch.
				state.world_time = float((ep + 1) * E - Signals.shift_of(state.galaxy, info.id))
				var sig := Signals._roll(state, info.id)
				all[info.ring] = (all.get(info.ring, 0) as int) + 1
				if not sig.is_empty():
					have[info.ring] = (have.get(info.ring, 0) as int) + 1
					kinds[sig["kind"]] = (kinds.get(sig["kind"], 0) as int) + 1
					if sig["trap"] as bool:
						traps += 1
						astray = astray or sig["kind"] != "distress"
	var ok := true
	var text := ""
	for ring: int in CHANCE:
		var share := (have.get(ring, 0) as int) / float(all[ring] as int)
		text += "ring %d: %.3f  " % [ring, share]
		ok = ok and absf(share - (CHANCE[ring] as float)) < 0.015
	print("shares ", text)
	_check("the share per ring is near the plan's", ok, text)
	var trap_share := traps / float(maxi(kinds.get("distress", 0) as int, 1))
	print("kinds ", kinds, " traps of distress %.3f" % trap_share)
	_check("all five kinds occur", kinds.size() == 5, str(kinds))
	_check("about one distress call in four is a trap", absf(trap_share - 0.25) < 0.02 and not astray, str(trap_share))


func _never() -> void:
	var state := GameState.new_game(3)
	var home := true
	for ep in 60:
		state.world_time = float(ep * E)
		home = home and Signals.at(state, state.galaxy.home_id).is_empty()
	_check("never at home", home)
	var row := _find(state)
	state.shared = {"v": 1}
	var none := Signals.at(state, row[0] as int).is_empty() and Signals.relics(state).is_empty() \
			and Signals.known(state).is_empty() and Signals.add_piece(state).is_empty()
	for e in _outposts(state):
		none = none and Signals.rumour(state, e).is_empty()
	_check("nothing in the lasting world", none and state.finds.is_empty())


func _positions() -> void:
	var rolled := 0
	var placed := 0
	var clear := true
	var why := ""
	for seed_value in range(1, 11):
		var state := GameState.new_game(seed_value)
		state.world_time = 33000.0
		for info in state.galaxy.systems:
			if Signals._roll(state, info.id).is_empty():
				continue
			rolled += 1
			var sig := Signals.at(state, info.id)
			if sig.is_empty():
				continue
			placed += 1
			var pos := sig["pos"] as Vector3
			var def := SystemContent.describe(info, state.galaxy)
			var d := pos.distance_to(def.arrival)
			if d < 1500.0 or d > 3500.0 or not FactionSites._free(pos, def, FactionSites.lanes_of(def), [], []):
				clear = false
				why = "seed %d system %d: %.0f" % [seed_value, info.id, d]
	print("placed %d of %d rolled signals" % [placed, rolled])
	_check("1500 to 3500 m from the arrival, clear of all", clear, why)
	_check("nearly every signal finds a place", placed >= rolled * 0.99, "%d of %d" % [placed, rolled])
	var state := GameState.new_game(3)
	var row := _find(state)
	var pos := (row[1] as Dictionary)["pos"] as Vector3
	state.outposts.append({"id": "o%d_1" % row[0], "system": row[0], "name": "x", "pos": GridCodec.vec_out(pos)})
	var moved := Signals.at(state, row[0] as int)
	_check("and clear of his outposts", not moved.is_empty() and (moved["pos"] as Vector3).distance_to(pos) >= FactionSites.OUTPOST_M)
	state.outposts.clear()
	state.works.append({"id": "w1", "kind": "array", "system": row[0], "pos": GridCodec.vec_out(pos), "stage": 0})
	moved = Signals.at(state, row[0] as int)
	_check("and of his works", not moved.is_empty() and (moved["pos"] as Vector3).distance_to(pos) >= FactionSites.OUTPOST_M)


func _done_and_part() -> void:
	var state := GameState.new_game(5)
	var row := _find(state)
	var system := row[0] as int
	var sig := row[1] as Dictionary
	var id := sig["id"] as String
	_check("nothing kept of a fresh one", Signals.left(state, id).is_empty())
	Signals.keep(state, id, {"crates": 2})
	var got := Signals.left(state, id)
	got["crates"] = 9
	_check("half done is kept, as a copy", (Signals.left(state, id)["crates"] as int) == 2
			and Signals.at(state, system).get("id", "") == id)
	Signals.finish(state, id)
	_check("used up is gone for this epoch", Signals.at(state, system).is_empty() and Signals.left(state, id).is_empty())
	state.world_time = sig["until"] as float
	_check("and stays gone", Signals.at(state, system).is_empty())
	var ep := Signals.epoch_of(state, system)
	state.world_time = float((ep + 1) * E - Signals.shift_of(state.galaxy, system))
	Signals.keep(state, "g%d_%d" % [system, ep + 1], {"a": 1})
	Signals.prune(state)
	_check("pruned when the epoch is over", not (state.finds.get("done", {}) as Dictionary).has(id)
			and (state.finds["part"] as Dictionary).size() == 1, str(state.finds))
	state.world_time += E
	state.finds["rumours"] = {str(system): id}
	Signals.prune(state)
	_check("and nothing is left behind", state.finds.is_empty(), str(state.finds))


func _raid_pace() -> void:
	var state := GameState.new_game(3)
	var row := _find(state, "distress")
	for pace: String in ["off", "call"]:
		Settings.raid_pace = pace
		var sig := Signals.at(state, row[0] as int)
		_check("raid pace %s brings another kind" % pace, not sig.is_empty() and sig["kind"] != "distress"
				and not (sig["trap"] as bool) and sig["id"] == (row[1] as Dictionary)["id"], str(sig))
	Settings.raid_pace = "normal"
	_check("and it is a distress call again", Signals.at(state, row[0] as int)["kind"] == "distress")


func _cheap() -> void:
	var state := GameState.new_game(11)
	state.world_time = 70000.0
	Signals.relics(state)   # the five places are looked for once per galaxy
	var with_one := 0
	for info in state.galaxy.systems:
		with_one += 0 if Signals._roll(state, info.id).is_empty() else 1
	Signals.forget()
	Signals.relics(state)
	Signals.described = 0
	var t0 := Time.get_ticks_usec()
	for info in state.galaxy.systems:
		Signals.at(state, info.id)
	var cold := Time.get_ticks_usec() - t0
	var made := Signals.described
	t0 = Time.get_ticks_usec()
	for info in state.galaxy.systems:
		Signals.at(state, info.id)
	var warm := Time.get_ticks_usec() - t0
	print("127 systems: cold %.1f ms, again %.1f ms, %d systems built, %d with a signal" % [cold / 1000.0, warm / 1000.0, made, with_one])
	_check("a system is only built when it has a signal", made == with_one, "%d %d" % [made, with_one])
	_check("and then kept", Signals.described == made)


func _relics() -> void:
	var apart := true
	var clear := true
	var why := ""
	for seed_value in range(1, 26):
		var state := GameState.new_game(seed_value)
		var rows := Signals.relics(state)
		var systems := {}
		var lairs := Warlords._lairs(state.galaxy)
		var sites := {}
		for s in FactionSites.list(state) + FactionSites.finished(state):
			sites[s["system"]] = true
		apart = apart and rows.size() == 5
		for i in rows.size():
			var r := rows[i]
			var sys := r["system"] as int
			var info := state.galaxy.get_system(sys)
			apart = apart and info.ring >= 3 and info.ring <= 6 and r["ring"] == info.ring and not systems.has(sys) \
					and not lairs.has(sys) and not sites.has(sys) and r["index"] == i and r["id"] == "relic_%d" % i
			for l in state.galaxy.links_of(sys):
				apart = apart and not systems.has(state.galaxy.other_end(l, sys))
			systems[sys] = true
			var def := SystemContent.describe(info, state.galaxy)
			var pos := r["pos"] as Vector3
			var d := pos.distance_to(def.arrival)
			if d < 2000.0 or d > 4000.0 or not FactionSites._free(pos, def, FactionSites.lanes_of(def), [], []):
				clear = false
				why = "seed %d relic %d: %.0f" % [seed_value, i, d]
			apart = apart and Signals.relic_at(state, sys)["index"] == i
			var sig := Signals.at(state, sys)
			clear = clear and (sig.is_empty() or (sig["pos"] as Vector3).distance_to(pos) >= FactionSites.SITE_R * 2.0)
	_check("five per seed in rings 3 to 6, not adjacent, no lair, no site", apart)
	_check("2000 to 4000 m from the arrival, clear", clear, why)
	var a := GameState.new_game(9)
	var b := GameState.new_game(9)
	Signals.relics(a)
	Signals.forget()
	_check("the same for everybody", str(Signals.relics(a)) == str(Signals.relics(b)))
	_check("none where there is none", Signals.relic_at(a, a.galaxy.home_id).is_empty())
	var text := true
	var names: Array[String] = []
	for r in Signals.relics(a):
		names.append(r["name"] as String)
		var lines := r["lines"] as Array[String]
		text = text and lines.size() == 3 and Items.is_item(r["part"] as String) and not (r["found"] as bool) \
				and not (r["charted"] as bool) and r["read"] == 0
		for line in lines:
			var bad := line.length() > 140 or line.contains("\u2014") or line.begins_with("A ") or line.contains(". A ") \
					or line.contains("? A ")
			text = text and not bad
	_check("names and parts as the plan says", names == (["The Long Ark", "The Drowned Yard", "The Choir", "The Anvil",
			"The First Gate"] as Array[String]) and Signals.relics(a).map(func(r: Dictionary) -> String: return r["part"]) == PARTS)
	_check("three short log lines each", text)


func _pieces() -> void:
	var state := GameState.new_game(4)
	var hops := GalaxyMap.hops_from(state.galaxy, state.current_system, state.galaxy.systems.size())
	var order: Array[int] = []
	var ok := true
	for n in 15:
		var got := Signals.add_piece(state)
		var i := got["relic"] as int
		if n % 3 == 0:
			for r in Signals.relics(state):
				if not (r["charted"] as bool):
					ok = ok and (hops[Signals.relics(state)[i]["system"]] as int) <= (hops[r["system"]] as int)
			order.append(i)
		ok = ok and i == order[-1] and got["pieces"] == n % 3 + 1 and got["charted"] == (n % 3 == 2)
	_check("pieces go to the nearest relic not charted, three make a chart", ok and order.size() == 5, str(order))
	_check("none left gives nothing", Signals.add_piece(state).is_empty())
	var rows := Signals.known(state)
	var old := true
	for r in Signals.relics(state):
		old = old and r["charted"] as bool and rows.get(r["system"], "") == "Something old"
	_check("the map knows what is charted", old and rows.size() == 5, str(rows))
	var other := GameState.new_game(4)
	other.finds["relics"] = {str(order[0]): 5.0}
	var first := Signals.add_piece(other)
	_check("a found relic takes no pieces", first["relic"] != order[0], str(first))
	_check("and is on the map by name", Signals.known(other)[Signals.relics(other)[order[0]]["system"]] == Signals.relics(other)[order[0]]["name"])


func _reading() -> void:
	var state := GameState.new_game(4)
	state.world_time = 4000.0
	# Spot by spot, in any order: "read" has one bit for each.
	_check("any spot first", not Signals.read_spot(state, 2, 2) and Signals.relics(state)[2]["read"] == 4)
	_check("a spot counts once", not Signals.read_spot(state, 2, 2) and Signals.relics(state)[2]["read"] == 4)
	_check("two spots are not the last", not Signals.read_spot(state, 2, 0) and Signals.relics(state)[2]["read"] == 5
			and not (Signals.relics(state)[2]["found"] as bool))
	_check("the third opens it", Signals.read_spot(state, 2, 1) and Signals.relics(state)[2]["found"] as bool
			and (state.finds["relics"] as Dictionary)["2"] == 4000.0)
	_check("once only", not Signals.read_spot(state, 2, 1) and Signals.relics(state)[2]["read"] == 7)
	_check("no such relic or spot", not Signals.read_spot(state, 7, 0) and not Signals.read_spot(state, -1, 0)
			and not Signals.read_spot(state, 0, 3) and not Signals.read_spot(state, 0, -1)
			and Signals.relics(state)[0]["read"] == 0)


func _stored_position() -> void:
	var state := GameState.new_game(4)
	var row := _find(state)
	var system := row[0] as int
	var sig := row[1] as Dictionary
	var id := sig["id"] as String
	var at := (sig["pos"] as Vector3) + Vector3(12.0, 3.0, -7.0)
	Signals.keep(state, id, {"pos": GridCodec.vec_out(at)})
	_check("the stored place is handed out", (Signals.at(state, system)["pos"] as Vector3).is_equal_approx(at))
	_check("also after a save", (Signals.at(_copy(state), system)["pos"] as Vector3).is_equal_approx(at))


## An outpost record of his at `pos`.
func _outpost(state: GameState, system: int, pos: Vector3) -> void:
	state.outposts.append({"id": "o%d_1" % system, "system": system, "name": "Outpost", "pos": [pos.x, pos.y, pos.z]})


func _in_the_way() -> void:
	var state := GameState.new_game(4)
	var relic := Signals.relics(state)[1]
	var system := relic["system"] as int
	var pos := relic["pos"] as Vector3
	_check("a relic is in the way", Signals.in_the_way(state, system, pos + Vector3(800.0, 0.0, 0.0), 40.0))
	_check("a big thing further out too", Signals.in_the_way(state, system, pos + Vector3(950.0, 0.0, 0.0), 600.0))
	_check("not far off", not Signals.in_the_way(state, system, pos + Vector3(1000.0, 0.0, 0.0), 40.0))
	_check("not in another system", not Signals.in_the_way(state, state.galaxy.home_id, pos, 40.0))
	var shared := _copy(state)
	shared.shared = {"world": "x"}
	_check("nothing in the lasting world", not Signals.in_the_way(shared, system, pos, 40.0))
	# An old save: his outpost stands where the relic would be.
	var old := _copy(state)
	_outpost(old, system, pos + Vector3(200.0, 0.0, 0.0))
	var moved := Signals.relics(old)[1]["pos"] as Vector3
	_check("the relic moves away from his", moved.distance_to(pos + Vector3(200.0, 0.0, 0.0)) >= FactionSites.STATION_M,
			str(moved.distance_to(pos)))
	_check("always to the same place", Signals.relics(_copy(old))[1]["pos"] == moved
			and Signals.relic_at(old, system)["pos"] == moved)
	var def := SystemContent.describe(old.galaxy.get_system(system), old.galaxy)
	var from := moved.distance_to(def.arrival)
	_check("still as far out as a relic", from >= Signals.RELIC_M.x and from <= Signals.RELIC_M.y)
	_check("it is in the way where it is now", Signals.in_the_way(old, system, moved, 40.0))
	_check("the others stay", Signals.relics(old)[0]["pos"] == Signals.relics(state)[0]["pos"])
	# One of his further off moves nothing.
	var far := _copy(state)
	_outpost(far, system, pos + Vector3(FactionSites.STATION_M + 50.0, 0.0, 0.0))
	_check("one further off moves nothing", Signals.relics(far)[1]["pos"] == pos)


func _outposts(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for info in state.galaxy.systems:
		for e in DeepArray.stations(state, info.id):
			if (e["kind"] as int) == NpcStation.Kind.OUTPOST:
				out.append(e)
	return out


func _rumours() -> void:
	var state := GameState.new_game(6)
	state.world_time = 45000.0
	var posts := _outposts(state)
	var signals := 0
	var pieces := 0
	var ok := true
	var why := ""
	for ep in 6:
		state.world_time = 45000.0 + ep * E
		for e in posts:
			var r := Signals.rumour(state, e)
			if r.is_empty():
				continue
			if r["kind"] == "piece":
				pieces += 1
				ok = ok and r["price"] == 1500
				continue
			signals += 1
			var sys := r["system"] as int
			var here := Trade.system_of(e["id"] as String)
			var sig := Signals.at(state, sys)
			if sig.is_empty() or sys == here or (GalaxyMap.hops_from(state.galaxy, here, 4).get(sys, 99) as int) > 4 \
					or r["price"] != 200 * state.galaxy.get_system(sys).ring \
					or absf((r["left_s"] as float) - ((sig["until"] as float) - state.world_time)) > 1.0:
				ok = false
				why = "%s %s" % [e["id"], r]
	var share := pieces / float(maxi(pieces + signals, 1))
	print("rumours: %d signals, %d pieces (%.3f) at %d outposts" % [signals, pieces, share, posts.size()])
	_check("a signal within four gates, with price and time left", ok and signals > 50, why)
	_check("one time in five a chart piece", absf(share - 0.2) < 0.08, str(share))
	for kind: String in ["signal", "piece"]:
		var st := GameState.new_game(6)
		var post: Dictionary = {}
		for step in 40:
			st.world_time = 45000.0 + step * E
			for e in posts:
				if post.is_empty() and Signals.rumour(st, e).get("kind", "") == kind:
					post = e
			if not post.is_empty():
				break
		var r := Signals.rumour(st, post)
		st.credits = (r["price"] as int) - 1
		var refused := Signals.buy_rumour(st, post)
		_check("%s: not without the credits" % kind, refused != "" and st.credits == (r["price"] as int) - 1 and st.finds.is_empty(), refused)
		st.credits = 10000
		var said := Signals.buy_rumour(st, post)
		_check("%s: paid once" % kind, said == "" and st.credits == 10000 - (r["price"] as int), said)
		_check("%s: not bought twice" % kind, Signals.rumour(st, post).is_empty() and Signals.buy_rumour(st, post) != ""
				and st.credits == 10000 - (r["price"] as int))
		if kind == "signal":
			var sys := r["system"] as int
			_check("the map marks the system", (Signals.known(st).get(sys, "") as String).begins_with("Rumoured signal"), str(Signals.known(st)))
			st.world_time += r["left_s"] as float
			_check("until the signal is gone", not Signals.known(st).has(sys), str(Signals.known(st)))
		else:
			_check("the piece is his", (st.finds["pieces"] as Dictionary).size() == 1)
		st.world_time += E
		_check("%s: a new one next epoch" % kind, not Signals.rumour(st, post).is_empty())
	_check("only outposts tell", Signals.rumour(state, {"id": "s3_0", "kind": NpcStation.Kind.TRADE_POST}).is_empty()
			and Signals.rumour(state, {}).is_empty())


## He buys at every outpost there is: no signal he has marked is sold to him again.
func _rumour_once() -> void:
	var state := GameState.new_game(6)
	state.credits = 1000000
	var posts := _outposts(state)
	var sold := 0
	var twice := 0
	for ep in 6:
		state.world_time = 45000.0 + ep * E
		var named := {}
		for e in posts:
			var r := Signals.rumour(state, e)
			if r.get("kind", "") != "signal":
				continue
			Signals.buy_rumour(state, e)
			sold += 1
			twice += 1 if named.has(r["system"]) else 0
			named[r["system"]] = true
	_check("a marked signal is not sold by another outpost", sold > 30 and twice == 0, "%d of %d twice" % [twice, sold])


func _saves() -> void:
	var state := GameState.new_game(3)
	_check("a new game writes no finds", not state.to_dict().has("finds"))
	var row := _find(state)
	var id := (row[1] as Dictionary)["id"] as String
	state.world_time += 0.5
	Signals.keep(state, id, {"crates": [1, 2], "hp": 12.5})
	Signals.finish(state, "g%d_%d" % [row[0], Signals.epoch_of(state, row[0] as int) + 1])
	Signals.add_piece(state)
	Signals.read_spot(state, 1, 2)
	for i in 3:
		Signals.read_spot(state, 3, i)
	Signals.set_open(state, 3, [{"alloy": 40.0}, {}])
	state.finds["rumours"] = {str(row[0]): id}
	state.finds["sold"] = {"s4_1": 12}
	var copy := _copy(state)
	var again := _copy(copy)
	_check("a save round trip keeps them", JSON.stringify(copy.finds) == JSON.stringify(again.finds)
			and copy.finds.keys().size() == 8 and Signals.left(copy, id)["hp"] == 12.5
			and copy.finds["pieces"] == state.finds["pieces"] and copy.finds["read"] == state.finds["read"]
			and copy.finds["sold"] == state.finds["sold"] and copy.finds["rumours"] == state.finds["rumours"]
			and copy.finds["relics"] == state.finds["relics"] and copy.finds["done"] == state.finds["done"]
			and copy.finds["open"] == state.finds["open"], str(copy.finds))
	_check("whole numbers are ints again", (copy.finds["sold"] as Dictionary)["s4_1"] is int
			and (copy.finds["read"] as Dictionary)["1"] is int and str(Signals.at(copy, row[0] as int)) == str(Signals.at(state, row[0] as int)))
	_check("through SaveGame", _through_file(state))
	var junk := {"done": {"g1_2": "x", "g1_3": 4.0}, "part": {"g1_2": 3, "g1_3": {"a": 1.0}}, "pieces": {"0": 9.0, "x": 1, "8": 2, "1": "y"},
			"relics": [1], "read": {"2": -4.0}, "rumours": {"a": "g1_2", "3": 5, "4": "g4_0"}, "sold": {"s1_1": null}, "other": {},
			"open": {"1": [{"alloy": 3.0}], "9": [], "2": "x"}}
	_check("rubbish is left out", Signals.loaded(junk) == {"done": {"g1_3": 4.0}, "part": {"g1_3": {"a": 1.0}}, "pieces": {"0": 3},
			"read": {"2": 0}, "rumours": {"4": "g4_0"}, "open": {"1": [{"alloy": 3.0}]}}, str(Signals.loaded(junk)))
	_check("three spots and no more", Signals.loaded({"read": {"1": 12.0}}) == {"read": {"1": 7}})
	Signals.set_open(state, 3, [{}, {}])
	_check("emptied crates are forgotten", not state.finds.has("open") and Signals.open_of(state, 3).is_empty())
	_check("anything else is nothing", Signals.loaded(null).is_empty() and Signals.loaded(3).is_empty() and Signals.loaded("x").is_empty())
	var d := state.to_dict()
	d["finds"] = "nonsense"
	_check("a save with nonsense loads", GameState.from_dict(d).finds.is_empty())


func _through_file(state: GameState) -> bool:
	var dir := OS.get_environment("XDG_DATA_HOME").path_join("signals_saves")
	DirAccess.make_dir_recursive_absolute(dir)
	SaveGame.dir_override = dir
	var path := SaveGame.path_of("signals")
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify(state.to_dict()))
	f.close()
	var back := SaveGame.read(path)
	DirAccess.remove_absolute(path)
	DirAccess.remove_absolute(dir)
	SaveGame.dir_override = ""
	return back != null and JSON.stringify(back.finds) == JSON.stringify(_copy(state).finds)


func _part_items() -> void:
	var listed := false
	for base in Items.bases():
		listed = listed or Items.variants(base).has("relic")
	for f: String in ["", "shipwrights", "cranefolk", "salvagers", "lumen", "pirates"]:
		for ring in 7:
			for source: String in Items.SOURCES:
				for tier in Items.TIERS:
					for id in Items.pool(f, ring, source, tier):
						listed = listed or id.ends_with(":relic")
	_check("never in a variant list or a pool", not listed)
	var creative := GameState.new_creative(1)
	_check("not in the workshop", not Workshop.known(creative).any(func(id: String) -> bool: return id.ends_with(":relic")))
	var better := true
	var text := ""
	for id: String in PARTS:
		var base := id.get_slice(":", 0)
		var item := Items.parse(id)
		var best := 0.0
		for v in Items.variants(base):
			best = maxf(best, Items.composite(base, Items.derive(Items.make_id(base, 4, v))))
		var mine := Items.composite(base, Items.derive(id))
		text += "%s %.3f  " % [base, mine / best]
		better = better and item == {"base": base, "tier": 4, "variant": "relic"} and absf(mine / best - 1.12) < 0.01
		for row in Items.compare(id, Items.make_id(base, 0)):
			better = better and (row["better"] as int) >= 0
		var lines := Items.lines(id)
		better = better and Items.title(id) == "Purple %s, relic" % Items.base_name(base) and lines.size() >= 2 \
				and Items.value_cr(id) > 0 and Items.volume(id) > 0 and Items.fits(id, Items.block_of(base)) \
				and Items.sources(id) == (["Found at a relic, nowhere else"] as Array[String]) and not Items.available(id, "", 6, "craft")
	print("relic parts against the best purple: ", text)
	_check("about 12 % over the best purple, no drawback, like any part", better, text)
	_check("only these five", Items.make_id("cannon_m", 4, "relic") == "" and Items.make_id("shield_m", 4, "relic") == ""
			and Items.make_id("shield_l", 3, "relic") == "" and Items.make_id("shield_l", 0, "relic") == "")
	var state := GameState.new_game(1)
	state.item_plans.append(PARTS[0] as String)
	_check("no plan of one is loaded", _copy(state).item_plans.is_empty())


## Everything a player can ask and do leaves the factions, the economy and the galaxy alone.
func _fingerprints() -> void:
	var state := GameState.new_game(2)
	var before := [state.sim.fingerprint(), state.sim.econ.fingerprint(), state.galaxy.fingerprint()]
	var row := _find(state)
	state.credits = 100000
	for e in _outposts(state):
		Signals.buy_rumour(state, e)
	Signals.keep(state, (row[1] as Dictionary)["id"] as String, {"a": 1})
	Signals.finish(state, (row[1] as Dictionary)["id"] as String)
	Signals.add_piece(state)
	Signals.read_spot(state, 0, 0)
	Signals.known(state)
	_check("the simulation is untouched", before == [state.sim.fingerprint(), state.sim.econ.fingerprint(), state.galaxy.fingerprint()])
