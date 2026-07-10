# ART.md — the art and pipeline contract

The standing art-pipeline law, extracted from DESIGN.md into one working
document for the pipeline implementer. DESIGN.md keeps the historical
record; where the two ever disagree, report it — do not pick a winner.
Everything here is LAW unless a section is explicitly marked DIRECTION or
PLACEHOLDER. Authority and territory rules are in /AGENTS.md.

## THE GRID LAW (module conventions — binding for all kits)

- 1 Godot unit = 1 meter.
- One module cell = **2.0 m × 2.0 m**. Cell (cx, cy) covers
  x ∈ [2cx, 2cx+2], z ∈ [2cy, 2cy+2], building-local.
- Walls are 2.0 wide × 2.579 tall × 0.1 thick, origin at the min-x end,
  body spanning +X with thickness on −Z (Kenney's authoring convention).
  Walls sit centered on cell edges; corners resolve by 0.1 × 0.1 overlap.
  One wall-family module (wall / window / doorway variant) per boundary
  edge — the assembler validates this.
- Floor-tile tops define y = 0; the building root sits at −0.1 so houses
  meet the terrain with no step.
- Doorway opening is 0.972 m wide × 2.02 m tall; door leaves nest into
  `wallDoorway` at local x = 0.514.
- Import scale is a PER-KIT decision made from probe numbers, never
  eyeballs: both Kenney kits used so far are authored at half scale and
  import with `nodes/root_scale = 2.0`. (Quaternius' chibi-proportioned
  zombies are the recorded exception: node-scaled in code — 1.3 / 1.1 /
  1.25 — NOT import-scaled, to avoid touching skinned-rig import
  settings.)

## The probe (mandatory, first)

`godot --headless --path . -s tools/asset_probe.gd`

Prints the merged mesh AABB (size and min corner) of every GLB/glTF under
`/assets`. Every new asset is probed BEFORE any template, table, or scene
references it; scale and placement decisions cite the printed numbers.
Off-scale models relative to their own kit (it happens: toilet, bathtub)
get an entry in `ModuleLibrary.MODEL_SCALE` — a per-model correction
factor applied at instantiation — rather than a re-export.

## Collision conventions (as implemented in world/module_library.gd)

- Furniture collision is an AABB-derived `BoxShape3D` matching the model's
  probed local AABB (`ModuleLibrary.make_collision`) — never trimeshes.
- Thin/soft pieces that must not block movement are listed in
  `ModuleLibrary.NO_COLLISION` — currently `rugRectangle`, `rugRound`,
  `books`, `pottedPlant`. (DESIGN.md's M2 prose says "rugs and plants";
  the code table is the authoritative list and also exempts books.)
- Walls/doorways don't use per-model collision: the assembler authors
  explicit collision boxes (and doorway jamb/lintel boxes) from the grid
  law's dimensions. Nav grids rasterize from those same boxes — an asset
  whose visual footprint disagrees with its probed AABB will both collide
  and path wrong. Fix the asset, not the grid.
- New model registrations (`ModuleLibrary.MODELS`, `MODEL_SCALE`,
  `NO_COLLISION`) live in systems territory: request them in your report
  with exact entries (see AGENTS.md, cross-boundary needs).

## Data content rules (templates, plans, catalogs)

Room templates (`data/rooms/*.json`) and floor plans
(`data/floor_plans.json`) are data, not code, and are open territory —
subject to the validators, which are law:

- Furniture slots author FOOTPRINT-CENTER positions, a rotation, a
  presence probability `p`, and an optional container `role`. Role slots
  ignore presence probability — a database container row must always have
  a physical body; if the rolled plan lacks the matching room, binding
  falls back to a hallway storage box.
- Floor-plan room rects must tile the footprint exactly; door edges must
  lie on real room boundaries (exterior doors on exterior edges); every
  room must be BFS-reachable from outside; furniture must fit its room
  (the assembler clamps after scenario jitter and still validates bounds).
- `godot --headless --path . -- --assemble=<ids> --db=<world>` is the
  CI-style gate: any validation issue or non-bit-identical reassembly
  fails it. Run it over buildings using your new/edited content.
- Item catalog additions append to the END of `data/item_catalog.json`
  (ids are assigned by order; insertion re-ids the world). New categories
  need a `category_value` entry in worldgen params — that tuning block is
  systems territory: report it.

## The streaming-law constraint on every asset

Assembled buildings are DISPOSABLE VIEWS: streamed out, they are freed;
streamed back in, they reproduce **bit-identically** from
(database + deterministic plan seeded by world_seed and building_id), and
the acceptance suite hashes the module list to prove it — on host and
client independently. Therefore:

- No asset may carry state. Anything that must persist (door open/closed
  is the canonical example) lives in the database, not the scene.
- Every module must be deterministic to instantiate: no randomness inside
  asset scenes, no self-modifying setup scripts, no time- or
  machine-dependent variation. Variation is the PLANNER's job (it has the
  seeded rng); the asset is a pure function of its file.
- Assembly is budget-sliced across frames (~2.5 ms/frame). Keep per-model
  instantiation cheap: no heavy `_ready` logic, no on-instantiate bakes.
  Disk loads are pre-warmed at scene load (`ModuleLibrary.warm_cache`) —
  a new model missing from the registration table never gets warmed.

## Kit sources and licenses (current)

Full per-file register with URLs: `assets/ASSETS.md` (every asset gets a
row; CC0/CC-BY only; each kit folder keeps its own LICENSE.txt).

- Kenney Furniture Kit — kenney.nl — CC0 (building modules + furniture).
- Kenney Survival Kit — kenney.nl — CC0 (crates, barrels, planks).
- Quaternius Zombie Apocalypse Kit — quaternius.com — CC0 (animated
  zombies, self-contained glTFs with embedded clips).
- (`addons/godot-sqlite` is CODE, MIT — outside the assets regime.)

## Single-story assumption (undesigned territory, not an open canvas)

Every rule above assumes single-story buildings: one floor layer with its
ceiling at wall height (2.579), 2D floor plans, 2D nav rasters, spawn
logic and sight lines at ground level. Multi-floor buildings are
UNDESIGNED — no stairwell modules, no vertical cell convention, no
multi-level nav. Do not import, author, or prototype toward multi-floor
without a design-channel decision; a stair asset in the register implies
promises nothing else in the project keeps.

PRODUCER RULING (2026-07-10): a producer-commissioned two-story pilot
exists on the unmerged branch `pipeline/pilot-2story-wide-2doors` as
REFERENCE MATERIAL ONLY — for art direction, materials, decay layers,
windows/doors, decals, vegetation, story props, and future modular-kit
research. It never merges: monolithic building meshes are incompatible
with the modular assembler (streaming determinism, container binding,
door persistence, nav all depend on the 2 m module system). Multi-floor
remains fenced until a deliberate design-channel decision scopes the
systems work (vertical cells, stairs, multi-level nav, streaming, floor
plans, persistence, planner support).

COMMISSIONED (2026-07-10): SHELL BUILDINGS — the sanctioned use of
whole-building exterior models. Non-enterable building types (gunshop
today; background/dressing structures later) may take a registered
exterior shell model instead of the grey proxy box. Shells are dressing:
no interiors, no containers, no doors, no nav — they render and collide
as a silhouette, nothing more. Pipeline lane supplies probed, registered,
grid-scaled shells (footprint must fit the type's worldgen separation);
the systems hook (a shell-model option on the proxy/unsupported path)
lands with the M7 window. Enterable buildings remain modular-only.

---

## DIRECTION (not yet law): palette and visual identity

Recorded direction for pipeline work, pending ratification:

- Consistent low-poly throughout; new assets stay in the Kenney/Quaternius
  proportion family so kits sit together on one street.
- Visual unity comes from POST-PROCESSING (grading, ambient palette,
  lighting), not per-asset color matching — do not re-tint source models
  to force cohesion.
- Quaternius remains the designated gap-filler when Kenney kits lack a
  piece.

## PLACEHOLDER (not yet law): shared material library & decal atlas

Conventions for a shared material library and a decal atlas (grime, blood,
wear) are being developed by the pipeline implementer. Proposals land in
reports/branches; after producer review they will be ratified into this
document as law. Until then nothing may depend on them.
