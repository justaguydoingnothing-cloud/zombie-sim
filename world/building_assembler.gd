class_name BuildingAssembler
extends RefCounted
## Turns a building's database identity into a walkable interior.
##
## Since Milestone 3 this is split in two so streaming can amortize the work:
##
##   plan(manifest)  — pure data, no nodes. Rolls floor plan, scenario,
##                     furniture, container bindings, door defaults (with
##                     database overrides from manifest.doors), validation and
##                     the structural geometry hash. Deterministic from
##                     (world_seed, building_id): the same building id always
##                     produces the same plan on every machine.
##   begin_build / build_step(budget_usec) — instantiate the plan's op list
##                     into nodes, sliceable across frames. build_all / the
##                     M2-compatible assemble() run it in one go.
##
## Streamed geometry is a DISPOSABLE VIEW: nothing in the built form holds
## state that isn't (database + this deterministic plan). Door open/closed
## lives in the door_states table and arrives through the manifest.
##
## Coordinates: plan cells are 2 m (ModuleLibrary.CELL); cell (cx, cy) covers
## x in [cx*2, cx*2+2], z in [cy*2, cy*2+2], building-local. The caller
## positions the root (M2 test scene at origin, the streamer at world coords)
## and sits it at y = -0.1 so floor-tile tops land on y = 0.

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
	if _templates.is_empty():
		push_error("BuildingAssembler: no room templates found")


# ================================================================== PLAN

## Returns { ops: Array, report: Dictionary }, or { unsupported: true, ... }
## for building types with no floor plan (they stay proxies when streaming).
func plan(manifest: Dictionary) -> Dictionary:
	_load_data()
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("%d:%d" % [int(manifest.world_seed), int(manifest.building_id)])

	var candidates: Array = _plans.plans.filter(func(p): return p.get("type", "house") == manifest.building_type)
	if candidates.is_empty():
		return { "unsupported": true, "report": { "building_id": manifest.building_id,
			"reason": "no floor plan for type %s" % manifest.building_type } }
	var plan_def: Dictionary = candidates[rng.randi_range(0, candidates.size() - 1)]
	var scenario := _roll_scenario(rng)

	var report := {
		"building_id": int(manifest.building_id), "plan_id": plan_def.id, "scenario": scenario,
		"size": [int(plan_def.size[0]), int(plan_def.size[1])],
		"modules": [], "doors": [], "containers": [], "issues": [],
		"spawn_point": Vector3.ZERO, "hash": "",
	}
	var ops := []
	var cell := ModuleLibrary.CELL
	var size_x := int(plan_def.size[0])
	var size_z := int(plan_def.size[1])

	# ---- floors and ceilings ----
	var floor_count := 0
	for cy in size_z:
		for cx in size_x:
			_op_mesh(ops, report, "floorFull", Vector3(cx * cell, 0, cy * cell + cell), 0.0)
			_op_mesh(ops, report, "floorFull", Vector3(cx * cell, ModuleLibrary.WALL_HEIGHT, cy * cell + cell), 0.0)
			floor_count += 1
	ops.append({ "t": "colbox", "size": Vector3(size_x * cell, 0.1, size_z * cell),
		"c": Vector3(size_x * cell * 0.5, 0.05, size_z * cell * 0.5), "r": 0.0, "o": Vector3.ZERO })

	# ---- edge registry ----
	var edges := {}
	for room_index in plan_def.rooms.size():
		var rect: Array = plan_def.rooms[room_index].rect
		var rx := int(rect[0]); var ry := int(rect[1]); var rw := int(rect[2]); var rh := int(rect[3])
		for cx in range(rx, rx + rw):
			_edge_touch(edges, ["h", cx, ry], room_index, "n")
			_edge_touch(edges, ["h", cx, ry + rh], room_index, "s")
		for cy in range(ry, ry + rh):
			_edge_touch(edges, ["v", rx, cy], room_index, "w")
			_edge_touch(edges, ["v", rx + rw, cy], room_index, "e")

	var door_defs := {}
	for door in plan_def.doors:
		door_defs[_edge_key(door.edge)] = door

	# ---- walls, windows, doors ----
	var door_records: Array = report.doors
	var door_ops := []
	var edge_keys := edges.keys()
	edge_keys.sort()
	for key in edge_keys:
		var info: Dictionary = edges[key]
		var parts: PackedStringArray = key.split(",")
		var horizontal := parts[0] == "h"
		var cx := int(parts[1]); var cy := int(parts[2])
		var wall_pos: Vector3
		var rot_deg: float
		if horizontal:
			wall_pos = Vector3(cx * cell, 0, cy * cell + ModuleLibrary.WALL_THICKNESS * 0.5)
			rot_deg = 0.0
		else:
			wall_pos = Vector3(cx * cell + ModuleLibrary.WALL_THICKNESS * 0.5, 0, cy * cell + cell)
			rot_deg = 90.0
		var exterior: bool = info.rooms.size() == 1

		if door_defs.has(key):
			var door: Dictionary = door_defs[key]
			var wide: bool = door.kind == "wide"
			_op_mesh(ops, report, "wallDoorwayWide" if wide else "wallDoorway", wall_pos, rot_deg)
			_op_doorway_collision(ops, wall_pos, rot_deg, wide)
			if not wide:
				var leaf_model := "doorwayFront" if door.kind == "front" else "doorway"
				var offset := (ModuleLibrary.CELL - ModuleLibrary.DOOR_OPENING_WIDTH) * 0.5
				var basis := Basis(Vector3.UP, deg_to_rad(rot_deg))
				var op := { "t": "door", "m": leaf_model, "id": door_records.size(),
					"kind": door.kind, "p": wall_pos + basis * Vector3(offset, 0, 0.04),
					"r": rot_deg, "open": false }
				ops.append(op)
				door_ops.append(op)
				_record(report, leaf_model, op.p, rot_deg)
				door_records.append({ "id": op.id, "kind": door.kind, "edge": key, "open": false })
			else:
				door_records.append({ "id": door_records.size(), "kind": "wide", "edge": key, "open": true })
			if door.kind == "front":
				report.spawn_point = _spawn_outside(wall_pos, cy, size_z)
		elif exterior:
			var room_index: int = info.rooms[0]
			var template: Dictionary = _templates[plan_def.rooms[room_index].template]
			var side: String = info.sides[room_index]
			if template.windows.has(side) and rng.randf() < 0.45:
				var window_model := "wallWindow" if rng.randf() < 0.7 else "wallWindowSlide"
				_op_mesh(ops, report, window_model, wall_pos, rot_deg)
				_op_wall_collision(ops, wall_pos, rot_deg)
				if scenario == "barricaded":
					_op_window_planks(ops, report, wall_pos, rot_deg)
			else:
				_op_mesh(ops, report, "wall", wall_pos, rot_deg)
				_op_wall_collision(ops, wall_pos, rot_deg)
		else:
			_op_mesh(ops, report, "wall", wall_pos, rot_deg)
			_op_wall_collision(ops, wall_pos, rot_deg)

	# Scenario: interior doors start open when the place was left in a hurry.
	if scenario == "evacuated" or scenario == "looted":
		for op in door_ops:
			if op.kind == "door":
				op.open = true
				door_records[op.id].open = true

	# ---- furniture ----
	var role_ops := []   # [{op, role}] in placement order
	for room_index in plan_def.rooms.size():
		var room: Dictionary = plan_def.rooms[room_index]
		var template: Dictionary = _templates[room.template]
		var rect: Array = room.rect
		var room_origin := Vector3(int(rect[0]) * cell, 0, int(rect[1]) * cell)
		var room_size := Vector2(int(rect[2]) * cell, int(rect[3]) * cell)
		var flex: bool = template.size == null

		for slot in template.slots:
			var role: String = slot.get("role", "")
			var p_roll: float = float(slot.p)
			if scenario == "looted" and role == "":
				p_roll *= 0.45
			if role == "" and rng.randf() > p_roll:
				continue
			var pos := Vector2(slot.pos[0], slot.pos[1])
			if flex and (pos.x > room_size.x - 0.2 or pos.y > room_size.y - 0.2):
				if role == "":
					continue
				pos = Vector2(minf(pos.x, room_size.x - 0.4), minf(pos.y, room_size.y - 0.4))
			var rot := float(slot.get("rot", 0))
			var jitter := Vector2.ZERO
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
			var extents := _rotated_half_extents(slot.model, rot)
			if role == "" and (extents.x * 2.0 > room_size.x - 0.1 or extents.y * 2.0 > room_size.y - 0.1):
				continue
			pos = _clamp_to_room(slot.model, pos + jitter, rot, room_size)
			var op := _op_furniture(ops, report, slot.model,
				room_origin + Vector3(pos.x, 0, pos.y), float(slot.get("y", 0.0)), rot)
			if role != "":
				role_ops.append({ "op": op, "role": role, "model": slot.model })
			_check_bounds(report, slot.model, room_size, pos, rot, room.template)

		if scenario == "evacuated" or scenario == "looted":
			var clutter_count := 1 if scenario == "evacuated" else 2
			for i in clutter_count:
				if rng.randf() < 0.6:
					var cpos := Vector3(room_origin.x + rng.randf_range(0.6, room_size.x - 0.6), 0,
						room_origin.z + rng.randf_range(0.6, room_size.y - 0.6))
					_op_furniture(ops, report, "cardboardBoxOpen", cpos, 0.0, rng.randf_range(0, 360))

		ops.append({ "t": "light",
			"p": room_origin + Vector3(room_size.x * 0.5, 2.25, room_size.y * 0.5),
			"range": maxf(room_size.x, room_size.y) + 1.5 })

	# ---- bind database containers ----
	var used := {}
	var fallback_offset := 0
	for entry in manifest.containers:
		var container_id := int(entry[0])
		var container_type: String = entry[1]
		var bound := {}
		for candidate in role_ops:
			if candidate.role == container_type and not used.has(candidate.op):
				bound = candidate
				break
		var op: Dictionary
		if not bound.is_empty():
			used[bound.op] = true
			op = bound.op
		else:
			var host_room: Dictionary = plan_def.rooms[_hallway_index(plan_def)]
			var origin := Vector3(int(host_room.rect[0]) * cell + 0.6 + fallback_offset * 0.7, 0,
				int(host_room.rect[1]) * cell + 0.6)
			op = _op_furniture(ops, report, "box-large", origin, 0.0, 15.0 * fallback_offset)
			fallback_offset += 1
		op.inter = true
		op.cid = container_id
		op.label = container_type.replace("_", " ")
		report.containers.append({ "container_id": container_id, "type": container_type,
			"model": op.m, "fallback": bound.is_empty() })

	# ---- database door overrides (the one live-state input) ----
	for door_index in manifest.get("doors", {}):
		var idx := int(door_index)
		var open: bool = manifest.doors[door_index]
		for op in door_ops:
			if op.id == idx:
				op.open = open
		if idx >= 0 and idx < door_records.size():
			door_records[idx].open = open

	_validate(report, plan_def, edges, door_defs, floor_count, size_x * size_z)
	report.hash = _geometry_hash(report)
	return { "ops": ops, "report": report }


# ================================================================== BUILD

func begin_build(plan_result: Dictionary) -> Dictionary:
	var report: Dictionary = plan_result.report
	var root := Node3D.new()
	root.name = "Building_%d" % int(report.building_id)
	var groups := {}
	for group_name in ["Structure", "Geometry", "Doors", "Furniture", "Lights"]:
		var node: Node3D = StaticBody3D.new() if group_name == "Structure" else Node3D.new()
		node.name = group_name
		root.add_child(node)
		groups[group_name] = node
	return { "ops": plan_result.ops, "report": report, "i": 0, "root": root,
		"groups": groups, "doors": {}, "containers": {} }


## Applies ops until the budget (usec) is spent. Returns true when finished.
func build_step(state: Dictionary, budget_usec: int) -> bool:
	var ops: Array = state.ops
	var start := Time.get_ticks_usec()
	while state.i < ops.size():
		_apply_op(state, ops[state.i])
		state.i += 1
		if Time.get_ticks_usec() - start >= budget_usec:
			break
	return state.i >= ops.size()


func build_all(plan_result: Dictionary) -> Dictionary:
	var state := begin_build(plan_result)
	build_step(state, 1 << 40)
	return state


## Milestone 2 compatible one-shot API (test scene, --assemble CLI).
func assemble(manifest: Dictionary) -> Dictionary:
	var plan_result := plan(manifest)
	if plan_result.has("unsupported"):
		return { "root": null, "report": plan_result.report }
	var state := build_all(plan_result)
	state.root.position.y = -0.1
	return { "root": state.root, "report": plan_result.report }


func _apply_op(state: Dictionary, op: Dictionary) -> void:
	match op.t:
		"mesh":
			var node := ModuleLibrary.instantiate(op.m)
			node.position = op.p
			node.rotation.y = deg_to_rad(op.r)
			state.groups.Geometry.add_child(node)
		"planks":
			var planks := ModuleLibrary.instantiate("resource-planks")
			planks.rotation = Vector3(deg_to_rad(90), deg_to_rad(op.r), 0)
			planks.scale = Vector3(1.7, 1.0, 1.55)
			planks.position = op.p
			state.groups.Geometry.add_child(planks)
		"colbox":
			var shape := BoxShape3D.new()
			shape.size = op.size
			var collision := CollisionShape3D.new()
			collision.shape = shape
			collision.rotation.y = deg_to_rad(op.r)
			collision.position = op.o + collision.transform.basis * op.c
			state.groups.Structure.add_child(collision)
		"door":
			var door := _make_door(op, int(state.report.building_id))
			state.groups.Doors.add_child(door)
			state.doors[op.id] = door
			apply_door_state(door, op.open)
		"furn":
			var body := _make_furniture(op, int(state.report.building_id))
			state.groups.Furniture.add_child(body)
			if op.get("cid", -1) >= 0:
				state.containers[op.cid] = body
		"light":
			var light := OmniLight3D.new()
			light.position = op.p
			light.light_energy = 1.1
			light.omni_range = op.range
			light.shadow_enabled = false
			state.groups.Lights.add_child(light)


func _make_door(op: Dictionary, building_id: int) -> Interactable:
	var body := Interactable.new()
	body.name = "Door_%d" % int(op.id)
	body.kind = "door"
	body.target_id = op.id
	body.building_id = building_id
	body.label = "front door" if op.kind == "front" else ("back door" if op.kind == "back" else "door")
	body.rotation.y = deg_to_rad(op.r)
	body.position = op.p

	var closed := ModuleLibrary.instantiate(op.m)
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


## Furniture kinds the body can USE without a database row behind them (M6):
## beds take the rest interaction, sinks fill bottles while the water runs.
## Deterministic like everything else in the plan — the model name decides.
const USE_KINDS := {
	"bedSingle": "bed", "bedDouble": "bed", "bedBunk": "bed",
	"kitchenSink": "tap", "bathroomSink": "tap",
}


func _make_furniture(op: Dictionary, building_id: int) -> Node3D:
	var interactable: bool = op.get("inter", false)
	var body: Node3D
	if interactable:
		body = Interactable.new()
		body.kind = "container"
		body.target_id = op.cid
		body.building_id = building_id
		body.label = op.label
	elif USE_KINDS.has(op.m):
		body = Interactable.new()
		body.kind = USE_KINDS[op.m]
		body.building_id = building_id
		body.label = op.m
	elif ModuleLibrary.NO_COLLISION.has(op.m):
		body = Node3D.new()
	else:
		body = StaticBody3D.new()
	body.rotation.y = deg_to_rad(op.r)
	body.position = op.pos
	var mesh := ModuleLibrary.instantiate(op.m)
	body.add_child(mesh)
	if body is StaticBody3D:
		body.add_child(ModuleLibrary.make_collision(op.m))
	return body


## Applied on every peer when a door toggles (and at build for defaults).
static func apply_door_state(door: Interactable, open: bool) -> void:
	door.is_open = open
	door.get_node("Closed").visible = not open
	door.get_node("Open").visible = open
	door.get_node("Blocker").disabled = open


# ============================================================ op helpers

func _op_mesh(ops: Array, report: Dictionary, model: String, pos: Vector3, rot_deg: float) -> void:
	ops.append({ "t": "mesh", "m": model, "p": pos, "r": rot_deg })
	_record(report, model, pos, rot_deg)


func _op_furniture(ops: Array, report: Dictionary, model: String, center: Vector3,
		min_y: float, rot_deg: float) -> Dictionary:
	var aabb := ModuleLibrary.local_aabb(model)
	var basis := Basis(Vector3.UP, deg_to_rad(rot_deg))
	var center_offset := basis * Vector3(aabb.get_center().x, 0, aabb.get_center().z)
	var body_pos := Vector3(center.x - center_offset.x, min_y - aabb.position.y, center.z - center_offset.z)
	var op := { "t": "furn", "m": model, "pos": body_pos, "r": rot_deg,
		"inter": false, "cid": -1, "label": "" }
	ops.append(op)
	_record(report, model, body_pos, rot_deg)
	return op


func _op_wall_collision(ops: Array, wall_pos: Vector3, rot_deg: float) -> void:
	ops.append({ "t": "colbox",
		"size": Vector3(ModuleLibrary.CELL, ModuleLibrary.WALL_HEIGHT, ModuleLibrary.WALL_THICKNESS),
		"c": Vector3(ModuleLibrary.CELL * 0.5, ModuleLibrary.WALL_HEIGHT * 0.5, -ModuleLibrary.WALL_THICKNESS * 0.5),
		"r": rot_deg, "o": wall_pos })


func _op_doorway_collision(ops: Array, pos: Vector3, rot_deg: float, wide: bool) -> void:
	var h := ModuleLibrary.WALL_HEIGHT
	var t := ModuleLibrary.WALL_THICKNESS
	var opening := 1.6 if wide else ModuleLibrary.DOOR_OPENING_WIDTH
	var side := (ModuleLibrary.CELL - opening) * 0.5
	ops.append({ "t": "colbox", "size": Vector3(side, h, t),
		"c": Vector3(side * 0.5, h * 0.5, -t * 0.5), "r": rot_deg, "o": pos })
	ops.append({ "t": "colbox", "size": Vector3(side, h, t),
		"c": Vector3(ModuleLibrary.CELL - side * 0.5, h * 0.5, -t * 0.5), "r": rot_deg, "o": pos })
	ops.append({ "t": "colbox", "size": Vector3(opening, h - ModuleLibrary.DOOR_HEIGHT, t),
		"c": Vector3(ModuleLibrary.CELL * 0.5, ModuleLibrary.DOOR_HEIGHT + (h - ModuleLibrary.DOOR_HEIGHT) * 0.5, -t * 0.5),
		"r": rot_deg, "o": pos })


func _op_window_planks(ops: Array, report: Dictionary, wall_pos: Vector3, rot_deg: float) -> void:
	for i in 2:
		var basis := Basis(Vector3.UP, deg_to_rad(rot_deg))
		var pos: Vector3 = wall_pos + basis * Vector3(0.55 + i * 0.85, 1.05 + i * 0.5, 0.22)
		ops.append({ "t": "planks", "m": "resource-planks", "p": pos, "r": rot_deg })
		_record(report, "resource-planks", pos, rot_deg)


func _record(report: Dictionary, model: String, pos: Vector3, rot_deg: float) -> void:
	report.modules.append("%s|%.2f|%.2f|%.2f|%.0f" % [model, pos.x, pos.y, pos.z, fposmod(rot_deg, 360.0)])


# ========================================================= shared helpers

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


func _hallway_index(plan_def: Dictionary) -> int:
	for i in plan_def.rooms.size():
		if plan_def.rooms[i].template == "hallway":
			return i
	return 0


func _rotated_half_extents(model: String, rot_deg: float) -> Vector2:
	var aabb := ModuleLibrary.local_aabb(model)
	var c: float = absf(cos(deg_to_rad(rot_deg)))
	var s: float = absf(sin(deg_to_rad(rot_deg)))
	return Vector2(c * aabb.size.x * 0.5 + s * aabb.size.z * 0.5,
		s * aabb.size.x * 0.5 + c * aabb.size.z * 0.5)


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


func _validate(report: Dictionary, plan_def: Dictionary, edges: Dictionary, door_defs: Dictionary,
		floor_count: int, expected_cells: int) -> void:
	if floor_count != expected_cells:
		report.issues.append("floor tiles %d != cells %d" % [floor_count, expected_cells])
	for key in door_defs:
		if not edges.has(key):
			report.issues.append("door edge %s not on any room boundary" % key)
			continue
		var door: Dictionary = door_defs[key]
		var touching: Array = edges[key].rooms
		if door.b == null:
			if touching.size() != 1:
				report.issues.append("exterior door %s is on an interior edge" % key)
		elif touching.size() != 2:
			report.issues.append("interior door %s is on an exterior edge" % key)

	var adjacency := {}
	for door in plan_def.doors:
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
	for room in plan_def.rooms:
		if not visited.has(room.template):
			report.issues.append("room %s unreachable from outside" % room.template)

	if report.containers.size() == 0:
		report.issues.append("no containers bound")


func _geometry_hash(report: Dictionary) -> String:
	var lines: Array = report.modules.duplicate()
	lines.sort()
	var blob: String = str(report.plan_id) + "|" + str(report.scenario) + "\n" + "\n".join(PackedStringArray(lines))
	return blob.sha256_text()
