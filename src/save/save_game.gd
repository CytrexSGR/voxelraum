class_name SaveGame
extends Node
## Save and load of the GameState (docs/plan-world-1.md decision 6). Live nodes are the truth while running:
## `capture()` copies ship, home station and raid clock into `state`, `write` stores it as JSON (voxel arrays through
## `GridCodec`). Loading sets `Main.boot_state` and reloads the scene. Files `auto.json` (campaign autosave),
## `creative.json` (autosave of a creative game), `quick.json` and `quick_creative.json` (quick save of each kind),
## written to `.tmp` and renamed, the previous one kept as `.bak`.

const DIR := "user://saves/"
## The newest save as it was before "New game" on the title screen ("Load previous game").
const PREVIOUS_SLOT := "before_new_game"
## Tests point this to a scratch folder.
static var dir_override := ""
## What the last failed `read` / `write` complained about.
static var last_error := ""
## Why the last `autosave` / `quick_save` did nothing ("" = it wrote).
static var last_refusal := ""
## True when the last `read` had to use the `.bak` of a damaged file.
const BACKUP_NOTICE := "Save was damaged, loaded the previous one"
static var last_from_backup := false
## Said once after the next boot (the scene reload would swallow a hint on the title screen).
static var boot_notice := ""

## Filled from the parent `Main` on `_ready`; tests set them by hand.
var state: GameState
var ship: Ship
var station: Station
var raid: RaidDirector
var keeper: HomeKeeper
## P6: the last raid reports (saved with the home station).
var raid_log: RaidLog
var events: WorldEvents
var jump: JumpController

var _auto_t := 0.0
const CLEAR_STEP_M := 2.0   # how a ship loaded inside a rock moves out of it
const CLEAR_STEPS := 120
## Seconds the first R press stays armed.
const RESTART_CONFIRM_S := 8.0   # as long as its toast stays (Notifications LIFE_S)

var _restart_armed_s := 0.0
## Set once a write of this session succeeded (R then reloads that campaign, not an older file).
var _session_saved := false
var _ship_applied := false
var _station_applied := false
## The player was told that the lost station switched saving off.


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	get_tree().auto_accept_quit = false
	_bind()
	_apply_boot.call_deferred()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		autosave()
		get_tree().quit()


## The close button belongs to the game while there is one: a page that replaces it (the Inspector) closes as usual.
func _exit_tree() -> void:
	get_tree().auto_accept_quit = true


func _process(delta: float) -> void:
	_restart_armed_s = maxf(_restart_armed_s - delta, 0.0)
	_auto_t += delta
	if _auto_t >= Tuning.g().autosave_s:
		_auto_t = 0.0
		autosave()


## Takes ship, station and raid clock from the parent `Main` (later calls refresh what Main replaced).
func _bind() -> void:
	var m := get_parent() as Main
	if m == null:
		return
	state = m.state
	ship = m.player
	station = m.station
	raid = m.raid
	keeper = m.home_keeper
	raid_log = m.raid_log
	events = m.events
	jump = m.jump
	if events != null and not events.system_entered.is_connected(_on_system_entered):
		events.system_entered.connect(_on_system_entered)


## Main (or P1's `_build_ships`) may build the world from `restore_*` itself and set this to skip `_apply_boot`.
var boot_applied := false


## After `Main._ready`: puts what a loaded save holds beyond the blueprint into the live nodes (cargo, mode, position,
## storage, raid clock, pending raid results). Only when the body's origin offset differs from the saved one (a
## body that grew) the body is set up again from the snapshot.
func _apply_boot() -> void:
	if boot_applied:
		return
	boot_applied = true
	_bind()
	if boot_notice != "":
		_say(boot_notice, WorldEvents.Level.WARN)
		boot_notice = ""
	if state == null:
		return
	# A save written in the base shuttle: `Escape.restore` built the shuttle, the ship block would hit it.
	var rs := restore_ship(state) if state.escape.is_empty() else {}
	if not rs.is_empty() and ship != null and is_instance_valid(ship) and ship.grid != null:
		if not ship.origin_offset.is_equal_approx(rs["origin_offset"] as Vector3):
			apply_ship(ship, rs)
		else:
			ship.cargo = (rs["cargo"] as Dictionary).duplicate()
			ship.goods = (rs["goods"] as Dictionary).duplicate()
			ship.mode = rs["mode"] as int
			if not (rs["use_arrival"] as bool):
				ship.global_transform = rs["xform"] as Transform3D
				ship.reset_physics_interpolation()
			if rs["design"] != null:
				ship.load_design(rs["design"] as VoxelGrid)
		if not (rs["use_arrival"] as bool):
			_clear_of_rocks(ship)
	var m := get_parent() as Main
	if m != null and is_instance_valid(m.system):
		Plunder.put_back_crates(state, state.current_system, m.system)
	if not state.escape.is_empty() and m != null and m.escape != null and m.escape.active():
		_clear_of_rocks(m.escape.shuttle)
	var rh := restore_station(state)
	if not rh.is_empty() and station != null and is_instance_valid(station) and station.grid != null:
		if not station.origin_offset.is_equal_approx(rh["origin_offset"] as Vector3):
			apply_station(station, rh)
		else:
			for item: String in rh["storage"] as Dictionary:
				station.storage[item] = _f((rh["storage"] as Dictionary)[item], 0.0)
			station.shipyard_level = rh["shipyard_level"] as int
			station.apply_factory(rh["factory"] as Dictionary)
			station.refresh_counts()
			if station.is_inside_tree():
				station.global_transform = rh["xform"] as Transform3D
				station.reset_physics_interpolation()
			else:
				station.transform = rh["xform"] as Transform3D
		# A world keeps its design too, but never takes a damaged station for one (`keep_design` without a record does).
		var design := rh["design"] as Dictionary
		if state.creative or (not state.shared.is_empty() and not design.is_empty()):
			station.keep_design(design)
		if raid != null and is_instance_valid(raid):
			apply_raid(raid, rh)
		if keeper != null and is_instance_valid(keeper):
			keeper.lost = rh["lost"] as bool
			keeper.pending_load(rh["pending"] as Dictionary)
		if raid_log != null and is_instance_valid(raid_log):
			raid_log.load_saved(rh["reports"] as Array)


## Rocks come back whole from their seed (mining cuts are not saved), so a ship saved inside a tunnel would load encased:
## it is set down on the way out of that rock, at the first spot where none of its cells is inside one.
func _clear_of_rocks(s: Ship) -> void:
	var m := get_parent() as Main
	if m == null or m.system == null:
		return
	var rock := _rock_around(s, m.system.rocks)
	if rock == null:
		return
	var out := (s.global_position - rock.global_position).normalized()
	if out.is_zero_approx():
		out = Vector3.UP
	var xf := s.global_transform
	for i in CLEAR_STEPS:
		xf.origin += out * CLEAR_STEP_M
		s.global_transform = xf
		if _rock_around(s, m.system.rocks) == null:
			break
	s.reset_physics_interpolation()


## The first rock that has a solid cell where `s` has one, null when the ship is in free space.
static func _rock_around(s: Ship, rocks: Array) -> VoxelBody:
	var centre := s.cell_center_world(Vector3i(s.grid.sx, s.grid.sy, s.grid.sz) / 2)
	var reach := Vector3(s.grid.sx, s.grid.sy, s.grid.sz).length() * 0.5 * s.voxel_size + 2.0
	var near: Array[VoxelBody] = []
	for v: Variant in rocks:
		if not is_instance_valid(v):
			continue
		var r := v as VoxelBody
		if r == null or r.grid == null:
			continue
		var size := Vector3(r.grid.sx, r.grid.sy, r.grid.sz)
		var mid := r.to_global(r.origin_offset + size * 0.5 * r.voxel_size)
		if mid.distance_to(centre) <= size.length() * 0.5 * r.voxel_size + reach:
			near.append(r)
	if near.is_empty():
		return null
	for i in s.grid.cells.size():
		if s.grid.cells[i] == 0:
			continue
		var w := s.cell_center_world(s.grid.coords(i))
		for r in near:
			var c := r.world_to_cell(w)
			if r.grid.get_at(c.x, c.y, c.z) != 0:
				return r
	return null


func _on_system_entered(_id: int) -> void:
	_bind()
	autosave()


# --- paths -------------------------------------------------------------------------------------

static func dir() -> String:
	return dir_override if dir_override != "" else DIR


static func path_of(slot: String) -> String:
	return dir().path_join(slot + ".json")


static func _abs(p: String) -> String:
	return ProjectSettings.globalize_path(p) if p.begins_with("user://") or p.begins_with("res://") else p


# --- match (docs/plan-match.md, section 4) ---------------------------------------------------------

## A match is never saved, also after its node is gone: `StationMatch.begin` leaves a latch on `Main` that nothing
## removes. The ship flown then is the match's, not the owner's.
func _latched() -> bool:
	var m := get_parent() as Main
	return m != null and m.has_meta(StationMatch.LATCH)


# --- capture -----------------------------------------------------------------------------------

## Copies the live nodes into `state` and returns it. Null in a match: the inspector's way back would be such a copy.
func capture() -> GameState:
	if _latched():
		return null
	if state == null:
		_bind()
	if state == null:
		return null
	# Captains' ships flying beside him are written into the list first.
	var main := get_parent() as Main
	if main != null and main.crew != null:
		main.crew.store_all()
	var esc := _escape()
	if esc != null and esc.active():
		# In the base shuttle `state.ship` keeps the snapshot of the broken ship (its design) written at ejection.
		state.escape = esc.save_dict()
	else:
		state.escape = {}
		if ship != null and is_instance_valid(ship) and ship.grid != null:
			state.ship = _ship_snapshot(ship)
	if station != null and is_instance_valid(station) and station.grid != null:
		state.home = _home_snapshot()
	if main != null and main.outposts != null:
		main.outposts.store_all()
	if main != null and main.station_raid != null:
		main.station_raid.store()
	if main != null and is_instance_valid(main.system) and main.system.is_inside_tree():
		Plunder.keep_crates(state, state.current_system, main.system)
	var world := _world()
	if world != null:
		# An answer without "v" says nothing: it never replaces what was loaded.
		var d := world.to_dict()
		if d.has("v"):
			state.shared = d
	return state


## The world's node (docs/plan-server.md), null in a campaign.
func _world() -> SharedWorld:
	var m := get_parent() as Main
	return m.get_node_or_null(^"SharedWorld") as SharedWorld if m != null else null


func _escape() -> Escape:
	var m := get_parent() as Main
	return m.escape if m != null and is_instance_valid(m.escape) else null


func _ship_snapshot(s: Ship) -> Dictionary:
	var d := GridCodec.body_snapshot(s)
	d["cockpit"] = GridCodec.vec_out((s.cockpit_local - s.origin_offset) / s.voxel_size)
	d["cargo"] = s.cargo.duplicate()
	d["goods"] = s.goods.duplicate()
	d["mode"] = s.mode
	d["team"] = s.team
	if s.design != null:
		d["design"] = GridCodec.encode(s.design)
	d["system_version"] = SystemDef.VERSION
	d.merge(HullSkin.record(s))
	return d


## The station part of a save, of the home and of every outpost (`station_record` reads it back).
static func station_snapshot(st: Station) -> Dictionary:
	var d := GridCodec.body_snapshot(st)
	# Factory batches are not saved: their inputs go back to the storage.
	var storage := st.storage.duplicate()
	for id: int in st._slots:
		for b: Dictionary in st._slots[id] as Array:
			var r := st._recipe(id, b["r"] as int)
			for item: String in r["in"]:
				storage[item] = (storage.get(item, 0.0) as float) + (r["in"][item] as float)
	d["storage"] = storage
	d["shipyard_level"] = st.shipyard_level
	d["factory"] = st.factory_snapshot()
	if not st.design.is_empty():
		d["design"] = st.design_fields()
	return d


func _home_snapshot() -> Dictionary:
	var d := station_snapshot(station)
	var raid_d := {"phase": 0, "time_left": 0.0, "raid_index": 0}
	if raid != null and is_instance_valid(raid):
		var ph := raid.phase
		var tl := raid.time_left
		if ph == RaidDirector.Phase.WAVE:
			ph = RaidDirector.Phase.WARNING
			tl = 10.0
		raid_d = {"phase": ph, "time_left": tl, "raid_index": raid.raid_index}
		# Faction sieges (running one first, it warns again after a load): the pirate clock above stays as it is.
		var attacks := raid.attacks_save()
		if not attacks.is_empty():
			raid_d["attacks"] = attacks
	var lost := keeper != null and keeper.lost
	lost = lost or (raid != null and raid.phase == RaidDirector.Phase.LOST)
	var out := {"station": d, "raid": raid_d, "lost": lost}
	# Results of raids that came while the player was away and wait for `arrive` (lost turrets, stolen blocks).
	if keeper != null and is_instance_valid(keeper):
		var pend := keeper.pending_save()
		if not pend.is_empty():
			out["pending"] = pend
	# P6: the last raid reports (at most five, a few hundred bytes each).
	if raid_log != null and is_instance_valid(raid_log) and not raid_log.reports.is_empty():
		out["reports"] = raid_log.save()
	return out


# --- inspector (docs/plan-day-inspector.md) ---

## A deep copy of `st` that equals a save followed by a load (the same encode/decode path as `write` and `_read_one`).
static func clone_state(st: GameState) -> GameState:
	var json := JSON.new()
	if json.parse(JSON.stringify(st.to_dict())) != OK or not (json.data is Dictionary):
		return null
	return GameState.from_dict(json.data as Dictionary)

# --- end inspector ---


# --- write and read ----------------------------------------------------------------------------

func write(slot: String) -> Error:
	if Main.observer:   # --- inspector (docs/plan-day-inspector.md) ---
		last_error = "inspector is read-only"
		return ERR_UNAVAILABLE
	if _latched():
		last_error = "match"
		return ERR_UNAVAILABLE
	var s := capture()
	if s == null:
		last_error = "no game state to save"
		return ERR_UNCONFIGURED
	var err := DirAccess.make_dir_recursive_absolute(_abs(dir()))
	if err != OK:
		last_error = "cannot create the save folder"
		return err
	var path := _abs(path_of(slot))
	var data := s.to_dict()
	if s.shared.has("v"):
		data["seq"] = _next_seq()
		var mark := FileAccess.open(_abs(_world_mark()), FileAccess.WRITE)
		if mark == null:
			last_error = "cannot mark the save folder"
			return FileAccess.get_open_error()
		mark.store_string("This folder holds a lasting world.\n")
		mark.close()
	elif FileAccess.file_exists(_abs(_world_mark())) or _peek_one(path).get("world", false) as bool:
		last_error = "this folder holds a world: nothing else is saved into it"
		return ERR_UNAVAILABLE
	var tmp := path + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		last_error = "cannot write %s" % tmp
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(data))
	var werr := f.get_error()
	f.close()
	if werr != OK:
		DirAccess.remove_absolute(tmp)
		last_error = "write failed"
		return werr
	# The old file is copied to .bak and the new one renamed over it (atomic): there is no moment without a main file.
	# Only a readable main file replaces the .bak: after a fallback load the damaged main must not overwrite the good one.
	if FileAccess.file_exists(path) and (_peek_one(path)["ok"] as bool):
		DirAccess.copy_absolute(path, path + ".bak")
	err = DirAccess.rename_absolute(tmp, path)
	if err != OK:
		DirAccess.remove_absolute(tmp)
		last_error = "cannot finish %s" % path
		return err
	_session_saved = true
	return OK


## The saved game at `path`, or null with `last_error` set. Never crashes on bad files. A damaged file falls back to
## its `.bak` (the save before the last write), `last_from_backup` tells; a file from a newer game does not.
static func read(path: String) -> GameState:
	last_from_backup = false
	var s := _read_one(path)
	if s != null or last_error.begins_with("save file version") or not FileAccess.file_exists(_abs(path + ".bak")):
		return s
	var first := last_error
	s = _read_one(path + ".bak")
	if s == null:
		last_error = first
		return null
	last_from_backup = true
	last_error = ""
	return s


static func _read_one(path: String) -> GameState:
	last_error = ""
	var f := FileAccess.open(_abs(path), FileAccess.READ)
	if f == null:
		last_error = "cannot open %s" % path
		return null
	var text := f.get_as_text()
	f.close()
	var json := JSON.new()
	if json.parse(text) != OK or not (json.data is Dictionary):
		last_error = "save file is not valid JSON"
		return null
	var d := json.data as Dictionary
	var why := GameState.check_shape(d)
	if why != "":
		last_error = why
		return null
	var s := GameState.from_dict(d)
	for key: String in ["ship", "home"]:
		var snap: Dictionary = s.ship if key == "ship" else s.home.get("station", {}) as Dictionary
		if snap.is_empty():
			continue
		if GridCodec.decode(snap.get("grid", {}) as Dictionary) == null:
			last_error = "%s voxel data is damaged" % key
			return null
	return s


## What the start screen shows for the save at `path`: {"ok", "system", "play_time", "seed", "creative", "world"}.
static func peek(path: String) -> Dictionary:
	var info := _peek_one(path)
	if not (info["ok"] as bool) and FileAccess.file_exists(_abs(path + ".bak")):
		info = _peek_one(path + ".bak")
	return info


static func _peek_one(path: String) -> Dictionary:
	var f := FileAccess.open(_abs(path), FileAccess.READ)
	if f == null:
		return {"ok": false}
	var json := JSON.new()
	var parsed := json.parse(f.get_as_text())
	f.close()
	if parsed != OK or not (json.data is Dictionary):
		return {"ok": false}
	var d := json.data as Dictionary
	if GameState.check_shape(d) != "":
		return {"ok": false}
	var g := d["galaxy"] as Dictionary
	var cur := (d["current_system"] as float) if d["current_system"] is float else float(d["current_system"] as int)
	var row := (g["systems"] as Array)[int(cur)] as Dictionary
	return {"ok": true, "system": str(row.get("name", "")), "play_time": _f(d.get("play_time"), 0.0),
			"seed": str(g.get("seed", "")), "creative": d.get("creative", false) == true,
			"world": d.get("shared") is Dictionary and (d["shared"] as Dictionary).has("v"), "seq": _f(d.get("seq"), 0.0)}


## Copies the newest save of that kind aside before a new game overwrites its slot (tmp + rename, like `write`).
static func keep_before_new_game(creative := false) -> Error:
	var p := newest_of(creative)
	if p == "":
		return OK
	var src := _abs(p)
	if not (_peek_one(src)["ok"] as bool) and FileAccess.file_exists(src + ".bak"):
		src += ".bak"
	var dst := _abs(path_of(PREVIOUS_SLOT))
	var err := DirAccess.copy_absolute(src, dst + ".tmp")
	if err == OK:
		err = DirAccess.rename_absolute(dst + ".tmp", dst)
	if err != OK:
		DirAccess.remove_absolute(dst + ".tmp")
	return err


## The newest save of a creative game or of a campaign, "" when there is none.
static func newest_of(creative: bool) -> String:
	if creative:
		return _newest_in(["creative", "quick_creative"])
	return _newest_in(["auto", "quick"])


static func newest() -> String:
	return _newest_in(["auto", "creative", "quick", "quick_creative"])


## The file that says the save folder holds a lasting world.
static func _world_mark() -> String:
	return dir().path_join("world.mark")


## One more than the highest number in any slot: the order of a world's saves, whatever the PC clock says.
static func _next_seq() -> int:
	var high := 0.0
	for slot: String in ["auto", "quick", PREVIOUS_SLOT]:
		high = maxf(high, peek(path_of(slot)).get("seq", 0.0) as float)
	return int(high) + 1


## By file time; in a world folder by the number each save carries (file time only between equals).
static func _newest_in(slots: Array[String]) -> String:
	var world := FileAccess.file_exists(_abs(_world_mark()))
	var best := ""
	var best_seq := 0.0
	var best_t := 0
	for slot in slots:
		var p := path_of(slot)
		# A slot whose main file is gone or damaged still counts through its .bak (`read` falls back to it).
		var src := p if FileAccess.file_exists(_abs(p)) else p + ".bak"
		if FileAccess.file_exists(_abs(src)):
			var t := FileAccess.get_modified_time(_abs(src))
			var seq := peek(p).get("seq", 0.0) as float if world else 0.0
			if best == "" or seq > best_seq or (seq == best_seq and t >= best_t):
				best = p
				best_seq = seq
				best_t = t
	return best


## Loads the slot: sets `Main.boot_state` and reloads the scene. False (with `last_error`) when it cannot be read.
func load_slot(slot: String) -> bool:
	var s := read(path_of(slot))
	if s == null:
		_say("Cannot load: " + last_error, WorldEvents.Level.WARN)
		return false
	Main.boot_state = s
	boot_notice = BACKUP_NOTICE if last_from_backup else ""
	get_tree().paused = false
	get_tree().reload_current_scene()
	return true


# --- slots -------------------------------------------------------------------------------------

## "" when saving is fine, else why not: a match, dead or in the jump tunnel (a lost home station does not stop saving).
func blocked_reason() -> String:
	if Main.observer:   # --- inspector (docs/plan-day-inspector.md) ---
		return "inspector"
	if _latched():
		return "match"
	# The title screen shows a world nobody started: a default game must never replace the saved one.
	if StartScreen.title_open:
		return "game not started"
	if ship != null and is_instance_valid(ship) and not ship.alive:
		return "ship destroyed"
	if jump != null and is_instance_valid(jump) and jump.state == JumpController.State.TUNNEL:
		return "in the jump tunnel"
	return ""


func autosave() -> void:
	last_refusal = blocked_reason()
	if last_refusal == "":
		if state == null:
			_bind()
		write("creative" if state != null and state.creative else "auto")


func quick_save() -> void:
	last_refusal = blocked_reason()
	if last_refusal != "":
		_say("Cannot save: " + last_refusal, WorldEvents.Level.WARN)
		return
	if write(_quick_slot()) == OK:
		_say("Game saved", WorldEvents.Level.INFO)
	else:
		_say("Save failed: " + last_error, WorldEvents.Level.WARN)


func quick_load() -> void:
	var slot := _quick_slot()
	if not FileAccess.file_exists(_abs(path_of(slot))):
		_say("No quick save yet", WorldEvents.Level.INFO)
		return
	load_slot(slot)


## A creative game has its own quick save: neither kind overwrites or loads the other's.
func _quick_slot() -> String:
	if state == null:
		_bind()
	return "quick_creative" if state != null and state.creative else "quick"


## R pressed in play: true = load now. While the player's ship lives, the first press only
## says what a second one would do.
func confirm_restart() -> bool:
	if _latched():
		return _confirm_leave_match()
	var m := get_parent() as Main
	var s: Ship = m.player if m != null else ship
	if _restart_armed_s > 0.0 or s == null or not is_instance_valid(s) or not s.alive:
		return true
	_restart_armed_s = RESTART_CONFIRM_S
	var p := newest_of(state.creative) if state != null else newest()
	var text := InputSetup.expand("Press {restart} again to start over")
	if p != "" and not _fresh_unsaved():
		var src := p if FileAccess.file_exists(_abs(p)) else p + ".bak"
		var age_s := Time.get_unix_time_from_system() - float(FileAccess.get_modified_time(_abs(src)))
		text = InputSetup.expand("Press {restart} again to load the last save (%d min old)") % maxi(int(age_s / 60.0), 0)
	_say(text, WorldEvents.Level.WARN)
	return false


## R in a match, also with a lost ship: the second press leaves it for the last save; without one it stays.
func _confirm_leave_match() -> bool:
	if _restart_armed_s > 0.0:
		return true
	var p := newest_of(state != null and state.creative)
	if p == "" or read(p) == null:   # asked first: `Main` clears its statics before `restart`
		_say("A match is running: quit the game to leave it", WorldEvents.Level.WARN)
		return false
	_restart_armed_s = RESTART_CONFIRM_S
	_say(InputSetup.expand("Press {restart} again to leave the match and load your last save"), WorldEvents.Level.WARN)
	return false


## A campaign that was just started and not saved yet.
func _fresh_unsaved() -> bool:
	return not _session_saved and state != null and state.ship.is_empty() and state.galaxy != null


## R: the newest save of the kind of game that runs (creative or campaign), else a new one. A campaign that was just started and not saved yet restarts as itself
## (same seed), not from an older file of another campaign. A world stays a world: without a save of one it stays as
## it is, and a new, unsaved one starts over.
func restart() -> void:
	var p := newest_of(state.creative) if state != null else newest()
	var world := state != null and not state.shared.is_empty()
	# A match is never a fresh game: starting one over would put a new game on top of the owner's save.
	if world and not _latched() and (p == "" or _fresh_unsaved()):
		Main.boot_state = _new_world(state.galaxy.seed)
	elif _fresh_unsaved() and not _latched():
		Main.boot_state = FirstGrace.new_game(state.galaxy.seed, state.creative)
	elif world and not _latched():
		var s := read(p)
		if s == null or s.shared.is_empty():
			# A reload without a state would start a campaign, and its autosave would land beside the world.
			_say("Cannot load: " + (last_error if s == null else "the save holds no world"), WorldEvents.Level.WARN)
			return
		Main.boot_state = s
		boot_notice = BACKUP_NOTICE if last_from_backup else ""
	elif p != "":
		var s := read(p)
		if s != null:
			Main.boot_state = s
			boot_notice = BACKUP_NOTICE if last_from_backup else ""
		elif _latched():
			_say("Cannot load: " + last_error, WorldEvents.Level.WARN)
			return
	get_tree().paused = false
	get_tree().reload_current_scene()


## The world a new one starts from. Lane B's `SharedWorld.new_state` makes it.
static func _new_world(seed_value: int) -> GameState:
	var s := SharedWorld.new_state(seed_value)
	if s == null:
		s = GameState.new_game(seed_value)
		s.shared = {"v": GameState.SHARED_VERSION}
	return s


func _say(text: String, level: int) -> void:
	if events != null and is_instance_valid(events):
		events.notify.emit(text, level, "")


# --- restore -----------------------------------------------------------------------------------

## What `apply_ship` needs to rebuild the player ship from `state.ship`, {} when there is none (new game):
## {"bp", "origin_offset", "xform", "cargo", "goods", "mode", "team", "design", "use_arrival"}.
static func restore_ship(s: GameState) -> Dictionary:
	return {} if s == null or s.ship.is_empty() else restore_snapshot(s.ship)


## The same from one `_ship_snapshot`, the flown ship's or a listed one's (`Hangar`).
static func restore_snapshot(snap: Dictionary) -> Dictionary:
	var g := GridCodec.decode(snap.get("grid", {}) as Dictionary)
	if g == null:
		return {}
	var design: VoxelGrid = null
	if snap.has("design"):
		design = GridCodec.decode(snap["design"] as Dictionary)
	var ver := _i(snap.get("system_version"), -1)
	var bp := {"grid": g, "voxel_size": _f(snap.get("voxel_size"), 1.0),
			"cockpit": GridCodec.vec_from(snap.get("cockpit"))}
	var skin := HullSkin.named_in(snap)
	bp.merge(skin)
	# The blueprint keys are repeated at the top level: a caller that takes the result as a blueprint (`Ship.setup_ship`
	# reads "grid", "voxel_size", "cockpit") works; the rest is applied by `apply_ship` or `_apply_boot`.
	var out := {"bp": bp, "grid": g, "voxel_size": bp["voxel_size"], "cockpit": bp["cockpit"],
			"origin_offset": GridCodec.vec_from(snap.get("origin_offset")),
			"xform": GridCodec.xform_from(snap.get("xform")),
			"cargo": _int_keys(snap.get("cargo", {}) as Dictionary),
			"goods": (snap.get("goods", {}) as Dictionary).duplicate(),
			"mode": _i(snap.get("mode"), Ship.Mode.MINING),
			"team": _i(snap.get("team"), 0),
			"design": design, "use_arrival": ver != SystemDef.VERSION}
	out.merge(skin)
	return out


## Builds `s` (a fresh `Ship` already in the tree) from `restore_ship`. With "use_arrival" the caller places it at
## the system's arrival point afterwards.
static func apply_ship(s: Ship, r: Dictionary) -> void:
	s._offset_fixed = true
	s.origin_offset = r["origin_offset"] as Vector3
	var xf := r["xform"] as Transform3D
	if s.is_inside_tree():
		s.global_transform = xf
	else:
		s.transform = xf
	s.setup_ship(r["bp"] as Dictionary, r["team"] as int)
	s.cargo = (r["cargo"] as Dictionary).duplicate()
	s.goods = (r["goods"] as Dictionary).duplicate()
	s.mode = r["mode"] as int
	if r["design"] != null:
		s.load_design(r["design"] as VoxelGrid)
	if s.is_inside_tree():
		s.reset_physics_interpolation()


## What `apply_station` needs from `state.home`, {} when there is none:
## {"bp", "origin_offset", "xform", "storage", "shipyard_level", "lost", "raid", "pending", "reports"}.
static func restore_station(s: GameState) -> Dictionary:
	if s == null or s.home.is_empty() or not (s.home.get("station") is Dictionary):
		return {}
	var out := station_record(s.home["station"] as Dictionary)
	if out.is_empty():
		return {}
	out["lost"] = s.home.get("lost", false) as bool
	out["raid"] = (s.home.get("raid", {}) as Dictionary).duplicate()
	out["pending"] = (s.home.get("pending", {}) as Dictionary).duplicate(true)
	out["reports"] = (s.home.get("reports", []) as Array).duplicate(true)
	return out


## A `station_snapshot` as `apply_station` takes it, {} on bad data: {"bp", "grid", "voxel_size", "origin_offset",
## "xform", "storage", "shipyard_level", "factory", "design"}.
static func station_record(snap: Dictionary) -> Dictionary:
	var g := GridCodec.decode(snap.get("grid", {}) as Dictionary)
	if g == null:
		return {}
	var bp := {"grid": g, "voxel_size": _f(snap.get("voxel_size"), 1.0)}
	return {"bp": bp, "grid": g, "voxel_size": bp["voxel_size"],
			"origin_offset": GridCodec.vec_from(snap.get("origin_offset")),
			"xform": GridCodec.xform_from(snap.get("xform")),
			"storage": (snap.get("storage", {}) as Dictionary).duplicate(),
			"shipyard_level": _i(snap.get("shipyard_level"), 1),
			"factory": (snap.get("factory", {}) as Dictionary).duplicate(true),
			"design": (snap.get("design", {}) as Dictionary).duplicate()}


## Builds `st` (a fresh `Station`) from `restore_station` or `station_record`.
static func apply_station(st: Station, r: Dictionary) -> void:
	st._offset_fixed = true
	st.origin_offset = r["origin_offset"] as Vector3
	var xf := r["xform"] as Transform3D
	if st.is_inside_tree():
		st.global_transform = xf
	else:
		st.transform = xf
	st.setup_station(r["bp"] as Dictionary)
	for item: String in r["storage"] as Dictionary:
		st.storage[item] = _f((r["storage"] as Dictionary)[item], 0.0)
	st.shipyard_level = r["shipyard_level"] as int
	st.apply_factory(r["factory"] as Dictionary)
	st.refresh_counts()
	if st.is_inside_tree():
		st.reset_physics_interpolation()


## Puts the saved raid clock into a fresh director (after its `_ready`).
static func apply_raid(rd: RaidDirector, r: Dictionary) -> void:
	var raid_d := r.get("raid", {}) as Dictionary
	if raid_d.is_empty():
		return
	# P7: an old save arrives with a big base and a long game time; its first raids stay small (decisions.md 2026-12-12).
	rd.start_load_grace()
	rd.raid_index = _i(raid_d.get("raid_index"), 0)
	rd.phase = _i(raid_d.get("phase"), RaidDirector.Phase.CALM)
	rd.time_left = _f(raid_d.get("time_left"), rd.first_time)
	if rd.phase == RaidDirector.Phase.WARNING and rd.station != null:
		if rd.station.is_inside_tree():
			rd.spawn_pos = rd._pick_spawn_pos()
		else:
			rd._need_spawn_pos = true   # loaded away from home: picked when the player flies back
	if raid_d.get("attacks") is Array:
		rd.attacks_load(raid_d["attacks"] as Array)


## JSON object keys are strings: the ship's cargo is keyed by block id (int), so the keys are turned back.
static func _int_keys(d: Dictionary) -> Dictionary:
	var out := {}
	for k: Variant in d:
		out[int(str(k))] = _f(d[k], 0.0)
	return out


static func _i(v: Variant, fallback: int) -> int:
	if v is int or v is float:
		return int(v as float) if v is float else (v as int)
	return fallback


static func _f(v: Variant, fallback: float) -> float:
	if v is int:
		return float(v as int)
	if v is float:
		return v as float
	return fallback
