class_name HeadsPlayer
extends Node
## The player's side of the faction heads (docs/plan-heads.md, "The player hears and answers"): shows what a head says,
## counts what the player did to whom, opens the card of a message and carries a button out. Made by `Main` only with the
## heads switch on. The sim never touches credits or reputation: that happens here, behind `faction_reply`, where price,
## slots, expiry and the war are checked again.

const ACTION := "faction_message"
## Longest line of a head's words on screen (the sim cuts its own at `FactionHeads.SAY_MAX`; this covers a loaded save).
const WORDS_MAX := 260

var main: Main
var card: FactionCard


## The switch: the tuning value or the user argument `--heads`. Never in a build: it ships without `agents/`, and starting
## the model process there would run whatever `agents/heads.py` lies in the working folder.
static func wanted(shipped := OS.has_feature("template")) -> bool:
	if shipped:
		return false
	return Tuning.g().heads_enabled or "--heads" in OS.get_cmdline_user_args()


func _ready() -> void:
	main.state.sim.enable_heads()
	main.director.happened.connect(_on_happening)
	main.events.ship_destroyed.connect(_on_ship_destroyed)
	card = FactionCard.new()
	card.name = "FactionCard"
	card.player = self
	main.hud.get_parent().add_child(card)
	var bridge := HeadsBridge.new()
	bridge.name = "HeadsBridge"
	bridge.heads_of = heads
	add_child(bridge)


func _exit_tree() -> void:
	if card != null and is_instance_valid(card):
		card.queue_free()


## The heads of the running game, null for none.
func heads() -> FactionHeads:
	return main.state.sim.heads if main != null and main.state != null and main.state.sim != null else null


func seat_id() -> String:
	var seats := Seats.of(main)
	return seats.local_seat().id if seats != null else "local"


## The message the card shows: the oldest open one of this seat, {} for none.
func message() -> Dictionary:
	var h := heads()
	if h == null:
		return {}
	var open := h.open_messages(seat_id())
	return open[0] if not open.is_empty() else {}


func _unhandled_input(event: InputEvent) -> void:
	if not event.is_action_pressed(ACTION) or event.is_echo() or UiModal.typing(self):
		return
	# The key is also build_upgrade: in build mode it belongs to the shipyard.
	if main.build != null and main.build.active:
		return
	if card.visible:
		card.close()
	elif not UiModal.is_open() and not message().is_empty():
		card.open()
	else:
		return
	get_viewport().set_input_as_handled()


## Words of a head and news of the treaties, as toasts. War and truce already have theirs in the director.
func _on_happening(h: Dictionary) -> void:
	var type := str(h.get("type", ""))
	if not ["head_word", "head_message", "pact", "pact_end", "betray"].has(type):
		return
	var text := Observer.clean(str(h.get("text", "")), WORDS_MAX)
	var level := int(h.get("level", WorldEvents.Level.INFO) as float)
	main.events.notify.emit(text, level, ACTION if type == "head_message" else "")


## The player's kills (a wingman's count as the owner's): who lost a ship, and whose enemy that was in their space.
func _on_ship_destroyed(system_id: int, ship: Ship, killer: Node) -> void:
	var h := heads()
	if h == null or ship == null or killer == null or ship.faction_id == "":
		return
	if Wingmen.credited(main, killer, main.player) != main.player:
		return
	h.note_deed(ship.faction_id, "killed", 1)
	var sim := main.state.sim
	var owner := sim.owner(system_id)
	if owner != ship.faction_id and FactionHeads.HEADS.has(owner) \
			and (ship.faction_id == "pirates" or sim.at_war(owner, ship.faction_id)):
		h.note_deed(owner, "fought_for", 1)


## What the command `faction_reply {msg, choice}` does for `seat`. Every check comes before the message is used up, so a
## refused button leaves it open.
static func reply(m: Main, seat: PlayerSession, msg_id: int, choice: String) -> CmdResult:
	var sim := m.state.sim if m.state != null else null
	if sim == null or sim.heads == null:
		return CmdResult.fail("refused", "The factions send no messages.")
	var found: Dictionary = {}
	for d in sim.heads.open_messages(seat.id):
		if int(d["id"] as float) == msg_id:
			found = d
	if found.is_empty():
		return CmdResult.fail("invalid_target", "That message is gone.")
	var fid := str(found["faction"])
	var offer: Dictionary = {}
	if choice == "pay" and m.state.standing(fid) != GameState.Standing.HOSTILE:
		return CmdResult.fail("refused", "%s are not hostile any more." % Trade.faction_name(fid))
	if choice == "pay" and m.state.credits < m.state.price(int(found["price"] as float)):
		return CmdResult.fail("refused", "Not enough credits.")
	if choice == "accept":
		var enemy := str(found["enemy"])
		if not sim.at_war(fid, enemy):
			return CmdResult.fail("refused", "That war is over.")
		var target := int(found["system"] as float)
		if sim.owner(target) != enemy:
			return CmdResult.fail("refused", "That system has changed hands.")
		offer = m.missions.strike_offer({"id": "head:%s" % fid}, m.state.galaxy.get_system(target), Factions.get_def(fid),
			enemy, target)
		offer["reward_cr"] = roundi(float(offer["reward_cr"] as int) * Tuning.g().heads_help_pay)
		offer["uid"] = "head:%d:%d" % [msg_id, int(found["until"] as float)]
		if m.state.missions.size() >= Tuning.g().missions_max_active:
			return CmdResult.fail("refused", "Too many active missions (%d)" % Tuning.g().missions_max_active)
		if m.state.standing(fid) == GameState.Standing.HOSTILE:
			return CmdResult.fail("refused", "%s no longer trust you." % Trade.faction_name(fid))
	var r := sim.heads.reply(msg_id, choice)
	if not (r["ok"] as bool):
		return CmdResult.fail("refused", str(r["why"]))
	if not offer.is_empty():
		var why := m.missions.accept(offer, seat.owner_id)
		if why != "":
			return CmdResult.fail("refused", why)
	if int(r["price"] as float) > 0:
		m.state.credits -= m.state.price(int(r["price"] as float))
	var rep := r["rep"] as Dictionary
	for k: Variant in rep:
		m.state.add_rep(str(k), int(rep[k] as float))
	if r["rep_set"] != null:
		m.state.add_rep(fid, int(r["rep_set"] as float) - m.state.rep(fid))
	return CmdResult.success({"msg": msg_id, "choice": choice})
