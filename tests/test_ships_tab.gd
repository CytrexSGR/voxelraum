extends SceneTree
## The Ships tab of the station menu (docs/plan-sandbox-3-ships.md, lane H4), on made-up data for its `data()`.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_ships_tab.gd

var _failed := 0
var _holder: Node3D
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
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.async_meshing = false
	VoxelBody.debris_parent = _holder
	await physics_frame
	await _ships()
	await _actions()
	await _refresh()
	await _sale()
	await _yard()
	await _in_menu()
	ShipsTab.fake = Callable()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _frames(n: int) -> void:
	for _i in n:
		await process_frame


func _sheet(cls: String, blocks: int, goods: float, accel: float) -> Dictionary:
	return {"class": cls, "length_m": 23.0, "blocks": blocks, "blocks_full": blocks, "hp_share": 1.0, "goods_cap": goods,
		"ore_cap": 100.0, "accel": accel, "shield": 0.0, "weapons": 2, "value_cr": 5000.0}


func _bp() -> Dictionary:
	var g := VoxelGrid.new(3, 3, 5)
	for z in 5:
		g.set_at(1, 1, z, Blocks.HULL, 128)
	return {"grid": g, "voxel_size": 0.5, "kit": FactionKits.PLAYER}


func _ship_row(id: int, group: String, called: String) -> Dictionary:
	return {"id": id, "group": group, "name": called, "sheet": _sheet("corvette", 900, 60.0, 9.0), "place": "Vega Yard",
		"gates": 2, "left_s": 90.0, "fee": 1200, "board": "", "bring": {"cr": 300, "seconds": 180.0, "gates": 2},
		"bring_why": "", "sell_cr": 2500, "sell_why": "", "rebuild_why": "", "bp": _bp}


func _fresh() -> void:
	var elsewhere := _ship_row(2, "elsewhere", "Mule")
	elsewhere["sell_why"] = "Sell it at a yard where it lies."
	var lost := _ship_row(4, "lost", "Old Faithful")
	lost["rebuild_why"] = "Needs 200 Cr more."
	_data = {"home": true, "sale_open": true, "credits": 1000,
		"flown": {"id": 0, "name": "Wasp", "sheet": _sheet("fighter", 500, 120.0, 12.0), "bp": _bp},
		"ships": [_ship_row(1, "here", "Hauler"), elsewhere, _ship_row(3, "transit", "Dart"), lost],
		"offers": [{"key": "a:1", "class": "corvette", "used": false, "faction": "Concord", "colour": Color.CYAN, "price": 9000,
				"rep": 25, "sheet": _sheet("corvette", 900, 60.0, 9.0), "why": "Needs standing 25.", "bp": _bp},
			{"key": "a:2", "class": "fighter", "used": true, "faction": "Salvagers", "colour": Color.GRAY, "price": 800,
				"rep": 0, "sheet": _sheet("fighter", 300, 20.0, 14.0), "why": "", "bp": _bp}],
		"yard": {"level": 2,
			"jobs": [{"name": "Lancer", "kind": "ship", "done": 100, "blocks": 800, "left_s": 60.0, "missing": "",
					"goods": [_goods(Economy.STEEL, 80, 30, 200, "")]},
				{"name": "Mule", "kind": "ship", "done": 0, "blocks": 400, "left_s": 20.0, "missing": "", "goods": []}],
			"next": {"level": 3, "goods": [_goods(Economy.STEEL, 300, 100, 50, "Sold at: Vega, 2 gates, 14 Cr"),
				_goods(Economy.PARTS, 80, 80, 0, "")]},
			"designs": [{"path": "user://a.vxbp", "id": -1, "name": "Kite", "sheet": _sheet("fighter", 300, 0.0, 0.0),
				"bill": [_goods(Economy.STEEL, 50, 0, 40, "")], "why": ""}],
			"copies": [{"path": "", "id": 1, "name": "Hauler", "sheet": _sheet("cruiser", 3000, 0.0, 0.0), "bill": [],
				"why": "Needs yard level 4."}]}}


func _goods(item: String, need: float, have: float, stored: float, where: String) -> Dictionary:
	var short := stored < need - have - 0.5
	return {"item": item, "name": Economy.item_name(item), "need": need, "have": have, "stored": stored, "met": have >= need - 0.5,
		"short": short, "can": stored >= 1.0, "where": where if short else ""}


func _submit(cmd: String, args: Dictionary) -> CmdResult:
	_calls.append([cmd, args])
	return CmdResult.success({"units": 5.0}) if _refuse == "" else CmdResult.fail("refused", _refuse)


func _done(text: String, bad := false) -> void:
	_said.append([text, bad])


func _tab() -> ShipsTab:
	_calls.clear()
	_said.clear()
	_refuse = ""
	ShipsTab.fake = func(_t: ShipsTab) -> Dictionary: return _data.duplicate(true)
	var body := VBoxContainer.new()
	body.size = Vector2(1400, 750)
	root.add_child(body)
	var st := GameState.new()
	return ShipsTab.build(body, null, st, null, "home", {}, _submit, _done)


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


func _drop(t: ShipsTab) -> void:
	t.get_parent().queue_free()
	await _frames(1)


func _ships() -> void:
	_fresh()
	var t := _tab()
	await _frames(3)
	var text := _text(t)
	_check("ships: the four groups", text.contains("Here") and text.contains("Elsewhere") and text.contains("On the way")
			and text.contains("Lost"), text)
	_check("ships: the flown one on top and chosen", (_find(t, "Row_0") as Button).button_pressed
			and (_find(t, "Row_0") as Button).get_index() == 0 and text.contains("You fly this ship."), text)
	_check("ships: elsewhere says place and gates", (_find(t, "Row_2") as Button).text.contains("Vega Yard, 2 gates"), text)
	_check("ships: on the way says the time left", (_find(t, "Row_3") as Button).text.contains("1:30 left"), text)
	_check("ships: lost says the fee", (_find(t, "Row_4") as Button).text.contains("1200 Cr"), text)
	var model := _find(t, "Model") as ShipsTab.Turntable
	_check("model: built for the flown ship", model.body != null and model.body.grid.count == 5)
	var first := model.body
	t.update_rows()
	await _frames(2)
	_check("model: not rebuilt by a refresh", model.body == first)
	_press(t, "Row_1")
	await _frames(2)
	_check("model: one at a time", model.body != first and not is_instance_valid(first)
			and model._vp.find_children("*", "VoxelBody", true, false).size() == 1)
	var more := _find(t, "Value_blocks") as Label
	var less := _find(t, "Value_goods_cap") as Label
	var same := _find(t, "Value_ore_cap") as Label
	_check("sheet: more is green, less amber, equal plain", more.modulate == ShipsTab.COL_GOOD and less.modulate == ShipsTab.COL_BAD
			and same.modulate == Color(1, 1, 1), "%s %s %s" % [more.modulate, less.modulate, same.modulate])
	var shown := model.body
	t.visible = false
	await _frames(2)
	_check("model: not rendered while hidden", model._vp.render_target_update_mode == SubViewport.UPDATE_DISABLED)
	await _drop(t)
	_check("model: freed with the tab", not is_instance_valid(shown))
	_data["ships"] = []
	t = _tab()
	_check("ships: the empty line", _text(t).contains(ShipsTab.EMPTY), _text(t))
	await _drop(t)


func _actions() -> void:
	_fresh()
	var t := _tab()
	_press(t, "Row_1")
	_check("board: the cargo box starts on", (_find(t, "Cargo") as CheckBox).button_pressed)
	_press(t, "Board")
	_check("board: the command", _calls == [["board_ship", {"ship": 1, "cargo": true}]], str(_calls))
	_check("board: says so", _said.size() == 1 and (_said[0][0] as String).begins_with("You are flying Hauler."), str(_said))
	_press(t, "Row_1")
	(_find(t, "Cargo") as CheckBox).button_pressed = false
	_calls.clear()
	_press(t, "Board")
	_check("board: without the cargo", _calls == [["board_ship", {"ship": 1, "cargo": false}]], str(_calls))

	_press(t, "Row_1")
	_calls.clear()
	_press(t, "Sell")
	_check("sell: asks once more, in place", _calls.is_empty() and _find(t, "SellConfirm") != null, str(_calls))
	_press(t, "SellKeep")
	_check("sell: can keep it", _find(t, "SellConfirm") == null and _find(t, "Sell") != null)
	_press(t, "Sell")
	_press(t, "SellConfirm")
	_check("sell: sells", _calls == [["sell_ship", {"ship": 1}]], str(_calls))

	_press(t, "Row_2")
	_calls.clear()
	var bring := _find(t, "Bring") as Button
	_check("bring: price and time on the button", bring.text == "Bring here (300 Cr, 3:00)", bring.text)
	_check("sell elsewhere: greyed with the reason", (_find(t, "Sell") as Button).disabled
			and (_find(t, "Why_Sell") as Label).text == "Sell it at a yard where it lies.")
	_press(t, "Bring")
	_check("bring: the command", _calls == [["bring_ship", {"ship": 2}]], str(_calls))

	_press(t, "Row_4")
	_check("rebuild: greyed with the reason", (_find(t, "Rebuild") as Button).disabled
			and (_find(t, "Why_Rebuild") as Label).text == "Needs 200 Cr more.")

	_press(t, "Row_0")
	_press(t, "Rename")
	var edit := _find(t, "RenameEdit") as LineEdit
	_check("rename: in place", edit != null and edit.text == "Wasp")
	edit.text = "  Hornet "
	_calls.clear()
	_press(t, "RenameOk")
	_check("rename: the flown ship is 0", _calls == [["rename_ship", {"ship": 0, "name": "Hornet"}]], str(_calls))

	_said.clear()
	_refuse = "Not now."
	_press(t, "Row_1")
	_press(t, "Board")
	_check("refused: the reason is shown", _said == [["Not now.", true]], str(_said))
	await _drop(t)


func _refresh() -> void:
	_fresh()
	var t := _tab()
	_press(t, "Row_3")
	var row := _find(t, "Row_3") as Button
	(_data["ships"][2] as Dictionary)["left_s"] = 42.0
	t.update_rows()
	_check("refresh: a countdown moves without a rebuild", _find(t, "Row_3") == row and row.text.contains("0:42")
			and _text(t).contains("0:42 left"), row.text)
	(_data["ships"][2] as Dictionary)["group"] = "here"
	t.update_rows()
	_check("refresh: an arrival rebuilds and keeps the choice", _find(t, "Row_3") != row
			and (_find(t, "Row_3") as Button).button_pressed and _find(t, "Board") != null)
	# The menu builds the tab anew after an action: the choice is kept on the body.
	var body := t.get_parent() as Control
	body.remove_child(t)
	t.queue_free()
	var again := ShipsTab.build(body, null, GameState.new(), null, "home", {}, _submit, _done)
	_check("rebuild: the choice is kept", (_find(again, "Row_3") as Button).button_pressed)
	await _drop(again)


func _sale() -> void:
	_fresh()
	var t := _tab()
	_press(t, "Sub_sale")
	await _frames(3)
	var first := _find(t, "Offer_0") as Button
	_check("sale: class, price, standing", first.text.contains("Corvette") and first.text.contains("9000 Cr")
			and first.text.contains("standing 25"), first.text)
	_check("sale: used is said", (_find(t, "Offer_1") as Button).text.contains("used"))
	_check("sale: what is missing", (_find(t, "Buy") as Button).disabled and (_find(t, "Why_Buy") as Label).text == "Needs standing 25.")
	_press(t, "Offer_1")
	await _frames(2)
	_calls.clear()
	_press(t, "Buy")
	_check("sale: buy", _calls == [["buy_hull", {"key": "a:2"}]], str(_calls))
	var model := _find(t, "Model") as ShipsTab.Turntable
	_check("sale: the model of the offer", model.body != null and model.key == "offer_a:2", model.key)
	_data["offers"] = []
	t.update_rows()
	await _frames(2)
	_check("sale: nothing for sale", _text(t).contains("Nothing is for sale right now.") and _find(t, "Buy") == null)
	_data["sale_open"] = false
	await _drop(t)
	t = _tab()
	_check("sale: no page where nothing is sold", _find(t, "Sub_sale") == null and _find(t, "Sub_yard") != null)
	await _drop(t)


func _yard() -> void:
	_fresh()
	var t := _tab()
	_press(t, "Sub_yard")
	await _frames(3)
	var text := _text(t)
	var bar := _find(t, "JobBar") as ProgressBar
	_check("yard: the running job", bar != null and bar.value == 100.0 and bar.max_value == 800.0
			and text.contains("100 of 800 blocks, 1:00 left"), text)
	_check("yard: the queue", text.contains("Mule  (queued, 400 blocks)"), text)
	_check("yard: the goods of the job", text.contains("%s: still needs 50, 200 in storage" % Economy.item_name(Economy.STEEL)), text)
	_check("yard: next level, delivered and missing", text.contains("%s: 100 of 300 delivered" % Economy.item_name(Economy.STEEL))
			and text.contains("%s: 80 of 80 delivered" % Economy.item_name(Economy.PARTS)) and text.contains("Sold at: Vega, 2 gates, 14 Cr"), text)
	_check("yard: the section line", text.contains(ShipsTab.SECTION_NOTE))
	var short := _find(t, "Level_%s" % Economy.STEEL)
	_check("yard: no deliver button for what is complete", short != null and _find(t, "Deliver_%s" % Economy.PARTS) == null)

	(_data["yard"]["jobs"][0] as Dictionary)["done"] = 400
	(_data["yard"]["jobs"][0] as Dictionary)["left_s"] = 30.0
	(_data["yard"]["designs"][0]["bill"][0] as Dictionary)["stored"] = 60.0
	t.update_rows()
	_check("yard: the bar and the time move without a rebuild", _find(t, "JobBar") == bar and bar.value == 400.0
			and _text(t).contains("400 of 800 blocks, 0:30 left") and _text(t).contains("%s 60 / 50" % Economy.item_name(Economy.STEEL)), _text(t))
	(_data["yard"]["jobs"][0] as Dictionary)["missing"] = Economy.STEEL
	t.update_rows()
	_check("yard: waiting says for what", _text(t).contains("waiting for %s" % Economy.item_name(Economy.STEEL)), _text(t))

	_calls.clear()
	_press(t, "Cancel_1")
	_press(t, "Deliver_%s" % Economy.STEEL)
	_press(t, "DeliverAll")
	_press(t, "Build_designs_0")
	_check("yard: cancel, deliver, build", _calls == [["yard_cancel", {"job": 1}], ["yard_deliver", {"item": Economy.STEEL}],
			["yard_deliver", {"item": Economy.STEEL}], ["yard_build", {"clip": "user://a.vxbp", "name": "Kite"}]], str(_calls))
	_check("yard: a copy that cannot be built says why", (_find(t, "Build_copies_0") as Button).disabled
			and _text(t).contains("Needs yard level 4."))
	(_data["yard"] as Dictionary)["copies"][0]["why"] = ""
	t.update_rows()
	_calls.clear()
	_press(t, "Build_copies_0")
	_check("yard: a copy of a ship", _calls == [["yard_build", {"ship": 1, "name": "Hauler"}]], str(_calls))
	(_data["yard"] as Dictionary)["jobs"] = []
	(_data["yard"] as Dictionary)["next"] = {}
	t.update_rows()
	_check("yard: idle and at the top", _text(t).contains("Nothing is being built.") and _text(t).contains("top level"), _text(t))
	await _drop(t)


## The menu without a Main: the real `data()` on the lists as they are, and the refresh that leaves the tab standing.
func _in_menu() -> void:
	ShipsTab.fake = Callable()
	var st := GameState.new_game(1)
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	st.hangar = [{"id": 1, "name": "Spare", "state": "here", "system": st.galaxy.home_id, "station": "home", "snap": {},
		"style": FactionKits.PLAYER, "debt": {}, "sheet": {"class": "fighter", "length_m": 18.0, "blocks": 200}, "fee": 0}]
	var g := VoxelGrid.new(8, 8, 8)
	g.set_at(0, 0, 0, Blocks.S_HULL)
	var home := Station.new()
	_holder.add_child(home)
	home.setup_station({"grid": g, "voxel_size": 1.0})
	var menu := StationMenu.new()
	root.add_child(menu)
	menu.state = st
	menu.ship = ship
	menu.home = home
	await _frames(2)
	menu.open_for("home")
	menu._on_tab(StationMenu.SHIPS_TAB)
	await _frames(3)
	var t := menu._body.get_child(0) as ShipsTab
	_check("menu: the tab builds without a Main", t != null and _find(menu._body, "Row_1") != null, _text(menu._body))
	_check("menu: wider for this tab", menu._panel.size.x > StationMenu.W, str(menu._panel.size))
	_check("menu: the panel is on screen", menu._panel.position.x >= 0.0 and menu._panel.position.y >= 0.0
			and menu._panel.position.y + menu._panel.size.y <= menu.size.y, "%s %s %s" % [menu._panel.position, menu._panel.size, menu.size])
	menu._refresh_live()
	_check("menu: a refresh keeps the tab", menu._body.get_child(0) == t)
	_press(menu._body, "Sub_yard")
	await _frames(2)
	_check("menu: the yard page without a Main", _text(menu._body).contains("Build a ship"), _text(menu._body))
	var wide := menu._panel.size
	var top := menu._panel.position.y
	menu._on_tab("Cargo")
	await _frames(2)
	_check("menu: the same size and upper edge on another tab", menu._panel.size == wide and menu._panel.position.y == top,
			"%s %s / %s %s" % [wide, top, menu._panel.size, menu._panel.position.y])
	menu.close()
	menu.queue_free()
	await _frames(1)
