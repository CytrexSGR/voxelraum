extends SceneTree
## S10 (docs/plan-sandbox-track.md): the compact save form of the economy block (`EconSave`, `"fmt": 2`).
## Pinned here: a live economy (fabric and home shipments in flight, stock, counters, loot, orders) packs, is clearly smaller than the
## legacy form, and survives save -> JSON -> load -> save with identical bytes and the same `econ_hash`; the old (pre-S10) format still
## loads, from a committed fixture; a shape the compact form has no slot for is saved in the old format instead of being cut;
## a damaged blob never crashes the load.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . --script tests/test_econ_save.gd

const FIXTURE := "res://tests/fixtures/econ_save_v1.json"
const TICK_S := 10.0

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
	_test_live(1)
	_test_live(2)
	_test_old_fixture()
	_test_fallback_and_damage()
	_test_edge_numbers()
	print("econ save: failed=%d" % _failed)
	quit(1 if _failed > 0 else 0)


## The dict as JSON text with sorted keys, after one JSON round trip (so ints from a live dict and floats from a parsed one compare equal).
static func _text(d: Dictionary) -> String:
	return JSON.stringify(JSON.parse_string(JSON.stringify(d)), "", true)


## Steps `ticks` econ ticks; at `offer_at` the home port offers steel (sell) into a drained market so a home shipment is in flight.
func _live(seed_value: int, ticks: int) -> FactionSim:
	var sim := FactionSim.fresh(Galaxy.generate(seed_value, Factions.all()), Factions.all())
	var e := sim.econ
	var offer := {"home": {"sys": sim.galaxy.home_id, "rows": {Economy.STEEL: {"side": "sell", "units": 60.0, "price": 0},
			Economy.IRIDIUM_ORE: {"side": "buy", "units": 40.0, "price": 0}}}}
	for k in ticks:
		if k == ticks - 10:
			for sid: int in e.sites:
				if (e._needs[sid] as Array[String]).has(Economy.STEEL):
					((e.site_state[sid] as Dictionary)["stock"] as Dictionary)[Economy.STEEL] = 0.0
		e.step(sim, {"now": float(k + 1) * TICK_S + 0.5 * TICK_S, "home_offers": offer if k == ticks - 10 or k % 360 == 0 else {}})
	e.loot_value[3] = 120.5
	e.set_orders("home", {"stahl": {"side": "buy", "units": 50.0, "price": 12}})
	return sim


func _test_live(seed_value: int) -> void:
	var tag := "seed %d" % seed_value
	var sim := _live(seed_value, 2160)
	var e := sim.econ
	var legacy := e._dict(false)
	var d := e.to_dict()
	var text := JSON.stringify(d)
	var legacy_len := JSON.stringify(legacy).length()
	var home := 0
	for s in e.shipments:
		if s.has("base"):
			home += 1
	print("  %s: %d sites, %d shipments (%d home), legacy %d bytes, compact %d bytes (%.0f %%)" % [tag, e.sites.size(), e.shipments.size(),
			home, legacy_len, text.length(), 100.0 * float(text.length()) / float(legacy_len)])
	_check("%s: the live economy packs (fmt 2), with shipments in flight and a home shipment" % tag, EconSave.is_packed(d) and e.shipments.size() > 10 and home >= 1,
			"fmt %s shipments %d home %d" % [str(d.get("fmt")), e.shipments.size(), home])
	_check("%s: the compact block is at most 60 %% of the legacy size" % tag, text.length() * 10 <= legacy_len * 6, "%d vs %d" % [text.length(), legacy_len])
	_check("%s: unpack gives back exactly the legacy dict" % tag, _text(EconSave.unpack(d)) == _text(legacy))
	var back := EconSim.from_dict(JSON.parse_string(text) as Dictionary, sim.galaxy, e._owners, e.t)
	_check("%s: econ_hash survives save -> JSON -> load" % tag, back.fingerprint() == e.fingerprint(), "%d vs %d" % [back.fingerprint(), e.fingerprint()])
	_check("%s: the loaded economy holds the exact legacy dict" % tag, _text(back._dict(false)) == _text(legacy))
	_check("%s: the second save is byte-identical" % tag, JSON.stringify(back.to_dict()) == text)
	var kept: bool = back.shipments.size() == e.shipments.size() and back.loot_value.get(3, 0.0) == 120.5 and back.f == e.f and back.next_id == e.next_id \
			and ((back.orders["home"] as Dictionary)["stahl"] as Dictionary)["price"] == 12
	_check("%s: shipments, loot, orders, f and the id counter are kept" % tag, kept)
	# Both keep running alike (the resume contract of the save, now through the compact form).
	var diverged := -1
	for k in range(2160, 2160 + 360):
		var ctx := {"now": float(k + 1) * TICK_S + 0.5 * TICK_S, "home_offers": {}}
		e.step(sim, ctx)
		back.step(sim, ctx)
		if diverged < 0 and e.fingerprint() != back.fingerprint():
			diverged = k
	_check("%s: 1 h after the load both hash alike" % tag, diverged < 0, "first divergence at tick %d" % diverged)


const AllOff := preload("res://tests/econ_all_off.gd")


## The fixture was recorded on the pre-S13 layout (hash and legacy dict), so it loads with the old knobs; the format is what it tests.
func _test_old_fixture() -> void:
	var snap := AllOff.apply()
	_test_old_fixture_body()
	LabKnobs.restore(snap)


func _test_old_fixture_body() -> void:
	var fx := JSON.parse_string(FileAccess.get_file_as_string(FIXTURE)) as Dictionary
	var save := fx["save"] as Dictionary
	_check("fixture: is in the old format (no fmt key, shipments an Array, a route string)", not save.has("fmt") and save["shipments"] is Array
			and ((save["shipments"] as Array)[0] as Dictionary)["route"] is String)
	var g := Galaxy.generate(int(fx["galaxy_seed"] as float), Factions.all())
	var owners := {}
	for k: String in fx["owners"] as Dictionary:
		owners[k.to_int()] = (fx["owners"] as Dictionary)[k]
	var e := EconSim.from_dict(save, g, owners, str(fx["t"]).to_float())
	_check("fixture: the old format loads with its recorded econ_hash", str(e.fingerprint()) == str(fx["fingerprint"]), "%d vs %s" % [e.fingerprint(), str(fx["fingerprint"])])
	_check("fixture: the loaded economy re-saves to exactly the legacy dict", _text(e._dict(false)) == _text(save))
	var n_home := 0
	for s in e.shipments:
		if s.has("base"):
			n_home += 1
	_check("fixture: shipments (%d, %d home) and the order survive the load" % [e.shipments.size(), n_home], e.shipments.size() == (save["shipments"] as Array).size() and n_home == 1)
	var d := e.to_dict()
	_check("fixture: saved again it is the compact form and smaller", EconSave.is_packed(d) and JSON.stringify(d).length() * 10 <= JSON.stringify(save).length() * 6,
			"%d vs %d" % [JSON.stringify(d).length(), JSON.stringify(save).length()])
	var e2 := EconSim.from_dict(JSON.parse_string(JSON.stringify(d)) as Dictionary, g, owners, e.t)
	_check("fixture: old -> compact -> load keeps the econ_hash and the bytes", e2.fingerprint() == e.fingerprint() and JSON.stringify(e2.to_dict()) == JSON.stringify(d))
	# A pre-S10 save that was never loaded stays in the old format until its sim binds (FactionSim keeps the raw dict).
	_check("fixture: unpack leaves an old-format dict alone", EconSave.unpack(save) == save)


func _test_fallback_and_damage() -> void:
	var sim := _live(1, 720)
	var e := sim.econ
	# A shipment with a key the compact form has no slot for: the whole block stays in the old format and loads.
	e.shipments[0]["tag"] = "x"
	var d := e.to_dict()
	_check("fallback: an unknown shipment key keeps the old format (nothing is cut)", not EconSave.is_packed(d) and ((d["shipments"] as Array)[0] as Dictionary).get("tag", "") == "x")
	var back := EconSim.from_dict(JSON.parse_string(JSON.stringify(d)) as Dictionary, sim.galaxy, e._owners, e.t)
	_check("fallback: and the old-format block still loads with the same hash", back.fingerprint() == e.fingerprint())
	e.shipments[0].erase("tag")
	# Damaged blobs: no crash, the economy comes up (sites warm-started), never a half-read state.
	var good := e.to_dict()
	for key: String in ["sites", "shipments", "loot"]:
		var bad := good.duplicate()
		bad[key] = Marshalls.raw_to_base64("garbage".to_utf8_buffer())
		var r := EconSave.unpack(bad)
		_check("damage: a broken '%s' blob unpacks to an empty block" % key, r.is_empty())
		var loaded := EconSim.from_dict(bad, sim.galaxy, e._owners, e.t)
		_check("damage: ... and from_dict still returns an economy with sites (%s)" % key, loaded != null and not loaded.sites.is_empty())
	var cut := good.duplicate()
	cut["sites"] = (good["sites"] as String).left(40)
	_check("damage: a truncated sites blob unpacks to an empty block", EconSave.unpack(cut).is_empty())


## -0.0, the extremes and a stock above 2^53 must come back bit for bit through pack, JSON and unpack.
func _test_edge_numbers() -> void:
	var sim := _live(1, 360)
	var e := sim.econ
	var odd: Array[float] = [-0.0, 1.0e300, 4.9e-324, 9007199254740993.0, -123456.789012345678, 0.1 + 0.2]
	for v in odd:
		var sid: int = e.sites.keys()[0]
		var stock := (e.site_state[sid] as Dictionary)["stock"] as Dictionary
		stock[stock.keys()[0] as String] = v
		e.loot_value[7] = v
		var legacy := e._dict(false)
		var packed := EconSave.pack(legacy)
		var back := EconSave.unpack(JSON.parse_string(JSON.stringify(packed)) as Dictionary)
		_check("edge: %s packs and comes back bit for bit" % str(v), EconSave.is_packed(packed) and _text(back) == _text(legacy))
