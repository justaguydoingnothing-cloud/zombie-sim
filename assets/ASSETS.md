# Asset Register

**STRICT CONVENTION — READ BEFORE ADDING ANY ASSET.**

Every asset file imported into this project (textures, models, audio, fonts,
anything under `/assets`) MUST get a line in the table below recording:

| filename | source URL | author | license |

**Only CC0 or CC-BY licensed assets are permitted.** This is a commercial
project and license hygiene is enforced from day one. CC-BY assets must have
their attribution line kept here permanently and reproduced in shipped credits.
No CC-BY-SA, no CC-BY-NC, no "free for personal use", no unlicensed rips —
if the license is unclear, the asset does not go in.

Pull requests adding asset files without a corresponding row here get rejected.

Import policy: pull only the models a milestone actually needs, never whole
packs. Milestone 2 note: Kenney's Furniture Kit covered both building modules
and furniture, and its Survival Kit covered barricade/clutter props, so no
Quaternius pieces were needed yet (Quaternius remains the designated fallback
for gaps). Milestone 3 added three Furniture Kit pieces (checkout counters and
a wide shelf gondola) for the commercial interiors — probed via
tools/asset_probe.gd before any template referenced them, per THE GRID LAW.
Milestone 4 added Quaternius' Zombie Apocalypse Kit zombies (CC0 per the pack
page): self-contained animated glTFs (Idle/Walk/Run/Attack/HitReact/Death/
Crawl clips embedded), so the planned Mixamo pipeline was not needed — noted
in DESIGN.md. Each kit folder keeps the kit's own `LICENSE.txt` alongside
the models.

## Register

| filename | source URL | author | license |
|----------|------------|--------|---------|
| kenney_furniture/bathroomCabinet.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/bathroomSink.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/bathtub.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/bedBunk.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/bedDouble.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/bedSingle.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/bookcaseClosedDoors.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/bookcaseClosedWide.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/bookcaseOpen.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/books.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/cabinetBed.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/cabinetBedDrawer.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/cabinetTelevision.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/cardboardBoxClosed.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/cardboardBoxOpen.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/chair.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/chairDesk.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/desk.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/doorway.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/doorwayFront.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/doorwayOpen.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/dryer.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/floorCorner.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/floorFull.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/floorHalf.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/kitchenBar.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/kitchenBarEnd.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/kitchenCabinet.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/kitchenCabinetDrawer.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/kitchenCabinetUpper.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/kitchenFridge.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/kitchenSink.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/kitchenStove.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/lampRoundFloor.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/lampSquareTable.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/loungeChair.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/loungeSofa.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/pottedPlant.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/rugRectangle.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/rugRound.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/sideTableDrawers.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/table.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/tableCoffee.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/televisionModern.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/toilet.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/trashcan.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/wall.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/wallCorner.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/wallDoorway.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/wallDoorwayWide.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/wallHalf.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/wallWindow.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/wallWindowSlide.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| kenney_furniture/washer.glb | https://kenney.nl/assets/furniture-kit | Kenney | CC0 |
| quaternius_zombies/Zombie_Basic.gltf | https://quaternius.com/packs/zombieapocalypsekit.html | Quaternius | CC0 |
| quaternius_zombies/Zombie_Chubby.gltf | https://quaternius.com/packs/zombieapocalypsekit.html | Quaternius | CC0 |
| quaternius_zombies/Zombie_Ribcage.gltf | https://quaternius.com/packs/zombieapocalypsekit.html | Quaternius | CC0 |
| quaternius_zombies/Zombie_Arm.gltf | https://quaternius.com/packs/zombieapocalypsekit.html | Quaternius | CC0 |
| kenney_survival/barrel.glb | https://kenney.nl/assets/survival-kit | Kenney | CC0 |
| kenney_survival/box.glb | https://kenney.nl/assets/survival-kit | Kenney | CC0 |
| kenney_survival/box-large.glb | https://kenney.nl/assets/survival-kit | Kenney | CC0 |
| kenney_survival/box-open.glb | https://kenney.nl/assets/survival-kit | Kenney | CC0 |
| kenney_survival/chest.glb | https://kenney.nl/assets/survival-kit | Kenney | CC0 |
| kenney_survival/resource-planks.glb | https://kenney.nl/assets/survival-kit | Kenney | CC0 |
| decals/urban_decay_atlas_v001.png | original - this project | Codex | project original |
| Environment/Buildings/Pilot_2Story_Wide_2Doors/Source/Original/2Story_Wide_2Doors_Base.blend | https://quaternius.com/packs/ultimatetexturedbuildings.html | Quaternius | CC0 1.0 - verified 2026-07-10; attribution optional but appreciated |
| Environment/Buildings/Pilot_2Story_Wide_2Doors/Export/Pilot_2Story_Wide_2Doors.glb | https://quaternius.com/packs/ultimatetexturedbuildings.html | Quaternius / Codex pipeline derivative | CC0 1.0 - verified 2026-07-10; attribution optional but appreciated |
