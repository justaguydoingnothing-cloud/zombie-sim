class_name DirectorSystem
extends RefCounted
## Milestone 7: the Director. A host-only pacing intelligence with tabletop-GM
## DNA: it reads the tension state M6 already maintains and makes AUTHORED
## moves from a defined list — escalating when players coast, granting grace
## when they drown, always telegraphing before it strikes.
##
## THE DIRECTOR'S ONE LAW: it nudges, it never scripts. Every move is an
## input the simulation already understands — a noise into the M1 pipeline
## (attributed to a REAL group at its REAL position, in the existing log
## voice), a horde's stimulus target set to a noise the players actually
## made, a scavenger group's target-selection weighting, a raid's timing and
## victim among the already-qualified, spawn-placement weighting the scene
## was already rolling randomly. It holds no private channel to any zombie
## or NPC; nothing it does violates conservation or is forensically
## distinguishable from the world acting alone. Moves it cannot express
## through existing inputs are DESIGN GAPS, reported not bypassed.
##
## Determinism: ticks inside advance_tick on world.rng; with no players
## present (empty context) it consumes nothing and does nothing — the world
## directs itself, as it has since M1. All state persists in one canonical
## JSON row, included in the determinism hash. Every move writes an
## event-log row tagged "director" — filtered from the replicated tail
## (invisible to players), essential for tuning and the acceptance audit.

const STATE_DEFAULTS := {
	"budget": 0.0,
	"recency": {},        # pid -> ticks since last genuine threat proximity
	"graces": {},         # pid -> no-hard-moves-until tick (post-harm law)
	"telegraphs": [],     # {region, tick} — audible signals, pruned by window
	"pressures": [],      # {pid, until} — active hard pressure (ceiling law)
	"biases": [],         # {group(-1=all), region, mult, until} — scavenge weighting
	"quiets": [],         # {x, y, radius, from, until} — noise-pull suppression
	"raid_nudge": {},     # {attacker, defender} consumed by the next decision
	"last_soft": -100000, "last_hard": -100000, "last_grace": -100000,
	"counts": {},         # move name -> times made (tuning telemetry)
}


static func ensure_state(world: SimWorld) -> Dictionary:
	if world.director.is_empty():
		world.director = STATE_DEFAULTS.duplicate(true)
	return world.director


# ---------------------------------------------------------------- the tick

static func tick(world: SimWorld) -> void:
	if world.current_tick % int(world.p("director_interval")) != 0:
		return
	var s := ensure_state(world)
	_prune(world, s)
	# No players, no direction: the Director directs at players, not at the
	# world. Idle consumes no rng, so headless runs replay M1-M6 exactly.
	if world.player_context.is_empty():
		return

	var interval := int(world.p("director_interval"))
	var pids := world.player_context.keys()
	pids.sort()

	# Safety recency: the explicit clock M6's notes asked for.
	for pid in pids:
		var ctx := world.context_for(pid)
		if ctx.get("threat_near", false):
			s.recency[str(pid)] = 0
		else:
			s.recency[str(pid)] = int(s.recency.get(str(pid), 0)) + interval

	# Tension, per player and for the party (mean + spread: one drowning
	# player in a safe group is its own dramatic situation).
	var tensions := {}
	var mean := 0.0
	for pid in pids:
		tensions[pid] = player_tension(world, pid)
		mean += tensions[pid]
	mean /= pids.size()
	var spread := 0.0
	for pid in pids:
		spread = maxf(spread, absf(tensions[pid] - mean))

	# The budget: pressure is EARNED by safety. Coasting fills it fast;
	# suffering drains it.
	var before: float = s.budget
	if mean < float(world.p("director_fill_below")):
		s.budget += float(world.p("director_fill_rate")) * (float(world.p("director_fill_below")) - mean)
	if mean > float(world.p("director_drain_above")):
		s.budget -= float(world.p("director_drain_rate")) * (mean - float(world.p("director_drain_above")))
	s.budget = clampf(s.budget, 0.0, float(world.p("director_budget_cap")))
	if absf(s.budget - before) > 0.001:
		pass   # arithmetic is audited from move rows; no row per drip

	# Escalation triggers first: the world answering a player's fumble is
	# the most earned pressure there is (and counts as its own telegraph).
	_consume_triggers(world, s, tensions)

	# Then the authored decision: grace when drowning, hard when telegraphed
	# and affordable, soft to keep the world audibly turning.
	_consider_grace(world, s, tensions, mean, pids)
	_consider_hard(world, s, tensions, mean, spread, pids)
	_consider_soft(world, s, tensions, mean, pids)


## Tension 0..1 from what already exists. Cheap reads, no new state beyond
## the recency clock.
static func player_tension(world: SimWorld, pid: int) -> float:
	var ctx := world.context_for(pid)
	var s := ensure_state(world)
	var t := 0.0
	# Threat recency: fresh contact dominates; it fades over ~3 minutes.
	var recency := int(s.recency.get(str(pid), 999999))
	t += 0.45 * exp(-float(recency) / 90.0)
	# Body load: trauma, wounds, fever.
	var fx := BodySystem.effects(world, pid)
	t += 0.30 * float(ctx.get("trauma01", 0.0))
	t += 0.05 * minf(3.0, float(fx.wound_count))
	t += 0.05 * float(fx.fever)
	# Needs pressure and despair.
	var needs: Dictionary = world.player_needs.get(pid, {})
	if not needs.is_empty():
		t += 0.08 * maxf(float(needs.hunger), float(needs.thirst))
		t += 0.06 * float(needs.sleep)
		t += 0.10 * (1.0 - float(needs.morale))
	# Situation: darkness is pressure, sleeping is exposure.
	if ctx.get("dark", false):
		t += 0.06
	if ctx.get("sleeping", false):
		t += 0.12
	return clampf(t, 0.0, 1.0)


# ------------------------------------------------------------ move gates

static func _prune(world: SimWorld, s: Dictionary) -> void:
	var now := world.current_tick
	s.telegraphs = s.telegraphs.filter(func(t): return now - int(t.tick) <= int(world.p("director_telegraph_window")))
	s.pressures = s.pressures.filter(func(p): return int(p.until) > now)
	s.biases = s.biases.filter(func(b): return int(b.until) > now)
	s.quiets = s.quiets.filter(func(q): return int(q.until) > now)
	world.director_inputs.player_noises = world.director_inputs.player_noises.filter(
		func(n): return now - int(n.tick) <= int(world.p("director_telegraph_window")))


static func _telegraphed(world: SimWorld, s: Dictionary, region: int) -> bool:
	for t in s.telegraphs:
		if int(t.region) == region:
			return true
	return false


static func _graced(s: Dictionary, pid: int, now: int) -> bool:
	return int(s.graces.get(str(pid), -1)) > now


static func _pressure_count(s: Dictionary, pid: int) -> int:
	var count := 0
	for p in s.pressures:
		if int(p.pid) == pid:
			count += 1
	return count


static func _record(world: SimWorld, s: Dictionary, move: String, klass: String,
		cost: float, detail: Dictionary) -> void:
	s.budget = maxf(0.0, s.budget - cost)
	s.counts[move] = int(s.counts.get(move, 0)) + 1
	detail["move"] = move
	detail["class"] = klass
	detail["cost"] = cost
	detail["budget_after"] = snappedf(s.budget, 0.01)
	world.log_event("director", "Director move: %s (%s)." % [move, klass], detail)


# ------------------------------------------------------------ soft moves

static func _consider_soft(world: SimWorld, s: Dictionary, tensions: Dictionary,
		mean: float, pids: Array) -> void:
	var now := world.current_tick
	if now - int(s.last_soft) < int(world.p("director_soft_interval")):
		return
	if s.budget < float(world.p("director_soft_cost")):
		return
	if mean > float(world.p("director_soft_max_tension")):
		return
	# The coasting-most player gets the world's attention.
	var target := _lowest_tension_pid(tensions, pids)
	var ctx := world.context_for(target)
	var px := float(ctx.get("x", 0.0))
	var pz := float(ctx.get("z", 0.0))
	var region := int(ctx.get("region", world.nearest_region_id(px, pz)))

	# Eligible expressions, in authored preference order, one rolled.
	var options := []
	if _nearest_horde(world, px, pz, 450.0) != -1:
		options.append("horde_vocal")
	if _eligible_commotion_group(world, px, pz) != -1:
		options.append("group_commotion")
	if _eligible_gunshot_group(world, px, pz) != -1:
		options.append("distant_gunshot")
	if _nearest_group(world, px, pz, 500.0) != -1:
		options.append("route_bend")
	if options.is_empty():
		return
	var move: String = options[world.rng.randi_range(0, options.size() - 1)]
	var cost := float(world.p("director_soft_cost"))
	s.last_soft = now

	match move:
		"horde_vocal":
			var horde_id := _nearest_horde(world, px, pz, 450.0)
			var h: Dictionary = world.hordes[horde_id]
			world.director_outbox.append({ "kind": "horde_vocal", "x": h.x, "y": h.y })
			s.telegraphs.append({ "region": region, "tick": now })
			_record(world, s, "horde_vocal", "soft", cost,
				{ "horde": horde_id, "at": [snappedf(h.x, 1), snappedf(h.y, 1)], "player": target })
		"group_commotion":
			var gid := _eligible_commotion_group(world, px, pz)
			var g: Dictionary = world.groups[gid]
			var b: Dictionary = world.buildings[g.target_building_id]
			world.emit_noise(g.x, g.y, float(world.p("forced_entry_magnitude")))
			world.log_event("noise", "%s forced entry into %s %d." %
				[g.name, b.type, g.target_building_id])
			s.telegraphs.append({ "region": region, "tick": now })
			_record(world, s, "group_commotion", "soft", cost,
				{ "group": gid, "at": [snappedf(g.x, 1), snappedf(g.y, 1)], "player": target })
		"distant_gunshot":
			var gid := _eligible_gunshot_group(world, px, pz)
			var g: Dictionary = world.groups[gid]
			var near_b := _nearest_building(world, g.x, g.y)
			world.emit_noise(g.x, g.y, float(world.p("gunshot_magnitude")))
			world.log_event("noise", "A gunshot rings out from %s at %s %d." %
				[g.name, world.buildings[near_b].type, near_b])
			s.telegraphs.append({ "region": region, "tick": now })
			_record(world, s, "distant_gunshot", "soft", cost,
				{ "group": gid, "at": [snappedf(g.x, 1), snappedf(g.y, 1)], "player": target })
		"route_bend":
			# Pressure, not a telegraph: the group's own noises will speak.
			var gid := _nearest_group(world, px, pz, 500.0)
			s.biases.append({ "group": gid, "region": region,
				"mult": float(world.p("director_bend_mult")),
				"until": now + SimWorld.TICKS_PER_DAY })
			_record(world, s, "route_bend", "soft", cost,
				{ "group": gid, "region": region, "player": target })


# ------------------------------------------------------------ hard moves

static func _consider_hard(world: SimWorld, s: Dictionary, tensions: Dictionary,
		mean: float, spread: float, pids: Array) -> void:
	var now := world.current_tick
	if now - int(s.last_hard) < int(world.p("director_hard_interval")):
		return
	if s.budget < float(world.p("director_hard_cost")):
		return
	if mean > float(world.p("director_hard_max_tension")):
		return
	var target := _lowest_tension_pid(tensions, pids)
	if _graced(s, target, now):
		return
	if _pressure_count(s, target) >= int(world.p("director_pressure_ceiling")):
		return
	var ctx := world.context_for(target)
	var px := float(ctx.get("x", 0.0))
	var pz := float(ctx.get("z", 0.0))
	var region := int(ctx.get("region", world.nearest_region_id(px, pz)))
	# THE TELEGRAPH LAW, structural: no hard move without a preceding
	# audible signal in the same region inside the window.
	if not _telegraphed(world, s, region):
		return

	var options := []
	if _redirectable_noise(world, px, pz) >= 0:
		options.append("horde_redirect")
	options.append("feedin_press")   # always expressible (scene weighting)
	if not _raid_pair(world, px, pz).is_empty():
		options.append("faction_spill")
	var move: String = options[world.rng.randi_range(0, options.size() - 1)]
	var cost := float(world.p("director_hard_cost"))
	s.last_hard = now
	s.pressures.append({ "pid": target, "until": now + int(world.p("director_pressure_ticks")) })

	match move:
		"horde_redirect":
			var noise_index := _redirectable_noise(world, px, pz)
			var noise: Dictionary = world.director_inputs.player_noises[noise_index]
			var horde_id := _nearest_horde(world, float(noise.x), float(noise.y),
				float(world.p("horde_sense_radius")))
			var h: Dictionary = world.hordes[horde_id]
			h.target_x = float(noise.x)
			h.target_y = float(noise.y)
			h.has_target = true
			h.ticks_since_stimulus = 0
			_record(world, s, "horde_redirect", "hard", cost,
				{ "horde": horde_id, "noise_at": [snappedf(noise.x, 1), snappedf(noise.y, 1)],
					"noise_tick": noise.tick, "player": target })
		"feedin_press":
			world.director_outbox.append({ "kind": "spawn_bias", "pid": target,
				"heading": float(ctx.get("heading", 0.0)),
				"ticks": int(world.p("director_pressure_ticks")) })
			_record(world, s, "feedin_press", "hard", cost, { "player": target })
		"faction_spill":
			var pair := _raid_pair(world, px, pz)
			s.raid_nudge = pair
			_record(world, s, "faction_spill", "hard", cost, pair.duplicate())


# ----------------------------------------------------------- grace moves

static func _consider_grace(world: SimWorld, s: Dictionary, tensions: Dictionary,
		mean: float, pids: Array) -> void:
	var now := world.current_tick
	if now - int(s.last_grace) < int(world.p("director_grace_interval")):
		return
	if mean < float(world.p("director_grace_below")):
		return   # nobody is drowning; grace waits
	# The wounded, holed up: suppress the world's attention around them.
	var wounded_indoors := 0
	var cx := 0.0
	var cz := 0.0
	for pid in pids:
		var ctx := world.context_for(pid)
		var fx := BodySystem.effects(world, pid)
		if (float(ctx.get("trauma01", 0.0)) > 0.4 or fx.wound_count >= 2) and ctx.get("indoors", false):
			wounded_indoors += 1
			cx += float(ctx.get("x", 0.0))
			cz += float(ctx.get("z", 0.0))
	if wounded_indoors == 0:
		return
	cx /= wounded_indoors
	cz /= wounded_indoors
	s.last_grace = now
	var minutes := world.minutes_of_day()
	var night: bool = minutes < 360 or minutes >= 1200
	var until := now + int(world.p("director_quiet_ticks"))
	s.quiets.append({ "x": cx, "y": cz, "radius": float(world.p("director_quiet_radius")),
		"from": now, "until": until })
	world.director_outbox.append({ "kind": "quiet_embodiment",
		"ticks": int(world.p("director_quiet_ticks")) })
	var move := "quiet_night" if night else "breathing_room"
	_record(world, s, move, "grace", 0.0,
		{ "at": [snappedf(cx, 1), snappedf(cz, 1)], "wounded": wounded_indoors })
	# The world's generosity: local stocks left alone a while (groups
	# deprioritize the players' district — never a spawn).
	var region := world.nearest_region_id(cx, cz)
	s.biases.append({ "group": -1, "region": region,
		"mult": float(world.p("director_cache_mult")), "until": now + SimWorld.TICKS_PER_DAY * 2 })


# ----------------------------------------------- escalation-tier triggers

static func _consume_triggers(world: SimWorld, s: Dictionary, tensions: Dictionary) -> void:
	var now := world.current_tick
	var remaining := []
	for trigger in world.director_inputs.triggers:
		var pid := int(trigger.pid)
		if _graced(s, pid, now) or _pressure_count(s, pid) >= int(world.p("director_pressure_ceiling")):
			continue   # even earned consequences respect grace and ceilings
		# Player-earned consequences are never budget-blocked: the fumble
		# already paid. Spend what's there, answer regardless.
		var cost: float = minf(s.budget, float(world.p("director_escalation_cost")))
		# The fumble IS the telegraph. Answer through the pipeline: the noise
		# the fumble made becomes a stimulus a horde or the street answers.
		var region := world.nearest_region_id(float(trigger.x), float(trigger.y))
		s.telegraphs.append({ "region": region, "tick": now })
		var horde_id := _nearest_horde(world, float(trigger.x), float(trigger.y),
			float(world.p("horde_sense_radius")))
		if horde_id != -1:
			var h: Dictionary = world.hordes[horde_id]
			h.target_x = float(trigger.x)
			h.target_y = float(trigger.y)
			h.has_target = true
			h.ticks_since_stimulus = 0
			_record(world, s, "escalation_answer", "hard", cost,
				{ "player": pid, "kind": trigger.kind, "horde": horde_id,
					"trigger_tick": trigger.tick, "at": [snappedf(trigger.x, 1), snappedf(trigger.y, 1)] })
		else:
			world.director_outbox.append({ "kind": "spawn_bias", "pid": pid,
				"heading": 0.0, "ticks": int(world.p("director_pressure_ticks")) })
			_record(world, s, "escalation_answer", "hard", cost,
				{ "player": pid, "kind": trigger.kind, "trigger_tick": trigger.tick,
					"expressed": "spawn_bias" })
		s.pressures.append({ "pid": pid, "until": now + int(world.p("director_pressure_ticks")) })
	world.director_inputs.triggers = remaining


# -------------------------------------------------------------- eligibility

static func _lowest_tension_pid(tensions: Dictionary, pids: Array) -> int:
	var best: int = pids[0]
	for pid in pids:
		if tensions[pid] < tensions[best]:
			best = pid
	return best


static func _nearest_horde(world: SimWorld, x: float, y: float, radius: float) -> int:
	var best := -1
	var best_d := radius
	for horde_id in world.hordes:
		var h: Dictionary = world.hordes[horde_id]
		var d: float = Vector2(x - h.x, y - h.y).length()
		if d < best_d:
			best_d = d
			best = horde_id
	return best


static func _nearest_group(world: SimWorld, x: float, y: float, radius: float) -> int:
	var best := -1
	var best_d := radius
	for group_id in world.groups:
		var g: Dictionary = world.groups[group_id]
		var d: float = Vector2(x - g.x, y - g.y).length()
		if d < best_d:
			best_d = d
			best = group_id
	return best


## A group that is genuinely mid-errand near the players — its forced-entry
## noise is TRUE, not staged.
static func _eligible_commotion_group(world: SimWorld, x: float, y: float) -> int:
	var ids := world.groups.keys()
	ids.sort()
	for group_id in ids:
		var g: Dictionary = world.groups[group_id]
		if (g.state == "traveling" or g.state == "scavenging") \
				and world.buildings.has(g.target_building_id) \
				and Vector2(x - g.x, y - g.y).length() < 350.0:
			return group_id
	return -1


static func _eligible_gunshot_group(world: SimWorld, x: float, y: float) -> int:
	var ids := world.groups.keys()
	ids.sort()
	for group_id in ids:
		var g: Dictionary = world.groups[group_id]
		var d: float = Vector2(x - g.x, y - g.y).length()
		if g.desperation > 0.45 and d > 150.0 and d < 700.0:
			return group_id
	return -1


static func _nearest_building(world: SimWorld, x: float, y: float) -> int:
	var best := -1
	var best_d := 1e18
	for building_id in world.buildings:
		var b: Dictionary = world.buildings[building_id]
		var d: float = Vector2(x - b.x, y - b.y).length()
		if d < best_d:
			best_d = d
			best = building_id
	return best


## A player-made sim noise a horde could plausibly answer.
static func _redirectable_noise(world: SimWorld, px: float, pz: float) -> int:
	for i in world.director_inputs.player_noises.size():
		var n: Dictionary = world.director_inputs.player_noises[i]
		if Vector2(px - float(n.x), pz - float(n.y)).length() < 250.0 \
				and _nearest_horde(world, float(n.x), float(n.y), float(world.p("horde_sense_radius"))) != -1:
			return i
	return -1


## A fully-qualified attacker and a victim near the players: the Director
## chooses timing and target among the already-desperate, never eligibility.
static func _raid_pair(world: SimWorld, px: float, pz: float) -> Dictionary:
	var attacker := -1
	var defender := -1
	var ids := world.groups.keys()
	ids.sort()
	for group_id in ids:
		var g: Dictionary = world.groups[group_id]
		if defender == -1 and Vector2(px - g.x, pz - g.y).length() < 300.0:
			defender = group_id
	if defender == -1:
		return {}
	for group_id in ids:
		var g: Dictionary = world.groups[group_id]
		if group_id != defender and g.desperation >= float(world.p("raid_threshold")) \
				and g.state == "idle":
			attacker = group_id
			break
	if attacker == -1:
		return {}
	return { "attacker": attacker, "defender": defender }


# ------------------------------------------------------- world-facing reads

## Scavenger target scoring multiplier from active biases.
static func bias_mult(world: SimWorld, group_id: int, building_region: int) -> float:
	if world.director.is_empty():
		return 1.0
	var mult := 1.0
	for b in world.director.biases:
		if (int(b.group) == -1 or int(b.group) == group_id) and int(b.region) == building_region:
			mult *= float(b.mult)
	return mult


## Noise-pull suppression inside active quiet windows.
static func quiet_factor(world: SimWorld, x: float, y: float) -> float:
	if world.director.is_empty():
		return 1.0
	var now := world.current_tick
	for q in world.director.quiets:
		if now >= int(q.from) and now <= int(q.until) \
				and Vector2(x - float(q.x), y - float(q.y)).length() <= float(q.radius):
			return 0.2
	return 1.0


## The raid nudge, consumed by the group's next decision.
static func take_raid_nudge(world: SimWorld, group_id: int) -> int:
	if world.director.is_empty() or world.director.raid_nudge.is_empty():
		return -1
	if int(world.director.raid_nudge.attacker) != group_id:
		return -1
	var defender := int(world.director.raid_nudge.defender)
	world.director.raid_nudge = {}
	return defender if world.groups.has(defender) else -1


# --------------------------------------------------------- canonical state

## Key-sorted recursive serialization so the persisted row (and therefore
## the determinism hash) never depends on dictionary insertion order.
static func canonical(value) -> String:
	if value is Dictionary:
		var keys: Array = value.keys()
		keys.sort()
		var parts := []
		for key in keys:
			parts.append("\"%s\":%s" % [key, canonical(value[key])])
		return "{%s}" % ",".join(parts)
	if value is Array:
		var parts := []
		for entry in value:
			parts.append(canonical(entry))
		return "[%s]" % ",".join(parts)
	if value is float:
		# JSON round-trips ints as floats; whole floats print as ints so the
		# canonical text (and the hash) is identical before and after a save.
		if is_equal_approx(value, roundf(value)):
			return str(int(roundf(value)))
		return "%.4f" % value
	if value is String:
		return "\"%s\"" % value
	return str(value)
