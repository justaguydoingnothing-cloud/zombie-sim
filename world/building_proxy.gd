class_name BuildingProxy
extends RefCounted
## Distant-building stand-in: a footprint-sized box with a flat roof slab
## silhouette, no collision. Replaced by full assembly as players close in.

const SIZES := {
	"house": Vector3(13.0, 3.1, 9.0),
	"supermarket": Vector3(20.0, 4.4, 14.0),
	"pharmacy": Vector3(12.0, 3.8, 10.0),
	"gas_station": Vector3(10.0, 3.6, 8.0),
	"gunshop": Vector3(10.0, 3.8, 8.0),
}
const COLORS := {
	"house": Color(0.62, 0.55, 0.48),
	"supermarket": Color(0.5, 0.62, 0.52),
	"pharmacy": Color(0.5, 0.6, 0.65),
	"gas_station": Color(0.66, 0.63, 0.5),
	"gunshop": Color(0.6, 0.52, 0.45),
}

static var _mesh_cache := {}


static func create(building_type: String) -> Node3D:
	var size: Vector3 = SIZES.get(building_type, SIZES["house"])
	var root := Node3D.new()
	if not _mesh_cache.has(building_type):
		var body := BoxMesh.new()
		body.size = size
		var material := StandardMaterial3D.new()
		material.albedo_color = COLORS.get(building_type, Color(0.6, 0.6, 0.6))
		body.material = material
		var roof := BoxMesh.new()
		roof.size = Vector3(size.x + 0.6, 0.3, size.z + 0.6)
		var roof_material := StandardMaterial3D.new()
		roof_material.albedo_color = COLORS.get(building_type, Color(0.6, 0.6, 0.6)).darkened(0.35)
		roof.material = roof_material
		_mesh_cache[building_type] = [body, roof]
	var meshes: Array = _mesh_cache[building_type]
	var body_instance := MeshInstance3D.new()
	body_instance.mesh = meshes[0]
	body_instance.position.y = size.y * 0.5
	root.add_child(body_instance)
	var roof_instance := MeshInstance3D.new()
	roof_instance.mesh = meshes[1]
	roof_instance.position.y = size.y + 0.15
	root.add_child(roof_instance)
	return root
