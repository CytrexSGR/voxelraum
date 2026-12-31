class_name YardJobs
extends Node
## The yard of the home station (docs/plan-sandbox-3-ships.md, lane H3): builds ships and station sections from the storage, one
## job at a time, bit by bit; with a finished ring yard (docs/plan-sandbox-6-works.md) the first two at once and faster. The data is `GameState.yard`, so it runs on as numbers while he is away and is saved with the
## game; what is seen at the station (`YardSite`) reads it.
##
## The station's process calls `work` while he is at home, `HomeKeeper` calls `catch_up` when he comes back. A job takes the
## goods of a block when it lays it, so what a job holds is what stands in it: cancelling a ship gives all of it back, a
## section keeps what already stands at the station.

## Blocks a second for every shipyard level, and how much faster it goes where building is free.
const BLOCKS_PER_S := 12.0
const FREE_SPEED := 20.0
## With the ring yard: how much faster blocks go in, and how many jobs run at once.
const RING_SPEED := 3.0
const RING_JOBS := 2
## Where its dock holds a hull, from the middle of the work and turned with it (`WorkShape`: under the deck, between the rings).
const BERTH := Vector3(0.0, -76.0, -24.0)
## A section grows by this many blocks with one edit of the station at most.
const BATCH := 96
## An edit of the station costs a few milliseconds: a section's blocks are collected and go in this often.
const SECTION_EVERY_S := 0.25
## What `view` says a job waits for when it is not goods.
const NO_YARD := "a shipyard"
const IN_THE_WAY := "a clear spot"
const NO_HOLD := "a connection to the station"
## What the second of two running sections waits for when both build in the same place.
const BEFORE_IT := "the section before it"
## Work that has piled up for longer than this waits for the worker that lays a design out, instead of the other way round.
const WAIT_S := 0.5
const FULL_LIST := "The list of ships is full"
const _DIRS: Array[Vector3i] = [Vector3i(1, 0, 0), Vector3i(-1, 0, 0), Vector3i(0, 1, 0), Vector3i(0, -1, 0),
	Vector3i(0, 0, 1), Vector3i(0, 0, -1)]


## The order a job's design is laid in.
class Plan:
	var design: VoxelGrid
	## Cells of the design (padded indices); `charged[k]` is 1 where cell `order[k]` costs its price.
	var order := PackedInt32Array()
	var charged := PackedByteArray()
	## Where in `order` each unit ends: a unit is one cell, or a whole module of a section.
	var ends := PackedInt32Array()
	## What the list of ships says of the finished hull (`Hangar.sheet_of`).
	var sheet: Dictionary = {}


var main: Main
## `Hangar.store` and `Hangar.blueprint`; tests hand in their own.
var store_ship: Callable = Hangar.store
var ship_blueprint: Callable = Hangar.blueprint
## The picture of the first job, null while there is nothing to see; with the ring yard `second` shows the next one.
var site: YardSite
var second: YardSite

## Of the running jobs: {"job", "plan": Plan, "prep": the worker that makes the plan, null when there is nothing to wait
## for, "owed": seconds of work that passed meanwhile, "told": what it has been noticed to wait for}.
var _plans: Array[Dictionary] = []
## The job whose ship grows in the dock of the ring yard, {} for none. It stays there, so that no hull jumps.
var _docked: Dictionary = {}
static var _warm := false


static func of(m: Main) -> YardJobs:
	return m.yard if m != null else null


func setup(m: Main) -> void:
	main = m


func _process(_delta: float) -> void:
	if main == null or main.state == null:
		return
	var st := main.station
	var jobs := _jobs()
	_forget(jobs)
	var seen := st != null and st.is_inside_tree() and st.is_alive()
	var ring := _ring()
	var running: Array = jobs.slice(0, RING_JOBS if ring else 1) if seen else []
	var dock: Variant = _dock() if ring and seen else null
	if dock == null or not running.any(func(j: Variant) -> bool: return is_same(j, _docked)):
		_docked = {}
		if dock != null and running.size() > 1 and (running[1] as Dictionary)["kind"] == "ship":
			_docked = running[1]
	# A picture follows its job when the job moves up in the queue.
	var had: Array[YardSite] = [site if is_instance_valid(site) else null, second if is_instance_valid(second) else null]
	var now: Array[YardSite] = [null, null]
	var plans: Array[Plan] = [null, null]
	for i in running.size():
		var job := running[i] as Dictionary
		plans[i] = plan_of(job, false)
		for k in had.size():
			if plans[i] != null and had[k] != null and had[k].shows(job) and had[k].get_parent() == st.get_parent():
				now[i] = had[k]
				had[k] = null
				break
	for old in had:
		if old != null:
			old.queue_free()
	for i in running.size():
		if plans[i] == null:
			continue
		if now[i] == null:
			now[i] = YardSite.new()
			now[i].name = "YardSite"
			st.get_parent().add_child(now[i], true)
		now[i].show_job(main, running[i] as Dictionary, plans[i], dock if is_same(running[i], _docked) else null)
	site = now[0]
	second = now[1]


## Where a ship in the dock of the ring yard stands (the middle of its hull, turned as the work), null without a ring yard
## in this system.
func _dock() -> Variant:
	for w in main.state.works:
		if w["kind"] == "yard" and (w["stage"] as int) >= GreatWorks.STAGES and (w["system"] as int) == main.state.current_system:
			var turn := Basis(Vector3.UP, w["yaw"] as float)
			return Transform3D(turn, GridCodec.vec_from(w["pos"]) + turn * BERTH)
	return null


# --- the bill and what can be built --------------------------------------------------------------

## {item: units} of a design (`VoxelGrid`), what the parts cost to place: as `BuildMode.plan_cost`, every plain block and
## every module anchor its price, fillers and the other cells of a module nothing. No kits: the yard works with goods.
static func bill(design: VoxelGrid) -> Dictionary:
	var out: Dictionary = {}
	if design == null:
		return out
	var charged := _charged(design)
	for i in design.cells.size():
		if design.cells[i] != 0 and charged[i] == 1:
			_add(out, Economy.cost_of(design.cells[i]))
	return out


## 1 for every cell (padded index) of `g` that has its own price.
static func _charged(g: VoxelGrid) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(g.cells.size())
	var anchors: Array[int] = []
	for i in g.cells.size():
		var id := g.cells[i]
		if id == 0 or Modules.is_filler(id):
			continue
		out[i] = 1
		if Modules.is_anchor(id):
			anchors.append(i)
	for i in anchors:
		var a := g.coords(i)
		for o in Modules.footprint(g.cells[i], g.rot[i]):
			var c := a + o
			if g.inside(c.x, c.y, c.z):
				var k := g.index(c.x, c.y, c.z)
				if not Modules.is_anchor(g.cells[k]):
					out[k] = 0
	return out


static func _add(to: Dictionary, cost: Dictionary) -> void:
	for item: String in cost:
		to[item] = (to.get(item, 0.0) as float) + (cost[item] as float)


## "Locked: Large thruster (Shipwrights 25)" for the first block he has not earned yet, "" when there is none.
func _locked(g: VoxelGrid) -> String:
	if main.state == null:
		return ""
	var seen := {}
	for id in g.cells:
		if id == 0 or seen.has(id):
			continue
		seen[id] = true
		var why := main.state.block_lock(id)
		if why != "":
			return "Locked: %s (%s)" % [Blocks.NAME[id], why]
	return ""


## The yard level that counts for the size of a hull: the ring yard adds one, up to the top level.
static func size_level(state: GameState, level: int) -> int:
	return mini(level + 1, Economy.SHIPYARD_MAX_LEVEL) if state != null and GreatWorks.has(state, "yard") else level


## Why a design cannot be built here ("" when it can): yard level, class, weapon limits. A design without a core (as library
## files are) gets one when it is built.
func problem(design: VoxelGrid, voxel_size: float) -> String:
	if design == null or design.count == 0:
		return "Empty design"
	var g := design
	if g.first_of(Blocks.CORE) < 0:
		g = design.copy()
		if Spawner._add_core(g) < 0:
			return "No room for a core"
	var sheet := DesignSheet.measure_grid(g, voxel_size)
	if (sheet["thruster_units"] as int) == 0:
		return "No thrusters"
	var st := main.station
	if st.free_build:
		return ""
	var lv := st.shipyard_level
	var size := sheet["size_m"] as Vector3
	var length := size[size.max_axis_index()]
	var locked := _locked(g)
	if locked != "":
		return locked
	var fits := size_level(main.state, lv)
	var mc := ShipClasses.max_for_level(fits)
	if mc != null and (g.count > mc.player_budget or length > mc.length_max_m + 0.001):
		return "Too big: shipyard level %d allows a %s (%d m, %d blocks)" % [lv, mc.display_name, roundi(mc.length_max_m), mc.player_budget]
	return ShipClasses.hardpoint_refusal(length, g.count, {}, DesignSheet.hardpoints(sheet["counts"] as Dictionary), fits, fits - lv)


func _yard_refusal() -> String:
	var st := main.station
	if st == null or not st.is_alive():
		return "The station is lost"
	if not st.has_shipyard():
		return "No shipyard"
	return ""


# --- queue ---------------------------------------------------------------------------------------

## Queues a ship from the library file `path`, or a copy of ship `hangar_id` when `path` is "" (0 = the one he flies).
func start(path: String, hangar_id: int, ship_name: String) -> String:
	var why := _yard_refusal()
	if why != "":
		return why
	var gs := main.state
	var design: VoxelGrid
	var vs := 0.5
	var cockpit := Vector3.ZERO
	var style := gs.styles.get("ship", FactionKits.PLAYER) as int
	var label := ship_name
	if path != "":
		var clip := BlueprintStore.load_clip(path)
		if clip == null:
			return "Cannot read that design"
		if not clip.is_ship():
			return "That is a station design"
		design = clip.mesh_grid()
		if clip.voxel_size > 0.0:
			vs = clip.voxel_size
		var core := design.first_of(Blocks.CORE)
		if core < 0:
			core = Spawner._add_core(design)
		if core < 0:
			return "No room for a core"
		cockpit = Vector3(design.coords(core)) + Vector3(0.5, 0.5, 0.5)
		label = label if label != "" else clip.name
	elif hangar_id > 0:
		var e := Hangar.find(gs, hangar_id)
		if e.is_empty():
			return "No such ship"
		var bp := ship_blueprint.call(e) as Dictionary
		if bp.is_empty():
			return "Cannot read that ship"
		design = _copy_of(bp["grid"] as VoxelGrid, bp.get("design") as VoxelGrid)
		vs = bp["voxel_size"] as float
		cockpit = bp["cockpit"] as Vector3
		style = e.get("style", FactionKits.PLAYER) as int
		label = label if label != "" else str(e.get("name", "Ship"))
	else:
		var p := main.player
		if not is_instance_valid(p) or not p.alive or p.is_escape:
			return "There is no ship to copy"
		design = _copy_of(p.grid, p.design)
		vs = p.voxel_size
		cockpit = (p.cockpit_local - p.origin_offset) / p.voxel_size
		label = label if label != "" else str(gs.flown.get("name", "My ship"))
	why = problem(design, vs)
	if why != "":
		return why
	_queue({"kind": "ship", "name": label, "design": GridCodec.encode(design), "voxel_size": vs, "style": style,
			"cockpit": GridCodec.vec_out(cockpit), "bill": bill(design), "blocks": design.count,
			"own": path.begins_with(BlueprintStore.user_dir()) and not path.begins_with(BlueprintStore.example_dir())})
	return ""


## The hull as it is meant to be: the design (blocks damage took included) while it fits the grid, whole again. Items stay
## with the ship they are in: the bill pays for blocks only.
static func _copy_of(grid: VoxelGrid, design: VoxelGrid) -> VoxelGrid:
	var g := (design if design != null and design.cells.size() == grid.cells.size() else grid).copy()
	g.items.clear()
	for i in g.cells.size():
		if g.cells[i] != 0:
			g.hp[i] = Blocks.HP[g.cells[i]]
	return g


## Queues a section of the station: the clip `path` at `cell` with `rot` quarter turns, as a paste would place it.
func start_section(path: String, cell: Vector3i, rot: int, section_name: String) -> String:
	var why := _yard_refusal()
	if why != "":
		return why
	var clip := BlueprintStore.load_clip(path)
	if clip == null:
		return "Cannot read that design"
	var st := main.station
	var bm := main.build
	var was := bm.target
	bm.target = st
	var paste := bm._paste_plan(cell, clip.rotated_y(posmod(rot, 4)))
	bm.target = was
	if (paste["error"] as String) != "":
		return paste["error"] as String
	var cells: Array[Vector3i] = paste["cells"]
	var cap := Tuning.g().build_max_cells
	if cells.size() > cap:
		return "Too many cells: %d (limit %d)" % [cells.size(), cap]
	var mn := cells[0]
	var mx := cells[0]
	for c in cells:
		mn = mn.min(c)
		mx = mx.max(c)
	var size := mx - mn + Vector3i.ONE
	var g := VoxelGrid.new(size.x, size.y, size.z)
	var ids := paste["ids"] as PackedByteArray
	var rots := paste["rots"] as PackedByteArray
	var paints := paste["paints"] as PackedByteArray
	# The cells that touch the station: the section is laid outwards from them.
	var roots: Array[int] = []
	for k in cells.size():
		var c := cells[k] - mn
		g.set_at(c.x, c.y, c.z, ids[k], 128, rots[k], paints[k])
		for dir in _DIRS:
			var n := cells[k] + dir
			if st.grid.get_at(n.x, n.y, n.z) != 0:
				roots.append(g.index(c.x, c.y, c.z))
				break
	var locked := "" if st.free_build else _locked(g)
	if locked != "":
		return locked
	var at := mn + BuildUndo.offset_of(st)
	_queue({"kind": "section", "name": section_name if section_name != "" else clip.name, "design": GridCodec.encode(g),
			"style": st.faction, "bill": bill(g), "blocks": g.count, "cell": [at.x, at.y, at.z], "rot": posmod(rot, 4),
			"roots": roots})
	return ""


func _queue(job: Dictionary) -> void:
	job.merge({"taken": {}, "done": 0, "part": 0.0, "missing": ""})
	var y := main.state.yard
	if not y.has("jobs"):
		y["jobs"] = []
	(y["jobs"] as Array).append(job)
	if (y["jobs"] as Array).size() == 1:
		y["seen"] = main.state.world_time


func _jobs() -> Array:
	return main.state.yard.get("jobs", []) as Array


## Gives back what job `i` has taken. A section keeps the blocks that stand: their goods are in them.
func cancel(i: int) -> String:
	var jobs := _jobs()
	if i < 0 or i >= jobs.size():
		return "No such job"
	var job := jobs[i] as Dictionary
	var st := main.station
	if st == null:
		return "The station is lost"
	if job["kind"] == "ship":
		var taken := job.get("taken", {}) as Dictionary
		# Not through the capped refund: what was taken comes back, even over the capacity.
		for item: String in taken:
			st.storage[item] = st.amount(item) + (taken[item] as float)
	jobs.remove_at(i)
	return ""


## [{"name", "kind": "ship" | "section", "done": int, "blocks": int, "bill": {item: units}, "taken": {item: units},
## "missing": String (item it waits for, ""), "left_s": float}]
func view() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var rate := _rate(_ring())
	for j: Variant in _jobs():
		var job := j as Dictionary
		var done := int(job["done"] as float)
		var blocks := int(job["blocks"] as float)
		out.append({"name": job["name"], "kind": job["kind"], "done": done, "blocks": blocks,
				"bill": (job["bill"] as Dictionary).duplicate(), "taken": (job["taken"] as Dictionary).duplicate(),
				"missing": job.get("missing", ""), "left_s": float(blocks - done) / rate})
	return out


# --- yard levels ---------------------------------------------------------------------------------

## Part deliveries to the next level, kept in the save.
static func level_goods(state: GameState) -> Dictionary:
	if not state.yard.has("level_goods"):
		state.yard["level_goods"] = {}
	return state.yard["level_goods"] as Dictionary


## What the level above `level` still needs with `goods` in: {item: units}, whole units.
static func level_left(level: int, goods: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	var need := Economy.shipyard_upgrade_cost(level)
	for item: String in need:
		var left := (need[item] as float) - (goods.get(item, 0.0) as float)
		if left > 0.0001:
			out[item] = ceilf(left - 0.0001)
	return out


## Moves up to `units` of `item` from the storage of `st` into its next level (`goods` is what is in already); with the last of
## it the level rises. Returns what was taken. Where building is free nothing leaves the storage.
static func give(st: Station, goods: Dictionary, item: String, units: float) -> float:
	var lv := st.shipyard_level
	if lv >= Economy.SHIPYARD_MAX_LEVEL:
		return 0.0
	var need := Economy.shipyard_upgrade_cost(lv)
	var take := minf(maxf(units, 0.0), (need.get(item, 0.0) as float) - (goods.get(item, 0.0) as float))
	if not st.free_build:
		take = minf(take, st.amount(item))
	if take > 0.0001:
		if not st.free_build:
			st.storage[item] = st.amount(item) - take
		goods[item] = (goods.get(item, 0.0) as float) + take
	else:
		take = 0.0
	if level_left(lv, goods).is_empty():
		st.shipyard_level = lv + 1
		goods.clear()
	return take


## The next yard level: {"level", "need": {item: units}, "given": {item: units}}, {} at the top.
func level_progress() -> Dictionary:
	var st := main.station
	if st == null or st.shipyard_level >= Economy.SHIPYARD_MAX_LEVEL:
		return {}
	return {"level": st.shipyard_level + 1, "need": Economy.shipyard_upgrade_cost(st.shipyard_level),
			"given": level_goods(main.state).duplicate()}


## Puts up to `units` of `item` from the storage into the next level; with the last of it the level rises. Returns what was taken.
func deliver_level(item: String, units: float) -> float:
	var st := main.station
	if st == null or not st.has_shipyard():
		return 0.0
	var lv := st.shipyard_level
	var taken := give(st, level_goods(main.state), item, units)
	if st.shipyard_level > lv:
		_notice("Shipyard level %d" % st.shipyard_level)
	return taken


# --- work ----------------------------------------------------------------------------------------

## The whole absence in one go (`HomeKeeper`, when he is back). A ring yard that was finished meanwhile counts from then on.
func catch_up() -> void:
	if main.works != null:
		main.works.tick()   # what was welded to its end while he was away
	if _jobs().is_empty():
		return
	var now := main.state.world_time
	var gone := maxf(now - (main.state.yard.get("seen", now) as float), 0.0)
	var ring := _ring()
	var plain := clampf(_ring_since() - (now - gone), 0.0, gone) if ring else 0.0
	if plain > 0.0:
		_work(plain, false)
	_work(gone - plain, ring)


## `seconds` of work; also called with the whole absence when he comes home.
func work(seconds: float) -> void:
	_work(seconds, _ring())


## With the ring yard the first two jobs run side by side, each for the whole time, without it the first alone. A job that
## is done hands what is left of its time to the next one that has had none.
func _work(seconds: float, ring: bool) -> void:
	var jobs := _jobs()
	_forget(jobs)
	if jobs.is_empty():
		return
	main.state.yard["seen"] = main.state.world_time
	var st := main.station
	if st == null or not st.is_alive():
		return
	var rate := _rate(ring)
	var times: Array[float] = [maxf(seconds, 0.0)]
	if ring:
		times.append(times[0])
	var i := 0
	while i < jobs.size() and not times.is_empty():
		var job := jobs[i] as Dictionary
		var left := times.pop_front() as float
		if _behind(jobs, i):   # it keeps its place among the two
			job["missing"] = BEFORE_IT
			i += 1
			continue
		if job.get("missing", "") == BEFORE_IT:
			job["missing"] = ""
		var kept := _kept_of(job)
		left += kept["owed"] as float
		kept["owed"] = 0.0
		var plan := plan_of(job, left > WAIT_S)
		if plan == null and kept["prep"] != null:   # still being laid out: the time counts later
			kept["owed"] = left
			i += 1
			continue
		if plan == null:   # a damaged save: the goods go back
			cancel(i)
			times.push_front(left)
			continue
		if int(job["done"] as float) < plan.order.size():
			left = _build(job, plan, left, rate)
			if int(job["done"] as float) < plan.order.size():
				i += 1
				continue
		if not _finish(job, plan):
			i += 1
			continue
		jobs.remove_at(i)
		times.append(left)


## Whether job `i` is a section that builds where a section ahead of it in the queue does: their boxes touch.
static func _behind(jobs: Array, i: int) -> bool:
	var job := jobs[i] as Dictionary
	if job["kind"] != "section":
		return false
	var box := _box(job).grow(0.5)
	for k in i:
		var other := jobs[k] as Dictionary
		if other["kind"] == "section" and box.intersects(_box(other)):
			return true
	return false


## The cells of a section job, in the station's stable cells.
static func _box(job: Dictionary) -> AABB:
	return AABB(GridCodec.vec_from(job.get("cell")), GridCodec.vec_from((job.get("design", {}) as Dictionary).get("size")))


func _ring() -> bool:
	return main.state != null and GreatWorks.has(main.state, "yard")


## World time since which the ring yard stands, INF without one.
func _ring_since() -> float:
	var since := INF
	for w in main.state.works:
		if w["kind"] == "yard" and (w["stage"] as int) >= GreatWorks.STAGES:
			since = minf(since, w.get("done", 0) as float)
	return since


## Blocks a second for each running job.
func _rate(ring: bool) -> float:
	var st := main.station
	var fast := RING_SPEED if ring else 1.0
	if st == null:
		return BLOCKS_PER_S * fast
	return BLOCKS_PER_S * float(maxi(st.shipyard_level, 1)) * (FREE_SPEED if st.free_build else 1.0) * fast


## Lays blocks of `job` for `seconds`; returns the seconds left over when the last one is in, else 0.
func _build(job: Dictionary, plan: Plan, seconds: float, rate: float) -> float:
	var st := main.station
	if not st.has_shipyard():
		_wait(job, NO_YARD)
		return 0.0
	var budget := (job.get("part", 0.0) as float) + seconds * rate
	var done := int(job["done"] as float)
	var unit := plan.ends.bsearch(done) + 1 if done > 0 else 0
	var section: bool = job["kind"] == "section"
	if section and budget < minf(rate * SECTION_EVERY_S, float(plan.order.size() - done)) - 0.000001:
		job["part"] = budget
		return 0.0
	var taken := job["taken"] as Dictionary
	var g := plan.design
	var at := Vector3i.ZERO   # the design's corner in the station's stable cells
	if section:
		var a := job["cell"] as Array
		at = Vector3i(int(a[0] as float), int(a[1] as float), int(a[2] as float))
	var batch: Array[int] = []
	var pending := {}   # design cells in the batch
	while unit < plan.ends.size():
		var end := plan.ends[unit]
		var n := float(end - done)
		if budget < n - 0.000001:
			break
		if section:
			var off := BuildUndo.offset_of(st)
			var occupied := false
			var blocked := false
			for k in range(done, end):
				var c := at + g.coords(plan.order[k]) - off
				occupied = occupied or st.grid.get_at(c.x, c.y, c.z) != 0
				blocked = blocked or (not occupied and st.is_inside_tree() and BuildMode.cell_blocked(st, c))
			if occupied:
				done = end   # something else stands there: left out, not paid
				budget -= n
				unit += 1
				continue
			if blocked:
				_wait(job, IN_THE_WAY)
				budget = 0.0
				break
			# What it was to hang on may be gone by now: nothing is welded to empty space.
			if not _holds(st, plan, at - off, pending, done, end):
				_wait(job, NO_HOLD)
				budget = 0.0
				break
		var cost: Dictionary = {}
		for k in range(done, end):
			if plan.charged[k] == 1:
				_add(cost, Economy.cost_of(g.cells[plan.order[k]]))
		var short := _short(st, cost)
		if short != "":
			_wait(job, short)
			budget = 0.0
			break
		if not st.free_build:
			st.pay(cost)
			_add(taken, cost)
		job["missing"] = ""
		if section:
			for k in range(done, end):
				batch.append(plan.order[k])
				pending[g.coords(plan.order[k])] = true
		done = end
		budget -= n
		unit += 1
		if batch.size() >= BATCH:
			_place(plan, at, batch)
			batch.clear()
			pending.clear()
	if not batch.is_empty():
		_place(plan, at, batch)
	job["done"] = done
	if unit >= plan.ends.size():
		job["part"] = 0.0
		return maxf(budget, 0.0) / rate
	job["part"] = maxf(budget, 0.0)
	return 0.0


## Whether one of the design cells `order[from..to]` touches the station (the design's corner at grid cell `corner`) or a
## cell that goes in before it.
static func _holds(st: Station, plan: Plan, corner: Vector3i, pending: Dictionary, from: int, to: int) -> bool:
	for k in range(from, to):
		var c := plan.design.coords(plan.order[k])
		for dir in _DIRS:
			var n := corner + c + dir
			if pending.has(c + dir) or st.grid.get_at(n.x, n.y, n.z) != 0:
				return true
	return false


## The item `st` has too little of for `cost`, "" when it can pay.
static func _short(st: Station, cost: Dictionary) -> String:
	if st.can_afford(cost):
		return ""
	for item: String in cost:
		if st.amount(item) < (cost[item] as float) - 0.0001:
			return item
	return ""


## One edit of the station with the design cells `cells`, the design's corner at the stable cell `at`.
func _place(plan: Plan, at: Vector3i, cells: Array[int]) -> void:
	var st := main.station
	var g := plan.design
	var off := BuildUndo.offset_of(st)
	var out: Array[Vector3i] = []
	var stable: Array[Vector3i] = []
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	for i in cells:
		var s := at + g.coords(i)
		stable.append(s)
		out.append(s - off)
		ids.append(g.cells[i])
		rots.append(g.rot[i])
		paints.append(g.paint[i])
	st.place_cells(out, ids, rots, paints)
	if not st.design.is_empty():   # a creative station keeps its design (as a build edit does)
		st.design_edited(stable)


## False while a finished ship has no room on the list.
func _finish(job: Dictionary, plan: Plan) -> bool:
	if job["kind"] == "section":
		_notice("%s is built" % job["name"])
		return true
	var gs := main.state
	if gs.hangar.size() >= Hangar.MAX_SHIPS:
		_wait(job, FULL_LIST)
		return false
	var g := plan.design
	var vs := job["voxel_size"] as float
	var style := int(job["style"] as float)
	var design := job["design"] as Dictionary   # encoded once, when it was ordered
	# As `SaveGame._ship_snapshot` writes a ship; there is none in the world to take it from.
	var snap := {"grid": design, "voxel_size": vs, "origin_offset": GridCodec.vec_out(Vector3(g.sx, g.sy, g.sz) * -0.5 * vs),
		"xform": GridCodec.xform_to_array(Transform3D.IDENTITY), "faction": style, "cockpit": job["cockpit"], "cargo": {},
		"goods": {}, "mode": Ship.Mode.MINING, "team": 0, "design": design.duplicate(), "system_version": SystemDef.VERSION}
	if (store_ship.call(gs, snap, str(job["name"]), gs.galaxy.home_id, "home", style, {}, plan.sheet) as int) <= 0:
		_wait(job, FULL_LIST)
		return false
	_notice("%s is ready at the yard" % job["name"])
	if main.events != null:
		main.events.ship_built.emit(str(job["name"]), job.get("own", false) == true)
	return true


func _wait(job: Dictionary, what: String) -> void:
	job["missing"] = what
	var told := _kept_of(job)["told"] as Dictionary
	if told.has(what):
		return
	told[what] = true
	if what == FULL_LIST:
		_notice(FULL_LIST)
	else:
		_notice("Yard waits for %s" % (Economy.ITEM_NAME.get(what, what) as String))


func _notice(text: String) -> void:
	if main.events != null:
		main.events.notify.emit(text, WorldEvents.Level.INFO, "")


# --- the order -----------------------------------------------------------------------------------

## The order of `job`'s design, kept while the job runs; null when its design cannot be read. A worker makes it: with `wait`
## false null also means that it is not done (the job's "prep" is there then).
func plan_of(job: Dictionary, wait := true) -> Plan:
	var kept := _kept_of(job)
	var prep := kept["prep"] as ShipPrep
	if prep != null:
		if not wait and not prep.done():
			return null
		kept["plan"] = prep.take()[0] as Plan
		kept["prep"] = null
	return kept["plan"] as Plan


## What is kept of `job`; a new one sets a worker on its design.
func _kept_of(job: Dictionary) -> Dictionary:
	for kept in _plans:
		if is_same(kept["job"], job):
			return kept
	_warm_up()
	var prep := ShipPrep.start(_make_plan.bind(job.get("design", {}) as Dictionary, job["kind"] == "section", job.get("roots", []) as Array,
			job.get("voxel_size", 1.0) as float))
	var made := {"job": job, "plan": null, "prep": prep, "owed": 0.0, "told": {}}
	_plans.append(made)
	return made


## Drops what is kept of jobs that are not at the head of the queue any more.
func _forget(jobs: Array) -> void:
	for k in range(_plans.size() - 1, -1, -1):
		var job := _plans[k]["job"] as Dictionary
		if jobs.slice(0, RING_JOBS).any(func(j: Variant) -> bool: return is_same(j, job)):
			continue
		var prep := _plans[k]["prep"] as ShipPrep
		if prep != null:
			prep.drop()
		_plans.remove_at(k)


## The tables a worker reads are made here, on the main thread.
static func _warm_up() -> void:
	Fleet.warm_up()
	Weapons.shields()
	Tuning.g()
	if _warm:
		return
	_warm = true
	for id in Blocks.COUNT:
		if Modules.is_anchor(id):
			Modules.footprint_ids(id)
			for rot in Modules.ORIENT_COUNT:
				Modules.footprint(id, rot)
				Modules.clearance(id, rot)


## Worker: [the plan, null when the design cannot be read].
static func _make_plan(design: Dictionary, section: bool, roots: Array, voxel_size: float) -> Array:
	var g := GridCodec.decode(design)
	if g == null:
		return [null]
	var plan := Plan.new()
	plan.design = g
	var charged := _charged(g)
	if section:
		_section_order(plan, roots, charged)
	else:
		_ship_order(plan, charged)
		plan.sheet = Hangar._sheet(g, g, voxel_size)
	return [plan]


## A hull: bottom up, in each layer from the keel outwards.
static func _ship_order(plan: Plan, charged: PackedByteArray) -> void:
	var g := plan.design
	var across: Array[int] = []
	var mid := g.sx / 2
	for d in g.sx:
		for x: int in ([mid - d, mid + d] if d > 0 else [mid]):
			if x >= 0 and x < g.sx:
				across.append(x)
	for y in g.sy:
		for x in across:
			for z in g.sz:
				var i := g.index(x, y, z)
				if g.cells[i] != 0:
					plan.order.append(i)
					plan.charged.append(charged[i])
					plan.ends.append(plan.order.size())


## A section: outwards from the cells that touch the station, a module as one piece.
static func _section_order(plan: Plan, roots: Array, charged: PackedByteArray) -> void:
	var g := plan.design
	var unit_of := {}   # padded index -> unit
	var units: Array[PackedInt32Array] = []
	for i in g.cells.size():
		if not Modules.is_anchor(g.cells[i]):
			continue
		var a := g.coords(i)
		var cells := PackedInt32Array([i])
		for o in Modules.footprint(g.cells[i], g.rot[i]):
			var c := a + o
			if o != Vector3i.ZERO and g.get_at(c.x, c.y, c.z) != 0 and not Modules.is_anchor(g.get_at(c.x, c.y, c.z)):
				cells.append(g.index(c.x, c.y, c.z))
		for k in cells:
			unit_of[k] = units.size()
		units.append(cells)
	for i in g.cells.size():
		if g.cells[i] != 0 and not unit_of.has(i):
			unit_of[i] = units.size()
			units.append(PackedInt32Array([i]))
	var seen := {}
	var queue: Array[int] = []
	for r: Variant in roots:
		var i := int(r as float)
		if unit_of.has(i) and not seen.has(unit_of[i]):
			seen[unit_of[i]] = true
			queue.append(unit_of[i] as int)
	var head := 0
	while queue.size() < units.size() or head < queue.size():
		if head == queue.size():   # a part that touches nothing by itself: after the rest
			for u in units.size():
				if not seen.has(u):
					seen[u] = true
					queue.append(u)
					break
		var unit := queue[head]
		head += 1
		for i in units[unit]:
			plan.order.append(i)
			plan.charged.append(charged[i])
			var c := g.coords(i)
			for dir in _DIRS:
				var n := c + dir
				if g.get_at(n.x, n.y, n.z) == 0:
					continue
				var u := unit_of[g.index(n.x, n.y, n.z)] as int
				if not seen.has(u):
					seen[u] = true
					queue.append(u)
		plan.ends.append(plan.order.size())
