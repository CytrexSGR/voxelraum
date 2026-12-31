class_name ModuleHealth
extends RefCounted
## A module can not be taken apart (docs/plan-models.md, "A module breaks as a whole"): it has hit points as a whole and
## breaks as a whole. The grid stays the only state: the cells of a module all show the same share of their hit points,
## the anchor's share is the module's. What one hit deals to the cells of a module is gathered here while `VoxelBody`
## walks the hit, and taken from that share at its end. One instance per body, made at the first hit on a module and
## dropped after an edit, so no hit searches the grid.

## What a hit on a cell that is not the anchor counts for. The module has the anchor block's hit points: before, a module
## died with its anchor and nothing else, and at a fifth raids on turrets and aimed fire both take about as long as then
## (docs/decisions.md). A one cell module is the block itself.
const SIDE := 0.2

## Per block id: 1 = may be a cell of a module (the cheap test of the damage loops).
static var PART := _part_table()

var _anchor_of := {}  # cell index -> anchor cell index
var _cells := {}      # anchor cell index -> PackedInt32Array of its cells
var _squares := {}    # anchor cell index -> sum of the squared damage a blast of the running hit dealt
var _line := {}       # anchor cell index -> damage a kinetic line of the running hit left in it


static func _part_table() -> PackedByteArray:
	var t := PackedByteArray()
	t.resize(256)
	for a in Modules.anchor_ids():
		for id in Modules.footprint_ids(a):
			t[id] = 1
	return t


func _init(g: VoxelGrid) -> void:
	for id in Modules.anchor_ids():
		var a := g.cells.find(id)
		while a >= 0:
			var own := PackedInt32Array()
			for c in Modules.module_cells(g, g.coords(a)):
				var i := g.index(c.x, c.y, c.z)
				own.append(i)
				_anchor_of[i] = a
			_cells[a] = own
			a = g.cells.find(id, a + 1)


## The anchor of the module cell `i` belongs to, -1 for a plain cell.
func anchor_of(i: int) -> int:
	return _anchor_of.get(i, -1)


func cells(a: int) -> PackedInt32Array:
	return _cells[a]


## A blast dealt `dealt` damage to the cell `i` of the module at `a`. The cells of one blast count as the root of the sum
## of their squares: more than the worst hit cell, far less than all of them added up.
func blast(a: int, i: int, dealt: float) -> void:
	var d := dealt * _weight(a, i)
	_squares[a] = (_squares.get(a, 0.0) as float) + d * d


## Damage a kinetic line can still spend on the cell `i` before the module at `a` breaks.
func rest(g: VoxelGrid, a: int, i: int) -> float:
	return maxf(g.hp[a] - (_line.get(a, 0.0) as float), 0.0) / _weight(a, i)


## A kinetic line spent `dealt` damage on the cell `i` of the module at `a`, one cell after the other.
func line(a: int, i: int, dealt: float) -> void:
	_line[a] = (_line.get(a, 0.0) as float) + dealt * _weight(a, i)


## The modules the running hit reached.
func reached() -> Array:
	return _squares.keys() if _line.is_empty() else _line.keys()


## Ends the hit for the module at `a` and returns the share of its hit points that is left (0 = it breaks).
func take(g: VoxelGrid, a: int) -> float:
	var dealt := sqrt(_squares.get(a, 0.0) as float) + (_line.get(a, 0.0) as float)
	_squares.erase(a)
	_line.erase(a)
	var left := (g.hp[a] - dealt) / Blocks.HP[g.cells[a]]
	return left if left > 1e-6 else 0.0


static func _weight(a: int, i: int) -> float:
	return 1.0 if i == a else SIDE
