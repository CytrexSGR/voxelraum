class_name RecordsPage
## Draws the mission log's pages "Goals" (`Ambitions`), "Chronicle" (`Chronicle`) and "Story" (`Lore`) into the log's box.

const HEAD_H := 36.0   ## the log's tabs
const ROW_H := 28.0
const GROUP_H := 24.0
const GROUP_GAP := 8.0
const PAD := 12.0
const LINE_H := 20.0
const INDENT := 44.0   ## a chronicle line that runs on
## The groups of each column.
const COLUMNS: Array[Array] = [["Trade", "Ships"], ["Station", "Danger"], ["First steps", "Discovery"]]

const TITLE := Color(0.55, 0.85, 1.0)
const TEXT := Color(0.9, 0.95, 1.0)
const DIM := Color(0.85, 0.93, 1.0, 0.6)
const DONE := Color(0.45, 0.9, 0.55)
const PINNED := Color(1.0, 0.82, 0.35)
const NO_STORY := "Nothing yet. Read the old places, search derelicts, caches and black boxes, listen at the docks and on the radio."


## Height of the goals page: its longer column.
static func goals_height() -> float:
	var tallest := 0.0
	for groups: Array in COLUMNS:
		var h := 0.0
		for group: String in groups:
			h += GROUP_H + GROUP_GAP + ROW_H * Ambitions.list().filter(func(d: Dictionary) -> bool: return d["group"] == group).size()
		tallest = maxf(tallest, h)
	return HEAD_H + tallest


## id -> the row of that goal inside the page `box`.
static func goal_rects(box: Rect2) -> Dictionary:
	var out := {}
	_walk(box, func(_at: Vector2, _group: String) -> void: pass,
			func(r: Rect2, d: Dictionary) -> void: out[d["id"]] = r)
	return out


static func _walk(box: Rect2, header: Callable, row: Callable) -> void:
	var width := (box.size.x - (COLUMNS.size() + 1) * PAD) / COLUMNS.size()
	for c in COLUMNS.size():
		var x := box.position.x + PAD + c * (width + PAD)
		var y := box.position.y + HEAD_H
		for group: String in COLUMNS[c]:
			header.call(Vector2(x, y), group)
			y += GROUP_H
			for d in Ambitions.list():
				if d["group"] == group:
					row.call(Rect2(x, y, width, ROW_H - 2.0), d)
					y += ROW_H
			y += GROUP_GAP


static func draw_goals(ci: CanvasItem, font: Font, box: Rect2, m: Main) -> void:
	var st := m.state
	var pinned := st.counters.get("pin", "") as String
	_walk(box, func(at: Vector2, group: String) -> void:
			ci.draw_string(font, at + Vector2(0.0, 17.0), group, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 16, TITLE),
		func(r: Rect2, d: Dictionary) -> void:
			var id := d["id"] as String
			var done := Ambitions.done(st, id)
			var picked := not done and id == pinned
			if picked:
				ci.draw_rect(r, Color(PINNED, 0.14))
				ci.draw_rect(r, Color(PINNED, 0.8), false, 1.0)
			var right := ""
			if done:
				var t := Ambitions.done_at(st, id)
				right = "earlier" if t < 0.0 else "Day %d" % Chronicle.day(t)
				var at := r.position + Vector2(6.0, 9.0)
				ci.draw_polyline(PackedVector2Array([at, at + Vector2(4.0, 4.0), at + Vector2(11.0, -5.0)]), DONE, 2.0, true)
			elif (d["reward"] as int) > 0 and not st.creative:
				right = "+" + Hud.format_credits(d["reward"] as int)
			else:
				right = Ambitions.progress_text(m, d)
			var right_w := font.get_string_size(right, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13).x
			ci.draw_string(font, r.position + Vector2(24.0, 15.0), d["text"] as String, HORIZONTAL_ALIGNMENT_LEFT,
					r.size.x - 36.0 - right_w, 15, DIM if done else (PINNED if picked else TEXT))
			ci.draw_string(font, r.position + Vector2(r.size.x - 6.0 - right_w, 15.0), right, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, DIM)
			var bar := Rect2(r.position + Vector2(24.0, 20.0), Vector2(r.size.x - 30.0, 3.0))
			ci.draw_rect(bar, Color(1.0, 1.0, 1.0, 0.12))
			var share := 1.0 if done else Ambitions.share(m, d)
			ci.draw_rect(Rect2(bar.position, Vector2(bar.size.x * share, bar.size.y)), DONE if done else TITLE))


## The chronicle as it is shown: the newest day first, each with its lines, newest first; [{"head": bool, "text"}].
static func chronicle_rows(st: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var group := ""
	for i in range(st.chronicle.size() - 1, -1, -1):
		var t := st.chronicle[i]["t"] as float
		var head := "Before the records began" if t < 0.0 else "Day %d" % Chronicle.day(t)
		if head != group:
			group = head
			out.append({"head": true, "text": head})
		var text := st.chronicle[i]["text"] as String
		# A long line, or a relic's log, takes several rows; the further ones stand indented.
		var rows := SignalInfo.wrap(ThemeDB.fallback_font, text if t < 0.0 else "%s  %s" % [Chronicle.clock(t), text], 15,
				MissionLog.WIDTH - 2.0 * PAD - 10.0 - INDENT)
		for n in rows.size():
			out.append({"head": false, "text": rows[n], "indent": n > 0})
	return out


## What he knows of the closed gate (`Lore`), by chapter; rows as `chronicle_rows`, what a chapter comes to last ("truth").
static func story_rows(st: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for c in Lore.story(st):
		out.append({"head": true, "text": "%s, %d of %d" % [c["title"], c["known"], c["of"]]})
		var lines := (c["lines"] as Array).duplicate()
		if c["truth"] != "":
			lines.append(c["truth"])
		for i in lines.size():
			var rows := SignalInfo.wrap(ThemeDB.fallback_font, lines[i] as String, 15, MissionLog.WIDTH - 2.0 * PAD - 24.0)
			for n in rows.size():
				out.append({"head": false, "text": rows[n], "indent": n > 0, "by": 14.0, "truth": i == (c["lines"] as Array).size()})
	return out


## Rows that fit the page `box`.
static func chronicle_fit(box: Rect2) -> int:
	return maxi(int((box.size.y - HEAD_H - 24.0) / LINE_H), 1)


static func draw_rows(ci: CanvasItem, font: Font, box: Rect2, rows: Array[Dictionary], scroll: int, none: String) -> void:
	var x := box.position.x + PAD
	var y := box.position.y + HEAD_H + 15.0
	if rows.is_empty():
		for row in SignalInfo.wrap(font, none, 15, box.size.x - 2.0 * PAD):
			ci.draw_string(font, Vector2(x, y), row, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 15, DIM)
			y += LINE_H
		return
	var last := mini(scroll + chronicle_fit(box), rows.size())
	for i in range(scroll, last):
		var head := rows[i]["head"] as bool
		var indent := rows[i].get("by", INDENT) as float if rows[i].get("indent", false) == true else 0.0
		ci.draw_string(font, Vector2(x + (0.0 if head else 10.0 + indent), y), rows[i]["text"] as String, HORIZONTAL_ALIGNMENT_LEFT,
				box.size.x - 2.0 * PAD - 10.0, 16 if head else 15,
				TITLE if head else (PINNED if rows[i].get("truth", false) == true else TEXT))
		y += LINE_H
	if scroll > 0 or last < rows.size():
		ci.draw_string(font, Vector2(x, box.end.y - 8.0), "Mouse wheel: scroll", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, DIM)
