class_name ScavengerSystem
extends RefCounted
## Per-tick NPC group behavior: trip planning, abstract travel, looting,
## noise emission, and dispatch into raids once desperation is high.
##
## Economy note (no consumption this milestone, items are strictly conserved):
## scarcity comes from hoarding. Hoarder archetypes — and any group past 0.6
## desperation — take everything they can carry with no stock cap, which is
## what eventually strips regions and starves more modest groups into raiding.
## Target scoring counts only what the group would actually take, so a
## satisfied group idles instead of making pointless trips.
##
## Determinism notes: groups are iterated in id order, candidate buildings in
## id order, and items in a stable (priority, id) sort, so a given rng state
## always produces the same world. Everything a group does mid-trip lives in
## persisted fields — no transient per-visit state survives outside the db.

func tick(world: SimWorld) -> void:
	var minutes := world.minutes_of_day()
	var daytime: bool = minutes >= int(world.p("day_start_minutes")) and minutes < int(world.p("day_end_minutes"))
	for group_id in world.groups.keys():
		if not world.groups.has(group_id):
			continue  # eliminated by a raid earlier this tick
		var g: Dictionary = world.groups[group_id]
		match g.state:
			"idle":
				if daytime and world.current_tick >= g.next_decision_tick:
					_choose_trip(world, g)
			"traveling":
				if not world.buildings.has(g.target_building_id):
					_go_home(world, g)
				elif _move_toward(world, g, _building_pos(world, g.target_building_id)):
					_arrive_at_target(world, g)
			"scavenging":
				_scavenge_tick(world, g)
			"raid_travel":
				_raid_travel_tick(world, g)
			"returning":
				if _move_toward(world, g, _building_pos(world, g.home_building_id)):
					g.state = "idle"
					g.next_decision_tick = world.current_tick + world.rng.randi_range(
						int(world.p("trip_cooldown_ticks")[0]), int(world.p("trip_cooldown_ticks")[1]))


# --------------------------------------------------------------- decisions

func _choose_trip(world: SimWorld, g: Dictionary) -> void:
	# M7: a Director nudge chooses TIMING and TARGET among the already
	# desperate — eligibility (the threshold) is never bypassed.
	if g.desperation >= float(world.p("raid_threshold")):
		var nudged := DirectorSystem.take_raid_nudge(world, g.id)
		if nudged != -1:
			g.raid_target_group_id = nudged
			g.state = "raid_travel"
			world.log_event("raid", "%s sets out to raid %s (desperation %.2f)." %
				[g.name, world.groups[nudged].name, g.desperation])
			return
	if g.desperation >= float(world.p("raid_threshold")) and world.rng.randf() < float(world.p("raid_chance")):
		var victim_id := _pick_raid_victim(world, g)
		if victim_id != -1:
			g.raid_target_group_id = victim_id
			g.state = "raid_travel"
			world.log_event("raid", "%s sets out to raid %s (desperation %.2f)." %
				[g.name, world.groups[victim_id].name, g.desperation])
			return

	var target := _pick_scavenge_target(world, g)
	if target == -1:
		# Needy and nothing left worth the trip — that is what despair is.
		# A well-stocked group idling contentedly is not despair.
		if world.group_supply_days(g) < float(world.p("high_supply_days")):
			g.desperation = minf(1.0, g.desperation + float(world.p("desperation_fail_bump")) * 0.5)
		g.next_decision_tick = world.current_tick + world.rng.randi_range(6, 18)
		return
	g.target_building_id = target
	g.state = "traveling"


func _pick_scavenge_target(world: SimWorld, g: Dictionary) -> int:
	var profile := _desire_profile(world, g)
	var home := _building_pos(world, g.home_building_id)
	var occupied := {}
	for other_id in world.groups:
		if other_id != g.id:
			occupied[world.groups[other_id].home_building_id] = true

	var scored := []  # [score, building_id]
	for building_id in world.buildings:
		if occupied.has(building_id):
			continue
		var value := _building_value(world, building_id, profile)
		if value <= 0.01:
			continue
		# M7: Director route/cache biases — the same weighted-random pick,
		# with a thumb on the scale (>1 bends routes toward a district,
		# <1 is the world's generosity leaving local stocks alone).
		value *= DirectorSystem.bias_mult(world, g.id, int(world.buildings[building_id].region_id))
		var dist: float = home.distance_to(_building_pos(world, building_id))
		var score: float = value / (1.0 + dist / float(world.p("dist_score_scale")))
		scored.append([score, building_id])
	if scored.is_empty():
		return -1
	scored.sort_custom(func(a, b): return a[0] > b[0] if a[0] != b[0] else a[1] < b[1])
	if scored[0][0] < float(world.p("min_trip_value")):
		return -1

	# Weighted pick among the best few so groups don't all pile onto one spot.
	var top := scored.slice(0, mini(8, scored.size()))
	var total := 0.0
	for entry in top:
		total += entry[0]
	var roll: float = world.rng.randf() * total
	for entry in top:
		roll -= entry[0]
		if roll <= 0.0:
			return entry[1]
	return top[top.size() - 1][1]


func _pick_raid_victim(world: SimWorld, g: Dictionary) -> int:
	var my_food := world.inventory_category_total(g.inventory, "food")
	var home := _building_pos(world, g.home_building_id)
	var best_id := -1
	var best_score := 0.0
	for other_id in world.groups:
		if other_id == g.id:
			continue
		var other: Dictionary = world.groups[other_id]
		var their_food := world.inventory_category_total(other.inventory, "food")
		if their_food <= my_food:
			continue  # only raid someone who actually has more than you
		var dist := home.distance_to(_building_pos(world, other.home_building_id))
		var score := float(their_food) / (1.0 + dist / float(world.p("dist_score_scale")))
		if score > best_score:
			best_score = score
			best_id = other_id
	return best_id


## What the group wants right now: per category, a scoring weight, whether it
## would take more at all ("open"), and cached inventory totals.
func _desire_profile(world: SimWorld, g: Dictionary) -> Dictionary:
	var cv: Dictionary = world.p("category_value")
	var archetype := _archetype(world, g)
	var hoard: float = archetype.hoard
	var hoarder: bool = hoard >= 1.5 or g.desperation > 0.6
	var supply := world.group_supply_days(g)
	var food_target := int(g.member_count * float(world.p("food_units_per_member_day")) \
		* float(archetype.food_target_days) * (1.0 + g.desperation))
	var have := {
		"food": world.inventory_category_total(g.inventory, "food"),
		"medical": world.inventory_category_total(g.inventory, "medical"),
		"ammo": world.inventory_category_total(g.inventory, "ammo"),
	}
	var med_target := int(g.member_count * 3.0 * hoard)
	var ammo_target := int(g.member_count * 20.0)
	var profile := {
		"hoarder": hoarder,
		"have": have,
		"targets": { "food": food_target, "medical": med_target, "ammo": ammo_target },
		"food": {
			"weight": float(cv.food) * (2.5 if supply < float(archetype.food_target_days) else 0.6) * (1.0 + g.desperation),
			"open": hoarder or have.food < food_target,
		},
		"medical": {
			"weight": float(cv.medical) * (1.8 if have.medical < g.member_count * 2 else 0.5),
			"open": hoarder or have.medical < med_target,
		},
		"ammo": {
			"weight": float(cv.ammo) * (1.0 + g.aggression * 3.0),
			"open": (g.aggression >= 0.35 or hoarder) and have.ammo < ammo_target,
		},
		# Weapons (M5): wanted like ammo — by the aggressive and the greedy.
		"weapon": {
			"weight": float(cv.weapon) * (1.0 + g.aggression * 2.0),
			"open": g.aggression >= 0.35 or hoarder,
		},
	}
	for category in ["fuel", "tool", "comfort", "clothing"]:
		profile[category] = { "weight": float(cv[category]) * 0.5 * hoard, "open": hoarder }
	return profile


## Value of a building's remaining loot *to this group* — items the group
## would not take count for nothing.
func _building_value(world: SimWorld, building_id: int, profile: Dictionary) -> float:
	var value := 0.0
	for container_id in world.buildings[building_id].container_ids:
		var contents: Dictionary = world.containers[container_id].items
		for item_id in contents:
			var category: String = world.items[item_id].category
			if profile[category].open:
				value += contents[item_id] * float(profile[category].weight)
	return value


# ----------------------------------------------------------------- actions

func _arrive_at_target(world: SimWorld, g: Dictionary) -> void:
	g.state = "scavenging"
	g.action_ticks_left = world.rng.randi_range(
		int(world.p("scavenge_ticks")[0]), int(world.p("scavenge_ticks")[1]))
	g.trip_start_weight = world.inventory_weight(g.inventory)
	# Forced entry makes noise.
	if world.rng.randf() < float(world.p("forced_entry_chance")):
		world.emit_noise(g.x, g.y, float(world.p("forced_entry_magnitude")))
		world.log_event("noise", "%s forced entry into %s %d." %
			[g.name, world.buildings[g.target_building_id].type, g.target_building_id])


func _scavenge_tick(world: SimWorld, g: Dictionary) -> void:
	var building_id: int = g.target_building_id
	var profile := _desire_profile(world, g)
	var capacity: float = g.member_count * float(world.p("carry_per_member"))
	var taken_count := 0
	var taken_by_cat := {}

	for container_id in world.buildings[building_id].container_ids:
		var contents: Dictionary = world.containers[container_id].items
		for item_id in _items_by_priority(world, contents, profile):
			var category: String = world.items[item_id].category
			var want := _wanted_quantity(world, g, profile, item_id)
			# Don't overshoot capped targets across several stacks in one tick.
			want = maxi(0, want - int(taken_by_cat.get(category, 0)))
			if want <= 0:
				continue
			var hauled: float = world.inventory_weight(g.inventory) - g.trip_start_weight
			var weight_cap := int((capacity - hauled) / maxf(0.01, world.items[item_id].weight))
			var moved := world.transfer_item(contents, g.inventory, item_id, mini(want, weight_cap))
			if moved > 0:
				taken_count += moved
				taken_by_cat[category] = taken_by_cat.get(category, 0) + moved

	if taken_count > 0:
		var parts := []
		for category in taken_by_cat:
			parts.append("%s %d" % [category, taken_by_cat[category]])
		world.log_event("loot", "%s looted %d items (%s) from %s %d." %
			[g.name, taken_count, ", ".join(parts), world.buildings[building_id].type, building_id])

	# Aggressive groups sometimes make real noise while working.
	if world.rng.randf() < float(world.p("gunshot_chance")) * g.aggression:
		world.emit_noise(g.x, g.y, float(world.p("gunshot_magnitude")))
		world.log_event("noise", "A gunshot rings out from %s at %s %d." %
			[g.name, world.buildings[building_id].type, building_id])

	g.action_ticks_left -= 1
	var hauled_total: float = world.inventory_weight(g.inventory) - g.trip_start_weight
	var full: bool = hauled_total >= capacity - 0.5
	if g.action_ticks_left <= 0 or full or _building_value(world, building_id, profile) <= 0.01:
		if taken_count == 0 and world.group_supply_days(g) < float(world.p("high_supply_days")):
			g.desperation = minf(1.0, g.desperation + float(world.p("desperation_fail_bump")))
			world.log_event("loot", "%s found nothing useful in %s %d." %
				[g.name, world.buildings[building_id].type, building_id])
		_go_home(world, g)


func _raid_travel_tick(world: SimWorld, g: Dictionary) -> void:
	var victim_id: int = g.raid_target_group_id
	if not world.groups.has(victim_id):
		# Victim was wiped out while we marched — pick something else to do.
		g.raid_target_group_id = -1
		g.state = "idle"
		g.next_decision_tick = world.current_tick
		return
	var victim: Dictionary = world.groups[victim_id]
	if _move_toward(world, g, _building_pos(world, victim.home_building_id)):
		world.resolve_raid(g, victim)
		g.raid_target_group_id = -1
		if world.groups.has(g.id):
			_go_home(world, g)


# ----------------------------------------------------------------- helpers

## How many units of this item the group takes if offered (0 = leave it).
func _wanted_quantity(world: SimWorld, g: Dictionary, profile: Dictionary, item_id: int) -> int:
	var category: String = world.items[item_id].category
	if not profile[category].open:
		return 0
	if profile.hoarder:
		return 999999
	match category:
		"food", "medical", "ammo":
			return maxi(0, int(profile.targets[category]) - int(profile.have[category]))
		_:
			return 0  # non-hoarders leave fuel/tools/comfort ("open" was false anyway)


func _items_by_priority(world: SimWorld, contents: Dictionary, profile: Dictionary) -> Array:
	var ids := contents.keys()
	ids.sort_custom(func(a, b):
		var pa: float = profile[world.items[a].category].weight
		var pb: float = profile[world.items[b].category].weight
		return pa > pb if pa != pb else a < b)
	return ids


func _archetype(world: SimWorld, g: Dictionary) -> Dictionary:
	for archetype in world.params.groups.archetypes:
		if archetype.name == g.archetype:
			return archetype
	return world.params.groups.archetypes[0]


func _building_pos(world: SimWorld, building_id: int) -> Vector2:
	var b: Dictionary = world.buildings[building_id]
	return Vector2(b.x, b.y)


func _go_home(world: SimWorld, g: Dictionary) -> void:
	g.target_building_id = -1
	g.state = "returning"


## Moves the group toward `dest` at group speed. Returns true on arrival.
func _move_toward(world: SimWorld, g: Dictionary, dest: Vector2) -> bool:
	var pos := Vector2(g.x, g.y)
	var dist := pos.distance_to(dest)
	var speed := float(world.p("group_speed"))
	if dist <= speed:
		g.x = dest.x
		g.y = dest.y
		return true
	var next := pos + (dest - pos) / dist * speed
	g.x = next.x
	g.y = next.y
	return false
