class_name AdriftHull
extends VoxelBody
## A captured hull (docs/plan-sandbox-7-plunder.md): it hangs in a breakers' yard while the nest stands, drifts free for
## half an hour once the nest is gone and is claimed by whoever flies up to it and holds the dock key, or by the command
## `claim_hull`. A used hull of `HullMarket`, so it is made on a worker: it has no blocks for the first moments.

const GROUP := &"adrift_hull"
## A claim needs his ship this close (m, centre to centre) and this slow against the hull (m/s).
const CLAIM_M := 60.0
const CLAIM_SPEED := 5.0
## Seconds the dock key is held for it.
const HOLD_S := 2.0
const LIFE_S := 1800.0
const DRIFT_MPS := 0.8

## {"station", "class", "faction", "seed"} (`NestKinds.hull_of`).
var spec := {}
var main: Main
## Held in its yard: it cannot be claimed and is not saved (the nest hangs it up again).
var moored := true
## World time it is gone, once adrift.
var until := 0.0
var drift := Vector3.ZERO

var _held := 0.0
var _key_used := false  # the key has done its claim: released before it counts again


## A hull by `spec` under `host`, moored at `xform` (its middle).
static func spawn(host: Node, m: Main, hull_spec: Dictionary, xform: Transform3D) -> AdriftHull:
	var h := AdriftHull.new()
	h.spec = hull_spec
	h.main = m
	h.transform = xform
	h.invulnerable = true
	h.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	h.freeze = true
	h.gravity_scale = 0.0
	h.add_to_group(GROUP)
	host.add_child(h)
	h.reset_physics_interpolation()
	HullMarket.captured(hull_spec, false)
	return h


## Waits for the worker and builds the hull now.
func settle() -> void:
	if grid == null:
		_build(HullMarket.captured(spec, true))


## Lets it go: it drifts until `world_time` reaches `gone_at`.
func cast_off(gone_at: float) -> void:
	moored = false
	until = gone_at
	drift = -transform.basis.z.normalized() * DRIFT_MPS   # out of the yard the way it noses


## Share of its blocks that is left; 0 while it is being made.
func share() -> float:
	if grid == null or not has_meta(&"full"):
		return 0.0
	return float(grid.count) / float(get_meta(&"full") as int)


## "Adrift: frigate, 48 % left"; "" while it hangs in the yard or is not made yet.
func marker_text() -> String:
	if moored or grid == null:
		return ""
	var cls := ShipClasses.get_def(spec["class"] as String)
	return "Adrift: %s, %d %% left" % [cls.display_name.to_lower(), roundi(share() * 100.0)]


func hold_share() -> float:
	return clampf(_held / HOLD_S, 0.0, 1.0)


func _build(rec: Dictionary) -> void:
	if rec.is_empty() or grid != null:
		return
	set_meta(&"full", (rec["design"] as VoxelGrid).count)
	faction = Fleet.kit_of(spec["faction"] as String, 0)
	var g := (rec["grid"] as VoxelGrid).copy()
	setup(g, rec["voxel_size"] as float, false, false, null, rec.get("built") as HullBuild)
	if moored:   # spawned with its tail at the berth: half its length further out
		var box := ShieldSystem._grid_bounds(g).size
		position += -transform.basis.z * box.z * voxel_size * 0.5
		reset_physics_interpolation()


func _needs_tick() -> bool:
	return true


func _physics_process(delta: float) -> void:
	super._physics_process(delta)
	if grid == null:
		var rec := HullMarket.captured(spec, false)
		if not rec.is_empty() and ShipPrep.meshed(rec):   # a few meshes a frame
			_build(rec)
	if moored or main == null or main.state == null:
		return
	if main.state.world_time >= until:
		queue_free()
		return
	global_position += drift * delta
	if grid == null:
		return
	var holding := Input.is_action_pressed("station_menu") and _keys_free() and claim_refusal(main) == "" and nearest(main) == self
	if not holding:
		_held = 0.0
		_key_used = _key_used and Input.is_action_pressed("station_menu")
		return
	if _key_used:
		return
	_held += delta
	if _held >= HOLD_S:
		_held = 0.0
		_key_used = true
		var r := Commands.of(main).submit("local", "claim_hull", {}, "ui")
		if not r.ok:
			main.events.notify.emit(r.reason, WorldEvents.Level.WARN, "")


## The keys belong to the flight: no dialog, no build mode, not docked (there the key opens the station).
func _keys_free() -> bool:
	return main.docked_at == "" and not UiModal.is_open() and not (main.build != null and main.build.active) and not StartScreen.title_open


## The hull adrift nearest to his ship in this system, null when there is none.
static func nearest(m: Main) -> AdriftHull:
	if m.system == null or not is_instance_valid(m.player):
		return null
	var best: AdriftHull = null
	var at := m.player.centre_world()
	for n: Node in m.get_tree().get_nodes_in_group(GROUP):
		var h := n as AdriftHull
		if h == null or h.moored or h.grid == null or h.is_queued_for_deletion() or not m.system.is_ancestor_of(h):
			continue
		if best == null or h.com_world().distance_to(at) < best.com_world().distance_to(at):
			best = h
	return best


## Why the nearest hull cannot be claimed now, "" when it can.
static func claim_refusal(m: Main) -> String:
	var why := ShipCommands.refusal(m)
	if why != "":
		return why
	var h := nearest(m)
	if h == null:
		return "There is no hull adrift here."
	if m.docked_at != "":
		return "Undock and fly to the hull."
	if not m.player.alive or m.player.is_escape:
		return "You need your ship for that."
	if h.com_world().distance_to(m.player.centre_world()) > CLAIM_M:
		return "Fly within %d m of the hull." % roundi(CLAIM_M)
	if (m.player.linear_velocity - h.drift).length() >= CLAIM_SPEED:
		return "Slow down to under %d m/s beside the hull." % roundi(CLAIM_SPEED)
	return ""


## Takes the hull: towed home onto his list of ships for the fee (`Hangar.claim`). "" when done.
static func claim(m: Main) -> String:
	var why := claim_refusal(m)
	if why != "":
		return why
	var h := nearest(m)
	var st := m.state
	var entry := HullMarket.captured_entry(st, h.spec)
	why = Hangar.claim(st, entry["snap"] as Dictionary, entry["name"] as String, st.current_system, entry["style"] as int, entry["debt"] as Dictionary)
	if why != "":
		return why
	var added := st.hangar[-1]
	m.events.notify.emit("%s claimed. It is towed home." % (added["name"] as String), WorldEvents.Level.INFO, "")
	h.remove_from_group(GROUP)
	h.queue_free()
	return ""


static func install(cmds: Commands, m: Main) -> void:
	cmds.register("claim_hull", {"level": "L1", "args": {},
		"summary": "Claim the hull adrift by your ship (within 60 m, under 5 m/s): it is towed home to your list of ships for a fee."},
		func(seat: PlayerSession, _args: Dictionary) -> CmdResult:
			if not CoreCommands.is_captain(m, seat):
				return CmdResult.fail("not_allowed", "Only the owner does that.")
			var why := claim_refusal(m)
			return CmdResult.fail("refused", why) if why != "" else null,
		func(_seat: PlayerSession, _args: Dictionary) -> CmdResult:
			var before := m.state.credits
			var why := claim(m)
			return CmdResult.fail("refused", why) if why != "" else CmdResult.success({"credits": m.state.credits - before, "balance": m.state.credits}))
