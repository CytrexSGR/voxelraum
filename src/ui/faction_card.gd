class_name FactionCard
extends Control
## A faction's message to the player: the head's words in quotes (a Label, never markup), below them the terms the game
## wrote, and two or three buttons. Modal for the mouse while open, the game goes on. Esc or the message key closes it;
## it closes itself when the message is gone.

const WIDTH := 640.0
const TOP := 120.0

var player: HeadsPlayer
## The id of the shown message, -1 for none.
var msg_id := -1

var _panel: PanelContainer
var _style: StyleBoxFlat
var _title: Label
var _words: Label
var _terms: Label
var _note: Label
var _buttons: HBoxContainer


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = false
	_panel = PanelContainer.new()
	_style = StyleBoxFlat.new()
	_style.bg_color = Color(0.03, 0.04, 0.07, 0.94)
	_style.set_border_width_all(2)
	_style.set_content_margin_all(18.0)
	_panel.add_theme_stylebox_override("panel", _style)
	_panel.custom_minimum_size = Vector2(WIDTH, 0)
	add_child(_panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 12)
	_panel.add_child(box)
	_title = _label(box, 22)
	_words = _label(box, 19)
	_terms = _label(box, 16)
	_terms.add_theme_color_override("font_color", Color(0.85, 0.93, 1.0, 0.75))
	_buttons = HBoxContainer.new()
	_buttons.add_theme_constant_override("separation", 12)
	box.add_child(_buttons)
	_note = _label(box, 15)
	_note.add_theme_color_override("font_color", Color(1.0, 0.55, 0.35))


func _exit_tree() -> void:
	UiModal.close(self)


func open() -> void:
	var m := player.message()
	if m.is_empty():
		return
	msg_id = int(m["id"] as float)
	var fid := str(m["faction"])
	var colour := GalaxyMap.faction_colour(fid)
	_style.border_color = colour
	_title.add_theme_color_override("font_color", colour)
	_title.text = "%s send you a message" % Trade.faction_name(fid)
	var say := Observer.clean(str(m["say"]), HeadsPlayer.WORDS_MAX)
	_words.text = "\"%s\"" % say
	_words.visible = say != ""
	_terms.text = str(m["terms"])
	_note.text = ""
	_note.visible = false
	for b in _buttons.get_children():
		_buttons.remove_child(b)
		b.queue_free()
	for c: Variant in m["choices"] as Array:
		var button := Button.new()
		button.text = str((c as Array)[1])
		button.focus_mode = Control.FOCUS_NONE
		button.custom_minimum_size = Vector2(150, 34)
		button.pressed.connect(choose.bind(str((c as Array)[0])))
		_buttons.add_child(button)
	visible = true
	UiModal.open(self)
	_place()


func close() -> void:
	visible = false
	msg_id = -1
	UiModal.close(self)


## The buttons, in order (tests press them).
func buttons() -> Array[Button]:
	var out: Array[Button] = []
	for b in _buttons.get_children():
		out.append(b as Button)
	return out


## One button: the command checks everything again; a refusal stays on the card with its reason.
func choose(choice: String) -> void:
	var cmds := Commands.of(player.main)
	var r := cmds.submit(player.seat_id(), "faction_reply", {"msg": msg_id, "choice": choice}, "ui")
	if r.ok:
		close()
		return
	_note.text = r.reason
	_note.visible = true


func _place() -> void:
	_panel.reset_size()
	_panel.position = Vector2((get_viewport_rect().size.x - WIDTH) * 0.5, TOP)


func _process(_delta: float) -> void:
	if not visible:
		return
	var h := player.heads()
	var there := false
	if h != null:
		for m in h.open_messages(player.seat_id()):
			there = there or int(m["id"] as float) == msg_id
	if not there:
		close()
		return
	_place()


func _unhandled_input(event: InputEvent) -> void:
	if visible and UiModal.top() == self and event.is_action_pressed("pause"):
		close()
		get_viewport().set_input_as_handled()


func _label(box: VBoxContainer, size_px: int) -> Label:
	var l := Label.new()
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size = Vector2(WIDTH - 40.0, 0)
	l.add_theme_font_size_override("font_size", size_px)
	box.add_child(l)
	return l
