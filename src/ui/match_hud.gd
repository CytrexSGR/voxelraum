class_name MatchHud
extends Control
## The match screen (docs/plan-match.md, slice 1): the board at the top (what to do, who is ahead, how long still), the
## base under fire, the wait for the next ship, the result card. A match watched from outside (no "local" side) also
## gets the marks of both sides and a camera of its own; the owner gets that camera on his base while he has no ship.
## Reads `StationMatch`, orders nothing. `Hud` makes it once a match runs.

const LOCAL := "local"
const COL_OWN := Color(0.35, 0.9, 1.0)
const COL_FOE := Color(1.0, 0.32, 0.27)
## Watched matches only: side 1.
const COL_SECOND := Color(1.0, 0.65, 0.2)
const BOARD_W := 760.0
const BOARD_TOP := 8.0
const BOARD_H := 168.0
const BOARD_BOTTOM := BOARD_TOP + BOARD_H
const BAR_W := 270.0
const CARD := Vector2(720.0, 420.0)
## The alarm stays this long after the last hit on the own base, and beeps at most this often.
const ALERT_S := 5.0
const ALERT_BEEP_EVERY_S := 10.0
## Its line: below the target panel, the missile tag and the HUD's warnings, above the own ship.
const ALERT_AT := 0.4
## The same while the ship is lost: the reason and the countdown stand in the middle, the own base below them.
const ALERT_AT_AWAY := 0.64
const ALERT_FONT := 34

var hud: Hud
## The camera of a watched match, null while the owner plays.
var cam: Camera3D
## Base marks drawn so far: side -> text.
var drawn := {}
## What each side thinks, says and orders, while a match is watched.
var feeds: Array[MatchFeed] = []
## Lines drawn, and those too wide for their place (they would be cut off).
var lines_drawn := 0
var clipped := {}

var _game: StationMatch
var _facts := {}
var _result := {}
## Core cells of a whole base, per side.
var _full: Array[int] = [1, 1]
## -1: both bases, 0 or 1: behind that side's ship (at its base while it has none).
var _follow := -1
var _font: Font
var _alert_t := 0.0
var _beep_quiet := 0.0
## The owner looks at his base instead of his ship; `_prev_cam` comes back with the next one.
var _away := false
var _prev_cam: Camera3D
## The owner's ship last seen with guns, and the one whose loss of them has been told.
var _guns_ship: Ship
var _guns_told: Ship


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_font = ThemeDB.fallback_font


## A match node is there.
func running() -> bool:
	return is_instance_valid(_game)


## Nobody at this screen flies a side.
func watching() -> bool:
	return running() and _game.side_of(LOCAL) < 0


## Takes up the match that runs. `Hud` calls it as it makes this screen: the campaign's lines must not show for a frame.
func bind() -> void:
	var g := StationMatch.of(hud._main())
	if g == _game:
		return
	_game = g
	_result = {}
	drawn = {}
	_full = [1, 1]
	for f in feeds:
		f.queue_free()
	feeds.clear()
	if g != null:
		g.match_over.connect(_on_over)
		g.base_hit.connect(_on_base_hit)
		_facts = g.facts()   # the HUD queues the base marks before this screen's first own tick
		for side in 2:
			_full[side] = maxi(_facts["core"][side] as int, 1)
		if watching():
			for side in 2:
				var f := MatchFeed.make(g, side, _name(side), _color(side))
				add_child(f)
				feeds.append(f)


func _process(delta: float) -> void:
	bind()
	visible = running()
	if not running():
		return
	_facts = _game.facts()
	for side in 2:
		_full[side] = maxi(_full[side], _facts["core"][side] as int)
	_alert_t = maxf(_alert_t - delta, 0.0)
	_beep_quiet = maxf(_beep_quiet - delta, 0.0)
	if watching():
		hud.radar.visible = false   # it shows what is around the parked ship
		_move_camera()
		for side in feeds.size():
			feeds[side].set_who(_name(side))
	else:
		_as_last_seen()
		_watch_guns()
		_look_from_base()
	queue_redraw()


## The owner knows the enemy's core as an agent does: as his ship or his base saw it last (`SideView`).
func _as_last_seen() -> void:
	var view := _game.get_node_or_null("SideView") as SideView.Watch
	if view != null and _game.phase == Duel.Phase.FIGHT:
		var me := _game.side_of(LOCAL)
		(_facts["core"] as Array)[1 - me] = view.core_seen(me)


func _on_base_hit(side: int, _left: int) -> void:
	if side != _game.side_of(LOCAL):
		return
	_alert_t = ALERT_S
	if _beep_quiet <= 0.0:
		_beep_quiet = ALERT_BEEP_EVERY_S
		hud.beep()


## The warning while the own base is shot at, "" otherwise.
func alert() -> String:
	return "YOUR BASE IS UNDER FIRE" if running() and _alert_t > 0.0 and _game.phase == Duel.Phase.FIGHT else ""


func _alert_y() -> float:
	return size.y * ALERT_AT_AWAY if away() else maxf(size.y * ALERT_AT, BOARD_BOTTOM + 256.0)


func alert_rect() -> Rect2:
	return Rect2(size.x * 0.5 - 400, _alert_y() - _font.get_ascent(ALERT_FONT), 800, _font.get_height(ALERT_FONT))


func _own_ship() -> Ship:
	var me := _game.side_of(LOCAL)
	var s := _game.ships[me] if me >= 0 else null
	return s if s != null and is_instance_valid(s) else null


func _watch_guns() -> void:
	var s := _own_ship()
	if s == null:
		return
	if (Hud.weapon_mix(s)["count"] as Dictionary)[1] as int > 0:
		_guns_ship = s
	elif _guns_ship == s and _guns_told != s:
		_guns_told = s
		_game.main.events.notify.emit("Your guns are destroyed", WorldEvents.Level.WARN, "")


## The owner's ship had guns and has none left.
func guns_lost() -> bool:
	var s := _own_ship()
	return s != null and _guns_told == s


## The owner waits for a ship: the wreck is parked far out, so he sees his own base from here.
func away() -> bool:
	return running() and not watching() and _game.phase != Duel.Phase.WAITING and _own_ship() == null


func _look_from_base() -> void:
	if away():
		hud.radar.visible = false
		if not _away:
			_away = true
			_prev_cam = get_viewport().get_camera_3d()
		_follow = _game.side_of(LOCAL)
		_move_camera()
	elif _away:
		_away = false
		_follow = -1
		if _prev_cam != null and is_instance_valid(_prev_cam):
			_prev_cam.make_current()


func _on_over(info: Dictionary) -> void:
	_result = info.duplicate()
	_facts = _game.facts()


# --- what it says ----------------------------------------------------------------------------------

## The side that wins if the time ran out now and why, in the order of `StationMatch._time_up` (which keeps it to
## itself): [side or -1, "ships" | "core" | "cells" | "even"].
static func leader(facts: Dictionary) -> Array:
	var lost := facts["lost"] as Array
	var core := facts["core"] as Array
	var cells := facts["cells"] as Array
	for row: Array in [["ships", -(lost[0] as int), -(lost[1] as int)], ["core", core[0], core[1]],
			["cells", cells[0], cells[1]]]:
		if row[1] != row[2]:
			return [0 if (row[1] as int) > (row[2] as int) else 1, row[0]]
	return [-1, "even"]


## 100 = whole, 0 = the base falls.
static func core_percent(left: int, full: int, falls_at: int) -> int:
	return clampi(ceili(100.0 * float(left - falls_at) / maxf(full - falls_at, 1.0)), 0, 100)


static func clock_text(seconds: float) -> String:
	var s := maxi(ceili(seconds), 0)
	@warning_ignore("integer_division")
	return "%d:%02d" % [s / 60, s % 60]


## The sides left to right: the owner's first, in a watched match side 0 first.
func _order() -> Array[int]:
	var out: Array[int] = [0, 1]   # not a ternary of two typed literals: that one arrives untyped
	if _game.side_of(LOCAL) == 1:
		out.reverse()
	return out


func _name(side: int) -> String:
	var seat := _game.main.seats.get_seat(_game.seat_ids[side])
	return Observer.clean(seat.display_name, 24) if seat != null else _game.seat_ids[side].get_slice(":", 1)


func _percent(side: int) -> int:
	return core_percent(_facts["core"][side] as int, _full[side], _game.opts["core_lose"] as int)


func _color(side: int) -> Color:
	var me := _game.side_of(LOCAL)
	if me < 0:
		return COL_OWN if side == 0 else COL_SECOND
	return COL_OWN if side == me else COL_FOE


func _title(side: int) -> String:
	var me := _game.side_of(LOCAL)
	if me < 0:
		return "%s's base" % _name(side)
	return "YOUR BASE" if side == me else "ENEMY BASE  ·  %s" % _name(side)


## {"clock", "left", "right", "core": [l, r], "lost": [l, r], "blocks": [l, r], "back_in": [l, r], "lead", "goal"}; {}
## without a match.
func board() -> Dictionary:
	if not running() or _facts.is_empty():
		return {}
	var o := _order()
	var back: Array = _facts["back_in"] if _game.phase == Duel.Phase.FIGHT else [0.0, 0.0]   # nobody returns after the end
	return {"clock": clock_text((_facts["ends"] as float) - (_facts["t"] as float)), "left": _title(o[0]),
		"right": _title(o[1]), "core": [_percent(o[0]), _percent(o[1])],
		"lost": [_facts["lost"][o[0]], _facts["lost"][o[1]]], "blocks": [_facts["cells"][o[0]], _facts["cells"][o[1]]],
		"back_in": [back[o[0]], back[o[1]]], "lead": _lead_text(), "goal": _goal_text()}


func _lead_text() -> String:
	var me := _game.side_of(LOCAL)
	if _game.phase == Duel.Phase.WAITING:
		for side in 2:
			if _game.ships[side] == null:
				return "Waiting for %s to join ..." % _name(side)
		return "Get ready: ship and guns are held until it starts"
	if _game.phase == Duel.Phase.DONE:
		return ""
	var l := leader(_facts)
	var side := l[0] as int
	if side < 0:
		return "Even: nobody is ahead"
	if me < 0:
		var why: String = {"ships": "fewer ships lost", "core": "more core left", "cells": "more station left"}[l[1]]
		return "%s is ahead: %s" % [_name(side), why]
	if side == me:
		var mine: String = {"ships": "the enemy lost more ships", "core": "their core is weaker",
			"cells": "more of your station stands"}[l[1]]
		return "You are ahead: " + mine
	var theirs: String = {"ships": "you lost more ships", "core": "your core is weaker",
		"cells": "more of their station stands"}[l[1]]
	return "Enemy is ahead: " + theirs


func _goal_text() -> String:
	var first := "Each base falls at 0 % core." if _game.side_of(LOCAL) < 0 else "Bring the enemy core to 0 % first."
	return first + " At 0:00: fewer ships lost, then more core, then more station blocks."


## Big lines in the middle: what to do before the start, and why and how long while the owner has no ship.
func centre_lines() -> Array[String]:
	var out: Array[String] = []
	if not running() or watching():
		return out
	if _game.phase == Duel.Phase.WAITING:
		out.append("Shoot the enemy base core to 0 %")
		out.append("and keep your own base standing")
		return out
	var back := _facts.get("back_in", [0.0, 0.0])[_game.side_of(LOCAL)] as float
	if _game.phase == Duel.Phase.FIGHT and back > 0.0:
		out.append("Your ship is lost")
		out.append(_loss_text())
		out.append("New %s at your base in %d s" % [_game.opts["class"], ceili(back)])
	return out


func _loss_text() -> String:
	var me := _game.side_of(LOCAL)
	var loss := _game.loss_of(me)
	var text: String = {"hull": "Its hull fell below %d %%" % roundi(100.0 * (_game.opts["hull"] as float)),
		"immobile": "It has no thrusters left", "disarmed": "Its cannons are shot off",
		"core": "Its cockpit was destroyed"}.get(loss.get("why", ""), "")
	var by: String = {"ship": "%s's ship" % _name(1 - me), "base": "the guns of %s's base" % _name(1 - me)}.get(
		loss.get("by", ""), "")
	return text if by == "" else "%s  ·  last hit by %s" % [text, by]


## The result card, {} while the match runs: {"title", "reason", "names", "core", "lost", "blocks", "length", "foot"}.
func card() -> Dictionary:
	if not running() or _result.is_empty():
		return {}
	var me := _game.side_of(LOCAL)
	var winner := _game.side_of(_result["winner"] as String) if (_result["winner"] as String) != "" else -1
	var title := "DRAW"
	if winner >= 0:
		if me < 0:
			title = "%s WINS" % _name(winner).to_upper()
		else:
			title = "VICTORY" if winner == me else "DEFEAT"
	var o := _order()
	return {"title": title, "winner": winner, "reason": _reason_text(winner),
		"names": ["You" if o[0] == me else _name(o[0]), _name(o[1])], "core": [_percent(o[0]), _percent(o[1])],
		"lost": [_result["lost"][o[0]], _result["lost"][o[1]]], "blocks": [_facts["cells"][o[0]], _facts["cells"][o[1]]],
		"length": clock_text(floorf(_result["seconds"] as float)),
		"foot": "This match is not saved.   Esc, then Quit game, to leave."}


func _reason_text(winner: int) -> String:
	var me := _game.side_of(LOCAL)
	var by_core: bool = _result["reason"] == "core"
	if _result["reason"] == "gone":
		return "%s left the match" % (_name(1 - winner) if me < 0 else "The enemy")
	if winner < 0:
		return "Both bases fell at the same moment" if (_percent(0) == 0 and _percent(1) == 0) \
			else "Time is up: even in ships, core and station"
	if by_core:
		if me < 0:
			return "%s's base core is destroyed" % _name(1 - winner)
		return "The enemy base core is destroyed" if winner == me else "Your base core is destroyed"
	var why: String = leader(_facts)[1]
	var text: String
	if me < 0:
		text = {"ships": "lost fewer ships", "core": "has more core left", "cells": "has more station left"}.get(why, "")
		return "Time is up: %s %s" % [_name(winner), text]
	if winner == me:
		text = {"ships": "you lost fewer ships", "core": "more of your core is left",
			"cells": "more of your station stands"}.get(why, "")
	else:
		text = {"ships": "you lost more ships", "core": "their core is in better shape",
			"cells": "more of their station stands"}.get(why, "")
	return "Time is up: " + text


## The two bases in the order of the board: {"side", "pos", "text", "col"}.
func base_marks() -> Array:
	var out := []
	var eye := get_viewport().get_camera_3d()
	if not running() or eye == null:
		return out
	for side in _order():
		var base := _game.base_of(side)
		if base == null or not is_instance_valid(base):
			continue
		var pos := base.global_position
		var me := _game.side_of(LOCAL)
		var head := _title(side) if me < 0 else ("Your base" if side == me else "Enemy base")
		var d := eye.global_position.distance_to(pos)
		var far := "%.1f km" % (d / 1000.0) if d >= 1000.0 else "%d m" % roundi(d)
		var text := "%s  %s  ·  core %d %%" % [head, far, _percent(side)]
		if side == me and alert() != "":
			text += "  ·  UNDER FIRE"
		out.append({"side": side, "pos": pos, "col": _color(side), "text": text})
	return out


## The owner's screen: the base marks go into the HUD's marker queue, which keeps labels apart and off the board.
func queue_marks() -> void:
	if away():
		return   # the HUD projects through the ship's camera; `_draw_watched_marks` draws them
	for mk: Dictionary in base_marks():
		hud._world_marker(mk["pos"] as Vector3, mk["text"] as String, mk["col"] as Color, false, true,
				"match_base_%d" % (mk["side"] as int))
		drawn[mk["side"]] = mk["text"]


## What the label of a ship of the match says, "" for any other ship.
func ship_label(s: Ship) -> String:
	if not running():
		return ""
	var side := _game.ships.find(s)
	if side < 0:
		return ""
	return "Your ship" if side == _game.side_of(LOCAL) else "Enemy ship  ·  %s" % _name(side)


func board_rect() -> Rect2:
	return Rect2(size.x * 0.5 - BOARD_W * 0.5, BOARD_TOP, BOARD_W, BOARD_H)


func card_rect() -> Rect2:
	return Rect2((size - CARD) * 0.5, CARD)


## Where no marker label goes.
func blocks() -> Array[Rect2]:
	var out: Array[Rect2] = []
	if running():
		out.append(board_rect())
		if not _result.is_empty():
			out.append(card_rect())
	return out


## The pause menu takes the middle of the screen: the card and the big lines would show through it.
func shows_middle() -> bool:
	return not get_tree().paused


func _notification(what: int) -> void:
	if what == NOTIFICATION_PAUSED or what == NOTIFICATION_UNPAUSED:
		queue_redraw()   # `_process` stands still in a pause


# --- drawing ---------------------------------------------------------------------------------------

func _draw() -> void:
	if not running() or _facts.is_empty():
		return
	if watching() or away():
		_draw_watched_marks()
	_draw_board()
	if not shows_middle():
		return
	var waiting := _game.phase == Duel.Phase.WAITING
	var y := size.y * (0.76 if waiting else 0.32)   # before the start below the own ship
	var lines := centre_lines()
	for i in lines.size():
		_text(Vector2(size.x * 0.5 - 500, y + i * 46.0), lines[i], Hud.COL_WARN if i == 0 and not waiting else Hud.COL_TEXT,
				40 if i == 0 else 28, HORIZONTAL_ALIGNMENT_CENTER, 1000.0)
	if alert() != "" and _result.is_empty():
		var a := 0.6 + 0.4 * absf(sin(_alert_t * 7.0))
		var line := alert_rect()
		_text(Vector2(line.position.x, _alert_y()), alert(), Color(Hud.COL_WARN, a), ALERT_FONT,
				HORIZONTAL_ALIGNMENT_CENTER, line.size.x)
	_draw_card()


func _draw_board() -> void:
	var b := board()
	var r := board_rect()
	var o := _order()
	draw_rect(r, Color(0.02, 0.04, 0.08, 0.72))
	draw_rect(r, Color(0.85, 0.93, 1.0, 0.25), false, 1.0)
	var cx := r.get_center().x
	var lx := r.position.x + 16.0
	var rx := r.end.x - 16.0
	_text(Vector2(cx - 90, r.position.y + 40), b["clock"] as String, Hud.COL_TEXT, 38, HORIZONTAL_ALIGNMENT_CENTER, 180.0)
	_text(Vector2(cx - 90, r.position.y + 60), "time left", Hud.COL_DIM, 14, HORIZONTAL_ALIGNMENT_CENTER, 180.0)
	for i in 2:
		var side := o[i]
		var right := i == 1
		var col := _color(side)
		var align := HORIZONTAL_ALIGNMENT_RIGHT if right else HORIZONTAL_ALIGNMENT_LEFT
		var x := rx - 320.0 if right else lx
		_text(Vector2(x, r.position.y + 28), (b["right"] if right else b["left"]) as String, col, 20, align, 320.0)
		var pct := (b["core"] as Array)[i] as int
		var bar := Rect2(rx - BAR_W if right else lx, r.position.y + 38, BAR_W, 16)
		draw_rect(bar, Color(1, 1, 1, 0.14))
		var w := BAR_W * pct / 100.0
		var hit := side == _game.side_of(LOCAL) and alert() != "" and fmod(_alert_t, 0.5) > 0.25
		draw_rect(Rect2(bar.end.x - w if right else bar.position.x, bar.position.y, w, bar.size.y),
				Color.WHITE if hit else col)
		var line := "core %d %%   ·   ships lost %d" % [pct, (b["lost"] as Array)[i]]
		var back := (b["back_in"] as Array)[i] as float
		if back > 0.0:
			line += "   ·   new ship %d s" % ceili(back)
		_text(Vector2(rx - 360.0 if right else lx, r.position.y + 80), line, Hud.COL_TEXT, 17, align, 360.0)
		_text(Vector2(rx - 360.0 if right else lx, r.position.y + 100), "station blocks %d" % (b["blocks"] as Array)[i],
				Hud.COL_DIM, 14, align, 360.0)
	var lead := b["lead"] as String
	if lead != "":
		var who := leader(_facts)[0] as int
		var col := _color(who) if who >= 0 and _game.phase == Duel.Phase.FIGHT else Hud.COL_TEXT
		_text(Vector2(r.position.x, r.position.y + 129), lead, col, 22, HORIZONTAL_ALIGNMENT_CENTER, r.size.x)
	_text(Vector2(r.position.x, r.position.y + 156), b["goal"] as String, Hud.COL_DIM, 15, HORIZONTAL_ALIGNMENT_CENTER, r.size.x)


func _draw_card() -> void:
	var c := card()
	if c.is_empty():
		return
	var r := card_rect()
	var winner := c["winner"] as int
	var col := _color(winner) if winner >= 0 else Hud.COL_TEXT
	draw_rect(r, Color(0.02, 0.04, 0.08, 0.9))
	draw_rect(r, col, false, 2.0)
	var x := r.position.x
	var y := r.position.y
	_text(Vector2(x, y + 82), c["title"] as String, col, 62, HORIZONTAL_ALIGNMENT_CENTER, r.size.x)
	_text(Vector2(x, y + 126), c["reason"] as String, Hud.COL_TEXT, 24, HORIZONTAL_ALIGNMENT_CENTER, r.size.x)
	var o := _order()
	for i in 2:
		var cx := x + 400.0 + i * 190.0
		_text(Vector2(cx - 90, y + 188), (c["names"] as Array)[i] as String, _color(o[i]), 22, HORIZONTAL_ALIGNMENT_CENTER, 180.0)
		_text(Vector2(cx - 90, y + 232), "%d %%" % (c["core"] as Array)[i], Hud.COL_TEXT, 26, HORIZONTAL_ALIGNMENT_CENTER, 180.0)
		_text(Vector2(cx - 90, y + 272), str((c["lost"] as Array)[i]), Hud.COL_TEXT, 26, HORIZONTAL_ALIGNMENT_CENTER, 180.0)
		_text(Vector2(cx - 90, y + 310), str((c["blocks"] as Array)[i]), Hud.COL_TEXT, 26, HORIZONTAL_ALIGNMENT_CENTER, 180.0)
	_text(Vector2(x + 90, y + 232), "Base core left", Hud.COL_DIM, 22)
	_text(Vector2(x + 90, y + 272), "Ships lost", Hud.COL_DIM, 22)
	_text(Vector2(x + 90, y + 310), "Station blocks", Hud.COL_DIM, 22)
	_text(Vector2(x, y + 352), "Match length  %s" % c["length"], Hud.COL_TEXT, 20, HORIZONTAL_ALIGNMENT_CENTER, r.size.x)
	_text(Vector2(x, y + 394), c["foot"] as String, Hud.COL_DIM, 18, HORIZONTAL_ALIGNMENT_CENTER, r.size.x)


## Through this screen's own camera: the bases, and in a watched match both ships. An owner without a ship gets no
## ships: he would see the enemy's where his side does not.
func _draw_watched_marks() -> void:
	if cam == null:
		return
	var marks := base_marks()
	for side in 2:
		var s := _game.ships[side]
		if watching() and s != null and is_instance_valid(s) and s.alive:
			marks.append({"side": side, "pos": s.global_position, "col": _color(side), "text": _name(side), "ship": true})
	var view := Rect2(Vector2.ZERO, size).grow(-60.0)
	var edge := view   # where a mark of something out of the picture stands: not on the words and keys of a watched match
	if watching():
		view.size.y -= 40.0
		edge.size.y -= MatchFeed.BOTTOM + MatchFeed.HEIGHT
	for mk: Dictionary in marks:
		var pos := mk["pos"] as Vector3
		var p := cam.unproject_position(pos)
		if cam.is_position_behind(pos):
			p = Vector2(size.x - p.x, size.y - 60.0)
		var on := view.has_point(p)
		if not on:
			p = p.clamp(edge.position, edge.end)
		var col := mk["col"] as Color
		var ship := mk.has("ship")
		if ship:
			draw_rect(Rect2(p - Vector2(9, 9), Vector2(18, 18)), col, false, 2.0)
		else:
			draw_arc(p, 26.0 if on else 8.0, 0.0, TAU, 32, col, 2.5, true)
			drawn[mk["side"]] = mk["text"]
		var w := 420.0
		var tx := Hud.fit_label_x(p.x, w, size.x) - w * 0.5
		# Ship names above, base texts below, so a ship at its base stays readable.
		var ty := p.y - 18.0 if ship else p.y + (48.0 if on else 30.0)
		_text(Vector2(tx, ty), mk["text"] as String, col, 16, HORIZONTAL_ALIGNMENT_CENTER, w)
	if watching():
		_text(Vector2(0, size.y - 30), "1 / 2: follow a side     0: both bases     Mouse wheel over the words: read back     Esc: menu", Hud.COL_DIM, 17,
				HORIZONTAL_ALIGNMENT_CENTER, size.x)


func _text(pos: Vector2, s: String, col: Color, fsize: int, align := HORIZONTAL_ALIGNMENT_LEFT, width := -1.0) -> void:
	lines_drawn += 1
	if width > 0.0 and _font.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fsize).x > width:
		clipped[s] = width
	_font.draw_string(get_canvas_item(), pos + Vector2(1.5, 1.5), s, align, width, fsize, Color(0, 0, 0, 0.7))
	_font.draw_string(get_canvas_item(), pos, s, align, width, fsize, col)


# --- the camera of a watched match -----------------------------------------------------------------

func _move_camera() -> void:
	if cam == null or not is_instance_valid(cam):
		cam = Camera3D.new()
		cam.name = "MatchCam"
		cam.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		cam.far = 16000.0
		cam.keep_aspect = Camera3D.KEEP_WIDTH   # both bases stay in the picture on a narrow window too
		cam.fov = 90.0
		_game.main.add_child(cam)
	var a := _game.base_of(0).global_position
	var b := _game.base_of(1).global_position
	var across := (b - a).normalized().cross(Vector3.UP)   # side 0 stands on the left
	var at := (a + b) * 0.5
	var from := at + across * a.distance_to(b) * 0.6 + Vector3.UP * a.distance_to(b) * 0.28
	if _follow >= 0:
		var s := _game.ships[_follow]
		if s != null and is_instance_valid(s):
			var xf := s.get_global_transform_interpolated()
			from = xf.origin + xf.basis.z * 48.0 + xf.basis.y * 16.0
			at = xf.origin - xf.basis.z * 60.0
		else:
			at = _game.base_of(_follow).global_position
			from = at + across * 220.0 + Vector3.UP * 90.0
	cam.look_at_from_position(from, at, Vector3.UP)
	cam.current = true


func _exit_tree() -> void:
	if cam != null and is_instance_valid(cam):
		cam.queue_free()


func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo or not watching() or UiModal.is_open():
		return
	var want: Variant = {KEY_1: 0, KEY_2: 1, KEY_0: -1}.get(key.physical_keycode)
	if want != null:
		_follow = want
		get_viewport().set_input_as_handled()
