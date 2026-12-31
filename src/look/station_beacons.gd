class_name StationBeacons
extends MultiMeshInstance3D
## What a station shows from far: additive points on its lit cells and navigation lights at its extremes, held at a
## smallest size on screen so that they read at kilometres, where the chunks have become a few dark pixels. They fade in
## with the distance; up close the lamps of the hull do the work. One MultiMesh, one draw call, no physics.

## Lamp cells are thinned to one per block of this edge (cells), and to at most `MAX_LAMPS`.
const CLUSTER := 20
const MAX_LAMPS := 110
const WINDOW_COL := Color(1.0, 0.82, 0.55)
const SHADER := """
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled;

uniform float fade_from = 300.0;
uniform float fade_full = 900.0;
// Smallest width of a point on screen, as a share of the viewport height.
uniform float min_screen = 0.0045;

varying float fade;
varying float blink;

void vertex() {
	vec3 centre = (MODELVIEW_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	float dist = length(centre);
	fade = smoothstep(fade_from, fade_full, dist);
	float size = max(INSTANCE_CUSTOM.x, dist * 2.0 / abs(PROJECTION_MATRIX[1][1]) * min_screen * INSTANCE_CUSTOM.z);
	// pulled towards the camera, so that the point is not half buried in its own lamp
	centre -= normalize(centre) * min(dist * 0.5, 4.0);
	POSITION = PROJECTION_MATRIX * vec4(centre + VERTEX * size * step(0.001, fade), 1.0);
	float phase = INSTANCE_CUSTOM.y;
	blink = phase < 0.0 ? 1.0 : step(0.82, fract(TIME * 0.6 + phase)) * 1.6 + 0.15;
}

void fragment() {
	float r = length(UV - vec2(0.5)) * 2.0;
	float core = 1.0 - smoothstep(0.25, 1.0, r);
	ALBEDO = COLOR.rgb * core * fade * blink * 1.8;
	ALPHA = 1.0;
}
"""

static var _mesh: QuadMesh


## Adds the lights of `body`'s grid as a child named "Beacons" (main thread).
static func attach(body: VoxelBody) -> void:
	var g := body.grid
	if g == null:
		return
	var points: Array[Array] = []  # [position, colour, size m, blink phase or -1, share of the smallest screen size]
	for p in _lamps(g):
		points.append([_local(body, p), WINDOW_COL, 1.6, -1.0, 0.7])
	if points.is_empty():
		return
	# navigation lights at the outermost lamps (mast tips are lamps): red to port, green to starboard, white on top, a
	# slow white strobe at both ends
	var ends: Array[Vector3] = []
	for axis: int in [0, 0, 1, 2, 2]:
		ends.append(points[0][0] as Vector3)
	for pt in points:
		var at := pt[0] as Vector3
		if at.x < ends[0].x:
			ends[0] = at
		if at.x > ends[1].x:
			ends[1] = at
		if at.y > ends[2].y:
			ends[2] = at
		if at.z < ends[3].z:
			ends[3] = at
		if at.z > ends[4].z:
			ends[4] = at
	points.append([ends[0], Color(1.0, 0.1, 0.08), 2.4, -1.0, 1.7])
	points.append([ends[1], Color(0.1, 1.0, 0.25), 2.4, -1.0, 1.7])
	points.append([ends[2], Color(0.95, 0.97, 1.0), 2.4, -1.0, 1.5])
	points.append([ends[3], Color(0.95, 0.97, 1.0), 2.4, 0.0, 2.2])
	points.append([ends[4], Color(0.95, 0.97, 1.0), 2.4, 0.5, 2.2])
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = _quad()
	mm.instance_count = points.size()
	var box := AABB(points[0][0] as Vector3, Vector3.ZERO)
	for k in points.size():
		var pt := points[k]
		mm.set_instance_transform(k, Transform3D(Basis.IDENTITY, pt[0] as Vector3))
		mm.set_instance_color(k, pt[1] as Color)
		mm.set_instance_custom_data(k, Color(pt[2] as float, pt[3] as float, pt[4] as float, 0.0))
		box = box.expand(pt[0] as Vector3)
	var b := StationBeacons.new()
	b.name = "Beacons"
	b.multimesh = mm
	# the points grow with distance, far past their mesh box
	b.custom_aabb = box.grow(40.0)
	b.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	body.add_child(b)


func count() -> int:
	return multimesh.instance_count


static func _quad() -> QuadMesh:
	if _mesh == null:
		var sh := Shader.new()
		sh.code = SHADER
		var mat := ShaderMaterial.new()
		mat.shader = sh
		_mesh = QuadMesh.new()
		_mesh.size = Vector2.ONE
		_mesh.material = mat
	return _mesh


static func _local(body: VoxelBody, c: Vector3i) -> Vector3:
	return body.origin_offset + (Vector3(c) + Vector3(0.5, 0.5, 0.5)) * body.voxel_size


## One lamp cell per cluster, evenly thinned to `MAX_LAMPS`.
static func _lamps(g: VoxelGrid) -> Array[Vector3i]:
	var seen := {}
	var out: Array[Vector3i] = []
	var i := g.cells.find(Blocks.LIGHT)
	while i >= 0:
		var c := g.coords(i)
		var key := c / CLUSTER
		if not seen.has(key):
			seen[key] = true
			out.append(c)
		i = g.cells.find(Blocks.LIGHT, i + 1)
	if out.size() <= MAX_LAMPS:
		return out
	var thin: Array[Vector3i] = []
	for k in MAX_LAMPS:
		thin.append(out[k * out.size() / MAX_LAMPS])
	return thin
