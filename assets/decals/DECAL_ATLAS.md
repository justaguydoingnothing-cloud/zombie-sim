# DRAFT - Decal Atlas Working Convention

Status: working draft, not law.

This document records the current pipeline convention for shared decal atlases. It follows the placeholder direction in `docs/ART.md` but remains provisional until the design channel ratifies it.

## Current Atlas

| Atlas | Resolution | Source | Intended use |
|---|---:|---|---|
| `urban_decay_atlas_v001.png` | 512 x 512 | original - this project | Small test atlas for grime, cracks, blood, moss, and wear decals on new assets |

## Slot Groups

| Group | Region | Category | Status |
|---|---|---|---|
| A | upper-left | grime, dirt, water staining | active |
| B | upper-middle | cracks, chipped edges, wall wear | active |
| C | upper-right | blood, drag marks, handprints | active |
| D | middle-left | posters, notices, signage | reserved empty |
| E | middle/right | moss, plant stains, outdoor buildup | active |
| F | lower band | barricade wear, tape, scuffs | active |

Category D is intentionally reserved and empty. Posters, notices, signage, and written lore text come from the design channel.

## Naming Convention

Use stable resource names:

```text
decal_<category>_<description>_<size>
```

Examples:

```text
decal_grime_window_drip_128
decal_wear_corner_chip_128
decal_blood_handprint_128
decal_moss_foundation_128
decal_scuff_barricade_128
```

## Use Rules

- Decals are visual layers only. They do not store gameplay state.
- Procedural placement must be deterministic.
- Do not use this atlas to re-material existing imported models yet.
- Existing runtime behavior that depends on embedded materials, zombie tinting, or interaction highlights must remain untouched.
- If an existing model needs decal placement through `BuildingAssembler` or `ModuleLibrary`, report the exact system hook needed instead of changing systems code.
- Any added texture atlas must be registered in `assets/ASSETS.md`.

