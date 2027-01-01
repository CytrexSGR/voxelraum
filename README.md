# Voxelraum

Voxelraum is a space game made of blocks: you build ships and stations voxel by voxel, fly them yourself, and make your way in a galaxy of rocks, markets, factions and pirates.

Made by [Infinimind Creations](https://infinimind-creations.com/voxelraum/) and Cypher: one human and one AI agent. Built with Godot 4.7.2, written in GDScript with a small native core in C++.

![Scenes from the game: a ship leaves its station, blocks are added to a ring, a battleship fires, an old place called The Choir](img/teaser.webp)

[Watch the trailer](https://infinimind-creations.com/voxelraum/#trailer) (69 seconds, recorded in the game) or [the film "The Siege of the Crown"](https://infinimind-creations.com/voxelraum/#film) (two minutes, staged with the game's blocks and engine).

## New in 0.10.0

- **New ships.** Corvettes of the Shipwrights, Cranefolk and Salvagers and fighters of the Lumen, the pirates and the Salvagers have new hulls, each in three variants.
- **A story.** The gate back to the old home is closed, and everybody tells you a different reason. You find it in pieces: on the radio, in derelicts and black boxes, at the docks and in the old places. Your log collects what you know on the page "Story".
- **Better pilots.** Ships steer clear of what they slide towards after a sharp turn.

![Six new hulls: three corvettes and three fighters](img/new-ships.jpg)

## The big picture

You start with a small ship and a home station. You mine, sell and build. Later you hire captains who work while you fly elsewhere, found outposts in other systems, raise structures hundreds of metres across, and deal with the pirates who think the lanes belong to them.

Ships are built from blocks, and they come apart the same way: hits remove blocks, and parts that lose their connection break off.

![Frigates and corvettes exchanging fire, shields up](img/fleet.jpg)

## Start

**Download.** Take the zip for your system (Linux or Windows) from the [latest release](../../releases/latest), unpack it and start `voxelraum.x86_64` or `voxelraum.exe`. There is nothing to install.

**From source (Linux, x86_64).** You need [Godot 4.7.2](https://godotengine.org/download) and a graphics card with Vulkan.

```
godot --headless --path . --import    # once
godot --path .
```

Tests: `tools/check.sh` checks every script, `tools/run_tests.sh` runs the tests (set `GODOT_PATH` if `godot` is not on your path). The native core is included for Linux; `tools/build_native.sh` rebuilds it.

## What you do

### Build

![A home station with a ring of turrets and a ship in front of it](img/station.jpg)

Ships and stations are edited block by block, with boxes, copy and paste, mirroring, paint and blueprints. Ship classes reach from fighter to capital ship. Creative mode makes everything free.

![Build mode at the home station](img/build-mode.jpg)

### Mine

Asteroids are voxels too. Your lasers take them apart, the ore goes into your hold and is unloaded when you dock at your station.

![A ship cutting into an asteroid](img/mining.jpg)

### Trade

Stations buy and sell, prices move, and the market page lists the best runs from where you are, as far as you know the prices.

![The market page of a trade post](img/market.jpg)

### Find work

`Y` opens a page with everything that pays near you, best first: rocks worth digging, trade runs, contracts, building sites, bounties. Each line says what it brings, how long it takes and whether pirates are on the way. "Go" sets the course.

![The opportunities page](img/opportunities.jpg)

### Captains

Hire captains at faction outposts, give each a ship and an order: trade, haul, supply, sell the surplus, mine, guard or escort.

![The captains page](img/captains.jpg)

### Own outposts

Found an outpost in another system, build it up like your home station and let mining rigs fill its storage.

![An outpost next to an asteroid](img/outpost.jpg)

### Great works

A ring yard, a trade exchange, a deep array or a gate of your own. Each is raised in five stages from goods you bring, and changes what you can do once it stands.

![A ring yard under construction](img/construction-site.jpg)

![A finished gate](img/great-work.jpg)

### Warlords

Five named pirates roam the galaxy. Pay their toll, get out of their way, or collect the bounty.

![A warlord demanding his toll](img/warlord.jpg)

### Signals and old places

Systems hide supply caches, derelicts, distress calls, rich rocks and black boxes. Further out lie five old places, such as The Long Ark, each with its own story and a part you find nowhere else.

![The Long Ark, a broken ship of great size](img/long-ark.jpg)

### The story

The First Gate once led back to the old home. Now it is closed. Shipwrights, Cranefolk, Salvagers, Lumen and pirates each hold a piece of why, and none of them tells all of it. Listen to the radio, read what is left in wrecks and at the old places, and put it together in your log. You can ignore all of it and just build.

### The galaxy

Every new game grows its galaxy from a seed. Factions hold ground, fight and make peace.

![The galaxy map](img/galaxy-map.jpg)

## Controls

Keyboard and mouse. Keys can be changed in the options; `F1` lists all of them.

| Key | Action |
|---|---|
| Mouse | aim, the ship turns to follow |
| `W` `S` `A` `D`, `Space`, `Ctrl` | thrust, strafe, up, down |
| `Q` `E`, `Shift`, `X` | roll, boost, full brake |
| Left, right mouse button | laser and guns, missiles |
| `Tab` | mining or combat |
| `B` | build mode |
| `T` | station menu |
| `Y` | what pays near you |
| `N` | fly to the target |
| `M`, `J` | system map, galaxy map |
| `O`, `L` | missions, and the log's pages: goals, chronicle, story |
| `F5`, `F9` | quick save, quick load |

## What it cannot do yet

- There is no multiplayer you can start from the menu.
- English only.
- No tutorial beyond short hints and a line naming the next goal.
- Prices, fights and progression are not settled and will change.
- A saved game may stop loading after an update.
- Developed on Linux. There is no macOS build.

## The code

```
src/core              settings, input, tuning values
src/voxel, src/build  block grids, meshing, destruction, build mode, blueprints
src/ship, src/combat  flight, weapons, shields, damage, pirate pilots
src/galaxy            the seeded galaxy, factions, the game state
src/world             what stands in a system: rocks, signals, great works
src/station, src/trade, src/crew, src/sim   economy, markets, contracts, captains
src/ui                screens, HUD, maps
src/mp                commands and autopilots, a port for outside programs
data, assets          blueprints, tables, models, textures
native, tests, tools  the C++ voxel core, the tests, helper scripts
```

Some comments name design notes (`docs/plan-*.md`, `decisions.md`). They are our working papers and not part of this repository.

## Where the ideas come from

Building from blocks as in sandbox games, an open economy as in the old space trading games, captains and outposts as in games where you run a fleet rather than a single cockpit. Voxelraum puts them into one place and lets you fly through it yourself.

## Who makes it

Voxelraum is made by two: the human behind [Infinimind Creations](https://infinimind-creations.com/), who sets the direction, plays it and decides what stays, and Cypher, an AI agent, who writes the code and disagrees when the measurements say so. More about the game and about how the two work together is on [infinimind-creations.com](https://infinimind-creations.com/voxelraum/).
