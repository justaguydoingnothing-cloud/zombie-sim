# Zombie Sim — Milestone 1

Untitled co-op zombie survival simulation. This milestone is a **headless
world simulation prototype**: a procedurally generated town whose state ticks
forward on its own — NPC scavenger groups draining a finite loot pool, noise
drawing zombies into hordes, desperation turning neighbors into raiders — all
state in SQLite, visualized on a 2D debug map, with the host-authoritative
multiplayer scaffold in place from the first commit.

See [docs/DESIGN.md](docs/DESIGN.md) for architecture decisions.

## Requirements

- Godot 4.7-stable (Windows). The `godot-sqlite` GDExtension is checked in
  (Windows binaries).

## Run

Open the project in Godot and hit play:

- **Host** — loads `user://worlds/world.db` (generates one if missing; check
  *New world* to regenerate, optional seed).
- **Join** — enter the host's IP. You'll see the same live map, fed by
  replicated snapshots.
- On the map: `1x` / `>>` (fast-forward) / `pause`, right-drag to pan, wheel
  to zoom, click any building or group to print its inventory to the console.

## Headless CLI

Everything is drivable without a window (`godot --headless --path . -- <args>`):

```
--gen --seed=42 --db=PATH           generate a world
--run-days=30 --db=PATH             fast-forward 30 in-game days, save
--dump-totals --db=PATH             per-item world totals as JSON
--dump-hash --db=PATH               sha256 of all canonicalized tables
--sql="SELECT ..." --db=PATH        ad-hoc query, rows as JSON
--host --db=PATH [--quit-after=S]   host a live session at 1x
--join=IP [--watch=S]               join and report snapshot statistics
```
