class_name Rand
extends RefCounted
## One place for every random draw that is not derived from a world seed (spread, debris, AI jitter,
## cosmetic pitch). Unseeded it behaves like `randomize()`; a test calls `seed_all(n)` and gets the same
## sequence on every run. World generation and the faction sim keep their own `Galaxy.make_rng` streams.
## Never call the global randf/randi/randomize in src: they cannot be seeded from a test.

static var _master := RandomNumberGenerator.new()
static var _cosmetic := RandomNumberGenerator.new()
static var _ready_ := false


static func _boot() -> void:
	if not _ready_:
		_ready_ = true
		_master.randomize()
		_cosmetic.randomize()


## Makes every later `make()` and the shared cosmetic stream reproducible.
static func seed_all(value: int) -> void:
	_ready_ = true
	_master.seed = value
	_cosmetic.seed = value ^ 0x5DEECE66D


## A fresh generator for one object (a ship, a projectile pool, an AI). Draw order of `make()` calls decides the seeds.
static func make() -> RandomNumberGenerator:
	_boot()
	var r := RandomNumberGenerator.new()
	r.seed = _master.randi()
	return r


## Shared stream for one-off cosmetic draws (debris direction and spin, sound pitch).
static func cosmetic() -> RandomNumberGenerator:
	_boot()
	return _cosmetic
