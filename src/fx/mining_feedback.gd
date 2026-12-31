class_name MiningFeedback
extends Node
## What the player sees and hears of his own mining (docs/plan-mining-feedback.md): the ore flying into the ship (`OreStream`),
## the sum and the aim label at the crosshair (`MiningReadout`), and the note when the station has taken the ore. Main makes
## one and keeps `set_ship` on the player's ship; NPC ships are never connected.

## One unit of the player's mined ore went into the hold.
signal stored

var stream: OreStream
var readout: MiningReadout
## "ore" sounds played so far, for the test.
var sounds := 0

var _ship: Ship
var _sfx: Sfx
var _events: WorldEvents
var _panel: StationPanel
var _sound_wait := 0.0
var _moved: Dictionary = {}  ## item -> units the running unload has taken
var _idle := 0.0  ## seconds since the running unload last moved ore
var _rng := RandomNumberGenerator.new()


## "Unloaded: 43 Iron ore, 15 Crystal ore" from item -> units, in `Economy.ITEMS` order; "" when there is nothing to say.
static func unload_text(moved: Dictionary) -> String:
	var parts: Array[String] = []
	for item: String in Economy.ITEMS:
		var n := roundi(moved.get(item, 0.0) as float)
		if n > 0:
			parts.append("%d %s" % [n, Economy.ITEM_NAME[item] as String])
	return "Unloaded: " + ", ".join(parts) if not parts.is_empty() else ""


## The readout goes under `hud_parent` (the HUD). `sfx`, `events` and `panel` may be null.
func setup(hud_parent: Node, sfx: Sfx, events: WorldEvents, panel: StationPanel) -> void:
	_sfx = sfx
	_events = events
	_panel = panel
	stream = OreStream.new()
	add_child(stream)
	stream.arrived.connect(_on_arrived)
	readout = MiningReadout.new()
	readout.name = "MiningReadout"
	hud_parent.add_child(readout)
	if events != null:
		events.system_left.connect(func(_id: int) -> void: clear())
		events.docked.connect(func(_id: String) -> void: clear())
		events.undocked.connect(func(_id: String) -> void: _finish_unload())


func set_ship(s: Ship) -> void:
	if is_instance_valid(_ship) and _ship != s and _ship.ore_mined.is_connected(_on_ore):
		_ship.ore_mined.disconnect(_on_ore)
		_ship.salvaged.disconnect(_on_salvage)
		_ship.salvage_found.disconnect(_on_found)
	_ship = s
	if s != null and not s.ore_mined.is_connected(_on_ore):
		s.ore_mined.connect(_on_ore)
		s.salvaged.connect(_on_salvage)
		s.salvage_found.connect(_on_found)
	stream.ship = s
	readout.ship = s
	clear()


## Drops the chunks in the air and the lines at the crosshair.
func clear() -> void:
	stream.clear()
	readout.clear()


func _on_ore(block_id: int, pos: Vector3, normal: Vector3, was_stored: bool) -> void:
	if not was_stored:
		readout.hold_full()
		return
	stream.spawn(block_id, pos, normal)
	readout.add(block_id)
	stored.emit()


## Goods cut out of a wreck: shown like mined ore, as hull chunks flying in.
func _on_salvage(item: String, units: float, pos: Vector3, normal: Vector3) -> void:
	stream.spawn(Blocks.HULL, pos, normal)
	readout.add_goods(item, roundi(units))
	stored.emit()


func _on_found(text: String) -> void:
	if _events != null:
		_events.notify.emit(text, WorldEvents.Level.INFO, "")


func _on_arrived(_block_id: int, _units: int) -> void:
	readout.flash_cargo()
	if _sound_wait > 0.0:
		return
	var t := Tuning.g()
	_sound_wait = t.mine_sound_gap_s
	sounds += 1
	if _sfx != null:
		_sfx.play("ore", t.mine_sound_db, 1.0 + _rng.randf_range(-t.mine_sound_pitch, t.mine_sound_pitch))


## Call around `Station.unload` with the hold (block id -> units) before and after.
func note_unloaded(before: Dictionary, after: Dictionary) -> void:
	for id: int in before:
		var item: String = Economy.ORE_ITEM.get(id, "")
		var n := (before[id] as float) - (after.get(id, 0.0) as float)
		if item != "" and n > 0.0:
			_moved[item] = (_moved.get(item, 0.0) as float) + n
			_idle = 0.0


func _finish_unload() -> void:
	var text := unload_text(_moved)
	if text != "":
		var items: Array[String] = []
		for item: String in _moved:
			if roundi(_moved[item] as float) > 0:
				items.append(item)
		if _panel != null:
			_panel.light_up(items)
		if _events != null:
			_events.notify.emit(text, WorldEvents.Level.INFO, "")
	_moved.clear()


func _process(delta: float) -> void:
	advance(delta)


func advance(delta: float) -> void:
	_sound_wait = maxf(_sound_wait - delta, 0.0)
	if not _moved.is_empty():
		_idle += delta
		if _idle >= Tuning.g().unload_note_gap_s:
			_finish_unload()
