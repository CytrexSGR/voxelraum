class_name HangarSystem
extends Node3D
## Hangars of one body: launches drones at hostiles, takes them back, rebuilds lost ones (docs/plan-hangar.md, stage 2(a), track B).
## Track F landed the frozen signatures; this fills them in.
##
## One node per body (`Combat.dress`), inert (no processing) while the body has no hangar anchor. Every hangar anchor (HANGAR_S,
## HANGAR_M) is a bay with one slot per drone of its mix (data/combat/drones.json, D5); a slot is DOCKED (the drone sits in the bay, there is
## no node), OUT (a `Drone` flies) or REBUILD (it was lost, comes back after `drone_rebuild_s`, D1). Nothing is saved: a body that appears
## has full bays (D3).
## Rules: AUTO launches at hostiles within `drone_engage_m` of the body, DEFEND only after the body was hit, DOCK recalls and keeps them in
## (D2). Fighting goes on until `QUIET_S` seconds without a reason, then the drones are recalled. At most `drone_cap_world` drones are alive
## at once (D9). A lost bay re-homes its drones into another bay's free slot of the same kind, else they are adrift (D8).

enum Mode { AUTO, DEFEND, DOCK }

signal drone_launched(d: Drone)
signal drone_lost(d: Drone)
## The anchor cell (grid index) of a hangar that was destroyed.
signal hangar_lost(anchor_idx: int)

const NODE_NAME := "HangarSystem"
## Seconds between two launches of one system.
const LAUNCH_GAP_S := 0.5
## Seconds between two looks for hostiles.
const SCAN_S := 0.4
## Seconds without a reason to fight before the drones are recalled.
const QUIET_S := 8.0
## A drone this close to its bay mouth docks (m).
const DOCK_M := 8.0
## Launch speed relative to the carrier (m/s), and how far outside the mouth a drone appears (m).
const LAUNCH_SPEED := 14.0
const LAUNCH_OFFSET_M := 2.5
const NEAR_SLACK_M := 60.0

const SLOT_DOCKED := 0
const SLOT_OUT := 1
const SLOT_REBUILD := 2

var body: VoxelBody
var mode: int = Mode.AUTO

var _bays: Dictionary = {}       # anchor idx -> Bay
var _dirty := true
var _scan_t := 0.0
var _alert_t := 1.0e9            # seconds since the last reason to fight
var _launch_t := 0.0
var _rr := 0
var _seen_hp_lost := 0.0
var _combat: Combat = null


class Slot extends RefCounted:
	var kind := ""
	var state := 0
	var drone: Drone = null
	var t := 0.0


class Bay extends RefCounted:
	var idx := -1
	var block := 0
	var slots: Array[Slot] = []


## Hooks a hangar system to `b` (one per body, found again by `of`); it only comes alive while the body has a hangar anchor.
static func attach(b: VoxelBody) -> HangarSystem:
	if b == null:
		return null
	var have := of(b)
	if have != null:
		return have
	var h := HangarSystem.new()
	h.body = b
	h.name = NODE_NAME
	h.set_process(false)
	h.set_physics_process(false)
	b.add_child(h)
	h._bind()
	return h


## The hangar system of `b`, null when it has none (or `b` is null).
static func of(b: VoxelBody) -> HangarSystem:
	if b == null or not is_instance_valid(b):
		return null
	return b.get_node_or_null(NODE_NAME) as HangarSystem


## Whether `c` still counts as a carrier: in the tree, not marked for deletion, a ship that is alive, a station condition above zero,
## a hull that is not empty.
static func carrier_alive(carrier: Variant) -> bool:
	# Untyped on purpose: a typed parameter raises an error before the body runs when the carrier was freed.
	if carrier == null or not is_instance_valid(carrier):
		return false
	var c := carrier as VoxelBody
	if c == null or c.is_queued_for_deletion() or c.grid == null or c.grid.count == 0:
		return false
	var s := c as Ship
	if s != null:
		return s.alive
	if "hp_pool" in c:
		return (c.get("hp_pool") as float) > 0.0
	return true


func _bind() -> void:
	if not body.voxels_changed.is_connected(_on_damage):
		body.voxels_changed.connect(_on_damage)
	if not body.cells_edited.is_connected(_mark_dirty):
		body.cells_edited.connect(_mark_dirty)
	if body.has_signal("factory_changed") and not body.is_connected("factory_changed", _mark_dirty):
		body.connect("factory_changed", _mark_dirty)
	_mark_dirty()


func _exit_tree() -> void:
	if _combat != null and is_instance_valid(_combat) and _combat.hit_landed.is_connected(_on_hit_landed):
		_combat.hit_landed.disconnect(_on_hit_landed)
	_combat = null


## A damage tick: only a lost hangar is a reason to read the bays again.
func _on_damage() -> void:
	if body.lost_any(Modules.family_ids(Blocks.HANGAR_S)):
		_mark_dirty()


func _mark_dirty() -> void:
	_dirty = true
	if not is_physics_processing() and (not _bays.is_empty() or _hangar_cells() > 0):
		set_physics_process(true)


func _hangar_cells() -> int:
	var g := body.grid if body != null and is_instance_valid(body) else null
	if g == null:
		return 0
	return g.count_of(Blocks.HANGAR_S) + g.count_of(Blocks.HANGAR_M)


func set_mode(m: int) -> void:
	mode = clampi(m, Mode.AUTO, Mode.DOCK)


## Drones the hangars of the body hold in all (docked, flying and being rebuilt).
func capacity() -> int:
	_sync_now()
	var n := 0
	for k: Variant in _bays:
		n += (_bays[k] as Bay).slots.size()
	return n


## Drones sitting in their bays.
func docked() -> int:
	_sync_now()
	return _count(SLOT_DOCKED)


## Drones that are flying (adrift ones are not counted: they belong to no bay any more).
func out() -> Array[Drone]:
	_sync_now()
	var r: Array[Drone] = []
	for k: Variant in _bays:
		for s in (_bays[k] as Bay).slots:
			if s.state == SLOT_OUT and s.drone != null and is_instance_valid(s.drone):
				r.append(s.drone)
	return r


## Slots waiting for their drone to be rebuilt.
func rebuilding() -> int:
	_sync_now()
	return _count(SLOT_REBUILD)


## Anchor cells (grid indices) of the bays, ascending.
func bays() -> PackedInt32Array:
	_sync_now()
	var r := PackedInt32Array()
	for k: Variant in _bays:
		r.append(k as int)
	r.sort()
	return r


## World position of the open top face of the bay at anchor `idx`; the body's position when there is no such bay.
func mouth_world(idx: int) -> Vector3:
	if body == null or not is_instance_valid(body) or body.grid == null or idx < 0 or idx >= body.grid.cells.size() or body.grid.cells[idx] == 0:
		return body.global_position if body != null and is_instance_valid(body) else Vector3.ZERO
	var g := body.grid
	var id := g.cells[idx]
	var rot := g.rot[idx]
	var centre := body.origin_offset + (Vector3(g.coords(idx)) + Vector3(0.5, 0.5, 0.5)) * body.voxel_size
	return body.to_global(centre + Modules.bay_mouth(id, rot) * body.voxel_size)


## Unit vector out of the bay at anchor `idx` in world space (the local +Y axis of the hangar).
func mouth_dir(idx: int) -> Vector3:
	if body == null or not is_instance_valid(body) or body.grid == null or idx < 0 or idx >= body.grid.cells.size() or body.grid.cells[idx] == 0:
		return Vector3.UP
	var up := Vector3(Modules.rotate(body.grid.rot[idx], Vector3i.UP))
	return (body.global_basis * up).normalized()


func _count(state: int) -> int:
	var n := 0
	for k: Variant in _bays:
		for s in (_bays[k] as Bay).slots:
			if s.state == state:
				n += 1
	return n


func _sync_now() -> void:
	if _dirty and body != null and is_instance_valid(body):
		_sync()


# --- bays ------------------------------------------------------------------------------

## Reads the hangar anchors of the grid: new ones get full bays (D3), vanished ones are lost. A torn-off chunk is
## wreckage: the hangar on it has no drones.
func _sync() -> void:
	_dirty = false
	var found: Dictionary = {}
	var g := body.grid if body != null and is_instance_valid(body) else null
	if g != null and not body.is_debris and _hangar_cells() > 0:
		for i in Modules.anchors(g, Blocks.HANGAR_S):
			found[i] = g.cells[i]
	var lost: Array[Bay] = []
	for k: Variant in _bays.keys():
		var bay := _bays[k] as Bay
		if not found.has(k) or found[k] != bay.block:
			lost.append(bay)
			_bays.erase(k)
	for k: Variant in found:
		if _bays.has(k):
			continue
		var nb := Bay.new()
		nb.idx = k as int
		nb.block = found[k] as int
		for kind in Drone.mix(Modules.mount_key(nb.block)):
			var s := Slot.new()
			s.kind = kind
			s.state = SLOT_DOCKED
			nb.slots.append(s)
		_bays[nb.idx] = nb
	var adrift: Array[Drone] = []
	for bay in lost:
		for s in bay.slots:
			if s.state == SLOT_OUT and s.drone != null and is_instance_valid(s.drone) and s.drone.alive:
				adrift.append(s.drone)
		hangar_lost.emit(bay.idx)
	for d in adrift:
		_rehome(d)
	set_physics_process(not _bays.is_empty())


## A drone whose bay is gone takes a free slot (one being rebuilt) of its kind in another bay, else it is adrift (D8).
func _rehome(d: Drone) -> void:
	var keys := _bays.keys()
	keys.sort()
	for k: Variant in keys:
		for s in (_bays[k] as Bay).slots:
			if s.state == SLOT_REBUILD and s.kind == d.kind:
				s.state = SLOT_OUT
				s.drone = d
				d.bay_idx = k as int
				return
	d.orphaned = true
	d.home = null
	d.bay_idx = -1


# --- the tick --------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if body == null or not is_instance_valid(body):
		return
	if _dirty:
		_sync()
	if _bays.is_empty():
		return
	if _combat == null:
		_combat = Combat.current
		if _combat != null:
			_combat.hit_landed.connect(_on_hit_landed)
	_alert_t += delta
	_launch_t -= delta
	_scan_t -= delta
	var hp_lost := body.hp_lost
	if hp_lost > _seen_hp_lost + 1e-4:
		_alert_t = 0.0 if mode != Mode.DOCK else _alert_t
	_seen_hp_lost = hp_lost
	if _scan_t <= 0.0:
		_scan_t = SCAN_S
		if mode == Mode.AUTO and _hostile_near():
			_alert_t = 0.0
	# The jump tunnel hangs the player's ship under Main with nothing around it: no drone starts there, and the old
	# alert does not follow into the new system.
	if body.get_parent() is Main:
		_alert_t = 1.0e9
	_tick_rebuild(delta)
	var fight := mode != Mode.DOCK and _alert_t < QUIET_S and carrier_alive(body)
	if fight and _launch_t <= 0.0 and _count(SLOT_DOCKED) > 0:
		_launch_t = LAUNCH_GAP_S
		_launch_one()
	_tick_flights(fight)


func _on_hit_landed(_source: Node, target: VoxelBody, _layer: int, _amount: float, _pos: Vector3) -> void:
	if target == body and mode != Mode.DOCK:
		_alert_t = 0.0


## True when a hostile ship is within `drone_engage_m` of the body.
func _hostile_near() -> bool:
	var root := body.get_parent()
	if root == null or not body.is_inside_tree():
		return false
	var me := Combat.team_of(body)
	if me < 0:
		me = Teams.PLAYER
	var reach := Tuning.g().drone_engage_m
	var ti := TargetIndex.of(root)
	var c := body.com_world()
	for i in ti.near(c, reach + NEAR_SLACK_M):
		var v: Variant = ti.ships[i]   # the frame's index: a ship in it may be freed by now
		if not is_instance_valid(v):
			continue
		var s := v as Ship
		if s == body or not s.alive or s.grid == null:
			continue
		if Teams.hostile(me, s.team) and Escape.targetable(s) and c.distance_to(s.com_world()) <= reach:
			return true
	return false


## Counts the rebuild timers down; a drone comes back when the time is up and the carrier's owner can pay.
func _tick_rebuild(delta: float) -> void:
	for k: Variant in _bays:
		for s in (_bays[k] as Bay).slots:
			if s.state != SLOT_REBUILD:
				continue
			s.t -= delta
			if s.t <= 0.0 and _pay():
				s.state = SLOT_DOCKED
				s.t = 0.0


## `drone_rebuild_cost` (item -> units) from the storage of a station carrier; a free rebuild (the default, D1) or a carrier without a
## storage always pays.
func _pay() -> bool:
	var cost := Tuning.g().drone_rebuild_cost
	var st := body as Station
	return cost.is_empty() or st == null or st.pay(cost)


## Recall or release the flying drones, and dock the ones that reached their bay.
func _tick_flights(fight: bool) -> void:
	for k: Variant in _bays:
		var bay := _bays[k] as Bay
		var mouth := Vector3.ZERO
		var have_mouth := false
		for s in bay.slots:
			if s.state != SLOT_OUT:
				continue
			var d := s.drone
			if d == null or not is_instance_valid(d) or not d.alive:
				continue
			d.recall = not fight
			if d.recall:
				if not have_mouth:
					mouth = mouth_world(bay.idx)
					have_mouth = true
				if d.global_position.distance_to(mouth) <= DOCK_M:
					_dock(s)


func _dock(s: Slot) -> void:
	var d := s.drone
	s.drone = null
	s.state = SLOT_DOCKED
	if d != null and is_instance_valid(d):
		d.home = null
		d.recall = false
		d.queue_free()


## One docked drone leaves, from the bay that has most left (round robin among equals); false when the world cap is full.
func _launch_one() -> bool:
	if Drone.alive_count(self) >= Tuning.g().drone_cap_world:
		return false
	var keys := _bays.keys()
	keys.sort()
	var best: Slot = null
	var best_bay: Bay = null
	var best_n := 0
	for j in keys.size():
		var bay := _bays[keys[(j + _rr) % keys.size()]] as Bay
		var n := 0
		var first: Slot = null
		for s in bay.slots:
			if s.state == SLOT_DOCKED:
				n += 1
				if first == null:
					first = s
		if n > best_n:
			best_n = n
			best = first
			best_bay = bay
	if best == null:
		return false
	_rr += 1
	var parent := body.get_parent()
	if parent == null or not body.is_inside_tree():
		return false
	var dir := mouth_dir(best_bay.idx)
	var up_ref := body.global_basis.z if absf(dir.dot(body.global_basis.z)) < 0.9 else body.global_basis.x
	var basis := Basis.looking_at(dir, up_ref).orthonormalized()
	var pos := mouth_world(best_bay.idx) + dir * LAUNCH_OFFSET_M
	var d := Drone.spawn(parent, body, best.kind, Transform3D(basis, pos), body.linear_velocity + dir * LAUNCH_SPEED)
	if d == null:
		return false
	d.home = self
	d.bay_idx = best_bay.idx
	best.state = SLOT_OUT
	best.drone = d
	for o in out():
		if o != d:
			d.add_collision_exception_with(o)
			o.add_collision_exception_with(d)
	d.died.connect(_on_drone_died.bind(d))
	d.tree_exiting.connect(_on_drone_exit.bind(d))
	drone_launched.emit(d)
	return true


func _slot_of(d: Drone) -> Slot:
	for k: Variant in _bays:
		for s in (_bays[k] as Bay).slots:
			if s.drone == d:
				return s
	return null


func _on_drone_died(d: Drone) -> void:
	var s := _slot_of(d)
	if s == null:
		return
	s.drone = null
	s.state = SLOT_REBUILD
	s.t = Tuning.g().drone_rebuild_s
	drone_lost.emit(d)


## A flying drone that leaves the tree alive (the system root was taken out for a jump, the body was freed) was not lost: its slot is
## full again, and the node goes, because a slot-less drone that came back with the root would fly on for ever (nothing recalls it, and
## the bays launch a full set on top).
func _on_drone_exit(d: Drone) -> void:
	var s := _slot_of(d)
	if s == null:
		return
	s.drone = null
	s.state = SLOT_DOCKED
	if is_instance_valid(d):
		d.home = null
		d.recall = false
		if not d.is_queued_for_deletion():
			d.queue_free()
