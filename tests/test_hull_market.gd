extends SceneTree
## Hulls for sale at yards and trade posts (docs/plan-sandbox-3-ships.md, lane H2): which station sells what, offers per epoch,
## the hull itself (new and used), prices, buying, and that no way of buying, repairing, taking apart or selling earns money.
## Run: godot --audio-driver Dummy --headless --fixed-fps 60 --path . -s tests/test_hull_market.gd

const PUMP_OFFERS := 200
const NEED := {"fighter": 0, "corvette": 0, "miner": 0, "freighter": 25, "tug": 25, "frigate": 25, "cruiser": 60, "capital": 60}

var _failed := 0
var _state: GameState
## kind of yard -> Array of station entries: "used", "cranefolk", "shipwrights"
var _yards := {}
var _stored: Array[Dictionary] = []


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
	_state = GameState.new_game(1)
	_find_yards()
	_test_open()
	_test_offers()
	_test_hulls()
	_test_refusals()
	await _test_buy()
	_test_epochs()
	_test_pump()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _find_yards() -> void:
	_yards = {"used": [], "cranefolk": [], "shipwrights": [], "independent": [], "post": [], "nest": [], "pirates": []}
	for s in _state.galaxy.systems.size():
		var info := _state.galaxy.get_system(s)
		for e: Dictionary in SystemContent.describe(info, _state.galaxy).stations:
			var kind := e["kind"] as int
			var f := e["faction"] as String
			var sells := kind == NpcStation.Kind.SHIPYARD or kind == NpcStation.Kind.TRADE_POST
			if f == "salvagers" and sells and info.ring >= 1 and info.ring <= 3:
				(_yards["used"] as Array).append(e)
			elif (f == "cranefolk" or f == "shipwrights") and kind == NpcStation.Kind.SHIPYARD:
				(_yards[f] as Array).append(e)
			elif f == "" and kind == NpcStation.Kind.SHIPYARD:
				(_yards["independent"] as Array).append(e)
			elif f == "cranefolk" and kind == NpcStation.Kind.TRADE_POST:
				(_yards["post"] as Array).append(e)
			elif kind == NpcStation.Kind.NEST:
				(_yards["nest"] as Array).append(e)


func _yard(kind: String, i := 0) -> Dictionary:
	var a := _yards[kind] as Array
	return a[i % a.size()] as Dictionary


func _offers(state: GameState, entry: Dictionary) -> Array[Dictionary]:
	HullMarket.offers(state, entry)
	HullMarket.settle()
	return HullMarket.offers(state, entry)


func _rich() -> GameState:
	var s := GameState.new_game(1)
	s.credits = 10_000_000
	for f: String in ["salvagers", "cranefolk", "shipwrights"]:
		s.add_rep(f, 100 - s.rep(f))
	return s


func _test_open() -> void:
	for kind: String in ["used", "cranefolk", "shipwrights"]:
		var all := true
		for e: Dictionary in _yards[kind] as Array:
			all = all and HullMarket.open(e)
		_check("open: %s yards sell hulls" % kind, all and not (_yards[kind] as Array).is_empty(), str((_yards[kind] as Array).size()))
	for kind: String in ["independent", "post", "nest"]:
		var none := true
		for e: Dictionary in _yards[kind] as Array:
			none = none and not HullMarket.open(e)
		_check("open: no hulls at %s" % kind, none, "open")
	_check("open: not at home", not HullMarket.open({}), "open")
	var deep := _yard("used").duplicate()
	deep["id"] = "s%d_0" % Galaxy.ring_start(4)
	_check("open: used hulls only in rings 1 to 3", not HullMarket.open(deep), "open in ring 4")
	var pirate := _yard("used").duplicate()
	pirate["faction"] = "pirates"
	_check("open: not at a hostile station", not HullMarket.open(pirate), "open")


func _test_offers() -> void:
	var t0 := Time.get_ticks_usec()
	Fleet.warm_up()  # once a process; the game's first NPC ship has long done it
	print("  warm_up %.0f ms" % ((Time.get_ticks_usec() - t0) / 1000.0))
	t0 = Time.get_ticks_usec()
	var first := HullMarket.offers(_state, _yard("shipwrights"))
	var first_ms := (Time.get_ticks_usec() - t0) / 1000.0
	_check("offers: the first call does not wait for the hulls", first_ms < 30.0 and first.size() < 3, "%.1f ms, %d" % [first_ms, first.size()])
	HullMarket.settle()
	t0 = Time.get_ticks_usec()
	var offs := HullMarket.offers(_state, _yard("shipwrights"))
	var cached_ms := (Time.get_ticks_usec() - t0) / 1000.0
	_check("offers: cached call under 5 ms", cached_ms < 5.0, "%.2f ms" % cached_ms)
	_check("offers: three or four", offs.size() == 3 or offs.size() == 4, str(offs.size()))
	var classes := {"used": ["fighter", "corvette", "miner"], "cranefolk": ["miner", "freighter", "tug"],
			"shipwrights": ["frigate", "cruiser", "capital"]}
	for kind: String in classes:
		var seen := {}
		var good := true
		var why := ""
		for i in mini(3, (_yards[kind] as Array).size()):
			var e := _yard(kind, i)
			var list := _offers(_state, e)
			good = good and (list.size() == 3 or list.size() == 4)
			var last := 0
			for o in list:
				seen[o["class"]] = true
				if not (classes[kind] as Array).has(o["class"]) or (o["used"] as bool) != (kind == "used") or (o["price"] as int) < last \
						or (o["key"] as String).length() > 64 or (o["name"] as String) == "" or o["faction"] != e["faction"] \
						or (o["rep"] as int) != (NEED[o["class"]] as int):
					good = false
					why = str(o)
				last = o["price"] as int
				var sheet := o["sheet"] as Dictionary
				for k: String in ["class", "length_m", "blocks", "blocks_full", "hp_share", "goods_cap", "ore_cap", "accel", "shield",
						"weapons", "value_cr"]:
					if not sheet.has(k):
						good = false
						why = "sheet without " + k
		_check("offers: %s yards offer their classes, cheapest first" % kind, good, why + " " + str(seen.keys()))
	var again := _offers(_state, _yard("used"))
	var other := _state_at(_state.world_time)
	var same := _offers(other, _yard("used"))
	_check("offers: the same for everybody who asks", _keys(again) == _keys(same) and _prices(again) == _prices(same),
			"%s vs %s" % [_keys(again), _keys(same)])
	var later := _offers(_state_at(HullMarket.EPOCH_S * 3.0), _yard("used"))
	_check("offers: new after two hours", _keys(later) != _keys(again), str(_keys(later)))


func _state_at(t: float) -> GameState:
	var s := GameState.new_game(1)
	s.world_time = t
	return s


func _keys(list: Array[Dictionary]) -> Array:
	var out := []
	for o in list:
		out.append(o["key"])
	return out


func _prices(list: Array[Dictionary]) -> Array:
	var out := []
	for o in list:
		out.append(o["price"])
	return out


## Item bill of the blocks of `g` as build mode refunds them: a plain block its cost, a module its cost x the share left.
func _bill(g: VoxelGrid) -> Dictionary:
	var out := {}
	var member := {}
	var anchors := PackedInt32Array()
	for i in g.cells.size():
		if g.cells[i] != 0 and Modules.is_anchor(g.cells[i]):
			anchors.append(i)
			for c in Modules.module_cells(g, g.coords(i)):
				member[g.index(c.x, c.y, c.z)] = true
	for i in g.cells.size():
		var id := g.cells[i]
		if id == 0 or id == Blocks.CORE or Modules.is_filler(id):
			continue
		if member.has(i) and not Modules.is_anchor(id):
			continue
		var share := 1.0
		if Modules.is_anchor(id):
			var at := g.coords(i)
			share = float(Modules.module_cells(g, at).size()) / float(Modules.footprint_ids(id).size())
		var cost := Economy.cost_of(id)
		for item: String in cost:
			out[item] = (out.get(item, 0.0) as float) + (cost[item] as float) * share
	return out


func _value(bill: Dictionary) -> float:
	var v := 0.0
	for item: String in bill:
		v += (bill[item] as float) * (Economy.BASE_PRICE[item] as float)
	return v


## What taking apart `bill` returns to the holds with `debt` on the hull: the debt is paid first, per item.
func _refund(bill: Dictionary, debt: Dictionary) -> float:
	var v := 0.0
	for item: String in bill:
		v += maxf((bill[item] as float) - (debt.get(item, 0.0) as float), 0.0) * (Economy.BASE_PRICE[item] as float)
	return v


func _solid(g: VoxelGrid) -> int:
	var n := 0
	for i in g.cells.size():
		if g.cells[i] != 0:
			n += 1
	return n


func _connected(g: VoxelGrid) -> bool:
	var start := g.first_of(Blocks.CORE)
	if start < 0:
		return false
	var seen := {start: true}
	var q: Array[int] = [start]
	while not q.is_empty():
		var i := q.pop_back() as int
		for o in g.nb:
			if g.cells[i + o] != 0 and not seen.has(i + o):
				seen[i + o] = true
				q.append(i + o)
	return seen.size() == _solid(g)


func _facings(g: VoxelGrid) -> Array:
	var out := {}
	for i in Modules.anchors(g, Blocks.THRUSTER):
		out[g.rot[i] / 4] = true
	var list := out.keys()
	list.sort()
	return list


## "" when the hull passes what the player's own designs have to pass.
func _flaw(o: Dictionary, bp: Dictionary) -> String:
	var g := bp["grid"] as VoxelGrid
	var design := bp["design"] as VoxelGrid
	var vs := bp["voxel_size"] as float
	var cls := ShipClasses.get_def(o["class"] as String)
	if vs != 0.5:
		return "block size %f" % vs
	if g.first_of(Blocks.CORE) < 0:
		return "no core"
	if Modules.units(g, Blocks.THRUSTER) < 1:
		return "no thrusters"
	if Modules.units(g, Blocks.CARGO) < 1:
		return "no cargo bay"
	var cockpit := bp["cockpit"] as Vector3
	if cockpit == Vector3.ZERO:
		return "no cockpit"
	if _solid(design) > cls.player_budget:
		return "%d blocks over the budget %d" % [_solid(design), cls.player_budget]
	var box := ShieldSystem._grid_bounds(design).size
	var length := box[box.max_axis_index()] * vs
	if length < cls.length_min_m or length > cls.length_max_m:
		return "%.1f m is no %s" % [length, cls.id]
	var counts := {}
	for i in design.cells.size():
		if design.cells[i] != 0:
			counts[int(design.cells[i])] = (counts.get(int(design.cells[i]), 0) as int) + 1
	var no := ShipClasses.hardpoint_refusal(length, _solid(design), {}, DesignSheet.hardpoints(counts), 5)
	if no != "":
		return no
	if g.sx != design.sx or g.sy != design.sy or g.sz != design.sz:
		return "design and hull differ in size"
	if not _connected(g) or not _connected(design):
		return "loose parts"
	return ""


func _test_hulls() -> void:
	var flaws: Array[String] = []
	var used_bad := ""
	for kind: String in ["used", "cranefolk", "shipwrights"]:
		var list := _offers(_state, _yard(kind))
		for o in list:
			var bp := HullMarket.blueprint(o)
			var why := _flaw(o, bp)
			if why != "":
				flaws.append("%s %s: %s" % [kind, o["class"], why])
			var g := bp["grid"] as VoxelGrid
			var design := bp["design"] as VoxelGrid
			var sheet := o["sheet"] as Dictionary
			print("  %s %s %d Cr: %d of %d blocks, %.1f m, hp %.2f, accel %.1f, hold %d, weapons %d, shield %d" % [kind, o["class"], o["price"],
					_solid(g), _solid(design), sheet.get("length_m", 0.0), sheet.get("hp_share", 0.0), sheet.get("accel", 0.0),
					roundi(sheet.get("goods_cap", 0.0) as float), sheet.get("weapons", 0), roundi(sheet.get("shield", 0.0) as float)])
			if (sheet["blocks"] as int) != _solid(g) or (sheet["blocks_full"] as int) != _solid(design) or (sheet["accel"] as float) < 1.0:
				flaws.append("sheet: %s" % str(sheet))
			if kind == "used":
				var share := float(_solid(g)) / float(_solid(design))
				var worn := 0
				for i in g.cells.size():
					if g.cells[i] != 0:
						if g.cells[i] != design.cells[i] or g.hp[i] <= 0.0:
							used_bad = "cell differs from the design"
						if g.hp[i] < Blocks.HP[g.cells[i]]:
							worn += 1
				if share < 0.55 or share > 0.85:
					used_bad = "%.2f of the blocks" % share
				elif worn < _solid(g) / 10:
					used_bad = "only %d worn blocks" % worn
				elif _facings(g) != _facings(design):
					used_bad = "a thrust direction is gone"
				elif (sheet["hp_share"] as float) >= share or (sheet["hp_share"] as float) < 0.3:
					used_bad = "hp share %.2f" % (sheet["hp_share"] as float)
				var price := ceili(0.6 * _value(_bill(g)))
				if absi((o["price"] as int) - price) > 1:
					used_bad = "price %d, 0.6 of what is left is %d" % [o["price"], price]
				var quote := ShipRepair.quote_grids(g, design)
				if (quote.get("cells", 0) as int) != _solid(design) - _solid(g) or (quote.get("credits", 0) as int) <= 0:
					used_bad = "repair quote %s" % str(quote)
			else:
				if _solid(g) != _solid(design):
					flaws.append("new hull with holes")
				var price := ceili(1.15 * _value(_bill(g)))
				if absi((o["price"] as int) - price) > 1:
					flaws.append("%s price %d, material x 1.15 is %d" % [o["class"], o["price"], price])
	_check("hulls: pass the rules for his own designs and fly", flaws.is_empty(), "; ".join(flaws))
	_check("hulls: used ones have 55 to 85 %, worn, with core, cockpit and thrust", used_bad == "", used_bad)
	_test_arms()
	var allied := _rich()
	var new_list := _offers(allied, _yard("cranefolk"))
	var cold := _offers(_state, _yard("cranefolk"))
	var ok := true
	for i in new_list.size():
		var g := HullMarket.blueprint(new_list[i])["grid"] as VoxelGrid
		ok = ok and absi((new_list[i]["price"] as int) - ceili(1.15 * 0.9 * _value(_bill(g)))) <= 1 \
				and (new_list[i]["price"] as int) < (cold[i]["price"] as int)
	_check("price: 10 % less from standing 60", ok, "%s vs %s" % [_prices(new_list), _prices(cold)])


## A warship from the yard is one of its class: mounts by its size and blocks, all its turrets, its shields and a hold.
func _test_arms() -> void:
	var bad: Array[String] = []
	for cls: String in HullMarket.ARMS:
		var row := HullMarket.ARMS[cls] as Dictionary
		var large := (row["turrets"] as Array).filter(func(id: String) -> bool: return Weapons.get_def(id).size == "L").size()
		for s: int in [3, 11, 42]:
			var rec := HullMarket._make(HullMarket._player_class(cls), "shipwrights", s, false)[0] as Dictionary
			var g := rec["design"] as VoxelGrid
			var sheet := rec["sheet"] as Dictionary
			var points := DesignSheet.live(g, rec["voxel_size"] as float)["points"] as Dictionary
			var by_size := ShipClasses.hull_class(sheet["length_m"] as float, g.count).id
			var refused := ShipClasses.hardpoint_refusal(sheet["length_m"] as float, g.count, {}, points, 5)
			if by_size != cls or refused != "" or (points["shield"] as int) != (row["shields"] as int) or (points["l"] as int) != large \
					or (sheet["weapons"] as int) < (row["turrets"] as Array).size() or (sheet["goods_cap"] as float) <= 0.0 \
					or Modules.units(g, Blocks.THRUSTER) < (row["thrusters"] as int):
				bad.append("%s %d: counts as %s, %s, %s" % [cls, s, by_size, points, refused])
	_check("hulls: a warship has the arms, shields and thrusters of its class", bad.is_empty(), "; ".join(bad))


func _fake_store(state: GameState, snap: Dictionary, name: String, system: int, station: String, style: int, debt: Dictionary) -> int:
	_stored.append({"snap": snap, "name": name, "system": system, "station": station, "style": style, "debt": debt})
	state.hangar_seq += 1
	return state.hangar_seq


func _full_store(_s: GameState, _snap: Dictionary, _name: String, _system: int, _station: String, _style: int, _debt: Dictionary) -> int:
	return 0


func _test_refusals() -> void:
	var entry := _yard("shipwrights")
	var s := _rich()
	var list := _offers(s, entry)
	var top := list.back() as Dictionary
	var key := top["key"] as String
	s.credits = (top["price"] as int) - 1
	_check("refusal: names the price", HullMarket.refusal(s, entry, key).contains("credits"), HullMarket.refusal(s, entry, key))
	s.credits = 10_000_000
	_check("refusal: none when he can", HullMarket.refusal(s, entry, key) == "", HullMarket.refusal(s, entry, key))
	s.add_rep("shipwrights", -100)
	s.add_rep("shipwrights", (top["rep"] as int) - 1 - s.rep("shipwrights"))
	_check("refusal: names the standing", HullMarket.refusal(s, entry, key).contains("standing"), HullMarket.refusal(s, entry, key))
	s.add_rep("shipwrights", -100 - s.rep("shipwrights"))
	_check("refusal: hostile standing", HullMarket.refusal(s, entry, key) == "Docking refused" and _offers(s, entry).is_empty(),
			HullMarket.refusal(s, entry, key))
	s.add_rep("shipwrights", 200)
	for i in Hangar.MAX_SHIPS:
		s.hangar.append({"id": i + 1, "name": "x", "state": Hangar.HERE, "station": "home"})
	_check("refusal: full list", HullMarket.refusal(s, entry, key) == "Your list of ships is full", HullMarket.refusal(s, entry, key))
	s.hangar.clear()
	_check("refusal: unknown offer", HullMarket.refusal(s, entry, "nonsense") != "", "none")
	_check("refusal: nothing at home", HullMarket.refusal(s, {}, key) == "Not for sale here", HullMarket.refusal(s, {}, key))


func _test_buy() -> void:
	# The list of ships of another lane says full: nothing is taken.
	var entry := _yard("used")
	var s := _rich()
	var list := _offers(s, entry)
	var key := list[0]["key"] as String
	HullMarket.store_hook = _full_store
	var why := HullMarket.buy(s, entry, key)
	_check("buy: a full list takes no money", why == "Your list of ships is full" and s.credits == 10_000_000 and s.hulls_sold.is_empty()
			and _offers(s, entry).size() == list.size(), "%s %d" % [why, s.credits])
	HullMarket.store_hook = _fake_store
	s.add_rep("salvagers", -s.rep("salvagers"))
	var rep0 := s.rep("salvagers")
	s.credits = 100_000
	var o := list.back() as Dictionary
	_stored.clear()
	why = HullMarket.buy(s, entry, o["key"] as String)
	_check("buy: credits, standing and the offer", why == "" and s.credits == 100_000 - (o["price"] as int) and s.rep("salvagers") > rep0
			and not _keys(_offers(s, entry)).has(o["key"]) and _offers(s, entry).size() == list.size() - 1,
			"%s %d rep %d" % [why, s.credits, s.rep("salvagers")])
	_check("buy: sold is refused by name", HullMarket.refusal(s, entry, o["key"] as String) == "Already sold",
			HullMarket.refusal(s, entry, o["key"] as String))
	if _stored.is_empty():
		_check("buy: the hull is stored", false, "not stored")
		return
	var st := _stored[0]
	_check("buy: stored at this station with a name", (st["station"] as String) == (entry["id"] as String) and (st["system"] as int) == Trade.system_of(entry["id"] as String)
			and (st["name"] as String) != "", str([st["station"], st["system"], st["name"]]))
	var bp := HullMarket.blueprint(o)
	var full := _bill(bp["design"] as VoxelGrid)
	var debt := st["debt"] as Dictionary
	var right := debt.size() == full.size()
	for item: String in full:
		right = right and absf((debt.get(item, 0.0) as float) - 0.4 * (full[item] as float)) < 0.01
	_check("buy: a used hull carries 0.4 of its design as debt", right, "%s vs %s" % [debt, full])
	# The snapshot is what SaveGame writes: it survives JSON and builds a flying, repairable ship.
	var back: Variant = JSON.parse_string(JSON.stringify(st["snap"]))
	s.ship = back as Dictionary
	var r := SaveGame.restore_ship(s)
	_check("buy: SaveGame reads the snapshot", not r.is_empty() and r.get("design") != null, "not read")
	if r.is_empty():
		return
	var holder := Node3D.new()
	root.add_child(holder)
	var ship := Ship.new()
	holder.add_child(ship)
	SaveGame.apply_ship(ship, r)
	await physics_frame
	var sheet := o["sheet"] as Dictionary
	_check("buy: the ship flies", ship.n_thrusters > 0 and ship.voxel_size == 0.5 and ship.grid.count == (sheet["blocks"] as int)
			and ship.cockpit_local != Vector3.ZERO, "%d thrusters, %d blocks" % [ship.n_thrusters, ship.grid.count])
	_check("buy: it shows its damage", ship.design.count == (sheet["blocks_full"] as int)
			and absf(ship.hull_fraction() - (sheet["hp_share"] as float)) < 0.02, "%.2f vs %.2f" % [ship.hull_fraction(), sheet["hp_share"]])
	var quote := ShipRepair.quote_grids(ship.grid, ship.design)
	_check("buy: a yard can repair it", (quote.get("cells", 0) as int) == ship.design.count - ship.grid.count, str(quote))
	holder.queue_free()
	# A new hull has no debt.
	var yard := _yard("cranefolk")
	var fresh := _offers(s, yard)
	s.credits = 1_000_000
	_stored.clear()
	why = HullMarket.buy(s, yard, fresh[0]["key"] as String)
	_check("buy: a new hull has no debt", why == "" and _stored.size() == 1 and (_stored[0]["debt"] as Dictionary).is_empty(), why)


func _test_epochs() -> void:
	var entry := _yard("used")
	var s := _rich()
	HullMarket.store_hook = _fake_store
	var list := _offers(s, entry)
	HullMarket.buy(s, entry, list[0]["key"] as String)
	var t := GameState.from_dict(JSON.parse_string(JSON.stringify(s.to_dict())) as Dictionary)
	_check("sold: kept in the save", _offers(t, entry).size() == list.size() - 1, str(_offers(t, entry).size()))
	t.world_time += HullMarket.EPOCH_S
	t.credits = 10_000_000
	var next := _offers(t, entry)
	_check("sold: the next epoch has its full list", next.size() >= 3, str(next.size()))
	_check("sold: an offer of last epoch is gone", HullMarket.refusal(t, entry, list[1]["key"] as String) != "", "still sold")
	var other := _yard("used", 1)
	var there := _offers(t, other)
	HullMarket.buy(t, other, there[0]["key"] as String)
	_check("sold: old epochs are dropped", t.hulls_sold.size() == 1 and t.hulls_sold.has(other["id"]), str(t.hulls_sold))


## Every way out of a bought hull returns at most what went in, at base prices: taking it apart, repairing it first, selling it.
func _test_pump() -> void:
	var s := _rich()
	HullMarket.store_hook = _fake_store
	var seen := 0
	var bad := ""
	var tally := {}
	var worst := 0.0
	var epoch := 10
	while seen < PUMP_OFFERS and epoch < 200:
		s.world_time = HullMarket.EPOCH_S * float(epoch)
		var kind: String = ["used", "cranefolk", "used", "shipwrights"][epoch % 4] if epoch % 8 != 7 else "used"
		var entry := _yard(kind, epoch / 4)
		# Every other yard at full price.
		s.add_rep(entry["faction"] as String, -100 if epoch % 2 == 0 else 100)
		if s.rep(entry["faction"] as String) < 0:
			s.add_rep(entry["faction"] as String, 100 if epoch % 2 == 0 else 0)
		for o in _offers(s, entry):
			var bp := HullMarket.blueprint(o)
			var g := bp["grid"] as VoxelGrid
			var design := bp["design"] as VoxelGrid
			var paid := float(o["price"] as int)
			var left := _bill(g)
			var full := _bill(design)
			var debt := {}
			if o["used"] as bool:
				s.credits = 10_000_000
				_stored.clear()
				s.add_rep(entry["faction"] as String, 100 - s.rep(entry["faction"] as String))
				if HullMarket.buy(s, entry, o["key"] as String) == "":
					debt = _stored[0]["debt"] as Dictionary
					paid = float(10_000_000 - s.credits)
					s.hangar.clear()
				else:
					bad = "not bought"
			var repaired := paid + float(ShipRepair.quote_grids(g, design).get("credits", 0) as int)
			var debt_cr := _value(debt)
			var ways := {
				"take apart": [_refund(left, debt), paid],
				"repair and take apart": [_refund(full, debt), repaired],
				"sell": [0.5 * maxf(_value(left) - debt_cr, 0.0), paid],
				"repair and sell": [0.5 * maxf(_value(full) - debt_cr, 0.0), repaired],
			}
			for way: String in ways:
				var got := (ways[way] as Array)[0] as float
				var cost := (ways[way] as Array)[1] as float
				worst = maxf(worst, got / maxf(cost, 1.0))
				if got > cost + 0.5:
					bad = "%s %s: %s returns %.0f for %.0f" % [kind, o["class"], way, got, cost]
			tally["%s %s" % [kind, o["class"]]] = (tally.get("%s %s" % [kind, o["class"]], 0) as int) + 1
			seen += 1
		epoch += 1
	print("  pump: ", tally)
	_check("pump: %d offers, nothing earns (best way returns %.3f of what went in)" % [seen, worst], seen >= PUMP_OFFERS and bad == "", bad)
