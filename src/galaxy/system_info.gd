class_name SystemInfo
extends RefCounted
## One star system of the galaxy table (docs/plan-world-1.md, Galaxy). Stored in the save.

enum Type { HOME, MINING_BELT, PIRATE_NEST, TRADE_HUB, FACTION_CORE, EMPTY }
const TYPE_NAME: Array[String] = ["Home", "Mining belt", "Pirate nest", "Trade hub", "Faction core", "Nebula"]

var id := 0
## Unique, from Names.
var name := ""
var ring := 0
## Position in light years (display only).
var pos := Vector2.ZERO
var type := 0
## Controlling faction id, "" = independent, "pirates" for nests.
var faction := ""
var seed := 0
## Scattered factions (Lumen) keep a small gallery outpost here.
var gallery := false
## Owner at generation; the layout key of `SystemContent.describe` (docs/plan-faction-sim.md decision 3). `faction` may
## change during play, `founder` never does. from_dict default = faction (saves from before the simulation).
var founder := ""


func to_dict() -> Dictionary:
	# 64-bit seeds go through JSON as strings (JSON numbers are doubles).
	return {"id": id, "name": name, "ring": ring, "x": pos.x, "y": pos.y, "type": type, "faction": faction,
		"seed": str(seed), "gallery": gallery, "founder": founder}


static func from_dict(d: Dictionary) -> SystemInfo:
	var s := SystemInfo.new()
	s.id = (d.get("id", 0) as int)
	s.name = str(d.get("name", ""))
	s.ring = (d.get("ring", 0) as int)
	s.pos = Vector2((d.get("x", 0.0) as float), (d.get("y", 0.0) as float))
	s.type = (d.get("type", 0) as int)
	s.faction = str(d.get("faction", ""))
	s.seed = int(str(d.get("seed", "0")))
	s.gallery = (d.get("gallery", false) as bool)
	s.founder = str(d.get("founder", s.faction))
	return s
