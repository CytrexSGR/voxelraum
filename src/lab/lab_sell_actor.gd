class_name LabSellActor
extends LabActor
## `player_sell` event of the lab (docs/plan-sandbox.md, Decision B): each tick it sells `units_h x dt_h` of `item` through
## `Market.apply(state, entry, item, units, "lab")`, so the hub's export row takes its share first and only the rest reaches
## `EconSim.trade`, exactly as a player's sale; a negative `units_h` buys. Records `asked` and `taken` (units, absolute): `taken` is
## what the export row absorbed plus what the site stock actually changed by (the economy's `traded` ledger), so a purchase
## from an empty shelf or a refused sale shows as `taken < asked`. Deliberate exception to plan-economy Decision 13 item 2: a lab
## actor is a harness in a lab world, not a player, and uses the one write path a command ends in.

var event_id := ""
var entry: Dictionary = {}
var item := ""
var units_h := 0.0
var at_s := 0.0
var until_s := INF
var asked := 0.0
var taken := 0.0
## Units the export row took, and units that went into (or came out of) the site stock; `taken` is their sum.
var export_taken := 0.0
var stock_taken := 0.0


func _init(id: String, station_entry: Dictionary, item_id: String, units_per_h: float, from_s: float, to_s: float) -> void:
	event_id = id
	entry = station_entry
	item = item_id
	units_h = units_per_h
	at_s = from_s
	until_s = to_s


func on_econ_tick(w: LabWorld, now: float) -> void:
	if now < at_s or now >= until_s:
		return
	var units := units_h * w.tick_s / 3600.0
	var econ := w.state.sim.econ
	var traded0 := ((econ.ledger()[item] as Dictionary)["traded"] as float)
	var room := Market.export_room(w.state, entry, item) if units > 0.0 else 0.0
	Market.apply(w.state, entry, item, units, "lab")
	var traded1 := ((econ.ledger()[item] as Dictionary)["traded"] as float)
	asked += absf(units)
	var via_export := minf(units, room) if units > 0.0 else 0.0
	export_taken += via_export
	stock_taken += absf(traded1 - traded0)
	taken = export_taken + stock_taken


func describe() -> Dictionary:
	return {"asked": asked, "taken": taken, "export_taken": export_taken, "stock_taken": stock_taken, "item": item,
		"units_h": units_h, "station": entry.get("id", "") as String}
