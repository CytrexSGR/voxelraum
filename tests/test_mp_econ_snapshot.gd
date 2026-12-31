extends SceneTree
## Host and client under the v3 arm of `data/lab/knobs.json` (decisions "2026-12-15 exact econ resume with route spread"): a client that takes the host's
## snapshot in the middle of a game (galaxy and faction sim with the economy, through JSON as the wire does, the economy bound to the galaxy's owners as
## `GameState` does) runs on with the very economy the host runs: `EconSim.fingerprint()` (the desync check of MP stage 2) and the faction sim's fingerprint
## agree after every tick of the next 2 game hours. The sim is the real advancing one (wars, ownership flips, raids), not a static one.
## Snapshot moments per seed 1-4: after 30 min (the cold start is still spreading), after 3 h; and for seed 3 the first tick after 4 h at which a flip has
## consumers waiting for their rebuild (found by running the host on, at most 24 h).
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_mp_econ_snapshot.gd [-- --seeds=1,2]

const TICK_S := 10.0
const TICKS_2H := 720

var _failed := 0


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	StartScreen.shown = true
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var seeds: Array[int] = [1, 2, 3, 4]
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--seeds="):
			seeds = []
			for p in a.substr(8).split(",", false):
				seeds.append(p.to_int())
	var snap := LabKnobs.resolved()
	var v3 := ((LabKnobs.schema().get("arms", {}) as Dictionary).get("v3", {}) as Dictionary)
	var r := LabKnobs.apply({"tuning": v3.get("tuning", {})})
	assert(not r.has("error"), str(r))
	var was_enabled := Tuning.g().econ_enabled
	Tuning.g().econ_enabled = true
	for seed_value in seeds:
		_seed(seed_value)
	Tuning.g().econ_enabled = was_enabled
	LabKnobs.restore(snap)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _ctx() -> Dictionary:
	return {"home_defence": SimBench.home_defence(5, false), "home_external": false, "player_system": -1, "rep": {}, "pirate_level": 0}


func _tick(sim: FactionSim, k: int) -> void:
	var now := float(k + 1) * TICK_S
	sim.advance(now, _ctx())
	sim.econ_tick({"now": now + 0.5 * TICK_S, "home_offers": {}})


func _seed(seed_value: int) -> void:
	var host := FactionSim.fresh(Galaxy.generate(seed_value, Factions.all()), Factions.all())
	var k := 0
	for stop: int in [180, 1080]:
		while k < stop:
			_tick(host, k)
			k += 1
		k = _snapshot_run(host, k, "seed %d at %d min" % [seed_value, k / 6])
	if seed_value == 3:
		var limit := 24 * 360
		while k < limit and not (k > 1440 and not host.econ._cache_pending.is_empty()):
			_tick(host, k)
			k += 1
		_check("seed 3: a flip with waiting consumers was found (tick %d, %d waiting)" % [k, host.econ._cache_pending.size()], not host.econ._cache_pending.is_empty())
		k = _snapshot_run(host, k, "seed 3 at tick %d with %d consumers waiting" % [k, host.econ._cache_pending.size()])


## Takes the snapshot of `host` after its tick `k - 1`, loads a client from it, then runs both (the host is the original, never reloaded) for 2 h and
## compares after every tick. Returns the tick the host stands at afterwards.
func _snapshot_run(host: FactionSim, k: int, label: String) -> int:
	var wire := JSON.stringify({"galaxy": host.galaxy.to_dict(), "sim": host.to_dict()})
	var client := _client(wire)
	_check("%s: client fingerprints equal right after the load (econ %x, sim %x)" % [label, host.econ.fingerprint(), host.fingerprint()],
		client.econ.fingerprint() == host.econ.fingerprint() and client.fingerprint() == host.fingerprint())
	var first := -1
	var first_what := ""
	for i in TICKS_2H:
		_tick(host, k + i)
		_tick(client, k + i)
		if first < 0 and host.econ.fingerprint() != client.econ.fingerprint():
			first = i
			first_what = "econ"
		if first < 0 and host.fingerprint() != client.fingerprint():
			first = i
			first_what = "sim"
	_check("%s: 2 h later every tick the host and the client agree (first disagreement tick %d %s; econ %x, shipments %d)" % [label, first, first_what, host.econ.fingerprint(), host.econ.shipments.size()],
		first < 0)
	return k + TICKS_2H


## A client from a wire snapshot: galaxy and sim as the load path builds them (`GameState`).
func _client(wire: String) -> FactionSim:
	var d := JSON.parse_string(wire) as Dictionary
	var g := Galaxy.from_dict(d["galaxy"] as Dictionary)
	var s := FactionSim.from_dict(d["sim"] as Dictionary)
	s.bind(g)
	return s
