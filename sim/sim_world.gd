class_name SimWorld
extends RefCounted
## Authoritative world state and the fixed tick pipeline.
##
## Pure simulation: no scene tree, no rendering, no networking. Only SimClock
## constructs one, and SimClock refuses to do so off the multiplayer authority,
## which is how the "sim runs only on the host" law is enforced.
##
## Persistence model: load_from_db pulls the entire world into memory; the sim
## mutates memory only; flush_to_db rewrites all dynamic tables. Every value
## that influences a tick (including rng state and id counters) round-trips,
## so save → reload resumes tick-for-tick identically.

const TICKS_PER_DAY := 144
const MINUTES_PER_TICK := 10

var db_path := ""
var params := {}          # full worldgen_params.json; tuning under params.tuning
var rng := RandomNumberGenerator.new()

var current_tick := 0
var world_seed := 0
var days_since_outbreak := 0
var next_noise_id := 1
var next_horde_id := 1

var items := {}           # item_id -> {name, category, weight, spoils}
var regions := {}         # region_id -> {name, kind, cx, cy, radius, density}
var buildings := {}       # building_id -> {type, x, y, region_id, initial_stock, container_ids: []}
var containers := {}      # container_id -> {building_id, type, items: {item_id: qty}}
var groups := {}          # group_id -> full mutable group dict incl. inventory: {item_id: qty}
var noise_events: Array = []   # [{id, x, y, magnitude, initial_mag, tick_created, drifters}]
var hordes := {}          # horde_id -> {x, y, size, target_x, target_y, has_target, ticks_since_stimulus}

var player_inventories := {}   # player_id -> {item_id: qty} — players drain the same pool
var door_states := {}          # building_id -> {door_index: open} — only doors ever touched
var initial_zombies := 0.0     # fixed at worldgen; the conservation baseline for the dead
var zombies_killed := 0        # permanent decrements, each with an event-log row

# Milestone 5: the body. Conditions are per-player wound state; infection
# states are HOST-ONLY TRUTH (never replicated, not even to the bitten
# player); the consumption ledger is the only door items leave the world by.
var player_conditions := {}    # player_id -> [ {id, location, condition, severity, tick_applied, treated} ]
var infection_states := {}     # player_id -> {established, stage, bite_tick, bite_location, stage_tick}
var next_condition_id := 1
var pending_consumption: Array = []   # ledger rows not yet flushed
var consumption_seq := 0       # total ledger rows ever (db rows + pending)

# Milestone 6: needs and the consumed world. player_needs is host-only body
# state like conditions (never replicated; symptoms only). player_context is
# TRANSIENT scene-layer input (indoors/darkness/company/exertion) pushed by
# the director — an external input like player actions, constant defaults
# when absent so headless runs stay deterministic. water_fail_day and the
# regions' power_fail_day make powered/water-on pure functions of the day.
var player_needs := {}         # player_id -> {hunger, thirst, sleep, warmth, morale, last_meals}
var player_context := {}       # player_id -> {indoors, powered_interior, dark, company, isolated, exertion, trauma01, sleeping, x, z, region, heading, threat_near} (transient)
var water_fail_day := 21

# Milestone 7: the Director. `director` is persisted pacing state (canonical
# JSON row, part of the determinism hash). Inputs are TRANSIENT external
# signals from the scene (player noises for horde-redirect eligibility,
# escalation triggers, harm notes land directly in state); the outbox is
# the sim->scene channel whose orders the scene expresses as ordinary
# stimuli. Director event rows are host-only forensics like body/infection.
var director := {}             # persisted; see DirectorSystem.STATE_DEFAULTS
var director_inputs := { "player_noises": [], "triggers": [] }   # transient
var director_outbox: Array = []                                  # transient


## External input: a player-caused loud event (scene reports it, exactly as
## footstep noise already flows host-side). Feeds horde-redirect eligibility.
func director_player_noise(player_id: int, x: float, y: float, magnitude: float) -> void:
	director_inputs.player_noises.append({ "pid": player_id, "x": x, "y": y,
		"mag": magnitude, "tick": current_tick })


## External input: an escalation-tier outcome (the PbtA miss made real).
func director_trigger(player_id: int, x: float, y: float, kind: String) -> void:
	director_inputs.triggers.append({ "pid": player_id, "x": x, "y": y,
		"kind": kind, "tick": current_tick })
	log_event("director", "Escalation trigger: %s (survivor %d)." % [kind, player_id],
		{ "player": player_id, "kind": kind, "at": [snappedf(x, 1), snappedf(y, 1)] })


## External input: a downing or major wound starts the mandatory grace
## window — no hard moves against this player until it lapses.
func director_note_harm(player_id: int, kind: String) -> void:
	var s := DirectorSystem.ensure_state(self)
	s.graces[str(player_id)] = current_tick + int(p("director_grace_ticks"))
	log_event("director", "Grace window: %s (survivor %d)." % [kind, player_id],
		{ "player": player_id, "kind": kind, "until": s.graces[str(player_id)] })

var pending_log: Array = []    # event rows not yet flushed: {tick, event_type, message, data}
var log_seq := 0               # total events ever logged (db rows + pending)

var _scavengers := ScavengerSystem.new()
var _noise := NoiseSystem.new()
var _hordes := HordeSystem.new()
var _raids := RaidSystem.new()


func p(key: String):
	return params.tuning[key]


# ------------------------------------------------------------------ tick loop

## One fixed tick = 10 in-game minutes. Order is the architectural contract:
## groups act, then noise propagates, then hordes behave, then (daily) needs
## and desperation update.
func advance_tick() -> void:
	current_tick += 1
	_scavengers.tick(self)
	_noise.tick(self)
	_hordes.tick(self)
	NeedsSystem.tick(self)
	DirectorSystem.tick(self)
	if current_tick % TICKS_PER_DAY == 0:
		days_since_outbreak += 1
		# Order matters: groups eat first, so the desperation update reads
		# today's meal outcome; spoilage before body rolls so a fresh gut
		# has today's food truth; grid failure announcements last-but-logged.
		NeedsSystem.daily_group_meals(self)
		NeedsSystem.daily_spoilage(self)
		NeedsSystem.daily_infrastructure(self)
		_raids.daily_needs_update(self)
		BodySystem.daily_tick(self)
		log_event("day", "Day %d begins." % days_since_outbreak)


func resolve_raid(attacker: Dictionary, defender: Dictionary) -> void:
	_raids.resolve(self, attacker, defender)


func emit_noise(x: float, y: float, magnitude: float) -> void:
	_noise.emit(self, x, y, magnitude)


func minutes_of_day() -> int:
	return (current_tick * MINUTES_PER_TICK) % 1440


func datetime_string() -> String:
	var minutes := minutes_of_day()
	@warning_ignore("integer_division")
	return "Day %d %02d:%02d" % [current_tick / TICKS_PER_DAY, minutes / 60, minutes % 60]


func log_event(event_type: String, message: String, data := {}) -> void:
	log_seq += 1
	pending_log.append({
		"tick": current_tick, "event_type": event_type, "message": message,
		"data": JSON.stringify(data) if not data.is_empty() else "",
		"seq": log_seq,
	})


# ------------------------------------------------------------ inventory logic

## The only way items ever change hands. Moves up to `qty` of `item_id` from
## one inventory dict to another and returns the amount actually moved.
## Since Milestone 5 items CAN leave the world — but only through
## consume_item and its append-only ledger, never silently.
func transfer_item(from_inv: Dictionary, to_inv: Dictionary, item_id: int, qty: int) -> int:
	var available: int = from_inv.get(item_id, 0)
	var moved: int = mini(qty, available)
	if moved <= 0:
		return 0
	if available - moved == 0:
		from_inv.erase(item_id)
	else:
		from_inv[item_id] = available - moved
	to_inv[item_id] = to_inv.get(item_id, 0) + moved
	return moved


## The evolved conservation identity (Milestone 5):
##   containers + groups + players + logged consumption == generation, exact.
## Every consumed item writes a ledger row in the same call that removes it;
## there is no other way for a quantity to leave an inventory except transfer.
func consume_item(owner: String, inv: Dictionary, item_id: int, qty: int, reason: String) -> int:
	var available: int = inv.get(item_id, 0)
	var used: int = mini(qty, available)
	if used <= 0:
		return 0
	if available - used == 0:
		inv.erase(item_id)
	else:
		inv[item_id] = available - used
	consumption_seq += 1
	pending_consumption.append({ "seq": consumption_seq, "tick": current_tick,
		"owner": owner, "item_id": item_id, "quantity": used, "reason": reason })
	return used


## Inflow side of the ledger (M6): municipal taps while the water runs, and
## conversion yields (spoiled variants appearing, empties coming back from a
## drink). Reasons on inflow rows end in "_yield" or are "tap_fill"; the
## identity becomes worldgen + inflows == held + outflows, per item, exact.
func spawn_item(owner: String, inv: Dictionary, item_id: int, qty: int, reason: String) -> void:
	if qty <= 0:
		return
	inv[item_id] = inv.get(item_id, 0) + qty
	consumption_seq += 1
	pending_consumption.append({ "seq": consumption_seq, "tick": current_tick,
		"owner": owner, "item_id": item_id, "quantity": qty, "reason": reason })


## One item becomes another (spoilage, drinking a bottle down to an empty):
## an outflow row and an inflow row in the same call — nothing silent.
func convert_item(owner: String, inv: Dictionary, from_id: int, to_id: int, qty: int, reason: String) -> int:
	var converted := consume_item(owner, inv, from_id, qty, reason)
	if converted > 0:
		spawn_item(owner, inv, to_id, converted, reason + "_yield")
	return converted


func item_id_by_name(item_name: String) -> int:
	for item_id in items:
		if items[item_id].name == item_name:
			return item_id
	return -1


func conditions_for(player_id: int) -> Array:
	if not player_conditions.has(player_id):
		player_conditions[player_id] = []
	return player_conditions[player_id]


func needs_for(player_id: int) -> Dictionary:
	if not player_needs.has(player_id):
		player_needs[player_id] = { "hunger": 0.0, "thirst": 0.0, "sleep": 0.0,
			"warmth": 1.0, "morale": 0.7, "last_meals": "" }
	return player_needs[player_id]


func context_for(player_id: int) -> Dictionary:
	# Constant defaults when no scene layer pushes context (headless runs):
	# outdoors, alone-but-not-isolated, unexerted — deterministic.
	return player_context.get(player_id, { "indoors": false, "powered_interior": false,
		"dark": false, "company": false, "isolated": false, "exertion": 1.0,
		"trauma01": 0.0, "sleeping": false })


func set_player_context(player_id: int, ctx: Dictionary) -> void:
	player_context[player_id] = ctx


# --------------------------------------------- infrastructure clock (M6)

func region_powered(region_id: int) -> bool:
	if not regions.has(region_id):
		return false
	return days_since_outbreak < int(regions[region_id].get("power_fail_day", 10))


func water_on() -> bool:
	return days_since_outbreak < water_fail_day


func inventory_weight(inv: Dictionary) -> float:
	var total := 0.0
	for item_id in inv:
		total += items[item_id].weight * inv[item_id]
	return total


func inventory_category_total(inv: Dictionary, category: String) -> int:
	var total := 0
	for item_id in inv:
		if items[item_id].category == category:
			total += inv[item_id]
	return total


func building_stock(building_id: int) -> int:
	var total := 0
	for container_id in buildings[building_id].container_ids:
		for item_id in containers[container_id].items:
			total += containers[container_id].items[item_id]
	return total


func building_fullness(building_id: int) -> float:
	var initial: int = buildings[building_id].initial_stock
	if initial <= 0:
		return 0.0
	return clampf(float(building_stock(building_id)) / float(initial), 0.0, 1.0)


func group_supply_days(group: Dictionary) -> float:
	var food := inventory_category_total(group.inventory, "food")
	return float(food) / (float(group.member_count) * float(p("food_units_per_member_day")))


func nearest_region_id(x: float, y: float) -> int:
	var best_id := -1
	var best_dist := INF
	for region_id in regions:
		var region: Dictionary = regions[region_id]
		var d: float = Vector2(x, y).distance_to(Vector2(region.cx, region.cy))
		if d < best_dist:
			best_dist = d
			best_id = region_id
	return best_id


# -------------------------------------------------------------- persistence

func load_from_db(p_db_path: String) -> bool:
	db_path = p_db_path
	params = JSON.parse_string(FileAccess.get_file_as_string("res://data/worldgen_params.json"))
	var db := SimDB.new()
	if not db.open(db_path):
		return false

	# Pre-M4 worlds lack the zombie accounting columns; add them in place.
	if int(db.scalar("SELECT COUNT(*) FROM pragma_table_info('world_state') WHERE name='initial_zombies'", [], 0)) == 0:
		db.exec("ALTER TABLE world_state ADD COLUMN initial_zombies REAL NOT NULL DEFAULT 0")
		db.exec("ALTER TABLE world_state ADD COLUMN zombies_killed INTEGER NOT NULL DEFAULT 0")
		db.exec("UPDATE world_state SET initial_zombies = (SELECT COALESCE(SUM(zombie_density),0) FROM regions) + (SELECT COALESCE(SUM(size),0) FROM hordes) + (SELECT COALESCE(SUM(drifters),0) FROM noise_events)")

	# Pre-M6 worlds lack the decay-timeline and needs columns; add them with
	# seed-derived values so old worlds get a coherent (if late-assigned)
	# infrastructure schedule.
	if int(db.scalar("SELECT COUNT(*) FROM pragma_table_info('world_state') WHERE name='water_fail_day'", [], 0)) == 0:
		var seed_now := int(db.scalar("SELECT world_seed FROM world_state", [], 0))
		db.exec("ALTER TABLE world_state ADD COLUMN water_fail_day INTEGER NOT NULL DEFAULT 21")
		db.exec("UPDATE world_state SET water_fail_day = ?", [16 + (absi(hash("water:%d" % seed_now)) % 11)])
		db.exec("ALTER TABLE regions ADD COLUMN power_fail_day INTEGER NOT NULL DEFAULT 10")
		for row in db.rows("SELECT id FROM regions"):
			db.exec("UPDATE regions SET power_fail_day = ? WHERE id = ?",
				[4 + (absi(hash("power:%d:%d" % [seed_now, int(row.id)])) % 15), int(row.id)])
	if int(db.scalar("SELECT COUNT(*) FROM pragma_table_info('item_catalog') WHERE name='perish_days'", [], 0)) == 0:
		db.exec("ALTER TABLE item_catalog ADD COLUMN perish_days INTEGER NOT NULL DEFAULT 0")
		db.exec("UPDATE item_catalog SET perish_days = 4 WHERE name = 'fresh_produce'")
	if int(db.scalar("SELECT COUNT(*) FROM pragma_table_info('npc_groups') WHERE name='starve_days'", [], 0)) == 0:
		db.exec("ALTER TABLE npc_groups ADD COLUMN starve_days INTEGER NOT NULL DEFAULT 0")

	var ws: Dictionary = db.rows("SELECT * FROM world_state WHERE id = 1")[0]
	current_tick = ws.current_tick
	world_seed = ws.world_seed
	days_since_outbreak = ws.days_since_outbreak
	next_noise_id = ws.next_noise_id
	next_horde_id = ws.next_horde_id
	initial_zombies = float(ws.initial_zombies)
	zombies_killed = int(ws.zombies_killed)
	water_fail_day = int(ws.water_fail_day)
	rng.state = ws.rng_state

	items.clear()
	for row in db.rows("SELECT * FROM item_catalog ORDER BY id"):
		items[int(row.id)] = { "name": row.name, "category": row.category, "weight": float(row.weight),
			"spoils": int(row.spoils), "perish_days": int(row.perish_days) }

	regions.clear()
	for row in db.rows("SELECT * FROM regions ORDER BY id"):
		regions[int(row.id)] = { "name": row.name, "kind": row.kind, "cx": float(row.center_x),
			"cy": float(row.center_y), "radius": float(row.radius), "density": float(row.zombie_density),
			"power_fail_day": int(row.power_fail_day) }

	buildings.clear()
	for row in db.rows("SELECT * FROM buildings ORDER BY id"):
		buildings[int(row.id)] = { "type": row.type, "x": float(row.x), "y": float(row.y),
			"region_id": int(row.region_id), "initial_stock": int(row.initial_stock), "container_ids": [] }

	containers.clear()
	for row in db.rows("SELECT * FROM containers ORDER BY id"):
		containers[int(row.id)] = { "building_id": int(row.building_id), "type": row.container_type, "items": {} }
		buildings[int(row.building_id)].container_ids.append(int(row.id))
	for row in db.rows("SELECT * FROM container_items ORDER BY container_id, item_id"):
		containers[int(row.container_id)].items[int(row.item_id)] = int(row.quantity)

	groups.clear()
	for row in db.rows("SELECT * FROM npc_groups ORDER BY id"):
		groups[int(row.id)] = {
			"id": int(row.id), "name": row.name, "archetype": row.archetype,
			"home_region": int(row.home_region), "home_building_id": int(row.home_building_id),
			"member_count": int(row.member_count), "aggression": float(row.aggression),
			"desperation": float(row.desperation), "x": float(row.x), "y": float(row.y),
			"state": row.state,
			"target_building_id": int(row.target_building_id) if row.target_building_id != null else -1,
			"raid_target_group_id": int(row.raid_target_group_id) if row.raid_target_group_id != null else -1,
			"action_ticks_left": int(row.action_ticks_left), "next_decision_tick": int(row.next_decision_tick),
			"trip_start_weight": float(row.trip_start_weight),
			"starve_days": int(row.starve_days),
			"inventory": {},
		}
	for row in db.rows("SELECT * FROM group_inventory ORDER BY group_id, item_id"):
		groups[int(row.group_id)].inventory[int(row.item_id)] = int(row.quantity)

	noise_events.clear()
	for row in db.rows("SELECT * FROM noise_events ORDER BY id"):
		noise_events.append({ "id": int(row.id), "x": float(row.x), "y": float(row.y),
			"magnitude": float(row.magnitude), "initial_mag": float(row.initial_mag),
			"tick_created": int(row.tick_created), "drifters": float(row.drifters) })

	hordes.clear()
	for row in db.rows("SELECT * FROM hordes ORDER BY id"):
		hordes[int(row.id)] = { "x": float(row.x), "y": float(row.y), "size": float(row.size),
			"target_x": float(row.target_x) if row.target_x != null else 0.0,
			"target_y": float(row.target_y) if row.target_y != null else 0.0,
			"has_target": int(row.has_target) == 1, "ticks_since_stimulus": int(row.ticks_since_stimulus) }

	# Milestone 1 worlds predate this table; create it so they stay loadable.
	db.exec("CREATE TABLE IF NOT EXISTS player_inventory (player_id INTEGER NOT NULL, item_id INTEGER NOT NULL REFERENCES item_catalog(id), quantity INTEGER NOT NULL, PRIMARY KEY (player_id, item_id))")
	player_inventories.clear()
	for row in db.rows("SELECT * FROM player_inventory ORDER BY player_id, item_id"):
		var pid := int(row.player_id)
		if not player_inventories.has(pid):
			player_inventories[pid] = {}
		player_inventories[pid][int(row.item_id)] = int(row.quantity)

	db.exec("CREATE TABLE IF NOT EXISTS door_states (building_id INTEGER NOT NULL REFERENCES buildings(id), door_index INTEGER NOT NULL, open INTEGER NOT NULL, PRIMARY KEY (building_id, door_index))")
	door_states.clear()
	for row in db.rows("SELECT * FROM door_states ORDER BY building_id, door_index"):
		var bid := int(row.building_id)
		if not door_states.has(bid):
			door_states[bid] = {}
		door_states[bid][int(row.door_index)] = int(row.open) == 1

	# Milestone 5 tables; pre-M5 worlds get them created in place.
	db.exec("CREATE TABLE IF NOT EXISTS player_conditions (id INTEGER PRIMARY KEY, player_id INTEGER NOT NULL, location TEXT NOT NULL, condition TEXT NOT NULL, severity INTEGER NOT NULL DEFAULT 1, tick_applied INTEGER NOT NULL, treated INTEGER NOT NULL DEFAULT 0)")
	db.exec("CREATE TABLE IF NOT EXISTS infection_state (player_id INTEGER PRIMARY KEY, established INTEGER NOT NULL, stage INTEGER NOT NULL DEFAULT 0, bite_tick INTEGER NOT NULL, bite_location TEXT NOT NULL, stage_tick INTEGER NOT NULL)")
	db.exec("CREATE TABLE IF NOT EXISTS consumption_log (id INTEGER PRIMARY KEY, tick INTEGER NOT NULL, owner TEXT NOT NULL, item_id INTEGER NOT NULL, quantity INTEGER NOT NULL, reason TEXT NOT NULL)")
	player_conditions.clear()
	for row in db.rows("SELECT * FROM player_conditions ORDER BY id"):
		conditions_for(int(row.player_id)).append({ "id": int(row.id), "player_id": int(row.player_id),
			"location": row.location, "condition": row.condition, "severity": int(row.severity),
			"tick_applied": int(row.tick_applied), "treated": int(row.treated) == 1 })
	next_condition_id = int(db.scalar("SELECT COALESCE(MAX(id), 0) FROM player_conditions", [], 0)) + 1
	infection_states.clear()
	for row in db.rows("SELECT * FROM infection_state ORDER BY player_id"):
		infection_states[int(row.player_id)] = { "player_id": int(row.player_id),
			"established": int(row.established) == 1, "stage": int(row.stage),
			"bite_tick": int(row.bite_tick), "bite_location": row.bite_location,
			"stage_tick": int(row.stage_tick) }
	consumption_seq = int(db.scalar("SELECT COUNT(*) FROM consumption_log", [], 0))
	pending_consumption.clear()

	db.exec("CREATE TABLE IF NOT EXISTS player_needs (player_id INTEGER PRIMARY KEY, hunger REAL NOT NULL DEFAULT 0, thirst REAL NOT NULL DEFAULT 0, sleep REAL NOT NULL DEFAULT 0, warmth REAL NOT NULL DEFAULT 1, morale REAL NOT NULL DEFAULT 0.7, last_meals TEXT NOT NULL DEFAULT '')")
	player_needs.clear()
	for row in db.rows("SELECT * FROM player_needs ORDER BY player_id"):
		player_needs[int(row.player_id)] = { "hunger": float(row.hunger), "thirst": float(row.thirst),
			"sleep": float(row.sleep), "warmth": float(row.warmth), "morale": float(row.morale),
			"last_meals": str(row.last_meals) }
	player_context.clear()

	db.exec("CREATE TABLE IF NOT EXISTS director_state (id INTEGER PRIMARY KEY CHECK (id = 1), state TEXT NOT NULL)")
	director = {}
	for row in db.rows("SELECT state FROM director_state WHERE id = 1"):
		var parsed = JSON.parse_string(str(row.state))
		if parsed is Dictionary:
			director = parsed
	director_inputs = { "player_noises": [], "triggers": [] }
	director_outbox = []

	log_seq = int(db.scalar("SELECT COUNT(*) FROM event_log", [], 0))
	pending_log.clear()
	db.close()
	print("SimWorld: loaded %s (tick %d, %d buildings, %d groups)" % [db_path, current_tick, buildings.size(), groups.size()])
	return true


func flush_to_db() -> bool:
	var db := SimDB.new()
	if not db.open(db_path):
		return false
	db.begin()

	db.exec("UPDATE world_state SET current_tick = ?, days_since_outbreak = ?, ingame_datetime = ?, rng_state = ?, next_noise_id = ?, next_horde_id = ?, initial_zombies = ?, zombies_killed = ?, water_fail_day = ? WHERE id = 1",
		[current_tick, days_since_outbreak, datetime_string(), rng.state, next_noise_id, next_horde_id,
		initial_zombies, zombies_killed, water_fail_day])

	db.exec("UPDATE regions SET zombie_density = 0")
	for region_id in regions:
		db.exec("UPDATE regions SET zombie_density = ? WHERE id = ?", [regions[region_id].density, region_id])

	db.exec("DELETE FROM container_items")
	for container_id in containers:
		for item_id in containers[container_id].items:
			db.exec("INSERT INTO container_items (container_id, item_id, quantity) VALUES (?, ?, ?)",
				[container_id, item_id, containers[container_id].items[item_id]])

	db.exec("DELETE FROM group_inventory")
	db.exec("DELETE FROM npc_groups")
	for group_id in groups:
		var g: Dictionary = groups[group_id]
		db.exec("INSERT INTO npc_groups (id, name, archetype, home_region, home_building_id, member_count, aggression, desperation, x, y, state, target_building_id, raid_target_group_id, action_ticks_left, next_decision_tick, trip_start_weight, starve_days) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
			[group_id, g.name, g.archetype, g.home_region, g.home_building_id, g.member_count,
			g.aggression, g.desperation, g.x, g.y, g.state,
			null if g.target_building_id < 0 else g.target_building_id,
			null if g.raid_target_group_id < 0 else g.raid_target_group_id,
			g.action_ticks_left, g.next_decision_tick, g.trip_start_weight, g.starve_days])
		for item_id in g.inventory:
			db.exec("INSERT INTO group_inventory (group_id, item_id, quantity) VALUES (?, ?, ?)",
				[group_id, item_id, g.inventory[item_id]])

	db.exec("DELETE FROM noise_events")
	for ev in noise_events:
		db.exec("INSERT INTO noise_events (id, x, y, magnitude, initial_mag, tick_created, drifters) VALUES (?, ?, ?, ?, ?, ?, ?)",
			[ev.id, ev.x, ev.y, ev.magnitude, ev.initial_mag, ev.tick_created, ev.drifters])

	db.exec("DELETE FROM hordes")
	for horde_id in hordes:
		var h: Dictionary = hordes[horde_id]
		db.exec("INSERT INTO hordes (id, x, y, size, target_x, target_y, has_target, ticks_since_stimulus) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
			[horde_id, h.x, h.y, h.size,
			h.target_x if h.has_target else null, h.target_y if h.has_target else null,
			1 if h.has_target else 0, h.ticks_since_stimulus])

	db.exec("DELETE FROM player_inventory")
	for player_id in player_inventories:
		for item_id in player_inventories[player_id]:
			db.exec("INSERT INTO player_inventory (player_id, item_id, quantity) VALUES (?, ?, ?)",
				[player_id, item_id, player_inventories[player_id][item_id]])

	db.exec("DELETE FROM door_states")
	for building_id in door_states:
		for door_index in door_states[building_id]:
			db.exec("INSERT INTO door_states (building_id, door_index, open) VALUES (?, ?, ?)",
				[building_id, door_index, 1 if door_states[building_id][door_index] else 0])

	db.exec("DELETE FROM player_conditions")
	for player_id in player_conditions:
		for row in player_conditions[player_id]:
			db.exec("INSERT INTO player_conditions (id, player_id, location, condition, severity, tick_applied, treated) VALUES (?, ?, ?, ?, ?, ?, ?)",
				[row.id, player_id, row.location, row.condition, row.severity,
				row.tick_applied, 1 if row.treated else 0])

	db.exec("DELETE FROM infection_state")
	for player_id in infection_states:
		var inf: Dictionary = infection_states[player_id]
		db.exec("INSERT INTO infection_state (player_id, established, stage, bite_tick, bite_location, stage_tick) VALUES (?, ?, ?, ?, ?, ?)",
			[player_id, 1 if inf.established else 0, inf.stage, inf.bite_tick,
			inf.bite_location, inf.stage_tick])

	for entry in pending_consumption:
		db.exec("INSERT INTO consumption_log (id, tick, owner, item_id, quantity, reason) VALUES (?, ?, ?, ?, ?, ?)",
			[entry.seq, entry.tick, entry.owner, entry.item_id, entry.quantity, entry.reason])
	pending_consumption.clear()

	db.exec("DELETE FROM player_needs")
	for player_id in player_needs:
		var n: Dictionary = player_needs[player_id]
		db.exec("INSERT INTO player_needs (player_id, hunger, thirst, sleep, warmth, morale, last_meals) VALUES (?, ?, ?, ?, ?, ?, ?)",
			[player_id, n.hunger, n.thirst, n.sleep, n.warmth, n.morale, n.last_meals])

	db.exec("DELETE FROM director_state")
	if not director.is_empty():
		db.exec("INSERT INTO director_state (id, state) VALUES (1, ?)",
			[DirectorSystem.canonical(director)])

	for entry in pending_log:
		db.exec("INSERT INTO event_log (id, tick, event_type, message, data) VALUES (?, ?, ?, ?, ?)",
			[entry.seq, entry.tick, entry.event_type, entry.message, entry.data])
	pending_log.clear()

	db.commit()
	db.close()
	print("SimWorld: saved %s at tick %d" % [db_path, current_tick])
	return true


# ------------------------------------------------- snapshots for replication

## Static world description, sent once to each joining client.
func static_snapshot() -> Dictionary:
	var building_list := []
	for building_id in buildings:
		var b: Dictionary = buildings[building_id]
		building_list.append([building_id, b.type, b.x, b.y])
	var region_list := []
	for region_id in regions:
		var r: Dictionary = regions[region_id]
		region_list.append([r.cx, r.cy, r.kind, r.radius])
	return { "world_size": params.world.size, "buildings": building_list, "regions": region_list }


## Compact dynamic state, pushed to clients on a timer. Building fullness is
## ordered exactly like static_snapshot's building list.
func snapshot() -> Dictionary:
	var fullness := PackedFloat32Array()
	fullness.resize(buildings.size())
	var idx := 0
	for building_id in buildings:
		fullness[idx] = building_fullness(building_id)
		idx += 1

	var group_list := []
	for group_id in groups:
		var g: Dictionary = groups[group_id]
		group_list.append([group_id, snappedf(g.x, 0.1), snappedf(g.y, 0.1), g.member_count, snappedf(g.desperation, 0.01), g.state])

	var horde_list := []
	for horde_id in hordes:
		var h: Dictionary = hordes[horde_id]
		horde_list.append([horde_id, snappedf(h.x, 0.1), snappedf(h.y, 0.1), snappedf(h.size, 0.1)])

	var noise_list := []
	for ev in noise_events:
		noise_list.append([snappedf(ev.x, 0.1), snappedf(ev.y, 0.1), snappedf(ev.magnitude, 0.1), current_tick - ev.tick_created])

	# SECRECY LAW: body, infection, and director rows are host-only
	# forensics. They must never ride the replicated log tail — a bitten
	# player would read its establishment roll, and the Director's whole
	# deniability rests on its ledger staying off the wire.
	var log_tail := []
	var start: int = maxi(0, pending_log.size() - 12)
	for i in range(start, pending_log.size()):
		if pending_log[i].event_type in ["body", "infection", "director"]:
			continue
		log_tail.append([pending_log[i].seq, pending_log[i].message])
		if log_tail.size() >= 6:
			break

	var ambient := 0.0
	for region_id in regions:
		ambient += regions[region_id].density
	var horde_total := 0.0
	for horde_id in hordes:
		horde_total += hordes[horde_id].size
	var drifting := 0.0
	for ev in noise_events:
		drifting += ev.drifters

	# M6: powered/water flags for the map overlay — world knowledge, freely
	# replicated (the decay timeline is nothing like the infection secret).
	var powered := PackedByteArray()
	for region_id in regions:
		powered.append(1 if region_powered(region_id) else 0)

	return {
		"tick": current_tick, "datetime": datetime_string(),
		"fullness": fullness, "groups": group_list, "hordes": horde_list, "noises": noise_list,
		"log": log_tail,
		"zombies": [snappedf(ambient, 0.1), snappedf(horde_total, 0.1), snappedf(drifting, 0.1)],
		"powered": powered, "water_on": water_on(),
	}


# ------------------------------------------------- player interaction (host)
# The physical world's only write path. Called on the host — directly by the
# host's own UI, via validated RPC for clients (see NetworkManager). Nothing
# here touches the database; state lives in memory like everything else and
# persists on flush. No rng is consumed, so the sim's determinism contract
# is untouched by player actions (they are external inputs, like joining).

func player_inventory(player_id: int) -> Dictionary:
	if not player_inventories.has(player_id):
		player_inventories[player_id] = {}
	return player_inventories[player_id]


func player_carry_weight(player_id: int) -> float:
	return inventory_weight(player_inventory(player_id))


## Live contents of a container, shaped for the loot UI:
## [[item_id, name, qty, unit_weight], ...] in item-id order.
func container_contents(container_id: int) -> Array:
	if not containers.has(container_id):
		return []
	var contents: Dictionary = containers[container_id].items
	var ids := contents.keys()
	ids.sort()
	var result := []
	for item_id in ids:
		result.append([item_id, items[item_id].name, contents[item_id], items[item_id].weight])
	return result


## Host-validated take. Decrements the same container_items the scavenger
## groups drain, credits the player, logs it. Returns the outcome plus fresh
## contents/weight so the caller can update UI atomically.
func player_take(player_id: int, container_id: int, item_id: int, qty: int) -> Dictionary:
	# M6: hunger weakness lowers the carry ceiling (host truth via effects).
	var carry_max: float = float(p("player_carry_weight")) \
		* float(BodySystem.effects(self, player_id).carry_mult)
	var result := { "ok": false, "reason": "", "taken": 0, "container_id": container_id,
		"contents": [], "carry": 0.0, "carry_max": carry_max }
	if not containers.has(container_id):
		result.reason = "No such container."
		return result
	var contents: Dictionary = containers[container_id].items
	if not items.has(item_id) or contents.get(item_id, 0) <= 0:
		result.reason = "Nothing like that in there."
		result.contents = container_contents(container_id)
		result.carry = player_carry_weight(player_id)
		return result

	var inv := player_inventory(player_id)
	var unit_weight: float = items[item_id].weight
	var room: int = int((result.carry_max - inventory_weight(inv)) / maxf(0.01, unit_weight))
	if room <= 0:
		result.reason = "Too heavy — you can't carry any more."
		result.contents = container_contents(container_id)
		result.carry = player_carry_weight(player_id)
		return result

	var moved := transfer_item(contents, inv, item_id, mini(qty, room))
	result.ok = moved > 0
	result.taken = moved
	if moved == room and moved < qty and contents.get(item_id, 0) > 0:
		result.reason = "Carried what you could — too heavy to take the rest."
	var building_id: int = containers[container_id].building_id
	log_event("loot", "Survivor %d took %dx %s from %s %d (building %d)." %
		[player_id, moved, items[item_id].name, containers[container_id].type, container_id, building_id],
		{ "player": player_id, "container": container_id, "item": item_id, "qty": moved })
	result.contents = container_contents(container_id)
	result.carry = player_carry_weight(player_id)
	return result


## Player inventory shaped for UI: [[item_id, name, qty, unit_weight], ...].
func player_inventory_listing(player_id: int) -> Array:
	var inv := player_inventory(player_id)
	var ids := inv.keys()
	ids.sort()
	var result := []
	for item_id in ids:
		result.append([item_id, items[item_id].name, inv[item_id], items[item_id].weight])
	return result


## Doors persist as explicit absolute states, set by whoever toggles them
## (the requester reports the target state derived from its own geometry;
## scenario defaults from the deterministic assembler cover untouched doors).
func set_door_state(building_id: int, door_index: int, open: bool) -> void:
	if not buildings.has(building_id):
		return
	if not door_states.has(building_id):
		door_states[building_id] = {}
	door_states[building_id][door_index] = open


func door_overrides(building_id: int) -> Dictionary:
	return door_states.get(building_id, {}).duplicate()


## Everything a client needs to assemble building `building_id` physically.
## Deterministic input to BuildingAssembler on host and client alike (door
## overrides are the one live-state addition — they come from the database).
func assembly_manifest(building_id: int) -> Dictionary:
	if not buildings.has(building_id):
		return {}
	var b: Dictionary = buildings[building_id]
	var container_list := []
	for container_id in b.container_ids:
		container_list.append([container_id, containers[container_id].type])
	return {
		"building_id": building_id, "world_seed": world_seed,
		"building_type": b.type, "region_kind": regions[b.region_id].kind,
		"position": [b.x, b.y],
		"containers": container_list,
		"doors": door_overrides(building_id),
	}


# ---------------------------------------------- zombie embodiment accounting
# The embodiment law mirrors the streaming law: this sim remains the only
# authority on how many zombies exist. The ZombieDirector (host scene layer)
# draws counts out when embodying near players and returns survivors on
# dissolution; embodied bodies are simply counts that currently live outside
# these fields. Kills decrement permanently. No rng is consumed here, so the
# sim's determinism contract is untouched.

func draw_ambient(region_id: int, amount: float) -> float:
	if not regions.has(region_id) or amount <= 0.0:
		return 0.0
	var drawn: float = minf(amount, regions[region_id].density)
	regions[region_id].density -= drawn
	return drawn


func draw_horde(horde_id: int, amount: float) -> float:
	if not hordes.has(horde_id) or amount <= 0.0:
		return 0.0
	var drawn: float = minf(amount, hordes[horde_id].size)
	hordes[horde_id].size -= drawn
	return drawn


## Dissolution folding rule (see DESIGN.md): survivors return to their source
## horde if it still exists, otherwise to the region nearest their position.
## Positions are forgotten; counts never are.
func return_zombies(source_kind: String, source_id: int, amount: float, x: float, y: float) -> void:
	if amount <= 0.0:
		return
	if source_kind == "horde" and hordes.has(source_id):
		hordes[source_id].size += amount
		return
	if source_kind == "region" and regions.has(source_id):
		regions[source_id].density += amount
		return
	regions[nearest_region_id(x, y)].density += amount


## A kill while embodied permanently decrements the population it came from
## (the count was already drawn out; it just never returns).
func kill_zombie(source_kind: String, source_id: int, player_id: int, x: float, y: float) -> void:
	zombies_killed += 1
	log_event("kill", "Survivor %d killed a zombie at (%.0f, %.0f) (%s %d). Total killed: %d." %
		[player_id, x, y, source_kind, source_id, zombies_killed],
		{ "player": player_id, "source": source_kind, "source_id": source_id })


## Abstract-side terms of the conservation identity (embodied is the
## director's term; headless audits see embodied == 0).
func zombie_totals() -> Dictionary:
	var ambient := 0.0
	for region_id in regions:
		ambient += regions[region_id].density
	var horde_total := 0.0
	for horde_id in hordes:
		horde_total += hordes[horde_id].size
	var drifting := 0.0
	for ev in noise_events:
		drifting += ev.drifters
	return { "initial": initial_zombies, "ambient": ambient, "hordes": horde_total,
		"drifters": drifting, "killed": zombies_killed,
		"abstract_sum": ambient + horde_total + drifting }


# -------------------------------------------------------------- inspection

func report(kind: String, id: int) -> String:
	match kind:
		"building":
			return _building_report(id)
		"group":
			return _group_report(id)
	return "Unknown inspect target."


func _building_report(building_id: int) -> String:
	if not buildings.has(building_id):
		return "Building %d does not exist." % building_id
	var b: Dictionary = buildings[building_id]
	var lines := ["[Building %d] %s in %s — stock %d/%d" %
		[building_id, b.type, regions[b.region_id].name, building_stock(building_id), b.initial_stock]]
	for container_id in b.container_ids:
		var c: Dictionary = containers[container_id]
		if c.items.is_empty():
			lines.append("  %s #%d: empty" % [c.type, container_id])
			continue
		var parts := []
		for item_id in c.items:
			parts.append("%s x%d" % [items[item_id].name, c.items[item_id]])
		lines.append("  %s #%d: %s" % [c.type, container_id, ", ".join(parts)])
	return "\n".join(lines)


func _group_report(group_id: int) -> String:
	if not groups.has(group_id):
		return "Group %d no longer exists." % group_id
	var g: Dictionary = groups[group_id]
	var lines := ["[Group %d] %s (%s) — %d members, state %s" % [group_id, g.name, g.archetype, g.member_count, g.state],
		"  home: building %d (%s) | aggression %.2f | desperation %.2f | supply %.1f days" %
		[g.home_building_id, regions[g.home_region].name, g.aggression, g.desperation, group_supply_days(g)],
		"  carrying %.1f / %.1f weight" % [inventory_weight(g.inventory), g.member_count * float(p("carry_per_member"))]]
	if g.inventory.is_empty():
		lines.append("  inventory: empty")
	else:
		var parts := []
		for item_id in g.inventory:
			parts.append("%s x%d" % [items[item_id].name, g.inventory[item_id]])
		lines.append("  inventory: " + ", ".join(parts))
	return "\n".join(lines)
