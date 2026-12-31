class_name CaptainRisk
## What can happen to a captain's ship on the way (docs/plan-sandbox-4-captains.md): the chance per hop, what an attack does,
## the damage to a listed hull, its repair and its loss. Everything is drawn from its own seed (captain, run, hop), never
## from the shared stream.

const SALT := 0x43415054
const AWAY := "away"
const DAMAGED := "damaged"
const CARGO := "cargo"
const LOST := "lost"
## Of a hundred attacks on a ship that is neither armed nor fast: 45 get away, 33 are damaged, 15 lose the cargo, 7 the ship.
## A strong ship moves the share of the last three to the first.
const AWAY_SHARE := 0.45
const DAMAGED_SHARE := 0.33
const CARGO_SHARE := 0.15
const STRONG_SHIFT := 0.35
## What a skill takes off the chance.
const SKILL_RISK: Array[float] = [1.1, 0.9, 0.7]
const DAMAGE_MIN := 0.10
const DAMAGE_MAX := 0.35
## Damage above this share is told at once.
const DAMAGE_TOLD := 0.25
## Of the hit points an attack takes, this share goes with blocks that are shot away, the rest stays as dents. A block costs
## far more to replace than to mend, so the repair of a freighter stays within what a few runs bring.
const REMOVED_SHARE := 0.1


## 0 for a slow unarmed hull, 1 for a well armed or very fast one (`Hangar` sheet).
static func strength(sheet: Dictionary) -> float:
	return clampf(float(sheet.get("weapons", 0) as int) / 4.0 + (sheet.get("shield", 0.0) as float) / 4000.0
			+ maxf((sheet.get("accel", 0.0) as float) - 12.0, 0.0) / 8.0, 0.0, 1.0)


static func factor(sheet: Dictionary) -> float:
	return lerpf(1.3, 0.3, strength(sheet))


static func word(p: float) -> String:
	if p < 0.01:
		return "safe"
	return "some pirates" if p < 0.04 else "dangerous"


## The chance that entering system `sys` (or mining there) brings an attack on this captain.
static func chance(state: GameState, c: Dictionary, sheet: Dictionary, sys: int) -> float:
	var econ := Market.econ_of(state)
	if econ == null or FactionSites.no_random_pirates(state, sys):
		return 0.0
	return clampf(econ.risk_at(state.sim, sys) * factor(sheet) * SKILL_RISK[(c["skill"] as int) - 1], 0.0, 0.95)


## The draw of the captain's running hop: first whether there is an attack, then what it does.
static func _rng(state: GameState, c: Dictionary) -> RandomNumberGenerator:
	var run := c["run"] as Dictionary
	return Galaxy.make_rng(Galaxy.mix(Galaxy.mix(Galaxy.mix(Galaxy.mix(state.galaxy.seed, SALT), c["id"] as int),
			run.get("n", 0) as int), run.get("hops", 0) as int))


static func roll(state: GameState, c: Dictionary, sheet: Dictionary, sys: int) -> String:
	return "attack" if _rng(state, c).randf() < chance(state, c, sheet, sys) else ""


static func outcome(u: float, at_strength: float) -> String:
	var away := AWAY_SHARE + STRONG_SHIFT * at_strength
	var scale := (1.0 - away) / (1.0 - AWAY_SHARE)
	if u < away:
		return AWAY
	if u < away + DAMAGED_SHARE * scale:
		return DAMAGED
	return CARGO if u < away + (DAMAGED_SHARE + CARGO_SHARE) * scale else LOST


## The attack that was rolled for the running hop happens.
static func settle(state: GameState, c: Dictionary, t: float) -> void:
	(c["leg"] as Dictionary)["roll"] = ""
	var e := Hangar.find(state, c["ship"] as int)
	if e.is_empty():
		return
	var rng := _rng(state, c)
	rng.randf()  # the draw that said there is one
	var what := outcome(rng.randf(), strength(e["sheet"] as Dictionary))
	var place := state.galaxy.get_system(e["system"] as int).name
	if what == DAMAGED:
		var frac := rng.randf_range(DAMAGE_MIN, DAMAGE_MAX)
		if not _damage_ship(e, frac, rng):
			return
		var text := "%s: damaged by pirates in %s, hull down by %d %%" % [c["name"], place, roundi(frac * 100.0)]
		CaptainRuns.log_line(c, t, text, 0)
		if frac > DAMAGE_TOLD:
			CaptainRuns.tell(state, c, text, 0, WorldEvents.Level.WARN)
	elif what == CARGO:
		if not _strip(e):
			return
		c["held"] = {}
		_mark_robbed(c)
		var text := "%s: pirates took the cargo in %s" % [c["name"], place]
		CaptainRuns.log_line(c, t, text, 0)
		CaptainRuns.tell(state, c, text, 0, WorldEvents.Level.WARN)
	elif what == LOST:
		wreck(state, c, "pirates", t)


## The running run has nothing to show for its load any more.
static func _mark_robbed(c: Dictionary) -> void:
	var run := c["run"] as Dictionary
	if (run.get("item", "") as String) != "":
		run["robbed"] = true


## Takes the market goods and the ore out of the hold; parts and materials in whole units stay. False when there was nothing.
static func _strip(e: Dictionary) -> bool:
	var snap := e["snap"] as Dictionary
	var any := not (snap.get("cargo", {}) as Dictionary).is_empty()
	snap["cargo"] = {}
	var goods := snap.get("goods", {}) as Dictionary
	for item: String in goods.keys():
		if not Ship.is_counted(item) and not item.begins_with(Economy.FREIGHT):
			goods.erase(item)
			any = true
	return any


static func _damage_ship(e: Dictionary, frac: float, rng: RandomNumberGenerator) -> bool:
	var snap := e["snap"] as Dictionary
	var r := SaveGame.restore_snapshot(snap)
	if r.is_empty():
		return false
	var g := r["grid"] as VoxelGrid
	if not snap.has("design"):
		snap["design"] = (snap["grid"] as Dictionary).duplicate(true)  # what a repair builds again
	damage(g, frac, rng)
	snap["grid"] = GridCodec.encode(g)
	e["sheet"] = Hangar.sheet_of(snap)
	return true


## Takes `frac` of the hit points of `g`: some outer blocks are shot away (never the core or a module, and the hull stays in
## one piece) and the rest of the damage dents plain blocks.
static func damage(g: VoxelGrid, frac: float, rng: RandomNumberGenerator) -> void:
	var offsets: Array[int] = [1, -1, g.px, -g.px, g.pxy, -g.pxy]
	var total := 0.0
	var filled := PackedInt32Array()
	for i in g.cells.size():
		if g.cells[i] != 0:
			total += g.hp[i]
			filled.append(i)
	if total <= 0.0:
		return
	var want := total * frac
	# A tree of the blocks from the core: taking away its leaves cannot cut the hull apart.
	var root := g.first_of(Blocks.CORE)
	if root < 0:
		root = filled[0]
	var parent := PackedInt32Array()
	parent.resize(g.cells.size())
	parent.fill(-1)
	var kids := PackedInt32Array()
	kids.resize(g.cells.size())
	var queue := PackedInt32Array([root])
	parent[root] = root
	var head := 0
	while head < queue.size():
		var u := queue[head]
		head += 1
		for o in offsets:
			var v := u + o
			if g.cells[v] != 0 and parent[v] < 0:
				parent[v] = u
				kids[u] += 1
				queue.append(v)
	var leaves := PackedInt32Array()
	for i in queue:
		if kids[i] == 0 and _plain(g, i) and _outer(g, i, offsets):
			leaves.append(i)
	var gone := 0.0
	while gone < want * REMOVED_SHARE and not leaves.is_empty():
		var k := rng.randi_range(0, leaves.size() - 1)
		var i := leaves[k]
		leaves[k] = leaves[leaves.size() - 1]
		leaves.resize(leaves.size() - 1)
		gone += g.hp[i]
		g.set_index(i, 0)
		g.hp[i] = 0.0
		var p := parent[i]
		if p != i:
			kids[p] -= 1
			if kids[p] == 0 and _plain(g, p):
				leaves.append(p)
	# Dents: outer blocks first, anything plain when that is not enough.
	for outer_only: bool in [true, false]:
		var dented := PackedInt32Array()
		for i in filled:
			if g.cells[i] != 0 and _plain(g, i) and (not outer_only or _outer(g, i, offsets)):
				dented.append(i)
		while gone < want and not dented.is_empty():
			var k := rng.randi_range(0, dented.size() - 1)
			var i := dented[k]
			dented[k] = dented[dented.size() - 1]
			dented.resize(dented.size() - 1)
			var cut := clampf(g.hp[i] * rng.randf_range(0.5, 0.95), 0.0, maxf(g.hp[i] - 1.0, 0.0))
			g.hp[i] -= cut
			gone += cut


## A block that is neither the core nor part of a module.
static func _plain(g: VoxelGrid, i: int) -> bool:
	var id: int = g.cells[i]
	return id != Blocks.CORE and not Modules.is_anchor(id) and not Modules.is_filler(id) and not g.items.has(g.coords(i))


static func _outer(g: VoxelGrid, i: int, offsets: Array[int]) -> bool:
	for o in offsets:
		if g.cells[i + o] == 0:
			return true
	return false


## What `ShipRepair` asks to make the listed ship whole again, 0 when it is.
static func repair_price(e: Dictionary) -> int:
	var sheet := e["sheet"] as Dictionary
	if (sheet.get("hp_share", 1.0) as float) > 0.999 and (sheet.get("blocks", 0) as int) >= (sheet.get("blocks_full", 0) as int):
		return 0
	var r := SaveGame.restore_snapshot(e["snap"] as Dictionary)
	if r.is_empty() or r["design"] == null:
		return 0
	var q := ShipRepair.quote_grids(r["grid"] as VoxelGrid, r["design"] as VoxelGrid)
	return 0 if q.has("error") else q["credits"] as int


## The listed ship as it was designed, its parts kept.
static func repair(e: Dictionary) -> void:
	var snap := e["snap"] as Dictionary
	var r := SaveGame.restore_snapshot(snap)
	var whole := _whole(r["design"] as VoxelGrid)
	whole.items = (r["grid"] as VoxelGrid).items.duplicate()
	snap["grid"] = GridCodec.encode(whole)
	e["sheet"] = Hangar.sheet_of(snap)


static func _whole(design: VoxelGrid) -> VoxelGrid:
	var out := design.copy()
	for i in out.cells.size():
		if out.cells[i] != 0:
			out.hp[i] = Blocks.HP[out.cells[i]]
	return out


## The fee of the rebuild: what the player would pay for a hull shot down to the share at which it is disabled.
static func fee_of(design: VoxelGrid) -> int:
	var bare := design.copy()
	for i in bare.cells.size():
		if bare.cells[i] != 0:
			bare.set_index(i, 0)
	var full := ShipRepair.quote_grids(bare, design).get("credits", 0) as int
	return roundi(float(full) * (1.0 - Tuning.g().player_disable_hull) * Tuning.g().rescue_fee_factor)


## The ship is gone: it stays on the list as lost, whole in design and with an empty hold, and the captain is home without it.
static func wreck(state: GameState, c: Dictionary, cause: String, t: float) -> void:
	var e := Hangar.find(state, c["ship"] as int)
	var place := ""
	var cls := "ship"
	var fee := 0
	if not e.is_empty():
		place = state.galaxy.get_system(e["system"] as int).name
		cls = e["name"] as String
		var snap := e["snap"] as Dictionary
		var r := SaveGame.restore_snapshot(snap)
		if not r.is_empty():
			var design := r["design"] as VoxelGrid
			var whole := _whole(design if design != null else r["grid"] as VoxelGrid)
			snap["grid"] = GridCodec.encode(whole)
			snap["design"] = (snap["grid"] as Dictionary).duplicate(true)
			fee = fee_of(whole)
		snap["cargo"] = {}
		snap["goods"] = {}
		e["sheet"] = Hangar.sheet_of(snap)
		e["state"] = Hangar.LOST
		e["station"] = ""
		e["arrives"] = 0.0
		e["fee"] = fee
	var text := "%s: %s was lost to %s in %s" % [c["name"], cls, cause, place]
	c["held"] = {}
	_mark_robbed(c)
	CaptainRuns.close_run(state, c, t)
	CaptainRuns.log_line(c, t, text, 0)
	CaptainRuns.tell(state, c, text, 0, WorldEvents.Level.WARN)
	c["ship"] = 0
	c["at"] = CaptainRuns.HOME
	CaptainRuns.idle(state, c)
