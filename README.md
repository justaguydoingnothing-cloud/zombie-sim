# Zombie Sim - Milestones 1-5

Untitled co-op zombie survival simulation. Milestone 1 built the **headless
world simulation**: a procedurally generated town whose state ticks forward on
its own — NPC scavenger groups draining a finite loot pool, noise drawing
zombies into hordes, desperation turning neighbors into raiders — all state in
SQLite, visualized on a 2D debug map, host-authoritative from the first
commit. Milestone 2 put **a body in the world**: a first-person character
walks a procedurally assembled, fully enterable house and loots the exact same
`container_items` rows the simulation's scavenger groups compete over.
Milestone 3 made **the town stream in**: buildings assemble ahead of walking
players under a per-frame budget (proxy silhouettes first, full interiors
close in) and dissolve behind them, streets/props fill the space between,
supermarkets/pharmacies/gas stations join houses as enterable types, door
states persist in the database across streaming, and each player gets an
independent host-computed streaming bubble against the one shared world.
Milestone 4 gave **the dead bodies**: ambient density and hordes embody as
physical zombies near players (and dissolve back — one population, two
views, exactly conserved down to each logged kill), with sight/hearing
perception, noise-driven escalation through the same M1 pipeline scavengers
use, sneak/shove/crowbar verbs, grab/downed/co-op-revive states, a hearing
indicator enforcing the telegraphing law, and host-side distance validation
on every interaction.

Milestone 5 gave **the player a body**: no health bars anywhere -- a set of
body locations accumulating conditions with mechanical teeth (wounds slow
you, gate your sprint, stretch your swing), real pathfinding so zombies hunt
through rooms to your last seen position, per-zombie hidden-roll attack
resolution replacing the grab binary (trauma downs you now), a medical
economy with a consumption ledger keeping conservation exact, one pistol
whose gunshot out-shouts everything else in the noise pipeline, and the
zombie infection chain -- a bite's consequence lives ONLY on the host,
invisible even to the bitten player's own client, surfacing purely as
symptoms that read identically to a curable wound infection until the fever
breaks or doesn't. Amputation is the one mercy, and it costs.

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
- **Host Town** — the streaming town in first person: walk anywhere, buildings
  stream in around you. **M** toggles the town map (click a building to ping
  it in-world with a light beam); the overlay top-right shows streaming stats.
- **Join** — enter the host's IP; you get whichever mode the host is running:
  the live map, one house, or your own streaming bubble in the town.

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
--assemble=ID[,ID..] --db=PATH        headless assembly + validation + hash
--loot-test=ID --db=PATH              host-path take test incl. carry ceiling
--host-house=ID --db=PATH [--bot]     host a house session (bot = auto-walk)
--join-house=IP                       join, verify sync, loot, door round-trip
--host-town --db=PATH [--spawn=x,z]   host the streaming town
    [--bot-walk=x,z,...]              (bot walks waypoints at sprint speed)
--join-town=IP [--spawn=x,z] [--loot] join the town; optional checks:
    [--check-door=BID] [--goto=x,z] [--hash-check=BID]
--town-walk-test --db=P --from --to   the streaming acceptance walk + stats
    [--no-zombies]                    (streaming isolated from the dead)
--town-door-test=BID --db=PATH        door persists across stream-out/in
--zombie-audit --db=PATH              conservation identity, headless
--z-stealth | --z-noise | --z-combat  M4 acceptance battery: sneak past,
--z-grab | --z-horde | --z-telegraph  escalate, loot-and-kill, pile/revive,
                                      cap+feed-in, audible-before-visible
--z-pursuit --db=PATH                 indoor pursuit across 3 floor plans
--z-attack --db=PATH                  attack resolution + condition effects
--body-treat-test | --wound-infection-test | --bite-chain-test [--seeds=N]
--bite-fail-test | --amputate-test [--seeds=N] | --fever-ambiguity
                                      the body/infection battery (pure sim)
--firearm-test --db=PATH              pistol loot, location hits, noise tier,
                                      horde answer, ammo ledger
--secrecy-host / --secrecy-probe=IP   two instances: prove no infection data
                                      ever reaches a client
--coop-med-host / --coop-med-probe=IP two instances: co-op treatment
```

In the town: **F** shove, **LMB** attack with the selected slot (**1**
melee / **2** pistol, **R** reload), **Space** mash to break grabs, hold
**E** to revive a downed partner, hold **T** to treat yourself or the player
under the crosshair (their wounds, your medicine), hold **X** to examine
your own body, hold **G** (with a machete) for the amputation nobody wants.
