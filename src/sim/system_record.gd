class_name SystemRecord
extends RefCounted
## Per-system state of the faction simulation (docs/plan-faction-sim.md, Data model). One per galaxy system,
## index = system id; saved inside `FactionSim`.

var id := 0
## The owner's grip, 0..100.
var control := 100.0
## Condition of all NPC stations of the system together, 0..1 (decision 4).
var station_hp := 1.0
## World time of the last owner change.
var flipped_at := -1.0e9
var prev_owner := ""
var last_attack := -1.0e9
## Since game start (bench, UI).
var attacks := 0
var flips := 0


func to_dict() -> Dictionary:
	return {"id": id, "control": control, "station_hp": station_hp, "flipped_at": flipped_at,
		"prev_owner": prev_owner, "last_attack": last_attack, "attacks": attacks, "flips": flips}


static func from_dict(d: Dictionary) -> SystemRecord:
	var r := SystemRecord.new()
	r.id = int(d.get("id", 0) as float)
	r.control = d.get("control", 100.0) as float
	r.station_hp = d.get("station_hp", 1.0) as float
	r.flipped_at = d.get("flipped_at", -1.0e9) as float
	r.prev_owner = str(d.get("prev_owner", ""))
	r.last_attack = d.get("last_attack", -1.0e9) as float
	r.attacks = int(d.get("attacks", 0) as float)
	r.flips = int(d.get("flips", 0) as float)
	return r
