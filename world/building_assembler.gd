class_name BuildingAssembler
extends RefCounted
## Turns a building's database identity into a walkable house.
##
## Input is an assembly manifest (see SimWorld.assembly_manifest): building id,
## world seed, and the building's container rows. Everything else — floor plan
## choice, scenario, furniture rolls — derives from an RNG seeded by
## (world_seed, building_id), so the same building id always assembles
## identically, on host and client alike, with no database access here.
##
## Output: a Node3D house plus a report (module records, geometry hash,
## container bindings, doors, spawn point, validation issues).
##
## Coordinates: plan cells are 2 m (ModuleLibrary.CELL); cell (cx, cy) covers
## x in [cx*2, cx*2+2], z in [cy*2, cy*2+2]. The building root sits at
## y = -0.1 so floor-tile tops land exactly at world y = 0.

const SCENARIOS := [["intact", 0.3], ["evacuated", 0.3], ["barricaded", 0.2], ["looted", 0.2]]

var _plans := {}
var _templates := {}


func _load_data() -> void:
	if not _plans.is_empty():
		return
	_plans = JSON.parse_string(FileAccess.get_file_as_string("res://data/floor_plans.json"))
	for file in DirAccess.open("res://data/rooms").get_files():
		if file.ends_with(".json"):
			var t = JSON.parse_string(FileAccess.get_file_as_string("res://data/rooms/" + file))
			_templates[t.id] = t
	# In exported builds DirAccess sees .remap files; fall back if needed.
	if _templates.is_empty():
		push_error("BuildingAssembler: no room templates found")


## Main entry. Returns { root: Node3D, report: Dictionary }.
func assemble(manifest: Dictionary) -> Dictionary:
	_load_data()
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("%d:%d" % [int(manifest.world_seed), int(manifest.building_id)])

	var plan: Dictionary = _plans.plans[rng.randi_range(0, _plans.plans.size() - 1)]
	var scenario := _roll_scenario(rng)

	var report := {
		"building_id": manifest.building_id, "plan_id": plan.id, "scenario": scenario,
		"modules": [], "doors": [], "containers": [], "issues": [],
		"spawn_point": Vector3.ZERO, "hash": "",
	}

	var root := Node3D.new()
	root.name = "Building_%d" % int(manifest.building_id)
	root.position.y = -0.1

	var structure := StaticBody3D.new()
	structure.name = "Structure"
	root.add_child(structure)
	var geometry := Node3D.new()
	geometry.name = "Geometry"
	root.add_child(geometry)
	var doors_node := Node3D.new()
	doors_node.name = "Doors"
	root.add_child(doors_node)
	var furniture_node := Node3D.new()
	furniture_node.name = "Furniture"
	root.add_child(furniture_node)
	var lights := Node3D.new()
	lights.name = "Lights"
	root.add_child(lights)

	var size_x := int(plan.size[0])
	var size_z := int(plan.size[1])
	var cell := ModuleLibrary.CELL

	# ---- floors and ceilings -------------------------------------------------
	var floor_count := 0
	for cy in size_z:
		for cx in size_x:
			_add_mesh(geometry, report, "floorFull", Vector3(cx * cell, 0, cy * cell + cell), 0.0)
			_add_mesh(geometry, report, "floorFull", Vector3(cx * cell, ModuleLibrary.WALL_HEIGHT, cy * cell + cell), 0.0)
			floor_count += 1
	_add_box_collision(structure, Vector3(size_x * cell, 0.1, size_z * cell),
		Vector3(size_x * cell * 0.5, 0.05, size_z * cell * 0.5), 0.0)

	# ---- edge registry -------------------------------------------------------
	# key -> { rooms: [room_index...], sides: { room_index: "n|s|e|w" } }
	var edges := {}
	for room_index in plan.rooms.size():
		var rect: Array = plan.rooms[room_index].rect
		var rx := int(rect[0]); var ry := int(rect[1]); var rw := int(rect[2]); var rh := int(rect[3])
		for cx in range(rx, rx + rw):
			_edge_touch(edges, ["h", cx, ry], room_index, "n")
			_edge_touch(edges, ["h", cx, ry + rh], room_index, "s")
		for cy in range(ry, ry + rh):
			_edge_touch(edges, ["v", rx, cy], room_index, "w")
			_edge_touch(edges, ["v", rx + rw, cy], room_index, "e")

	# Plan doors by edge key.
	var door_defs := {}
	for door in plan.doors:
		door_defs[_edge_key(door.edge)] = door

	# ---- walls, windows, doors ----------------------------------------------
	var door_records: Array = report.doors
	var edge_keys := edges.keys()
	edge_keys.sort()
	for key in edge_keys:
		var info: Dictionary = edges[key]
		var parts: PackedStringArray = key.split(",")
		var horizontal := parts[0] == "h"
		var cx := int(parts[1]); var cy := int(parts[2])
		var xform_pos: Vector3
		var rot_deg: float
		if horizontal:
			xform_pos = Vector3(cx * cell, 0, cy * cell + ModuleLibrary.WALL_THICKNESS * 0.5)
			rot_deg = 0.0
		else:
			xform_pos = Vector3(cx * cell + ModuleLibrary.WALL_THICKNESS * 0.5, 0, cy * cell + cell)
			rot_deg = 90.0
		var exterior: bool = info.rooms.size() == 1

		if door_defs.has(key):
			var door: Dictionary = door_defs[key]
			var wide: bool = door.kind == "wide"
			var wall_model := "wallDoorwayWide" if wide else "wallDoorway"
			_add_mesh(geometry, report, wall_model, xform_pos, rot_deg)
			_add_doorway_collision(structure, xform_pos, rot_deg, wide)
			if not wide:
				var leaf_model := "doorwayFront" if door.kind == "front" else "doorway"
				var leaf := _make_door(leaf_model, door_records.size(), door.kind, xform_pos, rot_deg)
				doors_node.add_child(leaf)
				door_records.append({ "id": door_records.size(), "kind": door.kind, "edge": key, "open": false })
				_record(report, leaf_model, leaf.position, rot_deg)
			else:
				door_records.append({ "id": door_records.size(), "kind": "wide", "edge": key, "open": true })
			if door.kind == "front":
				report.spawn_point = _spawn_outside(xform_pos, cy, size_z)
		elif exterior:
			var room_index: int = info.rooms[0]
			var template: Dictionary = _templates[plan.rooms[room_index].template]
			var side: String = info.sides[room_index]
			var window_ok: bool = template.windows.has(side)
			if window_ok and rng.randf() < 0.45:
				var window_model := "wallWindow" if rng.randf() < 0.7 else "wallWindowSlide"
				_add_mesh(geometry, report, window_model, xform_pos, rot_deg)
				_add_box_collision(structure, Vector3(cell, ModuleLibrary.WALL_HEIGHT, 0.1),
					Vector3(cell * 0.5, ModuleLibrary.WALL_HEIGHT * 0.5, -0.05), rot_deg, xform_pos)
				if scenario == "barricaded":
					_add_window_planks(geometry, report, xform_pos, rot_deg, cy, cx, horizontal, size_x, size_z)
			else:
				_add_mesh(geometry, report, "wall", xform_pos, rot_deg)
				_add_box_collision(structure, Vector3(cell, ModuleLibrary.WALL_HEIGHT, 0.1),
					Vector3(cell * 0.5, ModuleLibrary.WALL_HEIGHT * 0.5, -0.05), rot_deg, xform_pos)
		else:
			_add_mesh(geometry, report, "wall", xform_pos, rot_deg)
			_add_box_collision(structure, Vector3(cell, ModuleLibrary.WALL_HEIGHT, 0.1),
				Vector3(cell * 0.5, ModuleLibrary.WALL_HEIGHT * 0.5, -0.05), rot_deg, xform_pos)

	# Scenario: doors start open when the place was abandoned in a hurry.
	if scenario == "evacuated" or scenario == "looted":
		for record in door_records:
			if record.kind == "door":
				record.open = true
		for child in doors_node.get_children():
			if child is Interactable and child.kind == "door" and door_records[child.target_id].open:
				apply_door_state(child, true)

	# ---- furniture -----------------------------------------------------------
	var role_nodes := []   # [{role, node, model}] in placement order
	for room_index in plan.rooms.size():
		var room: Dictionary = plan.rooms[room_index]
		var template: Dictionary = _templates[room.template]
		var rect: Array = room.rect
		var room_origin := Vector3(int(rect[0]) * cell, 0, int(rect[1]) * cell)
		var room_size := Vector2(int(rect[2]) * cell, int(rect[3]) * cell)
		var flex: bool = template.size == null

		for slot in template.slots:
			var role: String = slot.get("role", "")
			var p: float = float(slot.p)
			if scenario == "looted" and role == "":
				p *= 0.45
			if role == "":
				if rng.randf() > p:
					continue
			# Role slots always place — a database container must always have
			# a physical body in the world.
			var pos := Vector2(slot.pos[0], slot.pos[1])
			if flex and (pos.x > room_size.x - 0.2 or pos.y > room_size.y - 0.2):
				if role == "":
					continue
				pos = Vector2(minf(pos.x, room_size.x - 0.4), minf(pos.y, room_size.y - 0.4))
			var rot := float(slot.get("rot", 0))
			var jitter := Vector2.ZERO
			# Big furniture gets nudged, small stuff gets properly scattered.
			var footprint := ModuleLibrary.local_aabb(slot.model)
			var large: bool = maxf(footprint.size.x, footprint.size.z) > 1.3
			if scenario == "evacuated" and role == "":
				rot += rng.randf_range(-8, 8) if large else rng.randf_range(-20, 20)
				var j := 0.08 if large else 0.15
				jitter = Vector2(rng.randf_range(-j, j), rng.randf_range(-j, j))
			elif scenario == "looted" and role == "":
				rot += rng.randf_range(-12, 12) if large else rng.randf_range(-60, 60)
				var j := 0.1 if large else 0.3
				jitter = Vector2(rng.randf_range(-j, j), rng.randf_range(-j, j))
			# Dressing that simply doesn't fit this room is skipped; bound
			# containers are force-placed (centered) because the database row
			# must have a body somewhere.
			var extents := _rotated_half_extents(slot.model, rot)
			if role == "" and (extents.x * 2.0 > room_size.x - 0.1 or extents.y * 2.0 > room_size.y - 0.1):
				continue
			pos = _clamp_to_room(slot.model, pos + jitter, rot, room_size)
			var node := _place_furniture(furniture_node, report, slot.model,
				room_origin + Vector3(pos.x, 0, pos.y),
				float(slot.get("y", 0.0)), rot, role != "")
			if role != "":
				role_nodes.append({ "role": role, "node": node, "model": slot.model, "room": room.template })
			_check_bounds(report, slot.model, room_size, pos, rot, room.template)

		# Scenario clutter.
		if scenario == "evacuated" or scenario == "looted":
			var clutter_count := 1 if scenario == "evacuated" else 2
			for i in clutter_count:
				if rng.randf() < 0.6:
					var cpos := Vector3(room_origin.x + rng.randf_range(0.6, room_size.x - 0.6), 0,
						room_origin.z + rng.randf_range(0.6, room_size.y - 0.6))
					_place_furniture(furniture_node, report, "cardboardBoxOpen", cpos, 0.0, rng.randf_range(0, 360), false)

		# Room light.
		var light := OmniLight3D.new()
		light.position = room_origin + Vector3(room_size.x * 0.5, 2.25, room_size.y * 0.5)
		light.light_energy = 1.1
		light.omni_range = maxf(room_size.x, room_size.y) + 1.5
		light.shadow_enabled = false
		lights.add_child(light)

	# ---- bind database containers to physical bodies -------------------------
	var containers_node := Node3D.new()
	containers_node.name = "Containers"
	root.add_child(containers_node)
	var used := {}
	var fallback_offset := 0
	for entry in manifest.containers:
		var container_id := int(entry[0])
		var container_type: String = entry[1]
		var bound: Dictionary = {}
		for candidate in role_nodes:
			if candidate.role == container_type and not used.has(candidate.node):
				bound = candidate
				break
		var body: Interactable
		if not bound.is_empty():
			used[bound.node] = true
			body = bound.node
		else:
			# No matching room (e.g. garage stock but no garage room): a
			# storage box near the front of the hallway/first room holds it.
			var host_room: Dictionary = plan.rooms[_hallway_index(plan)]
			var origin := Vector3(int(host_room.rect[0]) * cell + 0.6 + fallback_offset * 0.7, 0,
				int(host_room.rect[1]) * cell + 0.6)
			body = _place_furniture(furniture_node, report, "box-large", origin, 0.0, 15.0 * fallback_offset, true)
			fallback_offset += 1
		body.kind = "container"
		body.target_id = container_id
		body.label = container_type.replace("_", " ")
		report.containers.append({ "container_id": container_id, "type": container_type,
			"model": "box-large" if bound.is_empty() else bound.model, "fallback": bound.is_empty() })

	# Any role furniture that got no database row stays as plain dressing.
	for candidate in role_nodes:
		if not used.has(candidate.node):
			candidate.node.kind = ""

	_validate(report, plan, edges, door_defs, floor_count, size_x * size_z)
	report.hash = _geometry_hash(report)
	return { "root": root, "report": report }


# ------------------------------------------------------------ construction

func _add_mesh(parent: Node3D, report: Dictionary, model: String, pos: Vector3, rot_deg: float) -> Node3D:
	var node := ModuleLibrary.instantiate(model)
	node.position = pos
	node.rotation.y = deg_to_rad(rot_deg)
	parent.add_child(node)
	_record(report, model, pos, rot_deg)
	return node


func _record(report: Dictionary, model: String, pos: Vector3, rot_deg: float) -> void:
	report.modules.append("%s|%.2f|%.2f|%.2f|%.0f" % [model, pos.x, pos.y, pos.z, fposmod(rot_deg, 360.0)])


func _add_box_collision(structure: StaticBody3D, size: Vector3, local_center: Vector3,
		rot_deg: float, origin := Vector3.ZERO) -> void:
	var shape := BoxShape3D.new()
	shape.size = size
	var collision := CollisionShape3D.new()
	collision.shape = shape
	collision.rotation.y = deg_to_rad(rot_deg)
	collision.position = origin + collision.transform.basis * local_center
	structure.add_child(collision)


func _add_doorway_collision(structure: StaticBody3D, pos: Vector3, rot_deg: float, wide: bool) -> void:
	var h := ModuleLibrary.WALL_HEIGHT
	var t := ModuleLibrary.WALL_THICKNESS
	var opening := 1.6 if wide else ModuleLibrary.DOOR_OPENING_WIDTH
	var side := (ModuleLibrary.CELL - opening) * 0.5
	_add_box_collision(structure, Vector3(side, h, t), Vector3(side * 0.5, h * 0.5, -t * 0.5), rot_deg, pos)
	_add_box_collision(structure, Vector3(side, h, t),
		Vector3(ModuleLibrary.CELL - side * 0.5, h * 0.5, -t * 0.5), rot_deg, pos)
	_add_box_collision(structure, Vector3(opening, h - ModuleLibrary.DOOR_HEIGHT, t),
		Vector3(ModuleLibrary.CELL * 0.5, ModuleLibrary.DOOR_HEIGHT + (h - ModuleLibrary.DOOR_HEIGHT) * 0.5, -t * 0.5),
		rot_deg, pos)


func _make_door(leaf_model: String, door_id: int, kind: String, wall_pos: Vector3, rot_deg: float) -> Interactable:
	var body := Interactable.new()
	body.name = "Door_%d" % door_id
	body.kind = "door"
	body.target_id = door_id
	body.label = "front door" if kind == "front" else ("back door" if kind == "back" else "door")
	var offset := (ModuleLibrary.CELL - ModuleLibrary.DOOR_OPENING_WIDTH) * 0.5
	body.rotation.y = deg_to_rad(rot_deg)
	body.position = wall_pos + body.transform.basis * Vector3(offset, 0, 0.04)

	var closed := ModuleLibrary.instantiate(leaf_model)
	closed.name = "Closed"
	body.add_child(closed)
	var open := ModuleLibrary.instantiate("doorwayOpen")
	open.name = "Open"
	open.visible = false
	body.add_child(open)

	var shape := BoxShape3D.new()
	shape.size = Vector3(ModuleLibrary.DOOR_OPENING_WIDTH, ModuleLibrary.DOOR_HEIGHT, 0.14)
	var collision := CollisionShape3D.new()
	collision.name = "Blocker"
	collision.shape = shape
	collision.position = Vector3(ModuleLibrary.DOOR_OPENING_WIDTH * 0.5, ModuleLibrary.DOOR_HEIGHT * 0.5, -0.05)
	body.add_child(collision)
	return body


## Applied on every peer when a door toggles (and at assembly for scenarios).
static func apply_door_state(door: Interactable, open: bool) -> void:
	door.is_open = open
	door.get_node("Closed").visible = not open
	door.get_node("Open").visible = open
	door.get_node("Blocker").disabled = open


func _place_furniture(parent: Node3D, report: Dictionary, model: String, center: Vector3,
		min_y: float, rot_deg: float, interactable: bool) -> Node3D:
	var aabb := ModuleLibrary.local_aabb(model)
	var body: Node3D
	if interactable:
		body = Interactable.new()
	elif ModuleLibrary.NO_COLLISION.has(model):
		body = Node3D.new()
	else:
		body = StaticBody3D.new()
	body.rotation.y = deg_to_rad(rot_deg)
	var center_offset := body.transform.basis * Vector3(aabb.get_center().x, 0, aabb.get_center().z)
	body.position = Vector3(center.x - center_offset.x, min_y - aabb.position.y, center.z - center_offset.z)
	var mesh := ModuleLibrary.instantiate(model)
	body.add_child(mesh)
	if body is StaticBody3D:
		body.add_child(ModuleLibrary.make_collision(model))
	parent.add_child(body)
	_record(report, model, body.position, rot_deg)
	return body


func _add_window_planks(geometry: Node3D, report: Dictionary, wall_pos: Vector3, rot_deg: float,
		_cy: int, _cx: int, _horizontal: bool, _sx: int, _sz: int) -> void:
	# Two plank stacks tipped vertical against the inside of the window.
	for i in 2:
		var planks := ModuleLibrary.instantiate("resource-planks")
		planks.rotation = Vector3(deg_to_rad(90), deg_to_rad(rot_deg), 0)
		planks.scale = Vector3(1.7, 1.0, 1.55)
		var local := Vector3(0.55 + i * 0.85, 1.05 + i * 0.5, 0.22)
		var basis := Basis(Vector3.UP, deg_to_rad(rot_deg))
		planks.position = wall_pos + basis * local
		geometry.add_child(planks)
		_record(report, "resource-planks", planks.position, rot_deg)


func _spawn_outside(door_pos: Vector3, edge_cy: int, size_z: int) -> Vector3:
	var outside_z := door_pos.z + 2.2 if edge_cy >= size_z else door_pos.z - 2.2
	return Vector3(door_pos.x + ModuleLibrary.CELL * 0.5, 0.2, outside_z)


func _roll_scenario(rng: RandomNumberGenerator) -> String:
	var roll := rng.randf()
	var acc := 0.0
	for entry in SCENARIOS:
		acc += entry[1]
		if roll <= acc:
			return entry[0]
	return SCENARIOS[0][0]


func _edge_key(edge: Array) -> String:
	return "%s,%02d,%02d" % [edge[0], int(edge[1]), int(edge[2])]


func _edge_touch(edges: Dictionary, edge: Array, room_index: int, side: String) -> void:
	var key := _edge_key(edge)
	if not edges.has(key):
		edges[key] = { "rooms": [], "sides": {} }
	edges[key].rooms.append(room_index)
	edges[key].sides[room_index] = side


func _hallway_index(plan: Dictionary) -> int:
	for i in plan.rooms.size():
		if plan.rooms[i].template == "hallway":
			return i
	return 0


## Half-extents of the model's footprint after Y rotation.
func _rotated_half_extents(model: String, rot_deg: float) -> Vector2:
	var aabb := ModuleLibrary.local_aabb(model)
	var c: float = absf(cos(deg_to_rad(rot_deg)))
	var s: float = absf(sin(deg_to_rad(rot_deg)))
	return Vector2(c * aabb.size.x * 0.5 + s * aabb.size.z * 0.5,
		s * aabb.size.x * 0.5 + c * aabb.size.z * 0.5)


## Keeps a piece's rotated footprint inside the room (centers it on any axis
## where the piece is simply bigger than the room, e.g. bathtubs in closets).
func _clamp_to_room(model: String, pos: Vector2, rot_deg: float, room_size: Vector2) -> Vector2:
	var ext := _rotated_half_extents(model, rot_deg)
	var margin := 0.06
	pos.x = room_size.x * 0.5 if ext.x * 2.0 + margin * 2.0 > room_size.x \
		else clampf(pos.x, ext.x + margin, room_size.x - ext.x - margin)
	pos.y = room_size.y * 0.5 if ext.y * 2.0 + margin * 2.0 > room_size.y \
		else clampf(pos.y, ext.y + margin, room_size.y - ext.y - margin)
	return pos


func _check_bounds(report: Dictionary, model: String, room_size: Vector2,
		pos: Vector2, rot_deg: float, room_name: String) -> void:
	var ext := _rotated_half_extents(model, rot_deg)
	if pos.x - ext.x < -0.25 or pos.y - ext.y < -0.25 \
			or pos.x + ext.x > room_size.x + 0.25 or pos.y + ext.y > room_size.y + 0.25:
		report.issues.append("furniture %s escapes room %s (pos %.1f, %.1f)" % [model, room_name, pos.x, pos.y])


# ------------------------------------------------------------- validation

func _validate(report: Dictionary, plan: Dictionary, edges: Dictionary, door_defs: Dictionary,
		floor_count: int, expected_cells: int) -> void:
	if floor_count != expected_cells:
		report.issues.append("floor tiles %d != cells %d" % [floor_count, expected_cells])

	# Every plan door must sit on a real edge with the declared rooms.
	var room_index_by_template := {}
	for i in plan.rooms.size():
		room_index_by_template[plan.rooms[i].template] = i
	for key in door_defs:
		if not edges.has(key):
			report.issues.append("door edge %s not on any room boundary" % key)
			continue
		var door: Dictionary = door_defs[key]
		var touching: Array = edges[key].rooms
		if door.b == null:
			if touching.size() != 1:
				report.issues.append("exterior door %s is on an interior edge" % key)
		else:
			if touching.size() != 2:
				report.issues.append("interior door %s is on an exterior edge" % key)

	# Reachability: BFS over rooms through plan doors, starting outside.
	var adjacency := {}
	for door in plan.doors:
		var a: String = door.a
		var b = door.b if door.b != null else "__outside__"
		if not adjacency.has(a):
			adjacency[a] = []
		if not adjacency.has(b):
			adjacency[b] = []
		adjacency[a].append(b)
		adjacency[b].append(a)
	var visited := { "__outside__": true }
	var queue := ["__outside__"]
	while not queue.is_empty():
		var current: String = queue.pop_front()
		for neighbor in adjacency.get(current, []):
			if not visited.has(neighbor):
				visited[neighbor] = true
				queue.append(neighbor)
	for room in plan.rooms:
		if not visited.has(room.template):
			report.issues.append("room %s unreachable from outside" % room.template)

	if report.containers.size() == 0:
		report.issues.append("no containers bound")


func _geometry_hash(report: Dictionary) -> String:
	var lines: Array = report.modules.duplicate()
	lines.sort()
	var blob: String = str(report.plan_id) + "|" + str(report.scenario) + "\n" + "\n".join(PackedStringArray(lines))
	return blob.sha256_text()
