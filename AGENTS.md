# AGENTS.md — the implementer contract

Read this first, every session. It is a contract, not a manual. The manuals
are in `/docs`.

## Chain of authority

- This file and the documents under `/docs` (DESIGN.md, ART.md) are LAW,
  written by the project's design authority. No implementer — Claude Code,
  Codex, or any future agent — edits them casually. ART.md's marked
  DIRECTION/PLACEHOLDER sections are drafted by implementers but become law
  only after producer review.
- Implementers do not redesign mechanics, rewrite architecture, or alter
  lore and design decisions. The law documents record decisions, not
  suggestions.
- If a law document appears to contain a technical error, a contradiction,
  or an impossibility: STOP, explain the issue in your report, and wait.
  Do not modify the document. Do not silently work around it — a workaround
  hides the defect from the authority that owns it.

## Directory ownership

**Systems implementer (Claude Code)** — exclusive:
- `/sim` (simulation), `/net` (networking), and systems code under
  `/scenes`.
- Default rule: any path not explicitly opened below belongs to the systems
  implementer (this currently covers `/world`, `/player`, `/tools`
  existing files, and the schema/params under `/data`). Ambiguity is
  resolved by the producer, not by whoever gets there first.

**Pipeline implementer (Codex)** — open territory:
- `/assets` and the asset pipeline (imports, Blender automation).
- Shaders and VFX resources.
- NEW tools under `/tools` that do not touch sim internals
  (`tools/asset_probe.gd` is the pattern: standalone `SceneTree` scripts).
- Data CONTENT under `/data`: room templates (`data/rooms/*.json`), floor
  plans (`data/floor_plans.json`), catalog entries — always subject to the
  existing validators (`--assemble` must pass; worldgen must still seed).
  The pipeline implementer never touches `data/schema.sql` or the tuning
  block of `data/worldgen_params.json`.
- The pipeline implementer never touches simulation or networking code.

**Cross-boundary needs are reported, not implemented.** If pipeline work
needs a hook in systems territory (e.g. a new model registered in
`world/module_library.gd`'s tables, a new op type in the assembler), the
need goes in the report with exact requested entries; the owning
implementer lands it. The reverse applies equally.

## Universal rules (all implementers, Claude Code included)

1. **Assets.** Every imported asset is probed with
   `godot --headless --path . -s tools/asset_probe.gd`
   BEFORE anything references it (conventions are decided from printed
   AABBs, not eyeballs), and gets its row in `assets/ASSETS.md`:
   filename | source URL | author | license. **CC0 or CC-BY only** — this
   is a commercial project; unclear license means the asset does not go in.
   Import only the models needed, never whole packs.
2. **Branches.** All work happens on branches. The producer merges. No
   direct commits to the default branch.
3. **No merge with a red battery.** The four regression batteries, by name
   (all run as `godot --headless --path . -- <args>`; generate a fresh
   world per battery — sessions save state):
   - **M1 world battery** — determinism + conservation:
     `--gen --seed=N --db=user://worlds/reg.db`, then `--run-days=30`
     twice from identical seeds → `--dump-hash` outputs must match;
     `--dump-totals` (held + consumed) must equal generation;
     `--zombie-audit` must hold.
   - **M2 building battery** — `--assemble=<ids>` (clean validation,
     bit-identical reassembly), `--loot-test=<building>`.
   - **M3 streaming battery** — `--town-walk-test --from=x,z --to=x,z
     --no-zombies` (arrived, zero late assemblies),
     `--town-door-test=<building>` (state survives stream-out).
   - **M4 zombie battery** — `--z-stealth`, `--z-noise`, `--z-combat`,
     `--z-grab`, `--z-horde`, `--z-telegraph` on a fresh 30-day world,
     then `--zombie-audit`.
   The M5 body battery (`--z-pursuit`, `--z-attack`, `--body-treat-test`,
   `--firearm-test`, `--wound-infection-test`, `--bite-chain-test`,
   `--bite-fail-test`, `--amputate-test`, `--fever-ambiguity`) joined the
   gate when M5 landed; each milestone's acceptance becomes the next
   milestone's regression.

## Session start

1. Read this file.
2. Systems lane: `docs/DESIGN.md` end to end. Pipeline lane: `docs/ART.md`
   in full, plus DESIGN.md's milestone sections touching your work.
3. Check `assets/ASSETS.md` conventions before any import.
4. Work your lane, report cross-boundary needs, leave the laws unedited.
