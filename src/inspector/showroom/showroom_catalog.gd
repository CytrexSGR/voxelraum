class_name ShowroomCatalog
extends RefCounted
## What the Showroom can show, read from the data (factions, ship classes, station kinds, wreck sections): pure and
## static, no nodes. Entry = {"group", "faction", "id", "title", "kind", "class", "size", "variant", "section", "length_m"}.
## kind: "ship" | "station" | "gate" | "wreck" | "player_ship" | "player_station".
## size: 0 small / 1 large (stations); variant: station kind (NpcStation.Kind) for stations, lane state 0 open / 1 locked /
## 2 damaged for gates.

const GROUPS: Array[String] = ["Ships", "Stations", "Gates", "Wrecks", "Player"]
const KIND_TITLES: Array[String] = ["Trade post", "Shipyard", "Outpost", "Nest", "Wreck"]
const KIND_KEYS: Array[String] = ["trade_post", "shipyard", "outpost", "nest", "wreck"]
const GATE_STATES: Array[String] = ["open", "locked", "damaged"]
const LINEUP_CAP := 24

static var _cache: Array[Dictionary] = []
static var _cache_sig := ""


static func faction_name(id: String) -> String:
	var f := Factions.get_def(id) if id != "" else null
	return f.display_name if f != null else (id.capitalize() if id != "" else "Independent")


static func class_name_of(id: String) -> String:
	var c := ShipClasses.get_def(id)
	return c.display_name if c != null else id.capitalize()


## The class ids `faction_id` flies, shortest first: its `ship_classes` list, else the classes that list the faction.
static func classes_of(faction_id: String) -> Array[String]:
	var out: Array[String] = []
	var f := Factions.get_def(faction_id)
	var own := f.ship_classes if f != null else PackedStringArray()
	for c in ShipClasses.all():
		if own.size() > 0:
			if own.has(c.id):
				out.append(c.id)
		elif c.factions.has(faction_id):
			out.append(c.id)
	return out


## The faction ids that fly class `class_id`, in the faction order of `Factions.all()`.
static func factions_of(class_id: String) -> Array[String]:
	var out: Array[String] = []
	for f in Factions.all():
		if classes_of(f.id).has(class_id):
			out.append(f.id)
	return out


static func _sig() -> String:
	var parts := PackedStringArray()
	for f in Factions.all():
		parts.append("%s:%s:%s" % [f.id, ",".join(f.ship_classes), str(f.station_kinds)])
	for c in ShipClasses.all():
		parts.append("%s:%s" % [c.id, ",".join(c.factions)])
	return "|".join(parts)


## Every item, grouped Ships, Stations, Gates, Wrecks, Player. Ids are stable and unique.
static func entries() -> Array[Dictionary]:
	var sig := _sig()
	if sig == _cache_sig and not _cache.is_empty():
		return _cache.duplicate()
	var out: Array[Dictionary] = []
	for f in Factions.all():
		for cid in classes_of(f.id):
			var cd := ShipClasses.get_def(cid)
			out.append({"group": "Ships", "faction": f.id, "id": "ship:%s:%s" % [cid, f.id],
					"title": "%s %s" % [f.display_name, class_name_of(cid)], "kind": "ship", "class": cid,
					"size": 0, "variant": 0, "section": "", "length_m": cd.length_mid_m() if cd != null else 0.0})
	for f in Factions.all():
		for k in f.station_kinds:
			var kn := KIND_TITLES[clampi(k, 0, KIND_TITLES.size() - 1)]
			var key := KIND_KEYS[clampi(k, 0, KIND_KEYS.size() - 1)]
			if k == NpcStation.Kind.NEST:
				out.append(_station(f.id, k, 0, "station:%s:%s" % [key, f.id], "%s %s" % [faction_name(f.id).trim_suffix("s"), kn]))
				continue
			for size in 2:
				out.append(_station(f.id, k, size, "station:%s:%s:%s" % [key, f.id, "large" if size == 1 else "small"],
						"%s %s (%s)" % [f.display_name, kn, "large" if size == 1 else "small"]))
	for f in Factions.all():
		for st in 3:
			out.append({"group": "Gates", "faction": f.id, "id": "gate:%s:%s" % [f.id, GATE_STATES[st]],
					"title": "%s Gate (%s)" % [f.display_name, GATE_STATES[st]], "kind": "gate", "class": "", "size": 0,
					"variant": st, "section": "", "length_m": 0.0})
	for sec in SystemContent.WRECK_SECTIONS:
		var fac := sec.get_slice("/", 0)
		out.append({"group": "Wrecks", "faction": fac, "id": "wreck:" + sec,
				"title": "Wreck: %s %s" % [faction_name(fac), sec.get_slice("/", 1).replace("_", " ")], "kind": "wreck",
				"class": "", "size": 0, "variant": NpcStation.Kind.WRECK, "section": sec, "length_m": 0.0})
	out.append({"group": "Player", "faction": "", "id": "player:ship", "title": "Your starter ship", "kind": "player_ship",
			"class": "", "size": 0, "variant": 0, "section": "", "length_m": 0.0})
	out.append({"group": "Player", "faction": "", "id": "player:station", "title": "Your home station", "kind": "player_station",
			"class": "", "size": 0, "variant": 0, "section": "", "length_m": 0.0})
	_cache = out
	_cache_sig = sig
	return out.duplicate()


static func _station(faction: String, kind: int, size: int, id: String, title: String) -> Dictionary:
	return {"group": "Stations", "faction": faction, "id": id, "title": title, "kind": "station", "class": "", "size": size,
			"variant": kind, "section": "", "length_m": 0.0}


## The entry with `id`, {} when unknown.
static func find(id: String) -> Dictionary:
	for e in entries():
		if (e["id"] as String) == id:
			return e
	return {}


static func of_group(group: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in entries():
		if (e["group"] as String) == group:
			out.append(e)
	return out


# --- blueprints ---------------------------------------------------------------------------------------------

## What to spawn for `entry`: {"grid", "voxel_size", "source", ...}. Ships carry the fitter "report" and the
## "loadout_report" like `Fleet.blueprint`. `procedural` skips the library (ships only). Safe on a worker after
## `Fleet.warm_up()` and `StationComposer.warm_up()`.
static func blueprint(entry: Dictionary, seed_value: int, procedural: bool) -> Dictionary:
	var kind := entry.get("kind", "") as String
	var faction := entry.get("faction", "") as String
	match kind:
		"ship":
			var cid := entry["class"] as String
			if procedural:
				return procedural_blueprint(cid, faction, seed_value)
			return Fleet.blueprint(cid, faction, seed_value)
		"station":
			return {"grid": StationComposer.compose(entry["variant"] as int, faction, seed_value, entry["size"] as int),
					"voxel_size": 1.0, "source": "composed station"}
		"gate":
			return {"grid": StationComposer.compose_gate(faction, seed_value, (entry["variant"] as int) == 2),
					"voxel_size": 1.0, "source": "composed gate"}
		"wreck":
			return {"grid": StationComposer.compose_wreck(entry["section"] as String, seed_value), "voxel_size": 1.0,
					"source": "composed wreck"}
		"player_ship":
			var p := Blueprints.player()
			p["source"] = "built-in"
			return p
		"player_station":
			var s := Blueprints.station()
			s["source"] = "built-in"
			return s
	var none := Blueprints.player()
	none["source"] = "stub"
	return none


## `Fleet.blueprint` without the library: hull from ShipGen, then fitter and loadout.
static func procedural_blueprint(class_id: String, faction_id: String, seed_value: int) -> Dictionary:
	var cls := ShipClasses.get_def(class_id)
	if cls == null:
		return Fleet.blueprint(class_id, faction_id, seed_value)
	var hull := ShipGen.make(cls, faction_id, seed_value)
	ShipGen.running_lights(hull, cls.id)
	var fitted := ShipFitter.fit(hull, cls, seed_value)
	var armed := Loadouts.arm(fitted["grid"] as VoxelGrid, cls, faction_id, seed_value)
	fitted["grid"] = armed["grid"]
	fitted["loadout_report"] = armed["report"]
	fitted["source"] = "procedural"
	return fitted


## Size of a blueprint in metres (x, y, z).
static func size_of(bp: Dictionary) -> Vector3:
	var g := bp.get("grid") as VoxelGrid
	if g == null:
		return Vector3.ONE
	return Vector3(g.sx, g.sy, g.sz) * (bp.get("voxel_size", 1.0) as float)


# --- presets (each returns the entries to show, in catalog order) ---------------------------------------------

static func preset_faction_classes(faction_id: String) -> Array[Dictionary]:
	return _filter(func(e: Dictionary) -> bool: return e["kind"] == "ship" and e["faction"] == faction_id)


static func preset_class_everywhere(class_id: String) -> Array[Dictionary]:
	return _filter(func(e: Dictionary) -> bool: return e["kind"] == "ship" and e["class"] == class_id)


static func preset_faction_stations(faction_id: String) -> Array[Dictionary]:
	return _filter(func(e: Dictionary) -> bool: return e["kind"] == "station" and e["faction"] == faction_id)


static func preset_nests_and_wrecks() -> Array[Dictionary]:
	return _filter(func(e: Dictionary) -> bool:
		return e["kind"] == "wreck" or (e["kind"] == "station" and (e["variant"] as int) == NpcStation.Kind.NEST))


static func preset_every_station() -> Array[Dictionary]:
	return _filter(func(e: Dictionary) -> bool: return e["kind"] == "station")


## The starter ship, then one ship of every class: shipwrights where they fly it, else the first faction that does.
static func preset_player_vs_classes() -> Array[Dictionary]:
	var out: Array[Dictionary] = [find("player:ship")]
	for c in ShipClasses.all():
		var fs := factions_of(c.id)
		if fs.is_empty():
			continue
		var f := "shipwrights" if fs.has("shipwrights") else fs[0]
		out.append(find("ship:%s:%s" % [c.id, f]))
	return out


## Factions that fly at least one class / own at least one station kind (for the preset drop-downs), data order.
static func ship_factions() -> Array[String]:
	var out: Array[String] = []
	for f in Factions.all():
		if not classes_of(f.id).is_empty():
			out.append(f.id)
	return out


static func station_factions() -> Array[String]:
	var out: Array[String] = []
	for f in Factions.all():
		if not f.station_kinds.is_empty():
			out.append(f.id)
	return out


static func _filter(pred: Callable) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in entries():
		if pred.call(e) as bool:
			out.append(e)
	return out
