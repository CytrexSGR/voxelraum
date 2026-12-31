class_name HomeStanding
extends RefCounted
## What the player's station has become: a score from its size, its looks and its services, and five ranks. The rank
## brings traffic and visitors to the home system (`Traffic`).

const NAMES: Array[String] = ["Post", "Yard", "Bastion", "Citadel", "Wonder"]
## Score needed for rank 1 to 5. The starting station scores under 200.
const STEPS: Array[int] = [0, 260, 450, 800, 1400]
## Blocks one point each, and the size at which beauty counts in full.
const BLOCKS_PER_POINT := 50.0
const BEAUTY_FULL_BLOCKS := 4000.0
const BEAUTY_POINTS := 2.0
const TURRET_POINTS := 5
const PORT_POINTS := 40
const SHIPYARD_POINTS := 20
const SHIPYARD_LEVEL_POINTS := 60
const FACTORY_POINTS := 10
const FACTORIES: Array[int] = [Blocks.REFINERY, Blocks.ASSEMBLER, Blocks.FOUNDRY, Blocks.ELECTRONICS_FAB, Blocks.GREENHOUSE,
	Blocks.MUNITIONS_WORKS]


## {"rank": 1..5, "name", "score", "next": score of the next rank, 0 at the top}.
static func of(station: Station, _state: GameState) -> Dictionary:
	var score := score_of(station)
	var rank := rank_for(score)
	return {"rank": rank, "name": name_of(rank), "score": score, "next": STEPS[rank] if rank < STEPS.size() else 0}


static func rank_for(score: int) -> int:
	var rank := 1
	while rank < STEPS.size() and score >= STEPS[rank]:
		rank += 1
	return rank


static func name_of(rank: int) -> String:
	return NAMES[clampi(rank, 1, NAMES.size()) - 1]


static func score_of(station: Station) -> int:
	if station == null or station.grid == null:
		return 0
	var grid := station.grid
	var score := float(grid.count) / BLOCKS_PER_POINT
	score += Beauty.score(grid) * BEAUTY_POINTS * minf(float(grid.count) / BEAUTY_FULL_BLOCKS, 1.0)
	score += float(_count(grid, Blocks.TURRET) * TURRET_POINTS)
	if _count(grid, Blocks.TRADE_PORT) > 0:
		score += PORT_POINTS
	if station.has_shipyard():
		score += float(SHIPYARD_POINTS + (station.shipyard_level - 1) * SHIPYARD_LEVEL_POINTS)
	for id in FACTORIES:
		score += float(_count(grid, id) * FACTORY_POINTS)
	return int(score)


static func _count(grid: VoxelGrid, id: int) -> int:
	return Modules.anchors(grid, id).size()


## Things that are true of the station now, the most telling first; what a visitor talks about.
static func facts(station: Station) -> Array[String]:
	var out: Array[String] = []
	if station == null or station.grid == null:
		return out
	var turrets := _count(station.grid, Blocks.TURRET)
	if turrets > 0:
		out.append("%d turret%s" % [turrets, "" if turrets == 1 else "s"])
	if _count(station.grid, Blocks.TRADE_PORT) > 0:
		out.append("a trade port")
	if station.shipyard_level > 1:
		out.append("a level %d shipyard" % station.shipyard_level)
	var works := 0
	for id in FACTORIES:
		works += _count(station.grid, id)
	if works > 1:
		out.append("%d factory modules" % works)
	out.append("%d blocks of hull" % station.grid.count)
	return out
