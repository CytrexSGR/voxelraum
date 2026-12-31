class_name EconSites
extends RefCounted
## Builds the economy's sites and their balance factors (docs/plan-economy.md, Decision 2). Pure and node-free: the
## galaxy, the owners and `data/world/econ/roles.json` in, `EconSiteDef`s and 13 factors out. Deterministic (seeded
## draws go through `Galaxy.mix`), no state besides the cached file data.

const ROLES_PATH := "res://data/world/econ/roles.json"
const SALT_WORKS := 0xEC02
const SALT_SHARE := 0xEC03
const METALS: Array[String] = [Economy.STEEL, Economy.CRYSTAL, Economy.TITANIUM, Economy.IRIDIUM]
## Tier-2 goods: the two-producer rule and the export rows are over these.
const TIER2: Array[String] = [Economy.PARTS, Economy.ALLOY, Economy.ELECTRONICS, Economy.SUPPLIES, Economy.MUNITIONS]
## The works goods `econ_place_v2` places at the hubs (supplies have their farms), and the role token that doubles a hub's line of one.
const PLACED: Array[String] = [Economy.ALLOY, Economy.ELECTRONICS, Economy.MUNITIONS]
const ROLE_OF := {Economy.ALLOY: "alloy", Economy.ELECTRONICS: "electronics"}
const PLACE_ROUNDS := 4
## Balance bounds of plan-economy Decision 2, as moved at S13 (docs/decisions.md 2026-12-14 S13 switch-on branch): supply over demand of every item
## in BAND_LO..BAND_HI (was 1.10-1.20; the shipped margin is 1.25, the measured stability lever) and no balance factor above F_TARGET (was 3;
## the largest f on seeds 1-32 is kristallerz 3.744 on seed 21, so the next 0.25 step is 3.75). `econ_f_max` (5.0) stays the hard data-error bound.
const BAND_LO := 1.15
const BAND_HI := 1.30
const F_TARGET := 3.75
## The quantised line rates put S/D up to 1e-3 off the margin, and the old margin 1.15 is the lower edge of the band: the check allows that much.
const BAND_EPS := 1.0e-3
## Balance order, top tier first (Decision 2 step 2): every item's demand is final when it is processed.
const ORDER: Array[String] = [Economy.SUPPLIES, Economy.ALLOY, Economy.ELECTRONICS, Economy.MUNITIONS, Economy.PARTS,
	Economy.STEEL, Economy.CRYSTAL, Economy.TITANIUM, Economy.IRIDIUM, Economy.IRON_ORE, Economy.CRYSTAL_ORE,
	Economy.TITANIUM_ORE, Economy.IRIDIUM_ORE]

## Parsed `roles.json` (constant file data, the same for every world): a read-only cache, never handed out (`roles()`
## returns a copy), holds no world state.
static var _roles: Dictionary = {}


## A factor as the double nearest to its 6-decimal text: it survives a JSON round trip bit for bit, so a saved `f`
## rebuilds exactly the lines of the world it was frozen in.
static func canonical(v: float) -> float:
	return ("%.6f" % v).to_float()


## The roles table (raw rates, crews, eats), loaded once. {} when the file is missing or broken.
static func roles() -> Dictionary:
	return _table().duplicate(true)


static func _table() -> Dictionary:
	if _roles.is_empty():
		var txt := FileAccess.get_file_as_string(ROLES_PATH)
		var v: Variant = JSON.parse_string(txt)
		if v is Dictionary:
			_roles = v as Dictionary
	return _roles


static func _r(group: String, key: String) -> float:
	return ((_table().get(group, {}) as Dictionary).get(key, 0.0)) as float


## Station layout per system id: {"post", "yard", "outpost", "wreck", "belt"} counts, from the founder layout of
## `SystemContent.describe` (stations and wrecks do not change with the owner). Not saved; EconSim keeps it.
static func layouts(galaxy: Galaxy) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for info in galaxy.systems:
		var l := {"post": 0, "yard": 0, "outpost": 0, "wreck": 0, "belt": info.type == SystemInfo.Type.MINING_BELT}
		if info.type != SystemInfo.Type.HOME:
			for s in SystemContent.describe(info, galaxy).stations:
				match s["kind"] as int:
					NpcStation.Kind.TRADE_POST:
						l["post"] = (l["post"] as int) + 1
					NpcStation.Kind.SHIPYARD:
						l["yard"] = (l["yard"] as int) + 1
					NpcStation.Kind.OUTPOST:
						l["outpost"] = (l["outpost"] as int) + 1
					NpcStation.Kind.WRECK:
						if not Salvage.is_hulk(s):   # an old hulk is his to find, no faction lives off it
							l["wreck"] = (l["wreck"] as int) + 1
		out.append(l)
	return out


static func _has_role(owner_id: String, token: String) -> bool:
	var d := Factions.get_def(owner_id) if owner_id != "" else null
	return d != null and d.econ_roles.has(token)


static func _line(def: EconSiteDef, item: String, raw: float, grp: String, role: String) -> void:
	var rc := Economy.recipe(item)
	var inputs := {}
	if not rc.is_empty():
		var per := (rc["out"] as Dictionary)[item] as float
		for k: String in rc["in"] as Dictionary:
			inputs[k] = ((rc["in"] as Dictionary)[k] as float) / per
	def.lines.append({"item": item, "rate_h": raw, "raw_h": raw, "in": inputs, "grp": grp, "role": role})


## The sites with raw rates (balance factor 1), sorted by system id.
## `base` is the knob-free pass `_regional_pick` measures its deficits on.
## `forced` (with `use_forced`) is the hub placement of `econ_place_v2` to build with instead of `_place_pick` (`_place_pick` measures its own candidates this way).
## `regional_memo` (the caller's `EconSim` keeps it) is `_regional_pick`'s per-site memo; the default `{}` is a throwaway one.
static func _raw_sites(galaxy: Galaxy, owners: Dictionary, lay: Array[Dictionary], only: Array[int] = [], base := false, forced: Dictionary = {}, use_forced := false, regional_memo: Dictionary = {}) -> Array[EconSiteDef]:
	var out: Array[EconSiteDef] = []
	var tu := Tuning.g()
	var k_hubs := tu.econ_supplies_hubs and not base
	var k_dem := 1.0 if base else tu.econ_demand_mult
	var k_exp := 1.0 if base else tu.econ_export_mult
	var regional := {}
	var place := tu.econ_place_v2 and not base
	var placed := {}
	if place:
		placed = forced if use_forced else _place_pick(galaxy, lay)
	elif tu.econ_regional_works and not base:
		regional = _regional_pick(galaxy, lay, regional_memo)
	# ES1: the specialist factor is the knob (default 2.0 = what `roles.json` said); 1.0 keeps who makes what and drops the x2 capacity.
	var mult := tu.econ_specialist_mult
	for info in galaxy.systems:
		if not only.is_empty() and not only.has(info.id):
			continue
		var l := lay[info.id]
		var n_post := l["post"] as int
		var n_yard := l["yard"] as int
		var n_st := n_post + n_yard + (l["outpost"] as int)
		var belt := l["belt"] as bool
		if n_st == 0 and not belt:
			continue
		var own := str(owners.get(info.id, info.faction))
		var d := EconSiteDef.new()
		d.sid = info.id
		d.owner = own
		d.stations = n_st
		d.slots = n_st
		var hub := info.type == SystemInfo.Type.TRADE_HUB
		var core := info.type == SystemInfo.Type.FACTION_CORE
		d.kind = "mine" if belt else ("hub" if hub else ("core" if core else "post"))
		if belt:
			var ores := SystemContent.ores_for_ring(info.ring)
			var ids: Array = ores.keys()
			ids.sort()
			for b: Variant in ids:
				var item := Economy.ORE_ITEM[b] as String
				_line(d, item, _r("mine", "per_fraction") * _r("ore_weight", item) * (ores[b] as float), own, "mine")
			d.crew_h += _r("mine", "crew")
		if hub or (belt and n_post > 0):
			var share := (_table().get("refinery", {}) as Dictionary).get("share", {}) as Dictionary
			var any := false
			for i in METALS.size():
				var sh := (share.get(METALS[i], 1.0)) as float
				if sh >= 1.0 or float(Galaxy.mix(info.seed, SALT_SHARE + i) % 1000) / 1000.0 < sh:
					_line(d, METALS[i], _r("refinery", "raw"), own, "refinery")
					any = true
			if any:
				d.crew_h += _r("refinery", "crew")
		if hub or core:
			_line(d, Economy.PARTS, _r("assembly", "raw"), own, "assembly")
			d.crew_h += _r("assembly", "crew")
		var works := false
		if core:
			for g in Economy.NEW_GOODS:
				var spec := (g == Economy.ALLOY and _has_role(own, "alloy")) or (g == Economy.ELECTRONICS and _has_role(own, "electronics")) \
						or (g == Economy.MUNITIONS and _has_role(own, "munitions"))
				_line(d, g, _r("works", "raw") * (mult if spec else 1.0), own, "works")
			works = true
		elif hub and place:
			# econ_place_v2: the hub's works lines follow the generated galaxy (`placement`: founders only), not its current owner or
			# `galaxy.systems[].faction` (the faction sim writes that at run time), so a flip moves no line.
			for g: String in placed.get(info.id, []) as Array:
				var spec2 := ROLE_OF.has(g) and _has_role(info.founder, ROLE_OF[g] as String)
				_line(d, g, _r("works", "raw") * (mult if spec2 else 1.0), own, "works")
				works = true
		elif hub:
			if own == "":
				var g := Economy.NEW_GOODS[Galaxy.mix(info.seed, SALT_WORKS) % Economy.NEW_GOODS.size()]
				_line(d, g, _r("works", "raw"), own, "works")
				works = true
			else:
				var spec: Array[String] = [Economy.ALLOY, Economy.ELECTRONICS]
				for g: String in spec:
					if _has_role(own, "alloy" if g == Economy.ALLOY else "electronics"):
						_line(d, g, _r("works", "raw") * mult, own, "works")
						works = true
				if not works and regional.has(info.id):
					_line(d, regional[info.id] as String, _r("works", "raw"), own, "works")
					works = true
		if works:
			d.crew_h += _r("works", "crew")
		if core:
			_line(d, Economy.SUPPLIES, _r("farm", "raw"), own, "farm")
		elif hub and k_hubs:
			_line(d, Economy.SUPPLIES, _r("hub_farm", "raw"), own, "farm")
		if info.gallery and info.type != SystemInfo.Type.PIRATE_NEST:
			if _has_role("lumen", "gallery_supplies"):
				_line(d, Economy.SUPPLIES, _r("farm", "raw") * _r("gallery", "supplies_mult"), "lumen", "gallery")
			if _has_role("lumen", "gallery_electronics"):
				_line(d, Economy.ELECTRONICS, _r("gallery", "electronics_raw"), "lumen", "gallery")
		var wrecks := l["wreck"] as int
		if wrecks > 0 and _has_role(own, "salvage"):
			for item: String in (_table().get("salvage", {}) as Dictionary):
				_line(d, item, _r("salvage", item) * float(wrecks), own, "salvage")
		if n_st > 0:
			d.eats[Economy.SUPPLIES] = _r("habitat", "supplies") * float(n_st)
		if n_yard > 0:
			var ym := 2.0 if (core and _has_role(own, "yard_x2")) else 1.0
			for item: String in (_table().get("yard", {}) as Dictionary):
				d.eats[item] = (d.eats.get(item, 0.0) as float) + _r("yard", item) * float(n_yard) * ym
		if hub and n_post > 0:
			for item in TIER2:
				d.export[item] = _r("export", "rate") * k_exp
		if k_dem != 1.0:
			d.crew_h *= k_dem
			for item: String in d.eats:
				d.eats[item] = (d.eats[item] as float) * k_dem
		out.append(d)
	return out


## Per owned-hub-capable system id, the works item `econ_regional_works` gives it: the `Economy.NEW_GOODS` item with the
## largest deficit (need: eats and line inputs at raw rates; minus raw output) over the sites within `econ_route_hops` lanes
## (the hub itself included), ties by item order. Measured on the knob-free founder layout (no owners), so it depends on
## the galaxy only and a flip never moves another hub's line. Systems that are no hub are not in the result.
static func _regional_pick(galaxy: Galaxy, lay: Array[Dictionary], memo: Dictionary = {}) -> Dictionary:
	# X7: the pass is a sum over per-system terms, and a system's term depends on its faction (the roles of its owner) and the specialist
	# multiplier only. `memo` keeps the terms per system, the lane adjacency and each hub's reach; a flip then re-measures the flipped
	# systems instead of the whole galaxy. The terms are exactly the ones the full pass gives (`_raw_sites` builds every system alone).
	var n := galaxy.systems.size()
	var tu := Tuning.g()
	var mult := tu.econ_specialist_mult
	var hops := tu.econ_route_hops
	var seen: Variant = memo.get("mult")
	if seen == null or (seen as float) != mult:
		memo.clear()
		memo["mult"] = mult
	if not memo.has("site"):
		memo["site"] = {}
	var terms := memo["site"] as Dictionary
	var goods := Economy.NEW_GOODS
	var missing: Array[int] = []
	for info in galaxy.systems:
		var e: Variant = terms.get(info.id)
		if e == null or (e as Array)[0] != info.faction:
			missing.append(info.id)
	if not missing.is_empty():
		# Many systems at once (the first call, a loaded run): one pass over all of them beats `only.has` per system.
		var only: Array[int] = []
		if missing.size() * 4 <= n:
			only = missing
		var raw := _raw_sites(galaxy, {}, lay, only, true)
		var by := {}
		for d in raw:
			by[d.sid] = d
		for sid in missing:
			var v := PackedFloat64Array()
			v.resize(goods.size())
			var d := by.get(sid) as EconSiteDef
			if d != null:
				for gi in goods.size():
					v[gi] = 0.0 - (d.made_rate(goods[gi]) - d.eaten_rate(goods[gi]))
			terms[sid] = [galaxy.systems[sid].faction, v]
	var net := {}
	for gi in goods.size():
		var a: Array[float] = []
		a.resize(n)
		a.fill(0.0)
		for info in galaxy.systems:
			a[info.id] = ((terms[info.id] as Array)[1] as PackedFloat64Array)[gi]
		net[goods[gi]] = a
	if not memo.has("adj"):
		var adj: Array = []
		for i in n:
			adj.append([] as Array[int])
		for l in galaxy.links:
			(adj[l["a"] as int] as Array[int]).append(l["b"] as int)
			(adj[l["b"] as int] as Array[int]).append(l["a"] as int)
		memo["adj"] = adj
	var adj_m := memo["adj"] as Array
	if memo.get("reach_hops") != hops or not memo.has("reach"):
		memo["reach_hops"] = hops
		memo["reach"] = {}
	var reach := memo["reach"] as Dictionary
	var out := {}
	for info in galaxy.systems:
		if info.type != SystemInfo.Type.TRADE_HUB:
			continue
		if not reach.has(info.id):
			var dist := {info.id: 0}
			var q: Array[int] = [info.id]
			var head := 0
			while head < q.size():
				var u := q[head]
				head += 1
				if (dist[u] as int) >= hops:
					continue
				for v in adj_m[u] as Array[int]:
					if not dist.has(v):
						dist[v] = (dist[u] as int) + 1
						q.append(v)
			reach[info.id] = q
		var queue := reach[info.id] as Array[int]
		var best := ""
		var best_gap := 0.0
		for g in goods:
			var gap := 0.0
			for sid: int in queue:
				gap += (net[g] as Array[float])[sid]
			if best == "" or gap > best_gap:
				best = g
				best_gap = gap
		out[info.id] = best
	return out


## {sid: founder} of the generated galaxy (`SystemInfo.founder` never changes in play): the owners the placement is measured on.
static func founder_owners(galaxy: Galaxy) -> Dictionary:
	var o := {}
	for info in galaxy.systems:
		o[info.id] = info.founder
	return o


## The placement of `econ_place_v2` to hand to `balance` and `build` (`EconSim` computes it once and keeps it): {} with the knob off.
## A pure function of the galaxy and the layout, so computing it again at any time gives the same hubs and lines.
static func placement(galaxy: Galaxy, lay: Array[Dictionary]) -> Dictionary:
	return _place_pick(galaxy, lay) if Tuning.g().econ_place_v2 else {}


## `econ_place_v2` (S7): per trade hub, the works items it makes (`PLACED` goods), from the generated galaxy alone: every read is of
## `SystemInfo.founder` (never `faction`, which the faction sim rewrites on a flip), so it is a pure function of the galaxy and a flip moves no line. A hub of a founder owner with the alloy or electronics role keeps that role's line. Every other hub gets one item:
## first the hubs that cover most consumer lines left without a producer (greedy, ties by system id), per good in `PLACED` order. A
## consumer line is a site with yards that eats the good; it is covered by a producer other than itself within `econ_route_hops`
## lanes, on the breadth-first tree rooted at the consumer (as `EconRoutes`), when no pirate system lies on the path after the
## producer (a pirate-held system blocks every faction's shipments; builder wars do not exist at the founder state). Then the
## hubs left take the good with the lowest raw supply over demand, in system id order. Result {hub sid: Array[String]}.
## A producer counts only with a surplus after the balance pass (`EconSim` ships `made - eaten`): a producer that eats more of the good than
## it makes at the scaled rates (a yard hub with a small line, a gallery) is excluded and the placement runs again, at most `PLACE_ROUNDS` times.
static func _place_pick(galaxy: Galaxy, lay: Array[Dictionary]) -> Dictionary:
	var excluded := {}
	var placed := {}
	var founders := founder_owners(galaxy)
	for _round in PLACE_ROUNDS:
		placed = _place_greedy(galaxy, lay, excluded)
		var sites := _raw_sites(galaxy, founders, lay, [], false, placed, true)
		var f := _balance_of(sites)
		for d in sites:
			for l in d.lines:
				var i := Economy.ITEMS.find(l["item"] as String)
				l["rate_h"] = (l["raw_h"] as float) * (f[i] if i >= 0 else 0.0)
		var changed := false
		for g in PLACED:
			for d in sites:
				if d.made_rate(g) > 0.0 and d.surplus_rate(g) <= 1.0e-9 and not (excluded.get(g, {}) as Dictionary).has(d.sid):
					if not excluded.has(g):
						excluded[g] = {}
					(excluded[g] as Dictionary)[d.sid] = true
					changed = true
		if not changed:
			break
	return placed


static func _place_greedy(galaxy: Galaxy, lay: Array[Dictionary], excluded: Dictionary) -> Dictionary:
	var raw := _raw_sites(galaxy, founder_owners(galaxy), lay, [], true)
	var n := galaxy.systems.size()
	var hops := Tuning.g().econ_route_hops
	var by_sid := {}
	var out := {}
	var free: Array[int] = []
	var producers := {}
	var supply := {}
	var demand := {}
	for g in PLACED:
		producers[g] = [] as Array[int]
		supply[g] = 0.0
		demand[g] = 0.0
	for d in raw:
		by_sid[d.sid] = d
		for g in PLACED:
			demand[g] = (demand[g] as float) + d.eaten_rate(g)
		var roles: Array[String] = []
		if d.kind == "hub":
			var fo := galaxy.systems[d.sid].founder
			for g in PLACED:
				if ROLE_OF.has(g) and _has_role(fo, ROLE_OF[g] as String):
					roles.append(g)
			if roles.is_empty():
				free.append(d.sid)
				continue
			out[d.sid] = roles
		for l in d.lines:
			var g := l["item"] as String
			if PLACED.has(g) and (l["role"] as String) in ["works", "gallery"] and (d.kind != "hub" or roles.has(g) or l["role"] == "gallery"):
				supply[g] = (supply[g] as float) + (l["raw_h"] as float)
				if not (producers[g] as Array[int]).has(d.sid) and not (excluded.get(g, {}) as Dictionary).has(d.sid):
					(producers[g] as Array[int]).append(d.sid)
	var pirate := {}
	for info in galaxy.systems:
		if info.founder == "pirates":
			pirate[info.id] = true
	var adj: Array = []
	for i in n:
		adj.append([] as Array[int])
	for l in galaxy.links:
		(adj[l["a"] as int] as Array[int]).append(l["b"] as int)
		(adj[l["b"] as int] as Array[int]).append(l["a"] as int)
	for i in n:
		(adj[i] as Array[int]).sort()
	# open[c][p] = 1: a producer at p reaches the consumer at c within hops over a path without a pirate system after p.
	var open := {}
	for d in raw:
		var eats := false
		for g in PLACED:
			eats = eats or d.eaten_rate(g) > 0.0
		if not eats:
			continue
		var dist := PackedInt32Array()
		var parent := PackedInt32Array()
		var ok := PackedByteArray()
		dist.resize(n)
		dist.fill(-1)
		parent.resize(n)
		ok.resize(n)
		dist[d.sid] = 0
		parent[d.sid] = -1
		ok[d.sid] = 0
		var queue: Array[int] = [d.sid]
		var head := 0
		while head < queue.size():
			var u := queue[head]
			head += 1
			if dist[u] >= hops:
				continue
			for v in adj[u] as Array[int]:
				if dist[v] < 0:
					dist[v] = dist[u] + 1
					parent[v] = u
					# the path from v ends ... parent, c: it is open when every system after v is free of pirates
					ok[v] = 1 if (ok[u] == 1 or u == d.sid) and not (pirate.has(u)) else 0
					queue.append(v)
		# the consumer's own system counts too: a pirate-held consumer system blocks all
		if pirate.has(d.sid):
			ok.fill(0)
		open[d.sid] = ok
	var free_left: Array[int] = free.duplicate()
	var hubs: Array[int] = []
	for d in raw:
		if d.kind == "hub":
			hubs.append(d.sid)
	for g in PLACED:
		var cons: Array[int] = []
		for d in raw:
			if d.eaten_rate(g) > 0.0 and open.has(d.sid):
				cons.append(d.sid)
		while true:
			var unc: Array[int] = []
			for c in cons:
				var covered := false
				for p in producers[g] as Array[int]:
					if p == c or (open[c] as PackedByteArray)[p] == 1:
						covered = true
						break
				if not covered:
					unc.append(c)
			if unc.is_empty():
				break
			# The hub that covers most of them (itself included: a hub with a line of its own that outweighs its yards covers itself);
			# an unused hub wins a tie, then the lower id. A hub may take a second good when no other hub reaches a consumer.
			var best := -1
			var best_n := 0
			for h in hubs:
				if (excluded.get(g, {}) as Dictionary).has(h) or (out.has(h) and (out[h] as Array).has(g)):
					continue
				var cnt := 0
				for c in unc:
					if c == h or (open[c] as PackedByteArray)[h] == 1:
						cnt += 1
				if cnt > best_n or (cnt == best_n and cnt > 0 and out.has(best) and not out.has(h)):
					best = h
					best_n = cnt
			if best < 0:
				break
			if not out.has(best):
				out[best] = [] as Array[String]
			(out[best] as Array[String]).append(g)
			(producers[g] as Array[int]).append(best)
			supply[g] = (supply[g] as float) + _r("works", "raw")
			free_left.erase(best)
	for h in free_left:
		var pick := PLACED[0]
		var pick_ratio := INF
		for g in PLACED:
			var dm := demand[g] as float
			var ratio := (supply[g] as float) / dm if dm > 0.0 else INF
			if ratio < pick_ratio:
				pick = g
				pick_ratio = ratio
		out[h] = [pick] as Array[String]
		supply[pick] = (supply[pick] as float) + _r("works", "raw")
	return out


## The layout version (MP11): the digest of the knobs that change what a frozen `f` was computed for. `DEFAULT_LV` is the pre-L6 layout
## (hubs and works off, factors 1): since L6 the shipped defaults differ, so a save carries `lv` and a save without it (made
## before L5b/L6) is rebalanced on load (docs/decisions.md 2026-12-08 L6).
const DEFAULT_LV := "0,0,1.000,1.000"


static func layout_version() -> String:
	var tu := Tuning.g()
	var lv := "%d,%d,%.3f,%.3f" % [int(tu.econ_supplies_hubs), int(tu.econ_regional_works), tu.econ_demand_mult, tu.econ_export_mult]
	if tu.econ_place_v2:
		lv += ",p2"
	if not is_equal_approx(tu.econ_specialist_mult, 2.0):
		lv += ",m%.2f" % tu.econ_specialist_mult
	return lv


## The 13 balance factors f_i (`Economy.ITEMS` order) for the galaxy and owners (Decision 2 steps 1-3): per item, top
## tier first, f_i = econ_margin x D_i / S_i with D_i the fixed eats plus the inputs of the already scaled lines. No
## clamp: an f_i of 0 (no producer or no demand) or above `econ_f_max` is a data error that `balance_report` names.
## Canonical to 6 decimals (`canonical`).
## `placed` (from `placement`, optional) saves the placement pass when the caller keeps it; empty = computed here when the knob is on.
static func balance(galaxy: Galaxy, owners: Dictionary, lay: Array[Dictionary] = [], placed: Dictionary = {}) -> PackedFloat64Array:
	var layout := lay if not lay.is_empty() else layouts(galaxy)
	return _balance_of(_raw_sites(galaxy, owners, layout, [], false, placed, not placed.is_empty()))


static func _balance_of(raw: Array[EconSiteDef]) -> PackedFloat64Array:
	var margin := Tuning.g().econ_margin
	var demand := {}
	for d in raw:
		demand[Economy.SUPPLIES] = (demand.get(Economy.SUPPLIES, 0.0) as float) + d.crew_h
		for k: String in d.eats:
			demand[k] = (demand.get(k, 0.0) as float) + (d.eats[k] as float)
	var f := PackedFloat64Array()
	f.resize(Economy.ITEMS.size())
	for item in ORDER:
		var supply := 0.0
		for d in raw:
			for l in d.lines:
				if (l["item"] as String) == item:
					supply += l["raw_h"] as float
		var want := demand.get(item, 0.0) as float
		var fi := canonical(margin * want / supply) if supply > 0.0 else 0.0
		f[Economy.ITEMS.find(item)] = fi
		for d in raw:
			for l in d.lines:
				if (l["item"] as String) == item:
					for k: String in l["in"] as Dictionary:
						demand[k] = (demand.get(k, 0.0) as float) + (l["raw_h"] as float) * fi * ((l["in"] as Dictionary)[k] as float)
	return f


## The scaled sites for `f` (a saved or fresh `balance` result). Pure: the same inputs give the same sites.
## `placed` as in `balance`: `EconSim` hands in its cached placement, so a flip's incremental build does not place again.
static func build(galaxy: Galaxy, owners: Dictionary, f: PackedFloat64Array, lay: Array[Dictionary] = [], only: Array[int] = [], placed: Dictionary = {}, regional_memo: Dictionary = {}) -> Array[EconSiteDef]:
	var layout := lay if not lay.is_empty() else layouts(galaxy)
	var sites := _raw_sites(galaxy, owners, layout, only, false, placed, not placed.is_empty(), regional_memo)
	for d in sites:
		for l in d.lines:
			var i := Economy.ITEMS.find(l["item"] as String)
			l["rate_h"] = (l["raw_h"] as float) * (f[i] if i >= 0 and i < f.size() else 0.0)
		d.finish()
	return sites


## The `hostile` Callable of `coverage` for the state of `sim` now: `EconSim._hostile` without the lab's blocked set, i.e. a lane
## after the producer is blocked when a faction producer is at war with the owner of that system (pirates are at war with all).
static func hostile_of(sim: FactionSim) -> Callable:
	return func(owner_id: String, sys: int) -> bool:
		if owner_id == "" or Factions.get_def(owner_id) == null:
			return false
		var o := sim.owner(sys)
		return o != "" and o != owner_id and sim.at_war(owner_id, o)


## Producer coverage (S7, docs/plan-sandbox-track.md): for every consumer line (a site and an item it eats, crew supplies and
## line inputs included) there must be at least one producer (a site that makes the item with a surplus) other than the
## consumer within `econ_route_hops` lanes, reached the way the economy routes it (breadth-first search rooted at the consumer,
## neighbours in ascending system id, `EconRoutes`) and over an open path: no system after the producer on its path may be
## `hostile.call(producer_owner, sid)` (the economy's `_path_blocked`; an unset Callable blocks nothing, the founder layout).
## A consumer that makes more of the item than it eats itself counts as covered ("self"). Pure and deterministic.
## Returns {"lines", "covered", "self", "uncovered": [{"sid", "item", "owner", "kind", "in_reach", "open"}] (sid, then item order),
## "items": {item: {"lines", "covered", "self", "uncovered", "producers"}}, "ok"}.
static func coverage(galaxy: Galaxy, sites: Array[EconSiteDef], hostile := Callable()) -> Dictionary:
	var n := galaxy.systems.size()
	var adj: Array = []
	for i in n:
		adj.append([] as Array[int])
	for l in galaxy.links:
		(adj[l["a"] as int] as Array[int]).append(l["b"] as int)
		(adj[l["b"] as int] as Array[int]).append(l["a"] as int)
	for i in n:
		(adj[i] as Array[int]).sort()
	var hops := Tuning.g().econ_route_hops
	var by_sid := {}
	var producers := {}
	var items := {}
	for it in Economy.ITEMS:
		producers[it] = [] as Array[int]
		items[it] = {"lines": 0, "covered": 0, "self": 0, "uncovered": 0, "producers": 0}
	for d in sites:
		by_sid[d.sid] = d
		for it in Economy.ITEMS:
			if d.made_rate(it) > 0.0 and d.surplus_rate(it) > 0.0:
				(producers[it] as Array[int]).append(d.sid)
	for it in Economy.ITEMS:
		(items[it] as Dictionary)["producers"] = (producers[it] as Array[int]).size()
	var lines := 0
	var covered := 0
	var self_n := 0
	var uncovered: Array[Dictionary] = []
	var dist := PackedInt32Array()
	var parent := PackedInt32Array()
	dist.resize(n)
	parent.resize(n)
	for d in sites:
		var needs: Array[String] = []
		for it in Economy.ITEMS:
			if d.eaten_rate(it) > 0.0:
				needs.append(it)
		if needs.is_empty():
			continue
		dist.fill(-1)
		dist[d.sid] = 0
		parent[d.sid] = -1
		var queue: Array[int] = [d.sid]
		var head := 0
		while head < queue.size():
			var u := queue[head]
			head += 1
			if dist[u] >= hops:
				continue
			for v in adj[u] as Array[int]:
				if dist[v] < 0:
					dist[v] = dist[u] + 1
					parent[v] = u
					queue.append(v)
		for it in needs:
			var row := items[it] as Dictionary
			lines += 1
			row["lines"] = (row["lines"] as int) + 1
			var in_reach := 0
			var open := 0
			for p in producers[it] as Array[int]:
				if p == d.sid or dist[p] < 0:
					continue
				in_reach += 1
				var po := (by_sid[p] as EconSiteDef).owner
				var blocked := false
				if hostile.is_valid():
					var u := parent[p]
					while u >= 0:
						if hostile.call(po, u) as bool:
							blocked = true
							break
						u = parent[u]
				if not blocked:
					open += 1
			if open > 0:
				covered += 1
				row["covered"] = (row["covered"] as int) + 1
			elif d.made_rate(it) > 0.0 and d.surplus_rate(it) > 0.0:
				self_n += 1
				row["self"] = (row["self"] as int) + 1
			else:
				row["uncovered"] = (row["uncovered"] as int) + 1
				uncovered.append({"sid": d.sid, "item": it, "owner": d.owner, "kind": d.kind, "in_reach": in_reach, "open": open})
	return {"lines": lines, "covered": covered, "self": self_n, "uncovered": uncovered, "items": items, "ok": uncovered.is_empty()}


## Checks of the balance (Decision 2) over built sites and their factors. Keys: "sites", "kinds" {kind: n}, "stations",
## "f" {item: f}, "ratio" {item: S/D}, "min_line" {"rate", "sid", "item"}, "producers" {item: owner groups}, "errors"
## (strings; empty when every rule holds): f_i above econ_f_max or 0, a line under econ_rate_min, S/D outside BAND_LO..BAND_HI (1.15-1.30),
## a tier-2 good with fewer than two owner groups, a (producer, item) with a surplus whose dispatch interval
## load / surplus rate (surplus = line output minus the site's own use) exceeds econ_need_h. Also "pairs" (every made
## (site, item): sid, item, made, surplus, load, interval), "net_consumers" (pairs with no surplus: they never
## dispatch) and "thin" (surplus under econ_load_floor / econ_need_h: the floor of 1 unit already exceeds the bound).
## With `galaxy` it adds the key "coverage" (`coverage`, S7; `hostile` as there) and one error per uncovered consumer line.
static func balance_report(sites: Array[EconSiteDef], f: PackedFloat64Array = PackedFloat64Array(), galaxy: Galaxy = null, hostile := Callable()) -> Dictionary:
	var tu := Tuning.g()
	var errors := PackedStringArray()
	var kinds := {}
	var stations := 0
	var supply := {}
	var demand := {}
	var groups := {}
	var min_line := {"rate": 1.0e9, "sid": -1, "item": ""}
	var pairs: Array[Dictionary] = []
	var net_consumers := 0
	var thin := 0
	for d in sites:
		kinds[d.kind] = (kinds.get(d.kind, 0) as int) + 1
		stations += d.stations
		demand[Economy.SUPPLIES] = (demand.get(Economy.SUPPLIES, 0.0) as float) + d.crew_h
		for k: String in d.eats:
			demand[k] = (demand.get(k, 0.0) as float) + (d.eats[k] as float)
		for l in d.lines:
			var it := l["item"] as String
			var rate := l["rate_h"] as float
			supply[it] = (supply.get(it, 0.0) as float) + rate
			for k: String in l["in"] as Dictionary:
				demand[k] = (demand.get(k, 0.0) as float) + rate * ((l["in"] as Dictionary)[k] as float)
			if not groups.has(it):
				groups[it] = {}
			(groups[it] as Dictionary)[l["grp"] as String] = true
			if rate < (min_line["rate"] as float):
				min_line = {"rate": rate, "sid": d.sid, "item": it}
			if rate < tu.econ_rate_min:
				errors.append("line %s at site %d runs at %.3f/h, under econ_rate_min %.2f" % [it, d.sid, rate, tu.econ_rate_min])
		for it in Economy.ITEMS:
			var iv := d.dispatch_interval(it)
			if iv < 0.0:
				continue
			var sur := d.surplus_rate(it)
			pairs.append({"sid": d.sid, "item": it, "made": d.made_rate(it), "surplus": sur, "load": d.loads[it], "interval": iv})
			if sur <= 1.0e-9:
				net_consumers += 1
			elif sur < tu.econ_load_floor / tu.econ_need_h - 1.0e-9:
				thin += 1
			elif iv > tu.econ_need_h + 1.0e-9:
				errors.append("dispatch interval of %s at site %d is %.2f h (load %.0f, surplus %.3f/h), over econ_need_h %.1f" % [it, d.sid, iv, d.loads[it] as float, sur, tu.econ_need_h])
	var ratio := {}
	var fd := {}
	for it in Economy.ITEMS:
		var s := supply.get(it, 0.0) as float
		var dm := demand.get(it, 0.0) as float
		ratio[it] = s / dm if dm > 0.0 else 0.0
		if dm <= 0.0 or s <= 0.0:
			errors.append("item %s has no %s" % [it, "demand" if dm <= 0.0 else "producer"])
		elif (ratio[it] as float) < BAND_LO - BAND_EPS or (ratio[it] as float) > BAND_HI + BAND_EPS:
			errors.append("S/D of %s is %.3f, outside %.2f-%.2f" % [it, ratio[it] as float, BAND_LO, BAND_HI])
	for i in f.size():
		fd[Economy.ITEMS[i]] = f[i]
		if f[i] > tu.econ_f_max:
			errors.append("f of %s is %.3f, above econ_f_max %.1f" % [Economy.ITEMS[i], f[i], tu.econ_f_max])
		elif f[i] > F_TARGET:
			errors.append("f of %s is %.3f, above the E0 target %.2f" % [Economy.ITEMS[i], f[i], F_TARGET])
	var producers := {}
	for it in TIER2:
		var n := (groups.get(it, {}) as Dictionary).size()
		producers[it] = n
		if n < 2:
			errors.append("tier-2 good %s has %d producing owner group(s), needs 2" % [it, n])
	var out := {"sites": sites.size(), "kinds": kinds, "stations": stations, "f": fd, "ratio": ratio, "min_line": min_line,
		"producers": producers, "errors": errors, "pairs": pairs, "net_consumers": net_consumers, "thin": thin}
	if galaxy != null:
		var cov := coverage(galaxy, sites, hostile)
		out["coverage"] = cov
		for u: Dictionary in cov["uncovered"] as Array[Dictionary]:
			errors.append("coverage: %s at site %d (%s) has no producer within %d lanes (%d in reach, %d open)" % [u["item"] as String,
					u["sid"] as int, u["kind"] as String, tu.econ_route_hops, u["in_reach"] as int, u["open"] as int])
	return out
