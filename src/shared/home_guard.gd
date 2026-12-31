class_name HomeGuard
extends Node
## Home cannot be lost (docs/plan-server.md, section 5): 120 s after the station is gone (its core, or its last cell) it
## stands again, free, with the storage and settings it had. Also what the world asks of home while it stands: no raid
## on its own, raids by the base's worth, a factory that stops at its ceilings.
## Lane C's file; `SharedWorld` adds it as its child and calls `setup` once the design is there.

## Cells a body sat in at the rebuild are tried again this often, this many times.
const RETRY_S := 5.0
const RETRIES := 24

var main: Main

var _after_s := 0.0
var _ceiling: Dictionary = {}
var _lost := false
var _left := 0.0                  # seconds until the rebuild
var _held: Array[Vector3i] = []   # design cells (stable frame) the rebuild could not fill
var _retry_s := 0.0
var _retries := 0


func setup(m: Main) -> void:
	main = m
	var rules := WorldGate.rules()
	_after_s = (rules["home"] as Dictionary)["rebuild_after_s"] as float
	_ceiling = ((rules["store"] as Dictionary)["factory_ceiling"] as Dictionary).duplicate()
	m.raid.peaceful = true
	m.raid.world_rule = true
	# The design is `SharedWorld`'s to record, once, when the world is made: a loaded station here may be damaged.
	if is_instance_valid(m.station):
		_watch(m.station)


## Seconds until the lost home stands again, 0 while it stands.
func back_in_s() -> float:
	return _left


func _watch(st: Station) -> void:
	st.ceiling = _ceiling
	st.tree_exiting.connect(_on_body_exiting)


## The body frees itself with its last cell. The save keeps the station as it is now: what a new one is built from.
func _on_body_exiting() -> void:
	if is_instance_valid(main.station) and main.station.is_queued_for_deletion():
		main.save.capture()


func _physics_process(delta: float) -> void:
	if main == null or main.home_keeper.away:
		return
	var st := main.station
	if is_instance_valid(st) and not st.is_queued_for_deletion() and st.is_alive():
		_lost = false
		_left = 0.0
		_mend(delta)
		return
	if not _lost:
		_lost = true
		_left = _after_s
	_left = maxf(_left - delta, 0.0)
	if _left == 0.0:
		rebuild()


## Free; the station only. Through `VoxelBody.place_cells`, or a new body when the last cell is gone.
func rebuild() -> void:
	var st := main.station
	if not is_instance_valid(st) or st.is_queued_for_deletion():
		st = _new_body()
	if st != null:
		st.restore_core()
	if st == null or not st.is_alive():
		_left = RETRY_S
		return
	_restore(st)
	main.home_keeper.forgive()
	main.raid._revive()
	main.station_restored()
	_held = _missing(st)
	_retries = RETRIES
	_retry_s = RETRY_S


func _restore(st: Station) -> void:
	var was := st.free_build
	st.free_build = true
	RaidRepair.restore(st, main.raid_log, null)   # no build mode: it would skip locked blocks of the design
	st.free_build = was


## Design cells that stand empty, in the stable frame.
func _missing(st: Station) -> Array[Vector3i]:
	var off := BuildUndo.offset_of(st)
	var out: Array[Vector3i] = []
	for s: Vector3i in st.design:
		var c := s - off
		if st.grid.get_at(c.x, c.y, c.z) == 0:
			out.append(s)
	return out


func _mend(delta: float) -> void:
	if _held.is_empty() or _retries <= 0:
		return
	_retry_s -= delta
	if _retry_s > 0.0:
		return
	_retry_s = RETRY_S
	_retries -= 1
	_restore(main.station)
	var still := _missing(main.station)
	_held.assign(_held.filter(func(s: Vector3i) -> bool: return still.has(s)))


## A new station from the saved one (`state.home`) and its design, core in place, wired where the old one was.
func _new_body() -> Station:
	main.save.capture()
	var saved := SaveGame.restore_station(main.state)
	if saved.is_empty():
		push_error("HomeGuard: no saved station to build from")
		return null
	var st := Station.new()
	st.free_build = main.state.creative
	main._world.add_child(st)
	_set_core(saved)
	SaveGame.apply_station(st, saved)
	st.keep_design(saved["design"] as Dictionary)
	st.reset_physics_interpolation()
	main._attach_station(st)
	_watch(st)
	main.raid.station = st
	main.raid_log.turrets = main.turrets
	main.save.station = st
	main.build.station = st
	BuildMode.apply_style(st, main.state, "station")
	main.hud.station = st
	main.station_panel.station = st
	if main.home_keeper.station != null:
		main.home_keeper.station = st
	return st


## Writes the design's core into the saved (empty) grid: a body without a cell would have no shape.
func _set_core(saved: Dictionary) -> void:
	var g := saved["grid"] as VoxelGrid
	var vs := saved["voxel_size"] as float
	var o := (saved["origin_offset"] as Vector3) / vs
	var off := Vector3i(floori(o.x + 0.001), floori(o.y + 0.001), floori(o.z + 0.001))   # as BuildUndo.offset_of
	var fix := RaidReport.fix_unpack(saved["design"] as Dictionary)
	if fix.is_empty():
		return
	var at := fix["cells"] as PackedInt32Array
	var ids := fix["ids"] as PackedByteArray
	var rots := fix["rots"] as PackedByteArray
	var paints := fix["paints"] as PackedByteArray
	for k in ids.size():
		var c := Vector3i(at[k * 3], at[k * 3 + 1], at[k * 3 + 2]) - off
		if ids[k] == Blocks.CORE and g.inside(c.x, c.y, c.z):
			g.set_at(c.x, c.y, c.z, Blocks.CORE, Blocks.default_shade(Blocks.CORE), rots[k], paints[k])
