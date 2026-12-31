class_name MiningRig
extends RefCounted
## The mining rig (docs/plan-sandbox-5-outposts.md): digs the ores of its system into the station's own storage by the
## clock, at home and at an outpost. It takes nothing from the rocks. The station holds what one rig digs there
## (`Station.rig_field`: storage item -> units an hour) and calls `dig` with its factories, so a station that is away
## works on the same path.

## Units of ore an hour of one rig, split evenly over the kinds of its system.
const RATE := 120.0
## Rings 0 and 1 hold only iron and crystal, the cheap kinds: the rig works through them faster.
const INNER_RATE := 170.0
## A mining belt is a dense field.
const BELT_MULT := 2.0
## His home is no mining claim.
const HOME_RATE := 60.0
## A kind is dug no further than this many units in storage.
const STOCK_CAP := 3000.0
## Rigs of one station that dig.
const USEFUL := 2


## Units of ore an hour of one rig in this system, all kinds together.
static func rate_of(info: SystemInfo) -> float:
	if info.type == SystemInfo.Type.HOME:
		return HOME_RATE
	var rate := INNER_RATE if info.ring <= 1 else RATE
	return rate * BELT_MULT if info.type == SystemInfo.Type.MINING_BELT else rate


## What one rig digs there: storage item -> units an hour, the ores of the ring in the order of its table.
static func split_of(info: SystemInfo) -> Dictionary:
	var ores := SystemContent.ores_for_ring(info.ring)
	var each := rate_of(info) / float(ores.size())
	var out: Dictionary = {}
	for block: int in ores:
		out[Economy.ORE_ITEM[block]] = each
	return out


static func rigs_of(st: Station) -> int:
	return mini(st.block_count(Blocks.MINING_RIG), USEFUL)


static func _cap(st: Station) -> float:
	return minf(STOCK_CAP, st.capacity())


static func dig(st: Station, delta: float) -> void:
	var rigs := rigs_of(st)
	if rigs <= 0:
		return
	var cap := _cap(st)
	for item: String in st.rig_field:
		var have := st.amount(item)
		if have < cap:
			st.storage[item] = minf(have + (st.rig_field[item] as float) * float(rigs) * delta / 3600.0, cap)


## The readout of the station's rigs, "" without one: "Mining rig: +60 iron, +60 crystal an hour".
static func line(st: Station) -> String:
	var rigs := rigs_of(st)
	if rigs <= 0 or st.rig_field.is_empty():
		return ""
	var cap := _cap(st)
	var parts: Array[String] = []
	var digging := false
	for item: String in st.rig_field:
		var title := Economy.item_name(item).to_lower().trim_suffix(" ore")
		if st.amount(item) >= cap - 0.001:
			parts.append(title + " full")
		else:
			parts.append("+%d %s" % [roundi((st.rig_field[item] as float) * float(rigs)), title])
			digging = true
	if not digging:
		return "Mining rig: storage full"
	return "Mining rig: %s an hour" % ", ".join(parts)
