extends SceneTree
## System map and minimap, pure parts (docs/plan-map.md steps 1 to 4): the input bindings (an exact conflict list), the
## MapMath helpers (radar projection, stance, clusters, picking, mission marks), the navigation target and the radar layout.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_map.gd

var _failed := 0

## Pairs of actions that share one event, each with the context that keeps them apart. A new unlisted share fails the test,
## and so does a listed one that disappeared (the list stays honest).
const ALLOWED_SHARED: Dictionary = {
	"build_tool_paint|pay_toll": "K: the toll is paid only while build mode is not active",
	"build_library|log_page": "L: the blueprint library only while build mode is active, the log ignores the key there",
	"brake|inspector_down": "X: the free camera of the inspector, open only while flight and build mode are off",
	"build_face|inspector_down": "X: the free camera of the inspector, open only while flight and build mode are off",
	"build_undo|inspector_up": "Z: the free camera of the inspector, open only while flight and build mode are off",
	"inspector_up|turret_mode": "Z: the free camera of the inspector, open only while flight and build mode are off",
	"build_switch|toggle_mode": "Tab: build mode owns it while active, the controller polls toggle_mode only when unlocked",
	"map_switch|toggle_mode": "Tab: map_switch is read only inside the two maps, where the controller is locked",
	"build_switch|map_switch": "Tab: build_switch is read by BuildMode while active, map_switch only inside a map (never in build mode)",
	"map_switch|toggle_view": "pad Y: toggle_view is polled only when unlocked, map_switch only inside a map",
	"build_mirror|system_map": "M: build mirror x only while build mode is active, the map opens only when it is not",
	"build_piece|restart": "R: piece size only while build mode is active, main ignores 'last save' there",
	"build_mirror_y|radar_toggle": "comma: build mirror y only while build mode is active, the radar key only when it is not",
	"build_mirror_z|radar_range": "period: build mirror z only while build mode is active, the radar key only when it is not",
	"build_undo|turret_mode": "Z: build undo only while build mode is active",
	"build_rotate_left|roll_left": "Q: build rotate only while build mode is active (flight is off then)",
	"build_rotate_right|roll_right": "E: build rotate only while build mode is active (flight is off then)",
	"brake|build_face": "X: match face only while build mode is active (flight is off then)",
	"build_place|fire": "LMB: build place only while build mode is active (flight is off then)",
	"build_remove|fire_secondary": "RMB: build remove only while build mode is active (flight is off then)",
	"build_tool_box|hangar_mode": "G: build tool box only while build mode is active, the hangar mode key is a flight key (flight is off then)",
	"build_tool_copy|target_subsystem": "C: build tool copy only while build mode is active, the subsystem key is a flight key (flight is off then)",
	"build_tool_replace|station_menu": "T: main opens the station menu only while build mode is not active",
	"build_tumble|galaxy_map": "J: main opens the galaxy map only while build mode is not active",
	"build_colour_next|fly_there": "N: the helm ignores the key while build mode is active",
	"build_flip|toggle_view": "V: the controller polls toggle_view only when unlocked, build mode locks it",
	"build_style_next|leads": "Y: build mode changes the style with it, main opens the opportunities only while build mode is not active",
	"build_focus|watch": "F: watching does not start while build mode is active",
	"build_confirm|photo_shot": "Enter: photo mode takes every key while it is open, also over build mode",
	"build_tool_paste|photo_pause": "P: photo mode takes every key while it is open, also over build mode",
	"build_tool_paste|raid_station": "P: the raid key is read only while build mode is not active",
	"photo_pause|raid_station": "P: photo mode takes every key while it is open, the raid key is not read then",
	"build_step_away|watch_prev": "arrows: watch and photo mode take every key while open, also over build mode",
	"build_step_left|watch_prev": "arrows: watch and photo mode take every key while open, also over build mode",
	"build_step_near|watch_next": "arrows: watch and photo mode take every key while open, also over build mode",
	"build_step_right|watch_next": "arrows: watch and photo mode take every key while open, also over build mode",
}

## Actions read in flight with no modal open. The new map actions must share no key with any of them.
const FLIGHT_ACTIONS: Array[String] = [
	"thrust_forward", "thrust_back", "strafe_left", "strafe_right", "thrust_up", "thrust_down", "roll_left", "roll_right",
	"boost", "brake", "fire", "fire_secondary", "eject", "shuttle_home", "toggle_view", "free_look", "pick_target", "zoom_in", "zoom_out",
	"restart", "help", "hints_toggle", "debug_info", "fullscreen", "pause", "galaxy_map", "station_menu", "mission_log",
	"raid_report", "raid_station", "turret_mode", "quick_save", "quick_load", "inspector", "agent_handover", "agents_panel",
]
const MAP_ACTIONS: Array[String] = ["system_map", "radar_toggle", "radar_range"]


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	InputSetup.install()
	_test_keys()
	_test_radar_math()
	_test_stance()
	_test_cluster()
	_test_pick()
	_test_mission_marks()
	_test_fit_view()
	_test_nav()
	_test_layout()
	_test_range_3d()
	_test_glyph_clamp()
	_test_rim_geometry()
	_test_select_drawn()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- step 1: keys -------------------------------------------------------------------------------

## A string that is equal for two events that the InputMap treats as the same physical input.
static func _sig(e: InputEvent) -> String:
	var k := e as InputEventKey
	if k != null:
		return "key:%d:%d%d%d%d" % [k.physical_keycode, 1 if k.shift_pressed else 0, 1 if k.ctrl_pressed else 0,
				1 if k.alt_pressed else 0, 1 if k.meta_pressed else 0]
	var mb := e as InputEventMouseButton
	if mb != null:
		return "mouse:%d" % mb.button_index
	var jb := e as InputEventJoypadButton
	if jb != null:
		return "pad:%d" % jb.button_index
	var jm := e as InputEventJoypadMotion
	if jm != null:
		return "axis:%d:%d" % [jm.axis, 1 if jm.axis_value > 0.0 else -1]
	return "other:" + e.as_text()


func _signatures(action: String) -> Dictionary:
	var out := {}
	for e in InputMap.action_get_events(action):
		out[_sig(e)] = true
	return out


func _shared_pairs() -> Dictionary:
	var names: Array[String] = []
	for a: StringName in InputMap.get_actions():
		if not (a as String).begins_with("ui_"):
			names.append(a as String)
	names.sort()
	var by_sig := {}
	for a in names:
		for sg: String in _signatures(a):
			if not by_sig.has(sg):
				by_sig[sg] = []
			(by_sig[sg] as Array).append(a)
	var out := {}
	for sg: String in by_sig:
		var lst := by_sig[sg] as Array
		for i in lst.size():
			for j in range(i + 1, lst.size()):
				out["%s|%s" % [lst[i], lst[j]]] = sg
	return out


func _test_keys() -> void:
	for a: String in ["system_map", "map_switch", "radar_toggle", "radar_range"]:
		_check("keys: %s is bound" % a, InputMap.has_action(a) and not InputMap.action_get_events(a).is_empty())
	var shared := _shared_pairs()
	var unlisted: Array[String] = []
	for p: String in shared:
		if not ALLOWED_SHARED.has(p):
			unlisted.append("%s (%s)" % [p, shared[p]])
	var gone: Array[String] = []
	for p: String in ALLOWED_SHARED:
		if not shared.has(p):
			gone.append(p)
	_check("keys: no unlisted shared key", unlisted.is_empty(), ", ".join(unlisted))
	_check("keys_ every listed share still exists (the list stays honest)", gone.is_empty(), ", ".join(gone))
	var clash: Array[String] = []
	for a in MAP_ACTIONS:
		for f in FLIGHT_ACTIONS:
			if shared.has(_pair(a, f)):
				clash.append("%s/%s" % [a, f])
	_check("keys_ system_map, radar_toggle and radar_range share nothing with a flight action", clash.is_empty(), ", ".join(clash))
	var ms: Array[String] = []
	for p: String in shared:
		var parts := p.split("|")
		if "map_switch" in parts:
			var other := parts[0] if parts[1] == "map_switch" else parts[1]
			if not (other in ["toggle_mode", "build_switch", "toggle_view"]):
				ms.append(other)
	_check("keys_ map_switch shares only with toggle_mode, build_switch and toggle_view", ms.is_empty(), ", ".join(ms))
	var ks := _signatures("map_switch")
	_check("keys: map_switch is Tab and pad Y", ks.has("key:%d:0000" % KEY_TAB) and ks.has("pad:%d" % JOY_BUTTON_Y) and ks.size() == 2)
	_check("keys: M, comma, period", _signatures("system_map").has("key:%d:0000" % KEY_M)
		and _signatures("radar_toggle").has("key:%d:0000" % KEY_COMMA) and _signatures("radar_range").has("key:%d:0000" % KEY_PERIOD))


static func _pair(a: String, b: String) -> String:
	return "%s|%s" % [a, b] if a < b else "%s|%s" % [b, a]


# --- step 2: MapMath -----------------------------------------------------------------------------

func _near(a: Vector2, b: Vector2, eps := 0.01) -> bool:
	return a.distance_to(b) <= eps


func _test_radar_math() -> void:
	var id := Basis.IDENTITY
	var at := Vector3(100, 20, -50)
	var R := 72.0
	var rng := 3000.0
	var ahead := MapMath.to_radar(MapMath.radar_local(id, at, at + Vector3(0, 0, -1500)), rng, R)
	_check("radar: ahead lands on screen up", _near(ahead["p"] as Vector2, Vector2(0, -R * 0.5)) and ahead["inside"] as bool, str(ahead["p"]))
	var right := MapMath.to_radar(MapMath.radar_local(id, at, at + Vector3(1500, 0, 0)), rng, R)
	_check("radar: right lands on the right", _near(right["p"] as Vector2, Vector2(R * 0.5, 0)), str(right["p"]))
	var behind := MapMath.to_radar(MapMath.radar_local(id, at, at + Vector3(0, 0, 1500)), rng, R)
	_check("radar: behind lands on screen down", _near(behind["p"] as Vector2, Vector2(0, R * 0.5)), str(behind["p"]))
	var far := MapMath.to_radar(MapMath.radar_local(id, at, at + Vector3(0, 0, -6000)), rng, R)
	_check("radar: 2x range is outside and its rim point sits at 0.94 R in the same direction",
		not (far["inside"] as bool) and _near(far["rim"] as Vector2, Vector2(0, -R * 0.94)), str(far["rim"]))
	var far2 := MapMath.to_radar(Vector3(6000, 0, 6000), rng, R)
	_check("radar: a diagonal rim point keeps the direction",
		_near(far2["rim"] as Vector2, Vector2(1, 1).normalized() * R * 0.94), str(far2["rim"]))
	var zero := MapMath.to_radar(Vector3.ZERO, rng, R)
	_check("radar: the zero vector gives straight up on the rim and no stem", _near(zero["rim"] as Vector2, Vector2.UP * R * 0.94)
		and is_zero_approx(zero["stem"] as float) and zero["inside"] as bool)
	var above := MapMath.to_radar(Vector3(0, 750, 0), rng, R)
	_check("radar: height above gives a negative stem", is_equal_approx(above["stem"] as float, -R * 0.25), str(above["stem"]))
	var below := MapMath.to_radar(Vector3(0, -750, 0), rng, R)
	_check("radar: height below gives a positive stem", is_equal_approx(below["stem"] as float, R * 0.25))
	var tall := MapMath.to_radar(Vector3(0, 99999, 0), rng, R)
	_check("radar: the stem is clamped to 18 px", is_equal_approx(tall["stem"] as float, -MapMath.STEM_MAX)
		and is_equal_approx(MapMath.to_radar(Vector3(0, -99999, 0), rng, R)["stem"] as float, MapMath.STEM_MAX))
	# Ship yawed 90 degrees to the left: its forward (-Z) now points to world -X.
	var yawed := Basis(Vector3.UP, PI * 0.5)
	var l := MapMath.radar_local(yawed, Vector3.ZERO, Vector3(-1000, 0, 0))
	_check("radar_local: a yawed ship sees world -X straight ahead", l.distance_to(Vector3(0, 0, -1000)) < 0.01, str(l))
	var r := MapMath.radar_local(yawed, Vector3.ZERO, Vector3(0, 0, -1000))
	_check("radar_local: the old forward is on the ship's right", r.distance_to(Vector3(1000, 0, 0)) < 0.01, str(r))
	var scaled := MapMath.radar_local(id.scaled(Vector3(2, 2, 2)), Vector3.ZERO, Vector3(0, 0, -1000))
	_check("radar_local: a scaled basis does not scale the distance", scaled.distance_to(Vector3(0, 0, -1000)) < 0.01, str(scaled))
	_check("plane: x and z", MapMath.plane(Vector3(1, 9, 3)) == Vector2(1, 3))
	_check("ranges: 1, 3, 10 km and the cycle wraps", MapMath.RANGES_M.size() == 3 and MapMath.RANGES_M[0] == 1000.0
		and MapMath.RANGES_M[1] == 3000.0 and MapMath.RANGES_M[2] == 10000.0 and MapMath.next_range(0) == 1 and MapMath.next_range(1) == 2 and MapMath.next_range(2) == 0)
	_check("ranges: labels", MapMath.range_label(1000.0) == "1 km" and MapMath.range_label(3000.0) == "3 km" and MapMath.range_label(10000.0) == "10 km")


func _test_stance() -> void:
	var bad := 0
	for own: bool in [true, false]:
		for hostile: bool in [true, false]:
			for st in 4:
				var want := MapMath.Stance.NEUTRAL
				if own:
					want = MapMath.Stance.OWN
				elif hostile:
					want = MapMath.Stance.HOSTILE
				elif st == GameState.Standing.FRIENDLY or st == GameState.Standing.ALLIED:
					want = MapMath.Stance.FRIENDLY
				if MapMath.stance(own, hostile, st) != want:
					bad += 1
	_check("stance: all 16 combinations", bad == 0, str(bad))
	_check("stance: own beats hostile", MapMath.stance(true, true, 0) == MapMath.Stance.OWN)
	_check("stance: a hostile standing alone is neutral (hostility is the flag)", MapMath.stance(false, false, GameState.Standing.HOSTILE) == MapMath.Stance.NEUTRAL)
	var cols := {}
	for s in 4:
		cols[MapMath.stance_colour(s)] = true
	_check("stance: four distinct colours", cols.size() == 4)
	_check("stance: hostile red and friendly green", MapMath.stance_colour(MapMath.Stance.HOSTILE) == Hud.COL_ENEMY
		and MapMath.stance_colour(MapMath.Stance.FRIENDLY) == Hud.COL_ALLY)


func _test_cluster() -> void:
	var pts: Array[Vector3] = [Vector3(0, 0, 0), Vector3(200, 0, 0), Vector3(400, 30, 100),
		Vector3(3000, 0, 3000), Vector3(3100, 0, 3050)]
	var f := MapMath.cluster(pts)
	_check("cluster: two groups 3 km apart give two fields", f.size() == 2, str(f.size()))
	_check("cluster: the bigger field comes first", (f[0]["n"] as int) == 3 and (f[1]["n"] as int) == 2, str(f))
	_check("cluster: each field names its first point", (f[0]["first"] as int) == 0 and (f[1]["first"] as int) == 3, str(f))
	var c0 := f[0]["centre"] as Vector3
	_check("cluster: the centre is the mean", c0.distance_to(Vector3(200, 10, 33.333)) < 0.1, str(c0))
	_check("cluster: the radius is the farthest member plus 40 m", is_equal_approx(f[0]["radius"] as float,
		maxf(maxf(c0.distance_to(pts[0]), c0.distance_to(pts[1])), c0.distance_to(pts[2])) + 40.0))
	var one := MapMath.cluster([Vector3(5, 0, 5)] as Array[Vector3])
	_check("cluster: one rock is one field of n 1", one.size() == 1 and (one[0]["n"] as int) == 1 and is_equal_approx(one[0]["radius"] as float, 40.0))
	_check("cluster: no rocks, no field", MapMath.cluster([] as Array[Vector3]).is_empty())
	var shifted: Array[Vector3] = [pts[3], pts[4], pts[0], pts[1], pts[2]]
	var f2 := MapMath.cluster(shifted)
	_check("cluster: the first index follows the points, not the field's rank", (f2[0]["first"] as int) == 2 and (f2[1]["first"] as int) == 0, str(f2))
	var chain: Array[Vector3] = []
	for i in 6:
		chain.append(Vector3(i * 500.0, 0, 0))
	_check("cluster: a chain of links under 600 m is one field (single linkage)", MapMath.cluster(chain).size() == 1)


func _test_pick() -> void:
	var v := GalaxyMap.make_view(Vector2.ZERO, 0.1, Vector2(800, 600))
	var items: Array[Dictionary] = [
		{"kind": MapMath.K_STATION, "pos": Vector3(1000, 0, 0)},
		{"kind": MapMath.K_SHIP, "pos": Vector3(1010, 0, 0)},
		{"kind": MapMath.K_GATE, "pos": Vector3(-2000, 0, 1000)},
		{"kind": MapMath.K_FIELD, "pos": Vector3(0, 0, -3000), "radius": 600.0},
	]
	var at_station := GalaxyMap.to_screen(Vector2(1000, 0), v)
	# The ship is 1 px from the station: a tie within 2 px goes to the ship.
	_check("pick: a tie within 2 px goes to the ship", MapMath.pick(items, v, at_station, 16.0) == 1)
	var at_ship := GalaxyMap.to_screen(Vector2(1010, 0), v)
	_check("pick: the ship under the cursor", MapMath.pick(items, v, at_ship, 16.0) == 1)
	items[1]["pos"] = Vector3(1100, 0, 0)   # 10 px away
	_check("pick: nearest wins outside the tie", MapMath.pick(items, v, at_station + Vector2(1, 0), 16.0) == 0)
	_check("pick: nearest wins on the other side", MapMath.pick(items, v, GalaxyMap.to_screen(Vector2(1100, 0), v), 16.0) == 1)
	_check("pick: the gate", MapMath.pick(items, v, GalaxyMap.to_screen(Vector2(-2000, 1000), v) + Vector2(3, 3), 16.0) == 2)
	_check("pick: nothing in reach is -1", MapMath.pick(items, v, Vector2(5, 590), 16.0) == -1)
	var inside_field := GalaxyMap.to_screen(Vector2(0, -3000), v) + Vector2(30, 0)
	_check("pick: a click inside a field's scaled radius hits the field", MapMath.pick(items, v, inside_field, 16.0) == 3)
	var near_both := GalaxyMap.to_screen(Vector2(1000, 0), v)
	items[3]["pos"] = Vector3(1000, 0, 0)
	_check("pick: a field never beats another item", MapMath.pick(items, v, near_both, 16.0) == 0)
	var prio: Array[Dictionary] = [
		{"kind": MapMath.K_LOOT, "pos": Vector3.ZERO}, {"kind": MapMath.K_WRECK, "pos": Vector3.ZERO},
		{"kind": MapMath.K_GATE, "pos": Vector3.ZERO}, {"kind": MapMath.K_STATION, "pos": Vector3.ZERO},
	]
	_check("pick: tie order is ship > station > gate > wreck > loot", MapMath.pick(prio, v, GalaxyMap.to_screen(Vector2.ZERO, v), 16.0) == 3)
	prio.remove_at(3)
	_check("pick: gate before wreck before loot", MapMath.pick(prio, v, GalaxyMap.to_screen(Vector2.ZERO, v), 16.0) == 2)
	prio.remove_at(2)
	_check("pick: wreck before loot", MapMath.pick(prio, v, GalaxyMap.to_screen(Vector2.ZERO, v), 16.0) == 1)


func _test_mission_marks() -> void:
	var st := GameState.new_game(1)
	st.current_system = 3
	var g1 := Gate.new()
	g1.link_id = 17
	g1.gate_id = Galaxy.gate_id(17, 3)
	var g2 := Gate.new()
	g2.link_id = 18
	g2.gate_id = Galaxy.gate_id(18, 3)
	var gates: Array[Gate] = [g1, g2]
	st.missions.append({"kind": "haul", "system": 3, "station": "x_post", "units": 5.0, "progress": 0.0})
	st.missions.append({"kind": "repair_gate", "system": 3, "link": 17})
	st.missions.append({"kind": "haul", "system": 5, "station": "elsewhere", "units": 5.0, "progress": 0.0})
	st.missions.append({"kind": "scan", "system": 3, "units": 2.0, "progress": 0.0})
	st.missions.append({"kind": "repair_gate", "system": 3, "link": 99})
	var marks := MapMath.mission_marks(st, gates)
	var kinds: Array[String] = []
	for m in marks:
		kinds.append(m["kind"] as String)
	_check("marks: station, gate and scan of this system, nothing from elsewhere", kinds.size() == 3 and kinds[0] == "station" and kinds[1] == "gate" and kinds[2] == "scan", str(kinds))
	_check("marks: the station id and the gate id", (marks[0]["id"] as String) == "x_post" and (marks[1]["id"] as String) == g1.gate_id, str(marks))
	_check("marks: the label is the mission log line", (marks[0]["label"] as String).begins_with("Haul 5 Freight to "), str(marks[0]["label"]))
	_check("marks: no state, no marks", MapMath.mission_marks(null, gates).is_empty())
	g1.free()
	g2.free()


func _test_fit_view() -> void:
	var area := Vector2(1000, 800)
	var pts: Array[Vector2] = [Vector2(-4000, -3000), Vector2(4000, 3000)]
	var sys := GalaxyMap.fit_view(pts, area, 70.0, 0.4, 0.008)
	_check("fit_view: a system fits at its own small scale", (sys["scale"] as float) < 0.2 and (sys["scale"] as float) >= 0.008, str(sys["scale"]))
	var q1 := GalaxyMap.to_screen(pts[0], sys)
	var q2 := GalaxyMap.to_screen(pts[1], sys)
	_check("fit_view: both corners are inside the area", q1.x >= 0 and q1.y >= 0 and q2.x <= area.x and q2.y <= area.y, "%s %s" % [q1, q2])
	var gal := GalaxyMap.fit_view(pts, area, 70.0, 40.0)
	_check("fit_view: the galaxy default still clamps to its minimum", is_equal_approx(gal["scale"] as float, GalaxyMap.MIN_SCALE), str(gal["scale"]))
	var same := GalaxyMap.fit_view([Vector2(0, 0), Vector2(10, 10)] as Array[Vector2], Vector2(1000, 1000), 70.0)
	_check("fit_view: the galaxy default max is unchanged", is_equal_approx(same["scale"] as float, GalaxyMap.MAX_SCALE))


# --- step 3: nav target --------------------------------------------------------------------------

func _test_nav() -> void:
	var nav := NavTarget.new()
	_check("nav: starts empty", not nav.is_set() and not nav.valid(0))
	var n := Node3D.new()
	root.add_child(n)
	n.global_position = Vector3(10, 0, 20)
	nav.set_node(MapMath.K_STATION, "st1", n, "Trade post", 4)
	_check("nav: set_node is set and valid in its system", nav.is_set() and nav.valid(4) and nav.key == "st1" and nav.label == "Trade post")
	_check("nav: pos follows the node", nav.pos().distance_to(Vector3(10, 0, 20)) < 0.001)
	n.global_position = Vector3(50, 5, -20)
	_check("nav: pos follows the node when it moves", nav.pos().distance_to(Vector3(50, 5, -20)) < 0.001)
	_check("nav: a different system makes it invalid", not nav.valid(5))
	n.queue_free()
	_check("nav: a node queued for deletion makes it invalid", not nav.valid(4))
	n.free()
	_check("nav: a freed node makes it invalid", not nav.valid(4))
	nav.clear()
	_check("nav: clear", not nav.is_set() and nav.key == "")
	nav.set_point(MapMath.K_FIELD, "field:1", Vector3(1, 2, 3), "Asteroid field", 2)
	_check("nav: set_point gives the fixed position", nav.pos() == Vector3(1, 2, 3) and nav.valid(2) and not nav.valid(3))
	nav.clear()
	_check("nav: an empty target has no position", nav.pos() == Vector3.ZERO and not nav.is_set())


# --- step 6: layout --------------------------------------------------------------------------------

func _test_layout() -> void:
	for vs: Vector2 in [Vector2(1920, 1080), Vector2(2560, 1080), Vector2(1280, 720)]:
		# `expand` stretch: the canvas keeps the height 1080 and grows in width, so these are canvas sizes.
		var canvas := Vector2(maxf(vs.x * 1080.0 / vs.y, 1920.0), 1080.0)
		var rect := HudRadar.rect(canvas)
		var help := Hud.help_rect(canvas)
		var log := Rect2(MissionLog.MARGIN - 12.0, MissionLog.TOP - 28.0, MissionLog.WIDTH, 40.0)
		var notes := Rect2(canvas.x - Notifications.MARGIN - Notifications.WIDTH, Notifications.TOP, Notifications.WIDTH, 600.0)
		_check("layout %dx%d: the radar disc is 200 px wide at 1080p" % [roundi(vs.x), roundi(vs.y)], is_equal_approx(rect.size.x, 200.0) and is_equal_approx(rect.size.y, 200.0), str(rect))
		_check("layout %dx%d: the radar is inside the canvas" % [roundi(vs.x), roundi(vs.y)], Rect2(Vector2.ZERO, canvas).encloses(rect), str(rect))
		_check("layout %dx%d: the radar does not touch the help box" % [roundi(vs.x), roundi(vs.y)], not rect.intersects(help), "%s %s" % [rect, help])
		var target := Rect2(canvas.x * 0.5 - 150.0, Hud.target_panel_y(canvas, true) - 22.0, 300.0, 88.0)
		_check("layout %dx%d: the target panel does not touch the help box" % [roundi(vs.x), roundi(vs.y)], not target.intersects(help), "%s %s" % [target, help])
		_check("layout %dx%d: the radar (its range label sits inside the disc) does not touch the mission log title" % [roundi(vs.x), roundi(vs.y)],
			not rect.intersects(log), "%s %s" % [rect, log])
		_check("layout %dx%d: the radar does not touch the notifications column" % [roundi(vs.x), roundi(vs.y)], not rect.intersects(notes))


# --- polish (2026-12-15): 3D range, glyph clamp, rim markers, cap ---------------------------------

func _test_range_3d() -> void:
	var R := 100.0
	var rng := 3000.0
	# Planar 2000 m, 2500 m above: 3D 3202 m, so out of range although the planar offset is inside the disc.
	var high := MapMath.to_radar(Vector3(2000, 2500, 0), rng, R)
	_check("range 3D: 2 km out and 2.5 km up is out of range", not (high["inside"] as bool))
	_check("range 3D: the planar position is kept for drawing", _near(high["p"] as Vector2, Vector2(2000, 0) * (R / rng)))
	_check("range 3D: the rim point keeps the planar direction", _near(high["rim"] as Vector2, Vector2(R * 0.94, 0)), str(high["rim"]))
	var above := MapMath.to_radar(Vector3(0, 4000, 0), rng, R)
	_check("range 3D: straight above beyond the range is out and pins straight up", not (above["inside"] as bool)
		and _near(above["rim"] as Vector2, Vector2.UP * R * 0.94), str(above))
	var near := MapMath.to_radar(Vector3(1000, -1000, -1000), rng, R)
	_check("range 3D: 1732 m away in 3D is inside", near["inside"] as bool)
	var edge := MapMath.to_radar(Vector3(1800, 2400, 0), rng, R)   # exactly 3000 m
	_check("range 3D: exactly at the range counts as inside", edge["inside"] as bool)
	_check("range 3D: in_range matches", MapMath.in_range(Vector3(3, 4, 0), 5.0) and not MapMath.in_range(Vector3(3, 4, 1), 5.0))
	# Whatever is in range in 3D has a planar position inside the disc.
	var ok := true
	var r := RandomNumberGenerator.new()
	r.seed = 3
	for _i in 400:
		var l := Vector3(r.randf_range(-12000, 12000), r.randf_range(-6000, 6000), r.randf_range(-12000, 12000))
		var rr := MapMath.to_radar(l, rng, R)
		if (rr["inside"] as bool) and (rr["p"] as Vector2).length() > R + 0.001:
			ok = false
	_check("range 3D: an in-range item never draws outside the disc", ok)


func _test_glyph_clamp() -> void:
	var R := 100.0
	_check("fit_glyph: a point that fits stays", MapMath.fit_glyph(Vector2(30, 40), 6.0, R) == Vector2(30, 40))
	var f := MapMath.fit_glyph(Vector2(0, -98), 6.0, R)
	_check("fit_glyph: a point near the rim moves in so the glyph fits", _near(f, Vector2(0, -94)), str(f))
	_check("fit_glyph: the direction is kept", _near(MapMath.fit_glyph(Vector2(300, 400), 5.0, R).normalized(), Vector2(0.6, 0.8), 0.001))
	_check("fit_glyph: an extent larger than the disc gives the centre", MapMath.fit_glyph(Vector2(10, 10), 150.0, R) == Vector2.ZERO)
	_check("extent: a gate with the route ring is wider than the gate alone",
		MapMath.icon_extent(MapMath.K_GATE, 4.5, true) > MapMath.icon_extent(MapMath.K_GATE, 4.5) and MapMath.icon_extent(MapMath.K_GATE, 4.5) >= 6.5)
	_check("extent: the mission brackets widen a glyph", MapMath.icon_extent(MapMath.K_SHIP, 3.5, false, true) > MapMath.icon_extent(MapMath.K_SHIP, 3.5))
	# The gate and next-gate glyph at any position of the disc and any stem stays inside the disc (the defect: up to 18 px out).
	var worst := 0.0
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	for kind: int in [MapMath.K_GATE, MapMath.K_STATION, MapMath.K_SHIP, MapMath.K_WRECK, MapMath.K_LOOT, MapMath.K_NAV]:
		var sz := 4.5 if kind == MapMath.K_GATE else 3.5
		for next: bool in [false, true]:
			var ext := MapMath.icon_extent(kind, sz, next, kind == MapMath.K_SHIP)
			for _i in 300:
				var a := rng.randf() * TAU
				var p := Vector2.from_angle(a) * rng.randf_range(0.0, R)
				var stem := rng.randf_range(-MapMath.STEM_MAX, MapMath.STEM_MAX)
				var ip := MapMath.fit_glyph(p + Vector2(0, stem), ext, R)
				worst = maxf(worst, ip.length() + ext)
	_check("glyph clamp: every glyph stays inside the disc whatever the stem (worst %.2f of %.0f)" % [worst, R], worst <= R + 0.001)
	# And without the clamp the old drawing did leak (guards the test itself).
	var leak := (Vector2(0, -R * 0.99) + Vector2(0, -MapMath.STEM_MAX)).length() + MapMath.icon_extent(MapMath.K_GATE, 4.5, true)
	_check("glyph clamp: the unclamped gate at the rim with a full stem would leak", leak > R + 10.0, "%.1f" % leak)


func _test_rim_geometry() -> void:
	var R := 100.0
	var worst := 0.0
	for deg in range(0, 360, 7):
		var rim := Vector2.UP.rotated(deg_to_rad(float(deg))) * R * MapMath.RIM_FRAC
		for big: bool in [false, true]:
			for pt in MapMath.rim_marker(rim, big):
				worst = maxf(worst, pt.length())
	_check("rim marker: every vertex stays inside the disc (worst %.2f)" % worst, worst <= R)
	_check("rim marker: a zero rim point points up", MapMath.rim_marker(Vector2.ZERO, true)[0].y < 0.0)
	var font := ThemeDB.fallback_font
	var tw := font.get_string_size("Sundara", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11)
	var all_in := true
	var overlap_rim := false
	for deg in range(0, 360, 10):
		var rim := Vector2.UP.rotated(deg_to_rad(float(deg))) * R * MapMath.RIM_FRAC
		var lr := MapMath.rim_label_rect(rim, tw, R)
		var corners: Array[Vector2] = [lr.position, lr.end, Vector2(lr.position.x, lr.end.y), Vector2(lr.end.x, lr.position.y)]
		for c in corners:
			if c.length() > R - 1.0:
				all_in = false
		if lr.has_point(rim):
			overlap_rim = true
	_check("rim label: the four corners lie inside the disc at every angle", all_in)
	_check("rim label: the text does not sit on its own marker", not overlap_rim)
	_check("short_name: cut at 8 characters", MapMath.short_name("Abc") == "Abc" and MapMath.short_name("Brabos Omega") == "Brabos O"
		and MapMath.short_name("12345678") == "12345678")


func _test_select_drawn() -> void:
	var d := PackedFloat64Array()
	var h := PackedByteArray()
	for i in 100:
		d.append(float(i))
		h.append(0 if i == 90 or i == 95 else 1)
	var cap := MapMath.select_drawn(d, h, 48)
	var s := {}
	for i in cap:
		s[i] = true
	_check("cap: 48 of 100 are drawn", cap.size() == 48 and s.size() == 48)
	_check("cap: far hostiles are kept", s.has(90) and s.has(95))
	_check("cap: the rest is the nearest first", s.has(0) and s.has(45) and not s.has(46) and not s.has(99), str(cap))
	_check("cap: under the cap nothing is dropped", MapMath.select_drawn(d.slice(0, 10), h.slice(0, 10), 48).size() == 10)
	var many := PackedByteArray()
	var dd := PackedFloat64Array()
	for i in 60:
		many.append(0)
		dd.append(float(60 - i))
	var c2 := MapMath.select_drawn(dd, many, 48)
	var all_h := true
	for i in c2:
		if dd[i] > 48.5:
			all_h = false
	_check("cap: with more hostiles than the cap the nearest hostiles win", c2.size() == 48 and all_h, str(c2))
