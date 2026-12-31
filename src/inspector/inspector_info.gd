class_name InspectorInfo
extends RefCounted
## Built-in info rows of the inspector (docs/plan-day-inspector.md, "Built-in info rows"). Every value that cannot be
## read shows "-": a freed or half-built body never crashes the panel.

const KIND_NAMES: Array[String] = ["Trade post", "Shipyard", "Outpost", "Pirate nest", "Wreck", "Your outpost"]
const TURRET_MODES: Array[String] = ["Auto", "Defend", "Hold"]
const STANDING_NAMES: Array[String] = ["Hostile", "Neutral", "Friendly", "Allied"]
const WEAPON_BLOCKS: Array[int] = [Blocks.LASER_M, Blocks.CANNON_S, Blocks.MISSILE_S, Blocks.TURRET, Blocks.CANNON_M,
		Blocks.MISSILE_M, Blocks.LASER_L, Blocks.RAIL_L, Blocks.TORPEDO_L]


static func _faction_name(id: String) -> String:
	var f := Factions.get_def(id) if id != "" else null
	return f.display_name if f != null else (id.capitalize() if id != "" else "-")


static func is_wreck(b: Object) -> bool:
	if b == null or not is_instance_valid(b):
		return false
	var sc := b.get_script() as Script
	return sc != null and sc.get_global_name() == "Wreck"


static func _class_name(class_id: String) -> String:
	var c := ShipClasses.get_def(class_id) if class_id != "" else null
	return c.display_name if c != null else (class_id if class_id != "" else "-")


## "Shipwrights Corvette", "Trade post (large)", "Pirate nest", "Wreck", "Your ship", "Home station"; "-" when unusable.
static func name_of(b: VoxelBody) -> String:
	if b == null or not is_instance_valid(b):
		return "-"
	if is_wreck(b):
		return "Wreck"
	var main := _main_of(b)
	if main != null and b == main.player:
		return "Your ship"
	if b is NpcStation:
		var st := b as NpcStation
		var kn := KIND_NAMES[clampi(st.kind, 0, KIND_NAMES.size() - 1)]
		if st.kind == NpcStation.Kind.NEST or st.kind == NpcStation.Kind.WRECK:
			return kn
		var fac := _faction_name(st.faction_id)
		return "%s %s%s" % [fac, kn, " (large)" if st.large else ""]
	if b is Station:
		return main.state.home_title() if main != null and main.state != null else "Home station"
	if b is Ship:
		var s := b as Ship
		if s.class_id == "":
			return "Ship"
		var fac2 := _faction_name(s.faction_id) if s.faction_id != "" else ""
		return ("%s %s" % [fac2, _class_name(s.class_id)]).strip_edges()
	return "Debris" if b.source_body != null else "Asteroid"


static func _main_of(b: Node) -> Main:
	if b == null or not b.is_inside_tree():
		return null
	return b.get_tree().current_scene as Main


static func _row(label: String, value: String) -> PackedStringArray:
	return PackedStringArray([label, value])


static func _pilot_of(b: Node) -> NpcPilot:
	return b.get_node_or_null("NpcPilot") as NpcPilot


static func _pirate_ai_of(b: Ship, ctx: InspectorContext) -> PirateAI:
	var roots: Array[Node] = []
	if ctx != null and ctx.main != null and is_instance_valid(ctx.main):
		if ctx.main.system != null:
			roots.append(ctx.main.system)
		if ctx.main.raid != null:
			roots.append(ctx.main.raid)
	roots.append(b)
	for r in roots:
		for c in r.get_children():
			var ai := c as PirateAI
			if ai != null and ai.ship == b:
				return ai
	return null


static func _target_text(t: Node, from: Node3D) -> String:
	if t == null or not is_instance_valid(t):
		return "-"
	var n: String = name_of(t as VoxelBody) if t is VoxelBody else String(t.name)
	var d := ""
	if t is Node3D and from != null:
		d = ", %d m" % int(from.global_position.distance_to((t as Node3D).global_position))
	return n + d


static func _turrets_of(b: Node) -> TurretSystem:
	if b is NpcStation and (b as NpcStation).turrets != null:
		return (b as NpcStation).turrets
	for c in b.get_children():
		if c is TurretSystem:
			return c as TurretSystem
	return null


## [label, value] rows for `b`. `ctx` may be null (tests); the World-only rows then stay out.
static func rows(b: VoxelBody, ctx: InspectorContext) -> Array[PackedStringArray]:
	var out: Array[PackedStringArray] = []
	if b == null or not is_instance_valid(b):
		out.append(_row("Name", "-"))
		return out
	out.append(_row("Name", name_of(b)))
	var ship := b as Ship
	var npc := b as NpcStation
	if is_wreck(b):
		out.append(_row("Kind", "Wreck"))
		var life: Variant = b.get("life_left")
		out.append(_row("Dissolves in", "%d s" % int(life as float) if life is float or life is int else "-"))
	elif ship != null:
		out.append(_row("Kind", "Ship"))
	elif npc != null:
		out.append(_row("Kind", KIND_NAMES[clampi(npc.kind, 0, KIND_NAMES.size() - 1)]))
	elif b is Station:
		out.append(_row("Kind", "Home station"))
	else:
		out.append(_row("Kind", "Debris" if b.source_body != null else "Asteroid"))
	var fid := ""
	if ship != null:
		fid = ship.faction_id
	elif npc != null:
		fid = npc.faction_id
	out.append(_row("Faction", _faction_name(fid)))
	if ship != null:
		var cn := _class_name(ship.class_id)
		var cls := ShipClasses.get_def(ship.class_id)
		out.append(_row("Class", "%s, %d m" % [cn, int(ship.length_m())] if cls != null else "%s (%d m)" % [ship.class_id if ship.class_id != "" else "-", int(ship.length_m())]))
		var tm := "%d" % ship.team
		if ctx != null and ctx.host == InspectorPages.HOST_WORLD:
			tm += ", hostile to you: %s" % ("yes" if Teams.hostile(ship.team, Teams.PLAYER) else "no")
		out.append(_row("Team", tm))
		var cells := "%d / %d" % [ship.grid.count if ship.grid != null else 0, ship.initial_count]
		out.append(_row("Hull", "%d %%  (cells %s)" % [roundi(ship.hull_fraction() * 100.0), cells]))
	elif npc != null:
		out.append(_row("Team", "%d" % npc.team))
		out.append(_row("Hull", "%d %%" % roundi(npc.hp_pool * 100.0)))
	elif b.grid != null:
		out.append(_row("Cells", "%d" % b.grid.count))
	out.append(_row("Shield", _shield_text(b)))
	var w := _weapons_text(b)
	if ship != null or npc != null or b is Station:
		out.append(_row("Weapons", w))
	if b.grid != null and not b.grid.items.is_empty():
		out.append_array(_item_rows(b))
	var ts := _turrets_of(b)
	if ts != null and is_instance_valid(ts):
		var tot := ts.turret_count()
		var mode_i := clampi(ts.mode, 0, TURRET_MODES.size() - 1)
		var online := npc.turrets_online() if npc != null else tot
		out.append(_row("Turrets", "%s, %d / %d online" % [TURRET_MODES[mode_i], online, tot]))
	if ship != null:
		out.append(_row("AI", _ai_text(ship, ctx)))
		out.append(_row("Speed", "%.1f m/s" % ship.speed()))
	if npc != null:
		out.append(_row("Station", "%s, hull %d %%, turrets %d / %d" % [npc.station_id if npc.station_id != "" else "-",
				roundi(npc.hp_pool * 100.0), npc.turrets_online(), npc.turret_total()]))
		var sv := npc.services()
		out.append(_row("Services", ", ".join(sv) if not sv.is_empty() else "-"))
	if ctx != null and ctx.host == InspectorPages.HOST_WORLD and ctx.state() != null and fid != "":
		var st := ctx.state()
		var sn := STANDING_NAMES[clampi(st.standing(fid), 0, STANDING_NAMES.size() - 1)]
		out.append(_row("Reputation", "%d (%s)" % [st.rep(fid), sn]))
	return out


static func _shield_text(b: VoxelBody) -> String:
	var sh := b.shield
	if sh == null or not is_instance_valid(sh) or sh.state == ShieldSystem.State.NONE:
		return "none"
	var st := "UP" if sh.state == ShieldSystem.State.UP else "DOWN"
	return "%s, %d / %d" % [st, roundi(sh.value), roundi(sh.capacity)]


static func _weapons_text(b: VoxelBody) -> String:
	if b.grid == null:
		return "-"
	var parts: PackedStringArray = []
	for id in WEAPON_BLOCKS:
		var n := b.grid.count_of(id)
		if n > 0:
			var d := Weapons.for_block(id)
			parts.append("%d x %s" % [n, d.display_name if d != null else str(id)])
	var pd := b.grid.count_of(Blocks.PD_S)
	if pd > 0:
		var dpd := Weapons.for_block(Blocks.PD_S)
		parts.append("%d x %s (point defence)" % [pd, dpd.display_name if dpd != null else "PD"])
	return ", ".join(parts) if not parts.is_empty() else "none"


## Which items sit on the parts, and what the body is worth with them.
static func _item_rows(b: VoxelBody) -> Array[PackedStringArray]:
	var names := {}  # item id -> parts carrying it
	for c: Vector3i in b.grid.items:
		var id := b.grid.items[c] as String
		names[id] = (names.get(id, 0) as int) + 1
	var parts: PackedStringArray = []
	for id: String in names:
		parts.append("%d x %s" % [names[id], Items.title(id)])
	parts.sort()
	var n := Fitting.numbers(b)
	var out: Array[PackedStringArray] = [_row("Fitted", ", ".join(parts)), _row("Firepower", "%d dps" % roundi(n["dps"] as float))]
	if b is Ship:
		var hold := n["goods_cap"] as float
		out.append(_row("Thrust", "%d" % roundi(n["thrust"] as float)))
		out.append(_row("Hold", "%s goods" % ("unlimited" if hold >= Tuning.UNLIMITED else str(roundi(hold)))))
	return out


static func _ai_text(s: Ship, ctx: InspectorContext) -> String:
	var p := _pilot_of(s)
	if p != null:
		var mode_n: String = NpcPilot.Mode.keys()[clampi(p.mode, 0, NpcPilot.Mode.size() - 1)]
		var phase_n: String = NpcPilot.Phase.keys()[clampi(p.phase, 0, NpcPilot.Phase.size() - 1)]
		var t := mode_n.capitalize() + ", " + phase_n.to_lower()
		if p.engaged:
			t += ", engaged"
		if p.battle_target != null and is_instance_valid(p.battle_target):
			t += ", target " + _target_text(p.battle_target, s)
		return t
	var ai := _pirate_ai_of(s, ctx)
	if ai != null:
		var st_n: String = PirateAI.State.keys()[clampi(ai.state, 0, PirateAI.State.size() - 1)]
		var t2 := "Pirate, " + st_n.to_lower()
		if ai.current != null and is_instance_valid(ai.current):
			t2 += ", target " + _target_text(ai.current, s)
		return t2
	return "none"
