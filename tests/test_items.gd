extends SceneTree
## Item core (docs/design-items.md, section 0a): an item is a type "<base>:<tier>:<variant>", grey is exact identity,
## every variant pays for its gain, a higher tier pays less, and no tier of any base is without a source while most
## bases are only to be had in some regions.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_items.gd

const WEAPONS: Array[String] = ["cannon_m", "cannon_s", "flak_m", "laser_l", "laser_m", "laser_s", "missile_m",
	"missile_s", "pd_s", "rail_l", "torpedo_l"]
const PARTS: Array[String] = ["shield_m", "shield_l", "thruster_m", "thruster_l", "cargo_m", "cargo_l", "mining_laser"]
const EVERYWHERE: Array[String] = ["cannon_s", "laser_s", "missile_s", "pd_s", "thruster_m"]
const FACTIONS: Array[String] = ["", "cranefolk", "lumen", "pirates", "salvagers", "shipwrights"]
## The strongest type of each tier by `Items.composite`. The variant numbers of section 0a do not fit under the caps of
## section 1 (x1.08 .. x1.30): swarm on a two-missile launcher is far above them. Pinned, so a change is seen.
const TOP: Array[float] = [1.0, 1.339, 1.452, 1.583, 2.185]

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _close(a: float, b: float) -> bool:
	return absf(a - b) < 1e-9


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	await process_frame
	_test_catalogue()
	_test_none()
	_test_ids()
	_test_derive()
	_test_signature()
	_test_text()
	_test_value_volume()
	_test_bill()
	_test_names()
	_test_drops()
	_test_where()
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _test_catalogue() -> void:
	var bases := Items.bases()
	var missing: Array[String] = []
	for b: String in WEAPONS + PARTS:
		if not bases.has(b):
			missing.append(b)
	_check("catalogue: all weapons and components", missing.is_empty() and bases.size() == WEAPONS.size() + PARTS.size(), str(missing))
	for d in Weapons.all():
		_check("catalogue: def %s is a base on its own block" % d.id,
			bases.has(d.id) and Items.block_of(d.id) == Blocks.id_by_name(d.block_name) and Items.weapon_def(d.id) == d)
	_check("catalogue: reactors have a place but no base yet", not bases.has("reactor_m") and Items.later().has("reactor_m")
		and Items.later().has("reactor_l"))
	_check("catalogue: a laser block takes both lasers", Items.bases_for_block(Blocks.LASER_M).has("laser_s")
		and Items.bases_for_block(Blocks.LASER_M).has("mining_laser"))


## Grey reads exactly today's numbers: the old formulas are written out here and compared without tolerance.
func _test_none() -> void:
	var bad: Array[String] = []
	var kits: Array[int] = [0]
	for f in Factions.all():
		if f.kit != null:
			kits.append(f.kit.id)
	var keys: Array[String] = []
	for p: Dictionary in Weapons.all()[0].get_property_list():
		if (p["type"] == TYPE_FLOAT or p["type"] == TYPE_INT) and (p["usage"] as int) & PROPERTY_USAGE_SCRIPT_VARIABLE:
			keys.append(p["name"] as String)
	for d in Weapons.all():
		var grey := Items.derive(Items.make_id(d.id, 0))
		for kit in kits:
			for key in keys:
				var old: float = d.get(key) as float
				if key == "amount":
					if d.tuning_key != "":
						old = Tuning.g().get(d.tuning_key) as float
					old *= Tuning.g().weapon_dmg_mult
				old *= Weapons.flavour_mult(d.family, key, kit)
				for m: ItemMod in [ItemMod.NONE, grey]:
					if Weapons.stat(d, key, kit, m) != old:
						bad.append("%s.%s" % [d.id, key])
				if Weapons.stat(d, key, kit) != old:
					bad.append("%s.%s default" % [d.id, key])
			if Weapons.dps(d, kit) != Weapons.dps(d, kit, grey):
				bad.append("%s dps" % d.id)
		if Weapons.describe(d) != Weapons.describe(d, grey):
			bad.append("%s describe" % d.id)
	_check("NONE: bit-identical for all %d defs and %d keys" % [Weapons.all().size(), keys.size()],
		bad.is_empty() and Weapons.all().size() == 11 and keys.size() > 20, str(bad.slice(0, 8)))
	_check("NONE: every key reads 1.0", ItemMod.NONE.mult("amount") == 1.0 and ItemMod.NONE.mult("units") == 1.0
		and ItemMod.NONE.mult("mining") == 1.0)


func _test_ids() -> void:
	_check("id: base, tier, variant", Items.make_id("cannon_m", 3, "long") == "cannon_m:3:long")
	_check("id: grey is standard", Items.make_id("cannon_m", 0) == "cannon_m:0:standard")
	_check("id: parse", Items.parse("cannon_m:3:long") == {"base": "cannon_m", "tier": 3, "variant": "long"})
	var junk: Array[String] = ["", "cannon_m", "cannon_m:3", "cannon_m:3:long:x", "nope:1:long", "cannon_m:5:long",
		"cannon_m:-1:long", "cannon_m:x:long", "cannon_m:03:long", "cannon_m:0:long", "cannon_m:1:standard",
		"cannon_m:1:focus", "reactor_m:0:standard", "stahl", "kit_turret"]
	var taken: Array[String] = []
	for j in junk:
		if Items.is_item(j) or not Items.parse(j).is_empty():
			taken.append(j)
	_check("id: junk is no item", taken.is_empty(), str(taken))
	_check("id: no id for a type there is not", Items.make_id("cannon_m", 0, "long") == ""
		and Items.make_id("cannon_m", 1) == "" and Items.make_id("nope", 1, "long") == "")
	var want := {"laser_s": ["long", "focus", "swift"], "laser_l": ["long", "focus", "swift"],
		"mining_laser": ["deep", "wide", "long"], "cannon_m": ["long", "rapid", "heavy"],
		"missile_s": ["swarm", "long", "quick"], "missile_m": ["swarm", "long"], "torpedo_l": ["long"],
		"pd_s": ["wide", "rapid"], "shield_m": ["deep", "quick"], "thruster_l": ["sprint", "light"],
		"cargo_m": ["large", "light"]}
	for b: String in want:
		_check("variants %s" % b, Array(Items.variants(b)) == (want[b] as Array), str(Items.variants(b)))
	var sold := {"shipwrights": {"laser_s": "long", "laser_m": "long", "laser_l": "long", "shield_m": "deep", "shield_l": "deep"},
		"cranefolk": {"pd_s": "wide", "flak_m": "wide", "cargo_m": "large", "cargo_l": "large", "mining_laser": "deep"},
		"salvagers": {"missile_s": "quick", "missile_m": "swarm", "mining_laser": "wide"},
		"lumen": {"shield_m": "quick", "shield_l": "quick", "laser_s": "focus", "laser_m": "focus", "laser_l": "focus"},
		"pirates": {}, "": {}}
	var bad: Array[String] = []
	for f: String in sold:
		for b in Items.bases():
			var v := Items.faction_variant(b, f)
			if v != ((sold[f] as Dictionary).get(b, "") as String) or (v != "" and not Items.variants(b).has(v)):
				bad.append("%s %s %s" % [f, b, v])
	_check("faction variant: one per base and faction", bad.is_empty(), str(bad))


func _test_derive() -> void:
	var a := Items.derive("laser_m:1:long")
	_check("derive: cached per id", a == Items.derive("laser_m:1:long") and a != Items.derive("laser_m:2:long"))
	_check("derive: grey and junk are NONE", Items.derive("laser_m:0:standard") == ItemMod.NONE
		and Items.derive("") == ItemMod.NONE and Items.derive("laser_m:9:long") == ItemMod.NONE)
	var tiers: Array[float] = [1.0, 1.05, 1.10, 1.16, 1.24]
	var softer: Array[float] = [0.0, 1.0, 0.8, 0.6, 0.4]
	for t in range(1, 5):
		var m := Items.derive("laser_m:%d:long" % t)
		_check("derive: tier %d long laser" % t, _close(m.mult("range_m"), 1.2)
			and _close(m.mult("amount"), tiers[t] * (1.0 - 0.08 * softer[t])),
			"%f %f" % [m.mult("range_m"), m.mult("amount")])
	var focus := Items.derive("laser_s:1:focus")
	_check("derive: gain on the main stat stacks on the tier", _close(focus.mult("amount"), 1.05 * 1.12)
		and _close(focus.mult("range_m"), 0.85))
	var quick := Items.derive("missile_s:2:quick")
	_check("derive: a shorter lock is a gain", _close(quick.mult("lock_s"), 0.7)
		and _close(quick.mult("amount"), 1.10 * (1.0 - 0.08 * 0.8)))
	var far := Items.derive("missile_m:1:long")
	_check("derive: a longer reload is a price", _close(far.mult("reload_s"), 1.1) and _close(far.mult("range_m"), 1.25))
	var swarm := Items.derive("missile_m:3:swarm")
	_check("derive: swarm adds a missile", swarm.add("salvo") == 1.0 and _close(swarm.mult("amount"), 1.16 * (1.0 - 0.15 * 0.6)))
	var deep := Items.derive("shield_m:2:deep")
	_check("derive: deep shield", _close(deep.mult("capacity"), 1.10 * 1.18) and _close(deep.mult("regen"), 1.0 - 0.2 * 0.8))
	var light := Items.derive("thruster_m:1:light")
	_check("derive: light engine", _close(light.mult("thrust"), 1.05 * 0.94) and _close(light.mult("mass"), 0.6))
	var large := Items.derive("cargo_l:4:large")
	_check("derive: large hold", _close(large.mult("units"), 1.24 * 1.2) and _close(large.mult("mass"), 1.0 + 0.6 * 0.4))
	var ore := Items.derive("mining_laser:1:deep")
	_check("derive: deep mining laser", _close(ore.mult("mining"), 1.05 * 1.25) and _close(ore.mult("range_m"), 0.85)
		and ore.mult("amount") == 1.0)
	var pd := Items.derive("flak_m:2:rapid")
	_check("derive: point defence has its main stat on the rate", _close(pd.mult("rate"), 1.10 * 1.15)
		and _close(pd.mult("range_m"), 1.0 - 0.1 * 0.8))
	_check("derive: nothing on a stat the weapon has not", not Items.derive("rail_l:1:rapid").factors.has("spread_deg"))
	# Tier times variant.
	var top: Array[float] = [1.0, 0.0, 0.0, 0.0, 0.0]
	for b in Items.bases():
		for t in range(1, 5):
			for v in Items.variants(b):
				top[t] = maxf(top[t], Items.composite(b, Items.derive(Items.make_id(b, t, v))))
	var off := false
	for t in 5:
		off = off or absf(top[t] - TOP[t]) > 0.001
	_check("composite: the strongest of each tier", not off, str(top))
	var dear: Array[String] = []
	for b in Items.bases():
		for v in Items.variants(b):
			var worse := 0
			for row in Items.compare(Items.make_id(b, 4, v), Items.make_id(b, 4, v)):
				worse += 0 if (row["better"] as int) == 0 else 1
			if worse != 0 or Items.lines(Items.make_id(b, 1, v)).size() < 2:
				dear.append("%s %s" % [b, v])
	_check("derive: every type has lines and equals itself", dear.is_empty(), str(dear))


func _test_signature() -> void:
	var breach := Items.signature("cannon_m")
	_check("signature: breach", (breach["name"] as String) == "Breach" and not (breach["later"] as bool)
		and (Items.derive("cannon_m:4:long").mult("pierce") == 2.0) and Items.derive("cannon_m:4:long").mult("impulse") == 1.5
		and Items.derive("cannon_m:3:long").mult("pierce") == 1.0)
	var swarm := Items.derive("missile_m:4:long")
	_check("signature: swarm", swarm.add("salvo") == 2.0 and _close(swarm.mult("amount"), 1.24 * 0.75)
		and Items.signature("torpedo_l").is_empty() and Items.derive("torpedo_l:4:long").add("salvo") == 0.0)
	_check("signature: screen", (Items.signature("pd_s")["name"] as String) == "Screen"
		and _close(Items.derive("pd_s:4:rapid").mult("prox_m"), 1.5))
	_check("signature: focus and rebound are listed for later", (Items.signature("laser_m")["later"] as bool)
		and (Items.signature("shield_l")["later"] as bool)
		and not " ".join(Items.lines("laser_m:4:long")).contains("Focus")
		and not " ".join(Items.lines("shield_l:4:deep")).contains("Rebound"))
	_check("signature: said in the text", " ".join(Items.lines("cannon_m:4:long")).contains("Breach"))
	_check("signature: none for engines and holds", Items.signature("thruster_m").is_empty()
		and Items.signature("cargo_m").is_empty())


func _test_text() -> void:
	_check("title: tier, base, variant", Items.title("cannon_m:3:long") == "Red Cannon M, long", Items.title("cannon_m:3:long"))
	_check("title: grey", Items.title("shield_l:0:standard") == "Grey Shield L", Items.title("shield_l:0:standard"))
	_check("tier: word and pips", Items.tier_name(0) == "Grey" and Items.pips(0) == 0 and Items.tier_label(0) == "Grey"
		and Items.tier_name(2) == "Yellow" and Items.pips(4) == 4 and Items.tier_label(2) == "Yellow \u2022\u2022")
	_check("tier: colours", Items.tier_color(3).is_equal_approx(Color("#E8413A")))
	var lines := Items.lines("laser_m:3:long")
	_check("lines: tier, gain and price", lines == (["+16 % damage from tier", "+20 % range", "-5 % damage"] as Array[String]),
		str(lines))
	_check("lines: price in the green", Items.lines("laser_m:1:long").has("-8 % damage"), str(Items.lines("laser_m:1:long")))
	_check("lines: grey says it has no bonus", Items.lines("cannon_m:0:standard") == (["No bonus"] as Array[String]))
	_check("lines: a salvo is counted", Items.lines("missile_m:1:swarm").has("+1 salvo"), str(Items.lines("missile_m:1:swarm")))
	var no_dash := true
	for b in Items.bases():
		for t in 5:
			for v: String in (["standard"] if t == 0 else Array(Items.variants(b))):
				var id := Items.make_id(b, t, v)
				no_dash = no_dash and not (Items.title(id) + " ".join(Items.lines(id)) + " ".join(Items.sources(id))).contains("\u2014")
	_check("text: no em dash", no_dash)
	var rows := Items.compare("cannon_m:3:long", "cannon_m:0:standard")
	var better: bool = not rows.is_empty() and rows[0]["key"] == "amount" and (rows[0]["better"] as int) == 1
	_check("compare: rows with the better side", better
		and (Items.compare("cannon_m:0:standard", "cannon_m:3:long")[0]["better"] as int) == -1, str(rows))
	_check("compare: only the same base", Items.compare("cannon_m:0:standard", "cannon_s:0:standard").is_empty())
	var found := false
	for row: Dictionary in Items.compare("missile_m:1:long", "missile_m:0:standard"):
		if row["key"] == "reload_s":
			found = (row["better"] as int) == -1 and (row["text_a"] as String).begins_with("+")
	_check("compare: more reload time is worse", found)
	var salvo := false
	for row: Dictionary in Items.compare("missile_m:1:swarm", "missile_m:1:long"):
		if row["key"] == "salvo":
			salvo = (row["better"] as int) == 1 and (row["text_a"] as String) == "+1"
	_check("compare: salvo", salvo)


func _test_value_volume() -> void:
	var bad: Array[String] = []
	var mults: Array[float] = [1.0, 2.5, 6.0, 15.0, 40.0]
	for b in Items.bases():
		var kit := Trade.kit_price(Items.block_of(b))
		if kit <= 1 or Items.value_cr(Items.make_id(b, 0)) != kit:
			bad.append("%s grey %d" % [b, kit])
		for t in range(1, 5):
			if Items.value_cr(Items.make_id(b, t, Items.variants(b)[0])) != roundi(kit * mults[t]):
				bad.append("%s t%d" % [b, t])
	_check("value: kit price by tier", bad.is_empty(), str(bad.slice(0, 6)))
	var want := {"cannon_s": 5, "mining_laser": 5, "cannon_m": 20, "laser_m": 20, "rail_l": 60, "shield_m": 30, "shield_l": 90,
		"thruster_m": 20, "thruster_l": 60, "cargo_m": 40, "cargo_l": 120}
	for b: String in want:
		var id := Items.make_id(b, 2, Items.variants(b)[0])
		_check("volume %s" % b, Items.volume(id) == (want[b] as int), str(Items.volume(id)))
	_check("materials: value and volume", Items.value_cr(Economy.PIRATE_TECH) == 120 and Items.value_cr(Economy.RELIC_CORE) == 4000
		and Items.volume(Economy.PIRATE_TECH) == 1 and Items.volume(Economy.RELIC_CORE) == 1
		and Items.value_cr("junk") == 0 and Items.volume("junk") == 0)


func _test_bill() -> void:
	_check("bill: grey is the block", Items.bill("cannon_m:0:standard") == Economy.cost_of(Blocks.CANNON_M),
		str(Items.bill("cannon_m:0:standard")))
	_check("bill: green adds parts", Items.bill("cannon_m:1:long") == {"stahl": 8.0, "bauteile": 14.0},
		str(Items.bill("cannon_m:1:long")))
	_check("bill: yellow, S rounded up", Items.bill("cannon_s:2:long") == {"stahl": 3.0, "bauteile": 1.0, "legierung": 6.0,
		"elektronik": 2.0}, str(Items.bill("cannon_s:2:long")))
	_check("bill: red, L", Items.bill("rail_l:3:long") == {"stahl": 20.0, "titan": 83.0, "bauteile": 10.0, "elektronik": 50.0,
		"pirate_tech": 13.0}, str(Items.bill("rail_l:3:long")))
	_check("bill: purple needs a relic core", Items.bill("laser_s:4:long") == {"stahl": 2.0, "kristall": 3.0, "bauteile": 1.0,
		"elektronik": 16.0, "iridium": 8.0, "pirate_tech": 4.0, "relic_core": 1.0}, str(Items.bill("laser_s:4:long")))
	_check("bill: junk", Items.bill("junk").is_empty() and Items.scrap("junk").is_empty())
	_check("scrap: half, rounded down", Items.scrap("cannon_s:2:long") == {"stahl": 1.0, "legierung": 3.0, "elektronik": 1.0},
		str(Items.scrap("cannon_s:2:long")))
	var bill := Items.bill("cannon_m:1:long")
	bill["stahl"] = 999.0
	_check("bill: a copy", (Items.bill("cannon_m:1:long")["stahl"] as float) == 8.0
		and (Economy.cost_of(Blocks.CANNON_M)["stahl"] as float) == 8.0)


func _test_names() -> void:
	var want := {"stahl": "Steel", "kit_turret": "Turret kit", "scandaten": "Scan data", "fracht": "Freight",
		"cannon_m:3:long": "Red Cannon M, long", "pirate_tech": "Pirate tech", "relic_core": "Relic core", "junk": "junk"}
	for key: String in want:
		_check("name_of %s" % key, Items.name_of(key) == (want[key] as String)
			and Economy.item_name(key) == (want[key] as String), Items.name_of(key))
	_check("materials: not on the market", not Economy.ITEMS.has(Economy.PIRATE_TECH) and not Economy.ITEMS.has(Economy.RELIC_CORE))


func _test_drops() -> void:
	var rows := {"fighter": [50, 40, 9, 1, 0], "corvette": [50, 38, 10, 2, 0], "frigate": [35, 42, 17, 5, 1],
		"cruiser": [20, 40, 26, 11, 3], "capital": [0, 30, 40, 22, 8], "nest_boss": [0, 30, 40, 22, 8]}
	for row: String in rows:
		var rng := Galaxy.make_rng(7)
		var n: Array[int] = [0, 0, 0, 0, 0]
		for i in 20000:
			n[Items.drop_tier(rng, row)] += 1
		var ok := true
		for t in 5:
			var w := (rows[row] as Array)[t] as int
			ok = ok and absf(n[t] / 200.0 - w) < 1.0 and (w > 0 or n[t] == 0)
		_check("drop row %s" % row, ok, str(n))
	_check("drop chances", is_equal_approx(Items.drop_row("fighter")["chance"] as float, 0.30)
		and is_equal_approx(Items.drop_row("frigate")["chance"] as float, 0.65) and (Items.drop_row("capital")["extra"] as float) == 1.0)
	_check("drop rows shift with the ring", Items.row_for("fighter", 2) == "fighter" and Items.row_for("fighter", 3) == "corvette"
		and Items.row_for("corvette", 5) == "cruiser" and Items.row_for("cruiser", 6) == "capital")
	var rng := Galaxy.make_rng(8)
	var low := 0
	var mid := 0
	for i in 3000:
		low = maxi(low, Items.drop_tier(rng, "capital", 2))
		mid = maxi(mid, Items.drop_tier(rng, "capital", 4))
	_check("drop tier stops at what the ring gives", low == 2 and mid == 3, "%d %d" % [low, mid])


## Where to get what. Walks every region the table can tell apart.
func _test_where() -> void:
	var no_source: Array[String] = []
	var bad: Array[String] = []
	var everywhere: Array[String] = []
	for b in Items.bases():
		var all_sold := true
		for t in 5:
			for v: String in (["standard"] if t == 0 else Array(Items.variants(b))):
				var id := Items.make_id(b, t, v)
				if Items.sources(id).is_empty() or not Items.available(id, "", 0, "craft"):
					no_source.append(id)
				for f in FACTIONS:
					for ring in 7:
						for src: String in ["shop", "drop", "wreck"]:
							if not Items.available(id, f, ring, src):
								continue
							if (t >= 3 and src == "shop") or (t >= 3 and ring < 3) or (t == 4 and (src == "wreck" or ring < 5)) \
									or (t == 2 and src == "shop" and Items.faction_variant(b, f) != v):
								bad.append("%s %s ring %d %s" % [id, f, ring, src])
						if t == 0 and not Items.available(id, f, ring, "shop"):
							all_sold = false
		if all_sold:
			everywhere.append(b)
	everywhere.sort()
	_check("where: every type has a source", no_source.is_empty(), str(no_source))
	_check("where: yellow from its faction, red and purple never sold", bad.is_empty(), str(bad.slice(0, 6)))
	_check("where: only S weapons and M thrusters are sold everywhere", everywhere == EVERYWHERE, str(everywhere))
	_check("where: L weapons only shipwrights from ring 4", Items.available("rail_l:0:standard", "shipwrights", 4, "shop")
		and not Items.available("rail_l:0:standard", "shipwrights", 3, "shop")
		and not Items.available("rail_l:0:standard", "pirates", 6, "drop")
		and not Items.available("shield_l:0:standard", "lumen", 6, "shop"))
	_check("where: M weapons by faction", Items.available("laser_m:0:standard", "shipwrights", 1, "shop")
		and Items.available("flak_m:0:standard", "cranefolk", 1, "shop") and Items.available("missile_m:0:standard", "salvagers", 1, "shop")
		and Items.available("cannon_m:0:standard", "pirates", 1, "drop") and Items.available("shield_m:0:standard", "lumen", 1, "shop")
		and not Items.available("cannon_m:0:standard", "shipwrights", 1, "shop")
		and not Items.available("missile_m:0:standard", "cranefolk", 1, "shop"))
	_check("where: green in the yards of the region", Items.available("laser_m:1:swift", "shipwrights", 1, "shop")
		and not Items.available("laser_m:1:swift", "lumen", 1, "shop"))
	_check("where: cargo and mining lasers in rings 1 to 4", Items.available("cargo_l:0:standard", "cranefolk", 1, "shop")
		and Items.available("mining_laser:0:standard", "salvagers", 4, "shop")
		and not Items.available("mining_laser:0:standard", "salvagers", 5, "shop")
		and not Items.available("cargo_m:0:standard", "shipwrights", 2, "shop"))
	_check("where: junk is nowhere", not Items.available("junk", "", 6, "craft") and Items.sources("junk").is_empty())
	var shelf := Items.pool("salvagers", 2, "shop", 2)
	_check("where: pool lists a region by type", shelf.has("missile_m:2:swarm") and shelf.has("mining_laser:2:wide")
		and not shelf.has("missile_m:2:long") and Items.pool("salvagers", 2, "shop", 0).has("missile_m:0:standard")
		and Items.pool("salvagers", 2, "shop", 3).is_empty(), str(shelf))
	_check("where: readable lines", Items.sources("rail_l:0:standard").has("Sold by Shipwrights from ring 4")
		and Items.sources("cannon_s:0:standard").has("Sold everywhere")
		and Items.sources("cargo_m:0:standard").has("Sold by Cranefolk and Salvagers in rings 1 to 4")
		and Items.sources("cargo_m:0:standard").has("Made in your own workshop")
		and Items.sources("cargo_m:2:large").has("Sold by Cranefolk at friendly standing in rings 1 to 4")
		and not " ".join(Items.sources("cargo_m:2:light")).contains("Sold")
		and Items.sources("cargo_m:4:light") == (["Made in your own workshop with a relic plan and relic cores"] as Array[String]),
		str([Items.sources("rail_l:0:standard"), Items.sources("cargo_m:0:standard"), Items.sources("cargo_m:2:large"),
			Items.sources("cargo_m:4:light")]))
	_check("where: ring bands", Items.band(2) == "rim" and Items.band(3) == "middle" and Items.band(5) == "outer"
		and not Items.regions().is_empty())
