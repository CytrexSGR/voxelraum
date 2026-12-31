extends RefCounted
## Fake data of the Parts tab for test_parts_tab and for pictures: what `PartsTab.data` would give once the shop, the
## fitting and the workshop are there. Change the fields, then `data()` gives them.

var home := false
var shop_open := false
var credits := 12500
var room := 80.0
var mounts: Array[Dictionary] = []
var hold := {"cannon_m:3:rapid": 1, "cannon_m:1:long": 3, "cannon_m:0:standard": 1, Economy.PIRATE_TECH: 4}
var storage := {"cannon_m:3:rapid": 2, "shield_m:1:quick": 1, "shield_m:2:deep": 1, Economy.RELIC_CORE: 1}
var shelf: Array[Dictionary] = [
	{"id": "cannon_m:0:standard", "price": 480, "left": 3, "why": ""},
	{"id": "cannon_m:1:rapid", "price": 1200, "left": 2, "why": ""},
	{"id": "shield_m:2:deep", "price": 3800, "left": 1, "why": "Needs friendly standing"},
	{"id": "laser_l:1:focus", "price": 21000, "left": 1, "why": ""}]
var plans: Array[Dictionary] = [{"id": "shield_m:2:deep", "price": 9600, "why": ""},
	{"id": "shield_m:2:quick", "price": 9600, "why": "Needs allied standing"}]
var known: Array[String] = ["cannon_m:0:standard", "cannon_m:1:long", "cannon_m:2:heavy", "shield_m:0:standard", "shield_m:1:deep",
	"thruster_m:1:sprint", "cargo_m:1:large", "mining_laser:1:deep"]
var jobs: Array[Dictionary] = [{"id": "cannon_m:1:long", "left_s": 30.0, "total_s": 60.0},
	{"id": "shield_m:2:deep", "left_s": 100.0, "total_s": 120.0}, {"id": "cannon_m:0:standard", "left_s": 20.0, "total_s": 20.0}]
var stock := {Economy.ALLOY: 12.0, Economy.PARTS: 90.0, Economy.STEEL: 400.0, Economy.CRYSTAL: 60.0, Economy.ELECTRONICS: 4.0,
	Economy.TITANIUM: 0.0, Economy.PIRATE_TECH: 2.0}


func _init() -> void:
	var on: Array[String] = ["", "", "cannon_m:1:long", "cannon_m:2:heavy"]
	for i in on.size():
		mounts.append({"cell": Vector3i(i, 0, 0), "block": Blocks.CANNON_M, "base_ids": ["cannon_m"], "item": on[i], "label": "Cannon M"})
	for i in 2:
		mounts.append({"cell": Vector3i(i, 1, 0), "block": Blocks.SHIELD_M, "base_ids": ["shield_m"], "item": "", "label": "Shield M"})
	mounts.append({"cell": Vector3i(0, 2, 0), "block": Blocks.THRUSTER_M, "base_ids": ["thruster_m"], "item": "thruster_m:1:sprint", "label": "Thruster M"})


## A long list, for scrolling.
func many_known() -> void:
	for base in Items.bases():
		known.append(Items.make_id(base, 0))


func data(_tab: PartsTab) -> Dictionary:
	var numbers := {"dps": 400.0, "mining": 0.0, "shield": 800.0, "shield_regen": 20.0, "thrust": 1600.0, "goods_cap": 450.0,
		"ore_cap": 1800.0, "mass": 5200.0}
	return {"home": home, "shop_open": shop_open, "hold": hold.duplicate(), "storage": storage.duplicate() if home else {},
		"mounts": mounts, "numbers": numbers,
		"fitting": func(cell: Vector3i) -> Array[String]:
			var out: Array[String] = []
			for m in mounts:
				if m["cell"] == cell:
					var all: Dictionary = hold.duplicate()
					if home:
						all.merge(storage)
					for id: String in all:
						if Items.is_item(id) and (m["base_ids"] as Array).has(Items.parse(id)["base"]):
							out.append(id)
			out.sort_custom(func(a: String, b: String) -> bool: return (Items.parse(a)["tier"] as int) > (Items.parse(b)["tier"] as int))
			return out,
		"preview": func(_cell: Vector3i, _id: String) -> Dictionary:
			var after := numbers.duplicate()
			after["dps"] = 440.0
			after["mass"] = 5260.0
			return after,
		"credits": credits, "room": room, "plans_known": [], "shelf": shelf, "plans": plans,
		"sell_price": func(id: String) -> int: return ({"cannon_m:0:standard": 100, "cannon_m:1:long": 300}.get(id, 3000)) as int,
		"known": known, "jobs": jobs, "benches": 2,
		"amount": func(item: String) -> float: return stock.get(item, 0.0) as float,
		"problem": func(id: String) -> String:
			var bill := Items.bill(id)
			for item: String in bill:
				if (stock.get(item, 0.0) as float) < (bill[item] as float):
					return "Not enough goods"
			return "",
		"seconds": func(id: String) -> float: return [20.0, 60.0, 120.0, 180.0, 240.0][Items.parse(id)["tier"] as int] as float,
		"taken": func(_id: String) -> int: return 2}
