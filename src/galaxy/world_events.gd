class_name WorldEvents
extends Node
## Signals between the world systems (`main.events`); nobody polls each other.

enum Level { INFO, WARN, DANGER }

signal notify(text: String, level: int, action: String)
## A notice of the same kind as an earlier one (inside notify_gap_s): the toast with `old_action` takes the new text and action.
signal notify_folded(old_action: String, text: String, action: String)
signal system_entered(system_id: int)
signal system_left(system_id: int)
signal gate_passed(gate_id: String)
signal gate_repaired(link_id: int)
signal pirate_killed(system_id: int, ship: Ship)
## "home" for the player's station.
signal docked(station_id: String)
signal undocked(station_id: String)
signal traded(station_id: String, item: String, units: float, credits: int)
signal home_raid_resolved(result: Dictionary)
signal blocks_stolen(count: int)
signal wreck_scanned(station_id: String)
signal nest_destroyed(system_id: int, large: bool)
## The yard at home finished a ship; `own_design`: from a blueprint the player saved himself.
signal ship_built(name: String, own_design: bool)
signal missions_changed
## Something was paid or earned at once: mission, site load, bounty, relic, goal. `what` names which.
signal rewarded(what: String)
# --- faction simulation (docs/plan-faction-sim.md, WorldEvents) ---
## A happening of the simulation: {"type", "event", "system", "attacker", "defender", "text", "level"}.
signal sim_event(happening: Dictionary)
signal ownership_changed(system_id: int, old_owner: String, new_owner: String)
signal relation_changed(a: String, b: String, state: int)
signal battle_started(event_id: int, system_id: int, live: bool)
signal battle_ended(event_id: int, system_id: int, result: Dictionary)
## Every NPC ship death; `pirate_killed` stays as it is. `killer` is `ship.last_hit_by`.
signal ship_destroyed(system_id: int, ship: Ship, killer: Node)
# --- economy (docs/plan-economy.md, data model) ---
## A shipment was lost; `cause` is "pirates", "player" or "blockade", `base_id` the base it concerned ("" for none).
signal shipment_lost(id: int, sid: int, item: String, units: float, cause: String, base_id: String)
## A site's item crossed the shortage line (`econ_short_frac` of its target) one way or the other.
signal shortage_changed(sid: int, item: String, short: bool)
