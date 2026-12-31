class_name WarlordWatch
extends Node
## The warlords in the world (docs/plan-sandbox-7-plunder.md, "Warlords"): their ships in the system the player is in,
## the toll, the death, and what gets noted about where they are. `Main` adds it in a campaign of one's own, as
## "WarlordWatch". Who and where is `Warlords`'.

## CALM: he has not seen the player. DEMAND: the minute to pay runs. PAID: he lets him pass. HOSTILE: he attacks.
enum Mood { CALM, DEMAND, PAID, HOSTILE }

const TICK_S := 0.5
## Patrol: this close to a waypoint he turns for the other one.
const WAYPOINT_M := 150.0
## He is not put closer to the player than this.
const KEEP_OFF_M := 1500.0
## His lair's station from here when he is at home, both sides of it.
const HOME_A := Vector3(320.0, 70.0, 180.0)
const HOME_B := Vector3(-260.0, -40.0, 330.0)
## To which sides of him the escorts fly (`_wing`).
const WING: Array[Vector3] = [Vector3(70, 10, 40), Vector3(-70, -10, 40), Vector3(0, 35, 100), Vector3(0, -35, -90)]
## A truce is a grace without an end.
const FOR_EVER := 1.0e9
const LABEL := "WarlordLabel"


## One warlord in the player's system.
class Party:
	var w: Dictionary
	var prep: ShipPrep
	var bps: Array = []
	var ships: Array[Ship] = []   # his first
	var ais: Array[PirateAI] = []
	var mood: int = Mood.CALM
	var left_s := 0.0
	var points: Array[Vector3] = []
	var point := 0
	var lead: Ship
	var label: Label3D


## Off: the ships are built at once on the main thread (tests).
var use_worker := true

var _main: Main
var _space: SystemSpace
var _parties: Dictionary = {}   # slot -> Party
var _t := 0.0
var _step := -1
var _system := -1


static func of(m: Main) -> WarlordWatch:
	return m.get_node_or_null("WarlordWatch") as WarlordWatch if m != null else null


func _init(m: Main = null) -> void:
	_main = m
	name = "WarlordWatch"


func _ready() -> void:
	if _main.events != null:
		_main.events.ship_destroyed.connect(_on_ship_destroyed)
		_main.events.system_left.connect(_on_system_left)
	if _main.combat != null:
		_main.combat.hit_landed.connect(_on_hit)


func _exit_tree() -> void:
	_clear()


## The slot whose toll is being asked, -1 for none.
func demand_slot() -> int:
	for slot: int in _parties:
		if (_parties[slot] as Party).mood == Mood.DEMAND:
			return slot
	return -1


func mood_of(slot: int) -> int:
	return (_parties[slot] as Party).mood if _parties.has(slot) else Mood.CALM


## The ships of `slot` in this system that are still there, his own first.
func ships_of(slot: int) -> Array[Ship]:
	var out: Array[Ship] = []
	if _parties.has(slot):
		for v: Variant in (_parties[slot] as Party).ships:
			if is_instance_valid(v) and (v as Ship).alive and not (v as Ship).is_queued_for_deletion():
				out.append(v as Ship)
	return out


## Pays the toll that is asked for. "" when done, else why not; nothing is taken then.
func pay() -> String:
	var slot := demand_slot()
	if slot < 0:
		return "No warlord is asking for a toll."
	var why := Warlords.pay(_main.state, slot)
	if why != "":
		return why
	var p := _parties[slot] as Party
	p.mood = Mood.PAID
	_say("%s: \"Paid. Fly on.\"" % p.w["name"], WorldEvents.Level.INFO)
	_show_label(p)
	return ""


func _say(text: String, level: int) -> void:
	if _main.events != null:
		_main.events.notify.emit(text, level, "")


func _physics_process(delta: float) -> void:
	if _main.state == null or ShipCommands.refusal(_main) != "":
		return
	for slot: int in _parties.keys():
		_act(_parties[slot] as Party, delta)
	_t -= delta
	if _t <= 0.0:
		_t = TICK_S
		_tick()
	_spawn_next()


func _process(_delta: float) -> void:
	for p: Party in _parties.values():
		if p.label != null and is_instance_valid(p.label) and is_instance_valid(p.lead) and p.lead.is_inside_tree():
			p.label.global_position = p.lead.get_global_transform_interpolated() * p.lead.to_local(p.lead.com_world()) \
					+ Vector3.UP * (p.lead.length_m() * 0.35 + 5.0)


## Notes what the player learns, and brings in or sends off whoever moved.
func _tick() -> void:
	var state := _main.state
	var step := floori(state.world_time / Warlords.STEP_S)
	var moved := _step >= 0 and step != _step
	_step = step
	if state.current_system != _system:
		if _system >= 0:
			Warlords.leave(state)
		_system = state.current_system
		_clear()
	if _main.system != _space:
		_clear()
		_space = _main.system
	Warlords.observe(state, moved)
	if _space == null or not is_instance_valid(_space) or _system == state.galaxy.home_id:
		return
	var here := {}
	for w in Warlords.at(state, _system, state.world_time):
		here[w["slot"]] = w
	for slot: int in _parties.keys():
		var p := _parties[slot] as Party
		var stays: bool = here.has(slot) and (here[slot] as Dictionary)["life"] == p.w["life"]
		# Who is in a fight stays until the player leaves it.
		if not stays and p.mood != Mood.HOSTILE:
			_send_off(slot)
	for slot: int in here:
		if not _parties.has(slot):
			_prepare(here[slot] as Dictionary)


func _prepare(w: Dictionary) -> void:
	var slot := w["slot"] as int
	var p := Party.new()
	p.w = w
	p.mood = Mood.PAID if Warlords.paid(_main.state, slot) else Mood.CALM
	# What the worker reads must be there before it starts.
	Fleet.warm_up()
	Items.blocks()
	var n := 1 + (w["escorts"] as int)
	var kit := Fleet.kit_of("pirates", 1)
	var layers := FactionKits.get_kit(kit).role_layer()
	var work := func() -> Array:
		var out: Array = []
		for k in n:
			var bp := Warlords.blueprint(w, k)
			ShipPrep.hull(bp, kit, layers)
			out.append(bp)
		return out
	if use_worker:
		p.prep = ShipPrep.start(work)
	else:
		p.bps = work.call() as Array
	_parties[slot] = p


## One ship a frame, of whoever is built.
func _spawn_next() -> void:
	if _space == null or not is_instance_valid(_space) or _main.system != _space:
		return
	for slot: int in _parties:
		var p := _parties[slot] as Party
		if p.prep != null:
			if not p.prep.ready():
				continue
			p.bps = p.prep.take()
			p.prep = null
		if p.ships.size() < p.bps.size():
			_spawn(p, p.ships.size())
			return


## The waypoints of a party as it comes in: round its nest when it is home, else between two gates.
func _places(w: Dictionary) -> Array[Vector3]:
	var at_home := posmod(floori(_main.state.world_time / Warlords.STEP_S), 2) == 0 and _system == (w["lair"] as int)
	if at_home:
		for st in _space.npc_stations():
			if st.station_id == w["nest"]:
				return [st.global_position + HOME_A, st.global_position + HOME_B] as Array[Vector3]
	var gates := _space.gates()
	var a := gates[0].global_position if gates.size() > 0 else Vector3(900, 0, 0)
	var b := gates[1].global_position if gates.size() > 1 else -a
	return [a.lerp(b, 0.3), a.lerp(b, 0.7)] as Array[Vector3]


## The place of escort `k` beside his ship, clear of its hull whatever its size: ships that start inside each other are
## thrown apart. Idle they circle their place (`PirateAI.IDLE_RADIUS`), so that circle stays clear of him too.
func _wing(p: Party, k: int) -> Vector3:
	return p.lead.com_world() + WING[(k - 1) % WING.size()].normalized() * (p.lead.length_m() * 0.6 + PirateAI.IDLE_RADIUS + 30.0)


func _spawn(p: Party, k: int) -> void:
	var player := _main.player.global_position if is_instance_valid(_main.player) else Vector3.ZERO
	if k == 0:
		p.points = _places(p.w)
		p.point = 0 if p.points[0].distance_to(player) >= p.points[1].distance_to(player) else 1
		var off := p.points[p.point] - player
		if off.length() < KEEP_OFF_M:
			p.points[p.point] = player + (off.normalized() if off.length() > 1.0 else Vector3.RIGHT) * KEEP_OFF_M
	var at := p.points[p.point] if k == 0 else _wing(p, k)
	var look := p.points[1 - p.point] - p.points[p.point]
	if look.length() < 1.0 or absf(look.normalized().y) > 0.99:
		look = Vector3.FORWARD
	var ai := _space.add_pirate(p.bps[k] as Dictionary, Transform3D(Basis.looking_at(look, Vector3.UP), at), at, "warlord")
	var s := ai.ship
	p.ships.append(s)
	p.ais.append(ai)
	s.set_meta(Warlords.META, {"slot": p.w["slot"], "life": p.w["life"], "name": p.w["name"], "byname": p.w["byname"],
		"bounty": p.w["bounty"], "lead": k == 0})
	if k == 0:
		p.lead = s
		Warlords.dress(s, ai, p.w)
		p.label = _label()
		s.add_child(p.label)
		p.label.global_position = at + Vector3.UP * (s.length_m() * 0.35 + 5.0)
		_show_label(p)
	if p.mood == Mood.HOSTILE:
		ai.aggressive = true
	else:
		s.set_meta(Warlords.TRUCE, true)
		ai.start_grace(FOR_EVER)


func _label() -> Label3D:
	var l := Label3D.new()
	l.name = LABEL
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.fixed_size = true
	l.no_depth_test = true
	l.font_size = 30
	l.pixel_size = 0.0007
	l.outline_size = 8
	l.modulate = Hud.COL_ENEMY
	l.top_level = true
	l.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	l.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	return l


func _show_label(p: Party) -> void:
	if p.label == null or not is_instance_valid(p.label):
		return
	var text := Warlords.title(p.w)
	if p.mood == Mood.DEMAND:
		text += "\nToll %s  %s" % [Hud.format_credits(_main.state.price(p.w["toll"] as int)),
				"0:%02d" % ceili(p.left_s) if p.left_s < 60.0 else "1:00"]
	elif p.mood == Mood.PAID:
		text += "\nToll paid"
	if p.label.text != text:
		p.label.text = text


## The player ship of a seat within `SEE_M` of `lead`.
func _sees_player(lead: Ship) -> bool:
	var ships: Array[Ship] = _main.seats.targets_for(lead) if _main.seats != null else [_main.player] as Array[Ship]
	for s in ships:
		if is_instance_valid(s) and s.alive and s.is_inside_tree() and Escape.targetable(s) \
				and s.global_position.distance_to(lead.global_position) <= Warlords.SEE_M:
			return true
	return false


func _act(p: Party, delta: float) -> void:
	# A jump frees the ships before the watch hears of it.
	if not is_instance_valid(p.lead) or not p.lead.alive:
		return
	var lead := p.lead
	for i in p.ais.size():
		var a: Variant = p.ais[i]
		if i > 0 and is_instance_valid(a):
			(a as PirateAI).home = _wing(p, i)
	if not p.ais.is_empty() and is_instance_valid(p.ais[0]):
		if lead.global_position.distance_to(p.points[p.point]) < WAYPOINT_M:
			p.point = 1 - p.point
		p.ais[0].home = p.points[p.point]
	# The demand comes with all of his there, so that the player sees what he is up against.
	if p.mood == Mood.CALM and p.ships.size() == p.bps.size() and demand_slot() < 0 and _sees_player(lead):
		p.mood = Mood.DEMAND
		p.left_s = Warlords.PAY_S
		_say("%s: \"Pay %s or be gone in a minute.\" %s: pay" % [Warlords.title(p.w),
				Hud.format_credits(_main.state.price(p.w["toll"] as int)), InputSetup.expand("{pay_toll}")],
				WorldEvents.Level.WARN)
	elif p.mood == Mood.DEMAND:
		p.left_s -= delta
		if p.left_s <= 0.0:
			_say("%s: \"Your time is up.\"" % p.w["name"], WorldEvents.Level.DANGER)
			_turn(p)
	_show_label(p)


## The truce is over: all of his come for the player.
func _turn(p: Party) -> void:
	p.mood = Mood.HOSTILE
	p.left_s = 0.0
	for a: Variant in p.ais:
		if is_instance_valid(a):
			(a as PirateAI).player_grace_s = 0.0
			(a as PirateAI).aggressive = true
	for v: Variant in p.ships:
		if is_instance_valid(v) and (v as Ship).has_meta(Warlords.TRUCE):
			(v as Ship).remove_meta(Warlords.TRUCE)
	_show_label(p)


## What the player fires by hand ends the truce, on a shield too. A turret's stray round does not: the player did not
## aim it, and point defence works even while the turrets hold their fire.
func _on_hit(source: Node, target: VoxelBody, _layer: int, _amount: float, _pos: Vector3) -> void:
	if Combat.current != null and Combat.current.turret_hit:
		return
	if target == null or not target.has_meta(Warlords.TRUCE) or source == null or not is_instance_valid(source) \
			or not Plunder._players(_main, source):
		return
	var slot := Warlords.tag(target).get("slot", -1) as int
	if _parties.has(slot):
		_turn(_parties[slot] as Party)


func _on_ship_destroyed(_system_id: int, ship: Ship, killer: Node) -> void:
	var tag := Warlords.tag(ship)
	if tag.is_empty() or not (tag["lead"] as bool):
		return
	var state := _main.state
	var slot := tag["slot"] as int
	var w := Warlords.of_slot(state, slot)
	if w.is_empty() or w["life"] != tag["life"]:
		return
	var by_player := killer != null and Plunder.side_of_player(_main, killer)
	var bounty := Warlords.kill(state, slot, by_player)
	if not by_player:
		_say("%s is dead." % Warlords.title(w), WorldEvents.Level.INFO)
		Chronicle.add(state, "%s is dead" % Warlords.title(w))
		return
	_main.events.rewarded.emit("bounty")
	_say("%s is dead. Bounty: %s." % [Warlords.title(w), Hud.format_credits(bounty)], WorldEvents.Level.INFO)
	Chronicle.add(state, "Killed %s, bounty %s" % [Warlords.title(w), Hud.format_credits(bounty)])
	if (w["part"] as String) != "":
		LootContainer.drop_many(ship.get_parent(), ship.com_world(), {w["part"]: 1.0})
	if _parties.has(slot):
		_turn(_parties[slot] as Party)


func _on_system_left(_system_id: int) -> void:
	Warlords.leave(_main.state)
	_clear()


## He moves on: his ships are gone from here.
func _send_off(slot: int) -> void:
	for s in ships_of(slot):
		if _main.fx != null:
			_main.fx.burst(s.com_world(), Color(0.55, 0.75, 1.0), 40, 30.0)
		s.queue_free()
	_drop(slot)


func _drop(slot: int) -> void:
	var p := _parties[slot] as Party
	if p.prep != null:
		p.prep.drop()
	if p.label != null and is_instance_valid(p.label):
		p.label.queue_free()
	_parties.erase(slot)


## Forgets the parties; their ships stay with their system.
func _clear() -> void:
	for slot: int in _parties.keys():
		_drop(slot)


func _unhandled_input(event: InputEvent) -> void:
	if not event.is_action_pressed("pay_toll") or demand_slot() < 0 or UiModal.is_open() \
			or (_main.build != null and _main.build.active):
		return
	var r := Commands.of(_main).submit("local", "pay_toll", {}, "ui")
	if not r.ok:
		_say(r.reason, WorldEvents.Level.WARN)
	get_viewport().set_input_as_handled()
