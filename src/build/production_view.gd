class_name ProductionView
extends RefCounted
## Build mode "Production view" (docs/plan-economy.md, Decision 8): while the station is being built, the status lamps of
## its factories burn brighter, so the builder sees which modules work, wait, are full or are off. Only the lamps are
## touched: dimming the other cells would need an edit in `build_mode.gd`, which this package does not make.


## Called every frame by the build panel; does work only when the build mode was entered or left.
static func sync(build: BuildMode) -> void:
	if not is_instance_valid(build):
		return
	var st := build.site
	if not is_instance_valid(st) or st.fx == null:
		return
	if st.fx.boost != build.active:
		st.fx.boost = build.active
