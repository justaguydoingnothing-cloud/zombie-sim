class_name RaidSystem
extends RefCounted
## Desperation bookkeeping and inter-group combat. Combat is a deliberately
## crude weighted dice-off for this milestone: it transfers inventory and
## reduces member counts, nothing more. Items are only ever moved.


## Called once per in-game day, AFTER NeedsSystem.daily_group_meals. Since M6
## the PRIMARY desperation driver is consumption failure — a group that could
## not put today's food in its members is desperate in the only way that
## matters. Buffer anxiety (supply days vs archetype target) survives as the
## secondary pressure at reduced weight, so well-fed hoarders still scheme.
func daily_needs_update(world: SimWorld) -> void:
	for group_id in world.groups:
		var g: Dictionary = world.groups[group_id]
		var supply := world.group_supply_days(g)
		var target := 0.0
		for archetype in world.params.groups.archetypes:
			if archetype.name == g.archetype:
				target = float(archetype.food_target_days)
		var before: float = g.desperation
		var shortfall: float = g.get("meal_shortfall", 0.0)   # 0..1, set at today's meal
		if shortfall > 0.05:
			g.desperation = minf(1.0, g.desperation + float(world.p("desperation_meal_fail")) * shortfall)
		elif supply < float(world.p("low_supply_days")):
			g.desperation = minf(1.0, g.desperation + float(world.p("desperation_daily_low")))
		elif supply < target * 0.6:
			g.desperation = minf(1.0, g.desperation + float(world.p("desperation_daily_low")) * 0.5)
		elif supply >= target:
			g.desperation = maxf(0.0, g.desperation - float(world.p("desperation_daily_relief")))
		var threshold := float(world.p("raid_threshold"))
		if before < threshold and g.desperation >= threshold:
			world.log_event("group", "%s is getting desperate (%.1f days of food for %d people)." %
				[g.name, supply, g.member_count])


func resolve(world: SimWorld, attacker: Dictionary, defender: Dictionary) -> void:
	# A raid is loud. Hordes will hear this.
	world.emit_noise(defender.x, defender.y, float(world.p("raid_noise_magnitude")))

	var attack_power: float = attacker.member_count * (1.0 + attacker.aggression) * world.rng.randf_range(0.6, 1.4)
	var defense_power: float = defender.member_count * (1.0 + defender.aggression * 0.5) * 1.3 * world.rng.randf_range(0.6, 1.4)

	if attack_power > defense_power:
		var defender_losses: int = mini(defender.member_count, 1 + world.rng.randi_range(0, int(defender.member_count * 0.3)))
		var attacker_losses: int = world.rng.randi_range(0, maxi(0, int(attacker.member_count * 0.15)))
		defender.member_count -= defender_losses
		attacker.member_count = maxi(1, attacker.member_count - attacker_losses)
		var taken := _plunder(world, defender, attacker, 0.6)
		# A raid, win or lose, resets the attacker's nerve — desperation has to
		# rebuild before they try again, which spaces raids out.
		attacker.desperation *= 0.35
		defender.desperation = minf(1.0, defender.desperation + 0.15)
		world.log_event("raid", "%s raided %s and won: took %d items, %d defenders and %d raiders died." %
			[attacker.name, defender.name, taken, defender_losses, attacker_losses],
			{ "attacker": attacker.id, "defender": defender.id, "outcome": "attacker_won" })
		if defender.member_count <= 0:
			_eliminate(world, defender, attacker)
	else:
		var attacker_losses: int = mini(attacker.member_count, 1 + world.rng.randi_range(0, int(attacker.member_count * 0.3)))
		var defender_losses: int = world.rng.randi_range(0, maxi(0, int(defender.member_count * 0.15)))
		attacker.member_count -= attacker_losses
		defender.member_count = maxi(1, defender.member_count - defender_losses)
		var dropped := _plunder(world, attacker, defender, 0.4)
		attacker.desperation *= 0.5
		defender.desperation = minf(1.0, defender.desperation + 0.05)
		world.log_event("raid", "%s raided %s and was beaten off: lost %d members and dropped %d items fleeing." %
			[attacker.name, defender.name, attacker_losses, dropped],
			{ "attacker": attacker.id, "defender": defender.id, "outcome": "defender_won" })
		if attacker.member_count <= 0:
			_eliminate(world, attacker, defender)


## Moves a fraction of each of the loser's stacks to the winner, food and
## medical first. Returns total items moved.
func _plunder(world: SimWorld, loser: Dictionary, winner: Dictionary, fraction: float) -> int:
	var moved := 0
	var ids: Array = loser.inventory.keys()
	ids.sort_custom(func(a, b):
		# .get with a sink default: categories added after this list (weapon,
		# clothing, whatever comes next) plunder last instead of crashing.
		var order := { "food": 0, "medical": 1, "ammo": 2, "fuel": 3, "tool": 4, "comfort": 5 }
		var oa: int = order.get(world.items[a].category, 9)
		var ob: int = order.get(world.items[b].category, 9)
		return oa < ob if oa != ob else a < b)
	for item_id in ids:
		var qty := int(ceil(loser.inventory.get(item_id, 0) * fraction))
		moved += world.transfer_item(loser.inventory, winner.inventory, item_id, qty)
	return moved


## A wiped-out group ceases to exist. Its remaining inventory goes to the
## victor (a stash, no carry limit — they hold the ground), so every item is
## accounted for.
func _eliminate(world: SimWorld, dead: Dictionary, victor: Dictionary) -> void:
	for item_id in dead.inventory.keys():
		world.transfer_item(dead.inventory, victor.inventory, item_id, dead.inventory[item_id])
	world.groups.erase(dead.id)
	world.log_event("group", "%s was wiped out. %s picked the camp clean." % [dead.name, victor.name],
		{ "dead": dead.id, "victor": victor.id })
