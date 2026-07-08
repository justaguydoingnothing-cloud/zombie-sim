class_name ModuleLibrary
extends RefCounted
## Catalog of building-kit pieces and the scale/collision conventions they
## share. THE GRID LAW (see DESIGN.md): 1 Godot unit = 1 meter; every kit
## piece imports at root_scale 2.0; one module cell = 2.0 x 2.0 m; walls are
## 2.0 wide x 2.579 tall x 0.1 thick with their origin at the min-x end,
## spanning +X and thickness -Z (Kenney's authoring convention).

const CELL := 2.0
const WALL_HEIGHT := 2.579
const WALL_THICKNESS := 0.1
const DOOR_OPENING_WIDTH := 0.972   # doorway.glb outer frame width after x2
const DOOR_HEIGHT := 2.02

const MODELS := {
	# structure
	"wall": "res://assets/kenney_furniture/wall.glb",
	"wallDoorway": "res://assets/kenney_furniture/wallDoorway.glb",
	"wallDoorwayWide": "res://assets/kenney_furniture/wallDoorwayWide.glb",
	"wallWindow": "res://assets/kenney_furniture/wallWindow.glb",
	"wallWindowSlide": "res://assets/kenney_furniture/wallWindowSlide.glb",
	"wallHalf": "res://assets/kenney_furniture/wallHalf.glb",
	"floorFull": "res://assets/kenney_furniture/floorFull.glb",
	"doorway": "res://assets/kenney_furniture/doorway.glb",
	"doorwayFront": "res://assets/kenney_furniture/doorwayFront.glb",
	"doorwayOpen": "res://assets/kenney_furniture/doorwayOpen.glb",
	# furniture / props
	"bedSingle": "res://assets/kenney_furniture/bedSingle.glb",
	"bedDouble": "res://assets/kenney_furniture/bedDouble.glb",
	"bedBunk": "res://assets/kenney_furniture/bedBunk.glb",
	"cabinetBed": "res://assets/kenney_furniture/cabinetBed.glb",
	"cabinetBedDrawer": "res://assets/kenney_furniture/cabinetBedDrawer.glb",
	"sideTableDrawers": "res://assets/kenney_furniture/sideTableDrawers.glb",
	"bookcaseClosedDoors": "res://assets/kenney_furniture/bookcaseClosedDoors.glb",
	"bookcaseOpen": "res://assets/kenney_furniture/bookcaseOpen.glb",
	"books": "res://assets/kenney_furniture/books.glb",
	"kitchenBar": "res://assets/kenney_furniture/kitchenBar.glb",
	"kitchenBarEnd": "res://assets/kenney_furniture/kitchenBarEnd.glb",
	"bookcaseClosedWide": "res://assets/kenney_furniture/bookcaseClosedWide.glb",
	"kitchenCabinet": "res://assets/kenney_furniture/kitchenCabinet.glb",
	"kitchenCabinetDrawer": "res://assets/kenney_furniture/kitchenCabinetDrawer.glb",
	"kitchenCabinetUpper": "res://assets/kenney_furniture/kitchenCabinetUpper.glb",
	"kitchenFridge": "res://assets/kenney_furniture/kitchenFridge.glb",
	"kitchenSink": "res://assets/kenney_furniture/kitchenSink.glb",
	"kitchenStove": "res://assets/kenney_furniture/kitchenStove.glb",
	"bathroomCabinet": "res://assets/kenney_furniture/bathroomCabinet.glb",
	"bathroomSink": "res://assets/kenney_furniture/bathroomSink.glb",
	"toilet": "res://assets/kenney_furniture/toilet.glb",
	"bathtub": "res://assets/kenney_furniture/bathtub.glb",
	"loungeSofa": "res://assets/kenney_furniture/loungeSofa.glb",
	"loungeChair": "res://assets/kenney_furniture/loungeChair.glb",
	"tableCoffee": "res://assets/kenney_furniture/tableCoffee.glb",
	"table": "res://assets/kenney_furniture/table.glb",
	"chair": "res://assets/kenney_furniture/chair.glb",
	"chairDesk": "res://assets/kenney_furniture/chairDesk.glb",
	"desk": "res://assets/kenney_furniture/desk.glb",
	"televisionModern": "res://assets/kenney_furniture/televisionModern.glb",
	"cabinetTelevision": "res://assets/kenney_furniture/cabinetTelevision.glb",
	"lampRoundFloor": "res://assets/kenney_furniture/lampRoundFloor.glb",
	"lampSquareTable": "res://assets/kenney_furniture/lampSquareTable.glb",
	"rugRectangle": "res://assets/kenney_furniture/rugRectangle.glb",
	"rugRound": "res://assets/kenney_furniture/rugRound.glb",
	"washer": "res://assets/kenney_furniture/washer.glb",
	"dryer": "res://assets/kenney_furniture/dryer.glb",
	"trashcan": "res://assets/kenney_furniture/trashcan.glb",
	"cardboardBoxClosed": "res://assets/kenney_furniture/cardboardBoxClosed.glb",
	"cardboardBoxOpen": "res://assets/kenney_furniture/cardboardBoxOpen.glb",
	"pottedPlant": "res://assets/kenney_furniture/pottedPlant.glb",
	"box": "res://assets/kenney_survival/box.glb",
	"box-large": "res://assets/kenney_survival/box-large.glb",
	"box-open": "res://assets/kenney_survival/box-open.glb",
	"barrel": "res://assets/kenney_survival/barrel.glb",
	"chest": "res://assets/kenney_survival/chest.glb",
	"resource-planks": "res://assets/kenney_survival/resource-planks.glb",
}

## A couple of Kenney models are authored at an odd scale relative to the
## rest of the kit; these factors bring them back to plausible real size.
const MODEL_SCALE := {
	"toilet": 0.5,
	"bathtub": 0.8,
}

## Thin/soft pieces that should not block movement.
const NO_COLLISION := ["rugRectangle", "rugRound", "books", "pottedPlant"]

static var _scene_cache := {}
static var _aabb_cache := {}


## Loads every model scene and caches every AABB up front. Called at scene
## load so streaming's per-frame budget never pays disk-load costs — the
## first building assembled after a cold start would otherwise blow the
## frame budget by an order of magnitude on GLB loads.
static func warm_cache() -> void:
	for model_name in MODELS:
		local_aabb(model_name)


static func instantiate(model_name: String) -> Node3D:
	if not _scene_cache.has(model_name):
		_scene_cache[model_name] = load(MODELS[model_name])
	var node: Node3D = _scene_cache[model_name].instantiate()
	var extra: float = MODEL_SCALE.get(model_name, 1.0)
	if extra != 1.0:
		node.scale = Vector3.ONE * extra
	return node


## Local-space AABB of a model (before any placement transform, after the
## per-model extra scale). Cached; computed by walking the instanced scene.
static func local_aabb(model_name: String) -> AABB:
	if _aabb_cache.has(model_name):
		return _aabb_cache[model_name]
	var node := instantiate(model_name)
	var aabb := _walk_aabb(node, node.transform)
	_aabb_cache[model_name] = aabb
	node.free()
	return aabb


static func _walk_aabb(node: Node, xform: Transform3D) -> AABB:
	var result := AABB()
	var found := false
	if node is MeshInstance3D:
		result = xform * node.get_aabb()
		found = true
	for child in node.get_children():
		var child_xform := xform
		if child is Node3D:
			child_xform = xform * child.transform
		var child_aabb := _walk_aabb(child, child_xform)
		if child_aabb.size != Vector3.ZERO or child_aabb.position != Vector3.ZERO:
			result = child_aabb if not found else result.merge(child_aabb)
			found = true
	return result


## Box collision matching the model's local AABB, ready to parent next to it.
static func make_collision(model_name: String) -> CollisionShape3D:
	var aabb := local_aabb(model_name)
	var shape := BoxShape3D.new()
	shape.size = aabb.size
	var collision := CollisionShape3D.new()
	collision.shape = shape
	collision.position = aabb.get_center()
	return collision
