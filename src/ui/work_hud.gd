class_name WorkHud
extends RefCounted
## What the HUD and the system map say about the great works: a marker on each in the system, the lines while one is being
## placed (`WorkPlacer`), and beside a work the panel with what it still takes. The factions' building sites are drawn here
## too, their words are `SiteInfo`'s. Drawn through `Hud`.

const COL := Color(0.75, 0.9, 1.0)
const LINE_H := 22.0
const PANEL_W := 440.0
const SITE_PANEL_W := 600.0
## Baseline of the lowest line, above the bottom edge: over the hints and the dock line.
const BASE := 200.0
## A marked course ends this far outside the work, so that the autopilot never aims into it.
const APPROACH_M := 150.0


static func draw(hud: Hud, m: Main) -> void:
	var works := m.works
	if works == null or ShipCommands.refusal(m) != "":
		return
	var cur := m.state.current_system
	var near := {}
	var open := {}   # gate works with a lane: the gate in their mouth has the HUD's gate marker already
	if m.system != null:
		for g in m.system.own_gates():
			open[g.work_id] = true
	for work in GreatWorks.all(m.state):
		if (work["system"] as int) != cur or open.has(work["id"]):
			continue
		var pos := GridCodec.vec_from(work["pos"])
		var dist := hud.cam.global_position.distance_to(pos)
		hud._world_marker(pos, "%s  %s" % [GreatWorks.title(work), Hud.StationMarker.format_distance(dist)], COL, false, true,
				"work:%s" % work["id"])
		if near.is_empty() and works.ready_to_draw() and works.in_reach(work) and (work["stage"] as int) < GreatWorks.STAGES:
			near = work
	var near_site := _draw_sites(hud, m)
	if works.placer.active:
		_lines(hud, placing_lines(works.placer))
	elif hud.in_fight():
		return   # the panels stand over his own ship
	elif not near.is_empty():
		_lines(hud, panel_lines(m, near))
	elif not near_site.is_empty():
		_lines(hud, SiteInfo.panel_lines(m, near_site), SITE_PANEL_W)


## A marker on each building site here; returns the row of the one in reach, {} for none.
static func _draw_sites(hud: Hud, m: Main) -> Dictionary:
	var near := {}
	for r in SiteInfo.here(m):
		var site := r["site"] as Dictionary
		var pos := site["pos"] as Vector3
		var dist := hud.cam.global_position.distance_to(pos)
		hud._world_marker(pos, "%s  %s" % [FactionSites.title(site), Hud.StationMarker.format_distance(dist)],
				GalaxyMap.faction_colour(site["faction"] as String), false, true, "site:%s" % site["id"])
		if near.is_empty() and m.sites.in_reach(site):
			near = r
	return near


## The lines of a ghost: [[text, colour]], the first on top.
static func placing_lines(placer: WorkPlacer) -> Array[Array]:
	var out: Array[Array] = [["Placing: %s" % GreatWorks.NAMES[placer.kind], Hud.COL_TEXT]]
	if placer.why != "":
		out.append([placer.why, Hud.COL_WARN])
		out.append([InputSetup.expand("{pause}: cancel"), Hud.COL_DIM])
	else:
		out.append([InputSetup.expand("{build_confirm}: mark the place   {pause}: cancel"), Hud.COL_ROUTE])
	return out


## The lines beside an unfinished work: [[text, colour]].
static func panel_lines(m: Main, work: Dictionary) -> Array[Array]:
	var stage := work["stage"] as int
	var out: Array[Array] = [["%s, stage %d of %d: %s" % [GreatWorks.title(work), stage + 1, GreatWorks.STAGES,
			GreatWorks.STAGE_NAMES[stage]], Hud.COL_TEXT]]
	var weld := work["weld"] as int
	if weld > 0:
		out.append(["Welding, %d:%02d left" % [floori(weld / 60.0), weld % 60], Hud.COL_ROUTE])
		return out
	var aboard := false
	var missing := GreatWorks.missing(work)
	for item: String in missing:
		var held := floori(m.player.hold_units(item))
		aboard = aboard or held > 0 or m.state.creative
		var line := "%s: %d missing" % [Economy.item_name(item), ceili(missing[item] as float)]
		if held > 0:
			line += ", %d in your hold" % held
		out.append([line, Hud.COL_TEXT if held > 0 else Hud.COL_DIM])
	if aboard:
		out.append([InputSetup.expand("{build_confirm}: give from your hold"), Hud.COL_ROUTE])
	else:
		out.append(["Nothing in your hold that it takes", Hud.COL_DIM])
	return out


static func _lines(hud: Hud, rows: Array[Array], width := PANEL_W) -> void:
	var cx := hud.size.x * 0.5
	var top := hud.size.y - BASE - LINE_H * (rows.size() - 1)
	hud.draw_rect(Rect2(cx - width * 0.5, top - LINE_H, width, LINE_H * rows.size() + 8.0), Color(0, 0, 0, 0.35))
	for k in rows.size():
		var y := top + LINE_H * k
		var text := rows[k][0] as String
		hud._text(Vector2(cx - width * 0.5, y), text, rows[k][1] as Color, 17, HORIZONTAL_ALIGNMENT_CENTER, width)
		hud._claim_text(cx, y, text, 17)


## The system map's entries of the works here (`SystemScan`). No body to aim at: a course there ends beside the work.
static func map_items(m: Main, from: Vector3) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	# Not before the shapes are made: the map would wait for them.
	if m.works == null or ShipCommands.refusal(m) != "" or m.state.works.is_empty() or not m.works.ready_to_draw():
		return out
	for work in GreatWorks.all(m.state):
		if (work["system"] as int) != m.state.current_system:
			continue
		var centre := GridCodec.vec_from(work["pos"])
		var away := (from - centre).normalized() if from.distance_to(centre) > 1.0 else Vector3.UP
		var pos := centre + away * (m.works.radius(work["kind"] as String) + APPROACH_M)
		var stage := work["stage"] as int
		out.append({"kind": MapMath.K_STATION, "key": "work:%s" % work["id"], "ref": null, "pos": pos, "heading": Vector2.ZERO,
			"name": GreatWorks.title(work), "sub": "Your great work" if stage >= GreatWorks.STAGES else "Stage %d of %d" % [stage + 1, GreatWorks.STAGES],
			"faction": "", "stance": MapMath.Stance.OWN, "col": MapMath.COL_OWN, "mission": false, "mission_label": "", "next": false,
			"lane": 0, "radius": 0.0, "height": pos.y - from.y})
	return out
