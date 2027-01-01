class_name Chronicle
extends Node
## What happened in this game, one plain line each (`GameState.chronicle`), and the one place that watches for it: it counts
## for the long goals (`Ambitions`), marks them done and keeps the HUD's line about the next one. It listens to the world's
## events; what no event tells (yard level, station rank, a lost ship) it reads once a second.

const CAP := 200
const DAY_S := 86400.0
const POLL_S := 1.0
## A raid is told by more than one signal: the same line inside this counts once.
const SAME_RAID_S := 60.0

var main: Main
## "Next: ..." of the long goals, "" when there is none.
var next_line := ""

var _t := 0.0
var _state_id := 0   ## the game `_lost` belongs to
var _lost := {}   ## hangar id -> true: ships on the list as lost
var _signals: Node = null   ## the `SignalSites` listened to
var _site_news: Array[Dictionary] = []   ## of the building sites, told together at the end of the frame


func _ready() -> void:
	var events := main.events
	events.traded.connect(_on_traded)
	events.system_entered.connect(_on_system_entered)
	events.nest_destroyed.connect(_on_nest_destroyed)
	events.ship_built.connect(_on_ship_built)
	events.home_raid_resolved.connect(_on_raid_result)
	main.combat.hit_landed.connect(_on_hit)
	main.raid.wave_cleared.connect(func(_idx: int) -> void: _raid_line("Fought off a raid on your station"))
	main.raid.station_lost.connect(func() -> void: _raid_line("Your station was destroyed"))
	main.raid.attack_resolved.connect(func(_id: int, result: Dictionary) -> void: _on_raid_result(result))
	if main.sites != null:
		main.sites.stage_done.connect(func(site: Dictionary) -> void: _on_site_news(site, false, false))
		main.sites.site_done.connect(func(site: Dictionary, partner: bool) -> void: _on_site_news(site, true, partner))
	poll.call_deferred()


func _process(delta: float) -> void:
	_bind_signals()
	_t += delta
	if _t >= POLL_S:
		_t = 0.0
		poll()


static func add(state: GameState, text: String, t := NAN) -> void:
	state.chronicle.append({"t": state.world_time if is_nan(t) else t, "text": text})
	while state.chronicle.size() > CAP:
		state.chronicle.pop_front()


## Day 1 is the first 24 h of world time: what happened while he was away lies where it belongs.
static func day(t: float) -> int:
	return int(t / DAY_S) + 1


static func clock(t: float) -> String:
	var s := int(fmod(t, DAY_S))
	return "%02d:%02d" % [s / 3600, s / 60 % 60]


func pin(id: String) -> void:
	Ambitions.pin(main.state, id)
	poll()


## Reads what no event tells and marks the goals reached.
func poll() -> void:
	if not _begin():
		next_line = ""
		return
	var st := main.state
	_watch_lost()
	_watch_finds()
	var yard := is_instance_valid(main.station)
	if yard and main.station.shipyard_level > (st.counters.get("yard", 1) as int):
		st.counters["yard"] = main.station.shipyard_level
		add(st, "Shipyard level %d" % main.station.shipyard_level)
	var rank := Ambitions.station_rank(main)
	if rank > (st.counters.get("rank", 1) as int):
		st.counters["rank"] = rank
		add(st, "Your station is now a %s" % HomeStanding.name_of(rank))
	for d in Ambitions.list():
		var id := d["id"] as String
		if not Ambitions.done(st, id) and Ambitions.met(main, d):
			(st.counters["done"] as Dictionary)[id] = st.world_time
			add(st, "Reached: %s" % d["text"])
			var pay := 0 if st.creative else d["reward"] as int
			st.credits += pay
			main.events.rewarded.emit("goal")
			main.events.notify.emit("Goal reached: %s%s" % [d["text"], "" if pay == 0 else ", +" + Hud.format_credits(pay)],
					WorldEvents.Level.INFO, "")
	next_line = Ambitions.next_line(main)


## False when this game keeps no records. The first time in a game it takes over what the state can still tell: goals
## already met go into the chronicle without a date and without a notice.
func _begin() -> bool:
	# Behind the title screen the world holds the default game: nothing there is his.
	if StartScreen.title_open or not Ambitions.active(main):
		return false
	var st := main.state
	if _state_id != st.get_instance_id():
		_state_id = st.get_instance_id()
		_lost = _lost_ships()
	if st.counters.has("begun"):
		return true
	var profit := 0
	var sold_in := {}
	for row in st.trade_log:
		if (row["units"] as float) <= 0.0:
			continue
		profit += maxi(row.get("profit", 0) as int, 0)
		var sys := Trade.system_of(row["station"] as String)
		if sys >= 0:
			sold_in[str(sys)] = 1
	var nests := 0
	var large := 0
	# A destroyed nest is kept under its station id; other marks carry a prefix with a colon.
	for key: String in st.destroyed_npc:
		if key.contains(":"):
			continue
		nests += 1
		if (Trade.entry_of(st, key).get("size", 0) as int) >= 1:
			large += 1
	st.counters.merge({"begun": 1, "trade_cr": profit, "sold_in": sold_in, "nests": nests, "large_nests": large, "designs": 0,
			"done": {}, "pin": "", "ring": Ambitions.ring(st), "rank": Ambitions.station_rank(main),
			"yard": main.station.shipyard_level if is_instance_valid(main.station) else 1})
	for d in Ambitions.list():
		if Ambitions.met(main, d):
			(st.counters["done"] as Dictionary)[d["id"]] = -1.0
			add(st, "Reached: %s" % d["text"], -1.0)
	return true


func _lost_ships() -> Dictionary:
	var out := {}
	for e in main.state.hangar:
		if e["state"] == Hangar.LOST:
			out[e["id"]] = true
	return out


func _watch_lost() -> void:
	var now := _lost_ships()
	for e in main.state.hangar:
		if now.has(e["id"]) and not _lost.has(e["id"]):
			add(main.state, "Lost the %s in %s" % [e["name"], _system_name(e["system"] as int)])
	_lost = now


func _system_name(id: int) -> String:
	var info := main.state.galaxy.get_system(id)
	return info.name if info != null else "unknown space"


func _on_traded(station_id: String, item: String, units: float, _credits: int) -> void:
	if not _begin():
		return
	var st := main.state
	if item == "hull":
		if units < 0.0 and not st.hangar.is_empty():
			add(st, "Bought the %s at %s" % [st.hangar.back()["name"], Trade.station_title(st, Trade.entry_of(st, station_id))])
	elif units > 0.0 and not st.trade_log.is_empty():
		var row: Dictionary = st.trade_log.back()
		if row["station"] != station_id or row["item"] != item:
			return
		st.counters["trade_cr"] = (st.counters.get("trade_cr", 0) as int) + maxi(row.get("profit", 0) as int, 0)
		var sys := Trade.system_of(station_id)
		if sys >= 0 and sys == st.current_system:   # not what the exchange at home sells there
			(st.counters["sold_in"] as Dictionary)[str(sys)] = 1
	poll()


## His first shot on a pirate, from his ship or a turret of his station.
func _on_hit(source: Node, target: VoxelBody, _layer: int, _amount: float, _pos: Vector3) -> void:
	if main.state.counters.has("pirate_hit") or (source != main.player and source != main.station) \
			or Combat.team_of(target) != Teams.PIRATES or not _begin():
		return
	main.state.counters["pirate_hit"] = 1
	poll()


func _on_system_entered(system_id: int) -> void:
	if not _begin():
		return
	var st := main.state
	var info := st.galaxy.get_system(system_id)
	if info != null and info.ring > (st.counters.get("ring", 0) as int):
		st.counters["ring"] = info.ring
		add(st, "First time in ring %d: %s" % [info.ring, info.name])
	poll()


func _on_nest_destroyed(system_id: int, large: bool) -> void:
	if not _begin():
		return
	var st := main.state
	st.counters["nests"] = (st.counters.get("nests", 0) as int) + 1
	if large:
		st.counters["large_nests"] = (st.counters.get("large_nests", 0) as int) + 1
	add(st, "Destroyed a %spirate nest in %s" % ["large " if large else "", _system_name(system_id)])
	poll()


func _on_ship_built(ship_name: String, own_design: bool) -> void:
	if not _begin():
		return
	var st := main.state
	if own_design:
		st.counters["designs"] = (st.counters.get("designs", 0) as int) + 1
	add(st, "Built the %s at your yard" % ship_name)
	poll()


func _on_site_news(site: Dictionary, done: bool, partner: bool) -> void:
	if _site_news.is_empty():
		_tell_sites.call_deferred()
	_site_news.append({"site": site, "done": done, "partner": partner})


## Of the news since the last frame the newest of each site that concerns him: finished ones into the chronicle, all of
## them in one message.
func _tell_sites() -> void:
	var latest := {}
	for n in _site_news:
		var id := (n["site"] as Dictionary)["id"] as String
		latest.erase(id)   # the newest one last
		latest[id] = n
	_site_news.clear()
	if not _begin():
		return
	var st := main.state
	var told: Array[Dictionary] = []
	for n: Dictionary in latest.values():
		var site := n["site"] as Dictionary
		if not SiteInfo.concerns(st, site):
			continue
		told.append(n)
		if n["done"] as bool:
			add(st, SiteInfo.chronicle_text(st, site), SiteInfo.finished_at(st, site))
	if told.is_empty():
		return
	var action := "map:%d" % (told[0]["site"] as Dictionary)["system"] if told.size() == 1 else ""
	main.events.notify.emit(SiteInfo.news_text(st, told), WorldEvents.Level.INFO, action)
	poll()


## `Main.signals` may come after this node.
func _bind_signals() -> void:
	var s := SignalInfo.sites(main)
	if s != null and s != _signals:
		_signals = s
		if not s.is_connected(&"finished", _on_signal_finished):
			s.connect(&"finished", _on_signal_finished)


## A signal is used up: counted (a relic is not one, a lost freighter is no signal followed to its end) and said.
func _on_signal_finished(sig: Dictionary, what: Dictionary) -> void:
	var st := main.state
	if _begin() and not sig.has("name") and not what.get("lost", false) as bool:
		st.counters["signals"] = (st.counters.get("signals", 0) as int) + 1
	var text := SignalInfo.finished_text(st, sig, what)
	if text != "":
		var piece := what.get("piece", {}) as Dictionary
		var action := ""
		if piece.get("charted", false) as bool:
			action = "map:%d" % (Signals.relics(st)[piece["relic"] as int]["system"] as int)
		main.events.notify.emit(text, WorldEvents.Level.INFO, action)
	if _begin() and sig.get("kind", "") in ["cache", "derelict", "box"]:
		_tell_find(sig)
	poll()


## What else lay there (`Lore`): shown, and kept with the day's events.
func _tell_find(sig: Dictionary) -> void:
	var st := main.state
	var info := st.galaxy.get_system(sig.get("system", st.current_system) as int)
	var id := Lore.next_find(st, info.ring) if info != null else ""
	if id == "" or not Lore.learn(st, id):
		return
	add(st, "%s in %s: %s" % [SignalInfo.KIND_NAMES[sig["kind"]], info.name, Lore.text_of(id)])
	if main.hud != null:
		main.hud.tell("Also there: " + Lore.text_of(id))


## Charts finished and relics found, each told once; a found relic with its log.
func _watch_finds() -> void:
	var st := main.state
	if not (st.finds.has("pieces") or st.finds.has("relics")):
		return
	var charted := st.counters.get_or_add("charted", {}) as Dictionary
	var found := st.counters.get_or_add("found", {}) as Dictionary
	for r in Signals.relics(st):
		var k := str(r["index"])
		var where := _system_name(r["system"] as int)
		if r["found"] as bool:
			if found.has(k):
				continue
			found[k] = 1
			var text := "Found %s in %s" % [r["name"], where]
			for line: String in r["lines"] as Array[String]:
				text += "\n" + line
			for id in Lore.relic_more(r["index"] as int):
				if Lore.learn(st, id) and main.hud != null:
					main.hud.tell(Lore.text_of(id))
				text += "\n" + Lore.text_of(id)
			add(st, text, (st.finds["relics"] as Dictionary)[k] as float)
			if found.size() == Signals.RELICS.size():
				add(st, "All five old places found")
		elif r["charted"] as bool and not charted.has(k):
			charted[k] = 1
			add(st, "Chart finished: something old waits in %s" % where)


func _on_raid_result(result: Dictionary) -> void:
	if result.get("core_lost", false) == true:
		_raid_line("Your station was destroyed")
	elif result.get("win", false) == true:
		_raid_line("Fought off a raid on your station")
	else:
		_raid_line("Raiders hit your station")


func _raid_line(text: String) -> void:
	if not _begin():
		return
	var st := main.state
	for r in st.chronicle:
		if r["text"] == text and st.world_time - (r["t"] as float) < SAME_RAID_S:
			return
	add(st, text)
