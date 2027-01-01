class_name Main
extends Node3D
## Builds the whole Draft 1 world in code: environment, asteroids, player, pirate, HUD, effects, sound.

const PLAYER_START := Vector3(0, 0, 60)
## Where the ship of a new campaign starts: the big rock stands in the crosshair about 125 m ahead, well inside the
## laser's reach, and the home station is still a few metres beyond docking, so what he mines stays aboard.
const FIRST_START := Vector3(0, 0, -5)
## The title shows the view of a camera that has not moved yet: ahead of the ship, else it stands inside the hull.
const TITLE_VIEW := Vector3(0, 0, -20)
## Seed of the galaxy of a new game; the home layout of this build is the one every test knows.
const DEFAULT_SEED := 1
const BIG_POS := Vector3(0, 0, -150)
const BIG_RADIUS := 20
## [position, radius, seed]
const MEDIUM := [
	[Vector3(-140, 30, -60), 11, 101],
	[Vector3(110, 15, -300), 12, 102],
	[Vector3(-90, -20, -260), 9, 103],
	[Vector3(200, -30, -120), 13, 104],
]
## Station placement: to the right of the start view, about 120 m away, ring tilted towards the start.
const STATION_POS := Vector3(55, 14, -45)
const STATION_TILT_DEG := Vector3(40, -35, 0)
const SPAWN_TRIES := 24
const SPAWN_CONE_DEG := 50.0
const SPAWN_ROCK_MARGIN := 15.0
const WARN_TEXT := "Pirate signal detected"
const ESCAPED_TEXT := "Pirate escaped"
const WAVE_TEXT := "Pirates are attacking the station"
const RAID_HINT := "Raid incoming: turrets defend the station. Build more turrets in build mode ({build_toggle})."
const LOST_TEXT := "Station destroyed"
## Kept for the scripted autoplay: derived from the raid director (CALM, WARNING, WAVE).
enum PiratePhase { WAITING, WARNING, SPAWNED }
## Autoplay does not wait for the quiet time: first raid warning and its lead time in seconds.
const AUTOPLAY_RAID_FIRST := 3.0
const AUTOPLAY_RAID_WARN := 5.0
const SMALL_COUNT := 8
const SMALL_AREA := 250.0
const DEBRIS_CAP := 80
const BEAM_POOL := 6
const BREAK_SOUNDS_PER_TICK := 2
const BREAK_BURSTS_PER_TICK := 8
const COL_MINING := Color(0.4, 2.0, 2.6, 0.8)
const COL_COMBAT := Color(3.0, 1.0, 0.25, 0.85)
const COL_PIRATE := Color(3.0, 0.2, 0.2, 0.85)
const COL_TURRET := Color(0.5, 2.6, 1.4, 0.85)
const COL_TURRET_CORE := Color(1.6, 3.0, 2.2, 0.7)
## Turret beams: about half the width of the combat laser (0.22), muzzle flash length in metres.
const TURRET_BEAM_WIDTH := 0.11
const TURRET_MUZZLE_LEN := 1.6
const TURRET_BEAM_POOL_MAX := 24

## Set by the save package before it reloads the scene; `_ready` consumes it (null = new game).
static var boot_state: GameState = null

# --- inspector (docs/plan-day-inspector.md) ---
## True while Main runs as the World host of the inspector: no start screen, no player input, nothing is saved.
static var observer := false
## Where an observer parks the player's ship: 25 km out, far beyond every AI scan radius.
const PARK_POS := Vector3(0, 25000, 0)
# --- end inspector ---

var player: Ship
## The raider the HUD follows (nearest to the player); null until a wave has spawned.
var pirate: Ship
var ai: PirateAI
var raid: RaidDirector
var turrets: TurretSystem
var ctrl: PlayerController
var cam: ShipCamera
var hud: Hud
var station: Station
## His stations in other systems; `station` is always the one at home.
var outposts: Outposts
var station_panel: StationPanel
## Flying ore, the sum at the crosshair and the unload note, for the player's ship only (docs/plan-mining-feedback.md).
var mining: MiningFeedback
var build: BuildMode
var build_panel: BuildPanel
var fx: Fx
var sfx: Sfx
var soundscape: Soundscape
var music: Music
## Combat 2 (docs/plan-combat-2.md): beams, typed hits, pooled projectiles and missiles; its looks and sound.
var combat: Combat
var combat_fx: CombatFx
## Auto weapons of the player's own ship (created when it carries M/L weapons), and the pool keys of their beams.
var player_turrets: TurretSystem
var _pt_core_key := RefCounted.new()
var _pt_muzzle_key := RefCounted.new()
var _npc_turret_keys: Dictionary[int, Array] = {}   # instance id of an NPC's TurretSystem -> [core pool key, muzzle pool key]
var _beam_drawn: Dictionary[int, bool] = {}   # pools drawn in this frame, by the keys of `_beams`
var big_asteroid: VoxelBody
var light_rig: LightRig
## The sun and the environment of `light_rig`.
var sun: DirectionalLight3D
var space_env: Environment
var autoplay_dir := ""
var pirate_phase: int = PiratePhase.WAITING
var pirate_spawn_pos := Vector3.ZERO
var play_time := 0.0
## World 1: all persistent state, the event bus and the systems around the home system.
var state: GameState
var events: WorldEvents
## Root of the current system (home: the old "World" node).
var system: SystemSpace
var home_root: Node3D
var jump: JumpController
var traffic: Traffic
var home_keeper: HomeKeeper
## Prices from around him and his home, every ten minutes (src/trade/market_report.gd).
var market_report: MarketReport
## Builds ships and station sections from the home storage (src/station/yard_jobs.gd).
var yard: YardJobs
## His captains' ships in this system.
var crew: CaptainLive
## His great works: rules, sites and their welding (src/world/great_works.gd).
var works: GreatWorks
## The factions' building sites (src/world/faction_sites.gd).
var sites: FactionSites
## What stands in space of the signals and relics (src/world/signal_sites.gd).
var signals: SignalSites
var save: SaveGame
var missions: MissionBoard
var escape: Escape
## Faction simulation (docs/plan-faction-sim.md): the director ticks `state.sim`, `live` resolves its fights in the
## current system. S0 stubs, F3 and F4 fill them.
var director: WorldDirector
var live: LiveBattle
## Raids on faction stations: the one that runs, its patrols and the panel before (docs/plan-sandbox-7-plunder.md).
var station_raid: StationRaid
var galaxy_map: GalaxyMap
## The system map of the current system (M) and its shared snapshot with the minimap (docs/plan-map.md).
var system_map: SystemMap
var scan := SystemScan.new()
## The player's navigation target (picked on the system map). Local UI state: not a Command, not saved.
var nav := NavTarget.new()
var station_menu: StationMenu
## "Opportunities": what pays near him (docs/plan-sandbox-10-leads.md).
var leads_page: LeadsPage
var notifications: Notifications
var mission_log: MissionLog
## Records and long goals (`Chronicle`); null in an autoplay run and for an observer.
var chronicle: Chronicle
var raid_report_panel: RaidReportPanel
## Creative mode's spawn menu (docs/plan-creative.md); both null in a campaign.
var spawner: Spawner
var spawn_menu: SpawnMenu
## The last raid reports (P6); filled by `_build_raids`.
var raid_log: RaidLog
## Station id the player is docked at ("home" for his own station), "" when flying.
var docked_at := ""
## mp: set by `undock_local`; `_update_docking` keeps the player undocked until he has left the dock range.
var _dock_hold := false

# --- mp (docs/plan-mp-stage1.md) ---
## Stage-1 multiplayer nodes, created in this order at the end of _build_world_nodes (after the player exists, before
## Escape.restore). A slot whose script does not exist is skipped silently (later packages create the file).
## Slot name -> script path; Dictionary literals keep insertion order, which is the creation order.
const MP_NODES := {
	"Seats": "res://src/mp/seats.gd",                 # 1.2
	"NetIds": "res://src/mp/net_ids.gd",              # 1.3a
	"Commands": "res://src/mp/commands.gd",           # 1.3a
	"Autopilots": "res://src/mp/autopilots.gd",       # 1.5
	"Observer": "res://src/mp/observer.gd",           # 1.7
	"SeatPort": "res://src/mp/seat_port.gd",          # 1.8
	"SeatLog": "res://src/mp/seat_log.gd",            # 1.11
	"Wingmen": "res://src/mp/wingmen.gd",             # 1.9
	"SeatWatchdog": "res://src/mp/seat_watchdog.gd",  # 1.13
}
## The seat list; set by `_build_mp_nodes`.
var seats: Seats
# --- end mp ---

var _world: Node3D
var _debris: Node3D
var _debris_list: Array[VoxelBody] = []
var _beam_root: Node3D
## Beam pools: instance id of the owner -> Array[MeshInstance3D]. Never the owner itself as the key: freed objects that
## had the same address are equal as dictionary keys, and a `for` over the dictionary then runs forever.
var _beams: Dictionary[int, Array] = {}
var _mat_mining: Material
var _mat_combat: Material
var _mat_pirate: Material
var _mat_turret: Material
var _mat_turret_core: Material
var _rocks: Array = []  # [position, radius] of the static asteroids
var _tick := 0
var _break_sounds := 0
var _break_bursts := 0
var _last_sound := {}
var _prev_flash := 0.0
var _prev_cargo := 0.0
var _prev_pirate_flash := 0.0
var _spark_t: Dictionary[int, float] = {}  # instance id of a Ship -> seconds until the next spark burst
var _turret_spark_t := 0.0
var _station_lost_shown := false
var _lights: LightManager
var _feel: BuildFeel   # hologram, drones and sparks of the build mode (only with the look on)


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--autoplay="):
			autoplay_dir = a.substr("--autoplay=".length())
	Look.boot()
	Settings.boot(autoplay_dir == "")
	add_to_group(Look.GROUP)
	InputSetup.heads = HeadsPlayer.wanted()
	InputSetup.world = boot_state != null and boot_state.shared.has("v")
	InputSetup.install()
	if not observer:
		InspectorTime.reset()   # inspector
	state = boot_state if boot_state != null else GameState.new_game(DEFAULT_SEED)
	if boot_state == null and StartScreen.wanted() and autoplay_dir == "":
		FirstGrace.begin(state)   # the first launch: the game behind the title screen is the one he plays
	boot_state = null
	events = WorldEvents.new()
	events.name = "WorldEvents"
	add_child(events)
	if PerfProbe.has_arg():
		PerfProbe.active = true
		add_child(PerfProbe.new())
	if PerfProbe.live_wanted():
		# Sandbox track S2: live slots and the census. A reload keeps the statistics (the probe is static).
		if not PerfProbe.live:
			PerfProbe.live_start()
		add_child(SandboxCensus.new())
	_build_environment()
	fx = Fx.new()
	add_child(fx)
	sfx = Sfx.new()
	add_child(sfx)
	soundscape = Soundscape.new()
	soundscape.setup(sfx)
	add_child(soundscape)
	music = Music.new()
	music.setup(self)
	add_child(music)
	combat = Combat.new()
	combat.name = "Combat"
	add_child(combat)
	combat_fx = CombatFx.new()
	combat_fx.name = "CombatFx"
	add_child(combat_fx)
	combat_fx.setup(combat)
	system = SystemSpace.new()
	system.name = "World"
	system.main = self
	_world = system
	home_root = system
	add_child(_world)
	_debris = Node3D.new()
	_debris.name = "Debris"
	add_child(_debris)
	_beam_root = Node3D.new()
	_beam_root.name = "Beams"
	add_child(_beam_root)
	_lights = LightManager.new()
	_lights.name = "LightManager"
	add_child(_lights)
	_mat_mining = Fx.beam_material(COL_MINING)
	_mat_combat = Fx.beam_material(COL_COMBAT)
	_mat_pirate = Fx.beam_material(COL_PIRATE)
	_mat_turret = Fx.beam_material(COL_TURRET)
	_mat_turret_core = Fx.beam_material(COL_TURRET_CORE)

	VoxelBody.debris_parent = _debris
	VoxelBody.fx_hook = _on_voxel_destroyed
	VoxelBody.piece_hook = _on_piece

	save = SaveGame.new()
	save.name = "SaveGame"
	add_child(save)
	_build_asteroids()
	_build_ships()
	_build_station()
	_build_outposts()
	_build_hud()
	_build_raids()
	_build_build_mode()
	_attach_feel()
	_build_world_nodes()
	_build_home_gates()
	_wire_sounds()
	SharedWorld.attach(self)   # the lasting world; nothing in a campaign
	if state.creative and state.play_time <= 0.0:
		events.notify.emit("Creative: everything is unlocked and free. %s builds, %s spawns or changes your ship, %s calls a raid."
				% [_key_name("build_toggle"), _key_name("spawn_menu"), _key_name("pause")], WorldEvents.Level.INFO, "")
	if state.current_system != state.galaxy.home_id:
		_boot_away()
	if escape != null:
		escape.restore(state.escape)
	if autoplay_dir != "":
		var ap := Autoplay.new()
		ap.main = self
		ap.out_dir = autoplay_dir
		add_child(ap)
	elif observer:
		_enter_observer()   # inspector
	elif StartScreen.wanted():
		add_child(StartScreen.new())
	else:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _exit_tree() -> void:
	_reset_statics()


# --- inspector (docs/plan-day-inspector.md) ---

## Observer mode: the player's ship (whatever `player` is) is parked out of the way and inert, the player's input,
## camera and HUD are off, and the inspector shell and camera take over. Simulation, traffic and raids run as in play.
func _enter_observer() -> void:
	_park_player()
	# `SaveGame._apply_boot` runs deferred and puts a saved ship back at its saved place: park once more after it.
	_park_player.call_deferred()
	ctrl.process_mode = Node.PROCESS_MODE_DISABLED
	cam.current = false
	var layer := hud.get_parent() as CanvasLayer
	if layer != null:
		layer.visible = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	InspectorBoot.attach(self, InspectorPages.HOST_WORLD)


## The inspector looks at this running game (`InspectorBoot.watch`) or stopped doing so: only the view changes.
func set_watched(on: bool) -> void:
	cam.current = not on
	(hud.get_parent() as CanvasLayer).visible = not on


func _park_player() -> void:
	if not is_instance_valid(player):
		return
	player.freeze = true
	player.visible = false
	player.collision_layer = 0
	player.collision_mask = 0
	player.global_position = PARK_POS
	player.reset_physics_interpolation()
# --- end inspector ---


func _reset_statics() -> void:
	UiModal.reset()
	UiModal.ctrl = null
	InspectorBoot.watching = false
	VoxelBody.fx_hook = Callable()
	VoxelBody.piece_hook = Callable()
	VoxelBody.debris_parent = null
	Teams.reset()
	HullBuild.clear()
	HullSkin.clear()


# --- environment -----------------------------------------------------------

func _build_environment() -> void:
	light_rig = LightRig.new(350.0)
	light_rig.name = "LightRig"
	light_rig.world = self
	add_child(light_rig)
	sun = light_rig.sun
	space_env = light_rig.env


## The look was switched (`Look.set_level`): the environment, the build feel and every body in the world follow.
func look_changed() -> void:
	light_rig.apply()
	_attach_feel()
	for n: Node in find_children("*", "VoxelBody", true, false):
		(n as VoxelBody).look_changed()


func _attach_feel() -> void:
	if _feel != null:
		_feel.queue_free()
		_feel = null
	if Look.on():
		_feel = BuildFeel.new()
		_feel.name = "BuildFeel"
		add_child(_feel)
		_feel.setup(self)


# --- world -----------------------------------------------------------------

func _add_asteroid(pos: Vector3, radius: int, seed_value: int, trimesh: bool) -> VoxelBody:
	var a := VoxelBody.new()
	_world.add_child(a)
	a.global_position = pos
	a.setup(AsteroidGen.make(radius, seed_value), 1.0, trimesh)
	a.reset_physics_interpolation()
	system.rocks.append(a)
	return a


func _build_asteroids() -> void:
	big_asteroid = _add_asteroid(BIG_POS, BIG_RADIUS, 7, true)
	_rocks.append([BIG_POS, float(BIG_RADIUS)])
	var taken: Array = [[PLAYER_START, 40.0], [BIG_POS, float(BIG_RADIUS) + 20.0], [STATION_POS, 30.0]]
	for m: Array in MEDIUM:
		_add_asteroid(m[0] as Vector3, m[1] as int, m[2] as int, true)
		_rocks.append([m[0], float(m[1] as int)])
		taken.append([m[0], float(m[1] as int) + 20.0])
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	var placed := 0
	var tries := 0
	while placed < SMALL_COUNT and tries < 500:
		tries += 1
		var r := rng.randi_range(4, 6)
		var p := Vector3(rng.randf_range(-1, 1), rng.randf_range(-0.4, 0.4), rng.randf_range(-1, 1)) * SMALL_AREA
		p.z -= 100.0
		var ok := true
		for t: Array in taken:
			if p.distance_to(t[0] as Vector3) < (t[1] as float) + float(r) + 8.0:
				ok = false
				break
		if not ok:
			continue
		var a := _add_asteroid(p, r, 200 + placed, false)
		a.linear_velocity = Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)) * 0.6
		a.angular_velocity = Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)) * 0.15
		taken.append([p, float(r)])
		placed += 1


func _spawn_ship(bp: Dictionary, team: int, xf: Transform3D) -> Ship:
	var s := Ship.new()
	s.setup_ship(bp, team)   # before the tree: Jolt builds the compound shape once on entry (see Fleet.spawn)
	_world.add_child(s)
	s.global_transform = xf
	s.reset_physics_interpolation()
	_dress(s)
	return s


## Like `_spawn_ship`, but under the current system node (`system`): away from home `_world` is the detached home.
func spawn_ship_here(bp: Dictionary, team: int, xf: Transform3D) -> Ship:
	var s := Ship.new()
	s.setup_ship(bp, team)   # before the tree: Jolt builds the compound shape once on entry (see Fleet.spawn)
	system.add_child(s)
	s.global_transform = xf
	s.reset_physics_interpolation()
	_dress(s)
	return s


## Makes `s` the player's ship and rebinds every holder of the player (idempotent): controller, camera, HUD, panels,
## map, station menu, build mode, save, raid and ambush AIs, live-battle pilots; the old ship's turrets go.
func set_player(s: Ship) -> void:
	if s == null:
		return
	player = s
	if seats != null:
		seats.player_rebound(s)   # mp
	if player_turrets != null and is_instance_valid(player_turrets):
		if player_turrets.get_parent() != null:
			player_turrets.get_parent().remove_child(player_turrets)
		player_turrets.queue_free()
	player_turrets = null
	ctrl.ship = s
	ctrl.aim = s.global_basis if s.is_inside_tree() else s.basis
	ctrl.free_look = Vector2.ZERO
	cam.ship = s
	hud.ship = s
	station_panel.ship = s
	if mining != null:
		mining.set_ship(s)
	if station_menu != null:
		station_menu.ship = s
	if galaxy_map != null:
		galaxy_map.player = s
	if build != null and not build.active:
		build.setup(build.station, s)
	if save != null:
		save._bind()
	if raid != null:
		raid.player = s
		for e: Dictionary in raid._entries:
			_rebind_ai(e.get("ai"), s)
		for e: Dictionary in raid._attack_entries:
			_rebind_ai(e.get("ai"), s)
	for sp: Node in [system, home_root]:
		if sp is SystemSpace:
			for a: Variant in (sp as SystemSpace)._ais:
				_rebind_ai(a, s)
	if live != null:
		for u: Dictionary in live._units:
			var pl: Variant = u.get("pilot")
			if pl != null and is_instance_valid(pl):
				(pl as NpcPilot).player = s
	_connect_once(s.died, _on_ship_died.bind(s))
	_connect_once(s.mode_switch_started, _on_mode_switch.bind(s))
	_connect_once(s.disabled, _on_player_disabled.bind(s))
	_prev_cargo = s.cargo_used()
	BuildMode.apply_style(s, state, "ship")
	track_lights(s)


static func _rebind_ai(a: Variant, s: Ship) -> void:
	if a != null and is_instance_valid(a):
		(a as PirateAI).player = s


static func _connect_once(sig: Signal, c: Callable) -> void:
	if not sig.is_connected(c):
		sig.connect(c)


func _on_player_disabled(reason: String, s: Ship) -> void:
	if escape != null:
		escape.on_disabled(reason, s)


## Meshes on the hull: mounts, props and the light clusters of `body` (a ship, the station or a piece).
func _dress(body: VoxelBody) -> void:
	MountSystem.attach(body)
	PropRenderer.attach(body)
	Combat.dress(body)
	if _lights != null:
		_lights.track(body)


func _build_ships() -> void:
	var ship_bp := save.restore_ship(state)
	if ship_bp.is_empty():
		ship_bp = Blueprints.player()
	# A new campaign carries the FirstGrace mark; a loaded one is put where it was saved right after.
	var at := FIRST_START if state.counters.has(FirstGrace.KEY) else PLAYER_START
	player = _spawn_ship(ship_bp, 0, Transform3D(Basis.IDENTITY, at))
	ctrl = PlayerController.new()
	cam = ShipCamera.new()
	add_child(ctrl)
	add_child(cam)
	ctrl.ship = player
	ctrl.cam = cam
	ctrl.nav = nav
	cam.ship = player
	cam.ctrl = ctrl
	cam.near = 0.1
	cam.far = 16000.0
	cam.current = true
	if at == FIRST_START:
		cam.position = TITLE_VIEW
		cam.rotation.y = -0.32   # the whole station beside the menu
	fx.make_dust(cam)

	player.died.connect(_on_ship_died.bind(player))
	player.mode_switch_started.connect(_on_mode_switch.bind(player))
	_prev_cargo = player.cargo_used()


func _build_hud() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 10
	add_child(layer)
	hud = Hud.new()
	hud.ship = player
	hud.cam = cam
	hud.ctrl = ctrl
	hud.station = station
	hud.autoplay = autoplay_dir != ""
	hud.combat = combat
	layer.add_child(hud)
	station_panel = StationPanel.new()
	station_panel.station = station
	station_panel.ship = player
	station_panel.hud = hud
	station_panel.state = state
	station_panel.away_eta = func() -> float:
		return raid.time_left if raid != null and raid.away and raid.phase == RaidDirector.Phase.WARNING else -1.0
	layer.add_child(station_panel)
	mining = MiningFeedback.new()
	mining.name = "MiningFeedback"
	add_child(mining)
	mining.setup(hud, sfx, events, station_panel)
	mining.set_ship(player)
	# Mined ore sounds when its chunk arrives: keep `_update_events` from sounding it at the hit as well.
	mining.stored.connect(func() -> void: _prev_cargo += 1.0)


# --- world 1 nodes -------------------------------------------------------------

## The systems of World 1 around the home system. Stubs until their packages land (docs/plan-world-1.md).
func _build_world_nodes() -> void:
	jump = JumpController.new()
	jump.name = "JumpController"
	jump.main = self
	add_child(jump)
	build.jump = jump
	traffic = Traffic.new()
	traffic.name = "Traffic"
	add_child(traffic)
	home_keeper = HomeKeeper.new()
	home_keeper.name = "HomeKeeper"
	home_keeper.raid_log = raid_log
	add_child(home_keeper)
	yard = YardJobs.new()
	yard.name = "Yard"
	add_child(yard)
	yard.setup(self)
	crew = CaptainLive.new()
	crew.name = "Crew"
	add_child(crew)
	crew.setup(self)
	works = GreatWorks.new()
	works.name = "Works"
	add_child(works)
	works.setup(self)
	sites = FactionSites.new()
	sites.name = "Sites"
	add_child(sites)
	sites.setup(self)
	signals = SignalSites.new()
	signals.name = "SignalSites"
	add_child(signals)
	signals.setup(self)
	missions = MissionBoard.new()
	missions.name = "MissionBoard"
	add_child(missions)
	if autoplay_dir == "" and not observer:
		add_child(WarlordWatch.new(self))
	live = LiveBattle.new()
	live.name = "LiveBattle"
	live.main = self
	add_child(live)
	director = WorldDirector.new()
	director.name = "WorldDirector"
	director.main = self
	director.sim = state.sim
	add_child(director)
	# The simulation runs in the real game only; autoplay and `sim_enabled = false` keep today's two-team world.
	if Tuning.g().sim_enabled and autoplay_dir == "":
		director.enabled = true
		director.install_teams()
	# Faction heads (docs/plan-heads.md): off by default, only with the simulation and never in the observer.
	var with_heads := director.enabled and not observer and HeadsPlayer.wanted()
	# The base shuttle exists in the real game only (autoplay keeps today's death path).
	if Tuning.g().escape_enabled and autoplay_dir == "":
		escape = Escape.new()
		escape.name = "Escape"
		escape.main = self
		add_child(escape)
		hud.escape = escape
		player.ejects = true
		_connect_once(player.disabled, _on_player_disabled.bind(player))
	var layer := hud.get_parent()
	galaxy_map = GalaxyMap.new()
	system_map = SystemMap.new()
	system_map.main = self
	station_menu = StationMenu.new()
	leads_page = LeadsPage.new()
	leads_page.main = self
	notifications = Notifications.new()
	mission_log = MissionLog.new()
	raid_report_panel = RaidReportPanel.new()
	raid_report_panel.main = self
	# Draw order: toasts and the log sit under the modal screens (map, station menu), never over them.
	for c: Control in [notifications, mission_log, raid_report_panel, system_map, galaxy_map, station_menu, leads_page]:
		c.mouse_filter = Control.MOUSE_FILTER_IGNORE
		layer.add_child(c)
	if with_heads:
		var heads_player := HeadsPlayer.new()
		heads_player.name = "HeadsPlayer"
		heads_player.main = self
		add_child(heads_player)
	mission_log.beside = station_panel
	if autoplay_dir == "" and not observer:
		chronicle = Chronicle.new()
		chronicle.name = "Chronicle"
		chronicle.main = self
		add_child(chronicle)
		var radio := LoreRadio.new()
		radio.name = "LoreRadio"
		radio.main = self
		add_child(radio)
	hud.station_panel = station_panel
	hud.mission_log = mission_log
	hud.map_warnings = Hud.MapWarnings.new()
	hud.map_warnings.hud = hud
	layer.add_child(hud.map_warnings)
	if state.creative:
		spawner = Spawner.new()
		spawner.name = "Spawner"
		spawner.main = self
		add_child(spawner)
		spawn_menu = SpawnMenu.new()
		spawn_menu.spawner = spawner
		layer.add_child(spawn_menu)
	notifications.bind(events)
	notifications.beside = build_panel
	UiModal.ctrl = ctrl
	_build_mp_nodes()
	station_raid = StationRaid.new()
	station_raid.name = "StationRaid"
	add_child(station_raid)
	station_raid.setup(self)
	var cmds := Commands.of(self)
	if cmds != null:
		StationRaid.install(cmds, self)


# --- mp (docs/plan-mp-stage1.md) ---

## Creates the slots of `MP_NODES` whose script exists; `setup(self)` runs once per node, after `add_child`.
## Autoplay gets Seats, NetIds and Commands only. Nodes that act (Autopilots, SeatPort, ...) stay idle in observer mode.
func _build_mp_nodes() -> void:
	for slot: String in MP_NODES:
		if autoplay_dir != "" and slot not in ["Seats", "NetIds", "Commands"]:
			continue
		var path := MP_NODES[slot] as String
		if not ResourceLoader.exists(path):
			continue
		var n := (load(path) as GDScript).new() as Node
		n.name = slot
		add_child(n)
		n.call("setup", self)
		if slot == "Seats":
			seats = n as Seats


func mp_node(slot: String) -> Node:
	return get_node_or_null(slot)


func local_seat() -> PlayerSession:
	return seats.local_seat()


## Physics ticks of this world so far; the stamp of `CmdResult.host_tick` (MP4: game time, not wall time).
func host_tick() -> int:
	return _tick
# --- end mp ---


func is_home() -> bool:
	return state.current_system == state.galaxy.home_id


## The home system's gates, far out at the edge: the rest of the home layout stays as it was.
func _build_home_gates() -> void:
	var gal := state.galaxy
	var d := SystemContent.describe(gal.get_system(gal.home_id), gal)
	system.plan_build(d)
	while not system.step(INF, true):
		pass


## Boot into a system other than home (from a save): built at once behind the start overlay, home detached.
func _boot_away() -> void:
	var gal := state.galaxy
	var d := SystemContent.describe(gal.get_system(state.current_system), gal)
	var space := SystemSpace.new()
	space.name = "System%d" % state.current_system
	space.main = self
	space.plan_build(d)
	player.reparent(self, true)
	detach_home()
	add_child(space)
	system = space
	while not space.step(INF, true):
		pass
	player.reparent(space, true)
	player.global_transform = Transform3D(d.arrival_basis, d.arrival)
	player.reset_physics_interpolation()
	track_lights(player)
	space.apply_environment(space_env, sun)
	outposts.enter(state.current_system, space)


## Takes the home system out of the tree (kept whole in memory): station, turrets and rocks stop
## simulating, the factory is carried on by `HomeKeeper`, the raid director stops its clock for now.
func detach_home() -> void:
	for b: Node in home_root.find_children("*", "VoxelBody", true, false):
		(b as VoxelBody).flush_meshing()
	remove_child(home_root)
	home_keeper.leave(home_root, station, raid)
	# P5's director has its own away mode (`away`, set by `HomeKeeper.leave`) and must keep its clock; without it
	# (stub keeper) the clock stops with the home.
	if raid.get("away") != true:
		raid.process_mode = Node.PROCESS_MODE_DISABLED
	# The turret node stops processing with the home: beams it was drawing would loop sounds and sparks for ever.
	if turrets != null and is_instance_valid(turrets):
		turrets.beams.clear()
	hud.station = null
	station_panel.station = null
	docked_at = ""
	if seats != null:
		seats.set_docked("local", "")
	# Raiders of a running wave stay behind with the home system: nothing may point at them.
	pirate = null
	ai = null
	hud.pirate = null
	pirate_phase = PiratePhase.WAITING


func attach_home() -> void:
	add_child(home_root)
	move_child(home_root, 0)
	home_keeper.arrive()
	raid.process_mode = Node.PROCESS_MODE_INHERIT
	hud.station = station
	station_panel.station = station
	# Leaving the tree made the light manager forget these bodies: hand them back.
	for b: Node in home_root.find_children("*", "VoxelBody", true, false):
		track_lights(b as VoxelBody)


## Frees what belonged to the system just left: debris, beam pools.
func clear_transients() -> void:
	for c in _debris.get_children():
		c.queue_free()
	_debris_list.clear()
	_prune_beam_pools()
	HullBuild.clear()
	HullSkin.clear()


## Sun, sky, fog and ambient of the home system.
func apply_home_environment() -> void:
	light_rig.show_home()


## Light tracking for bodies the world adds (stations, gates, ships).
func track_lights(body: VoxelBody) -> void:
	if _lights != null:
		_lights.track(body)


## Spring beyond the hard bound: pushes `pos` back towards the centre, `bound_push_accel x mass x
## (d - bound) / 100`, at most four times `bound_push_accel x mass`.
static func bound_force(pos: Vector3, mass: float) -> Vector3:
	var t := Tuning.g()
	var d := pos.length()
	if d <= t.system_hard_bound:
		return Vector3.ZERO
	var accel := minf(t.bound_push_accel * (d - t.system_hard_bound) / 100.0, t.bound_push_accel * 4.0)
	return -pos / d * accel * mass


func _update_bounds() -> void:
	if not is_instance_valid(player) or not player.alive or not player.is_inside_tree() or player.freeze:
		return
	# The "Leaving system" text is the HUD's own line (Hud.bound_text); a second centre message doubled it.
	var f := bound_force(player.global_position, player.mass)
	if f != Vector3.ZERO:
		player.apply_central_force(f)
		player.step_force += f


func npc_station_by_id(id: String) -> NpcStation:
	for st in system.npc_stations():
		if st.station_id == id:
			return st
	return null


## His own station with this id: the home station or an outpost, else null.
func own_station(id: String) -> Station:
	if id == "home":
		return station
	return outposts.body(id) if outposts != null else null


## The body a dock id names: "home", an outpost or a station of others in this system; null when there is none.
## An own station is returned even while its system is not in the tree.
func dock_body(id: String) -> VoxelBody:
	var own := own_station(id)
	return own if own != null else npc_station_by_id(id)


## The gate of this system on the route to `state.route_target`, null when there is no route or gate.
func next_gate() -> Gate:
	if state.route_target < 0 or state.route_target == state.current_system:
		return null
	var path := state.galaxy.route(state.current_system, state.route_target, state)
	if path.size() < 2:
		return null
	if system.own_gate_to(path[1]) != null:
		return system.own_gate_to(path[1])   # his own gate is never closed and no farther than a lane
	for l in state.galaxy.links_of(state.current_system):
		if state.galaxy.other_end(l, state.current_system) == path[1] and state.galaxy.lane_open(l, state):
			var gid := Galaxy.gate_id(l["id"] as int, state.current_system)
			for g in system.gates():
				if g.gate_id == gid:
					return g
	return null


## Emits docked / undocked when the player's docking place changes ("home", an outpost or an NPC station id).
func _update_docking() -> void:
	var now := ""
	if is_instance_valid(player) and player.alive and player.is_inside_tree():
		if is_instance_valid(station) and station.is_inside_tree() and station.is_docked(player):
			now = "home"
		elif outposts.here() != null and outposts.here().is_docked(player):
			now = outposts.id_of(outposts.here())
		else:
			for st in system.npc_stations():
				if st.is_docked(player):
					now = st.station_id
					break
	# mp: after an explicit `undock` the dock stays off until the ship has left the range once.
	if _dock_hold:
		if now == "":
			_dock_hold = false
		else:
			now = ""
	# Docked means safe: no ram damage from drifting against the hull while the menu is open.
	if is_instance_valid(player):
		# Only while slow: a fast pass through the dock radius is still a collision.
		player.ram_immune = now != "" and player.linear_velocity.length() < RAM_IMMUNE_SPEED
	_apply_local_dock(now)


## Sets the player's docking place and tells everyone who cares (local seat, ship settle, events).
func _apply_local_dock(now: String) -> void:
	if now == docked_at:
		return
	var old := docked_at
	docked_at = now
	if seats != null:
		seats.set_docked("local", now)   # mp: the local seat mirrors docked_at
	if now != "":
		settle_at_dock(dock_body(now))
	if old != "":
		events.undocked.emit(old)
	if now != "":
		events.docked.emit(now)


## The `dock` command for the player's ship: the path proximity docking takes (mp, docs/plan-mp-stage1.md 3.3).
func dock_local(station_id: String) -> void:
	_dock_hold = false
	_apply_local_dock(station_id)


## The `undock` command for the player's ship: leaves the dock and stays out until the ship has flown out of range.
func undock_local() -> void:
	_dock_hold = true
	_apply_local_dock("")


## Docked ships below this speed (m/s) take no ram damage from the dock hull.
const RAM_IMMUNE_SPEED := 12.0
## Margin (m) kept between the docked ship and the station hull.
const DOCK_CLEARANCE := 4.0


## True while a cell of `body` lies within `radius` metres of `pos`.
static func hull_near(body: VoxelBody, pos: Vector3, radius: float) -> bool:
	if body == null or body.grid == null:
		return false
	var r := radius / body.voxel_size
	return HullIndex.of(body).near(body.grid, body.world_to_cell(pos), r * r)


## Distance from the middle of `body` along `dir` beyond which a ship reaching `need` metres never touches the hull:
## outside every part of it, not merely in the next gap.
static func clear_beyond(body: VoxelBody, dir: Vector3, need: float) -> float:
	var vs := body.voxel_size
	var o := (body.to_local(body.com_world()) - body.origin_offset) / vs - Vector3(0.5, 0.5, 0.5)
	# two cells more: `hull_near` measures from the cell a point is in, not from the point
	return HullIndex.of(body).last_touch(o, (body.global_basis.inverse() * dir).normalized(), need / vs + 2.0) * vs


static func is_landmark(body: VoxelBody) -> bool:
	var npc := body as NpcStation
	return npc != null and (npc.entry.get("landmark", false) as bool)


## Where the middle of `s` belongs when it docks at `body`: where it is, or clear of the hull.
static func dock_spot(body: VoxelBody, s: Ship) -> Vector3:
	var need := s.built_m * 0.5 + DOCK_CLEARANCE
	var mid := s.centre_world()
	if not hull_near(body, mid, need):
		return mid
	var c := body.com_world()
	var dir := mid - c
	dir = dir.normalized() if dir.length_squared() > 1e-4 else Vector3.BACK
	var limit := maxf(400.0, Station.dock_extra(s) * 3.0)
	if body is NpcStation:
		limit = (body as NpcStation).dock_range(s) * 1.5
	if is_landmark(body):
		# Out past the whole hull, on the ship's own side or before the berth's mouth: the mouth unless it is more
		# than twice as far to go.
		var bay := body.global_basis * LandmarkComposer.BAY
		var own := c + dir * minf(clear_beyond(body, dir, need) + 2.0, limit)
		var mouth := c + bay * minf(clear_beyond(body, bay, need) + 2.0, limit)
		return mouth if mid.distance_to(mouth) <= 2.0 * mid.distance_to(own) else own
	var d := maxf(mid.distance_to(c), 1.0)
	var pos := mid
	while d < limit:
		d += 2.0
		pos = c + dir * d
		if not hull_near(body, pos, need):
			break
	return pos


## Docking never leaves the ship in the structure: when the hull is within the ship's size plus a margin,
## the ship is moved outward along the line from the station centre to the first clear point and stopped.
func settle_at_dock(body: VoxelBody, ship: Ship = null) -> void:
	var s: Ship = ship if ship != null else player   # mp: null = the player, every old call is unchanged
	if body == null or not is_instance_valid(s) or not body.is_inside_tree():
		return
	var mid := s.centre_world()
	var pos := dock_spot(body, s)
	if pos == mid:
		return
	s.global_position += pos - mid
	s.linear_velocity = Vector3.ZERO
	s.angular_velocity = Vector3.ZERO
	s.reset_physics_interpolation()


## Controls of docs/plan-world-1.md (map, station menu, missions, quick save).
func _world_input(event: InputEvent) -> bool:
	if event.is_action_pressed("inspector") and InputSetup.listed("inspector") and not observer and not UiModal.is_open() and not StartScreen.title_open:
		InspectorBoot.open_from_game(self)   # inspector
	elif event.is_action_pressed("galaxy_map") and not _build_owns_escape():
		galaxy_map.toggle()
	elif event.is_action_pressed("system_map") and not _build_owns_escape() and not UiModal.typing(self):
		system_map.toggle()
	elif event.is_action_pressed("station_menu") and docked_at != "" and not _build_owns_escape():
		if UiModal.top() == station_menu:
			station_menu.close()
		elif not UiModal.is_open():
			station_menu.open_for(docked_at)
	elif event.is_action_pressed("leads") and not event.is_echo() and not _build_owns_escape():
		leads_page.toggle()
	elif event.is_action_pressed("pick_target") and _may_pick(event):
		if TargetPick.pick(self):
			sfx.cue("pick", -4.0)
	elif event.is_action_pressed("mission_log"):
		mission_log.toggle()
	elif event.is_action_pressed("raid_report"):
		raid_report_panel.toggle()
	elif event.is_action_pressed("quick_save") and not UiModal.is_open() and jump.state == JumpController.State.IDLE:
		save.quick_save()
	elif event.is_action_pressed("quick_load") and not UiModal.is_open() and jump.state == JumpController.State.IDLE:
		save.quick_load()
	else:
		return false
	return true


## The pick key counts in flight only; a click that is there to catch the mouse picks nothing.
func _may_pick(event: InputEvent) -> bool:
	if event is InputEventMouseButton and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		return false
	return not build.active and not UiModal.is_open() and not StartScreen.title_open and jump.state != JumpController.State.TUNNEL


# --- build mode --------------------------------------------------------------

func _build_build_mode() -> void:
	build = BuildMode.new()
	build.name = "BuildMode"
	add_child(build)
	build.setup(station, player)
	build.set_state(state)
	BuildMode.apply_style(station, state, "station")
	BuildMode.apply_style(player, state, "ship")
	build.cam = cam
	build.ctrl = ctrl
	build.hud = hud
	build.entered.connect(_on_build_entered)
	build.sfx = sfx
	build.fx = fx
	build_panel = BuildPanel.new()
	build_panel.build = build
	hud.get_parent().add_child(build_panel)


## True while build mode owns Esc (it leaves build mode instead of opening the pause overlay).
func _build_owns_escape() -> bool:
	return build != null and build.active


# --- station -----------------------------------------------------------------

func _build_station() -> void:
	station = Station.new()
	_world.add_child(station)
	station.global_transform = Transform3D(Basis.from_euler(Vector3(deg_to_rad(STATION_TILT_DEG.x), deg_to_rad(STATION_TILT_DEG.y), deg_to_rad(STATION_TILT_DEG.z))), STATION_POS)
	var station_bp := save.restore_station(state)
	if station_bp.is_empty():
		station_bp = Blueprints.station()
	else:
		# Pinned before the first setup: mounts and props are placed from it and a later setup emits no rescan.
		station._offset_fixed = true
		station.origin_offset = station_bp["origin_offset"] as Vector3
	station.free_build = state.creative
	station.setup_station(station_bp)
	if state.creative:
		station.keep_design()
	if state.shared.is_empty():   # no mining rig digs in the lasting world
		station.set_rig_field(state.galaxy.get_system(state.galaxy.home_id))
	station.reset_physics_interpolation()
	_attach_station(station)
	_rocks.append([STATION_POS, 30.0])


## Docked and slow: the hold flows into the storage of his station, the home or an outpost.
func _update_station(delta: float) -> void:
	if not is_instance_valid(player):
		return
	var own := outposts.here()
	if is_instance_valid(station) and station.is_inside_tree():
		own = station
	if own != null and own.is_docked(player):
		hud.hints.show_once("dock", InputSetup.expand("Docked: cargo unloads automatically. Press {build_toggle} to build."), "build_toggle")
		if player.cargo_used() > 0.0:
			var held := player.cargo.duplicate()
			own.unload(player, delta)
			mining.note_unloaded(held, player.cargo)


# --- creative (docs/plan-creative.md) ------------------------------------------------

## The key of `action` as a toast names it ("B", "Esc").
func _key_name(action: String) -> String:
	return Notifications.key_hint(action).trim_prefix("[").trim_suffix("]").replace("Escape", "Esc")


# --- station and raids -------------------------------------------------

func _build_outposts() -> void:
	outposts = Outposts.new()
	outposts.name = "Outposts"
	add_child(outposts)
	outposts.setup(self)


## Registers `body` as the station and gives it turrets. Same call for the real Station.
func _attach_station(body: Station) -> void:
	station = body
	_dress(body)
	turrets = TurretSystem.new()
	turrets.name = "TurretSystem"
	turrets.owner_body = body
	turrets.team = 0
	body.add_child(turrets)


func _build_raids() -> void:
	raid = RaidDirector.new()
	raid.name = "RaidDirector"
	raid.station = station
	raid.player = player
	raid.world = _world
	raid.game = state
	raid.blocked = func(a: Vector3, b: Vector3) -> bool: return _blocked_by_rock(a, b, SPAWN_ROCK_MARGIN)
	raid.peaceful = state.creative
	add_child(raid)
	if autoplay_dir != "":
		raid.first_time = AUTOPLAY_RAID_FIRST
		raid.time_left = AUTOPLAY_RAID_FIRST
		raid.warn_time = AUTOPLAY_RAID_WARN
	raid_log = RaidLog.new()
	raid_log.name = "RaidLog"
	raid_log.turrets = turrets
	add_child(raid_log)
	raid_log.bind(raid)
	raid_log.reported.connect(_on_raid_reported)
	raid.warning_started.connect(_on_raid_warning)
	raid.wave_began.connect(_on_wave_began)
	raid.raider_spawned.connect(_on_raider_spawned)
	raid.raider_escaped.connect(_on_raider_escaped)
	raid.attack_spawned.connect(_on_attack_spawned)
	raid.besieger_spawned.connect(_on_besieger_spawned)
	raid.station_lost.connect(_on_station_lost)


## True when the segment from `a` to `b` passes within `margin` of a static asteroid.
func _blocked_by_rock(a: Vector3, b: Vector3, margin: float) -> bool:
	var ab := b - a
	for r: Array in _rocks:
		var c: Vector3 = r[0]
		var t := clampf((c - a).dot(ab) / maxf(ab.length_squared(), 0.001), 0.0, 1.0)
		if (a + ab * t).distance_to(c) < (r[1] as float) + margin:
			return true
	return false


func _on_build_entered() -> void:
	hud.hints.clear()   # flight hints say nothing here
	var more := "{build_switch}: edit your ship." if build.station_in_reach() else "%s pays." % build.purse().label()
	if station.free_build and not build.station_in_reach():
		more = "Everything is free."
	hud.hints.show_once("build", InputSetup.expand("Click a face to build. " + more), "build_place")


func _on_raid_warning(index: int, size: int, seconds: float) -> void:
	hud.hints.show_once("raid", InputSetup.expand(RAID_HINT))
	print("RAID_WARNING index=%d size=%d play_time=%.1f" % [index, size, play_time])
	_raid_countdown(seconds, 1.2)
	sfx.alarm()


## The countdown of a raid on his station: where, how far and what comes.
func _raid_countdown(seconds: float, hold: float) -> void:
	var force := raid.wave_force if raid != null else {}
	var dist := 0.0
	if is_instance_valid(player) and is_instance_valid(station):
		dist = player.global_position.distance_to(station.com_world())
	hud.show_warning(Hud.raid_warning(state.home_title(), seconds, dist, "" if force.is_empty() else RaidBudget.text(force)), hold)


## A raid report is complete (live: wave over, away: damage applied): one toast, and the key to read it.
func _on_raid_reported(r: Dictionary) -> void:
	var won: bool = (r["outcome"] as String) == "repelled"
	events.notify.emit("%s (%s: report)" % [r["text"] as String, InputSetup.label("raid_report")], WorldEvents.Level.INFO if won else WorldEvents.Level.WARN, "")
	hud.hints.show_once("raid_report", InputSetup.expand("{raid_report} opens the report of the last raids: who came, what was lost, what repair costs."))


func _on_wave_began(index: int, size: int) -> void:
	print("RAID_WAVE index=%d size=%d dist=%.0f" % [index, size, raid.spawn_pos.distance_to(station.global_position)])
	hud.show_warning(WAVE_TEXT, 4.0)


func _on_raider_spawned(s: Ship, _ai: PirateAI) -> void:
	_dress(s)
	s.died.connect(_on_ship_died.bind(s))
	s.mode_switch_started.connect(_on_mode_switch.bind(s))


## Siege ships come from `Fleet.spawn`, which armed them already: no `_dress`, only what Main listens to.
func _on_besieger_spawned(s: Ship) -> void:
	track_lights(s)
	s.died.connect(_on_ship_died.bind(s))
	s.mode_switch_started.connect(_on_mode_switch.bind(s))


func _on_attack_spawned(attack: Dictionary, _ships: Array[Ship]) -> void:
	hud.hints.show_once("raid", InputSetup.expand(RAID_HINT))
	var who := GalaxyMap.faction_name(str(attack.get("faction", "")))
	hud.show_warning("%s ships are attacking the station" % who, 4.0)
	sfx.alarm()


func _on_raider_escaped(_s: Ship) -> void:
	print("PIRATE_ESCAPED play_time=%.1f" % play_time)
	hud.show_warning(ESCAPED_TEXT, 4.0)


func _on_station_lost() -> void:
	if _station_lost_shown:
		return
	_station_lost_shown = true
	print("STATION_LOST play_time=%.1f" % play_time)
	hud.show_warning(LOST_TEXT, 8.0)
	if is_instance_valid(station):
		var pos := station.com_world()
		fx.burst(pos, Color(1.0, 0.6, 0.2), 80, 30.0)
		sfx.play_at("explode", pos, 6.0)


## The lost station stands again (creative repair): the next loss is announced again.
func station_restored() -> void:
	_station_lost_shown = false


## True while the home system is detached: its raid, raiders and turrets are not on screen.
func _raid_away() -> bool:
	return home_keeper != null and home_keeper.away


## Per physics tick: countdown message, legacy phase flag for the autoplay, the raider the HUD follows.
func _update_raid_state(delta: float) -> void:
	if raid == null:
		return
	raid.held = FirstGrace.holds(self)
	play_time += delta
	pirate_spawn_pos = raid.spawn_pos
	if _raid_away():
		# Away: the warning and the raiders belong to the home system; the notification centre speaks for them.
		pirate_phase = PiratePhase.WAITING
		return
	match raid.phase:
		RaidDirector.Phase.WARNING:
			pirate_phase = PiratePhase.WARNING
			_raid_countdown(raid.time_left, 1.0)
		RaidDirector.Phase.WAVE:
			pirate_phase = PiratePhase.SPAWNED
		_:
			pirate_phase = PiratePhase.WAITING
	if pirate == null or not is_instance_valid(pirate) or not pirate.alive:
		var best: Ship = null
		var best_d := INF
		for r in raid.raiders():
			if r.alive and r.is_inside_tree():
				var d := r.global_position.distance_to(player.global_position) if is_instance_valid(player) else 0.0
				if d < best_d:
					best_d = d
					best = r
		if best != null:
			pirate = best
			ai = raid.ai_of(best)
			hud.pirate = best


# --- hooks -----------------------------------------------------------------

## True for a ship and for chunks that broke off a ship.
static func is_hull(b: Variant) -> bool:
	if b == null or not is_instance_valid(b):
		return false
	if b is Ship:
		return true
	var vb := b as VoxelBody
	return vb != null and vb.source_body != null and is_instance_valid(vb.source_body) and vb.source_body is Ship


func _on_voxel_destroyed(world_pos: Vector3, block_id: int, body: VoxelBody) -> void:
	var t := Tuning.g()
	var hull := is_hull(body)
	if Modules.anchor_ids().has(block_id):  # a module broke as a whole (ModuleHealth): one blast of its size
		combat.exploded.emit(world_pos, pow(Modules.footprint_ids(block_id).size(), 1.0 / 3.0) * body.voxel_size)
	if _break_bursts < BREAK_BURSTS_PER_TICK:
		_break_bursts += 1
		fx.burst(world_pos, Blocks.color(block_id).lightened(0.25), 5, 5.0)
		if hull:
			fx.spark(world_pos, Vector3.ZERO, true, 6, 10.0)
	if _break_sounds < BREAK_SOUNDS_PER_TICK and _cooldown("break", 0.05):
		_break_sounds += 1
		if hull:
			sfx.play_at("crunch", world_pos, t.chunk_crunch_db - 9.0, Rand.cosmetic().randf_range(0.85, 1.25))
		else:
			sfx.play_at("break", world_pos, -12.0, Rand.cosmetic().randf_range(0.8, 1.3))


func _on_piece(piece: VoxelBody) -> void:
	if is_hull(piece) and piece.grid.count >= 10:
		# A real chunk tore off a ship: heavy crunch, flash and a bit of shake.
		var t := Tuning.g()
		var at := piece.com_world()
		sfx.play_at("crunch", at, t.chunk_crunch_db, Rand.cosmetic().randf_range(0.65, 0.85))
		fx.burst(at, Color(1.0, 0.6, 0.25), 18, 9.0)
		fx.flash(at, t.hit_flash_energy * 0.8)
		if is_instance_valid(cam) and piece.source_body == pirate:
			cam.add_shake(t.shake_on_chunk)
	var g := piece.grid
	if g.count_of(Blocks.TURRET) + g.count_of(Blocks.LASER_M) + g.count_of(Blocks.THRUSTER_M) + g.count_of(Blocks.LIGHT) \
			+ g.count_of(Blocks.PIPE) + g.count_of(Blocks.GIRDER) + g.count_of(Blocks.ANTENNA) + g.count_of(Blocks.PANEL) \
			+ g.count_of(Blocks.BOOM) + g.count_of(Blocks.NEON) + _combat_part_count(g) > 0:
		_dress(piece)
	_debris_list.append(piece)
	_prune_debris()


## Combat 2 weapon and shield anchors on a torn-off piece (they need MountSystem and Combat.dress too).
func _combat_part_count(g: VoxelGrid) -> int:
	var n := 0
	for b in MountSystem.MOUNT_IDS:
		n += g.count_of(b)
	return n


func _prune_debris() -> void:
	var live: Array[VoxelBody] = []
	for d in _debris_list:
		if is_instance_valid(d) and not d.is_queued_for_deletion():
			live.append(d)
	_debris_list = live
	var i := 0
	while _debris_list.size() > DEBRIS_CAP and i < _debris_list.size():
		var d := _debris_list[i]
		if d.grid != null and d.grid.count < 150 and not (d is Ship):
			d.queue_free()
			_debris_list.remove_at(i)
		else:
			i += 1


## The live debris pieces of the current system (read-only copy; Sensors lists them as contacts).
func debris_bodies() -> Array[VoxelBody]:
	var out: Array[VoxelBody] = []
	for d in _debris_list:
		if is_instance_valid(d) and not d.is_queued_for_deletion():
			out.append(d)
	return out


func debris_count() -> int:
	var n := 0
	for d in _debris_list:
		if is_instance_valid(d) and not d.is_queued_for_deletion():
			n += 1
	return n


func _cooldown(key: String, seconds: float) -> bool:
	var now := Time.get_ticks_msec() * 0.001
	if now - (_last_sound.get(key, -100.0) as float) < seconds:
		return false
	_last_sound[key] = now
	return true


func _on_ship_died(s: Ship) -> void:
	if s == player and director != null:
		# Death ends a live battle here: it continues off-screen from the counted survivors.
		director.hand_back_live()
	for mi: MeshInstance3D in (_beams.get(s.get_instance_id(), []) as Array):
		mi.visible = false
	var pos := s.com_world() if s.grid != null and s.grid.count > 0 else s.global_position
	fx.burst(pos, Color(1.0, 0.6, 0.2), 60, 22.0)
	fx.burst(pos, Color(1.0, 0.9, 0.6), 30, 10.0)
	sfx.play_at("explode", pos, 4.0)
	if s != player and s.is_escape:
		# A crew shuttle: effects only (reputation and notice in Escape), no destroyed or pirate-killed event.
		if escape != null:
			escape.on_npc_shuttle_died(s)
		return
	if s != player:
		var killer: Node = s.last_hit_by if is_instance_valid(s.last_hit_by) else null
		events.ship_destroyed.emit(state.current_system, s, killer)
		Plunder.on_ship_died(self, s, pos)
	if s.faction_id == "pirates" or s.team == Teams.PIRATES:
		sfx.play("kill", -3.0)
		# Only pirates count for "clear" missions; a hostile ship of another faction is not a pirate.
		if Hud.is_pirate_ship(s):
			events.pirate_killed.emit(state.current_system, s)
	if s != player and escape != null:
		escape.on_npc_broken(s)
	if is_instance_valid(cam):
		var d := cam.global_position.distance_to(pos)
		cam.add_shake(clampf(1.2 - d / 300.0, 0.2, 1.0))


func _on_mode_switch(_to_mode: int, s: Ship) -> void:
	if s == player:
		sfx.play("switch", -4.0)
	else:
		sfx.play_at("switch", s.global_position, -6.0)


# --- per frame ---------------------------------------------------------------

func _tell(reports: Array[Dictionary]) -> void:
	for r in reports:
		events.notify.emit(r["text"] as String, r.get("level", WorldEvents.Level.INFO) as int, "")


## A station or a ship whose last block is gone has freed itself. The typed calls below and the raid director would be handed
## the freed object, which an exported build does not survive: from here on there is none.
func _forget_freed() -> void:
	if not is_instance_valid(station):
		station = null
	if not is_instance_valid(player):
		player = null
	if raid != null:
		if not is_instance_valid(raid.station):
			raid.station = null
		if not is_instance_valid(raid.player):
			raid.player = null


func _physics_process(delta: float) -> void:
	_forget_freed()
	_tick += 1
	state.world_time += delta
	state.play_time += delta
	if _tick % Engine.physics_ticks_per_second == 0:
		for ship in Hangar.tick(state):
			events.notify.emit("Your ship %s has arrived at %s" % [ship["name"], Hangar.place_name(state, ship["station"] as String)],
					WorldEvents.Level.INFO, "")
		if ShipCommands.refusal(self) == "":
			_tell(Houses.tick(state, station if is_home() else null))
	# The trade exchange works a little every frame: a call, or the ones missed, is spread.
	if ShipCommands.refusal(self) == "":
		_tell(Exchange.step(state, station))
	# Four times a second, so that captains who set out together do not all choose their run in one frame.
	if _tick % maxi(Engine.physics_ticks_per_second / 4, 1) == 1 and ShipCommands.refusal(self) == "":
		_tell(Captains.tick(state))
	_update_docking()
	_update_bounds()
	home_keeper.tick(delta)
	if market_report == null or market_report.state != state:
		market_report = MarketReport.new(state, EconView.of(self), Bases.LOCAL_OWNER)
	market_report.tick()
	_update_raid_state(delta)
	_update_station(delta)
	_break_sounds = 0
	_break_bursts = 0
	if _tick % 30 == 0:
		_prune_debris()


func _process(delta: float) -> void:
	# A destroyed ship frees itself once its last voxel is gone: never pass a freed reference on.
	_forget_freed()
	_beam_drawn.clear()
	if is_instance_valid(player):
		_update_beams(player)
	# One list for the frame: nothing below adds or frees a ship, and `SystemSpace.ships()` walks every source of ships.
	var ships := system.ships()
	var others: Array[Ship] = ships.duplicate()
	others.erase(player)
	for n in others:
		_update_beams(n)
	_ensure_player_turrets()
	_update_turret_beams()
	_update_player_turret_beams()
	_update_npc_turret_beams(ships)
	_hide_undrawn_beams()
	if _tick % 60 == 0:
		_prune_beam_pools()
	_update_impacts(delta, others)
	_update_turret_impacts(delta)
	_update_audio(others)
	_update_events()
	if UiModal.typing(self):
		return   # a text field has the keyboard: R and F11 are letters there
	if Input.is_action_just_pressed("restart") and autoplay_dir == "" and not observer and not UiModal.is_open() \
			and not (build != null and build.active) and save.confirm_restart():
		_reset_statics()
		save.restart()   # newest save, else a new game (never the plain reload that would overwrite auto.json)
	if Input.is_action_just_pressed("fullscreen") and autoplay_dir == "":
		Settings.set_fullscreen(not Settings.is_fullscreen())


func _unhandled_input(event: InputEvent) -> void:
	if autoplay_dir != "" or observer or InspectorBoot.watching:   # inspector: the shell owns the input
		return
	# Taken before anything runs: F9 reloads the scene inside _world_input and the viewport is gone afterwards.
	var vp := get_viewport()
	if _world_input(event):
		_mark_handled(vp)
		return
	# Here, not in _process: the overlay marks its own Esc as handled, so resuming cannot re-pause.
	# A modal screen (map, station menu) closes itself on Esc instead.
	if event.is_action_pressed("pause") and not get_tree().paused and not _build_owns_escape() and not UiModal.is_open():
		add_child(StartScreen.make_pause())
		_mark_handled(vp)
		return
	if event is InputEventMouseButton and (event as InputEventMouseButton).pressed and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED and not _build_owns_escape() and not UiModal.is_open():
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		_mark_handled(vp)


func _notification(what: int) -> void:
	if what != NOTIFICATION_APPLICATION_FOCUS_OUT or DisplayServer.get_name() == "headless":
		return
	var args := OS.get_cmdline_args()
	if not args.has("--script") and not args.has("-s"):
		pause_on_focus_loss()


## The pause screen, unless nobody sits at this game: a scripted run, the observer, or agents that play on.
func pause_on_focus_loss() -> void:
	if autoplay_dir != "" or observer or get_tree().paused:
		return
	var port := SeatPort.of(self)
	var agent := ctrl.driver != "" and ctrl.driver != Escape.HOME_SEAT   # the player's own "Shuttle home" is no agent
	if agent or seats.all().size() > 1 or (port != null and port.listening()):
		return
	add_child(StartScreen.make_pause())


## The viewport can be null or freed when a load replaced the scene during the handler.
static func _mark_handled(vp: Viewport) -> void:
	if vp != null and is_instance_valid(vp):
		vp.set_input_as_handled()


## Pooled beam meshes of `key` (any VoxelBody that fires), at least `n` of them.
func _beam_pool(key: Object, n: int) -> Array:
	var id := key.get_instance_id()
	var arr: Array = _beams.get(id, [])
	while arr.size() < maxi(n, BEAM_POOL):
		var mi := Fx.make_beam()
		mi.visible = false
		_beam_root.add_child(mi)
		arr.append(mi)
	_beams[id] = arr
	return arr


## Draws `list` (the `beams` array of a Ship or of a TurretSystem: "from" in owner-local space, "to"
## global) as meshes from the pool of `key`. `xf` is the owner's transform, `active` false hides all.
func _draw_beams(key: Object, list: Array, xf: Transform3D, mat: Material, width: float, active: bool) -> void:
	var n := mini(list.size(), TURRET_BEAM_POOL_MAX) if active else 0
	var pool := _beam_pool(key, n)
	_beam_drawn[key.get_instance_id()] = true
	width *= 1.0 + 0.15 * sin(Time.get_ticks_msec() * 0.05)
	for i in pool.size():
		var mi: MeshInstance3D = pool[i]
		if i < n:
			var b: Dictionary = list[i]
			mi.material_override = mat
			var from := xf * (b["from"] as Vector3)
			# Thinner next to the camera, otherwise the beams of the own ship fill the first person view.
			var w := width
			if is_instance_valid(cam):
				w *= clampf(cam.global_position.distance_to(from) / 25.0, 0.3, 1.0)
			Fx.place_beam(mi, from, b["to"] as Vector3, w)
		else:
			mi.visible = false


func _update_beams(s: Ship) -> void:
	if not is_instance_valid(s):
		return
	if not s.is_inside_tree():
		_draw_beams(s, [], Transform3D.IDENTITY, _mat_mining, 0.2, false)
		return
	var combat := s.mode == Ship.Mode.COMBAT
	var mat := _mat_combat if combat else _mat_mining
	if s.faction_id == "pirates" or s.team == Teams.PIRATES:
		mat = _mat_pirate
	_draw_beams(s, s.beams, s.get_global_transform_interpolated(), mat, 0.22 if combat else 0.42, s.alive and s.grid != null)


func _update_turret_beams() -> void:
	if turrets == null or not is_instance_valid(turrets) or not is_instance_valid(station) or not station.is_inside_tree():
		return
	# Pools: station = beam, turrets = core, _beam_root = muzzle.
	_draw_turret_beams(turrets.beams, station, RaidDirector.body_alive(station), _mat_turret, station, turrets, _beam_root)


## The shots `list` of a TurretSystem on `body`: a thin coloured beam (about half of the ship lasers), a subtle white
## core inside it and a short bright muzzle, each from a pool of its own.
func _draw_turret_beams(list: Array[Dictionary], body: VoxelBody, active: bool, mat: Material, beam_key: Object, core_key: Object, muzzle_key: Object) -> void:
	var xf := body.get_global_transform_interpolated()
	_draw_beams(beam_key, list, xf, mat, TURRET_BEAM_WIDTH, active)
	_draw_beams(core_key, list, xf, _mat_turret_core, TURRET_BEAM_WIDTH * 0.35, active)
	var muzzles: Array = []
	for b: Dictionary in list:
		var from := xf * (b["from"] as Vector3)
		var dir := ((b["to"] as Vector3) - from).normalized()
		muzzles.append({"from": b["from"], "to": from + dir * TURRET_MUZZLE_LEN})
	_draw_beams(muzzle_key, muzzles, xf, _mat_turret_core, TURRET_BEAM_WIDTH * 1.6, active)


## Every other TurretSystem of the system (ships, nests, faction stations, drones); pools only once it has fired.
func _update_npc_turret_beams(ships: Array[Ship]) -> void:
	var bodies: Array = []
	bodies.append_array(ships)
	bodies.append_array(system.npc_stations())
	if outposts.here() != null:
		bodies.append(outposts.here())
	bodies.append_array(get_tree().get_nodes_in_group(Drone.GROUP))
	for v: Variant in bodies:
		if not is_instance_valid(v):
			continue
		var body := v as VoxelBody
		var ts := body.get_node_or_null("TurretSystem") as TurretSystem
		if ts == null or ts == player_turrets or not system.is_ancestor_of(body):
			continue
		var id := ts.get_instance_id()
		if not _npc_turret_keys.has(id):
			if ts.beams.is_empty():
				continue
			_npc_turret_keys[id] = [RefCounted.new(), RefCounted.new()]
		var keys := _npc_turret_keys[id]
		var mat := _mat_pirate if Teams.hostile(ts.team, Teams.PLAYER) else _mat_turret
		_draw_turret_beams(ts.beams, body, RaidDirector.body_alive(body), mat, ts, keys[0] as Object, keys[1] as Object)


## The player's ship gets a TurretSystem once it carries auto weapons (M/L weapons, TURRET family).
func _ensure_player_turrets() -> void:
	if not is_instance_valid(player) or player.grid == null or not player.alive:
		return
	if player_turrets != null and is_instance_valid(player_turrets):
		return
	if not TurretSystem.has_auto_weapons(player.grid):   # PD_S counts too: it is no TURRET family member
		return
	player_turrets = TurretSystem.new()
	player_turrets.name = "TurretSystem"
	player_turrets.owner_body = player
	player_turrets.team = player.team
	player.add_child(player_turrets)


## Beams of the player's auto weapons, drawn like the station's (own pools).
func _update_player_turret_beams() -> void:
	if player_turrets == null or not is_instance_valid(player_turrets) or not is_instance_valid(player) or not player.is_inside_tree():
		return
	_draw_turret_beams(player_turrets.beams, player, player.alive and player.grid != null, _mat_turret,
			player_turrets, _pt_core_key, _pt_muzzle_key)


## A pool nobody drew in this frame belongs to a body that left the tree: its meshes must not hang where they were.
func _hide_undrawn_beams() -> void:
	for id in _beams:
		if not _beam_drawn.has(id):
			for mi: MeshInstance3D in _beams[id]:
				mi.visible = false


## Frees the pools of bodies that are gone (dead raiders whose last voxel burned away).
func _prune_beam_pools() -> void:
	for ts_id: int in _npc_turret_keys.keys():
		if not is_instance_id_valid(ts_id):
			_npc_turret_keys.erase(ts_id)   # its two pool keys die with the row
	for ship_id: int in _spark_t.keys():
		if not is_instance_id_valid(ship_id):
			_spark_t.erase(ship_id)
	for id: int in _beams.keys():
		if not is_instance_id_valid(id):
			for mi: MeshInstance3D in _beams[id]:
				mi.queue_free()
			_beams.erase(id)


## Sparks, flash and molten spot where a combat beam lands; hulls get the strong version.
func _update_impacts(delta: float, others: Array[Ship]) -> void:
	var t := Tuning.g()
	fx.update_impact(delta, t.hit_glow_time)
	var list: Array = [player]
	list.append_array(others)
	for v: Variant in list:
		# A freed player would make a typed loop variable throw before the check.
		if not is_instance_valid(v):
			continue
		var s := v as Ship
		if s == null or not s.alive or s.mode != Ship.Mode.COMBAT:
			continue
		var left: float = (_spark_t.get(s.get_instance_id(), 0.0) as float) - delta
		var fire := left <= 0.0
		if fire:
			left = t.hit_spark_interval
		_spark_t[s.get_instance_id()] = left
		# Only the player and the raider the HUD follows get the glow slots.
		var glow_ok := s == player or s == pirate
		for k in mini(s.beams.size(), 2):
			var bm: Dictionary = s.beams[k]
			if not (bm["hit"] as bool) or not bm.has("target"):
				continue
			var tg: Variant = bm["target"]
			if tg == null or not is_instance_valid(tg) or not (tg is VoxelBody):
				continue
			var pos: Vector3 = bm["to"]
			var n: Vector3 = bm.get("normal", Vector3.UP)
			if is_hull(tg):
				if glow_ok:
					fx.glow((1 if Teams.hostile(s.team, Teams.PLAYER) else 0) * 2 + k, pos, t.hit_glow_size)
				if fire:
					fx.spark(pos, n, true, t.hit_sparks, t.hit_spark_speed)
					if k == 0:
						fx.flash(pos + n * 0.8, t.hit_flash_energy)
			elif fire and not (tg as VoxelBody).use_trimesh:
				fx.spark(pos, n, false, maxi(t.hit_sparks / 4, 2), t.hit_spark_speed * 0.5)
			elif fire and (s.faction_id == "pirates" or Teams.hostile(s.team, Teams.PLAYER)):
				# A raider's beam on the station: sparks where it burns.
				fx.spark(pos, n, true, maxi(t.hit_sparks / 2, 2), t.hit_spark_speed * 0.7)


## Sparks where turret beams land on raiders (a few per burst, no glow slot).
func _update_turret_impacts(delta: float) -> void:
	if turrets == null or not is_instance_valid(turrets) or _raid_away():
		return
	_turret_spark_t -= delta
	if _turret_spark_t > 0.0:
		return
	var t := Tuning.g()
	_turret_spark_t = t.hit_spark_interval * 2.0
	var shown := 0
	for bm in turrets.beams:
		if shown >= 3:
			break
		if not (bm["hit"] as bool) or not bm.has("target"):
			continue
		var tg: Variant = bm["target"]
		if tg != null and is_instance_valid(tg) and is_hull(tg):
			shown += 1
			fx.spark(bm["to"] as Vector3, bm.get("normal", Vector3.UP) as Vector3, true, maxi(t.hit_sparks / 2, 2), t.hit_spark_speed)


## The events that have a sound of their own (docs/plan-sound.md, S1). Each is one `cue`: once per action.
func _wire_sounds() -> void:
	events.docked.connect(func(_id: String) -> void: _dock_sound("dock"))
	events.undocked.connect(func(_id: String) -> void: _dock_sound("undock"))
	events.rewarded.connect(func(_what: String) -> void: sfx.cue("reward"))
	signals.spot_read.connect(func(_relic: Dictionary, _spot: int, last: bool) -> void:
		if last:
			sfx.cue("reward"))
	signals.finished.connect(func(_sig: Dictionary, what: Dictionary) -> void:
		if (what["credits"] as int) > 0:
			sfx.cue("reward"))
	notifications.toasted.connect(sfx.toast)
	Commands.of(self).executed.connect(_on_command_sound)
	UiModal.opened = sfx.cue.bind("pick", -4.0)
	combat.hit_landed.connect(music.on_hit)


## A new game docks in its first ticks: that is no arrival to be heard.
func _dock_sound(sound: String) -> void:
	if sfx.age() >= 1.0:
		sfx.cue(sound)


const SELL_COMMANDS: Array[String] = ["sell", "sell_scans", "item_sell", "sell_ship", "house_sell", "house_deliver"]
const BUY_COMMANDS: Array[String] = ["buy", "buy_kit", "buy_blueprint", "item_buy", "plan_buy", "buy_hull", "repair"]


## A trade of the person at this machine that went through.
func _on_command_sound(seat_id: String, cmd: String, args: Dictionary, res: CmdResult, _origin: String) -> void:
	if seat_id != "local" or not res.ok:
		return
	var side := str(args.get("side", "")) if cmd == "exchange_trade" else ""
	if side == "sell" or SELL_COMMANDS.has(cmd):
		sfx.cue("sell")
	elif side == "buy" or BUY_COMMANDS.has(cmd):
		sfx.cue("buy")


func _update_soundscape(others: Array[Ship]) -> void:
	if not is_instance_valid(player):
		return
	var delta := get_process_delta_time()
	var cam := get_viewport().get_camera_3d()
	var stations: Array[Dictionary] = []
	if soundscape.due(delta):
		stations = station_sources()
	soundscape.update(delta, cam.global_position if cam != null else player.global_position, player, others, stations)


## The stations that are there, for what is heard of them: {"pos", "radius" of the hull, "body"}.
func station_sources() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	# not typed: a station that is freed already cannot go into a typed list
	var bodies: Array = [station if is_home() else null, outposts.here()]
	for b: Variant in bodies:
		var st: Station = b as Station if is_instance_valid(b) else null
		if st != null and st.is_inside_tree():
			out.append({"pos": st.com_world(), "radius": Soundscape.hull_radius(st, 0.25), "body": st})
	for ns: NpcStation in system.npc_stations():
		if is_instance_valid(ns) and ns.kind != NpcStation.Kind.NEST and ns.kind != NpcStation.Kind.WRECK:
			var share := 0.5 if (ns.entry.get("landmark", false) as bool) else 0.25
			out.append({"pos": ns.com_world(), "radius": Soundscape.hull_radius(ns, share), "body": ns})
	return out


func _update_audio(others: Array[Ship]) -> void:
	var thrust := 0.0
	if is_instance_valid(player):
		thrust = player.thrust_level if player.alive else 0.0
	var mix := Sfx.engine_mix(thrust)
	sfx.set_loop("engine", mix.x, mix.y * (Soundscape.pitch_of(player) if is_instance_valid(player) else 1.0))
	_update_soundscape(others)
	var mining := 0.0
	var combat := 0.0
	if is_instance_valid(player) and player.alive and not player.beams.is_empty():
		if player.mode == Ship.Mode.COMBAT:
			combat = 1.0
		else:
			mining = 1.0
	# Every other ship that fights within marker range is heard.
	var fighting: Array[Ship] = []
	for n in others:
		if not n.alive or n.mode != Ship.Mode.COMBAT or n.beams.is_empty():
			continue
		if is_instance_valid(player) and player.global_position.distance_to(n.global_position) > Sensors.range_of(player):
			continue
		fighting.append(n)
		combat = maxf(combat, 0.35)
	if turrets != null and is_instance_valid(turrets) and not _raid_away() and not turrets.beams.is_empty():
		combat = maxf(combat, 0.3)
	sfx.set_loop("laser_mining", mining)
	sfx.set_loop("laser_combat", combat)
	# Crackle while a beam burns a ship hull (either side, the player's own beam louder).
	var sizzle := 0.0
	if is_instance_valid(player) and player.alive and player.mode == Ship.Mode.COMBAT:
		for bm in player.beams:
			if (bm["hit"] as bool) and is_hull(bm.get("target")):
				sizzle = 1.0
	if sizzle == 0.0:
		for n in fighting:
			for bm in n.beams:
				if (bm["hit"] as bool) and is_hull(bm.get("target")):
					sizzle = 0.4
	if sizzle == 0.0 and turrets != null and is_instance_valid(turrets) and not _raid_away():
		for bm in turrets.beams:
			if (bm["hit"] as bool) and is_hull(bm.get("target")):
				sizzle = 0.3
	sfx.set_loop("laser_sizzle", sizzle * minf(db_to_linear(Tuning.g().hit_sizzle_db), 1.0))


## Once per run, when damage has taken blocks: where they come back.
func _hint_lost_blocks() -> void:
	if hud.hints.seen("lost_blocks") or not hud.hints.has_room() or build.active or not player.alive or player.is_escape \
			or player.design == null or player.grid.count >= player.design.count:
		return
	var lost := player.design.count - player.grid.count
	var text := "%d block%s knocked off: rebuild in build mode ({build_toggle})" % [lost, "" if lost == 1 else "s"]
	for sys: int in GalaxyMap.hops_from(state.galaxy, state.current_system, 6, state):
		var info := state.galaxy.get_system(sys)
		if SystemContent.describe(info, state.galaxy).stations.any(func(e: Dictionary) -> bool:
				return StationMenu.tabs_for(e, e["id"] as String).has("Shipyard")):
			text += " or repair at the shipyard in %s" % info.name
			break
	hud.hints.show_once("lost_blocks", text, "build_toggle")


func _update_events() -> void:
	if is_instance_valid(player):
		var f := player.hit_flash
		if f > _prev_flash + 0.4:
			if _cooldown("hit_p", 0.12):
				sfx.play("hit", -3.0, Rand.cosmetic().randf_range(0.9, 1.1))
			if is_instance_valid(cam):
				cam.add_shake(Tuning.g().shake_on_hit)
		_prev_flash = f
		var c := player.cargo_used()
		# Dug out of a rock. What a trade puts into the hold is a "buy".
		if c > _prev_cargo + 0.01 and docked_at == "" and _cooldown("ore", 0.25):
			sfx.play("ore", -8.0, Rand.cosmetic().randf_range(0.95, 1.2))
		_prev_cargo = c
		if player.cargo_full:
			hud.hints.show_once("cargo", "Ore hold full: return to the station.")
		_hint_lost_blocks()
	if is_instance_valid(pirate):
		var pf := pirate.hit_flash
		if pf > _prev_pirate_flash + 0.4 and _cooldown("hit_e", 0.15):
			sfx.play_at("hit", pirate.global_position, -2.0, Rand.cosmetic().randf_range(0.8, 1.0))
		_prev_pirate_flash = pf
