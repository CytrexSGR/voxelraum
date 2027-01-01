extends RefCounted
## One running effect of `BattleGuns` that needs the processor each step.


## Moves the effect `dt` seconds on; false when it is over (it has then cleaned up after itself).
func step(_guns: BattleGuns, _dt: float) -> bool:
	return false


## Ends it early (`BattleGuns.clear`).
func drop() -> void:
	pass
