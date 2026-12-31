extends RefCounted
## The baked surface maps of the blocks and their file: tools/bake_look_maps.gd writes it, surface.gd loads it,
## tests/test_look_surface.gd compares it with the tiles. Per tile layer two BC5 images with mipmaps (normal x/y; cavity and
## paint mask), plus one noise texture. The data goes to the card as it lies in the file, only unpacked.

const PATH := "res://assets/look/surface_maps.bin"
## Side of one layer in pixels.
const SIZE := 256
const NOISE_SIZE := 256
const MAGIC := 0x4D4C5856
const VERSION := 1
const HASH_BYTES := 32


## The tile the maps of `layer` are derived from: its own, or the player tile of the role when a sheet has none.
static func tile_path(layer: int) -> String:
	var path := TileLibrary.DIR + TileLibrary.tile_key(layer) + ".png"
	if not FileAccess.file_exists(path):
		path = TileLibrary.DIR + TileLibrary.tile_key(TileLibrary.WORLD_LAYERS + TileLibrary.role_of_layer(layer)) + ".png"
	return path


## SHA-256 over the tile files the maps are derived from, in layer order.
static func source_hash() -> PackedByteArray:
	var h := HashingContext.new()
	h.start(HashingContext.HASH_SHA256)
	for layer in TileLibrary.LAYER_COUNT:
		h.update(FileAccess.get_file_as_bytes(tile_path(layer)))
	return h.finish()


static func write(path: String, hash: PackedByteArray, normal: Array[Image], surface: Array[Image], noise: Image) -> Error:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_32(MAGIC)
	f.store_32(VERSION)
	f.store_buffer(hash)
	f.store_32(normal.size())
	for images: Array[Image] in [normal, surface]:
		var raw := PackedByteArray()
		for img in images:
			raw.append_array(img.get_data())
		_store_blob(f, raw)
	_store_blob(f, noise.get_data())
	return OK


## {"hash": PackedByteArray, "normal": Array[Image], "surface": Array[Image], "noise": Image}; empty when the file is missing
## or of another version.
static func read(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_32() != MAGIC or f.get_32() != VERSION:
		return {}
	var hash := f.get_buffer(HASH_BYTES)
	var layers := f.get_32()
	var out := {"hash": hash}
	for key: String in ["normal", "surface"]:
		var raw := _get_blob(f)
		if raw.is_empty():
			return {}
		var step := raw.size() / layers
		var images: Array[Image] = []
		for i in layers:
			images.append(Image.create_from_data(SIZE, SIZE, true, Image.FORMAT_RGTC_RG, raw.slice(i * step, (i + 1) * step)))
		out[key] = images
	var noise := _get_blob(f)
	if noise.is_empty():
		return {}
	out["noise"] = Image.create_from_data(NOISE_SIZE, NOISE_SIZE, true, Image.FORMAT_RGBA8, noise)
	return out


static func _store_blob(f: FileAccess, raw: PackedByteArray) -> void:
	var packed := raw.compress(FileAccess.COMPRESSION_ZSTD)
	f.store_32(raw.size())
	f.store_32(packed.size())
	f.store_buffer(packed)


static func _get_blob(f: FileAccess) -> PackedByteArray:
	var size := f.get_32()
	var packed := f.get_buffer(f.get_32())
	return packed.decompress(size, FileAccess.COMPRESSION_ZSTD) if size > 0 else PackedByteArray()
