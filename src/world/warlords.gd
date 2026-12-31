class_name Warlords
## The warlords (docs/plan-sandbox-7-plunder.md, "Warlords"): five named pirates by the galaxy's seed. Who they are and
## where they are comes from the seed and the world time alone, so nothing in the simulation moves for them. The state
## keeps only what the player did and knows: `state.warlords` {"dead": {slot: t}, "lives": {slot: n},
## "seen": {slot: {"system", "t"}}, "paid": {slot: t}}. Keys are strings, numbers may come back as floats.
## Their ships in a system are `WarlordWatch`'s.

const SLOTS := 5
## World seconds between two moves: home at every second step, else one lane away from the lair.
const STEP_S := 21600.0
## A slot stays empty this long after a death, then another name takes the lair.
const SUCCESSOR_S := 43200.0
## Seconds the player has to pay the toll or be gone.
const PAY_S := 60.0
## He speaks when he first sees the player this close.
const SEE_M := 4000.0
## Gates between the player and him within which he is seen as he moves.
const SIGHT_HOPS := 2
## A ship with this meta holds its fire and no gun picks it as a target: the toll is running or paid.
const TRUCE := &"warlord_truce"
## On the ships of a warlord: {"slot", "life", "name", "byname", "bounty", "lead": bool}.
const META := &"warlord"
const SALT := 0x7a2d
## The ring of each slot's lair (the nearest ring with a nest from 3 on where there is none).
const SLOT_RING: Array[int] = [3, 4, 4, 5, 6]
## Ring -> the classes he may fly.
const CLASSES := {3: ["frigate"], 4: ["cruiser"], 5: ["cruiser", "capital"], 6: ["cruiser", "capital"]}
## His class -> the class of his escorts.
const ESCORT := {"frigate": "fighter", "cruiser": "corvette", "capital": "corvette"}
const BOUNTIES := {3: Vector2i(5000, 9000), 4: Vector2i(10000, 16000), 5: Vector2i(18000, 28000), 6: Vector2i(30000, 40000)}
const TOLLS := {3: 500, 4: 1500, 5: 2500, 6: 4000}
## Share of the parts from ring 5 on that are purple, the rest is red.
const PURPLE_SHARE := 0.4
## The part he drops is one of these: every warlord class mounts both.
const PART_BASES: Array[String] = ["cannon_m", "pd_s"]
## Hull and trim as `Blocks.PAINT` indices.
const COLOURS: Array[Vector2i] = [Vector2i(4, 13), Vector2i(14, 4), Vector2i(3, 14), Vector2i(6, 15), Vector2i(11, 1),
	Vector2i(14, 5), Vector2i(13, 14), Vector2i(7, 4), Vector2i(8, 7), Vector2i(12, 14), Vector2i(10, 2), Vector2i(2, 14)]
## A capital warlord's own turrets reach this much further. The pirates' kit has no long gun (600 m cannons) and a
## capital all but cannot close (about 0.05 m/s^2), so a player's rails at 1400 m would shoot it unanswered.
const CAPITAL_REACH := 2.3
## Ring -> his class -> what his own ship gets on top of it: times toughness, shield and turret damage, and the pirate
## level of his forward guns. Set so that a ship his ring asks for (frigate, cruiser, cruiser, capital) as a yard sells it
## (`HullMarket.ARMS`) wins about one fight in two against him and his escorts. No turret factor above 8: from there on one salvo kills.
## A capital warlord's factors count with `CAPITAL_REACH`, which puts his turrets into the fight from the start.
const HARD := {
	3: {"frigate": Vector4(0.9, 1.0, 2.4, 4.5)},
	4: {"cruiser": Vector4(2.2, 3.5, 7.5, 10.0)},
	5: {"cruiser": Vector4(2.4, 3.8, 7.7, 10.5), "capital": Vector4(1.4, 1.4, 4.0, 7.0)},
	6: {"cruiser": Vector4(2.6, 4.0, 7.9, 11.0), "capital": Vector4(2.9, 2.9, 4.0, 11.0)},
}
const NAMES: Array[String] = [
	"Ruska Vane", "Idris Kaal", "Mirela Sorn", "Tobin Achterberg", "Yusra Nadim", "Kenji Harrow", "Anouk Delacroix",
	"Bram Okafor", "Sefa Lindqvist", "Nadia Orlova", "Cassian Reyes", "Ilse Varga", "Daro Quill", "Amara Nwosu",
	"Piet Falk", "Leila Sarrazin", "Oren Tal", "Mei Caradine", "Joaquin Estrada", "Hedda Storr", "Rafiq Amani",
	"Vesna Korda", "Tamsin Rook", "Isandro Vell", "Ngozi Adebayo", "Soren Haal", "Priya Devaraj", "Marek Zielinski",
	"Farah Haddad", "Lio Marchetti", "Kaia Thorsen", "Dmitri Vashko", "Inez Moreau", "Tariq Soltani",
	"Wren Castellan", "Hana Mizrahi", "Osric Dane", "Paloma Ibarra", "Arvid Nystrom", "Zola Mbeki"]
const BYNAMES: Array[String] = [
	"the Tollkeeper", "the Magpie", "the Long Shadow", "the Widow's Hand", "the Salt Wolf", "the Quiet Knife",
	"the Ferryman", "the Red Ledger", "the Ironbound", "the Night Warden", "the Lamplighter", "the Gravedigger",
	"the Pale Hound", "the Collector", "the Unburied", "the Crowkeeper", "the Ninth Tide", "the Glass Eye",
	"the Anvil", "the Last Word", "the Shepherd", "the Rust Saint", "the Harrier", "the Stormcrow",
	"the Hollow Star", "the Gatebreaker", "the Debtor's End", "the Black Sail", "the Needle", "the Ember",
	"the Deacon", "the Ash Walker", "the Undertow", "the Iron Tithe", "the Watcher", "the Broker",
	"the Mourner", "the Lane Wolf", "the Cold Purse", "the Hangman"]

## Galaxy seed -> the lair system of each slot (-1: none), and "seed:slot:life" -> the warlord. Pure of the state.
static var _lairs_of: Dictionary = {}
static var _made: Dictionary = {}


# --- who and where -------------------------------------------------------------------------------

## The warlords alive now, in slot order.
static func list(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for slot in SLOTS:
		var w := of_slot(state, slot)
		if not w.is_empty():
			out.append(w)
	return out


## The warlord of `slot` now, {} while the slot is empty. Keys: "slot", "life", "seed", "name", "byname", "ring",
## "class", "escort", "escorts", "colours" [hull, trim], "lair" (system), "nest" (station id), "bounty", "toll", "part".
static func of_slot(state: GameState, slot: int) -> Dictionary:
	var k := str(slot)
	var life := int(_sub(state, "lives").get(k, 0) as float)
	if life > 0 and state.world_time < (_sub(state, "dead").get(k, 0.0) as float) + SUCCESSOR_S:
		return {}
	return _make(state.galaxy, slot, life)


static func title(w: Dictionary) -> String:
	return "%s, %s" % [w["name"], w["byname"]]


static func toll(ring: int) -> int:
	return TOLLS[clampi(ring, 3, 6)] as int


## The system warlord `w` is in at world time `t`: his lair, at every second step a neighbour over an open lane.
static func where(state: GameState, w: Dictionary, t: float) -> int:
	var k := floori(t / STEP_S)
	var lair := w["lair"] as int
	if posmod(k, 2) == 0:
		return lair
	var ways := _ways(state.galaxy, lair)
	if ways.is_empty():
		return lair
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(w["seed"] as int, SALT), k))
	return ways[rng.randi() % ways.size()]


## The warlords that are in `system` at world time `t`.
static func at(state: GameState, system: int, t: float) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for w in list(state):
		if where(state, w, t) == system:
			out.append(w)
	return out


## The lanes that were open when the galaxy was made: his way does not change with what the player repairs. Never the
## home system.
static func _ways(galaxy: Galaxy, from: int) -> Array[int]:
	var out: Array[int] = []
	for l in galaxy.links_of(from):
		var v := galaxy.other_end(l, from)
		if (l["state"] as int) == Galaxy.Lane.OPEN and v != galaxy.home_id:
			out.append(v)
	return out


static func _lairs(galaxy: Galaxy) -> Array[int]:
	if _lairs_of.has(galaxy.seed):
		return _lairs_of[galaxy.seed] as Array[int]
	var rng := Galaxy.make_rng(Galaxy.mix(galaxy.seed, SALT))
	var out: Array[int] = []
	for slot in SLOTS:
		var pick := -1
		# A nest with a way out if there is one, then any nest; the slot's ring first, then its neighbours.
		for need_way: bool in [true, false]:
			for off: int in [0, 1, -1, 2, -2, 3, -3]:
				var ring := SLOT_RING[slot] + off
				if pick >= 0 or ring < 3 or ring >= Galaxy.RING_COUNT:
					continue
				var found: Array[int] = []
				for s in galaxy.systems:
					if s.type == SystemInfo.Type.PIRATE_NEST and s.ring == ring and not out.has(s.id) \
							and (not need_way or not _ways(galaxy, s.id).is_empty()):
						found.append(s.id)
				if not found.is_empty():
					pick = found[rng.randi() % found.size()]
		out.append(pick)
	_lairs_of[galaxy.seed] = out
	return out


## A shuffled 0..n-1 of the galaxy's own.
static func _order(seed_value: int, n: int) -> Array[int]:
	var rng := Galaxy.make_rng(seed_value)
	var out: Array[int] = []
	for i in n:
		out.insert(rng.randi() % (out.size() + 1), i)
	return out


static func _make(galaxy: Galaxy, slot: int, life: int) -> Dictionary:
	var key := "%d:%d:%d" % [galaxy.seed, slot, life]
	if _made.has(key):
		return (_made[key] as Dictionary).duplicate(true)
	var lair := _lairs(galaxy)[slot]
	if lair < 0:
		return {}
	var info := galaxy.get_system(lair)
	var ring := clampi(info.ring, 3, 6)
	var w_seed := Galaxy.mix(Galaxy.mix(galaxy.seed, SALT + 2), slot * 101 + life)
	var rng := Galaxy.make_rng(w_seed)
	var classes := CLASSES[ring] as Array
	var cls := classes[rng.randi() % classes.size()] as String
	var money := BOUNTIES[ring] as Vector2i
	var colours := COLOURS[rng.randi() % COLOURS.size()]
	# Slots are SLOTS apart in the shuffled tables: no two alive share a name, and a successor has another one.
	var at_name := (slot + life * SLOTS) % NAMES.size()
	var nest := ""
	for e in SystemContent.describe(info, galaxy).stations:
		if nest == "" and (e["kind"] as int) == NpcStation.Kind.NEST:
			nest = e["id"] as String
	var w := {
		"slot": slot, "life": life, "seed": w_seed,
		"name": NAMES[_order(Galaxy.mix(galaxy.seed, SALT + 3), NAMES.size())[at_name]],
		"byname": BYNAMES[_order(Galaxy.mix(galaxy.seed, SALT + 4), BYNAMES.size())[at_name]],
		"ring": ring, "class": cls, "escort": ESCORT[cls], "escorts": rng.randi_range(2, 4),
		"colours": [colours.x, colours.y], "lair": lair, "nest": nest,
		"bounty": rng.randi_range(money.x / 500, money.y / 500) * 500, "toll": toll(ring),
		"part": _part(rng, ring)}
	_made[key] = w
	return w.duplicate(true)


static func _part(rng: RandomNumberGenerator, ring: int) -> String:
	var tier := 4 if rng.randf() < PURPLE_SHARE and ring >= 5 else 3
	var pool: Array[String] = []
	for id in Items.pool("pirates", ring, "drop", tier):
		if PART_BASES.has(Items.parse(id)["base"] as String):
			pool.append(id)
	return pool[rng.randi() % pool.size()] if not pool.is_empty() else ""


# --- what the player did -------------------------------------------------------------------------

static func _sub(state: GameState, key: String) -> Dictionary:
	return state.warlords.get(key, {}) as Dictionary


static func _put(state: GameState, key: String, slot: int, value: Variant) -> void:
	var d := _sub(state, key)
	d[str(slot)] = value
	state.warlords[key] = d


## "" when the toll of `slot` is paid now, else why not; nothing is taken then.
static func pay(state: GameState, slot: int) -> String:
	var w := of_slot(state, slot)
	if w.is_empty():
		return "Nobody to pay."
	if paid(state, slot):
		return "Already paid."
	var price := state.price(w["toll"] as int)
	if state.credits < price:
		return "Not enough credits: the toll is %s." % Hud.format_credits(price)
	state.credits -= price
	_put(state, "paid", slot, state.world_time)
	return ""


static func paid(state: GameState, slot: int) -> bool:
	return _sub(state, "paid").has(str(slot))


## A toll counts for one visit.
static func leave(state: GameState) -> void:
	state.warlords.erase("paid")


## Ends the warlord of `slot`. Returns the bounty paid: 0 when he was dead already or somebody else did it.
static func kill(state: GameState, slot: int, by_player: bool) -> int:
	var w := of_slot(state, slot)
	if w.is_empty():
		return 0
	_put(state, "lives", slot, (w["life"] as int) + 1)
	_put(state, "dead", slot, state.world_time)
	_sub(state, "seen").erase(str(slot))
	_sub(state, "paid").erase(str(slot))
	if not by_player:
		return 0
	state.credits += w["bounty"] as int
	return w["bounty"] as int


# --- what the player knows -----------------------------------------------------------------------

static func seen(state: GameState, slot: int, system: int) -> void:
	_put(state, "seen", slot, {"system": system, "t": state.world_time})


## {"system", "t"} of the last sighting, {} for none.
static func last_seen(state: GameState, slot: int) -> Dictionary:
	return (_sub(state, "seen").get(str(slot), {}) as Dictionary).duplicate()


## Notes who the player can know about: whoever is in his system, and whoever is within `SIGHT_HOPS` gates of him as
## they move (`step_changed`). Whoever is in the reach of his deep array is seen all the time.
static func observe(state: GameState, step_changed: bool) -> void:
	var array := DeepArray.reach(state)
	var near := GalaxyMap.hops_from(state.galaxy, state.current_system, SIGHT_HOPS)
	for w in list(state):
		var system := where(state, w, state.world_time)
		if array.has(system) or (near.has(system) and ((near[system] as int) == 0 or step_changed)):
			seen(state, w["slot"] as int, system)


## {"name", "byname", "bounty", "slot", "life", "lead"} of a ship that is a warlord's, {} for any other.
static func tag(ship: Node) -> Dictionary:
	return ship.get_meta(META) as Dictionary if ship != null and ship.has_meta(META) else {}


## How old a sighting is, as the map and the card say it.
static func ago(seconds: float) -> String:
	return "just now" if seconds < 60.0 else "%s ago" % GalaxyMap.hours_minutes(seconds)


## The lines of the system card for `system`.
static func card_lines(state: GameState, system: int) -> PackedStringArray:
	var out := PackedStringArray()
	for w in list(state):
		var s := last_seen(state, w["slot"] as int)
		if s.is_empty() or int(s["system"] as float) != system:
			continue
		out.append("")
		out.append("Warlord: %s" % title(w))
		out.append("Bounty %s, seen %s" % [Hud.format_credits(w["bounty"] as int), ago(state.world_time - (s["t"] as float))])
	return out


## The line a mission board in `from_system` shows: the nearest warlord, by where he was last seen or else by his lair.
## {} when none is alive. Nothing to accept: the bounty is paid anyway.
static func wanted(state: GameState, from_system: int) -> Dictionary:
	var hops := GalaxyMap.hops_from(state.galaxy, from_system, state.galaxy.systems.size())
	var best := {}
	var best_score := 1 << 30
	for w in list(state):
		var s := last_seen(state, w["slot"] as int)
		var known := not s.is_empty()
		var system := int(s["system"] as float) if known else w["lair"] as int
		# A sighting wins a tie.
		var score := (hops.get(system, state.galaxy.systems.size()) as int) * 2 + (0 if known else 1)
		if score >= best_score:
			continue
		best_score = score
		best = {"kind": "wanted", "slot": w["slot"], "known": known, "system": system if known else -1,
			"reward_cr": w["bounty"],
			"title": "Wanted: %s, %s" % [title(w),
					"last seen at %s" % state.galaxy.get_system(system).name if known else "not seen yet"]}
	return best


# --- the ships -----------------------------------------------------------------------------------

## The blueprint of his ship (`k` 0) or of escort `k` (from 1), painted in his colours; his own has the part and more
## on its mounts. Safe on a worker after `Fleet.warm_up()` and `Items.bases()` on the main thread.
static func blueprint(w: Dictionary, k: int) -> Dictionary:
	var cls := w["class"] as String if k == 0 else w["escort"] as String
	var bp := Fleet.blueprint(cls, "pirates", Galaxy.mix(w["seed"] as int, 17 + k))
	var g := bp["grid"] as VoxelGrid
	_paint(g, w["colours"] as Array)
	if k == 0:
		_arm(g, w)
	return bp


static func _paint(g: VoxelGrid, colours: Array) -> void:
	for i in g.cells.size():
		var id := g.cells[i]
		if id != 0 and id < Blocks.PAINTABLE.size() and Blocks.PAINTABLE[id]:
			g.paint[i] = colours[1] as int if posmod(g.coords(i).z, 9) < 3 else colours[0] as int


static func _anchors(g: VoxelGrid, block: int) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var i := g.cells.find(block)
	while i >= 0:
		out.append(g.coords(i))
		i = g.cells.find(block, i + 1)
	return out


## The part he drops on the first mount that takes it, then yellow parts on every second big gun, point defence and
## shield generator.
static func _arm(g: VoxelGrid, w: Dictionary) -> void:
	var part := w["part"] as String
	if part != "":
		var on := _anchors(g, Items.block_of(Items.parse(part)["base"] as String))
		if not on.is_empty():
			g.items[on[0]] = part
	var rng := Galaxy.make_rng(Galaxy.mix(w["seed"] as int, 5))
	for block: int in [Blocks.CANNON_M, Blocks.PD_S, Blocks.SHIELD_M, Blocks.SHIELD_L]:
		var bases := Items.bases_for_block(block)
		if bases.is_empty():
			continue
		var kinds := Items.variants(bases[0])
		var free: Array[Vector3i] = []
		for c in _anchors(g, block):
			if not g.items.has(c):
				free.append(c)
		for n in range(0, free.size(), 2):
			g.items[free[n]] = Items.make_id(bases[0], 2, kinds[rng.randi() % kinds.size()])


## What his own ship is on top of its class, after `Fleet.spawn` and before his pilot's first step. Escorts stay as their
## class is.
static func dress(ship: Ship, pilot: PirateAI, w: Dictionary) -> void:
	var hard := (HARD[w["ring"] as int] as Dictionary)[w["class"] as String] as Vector4
	pilot.level = int(hard.w)
	ship.toughness *= hard.x
	ship.shield_scale *= hard.y
	if ship.shield != null:
		ship.shield.rescan()
	var turrets := ship.get_node_or_null("TurretSystem") as TurretSystem
	if turrets != null:
		turrets.dmg_scale *= hard.z
		if (w["class"] as String) == "capital":
			turrets.range_scale = CAPITAL_REACH
