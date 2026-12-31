extends RefCounted
## Every parameter of the feel of building (docs/plan-look.md): the hologram of BuildGhost and what BuildFeel plays
## around an edit (weld, dissolve, sparks, drones, mood, sounds).

# --- hologram ----------------------------------------------------------------------------------
const GHOST_OK := Color(0.22, 0.80, 1.0)
const GHOST_BAD := Color(1.0, 0.20, 0.12)
const GHOST_PARTIAL := Color(1.0, 0.72, 0.16)
const GHOST_CLEAR := Color(1.0, 0.42, 0.06)
const GHOST_INTENSITY := 1.0
const GHOST_GLIDE := 50.0          ## 1/s: 95 % of the way to the next cell in 60 ms
const GHOST_SNAP := 6.0            ## cells; a jump further than this does not glide
const BRACKET_LEN := 0.30          ## corner brackets, cells
const BRACKET_THICK := 0.034       ## cells
const BRACKET_RIM := 0.012         ## dark edge around a bracket, cells
const BRACKET_ENERGY := 1.35
const DENY_TIME := 0.32            ## red shake after a refused click
const SETTLE_TIME := 0.30          ## after a placement the hologram's fill comes back over this long
const SETTLE_FROM := 0.25          ## share of the fill it starts with, so the new block stays visible

# --- materialise / dissolve / paint ------------------------------------------------------------
const FILL_TIME := 0.20            ## the front runs over a new block
const COOL_TIME := 0.34            ## the weld glow fades
const REMOVE_TIME := 0.34          ## dissolve
const PAINT_TIME := 0.30           ## sweep of the new colour
const POP_SCALE := 0.14            ## the weld shell starts this much bigger than the block
const WAVE_PER_CELL := 0.050       ## delay per cell of distance from the start of the wave
const WAVE_MAX := 0.48             ## the whole wave never takes longer to start
const MAX_WELDS := 24              ## edits that glow at once; older ones are dropped
## An edit of more cells than this glows fainter (the weld is additive).
const FULL_GLOW_CELLS := 8

# --- sparks, flash, ripple ---------------------------------------------------------------------
const SAMPLES := 12                ## cells of an edit that throw sparks and chips and can get a drone
const SPARKS_PER_BLOCK := 18
const SPARKS_PER_EDIT := 72
const CHIPS_PER_EDIT := 84
const SPARK_SPEED := 4.4
const SPARK_LIFE := 0.55
const FLASH_ENERGY := 0.6
const FLASH_RANGE := 6.5
const RIPPLE_TIME := 0.34

# --- construction drones -----------------------------------------------------------------------
const DRONES := 2
const DRONE_SCALE := 0.45
const DRONE_WELD_TIME := 0.6       ## seconds each drone welds at its spot
const DRONE_SPRING := 9.0          ## rad/s of the critically damped flight
const BEAM_COLOUR := Color(1.0, 0.62, 0.22)

# --- build mood --------------------------------------------------------------------------------
const SKY_DIM := 0.75              ## background energy while building, share of what it was
const VIGNETTE := 0.30
const MOOD_SPEED := 4.0            ## 1/s of the fade in and out
const GRID_SIZE := 22.0            ## metres of the grid quad
const GRID_RADIUS := 6.0           ## fade radius around the cursor, cells
const GRID_COLOUR := Color(0.18, 0.62, 1.0)
const GRID_ENERGY := 0.22
const WORK_LIGHT_COLOUR := Color(1.0, 0.80, 0.56)
const WORK_LIGHT_ENERGY := 0.5
const WORK_LIGHT_RANGE := 13.0

# --- sound -------------------------------------------------------------------------------------
const STREAK_RESET := 1.0          ## seconds without a block: the scale starts again
const STREAK_STEPS: Array[int] = [0, 2, 4, 7, 9, 12, 14, 16]
const DB_PLACE := -8.0
const DB_TICK := -10.0
const DB_REMOVE := -8.0
const DB_FILL := -8.0
const DB_PAINT := -10.0
const DB_UPGRADE := -5.0
