class_name RaidRepair
extends RefCounted
## One-click repair of raid damage (plan Builder 1, P6b). The raid report keeps the lost cells with what they held (`fix` fields
## of `RaidReport`, taken from the grid snapshot made before the raid). `plan` works out what the storage can pay, in this
## priority: the core path (the core and the cells that join it to the turrets), the turrets, the other modules, the hull.
## `run` sends the result as ONE `build.place` through the command layer, so the host validates it again (dock range, cost,
## connection, blocked cells) and the undo log records one step: `build.undo` takes the whole repair back.
##
## Rules of the plan:
## - A module is rebuilt as a whole (its anchor and the lost sockets); a module whose anchor stands only gets its lost
##   sockets back, each worth 1/footprint of the module price (the share the report names, see `BuildMode.plan_cost`).
## - Every chosen cell must join the standing station through chosen cells, so any prefix of the priority is a valid batch: a
##   unit is only taken together with the lost cells that lead to it (found by a flood fill from the standing cells).
## - The price is `Economy.cost_of` per anchor or plain cell, the report's price. The host charges kits first where the storage
##   has them, which is never more than the materials the plan counts.
## - Inside a tier, lost modules come before the sockets of standing ones, then the nearest to the standing station.
## - A unit that does not fit the storage is left, cheaper ones further down still go (earlier tiers have the first claim).
## - Cells the plan cannot rebuild are named with the reason: another block sits there now, the block is locked, it cannot be
##   built (the core), something blocks the cell, no standing cell leads to it.

enum Why { OPEN, DONE, OCCUPIED, UNBUILDABLE, LOCKED, BLOCKED, UNREACHABLE, OUTSIDE }

const WHY_TEXT := {
	Why.OCCUPIED: "another block sits there now",
	Why.UNBUILDABLE: "cannot be built",
	Why.LOCKED: "locked",
	Why.BLOCKED: "something is in the way",
	Why.UNREACHABLE: "nothing standing leads to them",
	Why.OUTSIDE: "outside the grid",
}
const TIER_NAMES: Array[String] = ["core path", "turrets", "modules", "hull"]
## Cells between the core and a lost turret that count as the core path are looked up this far (guard against loops).
const PATH_MAX := 4096
## `plan_checked` looks again at the cells a changed plan picked up (a blocked module frees its price for others).
const CHECK_ROUNDS := 3


class Unit:
	extends RefCounted
	## Anchor cell of a module, else the cell itself.
	var key := Vector3i.ZERO
	## Anchor block id (0: a plain cell).
	var aid := 0
	## The anchor stands and only sockets are missing.
	var standing := false
	## Record indices of the cells to place.
	var members: Array[int] = []
	var tier := 3
	var cost: Dictionary = {}
	var dist := 1 << 30
	var chosen := false
	## Left out because the batch would pass the cell cap, not because of the storage.
	var capped := false
	var index := 0


## Reports with something left to rebuild.
static func open_reports(reports: Array[Dictionary]) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for r in reports:
		if (r.get("fix_n", 0) as int) > 0 and str(r.get("fix", "")) != "":
			out.append(r)
	return out


static func _unit_cost(u: Unit, ids: PackedByteArray) -> Dictionary:
	var out := {}
	if u.aid == 0:
		for k in u.members:
			var c := Economy.cost_of(ids[k])
			for item: String in c:
				out[item] = (out.get(item, 0.0) as float) + (c[item] as float)
		return out
	var ac := Economy.cost_of(u.aid)
	var f := 1.0
	if u.standing:
		f = float(u.members.size()) / float(maxi(Modules.footprint_ids(u.aid).size(), 1))
	for item: String in ac:
		out[item] = (ac[item] as float) * f
	return out


static func _affordable(budget: Dictionary, cost: Dictionary) -> bool:
	for item: String in cost:
		if (cost[item] as float) > (budget.get(item, 0.0) as float) + 0.0001:
			return false
	return true


static func _tier_of(id: int) -> int:
	match RaidReport.area_of(id):
		"core":
			return 0
		"turrets":
			return 1
		"modules":
			return 2
	return 3


## The records of large pieces the player took down (rule 9): every one of them outlived the raid with a block standing,
## and now no block of the piece stands. A piece the raid took whole is not one of them.
static func _razed(g: VoxelGrid, pos: Array[Vector3i], ids: PackedByteArray, rots: PackedByteArray, stood: PackedByteArray) -> PackedInt32Array:
	var by := {}  # [low, id, size] -> record indices
	var whole := {}  # pieces the raid took whole (one record says so)
	for k in pos.size():
		if rots[k] == 0 or not Pieces.takes(ids[k]):
			continue
		var key := [pos[k] - Pieces.offset_of(rots[k]), ids[k], Pieces.size_of(rots[k])]
		(by.get_or_add(key, [] as Array[int]) as Array[int]).append(k)
		if stood[k] == 0:
			whole[key] = true
	var out := PackedInt32Array()
	for key: Array in by:
		if not whole.has(key) and not Pieces.stands(g, key[0] as Vector3i, key[1] as int, key[2] as int):
			out.append_array(by[key] as Array[int])
	return out


## What a repair can do now: {"cells", "ids", "rots", "paints" (the one batch, in the grid frame of `station`), "count", "cost"
## (materials), "tiers" {name: cells chosen}, "left" {name: cells not rebuilt for lack of storage}, "short" {item: units
## missing for those}, "skipped" {Why: cells}, "records" (cells the reports still list), "done" (of those already standing),
## "text"}. `blocked` are grid cells to leave out (see `run`).
static func plan(station: Station, reports: Array[Dictionary], build: BuildMode = null, blocked := {}) -> Dictionary:
	var out := {"cells": [] as Array[Vector3i], "ids": PackedByteArray(), "rots": PackedByteArray(), "paints": PackedByteArray(),
			"count": 0, "cost": {}, "tiers": {}, "left": {}, "short": {}, "skipped": {}, "records": 0, "done": 0, "text": "Nothing to repair."}
	if station == null or not is_instance_valid(station) or station.grid == null:
		out["text"] = "There is no station to repair."
		return out
	var g := station.grid
	var off := BuildUndo.offset_of(station)
	# 1. The lost cells of every report in the grid frame, the newest report wins where two name the same cell.
	var pos: Array[Vector3i] = []
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	var at := {}
	for r in reports:
		var f := RaidReport.fix_unpack(r)
		if f.is_empty():
			continue
		var fc := f["cells"] as PackedInt32Array
		var fi := f["ids"] as PackedByteArray
		var fr := f["rots"] as PackedByteArray
		var fp := f["paints"] as PackedByteArray
		for j in fi.size():
			var c := Vector3i(fc[j * 3], fc[j * 3 + 1], fc[j * 3 + 2]) - off
			if at.has(c):
				var k0 := at[c] as int
				ids[k0] = fi[j]
				rots[k0] = fr[j]
				paints[k0] = fp[j]
			else:
				at[c] = pos.size()
				pos.append(c)
				ids.append(fi[j])
				rots.append(fr[j])
				paints.append(fp[j])
	var n := pos.size()
	out["records"] = n
	out["off"] = off
	if n == 0:
		return out
	var stood := PackedByteArray()
	stood.resize(n)
	for k in n:
		stood[k] = rots[k] & RaidReport.PIECE_STOOD
		rots[k] &= ~RaidReport.PIECE_STOOD
	# 2. What each cell is now. The open ones are written into a copy of the grid (the station as it was) for the module search.
	var why := PackedByteArray()
	why.resize(n)
	var vg := VoxelGrid.new(g.sx, g.sy, g.sz)
	vg.cells = g.cells.duplicate()
	vg.rot = g.rot.duplicate()
	for k in n:
		var c := pos[k]
		if not g.inside(c.x, c.y, c.z):
			why[k] = Why.OUTSIDE
			continue
		var cur := g.cells[g.index(c.x, c.y, c.z)]
		if cur == ids[k]:
			why[k] = Why.DONE
		elif cur != 0:
			why[k] = Why.OCCUPIED
		else:
			var i := g.index(c.x, c.y, c.z)
			vg.cells[i] = ids[k]
			vg.rot[i] = rots[k]
			why[k] = Why.OPEN
	var razed := {}  # stable position -> true: cells of a piece the player took down
	for k in _razed(g, pos, ids, rots, stood):
		if why[k] == Why.OPEN:
			why[k] = Why.DONE
			razed[pos[k] + off] = true
	out["razed"] = razed
	for k in n:
		if why[k] != Why.OPEN:
			continue
		var id := ids[k]
		if not Modules.is_filler(id) and not Economy.buildable(id):
			why[k] = Why.UNBUILDABLE
		elif not Modules.is_filler(id) and build != null and build.is_locked(id):
			why[k] = Why.LOCKED
		elif blocked.has(pos[k]):
			why[k] = Why.BLOCKED
	# A lost module with a blocked socket waits as a whole: a turret with a hole in its frame would cost the full module price.
	for k in n:
		if why[k] != Why.BLOCKED or not Modules.is_filler(ids[k]):
			continue
		var an0 := Modules.find_anchor(vg, pos[k])
		if an0 != Modules.NONE and at.has(an0) and why[at[an0] as int] == Why.OPEN:
			why[at[an0] as int] = Why.BLOCKED
	# 3. Units: a module (anchor and sockets) or a plain cell. A socket follows what became of its anchor.
	var units: Array[Unit] = []
	var by_key := {}
	var unit_of := PackedInt32Array()
	unit_of.resize(n)
	unit_of.fill(-1)
	for k in n:
		var id := ids[k]
		var c := pos[k]
		var an := Modules.NONE
		if why[k] == Why.OPEN and Modules.is_filler(id):
			an = Modules.find_anchor(vg, c)
			if an != Modules.NONE and at.has(an):
				var ak := at[an] as int
				if why[ak] != Why.OPEN and why[ak] != Why.DONE:
					why[k] = why[ak]
		if why[k] != Why.OPEN:
			continue
		var key := c
		var aid := 0
		var standing := false
		if Modules.is_anchor(id):
			aid = id
		elif an != Modules.NONE:
			key = an
			aid = vg.get_at(an.x, an.y, an.z)
			standing = not at.has(an) or why[at[an] as int] == Why.DONE
		var ui := by_key.get(key, -1) as int
		if ui < 0:
			var u := Unit.new()
			u.key = key
			u.aid = aid
			u.standing = standing
			u.tier = _tier_of(aid if aid != 0 else id)
			u.index = units.size()
			ui = units.size()
			by_key[key] = ui
			units.append(u)
		units[ui].members.append(k)
		unit_of[k] = ui
	# 4. Flood fill from the standing station through the open cells: every cell gets the cell it joins through.
	var open_at := {}
	for k in n:
		if why[k] == Why.OPEN:
			open_at[g.index(pos[k].x, pos[k].y, pos[k].z)] = k
	var dist := PackedInt32Array()
	dist.resize(g.cells.size())
	dist.fill(-1)
	var par := PackedInt32Array()
	par.resize(g.cells.size())
	par.fill(-1)
	var queue := PackedInt32Array()
	for ik: Variant in open_at:
		var i := ik as int
		for o in g.nb:
			if g.cells[i + o] != 0:
				dist[i] = 1
				queue.append(i)
				break
	var qi := 0
	while qi < queue.size():
		var i := queue[qi]
		qi += 1
		for o in g.nb:
			var j := i + o
			if dist[j] < 0 and open_at.has(j):
				dist[j] = dist[i] + 1
				par[j] = i
				queue.append(j)
	for u in units:
		var anchor_lost := u.aid != 0 and not u.standing
		var dead := false
		var live: Array[int] = []
		for k in u.members:
			var i := g.index(pos[k].x, pos[k].y, pos[k].z)
			if dist[i] < 0:
				if anchor_lost and Modules.is_anchor(ids[k]):
					dead = true
				why[k] = Why.UNREACHABLE
				unit_of[k] = -1
			else:
				live.append(k)
				u.dist = mini(u.dist, dist[i])
		if dead:
			for k in live:
				why[k] = Why.UNREACHABLE
				unit_of[k] = -1
			live.clear()
		u.members = live
		u.cost = _unit_cost(u, ids)
	# 5. The core path: the open cells on the way from the core to each lost turret.
	var core_i := vg.first_of(Blocks.CORE)
	if core_i >= 0:
		var cp := PackedInt32Array()
		cp.resize(vg.cells.size())
		cp.fill(-2)
		cp[core_i] = -1
		var cq := PackedInt32Array([core_i])
		var ci := 0
		while ci < cq.size():
			var i2 := cq[ci]
			ci += 1
			for o in vg.nb:
				var j2 := i2 + o
				if cp[j2] == -2 and vg.cells[j2] != 0:
					cp[j2] = i2
					cq.append(j2)
		for u in units:
			if u.tier != 1 or u.members.is_empty():
				continue
			var w := vg.index(u.key.x, u.key.y, u.key.z)
			var guard := 0
			while w >= 0 and guard < PATH_MAX:
				if cp[w] == -2:
					break
				if open_at.has(w):
					var pu := unit_of[open_at[w] as int]
					if pu >= 0 and units[pu].aid == 0:
						units[pu].tier = 0
				w = cp[w]
				guard += 1
	# 6. Choose, tier by tier, what the storage pays for.
	var budget := {}
	for item: String in Economy.ITEMS:
		budget[item] = station.available(item)
	var cap := Tuning.g().build_max_cells
	var chosen_cells := 0
	var tiers := {}
	var cost := {}
	for t in TIER_NAMES.size():
		var list: Array[Unit] = []
		for u in units:
			if u.tier == t and not u.members.is_empty():
				list.append(u)
		list.sort_custom(func(a: Unit, b: Unit) -> bool:
			# A lost module before the sockets of a standing one: the missing weapon matters more than its frame.
			if a.standing != b.standing:
				return b.standing
			if a.dist != b.dist:
				return a.dist < b.dist
			if a.key.y != b.key.y:
				return a.key.y < b.key.y
			if a.key.x != b.key.x:
				return a.key.x < b.key.x
			return a.key.z < b.key.z)
		for u in list:
			if u.chosen:
				continue
			# The unit with the units that lead to it.
			var need: Array[Unit] = []
			var seen := {u.index: true}
			var stack: Array[Unit] = [u]
			var broken := false
			while not stack.is_empty():
				var cur := stack.pop_back() as Unit
				need.append(cur)
				for k in cur.members:
					var p := par[g.index(pos[k].x, pos[k].y, pos[k].z)]
					if p < 0:
						continue
					var pu := unit_of[open_at[p] as int]
					if pu < 0 or units[pu].members.is_empty():
						broken = true
					elif not units[pu].chosen and not seen.has(pu):
						seen[pu] = true
						stack.append(units[pu])
			if broken:
				for k in u.members:
					why[k] = Why.UNREACHABLE
				u.members = []
				continue
			var need_cost := {}
			var need_cells := 0
			for w in need:
				need_cells += w.members.size()
				for item: String in w.cost:
					need_cost[item] = (need_cost.get(item, 0.0) as float) + (w.cost[item] as float)
			if chosen_cells + need_cells > cap:
				for w in need:
					w.capped = true
				continue
			if not _affordable(budget, need_cost):
				continue
			for w in need:
				w.chosen = true
				chosen_cells += w.members.size()
				tiers[TIER_NAMES[w.tier]] = (tiers.get(TIER_NAMES[w.tier], 0) as int) + w.members.size()
			for item: String in need_cost:
				budget[item] = (budget[item] as float) - (need_cost[item] as float)
				cost[item] = (cost.get(item, 0.0) as float) + (need_cost[item] as float)
	# 7. The batch, nearest to the standing station first, and what was left.
	var picked: Array[int] = []
	var left := {}
	var left_cost := {}
	var over_cap := 0
	for u in units:
		if u.members.is_empty():
			continue
		if u.chosen:
			picked.append_array(u.members)
		elif u.capped:
			over_cap += u.members.size()
		else:
			left[TIER_NAMES[u.tier]] = (left.get(TIER_NAMES[u.tier], 0) as int) + u.members.size()
			for item: String in u.cost:
				left_cost[item] = (left_cost.get(item, 0.0) as float) + (u.cost[item] as float)
	picked.sort_custom(func(a: int, b: int) -> bool:
		var da := dist[g.index(pos[a].x, pos[a].y, pos[a].z)]
		var db := dist[g.index(pos[b].x, pos[b].y, pos[b].z)]
		return da < db if da != db else a < b)
	var cells: Array[Vector3i] = []
	var o_ids := PackedByteArray()
	var o_rots := PackedByteArray()
	var o_paints := PackedByteArray()
	for k in picked:
		cells.append(pos[k])
		o_ids.append(ids[k])
		o_rots.append(rots[k])
		var pv := paints[k]
		if pv > 0 and build != null and not build.paint_usable(pv):
			pv = 0
		o_paints.append(pv)
	var short := {}
	for item: String in left_cost:
		var miss := (left_cost[item] as float) - maxf(budget.get(item, 0.0) as float, 0.0)
		if miss > 0.0001:
			short[item] = miss
	var skipped := {}
	var names := {}  # Why -> {block name: cells}
	var done := 0
	for k in n:
		if why[k] == Why.DONE:
			done += 1
		elif why[k] != Why.OPEN:
			skipped[why[k]] = (skipped.get(why[k], 0) as int) + 1
			var of: Dictionary = names.get_or_add(why[k], {})
			var name := BuildMode.LABEL.get(ids[k], Blocks.NAME[ids[k]]) as String
			of[name] = (of.get(name, 0) as int) + 1
	out["cells"] = cells
	out["ids"] = o_ids
	out["rots"] = o_rots
	out["paints"] = o_paints
	out["count"] = cells.size()
	out["cost"] = cost
	out["tiers"] = tiers
	out["left"] = left
	out["short"] = short
	out["skipped"] = skipped
	out["skipped_names"] = names
	out["done"] = done
	out["over_cap"] = over_cap
	out["text"] = _text(out)
	return out


## `plan` as the host will see it: the cells of the batch that another body holds right now (wreckage, a drifting rock) are
## looked up first and left out, so the text, the price and the Repair button count only what a press can build. `blocked` are
## cells known to be held already (they stay out). One shape query on the box of the batch, one per cell only when that hits;
## a cell that was free in the first plan but is held in the next one (the plan moved on to other cells) is looked up too.
static func plan_checked(station: Station, reports: Array[Dictionary], build: BuildMode = null, blocked := {}) -> Dictionary:
	var held := blocked.duplicate()
	var p := plan(station, reports, build, held)
	for _round in CHECK_ROUNDS:
		if (p["count"] as int) == 0 or station == null or not is_instance_valid(station):
			break
		var fresh := blocked_cells(station, p["cells"] as Array[Vector3i])
		if fresh.is_empty():
			break
		held.merge(fresh)
		p = plan(station, reports, build, held)
	return p


static func _plural(n: int, word: String) -> String:
	return "%d %s%s" % [n, word, "" if n == 1 else "s"]


## "Hull", or with several kinds "Hull 3, Turret 1".
static func _names(of: Dictionary) -> String:
	if of.size() == 1:
		return of.keys()[0] as String
	var out: Array[String] = []
	for name: String in of:
		out.append("%s %d" % [name, of[name] as int])
	return ", ".join(out)


## The plan in words: what is rebuilt, what it costs, what is left and why.
static func _text(p: Dictionary) -> String:
	var parts: Array[String] = []
	var count := p["count"] as int
	if count > 0:
		var by: Array[String] = []
		var tiers := p["tiers"] as Dictionary
		for name in TIER_NAMES:
			if tiers.has(name):
				by.append("%s %d" % [name, tiers[name] as int])
		parts.append("Rebuilds %s (%s) for %s." % [_plural(count, "block"), ", ".join(by), Economy.cost_text(p["cost"] as Dictionary)])
	var left := p["left"] as Dictionary
	if not left.is_empty():
		var lp: Array[String] = []
		for name in TIER_NAMES:
			if left.has(name):
				lp.append("%s %d" % [name, left[name] as int])
		var short := Economy.cost_text(p["short"] as Dictionary)
		parts.append("Not rebuilt for lack of storage: %s%s." % [", ".join(lp), " (short %s)" % short if short != "" else ""])
	if (p.get("over_cap", 0) as int) > 0:
		parts.append("%s wait for a second press (one batch holds at most %d cells)." % [_plural(p["over_cap"] as int, "block"), Tuning.g().build_max_cells])
	var skipped := p["skipped"] as Dictionary
	var sp: Array[String] = []
	for w: int in Why.values():
		if skipped.has(w):
			sp.append("%s (%s): %s" % [_plural(skipped[w] as int, "block"), _names((p["skipped_names"] as Dictionary)[w] as Dictionary), WHY_TEXT[w] as String])
	if not sp.is_empty():
		parts.append("Skipped: %s." % "; ".join(sp))
	if parts.is_empty():
		return "Nothing to repair." if (p["records"] as int) == 0 or (p["done"] as int) == (p["records"] as int) else "Nothing can be rebuilt now."
	return " ".join(parts)


## The arguments of `build.place` for a plan.
static func place_args(p: Dictionary) -> Dictionary:
	var cells: Array = []
	for c in p["cells"] as Array[Vector3i]:
		cells.append([c.x, c.y, c.z])
	var args := {"target": "station", "cells": cells, "ids": Array(p["ids"] as PackedByteArray)}
	var rots := p["rots"] as PackedByteArray
	if rots.count(0) != rots.size():
		args["rots"] = Array(rots)
	var paints := p["paints"] as PackedByteArray
	if paints.count(0) != paints.size():
		args["paints"] = Array(paints)
	return args


## The cells of `cells` another body sits in: one shape query on their box, one per cell only when the box is held.
static func blocked_cells(station: Station, cells: Array[Vector3i]) -> Dictionary:
	var out := {}
	if cells.is_empty():
		return out
	var mn := cells[0]
	var mx := cells[0]
	for c in cells:
		mn = mn.min(c)
		mx = mx.max(c)
	if not BuildMode.box_blocked(station, mn, mx):
		return out
	for c in cells:
		if BuildMode.cell_blocked(station, c):
			out[c] = true
	return out


## Creative "Repair everything": every block of the station's design goes back at once, past the dock rules of `build.place`,
## and the whole station gets full hit points. A station that keeps no design gets what the reports of `log` (and a raid that
## is still on) list as lost. The reports are booked either way.
static func restore(station: Station, log: RaidLog, build: BuildMode = null) -> void:
	var reports: Array[Dictionary] = []
	if log != null:
		reports = log.reports.duplicate()
		var now := log.so_far()
		if not now.is_empty():
			reports.append(now)
	var wanted := reports
	if not station.design.is_empty():
		wanted = [station.design_fields()]
	# One batch holds at most `build_max_cells` cells, and a cell in an open lane waits for its neighbour: go until it ends.
	while true:
		var p := plan_checked(station, wanted, build)
		if (p["count"] as int) == 0 or not station.pay(p["cost"] as Dictionary):
			break
		var placed := station.place_cells(p["cells"] as Array[Vector3i], p["ids"] as PackedByteArray,
				p["rots"] as PackedByteArray, p["paints"] as PackedByteArray)
		_book(station, reports, p)
		if placed == 0:
			break
	station.restore_hp_full()


## Repairs what the reports of `log` still list, in one `build.place` through the command layer. Returns
## {"ok", "text", "placed", "cost" (what the host charged), "plan"}; the reports keep what is still missing.
static func run(main: Main, log: RaidLog) -> Dictionary:
	var res := {"ok": false, "text": "", "placed": 0, "cost": {}, "plan": {}}
	if main == null or log == null or main.station == null or not is_instance_valid(main.station):
		res["text"] = "There is no station to repair."
		return res
	var cmds := Commands.of(main)
	if cmds == null:
		res["text"] = "Repair is not available."
		return res
	var blocked := {}
	var p := {}
	var r: CmdResult = null
	for attempt in 2:
		p = plan_checked(main.station, log.reports, main.build, blocked)
		res["plan"] = p
		if (p["count"] as int) == 0:
			if not (p.get("razed", {}) as Dictionary).is_empty():
				_book(main.station, log.reports, p)
			res["text"] = p["text"] as String
			return res
		r = cmds.submit("local", "build.place", place_args(p), "ui")
		if r.ok:
			break
		if attempt == 0 and r.reason == "Blocked":
			blocked = blocked_cells(main.station, p["cells"] as Array[Vector3i])
			if not blocked.is_empty():
				continue
		break
	if r == null or not r.ok:
		res["text"] = "Repair refused: %s" % (r.reason if r != null else "no answer")
		return res
	var placed := r.data["placed"] as int
	res["ok"] = true
	res["placed"] = placed
	res["cost"] = r.data["cost"]
	_book(main.station, log.reports, p)
	var text := "Repaired %s for %s." % [_plural(placed, "block"), Economy.cost_text(r.data["cost"] as Dictionary)]
	var rest := _text({"count": 0, "tiers": {}, "cost": {}, "left": p["left"], "short": p["short"], "skipped": p["skipped"],
			"skipped_names": p["skipped_names"], "over_cap": p.get("over_cap", 0), "records": p["records"], "done": p["done"]})
	if rest != "Nothing to repair." and rest != "Nothing can be rebuilt now.":
		text += " " + rest
	res["text"] = text
	return res


## After a repair: every report keeps only the cells that still stand empty, and counts what the button put back.
static func _book(station: Station, reports: Array[Dictionary], p: Dictionary) -> void:
	var g := station.grid
	var off := BuildUndo.offset_of(station)
	# The plan's cells are in the grid frame of the plan; the stable frame survives a growth of the grid by the placement.
	var off0 := p["off"] as Vector3i
	var stable := {}
	for c in p["cells"] as Array[Vector3i]:
		stable[c + off0] = true
	_give_items(station, reports, off)
	for r in reports:
		var f := RaidReport.fix_unpack(r)
		if f.is_empty():
			continue
		var fc := f["cells"] as PackedInt32Array
		var fi := f["ids"] as PackedByteArray
		var fr := f["rots"] as PackedByteArray
		var fp := f["paints"] as PackedByteArray
		var held := RaidReport.fix_items(r)
		var keep_items: Array = []
		var keep_c := PackedInt32Array()
		var keep_i := PackedByteArray()
		var keep_r := PackedByteArray()
		var keep_p := PackedByteArray()
		var credited := 0
		for j in fi.size():
			var s := Vector3i(fc[j * 3], fc[j * 3 + 1], fc[j * 3 + 2])
			var c := s - off
			if stable.has(s):
				credited += 1
			if g.get_at(c.x, c.y, c.z) == fi[j] or (p["razed"] as Dictionary).has(s):
				continue
			var rot := fr[j]
			var code := rot & ~RaidReport.PIECE_STOOD
			# A piece the repair just put back in part stands now: removing it takes the rest off the list.
			if code != 0 and Pieces.takes(fi[j]) and Pieces.stands(g, c - Pieces.offset_of(code), fi[j], Pieces.size_of(code)):
				rot |= RaidReport.PIECE_STOOD
			keep_c.append_array(PackedInt32Array([s.x, s.y, s.z]))
			keep_i.append(fi[j])
			keep_r.append(rot)
			keep_p.append(fp[j])
			if held.has(s):
				keep_items.append([s.x, s.y, s.z, held[s]])
		var fields := RaidReport.fix_pack(keep_c, keep_i, keep_r, keep_p)
		if not keep_items.is_empty():
			fields["fix_items"] = keep_items
		RaidReport.set_fix(r, fields)
		r["repaired"] = (r.get("repaired", 0) as int) + credited


## A socket that stands again gets its item back. The newest report that lists the cell says which item, if any.
static func _give_items(station: Station, reports: Array[Dictionary], off: Vector3i) -> void:
	var seen := {}  # stable cell -> true
	for k in range(reports.size() - 1, -1, -1):
		var f := RaidReport.fix_unpack(reports[k])
		if f.is_empty():
			continue
		var fc := f["cells"] as PackedInt32Array
		var fi := f["ids"] as PackedByteArray
		var held := RaidReport.fix_items(reports[k])
		for j in fi.size():
			var s := Vector3i(fc[j * 3], fc[j * 3 + 1], fc[j * 3 + 2])
			if seen.has(s):
				continue
			seen[s] = true
			var c := s - off
			if held.has(s) and station.grid.get_at(c.x, c.y, c.z) == fi[j]:
				station.fit_item(c, held[s] as String)
