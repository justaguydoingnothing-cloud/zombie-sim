# DESIGN.md — Milestone 1: Headless World Simulation

Architectural decisions made during implementation, recorded as they were made.
This document is the "why"; the code is the "what".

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
