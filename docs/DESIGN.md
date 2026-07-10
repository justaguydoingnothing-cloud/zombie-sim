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
  instance â€” there is nothing to accidentally run.
- The debug map never reads `SimWorld`. It renders from `Net.world_view`
  (see below), so no rendering code can grow a host-only dependency.

## Layout

```
/sim      simulation: SimClock (autoload), SimWorld, WorldGenerator, SimDB,
          scavenger/noise/horde/raid systems â€” pure logic, RefCounted
/data     schema.sql, item_catalog.json, worldgen_params.json
/net      NetworkManager (autoload "Net"), WorldView
/scenes   main_menu, debug_map
/assets   empty except ASSETS.md (license register, CC0/CC-BY only)
/docs     this file
/tools    CliRunner (autoload) â€” headless automation; dev tooling, not sim
```

`/tools` is an addition to the mandated layout: the acceptance harness needed a
headless CLI entry point and that is neither sim, net, nor scene code.

## Tick pipeline

One tick = 10 in-game minutes; 144 ticks per day. `SimWorld.advance_tick()`
runs, in order: **groups act â†’ noise propagates â†’ hordes behave â†’ (daily)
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
  ...), so save â†’ reload resumes tick-for-tick identically. The acceptance
  test verifies this by hashing all tables after two continuation paths.

## Conservation

Items move; they are never created or destroyed after worldgen. The single
mutation primitive is `SimWorld.transfer_item(from_inv, to_inv, ...)`; loot,
raids, and group elimination all go through it. **Deliberate consequence: no
food consumption this milestone** â€” consuming items would break the exact-
conservation acceptance check. Desperation is therefore driven by *acquisition
failure* (low stocks relative to target, failed scavenging trips, lost raids),
not by hunger ticking down. Consumption arrives in a later milestone together
with a ledgered "destroyed items" account so conservation stays auditable.

Zombies are conserved the same way as a continuous quantity: ambient regional
density â‡„ drifters attached to noise events â‡„ horde sizes. Nothing spawns from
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
  victor. Raids are loud â€” hordes respond.

## Scarcity tuning (found empirically during the acceptance run)

Three tuning decisions were needed before raids actually emerged, all
consequences of "no consumption yet":

1. **Someone must want more than exists.** With modest stock targets every
   group fills up and the world goes static. Food loot is therefore seeded at
   roughly 60% of the groups' combined appetite (capped targets for
   scavengers/family at 12â€“14 days of buffer, uncapped hoarding for
   opportunists and for anyone past 0.6 desperation).
2. **Relief only at target.** Groups relax (desperation decays) only at or
   above their archetype's target buffer; below 60% of it they take daily
   pressure, in between only failed trips push them. A flat "content above N
   days" threshold just parked everyone in a dead zone.
3. **Raids reset the attacker's nerve.** Win or lose, a raid multiplies the
   attacker's desperation way down so it has to rebuild over days. Without
   this, a beaten group re-attacked the same defender every few hours until
   wiped, and the whole town annihilated itself by day 7. With it, 30 days
   produced ~20 raids and 4 eliminations â€” brutal, but a society.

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
code rather than authored in `.tscn` â€” less merge-prone and this is
throwaway-grade chrome, not game UI.

## Third-party

- `godot-sqlite` (2shady4u) v4.7, MIT â€” GDExtension checked in under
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
the same SimWorld methods directly â€” one write path, two transports, exactly
like the debug map's inspect flow.

Player actions mutate state outside `advance_tick` and consume no rng, so
they are external inputs like a client joining: the sim's tick-for-tick
determinism contract is untouched. `player_inventory` joined the conservation
check; the item pool is still exactly conserved across containers + groups +
players.

## THE GRID LAW (module conventions â€” binding for all future kits)

- 1 Godot unit = 1 meter.
- Every Kenney kit piece imports with `nodes/root_scale = 2.0` (both kits used
  so far are authored at half scale; the probe tool `tools/asset_probe.gd`
  prints real AABBs â€” decide from numbers, not eyeballs).
- One module cell = **2.0 m Ã— 2.0 m**. Cell (cx, cy) covers xâˆˆ[2cx, 2cx+2],
  zâˆˆ[2cy, 2cy+2]. Walls are 2.0 wide Ã— 2.579 tall Ã— 0.1 thick, origin at the
  min-x end, body spanning +X with thickness on âˆ’Z (Kenney's convention);
  walls sit centered on cell edges, corners resolve by 0.1Ã—0.1 overlap.
- Floor-tile tops define y=0 (the building root sits at âˆ’0.1) so the house
  meets the terrain with no step.
- Doorway opening is 0.972 m wide Ã— 2.02 m tall; doorway leaves nest into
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
(world_seed, building_id) â€” same building id, same house, on host and client,
verified by sorted-module-list SHA256 in the acceptance pass.

Container binding: each database container row binds to exactly one physical
prop via slot roles (pantry â†’ kitchen drawer unit, bathroom_cabinet â†’ mirror
cabinet, garage â†’ storage box). Role slots ignore presence probability â€” a
db row must always have a body. If the rolled plan lacks the matching room,
the container falls back to a storage box in the hallway. Unbound "container-
looking" furniture is plain dressing, deliberately not interactable â€” the
only openable things are real database rows.

Scenarios (intact/evacuated/barricaded/looted) are a dressing modifier pass:
door start-states, plank props over windows, clutter boxes, disturbance
jitter. Lesson learned: **clamp after jitter** â€” early versions shoved beds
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
â€” never whole packs â€” and each has its ASSETS.md line. Collisions are
AABB-derived boxes, not trimeshes; rugs and plants get none.

# Milestone 3: The Town Streams In

## The streaming law

The database remains the only authority; streamed geometry is a DISPOSABLE
VIEW of it. Nothing is ever saved from a building's physical form â€” when it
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
container bindings, door defaults + db overrides, validation, hash â€” no
nodes) plus begin_build/build_step(budget_usec) which instantiates the plan's
op list sliceable across frames. assemble() wraps both for M2 compatibility.
Buildings under construction live in the tree and grow piece by piece â€” this
spreads enter-tree cost and visually reads as scaffolding-up at distance.
The geometry hash is structural (module list + scenario), deliberately
excluding door open/closed, which is runtime state.

## Streaming machinery

Per machine, StreamingManager streams the LOCAL player's bubble: proxy
(footprint box + roof slab, no collision) inside load radius 120 m, full
assembly inside 70 m, dissolve outside 160 m (the 40 m gap is hysteresis).
The host additionally computes every client's bubble from synced player
positions and issues/withdraws assembly manifests â€” the M2 manifest pipeline
generalized. The assembly queue is sorted by distance every refresh (0.25 s)
so the building being walked at finishes first; the budget is 2.5 ms of
assembly work per frame (tuning: stream_frame_budget_ms). Sprinting at 6 m/s
gives ~10 s inside the 70 m band to finish a ~250-op building that needs
~10-40 budgeted frames â€” margin is an order of magnitude. Instrumented: the
overlay reports streamed counts, queue depth, per-frame assembly cost, worst
frame, over-budget frames, and "late assemblies" (player within 6 m of an
unfinished building â€” acceptance requires zero).

The M2 multiplayer traps are handled by design in the streaming flow:
manifests only flow hostâ†’client (no spawner), building-scoped sync (doors)
is gated on a per-building readiness handshake (client reports each finished
assembly; host fans door updates only to ready peers), and door state races
during the build window are closed by re-applying live manifest/db states at
assembly completion. Gunshops have no floor plan yet and stay permanent
proxies (unsupported-type path).

## Commercial types

Supermarket (10x7 cells: sales floor with ten gondola shelves, checkout
lanes, stockroom), pharmacy (6x5: shelf floor + counter room with two
back-shelves), gas station (5x4: kiosk shop + storage). M1's container
profiles mapped cleanly â€” shelf/shelf/store_shelf role slots outnumber the
worldgen container counts, so no worldgen loot changes were needed. What DID
change in worldgen: minimum physical separation (34 m commercial, 26 m rural)
because M3 makes footprints real â€” this alters world seeding from M1/M2
worlds. Three new probed kit pieces (kitchenBar, kitchenBarEnd,
bookcaseClosedWide) â€” see ASSETS.md.

## Streets, terrain, map

Flat ground plane; road network derived from the region layout (spokes
through the residential districts, ring road, core loop, row streets between
the 44 m house grid rows); streetlights, placeholder cars, rural fences from
the seeded RNG â€” all built once at scene load, deterministic per machine.
The M1 debug map is now the town map overlay (M): same database ids and live
fullness fade from the sim snapshots, player markers, click-to-ping (light
beam at the building's world position). Map coordinates ARE world
coordinates: db (x, y) == world (x, z), buildings centered on their db point.

## Known coarseness for later milestones

- Buildings are axis-aligned (no rotation toward streets); rotating them
  means rotating spawn points, container transforms, and the proxy â€” do it
  when the town look matters.
- Interaction requests are not distance-validated host-side yet (trusted
  clients); tighten when gameplay stakes exist.
- Roads are overlay quads with no lot awareness; a bigger town wants a real
  street graph that worldgen and roads share.

# Milestone 4: The Dead Get Bodies

## The embodiment law (mirrors the streaming law)

The sim's counts are the only authority on how many zombies exist. Embodied
zombies are counts temporarily living outside SimWorld's fields as
CharacterBody3D bodies: embodiment draws down regional density / horde size
(never fractionally â€” partial draws return immediately), dissolution folds
survivors back, kills decrement permanently with an event-log row and the
zombies_killed counter. The conservation identity, checked at runtime by
ZombieDirector.audit() and headless by --zombie-audit:

    ambient + hordes + drifters + embodied == initial_zombies - zombies_killed

FOLDING RULE: dissolved survivors return to their source horde if it still
exists, else to the region nearest their position. Positions are forgotten;
counts never are. Embodiment radius (45 m) sits inside the building
full-assembly radius (70 m) and spawns respect a 25 m minimum player distance
plus a view-cone rejection, so zombies never pop in visibly.

Caps: 70 embodied globally, 60 from any one horde, 12 ambient per player.
A mega-horde (M1 runs produce 300+) embodies its cap and holds the remainder
abstract at the horde entity; every embodied death frees a slot the next
director tick (0.5 s) refills â€” the feed-in rule. Measured: embodied pinned
at exactly 70 through a 310-horde encounter with kills mid-stream.

## Perception, noise, and the two-tier noise model

Sight: forward cone (130Â°, 28 m) scaled by target profile (crouch 0.4,
sprint 1.5) and light â€” a deliberately simple model (day/night from the sim
clock 06:00â€“20:00, flat 0.7 interior factor); a real lighting query is later
work. A LOS ray runs only inside the cone. SIGHTING NEEDS TWO CONSECUTIVE
PERCEPTION TICKS (0.25 s apart) to start a chase; the first glimpse turns
the head (investigate). That reaction window is what makes careful movement
survivable. Perception is staggered per-zombie across frames and runs only
in the near tier (< 50 m from a player); far-tier bodies drift without
raycasts or collision.

Noise is two-tier by design. MICRO-NOISES (NoiseBus, host memory, meter
radii, ~1 s TTL) are what embodied AI hears and what feeds the players'
hearing indicator. LOUD DISCRETE EVENTS (doors, forced entry, melee, shoves,
chase shrieks, future gunfire) additionally enter the M1 sim pipeline via
SimWorld.emit_noise with scavenger-scale magnitudes, plus rate-limited
bursts for sustained sprinting â€” so a noisy player is indistinguishable from
a noisy scavenger group to the abstract sim (verified: a sprint-and-slam
session pulled ~100 zombies out of the mega-horde into district ambient
through the ordinary noise propagation). Footsteps are derived HOST-SIDE
from observed synced motion â€” clients are never trusted to report their own
noise. Escalation runs only through noise: a chasing zombie's shriek is a
noise event other zombies investigate; there is no direct alert channel.

## Telegraphing as law (standing rule)

A zombie must be audible before it is visible: idle vocals every 6â€“14 s
(8â€“12 m radius), door/wall bumps, and chase shrieks all emit micro-noises,
and the HUD hearing indicator (direction ticks, distance-attenuated) renders
them. A player moving carefully should essentially never be surprised by a
zombie the sound design would have revealed â€” THE ANTI-UNFAIR-DEATH
PRINCIPLE FOR THE WHOLE GAME. Current debt: the indicator is the audio
channel's mechanical stand-in; actual audio assets areæœª sourced (noted, to
be paid when sound design starts).

## Combat and placeholder states

Three verbs: sneak (profile + near-silent footsteps), shove (staggers one
zombie, modest noise, no damage, no cost), crowbar melee (real catalog item
acquired as loot; 0.45 s wind-up resolved host-side, 1.9 m reach, 3 hits,
0.9 s recovery, heavy noise per impact). All host-validated; corpses are
cosmetic and despawn after 20 s. Grabs: contact-range latch locks movement;
struggle = mash (4 presses + 3 per extra zombie, 6 s window); 3+ latched or
window expiry = downed (immobile, camera alive). Co-op revive = 3 s hold in
range. Solo/timeout = PLACEHOLDER respawn at town spawn with inventory
intact â€” explicitly temporary; real death rules are a later-milestone design
decision. No health values anywhere; the whole system is state-based. Found
during acceptance: a grabbing zombie's own perception could overwrite its
grab state 0.25 s after latching â€” perception is now suppressed in
grabbing/staggered states.

## Distance validation (M3 bite-list item, closed)

Host rejects container/door interactions beyond 22 m from the requester's
building (building-center distance â€” loose because the host may not have
that geometry assembled; exact container transforms would need plan data)
and revives beyond 3 m, logging security event rows. Client positions come
from their synced bodies. Remaining trust: movement itself and struggle
cadence are client-driven (documented, acceptable until anticheat matters).

## Assets and animation debt

Quaternius Zombie Apocalypse Kit (CC0): three body variants (Basic, Chubby,
and the Ribcage crawler, which uses its Crawl clip as a slow third silhouette)
with embedded clips (Idle/Walk/Run/Idle_Attack/HitReact/Death/Crawl) in
self-contained glTFs, per-zombie albedo tint so crowds don't clone. THE
MIXAMO PIPELINE WAS NOT USED: Mixamo requires interactive Adobe
authentication (unusable in this pipeline), and the bundled CC0 clips cover
every state with cleaner provenance anyway. First-person melee is a
procedural viewmodel tween (two boxes and a rotation arc), not a rigged arm
â€” acknowledged debt, spend real animation time only when combat feel becomes
the milestone. Chibi-proportioned models are node-scaled (1.3/1.1/1.25), not
import-scaled, to avoid touching skinned-rig import settings.

## Performance envelope (measured, headless)

AI budget target 2 ms/frame: at 70 embodied â€” ai updates ~28/frame,
perception ~1.8 raycast checks/frame (stagger works), worst frame 6.9 ms
including everything. Zombie sync at 10 Hz with client-side yaw lerp.
What will bite in M5: straight-line-plus-detour movement has no real
pathfinding (fine outdoors, clumsy indoors once zombies must hunt through
rooms); firearms need a third noise magnitude tier plus muzzle raycasts
inside the same budget; injuries/infection will want per-zombie attack
resolution rather than the binary grab; and the director's O(zombies x
players) scans plus O(buildings) interior queries want spatial hashing
before either population grows.

# Milestone 5: The Body

## THE SECRECY LAW (the milestone's soul, and a standing rule)

A bite's consequence exists ONLY on the host. The `infection_state` table is
never replicated to any client -- including the bitten player's own. The
mechanical enforcement is layered:

- `BodySystem` is the single producer of everything a client may learn about
  a body: `effects()` (multipliers for the owner), `appearance()` (visible
  symptoms for everyone), `examine_text()` (self-examine prose). Each speaks
  strictly in symptoms; the strain feeds the SAME `fever` channel the
  mundane wound infection feeds, so the payloads are indistinguishable by
  construction, not by discipline.
- The replicated event-log tail filters out `body` and `infection` rows
  (they exist in the database for forensics/acceptance SQL only).
- Examine never names an infection: both kinds surface as the same "the
  wound looks angry" line. Antibiotics consume, report the same sentence
  either way, and cure only the mundane kind -- the fever breaking (or not)
  days later is the only answer anyone gets.
- Verified mechanically: the acceptance probe joins with a capture hook on
  every authority-to-client RPC (`Net.capture`), gets bitten, and greps
  every byte received for infection tokens (none) while confirming the
  symptoms DID arrive; it also walks its own scene tree for
  infection-smelling properties. Synchronizer property lists are
  code-authored constants (position/rotation/pitch/crouch/sprint/downed),
  audited by reading.

## Pathfinding: plan-derived nav grids (the noted choice)

The mandate allowed precomputed nav data if runtime baking couldn't fit the
streaming budget. We went further: NavigationServer baking was rejected
outright, because the deterministic plan already IS walkability truth. The
same colbox/furniture/door ops that author collision boxes are rasterized
into a 0.5 m grid per building at assembly time (microseconds, inside the
existing budgeted plan step -- no template precomputation needed since exact
per-building grids are this cheap), plus one 3 m town grid with conservative
per-type footprints blocked. A* with octile heuristic, no corner cutting,
LOS string-pulling; supercover line-of-sight for "is the straight line
clear". Nav and physics can never disagree because they compile from the
same ops.

- HOST-ONLY: zombies are the only consumers; clients hold no nav data.
  Indoor grids follow the host's assembly bubble (registered on
  building-full, freed on dissolve). Zombies near remote players whose
  buildings the host hasn't assembled fall back to M4 straight-line -- the
  host lacks that geometry anyway (pre-existing coarseness, still noted).
- Doors are a dynamic cell layer: closed = impassable (zombies can't work
  handles); toggles flip cells live. A chase that needs a closed door routes
  to it and bumps -- the thumping is the telegraphed feedback, not a bug.
- Indoor/outdoor stitching goes through exterior doors only, picking the
  door that minimizes the two-leg detour, preferring open leaves.
- Budget: 4 path requests per frame, per-zombie repath cooldown 0.5 s,
  partial paths toward the closest approach on expansion-cap hits. Measured
  in the pursuit acceptance: worst path 1.8 ms, typical 0.1-0.8 ms, well
  under the AI budget alongside everything else.
- Search now sweeps THROUGH the space: last-seen position first, then
  random walkable points around it (rooms when indoors). A searching zombie
  ignores faint noises (sight still upgrades to chase) -- and no zombie
  investigates its own bumps anymore (micro-noises carry a source id).

## Attack resolution (the grab binary is gone)

Each zombie in contact range rolls a hidden host-side d20 per attempt on a
1.3-2.1 s cooldown. Modifiers: target sprinting -3 / moving -1 / still +1,
mid-swing +2, +1 per extra zombie in contact (cap +4), grabbed +4, downed
+6, plus the target's fever level. Margin bands over 11: miss / shove-off
(stumble, no wound; sprint-stumbles can sprain an ankle) / scratch /
laceration / and at 9+ a grab latch -- or, ONLY while the target is grabbed
or downed, a 30% bite. Wound locations roll weighted tables (arms lead
standing, legs lead against crawlers). Grabs persist as a struggle state but
no longer count toward downed.

TRAUMA replaces three-grabs: shove-off 4, scratch 8, laceration 16, bite 30,
amputation 70, bleeding drains ~0.9/s per severity; downed at 100. It decays
3/s when no zombie is within 14 m, 0.8/s otherwise; painkillers multiply
accumulation by 0.35 for 90 s. A pile still downs fast through sheer attack
volume (~12 trauma per attempt at full pack bonus). Tuning intent, verified
in acceptance: one scratch is a warning (8 trauma, sev-1 wound), a
laceration is a real problem (16 + bleeding + a movement/arm penalty), and
fighting on wounded is a spiral (fever raises attack rolls against you,
bleeding eats your trauma headroom, leg wounds close the sprint escape).

## The condition stack

`player_conditions` (player, location, condition, severity 1-3, tick,
treated). Locations: head/torso/L-R arm/L-R leg (+ the pseudo-location
"body" for fever). Effects aggregate in `BodySystem.effects()`: legs -7%
speed per severity and sprint gated at 2+; arms +15% melee wind-up, +sway,
+25% self-treatment time per severity; splinted fractures/sprains count as
severity 1 (stabilized, not healed). Two clocks by design: combat trauma and
bleeding drain are real-time in the director (session shock, not persisted);
infection rolls, fever development, and natural healing are per-sim-day
inside `advance_tick`, consuming `world.rng` deterministically (players
sorted, conditions in insertion order) so fast-forward drives them and
save/reload replays them. Combat rolls use the director's rng -- player
actions still consume no sim rng (M2 law intact). Untreated scratches roll
22%/day and lacerations 38%/day for mundane `wound_infection`; disinfectant
(early) marks wounds treated so the roll never happens; antibiotics (late)
cure it. Infected wounds don't heal until cured.

## The infection chain

Bite -> immediate hidden establishment roll (72%; surviving the bite's
consequence is meaningfully possible) recorded host-only. Established chains
roll 55%/day (starting the day after the bite) to advance a stage:
1 = warm (fever 1), 2 = sweat/pallor visible on the model + appetite loss,
3 = heavy distortion + stumbles, 4 = terminal collapse (downed, short timer,
placeholder death). Expected span ~7 in-game days, observed 4-9 across
seeds -- no two clocks identical. Stages surface exclusively through the
fever channel, appearance flags, and impressions that read identically to a
mundane infection through stage 2. Amputation: within 30 ticks (5 in-game
hours) of a limb bite, severing the limb (a machete in the cutter's hands --
your own or a partner's) gives an 80% chance the chain never establishes,
at the cost of 70 trauma (usually downing), a bleeding stump, and a
permanent `amputation` condition. The client never picks the limb -- it
doesn't hold the condition truth; the host picks the freshest windowed bite.
NOTE the timescale tension: sim days are 2.4 real minutes at 1x, so the
chain plays out over ~15-25 real minutes. Fine for the prototype; a later
milestone may re-map tick length near players.

## Treatment and the consumption ledger

Bandages stop bleeding; disinfectant treats fresh wounds; splints stabilize
fractures/sprains; painkillers suppress trauma (director buff); antibiotics
cure the mundane infection and -- deliberately, silently -- do nothing to
the strain. First-aid kits act as bandage+disinfectant+splint. Treatment is
a client-side hold (4 s self, 2.5 s co-op, stretched by the TREATER's arm
conditions) with host validation of range/items/conditions and a rate limit;
hold cadence remains client-trusted like struggle mashing (documented M4
trust posture). Medicine comes from the treater's inventory -- co-op
medicine is genuinely better: faster hold AND your packmate's supplies.

CONSERVATION EVOLVED: `SimWorld.consume_item` is the only door out of the
world -- it decrements an inventory and appends a `consumption_log` row
(tick, owner, item, qty, reason) in the same call. The identity is now
containers + groups + players + logged consumption == generation, exact;
`--dump-totals` reports held/consumed/sum. Scavenger groups don't consume
yet (that arrives with the needs system) but the ledger is the pattern.
Firearm rounds go through the same door (reason "gunshot").

## Firearms

One pistol. The magazine is session pacing only (12 rounds, 2.2 s reload):
rounds stay in the owner's inventory and are consumed per shot, so
conservation never sees a magazine (a saved world forgets chambered state --
you reload on session start; noted, acceptable). Host resolves a raycast
from the synced head (yaw + replicated pitch); players are excluded -- no
friendly fire this milestone. Hit height picks the outcome: head decisive
(kill), torso two hits' worth (drops the wounded, staggers the fresh), limb
one hit + stagger. THE NOISE: sim magnitude 150 -- above raids (130), the
previous loudest thing -- with a 140 m micro radius so every embodied zombie
hears it; it enters the same M1 pipeline as every other loud event, and the
acceptance run shows a horde retargeting onto the shot. Firing in town is a
decision about the next ten minutes.

## Diegetic feedback channels (the binding rule, written down)

No bars, numbers, or status icons for anything body-related. Every current
and future condition uses exactly these channels:

1. FIRST-PERSON SCREEN: full-screen shader -- trauma = vignette +
   desaturation with a pulse (the heartbeat's visual stand-in), bleeding =
   blood creep at the edges; fever = camera sway (roll/pitch oscillation).
2. AUDIO: fever muffles the hearing indicator (quiet pings drop, the rest
   dim). Real audio assets remain the M4 debt; the indicator stays the
   mechanical stand-in for both channels.
3. ANIMATION (visible to others): pallor drains the body color, sweat adds
   sheen, leg trouble is a hitching bob, late fever stumbles -- broadcast as
   symptom flags (`appearance`), applied by every client to the matching
   body. Co-op suspicion needs no UI.
4. IMPRESSIONS: short second-person text on STATE CHANGES only ("You feel
   warm. Probably nothing."), so they repeat rarely by construction.
5. SELF-EXAMINE (hold X): host-composed prose of what the character can
   perceive -- wounds, dressings, "the wound looks angry", fever -- never
   sources, never numbers, never the infection truth.

## Debts and trust notes carried forward

- Player bodies are still debug capsules: guard-arm posture and limp read as
  tint/bob/stumble on a capsule. Real character models will inherit the
  appearance flags as animation drivers.
- Client-trusted: movement (and thus condition speed multipliers), struggle
  cadence, treatment hold cadence. Host-validated: range, items, conditions,
  rate limits, all rolls, all outcomes.
- No friendly fire; no suppressors; one gun tier by design this milestone.
- `debug_spawn_interior` leaked a fractional draw when a region ran dry
  (M4 bug, found by the M5 conservation gate) -- fixed; the helper now taps
  the deepest pool.

## What M6 (needs) will want from this architecture

Hunger/thirst/sleep/temperature/morale slot in as body-layer state with the
same shape: per-player rows progressed by `advance_tick` on the
deterministic rng, effects merged into `BodySystem.effects()`, surfaced only
through the five channels, satisfied by `consume_item` (the ledger already
distinguishes reasons -- "meal" sits next to "treatment" and "gunshot").
Group consumption uses the same call with `group:N` owners. Sleep and
temperature will want the day/night and interior flags the sight model
already reads; morale will want the event log it already writes.

# Milestone 5.5: Governance

A second implementer joined the project: an OpenAI Codex instance working
the pipeline lanes (asset pipeline, Blender automation, shaders/VFX, editor
tooling, data content under the existing validators). It never touches
simulation or networking code.

Two law documents were created to formalize rules that already governed
the work: **/AGENTS.md** (the implementer contract — chain of authority,
directory ownership, the universal rules: probe-then-register for every
asset, CC0/CC-BY only, branch-and-producer-merges, no merge with a red
regression battery) and **docs/ART.md** (the art and pipeline contract —
THE GRID LAW and module conventions extracted from this journal into one
working document, plus DIRECTION/PLACEHOLDER sections that become law only
after producer review).

Directory ownership: /sim, /net, and systems code under /scenes are the
systems implementer's (Claude Code) exclusively; /assets, shaders, new
non-sim tools, and data content are the pipeline implementer's; anything
unlisted defaults to systems; cross-boundary needs are REPORTED, not
implemented. Design authority remains with the design channel — this
journal records decisions, implementers execute them, and an apparent
error in a law document is reported, never patched or worked around.
