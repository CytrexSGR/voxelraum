class_name ShipRepair
## Repair at a shipyard: cells destroyed since the last design change come back, damaged cells get their
## hit points back, for credits (docs/plan-world-1.md, P4). "Missing" is a design cell whose grid cell is
## air; the design is `Ship.design`, the hull as built (damage does not touch it, building changes it cell by cell).


## "" when the ship can be repaired against its design, else why not.
static func problem(ship: Ship) -> String:
	if ship == null or ship.grid == null or ship.design == null:
		return "No ship"
	var g := ship.grid
	var d := ship.design
	if g.sx != d.sx or g.sy != d.sy or g.sz != d.sz:
		return "Design changed: rebuild at home"
	return ""


## {"cells": missing cells, "hp": hit points missing on cells that are still there, "credits": price} and
## "error" when `problem` says so (then the rest is zero).
static func quote(ship: Ship) -> Dictionary:
	var err := problem(ship)
	if err != "":
		return {"cells": 0, "hp": 0, "credits": 0, "error": err}
	var q := quote_grids(ship.grid, ship.design)
	if ship.yard_free:
		q["credits"] = 0
	return q


## The price of bringing grid `g` back to `d` (same size), the part of `quote` that needs no ship.
static func quote_grids(g: VoxelGrid, d: VoxelGrid) -> Dictionary:
	if g == null or d == null or g.sx != d.sx or g.sy != d.sy or g.sz != d.sz:
		return {"cells": 0, "hp": 0, "credits": 0, "error": "Design changed: rebuild at home"}
	var cells := 0
	var hp := 0.0
	var cr := 0.0
	for i in d.cells.size():
		var id := d.cells[i]
		if id == 0:
			continue
		if g.cells[i] == 0:
			cells += 1
			cr += maxf(Economy.value_cr(Economy.cost_of(id)), 1.0) * Economy.REPAIR_CELL_FACTOR
		else:
			var lack := Blocks.HP[g.cells[i]] - g.hp[i]
			if lack > 0.01:
				hp += lack
	cr += hp * Economy.REPAIR_HP_CR
	return {"cells": cells, "hp": roundi(hp), "credits": ceili(cr) if (cells > 0 or hp > 0.5) else 0}


## Why `apply` would do nothing, "" when it repairs: the one failing condition.
static func refusal(state: GameState, ship: Ship) -> String:
	if ship == null or not ship.alive:
		return "Cannot repair: there is no ship, wait for the new one."
	var q := quote(ship)
	if q.has("error"):
		return "Cannot repair here: %s." % (q["error"] as String)
	if (q["cells"] as int) == 0 and (q["hp"] as int) == 0:
		return "Nothing to repair: your ship is intact."
	var price := state.price(q["credits"] as int)
	if price > state.credits:
		return "Cannot repair: it costs %d Cr and you have %d Cr, sell something first." % [price, state.credits]
	return ""


## Repairs the ship for the quoted price. False when `refusal` says why not (nothing changes then).
static func apply(state: GameState, ship: Ship) -> bool:
	if refusal(state, ship) != "":
		return false
	var price := state.price(quote(ship)["credits"] as int)
	var d := ship.design
	var g := ship.grid
	var cells: Array[Vector3i] = []
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	for i in d.cells.size():
		if d.cells[i] != 0 and g.cells[i] == 0:
			cells.append(d.coords(i))
			ids.append(d.cells[i])
			rots.append(d.rot[i])
			paints.append(d.paint[i])
	# Damaged cells that stayed: full hit points (through the body, so a mirror sees the bands).
	ship.restore_hp_full()
	var old_design := d
	if not cells.is_empty():
		ship.rebuild_cells(cells, ids, rots, paints)
		# `cells_edited` wrote the placed cells into the design with default brightness: the old one comes back.
		var ng := ship.grid
		for k in cells.size():
			var c := cells[k]
			var idx := ng.index(c.x, c.y, c.z)
			var di := old_design.index(c.x, c.y, c.z)
			ng.shade[idx] = old_design.shade[di]
		if ship.design != null:
			ship.design.shade = ng.shade.duplicate()
		# The parts that came back get their items.
		for c in cells:
			if old_design.items.has(c):
				ship.fit_item(c, old_design.items[c] as String)
	ship.hp_lost = 0.0
	state.credits -= price
	return true
