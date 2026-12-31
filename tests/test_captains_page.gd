extends SceneTree
## The page "Captains" (docs/plan-sandbox-4-captains.md, lane C4) on made-up data for its `data()`, and his captains in the
## Ships list and on the galaxy map.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_captains_page.gd

var _failed := 0
var _data: Dictionary = {}
var _calls: Array = []
var _said: Array = []
var _refuse := ""


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	InputSetup.install()
	await physics_frame
	await _list()
	await _captain()
	await _orders()
	await _outposts()
	await _works()
	await _hire_and_empty()
	await _refresh()
	await _real_data()
	_ships_list()
	await _map()
	CaptainsPage.fake = Callable()
	ShipsTab.fake = Callable()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for _i in n:
		await process_frame


func _row(id: int, called: String, doing: String, waiting := false) -> Dictionary:
	return {"id": id, "name": called, "licence": 1, "skill": 2, "wage": 1125, "ship": id, "ship_name": "Long Haul %d" % id,
		"doing": doing, "waiting": waiting, "purse": 5000, "order": {}, "log": ["%s: 180 Alloy Quotis to Vael, +1940 Cr, 14 min" % called],
		"home": false}


func _fresh() -> void:
	_data = {"credits": 20000, "no_ship": false,
		"captains": [_row(1, "Mara Voss", "Quotis to Vael, 180 Alloy, 4 min"), _row(2, "Ivo Brand", "Waits for wages", true)],
		"hire_here": false, "hire": [],
		"ships": [{"id": 1, "name": "Long Haul 1", "kind": "Freighter, 40 m", "why": ""},
			{"id": 7, "name": "Big One", "kind": "Cruiser, 90 m", "why": "No licence for capital ships."}],
		"quote": {"per_hour": 5200, "text": "Alloy Quotis to Vael, 2 gates", "risk": "some pirates", "why": ""},
		"goods": [{"item": Economy.STEEL, "name": "Steel", "stored": 120}, {"item": Economy.ALLOY, "name": "Alloy plate", "stored": 3}],
		"stations": [{"id": "s1_0", "title": "Quotis Trade post"}, {"id": "s2_0", "title": "Vael Outpost"}],
		"systems": [{"id": 0, "name": "Home", "gates": 0, "ores": [Economy.IRON_ORE]},
			{"id": 4, "name": "Deep", "gates": 2, "ores": [Economy.IRON_ORE, Economy.TITANIUM_ORE]}],
		"nearest": {}}


func _submit(cmd: String, args: Dictionary) -> CmdResult:
	_calls.append([cmd, args])
	return CmdResult.success({}) if _refuse == "" else CmdResult.fail("refused", _refuse)


func _done(text: String, bad := false) -> void:
	_said.append([text, bad])


func _page(view := {}) -> CaptainsPage:
	_calls.clear()
	_said.clear()
	_refuse = ""
	CaptainsPage.fake = func(_p: CaptainsPage) -> Dictionary: return _data.duplicate(true)
	var body := HBoxContainer.new()
	body.size = Vector2(1400, 750)
	root.add_child(body)
	return CaptainsPage.build(body, null, GameState.new(), "home", {}, _submit, _done, view)


func _find(n: Node, called: String) -> Node:
	return n.find_child(called, true, false)


func _press(n: Node, called: String) -> bool:
	var b := _find(n, called) as Button
	if b == null or b.disabled:
		return false
	b.pressed.emit()
	return true


func _text(n: Node) -> String:
	var out := ""
	if n is Label:
		out = (n as Label).text + " "
	elif n is Button:
		out = (n as Button).text + " "
	for c in n.get_children():
		out += _text(c)
	return out


func _drop(p: CaptainsPage) -> void:
	p.get_parent().queue_free()
	await _frames(1)


func _list() -> void:
	_fresh()
	var p := _page()
	await _frames(3)
	var first := _find(p, "Captain_1") as Button
	_check("list: name, licence, ship, what he does", first.text.contains("Mara Voss") and first.text.contains("Freighters and frigates")
			and first.text.contains("Long Haul 1") and first.text.contains("Quotis to Vael, 180 Alloy, 4 min"), first.text)
	_check("list: the first is chosen", first.button_pressed)
	_check("list: a waiting one is amber", (_find(p, "Captain_2") as Button).get_theme_color("font_color") == ShipsTab.COL_BAD)
	_press(p, "Captain_2")
	_check("list: choosing shows him", (_find(p, "Doing") as Label).text == "Waits for wages")
	await _drop(p)


func _captain() -> void:
	_fresh()
	var p := _page()
	_check("captain: a ship he may not fly says why", (_find(p, "Ship_7") as Button).disabled
			and (_find(p, "Why_Ship_7") as Label).text == "No licence for capital ships.")
	_check("captain: his ship is marked", (_find(p, "Ship_1") as Button).button_pressed)
	_check("captain: the last reports", _text(p).contains("+1940 Cr"))
	_press(p, "Ship_0")
	_press(p, "PurseMore")
	_press(p, "PurseLess")
	_press(p, "Recall")
	_check("captain: ship, purse, call back", _calls == [["captain_ship", {"captain": 1, "ship": 0}],
			["captain_purse", {"captain": 1, "credits": 6000}], ["captain_purse", {"captain": 1, "credits": 4000}],
			["captain_recall", {"captain": 1}]], str(_calls))
	_calls.clear()
	(_find(p, "Purse") as LineEdit).text_submitted.emit("12500")
	await _frames(2)
	_check("captain: the purse can be typed", _calls == [["captain_purse", {"captain": 1, "credits": 12500}]], str(_calls))
	_calls.clear()
	var field := _find(p, "Purse") as LineEdit
	field.grab_focus()
	field.text = "800"
	field.text_submitted.emit("800")
	await _frames(2)
	_check("captain: Enter in the field sends it once", _calls == [["captain_purse", {"captain": 1, "credits": 800}]], str(_calls))
	_calls.clear()
	_press(p, "Dismiss")
	_check("let go: asks once more, in place", _calls.is_empty() and _find(p, "DismissConfirm") != null)
	_press(p, "DismissKeep")
	_check("let go: can keep him", _find(p, "DismissConfirm") == null and _find(p, "Dismiss") != null)
	_press(p, "Dismiss")
	_press(p, "DismissConfirm")
	_check("let go: lets him go", _calls == [["dismiss_captain", {"captain": 1}]], str(_calls))
	_said.clear()
	_refuse = "Not now."
	_press(p, "Recall")
	_check("refused: the reason is shown", _said == [["Not now.", true]], str(_said))
	await _drop(p)


func _give(p: CaptainsPage) -> Dictionary:
	_calls.clear()
	_press(p, "Give")
	return {} if _calls.is_empty() else _calls[0][1] as Dictionary


func _orders() -> void:
	_fresh()
	var p := _page()
	_check("quote: money, plan and risk", _text(p).contains("About 5200 Cr an hour after wages") and _text(p).contains("2 gates")
			and (_find(p, "Risk") as Label).modulate == ShipsTab.COL_BAD, _text(p))
	_press(p, "Gates_3")
	_check("trade: the best run", _give(p) == {"captain": 1, "kind": "trade", "gates": 3}, str(_calls))
	_press(p, "Fixed")
	_check("trade: a fixed route", _give(p) == {"captain": 1, "kind": "trade", "item": Economy.STEEL, "from": "s1_0", "to": "s2_0"}, str(_calls))
	_check("fields: no gates on a fixed route", _find(p, "Gates_1") == null and _find(p, "Pick_from") != null)
	_press(p, "Kind_supply")
	var amount := _find(p, "Amount") as LineEdit
	amount.text = "350"
	amount.text_changed.emit("350")
	_check("supply: good and amount", _give(p) == {"captain": 1, "kind": "supply", "item": Economy.STEEL, "until": 350.0}
			and _text(p).contains("120 in the storage now"), str(_calls))
	_press(p, "Kind_surplus")
	_check("surplus: good and amount", _give(p) == {"captain": 1, "kind": "surplus", "item": Economy.STEEL, "above": 200.0}, str(_calls))
	_press(p, "Kind_mine")
	_check("mine: ore and system", _give(p) == {"captain": 1, "kind": "mine", "item": Economy.IRON_ORE, "system": 0}, str(_calls))
	var ore := _find(p, "Pick_item") as OptionButton
	for i in ore.item_count:
		if ore.get_item_metadata(i) == Economy.TITANIUM_ORE:
			ore.select(i)
			ore.item_selected.emit(i)
	_check("mine: only systems with that ore", (_find(p, "Pick_system") as OptionButton).item_count == 1
			and _give(p) == {"captain": 1, "kind": "mine", "item": Economy.TITANIUM_ORE, "system": 4}, str(_calls))
	for kind: String in ["guard", "escort"]:
		_press(p, "Kind_%s" % kind)
		_check("%s: costs, brings nothing" % kind, _text(p).contains(CaptainsPage.NO_PAY) and not _text(p).contains("an hour after wages")
				and _give(p) == {"captain": 1, "kind": kind}, _text(p))
	(_data["quote"] as Dictionary)["why"] = "He has no ship."
	p.update_rows()
	_check("quote: why it cannot be given", (_find(p, "Give") as Button).disabled and (_find(p, "Why_Give") as Label).text == "He has no ship.")
	(_data["quote"] as Dictionary).merge({"why": "", "risk": "dangerous"}, true)
	p.update_rows()
	_check("quote: dangerous is red", (_find(p, "Risk") as Label).modulate == CaptainsPage.COL_RED)
	var view := p._view
	var body := p.get_parent()
	body.remove_child(p)
	p.queue_free()
	var again := CaptainsPage.build(body as Control, null, GameState.new(), "home", {}, _submit, _done, view)
	_check("order being written: kept over a rebuild of the menu", (_find(again, "Kind_escort") as Button).button_pressed)
	await _drop(again)


func _pick(p: CaptainsPage, field: String, value: Variant) -> void:
	var list := _find(p, "Pick_%s" % field) as OptionButton
	for i in list.item_count:
		if list.get_item_metadata(i) == value:
			list.select(i)
			list.item_selected.emit(i)
			return


## The haul order, and the place of the other orders once he has an outpost.
func _outposts() -> void:
	_fresh()
	_data["places"] = [{"id": "home", "title": "Home", "stored": {}}]
	var p := _page()
	_press(p, "Kind_haul")
	_check("haul: without an outpost it says so", _text(p).contains("You have no outpost.") and _find(p, "Pick_haul_from") == null, _text(p))
	_press(p, "Kind_supply")
	_check("place: not asked without an outpost", _find(p, "Pick_place") == null)
	await _drop(p)

	_fresh()
	_data["places"] = [{"id": "home", "title": "Home", "stored": {Economy.STEEL: 120}},
		{"id": "o1_1", "title": "Far Reach", "stored": {Economy.IRON_ORE: 900, Economy.CRYSTAL_ORE: 50, Economy.STEEL: 30}}]
	_data["quote"] = {"per_hour": -1200, "units": 640, "worth": 3100, "text": "Far Reach to home, 1 gate", "risk": "safe", "why": ""}
	p = _page()
	_press(p, "Kind_haul")
	_check("haul: from the outpost home by default", _give(p) == {"captain": 1, "kind": "haul", "item": Economy.STEEL, "from": "o1_1",
			"to": "home", "above": 0.0} and _text(p).contains("30 there now") and _text(p).contains("Keep this much there"), str(_calls))
	_check("haul: units, cost and worth", _text(p).contains("About 640 units an hour, costs about 1200 Cr an hour")
			and _text(p).contains("Worth about 3100 Cr an hour at base prices"), _text(p))
	_pick(p, "item", Captains.ALL_ORES)
	var amount := _find(p, "Amount") as LineEdit
	amount.text = "200"
	amount.text_changed.emit("200")
	_check("haul: all ore, and what stays there", _give(p) == {"captain": 1, "kind": "haul", "item": Captains.ALL_ORES, "from": "o1_1",
			"to": "home", "above": 200.0} and _text(p).contains("950 there now") and _text(p).contains("Keep this much of each there"), str(_calls))
	_press(p, "Kind_supply")
	_check("place: a group of goods is for hauling only", (_give(p)["item"] as String) == Economy.STEEL, str(_calls))
	_pick(p, "place", "o1_1")
	_check("place: supply an outpost", _give(p) == {"captain": 1, "kind": "supply", "item": Economy.STEEL, "until": 200.0, "place": "o1_1"}
			and _text(p).contains("30 in the storage now") and _text(p).contains("Bring it there until"), str(_calls))
	_press(p, "Kind_surplus")
	_check("place: sell from an outpost", _give(p) == {"captain": 1, "kind": "surplus", "item": Economy.STEEL, "above": 200.0,
			"place": "o1_1"}, str(_calls))
	_pick(p, "place", "home")
	_check("place: home leaves the order as it was", _give(p) == {"captain": 1, "kind": "surplus", "item": Economy.STEEL, "above": 200.0}, str(_calls))
	await _drop(p)

	_fresh()
	_data["places"] = [{"id": "home", "title": "Home", "stored": {}}, {"id": "o1_1", "title": "Far Reach", "stored": {}}]
	(_data["captains"][0] as Dictionary)["order"] = {"kind": "haul", "item": Captains.ALL_METALS, "from": "home", "to": "o1_1", "above": 50.0}
	p = _page()
	_check("haul: the order he has is what the fields start from", _give(p) == {"captain": 1, "kind": "haul", "item": Captains.ALL_METALS,
			"from": "home", "to": "o1_1", "above": 50.0}, str(_calls))
	await _drop(p)


## A great work is a place an order may name: what it lacks is the good.
func _works() -> void:
	_fresh()
	_data["places"] = [{"id": "home", "title": "Home", "stored": {Economy.STEEL: 120}}]
	_data["works"] = [{"id": "w1", "title": "Ring yard, Vael"}]
	_data["quote"] = {"per_hour": -1200, "units": 640, "worth": 3100, "text": "Steel to Ring yard: stage 1", "risk": "safe", "why": "",
		"lot": {"units": 160, "worth": 775, "cost": 300}}
	var p := _page()
	_press(p, "Kind_haul")
	_check("works haul: from home to the work, without an outpost", _give(p) == {"captain": 1, "kind": "haul", "item": Captains.NEEDS,
			"from": "home", "to": "w1", "above": 0.0}, str(_calls) + _text(p))
	_check("works haul: no good to pick, what stays at home", _find(p, "Pick_item") == null and _find(p, "Amount") != null
			and _text(p).contains(CaptainsPage.HAULS_NEEDS) and _text(p).contains("Keep this much of each at home"), _text(p))
	_press(p, "Kind_supply")
	_pick(p, "place", "w1")
	_check("works supply: what it needs", _give(p) == {"captain": 1, "kind": "supply", "item": Captains.NEEDS, "place": "w1"}, str(_calls))
	_check("works supply: no good and no amount", _find(p, "Pick_item") == null and _find(p, "Amount") == null
			and _text(p).contains(CaptainsPage.BUYS_NEEDS), _text(p))
	_check("works supply: units, cost and stage", _text(p).contains("Brings about 160 units, costs about 300 Cr")
			and _text(p).contains("stage 1") and not _text(p).contains("units an hour"), _text(p))
	_check("works supply: what goes in is no income", _text(p).contains("Goods for about 775 Cr go into the work")
			and not _text(p).contains("Worth about"), _text(p))
	_press(p, "Kind_surplus")
	_check("works: nothing is sold from a work", _give(p) == {"captain": 1, "kind": "surplus", "item": Economy.STEEL, "above": 200.0}
			and _find(p, "Pick_place") == null, str(_calls))
	await _drop(p)

	_fresh()
	_data["places"] = [{"id": "home", "title": "Home", "stored": {}}]
	_data["works"] = [{"id": "w1", "title": "Ring yard, Vael"}, {"id": "w2", "title": "Deep array, Vael"}]
	(_data["captains"][0] as Dictionary)["order"] = {"kind": "supply", "item": Captains.NEEDS, "place": "w2"}
	p = _page()
	_check("works: the order he has is what the fields start from", _give(p) == {"captain": 1, "kind": "supply", "item": Captains.NEEDS,
			"place": "w2"}, str(_calls))
	_press(p, "Kind_surplus")
	_check("works: his order does not leave a strange good behind", (_give(p)["item"] as String) == Economy.STEEL, str(_calls))
	await _drop(p)

	_fresh()
	_data["places"] = [{"id": "home", "title": "Home", "stored": {}}]
	_data["works"] = [{"id": "w1", "title": "Ring yard, Vael"}]
	p = _page({"order_to": "w1"})
	_check("works: opened for a work, the haul is filled in", _give(p) == {"captain": 1, "kind": "haul", "item": Captains.NEEDS,
			"from": "home", "to": "w1", "above": 0.0}, str(_calls))
	await _drop(p)

	# The real data: unfinished works are places, and a captain on the way to one names it.
	CaptainsPage.fake = Callable()
	var st := GameState.new_game(1)
	st.works.append({"id": "w1", "kind": "yard", "system": st.galaxy.home_id, "pos": [0.0, 1600.0, 0.0], "yaw": 0.0, "stage": 0,
		"goods": {}, "weld": 0, "t": 0, "to": "", "done": false})
	st.works.append({"id": "w2", "kind": "array", "system": st.galaxy.home_id, "pos": [0.0, -1600.0, 0.0], "yaw": 0.0,
		"stage": GreatWorks.STAGES, "goods": {}, "weld": 0, "t": 0, "to": "", "done": true})
	var c := _captain_of(st, 1, 1)
	(c["leg"] as Dictionary).merge({"to": "w1"}, true)
	st.captains.append(c)
	var body := HBoxContainer.new()
	root.add_child(body)
	var page := CaptainsPage.build(body, null, st, "home", {}, _submit, _done, {})
	var places := page.data()["works"] as Array
	_check("works real: the unfinished ones", places.size() == 1 and (places[0]["id"] as String) == "w1"
			and (places[0]["title"] as String).begins_with("Ring yard, "), str(places))
	var said := CaptainsPage.doing(st, c)["text"] as String
	_check("works real: the way names the work", said.contains("Home to Ring yard"), said)
	await _drop(page)


func _hire_and_empty() -> void:
	_fresh()
	_data["captains"] = []
	_data["nearest"] = {"title": "Vael Outpost", "gates": 2}
	_data["no_ship"] = true
	var p := _page()
	var text := _text(p)
	_check("empty: says so, where, and that he needs a ship", text.contains(CaptainsPage.NO_CAPTAIN)
			and text.contains("Vael Outpost, 2 gates") and text.contains(CaptainsPage.NEEDS_SHIP), text)
	_check("empty: no order fields", _find(p, "Give") == null)
	_data["hire_here"] = true
	_data["hire"] = [{"key": "a:0", "name": "Mara Voss", "licence": 1, "skill": 3, "wage": 1350, "rep": 25, "why": ""},
		{"key": "a:1", "name": "Ivo Brand", "licence": 2, "skill": 1, "wage": 2000, "rep": 60, "why": "Needs standing 60."}]
	p.update_rows()
	text = _text(p)
	_check("hire: licence, skill in words, wage, standing", text.contains("For hire here") and text.contains("excellent, 1350 Cr an hour and a tenth of the profit, standing 25")
			and text.contains("steady") and (_find(p, "Hire_0") as Button).text == "Hire (1350 Cr)", text)
	_check("hire: why not", (_find(p, "Hire_1") as Button).disabled and (_find(p, "Why_Hire_1") as Label).text == "Needs standing 60.")
	_press(p, "Hire_0")
	_check("hire: the command", _calls == [["hire_captain", {"key": "a:0"}]], str(_calls))
	await _drop(p)


func _refresh() -> void:
	_fresh()
	var p := _page()
	var row := _find(p, "Captain_1") as Button
	var give := _find(p, "Give") as Button
	(_data["captains"][0] as Dictionary)["doing"] = "Quotis to Vael, 180 Alloy, 3 min"
	p.update_rows()
	_check("refresh: the progress moves without a rebuild", _find(p, "Captain_1") == row and row.text.contains("3 min")
			and (_find(p, "Doing") as Label).text.contains("3 min") and _find(p, "Give") == give)
	(_data["quote"] as Dictionary)["per_hour"] = 4100
	p.update_rows()
	_check("refresh: the quote follows the prices", _find(p, "Captain_1") == row and _text(p).contains("About 4100 Cr"))
	(_data["captains"] as Array).append(_row(3, "Third", "No ship, home"))
	p.update_rows()
	_check("refresh: a new captain rebuilds", _find(p, "Captain_3") != null)
	await _drop(p)


## Without a Main, on a real campaign: the real `data()` on what lies in the state.
func _real_data() -> void:
	CaptainsPage.fake = Callable()
	var st := GameState.new_game(1)
	var body := HBoxContainer.new()
	root.add_child(body)
	var p := CaptainsPage.build(body, null, st, "home", {}, _submit, _done, {})
	_check("real: no captain yet", _text(p).contains(CaptainsPage.NO_CAPTAIN), _text(p))
	await _drop(p)
	st.hangar = [{"id": 1, "name": "Long Haul", "state": "out", "system": st.galaxy.home_id, "station": "home",
		"sheet": {"class": "freighter", "length_m": 40.0}, "snap": {}}, {"id": 2, "name": "Big", "state": "here", "system": st.galaxy.home_id,
		"station": "home", "sheet": {"class": "cruiser", "length_m": 90.0}, "snap": {}}]
	st.captains.append(_captain_of(st, 1, 1))
	body = HBoxContainer.new()
	root.add_child(body)
	p = CaptainsPage.build(body, null, st, "home", {}, _submit, _done, {})
	var text := _text(p)
	_check("real: the captain with his ship and way", text.contains("Mara Voss") and text.contains("Long Haul")
			and text.contains("to ") and text.contains("min"), text)
	_check("real: the cruiser is above his licence", (_find(p, "Ship_2") as Button).disabled
			and (_find(p, "Why_Ship_2") as Label).text == "No licence for capital ships.")
	await _drop(p)


## A captain on his way from home over two hops.
func _captain_of(st: GameState, id: int, ship: int) -> Dictionary:
	var home := st.galaxy.home_id
	var other := st.galaxy.other_end(st.galaxy.links_of(home)[0], home)
	return {"id": id, "name": "Mara Voss", "licence": 1, "skill": 2, "ship": ship, "order": {"kind": "trade", "gates": 2}, "purse": 5000,
		"at": "home", "leg": {"route": [home, other], "hop": 0, "enter": st.world_time, "leave": st.world_time + 100.0, "from": "home",
		"to": "", "roll": ""}, "held": {}, "run": {}, "wait": "", "runs": 0, "earned": 0, "log": [], "seq": 1}


func _ships_list() -> void:
	CaptainsPage.fake = Callable()
	ShipsTab.fake = Callable()
	_calls.clear()
	var st := GameState.new_game(1)
	var sheet := {"class": "freighter", "length_m": 40.0, "blocks": 900}
	st.hangar = []
	for i in 2:
		st.hangar.append({"id": i + 1, "name": ["Long Haul", "Resting"][i], "state": ["out", "here"][i], "system": st.galaxy.home_id,
			"station": "home", "sheet": sheet, "snap": {}, "style": FactionKits.PLAYER, "debt": {}, "fee": 0})
	st.captains.append(_captain_of(st, 1, 1))
	var resting := _captain_of(st, 2, 2)
	resting.merge({"name": "Ivo Brand", "leg": {}, "order": {}}, true)
	st.captains.append(resting)
	var body := VBoxContainer.new()
	root.add_child(body)
	var t := ShipsTab.build(body, null, st, null, "home", {}, _submit, _done)
	var text := _text(t)
	var out := _find(t, "Row_1") as Button
	_check("ships: a group for those with a captain", text.contains("With a captain") and out.text.contains("Mara Voss:"), text)
	_check("ships: a resting one stays here and says who has it", (_find(t, "Row_2") as Button).text.contains("Ivo Brand has it")
			and (_find(t, "Row_2") as Button).get_index() < out.get_index(), text)
	_press(t, "Row_1")
	_check("ships: call him back instead of board", _find(t, "Board") == null and _find(t, "Sell") == null
			and (_find(t, "Recall") as Button).text == "Call back")
	_press(t, "Recall")
	_check("ships: the command", _calls == [["captain_recall", {"captain": 1}]], str(_calls))
	_press(t, "Sub_crew")
	_check("ships: the captains page", _find(t, "Captain_1") != null)
	_press(t, "Sub_ships")
	t.update_rows()
	_check("ships: back from the captains page the list lives on", _find(t, "Row_1") != null)
	body.queue_free()


func _map() -> void:
	var st := GameState.new_game(1)
	st.hangar = [{"id": 1, "name": "Long Haul", "state": "out", "sheet": {}, "snap": {}}]
	var c := _captain_of(st, 1, 1)
	st.captains.append(c)
	var route := (c["leg"] as Dictionary)["route"] as Array
	st.world_time += 50.0
	var marks := GalaxyMap.captain_marks(st)
	_check("map: on the lane, half way", marks.size() == 1 and (marks[0]["sys"] as int) == (route[0] as int) and (marks[0]["next"] as int) == (route[1] as int)
			and absf((marks[0]["frac"] as float) - 0.5) < 0.01 and (marks[0]["name"] as String) == "Long Haul", str(marks))
	var map := GalaxyMap.new()
	map.state = st
	root.add_child(map)
	await _frames(1)
	map.open(route[0] as int)
	var lines := map.system_lines(route[0] as int)
	var said := "\n".join(lines)
	_check("map: the system card lists him", said.contains("Mara Voss, Long Haul: "), said)
	_check("map: not at another system", not "\n".join(map.system_lines(route[1] as int)).contains("Mara Voss"))
	for i in 2:
		var other := _captain_of(st, i + 2, 0)
		other.merge({"name": "Docked %d" % i, "leg": {}, "at": "home", "order": {}}, true)
		st.captains.append(other)
	var labels := map.captain_labels()
	var names := map.name_rects()
	var clear := labels.size() == 3
	for i in labels.size():
		var r := labels[i]["label"] as Rect2
		for other in names:
			clear = clear and not (r.has_area() and r.intersects(other))
		for j in i:
			clear = clear and not (r.has_area() and r.intersects(labels[j]["label"] as Rect2))
	_check("map: three labels, none over a name or another", clear, str(labels))
	var block: Array[Rect2] = [Rect2(-500, -500, 1000, 1000)]
	_check("map: no room, no label", not GalaxyMap.free_label(Vector2.ZERO, Vector2(40, 14), block).has_area())
	map.close()
	map.queue_free()
	await _frames(1)
