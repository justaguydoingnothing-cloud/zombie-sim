extends SceneTree
## Dev tool: prints the AABB of every imported GLB under assets/, so grid and
## scale conventions are decided from real numbers, not guesses.
## Run: godot --headless --path . -s tools/asset_probe.gd

func _init() -> void:
	for dir_name in ["kenney_furniture", "kenney_survival", "quaternius_zombies"]:
		var dir := DirAccess.open("res://assets/" + dir_name)
		for file in dir.get_files():
			if not (file.ends_with(".glb") or file.ends_with(".gltf")):
				continue
			var scene: PackedScene = load("res://assets/%s/%s" % [dir_name, file])
			if scene == null:
				print("%s/%s: LOAD FAILED" % [dir_name, file])
				continue
			var node := scene.instantiate()
			var aabb := _merged_aabb(node)
			print("%s/%s: size=(%.3f, %.3f, %.3f) origin_min=(%.3f, %.3f, %.3f)" %
				[dir_name, file, aabb.size.x, aabb.size.y, aabb.size.z,
				aabb.position.x, aabb.position.y, aabb.position.z])
			node.free()
	quit(0)


func _merged_aabb(node: Node) -> AABB:
	var result := AABB()
	var first := true
	var stack := [node]
	while not stack.is_empty():
		var current: Node = stack.pop_back()
		if current is MeshInstance3D:
			var mesh_aabb: AABB = current.global_transform * current.get_aabb() \
				if current.is_inside_tree() else current.transform * current.get_aabb()
			if first:
				result = mesh_aabb
				first = false
			else:
				result = result.merge(mesh_aabb)
		for child in current.get_children():
			stack.push_back(child)
	return result
