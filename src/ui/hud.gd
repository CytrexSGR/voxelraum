class_name Hud
extends Control
## Flight HUD drawn in code: reticle, nose marker, readouts, pirate bracket, messages.

const HELP_SECONDS := 15.0
const COL_MINING := Color(0.35, 0.9, 1.0)
const COL_COMBAT := Color(1.0, 0.5, 0.2)
const COL_TEXT := Color(0.85, 0.93, 1.0, 0.95)
const COL_DIM := Color(0.85, 0.93, 1.0, 0.6)
## Within this distance a ship marker also says what the ship is doing.
const ACTIVITY_RANGE_M := 1000.0
## The marker of a captain's ship is wider: ship, captain and his errand.
const CAPTAIN_LABEL_W := 260.0
const COL_WARN := Color(1.0, 0.35, 0.3)
const COL_ENEMY := Color(1.0, 0.25, 0.25)
const COL_CREDITS := Color(1.0, 0.85, 0.4)
const COL_GATE_OPEN := Color(0.45, 0.8, 1.0)
const COL_GATE_LOCKED := Color(1.0, 0.35, 0.3)
const COL_GATE_DAMAGED := Color(1.0, 0.6, 0.15)
const COL_ROUTE := Color(0.5, 1.0, 0.9)
const MARGIN := 28.0
const EDGE_MARGIN := 60.0   ## edge arrows sit this far inside the screen
## Height of the MISSILE tag (share of the screen): above the bound warning (0.26) and the centre warning (0.32).
const MISSILE_Y := 0.22
const COL_ATTACKER := Color(1.0, 0.28, 0.1)
## Station markers show the condition from here down.
const CONDITION_SHOWN_BELOW := 0.7
## Voxels lost by the enemy within one frame that count as a chunk breaking off (marker pulse).
const CHUNK_PULSE_VOXELS := 6
const FONT_SIZE := 18
const COL_FULL := Color(1.0, 0.8, 0.3)
const COL_GAIN := Color(0.45, 0.95, 0.5)
const COL_SPENT := Color(1.0, 0.7, 0.25)
## Seconds the change of a trade stands beside the credits; changes closer than `CHANGE_JOIN_S` add up.
const CHANGE_SHOWN_S := 3.0
const CHANGE_JOIN_S := 1.0
const PURSE_GAP := 22.0
const PURSE_LINE_W := 520.0  ## the top line at its longest: change, credits, both holds
## Combat 2 (docs/plan-combat-2.md, UI): one colour per damage layer, shared by the hit marker and the bars.
const COL_SHIELD := Color(0.3, 0.85, 1.0)
const COL_SHIELD_DOWN := Color(1.0, 0.75, 0.2)
const COL_ARMOR_HIT := Color(0.82, 0.84, 0.88)
const COL_HULL_HIT := Color(1.0, 0.55, 0.2)
const COL_LOCK := Color(1.0, 0.3, 0.25)
const COL_LEAD := Color(1.0, 0.92, 0.45)
## Stage 2(a) track D: the bracket and the marked row of the chosen subsystem.
const COL_SUB := Color(1.0, 0.72, 0.2)
const SUB_ROW_PX := 17.0
const SUB_LIST_W := 200.0
const TURRET_MODE_NAMES: Array[String] = ["AUTO", "DEFEND", "HOLD"]
## `HangarSystem.Mode` names for the drone line (G key).
const DRONE_MODE_NAMES: Array[String] = ["AUTO", "DEFEND", "DOCK"]
## Seconds a kinetic shot of the player counts as "recent" for the matrix hints (shots take time to land).
const KINETIC_MEMORY_S := 2.5
const BEEP_GAP_S := 1.6
## A fight: this long after the last hit given or taken, and while a hostile ship is closer than FIGHT_NEAR_M.
const FIGHT_HOLD_S := 6.0
const FIGHT_NEAR_M := 500.0
## Edge arrows for hostile ships outside the picture: the nearest ones.
const FOE_ARROWS := 3
## The mining hint comes by a rock this close, a gate hint by a gate this close.
const MINE_HINT_M := 300.0
const GATE_SHOWN_M := 3000.0
## Manual-group names of a weapon family on the HUD ("Laser 2  Cannon 2").
const GROUP_LABEL := {"laser": "Laser", "kinetic": "Cannon", "missile": "Missile"}
## The short box of a new game: five keys. The others come as `KEY_HINTS` when they are first of use.
const HELP_LINES: Array[String] = [
	"Mouse: aim",
	"{fire}: laser",
	"{thrust_forward} {strafe_left} {thrust_back} {strafe_right}: fly",
	"{fly_there}: fly there",
	"{help}: all keys",
]
const KEY_HINTS := {
	"fly_keys": "{thrust_up} / {thrust_down}: up / down     {roll_left} / {roll_right}: roll     {brake}: full brake",
	"boost": "{boost}: boost",
	"pick_target": "{pick_target}: pick a target     {system_map}: system map",
	"combat_mode": "{toggle_mode}: mining / combat",
}
## The boost is named after this much thrust, picking a target this far from the home station.
const BOOST_AFTER_S := 3.0
const AWAY_M := 600.0

var ship: Ship
## Contextual one-time hints (bottom centre); others call `hud.hints.show_once(...)`.
var hints: Hints
## The raider the bracket and the bars follow (Main sets and clears it). Dropping it is no kill: only its `died` is.
var pirate: Ship:
	set(v):
		if v != pirate:
			_prev_vox = -1
		pirate = v
		if v != null and is_instance_valid(v):
			_watch_raider(v)
var cam: ShipCamera
var ctrl: PlayerController
var station: Station
var autoplay := false
## The base shuttle logic (Main sets it; null when `escape_enabled` is off).
var escape: Escape
## Combat 2 facade (main sets it; `Combat.current` is the fallback). Hit markers, hints and missile warnings read it.
var combat: Combat
## Build mode on: no flight reticle, hit markers or target brackets (the BuildPanel has its own).
var build_mode := false
## The minimap (a child, made in `_ready`).
var radar: HudRadar
## The match screen (a child), made once a match runs; null in every other game.
var match_hud: MatchHud
## The panels on the left edge (Main sets them): arrows and labels keep off them.
var station_panel: StationPanel
var mission_log: MissionLog
## Warnings on top of the maps (Main puts it into the layer above them).
var map_warnings: MapWarnings

var _t := 0.0
var _help := false   ## the full key list (F1)
var _intro := true   ## the short box of the first seconds; F1 ends it early
var _keys: KeyHelp
var _fps := false
var _pirate_done_at := -1.0  ## `_t` of the last confirmed pirate kill, -1 = none yet
var _bound_raid: RaidDirector
var _player_dead_at := -1.0
var _warn_text := ""
var _warn_until := -1.0
var _font: Font
var _hit_t := 0.0  # seconds of hit marker left
var _pulse := 0.0  # 0..1, kicked when a voxel of the enemy breaks off
var _kill_t := 0.0  # kill confirmation, counts down from killmarker_time
var _prev_vox := -1
var _bar_flash := 0.0
# World 1
var _main_ref: Main
var _bound_events: WorldEvents
var _theft_text := ""
var _theft_until := -1.0
var _change := 0  ## credits gained or spent by the latest trades
var _change_at := -100.0
var _route_at := 0.0
var _route_cache := ""
var _banner_at := 0.0
var _banner_text := ""
const NAV_ARRIVED_M := 150.0  ## a point target (asteroid field) counts as reached within this distance
## A line of a relic's log stays this long.
const LOG_LINE_S := 8.0
const LOG_FONT := 28
const LABEL_STEP := 20.0
const GATE_ENTRY_SHOWN_M := 2500.0  ## the back side of a gate marks its entry within this distance
const LABEL_STEPS := 5  ## tried on each side of the anchor, the preferred direction first
var _claimed: Array[Rect2] = []  ## label rectangles placed this frame
var _text_blocks: Array[Rect2] = []  ## corner readouts drawn this frame: edge arrows and labels keep off them
var _goal_block := Rect2()
var _brackets: Array[Rect2] = []  ## ship brackets drawn this frame: marker labels keep off them, ship labels do not
var _group_row_count := 0
var _nav_key := ""   ## key of the navigation target this frame; its ordinary marker gives way to the NAV marker
var _edge_hold := EdgeHold.new()  ## keeps edge arrows from jumping sides (P4)
var _late_labels: Array[Dictionary] = []  ## pirate, ship and scan labels, placed once the marker rings are claimed
var _pending: Array[Dictionary] = []  ## world markers queued this frame
var _signals: Node = null   ## the `SignalSites` listened to
var _log_queue: Array[String] = []   ## lines of a relic's log still to show
var _log_system := -1   ## the system they belong to
var _log_left := 0.0
var _log_drawn_at := 0.0
var _log_y := -1.0
## The log line on screen, "" when none, and where it stands.
var log_text := ""
var log_box := Rect2()
var signal_box := Rect2()   ## the text of what is here, empty while none is shown
# Combat 2
var _bound_combat: Combat
var _hit_layer := -1  ## Damage.Layer of the last hit the player landed, -1 = none (marker keeps its default colour)
var _kin_t := -100.0  ## `_t` of the player's last kinetic shot
var _beam_hit := false  ## a player beam touches a hostile this frame
var _shield_prev := -1.0  ## shield fraction last frame (rising = recharging)
var _shield_rising := false
var _shield_state_prev := 0
var _incoming_n := 0
var _incoming_pos: Array[Vector3] = []
var _next_beep := 0.0
var _mix_at := -1.0
var _drone_at := -1.0
var _goal := ""   ## `Goals.next_line`, refreshed every frame outside the title screen
var _has_hangar := false
var _mix: Dictionary = {}  ## weapon_mix(ship), refreshed 3 times a second (a block count walks the whole grid)
var _tw_at := -1.0
## The extra line under a ship panel and the height of a site panel (`site_lines`).
const SITE_LINE_H := 22.0
const SITE_PANEL_H := 54.0
var _site := PackedStringArray()
var _site_id := ""
var _site_at := 0.0
var _tw_id := 0
var _tw_n := 0
var _sub_at := -1.0
var _sub_id := 0
var _sub_rows: Array[Dictionary] = []
var _fight_t := -100.0   ## `_t` of the last hit given or taken
var _hostile_near := false
## Hostile ships with an edge arrow in the last frame, nearest first (the legacy `pirate` has its own).
var foe_arrows: Array[Ship] = []
var _pirate_arrow := false
var _hostile_listed := false  ## a hostile ship was in sensor range in the last frame
var _thrust_s := 0.0
var _mine_check := 0.0
var _sub_listed := false  ## the target panel leaves its thruster and weapon line to the subsystem list
var _w0: Dictionary = {}  ## instance id -> weapon count when first seen (target panel "weapons left")


func _ready() -> void:
	# Parent is a CanvasLayer, not a Control: size must follow the viewport by hand.
	var gate := TitleGate.new()
	gate.target = self
	gate.show_after = true
	add_child(gate)
	position = Vector2.ZERO
	_fit()
	get_viewport().size_changed.connect(_fit)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_font = ThemeDB.fallback_font
	hints = Hints.new()
	hints.store = _hint_store
	hints.quiet = _hints_quiet
	hints.applies = _hint_applies
	add_child(hints)
	for outpost: bool in [false, true]:
		var m := StationMarker.new()
		m.hud = self
		m.outpost = outpost
		add_child(m)
	radar = HudRadar.new()
	radar.hud = self
	add_child(radar)
	_keys = KeyHelp.new()
	add_child(_keys)


## Hides or shows everything on the HUD's layer: readouts, markers, panels and maps (watch and photo mode).
func set_shown(on: bool) -> void:
	(get_parent() as CanvasLayer).visible = on


## Centre message in the usual style, shown for `seconds` seconds.
func show_warning(text: String, seconds: float) -> void:
	_warn_text = text
	_warn_until = _t + seconds


func _fit() -> void:
	size = get_viewport_rect().size


## A page or the pause screen lies over the flight view.
func covered() -> bool:
	return UiModal.is_open() or (is_inside_tree() and get_tree().paused)


## The HUD draws nothing across a page (`MapWarnings` keeps the countdown in view). `_process` does not run while the
## tree is paused, so the pause hides it here; `_process` brings everything back.
func _notification(what: int) -> void:
	if what == NOTIFICATION_PAUSED:
		_keys.visible = false
		modulate.a = 0.0


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("help"):
		_help = not _help
		_intro = false
	elif event.is_action_pressed("debug_info"):
		_fps = not _fps
	elif radar != null and radar.handle_key(event):
		get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	_t += delta
	# Behind the title screen the world still holds the default game, not the one that Continue loads.
	visible = not StartScreen.title_open
	modulate.a = 0.0 if covered() else 1.0
	if match_hud == null and StationMatch.of(_main()) != null:
		match_hud = MatchHud.new()
		match_hud.hud = self
		add_child(match_hud)
		match_hud.bind()
	hints.visible = not in_match()   # they teach the campaign
	_keys.visible = _help and not UiModal.is_open() and not _watching_match()
	# A disabled ship of an escaping player is no death: the crew leaves in the base shuttle (or the tunnel ends first).
	if _player_dead_at < 0.0 and (not is_instance_valid(ship) or not ship.alive) and not (is_instance_valid(ship) and ship.ejects):
		_player_dead_at = _t
	_update_marker(delta)
	bind_combat()
	var m := _main()
	if m != null:
		bind_raid(m.raid)
	_update_combat_ui(delta)
	_bind_world_events()
	_bind_signals()
	_update_goal()
	_offer_mining_hint()
	_offer_key_hints(delta)
	queue_redraw()


## A match runs (docs/plan-match.md): the campaign's goal line, system line and controls box make room for its board.
func in_match() -> bool:
	return match_hud != null and match_hud.running()


func _watching_match() -> bool:
	return match_hud != null and match_hud.watching()


## A match has no economy: no credits, no cargo.
func shows_purse() -> bool:
	return not in_match()


## A lost ship of a match is parked out of the way: its hull, thrusters and speed say nothing.
func shows_ship_readouts() -> bool:
	return not (in_match() and is_instance_valid(ship) and not ship.alive)


## Behind the title screen the world holds the default game: its steps must not count.
func _update_goal() -> void:
	var m := _main()
	var live := m != null and m.state != null and hints.enabled and not StartScreen.title_open and not in_match()
	_goal = Goals.next_line(m) if live and is_instance_valid(ship) and ship.alive and not ship.is_escape else ""
	# Past the first steps the line shows a long goal.
	if _goal == "" and live and m.chronicle != null and is_instance_valid(ship) and ship.alive and not ship.is_escape:
		_goal = m.chronicle.next_line


## Hit marker state: beam on the enemy, chunk pulse, kill confirmation.
func _update_marker(delta: float) -> void:
	var t := Tuning.g()
	_hit_t = maxf(_hit_t - delta, 0.0)
	_pulse = maxf(_pulse - delta * 5.0, 0.0)
	_kill_t = maxf(_kill_t - delta, 0.0)
	_bar_flash = maxf(_bar_flash - delta * 4.0, 0.0)
	if _hit_t <= 0.0:
		_hit_layer = -1
	_beam_hit = false
	if is_instance_valid(ship) and ship.alive:
		for bm in ship.beams:
			var btv: Variant = bm.get("target")
			if (bm["hit"] as bool) and btv != null and is_instance_valid(btv) and _hostile(btv as Object):
				_beam_hit = true
	if is_instance_valid(ship) and ship.alive and is_instance_valid(pirate) and pirate.alive:
		for bm in ship.beams:
			if not (bm["hit"] as bool):
				continue
			var tv: Variant = bm.get("target")
			if tv == null or not is_instance_valid(tv):
				continue
			var tb := tv as VoxelBody
			if tb != null and (tb == pirate or tb.source_body == pirate):
				_hit_t = t.hitmarker_time
		if pirate.grid != null:
			if _prev_vox >= 0 and _prev_vox - pirate.grid.count >= CHUNK_PULSE_VOXELS:
				_pulse = 1.0
				_bar_flash = 1.0
			_prev_vox = pirate.grid.count


## Listens to the raiders of `raid`, so the death of one the HUD does not follow is confirmed too. Safe to call every frame.
func bind_raid(raid: RaidDirector) -> void:
	if raid == _bound_raid or raid == null:
		return
	_bound_raid = raid
	raid.raider_spawned.connect(_on_raider_spawned)
	for s in raid.raiders():
		_watch_raider(s)


func _on_raider_spawned(s: Ship, _ai: PirateAI) -> void:
	_watch_raider(s)


func _watch_raider(s: Ship) -> void:
	if not s.died.is_connected(_confirm_kill):
		s.died.connect(_confirm_kill)


## A raider really died: the marker at the reticle and "Pirate destroyed", for every one of them. A raider that escapes
## or stays behind with the home system never emits `died`.
func _confirm_kill() -> void:
	_pirate_done_at = _t
	_kill_t = Tuning.g().killmarker_time


func _text(pos: Vector2, s: String, col: Color, size := FONT_SIZE, align := HORIZONTAL_ALIGNMENT_LEFT, width := -1.0) -> void:
	# Soft shadow keeps text readable on bright rock.
	_font.draw_string(get_canvas_item(), pos + Vector2(1.5, 1.5), s, align, width, size, Color(0, 0, 0, 0.6))
	_font.draw_string(get_canvas_item(), pos, s, align, width, size, col)


func _project(world_pos: Vector3) -> Dictionary:
	# Returns {"p": Vector2 screen position (mirrored when behind), "behind": bool}.
	var p := cam.unproject_position(world_pos)
	var behind := cam.is_position_behind(world_pos)
	if behind:
		p = size - p
	return {"p": p, "behind": behind}


## Microseconds spent in `_draw` summed over all HUDs and the number of draws (tools/measure_map.gd).
static var draw_us := 0
static var draw_n := 0


func _draw() -> void:
	var t0 := Time.get_ticks_usec()
	_draw_all()
	draw_us += Time.get_ticks_usec() - t0
	draw_n += 1


func _draw_all() -> void:
	_claimed.clear()
	_late_labels.clear()
	_text_blocks.clear()
	_goal_block = Rect2()
	_brackets.clear()
	_group_row_count = 0
	_hostile_near = false
	foe_arrows.clear()
	_pirate_arrow = false
	_hostile_listed = false
	if _watching_match():
		return   # the ship at this screen is parked out of the way; the match screen draws the rest
	if in_match():
		_claimed.append_array(match_hud.blocks())
	if radar != null and radar.visible:
		_claimed.append(radar_block())   # labels keep off the minimap
	_claimed.append_array(panel_blocks())
	if not is_instance_valid(cam) or not is_instance_valid(ship):
		_draw_messages()
		return
	var col := COL_COMBAT if ship.mode == Ship.Mode.COMBAT else COL_MINING
	var m := _main()
	_nav_key = m.nav.key if m != null and m.nav != null and m.nav.is_set() else ""
	var tunnel := m != null and m.jump != null and m.jump.state == JumpController.State.TUNNEL
	_draw_damage_flash()
	if ship.alive and not build_mode and not tunnel:
		_draw_reticle(col)
		_draw_soft_target()
		_draw_sub_bracket()
		_draw_hitmarker()
		_draw_target_panel()
	_draw_readouts(col)
	if ship.alive and not tunnel:
		_draw_shield_bar()
		if not build_mode:
			_draw_weapon_groups()
	_claim_readouts()
	if ship.alive and not tunnel:   # threats stay in view while building; their arrows keep off the readouts
		_draw_pirate()
		_draw_threats()
	_draw_world1(m, tunnel)
	if ship.is_escape and ship.alive and not tunnel and not build_mode:
		_draw_shuttle_aids()
	if ship.alive and not tunnel and not build_mode and not ship.is_escape:
		_draw_autopilot(m)
	_flush_markers()
	_draw_messages()
	if help_shown():
		_draw_help()
	if _fps:
		_text(Vector2(MARGIN, fps_y(size.y)), "%d FPS" % Engine.get_frames_per_second(), COL_DIM, FPS_FONT)


const FPS_FONT := 14


## Baseline of the frame rate: under the last row of the left column, which stands 12 px above the bottom margin.
static func fps_y(view_h: float) -> float:
	return view_h - 10.0


func _draw_damage_flash() -> void:
	var f := clampf(ship.hit_flash, 0.0, 1.0)
	if f <= 0.01:
		return
	var steps := 8
	for i in steps:
		var a := f * 0.32 * (1.0 - float(i) / steps)
		var th := 14.0
		var off := i * th
		var c := Color(1.0, 0.1, 0.05, a)
		draw_rect(Rect2(0, off, size.x, th), c)
		draw_rect(Rect2(0, size.y - off - th, size.x, th), c)
		draw_rect(Rect2(off, 0, th, size.y), c)
		draw_rect(Rect2(size.x - off - th, 0, th, size.y), c)


func _draw_reticle(col: Color) -> void:
	var cam_pos := cam.global_position
	# Nose marker: where the ship is actually pointing.
	var nose := _project(cam_pos + ship.forward() * 1000.0)
	var nose_behind: bool = nose["behind"]
	if not nose_behind:
		var n: Vector2 = nose["p"]
		var c := Color(col.r, col.g, col.b, 0.75)
		draw_line(n + Vector2(-9, 0), n + Vector2(-3, 0), c, 2.0)
		draw_line(n + Vector2(9, 0), n + Vector2(3, 0), c, 2.0)
		draw_line(n + Vector2(0, 9), n + Vector2(0, 3), c, 2.0)
	# Aim reticle: where the mouse aim points.
	if is_instance_valid(ctrl):
		var dir := -ctrl.aim.z
		var aim := _project(cam_pos + dir * 1000.0)
		var aim_behind: bool = aim["behind"]
		if not aim_behind:
			var a: Vector2 = aim["p"]
			var r := 17.0
			draw_arc(a, r, 0.0, TAU, 40, Color(col.r, col.g, col.b, 0.85), 2.0, true)
			draw_circle(a, 2.0, col)
			if ship.mode_timer > 0.0:
				var t := Tuning.g().mode_switch_time
				var frac := clampf(1.0 - ship.mode_timer / maxf(t, 0.01), 0.0, 1.0)
				draw_arc(a, r + 7.0, -PI * 0.5, -PI * 0.5 + TAU * frac, 40, Color(1, 1, 1, 0.95), 3.0, true)
			if ship.mode_timer > 0.0 or ship.mode == Ship.Mode.COMBAT:
				for k in 4:
					var v := Vector2.from_angle(k * PI * 0.5 + PI * 0.25)
					draw_line(a + v * (r + 2.0), a + v * (r + 8.0), Color(col.r, col.g, col.b, 0.85), 2.0)


func _draw_pirate() -> void:
	if not is_instance_valid(pirate) or not pirate.is_inside_tree() or not pirate.alive or pirate.grid == null:
		return
	var pos := pirate.global_position
	var dist := cam.global_position.distance_to(pos)
	var pr := _project(pos)
	var p: Vector2 = pr["p"]
	var label := "Pirate  %d m" % roundi(dist)
	_hostile_listed = _hostile_listed or dist <= Sensors.range_of(ship)
	if pos.distance_to(ship.global_position) < FIGHT_NEAR_M:
		_hostile_near = true
	var margin := 60.0
	var behind: bool = pr["behind"]
	var on_screen := not behind and p.x > margin and p.x < size.x - margin \
			and p.y > margin and p.y < size.y - margin
	if on_screen:
		var h := clampf(900.0 / maxf(dist, 20.0), 14.0, 46.0)
		var c := COL_ENEMY
		if _hit_t > 0.0:
			c = Color(1.0, 0.9, 0.7)
			h *= 1.0 - 0.12 * _pulse
		var l := h * 0.5
		for sx: float in [-1.0, 1.0]:
			for sy: float in [-1.0, 1.0]:
				var corner := p + Vector2(sx * h, sy * h)
				draw_line(corner, corner - Vector2(sx * l, 0), c, 2.0)
				draw_line(corner, corner - Vector2(0, sy * l), c, 2.0)
		_brackets.append(Rect2(p - Vector2(h, h), Vector2(h * 2.0, h * 2.0 + 38.0)))   # with the bars below it
		_queue_label(p + Vector2(-120, h + 22), label, c, 16, 240.0)
		_bar(p + Vector2(-h, h + 28), Vector2(h * 2.0, 5), pirate.hull_fraction(), _enemy_bar_col())
		var psh := shield_info(pirate.shield, false)
		if psh["visible"] as bool:
			_bar(p + Vector2(-h, h + 35), Vector2(h * 2.0, 3), psh["frac"] as float, psh["col"] as Color)
	else:
		# Edge arrow pointing towards the pirate.
		_pirate_arrow = true
		var centre := size * 0.5
		var d := _held_edge_dir("pirate", pos, p - centre)
		var e := edge_point(d)
		var perp := Vector2(-d.y, d.x)
		var tri := PackedVector2Array([e + d * 14.0, e - d * 10.0 + perp * 11.0, e - d * 10.0 - perp * 11.0])
		draw_colored_polygon(tri, COL_ENEMY)
		var tp := clear_of_panels(e - d * 34.0, label_width(label, 15) * 0.5)
		tp.x = clampf(tp.x, 130.0, size.x - 130.0)
		_queue_label(tp + Vector2(-120, 6), label, COL_ENEMY, 15, 240.0)


func _enemy_bar_col() -> Color:
	if _bar_flash > 0.0:
		return Color(1.0, 1.0, 0.8)
	return COL_ENEMY


## Cross marker on the aim reticle while the beam burns the enemy; a big X for a kill.
func _draw_hitmarker() -> void:
	if not is_instance_valid(ctrl) or not is_instance_valid(cam):
		return
	var aim := _project(cam.global_position + (-ctrl.aim.z) * 1000.0)
	if aim["behind"] as bool:
		return
	var a: Vector2 = aim["p"]
	if _hit_t > 0.0:
		var k := clampf(_hit_t / maxf(Tuning.g().hitmarker_time, 0.01), 0.0, 1.0)
		var inner := 9.0 - 3.0 * _pulse
		var outer := 21.0 + 7.0 * _pulse
		var c := hit_marker_colour()
		c.a = 0.55 + 0.45 * k
		if _pulse >= 0.01:
			c = Color(1.0, 0.3, 0.2, 1.0)
		for kk in 4:
			var v := Vector2.from_angle(kk * PI * 0.5 + PI * 0.25)
			draw_line(a + v * inner, a + v * outer, c, 3.0, true)
	if _kill_t > 0.0:
		var f := 1.0 - _kill_t / maxf(Tuning.g().killmarker_time, 0.01)
		var al := clampf(_kill_t / 0.4, 0.0, 1.0)
		var rr := 14.0 + 40.0 * f
		var c := Color(1.0, 0.25, 0.2, al)
		for kk in 4:
			var v := Vector2.from_angle(kk * PI * 0.5 + PI * 0.25)
			draw_line(a + v * rr * 0.45, a + v * rr, c, 4.0, true)
		draw_arc(a, rr * 1.2, 0.0, TAU, 40, Color(1.0, 0.6, 0.3, al * 0.7), 2.0, true)


## Target readout under the mode label: the soft target (else the pirate) with shield bar over hull bar,
## thrusters and weapons left.
func _draw_target_panel() -> void:
	_sub_listed = false
	var nest := Subsystems.focus(ship) as NpcStation
	var tg := panel_target()
	var site := site_lines()
	if tg == null and site.is_empty():
		return
	var cx := size.x * 0.5
	var y := target_panel_y(size, help_shown(), radar != null and radar.visible)
	if in_match():
		y = maxf(y, MatchHud.BOARD_BOTTOM + 62.0)   # below the board and the mode line
	if tg == null:
		var w := _draw_site_panel(cx, y, site)
		if nest != null:
			_draw_target_subsystems(nest, cx + w * 0.5, y, "")
		return
	var frac := tg.hull_fraction()
	var sh := shield_info(tg.shield, false)
	var has_sh: bool = sh["visible"]
	var dy := 10.0 if has_sh else 0.0
	var own := captain_label(_main(), tg)
	var warlord := Warlords.tag(tg)
	var warn_col := _enemy_bar_col() if own.is_empty() else COL_ALLY
	var doing := NpcPilot.activity_of(tg) if own.is_empty() else own["doing"] as String
	if not warlord.is_empty():
		doing = "%s, bounty %s" % [warlord["byname"], format_credits(warlord["bounty"] as int)]
	# The list beside it counts thrusters and weapons itself: the one line of both goes then. A picked nest behind its guard has the
	# list, since the choice is made on it.
	var listed := nest == null and not _target_subsystems(tg).is_empty()
	var line := 0.0 if listed else 19.0
	var height := 59.0 + line + dy + (19.0 if doing != "" else 0.0)
	var site_y := y - 22 + height + 16.0
	if not site.is_empty():
		height += SITE_LINE_H
	draw_rect(Rect2(cx - 150, y - 22, 300, height), Color(0, 0, 0, 0.28))
	_claimed.append(Rect2(cx - 150, y - 22, 300, height))
	if not site.is_empty():   # the picked nest or hulk, under its guard
		_text(Vector2(cx - 200, site_y - 4.0), site[1], COL_TEXT, 15, HORIZONTAL_ALIGNMENT_CENTER, 400.0)
	if doing != "":
		_text(Vector2(cx - 140, y + 39 + line + dy), doing, COL_DIM, 14, HORIZONTAL_ALIGNMENT_LEFT, 280.0)
	var title_col := COL_ENEMY if _is_hostile_ship(tg) else (COL_TEXT if own.is_empty() else COL_ALLY)
	_text(Vector2(cx - 140, y - 2), target_title(tg) if own.is_empty() else own["name"] as String, title_col, 17)
	_text(Vector2(cx + 140 - 100, y - 2), "%d %%" % roundi(frac * 100.0), COL_TEXT, 17, HORIZONTAL_ALIGNMENT_RIGHT, 100.0)
	if has_sh:
		var shc: Color = sh["col"]
		_bar(Vector2(cx - 140, y + 6), Vector2(280, 5), sh["frac"] as float, shc)
		if sh["down"] as bool:
			_text(Vector2(cx - 140, y - 2), sh["text"] as String, shc, 15, HORIZONTAL_ALIGNMENT_CENTER, 280.0)
	_bar(Vector2(cx - 140, y + 6 + dy), Vector2(280, 9), frac, warn_col)
	var th := tg.n_thrusters
	var th0 := tg.n_thrusters_initial
	var wn := _target_weapons(tg)
	var key := tg.get_instance_id()
	if not _w0.has(key) or (_w0[key] as int) < wn:
		_w0[key] = maxi(wn, tg.n_lasers_initial)
	var w0: int = _w0[key]
	if not listed:
		_text(Vector2(cx - 140, y + 38 + dy), "Thrusters  %d / %d" % [th, th0], COL_WARN if th * 3 < th0 else COL_TEXT, 15)
		_text(Vector2(cx, y + 38 + dy), "Weapons  %d / %d" % [wn, w0], COL_WARN if wn == 0 else COL_TEXT, 15, HORIZONTAL_ALIGNMENT_RIGHT, 140.0)
	_sub_listed = listed
	if nest == null:
		_draw_target_subsystems(tg, cx + 150.0, y, "")
	else:
		_draw_target_subsystems(nest, cx + 150.0, y, site[0] if not site.is_empty() else "PIRATE NEST")


## The panel of a picked nest or old hulk when no ship is targeted. Returns its width.
func _draw_site_panel(cx: float, y: float, site: PackedStringArray) -> float:
	var w := maxf(300.0, _font.get_string_size(site[1], HORIZONTAL_ALIGNMENT_LEFT, -1.0, 15).x + 24.0)
	draw_rect(Rect2(cx - w * 0.5, y - 22, w, SITE_PANEL_H), Color(0, 0, 0, 0.28))
	_claimed.append(Rect2(cx - w * 0.5, y - 22, w, SITE_PANEL_H))
	_text(Vector2(cx - w * 0.5, y - 2), site[0], COL_TEXT, 17, HORIZONTAL_ALIGNMENT_CENTER, w)
	_text(Vector2(cx - w * 0.5, y + 20), site[1], COL_TEXT, 15, HORIZONTAL_ALIGNMENT_CENTER, w)
	return w


## [title, line] of the picked nest ("Hoard: ...") or old hulk ("Something is still mounted"), [] for anything else.
## Asked twice a second at most: the hoard is rolled anew each time.
func site_lines() -> PackedStringArray:
	var m := _main()
	var ns := m.nav.node() as NpcStation if m != null and m.nav != null and m.nav.is_set() else null
	if ns == null or m.system == null:
		return PackedStringArray()
	if ns.station_id == _site_id and _t < _site_at:
		return _site
	_site_id = ns.station_id
	_site_at = _t + 0.5
	_site = PackedStringArray()
	var info := m.state.galaxy.get_system(ns.system_id)
	if ns.kind == NpcStation.Kind.NEST:
		_site = PackedStringArray([NestKinds.title(ns.entry, ns.kind, ns.faction_id).to_upper(), Plunder.hoard_line(Plunder.hoard(m.state, info, ns.entry))])
	elif Salvage.is_hulk(ns.entry) and not Salvage.unknown_signal(m.state, ns.entry) and Salvage.mount_left(m.state, ns.entry, info.ring):
		_site = PackedStringArray(["OLD HULK", "Something is still mounted"])
	return _site


## The target's subsystems right of its panel, whose right edge is `x` and first line `y`: the middle of the screen stays free for the
## target itself. One row per kind with OK, DAMAGED or LOST; the kind of the chosen one is marked. `of`: whose they are when the panel
## shows another. A nest says what kills it: its core is never a choice. Status is read four times a second.
func _draw_target_subsystems(tg: VoxelBody, x: float, y: float, of: String) -> void:
	var rows := _target_subsystems(tg)
	if rows.is_empty():
		return
	var chosen := subsystem_kind_of(tg, ship.target_sub) if Subsystems.focus(ship) == tg else -1
	var nest := tg is NpcStation
	var left := x + 14.0
	var box := Rect2(x + 6.0, y - 22.0, SUB_LIST_W, 30.0 + SUB_ROW_PX * (rows.size() + (1 if nest else 0)))
	draw_rect(box, Color(0, 0, 0, 0.28))
	_claimed.append(box)
	var inner := SUB_LIST_W - 16.0
	_text(Vector2(left, y - 5), InputSetup.expand("%s  ({target_subsystem})" % ("AIM AT" if of == "" else of)), COL_DIM, 13, HORIZONTAL_ALIGNMENT_LEFT, inner)
	if nest:
		_text(Vector2(left, y - 2 + SUB_ROW_PX * (rows.size() + 1)), "The nest dies with its core", COL_DIM, 13, HORIZONTAL_ALIGNMENT_LEFT, inner)
	elif of == "":
		_text(Vector2(left, y - 5), "%d m/s" % roundi(tg.linear_velocity.length()), COL_DIM, 13, HORIZONTAL_ALIGNMENT_RIGHT, inner)
	var ry := y - 2 + SUB_ROW_PX
	for r in rows:
		var d := subsystem_row(r, chosen)
		_text(Vector2(left, ry), d["left"] as String, d["col"] as Color, 15)
		_text(Vector2(left, ry), d["right"] as String, d["col"] as Color, 15, HORIZONTAL_ALIGNMENT_RIGHT, inner)
		ry += SUB_ROW_PX


func _target_subsystems(t: VoxelBody) -> Array[Dictionary]:
	if t.get_instance_id() != _sub_id or _t >= _sub_at:
		_sub_id = t.get_instance_id()
		_sub_at = _t + 0.25
		_sub_rows = Subsystems.status(t)
	return _sub_rows


## The `Subsystems.Kind` of grid index `idx` on `t`, -1 for none.
static func subsystem_kind_of(t: VoxelBody, idx: int) -> int:
	if t == null or t.grid == null or idx < 0 or idx >= t.grid.cells.size():
		return -1
	return Subsystems.kind_of(t.grid.cells[idx])


## One row of the subsystem list from a `Subsystems.status` entry: {"left": "> Thrusters", "right": "4 / 6  DAMAGED", "col"}.
## `chosen` is the kind of the chosen subsystem (-1 none): its row starts with ">".
static func subsystem_row(r: Dictionary, chosen: int) -> Dictionary:
	var st: int = r["state"]
	var word := "OK"
	var col := COL_TEXT
	if st == Subsystems.LOST:
		word = "LOST"
		col = COL_WARN
	elif st == Subsystems.DAMAGED:
		word = "DAMAGED"
		col = COL_SUB
	var mark := "> " if (r["kind"] as int) == chosen else "  "
	return {"left": mark + Subsystems.kind_label(r["kind"] as int), "right": "%d / %d  %s" % [r["alive"] as int, r["total"] as int, word],
			"col": COL_LOCK if (r["kind"] as int) == chosen and st != Subsystems.LOST else col}


## The bracket on the subsystem the player chose on his target.
func _draw_sub_bracket() -> void:
	var st := Subsystems.focus(ship)
	if ship.target_sub < 0 or st == null or not Subsystems.is_choice(st, ship.target_sub):
		return
	var wp := Subsystems.world_point(st, ship.target_sub)
	var pr := _project(wp)
	if pr["behind"] as bool:
		return
	var p: Vector2 = pr["p"]
	if p.x < 40.0 or p.x > size.x - 40.0 or p.y < 40.0 or p.y > size.y - 40.0:
		return
	var h := clampf(260.0 / maxf(cam.global_position.distance_to(wp), 10.0), 7.0, 18.0)
	var l := h * 0.6
	for sx: float in [-1.0, 1.0]:
		for sy: float in [-1.0, 1.0]:
			var corner := p + Vector2(sx * h, sy * h)
			draw_line(corner, corner - Vector2(sx * l, 0), Color(0, 0, 0, 0.7), 4.5)
			draw_line(corner, corner - Vector2(0, sy * l), Color(0, 0, 0, 0.7), 4.5)
			draw_line(corner, corner - Vector2(sx * l, 0), COL_SUB, 2.5)
			draw_line(corner, corner - Vector2(0, sy * l), COL_SUB, 2.5)
	_text(p + Vector2(-80, -h - 8.0), Subsystems.kind_name(subsystem_kind_of(st, ship.target_sub)).to_upper(), COL_SUB, 14, HORIZONTAL_ALIGNMENT_CENTER, 160.0)


## Bottom left in the base shuttle, instead of hull and weapons: what it is and where the rebuild is.
func _draw_shuttle_panel(y: float) -> void:
	_claimed.append(Rect2(0.0, y - 114.0, 640.0, 90.0))   # no marker label on these lines
	_text(Vector2(MARGIN, y - 90), "BASE SHUTTLE", COL_TEXT, 22)
	var dock := escape.nearest_dock() if escape != null else {}
	_text(Vector2(MARGIN, y - 58), escape.next_ship_line(dock.get("id", "") as String) if escape != null else "", COL_DIM, 16)
	if dock.is_empty():
		_text(Vector2(MARGIN, y - 36), "No friendly dock in this system: take a gate", COL_WARN, 16)
		return
	var label := "Rebuild dock %s  %s" % [dock["name"] as String, StationMarker.format_distance(dock["dist"] as float)]
	_text(Vector2(MARGIN, y - 36), label, COL_ROUTE, 16)
	_world_marker(dock["pos"] as Vector3, label, COL_ROUTE, true, true, "rebuild_dock")


## One line under the target readout: what the autopilot flies to, else the key that sends it to the picked target.
func _draw_autopilot(m: Main) -> void:
	var helm := Helm.of(m) if m != null else null
	if helm == null or in_match():
		return
	var text := helm.status_line()
	if text == "" and m.nav != null and m.nav.valid(m.state.current_system):
		var verb := "fly through" if m.nav.kind == MapMath.K_GATE else ("mine" if helm.would_mine(m.nav.node() as VoxelBody) else "fly to")
		text = InputSetup.expand("{fly_there}: %s %s" % [verb, m.nav.label])
	if text == "":
		return
	var y := target_panel_y(size, help_shown(), radar != null and radar.visible)
	if panel_target() != null:
		y += (73.0 if _sub_listed else 92.0) + (SITE_LINE_H if not site_lines().is_empty() else 0.0)
	elif not site_lines().is_empty():
		y += SITE_PANEL_H
	_claimed.append(Rect2(size.x * 0.5 - 360.0, y - 18.0, 720.0, 24.0))
	_text(Vector2(size.x * 0.5 - 450.0, y), text, COL_ROUTE, 16, HORIZONTAL_ALIGNMENT_CENTER, 900.0)


## Base shuttle aids (Builder 1 P5): the 3 s prediction line, the marker of the player's wreck with its countdown,
## the line about the cargo in it and the autopilot line. Texts and numbers come from `ShuttleAids` and `Escape`.
func _draw_shuttle_aids() -> void:
	if escape == null:
		return
	_draw_prediction_line()
	var w := escape.player_wreck()
	if w != null and w.is_inside_tree() and not w.is_queued_for_deletion():
		_world_marker(w.com_world(), ShuttleAids.wreck_label(w.life_left, w.crumbling), COL_WARN, false, true)
	var cargo := escape.cargo_line()
	if cargo != "":
		_text(Vector2(MARGIN, size.y - MARGIN - 14.0), cargo, COL_WARN if cargo.contains("lost") else COL_DIM, 16)
	_draw_home_note()


## The width a line of the big warning has.
const WARN_W := 800.0

## Baseline of the "Next:" line above the bottom margin, over the shield bar.
const GOAL_UP := 182.0

## Distance of the home/autopilot line above the bottom edge. It sits in the left column above the shield bar
## (baselines 156 and 146 px up), clear of the route line (MARGIN + 38), the raid line (MARGIN + 60) and the
## battle banner (MARGIN + 84) at the top centre, which this line used to overprint.
const HOME_NOTE_UP := 182.0


## Baseline of the home/autopilot line for a HUD `size_y` pixels high.
static func home_note_y(size_y: float) -> float:
	return size_y - HOME_NOTE_UP


## Baselines (px above the bottom edge) of the other left-column rows of the shuttle HUD: panel (118, 86, 64), the
## cargo line (42), the shield text and bar (156, 146). `test_shuttle_home` keeps `HOME_NOTE_UP` off all of them.
static func left_column_rows_up() -> Array[float]:
	return [118.0, 86.0, 64.0, 42.0, 156.0, 146.0]


## "Home: fly to the rebuild dock" while the shuttle is controlled by hand, the autopilot line while it flies itself.
func _draw_home_note() -> void:
	var at := Vector2(MARGIN, home_note_y(size.y))
	if escape.homing():
		_text(at, "AUTOPILOT: flying to the rebuild dock. Any flight key takes over.", COL_ROUTE, 18)
	else:
		_text(at, InputSetup.expand("{shuttle_home}: fly to the rebuild dock"), COL_DIM, 16)


## Where the shuttle is in 0.5 .. 3 s if its velocity stays: a line with a dot per second and the end marked "3 s".
func _draw_prediction_line() -> void:
	if ship.speed() < 1.0 or not ship.is_inside_tree():
		return
	var from := ship.get_global_transform_interpolated().origin
	var pts := ShuttleAids.predict_points(from, ship.linear_velocity)
	var col := Color(COL_ROUTE, 0.75)
	var last := Vector2.ZERO
	var have_last := false
	for i in pts.size():
		var pr := _project(pts[i])
		var behind: bool = pr["behind"]
		var p: Vector2 = pr["p"]
		if not behind and have_last:
			draw_line(last, p, Color(col, col.a * (1.0 - 0.5 * float(i) / float(pts.size()))), 2.0, true)
		have_last = not behind
		last = p
		if not behind and i > 0 and i % 2 == 0:
			draw_circle(p, 3.0, col)
			if i == pts.size() - 1:
				_text(p + Vector2(-30.0, -10.0), "3 s", col, 14, HORIZONTAL_ALIGNMENT_CENTER, 60.0)


func _draw_readouts(col: Color) -> void:
	if not shows_ship_readouts():
		return
	var y := size.y - MARGIN
	if ship.is_escape and ship.alive:
		_draw_shuttle_panel(y)
		_draw_readouts_common(col)
		return
	# Left bottom: ship state.
	var hull := roundi(ship.hull_fraction() * 100.0) if ship.alive else 0
	var hull_col := COL_TEXT if hull > 35 else COL_WARN
	_text(Vector2(MARGIN, y - 90), "Hull  %d %%" % hull, hull_col, 22)
	_bar(Vector2(MARGIN, y - 80), Vector2(220, 8), ship.hull_fraction() if ship.alive else 0.0, hull_col)
	var cls := ShipClasses.get_def(ship.class_id) if ship.class_id != "" else null
	if cls != null:
		_text(Vector2(MARGIN, y - 58), cls.display_name, COL_DIM, 16)
	_text(Vector2(MARGIN, y - 36), "Thrusters  %d / %d" % [ship.n_thrusters, ship.n_thrusters_initial],
			COL_WARN if ship.n_thrusters_initial > 0 and ship.n_thrusters * 3 < ship.n_thrusters_initial else COL_TEXT)
	var lasers := _lasers_left()
	_text(Vector2(MARGIN, y - 12), "Lasers  %d / %d" % [lasers, ship.n_lasers_initial],
			COL_WARN if lasers == 0 and ship.n_lasers_initial > 0 else COL_TEXT)
	if escape != null and escape.hold_fraction() > 0.0:
		var hx := size.x * 0.5 - 110.0
		_text(Vector2(hx, size.y * 0.62), "Hold to eject", COL_WARN, 22, HORIZONTAL_ALIGNMENT_CENTER, 220.0)
		_bar(Vector2(hx, size.y * 0.62 + 10.0), Vector2(220, 8), escape.hold_fraction(), COL_WARN)
	_draw_readouts_common(col)


func _draw_readouts_common(col: Color) -> void:
	if build_mode:
		return   # the ship stands still, and the build panel is in that corner
	var y := size.y - MARGIN
	if _goal != "":
		# Left column, above the home note's height, right of an open panel.
		var half := _font.get_string_size(_goal, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 18).x * 0.5
		var at := clear_of_panels(Vector2(MARGIN + half, y - GOAL_UP), half)
		_text(at - Vector2(half, 0.0), _goal, COL_ROUTE, 18)
		_goal_block = Rect2(at.x - half, at.y - 18.0, half * 2.0, 24.0)

	# Right bottom: speed.
	var sp := ship.speed()
	_text(Vector2(size.x - MARGIN - 260, y - 12), "%d m/s" % roundi(sp), COL_TEXT, 30, HORIZONTAL_ALIGNMENT_RIGHT, 260.0)

	# Top centre: mode.
	var mode_name := "COMBAT" if ship.mode == Ship.Mode.COMBAT else "MINING"
	var label := mode_name
	if ship.is_escape:
		label = "SHUTTLE"
	elif ship.mode_timer > 0.0:
		label = "Switching ..."
	var mode_y := MatchHud.BOARD_BOTTOM + 28.0 if in_match() else MARGIN + 20.0   # clear of the system line above
	_text(Vector2(size.x * 0.5 - 150, mode_y), label, col, 26, HORIZONTAL_ALIGNMENT_CENTER, 300.0)
	_claim_text(size.x * 0.5, mode_y, label, 26)
	if shows_purse():
		_draw_purse()


## The two holds of the purse line: {"text", "full"} for mined ore and for goods, each only while filled, both while
## docked. A plain count while the hold has no limit.
static func purse_entries(s: Ship, docked: bool) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for h: Array in [["Ore", s.ore_used(), s.ore_cap, s.cargo_full], ["Hold", s.goods_used(), s.cargo_cap, false]]:
		var used := h[1] as float
		var cap := h[2] as float
		if used <= 0.0 and not docked:
			continue
		var text := "%s %d" % [h[0], roundi(used)]
		if cap < Tuning.UNLIMITED:
			text += " / %d" % roundi(cap)
		out.append({"text": text, "full": h[3]})
	return out


## Top right: credits (with the change of the latest trade), the holds, the mined ores.
func _draw_purse() -> void:
	var lines: Array[String] = []
	for id: int in ship.cargo:
		var amount: float = ship.cargo[id]
		if amount > 0.0 and id >= 0 and id < Blocks.NAME.size():
			lines.append("%s  %d" % [Blocks.NAME[id], roundi(amount)])
	var wm := _main()
	var mr := get_node_or_null(^"MiningReadout") as MiningReadout  # lights the ore count when mined ore arrives
	var entries := purse_entries(ship, wm != null and wm.docked_at != "")
	# Laid out from the right edge: holds, then credits, then the change.
	var right := size.x - MARGIN
	for i in range(entries.size() - 1, -1, -1):
		var text := entries[i]["text"] as String
		var col := COL_TEXT
		if entries[i]["full"] as bool:
			col = COL_FULL
		elif text.begins_with("Ore") and mr != null:
			col = mr.cargo_colour(COL_TEXT)
		right = _purse_part(right, text, col)
	if wm != null and wm.state != null:
		right = _purse_part(right, format_credits(wm.state.credits), COL_CREDITS)
		var change := credit_change_text()
		if change != "":
			var col := COL_GAIN if _change > 0 else COL_SPENT
			col.a = clampf((_change_at + CHANGE_SHOWN_S - _t) / 0.5, 0.0, 1.0)
			_purse_part(right, change, col)
	var ly := MARGIN + 40
	for l in lines:
		_text(Vector2(size.x - MARGIN - 300, ly), l, COL_DIM, 17, HORIZONTAL_ALIGNMENT_RIGHT, 300.0)
		ly += 22
	if ship.cargo_full:
		_text(Vector2(size.x - MARGIN - 300, ly), "Ore hold full", COL_FULL, 19, HORIZONTAL_ALIGNMENT_RIGHT, 300.0)


## One entry of the purse line ending at `right`; returns where the next one to its left ends.
func _purse_part(right: float, text: String, col: Color) -> float:
	_text(Vector2(right - 300.0, MARGIN + 16), text, col, 20, HORIZONTAL_ALIGNMENT_RIGHT, 300.0)
	return right - _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 20).x - PURSE_GAP


## Screen rectangles of the text blocks in the corners: cargo and ore top right, speed and weapon groups bottom right,
## hull and shield bottom left. `cargo_rows`, `group_rows`: the rows each right-hand column has.
static func corner_blocks(view: Vector2, cargo_rows: int, group_rows: int) -> Array[Rect2]:
	var low := MARGIN + 48.0 + 22.0 * maxi(group_rows, 1)
	var out: Array[Rect2] = [
		Rect2(view.x - MARGIN - 360.0, 0.0, MARGIN + 360.0, MARGIN + 46.0 + 22.0 * cargo_rows),
		Rect2(view.x - MARGIN - 380.0, view.y - low, MARGIN + 380.0, low),
		Rect2(0.0, view.y - MARGIN - 152.0, MARGIN + 260.0, MARGIN + 152.0),
	]
	return out


## Marker labels and edge arrows keep off the readouts. While building only the left column is there.
func _claim_readouts() -> void:
	if build_mode:
		_text_blocks = [corner_blocks(size, 0, 0)[2]]
		_claimed.append_array(_text_blocks)
		return
	if help_shown():
		_claimed.append(help_rect(size, radar != null and radar.visible))
	var rows := 1 if ship.cargo_full else 0
	for id: int in ship.cargo:
		if (ship.cargo[id] as float) > 0.0:
			rows += 1
	_text_blocks = corner_blocks(size, rows, _group_row_count)
	_text_blocks.append(Rect2(size.x - MARGIN - PURSE_LINE_W, 0.0, MARGIN + PURSE_LINE_W, MARGIN + 24.0))
	if _goal_block.has_area():
		_text_blocks.append(_goal_block)
	_claimed.append_array(_text_blocks)


## `e`, a point on the arrow rectangle of a screen of `view`, slid along its edge until it is `pad` clear of `block`.
static func slide_off(e: Vector2, view: Vector2, block: Rect2, pad := 14.0) -> Vector2:
	if not block.grow(pad).has_point(e):
		return e
	var mid := block.get_center()
	if absf(e.y - view.y * 0.5) >= view.y * 0.5 - EDGE_MARGIN - 1.0:   # top or bottom edge
		e.x = block.position.x - pad - 1.0 if mid.x > view.x * 0.5 else block.end.x + pad + 1.0
	else:
		e.y = block.end.y + pad + 1.0 if mid.y < view.y * 0.5 else block.position.y - pad - 1.0
	return e


## Where the label (width `lw`) of the edge arrow at `e` pointing along `d` goes: inward of the arrow, and above or
## below it where the screen edge would push the text back over it.
static func edge_label_at(e: Vector2, d: Vector2, lw: float, view: Vector2) -> Vector2:
	var tp := e - d * 30.0
	tp.x = fit_label_x(tp.x, lw, view.x)
	if Rect2(tp.x - lw * 0.5, tp.y - 10.0, lw, 20.0).intersects(Rect2(e - Vector2(13, 13), Vector2(26, 26))):
		tp.y = e.y + (-30.0 if d.y > 0.0 else 30.0)
	return tp


func _bar(pos: Vector2, sz: Vector2, frac: float, col: Color) -> void:
	draw_rect(Rect2(pos, sz), Color(1, 1, 1, 0.12))
	draw_rect(Rect2(pos, Vector2(sz.x * clampf(frac, 0.0, 1.0), sz.y)), col)


func _lasers_left() -> int:
	# Emitter count of the live ship; the stub and a fresh ship may leave the array empty.
	return ship.lasers_local.size() if ship.alive else 0


## Font size of a warning line: a long one ("2 frigates + 2 fighters, strength 9.4") gets smaller, it is never cut off.
func warn_size(line: String) -> int:
	var font := _font if _font != null else ThemeDB.fallback_font
	var w := font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 40).x
	return 40 if w <= WARN_W else floori(40.0 * WARN_W / w)


func _draw_messages() -> void:
	var cx := size.x * 0.5
	var cy := size.y * 0.32
	if in_match() and is_instance_valid(ship) and not ship.alive:
		return   # the match screen says when the next ship comes
	if is_instance_valid(ship) and ship.ejects and not ship.alive:
		_text(Vector2(cx - 400, cy), "Ship disabled", COL_WARN, 40, HORIZONTAL_ALIGNMENT_CENTER, 800.0)
	elif _player_dead_at >= 0.0:
		_text(Vector2(cx - 400, cy), InputSetup.expand("Ship destroyed: press {restart} to restart"), COL_WARN, 40, HORIZONTAL_ALIGNMENT_CENTER, 800.0)
	elif _t < _warn_until:
		var lines := _warn_text.split("\n")
		for i in lines.size():   # the last line where one alone stands: clear of the reticle
			_text(Vector2(cx - WARN_W * 0.5, cy + (i + 1 - lines.size()) * 44.0), lines[i], COL_WARN, warn_size(lines[i]),
				HORIZONTAL_ALIGNMENT_CENTER, WARN_W)
	elif _pirate_done_at >= 0.0:
		var a := clampf(1.0 - (_t - _pirate_done_at - 6.0) / 2.0, 0.0, 1.0)
		if a > 0.0:
			_text(Vector2(cx - 400, cy), "Pirate destroyed", Color(0.5, 1.0, 0.6, a), 40, HORIZONTAL_ALIGNMENT_CENTER, 800.0)


## The help box's rectangle: it starts right of the radar while the radar is shown (docs/plan-map.md step 6).
static func help_rect(_view: Vector2, radar_shown := true) -> Rect2:
	var left := HudRadar.right_edge() + 16.0 if radar_shown else MARGIN - 12.0
	return Rect2(left, MARGIN + 20 - 24, 300, HELP_LINES.size() * 24.0 + 16.0)


## The short controls box is on screen: in the first seconds, until F1 is used. The full list is `KeyHelp`.
func help_shown() -> bool:
	return _intro and _t < HELP_SECONDS and not build_mode and not UiModal.is_open() and not in_match()


## First text line of the target panel (300 wide, centred, its box starts 22 above). On narrower screens the controls reach under
## it, then it sits below them.
static func target_panel_y(view: Vector2, help: bool, radar_shown := true) -> float:
	var y := MARGIN + 88.0
	var box := help_rect(view, radar_shown)
	if help and box.end.x > view.x * 0.5 - 150.0:
		y = maxf(y, box.end.y + 30.0)
	return y


func _draw_help() -> void:
	var box := help_rect(size, radar != null and radar.visible)
	var x := box.position.x + 12.0
	var y := MARGIN + 20
	draw_rect(box, Color(0, 0, 0, 0.35))
	for i in HELP_LINES.size():
		_text(Vector2(x, y + i * 24.0), InputSetup.expand(HELP_LINES[i]), COL_TEXT, 17)


# --- Combat 2: shield, weapon groups, soft target, lock, lead pip, hit layer, hints, missile warning --------

## The two lines of a raid countdown; `force` names what comes.
static func raid_warning(place: String, seconds: float, dist: float, force := "") -> String:
	var head := Main.WARN_TEXT if force == "" else "%s: %s" % [Main.WARN_TEXT, force]
	return "%s\nAttack on %s in %d s, %s" % [head, place, ceili(seconds), StationMarker.format_distance(dist)]


## He fights or is hit: the hint line and the panel at the bottom leave him alone.
func in_fight() -> bool:
	return _t - _fight_t < FIGHT_HOLD_S or _incoming_n > 0 or _hostile_near


func _hints_quiet() -> bool:
	var m := _main()
	return covered() or in_fight() or (m != null and m.state != null and m.state.creative)


func _hint_store() -> Dictionary:
	var m := _main()
	return m.state.counters if m != null and m.state != null else {}


## Where a hint applies. The rest are asked for where they belong.
func _hint_applies(id: String) -> bool:
	var m := _main()
	if m == null or not is_instance_valid(ship):
		return true
	match id:
		"start":
			return _mining_here(m)
		"gate", "gate_locked", "gate_damaged":
			return m.system.all_gates().any(func(g: Gate) -> bool:
				return is_instance_valid(g) and g.global_position.distance_to(ship.global_position) < GATE_SHOWN_M)
	return true


## At home, by a rock, nothing in the hold.
func _mining_here(m: Main) -> bool:
	if not ship.alive or build_mode or ship.cargo_used() > 0.0 or m.state.current_system != m.state.galaxy.home_id:
		return false
	for r: Variant in m.system.rocks:
		if is_instance_valid(r) and (r as Node3D).global_position.distance_to(ship.global_position) < MINE_HINT_M:
			return true
	return false


func _offer_mining_hint() -> void:
	if _t < _mine_check or hints.seen("start"):
		return
	_mine_check = _t + 0.5
	var m := _main()
	if m != null and m.state != null and is_instance_valid(ship) and _mining_here(m):
		hints.show_once("start", "Mine asteroids with the laser ({fire}). Bring ore to the station.")


## The keys the short box leaves out, each when it is of use for the first time.
func _offer_key_hints(delta: float) -> void:
	var m := _main()
	if m == null or m.state == null or not is_instance_valid(ship) or not ship.alive or build_mode or in_match():
		return
	if Input.is_action_pressed("thrust_forward") and not covered():
		_thrust_s += delta
	var due: Array[String] = []
	if ship.ore_used() > 0.0:
		due.append("fly_keys")
	if _thrust_s >= BOOST_AFTER_S:
		due.append("boost")
	if is_instance_valid(m.station) and m.station.is_inside_tree() and ship.global_position.distance_to(m.station.global_position) > AWAY_M:
		due.append("pick_target")
	if _hostile_listed and ship.mode == Ship.Mode.MINING:
		due.append("combat_mode")
	for id in due:
		hint(id, KEY_HINTS[id] as String)


## Connects to the Combat facade (hit layer, kinetic memory for the hints). Safe to call every frame.
func bind_combat() -> void:
	var c := combat if combat != null and is_instance_valid(combat) else Combat.current
	if c == _bound_combat:
		return
	if _bound_combat != null and is_instance_valid(_bound_combat):
		_bound_combat.hit_landed.disconnect(_on_hit_landed)
		_bound_combat.fired.disconnect(_on_fired)
	_bound_combat = c
	if c != null:
		c.hit_landed.connect(_on_hit_landed)
		c.fired.connect(_on_fired)


func _active_combat() -> Combat:
	return _bound_combat if _bound_combat != null and is_instance_valid(_bound_combat) else null


## A body that is not on the player's team (ships and their torn-off pieces). Stations, rocks, debris of
## nothing: false.
func _hostile(o: Object) -> bool:
	if not is_instance_valid(ship):
		return false
	var t := Combat.team_of(o)
	return t >= 0 and Teams.hostile(ship.team, t)


func _is_hostile_ship(s: Ship) -> bool:
	if s == null:
		return false
	return s == pirate or s.faction_id == "pirates" or (is_instance_valid(ship) and Teams.hostile(ship.team, s.team))


## A pirate by name: the pirates faction, the legacy pirate, or a hostile ship without a faction. A hostile ship of
## another faction (a raider of the cranefolk, say) keeps its faction's name.
static func is_pirate_ship(s: Ship) -> bool:
	return s != null and (s.faction_id == "pirates" or (s.team == 1 and s.faction_id == ""))


func _is_pirate_ship(s: Ship) -> bool:
	return s == pirate or is_pirate_ship(s)


func _on_fired(source: VoxelBody, def: WeaponDef, _muzzle: Vector3, _dir: Vector3) -> void:
	if source == ship and def != null and def.dtype == Damage.Type.KINETIC and def.family != "pd":
		_kin_t = _t


## The player's shot landed on layer `layer` of a hostile: marker colour, matrix hints.
func _on_hit_landed(source: Node, target: VoxelBody, layer: int, _amount: float, _pos: Vector3) -> void:
	if not is_instance_valid(ship) or target == null or not is_instance_valid(target):
		return
	if target == ship:
		_fight_t = _t
		return
	if source != ship or layer == Damage.Layer.ROCK or not _hostile(target):
		return
	_fight_t = _t
	_hit_layer = layer
	_hit_t = Tuning.g().hitmarker_time
	var kinetic := _t - _kin_t < KINETIC_MEMORY_S
	if layer == Damage.Layer.SHIELD and kinetic and not _beam_hit:
		hint("kinetic_on_shield", "Shields soak kinetic rounds. Lasers break shields.")
	elif layer == Damage.Layer.ARMOR and not kinetic and _beam_hit:
		hint("laser_on_armor", "Armor resists lasers. Cannons punch through armor.")


func hint(id: String, text: String) -> void:
	if hints != null:
		hints.show_once(id, text)


## Layer colours: shield cyan, armour pale grey, hull orange.
static func layer_colour(layer: int) -> Color:
	match layer:
		Damage.Layer.SHIELD:
			return COL_SHIELD
		Damage.Layer.ARMOR:
			return COL_ARMOR_HIT
		Damage.Layer.HULL:
			return COL_HULL_HIT
	return Color(1.0, 0.95, 0.8)


## Colour of the hit marker now: the layer of the last hit, the old warm white before any layer is known.
func hit_marker_colour() -> Color:
	return layer_colour(_hit_layer) if _hit_layer >= 0 else Color(1.0, 0.95, 0.8)


func hit_layer() -> int:
	return _hit_layer


## Bar model of a shield: {"visible", "down", "frac", "text", "col", "flicker"}. Hidden without a generator
## (state NONE and no capacity). `rising` = the value grew since the last frame (recharging: the bar flickers).
static func shield_info(sh: ShieldSystem, rising: bool) -> Dictionary:
	var out := {"visible": false, "down": false, "frac": 0.0, "text": "", "col": COL_SHIELD, "flicker": false}
	if sh == null or not is_instance_valid(sh):
		return out
	if sh.state == ShieldSystem.State.NONE and sh.capacity <= 0.0:
		return out
	out["visible"] = true
	if sh.state == ShieldSystem.State.DOWN:
		out["down"] = true
		out["text"] = "Shield down  %d s" % ceili(sh.down_left())
		out["col"] = COL_SHIELD_DOWN
		out["flicker"] = true
		return out
	var f := clampf(sh.fraction(), 0.0, 1.0)
	out["frac"] = f
	out["text"] = "Shield  %d %%" % roundi(f * 100.0)
	out["flicker"] = rising and f < 0.999
	return out


## Weapon count of a body: every weapon anchor (lasers, cannons, launchers, turrets, point defence).
static func weapon_count(b: VoxelBody) -> int:
	return weapon_count_of(b.grid) if b != null else 0


## The same for a grid, e.g. a ship's design: how many it is built to have.
static func weapon_count_of(g: VoxelGrid) -> int:
	if g == null:
		return 0
	var n := 0
	for id in range(1, Blocks.COUNT):
		if Weapons.is_weapon(id):
			n += g.count_of(id)
	return n


## Soft target when it is a live ship, else the ship the player picked, else the old pirate.
func panel_target() -> Ship:
	if is_instance_valid(ship) and is_instance_valid(ship.soft_target):
		var st := ship.soft_target as Ship
		if st != null and st.alive and st.grid != null and st != ship:
			return st
	var m := _main()
	var picked := m.nav.node() as Ship if m != null and m.nav != null and m.nav.is_set() else null
	if picked != null and picked.alive and picked.grid != null and picked != ship:
		return picked
	if is_instance_valid(pirate) and pirate.alive and pirate.grid != null:
		return pirate
	return null


func _target_weapons(t: Ship) -> int:
	if t.get_instance_id() != _tw_id or _t >= _tw_at:
		_tw_id = t.get_instance_id()
		_tw_at = _t + 0.25
		_tw_n = weapon_count(t)
	return _tw_n


func target_title(t: Ship) -> String:
	var warlord := Warlords.tag(t)
	if not warlord.is_empty():
		return (warlord["name"] as String).to_upper()
	if _is_pirate_ship(t):
		return "PIRATE"
	var cls := ShipClasses.get_def(t.class_id) if t.class_id != "" else null
	return (cls.display_name if cls != null else "Ship").to_upper()


## What the fitted weapons of `b` are, by manual group: {"mix": {1: "Laser 2  Cannon 2", 2: "..."},
## "count": {1: n, 2: n}, "kinetic": bool, "turrets": n, "pd": n}. G1/G2 = manual weapons by `WeaponDef.group`.
static func weapon_mix(b: VoxelBody) -> Dictionary:
	var by_name: Array[Dictionary] = [{}, {}, {}]
	var out := {"mix": {1: "", 2: ""}, "count": {1: 0, 2: 0}, "kinetic": false, "turrets": 0, "pd": 0}
	if b == null or b.grid == null:
		return out
	for id in range(1, Blocks.COUNT):
		var d := Weapons.for_block(id)
		if d == null:
			continue
		var n := b.grid.count_of(id)
		if n <= 0:
			continue
		if d.family == "pd":
			out["pd"] = (out["pd"] as int) + n
		elif d.control == "auto":
			out["turrets"] = (out["turrets"] as int) + n
		else:
			var gi := clampi(d.group, 1, 2)
			var nm := GROUP_LABEL.get(d.family, d.family.capitalize()) as String
			by_name[gi][nm] = (by_name[gi].get(nm, 0) as int) + n
			(out["count"] as Dictionary)[gi] = ((out["count"] as Dictionary)[gi] as int) + n
			if d.dtype == Damage.Type.KINETIC and gi == 1:
				out["kinetic"] = true
	for gi: int in [1, 2]:
		var parts: Array[String] = []
		for nm: String in by_name[gi]:
			parts.append("%s %d" % [nm, by_name[gi][nm] as int])
		(out["mix"] as Dictionary)[gi] = "  ".join(parts)
	return out


## HUD right: one row per weapon group: [{"text", "col"}]. `mix` is `weapon_mix(ship)`, `groups` is `ShipWeapons.groups()` (count, ready,
## reload_left per group; empty = derive from the fitted blocks), `lock` 0..1 progress, `locked` = lock_ready. `drones` is
## `drone_info(ship)` ({} = no hangar, no line): "G  Drones AUTO 3/6 out" (stage 2(a), docs/plan-hangar.md).
static func group_rows(mix: Dictionary, groups: Array[Dictionary], turret_mode: int, mining: bool,
		lock: float, locked: bool, drones: Dictionary = {}) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	var dim := Color(COL_TEXT, 0.55) if mining else COL_TEXT
	var g1: Dictionary = {}
	var g2: Dictionary = {}
	for g in groups:
		match g.get("group", 0) as int:
			1:
				g1 = g
			2:
				g2 = g
	var n1: int = g1.get("count", (mix["count"] as Dictionary)[1]) as int
	var n2: int = g2.get("count", (mix["count"] as Dictionary)[2]) as int
	if n1 > 0:
		var t := InputSetup.label("fire") + "  Guns  " + ((mix["mix"] as Dictionary)[1] as String)
		if mining:
			t += "  (mining beam only)"
		rows.append({"text": t.strip_edges(), "col": dim})
	if n2 > 0:
		var ready: int = g2.get("ready", n2) as int
		var left: float = g2.get("reload_left", 0.0) as float
		var st := ""
		var col := dim
		if mining:
			st = "hold"
		elif locked:
			st = "LOCK"
			col = COL_LOCK
		elif lock > 0.0:
			st = "locking %d %%" % roundi(lock * 100.0)
			col = COL_LEAD
		elif ready > 0:
			st = "ready"
		else:
			st = "reload %d s" % ceili(left)
		rows.append({"text": "%s  Missiles %d  %s" % [InputSetup.label("fire_secondary"), n2, st], "col": col})
	var tn: int = mix["turrets"] as int
	var pd: int = mix["pd"] as int
	# The mode switch (Z) governs every auto weapon: a ship that carries only point defence has it too.
	if tn + pd > 0:
		var mn := TURRET_MODE_NAMES[clampi(turret_mode, 0, TURRET_MODE_NAMES.size() - 1)]
		# PD-only ship: no turrets to count (PD has its own row); Z only steers the fighter targeting there.
		var zk := InputSetup.label("turret_mode")
		var zt := ("%s  Turrets %s (%d)" % [zk, mn, tn]) if tn > 0 else ("%s  Auto weapons %s" % [zk, mn])
		rows.append({"text": zt, "col": COL_TEXT if turret_mode == 0 else COL_LEAD})
	if pd > 0:
		rows.append({"text": "PD %d" % pd, "col": COL_TEXT})
	if not drones.is_empty():
		var dm := DRONE_MODE_NAMES[clampi(drones["mode"] as int, 0, DRONE_MODE_NAMES.size() - 1)]
		rows.append({"text": "%s  Drones %s %d/%d out" % [InputSetup.label("hangar_mode"), dm, drones["out"] as int, drones["cap"] as int],
			"col": COL_TEXT if (drones["mode"] as int) == 0 else COL_LEAD})
	return rows


## The hangar of `b` for the HUD and the radar: {"mode": HangarSystem.Mode, "out": drones flying, "cap": drones the hangars hold,
## "drones": Array[Drone] flying}; {} when the body has no hangar anchor (the line is then hidden).
static func drone_info(b: VoxelBody) -> Dictionary:
	if b == null or not is_instance_valid(b) or b.grid == null or Modules.anchors(b.grid, Blocks.HANGAR_S).is_empty():
		return {}
	return _drone_dict(HangarSystem.attach(b))


static func _drone_dict(hs: HangarSystem) -> Dictionary:
	if hs == null:
		return {}
	var flying := hs.out()
	return {"mode": hs.mode, "out": flying.size(), "cap": hs.capacity(), "drones": flying}


## Incoming missiles that target the player within `missile_warn_dist`: {"count", "pos": Array[Vector3]} (nearest first).
func incoming_info() -> Dictionary:
	var out := {"count": 0, "pos": [] as Array[Vector3]}
	var c := _active_combat()
	if c == null or not is_instance_valid(ship) or not ship.alive or not ship.is_inside_tree():
		return out
	if c.missiles_targeting(ship) <= 0:
		return out
	var ids := c.hostile_missiles(ship.team, ship.global_position, Tuning.g().missile_warn_dist)
	var ps: Array[Vector3] = []
	for id in ids:
		ps.append(c.missile_pos(id))
	var o := ship.global_position
	ps.sort_custom(func(a: Vector3, b: Vector3) -> bool: return o.distance_squared_to(a) < o.distance_squared_to(b))
	out["count"] = ids.size()
	out["pos"] = ps
	return out


func _update_combat_ui(delta: float) -> void:
	if not is_instance_valid(ship) or not ship.alive:
		return
	# Shield: rising value = recharging; the player's first collapse teaches itself once.
	var sh := ship.shield
	var cur := -1.0
	var state := 0
	if sh != null and is_instance_valid(sh):
		cur = sh.fraction()
		state = sh.state
	_shield_rising = cur > _shield_prev + 0.0005 and _shield_prev >= 0.0
	_shield_prev = cur
	if state == ShieldSystem.State.DOWN and _shield_state_prev == ShieldSystem.State.UP:
		hint("shield_collapse", "Your shield collapsed. It comes back on its own after a few seconds out of the fire.")
	_shield_state_prev = state
	# Lock.
	if is_instance_valid(ship.weapons) and ship.weapons.lock_progress() >= 1.0:
		hint("lock", InputSetup.expand("Keep a target in the reticle to lock. {fire_secondary} fires missiles."))
	# Incoming missiles.
	var inc := incoming_info()
	var n: int = inc["count"] as int
	if n > _incoming_n and _t >= _next_beep:
		_next_beep = _t + BEEP_GAP_S
		beep()
	if n > 0:
		hint("missile_in", "Point defense shoots down missiles.")
	_incoming_n = n
	_incoming_pos = inc["pos"] as Array[Vector3]


## The warning sound (missile lock; damage while building).
func beep() -> void:
	var m := _main()
	if m != null and m.sfx != null:
		m.sfx.play("missile_warn", -4.0)


func _draw_shield_bar() -> void:
	var info := shield_info(ship.shield, _shield_rising)
	if not (info["visible"] as bool):
		return
	var y := size.y - MARGIN
	var col: Color = info["col"]
	var a := 1.0
	if info["flicker"] as bool:
		a = 0.55 + 0.45 * absf(sin(_t * 14.0))
	col.a = a
	_text(Vector2(MARGIN, y - 128), info["text"] as String, col, 20)
	_bar(Vector2(MARGIN, y - 118), Vector2(220, 8), info["frac"] as float, col)
	if info["down"] as bool:
		draw_rect(Rect2(Vector2(MARGIN, y - 118), Vector2(220, 8)), col, false, 1.5)


func _draw_weapon_groups() -> void:
	if ship.is_escape:
		return   # the base shuttle carries no weapons
	var rows := weapon_rows()
	var n := rows.size()
	_group_row_count = n
	var y := size.y - MARGIN - 50.0 - float(n - 1) * 22.0
	for r in rows:
		_text(Vector2(size.x - MARGIN - 420, y), r["text"] as String, r["col"] as Color, 17, HORIZONTAL_ALIGNMENT_RIGHT, 420.0)
		y += 22.0


## `group_rows` of the flown ship. In a match, guns that were shot off keep their row, so a dead button says why.
func weapon_rows() -> Array[Dictionary]:
	var rows := group_rows(_ship_mix(), _group_data(), ship.turret_mode, ship.mode != Ship.Mode.COMBAT,
			_lock_progress(), _lock_ready(), _drone_info())
	if in_match() and match_hud.guns_lost():
		rows.push_front({"text": "%s  Guns  destroyed" % InputSetup.label("fire"), "col": COL_WARN})
	return rows


func _ship_mix() -> Dictionary:
	if _mix.is_empty() or _t >= _mix_at:
		_mix_at = _t + 0.33
		_mix = weapon_mix(ship)
	return _mix


## The drone line's numbers, the hangar anchors looked up four times a second (the mode and the counts are read live).
func _drone_info() -> Dictionary:
	if _t >= _drone_at:
		_drone_at = _t + 0.25
		_has_hangar = ship != null and Modules.anchors(ship.grid, Blocks.HANGAR_S).size() > 0
	return _drone_dict(HangarSystem.attach(ship)) if _has_hangar else {}


func _group_data() -> Array[Dictionary]:
	if is_instance_valid(ship.weapons):
		return ship.weapons.groups()
	return []


func _lock_progress() -> float:
	return ship.weapons.lock_progress() if is_instance_valid(ship.weapons) else 0.0


func _lock_ready() -> bool:
	var st := ship.soft_target
	return is_instance_valid(ship.weapons) and st != null and is_instance_valid(st) and ship.weapons.lock_ready(st)


## Bracket around the soft target, lock corners closing with the lock progress, lead pip for kinetic guns.
func _draw_soft_target() -> void:
	var st := ship.soft_target
	if st == null or not is_instance_valid(st) or not st.is_inside_tree():
		return
	var pos := st.global_position
	var dist := cam.global_position.distance_to(pos)
	if cam.is_position_behind(pos):
		return
	var p := cam.unproject_position(pos)
	if p.x < 40.0 or p.x > size.x - 40.0 or p.y < 40.0 or p.y > size.y - 40.0:
		return
	var h := clampf(900.0 / maxf(dist, 20.0), 14.0, 46.0) + 12.0
	_brackets.append(Rect2(p - Vector2(h, h), Vector2(h, h) * 2.0))
	var lock := _lock_progress()
	var locked := _lock_ready()
	var col := Color(1.0, 1.0, 1.0, 0.8)
	var l := h * 0.35
	if lock > 0.0 or locked:
		# corners start wide and close onto the bracket
		var k := 1.0 if locked else lock
		var r := h + 26.0 * (1.0 - k)
		col = COL_LOCK
		for sx: float in [-1.0, 1.0]:
			for sy: float in [-1.0, 1.0]:
				var corner := p + Vector2(sx * r, sy * r)
				draw_line(corner, corner - Vector2(sx * l, 0), Color(0, 0, 0, 0.6), 5.0)
				draw_line(corner, corner - Vector2(0, sy * l), Color(0, 0, 0, 0.6), 5.0)
				draw_line(corner, corner - Vector2(sx * l, 0), col, 3.0)
				draw_line(corner, corner - Vector2(0, sy * l), col, 3.0)
		if locked:
			_text(p + Vector2(-100, h + 56), "LOCKED", COL_LOCK, 20, HORIZONTAL_ALIGNMENT_CENTER, 200.0)
			_brackets.append(Rect2(p + Vector2(-45, h + 36), Vector2(90, 24)))
	else:
		for sx: float in [-1.0, 1.0]:
			for sy: float in [-1.0, 1.0]:
				var corner := p + Vector2(sx * h, sy * h)
				draw_line(corner, corner - Vector2(sx * l, 0), col, 1.5)
				draw_line(corner, corner - Vector2(0, sy * l), col, 1.5)
	if _ship_mix()["kinetic"] as bool and is_instance_valid(ship.weapons):
		var lead := ship.weapons.lead_point(st)
		if not cam.is_position_behind(lead):
			var lp := cam.unproject_position(lead)
			var r2 := 8.0
			var dia := PackedVector2Array([lp + Vector2(0, -r2), lp + Vector2(r2, 0), lp + Vector2(0, r2), lp + Vector2(-r2, 0), lp + Vector2(0, -r2)])
			draw_polyline(dia, Color(0, 0, 0, 0.6), 4.0)
			draw_polyline(dia, COL_LEAD, 2.0)


## Baseline of the MISSILE tag. In a match the board pushes the target panel down, so the tag goes below that.
func missile_y() -> float:
	return maxf(size.y * MISSILE_Y, MatchHud.BOARD_BOTTOM + 174.0) if in_match() else size.y * MISSILE_Y


## Baseline of the "Leaving system" line. In a match the target panel and the missile tag stand where it goes otherwise.
func bound_y() -> float:
	return maxf(size.y * 0.26, missile_y() + 36.0) if in_match() else size.y * 0.26


## Red MISSILE tag with edge arrows towards the incoming missiles.
func _draw_threats() -> void:
	if _incoming_n <= 0:
		return
	var pulse := 0.65 + 0.35 * absf(sin(_t * 9.0))
	var col := Color(COL_WARN, pulse)
	_text(Vector2(size.x * 0.5 - 200, missile_y()), missile_text(_incoming_n), col, 30, HORIZONTAL_ALIGNMENT_CENTER, 400.0)
	var shown := 0
	for wp in _incoming_pos:
		if shown >= 4:
			break
		shown += 1
		var pr := _project(wp)
		var p: Vector2 = pr["p"]
		var margin := 60.0
		if not (pr["behind"] as bool) and p.x > margin and p.x < size.x - margin and p.y > margin and p.y < size.y - margin:
			draw_arc(p, 14.0, 0.0, TAU, 24, col, 2.5, true)
			continue
		var centre := size * 0.5
		var d := p - centre
		if d.length() < 1.0:
			d = Vector2.UP
		d = d.normalized()
		var e := edge_point(d)
		var perp := Vector2(-d.y, d.x)
		draw_colored_polygon(PackedVector2Array([e + d * 14.0, e - d * 10.0 + perp * 11.0, e - d * 10.0 - perp * 11.0]), col)


# --- World 1: system line, route, gate / station / ship markers, status ----------------------------

func _main() -> Main:
	if _main_ref == null or not is_instance_valid(_main_ref):
		var n := get_parent()
		while n != null and not (n is Main):
			n = n.get_parent()
		_main_ref = n as Main
	return _main_ref


## "1 240 Cr": thousands separated by a space.
static func format_credits(n: int) -> String:
	return "%s %s" % [format_units(n), Economy.CREDITS_NAME]


## "1 240"
static func format_units(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	var c := 0
	for i in range(s.length() - 1, -1, -1):
		out = s[i] + out
		c += 1
		if c % 3 == 0 and i > 0:
			out = " " + out
	return ("-" if n < 0 else "") + out


## The notice on arriving at one of his outposts: "Your outpost Far Reach: 1 200 titanium, refinery waits for iron ore".
static func outpost_line(title: String, outpost: Station) -> String:
	var top := GalaxyMap.stored_top(outpost, 1)
	var parts := PackedStringArray(["storage empty" if top.is_empty() else "%s %s" % [format_units(top[0][1] as int), Economy.item_name(top[0][0] as String).to_lower()]])
	var waiting := GalaxyMap.lacking(outpost)
	if not waiting.is_empty():
		parts.append("%s waits for %s" % [(waiting[0][0] as String).replace("_", " "), Economy.item_name(waiting[0][1] as String).to_lower()])
	return "Your outpost %s: %s" % [title, ", ".join(parts)]


## "Route: 3 gates to Home", "" without a route target; "Route to X: blocked" when no open route exists.
static func route_label(st: GameState) -> String:
	if st == null or st.route_target < 0 or st.route_target == st.current_system:
		return ""
	var target := st.galaxy.get_system(st.route_target)
	if target == null:
		return ""
	var nm := st.home_title("Home") if st.route_target == st.galaxy.home_id else target.name
	var path := st.galaxy.route(st.current_system, st.route_target, st)
	if path.is_empty():
		return "Route to %s: blocked" % nm
	var hops := path.size() - 1
	return "Route: %d gate%s to %s" % [hops, "" if hops == 1 else "s", nm]


## Warning while the ship nears the edge of the system, "" inside the soft bound.
static func bound_text(dist_m: float) -> String:
	var t := Tuning.g()
	if dist_m < t.system_soft_bound:
		return ""
	if dist_m >= t.system_hard_bound:
		return "Leaving system (%.1f km): turn back" % (dist_m / 1000.0)
	return "Leaving system (%.1f km)" % (dist_m / 1000.0)


static func lane_colour(style: int) -> Color:
	match style:
		GalaxyMap.LaneStyle.LOCKED:
			return COL_GATE_LOCKED
		GalaxyMap.LaneStyle.DAMAGED:
			return COL_GATE_DAMAGED
	return COL_GATE_OPEN


## Text a gate marker or hint says about its lane: "" when open.
static func lane_note(link: Dictionary, st: GameState) -> String:
	match GalaxyMap.lane_style(link, st):
		GalaxyMap.LaneStyle.LOCKED:
			return "Locked: %s reputation %d (you: %d)" % [GalaxyMap.faction_name(link["faction"] as String),
					link["rep"] as int, st.rep(link["faction"] as String)]
		GalaxyMap.LaneStyle.DAMAGED:
			return "Damaged: repair mission needed"
	return ""


func _bind_world_events() -> void:
	var m := _main()
	if m == null or m.events == null or m.events == _bound_events:
		return
	_bound_events = m.events
	m.events.blocks_stolen.connect(_on_stolen)
	m.events.missions_changed.connect(_on_missions)
	m.events.traded.connect(_on_traded)
	m.events.docked.connect(_on_docked)
	m.events.system_entered.connect(_on_arrived)


func _on_arrived(system_id: int) -> void:
	var m := _main()
	if m == null or m.state == null or m.outposts == null:
		return
	_aim_at_run(m, system_id)
	for e in Outposts.entries_in(m.state, system_id):
		var body: Station = m.outposts.body(e["id"] as String)
		if body != null:
			m.events.notify.emit(outpost_line(e["name"] as String, body), WorldEvents.Level.INFO, "")


## Arriving where his cargo goes, that station is his navigation target, unless he has set one of his own.
func _aim_at_run(m: Main, system_id: int) -> void:
	var sid := Trade.run_target(m.state, m.player)
	if sid == "" or Trade.system_of(sid) != system_id or m.nav == null or (m.nav.is_set() and m.nav.valid(system_id)):
		return
	var ns := m.npc_station_by_id(sid)
	if ns != null:
		m.nav.set_node(MapMath.K_STATION, sid, ns, Trade.name_of_station(m.state, ns.entry, ns.kind, ns.faction_id), system_id)


func _on_stolen(count: int) -> void:
	_theft_text = "Pirates stole %d block%s" % [count, "" if count == 1 else "s"]
	_theft_until = _t + 4.0
	hints.show_once("theft", "Pirates rip out unprotected blocks. Anchors and turrets protect.")


## `units` is negative for a purchase. A sale that had a purchase price also says what it earned.
func _on_traded(station_id: String, item: String, units: float, credits: int) -> void:
	note_credit_change(credits if units > 0.0 else -credits)
	var m := _main()
	if units <= 0.0 or m == null or m.state == null or Trade.profit_note(m.state) == "":
		return
	var row: Dictionary = m.state.trade_log.back()
	if row["station"] != station_id or row["item"] != item:
		return   # not a logged sale (scan data)
	m.events.notify.emit("Sold %d %s at %s: %s\u00a0Cr%s" % [roundi(units), Economy.item_name(item),
			Trade.station_title(m.state, Trade.entry_of(m.state, station_id)), signed_amount(credits), Trade.profit_note(m.state)],
			WorldEvents.Level.INFO, "")


func note_credit_change(cr: int) -> void:
	if cr == 0:
		return
	_change = _change + cr if _t - _change_at < CHANGE_JOIN_S else cr
	_change_at = _t


## "+1,303 Cr" while a change is shown beside the credits, else "".
func credit_change_text() -> String:
	if _change == 0 or _t - _change_at >= CHANGE_SHOWN_S:
		return ""
	return "%s %s" % [signed_amount(_change), Economy.CREDITS_NAME]


## "+1,303" / "-840".
static func signed_amount(n: int) -> String:
	return ("-" if n < 0 else "+") + format_credits(absi(n)).trim_suffix(" " + Economy.CREDITS_NAME)


func _on_docked(station_id: String) -> void:
	var m := _main()
	if m == null or m.state == null:
		return
	# Nobody learns otherwise that the page exists.
	if InputSetup.listed("leads") and not m.state.counters.has(LeadsPage.SEEN_KEY):
		hints.show_once("leads", "{leads}: opportunities, what is worth doing now")
	if station_id == "home":
		return
	if StationMenu.tabs_for(Trade.entry_of(m.state, station_id), station_id).has("Trade"):
		hints.show_once("trading_station", "{station_menu}: Trade buys and sells, Market shows the best runs.")


func _on_missions() -> void:
	var m := _main()
	if m != null and m.state != null and not m.state.missions.is_empty():
		hints.show_once("mission", InputSetup.expand("{mission_log}: missions"))


func _faction_accent(faction_id: String) -> Color:
	if faction_id == "pirates":
		return COL_ENEMY
	var f := Factions.get_def(faction_id)
	if f != null and f.kit != null:
		return f.kit.accent
	return COL_DIM


## Next gate on the route, refreshed twice a second (the route search is not free): the cache lives in SystemScan.
func _next_gate_id(m: Main) -> String:
	return m.scan.next_gate(m)


func _draw_world1(m: Main, tunnel: bool) -> void:
	if m == null or m.state == null or m.state.galaxy == null:
		return
	var st := m.state
	var info: SystemInfo = st.galaxy.get_system(st.current_system) if not in_match() else null   # the board is there
	if info != null:
		var fac := "Home system" if info.type == SystemInfo.Type.HOME else GalaxyMap.faction_name(info.faction)
		_text(Vector2(size.x * 0.5 - 300, MARGIN - 8), "%s  ·  %s  ·  %s" % [info.name, GalaxyMap.band_name(info.ring), fac],
				COL_TEXT, 17, HORIZONTAL_ALIGNMENT_CENTER, 600.0)
	if _t >= _route_at:
		_route_at = _t + 0.5
		_route_cache = route_label(st)
	var rl := _route_cache if not in_match() else ""
	if rl != "":
		_text(Vector2(size.x * 0.5 - 300, MARGIN + 38), rl, COL_ROUTE, 16, HORIZONTAL_ALIGNMENT_CENTER, 600.0)
	if m.home_keeper != null and m.home_keeper.away and m.raid != null:
		# The countdown is the station panel's "Away: raid in N s"; one line only.
		if m.raid.phase == RaidDirector.Phase.WAVE:
			_text(Vector2(size.x * 0.5 - 300, MARGIN + 60), "%s: raid under way" % st.home_title("Home"), COL_WARN, 17, HORIZONTAL_ALIGNMENT_CENTER, 600.0)
	var cx := size.x * 0.5
	_draw_battle_banner(m, tunnel)
	_draw_raid(m, tunnel)
	if m.jump != null and m.jump.charge_left() > 0.0:
		var spool: bool = m.jump.state == JumpController.State.SPOOL
		var txt := "%s  %.1f s" % ["Jump drive spooling" if spool else "Gate charging", m.jump.charge_left()]
		_text(Vector2(cx - 300, size.y * 0.42), txt, COL_ROUTE, 34, HORIZONTAL_ALIGNMENT_CENTER, 600.0)
		if spool:
			_text(Vector2(cx - 300, size.y * 0.42 + 30), InputSetup.expand("{galaxy_map}: cancel"), COL_DIM, 17, HORIZONTAL_ALIGNMENT_CENTER, 600.0)
	var bt := bound_text(ship.global_position.length()) if ship.alive or not in_match() else ""   # a lost one is parked far out
	if bt != "":
		_text(Vector2(cx - 400, bound_y()), bt, COL_WARN, 30, HORIZONTAL_ALIGNMENT_CENTER, 800.0)
	if _t < _theft_until:
		_text(Vector2(cx - 400, size.y * 0.36), _theft_text, Color(1.0, 0.6, 0.2), 28, HORIZONTAL_ALIGNMENT_CENTER, 800.0)
	if m.docked_at != "" and not UiModal.is_open() and not tunnel and not build_mode:
		_text(Vector2(cx - 300, size.y - 124.0), InputSetup.expand("{station_menu}: station menu"), COL_TEXT, 20, HORIZONTAL_ALIGNMENT_CENTER, 600.0)
	if in_match():
		match_hud.queue_marks()   # also while the own ship is lost
	if tunnel or not ship.alive or m.system == null:
		return
	_claim_world_texts(info, rl, bt, cx)
	if build_mode:
		_draw_npc_ships(m)   # hostile ones only
		return
	_draw_gates(m)
	_draw_nav(m)
	_draw_npc_stations(m)
	_draw_adrift(m)
	WorkHud.draw(self, m)
	_draw_signals(m)
	_draw_npc_ships(m)
	_draw_mp_wingmen(m)   # mp wingman


## Claims the lines `_draw_world1` just wrote, so no marker label is drawn over them.
func _claim_world_texts(info: SystemInfo, route_text: String, bound: String, cx: float) -> void:
	if info != null:
		var fac := "Home system" if info.type == SystemInfo.Type.HOME else GalaxyMap.faction_name(info.faction)
		_claim_text(cx, MARGIN - 8.0, "%s  ·  %s  ·  %s" % [info.name, GalaxyMap.band_name(info.ring), fac], 17)
	_claim_text(cx, MARGIN + 38.0, route_text, 16)
	_claim_text(cx, bound_y(), bound, 30)
	if _t < _theft_until:
		_claim_text(cx, size.y * 0.36, _theft_text, 28)


## Top banner while a live battle runs in the system (text from `battle_banner`, refreshed 4 times a second).
func _draw_battle_banner(m: Main, tunnel: bool) -> void:
	if m.live == null or not m.live.is_active():
		_banner_text = ""
		return
	if _t >= _banner_at:
		_banner_at = _t + 0.25
		_banner_text = battle_banner(m.live.sides(), m.state)
	if _banner_text == "":
		return
	var cx := size.x * 0.5
	var y := banner_baseline(panel_target() != null and ship.alive and not build_mode and not tunnel)
	draw_rect(Rect2(cx - 380, y - 22, 760, 32), Color(0.03, 0.04, 0.07, 0.62))
	draw_rect(Rect2(cx - 380, y - 22, 4, 32), COL_ATTACKER)
	_text(Vector2(cx - 370, y), _banner_text, COL_ATTACKER.lightened(0.3), 20, HORIZONTAL_ALIGNMENT_CENTER, 740.0)


## A raid on a faction station (`StationRaid`), in the free band under the ship: its phase and countdown or the hunt
## after it, the panel while the key is held below that, else the hint that there is a key.
func _draw_raid(m: Main, tunnel: bool) -> void:
	var raid := m.station_raid
	if raid == null or tunnel or not ship.alive or build_mode or in_match():
		return
	var y := raid_baseline(size.y)
	var line := raid.line()
	var panel := raid.panel()
	var cx := size.x * 0.5
	if not panel.is_empty():
		var ok := panel["ok"] as bool
		_raid_box(cx, y, panel["text"] as String, COL_TEXT if ok else COL_WARN, panel["progress"] as float if ok else -1.0)
		y -= 46.0 + 20.0 * (panel["text"] as String).count("\n")
	if line != "":
		_raid_box(cx, y, line, COL_WARN if raid.running() else COL_DIM, -1.0)
		return
	var hint := raid.hint()
	if hint != "" and panel.is_empty():
		_text(Vector2(cx - 300, y), hint, COL_DIM, 16, HORIZONTAL_ALIGNMENT_CENTER, 600.0)
		_claim_text(cx, y, hint, 16)


## The box of `_draw_raid`, its last line at `y`, with the hold's progress under it (below 0 = none).
func _raid_box(cx: float, y: float, text: String, col: Color, progress: float) -> void:
	var lines := text.split("\n")
	var w := 0.0
	for l in lines:
		w = maxf(w, _font.get_string_size(l, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 18).x + 32.0)
	w = minf(w, size.x - MARGIN * 2.0)
	var up := 20.0 * (lines.size() - 1)
	var box := Rect2(cx - w * 0.5, y - 22 - up, w, up + (32.0 if progress < 0.0 else 42.0))
	draw_rect(box, Color(0.03, 0.04, 0.07, 0.62))
	_claimed.append(box)
	for i in lines.size():
		_text(Vector2(cx - w * 0.5, y - up + 20.0 * i), lines[i], col, 18, HORIZONTAL_ALIGNMENT_CENTER, w)
	if progress >= 0.0:
		_bar(Vector2(cx - w * 0.5 + 12, y + 10), Vector2(w - 24, 6), progress, COL_ROUTE)


## Baseline of the lowest raid line for a HUD `size_y` pixels high: its box ends above the "Next:" line.
static func raid_baseline(size_y: float) -> float:
	return size_y - GOAL_UP - 68.0


## Baseline of the battle banner: under the target panel (which ends at MARGIN + 154) while one is shown, else at the top.
static func banner_baseline(target_panel_shown: bool) -> float:
	return MARGIN + (190.0 if target_panel_shown else 84.0)


## Width of a marker label: 280 px, wider when the text needs it, so nothing is clipped.
func label_width(label: String, fsize: int) -> float:
	return maxf(280.0, _font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fsize).x + 8.0)


## Centre x for a label `w` wide so that it stays inside a view `view_w` wide (4 px gutter): the label no longer clips at the screen edge.
static func fit_label_x(cx: float, w: float, view_w: float) -> float:
	var half := minf(w * 0.5 + 4.0, view_w * 0.5)
	return clampf(cx, half, view_w - half)


## Direction of an edge arrow for `key`: `raw` (target offset from the screen centre) after the hysteresis of
## `EdgeHold`. The rear angle comes from the camera, so a target dead astern keeps the side it was on.
func _held_edge_dir(key: String, world_pos: Vector3, raw: Vector2) -> Vector2:
	var local := cam.global_transform.affine_inverse() * world_pos
	var rear := Vector3(0.0, 0.0, 1.0).angle_to(local) if local.length_squared() > 1e-6 else PI
	return _edge_hold.hold(key, raw.normalized() if raw.length() > 0.001 else Vector2.ZERO, rear, _t)


## Keeps marker labels off the fixed texts of the world HUD (system line, route, bound warning, theft note).
func _claim_text(cx: float, baseline: float, text: String, fsize: int) -> void:
	if text == "":
		return
	var w := _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fsize).x
	_claimed.append(Rect2(cx - w * 0.5, baseline - fsize, w, fsize + 4.0))


## "Battle: Cranefolk attack - Salvagers defend  5 vs 7", with "(they ask for your help)" when the defenders are
## FRIENDLY or better to the player. "" when `sides` names no attacker.
static func battle_banner(sides: Dictionary, st: GameState) -> String:
	var att := sides.get("attacker", "") as String
	if att == "":
		return ""
	var def := sides.get("defender", "") as String
	var own := def == "" or def == "player"
	var text := "Battle: %s attack - %s  %d vs %d" % [GalaxyMap.faction_name(att),
		_own_defence(st) if own else "%s defend" % GalaxyMap.faction_name(def),
		sides.get("att_alive", 0) as int, sides.get("def_alive", 0) as int]
	if not own and def != "pirates" and st != null and st.standing(def) >= GameState.Standing.FRIENDLY:
		text += "  (they ask for your help)"
	return text


static func _own_defence(st: GameState) -> String:
	return "%s defends" % (st.home_title("your station") if st != null else "your station")


## Bracket colour and tag of a battle ship: {} outside a battle (side ""), else {"tag": "ATK"|"DEF", "col": Color}.
## An attacker hostile to the player is red-orange; a defender hostile to him red; the rest wear the faction colour.
static func side_tag(side: String, hostile_to_player: bool, faction_id: String) -> Dictionary:
	if side != "attacker" and side != "defender":
		return {}
	var atk := side == "attacker"
	var col := GalaxyMap.faction_colour(faction_id)
	if hostile_to_player:
		col = COL_ATTACKER if atk else COL_ENEMY
	return {"tag": "ATK" if atk else "DEF", "col": col}


## "Condition 62 %" for a station pool of 0.62.
static func condition_text(hp: float) -> String:
	return "Condition %d %%" % roundi(clampf(hp, 0.0, 1.0) * 100.0)


func _draw_gates(m: Main) -> void:
	var st := m.state
	var next_id := _next_gate_id(m)
	for go: Variant in m.system.all_gates():
		# Untyped loop variable: a typed one errors on a freed element before the check runs.
		if not is_instance_valid(go):
			continue
		var g := go as Gate
		var to_sys := st.galaxy.get_system(g.to_system)
		var nm := to_sys.name if to_sys != null else "Gate"
		var style := GalaxyMap.LaneStyle.OPEN
		var note := ""
		var l := st.galaxy.lane(g.link_id, st)
		if not l.is_empty():
			style = GalaxyMap.lane_style(l, st)
			note = lane_note(l, st)
		var pos := g.global_position
		var dist := cam.global_position.distance_to(pos)
		var next := g.gate_id == next_id
		var col := COL_ROUTE if next and style == GalaxyMap.LaneStyle.OPEN else lane_colour(style)
		var label := "%s%s  %s" % ["> " if next else "", nm, StationMarker.format_distance(dist)]
		if style == GalaxyMap.LaneStyle.LOCKED:
			label += "  (locked)"
		elif style == GalaxyMap.LaneStyle.DAMAGED:
			label += "  (damaged)"
		var near := not cam.is_position_behind(pos) and dist < 3000.0
		_world_marker(pos, label, col, next, true, g.gate_id)
		_draw_gate_entry(m, g, style == GalaxyMap.LaneStyle.OPEN)
		if near and _on_screen(pos):
			hints.show_once("gate", InputSetup.expand("Fly through the gate ring to travel. {galaxy_map}: galaxy map"))
			if note != "":
				if style == GalaxyMap.LaneStyle.LOCKED:
					hints.show_once("gate_locked", note.get_slice(" (you", 0))
				else:
					hints.show_once("gate_damaged", "Damaged: Cranefolk and Salvagers offer repairs")


## Entry marker of an open gate while the player is on its back side within 2.5 km, or for a while after crossing
## it from there: the ring only travels from the front, so the marker says where to fly through.
func _draw_gate_entry(m: Main, g: Gate, open: bool) -> void:
	if not open or g.on_entry_side(ship.global_position):
		return
	var recent: bool = m.jump != null and m.jump.wrong_side_gate == g.gate_id and m.state.world_time < m.jump.wrong_side_until
	if not recent and ship.global_position.distance_to(g.global_position) > GATE_ENTRY_SHOWN_M:
		return
	var pos := g.entry_point()
	var label := "Gate entry  %s" % StationMarker.format_distance(cam.global_position.distance_to(pos))
	_world_marker(pos, label, COL_ROUTE, true, true, g.gate_id + "/entry")


## The navigation target picked on the system map or with the middle mouse button: a ring marker with an edge arrow (docs/plan-map.md step 3). Cleared when it
## is gone, in another system, or reached (docked at that station, within 150 m of a point).
func _draw_nav(m: Main) -> void:
	var nav := m.nav
	if nav == null or not nav.is_set():
		return
	if not nav.valid(m.state.current_system):
		nav.clear()
		return
	var pos := nav.pos()
	var dist := ship.global_position.distance_to(pos)
	if (nav.kind == MapMath.K_STATION and m.docked_at == nav.key) or (nav.node() == null and dist < NAV_ARRIVED_M):
		nav.clear()
		return
	_world_marker(pos, "NAV  %s  %s" % [nav.label, StationMarker.format_distance(dist)], MapMath.COL_NAV, true, true, "nav:" + nav.key)


func _on_screen(world_pos: Vector3, margin := 60.0) -> bool:
	if cam.is_position_behind(world_pos):
		return false
	var p := cam.unproject_position(world_pos)
	return p.x > margin and p.x < size.x - margin and p.y > margin and p.y < size.y - margin


## Queues a ring marker with a label (drawn by `_flush_markers`, nearest first, so a farther label gives way).
## `key` names the target for the edge arrow's hysteresis (gate id, station id ...); without one the label's name part is used.
func _world_marker(world_pos: Vector3, label: String, col: Color, emphasis := false, edge := true, key := "") -> void:
	if key != "" and key == _nav_key:
		return   # the NAV marker of the same target says it
	_pending.append({"pos": world_pos, "label": label, "col": col, "emphasis": emphasis, "edge": edge,
			"dist": cam.global_position.distance_to(world_pos), "key": key if key != "" else label.get_slice("  ", 0)})


## Draws the queued markers nearest first. A label that would sit on an earlier one moves down (or, at the
## edge, inward) in steps, and fades when it still overlaps after the last step.
func _flush_markers() -> void:
	# Rings first, so no label sits on one; then the pirate, ship and scan labels; then the marker labels.
	for d in _pending:
		var ring := _marker_ring(d["pos"] as Vector3, d["emphasis"] as bool)
		if ring.size != Vector2.ZERO:
			_claimed.append(ring)
	for q in _late_labels:
		var base := q["pos"] as Vector2
		var w := q["width"] as float
		var rect := label_rect(base + Vector2(w * 0.5, 0.0), q["text"] as String, q["size"] as int)
		var pl := place_label(rect)
		var c := q["col"] as Color
		_text(base + (pl["off"] as Vector2), q["text"] as String, Color(c, c.a * (pl["alpha"] as float)), q["size"] as int, HORIZONTAL_ALIGNMENT_CENTER, w)
	_late_labels.clear()
	_claimed.append_array(_brackets)
	# Priority: the route's next gate first, then nearest first; a farther or less important label gives way.
	_pending.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if (a["emphasis"] as bool) != (b["emphasis"] as bool):
			return a["emphasis"] as bool
		return (a["dist"] as float) < (b["dist"] as float))
	for d in _pending:
		_draw_marker(d["pos"] as Vector3, d["label"] as String, d["col"] as Color, d["emphasis"] as bool, d["edge"] as bool, d["key"] as String)
	_pending.clear()


## Defers a centred text so it can be kept off the marker rings and the other labels (see _flush_markers).
func _queue_label(pos: Vector2, text: String, col: Color, fsize: int, width: float) -> void:
	_late_labels.append({"pos": pos, "text": text, "col": col, "size": fsize, "width": width})


## Screen square around a marker ring, an empty Rect2 when the marker is not drawn as a ring.
func _marker_ring(world_pos: Vector3, emphasis: bool) -> Rect2:
	var pr := _project(world_pos)
	var p: Vector2 = pr["p"]
	var margin := 60.0
	if (pr["behind"] as bool) or p.x <= margin or p.x >= size.x - margin or p.y <= margin or p.y >= size.y - margin:
		return Rect2()
	var ro := (31.0 if emphasis else 17.0) + 2.0
	return Rect2(p - Vector2(ro, ro), Vector2(ro, ro) * 2.0)


## Moves a label rectangle clear of the ones claimed this frame: first in the preferred direction `dir`, then
## alternating to the other side (anchor, +1, -1, +2, -2 ... LABEL_STEPS steps each way). A label that finds no
## free spot is not drawn (alpha 0): its ring still marks the target and the nearer labels stay readable.
## Returns {"off": Vector2, "alpha": float}.
func place_label(rect: Rect2, dir := 1.0) -> Dictionary:
	for i in range(2 * LABEL_STEPS + 1):
		var k := (i + 1) / 2
		var off := Vector2(0.0, (dir if i % 2 == 1 else -dir) * k * LABEL_STEP)
		var r := Rect2(rect.position + off, rect.size)
		if not _overlaps_claim(r):
			_claimed.append(r)
			return {"off": off, "alpha": 1.0}
	return {"off": Vector2.ZERO, "alpha": 0.0}


func _overlaps_claim(r: Rect2) -> bool:
	for c in _claimed:
		if c.intersects(r):
			return true
	return false


## Screen rectangle of a centred label whose baseline is at `base`.
func label_rect(base: Vector2, label: String, fsize: int) -> Rect2:
	var w := _font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fsize).x
	return Rect2(base + Vector2(-w * 0.5, -fsize), Vector2(w, fsize + 4.0))


func _draw_marker(world_pos: Vector3, label: String, col: Color, emphasis: bool, edge: bool, key := "") -> void:
	var pr := _project(world_pos)
	var p: Vector2 = pr["p"]
	var behind: bool = pr["behind"]
	var margin := 60.0
	if not behind and p.x > margin and p.x < size.x - margin and p.y > margin and p.y < size.y - margin:
		var r := 24.0 if emphasis else 17.0
		draw_arc(p, r, 0.0, TAU, 32, col, 3.0 if emphasis else 2.0, true)
		if emphasis:
			draw_arc(p, r + 7.0, 0.0, TAU, 32, Color(col, 0.45), 2.0, true)
		var base := p + Vector2(0, r + (7.0 if emphasis else 0.0) + 20.0)
		var lw := label_width(label, 15)
		base.x = fit_label_x(base.x, lw, size.x)   # first, so the place that is checked is the place it is drawn
		var pl := place_label(label_rect(base, label, 15))
		var lx := base.x - lw * 0.5
		_text(Vector2(lx, base.y) + (pl["off"] as Vector2), label, Color(col, col.a * (pl["alpha"] as float)), 15, HORIZONTAL_ALIGNMENT_CENTER, lw)
	elif edge:
		_edge_arrow(world_pos, p, label, col, 16 if emphasis else 14, key)


## The minimap's screen rectangle with a margin: edge arrows and labels keep out of it.
func radar_block() -> Rect2:
	return HudRadar.rect(size).grow(HudRadar.PAD + 10.0)


## Screen rectangles of the open panels on the left edge.
func panel_blocks() -> Array[Rect2]:
	var out: Array[Rect2] = []
	if station_panel != null and station_panel.block().has_area():
		out.append(station_panel.block())
	if mission_log != null and mission_log.block().has_area():
		out.append(mission_log.block())
	return out


## `p` moved right until something `half_w` wide on each side clears the left panels.
func clear_of_panels(p: Vector2, half_w: float) -> Vector2:
	for r in panel_blocks():
		if r.intersects(Rect2(p - Vector2(half_w, 10.0), Vector2(half_w * 2.0, 20.0))):
			p.x = r.end.x + half_w + 4.0
	return p


## What is after the player right now, for the screens that cover the flight view.
func warning_lines() -> Array[String]:
	var out: Array[String] = []
	if _t < _warn_until and _warn_text != "":
		out.append_array(_warn_text.split("\n"))
	if _incoming_n > 0:
		out.append(missile_text(_incoming_n))
	if station_panel != null and station_panel.away_text() != "":
		out.append(station_panel.away_text())
	return out


static func missile_text(n: int) -> String:
	return "MISSILE" if n == 1 else "MISSILE  x%d" % n


## Where the edge arrow along `d` (from the screen centre) stands: on the edge rectangle, clear of the minimap, the
## controls box, the corner readouts, the match board and the open panels.
func edge_point(d: Vector2) -> Vector2:
	var margin := EDGE_MARGIN
	var centre := size * 0.5
	var half := centre - Vector2(margin, margin)
	var k := minf(half.x / maxf(absf(d.x), 0.001), half.y / maxf(absf(d.y), 0.001))
	var e := centre + d * k
	if radar != null and radar.visible:
		var blk := radar_block()
		if blk.has_point(e):   # slide along the edge clear of the minimap
			if e.y <= margin + 1.0:
				e.x = blk.end.x + 8.0
			else:
				e.y = blk.end.y + 8.0
	if help_shown():
		var blk := help_rect(size, radar != null and radar.visible).grow(14.0)
		if blk.has_point(e):   # below the controls box
			e.y = blk.end.y
	for text in _text_blocks:
		e = slide_off(e, size, text)
	if in_match():
		var blk := match_hud.board_rect().grow(12.0)
		if blk.has_point(e):   # below the match board
			e.y = blk.end.y
	return clear_of_panels(e, 14.0)


func _edge_arrow(world_pos: Vector3, p: Vector2, label: String, col: Color, fsize := 14, key := "") -> void:
	var d := _held_edge_dir(key, world_pos, p - size * 0.5)
	var e := edge_point(d)
	var perp := Vector2(-d.y, d.x)
	draw_colored_polygon(PackedVector2Array([e + d * 12.0, e - d * 9.0 + perp * 9.0, e - d * 9.0 - perp * 9.0]), col)
	var lw := label_width(label, fsize)
	var tp := clear_of_panels(edge_label_at(e, d, lw, size), lw * 0.5)
	tp.x = fit_label_x(tp.x, lw, size.x)
	_claimed.append(Rect2(e - Vector2(13, 13), Vector2(26, 26)))
	var pl := place_label(label_rect(tp + Vector2(0, 6), label, fsize), -signf(d.y) if absf(d.y) > 0.01 else 1.0)
	_text(tp + (pl["off"] as Vector2) + Vector2(-lw * 0.5, 6), label, Color(col, col.a * (pl["alpha"] as float)), fsize, HORIZONTAL_ALIGNMENT_CENTER, lw)


# --- signals and relics (docs/plan-sandbox-9-signals.md) ------------------------------------------

## `Main.signals` may come after the HUD.
func _bind_signals() -> void:
	var s := SignalInfo.sites(_main())
	if s != null and s != _signals:
		_signals = s
		if not s.is_connected(&"spot_read", _on_spot_read):
			s.connect(&"spot_read", _on_spot_read)


func _on_spot_read(relic: Dictionary, spot: int, _last: bool) -> void:
	var lines := relic.get("lines", []) as Array
	var m := _main()
	if spot >= 0 and spot < lines.size() and m != null:
		_log_system = m.state.current_system
		_log_queue.append(lines[spot] as String)


## Shows `text` in the quiet place of the old places' logs, after what is still to be read there. It goes with the system.
func tell(text: String) -> void:
	var m := _main()
	if m != null:
		_log_system = m.state.current_system
		_log_queue.append(text)


func _draw_signals(m: Main) -> void:
	signal_box = Rect2()
	_draw_log_line(m)   # first: it gets the calm place, the rest keeps clear of it
	var cur := SignalInfo.current(m)
	_keep_signal_nav(m, cur)
	if not cur.is_empty():
		var seen := cur["seen"] as bool
		var relic := cur["relic"] as bool
		var pos := cur["pos"] as Vector3
		var dist := ship.global_position.distance_to(pos)
		var spots := SignalInfo.spots(m)
		# Close to a relic its spots are marked, not its middle.
		if not (relic and not spots.is_empty() and dist < SignalInfo.RELIC_APPROACH_M):
			_world_marker(pos, "%s  %s" % [SignalInfo.title(cur), StationMarker.format_distance(dist)],
					SignalInfo.COL_SPOT if relic and seen else SignalInfo.COL, false, true, SignalInfo.key(cur))
		_draw_spots(spots)
		# While a line of the log is read, only a running progress stands beside it.
		var progress := SignalInfo.progress_text(cur)
		if seen and not UiModal.is_open() and (progress != "" or (log_text == "" and SignalInfo.detail(cur) != "")):
			_draw_signal_text(cur)


## A marked course to it follows what it is called; what is gone is no target.
func _keep_signal_nav(m: Main, cur: Dictionary) -> void:
	var nav := m.nav
	if nav == null or not nav.is_set() or not nav.key.begins_with("signal:") or SignalInfo.sites(m) == null:
		return
	if cur.is_empty() or SignalInfo.key(cur) != nav.key:
		nav.clear()
	else:
		nav.label = SignalInfo.title(cur)


## The three spots of a relic: small diamonds, the unread ones with their distance. Off screen only the nearest
## unread one has an arrow.
func _draw_spots(spots: Array[Dictionary]) -> void:
	var nearest := -1
	var best := INF
	for i in spots.size():
		var d := ship.global_position.distance_to(spots[i]["pos"] as Vector3)
		if not (spots[i]["read"] as bool) and d < best:
			nearest = i
			best = d
	for i in spots.size():
		var read := spots[i]["read"] as bool
		var world := spots[i]["pos"] as Vector3
		var col := Color(SignalInfo.COL_SPOT, 0.45 if read else 1.0)
		var label := "" if read else StationMarker.format_distance(ship.global_position.distance_to(world))
		if not _on_screen(world):
			if i == nearest:
				_edge_arrow(world, _project(world)["p"] as Vector2, label, col, 14, "spot:%d" % i)
			continue
		var p := cam.unproject_position(world)
		var r := 8.0
		var pts := PackedVector2Array([p + Vector2(0, -r), p + Vector2(r, 0), p + Vector2(0, r), p + Vector2(-r, 0),
				p + Vector2(0, -r)])
		draw_polyline(pts, Color(0, 0, 0, 0.7), 4.0, true)
		draw_polyline(pts, col, 2.0, true)
		if read:
			draw_circle(p, 2.5, col)
		_claimed.append(Rect2(p - Vector2(r, r), Vector2(r, r) * 2.0))
		if label != "":
			var base := p + Vector2(0, r + 18.0)
			var pl := place_label(label_rect(base, label, 14))
			var w := label_width(label, 14)
			_text(base + (pl["off"] as Vector2) - Vector2(w * 0.5, 0), label, Color(col, pl["alpha"] as float), 14,
					HORIZONTAL_ALIGNMENT_CENTER, w)


## The first free of `tops` for a box of `area` centred on the screen (right of an open left panel), else the first one.
func _free_box(area: Vector2, tops: Array) -> Rect2:
	var first := Rect2()
	for top: float in tops:
		var mid := clear_of_panels(Vector2(size.x * 0.5, top + area.y * 0.5), area.x * 0.5)
		var r := Rect2(Vector2(minf(mid.x - area.x * 0.5, size.x - area.x), top), area)
		if not first.has_area():
			first = r
		if not _overlaps_claim(r):
			return r
	return first


## What it says of itself, with the progress of a thing held in reach. Above the panels at the bottom.
func _draw_signal_text(cur: Dictionary) -> void:
	var rows: Array[String] = [SignalInfo.title(cur)]
	var detail := SignalInfo.detail(cur)
	if detail != "":
		rows.append_array(SignalInfo.wrap(_font, detail, 17, 520.0))
	var progress := SignalInfo.progress_text(cur)
	var area := Vector2(560.0, 22.0 * rows.size() + 12.0 + (16.0 if progress != "" else 0.0))
	var tops: Array = []
	for k in 16:
		tops.append(size.y - 190.0 - area.y - 24.0 * k)
	var box := _free_box(area, tops)
	signal_box = box
	_claimed.append(box)
	draw_rect(box, Color(0, 0, 0, 0.45))
	var y := box.position.y + 21.0
	for i in rows.size():
		_text(Vector2(box.position.x, y), rows[i], SignalInfo.COL if i == 0 else COL_TEXT, 18 if i == 0 else 17,
				HORIZONTAL_ALIGNMENT_CENTER, box.size.x)
		y += 22.0
	if progress != "":
		var bar := Rect2(box.position.x + 80.0, y - 12.0, box.size.x - 160.0, 6.0)
		draw_rect(bar, Color(1, 1, 1, 0.18))
		draw_rect(Rect2(bar.position, Vector2(bar.size.x * clampf(cur["progress"] as float, 0.0, 1.0), 6.0)), SignalInfo.COL)
		_text(Vector2(bar.end.x + 10.0, y - 4.0), progress, COL_TEXT, 14)


## One line of a log at a time, calm and large, clear of the reticle, the target panel and the panels below.
func _draw_log_line(m: Main) -> void:
	var step := clampf(_t - _log_drawn_at, 0.0, 0.1)
	_log_drawn_at = _t
	log_box = Rect2()
	if UiModal.is_open():
		return   # not behind a menu: its time waits
	if m.state.current_system != _log_system:
		_log_queue.clear()
		_log_left = 0.0
	_log_left -= step
	if _log_left <= 0.0:
		log_text = ""
		if not _log_queue.is_empty():
			log_text = _log_queue.pop_front()
			_log_left = LOG_LINE_S
			_log_y = -1.0
	if log_text == "":
		return
	var rows := SignalInfo.wrap(_font, log_text, LOG_FONT, 860.0)
	var area := Vector2(900.0, (LOG_FONT + 10.0) * rows.size() + 16.0)
	# Below the ship first, then above the warnings; never over the reticle. It stays where it is while that is free.
	var tops: Array = []
	if _log_y >= 0.0:
		tops.append(_log_y)
	tops.append(size.y - 190.0 - area.y)
	for share: float in [0.66, 0.60, 0.19, 0.14, 0.24]:
		tops.append(size.y * share)
	log_box = _free_box(area, tops)
	_log_y = log_box.position.y
	_claimed.append(log_box)
	var alpha := clampf(minf(_log_left, LOG_LINE_S - _log_left) / 0.5, 0.0, 1.0)
	draw_rect(log_box, Color(0, 0, 0, 0.5 * alpha))
	for i in rows.size():
		_text(Vector2(log_box.position.x, log_box.position.y + LOG_FONT + 6.0 + (LOG_FONT + 10.0) * i), rows[i],
				Color(1.0, 0.95, 0.84, alpha), LOG_FONT, HORIZONTAL_ALIGNMENT_CENTER, log_box.size.x)


## A hull adrift from a broken breakers' yard (`AdriftHull`): its marker, and close by what the dock key does there.
func _draw_adrift(m: Main) -> void:
	for n: Node in get_tree().get_nodes_in_group(AdriftHull.GROUP):
		var h := n as AdriftHull
		if m.system.is_ancestor_of(h) and h.marker_text() != "":
			var at := h.com_world()
			# From his ship, not the camera: this distance decides whether he can claim it.
			_world_marker(at, "%s  %s" % [h.marker_text(), StationMarker.format_distance(ship.centre_world().distance_to(at))], COL_ROUTE,
					false, true, "adrift:%s" % h.spec["station"])
	var near := AdriftHull.nearest(m)
	if near == null or ShipCommands.refusal(m) != "" or m.docked_at != "" or near.com_world().distance_to(ship.centre_world()) > AdriftHull.CLAIM_M:
		return
	var line := AdriftHull.claim_refusal(m)
	if line == "":
		var q := Hangar.tow_quote(m.state, m.state.current_system, m.state.galaxy.home_id)
		line = "No way leads home over open lanes" if q.is_empty() else \
				InputSetup.expand("Hold {station_menu}: claim the hull, tow home %s" % format_credits(q["cr"] as int))
	var cx := size.x * 0.5
	_text(Vector2(cx - 300, size.y - 124.0), line, COL_TEXT, 20, HORIZONTAL_ALIGNMENT_CENTER, 600.0)
	_claim_text(cx, size.y - 124.0, line, 20)
	if near.hold_share() > 0.0:
		draw_rect(Rect2(cx - 100.0, size.y - 114.0, 200.0, 6.0), Color(COL_DIM, 0.35))
		draw_rect(Rect2(cx - 100.0, size.y - 114.0, 200.0 * near.hold_share(), 6.0), COL_ROUTE)


func _draw_npc_stations(m: Main) -> void:
	var target := Trade.run_target(m.state, m.player)
	for nso: Variant in m.system.npc_stations():
		if not is_instance_valid(nso):
			continue
		var ns := nso as NpcStation
		var pos := ns.com_world()
		var dist := cam.global_position.distance_to(pos)
		if dist <= ns.dock_range(ship):
			continue
		var scanned := m.state.scanned.has(ns.station_id)
		var hulk := Salvage.label_of(m.state, ns.entry)
		var label := "%s  %s" % [hulk if hulk != "" else Trade.name_of_station(m.state, ns.entry, ns.kind, ns.faction_id),
				StationMarker.format_distance(dist)]
		var col := _faction_accent(ns.faction_id)
		if ns.kind != NpcStation.Kind.WRECK and ns.hp_pool < CONDITION_SHOWN_BELOW:
			label += "  " + condition_text(ns.hp_pool)
			col = col.lerp(COL_GATE_DAMAGED, 0.6)
		if ns.kind == NpcStation.Kind.WRECK:
			col = Color(0.8, 0.65, 0.45)
			if scanned:
				label += "  Scanned"
				col = Color(0.5, 1.0, 0.6)
			if hulk != "":
				if _on_screen(pos) and dist < 1200.0:
					hints.show_once("hulk", "The mining laser cuts wrecks up for material. Old hulks may still hold cargo.")
			elif _on_screen(pos) and dist < 1200.0:
				hints.show_once("wreck", "Fly close to scan the wreck. The Salvagers buy scan data.")
		# Where his cargo goes stays marked after the jump, off the screen too.
		var aimed := ns.station_id == target
		if aimed:
			var sale := m.player.hold_units(m.state.trade_run["item"] as String) >= 1.0
			label = ("SELL  " if sale else "BUY  ") + label
			col = MapMath.COL_NAV
		_world_marker(pos, label, col, aimed, aimed or dist < 4000.0, ns.station_id)
		if ns.kind == NpcStation.Kind.WRECK and hulk == "" and not scanned and _on_screen(pos):
			var prog := ns.scan_progress()
			if prog > 0.0 or dist <= Tuning.g().scan_range + 60.0:
				var p := cam.unproject_position(pos)
				draw_arc(p, 40.0, 0.0, TAU, 40, Color(1, 1, 1, 0.18), 3.0, true)
				if prog > 0.0:
					draw_arc(p, 40.0, -PI * 0.5, -PI * 0.5 + TAU * clampf(prog, 0.0, 1.0), 40, Color(0.5, 1.0, 0.6), 4.0, true)
					_queue_label(p + Vector2(-100, -50), "Scanning  %d %%" % roundi(prog * 100.0), Color(0.5, 1.0, 0.6), 15, 200.0)


func _draw_npc_ships(m: Main) -> void:
	var in_battle := m.live != null and m.live.is_active()
	# Which ships get a marker is the sensor filter (Sensors, MP9): same set as before it was extracted.
	var outside: Array[Ship] = []
	for s in Sensors.hud_ships(m, cam.global_position, pirate, ship, Sensors.range_of(ship)):
		var pos := s.global_position
		var dist := cam.global_position.distance_to(pos)
		var is_hostile := _is_hostile_ship(s)
		_hostile_listed = _hostile_listed or is_hostile
		if is_hostile and pos.distance_to(ship.global_position) < FIGHT_NEAR_M:
			_hostile_near = true
		if not _on_screen(pos, 20.0):
			if is_hostile:
				outside.append(s)
			continue
		if build_mode and not is_hostile:
			continue
		var is_pirate := _is_pirate_ship(s)
		var col := COL_ENEMY if is_hostile else _faction_accent(s.faction_id)
		if not is_hostile and s.faction_id == "":
			col = COL_GATE_OPEN
		var tag := side_tag(m.live.side_of(s) if in_battle else "", is_hostile, s.faction_id)
		if not tag.is_empty():
			col = tag["col"] as Color
		var label := npc_label(m, s, is_pirate, tag)
		var own := captain_label(m, s)
		if not own.is_empty():
			col = COL_ALLY
			label = own["name"] as String
		var p := cam.unproject_position(pos)
		var h := clampf(900.0 / maxf(dist, 20.0), 12.0, 28.0)
		var l := h * 0.45
		for sx: float in [-1.0, 1.0]:
			for sy: float in [-1.0, 1.0]:
				var corner := p + Vector2(sx * h, sy * h)
				draw_line(corner, corner - Vector2(sx * l, 0), Color(0, 0, 0, 0.7), 4.0)
				draw_line(corner, corner - Vector2(0, sy * l), Color(0, 0, 0, 0.7), 4.0)
				draw_line(corner, corner - Vector2(sx * l, 0), col, 2.0)
				draw_line(corner, corner - Vector2(0, sy * l), col, 2.0)
		_brackets.append(Rect2(p - Vector2(h, h), Vector2(h, h) * 2.0))
		var doing := "" if dist > ACTIVITY_RANGE_M else (NpcPilot.activity_of(s) if own.is_empty() else own["doing"] as String)
		var w := 180.0 if own.is_empty() else CAPTAIN_LABEL_W
		_queue_label(p + Vector2(-w * 0.5, -h - (8.0 if doing == "" else 8.0 + LABEL_STEP)), label, col, 13, w)
		if doing != "":
			_queue_label(p + Vector2(-w * 0.5, -h - 8), doing, col if not own.is_empty() else COL_DIM, 12, w)
	_draw_foe_arrows(m, outside)


## A red arrow at the edge for the nearest hostile ships the picture does not show.
func _draw_foe_arrows(m: Main, outside: Array[Ship]) -> void:
	if outside.is_empty():
		return
	var from := cam.global_position
	outside.sort_custom(func(a: Ship, b: Ship) -> bool:
		return from.distance_squared_to(a.global_position) < from.distance_squared_to(b.global_position))
	for s: Ship in outside.slice(0, FOE_ARROWS - int(_pirate_arrow)):
		var pos := s.global_position
		var label := "%s  %s" % [npc_label(m, s, _is_pirate_ship(s)), StationMarker.format_distance(from.distance_to(pos))]
		_edge_arrow(pos, _project(pos)["p"] as Vector2, label, COL_ENEMY, 14, "foe:%d" % s.get_instance_id())
		foe_arrows.append(s)


## `CaptainLive.label_of` of a captain's ship, {} for any other.
static func captain_label(m: Main, s: Ship) -> Dictionary:
	return {} if m == null or m.crew == null else m.crew.label_of(s)


## What the marker of another ship says: class and faction; in a match the seat, in a lasting world the neighbour.
func npc_label(m: Main, s: Ship, is_pirate := false, tag: Dictionary = {}) -> String:
	var warlord := Warlords.tag(s)
	if not warlord.is_empty() and (warlord["lead"] as bool):
		return ""   # his name and the toll hang over him (WarlordWatch)
	var cls := ShipClasses.get_def(s.class_id)
	var fname := "Escort" if not warlord.is_empty() else ("Pirate" if is_pirate else GalaxyMap.faction_name(s.faction_id))
	var label := fname if cls == null else "%s  %s" % [cls.display_name, fname]
	if not tag.is_empty():
		label += "  " + (tag["tag"] as String)
	if in_match() and match_hud.ship_label(s) != "":
		return match_hud.ship_label(s)
	var world := SharedWorld.of(m)
	var seat_label := "" if world == null else world.ship_label(s)
	return label if seat_label == "" else seat_label


## Waypoint to the station: diamond with distance while it is on screen, edge arrow otherwise.
## Own node because it must stop drawing while the tree is paused (title and pause screen).
## A page or the pause screen covers the flight view: what is after the player stands as one small line at the top edge,
## on a layer of its own above every page.
class MapWarnings extends Control:
	const SIZE := 18
	const LINE_Y := 22.0
	const LAYER := 21   # above the pause screen (20)
	var hud: Hud
	var _over: CanvasLayer
	var _paint: Control

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)   # anchors alone keep the size at zero
		process_mode = Node.PROCESS_MODE_ALWAYS
		visible = false
		_over = CanvasLayer.new()
		_over.layer = LAYER
		_over.visible = false
		add_child(_over)
		_paint = Control.new()
		_paint.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_paint.draw.connect(_draw_line)
		_over.add_child(_paint)
		_paint.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	func lines() -> Array[String]:
		return hud.warning_lines()

	func text() -> String:
		return "  ·  ".join(PackedStringArray(lines()))

	func over_layer() -> int:
		return _over.layer

	func _process(_d: float) -> void:
		var under := hud.get_parent() as CanvasLayer
		# Photo and watch mode hide the HUD and write the warnings themselves, as the world board does.
		visible = hud.covered() and not StartScreen.title_open and (under == null or under.visible) \
				and not UiModal.top() is WorldBoard and not lines().is_empty()
		_over.visible = visible
		if visible:
			_paint.queue_redraw()

	func _draw_line() -> void:
		var font := ThemeDB.fallback_font
		var s := text()
		var w := font.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1.0, SIZE).x
		var x := _paint.size.x * 0.5 - w * 0.5
		_paint.draw_rect(Rect2(x - 10.0, LINE_Y - 17.0, w + 20.0, 24.0), Color(0.03, 0.04, 0.07, 0.9))
		font.draw_string(_paint.get_canvas_item(), Vector2(x, LINE_Y), s, HORIZONTAL_ALIGNMENT_LEFT, -1.0, SIZE, Hud.COL_WARN)


class StationMarker extends Control:
	const NEAR := 150.0
	const EDGE := 60.0
	var hud: Hud
	## Marks his outpost in this system instead of the home station.
	var outpost := false

	func _subject() -> Station:
		if not outpost:
			return hud.station if is_instance_valid(hud.station) else null
		var m := hud._main()
		return m.outposts.here() if m != null and m.outposts != null else null

	## "Far Reach  1.2 km"; only valid with a subject.
	func label_text() -> String:
		var m := hud._main()
		var title := "Station"
		if m != null and m.state != null:
			title = Outposts.entry(m.state, m.outposts.id_of(_subject())).get("name", title) as String if outpost else m.state.home_title(title)
		return title + "  " + format_distance(hud.cam.global_position.distance_to(_subject().com_world()))

	func _ready() -> void:
		process_mode = Node.PROCESS_MODE_ALWAYS
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_anchors_preset(Control.PRESET_FULL_RECT)

	func _process(_d: float) -> void:
		var want := _wanted()
		if want or visible:
			visible = want
			queue_redraw()

	func _wanted() -> bool:
		if get_tree().paused or hud.build_mode:
			return false
		if not is_instance_valid(hud.cam) or not is_instance_valid(hud.ship) or not hud.ship.alive:
			return false
		var s := _subject()
		if s == null or not s.is_alive():
			return false
		if hud._nav_key == (hud._main().outposts.id_of(s) if outpost else "home"):
			return false   # picked as the target: the NAV marker says it
		# In dock range the "Docked / B: Build" prompts take over; the marker would sit on them.
		return not s.in_dock_range(hud.ship)

	static func format_distance(m: float) -> String:
		if m >= 1000.0:
			return "%.1f km" % (m / 1000.0)
		return "%d m" % roundi(m)

	func _draw() -> void:
		if not _wanted():
			return
		var pos := _subject().com_world()
		var dist := hud.cam.global_position.distance_to(pos)
		var behind := hud.cam.is_position_behind(pos)
		var p := hud.cam.unproject_position(pos)
		var sz := hud.size
		var label := label_text()
		var col := Hud.COL_MINING
		var font := hud._font
		var ci := get_canvas_item()
		if not behind and p.x > EDGE and p.x < sz.x - EDGE and p.y > EDGE and p.y < sz.y - EDGE:
			if dist <= NEAR:
				return
			var r := 11.0
			var poly := PackedVector2Array([p + Vector2(0, -r), p + Vector2(r, 0), p + Vector2(0, r), p + Vector2(-r, 0), p + Vector2(0, -r)])
			draw_polyline(poly, col, 2.0, true)
			var pl := hud.place_label(hud.label_rect(p + Vector2(0, r + 20), label, 16))
			var lp := p + Vector2(-120, r + 20) + (pl["off"] as Vector2)
			var lc := Color(col, col.a * (pl["alpha"] as float))
			font.draw_string(ci, lp + Vector2(1, 1), label, HORIZONTAL_ALIGNMENT_CENTER, 240.0, 16, Color(0, 0, 0, 0.6 * (pl["alpha"] as float)))
			font.draw_string(ci, lp, label, HORIZONTAL_ALIGNMENT_CENTER, 240.0, 16, lc)
			return
		if behind:
			p = sz - p
		var centre := sz * 0.5
		var d := hud._held_edge_dir("outpost_station" if outpost else "home_station", pos, p - centre)
		var half := centre - Vector2(EDGE, EDGE)
		var k := minf(half.x / maxf(absf(d.x), 0.001), half.y / maxf(absf(d.y), 0.001))
		var e := hud.clear_of_panels(centre + d * k, 14.0)
		var perp := Vector2(-d.y, d.x)
		draw_colored_polygon(PackedVector2Array([e + d * 14.0, e - d * 10.0 + perp * 11.0, e - d * 10.0 - perp * 11.0]), col)
		var tp := e - d * 34.0
		tp = hud.clear_of_panels(tp, hud.label_width(label, 15) * 0.5)
		tp.x = clampf(tp.x, 130.0, sz.x - 130.0)
		var pl2 := hud.place_label(hud.label_rect(tp + Vector2(0, 6), label, 15), -signf(d.y) if absf(d.y) > 0.01 else 1.0)
		var lp2 := tp + Vector2(-120, 6) + (pl2["off"] as Vector2)
		font.draw_string(ci, lp2 + Vector2(1, 1), label, HORIZONTAL_ALIGNMENT_CENTER, 240.0, 15, Color(0, 0, 0, 0.6 * (pl2["alpha"] as float)))
		font.draw_string(ci, lp2, label, HORIZONTAL_ALIGNMENT_CENTER, 240.0, 15, Color(col, col.a * (pl2["alpha"] as float)))


# --- mp wingman (docs/plan-mp-stage1.md 1.9): wingman marker and the takeover line ----------------------------

const COL_ALLY := Color(0.5, 1.0, 0.65)


## Ring markers for the agents' wingman ships and, while an agent flies the owner's ship, the takeover line.
func _draw_mp_wingmen(m: Main) -> void:
	var w := Wingmen.of(m)
	if w == null:
		return
	for mk in w.marks():
		_world_marker(mk["pos"] as Vector3, "Wingman: %s" % (mk["name"] as String), COL_ALLY)
	var line := w.takeover_line()
	if line != "":
		var cx := size.x * 0.5
		var y := size.y * 0.2 + 24.0   # clear of the help text (top left) and the hint line (bottom)
		draw_rect(Rect2(cx - 380, y - 24, 760, 36), Color(0.03, 0.04, 0.07, 0.62))
		draw_rect(Rect2(cx - 380, y - 24, 4, 36), COL_ALLY)
		_text(Vector2(cx - 370, y), line, COL_ALLY.lightened(0.25), 20, HORIZONTAL_ALIGNMENT_CENTER, 740.0)
# --- end mp wingman ---
