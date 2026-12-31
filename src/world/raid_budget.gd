class_name RaidBudget
extends RefCounted
## How strong a pirate raid is (plan Builder 1, P7). One number, the budget, in raider power (1.0 = one pirate raider,
## 1600 hp and 40 dps, the unit of `ClassPower`). It grows with the game time and with the worth of the base, is capped,
## and is split into a class mix. The live director spawns the mix and the away resolution (`RaidSim`) fights the same
## mix, so a raid is the same raid whether the player watches or not. Knobs: Tuning group "Raid".

## Pirate classes a raid is built from, strongest first (power from `ClassPower`, faction "pirates").
const HEAVY: Array[String] = ["frigate", "corvette", "fighter"]
const FACTION := "pirates"

static var _value: PackedFloat32Array = PackedFloat32Array()
static var _priced: Array[int] = []


static func _load_values() -> void:
	if not _priced.is_empty():
		return
	_value.resize(256)
	for k: Variant in Economy.COST:
		var id := k as int
		var v := Economy.value_cr(Economy.cost_of(id))
		if id >= 0 and id < 256 and v > 0.0:
			_value[id] = v
			_priced.append(id)


## Credit worth of what is built on `body`: every placed block at the base price of its cost (a module counts once, on
## its anchor; the filler cells carry no price). Free: the core, rock, ores, pirate blocks.
static func worth(body: VoxelBody) -> float:
	if body == null or not is_instance_valid(body) or body.grid == null:
		return 0.0
	_load_values()
	var cells := body.grid.cells
	var total := 0.0
	for id in _priced:
		var n := cells.count(id)
		if n > 0:
			total += float(n) * _value[id]
	return total


## True while raids stay at the grace budget: the first `raid_grace_s` of a new game and `grace_until` (game time, set
## after loading an old save).
static func in_grace(game_time: float, grace_until: float) -> bool:
	return game_time < Tuning.g().raid_grace_s or game_time < grace_until


## Budget of a raid that warns at game time `game_time` against a base worth `worth_cr`.
static func budget(game_time: float, worth_cr: float, grace_until := -1.0) -> float:
	var t := Tuning.g()
	if in_grace(game_time, grace_until):
		return t.raid_grace_budget
	var b := t.raid_budget_start + t.raid_budget_per_h * game_time / 3600.0
	b += t.raid_budget_per_10k * maxf(worth_cr - t.raid_worth_free, 0.0) / 10000.0
	return clampf(b, t.raid_grace_budget, t.raid_budget_cap)


## Power of one ship of `class_id` (a raider is 1.0).
static func power_of(class_id: String) -> float:
	if class_id == ClassPower.RAIDER:
		return 1.0
	return ClassPower.row(class_id, FACTION)["power"] as float


## The class mix of a raid of `budget`: {class id: count}, always at least one raider. Greedy and deterministic: while
## budget is left, the strongest class that takes at most `raid_heavy_share` of what is left, else a raider; at most
## `raid_max_ships` ships.
static func plan(budget_value: float) -> Dictionary:
	var t := Tuning.g()
	var force := {}
	var left := budget_value
	var ships := 0
	var powers := {}
	for c in HEAVY:
		powers[c] = power_of(c)
	while ships < t.raid_max_ships and (left >= t.raid_min_fill or ships == 0):
		var pick := ClassPower.RAIDER
		for c in HEAVY:
			var p := powers[c] as float
			if p > 0.0 and p <= left * t.raid_heavy_share:
				pick = c
				break
		force[pick] = (force.get(pick, 0) as int) + 1
		left -= power_of(pick)
		ships += 1
	return force


## Summed power of a force ({class: count}).
static func strength(force: Dictionary) -> float:
	var total := 0.0
	for k: Variant in force:
		total += float(force[k] as int) * power_of(str(k))
	return total


static func ships(force: Dictionary) -> int:
	var n := 0
	for k: Variant in force:
		n += force[k] as int
	return n


## "2 fighters + 3 raiders, strength 5.2" (strongest class first).
static func text(force: Dictionary) -> String:
	var parts: Array[String] = []
	var order: Array[String] = []
	order.assign(HEAVY)
	order.append(ClassPower.RAIDER)
	for c in order:
		var n := force.get(c, 0) as int
		if n > 0:
			parts.append("%d %s%s" % [n, c, "" if n == 1 else "s"])
	return "%s, strength %.1f" % [" + ".join(parts), strength(force)]
