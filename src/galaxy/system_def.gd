class_name SystemDef
extends RefCounted
## Everything that makes one system's space, as plain data (docs/plan-world-1.md). Built by
## `SystemContent.describe`; pure and fast, no nodes. Grids are built later from these entries.

const VERSION := 1

var info: SystemInfo
## Jump drive and boot arrival; home: Main.PLAYER_START.
var arrival := Vector3.ZERO
var arrival_basis := Basis.IDENTITY
var sun_dir := Vector3.ZERO
var sun_colour := Color()
var sky_tint := Color(1, 1, 1)
## 0..1 fog density factor (EMPTY systems 0.6-1.0).
var nebula := 0.0
var nebula_colour := Color()
## {"id": String, "link": int, "to": int, "pos": Vector3, "basis": Basis, "faction": String (kit owner:
## controlling faction of either end), "seed": int}
var gates: Array[Dictionary] = []
## {"pos": Vector3, "radius": int, "seed": int, "ores": Dictionary, "static": bool}
var rocks: Array[Dictionary] = []
## {"id", "kind", "faction", "pos", "yaw", "seed", "size" (0/1), "section" (WRECK)}
var stations: Array[Dictionary] = []
## {"level", "classes": PackedStringArray, "patrols", "patrol_size", "guards", "at": Vector3,
## "gate_ambush": int, "ambush_gate": String}
var pirates: Dictionary = {}
## {"freighters": int, "miners": int, "tugs": int, "patrols": Array[Dictionary] {"faction", "class", "count"}}
var traffic: Dictionary = {}
