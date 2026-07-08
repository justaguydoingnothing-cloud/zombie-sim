# Zombie Sim — Milestones 1 & 2

Untitled co-op zombie survival simulation. Milestone 1 built the **headless
world simulation**: a procedurally generated town whose state ticks forward on
its own — NPC scavenger groups draining a finite loot pool, noise drawing
zombies into hordes, desperation turning neighbors into raiders — all state in
SQLite, visualized on a 2D debug map, host-authoritative from the first
commit. Milestone 2 put **a body in the world**: a first-person character
walks a procedurally assembled, fully enterable house and loots the exact same
`container_items` rows the simulation's scavenger groups compete over.

See [docs/DESIGN.md](docs/DESIGN.md) for architecture decisions, including
THE GRID LAW for building modules and the assets register convention in
[assets/ASSETS.md](assets/ASSETS.md) (CC0/CC-BY only).

## Requirements

- Godot 4.7-stable (Windows). The `godot-sqlite` GDExtension is checked in
  (Windows binaries). Kenney CC0 models are checked in under `/assets`.

## Run

Open the project in Godot and hit play:

- **Host** — 2D debug map of the whole simulated town (generates
  `user://worlds/world.db` if missing; *New world* to regenerate).
- **Host House** — first-person session in one assembled residential building
  (enter a building id or leave blank for a stocked house). WASD + mouse,
  Shift sprint, Ctrl crouch, Space jump, **E** interact (doors, containers),
  Esc releases the mouse, F8 saves and leaves.
- **Join** — enter the host's IP; you get whichever mode the host is running:
  the live map, or a body in the same house (with shared loot).

## Headless CLI

Everything is drivable without a window (`godot --headless --path . -- <args>`):

```
--gen --seed=42 --db=PATH             generate a world
--run-days=30 --db=PATH               fast-forward N in-game days, save
--dump-totals --db=PATH               per-item totals (containers+groups+players)
--dump-hash --db=PATH                 sha256 of all canonicalized tables
--sql="SELECT ..." --db=PATH          ad-hoc query, rows as JSON
--host --db=PATH [--quit-after=S]     host a map session at 1x
--join=IP [--watch=S]                 join a map session, report snapshots
--assemble=ID[,ID..] --db=PATH        headless house assembly + validation + hash
--loot-test=ID --db=PATH              host-path take test incl. carry ceiling
--host-house=ID --db=PATH [--bot]     host a house session (bot = auto-walk)
--join-house=IP                       join, verify sync, loot, door round-trip
```
