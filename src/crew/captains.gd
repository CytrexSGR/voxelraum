class_name Captains
## Hired captains and the work they do with his ships (docs/plan-sandbox-4-captains.md, lane C1). Everything is plain data in
## `GameState.captains`; a ship a captain flies is on the list of `Hangar` with the state "out". Whatever he buys or sells goes
## through the real shelves at the moment he is there. Functions that act return "" or the reason they did not, and a refusal
## changes nothing.
##
## Captain: {"id", "name", "licence" 0..2, "skill" 1..3, "ship": hangar id or 0, "order": {}, "purse": Cr he may spend,
##  "at": station id where he is or was last, "rest": the outpost a recall takes him to ("" = home), "leg": {}, "run": {},
##  "wait": why he waits or "", "runs", "earned", "log": [{"t", "text", "cr"}], "seq": number of the next run}.
## Order: {"kind"} and by kind: trade {"gates" 1..4} or {"item", "from", "to"} (station ids); supply {"item", "until"}; surplus
##  {"item", "above"}; mine {"item" (an ore), "system"}; guard {}; escort {}; haul {"item" (or a group), "from", "to", "above"}
##  ("from" and "to" are "home" or outpost ids). Supply, surplus and mine may name "place", an outpost instead of home.
##  A great work's id may stand as the "to" of a haul or the "place" of a supply; the item is then "needs" (what the running
##  stage lacks) and a supply has no "until".
## Leg: {} in a dock, else {"route": [system ids], "hop": int, "enter": t, "leave": t, "from": station, "to": station or "",
##  "roll": what the hop brings ("" = nothing, "attack")}.

const TRADE := "trade"
const SUPPLY := "supply"
const SURPLUS := "surplus"
const MINE := "mine"
const GUARD := "guard"
const ESCORT := "escort"
const HAUL := "haul"
const KINDS: Array[String] = [TRADE, HAUL, SUPPLY, SURPLUS, MINE, GUARD, ESCORT]
## What a haul may take besides one good.
const ALL_ORES := "all_ores"
const ALL_METALS := "all_metals"
## What a haul or a supply to a great work takes: whatever its running stage lacks.
const NEEDS := "needs"
const METALS: Array[String] = [Economy.STEEL, Economy.CRYSTAL, Economy.TITANIUM, Economy.IRIDIUM, Economy.ALLOY]
const LICENCE_NAMES: Array[String] = ["Light ships", "Freighters and frigates", "Capital ships"]
## The classes each licence adds.
const LICENCES: Array[Array] = [["fighter", "corvette", "miner"], ["freighter", "frigate", "tug"], ["cruiser", "capital"]]
## Wage per hour of work by licence, and its factor by skill.
const WAGE: Array[int] = [150, 300, 700]
## A captain keeps this share of what a run brings above its cost. With the small wage beside it a captain in a poor region
## costs little, and one in a rich region earns well too.
const SHARE := 0.1
const SKILL_WAGE: Array[float] = [1.0, 1.25, 1.5]
## Standing with the outpost's owner a licence asks for.
const HIRE_REP: Array[int] = [0, 25, 60]
## Names for hire change after this much world time.
const EPOCH_S := 14400.0
const PER_OUTPOST := 3
const CREW_MAX := 20
const LOG_MAX := 40
const PURSE_START := 5000
const SALT := 0x48495245
## The same quote is kept this long (world time), and no more than this many.
const QUOTE_S := 10.0
const QUOTES_KEPT := 200
## No tick takes more steps than this.
const STEPS_MAX := 100000
## "told" of a captain who never reported.
const TELL_NEVER := 1.0e9
const FIRST_NAMES: Array[String] = ["Mara", "Kofi", "Ines", "Tariq", "Sunniva", "Pavel", "Amara", "Jun", "Leila", "Mateo",
	"Anouk", "Ravi", "Freya", "Emeka", "Yuki", "Dario", "Zainab", "Lars", "Noor", "Tomas", "Ayumi", "Cyrus", "Greta", "Kwame",
	"Elif", "Nikos", "Priya", "Oren", "Salma", "Viktor", "Imani", "Hugo", "Mei", "Idris", "Runa", "Andrei", "Lucia", "Farid",
	"Saoirse", "Bruno", "Hana", "Malik", "Vera", "Joaquin", "Thandi", "Emil", "Samira", "Kenji", "Olga", "Rafael", "Nia",
	"Stellan", "Dalia", "Arjun", "Britta", "Osei", "Carmen", "Yusuf", "Wen", "Ilse"]
const LAST_NAMES: Array[String] = ["Voss", "Adeyemi", "Castillo", "Haddad", "Lindqvist", "Novak", "Okafor", "Tanaka", "Rahman",
	"Ferreira", "de Vries", "Iyer", "Halvorsen", "Nwosu", "Mori", "Bianchi", "Qureshi", "Nyberg", "Aziz", "Kowalski", "Sato",
	"Darvish", "Brandt", "Mensah", "Yilmaz", "Petrakis", "Nair", "Ben-Ami", "Mansour", "Orlov", "Baptiste", "Moreau", "Zhang",
	"Diallo", "Solheim", "Popescu", "Marino", "Karimi", "Byrne", "Silva", "Kim", "Sesay", "Horvat", "Aguilar", "Dlamini",
	"Fischer", "Nassar", "Watanabe", "Sokolova", "Ortega", "Banda", "Ekberg", "Shapiro", "Menon", "Krause", "Boateng",
	"Vidal", "Demir", "Liu", "Achterberg"]


## Whether captains wait for work at this station.
static func hires_here(entry: Dictionary) -> bool:
	var faction := Factions.get_def(entry.get("faction", "") as String)
	return entry.get("kind", -1) == NpcStation.Kind.OUTPOST and faction != null and not faction.hostile


## [{"key", "name", "licence", "skill", "wage" (Cr an hour), "rep" (standing needed), "why" ("" = can be hired)}].
static func for_hire(state: GameState, entry: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not hires_here(entry) or Trade.refusal(state, entry) != "":
		return out
	var sid := entry["id"] as String
	var faction := entry["faction"] as String
	var epoch := floori(state.world_time / EPOCH_S)
	var rng := Galaxy.make_rng(Galaxy.mix(Galaxy.mix(Galaxy.mix(state.galaxy.seed, SALT), sid.hash()), epoch))
	var ring := state.galaxy.get_system(Trade.system_of(sid)).ring
	var top := 2 if ring >= 4 else (1 if ring >= 2 else 0)
	var names := {}
	var taken := _taken(state, sid, epoch)
	for k in PER_OUTPOST:
		var licence := 0 if k == 0 else rng.randi_range(0, top)
		var draw := rng.randi_range(1, 9)
		var skill := 1 if draw <= 5 else (2 if draw <= 8 else 3)
		var name := ""
		while name == "" or names.has(name):
			name = "%s %s" % [FIRST_NAMES[rng.randi_range(0, FIRST_NAMES.size() - 1)], LAST_NAMES[rng.randi_range(0, LAST_NAMES.size() - 1)]]
		names[name] = true
		var key := "%d:%d" % [epoch, k]
		if taken.has(key):
			continue
		var pay := state.price(wage({"licence": licence, "skill": skill, "hired": Trade.system_of(sid)}, state))
		var rep := 0 if state.creative else HIRE_REP[licence]
		var why := ""
		if not state.creative and state.rep(faction) < rep:
			why = "Needs standing %d with %s" % [rep, Factions.get_def(faction).display_name]
		elif state.captains.size() >= crew_max(state):
			why = "Your crew is full"
		elif pay > state.credits:
			why = "One hour's wage is %d Cr" % pay
		out.append({"key": key, "name": name, "licence": licence, "skill": skill, "wage": pay, "rep": rep, "why": why})
	return out


## The names already hired at outpost `sid` in this epoch: key -> true.
static func _taken(state: GameState, sid: String, epoch: int) -> Dictionary:
	var out := {}
	var rec := state.hired.get(sid, {}) as Dictionary
	if not rec.is_empty() and int(rec["epoch"] as float) == epoch:
		for key: Variant in rec["keys"] as Array:
			out[str(key)] = true
	return out


## Takes one hour's wage; he waits at that station without a ship.
static func hire(state: GameState, entry: Dictionary, key: String) -> String:
	if not hires_here(entry):
		return "Nobody is for hire here"
	var refused := Trade.refusal(state, entry)
	if refused != "":
		return refused
	for row in for_hire(state, entry):
		if row["key"] != key:
			continue
		if row["why"] != "":
			return row["why"] as String
		var sid := entry["id"] as String
		var epoch := floori(state.world_time / EPOCH_S)
		var taken := _taken(state, sid, epoch)
		taken[key] = true
		state.hired[sid] = {"epoch": epoch, "keys": taken.keys()}
		state.credits -= row["wage"] as int
		state.captain_seq += 1
		var hand := make(state.captain_seq, row["name"] as String, row["licence"] as int, row["skill"] as int, sid)
		hand["hired"] = Trade.system_of(sid)
		state.captains.append(hand)
		return ""
	return "Not for hire any more"


## A new captain without ship or orders.
static func make(id: int, name: String, licence: int, skill: int, at: String) -> Dictionary:
	return {"id": id, "name": name, "licence": licence, "skill": skill, "ship": 0, "order": {}, "purse": PURSE_START, "at": at,
		"leg": {}, "run": {}, "wait": "", "runs": 0, "earned": 0, "log": [], "seq": 1, "rest": "",
		# Wage not paid yet, what he brought aboard himself, when he acts next, when he last reported earnings, called back.
		"owed": 0, "held": {}, "due": 0.0, "told": -TELL_NEVER, "recall": false}


## No order, nothing running: he sits in the dock.
static func is_idle(c: Dictionary) -> bool:
	return (c["order"] as Dictionary).is_empty() and (c["run"] as Dictionary).is_empty() and (c["leg"] as Dictionary).is_empty() \
			and not (c["recall"] as bool)


static func dismiss(state: GameState, id: int) -> String:
	var c := find(state, id)
	if c.is_empty():
		return "No such captain"
	if not is_idle(c):
		return "Out flying: call the ship back first"
	var owed := state.price(c["owed"] as int)
	if owed > state.credits:
		return "Wages of %d Cr are owed and you have %d Cr" % [owed, state.credits]
	state.credits -= owed
	state.captains.erase(c)
	return ""


## A captain as he is read from a save: JSON knows no whole numbers and no typed lists.
static func from_save(d: Dictionary) -> Dictionary:
	var c := make(0, "", 0, 1, CaptainRuns.HOME)
	c.merge(d.duplicate(true), true)
	_whole(c, ["id", "licence", "skill", "ship", "purse", "runs", "earned", "seq", "owed", "hired"])
	for line: Variant in c["log"] as Array:
		_whole(line as Dictionary, ["cr"])
	_whole(c["order"] as Dictionary, ["gates", "system"])
	_whole(c["run"] as Dictionary, ["n", "hops", "cost", "income", "sys"])
	var leg := c["leg"] as Dictionary
	if not leg.is_empty():
		_whole(leg, ["hop"])
		var route: Array[int] = []
		for sys: Variant in leg["route"] as Array:
			route.append(int(sys as float))
		leg["route"] = route
	return c


static func _whole(d: Dictionary, keys: Array) -> void:
	for k: String in keys:
		if d.has(k):
			d[k] = int(d[k] as float)


static var _quotes := {}


static func find(state: GameState, id: int) -> Dictionary:
	for c in state.captains:
		if (c["id"] as int) == id:
			return c
	return {}


## The captain who has ship `ship_id`, {} for none.
static func of_ship(state: GameState, ship_id: int) -> Dictionary:
	for c in state.captains:
		if ship_id > 0 and (c["ship"] as int) == ship_id:
			return c
	return {}


## Wage per hour of work. With `state`, less for one hired where a habitat of his partner stands.
static func wage(c: Dictionary, state: GameState = null) -> int:
	var full := float(WAGE[c["licence"] as int]) * SKILL_WAGE[(c["skill"] as int) - 1]
	if state != null:
		full *= FactionSites.wage_factor(state, c.get("hired", -1) as int)
	return roundi(full)


static func crew_max(state: GameState) -> int:
	return CREW_MAX + FactionSites.crew_bonus(state)


## The captain's share of a run that brought `profit`.
static func share(profit: int) -> int:
	return floori(float(maxi(profit, 0)) * SHARE)


## The smallest licence that flies a ship of class `cls`.
static func licence_for(cls: String) -> int:
	for k in LICENCES.size():
		if LICENCES[k].has(cls):
			return k
	return LICENCES.size() - 1


## Gives him ship `ship_id` of the list (0 = takes it from him). He goes to where it lies.
static func assign(state: GameState, id: int, ship_id: int) -> String:
	var c := find(state, id)
	if c.is_empty():
		return "No such captain"
	if not is_idle(c):
		return "Out flying: call the ship back first"
	if ship_id == c["ship"]:
		return ""
	if ship_id == 0:
		c["ship"] = 0
		c["held"] = {}
		return ""
	var e := Hangar.find(state, ship_id)
	if e.is_empty():
		return "No such ship"
	if e["state"] == Hangar.TRANSIT:
		return "That ship is still on its way"
	if e["state"] == Hangar.LOST:
		return "That ship is lost: rebuild it first"
	if e["state"] == Hangar.OUT or not of_ship(state, ship_id).is_empty():
		return "Another captain has that ship"
	var sheet := e["sheet"] as Dictionary
	if sheet.is_empty():
		return "That ship cannot be read"
	if licence_for(sheet["class"] as String) > (c["licence"] as int):
		return "No licence for that ship"
	if (sheet["accel"] as float) <= 0.0:
		return "That ship cannot fly"
	c["ship"] = ship_id
	c["at"] = e["station"]
	c["held"] = {}
	c["wait"] = ""
	return ""


## The player took ship `ship_id` (boarded it, or it is gone): the captain who had it has none, and no order.
static func unship(state: GameState, ship_id: int) -> void:
	var c := of_ship(state, ship_id)
	if c.is_empty():
		return
	c["ship"] = 0
	c["held"] = {}
	CaptainRuns.idle(state, c)


static func set_purse(state: GameState, id: int, credits: int) -> String:
	var c := find(state, id)
	if c.is_empty():
		return "No such captain"
	if credits < 0:
		return "A purse cannot be less than nothing"
	c["purse"] = credits
	return ""


## Waiting in a dock for something to change: an order, but nothing running.
static func _waits(c: Dictionary) -> bool:
	return (c["run"] as Dictionary).is_empty() and (c["leg"] as Dictionary).is_empty()


## The new state of orders takes effect: at once when he waits or stands watch, else when what he does now is done.
static func _turn(state: GameState, c: Dictionary) -> void:
	var run := c["run"] as Dictionary
	if not _waits(c):
		run["switch"] = true
	var watch: bool = (c["leg"] as Dictionary).is_empty() and (run.get("step", "") == GUARD or run.get("step", "") == ESCORT)
	if _waits(c) or watch:
		c["due"] = CaptainRuns.snap_t(state.world_time)
	c["wait"] = ""


## Gives a new order; it starts when the running leg ends. {} = no order, he stays in the dock.
static func order(state: GameState, id: int, order: Dictionary) -> String:
	var c := find(state, id)
	if c.is_empty():
		return "No such captain"
	if order.is_empty():
		if is_idle(c):
			return ""
		var escorts: bool = (c["run"] as Dictionary).get("kind", "") == ESCORT
		c["order"] = {}
		c["rest"] = ""
		c["recall"] = escorts  # an escort does not stay where the player happens to be
		if _waits(c) and not escorts:
			CaptainRuns.idle(state, c)
		else:
			_turn(state, c)
		return ""
	var why := _refusal(state, c, order)
	if why != "":
		return why
	var was_idle := is_idle(c)
	c["order"] = _clean(order)
	c["recall"] = false
	c["rest"] = ""
	if was_idle:
		var e := Hangar.find(state, c["ship"] as int)
		e["state"] = Hangar.OUT
		c["at"] = e["station"]
	_turn(state, c)
	return ""


## The order with only the keys of its kind, as typed values.
static func _clean(order: Dictionary) -> Dictionary:
	var kind := order["kind"] as String
	var out := {"kind": kind}
	match kind:
		TRADE:
			if order.has("gates"):
				return {"kind": kind, "gates": order["gates"] as int}
			return {"kind": kind, "item": order["item"], "from": order["from"], "to": order["to"]}
		HAUL:
			return {"kind": kind, "item": order["item"], "from": order["from"], "to": order["to"],
				"above": order.get("above", 0.0) as float}
		SUPPLY:
			if CaptainRuns.is_work(order.get("place", "") as String):
				return {"kind": kind, "item": NEEDS, "place": order["place"]}
			out.merge({"item": order["item"], "until": order["until"] as float})
		SURPLUS:
			out.merge({"item": order["item"], "above": order["above"] as float})
		MINE:
			out.merge({"item": order["item"], "system": order["system"] as int})
		_:
			return out
	# Home is what an order without a place means.
	var place := order.get("place", "") as String
	if Outposts.is_id(place):
		out["place"] = place
	return out


## The goods a haul of `item` takes: one good, or a group.
static func haul_items(item: String) -> Array[String]:
	var out: Array[String] = []
	if item == ALL_METALS:
		out.assign(METALS)
	elif item == ALL_ORES:
		for ore: String in Economy.ORE_BLOCK:
			out.append(ore)
	elif Economy.ITEMS.has(item):
		out.append(item)
	return out


static func haul_title(item: String) -> String:
	if item == NEEDS:
		return "what it needs"
	if item == ALL_ORES:
		return "ore"
	return "metals and crystal" if item == ALL_METALS else Economy.item_name(item)


## Where an order leaves what it brings: an outpost or home. For a work it is where what the work does not take goes back.
static func drop_of(order: Dictionary) -> String:
	var key := "to" if order.get("kind", "") == HAUL else "place"
	if key == "to" and CaptainRuns.is_work(order.get("to", "") as String):
		key = "from"
	var sid := order.get(key, "") as String
	return sid if Outposts.is_id(sid) else CaptainRuns.HOME


## The outposts and great works captain `c` has to do with: in his order, his run, his way and where he rests.
static func posts_named(c: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var order := c["order"] as Dictionary
	var run := c["run"] as Dictionary
	for sid: Variant in [order.get("place", ""), order.get("from", ""), order.get("to", ""), run.get("from", ""),
			run.get("to", ""), run.get("drop", ""), run.get("work", ""), (c["leg"] as Dictionary).get("to", ""), c.get("rest", "")]:
		if Outposts.is_id(sid as String) or CaptainRuns.is_work(sid as String):
			out.append(sid as String)
	return out


## Outpost `id` may not be worked past this time yet: a captain has something to do before the rest of its work. INF when
## nobody has.
static func holds_until(state: GameState, id: String) -> float:
	var out := INF
	for c in state.captains:
		var due := c["due"] as float
		if due > 0.0 and due < out and (c["at"] == id or posts_named(c).has(id)):
			out = due
	return out


## Why this captain cannot be given `order`, "" when he can. Changes nothing.
static func _refusal(state: GameState, c: Dictionary, order: Dictionary) -> String:
	var e := Hangar.find(state, c["ship"] as int) if (c["ship"] as int) > 0 else {}
	if e.is_empty():
		return "No ship given yet"
	if e["state"] == Hangar.TRANSIT:
		return "That ship is still on its way"
	if e["state"] == Hangar.LOST:
		return "That ship is lost: rebuild it first"
	var kind := order.get("kind", "") as String
	if not KINDS.has(kind):
		return "No such order"
	var item := order.get("item", "") as String
	var home := state.galaxy.home_id
	var sys := e["system"] as int
	if kind == ESCORT:
		return ""
	if CaptainRuns.needs_home(order) and home_gone(state):
		return "The home station is gone"
	if kind == HAUL:
		return _haul_refusal(state, e, order)
	var place := order.get("place", "") as String
	if kind == SUPPLY and CaptainRuns.is_work(place):
		return _work_refusal(state, e, item, place)
	var drop := CaptainRuns.HOME
	if place != "" and place != CaptainRuns.HOME and (kind == SUPPLY or kind == SURPLUS or kind == MINE):
		if Outposts.entry(state, place).is_empty():
			return "No such outpost"
		drop = place
	var goal := CaptainRuns.sys_of(state, drop)
	if kind == TRADE and order.has("gates"):
		var gates := order.get("gates", 0) as int
		return "" if gates >= 1 and gates <= 4 else "Pick 1 to 4 gates"
	if kind == TRADE:
		var ends: Array[String] = [order.get("from", "") as String, order.get("to", "") as String]
		if not Economy.ITEMS.has(item):
			return "Pick a good"
		if ends[0] == ends[1]:
			return "Pick two different stations"
		for sid in ends:
			var entry := Trade.entry_of(state, sid)
			if entry.is_empty() or not state.price_seen.has(sid):
				return "You know no prices of that station"
			if Trade.refusal(state, entry) != "":
				return "Docking refused there"
			if not Market.trades(entry, state).has(item):
				return "%s does not trade %s" % [Trade.station_title(state, entry), Economy.item_name(item)]
		if state.galaxy.route(sys, Trade.system_of(ends[0]), state).is_empty() \
				or state.galaxy.route(Trade.system_of(ends[0]), Trade.system_of(ends[1]), state).is_empty():
			return "No way leads there over open lanes"
		return ""
	if state.galaxy.route(sys, goal, state).is_empty():
		return "No way leads home over open lanes" if drop == CaptainRuns.HOME else "No way leads there over open lanes"
	match kind:
		SUPPLY:
			if not Economy.ITEMS.has(item):
				return "Pick a good"
			if (order.get("until", 0.0) as float) < 1.0:
				return "Say how much the storage should hold"
		SURPLUS:
			if not Economy.ITEMS.has(item):
				return "Pick a good"
			if (order.get("above", -1.0) as float) < 0.0:
				return "Say how much the storage should keep"
		MINE:
			var target := order.get("system", -1) as int
			if not Economy.ORE_BLOCK.has(item):
				return "Pick an ore"
			if target < 0 or target >= state.galaxy.systems.size():
				return "No such system"
			if not SystemContent.ores_for_ring(state.galaxy.get_system(target).ring).has(Economy.ORE_BLOCK[item]):
				return "%s has no %s" % [state.galaxy.get_system(target).name, Economy.item_name(item)]
			if CaptainRuns.mining_rate(e, item) <= 0.0:
				return "The ship has no working mining laser"
			if state.galaxy.route(sys, target, state).is_empty() or state.galaxy.route(target, goal, state).is_empty():
				return "No way leads there over open lanes"
	return ""


## Why the ship of `e` cannot bring `item` to work `id`, "" when it can.
static func _work_refusal(state: GameState, e: Dictionary, item: String, id: String) -> String:
	var work := CaptainRuns.work_of(state, id)
	if work.is_empty():
		return "No such building site" if FactionSites.is_place(id) else "No such great work"
	if (work["stage"] as int) >= GreatWorks.STAGES:
		return "It is finished"
	if item != NEEDS:
		return "A %s takes what it needs" % ("site" if work.has("site") else "work")
	if work.has("site") and state.standing(work["faction"] as String) == GameState.Standing.HOSTILE:
		return "They will not take goods from an enemy"
	if CaptainRuns.hold_of(e, item) <= 0.0:
		return "The ship has no hold for that"
	if state.galaxy.route(e["system"] as int, work["system"] as int, state).is_empty():
		return "No way leads there over open lanes"
	return ""


static func _haul_refusal(state: GameState, e: Dictionary, order: Dictionary) -> String:
	var item := order.get("item", "") as String
	var ends: Array[String] = [order.get("from", "") as String, order.get("to", "") as String]
	var to_work := CaptainRuns.is_work(ends[1])
	if haul_items(item).is_empty() and item != NEEDS:
		return "Pick a good"
	for sid: String in ends.slice(0, 1 if to_work else 2):
		if sid != CaptainRuns.HOME and Outposts.entry(state, sid).is_empty():
			return "No such outpost"
	if item == NEEDS and not to_work:  # only a work lacks something
		return "Pick a good"
	if ends[0] == ends[1]:
		return "Pick two different places"
	if (order.get("above", 0.0) as float) < 0.0:
		return "Say how much the place should keep"
	if to_work:
		var why := _work_refusal(state, e, item, ends[1])
		if why != "":
			return why
	if CaptainRuns.hold_of(e, item) <= 0.0:
		return "The ship has no hold for that"
	var from := CaptainRuns.sys_of(state, ends[0])
	if state.galaxy.route(e["system"] as int, from, state).is_empty() \
			or state.galaxy.route(from, CaptainRuns.sys_of(state, ends[1]), state).is_empty():
		return "No way leads there over open lanes"
	return ""


## Of home and the places of his order, the one with the fewest gates from where his way ends now; "" for home.
static func _nearest_rest(state: GameState, c: Dictionary) -> String:
	var order := c["order"] as Dictionary
	var leg := c["leg"] as Dictionary
	var here := (leg["route"] as Array).back() as int if not leg.is_empty() else CaptainRuns.pos_sys(state, c)
	var best := ""
	var way := state.galaxy.route(here, state.galaxy.home_id, state).size()
	for key: String in ["place", "from", "to"]:
		var sid := order.get(key, "") as String
		if not Outposts.is_id(sid) or Outposts.entry(state, sid).is_empty():
			continue
		var gates := state.galaxy.route(here, Outposts.system_of(sid), state).size()
		if gates > 0 and (way == 0 or gates < way):
			best = sid
			way = gates
	return best


## Ends the order: he finishes the running leg and what he carries, then docks at home, or at the outpost of the order
## when that is nearer. A second call from an outpost takes him home.
static func recall(state: GameState, id: int) -> String:
	var c := find(state, id)
	if c.is_empty():
		return "No such captain"
	if (c["ship"] as int) == 0:
		return "No ship given yet"
	if is_idle(c):
		if c["at"] == CaptainRuns.HOME:
			return "At home already"
		var e := Hangar.find(state, c["ship"] as int)
		if e.is_empty() or e["state"] != Hangar.HERE:
			return "That ship is not at hand"
		e["state"] = Hangar.OUT
		c["at"] = e["station"]
	elif c["recall"] as bool:
		return "On the way home already"
	c["rest"] = _nearest_rest(state, c)
	c["recall"] = true
	c["order"] = {}
	_turn(state, c)
	return ""


## What an order would bring with his ship: {"per_hour": Cr after wages, "text": the plan in one line, "risk": "safe" | "some
## pirates" | "dangerous", "why": "" or why it cannot be given, "repairs": Cr due before the first run}. Changes nothing.
static func quote(state: GameState, id: int, order: Dictionary) -> Dictionary:
	var c := find(state, id)
	if c.is_empty():
		return {"per_hour": 0, "text": "", "risk": "safe", "why": "No such captain"}
	# The page asks for every kind of order once a second: the same question within ten seconds of world time is answered
	# from the last one.
	var key := "%d|%d|%d|%s|%s|%d|%d|%d" % [state.get_instance_id(), id, c["ship"], c["at"], JSON.stringify(order),
			CaptainRuns.budget(state, c), floori(state.world_time / QUOTE_S), state.price_seen.size()]
	if _quotes.has(key):
		return (_quotes[key] as Dictionary).duplicate()
	var why := _refusal(state, c, order)
	var out := {"per_hour": 0, "text": "", "risk": "safe", "why": why}
	if why == "":
		out = CaptainRuns.estimate(_ctx(state), c, _clean(order))
		out["repairs"] = state.price(CaptainRisk.repair_price(CaptainRuns.ship(state, c)))
	if _quotes.size() >= QUOTES_KEPT:
		_quotes.clear()
	_quotes[key] = out
	return out.duplicate()


## What a tick or a quote works with: the station with the home storage (`home`, or the scene's; null while there is none to
## reach, or the home is lost) and the outposts of the scene.
static func _ctx(state: GameState, home: Station = null) -> CaptainRuns.Ctx:
	var main: Main = null
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null:
		for n in tree.root.get_children():
			var m := n as Main
			if m != null and m.state == state:
				main = m
				break
	var gone := home == null and home_gone(state)
	if main != null and home == null and not gone:
		home = main.station
	var ctx := CaptainRuns.Ctx.new(state, home, main.outposts if main != null else null)
	ctx.gone = gone
	ctx.works = main.works if main != null else null
	ctx.sites = main.sites if main != null else null
	return ctx


## Whether the home station was destroyed, in front of the player or while he was away. Without a scene nobody can tell: false.
static func home_gone(state: GameState) -> bool:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return false
	for n in tree.root.get_children():
		var main := n as Main
		if main != null and main.state == state:
			return not is_instance_valid(main.station) or not main.station.is_alive() \
					or (main.home_keeper != null and main.home_keeper.lost)
	return false


## Works through everything that was due until `state.world_time`, in the order of time. Returns the reports since the last call:
## [{"captain": id, "text", "cr", "level": WorldEvents.Level}]. `home` is the station with the storage (found in the scene
## when not given).
static func tick(state: GameState, home: Station = null) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if state.captains.is_empty() and state.captain_news.is_empty():
		return out
	var ctx := _ctx(state, home)
	for c in state.captains:
		CaptainRuns.sync(ctx, c)
	var now := state.world_time
	for step in STEPS_MAX:
		var next := {}
		for c in state.captains:
			var due := c["due"] as float
			if due <= 0.0 or due > now + 0.0005:
				continue
			if next.is_empty() or due < (next["due"] as float) or (due == (next["due"] as float) and (c["id"] as int) < (next["id"] as int)):
				next = c
		if next.is_empty():
			break
		state.world_time = next["due"] as float
		CaptainRuns.step(ctx, next, state.world_time)
		state.world_time = now
	out.assign(state.captain_news)
	state.captain_news.clear()
	return out


# --- for the ships one sees (`CaptainLive`) --------------------------------------------------------

## The captains' ships that are in system `sys` now: [{"captain": id, "ship": hangar id, "kind": order kind, "hop", "prev_sys"
## (-1 at the start), "next_sys" (-1 where he docks), "enter", "leave", "station": where he starts or docks ("" in passing),
## "roll", "carries": {"item", "units"} or {}, "text": "to Quotis with 180 Alloy"}]. Guards at home and escorts are among them.
static func in_system(state: GameState, sys: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for c in state.captains:
		var e := CaptainRuns.ship(state, c)
		var run := c["run"] as Dictionary
		if e.is_empty() or run.is_empty():
			continue
		var leg := c["leg"] as Dictionary
		var row := {"captain": c["id"], "ship": c["ship"], "kind": run["kind"], "hop": 0, "prev_sys": -1, "next_sys": -1,
			"enter": run["t0"], "leave": c["due"], "station": "", "roll": "", "carries": _carries(e, c), "text": ""}
		if not leg.is_empty():
			var route := leg["route"] as Array
			var hop := leg["hop"] as int
			if (route[hop] as int) != sys:
				continue
			var last := route.size() - 1
			row.merge({"hop": hop, "prev_sys": route[hop - 1] if hop > 0 else -1, "next_sys": route[hop + 1] if hop < last else -1,
					"enter": leg["enter"], "leave": leg["leave"], "roll": leg["roll"]}, true)
			if hop == last and leg["to"] != "":
				row["station"] = leg["to"]
			elif hop == 0:
				row["station"] = leg["from"]
			row["text"] = _leg_text(state, row, run, route[last] as int, leg["to"] as String)
		elif run["step"] == GUARD and sys == state.galaxy.home_id and run.get("on", false) as bool:
			row.merge({"station": CaptainRuns.HOME, "text": "guards the station"}, true)
		elif run["step"] == ESCORT and sys == state.current_system:
			row["text"] = "flies with you"
		else:
			continue
		out.append(row)
	return out


static func _carries(e: Dictionary, c: Dictionary) -> Dictionary:
	var items: Array = (c["held"] as Dictionary).keys()
	items.sort()
	for item: String in items:
		var units := CaptainRuns.carried(e, c, item)
		if units >= 1.0:
			return {"item": item, "units": units}
	return {}


static func _leg_text(state: GameState, row: Dictionary, run: Dictionary, end: int, to: String) -> String:
	if run["step"] == "mining":
		return "mines %s" % Economy.item_name(run["item"] as String)
	var own := to == CaptainRuns.HOME or Outposts.is_id(to) or CaptainRuns.is_work(to)
	var where := CaptainRuns.place(state, to) if own else state.galaxy.get_system(end).name
	var carries := row["carries"] as Dictionary
	if run["kind"] == HAUL:
		var title := haul_title(run["item"] as String)
		if run["step"] == "load":
			return "to %s for %s" % [where, title]
		if not carries.is_empty():
			return "to %s with %d %s" % [where, int(run.get("sold", 0.0) as float), run.get("what", title)]
	if carries.is_empty():
		return "to %s" % where
	return "to %s with %d %s" % [where, int(carries["units"] as float), Economy.item_name(carries["item"] as String)]


## The hop of captain `id` was seen: `snap` is his ship as it is now. An attack that was rolled for the hop is settled by that.
static func seen(state: GameState, id: int, snap: Dictionary) -> void:
	var c := find(state, id)
	if c.is_empty():
		return
	var e := CaptainRuns.ship(state, c)
	if e.is_empty():
		return
	var now := snap.duplicate(true)
	if not now.has("design") and (e["snap"] as Dictionary).has("design"):
		now["design"] = (e["snap"] as Dictionary)["design"]
	e["snap"] = now
	e["sheet"] = Hangar.sheet_of(now)
	passed(state, id)


## The hop of captain `id` was seen and left the ship as it was.
static func passed(state: GameState, id: int) -> void:
	var c := find(state, id)
	if not c.is_empty() and not (c["leg"] as Dictionary).is_empty():
		(c["leg"] as Dictionary)["roll"] = ""


## His ship was destroyed or disabled while it was seen. It is lost on the list with its fee; the captain comes home.
static func lost(state: GameState, id: int, cause: String) -> void:
	var c := find(state, id)
	if not c.is_empty() and (c["ship"] as int) > 0:
		CaptainRisk.wreck(state, c, cause, CaptainRuns.snap_t(state.world_time))


## Ships that guard the home station, for a raid that is only counted: [{"class", "hp", "dps", "shield", "ship", "captain"}].
static func guards(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for c in state.captains:
		if not _stands_guard(c):
			continue
		var e := CaptainRuns.ship(state, c)
		var r := SaveGame.restore_snapshot(e.get("snap", {}) as Dictionary)
		if r.is_empty():
			continue
		var g := r["grid"] as VoxelGrid
		var hp := 0.0
		for i in g.cells.size():
			if g.cells[i] != 0:
				hp += g.hp[i]
		var turrets := DesignSheet.measure_grid(g, r["voxel_size"] as float, true)["turrets"] as Dictionary
		var sheet := e["sheet"] as Dictionary
		out.append({"class": sheet["class"], "hp": hp, "dps": turrets.get("dps", 0.0), "shield": sheet["shield"], "ship": c["ship"],
				"captain": c["id"]})
	return out


static func _stands_guard(c: Dictionary) -> bool:
	var run := c["run"] as Dictionary
	return (c["ship"] as int) > 0 and (c["leg"] as Dictionary).is_empty() and run.get("step", "") == GUARD \
			and run.get("on", false) as bool


## What a counted raid did to the guards: hangar ids that were lost.
static func guards_lost(state: GameState, ships: Array[int]) -> void:
	for ship_id in ships:
		var c := of_ship(state, ship_id)
		if not c.is_empty() and _stands_guard(c):
			CaptainRisk.wreck(state, c, "the raid", CaptainRuns.snap_t(state.world_time))
