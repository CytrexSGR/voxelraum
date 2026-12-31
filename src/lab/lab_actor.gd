class_name LabActor
extends RefCounted
## The seam of the economy lab for things that act on the economy during a run (docs/plan-sandbox.md, Decision C.2). `LabWorld`
## calls `on_econ_tick` once per tick, after the sim step and before the econ tick. This wave has one implementation,
## `LabSellActor`; a later agent actor implements the same two methods through `Commands` and the econ observation.


## Called every tick with the world and the sim tick time `now` (world seconds).
func on_econ_tick(_w: LabWorld, _now: float) -> void:
	pass


## What the run JSON `actors` entry of this actor holds ({"asked", "taken", ...}); {} for an actor without a report.
func describe() -> Dictionary:
	return {}
