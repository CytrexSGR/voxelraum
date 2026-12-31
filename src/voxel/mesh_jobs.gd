class_name MeshJobs
extends RefCounted
## Result queue of one VoxelBody's chunk jobs. Workers push, the main thread takes.
## `run` is the only code executed on worker threads: it reads its snapshot and nothing else.

var _mutex := Mutex.new()
var _results: Array[Dictionary] = []


static func run(jobs: MeshJobs, snap: MeshSnap, ci: int, epoch: int, level: int, vs: float, off: Vector3, want_faces: bool, want_boxes: bool, role_layer := PackedInt32Array()) -> void:
	jobs.push(compute(snap, ci, epoch, level, vs, off, want_faces, want_boxes, role_layer))


## Pure function of the snapshot (and the per-role tile layers of the body's faction kit); also used
## synchronously.
static func compute(snap: MeshSnap, ci: int, epoch: int, level: int, vs: float, off: Vector3, want_faces: bool, want_boxes: bool, role_layer := PackedInt32Array()) -> Dictionary:
	var t0 := Time.get_ticks_usec()
	var out := {"ci": ci, "epoch": epoch, "level": level}
	var res := VoxelMesher.build_snap(snap.seen(), vs, off, false, role_layer)
	if want_faces and not res.is_empty():
		res["faces"] = VoxelMesher.collision_faces_snap(snap, vs, off)
	elif want_faces and not snap.hidden.is_empty():
		out["faces"] = VoxelMesher.collision_faces_snap(snap, vs, off)  # only modelled cells: nothing to see, still solid
	out["res"] = res
	if want_boxes:
		out["boxes"] = VoxelMesher.boxes_snap(snap)
	out["ms"] = float(Time.get_ticks_usec() - t0) * 0.001
	return out


func push(r: Dictionary) -> void:
	_mutex.lock()
	_results.append(r)
	_mutex.unlock()


func take() -> Array[Dictionary]:
	_mutex.lock()
	var r := _results
	_results = []
	_mutex.unlock()
	return r
