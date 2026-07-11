class_name NoiseSystem
extends RefCounted
## Noise propagation. Each event's magnitude decays every tick; while alive it
## pulls ambient zombies out of nearby regions ("drifters"). Overlapping noise
## responses merge: clustered events whose combined drifters cross a threshold
## collapse into a horde entity (or reinforce one already nearby).


func emit(world: SimWorld, x: float, y: float, magnitude: float) -> void:
	world.noise_events.append({
		"id": world.next_noise_id, "x": x, "y": y,
		"magnitude": magnitude, "initial_mag": magnitude,
		"tick_created": world.current_tick, "drifters": 0.0,
	})
	world.next_noise_id += 1


func tick(world: SimWorld) -> void:
	var radius_per_mag := float(world.p("noise_radius_per_magnitude"))
	var response_rate := float(world.p("zombie_response_rate"))

	# Draw ambient zombies toward each active noise, then decay it. M7: the
	# Director's quiet windows damp the pull around the badly hurt — grace
	# expressed through the same pipeline as pressure.
	for ev in world.noise_events:
		var reach: float = ev.magnitude * radius_per_mag
		var quiet := DirectorSystem.quiet_factor(world, ev.x, ev.y)
		for region_id in world.regions:
			var region: Dictionary = world.regions[region_id]
			var dist: float = Vector2(ev.x, ev.y).distance_to(Vector2(region.cx, region.cy))
			if dist < reach + region.radius:
				var pull: float = region.density * response_rate * minf(1.0, ev.magnitude / 100.0) * quiet
				pull = minf(pull, region.density)
				region.density -= pull
				ev.drifters += pull
		ev.magnitude *= float(world.p("noise_decay"))

	_form_hordes(world)
	_expire(world)


## Cluster noise events (union-find over pairwise distance) and turn each
## cluster's accumulated drifters into a horde once past the threshold.
func _form_hordes(world: SimWorld) -> void:
	var events := world.noise_events
	if events.is_empty():
		return
	var merge_radius := float(world.p("noise_merge_radius"))
	var parent := range(events.size())
	for i in events.size():
		for j in range(i + 1, events.size()):
			var a: Dictionary = events[i]
			var b: Dictionary = events[j]
			if Vector2(a.x, a.y).distance_to(Vector2(b.x, b.y)) < merge_radius:
				parent[_find(parent, j)] = _find(parent, i)

	var clusters := {}  # root index -> [event, ...]
	for i in events.size():
		var root: int = _find(parent, i)
		if not clusters.has(root):
			clusters[root] = []
		clusters[root].append(events[i])

	for root in clusters:
		var cluster: Array = clusters[root]
		var total := 0.0
		for ev in cluster:
			total += ev.drifters
		if total < float(world.p("horde_form_threshold")):
			continue
		# Drifter-weighted centroid of the cluster.
		var centroid := Vector2.ZERO
		for ev in cluster:
			centroid += Vector2(ev.x, ev.y) * (ev.drifters / total)
		for ev in cluster:
			ev.drifters = 0.0

		var nearby := _nearest_horde(world, centroid, float(world.p("noise_merge_radius")) * 1.5)
		if nearby != -1:
			world.hordes[nearby].size += total
			world.hordes[nearby].ticks_since_stimulus = 0
			world.log_event("horde", "Horde %d swells to %.0f as more zombies pour in at (%.0f, %.0f)." %
				[nearby, world.hordes[nearby].size, centroid.x, centroid.y])
		else:
			var horde_id := world.next_horde_id
			world.next_horde_id += 1
			world.hordes[horde_id] = { "x": centroid.x, "y": centroid.y, "size": total,
				"target_x": centroid.x, "target_y": centroid.y, "has_target": false, "ticks_since_stimulus": 0 }
			world.log_event("horde", "A horde of %.0f formed at (%.0f, %.0f) drawn by clustered noise." %
				[total, centroid.x, centroid.y])


## Spent noise events die; any drifters that never reached horde mass wander
## back into the nearest region's ambient density (zombies are conserved too).
func _expire(world: SimWorld) -> void:
	var min_mag := float(world.p("noise_min_magnitude"))
	var kept := []
	for ev in world.noise_events:
		if ev.magnitude >= min_mag:
			kept.append(ev)
			continue
		if ev.drifters > 0.0:
			world.regions[world.nearest_region_id(ev.x, ev.y)].density += ev.drifters
	world.noise_events = kept


func _nearest_horde(world: SimWorld, pos: Vector2, max_dist: float) -> int:
	var best_id := -1
	var best_dist := max_dist
	for horde_id in world.hordes:
		var h: Dictionary = world.hordes[horde_id]
		var d: float = pos.distance_to(Vector2(h.x, h.y))
		if d < best_dist:
			best_dist = d
			best_id = horde_id
	return best_id


func _find(parent: Array, i: int) -> int:
	while parent[i] != i:
		parent[i] = parent[parent[i]]
		i = parent[i]
	return i
