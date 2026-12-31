class_name EconView
extends RefCounted
## The one view model of the economy for the station menu, the galaxy map overlay, the inspector page and (E9) the agent
## observation (docs/plan-economy.md, Decision 14; rule MP9: UI reads, it does not own). Nothing here changes the
## economy: it reads `EconSim` through `Market`/`state.sim.econ` and writes only the player's own knowledge record
## `GameState.price_seen` (`# per-player`).
##
## Knowledge filter (direction 3.3): the rows of a station are live only for an owner that is docked there or has a seat
## in its system; otherwise the last seen values with their age from `price_seen[station_id] = {"t", "rows", "makes",
## "needs"}`; an unvisited system or an unseen station returns nothing. `price_seen` is written when the owner docks
## (`dock`), when he enters or leaves a system (`note_system`, called from the `system_entered`/`system_left` signals),
## whenever a live view is read, and by the market report (`report`) for the trading stations around him and his home.
##
## Stage 1 (ANGENOMMEN): one record per world. Every owner id reads the local record (`state.visited`, `state.price_seen`)
## and a seat counts as "in the system of a station" when its ship is alive and the world's current system is that
## system; docs/plan-economy.md E4 (`EconLive.occupied`) and stage 3 replace `_seat_system` and `_record_of`, nothing else.
## Economy off: every query returns the empty answer and writes nothing.

const GROUP_ORE := "ore"
const GROUP_REFINED := "refined"
const GROUP_PARTS := "parts"
const GROUP_SUPPLIES := "supplies"
const GROUP_MUNITIONS := "munitions"
## Overlay order of the item groups (also the order of the parallel strokes on a lane).
const GROUP_ORDER: Array[String] = [GROUP_ORE, GROUP_REFINED, GROUP_PARTS, GROUP_SUPPLIES, GROUP_MUNITIONS]
const GROUP_NAME := {GROUP_ORE: "Ore", GROUP_REFINED: "Metals and crystal", GROUP_PARTS: "Parts and electronics",
	GROUP_SUPPLIES: "Supplies", GROUP_MUNITIONS: "Munitions"}
const GROUP_COLOUR := {GROUP_ORE: Color(0.85, 0.65, 0.35), GROUP_REFINED: Color(0.45, 0.8, 1.0),
	GROUP_PARTS: Color(0.8, 0.6, 1.0), GROUP_SUPPLIES: Color(0.5, 0.95, 0.55), GROUP_MUNITIONS: Color(1.0, 0.85, 0.3)}
const GROUP_OF := {Economy.IRON_ORE: GROUP_ORE, Economy.CRYSTAL_ORE: GROUP_ORE, Economy.TITANIUM_ORE: GROUP_ORE,
	Economy.IRIDIUM_ORE: GROUP_ORE, Economy.STEEL: GROUP_REFINED, Economy.CRYSTAL: GROUP_REFINED,
	Economy.TITANIUM: GROUP_REFINED, Economy.IRIDIUM: GROUP_REFINED, Economy.ALLOY: GROUP_REFINED,
	Economy.PARTS: GROUP_PARTS, Economy.ELECTRONICS: GROUP_PARTS, Economy.SUPPLIES: GROUP_SUPPLIES,
	Economy.MUNITIONS: GROUP_MUNITIONS}
## Row states of a station item.
const STATE_OK := "ok"
const STATE_SHORT := "short"
const STATE_FULL := "full"
## Most shipments listed per direction in the Economy tab.
const SHIPMENT_ROWS := 6
const SORT_KEYS: Array[String] = ["short", "name", "pi"]

var state: GameState
## The seat list of the running world (null in a bare test: `fixed_seats` stands in).
var seats: Seats
## Test seam: [{"owner": String, "system": int, "docked_at": String}] used while `seats` is null.
var fixed_seats: Array[Dictionary] = []
## owner id -> station id he is docked at, set by `dock` (a menu that is open is a docked owner), cleared by `undock`.
var _docked: Dictionary = {}


func _init(gs: GameState = null, s: Seats = null) -> void:
	state = gs
	seats = s


## The view of `main`'s world (the seat list is the one of its Seats node).
static func of(main: Main) -> EconView:
	if main == null:
		return EconView.new()
	return EconView.new(main.state, Seats.of(main))


# --- switches and ids ----------------------------------------------------------------------------------------

## True while the economy runs (Tuning `econ_enabled` and a built `EconSim`).
func enabled() -> bool:
	return Market.econ_of(state) != null


func econ() -> EconSim:
	return Market.econ_of(state)


## Cache key for UI overlays: changes with the economy tick, the sim time and the visit count.
func cache_key() -> String:
	var e := Market.econ_of(state)
	if e == null:
		return ""
	return "%d|%d|%d" % [e.tick_no, state.visited.size(), roundi(e.t)]


static func group_of(item: String) -> String:
	return GROUP_OF.get(item, "") as String


## Stroke width (px) of a lane carrying `units_h` units per game hour: grows with the flow, bounded.
static func route_width(units_h: float) -> float:
	return 1.5 + minf(6.0, sqrt(maxf(units_h, 0.0)) * 0.5)


# --- seats and notifications ---------------------------------------------------------------------------------

## One row per live seat: {"owner", "system", "docked_at"}.
func seat_rows() -> Array[Dictionary]:
	if seats == null:
		return fixed_seats
	var out: Array[Dictionary] = []
	for s in seats.all():
		if s.ship == null or not is_instance_valid(s.ship) or not s.ship.alive:
			continue
		out.append({"owner": s.owner_id, "system": _seat_system(s), "docked_at": s.docked_at})
	return out


## System a seat is in. Stage 1: all seats share the world's current system.
func _seat_system(_seat: PlayerSession) -> int:
	return state.current_system if state != null else -1


## Whether `owner_id` hears about `event` (an `EconSim.step` loss or pickup entry, or a shipment entry): he is a member of
## the event's base (`Bases`), or one of his seats is in the event's system ("sid", else an integer "system"). Never
## global (E4 raises the alerts through this).
func notify_for(owner_id: String, event: Dictionary) -> bool:
	var base_id := str(event.get("base_id", ""))
	if base_id == "":
		var e := econ()
		base_id = e.notify_audience(event) if e != null else ""
	if base_id != "" and Bases.may_edit(owner_id, base_id):
		return true
	var sys := _event_system(event)
	if sys < 0:
		return false
	for r in seat_rows():
		if (r["owner"] as String) == owner_id and (r["system"] as int) == sys:
			return true
	return false


static func _event_system(event: Dictionary) -> int:
	var v: Variant = event.get("sid", event.get("system", -1))
	return v as int if v is int else -1


# --- knowledge -----------------------------------------------------------------------------------------------

func knows_system(_owner_id: String, sys: int) -> bool:
	return state != null and state.visited.has(sys)


## True when the owner sees the station's live values: docked there, or a seat of his in its system.
func is_here(owner_id: String, station_id: String) -> bool:
	if _docked.get(owner_id, "") == station_id:
		return true
	var sys := Trade.system_of(station_id)
	for r in seat_rows():
		if (r["owner"] as String) != owner_id:
			continue
		if (r["docked_at"] as String) == station_id or (r["system"] as int) == sys:
			return true
	return false


func _record_of(_owner_id: String) -> Dictionary:
	return state.price_seen


func _empty(station_id: String) -> Dictionary:
	return {"id": station_id, "known": false, "live": false, "t": 0.0, "age_s": 0.0, "rows": [] as Array[Dictionary],
		"makes": [] as Array[String], "needs": [] as Array[String], "short": [] as Array[String]}


## The knowledge-filtered view of a station: {"id", "known", "live", "t" (world time of the values), "age_s", "rows":
## [{"item", "buy", "sell", "ask", "bid", "stock", "target", "room", "state"}], "makes", "needs", "short"} (item ids). Live values are written to
## `price_seen`; a station the owner is not at returns its stored record, or the empty answer when there is none.
func station(owner_id: String, station_id: String) -> Dictionary:
	if not enabled():
		return _empty(station_id)
	if is_here(owner_id, station_id):
		return _live(owner_id, station_id)
	var rec := _record_of(owner_id).get(station_id, {}) as Dictionary
	if rec.is_empty():
		return _empty(station_id)
	return _from_record(station_id, rec)


## The owner docks at `station_id`: records and returns the live view (the empty answer for a station without a site).
func dock(owner_id: String, station_id: String) -> Dictionary:
	if not enabled():
		return _empty(station_id)
	_docked[owner_id] = station_id
	return _live(owner_id, station_id)


func undock(owner_id: String) -> void:
	_docked.erase(owner_id)


## The owner is in (or just left) system `sys`: records every site station there. Returns how many were written.
func note_system(owner_id: String, sys: int) -> int:
	if not enabled() or sys < 0 or sys >= state.galaxy.systems.size():
		return 0
	var n := 0
	for e in SystemContent.describe(state.galaxy.get_system(sys), state.galaxy).stations:
		if Market.site_of(state, e) == null:
			continue
		var v := _live(owner_id, e["id"] as String)
		if not (v["rows"] as Array[Dictionary]).is_empty():
			n += 1
	return n


## The market report brings the values of a station he is not at (src/trade/market_report.gd): stored like a visit, with
## the time they were true. `priced` are rows the report already has from `price_rows`, so this call only stores them.
func report(owner_id: String, station_id: String, priced: Array[Dictionary] = []) -> void:
	if enabled():
		_live(owner_id, station_id, priced)


## Appends up to `limit` further price rows of the station to `rows`; true when all it trades is priced. The report
## prices a station over several calls with this and hands the rows to `report`.
func price_rows(station_id: String, rows: Array[Dictionary], limit: int) -> bool:
	var entry := Trade.entry_of(state, station_id)
	var site := Market.site_of(state, entry)
	if not enabled() or entry.is_empty() or site == null:
		return true
	var info := state.galaxy.get_system(Trade.system_of(station_id))
	var short := econ().short_items(site.sid)
	var trades := Market.trades(entry, state)
	for i in range(rows.size(), mini(rows.size() + limit, trades.size())):
		rows.append(_price_row(entry, info, site, short, trades[i]))
	return rows.size() >= trades.size()


func _price_row(entry: Dictionary, info: SystemInfo, site: EconSiteDef, short: PackedStringArray, it: String) -> Dictionary:
	var stock := Market.stock(state, entry, it)
	var target := (site.targets[it] as float) if site.targets.has(it) else Market.target_stock(entry, it)
	var st := STATE_OK
	if short.has(it):
		st = STATE_SHORT
	elif site.caps.has(it) and stock >= (site.caps[it] as float):
		st = STATE_FULL
	# "ask" and "bid" are the unrounded prices of the first unit, "buy" and "sell" what is shown and charged for one: a
	# load is worked out from the first pair (`PriceBook.sale_total`), else a cheap good's rounding is its whole margin.
	var mid := Market.mid_price(state, entry, info, it)
	var ask := Market._buy_f(state, entry, mid, it)
	var bid := Market._sell_f(state, entry, mid, it)
	# "room": what a hub takes off the player's hands before its price moves (`Market.export_room`).
	return {"item": it, "buy": maxi(1, ceili(ask)), "sell": maxi(0, floori(bid)), "ask": ask, "bid": bid, "stock": stock,
		"target": target, "room": Market.export_room(state, entry, it), "state": st}


## Age in seconds of the stored values of a station, -1 when nothing is stored.
func age_of(owner_id: String, station_id: String) -> float:
	var rec := _record_of(owner_id).get(station_id, {}) as Dictionary
	if rec.is_empty():
		return -1.0
	return maxf(state.world_time - (rec["t"] as float), 0.0)


func _live(owner_id: String, station_id: String, priced: Array[Dictionary] = []) -> Dictionary:
	var entry := Trade.entry_of(state, station_id)
	var site := Market.site_of(state, entry)
	if entry.is_empty() or site == null:
		return _empty(station_id)
	var e := econ()
	var info := state.galaxy.get_system(Trade.system_of(station_id))
	var short := e.short_items(site.sid)
	var ready := {}
	for row in priced:
		ready[row["item"]] = row
	var rows: Array[Dictionary] = []
	for it in Market.trades(entry, state):
		rows.append(ready[it] as Dictionary if ready.has(it) else _price_row(entry, info, site, short, it))
	var makes: Array[String] = []
	var needs: Array[String] = []
	var makes_h := {}
	var needs_h := {}
	for it in Economy.ITEMS:
		if site.made_rate(it) > 0.0:
			makes.append(it)
			makes_h[it] = site.made_rate(it)
		if site.eaten_rate(it) > 0.0:
			needs.append(it)
			needs_h[it] = site.eaten_rate(it)
	var shorts: Array[String] = []
	for it in short:
		shorts.append(it)
	var t := state.world_time
	_record_of(owner_id)[station_id] = {"t": t, "rows": rows.duplicate(true), "makes": makes.duplicate(), "needs": needs.duplicate()}
	return {"id": station_id, "known": true, "live": true, "t": t, "age_s": 0.0, "rows": rows, "makes": makes, "needs": needs,
		"makes_h": makes_h, "needs_h": needs_h, "short": shorts}


func _from_record(station_id: String, rec: Dictionary) -> Dictionary:
	var rows: Array[Dictionary] = []
	var shorts: Array[String] = []
	for r: Variant in rec.get("rows", []) as Array:
		var d := r as Dictionary
		var row := {"item": str(d["item"]), "buy": int(d["buy"] as float), "sell": int(d["sell"] as float),
			"stock": d["stock"] as float, "target": d["target"] as float, "state": str(d["state"])}
		# A record of an older save has the rounded prices only.
		row["ask"] = d.get("ask", d["buy"]) as float
		row["bid"] = d.get("bid", d["sell"]) as float
		row["room"] = d.get("room", 0.0) as float
		rows.append(row)
		if (row["state"] as String) == STATE_SHORT:
			shorts.append(row["item"] as String)
	var t := rec["t"] as float
	return {"id": station_id, "known": true, "live": false, "t": t, "age_s": maxf(state.world_time - t, 0.0), "rows": rows,
		"makes": _strings(rec.get("makes", [])), "needs": _strings(rec.get("needs", [])), "short": shorts}


static func _strings(v: Variant) -> Array[String]:
	var out: Array[String] = []
	for x: Variant in v as Array:
		out.append(str(x))
	return out


## "just now", "12 min ago", "3 h ago" for an age in seconds.
static func age_text(age_s: float) -> String:
	if age_s < 60.0:
		return "just now"
	if age_s < 3600.0:
		return "%d min ago" % floori(age_s / 60.0)
	return "%d h ago" % floori(age_s / 3600.0)


# --- the Economy tab (live only) -----------------------------------------------------------------------------

## What the Economy tab shows for the station's site, only while the owner is there: {} otherwise.
## {"lines": [{"item", "rate_h", "inputs": {item: units per output}, "blocked": bool}], "inbound"/"outbound": [{"item", "units",
## "eta_s", "from", "to"}] (at most `SHIPMENT_ROWS`, soonest first), "inbound_more"/"outbound_more": int,
## "short": [{"item", "stock", "target"}], "pi": production index 0..1, "crew_h": float}.
func site_detail(owner_id: String, station_id: String) -> Dictionary:
	if not enabled() or not is_here(owner_id, station_id):
		return {}
	var entry := Trade.entry_of(state, station_id)
	var site := Market.site_of(state, entry)
	if site == null:
		return {}
	var e := econ()
	var lines: Array[Dictionary] = []
	for l in site.lines:
		var it := l["item"] as String
		lines.append({"item": it, "rate_h": l["rate_h"] as float, "inputs": (l["in"] as Dictionary).duplicate(),
			"blocked": e.is_blocked(site.sid, it)})
	var inb: Array[Dictionary] = []
	var outb: Array[Dictionary] = []
	for s in e.shipments:
		var row := {"item": s["item"] as String, "units": s["units"] as float, "eta_s": eta_s(s), "from": _sys_name(s["from_sid"] as int),
			"to": _sys_name(s["to_sid"] as int)}
		if (s["to_sid"] as int) == site.sid:
			inb.append(row)
		elif (s["from_sid"] as int) == site.sid:
			outb.append(row)
	inb.sort_custom(_eta_before)
	outb.sort_custom(_eta_before)
	var out := {"lines": lines, "inbound": inb.slice(0, SHIPMENT_ROWS), "outbound": outb.slice(0, SHIPMENT_ROWS),
		"inbound_more": maxi(inb.size() - SHIPMENT_ROWS, 0), "outbound_more": maxi(outb.size() - SHIPMENT_ROWS, 0),
		"short": [] as Array[Dictionary], "pi": e.production_index(site.sid), "crew_h": site.crew_h}
	for it in e.short_items(site.sid):
		(out["short"] as Array[Dictionary]).append({"item": it, "stock": e.stock(site.sid, it), "target": site.targets[it] as float})
	return out


static func _eta_before(a: Dictionary, b: Dictionary) -> bool:
	return (a["eta_s"] as float) < (b["eta_s"] as float)


func _sys_name(id: int) -> String:
	var s := state.galaxy.get_system(id)
	return s.name if s != null else "?"


## Seconds until shipment `s` (an `EconSim.shipments` entry) reaches its destination, walking the rest of its route with
## the same lane and dwell times as `EconSim.shipments_in`; 0 when it is docking.
func eta_s(s: Dictionary) -> float:
	var tu := Tuning.g()
	var route := s["route"] as Array[int]
	var k := s["hop"] as int
	var n := route.size() - 1
	var enter := s["enter"] as float
	var leave := s["leave"] as float
	while k < n:
		enter = leave + state.galaxy.distance_ly(route[k], route[k + 1]) * tu.econ_s_per_ly
		k += 1
		leave = enter + (tu.econ_dwell_s if k < n else 0.5 * tu.econ_dwell_s)
	return maxf(enter - state.world_time, 0.0)


# --- the galaxy overlay --------------------------------------------------------------------------------------

## Data of the Trade overlay for the lanes and systems the owner knows (lane rule of the map: one end visited, or both ends
## known): {"lanes": [{"a", "b", "groups": {group: units_h}, "units_h", "lost_h"}], "blocked": [{"a", "b"}] (lanes between
## two owners at war: blockaded for faction freight), "short": [{"sid", "items"}] (visited systems only), "lost_h": total
## units lost in the last game hour on shown lanes}. Empty with the economy off.
func overlay(_owner_id: String) -> Dictionary:
	var out := {"lanes": [] as Array[Dictionary], "blocked": [] as Array[Dictionary], "short": [] as Array[Dictionary], "lost_h": 0.0}
	if not enabled():
		return out
	var e := econ()
	var seen := {}
	for v in state.visited:
		seen[v] = true
	var known := {}
	for k in state.galaxy.known(state.visited):
		known[k] = true
	var by_lane := {}
	var lanes := out["lanes"] as Array[Dictionary]
	for f in e.flows():
		var a := f["a"] as int
		var b := f["b"] as int
		if not _lane_shown(a, b, seen, known):
			continue
		var key := a * 100000 + b
		var lane := by_lane.get(key, {}) as Dictionary
		if lane.is_empty():
			lane = {"a": a, "b": b, "groups": {}, "units_h": 0.0, "lost_h": 0.0}
			by_lane[key] = lane
			lanes.append(lane)
		var g := group_of(f["item"] as String)
		var groups := lane["groups"] as Dictionary
		groups[g] = (groups.get(g, 0.0) as float) + (f["units_h"] as float)
		lane["units_h"] = (lane["units_h"] as float) + (f["units_h"] as float)
		lane["lost_h"] = (lane["lost_h"] as float) + (f["lost_h"] as float)
		out["lost_h"] = (out["lost_h"] as float) + (f["lost_h"] as float)
	var sim := state.sim
	if sim != null and sim.galaxy != null:
		for l in state.galaxy.links:
			var a := l["a"] as int
			var b := l["b"] as int
			if _lane_shown(a, b, seen, known) and _at_war_owners(sim, a, b):
				(out["blocked"] as Array[Dictionary]).append({"a": a, "b": b})
	for sid: int in e.sites:
		if sid >= state.galaxy.systems.size() or not seen.has(sid):
			continue
		var items := e.short_items(sid)
		if not items.is_empty():
			var names: Array[String] = []
			for it in items:
				names.append(it)
			(out["short"] as Array[Dictionary]).append({"sid": sid, "items": names})
	return out


static func _lane_shown(a: int, b: int, seen: Dictionary, known: Dictionary) -> bool:
	return seen.has(a) or seen.has(b) or (known.has(a) and known.has(b))


static func _at_war_owners(sim: FactionSim, a: int, b: int) -> bool:
	var oa := sim.owner(a)
	var ob := sim.owner(b)
	if oa == "" or ob == "" or oa == ob or _raider(oa) or _raider(ob):
		return false
	return sim.at_war(oa, ob)


static func _raider(faction_id: String) -> bool:
	var d := Factions.get_def(faction_id)
	return d == null or d.sim_role == "raider" or d.hostile


# --- the inspector page (a privileged spectator: unfiltered) -------------------------------------------------

## One row per site: {"sid", "name", "kind", "owner", "short" (count), "short_items", "pi", "cells"} sorted by `sort_key`
## ("short": most short items first, then the emptiest stock; "name"; "pi": lowest production index first), reversed with
## `desc`.
func spectator_sites(sort_key := "short", desc := false) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var e := econ()
	if e == null:
		return out
	var ids: Array = e.sites.keys()
	ids.sort()
	for sid: int in ids:
		var d := e.sites[sid] as EconSiteDef
		var items := e.short_items(sid)
		var worst := 1.0
		for it in items:
			worst = minf(worst, e.stock(sid, it) / maxf(d.targets[it] as float, 1.0e-9))
		var pi := e.production_index(sid)
		var nm := _sys_name(sid) if sid < state.galaxy.systems.size() else "base %d" % sid
		var names := PackedStringArray()
		for it in items:
			names.append(Economy.item_name(it))
		out.append({"sid": sid, "name": nm, "kind": d.kind, "owner": d.owner, "short": items.size(), "short_items": names,
			"worst": worst, "pi": pi, "cells": PackedStringArray([nm, d.kind, d.owner if d.owner != "" else "-", str(items.size()),
				", ".join(names) if not names.is_empty() else "-", "%d%%" % roundi(pi * 100.0)])})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return _site_before(a, b, sort_key))
	if desc:
		out.reverse()
	return out


static func _site_before(a: Dictionary, b: Dictionary, key: String) -> bool:
	match key:
		"name":
			return (a["name"] as String) < (b["name"] as String)
		"pi":
			if not is_equal_approx(a["pi"] as float, b["pi"] as float):
				return (a["pi"] as float) < (b["pi"] as float)
		_:
			if (a["short"] as int) != (b["short"] as int):
				return (a["short"] as int) > (b["short"] as int)
			if not is_equal_approx(a["worst"] as float, b["worst"] as float):
				return (a["worst"] as float) < (b["worst"] as float)
	return (a["sid"] as int) < (b["sid"] as int)


## One row per item of `Economy.ITEMS`: {"item", "made_h", "eaten_h" (nominal rates summed over all sites), "lost_h"
## (measured over the last game hour), "cells"}.
func spectator_items() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var e := econ()
	if e == null:
		return out
	var lost := {}
	for f in e.flows():
		lost[f["item"]] = (lost.get(f["item"], 0.0) as float) + (f["lost_h"] as float)
	for it in Economy.ITEMS:
		var made := 0.0
		var eaten := 0.0
		for sid: int in e.sites:
			var d := e.sites[sid] as EconSiteDef
			made += d.made_rate(it)
			eaten += d.eaten_rate(it)
		var l := lost.get(it, 0.0) as float
		out.append({"item": it, "made_h": made, "eaten_h": eaten, "lost_h": l,
			"cells": PackedStringArray([Economy.item_name(it), "%.0f" % made, "%.0f" % eaten, "%.1f" % l])})
	return out
