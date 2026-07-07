class_name HordeSystem
extends RefCounted
## Horde behavior: chase the strongest audible stimulus, linger when things go
## quiet, slowly disperse back into ambient density, absorb ambient zombies
## along the way, and merge with other hordes they run into.


func tick(world: SimWorld) -> void:
	var sense := float(world.p("horde_sense_radius"))
	var speed := float(world.p("horde_speed"))
	var arrive := float(world.p("horde_arrive_dist"))

	for horde_id in world.hordes.keys():
		if not world.hordes.has(horde_id):
			continue  # merged away earlier in this loop
		var h: Dictionary = world.hordes[horde_id]
		var pos := Vector2(h.x, h.y)

		# Retarget onto the loudest thing in earshot.
		var best_score := 0.0
		var best_pos := Vector2.ZERO
		var heard := false
		for ev in world.noise_events:
			var dist: float = pos.distance_to(Vector2(ev.x, ev.y))
			if dist > sense:
				continue
			var score: float = ev.magnitude / (1.0 + dist / 300.0)
			if score > best_score:
				best_score = score
				best_pos = Vector2(ev.x, ev.y)
				heard = true
		if heard:
			h.target_x = best_pos.x
			h.target_y = best_pos.y
			h.has_target = true
			h.ticks_since_stimulus = 0
		else:
			h.ticks_since_stimulus += 1

		if h.has_target:
			var dest := Vector2(h.target_x, h.target_y)
			var dist := pos.distance_to(dest)
			if dist <= maxf(speed, arrive):
				h.x = dest.x
				h.y = dest.y
				h.has_target = false  # arrived; linger here
			else:
				var next := pos + (dest - pos) / dist * speed
				h.x = next.x
				h.y = next.y

		# Absorb ambient density the horde passes through.
		for region_id in world.regions:
			var region: Dictionary = world.regions[region_id]
			if Vector2(h.x, h.y).distance_to(Vector2(region.cx, region.cy)) < region.radius + float(world.p("horde_absorb_radius")):
				var pull: float = region.density * float(world.p("horde_absorb_rate"))
				region.density -= pull
				h.size += pull

		# Quiet too long: bleed back into the ambient population.
		if h.ticks_since_stimulus > int(world.p("horde_linger_ticks")):
			var kept: float = h.size * float(world.p("horde_decay"))
			world.regions[world.nearest_region_id(h.x, h.y)].density += h.size - kept
			h.size = kept
			if h.size < float(world.p("horde_min_size")):
				world.regions[world.nearest_region_id(h.x, h.y)].density += h.size
				world.hordes.erase(horde_id)
				world.log_event("horde", "Horde %d dispersed near (%.0f, %.0f)." % [horde_id, h.x, h.y])

	_merge_hordes(world)


func _merge_hordes(world: SimWorld) -> void:
	var ids := world.hordes.keys()
	var merge_dist := float(world.p("horde_merge_dist"))
	for i in ids.size():
		for j in range(i + 1, ids.size()):
			var id_a: int = ids[i]
			var id_b: int = ids[j]
			if not (world.hordes.has(id_a) and world.hordes.has(id_b)):
				continue
			var a: Dictionary = world.hordes[id_a]
			var b: Dictionary = world.hordes[id_b]
			if Vector2(a.x, a.y).distance_to(Vector2(b.x, b.y)) < merge_dist:
				var big: int = id_a if a.size >= b.size else id_b
				var small: int = id_b if big == id_a else id_a
				world.hordes[big].size += world.hordes[small].size
				world.hordes.erase(small)
				world.log_event("horde", "Hordes %d and %d merged into one of %.0f." %
					[id_a, id_b, world.hordes[big].size])
