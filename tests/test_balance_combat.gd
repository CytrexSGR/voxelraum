extends SceneTree
## Combat 2, package K7 (docs/plan-combat-2.md, decision 7): balance in seconds to kill.
## Reference ships are `Fleet.blueprint(class, "shipwrights", seed 1)` (armed by `Loadouts`), the target is frozen
## 300 m away and breaks at `enemy_break_hull`; the attacker's guns are held on the target's centre of mass and its
## turrets fire automatically. The target's turret mode is HOLD (no return fire, point defence still shoots missiles).
## Run (the flag makes the physics tick count, not the wall clock, drive the run: minutes instead of hours):
##   godot --audio-driver Dummy --headless --fixed-fps 60 --path . --script tests/test_balance_combat.gd -- [--only=matrix|rules|missiles|station] [--full] [--regress]
## Default: the diagonal and the first off-diagonal of the decision 7 table (9 matchups), then the rules; `--full`
## measures every cell with a window. `--regress` re-runs test_combat.gd and test_raid.gd --mounts (balance, wave).
## Prints TTK lines (the table), RULE lines and `failed: N`.

const FAC := "shipwrights"
const DIST := 300.0
const SEED := 1
const CLASSES: Array[String] = ["fighter", "corvette", "frigate", "cruiser", "capital"]
const INF_HI := 100000.0
## Windows of decision 7 (seconds): WINDOWS[attacker][target] = [lo, hi]; a missing key = not measured ("-").
const WINDOWS := {
	"fighter": {"fighter": [8.0, 14.0], "corvette": [30.0, 50.0], "frigate": [90.0, 150.0]},
	"corvette": {"fighter": [5.0, 9.0], "corvette": [15.0, 25.0], "frigate": [45.0, 75.0], "cruiser": [150.0, INF_HI]},
	"frigate": {"fighter": [3.0, 6.0], "corvette": [8.0, 14.0], "frigate": [20.0, 35.0], "cruiser": [60.0, 100.0]},
	"cruiser": {"fighter": [2.0, 4.0], "corvette": [5.0, 9.0], "frigate": [12.0, 20.0], "cruiser": [30.0, 50.0], "capital": [90.0, 150.0]},
	"capital": {"fighter": [0.0, 3.0], "corvette": [3.0, 6.0], "frigate": [8.0, 14.0], "cruiser": [18.0, 30.0], "capital": [45.0, 75.0]},
}

## Pirates against the player's ship (night balance N7, re-set by B1 on 2026-12-07, docs/plan-day-balance.md): a pirate of
## the class, armed like a raid ship (guns on `pirate_dmg_scale`, level 0, turrets on `npc_turret_scale x firepower`),
## against `Blueprints.player()` frozen 300 m away (toughness 1, HOLD) WITH its starter shield (one SHIELD_M, dressed as
## Main dresses it). The player gets time to react; the heavier the class the shorter the window may be (owner is a
## builder). A frozen target is the worst case, a flying player is hit less. The windows were pre-registered before the
## first run on the shielded blueprint: a miss is not re-tuned and the window is not moved, it goes to KNOWN_GAPS.
const PIRATE_WINDOWS := {
	"fighter": [20.0, 60.0], "corvette": [15.0, 45.0], "frigate": [12.0, 40.0], "cruiser": [10.0, 35.0], "capital": [8.0, 30.0],
}

## Windows and rules the shipped numbers do not meet (docs/decisions.md, "Combat 2, K7"): reported as GAP, not relaxed.
## `--strict` turns every GAP into a failure. A gap that is met shows as "now ok": remove it from the list.
const KNOWN_GAPS: Array[String] = [
	# Night balance N7 (2026-12-07), see docs/decisions.md. Cells that stay out of window with F / T / S alone:
	"corvette>cruiser",   # window >= 150 s needs a cruiser about 7x tougher against a corvette; its armour is the lever, not the class number
	"frigate>fighter", "cruiser>fighter",   # one volley breaks a fighter hull (2.0 s and 1.4 s, 64 % / 53 % hull left at the kill): overkill, not dps
	"frigate>cruiser",   # 23.8 s, window 60-100: every other cruiser row (cruiser>cruiser, capital>cruiser) wants the cruiser soft
	"cruiser>frigate",   # 22.9 s, window 12-20: pinned between corvette>frigate (45+) and cruiser>cruiser (30+)
	"capital>corvette",  # 2.9 s, window 3-6: a corvette dies to a capital volley at the core
	"shields:frigate",   # 47 % cut, window 25-45: the frigate's armour (toughness 2.8) dominates the no-shield time, median noisy
	"shields:corvette",  # noisy: cut 26 % with seeds 1-5, 46 % with seeds 51-55 (window 25-45): the seed spread is wider than the window
	"station",           # SHIELD_L vs a wave of 2: holds on seed 11 only (seeds 11-13 summed it is not reliably ahead), see _rule_station
	# B1 (2026-12-07, docs/plan-day-balance.md): the starter ship has a shield now. fvp:cruiser / fvp:capital left the list
	# (19.6 s / 9.0 s, "now ok" on both seed sets). A pirate cruiser misses its pre-registered window (not re-tuned,
	# window not moved): 36.6 s (`--full`) and 36.9 s (`--full --seed0=50`) against 10-35. B1, docs/decisions.md.
	"pirate:cruiser",
]
# Night gate (2026-12-07): the runs are bit-deterministic per seed set, so a verdict never flips between runs on one sha.
# A cell stays here only when it is out of window for both seed sets (`--seed0=0` and `--seed0=50`).

var _failed := 0
var _gaps := 0
var _strict := false
var _holder: Node3D
var _combat: Combat
var _full := false
var _regress := false
var _runs := 5   # median of this many seeds per cell (Rand.seed_all(seed0 + k + 1))
var _seed0 := 0
var _dt := 1.0 / 60.0   # one physics tick; `--ticks=N` changes the tick rate (frame-rate independence check)
var _seed_n := 1   # seed of the current fight; every scenario starts from `Rand.seed_all(_seed_n)`
var _cache := {}   # "att>tgt" -> ttk
var _cause := {}   # "att>tgt" -> what ended it


func _check(name: String, ok: bool, reason := "", gap := "") -> void:
	if ok:
		print("PASS ", name, "  (now ok, drop %s from KNOWN_GAPS)" % gap if gap != "" and KNOWN_GAPS.has(gap) else "")
	elif gap != "" and KNOWN_GAPS.has(gap) and not _strict:
		print("GAP  ", name, ": ", reason)
		_gaps += 1
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


func _run() -> void:
	await process_frame
	InputSetup.install()
	VoxelBody.async_meshing = false
	Fleet.warm_up()
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
		elif a == "--strict":
			_strict = true
		elif a == "--full":
			_full = true
		elif a == "--regress":
			_regress = true
		elif a.begins_with("--ticks="):
			Engine.physics_ticks_per_second = maxi(a.substr(8).to_int(), 10)
			_dt = 1.0 / float(Engine.physics_ticks_per_second)
		elif a.begins_with("--seed0="):
			_seed0 = a.substr(8).to_int()
		elif a.begins_with("--runs="):
			_runs = maxi(a.substr(7).to_int(), 1)
		elif a.begins_with("--loadouts="):
			# --loadouts=/tmp/x.json : another loadout file (calibration sweeps of firepower / toughness).
			Loadouts.path_override = a.substr(11)
		elif a.begins_with("--tune="):
			# --tune=npc_turret_scale=0.3 : a Tuning knob for a calibration sweep (not for the gate).
			var kv := a.substr(7).split("=")
			if kv.size() == 2 and kv[0] in Tuning.g():
				Tuning.g().set(kv[0], kv[1].to_float())
	if only == "" or only == "matrix":
		await _matrix()
	if only == "" or only == "pirate":
		await _pirate_rows()
	if only == "" or only == "player":
		await _player_rows()
	if only == "" or only == "rules":
		await _rules_shield()
		await _rules_right_tool()
	if only == "" or only == "missiles":
		await _rules_missiles()
	if only == "" or only == "station":
		await _rule_station()
	if only == "stationgrid":
		await _station_grid()
	if only == "raid":
		await _print_raid()
	if only == "home":
		await _rule_home_defence()
	elif only == "":
		_home_in_own_process()
	if _regress:
		_regression()
	await _fresh()
	print("gaps: ", _gaps)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- scene helpers ---------------------------------------------------------------------------

func _fresh() -> void:
	if _holder != null:
		_holder.queue_free()
		await physics_frame
		await physics_frame
	Rand.seed_all(_seed_n)
	_holder = Node3D.new()
	root.add_child(_holder)
	VoxelBody.debris_parent = _holder
	_combat = Combat.new()
	_holder.add_child(_combat)


## A reference ship (`mutate` may rewrite the blueprint grid first). Team 0 attacks, team 1 is the target.
func _spawn(cls: String, fac: String, team: int, at: Vector3, mutate := Callable()) -> Ship:
	var is_player := cls == "player"
	var bp := Blueprints.player() if is_player else Fleet.blueprint(cls, fac, SEED)
	if mutate.is_valid():
		mutate.call(bp["grid"] as VoxelGrid)
	var basis := Basis(Vector3.UP, PI) if team == 1 else Basis.IDENTITY
	var s := Fleet.spawn(_holder, bp, team, fac, Transform3D(basis, at))
	if is_player:
		# Main spawns the player ship without class rows: full toughness 1, no scales.
		s.toughness = 1.0
		s.shield_scale = 1.0
		s.dmg_scale = 1.0
		if s.shield != null:
			s.shield.rescan()   # the shield reads the scale only on attach and on voxels_changed
	elif fac == "pirates" and team == 0:
		s.dmg_scale = Tuning.g().pirate_dmg_scale   # what PirateAI / RaidDirector set when the raid ship starts
	s.mode = Ship.Mode.COMBAT
	s.freeze = true
	s.can_sleep = false
	if team == 1:
		s.turret_mode = TurretSystem.Mode.HOLD
	s.reset_physics_interpolation()
	return s


## Padded indices of the cells with one of `ids`.
func _cells_of(g: VoxelGrid, ids: Array[int]) -> PackedInt32Array:
	var out := PackedInt32Array()
	for id in ids:
		var i := g.cells.find(id, 0)
		while i >= 0:
			out.append(i)
			i = g.cells.find(id, i + 1)
	out.sort()
	return out


## Every weapon anchor of the grid, as {"i": padded index, "id": block}.
const GUN_IDS: Array[int] = [Blocks.LASER_M, Blocks.CANNON_S, Blocks.MISSILE_S]
const TURRET_IDS: Array[int] = [Blocks.TURRET, Blocks.CANNON_M, Blocks.MISSILE_M, Blocks.FLAK_M]


func _swap_all(g: VoxelGrid, from_ids: Array[int], to_id: int) -> int:
	var n := 0
	for i in _cells_of(g, from_ids):
		if Modules.swap_anchor(g, g.coords(i), to_id):
			n += 1
	return n


## Nominal damage per second of the armed ship (ship guns, turrets, launchers; point defence excluded).
func _nominal_dps(s: Ship) -> float:
	var total := 0.0
	for id: int in [Blocks.LASER_M, Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.TURRET, Blocks.CANNON_M, Blocks.MISSILE_M,
			Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L]:
		var d := Weapons.for_block(id)
		if d != null:
			total += float(s.grid.count_of(id)) * Weapons.dps(d, s.faction)
	return total


## One steady fight: attacker at the origin facing -Z, target 300 m ahead. Returns {"ttk" (-1 = not broken within
## `limit_s`), "hull" (target hull fraction at the end), "dps" (attacker nominal dps)}.
func _fight(att_cls: String, tgt_cls: String, limit_s: float, att_mut := Callable(), tgt_mut := Callable(),
		att_fac := FAC, tgt_fac := FAC) -> Dictionary:
	await _fresh()
	var att := _spawn(att_cls, att_fac, 0, Vector3.ZERO, att_mut)
	var tgt := _spawn(tgt_cls, tgt_fac, 1, Vector3(0, 0, -DIST), tgt_mut)
	await physics_frame
	var ttk := -1.0
	var n := int(limit_s / _dt)
	for i in n:
		if not tgt.alive:
			ttk = float(i) * _dt
			break
		att.aim_point = tgt.com_world()
		att.soft_target = tgt
		att.cmd_fire = true
		att.cmd_fire_secondary = true
		await physics_frame
	var res := {"ttk": ttk, "hull": tgt.hull_fraction(), "dps": _nominal_dps(att), "core": tgt.anchor < 0}
	return res


## Median ttk of `_runs` fights, one `Rand.seed_all` seed each (physics itself is bit-deterministic once the random draws are seeded, see decisions "Night gate"); -1 = not broken.
## Every seed is flown, also once the median is settled: missiles, shields and targeting stagger on the physics frame number,
## so a fight flown or skipped changes the results of the cells after it.
func _median(att_cls: String, tgt_cls: String, limit_s: float, att_mut := Callable(), tgt_mut := Callable(),
		att_fac := FAC, tgt_fac := FAC) -> Dictionary:
	var ts: Array[float] = []
	var last := {}
	for k in _runs:
		_seed_n = _seed0 + k + 1
		last = await _fight(att_cls, tgt_cls, limit_s, att_mut, tgt_mut, att_fac, tgt_fac)
		ts.append(last["ttk"] as float if (last["ttk"] as float) >= 0.0 else limit_s * 10.0)
	_seed_n = _seed0 + 1
	ts.sort()
	var t := ts[ts.size() / 2]
	last["ttk"] = t if t < limit_s * 10.0 else -1.0
	last["runs"] = ts
	return last


func _window(att: String, tgt: String) -> Array:
	var row: Dictionary = WINDOWS.get(att, {})
	return row.get(tgt, []) as Array


func _fmt_window(w: Array) -> String:
	if w.is_empty():
		return "-"
	var hi := w[1] as float
	return "%.0f-%.0f" % [w[0] as float, hi] if hi < INF_HI else ">= %.0f" % [w[0] as float]


## TTK of one class matchup, cached.
func _ttk(att: String, tgt: String) -> float:
	var key := "%s>%s" % [att, tgt]
	if _cache.has(key):
		return _cache[key] as float
	var w := _window(att, tgt)
	var lim := 400.0 if w.is_empty() else minf(maxf((w[1] as float) * 2.5, 60.0), 500.0)
	var r := await _median(att, tgt, lim)
	var t := r["ttk"] as float
	_cache[key] = t
	_cause[key] = "%s, runs %s" % ["core shot" if (r["core"] as bool) else "hull %.0f%%" % ((r["hull"] as float) * 100.0), str(r["runs"])]
	return t


# --- decision 7: the table --------------------------------------------------------------------

func _matrix() -> void:
	var pairs: Array[Array] = []
	for k in CLASSES.size():
		pairs.append([CLASSES[k], CLASSES[k]])
	for k in CLASSES.size() - 1:
		pairs.append([CLASSES[k], CLASSES[k + 1]])
	if _full:
		pairs.clear()
		for a in CLASSES:
			for t in CLASSES:
				if not _window(a, t).is_empty():
					pairs.append([a, t])
	for p in pairs:
		var a := p[0] as String
		var t := p[1] as String
		var w := _window(a, t)
		var key := "%s>%s" % [a, t]
		var ttk := await _ttk(a, t)
		var ok := not w.is_empty() and ttk >= 0.0 and ttk >= (w[0] as float) and ttk <= (w[1] as float)
		print("TTK %-8s -> %-8s %6.1f s  window %-9s %-3s (%s)" % [a, t, ttk, _fmt_window(w), "ok" if ok else "OUT", _cause.get(key, "")])
		_check("ttk %s" % key, ok, "%.1f s, window %s" % [ttk, _fmt_window(w)], key)


## Information: the player's starter ship (guns on scale 1) against one ship of each class, to see what the NPC scales do to the player's side.
func _player_rows() -> void:
	for c in CLASSES:
		var r := await _median("player", c, 300.0, Callable(), Callable(), "player", FAC)
		print("TTK player   -> %-8s %6.1f s  (info, %s, runs %s)" % [c, r["ttk"] as float, "core shot" if (r["core"] as bool) else "hull %.0f%%" % ((r["hull"] as float) * 100.0), str(r["runs"])])


## Pirate of each class against the player's ship (PIRATE_WINDOWS), and the same class of the reference faction (information
## for the hostile-faction case, same windows, gaps are listed as "fvp:<class>").
func _pirate_rows() -> void:
	for fac: String in ["pirates", FAC]:
		for c in CLASSES:
			var w: Array = PIRATE_WINDOWS[c]
			var r := await _median(c, "player", maxf((w[1] as float) * 3.0, 60.0), Callable(), Callable(), fac, "player")
			var ttk := r["ttk"] as float
			var ok := ttk >= (w[0] as float) and ttk <= (w[1] as float)
			var nm := "pirate" if fac == "pirates" else "faction"
			print("TTK %s-%-8s -> player   %6.1f s  window %-9s %-3s (%s, runs %s)" % [nm, c, ttk, _fmt_window(w), "ok" if ok else "OUT",
					"core shot" if (r["core"] as bool) else "hull %.0f%%" % ((r["hull"] as float) * 100.0), str(r["runs"])])
			_check("ttk %s-%s>player" % [nm, c], ok, "%.1f s, window %s" % [ttk, _fmt_window(w)], ("pirate:%s" if fac == "pirates" else "fvp:%s") % c)


# --- rules ----------------------------------------------------------------------------------

## Generators off: the shield bubble's share of the fight (corvette and up, same-class attacker).
func _rules_shield() -> void:
	var strip := func(g: VoxelGrid) -> void:
		_swap_all(g, [Blocks.SHIELD_M], Blocks.CARGO_M)
		_swap_all(g, [Blocks.SHIELD_L], Blocks.CARGO_L)
	for c: String in ["corvette", "frigate", "cruiser", "capital"]:
		var with_s := await _ttk(c, c)
		var w := _window(c, c)
		var r := await _median(c, c, minf(maxf((w[1] as float) * 2.5, 60.0), 500.0), Callable(), strip)
		var without := r["ttk"] as float
		var cut := 1.0 - without / with_s if with_s > 0.0 and without >= 0.0 else -1.0
		print("RULE shields %-8s with %.1f s, generators removed %.1f s, cut %.0f %% (window 25-45; runs without %s)" % [c, with_s, without, cut * 100.0, str(r["runs"])])
		_check("shields matter: %s target loses 25-45 %% of its ttk without generators" % c, cut >= 0.25 and cut <= 0.45, "cut %.2f" % cut, "shields:%s" % c)


## Lasers against a shield, cannons against armour: same hull and slots, equal nominal dps (normalised).
func _rules_right_tool() -> void:
	var lasers := func(g: VoxelGrid) -> void:
		_swap_all(g, GUN_IDS, Blocks.LASER_M)
		_swap_all(g, TURRET_IDS, Blocks.TURRET)
	var cannons := func(g: VoxelGrid) -> void:
		_swap_all(g, GUN_IDS, Blocks.CANNON_S)
		_swap_all(g, TURRET_IDS, Blocks.CANNON_M)
	var res := {}
	for tgt: Array in [["shipwrights", "shielded"], ["pirates", "unshielded armoured"]]:
		var fac := tgt[0] as String
		var l := await _median("corvette", "corvette", 200.0, lasers, Callable(), FAC, fac)
		var k := await _median("corvette", "corvette", 200.0, cannons, Callable(), FAC, fac)
		res[fac] = [l, k]
		var tl := l["ttk"] as float
		var tk := k["ttk"] as float
		# Damage needed = ttk x nominal dps; the smaller number is the better tool.
		var nl := tl * (l["dps"] as float)
		var nk := tk * (k["dps"] as float)
		print("RULE tool vs %s corvette: lasers %.1f s (dps %.0f), cannons %.1f s (dps %.0f), nominal damage to kill %.0f vs %.0f" % [tgt[1], tl, l["dps"] as float, tk, k["dps"] as float, nl, nk])
		if fac == "shipwrights":
			var gain := 1.0 - nl / nk if nk > 0.0 and tl >= 0.0 and tk >= 0.0 else -1.0
			_check("vs a shielded corvette lasers kill >= 15 %% faster than cannons of equal nominal dps (%.0f %%; measured 22-25 %%, cannon time varies 29-34 s)" % (gain * 100.0), gain >= 0.15, "gain %.2f" % gain)
		else:
			var gain := 1.0 - nk / nl if nl > 0.0 and tl >= 0.0 and tk >= 0.0 else -1.0
			_check("vs an unshielded armoured corvette cannons kill >= 25 %% faster than lasers of equal nominal dps (%.0f %%)" % (gain * 100.0), gain >= 0.25, "gain %.2f" % gain)


## Missiles against point defence: a frigate salvo of 2 x missile_m (8 missiles) at a frigate.
func _rules_missiles() -> void:
	var two_launchers := func(g: VoxelGrid) -> void:
		# Exactly two missile_m on the hull, no other turret; everything else is a laser the test ignores.
		var launchers := 0
		for i in _cells_of(g, TURRET_IDS):
			var want := Blocks.MISSILE_M if launchers < 2 else Blocks.TURRET
			if Modules.swap_anchor(g, g.coords(i), want) and want == Blocks.MISSILE_M:
				launchers += 1
	var no_flak := func(g: VoxelGrid) -> void:
		_swap_all(g, [Blocks.FLAK_M], Blocks.TURRET)
	var no_pd := func(g: VoxelGrid) -> void:
		_swap_all(g, [Blocks.FLAK_M], Blocks.TURRET)
		for i in _cells_of(g, [Blocks.PD_S]):
			g.cells[i] = Blocks.ARMOR
	var cases: Array = [["2 PD_S", no_flak, 0.5, 1.0], ["2 PD_S + flak_m", Callable(), 0.75, 1.0], ["no PD", no_pd, 0.0, 0.10]]
	for c: Array in cases:
		# Three salvos pooled: eight missiles per run are too few for a stable share.
		var counts := {"launched": 0, "intercepted": 0, "expired": 0, "blasts": 0}
		for rep in 3:
			_seed_n = _seed0 + rep + 1
			await _fresh()
			var att := _spawn("frigate", FAC, 0, Vector3.ZERO, two_launchers)
			var tgt := _spawn("frigate", FAC, 1, Vector3(0, 0, -MISSILE_DIST), c[1] as Callable)
			_combat.missile_launched.connect(func(_s: VoxelBody, _t: VoxelBody) -> void: counts["launched"] = (counts["launched"] as int) + 1)
			_combat.missile_destroyed.connect(func(_p: Vector3, hit: bool, _t: int, _s: VoxelBody) -> void:
				counts["intercepted" if hit else "expired"] = (counts["intercepted" if hit else "expired"] as int) + 1)
			_combat.exploded.connect(func(_p: Vector3, _r: float) -> void: counts["blasts"] = (counts["blasts"] as int) + 1)
			await physics_frame
			# One salvo only: the launchers' reload (8 s) outlasts the window.
			for i in int(6.0 / _dt):
				att.aim_point = tgt.com_world()
				att.soft_target = tgt
				await physics_frame
		var launched := counts["launched"] as int
		var lost := (counts["intercepted"] as int) + (counts["expired"] as int)
		var frac := float(lost) / float(maxi(launched, 1))
		print("RULE missiles vs %s: launched %d, shot down %d, expired %d, detonated %d -> %.0f %% lost" % [c[0] as String, launched, counts["intercepted"] as int, counts["expired"] as int, counts["blasts"] as int, frac * 100.0])
		_check("missiles vs %s: %.0f %% lost, window %.0f-%.0f %%" % [c[0] as String, frac * 100.0, (c[2] as float) * 100.0, (c[3] as float) * 100.0],
				launched >= 24 and frac >= (c[2] as float) and frac <= (c[3] as float), "launched %d lost %d" % [launched, lost])


const MISSILE_DIST := 600.0


# --- station ----------------------------------------------------------------------------------

## The 15x6x15 starter station of test_raid (two mounted turrets on the roof), optionally with a SHIELD_L hung under
## the hull (on the roof it would block the turrets' fire).
## Roof turret anchors in the order they are added (the first two are the starter station's).
const ROOF_TURRETS: Array[Vector3i] = [Vector3i(2, 9, 2), Vector3i(12, 9, 12), Vector3i(12, 9, 2), Vector3i(2, 9, 12), Vector3i(7, 9, 2),
	Vector3i(7, 9, 12), Vector3i(2, 9, 7), Vector3i(12, 9, 7)]


func _make_station(with_shield: bool, turrets := 2) -> VoxelBody:
	var g := VoxelGrid.new(15, 14, 15)
	for z in 15:
		for y in range(3, 9):
			for x in 15:
				g.set_at(x, y, z, Blocks.S_HULL)
	g.set_at(7, 6, 7, Blocks.CORE)
	for k in mini(turrets, ROOF_TURRETS.size()):
		Modules.stamp(g, ROOF_TURRETS[k], Blocks.TURRET, 0)
	if with_shield:
		var ok := Modules.stamp(g, Vector3i(7, 2, 7), Blocks.SHIELD_L, Modules.from_face(Vector3i(0, -1, 0), 0))
		_check("station: SHIELD_L stamps under the hull", ok, "stamp refused")
	var b := VoxelBody.new()
	_holder.add_child(b)
	b.setup(g, 1.0, true)
	b.anchor = g.first_of(Blocks.CORE)
	b.reset_physics_interpolation()
	MountSystem.attach(b)
	Combat.dress(b)
	var ts := TurretSystem.new()
	ts.owner_body = b
	ts.team = 0
	b.add_child(ts)
	ts.rescan()
	return b


## One live raid of two pirates (`RaidDirector.wave_size` == 2) at the station. Returns {"win", "turrets", "seconds"}.
func _raid(with_shield: bool, pirates := 2, turrets := 2, seed_k := 0) -> Dictionary:
	await _fresh()
	Rand.seed_all(_seed0 + 11 + seed_k)   # raiders spawn and fire from seeded randomness: the verdict repeats per seed set
	var st := _make_station(with_shield, turrets)
	var idx := 0
	for i in 60:
		if RaidDirector.wave_size(i) == pirates:
			idx = i
			break
	var d := RaidDirector.new()
	d.station = st
	d.player = null
	d.world = _holder
	root.add_child(d)
	d.first_time = 0.1
	d.warn_time = 0.1
	d.time_left = 0.1
	d.raid_index = idx
	# This rule measures a wave of exactly `pirates` raiders; the director's budget plan (P7) is pinned to it.
	d.wave_index = idx
	d.wave_force = {"raider": pirates}
	var started := false
	var t0 := 0.0
	var lost := false
	var clear := -1.0
	for i in int(240.0 / _dt):
		await physics_frame
		if not started and d.phase == RaidDirector.Phase.WAVE:
			started = true
			t0 = float(i) * _dt
		if d.phase == RaidDirector.Phase.LOST:
			lost = true
			break
		if started and d.raiders().is_empty():
			clear = float(i) * _dt - t0
			break
	var left := Modules.units(st.grid, Blocks.TURRET)
	d.queue_free()
	return {"win": clear >= 0.0 and not lost, "turrets": left, "seconds": clear}


func _rule_station() -> void:
	# A SHIELD_L soaks the first volleys of a small wave, but the effect depends on the draw: on seed 11 it keeps one turret
	# more (2 and 3 turrets vs 2 pirates), on seeds 12-14 it does not (review of N7). So the rule is tested over three seeds
	# (`_seed0` + 11..13) and as a sum, and it stays a KNOWN_GAP ("station") until the shield is tuned for it.
	var wins := 0
	var sum_plain := 0
	var sum_shield := 0
	var n := 0
	for k in 3:
		for nt: int in [2, 3]:
			var plain := await _raid(false, 2, nt, k)
			var shield := await _raid(true, 2, nt, k)
			print("RULE station seed %d, raid of 2 pirates, %d turrets: no shield %d left in %.1f s, SHIELD_L %d left in %.1f s" % [
					_seed0 + 11 + k, nt, plain["turrets"] as int, plain["seconds"] as float, shield["turrets"] as int, shield["seconds"] as float])
			n += 1
			sum_plain += plain["turrets"] as int
			sum_shield += shield["turrets"] as int
			if shield["win"] as bool:
				wins += 1
	_check("station with a SHIELD_L clears the raid (6 raids: 3 seeds x 2 and 3 turrets)", wins == n, "cleared %d of %d" % [wins, n], "station")
	_check("station with a SHIELD_L keeps >= 1 turret more on average than without (6 raids)",
			sum_shield >= sum_plain + n, "turrets left summed: %d with the shield, %d without, over %d raids" % [sum_shield, sum_plain, n], "station")


## Exploration (`--only=stationgrid`): waves of 2-4 pirates against 2/3/5 roof turrets, with and without a SHIELD_L. Prints GRID lines.
func _station_grid() -> void:
	for nt: int in [2, 3, 5]:
		for np: int in [2, 3, 4]:
			for sh: bool in [false, true]:
				var r := await _raid(sh, np, nt)
				print("GRID turrets=%d pirates=%d shield=%s cleared=%s in %.1f s, %d turrets left" % [nt, np, str(sh), str(r["win"]), r["seconds"] as float, r["turrets"] as int])


## Typical home defences against the biggest wave (4 pirates, no shield): 3 turrets do not hold (lost, or won with at most 1 turret
## left), 5 and 8 hold (docs/plan-faction-sim.md,
## night balance N7). Prints the turrets left and the time.
## The 8 turret raid is decided by the draw: how many turrets survive depends on which of them the raiders pick and when.
## Measured on 12 seeds, both on the hulls before the painted ones and after (the raiders fly `Blueprints.pirate`, so the
## library does not enter): every raid cleared, turrets left 7 5 8 8 8 7 8 8 8 8 6 7, mean 7.33, standard deviation 1.0.
## One seed against a limit of 6 therefore judged luck. It is now judged over `RAID_SEEDS` fights: every raid is cleared,
## and the mean of the turrets left stays at `RAID_MEAN_MIN`, the measured mean less more than twice the spread of a mean
## of that many seeds (1.0 / sqrt 8 = 0.35). The fights run side by side, each in its own process.
const RAID_SEEDS := 8
const RAID_MEAN_MIN := 6.5


## `--only=raid --seed-k=N`: one raid of 4 against 8 turrets, a line `RAID <seed> <won> <turrets left> <seconds>`.
func _print_raid() -> void:
	var k := 0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--seed-k="):
			k = a.substr(9).to_int()
	var r := await _raid(false, 4, 8, k)
	print("RAID %d %d %d %.1f" % [k, 1 if (r["win"] as bool) else 0, r["turrets"] as int, r["seconds"] as float])


func _raid_seeds() -> void:
	var threads: Array[Thread] = []
	for k in RAID_SEEDS:
		var t := Thread.new()
		t.start(_godot.bind("tests/test_balance_combat.gd", _child_args("raid", PackedStringArray(["--seed-k=%d" % k]))))
		threads.append(t)
	var rx := RegEx.create_from_string("(?m)^RAID (\\d+) (\\d) (\\d+) (-?[\\d.]+)")
	var won := 0
	var ran := 0
	var left: Array[int] = []
	for t in threads:
		var out := t.wait_to_finish() as String
		var m := rx.search(out)
		if m == null:
			print(out.right(600))
			continue
		ran += 1
		won += m.get_string(2).to_int()
		left.append(m.get_string(3).to_int())
	var sum := 0
	for n in left:
		sum += n
	var mean := float(sum) / float(maxi(left.size(), 1))
	print("RULE home defence: 8 turrets vs a wave of 4 over %d seeds: cleared %d, turrets left %s, mean %.2f" % [ran, won, str(left), mean])
	_check("home: 8 turrets clear a wave of 4 on every one of %d seeds" % RAID_SEEDS, ran == RAID_SEEDS and won == ran, "cleared %d of %d" % [won, ran], "home:8")
	_check("home: 8 turrets keep %.1f of them on average" % RAID_MEAN_MIN, ran == RAID_SEEDS and mean >= RAID_MEAN_MIN, "mean %.2f %s" % [mean, str(left)], "home:8")


func _child_args(only: String, extra := PackedStringArray()) -> PackedStringArray:
	var args := PackedStringArray()
	for a in OS.get_cmdline_user_args():
		if not a.begins_with("--only=") and a != "--regress":
			args.append(a)
	args.append("--only=" + only)
	args.append_array(extra)
	return args


func _rule_home_defence() -> void:
	var res := {}
	for n: int in [3, 5]:
		res[n] = await _raid(false, 4, n)
		var r: Dictionary = res[n]
		print("RULE home defence: %d turrets vs a wave of 4: cleared=%s in %.1f s, %d turrets left" % [n, str(r["win"]), r["seconds"] as float, r["turrets"] as int])
	var r3: Dictionary = res[3]
	var r5: Dictionary = res[5]
	_check("home: 3 turrets do not hold a wave of 4 (not cleared, or at most 1 turret left)", not ((r3["win"] as bool) and (r3["turrets"] as int) >= 2), str(r3), "home:3")
	_check("home: 5 turrets hold a wave of 4 (cleared, at most 1 turret lost)", (r5["win"] as bool) and (r5["turrets"] as int) >= 4, str(r5), "home:5")
	_raid_seeds()


# --- regression of the unchanged windows ---------------------------------------------------------

func _godot(script: String, args: PackedStringArray) -> String:
	var full: PackedStringArray = ["--audio-driver", "Dummy", "--headless", "--fixed-fps", "60", "--path", ProjectSettings.globalize_path("res://"), "--script", script]
	if not args.is_empty():
		full.append("--")
		full.append_array(args)
	var out: Array = []
	OS.execute(OS.get_executable_path(), full, out, true)
	return "".join(out as Array[String]) if not out.is_empty() else ""


## The home defence rules are one seeded fight each, and what flew before them changes it (shots, missiles and shields
## stagger on the physics frame): after longer table fights with other hulls the 8 turret raid kept 5 turrets instead of 7,
## though no fleet hull is in it. In its own process the verdict is that of `--only=home`, whatever ran before.
func _home_in_own_process() -> void:
	var out := _godot("tests/test_balance_combat.gd", _child_args("home"))
	for m in RegEx.create_from_string("(?m)^(RULE|PASS|FAIL|GAP ).*$").search_all(out):
		print(m.get_string())
	var failed := RegEx.create_from_string("(?m)^failed: (\\d+)").search(out)
	var gaps := RegEx.create_from_string("(?m)^gaps: (\\d+)").search(out)
	_check("home defence ran in its own process", failed != null and gaps != null, out.right(600))
	if failed != null and gaps != null:
		_failed += failed.get_string(1).to_int()
		_gaps += gaps.get_string(1).to_int()


func _regression() -> void:
	var tc := _godot("tests/test_combat.gd", PackedStringArray())
	_check("test_combat.gd stays green", tc.contains("failed: 0"), tc.right(300))
	var bal := _godot("tests/test_raid.gd", PackedStringArray(["--only=balance", "--mounts"]))
	var rx := RegEx.new()
	rx.compile("fight (\\d+\\.\\d) s")
	var fights := rx.search_all(bal)
	_check("test_raid balance B printed its fights", fights.size() >= 2, bal.right(300))
	for m in fights:
		var f := m.get_string(1).to_float()
		_check("lone AI pirate vs two mounted turrets: fight %.1f s in 8-14 s" % f, f >= 8.0 and f <= 14.0, str(f))
	var wave := _godot("tests/test_raid.gd", PackedStringArray(["--only=wave", "--raid=2", "--mounts"]))
	var rw := RegEx.new()
	rw.compile("cleared after (-?\\d+\\.\\d) s")
	var mw := rw.search(wave)
	_check("test_raid wave (raid 2) is cleared", mw != null and mw.get_string(1).to_float() >= 0.0, wave.right(300))
	print("REGRESS ", wave.right(250).strip_edges())
