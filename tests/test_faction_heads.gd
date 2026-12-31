extends SceneTree
## Faction heads H1 (docs/plan-heads.md, tests T1-T7): the node-free sim part.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --path . --script tests/test_faction_heads.gd

var _failed := 0
## Long runs; 48 as in the plan: `-- --hours=48`.
var _hours := 24.0
## `-- --only=save,messages` runs a part.
var _only: PackedStringArray = []


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


static func _f(v: Variant) -> float:
	return v as float


## Numbers of `data` may come back from JSON as floats.
static func _i(v: Variant) -> int:
	return roundi(v as float)


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--hours="):
			_hours = a.substr(8).to_float()
		elif a.begins_with("--only="):
			_only = a.substr(7).split(",")
	for t: String in ["off", "no_answer_equals_rules", "view_and_moves", "war_and_peace", "pact_and_betrayal", "call_to_arms", "weak_and_limits",
			"rubbish", "rule_outcomes", "messages", "save", "random_48h"]:
		if _only.is_empty() or _only.has(t):
			call("_test_" + t)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers ------------------------------------------------------------------------------------

func _sim(seed_value: int, heads := true) -> FactionSim:
	var s := FactionSim.fresh(Galaxy.generate(seed_value, Factions.all()), Factions.all())
	if heads:
		s.enable_heads()
	return s


func _ctx(rep := {}, player_system := -1) -> Dictionary:
	return {"home_defence": {"turrets": 5, "turret_cells": [] as Array[Vector3i], "unprotected_share": 1.0, "turret_eq": 5.0,
		"turret_eq_each": 1.0, "shield": 0.0}, "home_external": false, "player_system": player_system,
		"rep": rep, "pirate_level": 0}


func _run_to(sim: FactionSim, until: float, ctx: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	while sim.t + Tuning.g().sim_tick_s <= until + 0.001:
		out.append_array(sim.tick(ctx))
	return out


func _without_heads(sim: FactionSim) -> String:
	var d := sim.to_dict()
	d.erase("heads")
	return JSON.stringify(d)


## Two heads that share a border on seed 1.
func _pair(sim: FactionSim) -> Array[String]:
	for k: Variant in sim.contacts:
		var ab := str(k).split("|")
		return [ab[0], ab[1]]
	return ["cranefolk", "salvagers"]


func _third(a: String, b: String) -> String:
	for f: String in FactionHeads.HEADS:
		if f != a and f != b:
			return f
	return ""


func _find(h: FactionHeads, fid: String, move: String, x := "") -> bool:
	for m in h.legal_moves(fid):
		if m["move"] == move and m["x"] == x:
			return true
	return false


func _peace(sim: FactionSim, a: String, b: String, value: float) -> void:
	var r := sim.relations[FactionSim.pair_key(a, b)] as Dictionary
	r["state"] = FactionSim.Rel.PEACE
	r["value"] = value
	r["since"] = sim.t


## join needs a contact of its own; seed 1 need not give this pair one.
func _contact(sim: FactionSim, a: String, b: String) -> void:
	var key := FactionSim.pair_key(a, b)
	if not sim.contacts.has(key):
		sim.contacts[key] = {"hops": 1, "lanes": 1}


func _calls(h: FactionHeads) -> int:
	var n := 0
	for o: Variant in h.data["offers"] as Array:
		if str((o as Dictionary)["kind"]) == "call":
			n += 1
	return n


func _types(hs: Array[Dictionary]) -> Array:
	var out: Array = []
	for x in hs:
		out.append(x["type"])
	return out


func _forget_cooldowns(h: FactionHeads) -> void:
	(h.data["cool"] as Dictionary).clear()


# --- tests --------------------------------------------------------------------------------------

func _test_off() -> void:
	var sim := _sim(1, false)
	_run_to(sim, 3600.0, _ctx())
	_check("T1 heads off: no heads object, no save key", sim.heads == null and not sim.to_dict().has("heads"))


func _test_no_answer_equals_rules() -> void:
	for sd: int in [1, 2, 3]:
		var a := _sim(sd, false)
		var b := _sim(sd)
		var ha := _run_to(a, _hours * 3600.0, _ctx())
		var hb := _run_to(b, _hours * 3600.0, _ctx())
		_check("T2 seed %d: heads on without any answer gives the same happenings" % sd, JSON.stringify(ha) == JSON.stringify(hb),
			"%d vs %d" % [ha.size(), hb.size()])
		_check("T2 seed %d: and the same sim state" % sd, _without_heads(a) == _without_heads(b))
		_check("T2 seed %d: questions were asked" % sd, _i(b.heads.data["seq"]) > roundi(_hours), str(b.heads.data["seq"]))


func _test_view_and_moves() -> void:
	var sim := _sim(1)
	_run_to(sim, 600.0, _ctx())
	var biggest := 0
	for f: String in FactionHeads.HEADS:
		biggest = maxi(biggest, JSON.stringify(sim.heads.view(f)).to_utf8_buffer().size())
		var moves := sim.heads.legal_moves(f)
		_check("%s: hold is move 1" % f, str(moves[0]["move"]) == "hold" and _i(moves[0]["n"]) == 1)
	_check("T7 view under 2 kB", biggest < 2048, str(biggest))
	_check("lumen and pirates have no head", sim.heads.legal_moves("lumen").is_empty() and sim.heads.legal_moves("pirates").is_empty())


func _test_war_and_peace() -> void:
	var sim := _sim(1)
	var h := sim.heads
	var p := _pair(sim)
	var a := p[0]
	var b := p[1]
	_peace(sim, a, b, 0.0)
	_check("T3 declare_war legal at peace, value 0", _find(h, a, "declare_war", b))
	_peace(sim, a, b, 20.0)
	_check("T3 declare_war illegal above value 10", not _find(h, a, "declare_war", b))
	_check("T3 an illegal move is refused and changes nothing", h.apply(a, "declare_war", b, "x") != "" and not sim.at_war(a, b))
	_peace(sim, a, b, 0.0)
	_check("T3 declare_war applies", h.apply(a, "declare_war", b, "Out.") == "" and sim.at_war(a, b)
		and sim.relation(a, b) == _i(Tuning.g().war_at))
	_check("T3 no peace offer in the first war_min_h", not _find(h, a, "offer_peace", b))
	_check("press legal at war", _find(h, a, "press", b))
	h.apply(a, "press", b, "")
	_check("press shortens the interval", is_equal_approx(h.interval_mult(FactionSim.pair_key(a, b)), 0.75))
	h.apply(b, "dig_in", a, "")
	_check("both stances multiply", is_equal_approx(h.interval_mult(FactionSim.pair_key(a, b)), 0.75 * 1.5))
	sim.t += Tuning.g().war_min_h * 3600.0 + 10.0
	_check("T3 offer_peace legal after war_min_h", _find(h, a, "offer_peace", b))
	_check("offer_peace applies and stays a war until answered", h.apply(a, "offer_peace", b, "Enough.") == "" and sim.at_war(a, b))
	_check("the asked side can accept or refuse", _find(h, b, "accept", a) and _find(h, b, "refuse", a))
	h.apply(b, "accept", a, "Fine.")
	_check("accepted peace is today's truce", sim.rel_state(a, b) == FactionSim.Rel.TRUCE and _i(h.data["stats"]["accepted_peace"]) == 1)


func _test_pact_and_betrayal() -> void:
	var sim := _sim(1)
	var h := sim.heads
	var p := _pair(sim)
	var a := p[0]
	var b := p[1]
	var c := _third(a, b)
	_peace(sim, a, b, 0.0)
	_check("T3 offer_pact legal", h.apply(a, "offer_pact", b, "Together?") == "")
	h.apply(b, "accept", a, "Yes.")
	_check("T3 pact made, pair stays PEACE, value at least 30", h.has_pact(a, b) and sim.rel_state(a, b) == FactionSim.Rel.PEACE
		and sim.relation(a, b) >= 30)
	_check("trade: income x1.05 for both, not for the third", is_equal_approx(h.income_mult(a), 1.05)
		and is_equal_approx(h.income_mult(b), 1.05) and is_equal_approx(h.income_mult(c), 1.0))
	_check("one pact each", not _find(h, c, "offer_pact", a) and not _find(h, a, "offer_pact", c))
	_check("no war on the partner", not _find(h, a, "declare_war", b))
	_check("T3 end_pact and betray are illegal at once", not _find(h, a, "end_pact", b) and not _find(h, a, "betray", b))
	_forget_cooldowns(h)
	_peace(sim, a, c, 0.0)
	_peace(sim, b, c, 0.0)
	_contact(sim, b, c)
	if _find(h, c, "declare_war", a):
		h.apply(c, "declare_war", a, "Ours now.")
		_check("an attacked partner calls", _find(h, b, "join", c) and _find(h, b, "stay_out", c))
		h.apply(b, "join", c, "Coming.")
		_check("join starts a war of its own", sim.at_war(b, c) and h.has_pact(a, b))
	sim.t += 2.0 * 3600.0 + 10.0
	_forget_cooldowns(h)
	_check("T3 betray legal after 2 h", _find(h, a, "betray", b))
	h.apply(a, "betray", b, "Nothing personal.")
	_check("betrayal: pact gone, war, value -80", not h.has_pact(a, b) and sim.at_war(a, b) and sim.relation(a, b) == -80)
	_peace(sim, a, c, 0.0)
	_forget_cooldowns(h)
	(h.data["cool"] as Dictionary)["betrayer:" + a] = sim.t
	_check("no pact for 12 h after a betrayal", not _find(h, a, "offer_pact", c))


## A call to arms is good only while the ally's war lasts; join needs peace and contact, like a war of one's own.
func _test_call_to_arms() -> void:
	var sim := _sim(1)
	var h := sim.heads
	var p := _pair(sim)
	var a := p[0]
	var b := p[1]
	var c := _third(a, b)
	_peace(sim, a, b, 0.0)
	h.apply(a, "offer_pact", b, "")
	h.apply(b, "accept", a, "")
	_peace(sim, a, c, 0.0)
	_peace(sim, b, c, 0.0)
	_contact(sim, b, c)
	sim.force_war(c, a)
	h._call(a, c)
	_check("call: join and stay_out while the ally is at war", h.has_pact(a, b) and _find(h, b, "join", c)
		and _find(h, b, "stay_out", c), str(h.legal_moves(b)))
	(sim.relations[FactionSim.pair_key(b, c)] as Dictionary)["state"] = FactionSim.Rel.TRUCE
	_check("call: no join during a truce of one's own", not _find(h, b, "join", c) and _find(h, b, "stay_out", c))
	_peace(sim, b, c, 0.0)
	sim.contacts.erase(FactionSim.pair_key(b, c))
	_check("call: no join without contact", not _find(h, b, "join", c) and _find(h, b, "stay_out", c))
	_contact(sim, b, c)
	_peace(sim, a, c, 0.0)
	sim._refresh_wars()
	_check("call: the ally's war is over, neither answer is left", not _find(h, b, "join", c) and not _find(h, b, "stay_out", c),
		str(h.legal_moves(b)))
	_check("call: join for a finished war is refused, no war", h.apply(b, "join", c, "") != "" and not sim.at_war(b, c))
	sim.tick(_ctx())
	_check("call: and the call is dropped, the pact stays", _calls(h) == 0 and h.has_pact(a, b), str(h.data["offers"]))


func _test_weak_and_limits() -> void:
	var sim := _sim(1)
	var h := sim.heads
	var p := _pair(sim)
	var a := p[0]
	var b := p[1]
	_peace(sim, a, b, 0.0)
	var st := sim.faction_state(b)
	var keep := st.start_power
	st.start_power = st.power() / 0.5
	_check("T5 nobody declares war on a weak faction", not _find(h, a, "declare_war", b))
	st.start_power = keep
	h.apply(a, "declare_war", b, "")
	var c := _third(a, b)
	_peace(sim, a, c, 0.0)
	_check("T5 one war of its own choice, one big move per 2 h", not _find(h, a, "declare_war", c))


func _test_rubbish() -> void:
	var sim := _sim(1)
	_run_to(sim, 700.0, _ctx())
	var h := sim.heads
	var ask := h.open_ask()
	_check("a question is open", not ask.is_empty() and str(ask.get("system", "")) != "", str(ask.keys()))
	var before := _without_heads(sim)
	var seq := _i(ask.get("seq", 0))
	var bad: Array[Dictionary] = [{}, {"seq": seq}, {"seq": seq + 5, "move": 1}, {"seq": seq, "move": 99}, {"seq": seq, "move": "1"},
		{"seq": seq, "move": -3}, {"seq": seq, "move": 1.5}, {"seq": "x", "move": 1}, {"seq": seq, "move": [1]}]
	var all_refused := true
	for d in bad:
		if h.answer(d) == "":
			all_refused = false
	_check("T4 rubbish answers are refused", all_refused)
	_check("T4 and change nothing", _without_heads(sim) == before)
	var late := {"seq": seq, "move": 1}
	sim.t += 400.0
	_check("T4 too old is refused", h.answer(late) != "")
	sim.t -= 400.0
	_check("a good answer is taken", h.answer({"seq": seq, "move": 1, "say": "[b]hi[/b]\n" + "x".repeat(500)}) == "")
	sim.tick(_ctx())
	_check("the head is fresh after it", h.fresh(str(ask["faction"])))


func _test_rule_outcomes() -> void:
	var sim := _sim(1)
	var h := sim.heads
	var p := _pair(sim)
	var a := p[0]
	var b := p[1]
	var key := FactionSim.pair_key(a, b)
	_peace(sim, a, b, -60.0)
	_check("no fresh head: the rule is not postponed", not h.defer(key, "war"))
	(h.data["fresh"] as Dictionary)[a] = sim.t
	(h.data["fresh"] as Dictionary)[b] = sim.t
	_check("a fresh head postpones the war", h.defer(key, "war"))
	var asked := str((h.data["deferred"] as Dictionary)[key]["who"])
	var other := b if asked == a else a
	_check("the asked side gets the two answers", _find(h, asked, "hold_back", other) and _find(h, asked, "let_it_come", other))
	h.apply(asked, "hold_back", other, "")
	_check("hold_back raises the value by 15", sim.relation(a, b) == _i(Tuning.g().war_at) + 15)
	_peace(sim, a, b, -60.0)
	_check("asked only once per 4 h", not h.defer(key, "war"))
	_forget_cooldowns(h)
	_check("postponed again", h.defer(key, "war"))
	sim.t += 700.0
	(h.data["fresh"] as Dictionary)[a] = sim.t
	(h.data["fresh"] as Dictionary)[b] = sim.t
	_check("after 600 s without an answer the rule happens", not h.defer(key, "war"))
	sim.force_war(a, b)
	_forget_cooldowns(h)
	_check("a fresh head postpones the truce", h.defer(key, "truce"))
	asked = str((h.data["deferred"] as Dictionary)[key]["who"])
	other = b if asked == a else a
	h.apply(asked, "fight_on", other, "")
	_check("fight_on keeps the war", h.defer(key, "truce") and sim.at_war(a, b))
	sim.t += Tuning.g().heads_war_max_h * 3600.0
	(h.data["fresh"] as Dictionary)[a] = sim.t
	sim.tick(_ctx())
	_check("but no war passes 4 h", not sim.at_war(a, b))


func _test_messages() -> void:
	var sim := _sim(1)
	var h := sim.heads
	var p := _pair(sim)
	var a := p[0]
	var b := p[1]
	sim.force_war(a, b)
	var near := sim.owned_ids(b)[0]
	sim.tick(_ctx({a: 0, b: 0}, near))
	_check("T8 ask_player legal at war near the enemy", _find(h, a, "ask_player", b), str(h.legal_moves(a)))
	_check("sell_peace only when hostile", not _find(h, a, "sell_peace"))
	h.apply(a, "ask_player", b, "Help us.")
	var msgs := h.open_messages("local")
	_check("one open message with terms from the game", msgs.size() == 1 and str(msgs[0]["terms"]) != ""
		and (msgs[0]["choices"] as Array).size() == 3)
	_check("only one open message", not _find(h, b, "ask_player", a))
	var id := _i(msgs[0]["id"])
	_check("an unknown choice does nothing", not (h.reply(id, "steal")["ok"] as bool))
	var r := h.reply(id, "tell")
	_check("Tell the enemy: -8 with the asker, +5 with the enemy", (r["ok"] as bool) and _i(r["rep"][a]) == -8 and _i(r["rep"][b]) == 5)
	_check("a second click does nothing", not (h.reply(id, "tell")["ok"] as bool))
	sim.tick(_ctx({a: -40}, near))
	_forget_cooldowns(h)
	_check("sell_peace legal when hostile", _find(h, a, "sell_peace"))
	h.apply(a, "sell_peace", "", "Pay.")
	var m2 := h.open_messages("local")
	_check("price 200 + 20 x abs(rep)", m2.size() == 1 and _i(m2[0]["price"]) == 1000)
	sim.t += 700.0
	_check("expired: gone, no effect", h.open_messages("local").is_empty() and not (h.reply(_i(m2[0]["id"]), "pay")["ok"] as bool))
	sim.tick(_ctx({a: 0}, near))
	(h.data["rep_thanked"] as Dictionary)[a] = -10
	(h.data["cool"] as Dictionary).clear()
	_check("thank_player after rep +6", _find(h, a, "thank_player"))


func _test_save() -> void:
	var a := _sim(1)
	var p := _pair(a)
	_peace(a, p[0], p[1], 0.0)
	a.heads.apply(p[0], "offer_pact", p[1], "Together?")
	a.heads.apply(p[1], "accept", p[0], "Yes.")
	var c := _third(p[0], p[1])
	a.force_war(c, p[0])
	_run_to(a, 120.0, _ctx({c: 0}, a.owned_ids(p[0])[0]))
	a.heads.apply(c, "ask_player", p[0], "Help.")
	a.heads.responder = func(_ask: Dictionary) -> Dictionary: return {}
	var text := JSON.stringify(a.to_dict())
	var off := FactionSim.from_dict(JSON.parse_string(text) as Dictionary)
	var g := Galaxy.generate(1, Factions.all())
	for i in g.systems.size():
		g.systems[i].faction = a.galaxy.systems[i].faction
	off.bind(g)
	_check("T6 loaded with heads off: no heads, block kept and written back", off.heads == null and off.to_dict().has("heads")
		and JSON.stringify(off.to_dict()["heads"]) == JSON.stringify((JSON.parse_string(text) as Dictionary)["heads"]))
	off.enable_heads()
	_check("T6 switched on again: the pact and the message are there", off.heads.has_pact(p[0], p[1])
		and off.heads.open_messages("local").size() == a.heads.open_messages("local").size())
	a.heads.responder = Callable()
	var ctx := _ctx()
	_run_to(a, 2.0 * 3600.0, ctx)
	_run_to(off, 2.0 * 3600.0, ctx)
	var da := a.to_dict()
	var db := off.to_dict()
	var differ: Array = []
	for k: Variant in da:
		if str(k) != "econ" and str(k) != "heads" and FactionSim._hash(0, da[k]) != FactionSim._hash(0, db.get(k)):
			differ.append(k)
	for k: String in ["pacts", "messages", "offers"]:
		if FactionSim._hash(0, a.heads.data[k]) != FactionSim._hash(0, off.heads.data[k]):
			differ.append("heads." + k)
	_check("T6 loaded and original run on alike", differ.is_empty(), str(differ))


func _test_random_48h() -> void:
	for sd: int in [1, 2, 3]:
		var sim := _sim(sd)
		var rg := RandomNumberGenerator.new()
		rg.seed = 100 + sd
		var worst := [0]
		sim.heads.responder = func(ask: Dictionary) -> Dictionary:
			var view := ask["view"] as Dictionary
			worst[0] = maxi(_i(worst[0]), JSON.stringify(view).to_utf8_buffer().size())
			return {"seq": ask["seq"], "move": rg.randi_range(1, (view["moves"] as Array).size()), "why": "", "say": "w"}
		var ok := true
		var why := ""
		while sim.t < _hours * 3600.0:
			sim.tick(_ctx())
			var pacts := {}
			for k: Variant in sim.heads.data["pacts"]:
				var ab := str(k).split("|")
				if sim.at_war(ab[0], ab[1]):
					ok = false
					why = "war inside a pact"
				for f in ab:
					if pacts.has(f):
						ok = false
						why = "two pacts"
					pacts[f] = true
			for w in sim.wars():
				if sim.t - _f(w["since"]) > (Tuning.g().heads_war_max_h + 1.5) * 3600.0:
					ok = false
					why = "war %s|%s runs %.1f h" % [w["a"], w["b"], (sim.t - _f(w["since"])) / 3600.0]
		_check("T5 seed %d: limits hold with random legal moves over %d h" % [sd, roundi(_hours)], ok, why)
		_check("T7 seed %d: view stays under 2 kB" % sd, _i(worst[0]) < 2048, str(worst[0]))
		var st := sim.heads.data["stats"] as Dictionary
		print("  random seed %d: answers %d dropped %d pacts %d accepted_peace %d joins %d betrayals %d moves %s" % [sd, _i(st["answers"]),
			_i(st["dropped"]), _i(st["pacts"]), _i(st["accepted_peace"]), _i(st["joins"]), _i(st["betrayals"]), st["moves"]])
