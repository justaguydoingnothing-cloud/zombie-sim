class_name BodySystem
extends RefCounted
## The condition stack and the infection chain (Milestone 5). Pure sim logic
## owned by SimWorld — no scene tree, no networking, host-only by construction.
##
## Two clocks, deliberately: combat trauma and bleeding drain are REAL-TIME
## and live in the ZombieDirector (session shock, not persisted); everything
## here progresses on SIM TICKS so fast-forward drives it (wound infection,
## the strain's daily stage rolls, natural healing). Daily rolls consume
## world.rng inside advance_tick, so they are part of the determinism
## contract; combat rolls never touch world.rng (external inputs, M2 law).
##
## SECRECY LAW: infection_states is host-only truth. Nothing in this file may
## be serialized toward a client; the only outputs that ever leave the host
## are effects()/appearance()/examine_text(), which speak strictly in
## symptoms. Wound-infection fever and early strain fever are REQUIRED to be
## indistinguishable through every one of those outputs.

const LOCATIONS := ["head", "torso", "left_arm", "right_arm", "left_leg", "right_leg"]
const LIMBS := ["left_arm", "right_arm", "left_leg", "right_leg"]

## Default severity a fresh condition of each type lands with.
const DEFAULT_SEVERITY := {
	"scratch": 1, "laceration": 2, "bleeding": 1, "fracture": 3, "sprain": 1,
	"bite": 2, "wound_infection": 1, "fever": 1, "amputation": 3,
	"weakness": 1, "dehydration": 1, "hypothermia": 1, "gut_sickness": 1,
}


static func location_label(location: String) -> String:
	return location.replace("_", " ")


# ------------------------------------------------------------------ wounds

## Adds (or escalates) a condition. Same location+type merges upward, capped
## at severity 3; a fresh wound resets the treated flag.
static func add_condition(world: SimWorld, player_id: int, location: String,
		condition: String, severity := 0) -> Dictionary:
	var sev: int = severity if severity > 0 else int(DEFAULT_SEVERITY.get(condition, 1))
	var list: Array = world.conditions_for(player_id)
	for row in list:
		if row.location == location and row.condition == condition:
			row.severity = mini(3, int(row.severity) + 1)
			row.treated = false
			row.tick_applied = world.current_tick
			return row
	var row := { "id": world.next_condition_id, "player_id": player_id,
		"location": location, "condition": condition, "severity": sev,
		"tick_applied": world.current_tick, "treated": false }
	world.next_condition_id += 1
	list.append(row)
	world.log_event("body", "Survivor %d: %s (%s, severity %d)." %
		[player_id, condition, location, sev])
	return row


static func remove_condition(world: SimWorld, player_id: int, location: String, condition: String) -> bool:
	var list: Array = world.conditions_for(player_id)
	for i in list.size():
		if list[i].location == location and list[i].condition == condition:
			list.remove_at(i)
			return true
	return false


static func find_condition(world: SimWorld, player_id: int, location: String, condition: String) -> Dictionary:
	for row in world.conditions_for(player_id):
		if row.location == location and row.condition == condition:
			return row
	return {}


## A resolved attack landed a wound. Secondary effects (bleeding) ride along.
## `bleed_roll` is the caller's rng (combat never consumes world.rng).
static func apply_wound(world: SimWorld, player_id: int, location: String,
		kind: String, bleed_roll: float) -> void:
	add_condition(world, player_id, location, kind)
	match kind:
		"laceration":
			add_condition(world, player_id, location, "bleeding", 1)
		"bite":
			add_condition(world, player_id, location, "bleeding", 2)
		"scratch":
			if bleed_roll < float(world.p("wound_bleed_chance_scratch")):
				add_condition(world, player_id, location, "bleeding", 1)


## A bite landed. The establishment roll already happened on the caller's rng
## (hidden, host-side); this records the outcome in host-only truth. A player
## already carrying an established infection stays established.
static func on_bite(world: SimWorld, player_id: int, location: String, established: bool) -> void:
	apply_wound(world, player_id, location, "bite", 1.0)
	var existing: Dictionary = world.infection_states.get(player_id, {})
	if not existing.is_empty() and existing.established:
		return
	world.infection_states[player_id] = {
		"player_id": player_id, "established": established, "stage": 0,
		"bite_tick": world.current_tick, "bite_location": location,
		"stage_tick": world.current_tick,
	}
	world.log_event("infection", "Survivor %d bitten (%s): establishment=%s." %
		[player_id, location, established])


## Amputation: within the window after a limb bite, severing the limb gives a
## strong chance the chain never establishes. Costs are the caller's problem
## (massive trauma director-side); `prevented` is the caller's hidden roll.
## Returns a result dict; ok=false when there is no qualifying bite.
static func amputate(world: SimWorld, player_id: int, location: String, prevented: bool) -> Dictionary:
	if not LIMBS.has(location):
		return { "ok": false, "reason": "not a limb" }
	var bite := find_condition(world, player_id, location, "bite")
	if bite.is_empty():
		return { "ok": false, "reason": "no bite there" }
	var window := int(world.p("amputation_window_ticks"))
	if world.current_tick - int(bite.tick_applied) > window:
		return { "ok": false, "reason": "too late" }
	# The limb and everything on it goes.
	var list: Array = world.conditions_for(player_id)
	world.player_conditions[player_id] = list.filter(func(row): return row.location != location)
	add_condition(world, player_id, location, "amputation", 3)
	# Fresh stump bleeds hard until bandaged.
	add_condition(world, player_id, location, "bleeding", 2)
	var chain_severed := false
	var infection: Dictionary = world.infection_states.get(player_id, {})
	if not infection.is_empty() and infection.bite_location == location and prevented:
		world.infection_states.erase(player_id)
		chain_severed = true
	world.log_event("infection", "Survivor %d amputation (%s): chain_severed=%s." %
		[player_id, location, chain_severed])
	return { "ok": true, "chain_severed": chain_severed }


# ------------------------------------------------------------ daily rolls

## Runs at each day boundary inside advance_tick. Consumes world.rng in a
## deterministic order (players sorted, conditions in insertion order).
static func daily_tick(world: SimWorld) -> void:
	var player_ids := world.player_conditions.keys()
	player_ids.sort()
	for player_id in player_ids:
		_daily_conditions(world, player_id)
	var infected_ids := world.infection_states.keys()
	infected_ids.sort()
	for player_id in infected_ids:
		_daily_infection(world, player_id)


static func _daily_conditions(world: SimWorld, player_id: int) -> void:
	var list: Array = world.conditions_for(player_id)
	var to_remove := []
	var to_add := []   # applied after the loop so new rows don't roll this day
	var has_wound_infection := false
	for row in list:
		if row.condition == "wound_infection":
			has_wound_infection = true
	for row in list:
		match row.condition:
			"scratch", "laceration", "bite":
				if not row.treated:
					var chance: float = float(world.p("wound_infect_chance_scratch")) \
						if row.condition == "scratch" else float(world.p("wound_infect_chance_laceration"))
					if find_condition(world, player_id, row.location, "wound_infection").is_empty() \
							and world.rng.randf() < chance:
						to_add.append([row.location, "wound_infection", 1])
						continue
				var heal_chance: float = float(world.p("cond_heal_chance_treated")) if row.treated \
					else float(world.p("cond_heal_chance_untreated"))
				# An infected wound doesn't heal until the infection is cured.
				if find_condition(world, player_id, row.location, "wound_infection").is_empty() \
						and world.rng.randf() < heal_chance:
					row.severity = int(row.severity) - 1
					if row.severity <= 0:
						to_remove.append(row)
			"sprain":
				if world.rng.randf() < float(world.p("cond_heal_chance_treated")):
					row.severity = int(row.severity) - 1
					if row.severity <= 0:
						to_remove.append(row)
			"fracture":
				if row.treated and world.rng.randf() < 0.25:
					row.severity = int(row.severity) - 1
					if row.severity <= 0:
						to_remove.append(row)
			"bleeding":
				# Minor bleeds clot on their own; serious ones need a bandage.
				if int(row.severity) <= 1 and world.rng.randf() < 0.5:
					to_remove.append(row)
			"wound_infection":
				# Untreated mundane infection deepens the fever daily; cured
				# infection is gone already, so a lingering fever just breaks
				# (handled below via the fever row itself).
				row.severity = mini(3, int(row.severity) + (0 if row.treated else 1))
				var fever := find_condition(world, player_id, "body", "fever")
				if fever.is_empty():
					to_add.append(["body", "fever", 1])
				else:
					fever.severity = mini(3, maxi(int(fever.severity), int(row.severity)))
			"fever":
				# Fever decays when nothing sustains it (wound infection cured
				# and no established strain — the strain path keeps its own
				# fever pressure in _daily_infection).
				if not has_wound_infection and not _strain_active(world, player_id):
					row.severity = int(row.severity) - 1
					if row.severity <= 0:
						to_remove.append(row)
			"gut_sickness":
				# The mundane gut runs its course (or deepens once) — sharing
				# the fever channel with everything else that runs hot.
				if world.rng.randf() < float(world.p("gut_sickness_cure_chance")):
					to_remove.append(row)
				else:
					row.severity = mini(2, int(row.severity) + 1)
	for row in to_remove:
		list.erase(row)
		world.log_event("body", "Survivor %d: %s (%s) resolved." % [player_id, row.condition, row.location])
	for entry in to_add:
		add_condition(world, player_id, entry[0], entry[1], entry[2])


static func _strain_active(world: SimWorld, player_id: int) -> bool:
	var infection: Dictionary = world.infection_states.get(player_id, {})
	return not infection.is_empty() and infection.established


static func _daily_infection(world: SimWorld, player_id: int) -> void:
	var infection: Dictionary = world.infection_states[player_id]
	if not infection.established or int(infection.stage) >= 4:
		return
	# Nothing on day one: stage rolls begin the day after the bite.
	if world.current_tick - int(infection.bite_tick) < SimWorld.TICKS_PER_DAY:
		return
	if world.rng.randf() < float(world.p("strain_stage_advance_chance")):
		infection.stage = int(infection.stage) + 1
		infection.stage_tick = world.current_tick
		world.log_event("infection", "Survivor %d strain stage -> %d." % [player_id, infection.stage])


# -------------------------------------------------------------- treatment

## Which conditions each medical item can act on, in triage priority order.
const ITEM_TREATS := {
	"bandages":      ["bleeding"],
	"disinfectant":  ["fresh_wound"],
	"splint":        ["fracture", "sprain"],
	"antibiotics":   ["wound_infection"],
	"painkillers":   ["pain"],
	"first_aid_kit": ["bleeding", "fresh_wound", "fracture", "sprain"],
}

## Applies one use of `item_name` from the treater's inventory to the target.
## Consumption goes through the ledger. Returns a diegetic result — the
## message never reveals more than the body shows. Antibiotics deliberately
## "work" (consume, treat the mundane infection if present) and do nothing to
## the strain; nobody learns which fever they had until it breaks or doesn't.
static func treat(world: SimWorld, treater_id: int, target_id: int, item_name: String) -> Dictionary:
	var item_id := world.item_id_by_name(item_name)
	if item_id == -1:
		return { "ok": false, "reason": "unknown item" }
	var inventory := world.player_inventory(treater_id)
	if inventory.get(item_id, 0) <= 0:
		return { "ok": false, "reason": "You don't have any %s." % item_name.replace("_", " ") }
	var actions: Array = ITEM_TREATS.get(item_name, [])
	if actions.is_empty():
		return { "ok": false, "reason": "That's not a medical item." }

	var list: Array = world.conditions_for(target_id)
	var message := ""
	var applied := false
	for action in actions:
		match action:
			"bleeding":
				for row in list.duplicate():
					if row.condition == "bleeding":
						list.erase(row)
						applied = true
				if applied:
					message = "The bleeding slows, then stops."
			"fresh_wound":
				for row in list:
					if (row.condition in ["scratch", "laceration", "bite"]) and not row.treated:
						row.treated = true
						applied = true
				if applied and message == "":
					message = "It stings. The wound looks cleaner."
			"fracture", "sprain":
				for row in list:
					if row.condition == action and not row.treated:
						row.treated = true
						applied = true
				if applied and message == "":
					message = "Braced and bound. It still hurts to lean on."
			"wound_infection":
				# Consumed regardless; cures the mundane kind only. The
				# message is identical either way — that ambiguity is the
				# design, not an oversight.
				for row in list:
					if row.condition == "wound_infection":
						row.treated = true
						row.severity = 0   # cured; the fever row decays daily
				for row in list.duplicate():
					if row.condition == "wound_infection" and row.severity <= 0:
						list.erase(row)
				applied = true
				message = "You swallow the pills. Time will tell."
			"pain":
				applied = true   # the buff itself is session state (director)
				message = "The edges of everything soften a little."
		if applied:
			break
	if not applied:
		return { "ok": false, "reason": "Nothing that would help with." }
	world.consume_item("player:%d" % treater_id, inventory, item_id, 1, "treatment")
	world.log_event("body", "Survivor %d treated survivor %d with %s." % [treater_id, target_id, item_name])
	return { "ok": true, "item": item_name, "message": message,
		"buff": "painkiller" if item_name == "painkillers" else "" }


# ------------------------------------------------ effects and presentation

## Aggregate mechanical effects of everything on this body. This dict is what
## gets pushed to the owning client (minus host-only fields the director
## strips) — symptoms and multipliers only, never sources. `fever` merges
## every feverish channel into one number: the mundane wound infection, the
## strain, a bad gut, and early hypothermia — indistinguishable by
## construction. `roll_penalty` (host-only) aggregates the hidden-roll
## difficulty from exhaustion and morale; it never leaves the host.
static func effects(world: SimWorld, player_id: int) -> Dictionary:
	var out := {
		"speed_mult": 1.0, "sprint_ok": true, "windup_mult": 1.0,
		"sway": 0.0, "treat_mult": 1.0, "fever": 0, "bleeding": 0,
		"leg_sev": 0, "arm_sev": 0, "wound_count": 0,
		"carry_mult": 1.0, "cold": 0, "shiver": false, "low_breath": false,
		"roll_penalty": 0,
	}
	for row in world.conditions_for(player_id):
		var sev := int(row.severity)
		var effective_sev := sev
		if row.treated and (row.condition == "fracture" or row.condition == "sprain"):
			effective_sev = 1   # splinted: stabilized, not healed
		match row.condition:
			"scratch", "laceration", "bite", "fracture", "sprain", "amputation":
				out.wound_count += 1
				if row.location.ends_with("leg"):
					out.leg_sev += effective_sev
				elif row.location.ends_with("arm"):
					out.arm_sev += effective_sev
			"bleeding":
				out.bleeding += sev
			"fever":
				out.fever = maxi(out.fever, sev)
			"weakness":
				# Hunger's teeth: slower swings, lighter pack.
				out.windup_mult += 0.12 * sev
				out.carry_mult -= 0.15 * sev
			"dehydration":
				out.speed_mult -= 0.06 * sev
				out.sway += 0.05 * sev
			"hypothermia":
				# Early cold reads as fever (the ambiguity philosophy);
				# deep cold is its own emergency (severity 3 drains trauma
				# in the director's real-time clock).
				out.cold = maxi(out.cold, sev)
				if sev <= 2:
					out.fever = maxi(out.fever, sev)
			"gut_sickness":
				out.fever = maxi(out.fever, sev)
	# The strain presents through the same fever channel — indistinguishable.
	var infection: Dictionary = world.infection_states.get(player_id, {})
	if not infection.is_empty() and infection.established:
		out.fever = maxi(out.fever, _strain_fever(int(infection.stage)))

	# Needs (M6): sleep pressure and morale never become conditions — they
	# press directly on perception and the hidden rolls.
	var needs: Dictionary = world.player_needs.get(player_id, {})
	if not needs.is_empty():
		var sleep := float(needs.sleep)
		if sleep >= float(world.p("need_sleep_effects_from")):
			out.sway += 0.1 * (sleep - float(world.p("need_sleep_effects_from")))
		if sleep >= float(world.p("need_sleep_penalty_1_at")):
			out.roll_penalty += 1
		if sleep >= float(world.p("need_sleep_penalty_2_at")):
			out.roll_penalty += 1
		if float(needs.morale) <= float(world.p("morale_penalty_1_at")):
			out.roll_penalty += 1
		if float(needs.morale) <= float(world.p("morale_penalty_2_at")):
			out.roll_penalty += 1
		out.shiver = float(needs.warmth) < 0.4 or out.fever >= 1
		out.low_breath = float(needs.morale) <= float(world.p("morale_penalty_1_at"))
	else:
		out.shiver = out.fever >= 1
	# Compose (+=), don't clobber: weakness/dehydration/sleep already put
	# their share into these fields above.
	out.carry_mult = maxf(0.4, out.carry_mult)
	out.speed_mult = maxf(0.35, out.speed_mult - float(world.p("cond_leg_speed_per_sev")) * out.leg_sev)
	out.sprint_ok = out.leg_sev < int(world.p("cond_leg_no_sprint_sev"))
	out.windup_mult += float(world.p("cond_arm_windup_per_sev")) * out.arm_sev
	out.sway += float(world.p("cond_arm_sway_per_sev")) * out.arm_sev + 0.12 * out.fever
	out.treat_mult = 1.0 + float(world.p("cond_arm_treat_per_sev")) * out.arm_sev
	return out


static func _strain_fever(stage: int) -> int:
	# Stage 1 and a fresh mundane fever are the same number on purpose.
	return clampi(stage, 0, 3)


## What OTHER players can see on this body. Same secrecy rule: symptom flags
## only, derived identically from either fever source.
static func appearance(world: SimWorld, player_id: int) -> Dictionary:
	var fx := effects(world, player_id)
	var infection: Dictionary = world.infection_states.get(player_id, {})
	var stage: int = int(infection.stage) if not infection.is_empty() and infection.established else 0
	return {
		"sweat": fx.fever >= 2,
		"pallor": clampf(0.35 * fx.fever, 0.0, 1.0),
		"limp": clampf(0.4 * fx.leg_sev, 0.0, 1.0),
		"guard_arm": fx.arm_sev > 0,
		"stumble": fx.fever >= 3 or stage >= 3,
		# M6: fever chills and real cold shiver the same way on a capsule —
		# which is the point.
		"shiver": bool(fx.shiver),
	}


## Self-examine prose: what the character can perceive about their own body.
## For infection that is only ever the symptoms — never the truth. Infection
## (either kind) never appears as a named condition: both the mundane strain
## and the zombie strain surface as the same "angry wound" line, so a look at
## your own arm cannot answer the only question that matters.
static func examine_text(world: SimWorld, player_id: int) -> String:
	var lines := []
	var by_location := {}
	var angry := {}
	for row in world.conditions_for(player_id):
		if row.location == "body":
			continue
		if row.condition == "wound_infection":
			angry[row.location] = true
			continue
		if not by_location.has(row.location):
			by_location[row.location] = []
		by_location[row.location].append(row)
	var infection: Dictionary = world.infection_states.get(player_id, {})
	if not infection.is_empty() and infection.established and int(infection.stage) >= 1 \
			and by_location.has(infection.bite_location):
		angry[infection.bite_location] = true
	for location in LOCATIONS:
		if not by_location.has(location):
			continue
		var parts := []
		for row in by_location[location]:
			var word: String = row.condition.replace("_", " ")
			match int(row.severity):
				1: parts.append("a minor %s" % word)
				2: parts.append("a serious %s" % word)
				_: parts.append("a severe %s" % word)
			if row.treated:
				parts[-1] += " (dressed)"
		lines.append("Your %s has %s." % [location_label(location), " and ".join(parts)])
		if angry.has(location):
			lines.append("The wound on your %s looks angry and inflamed." % location_label(location))
	var fx := effects(world, player_id)
	if fx.bleeding > 0:
		lines.append("You are losing blood.")
	match fx.fever:
		1: lines.append("You feel warm. Probably nothing.")
		2: lines.append("You are feverish and sweating.")
		3: lines.append("You are burning up. Sounds reach you as if through water.")
	if fx.cold >= 3:
		lines.append("You have stopped shivering. Some distant part of you knows that is bad.")

	# M6: the needs, in perceived terms — never numbers. The same body that
	# won't name its infection won't quote its calorie deficit.
	var needs: Dictionary = world.player_needs.get(player_id, {})
	if not needs.is_empty():
		var hunger := float(needs.hunger)
		if hunger >= float(world.p("need_hunger_sev2_at")):
			lines.append("Hunger has hollowed you out. Your arms feel borrowed.")
		elif hunger >= float(world.p("need_hunger_weak_at")):
			lines.append("You are properly hungry — it is starting to cost you.")
		elif hunger >= 0.5:
			lines.append("Your stomach keeps reminding you.")
		var thirst := float(needs.thirst)
		if thirst >= float(world.p("need_thirst_sev2_at")):
			lines.append("Your tongue sticks. Thinking feels like wading.")
		elif thirst >= float(world.p("need_thirst_dehydrated_at")):
			lines.append("You are parched.")
		elif thirst >= 0.5:
			lines.append("You could use water.")
		var sleep := float(needs.sleep)
		if sleep >= float(world.p("need_sleep_penalty_2_at")):
			lines.append("You are so tired the edges of things have started to move.")
		elif sleep >= float(world.p("need_sleep_penalty_1_at")):
			lines.append("Exhaustion drags at every thought.")
		elif sleep >= float(world.p("need_sleep_effects_from")):
			lines.append("You are tired. Really tired.")
		if fx.cold >= 1 and fx.cold < 3:
			lines.append("The cold has gotten into you; your hands are clumsy with it.")
		var morale := float(needs.morale)
		if morale <= float(world.p("morale_penalty_2_at")):
			lines.append("It is hard to remember what any of this is for.")
		elif morale <= float(world.p("morale_penalty_1_at")):
			lines.append("Everything feels heavier than it should.")
		elif morale >= 0.8:
			lines.append("Against all odds, you feel almost steady today.")

	if lines.is_empty():
		return "Sore, filthy, and tired — but whole."
	return "\n".join(lines)
