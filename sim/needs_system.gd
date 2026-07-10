class_name NeedsSystem
extends RefCounted
## Milestone 6: needs and the consumed world. Pure sim logic like BodySystem —
## host-only, no scene tree, progressed exclusively by advance_tick.
##
## THE TWO-RATE MODEL (the milestone's load-bearing decision, see DESIGN.md):
## there is ONE clock (ticks) but TWO RATE FAMILIES. World phenomena — group
## meals, spoilage, grid decay, the M5 infection/wound rolls — run on
## SIM-CALENDAR rates (per-day). Body-need phenomena run on PLAY-TIME-ANCHORED
## rates: per-tick deltas calibrated in real minutes at NORMAL speed (1 tick =
## 1 s), so hunger bites over ~55 minutes of play regardless of the sim
## calendar saying nine days passed. Fast-forward accelerates both families
## together (sleeping makes you hungrier), and everything stays deterministic
## because rates are constants and rolls consume world.rng in fixed order.
##
## SECRECY: player needs are host-only truth like conditions. Nothing here is
## replicated; the only outputs are BodySystem's presentation functions.

const MEAL_RING := 4   # recent meals remembered for diet monotony


static func _per_tick(world: SimWorld, minutes_key: String) -> float:
	# minutes-of-play → per-tick delta (1 tick == 1 real second at 1x).
	return 1.0 / (float(world.p(minutes_key)) * 60.0)


# ------------------------------------------------------------ per-tick body

static func tick(world: SimWorld) -> void:
	if world.player_needs.is_empty():
		return
	var ids := world.player_needs.keys()
	ids.sort()
	for player_id in ids:
		_tick_player(world, player_id)


static func _tick_player(world: SimWorld, player_id: int) -> void:
	var needs: Dictionary = world.player_needs[player_id]
	var ctx := world.context_for(player_id)
	var exertion: float = float(ctx.exertion)

	# Hunger / thirst / sleep pressure climb toward 1 (deficits).
	needs.hunger = minf(1.0, needs.hunger + _per_tick(world, "need_hunger_full_min") * exertion)
	needs.thirst = minf(1.0, needs.thirst + _per_tick(world, "need_thirst_full_min") * exertion)
	var sleep_rate := _per_tick(world, "need_sleep_full_min") \
		* (1.0 + float(ctx.trauma01) * (float(world.p("need_trauma_sleep_factor")) - 1.0)) \
		* (exertion if exertion > 1.0 else 1.0)
	if ctx.sleeping:
		needs.sleep = maxf(0.0, needs.sleep - _per_tick(world, "sleep_restore_min"))
	else:
		needs.sleep = minf(1.0, needs.sleep + sleep_rate)

	# Warmth: an exposure model. THE RECORDED EXCEPTION to play-time rates
	# (see DESIGN.md): the stimulus is the sim's day/night cycle, so the
	# response anchors to it — one unprotected night outdoors reaches
	# hypothermia; a coat buys most of a second; indoors is shelter. Cold
	# nights are the baseline weather until a real weather system exists;
	# wet status is stubbed for later.
	var minutes := world.minutes_of_day()
	var night: bool = minutes < 360 or minutes >= 1200
	var night_ticks := 60.0   # 20:00-06:00 at 10 in-game minutes per tick
	if ctx.indoors:
		needs.warmth = minf(1.0, needs.warmth + 1.0 / float(world.p("warmth_recover_ticks")))
	else:
		var drain: float = float(world.p("warmth_night_drain")) / night_ticks
		if not night:
			drain *= float(world.p("warmth_day_drain_factor"))
		if _wearing_clothing(world, player_id):
			drain *= float(world.p("warmth_coat_factor"))
		# Warmth continues below zero: the depth of cold IS the escalation
		# clock, so no transient timers exist to break save/reload resume.
		needs.warmth = maxf(-0.5, needs.warmth - drain)

	# Morale drifts: darkness and isolation wear; company mends; pain gnaws.
	var per_min := 1.0 / 60.0
	if ctx.dark:
		needs.morale -= float(world.p("morale_dark_per_min")) * per_min
	if ctx.isolated:
		needs.morale -= float(world.p("morale_isolation_per_min")) * per_min
	if ctx.company:
		needs.morale += float(world.p("morale_company_per_min")) * per_min
	var pain_sev := 0
	for row in world.conditions_for(player_id):
		if not row.treated and row.condition in ["scratch", "laceration", "bite", "fracture", "sprain"]:
			pain_sev += int(row.severity)
	needs.morale -= float(world.p("morale_pain_per_min_per_sev")) * pain_sev * per_min
	# A carried comfort item is a pocket to hold onto — morale won't drift
	# below its floor while one is on you (events can still push it lower).
	var floor_value := 0.0
	if _carrying_comfort(world, player_id):
		floor_value = float(world.p("morale_carried_comfort_floor"))
	if needs.morale >= floor_value:
		needs.morale = maxf(floor_value, needs.morale)
	needs.morale = clampf(needs.morale, 0.0, 1.0)

	_apply_deficit_conditions(world, player_id, needs)


static func _wearing_clothing(world: SimWorld, player_id: int) -> bool:
	# Worn = carried, this milestone: no equip UI yet (noted in DESIGN.md).
	var inv := world.player_inventory(player_id)
	for item_id in inv:
		if world.items[item_id].category == "clothing":
			return true
	return false


static func _carrying_comfort(world: SimWorld, player_id: int) -> bool:
	var inv := world.player_inventory(player_id)
	for item_id in inv:
		if world.items[item_id].category == "comfort":
			return true
	return false


## Deep deficits become conditions in the M5 stack — with hysteresis, so a
## threshold isn't re-crossed every tick.
static func _apply_deficit_conditions(world: SimWorld, player_id: int, needs: Dictionary) -> void:
	_threshold_condition(world, player_id, "weakness", needs.hunger,
		float(world.p("need_hunger_weak_at")), float(world.p("need_hunger_sev2_at")))
	_threshold_condition(world, player_id, "dehydration", needs.thirst,
		float(world.p("need_thirst_dehydrated_at")), float(world.p("need_thirst_sev2_at")))
	# Hypothermia: severity is the depth of cold (warmth may run below zero).
	var cold_sev := 0
	if needs.warmth <= float(world.p("hypothermia_at")):
		cold_sev = 1
	if needs.warmth <= 0.0:
		cold_sev = 2
	if needs.warmth <= -0.3:
		cold_sev = 3
	var existing := BodySystem.find_condition(world, player_id, "body", "hypothermia")
	if cold_sev == 0:
		if not existing.is_empty() and needs.warmth > float(world.p("hypothermia_at")) + 0.1:
			BodySystem.remove_condition(world, player_id, "body", "hypothermia")
	elif existing.is_empty():
		BodySystem.add_condition(world, player_id, "body", "hypothermia", cold_sev)
	elif int(existing.severity) != cold_sev:
		existing.severity = cold_sev


static func _threshold_condition(world: SimWorld, player_id: int, condition: String,
		value: float, sev1_at: float, sev2_at: float) -> void:
	var sev := 0
	if value >= sev1_at:
		sev = 1
	if value >= sev2_at:
		sev = 2
	var existing := BodySystem.find_condition(world, player_id, "body", condition)
	if sev == 0:
		if not existing.is_empty() and value < sev1_at - 0.08:
			BodySystem.remove_condition(world, player_id, "body", condition)
	elif existing.is_empty():
		BodySystem.add_condition(world, player_id, "body", condition, sev)
	elif int(existing.severity) != sev:
		existing.severity = sev


# --------------------------------------------------- player satisfaction

const MEAL_PRIORITY := ["fresh_produce", "spoiled_food", "dried_meat", "dried_beans",
	"canned_food", "mre"]   # perishables first — eat what won't keep

## Eat the best carried food. `hot` is the caller's context judgment (indoors
## at a powered kitchen); `sick_roll` is the caller's rng (spoiled food risks
## the mundane gut, one more thing sharing early fever symptoms).
static func consume_meal(world: SimWorld, player_id: int, hot: bool, sick_roll: float) -> Dictionary:
	var inv := world.player_inventory(player_id)
	var restore: Dictionary = world.p("food_restore")
	var pick := -1
	for food_name in MEAL_PRIORITY:
		var item_id := world.item_id_by_name(food_name)
		if item_id != -1 and inv.get(item_id, 0) > 0:
			pick = item_id
			break
	if pick == -1:
		return { "ok": false, "reason": "You have nothing to eat." }
	var item_name: String = world.items[pick].name
	world.consume_item("player:%d" % player_id, inv, pick, 1, "meal")
	var needs := world.needs_for(player_id)
	needs.hunger = maxf(0.0, needs.hunger - float(restore.get(item_name, 0.45)))

	# Morale: hot beats cold, and the fourth can of the same thing beats
	# nothing but barely (diet monotony).
	var recent: PackedStringArray = str(needs.last_meals).split(",", false)
	var repeats := 0
	for entry in recent:
		if entry == item_name:
			repeats += 1
	var boost: float = float(world.p("morale_meal_hot")) if hot else float(world.p("morale_meal_cold"))
	if repeats >= 2:
		boost *= float(world.p("morale_monotony_factor"))
	needs.morale = clampf(needs.morale + boost, 0.0, 1.0)
	recent.append(item_name)
	while recent.size() > MEAL_RING:
		recent.remove_at(0)
	needs.last_meals = ",".join(recent)

	var message: String
	if item_name == "spoiled_food":
		message = "You force it down. It tastes like a mistake."
		if sick_roll < float(world.p("spoiled_sickness_chance")):
			BodySystem.add_condition(world, player_id, "body", "gut_sickness", 1)
	elif hot:
		message = "A hot meal. For a few minutes the world is somewhere else."
	else:
		message = "Cold %s, straight from the container." % item_name.replace("_", " ")
	world.log_event("body", "Survivor %d ate %s%s." % [player_id, item_name, " (hot)" if hot else ""])
	return { "ok": true, "item": item_name, "message": message }


static func consume_drink(world: SimWorld, player_id: int) -> Dictionary:
	var inv := world.player_inventory(player_id)
	var water_id := world.item_id_by_name("water_bottle")
	var empty_id := world.item_id_by_name("empty_bottle")
	if inv.get(water_id, 0) <= 0:
		return { "ok": false, "reason": "No water left." }
	# The bottle comes back empty — a conversion, both sides ledgered.
	world.convert_item("player:%d" % player_id, inv, water_id, empty_id, 1, "drink")
	var needs := world.needs_for(player_id)
	needs.thirst = maxf(0.0, needs.thirst - float(world.p("drink_restore")))
	world.log_event("body", "Survivor %d drank water." % player_id)
	return { "ok": true, "item": "water_bottle", "message": "You drink. It helps more than you expected." }


const COMFORT_CONSUMABLE := ["whiskey", "cigarettes", "book"]   # books get read once, out here

static func consume_comfort(world: SimWorld, player_id: int) -> Dictionary:
	var inv := world.player_inventory(player_id)
	var pick := -1
	for comfort_name in COMFORT_CONSUMABLE:
		var item_id := world.item_id_by_name(comfort_name)
		if item_id != -1 and inv.get(item_id, 0) > 0:
			pick = item_id
			break
	if pick == -1:
		return { "ok": false, "reason": "Nothing comforting to reach for." }
	var item_name: String = world.items[pick].name
	world.consume_item("player:%d" % player_id, inv, pick, 1, "comfort")
	var needs := world.needs_for(player_id)
	needs.morale = clampf(needs.morale + float(world.p("morale_comfort_consume")), 0.0, 1.0)
	world.log_event("body", "Survivor %d took comfort in %s." % [player_id, item_name])
	var messages := { "whiskey": "The burn settles into warmth.",
		"cigarettes": "Smoke, and thirty seconds of quiet.",
		"book": "A chapter of somebody else's problems." }
	return { "ok": true, "item": item_name, "message": messages.get(item_name, "A small mercy.") }


## Tap fill while the municipal water runs: empties become water, ledgered as
## inflow — the town's water tower is an external supply until it isn't.
static func fill_bottle(world: SimWorld, player_id: int) -> Dictionary:
	if not world.water_on():
		return { "ok": false, "reason": "The tap coughs air. Nothing comes." }
	var inv := world.player_inventory(player_id)
	var empty_id := world.item_id_by_name("empty_bottle")
	var water_id := world.item_id_by_name("water_bottle")
	if inv.get(empty_id, 0) <= 0:
		return { "ok": false, "reason": "Nothing to fill." }
	world.consume_item("player:%d" % player_id, inv, empty_id, 1, "tap_fill_empty")
	world.spawn_item("player:%d" % player_id, inv, water_id, 1, "tap_fill")
	world.log_event("body", "Survivor %d filled a bottle at the tap." % player_id)
	return { "ok": true, "item": "water_bottle", "message": "The tap still runs. Small miracles." }


## Completed safe sleep: the morale reward for the vulnerability decision.
static func on_safe_sleep(world: SimWorld, player_id: int, indoors: bool) -> void:
	var needs := world.needs_for(player_id)
	if indoors:
		needs.morale = clampf(needs.morale + float(world.p("morale_safe_sleep")), 0.0, 1.0)


static func on_kill(world: SimWorld, player_id: int) -> void:
	var needs := world.needs_for(player_id)
	needs.morale = clampf(needs.morale - float(world.p("morale_kill_hit")), 0.0, 1.0)


static func on_witness_down(world: SimWorld, player_id: int) -> void:
	var needs := world.needs_for(player_id)
	needs.morale = clampf(needs.morale - float(world.p("morale_witness_down_hit")), 0.0, 1.0)


# ------------------------------------------------------- groups eat (daily)

## True depletion: every group covers member_count * food_units_per_member_day
## from its inventory through the ledger, perishables first. The shortfall
## fraction (0 fed .. 1 starved) is left on the group dict for the SAME-TICK
## desperation update; consecutive full-failure days walk toward attrition.
static func daily_group_meals(world: SimWorld) -> void:
	var group_ids := world.groups.keys()
	group_ids.sort()
	for group_id in group_ids:
		var g: Dictionary = world.groups[group_id]
		var need := int(ceil(g.member_count * float(world.p("food_units_per_member_day"))))
		var eaten := 0
		for food_name in MEAL_PRIORITY:
			if eaten >= need:
				break
			var item_id := world.item_id_by_name(food_name)
			if item_id == -1:
				continue
			eaten += world.consume_item("group:%d" % group_id, g.inventory, item_id, need - eaten, "meal")
		var shortfall := 1.0 - float(eaten) / float(need)
		g["meal_shortfall"] = shortfall
		if shortfall >= 0.99:
			g.starve_days = int(g.starve_days) + 1
			if int(g.starve_days) == 1:
				world.log_event("group", "%s has nothing left to eat." % g.name)
			if int(g.starve_days) >= int(world.p("starvation_days_to_attrition")):
				g.member_count -= 1
				world.log_event("group", "%s lost someone to starvation. %d remain." %
					[g.name, g.member_count], { "group": group_id, "cause": "starvation" })
				if g.member_count <= 0:
					_starve_out(world, g)
		elif shortfall <= 0.01:
			g.starve_days = 0
		# Partial meals hold the count where it is: hungry, not dying today.


## A starved-out camp doesn't vanish into thin air: whatever it still held is
## left in its home building's containers (conservation is exact; the town
## can loot the sad remainder).
static func _starve_out(world: SimWorld, g: Dictionary) -> void:
	var home_id: int = g.home_building_id
	if world.buildings.has(home_id) and not world.buildings[home_id].container_ids.is_empty():
		var container: Dictionary = world.containers[world.buildings[home_id].container_ids[0]]
		for item_id in g.inventory.keys():
			world.transfer_item(g.inventory, container.items, item_id, g.inventory[item_id])
	world.groups.erase(g.id)
	world.log_event("group", "%s starved out. Their camp stands empty." % g.name,
		{ "dead": g.id, "cause": "starvation" })


# ------------------------------------------------- spoilage (daily, world)

## Perishables outside powered refrigeration convert to the spoiled variant
## on a daily hidden roll with expected lifetime = perish_days. Conversion,
## not deletion: both sides hit the ledger, and eating the result is its own
## gamble. Deterministic: containers, groups, players in sorted id order.
static func daily_spoilage(world: SimWorld) -> void:
	var spoiled_id := world.item_id_by_name("spoiled_food")
	if spoiled_id == -1:
		return
	var perishables := []
	for item_id in world.items:
		if int(world.items[item_id].get("perish_days", 0)) > 0:
			perishables.append(item_id)
	if perishables.is_empty():
		return

	var container_ids := world.containers.keys()
	container_ids.sort()
	for container_id in container_ids:
		var container: Dictionary = world.containers[container_id]
		var building: Dictionary = world.buildings[container.building_id]
		var refrigerated: bool = container.type == "fridge" and world.region_powered(building.region_id)
		if refrigerated:
			continue
		_spoil_inventory(world, "world", container.items, perishables, spoiled_id)

	var group_ids := world.groups.keys()
	group_ids.sort()
	for group_id in group_ids:
		_spoil_inventory(world, "group:%d" % group_id, world.groups[group_id].inventory, perishables, spoiled_id)

	var player_ids := world.player_inventories.keys()
	player_ids.sort()
	for player_id in player_ids:
		_spoil_inventory(world, "player:%d" % player_id, world.player_inventories[player_id], perishables, spoiled_id)


static func _spoil_inventory(world: SimWorld, owner: String, inv: Dictionary,
		perishables: Array, spoiled_id: int) -> void:
	for item_id in perishables:
		var qty: int = inv.get(item_id, 0)
		if qty <= 0:
			continue
		var daily_chance := 1.0 / float(world.items[item_id].perish_days)
		var doomed := 0
		for i in qty:
			if world.rng.randf() < daily_chance:
				doomed += 1
		if doomed > 0:
			world.convert_item(owner, inv, item_id, spoiled_id, doomed, "spoiled")


# --------------------------------------- infrastructure timeline (daily)

## Pure schedule against seeded fail days; this pass only ANNOUNCES the
## transitions (the powered/water_on functions are stateless). The lights
## going out is town news — it belongs in the same event log as everything.
static func daily_infrastructure(world: SimWorld) -> void:
	for region_id in world.regions:
		var region: Dictionary = world.regions[region_id]
		if world.days_since_outbreak == int(region.power_fail_day):
			world.log_event("world", "The lights went out across %s." % region.name,
				{ "region": region_id, "event": "power_failed" })
	if world.days_since_outbreak == world.water_fail_day:
		world.log_event("world", "The taps ran dry today. Municipal water is finished.",
			{ "event": "water_failed" })
