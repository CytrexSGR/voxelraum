class_name MpScenario
extends RefCounted
## Start states for multiplayer runs and tests (docs/plan-mp-stage1.md, 3.1). Static, no state.
## "home": today's new game. "mine_sell": starts in the nearest system with rocks and a trader that buys the ore
## they carry (the home system has no market). "raid": home; the caller sets `raid.time_left` after the boot (3.11).

const SCENARIOS: Array[String] = ["home", "mine_sell", "raid"]


static func new_state(seed_value: int, scenario: String) -> GameState:
	var state := GameState.new_game(seed_value)
	if scenario == "mine_sell":
		var found := find_mine_sell(state)
		if not found.is_empty():
			var sid := found["system_id"] as int
			state.current_system = sid
			state.visit(sid)
	return state


## Puts the player into a warship of `class_id` (data/world/ship_classes) instead of the first fighter.
static func give_ship(state: GameState, class_id: String, seed_value: int) -> bool:
	if ShipClasses.get_def(class_id) == null:
		return false
	var bp := Fleet.blueprint(class_id, "shipwrights", seed_value)
	state.ship = {"grid": GridCodec.encode(bp["grid"] as VoxelGrid), "voxel_size": bp["voxel_size"],
		"cockpit": GridCodec.vec_out(bp["cockpit"] as Vector3), "mode": Ship.Mode.COMBAT,
		"xform": GridCodec.xform_to_array(Transform3D(Basis.IDENTITY, Main.PLAYER_START + Vector3(0, 0, 200)))}
	return true


## The player is at war with every faction from the start.
static func war_with_all(state: GameState) -> void:
	for f in Factions.all():
		state.add_rep(f.id, -200)


## {"system_id", "station_id", "ore"} of the system nearest to home (hops over the gates, ties by id) that has rocks
## and a station whose market trades an ore item those rocks carry; {} when there is none.
static func find_mine_sell(state: GameState) -> Dictionary:
	var gal := state.galaxy
	var seen := {gal.home_id: true}
	var layer: Array[int] = [gal.home_id]
	while not layer.is_empty():
		var next: Array[int] = []
		for id in layer:
			for l in gal.links_of(id):
				var o := gal.other_end(l, id)
				if not seen.has(o):
					seen[o] = true
					next.append(o)
		next.sort()
		for id in next:
			var hit := _check_system(state, id)
			if not hit.is_empty():
				return hit
		layer = next
	return {}


static func _check_system(state: GameState, id: int) -> Dictionary:
	var gal := state.galaxy
	var info := gal.get_system(id)
	# A pirate nest is no place to start "mine and sell".
	if info.type == SystemInfo.Type.PIRATE_NEST:
		return {}
	var d := SystemContent.describe(info, gal)
	var carried: Array[String] = []
	for r in d.rocks:
		var ores := r["ores"] as Dictionary
		for block: int in ores:
			if (ores[block] as float) > 0.0 and Economy.ORE_ITEM.has(block):
				var item := Economy.ORE_ITEM[block] as String
				if not carried.has(item):
					carried.append(item)
	if carried.is_empty():
		return {}
	for e in d.stations:
		var trades := Market.trades(e, state)
		for item in Economy.ITEMS:
			if carried.has(item) and trades.has(item):
				return {"system_id": id, "station_id": e["id"] as String, "ore": item}
	return {}
