class_name EconSiteDef
extends RefCounted
## One economy site (docs/plan-economy.md, Decision 2): a system with a non-wreck station or a mining belt, or a player
## base with a trade port (kind "home", E4). Plain data built by `EconSites.build`, never saved (rebuilt from the galaxy,
## the owners and the frozen balance factors). Node-free (MP10).

## System id for a world site; E4 gives a home site its own id range.
var sid := 0
## Faction id, "" for independent, or the base id of a home site.
var owner := ""
## "mine", "hub", "core", "post" or "home".
var kind := "post"
## Non-wreck stations of the system (habitat eats are per station).
var stations := 0
## Production lines: {"item": String, "rate_h": float (scaled output per game hour at full station_hp),
## "raw_h": float (before the balance factor), "in": {item: units per unit of output}, "grp": String (owner group that
## runs the line; the site owner except for Lumen's gallery lines), "role": String}.
var lines: Array[Dictionary] = []
## Supplies the crew eats per game hour (fixed, not scaled; Decision 3 "crew rule").
var crew_h := 0.0
## Other eats {item: rate_h}: habitat, yard (garrison from E3). Fixed, not scaled.
var eats: Dictionary = {}
## Player outlet {item: rate_h}; excluded from the balance demand and from the targets.
var export: Dictionary = {}
## Per item the site holds: stock level it aims for, ceiling, and one shipment's size.
var targets: Dictionary = {}
var caps: Dictionary = {}
var loads: Dictionary = {}
## Simultaneous dock slots (one per non-wreck station; E1 reads it).
var slots := 0


## The line that makes `item`, first match; {} when the site does not make it.
func line_of(item: String) -> Dictionary:
	for l in lines:
		if (l["item"] as String) == item:
			return l
	return {}


## Output units per hour of `item` over all lines.
func made_rate(item: String) -> float:
	var r := 0.0
	for l in lines:
		if (l["item"] as String) == item:
			r += l["rate_h"] as float
	return r


## Units per hour the site consumes of `item` (eats and line inputs; crew supplies included, export not).
func eaten_rate(item: String) -> float:
	var r := eats.get(item, 0.0) as float
	if item == Economy.SUPPLIES:
		r += crew_h
	for l in lines:
		r += (l["rate_h"] as float) * ((l["in"] as Dictionary).get(item, 0.0) as float)
	return r


## Units per hour of `item` the site can ship out: line output minus its own use (negative for a net consumer).
func surplus_rate(item: String) -> float:
	return made_rate(item) - eaten_rate(item)


## Expected dispatch interval in hours of a made item, `load / surplus rate`; INF when the site makes the item but
## has no surplus of it (it never dispatches it), -1 when it does not make it.
func dispatch_interval(item: String) -> float:
	if made_rate(item) <= 0.0:
		return -1.0
	var sur := surplus_rate(item)
	return (loads.get(item, 0.0) as float) / sur if sur > 1.0e-9 else INF


## Items the site holds stock of, in `Economy.ITEMS` order.
func items() -> Array[String]:
	var out: Array[String] = []
	for it in Economy.ITEMS:
		if targets.has(it):
			out.append(it)
	return out


## One shipment of an item whose basis (the made target, else the target) is `basis`, before the surplus limit.
static func load_of(basis: float) -> float:
	var tu := Tuning.g()
	return clampf(roundf(0.5 * basis), tu.econ_load_floor, tu.econ_load)


## Fills `targets`, `caps` and `loads` from the lines and eats (Decision 2): target = rate x econ_buffer_h for made
## items, rate x econ_need_h for eaten items and line inputs (the larger when both); cap = max(econ_cap_mult x target,
## target + 2 x load); load = clamp(round(0.5 x basis), econ_load_floor, econ_load) with basis the made target (the
## target itself for an item the site only eats). A made item with a surplus (output minus own use) ships at most
## floor(surplus x econ_need_h) per load, so the dispatch interval load / surplus stays under econ_need_h (down to the
## floor of 1 unit; a surplus under floor / econ_need_h is too thin for that and `EconSites.balance_report` counts it).
func finish() -> void:
	var tu := Tuning.g()
	targets = {}
	caps = {}
	loads = {}
	for it in Economy.ITEMS:
		var t := maxf(made_rate(it) * tu.econ_buffer_h, eaten_rate(it) * tu.econ_need_h)
		if t <= 0.0:
			continue
		# A shipment this site sends is half of what it makes in a buffer; for an item it does not make, half its target.
		var basis := made_rate(it) * tu.econ_buffer_h if made_rate(it) > 0.0 else t
		var ld := load_of(basis)
		var sur := surplus_rate(it)
		if made_rate(it) > 0.0 and sur > 0.0:
			ld = clampf(minf(ld, floorf(sur * tu.econ_need_h + 1.0e-9)), tu.econ_load_floor, tu.econ_load)
		targets[it] = t
		loads[it] = ld
		caps[it] = maxf(tu.econ_cap_mult * t, t + 2.0 * ld)
