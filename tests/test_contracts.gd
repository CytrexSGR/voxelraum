extends SceneTree
## Build contracts at the home station (docs/plan-builder-1.md, P3b): three contracts from data, checked with
## DesignSheet, paid once in credits and reputation, the unlock they open, the Contracts tab, the save, and that
## a delivery touches no market.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_contracts.gd
##
## Expected sheet values come from tests/test_design_sheet.gd (hand-computed there): frigate 1708 blocks, cargo 48,
## 3.918 m/s^2, HP 95887, 8 turrets at 1460/s, no shield, 20.5 m long; scout 456 blocks, no cargo, 12.0 m/s^2, HP 15610,
## 3 turrets at 530/s, no shield, 11.5 m long; the player ship 2 lasers and one 2000 shield, 18 m long, acceleration about
## 17. The verdicts below follow from the three contracts in data/world/contracts/contracts.json:
##   cranefolk_freight   800 Cr, +10:  blocks >= 600, cargo >= 40, accel >= 3
##   shipwrights_gunboat 1500 Cr, +15: turrets >= 4, dps >= 1000, HP >= 40000, accel >= 3
##   lumen_courier       1000 Cr, +10: blocks >= 250, length <= 22 m, shield >= 2000, accel >= 8

var _failed := 0
var _holder: Node3D
var _scratch := ""
var _frigate := ""      # the user's own saved copy of the frigate design
var _scout := ""        # the user's own saved copy of the scout design
var _frigate_ex := ""   # the shipped example (read-only, does not count for a contract)
var _scout_ex := ""
var _courier := ""


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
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
	_holder = Node3D.new()
	root.add_child(_holder)
	_prepare_blueprints()
	_test_data()
	_test_verdicts()
	_test_pay_and_unlock()
	_test_refusal_changes_nothing()
	_test_examples_do_not_pay()
	_test_save()
	_test_reachable_at_offer()
	_test_no_market()
	await _test_build_menu()
	await _test_menu()
	BlueprintStore.dir_override = ""
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


## Scratch blueprint folder: frigate and scout as examples, the player ship as the user's own "Courier".
func _prepare_blueprints() -> void:
	_scratch = OS.get_user_data_dir().path_join("contracts_test_bp")
	DirAccess.make_dir_recursive_absolute(_scratch.path_join("examples"))
	for n: String in ["frigate", "scout"]:
		var f := FileAccess.open("res://data/blueprints/%s.vxbp" % n, FileAccess.READ)
		var out := FileAccess.open(_scratch.path_join("examples").path_join(n + ".vxbp"), FileAccess.WRITE)
		out.store_string(f.get_as_text())
		out.close()
	BlueprintStore.dir_override = _scratch
	var g := Blueprints.player()["grid"] as VoxelGrid
	var clip := VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(g.sx - 1, g.sy - 1, g.sz - 1))
	BlueprintStore.save(clip, "Courier")
	for e in BlueprintStore.list():
		if e["example"] as bool:
			match (e["path"] as String).get_file().get_basename():   # the file, not the name it is shown by
				"frigate":
					_frigate_ex = e["path"] as String
				"scout":
					_scout_ex = e["path"] as String
	# The designs the player saved themselves: same cells as the examples, but delivering them is what counts.
	BlueprintStore.save(BlueprintStore.load_clip(_frigate_ex), "My frigate")
	BlueprintStore.save(BlueprintStore.load_clip(_scout_ex), "My scout")
	for e in BlueprintStore.list():
		if e["example"] as bool:
			continue
		match (e["name"] as String).to_lower():
			"my frigate":
				_frigate = e["path"] as String
			"my scout":
				_scout = e["path"] as String
			"courier":
				_courier = e["path"] as String


func _fresh_state() -> GameState:
	return GameState.new_game(7)


func _ctx(state: GameState) -> UiCommands.Ctx:
	return UiCommands.Ctx.new(state, null, null, null, "home")


func _fails(contract_id: String, path: String) -> Array[String]:
	return Contracts.check(Contracts.find(contract_id), BlueprintStore.load_clip(path))


func _has_text(list: Array[String], start: String) -> bool:
	for t in list:
		if t.begins_with(start):
			return true
	return false


# --- data ----------------------------------------------------------------------------------------

func _test_data() -> void:
	_check("blueprints: own frigate, own scout, the player ship and both examples are in the list", _frigate != "" and _scout != "" and _courier != "" and _frigate_ex != "" and _scout_ex != "", "%s %s %s %s %s" % [_frigate, _scout, _courier, _frigate_ex, _scout_ex])
	var all := Contracts.all()
	_check("data: three contracts", all.size() == 3, str(all.size()))
	var templates: Array[String] = []
	var ids := {}
	for c in all:
		templates.append(c["template"] as String)
		ids[c["id"]] = true
		_check("data: %s has a known faction, a payout and requirements" % c["id"], Factions.get_def(c["faction"] as String) != null
			and (c["reward_cr"] as int) > 0 and (c["reward_rep"] as int) > 0 and not (c["requires"] as Array).is_empty())
	templates.sort()
	_check("data: three templates, one each", templates == (["gunboat", "hauler", "shielded"] as Array[String]) and ids.size() == 3, str(templates))
	var f := Contracts.find("cranefolk_freight")
	var g := Contracts.find("shipwrights_gunboat")
	var l := Contracts.find("lumen_courier")
	_check("data: stated amounts 800/10, 1500/15, 1000/10",
		(f["reward_cr"] as int) == 800 and (f["reward_rep"] as int) == 10 and (g["reward_cr"] as int) == 1500 and (g["reward_rep"] as int) == 15
		and (l["reward_cr"] as int) == 1000 and (l["reward_rep"] as int) == 10)
	_check("data: no such contract", Contracts.find("nope").is_empty())


# --- verdicts (hand-computed, see the header) ----------------------------------------------------

func _test_verdicts() -> void:
	_check("frigate meets the freighter", _fails("cranefolk_freight", _frigate).is_empty(), str(_fails("cranefolk_freight", _frigate)))
	_check("frigate meets the gunboat", _fails("shipwrights_gunboat", _frigate).is_empty(), str(_fails("shipwrights_gunboat", _frigate)))
	var fc := _fails("lumen_courier", _frigate)
	_check("frigate fails the courier on exactly the shield and the acceleration", fc.size() == 2 and _has_text(fc, "Shield 0") and _has_text(fc, "Acceleration 3.9"), str(fc))
	var sh := _fails("cranefolk_freight", _scout)
	_check("scout fails the freighter on blocks and cargo, not on acceleration", sh.size() == 2 and _has_text(sh, "Blocks 456, needs at least 600") and _has_text(sh, "Cargo 0, needs at least 40"), str(sh))
	var sg := _fails("shipwrights_gunboat", _scout)
	_check("scout fails the gunboat on turrets, damage and HP, all three listed", sg.size() == 3 and _has_text(sg, "Turrets 3, needs at least 4")
		and _has_text(sg, "Weapon damage 530/s, needs at least 1000/s") and _has_text(sg, "Hull HP 15610, needs at least 40000"), str(sg))
	var sc := _fails("lumen_courier", _scout)
	_check("scout fails the courier on the shield only", sc.size() == 1 and _has_text(sc, "Shield 0, needs at least 2000"), str(sc))
	_check("the player ship meets the courier", _fails("lumen_courier", _courier).is_empty(), str(_fails("lumen_courier", _courier)))
	var cg := _fails("shipwrights_gunboat", _courier)
	_check("the player ship fails the gunboat on turrets and damage", _has_text(cg, "Turrets 2, needs at least 4") and _has_text(cg, "Weapon damage 400/s"), str(cg))
	_check("no design: one text", Contracts.check_sheet(Contracts.find("cranefolk_freight"), {}) == (["Choose a saved blueprint"] as Array[String]))
	# The limit itself is inside: exactly 40 cargo passes, 39.9 fails.
	var sheet := {"blocks": 700, "cargo": 40.0, "accel": 3.0, "size_m": Vector3(5, 5, 5)}
	_check("a value exactly at the minimum passes", Contracts.check_sheet(Contracts.find("cranefolk_freight"), sheet).is_empty())
	sheet["cargo"] = 39.9
	_check("a value just below the minimum fails", Contracts.check_sheet(Contracts.find("cranefolk_freight"), sheet).size() == 1)
	var sheet2 := {"blocks": 300, "shields": {"capacity": 2000.0}, "accel": 8.0, "size_m": Vector3(22.0, 3, 3)}
	_check("a length exactly at the maximum passes", Contracts.check_sheet(Contracts.find("lumen_courier"), sheet2).is_empty())
	sheet2["size_m"] = Vector3(22.5, 3, 3)
	_check("a length above the maximum fails", Contracts.check_sheet(Contracts.find("lumen_courier"), sheet2).size() == 1)


# --- paying, once, and what it opens -------------------------------------------------------------

func _test_pay_and_unlock() -> void:
	var st := _fresh_state()
	var cr0 := st.credits
	var r0 := st.rep("cranefolk")
	_check("start: credits 500, no reputation", cr0 == Economy.START_CREDITS and r0 == 0 and st.contracts_done.is_empty())
	_check("start: GIRDER, FOUNDRY locked", not st.unlocked_block(Blocks.GIRDER) and not st.unlocked_block(Blocks.FOUNDRY))
	var r := UiCommands.run_direct("deliver_contract", {"contract": "cranefolk_freight", "clip": _frigate}, _ctx(st))
	_check("freighter: delivered", r.ok, "%s %s" % [r.code, r.reason])
	_check("freighter: exactly +800 Cr", st.credits == cr0 + 800, str(st.credits))
	_check("freighter: exactly +10 Cranefolk, others untouched", st.rep("cranefolk") == r0 + 10 and st.rep("shipwrights") == 0 and st.rep("lumen") == 0)
	_check("freighter: marked done", Contracts.is_done(st, "cranefolk_freight") and not Contracts.is_done(st, "lumen_courier"))
	_check("freighter: the result names what it opened", r.ok and (r.data["opened"] as Array) == ["Girder", "Foundry"] and (r.data["balance"] as int) == st.credits, str(r.data))
	_check("freighter: GIRDER and FOUNDRY open, BOOM (15) still locked", st.unlocked_block(Blocks.GIRDER) and st.unlocked_block(Blocks.FOUNDRY) and not st.unlocked_block(Blocks.BOOM))
	var nxt := Contracts.next_unlock(st, "cranefolk")
	_check("freighter: the next unlock is BOOM at Cranefolk 15", (nxt["text"] as String) == "Boom" and (nxt["rep"] as int) == 15, str(nxt))
	var again := UiCommands.run_direct("deliver_contract", {"contract": "cranefolk_freight", "clip": _frigate}, _ctx(st))
	_check("freighter: a second delivery is refused and pays nothing", not again.ok and again.reason == "Already delivered" and st.credits == cr0 + 800 and st.rep("cranefolk") == 10, again.reason)
	# The other two pay their own amounts.
	var g := UiCommands.run_direct("deliver_contract", {"contract": "shipwrights_gunboat", "clip": _frigate}, _ctx(st))
	_check("gunboat: exactly +1500 Cr and +15 Shipwrights", g.ok and st.credits == cr0 + 2300 and st.rep("shipwrights") == 15, "%s %d" % [g.reason, st.credits])
	_check("gunboat: opens ELECTRONICS_FAB (15)", g.ok and (g.data["opened"] as Array).has("Electronics Fab") and st.unlocked_block(Blocks.ELECTRONICS_FAB), str(g.data))
	var l := UiCommands.run_direct("deliver_contract", {"contract": "lumen_courier", "clip": _courier}, _ctx(st))
	_check("courier: exactly +1000 Cr and +10 Lumen", l.ok and st.credits == cr0 + 3300 and st.rep("lumen") == 10, "%s %d" % [l.reason, st.credits])
	_check("courier: opens GREENHOUSE and the four paints (5)", l.ok and (l.data["opened"] as Array).has("Greenhouse") and (l.data["opened"] as Array).has("Paint 5") and st.unlocked_block(Blocks.GREENHOUSE), str(l.data))
	_check("unknown contract and unknown blueprint are refused", UiCommands.run_direct("deliver_contract", {"contract": "nope", "clip": _frigate}, _ctx(st)).code == "invalid_target"
		and UiCommands.run_direct("deliver_contract", {"contract": "lumen_courier", "clip": "user://not_listed.vxbp"}, _ctx(st)).code == "invalid_target")


func _test_refusal_changes_nothing() -> void:
	var st := _fresh_state()
	var before := JSON.stringify(st.to_dict())
	var r := UiCommands.run_direct("deliver_contract", {"contract": "shipwrights_gunboat", "clip": _scout}, _ctx(st))
	_check("invalid design: refused", not r.ok and r.code == "refused", "%s %s" % [r.code, r.reason])
	var parts := r.reason.split("; ")
	_check("invalid design: the reason lists every failed requirement (3)", parts.size() == 3 and r.reason.contains("Turrets") and r.reason.contains("Weapon damage") and r.reason.contains("Hull HP"), r.reason)
	_check("invalid design: credits, reputation, contracts and everything else unchanged", JSON.stringify(st.to_dict()) == before)
	_check("invalid design: nothing unlocked", not st.unlocked_block(Blocks.ELECTRONICS_FAB))


## The shipped examples (and faction blueprints) are in BlueprintStore.list() but are not the player's design:
## the frigate example alone would pay the freighter and the gunboat in a fresh game.
func _test_examples_do_not_pay() -> void:
	var real := false
	for name_i in 2:
		# Second pass: the real list with no scratch folder, as a new game sees it (res://data/blueprints/).
		if name_i == 1:
			BlueprintStore.dir_override = ""
			real = true
		var frigate := _frigate_ex
		if real:
			frigate = ""
			for e in BlueprintStore.list():
				if (e["example"] as bool) and (e["path"] as String).get_file() == "frigate.vxbp":
					frigate = e["path"] as String
		var tag := "real list: " if real else "scratch list: "
		_check(tag + "the frigate example is listed as an example", frigate != "", frigate)
		var st := _fresh_state()
		var before := JSON.stringify(st.to_dict())
		for cid: String in ["cranefolk_freight", "shipwrights_gunboat", "lumen_courier"]:
			var r := UiCommands.run_direct("deliver_contract", {"contract": cid, "clip": frigate}, _ctx(st))
			_check(tag + "%s: the frigate example does not pay" % cid, not r.ok and r.code == "invalid_target", "%s %s" % [r.code, r.reason])
		_check(tag + "the examples changed nothing (credits, reputation, contracts, unlocks)", JSON.stringify(st.to_dict()) == before and not st.unlocked_block(Blocks.GIRDER))
	BlueprintStore.dir_override = _scratch
	# A faction blueprint (read-only extra source) is no design of the player either.
	BlueprintStore.extra_sources = func() -> Array: return [{"path": _frigate_ex, "faction": "Cranefolk", "name": "Bought hull"}]
	var st2 := _fresh_state()
	var x := UiCommands.run_direct("deliver_contract", {"contract": "cranefolk_freight", "clip": _frigate_ex}, _ctx(st2))
	_check("a faction blueprint at the same path as an example is refused too", not x.ok and x.code == "invalid_target" and st2.credits == _fresh_state().credits, x.reason)
	BlueprintStore.extra_sources = Callable()
	# The player's own copy of the same design does pay (the contract is about the design, not the file).
	var own := UiCommands.run_direct("deliver_contract", {"contract": "cranefolk_freight", "clip": _frigate}, _ctx(st2))
	_check("the player's own saved frigate design does pay", own.ok and st2.rep("cranefolk") == 10, own.reason)


# --- save ----------------------------------------------------------------------------------------

# --- every offered contract can be met with what is open when it is offered ----------------------------

## Playtest 2026-12-13 logged the courier as out of reach. Its picker did show the own copy of the starting ship as "Meets the
## contract" (final2/log.txt, "Skiff"); the script had only looked at the frigate copy. This test makes the rule explicit:
## for every contract of the file a design is BUILT (not copied) from blocks that are open at offer time (a new game: no
## reputation, so no faction-locked block; shipyard level at most `OFFER_LEVEL`, one upgrade the starting stock pays) and
## meets the contract inside the ship class of that level.
const OFFER_LEVEL := 2
const VS := 0.5


func _allowed_at(state: GameState, level: int) -> Array[int]:
	var out: Array[int] = []
	for id in Economy.SHIP_PALETTE:
		if state.unlocked_block(id) and (Economy.SHIP_UNLOCK.get(id, 1) as int) <= level:
			out.append(id)
	return out


## Free anchor for module `id` (rotation 0) inside the hull box `g`: carves its footprint, stamps it, marks the cells taken.
func _put_module(g: VoxelGrid, id: int, taken: Dictionary) -> bool:
	var offs := Modules.footprint(id, 0)
	for z in range(1, g.sz - 1):
		for y in range(1, g.sy - 1):
			for x in range(1, g.sx - 1):
				var a := Vector3i(x, y, z)
				var free := true
				for o in offs:
					var c := a + o
					if not g.inside(c.x, c.y, c.z) or taken.has(c):
						free = false
						break
				if not free:
					continue
				for o in offs:
					g.set_at(a.x + o.x, a.y + o.y, a.z + o.z, 0)
				if not Modules.stamp(g, a, id, 0):
					return false
				for o in offs:
					taken[a + o] = true
				return true
	return false


## The best allowed block of a family by `score`, -1 when none is open.
func _best(allowed: Array[int], pick: Callable) -> int:
	var best := -1
	var best_score := -1.0
	for id in allowed:
		var sc := pick.call(id) as float
		if sc > best_score:
			best_score = sc
			best = id
	return best if best_score > 0.0 else -1


## A design for `contract` from `allowed` only: a solid armour (else hull) box, then shield generators, cargo bays, weapons and
## thrusters as the requirements ask until the sheet meets them. Null when the blocks cannot do it.
func _build_for(contract: Dictionary, allowed: Array[int], cls: ShipClassDef) -> VoxelClip:
	var need := {}
	for r_v: Variant in contract["requires"] as Array:
		var r := r_v as Dictionary
		need[r["stat"]] = r
	var min_of := func(stat: String) -> float: return ((need[stat] as Dictionary).get("min", 0.0) as float) if need.has(stat) else 0.0
	var hull := Blocks.ARMOR if allowed.has(Blocks.ARMOR) else Blocks.HULL
	var max_len := int(floorf(minf(cls.length_max_m, (((need["length"] as Dictionary).get("max", 1000.0) as float) if need.has("length") else 1000.0)) / VS))
	var volume := maxi(int(min_of.call("blocks") as float * 1.4), 400)
	var sx := 10
	var sy := 8
	var sz := mini(int(ceilf(float(volume) / float(sx * sy))) + 2, max_len)
	if sx * sy * sz > cls.player_budget:
		return null
	var g := VoxelGrid.new(sx, sy, sz)
	for z in sz:
		for y in sy:
			for x in sx:
				g.set_at(x, y, z, hull)
	var taken := {}
	var shield := _best(allowed, func(id: int) -> float: return Weapons.shield_def(id).capacity if Weapons.shield_def(id) != null else 0.0)
	var cargo := _best(allowed, func(id: int) -> float: return float(Modules.POWER.get(id, 1) as int) if Modules.FAMILY.get(id, -1) == Blocks.CARGO else 0.0)
	var gun := _best(allowed, func(id: int) -> float: return Weapons.dps(Weapons.for_block(id), 0) / float(Modules.footprint_ids(id).size()) if Weapons.for_block(id) != null else 0.0)
	var thr := _best(allowed, func(id: int) -> float: return float(Modules.POWER.get(id, 1) as int) if Modules.FAMILY.get(id, -1) == Blocks.THRUSTER else 0.0)
	for k in 12:
		var sheet := DesignSheet.measure_grid(g, VS)
		var fails := Contracts.check_sheet(contract, sheet)
		if fails.is_empty():
			return VoxelClip.from_region(g, Vector3i.ZERO, Vector3i(sx - 1, sy - 1, sz - 1))
		var add := -1
		if Contracts.stat_value(sheet, "shield") < min_of.call("shield") as float:
			add = shield
		elif Contracts.stat_value(sheet, "cargo") < min_of.call("cargo") as float:
			add = cargo
		elif Contracts.stat_value(sheet, "turrets") < min_of.call("turrets") as float or Contracts.stat_value(sheet, "dps") < min_of.call("dps") as float:
			add = gun
		elif Contracts.stat_value(sheet, "accel") < min_of.call("accel") as float:
			add = thr
		if add < 0 or not _put_module(g, add, taken):
			return null
	return null


func _test_reachable_at_offer() -> void:
	var st := _fresh_state()
	# one shipyard upgrade is what the offer level costs: the starting stock pays it
	var up := Economy.shipyard_upgrade_cost(1)
	var pays := true
	for item: String in up:
		pays = pays and (Economy.START_STOCK.get(item, 0.0) as float) >= (up[item] as float)
	_check("offer: the upgrade to shipyard level %d is paid by the starting stock" % OFFER_LEVEL, OFFER_LEVEL == 2 and pays, str(up))
	for c in Contracts.all():
		var found := 0
		var why := ""
		for level in range(1, OFFER_LEVEL + 1):
			var cls := ShipClasses.max_for_level(level)
			var clip := _build_for(c, _allowed_at(st, level), cls)
			if clip == null:
				continue
			var fails := Contracts.check(c, clip)
			var sz := clip.size
			if fails.is_empty() and clip.count() <= cls.player_budget and float(maxi(sz.x, maxi(sz.y, sz.z))) * VS <= cls.length_max_m:
				found = level
				print("MEASURE reach: ", c["id"], " is met by a built design at shipyard level ", level, ": ", DesignSheet.lines(DesignSheet.measure(clip)))
				break
			why = str(fails)
		_check("offer: %s can be met by a design built from blocks open at offer time (shipyard level <= %d)" % [c["id"], OFFER_LEVEL], found > 0, why)
	# the starting ship itself, saved as it is, is the easy way to the courier
	_check("offer: the starting ship saved as it is meets the courier", _fails("lumen_courier", _courier).is_empty())


func _test_save() -> void:
	var st := _fresh_state()
	st.world_time = 1234.5
	UiCommands.run_direct("deliver_contract", {"contract": "cranefolk_freight", "clip": _frigate}, _ctx(st))
	UiCommands.run_direct("deliver_contract", {"contract": "lumen_courier", "clip": _courier}, _ctx(st))
	var json := JSON.new()
	_check("save: the state serialises", json.parse(JSON.stringify(st.to_dict())) == OK)
	var back := GameState.from_dict(json.data as Dictionary)
	_check("save: both contracts survive a JSON round trip, with their time", back.contracts_done.size() == 2 and Contracts.is_done(back, "cranefolk_freight")
		and Contracts.is_done(back, "lumen_courier") and is_equal_approx(back.contracts_done["cranefolk_freight"] as float, 1234.5), str(back.contracts_done))
	_check("save: credits and reputation of the delivery survive too", back.credits == st.credits and back.rep("cranefolk") == 10 and back.rep("lumen") == 10)
	_check("save: a delivered contract stays refused after loading", UiCommands.run_direct("deliver_contract", {"contract": "cranefolk_freight", "clip": _frigate}, _ctx(back)).reason == "Already delivered")
	_check("save: the open contract can still be delivered after loading", UiCommands.run_direct("deliver_contract", {"contract": "shipwrights_gunboat", "clip": _frigate}, _ctx(back)).ok)
	var d := st.to_dict()
	d.erase("contracts_done")
	_check("save: a save from before contracts loads with none done", GameState.from_dict(d).contracts_done.is_empty() and GameState.check_shape(d) == "")
	# Through the real save file as well.
	var path := _scratch.path_join("contracts_save.json")
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify(st.to_dict()))
	f.close()
	var f2 := FileAccess.open(path, FileAccess.READ)
	var parsed: Variant = JSON.parse_string(f2.get_as_text())
	_check("save: file round trip", parsed is Dictionary and GameState.from_dict(parsed as Dictionary).contracts_done.size() == 2)


# --- no market -----------------------------------------------------------------------------------

func _test_no_market() -> void:
	var st := _fresh_state()
	_check("no market: the run has a live economy", st.sim != null and st.sim.econ != null)
	var sim_before := JSON.stringify(st.sim.to_dict())
	var market_before := JSON.stringify(st.market)
	var cr0 := st.credits
	var r := UiCommands.run_direct("deliver_contract", {"contract": "cranefolk_freight", "clip": _frigate}, _ctx(st))
	_check("no market: the payout is the stated amount", r.ok and st.credits == cr0 + 800, "%s %d" % [r.reason, st.credits])
	_check("no market: the delivery leaves the simulation, its economy and the market records untouched",
		JSON.stringify(st.sim.to_dict()) == sim_before and JSON.stringify(st.market) == market_before)


# --- unlock -> placeable in the build menu -------------------------------------------------------

func _test_build_menu() -> void:
	for n in _holder.get_children():
		n.queue_free()
	var station := Station.new()
	_holder.add_child(station)
	station.setup_station(Blueprints.station())
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	ship.global_position = Vector3(0, 0, 90)
	var build := BuildMode.new()
	_holder.add_child(build)
	build.setup(station, ship)
	var st := _fresh_state()
	build.set_state(st)
	build.target = station
	await physics_frame
	await physics_frame
	build.select(Economy.STATION_PALETTE.find(Blocks.GIRDER))
	var c := _free_cell(station)
	var n0 := station.grid.count
	_check("build: GIRDER is locked before the contract (palette row says Cranefolk 5)", build.is_locked(Blocks.GIRDER) and build.lock_text(Blocks.GIRDER) == "Locked: Cranefolk 5", build.lock_text(Blocks.GIRDER))
	_check("build: placing it is refused before", build.place_at(c) == 0 and station.grid.count == n0, build.message)
	var r := UiCommands.run_direct("deliver_contract", {"contract": "cranefolk_freight", "clip": _frigate}, _ctx(st))
	_check("build: the contract is delivered", r.ok, r.reason)
	_check("build: GIRDER is no longer locked after delivery", not build.is_locked(Blocks.GIRDER) and build.lock_text(Blocks.GIRDER) == "")
	_check("build: placing it works after delivery", build.place_at(c) == 1 and station.grid.count == n0 + 1, build.message)
	_check("build: BOOM (15) is still locked", build.is_locked(Blocks.BOOM) and build.lock_text(Blocks.BOOM) == "Locked: Cranefolk 15")


func _free_cell(body: VoxelBody) -> Vector3i:
	var g := body.grid
	for z in g.sz:
		for y in g.sy:
			for x in g.sx:
				var c := Vector3i(x, y, z)
				if g.get_at(x, y, z) == 0 and body.can_place(c):
					return c
	return Vector3i(-999, 0, 0)


# --- the tab -------------------------------------------------------------------------------------

func _buttons(menu: StationMenu, text: String) -> Array[Button]:
	var out: Array[Button] = []
	_collect(menu._body, text, out)
	return out


func _collect(n: Node, text: String, out: Array[Button]) -> void:
	for c in n.get_children():
		if c is Button and (c as Button).text == text:
			out.append(c as Button)
		_collect(c, text, out)


func _texts(n: Node, out: Array[String]) -> void:
	for c in n.get_children():
		if c is Label:
			out.append((c as Label).text)
		_texts(c, out)


func _joined(menu: StationMenu) -> String:
	var t: Array[String] = []
	_texts(menu._body, t)
	return "\n".join(t)


func _test_menu() -> void:
	UiModal.reset()
	for n in _holder.get_children():
		n.queue_free()
	var ship := Ship.new()
	_holder.add_child(ship)
	ship.setup_ship(Blueprints.player(), 0)
	var st := _fresh_state()
	var menu := StationMenu.new()
	root.add_child(menu)
	menu.state = st
	menu.ship = ship
	await physics_frame
	menu.open_for("home")
	_check("menu: the home station has a Contracts tab", StationMenu.tabs_for({}, "home").has("Contracts"))
	menu._on_tab("Contracts")
	var txt := _joined(menu)
	_check("menu: the three contracts are listed with their payout", txt.contains("Girder freighter") and txt.contains("Yard gunboat") and txt.contains("Shielded courier")
		and txt.contains("800 Cr, Cranefolk +10") and txt.contains("1500 Cr, Shipwrights +15") and txt.contains("1000 Cr, Lumen +10"), txt)
	_check("menu: the requirements are shown", txt.contains("Needs: Blocks at least 600; Cargo at least 40; Acceleration at least 3.0 m/s^2"), txt)
	_check("menu: what a contract opens and the next unlock are shown", txt.contains("Opens: Girder, Foundry. Then next: Boom at Cranefolk 15"), txt)
	var deliver := _buttons(menu, "Deliver...")
	_check("menu: three Deliver buttons", deliver.size() == 3, str(deliver.size()))
	# Open the freighter: the picker lists the blueprints with a verdict per row.
	deliver[0].pressed.emit()
	txt = _joined(menu)
	_check("menu: the picker says why the scout fails", txt.contains("Fails: Blocks 456, needs at least 600; Cargo 0, needs at least 40"), txt)
	_check("menu: the picker says the frigate meets it", txt.contains("Meets the contract"), txt)
	_check("menu: the picker lists the player's own designs, not the shipped examples", txt.contains("My frigate (") and txt.contains("My scout (") and txt.contains("Courier (")
		and not txt.contains("\nFrigate (") and not txt.contains("\nScout ("), txt)
	var go := _buttons(menu, "Deliver")
	var enabled := 0
	for b in go:
		if not b.disabled:
			enabled += 1
	_check("menu: only designs that meet it can be delivered (frigate and the player ship)", go.size() == 3 and enabled == 2, "%d of %d" % [enabled, go.size()])
	var cr0 := st.credits
	var pressed := false
	for b in go:
		if not b.disabled and not pressed:
			b.pressed.emit()
			pressed = true
	_check("menu: pressing Deliver pays", st.credits == cr0 + 800 and st.rep("cranefolk") == 10 and Contracts.is_done(st, "cranefolk_freight"), "%d %d" % [st.credits, st.rep("cranefolk")])
	txt = _joined(menu)
	_check("menu: the list shows it delivered with what it opened", txt.contains("Delivered") and txt.contains("Opened: Girder, Foundry.") and txt.contains("Next unlock: Boom at Cranefolk 15 (you: 10)"), txt)
	_check("menu: the message line says what happened", menu._msg.contains("+800 Cr") and menu._msg.contains("Girder"), menu._msg)
	_check("menu: two Deliver buttons are left", _buttons(menu, "Deliver...").size() == 2)
	menu.close()
	menu.queue_free()
