class_name Galaxy
extends RefCounted
## The galaxy table: 127 systems in seven rings round the home system, gate lanes between them
## (docs/plan-world-1.md, decision 2). Pure and deterministic: every random draw comes from a
## RandomNumberGenerator seeded through `mix`, so one seed always gives one galaxy. The table and the
## lanes are stored in the save; system contents regenerate from each system's seed.

const VERSION := 1
const RING_COUNT := 7
const RING_SPACING_LY := 10.0
const MAX_DEGREE := 4
## Same-ring systems link when closer than this (ly).
const SAME_RING_LINK_LY := 12.0
## A system is controlled by the nearest faction core within this distance (ly).
const CONTROL_RANGE_LY := 25.0
const GALLERY_CHANCE := 0.125
const DAMAGED_CHANCE := 0.12
const CORE_BAND_LOCK_CHANCE := 0.3
## Type weights per ring band: belt, trade hub, empty, nest.
const WEIGHTS_RING1: Array[int] = [40, 25, 15, 20]
const WEIGHTS_RING2: Array[int] = [35, 15, 20, 30]
const WEIGHTS_MIDDLE: Array[int] = [40, 15, 25, 20]
const WEIGHTS_CORE: Array[int] = [40, 20, 28, 12]

enum Lane { OPEN, LOCKED, DAMAGED }

const _GOLD := -7046029254386353131
const _M1 := -4658895280553007687
const _M2 := -7723592293110705685
const _MASK63 := 0x7FFFFFFFFFFFFFFF

var seed := 0
var systems: Array[SystemInfo] = []
## {"id": int, "a": int, "b": int, "state": Lane, "faction": String, "rep": int, "tree": bool}; a < b.
var links: Array[Dictionary] = []
var home_id := 0

var _adj: Array[PackedInt32Array] = []   # system id -> link ids
var _deg := PackedInt32Array()           # degree while building
var _pairs := {}                         # a * 1000 + b -> true, while building


## SplitMix64 step over (a, b), masked to 63 bits. All sub-seeds come from here.
static func mix(a: int, b: int) -> int:
	var z := a + (b + 1) * _GOLD
	z = (z ^ (z >> 30)) * _M1
	z = (z ^ (z >> 27)) * _M2
	z = z ^ (z >> 31)
	return z & _MASK63


static func make_rng(s: int) -> RandomNumberGenerator:
	var r := RandomNumberGenerator.new()
	r.seed = s
	return r


static func ring_start(ring: int) -> int:
	return 1 + 3 * ring * (ring - 1) if ring > 0 else 0


static func ring_size(ring: int) -> int:
	return 6 * ring if ring > 0 else 1


static func generate(seed_value: int, factions: Array[FactionDef]) -> Galaxy:
	var g := Galaxy.new()
	g.seed = seed_value
	g._build_systems()
	g._assign_types(factions)
	g._build_links()
	g._assign_states(factions)
	g._index()
	g._ensure_reach(factions)
	for s in g.systems:
		s.founder = s.faction
	return g


# --- queries -----------------------------------------------------------------------------------

func get_system(id: int) -> SystemInfo:
	if id < 0 or id >= systems.size():
		return null
	return systems[id]


func distance_ly(a: int, b: int) -> float:
	return systems[a].pos.distance_to(systems[b].pos)


## The lanes at `system_id` (1-4).
func links_of(system_id: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if system_id < 0 or system_id >= _adj.size():
		return out
	for li in _adj[system_id]:
		out.append(links[li])
	return out


func other_end(link: Dictionary, system_id: int) -> int:
	return (link["b"] as int) if (link["a"] as int) == system_id else (link["a"] as int)


## Lane ids of the player's own gates start here, out of reach of `links`.
const OWN_ID := 900


## The lanes of his gates, one for each pair of finished gate ends (`GreatWorks`), shaped like an entry of `links` with
## "own". They are no entries of `links`: the factions' simulation walks that and knows nothing of them.
static func own_lanes(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if state == null:
		return out
	var ends := {}
	for w in state.works:
		if w.get("kind", "") == "gate" and (w.get("stage", 0) as int) >= GreatWorks.STAGES and w.has("id") and w.has("system"):
			ends[w["id"]] = w
	# Only the first end carries "far": each pair counts once.
	for id: String in ends:
		var w := ends[id] as Dictionary
		var other := ends.get(w.get("to", ""), {}) as Dictionary
		if w.get("far", "") == "" or other.is_empty():
			continue
		out.append({"id": OWN_ID + id.to_int(), "a": w["system"] as int, "b": other["system"] as int,
				"state": Lane.OPEN, "faction": "", "rep": 0, "own": true})
	return out


## The lanes the player, his ships and his captains may take at `system_id`: `links_of` and his own.
func lanes_for(system_id: int, state: GameState) -> Array[Dictionary]:
	return _with_own(links_of(system_id), system_id, own_lanes(state))


static func _with_own(ways: Array[Dictionary], system_id: int, own: Array[Dictionary]) -> Array[Dictionary]:
	for l in own:
		if l["a"] == system_id or l["b"] == system_id:
			ways.append(l)
	return ways


## The lane `link_id`, one of the galaxy's or one of his; {} when there is none (his gate was taken down).
func lane(link_id: int, state: GameState) -> Dictionary:
	if link_id >= 0 and link_id < links.size():
		return links[link_id]
	if link_id >= OWN_ID:
		for l in own_lanes(state):
			if l["id"] == link_id:
				return l
	return {}


## Id of the gate at `system_id` that belongs to lane `link_id`.
static func gate_id(link_id: int, system_id: int) -> String:
	return "g%d_%d" % [link_id, system_id]


## OPEN, or LOCKED with the reputation met, or DAMAGED and repaired. In creative every lane is open.
func lane_open(link: Dictionary, state: GameState) -> bool:
	var st := link["state"] as int
	if st == Lane.OPEN:
		return true
	if state == null:
		return false
	if state.creative:
		return true
	if st == Lane.LOCKED:
		return state.rep(link["faction"] as String) >= (link["rep"] as int)
	return state.repaired_links.has(link["id"] as int)


## Systems from `from` to `to` (both included) over open lanes, his own among them, shortest in ly; empty when none.
func route(from: int, to: int, state: GameState) -> PackedInt32Array:
	var out := PackedInt32Array()
	var n := systems.size()
	if from < 0 or to < 0 or from >= n or to >= n:
		return out
	if from == to:
		out.append(from)
		return out
	var dist := PackedFloat32Array()
	dist.resize(n)
	dist.fill(INF)
	var prev := PackedInt32Array()
	prev.resize(n)
	prev.fill(-1)
	var done := PackedByteArray()
	done.resize(n)
	dist[from] = 0.0
	var own := own_lanes(state)
	for _i in n:
		var u := -1
		var best := INF
		for k in n:
			if done[k] == 0 and dist[k] < best:
				best = dist[k]
				u = k
		if u < 0 or u == to:
			break
		done[u] = 1
		for l in _with_own(links_of(u), u, own):
			if not lane_open(l, state):
				continue
			var v := other_end(l, u)
			var nd := dist[u] + distance_ly(u, v)
			if nd < dist[v]:
				dist[v] = nd
				prev[v] = u
	if prev[to] < 0:
		return out
	var cur := to
	while cur != -1:
		out.append(cur)
		cur = prev[cur]
	out.reverse()
	return out


## Jump drive: systems within `range_ly` of `from` (not `from`).
func in_range(from: int, range_ly: float) -> PackedInt32Array:
	var out := PackedInt32Array()
	for s in systems:
		if s.id != from and distance_ly(from, s.id) <= range_ly:
			out.append(s.id)
	return out


## The FACTION_CORE system of `faction_id`, -1 when it has none.
func core_of(faction_id: String) -> int:
	for s in systems:
		if s.type == SystemInfo.Type.FACTION_CORE and s.faction == faction_id:
			return s.id
	return -1


## `visited` plus their lane neighbours, ascending.
func known(visited: PackedInt32Array) -> PackedInt32Array:
	var seen := {}
	for v in visited:
		if v < 0 or v >= systems.size():
			continue
		seen[v] = true
		for li in _adj[v]:
			seen[other_end(links[li], v)] = true
	var ids: Array = seen.keys()
	ids.sort()
	var out := PackedInt32Array()
	for i: int in ids:
		out.append(i)
	return out


## Hash over everything the table stores (systems and lanes), for determinism tests.
func fingerprint() -> int:
	var acc := mix(seed, VERSION)
	for s in systems:
		acc = mix(acc, s.id)
		acc = mix(acc, s.ring)
		acc = mix(acc, roundi(s.pos.x * 100.0))
		acc = mix(acc, roundi(s.pos.y * 100.0))
		acc = mix(acc, s.type)
		acc = mix(acc, s.seed)
		acc = mix(acc, 1 if s.gallery else 0)
		acc = _mix_text(acc, s.name)
		acc = _mix_text(acc, s.faction)
	for l in links:
		acc = mix(acc, l["a"] as int)
		acc = mix(acc, l["b"] as int)
		acc = mix(acc, l["state"] as int)
		acc = mix(acc, l["rep"] as int)
		acc = mix(acc, 1 if (l["tree"] as bool) else 0)
		acc = _mix_text(acc, l["faction"] as String)
	return acc


static func _mix_text(acc: int, text: String) -> int:
	var a := acc
	for i in text.length():
		a = mix(a, text.unicode_at(i))
	return mix(a, text.length())


func to_dict() -> Dictionary:
	var sys: Array = []
	for s in systems:
		sys.append(s.to_dict())
	var ls: Array = []
	for l in links:
		ls.append({"id": l["id"], "a": l["a"], "b": l["b"], "state": l["state"], "faction": l["faction"],
			"rep": l["rep"], "tree": l["tree"]})
	return {"version": VERSION, "seed": str(seed), "home": home_id, "systems": sys, "links": ls}


static func from_dict(d: Dictionary) -> Galaxy:
	var g := Galaxy.new()
	g.seed = int(str(d.get("seed", "0")))
	g.home_id = (d.get("home", 0) as int)
	for sd: Variant in d.get("systems", []) as Array:
		g.systems.append(SystemInfo.from_dict(sd as Dictionary))
	for ld: Variant in d.get("links", []) as Array:
		var l := ld as Dictionary
		g.links.append({"id": (l["id"] as int), "a": (l["a"] as int), "b": (l["b"] as int), "state": (l["state"] as int),
			"faction": str(l.get("faction", "")), "rep": (l.get("rep", 0) as int), "tree": (l.get("tree", false) as bool)})
	g._index()
	return g


# --- generation --------------------------------------------------------------------------------

func _build_systems() -> void:
	var names := {}
	for ring in RING_COUNT:
		var n := ring_size(ring)
		var slot := TAU / float(n)
		var phase := make_rng(mix(seed, 1000 + ring)).randf() * slot
		for k in n:
			var s := SystemInfo.new()
			s.id = systems.size()
			s.ring = ring
			s.seed = mix(seed, s.id)
			s.type = SystemInfo.Type.HOME if ring == 0 else -1
			if ring > 0:
				var rng := make_rng(mix(s.seed, 1))
				var ang := phase + (float(k) + rng.randf_range(-0.25, 0.25)) * slot
				var rad := RING_SPACING_LY * float(ring) + rng.randf_range(-1.5, 1.5)
				s.pos = Vector2(cos(ang), sin(ang)) * rad
			s.name = _unique_name(s, names)
			names[s.name] = true
			systems.append(s)
	home_id = 0


func _unique_name(s: SystemInfo, taken: Dictionary) -> String:
	for attempt in 12:
		var n := Names.system_name(mix(s.seed, 7 + attempt))
		if not taken.has(n):
			return n
	return "%s %d" % [Names.system_name(mix(s.seed, 7)), s.id]


func _weights_for(ring: int) -> Array[int]:
	if ring == 1:
		return WEIGHTS_RING1
	if ring == 2:
		return WEIGHTS_RING2
	if ring <= 4:
		return WEIGHTS_MIDDLE
	return WEIGHTS_CORE


func _pick_type(rng: RandomNumberGenerator, ring: int) -> int:
	var w := _weights_for(ring)
	var total := 0
	for x in w:
		total += x
	var roll := rng.randi() % total
	var kinds: Array[int] = [SystemInfo.Type.MINING_BELT, SystemInfo.Type.TRADE_HUB, SystemInfo.Type.EMPTY,
		SystemInfo.Type.PIRATE_NEST]
	for i in w.size():
		if roll < w[i]:
			return kinds[i]
		roll -= w[i]
	return SystemInfo.Type.EMPTY


func _assign_types(factions: Array[FactionDef]) -> void:
	systems[home_id].type = SystemInfo.Type.HOME
	# Faction cores: one per non-hostile, non-scattered faction in its home ring, spread by angle.
	var corers: Array[FactionDef] = []
	for f in factions:
		if not f.hostile and not f.scattered:
			corers.append(f)
	var spread := make_rng(mix(seed, 555)).randf() * TAU
	var cores: Array[SystemInfo] = []
	for fi in corers.size():
		var f := corers[fi]
		var ring := clampi(f.home_ring, 1, RING_COUNT - 1)
		var target := spread + TAU * float(fi) / float(corers.size())
		var best: SystemInfo = null
		var best_d := INF
		for k in ring_size(ring):
			var s := systems[ring_start(ring) + k]
			if s.type == SystemInfo.Type.FACTION_CORE:
				continue
			var d := absf(angle_difference(s.pos.angle(), target))
			if d < best_d:
				best_d = d
				best = s
		best.type = SystemInfo.Type.FACTION_CORE
		best.faction = f.id
		cores.append(best)
	for s in systems:
		if s.type != -1:
			continue
		s.type = _pick_type(make_rng(mix(s.seed, 2)), s.ring)
	_fix_ring_one()
	for s in systems:
		if s.type == SystemInfo.Type.PIRATE_NEST:
			s.faction = "pirates"
		elif s.type != SystemInfo.Type.FACTION_CORE and s.type != SystemInfo.Type.HOME:
			var best_core := -1.0
			for c in cores:
				var d := s.pos.distance_to(c.pos)
				if d <= CONTROL_RANGE_LY and (best_core < 0.0 or d < best_core):
					best_core = d
					s.faction = c.faction
			if best_core < 0.0:
				s.faction = ""
	_place_galleries()


## Ring 1: at least two mining belts and one trade hub besides the Salvagers' core.
func _fix_ring_one() -> void:
	var ring1: Array[SystemInfo] = []
	for k in ring_size(1):
		var s := systems[ring_start(1) + k]
		if s.type != SystemInfo.Type.FACTION_CORE:
			ring1.append(s)
	for want: Array in [[SystemInfo.Type.MINING_BELT, 2], [SystemInfo.Type.TRADE_HUB, 1]]:
		var t := want[0] as int
		var need := want[1] as int
		while _count_type(ring1, t) < need:
			# Convert nests first, then empty systems, then the more frequent of the other two.
			var pick: SystemInfo = null
			for conv: int in [SystemInfo.Type.PIRATE_NEST, SystemInfo.Type.EMPTY, SystemInfo.Type.MINING_BELT,
					SystemInfo.Type.TRADE_HUB]:
				for s in ring1:
					if s.type == conv and conv != t and (conv != SystemInfo.Type.MINING_BELT or _count_type(ring1, conv) > 2) \
							and (conv != SystemInfo.Type.TRADE_HUB or _count_type(ring1, conv) > 1):
						pick = s
						break
				if pick != null:
					break
			if pick == null:
				break
			pick.type = t


func _count_type(list: Array[SystemInfo], t: int) -> int:
	var n := 0
	for s in list:
		if s.type == t:
			n += 1
	return n


## Scattered factions keep a gallery in about one of eight systems per ring, at least one per ring.
func _place_galleries() -> void:
	for ring in range(1, RING_COUNT):
		var eligible: Array[SystemInfo] = []
		var placed := 0
		for k in ring_size(ring):
			var s := systems[ring_start(ring) + k]
			if s.type == SystemInfo.Type.PIRATE_NEST or s.type == SystemInfo.Type.FACTION_CORE:
				continue
			eligible.append(s)
			if make_rng(mix(s.seed, 3)).randf() < GALLERY_CHANCE:
				s.gallery = true
				placed += 1
		if placed == 0 and not eligible.is_empty():
			eligible[make_rng(mix(seed, 4000 + ring)).randi() % eligible.size()].gallery = true


func _linked(a: int, b: int) -> bool:
	return _pairs.has(mini(a, b) * 1000 + maxi(a, b))


func _add_link(a: int, b: int, tree: bool) -> void:
	links.append({"id": links.size(), "a": mini(a, b), "b": maxi(a, b), "state": Lane.OPEN, "faction": "",
		"rep": 0, "tree": tree})
	_pairs[mini(a, b) * 1000 + maxi(a, b)] = true
	_deg[a] += 1
	_deg[b] += 1


## The ring r-1 system nearest to `s` that has room (degree < 4) and is not yet linked to it; the plain
## nearest one when `fallback` and none has room; null when nothing qualifies.
func _nearest_inner(s: SystemInfo, fallback: bool) -> SystemInfo:
	var best: SystemInfo = null
	var best_d := INF
	var any: SystemInfo = null
	var any_d := INF
	var first := ring_start(s.ring - 1)
	for k in ring_size(s.ring - 1):
		var p := systems[first + k]
		if _linked(s.id, p.id):
			continue
		var d := p.pos.distance_squared_to(s.pos)
		if d < any_d:
			any_d = d
			any = p
		if _deg[p.id] < MAX_DEGREE and d < best_d:
			best_d = d
			best = p
	return best if best != null or not fallback else any


func _build_links() -> void:
	_deg.resize(systems.size())
	_deg.fill(0)
	# Ring 1: home links to three alternating systems; the others hang on a home-linked neighbour.
	var off := mix(seed, 777) % 2
	var anchors: Array[SystemInfo] = []
	for i in 3:
		var s := systems[ring_start(1) + off + 2 * i]
		anchors.append(s)
		_add_link(home_id, s.id, true)
	for k in ring_size(1):
		var s := systems[ring_start(1) + k]
		if anchors.has(s):
			continue
		var best: SystemInfo = null
		var best_d := INF
		for a in anchors:
			var d := a.pos.distance_squared_to(s.pos)
			if d < best_d:
				best_d = d
				best = a
		_add_link(s.id, best.id, true)
	# Spanning tree: every system of ring r >= 2 hangs on its nearest ring r-1 system with room.
	for ring in range(2, RING_COUNT):
		for k in ring_size(ring):
			var s := systems[ring_start(ring) + k]
			_add_link(s.id, _nearest_inner(s, true).id, true)
	# Second inward link (50 %).
	for ring in range(2, RING_COUNT):
		for k in ring_size(ring):
			var s := systems[ring_start(ring) + k]
			if make_rng(mix(s.seed, 5)).randf() >= 0.5 or _deg[s.id] >= MAX_DEGREE:
				continue
			var p := _nearest_inner(s, false)
			if p != null:
				_add_link(s.id, p.id, false)
	# Same-ring neighbours within 12 ly (40 %).
	for ring in range(1, RING_COUNT):
		var first := ring_start(ring)
		var n := ring_size(ring)
		for i in n:
			for j in range(i + 1, n):
				var a := systems[first + i]
				var b := systems[first + j]
				if a.pos.distance_to(b.pos) > SAME_RING_LINK_LY:
					continue
				if make_rng(mix(mix(seed, 6), a.id * 1000 + b.id)).randf() >= 0.4:
					continue
				if _deg[a.id] < MAX_DEGREE and _deg[b.id] < MAX_DEGREE and not _linked(a.id, b.id):
					_add_link(a.id, b.id, false)


func _def_of(factions: Array[FactionDef], id: String) -> FactionDef:
	for f in factions:
		if f.id == id:
			return f
	return null


func _assign_states(factions: Array[FactionDef]) -> void:
	var repairers: Array[FactionDef] = []
	for f in factions:
		if f.mission_kinds.has("repair_gate"):
			repairers.append(f)
	# Core band lanes belong to the faction whose core lies in rings 5-6.
	var band_def: FactionDef = null
	for f in factions:
		if f.gate_lock_rep > 0 and not f.scattered and not f.hostile and f.home_ring >= RING_COUNT - 2:
			band_def = f
	for l in links:
		var a := systems[l["a"] as int]
		var b := systems[l["b"] as int]
		var locked := false
		for endpoint: SystemInfo in [a, b]:
			var s := endpoint
			if s.type == SystemInfo.Type.FACTION_CORE:
				var f := _def_of(factions, s.faction)
				if f != null and f.gate_lock_rep > 0:
					l["state"] = Lane.LOCKED
					l["faction"] = f.id
					l["rep"] = f.gate_lock_rep
					locked = true
		if locked:
			continue
		var r := make_rng(mix(mix(seed, 8), l["id"] as int))
		if band_def != null and a.ring >= RING_COUNT - 2 and b.ring >= RING_COUNT - 2 \
				and r.randf() < CORE_BAND_LOCK_CHANCE:
			l["state"] = Lane.LOCKED
			l["faction"] = band_def.id
			l["rep"] = maxi(1, band_def.gate_lock_rep / 2)
		elif not (l["tree"] as bool) and r.randf() < DAMAGED_CHANCE and not repairers.is_empty():
			l["state"] = Lane.DAMAGED
			l["faction"] = repairers[r.randi() % repairers.size()].id
			l["rep"] = 0


func _index() -> void:
	_adj.clear()
	_pairs.clear()
	for _i in systems.size():
		_adj.append(PackedInt32Array())
	for l in links:
		_pairs[mini(l["a"] as int, l["b"] as int) * 1000 + maxi(l["a"] as int, l["b"] as int)] = true
		(_adj[l["a"] as int]).append(l["id"] as int)
		(_adj[l["b"] as int]).append(l["id"] as int)
	_deg.resize(systems.size())
	for i in systems.size():
		_deg[i] = _adj[i].size()


## Systems reachable from home over OPEN lanes only.
func open_reach() -> PackedInt32Array:
	var seen := PackedByteArray()
	seen.resize(systems.size())
	var stack := PackedInt32Array([home_id])
	seen[home_id] = 1
	var out := PackedInt32Array()
	while not stack.is_empty():
		var u := stack[stack.size() - 1]
		stack.resize(stack.size() - 1)
		out.append(u)
		for li in _adj[u]:
			var l := links[li]
			if (l["state"] as int) != Lane.OPEN:
				continue
			var v := other_end(l, u)
			if seen[v] == 0:
				seen[v] = 1
				stack.append(v)
	return out


## Every lock and repair is earnable without passing it: over open lanes alone home reaches rings 1-2,
## the open faction cores and a station of every locking faction outside its core. Where the random
## lanes fail that, a system is converted and the lanes on a path to it are opened.
func _ensure_reach(factions: Array[FactionDef]) -> void:
	for f in factions:
		if f.hostile or f.scattered or f.gate_lock_rep <= 0:
			continue
		var reach := open_reach()
		var hub: SystemInfo = null
		var cand: Array[SystemInfo] = []
		for s in systems:
			if s.faction == f.id and s.type != SystemInfo.Type.FACTION_CORE and s.type != SystemInfo.Type.HOME \
					and s.type != SystemInfo.Type.PIRATE_NEST and s.ring >= 2:
				cand.append(s)
		for s in cand:
			if s.type == SystemInfo.Type.TRADE_HUB and reach.has(s.id):
				hub = s
				break
		if hub != null:
			continue
		if cand.is_empty():
			# Nobody lies within control range: take the free system nearest to the core.
			var core := systems[core_of(f.id)]
			var best_d := INF
			for s in systems:
				if s.ring >= 2 and s.type != SystemInfo.Type.FACTION_CORE and s.type != SystemInfo.Type.PIRATE_NEST:
					var d := s.pos.distance_to(core.pos)
					if d < best_d:
						best_d = d
						hub = s
			hub.faction = f.id
		else:
			for s in cand:
				if reach.has(s.id):
					hub = s
					break
			if hub == null:
				hub = cand[0]
				for s in cand:
					if s.ring < hub.ring:
						hub = s
		hub.type = SystemInfo.Type.TRADE_HUB
		if not open_reach().has(hub.id):
			_open_path_to(hub.id)


## Opens the lanes of the shortest path home -> `target` that avoids the locked faction cores.
func _open_path_to(target: int) -> void:
	var blocked := {}
	for s in systems:
		if s.type == SystemInfo.Type.FACTION_CORE and s.id != target:
			for li in _adj[s.id]:
				if (links[li]["state"] as int) == Lane.LOCKED and (links[li]["rep"] as int) > 0:
					blocked[s.id] = true
					break
	var prev := PackedInt32Array()
	prev.resize(systems.size())
	prev.fill(-2)
	var prev_link := PackedInt32Array()
	prev_link.resize(systems.size())
	prev[home_id] = -1
	var queue := PackedInt32Array([home_id])
	var head := 0
	while head < queue.size() and prev[target] == -2:
		var u := queue[head]
		head += 1
		for li in _adj[u]:
			var v := other_end(links[li], u)
			if prev[v] == -2 and not blocked.has(v):
				prev[v] = u
				prev_link[v] = li
				queue.append(v)
	if prev[target] == -2:
		# No way round the cores: add a lane to the nearest reachable system.
		var reach := open_reach()
		var best := -1
		var best_d := INF
		for r in reach:
			var d := distance_ly(r, target)
			if d < best_d and r != target:
				best_d = d
				best = r
		_add_link(best, target, false)
		_index()
		return
	var cur := target
	while prev[cur] != -1:
		var l := links[prev_link[cur]]
		l["state"] = Lane.OPEN
		l["faction"] = ""
		l["rep"] = 0
		cur = prev[cur]
