class_name EconSave
extends RefCounted
## S10 (docs/plan-sandbox-track.md, decisions.md 2026-12-13 "S10"): the compact save form of the economy block.
##
## `EconSim._dict(false)` is the exact legacy form (every float an int64 bit pattern in a string, one JSON object per site and
## per shipment, the route of every shipment as its own "a.b.c" string): about 50 KB at 168 h. `pack` turns that dict into
## format 2 (`"fmt": 2`) without losing a bit: the per-site numbers, the shipment rows and the loot go into binary blobs
## (base64 in the JSON), the 8-byte doubles are written as the same int64 pattern the legacy string holds, and the routes are a
## table that the shipment rows point into (route index instead of path). The hash form `_dict(true)` is not touched, so
## `EconSim.fingerprint()` and every golden stay as they are; `unpack` gives back exactly the legacy dict, so `from_dict` has one
## code path for both formats.
##
## Anything `pack` does not recognise (a shipment key it has no slot for, more items than a 32-bit mask holds, a malformed number)
## makes it return the legacy dict unchanged: a save is then bigger but never wrong. `tests/test_econ_save.gd` pins that the live
## shapes (stock and counters, fabric and home shipments) do pack.

const FMT := 2
## Shipment flags byte.
const F_IN := 1
const F_ROLL := 2
const F_BASE := 4
## The keys every shipment row has, and the three a home (port) shipment adds. A row with any other key set is not packed.
const SHIPMENT_CORE: Array[String] = ["id", "item", "units", "owner", "from_sid", "to_sid", "route", "hop", "enter", "leave", "in", "roll"]
const SHIPMENT_HOME: Array[String] = ["base", "side", "credits"]
## 3 counter families x `EconSim.BUCKETS` values per site.
const COUNTERS := 3 * EconSim.BUCKETS


## True when `d` is a block in the compact form.
static func is_packed(d: Dictionary) -> bool:
	return int(d.get("fmt", 1) as float) == FMT


## Legacy dict (`EconSim._dict(false)`) -> compact dict. Returns `d` itself when something does not fit the compact form.
static func pack(d: Dictionary) -> Dictionary:
	if Economy.ITEMS.size() > 32:
		return d
	var strings := _Strings.new()
	var routes := _Routes.new()
	var sites := _pack_sites(d.get("sites", {}) as Dictionary)
	var ships := _pack_shipments(d.get("shipments", []) as Array, strings, routes)
	var loot := _pack_loot(d.get("loot", {}) as Dictionary)
	# A blob always holds at least its count byte; an empty one means a part did not fit.
	if sites.is_empty() or ships.is_empty() or loot.is_empty():
		return d
	var out := {}
	for k: String in d:
		match k:
			"sites":
				out["sites"] = Marshalls.raw_to_base64(sites)
			"shipments":
				out["shipments"] = Marshalls.raw_to_base64(ships)
			"loot":
				out["loot"] = Marshalls.raw_to_base64(loot)
			_:
				out[k] = d[k]
	out["fmt"] = FMT
	out["routes"] = Marshalls.raw_to_base64(routes.blob())
	out["strings"] = strings.list
	return out


## Compact dict -> legacy dict. A dict that is not compact comes back unchanged (old saves, hand-made dicts); a blob that does not
## parse gives `{}` (the caller then warm-starts the economy as it does for a save without that part).
static func unpack(d: Dictionary) -> Dictionary:
	if not is_packed(d):
		return d
	var strings: Array[String] = []
	for s: Variant in d.get("strings", []) as Array:
		strings.append(str(s))
	var routes := _read_routes(Marshalls.base64_to_raw(str(d.get("routes", ""))))
	var out := {}
	for k: String in d:
		match k:
			"fmt", "routes", "strings":
				pass
			"sites":
				var sites: Variant = _unpack_sites(Marshalls.base64_to_raw(str(d[k])))
				if sites == null:
					return {}
				out["sites"] = sites
			"shipments":
				var ships: Variant = _unpack_shipments(Marshalls.base64_to_raw(str(d[k])), strings, routes)
				if ships == null:
					return {}
				out["shipments"] = ships
			"loot":
				var loot: Variant = _unpack_loot(Marshalls.base64_to_raw(str(d[k])))
				if loot == null:
					return {}
				out["loot"] = loot
			_:
				out[k] = d[k]
	return out


# --- numbers --------------------------------------------------------------------------------------------

## The int64 pattern of a legacy number string (`EconSim._snap` with step 0). `ok` false for anything else.
class _Bits:
	var ok := true
	var value := 0


static func _bits(v: Variant, out: _Bits) -> void:
	if not (v is String) or (v as String).is_empty() or not (v as String).is_valid_int():
		out.ok = false
		return
	out.value = (v as String).to_int()
	# `to_int` clamps a pattern it cannot hold; reading it back must give the same text or the pattern is not safe to store.
	if str(out.value) != (v as String):
		out.ok = false


static func _put_var(b: StreamPeerBuffer, v: int) -> void:
	var x := v
	while x >= 0x80:
		b.put_u8((x & 0x7F) | 0x80)
		x >>= 7
	b.put_u8(x)


static func _get_var(b: StreamPeerBuffer) -> int:
	var shift := 0
	var v := 0
	while shift < 63:
		var x := b.get_u8()
		v |= (x & 0x7F) << shift
		if x < 0x80:
			return v
		shift += 7
	return -1


static func _put_zig(b: StreamPeerBuffer, v: int) -> void:
	_put_var(b, (v << 1) ^ (v >> 63))


static func _get_zig(b: StreamPeerBuffer) -> int:
	var u := _get_var(b)
	return (u >> 1) ^ -(u & 1)


## Writes the entries of a sparse item dict ({"3": bits, ...}) as a mask and the patterns. False when it does not fit.
static func _put_sparse(b: StreamPeerBuffer, row: Dictionary) -> bool:
	var mask := 0
	var bits := {}
	var tmp := _Bits.new()
	for k: Variant in row:
		var i := (k as String).to_int() if k is String else -1
		if i < 0 or i >= Economy.ITEMS.size() or str(i) != (k as String):
			return false
		_bits(row[k], tmp)
		if not tmp.ok:
			return false
		mask |= 1 << i
		bits[i] = tmp.value
	b.put_u32(mask)
	for i in Economy.ITEMS.size():
		if bits.has(i):
			b.put_64(bits[i] as int)
	return true


static func _get_sparse(b: StreamPeerBuffer) -> Dictionary:
	var mask := b.get_u32()
	var out := {}
	for i in Economy.ITEMS.size():
		if mask & (1 << i) != 0:
			out[str(i)] = str(b.get_64())
	return out


# --- sites ----------------------------------------------------------------------------------------------

## Per site: id, flags (1 = counters, 2 = unmet), t, stock mask + patterns, [counter mask (18 bits) + non-zero patterns], [unmet].
## Returns an empty array when a site does not fit (the caller keeps the legacy dict).
static func _pack_sites(sites: Dictionary) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	_put_var(b, sites.size())
	var tmp := _Bits.new()
	for sid: Variant in sites:
		var row_v: Variant = sites[sid]
		if not (sid is String) or not (sid as String).is_valid_int() or not (row_v is Dictionary):
			return PackedByteArray()
		var row := row_v as Dictionary
		for k: String in row:
			if not ["s", "t", "b", "u"].has(k):
				return PackedByteArray()
		_put_zig(b, (sid as String).to_int())
		var has_b := row.has("b")
		var has_u := row.has("u")
		b.put_u8((1 if has_b else 0) | (2 if has_u else 0))
		_bits(row.get("t"), tmp)
		if not tmp.ok:
			return PackedByteArray()
		b.put_64(tmp.value)
		if not _put_sparse(b, row.get("s", {}) as Dictionary):
			return PackedByteArray()
		if has_b:
			var arr := row["b"] as Array
			if arr.size() != COUNTERS:
				return PackedByteArray()
			var mask := 0
			var vals: Array[int] = []
			for i in COUNTERS:
				_bits(arr[i], tmp)
				if not tmp.ok:
					return PackedByteArray()
				if tmp.value != 0:
					mask |= 1 << i
					vals.append(tmp.value)
			b.put_u32(mask)
			for v in vals:
				b.put_64(v)
		if has_u and not _put_sparse(b, row["u"] as Dictionary):
			return PackedByteArray()
	return b.data_array


static func _unpack_sites(raw: PackedByteArray) -> Variant:
	var b := StreamPeerBuffer.new()
	b.data_array = raw
	var n := _get_var(b)
	if n < 0:
		return null
	var out := {}
	for _i in n:
		if b.get_available_bytes() < 10:
			return null
		var sid := _get_zig(b)
		var flags := b.get_u8()
		var row := {}
		row["s"] = {}
		row["t"] = str(b.get_64())
		row["s"] = _get_sparse(b)
		if flags & 1 != 0:
			var mask := b.get_u32()
			var arr: Array = []
			for i in COUNTERS:
				arr.append(str(b.get_64()) if mask & (1 << i) != 0 else "0")
			row["b"] = arr
		if flags & 2 != 0:
			row["u"] = _get_sparse(b)
		out[str(sid)] = _ordered_site(row)
	if b.get_available_bytes() != 0:
		return null
	return out


## The key order `EconSim._dict` writes a site in: s, t, b, u.
static func _ordered_site(row: Dictionary) -> Dictionary:
	var out := {"s": row["s"], "t": row["t"]}
	if row.has("b"):
		out["b"] = row["b"]
	if row.has("u"):
		out["u"] = row["u"]
	return out


# --- loot -----------------------------------------------------------------------------------------------

static func _pack_loot(loot: Dictionary) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	_put_var(b, loot.size())
	var tmp := _Bits.new()
	for k: Variant in loot:
		_bits(loot[k], tmp)
		if not (k is String) or not (k as String).is_valid_int() or not tmp.ok:
			return PackedByteArray()
		_put_zig(b, (k as String).to_int())
		b.put_64(tmp.value)
	return b.data_array


static func _unpack_loot(raw: PackedByteArray) -> Variant:
	var b := StreamPeerBuffer.new()
	b.data_array = raw
	var n := _get_var(b)
	if n < 0:
		return null
	var out := {}
	for _i in n:
		if b.get_available_bytes() < 9:
			return null
		var k := _get_zig(b)
		out[str(k)] = str(b.get_64())
	return out if b.get_available_bytes() == 0 else null


# --- routes and shipments -----------------------------------------------------------------------------

## The distinct routes of the shipments, in first-use order: {"a.b.c" -> index}.
class _Routes:
	var index := {}
	var list: Array[PackedInt32Array] = []

	func add(path: String) -> int:
		if index.has(path):
			return index[path] as int
		var arr := PackedInt32Array()
		for p in path.split(".", false):
			arr.append(p.to_int())
		list.append(arr)
		index[path] = list.size() - 1
		return list.size() - 1

	func blob() -> PackedByteArray:
		var b := StreamPeerBuffer.new()
		EconSave._put_var(b, list.size())
		for arr in list:
			EconSave._put_var(b, arr.size())
			for p in arr:
				EconSave._put_var(b, p)
		return b.data_array


## The distinct strings of the shipment rows (owner, item, base, side): {string -> index}.
class _Strings:
	var index := {}
	var list: Array[String] = []

	func add(s: String) -> int:
		if index.has(s):
			return index[s] as int
		list.append(s)
		index[s] = list.size() - 1
		return list.size() - 1


static func _read_routes(raw: PackedByteArray) -> Array[PackedInt32Array]:
	var out: Array[PackedInt32Array] = []
	var b := StreamPeerBuffer.new()
	b.data_array = raw
	var n := _get_var(b)
	for _i in maxi(n, 0):
		var arr := PackedInt32Array()
		var m := _get_var(b)
		for _j in maxi(m, 0):
			arr.append(_get_var(b))
		out.append(arr)
	return out


## One row: flags, id, item, units, owner, from, to, route index, hop, enter, leave, [base, side, credits].
static func _pack_shipments(rows: Array, strings: _Strings, routes: _Routes) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	_put_var(b, rows.size())
	var tmp := _Bits.new()
	for r: Variant in rows:
		if not (r is Dictionary):
			return PackedByteArray()
		var s := r as Dictionary
		var home := s.has("base")
		if s.size() != SHIPMENT_CORE.size() + (SHIPMENT_HOME.size() if home else 0):
			return PackedByteArray()
		for k in SHIPMENT_CORE:
			if not s.has(k):
				return PackedByteArray()
		if home:
			for k in SHIPMENT_HOME:
				if not s.has(k):
					return PackedByteArray()
		if not (s["in"] is bool and s["roll"] is bool and s["route"] is String and s["item"] is String and s["owner"] is String):
			return PackedByteArray()
		for k: String in ["id", "from_sid", "to_sid", "hop"]:
			if not (s[k] is int) or (s[k] as int) < 0:
				return PackedByteArray()
		var flags := 0
		if s["in"] as bool:
			flags |= F_IN
		if s["roll"] as bool:
			flags |= F_ROLL
		if home:
			flags |= F_BASE
		b.put_u8(flags)
		_put_var(b, s["id"] as int)
		_put_var(b, strings.add(s["item"] as String))
		_bits(s["units"], tmp)
		if not tmp.ok:
			return PackedByteArray()
		b.put_64(tmp.value)
		_put_var(b, strings.add(s["owner"] as String))
		_put_var(b, s["from_sid"] as int)
		_put_var(b, s["to_sid"] as int)
		_put_var(b, routes.add(s["route"] as String))
		_put_var(b, s["hop"] as int)
		for k: String in ["enter", "leave"]:
			_bits(s[k], tmp)
			if not tmp.ok:
				return PackedByteArray()
			b.put_64(tmp.value)
		if home:
			if not (s["base"] is String and s["side"] is String and s["credits"] is int):
				return PackedByteArray()
			_put_var(b, strings.add(s["base"] as String))
			_put_var(b, strings.add(s["side"] as String))
			_put_zig(b, s["credits"] as int)
	return b.data_array


static func _unpack_shipments(raw: PackedByteArray, strings: Array[String], routes: Array[PackedInt32Array]) -> Variant:
	var b := StreamPeerBuffer.new()
	b.data_array = raw
	var n := _get_var(b)
	if n < 0:
		return null
	var out: Array = []
	for _i in n:
		if b.get_available_bytes() < 8:
			return null
		var flags := b.get_u8()
		var s := {}
		s["id"] = _get_var(b)
		var item := _get_var(b)
		s["units"] = str(b.get_64())
		var owner := _get_var(b)
		s["from_sid"] = _get_var(b)
		s["to_sid"] = _get_var(b)
		var ri := _get_var(b)
		s["hop"] = _get_var(b)
		s["enter"] = str(b.get_64())
		s["leave"] = str(b.get_64())
		if item < 0 or item >= strings.size() or owner < 0 or owner >= strings.size() or ri < 0 or ri >= routes.size():
			return null
		var parts := PackedStringArray()
		for p in routes[ri]:
			parts.append(str(p))
		# The key order `EconSim._dict` writes: the order the dispatch built the row in.
		var row := {"id": s["id"], "item": strings[item], "units": s["units"], "owner": strings[owner], "from_sid": s["from_sid"],
			"to_sid": s["to_sid"], "route": ".".join(parts), "hop": s["hop"], "enter": s["enter"], "leave": s["leave"],
			"in": flags & F_IN != 0, "roll": flags & F_ROLL != 0}
		if flags & F_BASE != 0:
			var base := _get_var(b)
			var side := _get_var(b)
			if base < 0 or base >= strings.size() or side < 0 or side >= strings.size():
				return null
			row["base"] = strings[base]
			row["side"] = strings[side]
			row["credits"] = _get_zig(b)
		out.append(row)
	return out if b.get_available_bytes() == 0 else null
