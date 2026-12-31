extends SceneTree
## Shops and cargo (docs/plan-sandbox-2-items.md, lane S): items and materials take their volume and move in whole units,
## the shelf of a shop, what it pays, plans, cargo and mass with items, mining lasers by class.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_item_shop.gd

var _failed := 0
var _holder: Node3D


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
	VoxelBody.async_meshing = false
	Tuning.g().unlimited_hold = false
	_holder = Node3D.new()
	root.add_child(_holder)
	_test_hold()
	_test_transfer()
	_test_theft()
	_test_names()
	_test_stats()
	_test_lasers()
	_test_open()
	_test_shelf()
	_test_buy_sell()
	_test_plans()
	_test_pump()
	_holder.queue_free()
	await process_frame
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers -------------------------------------------------------------------------------------------

func _cannon() -> String:
	return Items.make_id("cannon_m", 0)   # 20 hold units


func _ship(holds: Array[int] = [Blocks.CARGO_M], lasers := 0, team := 0, length := 9) -> Ship:
	var g := VoxelGrid.new(9, 3, length)
	for z in length:
		for x in 9:
			g.set_at(x, 0, z, Blocks.HULL)
	g.set_at(4, 1, 4, Blocks.CORE)
	g.set_at(4, 1, length - 1, Blocks.THRUSTER)
	for i in holds.size():
		g.set_at(i * 3, 1, 5, holds[i])
	for i in lasers:
		g.set_at(i % 9, 2, i / 9, Blocks.LASER)
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship({"grid": g, "voxel_size": 1.0, "cockpit": Vector3(4.5, 1.5, 1.5)}, team)
	return ship


func _station() -> Station:
	var s := Station.new()
	_holder.add_child(s)
	s.setup_station(Blueprints.station())
	return s


## The first station of the galaxy of `gs` that matches, {} for none.
func _find(gs: GameState, faction: String, kind: int, min_ring := 0) -> Dictionary:
	for i in gs.galaxy.systems.size():
		var info := gs.galaxy.get_system(i)
		if info.ring < min_ring:
			continue
		for e in SystemContent.describe(info, gs.galaxy).stations:
			if (e["faction"] as String) == faction and (e["kind"] as int) == kind:
				return e
	return {}


func _tiers(rows: Array[Dictionary]) -> Array[int]:
	var out: Array[int] = []
	for r in rows:
		out.append(Items.parse(r["id"] as String)["tier"] as int)
	return out


func _row(rows: Array[Dictionary], tier: int) -> Dictionary:
	for r in rows:
		if (Items.parse(r["id"] as String)["tier"] as int) == tier:
			return r
	return {}


# --- cargo ---------------------------------------------------------------------------------------------

func _test_hold() -> void:
	var s := _ship()
	var cap := s.cargo_cap
	_check("hold: a cargo module gives room", cap >= 60.0, str(cap))
	var id := _cannon()
	s.goods = {Economy.STEEL: 5.0, id: 2.0, Economy.RELIC_CORE: 3.0}
	_check("hold: items and materials take their volume", is_equal_approx(s.goods_used(), 5.0 + 40.0 + 3.0), str(s.goods_used()))
	_check("hold: room counts the volume", is_equal_approx(s.goods_room(), cap - 48.0), str(s.goods_room()))
	s.update_mass()
	var with := s.mass
	s.goods = {}
	s.update_mass()
	_check("hold: the mass of cargo counts the volume", is_equal_approx(with - s.mass, 48.0 * Tuning.g().goods_unit_mass),
			"%f" % (with - s.mass))
	s.goods = {Economy.STEEL: cap - 30.0}
	_check("hold: only whole items fit", s.put_goods(id, 2.0) == 1.0 and s.goods[id] == 1.0, str(s.goods))
	_check("hold: no room, nothing put", s.put_goods(id, 1.0) == 0.0 and s.goods[id] == 1.0, str(s.goods))
	_check("hold: goods stay as before", is_equal_approx(s.put_goods(Economy.STEEL, 2.5), 2.5))
	_check("hold: half an item cannot be taken", s.take_hold(id, 0.5) == 0.0 and s.goods[id] == 1.0)
	_check("hold: one and a half takes one", s.take_hold(id, 1.5) == 1.0 and not s.goods.has(id))
	s.free()


func _test_transfer() -> void:
	var st := _station()
	var s := _ship()
	var id := _cannon()
	st.storage[id] = 3.0
	st.storage[Economy.STEEL] = 0.0
	s.goods = {Economy.STEEL: s.cargo_cap - 45.0}
	_check("move: to the ship, only what fits, whole", Trade.transfer_to_ship(st, s, id, 2.5) == 2.0
			and st.amount(id) == 1.0 and s.goods[id] == 2.0, "%s %s" % [st.storage.get(id), s.goods])
	var why := Trade.transfer_problem(st, s, id, false)
	_check("move: a full hold is said", why.contains("hold"), why)
	_check("move: nothing moved on a full hold", Trade.transfer_to_ship(st, s, id, 1.0) == 0.0 and st.amount(id) == 1.0)
	_check("move: back to the station", Trade.transfer_to_station(st, s, id, 1.0e9) == 2.0 and st.amount(id) == 3.0
			and not s.goods.has(id), str(s.goods))
	s.goods = {Economy.PIRATE_TECH: 4.0}
	_check("move: materials too", Trade.transfer_problem(st, s, Economy.PIRATE_TECH, true) == ""
			and Trade.transfer_to_station(st, s, Economy.PIRATE_TECH, 10.0) == 4.0 and st.amount(Economy.PIRATE_TECH) == 4.0)
	# Limited storage: the capacity of a pile counts hold units.
	var was := Tuning.g().unlimited_storage
	Tuning.g().unlimited_storage = false
	var fits := floorf(st.capacity() / 20.0)
	st.storage[id] = fits - 1.0
	s.goods = {id: 3.0}
	_check("store: limited, one more cannon fits", st.room(id) == 1.0 and Trade.transfer_to_station(st, s, id, 3.0) == 1.0
			and st.amount(id) == fits and s.goods[id] == 2.0, "%f %f" % [st.room(id), st.amount(id)])
	_check("store: limited, full is said", Trade.transfer_problem(st, s, id, true).contains("full"))
	st.refund({id: 2.0})
	_check("store: a refund never drops an item", st.amount(id) == fits + 2.0, str(st.amount(id)))
	_check("store: goods keep their rule", is_equal_approx(st.room(Economy.STEEL), st.capacity() - st.amount(Economy.STEEL)))
	Tuning.g().unlimited_storage = was
	s.free()
	st.free()


func _test_theft() -> void:
	var st := _station()
	var id := _cannon()
	st.storage[Economy.STEEL] = 100.0
	st.storage[id] = 7.0
	st.storage[Economy.RELIC_CORE] = 1.0
	var loot: Dictionary = st.take_share(0.3)
	_check("raid: goods by share", is_equal_approx(loot[Economy.STEEL] as float, 30.0)
			and is_equal_approx(st.amount(Economy.STEEL), 70.0), str(loot))
	_check("raid: items whole, and in the loot", loot.get(id) == 2.0 and st.amount(id) == 5.0, str(loot))
	_check("raid: the last core is not split", not loot.has(Economy.RELIC_CORE) and st.amount(Economy.RELIC_CORE) == 1.0)
	var text := Economy.cost_text(loot)
	_check("raid: the loot is named in full", text.contains("2 Grey Cannon M") and text.contains("30 Steel"), text)
	st.free()


func _test_names() -> void:
	var id := Items.make_id("cannon_m", 3, "long")
	_check("name: items are named", Economy.item_name(id) == "Red Cannon M, long", Economy.item_name(id))
	_check("name: materials are named", Economy.item_name(Economy.PIRATE_TECH) == "Pirate tech")
	var gs := GameState.new_game(1)
	var e := _find(gs, "shipwrights", NpcStation.Kind.SHIPYARD)
	var s := _ship()
	s.goods = {id: 1.0}
	var info := gs.galaxy.get_system(Trade.system_of(e["id"] as String))
	var why := Trade.sell_problem(gs, s, e, info, id, 1.0)
	_check("market: a part is not sold on the market", why.contains("Parts tab"), why)
	_check("market: nothing happens", Trade.sell(gs, s, e, info, id, 1.0) == 0 and s.goods[id] == 1.0)
	s.free()


# --- stats ---------------------------------------------------------------------------------------------

func _test_stats() -> void:
	var s := _ship()
	var cap := s.cargo_cap
	var mass := s.mass
	var at := Vector3i(0, 1, 5)
	var large := Items.make_id("cargo_m", 1, "large")
	var light := Items.make_id("cargo_m", 1, "light")
	var mod := Items.derive(large)
	_check("stats: the hold takes its item", s.fit_item(at, large) == "" and is_equal_approx(s.cargo_cap, cap * mod.mult("units")),
			"%f %f" % [s.cargo_cap, cap])
	_check("stats: the ore hold follows", is_equal_approx(s.ore_cap, s.cargo_cap * Tuning.g().ore_hold_mult))
	var part := Blocks.MASS[Blocks.CARGO_M] as float
	for c in Modules.footprint(Blocks.CARGO_M, 0):
		var there := s.grid.get_at(at.x + c.x, at.y + c.y, at.z + c.z)
		if c != Vector3i.ZERO and there != 0:
			part += Blocks.MASS[there]
	_check("stats: a large hold is heavier", is_equal_approx(s.mass - mass, part * (mod.mult("mass") - 1.0)),
			"%f %f %f" % [s.mass, mass, part])
	s.goods = {Economy.STEEL: s.cargo_cap}
	var full := s.cargo_cap
	s.take_item(at)
	_check("stats: without it the old numbers", is_equal_approx(s.cargo_cap, cap) and s.goods[Economy.STEEL] == full,
			"%f %s" % [s.cargo_cap, s.goods])
	_check("stats: what is over stays, new loading is refused", s.goods_room() == 0.0 and s.put_goods(Economy.STEEL, 1.0) == 0.0)
	s.goods = {}
	s.update_mass()
	s.fit_item(at, light)
	_check("stats: a light hold is lighter", s.mass < mass, "%f %f" % [s.mass, mass])
	s.take_item(at)
	_check("stats: mass back bit for bit", s.mass == mass, "%f %f" % [s.mass, mass])
	s.free()


func _test_lasers() -> void:
	var caps: Array[int] = []
	for id: String in ["fighter", "corvette", "frigate", "cruiser", "capital"]:
		caps.append(ShipClasses.get_def(id).laser_cap)
	_check("lasers: by class", caps == [6, 8, 12, 18, 24], str(caps))
	_check("lasers: the class of length and blocks", Ship.lasers_for(18.0, 800) == 6 and Ship.lasers_for(25.0, 2000) == 8
			and Ship.lasers_for(200.0, 100000) == 24 and Ship.lasers_for(200.0, 100) == 6)
	var player := _ship([Blocks.CARGO_M], 20, 0, 25)
	var cls := ShipClasses.hull_class(player.length_m(), player.design.count)
	_check("lasers: the player's ship follows its class", player.max_lasers() == cls.laser_cap, "%d %s" % [player.max_lasers(), cls.id])
	var npc := _ship([Blocks.CARGO_M], 20, 1, 25)
	_check("lasers: an NPC keeps six", npc.max_lasers() == 6, str(npc.max_lasers()))
	var fitted := player.lasers_local.size()
	player.mode = Ship.Mode.MINING
	player.aim_point = player.global_position + player.forward() * 60.0
	player._fire_lasers(1.0 / 60.0)
	_check("lasers: that many fire", player.beams.size() == mini(fitted, player.max_lasers()),
			"%d of %d, max %d" % [player.beams.size(), fitted, player.max_lasers()])
	player.free()
	npc.free()


# --- the shop ------------------------------------------------------------------------------------------

func _test_open() -> void:
	var K := NpcStation.Kind
	var yes := [{"kind": K.TRADE_POST, "faction": "cranefolk"}, {"kind": K.SHIPYARD, "faction": "shipwrights"},
		{"kind": K.OUTPOST, "faction": "lumen"}, {"kind": K.TRADE_POST, "faction": "lumen"}]
	var no := [{"kind": K.NEST, "faction": "pirates"}, {"kind": K.TRADE_POST, "faction": "pirates"},
		{"kind": K.OUTPOST, "faction": "cranefolk"}, {"kind": K.WRECK, "faction": "lumen"}, {}]
	for e: Dictionary in yes:
		_check("open: %s %s" % [e["faction"], e["kind"]], ItemShop.open(e))
	for e: Dictionary in no:
		_check("closed: %s %s" % [e.get("faction", "-"), e.get("kind", "-")], not ItemShop.open(e))


func _test_shelf() -> void:
	var gs := GameState.new_game(1)
	var yard := _find(gs, "shipwrights", NpcStation.Kind.SHIPYARD)
	var ring := gs.galaxy.get_system(Trade.system_of(yard["id"] as String)).ring
	var seed_before := gs.sim.to_dict().hash() if gs.sim != null else 0
	var a := ItemShop.shelf(gs, yard)
	var b := ItemShop.shelf(gs, yard)
	_check("shelf: the same within the hour", a == b and not a.is_empty(), str(a))
	var bad := ""
	var changed := 0
	var last: Array[Dictionary] = []
	for hour in 40:
		gs.world_time = hour * 3600.0 + 10.0
		var rows := ItemShop.shelf(gs, yard)
		var tiers := _tiers(rows)
		var sorted := tiers.duplicate()
		sorted.sort()
		var ids: Array = rows.map(func(r: Dictionary) -> String: return r["id"] as String)
		if rows.size() < 3 or rows.size() > 5 or tiers != sorted or not tiers.has(0) or not tiers.has(1) or tiers.count(2) != 1:
			bad = "hour %d: tiers %s" % [hour, tiers]
		for r in rows:
			var id := r["id"] as String
			if ids.count(id) != 1 or (r["left"] as int) < 1 or (r["left"] as int) > 3 \
					or (r["price"] as int) != roundi(Items.value_cr(id) * 1.15) \
					or not Items.pool("shipwrights", ring, "shop", Items.parse(id)["tier"] as int).has(id):
				bad = "hour %d: row %s" % [hour, r]
		if not last.is_empty() and rows != last:
			changed += 1
		last = rows
	_check("shelf: 3 to 5 types, grey and green and one yellow, 1 to 3 each, from the pool", bad == "", bad)
	_check("shelf: new every hour", changed > 30, str(changed))
	gs.world_time = 5.0
	_check("shelf: seeded by station and hour alone", ItemShop.shelf(gs, yard) == a)
	_check("shelf: nothing else is drawn", (gs.sim.to_dict().hash() if gs.sim != null else 0) == seed_before)
	var yellow := _row(a, 2)
	_check("shelf: yellow says what it needs", (yellow["why"] as String) == "Needs Shipwrights 25", str(yellow))
	_check("shelf: grey is for sale", (_row(a, 0)["why"] as String) == "")
	gs.reputation["shipwrights"] = 25
	_check("shelf: friendly gets yellow", (_row(ItemShop.shelf(gs, yard), 2)["why"] as String) == "")
	gs.reputation["shipwrights"] = -100
	_check("shelf: closed to an enemy", ItemShop.shelf(gs, yard).is_empty()
			and ItemShop.sell_price(gs, yard, _cannon()) == 0 and ItemShop.plans(gs, yard).is_empty())


func _test_buy_sell() -> void:
	var gs := GameState.new_game(1)
	var yard := _find(gs, "shipwrights", NpcStation.Kind.SHIPYARD)
	var s := _ship([Blocks.CARGO_L, Blocks.CARGO_M])
	var rows := ItemShop.shelf(gs, yard)
	var grey := _row(rows, 0)
	var id := grey["id"] as String
	var price := grey["price"] as int
	var left := grey["left"] as int
	_check("buy: no money, nothing", _with_credits(gs, price - 1) and ItemShop.buy(gs, s, yard, id) != ""
			and s.goods.is_empty() and gs.credits == price - 1)
	gs.credits = 1000000
	var rep := (gs.rep_cr.get("local", {}) as Dictionary).duplicate()
	for i in left:
		var why := ItemShop.buy(gs, s, yard, id)
		_check("buy: %d of %d" % [i + 1, left], why == "" and s.goods[id] == float(i + 1), why)
	_check("buy: paid", gs.credits == 1000000 - price * left, str(gs.credits))
	_check("buy: turnover counts for reputation", (gs.rep_cr.get("local", {}) as Dictionary) != rep or price * left >= Tuning.g().rep_trade_cr)
	_check("buy: no cost basis", gs.cost_basis.is_empty())
	_check("buy: sold out", ItemShop.buy(gs, s, yard, id) == "Sold out" and s.goods[id] == float(left))
	_check("buy: the shelf shows it", (_row(ItemShop.shelf(gs, yard), 0)["left"] as int) == 0)
	var loaded := GameState.from_dict(JSON.parse_string(JSON.stringify(gs.to_dict())) as Dictionary)
	_check("buy: what was sold is saved", (_row(ItemShop.shelf(loaded, yard), 0)["left"] as int) == 0)
	_check("buy: yellow needs standing", ItemShop.buy(gs, s, yard, _row(rows, 2)["id"] as String).begins_with("Needs"))
	_check("buy: not on the shelf", ItemShop.buy(gs, s, yard, Items.make_id("cannon_m", 3, "long")) != "")
	gs.world_time += 3600.0
	var next := ItemShop.shelf(gs, yard)
	gs.shelf_sold["s999_0"] = {"hour": 0, "sold": {id: 1}}
	_check("buy: next hour", ItemShop.buy(gs, s, yard, next[0]["id"] as String) == "")
	_check("buy: other hours are dropped", gs.shelf_sold.size() == 1, str(gs.shelf_sold))
	var tiny := _ship([])
	var room_why := ItemShop.buy(gs, tiny, yard, next[0]["id"] as String)
	_check("buy: no room, nothing paid or counted", room_why.contains("hold") and tiny.goods.is_empty()
			and (ItemShop.shelf(gs, yard)[0]["left"] as int) == (next[0]["left"] as int) - 1, room_why)

	# Selling: half where the faction makes the base, 0.6 elsewhere.
	var value := Items.value_cr(id)
	var made := Items.available(Items.make_id(Items.parse(id)["base"] as String, 0), "shipwrights",
			gs.galaxy.get_system(Trade.system_of(yard["id"] as String)).ring, "shop")
	_check("sell: price", made and ItemShop.sell_price(gs, yard, id) == roundi(value * 0.5),
			"%d %d" % [ItemShop.sell_price(gs, yard, id), value])
	var missile := Items.make_id("missile_m", 0)
	_check("sell: more where it is not made", ItemShop.sell_price(gs, yard, missile) == roundi(Items.value_cr(missile) * 0.6))
	_check("sell: materials at 0.6", ItemShop.sell_price(gs, yard, Economy.PIRATE_TECH) == 72
			and ItemShop.sell_price(gs, yard, Economy.RELIC_CORE) == 2400)
	_check("sell: goods are no business of the shelf", ItemShop.sell_price(gs, yard, Economy.STEEL) == 0
			and ItemShop.sell(gs, s, yard, Economy.STEEL, 1) != "")
	var before := gs.credits
	var held := s.goods[id] as float
	_check("sell: more than held", ItemShop.sell(gs, s, yard, id, int(held) + 1) != "" and s.goods[id] == held and gs.credits == before)
	_check("sell: nothing", ItemShop.sell(gs, s, yard, id, 0) != "" and ItemShop.sell(gs, s, yard, id, -2) != "" and s.goods[id] == held)
	_check("sell: one", ItemShop.sell(gs, s, yard, id, 1) == "" and s.hold_units(id) == held - 1.0
			and gs.credits == before + ItemShop.sell_price(gs, yard, id))
	s.goods[Economy.RELIC_CORE] = 2.0
	before = gs.credits
	_check("sell: a material", ItemShop.sell(gs, s, yard, Economy.RELIC_CORE, 2) == "" and not s.goods.has(Economy.RELIC_CORE)
			and gs.credits == before + 4800)
	_check("buy: a material is never sold", ItemShop.buy(gs, s, yard, Economy.RELIC_CORE) != "")
	var nest := {"kind": NpcStation.Kind.NEST, "faction": "pirates", "id": "s1_0"}
	_check("sell: not to pirates", ItemShop.sell(gs, s, nest, id, 1) != "" and ItemShop.shelf(gs, nest).is_empty()
			and ItemShop.buy(gs, s, nest, id) != "")
	s.free()
	tiny.free()


func _with_credits(gs: GameState, n: int) -> bool:
	gs.credits = n
	return true


func _test_plans() -> void:
	var gs := GameState.new_game(1)
	var yard := _find(gs, "shipwrights", NpcStation.Kind.SHIPYARD)
	var rows := ItemShop.plans(gs, yard)
	var ids: Array = rows.map(func(r: Dictionary) -> String: return r["id"] as String)
	_check("plans: the faction's yellows", ids.size() == 5 and ids.has("laser_m:2:long") and ids.has("shield_l:2:deep"), str(ids))
	var row := rows[0]
	var id := row["id"] as String
	var price := row["price"] as int
	_check("plans: price and need", price == 5 * Items.value_cr(id) and (row["why"] as String) == "Needs Shipwrights 60", str(row))
	gs.credits = 10000000
	_check("plans: not without standing", ItemShop.buy_plan(gs, yard, id).begins_with("Needs") and gs.item_plans.is_empty()
			and gs.credits == 10000000)
	gs.reputation["shipwrights"] = 60
	gs.credits = price - 1
	_check("plans: not without money", ItemShop.buy_plan(gs, yard, id) != "" and gs.item_plans.is_empty())
	gs.credits = price
	_check("plans: bought", ItemShop.buy_plan(gs, yard, id) == "" and gs.item_plans.has(id) and gs.credits == 0)
	gs.credits = price
	_check("plans: once", ItemShop.buy_plan(gs, yard, id) != "" and gs.item_plans.size() == 1 and gs.credits == price
			and (ItemShop.plans(gs, yard)[0]["why"] as String) != "")
	_check("plans: only what is offered", ItemShop.buy_plan(gs, yard, "cargo_m:2:large") != ""
			and ItemShop.buy_plan(gs, yard, "laser_m:3:long") != "")


## Every type, bought and sold back and moved about: the count stays and the money never grows.
func _test_pump() -> void:
	var gs := GameState.new_game(1)
	for f: String in gs.reputation:
		gs.reputation[f] = 60
	var st := _station()
	var s := _ship([Blocks.CARGO_L, Blocks.CARGO_L, Blocks.CARGO_L])
	var shops: Array[Dictionary] = []
	for f: String in ["shipwrights", "cranefolk", "salvagers", "lumen"]:
		for kind: int in [NpcStation.Kind.TRADE_POST, NpcStation.Kind.SHIPYARD, NpcStation.Kind.OUTPOST]:
			var e := _find(gs, f, kind)
			if not e.is_empty() and ItemShop.open(e):
				shops.append(e)
	var bad := ""
	var bought := 0
	for hour in 6:
		gs.world_time = hour * 3600.0
		for e in shops:
			for row in ItemShop.shelf(gs, e):
				var id := row["id"] as String
				gs.credits = 1000000
				if ItemShop.buy(gs, s, e, id) != "":
					continue
				bought += 1
				Trade.transfer_to_station(st, s, id, 1.0)
				Trade.transfer_to_ship(st, s, id, 1.0)
				for other in shops:
					if ItemShop.sell_price(gs, other, id) >= (row["price"] as int):
						bad = "%s pays %d for %s bought at %d" % [other["id"], ItemShop.sell_price(gs, other, id), id, row["price"]]
				if s.hold_units(id) != 1.0 or st.amount(id) != 0.0 or ItemShop.sell(gs, s, e, id, 1) != "" \
						or gs.credits >= 1000000 or s.hold_units(id) != 0.0:
					bad = "%s: %f aboard, %f stored, %d Cr" % [id, s.hold_units(id), st.amount(id), gs.credits]
	_check("pump: buy, move, sell never gains", bad == "" and bought > 20, "%s (%d bought)" % [bad, bought])
	s.free()
	st.free()
