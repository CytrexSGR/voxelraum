class_name Salvage
extends RefCounted
## What a wreck is worth to the mining beam: a share of what its blocks cost, delivered into the goods hold as it is cut,
## plus the hoard an old hulk carries. Kept as meta on the body it belongs to. A wreck of the galaxy (an `NpcStation`)
## remembers what was cut and taken in `GameState.destroyed_npc` under `salvage_*:<station id>` keys (saved, never the grid);
## the wreck of a shot ship is gone with its system and remembers nothing.

const META := &"salvage"
const HULK_PREFIX := "hulk/"
## Own random stream of what is still mounted on a hulk, the chance of a plan and what a plan he has is worth.
const MOUNT_SALT := 0x3007
const PLAN_CHANCE := 0.2
const KNOWN_PLAN_TECH := 3.0

## Station id of a galaxy wreck, "" for the wreck of a shot ship.
var id := ""
var state: GameState = null
## item -> units cut free and not yet in a hold.
var pending: Dictionary = {}
## item -> units of the hoard not yet taken. It opens after `salvage_breach_cells` cells were cut.
var hoard: Dictionary = {}

## item -> units the whole wreck can ever pay.
var _cap: Dictionary = {}
## item -> units paid out.
var _paid: Dictionary = {}
var _cells: PackedByteArray          # the block ids as the wreck was composed
var _owner: Dictionary = {}          # module cell index -> [anchor block id, cells of the module]
var _priced := PackedInt32Array()    # indices of the cells that pay something, once somebody asked for the nearest
var _cut := 0
var _total := 0                      # cells the whole wreck had
## {"item", "plan"} still on an old hulk: it comes free when more than half of it is stripped. {} otherwise.
var _mount: Dictionary = {}


static func of(b: Object) -> Salvage:
	if b == null or not b.has_meta(META):
		return null
	return b.get_meta(META) as Salvage


## Makes `body` a wreck worth cutting. With `station_id` what was cut and taken before is applied from `gs`.
static func attach(body: VoxelBody, gs: GameState = null, station_id := "", cargo: Dictionary = {}) -> Salvage:
	var s := Salvage.new()
	s.id = station_id
	s.state = gs
	s._scan(body.grid)
	# Parts cut loose stay on the body: a part that drifts off is salvage lost.
	body.holds_together = true
	body.set_meta(META, s)
	if body is Wreck:
		body.linear_damp = Tuning.g().salvage_wreck_damp
	for item: String in cargo:
		var left := (cargo[item] as float) - s._saved("hoard:", item)
		if left >= 1.0:
			s.hoard[item] = left
	for item: String in s._cap:
		s._paid[item] = s._saved("paid:", item)
	s._cut = int(s._saved("cut", ""))
	s._total = body.grid.count
	var ns := body as NpcStation
	if ns != null and gs != null and is_hulk(ns.entry):
		s._mount = mounted_of(gs.galaxy.seed, gs.galaxy.get_system(ns.system_id).ring, station_id,
			ns.entry.get("faction", "") as String)
		if s._cut * 2 > s._total:
			s._mount_in_hoard()
	if s._cut > 0:
		var gone := PackedInt32Array()
		var cells := body.grid.cells
		for i in cells.size():
			if gone.size() >= s._cut:
				break
			if cells[i] != 0:
				gone.append(i)
		body.drop_cells(gone)
	return s


## The goods of an old hulk's hoard, item -> units: a good trade run of `ring`, the same for the same galaxy and station.
static func hoard_of(galaxy_seed: int, ring: int, station_id: String) -> Dictionary:
	var rng := Galaxy.make_rng(Galaxy.mix(galaxy_seed, hash(station_id)))
	var goods: Array[String] = [Economy.ALLOY, Economy.PARTS, Economy.TITANIUM]
	if ring >= 5:
		goods = [Economy.ELECTRONICS, Economy.IRIDIUM, Economy.MUNITIONS]
	goods.remove_at(rng.randi() % goods.size())
	var worth := Tuning.g().hulk_hoard_cr_per_ring * ring * rng.randf_range(0.85, 1.15)
	var out := {}
	for item in goods:
		out[item] = maxf(roundf(worth / goods.size() / (Economy.BASE_PRICE[item] as float)), 1.0)
	return out


## What is still mounted on the old hulk `station_id` of `faction`: {"item": a part of its maker, yellow or red,
## "plan": a type of that tier or ""}. The same for the same galaxy and station.
static func mounted_of(galaxy_seed: int, ring: int, station_id: String, faction: String) -> Dictionary:
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(galaxy_seed, hash(station_id)), MOUNT_SALT))
	var tier := clampi(Items.drop_tier(rng, "cruiser", ring), 2, 3)
	var pool := Items.pool(faction, ring, "wreck", tier)
	if pool.is_empty():
		return {}
	var item := pool[rng.randi() % pool.size()]
	var plan := pool[rng.randi() % pool.size()] if rng.randf() < PLAN_CHANCE else ""
	return {"item": item, "plan": plan}


## True while the part of the hulk `e` has not been carried off.
static func mount_left(gs: GameState, e: Dictionary, ring: int) -> bool:
	var id := e.get("id", "") as String
	var item := mounted_of(gs.galaxy.seed, ring, id, e.get("faction", "") as String).get("item", "") as String
	return item != "" and not gs.destroyed_npc.has("salvage_hoard:%s:%s" % [id, item])


## True while the hulk `station_id` was never within scan range: the map shows an unknown signal.
static func unknown_signal(gs: GameState, e: Dictionary) -> bool:
	return is_hulk(e) and not gs.destroyed_npc.has("salvage_seen:%s" % e.get("id", ""))


static func is_hulk(e: Dictionary) -> bool:
	return (e.get("section", "") as String).begins_with(HULK_PREFIX)


## What maps and markers call the hulk `e`: a signal until he was near it. "" for any other station entry.
static func label_of(gs: GameState, e: Dictionary) -> String:
	if not is_hulk(e):
		return ""
	return "Unknown signal" if unknown_signal(gs, e) else "Old hulk"


func _key(what: String, item: String) -> String:
	return "salvage_%s%s" % [what, id] if item == "" else "salvage_%s%s:%s" % [what, id, item]


func _saved(what: String, item: String) -> float:
	if state == null or id == "":
		return 0.0
	var key := _key(what if item != "" else what + ":", item)
	return state.destroyed_npc.get(key, 0.0) as float


func _store(what: String, item: String, value: float) -> void:
	if state != null and id != "":
		state.destroyed_npc[_key(what if item != "" else what + ":", item)] = value


## Counted per block id, not cell by cell: a ship shot down is scanned in the frame it breaks up.
func _scan(g: VoxelGrid) -> void:
	_cells = g.cells.duplicate()
	# Cells of a block that belong to a module and are paid as its share: block id -> cells.
	var taken := {}
	var total := {}
	for bid in Modules.anchor_ids() + Modules._LEGACY:
		var i := _cells.find(bid)
		while i >= 0:
			var list := Modules.module_cells(g, g.coords(i))
			for c in list:
				var at := g.index(c.x, c.y, c.z)
				if not _owner.has(at):
					taken[_cells[at]] = (taken.get(_cells[at], 0) as int) + 1
				_owner[at] = [bid, list.size()]
			i = _cells.find(bid, i + 1)
	for at: int in _owner:
		_add_up(total, yield_of(at), 1.0)
	for bid: int in Economy.COST:
		if bid == 0:
			continue
		var n := _cells.count(bid) - (taken.get(bid, 0) as int)
		if n > 0:
			_add_up(total, _share_of(bid, 1), n)
	for item: String in total:
		_cap[item] = floorf((total[item] as float) + 0.001)


## The cells that pay something, in the order of the grid.
func _priced_cells() -> PackedInt32Array:
	if _priced.is_empty() and not _cap.is_empty():
		for at: int in _owner:
			if not yield_of(at).is_empty():
				_priced.append(at)
		for bid: int in Economy.COST:
			var i := _cells.find(bid) if bid != 0 else -1
			while i >= 0:
				if not _owner.has(i):
					_priced.append(i)
				i = _cells.find(bid, i + 1)
		_priced.sort()
	return _priced


static func _add_up(total: Dictionary, y: Dictionary, n: float) -> void:
	for item: String in y:
		total[item] = (total.get(item, 0.0) as float) + (y[item] as float) * n


## item -> units cell `i` pays when it is cut: the share of its block's cost, a module's by its cells.
func yield_of(i: int) -> Dictionary:
	var bid := _cells[i] as int
	var n := 1
	if _owner.has(i):
		bid = (_owner[i] as Array)[0] as int
		n = (_owner[i] as Array)[1] as int
	return _share_of(bid, n)


static func _share_of(bid: int, n: int) -> Dictionary:
	var out := {}
	var cost := Economy.cost_of(bid)
	for item: String in cost:
		out[item] = (cost[item] as float) * Tuning.g().salvage_share / n
	return out


## True while the beam of `ship` may cut: what comes out has a place to go.
static func can_store(ship: Ship) -> bool:
	return ship.goods_room() >= 1.0 - 0.0001


func _hoard_open() -> bool:
	return not hoard.is_empty() and _cut >= Tuning.g().salvage_breach_cells


## Cuts the cells of `body` within `radius` of `at` by `amount` hit points and hands what came free to `ship`.
## False, and nothing is cut, when the goods hold is full.
func cut(ship: Ship, body: VoxelBody, at: Vector3, normal: Vector3, radius: float, amount: float) -> bool:
	if not can_store(ship):
		return false
	var g := body.grid
	if body.invulnerable or g == null or g.count == 0:
		return true
	var vs := body.voxel_size
	var r := maxf(radius / vs, 0.9)
	var c := (body.to_local(at) - body.origin_offset) / vs
	var hp := g.hp
	var cells := g.cells
	var dead := PackedInt32Array()
	for z in range(maxi(floori(c.z - r), 0), mini(ceili(c.z + r), g.sz - 1) + 1):
		for y in range(maxi(floori(c.y - r), 0), mini(ceili(c.y + r), g.sy - 1) + 1):
			for x in range(maxi(floori(c.x - r), 0), mini(ceili(c.x + r), g.sx - 1) + 1):
				if Vector3(x + 0.5, y + 0.5, z + 0.5).distance_squared_to(c) > r * r:
					continue
				var i := g.index(x, y, z)
				if cells[i] == 0:
					continue
				var h := hp[i] - amount
				hp[i] = maxf(h, 0.0)
				if h <= 0.0:
					dead.append(i)
	if not dead.is_empty():
		var before := body._removed.size()  # a whole module goes at once: read what really left the grid
		if body.fx_hook.is_valid():
			body.fx_hook.call(body.cell_world(dead[0]), g.cells[dead[0]], body)
		body.drop_cells(dead)
		var gone := body._removed.slice(before)
		for i in gone:
			var y := yield_of(i)
			for item: String in y:
				pending[item] = (pending.get(item, 0.0) as float) + (y[item] as float)
		var opened := _hoard_open()
		_cut += gone.size()
		_store("cut", "", _cut)
		if not opened and _hoard_open():
			ship.salvage_found.emit(hoard_text())
		if not _mount.is_empty() and _cut * 2 > _total:
			_mount_in_hoard()
			_give_plan(ship, at)
			_store("stripped", "", 1.0)
	_deliver(ship, at, normal)
	if g.count == 0:
		_spill_pieces(ship, at)
		_store("empty", "", 1.0)  # nothing left of it: the deep array marks it no more
	return true


## The mounted part joins the hoard: it waits there until a hold has room for it.
func _mount_in_hoard() -> void:
	var item := _mount.get("item", "") as String
	if item != "" and _saved("hoard:", item) < 1.0:
		hoard[item] = 1.0


## The plan of the hulk goes to him at once; one he already has is paid in pirate tech.
func _give_plan(ship: Ship, at: Vector3) -> void:
	var plan := _mount.get("plan", "") as String
	if plan == "" or state == null or _saved("plan", "") > 0.0:
		return
	_store("plan", "", 1.0)
	if not state.item_plans.has(plan):
		state.item_plans.append(plan)
		_announce(ship, "Plan recovered: %s" % Items.title(plan))
		return
	_announce(ship, "Plan recovered: %s. You have it: %d Pirate tech instead." % [Items.title(plan), int(KNOWN_PLAN_TECH)])
	var put := ship.put_goods(Economy.PIRATE_TECH, minf(KNOWN_PLAN_TECH, floorf(ship.goods_room() + 0.001)))
	if put < KNOWN_PLAN_TECH:
		LootContainer.drop(ship.get_parent(), at, Economy.PIRATE_TECH, KNOWN_PLAN_TECH - put)


## Nothing is left to cut: pieces no hold had room for drift free in a crate.
func _spill_pieces(ship: Ship, at: Vector3) -> void:
	for item: String in hoard.keys():
		if not Plunder.is_piece(item):
			continue
		var n := hoard[item] as float
		hoard.erase(item)
		_store("hoard:", item, _saved("hoard:", item) + n)
		LootContainer.drop(ship.get_parent(), at, item, n)


## A toast where there is a world, else the line at the crosshair.
func _announce(ship: Ship, text: String) -> void:
	var n: Node = ship
	while n != null:
		if n is Main:
			(n as Main).events.notify.emit(text, WorldEvents.Level.INFO, "")
			return
		n = n.get_parent()
	ship.salvage_found.emit(text)


## "Hold breached: 40 Alloy, 90 Parts inside."
func hoard_text() -> String:
	var parts: Array[String] = []
	for item: String in hoard:
		if Plunder.is_piece(item):
			continue
		parts.append("%d %s" % [roundi(hoard[item] as float), Economy.item_name(item)])
	return "Cargo hold breached: %s inside." % ", ".join(parts)


## Whole units only; the hoard first, then what the cutting freed. What does not fit stays owed.
func _deliver(ship: Ship, at: Vector3, normal: Vector3) -> void:
	if _hoard_open():
		for item: String in hoard.keys():
			var room := ship.goods_room()
			if Plunder.is_piece(item):
				room = floorf((room + 0.001) / Items.volume(item))
			var took := ship.put_goods(item, floorf(minf(hoard[item] as float, room) + 0.001))
			if took <= 0.0:
				continue
			hoard[item] = (hoard[item] as float) - took
			if (hoard[item] as float) < 1.0:
				hoard.erase(item)
			_store("hoard:", item, _saved("hoard:", item) + took)
			ship.note_salvaged(item, took, at, normal)
	for item: String in pending:
		var left := (_cap.get(item, 0.0) as float) - (_paid.get(item, 0.0) as float)
		pending[item] = minf(pending[item] as float, left)
		var n := floorf(minf(pending[item] as float, ship.goods_room()) + 0.001)
		if n < 1.0:
			continue
		var put := ship.put_goods(item, n)
		pending[item] = (pending[item] as float) - put
		_paid[item] = (_paid.get(item, 0.0) as float) + put
		_store("paid:", item, _paid[item] as float)
		ship.note_salvaged(item, put, at, normal)


## Index of the cell of `body` nearest to `from` that still pays (any cell while the hoard is left), -1 when the wreck
## holds nothing more.
func nearest_cell(body: VoxelBody, from: Vector3) -> int:
	var cells := body.grid.cells
	var local := (body.to_local(from) - body.origin_offset) / body.voxel_size - Vector3(0.5, 0.5, 0.5)
	var best := INF
	var bi := -1
	var spent := true
	for item: String in _cap:
		if (_paid.get(item, 0.0) as float) < (_cap[item] as float):
			spent = false
	if not spent:
		for i in _priced_cells():
			if cells[i] == 0:
				continue
			var d := Vector3(body.grid.coords(i)).distance_squared_to(local)
			if d < best:
				best = d
				bi = i
	if bi >= 0 or hoard.is_empty():
		return bi
	for i in cells.size():
		if cells[i] != 0:
			var d := Vector3(body.grid.coords(i)).distance_squared_to(local)
			if d < best:
				best = d
				bi = i
	return bi
