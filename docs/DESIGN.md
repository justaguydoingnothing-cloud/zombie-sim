# DESIGN.md

Architectural decisions made during implementation, recorded as they were made.
This document is the "why"; the code is the "what". Milestone 1 sections
first, Milestone 2 ("a body in the world") at the bottom.

# Milestone 1: Headless World Simulation

## The one law

**The simulation runs only on the multiplayer authority.** Everything under
`/sim` executes exclusively on the host; clients receive replicated state and
nothing else.

Enforcement is structural, not aspirational:

- `SimWorld` and every system under `/sim` are plain `RefCounted` classes with
  zero scene-tree, rendering, or networking dependencies. They cannot tick
  themselves; something must construct and drive them.
- The only thing that constructs or drives a `SimWorld` is the `SimClock`
  autoload, and every world-touching method on it starts with an authority
  check that hard-refuses on clients. A client physically has no `SimWorld`
  instance — there is nothing to accidentally run.
- The debug map never reads `SimWorld`. It renders from `Net.world_view`
  (see below), so no rendering code can grow a host-only dependency.

## Layout

```
/sim      simulation: SimClock (autoload), SimWorld, WorldGenerator, SimDB,
          scavenger/noise/horde/raid systems — pure logic, RefCounted
/data     schema.sql, item_catalog.json, worldgen_params.json
/net      NetworkManager (autoload "Net"), WorldView
/scenes   main_menu, debug_map
/assets   empty except ASSETS.md (license register, CC0/CC-BY only)
/docs     this file
/tools    CliRunner (autoload) — headless automation; dev tooling, not sim
```

`/tools` is an addition to the mandated layout: the acceptance harness needed a
headless CLI entry point and that is neither sim, net, nor scene code.

## Tick pipeline

One tick = 10 in-game minutes; 144 ticks per day. `SimWorld.advance_tick()`
runs, in order: **groups act → noise propagates → hordes behave → (daily)
desperation update**. 1x = one tick per real second; fast-forward crunches
ticks inside a 12 ms per-frame budget so the app stays responsive.

## Persistence and determinism

One `.db` file is one complete world (default `user://worlds/world.db`).
`load_from_db` pulls everything into memory; the sim mutates memory only;
`flush_to_db` rewrites all dynamic tables in one transaction (save/quit, and
CLI runs). SQLite is never touched during a tick.

The sim is deterministic given a database file. That is a hard contract, kept
by:

- a single `RandomNumberGenerator` whose `state` is saved/restored in
  `world_state.rng_state` (worldgen snapshots its own stream there so the sim
  continues deterministically after generation);
- persisted id counters (`next_noise_id`, `next_horde_id`) and event-log seq
  derived from row count, so ids never depend on what expired before a save;
- stable iteration everywhere: entities load `ORDER BY id` into insertion-
  ordered Dictionaries, and every sort has a deterministic tiebreak;
- **no transient mid-trip state**: everything a group does spans ticks only
  through persisted columns (`state`, `target_building_id`, `action_ticks_left`,
  ...), so save → reload resumes tick-for-tick identically. The acceptance
  test verifies this by hashing all tables after two continuation paths.

## Conservation

Items move; they are never created or destroyed after worldgen. The single
mutation primitive is `SimWorld.transfer_item(from_inv, to_inv, ...)`; loot,
raids, and group elimination all go through it. **Deliberate consequence: no
food consumption this milestone** — consuming items would break the exact-
conservation acceptance check. Desperation is therefore driven by *acquisition
failure* (low stocks relative to target, failed scavenging trips, lost raids),
not by hunger ticking down. Consumption arrives in a later milestone together
with a ledgered "destroyed items" account so conservation stays auditable.

Zombies are conserved the same way as a continuous quantity: ambient regional
density ⇄ drifters attached to noise events ⇄ horde sizes. Nothing spawns from
thin air after generation.

## Emergence model (kept crude on purpose)

- **Scavenging**: groups pick targets by `value / (1 + distance/scale)` where
  value is remaining loot weighted by current needs (food/medical prioritized,
  hoarding scales with archetype and desperation). Weighted-random among the
  top few so groups don't pile onto one supermarket.
- **Noise**: forced entries and gunshots create decaying events that pull
  ambient density in as "drifters"; clustered events (union-find within a
  merge radius) whose drifters cross a threshold collapse into a horde.
- **Hordes**: chase the loudest stimulus in earshot, linger, absorb ambient
  density they pass through, merge on contact, and bleed back into ambient
  density when things stay quiet.
- **Raids**: past a desperation threshold, groups with less food than a
  neighbor march on that neighbor's home. Combat is a weighted dice-off that
  transfers inventory and kills members. A wiped-out group's stash goes to the
  victor. Raids are loud — hordes respond.

## Scarcity tuning (found empirically during the acceptance run)

Three tuning decisions were needed before raids actually emerged, all
consequences of "no consumption yet":

1. **Someone must want more than exists.** With modest stock targets every
   group fills up and the world goes static. Food loot is therefore seeded at
   roughly 60% of the groups' combined appetite (capped targets for
   scavengers/family at 12–14 days of buffer, uncapped hoarding for
   opportunists and for anyone past 0.6 desperation).
2. **Relief only at target.** Groups relax (desperation decays) only at or
   above their archetype's target buffer; below 60% of it they take daily
   pressure, in between only failed trips push them. A flat "content above N
   days" threshold just parked everyone in a dead zone.
3. **Raids reset the attacker's nerve.** Win or lose, a raid multiplies the
   attacker's desperation way down so it has to rebuild over days. Without
   this, a beaten group re-attacked the same defender every few hours until
   wiped, and the whole town annihilated itself by day 7. With it, 30 days
   produced ~20 raids and 4 eliminations — brutal, but a society.

Carry capacity limits the *per-trip haul* (`trip_start_weight` column), not
total holdings, since group inventory doubles as the camp stash until stashes
become buildings in a later milestone.

## Networking

Godot high-level multiplayer over `ENetMultiplayerPeer` (GodotSteam is
explicitly out of scope this milestone). Replication is deliberately simple:

- On join, the host sends one reliable static snapshot (buildings, regions).
- Every 0.5 s the host pushes a compact dynamic snapshot (building fullness as
  a `PackedFloat32Array`, group/horde/noise arrays, event-log tail, clock).
- Snapshots use **reliable** transfer: they can exceed one MTU and ENet
  unreliable packets don't fragment; at 2 Hz reliability costs nothing.
- **Single render path**: the host applies its own snapshots to the same
  `WorldView` the clients build from RPCs, and the debug map draws only from
  `WorldView`. Replication is therefore exercised constantly in single-host
  play, not just when someone joins. Inspection clicks go through an RPC
  round-trip on clients and answer locally on the host, same signal either way.

## Debug map

A dev tool that will ship as a debug view: buildings fade from type color to
grey via `stock/initial_stock` (`initial_stock` is baked at generation),
groups are palette dots with member counts, hordes red circles scaled by
`sqrt(size)`, noise events expanding fading rings. Pause/1x/FF (host only),
click-to-inspect prints inventories to the on-screen console. UI is built in
code rather than authored in `.tscn` — less merge-prone and this is
throwaway-grade chrome, not game UI.

## Third-party

- `godot-sqlite` (2shady4u) v4.7, MIT — GDExtension checked in under
  `addons/godot-sqlite/` with **Windows binaries only** (the full release zip
  carries ~300 MB of iOS/static libs; other platforms can be re-added from the
  release when needed). This is code, not an asset, so it lives outside the
  ASSETS.md regime; its MIT license file is kept next to the binaries.

# Milestone 2: A Body in the World

## The law, extended

The host-authoritative rule survives contact with a physical player. The
player controller runs on whichever machine owns it (client-authoritative
movement), but **every world-state interaction is a request to the host**:
open-container and take-item RPCs are validated and executed inside
`SimWorld.player_take` / `container_contents` on the host, results replicate
back, and no client path can write to the database. The host's own UI calls
the same SimWorld methods directly — one write path, two transports, exactly
like the debug map's inspect flow.

Player actions mutate state outside `advance_tick` and consume no rng, so
they are external inputs like a client joining: the sim's tick-for-tick
determinism contract is untouched. `player_inventory` joined the conservation
check; the item pool is still exactly conserved across containers + groups +
players.

## THE GRID LAW (module conventions — binding for all future kits)

- 1 Godot unit = 1 meter.
- Every Kenney kit piece imports with `nodes/root_scale = 2.0` (both kits used
  so far are authored at half scale; the probe tool `tools/asset_probe.gd`
  prints real AABBs — decide from numbers, not eyeballs).
- One module cell = **2.0 m × 2.0 m**. Cell (cx, cy) covers x∈[2cx, 2cx+2],
  z∈[2cy, 2cy+2]. Walls are 2.0 wide × 2.579 tall × 0.1 thick, origin at the
  min-x end, body spanning +X with thickness on −Z (Kenney's convention);
  walls sit centered on cell edges, corners resolve by 0.1×0.1 overlap.
- Floor-tile tops define y=0 (the building root sits at −0.1) so the house
  meets the terrain with no step.
- Doorway opening is 0.972 m wide × 2.02 m tall; doorway leaves nest into
  `wallDoorway` at local x = 0.514.
- A few Kenney models are off-scale relative to their own kit (toilet,
  bathtub); `ModuleLibrary.MODEL_SCALE` carries per-model corrections.

## Room templates and the assembler

Templates are **data** (`data/rooms/*.json`): grid size, furniture/container
slots (footprint-center position, rotation, presence probability, optional
container role), and which walls may take windows. Floor plans are data too
(`data/floor_plans.json`): hand-defined room rects that must tile the
footprint exactly, plus door edges. The assembler
(`world/building_assembler.gd`) derives everything else from an RNG seeded by
(world_seed, building_id) — same building id, same house, on host and client,
verified by sorted-module-list SHA256 in the acceptance pass.

Container binding: each database container row binds to exactly one physical
prop via slot roles (pantry → kitchen drawer unit, bathroom_cabinet → mirror
cabinet, garage → storage box). Role slots ignore presence probability — a
db row must always have a body. If the rolled plan lacks the matching room,
the container falls back to a storage box in the hallway. Unbound "container-
looking" furniture is plain dressing, deliberately not interactable — the
only openable things are real database rows.

Scenarios (intact/evacuated/barricaded/looted) are a dressing modifier pass:
door start-states, plank props over windows, clutter boxes, disturbance
jitter. Lesson learned: **clamp after jitter** — early versions shoved beds
through walls; now disturbance scales down with footprint size and every
piece clamps its rotated footprint into the room (validation still checks).
Dressing that can't fit a room is skipped; only role-bound pieces force-place.

Validation is part of assembly, not a separate tool: floor-tile count, one
wall-family module per boundary edge, plan doors on real edges, BFS
reachability of every room from outside, furniture bounds. `--assemble`
fails CI-style on any issue.

## Camera architecture

The controller is a body with a `Head` attachment point. The first-person rig
(`camera_rig_first_person.gd`) is one mount on that head;
`camera_rig_third_person.gd` is a stubbed slot documenting the contract.
Nothing outside the rig touches the Camera3D.

## Multiplayer lessons (hard-won, keep for every future spawn system)

- **Don't use MultiplayerSpawner across scene loads.** Its auto-sync races
  clients that are still assembling the scene. Spawning is explicit RPC gated
  on a client-ready handshake (`Net.client_house_ready`).
- **Never let a MultiplayerSynchronizer send toward a peer that hasn't loaded
  the node's path.** The failed resolution poisons the scene cache and the
  pairing never recovers (observed: one initial state, then frozen forever).
  Synchronizers start `public_visibility = false` and get per-peer visibility
  from `Net.ready_peers`, which the host broadcasts on every ready handshake.
- **Code-built `SceneReplicationConfig.add_property` defaults to spawn-only**;
  call `property_set_replication_mode(..., REPLICATION_MODE_ALWAYS)` for
  watched properties.

Player identity is peer id (host = 1) for now; persistent identity is a later
milestone, noted in the schema comment on `player_inventory`.

## Asset pipeline

Kenney's Furniture Kit covered modules *and* furniture; the Survival Kit
covered planks/crates. No Quaternius needed this milestone (it stays the
designated gap-filler). Only the ~57 models this milestone needs are imported
— never whole packs — and each has its ASSETS.md line. Collisions are
AABB-derived boxes, not trimeshes; rugs and plants get none.

# Milestone 3: The Town Streams In

## The streaming law

The database remains the only authority; streamed geometry is a DISPOSABLE
VIEW of it. Nothing is ever saved from a building's physical form — when it
streams out it is simply freed, and when it streams back in it reproduces
from (database + deterministic assembler plan). M2's bit-identical assembly
guarantee is what makes this free; M3 extended it to live door states by
moving them into the database (door_states table, keyed building_id +
door_index, rows only for doors ever touched, scenario defaults otherwise).

Door toggles carry an ABSOLUTE target state derived from the requester's own
geometry, not a flip: the host never needs to derive a door's current state
for a building it hasn't assembled (its bubble is not every player's bubble),
and last-write-wins is a fine conflict rule for doors.

## Plan/build split

BuildingAssembler is now plan() (pure data: floor plan, scenario, furniture,
container bindings, door defaults + db overrides, validation, hash — no
nodes) plus begin_build/build_step(budget_usec) which instantiates the plan's
op list sliceable across frames. assemble() wraps both for M2 compatibility.
Buildings under construction live in the tree and grow piece by piece — this
spreads enter-tree cost and visually reads as scaffolding-up at distance.
The geometry hash is structural (module list + scenario), deliberately
excluding door open/closed, which is runtime state.

## Streaming machinery

Per machine, StreamingManager streams the LOCAL player's bubble: proxy
(footprint box + roof slab, no collision) inside load radius 120 m, full
assembly inside 70 m, dissolve outside 160 m (the 40 m gap is hysteresis).
The host additionally computes every client's bubble from synced player
positions and issues/withdraws assembly manifests — the M2 manifest pipeline
generalized. The assembly queue is sorted by distance every refresh (0.25 s)
so the building being walked at finishes first; the budget is 2.5 ms of
assembly work per frame (tuning: stream_frame_budget_ms). Sprinting at 6 m/s
gives ~10 s inside the 70 m band to finish a ~250-op building that needs
~10-40 budgeted frames — margin is an order of magnitude. Instrumented: the
overlay reports streamed counts, queue depth, per-frame assembly cost, worst
frame, over-budget frames, and "late assemblies" (player within 6 m of an
unfinished building — acceptance requires zero).

The M2 multiplayer traps are handled by design in the streaming flow:
manifests only flow host→client (no spawner), building-scoped sync (doors)
is gated on a per-building readiness handshake (client reports each finished
assembly; host fans door updates only to ready peers), and door state races
during the build window are closed by re-applying live manifest/db states at
assembly completion. Gunshops have no floor plan yet and stay permanent
proxies (unsupported-type path).

## Commercial types

Supermarket (10x7 cells: sales floor with ten gondola shelves, checkout
lanes, stockroom), pharmacy (6x5: shelf floor + counter room with two
back-shelves), gas station (5x4: kiosk shop + storage). M1's container
profiles mapped cleanly — shelf/shelf/store_shelf role slots outnumber the
worldgen container counts, so no worldgen loot changes were needed. What DID
change in worldgen: minimum physical separation (34 m commercial, 26 m rural)
because M3 makes footprints real — this alters world seeding from M1/M2
worlds. Three new probed kit pieces (kitchenBar, kitchenBarEnd,
bookcaseClosedWide) — see ASSETS.md.

## Streets, terrain, map

Flat ground plane; road network derived from the region layout (spokes
through the residential districts, ring road, core loop, row streets between
the 44 m house grid rows); streetlights, placeholder cars, rural fences from
the seeded RNG — all built once at scene load, deterministic per machine.
The M1 debug map is now the town map overlay (M): same database ids and live
fullness fade from the sim snapshots, player markers, click-to-ping (light
beam at the building's world position). Map coordinates ARE world
coordinates: db (x, y) == world (x, z), buildings centered on their db point.

## Known coarseness for later milestones

- Buildings are axis-aligned (no rotation toward streets); rotating them
  means rotating spawn points, container transforms, and the proxy — do it
  when the town look matters.
- Interaction requests are not distance-validated host-side yet (trusted
  clients); tighten when gameplay stakes exist.
- Roads are overlay quads with no lot awareness; a bigger town wants a real
  street graph that worldgen and roads share.
