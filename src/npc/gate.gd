class_name Gate
extends VoxelBody
## One end of a gate lane: a ring of voxels the player flies through (static trimesh, invulnerable, in the
## kit of the faction that controls either end). The grid comes from `StationComposer.compose_gate`; its axis
## is the body's z. The ring opening shows a film (open), a red barrier with a label (locked) or sparks on the
## gap of a broken ring (damaged); `charge(t)` pulses it while a ship spools up.
## His own gate (`setup_own`) has no ring: it stands in the mouth of his gate work and takes ships from either side.

const FILM_SHADER := """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled;
uniform vec4 tint : source_color = vec4(0.4, 0.8, 1.0, 1.0);
uniform float intensity = 1.0;
uniform float charge = 0.0;
uniform float locked = 0.0;
void fragment() {
	vec2 p = UV - vec2(0.5);
	float r = length(p) * 2.0;
	if (r > 1.0) {
		discard;
	}
	float a = atan(p.y, p.x);
	float s1 = sin(a * 5.0 + r * 14.0 - TIME * 0.6 + sin(a * 3.0 + TIME * 0.3) * 2.0) * 0.5 + 0.5;
	float s2 = sin(a * 3.0 - r * 9.0 + TIME * 0.45) * 0.5 + 0.5;
	float swirl = mix(s1, s2, 0.5);
	float rim = smoothstep(0.55, 1.0, r);
	float open_a = 0.04 + 0.10 * swirl + 0.22 * rim * (0.6 + 0.4 * swirl);
	float bars = step(0.5, fract(p.x * 9.0)) * 0.5 + 0.5;
	float scan = smoothstep(0.0, 0.2, fract(p.y * 0.8 - TIME * 0.12)) * 0.4 + 0.6;
	float lock_a = 0.14 * bars * scan + 0.32 * rim;
	float alpha = mix(open_a, lock_a, locked) * (1.0 + charge * 2.5);
	ALBEDO = tint.rgb * intensity * (1.0 + charge * 1.5);
	ALPHA = clamp(alpha, 0.0, 1.0);
}
"""

## Opening of his own gate, inside the collision of the work round it, and the work's length along the axis, metres.
const OWN_RADIUS_M := 92.0
const OWN_DEPTH_M := 104.0
## His own gate: an arriving ship appears at least this far in front of the mouth.
const OWN_CLEAR_M := 80.0

var gate_id := ""
## True for his own gate; `work_id` is then the gate work it stands in.
var own := false
var work_id := ""
var link_id := -1
var to_system := -1
## Kit owner (controlling faction of either end); "" = independent lane (player kit).
var faction_id := ""
var lane_state := 0
var label := ""

var _radius := 40.0
var _gap_angle := NAN
var _film: MeshInstance3D = null
var _film_mat: ShaderMaterial = null
var _label3d: Label3D = null
var _sparks: CPUParticles3D = null


## Kit id of a controlling faction id ("" = player kit, pirates = pirate kit).
static func kit_of(faction_str: String) -> int:
	if faction_str == "":
		return FactionKits.PLAYER
	var def := Factions.get_def(faction_str)
	if def != null and def.kit != null:
		return def.kit.id
	return FactionKits.PLAYER


## Takes the entry of `SystemDef.gates` and the composed ring grid.
func setup_gate(entry: Dictionary, g: VoxelGrid) -> void:
	gate_id = entry.get("id", "") as String
	link_id = entry.get("link", -1) as int
	to_system = entry.get("to", -1) as int
	faction_id = entry.get("faction", "") as String
	faction = kit_of(faction_id)
	transform = Transform3D(entry.get("basis", Basis.IDENTITY) as Basis, entry.get("pos", Vector3.ZERO) as Vector3)
	setup(g, 1.0, true)
	_measure()
	_build_film()
	set_lane_state(lane_state, label)


## Takes {"id", "link", "to", "work", "pos", "basis", "label"}: the end of his own lane in the mouth of a gate work.
func setup_own(entry: Dictionary) -> void:
	own = true
	gate_id = entry.get("id", "") as String
	link_id = entry.get("link", -1) as int
	to_system = entry.get("to", -1) as int
	work_id = entry.get("work", "") as String
	label = entry.get("label", "") as String
	faction = FactionKits.PLAYER
	transform = Transform3D(entry.get("basis", Basis.IDENTITY) as Basis, entry.get("pos", Vector3.ZERO) as Vector3)
	setup(VoxelGrid.new(1, 1, 1), 1.0, true)
	_radius = OWN_RADIUS_M
	_build_film()
	_label3d.pixel_size = 0.3
	_label3d.position.y = OWN_RADIUS_M * 0.55   # over the HUD's marker in the middle
	_label3d.modulate = Color(0.75, 0.9, 1.0)
	set_lane_state(lane_state, label)


## Measures the opening from the grid: the nearest solid cell to the axis, and where the ring is broken.
func _measure() -> void:
	var g := grid
	var cx := float(g.sx) * 0.5
	var cy := float(g.sy) * 0.5
	var best := 1e9
	var bins := 72
	var first_hit := PackedFloat32Array()
	first_hit.resize(bins)
	first_hit.fill(1e9)
	for k in bins:
		var ang := float(k) / float(bins) * TAU
		var dir := Vector2(cos(ang), sin(ang))
		var t := 2.0
		var limit := float(mini(g.sx, g.sy)) * 0.5
		while t < limit:
			var x := int(floorf(cx + dir.x * t))
			var y := int(floorf(cy + dir.y * t))
			var hit := false
			for z in g.sz:
				if g.get_at(x, y, z) != 0:
					hit = true
					break
			if hit:
				first_hit[k] = t
				break
			t += 0.5
		best = minf(best, first_hit[k])
	_radius = best if best < 1e8 else 40.0
	# bins where the ring's inner edge is missing = a gap
	var gap_sum := Vector2.ZERO
	var gap_n := 0
	for k in bins:
		if first_hit[k] > _radius + 6.0:
			var ang := float(k) / float(bins) * TAU
			gap_sum += Vector2(cos(ang), sin(ang))
			gap_n += 1
	_gap_angle = atan2(gap_sum.y, gap_sum.x) if gap_n > 0 and gap_sum.length() > 0.01 else NAN


## Radius of the ring opening in metres, measured from the grid.
func ring_radius() -> float:
	return _radius


## True when the segment prev -> now crosses the ring plane (the gate's z) inside 0.9 x the opening radius.
func passes(prev: Vector3, now: Vector3) -> bool:
	var xf := global_transform if is_inside_tree() else transform
	var n := xf.basis.z.normalized()
	var d0 := (prev - xf.origin).dot(n)
	var d1 := (now - xf.origin).dot(n)
	if is_equal_approx(d0, d1):
		return false
	if (d0 > 0.0 and d1 > 0.0) or (d0 < 0.0 and d1 < 0.0):
		return false
	var p := prev + (now - prev) * (d0 / (d0 - d1))
	return p.distance_to(xf.origin) <= ring_radius() * 0.9


## Distance in front of the ring (system side, -z) at which the HUD marks where to enter, metres.
const ENTRY_DIST_M := 150.0


## True when `pos` is on the entering side of the ring: the front, which faces the system and where travel starts.
## Both sides of his own gate are.
func on_entry_side(pos: Vector3) -> bool:
	if own:
		return true
	var xf := global_transform if is_inside_tree() else transform
	return (pos - xf.origin).dot(xf.basis.z) < 0.0


## The direction through the gate for a ship coming from `from`: the axis of a ring, on his own gate from either side.
func through_axis(from: Vector3) -> Vector3:
	var xf := global_transform if is_inside_tree() else transform
	var z := xf.basis.z.normalized()
	return -z if own and (from - xf.origin).dot(z) > 0.0 else z


## World point `ENTRY_DIST_M` in front of the ring on its axis: fly through the ring from there.
func entry_point() -> Vector3:
	var xf := global_transform if is_inside_tree() else transform
	return xf.origin - xf.basis.z.normalized() * ENTRY_DIST_M


## Where `pos` sits in the ring's frame: {"radial": distance from the axis, "axial": signed distance along it
## (negative = entry side)}.
func ring_frame(pos: Vector3) -> Dictionary:
	var xf := global_transform if is_inside_tree() else transform
	var d := pos - xf.origin
	var axial := d.dot(xf.basis.z.normalized())
	var radial := (d - xf.basis.z.normalized() * axial).length()
	return {"radial": radial, "axial": axial}


## True when `pos` lies inside the solid ring: its band (inner radius to the outer cell edge) and its depth, grown
## by `slack` metres. A ship centred there is in or against the voxels, not in the opening.
func in_ring_body(pos: Vector3, slack: float) -> bool:
	if own:
		return false   # the work's own collision holds its shape
	var f := ring_frame(pos)
	var half_depth := ring_depth() * 0.5
	var outer := float(mini(grid.sx, grid.sy)) * 0.5
	return absf(f["axial"] as float) <= half_depth + slack and (f["radial"] as float) >= _radius - slack \
			and (f["radial"] as float) <= outer + slack


## Depth of the ring along its axis, metres (the grid's cells are 1 m).
func ring_depth() -> float:
	return OWN_DEPTH_M if own else float(grid.sz)


## Gates cannot be hurt.
func damage_sphere(_world_pos: Vector3, _radius_m: float, _amount: float, _mult_hull: float, _mult_rock: float, _source: Node = null) -> PackedByteArray:
	return PackedByteArray()


## Typed damage (Combat 2 beams, blasts) bypasses `damage_sphere`; gates cannot be hurt that way either.
func damage_typed(_world_pos: Vector3, _radius_m: float, _amount: float, _dtype: int, _source: Node = null, _rock_mult: float = -1.0) -> PackedByteArray:
	return PackedByteArray()


## Lane state (Galaxy.Lane) and the label the HUD shows on the marker.
func set_lane_state(state: int, text: String) -> void:
	lane_state = state
	if not own:
		label = text   # his own gate keeps its name
	if _film == null:
		return
	var open := state == 0
	var locked := state == 1
	var damaged := state == 2
	_film.visible = not damaged
	_film_mat.set_shader_parameter("locked", 1.0 if locked else 0.0)
	var accent := FactionKits.get_kit(faction).accent
	var tint := Color(1.0, 0.18, 0.1) if locked else accent.lerp(Color(0.6, 0.9, 1.0), 0.55).lightened(0.12)
	_film_mat.set_shader_parameter("tint", tint)
	if _label3d != null:
		_label3d.visible = (locked or own) and label != ""
		_label3d.text = label
	if _sparks != null:
		_sparks.emitting = damaged
		_sparks.visible = damaged
	if not open and not locked and not damaged:
		_film.visible = false


## Pulse while a ship spools up at this gate: `t` 0..1 brightens the film.
func charge(t: float) -> void:
	if _film_mat != null:
		_film_mat.set_shader_parameter("charge", clampf(t, 0.0, 1.0))


## Where a ship that arrives through this gate appears: 120 m in front of the ring, facing away from it. In front of
## his own gate the work is in the way: clear of it by the length of the arriving ship (`ship_m`) and more.
func exit_transform(ship_m := 0.0) -> Transform3D:
	var xf := global_transform if is_inside_tree() else transform
	var fwd := -xf.basis.z.normalized()
	var ahead := OWN_DEPTH_M * 0.5 + maxf(ship_m * 1.5, OWN_CLEAR_M) if own else 120.0
	return Transform3D(xf.basis, xf.origin + fwd * ahead)


func _build_film() -> void:
	if _film != null:
		return
	var shader := Shader.new()
	shader.code = FILM_SHADER
	_film_mat = ShaderMaterial.new()
	_film_mat.shader = shader
	_film = MeshInstance3D.new()
	_film.name = "Film"
	var quad := QuadMesh.new()
	quad.size = Vector2(_radius * 2.0, _radius * 2.0)
	_film.mesh = quad
	_film.material_override = _film_mat
	_film.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_film)
	_label3d = Label3D.new()
	_label3d.name = "Label"
	_label3d.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_label3d.font_size = 48
	_label3d.pixel_size = 0.12
	_label3d.outline_size = 12
	_label3d.modulate = Color(1.0, 0.45, 0.35)
	_label3d.no_depth_test = true
	_label3d.visible = false
	add_child(_label3d)
	_sparks = CPUParticles3D.new()
	_sparks.name = "Sparks"
	_sparks.amount = 40
	_sparks.lifetime = 1.1
	_sparks.preprocess = 1.0
	_sparks.local_coords = false
	_sparks.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	_sparks.emission_sphere_radius = 3.0
	_sparks.direction = Vector3.ZERO
	_sparks.spread = 180.0
	_sparks.initial_velocity_min = 4.0
	_sparks.initial_velocity_max = 14.0
	_sparks.gravity = Vector3.ZERO
	var ball := SphereMesh.new()
	ball.radius = 0.25
	ball.height = 0.5
	ball.radial_segments = 6
	ball.rings = 3
	var sm := StandardMaterial3D.new()
	sm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	sm.albedo_color = Color(1.0, 0.7, 0.3)
	sm.emission_enabled = true
	sm.emission = Color(1.0, 0.55, 0.2)
	sm.emission_energy_multiplier = 3.0
	ball.material = sm
	_sparks.mesh = ball
	_sparks.visible = false
	_sparks.emitting = false
	add_child(_sparks)
	if not is_nan(_gap_angle):
		_sparks.position = Vector3(cos(_gap_angle), sin(_gap_angle), 0.0) * (_radius + 5.0)
	_label3d.position = Vector3(0.0, 0.0, 0.0)
