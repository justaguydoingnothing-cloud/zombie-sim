class_name TownEnvironment
extends RefCounted
## The cheap space between buildings: ground plane, road network laid out to
## match M1's worldgen arrangement (spokes to the residential districts, ring
## road through them, small core loop, residential row streets), streetlights,
## abandoned-car placeholder boxes, and rural lot fences. Built once at scene
## load, deterministic from (static world data, world seed) on every machine.
## Flat terrain by design this milestone.

static var _pole_mesh: CylinderMesh
static var _head_mesh: BoxMesh
static var _fence_mesh: BoxMesh


static func build(parent: Node3D, static_data: Dictionary, world_seed: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("%d:roads" % world_seed)
	var root := Node3D.new()
	root.name = "TownEnvironment"
	parent.add_child(root)

	var world_size: float = static_data.world_size
	var center := Vector2(world_size * 0.5, world_size * 0.5)
	var residential: Array = []
	for region in static_data.regions:
		if region[2] == "residential":
			residential.append(Vector2(region[0], region[1]))

	# Ground.
	var ground_body := StaticBody3D.new()
	ground_body.name = "Ground"
	var ground_shape := CollisionShape3D.new()
	var ground_box := BoxShape3D.new()
	ground_box.size = Vector3(world_size * 1.4, 0.2, world_size * 1.4)
	ground_shape.shape = ground_box
	ground_shape.position = Vector3(center.x, -0.1, center.y)
	ground_body.add_child(ground_shape)
	var ground_mesh := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(world_size * 1.4, world_size * 1.4)
	var grass := StandardMaterial3D.new()
	grass.albedo_color = Color(0.34, 0.42, 0.28)
	plane.material = grass
	ground_mesh.mesh = plane
	ground_mesh.position = Vector3(center.x, 0, center.y)
	ground_body.add_child(ground_mesh)
	root.add_child(ground_body)

	var roads := Node3D.new()
	roads.name = "Roads"
	root.add_child(roads)
	var road_material := StandardMaterial3D.new()
	road_material.albedo_color = Color(0.22, 0.22, 0.24)

	var segments := []   # [from: Vector2, to: Vector2, width]
	# Spokes: center through each residential district out to the rural edge.
	for rescenter in residential:
		var direction: Vector2 = (rescenter - center).normalized()
		segments.append([center, center + direction * 1040.0, 7.0])
	# Ring road through the residential centers.
	var ring_radius := center.distance_to(residential[0]) if residential.size() > 0 else 540.0
	var ring_steps := 28
	for i in ring_steps:
		var a0 := TAU * i / ring_steps
		var a1 := TAU * (i + 1) / ring_steps
		segments.append([center + Vector2.from_angle(a0) * ring_radius,
			center + Vector2.from_angle(a1) * ring_radius, 6.0])
	# Small loop around the commercial core.
	for i in 16:
		var a0 := TAU * i / 16
		var a1 := TAU * (i + 1) / 16
		segments.append([center + Vector2.from_angle(a0) * 150.0,
			center + Vector2.from_angle(a1) * 150.0, 6.0])
	# Residential row streets between the house-grid rows (grid spacing 44,
	# houses on the nodes, streets midway between rows).
	for rescenter in residential:
		var radius := 240.0
		var row := -radius + 22.0
		while row < radius:
			var half_chord: float = sqrt(maxf(radius * radius - row * row, 0.0))
			if half_chord > 30.0:
				segments.append([Vector2(rescenter.x - half_chord, rescenter.y + row),
					Vector2(rescenter.x + half_chord, rescenter.y + row), 5.0])
			row += 44.0

	for segment in segments:
		roads.add_child(_road_mesh(segment[0], segment[1], segment[2], road_material))

	# Streetlights along the spokes, every ~64 m.
	var props := Node3D.new()
	props.name = "Props"
	root.add_child(props)
	for rescenter in residential:
		var direction: Vector2 = (rescenter - center).normalized()
		var side := Vector2(-direction.y, direction.x)
		var t := 90.0
		while t < 1020.0:
			var pos: Vector2 = center + direction * t + side * 5.5
			props.add_child(_streetlight(Vector3(pos.x, 0, pos.y)))
			t += 64.0

	# Abandoned cars: placeholder boxes scattered along ring and spokes.
	var car_colors := [Color(0.45, 0.2, 0.18), Color(0.2, 0.28, 0.4), Color(0.55, 0.55, 0.5),
		Color(0.25, 0.35, 0.25), Color(0.4, 0.35, 0.2)]
	for i in 34:
		var pos: Vector2
		if i % 2 == 0:
			var angle := rng.randf() * TAU
			pos = center + Vector2.from_angle(angle) * (ring_radius + rng.randf_range(-4, 4))
		else:
			var spoke: Vector2 = residential[rng.randi_range(0, residential.size() - 1)]
			var direction := (spoke - center).normalized()
			pos = center + direction * rng.randf_range(160.0, 1000.0) + Vector2(-direction.y, direction.x) * rng.randf_range(-3.5, 3.5)
		var car := MeshInstance3D.new()
		var body := BoxMesh.new()
		body.size = Vector3(1.9, 1.35, 4.4)
		var paint := StandardMaterial3D.new()
		paint.albedo_color = car_colors[rng.randi_range(0, car_colors.size() - 1)]
		body.material = paint
		car.mesh = body
		car.position = Vector3(pos.x, 0.67, pos.y)
		car.rotation.y = rng.randf_range(0, TAU)
		props.add_child(car)

	# Rural lot fences: an L of low fencing near far-out houses.
	if _fence_mesh == null:
		_fence_mesh = BoxMesh.new()
		_fence_mesh.size = Vector3(10.0, 0.9, 0.15)
		var wood := StandardMaterial3D.new()
		wood.albedo_color = Color(0.42, 0.33, 0.24)
		_fence_mesh.material = wood
	for entry in static_data.buildings:
		var pos := Vector2(entry[2], entry[3])
		if pos.distance_to(center) < 760.0 or rng.randf() > 0.6:
			continue
		var corner := Vector3(pos.x + rng.randf_range(9, 13) * (1 if rng.randf() < 0.5 else -1), 0.45,
			pos.y + rng.randf_range(9, 13) * (1 if rng.randf() < 0.5 else -1))
		for j in 2:
			var fence := MeshInstance3D.new()
			fence.mesh = _fence_mesh
			fence.position = corner + (Vector3(-5, 0, 0) if j == 0 else Vector3(0, 0, -5))
			fence.rotation.y = 0.0 if j == 0 else PI * 0.5
			props.add_child(fence)


static func _road_mesh(from: Vector2, to: Vector2, width: float, material: StandardMaterial3D) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(from.distance_to(to) + width * 0.5, 0.04, width)
	box.material = material
	instance.mesh = box
	var mid := (from + to) * 0.5
	instance.position = Vector3(mid.x, 0.02, mid.y)
	instance.rotation.y = -Vector2(to - from).angle()
	return instance


static func _streetlight(at: Vector3) -> Node3D:
	if _pole_mesh == null:
		_pole_mesh = CylinderMesh.new()
		_pole_mesh.top_radius = 0.06
		_pole_mesh.bottom_radius = 0.08
		_pole_mesh.height = 4.6
		var metal := StandardMaterial3D.new()
		metal.albedo_color = Color(0.3, 0.32, 0.34)
		_pole_mesh.material = metal
		_head_mesh = BoxMesh.new()
		_head_mesh.size = Vector3(0.25, 0.15, 0.9)
		_head_mesh.material = metal
	var light := Node3D.new()
	var pole := MeshInstance3D.new()
	pole.mesh = _pole_mesh
	pole.position.y = 2.3
	light.add_child(pole)
	var head := MeshInstance3D.new()
	head.mesh = _head_mesh
	head.position = Vector3(0, 4.55, 0.35)
	light.add_child(head)
	light.position = at
	return light
