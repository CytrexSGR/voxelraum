class_name BuildPurse
extends RefCounted
## Who pays in build mode (docs/plan-build-anywhere.md, rule 3): the home station's storage while it is in this system
## and alive, else the ship's hold (goods; ore does not count). A station with `free_build` (creative mode) pays
## everything, in every system. At an outpost its storage pays first and the hold the rest; what comes back goes into
## the storage.

var _station: Station
var _ship: Ship
var _hold := false
var _also_hold := false   # an outpost: what its storage lacks comes out of the hold


## The purse in use now; `also_hold` for an outpost.
static func of(station: Station, ship: Ship, also_hold := false) -> BuildPurse:
	var p := BuildPurse.new()
	p._station = station
	p._ship = ship
	p._hold = not (is_instance_valid(station) and station.is_inside_tree() and station.is_alive())
	p._also_hold = also_hold and not p._hold
	return p


## The ship's hold, which is always with him (an undo of what it paid).
static func hold(station: Station, ship: Ship) -> BuildPurse:
	var p := of(station, ship)
	p._hold = true
	p._also_hold = false
	return p


func is_hold() -> bool:
	return _hold


func label() -> String:
	if _also_hold:
		return "Storage and hold"
	return "Cargo hold" if _hold else "Station storage"


func _free() -> bool:
	return is_instance_valid(_station) and _station.free_build


func amount(item: String) -> float:
	if _hold:
		return _ship.goods.get(item, 0.0) as float
	return _station.amount(item) + ((_ship.goods.get(item, 0.0) as float) if _also_hold else 0.0)


## What already lies where a refund goes.
func stored(item: String) -> float:
	return (_ship.goods.get(item, 0.0) as float) if _hold else _station.amount(item)


## Whether the next unit of `item` comes out of the ship's hold.
func from_ship(item: String) -> bool:
	return _hold or (_also_hold and _station.amount(item) < 1.0 - 0.0001)


func can_afford(cost: Dictionary) -> bool:
	return short_of(cost) == ""


## The first item that is missing, "Cargo hold: 12 Steel missing"; "" when `cost` can be paid.
func short_of(cost: Dictionary) -> String:
	if _free():
		return ""
	for item: String in Economy.ITEMS:
		var need := (cost.get(item, 0.0) as float) - amount(item)
		if need > 0.0001:
			return "%s: %d %s missing" % [label(), ceili(need - 0.0001), Economy.ITEM_NAME[item] as String]
	return ""


func pay(cost: Dictionary) -> void:
	if _also_hold:
		if _free() or not can_afford(cost):
			return
		for item: String in cost:
			var here := minf(cost[item] as float, _station.amount(item))
			if here > 0.0:
				_station.pay({item: here})
			if (cost[item] as float) - here > 0.0001:
				_ship.take_hold(item, minf((cost[item] as float) - here, _ship.goods.get(item, 0.0) as float))
	elif not _hold:
		_station.pay(cost)
	elif not _free() and can_afford(cost):
		for item: String in cost:
			_ship.take_hold(item, minf(cost[item] as float, amount(item)))   # goods only: ore is left


## Gives `cost` back; returns what arrived, item -> units. The hold takes all of it, even over its size; storage as far
## as there is room. A free purse takes nothing and reports the whole cost.
func refund(cost: Dictionary) -> Dictionary:
	var got := cost.duplicate()
	if _free():
		return got
	if _hold:
		for item: String in cost:
			_ship.give_back(item, cost[item] as float)
		return got
	for item: String in cost:
		got[item] = -stored(item)
	_station.refund(cost)
	for item: String in cost:
		got[item] = clampf((got[item] as float) + stored(item), 0.0, cost[item] as float)
	return got
