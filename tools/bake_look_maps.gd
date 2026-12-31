extends SceneTree
## Derives the surface maps of the look from the tiles and writes assets/look/surface_maps.bin (src/look/surface_maps.gd).
## Run again after the tiles or anything in here changed; tests/test_look_surface.gd says when:
##   tools/slot_godot.sh --headless --path . --script tools/bake_look_maps.gd

const SurfaceMaps := preload("res://src/look/surface_maps.gd")

## Height to normal factor.
const NORMAL_GAIN := 2.0

static var _derived: Array = []


func _init() -> void:
	var t := Time.get_ticks_msec()
	_derived.resize(TileLibrary.LAYER_COUNT)
	var task := WorkerThreadPool.add_group_task(_derive_layer, TileLibrary.LAYER_COUNT)
	WorkerThreadPool.wait_for_group_task_completion(task)
	# Compression stays on this thread: it uses the pool itself and hangs when it is called from inside a pool task.
	var normal: Array[Image] = []
	var surface: Array[Image] = []
	for layer in TileLibrary.LAYER_COUNT:
		var pair: Array[Image] = []
		pair.assign(_derived[layer] as Array)
		for img in pair:
			img.compress_from_channels(Image.COMPRESS_S3TC, Image.USED_CHANNELS_RG)
		normal.append(pair[0])
		surface.append(pair[1])
	_derived.clear()
	DirAccess.make_dir_recursive_absolute(SurfaceMaps.PATH.get_base_dir())
	var err := SurfaceMaps.write(SurfaceMaps.PATH, SurfaceMaps.source_hash(), normal, surface, noise_image())
	print("BAKE %s layers=%d bytes=%d ms=%d err=%d" % [SurfaceMaps.PATH, normal.size(),
			FileAccess.get_file_as_bytes(SurfaceMaps.PATH).size(), Time.get_ticks_msec() - t, err])
	quit(0 if err == OK else 1)


static func _derive_layer(layer: int) -> void:
	_derived[layer] = derive(layer)


## Four tileable noises in one texture (r scratches, g blotches, b grain, a chips).
static func noise_image() -> Image:
	var size := SurfaceMaps.NOISE_SIZE
	var bytes := PackedByteArray()
	bytes.resize(size * size * 4)
	var specs := [[FastNoiseLite.TYPE_SIMPLEX_SMOOTH, 0.05, 4], [FastNoiseLite.TYPE_SIMPLEX_SMOOTH, 0.016, 4],
			[FastNoiseLite.TYPE_VALUE, 0.35, 2], [FastNoiseLite.TYPE_SIMPLEX_SMOOTH, 0.045, 5]]
	for c in 4:
		var n := FastNoiseLite.new()
		n.seed = 20261222 + c * 17
		n.noise_type = specs[c][0]
		n.frequency = specs[c][1]
		n.fractal_octaves = specs[c][2]
		var img := n.get_seamless_image(size, size)
		img.convert(Image.FORMAT_L8)
		var d := img.get_data()
		for i in size * size:
			bytes[i * 4 + c] = d[i]
	var out := Image.create_from_data(size, size, false, Image.FORMAT_RGBA8, bytes)
	out.generate_mipmaps()
	return out


## [normal (x, y), surface (cavity, paint mask)] of one tile layer, both RG8 with mipmaps.
static func derive(layer: int) -> Array[Image]:
	var s := SurfaceMaps.SIZE
	var img := Image.load_from_file(ProjectSettings.globalize_path(SurfaceMaps.tile_path(layer)))
	img.convert(Image.FORMAT_RGB8)
	img.resize(s, s, Image.INTERPOLATE_LANCZOS)
	var rgb := img.get_data()
	# Local mean: box-filtered down to 32 px and back.
	var low := img.duplicate() as Image
	low.shrink_x2()
	low.shrink_x2()
	low.shrink_x2()
	low.resize(s, s, Image.INTERPOLATE_BILINEAR)
	var mean := low.get_data()
	var height := PackedFloat32Array()
	height.resize(s * s)
	var surf := PackedByteArray()
	surf.resize(s * s * 2)
	for i in s * s:
		var r := float(rgb[i * 3]) / 255.0
		var g := float(rgb[i * 3 + 1]) / 255.0
		var b := float(rgb[i * 3 + 2]) / 255.0
		var hi := maxf(r, maxf(g, b))
		var sat := hi - minf(r, minf(g, b))
		var paint := clampf((sat - 0.16) / 0.2, 0.0, 1.0)
		var lum := r * 0.3 + g * 0.6 + b * 0.1
		var m := float(mean[i * 3]) * (0.3 / 255.0) + float(mean[i * 3 + 1]) * (0.6 / 255.0) + float(mean[i * 3 + 2]) * (0.1 / 255.0)
		# Dark against the neighbourhood = recessed, bright (rivets, ribs) = a little raised. A dead zone keeps the
		# grain of the tile out of the height (it read as leather). Painted stripes are flat.
		var diff := lum - m
		diff = signf(diff) * maxf(absf(diff) - 0.045, 0.0)
		var h := clampf(diff * 5.0, -1.0, 0.25) * (1.0 - paint)
		height[i] = h
		surf[i * 2] = int(clampf(0.5 + h * 0.5, 0.0, 1.0) * 255.0)
		surf[i * 2 + 1] = int(paint * 255.0)
	# 3x3 smoothing: single texels would sparkle.
	var tmp := PackedFloat32Array()
	tmp.resize(s * s)
	for y in s:
		var row := y * s
		for x in s:
			tmp[row + x] = height[row + x] * 0.5 + (height[row + (x + 1) % s] + height[row + (x + s - 1) % s]) * 0.25
	for y in s:
		var up := ((y + s - 1) % s) * s
		var dn := ((y + 1) % s) * s
		var row := y * s
		for x in s:
			height[row + x] = tmp[row + x] * 0.5 + (tmp[up + x] + tmp[dn + x]) * 0.25
	var normal := PackedByteArray()
	normal.resize(s * s * 2)
	for y in s:
		var up := ((y + s - 1) % s) * s
		var dn := ((y + 1) % s) * s
		var row := y * s
		for x in s:
			var nx := -(height[row + (x + 1) % s] - height[row + (x + s - 1) % s]) * 0.5 * NORMAL_GAIN
			var ny := -(height[dn + x] - height[up + x]) * 0.5 * NORMAL_GAIN
			normal[(row + x) * 2] = int(clampf(nx * 0.5 + 0.5, 0.0, 1.0) * 255.0)
			normal[(row + x) * 2 + 1] = int(clampf(ny * 0.5 + 0.5, 0.0, 1.0) * 255.0)
	var out: Array[Image] = [Image.create_from_data(s, s, false, Image.FORMAT_RG8, normal),
			Image.create_from_data(s, s, false, Image.FORMAT_RG8, surf)]
	for o in out:
		o.generate_mipmaps()
	return out
