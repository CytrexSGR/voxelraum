extends InspectorPage
## Economy page of the inspector (docs/plan-economy.md, E6): every economy site with its shortages and production index,
## sortable, and per item what the galaxy makes, eats and loses per hour. The inspector is a privileged spectator: the
## tables are the unfiltered `EconView.spectator_*` views, read only. Listed only while `econ_enabled` is on.

const REFRESH_MS := 2000
const SORT_LABEL := {"short": "Shortage", "name": "Name", "pi": "Production"}
const SITE_HEADERS: Array[String] = ["System", "Kind", "Owner", "Short", "Short items", "Production"]
const ITEM_HEADERS: Array[String] = ["Item", "Made/h", "Eaten/h", "Lost/h"]
const SITE_ROWS_MAX := 60

## Test seam: a state to read instead of the world's (the page is normally fed by `ctx`).
var state_override: GameState
var _content: VBoxContainer
var _header: Label
var _sort := "short"
var _desc := false
var _last_ms := 0
var _sig := ""


func build_ui(panel: VBoxContainer) -> void:
	panel.add_child(InspectorUi.heading("Economy"))
	_header = InspectorUi.label("")
	panel.add_child(_header)
	var btns: Array = []
	for k: String in EconView.SORT_KEYS:
		btns.append(InspectorUi.button("Sort: %s" % (SORT_LABEL[k] as String), _set_sort.bind(k)))
	panel.add_child(InspectorUi.row(btns))
	panel.add_child(HSeparator.new())
	_content = VBoxContainer.new()
	_content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content.add_theme_constant_override("separation", 6)
	panel.add_child(_content)


func enter() -> void:
	_rebuild()


func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	if (ctx != null or state_override != null) and now - _last_ms >= REFRESH_MS:
		_last_ms = now
		_rebuild()


func _set_sort(key: String) -> void:
	_desc = (not _desc) if key == _sort else false
	_sort = key
	_sig = ""
	_rebuild()


func _view() -> EconView:
	if state_override != null:
		return EconView.new(state_override)
	return EconView.new(ctx.state() if ctx != null else null)


## Rows of the site table as currently sorted (tests read them).
func site_rows() -> Array[Dictionary]:
	return _view().spectator_sites(_sort, _desc)


func _rebuild() -> void:
	if _content == null:
		return
	var v := _view()
	var sites := v.spectator_sites(_sort, _desc)
	var items := v.spectator_items()
	var sig := "%s|%s" % [_sort, _desc]
	for r in sites:
		sig += "|" + "/".join(r["cells"] as PackedStringArray)
	for r in items:
		sig += "|" + "/".join(r["cells"] as PackedStringArray)
	if sig == _sig:
		return
	_sig = sig
	for c in _content.get_children():
		c.queue_free()
		_content.remove_child(c)
	if not v.enabled():
		_header.text = "Economy is off in this build"
		return
	_header.text = "%d sites   sorted by %s%s" % [sites.size(), (SORT_LABEL[_sort] as String).to_lower(), ", reversed" if _desc else ""]
	_content.add_child(InspectorUi.heading("Sites"))
	var rows: Array[PackedStringArray] = []
	for r: Dictionary in sites.slice(0, SITE_ROWS_MAX):
		rows.append(r["cells"] as PackedStringArray)
	var t := InspectorUi.table(PackedStringArray(SITE_HEADERS), rows)
	t.name = "SiteTable"
	_content.add_child(t)
	if sites.size() > SITE_ROWS_MAX:
		_content.add_child(InspectorUi.label("%d more not shown" % (sites.size() - SITE_ROWS_MAX)))
	_content.add_child(InspectorUi.heading("Items per game hour"))
	var irows: Array[PackedStringArray] = []
	for r in items:
		irows.append(r["cells"] as PackedStringArray)
	var it := InspectorUi.table(PackedStringArray(ITEM_HEADERS), irows)
	it.name = "ItemTable"
	_content.add_child(it)
