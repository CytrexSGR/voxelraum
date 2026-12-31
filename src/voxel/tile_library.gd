class_name TileLibrary
extends RefCounted
## Texture2DArrays for the voxel shader, built once from assets/tiles (tools/make_tiles.py cuts the style
## sheets into them). One layer per (sheet, role). Layer order: world 0..5 (rock, ore), player 6..29, pirate
## 30..53, the two World 1 ores 54..55 (cells r2c3, r2c4 of the world sheet, roles 30 and 31), then the faction
## sheets shipwrights, cranefolk, salvagers, lumen with 24 layers each from 56 = 152 layers.
## `albedo()` holds the tiles (RGB), `emission()` a greyscale glow mask per tile (black where a tile does
## not glow); the glow COLOUR is not in the texture (Roles.GLOW_COLOUR / kit). Both carry mipmaps and are
## stored VRAM-compressed (BC1) so the 152 layers cost less memory than the old 54 did uncompressed.

const DIR := "res://assets/tiles/"
const SIZE := 512
const EMIT_SIZE := 256
const SHEETS: Array[String] = ["world", "player", "pirate", "shipwrights", "cranefolk", "salvagers", "lumen"]
const WORLD_LAYERS := 6
const ORE_FIRST := 54
const ORE_LAYERS := 2
const FACTION_FIRST := 56
const LAYER_COUNT := 152

static var _albedo: Texture2DArray
static var _emission: Texture2DArray
## Tiles that were not found on disk at the last build (tests read it; "world/player" are errors, others
## fall back to the player tile).
static var missing: Array[String] = []
static var _exists: Dictionary = {}
## Filled by the worker threads of `_build`, one slot each.
static var _loaded_albedo: Array = []
static var _loaded_emission: Array = []

## A release template cannot compress images (Image.compress is editor only), so a build does not carry the PNG tiles but
## the finished layers: tools/export_game.sh writes this file into the package (tools/bake_tile_arrays.gd). The project
## folder has the tiles and builds from them; the file is only read where they are absent.
const BAKED := "res://assets/look/tile_arrays.bin"
const BAKE_MAGIC := 0x41545856
const BAKE_VERSION := 1
## In a build: one byte per layer, 1 where the tile of the layer exists (what the PNG test says in the project folder).
static var _baked_has := PackedByteArray()
static var _baked_read := false


static func albedo() -> Texture2DArray:
	if _albedo == null:
		_build()
	return _albedo


static func emission() -> Texture2DArray:
	if _emission == null:
		_build()
	return _emission


## First layer of sheet number `si` (index into SHEETS, 1 or more).
static func _sheet_base(si: int) -> int:
	if si <= 2:
		return WORLD_LAYERS + (si - 1) * Roles.FACTION_ROLES
	return FACTION_FIRST + (si - 3) * Roles.FACTION_ROLES


## Layer of the tile for `role` on `sheet` ("world", "player", "pirate", a faction sheet, anything else =
## player). World roles (ROCK.., ore) always come from the world sheet; a sheet without a file for the role
## falls back to the player sheet. Roles beyond the 32 named ones give the player HULL layer.
static func layer_of(sheet: String, role: int) -> int:
	if role >= Roles.FACTION_ROLES:
		var w := role - Roles.FACTION_ROLES
		if w < WORLD_LAYERS:
			return w
		if w < WORLD_LAYERS + ORE_LAYERS:
			return ORE_FIRST + (w - WORLD_LAYERS)
		return WORLD_LAYERS + Roles.HULL
	if role < 0:
		return WORLD_LAYERS + Roles.HULL
	var si := SHEETS.find(sheet)
	if si <= 0:
		return WORLD_LAYERS + role
	var layer := _sheet_base(si) + role
	if not _has_file(layer):
		return WORLD_LAYERS + role
	return layer


## The role a layer holds (0..31), for the glow colour table.
static func role_of_layer(layer: int) -> int:
	if layer < WORLD_LAYERS:
		return Roles.FACTION_ROLES + layer
	if layer < FACTION_FIRST and layer >= ORE_FIRST:
		return Roles.FACTION_ROLES + WORLD_LAYERS + (layer - ORE_FIRST)
	if layer >= FACTION_FIRST:
		return (layer - FACTION_FIRST) % Roles.FACTION_ROLES
	return (layer - WORLD_LAYERS) % Roles.FACTION_ROLES


## "player_r3c2" etc: file name stem of a layer (sheets are 4 columns wide).
static func tile_key(layer: int) -> String:
	if layer < WORLD_LAYERS:
		return "world_r%dc%d" % [layer / 4 + 1, layer % 4 + 1]
	if layer >= ORE_FIRST and layer < FACTION_FIRST:
		var w := WORLD_LAYERS + layer - ORE_FIRST
		return "world_r%dc%d" % [w / 4 + 1, w % 4 + 1]
	var si := 3 + (layer - FACTION_FIRST) / Roles.FACTION_ROLES
	if layer < ORE_FIRST:
		si = 1 + (layer - WORLD_LAYERS) / Roles.FACTION_ROLES
	var k := role_of_layer(layer)
	return "%s_r%dc%d" % [SHEETS[si], k / 4 + 1, k % 4 + 1]


static func _path(key: String) -> String:
	return ProjectSettings.globalize_path(DIR + key + ".png")


static func _from_bake() -> bool:
	return not FileAccess.file_exists(_path(tile_key(0))) and FileAccess.file_exists(BAKED)


static func _has_file(layer: int) -> bool:
	if _from_bake():
		if not _baked_read:
			_baked_read = true
			var f := _open_baked(BAKED)
			_baked_has = f.get_buffer(LAYER_COUNT) if f != null else PackedByteArray()
		return layer < _baked_has.size() and _baked_has[layer] == 1
	if not _exists.has(layer):
		_exists[layer] = FileAccess.file_exists(_path(tile_key(layer)))
	return _exists[layer] as bool


static func _load(path: String, size: int) -> Image:
	if not FileAccess.file_exists(path):
		return null
	var img := Image.load_from_file(path)
	if img == null or img.is_empty():
		return null
	img.convert(Image.FORMAT_RGB8)
	if img.get_width() != size or img.get_height() != size:
		img.resize(size, size, Image.INTERPOLATE_LANCZOS)
	return img


static func _build() -> void:
	missing.clear()
	var images := read_baked(BAKED) if _from_bake() else images_from_tiles()
	if images.is_empty():
		push_error("TileLibrary: unreadable " + BAKED)
		return
	var ta := Texture2DArray.new()
	ta.create_from_images(images["albedo"] as Array[Image])
	var te := Texture2DArray.new()
	te.create_from_images(images["emission"] as Array[Image])
	_albedo = ta
	_emission = te


## The layers built from the PNG tiles: {"albedo": Array[Image], "emission": Array[Image], "has": PackedByteArray}.
## Loading and scaling the 152 tiles is spread over the worker threads (one after the other it took 1.5 s of the start). The
## compression stays on this thread: it uses the pool itself and hangs when it is called from inside a pool task.
static func images_from_tiles() -> Dictionary:
	missing.clear()
	_exists.clear()
	_loaded_albedo.resize(LAYER_COUNT)
	_loaded_emission.resize(LAYER_COUNT)
	var task := WorkerThreadPool.add_group_task(_build_layer, LAYER_COUNT, -1, true)
	WorkerThreadPool.wait_for_group_task_completion(task)
	var alb: Array[Image] = []
	var emi: Array[Image] = []
	var has := PackedByteArray()
	for layer in LAYER_COUNT:
		var a := _loaded_albedo[layer] as Image
		has.append(1 if a != null else 0)
		if a == null:
			var key := tile_key(layer)
			missing.append(key)
			if layer < WORLD_LAYERS + Roles.FACTION_ROLES or (layer >= ORE_FIRST and layer < FACTION_FIRST):
				push_error("TileLibrary: missing tile " + key)
				a = Image.create_empty(SIZE, SIZE, false, Image.FORMAT_RGB8)
				a.fill(Color(0.5, 0.0, 0.5))
				a.generate_mipmaps()
				_compress(a)
			else:
				# A sheet without this role: the player tile (layer_of never points here).
				a = alb[WORLD_LAYERS + role_of_layer(layer)].duplicate() as Image
		else:
			_compress(a)
		alb.append(a)
		emi.append(_loaded_emission[layer] as Image)
	_loaded_albedo.clear()
	_loaded_emission.clear()
	_exists.clear()
	return {"albedo": alb, "emission": emi, "has": has}


## Writes the layers of the tiles to `path` (the export does this; needs an editor binary for the compression).
static func bake(path: String) -> Error:
	var images := images_from_tiles()
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_32(BAKE_MAGIC)
	f.store_32(BAKE_VERSION)
	f.store_32(LAYER_COUNT)
	f.store_buffer(images["has"] as PackedByteArray)
	for key: String in ["albedo", "emission"]:
		var raw := PackedByteArray()
		for img: Image in images[key] as Array[Image]:
			raw.append_array(img.get_data())
		var packed := raw.compress(FileAccess.COMPRESSION_ZSTD)
		f.store_32(raw.size())
		f.store_32(packed.size())
		f.store_buffer(packed)
	return OK


## The file positioned at the tile mask, null when it is missing or of another kind.
static func _open_baked(path: String) -> FileAccess:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_32() != BAKE_MAGIC or f.get_32() != BAKE_VERSION or f.get_32() != LAYER_COUNT:
		return null
	return f


## What `bake` wrote, in the shape of `images_from_tiles`; empty when the file is missing or of another kind.
static func read_baked(path: String) -> Dictionary:
	var f := _open_baked(path)
	if f == null:
		return {}
	var out := {"has": f.get_buffer(LAYER_COUNT)}
	for key: String in ["albedo", "emission"]:
		var raw_size := f.get_32()
		var packed_size := f.get_32()
		var raw := f.get_buffer(packed_size).decompress(raw_size, FileAccess.COMPRESSION_ZSTD)
		if raw.size() != raw_size or raw_size % LAYER_COUNT != 0:
			return {}
		var side := SIZE if key == "albedo" else EMIT_SIZE
		var format := Image.FORMAT_DXT1 if key == "albedo" else Image.FORMAT_L8
		var step := raw_size / LAYER_COUNT
		var images: Array[Image] = []
		for layer in LAYER_COUNT:
			images.append(Image.create_from_data(side, side, true, format, raw.slice(layer * step, (layer + 1) * step)))
		out[key] = images
	return out


## One layer on a worker thread: the albedo with mipmaps (null when the file is missing) and the emission mask.
static func _build_layer(layer: int) -> void:
	var key := tile_key(layer)
	var a := _load(_path(key), SIZE)
	if a != null:
		a.generate_mipmaps()
	var e := _load(_path(key + "_emit"), EMIT_SIZE)
	if e == null:
		e = Image.create_empty(EMIT_SIZE, EMIT_SIZE, false, Image.FORMAT_RGB8)
	e.convert(Image.FORMAT_L8)
	e.generate_mipmaps()
	_loaded_albedo[layer] = a
	_loaded_emission[layer] = e


## BC1 for the albedo: 152 layers at 512 px are 26 MB compressed, against 56 MB for the old 54 uncompressed.
static func _compress(a: Image) -> void:
	a.compress(Image.COMPRESS_S3TC, Image.COMPRESS_SOURCE_SRGB)
