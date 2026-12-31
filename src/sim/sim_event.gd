class_name SimEvent
extends RefCounted
## One planned, running or finished happening of the faction simulation (docs/plan-faction-sim.md, Data model).

enum Kind { PIRATE_RAID, BORDER_ATTACK, COUNTER, NEST_STRIKE, EXPAND, HOME_RAID, HOME_SIEGE }
enum Phase { PLANNED, WARNED, ACTIVE, LIVE, DONE }
const KIND_NAME: Array[String] = ["Pirate raid", "Border attack", "Counter-attack", "Nest strike", "Expansion",
	"Raid on your station", "Siege of your station"]

var id := 0
var kind := 0
## Faction id.
var attacker := ""
## Owner of the target when planned; "" independent; "player" for the home.
var defender := ""
## Staging system (the gate the attackers use).
var from_system := -1
var target := -1
var t_plan := 0.0
## Notification time.
var t_warn := 0.0
## Attackers arrive.
var t_start := 0.0
## Set when resolved.
var t_end := 0.0
## Class id -> int count; pirates of a home raid: {"raider": n}.
var force: Dictionary = {}
var power := 0.0
var phase := 0
## RaidSim battle state while ACTIVE off-screen (kept JSON-clean by RaidSim).
var battle: Dictionary = {}
## Battle result plus applied consequences {"win", "flipped", "station_dmg", ...}.
var result: Dictionary = {}
var player_present := false
var player_kills := 0


func is_home() -> bool:
	return kind == Kind.HOME_RAID or kind == Kind.HOME_SIEGE


## "Cranefolk attack Vael Theta (Salvagers)". `g` supplies the system name; without it the id is printed.
func label(g: Galaxy = null, home := "your station") -> String:
	var where := "system %d" % target
	if g != null and g.get_system(target) != null:
		where = g.get_system(target).name
	var att := _faction_name(attacker)
	var def := _faction_name(defender)
	var tail := "" if defender == "" or defender == "player" else " (%s)" % def
	match kind:
		Kind.PIRATE_RAID:
			return "Pirates raid %s%s" % [where, tail]
		Kind.BORDER_ATTACK:
			return "%s attack %s%s" % [att, where, tail]
		Kind.COUNTER:
			return "%s counter-attack %s%s" % [att, where, tail]
		Kind.NEST_STRIKE:
			return "%s strike the nest at %s" % [att, where]
		Kind.EXPAND:
			return "%s expand into %s" % [att, where]
		Kind.HOME_RAID:
			return "Pirates raid %s" % home
		Kind.HOME_SIEGE:
			return "%s besiege %s" % [att, home]
	return KIND_NAME[clampi(kind, 0, KIND_NAME.size() - 1)]


static func _faction_name(faction_id: String) -> String:
	var f := Factions.get_def(faction_id)
	return f.display_name if f != null else faction_id.capitalize()


func to_dict() -> Dictionary:
	var fo := {}
	var keys: Array = force.keys()
	keys.sort()
	for k: Variant in keys:
		fo[str(k)] = force[k]
	return {"id": id, "kind": kind, "attacker": attacker, "defender": defender, "from_system": from_system,
		"target": target, "t_plan": t_plan, "t_warn": t_warn, "t_start": t_start, "t_end": t_end, "force": fo,
		"power": power, "phase": phase, "battle": battle.duplicate(true), "result": result.duplicate(true),
		"player_present": player_present, "player_kills": player_kills}


static func from_dict(d: Dictionary) -> SimEvent:
	var e := SimEvent.new()
	e.id = int(d.get("id", 0) as float)
	e.kind = int(d.get("kind", 0) as float)
	e.attacker = str(d.get("attacker", ""))
	e.defender = str(d.get("defender", ""))
	e.from_system = int(d.get("from_system", -1) as float)
	e.target = int(d.get("target", -1) as float)
	e.t_plan = d.get("t_plan", 0.0) as float
	e.t_warn = d.get("t_warn", 0.0) as float
	e.t_start = d.get("t_start", 0.0) as float
	e.t_end = d.get("t_end", 0.0) as float
	for k: Variant in d.get("force", {}) as Dictionary:
		e.force[str(k)] = int((d["force"] as Dictionary)[k] as float)
	e.power = d.get("power", 0.0) as float
	e.phase = int(d.get("phase", 0) as float)
	e.battle = FactionSim.restore_keys(d.get("battle", {}) as Dictionary) as Dictionary
	e.result = FactionSim.restore_keys(d.get("result", {}) as Dictionary) as Dictionary
	e.player_present = d.get("player_present", false) as bool
	e.player_kills = int(d.get("player_kills", 0) as float)
	return e
