class_name EconRoutes
extends RefCounted
## Shipment routes of the economy (docs/plan-economy.md, Decision 4): breadth-first search over the faction sim's lane
## adjacency (`FactionSim.adjacent`, neighbours in ascending system id), never `Galaxy.route`. One search is rooted at a
## consumer; the path of a producer to that consumer is read back along the parent pointers, so it runs producer first
## and ends in the consumer. Ties between equally near producers go to the lower system id (the producer lists are
## sorted by id and `pick` keeps the first of equals), the parent of a system is the first neighbour that reached it, so
## the same galaxy always gives the same routes. Pure and node-free (MP10): scratch arrays only, no world state.

var _dist := PackedInt32Array()
var _parent := PackedInt32Array()
var _queue := PackedInt32Array()
var _source := -1
## The largest hop count of the last search (the bucket count of `pick`).
var _maxd := 0


## Searches from `source` up to `max_hops` lanes out. Afterwards `hops` and `path_from` answer for that source.
func bfs(sim: FactionSim, source: int, max_hops: int) -> void:
	var n := sim.galaxy.systems.size()
	if _dist.size() != n:
		_dist.resize(n)
		_parent.resize(n)
		_queue.resize(n)
	_dist.fill(-1)
	_source = source
	_maxd = 0
	if source < 0 or source >= n:
		return
	_dist[source] = 0
	_parent[source] = -1
	_queue[0] = source
	var adj := sim.adjacency()
	var head := 0
	var tail := 1
	while head < tail:
		var u := _queue[head]
		head += 1
		var du := _dist[u]
		if du >= max_hops:
			continue
		for v in adj[u]:
			if _dist[v] < 0:
				_dist[v] = du + 1
				_parent[v] = u
				_queue[tail] = v
				tail += 1
				_maxd = du + 1


## Like `bfs`, but a system for which `avoid` returns true is never entered (the source is always the root): the search around a blockade.
func bfs_avoid(sim: FactionSim, source: int, max_hops: int, avoid: Callable) -> void:
	var n := sim.galaxy.systems.size()
	if _dist.size() != n:
		_dist.resize(n)
		_parent.resize(n)
		_queue.resize(n)
	_dist.fill(-1)
	_source = source
	_maxd = 0
	if source < 0 or source >= n:
		return
	_dist[source] = 0
	_parent[source] = -1
	_queue[0] = source
	var head := 0
	var tail := 1
	while head < tail:
		var u := _queue[head]
		head += 1
		var du := _dist[u]
		if du >= max_hops:
			continue
		for v in sim.adjacent(u):
			if _dist[v] < 0 and not (avoid.call(v) as bool):
				_dist[v] = du + 1
				_parent[v] = u
				_queue[tail] = v
				tail += 1
				_maxd = du + 1


## Lanes from the source to `sid` (0 for the source), -1 when out of reach of the last search.
func hops(sid: int) -> int:
	return _dist[sid] if sid >= 0 and sid < _dist.size() else -1


## The producer first, the source last; empty when `sid` is out of reach.
func path_from(sid: int) -> Array[int]:
	var out: Array[int] = []
	var h := hops(sid)
	if h < 0:
		return out
	out.resize(h + 1)
	var u := sid
	var i := 0
	while u >= 0:
		out[i] = u
		i += 1
		u = _parent[u]
	return out


## The `n` nearest of `producers` (sorted by system id) in reach of the last search, nearest first, equals by lower id.
## `exclude` (the consumer itself) is skipped.
func pick(producers: Array[int], n: int, exclude: int) -> Array[int]:
	# A stable bucket sort by hops (equal hops keep the input order), cut at n: the list the insertion sort gave, without its O(n^2).
	var out: Array[int] = []
	if n <= 0:
		return out
	var by: Array = []
	by.resize(_maxd + 1)
	var size := _dist.size()
	for p in producers:
		if p == exclude or p < 0 or p >= size:
			continue
		var h := _dist[p]
		if h < 0:
			continue
		if by[h] == null:
			by[h] = [] as Array[int]
		(by[h] as Array[int]).append(p)
	for b: Variant in by:
		if b == null:
			continue
		for p: int in b as Array[int]:
			out.append(p)
			if out.size() >= n:
				return out
	return out
