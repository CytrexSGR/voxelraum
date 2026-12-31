class_name SubsystemWatch
extends Node
## Watches the subsystems of one body and says when one is lost (docs/plan-hangar.md, stage 2(a), track D). It takes a baseline of
## the subsystem anchors of a Ship or a pirate nest at attach time and after every build edit (`cells_edited`), and compares it with the
## grid after every damage tick (`voxels_changed`): an anchor cell that is gone is a lost subsystem. Inert on any other body.
##
## Players hear about it: "Your thrusters: 2 of 6 lost" for the player's own ship, "Target: shield generator destroyed" for the body the
## player aims at (`Subsystems.focus`), with a small blast at the spot. Who aimed at the lost anchor goes on to the next of its kind.

## A subsystem of `body` is gone: `kind` is a `Subsystems.Kind`, `idx` its anchor's grid index, `world_pos` where it stood.
signal lost(body: VoxelBody, kind: int, idx: int, world_pos: Vector3)

const NODE_NAME := "SubsystemWatch"
## Radius (m) of the blast that marks a lost subsystem.
const BLAST_M := 2.0
## Seconds a kind stays quiet after a notice.
const QUIET_S := 1.5

var body: VoxelBody

var _grid_ref: VoxelGrid
## Anchor grid index -> block id (the cell that has to stay for the subsystem to stand).
var _known := {}
## Kind -> number of anchors at the baseline.
var _total := {}
## Kind -> number lost since the baseline.
var _gone := {}
## The ship's design as last counted, kind -> number in it.
var _design_ref: VoxelGrid
var _planned := {}
## Kind -> seconds until the next notice may come; kind -> number lost while it waited.
var _quiet := {}
var _pending := {}


## Hooks a watch to `b` (one per body).
static func attach(b: VoxelBody) -> SubsystemWatch:
	if b == null:
		return null
	var have := b.get_node_or_null(NODE_NAME) as SubsystemWatch
	if have != null:
		return have
	var w := SubsystemWatch.new()
	w.body = b
	w.name = NODE_NAME
	w.set_process(false)
	w.set_physics_process(false)
	b.add_child(w)
	if w._wanted():
		b.voxels_changed.connect(w._on_voxels_changed)
		b.cells_edited.connect(w.rebaseline)
		w.rebaseline()
	return w


static func of(b: VoxelBody) -> SubsystemWatch:
	if b == null or not is_instance_valid(b):
		return null
	return b.get_node_or_null(NODE_NAME) as SubsystemWatch


## What can be a target and be shot apart: ships and pirate nests. Other stations are never a choice (a landmark's grid is not
## walked for nothing), asteroids and debris have no subsystems.
func _wanted() -> bool:
	return body is Ship or (body is NpcStation and (body as NpcStation).kind == NpcStation.Kind.NEST)


## Number of `kind` the body has when whole: at the baseline, or in the ship's design when that has more (a baseline taken by a
## build edit in the middle of a fight does not know what was shot off before).
func total(kind: int) -> int:
	_sync()
	var ship := body as Ship
	if ship != null and ship.design != null and ship.design != _design_ref:
		_design_ref = ship.design
		_planned.clear()
		for i in Subsystems.anchor_indices(_design_ref):
			var k := Subsystems.kind_of(_design_ref.cells[i])
			_planned[k] = (_planned.get(k, 0) as int) + 1
	return maxi(_total.get(kind, 0) as int, _planned.get(kind, 0) as int)


## Number of `kind` still standing.
func standing(kind: int) -> int:
	_sync()
	var n := 0
	for i: int in _known:
		if Subsystems.kind_of(_known[i] as int) == kind:
			n += 1
	return n


## Number of `kind` lost since the baseline.
func gone(kind: int) -> int:
	_sync()
	return _gone.get(kind, 0)


## Takes the grid as it is as the new baseline, without a word (build edits, repairs, a new grid).
func rebaseline() -> void:
	_known.clear()
	_total.clear()
	_gone.clear()
	_grid_ref = body.grid if body != null else null
	if _grid_ref == null:
		return
	var g := _grid_ref
	for i in Subsystems.anchor_indices(g):
		var id := g.cells[i]
		_known[i] = id
		var k := Subsystems.kind_of(id)
		_total[k] = (_total.get(k, 0) as int) + 1


## False on a body it does not watch (asteroids, debris).
func watching() -> bool:
	return _wanted()


## Padded grid indices of the anchors still standing, ascending: `Subsystems.anchor_indices` without the walk through the grid.
func anchors() -> PackedInt32Array:
	_sync()
	var out := PackedInt32Array()
	if _grid_ref == null:
		return out
	var cells := _grid_ref.cells
	for i: int in _known:   # filled ascending, and only ever erased from
		if cells[i] == (_known[i] as int):
			out.append(i)
	return out


## A replaced grid is a new baseline (a load, a rebuild).
func _sync() -> void:
	if body != null and body.grid != _grid_ref:
		rebaseline()


func _on_voxels_changed() -> void:
	if body == null or not is_instance_valid(body):
		return
	if body.grid != _grid_ref:
		rebaseline()
		return
	if _known.is_empty():
		return
	var cells := _grid_ref.cells
	var by_kind := {}
	var gone_idx: Array[int] = []
	for i: int in _known:
		if cells[i] != (_known[i] as int):
			gone_idx.append(i)
	if gone_idx.is_empty():
		return
	for i in gone_idx:
		var id: int = _known[i]
		var k := Subsystems.kind_of(id)
		_known.erase(i)
		_gone[k] = (_gone.get(k, 0) as int) + 1
		by_kind[k] = (by_kind.get(k, 0) as int) + 1
		var at := body.to_global(_local_of(i))
		_move_choices(i, k)
		lost.emit(body, k, i, at)
		if k != Subsystems.Kind.CORE and _heard():
			_blast(at)
	for k: int in by_kind:
		_notify(k, by_kind[k] as int)


func _local_of(i: int) -> Vector3:
	var c := _grid_ref.coords(i)
	return body.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * body.voxel_size


## Who had chosen the anchor `idx` of this body goes for the nearest one of that kind still standing, and for none after the last.
func _move_choices(idx: int, kind: int) -> void:
	var host := body.get_parent()
	if host == null:
		return
	for n in host.get_children():
		var s := n as Ship
		if s != null and s.target_sub == idx and Subsystems.focus(s) == body:
			s.target_sub = Subsystems.nearest_of(body, kind, s.com_world())


func _blast(at: Vector3) -> void:
	var cb := Combat.current
	if cb != null and is_instance_valid(cb):
		cb.exploded.emit(at, BLAST_M)


func _main() -> Main:
	var n: Node = self
	while n != null and not n is Main:
		n = n.get_parent()
	return n as Main


## True when the player is concerned: the body is his ship or the one he aims at. A dying ship has nothing left to tell.
func _heard() -> bool:
	var m := _main()
	if m == null or m.events == null or m.player == null or not is_instance_valid(m.player):
		return false
	var ship := body as Ship
	if ship != null and not ship.alive:
		return false
	return body == m.player or Subsystems.focus(m.player) == body


## One notice per kind: for the player's own ship and for his target. A kind that just spoke is quiet for
## `QUIET_S`; what is lost meanwhile comes as one notice when it ends, so a burst of thrusters is not a stack of toasts.
func _notify(kind: int, n_now: int) -> void:
	if kind == Subsystems.Kind.CORE:
		return
	if not _heard():
		return
	if (_quiet.get(kind, 0.0) as float) > 0.0:
		_pending[kind] = (_pending.get(kind, 0) as int) + n_now
		set_physics_process(true)
		return
	_send(kind, n_now)
	_quiet[kind] = QUIET_S
	set_physics_process(true)


func _send(kind: int, n: int) -> void:
	var m := _main()
	if body == m.player:
		var tot := total(kind)
		var left := standing(kind)
		m.events.notify.emit(Notifications.own_text(kind, tot - left, tot),
				WorldEvents.Level.DANGER if left <= 0 else WorldEvents.Level.WARN, "")
	else:
		m.events.notify.emit(Notifications.target_text(kind, n), WorldEvents.Level.INFO, "")


func _physics_process(delta: float) -> void:
	var busy := false
	for k: int in _quiet.keys():
		var q := (_quiet[k] as float) - delta
		if q > 0.0:
			_quiet[k] = q
			busy = true
			continue
		_quiet.erase(k)
		if _pending.has(k):
			var n: int = _pending[k]
			_pending.erase(k)
			if _heard():
				_send(k, n)
				_quiet[k] = QUIET_S
				busy = true
	if not busy:
		set_physics_process(false)
