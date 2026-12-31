class_name SimWindows
extends RefCounted
## The numeric balance windows of the faction simulation (docs/plan-faction-sim.md, "Balance windows"), one row per
## quantity. `tools/bench_galaxy.gd --check` asserts them; F7 tunes knobs against them and may NOT edit this file.
##
## Row: {"id": window id of the plan, "metric": key of `SimBench.pool`, "min", "max", "scenario"}. A window with several
## quantities (W3 min/max over seeds, W5, W8, W13 ...) has one row per quantity, all with the plan's id. `scenario` is a
## comma list of N, S3, S8, H, H3 or "all". Scenarios (bench flags): N = home 5 turrets, no shield, neutral player;
## S3 = 3 turrets; S8 = 8 turrets + SHIELD_L; H = 5 turrets, player hostile to cranefolk; H3 = H with 3 turrets.
## Pooled values are medians over the seeds unless the metric name says `_min_seed` / `_max_seed` (an extreme over
## seeds); win rates are ratios of the summed counts over all seeds.

const NONE_HI := 1.0e9

const WINDOWS: Array[Dictionary] = [
	{"id": "W1", "metric": "pirate_raids_per_h_median", "min": 4.0, "max": 12.0, "scenario": "N"},
	{"id": "W2", "metric": "faction_attacks_per_war_h_median", "min": 1.0, "max": 5.0, "scenario": "N"},
	{"id": "W3", "metric": "war_share_pct_min_seed", "min": 25.0, "max": 100.0, "scenario": "N"},
	{"id": "W3", "metric": "war_share_pct_max_seed", "min": 0.0, "max": 75.0, "scenario": "N"},
	{"id": "W4", "metric": "attacker_win_pct_raid", "min": 20.0, "max": 45.0, "scenario": "N"},
	{"id": "W4", "metric": "attacker_win_pct_border", "min": 30.0, "max": 60.0, "scenario": "N"},
	{"id": "W4b", "metric": "defender_win_spread_pts", "min": 0.0, "max": 30.0, "scenario": "N"},
	{"id": "W5", "metric": "flips_per_h_median", "min": 0.15, "max": 1.0, "scenario": "N"},
	{"id": "W5", "metric": "flips_min_seed", "min": 1.0, "max": NONE_HI, "scenario": "N"},
	{"id": "W6", "metric": "max_flips_one_system_max_seed", "min": 0.0, "max": 3.0, "scenario": "N"},
	{"id": "W6", "metric": "flips_in_protect_total", "min": 0.0, "max": 0.0, "scenario": "N"},
	{"id": "W7", "metric": "attacked_share_pct_median", "min": 50.0, "max": 100.0, "scenario": "N"},
	{"id": "W8", "metric": "cores_flipped_total", "min": 0.0, "max": 0.0, "scenario": "all"},
	{"id": "W8", "metric": "min_systems_violations_total", "min": 0.0, "max": 0.0, "scenario": "all"},
	{"id": "W8", "metric": "owned_total_pct_min_seed", "min": 70.0, "max": NONE_HI, "scenario": "all"},
	{"id": "W8", "metric": "owned_total_pct_max_seed", "min": 0.0, "max": 150.0, "scenario": "all"},
	{"id": "W9", "metric": "home_cadence_diff_total", "min": 0.0, "max": 0.0, "scenario": "N"},
	{"id": "W9", "metric": "sieges_total", "min": 0.0, "max": 0.0, "scenario": "N"},
	{"id": "W10", "metric": "home_ref_identical_pct", "min": 100.0, "max": 100.0, "scenario": "N,S3,S8"},
	{"id": "W11", "metric": "raid_held_pct_vs_ref", "min": 0.0, "max": 0.0, "scenario": "N,S3,S8"},
	{"id": "W11", "metric": "raid_held_pct", "min": 100.0, "max": 100.0, "scenario": "N,S8"},
	{"id": "W11", "metric": "raid_core_lost_pct", "min": 0.0, "max": 0.0, "scenario": "N,S8"},
	{"id": "W12", "metric": "siege_core_lost_total", "min": 0.0, "max": 0.0, "scenario": "H,H3"},
	{"id": "W13", "metric": "sieges_per_h_median", "min": 0.5, "max": 1.0, "scenario": "H"},
	{"id": "W13", "metric": "siege_held_pct", "min": 80.0, "max": 100.0, "scenario": "H"},
	{"id": "W13", "metric": "siege_held_pct", "min": 0.0, "max": 50.0, "scenario": "H3"},
	{"id": "W14", "metric": "pirate_power_ratio_min_seed", "min": 0.5, "max": NONE_HI, "scenario": "N"},
	{"id": "W14", "metric": "pirate_power_ratio_max_seed", "min": 0.0, "max": 2.0, "scenario": "N"},
	{"id": "W14", "metric": "station_hp_mean_min_seed", "min": 0.7, "max": 1.0, "scenario": "N"},
	{"id": "W15", "metric": "faction_band_pct_median", "min": 90.0, "max": 100.0, "scenario": "N"},
	{"id": "W15", "metric": "dominance_pct_median", "min": 0.0, "max": 25.0, "scenario": "N"},
	{"id": "W16", "metric": "resources_out_of_range_total", "min": 0.0, "max": 0.0, "scenario": "N"},
	{"id": "W16", "metric": "resources_stuck_max_h", "min": 0.0, "max": 2.0, "scenario": "N"},
	{"id": "W17", "metric": "tick_p95_ms", "min": 0.0, "max": 1.0, "scenario": "N"},
	{"id": "W17", "metric": "tick_max_ms", "min": 0.0, "max": 4.0, "scenario": "N"},
	{"id": "W17", "metric": "wall_s_max_seed", "min": 0.0, "max": 15.0, "scenario": "N"},
]


## True when the row applies to `scenario` ("N", "S3", "S8", "H", "H3" or "" for a flag set that matches none: then
## only "all" rows apply).
static func applies(row: Dictionary, scenario: String) -> bool:
	var sc := str(row["scenario"])
	if sc == "all":
		return true
	return scenario != "" and sc.split(",").has(scenario)


## Checks `metrics` (output of `SimBench.pool`) against the rows of `scenario`. Returns one entry per row:
## {"id", "metric", "min", "max", "scenario", "value": float (NAN = no data), "ok": bool}. A metric that is missing or
## NAN is a miss (no data is not a pass).
static func check(metrics: Dictionary, scenario: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for row in WINDOWS:
		if not applies(row, scenario):
			continue
		var v := NAN
		if metrics.has(row["metric"]):
			v = metrics[row["metric"]] as float
		var lo := row["min"] as float
		var hi := row["max"] as float
		var ok := not is_nan(v) and v >= lo - 1.0e-9 and v <= hi + 1.0e-9
		out.append({"id": row["id"], "metric": row["metric"], "min": lo, "max": hi, "scenario": row["scenario"], "value": v, "ok": ok})
	return out


## Scenario name of a flag set, "" when it matches none of the five.
static func scenario_of(home: int, shield: bool, hostile: String) -> String:
	if hostile == "" and not shield:
		if home == 5:
			return "N"
		if home == 3:
			return "S3"
	if hostile == "" and shield and home == 8:
		return "S8"
	if hostile == "cranefolk" and not shield:
		if home == 5:
			return "H"
		if home == 3:
			return "H3"
	return ""
