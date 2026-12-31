class_name ItemMod
extends RefCounted
## What one item does to the numbers of the block it sits on: a multiplier per stat key, 1.0 for every key it does
## not name, and whole numbers added to counted stats (missiles per salvo). Made by `Items.derive` and shared through
## its cache, so readers never write into it.

## The grey item and the empty socket. Every stat path defaults to it, so without items nothing changes.
static var NONE: ItemMod = ItemMod.new()

## Stat key -> multiplier. Lower-is-better stats (reload, delay, mass ...) hold a value below 1 for a gain.
var factors: Dictionary = {}
## Stat key -> amount added to the block's own number.
var adds: Dictionary = {}


func mult(key: String) -> float:
	return factors.get(key, 1.0) as float


func add(key: String) -> float:
	return adds.get(key, 0.0) as float
