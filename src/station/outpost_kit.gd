class_name OutpostKit
extends RefCounted
## The outpost kit (docs/plan-sandbox-5-outposts.md): one piece of cargo the home workshop makes, and what founding and
## taking down an outpost do with it. The kit is a material (data/items/rarity.json): counted whole, not sold, unknown to
## the market. The platform it unfolds into is `OutpostPlatform`; a station design of his library may take its place.
##
## The platform is worth far more than the kit, so its blocks are owed (`Outposts` record "debt", as a used hull's):
## taking them off gives nothing back until the debt is gone, and packing the kit takes the rest out of the storage.

const ID := "outpost_kit"
const BILL := {Economy.STEEL: 300.0, Economy.PARTS: 60.0, Economy.ALLOY: 40.0, Economy.ELECTRONICS: 20.0}
## Seconds on one assembler.
const SECONDS := 120.0
## Metres from the ship at which the platform can be set down, and the slack a command is given.
const NEAR_M := 150.0
const FAR_M := 400.0
const SLACK_M := 50.0
const EPS := 0.001


## What a workshop takes for `id`: the kit's own bill, else the part's.
static func bill_of(id: String) -> Dictionary:
	return BILL.duplicate() if id == ID else Items.bill(id)


## The record of the outpost whose live station `st` is, {} for the home and any other body.
static func record_of(m: Main, st: Station) -> Dictionary:
	if m == null or m.outposts == null or st == null:
		return {}
	return record(m.state, m.outposts.id_of(st))


static func record(state: GameState, id: String) -> Dictionary:
	for rec in state.outposts:
		if (rec["id"] as String) == id:
			return rec
	return {}


# --- designs -------------------------------------------------------------------------------------

## What a kit can unfold into: the platform, then the station designs of his library, {"path", "name"}.
static func designs() -> Array[Dictionary]:
	var out: Array[Dictionary] = [{"path": "", "name": "Outpost platform"}]
	for e in BlueprintStore.list():
		var clip := BlueprintStore.load_clip(e["path"] as String)
		if clip != null and not clip.is_ship():
			out.append({"path": e["path"], "name": e["name"]})
	return out


## {"grid", "voxel_size", "name"} of the design at `path` ("" = the platform), {} when it cannot be read or is a ship.
## A design without a core gets one beside the block nearest its middle.
static func design_of(path: String) -> Dictionary:
	if path == "":
		return OutpostPlatform.blueprint()
	var clip := BlueprintStore.load_clip(path)
	if clip == null or clip.is_ship() or clip.count() == 0:
		return {}
	var g := VoxelGrid.new(clip.size.x + 2, clip.size.y + 2, clip.size.z + 2)
	for z in clip.size.z:
		for y in clip.size.y:
			for x in clip.size.x:
				var i := x + clip.size.x * (y + clip.size.y * z)
				if clip.ids[i] != 0:
					g.set_at(x + 1, y + 1, z + 1, clip.ids[i], Blocks.default_shade(clip.ids[i]), clip.rots[i], clip.paints[i])
	_add_core(g)
	return {"grid": g, "voxel_size": clip.voxel_size if clip.voxel_size > 0.0 else 1.0, "name": clip.name}


static func _add_core(g: VoxelGrid) -> void:
	var mid := Vector3.ZERO
	for i in g.cells.size():
		if g.cells[i] != 0:
			mid += Vector3(g.coords(i))
	mid /= float(maxi(g.count, 1))
	var best := Vector3i(-1, -1, -1)
	var best_d := INF
	for i in g.cells.size():
		if g.cells[i] == 0 or Blocks.is_prop(g.cells[i]):
			continue
		var c := g.coords(i)
		for d: Vector3i in [Vector3i.UP, Vector3i.DOWN, Vector3i.LEFT, Vector3i.RIGHT, Vector3i.FORWARD, Vector3i.BACK]:
			var n := c + d
			if g.inside(n.x, n.y, n.z) and g.get_at(n.x, n.y, n.z) == 0 and mid.distance_squared_to(Vector3(n)) < best_d:
				best = n
				best_d = mid.distance_squared_to(Vector3(n))
	if best.x >= 0:
		g.set_at(best.x, best.y, best.z, Blocks.CORE, Blocks.default_shade(Blocks.CORE))


## What a design takes from the hold beyond the kit: the worth of its blocks past the kit's bill.
static func extra_of(path: String, g: VoxelGrid) -> Dictionary:
	var out := {}
	if path == "":
		return out
	var worth := Outposts.block_goods(g)
	for item: String in worth:
		var over := ceilf((worth[item] as float) - (BILL.get(item, 0.0) as float) - EPS)
		if over > 0.0:
			out[item] = over
	return out


## Why he cannot build this design ("" = he can): blocks a station has not, or locked ones.
static func _design_refusal(state: GameState, g: VoxelGrid) -> String:
	var seen := {}
	for i in g.cells.size():
		var id := g.cells[i]
		if id == 0:
			continue
		if not seen.has(id):
			seen[id] = true
			if id != Blocks.CORE and not Modules.is_filler(id) and not Economy.STATION_PALETTE.has(id):
				return "A station cannot have %s" % Blocks.NAME[id]
			if state.block_lock(id) != "":
				return "%s is locked: %s" % [Blocks.NAME[id], state.block_lock(id)]
		if g.paint[i] > 0 and not state.unlocked_paint(g.paint[i]):
			return "The design uses a locked colour"
	return ""


# --- founding ------------------------------------------------------------------------------------

## Why the kit cannot be unfolded here at all, whatever the spot: "" when it can.
static func ready_refusal(m: Main) -> String:
	var why := ShipCommands.refusal(m)
	if why != "":
		return why
	var ship := m.player
	if ship == null or not is_instance_valid(ship) or not ship.alive or ship.is_escape:
		return "You need your ship"
	if m.jump != null and m.jump.state != JumpController.State.IDLE:
		return "Not while jumping"
	if m.docked_at != "":
		return "Fly away from the dock first"
	if not m.state.creative and ship.hold_units(ID) < 1.0 - EPS:
		return "No outpost kit in your hold"
	return ""


## Why no outpost can be founded at `pos` with this design ("" = it can). `blueprint` is `design_of(path)`.
static func refusal(m: Main, pos: Vector3, path: String, blueprint: Dictionary) -> String:
	var why := ready_refusal(m)
	if why != "":
		return why
	if blueprint.is_empty():
		return "Cannot read that station design"
	why = m.outposts.found_refusal(m.state.current_system, pos, blueprint)
	if why != "":
		return why
	var d := pos.distance_to(m.player.centre_world())
	if d < NEAR_M - SLACK_M or d > FAR_M + SLACK_M:
		return "Out of reach: %d to %d m ahead" % [roundi(NEAR_M), roundi(FAR_M)]
	if path != "":
		why = _design_refusal(m.state, blueprint["grid"] as VoxelGrid)
		if why != "":
			return why
	if not m.state.creative:
		var extra := extra_of(path, blueprint["grid"] as VoxelGrid)
		var short: Array[String] = []
		for item: String in extra:
			var lack := (extra[item] as float) - m.player.hold_units(item)
			if lack > EPS:
				short.append("%d %s" % [ceili(lack - EPS), Items.name_of(item)])
		if not short.is_empty():
			return "The design needs %s more in your hold" % ", ".join(short)
	return ""


## Founds an outpost at `pos`, turned by orientation `turn` (`Modules.basis`): the kit and what the design needs more
## leave the hold. Returns [id, ""] or ["", reason].
static func found(m: Main, pos: Vector3, turn: int, title: String, path := "") -> Array:
	var blueprint := design_of(path)
	var why := refusal(m, pos, path, blueprint)
	if why != "":
		return ["", why]
	var res := m.outposts.found(m.state.current_system, pos, Modules.basis(turn), blueprint, title)
	if (res[0] as String) == "" or m.state.creative:
		return res
	var g := blueprint["grid"] as VoxelGrid
	var extra := extra_of(path, g)
	m.player.take_hold(ID, 1.0)
	for item: String in extra:
		m.player.take_hold(item, extra[item] as float)
	var rec := record(m.state, res[0] as String)
	var worth := Outposts.block_goods(g)
	var debt := {}
	var own := {}
	for item: String in worth:
		var paid := minf(extra.get(item, 0.0) as float, worth[item] as float)
		if paid > EPS:
			own[item] = paid
		if (worth[item] as float) - paid > EPS:
			debt[item] = (worth[item] as float) - paid
	rec["kit"] = true
	if not debt.is_empty():
		rec["debt"] = debt
		if not own.is_empty():
			rec["own"] = own
	return res


# --- taking down ---------------------------------------------------------------------------------

## `Outposts.take_down` with the kit: the first call turns the blocks into goods in the storage, less what is still owed
## for the platform; the last one puts the kit into the hold. "" when the outpost is gone, else what to do or why not.
static func take_down(m: Main, id: String) -> String:
	var rec := record(m.state, id)
	var st := m.outposts.body(id)
	if rec.is_empty() or st == null:
		return "No such outpost"
	var kit := rec.get("kit", false) as bool
	var debt := (rec.get("debt", {}) as Dictionary).duplicate()
	var blocks := {} if st.free_build else Outposts.block_goods(st.grid)
	var last := blocks.is_empty()
	for item: String in debt:
		var lack := (debt[item] as float) - (blocks.get(item, 0.0) as float) - st.amount(item)
		if lack > EPS:
			return "Its platform is damaged: put %d %s into its storage to pack the kit" % [ceili(lack - EPS), Items.name_of(item)]
	if last:
		if kit and (m.player == null or m.player.units_room(ID) < 1.0):
			return "No room in your hold for the outpost kit (%d units)" % Items.volume(ID)
		for item: String in st.storage:
			if st.amount(item) - (debt.get(item, 0.0) as float) > EPS:
				return "Empty its storage first"
		if not Hangar.lying_at(m.state, id).is_empty():
			return "Your ships lie there: bring them away first"
		if not st.workshop.jobs.is_empty():
			return "Its workshop is still at work"
		_pay_off(st, rec, debt)
	var why := m.outposts.take_down(id)
	if why == "":
		if kit:
			m.player.put_goods(ID, 1.0)
		return ""
	var bare := m.outposts.body(id)
	if bare != null and not is_same(bare, st):
		_pay_off(bare, rec, debt)   # the blocks are goods now
		rec["station"] = SaveGame.station_snapshot(bare)
		var left := 0.0
		for item: String in bare.storage:
			left += bare.amount(item)
		if left <= EPS:
			return "Its blocks went into the kit: take it down once more to pack it"
	return why


## Takes what is owed for the platform out of the storage and strikes the debt.
static func _pay_off(st: Station, rec: Dictionary, debt: Dictionary) -> void:
	for item: String in debt:
		var left := st.amount(item) - (debt[item] as float)
		if left > EPS:
			st.storage[item] = left
		elif Economy.ITEMS.has(item):
			st.storage[item] = 0.0
		else:
			st.storage.erase(item)
	rec.erase("debt")
	rec.erase("own")
