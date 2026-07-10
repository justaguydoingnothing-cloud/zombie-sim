class_name NavGrid
extends RefCounted
## A walkability raster with A* and line-of-sight smoothing. HOST-ONLY (only
## zombie AI consumes it). Two instances exist per session kind: fine 0.5 m
## grids rasterized per building from the SAME plan ops that author collision
## boxes (so nav and physics can never disagree), and one coarse town grid
## with building footprints blocked.
##
## Doors are a dynamic layer over the static raster: a closed door's opening
## cells are impassable, toggles flip them live. Zombies cannot open doors —
## a path that needs a closed door simply doesn't exist, and the chase decays
## into bumping at it (the thump IS the feedback).

var origin := Vector2.ZERO   # world xz of cell (0,0)'s min corner
var cell := 0.5
var w := 0
var h := 0
var blocked := PackedByteArray()
var _door_closed := {}       # cell index -> count of closed doors covering it
var _door_cells := {}        # door_id -> PackedInt32Array
var _door_open := {}         # door_id -> bool
var _free_cache := PackedInt32Array()   # walkable indices for random sampling
var _free_cache_dirty := true


func setup(p_origin: Vector2, p_cell: float, p_w: int, p_h: int) -> void:
	origin = p_origin
	cell = p_cell
	w = p_w
	h = p_h
	blocked.resize(w * h)
	blocked.fill(0)


# ------------------------------------------------------------ construction

func block_rect(center: Vector2, half: Vector2) -> void:
	var x0 := int(floor((center.x - half.x - origin.x) / cell))
	var x1 := int(floor((center.x + half.x - origin.x) / cell))
	var y0 := int(floor((center.y - half.y - origin.y) / cell))
	var y1 := int(floor((center.y + half.y - origin.y) / cell))
	for cy in range(maxi(0, y0), mini(h - 1, y1) + 1):
		for cx in range(maxi(0, x0), mini(w - 1, x1) + 1):
			blocked[cy * w + cx] = 1
	_free_cache_dirty = true


func register_door(door_id: int, center: Vector2, half: Vector2, open: bool) -> void:
	var cells := PackedInt32Array()
	var x0 := int(floor((center.x - half.x - origin.x) / cell))
	var x1 := int(floor((center.x + half.x - origin.x) / cell))
	var y0 := int(floor((center.y - half.y - origin.y) / cell))
	var y1 := int(floor((center.y + half.y - origin.y) / cell))
	for cy in range(maxi(0, y0), mini(h - 1, y1) + 1):
		for cx in range(maxi(0, x0), mini(w - 1, x1) + 1):
			cells.append(cy * w + cx)
	_door_cells[door_id] = cells
	_door_open[door_id] = true   # so set_door below applies the real state
	set_door(door_id, open)


func set_door(door_id: int, open: bool) -> void:
	if not _door_cells.has(door_id) or _door_open.get(door_id, true) == open:
		return
	_door_open[door_id] = open
	for idx in _door_cells[door_id]:
		_door_closed[idx] = int(_door_closed.get(idx, 0)) + (-1 if open else 1)
		if _door_closed[idx] <= 0:
			_door_closed.erase(idx)


# ---------------------------------------------------------------- queries

func walkable(cx: int, cy: int) -> bool:
	if cx < 0 or cy < 0 or cx >= w or cy >= h:
		return false
	var idx := cy * w + cx
	return blocked[idx] == 0 and not _door_closed.has(idx)


func world_to_cell(p: Vector2) -> Vector2i:
	return Vector2i(int(floor((p.x - origin.x) / cell)), int(floor((p.y - origin.y) / cell)))


func cell_center(c: Vector2i) -> Vector2:
	return origin + Vector2((c.x + 0.5) * cell, (c.y + 0.5) * cell)


func contains(p: Vector2) -> bool:
	return p.x >= origin.x and p.y >= origin.y \
		and p.x < origin.x + w * cell and p.y < origin.y + h * cell


## Nearest walkable cell to `c` within `radius` rings (spiral scan).
func nearest_walkable(c: Vector2i, radius := 5) -> Vector2i:
	if walkable(c.x, c.y):
		return c
	for r in range(1, radius + 1):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) != r:
					continue
				if walkable(c.x + dx, c.y + dy):
					return Vector2i(c.x + dx, c.y + dy)
	return Vector2i(-1, -1)


## Supercover line-of-sight between two world points across the raster.
func los_clear(a: Vector2, b: Vector2) -> bool:
	var ca := world_to_cell(a)
	var cb := world_to_cell(b)
	var x := ca.x
	var y := ca.y
	var dx := absi(cb.x - ca.x)
	var dy := absi(cb.y - ca.y)
	var sx := 1 if cb.x > ca.x else -1
	var sy := 1 if cb.y > ca.y else -1
	var err := dx - dy
	while true:
		if not walkable(x, y):
			return false
		if x == cb.x and y == cb.y:
			return true
		var e2 := err * 2
		if e2 > -dy:
			# Crossing a corner diagonally must not cut it: check the side cell.
			if e2 < dx and not walkable(x, y + sy):
				return false
			err -= dy
			x += sx
		if e2 < dx:
			if e2 > -dy and not walkable(x + sx, y):
				return false
			err += dx
			y += sy
	return true


## Random walkable world point, optionally within `radius` meters of `near`.
func random_walkable(rng: RandomNumberGenerator, near := Vector2.INF, radius := 0.0) -> Vector2:
	if _free_cache_dirty:
		_free_cache.clear()
		for i in blocked.size():
			if blocked[i] == 0:
				_free_cache.append(i)
		_free_cache_dirty = false
	if _free_cache.is_empty():
		return Vector2.INF
	for attempt in 12:
		var idx := _free_cache[rng.randi_range(0, _free_cache.size() - 1)]
		if _door_closed.has(idx):
			continue
		@warning_ignore("integer_division")
		var p := cell_center(Vector2i(idx % w, idx / w))
		if near == Vector2.INF or p.distance_to(near) <= radius:
			return p
	return Vector2.INF


# --------------------------------------------------------------------- A*

const _NEIGHBORS := [
	Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1),
	Vector2i(1, 1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(-1, -1),
]

## A* from world point to world point. Returns smoothed world waypoints
## (excluding the start), or empty when unreachable / expansion cap hit.
## Blocked endpoints snap to the nearest walkable cell first.
func find_path(from: Vector2, to: Vector2, max_expansions := 4000) -> PackedVector2Array:
	var start := nearest_walkable(world_to_cell(from), 4)
	var goal := nearest_walkable(world_to_cell(to), 4)
	if start.x < 0 or goal.x < 0:
		return PackedVector2Array()
	if start == goal:
		return PackedVector2Array([cell_center(goal)])

	# Binary heap over parallel arrays; g/parent maps keyed by cell index.
	var heap_cost := PackedFloat32Array()
	var heap_idx := PackedInt32Array()
	var g := {}
	var parent := {}
	var start_i := start.y * w + start.x
	var goal_i := goal.y * w + goal.x
	g[start_i] = 0.0
	_heap_push(heap_cost, heap_idx, _octile(start, goal), start_i)
	var expansions := 0
	var found := false
	var best_i := start_i
	var best_h := _octile(start, goal)

	while heap_idx.size() > 0 and expansions < max_expansions:
		var current: int = _heap_pop(heap_cost, heap_idx)
		if current == goal_i:
			found = true
			break
		expansions += 1
		@warning_ignore("integer_division")
		var cc := Vector2i(current % w, current / w)
		var hc := _octile(cc, goal)
		if hc < best_h:
			best_h = hc
			best_i = current
		for n in _NEIGHBORS:
			var nx: int = cc.x + n.x
			var ny: int = cc.y + n.y
			if not walkable(nx, ny):
				continue
			if n.x != 0 and n.y != 0:
				# No corner cutting: both orthogonal cells must be free.
				if not walkable(cc.x + n.x, cc.y) or not walkable(cc.x, cc.y + n.y):
					continue
			var ni := ny * w + nx
			var step := 1.41421 if (n.x != 0 and n.y != 0) else 1.0
			var ng: float = g[current] + step
			if g.has(ni) and g[ni] <= ng:
				continue
			g[ni] = ng
			parent[ni] = current
			_heap_push(heap_cost, heap_idx, ng + _octile(Vector2i(nx, ny), goal) * 1.001, ni)

	# On failure, path toward the closest approach we found (partial pursuit
	# beats standing still — the zombie presses toward the sound of you).
	var end_i := goal_i if found else best_i
	if not found and best_i == start_i:
		return PackedVector2Array()
	var cells: Array[Vector2i] = []
	var walk: int = end_i
	while true:
		@warning_ignore("integer_division")
		cells.append(Vector2i(walk % w, walk / w))
		if walk == start_i:
			break
		walk = parent[walk]
	cells.reverse()
	return _smooth(cells, from)


func _octile(a: Vector2i, b: Vector2i) -> float:
	var dx := absi(a.x - b.x)
	var dy := absi(a.y - b.y)
	return maxi(dx, dy) + 0.41421 * mini(dx, dy)


## Greedy string-pull: from each anchor, keep the farthest cell still in LOS.
func _smooth(cells: Array[Vector2i], from: Vector2) -> PackedVector2Array:
	var out := PackedVector2Array()
	var anchor := from
	var i := 0
	while i < cells.size():
		var j := cells.size() - 1
		while j > i:
			if los_clear(anchor, cell_center(cells[j])):
				break
			j -= 1
		anchor = cell_center(cells[j])
		out.append(anchor)
		if j >= cells.size() - 1:
			break
		i = j + 1 if j > i else i + 1
	return out


func _heap_push(costs: PackedFloat32Array, indices: PackedInt32Array, cost: float, idx: int) -> void:
	costs.append(cost)
	indices.append(idx)
	var i := costs.size() - 1
	while i > 0:
		@warning_ignore("integer_division")
		var p := (i - 1) / 2
		if costs[p] <= costs[i]:
			break
		var tc := costs[p]; costs[p] = costs[i]; costs[i] = tc
		var ti := indices[p]; indices[p] = indices[i]; indices[i] = ti
		i = p


func _heap_pop(costs: PackedFloat32Array, indices: PackedInt32Array) -> int:
	var top := indices[0]
	var last := costs.size() - 1
	costs[0] = costs[last]
	indices[0] = indices[last]
	costs.resize(last)
	indices.resize(last)
	var i := 0
	while true:
		var l := i * 2 + 1
		var r := l + 1
		var smallest := i
		if l < last and costs[l] < costs[smallest]:
			smallest = l
		if r < last and costs[r] < costs[smallest]:
			smallest = r
		if smallest == i:
			break
		var tc := costs[smallest]; costs[smallest] = costs[i]; costs[i] = tc
		var ti := indices[smallest]; indices[smallest] = indices[i]; indices[i] = ti
		i = smallest
	return top
