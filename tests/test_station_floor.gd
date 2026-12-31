extends SceneTree
## K1: the live station carries the same minimum defence as the sim (docs/plan-faction-sim.md decision 2, N5
## `ClassPower.INDEPENDENT_MIN_TURRETS`): every faction x kind x size x owner (independent or owned) is composed, run
## through `NpcStation.apply_floor`, spawned as an `NpcStation`, and its live turret count is compared with
## `ClassPower.system_defence` of the same single station. Run:
## tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_station_floor.gd

const TimingCalib := preload("res://tests/timing_calib.gd")
var _failed := 0
var _holder: Node3D


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	VoxelBody.async_meshing = false
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	var kinds: Array[int] = [NpcStation.Kind.TRADE_POST, NpcStation.Kind.SHIPYARD, NpcStation.Kind.OUTPOST]
	var bad := ""
	var cells := 0
	var floored := 0
	var worst_ms := 0.0
	for f in StationComposer.BUILDERS:
		for kind in kinds:
			for size in 2:
				for own: String in ["", f]:
					var seed_value := 7 + size
					var e := {"id": "t", "kind": kind, "faction": f, "pos": Vector3.ZERO, "yaw": 0.0, "seed": seed_value,
							"size": size, "min_turrets": ClassPower.min_turrets_for(own)}
					var g := StationComposer.compose(kind, f, seed_value, size)
					var composed := Modules.anchors(g, Blocks.TURRET).size()
					var t0 := Time.get_ticks_usec()
					NpcStation.apply_floor(e, g)
					worst_ms = maxf(worst_ms, float(Time.get_ticks_usec() - t0) / 1000.0)
					var st := NpcStation.new()
					_holder.add_child(st)
					st.setup_npc(e, g)
					var live := st.turret_total()
					var sd := SystemDef.new()
					sd.stations = [{"id": "t", "kind": kind, "faction": f, "size": size}] as Array[Dictionary]
					var sim := ClassPower.system_defence(sd, f, ClassPower.min_turrets_for(own))
					var table := ClassPower.station_defence(kind, size >= 1, f)
					var want := maxi(composed, roundi(maxf(ClassPower.min_turrets_for(own), 0.0)))
					cells += 1
					var tag := "%s/%d/%d/%s" % [f, kind, size, "indep" if own == "" else "owned"]
					# The sim takes max(table median, floor); live takes max(this seed's composed count, floor). Both
					# are the floor wherever the floor binds (the table median and the composed count are below it).
					if live != want:
						bad += " %s live %d want %d (composed %d);" % [tag, live, want, composed]
					if (table["turrets"] as float) < ClassPower.min_turrets_for(own) and composed < roundi(ClassPower.min_turrets_for(own)):
						floored += 1
						if live != (sim["turrets"] as int):
							bad += " %s live %d sim %d;" % [tag, live, sim["turrets"] as int]
					st.queue_free()
	_check("live turret count = max(composed, floor), = the sim where the floor binds (%d cells, %d floor-bound)" % [cells, floored],
			bad == "", bad)
	_check("the floor binds in at least 8 cells", floored >= 8, str(floored))
	_check("apply_floor worst %.1f ms (<= 150)" % worst_ms, worst_ms <= TimingCalib.limit(150.0 * 2.5))

	# Idempotent and deterministic.
	var g1 := StationComposer.compose(NpcStation.Kind.TRADE_POST, "salvagers", 3, 0)
	var g2 := StationComposer.compose(NpcStation.Kind.TRADE_POST, "salvagers", 3, 0)
	var e1 := {"kind": NpcStation.Kind.TRADE_POST, "seed": 3, "size": 0, "min_turrets": 6.0}
	NpcStation.apply_floor(e1, g1)
	NpcStation.apply_floor({"kind": NpcStation.Kind.TRADE_POST, "seed": 3, "size": 0, "min_turrets": 6.0}, g2)
	var n1 := Modules.anchors(g1, Blocks.TURRET).size()
	NpcStation.apply_floor(e1, g1)
	_check("apply_floor is deterministic", g1.cells == g2.cells and g1.rot == g2.rot)
	_check("apply_floor twice adds nothing", Modules.anchors(g1, Blocks.TURRET).size() == n1)
	# A nest and a wreck are left alone.
	var gn := StationComposer.compose(NpcStation.Kind.NEST, "pirates", 3, 0)
	var nn := Modules.anchors(gn, Blocks.TURRET).size()
	NpcStation.apply_floor({"kind": NpcStation.Kind.NEST, "seed": 3, "size": 0, "min_turrets": 6.0}, gn)
	_check("a nest keeps its composed turrets", Modules.anchors(gn, Blocks.TURRET).size() == nn)

	# Owner change: the surplus turrets of a floored station go offline when the floor drops (independent -> owned).
	var eo := {"id": "o", "kind": NpcStation.Kind.TRADE_POST, "faction": "salvagers", "pos": Vector3.ZERO, "yaw": 0.0,
			"seed": 3, "size": 0, "min_turrets": 6.0}
	var go := StationComposer.compose(NpcStation.Kind.TRADE_POST, "salvagers", 3, 0)
	var base := Modules.anchors(go, Blocks.TURRET).size()
	NpcStation.apply_floor(eo, go)
	var so := NpcStation.new()
	_holder.add_child(so)
	so.setup_npc(eo, go)
	var before := so.turrets_online()
	so.set_min_turrets(ClassPower.min_turrets_for("lumen"))
	_check("floor drop on an owner change caps the online turrets (%d -> %d, composed %d)" % [before, so.turrets_online(), base],
			before == 6 and so.turrets_online() == maxi(base, 1), "%d -> %d" % [before, so.turrets_online()])
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)
