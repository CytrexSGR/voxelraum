class_name BuildMode
extends Node
## Build mode for the station and the player ship (docs/plan-station.md, T4).
## B near the station enters, B or Esc leaves. The mouse cursor is free: it picks the face under it,
## a ghost cube shows where the block goes (green: allowed and affordable, red: not). LMB places
## (pays from the station storage; holding and moving paints along the start layer), a right click
## without drag removes (refunds), right drag orbits, middle drag pans, wheel zooms towards the
## cursor, F focuses the block under the cursor. Keys aim exactly (docs/plan-build-step.md): step, size, axis locks,
## match face, Enter, Delete and movable mirror planes; the math is `BuildCursor`, the plan of preview and action `BuildPlan`.
## Ship blocks are gated by the shipyard level, the ship has a size cap, M mirrors on the ship's
## left-right axis (the station has up to three mirror planes: M, comma, period), U upgrades the shipyard. The logic (check_*, place_at, remove_at, pick,
## upgrade_shipyard) does not depend on input or camera, so tests drive it directly.

signal entered
signal left
## kind is "place", "remove" or "upgrade".
signal edited(kind: String, world_pos: Vector3, block_id: int)
## Every cell an edit put in, took out or painted ("place", "remove", "paint"), body-local metres (stable under grid growth),
## for effects (src/fx/build_feel.gd). `ids` are the blocks put in or taken out, for "paint" the new colour of each cell.
signal cells_changed(kind: String, body: VoxelBody, local: PackedVector3Array, ids: PackedByteArray)
## The active tool changed (set_tool, set_clipboard).
signal tool_changed(tool: int)
## L pressed: the blueprint library dialog should open (the dialog lives in the UI).
signal library_requested

## Build tools (docs/plan-build-2.md; W0 declares the surface, P2 implements the behaviour).
enum Tool { PLACE, BOX, COPY, PASTE, PAINT, REPLACE }
## What a replace click takes: the connected area of the block under the cursor, or every such block of the body.
enum Replace { AREA, BODY }

const MAX_PICK := 600.0
## How far beside a mount Shift+click still picks it, screen pixels.
const MOUNT_PICK_PX := 48.0
const CREATIVE_LENGTH_CELLS := 440
const PLANE_COLOURS: Array[Color] = [Color(1.0, 0.35, 0.3), Color(0.35, 1.0, 0.4), Color(0.35, 0.6, 1.0)]
const DRAG_INTERVAL := 0.07
const MESSAGE_TIME := 2.4
## A line that explains the turret stays longer.
const TURRET_HINT_S := 6.0
const DRAG_MIN_TURN_DEG := 0.35
const DRAG_MIN_CURSOR_PX := 2.0
## A right press that moves less than this many pixels is a click (remove), not an orbit.
const CLICK_MAX_TRAVEL := 5.0
## Orbit distance a focus glides to (at most; never zooms out).
const FOCUS_DIST := 14.0
## Part of the screen (each side) the stepped ghost may not enter before the view follows it.
const FOLLOW_MARGIN := 0.1
## Which of `BuildCursor.axes` (right, up, away) a step key moves along, and its sign.
const STEP_ACTIONS := {
	"build_step_left": Vector2i(0, -1), "build_step_right": Vector2i(0, 1),
	"build_step_down": Vector2i(1, -1), "build_step_up": Vector2i(1, 1),
	"build_step_near": Vector2i(2, -1), "build_step_away": Vector2i(2, 1),
}
## What the Place ghost builds: one block or module, the sized box, or a layer on the matched face.
enum Shape { ONE, BOX, FACE }
const PAN_SPEED := 0.9
## Q/E held: how fast the body rolls in the view (rad/s).
const ROLL_SPEED := 1.8
## Transparency of the own ship while the station is edited.
const SHIP_GHOST := 0.85
## Seconds between two alarm sounds while the ship takes damage.
const ALARM_GAP := 4.0
## Block names for the build UI where Blocks.NAME is ambiguous.
const LABEL := {
	Blocks.HULL: "Hull", Blocks.S_HULL: "Station hull", Blocks.ACCENT: "Light strip",
	Blocks.GLASS: "Glass", Blocks.ARMOR: "Armor", Blocks.CARGO: "Cargo bay",
	Blocks.THRUSTER: "Thruster", Blocks.LASER: "Laser", Blocks.TURRET: "Turret",
	Blocks.STORAGE: "Storage", Blocks.REFINERY: "Refinery", Blocks.ASSEMBLER: "Fabricator",
	Blocks.SHIPYARD: "Shipyard",
}

var station: Station
## The station he builds at: the own station he is at (docked, else his outpost within dock range), the home station in
## every other case. Build mode holds on to the one it was opened at. The yard level stays `station`'s.
var site: Station:
	get:
		return _site if active and is_instance_valid(_site) else _find_site()
var _site: Station
var _site_id := 0
var player: Ship
var cam: ShipCamera
var ctrl: PlayerController
var hud: Hud
var sfx: Sfx
var fx: Fx
var jump: JumpController
## Founding an outpost: its ghost and input take over build mode while `placer.active`.
var placer := OutpostPlacer.new()

var active := false
## Screen position (viewport pixels) the picking ray goes through: the mouse cursor.
var cursor := Vector2.ZERO
var target: VoxelBody
var palette_idx := 0
var tool: int = Tool.PLACE
## Module / prop / paste yaw in quarter turns (Q/E).
var yaw := 0
## While Q/E roll the view: 1 = seen from behind, -1 = from the front, 0 = not rolling. Kept until the key is up.
var _roll_side := 0
## Selected paint colour (N / Shift+N), 0 = unpainted.
var paint_idx := 0
## Box depth along the face normal ([ ]).
var box_depth := 1
## Stepped ghost, axis locks and block size.
var stepper := BuildCursor.new()
## "Match face": the Place ghost covers the flat face under the cursor.
var match_face := false
## Palette group (0 key); 1-9 pick inside the group.
var group_idx := 0
var clipboard: VoxelClip = null
## The part whose items the panel shows (stable cell, `Modules.NONE` for none).
var _mount_sel := Modules.NONE
var paste_turns := 0
## The clipboard before `paste_turns`: mirrored about its own x, then tumbled (a `Modules` orientation).
var paste_flip := false
var paste_tip := 0
## True when `ghost_reason` says what a click does (the count and price of a replace): the cursor text is green then.
var ghost_good := false
var _radial_ship := false
var _radial_station := false
var _ship_axis_z := 0.0  # ship body-local z of the middle of the CORE, metres: with `_mirror_plane` the axis of x4
var _replace_kind := 0   # the block under the cursor when a replace drag began
var _replace_key: Array = []
var _replace_cells: Array[Vector3i] = []
var _replace_view: Dictionary = {}
var _replace_msec := 0
## A UI text field has focus: no pan, no keys.
var input_locked := false
## Block count of the player ship at the start; the cap without a GameState is this plus per-level growth.
var ship_base_count := 0
## World 1: faction unlocks, class limits and styles read this (set by Main via `set_state`). Null = Build 2 rules.
var state: GameState = null
## Last feedback line and whether it was good news.
var message := ""
var message_good := true
var message_t := 0.0
## Result of the last `pick` and the check of its place cell ("" = allowed and affordable).
var pick_info: Dictionary = {}
var ghost_reason := ""
## True when `ghost_reason` names what an amber (partial) paste leaves out, not why a red ghost is blocked: the cursor text is amber then.
var ghost_partial := false
## Why the paste preview is red, or what it leaves out when amber (`_paste_preview`).
var _paste_why := ""

var _bbox: Array[Vector3i] = []
var _bbox_key: Array = []
var _reach_m := 0.0   ## the ship's length before the last removals (`_length_had`), of the body `_reach_body`
var _reach_body := 0
var _mirror_plane := 0.0  # ship body-local x of the left-right axis, metres
## Mirror planes (docs/plan-builder-1.md P2), one bit per plane normal to a grid axis (bit 0 x, 1 y, 2 z). The ship keeps its
## one left-right plane (x); the station has all three. Each target remembers its own set.
var _sym_ship := 0
var _sym_station := 0
## Station plane positions, body-local metres (like `_mirror_plane`, so growth does not move them), and the body they belong to.
var _station_planes := Vector3.ZERO
var _station_planes_id := 0
var _plane_views: Array[Node3D] = []
var _drag := 0  # 0 none, 1 place, 2 remove
var _drag_first := Vector3.ZERO  # a dragged row of pieces: its first low cell, body-local metres
var _drag_axis := 0
var _drag_plane := 0.0  # body-local coordinate of the layer along _drag_axis
var _drag_t := 0.0
var _last_cursor := Vector2.ZERO
## Body-local metres of the cell the drag ray was in last: the line goes on only when the ray enters another one.
var _drag_ray := Vector3.INF
## Face normal the stepped ghost took along.
var _step_normal := Vector3i.UP
## Body-local metres of the last stepped or edited cell, and of the last cell the locked mouse ghost had (INF = none).
var _last_spot := Vector3.INF
var _free_spot := Vector3.INF
## The plan the ghost shows (null: one block, one module or no plan) and its cache.
var _shown_plan: BuildPlan
var _preview_key: Array = []
var _preview: BuildPlan
var _face_of: Array = []  # [normal, depth, edit serial, target] the last face plan was asked for
var _face_hit := Vector3i.ZERO  # the block its flood fill started at
var _removal_key: Array = []
var _removal: Array[Vector3i] = []
var _rmb_down := false
var _rmb_travel := 0.0
var _rmb_spot := Vector3.INF  # body-local metres of the block under the right press: an edit may shift the cell indices
var _mmb_down := false
var _last_local := Vector3(INF, INF, INF)
var _last_cam := Transform3D.IDENTITY  # camera at the last drag action: the drag needs the view to move
var _prev_ctrl_mode := Node.PROCESS_MODE_INHERIT
var _at_dock := false     # entered within the home station's dock range: the station can be edited
var _resting := false     # the ship came to rest: held there
var _alarm_wait := 0.0    # seconds until the damage alarm may sound again
var _hp_lost := 0.0       # the ship's and the shield's state of the last tick, for the damage watch
var _shield := 0.0
var _shield_cap := 0.0
## BuildGhost's single-block ghosts and hover outlines, under the names tests and playtests read.
var _ghosts: Array[MeshInstance3D] = []
var _ghost_lines: Array[MeshInstance3D] = []
var _hover_lines: MeshInstance3D
var _hover_face: MeshInstance3D
## Who voices placing, removing and upgrading in build mode instead of the plain sounds and bursts (BuildFeel). Outside
## build mode, and when null or freed: this.
var edit_voice: Node
## Face normal of the last pick (modules and props stand on that face).
var place_normal := Vector3i.UP
var _ghost: BuildGhost
## Box tool state: 0 none, 1 fill, 2 clear, 3 copy.
var _box_kind := 0
var _edit_serial := 0
## Undo / redo steps per build target (P1).
var undo_log := BuildUndo.new()
var _plan_key: Array = []
var _plan: Dictionary = {}
var _plan_msec := 0      # tick of the last dry run
var _plan_cost := 0      # how long it took, ms
var _box_start := Vector3i.ZERO
var _box_raster := Modules.NONE  # the low corner of the large piece the box started on
var _box_cur := Vector3i.ZERO
var _box_axis := 1
var _box_dir := 1
## Where the cursor rested when a box was filled or cleared (look on): no next preview over the fresh work until it moves.
var _box_rest := Vector2.INF
## The paint the cells of the last "remove" wore, in the order of its ids (BuildFeel colours the dust with it).
var removed_paints := PackedByteArray()
## The piece codes (0: a single block) of the cells of the last `cells_changed`, in their order (BuildFeel draws by them).
var changed_rots := PackedByteArray()
var _unit_clips: Dictionary = {}
var _rot_clip: VoxelClip = null
var _rot_src: VoxelClip = null
var _rot_turns := -1
var _mir_src: VoxelClip = null
var _mir_clips: Dictionary = {}


func _init() -> void:
	# Pick after the camera has moved this frame, so the ghost shows exactly what the next click hits
	# (the camera glides on focus/zoom; tree order alone does not guarantee camera-first).
	process_priority = 10
	placer.build = self
	add_child(placer)


func setup(st: Station, ship: Ship) -> void:
	station = st
	player = ship
	ship_base_count = ship.grid.count
	_mirror_plane = _find_mirror_plane(ship)
	_ship_axis_z = _find_planes(ship).z
	if get_parent() is Main:
		_register_commands.call_deferred()   # Main makes its Commands node after this


## Hands build mode the persistent game state: faction locks, shipyard class limits, style cycling and the
## owned faction blueprints in the library (`BlueprintStore.extra_sources`).
func set_state(gs: GameState) -> void:
	state = gs
	if gs == null:
		BlueprintStore.extra_sources = Callable()
		return
	# Not a lambda: the source lives in the static BlueprintStore.extra_sources, and a lambda holds a reference to this
	# script that is still alive when the engine frees the script at exit (heap corruption, rc 134; same cause as
	# MissilePool, see decisions.md "fix-heap"). A bound static method plus a WeakRef (a native object) holds no script.
	BlueprintStore.extra_sources = _owned_source.bind(weakref(gs))


## `BlueprintStore.extra_sources` entry: the blueprints the state behind `holder` (a WeakRef to a GameState) owns; none once it is gone.
static func _owned_source(holder: WeakRef) -> Array[Dictionary]:
	return BlueprintStore.owned_faction_blueprints(holder.get_ref() as GameState)


# --- queries -----------------------------------------------------------------------------

func target_is_ship() -> bool:
	return target != null and target == player


func palette() -> Array[int]:
	return Economy.SHIP_PALETTE if target_is_ship() else Economy.STATION_PALETTE


func selected_block() -> int:
	var p := palette()
	return p[clampi(palette_idx, 0, p.size() - 1)]


## Blocks per side of what a placement puts down (docs/plan-parts.md): the chosen piece, 1 for a block without pieces.
func piece_size() -> int:
	return stepper.piece if Pieces.takes(selected_block()) else 1


## R: the next piece size, 1, 2, 4 and round again.
func step_piece() -> void:
	set_piece(Pieces.SIZES[(Pieces.SIZES.find(stepper.piece) + 1) % Pieces.SIZES.size()])


## The panel's buttons. A block without pieces leaves the choice where it is.
func set_piece(n: int) -> void:
	if not Pieces.takes(selected_block()):
		_say("This block comes in one size", false)
		return
	stepper.piece = n
	_say("Piece %d x %d x %d" % [n, n, n], true)


## Low corner of the piece a placement on cell `c` puts down (`c` itself for single blocks). Under the mouse it takes over
## the raster of a large piece pointed at and, alone, slides out of walls (rules 5 and 6); the keys put it where they say.
func piece_low(c: Vector3i, normal: Vector3i) -> Vector3i:
	var n := piece_size()
	var low := BuildPieces.centred(c, normal, n)
	if n == 1 or pick_info.is_empty() or pick_info.has("aimed") or (pick_info["place"] as Vector3i) != c:
		return low
	low = BuildPieces.aligned(target.grid, pick_info["hit"] as Vector3i, c, normal, n)
	return BuildPieces.slid(target.grid, low, c, normal, n) if stepper.size == Vector3i.ONE else low


## Shipyard level at which a block can be placed (stations are never gated).
func unlock_level(id: int) -> int:
	if not target_is_ship():
		return 1
	return Economy.SHIP_UNLOCK.get(id, 1) as int


## True while `id` cannot be used: shipyard level too low (ship) or faction reputation too low.
func is_locked(id: int) -> bool:
	return lock_text(id) != ""


## Why `id` cannot be used: "" when it can, else "Locked: shipyard level 2", "Locked: Cranefolk 25" or both
## joined with a comma.
func lock_text(id: int) -> String:
	var parts: Array[String] = []
	if station != null and station.shipyard_level < unlock_level(id):
		parts.append("shipyard level %d" % unlock_level(id))
	var fr := faction_lock(id)
	if fr != "":
		parts.append(fr)
	return "Locked: " + ", ".join(parts) if not parts.is_empty() else ""


## The faction part of a block lock ("Cranefolk 25"), "" when free or without a GameState.
func faction_lock(id: int) -> String:
	return state.block_lock(id) if state != null else ""


## True when paint colour `i` may be used (0 = unpainted is always free).
func paint_usable(i: int) -> bool:
	return state == null or i <= 0 or state.unlocked_paint(i)


## Why paint `i` is locked ("Cranefolk 25" style), "" when usable.
func paint_lock(i: int) -> String:
	if paint_usable(i):
		return ""
	return state.unlock_reason("paint", str(i))


## The colour placements apply: the selected one, unless it is locked.
func _paint() -> int:
	return paint_idx if paint_usable(paint_idx) else 0


## Selects paint colour `i`. False with a message when it is locked or out of range.
func set_paint(i: int) -> bool:
	if i < 0 or i >= Blocks.PAINT.size():
		return false
	if not paint_usable(i):
		_say("Locked: " + paint_lock(i), false)
		return false
	paint_idx = i
	return true


## The yard level that counts for the size of a ship (`YardJobs.size_level`: the ring yard adds one).
func size_level() -> int:
	return YardJobs.size_level(state, station.shipyard_level)


## Largest class the shipyard allows (level from the station), null without classes.
func max_class() -> ShipClassDef:
	return ShipClasses.max_for_level(size_level())


## Cells the ship may have. With a GameState: the player budget of the largest allowed class; without one
## the Build 2 rule (start size plus per-level growth).
func ship_block_limit() -> int:
	if state != null:
		var mc := max_class()
		if mc != null:
			return mc.player_budget
	return ship_base_count + Economy.SHIP_BLOCKS_PER_LEVEL * station.shipyard_level


## Blocks that count against the class: those damage took are still part of the ship, the repair brings them back.
func ship_blocks_used() -> int:
	return maxi(player.grid.count, player.design.count if player.design != null else 0)


func ship_blocks_free() -> int:
	return ship_block_limit() - ship_blocks_used()


## Longest side (m) the ship may grow to: `length_max_m` of the largest allowed class, in creative 440 cells of the
## ship's block size. 0 = no limit.
func ship_length_limit() -> float:
	if state != null and state.creative:
		return CREATIVE_LENGTH_CELLS * player.voxel_size
	if state != null:
		var mc := max_class()
		if mc != null:
			return mc.length_max_m
	return 0.0


## "Class: Fighter (max: Corvette)" for the build panel.
func class_text() -> String:
	var cur := ShipClasses.hull_class(ship_extent_m([]), ship_blocks_used())
	var mc := max_class()
	if cur == null or mc == null:
		return ""
	return "Class: %s (max: %s), %s m blocks" % [cur.display_name, mc.display_name, str(player.voxel_size).trim_suffix(".0")]


## Refusal text of the class limits ("Ship too big: shipyard level 2 allows a Corvette (30 m, 4 000 blocks)").
func too_big_text() -> String:
	var mc := max_class()
	if state == null or mc == null:
		return "Ship too big: shipyard level %d allows %d blocks" % [station.shipyard_level, ship_block_limit()]
	return "Ship too big: shipyard level %d allows a %s (%d m, %s blocks)" % [
		station.shipyard_level, mc.display_name, roundi(ship_length_limit()), _thousands(mc.player_budget)]


static func _thousands(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	for i in s.length():
		if i > 0 and (s.length() - i) % 3 == 0:
			out += " "
		out += s[i]
	return ("-" if n < 0 else "") + out


## Longest side in metres of the ship's filled cells together with `extra` cells (inner grid coordinates,
## may lie outside the grid before it grows).
func ship_extent_m(extra: Array[Vector3i]) -> float:
	var bb := _ship_bbox()
	if bb.is_empty() and extra.is_empty():
		return 0.0
	var mn := Vector3i(1 << 20, 1 << 20, 1 << 20)
	var mx := Vector3i(-(1 << 20), -(1 << 20), -(1 << 20))
	if not bb.is_empty():
		mn = bb[0]
		mx = bb[1]
	for c in extra:
		mn = mn.min(c)
		mx = mx.max(c)
	var d := mx - mn + Vector3i.ONE
	return float(maxi(d.x, maxi(d.y, d.z))) * player.voxel_size


## Longest side the ship is, or was before blocks were taken off it (m): taking an end off and putting it back is no growth.
func _length_had() -> float:
	var now := ship_extent_m([])
	return maxf(now, _reach_m) if _reach_body == player.get_instance_id() else now


## Called before blocks leave the ship.
func _keep_reach() -> void:
	_reach_m = _length_had()
	_reach_body = player.get_instance_id()


## [min, max] of the ship's cells, those damage took included; cached until the grid changes.
func _ship_bbox() -> Array[Vector3i]:
	var g := player.grid
	if player.design != null and player.design.cells.size() == g.cells.size():
		g = player.design
	var key := [g.count, g.sx, g.sy, g.sz, _edit_serial, player.get_instance_id()]
	if _bbox_key == key:
		return _bbox
	_bbox_key = key
	_bbox = []
	# Slab scan from the six faces inward: costs the empty margin plus one pass over the occupied
	# extent per axis, not a walk over the whole padded grid after every edit.
	var cells := g.cells
	var z0 := 0
	var z1 := g.sz - 1
	while z0 <= z1 and not _slab_filled(g, 2, z0, 0, g.sy - 1, 0, g.sx - 1):
		z0 += 1
	if z0 > z1:
		return _bbox
	while not _slab_filled(g, 2, z1, 0, g.sy - 1, 0, g.sx - 1):
		z1 -= 1
	var y0 := 0
	var y1 := g.sy - 1
	while not _slab_filled(g, 1, y0, z0, z1, 0, g.sx - 1):
		y0 += 1
	while not _slab_filled(g, 1, y1, z0, z1, 0, g.sx - 1):
		y1 -= 1
	var x0 := 0
	var x1 := g.sx - 1
	while not _slab_filled(g, 0, x0, z0, z1, y0, y1):
		x0 += 1
	while not _slab_filled(g, 0, x1, z0, z1, y0, y1):
		x1 -= 1
	if cells.size() > 0:
		_bbox = [Vector3i(x0, y0, z0), Vector3i(x1, y1, z1)]
	return _bbox


## True when the slab `axis` = `at` holds a filled cell; the other two ranges are inclusive: for axis 2 and
## 1 they are (y range, x range) and (z range, x range), for axis 0 (z range, y range).
static func _slab_filled(g: VoxelGrid, axis: int, at: int, a0: int, a1: int, b0: int, b1: int) -> bool:
	var cells := g.cells
	match axis:
		2:
			for y in range(a0, a1 + 1):
				var base := g.index(0, y, at)
				for x in range(b0, b1 + 1):
					if cells[base + x] != 0:
						return true
		1:
			for z in range(a0, a1 + 1):
				var base := g.index(0, at, z)
				for x in range(b0, b1 + 1):
					if cells[base + x] != 0:
						return true
		_:
			for z in range(a0, a1 + 1):
				for y in range(b0, b1 + 1):
					if cells[g.index(at, y, z)] != 0:
						return true
	return false


func block_label(id: int) -> String:
	return LABEL.get(id, Blocks.NAME[id]) as String


## Why build mode cannot be entered now ("" = it can): it works everywhere, with the player's own living ship.
func refusal() -> String:
	var why := ship_refusal()
	return "Close the screen to build" if why == "" and UiModal.is_open() else why


## The part of `refusal` the build commands share. A screen in the way is none of theirs: the repair screen builds while
## it is open.
func ship_refusal() -> String:
	if not is_instance_valid(station) or not is_instance_valid(player) or not player.alive:
		return "There is no ship to build with."
	if player.is_escape:
		return "Rebuild your ship at a dock to build"
	if jump != null and jump.state != JumpController.State.IDLE:
		return "No building while jumping"
	return ""


func can_enter() -> bool:
	return refusal() == ""


## The station can be edited: it is in this system and alive, and the ship is in its dock range. While building the
## answer is the one from entering (the ship brakes to rest), so it does not change under the player's hands.
func station_in_reach() -> bool:
	var st := site
	if not is_instance_valid(st) or not st.is_inside_tree() or not st.is_alive() or not is_instance_valid(player) or _site_lost():
		return false
	return _at_dock if active else st.in_dock_range(player)


func _find_site() -> Station:
	var main := get_parent() as Main
	if main == null or main.outposts == null:
		return station
	var own := main.own_station(main.docked_at)
	if own != null:
		return own
	var near := main.outposts.here()
	if near != null and is_instance_valid(player) and near.is_alive() and near.in_dock_range(player):
		return near
	return station


## The station build mode was opened at is gone (an outpost destroyed or packed away): nothing is built or paid then.
func _site_lost() -> bool:
	return active and _site_id != 0 and (not is_instance_valid(_site) or not _site.is_alive())


## Who pays for the next edit. At an outpost its storage pays first, then the hold.
func purse() -> BuildPurse:
	var st := site
	return BuildPurse.of(st, player, st != station)


## What the undo record keeps of who paid: the station's instance id, 0 for the hold.
func _payer(pur: BuildPurse) -> int:
	return 0 if pur.is_hold() else site.get_instance_id()


## The record that keeps what is still owed for the body he builds on: the ship he flies (a used hull, `GameState.flown`)
## or an outpost's platform (`OutpostKit`); empty when there is none.
func _ledger() -> Dictionary:
	if state == null:
		return {}
	if target_is_ship():
		return {} if player.is_escape else state.flown
	return OutpostKit.record_of(get_parent() as Main, target as Station)


func _in_debt() -> bool:
	return not (_ledger().get("debt", {}) as Dictionary).is_empty()


## A platform is owed in goods, and that is what its blocks give back: a kit built in counts as the goods of its block.
func _as_goods(cost: Dictionary) -> Dictionary:
	if target_is_ship():
		return cost
	var out := {}
	for item: String in cost:
		var block: Variant = Economy.KIT_ITEMS.find_key(item)
		var part: Dictionary = {item: 1.0} if block == null else Economy.cost_of(block as int)
		for good: String in part:
			out[good] = (out.get(good, 0.0) as float) + (part[good] as float) * (cost[item] as float)
	return out


## A refund. Returns what arrived. A hull in debt: what the edit of step `e` takes off beyond what he put in himself pays the
## debt first, and `e` keeps how much, so a step back restores exactly that.
func _give(pur: BuildPurse, cost: Dictionary, e: BuildUndo.Entry = null) -> Dictionary:
	if e == null or not _in_debt():
		return pur.refund(cost)
	var ledger := _ledger()
	var rest := {}
	var paid := {}
	var own := e.get_meta(&"own", {}) as Dictionary
	for item: String in cost:
		var split := Hangar.refund_split(ledger, item, cost[item] as float)
		rest[item] = split["rest"]
		if (split["debt"] as float) > 0.0:
			paid[item] = split["debt"]
		if (split["own"] as float) > 0.0:
			own[item] = (own.get(item, 0.0) as float) - (split["own"] as float)
	if not paid.is_empty():
		e.set_meta(&"debt", paid)
	if not own.is_empty():
		e.set_meta(&"own", own)
	return pur.refund(rest)


## Step `e` put `cost` into the hull: that much comes back whole when he takes it off again.
func _own(cost: Dictionary, e: BuildUndo.Entry) -> void:
	if not _in_debt() or cost.is_empty():
		return
	var ledger := _ledger()
	var goods := _as_goods(cost)
	for item: String in goods:
		Hangar.add_own(ledger, item, goods[item] as float)
	e.set_meta(&"own", goods.duplicate())


## The debt step `e` paid off: owed again after an undo, paid again after a redo. The same for what he put in himself.
func _replay_debt(e: BuildUndo.Entry, forward: bool) -> void:
	var ledger := _ledger()
	if ledger.is_empty():
		return
	var own := e.get_meta(&"own", {}) as Dictionary
	for item: String in own:
		Hangar.add_own(ledger, item, (own[item] as float) * (1.0 if forward else -1.0))
	if not e.has_meta(&"debt"):
		return
	var debt := ledger.get_or_add("debt", {}) as Dictionary
	var paid := e.get_meta(&"debt") as Dictionary
	for item: String in paid:
		if forward:
			Hangar.pay_debt(debt, item, paid[item] as float)
		else:
			debt[item] = (debt.get(item, 0.0) as float) + (paid[item] as float)


# --- symmetry (docs/plan-builder-1.md P2) ------------------------------------------------------------------------
## Up to three mirror planes on the station (one on the ship), each through the middle of the CORE. Every UI path that edits
## (place, remove, box fill and clear, paste, paint) builds the batch of the cell it was aimed at plus the mirror images, and
## submits it as one `build.*` command: one payment, one journal entry, one undo step. The commands themselves know nothing
## about symmetry, so the host validates a mirrored batch like any other.

const AXIS_NAME: Array[String] = ["left-right (X)", "up-down (Y)", "front-back (Z)"]

## The x plane (M), as before: on the ship the one plane, on the station the first of three.
var mirror: bool:
	get:
		return (mirror_axes() & 1) != 0
	set(v):
		set_mirror_axis(0, v)


## Planes switched on for the current target (bit 0 x, 1 y, 2 z); the ship has only x.
func mirror_axes() -> int:
	if target == null:
		return 0
	return (_sym_ship & 1) if target_is_ship() else _sym_station


func set_mirror_axis(axis: int, on: bool) -> void:
	if axis < 0 or axis > 2 or target == null or (target_is_ship() and axis != 0):
		return
	var bit := 1 << axis
	if target_is_ship():
		_sym_ship = (_sym_ship | bit) if on else (_sym_ship & ~bit)
	else:
		_sym_station = (_sym_station | bit) if on else (_sym_station & ~bit)


## x4 on the current target: every edit is repeated in quarter turns about the vertical axis where the x and z planes cross.
func radial() -> bool:
	if target == null:
		return false
	return _radial_ship if target_is_ship() else _radial_station


func set_radial(on: bool) -> void:
	if target == null:
		return
	if target_is_ship():
		_radial_ship = on
	else:
		_radial_station = on
	_edit_serial += 1


func toggle_radial() -> void:
	set_radial(not radial())
	_update_plane_views()
	_say("x4 on: quarter turns about the upright axis" if radial() else "x4 off", true)


## Everything that decides the images of an edit, for the keys of cached previews.
func _sym_key() -> int:
	return mirror_axes() | (8 if radial() else 0)


## M / comma / period: switches the plane normal to `axis` and says what is on now.
func toggle_mirror_axis(axis: int) -> void:
	if target_is_ship() and axis != 0:
		_say(InputSetup.expand("The ship mirrors left-right only ({build_mirror})"), false)
		return
	set_mirror_axis(axis, (mirror_axes() & (1 << axis)) == 0)
	_update_plane_views()
	if target_is_ship():
		_say("Mirror on" if mirror else "Mirror off", true)
		return
	var names: Array[String] = []
	for a in 3:
		if (mirror_axes() & (1 << a)) != 0:
			names.append(AXIS_NAME[a])
	_say("Mirror: " + ", ".join(names) if not names.is_empty() else "Mirror off", true)


## Shift + mirror key: the plane goes to the ghost's cell, on the same cell to that cell's face nearest the CORE, then
## back to the CORE. Moving a plane switches it on.
func move_mirror_plane(axis: int) -> void:
	if target == null or axis < 0 or axis > 2:
		return
	if target_is_ship() and axis != 0:
		_say(InputSetup.expand("The ship mirrors left-right only ({build_mirror})"), false)
		return
	var vs := target.voxel_size
	var home: float = _find_planes(target)[axis]
	var now := _plane_metres(target, axis)
	var centre: float = BuildCursor.cell_to_metres(target, ghost_cell())[axis]
	var face := centre + (0.5 if home > centre else -0.5) * vs
	var to := centre
	var where := "at this cell"
	if absf(now - centre) < 0.01 * vs:
		to = face
		where = "at its face"
	elif absf(now - face) < 0.01 * vs:
		to = home
		where = "back at the core"
	if target_is_ship():
		_mirror_plane = to
	else:
		_station_planes[axis] = to
	_edit_serial += 1  # every cached preview depends on the plane
	set_mirror_axis(axis, true)
	_update_plane_views()
	_say("Mirror %s %s" % [AXIS_NAME[axis], where], true)


## Body-local metres of the plane normal to `axis` for `body` (the ship has only x).
func _plane_metres(body: VoxelBody, axis: int) -> float:
	if body == player:
		return _mirror_plane if axis == 0 else (_ship_axis_z if axis == 2 else body.origin_offset[axis])
	var id := body.get_instance_id()
	if id != _station_planes_id:
		_station_planes = _find_planes(body)
		_station_planes_id = id
	return _station_planes[axis]


## Per axis `2 * plane - 1` in cells of `body`'s grid now: the mirror image of cell coordinate `v` is `pivots[axis] - v`.
func _pivots(body: VoxelBody) -> Vector3:
	var out := Vector3.ZERO
	for a in 3:
		out[a] = 2.0 * (_plane_metres(body, a) - body.origin_offset[a]) / body.voxel_size - 1.0
	# A quarter turn maps cells onto cells only when the axis goes through a cell's centre or corner: with x4 on, a z plane
	# that does not fit moves half a cell.
	if (_radial_ship if body == player else _radial_station) and posmod(roundi(out.x - out.z), 2) == 1:
		out.z += 1.0
	return out


## `mask`: bits 0..2 mirror on x, y, z, bits 3..4 the quarter turns about the upright axis made after that.
static func _flip(c: Vector3i, mask: int, piv: Vector3) -> Vector3i:
	var out := c
	for a in 3:
		if (mask & (1 << a)) != 0:
			out[a] = roundi(piv[a] - float(c[a]))
	for q in mask >> 3:
		out = Vector3i(roundi((piv.x - piv.z) * 0.5) + out.z, out.y, roundi((piv.x + piv.z) * 0.5) - out.x)
	return out


## The orientation of the image `mask` of something that stands in orientation `rot`.
static func image_rot(rot: int, mask: int) -> int:
	return Modules.yaw_turn(Modules.mirrored(rot, mask & 7), mask >> 3)


## Mirror partner of a cell across the plane normal to `axis` (the same cell when it lies on the plane).
func mirror_cell(c: Vector3i, axis := 0) -> Vector3i:
	var body: VoxelBody = target if target != null else player
	return _flip(c, 1 << axis, _pivots(body))


func mirror_active() -> bool:
	return _sym_key() != 0


## The image masks in use (see `_flip`): every non-empty subset of the planes and, with x4, each of those turned. Two that
## give the same image appear once.
func _sym_masks() -> Array[int]:
	var out: Array[int] = []
	var act := mirror_axes()
	var probe := Vector3i(1, 2, 3)
	var seen := {probe: true}
	for t in (4 if radial() else 1):
		for m in 8:
			if (m & act) != m:
				continue
			var mask := m | (t << 3)
			var image := _flip(probe, mask, Vector3.ZERO)
			if not seen.has(image):
				seen[image] = true
				out.append(mask)
	return out


## The mirror images of cell `c`, without `c` itself and without doubles (a cell on a plane is its own partner).
func _sym_images(c: Vector3i) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var masks := _sym_masks()
	if masks.is_empty():
		return out
	var piv := _pivots(target)
	var seen := {c: true}
	for m in masks:
		var p := _flip(c, m, piv)
		if not seen.has(p):
			seen[p] = true
			out.append(p)
	return out


## The inclusive box [a, b] and its images as [min, max, flip mask] each, the box itself first (mask 0). Doubles are left out.
func _sym_boxes(a: Vector3i, b: Vector3i) -> Array[Array]:
	var mn := a.min(b)
	var mx := a.max(b)
	var out: Array[Array] = [[mn, mx, 0]]
	var masks := _sym_masks()
	if masks.is_empty():
		return out
	var piv := _pivots(target)
	var seen := {[mn, mx]: true}
	for m in masks:
		var pa := _flip(mn, m, piv)
		var pb := _flip(mx, m, piv)
		var key: Array = [pa.min(pb), pa.max(pb)]
		if not seen.has(key):
			seen[key] = true
			out.append([key[0], key[1], m])
	return out


## "(mirroring costs double)" and so on, for a refusal that mentions the copies.
static func _copies_note(n: int) -> String:
	if n <= 1:
		return ""
	return " (mirroring costs double)" if n == 2 else " (mirroring costs x%d)" % n


## Reason a block cannot go into cell `c` as far as the cell itself is concerned ("" = fine).
func check_cell(c: Vector3i, id: int) -> String:
	if target == null or station == null:
		return "No target"
	if not Economy.buildable(id):
		return "Not buildable"
	if is_locked(id):
		return lock_text(id)
	if target.grid.get_at(c.x, c.y, c.z) != 0:
		return "Occupied"
	if not target.can_place(c):
		return "Not connected"
	if cell_blocked(target, c):
		return "Blocked"
	return ""


## Reason `n` blocks of kind `id` cannot be paid or would exceed the ship class limits. `cells_each` is the
## number of grid cells one of them takes (a module); `at` are the cells they would fill (length check).
func check_budget(id: int, n: int, cells_each := 1, at: Array[Vector3i] = []) -> String:
	return _budget(cost_for(id, n), n * cells_each, n > 1, at, null, _budget_ids(id, at.size() if not at.is_empty() else n * cells_each, cells_each))


## The ids of `n` cells filled with `id`, one module after the other (the order of `_module_cells`).
func _budget_ids(id: int, n: int, cells_each: int) -> PackedByteArray:
	var fids := PackedByteArray(Modules.footprint_ids(id))
	var out := PackedByteArray()
	out.resize(n)
	for i in n:
		out[i] = fids[i % cells_each] if fids.size() == cells_each else id
	return out


## Price of `n` of block `id`: a module whose kit is in storage costs one kit each instead of materials
## (kits first, the rest in materials).
func cost_for(id: int, n: int) -> Dictionary:
	var kit := Economy.kit_item(id)
	if kit == "" or station == null:
		return scaled(Economy.cost_of(id), n)
	var k := mini(n, floori(purse().amount(kit) + 0.0001))
	if k <= 0:
		return scaled(Economy.cost_of(id), n)
	var out := scaled(Economy.cost_of(id), n - k) if n > k else {}
	out[kit] = float(k)
	return out


## Reason a purchase of `cost` that adds `cells` cells (the cells `at`, when given) cannot go through ("" = fine).
## `ids` are the blocks going into them, for the hardpoint caps; every path that adds blocks hands them in.
func _budget(cost: Dictionary, cells: int, _doubled := false, at: Array[Vector3i] = [], pur: BuildPurse = null,
		ids := PackedByteArray()) -> String:
	if target_is_ship():
		var more := cells
		for c in at:
			if player.design != null and player.design.get_at(c.x, c.y, c.z) != 0 and player.grid.get_at(c.x, c.y, c.z) == 0:
				more -= 1   # patches a hole: counted already
		if more > 0 and ship_blocks_free() < more:
			return too_big_text()
		var lim := ship_length_limit()
		if lim > 0.0 and not at.is_empty():
			var after := ship_extent_m(at)
			# Growing past the limit is refused; a placement inside the current extent never is (the 18 m
			# starter is longer than a fighter).
			if after > lim + 0.001 and after > _length_had() + 0.001:
				return too_big_text()
		var mounts := _hardpoint_why(at, ids)
		if mounts != "":
			return mounts
	return (pur if pur != null else purse()).short_of(cost)


## The grid the player's ship is meant to be: the design (blocks damage took included) while it fits the hull's.
func ship_plan() -> VoxelGrid:
	var g := player.grid
	if player.design != null and player.design.cells.size() == g.cells.size():
		return player.design
	return g


## Hardpoint caps of the ship's class (docs/design-items.md 3.1) for adding `ids` (at `at`, when given). Creative is free.
func _hardpoint_why(at: Array[Vector3i], ids: PackedByteArray) -> String:
	if state == null or state.creative or not target_is_ship():
		return ""
	var new_counts := {}
	for id in ids:
		if DesignSheet.is_hardpoint(id):
			new_counts[id] = (new_counts.get(id, 0) as int) + 1
	if new_counts.is_empty():
		return ""
	var plan := ship_plan()
	var have_counts := {}
	for id in Blocks.NAME.size():
		if DesignSheet.is_hardpoint(id):
			have_counts[id] = plan.count_of(id)
	var have := DesignSheet.hardpoints(have_counts)
	var added := DesignSheet.hardpoints(new_counts)
	# A cell damage took is counted already: what goes back into it is not added twice.
	var more := ids.size()
	var back := {}
	for i in at.size():
		var c := at[i]
		if player.design != null and player.design.get_at(c.x, c.y, c.z) != 0 and player.grid.get_at(c.x, c.y, c.z) == 0:
			var was := player.design.get_at(c.x, c.y, c.z)
			back[was] = (back.get(was, 0) as int) + 1
			more -= 1
	if not back.is_empty():
		var restored := DesignSheet.hardpoints(back)
		for kind in ShipClasses.HARDPOINTS:
			added[kind] = (added[kind] as int) - (restored[kind] as int)
	return ShipClasses.hardpoint_refusal(ship_extent_m(at), ship_blocks_used() + maxi(more, 0), have, added, size_level(), size_level() - station.shipyard_level)


static func scaled(cost: Dictionary, n: int) -> Dictionary:
	var out: Dictionary = {}
	for item: String in cost:
		out[item] = (cost[item] as float) * float(n)
	return out


## True when another physics body occupies the cell box (shape query, needs a physics frame).
static func cell_blocked(body: VoxelBody, c: Vector3i) -> bool:
	return box_blocked(body, c, c)


## Same for the inclusive cell box [mn, mx]: one query on the whole box.
static func box_blocked(body: VoxelBody, mn: Vector3i, mx: Vector3i) -> bool:
	if not body.is_inside_tree():
		return false
	var span := Vector3(mx - mn + Vector3i.ONE)
	var shape := BoxShape3D.new()
	shape.size = span * body.voxel_size - Vector3.ONE * body.voxel_size * 0.1
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = shape
	q.transform = Transform3D(body.global_transform.basis, body.cell_center_world(mn) + body.global_transform.basis * ((span - Vector3.ONE) * 0.5 * body.voxel_size))
	q.exclude = [body.get_rid()]
	q.collide_with_areas = false
	return not body.get_world_3d().direct_space_state.intersect_shape(q, 1).is_empty()


## Voxel ray walk in `body`'s grid. Returns {} or {hit, place, normal}: the first filled cell, the
## empty cell in front of the face that was hit and that face's normal (body-local grid axes).
static func pick(body: VoxelBody, from: Vector3, dir: Vector3, max_dist: float) -> Dictionary:
	var g := body.grid
	var vs := body.voxel_size
	var o := (body.to_local(from) - body.origin_offset) / vs
	var d := (body.global_transform.basis.inverse() * dir).normalized()
	var dim := Vector3(g.sx, g.sy, g.sz)
	var t0 := 0.0
	var t1 := max_dist / vs
	var entry := Vector3i.ZERO
	for a in 3:
		if absf(d[a]) < 1e-9:
			if o[a] < 0.0 or o[a] >= dim[a]:
				return {}
			continue
		var ta := (0.0 - o[a]) / d[a]
		var tb := (dim[a] - o[a]) / d[a]
		var enter := minf(ta, tb)
		t1 = minf(t1, maxf(ta, tb))
		if enter > t0:
			t0 = enter
			entry = Vector3i.ZERO
			entry[a] = -1 if d[a] > 0.0 else 1
	if t0 > t1:
		return {}
	var p := o + d * (t0 + 1e-4)
	var cell := Vector3i(clampi(floori(p.x), 0, g.sx - 1), clampi(floori(p.y), 0, g.sy - 1), clampi(floori(p.z), 0, g.sz - 1))
	var step := Vector3i.ZERO
	var tmax := Vector3(INF, INF, INF)
	var tdelta := Vector3(INF, INF, INF)
	for a in 3:
		if d[a] > 1e-9:
			step[a] = 1
			tmax[a] = (float(cell[a] + 1) - o[a]) / d[a]
			tdelta[a] = 1.0 / d[a]
		elif d[a] < -1e-9:
			step[a] = -1
			tmax[a] = (float(cell[a]) - o[a]) / d[a]
			tdelta[a] = -1.0 / d[a]
	var normal := entry
	var guard := g.sx + g.sy + g.sz + 4
	while guard > 0:
		guard -= 1
		if g.get_at(cell.x, cell.y, cell.z) != 0:
			if normal == Vector3i.ZERO:
				return {}
			return {"hit": cell, "place": cell + normal, "normal": normal}
		var ax := 0
		if tmax.y < tmax.x:
			ax = 1
		if tmax.z < tmax[ax]:
			ax = 2
		if tmax[ax] > t1:
			break
		cell[ax] += step[ax]
		tmax[ax] += tdelta[ax]
		normal = Vector3i.ZERO
		normal[ax] = -step[ax]
		if not g.inside(cell.x, cell.y, cell.z):
			break
	return {}


# --- editing -----------------------------------------------------------------------------

## Places the selected block at `c` (and its mirror images when mirroring).
## Returns the number of blocks placed; the reason is in `message` when it is 0.
func place_at(c: Vector3i) -> int:
	var id := selected_block()
	if is_unit(id):
		return place_module(c, id, module_rot(place_normal))
	if piece_size() > 1:
		return _commit_pieces(_piece_plan(c, place_normal))
	var why := check_cell(c, id)
	if why != "":
		_say(why, false)
		return 0
	var at: Array[Vector3i] = [c]
	for m in _sym_images(c):
		if check_cell(m, id) == "":
			at.append(m)
	why = check_budget(id, at.size(), 1, at)
	if why != "":
		_say(why + _copies_note(at.size()), false)
		return 0
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	ids.resize(at.size())
	rots.resize(at.size())
	paints.resize(at.size())
	ids.fill(id)
	paints.fill(_paint() if _paint() > 0 and Blocks.PAINTABLE[id] else 0)
	var r := _submit_place(at, ids, rots, paints)
	if not r.ok:
		_say(r.reason, false)
		return 0
	var placed := r.data["placed"] as int
	if placed > 0:
		_say("%s built" % block_label(id) if placed == 1 else "%dx %s built" % [placed, block_label(id)], true)
	return placed


## " pieces of 4x4x4" after a size that counts pieces.
func _pieces_text() -> String:
	var n := piece_size()
	return " pieces of %dx%dx%d" % [n, n, n] if n > 1 else ""


## The sized block on the reference cell `c`: it grows from the piece `piece_low` puts there.
func _sized_box(c: Vector3i, normal: Vector3i) -> Array[Vector3i]:
	return stepper.size_box_from(piece_low(c, normal), normal, piece_size())


func _piece_plan(c: Vector3i, normal: Vector3i) -> BuildPlan:
	var low := piece_low(c, normal)
	var n := piece_size()
	return _cached_plan(["piece", low], BuildPlan.piece.bind(self, low, n, selected_block()))


## Builds a plan of whole pieces as one command and says how many went in. Returns the blocks placed.
func _commit_pieces(plan: BuildPlan) -> int:
	if plan.refusal() != "":
		_say(plan.refusal(), false)
		return 0
	var r := _submit_place(plan.cells, plan.ids, plan.rots, plan.paints)
	if not r.ok:
		_say(r.reason, false)
		return 0
	var placed := r.data["placed"] as int
	if placed > 0 and plan.pieces.is_empty():
		_say("%dx %s built" % [placed, block_label(plan.id)], true)  # only single blocks of a mirror image went in
	elif placed > 0:
		var n := plan.pieces[0].w
		var what := "%s %dx%dx%d built" % [block_label(plan.id), n, n, n]
		_say(what if plan.pieces.size() == 1 else "%dx %s" % [plan.pieces.size(), what], true)
	return placed


## Removes the block at `c` (and its mirror images), refunding the cost. Returns blocks removed. A large piece goes whole,
## `one` (Shift) cuts the single block out of it.
func remove_at(c: Vector3i, one := false) -> int:
	if target == null or station == null:
		return 0
	var id := target.grid.get_at(c.x, c.y, c.z)
	if id == 0:
		return 0
	return _remove_planned(_removal_of(c, id != Blocks.CORE and _is_module_cell(c, id), one))


## What removing the block at `c` takes: {"cells": Array[Vector3i], "id": the block named in the message, "why": refusal}.
## With `unit` the cell stands for its whole module; mirror images go along where that splits nothing. A cell of a large
## piece stands for all that is left of it unless `one`; "piece" in the answer is then its size (else 1).
func _removal_of(c: Vector3i, unit: bool, one := false) -> Dictionary:
	var g := target.grid
	var id := g.get_at(c.x, c.y, c.z)
	var out := {"cells": [] as Array[Vector3i], "id": id, "why": "", "piece": 1}
	if id == 0:
		return out
	if id == Blocks.CORE:
		out["why"] = "The core stays"
		return out
	var a := Modules.find_anchor(g, c) if unit else Modules.NONE
	var cells: Array[Vector3i] = []
	var large := not one and not unit and Pieces.code_at(g, c) != 0
	if large:
		out["piece"] = Pieces.size_of(Pieces.code_at(g, c))
		cells = Pieces.cells(g, c)
	elif a == Modules.NONE:
		cells.append(c)
	else:
		out["id"] = g.get_at(a.x, a.y, a.z)
		cells = Modules.module_cells(g, a)
	if target.would_disconnect_cells(cells) if unit or large else target.would_disconnect(c):
		out["why"] = "That would split the structure"
		return out
	var both := cells.duplicate()
	if not unit:
		var held := {}
		for cc in cells:
			held[cc] = true
		var images := _mirrored_pieces(c) if large else ([] as Array[Vector3i])
		for cc in cells:
			images.append_array(_sym_images(cc))
		for partner in images:
			if not held.has(partner) and g.get_at(partner.x, partner.y, partner.z) == id:
				held[partner] = true
				both.append(partner)
	elif a != Modules.NONE:
		var taken := {}
		for cc in cells:
			taken[cc] = true
		for pa in _sym_images(a):
			if g.get_at(pa.x, pa.y, pa.z) != (out["id"] as int) or Modules.find_anchor(g, pa) != pa:
				continue
			var pcells := Modules.module_cells(g, pa)
			var overlap := false
			for pc in pcells:
				if taken.has(pc):
					overlap = true
					break
			if overlap:
				continue
			for pc in pcells:
				taken[pc] = true
			both.append_array(pcells)
	if both.size() > cells.size() and not target.would_disconnect_cells(both):
		cells = both
	out["cells"] = cells
	return out


## The blocks of the pieces that lie wholly inside a mirror image of the cube of the piece at `c`: they mirror it, so a
## damaged piece still takes its whole counterpart. A piece that only reaches into the image loses the mirrored blocks alone.
func _mirrored_pieces(c: Vector3i) -> Array[Vector3i]:
	var g := target.grid
	var n := Pieces.size_of(Pieces.code_at(g, c))
	var low := Pieces.low_of(g, c)
	var piv := _pivots(target)
	var out: Array[Vector3i] = []
	for m in _sym_masks():
		var a := _flip(low, m, piv)
		var b := _flip(low + Vector3i.ONE * (n - 1), m, piv)
		var mn := a.min(b)
		var mx := a.max(b)
		for q in Pieces.cube(mn, n):
			var code := Pieces.code_at(g, q)
			var at := q - Pieces.offset_of(code)
			if code != 0 and at.min(mn) == mn and (at + Vector3i.ONE * (Pieces.size_of(code) - 1)).max(mx) == mx:
				out.append(q)
	return out


func _remove_planned(plan: Dictionary) -> int:
	if (plan["why"] as String) != "":
		_say(plan["why"] as String, false)
		return 0
	var r := _submit_remove(plan["cells"] as Array[Vector3i])
	if not r.ok:
		_say(r.reason, false)
		return 0
	var n := plan.get("piece", 1) as int
	var size := " %dx%dx%d" % [n, n, n] if n > 1 else ""
	_say("%s%s removed" % [block_label(plan["id"] as int), size], true)
	return r.data["removed"] as int


## Raises the shipyard one level (only while editing the ship). True if it was paid and raised.
## Why the upgrade is not to be had and what to do about it: the dock counts from where build mode was opened.
func _upgrade_from_afar() -> String:
	if station.in_dock_range(player):
		return "Leave build mode ({build_toggle}) and open it again: the station counts from where it was opened"
	return "Leave build mode ({build_toggle}) and fly within %d m of the home station to upgrade: you are %d m away" % [
			roundi(station.dock_range(player)), roundi(player.centre_world().distance_to(station.com_world()))]


## Why the yard cannot be raised from here ("" = it can): it stands at the home station.
func upgrade_refusal() -> String:
	return "The yard is at home: upgrade it there" if site != station else ""


func upgrade_shipyard() -> bool:
	if upgrade_refusal() != "":
		_say(upgrade_refusal(), false)
		return false
	if not station.has_shipyard():
		_say("No shipyard to upgrade", false)
		return false
	if active and not _at_dock:
		_say(InputSetup.expand(_upgrade_from_afar()), false)
		return false
	var lv := station.shipyard_level
	if lv >= Economy.SHIPYARD_MAX_LEVEL:
		_say("Shipyard is at max level", false)
		return false
	var cost := Economy.shipyard_upgrade_cost(lv)
	if state == null:   # without a campaign there is nowhere to keep part deliveries: all or nothing
		if not station.can_afford(cost):
			for item: String in Economy.ITEMS:
				if cost.has(item) and station.amount(item) < (cost[item] as float) - 0.0001:
					_say("Shipyard upgrade: not enough %s" % (Economy.ITEM_NAME[item] as String), false)
					break
			return false
		station.pay(cost)
		station.shipyard_level = lv + 1
	else:
		var goods := YardJobs.level_goods(state)
		var given := 0.0
		for item: String in cost:
			given += YardJobs.give(station, goods, item, INF)
		if station.shipyard_level == lv:
			_say("Shipyard level %d needs %s more" % [lv + 1, Economy.cost_text(YardJobs.level_left(lv, goods))], given > 0.0)
			return false
	var opened: Array[String] = []
	for id: int in Economy.SHIP_PALETTE:
		if Economy.SHIP_UNLOCK.get(id, 1) as int == lv + 1:
			opened.append(block_label(id))
	var txt := "Shipyard level %d" % (lv + 1)
	if not opened.is_empty():
		txt += ": " + ", ".join(opened) + " unlocked"
	_say(txt, true)
	edited.emit("upgrade", player.global_position, 0)
	return true


## One line for logs and real-input checks.
func status() -> String:
	if station == null or player == null:
		return "unset"
	return "active=%s target=%s sel=%s mirror=%s lvl=%d station=%d ship=%d steel=%.1f crystal=%.1f parts=%.1f msg='%s'" % [
		active, "none" if target == null else ("ship" if target_is_ship() else "station"), block_label(selected_block()) if target != null else "-",
		mirror, station.shipyard_level, station.grid.count, player.grid.count,
		station.amount(Economy.STEEL), station.amount(Economy.CRYSTAL), station.amount(Economy.PARTS), message]


func select(idx: int) -> void:
	var n := palette().size()
	if idx >= 0 and idx < n:
		palette_idx = idx
		_sync_group()


## Number keys 1-9: the n-th entry (0-based) of the current palette group.
func select_in_group(i: int) -> void:
	var ids := _group_ids(group_idx)
	if i >= 0 and i < ids.size():
		select(_group_start(group_idx) + i)


func cycle(step: int) -> void:
	var n := palette().size()
	palette_idx = posmod(palette_idx + step, n)
	_sync_group()


## Key 0: the next palette group, selecting its first entry.
func next_group() -> void:
	var gs := groups()
	group_idx = posmod(group_idx + 1, gs.size())
	palette_idx = _group_start(group_idx)
	_say("%s" % (gs[group_idx]["name"] as String), true)


func _group_ids(gi: int) -> Array:
	var gs := groups()
	if gi < 0 or gi >= gs.size():
		return []
	return gs[gi]["ids"] as Array


func _group_start(gi: int) -> int:
	var n := 0
	for k in gi:
		n += _group_ids(k).size()
	return n


func _sync_group() -> void:
	var left := palette_idx
	var gs := groups()
	for k in gs.size():
		var sz := _group_ids(k).size()
		if left < sz:
			group_idx = k
			return
		left -= sz


func toggle_mirror() -> void:
	toggle_mirror_axis(0)


## Switches between station and ship. The ship can always be edited, the station only within its dock range.
func switch_target() -> void:
	if not target_is_ship():
		if player.alive:
			set_target(player)
	elif station_in_reach():
		set_target(site)
	else:
		_say("The station is out of range" if site.is_alive() and not _site_lost() else "The station is lost", false)


## Rule 10: the body that is not edited must not block the view. While the station is edited the own ship is a faint
## ghost, and at the station the other way round. Only the looks: both stay solid and can be shot. Picking sees the target only.
func _fade_others() -> void:
	var st := _site if is_instance_valid(_site) else station
	_fade(player, target != null and target != player)
	_fade(st, target != null and target == player and station_in_reach())


static func _fade(body: VoxelBody, on: bool) -> void:
	if not is_instance_valid(body):
		return
	for g: Node in body.find_children("*", "GeometryInstance3D", true, false):
		(g as GeometryInstance3D).transparency = SHIP_GHOST if on else 0.0


func set_target(body: VoxelBody) -> void:
	_watch_target(false)
	target = body
	_watch_target(true)
	_fade_others()
	palette_idx = clampi(palette_idx, 0, palette().size() - 1)
	_sync_group()
	pick_info = {}
	_mount_sel = Modules.NONE
	_drag = 0
	_box_kind = 0
	# A locked or stepped position is local to one body.
	stepper.leave()
	stepper.locks = 0
	_last_spot = Vector3.INF
	_free_spot = Vector3.INF
	_rmb_spot = Vector3.INF
	_shown_plan = null
	_preview_key = []
	_removal_key = []
	if is_instance_valid(cam) and active:
		cam.orbit_begin(body)


## Q/E held: the body rolls about its long axis in the view, as the ship does in flight. While they turn a piece (a module,
## decor, a pasted copy) that comes first and Shift+Q/E rolls.
func _roll_view(delta: float) -> void:
	var dir := Input.get_axis("build_rotate_left", "build_rotate_right")
	if dir == 0.0 or input_locked or UiModal.typing(self) or UiModal.is_open() or (turns_piece() and not Input.is_key_pressed(KEY_SHIFT)):
		_roll_side = 0
		return
	if _roll_side == 0:
		_roll_side = 1 if cam.orbit_from_behind() else -1
	cam.orbit_turn(dir * ROLL_SPEED * delta, _roll_side > 0)


## True while Q/E turn what is about to be placed.
func turns_piece() -> bool:
	return tool == Tool.PASTE or (tool == Tool.PLACE and is_unit(selected_block()))


## Edits emit `cells_edited`, destroyed blocks `voxels_changed`: either makes the previews stale.
func _watch_target(on: bool) -> void:
	if not is_instance_valid(target):
		return
	for changed: Signal in [target.cells_edited, target.voxels_changed]:
		if on and not changed.is_connected(_on_target_edited):
			changed.connect(_on_target_edited)
		elif not on and changed.is_connected(_on_target_edited):
			changed.disconnect(_on_target_edited)


# --- enter and leave -----------------------------------------------------------------------

func enter() -> bool:
	if active:
		return false
	var why := refusal()
	if why != "":
		if is_instance_valid(hud):
			hud.show_warning(why, 2.0)
		return false
	_site = _find_site()
	# Only an outpost can be lost under him: with the home station gone the hold pays and he builds on.
	_site_id = _site.get_instance_id() if is_instance_valid(_site) and _site != station else 0
	_at_dock = station_in_reach()
	_resting = false
	_alarm_wait = 0.0
	_note_health()
	active = true
	if is_instance_valid(ctrl):
		_prev_ctrl_mode = ctrl.process_mode
		ctrl.process_mode = Node.PROCESS_MODE_DISABLED
	if is_instance_valid(hud):
		hud.build_mode = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	cursor = get_viewport().get_mouse_position()
	_rmb_down = false
	_mmb_down = false
	_ensure_ghosts()
	set_target((_site if _at_dock else player) as VoxelBody)
	_say("Build mode", true)
	_offer_turret()
	entered.emit()
	return true


## The first thing to build is one he sees working: while the goal asks for it, the turret is in hand.
func _offer_turret() -> void:
	if state == null or state.creative or state.goal_step != Goals.TURRET_STEP or target != station:
		return
	select(palette().find(Blocks.TURRET))
	_say("Turret in hand: click a face of your station. It fires at pirates by itself", true)
	message_t = TURRET_HINT_S


func leave() -> void:
	if not active:
		return
	active = false
	_drag = 0
	_box_kind = 0
	stepper.leave()
	if tool != Tool.PLACE:
		tool = Tool.PLACE
		tool_changed.emit(tool)
	input_locked = false
	if _ghost != null:
		_ghost.hide_all()
	placer.stop()
	_rmb_down = false
	_mmb_down = false
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	if is_instance_valid(ctrl):
		ctrl.process_mode = _prev_ctrl_mode
	if is_instance_valid(player):
		player.cmd_brake = false
	if is_instance_valid(hud):
		hud.build_mode = false
	if is_instance_valid(cam):
		cam.orbit_end()
	for pv in _plane_views:
		pv.visible = false
	_watch_target(false)
	target = null
	_fade_others()
	_site = null
	_site_id = 0
	left.emit()


func _exit_tree() -> void:
	if active:
		leave()


# --- per frame -------------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if not active or not is_instance_valid(player):
		return
	# The ship brakes to rest, then holds still and stays quiet while building, also when hit.
	player.cmd_thrust = Vector3.ZERO
	player.cmd_boost = false
	player.cmd_brake = true
	player.cmd_fire = false
	player.cmd_fire_secondary = false
	if _resting or player.speed() < 0.4:
		_resting = true
		player.linear_velocity = Vector3.ZERO
		player.angular_velocity = Vector3.ZERO
	_watch_damage(delta)


## What `_watch_damage` compares with.
func _note_health() -> void:
	_hp_lost = player.hp_lost
	var sh := player.shield
	_shield = sh.value if sh != null else 0.0
	_shield_cap = sh.capacity if sh != null else 0.0


## Rule 5: the hull or the shield lost something that no edit explains (an edit changes the shield's capacity).
func _watch_damage(delta: float) -> void:
	_alarm_wait = maxf(_alarm_wait - delta, 0.0)
	var sh := player.shield
	var hit := player.hp_lost > _hp_lost or (sh != null and sh.capacity == _shield_cap and sh.value < _shield)
	_note_health()
	if not hit or not is_instance_valid(hud):
		return
	hud.show_warning(InputSetup.expand("Under attack, {build_toggle}: fly"), 2.5)
	if _alarm_wait <= 0.0:
		_alarm_wait = ALARM_GAP
		hud.beep()


func _process(delta: float) -> void:
	if message_t > 0.0:
		message_t -= delta
	if not active:
		return
	if not is_instance_valid(station) or not is_instance_valid(player) or not player.alive or _site_lost():
		leave()
		return
	_fade_others()   # damage and edits rebuild meshes
	if not is_instance_valid(target) or not is_instance_valid(cam):
		return
	_pan(delta)
	_roll_view(delta)
	if placer.active:
		placer.follow(delta)
		return
	_update_pick()
	_box_update()
	_update_ghosts()
	_update_plane_views()
	_update_drag(delta)


func _pan(delta: float) -> void:
	if input_locked or UiModal.typing(self):
		return
	var dir := Vector3(
		Input.get_axis("strafe_left", "strafe_right"),
		Input.get_axis("thrust_down", "thrust_up"),
		Input.get_axis("thrust_forward", "thrust_back"))
	if dir != Vector3.ZERO:
		cam.orbit_pan(dir, cam.orbit_dist * PAN_SPEED * delta)


func _update_pick() -> void:
	ghost_good = false
	ghost_reason = ""
	ghost_partial = false
	_shown_plan = null
	if (_rmb_down or _mmb_down) and not stepper.stepped:
		pick_info = {}  # orbiting or panning: no hover
		return
	pick_info = _ghost_pick()
	if pick_info.is_empty():
		return
	place_normal = pick_info["normal"]
	if tool != Tool.PLACE:
		return
	if _shape() != Shape.ONE:
		_shown_plan = _place_plan()
		_explain(_shown_plan)
		return
	var id := selected_block()
	var c: Vector3i = pick_info["place"]
	if is_unit(id):
		var rot := module_rot(place_normal)
		ghost_reason = check_module_space(c, id, rot)
		if ghost_reason == "":
			var at := _module_cells(c, id, rot)
			var n := 1
			for pl in _mirror_plans(c, id, rot):
				n += 1
				at.append_array(_module_cells(pl["anchor"] as Vector3i, id, pl["rot"] as int))
			ghost_reason = check_budget(id, n, Modules.footprint_ids(id).size(), at)
		return
	if piece_size() > 1:
		_shown_plan = _piece_plan(c, place_normal)
		_explain(_shown_plan)
		return
	ghost_reason = check_cell(c, id)
	if ghost_reason == "":
		var at: Array[Vector3i] = [c]
		for m in _sym_images(c):
			if check_cell(m, id) == "":
				at.append(m)
		ghost_reason = check_budget(id, at.size(), 1, at)


## An edit can grow the grid and shift every cell index: re-pick at once so `pick_info` never holds
## stale coordinates until the next frame.
func _on_target_edited() -> void:
	_edit_serial += 1
	if active and (stepper.stepped or not (_rmb_down or _mmb_down)):
		pick_info = _ghost_pick()


## What the ghost stands on: {hit, place, normal} of the face under the cursor, or, marked "aimed", the cell the keys or
## the axis locks chose ("hit" is then the cell behind it).
func _ghost_pick() -> Dictionary:
	if target == null:
		return {}
	if stepper.stepped:
		return _aimed(stepper.cell(target), _step_normal)
	var p := pick_at(cursor)
	if tool != Tool.PLACE or stepper.locks == 0 or not is_instance_valid(cam):
		return p
	var free := _locked_mouse_cell()
	if free != Vector3.INF:
		_free_spot = free
	if _free_spot == Vector3.INF:
		return p
	return _aimed(BuildCursor.metres_to_cell(target, _free_spot), (p["normal"] as Vector3i) if not p.is_empty() else place_normal)


static func _aimed(c: Vector3i, normal: Vector3i) -> Dictionary:
	return {"hit": c - normal, "place": c, "normal": normal, "aimed": true}


## Body-local metres of the cell the cursor ray gives with the locked axes held; INF when the ray never gets there.
func _locked_mouse_cell() -> Vector3:
	var ray := BuildCursor.to_grid_ray(target.global_transform, target, cam.project_ray_origin(cursor), cam.project_ray_normal(cursor))
	var r := stepper.mouse_cell(target, ray[0], ray[1])
	return BuildCursor.cell_to_metres(target, r["cell"] as Vector3i) if not r.is_empty() else Vector3.INF


## The cell the ghost shows; with none, the last stepped or edited cell, else the one nearest to the orbit centre.
func ghost_cell() -> Vector3i:
	var p := _ghost_pick()
	if not p.is_empty():
		return p["place"] as Vector3i
	return remembered_cell()


## With nothing under the cursor: the last stepped or edited cell, else the one nearest to the orbit centre.
func remembered_cell() -> Vector3i:
	if _last_spot != Vector3.INF:
		return BuildCursor.metres_to_cell(target, _last_spot)
	if not is_instance_valid(cam):
		return Vector3i.ZERO
	return BuildCursor.clamp_cell(target.grid, BuildCursor.metres_to_cell(target, target.to_local(cam.orbit_centre() + cam.orbit_focus)))


# --- shape and plan of the ghost ------------------------------------------------------------------

## Modules, mounts and props ignore size and face; match face is off while the ghost is stepped or an axis is locked.
func _shape() -> Shape:
	if pick_info.is_empty() or is_unit(selected_block()):
		return Shape.ONE
	if match_face and not pick_info.has("aimed"):
		var hit: Vector3i = pick_info["hit"]
		var front: Vector3i = hit + (pick_info["normal"] as Vector3i)
		if BuildCursor.is_plain(target.grid, hit) and target.grid.get_at(front.x, front.y, front.z) == 0:
			return Shape.FACE
	return Shape.BOX if stepper.size != Vector3i.ONE else Shape.ONE


## Layers a matched face gets: the size on the axis of `normal`.
func _face_depth(normal: Vector3i) -> int:
	var axis := normal.abs().max_axis_index()
	var n := piece_size()
	return mini(stepper.size[axis], BuildCursor.side_limit(axis, normal, n)) * n


## The cached plan of the sized box or the matched face under the ghost.
func _place_plan() -> BuildPlan:
	var id := selected_block()
	var normal: Vector3i = pick_info["normal"]
	if _shape() == Shape.FACE:
		var hit: Vector3i = pick_info["hit"]
		var depth := _face_depth(normal)
		# While the cursor stays on the region of the last face plan (same side, depth, body, no change since), that plan
		# keeps serving: its flood fill is not run again for every cell.
		var of: Array = [normal, depth, _edit_serial, target.get_instance_id(), piece_size(), _raster_at(hit) % piece_size()]
		if of != _face_of or not _preview.region.has(hit):
			_face_of = of
			_face_hit = hit
		return _cached_plan([Shape.FACE, _face_hit, normal, depth], BuildPlan.face.bind(self, _face_hit, normal, depth, id, piece_size()))
	var bb := _sized_box(pick_info["place"] as Vector3i, normal)
	return _cached_plan([Shape.BOX, bb[0], bb[1]], BuildPlan.box.bind(self, bb[0], bb[1], id, piece_size()))


## One plan per (cells, block, edit, target, mirror): `make` runs only when one of them, or the answer to "can the
## storage pay it", changes.
func _cached_plan(what: Array, make: Callable) -> BuildPlan:
	var key: Array = [what, selected_block(), piece_size(), _edit_serial, target.get_instance_id(), _sym_key(), _paint(), station.shipyard_level,
		size_level(), Tuning.g().build_max_cells]
	if key != _preview_key or purse().can_afford(_preview.cost) != _preview.affordable:
		_preview_key = key
		_preview = make.call() as BuildPlan
	return _preview


## The plan's refusal beside the cursor, or (amber) how many cells it leaves out.
func _explain(plan: BuildPlan) -> void:
	ghost_reason = plan.refusal()
	if ghost_reason == "":
		ghost_reason = plan.skipped_text()
		ghost_partial = ghost_reason != ""


## Face of the target under the screen position `pos` ({} when none): the ray goes from the camera
## through that pixel.
func pick_at(pos: Vector2) -> Dictionary:
	if target == null or not is_instance_valid(cam):
		return {}
	return BuildMode.pick(target, cam.project_ray_origin(pos), cam.project_ray_normal(pos), MAX_PICK + cam.orbit_dist)   # a long ship is orbited from far out


## Anchor cell of the mount drawn nearest to `pos`, also behind the hull, (-1, -1, -1) for none within `MOUNT_PICK_PX`.
func mount_near(pos: Vector2) -> Vector3i:
	var best := Vector3i(-1, -1, -1)
	if target == null or not is_instance_valid(cam):
		return best
	var near := MOUNT_PICK_PX
	for m: Dictionary in Fitting.mounts(target):
		var at := target.cell_center_world(m["cell"] as Vector3i)
		if cam.is_position_behind(at):
			continue
		var d := cam.unproject_position(at).distance_to(pos)
		if d < near:
			near = d
			best = m["cell"] as Vector3i
	return best


## World point the wheel zooms towards: the picked block's point nearest to the cursor ray, or the
## ray's crossing of the plane through the orbit centre when the cursor is over empty space.
func zoom_point() -> Vector3:
	var ro := cam.project_ray_origin(cursor)
	var rd := cam.project_ray_normal(cursor)
	var p := pick_at(cursor)
	if not p.is_empty():
		var c := target.cell_center_world(p["hit"] as Vector3i)
		return ro + rd * maxf((c - ro).dot(rd), 0.0)
	var centre := cam.orbit_centre() + cam.orbit_focus
	var fwd := -cam.global_transform.basis.z
	var den := rd.dot(fwd)
	if absf(den) < 1e-4:
		return centre
	return ro + rd * maxf((centre - ro).dot(fwd) / den, 0.0)


## Glides the orbit centre to the block under the cursor. False when there is none.
func focus_cursor() -> bool:
	var p := pick_at(cursor)
	if p.is_empty():
		_say("Nothing under the cursor", false)
		return false
	cam.orbit_focus_on(target.cell_center_world(p["hit"] as Vector3i), FOCUS_DIST * ShipCamera.block_scale(target))
	return true


func _local_of(c: Vector3i) -> Vector3:
	return target.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * target.voxel_size


func _update_drag(delta: float) -> void:
	if _drag == 0:
		return
	_drag_t += delta
	if _drag_t >= DRAG_INTERVAL:
		_drag_stretch()


## Body-local metres of the cell the drag is at now: the cursor ray on the start layer, or the locked ghost.
func _drag_spot() -> Vector3:
	if stepper.locks != 0 and _drag == 1:
		return _locked_mouse_cell()
	var layer := floori((_drag_plane - target.origin_offset[_drag_axis]) / target.voxel_size)
	var r := BuildMode.ray_on_layer(target, cam.project_ray_origin(cursor), cam.project_ray_normal(cursor), _drag_axis, layer)
	return BuildCursor.cell_to_metres(target, r["cell"] as Vector3i) if not r.is_empty() else Vector3.INF


## Places or paints every cell on the line from the last one to the cell under the cursor, in one batch. Only the layer
## where the drag started: no growing towards the camera, no digging through.
func _drag_stretch() -> void:
	# Holding still never repeats.
	var now := cam.global_transform
	var cam_still := (-now.basis.z).angle_to(-_last_cam.basis.z) < deg_to_rad(DRAG_MIN_TURN_DEG) and now.origin.distance_to(_last_cam.origin) < 0.2
	if cam_still and cursor.distance_to(_last_cursor) < DRAG_MIN_CURSOR_PX:
		return
	var spot := _drag_spot()
	if spot == Vector3.INF or spot.distance_to(_drag_ray) < target.voxel_size * 0.5:
		return
	var from := BuildCursor.metres_to_cell(target, _last_local)
	var reach := Vector3i.ONE * BOX_REACH
	var to := BuildCursor.metres_to_cell(target, spot).clamp(from - reach, from + reach)
	_drag_t = 0.0
	_drag_ray = spot
	_last_local = BuildCursor.cell_to_metres(target, to)
	_last_cam = now
	_last_cursor = cursor
	if _drag == 1 and piece_size() > 1:
		_drag_row(from, to)
		return
	var line := _line_cells(from, to)
	_drag_act(_face_joined(from, line) if _drag == 1 else line, _drag)


## A dragged row of large pieces: it steps in whole pieces from the first one and places only the ones with room.
func _drag_row(from: Vector3i, to: Vector3i) -> void:
	var n := piece_size()
	var first := BuildCursor.metres_to_cell(target, _drag_first)
	var at := BuildPieces.index(from, first, n)
	var lows: Array[Vector3i] = []
	for i in _line_cells(at, BuildPieces.index(to, first, n)):
		var steps: Array[Vector3i] = [i]
		# A slanted row that hangs on an edge only gets the corner steps, as the row of single blocks does.
		if _connected(Pieces.cube(first + i * n, n)).count(1) == 0:
			var p := at
			steps.clear()
			for axis in 3:
				p[axis] = i[axis]
				if p != i and p != at:
					steps.append(p)
			steps.append(i)
		for s in steps:
			var low := first + s * n
			if not lows.has(low) and BuildPieces.is_free(target.grid, low, n):
				lows.append(low)
		at = i
	if lows.is_empty():
		return
	var plan := BuildPlan.row(self, lows, n, selected_block())
	if plan.cells.is_empty():
		return  # the row runs beside the body
	if _commit_pieces(plan) == 0:
		_feedback_denied()
	else:
		_last_spot = _last_local


## A placed block needs a face to hold on to. Where a slanted line hangs on an edge only, the corner steps are filled in.
func _face_joined(from: Vector3i, line: Array[Vector3i]) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var prev := from
	for c in line:
		if _connected([c] as Array[Vector3i])[0] == 0:
			var at := prev
			for axis in 3:
				at[axis] = c[axis]
				if at != c and at != prev and not out.has(at):
					out.append(at)
		out.append(c)
		prev = c
	return out


## The cells on the line from `from` (left out) to `to`.
static func _line_cells(from: Vector3i, to: Vector3i) -> Array[Vector3i]:
	var d := to - from
	var n := maxi(absi(d.x), maxi(absi(d.y), absi(d.z)))
	var out: Array[Vector3i] = []
	for i in range(1, n + 1):
		out.append(from + Vector3i((Vector3(d) * (float(i) / float(n))).round()))
	return out


func _drag_act(line: Array[Vector3i], kind: int) -> void:
	var wanted: Array[Vector3i] = []
	for c in line:
		if (target.grid.get_at(c.x, c.y, c.z) == 0) == (kind == 1):
			wanted.append(c)
	if wanted.is_empty():
		return
	var done := 0
	if kind == 3:
		done = paint_cells(wanted)
	else:
		var plan := BuildPlan.line(self, wanted, selected_block())
		if plan.cells.is_empty():
			return  # the line runs beside the body
		if wanted.size() == 1:
			done = place_at(wanted[0])
		else:
			done = _commit_plan(plan)
	if done == 0:
		_feedback_denied()
	else:
		_last_spot = _last_local


## `kind`: 1 place, 3 paint. A module or prop is placed once per click, never dragged out.
func _start_drag(kind: int) -> void:
	if pick_info.is_empty():
		_say("No target under the cursor", false)
		_feedback_denied()
		return
	var n: Vector3i = pick_info["normal"]
	place_normal = n
	var c: Vector3i = pick_info["place"] if kind == 1 else pick_info["hit"]
	_drag_axis = 0 if n.x != 0 else (1 if n.y != 0 else 2)
	_drag_plane = _local_of(c)[_drag_axis]
	_drag = kind
	_drag_t = 0.0
	_last_local = _local_of(c)
	_drag_ray = _drag_spot() if is_instance_valid(cam) else Vector3.INF
	if _drag_ray == Vector3.INF:
		_drag_ray = _last_local
	_last_cam = cam.global_transform
	_last_cursor = cursor
	if kind == 1 and is_unit(selected_block()):
		_drag = 0
	_drag_first = BuildCursor.cell_to_metres(target, piece_low(c, n))
	_act(c, kind)


func _act(c: Vector3i, kind: int, one := false) -> void:
	var done := 0
	var spot := _local_of(c)
	match kind:
		1:
			done = place_at(c)
		2:
			done = remove_at(c, one)
		3:
			var cells: Array[Vector3i] = [c]
			done = paint_cells(cells)
	if done == 0:
		_feedback_denied()
	else:
		_last_spot = spot


# --- aiming with keys (docs/plan-build-step.md) ----------------------------------------------------

func axis_free(axis: int) -> bool:
	return not stepper.is_locked(axis)


## Alt + a step key and the panel's switches: locks or frees one of the body's grid axes at the ghost's cell, or at `spot`
## (body-local metres) for a click on the panel, where the cursor is no longer on the cell meant.
func toggle_axis_lock(axis: int, spot := Vector3.INF) -> void:
	if target == null or axis < 0 or axis > 2:
		return
	var at := ghost_cell() if spot == Vector3.INF else BuildCursor.metres_to_cell(target, spot)
	var locked := stepper.toggle_lock(axis, target, at)
	_free_spot = BuildCursor.cell_to_metres(target, stepper.apply_locks(target, at))
	var note := ", match face paused" if locked and match_face else ""
	_say("%s axis %s%s" % ["XYZ"[axis], "locked" if locked else "free", note], true)


## "3 x 1 x 5", along the body's x, y, z.
func size_text() -> String:
	return "%d x %d x %d" % [stepper.size.x, stepper.size.y, stepper.size.z]


## The size to write beside the cursor: "" when the ghost is one block or ignores the size.
func cursor_size_text() -> String:
	if not active or tool != Tool.PLACE or stepper.size == Vector3i.ONE or is_unit(selected_block()):
		return ""
	return size_text() + _pieces_text()


func toggle_match_face() -> void:
	match_face = not match_face
	var why := face_paused()
	_say("Match face " + ("on" if match_face else "off") + (" (paused: %s)" % why if why != "" else ""), true)


## Why match face, switched on, does nothing right now: the keys or a lock place the ghost, not a face under the cursor.
## "" when it works or is off.
func face_paused() -> String:
	if not match_face:
		return ""
	if stepper.stepped:
		return "ghost stepped"
	return "axis locked" if stepper.locks != 0 else ""


## End: size 1 x 1 x 1, all axes free, match face off, the view upright again.
func reset_aim() -> void:
	stepper.reset()
	match_face = false
	if is_instance_valid(cam):
		cam.orbit_level()
	_say("Size 1 x 1 x 1, all axes free, view upright", true)


func _resize_ghost(axis: int, delta: int) -> void:
	stepper.resize(axis, delta, place_normal, piece_size())
	_say("Size " + size_text() + _pieces_text(), true)


func _step_ghost(dir: Vector3i) -> void:
	if tool != Tool.PLACE:
		_say("The step keys move the Place ghost", false)
		return
	if not stepper.stepped:
		var from := ghost_cell()
		var p := _ghost_pick()
		_step_normal = (p["normal"] as Vector3i) if not p.is_empty() else place_normal
		stepper.start(target, from, cursor)
	var why := stepper.step(target, dir, cursor)
	if why != "":
		_say(why, false)
	else:
		_last_spot = BuildCursor.cell_to_metres(target, stepper.cell(target))
		_follow()
	_update_pick()


## The view follows the stepped ghost when it leaves the inner part of the screen; the distance stays.
func _follow() -> void:
	if not is_instance_valid(cam):
		return
	var at := target.cell_center_world(stepper.cell(target))
	var view := get_viewport().get_visible_rect().size
	if cam.is_position_behind(at) or not Rect2(view * FOLLOW_MARGIN, view * (1.0 - 2.0 * FOLLOW_MARGIN)).has_point(cam.unproject_position(at)):
		cam.orbit_focus_on(at)


## Builds what the Place ghost shows. Returns cells placed; the reason is in `message` when it is 0.
func _place_shown() -> int:
	var c: Vector3i = pick_info["place"]
	var normal: Vector3i = pick_info["normal"]
	var spot := BuildCursor.cell_to_metres(target, c)
	place_normal = normal
	var done := 0
	match _shape():
		Shape.FACE:
			done = _commit_plan(BuildPlan.face(self, pick_info["hit"] as Vector3i, normal, _face_depth(normal), selected_block(), piece_size()))
		Shape.BOX:
			var bb := _sized_box(c, normal)
			done = fill_box(bb[0], bb[1], selected_block())
		_:
			done = place_at(c)
	if done == 0:
		_feedback_denied()
	else:
		_last_spot = spot
	return done


## Enter: builds what the ghost shows and moves the ghost on by its own size (not after a matched face).
func _confirm() -> void:
	pick_info = _ghost_pick()
	if tool == Tool.PASTE:
		_paste_click()
		return
	if tool != Tool.PLACE:
		return
	if pick_info.is_empty():
		_say("No target under the cursor", false)
		_feedback_denied()
		return
	var c: Vector3i = pick_info["place"]
	var spot := BuildCursor.cell_to_metres(target, c)
	var normal: Vector3i = pick_info["normal"]
	var face := _shape() == Shape.FACE
	# A large piece under the mouse may sit off the cursor cell (raster, wall): the ghost goes on from where it was built.
	var shift := piece_low(c, normal) - BuildPieces.centred(c, normal, piece_size())
	if _place_shown() == 0 or face:
		return
	if not stepper.stepped:
		_step_normal = normal
		stepper.start(target, BuildCursor.metres_to_cell(target, spot) + shift, cursor)
	# A module moves on by its footprint, not by the block size it ignores.
	var size := stepper.size
	if is_unit(selected_block()):
		var offs := Modules.footprint(selected_block(), module_rot(_step_normal))
		var mn := Vector3i.ZERO
		var mx := Vector3i.ZERO
		for o in offs:
			mn = mn.min(o)
			mx = mx.max(o)
		stepper.size = mx - mn + Vector3i.ONE
	stepper.advance(target, _step_normal, piece_size())
	stepper.size = size
	_last_spot = BuildCursor.cell_to_metres(target, stepper.cell(target))
	_follow()
	_update_pick()


## Delete: the block at the ghost's cell when the keys or locks chose it, else the one under the cursor.
func _delete_shown(one: bool) -> void:
	var p := _ghost_pick()
	var c := Vector3i.ZERO
	var aim: Vector3i = p.get("place", Vector3i.ZERO)
	if stepper.stepped or (p.has("aimed") and target.grid.get_at(aim.x, aim.y, aim.z) != 0):
		c = aim
	else:
		var under := pick_at(cursor)
		if under.is_empty():
			_say("No target under the cursor", false)
			_feedback_denied()
			return
		c = under["hit"]
	if target.grid.get_at(c.x, c.y, c.z) == 0:
		_say("No block there", false)
		return
	_act(c, 2, one)


# --- feedback --------------------------------------------------------------------------------

## A line of feedback in the middle of the screen.
func say(text: String, good: bool) -> void:
	_say(text, good)


func _say(text: String, good: bool) -> void:
	message = text
	message_good = good
	message_t = MESSAGE_TIME


func _feedback_denied() -> void:
	if is_instance_valid(sfx):
		sfx.play("hit", -14.0, 0.55)


func _on_edited(kind: String, world_pos: Vector3, id: int) -> void:
	if (active and is_instance_valid(edit_voice)) or (not is_instance_valid(sfx) and not is_instance_valid(fx)):
		return
	match kind:
		"place":
			if is_instance_valid(sfx):
				sfx.play("ore", -7.0, Rand.cosmetic().randf_range(1.0, 1.3))
			if is_instance_valid(fx):
				fx.burst(world_pos, Blocks.color(id).lightened(0.4), 6, 2.5)
		"remove":
			if is_instance_valid(sfx):
				sfx.play("break", -13.0, Rand.cosmetic().randf_range(0.9, 1.2))
			if is_instance_valid(fx):
				fx.burst(world_pos, Blocks.color(id).lightened(0.25), 8, 3.5)
		"upgrade":
			if is_instance_valid(sfx):
				sfx.play("switch", -4.0, 0.9)


# --- ghost ---------------------------------------------------------------------------------

## The ghost, made on first use.
func ghost() -> BuildGhost:
	_ensure_ghosts()
	return _ghost


func _ensure_ghosts() -> void:
	if _ghost != null:
		return
	_ghost = BuildGhost.new()
	add_child(_ghost)
	_ghosts = _ghost.cubes
	_ghost_lines = _ghost.cube_lines
	_hover_lines = _ghost.hover_lines
	_hover_face = _ghost.hover_face
	if not edited.is_connected(_on_edited):
		edited.connect(_on_edited)
	_make_plane_views()


## One translucent sheet with a frame per mirror plane, in the colour of its axis (x red, y green, z blue).
func _make_plane_views() -> void:
	var sheet := QuadMesh.new()
	sheet.size = Vector2.ONE
	var frame := _plane_frame()
	for a in 3:
		var col := PLANE_COLOURS[a]
		var pivot := Node3D.new()
		pivot.visible = false
		add_child(pivot)
		var q := MeshInstance3D.new()
		q.mesh = sheet
		q.material_override = BuildGhost._material(col, 0.035, false)
		q.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pivot.add_child(q)
		var f := MeshInstance3D.new()
		f.mesh = frame
		f.material_override = BuildGhost._material(col, 0.55, false)
		f.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pivot.add_child(f)
		_plane_views.append(pivot)


## Outline of a unit square in the XY plane.
static func _plane_frame() -> ArrayMesh:
	var h := 0.5
	var v := PackedVector3Array([
		Vector3(-h, -h, 0), Vector3(h, -h, 0), Vector3(h, -h, 0), Vector3(h, h, 0),
		Vector3(h, h, 0), Vector3(-h, h, 0), Vector3(-h, h, 0), Vector3(-h, -h, 0)])
	var arr: Array = []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_LINES, arr)
	return mesh


## Shows the mirror planes in use on the target: a sheet through the body at the plane, as large as the grid.
func _update_plane_views() -> void:
	if _plane_views.is_empty():
		return
	var show := active and is_instance_valid(target)
	for a in 3:
		var pv := _plane_views[a]
		var on := show and ((mirror_axes() & (1 << a)) != 0 or (a != 1 and radial()))
		pv.visible = on
		if not on:
			continue
		var g := target.grid
		var vs := target.voxel_size
		var dims := Vector3(g.sx, g.sy, g.sz) * vs
		var centre := target.origin_offset + dims * 0.5
		centre[a] = _plane_metres(target, a)
		# A quad faces +Z: a cyclic turn (sheet x -> axis a+1, sheet y -> axis a+2, normal -> axis a) puts its normal on the
		# plane's axis; the sheet reaches over the grid on the other two axes.
		var u := (a + 1) % 3
		var w := (a + 2) % 3
		var ex := [Vector3.RIGHT, Vector3.UP, Vector3.BACK]
		var turn := Basis(ex[u] as Vector3, ex[w] as Vector3, ex[a] as Vector3)
		pv.global_transform = Transform3D(target.global_transform.basis.orthonormalized() * turn, target.to_global(centre))
		var span := Vector3(dims[u] + 4.0 * vs, dims[w] + 4.0 * vs, 1.0)
		for child in pv.get_children():
			(child as Node3D).scale = span


func _update_ghosts() -> void:
	_ghost.hide_all()
	if _rmb_down and _rmb_travel < CLICK_MAX_TRAVEL and _rmb_spot != Vector3.INF:
		_show_removal(BuildCursor.metres_to_cell(target, _rmb_spot))  # what letting go would take
		return
	if _box_kind != 0:
		_update_drag_box()
		return
	if pick_info.is_empty():
		return
	var hit: Vector3i = pick_info["hit"]
	var nrm: Vector3i = pick_info["normal"]
	if not pick_info.has("aimed"):
		_ghost.show_face(target, hit, nrm, ghost_reason == "")
		_ghost.show_hover(target, hit, Input.is_key_pressed(KEY_SHIFT))
	var c: Vector3i = pick_info["place"]
	match tool:
		Tool.PLACE:
			var colours: Array[Color] = []
			for a in 3:
				colours.append(BuildGhost.COL_LOCKED if stepper.is_locked(a) else PLANE_COLOURS[a])
			_ghost.show_axes(target, c, colours)
			# An aimed ghost inside a block outlines what Delete would take; a single block's place ghost gives way to it (red
			# when nothing would go), a sized box stays.
			var inside: bool = pick_info.has("aimed") and target.grid.get_at(c.x, c.y, c.z) != 0
			var gone := inside and _show_removal(c)
			if not (gone and (_shown_plan == null or _shape() == Shape.ONE)):
				_update_place_ghost(c)
			if pick_info.has("aimed") and not inside and not stepper.stepped:
				_outline_under_cursor()
		Tool.BOX:
			if _box_rest.is_finite():
				if cursor.distance_to(_box_rest) < DRAG_MIN_CURSOR_PX and not stepper.stepped:
					return
				_box_rest = Vector2.INF
			var clearing := Input.is_key_pressed(KEY_SHIFT)  # Shift+drag clears: show it before the drag starts
			var from := hit if clearing else c
			var axis := nrm.abs().max_axis_index()
			var bb := _box_span(from, from, axis, -nrm[axis] if clearing else nrm[axis], piece_size(), _raster_at(hit))
			if clearing:
				_show_clear_preview(bb[0], bb[1])
			else:
				_show_fill_preview(bb[0], bb[1])
		Tool.COPY:
			var depth := clampi(box_depth, 1, Tuning.g().build_box_max_depth)
			_ghost.show_box(target, hit, hit - nrm * (depth - 1), true)
		Tool.PASTE:
			var clip := rotated_clipboard()
			if clip != null:
				var origin := VoxelClip.paste_origin(c, nrm, clip.size)
				var state := _paste_preview(clip, origin)
				var ok := state != Preview.BAD
				var part := state == Preview.PARTIAL
				ghost_reason = _paste_why   # floats beside the cursor: why red, or what is left out
				ghost_partial = part
				_ghost.show_clip(target, clip, origin, ok, 0, part)
				var piv := _pivots(target)
				var slot := 1
				for m in _sym_masks():
					if slot >= BuildGhost.SLOTS:
						break
					var o := _flip(origin, m, piv).min(_flip(origin + clip.size - Vector3i.ONE, m, piv))
					_ghost.show_clip(target, _mirrored_clip(clip, m), o, ok, slot, part)
					slot += 1
		Tool.PAINT:
			pass
		Tool.REPLACE:
			var every := Input.is_key_pressed(KEY_SHIFT)
			var scope := Replace.BODY if every else Replace.AREA
			_show_replace([hit, scope], func() -> Array[Vector3i]: return replace_cells(hit, scope))


## A locked ghost over an empty cell: Delete takes the block under the cursor, so that one is outlined.
func _outline_under_cursor() -> void:
	var under := pick_at(cursor)
	if not under.is_empty():
		_ghost.show_under(target, under["hit"] as Vector3i, Input.is_key_pressed(KEY_SHIFT))


## Outlines what removing the block at `c` takes, mirror images included. False when nothing would go.
func _show_removal(c: Vector3i) -> bool:
	var one := Input.is_key_pressed(KEY_SHIFT)
	var key: Array = [c, _edit_serial, target.get_instance_id(), _sym_key(), one]
	if key != _removal_key:
		_removal_key = key
		_removal = []
		var id := target.grid.get_at(c.x, c.y, c.z)
		if id != 0:
			var plan := _removal_of(c, id != Blocks.CORE and _is_module_cell(c, id), one)
			if (plan["why"] as String) == "":
				_removal = _removal_plan(plan["cells"] as Array[Vector3i])["cells"]
	_ghost.show_removal(target, _removal)
	return not _removal.is_empty()


## The running box drag: what letting go would do, with the reason beside the cursor.
func _update_drag_box() -> void:
	_ghost.drag_from = _local_of(_box_start)
	var bb := box_bounds()
	match _box_kind:
		1:
			_show_fill_preview(bb[0], bb[1])
		2:
			_show_clear_preview(bb[0], bb[1])
		4:
			if _box_cur == _box_start:
				_show_replace([_box_start, Replace.AREA], func() -> Array[Vector3i]: return replace_cells(_box_start, Replace.AREA))
			else:
				_show_replace([bb[0], bb[1]], func() -> Array[Vector3i]: return replace_box(bb[0], bb[1], _replace_kind))
		3:
			var side := bb[1] - bb[0] + Vector3i.ONE
			var ok := maxi(side.x, maxi(side.y, side.z)) <= VoxelClip.MAX_DIM
			if not ok:
				ghost_reason = "Selection too large (limit %d per side)" % VoxelClip.MAX_DIM
			_ghost.show_box(target, bb[0], bb[1], ok)
	if pick_info.is_empty() and ghost_reason != "":
		pick_info = {"hit": _box_cur, "place": _box_cur, "normal": place_normal}  # the cursor text needs a ghost


func _show_fill_preview(a: Vector3i, b: Vector3i) -> void:
	var plan := _cached_plan([Shape.BOX, a, b], BuildPlan.box.bind(self, a, b, selected_block(), piece_size()))
	_explain(plan)
	_show_planned_box(plan, a, b)


## The box itself, or exactly the built cells when some of its empty ones are left out, or when a box of large pieces
## does not come out as whole pieces of its size.
func _show_planned_box(plan: BuildPlan, a: Vector3i, b: Vector3i) -> void:
	var ok := plan.refusal() == ""
	if ok and (plan.skipped > 0 or not _fills_whole(plan, a, b)):
		_ghost.show_cells(target, plan.cells, true, plan.get_instance_id())
	else:
		_show_box_ghosts(a, b, ok, false, true, piece_size())


## Whether the box [a, b] and its images become nothing but pieces of the chosen size (always so for single blocks).
func _fills_whole(plan: BuildPlan, a: Vector3i, b: Vector3i) -> bool:
	var n := piece_size()
	if n == 1:
		return true
	var volume := 0
	for bx in _sym_boxes(a, b):
		volume += _volume(bx[0] as Vector3i, bx[1] as Vector3i)
	var covered := 0
	for p in plan.pieces:
		covered += n * n * n if p.w == n else 0
	return covered == volume and plan.cells.size() == volume


func _clear_plan(a: Vector3i, b: Vector3i) -> BuildPlan:
	var plan := BuildPlan.clearing(self, a, b)
	plan.check_split(self)
	return plan


func _show_clear_preview(a: Vector3i, b: Vector3i) -> void:
	var plan := _cached_plan(["clear", a, b], _clear_plan.bind(a, b))
	ghost_reason = plan.refusal()
	_show_box_ghosts(a, b, ghost_reason == "", true, true)


## The box ghost of [a, b] and, with `with_images`, one for every mirror image of it (slot k = image k).
func _show_box_ghosts(a: Vector3i, b: Vector3i, ok: bool, clearing: bool, with_images: bool, lines := 1) -> void:
	_ghost.show_box(target, a, b, ok, 0, clearing, lines)
	if not with_images:
		return
	var boxes := _sym_boxes(a, b)
	for k in range(1, mini(boxes.size(), BuildGhost.SLOTS)):
		_ghost.show_box(target, boxes[k][0] as Vector3i, boxes[k][1] as Vector3i, ok, k, clearing, lines)


func _update_place_ghost(c: Vector3i) -> void:
	if _shown_plan != null:
		if _shape() == Shape.FACE:
			var cells := _shown_plan.cells if not _shown_plan.cells.is_empty() else _shown_plan.found
			_ghost.show_cells(target, cells, _shown_plan.refusal() == "", _shown_plan.get_instance_id())
		elif _shape() == Shape.ONE:
			_show_pieces(_shown_plan)
		else:
			var bb := _sized_box(c, pick_info["normal"] as Vector3i)
			_show_planned_box(_shown_plan, bb[0], bb[1])
		return
	var id := selected_block()
	if is_unit(id):
		var rot := module_rot(place_normal)
		var u := _unit_clip(id, rot)
		var clip: VoxelClip = u["clip"]
		var mn: Vector3i = u["min"]
		_ghost.show_clip(target, clip, c + mn, ghost_reason == "")
		var slot := 1
		for partner in _mirror_plans(c, id, rot):
			var pr: int = partner["rot"]
			var pu := _unit_clip(id, pr)
			_ghost.show_clip(target, pu["clip"] as VoxelClip, (partner["anchor"] as Vector3i) + (pu["min"] as Vector3i), ghost_reason == "", slot)
			slot += 1
		return
	var ok := ghost_reason == ""
	_ghost.show_block(target, c, ok, 0, id)
	var gi := 1
	for m in _sym_images(c):
		# An image `place_at` would skip (not connected, taken, blocked, locked) is red even when the main cell is green.
		_ghost.show_block(target, m, ok and check_cell(m, id) == "", gi, id)
		gi += 1


## A box hologram per whole piece of `plan`, cell lines at its size. A mirror image that goes in as single blocks has no
## cube of its own: then exactly the planned cells.
func _show_pieces(plan: BuildPlan) -> void:
	var covered := 0
	for p in plan.pieces:
		covered += p.w * p.w * p.w
	if not plan.cells.is_empty() and covered != plan.cells.size():
		_ghost.show_cells(target, plan.cells, plan.refusal() == "", plan.get_instance_id())
		return
	for k in mini(plan.pieces.size(), BuildGhost.SLOTS):
		var p := plan.pieces[k]
		var low := Vector3i(p.x, p.y, p.z)
		_ghost.show_box(target, low, low + Vector3i.ONE * (p.w - 1), plan.refusal() == "", k, false, p.w)


## How the paste ghost looks: green when paste_at would place all of the clip, amber when it places some and leaves some out
## (a module whose space is taken, taken cells, islands, locked blocks), red when it places nothing now (palette, lock, space,
## connection, cell cap, budget). The dry run is cached per clip, origin and edit; physics is not asked.
enum Preview { BAD, PARTIAL, OK }


func _paste_preview(clip: VoxelClip, origin: Vector3i) -> Preview:
	var key := [clip.get_instance_id(), origin, _edit_serial, target.get_instance_id(), _sym_key()]
	if _plan_key != key:
		var now := Time.get_ticks_msec()
		# Moving over a big clip: an expensive plan is refreshed at most every PLAN_REFRESH_MSEC, the
		# colour of the last one stands in between (nothing else changed: same clip, edit, body and planes).
		var moved_only: bool = _plan_key.size() == 5 and _plan_key[0] == key[0] and _plan_key[2] == key[2] and _plan_key[3] == key[3] and _plan_key[4] == key[4]
		if not (moved_only and _plan_cost > PLAN_SLOW_MSEC and now - _plan_msec < PLAN_REFRESH_MSEC):
			_plan_key = key
			_plan = _paste_plan(origin, clip)
			_plan_msec = now
			_plan_cost = Time.get_ticks_msec() - now
	_paste_why = _plan["error"] as String
	if _paste_why != "":
		return Preview.BAD
	var pc: Array[Vector3i] = _plan["cells"]
	if pc.size() > Tuning.g().build_max_cells:
		_paste_why = "Too many cells: %d (limit %d)" % [pc.size(), Tuning.g().build_max_cells]
		return Preview.BAD
	_paste_why = _budget(_plan["cost"] as Dictionary, pc.size(), false, pc, null, _plan["ids"] as PackedByteArray)
	if _paste_why != "":
		return Preview.BAD
	_paste_why = _plan["left_text"] as String
	return Preview.PARTIAL if _paste_why != "" else Preview.OK


## True when paste_at would place something now (green or amber ghost).
func _paste_preview_ok(clip: VoxelClip, origin: Vector3i) -> bool:
	return _paste_preview(clip, origin) != Preview.BAD


# --- input -----------------------------------------------------------------------------------

func _input(event: InputEvent) -> void:
	if not active or not is_instance_valid(cam):
		return
	if event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		cursor = mm.position
		if _rmb_down:
			_rmb_travel += mm.relative.length()
			if _rmb_travel >= CLICK_MAX_TRAVEL:
				cam.orbit_rotate(mm.relative)
		elif _mmb_down:
			cam.orbit_pan_screen(mm.relative, get_viewport().get_visible_rect().size.y)
		elif stepper.stepped and stepper.mouse_moved(cursor):
			stepper.leave()  # the mouse takes the ghost back


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and UiModal.typing(self):
		return   # typing into a text field (the blueprint name): no hotkey acts
	if event.is_action_pressed("build_toggle"):
		if input_locked:
			return
		if active:
			leave()
		else:
			enter()
		get_viewport().set_input_as_handled()
		return
	if not active or input_locked:
		return
	if UiModal.is_open() and (event is InputEventKey or event.is_pressed()):
		return  # a modal screen on top (the raid report) has the keys and buttons (a button release still ends a drag)
	if placer.active and placer.handle(event):
		get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("pause"):
		# Esc: a modal screen on top (the raid report) closes itself and nothing else; then a tool other than PLACE, then
		# build mode itself (the library handles its own Esc).
		if UiModal.is_open():
			return
		if _box_kind != 0:
			_box_kind = 0
		elif selected_mount() != Modules.NONE:
			_mount_sel = Modules.NONE
		elif stepper.stepped:
			stepper.leave()
		elif tool != Tool.PLACE:
			set_tool(Tool.PLACE)
		else:
			leave()
	elif event.is_action_pressed("build_switch"):
		stepper.leave()
		switch_target()
	elif event.is_action_pressed("build_undo", false, true):
		if _drag == 0 and not box_dragging():
			step_history(false)
	elif event.is_action_pressed("build_redo", false, true):
		if _drag == 0 and not box_dragging():
			step_history(true)
	elif event.is_action_pressed("build_focus"):
		focus_cursor()
	elif _aim_key(event):
		pass
	elif event.is_action_pressed("build_radial"):
		toggle_radial()
	elif event.is_action_pressed("build_tool_replace"):
		toggle_tool(Tool.REPLACE)
	elif event.is_action_pressed("build_flip") or event.is_action_pressed("build_tumble"):
		if tool != Tool.PASTE:
			_say(InputSetup.expand("Flip and tumble turn the copy: paste first ({build_tool_paste})"), false)
		elif event.is_action_pressed("build_flip"):
			flip_paste()
		else:
			tumble_paste(2 if (event as InputEventWithModifiers).shift_pressed else 0)
	elif event.is_action_pressed("build_mirror"):
		_mirror_key(event, 0)
	elif event.is_action_pressed("build_mirror_y"):
		_mirror_key(event, 1)
	elif event.is_action_pressed("build_mirror_z"):
		_mirror_key(event, 2)
	elif event.is_action_pressed("build_upgrade"):
		upgrade_shipyard()
	elif event.is_action_pressed("build_rotate_left", false, true):
		turn(1)
	elif event.is_action_pressed("build_rotate_right", false, true):
		turn(-1)
	elif event.is_action_pressed("build_tool_box"):
		toggle_tool(Tool.BOX)
	elif event.is_action_pressed("build_tool_copy"):
		toggle_tool(Tool.COPY)
	elif event.is_action_pressed("build_tool_paste"):
		toggle_tool(Tool.PASTE)
	elif event.is_action_pressed("build_tool_paint"):
		toggle_tool(Tool.PAINT)
	elif event.is_action_pressed("build_colour_next"):
		step_colour(-1 if (event as InputEventWithModifiers).shift_pressed else 1)
	elif style_step_of(event) != 0:
		cycle_style(style_step_of(event))
	elif event.is_action_pressed("build_depth_less"):
		step_depth(-1)
	elif event.is_action_pressed("build_depth_more"):
		step_depth(1)
	elif event.is_action_pressed("build_group_next"):
		next_group()
	elif event.is_action_pressed("build_piece"):
		step_piece()
	elif event.is_action_pressed("build_library"):
		library_requested.emit()
	elif event is InputEventKey and (event as InputEventKey).pressed and not (event as InputEventKey).echo:
		var ke := event as InputEventKey
		var k := ke.physical_keycode if ke.physical_keycode != KEY_NONE else ke.keycode
		# KEY_0 is build_group_next (matched earlier); Shift + 1..9 reach entries 11..19 (TORPEDO_L).
		if k >= KEY_1 and k <= KEY_9:
			select_in_group(int(k) - int(KEY_1) + (10 if ke.shift_pressed else 0))
		else:
			return
	elif event is InputEventMouseButton:
		_mouse_button(event as InputEventMouseButton)
	else:
		return
	get_viewport().set_input_as_handled()


func _mirror_key(event: InputEvent, axis: int) -> void:
	var k := event as InputEventWithModifiers
	if k != null and k.shift_pressed:
		move_mirror_plane(axis)
	else:
		toggle_mirror_axis(axis)


## The step keys (Shift sizes, Alt locks), Enter, Delete, match face and End, each on a key or a mouse button. True when
## `event` was one of them.
func _aim_key(event: InputEvent) -> bool:
	var k := event as InputEventWithModifiers
	if k == null or not event.is_pressed() or target == null:
		return false
	var busy := _drag != 0 or box_dragging()
	for action: String in STEP_ACTIONS:
		if not event.is_action_pressed(action, true):
			continue
		if not busy and is_instance_valid(cam):
			var key: Vector2i = STEP_ACTIONS[action]
			var dir := BuildCursor.axes(target.global_transform.basis, cam.global_transform.basis)[key.x]
			if k.alt_pressed:
				if not event.is_echo():
					toggle_axis_lock(dir.abs().max_axis_index())
			elif k.shift_pressed:
				_resize_ghost(dir.abs().max_axis_index(), key.y)
			else:
				_step_ghost(dir * key.y)
		return true
	if event.is_action_pressed("build_confirm", true):
		if not busy:
			_confirm()
	elif event.is_action_pressed("build_delete", true):
		if not busy:
			_delete_shown(k.shift_pressed)
	elif event.is_action_pressed("build_face"):
		toggle_match_face()
	elif event.is_action_pressed("build_size_reset"):
		reset_aim()
	else:
		return false
	return true


## Q/E: quarter turns of the module or prop yaw, or of the paste ghost. Nothing to turn: they roll the view (`_roll_view`).
func turn(quarter_turns: int) -> void:
	if tool == Tool.PASTE:
		paste_turns = posmod(paste_turns + quarter_turns, 4)
	elif turns_piece():
		yaw = posmod(yaw + quarter_turns, 4)


## A tool key: switches to the tool, or back to PLACE when it is already active.
func toggle_tool(t: int) -> void:
	set_tool(Tool.PLACE if tool == t else t)


## N / Shift+N: next or previous paint colour, 0 = unpainted.
func step_colour(step: int) -> void:
	var n := Blocks.PAINT.size()
	var i := paint_idx
	for _k in n:
		i = posmod(i + step, n)
		if paint_usable(i):
			paint_idx = i
			_say("Colour %d" % paint_idx if paint_idx > 0 else "Unpainted", true)
			return
	_say("Locked: " + paint_lock(i), false)


## Y / Shift+Y: the target body's style kit steps through the unlocked kits and is stored in `state.styles`.
## Returns the kit id now in use (unchanged without a GameState or a target).
## +1 for Y, -1 for Shift+Y, 0 otherwise. Exact match: Shift+Y is not also "Y" (Godot lets an action without
## a modifier match the same key with a modifier unless exact_match is set).
static func style_step_of(event: InputEvent) -> int:
	if event.is_action_pressed("build_style_prev", false, true):
		return -1
	if event.is_action_pressed("build_style_next", false, true):
		return 1
	return 0


func cycle_style(step: int) -> int:
	if state == null or target == null:
		return FactionKits.PLAYER if target == null else target.faction
	var key := "ship" if target_is_ship() else "station"
	var kits := state.unlocked_kits()
	var cur := kits.find(target.faction)
	var next := kits[posmod((cur if cur >= 0 else 0) + step, kits.size())]
	state.styles[key] = next
	target.set_faction(next)
	_say("Style: %s" % FactionKits.get_kit(next).display_name, true)
	return next


## Gives `body` the style `state.styles[key]` ("station" / "ship"); a kit that is not unlocked falls back to
## the player kit. For Main after loading and after a gate jump.
static func apply_style(body: VoxelBody, gs: GameState, key: String) -> void:
	if body == null or gs == null:
		return
	var kit := (gs.styles.get(key, FactionKits.PLAYER) as int)
	if not gs.unlocked_kits().has(kit):
		kit = FactionKits.PLAYER
	if body.faction != kit:
		body.set_faction(kit)


## [ ]: box depth along the face normal.
func step_depth(step: int) -> void:
	box_depth = clampi(box_depth, 1, _depth_limit(depth_size())) + step
	box_depth = clampi(box_depth, 1, _depth_limit(depth_size()))
	_say(depth_text(), true)


## Blocks one step of the depth stands for: the piece, 1 for Copy, which counts in blocks.
func depth_size() -> int:
	return 1 if tool == Tool.COPY else piece_size()


static func _depth_limit(n: int) -> int:
	@warning_ignore("integer_division")
	return Tuning.g().build_box_max_depth / n


## "Box depth 8", counted in pieces "Box depth 2 pieces".
func depth_text() -> String:
	var n := depth_size()
	var depth := clampi(box_depth, 1, _depth_limit(n))
	if n == 1:
		return "Box depth %d" % depth
	return "Box depth 1 piece" if depth == 1 else "Box depth %d pieces" % depth


func _mouse_button(mb: InputEventMouseButton) -> void:
	cursor = mb.position
	var idx := mb.button_index
	if idx == MOUSE_BUTTON_WHEEL_UP or idx == MOUSE_BUTTON_WHEEL_DOWN:
		if not mb.pressed:
			return
		var up := idx == MOUSE_BUTTON_WHEEL_UP
		if mb.shift_pressed or Input.is_key_pressed(KEY_SHIFT):
			cycle(-1 if up else 1)
		elif is_instance_valid(cam) and is_instance_valid(target):
			cam.orbit_zoom_at(1 if up else -1, zoom_point())
		return
	if idx == MOUSE_BUTTON_MIDDLE:
		_mmb_down = mb.pressed
		if not mb.pressed:
			stepper.take_reference(cursor)  # panning is not "the mouse moved"
		return
	if idx == MOUSE_BUTTON_RIGHT:
		if mb.pressed:
			_drag = 0
			_box_kind = 0
			var under := pick_at(cursor)
			_rmb_spot = _local_of(under["hit"] as Vector3i) if not under.is_empty() else Vector3.INF
			_rmb_down = true
			_rmb_travel = 0.0
		elif _rmb_down:
			_rmb_down = false
			stepper.take_reference(cursor)
			if _rmb_travel < CLICK_MAX_TRAVEL:
				_right_click(mb.shift_pressed or Input.is_key_pressed(KEY_SHIFT))
		return
	if idx != MOUSE_BUTTON_LEFT:
		return
	if not mb.pressed:
		if _drag != 0:
			_drag_stretch()  # the way since the last interval
		_drag = 0
		if _box_kind != 0:
			_box_end()
		return
	if _rmb_down or _mmb_down:
		return
	var shift := mb.shift_pressed or Input.is_key_pressed(KEY_SHIFT)
	# Shift+click in the Place tool picks a part that carries items; Ctrl is taken (the camera pans down on it).
	if tool == Tool.PLACE:
		if shift:
			var under := pick_at(cursor)
			if under.is_empty() or not select_mount(under["hit"] as Vector3i):
				if not select_mount(mount_near(cursor)):
					_say("No weapon, shield, thruster or cargo hold there", true)
			return   # this click picks, it never builds
		_mount_sel = Modules.NONE
	if stepper.stepped and stepper.mouse_moved(cursor):
		stepper.leave()
	pick_info = _ghost_pick()
	match tool:
		Tool.PLACE:
			# A stepped, sized or face ghost is placed once; one block can be dragged on.
			if not pick_info.is_empty() and (stepper.stepped or _shape() != Shape.ONE):
				_place_shown()
			else:
				_start_drag(1)
		Tool.BOX:
			_box_begin(2 if shift else 1)
		Tool.COPY:
			_box_begin(3)
		Tool.PASTE:
			_paste_click()
		Tool.PAINT:
			_paint_click(shift)
		Tool.REPLACE:
			_replace_click(shift)


## Right click without drag: removes the block that was under the cursor at the press.
func _right_click(one: bool) -> void:
	if placer.active:
		placer.stop()
		return
	if _rmb_spot == Vector3.INF:
		_say("No target under the cursor", false)
		_feedback_denied()
		return
	_act(BuildCursor.metres_to_cell(target, _rmb_spot), 2, one)


# --- ship axis ---------------------------------------------------------------------------------

## Body-local x of the ship's left-right axis: the middle of its CORE cells.
func _find_mirror_plane(ship: Ship) -> float:
	return _find_planes(ship).x


## Body-local metres of the three planes through the middle of the body's CORE cells (the grid's middle without a core).
func _find_planes(body: VoxelBody) -> Vector3:
	var g := body.grid
	var sum := Vector3.ZERO
	var n := 0
	for i: int in g.cells.size():
		if g.cells[i] == Blocks.CORE:
			sum += Vector3(g.coords(i)) + Vector3(0.5, 0.5, 0.5)
			n += 1
	var mid := sum / float(n) if n > 0 else Vector3(g.sx, g.sy, g.sz) * 0.5
	return body.origin_offset + mid * body.voxel_size


# --- Build 2: tools ----------------------------------------------------------------------------

const _DIRS: Array[Vector3i] = [Vector3i.RIGHT, Vector3i.LEFT, Vector3i.UP, Vector3i.DOWN, Vector3i.BACK, Vector3i.FORWARD]
## Boxes with more cells than this (filled or not) are refused before they are walked.
const BOX_WALK_MAX := 262144
const ITEM_GONE := "The fitted part is gone: standard fitted"
## Paste preview: a dry run slower than this is repeated at most this often while the cursor moves.
const PLAN_SLOW_MSEC := 6
const PLAN_REFRESH_MSEC := 100
## In-plane reach of a box drag from its first corner, cells.
const BOX_REACH := 63


## Palette groups of the current target.
func groups() -> Array[Dictionary]:
	return Economy.SHIP_GROUPS if target_is_ship() else Economy.STATION_GROUPS


func set_tool(t: int) -> void:
	if t == Tool.PASTE and clipboard == null:
		_say(InputSetup.expand("Nothing copied yet ({build_tool_copy} copies a box)"), false)
		return
	_box_kind = 0
	_box_rest = Vector2.INF
	_drag = 0
	var changed := tool != t
	tool = t
	if changed:
		_mount_sel = Modules.NONE
		stepper.leave()
		match t:
			Tool.BOX:
				_say(InputSetup.expand("Box: drag to fill, Shift+drag to clear, {build_depth_less} {build_depth_more} depth"), true)
			Tool.COPY:
				_say("Copy: drag a box", true)
			Tool.PASTE:
				_say(InputSetup.expand("Paste: click to place, {build_rotate_left}/{build_rotate_right} turn, {build_flip} flip, {build_tumble} tumble"), true)
			Tool.REPLACE:
				_say("Replace: click an area, drag a box, Shift+click all", true)
			Tool.PAINT:
				_say(InputSetup.expand("Paint: click or drag, Shift+click picks, {build_colour_next} colour"), true)
	tool_changed.emit(t)


## Takes a clip as the paste source and switches to the PASTE tool.
func set_clipboard(clip: VoxelClip) -> void:
	clipboard = clip
	paste_turns = 0
	paste_flip = false
	paste_tip = 0
	_rot_clip = null
	set_tool(Tool.PASTE)


## Orientation of a module placed on a face with `normal`, using the current `yaw`.
func module_rot(normal: Vector3i) -> int:
	return Modules.from_face(normal, yaw)


## True for ids that are placed as one unit with an orientation: modules, mounts and props.
static func is_unit(id: int) -> bool:
	return Modules.FAMILY.has(id) or Modules.footprint_ids(id).size() > 1 or Modules.mount_key(id) != "" or Blocks.is_prop(id)


## Cell `c` (holding `id`) belongs to a multi-cell module, or is a filler left without its anchor.
func _is_module_cell(c: Vector3i, id: int) -> bool:
	if Modules.is_filler(id):
		return true
	var a := Modules.find_anchor(target.grid, c)
	return a != Modules.NONE and Modules.footprint_ids(target.grid.get_at(a.x, a.y, a.z)).size() > 1


## The module's copies on the mirrored sides: [{"anchor", "rot"}, ...], empty when not mirroring. A copy is left out when it
## overlaps the module or a copy before it (a module on a plane is its own image) or cannot stand there.
func _mirror_plans(anchor: Vector3i, id: int, rot: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var masks := _sym_masks()
	if masks.is_empty():
		return out
	var taken := {}
	for o in Modules.footprint(id, rot):
		taken[anchor + o] = true
	var piv := _pivots(target)
	for m in masks:
		var a := _flip(anchor, m, piv)
		var r := image_rot(rot, m)
		var mine: Array[Vector3i] = _module_cells(a, id, r)
		var overlap := false
		for c in mine:
			if taken.has(c):
				overlap = true
				break
		if overlap or check_module_space(a, id, r) != "":
			continue
		for c in mine:
			taken[c] = true
		out.append({"anchor": a, "rot": r})
	return out


## Refusal text for a module whose clearance box is taken: "No room above", and for a hangar (stage 2(a), docs/plan-hangar.md track A)
## the launch lane in words, "Bay mouth blocked: keep 3 cells free above the hangar" (3 = the height of its clearance box).
static func lane_text(id: int) -> String:
	if not Modules.HANGARS.has(id):
		return "No room above"
	var ys := {}
	for o in Modules.clearance(id, 0):
		ys[o.y] = true
	return "Bay mouth blocked: keep %d cells free above the hangar" % ys.size()


## Reason module `id` cannot stand with its anchor at `anchor` in orientation `rot`, money aside ("" = fine):
## taken footprint or clearance cell, no contact with the body, another body in the footprint's box.
func check_module_space(anchor: Vector3i, id: int, rot: int) -> String:
	if target == null or station == null:
		return "No target"
	if not Economy.buildable(id):
		return "Not buildable"
	if is_locked(id):
		return lock_text(id)
	var g := target.grid
	var offs := Modules.footprint(id, rot)
	var own := {}
	for o in offs:
		own[anchor + o] = true
	var mn := anchor
	var mx := anchor
	var touches := false
	for o in offs:
		var c := anchor + o
		if g.get_at(c.x, c.y, c.z) != 0:
			return "Occupied"
		mn = mn.min(c)
		mx = mx.max(c)
		if not touches:
			for d in _DIRS:
				var n := c + d
				if not own.has(n) and g.get_at(n.x, n.y, n.z) != 0:
					touches = true
					break
	for o in Modules.clearance(id, rot):
		var c := anchor + o
		if g.get_at(c.x, c.y, c.z) != 0:
			return lane_text(id)
	if not touches:
		return "Not connected"
	if BuildMode.box_blocked(target, mn, mx):
		return "Blocked"
	return ""


## Space and money for one module.
func check_module(anchor: Vector3i, id: int, rot: int) -> String:
	var why := check_module_space(anchor, id, rot)
	if why != "":
		return why
	return check_budget(id, 1, Modules.footprint_ids(id).size(), _module_cells(anchor, id, rot))


## Grid cells the footprint of module `id` takes with its anchor at `anchor`.
func _module_cells(anchor: Vector3i, id: int, rot: int) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for o in Modules.footprint(id, rot):
		out.append(anchor + o)
	return out


## Places a whole module with its anchor at `anchor` (and its mirror copies). One payment,
## one growth, one `cells_edited`. Returns cells placed (0 = refused, reason in `message`).
func place_module(anchor: Vector3i, id: int, rot: int) -> int:
	var why := check_module_space(anchor, id, rot)
	if why != "":
		_say(why, false)
		return 0
	var anchors: Array[Vector3i] = [anchor]
	var rots: Array[int] = [rot]
	for partner in _mirror_plans(anchor, id, rot):
		anchors.append(partner["anchor"] as Vector3i)
		rots.append(partner["rot"] as int)
	var fids := Modules.footprint_ids(id)
	var cells: Array[Vector3i] = []
	var ids := PackedByteArray()
	var orots := PackedByteArray()
	var paints := PackedByteArray()
	for k in anchors.size():
		var offs := Modules.footprint(id, rots[k])
		for j in offs.size():
			cells.append(anchors[k] + offs[j])
			ids.append(fids[j])
			orots.append(rots[k] if j == 0 else 0)
			paints.append(_paint() if Blocks.PAINTABLE[fids[j]] else 0)
	why = check_budget(id, anchors.size(), fids.size(), cells)
	if why != "":
		_say(why + _copies_note(anchors.size()), false)
		return 0
	var r := _submit_place(cells, ids, orots, paints)
	if not r.ok:
		_say(r.reason, false)
		return 0
	var placed := r.data["placed"] as int
	if placed > 0:
		_say("%s built" % block_label(id) if anchors.size() == 1 else "%dx %s built" % [anchors.size(), block_label(id)], true)
		if id == Blocks.TURRET and not target_is_ship():
			message += ": it fires at pirates by itself"
			message_t = TURRET_HINT_S
			if state != null:
				state.counters[Goals.TURRET_KEY] = 1
	return placed


static func _cost_part(cost: Dictionary, f: float) -> Dictionary:
	var out: Dictionary = {}
	for item: String in cost:
		out[item] = (cost[item] as float) * f
	return out


## Removes the whole module that cell `c` belongs to (an orphan or a plain cell alone). The refund is the
## module cost times its share of cells still present; an orphan refunds nothing. Refused when the body
## would split. Returns cells removed.
func remove_module_at(c: Vector3i) -> int:
	if target == null or station == null or target.grid.get_at(c.x, c.y, c.z) == 0:
		return 0
	return _remove_planned(_removal_of(c, true))


## Of the distinct empty cells `cells`, flag (1) those that touch the body or touch a flagged cell,
## flood-filled; the rest (0) are islands. Works on a flat index over the cells' bounding box.
func _connected(cells: Array[Vector3i]) -> PackedByteArray:
	var n := cells.size()
	var flags := PackedByteArray()
	flags.resize(n)
	if n == 0:
		return flags
	var g := target.grid
	var mn := cells[0]
	var mx := cells[0]
	for c in cells:
		mn = mn.min(c)
		mx = mx.max(c)
	var d := mx - mn + Vector3i.ONE
	# Flat index over the bounding box with a one-cell border, so neighbours need no bounds checks.
	var dx := d.x + 2
	var dxy := dx * (d.y + 2)
	var slot := PackedInt32Array()
	slot.resize(dxy * (d.z + 2))
	slot.fill(-1)
	var li := PackedInt32Array()
	li.resize(n)
	for k in n:
		var c := cells[k]
		var l := (c.x - mn.x + 1) + dx * (c.y - mn.y + 1) + dxy * (c.z - mn.z + 1)
		li[k] = l
		slot[l] = k
	var soff := PackedInt32Array([1, -1, dx, -dx, dxy, -dxy])
	var gc := g.cells
	var queue := PackedInt32Array()
	for k in n:
		var c := cells[k]
		var touch := false
		if c.x >= 0 and c.y >= 0 and c.z >= 0 and c.x < g.sx and c.y < g.sy and c.z < g.sz:
			var gi := g.index(c.x, c.y, c.z)
			for o in g.nb:
				if gc[gi + o] != 0:
					touch = true
					break
		else:
			for dir in _DIRS:
				var nb := c + dir
				if g.get_at(nb.x, nb.y, nb.z) != 0:
					touch = true
					break
		if touch:
			flags[k] = 1
			queue.append(k)
	var qi := 0
	while qi < queue.size():
		var l := li[queue[qi]]
		qi += 1
		for o in soff:
			var sk := slot[l + o]
			if sk >= 0 and flags[sk] == 0:
				flags[sk] = 1
				queue.append(sk)
	return flags


## True when another physics body sits in one of `cells`: one query on their bounding box, and only
## when that hits, cell by cell (a box over empty cells next to a ship is fine).
func _cells_blocked(cells: Array[Vector3i]) -> bool:
	if cells.is_empty():
		return false
	var mn := cells[0]
	var mx := cells[0]
	for c in cells:
		mn = mn.min(c)
		mx = mx.max(c)
	if not box_blocked(target, mn, mx):
		return false
	for c in cells:
		if cell_blocked(target, c):
			return true
	return false


## Places the cells in one batch through `build.place` and says what happened. 0 and a message when over the cell cap or
## when the host refuses (nothing changes). The price is the host's: `plan_cost` of the batch (`_cost` is what the plan
## expected, kept for the callers).
func _commit(cells: Array[Vector3i], ids: PackedByteArray, rots: PackedByteArray, paints: PackedByteArray, _cost: Dictionary, verb: String, note: String, _id: int) -> int:
	var cap := Tuning.g().build_max_cells
	if cells.size() > cap:
		_say("Too many cells: %d (limit %d)" % [cells.size(), cap], false)
		return 0
	var r := _submit_place(cells, ids, rots, paints)
	if not r.ok:
		_say(r.reason, false)
		return 0
	var placed := r.data["placed"] as int
	if placed > 0:
		_say("%s %d cells%s" % [verb, placed, note], true)
	return placed


# --- commands (docs/plan-mp-stage1.md 1.3b): build.place / build.remove / build.paint ---------------
## Every edit of the UI paths above is one submit; the execute side below (`cmd_*`) is the only code that pays, places,
## removes and refunds. It checks everything again (MP3: the host decides), so a seat's batch gets the same treatment as
## the owner's click. Edits count as local-seat actions: the registry refuses other seats (`UiCommands._v_build`).

## "ship" while the ship is the edit target, else "station".
func _kind() -> String:
	return "ship" if target_is_ship() else "station"


## `cells` as the [[x, y, z], ...] lists of the command schema.
static func _cell_lists(cells: Array[Vector3i]) -> Array:
	var out: Array = []
	for c in cells:
		out.append([c.x, c.y, c.z])
	return out


## Submits through the Commands node of the Main this build mode belongs to (origin "ui", seat "local"); a build mode
## without that Main (unit tests) calls `direct` instead, the same execute code.
func _submit(cmd: String, args: Dictionary, direct: Callable) -> CmdResult:
	var main := get_parent() as Main
	if main != null and main.build == self and main.seats != null:
		var cmds := Commands.of(main)
		if cmds != null:
			return cmds.submit("local", cmd, args, "ui")
	return direct.call() as CmdResult


func _submit_place(cells: Array[Vector3i], ids: PackedByteArray, rots: PackedByteArray, paints: PackedByteArray) -> CmdResult:
	var kind := _kind()
	var args := {"target": kind, "cells": _cell_lists(cells), "ids": Array(ids)}
	if not rots.is_empty() and rots.count(0) != rots.size():
		args["rots"] = Array(rots)
	if not paints.is_empty() and paints.count(0) != paints.size():
		args["paints"] = Array(paints)
	return _submit("build.place", args, func() -> CmdResult: return cmd_place(kind, cells, ids, rots, paints))


func _submit_remove(cells: Array[Vector3i]) -> CmdResult:
	var kind := _kind()
	return _submit("build.remove", {"target": kind, "cells": _cell_lists(cells)}, func() -> CmdResult: return cmd_remove(kind, cells))


## Why the build site `kind` ("ship" or "station") cannot be edited right now, null when it can (the validate step
## of the build commands; a build mode without a Main, as in unit tests, skips it): the rules of `ship_refusal`, and the
## station only within its dock range.
func site_error(kind: String) -> CmdResult:
	var why := ship_refusal()
	if why != "":
		return CmdResult.fail("no_ship" if not is_instance_valid(player) or not player.alive else "refused", why)
	if _site_lost():
		return CmdResult.fail("not_docked", "The station is lost")
	if kind == "station" and not station_in_reach():
		if not site.is_alive():
			return CmdResult.fail("not_docked", "The station is lost")
		return CmdResult.fail("not_in_range", "The station is out of range")
	return null


## Runs `f` with `target` set to the body of `kind` (the build mode may be idle, or editing the other body).
func _at_site(kind: String, f: Callable) -> CmdResult:
	var prev := target
	target = player if kind == "ship" else site
	var res := f.call() as CmdResult
	target = prev
	return res


func cmd_place(kind: String, cells: Array[Vector3i], ids: PackedByteArray, rots: PackedByteArray, paints: PackedByteArray) -> CmdResult:
	return _at_site(kind, func() -> CmdResult: return _place_now(cells, ids, rots, paints))


func cmd_remove(kind: String, cells: Array[Vector3i]) -> CmdResult:
	return _at_site(kind, func() -> CmdResult: return _remove_now(cells))


func cmd_paint(kind: String, cells: Array[Vector3i], paint: int) -> CmdResult:
	return _at_site(kind, func() -> CmdResult: return _paint_now(cells, paint))


## Which cells make the sound and the burst of an edit: the module anchors, else the cells (up to two), else one at
## the middle of the batch; the same as the UI paths made before they became commands.
func _event_cells(cells: Array[Vector3i], ids: PackedByteArray) -> Array[int]:
	var anchors: Array[int] = []
	var all: Array[int] = []
	for k in cells.size():
		all.append(k)
		if Modules.is_anchor(ids[k]) and Modules.footprint_ids(ids[k]).size() > 1:
			anchors.append(k)
	if not anchors.is_empty() and anchors.size() <= 2:
		return anchors
	if cells.size() <= 2:
		return all
	return [0]


func _place_now(cells: Array[Vector3i], ids: PackedByteArray, rots: PackedByteArray, paints: PackedByteArray) -> CmdResult:
	var n := cells.size()
	if n == 0:
		return CmdResult.fail("bad_args", "No cells to place.")
	if ids.size() != n or (not rots.is_empty() and rots.size() != n) or (not paints.is_empty() and paints.size() != n):
		return CmdResult.fail("bad_args", "ids, rots and paints must have one entry per cell.")
	for k in rots.size():
		if not Pieces.allows(ids[k], rots[k]):
			return CmdResult.fail("refused", "Unknown orientation")
	var cap := Tuning.g().build_max_cells
	if n > cap:
		return CmdResult.fail("refused", "Too many cells: %d (limit %d)" % [n, cap])
	var seen := {}
	var g := target.grid
	for k in n:
		var c := cells[k]
		if seen.has(c):
			return CmdResult.fail("refused", "Occupied")
		seen[c] = true
		if g.get_at(c.x, c.y, c.z) != 0:
			return CmdResult.fail("refused", "Occupied")
	for id in _distinct(ids):
		if Modules.is_filler(id):
			continue
		if not Economy.buildable(id):
			return CmdResult.fail("refused", "Not buildable")
		if is_locked(id):
			return CmdResult.fail("refused", lock_text(id))
	for pv in _distinct(paints):
		if pv > 0 and not paint_usable(pv):
			return CmdResult.fail("refused", "Locked: " + paint_lock(pv))
	if _connected(cells).count(0) > 0:
		return CmdResult.fail("refused", "Not connected")
	var cost := plan_cost(cells, ids, rots)
	var why := _budget(cost, n, false, cells, null, ids)
	if why != "":
		return CmdResult.fail("refused", why)
	if _cells_blocked(cells):
		return CmdResult.fail("refused", "Blocked")
	# World positions first: growing the grid re-indexes cells.
	var events := _event_cells(cells, ids)
	var worlds: Array[Vector3] = []
	var centre := Vector3.ZERO
	for c in cells:
		centre += target.cell_center_world(c)
	centre /= float(n)
	for k in events:
		worlds.append(target.cell_center_world(cells[k]))
	var off := BuildUndo.offset_of(target)
	var packed := BuildUndo.pack(cells, off)
	var locals := _locals(cells)
	var pur := purse()
	var lost := _lost_items(cells, off)
	pur.pay(cost)
	var placed := target.place_cells(cells, ids, rots, paints)
	_tell_design(cells, off)
	_refit_lost(lost, pur)
	if placed < n:
		_give(pur, _cost_part(cost, float(n - placed) / float(n)))
		undo_log.reset(_kind())  # the record would not match what is on the grid
	elif placed > 0:
		_record_place(packed, ids, rots, paints, cost)
	if placed > 0:
		changed_rots = BuildPieces.codes_of(ids, rots)
		cells_changed.emit("place", target, locals, ids)
		if events.size() == 1 and n > 2:
			edited.emit("place", centre, ids[events[0]])
		else:
			for j in events.size():
				edited.emit("place", worlds[j], ids[events[j]])
	return CmdResult.success({"placed": placed, "cost": cost.duplicate(), "target": "ship" if target_is_ship() else "station"})


## The cells that really go when `cells` are removed (a cell of a module takes the whole module, plan Decision 1) and the
## refund: a plain block its cost, a module cell its share of the module cost, an orphan nothing.
## {"cells": Array[Vector3i], "refund": Dictionary, "anchors": Array[Vector3i]}.
func _removal_plan(cells: Array[Vector3i]) -> Dictionary:
	var g := target.grid
	var refund: Dictionary = {}
	var seen := {}
	var all_cells: Array[Vector3i] = []
	var anchors: Array[Vector3i] = []
	for c in cells:
		if seen.has(c):
			continue  # already part of a module found before: no anchor scan
		var id := g.get_at(c.x, c.y, c.z)
		var an := Modules.find_anchor(g, c)
		if an == Modules.NONE:
			seen[c] = true
			all_cells.append(c)
			if not Modules.is_filler(id):
				for item: String in Economy.cost_of(id):
					refund[item] = (refund.get(item, 0.0) as float) + (Economy.cost_of(id)[item] as float)
			continue
		if seen.has(an):
			continue
		var aid := g.get_at(an.x, an.y, an.z)
		var part := _cost_part(Economy.cost_of(aid), Modules.intact_fraction(g, an))
		for item: String in part:
			refund[item] = (refund.get(item, 0.0) as float) + (part[item] as float)
		for mc in Modules.module_cells(g, an):
			if not seen.has(mc):
				seen[mc] = true
				all_cells.append(mc)
		seen[an] = true
		anchors.append(an)
	return {"cells": all_cells, "refund": refund, "anchors": anchors}


func _remove_now(cells: Array[Vector3i]) -> CmdResult:
	if cells.is_empty():
		return CmdResult.fail("bad_args", "No cells to remove.")
	var g := target.grid
	var taken: Array[Vector3i] = []
	var core_seen := false
	var dup := {}
	for c in cells:
		if dup.has(c):
			continue
		dup[c] = true
		var id := g.get_at(c.x, c.y, c.z)
		if id == Blocks.CORE:
			core_seen = true
		elif id != 0:
			taken.append(c)
	if taken.is_empty():
		return CmdResult.fail("refused", "The core stays" if core_seen else "Nothing to clear")
	var plan := _removal_plan(taken)
	var all: Array[Vector3i] = plan["cells"]
	if target.would_disconnect_cells(all):
		return CmdResult.fail("refused", "That would split the structure")
	var events: Array[Vector3] = []
	var ev_ids: Array[int] = []
	var anchors: Array[Vector3i] = plan["anchors"]
	var spots: Array[Vector3i] = []
	if not anchors.is_empty() and anchors.size() <= 2:
		spots = anchors
	elif all.size() <= 2:
		spots = all
	else:
		spots.append(all[0])
	for c in spots:
		events.append(target.cell_center_world(c))
		ev_ids.append(g.get_at(c.x, c.y, c.z))
	var refund := plan["refund"] as Dictionary
	var step := _record_remove(all, refund)
	var off := BuildUndo.offset_of(target)
	var locals := _locals(all)
	if target_is_ship():
		_keep_reach()
	step.items = _items_out(all, purse())
	var old := target.remove_cells(all)
	_tell_design(all, off)
	var got := _give(purse(), refund, step)
	for item: String in got:
		step.delta[item] = got[item] as float
	removed_paints = step.paints
	changed_rots = BuildPieces.codes_of(step.ids, step.rots)
	cells_changed.emit("remove", target, locals, old)
	for j in events.size():
		edited.emit("remove", events[j], ev_ids[j])
	return CmdResult.success({"removed": all.size(), "refund": refund.duplicate(), "target": "ship" if target_is_ship() else "station"})


## Body-local centres of `cells` of the target. No script loop: an edit can be thousands of cells.
func _locals(cells: Array[Vector3i]) -> PackedVector3Array:
	var vs := target.voxel_size
	return Transform3D(Basis.from_scale(Vector3.ONE * vs), target.origin_offset + Vector3.ONE * (0.5 * vs)) * PackedVector3Array(cells)


func _paint_now(cells: Array[Vector3i], paint: int) -> CmdResult:
	if cells.is_empty():
		return CmdResult.fail("bad_args", "No cells to paint.")
	if not paint_usable(paint):
		return CmdResult.fail("refused", "Locked: " + paint_lock(paint))
	cells = Pieces.whole(target.grid, cells)   # a large piece has one colour
	var before := _paint_before(cells, paint)
	var n := target.set_paint(cells, paint)
	if n <= 0:
		return CmdResult.fail("refused", "Can't paint that")
	_tell_design(cells, BuildUndo.offset_of(target))
	_record_paint(before, paint)
	var changed: Array[Vector3i] = before["cells"]
	if not changed.is_empty():
		var colours := PackedByteArray()
		colours.resize(changed.size())
		colours.fill(clampi(paint, 0, Blocks.PAINT.size() - 1))
		changed_rots = BuildPieces.codes_at(target.grid, changed)
		cells_changed.emit("paint", target, _locals(changed), colours)
	return CmdResult.success({"painted": n, "paint": paint})


# --- replace ---------------------------------------------------------------------------------
## Every block of one kind becomes the selected block: the connected area, a box, or the whole body. The caller picks the
## cells, `build.replace` swaps whatever plain block or prop they hold; modules and the core are never touched.

## The command is registered here rather than with the other build commands, next to the code it runs.
func _register_commands() -> void:
	var main := get_parent() as Main
	var cmds := Commands.of(main) if main != null else null
	if cmds == null or cmds.has_command("build.replace"):
		return
	cmds.register("build.replace", {"level": "L1", "summary": "Turn the plain blocks and props in these cells into block `id` on the ship or the station: costs the difference, modules and the core stay (owner only).",
		"args": {"target": {"type": "enum", "required": true, "values": ["ship", "station"]}, "cells": {"type": "cells", "required": true},
			"id": {"type": "int", "required": true, "min": 1, "max": 255}}},
		UiCommands._v_build.bind(main), _x_replace)


func _x_replace(_seat: PlayerSession, args: Dictionary) -> CmdResult:
	return cmd_replace(args["target"] as String, UiCommands._cells_of(args["cells"] as Array), args["id"] as int)


func cmd_replace(kind: String, cells: Array[Vector3i], id: int) -> CmdResult:
	return _at_site(kind, func() -> CmdResult: return _replace_now(cells, id))


## Why Replace cannot put block `id` ("" = fine).
func replace_refusal(id: int) -> String:
	if id <= 0 or id >= Blocks.COUNT or id == Blocks.CORE or (is_unit(id) and not Blocks.is_prop(id)):
		return "Replace puts plain blocks and props, not modules"
	if not Economy.buildable(id):
		return "Not buildable"
	return lock_text(id) if is_locked(id) else ""


## A block Replace may take: not the core and no part of a module.
func _swappable(c: Vector3i) -> bool:
	var g := target.grid
	var id := g.get_at(c.x, c.y, c.z)
	if id == 0 or id == Blocks.CORE or Modules.is_filler(id) or (is_unit(id) and not Blocks.is_prop(id)):
		return false
	var a := Modules.find_anchor(g, c)
	return a == Modules.NONE or (a == c and Blocks.is_prop(id))


## The cells of the block kind at `hit`: the area connected to it (and to its mirror images), or all of the body.
func replace_cells(hit: Vector3i, scope: Replace) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	if target == null or not _swappable(hit):
		return out
	var g := target.grid
	var kind := g.get_at(hit.x, hit.y, hit.z)
	if scope == Replace.BODY:
		for i in g.cells.size():
			if g.cells[i] == kind and _swappable(g.coords(i)):
				out.append(g.coords(i))
		return out
	var seen := {}
	var queue: Array[Vector3i] = [hit]
	queue.append_array(_sym_images(hit))
	var at := 0
	while at < queue.size():
		var c := queue[at]
		at += 1
		if seen.has(c) or g.get_at(c.x, c.y, c.z) != kind or not _swappable(c):
			continue
		seen[c] = true
		out.append(c)
		for d in _DIRS:
			queue.append(c + d)
	return out


## The cells of block `kind` in the inclusive box [a, b] and its mirror images.
func replace_box(a: Vector3i, b: Vector3i, kind: int) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var seen := {}
	for bx in _sym_boxes(a, b):
		if BuildMode._volume(bx[0] as Vector3i, bx[1] as Vector3i) > BOX_WALK_MAX:
			return [] as Array[Vector3i]
		for c in _walk_box(bx[0] as Vector3i, bx[1] as Vector3i, false):
			if not seen.has(c) and target.grid.get_at(c.x, c.y, c.z) == kind and _swappable(c):
				seen[c] = true
				out.append(c)
	return out


## What replacing `cells` with `id` takes, the same for the preview and the command: {"why" (refusal or ""), "text" (count
## and price), "cells", "ids", "rots", "paints" (the new blocks), "pay", "gain" (item -> units, the difference)}.
func replace_plan(cells: Array[Vector3i], id: int) -> Dictionary:
	var plan := {"why": replace_refusal(id), "text": "", "cells": [] as Array[Vector3i], "ids": PackedByteArray(),
		"rots": PackedByteArray(), "paints": PackedByteArray(), "pay": {}, "gain": {}}
	if (plan["why"] as String) != "" or target == null or station == null:
		return plan
	var g := target.grid
	var take: Array[Vector3i] = []
	var already := false
	for c in Pieces.whole(g, cells):   # a large piece changes as a whole
		if not _swappable(c):
			continue
		if g.get_at(c.x, c.y, c.z) == id:
			already = true
		else:
			take.append(c)
	if take.is_empty():
		plan["why"] = "Already %s" % block_label(id) if already else "Nothing to replace there"
		return plan
	if take.size() > Tuning.g().build_max_cells:
		plan["why"] = "Too many cells: %d (limit %d)" % [take.size(), Tuning.g().build_max_cells]
		return plan
	var ids := PackedByteArray()
	var rots := PackedByteArray()
	var paints := PackedByteArray()
	var seen := {}
	for c in take:
		var i := g.index(c.x, c.y, c.z)
		var old := g.cells[i]
		var rot := g.rot[i]
		seen[c] = true
		ids.append(id)
		# Shape, rotation and paint stay where the new block has them.
		var keep := (Pieces.takes(id) and Pieces.takes(old)) or (Blocks.is_prop(id) and Blocks.is_prop(old))
		rots.append(rot if keep and Pieces.allows(id, rot) else 0)
		paints.append(g.paint[i] if Blocks.PAINTABLE[id] else 0)
	var cost := plan_cost(take, ids, rots)
	var back := _removal_plan(take)["refund"] as Dictionary
	var pay := {}
	var gain := {}
	for item: String in Economy.ITEMS:
		var v := (cost.get(item, 0.0) as float) - (back.get(item, 0.0) as float)
		if v > 0.0001:
			pay[item] = v
		elif v < -0.0001:
			gain[item] = -v
	var text := "Replace %d with %s" % [take.size(), block_label(id)]
	if not site.free_build:
		if not pay.is_empty():
			text += ": " + Economy.cost_text(pay)
		if not gain.is_empty():
			text += ", gives back " + Economy.cost_text(gain)
	var why := purse().short_of(pay)
	if why == "":
		why = _room_refusal(purse(), pay, gain)
	plan["why"] = why
	plan["text"] = text
	plan["cells"] = take
	plan["ids"] = ids
	plan["rots"] = rots
	plan["paints"] = paints
	plan["pay"] = pay
	plan["gain"] = gain
	return plan


## Why what comes back would not fit where it goes ("" = it fits).
func _room_refusal(pur: BuildPurse, pay: Dictionary, gain: Dictionary) -> String:
	if site.free_build or gain.is_empty():
		return ""
	if pur.is_hold():
		var more := 0.0
		for item: String in gain:
			more += gain[item] as float
		for item: String in pay:
			more -= pay[item] as float   # what is paid leaves the hold first
		return "Cargo hold too small for what comes back (%d more units)" % ceili(more - player.goods_room()) if more > player.goods_room() + 0.001 else ""
	for item: String in gain:
		if pur.stored(item) + (gain[item] as float) > site.capacity() + 0.001:
			return "Station storage full: no room for the %s that comes back" % (Economy.ITEM_NAME[item] as String)
	return ""


func _replace_now(cells: Array[Vector3i], id: int) -> CmdResult:
	var plan := replace_plan(cells, id)
	if (plan["why"] as String) != "":
		return CmdResult.fail("refused", plan["why"] as String)
	var take: Array[Vector3i] = plan["cells"]
	var g := target.grid
	var e := BuildUndo.Entry.new()
	e.op = BuildUndo.Op.SWAP
	e.cells = BuildUndo.pack(take, BuildUndo.offset_of(target))
	for c in take:
		var i := g.index(c.x, c.y, c.z)
		e.ids.append(g.cells[i])
		e.rots.append(g.rot[i])
		e.paints.append(g.paint[i])
	e.ids_after = plan["ids"]
	e.rots_after = plan["rots"]
	e.paints_after = plan["paints"]
	var pur := purse()
	var pay := plan["pay"] as Dictionary
	for item: String in pay:
		e.delta[item] = -(pay[item] as float)
	e.from_hold = pur.is_hold()
	e.site = _payer(pur)
	e.label = "%d replaced" % take.size()
	pur.pay(pay)
	_own(pay, e)
	_swap(take, e.ids_after, e.rots_after, e.paints_after)
	var got := _give(pur, plan["gain"] as Dictionary, e)
	for item: String in got:
		e.delta[item] = got[item] as float
	undo_log.record(_kind(), target, e)
	return CmdResult.success({"replaced": take.size(), "cost": pay.duplicate(), "refund": got, "target": _kind()})


## Puts other blocks into filled cells: out and in again through the body's own operations, so journal and mirrors see it.
func _swap(cells: Array[Vector3i], ids: PackedByteArray, rots: PackedByteArray, paints: PackedByteArray) -> void:
	var off := BuildUndo.offset_of(target)
	var locals := _locals(cells)
	var centre := Vector3.ZERO
	for c in cells:
		centre += target.cell_center_world(c)
	var anchor := target.anchor
	if target_is_ship():
		_keep_reach()
	target.remove_cells(cells)
	target.place_cells(cells, ids, rots, paints)
	target.anchor = anchor   # removing the anchor cell forgets it; it holds a block again
	_tell_design(cells, off)
	changed_rots = BuildPieces.codes_of(ids, rots)
	cells_changed.emit("place", target, locals, ids)
	edited.emit("place", centre / float(cells.size()), ids[0])


## Turns `cells` into the selected block through `build.replace` and says what happened. Returns blocks replaced.
func replace_blocks(cells: Array[Vector3i]) -> int:
	if target == null or station == null:
		return 0
	var id := selected_block()
	var why := replace_refusal(id)
	if why == "" and cells.is_empty():
		why = "Nothing to replace there"
	if why != "":
		_say(why, false)
		return 0
	var kind := _kind()
	var r := _submit("build.replace", {"target": kind, "cells": _cell_lists(cells), "id": id},
		func() -> CmdResult: return cmd_replace(kind, cells, id))
	if not r.ok:
		_say(r.reason, false)
		return 0
	var n := r.data["replaced"] as int
	_say("Replaced %d with %s" % [n, block_label(id)], true)
	return n


## Shift: the whole body at once. Else a drag starts: let go on the same cell for the area, further for a box.
func _replace_click(every: bool) -> void:
	if pick_info.is_empty():
		_say("No target under the cursor", false)
		_feedback_denied()
		return
	var hit: Vector3i = pick_info["hit"]
	if every:
		if replace_blocks(replace_cells(hit, Replace.BODY)) == 0:
			_feedback_denied()
		return
	_replace_kind = target.grid.get_at(hit.x, hit.y, hit.z)
	_box_begin(4)


## Highlights what a replace would take and says count and price beside the cursor. `what` names the cells for the cache;
## the price is looked at again a few times a second, the storage changes under it.
func _show_replace(what: Array, find: Callable) -> void:
	var key: Array = [what, selected_block(), _edit_serial, target.get_instance_id(), _sym_key()]
	var fresh := key != _replace_key
	if fresh:
		_replace_key = key
		_replace_cells = find.call()
	if fresh or Time.get_ticks_msec() - _replace_msec > 250:
		_replace_msec = Time.get_ticks_msec()
		_replace_view = replace_plan(_replace_cells, selected_block())
	var why := _replace_view["why"] as String
	ghost_reason = why if why != "" else _replace_view["text"] as String
	ghost_good = why == ""
	var shown := _replace_view["cells"] as Array[Vector3i]
	_ghost.show_cells(target, shown if not shown.is_empty() else _replace_cells, why == "", hash(key))


# --- undo / redo (docs/plan-builder-1.md P1) -------------------------------------------------------
## Every successful build.place / build.remove / build.paint leaves one step in `undo_log` (per target). `build.undo` and
## `build.redo` are commands like the edits: the same validate step (owner, dock range, shipyard), and the execute
## side below checks again that the cells still hold what the step expects, that nothing blocks them and that the
## storage can pay. A refused step changes nothing, not even the log. Storage moves by the exact amounts the step
## recorded, so undo and redo return every item to where it was.

static func _padded(a: PackedByteArray, n: int) -> PackedByteArray:
	var out := a.duplicate()
	if out.size() < n:
		out.resize(n)  # fills with 0
	return out


func _record_place(packed: PackedInt32Array, ids: PackedByteArray, rots: PackedByteArray, paints: PackedByteArray, cost: Dictionary) -> void:
	var n := ids.size()
	var e := BuildUndo.Entry.new()
	e.op = BuildUndo.Op.PLACE
	e.cells = packed
	e.ids = ids.duplicate()
	e.rots = _padded(rots, n)
	e.paints = _padded(paints, n)
	for item: String in cost:
		e.delta[item] = -(cost[item] as float)
	e.from_hold = purse().is_hold()
	e.site = _payer(purse())
	e.label = "%d placed" % n
	_own(cost, e)
	undo_log.record(_kind(), target, e)


## A station keeps its design (creative): it hears of every build edit. `cells` and `off` are from before the edit.
func _tell_design(cells: Array[Vector3i], off: Vector3i) -> void:
	var st := target as Station
	if st == null or st != site or st.design.is_empty():
		return
	var stable: Array[Vector3i] = []
	for c in cells:
		stable.append(c + off)
	st.design_edited(stable)


## Called before the cells go: the step needs what they hold now.
func _record_remove(cells: Array[Vector3i], refund: Dictionary) -> BuildUndo.Entry:
	var g := target.grid
	var e := BuildUndo.Entry.new()
	e.op = BuildUndo.Op.REMOVE
	e.cells = BuildUndo.pack(cells, BuildUndo.offset_of(target))
	for c in cells:
		var i := g.index(c.x, c.y, c.z)
		e.ids.append(g.cells[i])
		e.rots.append(g.rot[i])
		e.paints.append(g.paint[i])
	for item: String in refund:
		e.delta[item] = refund[item] as float
	e.from_hold = purse().is_hold()
	e.site = _payer(purse())
	e.label = "%d removed" % cells.size()
	undo_log.record(_kind(), target, e)
	return e


## The paintable cells among `cells` whose colour is not `paint` yet: {"cells": Array[Vector3i], "old": PackedByteArray}.
func _paint_before(cells: Array[Vector3i], paint: int) -> Dictionary:
	var g := target.grid
	var p := clampi(paint, 0, Blocks.PAINT.size() - 1)
	var out: Array[Vector3i] = []
	var old := PackedByteArray()
	for c in cells:
		var id := g.get_at(c.x, c.y, c.z)
		if id == 0 or not Blocks.PAINTABLE[id]:
			continue
		var cur := g.paint[g.index(c.x, c.y, c.z)]
		if cur == p:
			continue
		out.append(c)
		old.append(cur)
	return {"cells": out, "old": old}


func _record_paint(before: Dictionary, paint: int) -> void:
	var cells: Array[Vector3i] = before["cells"]
	if cells.is_empty():
		return
	var old := before["old"] as PackedByteArray
	var e := BuildUndo.Entry.new()
	e.op = BuildUndo.Op.PAINT
	e.cells = BuildUndo.pack(cells, BuildUndo.offset_of(target))
	e.paints = old
	e.paints_after = PackedByteArray()
	e.paints_after.resize(cells.size())
	e.paints_after.fill(clampi(paint, 0, Blocks.PAINT.size() - 1))
	e.label = "%d painted" % cells.size()
	undo_log.record(_kind(), target, e)


func cmd_undo(kind: String) -> CmdResult:
	return _at_site(kind, func() -> CmdResult: return _step_now(false))


func cmd_redo(kind: String) -> CmdResult:
	return _at_site(kind, func() -> CmdResult: return _step_now(true))


## Steps available on the current target (for the panel and tests).
func undo_steps() -> int:
	return undo_log.undo_count(_kind(), target)


func redo_steps() -> int:
	return undo_log.redo_count(_kind(), target)


func _step_now(forward: bool) -> CmdResult:
	var h := undo_log.history(_kind(), target)
	var list := h.redo if forward else h.undo
	if list.is_empty():
		return CmdResult.fail("refused", "Nothing to redo" if forward else "Nothing to undo")
	var e := list[list.size() - 1]
	var r := _apply_step(e, forward)
	if not r.ok:
		return r
	list.pop_back()
	(h.undo if forward else h.redo).append(e)
	r.data["steps_left"] = h.redo.size() if forward else h.undo.size()
	return r


## Runs step `e` forward (redo, or the edit itself) or backward (undo). Checks first, changes after.
func _apply_step(e: BuildUndo.Entry, forward: bool) -> CmdResult:
	var cells := BuildUndo.unpack(e, BuildUndo.offset_of(target))
	var n := cells.size()
	var g := target.grid
	var kind := "ship" if target_is_ship() else "station"
	if e.op == BuildUndo.Op.PAINT:
		var expect := e.paints if forward else e.paints_after
		var want := e.paints_after if forward else e.paints
		for k in n:
			var c := cells[k]
			if g.get_at(c.x, c.y, c.z) == 0 or g.paint[g.index(c.x, c.y, c.z)] != expect[k]:
				return CmdResult.fail("refused", "The blocks changed since: can't %s" % ("redo" if forward else "undo"))
		var groups := {}  # paint value -> Array[Vector3i]
		for k in n:
			if not groups.has(want[k]):
				var fresh: Array[Vector3i] = []
				groups[want[k]] = fresh
			(groups[want[k]] as Array[Vector3i]).append(cells[k])
		for pv: int in groups:
			target.set_paint(groups[pv] as Array[Vector3i], pv)
		_tell_design(cells, BuildUndo.offset_of(target))
		changed_rots = BuildPieces.codes_at(target.grid, cells)
		cells_changed.emit("paint", target, _locals(cells), want)
		return CmdResult.success({"label": e.label, "cells": n, "target": kind})
	var change := {}
	for item: String in e.delta:
		change[item] = (e.delta[item] as float) * (1.0 if forward else -1.0)
	var pay := {}
	var gain := {}
	for item: String in change:
		var v := change[item] as float
		if v < 0.0:
			pay[item] = -v
		elif v > 0.0:
			gain[item] = v
	# What one station's storage paid is never moved into another's (another outpost, a jump since).
	if e.site != 0 and e.site != site.get_instance_id():
		return CmdResult.fail("refused", "Paid at another station: can't %s" % ("redo" if forward else "undo"))
	var adding := (e.op == BuildUndo.Op.PLACE) == forward
	var gone := false   # an item of the step is not to be had any more
	# Back to the purse that paid; the station's out of reach (a jump since): into the purse in use now.
	var pur := BuildPurse.hold(site, player) if e.from_hold else purse()
	if e.op == BuildUndo.Op.SWAP:
		var ids := e.ids if forward else e.ids_after
		var rots := e.rots if forward else e.rots_after
		var paints := e.paints if forward else e.paints_after
		for k in n:
			var c := cells[k]
			var i := g.index(c.x, c.y, c.z)
			if g.get_at(c.x, c.y, c.z) == 0 or g.cells[i] != ids[k] or g.rot[i] != rots[k] or g.paint[i] != paints[k]:
				return CmdResult.fail("refused", "The blocks changed since: can't %s" % ("redo" if forward else "undo"))
		var why := pur.short_of(pay)
		if why == "":
			why = _room_refusal(pur, pay, gain)
		if why != "":
			return CmdResult.fail("refused", why)
		pur.pay(pay)
		_swap(cells, e.ids_after if forward else e.ids, e.rots_after if forward else e.rots, e.paints_after if forward else e.paints)
		_keep_arrived(e, _give(pur, gain), forward)
	elif adding:
		for c in cells:
			if g.get_at(c.x, c.y, c.z) != 0:
				return CmdResult.fail("refused", "Occupied: can't %s" % ("redo" if forward else "undo"))
		if _connected(cells).count(0) > 0:
			return CmdResult.fail("refused", "Not connected")
		# Without the ids: what stood there before may always come back, also on a ship past its hardpoint caps.
		var why := _budget(pay, n, false, cells, pur)
		if why != "":
			return CmdResult.fail("refused", why)
		if _cells_blocked(cells):
			return CmdResult.fail("refused", "Blocked")
		var centre := Vector3.ZERO
		for c in cells:
			centre += target.cell_center_world(c)
		centre /= float(n)
		pur.pay(pay)
		var off := BuildUndo.offset_of(target)
		var locals := _locals(cells)
		var placed := target.place_cells(cells, e.ids, e.rots, e.paints)
		_tell_design(cells, off)
		gone = not _items_back(e.items, pur)
		_keep_arrived(e, _give(pur, gain), forward)
		if placed != n:
			undo_log.reset(_kind())  # cannot happen after the checks; if it does, the log is not to be trusted
		changed_rots = BuildPieces.codes_of(e.ids, e.rots)
		cells_changed.emit("place", target, locals, e.ids)
		edited.emit("place", centre, e.ids[0])
	else:
		for k in n:
			var c := cells[k]
			var i := g.index(c.x, c.y, c.z)
			if g.cells[i] != e.ids[k] or g.rot[i] != e.rots[k] or g.paint[i] != e.paints[k]:
				return CmdResult.fail("refused", "The blocks changed since: can't %s" % ("redo" if forward else "undo"))
		if target.would_disconnect_cells(cells):
			return CmdResult.fail("refused", "That would split the structure")
		var spot := target.cell_center_world(cells[0])
		var first_id := e.ids[0]
		var off := BuildUndo.offset_of(target)
		var locals := _locals(cells)
		e.items = _items_out(cells, pur)
		target.remove_cells(cells)
		_tell_design(cells, off)
		_keep_arrived(e, _give(pur, gain), forward)
		pur.pay(pay)
		removed_paints = e.paints
		changed_rots = BuildPieces.codes_of(e.ids, e.rots)
		cells_changed.emit("remove", target, locals, e.ids)
		edited.emit("remove", spot, first_id)
	e.from_hold = pur.is_hold()
	e.site = _payer(pur)
	_replay_debt(e, forward)
	_note_health()   # a patch taken back is a hole again: that is no attack
	var data := {"label": e.label, "cells": n, "target": kind}
	if gone:
		data["note"] = ITEM_GONE
	return CmdResult.success(data)


## Items of shot-off parts whose place is among the empty `cells`, by stable cell: the ship's design and the raid reports
## of the station remember them.
func _lost_items(cells: Array[Vector3i], off: Vector3i) -> Dictionary:
	var out := {}
	if target_is_ship():
		var ship := target as Ship
		if ship.design != null and not ship.design.items.is_empty():
			for c in cells:
				if ship.design.items.has(c):
					out[c + off] = ship.design.items[c]
		return out
	var log := _raid_log()
	if log != null and target == station:
		var held := RaidReport.held_items(log.reports)
		if not held.is_empty():
			for c in cells:
				if held.has(c + off):
					out[c + off] = held[c + off]
	return out


## Building the same part there again brings its item back like a repair does; another block sends the item to the storage.
func _refit_lost(lost: Dictionary, pur: BuildPurse) -> void:
	if lost.is_empty():
		return
	var off := BuildUndo.offset_of(target)
	for at: Vector3i in lost:
		var c := at - off
		if target.grid.get_at(c.x, c.y, c.z) == 0:
			continue   # not placed: it stays remembered
		if target.fit_item(c, lost[at] as String) != "":
			Fitting.stow(pur, lost[at] as String, site, player)
		if not target_is_ship():
			RaidReport.drop_item(_raid_log().reports, at)


func _raid_log() -> RaidLog:
	var main := get_parent() as Main
	return main.raid_log if main != null else null


## Takes the items off the parts among `cells` into `pur`, before the parts go; returns them by stable cell.
func _items_out(cells: Array[Vector3i], pur: BuildPurse) -> Dictionary:
	var out := {}
	if target.grid.items.is_empty():
		return out
	var off := BuildUndo.offset_of(target)
	for c in cells:
		var id := target.take_item(c)
		if id != "":
			Fitting.stow(pur, id, site, player)
			out[c + off] = id
	return out


## Fits `items` (stable cell -> id) on parts just put back, each out of `pur` first. False when one is not there any more:
## that part stays the standard one.
func _items_back(items: Dictionary, pur: BuildPurse) -> bool:
	var all := true
	var off := BuildUndo.offset_of(target)
	for at: Vector3i in items:
		var id := items[at] as String
		if not Fitting.unstow(pur, id, site, player):
			all = false
		elif target.fit_item(at - off, id) != "":
			Fitting.stow(pur, id, site, player)
			all = false
	return all


# --- the fitted part ---------------------------------------------------------------------------

## Grid cell of the part the panel shows items for, `Modules.NONE` for none (also when that part is gone).
func selected_mount() -> Vector3i:
	if _mount_sel == Modules.NONE or target == null:
		return Modules.NONE
	var c := _mount_sel - BuildUndo.offset_of(target)
	return c if Fitting.mount_at(target, c) == c else Modules.NONE


## Selects the part cell `c` belongs to; a cell that carries no items selects nothing.
func select_mount(c: Vector3i) -> bool:
	if c.x < 0:
		_mount_sel = Modules.NONE
		return false
	var at := Fitting.mount_at(target, c)
	_mount_sel = Modules.NONE if at == Modules.NONE else at + BuildUndo.offset_of(target)
	return at != Modules.NONE


## The own station the ship is docked at: then items come from and go to its storage.
func docked_home() -> Station:
	var main := get_parent() as Main
	return main.own_station(main.docked_at) if main != null else null


## Fits item `id` on the selected part, or takes its item off with `id` "". Says what happened.
func exchange_item(id: String) -> bool:
	var at := selected_mount()
	if at == Modules.NONE:
		return false
	var cmd := "item_fit" if id != "" else "item_take"
	var args := {"target": _kind(), "cells": _cell_lists([at])}
	if id != "":
		args["id"] = id
	var r := _submit(cmd, args, func() -> CmdResult:
		var why := Fitting.fit(target, at, id, player, docked_home()) if id != "" else Fitting.take(target, at, player, docked_home())
		return CmdResult.success() if why == "" else CmdResult.fail("refused", why))
	if not r.ok:
		_say(r.reason, false)
		return false
	_say("Fitted: %s" % Items.title(id) if id != "" else "Taken off", true)
	return true


## The step back takes exactly what arrived, not what did not fit.
func _keep_arrived(e: BuildUndo.Entry, got: Dictionary, forward: bool) -> void:
	for item: String in got:
		e.delta[item] = (got[item] as float) * (1.0 if forward else -1.0)


## Undo (or redo) one step of the current target through the command layer; says what happened. True when it went through.
func step_history(forward: bool) -> bool:
	if target == null or station == null:
		return false
	var kind := _kind()
	var r: CmdResult
	if forward:
		r = _submit("build.redo", {"target": kind}, func() -> CmdResult: return cmd_redo(kind))
	else:
		r = _submit("build.undo", {"target": kind}, func() -> CmdResult: return cmd_undo(kind))
	if not r.ok:
		_say(r.reason, false)
		return false
	var note := r.data.get("note", "") as String
	if note != "":
		_say(note, false)
	else:
		_say("%s: %s" % ["Redone" if forward else "Undone", r.data.get("label", "") as String], true)
	return true


## What `ids` at `cells` cost: every plain block and every module anchor its price (a module whose kit is in storage
## takes the kit instead, kits first); module fillers and the other cells of an anchor's footprint nothing.
func plan_cost(cells: Array[Vector3i], ids: PackedByteArray, rots: PackedByteArray) -> Dictionary:
	var owned := {}
	for k in cells.size():
		if Modules.is_anchor(ids[k]):
			for o in Modules.footprint(ids[k], rots[k] if k < rots.size() else 0):
				owned[cells[k] + o] = true
	var charged := {}  # id -> number of cells that cost something
	for k in cells.size():
		var id := ids[k]
		if Modules.is_filler(id) or (not owned.is_empty() and owned.has(cells[k]) and not Modules.is_anchor(id)):
			continue
		charged[id] = (charged.get(id, 0) as int) + 1
	var cost: Dictionary = {}
	var kits_left := {}  # kit item -> kits still in storage for this batch
	for idv: Variant in charged:
		var cid := idv as int
		var cc := Economy.cost_of(cid)
		var n_id := charged[idv] as int
		var kit := Economy.kit_item(cid)
		if kit != "" and station != null:
			var have := kits_left.get(kit, floorf(purse().amount(kit) + 0.0001)) as float
			var use := minf(have, float(n_id))
			kits_left[kit] = have - use
			if use > 0.0:
				cost[kit] = (cost.get(kit, 0.0) as float) + use
				n_id -= int(use)
		for item: String in cc:
			cost[item] = (cost.get(item, 0.0) as float) + (cc[item] as float) * float(n_id)
	var share := _standing_share(cells, ids, owned)
	for item: String in share:
		cost[item] = (cost.get(item, 0.0) as float) + (share[item] as float)
	return cost


## The price of module sockets rebuilt next to their standing anchor (repair of a damaged module, P6b): each such filler
## cell is worth 1/footprint of the anchor's price, the share `RaidReport.price` counts for a lost socket. Fillers placed
## together with their anchor (`owned`) stay free, a filler with no anchor in the grid stays free as before.
func _standing_share(cells: Array[Vector3i], ids: PackedByteArray, owned: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	if target == null or target.grid == null:
		return out
	var g := target.grid
	var r := Modules.max_extent()
	for k in cells.size():
		var id := ids[k]
		if not Modules.is_filler(id) or owned.has(cells[k]):
			continue
		var c := cells[k]
		var found := false
		for z in range(maxi(c.z - r, 0), mini(c.z + r, g.sz - 1) + 1):
			for y in range(maxi(c.y - r, 0), mini(c.y + r, g.sy - 1) + 1):
				for x in range(maxi(c.x - r, 0), mini(c.x + r, g.sx - 1) + 1):
					var i := g.index(x, y, z)
					var aid := g.cells[i]
					if aid == 0 or not Modules.is_anchor(aid):
						continue
					var offs := Modules.footprint(aid, g.rot[i])
					var fids := Modules.footprint_ids(aid)
					var d := c - Vector3i(x, y, z)
					for j in offs.size():
						if offs[j] == d and fids[j] == id:
							var ac := Economy.cost_of(aid)
							for item: String in ac:
								out[item] = (out.get(item, 0.0) as float) + (ac[item] as float) / float(maxi(fids.size(), 1))
							found = true
							break
					if found:
						break
				if found:
					break
			if found:
				break
	return out


## Cells of the inclusive box that are empty (`want_empty`) or taken, in z, y, x order. Rows inside the
## grid are counted natively and skipped when they hold none; cells outside the grid count as empty.
func _walk_box(mn: Vector3i, mx: Vector3i, want_empty: bool) -> Array[Vector3i]:
	var g := target.grid
	var out: Array[Vector3i] = []
	var x_in := mn.x >= 0 and mx.x < g.sx
	for z in range(mn.z, mx.z + 1):
		for y in range(mn.y, mx.y + 1):
			if x_in and y >= 0 and y < g.sy and z >= 0 and z < g.sz:
				var i0 := g.index(mn.x, y, z)
				var len := mx.x - mn.x + 1
				var zeros := g.cells.slice(i0, i0 + len).count(0)
				if zeros == (len if not want_empty else 0):
					continue
				for x in range(mn.x, mx.x + 1):
					if (g.cells[i0 + x - mn.x] == 0) == want_empty:
						out.append(Vector3i(x, y, z))
			else:
				for x in range(mn.x, mx.x + 1):
					if (g.get_at(x, y, z) == 0) == want_empty:
						out.append(Vector3i(x, y, z))
	return out


## Number of empty cells in the inclusive box (outside the grid counts as empty), without listing them.
func _count_empty(mn: Vector3i, mx: Vector3i) -> int:
	var g := target.grid
	var lo := mn.max(Vector3i.ZERO)
	var hi := mx.min(Vector3i(g.sx - 1, g.sy - 1, g.sz - 1))
	var taken := 0
	if lo.x <= hi.x and lo.y <= hi.y and lo.z <= hi.z:
		var len := hi.x - lo.x + 1
		for z in range(lo.z, hi.z + 1):
			for y in range(lo.y, hi.y + 1):
				var i0 := g.index(lo.x, y, z)
				taken += len - g.cells.slice(i0, i0 + len).count(0)
	return _volume(mn, mx) - taken


static func _volume(mn: Vector3i, mx: Vector3i) -> int:
	var d := mx - mn + Vector3i.ONE
	return d.x * d.y * d.z


## Fills the inclusive box (and its mirror images) with block `id` (plain blocks and props). Only cells that connect to the body
## through existing or placed cells are placed; islands are skipped and counted in the message. One payment,
## nothing at all when over the cell cap or the ship size cap, or unaffordable. Returns cells placed.
func fill_box(a: Vector3i, b: Vector3i, id: int) -> int:
	if target == null or station == null:
		return 0
	return _commit_plan(BuildPlan.box(self, a, b, id, stepper.piece if Pieces.takes(id) else 1))


## Builds the cells of `plan` as one command; 0 and the reason in `message` when it is refused.
func _commit_plan(plan: BuildPlan) -> int:
	if plan.why != "":
		_say(plan.why, false)
		return 0
	var note := plan.skipped_text()
	return _commit(plan.cells, plan.ids, plan.rots, plan.paints, plan.cost, "Filled", ", " + note if note != "" else "", plan.id)


## Clears the inclusive box and its mirror images (CORE stays). Refund: a plain block its cost, a module cell its share of the
## module cost, an orphan nothing. Refused when the body would split. Returns cells removed.
func clear_box(a: Vector3i, b: Vector3i) -> int:
	if target == null or station == null:
		return 0
	var plan := BuildPlan.clearing(self, a, b)
	if plan.why != "":
		_say(plan.why, false)
		return 0
	var r := _submit_remove(plan.cells)
	if not r.ok:
		_say(r.reason, false)
		return 0
	var removed := r.data["removed"] as int
	_say("Cleared %d cells" % removed, true)
	return removed


## Copies the inclusive box into a clip (whole modules only); null when empty or too large.
func copy_box(a: Vector3i, b: Vector3i) -> VoxelClip:
	if target == null:
		return null
	var mn := a.min(b)
	var mx := a.max(b)
	var clip := VoxelClip.from_region(target.grid, mn, mx)
	if clip == null:
		_say("Selection too large (limit %d per side)" % VoxelClip.MAX_DIM, false)
		return null
	if clip.count() == 0:
		_say("Nothing to copy there", false)
		return null
	clip.voxel_size = target.voxel_size
	clip.kind = _kind()
	_say("Copied %d cells (%dx%dx%d)" % [clip.count(), clip.size.x, clip.size.y, clip.size.z], true)
	return clip


## Pastes `clip` with its min corner at `origin`. A module whose footprint hits a taken cell is left out
## whole, taken plain cells are skipped, islands (not connected to the body through placed or existing
## cells) are skipped and counted. One payment for what is placed; nothing at all when over the cell cap
## or the ship size cap, locked, or unaffordable. Returns cells placed.
func paste_at(origin: Vector3i, clip: VoxelClip) -> int:
	if target == null or station == null:
		return 0
	var plan := _paste_plan(origin, clip)
	if (plan["error"] as String) != "":
		_say(plan["error"] as String, false)
		return 0
	var pc: Array[Vector3i] = plan["cells"]
	var placed := _commit(pc, plan["ids"] as PackedByteArray, plan["rots"] as PackedByteArray, plan["paints"] as PackedByteArray,
		plan["cost"] as Dictionary, "Pasted", plan["note"] as String, plan["id"] as int)
	# Cells stay cells across block sizes; the message says how big that came out.
	var scale := target.voxel_size / clip.voxel_size if clip.voxel_size > 0.0 else 1.0
	if placed > 0 and not is_equal_approx(scale, 1.0):
		var size := "%dx as large as" % roundi(scale) if scale > 1.0 else "%dx smaller than" % roundi(1.0 / scale)
		_say("Pasted %d blocks, %s saved%s" % [placed, size, plan["note"]], true)
	return placed


## Dry run of a paste: {"error": reason or "", "cells", "ids", "rots", "paints", "cost", "note", "id", "left_text" (what of the
## clip is not pasted: modules whose space is taken, taken cells, islands, locked blocks; "" when all of it goes in)}.
## Checks everything paste_at checks except the wallet, the cell cap and physics.
func _paste_plan(origin: Vector3i, clip: VoxelClip) -> Dictionary:
	var plan := {"error": "", "cells": [] as Array[Vector3i], "ids": PackedByteArray(), "rots": PackedByteArray(),
		"paints": PackedByteArray(), "cost": {}, "note": "", "id": 0, "left_text": ""}
	if clip == null or clip.count() == 0:
		plan["error"] = "Nothing to paste"
		return plan
	var g := target.grid
	var data := clip.cells_at(origin)
	var cells: Array[Vector3i] = data["cells"]
	var ids: PackedByteArray = data["ids"]
	var rots: PackedByteArray = data["rots"]
	var paints: PackedByteArray = data["paints"]
	_add_paste_images(clip, origin, cells, ids, rots, paints)
	var locked_ids := {}  # id -> true, blocks the player has not unlocked: their cells are skipped
	var first_lock := ""
	var first_lock_short := ""
	for id in _distinct(ids):
		# Blueprint files are untrusted: only ids with a price (plus module fillers) may be pasted. Any
		# priced id is fine on either body, so a copied ship part or old station hull pastes as it is.
		if not Economy.buildable(id) and not Modules.is_filler(id):
			plan["error"] = "%s can't be built" % block_label(id)
			return plan
		if Economy.buildable(id) and is_locked(id):
			locked_ids[id] = true
			if first_lock == "":
				first_lock = "%s (%s)" % [lock_text(id), block_label(id)]
				first_lock_short = lock_text(id).trim_prefix("Locked: ")
	var paint_locked := 0
	var first_paint_lock := ""
	for pv in _distinct(paints):
		if pv > 0 and not paint_usable(pv):
			paint_locked += 1
			if first_paint_lock == "":
				first_paint_lock = paint_lock(pv)
	if paint_locked > 0:
		# A locked colour is not a reason to refuse the whole blueprint: those cells get the default paint.
		for k in paints.size():
			if paints[k] > 0 and not paint_usable(paints[k]):
				paints[k] = 0
	var dropped := {}
	var modules_lost := 0
	var locked_cells := 0
	if not locked_ids.is_empty():
		for k in cells.size():
			if not locked_ids.has(ids[k]):
				continue
			locked_cells += 1
			if Modules.is_anchor(ids[k]):
				for o in Modules.footprint(ids[k], rots[k]):
					dropped[cells[k] + o] = true
			else:
				dropped[cells[k]] = true
	for k in cells.size():
		var id := ids[k]
		if locked_ids.has(id):
			continue
		if not Modules.is_anchor(id) or Modules.footprint_ids(id).size() <= 1:
			continue
		var hit := false
		for o in Modules.footprint(id, rots[k]):
			var c := cells[k] + o
			if g.get_at(c.x, c.y, c.z) != 0:
				hit = true
				break
		if hit:
			modules_lost += 1
			for o in Modules.footprint(id, rots[k]):
				dropped[cells[k] + o] = true
	var cand: Array[Vector3i] = []
	var cand_k := PackedInt32Array()
	var taken := 0
	for k in cells.size():
		var c := cells[k]
		if not dropped.is_empty() and dropped.has(c):
			continue
		if g.get_at(c.x, c.y, c.z) != 0:
			taken += 1
			continue
		cand.append(c)
		cand_k.append(k)
	if cand.is_empty():
		plan["error"] = first_lock if first_lock != "" else "Nothing fits there"
		return plan
	var flags := _connected(cand)
	var ok := PackedByteArray()
	ok.resize(cells.size())
	var n_ok := 0
	for j in cand.size():
		if flags[j] == 1:
			ok[cand_k[j]] = 1
			n_ok += 1
	if n_ok == 0:
		plan["error"] = "Not connected: %d cells skipped" % cand.size()
		return plan
	var pc: Array[Vector3i] = []
	var pi := PackedByteArray()
	var pr := PackedByteArray()
	var pp := PackedByteArray()
	for k in cells.size():
		if ok[k] == 0:
			continue
		pc.append(cells[k])
		pi.append(ids[k])
		pr.append(rots[k])
		pp.append(paints[k])
	var cost := plan_cost(pc, pi, pr)
	var note := ""
	var left_parts: Array[String] = []   # what of the clip does not get pasted, for the preview colour and its text
	var skipped := cand.size() - pc.size()
	if skipped > 0:
		note += ", %d skipped (not connected)" % skipped
		left_parts.append("%d skipped (not connected)" % skipped)
	if modules_lost > 0:
		note += ", %d module(s) left out (space taken)" % modules_lost
		left_parts.append("%d module(s) left out (space taken)" % modules_lost)
	if taken > 0:
		note += ", %d taken" % taken
		left_parts.append("%d taken" % taken)
	if locked_cells > 0:
		note += ", %d left out (locked: %s)" % [locked_cells, first_lock_short]
		left_parts.append("%d left out (locked: %s)" % [locked_cells, first_lock_short])
	if paint_locked > 0:
		note += ", default paint for %d locked colour(s) (%s)" % [paint_locked, first_paint_lock]
	plan["left_text"] = ", ".join(left_parts)
	plan["cells"] = pc
	plan["ids"] = pi
	plan["rots"] = pr
	plan["paints"] = pp
	plan["cost"] = cost
	plan["note"] = note
	plan["id"] = pi[0] if pi.size() > 0 else 0
	return plan


## Adds the mirror images of a paste to the batch (`cells` and friends, the clip's own cells first). The image of the clip is
## its `mirrored` clip with its box on the mirrored side, so modules come out turned the way the mirror turns them. A cell an
## earlier copy already holds is left out (a clip that straddles a plane meets itself); a module that touches such a cell is
## left out whole, so no half module is ever placed.
func _add_paste_images(clip: VoxelClip, origin: Vector3i, cells: Array[Vector3i], ids: PackedByteArray, rots: PackedByteArray, paints: PackedByteArray) -> void:
	var masks := _sym_masks()
	if masks.is_empty():
		return
	var held := {}
	for c in cells:
		held[c] = true
	var piv := _pivots(target)
	var last := origin + clip.size - Vector3i.ONE
	for m in masks:
		var o := _flip(origin, m, piv).min(_flip(last, m, piv))
		var img := _mirrored_clip(clip, m).cells_at(o)
		var ic: Array[Vector3i] = img["cells"]
		var ii: PackedByteArray = img["ids"]
		var ir: PackedByteArray = img["rots"]
		var ip: PackedByteArray = img["paints"]
		var unit := {}  # cell of a multi-cell module -> all cells of that module
		for k in ic.size():
			if Modules.is_anchor(ii[k]) and Modules.footprint_ids(ii[k]).size() > 1:
				var group: Array[Vector3i] = []
				for off in Modules.footprint(ii[k], ir[k]):
					group.append(ic[k] + off)
				for c in group:
					unit[c] = group
		var skip := {}
		for c in ic:
			if held.has(c):
				var grp: Array = unit.get(c, [])
				skip[c] = true
				for uc: Vector3i in grp:
					skip[uc] = true
		for k in ic.size():
			var c := ic[k]
			if skip.has(c):
				continue
			held[c] = true
			cells.append(c)
			ids.append(ii[k])
			rots.append(ir[k])
			paints.append(ip[k])


## `clip` mirrored across the planes in `mask`, kept per clipboard turn so the ghost and the plan share one mesh each.
func _mirrored_clip(clip: VoxelClip, mask: int) -> VoxelClip:
	if _mir_src != clip:
		_mir_src = clip
		_mir_clips.clear()
	if not _mir_clips.has(mask):
		_mir_clips[mask] = clip.mirrored(mask & 7).rotated_y(mask >> 3)
	return _mir_clips[mask] as VoxelClip


static func _distinct(ids: PackedByteArray) -> Array[int]:
	var seen := {}
	var out: Array[int] = []
	for v in ids:
		if not seen.has(v):
			seen[v] = true
			out.append(v)
	return out


## Paints cells with `paint_idx` (free; unpaintable cells ignored). Returns cells painted.
func paint_cells(cells: Array[Vector3i]) -> int:
	if target == null:
		return 0
	if not paint_usable(paint_idx):
		_say("Locked: " + paint_lock(paint_idx), false)
		return 0
	if cells.is_empty():
		return 0
	if mirror_active():
		var g := target.grid
		var all := Pieces.whole(g, cells)  # mirror every block of a piece, not only the one clicked
		var seen := {}
		for c in all:
			seen[c] = true
		for c: Vector3i in all.duplicate():
			for m in _sym_images(c):
				if not seen.has(m) and g.get_at(m.x, m.y, m.z) != 0:
					seen[m] = true
					all.append(m)
		cells = all
	var r := _submit("build.paint", {"target": _kind(), "cells": _cell_lists(cells), "paint": paint_idx},
		func() -> CmdResult: return cmd_paint(_kind(), cells, paint_idx))
	if not r.ok:
		_say(r.reason, false)
		return 0
	var n := r.data["painted"] as int
	_say("Painted %d" % n if n > 1 else "Painted", true)
	return n


## [min, max] inclusive cell box of the target's whole grid (for "save whole station/ship").
func target_bounds() -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	if target != null and target.grid != null:
		out.append(Vector3i.ZERO)
		out.append(Vector3i(target.grid.sx - 1, target.grid.sy - 1, target.grid.sz - 1))
	return out


# --- box drag ------------------------------------------------------------------------------------

## Where the ray from `from` along `dir` crosses the plane through the centres of layer `layer` of `body`
## on grid axis `axis`: {"cell": Vector3i} (axis component = layer), or {} when it never does.
static func ray_on_layer(body: VoxelBody, from: Vector3, dir: Vector3, axis: int, layer: int) -> Dictionary:
	var o := (body.to_local(from) - body.origin_offset) / body.voxel_size
	var d := body.global_transform.basis.inverse() * dir
	if absf(d[axis]) < 1e-5:
		return {}
	var t := (float(layer) + 0.5 - o[axis]) / d[axis]
	if t < 0.0:
		return {}
	var p := o + d * t
	var c := Vector3i(floori(p.x), floori(p.y), floori(p.z))
	c[axis] = layer
	return {"cell": c}


## Inclusive box of the running drag: the two corners in the layer plus the depth along the face normal
## (outward for fill, inward for clear and copy). `kind` is the drag's (3 = copy, which counts in blocks).
func box_bounds(kind := _box_kind) -> Array[Vector3i]:
	return _box_span(_box_start, _box_cur, _box_axis, _box_dir, 1 if kind >= 3 else piece_size(), _box_raster)


## The box from `start` to `cur` in the layer, the depth along `axis` towards `dir`. Counted in pieces of `n`, both corners
## round outwards to whole pieces on `raster`, or (NONE) on the raster that has `start` as a corner of its first piece.
func _box_span(start: Vector3i, cur: Vector3i, axis: int, dir: int, n: int, raster: Vector3i) -> Array[Vector3i]:
	var mn := start.min(cur)
	var mx := start.max(cur)
	if n > 1:
		var r := raster
		if r == Modules.NONE:
			for a in 3:
				r[a] = start[a] if cur[a] >= start[a] else start[a] - n + 1
		mn = r + BuildPieces.index(mn, r, n) * n
		mx = r + BuildPieces.index(mx, r, n) * n + Vector3i.ONE * (n - 1)
	var far := start[axis] + dir * (clampi(box_depth, 1, _depth_limit(n)) * n - 1)
	mn[axis] = mini(start[axis], far)
	mx[axis] = maxi(start[axis], far)
	return [mn, mx]


## The low corner of the large piece at `c`, whose raster a new one takes over (NONE on anything else).
func _raster_at(c: Vector3i) -> Vector3i:
	return Pieces.low_of(target.grid, c) if Pieces.code_at(target.grid, c) != 0 else Modules.NONE


func box_dragging() -> bool:
	return _box_kind != 0


func _box_begin(kind: int) -> void:
	if pick_info.is_empty():
		_say("No target under the cursor", false)
		_feedback_denied()
		return
	var n: Vector3i = pick_info["normal"]
	_box_axis = 0 if n.x != 0 else (1 if n.y != 0 else 2)
	var sgn := n[_box_axis]
	_box_start = pick_info["place"] if kind == 1 else pick_info["hit"]
	_box_dir = sgn if kind == 1 else -sgn
	_box_cur = _box_start
	_box_raster = _raster_at(pick_info["hit"] as Vector3i)
	_box_kind = kind
	place_normal = n


func _box_update() -> void:
	if _box_kind == 0 or not is_instance_valid(cam):
		return
	var r := BuildMode.ray_on_layer(target, cam.project_ray_origin(cursor), cam.project_ray_normal(cursor), _box_axis, _box_start[_box_axis])
	if r.is_empty():
		return
	var c: Vector3i = r["cell"]
	var n := 1 if _box_kind >= 3 else piece_size()
	@warning_ignore("integer_division")
	var reach := BOX_REACH if n == 1 else (BOX_REACH / n - 1) * n   # the box rounded to pieces stays within BOX_REACH
	for a in 3:
		if a != _box_axis:
			c[a] = clampi(c[a], _box_start[a] - reach, _box_start[a] + reach)
	_box_cur = c


func _box_end() -> void:
	var kind := _box_kind
	_box_kind = 0
	if kind == 0 or target == null:
		return
	var bb := box_bounds(kind)
	var done := 0
	match kind:
		1:
			done = fill_box(bb[0], bb[1], selected_block())
		2:
			done = clear_box(bb[0], bb[1])
		3:
			var clip := copy_box(bb[0], bb[1])
			if clip != null:
				set_clipboard(clip)
				done = clip.count()
		4:
			done = replace_blocks(replace_cells(_box_start, Replace.AREA) if _box_cur == _box_start
				else replace_box(bb[0], bb[1], _replace_kind))
	if done == 0:
		_feedback_denied()
	elif kind != 3 and Look.on():
		_box_rest = cursor


# --- ghost clips -------------------------------------------------------------------------------

## The clip of one module in orientation `rot` and the min corner offset from its anchor (cached).
func _unit_clip(id: int, rot: int) -> Dictionary:
	var key := id * 32 + rot
	if _unit_clips.has(key):
		return _unit_clips[key] as Dictionary
	var offs := Modules.footprint(id, rot)
	var fids := Modules.footprint_ids(id)
	var mn := Vector3i.ZERO
	var mx := Vector3i.ZERO
	for o in offs:
		mn = mn.min(o)
		mx = mx.max(o)
	var clip := VoxelClip.new()
	clip.size = mx - mn + Vector3i.ONE
	var n := clip.size.x * clip.size.y * clip.size.z
	clip.ids.resize(n)
	clip.rots.resize(n)
	clip.paints.resize(n)
	for k in offs.size():
		var c := offs[k] - mn
		var i := c.x + clip.size.x * (c.y + clip.size.y * c.z)
		clip.ids[i] = fids[k]
		clip.rots[i] = rot if k == 0 else 0
	var out := {"clip": clip, "min": mn}
	_unit_clips[key] = out
	return out


## Mirrors the clipboard about its own x (again: back).
func flip_paste() -> void:
	paste_flip = not paste_flip


## Turns the clipboard, as it is shown, a quarter about the body's x (`axis` 0) or z (2).
func tumble_paste(axis: int) -> void:
	var yawed := VoxelClip.axis_turn(1, paste_turns)
	var back := VoxelClip.axis_turn(1, -paste_turns)
	paste_tip = Modules.compose(back, Modules.compose(VoxelClip.axis_turn(axis, 1), Modules.compose(yawed, paste_tip)))


## The clipboard flipped, tumbled and turned (cached per clip and turns, so the ghost meshes it once).
func rotated_clipboard() -> VoxelClip:
	if clipboard == null:
		return null
	var turns := posmod(paste_turns, 4)
	var pose := turns + 4 * paste_tip + 4 * Modules.ORIENT_COUNT * int(paste_flip)
	if _rot_clip == null or _rot_src != clipboard or _rot_turns != pose:
		_rot_src = clipboard
		_rot_turns = pose
		var clip := clipboard.mirrored(1) if paste_flip else clipboard
		if paste_tip != 0:
			clip = clip.turned(paste_tip)
		_rot_clip = clip.rotated_y(turns)
	return _rot_clip


func _paste_click() -> void:
	if clipboard == null:
		_say(InputSetup.expand("Nothing copied yet ({build_tool_copy} copies a box)"), false)
		return
	if pick_info.is_empty():
		_say("No target under the cursor", false)
		_feedback_denied()
		return
	var clip := rotated_clipboard()
	var origin := VoxelClip.paste_origin(pick_info["place"] as Vector3i, pick_info["normal"] as Vector3i, clip.size)
	if paste_at(origin, clip) == 0:
		_feedback_denied()


func _paint_click(pick_colour: bool) -> void:
	if pick_info.is_empty():
		_say("No target under the cursor", false)
		_feedback_denied()
		return
	var hit: Vector3i = pick_info["hit"]
	if pick_colour:
		var picked := int(target.grid.paint[target.grid.index(hit.x, hit.y, hit.z)])
		if set_paint(picked):
			_say("Colour %d picked" % paint_idx if paint_idx > 0 else "Unpainted picked", true)
		return
	_start_drag(3)
