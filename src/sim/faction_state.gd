class_name FactionState
extends RefCounted
## One faction's pool in the simulation (docs/plan-faction-sim.md, Data model). Saved inside `FactionSim`.
## JSON shape: system-id keys go out as strings and come back as ints (decision 9).

var id := ""
## Class id -> float count (whole pool incl. garrisons and committed).
var fleet: Dictionary = {}
## Faction credits.
var resources := 0.0
## System id -> power assigned there.
var garrison: Dictionary = {}
## Power out on events.
var committed := 0.0
var start_power := 0.0
var start_systems := 0
## Enemy faction id -> power lost to it since the war began.
var war_losses: Dictionary = {}


## Sum of count x `ClassPower` power over the fleet.
func power() -> float:
	var p := 0.0
	for k: Variant in fleet:
		p += (fleet[k] as float) * (ClassPower.row(str(k), id)["power"] as float)
	return p


## Power not tied to a garrison or an event, never negative.
func strike_power() -> float:
	var g := 0.0
	for k: Variant in garrison:
		g += garrison[k] as float
	return maxf(power() - g - committed, 0.0)


func to_dict() -> Dictionary:
	var fl := {}
	var keys: Array = fleet.keys()
	keys.sort()
	for k: Variant in keys:
		fl[str(k)] = fleet[k] as float
	var ga := {}
	var gk: Array = garrison.keys()
	gk.sort()
	for k: Variant in gk:
		ga[str(k)] = garrison[k] as float
	var wl := {}
	var wk: Array = war_losses.keys()
	wk.sort()
	for k: Variant in wk:
		wl[str(k)] = war_losses[k] as float
	return {"id": id, "fleet": fl, "resources": resources, "garrison": ga, "committed": committed,
		"start_power": start_power, "start_systems": start_systems, "war_losses": wl}


static func from_dict(d: Dictionary) -> FactionState:
	var s := FactionState.new()
	s.id = str(d.get("id", ""))
	for k: Variant in d.get("fleet", {}) as Dictionary:
		s.fleet[str(k)] = (d["fleet"] as Dictionary)[k] as float
	s.resources = d.get("resources", 0.0) as float
	for k: Variant in d.get("garrison", {}) as Dictionary:
		s.garrison[int(str(k))] = (d["garrison"] as Dictionary)[k] as float
	s.committed = d.get("committed", 0.0) as float
	s.start_power = d.get("start_power", 0.0) as float
	s.start_systems = int(d.get("start_systems", 0) as float)
	for k: Variant in d.get("war_losses", {}) as Dictionary:
		s.war_losses[str(k)] = (d["war_losses"] as Dictionary)[k] as float
	return s
