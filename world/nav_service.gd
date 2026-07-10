class_name NavService
extends Node
## HOST-ONLY navigation. Owns one coarse outdoor grid (streets and lots,
## building footprints blocked) plus a fine 0.5 m grid per fully-assembled
## building, rasterized from the plan's op list — the exact data that authors
## the collision boxes, so navigation can never disagree with physics.
##
## THE CHOICE (recorded in DESIGN.md): Godot's NavigationServer bake was
## rejected in favor of plan-derived grids. Baking parses live geometry the
## streaming budget can't afford and the host doesn't even hold for remote
## players' bubbles; the deterministic plan already IS the walkability truth,
## and rasterizing it costs microseconds inside the existing plan step.
##
## Paths stitch across the indoor/outdoor boundary through EXTERIOR DOORS
## only. Closed doors are impassable (zombies can't work handles); a chase
## that needs one presses toward it and bumps — the thumping is the signal.

const INDOOR_MAX_EXPANSIONS := 4000
const OUTDOOR_MAX_EXPANSIONS := 5000

## Conservative per-type footprint half-extents (meters) for the outdoor
## grid, matching the maxima of each type's floor plans (gunshop = proxy).
const TYPE_HALF := {
	"house": Vector2(7, 4), "supermarket": Vector2(10, 7),
	"pharmacy": Vector2(6, 5), "gas_station": Vector2(5, 4),
	"gunshop": Vector2(5, 4),
}

var outdoor := NavGrid.new()
var paths_this_frame := 0
var paths_budget := 4
var stats := { "paths": 0, "path_worst_usec": 0, "path_last_usec": 0, "grids": 0 }

var _indoor := {}      # building_id -> { grid: NavGrid, rect: Rect2, exits: Array }
var _rng := RandomNumberGenerator.new()


func setup(static_buildings: Array, world_size: float, tuning: Dictionary) -> void:
	paths_budget = int(tuning.get("nav_paths_per_frame", 4))
	var cell := float(tuning.get("nav_cell_outdoor", 3.0))
	outdoor.setup(Vector2.ZERO, cell, int(ceil(world_size / cell)), int(ceil(world_size / cell)))
	for entry in static_buildings:
		var half: Vector2 = TYPE_HALF.get(str(entry[1]), Vector2(7, 4))
		outdoor.block_rect(Vector2(entry[2], entry[3]), half + Vector2(0.5, 0.5))
	_rng.seed = hash("nav")


func _process(_delta: float) -> void:
	paths_this_frame = 0


# ------------------------------------------------------ building lifecycle

## Called when a building finishes assembling on the host: rasterize its plan
## into a fine grid. The op list is walked once; walls and doorway jambs come
## from colbox ops, furniture from its placed AABB, doors register as dynamic
## cells with their current open state.
func register_building(building_id: int, plan_result: Dictionary, world_pos: Vector2) -> void:
	var report: Dictionary = plan_result.report
	var size_x := int(report.size[0])   # plan cells (2 m each)
	var size_z := int(report.size[1])
	var origin := world_pos - Vector2(size_x, size_z)
	var grid := NavGrid.new()
	grid.setup(origin, 0.5, size_x * 4, size_z * 4)

	for op in plan_result.ops:
		match op.t:
			"colbox":
				var size: Vector3 = op.size
				var center_y: float = op.o.y + op.c.y
				if size.y < 0.3 or center_y - size.y * 0.5 > 1.0:
					continue   # floor slab / door lintel: not an obstacle
				var basis := Basis(Vector3.UP, deg_to_rad(op.r))
				var center: Vector3 = op.o + basis * op.c
				grid.block_rect(origin + Vector2(center.x, center.z),
					_rotated_half(Vector2(size.x, size.z) * 0.5, op.r))
			"furn":
				if ModuleLibrary.NO_COLLISION.has(op.m):
					continue
				var aabb := ModuleLibrary.local_aabb(op.m)
				var basis := Basis(Vector3.UP, deg_to_rad(op.r))
				var center: Vector3 = op.pos + basis * aabb.get_center()
				var half := _rotated_half(Vector2(aabb.size.x, aabb.size.z) * 0.5, op.r)
				grid.block_rect(origin + Vector2(center.x, center.z),
					(half - Vector2(0.05, 0.05)).max(Vector2(0.05, 0.05)))
			"door":
				var basis := Basis(Vector3.UP, deg_to_rad(op.r))
				var center: Vector3 = op.p + basis * Vector3(ModuleLibrary.DOOR_OPENING_WIDTH * 0.5, 0, -0.05)
				grid.register_door(op.id, origin + Vector2(center.x, center.z),
					_rotated_half(Vector2(ModuleLibrary.DOOR_OPENING_WIDTH * 0.5 + 0.1, 0.3), op.r),
					bool(op.open))

	# Exterior doors are the indoor/outdoor stitch points; positions rebuild
	# from the door records' edge keys (same math the planner used).
	var exits := []
	for record in report.doors:
		var pos := _door_edge_pos(record.edge)
		var exterior := _door_edge_exterior(record.edge, size_x, size_z)
		if exterior:
			exits.append({ "door_index": int(record.id), "pos": origin + pos,
				"kind": record.kind })
	_indoor[building_id] = { "grid": grid,
		"rect": Rect2(origin, Vector2(size_x * 2, size_z * 2)), "exits": exits }
	stats.grids = _indoor.size()


func unregister_building(building_id: int) -> void:
	_indoor.erase(building_id)
	stats.grids = _indoor.size()


func set_door(building_id: int, door_index: int, open: bool) -> void:
	if _indoor.has(building_id):
		_indoor[building_id].grid.set_door(door_index, open)


func has_building(building_id: int) -> bool:
	return _indoor.has(building_id)


func building_at(pos: Vector3) -> int:
	var p := Vector2(pos.x, pos.z)
	for building_id in _indoor:
		if _indoor[building_id].rect.has_point(p):
			return building_id
	return -1


func _door_edge_pos(edge_key: String) -> Vector2:
	var parts: PackedStringArray = edge_key.split(",")
	var cx := int(parts[1])
	var cy := int(parts[2])
	if parts[0] == "h":
		return Vector2(cx * 2.0 + 1.0, cy * 2.0)
	return Vector2(cx * 2.0, cy * 2.0 + 1.0)


func _door_edge_exterior(edge_key: String, size_x: int, size_z: int) -> bool:
	var parts: PackedStringArray = edge_key.split(",")
	var cx := int(parts[1])
	var cy := int(parts[2])
	if parts[0] == "h":
		return cy == 0 or cy == size_z
	return cx == 0 or cx == size_x


func _rotated_half(half: Vector2, rot_deg: float) -> Vector2:
	var c := absf(cos(deg_to_rad(rot_deg)))
	var s := absf(sin(deg_to_rad(rot_deg)))
	return Vector2(c * half.x + s * half.y, s * half.x + c * half.y)


# ------------------------------------------------------------------ paths

## Whether a straight walk between two points crosses no known obstacle.
## Used by chase steering to skip pathing when the target is plainly ahead.
func direct_clear(from: Vector3, to: Vector3) -> bool:
	var bid_a := building_at(from)
	var bid_b := building_at(to)
	if bid_a != bid_b:
		return false
	if bid_a != -1:
		return _indoor[bid_a].grid.los_clear(Vector2(from.x, from.z), Vector2(to.x, to.z))
	return outdoor.los_clear(Vector2(from.x, from.z), Vector2(to.x, to.z))


## World-space waypoint path. Empty result = no route (or per-frame budget
## exhausted — callers retry next frame). Indoor/outdoor transitions route
## through the best exterior door; a closed exit still routes TO the door so
## pursuit degrades into audible thumping instead of wall-hugging.
func path(from: Vector3, to: Vector3) -> PackedVector3Array:
	if paths_this_frame >= paths_budget:
		return PackedVector3Array()
	paths_this_frame += 1
	stats.paths += 1
	var start := Time.get_ticks_usec()
	var out := _path_inner(Vector2(from.x, from.z), Vector2(to.x, to.z))
	var spent := Time.get_ticks_usec() - start
	stats.path_last_usec = spent
	stats.path_worst_usec = maxi(stats.path_worst_usec, spent)
	return out


func _path_inner(from: Vector2, to: Vector2) -> PackedVector3Array:
	var bid_a := building_at(Vector3(from.x, 0, from.y))
	var bid_b := building_at(Vector3(to.x, 0, to.y))
	if bid_a == bid_b:
		if bid_a != -1:
			return _lift(_indoor[bid_a].grid.find_path(from, to, INDOOR_MAX_EXPANSIONS))
		return _lift(outdoor.find_path(from, to, OUTDOOR_MAX_EXPANSIONS))
	# Crossing the boundary: leg one to the stitch door, leg two beyond it.
	var result := PackedVector3Array()
	var cursor := from
	if bid_a != -1:
		var exit_a := _best_exit(bid_a, from, to)
		if exit_a.is_empty():
			return PackedVector3Array()
		result.append_array(_lift(_indoor[bid_a].grid.find_path(from, exit_a.pos, INDOOR_MAX_EXPANSIONS)))
		result.append(Vector3(exit_a.outside.x, 0, exit_a.outside.y))
		cursor = exit_a.outside
	if bid_b != -1:
		var exit_b := _best_exit(bid_b, to, cursor)
		if exit_b.is_empty():
			return result
		result.append_array(_lift(outdoor.find_path(cursor, exit_b.outside, OUTDOOR_MAX_EXPANSIONS)))
		result.append(Vector3(exit_b.pos.x, 0, exit_b.pos.y))
		result.append_array(_lift(_indoor[bid_b].grid.find_path(exit_b.pos, to, INDOOR_MAX_EXPANSIONS)))
	else:
		result.append_array(_lift(outdoor.find_path(cursor, to, OUTDOOR_MAX_EXPANSIONS)))
	return result


## The exterior door minimizing the two-leg detour. Prefers doors whose leaf
## is currently open (or leafless wide openings); falls back to the nearest
## closed one so the zombie still presses toward it.
func _best_exit(building_id: int, inside_point: Vector2, outside_goal: Vector2) -> Dictionary:
	var entry: Dictionary = _indoor[building_id]
	var grid: NavGrid = entry.grid
	var rect: Rect2 = entry.rect
	var best := {}
	var best_cost := INF
	var best_closed := {}
	var best_closed_cost := INF
	for exit in entry.exits:
		var pos: Vector2 = exit.pos
		var inner := pos + (rect.get_center() - pos).normalized() * 0.8
		var outside := pos + (pos - rect.get_center()).normalized() * 1.6
		var cost: float = inside_point.distance_to(pos) + pos.distance_to(outside_goal)
		var cell_probe := grid.world_to_cell(pos)
		var open: bool = grid.walkable(cell_probe.x, cell_probe.y) \
			or grid.walkable(grid.world_to_cell(inner).x, grid.world_to_cell(inner).y)
		var record := { "pos": inner, "outside": outside, "door_index": exit.door_index }
		if open and cost < best_cost:
			best_cost = cost
			best = record
		elif not open and cost < best_closed_cost:
			best_closed_cost = cost
			best_closed = record
	return best if not best.is_empty() else best_closed


func _lift(points: PackedVector2Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	for p in points:
		out.append(Vector3(p.x, 0, p.y))
	return out


## Acceptance instrumentation: a body's center should always sit on (or hug
## the edge of) walkable space — deep inside a wall or furniture raster means
## clipping. Positions outside any registered building trivially pass.
func debug_on_walkable(pos: Vector3) -> bool:
	var bid := building_at(pos)
	if bid == -1:
		return true
	var grid: NavGrid = _indoor[bid].grid
	var c: Vector2i = grid.world_to_cell(Vector2(pos.x, pos.z))
	if grid.walkable(c.x, c.y):
		return true
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			if grid.walkable(c.x + dx, c.y + dy):
				return true
	return false


# ------------------------------------------------------------ goal sampling

## A random reachable point for wander/search: inside a building it samples
## that building's walkable cells (search moves THROUGH rooms, not into
## walls); outdoors it probes the coarse grid around the anchor.
func random_point_near(anchor: Vector3, radius: float) -> Vector3:
	var bid := building_at(anchor)
	if bid != -1:
		var p: Vector2 = _indoor[bid].grid.random_walkable(_rng, Vector2(anchor.x, anchor.z), radius)
		if p != Vector2.INF:
			return Vector3(p.x, 0, p.y)
		p = _indoor[bid].grid.random_walkable(_rng)
		if p != Vector2.INF:
			return Vector3(p.x, 0, p.y)
	for attempt in 8:
		var angle := _rng.randf() * TAU
		var d := _rng.randf_range(radius * 0.3, radius)
		var probe := Vector2(anchor.x, anchor.z) + Vector2(cos(angle), sin(angle)) * d
		var c := outdoor.world_to_cell(probe)
		if outdoor.walkable(c.x, c.y):
			return Vector3(probe.x, 0, probe.y)
	return anchor + Vector3(_rng.randf_range(-3, 3), 0, _rng.randf_range(-3, 3))
