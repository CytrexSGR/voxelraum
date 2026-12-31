class_name LootContainer
extends Node3D
## A drifting crate of trade goods, parts with tiers and their materials: the cargo of a shipment freighter a player shot down (docs/plan-economy.md,
## Decision 6), the hoard of a pirate nest or what a shot pirate leaves (`Plunder`).
## A world object (owner: world, MP10): it belongs to nobody, expires after `LIFETIME_S` and any seat ship that flies
## within `PICKUP_M` takes what its hold fits (`Ship.put_goods`); a rest stays in the crate. Time is the physics step, not
## the wall clock.

signal emptied

const LIFETIME_S := 600.0
const PICKUP_M := 30.0
## A crate with an item of this tier or higher lives `RARE_LIFE_MULT` times as long.
const RARE_TIER := 3
const RARE_LIFE_MULT := 3.0
## The beacon of a crate is drawn up to this far (m), at a constant size on screen.
const BEACON_M := 2500.0
const BEACON_SIZE := 0.014

## item -> units still inside.
var goods: Dictionary = {}
var life_left := LIFETIME_S
## Drift away from what spilled it (m/s), dying out.
var drift := Vector3.ZERO
var _t := 0.0
var _full_said := false
## Pieces the last `_load_into` took: id -> count, for the notice.
var _picked: Dictionary = {}


## A crate holding `units` of `item` under `host` at `at` (global).
static func drop(host: Node, at: Vector3, item: String, units: float) -> LootContainer:
	return drop_many(host, at, {item: units})


## A crate holding `load` (item -> units) under `host` at `at` (global) for `life_s` seconds.
static func drop_many(host: Node, at: Vector3, load: Dictionary, life_s := LIFETIME_S) -> LootContainer:
	var c := LootContainer.new()
	c.name = "LootContainer"
	c.add_to_group("loot")   # SystemScan (system map and minimap) lists the crates through the group
	var rare := false
	for k: String in load:
		c.goods[k] = maxf(load[k] as float, 0.0)
		rare = rare or (Items.parse(k).get("tier", 0) as int) >= RARE_TIER
	c.life_left = life_s * (RARE_LIFE_MULT if rare else 1.0)
	host.add_child(c, true)
	c.global_position = at
	c._build_visual()
	return c


func total() -> float:
	var n := 0.0
	for k: Variant in goods:
		n += goods[k] as float
	return n


func _build_visual() -> void:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(3.0, 2.0, 3.0)
	mi.mesh = bm
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.9, 0.7, 0.2)
	m.emission_enabled = true
	m.emission = Color(0.9, 0.6, 0.1)
	m.emission_energy_multiplier = 0.8
	mi.material_override = m
	add_child(mi)
	add_child(_beacon())


## A small glow that keeps its size on screen, so a crate is found from 1 km (no light: there may be two dozen).
func _beacon() -> MeshInstance3D:
	var fade := Gradient.new()
	fade.offsets = PackedFloat32Array([0.0, 0.3, 1.0])
	fade.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.7), Color(1, 1, 1, 0)])
	var tex := GradientTexture2D.new()
	tex.gradient = fade
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(1.0, 0.5)
	tex.width = 32
	tex.height = 32
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	m.billboard_keep_scale = true
	m.fixed_size = true
	m.albedo_texture = tex
	m.albedo_color = Color(2.2, 1.6, 0.4)
	var quad := QuadMesh.new()
	quad.size = Vector2(BEACON_SIZE, BEACON_SIZE)
	var mi := MeshInstance3D.new()
	mi.name = "Beacon"
	mi.mesh = quad
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.visibility_range_end = BEACON_M
	return mi


func _physics_process(delta: float) -> void:
	life_left -= delta
	if life_left <= 0.0:
		queue_free()
		return
	if drift != Vector3.ZERO:
		global_position += drift * delta
		drift *= exp(-0.4 * delta)
		if drift.length_squared() < 0.01:
			drift = Vector3.ZERO
	_t += delta
	if _t < 0.25:
		return
	_t = 0.0
	var main := _main()
	var seats := Seats.of(main) if main != null else null
	if seats == null:
		return
	for s in seats.seat_ships():
		if s.global_position.distance_to(global_position) <= PICKUP_M:
			_load_into(s)
			if s == main.player:
				_say_picked(main)
			if total() <= 0.0:
				emptied.emit()
				queue_free()
				return
			if s == main.player and not _full_said:
				_full_said = true
				main.events.notify.emit("Hold full: %s in the crate." % _left(), WorldEvents.Level.WARN, "")


## What a full hold leaves behind: a single part by its name, anything else as units.
func _left() -> String:
	var units := ceili(total() - 0.0001)
	if units == 1:
		var item := goods.keys()[0] as String
		return "%s stays" % Items.name_of(item) if Plunder.is_piece(item) or Economy.KIT_NAME.has(item) else "1 unit stays"
	return "%d units stay" % units


## Parts first, the best of them before the rest: goods fill any room that is left, a part needs its whole volume.
func _order() -> Array:
	var keys := goods.keys()
	var at := {}
	for i in keys.size():
		at[keys[i]] = i
	keys.sort_custom(func(a: String, b: String) -> bool:
		var va := Items.value_cr(a) if Plunder.is_piece(a) else 0
		var vb := Items.value_cr(b) if Plunder.is_piece(b) else 0
		return va > vb if va != vb else (at[a] as int) < (at[b] as int))
	return keys


## Moves what fits into `s`; returns the units taken.
func _load_into(s: Ship) -> float:
	var taken := 0.0
	_picked.clear()
	for item: String in _order():
		# A module kit is one piece: it is never split.
		if Economy.KIT_NAME.has(item) and s.goods_room() < (goods[item] as float) - 0.0001:
			continue
		var want := goods[item] as float
		var piece := Plunder.is_piece(item)
		if piece:   # whole pieces only, as many as their volume leaves room for
			want = minf(want, floorf((s.goods_room() + 0.001) / Items.volume(item)))
		var put := s.put_goods(item, want)
		if piece and put > 0.0:
			_picked[item] = put
		taken += put
		goods[item] = (goods[item] as float) - put
		if (goods[item] as float) <= 0.0001:
			goods.erase(item)
	return taken


## "Picked up: Red Cannon M, long", one notice per kind of piece.
func _say_picked(main: Main) -> void:
	for item: String in _picked:
		var n := roundi(_picked[item] as float)
		var what := Items.name_of(item)
		main.events.notify.emit("Picked up: %s" % (what if n == 1 else "%d x %s" % [n, what]), WorldEvents.Level.INFO, "")


func _main() -> Main:
	var n: Node = self
	while n != null:
		if n is Main:
			return n as Main
		n = n.get_parent()
	return null
