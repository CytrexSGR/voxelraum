extends SceneTree
## What stands in space of the signals and relics (docs/plan-sandbox-9-signals.md, lane T3): every kind from arrival to used
## up, half done and back, a trap, a save in the middle, leaving, the end of an epoch, a relic and the frame times.
## `-- cache derelict distress trap rock box epoch relic refusal frames` runs only the named parts.

const E := 10800
## Parts of this test, in the order they run.
const PARTS: Array[String] = ["cache", "derelict", "distress", "trap", "rock", "box", "epoch", "relic", "refusal", "frames"]

var _failed := 0
var _scratch := ""
var _rows: Dictionary = {}
var _seen: Array[Dictionary] = []
var _finished: Array = []   # [sig, what]
var _spot_reads: Array = []   # [spot, last]
var _destroyed: Array[Ship] = []


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	InputSetup.install()
	_run.call_deferred()


func _check(name: String, ok: Variant, reason := "") -> void:
	var good := ok as bool
	if not good:
		_failed += 1
	print(("ok   " if good else "FAIL ") + name + ("" if good or reason == "" else " (%s)" % reason))


func _run() -> void:
	Settings.raid_pace = "normal"
	_scratch = OS.get_environment("XDG_DATA_HOME").path_join("signal_sites")
	DirAccess.make_dir_recursive_absolute(_scratch)
	var named := OS.get_cmdline_user_args()
	for part in PARTS:
		if named.is_empty() or named.has(part):
			print("--- ", part)
			await Callable(self, "_part_" + part).call()
	SaveGame.dir_override = ""
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- helpers --------------------------------------------------------------------------------------

func _frames(n: int) -> void:
	for i in n:
		await physics_frame


## Up to `seconds` of game time until `done`; the frames it took, -1 when it never did.
func _until(done: Callable, seconds := 30.0) -> int:
	for i in int(seconds * 60.0):
		if done.call():
			return i
		await physics_frame
	return -1


func _boot(state: GameState) -> Main:
	StartScreen.shown = true
	Main.boot_state = state
	SaveGame.dir_override = _scratch
	var m := (load("res://src/world/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(m)
	current_scene = m
	await _frames(4)
	_watch(m)
	return m


func _watch(m: Main) -> void:
	_seen.clear()
	_finished.clear()
	_spot_reads.clear()
	_destroyed.clear()
	m.signals.seen.connect(func(sig: Dictionary) -> void: _seen.append(sig))
	m.signals.finished.connect(func(sig: Dictionary, what: Dictionary) -> void: _finished.append([sig, what]))
	m.signals.spot_read.connect(func(_relic: Dictionary, spot: int, last: bool) -> void: _spot_reads.append([spot, last]))
	m.events.ship_destroyed.connect(func(_system: int, s: Ship, _killer: Node) -> void: _destroyed.append(s))


func _drop(m: Main) -> void:
	m.queue_free()
	await _frames(3)


func _copy(state: GameState) -> GameState:
	return GameState.from_dict(JSON.parse_string(JSON.stringify(state.to_dict())) as Dictionary)


## A save and a load: the old world goes, a new one stands where he was.
func _reload(m: Main) -> Main:
	var state := _copy(m.state)
	var at := m.player.global_position
	await _drop(m)
	var next := await _boot(state)
	await _built(next)
	_move(next, at)
	await _frames(3)
	return next


func _jump(m: Main, target: int) -> void:
	m.jump._begin(target, true, 0.05)
	for i in 3000:
		await physics_frame
		if m.jump.state == JumpController.State.IDLE and m.state.current_system == target:
			break
	await _frames(2)


## Waits until everything that is to stand here stands.
func _built(m: Main) -> void:
	await _frames(2)
	await _until(func() -> bool: return not m.signals.busy(), 40.0)
	await _frames(2)


func _go(m: Main, system: int) -> void:
	await _jump(m, system)
	await _built(m)


func _leave(m: Main) -> void:
	await _go(m, m.state.galaxy.home_id)


func _move(m: Main, pos: Vector3) -> void:
	var p := m.player
	p.invulnerable = true
	p.cargo_cap = 1.0e6   # everything he is given has room
	p.global_position = pos
	p.linear_velocity = Vector3.ZERO
	p.angular_velocity = Vector3.ZERO
	p.reset_physics_interpolation()


func _pos(m: Main) -> Vector3:
	return m.signals.current().get("pos", Vector3.ZERO) as Vector3


func _text(m: Main) -> String:
	return m.signals.current().get("text", "") as String


func _progress(m: Main) -> float:
	return m.signals.current().get("progress", -2.0) as float


## A time and a system with a signal of `kind` in ring 2 or 3, with most of its time left: {"system", "time", "id", "ring"}.
func _find(kind: String, trap := false, rings := Vector2i(2, 3)) -> Dictionary:
	var key := "%s%s%s" % [kind, trap, rings]
	if _rows.has(key):
		return _rows[key] as Dictionary
	var state := GameState.new_game(1)
	var relics := Signals.relic_systems(state.galaxy)
	for step in 600:
		state.world_time = 1000.0 + step * 900.0
		for info in state.galaxy.systems:
			if info.ring < rings.x or info.ring > rings.y or relics.has(info.id):
				continue
			var sig := Signals.at(state, info.id)
			if not sig.is_empty() and sig["kind"] == kind and (sig["trap"] as bool) == trap \
					and (sig["until"] as float) > state.world_time + 3600.0:
				_rows[key] = {"system": info.id, "time": state.world_time, "id": sig["id"], "ring": info.ring, "until": sig["until"]}
				return _rows[key] as Dictionary
	return {}


## A new game in the home system at the time of `row`.
func _new(row: Dictionary) -> Main:
	var state := GameState.new_game(1)
	state.world_time = row["time"] as float
	return await _boot(state)


## A new game, and he has flown to the signal of `row`.
func _arrive(row: Dictionary) -> Main:
	var m := await _new(row)
	await _go(m, row["system"] as int)
	return m


func _near(m: Main, off := Vector3(300.0, 0.0, 0.0)) -> void:
	_move(m, _pos(m) + off)
	await _frames(5)


func _gone(m: Main, row: Dictionary) -> bool:
	return m.signals.current().is_empty() and m.signals.crates.is_empty() and m.signals.pirates.is_empty() \
			and m.signals.freighter == null and m.signals.body == null \
			and (m.state.finds.get("done", {}) as Dictionary).has(row["id"])


func _used_up(row: Dictionary, m: Main) -> bool:
	return _finished.size() == 1 and (m.state.finds.get("done", {}) as Dictionary).has(row["id"]) and m.signals.current().is_empty()


func _salvage_keys(state: GameState) -> Array:
	return state.destroyed_npc.keys().filter(func(k: String) -> bool: return k.begins_with("salvage_") and k.contains(":sig_"))


# --- cache ----------------------------------------------------------------------------------------

func _goods(m: Main) -> Array:
	var out: Array = []
	for c in m.signals.crates:
		if is_instance_valid(c) and c.total() > 0.0:
			out.append(JSON.stringify(c.goods))
	out.sort()
	return out


## Flies onto a crate and takes it; true when it was emptied by that.
func _take(m: Main, c: LootContainer) -> bool:
	for i in 40:
		if not is_instance_valid(c) or c.total() <= 0.0:
			break
		_move(m, c.global_position)
		await physics_frame
	await _frames(3)
	return not is_instance_valid(c) or c.total() <= 0.0


func _part_cache() -> void:
	var row := _find("cache")
	_check("a cache is found", not row.is_empty())
	var ring := row["ring"] as int
	var m := await _arrive(row)
	var cur := m.signals.current()
	_check("it is there, unknown", not cur.is_empty() and (cur["signal"] as Dictionary)["kind"] == "cache" and not cur["relic"]
			and not cur["seen"] and cur["text"] == "Unknown signal" and _seen.is_empty(), str(cur))
	_check("nothing of a relic", m.signals.spots().is_empty() and m.signals.solid_bodies().is_empty())
	await _near(m)
	_check("within 700 m it says what it is", _seen.size() == 1 and m.signals.current()["seen"] and _text(m) == "Supply cache")
	await _near(m, Vector3(900.0, 0.0, 0.0))
	await _near(m)
	_check("said once", _seen.size() == 1)
	var n := m.signals.crates.size()
	var worth := 0.0
	var pieces := 0
	for c in m.signals.crates:
		for item: String in c.goods:
			if Plunder.is_piece(item):
				pieces += roundi(c.goods[item] as float)
			else:
				worth += Plunder.worth({item: c.goods[item]})
	var want := 1500.0 + 1200.0 * ring
	_check("four to six crates and a beacon", n >= 4 and n <= 6 and m.signals.body != null, str(n))
	_check("goods as the table says", absf(worth - want) < want * 0.1, "%d for %d" % [worth, want])
	_check("one part", pieces == 1, str(pieces))
	_check("its place is stored", Signals.left(m.state, row["id"] as String).has("pos"))
	_check("nothing is done yet", _progress(m) == 0.0)
	_check("a crate is taken by flying to it", await _take(m, m.signals.crates[0]))
	_check("and another", await _take(m, m.signals.crates[1]))
	await _frames(3)
	var left := _goods(m)
	_check("half done", left.size() == n - 2 and _progress(m) > 0.3 and _finished.is_empty(), "%d of %d" % [left.size(), n])
	await _leave(m)
	_check("nothing of it in another system", m.signals.current().is_empty() and m.signals.crates.is_empty())
	_check("the crates are not kept a second time", (m.state.crates.get(str(row["system"]), []) as Array).is_empty())
	await _go(m, row["system"] as int)
	_check("back: as he left it", _goods(m) == left, "%d" % _goods(m).size())
	m = await _reload(m)
	_check("save and load: the same crates", _goods(m) == left, "%d" % _goods(m).size())
	var before := m.state.credits
	for c: LootContainer in m.signals.crates.duplicate():
		if is_instance_valid(c) and c.total() > 0.0:
			await _take(m, c)
	await _frames(3)
	_check("used up with the last crate", _used_up(row, m), str(_finished.size()))
	if _finished.size() == 1:
		var what := (_finished[0] as Array)[1] as Dictionary
		_check("what it gave", Plunder.is_piece(what["item"] as String) and what["credits"] == 0 and (what["piece"] as Dictionary).is_empty()
				and what.has("rep") and what.has("faction"), str(what))
	_check("a cache pays no credits", m.state.credits == before)
	await _leave(m)
	await _go(m, row["system"] as int)
	_check("gone for this epoch", _gone(m, row) and _finished.size() == 1)
	_check("no spots, no bodies", m.signals.spots().is_empty())
	await _drop(m)


# --- derelict -------------------------------------------------------------------------------------

## One bite of the beam at the nearest cell that pays.
func _cut(m: Main, radius: float) -> void:
	var w := m.signals.body
	if w == null or not is_instance_valid(w) or w.grid.count == 0:
		return
	var s := Salvage.of(w)
	var i := s.nearest_cell(w, m.player.global_position)
	if i < 0:
		return
	m.player.goods.clear()
	s.cut(m.player, w, w.cell_world(i), Vector3.UP, radius, 1.0e6)


func _part_derelict() -> void:
	var row := _find("derelict")
	_check("a derelict is found", not row.is_empty())
	var m := await _arrive(row)
	await _near(m, Vector3(200.0, 0.0, 0.0))
	var w := m.signals.body
	_check("a cold wreck", w is Wreck and _text(m) == "Derelict" and Salvage.of(w) != null, _text(m))
	if not (w is Wreck):
		await _drop(m)
		return
	var part := Signals.left(m.state, row["id"] as String).get("item", "") as String
	_check("one part still on it, not loose yet", Plunder.is_piece(part) and Salvage.of(w).hoard.is_empty(), part)
	var whole := w.grid.count
	# More than the 40 cells the two checks below let pass, however thin the hull is where he cuts.
	for i in 40:
		if m.signals.body.grid.count < whole - 60:
			break
		_cut(m, 1.0)
		await _frames(2)
	var half := m.signals.body.grid.count
	_check("cut some of it", half < whole - 60 and half * 2 > whole and _finished.is_empty(), "%d of %d" % [half, whole])
	await _leave(m)
	await _go(m, row["system"] as int)
	var now := m.signals.body.grid.count
	_check("back: as he left it", absi(now - half) <= maxi(whole / 50, 40), "%d, left %d of %d" % [now, half, whole])
	m = await _reload(m)
	var loaded := m.signals.body.grid.count
	_check("save and load: as he left it", absi(loaded - half) <= maxi(whole / 50, 40), "%d, left %d" % [loaded, half])
	var at_end := 0
	for i in 800:
		_cut(m, 1.0)
		await physics_frame
		await physics_frame
		if not _finished.is_empty():
			at_end = m.signals.body.grid.count if m.signals.body != null else 0
			break
	_check("used up with its part taken", _used_up(row, m), str(_finished.size()))
	_check("after half of it, with wreck to spare", at_end > 0 and at_end * 2 < whole, "%d of %d" % [at_end, whole])
	_check("the part is in his hold", m.player.goods.get(part, 0.0) == 1.0, str(m.player.goods))
	if _finished.size() == 1:
		var what := (_finished[0] as Array)[1] as Dictionary
		_check("the part is named", what["item"] == part, str(what))
	await _leave(m)
	_check("nothing of its cutting stays in the save", _salvage_keys(m.state).is_empty(), str(_salvage_keys(m.state)))
	await _go(m, row["system"] as int)
	_check("gone for this epoch", _gone(m, row))
	await _drop(m)
	# The whole wreck goes at once: there was no hold to take the part.
	_finished.clear()
	m = await _arrive(row)
	await _near(m, Vector3(200.0, 0.0, 0.0))
	part = Signals.left(m.state, row["id"] as String).get("item", "") as String
	m.signals.body.queue_free()
	await _frames(5)
	_check("wreck gone, part not taken: it floats there", _used_up(row, m)
			and _loot(m).any(func(c: LootContainer) -> bool: return c.goods.has(part)), part)
	await _drop(m)


# --- distress -------------------------------------------------------------------------------------

func _kill(m: Main, s: Ship, shooter: Node = null) -> void:
	s.last_hit_by = shooter
	s.destroy()
	await _frames(3)


## Far enough that the pirates keep to the freighter, near enough that the call runs.
func _watch_call(m: Main) -> void:
	await _near(m, Vector3(0.0, 300.0, 0.0))
	await _near(m, Vector3(0.0, 1200.0, 0.0))


func _part_distress() -> void:
	var row := _find("distress")
	_check("a distress call is found", not row.is_empty())
	var ring := row["ring"] as int
	var m := await _arrive(row)
	var f := m.signals.freighter
	var n := m.signals.pirates.size()
	_check("a freighter with two or three pirates at it", f != null and f.alive and f.class_id == "freighter" and (n == 2 or n == 3), str(n))
	if f == null:
		await _drop(m)
		return
	var faction := f.faction_id
	var def := Factions.get_def(faction)
	_check("of a living faction", def != null and not def.hostile, faction)
	_check("not of the traffic", not m.traffic.ships().has(f) and m.system.ships().has(f))
	_check("the pirates fly at it", m.signals.pirates.all(func(p: Ship) -> bool: return p.faction_id == "pirates" and m.system.pirates().has(p)))
	_check("unhurt while he is far", f.invulnerable == (m.player.global_position.distance_to(f.global_position) > 2000.0))
	await _watch_call(m)
	_check("it says what it is", _text(m) == "Distress call" and _seen.size() == 1)
	var took := await _until(func() -> bool: return f.hull_fraction() < 0.92, 90.0)
	_check("its health falls", took >= 0 and f.alive, "%.2f after %.1f s" % [f.hull_fraction(), took / 60.0])
	var limit := Tuning.g().enemy_break_hull
	_check("progress is what it still holds", absf(_progress(m) - (f.hull_fraction() - limit) / (1.0 - limit)) < 0.05,
			"%.2f at %.2f" % [_progress(m), f.hull_fraction()])
	await _kill(m, m.signals.pirates[0])
	await _frames(3)
	var hull := m.signals.freighter.hull_fraction()
	_check("one pirate less", m.signals.pirates.size() == n - 1 and _finished.is_empty(), str(m.signals.pirates.size()))
	await _leave(m)   # in the middle of the fight
	_check("nothing of it in another system", m.signals.current().is_empty() and m.signals.pirates.is_empty() and m.signals.freighter == null)
	var credits := m.state.credits
	await _go(m, row["system"] as int)
	_check("back: as he left it", m.signals.pirates.size() == n - 1 and m.signals.freighter != null
			and absf(m.signals.freighter.hull_fraction() - hull) < 0.04,
			"%d pirates, %.2f, was %.2f" % [m.signals.pirates.size(), m.signals.freighter.hull_fraction(), hull])
	m = await _reload(m)
	_check("save and load: the same fight", m.signals.pirates.size() == n - 1 and m.signals.freighter != null
			and absf(m.signals.freighter.hull_fraction() - hull) < 0.04, str(m.signals.pirates.size()))
	var rep := m.state.rep(faction)
	credits = m.state.credits
	for p: Ship in m.signals.pirates.duplicate():
		await _kill(m, p)
	_check("used up with the last pirate", _used_up(row, m), str(_finished.size()))
	_check("thanks: credits", m.state.credits - credits == 1000 * ring, "%d" % (m.state.credits - credits))
	_check("thanks: standing", m.state.rep(faction) - rep == 3, "%d" % (m.state.rep(faction) - rep))
	if _finished.size() == 1:
		var what := (_finished[0] as Array)[1] as Dictionary
		_check("what it gave", what["credits"] == 1000 * ring and what["rep"] == 3 and what["faction"] == faction, str(what))
	credits = m.state.credits
	m = await _reload(m)
	_check("after a load nothing pays again", m.state.credits == credits and _gone(m, row) and _finished.is_empty())
	await _leave(m)
	await _go(m, row["system"] as int)
	_check("gone for this epoch", m.state.credits == credits and _gone(m, row))
	await _drop(m)
	# Lost: no pay, and nothing of the simulation hears of the freighter.
	m = await _arrive(row)
	await _watch_call(m)
	f = m.signals.freighter
	credits = m.state.credits
	rep = m.state.rep(faction)
	await _kill(m, f)
	_check("lost: the call is over", _used_up(row, m), str(_finished.size()))
	_check("lost: no pay", m.state.credits == credits and m.state.rep(faction) == rep)
	_check("its death is no matter of the factions", not _destroyed.has(f))
	await _drop(m)
	# His own shots at it.
	m = await _arrive(row)
	await _watch_call(m)
	f = m.signals.freighter
	rep = m.state.rep(faction)
	f.last_hit_by = m.player
	await _frames(3)
	f.last_hit_by = m.player
	await _frames(3)
	_check("his shot at it costs standing once", rep - m.state.rep(faction) == 5, "%d" % (rep - m.state.rep(faction)))
	await _leave(m)
	await _go(m, row["system"] as int)
	m.signals.freighter.last_hit_by = m.player
	await _frames(3)
	_check("once, also when he comes back", rep - m.state.rep(faction) == 5)
	await _drop(m)
	# Left alone with him close by: how long he has.
	m = await _arrive(row)
	await _watch_call(m)
	f = m.signals.freighter
	var frames := await _until(func() -> bool: return not f.alive, 420.0)
	var secs := frames / 60.0
	print("freighter: %s with %d pirates lasts %s s, ring %d" % [faction, n, ("%.0f" % secs) if frames >= 0 else "over 420", ring])
	_check("there is time to help", frames < 0 or secs > 45.0, "%.0f s" % secs)
	_check("and it can be lost", frames >= 0)
	await _drop(m)
	# Frigates and cruisers had it in 11 to 26 s.
	var deep := _find("distress", false, Vector2i(5, 6))
	_check("a call far out is found", not deep.is_empty())
	m = await _arrive(deep)
	await _watch_call(m)
	f = m.signals.freighter
	var deep_at := f.global_position
	frames = await _until(func() -> bool: return not f.alive, 200.0)
	secs = frames / 60.0
	print("freighter far out: lasts %s s, ring %d" % [("%.0f" % secs) if frames >= 0 else "over 420", deep["ring"]])
	_check("time to help far out as well", frames < 0 or secs > SignalSites.FREIGHTER_HOLDS_S * 0.9, "%.0f s" % secs)
	_check("nobody shoves it away", f.global_position.distance_to(deep_at) < 5.0, "%.0f m" % f.global_position.distance_to(deep_at))
	_check("a lost one is told as lost", _finished.size() == 1 and ((_finished[0] as Array)[1] as Dictionary).get("lost", false), str(_finished))
	await _drop(m)


# --- trap -----------------------------------------------------------------------------------------

func _loot(m: Main) -> Array[LootContainer]:
	var out: Array[LootContainer] = []
	for n in m.system.find_children("*", "LootContainer", true, false):
		if not n.is_queued_for_deletion():
			out.append(n as LootContainer)
	return out


func _part_trap() -> void:
	var row := _find("distress", true)
	_check("a trap is found", not row.is_empty())
	var m := await _arrive(row)
	var n := m.signals.pirates.size()
	_check("no freighter, one pirate more", m.signals.freighter == null and (n == 3 or n == 4), str(n))
	await _watch_call(m)
	_check("it says it is a trap", _text(m) == "Ambush" and _progress(m) == 0.0, _text(m))
	var credits := m.state.credits
	await _kill(m, m.signals.pirates[0], m.player)
	_check("he carries loot", not _loot(m).is_empty())
	_check("half done", m.signals.pirates.size() == n - 1 and _finished.is_empty() and _progress(m) > 0.0)
	await _leave(m)
	await _go(m, row["system"] as int)
	_check("back: the rest of them", m.signals.pirates.size() == n - 1 and m.signals.freighter == null, str(m.signals.pirates.size()))
	for p: Ship in m.signals.pirates.duplicate():
		await _kill(m, p, m.player)
	_check("used up with the last", _used_up(row, m), str(_finished.size()))
	_check("no pay but what they carried", m.state.credits == credits)
	var worth := 0.0
	for c in _loot(m):
		worth += Plunder.worth(c.goods)
	_check("loot worth the trouble", worth >= 1000.0 * (row["ring"] as int) * 0.9, "%d" % worth)
	await _leave(m)
	await _go(m, row["system"] as int)
	_check("gone for this epoch", _gone(m, row))
	await _drop(m)


# --- rich rock ------------------------------------------------------------------------------------

## Takes `n` cells of the rock away, as the beam would.
func _mine(m: Main, n: int) -> void:
	var a := m.signals.body
	var gone := PackedInt32Array()
	var cells := a.grid.cells
	for i in cells.size():
		if gone.size() >= n:
			break
		if cells[i] != 0:
			gone.append(i)
	a.drop_cells(gone)
	await _frames(40)


func _part_rock() -> void:
	var row := _find("rock")
	_check("a rich rock is found", not row.is_empty())
	var ring := row["ring"] as int
	var m := await _arrive(row)
	var a := m.signals.body
	_check("a rock the beam can mine", a != null and m.system.rocks.has(a) and Sensors.kind_of(a) == "rock")
	if a == null:
		await _drop(m)
		return
	await _near(m)
	_check("it says what it is", _text(m) == "Rich rock" and _progress(m) == 0.0)
	var radius := a.grid.sx * a.voxel_size * 0.5
	_check("10 to 13 m", radius >= 10.0 and radius <= 16.0, "%.1f" % radius)
	var whole := a.grid.count
	var ores := {}
	var cells := a.grid.cells
	for i in cells.size():
		if cells[i] != 0 and Blocks.is_ore(cells[i]):
			ores[cells[i]] = (ores.get(cells[i], 0) as int) + 1
	var share := 0.0
	for id: int in ores:
		share += ores[id] as int
	share /= whole
	var usual := 0.0
	for id: int in SystemContent.ores_for_ring(ring):
		usual += SystemContent.ores_for_ring(ring)[id] as float
	var next := SystemContent.ores_for_ring(ring + 1)
	var best := Blocks.IRIDIUM_ORE if next.has(Blocks.IRIDIUM_ORE) else Blocks.TITANIUM_ORE
	_check("twice the ore", share > usual * 1.5, "%.3f of %.3f" % [share, usual])
	_check("an ore of the next ring in its core", ores.has(best), str(ores))
	await _mine(m, whole * 2 / 5)
	var half := a.grid.count
	_check("half mined", half < whole * 0.65 and _finished.is_empty() and _progress(m) > 0.4, "%d of %d" % [half, whole])
	await _leave(m)
	await _go(m, row["system"] as int)
	var now := m.signals.body.grid.count
	_check("back: as he left it", absi(now - half) <= whole / 100, "%d, left %d" % [now, half])
	m = await _reload(m)
	_check("save and load: as he left it", absi(m.signals.body.grid.count - half) <= whole / 100, "%d" % m.signals.body.grid.count)
	await _mine(m, m.signals.body.grid.count - whole / 4)
	_check("used up when cut to a third", _used_up(row, m), "%d of %d" % [m.signals.body.grid.count, whole])
	_check("the rock stays while he is there", is_instance_valid(m.signals.body))
	await _leave(m)
	await _go(m, row["system"] as int)
	_check("gone for this epoch", _gone(m, row))
	await _drop(m)


# --- black box ------------------------------------------------------------------------------------

func _part_box() -> void:
	var row := _find("box")
	_check("a black box is found", not row.is_empty())
	var ring := row["ring"] as int
	var m := await _arrive(row)
	_check("a small dead probe", m.signals.body != null and m.signals.body.grid.count < 400)
	var at := _pos(m)
	_move(m, at + Vector3(60.0, 0.0, 0.0))
	await _frames(180)
	_check("held half", _text(m) == "Black box" and absf(_progress(m) - 0.5) < 0.08, "%.2f" % _progress(m))
	_move(m, at + Vector3(200.0, 0.0, 0.0))
	await _frames(60)
	var half := _progress(m)
	_check("out of reach it runs back", half > 0.2 and half < 0.4, "%.2f" % half)
	# Further off it stays as it is, also while the drive spools up.
	_move(m, at + Vector3(600.0, 0.0, 0.0))
	await _frames(2)
	half = _progress(m)
	await _frames(60)
	_check("far off it holds", _progress(m) == half, "%.2f" % _progress(m))
	await _leave(m)
	await _go(m, row["system"] as int)
	_check("back: as he left it", absf(_progress(m) - half) < 0.05, "%.2f" % _progress(m))
	m = await _reload(m)
	_move(m, _pos(m) + Vector3(200.0, 0.0, 0.0))
	await _frames(2)
	_check("save and load: as he left it", _progress(m) > 0.15 and _progress(m) <= half + 0.02, "%.2f" % _progress(m))
	_move(m, _pos(m) + Vector3(60.0, 0.0, 0.0))
	m.player.cargo_cap = 0.0
	m.player.goods.clear()
	await _frames(480)
	_check("a full hold holds it up", _finished.is_empty() and _progress(m) >= 0.99, "%.2f" % _progress(m))
	_move(m, _pos(m) + Vector3(60.0, 0.0, 0.0))
	var scans := m.state.scans_unsold.size()
	var value := Trade.scan_value(m.state)
	await _until(func() -> bool: return not _finished.is_empty(), 10.0)
	_check("read", _used_up(row, m), str(_finished.size()))
	_check("one scan data", m.player.goods.get(Economy.SCAN_DATA, 0.0) == 1.0 and m.state.scans_unsold.size() == scans + 1)
	_check("that sells as a scan of this ring", Trade.scan_value(m.state) - value == 250 * ring, "%d" % (Trade.scan_value(m.state) - value))
	var pieces := 0
	for k: String in m.state.finds.get("pieces", {}) as Dictionary:
		pieces += int((m.state.finds["pieces"] as Dictionary)[k] as float)
	_check("one piece of a chart", pieces == 1, str(pieces))
	if _finished.size() == 1:
		var what := (_finished[0] as Array)[1] as Dictionary
		_check("what it gave", what["item"] == Economy.SCAN_DATA and (what["piece"] as Dictionary).get("pieces", 0) == 1, str(what))
	await _leave(m)
	await _go(m, row["system"] as int)
	_check("gone for this epoch", _gone(m, row) and m.state.scans_unsold.size() == scans + 1)
	await _drop(m)


# --- the end of an epoch --------------------------------------------------------------------------

func _part_epoch() -> void:
	var row := _find("cache")
	var m := await _arrive(row)
	await _near(m)
	var n := m.signals.crates.size()
	await _take(m, m.signals.crates[0])
	await _near(m)
	m.state.world_time = (row["until"] as float) + 10.0
	await _frames(20)
	_check("he is there when it ends: it stays", m.signals.crates.size() == n - 1 and _text(m) == "Supply cache",
			"%d %s" % [m.signals.crates.size(), _text(m)])
	await _leave(m)
	await _go(m, row["system"] as int)
	_check("and is gone once he left", m.signals.current().is_empty() and m.signals.crates.is_empty())
	await _drop(m)
	# The next epoch begins while he is there: the old one stays, nothing new comes on top of it.
	m = await _arrive(row)
	await _near(m)
	m.state.world_time += E
	await _frames(20)
	_check("a new epoch takes nothing from under him", m.signals.crates.size() == n and (m.signals.current().get("signal", {}) as Dictionary).get("id", "") == row["id"])
	for c: LootContainer in m.signals.crates.duplicate():
		if is_instance_valid(c) and c.total() > 0.0:
			await _take(m, c)
	await _frames(3)
	_check("emptied after its time it still counts", _finished.size() == 1)
	await _drop(m)
	# It ends after he left.
	row = _find("derelict")
	m = await _arrive(row)
	await _near(m, Vector3(200.0, 0.0, 0.0))
	for i in 6:
		_cut(m, 1.0)
		await _frames(2)
	_check("half cut and saved", not _salvage_keys(m.state).is_empty())
	await _leave(m)
	m.state.world_time += E
	await _go(m, row["system"] as int)
	_check("it ended after he left", (m.signals.current().get("signal", {}) as Dictionary).get("id", "") != row["id"])
	_check("nothing of it stays in the save", _salvage_keys(m.state).is_empty()
			and not (m.state.finds.get("part", {}) as Dictionary).has(row["id"]), str(_salvage_keys(m.state)))
	await _drop(m)


# --- relics ---------------------------------------------------------------------------------------

func _spot(m: Main, k: int) -> void:
	_move(m, m.signals.spots()[k]["pos"] as Vector3)
	await _frames(5)


func _part_relic() -> void:
	var start := GameState.new_game(1)
	var relic := Signals.relics(start)[RelicShape.CHOIR]
	var system := relic["system"] as int
	var m := await _boot(start)
	await _go(m, system)
	var bodies := m.signals.solid_bodies()
	_check("the relic stands", bodies.size() == 1 and bodies[0] == m.signals.relic_body)
	if bodies.size() != 1:
		await _drop(m)
		return
	var site := bodies[0]
	_check("all of it", site.settled(RelicShape.plan(RelicShape.CHOIR).order.size()) and site.global_position.is_equal_approx(relic["pos"] as Vector3))
	_check("ships go round it", WorkWay.solid(m).has(site))
	var lamps := site.get_children().filter(func(c: Node) -> bool: return c is MultiMeshInstance3D and (c as Node3D).visible)
	_check("no lamps on it", lamps.is_empty())
	_check("the signals keep clear of it as one keeps clear of it", Signals.in_the_way(m.state, system, relic["pos"] as Vector3, 40.0))
	_move(m, (relic["pos"] as Vector3) + Vector3(0.0, 0.0, 1800.0))
	await _frames(3)
	_check("far off: no spots", m.signals.spots().is_empty())
	_move(m, (relic["pos"] as Vector3) + Vector3(0.0, 0.0, 900.0))
	await _frames(5)
	var cur := m.signals.current()
	_check("near it says its name", cur.get("relic", false) and cur["text"] == "The Choir" and cur["seen"] and _seen.size() == 1, str(cur.get("text", "")))
	var spots := m.signals.spots()
	_check("three spots, unread", spots.size() == 3 and spots.all(func(s: Dictionary) -> bool: return not s["read"]))
	if spots.size() != 3:
		await _drop(m)
		return
	var plan := RelicShape.plan(RelicShape.CHOIR)
	var turned := Basis(Vector3.UP, relic["yaw"] as float)
	_check("where the shape has them", (spots[1]["pos"] as Vector3).is_equal_approx((relic["pos"] as Vector3) + turned * plan.spots[1]))
	await _spot(m, 2)
	_check("the heart first", _spot_reads == [[2, false]] and m.signals.spots()[2]["read"] and _progress(m) > 0.3, str(_spot_reads))
	await _frames(10)
	_check("once", _spot_reads.size() == 1)
	await _leave(m)
	await _go(m, system)
	_check("back: still read", m.signals.spots().size() == 3 and m.signals.spots()[2]["read"])
	m = await _reload(m)
	_check("save and load: still read", m.signals.spots().size() == 3 and m.signals.spots()[2]["read"] and not m.signals.spots()[0]["read"])
	var credits := m.state.credits
	await _spot(m, 0)
	_check("then the first", _spot_reads == [[0, false]] and m.signals.relic_crates.is_empty())
	await _spot(m, 1)
	await _frames(20)
	_check("the last one opens it", _spot_reads == [[0, false], [1, true]] and Signals.relics(m.state)[RelicShape.CHOIR]["found"])
	var worth := 0.0
	var parts: Array[String] = []
	for c in m.signals.relic_crates:
		for item: String in c.goods:
			if Plunder.is_piece(item):
				parts.append(item)
			else:
				worth += Plunder.worth({item: c.goods[item]})
	_check("its part", parts == (["laser_l:4:relic"] as Array[String]), str(parts))
	_check("and goods for 15 000 Cr", absf(worth - 15000.0) < 800.0, "%d" % worth)
	_check("in crates, no credits", m.state.credits == credits and not m.signals.relic_crates.is_empty())
	await _take(m, m.signals.relic_crates[0])
	var heart := m.signals.spots()[1]["pos"] as Vector3
	_check("by the spot he read last", m.signals.relic_crates.all(func(c: Variant) -> bool:
		return not is_instance_valid(c) or (c as LootContainer).global_position.distance_to(heart) < SignalSites.RELIC_CRATE_M + 5.0))
	var left := m.signals.relic_crates.filter(func(c: Variant) -> bool: return is_instance_valid(c) and (c as LootContainer).total() > 0.0).size()
	await _leave(m)
	_check("the crates are not kept a second time", (m.state.crates.get(str(system), []) as Array).is_empty())
	await _go(m, system)
	_check("back: what is left", m.signals.relic_crates.size() == left, "%d, left %d" % [m.signals.relic_crates.size(), left])
	m = await _reload(m)
	_check("save and load: what is left", m.signals.relic_crates.size() == left, str(m.signals.relic_crates.size()))
	for c: LootContainer in m.signals.relic_crates.duplicate():
		if is_instance_valid(c) and c.total() > 0.0:
			await _take(m, c)
	await _frames(3)
	_check("emptied", not m.state.finds.has("open"), str(m.state.finds.get("open", {})))
	for k in 3:
		await _spot(m, k)
	_check("read again pays nothing", _spot_reads.is_empty() and _loot(m).is_empty())
	m = await _reload(m)
	_check("and after a load nothing comes again", m.signals.relic_crates.is_empty() and _loot(m).is_empty()
			and m.signals.solid_bodies().size() == 1)
	await _drop(m)
	# Nothing of his is put where it stands.
	var state := GameState.new_game(1)
	state.credits = 1000000
	m = await _boot(state)
	await _go(m, system)
	var at := relic["pos"] as Vector3
	_check("no outpost in it", m.outposts.found_refusal(system, at + Vector3(500.0, 0.0, 0.0), Blueprints.station()) == "Something old is in the way",
			m.outposts.found_refusal(system, at + Vector3(500.0, 0.0, 0.0), Blueprints.station()))
	var own := ""
	for k in 40:
		var pos := at + Vector3(0.0, 1500.0 + 60.0 * k, 0.0).rotated(Vector3.FORWARD, 0.4 * k)
		var res := m.outposts.found(system, pos, Basis.IDENTITY, Blueprints.station(), "Far")
		if res[0] != "":
			own = res[0] as String
			break
	await _frames(3)
	var why := m.works.place_refusal("array", system, at + Vector3(500.0, 0.0, 0.0), "")
	_check("no great work in it", own != "" and why == "Something old is in the way", why)
	await _drop(m)


# --- a match or the lasting world -----------------------------------------------------------------

func _part_refusal() -> void:
	var row := _find("cache")
	var m := await _new(row)
	m.set_meta(StationMatch.LATCH, true)
	await _go(m, row["system"] as int)
	await _frames(20)
	_check("in a match: nothing at all", m.signals.current().is_empty() and m.signals.spots().is_empty() and m.signals.crates.is_empty()
			and m.signals.body == null and m.signals.solid_bodies().is_empty() and not m.state.finds.has("part"))
	await _drop(m)
	m = await _new(row)
	await _go(m, row["system"] as int)
	m.state.shared["rows"] = 1
	await _frames(20)
	_check("in the lasting world: nothing at all", m.signals.current().is_empty() and m.signals.spots().is_empty()
			and m.signals.crates.is_empty() and m.signals.solid_bodies().is_empty())
	await _drop(m)


# --- frame times ----------------------------------------------------------------------------------

## The frames after an arrival in `system` at `time`: [worst ms, mean ms, worst ms of the sites' own step]. Without the
## sites when `with` is false.
func _measure(system: int, time: float, with: bool) -> Array[float]:
	var state := GameState.new_game(1)
	state.world_time = time
	var m := await _boot(state)
	var sites := m.signals
	if with:
		sites.set_physics_process(false)   # stepped by hand, to time it
	else:
		m.signals = null
		sites.queue_free()
	m.jump._begin(system, true, 0.05)
	for i in 3000:
		await physics_frame
		# The first step after the arrival belongs to the measured frames: it looks up what is there and begins it.
		if m.jump.state == JumpController.State.IDLE and m.state.current_system == system:
			break
		if with:
			sites._physics_process(1.0 / 60.0)
	var worst := 0.0
	var sum := 0.0
	var own := 0.0
	var last := Time.get_ticks_usec()
	const FRAMES := 420
	for i in FRAMES:
		await physics_frame
		var now := Time.get_ticks_usec()
		var ms := (now - last) / 1000.0
		last = now
		if with:
			var t0 := Time.get_ticks_usec()
			sites._physics_process(1.0 / 60.0)
			own = maxf(own, (Time.get_ticks_usec() - t0) / 1000.0)
		if i > 0:
			worst = maxf(worst, ms)
			sum += ms
	if with:
		_check("all of it stood in the measured time", not sites.busy())
	await _drop(m)
	return [worst, sum / (FRAMES - 1), own]


func _part_frames() -> void:
	var cases: Array = []   # [name, system, time]
	for kind: String in ["cache", "derelict", "distress", "rock", "box"]:
		var row := _find(kind)
		cases.append([kind, row["system"], row["time"]])
	var trap := _find("distress", true)
	cases.append(["trap", trap["system"], trap["time"]])
	var relics := Signals.relics(GameState.new_game(1))
	for r in relics:
		cases.append([r["name"], r["system"], 1000.0])
	# Once over everything first: shaders, libraries and the hulls of a first build are no part of the difference.
	for c: Array in cases:
		await _measure(c[1] as int, c[2] as float, true)
	print("frame times, 420 frames after arrival, ms: worst/mean with, worst/mean without, own step worst")
	var worst_own := 0.0
	var worst_over := -INF
	for c: Array in cases:
		var without := await _measure(c[1] as int, c[2] as float, false)
		var with := await _measure(c[1] as int, c[2] as float, true)
		print("  %-18s with %6.1f /%5.2f   without %6.1f /%5.2f   own %5.2f" % [c[0], with[0], with[1], without[0], without[1], with[2]])
		worst_own = maxf(worst_own, with[2])
		worst_over = maxf(worst_over, with[0] - without[0])
	print("worst own step %.2f ms, worst frame over without %.2f ms" % [worst_own, worst_over])
	_check("no own step above 12 ms", worst_own <= 12.0, "%.2f" % worst_own)
	_check("no frame 12 ms above without", worst_over <= 12.0, "%.2f" % worst_over)
