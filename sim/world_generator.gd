class_name WorldGenerator
extends RefCounted
## Procedurally generates a complete town world into a fresh SQLite database.
## Buildings are database rows with coordinates — no geometry, no 3D.
## Layout: commercial core in the town center, residential districts on a ring
## around it, rural houses scattered in an outer annulus.
##
## Runs only on the authority (SimClock guards construction). Fully
## deterministic for a given seed + params file.


static func generate(db_path: String, seed_value: int, params: Dictionary) -> bool:
	var global_path := ProjectSettings.globalize_path(db_path)
	DirAccess.make_dir_recursive_absolute(global_path.get_base_dir())
	if FileAccess.file_exists(global_path):
		DirAccess.remove_absolute(global_path)

	var db := SimDB.new()
	if not db.open(db_path):
		return false
	db.run_script(FileAccess.get_file_as_string("res://data/schema.sql"))

	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value

	var catalog: Array = _load_json("res://data/item_catalog.json")
	var catalog_categories := {}
	for item in catalog:
		catalog_categories[item.name] = item.category
	var center: Vector2 = Vector2(params.world.center[0], params.world.center[1])

	db.begin()

	# --- item catalog ---
	var item_id_by_name := {}
	var next_item_id := 1
	for item in catalog:
		db.exec("INSERT INTO item_catalog (id, name, category, weight, spoils, perish_days) VALUES (?, ?, ?, ?, ?, ?)",
			[next_item_id, item.name, item.category, item.weight, int(item.spoils),
			int(item.get("perish_days", 0))])
		item_id_by_name[item.name] = next_item_id
		next_item_id += 1

	# --- regions ---
	var regions := []  # {id, kind, center, radius}
	var next_region_id := 1
	var rp: Dictionary = params.regions
	regions.append({ "id": next_region_id, "name": "Downtown", "kind": "commercial",
		"center": center, "radius": rp.commercial.radius, "density": rp.commercial.zombie_density })
	next_region_id += 1
	var res_names := ["Northside", "Eastfield", "Southgate", "Westbrook"]
	for i in int(rp.residential.count):
		var angle := TAU * (float(i) / float(rp.residential.count)) + TAU / 8.0
		var rcenter := center + Vector2.from_angle(angle) * float(rp.residential.ring_distance)
		regions.append({ "id": next_region_id, "name": res_names[i % res_names.size()], "kind": "residential",
			"center": rcenter, "radius": rp.residential.radius, "density": rp.residential.zombie_density })
		next_region_id += 1
	regions.append({ "id": next_region_id, "name": "Outskirts", "kind": "rural",
		"center": center, "radius": rp.rural.outer, "density": rp.rural.zombie_density })
	# M6: the grid dies region by region on a seeded schedule; commercial gets
	# a small grace (substations get attention while anyone's still trying).
	for region in regions:
		var fail_day: int = rng.randi_range(int(params.tuning.power_fail_day_min),
			int(params.tuning.power_fail_day_max))
		if region.kind == "commercial":
			fail_day = mini(fail_day + 4, int(params.tuning.power_fail_day_max))
		region["power_fail_day"] = fail_day
		db.exec("INSERT INTO regions (id, name, kind, center_x, center_y, radius, zombie_density, power_fail_day) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
			[region.id, region.name, region.kind, region.center.x, region.center.y, region.radius,
			region.density, fail_day])

	# --- buildings ---
	var buildings := []  # {id, type, pos, region_id}
	var next_building_id := 1
	var bp: Dictionary = params.buildings

	# Commercial core: gaussian scatter around the town center, with minimum
	# separation so physical footprints never interpenetrate (M3 streams real
	# geometry; largest commercial footprint is 20 m, 34 m spacing leaves
	# street room). This changed world seeding vs M1/M2 — noted in DESIGN.md.
	var commercial_region: Dictionary = regions[0]
	var commercial_spots: Array[Vector2] = []
	for type in bp.commercial:
		for i in int(bp.commercial[type]):
			var pos := _separated_point(rng, center, commercial_region.radius, commercial_spots, 34.0)
			commercial_spots.append(pos)
			buildings.append({ "id": next_building_id, "type": type, "pos": pos, "region_id": commercial_region.id })
			next_building_id += 1

	# Residential districts: jittered street grid inside each region circle.
	for region in regions:
		if region.kind != "residential":
			continue
		var spots := _grid_points(region.center, region.radius, bp.residential_grid_spacing)
		var house_count := int(bp.residential.house)
		var spot_idx := 0
		for i in house_count:
			if spot_idx >= spots.size():
				break
			var jitter := Vector2(rng.randf_range(-bp.residential_jitter, bp.residential_jitter),
				rng.randf_range(-bp.residential_jitter, bp.residential_jitter))
			buildings.append({ "id": next_building_id, "type": "house", "pos": spots[spot_idx] + jitter, "region_id": region.id })
			next_building_id += 1
			spot_idx += 1
		for i in int(bp.residential.gas_station):
			var pos: Vector2 = region.center + Vector2.from_angle(rng.randf() * TAU) * region.radius * 0.9
			buildings.append({ "id": next_building_id, "type": "gas_station", "pos": pos, "region_id": region.id })
			next_building_id += 1

	# Rural edge: scattered in an annulus, minimum 26 m apart for the same
	# physical-footprint reason.
	var rural_region: Dictionary = regions[regions.size() - 1]
	var rural_spots: Array[Vector2] = []
	for type in bp.rural:
		for i in int(bp.rural[type]):
			var pos := Vector2.ZERO
			for attempt in 40:
				var angle := rng.randf() * TAU
				var dist := rng.randf_range(rp.rural.inner, rp.rural.outer)
				pos = center + Vector2.from_angle(angle) * dist
				if _min_dist(pos, rural_spots) >= 26.0:
					break
			rural_spots.append(pos)
			buildings.append({ "id": next_building_id, "type": type, "pos": pos, "region_id": rural_region.id })
			next_building_id += 1

	# --- containers + loot (the finite world supply) ---
	var next_container_id := 1
	var loot_tables: Dictionary = params.loot_tables
	for building in buildings:
		# Building row goes in first (containers reference it); stock is
		# counted while seeding and written back after.
		db.exec("INSERT INTO buildings (id, type, x, y, region_id, initial_stock) VALUES (?, ?, ?, ?, ?, 0)",
			[building.id, building.type, building.pos.x, building.pos.y, building.region_id])
		var initial_stock := 0
		var food_scale: float = float(params.tuning.get("food_seed_scale", 1.0))
		for container_def in loot_tables[building.type]:
			var count: int = rng.randi_range(int(container_def.count[0]), int(container_def.count[1]))
			for c in count:
				db.exec("INSERT INTO containers (id, building_id, container_type) VALUES (?, ?, ?)",
					[next_container_id, building.id, container_def.type])
				for roll in container_def.rolls:
					if rng.randf() < float(roll[1]):
						var qty: int = rng.randi_range(int(roll[2]), int(roll[3]))
						# M6: groups genuinely eat now — food seeding scales up
						# from the M1 hoarding-scarcity levels to attrition
						# levels (tuned via 30-day story runs, see DESIGN.md).
						if catalog_categories.get(roll[0], "") == "food":
							qty = int(round(qty * food_scale))
						if qty > 0:
							db.exec("INSERT INTO container_items (container_id, item_id, quantity) VALUES (?, ?, ?)",
								[next_container_id, item_id_by_name[roll[0]], qty])
							initial_stock += qty
				next_container_id += 1
		db.exec("UPDATE buildings SET initial_stock = ? WHERE id = ?", [initial_stock, building.id])

	# --- NPC groups ---
	var gp: Dictionary = params.groups
	var group_count: int = rng.randi_range(int(gp.count[0]), int(gp.count[1]))
	var names: Array = gp.name_pool.duplicate()
	var home_candidates := buildings.filter(func(b): return b.type == "house" and b.region_id != commercial_region.id)
	var food_per_day: float = params.tuning.food_units_per_member_day
	var next_group_id := 1
	for i in group_count:
		var archetype: Dictionary = gp.archetypes[i % gp.archetypes.size()]
		var name: String = names.pop_at(rng.randi_range(0, names.size() - 1))
		var home: Dictionary = home_candidates.pop_at(rng.randi_range(0, home_candidates.size() - 1))
		var members: int = rng.randi_range(int(gp.member_count[0]), int(gp.member_count[1]))
		var aggression: float = rng.randf_range(archetype.aggression[0], archetype.aggression[1])
		db.exec("INSERT INTO npc_groups (id, name, archetype, home_region, home_building_id, member_count, aggression, desperation, x, y, state, next_decision_tick) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'idle', ?)",
			[next_group_id, name, archetype.name, home.region_id, home.id, members, aggression,
			rng.randf_range(0.05, 0.2), home.pos.x, home.pos.y, rng.randi_range(0, 12)])
		# Starter supplies: a couple of days of food and water per member.
		var starter_food := int(ceil(members * food_per_day * float(gp.starter_food_days) * 0.6))
		var starter_water := int(ceil(members * float(gp.starter_food_days) * 1.2))
		db.exec("INSERT INTO group_inventory (group_id, item_id, quantity) VALUES (?, ?, ?)",
			[next_group_id, item_id_by_name["canned_food"], starter_food])
		db.exec("INSERT INTO group_inventory (group_id, item_id, quantity) VALUES (?, ?, ?)",
			[next_group_id, item_id_by_name["water_bottle"], starter_water])
		next_group_id += 1

	# --- world state ---
	# rng_state snapshots the generator stream so the sim continues a fresh,
	# deterministic sequence unrelated to what generation consumed.
	var initial_zombies := 0.0
	for region in regions:
		initial_zombies += float(region.density)
	var water_fail_day: int = rng.randi_range(int(params.tuning.water_fail_day_min),
		int(params.tuning.water_fail_day_max))
	db.exec("INSERT INTO world_state (id, current_tick, world_seed, days_since_outbreak, ingame_datetime, rng_state, next_noise_id, next_horde_id, initial_zombies, zombies_killed, water_fail_day) VALUES (1, 0, ?, 0, 'Day 0 06:00', ?, 1, 1, ?, 0, ?)",
		[seed_value, rng.state, initial_zombies, water_fail_day])

	db.commit()
	db.close()
	print("WorldGenerator: generated %d buildings, %d containers, %d groups (seed %d) -> %s" %
		[buildings.size(), next_container_id - 1, group_count, seed_value, db_path])
	return true


static func _load_json(path: String):
	return JSON.parse_string(FileAccess.get_file_as_string(path))


static func _gauss_point(rng: RandomNumberGenerator, center: Vector2, radius: float) -> Vector2:
	var r: float = clampf(absf(rng.randfn(0.0, radius / 2.2)), 0.0, radius)
	return center + Vector2.from_angle(rng.randf() * TAU) * r


static func _min_dist(pos: Vector2, others: Array[Vector2]) -> float:
	var best := INF
	for other in others:
		best = minf(best, pos.distance_to(other))
	return best


static func _separated_point(rng: RandomNumberGenerator, center: Vector2, radius: float,
		others: Array[Vector2], min_separation: float) -> Vector2:
	var pos := Vector2.ZERO
	for attempt in 40:
		pos = _gauss_point(rng, center, radius)
		if _min_dist(pos, others) >= min_separation:
			return pos
	return pos


## Street-grid points inside a circle, ordered row-major (deterministic).
static func _grid_points(center: Vector2, radius: float, spacing: float) -> Array:
	var points := []
	var steps := int(radius * 2.0 / spacing)
	for row in steps + 1:
		for col in steps + 1:
			var p := center + Vector2(col * spacing - radius, row * spacing - radius)
			if p.distance_to(center) <= radius:
				points.append(p)
	return points
