extends SceneTree
## The Parts tab of the station menu (docs/plan-sandbox-2-items.md, lane U), against a fake data source: what the shop,
## the fitting and the workshop give is put into `PartsTab.source`, every command goes into a list.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_parts_tab.gd

const Fake := preload("res://tests/parts_fake.gd")

var _failed := 0
var _sent: Array = []
var _said: Array = []
var _fake: Fake


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _frames(n: int) -> void:
	for _i in n:
		await process_frame


func _run() -> void:
	await _frames(1)
	await _views()
	await _fit()
	await _shop()
	await _workshop()
	await _stock()
	await _live()
	await _menu()
	PartsTab.source = Callable()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _make(memory: Dictionary = {}) -> PartsTab:
	var host := VBoxContainer.new()
	host.size = Vector2(980, 480)
	root.add_child(host)
	_sent.clear()
	_said.clear()
	PartsTab.source = _fake.data
	var submit := func(cmd: String, args: Dictionary) -> CmdResult:
		_sent.append([cmd, args])
		return CmdResult.success({"credits": -100 if cmd == "item_buy" else 100, "units": 1.0})
	var done := func(text: String, bad := false) -> void: _said.append([text, bad])
	return PartsTab.build(host, null, null, null, {}, submit, done, memory)


func _drop(t: PartsTab) -> void:
	t.get_parent().queue_free()


func _text(n: Node) -> String:
	var out := ""
	if n is Label:
		out = (n as Label).text + " | "
	elif n is Button:
		out = (n as Button).text + " | "
	for c in n.get_children():
		out += _text(c)
	return out


func _node(t: Node, n: String) -> Node:
	return t.find_child(n, true, false)


func _btn(t: Node, row: String, button := "") -> Button:
	var r := _node(t, row)
	if r == null:
		return null
	return r as Button if button == "" else r.find_child(button, true, false) as Button


func _press(t: Node, row: String, button := "") -> bool:
	var b := _btn(t, row, button)
	if b == null or b.disabled:
		return false
	b.pressed.emit()
	return true


func _views() -> void:
	_fake = Fake.new()
	_fake.home = true
	var t := _make()
	_check("views at home", str(t.views()) == str(["Fit", "Workshop", "Stock"]) and t.view() == "Fit", str(t.views()))
	_drop(t)
	_fake = Fake.new()
	_fake.shop_open = true
	t = _make()
	_check("views at a shop, Shop first", str(t.views()) == str(["Fit", "Shop", "Stock"]) and t.view() == "Shop", str(t.views()))
	_check("a view button switches", _press(t, "View_Stock") and t.view() == "Stock", t.view())
	_drop(t)


func _fit() -> void:
	_fake = Fake.new()
	_fake.home = true
	var memory := {}
	var t := _make(memory)
	var text := _text(t)
	_check("fit: groups with their count", text.contains("Cannon M x4") and text.contains("Shield M x2"), text)
	_check("fit: a row per different item", text.contains("2x standard") and text.contains("1x Green long") and text.contains("1x Yellow heavy •"), text)
	_check("fit: the numbers line", text.contains("DPS 400") and text.contains("Shield 800") and not text.contains("Mining"), text)
	var diffs := PartsTab.differences("cannon_m:1:long", "")
	_check("fit: better and worse, equal left out", diffs.size() == 4 and (diffs[0]["good"] as bool) and str(diffs).contains("-10 % fire rate"), str(diffs))
	_check("fit: nothing differs from itself", PartsTab.differences("cannon_m:1:long", "cannon_m:1:long").is_empty())
	var cannon := Blocks.CANNON_M
	_check("fit: a group selection replaces the standard parts first", t.targets("cannon_m:3:rapid").size() == 4
			and (t.targets("cannon_m:3:rapid")[0]["item"] as String) == "" and (t.targets("cannon_m:3:rapid")[3]["item"] as String) == "cannon_m:2:heavy")
	_check("fit: the standard part is not put on a bare mount", t.targets("cannon_m:0:standard").size() == 2)
	_check("fit: Take off needs a fitted row", _btn(t, "TakeOff").disabled)
	_check("fit: Fit", _press(t, "Fit_cannon_m_3_rapid", "FitOne") and _sent.size() == 1 and str(_sent[0][0]) == "item_fit"
			and str(_sent[0][1]) == str({"id": "cannon_m:3:rapid", "target": "ship", "cells": [[0, 0, 0]]}), str(_sent))
	_sent.clear()
	# Two in storage and one in the hold, four mounts: all three go on.
	_check("fit: Fit all takes as many as there are", _press(t, "Fit_cannon_m_3_rapid", "FitAll") and _sent.size() == 3, str(_sent))
	_check("fit: it says so", str(_said[-1]) == str(["Fitted 3 x Red Cannon M, rapid", false]), str(_said))
	# A row: only its mounts.
	_check("fit: select the green row", _press(t, "Item_%d_cannon_m_1_long" % cannon) and t.targets("cannon_m:3:rapid").size() == 1)
	_sent.clear()
	_check("fit: Take off", _press(t, "TakeOff") and str(_sent[0]) == str(["item_take", {"target": "ship", "cells": [[2, 0, 0]]}]), str(_sent))
	# Hovering a candidate shows the change.
	(_node(t, "Fit_cannon_m_3_rapid") as Control).mouse_entered.emit()
	_check("fit: the change on hover", _text(t).contains("DPS 400 | (+40)"), _text(t))
	(_node(t, "Fit_cannon_m_3_rapid") as Control).mouse_exited.emit()
	_check("fit: gone after it", not _text(t).contains("(+40)"))
	_drop(t)
	t = _make(memory)
	_check("fit: the selection survives a rebuild", (_btn(t, "Item_%d_cannon_m_1_long" % cannon)).button_pressed)
	var cards := _node(t, "Scroll_fitting")
	t.update_rows()
	_check("fit: nothing changed, nothing rebuilt", _node(t, "Scroll_fitting") == cards and _btn(t, "TakeOff") != null)
	var before := _btn(t, "TakeOff")
	t.update_rows()
	_check("fit: the same buttons stay", _btn(t, "TakeOff") == before)
	_fake.storage.erase("cannon_m:3:rapid")
	_fake.hold.erase("cannon_m:3:rapid")
	t.update_rows()
	_check("fit: a change rebuilds in the same scroll containers", _node(t, "Fit_cannon_m_3_rapid") == null and _node(t, "Scroll_fitting") == cards)
	_fake.storage.clear()
	_fake.hold.clear()
	t.update_rows()
	_check("fit: the empty state says where parts come from", _text(t).contains(PartsTab.EMPTY), _text(t))
	_drop(t)
	await _frames(1)


func _shop() -> void:
	_fake = Fake.new()
	_fake.shop_open = true
	var t := _make()
	var text := _text(t)
	_check("shop: price and stock", text.contains("1200 Cr") and text.contains("2 left"), text)
	_check("shop: a better tier is marked", _node(t, "Shelf_cannon_m_1_rapid").find_child("Mark", true, false) != null)
	_check("shop: grey is not", _node(t, "Shelf_cannon_m_0_standard").find_child("Mark", true, false) == null)
	_check("shop: why from the shop", _btn(t, "Shelf_shield_m_2_deep", "Buy").disabled and text.contains("Needs friendly standing"), text)
	_check("shop: not enough credits", _btn(t, "Shelf_laser_l_1_focus", "Buy").disabled and text.contains("Not enough credits"), text)
	_check("shop: Buy", _press(t, "Shelf_cannon_m_1_rapid", "Buy") and _sent == [["item_buy", {"id": "cannon_m:1:rapid"}]], str(_sent))
	_check("shop: it says what was paid", str(_said[-1]) == str(["Bought Green Cannon M, rapid for 100 Cr", false]), str(_said))
	_sent.clear()
	_check("shop: Sell", _press(t, "Own_cannon_m_3_rapid", "Sell") and _sent == [["item_sell", {"id": "cannon_m:3:rapid", "units": 1}]], str(_sent))
	_sent.clear()
	# In the hold: 3 green long at 300, 1 grey at 100; the red one stays.
	_check("shop: the sum in the button", _btn(t, "SellLow").text == "Sell all grey and green (1000 Cr)", _btn(t, "SellLow").text)
	_check("shop: Sell all grey and green", _press(t, "SellLow") and _sent.size() == 2 and str(_sent).contains("\"units\": 3")
			and not str(_sent).contains(":3:"), str(_sent))
	_sent.clear()
	_check("shop: plans", _press(t, "Plan_shield_m_2_deep", "BuyPlan") and _sent == [["plan_buy", {"id": "shield_m:2:deep"}]], str(_sent))
	_fake.room = 0.0
	_fake.shelf.clear()
	t.update_rows()
	_check("shop: empty shelf", _text(t).contains("The shelf is empty this hour.") and _text(t).contains(PartsTab.EMPTY))
	_drop(t)
	await _frames(1)


func _workshop() -> void:
	_fake = Fake.new()
	_fake.home = true
	var memory := {"view": "Workshop"}
	var t := _make(memory)
	var text := _text(t)
	_check("workshop: missing goods against the need", text.contains("Alloy plate 12 / 15"), text)
	_check("workshop: the time", text.contains("2:00 min"), text)
	_check("workshop: Make is off with the reason", _btn(t, "Make_cannon_m_2_heavy", "Make").disabled
			and _btn(t, "Make_cannon_m_2_heavy", "Make").tooltip_text == "Not enough goods")
	_check("workshop: x5", _press(t, "Make_cannon_m_0_standard", "Make5") and _sent == [["item_make", {"id": "cannon_m:0:standard", "units": 5}]], str(_sent))
	_sent.clear()
	_check("workshop: two run, one waits", _text(_node(t, "Job_0")).contains("30 s") and _text(_node(t, "Job_2")).contains("waiting"), _text(_node(t, "Job_2")))
	var bar := _node(t, "Job_0").find_child("Bar", true, false) as ProgressBar
	_check("workshop: the bar", is_equal_approx(bar.value, 0.5), str(bar.value))
	_fake.jobs[0]["left_s"] = 15.0
	t.update_rows()
	_check("workshop: the bar moves without a rebuild", _node(t, "Job_0").find_child("Bar", true, false) == bar and is_equal_approx(bar.value, 0.75)
			and _text(_node(t, "Job_0")).contains("15 s"), str(bar.value))
	_check("workshop: Cancel", _press(t, "Job_1", "Cancel") and _sent == [["item_cancel", {"job": 1}]], str(_sent))
	_sent.clear()
	var tip := _btn(t, "Scrap_cannon_m_3_rapid", "TakeApart").tooltip_text
	_check("workshop: what taking apart gives", tip.begins_with("Gives back: ") and tip.contains("3 of 3 for its plan"), tip)
	_check("workshop: Take apart", _press(t, "Scrap_cannon_m_3_rapid", "TakeApart") and _sent == [["item_scrap", {"id": "cannon_m:3:rapid"}]], str(_sent))
	_check("workshop: family filter", _press(t, "Family_Shields") and _node(t, "Make_cannon_m_0_standard") == null
			and _node(t, "Make_shield_m_1_deep") != null)
	_check("workshop: tier filter", _press(t, "Tier_0") and _node(t, "Make_shield_m_1_deep") == null and _node(t, "Make_shield_m_0_standard") != null)
	_check("workshop: pressed again it clears", _press(t, "Family_Shields") and _node(t, "Make_cannon_m_0_standard") != null)
	_drop(t)
	# Scroll position over a rebuild of the whole tab.
	memory = {"view": "Workshop"}
	_fake.many_known()
	t = _make(memory)
	await _frames(4)
	var sc := _node(t, "Scroll_make") as ScrollContainer
	sc.scroll_vertical = 200
	await _frames(2)
	_drop(t)
	t = _make(memory)
	await _frames(4)
	_check("workshop: the scroll position is kept", (_node(t, "Scroll_make") as ScrollContainer).scroll_vertical == 200,
			str((_node(t, "Scroll_make") as ScrollContainer).scroll_vertical))
	_drop(t)


func _stock() -> void:
	_fake = Fake.new()
	_fake.home = true
	var t := _make({"view": "Stock"})
	var text := _text(t)
	_check("stock: items and materials", text.contains("Red Cannon M, rapid") and text.contains("Pirate tech"), text)
	_check("stock: Load", _press(t, "Stock_cannon_m_3_rapid", "Load") and _sent == [["move_cargo", {"item": "cannon_m:3:rapid", "units": 1.0, "to": "ship"}]], str(_sent))
	_sent.clear()
	_check("stock: Unload all", _press(t, "Stock_cannon_m_1_long", "UnloadAll") and _sent == [["move_cargo", {"item": "cannon_m:1:long", "units": 0.0, "to": "station"}]], str(_sent))
	_drop(t)
	_fake.home = false
	_fake.shop_open = true
	t = _make({"view": "Stock"})
	_check("stock: nothing to load away from home", _node(t, "Load") == null and not _text(t).contains("Station"), _text(t))
	_drop(t)
	await _frames(1)


## Without a fake the tab reads the game: it must build on whatever the shop, the fitting and the workshop give.
func _live() -> void:
	PartsTab.source = Callable()
	var holder := Node3D.new()
	root.add_child(holder)
	VoxelBody.async_meshing = false
	VoxelBody.debris_parent = holder
	await physics_frame
	var st := GameState.new_game(1)
	var ship := Ship.new()
	holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	var g := VoxelGrid.new(8, 8, 8)
	g.set_at(0, 0, 0, Blocks.S_HULL)
	var home := Station.new()
	holder.add_child(home)
	home.setup_station({"grid": g, "voxel_size": 1.0})
	ship.goods["cannon_m:1:long"] = 2.0
	var host := VBoxContainer.new()
	root.add_child(host)
	var t := PartsTab.build(host, st, ship, home, {}, Callable(), Callable())
	for v in t.views():
		t.show_view(v)
		t.update_rows()
	_check("live: every view builds", t.views().has("Workshop") and t.view() == "Stock" and _text(t).contains("Green Cannon M, long"), _text(t))
	var before := ship.grid.items.duplicate()
	t._preview(Vector3i.ZERO, "cannon_m:1:long")
	_check("live: a preview leaves the grid as it was", ship.grid.items == before)
	host.queue_free()
	holder.queue_free()


func _menu() -> void:
	_fake = Fake.new()
	_fake.home = true
	PartsTab.source = _fake.data
	var holder := Node3D.new()
	root.add_child(holder)
	var ship := Ship.new()
	holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	var menu := StationMenu.new()
	root.add_child(menu)
	menu.state = GameState.new_game(1)
	menu.ship = ship
	await _frames(2)
	menu.open_for("home")
	menu._on_tab(StationMenu.PARTS_TAB)
	var t := menu._body.find_children("*", "", true, false).filter(func(n: Node) -> bool: return n is PartsTab)[0] as PartsTab
	t.show_view("Workshop")
	menu._refresh_live()
	_check("menu: a refresh keeps the tab", is_instance_valid(t) and t.get_parent() == menu._body)
	menu._refresh()
	var again := menu._body.find_children("*", "", true, false).filter(func(n: Node) -> bool: return n is PartsTab)[0] as PartsTab
	_check("menu: the view survives a rebuild", again != t and again.view() == "Workshop", again.view())
	menu.close()
	menu.queue_free()
	holder.queue_free()
