class_name Tuning
extends Resource

## Stand-in for "no limit" in capacities (finite, so sums and comparisons stay well defined).
const UNLIMITED := 1.0e9
## All feel knobs in one place. Defaults live here; data/tuning.tres overrides single values
## (editable in the Godot inspector). Units: metres, seconds, tonnes, kN.

static var _inst: Tuning


static func g() -> Tuning:
	if _inst == null:
		_inst = load("res://data/tuning.tres") as Tuning
		if _inst == null:
			_inst = Tuning.new()
		_apply_env(_inst)
	return _inst


## Environment override for runs and tests, read once when the instance is built: `VOXELRAUM_ECON=0` starts the process with the
## economy off, `=1` with it on (S12; modelled on `VOXELRAUM_NATIVE`), unset keeps `econ_enabled` as the resource says. It sets the
## starting value only: a test that flips `econ_enabled` itself still can, and puts the previous value back.
static func _apply_env(t: Tuning) -> void:
	var e := OS.get_environment("VOXELRAUM_ECON")
	if e == "0":
		t.econ_enabled = false
	elif e == "1":
		t.econ_enabled = true


@export_group("Flight")
## Force per thruster voxel. More thrusters or less mass = more acceleration.
@export var thrust_per_thruster := 120.0
## Torque per thruster voxel. Sets how hard the ship can swing its nose.
@export var torque_per_thruster := 1500.0
## A player design built from bigger blocks has bigger engines: thrust x (voxel_size / 0.5) ^ this, torque one power more
## (docs/plan-block-size.md, rule 1).
@export var block_drive_exp := 2.5
@export var max_speed := 110.0
@export var boost_thrust_mult := 2.2
@export var boost_speed_mult := 2.2
@export var reverse_frac := 0.6
@export var strafe_frac := 0.6
@export var strafe_speed_frac := 0.5
@export var brake_frac := 1.3
## 0..1: how strongly flight assist kills sideways drift.
@export var assist_strength := 1.0
## Forward speed lost per second without throttle (0 = pure Newton).
@export var coast_drag := 0.12
@export var max_turn_rate_deg := 125.0
@export var max_roll_rate_deg := 150.0
@export var turn_p := 10.0

@export_group("Aim and camera")
## Radians per mouse pixel.
@export var mouse_sens := 0.0022
@export var stick_rate_deg := 110.0
## How far the aim point may lead the nose. Heavy ships drag the reticle.
@export var max_lead_deg := 32.0
@export var fov := 75.0
@export var fov_speed_add := 9.0
## First person: 0 = camera bolted to the ship, 1 = camera looks at the aim point.
@export var fp_follow := 0.55
@export var tp_dist := 26.0
@export var tp_dist_min := 13.0
@export var tp_dist_max := 70.0
@export var tp_height := 0.40
## Third person: the camera looks this many degrees below the aim, so the reticle rides above the hull.
@export var tp_tilt_deg := 12.0
## Crosshair assist: the aim ray is swept with radius dist * tan(this), so it stays on a target
## the reticle is roughly over.
@export var aim_assist_deg := 0.6
@export var aim_assist_max := 6.0

@export_group("Audio")
## Engine loop level in dB on top of the synth (0 = as loud as the raw sample). Lower = quieter.
@export var engine_volume_db := -11.0
## Thrust level (0..1) below which the engine stays silent, so coasting and small corrections are quiet.
@export var engine_gate := 0.08
## Pitch of the engine loop at idle thrust and how far full thrust lifts it (1.0 = 100 %).
@export var engine_pitch_base := 0.9
@export var engine_pitch_swing := 0.18

@export_group("Look")
## Voxels per texture tile: ship blocks (0.5 m voxels) and rock (1 m voxels). Tile size in metres = this x voxel size.
@export var tile_voxels_ship := 4.0
@export var tile_voxels_rock := 4.0
@export var look_albedo_gain := 1.0
## Colour grade of the tiles: ships lean cold steel, rock grey-brown (reference palette).
@export var ship_tint := Color(0.88, 0.96, 1.06)
@export var rock_tint := Color(0.82, 0.80, 0.80)
## Overall strength of emissive tile parts (times the block's GLOW).
@export var look_emission_energy := 2.5
@export var sun_energy := 2.0
@export var sun_color := Color(1.0, 0.94, 0.84)
## Ambient is deliberately tiny and cool: shadow sides are nearly black.
@export var ambient_energy := 0.035
@export var ambient_color := Color(0.30, 0.40, 0.62)
## Cool back light from the side opposite the sun: lifts silhouettes off the black.
@export var rim_energy := 0.3
@export var rim_color := Color(0.62, 0.74, 1.0)
@export var glow_intensity := 0.9
@export var glow_bloom := 0.04
@export var glow_hdr_threshold := 1.0
@export var tonemap_exposure := 1.0
@export var tonemap_white := 6.0
## Brightness of the sky panorama (nebula and planet).
@export var sky_panorama_gain := 1.8
@export var sky_star_gain := 1.0

@export_group("Lasers")
@export var mode_switch_time := 1.0
@export var laser_cone_deg := 24.0
@export var mining_dps := 260.0
@export var mining_radius := 1.5
@export var mining_range := 170.0
@export var mining_vs_hull := 0.12
@export var combat_dps := 200.0
@export var combat_radius := 1.2
## Radius of the beam itself (a swept sphere, not a thin ray). Keep it above the cut radius so the
## beam cannot slip through the channel it just bored.
@export var combat_beam_radius := 1.3
@export var mining_beam_radius := 0.3
@export var combat_range := 450.0
@export var combat_vs_rock := 0.3

@export_group("Cargo")
## Goods hold of one cargo unit (a legacy cell 1, CARGO_M 12, CARGO_L 45).
@export var cargo_per_block := 10.0
## True: the ship's holds have no limit (cap = UNLIMITED). Off: the hold has a size (docs/plan-sandbox-2.md).
@export var unlimited_hold := false
## No limit on cargo room was asked for, on the ship and on stations (2026-12-05).
## True: station storage has no limit.
@export var unlimited_storage := true
## Room for mined ore = this x the goods hold (an ore hold of its own, so mining never fills the room for goods).
@export var ore_hold_mult := 4.0
## Tonnes per unit of mined ore and of goods aboard: a full hold makes the ship heavy.
@export var ore_unit_mass := 0.15
@export var goods_unit_mass := 0.5

## Flying ore chunks, the sum beside the crosshair and the unload note (docs/plan-mining-feedback.md). Only a picture: the ore
## is in the hold the moment the beam frees it.
@export_group("Mining feedback")
## Most chunks in the air; more ore than that rides together in larger chunks.
@export var ore_chunk_max := 96
## Width of a one-unit chunk (m), held between these two apparent sizes (width per metre of camera distance): far chunks stay
## visible, near ones do not fill the screen.
@export var ore_chunk_size := 0.95
@export var ore_chunk_min_angle := 0.021
@export var ore_chunk_max_angle := 0.042
## Brightness of the ore colour; above 1 the chunk glows.
@export var ore_chunk_glow := 1.1
## Length of a chunk along its flight relative to its width, at full speed.
@export var ore_chunk_stretch := 2.0
## Length of the streak behind a chunk, in chunk widths (stretches with the chunk).
@export var ore_tail := 2.6
## Seconds from the rock to the ship, and the most a chunk waits before it starts. Nothing is ever in the air longer than
## `ore_arrive_max_s`.
@export var ore_flight_min_s := 0.6
@export var ore_flight_max_s := 1.1
@export var ore_start_spread_s := 0.2
@export var ore_arrive_max_s := 1.6
## How far a chunk jumps out of the rock before the ship takes it (m).
@export var ore_pop_m := 2.5
## Sideways bend of the path as a share of the distance, and its limit (m). Wide enough to fly outside the beams.
@export var ore_curve := 0.18
@export var ore_curve_max_m := 11.0
## Above 1 the chunk starts slow and speeds up (exponent of the pull towards the ship).
@export var ore_accel := 1.4
## The soft flash where a chunk goes in: seconds, and its width relative to a chunk.
@export var ore_flash_s := 0.16
@export var ore_flash_scale := 3.0
## Cockpit view: the paths end this far ahead of the eye (m), and this share of half the screen height below its middle.
@export var ore_cockpit_depth_m := 5.0
@export var ore_cockpit_down := 0.45
## "+n ore" beside the crosshair: holds this long after the last unit, then fades out.
@export var mine_sum_hold_s := 1.2
@export var mine_sum_fade_s := 0.4
## Lookups per second for the label of what the beam aims at.
@export var mine_aim_hz := 8.0
## An ore's name in the aim label stays this long while the beam only finds rock, so the label does not flicker.
@export var mine_aim_hold_s := 0.5
## The "ore" sound on arrival: at most once per this many seconds, its level and pitch spread.
@export var mine_sound_gap_s := 0.12
@export var mine_sound_db := -9.0
@export var mine_sound_pitch := 0.12
## Seconds the cargo line lights up after a chunk arrived.
@export var cargo_flash_s := 0.25
## An unload is over after this many seconds without ore moving (or on leaving the dock); then the station says what it took.
@export var unload_note_gap_s := 0.8
## Seconds the unloaded numbers in the station panel stay lit.
@export var unload_light_s := 3.0

@export_group("Damage")
## Relative speed change (m/s) a collision needs before voxels break.
@export var ram_min_dv := 5.0
@export var ram_damage := 14.0
@export var ram_radius := 1.0
@export var detach_push := 1.5
@export var debris_small_life := 30.0
## An enemy ship breaks apart (dies) when its hull falls to this fraction, so a kill never
## depends on hitting the buried core. The player ship only dies with its core.
@export var enemy_break_hull := 0.65

@export_group("Pirate")
@export var pirate_detect := 300.0
## Seconds after a gate or drive arrival in which the system's pirates (pilot and turrets) ignore the player unless he hits one.
@export var pirate_arrival_grace_s := 8.0
@export var pirate_range_min := 80.0
@export var pirate_range_max := 170.0
@export var pirate_break_dist := 40.0
@export var pirate_aim_error_deg := 3.5
@export var pirate_fire_angle_deg := 7.0
@export var pirate_dmg_scale := 0.35
@export var pirate_throttle := 0.8
## The pirate is drawn by the ore: announced when the hold holds this many ore units ...
@export var pirate_arrive_cargo := 45.0
## ... or after this many seconds of play, whichever comes first.
@export var pirate_arrive_time := 300.0
## Seconds between the "Pirate signal detected" message and the pirate ship appearing.
@export var pirate_warn_time := 12.0
## Distance in metres from the player at which the pirate ship appears.
@export var pirate_spawn_dist := 700.0
## Quiet time at the start: no pirate is announced before this, however full the hold is.
@export var pirate_calm_time := 120.0
## Throttle of a fleeing pirate. 1.0: losing lasers does not slow it (a slower ship would be illogical); it never boosts, so the player catches it with boost.
@export var pirate_flee_throttle := 1.0
## A fleeing pirate this far from the player has escaped; it vanishes and a new one comes later.
@export var pirate_escape_dist := 1500.0
## Seconds after a pirate was destroyed or escaped before the next "Pirate signal detected".
@export var pirate_respawn_time := 90.0

@export_group("Turret")
## Automatic turret blocks on a station (or any body). Beam damage works like a ship laser.
@export var turret_range := 350.0
## Damage per second of one turret on a hull (before the hull multiplier).
@export var turret_dps := 130.0
@export var turret_radius := 1.2
@export var turret_beam_radius := 1.3
## Seconds between target searches (line of sight is checked per search, the beam every tick).
@export var turret_scan_interval := 0.25

@export_group("Raid")
## Seconds from the start to the first raid warning ("often"; also creative, matches and the lasting world).
@export var raid_first_time := 240.0
## Seconds of calm between the end of a raid and the next warning ("often" and the other rules above).
@export var raid_interval := 180.0
## A campaign with "rare" raids (an option): the first warning, then a calm drawn between the two bounds.
@export var raid_rare_first_time := 1200.0
@export var raid_rare_interval_min := 1500.0
@export var raid_rare_interval_max := 2100.0
## Seconds between the warning and the wave appearing.
@export var raid_warn_time := 25.0
## Wave size = 1 + raid_index * raid_growth (rounded down), at most raid_max_size.
@export var raid_growth := 0.34
@export var raid_max_size := 4
## P7 raid strength, in raider power (1.0 = one pirate raider, see RaidBudget). The live director and the away
## resolution use it; `wave_size` above stays the index-only size of the faction-sim bench.
## Budget = start + per_h * game hours + per_10k * (base worth - worth_free) / 10000 cr, between the grace budget and the cap.
@export var raid_budget_start := 1.0
@export var raid_budget_per_h := 1.5
@export var raid_budget_per_10k := 0.4
## Credit worth of the base (RaidBudget.worth) that does not draw extra raiders: about the starter station.
@export var raid_worth_free := 60000.0
@export var raid_budget_cap := 10.0
## At most this many ships in one raid.
@export var raid_max_ships := 8
## A class joins the mix when its power is at most this share of the budget still to spend.
@export var raid_heavy_share := 0.5
## Budget left below this buys no further ship.
@export var raid_min_fill := 0.5
## Grace: the first seconds of a new game, and the seconds after loading a save, raids stay at the grace budget.
@export var raid_grace_s := 900.0
@export var raid_load_grace_s := 600.0
@export var raid_grace_budget := 1.0
## Distance from the station at which a wave appears.
@export var raid_spawn_dist := 900.0
## Sideways spread between ships of a wave, metres.
@export var raid_spread := 60.0
## A pirate this close to the player while within combat range turns on the player instead of the station.
@export var raid_player_aggro_dist := 60.0
## A raid is over when every raider is dead or has escaped; this long after, the calm timer starts.
@export var raid_end_delay := 2.0

@export_group("Feedback")
## Spark cubes per impact burst while the combat beam is on a ship.
@export var hit_sparks := 14
@export var hit_spark_speed := 14.0
## Seconds between spark bursts while the beam stays on a hull.
@export var hit_spark_interval := 0.05
## Peak energy of the flash light at the impact point (0 = no light).
@export var hit_flash_energy := 3.0
## Radius of the molten spot sprite at the impact, in metres.
@export var hit_glow_size := 0.9
## Seconds the molten spot keeps glowing after the beam left.
@export var hit_glow_time := 0.45
## Volume (dB) of the sizzle loop while the beam is on a ship hull (-80 = off).
@export var hit_sizzle_db := -2.0
## Volume (dB) of the crunch when a voxel or chunk breaks off a ship.
@export var chunk_crunch_db := 0.0
## Seconds the reticle marker stays after the last hit.
@export var hitmarker_time := 0.18
## Seconds the kill confirmation stays.
@export var killmarker_time := 0.9
## Camera shake when the player ship is hit (0 = none, 0.35 was the old fixed value).
@export var shake_on_hit := 0.2
## Extra shake when a chunk breaks off the enemy (0 = none).
@export var shake_on_chunk := 0.12

@export_group("Station")
## Distance in metres from the station centre within which docking works.
@export var dock_range := 60.0
## Fastest the ship may move (m/s) and still unload.
@export var dock_max_speed := 8.0
## Ore units per second moved from the hold into storage while docked: the starter's full ore hold (1800) takes 18 s.
@export var unload_rate := 100.0
## The station panel shows when the player is within this many dock ranges.
@export var station_panel_range_mult := 2.0

@export_group("Build 2")
## Most cells one fill or paste may place.
@export var build_max_cells := 8192
## Deepest box fill/clear/copy along the face normal.
@export var build_box_max_depth := 32
## Mount aim updates per second (staggered over the mounts).
@export var mount_aim_hz := 30.0
## Barrel turn rate of mounts, degrees per second.
@export var mount_turn_deg := 540.0
## A turret fires once its barrel is within this many degrees of the wanted direction.
@export var mount_fire_align_deg := 20.0
## Mount meshes are not moved beyond this distance from the camera (the muzzle is still computed).
@export var mount_visible_m := 400.0
## Props fade out beyond this distance (metres).
@export var prop_visibility_end := 260.0
## Most real OmniLights alive at once (LIGHT blocks beyond that are glow only).
@export var light_omni_max := 12
@export var light_omni_range := 9.0
@export var light_omni_energy := 1.2
## LIGHT cells within one cube of this size share one OmniLight candidate.
@export var light_cluster_m := 6.0
## Seconds between reassignments of the pooled OmniLights to the nearest clusters.
@export var light_reassign_s := 0.5
## Extra emission of painted glow blocks (ACCENT, LIGHT, antenna tip).
@export var paint_emission_gain := 1.6

@export_group("World")
## Content (rocks, stations, traffic) of a system lies within this radius around the origin (m).
@export var system_content_radius := 3000.0
## Gates stand this far out (min, max in metres), in the direction of the system they lead to.
@export var gate_distance_m := Vector2(3500.0, 5000.0)
## From here the HUD warns; beyond the hard bound a soft spring pushes the ship back (m).
@export var system_soft_bound := 6500.0
@export var system_hard_bound := 7000.0
@export var bound_push_accel := 25.0
## Gate travel: charge time, speed of the ship leaving the paired gate, shortest tunnel (s).
@export var gate_charge_s := 1.0
@export var gate_exit_speed := 40.0
@export var jump_tunnel_min_s := 1.6
## Main-thread budget per frame for building the next system during charge and tunnel (ms).
@export var jump_build_budget_ms := 10.0
## Jump drive: spool time, range (ly) and cooldown (s).
@export var jump_spool_s := 6.0
@export var jump_drive_range_ly := 25.0
@export var jump_drive_cooldown_s := 180.0
## Warning time of a raid while the player is away from home (s).
@export var raid_warn_time_away := 150.0
## RaidSim (start values; the save package calibrates them against live raids).
@export var sim_pirate_hp := 1600.0
@export var sim_pirate_dps := 40.0
## Offline stand-in for one turret's dps (frozen at the old turret_dps 95 so the live retune does not shift RaidSim).
@export var sim_turret_dps := 95.0
@export var sim_turret_hp := 900.0
@export var sim_turret_eff := 0.8
@export var sim_stagger_s := 6.0
@export var sim_siege_s := 90.0
## n standing turrets deal n^sim_focus_exp times one turret's fire (arcs, range, line of sight).
@export var sim_focus_exp := 0.7
## Raider creep speed towards the hull while it steals (m/s), and how long the shared list of stealable cells lives (s).
@export var pirate_close_speed := 14.0
@export var theft_cache_ttl_s := 30.0
@export var sim_core_hp := 6000.0
@export var sim_loot_frac := 0.2
@export var sim_steal_per_min := 6.0
## Extra damage per pirate level: dmg_scale = pirate_dmg_scale * (1 + pirate_level_dmg * level).
@export var pirate_level_dmg := 0.25
## Market: relaxation time of stock to its target (s), price spread, mission refresh period (s).
@export var market_tau_s := 900.0
@export var market_spread := 0.12
@export var mission_refresh_s := 1200.0
@export var missions_max_active := 3
## Credits traded per reputation point with the faction of the station.
@export var rep_trade_cr := 400
@export var autosave_s := 300.0
@export var npc_station_max_cells := 16000
@export var nest_respawn_s := 3600.0
## Theft protection: cells around an intact ANCHOR / turret anchor.
@export var anchor_radius := 6
@export var turret_cover_cells := 8
@export var steal_time_s := 4.0
@export var steal_range := 18.0
@export var scan_range := 80.0
@export var scan_time_s := 6.0
## NPC traffic: ships per system, respawn delay (s), distance up to which NPC ships get markers (m).
@export var traffic_max := 6
@export var traffic_respawn_s := 90.0
@export var npc_ship_visible_m := 2500.0

@export_group("Combat")
## Pools: projectiles in flight, missiles in flight (total and per launching body), explosions resolved per tick.
@export var proj_max := 320
@export var missile_max := 48
@export var missile_per_body_max := 12
@export var explosions_per_tick := 6
## Cells a kinetic round may punch through, and the impulse scale of a kinetic hit.
@export var kinetic_dda_max_cells := 24
@export var kinetic_impulse_mult := 1.0
## Shield ellipsoid: scale of the body's bounds, margin (m), seconds the bubble stays visible after a hit.
@export var shield_scale := 1.15
@export var shield_margin_m := 1.5
@export var shield_visible_s := 1.5
## Global multipliers: shield capacity, weapon damage, damage scale of NPC auto turrets.
@export var shield_mult := 1.0
@export var weapon_dmg_mult := 1.0
@export var npc_turret_scale := 0.14
## Damage scale of the guns (G1 weapons, beams and cannons) of NPC ships spawned by `Fleet.spawn`; pirates replace it
## by `pirate_dmg_scale` when their AI starts. Per-class `firepower` and `toughness` live in data/combat/loadouts.json.
@export var npc_gun_scale := 1.0
## Aiming: gimbal assist cone (deg), soft-target cone (deg) and range (m), lock cone (deg).
@export var gimbal_assist_deg := 4.0
@export var soft_target_deg := 10.0
@export var soft_target_range := 2000.0
@export var lock_cone_deg := 6.0
## Incoming-missile warning distance (m), hull length (m) below which a body counts as a fighter for PD,
## seconds an attacker stays remembered.
@export var missile_warn_dist := 600.0
@export var pd_fighter_len_m := 16.0
@export var attacker_memory_s := 15.0
## Combat script budget per physics tick (ms).
@export var combat_budget_ms := 2.5

@export_group("Sim")
## Faction simulation (docs/plan-faction-sim.md). Provisional values, F7 tunes them.
## Simulation on or off (off: the world stays as World 1 left it).
@export var sim_enabled := true
## Fixed step of the off-screen simulation, seconds of world time.
@export var sim_tick_s := 10.0
## Warning lead of faction events, seconds.
@export var event_lead_s := 180.0
## Warning lead of pirate raids on faction systems, seconds.
@export var pirate_lead_s := 120.0
## Events within this many lanes of the player's system are announced.
@export var notify_hops := 2
## Minimum seconds between two announcements.
@export var notify_gap_s := 20.0
## Minimum seconds between two sieges by one faction.
@export var siege_interval_s := 3600.0
## A faction can besiege the home from a system this close (lanes).
@export var siege_hops := 4
## Share of the strike pool a siege commits.
@export var siege_power_share := 0.3
## Cap of a siege force in raider power (F7 tunes against W13).
@export var siege_max_power := 3.4
## A queued siege starts only this far ahead of the next pirate raid.
@export var siege_gap_s := 120.0
## Expected length of a siege, seconds.
@export var siege_expected_s := 180.0
## Seconds between raids of one live nest on faction systems.
@export var pirate_raid_interval_s := 10000.0
## Reach of a nest raid (lanes).
@export var pirate_raid_hops := 3
## Power range of a nest raid.
@export var pirate_raid_power := Vector2(1.0, 3.0)
## Two territories are in contact within this many lanes over independents.
@export var contact_hops := 3
## A border attack reaches this far over independents.
@export var attack_hops := 3
## Relation at or below which a pair in contact goes to war.
@export var war_at := -50.0
## Relation relaxation per hour towards the start value.
@export var rel_relax_k := 0.15
## Relation pressure per shared lane and hour.
@export var rel_border_per_h := 4.0
## Shared lanes counted for the pressure.
@export var rel_border_cap := 2
## Relation pressure per hour of a pair in contact without a shared lane.
@export var rel_contact_per_h := 6.0
## Chance per hour and contact pair of a border incident.
@export var incident_per_h := 0.2
## Relation lost to an incident.
@export var incident_hit := 8.0
## Reachability rule: war within this many hours from the start value.
@export var war_reach_h := 8.0
## Relation lost to each attack between a pair.
@export var rel_attack_hit := 10.0
## Minimum war length in hours.
@export var war_min_h := 1.5
## Share of its war-start power one side must lose before a truce can follow.
@export var war_weariness := 0.4
## Length of a truce in hours.
@export var truce_h := 2.0
## Relation a truce starts at.
@export var truce_rel := -20.0
## Chance per hour that a war ends in a truce anyway.
@export var truce_chance_per_h := 0.5
## Seconds between border attacks of one warring pair.
@export var border_attack_interval_s := 1500.0
## Share of the strike pool a border attack commits.
@export var attack_power_share := 0.17
## Delay before a counter-attack.
@export var counter_delay_s := Vector2(300.0, 900.0)
## Share of the strike pool a counter-attack commits.
@export var counter_power_share := 0.25
## Chance per hour that a peaceful faction claims a neighbour.
@export var expand_per_h := 0.04
## Lead time of an expansion.
@export var expand_lead_s := 600.0
## Control lost by a won attack (times the power ratio factor).
@export var capture_hit := 40.0
## Control regrown per hour without an event.
@export var control_regen_per_h := 10.0
## Control an owner change starts with.
@export var flip_control := 60.0
## Hours a flipped system is protected.
@export var flip_protect_h := 4.0
## A faction never drops below this many systems.
@export var faction_min_systems := 2
## Station condition lost when the attacker wins.
@export var station_dmg_win := 0.35
## Station condition lost when the attacker loses.
@export var station_dmg_loss := 0.1
## Station condition repaired per hour without an event.
@export var station_repair_per_h := 0.25
## Faction credits per full station condition repaired.
@export var repair_cost_per_hp := 120.0
## Income per hour of a faction core.
@export var income_core := 60.0
## Income per hour of a trade hub.
@export var income_hub := 30.0
## Income per hour of a mining belt.
@export var income_belt := 20.0
## Income per hour of an empty system.
@export var income_empty := 5.0
## Income per hour of a live pirate nest.
@export var income_nest := 25.0
## Upkeep per fleet power and hour.
@export var upkeep_per_power_h := 1.0
## Income factor while at war.
@export var war_income_mult := 0.85
## Cap of faction credits.
@export var res_cap := 4000.0
## Garrison weight of every system.
@export var garrison_base_w := 1.0
## Extra garrison weight of a border system.
@export var garrison_border_w := 2.0
## Extra garrison weight of a faction core.
@export var garrison_core_w := 3.0
## Extra garrison weight of a system with weak station defence.
@export var garrison_bare_w := 2.0
## Station turret strength below which a system counts as bare.
@export var garrison_bare_eq := 6.0
## Battle ships live at once; the rest wait as reserve.
@export var battle_live_max_ships := 16
## A live battle is resolved off-screen after this long.
@export var battle_live_max_s := 420.0
## Seconds between reserve ships entering through the gate.
@export var reinforce_s := 10.0
## Cap of an off-screen battle, seconds.
@export var battle_sim_max_s := 900
## Reputation with a faction for killing one of its ships in a battle.
@export var rep_kill_enemy := -4
## Reputation with the other side for killing its enemy's ship.
@export var rep_kill_ally := 2
## Reputation gain cap per faction and battle.
@export var rep_battle_cap := 12
## Reputation loss cap per faction and battle.
@export var rep_battle_loss_cap := 20
## Reputation for helping a defence to victory.
@export var rep_defend_win := 5
## Reputation a hostile faction recovers per hour towards -25.
@export var rep_recover_per_h := 2.0
## Budget of one director tick, milliseconds (p95 on 127 systems). A tick runs every `sim_tick_s`, so 2 ms is far below
## a frame's worth per second; the measured p95 is 0.9 to 1.2 ms on a loaded shared machine.
@export var sim_tick_budget_ms := 2.0

@export_group("Escape")
## The whole base-shuttle feature: a disabled player ship ejects into the indestructible base shuttle. Off = old death path.
@export var escape_enabled := true
## Player hull fraction at or below which the main ship is disabled (the crew ejects).
@export var player_disable_hull := 0.15
## Seconds the eject key is held in the main ship before the manual eject fires.
@export var eject_hold_s := 1.0
## Launch speed of the shuttle over the wreck's velocity, m/s (up from the cockpit).
@export var eject_speed := 8.0
## Seconds after launch in which shuttle and wreck do not collide.
@export var eject_nocollide_s := 2.0
## Top speed of the base shuttle as a factor on `max_speed` (it never boosts).
@export var shuttle_speed_mult := 0.6
## Factor on the repair price charged for the rebuild at a friendly station.
@export var rescue_fee_factor := 1.0
## Seconds the player's wreck lasts before it crumbles.
@export var wreck_life_s := 600.0
## Seconds an NPC wreck lasts before it crumbles.
@export var npc_wreck_life_s := 600.0
## Seconds of the crumble phase at the end of a wreck's life.
@export var wreck_crumble_s := 8.0
## Most cells a crumbling wreck loses per physics tick.
@export var wreck_crumble_cells_per_tick := 40
## Most NPC wrecks per system; past it the farthest from the player crumbles early (the player's wreck never counts).
@export var wrecks_max := 6
## Seconds the hidden original ship lives after ejection before it is freed.
@export var wreck_handoff_s := 1.0
## NPC crews eject: a broken NPC ship leaves a wreck and an escape shuttle (S1b). Off = the old NPC death.
@export var npc_eject := true
## Most live NPC escape shuttles per system; past it a broken ship just breaks.
@export var npc_shuttles_max := 6
## Seconds an NPC shuttle lives without escape or rescue (its life support), then it is destroyed.
@export var npc_shuttle_life_s := 180.0
## Reputation change with a faction when the player kills one of its escape shuttles (pirates: none).
@export var rep_kill_escape := -8
## Radius around an NPC shuttle in which a ship of its faction may be called to pick it up, m.
@export var rescue_call_m := 4000.0
## Seconds between two searches for a rescuer of each unattended NPC shuttle.
@export var rescue_scan_s := 2.0
## Pickup distance of a rescuer to the shuttle, m, plus the rescuer's half length.
@export var rescue_pickup_m := 30.0

@export_group("Landmarks")
## The first station of a trade hub or faction core is a landmark (`LandmarkComposer`).
@export var landmark_stations := true

@export_group("Salvage")
## Share of a block's cost the mining beam gets out of a wreck: about 2 500 Cr for a fighter, 13 000 for a frigate.
@export var salvage_share := 0.15
## Hit points per second the beam takes off each wreck cell in reach.
@export var salvage_dps := 40.0
## Linear damping of the wreck of a shot ship, so it comes to rest where it can be cut.
@export var salvage_wreck_damp := 0.3
## Cells cut into an old hulk before its hoard is open.
@export var salvage_breach_cells := 30
## Worth of an old hulk's hoard, base credits per ring.
@export var hulk_hoard_cr_per_ring := 3000.0
## Chance of an old hulk in a system of ring 3, what each ring further out adds, and the chance pirates sit by it.
@export var hulk_chance := 0.12
@export var hulk_chance_per_ring := 0.06
@export var hulk_guard_chance := 0.5
## How fast a hulk turns, rad/s.
@export var hulk_spin := 0.008

@export_group("Performance")
## Run meshing, collision faces and collision boxes in the native GDExtension (`bin/`, sources in
## `native/`). Off = the GDScript originals, same output. Without the library it is off whatever this says.
@export var native_core := true
## Hull split: the cells of the pieces one split builds (meshes and colliders) in the same tick. A piece that does not fit in what is
## left of this budget gets its first build through the async path over the next ticks (budgets `dispatch_budget_ms`,
## `mesh_budget_ms`, `collider_budget_ms`), so one tick never carries the whole build of a broken-off hull. Counted in cells, never
## in time (deterministic). Only with `VoxelBody.async_meshing`; without it every piece is built at once. 384 noisy cells are set up in
## 0.7 to 0.9 ms with the native core (about twice that in GDScript), measured on the dev PC.
@export var split_sync_cells := 384

@export_group("Economy")
## Master switch of the NPC economy (docs/plan-economy.md): EconSim stepping, site markets, supply missions, live
## shipment freighters, income coupling. On since S13 (docs/decisions.md 2026-12-14 S13 switch-on branch); `VOXELRAUM_ECON=0` starts a process with it off. The new modules, factory commands and the four new goods in the
## background market do not depend on it.
@export var econ_enabled := true
## A site steps every this many econ ticks (each tick steps the sites with `sid % econ_stride == tick_no % econ_stride`).
## The booked made value lags the unstaggered one by up to one stride of production: 1.5 % at 12, 3.5 % at 24, 5.8 % at 48 over 1 h
## (docs/decisions.md, E1 review fixes); exact once the sites are flushed to one instant.
@export var econ_stride := 48
## Balance pass: output of an item = this x its demand (factor on the line rates, frozen at world creation). 1.25 since S13 (ES1: the
## measured stability lever; the balance band of plan-economy Decision 2 moved to S/D 1.15-1.30).
@export var econ_margin := 1.25
## Largest balance factor f_i; above it is a data error in roles.json (never clamped).
@export var econ_f_max := 5.0
## Hours of output a made item keeps in stock (target = rate x this).
@export var econ_buffer_h := 4.0
## Hours of use an eaten item or a line input keeps in stock (target = rate x this).
@export var econ_need_h := 6.0
## Cap of a made item = max(this x target, target + 2 x load).
@export var econ_cap_mult := 2.0
## Shortage: stock below this share of the target.
@export var econ_short_frac := 0.25
## Producers per (consumer, item) route.
@export var econ_suppliers := 2
## Longest shipment route in lane hops. 8 since L6 (was 5): the lab's best set needed the reach (docs/decisions.md 2026-12-08 L6); 10 since S13 (ES1).
@export var econ_route_hops := 10
## Largest shipment, units.
@export var econ_load := 150.0
## Smallest shipment, units.
@export var econ_load_floor := 1.0
## Lowest rate a scaled production line may have, units per game hour (below it a minimum shipment waits too long).
@export var econ_rate_min := 0.25
## Most shipments in flight in the galaxy.
@export var econ_max_shipments := 160
## Seconds a shipment needs per light year of lane.
@export var econ_s_per_ly := 20.0
## Seconds a shipment spends in each system on its path.
@export var econ_dwell_s := 90.0
## Loss chance per system entered, before pressure and control.
@export var econ_risk_base := 0.01
## Share of a lost shipment's base value that becomes the nearest nest's loot value.
@export var econ_loot_share := 0.6
## The same share when the player destroys the freighter.
@export var econ_player_loot_share := 0.5
## Weight of the production index on faction income (0 = no coupling; E8 steps it).
@export var econ_income_weight := 0.0
## Galaxy-mean production index of the undisturbed bench (E8 sets it).
@export var econ_pi_ref := 1.0
## Weight of nest loot value on pirate income (E8 fits it).
@export var econ_loot_income := 0.0
## Market report (src/trade/market_report.gd): seconds of world time between two reports, and how many gates around the
## player's system and his home it covers.
@export var market_report_s := 600.0
@export var market_report_gates := 2
## Share a trade port keeps of every sale and purchase.
@export var econ_port_fee := 0.08
## Lab candidate (docs/plan-sandbox.md F.1): 0 = a consumer's route entry holds the `econ_suppliers` nearest producers;
## 1 = every producer in reach (nearest first), the spare check stays per dispatch.
@export var econ_supplier_mode := 1
## Lab candidate: false = a producer ships only while `stock - target >= load`; true = it ships `min(load, stock - target,
## consumer deficit)` once that reaches `econ_load_floor`.
@export var econ_spare_partial := false
## Lab candidate: dock slots a mine or post has at least (one slot is today's rule for a site with one station).
@export var econ_slots_min := 2
## Lab candidate: true = `EconSim.trade` adds at most `cap - stock`, the rest is refused by the site.
@export var econ_site_cap_trade := false
## Lab candidate (last resort): > 0 = background supplies at this rate (units per game hour) up to `econ_short_frac` x target,
## booked as made supplies at the site. 0 = off.
@export var econ_restock_h := 0.0
## Lab candidate (Builder 1 E1, consumer side): > 0 = an off-map sink drains the stock above a site's cap with this time constant
## in game hours: per step `(stock - cap) x (1 - exp(-dt_h / tau))` leaves the site and is booked as used. 0 = off (today).
## Hides a player's surplus by deleting goods. 0.25 since S13 (S8: ore and steel post-flood recovery 8/8 in and out of sample); the sink
## threshold is the cap, never below it.
@export var econ_sink_tau_h := 0.25
## Lab candidate "lines overdrive" (fallback arm of E1): the sink drains the stock above `cap x this` instead of above the cap, so a
## flooded site's line drops below its cap between steps and is no longer counted as full. 1 = the cap itself. Only read while
## `econ_sink_tau_h` > 0.
@export var econ_sink_floor := 1.0
## Lab candidate (docs/plan-sandbox.md F.1, L5b): true = every hub gets a supplies line (`roles.json` row `hub_farm`), the balance
## pass includes it. Changes the layout, so a save made under another value is rebalanced on load (`EconSites.layout_version`).
@export var econ_supplies_hubs := true
## Lab candidate: true = every owned hub without a role gets one tier-2 line, the works item with the largest deficit among the
## sites within `econ_route_hops` (computed at build from the founder layout, ties by item order).
@export var econ_regional_works := true
## S7 master switch (docs/plan-sandbox-track.md), on since S13 (off = the old layout, byte for byte): the hubs' works lines (alloy, electronics, munitions) are placed so that every
## consumer line has a producer within `econ_route_hops` lanes over lanes that no pirate system blocks, and a hub's lines no longer follow its
## current owner. Off, the layout is byte for byte what it was. Changes the layout, so a save made under the other value is rebalanced on load
## (`EconSites.layout_version` gets the suffix `,p2`). S13 turns it on and regenerates the goldens once.
@export var econ_place_v2 := true
## ES1 (docs/plan-econ-stability.md), on since S13: the X3 measurement counts the model's room cut (`limit - runs`, plan-economy Decision 5:
## output-full time counts as produced) instead of a 60 s snapshot of "stock at cap". Measurement only: no economy decision reads it.
@export var econ_x3_exact := true
## ES1, on since S13: every consumer's route entry is built once at the start (no per-tick budget) and an ownership flip keeps the route cache
## (paths do not depend on owners). Changes which consumer gets its BFS when, so a hash that covers dispatch moves with it.
@export var econ_routes_v2 := true
## ES1, on since S13: `is_blocked` and the lab's X1 exclusion read "every cached route of that need is blocked" (plan-economy Decision 4),
## set from all rows of the need, not only from a spare producer that was looked at. Stricter than before.
@export var econ_blocked_v2 := true
## ES1, 1.0 since S13 (2.0 = `data/world/econ/roles.json` `specialist_mult` as it was): the factor on a specialist's lines (core spec lines, hub spec2
## lines). 1.0 keeps the roles (which sites make which good) and drops the x2 capacity that a war locks in. Changes the layout, so a save
## made under another value is rebalanced on load (`EconSites.layout_version`).
@export_range(1.0, 4.0, 0.25) var econ_specialist_mult := 1.0
## ES1, 1.0 since S13 (0.0 = off): a made item with a surplus starts a fresh world at `min(target + this x load, cap)`, so the first consumer finds a spare
## producer on tick 1 (docs/decisions.md 2026-12-13 B1 dg1, point 4). Fresh worlds only (not a flip or a rebuild).
@export_range(0.0, 2.0, 0.25) var econ_start_surplus := 1.0
## ES1, on since S13: a stepped spare producer serves the consumer with the lowest (stock + inbound) / target that lists it, after the
## consumer-driven dispatch (first-come in stride order starves consumers whose producers sit just under target + load).
@export var econ_serve_v2 := true
## ES1, on since S13: a shipment that arrives at a site whose line has filled the room meanwhile (in-flight units are counted at dispatch, a
## line is not told about them) is clipped at the cap and the excess written off (`_lost`, conservation holds), like the clip of `_flip`. Without
## it the stock sits above the cap until the eats drain it (the lab's cap violation, which makes a run unstable).
@export var econ_arrival_cap := true
## Steel plan (docs/plan-steel.md), 2.0 since S13 (0.0 = off): hours of a consumer's net use (eaten minus made, per hour) that an NPC shipment may fill
## above its target. A load to consumer c of item i carries at most `max(target + this x net use - (stock + inbound), econ_load_floor)`, so a
## flooded producer no longer tops a hub with its own line up by 75-150 units that take 8-15 h to use (mechanism M1).
@export_range(0.0, 4.0, 0.5) var econ_fill_h := 2.0
## Income plan (docs/plan-income.md), on since the S13 sync (arm v3): the price of a held item follows `EconSim.stock_resp` instead of `sqrt(target / stock)`. In a working
## economy consumers sit at their target and producers at target + load, so a plain `sqrt(target / stock)` leaves hauling no margin (the 12 % spread eats the
## 15-30 % gradient) and one 100-unit hold drives a shelf sized for NPC flow (target 9) to the clamp. On: the reference of a producer is target + load, a pure
## consumer's price is raised by `econ_price_premium` (a delivered-price premium), and `econ_price_depth` adds player-scale units to both sides of the ratio.
## Prices do not feed NPC dispatch, so the knob leaves `econ_hash` unchanged. Off: byte-identical to the old expression.
@export var econ_price_v2 := true
## Income plan: premium on the stock response of a held item the site eats and does not make (0.4 = +40 % before the 1.6 clamp). Only with `econ_price_v2`.
@export_range(0.0, 0.6, 0.05) var econ_price_premium := 0.4
## Income plan: units added to target and stock inside the root of `stock_resp` (a player's hold of 100 moves a shelf of 9 by far less). Only with `econ_price_v2`.
@export_range(0.0, 300.0, 10.0) var econ_price_depth := 100.0
## Steel plan step 9, on since the S13 sync (arm v3; default off on main): a consumer below its target that has a blocked route (a lab blockade or an enemy's system on the path) and gets no
## load from its cached suppliers looks for the nearest spare producer a breadth-first search around the blocked systems reaches (within
## `econ_route_hops`) and takes one load from it along that path. Acts only where a route is blocked (a lab blockade, or an enemy's system under a war), so a world with no blocked route is unchanged.
@export var econ_detour := true
## Spiral follow-up (decisions 2026-12-15, S8 ore), only with `econ_detour`: the detour serves a consumer only while its stock plus inbound is below this share of
## its target (1.0 = every consumer below target, as before); a lower value keeps the detour for real shortages and out of the top-ups of a flooded world.
@export_range(0.05, 1.0, 0.05) var econ_detour_frac := 0.5
## Econ tick spikes (docs/decisions.md 2026-12-14), 3 since the S13 sync (arm v3; 0 = off, the default on main), only with `econ_routes_v2`: the route entries a cold start or an ownership flip queue
## (`EconSim._cache_pending`) are rebuilt at most this many breadth-first searches per econ tick instead of all in one tick (the 33-67 ms cold tick and the
## 5-19 ms flip ticks of the v3 arm). The consumers whose next step is nearest go first (sid as tie-break), so a site has its rows when it is stepped as long as
## the budget covers the sites of one slot; a consumer that waits for its rows is skipped by dispatch and serve. Changes when routes exist, so the hash moves.
@export_range(0, 32, 1) var econ_route_spread := 3
## S7 fallback (docs/plan-sandbox-track.md, pre-agreed), default empty: items whose site markets keep the legacy price and stock (the
## station's seeded target, the player's own trades only) while the economy runs. The economy itself is unchanged; only the port (`Market`)
## ignores the site for these items. S13 sets it for the goods whose X1/X3 stay below target (docs/decisions.md 2026-12-13 S7). Not a lab knob.
@export var econ_legacy_price_items: PackedStringArray = PackedStringArray()
## Lab candidate: NPC eats and crew x this (the balance pass rescales supply). 1 = today.
@export var econ_demand_mult := 1.0
## Lab candidate: the export rows at hubs x this. 1 = today.
@export var econ_export_mult := 1.0
## Reputation for each hop of an escorted shipment.
@export var rep_escort_hop := 2
## Reputation lost for killing a faction's freighter.
@export var rep_freighter_kill := 10
## Most factory effect emitters per station.
@export var factory_fx_max := 24
## Most factory status lamps per station.
@export var factory_lamp_max := 64

# --- mp tuning (docs/plan-mp-stage1.md 3.9; added by 1.3a, later packages only read) ---
@export_group("Hull market")
## Hulls for sale (docs/plan-sandbox-3-ships.md): new = material value x factor, less the discount from allied standing; used =
## factor x value of what is left, carrying `hull_used_debt` x the material of its design. Used hulls keep this share of the
## blocks. Capitals are sold from this ring outward.
@export var hull_new_factor := 1.15
@export var hull_allied_discount := 0.1
@export var hull_used_factor := 0.6
@export var hull_used_debt := 0.4
@export var hull_used_share_min := 0.55
@export var hull_used_share_max := 0.85
@export var hull_capital_ring := 5

@export_group("Multiplayer")
## Orders per second a seat may give for commands with rate "intent" (token bucket refill).
@export var mp_intents_per_s := 2.0
## Burst size of that bucket.
@export var mp_intent_burst := 4
## Aim error of the skilled-human autopilot profile, degrees (1.6).
@export var mp_aim_error_deg := 1.2
## Reaction time of the autopilot aim and reflex rules, seconds (1.6).
@export var mp_reaction_s := 0.35
## What one seat says aloud reaches the others: at most this many characters, at most once per this many seconds.
@export var mp_heard_chars := 160
@export var mp_heard_gap_s := 5.0
## Fallback sensor range of a ship without a scanner, metres (1.7).
@export var mp_sensor_range_m := 6000.0
## Seat port (TCP, localhost) on or off, and its port (1.8).
@export var mp_seatport_enabled := false
@export var mp_seatport_port := 47900
## Messages per second a seat-port connection may send; burst is twice this (1.8).
@export var mp_port_msgs_per_s := 20.0
## Seconds a seat is kept after its connection drops; its wingman is freed with it (1.8, 1.9).
@export var mp_seat_linger_s := 60.0
## Wingman ship class, respawn delay in seconds, formation offset behind the owner in metres (1.9).
@export var mp_wingman_class := "frigate"
@export var mp_wingman_respawn_s := 60.0
@export var mp_wingman_offset := Vector3(60, 0, 20)
## Watchdog (1.13): game seconds without progress before a seat counts as stuck, failed orders in a row that
## count as stuck, and stuck episodes before the seat is parked.
@export var mp_stuck_game_s := 600.0
@export var mp_stuck_fail_streak := 5
@export var mp_stuck_park_count := 3
# --- end mp tuning ---

# --- faction long-run balance (docs/plan-sandbox-track.md S5; later packages only read) ---
@export_group("Faction balance")
## S5 master switch, on since S13: every number below acts only with it on, and off the faction sim is byte for byte what it was.
## On: a build whose head of the queue cannot be paid (or does not fit `fleet_cap`) falls back to the next class that can, and the
## start credits and the growth of a faction follow the values below. S13 turned it on and regenerated the goldens once.
@export var faction_balance_v2 := true
## Rebuild discount: with the knob on a faction below its start power pays this share less for a ship per unit of its power
## deficit (1 - power / start power, 0..1). Pirates and factions at or above their start power pay full price.
@export_range(0.0, 0.9, 0.01) var v2_rebuild_discount := 0.75
## Border attacks of the territorial factions commit this many times the usual force while the knob is on (A6: flips per hour).
@export_range(1.0, 3.0, 0.01) var v2_attack_mult := 2.0
## Income of a faction below its start power grows by this share of its power deficit (1 - power / start power, 0..1): the weak
## faction earns up to `1 + this` times its income (A4, A5). Knob on only.
@export_range(0.0, 2.0, 0.05) var v2_weak_income_bonus := 1.5
## A border attack on a system whose last attacks were all repulsed commits this much more force per repulse (1 + this x repulses),
## up to `v2_attack_repulses_max` repulses; a win or a flip resets the count. Knob on only (A6: first flip, flips per hour).
@export_range(0.0, 2.0, 0.05) var v2_attack_escalation := 0.25
@export_range(0, 8) var v2_attack_repulses_max := 4
## Growth bound: a territorial faction does not build past this many times its start power (its `fleet_cap` stays the hard limit),
## so the strongest faction levels off below its cap and the weaker ones stay within 3x of it (A4: dominance). Knob on only.
@export_range(1.0, 4.0, 0.05) var v2_growth_cap := 1.6
## Start credits as a share of `res_cap` with the knob on (off: `FactionSim.START_RESOURCES_SHARE`, 0.25). Bounded to 0.05..0.5: `FactionSim.fresh` clamps it at runtime (the range
## below is only the editor hint), so a value outside is used as the nearer edge.
@export_range(0.05, 0.5, 0.01) var v2_start_share := 0.25
## A won border attack lowers the control of its target this much more than before (x `capture_hit`): systems change hands after
## fewer wins, so flips per hour (A6) rise without a higher win rate of the attacker (W4). Knob on only.
@export_range(1.0, 3.0, 0.05) var v2_capture_mult := 2.0
## Hours a flipped system is protected with the knob on (`flip_protect_h` off). A counter-attack that retakes a lost system waits for
## this protection and was cancelled by the next truce almost every time (the war is 1.5-3.5 h long), so no system flipped back
## (A6: flips per hour on the seeds where all factions sit at their growth bound). Knob on only.
@export_range(0.25, 4.0, 0.05) var v2_flip_protect_h := 4.0
## Siege: a border attack on a system whose last attacks were repulsed this many times in a row (see `v2_attack_repulses_max`, counted
## without that cap) is sized to beat the system's defence by `v2_siege_margin` instead of a fixed share of the strike power, as long as
## that takes at most `v2_siege_share` of the strike power; if it takes more the attack is not sent (no ships thrown away). 0 = off.
## Without it 90 % of the border attacks on the seeds where every faction sits at its growth bound carry less force than the target's
## defence and lose, so the front does not move (A6). Knob on only.
@export_range(0, 12) var v2_siege_after := 3
@export_range(1.0, 2.0, 0.05) var v2_siege_margin := 1.2
@export_range(0.1, 1.0, 0.05) var v2_siege_share := 0.9
## The siege is only laid on a defender whose power is at least this share of its start power (the faction that has been ground down is
## left alone and keeps its normal attacks, so the siege cannot starve the weakest faction: A3, A4, A5). Knob on only.
@export_range(0.0, 1.5, 0.05) var v2_siege_defender_min := 1.0
## At most one siege per pair of factions in this many hours (a siege wins and takes a system; the next one waits, so the weaker
## faction is not ground down by a chain of them). Knob on only.
@export_range(0.0, 24.0, 0.25) var v2_siege_gap_h := 24.0
## A defender that holds fewer systems than this is not besieged (it is only subject to the ordinary attacks), so a siege cannot take
## the last systems of the weakest faction and leave it at zero credits (W16). Knob on only.
@export_range(0, 12) var v2_siege_min_systems := 4
## A faction at or above its start power builds only from a surplus: the build must leave at least this share of `res_cap` in the
## treasury (below its start power it rebuilds freely, on the discount). Without it a faction under sustained attack spends every credit
## on growth above its start power and sits at zero for hours (W16). Knob on only.
@export_range(0.0, 0.5, 0.01) var v2_build_reserve := 0.1
## Expansion ceiling (fbal), 1.4 since the S13 sync (arm fbal; 0 = off, the default on main): with `faction_balance_v2` on, no faction plans an expansion (and a pending one ends 'full') once the
## territorial factions together hold this many times their start systems. 0 = off. A6 (owned total 70-150 %) fails through
## expansion alone: seed 17 started at 35 systems and made 19 expansions (154.3 %).
@export_range(0.0, 3.0, 0.01) var v2_expand_fill := 1.4
## 0.05 since the S13 sync (arm fbal; 0 = off, the default on main). Chance of an expansion per hour and faction while at peace, with `faction_balance_v2` on (0 = `expand_per_h`). A faster pace lifts
## flips per hour on the quiet seeds (A6 counts expansions), the ceiling above keeps the owned total under the bound.
@export_range(0.0, 0.5, 0.005) var v2_expand_per_h := 0.05
## 2.4 since the S13 sync (arm fbal; 0 = off, the default on main). Absolute growth bound, with `faction_balance_v2` on: a territorial faction does not build past this many times the SMALLEST start
## power of the territorial factions (never below its own start power; `v2_growth_cap` and `fleet_cap` still apply). The strongest
## start (30 against 18 and 19) is the only one it binds. 0 = off. A4 compares absolute powers, so 1.6 x 30 = 48 trips it as soon as
## the weakest faction is 11 % below its start power.
@export_range(0.0, 5.0, 0.01) var v2_growth_cap_abs := 2.4

# --- hangars and drones (docs/plan-hangar.md, stage 2(a), defaults D1 to D12; track F lands them, B and E read them) ---
@export_group("Drones")
## D1: seconds until a lost drone is rebuilt in its hangar.
@export var drone_rebuild_s := 40.0
## D1: what a rebuilt drone costs the carrier's owner (item -> units); empty = free.
@export var drone_rebuild_cost: Dictionary = {}
## D8: seconds the drones of a dead carrier fight on before they break up.
@export var drone_orphan_s := 30.0
## D9: most drones alive in the world at once.
@export var drone_cap_world := 16
## D9: a drone does not chase further than this from its carrier (m) ...
@export var drone_leash_m := 900.0
## ... and engages hostiles within this range of its carrier (m).
@export var drone_engage_m := 700.0
## D9: drone top speed and thrust as a multiple of the ship value.
@export var drone_speed_mult := 1.3
## D11: first raid number whose wave brings one pirate carrier (0 = never), and HANGAR_S blocks per pirate nest.
@export var raid_carrier_from := 3
@export var npc_hangars := 1

@export_group("Heads")
## A model as head of each faction (docs/plan-heads.md). Off: the game is as before. Start flag `-- --heads` switches it on.
@export var heads_enabled := false
## Seconds between two regular questions to one head.
@export var heads_beat_s := 2400.0
## Questions per head and hour (answers to another head: `FactionHeads.OFFER_ASKS_PER_H`).
@export var heads_asks_per_h := 3
## A head is fresh (may postpone a rule outcome) this long after a valid answer.
@export var heads_fresh_s := 3600.0
## After this long without an answer a postponed rule outcome, an offer or a call takes its default.
@export var heads_wait_s := 600.0
## An older answer is dropped.
@export var heads_answer_max_s := 300.0
## Hours an alliance lasts.
@export var heads_pact_h := 12.0
## Income factor of both partners.
@export var heads_pact_income := 1.05
## Weak (nobody may go to war on it): below this share of the start power or fewer systems than `heads_weak_systems`.
@export var heads_weak_share := 0.6
@export var heads_weak_systems := 5
## Seconds between two big moves (war, pact, betrayal) of one faction and in the whole galaxy.
@export var heads_big_gap_s := 7200.0
@export var heads_galaxy_gap_s := 1200.0
## A war a fresh head is part of lasts at most this many hours.
@export var heads_war_max_h := 4.0
## Pay factor of the strike mission a head asks the player for.
@export var heads_help_pay := 1.25
