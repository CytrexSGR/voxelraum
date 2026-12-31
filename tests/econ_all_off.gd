extends RefCounted
## The economy knobs as they are on main (d5d2bed for the first flip list, 215d2bf for the S13 sync), for the tests that pin old behaviour (the rollback guard, the old save fixture, the
## mechanism cases that need a world without the S13 flips). `apply` sets them through `LabKnobs` and switches the economy off; `apply` returns the snapshot of what was
## set before; put it back with `LabKnobs.restore`.

const KNOBS := {"faction_balance_v2": false, "econ_place_v2": false, "econ_x3_exact": false, "econ_routes_v2": false,
		"econ_blocked_v2": false, "econ_specialist_mult": 2.0, "econ_start_surplus": 0.0, "econ_serve_v2": false,
		"econ_arrival_cap": false, "econ_margin": 1.15, "econ_route_hops": 8, "econ_fill_h": 0.0, "econ_sink_tau_h": 0.0,
		"econ_detour": false,
		# The S13 sync (2026-12-15) added the knobs that joined the arms v3 and fbal after the first flip: price v2, the detour fraction, the route spread
		# and the three faction-balance values. Each is at its value on main.
		"econ_price_v2": false, "econ_price_premium": 0.0, "econ_price_depth": 0.0, "econ_detour_frac": 1.0, "econ_route_spread": 0,
		"v2_expand_fill": 0.0, "v2_growth_cap_abs": 0.0, "v2_expand_per_h": 0.0}


static func apply() -> Dictionary:
	var r := LabKnobs.apply({"tuning": KNOBS})
	assert(not r.has("error"), str(r))
	Tuning.g().econ_enabled = false
	return r
