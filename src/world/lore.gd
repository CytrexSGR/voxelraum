class_name Lore
## The story of the closed gate (docs/lore.md): short lines the player comes across, in any order, and what they add up to.
## The lines are in data/world/lore.json by where they turn up: on the radio of a system's owner, in what is left at a used up
## signal, as talk at a station, on a mission board, and more writing at the five old places. What he came across is
## `GameState.finds["lore"]`: {line id: t}. None of it changes a rule, and the lasting world has none of it.
##
## A clue of a chapter is a line id, or "relic:<index>:<spot>" for a line of `RelicShape.LINES` (read spots are kept by `Signals`).

const PATH := "res://data/world/lore.json"
const KEY := "lore"
## So many clues of a chapter tell what it comes to (fewer where it has fewer).
const ENOUGH := 4
## The talk at a station changes so often, in world seconds.
const TALK_S := 3600.0
const SALT := 0x10BE

static var _data: Dictionary = {}


static func data() -> Dictionary:
	if _data.is_empty():
		_data = JSON.parse_string(FileAccess.get_file_as_string(PATH)) as Dictionary
	return _data


static func texts() -> Dictionary:
	return data()["texts"] as Dictionary


static func chapters() -> Array:
	return data()["chapters"] as Array


static func text_of(id: String) -> String:
	if id.begins_with("relic:"):
		var at := id.split(":")
		return (RelicShape.LINES[at[1].to_int()] as Array)[at[2].to_int()] as String
	return (texts().get(id, {}) as Dictionary).get("text", "") as String


static func knows(state: GameState, id: String) -> bool:
	if id.begins_with("relic:"):
		var at := id.split(":")
		var read := int((state.finds.get("read", {}) as Dictionary).get(at[1], 0) as float)
		return read & (1 << at[2].to_int()) != 0
	return (state.finds.get(KEY, {}) as Dictionary).has(id)


## He came across `id`; true the first time.
static func learn(state: GameState, id: String) -> bool:
	if not state.shared.is_empty() or not texts().has(id) or knows(state, id):
		return false
	(state.finds.get_or_add(KEY, {}) as Dictionary)[id] = state.world_time
	return true


## The ids of `kind` whose `field` is `value`, in an order of this galaxy's own.
static func _pool(state: GameState, kind: String, field := "", value: Variant = null) -> Array[String]:
	var out: Array[String] = []
	var all := texts()
	for id: String in all:
		var row := all[id] as Dictionary
		if row["kind"] == kind and (field == "" or row.get(field) == value):
			out.append(id)
	var mixed := {}
	for id in out:
		mixed[id] = Galaxy.mix(Galaxy.mix(state.galaxy.seed, SALT), id.hash())
	out.sort_custom(func(a: String, b: String) -> bool: return mixed[a] < mixed[b])
	return out


static func band_of(ring: int) -> String:
	return "rim" if ring <= 2 else ("mid" if ring <= 4 else "core")   # home, ring 0, lies at the rim


## The next line left at a signal in `ring`, "" when he has them all from there.
static func next_find(state: GameState, ring: int) -> String:
	for id in _pool(state, "find", "band", band_of(ring)):
		if not knows(state, id):
			return id
	return ""


## What `faction` says on the radio: what he has not heard yet, then the one he heard longest ago.
static func next_radio(state: GameState, faction: String) -> String:
	var heard := state.finds.get(KEY, {}) as Dictionary
	var best := ""
	for id in _pool(state, "radio", "by", faction):
		if not heard.has(id):
			return id
		if best == "" or (heard[id] as float) < (heard[best] as float):
			best = id
	return best


## The talk at a station now, the same until the hour is over.
static func talk(state: GameState, station_id: String) -> String:
	var pool := _pool(state, "talk")
	return "" if pool.is_empty() else pool[posmod(station_id.hash() + int(state.world_time / TALK_S), pool.size())]


## What `faction` adds to a mission of `kind`, "" for nothing.
static func board_line(faction: String, kind: String) -> String:
	for id: String in texts():
		var row := texts()[id] as Dictionary
		if row["kind"] == "board" and row["by"] == faction and (row["missions"] as Array).has(kind):
			return row["text"] as String
	return ""


## What more is written at relic `index`, told when he has read its three places.
static func relic_more(index: int) -> Array[String]:
	var out: Array[String] = []
	for id: String in texts():
		var row := texts()[id] as Dictionary
		if row["kind"] == "relic" and int(row["relic"] as float) == index:
			out.append(id)
	return out


## The chapters he knows something of: {"title", "known": n, "of": n, "lines": Array[String], "truth": "" until he knows enough}.
static func story(state: GameState) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for c: Dictionary in chapters():
		var clues := c["clues"] as Array
		var lines: Array[String] = []
		for id: String in clues:
			if knows(state, id):
				lines.append(text_of(id))
		if lines.is_empty():
			continue
		out.append({"title": c["title"], "known": lines.size(), "of": clues.size(), "lines": lines,
				"truth": c["truth"] if lines.size() >= mini(ENOUGH, clues.size()) else ""})
	return out
