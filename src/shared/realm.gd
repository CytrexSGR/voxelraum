class_name Realm
extends RefCounted
## One owner in the lasting world (docs/plan-server.md, section 5): plain data, no nodes. Saved as one row of
## `state.shared.realms`.

## "local" (him, for good), "agent:ada", "human:<name>": lasting, tied to the token, never a seat number.
var id := ""
var display_name := ""
## "human" | "agent" | "bot"
var kind := "human"
## "" or the realm it belongs to (his own agent: "local").
var patron := ""
## {"class", "seed", "cargo", "pos"}, plus "body" (`GridCodec.body_snapshot`, damage included) when it has one.
var ship: Dictionary = {}
## item -> units delivered since the world began
var tally: Dictionary = {}
## {"from": world time, "units": mined in this hour}
var quota: Dictionary = {}
var seen_unix := 0.0
## {"do", "until"}: the errand a button or the deputy gave, saved.
var asked: Dictionary = {}
## Keys this build does not know, written back as they came.
var more: Dictionary = {}


func to_dict() -> Dictionary:
	var d := more.duplicate(true)
	d.merge({"id": id, "name": display_name, "kind": kind, "patron": patron, "ship": ship.duplicate(true),
		"tally": tally.duplicate(), "quota": quota.duplicate(), "seen_unix": seen_unix, "asked": asked.duplicate()}, true)
	return d


## Null for a row without an id. A value of the wrong type falls back to the default; numbers come back from a save
## as floats, so the ship's cargo (block id -> units) and seed are turned back into what the game uses.
static func from_dict(d: Dictionary) -> Realm:
	if not (d.get("id") is String) or str(d["id"]) == "":
		return null
	var r := Realm.new()
	r.id = str(d["id"])
	for k: Variant in d:
		var v: Variant = d[k]
		match str(k):
			"id":
				pass
			"name":
				r.display_name = v as String if v is String else ""
			"kind":
				r.kind = v as String if v is String else "human"
			"patron":
				r.patron = v as String if v is String else ""
			"ship":
				r.ship = _ship_in(v)
			"tally":
				r.tally = _dict_in(v)
			"quota":
				r.quota = _dict_in(v)
			"seen_unix":
				r.seen_unix = float(v as float) if v is float or v is int else 0.0
			"asked":
				r.asked = _dict_in(v)
			_:
				if v is Dictionary:
					r.more[k] = (v as Dictionary).duplicate(true)
				else:
					r.more[k] = (v as Array).duplicate(true) if v is Array else v
	return r


static func _dict_in(v: Variant) -> Dictionary:
	return (v as Dictionary).duplicate(true) if v is Dictionary else {}


static func _ship_in(v: Variant) -> Dictionary:
	var s := _dict_in(v)
	if s.has("seed"):
		@warning_ignore("unsafe_call_argument")
		s["seed"] = int(s["seed"])
	if s.get("cargo") is Dictionary:
		s["cargo"] = SaveGame._int_keys(s["cargo"] as Dictionary)
	return s
