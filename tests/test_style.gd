extends SceneTree
## Style-sheet rules (P3): palette and function rules checked on the cut tiles.
## Run: godot --audio-driver Dummy --headless --path . --script tests/test_style.gd

const ROLES_WARNING: Array[int] = [Roles.WEAPON, Roles.TURRET_SOCKET, Roles.MOUNT_METAL]
const ROLES_ACCENT: Array[int] = [Roles.CARGO, Roles.CARGO_SHELL, Roles.STORAGE]
const SIDE := 64

var _failed := 0


func _check(name: String, ok: bool, reason := "") -> void:
	if ok:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run()


static func _lin(c: float) -> float:
	return c / 12.92 if c <= 0.04045 else pow((c + 0.055) / 1.055, 2.4)


## sRGB colour (0..1) to OKLab.
static func oklab(r: float, g: float, b: float) -> Vector3:
	var lr := _lin(r)
	var lg := _lin(g)
	var lb := _lin(b)
	var l := pow(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb, 1.0 / 3.0)
	var m := pow(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb, 1.0 / 3.0)
	var s := pow(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb, 1.0 / 3.0)
	return Vector3(
		0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
		1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
		0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)


## Box-downscaled 64 px copy as sRGB floats (3 per pixel) of an RGB8 image of any size multiple of 64.
static func _small(img: Image) -> PackedFloat32Array:
	img.convert(Image.FORMAT_RGB8)
	var w := img.get_width()
	var f := w / SIDE
	var data := img.get_data()
	var out := PackedFloat32Array()
	out.resize(SIDE * SIDE * 3)
	var inv := 1.0 / float(f * f * 255)
	for y in SIDE:
		for x in SIDE:
			var sr := 0
			var sg := 0
			var sb := 0
			for dy in f:
				var row := ((y * f + dy) * w + x * f) * 3
				for dx in f:
					var o := row + dx * 3
					sr += data[o]
					sg += data[o + 1]
					sb += data[o + 2]
			var i := (y * SIDE + x) * 3
			out[i] = sr * inv
			out[i + 1] = sg * inv
			out[i + 2] = sb * inv
	return out


static func _kmeans3(lab: PackedVector3Array) -> Array[Vector3]:
	var n := lab.size()
	var idx: Array[int] = []
	idx.resize(n)
	for i in n:
		idx[i] = i
	idx.sort_custom(func(a: int, b: int) -> bool: return lab[a].x < lab[b].x or (lab[a].x == lab[b].x and a < b))
	var c: Array[Vector3] = []
	for i in 3:
		c.append(lab[idx[int(n * (2 * i + 1) / 6.0)]])
	var assign := PackedInt32Array()
	assign.resize(n)
	for _it in 16:
		var sum: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO, Vector3.ZERO]
		var cnt := [0, 0, 0]
		for i in n:
			var p := lab[i]
			var best := 0
			var bd := p.distance_squared_to(c[0])
			for j in range(1, 3):
				var d := p.distance_squared_to(c[j])
				if d < bd:
					bd = d
					best = j
			assign[i] = best
			sum[best] += p
			cnt[best] = (cnt[best] as int) + 1
		for j in 3:
			if (cnt[j] as int) > 0:
				c[j] = sum[j] / float(cnt[j] as int)
	return c


func _load_img(path: String) -> Image:
	if not FileAccess.file_exists(path):
		return null
	return Image.load_from_file(path)


func _run() -> void:
	var dir := ProjectSettings.globalize_path(TileLibrary.DIR)
	var emissive_grey := true
	var grey_bad := ""
	var glow_ok := true
	var glow_bad := ""
	for kit_id: int in [FactionKits.PLAYER, FactionKits.PIRATE, 3, 4, 5, 6]:
		var kit := FactionKits.get_kit(kit_id)
		var pal: Array[Vector3] = []
		for c in kit.palette():
			pal.append(oklab(c.r, c.g, c.b))
		var tol := kit.palette_tolerance
		var lum := {}
		var pal_fail := ""
		var warn_fail := ""
		var acc_fail := ""
		for role in Roles.FACTION_ROLES:
			var key := "%s_r%dc%d" % [kit.sheet, role / 4 + 1, role % 4 + 1]
			var img := _load_img(dir + key + ".png")
			if img == null:
				pal_fail += " %s(missing)" % key
				continue
			var rgb := _small(img)
			var emit := PackedFloat32Array()
			var eimg := _load_img(dir + key + "_emit.png")
			if eimg != null:
				var ed := eimg.duplicate() as Image
				ed.convert(Image.FORMAT_RGB8)
				var raw := ed.get_data()
				for i in range(0, raw.size(), 3):
					if absi(raw[i] - raw[i + 1]) > 1 or absi(raw[i] - raw[i + 2]) > 1:
						emissive_grey = false
						grey_bad = key
						break
				emit = _small(ed)
			var lab := PackedVector3Array()
			var all_lab := PackedVector3Array()
			var y_sum := 0.0
			for i in SIDE * SIDE:
				var o := i * 3
				var p := oklab(rgb[o], rgb[o + 1], rgb[o + 2])
				all_lab.append(p)
				y_sum += 0.2126 * rgb[o] + 0.7152 * rgb[o + 1] + 0.0722 * rgb[o + 2]
				if emit.is_empty() or emit[o] <= 0.15:
					lab.append(p)
			lum[role] = y_sum / (SIDE * SIDE)
			for cen in _kmeans3(lab):
				var best := 1e9
				for q in pal:
					best = minf(best, cen.distance_to(q))
				if best > tol:
					pal_fail += " %s(%.3f)" % [key, best]
			var near_warn := 0
			var near_acc := 0
			for p in all_lab:
				if p.distance_to(pal[4]) < tol:
					near_warn += 1
				if p.distance_to(pal[2]) < tol:
					near_acc += 1
			if ROLES_WARNING.has(role) and near_warn < 0.03 * SIDE * SIDE:
				warn_fail += " %s(%.3f)" % [key, near_warn / float(SIDE * SIDE)]
			if ROLES_ACCENT.has(role) and near_acc < 0.05 * SIDE * SIDE:
				acc_fail += " %s(%.3f)" % [key, near_acc / float(SIDE * SIDE)]
		_check("%s: 3 dominant colours of every tile lie within palette_tolerance of the palette" % kit.display_name, pal_fail == "", pal_fail)
		_check("%s: ARMOR mean luminance <= 0.85 x HULL" % kit.display_name,
			lum.has(Roles.ARMOR) and lum.has(Roles.HULL) and (lum[Roles.ARMOR] as float) <= 0.85 * (lum[Roles.HULL] as float),
			"%s / %s" % [lum.get(Roles.ARMOR), lum.get(Roles.HULL)])
		_check("%s: WEAPON, TURRET_SOCKET, MOUNT_METAL have >= 3 %% warning colour" % kit.display_name, warn_fail == "", warn_fail)
		_check("%s: CARGO, CARGO_SHELL, STORAGE have >= 5 %% accent" % kit.display_name, acc_fail == "", acc_fail)

		# Every functional glow role in the kit's body material equals Roles.GLOW_COLOUR.
		var body := VoxelBody.new()
		var mat := body._get_material(1.0, kit.id) as ShaderMaterial
		var table := mat.get_shader_parameter("glow_by_layer") as PackedVector3Array
		for role: int in Roles.GLOW_COLOUR:
			var want := (Roles.GLOW_COLOUR[role] as Color).srgb_to_linear()
			var layer := kit.role_layer()[role]
			if TileLibrary.role_of_layer(layer) != role:
				continue  # no tile of its own yet (ore roles 30/31 until their art lands, plan W-art)
			if table.size() < 160 or absf(table[layer].x - want.r) > 0.01 or absf(table[layer].y - want.g) > 0.01 or absf(table[layer].z - want.b) > 0.01:
				glow_ok = false
				glow_bad += " %s/%s" % [kit.display_name, Roles.NAME[role]]
		body.free()

	# World sheet: its emission masks and files are present too.
	for layer in TileLibrary.WORLD_LAYERS:
		var eimg := _load_img(dir + TileLibrary.tile_key(layer) + "_emit.png")
		if eimg != null:
			var ed := eimg.duplicate() as Image
			ed.convert(Image.FORMAT_RGB8)
			var raw := ed.get_data()
			for i in range(0, raw.size(), 3):
				if absi(raw[i] - raw[i + 1]) > 1 or absi(raw[i] - raw[i + 2]) > 1:
					emissive_grey = false
					grey_bad = TileLibrary.tile_key(layer)
					break
	_check("all emission masks are greyscale", emissive_grey, grey_bad)
	_check("functional glow roles in the kit materials equal Roles.GLOW_COLOUR", glow_ok, glow_bad)

	print("failed: ", _failed)
	quit(_failed)
