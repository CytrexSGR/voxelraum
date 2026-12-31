extends SceneTree
## Inspector Showroom (docs/plan-day-inspector.md I1): catalog from the data, blueprints, layout maths, ruler marks and the
## page on the stage (presets, ruler, picking, info rows, clear, turntable, compare, persistence).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_inspector_showroom.gd

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame
	await process_frame


## Waits `sec` of wall time (the turntable runs on real time; --fixed-fps makes the frame clock faster than that).
func _wall(sec: float) -> void:
	var t0 := Time.get_ticks_msec()
	while float(Time.get_ticks_msec() - t0) < sec * 1000.0:
		await process_frame


func _run() -> void:
	await process_frame
	if OS.get_environment("XDG_DATA_HOME") == "":
		print("FAIL setup: XDG_DATA_HOME must point at a scratch dir")
		quit(1)
		return
	_test_catalog()
	_test_blueprint()
	_test_layout()
	_test_ruler_marks()
	_test_ruler_thinning()
	_test_label_layout()
	await _test_page()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- catalog -----------------------------------------------------------------------------------------------

func _test_catalog() -> void:
	var all := ShowroomCatalog.entries()
	var ids := {}
	var dup := ""
	for e in all:
		if ids.has(e["id"]):
			dup = e["id"] as String
		ids[e["id"]] = true
	_check("catalog: ids are unique", dup == "", dup)
	_check("catalog: groups are Ships, Stations, Gates, Wrecks, Player", _groups_ok(all))
	var classes_seen := {}
	for f in Factions.all():
		var ships := 0
		for e in all:
			if e["kind"] == "ship" and e["faction"] == f.id:
				ships += 1
				classes_seen[e["class"]] = true
				var cd := ShipClasses.get_def(e["class"] as String)
				var flies := f.ship_classes.has(e["class"] as String) if f.ship_classes.size() > 0 else (cd != null and cd.factions.has(f.id))
				_check("catalog: %s flies %s" % [f.id, e["class"]], flies)
		_check("catalog: %s has at least one ship entry" % f.id, ships > 0)
		for cid in f.ship_classes:
			_check("catalog: %s lists its class %s" % [f.id, cid], ids.has("ship:%s:%s" % [cid, f.id]))
		for k in f.station_kinds:
			var n := 0
			var small := false
			var large := false
			for e in all:
				if e["kind"] == "station" and e["faction"] == f.id and (e["variant"] as int) == k:
					n += 1
					small = small or (e["size"] as int) == 0
					large = large or (e["size"] as int) == 1
			if k == NpcStation.Kind.NEST:
				_check("catalog: %s has the nest" % f.id, n >= 1)
			else:
				_check("catalog: %s station kind %d in small and large" % [f.id, k], small and large and n == 2, str(n))
		var stations := 0
		for e in all:
			if e["kind"] == "station" and e["faction"] == f.id:
				stations += 1
		var expect := 0
		for k in f.station_kinds:
			expect += 1 if k == NpcStation.Kind.NEST else 2
		_check("catalog: %s has exactly the stations its data lists" % f.id, stations == expect, "%d vs %d" % [stations, expect])
	for c in ShipClasses.all():
		_check("catalog: class %s appears for at least one faction" % c.id, classes_seen.has(c.id))
	for sec in SystemContent.WRECK_SECTIONS:
		_check("catalog: wreck %s listed" % sec, ids.has("wreck:" + sec))
	for f in Factions.all():
		for st in ShowroomCatalog.GATE_STATES:
			_check("catalog: gate %s %s" % [f.id, st], ids.has("gate:%s:%s" % [f.id, st]))
	_check("catalog: player starter ship and home station", ids.has("player:ship") and ids.has("player:station"))
	var lumen := Factions.get_def("lumen")
	if lumen != null:
		var kinds := {}
		for e in all:
			if e["kind"] == "station" and e["faction"] == "lumen":
				kinds[e["variant"]] = true
		_check("catalog: Lumen stations follow the data (kinds %s)" % str(lumen.station_kinds), kinds.size() == lumen.station_kinds.size())
	var pre := ShowroomCatalog.preset_player_vs_classes()
	_check("presets: your ship next to every class", pre.size() == 1 + ShipClasses.all().size() and (pre[0]["id"] as String) == "player:ship", str(pre.size()))
	var cap := ShowroomCatalog.preset_class_everywhere("capital")
	var only_ok := true
	for e in cap:
		only_ok = only_ok and ShipClasses.get_def("capital").factions.has(e["faction"] as String)
	_check("presets: capital of every faction only where flown", not cap.is_empty() and only_ok, str(cap.size()))
	_check("presets: every station kind is the sum of the faction presets", ShowroomCatalog.preset_every_station().size() == _station_count())


func _groups_ok(all: Array[Dictionary]) -> bool:
	var rank := -1
	for e in all:
		var r := ShowroomCatalog.GROUPS.find(e["group"] as String)
		if r < 0 or r < rank:
			return false
		rank = r
	return true


func _station_count() -> int:
	var n := 0
	for f in Factions.all():
		for k in f.station_kinds:
			n += 1 if k == NpcStation.Kind.NEST else 2
	return n


# --- blueprint ---------------------------------------------------------------------------------------------

func _test_blueprint() -> void:
	Fleet.warm_up()
	StationComposer.warm_up()
	var e := ShowroomCatalog.find("ship:corvette:shipwrights")
	var a := ShowroomCatalog.blueprint(e, 1, false)
	var b := ShowroomCatalog.blueprint(e, 1, false)
	_check("blueprint: same seed gives the same grid count", (a["grid"] as VoxelGrid).count == (b["grid"] as VoxelGrid).count and (a["grid"] as VoxelGrid).count > 0)
	var p := ShowroomCatalog.blueprint(e, 1, true)
	_check("blueprint: procedural=true gives source procedural", (p["source"] as String) == "procedural", str(p["source"]))
	_check("blueprint: procedural carries the loadout report", p.has("loadout_report") and p.has("report"))
	var st := ShowroomCatalog.blueprint(ShowroomCatalog.find("station:nest:pirates"), 1, false)
	_check("blueprint: the nest composes", (st["grid"] as VoxelGrid).count > 1000, str((st["grid"] as VoxelGrid).count))
	var w := ShowroomCatalog.blueprint(ShowroomCatalog.find("wreck:" + SystemContent.WRECK_SECTIONS[0]), 1, false)
	_check("blueprint: a wreck composes", (w["grid"] as VoxelGrid).count > 0)
	var g := ShowroomCatalog.blueprint(ShowroomCatalog.find("gate:lumen:open"), 1, false)
	_check("blueprint: a gate composes", (g["grid"] as VoxelGrid).count > 0)
	var pl := ShowroomCatalog.blueprint(ShowroomCatalog.find("player:ship"), 1, false)
	_check("blueprint: the starter ship", (pl["grid"] as VoxelGrid).count > 0 and (pl["source"] as String) == "built-in")


# --- layout ------------------------------------------------------------------------------------------------

func _test_layout() -> void:
	var items: Array[Dictionary] = [
		{"size": Vector3(10, 4, 40), "length": 40.0},
		{"size": Vector3(6, 3, 12), "length": 12.0},
		{"size": Vector3(30, 20, 120), "length": 120.0},
		{"size": Vector3(2, 2, 3), "length": 3.0},
	]
	var lay := ShowroomLayout.lineup(items)
	var slots := lay["slots"] as Array[Dictionary]
	_check("layout: one slot per item", slots.size() == 4)
	var order := ShowroomLayout.order(items)
	var sorted_ok := true
	for k in range(1, order.size()):
		sorted_ok = sorted_ok and (slots[order[k]]["x0"] as float) >= (slots[order[k - 1]]["x1"] as float)
	_check("layout: sorted by length, left to right", sorted_ok and order == [3, 1, 0, 2], str(order))
	var overlap := false
	var gap_ok := true
	for k in range(1, order.size()):
		var a := slots[order[k - 1]]
		var b := slots[order[k]]
		var gap := (b["x0"] as float) - (a["x1"] as float)
		overlap = overlap or gap < 0.0
		var want := ShowroomLayout.gap_between(items[order[k - 1]], items[order[k]])
		gap_ok = gap_ok and absf(gap - want) < 0.001 and gap >= 4.0 - 0.001
	_check("layout: no two items overlap", not overlap)
	_check("layout: gap is 0.3 x the larger extent, at least 4 m", gap_ok)
	var bottoms_ok := true
	for i in items.size():
		var c := slots[i]["centre"] as Vector3
		bottoms_ok = bottoms_ok and absf(c.y - (items[i]["size"] as Vector3).y * 0.5) < 0.001
	_check("layout: bottoms on y = 0", bottoms_ok)
	_check("layout: total width = sum of widths + gaps", absf((lay["width"] as float) - ShowroomLayout.expected_width(items)) < 0.001, str(lay["width"]))
	var first := slots[order[0]]
	_check("layout: starts at x = 0", absf(first["x0"] as float) < 0.001)
	var many: Array[Dictionary] = []
	for i in 14:
		many.append({"size": Vector3(8, 4, 20 + i), "length": 20.0 + i})
	var gl := ShowroomLayout.grid(many, 5)
	var gs := gl["slots"] as Array[Dictionary]
	var rows := {}
	for s in gs:
		rows[snappedf((s["centre"] as Vector3).z, 0.01)] = true
	_check("layout: grid mode makes rows of N", rows.size() == 3, str(rows.size()))


## The text of every item label of the lineup.
func _label_texts(page: ShowroomPage) -> Array[String]:
	var out: Array[String] = []
	if page.labels != null:
		for t in page.labels.texts():
			if t.contains("blocks"):
				out.append(t)
	return out


## Every "seed N" in the labels names the seed a body of the lineup really has (and every such seed has a label).
func _tags_match_seeds(page: ShowroomPage) -> bool:
	var want := PackedStringArray()
	for sh in page.shown:
		want.append("seed %d" % ((((sh["body"] as VoxelBody).get_meta("showroom")) as Dictionary)["seed"] as int))
	var texts := _label_texts(page)
	if texts.size() != want.size():
		return false
	for w in want:
		if not texts.any(func(t: String) -> bool: return t.ends_with(w)):
			return false
	return true


func _test_label_layout() -> void:
	# 20 anchors in one row, closer together than a label is wide: a staggered stack, nothing overlaps, all inside
	var anchors := PackedVector2Array()
	var sizes := PackedVector2Array()
	for i in 20:
		anchors.append(Vector2(500.0 + i * 25.0, 600.0))
		sizes.append(Vector2(150.0, 44.0))
	var area := Rect2(400, 60, 1100, 760)
	var rs := ShowroomLabelLayout.place(anchors, sizes, area)
	var clean := true
	var inside := true
	for i in rs.size():
		inside = inside and area.encloses(rs[i])
		for j in range(i + 1, rs.size()):
			if ShowroomLabelLayout.overlap(rs[i], rs[j], 0.0):
				clean = false
	_check("labels: a dense row is staggered without overlap", clean and rs.size() == 20)
	_check("labels: every rect stays inside the area", inside)
	var lone := ShowroomLabelLayout.place(PackedVector2Array([Vector2(800, 500)]), PackedVector2Array([Vector2(150, 44)]), area)
	# blocked rects (ruler numbers) stay uncovered, also by the "below" candidates
	var num := Rect2(760, 540, 80, 28)
	var nb: Array[Rect2] = [num]
	var rn := ShowroomLabelLayout.place(PackedVector2Array([Vector2(800, 500), Vector2(800, 530)]), PackedVector2Array([Vector2(150, 44), Vector2(150, 44)]), area, [], nb)
	_check("labels: blocked rects (ruler numbers) stay free", not rn[0].intersects(num) and not rn[1].intersects(num), str(rn))
	# the label's own item is an obstacle too: a tall item under its anchor is not covered by its label
	var own: Array[Rect2] = [Rect2(700, 500, 200, 100)]
	var ro := ShowroomLabelLayout.place(PackedVector2Array([Vector2(800, 500)]), PackedVector2Array([Vector2(150, 44)]), area, own)
	_check("labels: a label does not cover its own item", not ro[0].intersects(own[0]), str(ro[0]))
	# no leader line runs through another label
	var la := PackedVector2Array()
	var ls := PackedVector2Array()
	var lo: Array[Rect2] = []
	for i in 6:
		la.append(Vector2(500.0 + i * 100.0, 500.0 + (i % 2) * 20.0))
		ls.append(Vector2(150.0, 44.0))
		lo.append(Rect2(la[i] - Vector2(15.0, 0.0), Vector2(30.0, 40.0)))
	var lr := ShowroomLabelLayout.place(la, ls, area, lo)
	var crossed := 0
	for i in lr.size():
		var from := ShowroomLabelLayout.leader_from(lr[i], la[i])
		for j in lr.size():
			if j != i and ShowroomLabelLayout.segment_hits(from, la[i], lr[j]):
				crossed += 1
	_check("labels: no leader line crosses another label", crossed == 0, "%d crossings" % crossed)
	# a leader line never runs through a ruler number, and the bar is kept off by labels but may be crossed by a leader
	var numr := Rect2(780, 440, 40, 24)
	var nr: Array[Rect2] = [numr]
	var cn := ShowroomLabelLayout.place(PackedVector2Array([Vector2(800, 520)]), PackedVector2Array([Vector2(150, 44)]), area, [], nr)
	_check("labels: a leader line does not run through a ruler number", not ShowroomLabelLayout.segment_hits(ShowroomLabelLayout.leader_from(cn[0], Vector2(800, 520)), Vector2(800, 520), numr) and not cn[0].intersects(numr), str(cn))
	var barr: Array[Rect2] = [Rect2(700, 430, 200, 16)]
	var cb := ShowroomLabelLayout.place(PackedVector2Array([Vector2(800, 520)]), PackedVector2Array([Vector2(150, 44)]), area, [], [], barr)
	_check("labels: a label keeps off the ruler bar", not cb[0].intersects(barr[0]), str(cb))
	# two items under each other's x: the later label does not put the first label's leader through itself
	var xa := PackedVector2Array([Vector2(830, 570), Vector2(832, 570)])
	var xs := PackedVector2Array([Vector2(130, 44), Vector2(130, 44)])
	var xr := ShowroomLabelLayout.place(xa, xs, Rect2(400, 100, 1200, 800))
	var xc := 0
	for i in 2:
		if ShowroomLabelLayout.segment_hits(ShowroomLabelLayout.leader_from(xr[i], xa[i]), xa[i], xr[1 - i]):
			xc += 1
	_check("labels: two anchors on one x: no leader through the other label", xc == 0, str(xr))
	_check("labels: segment_hits basics", ShowroomLabelLayout.segment_hits(Vector2(0, 5), Vector2(20, 5), Rect2(5, 0, 5, 10)) and not ShowroomLabelLayout.segment_hits(Vector2(0, 50), Vector2(20, 50), Rect2(5, 0, 5, 10)))
	# the last resort: a tiny area cannot hold 6 labels without overlap, but every rect still lies inside it
	var tiny := Rect2(400, 400, 200, 120)
	var ta := PackedVector2Array()
	var tz := PackedVector2Array()
	for i in 6:
		ta.append(Vector2(500.0, 450.0))
		tz.append(Vector2(150.0, 44.0))
	var tr := ShowroomLabelLayout.place(ta, tz, tiny)
	var tin := true
	for r in tr:
		tin = tin and tiny.encloses(r)
	_check("labels: the last resort stays inside the area (overlap allowed)", tr.size() == 6 and tin, str(tr))
	_check("labels: a lone label sits right above its anchor", lone[0].end.y < 500.0 and absf(lone[0].get_center().x - 800.0) < 1.0, str(lone[0]))


## No two labels overlap, each is readable, each inside the free area, none under a real panel or over a ruler number.
func _check_labels(page: ShowroomPage, what: String) -> void:
	var fr := page.free_rect()
	var panels: Array[Rect2] = []
	for n: String in ["PagePanel", "RightColumn", "InfoPanel"]:
		var c := page.ctx.shell.find_child(n, true, false) as Control if page.ctx.shell != null else null
		if c != null and c.is_visible_in_tree():
			panels.append(c.get_global_rect())
	var nums := page.ruler_number_rects()
	var rects: Array[Rect2] = []
	for i in page.labels.count():
		if page.labels.box(i).visible:
			rects.append(page.labels.rects[i])
	var clean := true
	var small := 0
	var outside := 0
	var under_panel := 0
	var on_numbers := 0
	for i in rects.size():
		if rects[i].size.y < 24.0:
			small += 1
		if not fr.grow(2.0).encloses(rects[i]):
			outside += 1
		for pr in panels:
			if rects[i].intersects(pr):
				under_panel += 1
		for nr in nums:
			if rects[i].intersects(nr):
				on_numbers += 1
		for j in range(i + 1, rects.size()):
			if ShowroomLabelLayout.overlap(rects[i], rects[j], 0.0):
				clean = false
	_check("page: %s labels do not overlap (%d shown)" % [what, rects.size()], clean and rects.size() > 0)
	_check("page: %s labels are readable and in the free area" % what, small == 0 and outside == 0, "%d small, %d outside" % [small, outside])
	_check("page: %s labels keep off the drawn panels (%d panels)" % [what, panels.size()], panels.size() >= 1 and under_panel == 0, "%d under a panel" % under_panel)
	_check("page: %s labels keep off the ruler numbers (%d numbers)" % [what, nums.size()], on_numbers == 0, "%d on a number" % on_numbers)
	var crowded := 0
	for i in nums.size():
		for j in range(i + 1, nums.size()):
			if nums[i].intersects(nums[j]):
				crowded += 1
	_check("page: %s ruler numbers do not touch each other" % what, crowded == 0, "%d touching pairs" % crowded)
	var bar := page.ruler_bar_rects()
	var on_bar := 0
	for r in rects:
		for br in bar:
			if r.intersects(br):
				on_bar += 1
				break
	# the bar is a soft rule (relaxed before items and numbers): report, and require that most labels are clear of it
	_check("page: %s labels mostly keep off the ruler bar (%d of %d on it)" % [what, on_bar, rects.size()], on_bar * 4 <= rects.size(), "%d on the bar" % on_bar)


func _test_ruler_thinning() -> void:
	# three numbers 20 px apart cannot all stand: the most important one stays, the neighbours go
	var c := PackedVector2Array([Vector2(100, 50), Vector2(120, 50), Vector2(140, 50), Vector2(400, 50)])
	var w := PackedFloat32Array([50.0, 50.0, 50.0, 50.0])
	var p := PackedInt32Array([ShowroomRuler.priority(450.0), ShowroomRuler.priority(500.0), ShowroomRuler.priority(550.0), ShowroomRuler.priority(600.0)])
	var k := ShowroomRuler.keep(c, w, p)
	_check("ruler: crowded numbers thin out, the roundest stays", k == [false, true, false, true], str(k))
	_check("ruler: 0 m always wins", ShowroomRuler.priority(0.0) > ShowroomRuler.priority(1000.0) and ShowroomRuler.priority(500.0) > ShowroomRuler.priority(100.0) and ShowroomRuler.priority(100.0) > ShowroomRuler.priority(50.0))
	var far := ShowroomRuler.keep(PackedVector2Array([Vector2(0, 0), Vector2(200, 0)]), PackedFloat32Array([50.0, 50.0]), PackedInt32Array([50, 50]))
	_check("ruler: numbers with room all stay", far == [true, true], str(far))


func _test_ruler_marks() -> void:
	var m := ShowroomRuler.marks(120.0)
	var labelled := 0
	for x in m:
		if (x["label"] as String) != "":
			labelled += 1
	_check("ruler: ticks every 10 m, a label every 50 m", m.size() == 13 and labelled == 3, "%d marks %d labels" % [m.size(), labelled])
	var long := ShowroomRuler.marks(5000.0)
	_check("ruler: a very long bar keeps the mark count low", long.size() <= 120, str(long.size()))


# --- page on the stage -------------------------------------------------------------------------------------

func _bodies_of(stage: InspectorStage) -> Array[VoxelBody]:
	var out: Array[VoxelBody] = []
	for c in stage.bodies.get_children():
		var vb := c as VoxelBody
		if vb != null and not vb.is_queued_for_deletion():
			out.append(vb)
	return out


func _count_ships(stage: InspectorStage) -> int:
	var n := 0
	for b in _bodies_of(stage):
		if b is Ship:
			n += 1
	return n


func _test_page() -> void:
	if not ResourceLoader.exists("res://src/inspector/inspector_stage.tscn"):
		_check("page: stage scene exists", false)
		return
	Main.observer = false
	InspectorBoot.page_args.erase("showroom")
	InspectorBoot.page = "showroom"
	var stage := (load(InspectorBoot.STAGE_SCENE) as PackedScene).instantiate() as InspectorStage
	root.add_child(stage)
	current_scene = stage
	await _frames(6)
	var shell := stage.get_node_or_null("InspectorShell") as InspectorShell
	_check("page: the shell exists", shell != null)
	var page := shell.page as ShowroomPage if shell != null else null
	_check("page: the Showroom page is active", page != null)
	if page == null:
		return
	var ctx := shell.ctx

	await page.run_preset("faction_classes", "shipwrights")
	var want := 0
	for e in ShowroomCatalog.entries():
		if e["kind"] == "ship" and e["faction"] == "shipwrights":
			want += 1
	_check("page: All classes of shipwrights spawns the catalog count", _count_ships(stage) == want and want > 0, "%d vs %d" % [_count_ships(stage), want])
	_check("page: a ruler exists", page.ruler != null and is_instance_valid(page.ruler) and page.ruler.visible)
	await process_frame
	await process_frame
	var vpw := ctx.cam.get_viewport().get_visible_rect().size.x
	var minx := 1.0e9
	var maxx := -1.0e9
	for sh in page.shown:
		var px := ctx.cam.unproject_position((sh["body"] as VoxelBody).global_position).x
		minx = minf(minx, px)
		maxx = maxf(maxx, px)
	_check("page: world +X runs to the right on screen", ctx.cam.global_transform.basis.x.x > 0.0)
	_check("page: lineup centres stay clear of the left panel", minx > page.free_rect().position.x and maxx < page.free_rect().end.x, "%.0f..%.0f of %.0f" % [minx, maxx, vpw])
	var s0 := _bodies_of(stage)[0] as Ship
	var frozen := true
	var hold := true
	for b in _bodies_of(stage):
		var sh := b as Ship
		frozen = frozen and sh.freeze
		hold = hold and sh.turret_mode == TurretSystem.Mode.HOLD and sh.team == 2
	_check("page: ships are frozen, team 2, turrets on HOLD", frozen and hold)
	ctx.cam.focus(s0)
	await _frames(3)
	var vp := root.get_visible_rect().size
	var screen := ctx.cam.unproject_position(s0.com_world())
	_check("page: the item centre is on screen", Rect2(Vector2.ZERO, vp).has_point(screen), str(screen))
	var hit := InspectorPick.at_screen(ctx.cam, screen)
	_check("page: picking the projected centre returns the item", hit == s0, str(hit))
	ctx.select(s0)
	var rows := page.info_rows(s0)
	var labels := PackedStringArray()
	for r in rows:
		labels.append(r[0])
	_check("page: info rows have Source and Blocks", labels.has("Source") and labels.has("Blocks"), str(labels))
	_check("page: info rows have Seed, Length m, Mass t", labels.has("Seed") and labels.has("Length m") and labels.has("Mass t"))
	_check("page: info rows have Fitter and Loadout for ships", labels.has("Fitter") and labels.has("Loadout"))
	var l3d := 0
	for c in page.ruler.get_children():
		if c is Label3D:
			l3d += 1
	var numbered := 0
	for m in ShowroomRuler.marks(page.width_now):
		if (m["label"] as String) != "":
			numbered += 1
	_check("page: the ruler has its numbers", l3d == numbered, "%d vs %d" % [l3d, numbered])
	_check("page: exactly one on-screen label per item", page.labels.count() == want, "%d vs %d" % [page.labels.count(), want])
	page.frame_lineup()
	await _frames(3)
	_check_labels(page, "classes")
	var c0 := page.shown[0]["centre"] as Vector3
	var pj := ShowroomLabelLayout.project(ctx.cam.global_transform, deg_to_rad(ctx.cam.fov), ctx.cam.get_viewport().get_visible_rect().size, c0)
	_check("labels: own projection agrees with the camera's", Vector2(pj.x, pj.y).distance_to(ctx.cam.unproject_position(c0)) < 1.0, "%s vs %s" % [str(pj), str(ctx.cam.unproject_position(c0))])
	var fr := page.free_rect()
	var bb := page.screen_bounds()
	_check("page: the lineup fills the free area right of the panels", bb.size.x > fr.size.x * 0.7 and fr.grow(2.0).encloses(bb), "%s in %s" % [str(bb), str(fr)])
	page.zoom_to(0)
	await _frames(3)
	var z0 := page.shown[0]["body"] as VoxelBody
	_check("page: zoom to an item orbits and selects it", ctx.cam.target == z0 and ctx.selection == z0, str(ctx.cam.target))
	page.frame_lineup()
	await _frames(3)
	var bb2 := page.screen_bounds()
	_check("page: Frame lineup brings the whole lineup back", bb2.size.x > fr.size.x * 0.7 and fr.grow(2.0).encloses(bb2), str(bb2))

	# turntable on real time, also while the tree is paused
	page.set_rotate(true)
	page.set_rotate_speed(90.0)
	await _wall(0.3)
	var y1 := page.yaw()
	_check("page: the turntable turns", y1 > 0.05, str(y1))
	paused = true
	await _wall(0.3)
	var y2 := page.yaw()
	paused = false
	_check("page: the turntable turns while paused", y2 != y1, "%f %f" % [y1, y2])
	page.set_rotate(false)
	_check("page: the item rotated about its own centre", absf(s0.global_position.x - (page.shown[0]["centre"] as Vector3).x) < 0.01)

	# seed and source rebuild
	var count_a := (s0.grid as VoxelGrid).count
	await page.set_seed(2)
	_check("page: a new seed rebuilds the lineup", _count_ships(stage) == want and page.seed_value == 2)
	await page.set_procedural(true)
	var all_proc := true
	for sh in page.shown:
		var m := (sh["body"] as VoxelBody).get_meta("showroom") as Dictionary
		all_proc = all_proc and ((m["bp"] as Dictionary)["source"] as String) == "procedural"
	_check("page: Procedural shows procedural hulls", all_proc)
	await page.set_procedural(false)
	count_a += 0

	# clear
	await page.clear_all()
	_check("page: Clear leaves no bodies", _bodies_of(stage).is_empty(), str(_bodies_of(stage).size()))

	# stations
	await page.run_preset("every_station")
	var stations := 0
	var nests := 0
	for b in _bodies_of(stage):
		if b is NpcStation:
			stations += 1
			if (b as NpcStation).kind == NpcStation.Kind.NEST:
				nests += 1
	_check("page: Every station kind side by side spawns the data-derived count", stations == _station_count(), "%d vs %d" % [stations, _station_count()])
	_check("page: the nest is among them", nests >= 1)
	var zs := {}
	var item_zmax := -1.0e9
	for sh in page.shown:
		var cz := snappedf((sh["centre"] as Vector3).z, 0.01)
		zs[cz] = true
		item_zmax = maxf(item_zmax, cz + ((sh["size"] as Vector3).z * 0.5))
	var grid_expected := page.shown.size() > ShowroomPage.GRID_FROM
	_check("page: every_station is a grid (more than 12 items)", grid_expected, "%d items" % page.shown.size())
	_check("page: a lineup of more than 12 stands in rows", not grid_expected or zs.size() > 1, "%d items, %d rows" % [page.shown.size(), zs.size()])
	await _frames(3)
	_check_labels(page, "every station")
	_check("page: the ruler stands in front of the items, not through them", not grid_expected or page.ruler.z > item_zmax, "%.1f vs %.1f" % [page.ruler.z, item_zmax])
	await page.run_preset("faction_stations", "lumen")
	var lumen_n := 0
	for b in _bodies_of(stage):
		lumen_n += 1 if b is NpcStation else 0
	var lumen_def := Factions.get_def("lumen")
	_check("page: All stations of lumen shows what the data says", lumen_def == null or lumen_n == lumen_def.station_kinds.size() * 2, str(lumen_n))

	# wrecks, gates, player
	await page.run_preset("nests_wrecks")
	var kinds_ok := false
	for b in _bodies_of(stage):
		kinds_ok = kinds_ok or ((b is NpcStation) and (b as NpcStation).kind == NpcStation.Kind.WRECK)
	_check("page: the wreck lineup has wrecks", kinds_ok and _bodies_of(stage).size() == SystemContent.WRECK_SECTIONS.size() + 1, str(_bodies_of(stage).size()))
	page.select_entry("gate:lumen:locked")
	await page.show_selected()
	_check("page: a gate shows", _bodies_of(stage).size() == 1 and _bodies_of(stage)[0] is Gate)
	await page.run_preset("player_classes")
	_check("page: your ship next to every class", _count_ships(stage) == 1 + ShipClasses.all().size(), str(_count_ships(stage)))
	await page.run_preset("class_everywhere", "frigate")
	_check("page: frigate of every faction", _count_ships(stage) == ShowroomCatalog.factions_of("frigate").size())

	# variants
	page.select_entry("ship:cruiser:shipwrights")
	await page.side_by_side(0)
	_check("page: side by side seeds spawns two", _count_ships(stage) == 2)
	_check("page: the seed labels match the seeds of the bodies", _tags_match_seeds(page), str(_label_texts(page)))
	await page.set_seed(page.seed_value + 5)
	_check("page: after a seed change the labels follow the body", _tags_match_seeds(page) and _label_texts(page).any(func(t: String) -> bool: return t.contains("seed %d" % (page.seed_value + 1))), str(_label_texts(page)))
	await page.set_seed(1)
	await page.side_by_side(1)
	var srcs := PackedStringArray()
	for sh in page.shown:
		srcs.append(((sh["body"] as VoxelBody).get_meta("showroom") as Dictionary)["bp"]["source"] as String)
	var lib_n := 0
	for sr in srcs:
		if sr.begins_with("library:"):
			lib_n += 1
	_check("page: Library vs Procedural shows one of each", _count_ships(stage) == 2 and lib_n == 1 and srcs.has("procedural"), str(srcs))
	var texts := _label_texts(page)
	_check("page: the hull labels say what was built", texts.any(func(t: String) -> bool: return t.contains("hull: Library")) and texts.any(func(t: String) -> bool: return t.contains("hull: Procedural")), str(texts))
	_check("page: job_tag fills seed and source", ShowroomPage.job_tag("s {seed} {src}", 9, "library:x.json") == "s 9 Library" and ShowroomPage.job_tag("{src}", 1, "procedural") == "Procedural")
	# a class without a library hull: nothing is shown under a false "Library" label
	var lib_less := ""
	for e in ShowroomCatalog.entries():
		if e["kind"] == "ship" and FleetLibrary.preferred(e["class"] as String, e["faction"] as String).is_empty():
			lib_less = e["id"] as String
			break
	if lib_less != "":
		await page.run_preset("faction_classes", "shipwrights")
		var before := page.shown.size()
		page.select_entry(lib_less)
		await page.side_by_side(1)
		_check("page: no library hull means no fake comparison", page.shown.size() == before, "%d vs %d" % [page.shown.size(), before])

	# cap
	var jobs: Array[Dictionary] = []
	for i in 30:
		jobs.append(ShowroomPage.make_job(ShowroomCatalog.find("ship:fighter:salvagers"), i))
	await page.show_jobs(jobs, false)
	_check("page: a lineup is capped at 24", _count_ships(stage) == ShowroomCatalog.LINEUP_CAP, str(_count_ships(stage)))
	_check("page: the progress line is cleared when done", page.progress_text == "")

	# lights
	page.set_studio_light(false)
	_check("page: studio light off", stage.sun.light_energy == 0.0 and stage.fill.light_energy == 0.0)
	page.set_studio_light(true)
	_check("page: studio light on", stage.sun.light_energy > 0.0)
	page.set_ship_lights(false)
	_check("page: ship lights off", not stage.lights.visible)
	page.set_ship_lights(true)

	# compare
	page.select_entry("ship:cruiser:shipwrights")
	await page.show_selected()
	var img := Image.create(160, 90, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.8, 0.2, 0.2))
	page.add_pin(img)
	_check("page: a pin is stored in page_args", ((InspectorBoot.page_args["showroom"] as Dictionary)["pins"] as Array).size() == 1)
	for i in 5:
		page.add_pin(img)
	_check("page: only the last 4 pins are kept", page.pins.size() == 4)
	page.open_compare()
	await _frames(2)
	_check("page: compare opens", page.compare_open())
	page.set_divider(300.0)
	var cr := page.get("_compare") as CanvasLayer
	var left := (cr.get_node("CompareRoot") as Control).get_meta("left") as Control
	_check("page: the divider moves", absf(left.size.x - 300.0) < 0.5, str(left.size))
	_check("page: both sides are labelled", cr.get_node("CompareRoot/LabelLeft") != null and cr.get_node("CompareRoot/LabelRight") != null)
	page.close_compare()
	await _frames(2)
	_check("page: compare closes", not page.compare_open() and shell.visible)
	var cam_before := ctx.cam.global_transform
	ctx.cam.look_from(Vector3(500, 300, 500), Vector3.ZERO)
	page.go_to_pin()
	await _frames(1)
	_check("page: Go to pinned camera restores the pose", ctx.cam.global_transform.origin.distance_to((page.pins.back()["cam"] as Transform3D).origin) < 0.01)
	cam_before = cam_before

	# pin_view: the real path (shell hidden for the shot, shown again, no crash headless)
	var pins_before := page.pins.size()
	var pidx := await page.pin_view()
	_check("page: pin_view brings the panels back", shell.visible)
	_check("page: pin_view stores a pin or says why not", (pidx >= 0 and page.pins.size() >= pins_before) or (pidx == -1 and page.pins.size() == pins_before), str(pidx))

	# persistence
	await page.set_seed(7)
	page.set_ruler(false)
	await _frames(2)
	var saved := InspectorBoot.page_args["showroom"] as Dictionary
	_check("page: state is persisted", (saved["seed"] as int) == 7 and not (saved["ruler"] as bool) and (saved["sel"] as String) == "ship:cruiser:shipwrights")
	await shell.open_page("showroom")
	await _frames(3)
	var p2 := shell.page as ShowroomPage
	_check("page: state is restored in a new page", p2 != null and p2.seed_value == 7 and not p2.ruler_on and p2.sel_id == "ship:cruiser:shipwrights" and p2.pins.size() == 4)

	stage.queue_free()
	await _frames(3)
	InspectorBoot.page = ""
	InspectorBoot.page_args.erase("showroom")
