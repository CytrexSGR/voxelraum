class_name Wreck
extends VoxelBody
## What is left of a broken ship (docs/plan-day-shuttle.md, decision 7): a plain voxel body made from a copy of the
## ship's grid. It drifts with the ship's last velocity, carries the ore and goods of the player's ship, and after
## `life_left` seconds it crumbles (random cells, detached parts dropped, no piece bodies) until nothing is left.
## No shields, turrets or thrust.

## Seconds until the crumble starts.
var life_left := 0.0
## Ore (block id -> units) and trade goods (item -> units) the player's ship carried.
var cargo: Dictionary = {}
var goods: Dictionary = {}
var player_wreck := false
## True while the wreck dissolves.
var crumbling := false

var _crumble_left := 0.0
var _order := PackedInt32Array()
var _next := 0
var _fx_t := 0
var _rng := Rand.make()


## A wreck of `s` under `host`. The ship itself is not touched.
static func from_ship(s: Ship, life_s: float, host: Node) -> Wreck:
	var w := Wreck.new()
	w.name = "Wreck"
	w.drop_detached = true
	w.life_left = life_s
	w.voxel_size = s.voxel_size
	w.origin_offset = s.origin_offset
	w._offset_fixed = true
	w.toughness = s.toughness
	w.faction = s.faction
	var g := s.grid.copy()
	# Built before the body enters the tree (Jolt rebuilds the compound shape per box in a live space: Fleet.spawn).
	w.setup(g, s.voxel_size, false, true, s)
	if s.skin != null:
		HullSkin.attach(w, s.skin.source, s.skin.offset)
	host.add_child(w)
	w.global_transform = s.global_transform
	w.linear_velocity = s.linear_velocity
	w.angular_velocity = s.angular_velocity
	w.reset_physics_interpolation()
	MountSystem.attach(w)
	PropRenderer.attach(w)
	return w


func _needs_tick() -> bool:
	return true


func _physics_process(delta: float) -> void:
	if grid == null:
		return
	if not crumbling:
		life_left -= delta
		if life_left <= 0.0:
			crumble_now()
	if crumbling:
		_crumble_step(delta)
	super._physics_process(delta)


## Starts the crumble now (the cap of `wrecks_max`, tests).
func crumble_now() -> void:
	if crumbling or grid == null:
		return
	crumbling = true
	life_left = 0.0
	_crumble_left = Tuning.g().wreck_crumble_s
	# Mounts and props search the whole grid on every change. The mounts stop searching and only lose what crumbles, so the
	# modules keep their models to the end; the props go.
	if mounts != null and is_instance_valid(mounts):
		mounts.follow_crumble()
	for c in get_children():
		if c is PropRenderer:
			c.queue_free()
	_order = PackedInt32Array()
	var cells := grid.cells
	for i in cells.size():
		if cells[i] != 0:
			_order.append(i)
	# Fisher-Yates with the body's own stream: the crumble order is random but seedable.
	for i in range(_order.size() - 1, 0, -1):
		var j := _rng.randi_range(0, i)
		var tmp := _order[i]
		_order[i] = _order[j]
		_order[j] = tmp
	_next = 0
	set_physics_process(true)


func _crumble_step(delta: float) -> void:
	_crumble_left -= delta
	var t := Tuning.g()
	var left := _order.size() - _next
	if left <= 0:
		return
	var ticks_left := maxi(ceili(_crumble_left / maxf(delta, 0.0001)), 1)
	var n := mini(maxi(ceili(float(left) / float(ticks_left)), 1), t.wreck_crumble_cells_per_tick)
	n = mini(n, left)
	var batch := _order.slice(_next, _next + n)
	_next += n
	_fx_t += 1
	if fx_hook.is_valid() and _fx_t % 8 == 0 and batch.size() > 0 and grid.cells[batch[0]] != 0:
		fx_hook.call(cell_world(batch[0]), grid.cells[batch[0]], self)
	drop_cells(batch)


# --- save --------------------------------------------------------------------------------------

func save_dict() -> Dictionary:
	var xf := global_transform if is_inside_tree() else transform
	var cg := {}
	for k: Variant in cargo:
		cg[str(k)] = cargo[k]
	var d := {"grid": GridCodec.encode(grid), "origin_offset": GridCodec.vec_out(origin_offset), "voxel_size": voxel_size,
		"xform": GridCodec.xform_to_array(xf), "lv": GridCodec.vec_out(linear_velocity),
		"av": GridCodec.vec_out(angular_velocity), "life_left": life_left, "cargo": cg, "goods": goods.duplicate(),
		"kit": faction, "player": player_wreck}
	d.merge(HullSkin.record(self))
	return d


## A wreck from `save_dict` under `host`, null when the grid is damaged.
static func from_dict(d: Dictionary, host: Node) -> Wreck:
	var g := GridCodec.decode(d.get("grid", {}) as Dictionary)
	if g == null:
		return null
	var w := Wreck.new()
	w.name = "Wreck"
	w.drop_detached = true
	w.voxel_size = SaveGame._f(d.get("voxel_size"), 0.5)
	w.origin_offset = GridCodec.vec_from(d.get("origin_offset"))
	w._offset_fixed = true
	w.faction = SaveGame._i(d.get("kit"), FactionKits.PLAYER)
	w.life_left = SaveGame._f(d.get("life_left"), 60.0)
	w.player_wreck = d.get("player", false) as bool
	w.cargo = SaveGame._int_keys(d.get("cargo", {}) as Dictionary)
	w.goods = (d.get("goods", {}) as Dictionary).duplicate()
	w.setup(g, w.voxel_size, false)
	HullSkin.attach_from(w, d)
	host.add_child(w)
	w.global_transform = GridCodec.xform_from(d.get("xform"))
	w.linear_velocity = GridCodec.vec_from(d.get("lv"))
	w.angular_velocity = GridCodec.vec_from(d.get("av"))
	w.reset_physics_interpolation()
	MountSystem.attach(w)
	PropRenderer.attach(w)
	return w
