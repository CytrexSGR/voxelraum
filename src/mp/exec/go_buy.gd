class_name GoBuyExec
extends GoSellExec
## `go_buy {item, units = 0 (as many as stock, credits and hold allow), max_price = 0 (any), station}`: the walk of
## `go_sell` with the `buy` command; `max_price` is the most credits the batch may cost (as for `buy`). "ore" is not an
## item to buy here.


func _cmd() -> String:
	return "buy"


func _items_of(item: String) -> Array:
	return [item] if item != "ore" and Economy.ITEMS.has(item) else []


func _trade_args(ctx: AutopilotCtx, it: Intent, item: String) -> Dictionary:
	if (it.scratch["units"] as float) > 0.0:
		return {}   # one batch per order
	var args := {"item": item, "station": it.scratch["sid"] as String}
	var want := it.args.get("units", 0.0) as float
	if want > 0.0:
		args["units"] = want
	var limit := it.args.get("max_price", 0) as int
	if limit > 0:
		args["max_price"] = limit
	return args
