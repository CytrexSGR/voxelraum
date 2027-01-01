class_name LoreRadio
extends Node
## Some seconds after the player arrives in a system, its owner is heard on the radio (`Lore`, docs/lore.md): at most one line in
## GAP_S of play, none while somebody shoots at him, at home, or where the game keeps no records.

const WAIT_S := 14.0
const GAP_S := 240.0
const NAMES := {"pirates": "Pirates"}

var main: Main
var _wait := -1.0
var _quiet := 0.0


func _ready() -> void:
	main.events.system_entered.connect(func(_id: int) -> void: _wait = WAIT_S)


func _physics_process(delta: float) -> void:
	_quiet = maxf(_quiet - delta, 0.0)
	if _wait < 0.0:
		return
	_wait -= delta
	if _wait < 0.0 and _quiet <= 0.0:
		say()


## The faction that speaks here, "" for none: the first station's that stands and is not the player's own.
func speaker() -> String:
	for ns: NpcStation in main.system.npc_stations():
		if ns.kind == NpcStation.Kind.WRECK or ns.kind == NpcStation.Kind.OWN or ns.faction_id == "":
			continue
		return "pirates" if ns.kind == NpcStation.Kind.NEST else ns.faction_id
	return ""


func say() -> bool:
	if StartScreen.title_open or not Ambitions.active(main) or main.docked_at != "" or main.hud == null:
		return false
	var who := speaker()
	var id := Lore.next_radio(main.state, who) if who != "" else ""
	if id == "":
		return false
	_quiet = GAP_S
	# Kept with the newest time, so that lines heard before come round in turn.
	(main.state.finds.get_or_add(Lore.KEY, {}) as Dictionary)[id] = main.state.world_time
	main.hud.tell("%s, on the radio: %s" % [NAMES.get(who, GalaxyMap.faction_name(who)), Lore.text_of(id)])
	return true
