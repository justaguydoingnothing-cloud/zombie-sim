extends Node
## Autoload "CliRunner" — headless driver for testing and automation.
## Does nothing unless user args (after "--") are present, so it is inert in
## normal interactive runs.
##
## Modes (combine with `godot --headless --path . -- <args>`):
##   --gen --seed=N --db=PATH          generate a fresh world
##   --run-days=N --db=PATH            load, fast-forward N in-game days, save
##   --dump-totals --db=PATH           JSON: per-item totals (containers+groups)
##   --dump-hash --db=PATH             JSON: sha256 over all canonicalized tables
##   --sql=QUERY --db=PATH             run a read-only query, print rows as JSON
##   --host --db=PATH [--quit-after=S] host a session at 1x
##   --join=IP [--watch=S]             join, count snapshots, report and exit
##   --screenshot=PATH --after=S       (with --host/--join, windowed) save a PNG

var _opts := {}


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--"):
			var parts := arg.substr(2).split("=", true, 1)
			_opts[parts[0]] = parts[1] if parts.size() > 1 else "true"
	if _opts.is_empty():
		return
	_run.call_deferred()


func _run() -> void:
	var db_path: String = _opts.get("db", SimClock.DEFAULT_WORLD_PATH)
	if _opts.has("gen"):
		_quit(0 if SimClock.start_new_world(db_path, int(_opts.get("seed", "1"))) and _flush_and_close() else 1)
	elif _opts.has("run-days"):
		_run_days(db_path, int(_opts["run-days"]))
	elif _opts.has("dump-totals"):
		_dump_totals(db_path)
	elif _opts.has("dump-hash"):
		_dump_hash(db_path)
	elif _opts.has("sql"):
		_run_sql(db_path, _opts["sql"])
	elif _opts.has("host"):
		await _host(db_path)
	elif _opts.has("join"):
		await _join(_opts["join"])
	elif _opts.has("assemble"):
		_assemble_test(db_path, _opts["assemble"])
	elif _opts.has("loot-test"):
		_loot_test(db_path, int(_opts["loot-test"]))
	elif _opts.has("host-house"):
		await _host_house(db_path, int(_opts["host-house"]))
	elif _opts.has("join-house"):
		await _join_house(_opts["join-house"])
	elif _opts.has("zombie-audit"):
		_zombie_audit(db_path)
	elif _opts.has("z-stealth"):
		await _z_stealth(db_path)
	elif _opts.has("z-noise"):
		await _z_noise(db_path)
	elif _opts.has("z-combat"):
		await _z_combat(db_path)
	elif _opts.has("z-grab"):
		await _z_grab(db_path)
	elif _opts.has("z-horde"):
		await _z_horde(db_path)
	elif _opts.has("z-telegraph"):
		await _z_telegraph(db_path)
	elif _opts.has("town-walk-test"):
		await _town_walk_test(db_path)
	elif _opts.has("town-door-test"):
		await _town_door_test(db_path, int(_opts["town-door-test"]))
	elif _opts.has("host-town"):
		await _host_town(db_path)
	elif _opts.has("join-town"):
		await _join_town(_opts["join-town"])
	elif _opts.has("body-treat-test"):
		_body_treat_test(db_path)
	elif _opts.has("wound-infection-test"):
		_wound_infection_test(db_path)
	elif _opts.has("bite-chain-test"):
		_bite_chain_test(db_path, int(_opts.get("seeds", "5")))
	elif _opts.has("bite-fail-test"):
		_bite_fail_test(db_path)
	elif _opts.has("amputate-test"):
		_amputate_test(db_path, int(_opts.get("seeds", "40")))
	elif _opts.has("fever-ambiguity"):
		_fever_ambiguity(db_path)
	elif _opts.has("z-pursuit"):
		await _z_pursuit(db_path)
	elif _opts.has("z-attack"):
		await _z_attack(db_path)
	elif _opts.has("firearm-test"):
		await _firearm_test(db_path)
	elif _opts.has("secrecy-host"):
		await _secrecy_host(db_path)
	elif _opts.has("secrecy-probe"):
		await _secrecy_probe(_opts["secrecy-probe"])
	elif _opts.has("coop-med-host"):
		await _coop_med_host(db_path)
	elif _opts.has("coop-med-probe"):
		await _coop_med_probe(_opts["coop-med-probe"])
	elif _opts.has("needs-test"):
		_needs_test(db_path)
	elif _opts.has("temperature-test"):
		_temperature_test(db_path)
	elif _opts.has("spoilage-grid-test"):
		_spoilage_grid_test(db_path)
	elif _opts.has("sleep-test"):
		await _sleep_test(db_path)
	elif _opts.has("darkness-test"):
		await _darkness_test(db_path)
	elif _opts.has("morale-test"):
		await _morale_test(db_path)
	elif _opts.has("sleep-host"):
		await _sleep_host(db_path)
	elif _opts.has("sleep-probe"):
		await _sleep_probe(_opts["sleep-probe"])
	elif _opts.has("director-sim-test"):
		_director_sim_test(db_path)
	elif _opts.has("director-determinism"):
		_director_determinism(db_path)
	elif _opts.has("director-contrast"):
		await _director_contrast(db_path)
	elif _opts.has("director-grace-test"):
		await _director_grace_test(db_path)
	elif _opts.has("director-escalation-test"):
		await _director_escalation_test(db_path)
	elif _opts.has("director-audit"):
		_director_audit(db_path)


func _quit(code: int) -> void:
	get_tree().quit(code)


func _flush_and_close() -> bool:
	return SimClock.close_world()


# ------------------------------------------------------------------- modes

func _run_days(db_path: String, days: int) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	SimClock.set_speed(SimClock.Speed.PAUSED)  # we drive ticks manually
	var start := Time.get_ticks_msec()
	print("CliRunner: running %d days (%d ticks) at full speed..." % [days, days * SimWorld.TICKS_PER_DAY])
	SimClock.run_ticks_blocking(days * SimWorld.TICKS_PER_DAY, SimWorld.TICKS_PER_DAY)
	print("CliRunner: done in %.1f s, now at %s" % [(Time.get_ticks_msec() - start) / 1000.0, SimClock.world.datetime_string()])
	_quit(0 if _flush_and_close() else 1)


func _dump_totals(db_path: String) -> void:
	var db := SimDB.new()
	if not db.open(db_path):
		_quit(1)
		return
	db.exec("CREATE TABLE IF NOT EXISTS player_inventory (player_id INTEGER NOT NULL, item_id INTEGER NOT NULL, quantity INTEGER NOT NULL, PRIMARY KEY (player_id, item_id))")
	db.exec("CREATE TABLE IF NOT EXISTS consumption_log (id INTEGER PRIMARY KEY, tick INTEGER NOT NULL, owner TEXT NOT NULL, item_id INTEGER NOT NULL, quantity INTEGER NOT NULL, reason TEXT NOT NULL)")
	# The evolved conservation identity (M6): every item is held, consumed,
	# or spoiled, and the only creations are ledgered inflows (tap fills,
	# conversion yields). `totals` = held + outflows - inflows, which must
	# equal worldgen and never move again.
	var totals := {}
	var held := {}
	var outflows := {}
	var inflows := {}
	for row in db.rows("SELECT i.name AS name, SUM(q.quantity) AS total FROM (" +
			"SELECT item_id, quantity FROM container_items UNION ALL " +
			"SELECT item_id, quantity FROM group_inventory UNION ALL " +
			"SELECT item_id, quantity FROM player_inventory) q " +
			"JOIN item_catalog i ON i.id = q.item_id GROUP BY i.name ORDER BY i.name"):
		held[row.name] = int(row.total)
		totals[row.name] = int(row.total)
	for row in db.rows("SELECT i.name AS name, c.reason AS reason, SUM(c.quantity) AS total FROM consumption_log c " +
			"JOIN item_catalog i ON i.id = c.item_id GROUP BY i.name, c.reason ORDER BY i.name"):
		var reason := str(row.reason)
		if reason == "tap_fill" or reason.ends_with("_yield"):
			inflows[row.name] = int(inflows.get(row.name, 0)) + int(row.total)
			totals[row.name] = int(totals.get(row.name, 0)) - int(row.total)
		else:
			outflows[row.name] = int(outflows.get(row.name, 0)) + int(row.total)
			totals[row.name] = int(totals.get(row.name, 0)) + int(row.total)
	db.close()
	print(JSON.stringify({ "totals": totals, "held": held, "consumed": outflows, "inflows": inflows }))
	_quit(0)


func _dump_hash(db_path: String) -> void:
	var db := SimDB.new()
	if not db.open(db_path):
		_quit(1)
		return
	db.exec("CREATE TABLE IF NOT EXISTS player_inventory (player_id INTEGER NOT NULL, item_id INTEGER NOT NULL, quantity INTEGER NOT NULL, PRIMARY KEY (player_id, item_id))")
	db.exec("CREATE TABLE IF NOT EXISTS door_states (building_id INTEGER NOT NULL, door_index INTEGER NOT NULL, open INTEGER NOT NULL, PRIMARY KEY (building_id, door_index))")
	db.exec("CREATE TABLE IF NOT EXISTS player_conditions (id INTEGER PRIMARY KEY, player_id INTEGER NOT NULL, location TEXT NOT NULL, condition TEXT NOT NULL, severity INTEGER NOT NULL DEFAULT 1, tick_applied INTEGER NOT NULL, treated INTEGER NOT NULL DEFAULT 0)")
	db.exec("CREATE TABLE IF NOT EXISTS infection_state (player_id INTEGER PRIMARY KEY, established INTEGER NOT NULL, stage INTEGER NOT NULL DEFAULT 0, bite_tick INTEGER NOT NULL, bite_location TEXT NOT NULL, stage_tick INTEGER NOT NULL)")
	db.exec("CREATE TABLE IF NOT EXISTS consumption_log (id INTEGER PRIMARY KEY, tick INTEGER NOT NULL, owner TEXT NOT NULL, item_id INTEGER NOT NULL, quantity INTEGER NOT NULL, reason TEXT NOT NULL)")
	db.exec("CREATE TABLE IF NOT EXISTS player_needs (player_id INTEGER PRIMARY KEY, hunger REAL NOT NULL DEFAULT 0, thirst REAL NOT NULL DEFAULT 0, sleep REAL NOT NULL DEFAULT 0, warmth REAL NOT NULL DEFAULT 1, morale REAL NOT NULL DEFAULT 0.7, last_meals TEXT NOT NULL DEFAULT '')")
	db.exec("CREATE TABLE IF NOT EXISTS director_state (id INTEGER PRIMARY KEY CHECK (id = 1), state TEXT NOT NULL)")
	var table_order := {
		"world_state": "id", "regions": "id", "buildings": "id", "containers": "id",
		"item_catalog": "id", "container_items": "container_id, item_id",
		"npc_groups": "id", "group_inventory": "group_id, item_id",
		"noise_events": "id", "hordes": "id", "event_log": "id",
		"player_inventory": "player_id, item_id",
		"door_states": "building_id, door_index",
		"player_conditions": "id", "infection_state": "player_id",
		"consumption_log": "id", "player_needs": "player_id",
		"director_state": "id",
	}
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	for table in table_order:
		for row in db.rows("SELECT * FROM %s ORDER BY %s" % [table, table_order[table]]):
			var keys: Array = row.keys()
			keys.sort()
			var line: String = table
			for key in keys:
				var value = row[key]
				line += "|%s=%s" % [key, ("%.6f" % value) if value is float else str(value)]
			ctx.update((line + "\n").to_utf8_buffer())
	var tick = db.scalar("SELECT current_tick FROM world_state")
	db.close()
	print(JSON.stringify({ "tick": tick, "hash": ctx.finish().hex_encode() }))
	_quit(0)


func _run_sql(db_path: String, query: String) -> void:
	var db := SimDB.new()
	if not db.open(db_path):
		_quit(1)
		return
	for row in db.rows(query):
		print(JSON.stringify(row))
	db.close()
	_quit(0)


func _host(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	if Net.host() != OK:
		_quit(1)
		return
	get_tree().change_scene_to_file("res://scenes/debug_map.tscn")
	SimClock.set_speed(SimClock.Speed.NORMAL)
	if _opts.has("screenshot"):
		await _take_screenshot(float(_opts.get("after", "5")), _opts["screenshot"])
	if _opts.has("quit-after"):
		await get_tree().create_timer(float(_opts["quit-after"])).timeout
		print("CliRunner: host shutting down at tick %d" % SimClock.world.current_tick)
		_quit(0 if _flush_and_close() else 1)


func _join(ip: String) -> void:
	# Captured dictionary: GDScript lambdas capture locals by value, but a
	# Dictionary is a reference, so mutations inside the lambdas stick.
	var stats := { "snapshots": 0, "first_tick": -1, "last_tick": -1, "static_buildings": 0 }
	Net.snapshot_applied.connect(func():
		stats.snapshots += 1
		stats.last_tick = Net.world_view.tick
		if stats.first_tick < 0:
			stats.first_tick = Net.world_view.tick)
	Net.join_succeeded.connect(func():
		stats.static_buildings = Net.world_view.buildings.size()
		get_tree().change_scene_to_file("res://scenes/debug_map.tscn"))
	Net.join_failed.connect(func(reason):
		print(JSON.stringify({ "ok": false, "reason": reason }))
		_quit(2))
	Net.join(ip)
	if _opts.has("screenshot"):
		await _take_screenshot(float(_opts.get("after", "5")), _opts["screenshot"])
		await get_tree().create_timer(1.0).timeout
	else:
		await get_tree().create_timer(float(_opts.get("watch", "10"))).timeout
	var ok: bool = stats.static_buildings > 0 and stats.snapshots >= 2 and stats.last_tick > stats.first_tick
	stats.ok = ok
	print(JSON.stringify(stats))
	_quit(0 if ok else 1)


# ------------------------------------------------------- milestone 2 modes

## --assemble=ID[,ID...]: assemble each building twice headless, print plan,
## scenario, geometry hash, container bindings, validation issues. Exit 0 only
## if every assembly validates clean and reassembly is bit-identical.
func _assemble_test(db_path: String, ids_csv: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	SimClock.set_speed(SimClock.Speed.PAUSED)
	var assembler := BuildingAssembler.new()
	var all_ok := true
	for id_text in ids_csv.split(","):
		var building_id := int(id_text)
		var manifest := SimClock.world.assembly_manifest(building_id)
		if manifest.is_empty():
			print(JSON.stringify({ "id": building_id, "error": "no such building" }))
			all_ok = false
			continue
		var first := assembler.assemble(manifest)
		var second := assembler.assemble(manifest)
		var identical: bool = first.report.hash == second.report.hash
		print(JSON.stringify({ "id": building_id, "plan": first.report.plan_id,
			"scenario": first.report.scenario, "modules": first.report.modules.size(),
			"hash": first.report.hash, "identical_reassembly": identical,
			"containers": first.report.containers, "issues": first.report.issues,
			"spawn": [first.report.spawn_point.x, first.report.spawn_point.z] }))
		if not identical or not first.report.issues.is_empty():
			all_ok = false
		first.root.free()
		second.root.free()
	SimClock.world = null  # nothing changed; discard without rewriting the db
	_quit(0 if all_ok else 1)


## --loot-test=BUILDING_ID: exercises the host-side take path directly (the
## same SimWorld API the RPCs call): normal take, second take, an oversized
## take that hits the carry ceiling, and a take when full. Saves the world.
func _loot_test(db_path: String, building_id: int) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	SimClock.set_speed(SimClock.Speed.PAUSED)
	var world := SimClock.world
	if not world.buildings.has(building_id):
		print(JSON.stringify({ "error": "no such building" }))
		_quit(1)
		return
	var container_id := -1
	for cid in world.buildings[building_id].container_ids:
		if not world.containers[cid].items.is_empty():
			container_id = cid
			break
	if container_id == -1:
		print(JSON.stringify({ "error": "building has no stocked container" }))
		_quit(2)
		return
	var before := world.container_contents(container_id)
	var takes := []
	takes.append(world.player_take(1, container_id, int(before[0][0]), 2))
	if before.size() > 1:
		takes.append(world.player_take(1, container_id, int(before[1][0]), 1))
	takes.append(world.player_take(1, container_id, int(before[0][0]), 100000))
	takes.append(world.player_take(1, container_id, int(before[0][0]), 100000))
	print(JSON.stringify({ "building": building_id, "container": container_id, "before": before,
		"takes": takes, "inventory": world.player_inventory_listing(1),
		"carry": world.player_carry_weight(1) }))
	_quit(0 if _flush_and_close() else 1)


## --host-house=BUILDING_ID [--bot] [--quit-after=S] [--screenshot=P --after=S]
func _host_house(db_path: String, building_id: int) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	if building_id <= 0:
		for bid in SimClock.world.buildings:
			var b: Dictionary = SimClock.world.buildings[bid]
			if b.type == "house" and b.container_ids.size() >= 3:
				building_id = bid
				break
	Net.bot_mode = _opts.has("bot")
	if Net.host_house(building_id) != OK:
		_quit(1)
		return
	get_tree().change_scene_to_file("res://scenes/house_test.tscn")
	SimClock.set_speed(SimClock.Speed.NORMAL)
	if _opts.has("inside"):
		# Teleport the host player into the living room (cell 2,2 in every
		# plan) for interior evidence shots.
		await get_tree().create_timer(2.0).timeout
		var player := get_tree().current_scene.get_node_or_null("Players/1")
		if player != null:
			player.position = Vector3(5.0, 0.3, 5.2)
			player.rotation.y = deg_to_rad(float(_opts.get("face", "0")))
	if _opts.has("screenshot"):
		await _take_screenshot(float(_opts.get("after", "6")), _opts["screenshot"])
	if _opts.has("quit-after"):
		var deadline := Time.get_ticks_msec() + int(float(_opts["quit-after"]) * 1000.0)
		while Time.get_ticks_msec() < deadline:
			await get_tree().create_timer(4.0).timeout
			var body := get_tree().current_scene.get_node_or_null("Players/1")
			if body != null:
				print("CliRunner: host body at (%.2f, %.2f, %.2f)" %
					[body.global_position.x, body.global_position.y, body.global_position.z])
		print("CliRunner: house host shutting down at tick %d" % SimClock.world.current_tick)
		_quit(0 if _flush_and_close() else 1)


## --join-house=IP [--screenshot=P --after=S]: join a house session, confirm
## the manifest/assembly, watch the host body move, loot one container, report.
func _join_house(ip: String) -> void:
	var stats := { "manifest": false, "scene": "", "own_player": false,
		"remote_players": 0, "saw_host_move": false, "loot": {} }
	Net.join(ip)
	var waited := 0.0
	while Net.house_manifest.is_empty() and waited < 12.0:
		await get_tree().create_timer(0.4).timeout
		waited += 0.4
	stats.manifest = not Net.house_manifest.is_empty()
	if not stats.manifest:
		print(JSON.stringify(stats))
		_quit(2)
		return
	await get_tree().create_timer(3.0).timeout

	var scene := get_tree().current_scene
	stats.scene = scene.name
	var host_pos_before := Vector3.ZERO
	var players := scene.get_node_or_null("Players")
	if players != null:
		stats.own_player = players.has_node(str(multiplayer.get_unique_id()))
		for child in players.get_children():
			if child.name != str(multiplayer.get_unique_id()):
				stats.remote_players += 1
		if players.has_node("1"):
			host_pos_before = players.get_node("1").global_position
	await get_tree().create_timer(4.0).timeout
	if players != null and players.has_node("1"):
		var host_pos_after: Vector3 = players.get_node("1").global_position
		stats.host_pos = [snappedf(host_pos_before.x, 0.01), snappedf(host_pos_before.z, 0.01),
			snappedf(host_pos_after.x, 0.01), snappedf(host_pos_after.z, 0.01)]
		stats.saw_host_move = host_pos_after.distance_to(host_pos_before) > 0.5

	# Loot through the real client RPC path: open containers until one has
	# stock, then take one item.
	for entry in Net.house_manifest.containers:
		Net.request_open_container(int(entry[0]))
		var opened = await Net.loot_opened
		var contents: Array = opened[2]
		if contents.is_empty():
			continue
		Net.request_take(int(entry[0]), int(contents[0][0]), 1)
		stats.loot = await Net.loot_update
		break

	# Door round-trip: request an absolute door state, confirm the host stores
	# it in the database and broadcasts it back (doors are (building, index)
	# keyed since M3).
	var house_bid := int(Net.house_manifest.building_id)
	Net.request_toggle_door(house_bid, 0, true)
	var toggled = await Net.door_toggled
	stats.door_toggle = { "building": toggled[0], "door": toggled[1], "open": toggled[2] }

	if _opts.has("screenshot"):
		# Face the lawn where the bot host walks its circle.
		var own := players.get_node_or_null(str(multiplayer.get_unique_id())) if players != null else null
		if own != null:
			own.rotation.y = deg_to_rad(float(_opts.get("face", "180")))
		await _take_screenshot(float(_opts.get("after", "1")), _opts["screenshot"])
	print(JSON.stringify(stats))
	var ok: bool = stats.manifest and stats.saw_host_move and stats.loot.get("ok", false)
	_quit(0 if ok else 1)


func _take_screenshot(delay: float, path: String) -> void:
	await get_tree().create_timer(delay).timeout
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	image.save_png(path)
	print("CliRunner: screenshot saved to %s" % path)


## --zombie-audit: headless conservation identity check (embodied == 0 here).
func _zombie_audit(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	SimClock.set_speed(SimClock.Speed.PAUSED)
	var totals := SimClock.world.zombie_totals()
	totals["identity_holds"] = absf(totals.initial - totals.killed - totals.abstract_sum) < 0.01
	print(JSON.stringify(totals))
	SimClock.world = null
	_quit(0 if totals.identity_holds else 1)


# ------------------------------------------------------- milestone 4 modes

func _director() -> ZombieDirector:
	var scene := get_tree().current_scene
	return scene.get_node_or_null("ZombieDirector") if scene != null else null


func _host_town_at(db_path: String, spawn: Vector3) -> bool:
	if not SimClock.load_world(db_path):
		return false
	Net.spawn_hints[1] = spawn
	Net.bot_mode = true
	if Net.host_town() != OK:
		return false
	get_tree().change_scene_to_file("res://scenes/town.tscn")
	SimClock.set_speed(SimClock.Speed.NORMAL)
	return true


func _own_player() -> PlayerController:
	var scene := get_tree().current_scene
	return scene.get_node_or_null("Players/1") if scene != null else null


## --z-stealth: crouch-creep between two houses through embodied zombies;
## acceptance = zero chases (investigates allowed).
func _z_stealth(db_path: String) -> void:
	var spawn := _residential_point(db_path)
	if spawn == Vector3.INF or not await _boot_town(db_path, spawn):
		_quit(1)
		return
	await get_tree().create_timer(6.0).timeout   # let embodiment settle
	var player := _own_player()
	player.bot_crouch = true
	player.bot_avoid_zombies = true
	player.bot_waypoints = [spawn + Vector3(44, 0, 0), spawn + Vector3(44, 0, 44), spawn + Vector3(0, 0, 44)]
	var deadline := Time.get_ticks_msec() + 130000
	while Time.get_ticks_msec() < deadline and not player.bot_waypoints.is_empty():
		await get_tree().create_timer(2.0).timeout
	var d := _director()
	var states := _state_histogram()
	var result := { "chases": d.stats.chases, "embodied": d.stats.embodied,
		"states": states, "walked_all": player.bot_waypoints.is_empty(),
		"audit": d.audit() }
	print("ZSTEALTH " + JSON.stringify(result))
	SimClock.close_world()
	_quit(0 if d.stats.chases == 0 and result.audit.identity_holds else 1)


## --z-noise: sprint loops and door slams in a dense district; acceptance =
## chases started, shriek escalation, player noise rows in the sim event log.
func _z_noise(db_path: String) -> void:
	var spawn := _residential_point(db_path)
	if spawn == Vector3.INF or not await _boot_town(db_path, spawn):
		_quit(1)
		return
	await get_tree().create_timer(6.0).timeout
	var player := _own_player()
	player.bot_speed = 6.0
	player.bot_waypoints = [spawn + Vector3(30, 0, 0), spawn, spawn + Vector3(0, 0, 30), spawn,
		spawn + Vector3(30, 0, 0), spawn, spawn + Vector3(0, 0, 30), spawn]
	# Slam doors of every assembled building nearby while sprinting.
	for round in 6:
		await get_tree().create_timer(4.0).timeout
		var streamer := _streamer()
		for bid in streamer.records:
			var rec: Dictionary = streamer.records[bid]
			if rec.state == StreamingManager.STATE_FULL and rec.doors.has(0) \
					and rec.pos.distance_to(Vector2(player.global_position.x, player.global_position.z)) < 50.0:
				Net.request_toggle_door(bid, 0, round % 2 == 0)
	var d := _director()
	var world := SimClock.world
	var player_noise_rows := 0
	for entry in world.pending_log:
		if entry.event_type == "noise" and entry.message.contains("survivor"):
			player_noise_rows += 1
	var result := { "chases": d.stats.chases, "embodied": d.stats.embodied,
		"states": _state_histogram(), "player_noise_rows": player_noise_rows,
		"chase_targets": d.chase_targets, "audit": d.audit() }
	print("ZNOISE " + JSON.stringify(result))
	SimClock.close_world()
	_quit(0 if d.stats.chases > 0 and player_noise_rows > 0 and result.audit.identity_holds else 1)


## --z-combat: loot a crowbar (real container), kill zombies with wind-up
## swings, audit the conservation identity at every step including a full
## dissolve/re-embody cycle.
func _z_combat(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	# Find a crowbar in the world (garages roll them at 20%).
	var world := SimClock.world
	var crowbar_id := -1
	var crowbar_container := -1
	var crowbar_building := -1
	for item_id in world.items:
		if world.items[item_id].name == "crowbar":
			crowbar_id = item_id
	for container_id in world.containers:
		if world.containers[container_id].items.get(crowbar_id, 0) > 0:
			crowbar_container = container_id
			crowbar_building = world.containers[container_id].building_id
			break
	if crowbar_container == -1:
		print(JSON.stringify({ "error": "no crowbar in this world" }))
		_quit(2)
		return
	var b: Dictionary = world.buildings[crowbar_building]
	SimClock.world = null   # _boot_town reloads cleanly
	if not await _boot_town(db_path, Vector3(b.x + 10, 0.3, b.y + 10)):
		_quit(1)
		return
	world = SimClock.world
	await get_tree().create_timer(6.0).timeout

	var audits := []
	var d := _director()
	audits.append(d.audit())

	# Acquire the weapon as loot through the host-validated path.
	var take := world.player_take(1, crowbar_container, crowbar_id, 1)
	Net.push_weapon_state(1, true, false)
	var got_crowbar: bool = take.ok

	# Hunt: teleport at zombies and swing until three kills.
	var kills_before: int = world.zombies_killed
	var deadline := Time.get_ticks_msec() + 90000
	while world.zombies_killed - kills_before < 3 and Time.get_ticks_msec() < deadline:
		var player := _own_player()
		var nearest := _nearest_zombie(player.global_position)
		if nearest == null:
			await get_tree().create_timer(1.0).timeout
			continue
		if player.global_position.distance_to(nearest.global_position) > 1.5:
			player.global_position = nearest.global_position \
				+ (player.global_position - nearest.global_position).normalized() * 1.4
		var to_zombie: Vector3 = nearest.global_position - player.global_position
		player.rotation.y = atan2(-to_zombie.x, -to_zombie.z)
		d.do_attack(1)
		await get_tree().create_timer(0.65).timeout
	audits.append(d.audit())
	var kills: int = world.zombies_killed - kills_before

	# Dissolution cycle: leave, let bodies fold back, return, re-audit.
	_own_player().global_position += Vector3(250, 0, 250)
	await get_tree().create_timer(4.0).timeout
	audits.append(d.audit())
	var embodied_after_leave: int = d.stats.embodied
	_own_player().global_position -= Vector3(250, 0, 250)
	await get_tree().create_timer(6.0).timeout
	audits.append(d.audit())

	var all_hold := true
	for audit in audits:
		if not audit.identity_holds:
			all_hold = false
	var kill_rows := 0
	for entry in world.pending_log:
		if entry.event_type == "kill":
			kill_rows += 1
	var result := { "got_crowbar": got_crowbar, "kills": kills, "kill_rows": kill_rows,
		"embodied_after_leave": embodied_after_leave, "audits": audits, "all_identities_hold": all_hold }
	print("ZCOMBAT " + JSON.stringify(result))
	SimClock.close_world()
	_quit(0 if got_crowbar and kills >= 3 and kill_rows >= kills and all_hold else 1)


## --z-grab: get grabbed and break free; get piled and go down; timeout
## respawns with inventory intact (placeholder death rules).
func _z_grab(db_path: String) -> void:
	var spawn := _residential_point(db_path)
	print("ZGRAB: spawn at (%.0f, %.0f)" % [spawn.x, spawn.z])
	if spawn == Vector3.INF or not await _boot_town(db_path, spawn):
		_quit(1)
		return
	print("ZGRAB: town booted")
	await get_tree().create_timer(6.0).timeout
	var d := _director()
	var player := _own_player()
	print("ZGRAB: settled, embodied=%d" % d.stats.embodied)
	var result := { "grabbed": false, "freed": false, "downed": false, "respawned": false }

	# One zombie latches; struggle free. Since M5 a grab is an attack-roll
	# outcome (organically covered by --z-attack's outcome histogram); here
	# the latch is applied directly so the struggle mechanics get a
	# deterministic exercise.
	var zombie := _nearest_zombie(player.global_position)
	if zombie != null:
		zombie.global_position = player.global_position + Vector3(0.8, 0, 0)
		if d.try_grab(zombie, 1):
			zombie.state = "grabbing"
		await get_tree().create_timer(0.5).timeout
		result.grabbed = d._grabs.has(1)
		for i in 12:
			d.on_struggle(1)
			await get_tree().create_timer(0.05).timeout
		result.freed = not d._grabs.has(1)

	# Pile-on: latch three and don't struggle. Downed now comes from trauma
	# (M5) — the pile's attack volume gets there in seconds, not from a
	# latch count. Then shorten the timeout and verify respawn.
	var latched := 0
	for candidate in get_tree().current_scene.get_node("Zombies").get_children():
		if candidate.state != "dead" and not candidate.is_queued_for_deletion() and latched < 3:
			candidate.global_position = player.global_position + Vector3(0.7 * (latched + 1) - 1.4, 0, 0.6)
			if d.try_grab(candidate, 1):
				candidate.state = "grabbing"
				latched += 1
	result["latched"] = latched
	var pile_deadline := Time.get_ticks_msec() + 30000
	while not d.is_downed(1) and Time.get_ticks_msec() < pile_deadline:
		await get_tree().create_timer(0.5).timeout
	result.downed = d.is_downed(1)
	result["trauma_at_down"] = snappedf(d.trauma_of(1), 0.1)
	result["pile_wounds"] = SimClock.world.conditions_for(1).size()
	if result.downed:
		d._downed[1].timer = 2.0
		await get_tree().create_timer(3.5).timeout
		result.respawned = not d.is_downed(1)
	result["audit"] = d.audit()
	print("ZGRAB " + JSON.stringify(result))
	SimClock.close_world()
	_quit(0 if result.grabbed and result.freed and result.downed and result.respawned else 1)


## --z-horde: park on a horde, verify cap + feed-in + frame budget at 60+.
func _z_horde(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	var best_id := -1
	var best_size := 0.0
	for horde_id in SimClock.world.hordes:
		if SimClock.world.hordes[horde_id].size > best_size:
			best_size = SimClock.world.hordes[horde_id].size
			best_id = horde_id
	if best_id == -1:
		print(JSON.stringify({ "error": "no hordes in this world; fast-forward first" }))
		_quit(2)
		return
	var horde: Dictionary = SimClock.world.hordes[best_id]
	var at := Vector3(horde.x + 20, 0.3, horde.y + 20)
	SimClock.world = null
	if not await _boot_town(db_path, at):
		_quit(1)
		return
	var d := _director()
	await get_tree().create_timer(12.0).timeout
	var samples := []
	var kills := 0
	for i in 10:
		await get_tree().create_timer(2.0).timeout
		samples.append(d.stats.embodied)
		# Kill a couple mid-run so the feed-in has slots to fill.
		if i == 4 or i == 6:
			var player := _own_player()
			var nearest := _nearest_zombie(player.global_position)
			if nearest != null:
				nearest.apply_hit(Vector3.FORWARD)
				nearest.apply_hit(Vector3.FORWARD)
				if nearest.apply_hit(Vector3.FORWARD):
					d._on_zombie_killed(nearest, 1)
					kills += 1
	var s := _streamer()
	var result := { "horde_id": best_id, "horde_size_initial": best_size,
		"embodied_samples": samples, "max_embodied": d.stats.max_embodied,
		"cap": 70, "kills_during": kills,
		"ai_per_frame": d.stats.ai_per_frame, "perception_per_frame": d.stats.perception_per_frame,
		"worst_frame_ms": s.stats.worst_frame_ms, "asm_worst_ms": s.stats.asm_worst_ms,
		"audit": d.audit() }
	print("ZHORDE " + JSON.stringify(result))
	SimClock.close_world()
	var ok: bool = result.max_embodied >= 55 and result.max_embodied <= 70 and result.audit.identity_holds
	_quit(0 if ok else 1)


## --z-telegraph: an interior zombie must be heard through the door before it
## can possibly be seen.
func _z_telegraph(db_path: String) -> void:
	var spawn := _residential_point(db_path)
	if spawn == Vector3.INF or not await _boot_town(db_path, spawn):
		_quit(1)
		return
	await get_tree().create_timer(5.0).timeout
	var streamer := _streamer()
	var player := _own_player()
	var target_bid := -1
	for bid in streamer.records:
		var rec: Dictionary = streamer.records[bid]
		if rec.state == StreamingManager.STATE_FULL \
				and rec.pos.distance_to(Vector2(player.global_position.x, player.global_position.z)) < 40.0:
			target_bid = bid
			break
	var d := _director()
	if target_bid == -1 or not d.debug_spawn_interior(target_bid):
		print(JSON.stringify({ "error": "no assembled building for interior spawn" }))
		_quit(2)
		return
	var heard := { "count": 0 }
	Net.heard.connect(func(pings: Array):
		for ping in pings:
			if str(ping[2]).begins_with("zombie"):
				heard.count += 1)
	# Creep to just outside the wall NEAREST the zombie and wait, listening.
	# (Idle groans carry 8-12 m; standing at the front door while the zombie
	# wanders the back rooms is a hearing test of the wrong wall.)
	var rec: Dictionary = streamer.records[target_bid]
	var size: Array = rec.plan_result.report.size
	var interior := _nearest_zombie(Vector3(rec.pos.x, 0, rec.pos.y))
	var z_pos := interior.global_position if interior != null else Vector3(rec.pos.x, 0, rec.pos.y)
	var half := Vector2(float(size[0]), float(size[1]))
	var listen := Vector3(z_pos.x, 0.3, z_pos.z)
	# Push out past the closest boundary on the dominant axis.
	var dx: float = minf(absf(z_pos.x - (rec.pos.x - half.x)), absf(rec.pos.x + half.x - z_pos.x))
	var dz: float = minf(absf(z_pos.z - (rec.pos.y - half.y)), absf(rec.pos.y + half.y - z_pos.z))
	if dx < dz:
		listen.x = rec.pos.x + (half.x + 2.5) * signf(z_pos.x - rec.pos.x + 0.01)
		listen.x = clampf(listen.x, rec.pos.x - half.x - 2.5, rec.pos.x + half.x + 2.5)
	else:
		listen.z = rec.pos.y + (half.y + 2.5) * signf(z_pos.z - rec.pos.y + 0.01)
	player.bot_crouch = true
	player.bot_waypoints = [listen]
	await get_tree().create_timer(40.0).timeout
	var result := { "building": target_bid, "heard_zombie_pings": heard.count,
		"zombie_states": _state_histogram(), "audit": d.audit() }
	print("ZTELEGRAPH " + JSON.stringify(result))
	SimClock.close_world()
	_quit(0 if heard.count > 0 and result.audit.identity_holds else 1)


func _boot_town(db_path: String, spawn: Vector3) -> bool:
	if not _host_town_at(db_path, spawn):
		return false
	await get_tree().create_timer(2.0).timeout
	return _own_player() != null


## The residential district farthest from any horde — tests that need calm
## streets (stealth, grab choreography) start here; the horde test goes the
## other way on purpose.
func _residential_point(db_path: String) -> Vector3:
	var db := SimDB.new()
	if not db.open(db_path):
		return Vector3.INF
	var regions := db.rows("SELECT center_x, center_y FROM regions WHERE kind='residential'")
	var hordes := db.rows("SELECT x, y FROM hordes")
	db.close()
	if regions.is_empty():
		return Vector3.INF
	var best: Dictionary = regions[0]
	var best_dist := -1.0
	for region in regions:
		var nearest := 1e18
		for horde in hordes:
			nearest = minf(nearest, Vector2(region.center_x - horde.x, region.center_y - horde.y).length())
		if nearest > best_dist:
			best_dist = nearest
			best = region
	return Vector3(float(best.center_x) + 8.0, 0.3, float(best.center_y) + 8.0)


func _nearest_zombie(pos: Vector3) -> Zombie:
	var zombies := get_tree().current_scene.get_node_or_null("Zombies")
	if zombies == null:
		return null
	var best: Zombie = null
	var best_dist := 1e9
	for zombie in zombies.get_children():
		if zombie.state == "dead" or zombie.is_queued_for_deletion():
			continue
		var dist: float = pos.distance_to(zombie.global_position)
		if dist < best_dist:
			best_dist = dist
			best = zombie
	return best


func _state_histogram() -> Dictionary:
	var histogram := {}
	var zombies := get_tree().current_scene.get_node_or_null("Zombies")
	if zombies == null:
		return histogram
	for zombie in zombies.get_children():
		histogram[zombie.state] = int(histogram.get(zombie.state, 0)) + 1
	return histogram


# ------------------------------------------- milestone 5 modes (pure sim)
# The body layer is pure SimWorld state, so these run headless with no scene:
# wounds, treatment, the consumption ledger, wound infection across
# fast-forwarded days, the strain chain's establishment/stage variance,
# amputation odds, and the fever-ambiguity presentation check.

## Pulls `qty` of a named item from the world's containers into a player
## inventory through the ordinary transfer path (conservation-safe).
func _acquire(world: SimWorld, player_id: int, item_name: String, qty: int) -> int:
	var item_id := world.item_id_by_name(item_name)
	if item_id == -1:
		return 0
	var moved := 0
	var inv := world.player_inventory(player_id)
	for container_id in world.containers:
		if moved >= qty:
			break
		moved += world.transfer_item(world.containers[container_id].items, inv, item_id, qty - moved)
	return moved


func _conditions_summary(world: SimWorld, player_id: int) -> Array:
	var out := []
	for row in world.conditions_for(player_id):
		out.append("%s/%s sev%d%s" % [row.location, row.condition, row.severity,
			"*" if row.treated else ""])
	return out


## --body-treat-test: bleed, bandage, verify the state transition, the ledger
## rows, and the evolved conservation identity (held + consumed == before).
func _body_treat_test(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	SimClock.set_speed(SimClock.Speed.PAUSED)
	var world := SimClock.world
	var before_total := _world_item_total(world)

	var got_bandages := _acquire(world, 1, "bandages", 2)
	var got_pk := _acquire(world, 1, "painkillers", 1)
	BodySystem.apply_wound(world, 1, "left_leg", "laceration", 1.0)
	var bleeding_before := not BodySystem.find_condition(world, 1, "left_leg", "bleeding").is_empty()
	var treat_result := BodySystem.treat(world, 1, 1, "bandages")
	var bleeding_after := not BodySystem.find_condition(world, 1, "left_leg", "bleeding").is_empty()
	var pk_result := BodySystem.treat(world, 1, 1, "painkillers")

	var after_total := _world_item_total(world)
	var consumed := 0
	for entry in world.pending_consumption:
		consumed += int(entry.quantity)
	var identity: bool = before_total == after_total + consumed
	var fx := BodySystem.effects(world, 1)
	var result := { "got_bandages": got_bandages, "got_painkillers": got_pk,
		"bleeding_before": bleeding_before, "treat_ok": treat_result.get("ok", false),
		"bleeding_after": bleeding_after, "painkiller_ok": pk_result.get("ok", false),
		"painkiller_buff": pk_result.get("buff", ""),
		"ledger_rows": world.pending_consumption.size(), "consumed": consumed,
		"identity_holds": identity, "leg_effects": [fx.speed_mult, fx.sprint_ok],
		"conditions": _conditions_summary(world, 1),
		"examine": BodySystem.examine_text(world, 1) }
	print("BODYTREAT " + JSON.stringify(result))
	var ok: bool = got_bandages >= 1 and bleeding_before and treat_result.ok \
		and not bleeding_after and identity and world.pending_consumption.size() == 2 \
		and pk_result.get("buff", "") == "painkiller"
	_quit(0 if _flush_and_close() and ok else 1)


func _world_item_total(world: SimWorld) -> int:
	var total := 0
	for container_id in world.containers:
		for item_id in world.containers[container_id].items:
			total += world.containers[container_id].items[item_id]
	for group_id in world.groups:
		for item_id in world.groups[group_id].inventory:
			total += world.groups[group_id].inventory[item_id]
	for player_id in world.player_inventories:
		for item_id in world.player_inventories[player_id]:
			total += world.player_inventories[player_id][item_id]
	return total


## --wound-infection-test: an untreated laceration rolls hidden daily checks
## into mundane infection and fever; antibiotics cure it and the fever breaks.
func _wound_infection_test(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	SimClock.set_speed(SimClock.Speed.PAUSED)
	var world := SimClock.world
	var result := { "infected_day": -1, "fever_peak": 0, "cured": false, "fever_broke": false }

	BodySystem.add_condition(world, 1, "right_arm", "laceration", 2)
	for day in 15:
		SimClock.run_ticks_blocking(SimWorld.TICKS_PER_DAY)
		# Keep the wound open so the roll happens every day (heal rolls might
		# otherwise close it first — this test is about the infection path).
		if BodySystem.find_condition(world, 1, "right_arm", "laceration").is_empty() \
				and BodySystem.find_condition(world, 1, "right_arm", "wound_infection").is_empty():
			BodySystem.add_condition(world, 1, "right_arm", "laceration", 2)
		if not BodySystem.find_condition(world, 1, "right_arm", "wound_infection").is_empty():
			result.infected_day = day + 1
			break
	if result.infected_day == -1:
		print("WOUNDINFECT " + JSON.stringify(result))
		_quit(1)
		return
	# Let it deepen two days, watch the fever climb.
	SimClock.run_ticks_blocking(SimWorld.TICKS_PER_DAY * 2)
	var fever := BodySystem.find_condition(world, 1, "body", "fever")
	result.fever_peak = int(fever.get("severity", 0))
	# Late treatment: antibiotics for the infection AND dress the wound —
	# an open untreated laceration will simply re-infect while the fever
	# breaks (the simulation is right; the first version of this test
	# treated the disease and left the cause).
	var got := _acquire(world, 1, "antibiotics", 1)
	_acquire(world, 1, "disinfectant", 1)
	var treat_result := BodySystem.treat(world, 1, 1, "antibiotics")
	BodySystem.treat(world, 1, 1, "disinfectant")
	result.cured = got >= 1 and treat_result.get("ok", false) \
		and BodySystem.find_condition(world, 1, "right_arm", "wound_infection").is_empty()
	SimClock.run_ticks_blocking(SimWorld.TICKS_PER_DAY * 4)
	result.fever_broke = BodySystem.find_condition(world, 1, "body", "fever").is_empty()
	result["conditions"] = _conditions_summary(world, 1)
	print("WOUNDINFECT " + JSON.stringify(result))
	var ok: bool = result.infected_day > 0 and result.fever_peak >= 1 \
		and result.cured and result.fever_broke
	_quit(0 if _flush_and_close() and ok else 1)


## --bite-chain-test [--seeds=N]: force established bites under different rng
## states; verify the stage schedule surfaces with variance and terminal
## collapse fires. Also reports establishment-roll statistics.
func _bite_chain_test(db_path: String, seeds: int) -> void:
	var runs := []
	var establish_hits := 0
	var establish_rolls := 200
	for s in seeds:
		if not SimClock.load_world(db_path):
			_quit(1)
			return
		SimClock.set_speed(SimClock.Speed.PAUSED)
		var world := SimClock.world
		world.rng.seed = hash("chain:%d" % s)
		BodySystem.on_bite(world, 1, "left_arm", true)
		var stage_days := {}
		var start_tick := world.current_tick
		for day in 20:
			SimClock.run_ticks_blocking(SimWorld.TICKS_PER_DAY)
			var stage := int(world.infection_states[1].stage)
			if not stage_days.has(stage) and stage > 0:
				stage_days[stage] = float(world.current_tick - start_tick) / SimWorld.TICKS_PER_DAY
			if stage >= 4:
				break
		var fx := BodySystem.effects(world, 1)
		runs.append({ "seed": s, "stages": stage_days,
			"terminal": int(world.infection_states[1].stage) >= 4, "fever_at_end": fx.fever })
		SimClock.world = null   # discard — every run starts from the same db
	# Establishment odds sampled on a caller-side rng, as the director rolls it.
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("establish")
	var params = JSON.parse_string(FileAccess.get_file_as_string("res://data/worldgen_params.json"))
	for i in establish_rolls:
		if rng.randf() < float(params.tuning.strain_establish_chance):
			establish_hits += 1
	var terminal_days := []
	for run in runs:
		if run.terminal and run.stages.has(4):
			terminal_days.append(run.stages[4])
	var all_terminal := runs.all(func(run): return run.terminal)
	var variance_ok: bool = terminal_days.size() >= 2 and terminal_days.min() != terminal_days.max()
	print("BITECHAIN " + JSON.stringify({ "runs": runs,
		"establish_rate": float(establish_hits) / establish_rolls,
		"terminal_days": terminal_days, "all_terminal": all_terminal, "variance": variance_ok }))
	_quit(0 if all_terminal and variance_ok else 1)


## --bite-fail-test: a bite whose establishment roll failed produces symptoms
## of nothing beyond the wound (the wound is disinfected so mundane infection
## can't muddy the check).
func _bite_fail_test(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	SimClock.set_speed(SimClock.Speed.PAUSED)
	var world := SimClock.world
	BodySystem.on_bite(world, 1, "right_leg", false)
	_acquire(world, 1, "disinfectant", 1)
	_acquire(world, 1, "bandages", 1)
	BodySystem.treat(world, 1, 1, "bandages")
	BodySystem.treat(world, 1, 1, "disinfectant")
	SimClock.run_ticks_blocking(SimWorld.TICKS_PER_DAY * 10)
	var infection: Dictionary = world.infection_states.get(1, {})
	var fx := BodySystem.effects(world, 1)
	var result := { "established": infection.get("established", true),
		"stage": infection.get("stage", -1), "fever": fx.fever,
		"conditions": _conditions_summary(world, 1) }
	print("BITEFAIL " + JSON.stringify(result))
	var ok: bool = result.established == false and int(result.stage) == 0 and fx.fever == 0
	SimClock.world = null
	_quit(0 if ok else 1)


## --amputate-test [--seeds=N]: the mercy mechanic. Verify the prevention
## chance operates across seeds and the permanent limb condition applies.
func _amputate_test(db_path: String, seeds: int) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	SimClock.set_speed(SimClock.Speed.PAUSED)
	var world := SimClock.world
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("amputate")
	var severed := 0
	var window_rejects := 0
	var prevent_chance := float(world.p("amputation_prevent_chance"))
	for s in seeds:
		var player_id := 100 + s   # a fresh victim per seed, same world
		BodySystem.on_bite(world, player_id, "left_arm", true)
		var result := BodySystem.amputate(world, player_id, "left_arm",
			rng.randf() < prevent_chance)
		if result.ok and result.chain_severed:
			severed += 1
		var has_amputation := not BodySystem.find_condition(world, player_id, "left_arm", "amputation").is_empty()
		var bite_gone := BodySystem.find_condition(world, player_id, "left_arm", "bite").is_empty()
		if not (result.ok and has_amputation and bite_gone):
			print("AMPUTATE " + JSON.stringify({ "error": "structural failure at seed %d" % s, "result": result }))
			_quit(1)
			return
	# Too-late amputation must be refused.
	BodySystem.on_bite(world, 999, "right_leg", true)
	world.current_tick += int(world.p("amputation_window_ticks")) + 1
	var late := BodySystem.amputate(world, 999, "right_leg", true)
	if not late.ok:
		window_rejects = 1
	var rate := float(severed) / seeds
	var result := { "seeds": seeds, "severed": severed, "rate": rate,
		"expected": prevent_chance, "late_rejected": window_rejects == 1 }
	print("AMPUTATE " + JSON.stringify(result))
	SimClock.world = null
	var ok: bool = absf(rate - prevent_chance) < 0.2 and severed > 0 and severed < seeds \
		and window_rejects == 1
	_quit(0 if ok else 1)


## --fever-ambiguity: a wound-infected player and a strain-infected player
## must present identically at stage one/two through every channel another
## player (or their own client) can observe.
func _fever_ambiguity(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	SimClock.set_speed(SimClock.Speed.PAUSED)
	var world := SimClock.world
	# Player 2: mundane wound infection, fever severity 1.
	BodySystem.add_condition(world, 2, "left_arm", "laceration", 1)
	BodySystem.add_condition(world, 2, "left_arm", "wound_infection", 1)
	BodySystem.add_condition(world, 2, "body", "fever", 1)
	# Player 3: established strain at stage 1, same visible wound.
	BodySystem.add_condition(world, 3, "left_arm", "laceration", 1)
	world.infection_states[3] = { "player_id": 3, "established": true, "stage": 1,
		"bite_tick": 0, "bite_location": "left_arm", "stage_tick": 0 }
	var fx2 := BodySystem.effects(world, 2)
	var fx3 := BodySystem.effects(world, 3)
	var ap2 := BodySystem.appearance(world, 2)
	var ap3 := BodySystem.appearance(world, 3)
	var ex2 := BodySystem.examine_text(world, 2)
	var ex3 := BodySystem.examine_text(world, 3)
	# Stage two of each: mundane fever deepens / strain advances.
	BodySystem.find_condition(world, 2, "body", "fever").severity = 2
	world.infection_states[3].stage = 2
	var ap2b := BodySystem.appearance(world, 2)
	var ap3b := BodySystem.appearance(world, 3)
	var stage1_match: bool = fx2.hash() == fx3.hash() and ap2.hash() == ap3.hash() and ex2 == ex3
	var stage2_match: bool = ap2b.hash() == ap3b.hash()
	print("FEVERAMBIGUITY " + JSON.stringify({ "stage1_match": stage1_match,
		"stage2_match": stage2_match, "effects": fx2, "appearance": ap2, "examine": ex2 }))
	SimClock.world = null
	_quit(0 if stage1_match and stage2_match else 1)


# -------------------------------------------- milestone 5 modes (in-scene)

func _nav() -> NavService:
	var scene := get_tree().current_scene
	return scene.get_node_or_null("Nav") if scene != null else null


## --z-pursuit: the indoor pursuit acceptance. For three houses with three
## DIFFERENT floor plans: put the player inside, let one interior zombie
## acquire a chase, teleport the player out of sight (a spot with no straight
## line to the old position), and verify the zombie navigates the rooms to
## the last seen position and searches — sampling for wall clips throughout.
func _z_pursuit(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	# Pick three houses with distinct plans, all near one another (same
	# district keeps the walk short); plan() is pure data, cheap to probe.
	var world := SimClock.world
	var assembler := BuildingAssembler.new()
	var by_plan := {}
	for bid in world.buildings:
		var b: Dictionary = world.buildings[bid]
		if b.type != "house":
			continue
		var plan_result := assembler.plan(world.assembly_manifest(bid))
		if plan_result.has("unsupported"):
			continue
		var plan_id: String = plan_result.report.plan_id
		if not by_plan.has(plan_id):
			by_plan[plan_id] = bid
		if by_plan.size() >= 3:
			break
	if by_plan.size() < 3:
		print(JSON.stringify({ "error": "fewer than 3 distinct house plans in this world" }))
		_quit(2)
		return
	var first_b: Dictionary = world.buildings[by_plan[by_plan.keys()[0]]]
	SimClock.world = null
	if not await _boot_town(db_path, Vector3(first_b.x + 16, 0.3, first_b.y + 16)):
		_quit(1)
		return
	world = SimClock.world
	var d := _director()
	# Choreography wants exactly one zombie: freeze ambient embodiment and
	# fold everything the boot window already embodied back into the counts.
	d._tuning = d._tuning.duplicate()
	d._tuning["embody_ambient_per_player"] = 0
	d._tuning["embody_cap_horde"] = 0
	_cull_embodied()

	var runs := []
	var all_ok := true
	for plan_id in by_plan:
		var bid: int = by_plan[plan_id]
		var result := await _pursuit_one(bid, plan_id)
		if not result.get("chase_acquired", true):
			# Acquisition (M4 perception) can flake on placement; the thing
			# under test is navigation — one fresh placement retry.
			result = await _pursuit_one(bid, plan_id)
			result["retried"] = true
		runs.append(result)
		if not result.get("ok", false):
			all_ok = false
	await get_tree().create_timer(0.3).timeout   # let queued despawns leave the tree
	var nav := _nav()
	var final_audit := d.audit()
	print("ZPURSUIT " + JSON.stringify({ "runs": runs, "all_ok": all_ok,
		"nav_stats": nav.stats, "audit": final_audit }))
	SimClock.close_world()
	_quit(0 if all_ok and final_audit.identity_holds else 1)


func _pursuit_one(bid: int, plan_id: String) -> Dictionary:
	var world := SimClock.world
	var d := _director()
	var nav := _nav()
	var player := _own_player()
	var b: Dictionary = world.buildings[bid]
	var result := { "building": bid, "plan": plan_id, "ok": false }

	# Stand outside it so it fully assembles, then step inside.
	player.global_position = Vector3(b.x + 16, 0.3, b.y + 16)
	if not await _wait_full(bid, 40.0):
		result["error"] = "assembly timeout"
		return result
	# Open every door: pursuit is about geometry, not handles.
	var rec: Dictionary = _streamer().records[bid]
	for door_index in rec.doors:
		Net.request_toggle_door(bid, door_index, true)
	await get_tree().create_timer(0.3).timeout

	var center := Vector3(b.x, 0, b.y)
	var inside := Vector3.INF
	for attempt in 20:
		var probe: Vector3 = nav.random_point_near(center, 6.0)
		if nav.building_at(probe) == bid:
			inside = probe
			break
	if inside == Vector3.INF:
		result["error"] = "no interior point"
		return result
	player.global_position = inside + Vector3(0, 0.3, 0)

	# Clear any downed state a previous run left behind, and stray bodies.
	_cull_embodied()
	if d.is_downed(1):
		d._downed.erase(1)
		Net.push_downed(1, false)

	# One interior zombie, placed across the room with a clear line of sight
	# (far enough that contact can't happen before we observe the chase).
	if not d.debug_spawn_interior(bid):
		var region_id: int = world.nearest_region_id(b.x, b.y)
		result["error"] = "interior spawn failed (full=%s region=%d density=%.1f)" % \
			[_streamer().is_full(bid), region_id, world.regions[region_id].density]
		return result
	var zombie: Zombie = _nearest_zombie(player.global_position)
	var z_at := Vector3.INF
	# Prefer across-the-room with clear sight; small plans (cottage) may only
	# offer same-room adjacency — anything visible beyond grab range works.
	for min_dist in [3.5, 1.8]:
		for attempt in 40:
			var probe: Vector3 = nav.random_point_near(center, 12.0)
			var dist := Vector2(probe.x - player.global_position.x, probe.z - player.global_position.z).length()
			if nav.building_at(probe) == bid and dist > float(min_dist) and dist < 9.0 \
					and nav.direct_clear(probe, player.global_position):
				z_at = probe
				break
		if z_at != Vector3.INF:
			break
	zombie.global_position = z_at if z_at != Vector3.INF else inside + Vector3(1.6, 0, 0)

	# Pre-pick the hideout: same building, no straight line to where we stand
	# now (corners between) and none to the zombie either.
	var last_seen := player.global_position
	var hideout := Vector3.INF
	for attempt in 60:
		var probe: Vector3 = nav.random_point_near(center, 14.0)
		if nav.building_at(probe) == bid \
				and not nav.direct_clear(probe, last_seen) \
				and not nav.direct_clear(probe, zombie.global_position) \
				and Vector2(probe.x - last_seen.x, probe.z - last_seen.z).length() > 4.0:
			hideout = probe
			break
	if hideout == Vector3.INF:
		result["error"] = "no hidden point in plan"
		_cleanup_pursuit_zombie(zombie)
		return result

	var z_pin := zombie.global_position
	var waited := 0.0
	while zombie.state != "chase" and zombie.state != "grabbing" and waited < 10.0:
		# Pin it in place and face it at us until perception does its thing —
		# wander must not walk it out of the room mid-setup.
		zombie.global_position = z_pin
		var to_player: Vector3 = player.global_position - zombie.global_position
		zombie.rotation.y = atan2(-to_player.x, -to_player.z)
		zombie.sync_yaw = zombie.rotation.y
		await get_tree().create_timer(0.1).timeout
		waited += 0.1
		if int(waited * 10) % 20 == 0:
			print("  pursuit-debug: bid=%d z_state=%s streak=%d dist=%.1f seen=%d downed=%s" %
				[bid, zombie.state, zombie._sight_streak,
				zombie.global_position.distance_to(player.global_position),
				d.visible_player(zombie), d.is_downed(1)])
	result["chase_acquired"] = zombie.state == "chase" or zombie.state == "grabbing"
	if not result.chase_acquired:
		_cleanup_pursuit_zombie(zombie)
		return result
	if zombie.state == "grabbing":
		d.release_grab(zombie)

	# Vanish around the corners. The idle bot never runs its crouch logic, so
	# set the synced flag directly — a still, crouched shape in another room.
	# Zeroing the lost-timer makes the sight break immediate: the zombie must
	# now navigate the rooms to the last position it SAW us at, and search.
	player.global_position = hideout + Vector3(0, 0.3, 0)
	player.is_crouching = true
	zombie._lost_timer = 0.0

	# Watch: the zombie must reach the last-seen position through the rooms
	# (or re-acquire us on the way), never clipping into walls.
	var reached_last_seen := false
	var reacquired := false
	var clip_samples := 0
	var clips := 0
	var min_dist := 1e9
	var states_seen := {}
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(0.1).timeout
		clip_samples += 1
		states_seen[zombie.state] = int(states_seen.get(zombie.state, 0)) + 1
		if not nav.debug_on_walkable(zombie.global_position):
			clips += 1
		var d_seen := Vector2(zombie.global_position.x - last_seen.x, zombie.global_position.z - last_seen.z).length()
		min_dist = minf(min_dist, d_seen)
		if d_seen < 2.0:
			reached_last_seen = true
			break
		if zombie.state == "chase":
			reacquired = true   # noted, not a success path — keep watching
	result["reached_last_seen"] = reached_last_seen
	result["reacquired"] = reacquired
	result["min_dist_to_last_seen"] = snappedf(min_dist, 0.1)
	result["states_seen"] = states_seen
	result["clips"] = clips
	result["clip_samples"] = clip_samples
	result["end_state"] = zombie.state
	result["ok"] = (reached_last_seen or reacquired) and clips == 0
	player.is_crouching = false
	_cleanup_pursuit_zombie(zombie)
	return result


func _cleanup_pursuit_zombie(zombie: Zombie) -> void:
	if zombie == null or not is_instance_valid(zombie):
		return
	SimClock.world.return_zombies(zombie.source_kind, zombie.source_id, 1.0,
		zombie.global_position.x, zombie.global_position.z)
	_director()._despawn(zombie)


## Fold every live embodied zombie back into the abstract counts (test
## choreography wants a controlled cast; conservation must hold regardless).
func _cull_embodied() -> void:
	var zombies := get_tree().current_scene.get_node_or_null("Zombies")
	if zombies == null:
		return
	for zombie in zombies.get_children():
		if zombie.state != "dead" and not zombie.is_queued_for_deletion():
			_cleanup_pursuit_zombie(zombie)


## --z-attack: attack resolution acceptance. Sustained attacks land wounds
## per-location with severities (verified in SQL after the flush); condition
## effects are demonstrably active: a timed sprint with a leg laceration is
## measurably slower than healthy, and an arm wound stretches the melee
## wind-up by exactly the host's multiplier.
func _z_attack(db_path: String) -> void:
	var spawn := _residential_point(db_path)
	if spawn == Vector3.INF or not await _boot_town(db_path, spawn):
		_quit(1)
		return
	await get_tree().create_timer(5.0).timeout
	var d := _director()
	var world := SimClock.world
	var player := _own_player()
	var nav := _nav()

	# --- controlled half first, on a clean body: measured effects ---
	d._tuning = d._tuning.duplicate()
	var ambient_allot: int = d._tuning["embody_ambient_per_player"]
	d._tuning["embody_ambient_per_player"] = 0
	d._tuning["embody_cap_horde"] = 0
	_cull_embodied()
	# A zombie may have tagged us during the settle window — the baseline
	# measurements need a genuinely clean body (found the hard way).
	world.player_conditions.erase(1)
	d._trauma.erase(1)
	d._refresh_fx(1)
	player.bot_mode = false
	# Face a heading with 25 m of open street so the timed run is unobstructed.
	for heading in 8:
		var yaw := TAU * heading / 8.0
		var ahead := player.global_position + Vector3(-sin(yaw), 0, -cos(yaw)) * 25.0
		if nav.outdoor.los_clear(Vector2(player.global_position.x, player.global_position.z),
				Vector2(ahead.x, ahead.z)):
			player.rotation.y = yaw
			break
	Input.action_press("move_forward")
	Input.action_press("sprint")
	var healthy_speed := await _measure_speed(player, 2.5)
	BodySystem.add_condition(world, 1, "left_leg", "laceration", 2)
	BodySystem.remove_condition(world, 1, "left_leg", "bleeding")
	d._refresh_fx(1)
	d._push_body_state(1)
	await get_tree().create_timer(0.3).timeout
	var wounded_speed := await _measure_speed(player, 2.5)
	Input.action_release("move_forward")
	Input.action_release("sprint")

	_acquire(world, 1, "crowbar", 1)
	d.do_attack(1)
	var windup_wounded: float = d._melee_pending.get(1, {}).get("timer", -1.0)
	d._melee_pending.erase(1)
	BodySystem.add_condition(world, 1, "right_arm", "laceration", 2)
	BodySystem.remove_condition(world, 1, "right_arm", "bleeding")
	d._refresh_fx(1)
	d.do_attack(1)
	var windup_arm: float = d._melee_pending.get(1, {}).get("timer", -1.0)
	d._melee_pending.erase(1)

	# --- organic half: stand in the pile and take what comes ---
	world.player_conditions.erase(1)
	d._trauma.erase(1)
	d._refresh_fx(1)
	d._tuning["embody_ambient_per_player"] = ambient_allot
	var deadline := Time.get_ticks_msec() + 60000
	while Time.get_ticks_msec() < deadline:
		var wounds := world.conditions_for(1).size()
		if wounds >= 3 or d.is_downed(1):
			break
		var zombie := _nearest_zombie(player.global_position)
		if zombie != null and zombie.global_position.distance_to(player.global_position) > 1.2:
			zombie.global_position = player.global_position \
				+ (zombie.global_position - player.global_position).normalized() * 1.0
			zombie.state = "chase"
			zombie._target_peer = 1
			zombie._lost_timer = 3.0
		await get_tree().create_timer(1.0).timeout

	var rows := []
	for row in world.conditions_for(1):
		rows.append("%s/%s/sev%d" % [row.location, row.condition, row.severity])
	var result := {
		"healthy_speed": snappedf(healthy_speed, 0.01),
		"wounded_speed": snappedf(wounded_speed, 0.01),
		"sprint_gated": wounded_speed < healthy_speed * 0.68,
		"windup_healthy": snappedf(windup_wounded, 0.001),
		"windup_arm_wound": snappedf(windup_arm, 0.001),
		"windup_stretched": windup_arm > windup_wounded * 1.2,
		"attacks": d.stats_attacks, "wound_rows": rows,
		"trauma": snappedf(d.trauma_of(1), 0.1), "downed": d.is_downed(1),
		"audit": d.audit(),
	}
	print("ZATTACK " + JSON.stringify(result))
	SimClock.close_world()
	var ok: bool = result.sprint_gated and result.windup_stretched \
		and result.attacks.attempts > 0 and rows.size() >= 1 and result.audit.identity_holds
	_quit(0 if ok else 1)


func _measure_speed(player: PlayerController, seconds: float) -> float:
	var start := player.global_position
	await get_tree().create_timer(seconds).timeout
	return Vector2(player.global_position.x - start.x, player.global_position.z - start.z).length() / seconds


## --firearm-test: acquire pistol and ammo as loot, kill with location-
## dependent results, verify the gunshot noise tier dwarfs melee in the same
## event log, a horde answers, and every round fired is in the ledger.
func _firearm_test(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	# Find a stocked pistol container and start next to its building.
	var world := SimClock.world
	var pistol_id := world.item_id_by_name("pistol")
	var ammo_id := world.item_id_by_name("pistol_ammo")
	var pistol_building := -1
	for container_id in world.containers:
		if world.containers[container_id].items.get(pistol_id, 0) > 0:
			pistol_building = world.containers[container_id].building_id
			break
	if pistol_building == -1:
		print(JSON.stringify({ "error": "no pistol in this world" }))
		_quit(2)
		return
	var b: Dictionary = world.buildings[pistol_building]
	SimClock.world = null
	if not await _boot_town(db_path, Vector3(b.x + 14, 0.3, b.y + 14)):
		_quit(1)
		return
	world = SimClock.world
	var d := _director()
	var player := _own_player()
	await get_tree().create_timer(4.0).timeout
	_cull_embodied()
	d._tuning = d._tuning.duplicate()
	d._tuning["embody_ambient_per_player"] = 0
	d._tuning["embody_cap_horde"] = 0

	# Loot through the host-validated path (the same rows scavengers drain).
	var got_pistol := _acquire(world, 1, "pistol", 1)
	var got_ammo := _acquire(world, 1, "pistol_ammo", 10)
	d.do_reload(1)
	await get_tree().create_timer(float(world.p("pistol_reload_time")) + 0.4).timeout

	# One melee swing first so the log carries both tiers for the SQL check.
	_acquire(world, 1, "crowbar", 1)
	d.do_attack(1)
	await get_tree().create_timer(1.0).timeout

	# Three controlled shots: head (decisive), torso (staggers a fresh body),
	# torso again into the SAME wounded one (drops it). Location-dependence
	# in one magazine. Zombies are conjured via the debug tap.
	var outcomes := []
	var kills_before: int = world.zombies_killed
	var last_zombie: Zombie = null
	for shot in [["head", 1.45], ["torso", 0.95], ["torso", 0.95]]:
		var zombie := last_zombie
		if zombie == null or not is_instance_valid(zombie) or zombie.state == "dead":
			zombie = await _conjure_zombie_ahead(player, 8.0)
		if zombie == null:
			break
		last_zombie = zombie
		var aim_y: float = float(shot[1])
		var to_zombie: Vector3 = zombie.global_position - player.global_position
		player.rotation.y = atan2(-to_zombie.x, -to_zombie.z)
		var flat := Vector2(to_zombie.x, to_zombie.z).length()
		player.sync_pitch = atan2((zombie.global_position.y + aim_y) - (player.global_position.y + 1.55), flat)
		var got := { "outcome": "" }
		var handler := func(kind: String, _flag: bool):
			if kind.begins_with("shot"):
				got.outcome = kind
		Net.action_result.connect(handler)
		d.do_shoot(1)
		Net.action_result.disconnect(handler)
		outcomes.append(got.outcome)
		if got.outcome == "shot_kill":
			last_zombie = null
		await get_tree().create_timer(0.8).timeout
	var kills: int = world.zombies_killed - kills_before

	# Keep firing — sustained gunfire is what the town answers. Watch for a
	# horde to retarget onto the noise or form right here from the drifters
	# the shots pull in.
	var shot_at := player.global_position
	var extra_shots := 0
	var horde_answered := false
	for i in 40:
		await get_tree().create_timer(1.0).timeout
		if i % 4 == 0 and extra_shots < 6:
			d.do_shoot(1)
			extra_shots += 1
		for horde_id in world.hordes:
			var horde: Dictionary = world.hordes[horde_id]
			var horde_near: bool = Vector2(horde.x - shot_at.x, horde.y - shot_at.z).length() < 120.0
			var target_near: bool = horde.has_target \
				and Vector2(horde.target_x - shot_at.x, horde.target_y - shot_at.z).length() < 60.0
			if target_near or horde_near:
				horde_answered = true
		if horde_answered:
			break
	# The tier check, from the same log the sim writes: the gunshot's sim
	# magnitude must dwarf melee's.
	var gunshot_mag := 0.0
	var melee_mag := 0.0
	for entry in world.pending_log:
		if entry.event_type != "noise":
			continue
		if entry.message.contains("Gunshot"):
			gunshot_mag = maxf(gunshot_mag, _mag_of(entry.message))
		elif entry.message.contains("Melee"):
			melee_mag = maxf(melee_mag, _mag_of(entry.message))

	var gunshot_rounds := 0
	for entry in world.pending_consumption:
		if entry.reason == "gunshot":
			gunshot_rounds += int(entry.quantity)
	var result := { "got_pistol": got_pistol, "got_ammo": got_ammo,
		"outcomes": outcomes, "kills": kills, "horde_answered": horde_answered,
		"rounds_ledgered": gunshot_rounds, "shots_fired": 3 + extra_shots,
		"gunshot_mag": gunshot_mag, "melee_mag": melee_mag,
		"audit": d.audit() }
	print("FIREARM " + JSON.stringify(result))
	SimClock.close_world()
	var ok: bool = got_pistol == 1 and outcomes.size() == 3 and kills >= 2 \
		and horde_answered and gunshot_rounds == 3 + extra_shots \
		and gunshot_mag >= melee_mag * 5.0 and result.audit.identity_holds
	_quit(0 if ok else 1)


func _mag_of(message: String) -> float:
	var idx := message.rfind("magnitude ")
	if idx == -1:
		return 0.0
	return float(message.substr(idx + 10).trim_suffix("."))


func _conjure_zombie_ahead(player: PlayerController, dist: float) -> Zombie:
	var d := _director()
	var world := SimClock.world
	var region_id: int = world.nearest_region_id(player.global_position.x, player.global_position.z)
	if world.regions[region_id].density < 1.0:
		for rid in world.regions:
			if world.regions[rid].density > world.regions[region_id].density:
				region_id = rid
	if world.draw_ambient(region_id, 1.0) < 1.0:
		return null
	var forward := Vector3(-sin(player.rotation.y), 0, -cos(player.rotation.y))
	d._spawn_zombie(player.global_position + forward * dist, "region", region_id, -1)
	await get_tree().process_frame
	var zombie := _nearest_zombie(player.global_position)
	if zombie != null:
		zombie.variant = 0
		zombie.state = "wander"
		zombie._pause_timer = 5.0
	return zombie


# ---------------------------------------- milestone 5: secrecy (2 instances)

## --secrecy-host: hosts the town, waits for the probe client, then forces a
## bite (established) on it and advances the strain so symptoms flow. The
## probe instance does the actual verification.
func _secrecy_host(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	Net.spawn_hints[1] = _residential_point(db_path)
	if Net.host_town() != OK:
		_quit(1)
		return
	get_tree().change_scene_to_file("res://scenes/town.tscn")
	SimClock.set_speed(SimClock.Speed.NORMAL)
	var waited := 0.0
	var client_peer := -1
	while waited < 40.0:
		await get_tree().create_timer(0.5).timeout
		waited += 0.5
		for peer in Net.ready_peers:
			if peer != 1:
				client_peer = peer
		if client_peer != -1:
			break
	if client_peer == -1:
		print("SECRECYHOST " + JSON.stringify({ "error": "no client joined" }))
		_quit(2)
		return
	await get_tree().create_timer(2.0).timeout
	var pid := Net.player_id_for(client_peer)
	var world := SimClock.world
	BodySystem.on_bite(world, pid, "left_arm", true)
	Net.push_impression(client_peer, "Teeth sink into your left arm.")
	await get_tree().create_timer(4.0).timeout
	# Advance the strain to stage 2 so sweat/pallor/fever all replicate.
	world.infection_states[pid].stage = 2
	var d := _director()
	if d != null:
		d._refresh_fx(pid)
	await get_tree().create_timer(20.0).timeout
	print("SECRECYHOST " + JSON.stringify({ "client": client_peer,
		"stage_host_side": world.infection_states[pid].stage,
		"established_host_side": world.infection_states[pid].established }))
	SimClock.close_world()
	_quit(0)


const FORBIDDEN_TOKENS := ["infection", "infect", "strain", "establish", "incubat",
	"bite_tick", "bite_location", "chain_severed", "stage_tick",
	"player_needs", "needs_for", "roll_penalty"]   # M6: raw needs state is host-only too


## --secrecy-probe=IP: joins with full payload capture on, gets bitten,
## then demonstrates the infection truth is absent from every byte received
## while the symptoms ARE present — and that the local scene tree holds no
## infection state either.
func _secrecy_probe(ip: String) -> void:
	Net.capture_payloads = true
	Net.join(ip)
	var waited := 0.0
	while Net.mode != "town" and waited < 15.0:
		await get_tree().create_timer(0.4).timeout
		waited += 0.4
	if Net.mode != "town":
		print("SECRECYPROBE " + JSON.stringify({ "error": "no town session" }))
		_quit(2)
		return
	await get_tree().create_timer(28.0).timeout

	var offenders := []
	var saw_fever := false
	var saw_appearance := false
	var got_bite_impression := false
	for entry in Net.captured:
		var lower: String = entry.to_lower()
		for token in FORBIDDEN_TOKENS:
			if lower.contains(token):
				offenders.append(entry.substr(0, 160))
		if entry.begins_with("body_state") and (entry.contains("\"fever\":1") \
				or entry.contains("\"fever\":2") or entry.contains("\"fever\":3")):
			saw_fever = true
		if entry.begins_with("appearance") and (entry.contains("\"sweat\":true") or entry.contains("\"pallor\":0.7")):
			saw_appearance = true
		if entry.begins_with("impression") and entry.to_lower().contains("teeth"):
			got_bite_impression = true

	# Scene-tree scan: no node on this client may hold a property or value
	# smelling of infection state.
	var tree_offenders := []
	var stack: Array[Node] = [get_tree().root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		stack.append_array(node.get_children())
		if node.get_script() == null:
			continue
		for prop in node.get_property_list():
			var prop_name: String = str(prop.name).to_lower()
			for token in FORBIDDEN_TOKENS:
				if prop_name.contains(token):
					tree_offenders.append("%s.%s" % [node.name, prop.name])

	var result := { "payloads_captured": Net.captured.size(),
		"wire_offenders": offenders, "tree_offenders": tree_offenders,
		"symptoms_seen": { "fever": saw_fever, "appearance": saw_appearance,
			"bite_impression": got_bite_impression } }
	print("SECRECYPROBE " + JSON.stringify(result))
	var ok: bool = offenders.is_empty() and tree_offenders.is_empty() \
		and saw_fever and saw_appearance and got_bite_impression \
		and Net.captured.size() > 20
	_quit(0 if ok else 1)


# ------------------------------------- milestone 5: co-op medicine (2 inst)

## --coop-med-host: host bleeds; the probe client (whose pack carries the
## bandages) stops it. Verifies the treatment landed from the OTHER player's
## inventory, hit the ledger under their name, and that co-op treatment is
## tuned faster than self-treatment.
func _coop_med_host(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	var spawn := _residential_point(db_path)
	Net.spawn_hints[1] = spawn
	if Net.host_town() != OK:
		_quit(1)
		return
	get_tree().change_scene_to_file("res://scenes/town.tscn")
	SimClock.set_speed(SimClock.Speed.NORMAL)
	var world := SimClock.world
	var waited := 0.0
	var client_peer := -1
	while waited < 40.0:
		await get_tree().create_timer(0.5).timeout
		waited += 0.5
		for peer in Net.ready_peers:
			if peer != 1:
				client_peer = peer
		if client_peer != -1:
			break
	if client_peer == -1:
		print("COOPMED " + JSON.stringify({ "error": "no client joined" }))
		_quit(2)
		return
	# The client carries the medicine; the host carries the wound.
	var got := _acquire(world, Net.player_id_for(client_peer), "bandages", 2)
	BodySystem.apply_wound(world, 1, "left_leg", "laceration", 1.0)
	var d := _director()
	d._refresh_fx(1)
	# Wait for the probe to treat us.
	var deadline := Time.get_ticks_msec() + 30000
	var healed := false
	while Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(0.5).timeout
		if BodySystem.find_condition(world, 1, "left_leg", "bleeding").is_empty():
			healed = true
			break
	var ledger_ok := false
	for entry in world.pending_consumption:
		if entry.owner == "player:%d" % client_peer and entry.reason == "treatment":
			ledger_ok = true
	var logged := false
	for entry in world.pending_log:
		if entry.event_type == "body" and entry.message.contains("Survivor %d treated survivor 1" % client_peer):
			logged = true
	var result := { "client": client_peer, "gave_bandages": got, "healed": healed,
		"ledger_from_client": ledger_ok, "logged": logged,
		"self_duration": float(world.p("treat_self_duration")),
		"coop_duration": float(world.p("treat_other_duration")),
		"coop_faster": float(world.p("treat_other_duration")) < float(world.p("treat_self_duration")) }
	print("COOPMED " + JSON.stringify(result))
	SimClock.close_world()
	_quit(0 if healed and ledger_ok and logged and result.coop_faster else 1)


## --coop-med-probe=IP: joins, walks to the host body, treats it through the
## real client RPC path (empty item = host auto-triage from OUR inventory).
func _coop_med_probe(ip: String) -> void:
	Net.join(ip)
	var waited := 0.0
	while Net.mode != "town" and waited < 15.0:
		await get_tree().create_timer(0.4).timeout
		waited += 0.4
	await get_tree().create_timer(6.0).timeout
	var players := get_tree().current_scene.get_node_or_null("Players")
	var own = players.get_node_or_null(str(multiplayer.get_unique_id())) if players != null else null
	var host_body = players.get_node_or_null("1") if players != null else null
	if own == null or host_body == null:
		print("COOPMEDPROBE " + JSON.stringify({ "error": "bodies missing" }))
		_quit(2)
		return
	own.position = host_body.global_position + Vector3(1.0, 0.3, 0)
	await get_tree().create_timer(2.5).timeout   # the co-op hold, roughly
	Net.request_treat(1, "")
	var result = await Net.treat_result
	print("COOPMEDPROBE " + JSON.stringify(result))
	await get_tree().create_timer(2.0).timeout
	_quit(0 if result.get("ok", false) else 1)


# --------------------------------------------------- milestone 6 modes

## --needs-test: the two-rate curves. Hunger, thirst, and sleep pressure
## cross their thresholds at the tuned play-minute marks (ticks == seconds
## at 1x), deficits produce conditions with measured effects, and eating and
## drinking restore through ledger rows.
func _needs_test(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	SimClock.set_speed(SimClock.Speed.PAUSED)
	var world := SimClock.world
	world.needs_for(1)
	var result := {}
	# Shop before the world gets eaten: the curve run spans many sim days.
	var got_food := _acquire(world, 1, "canned_food", 3)
	var got_water := _acquire(world, 1, "water_bottle", 2)

	# Walk ticks and record threshold crossings.
	var crossings := { "weak": -1, "dehydrated": -1, "sleep1": -1 }
	var start := world.current_tick
	while world.current_tick - start < 8000:
		SimClock.run_ticks_blocking(20)
		var needs := world.needs_for(1)
		if crossings.weak == -1 and float(needs.hunger) >= float(world.p("need_hunger_weak_at")):
			crossings.weak = world.current_tick - start
		if crossings.dehydrated == -1 and float(needs.thirst) >= float(world.p("need_thirst_dehydrated_at")):
			crossings.dehydrated = world.current_tick - start
		if crossings.sleep1 == -1 and float(needs.sleep) >= float(world.p("need_sleep_penalty_1_at")):
			crossings.sleep1 = world.current_tick - start
		if crossings.weak != -1 and crossings.dehydrated != -1 and crossings.sleep1 != -1:
			break
	result["crossings_min"] = { "hunger_weak": crossings.weak / 60.0,
		"thirst_dehydrated": crossings.dehydrated / 60.0, "sleep_penalty": crossings.sleep1 / 60.0 }
	var expected := {
		"hunger_weak": float(world.p("need_hunger_full_min")) * float(world.p("need_hunger_weak_at")),
		"thirst_dehydrated": float(world.p("need_thirst_full_min")) * float(world.p("need_thirst_dehydrated_at")),
		"sleep_penalty": float(world.p("need_sleep_full_min")) * float(world.p("need_sleep_penalty_1_at")) }
	result["expected_min"] = expected
	var curves_ok := true
	for key in expected:
		var got: float = result.crossings_min[key]
		if got < 0 or absf(got - expected[key]) > expected[key] * 0.1:
			curves_ok = false

	# Deficit conditions carry measured teeth.
	var fx := BodySystem.effects(world, 1)
	result["deficit_effects"] = { "windup": fx.windup_mult, "carry": fx.carry_mult,
		"speed": fx.speed_mult, "roll_penalty": fx.roll_penalty }
	var weak := not BodySystem.find_condition(world, 1, "body", "weakness").is_empty()
	var dehydrated := not BodySystem.find_condition(world, 1, "body", "dehydration").is_empty()
	var teeth_ok: bool = weak and dehydrated and fx.windup_mult > 1.05 \
		and fx.carry_mult < 0.9 and fx.speed_mult < 0.98 and fx.roll_penalty >= 1

	# Eat and drink restore, through the ledger (OUR rows — the groups have
	# been eating this whole time too), and the conditions lift.
	NeedsSystem.consume_meal(world, 1, false, 1.0)
	NeedsSystem.consume_meal(world, 1, false, 1.0)
	NeedsSystem.consume_drink(world, 1)
	SimClock.run_ticks_blocking(2)   # let the tick re-evaluate conditions
	var meals := 0
	var drinks := 0
	var yields := 0
	for entry in world.pending_consumption:
		if entry.owner != "player:1":
			continue
		match entry.reason:
			"meal": meals += int(entry.quantity)
			"drink": drinks += int(entry.quantity)
			"drink_yield": yields += int(entry.quantity)
	var needs_after := world.needs_for(1)
	var restored_ok: bool = got_food >= 2 and got_water >= 1 \
		and meals == 2 and drinks == 1 and yields == 1 \
		and float(needs_after.hunger) < float(world.p("need_hunger_weak_at")) - 0.08 \
		and BodySystem.find_condition(world, 1, "body", "weakness").is_empty()
	result["ledger"] = { "meals": meals, "drinks": drinks, "empties_back": yields }
	result["curves_ok"] = curves_ok
	result["teeth_ok"] = teeth_ok
	result["restored_ok"] = restored_ok
	result["examine"] = BodySystem.examine_text(world, 1)
	print("NEEDS " + JSON.stringify(result))
	SimClock.world = null
	_quit(0 if curves_ok and teeth_ok and restored_ok else 1)


## --temperature-test: a cold night outdoors without a coat produces the
## hypothermia chain; the same night indoors or clothed does not; early
## hypothermia presents exactly like early fever to an observer.
func _temperature_test(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	SimClock.set_speed(SimClock.Speed.PAUSED)
	var world := SimClock.world
	var result := {}

	# Player 1 exposed, player 2 indoors, player 3 outdoors with a coat.
	# Everyone shelters until nightfall (context defaults are OUTDOORS, and
	# minutes_of_day starts at midnight — tick 0 is already night).
	for pid in [1, 2, 3]:
		world.needs_for(pid)
		world.set_player_context(pid, { "indoors": true, "powered_interior": true, "dark": false,
			"company": false, "isolated": false, "exertion": 1.0, "trauma01": 0.0, "sleeping": false })
	_acquire(world, 3, "coat", 1)

	# To nightfall (20:00), then the exposure begins with full warmth.
	var to_night: int = (1200 - world.minutes_of_day()) / 10
	if to_night > 0:
		SimClock.run_ticks_blocking(to_night)
	for pid in [1, 2, 3]:
		world.needs_for(pid).warmth = 1.0
	world.set_player_context(1, { "indoors": false, "powered_interior": false, "dark": true,
		"company": false, "isolated": false, "exertion": 1.0, "trauma01": 0.0, "sleeping": false })
	world.set_player_context(3, { "indoors": false, "powered_interior": false, "dark": true,
		"company": false, "isolated": false, "exertion": 1.0, "trauma01": 0.0, "sleeping": false })
	SimClock.run_ticks_blocking(58)   # most of the night, not all of it

	var exposed_cold := BodySystem.find_condition(world, 1, "body", "hypothermia")
	var indoor_cold := BodySystem.find_condition(world, 2, "body", "hypothermia")
	var coat_cold := BodySystem.find_condition(world, 3, "body", "hypothermia")
	result["exposed_hypothermia"] = not exposed_cold.is_empty()
	result["indoors_hypothermia"] = not indoor_cold.is_empty()
	result["coat_hypothermia"] = not coat_cold.is_empty()
	result["warmth"] = { "exposed": world.needs_for(1).warmth,
		"indoors": world.needs_for(2).warmth, "coat": world.needs_for(3).warmth }

	# Ambiguity: early hypothermia vs early fever, indistinguishable outside.
	BodySystem.add_condition(world, 2, "body", "fever", 1)
	var cold_look := BodySystem.appearance(world, 1)
	var fever_look := BodySystem.appearance(world, 2)
	result["ambiguity"] = cold_look.hash() == fever_look.hash()
	result["cold_fx_fever"] = BodySystem.effects(world, 1).fever
	print("TEMPERATURE " + JSON.stringify(result))
	SimClock.world = null
	var ok: bool = result.exposed_hypothermia and not result.indoors_hypothermia \
		and not result.coat_hypothermia and result.ambiguity and int(result.cold_fx_fever) >= 1
	_quit(0 if ok else 1)


## --spoilage-grid-test: perishables in a powered fridge hold; the same load
## unrefrigerated rots on its clock; when the region's grid fails the fridge
## follows — every conversion ledgered, identity exact.
func _spoilage_grid_test(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	SimClock.set_speed(SimClock.Speed.PAUSED)
	var world: SimWorld = SimClock.world
	var fresh_id := world.item_id_by_name("fresh_produce")
	var spoiled_id := world.item_id_by_name("spoiled_food")

	# Find the region that fails earliest and a fridge + pantry within it.
	var region_id := -1
	var fail_day := 99999
	for rid in world.regions:
		if int(world.regions[rid].power_fail_day) < fail_day:
			fail_day = int(world.regions[rid].power_fail_day)
			region_id = rid
	var fridge_id := -1
	var pantry_id := -1
	for cid in world.containers:
		var container: Dictionary = world.containers[cid]
		if int(world.buildings[container.building_id].region_id) != region_id:
			continue
		if container.type == "fridge" and fridge_id == -1:
			fridge_id = cid
		elif container.type == "pantry" and pantry_id == -1:
			pantry_id = cid
	if fridge_id == -1 or pantry_id == -1:
		print(JSON.stringify({ "error": "no fridge/pantry in earliest-failing region" }))
		_quit(2)
		return

	# Freeze the scavengers: this test is about spoilage physics, and a
	# stocked fridge is otherwise a looting magnet (found the hard way).
	for group_id in world.groups:
		world.groups[group_id].state = "idle"
		world.groups[group_id].next_decision_tick = 99999999

	# Gather fresh produce into both (transfers only — conservation-safe).
	for target in [fridge_id, pantry_id]:
		var have: int = world.containers[target].items.get(fresh_id, 0)
		for cid in world.containers:
			if have >= 20 or cid == fridge_id or cid == pantry_id:
				continue
			have += world.transfer_item(world.containers[cid].items,
				world.containers[target].items, fresh_id, 20 - have)
	var fridge_start: int = world.containers[fridge_id].items.get(fresh_id, 0)
	var pantry_start: int = world.containers[pantry_id].items.get(fresh_id, 0)
	var total_before := _world_item_total(world)

	# To the eve of the failure: the fridge holds, the pantry rots.
	SimClock.run_ticks_blocking((fail_day - 1 - world.days_since_outbreak) * SimWorld.TICKS_PER_DAY)
	var fridge_at_eve: int = world.containers[fridge_id].items.get(fresh_id, 0)
	var pantry_at_eve: int = world.containers[pantry_id].items.get(fresh_id, 0)
	# Through the failure and five days beyond: now everything rots.
	SimClock.run_ticks_blocking(6 * SimWorld.TICKS_PER_DAY)
	var fridge_after: int = world.containers[fridge_id].items.get(fresh_id, 0)

	var spoil_out := 0
	var spoil_in := 0
	var out_all := 0
	var in_all := 0
	for entry in world.pending_consumption:
		var reason := str(entry.reason)
		if reason == "spoiled":
			spoil_out += int(entry.quantity)
		elif reason == "spoiled_yield":
			spoil_in += int(entry.quantity)
		if reason == "tap_fill" or reason.ends_with("_yield"):
			in_all += int(entry.quantity)
		else:
			out_all += int(entry.quantity)
	# The evolved identity: held + outflows - inflows never moves.
	var identity: bool = _world_item_total(world) + out_all - in_all == total_before
	var result := { "region": region_id, "fail_day": fail_day,
		"fridge": [fridge_start, fridge_at_eve, fridge_after],
		"pantry": [pantry_start, pantry_at_eve],
		"spoiled_ledger": [spoil_out, spoil_in], "identity_holds": identity,
		"powered_now": world.region_powered(region_id) }
	print("SPOILAGE " + JSON.stringify(result))
	SimClock.world = null
	var ok: bool = fridge_at_eve == fridge_start and pantry_at_eve < pantry_start \
		and fridge_after < fridge_at_eve and spoil_out == spoil_in and spoil_out > 0 \
		and identity and not result.powered_now
	_quit(0 if ok else 1)


## --sleep-test: rest with a bedroll; solo sleeper == everyone asleep, so
## the host fast-forwards; pressure sleeps off; auto-wake restores 1x.
func _sleep_test(db_path: String) -> void:
	var spawn := _residential_point(db_path)
	if spawn == Vector3.INF or not await _boot_town(db_path, spawn):
		_quit(1)
		return
	await get_tree().create_timer(3.0).timeout
	var d := _director()
	var world := SimClock.world
	_cull_embodied()
	_acquire(world, 1, "bedroll", 1)
	world.needs_for(1).sleep = 0.85
	var tick_before: int = world.current_tick
	d.do_rest(1, -1)
	await get_tree().create_timer(0.5).timeout
	var speed_while_asleep: int = SimClock.speed
	var deadline := Time.get_ticks_msec() + 30000
	while d.is_sleeping(1) and Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(0.5).timeout
	var result := { "ff_while_asleep": speed_while_asleep == SimClock.Speed.FAST,
		"woke": not d.is_sleeping(1),
		"ticks_passed": world.current_tick - tick_before,
		"pressure_after": world.needs_for(1).sleep,
		"speed_after": SimClock.speed, "audit": d.audit() }
	print("SLEEP " + JSON.stringify(result))
	SimClock.close_world()
	var ok: bool = result.ff_while_asleep and result.woke \
		and float(result.pressure_after) < 0.1 and result.speed_after == SimClock.Speed.NORMAL \
		and result.ticks_passed > 200 and result.audit.identity_holds
	_quit(0 if ok else 1)


## --darkness-test: the same interior, powered vs failed grid — zombie sight
## measurably shorter in the dark (the M6 lighting factor).
func _darkness_test(db_path: String) -> void:
	var spawn := _residential_point(db_path)
	if spawn == Vector3.INF or not await _boot_town(db_path, spawn):
		_quit(1)
		return
	await get_tree().create_timer(3.0).timeout
	var d := _director()
	var world := SimClock.world
	var nav := _nav()
	d._tuning = d._tuning.duplicate()
	d._tuning["embody_ambient_per_player"] = 0
	d._tuning["embody_cap_horde"] = 0
	_cull_embodied()
	var player := _own_player()

	# Find an interior pair 8.2-12.5 m apart (between the night-dark sight
	# range ~7.6 m and the night-lit ~14.3 m) whose EYE-HEIGHT ray is clear —
	# the sight ray passes over sofas the walk grid calls blocked, so the
	# physics check itself selects the pair: seen-when-powered qualifies it,
	# then only the lighting factor changes.
	var target_bid := -1
	for bid in _streamer().records:
		if _streamer().records[bid].state == StreamingManager.STATE_FULL:
			target_bid = bid
			break
	if target_bid == -1 or not d.debug_spawn_interior(target_bid):
		print(JSON.stringify({ "error": "no assembled building" }))
		_quit(2)
		return
	var b: Dictionary = world.buildings[target_bid]
	var region_id := int(b.region_id)
	var zombie := _nearest_zombie(Vector3(b.x, 0, b.y))
	zombie.set_physics_process(false)   # a statue with eyes
	var seen_lit := false
	var seen_dark := false
	var dist := 0.0
	var found := false
	for bid in _streamer().records:
		if found or _streamer().records[bid].state != StreamingManager.STATE_FULL \
				or not nav.has_building(bid):
			continue
		var bb: Dictionary = world.buildings[bid]
		region_id = int(bb.region_id)
		var center := Vector3(bb.x, 0, bb.y)
		for attempt in 150:
			var pa: Vector3 = nav.random_point_near(center, 12.0)
			var pb: Vector3 = nav.random_point_near(center, 12.0)
			if nav.building_at(pa) != bid or nav.building_at(pb) != bid:
				continue
			dist = Vector2(pa.x - pb.x, pa.z - pb.z).length()
			# The valid band moves with the clock (night multiplies sight by
			# 0.6): compute it live so the test works at any hour.
			var minutes: int = world.minutes_of_day()
			var light: float = 0.6 if (minutes < 360 or minutes >= 1200) else 1.0
			var dark_range: float = 28.0 * light * 0.45
			var lit_range: float = 28.0 * light * 0.85
			if dist < dark_range + 0.7 or dist > lit_range - 1.5:
				continue
			player.global_position = pa + Vector3(0, 0.3, 0)
			zombie.global_position = pb
			zombie.home_building = bid
			var to_player: Vector3 = player.global_position - zombie.global_position
			zombie.rotation.y = atan2(-to_player.x, -to_player.z)
			await get_tree().physics_frame
			await get_tree().physics_frame
			world.regions[region_id].power_fail_day = 9999   # lights on
			seen_lit = d.visible_player(zombie) == 1
			if not seen_lit:
				continue   # ray blocked or out of lit range: not our pair
			world.regions[region_id].power_fail_day = 0      # grid dead
			seen_dark = d.visible_player(zombie) == 1
			found = true
			break
	var result := { "building": target_bid, "distance": snappedf(dist, 0.1),
		"pair_found": found,
		"seen_when_powered": seen_lit, "seen_when_dark": seen_dark }
	print("DARKNESS " + JSON.stringify(result))
	SimClock.close_world()
	_quit(0 if found and result.seen_when_powered and not result.seen_when_dark else 1)


## --morale-test: no meter exists, so the proof is statistical — the same
## zombie rolls hundreds of attacks against a comforted body and a deprived
## one; despair and exhaustion must show up in the outcome rates.
func _morale_test(db_path: String) -> void:
	var spawn := _residential_point(db_path)
	if spawn == Vector3.INF or not await _boot_town(db_path, spawn):
		_quit(1)
		return
	await get_tree().create_timer(3.0).timeout
	var d := _director()
	var world := SimClock.world
	d._tuning = d._tuning.duplicate()
	d._tuning["embody_ambient_per_player"] = 0
	d._tuning["embody_cap_horde"] = 0
	_cull_embodied()
	var player := _own_player()
	var zombie := await _conjure_zombie_ahead(player, 1.2)
	if zombie == null:
		_quit(2)
		return

	var rates := {}
	for phase in ["comfort", "deprived"]:
		var needs := world.needs_for(1)
		if phase == "comfort":
			needs.morale = 0.9
			needs.sleep = 0.1
		else:
			needs.morale = 0.1
			needs.sleep = 0.95
		d._refresh_fx(1)
		var landed := 0
		var rolls := 400
		for i in rolls:
			var before: int = d.stats_attacks.miss
			d.resolve_attack(zombie, 1)
			if d.stats_attacks.miss == before:
				landed += 1
			# Keep the subject comparable roll to roll: no wound/fever/trauma
			# feedback loops, no latched grabs, nobody goes down.
			world.player_conditions.erase(1)
			d._trauma[1] = 0.0
			if d._grabs.has(1):
				d._grabs.erase(1)
				zombie.grabbed_peer = -1
				zombie.state = "wander"
			d._refresh_fx(1)
			needs.morale = 0.9 if phase == "comfort" else 0.1
			needs.sleep = 0.1 if phase == "comfort" else 0.95
		rates[phase] = float(landed) / rolls
	var result := { "landed_rate": rates,
		"separation": snappedf(rates.deprived - rates.comfort, 0.001),
		"audit": d.audit() }
	print("MORALE " + JSON.stringify(result))
	SimClock.close_world()
	var ok: bool = rates.deprived > rates.comfort + 0.08 and result.audit.identity_holds
	_quit(0 if ok else 1)


# ----------------------------------- milestone 6: sleep co-op (2 instances)

## --sleep-host: hosts, waits for the probe, sleeps while the probe stays
## awake (must NOT fast-forward; a conjured zombie's attack must wake us),
## then both sleep (must fast-forward), then reports.
func _sleep_host(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	Net.spawn_hints[1] = _residential_point(db_path)
	if Net.host_town() != OK:
		_quit(1)
		return
	get_tree().change_scene_to_file("res://scenes/town.tscn")
	SimClock.set_speed(SimClock.Speed.NORMAL)
	var world := SimClock.world
	var waited := 0.0
	var client_peer := -1
	while waited < 40.0:
		await get_tree().create_timer(0.5).timeout
		waited += 0.5
		for peer in Net.ready_peers:
			if peer != 1:
				client_peer = peer
		if client_peer != -1:
			break
	if client_peer == -1:
		print("SLEEPHOST " + JSON.stringify({ "error": "no client" }))
		_quit(2)
		return
	await get_tree().create_timer(3.0).timeout
	var d := _director()
	d._tuning = d._tuning.duplicate()
	d._tuning["embody_ambient_per_player"] = 0
	d._tuning["embody_cap_horde"] = 0
	_cull_embodied()
	_acquire(world, 1, "bedroll", 1)
	_acquire(world, Net.player_id_for(client_peer), "bedroll", 1)
	world.needs_for(1).sleep = 0.7

	# Phase 1: host sleeps alone — real time keeps flowing, and violence
	# finds the sleeper.
	d.do_rest(1, -1)
	await get_tree().create_timer(1.5).timeout
	var solo_speed: int = SimClock.speed
	var player := _own_player()
	var zombie := await _conjure_zombie_ahead(player, 1.0)
	var woke_by_violence := false
	if zombie != null:
		for i in 12:
			d.resolve_attack(zombie, 1)
			if not d.is_sleeping(1):
				woke_by_violence = true
				break
			await get_tree().create_timer(0.4).timeout
	_cull_embodied()

	# Phase 2: both sleep — the night compresses.
	world.needs_for(1).sleep = 0.6
	world.needs_for(Net.player_id_for(client_peer)).sleep = 0.6
	d.do_rest(1, -1)
	var both_deadline := Time.get_ticks_msec() + 25000
	var ff_seen := false
	while Time.get_ticks_msec() < both_deadline:
		await get_tree().create_timer(0.3).timeout
		if SimClock.speed == SimClock.Speed.FAST:
			ff_seen = true
		if not d.is_sleeping(1):
			break
	var result := { "solo_sleep_stayed_realtime": solo_speed == SimClock.Speed.NORMAL,
		"violence_woke_sleeper": woke_by_violence, "both_asleep_fastforward": ff_seen,
		"speed_after": SimClock.speed }
	print("SLEEPHOST " + JSON.stringify(result))
	SimClock.close_world()
	_quit(0 if result.solo_sleep_stayed_realtime and woke_by_violence and ff_seen else 1)


## --sleep-probe=IP: joins, watches the host body lie down (synced state),
## stays awake through phase 1, then sleeps for phase 2.
func _sleep_probe(ip: String) -> void:
	Net.join(ip)
	var waited := 0.0
	while Net.mode != "town" and waited < 15.0:
		await get_tree().create_timer(0.4).timeout
		waited += 0.4
	await get_tree().create_timer(5.0).timeout
	var players := get_tree().current_scene.get_node_or_null("Players")
	var host_body = players.get_node_or_null("1") if players != null else null
	# Watch the host lie down (replicated is_sleeping — the body wears it).
	var saw_host_sleep := false
	var deadline := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(0.4).timeout
		if host_body != null and host_body.get("is_sleeping") == true:
			saw_host_sleep = true
			break
	# Stay awake while the host takes its lumps, then join the night shift.
	await get_tree().create_timer(8.0).timeout
	Net.request_rest(-1)
	await get_tree().create_timer(15.0).timeout
	print("SLEEPPROBE " + JSON.stringify({ "saw_host_sleep": saw_host_sleep }))
	_quit(0 if saw_host_sleep else 1)


# --------------------------------------------------- milestone 7 modes

func _ctx(x: float, z: float, region: int, overrides := {}) -> Dictionary:
	var ctx := { "indoors": false, "powered_interior": false, "dark": false,
		"company": false, "isolated": false, "exertion": 1.0, "trauma01": 0.0,
		"sleeping": false, "x": x, "z": z, "region": region, "heading": 0.0,
		"threat_near": false }
	for key in overrides:
		ctx[key] = overrides[key]
	return ctx


## --director-sim-test: the budget and pacing laws, deterministically. A
## coasting player fills the budget and draws soft moves; suffering drains
## it; hard moves refuse to fire without a telegraph or during grace; the
## wounded holed up overnight get the quiet window and its suppressed pull.
func _director_sim_test(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	SimClock.set_speed(SimClock.Speed.PAUSED)
	var world := SimClock.world
	var result := {}

	# Coasting near a real group so soft expressions are eligible.
	var g: Dictionary = world.groups[world.groups.keys()[0]]
	var px: float = g.x + 60.0
	var pz: float = g.y + 60.0
	var region := world.nearest_region_id(px, pz)
	world.set_player_context(1, _ctx(px, pz, region))
	world.needs_for(1)
	SimClock.run_ticks_blocking(300)
	var s := DirectorSystem.ensure_state(world)
	var soft_moves := 0
	var telegraphs_made: int = s.telegraphs.size()
	for entry in world.pending_log:
		if entry.event_type == "director" and entry.message.contains("(soft)"):
			soft_moves += 1
	result["coasting"] = { "budget": snappedf(s.budget, 0.1), "soft_moves": soft_moves,
		"tension": snappedf(DirectorSystem.player_tension(world, 1), 0.02) }
	var coasting_ok: bool = soft_moves >= 1 and result.coasting.tension < 0.4

	# Suffering drains: heavy trauma and live threat.
	var budget_before: float = s.budget
	world.set_player_context(1, _ctx(px, pz, region, { "trauma01": 0.9, "threat_near": true }))
	SimClock.run_ticks_blocking(60)
	result["suffering"] = { "budget_before": snappedf(budget_before, 0.1),
		"budget_after": snappedf(s.budget, 0.1),
		"tension": snappedf(DirectorSystem.player_tension(world, 1), 0.02) }
	var drain_ok: bool = s.budget < budget_before and result.suffering.tension > 0.7

	# The telegraph law: budget forced, tension low, but NO telegraph in
	# window -> no hard move may fire. Then seed a telegraph -> it may.
	world.set_player_context(1, _ctx(px, pz, region))
	s.telegraphs.clear()
	s.graces.clear()
	s.budget = 40.0
	s.last_hard = -100000
	s.last_soft = world.current_tick + 100000   # mute soft so hard is isolated
	world.director_player_noise(1, px, pz, 25.0)   # a noise exists, but no telegraph
	var hard_before := _count_director(world, "(hard)")
	SimClock.run_ticks_blocking(30)
	var hard_without_telegraph := _count_director(world, "(hard)") - hard_before
	s.telegraphs.append({ "region": region, "tick": world.current_tick })
	s.budget = 40.0
	SimClock.run_ticks_blocking(30)
	var hard_with_telegraph := _count_director(world, "(hard)") - hard_before - hard_without_telegraph
	result["telegraph_law"] = { "without": hard_without_telegraph, "with": hard_with_telegraph }
	var telegraph_ok: bool = hard_without_telegraph == 0 and hard_with_telegraph >= 1

	# Grace law: harm note blocks hard moves despite budget and telegraph.
	world.director_note_harm(1, "downed")
	s.budget = 40.0
	s.last_hard = -100000
	s.telegraphs.append({ "region": region, "tick": world.current_tick })
	var hard_before_grace := _count_director(world, "(hard)")
	SimClock.run_ticks_blocking(60)
	var hard_during_grace := _count_director(world, "(hard)") - hard_before_grace
	result["grace_law"] = { "hard_during_grace": hard_during_grace }
	var grace_ok: bool = hard_during_grace == 0

	# The wounded, holed up under siege: quiet window + suppressed pull.
	# (Grace gates on tension — the besieged are wounded AND hunted.)
	world.set_player_context(1, _ctx(px, pz, region,
		{ "trauma01": 0.8, "indoors": true, "threat_near": true }))
	s.last_grace = -100000
	var grace_before := _count_director(world, "(grace)")
	SimClock.run_ticks_blocking(12)
	var grace_moves := _count_director(world, "(grace)") - grace_before
	var quiet := DirectorSystem.quiet_factor(world, px, pz)
	result["quiet"] = { "grace_moves": grace_moves, "pull_factor": quiet }
	var quiet_ok: bool = grace_moves >= 1 and quiet < 0.5

	print("DIRECTORSIM " + JSON.stringify(result))
	SimClock.world = null
	_quit(0 if coasting_ok and drain_ok and telegraph_ok and grace_ok and quiet_ok else 1)


func _count_director(world: SimWorld, needle: String) -> int:
	var count := 0
	for entry in world.pending_log:
		if entry.event_type == "director" and entry.message.contains(needle):
			count += 1
	return count


## --director-determinism: identical worlds + identical injected inputs ->
## identical decisions, identical hashes (director state included).
func _director_determinism(db_path: String) -> void:
	var hashes := []
	for run in 2:
		if not SimClock.load_world(db_path):
			_quit(1)
			return
		SimClock.set_speed(SimClock.Speed.PAUSED)
		var world := SimClock.world
		var g: Dictionary = world.groups[world.groups.keys()[0]]
		var px: float = g.x + 50.0
		var pz: float = g.y + 50.0
		var region := world.nearest_region_id(px, pz)
		world.needs_for(1)
		# A fixed schedule of context blocks, noises, and triggers.
		for block in 24:
			var suffering: bool = block % 5 == 3
			world.set_player_context(1, _ctx(px, pz, region,
				{ "trauma01": 0.85 if suffering else 0.0, "threat_near": suffering,
					"dark": block % 4 == 2 }))
			if block % 7 == 2:
				world.director_player_noise(1, px + block, pz, 25.0)
			if block % 11 == 6:
				world.director_trigger(1, px, pz + block, "noisy_container")
			SimClock.run_ticks_blocking(30)
		var state_text := DirectorSystem.canonical(world.director)
		hashes.append(state_text.sha256_text())
		# Save the first run's world; discard the second (same file compare
		# happens on the canonical state text, which the db would carry).
		SimClock.world = null
	var equal: bool = hashes[0] == hashes[1]
	print("DIRECTORDET " + JSON.stringify({ "equal": equal, "hash": hashes[0].substr(0, 16) }))
	_quit(0 if equal else 1)


## --director-contrast --minutes=N [--careful]: the instrumented session.
## Careless: sprint loops, door slams, gunfire. Careful: crouched creep,
## no noise. The audited director ledger must differ materially.
func _director_contrast(db_path: String) -> void:
	var careful := _opts.has("careful")
	var minutes := float(_opts.get("minutes", "8"))
	var spawn := _residential_point(db_path)
	if spawn == Vector3.INF or not await _boot_town(db_path, spawn):
		_quit(1)
		return
	await get_tree().create_timer(3.0).timeout
	var d := _director()
	var world := SimClock.world
	var player := _own_player()

	# Both sessions live around a held house: real careful play means walls
	# (zombies can't work handles), and real careless play means sorties
	# from safety — the M4-era bots simply die in the open before any
	# pacing dynamic can show (found across three script iterations).
	if not careful:
		_acquire(world, 1, "pistol", 1)
		_acquire(world, 1, "pistol_ammo", 30)
		_acquire(world, 1, "crowbar", 1)
		d.do_reload(1)
	var nav := _nav()
	var home_bid := -1
	for bid in _streamer().records:
		var rec: Dictionary = _streamer().records[bid]
		if rec.state == StreamingManager.STATE_FULL and rec.doors.has(0) and nav.has_building(bid):
			home_bid = bid
			break
	if home_bid == -1:
		print(JSON.stringify({ "error": "no held house available" }))
		_quit(2)
		return
	var hb: Dictionary = world.buildings[home_bid]
	var inside := Vector3.INF
	for attempt in 30:
		var probe: Vector3 = nav.random_point_near(Vector3(hb.x, 0, hb.y), 6.0)
		if nav.building_at(probe) == home_bid:
			inside = probe + Vector3(0, 0.3, 0)
			break
	# Move in: clear it (as a player would), shut the door behind you.
	player.global_position = inside
	for zombie in get_tree().current_scene.get_node("Zombies").get_children():
		if zombie.state != "dead" and not zombie.is_queued_for_deletion() \
				and nav.building_at(zombie.global_position) == home_bid:
			_cleanup_pursuit_zombie(zombie)
	Net.request_toggle_door(home_bid, 0, false)

	var deadline := Time.get_ticks_msec() + int(minutes * 60000.0)
	var loop := 0
	var door_pos := Vector3(hb.x, 0, hb.y)
	while Time.get_ticks_msec() < deadline:
		loop += 1
		if careful:
			# Hold the house. Quiet feet, patience — the door was shut at
			# move-in and zombies can't work handles. (Take 4's lesson:
			# "re-closing" an already-closed door still slams, loudly.)
			player.is_crouching = true
		else:
			# Sortie cycle: ~2 min holed up (grace windows lapse, wounds
			# settle), then ~35 s of noise outside, then retreat.
			var phase := loop % 31
			if phase == 24:
				Net.request_toggle_door(home_bid, 0, true)
				player.global_position = door_pos + Vector3(10.0, 0.3, 10.0)
			elif phase in [25, 26, 27, 28, 29]:
				if phase == 25:
					d.do_shoot(1)
				if phase == 27:
					for cid in world.containers:
						var container: Dictionary = world.containers[cid]
						if d.NOISY_CONTAINERS.has(str(container.type)):
							var cb: Dictionary = world.buildings[container.building_id]
							if Vector2(cb.x - player.global_position.x, cb.y - player.global_position.z).length() < 45.0:
								Net.request_open_container(cid)
								break
				if phase == 28:
					d.do_reload(1)
			elif phase == 30:
				# Retreat and bar the door.
				player.global_position = inside
				Net.request_toggle_door(home_bid, 0, false)
		await get_tree().create_timer(5.0).timeout
	# Revive if the world won (careless play has consequences).
	if d.is_downed(1):
		d._downed.erase(1)
		Net.push_downed(1, false)
	var s := DirectorSystem.ensure_state(world)
	var summary := { "careful": careful, "minutes": minutes,
		"budget": snappedf(s.budget, 0.1), "counts": s.counts,
		"audit": d.audit() }
	print("CONTRAST " + JSON.stringify(summary))
	SimClock.close_world()
	_quit(0 if summary.audit.identity_holds else 1)


## --director-grace-test: a real downing in-scene starts the grace window;
## with budget and telegraphs forced, no hard move lands inside it.
func _director_grace_test(db_path: String) -> void:
	var spawn := _residential_point(db_path)
	if spawn == Vector3.INF or not await _boot_town(db_path, spawn):
		_quit(1)
		return
	await get_tree().create_timer(4.0).timeout
	var d := _director()
	var world := SimClock.world
	var player := _own_player()
	# Pile-on: three latched zombies down the player for real.
	var latched := 0
	for candidate in get_tree().current_scene.get_node("Zombies").get_children():
		if candidate.state != "dead" and not candidate.is_queued_for_deletion() and latched < 3:
			candidate.global_position = player.global_position + Vector3(0.7 * (latched + 1) - 1.4, 0, 0.6)
			if d.try_grab(candidate, 1):
				candidate.state = "grabbing"
				latched += 1
	var deadline := Time.get_ticks_msec() + 30000
	while not d.is_downed(1) and Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(0.5).timeout
	var downed := d.is_downed(1)
	var s := DirectorSystem.ensure_state(world)
	var grace_until: int = int(s.graces.get("1", -1))
	# Force everything EXCEPT the grace to allow a hard move.
	s.budget = 40.0
	s.last_hard = -100000
	s.telegraphs.append({ "region": world.nearest_region_id(player.global_position.x, player.global_position.z),
		"tick": world.current_tick })
	world.director_player_noise(1, player.global_position.x, player.global_position.z, 25.0)
	var hard_before := _count_director(world, "(hard)")
	await get_tree().create_timer(20.0).timeout
	var hard_during := _count_director(world, "(hard)") - hard_before
	var result := { "downed": downed, "grace_until": grace_until,
		"grace_active": grace_until > world.current_tick or grace_until == -1,
		"hard_moves_during_grace": hard_during, "audit": d.audit() }
	print("DIRECTORGRACE " + JSON.stringify(result))
	SimClock.close_world()
	_quit(0 if downed and grace_until > 0 and hard_during == 0 and result.audit.identity_holds else 1)


## --director-escalation-test: forced escalation outcomes on each wired
## interaction; the trigger must arrive and be answered, with causality
## legible from interaction to move in the ledger.
func _director_escalation_test(db_path: String) -> void:
	var spawn := _residential_point(db_path)
	if spawn == Vector3.INF or not await _boot_town(db_path, spawn):
		_quit(1)
		return
	await get_tree().create_timer(3.0).timeout
	var d := _director()
	var world := SimClock.world
	var player := _own_player()
	var s := DirectorSystem.ensure_state(world)
	s.budget = 40.0

	var outcomes := {}
	for kind in ["noisy_container", "treatment_pressure", "reload_contact", "forced_entry"]:
		outcomes[kind] = d.roll_interaction(1, kind, player.global_position, 1)
	var triggers_logged := 0
	for entry in world.pending_log:
		if entry.event_type == "director" and entry.message.begins_with("Escalation trigger"):
			triggers_logged += 1
	# Give the director a few ticks to answer.
	await get_tree().create_timer(10.0).timeout
	var answers := _count_director(world, "escalation_answer")
	# Causality: every answer row carries the trigger's kind and tick.
	var causal := true
	for entry in world.pending_log:
		if entry.event_type == "director" and entry.message.contains("escalation_answer"):
			var data = JSON.parse_string(entry.data)
			if not (data is Dictionary and data.has("trigger_tick") and data.has("kind")):
				causal = false
	var result := { "outcomes": outcomes, "triggers_logged": triggers_logged,
		"answers": answers, "causal": causal, "audit": d.audit() }
	print("DIRECTORESC " + JSON.stringify(result))
	SimClock.close_world()
	var all_escalated := true
	for kind in outcomes:
		if outcomes[kind] != "escalation":
			all_escalated = false
	_quit(0 if all_escalated and triggers_logged == 4 and answers >= 1 and causal \
		and result.audit.identity_holds else 1)


## --director-audit: the deniability pass over a played session's database.
## Every director-caused world event must be expressible as normal
## simulation behavior: attributed noises carry standard magnitudes and a
## same-tick world-voice log row; horde redirects answer real player noises
## within sense radius; nothing spawns, nothing teleports, identity exact.
func _director_audit(db_path: String) -> void:
	var db := SimDB.new()
	if not db.open(db_path):
		_quit(1)
		return
	var moves := db.rows("SELECT tick, message, data FROM event_log WHERE event_type='director' AND message LIKE 'Director move%' ORDER BY id")
	var noise_rows := db.rows("SELECT tick, message FROM event_log WHERE event_type='noise' ORDER BY id")
	var violations := []
	var telegraph_regions := {}   # audited structurally in the sim test; here we check expressions
	var hard_moves := 0
	var soft_moves := 0
	var grace_moves := 0
	for row in moves:
		var data = JSON.parse_string(str(row.data))
		if not (data is Dictionary):
			violations.append("unparseable data at tick %d" % int(row.tick))
			continue
		match str(data.get("class", "")):
			"soft": soft_moves += 1
			"hard": hard_moves += 1
			"grace": grace_moves += 1
		match str(data.get("move", "")):
			"group_commotion", "distant_gunshot":
				# The attributed noise must exist as a same-tick world-voice
				# noise row (forced entry / gunshot formats).
				var found := false
				for n in noise_rows:
					if int(n.tick) == int(row.tick) and (str(n.message).contains("forced entry")
							or str(n.message).contains("gunshot")):
						found = true
				if not found:
					violations.append("unattributed noise move at tick %d" % int(row.tick))
			"horde_redirect", "escalation_answer":
				# Must answer a real, recent player-caused noise.
				var noise_tick := int(data.get("noise_tick", data.get("trigger_tick", -1)))
				if noise_tick < 0 or int(row.tick) - noise_tick > 200:
					if not data.has("expressed"):   # spawn_bias fallback carries no noise
						violations.append("hard move without recent cause at tick %d" % int(row.tick))
	# Conservation: the world after direction still balances exactly.
	var totals := db.rows("SELECT (SELECT COALESCE(SUM(zombie_density),0) FROM regions) + (SELECT COALESCE(SUM(size),0) FROM hordes) + (SELECT COALESCE(SUM(drifters),0) FROM noise_events) AS abstract, (SELECT initial_zombies FROM world_state) AS initial, (SELECT zombies_killed FROM world_state) AS killed")
	var identity: bool = absf(float(totals[0].initial) - float(totals[0].killed) - float(totals[0].abstract)) < 0.01
	db.close()
	var result := { "moves": moves.size(), "soft": soft_moves, "hard": hard_moves,
		"grace": grace_moves, "violations": violations, "identity_holds": identity }
	print("DIRECTORAUDIT " + JSON.stringify(result))
	_quit(0 if violations.is_empty() and identity else 1)


# ------------------------------------------------------- milestone 3 modes

func _streamer() -> StreamingManager:
	var scene := get_tree().current_scene
	if scene == null:
		return null
	return scene.get_node_or_null("Streamer")


func _parse_vec2(text: String) -> Vector2:
	var parts := text.split(",")
	return Vector2(float(parts[0]), float(parts[1]))


## --host-town --db=P [--spawn=x,z] [--bot-walk=x,z,x,z...] [--quit-after=S]
##             [--screenshot=P --after=S] — hosts the streaming town.
func _host_town(db_path: String) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	if _opts.has("spawn"):
		var s := _parse_vec2(_opts["spawn"])
		Net.spawn_hints[1] = Vector3(s.x, 0.3, s.y)
	Net.bot_mode = _opts.has("bot") or _opts.has("bot-walk")
	if Net.host_town() != OK:
		_quit(1)
		return
	get_tree().change_scene_to_file("res://scenes/town.tscn")
	SimClock.set_speed(SimClock.Speed.NORMAL)
	await get_tree().create_timer(1.5).timeout
	if _opts.has("bot-walk"):
		var player := get_tree().current_scene.get_node_or_null("Players/1")
		if player != null:
			var raw := (_opts["bot-walk"] as String).split(",")
			var waypoints := []
			for i in range(0, raw.size() - 1, 2):
				waypoints.append(Vector3(float(raw[i]), 0.3, float(raw[i + 1])))
			player.bot_waypoints = waypoints
	if _opts.has("ping"):
		await get_tree().create_timer(3.0).timeout
		var ping_id := int(_opts["ping"])
		get_tree().current_scene.ping_building(ping_id)
		var me := get_tree().current_scene.get_node_or_null("Players/1")
		if me != null and SimClock.world != null and SimClock.world.buildings.has(ping_id):
			var pb: Dictionary = SimClock.world.buildings[ping_id]
			var to_target: Vector3 = Vector3(pb.x, 0, pb.y) - me.global_position
			me.rotation.y = atan2(-to_target.x, -to_target.z)
		if _opts.has("show-map"):
			get_tree().current_scene.show_map(true)
	if _opts.has("screenshot"):
		await _take_screenshot(float(_opts.get("after", "6")), _opts["screenshot"])
	if _opts.has("self-down-after"):
		# MP revive acceptance: the host player goes down on cue.
		await get_tree().create_timer(float(_opts["self-down-after"])).timeout
		var dd := _director()
		if dd != null:
			dd._go_down(1)
			print("CliRunner: host self-downed for revive test")
	if _opts.has("loot-nearby"):
		# The host player loots too (two-district acceptance: both instances
		# drain the one database simultaneously).
		await get_tree().create_timer(12.0).timeout
		var me := get_tree().current_scene.get_node_or_null("Players/1")
		var best_cid := -1
		var best_d := 1e18
		for bid in SimClock.world.buildings:
			var bb: Dictionary = SimClock.world.buildings[bid]
			var d: float = Vector2(bb.x - me.global_position.x, bb.y - me.global_position.z).length()
			if d < best_d:
				for cid in bb.container_ids:
					if not SimClock.world.containers[cid].items.is_empty():
						best_d = d
						best_cid = cid
						break
		if best_cid != -1:
			var item_id: int = SimClock.world.containers[best_cid].items.keys()[0]
			Net.request_take(best_cid, item_id, 1)
			print("HOSTLOOT container=%d item=%d" % [best_cid, item_id])
	if _opts.has("quit-after"):
		var deadline := Time.get_ticks_msec() + int(float(_opts["quit-after"]) * 1000.0)
		while Time.get_ticks_msec() < deadline:
			await get_tree().create_timer(5.0).timeout
			var s := _streamer()
			var body := get_tree().current_scene.get_node_or_null("Players/1")
			if s != null and body != null:
				print("CliRunner: pos=(%.0f, %.0f) %s" % [body.global_position.x,
					body.global_position.z, JSON.stringify(s.stats)])
		var final := _streamer()
		if final != null:
			print("TOWNSTATS " + JSON.stringify(final.stats))
		var d := _director()
		if d != null:
			var zstats: Dictionary = d.stats.duplicate()
			zstats["chase_targets"] = d.chase_targets
			zstats["audit"] = d.audit()
			print("ZSTATS " + JSON.stringify(zstats))
		print("CliRunner: town host shutting down at tick %d" % SimClock.world.current_tick)
		_quit(0 if _flush_and_close() else 1)


## --town-walk-test --db=P --from=x,z --to=x,z [--quit-after=S]
## The acceptance walk: bot sprints the route while streaming stats collect;
## exits non-zero if any building was late or assembly blew the budget hard.
func _town_walk_test(db_path: String) -> void:
	var from := _parse_vec2(_opts.get("from", "1650,1650"))
	var to := _parse_vec2(_opts.get("to", "450,450"))
	_opts["spawn"] = "%f,%f" % [from.x, from.y]
	Net.no_zombies = _opts.has("no-zombies")
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	Net.spawn_hints[1] = Vector3(from.x, 0.3, from.y)
	Net.bot_mode = true
	if Net.host_town() != OK:
		_quit(1)
		return
	get_tree().change_scene_to_file("res://scenes/town.tscn")
	SimClock.set_speed(SimClock.Speed.NORMAL)
	await get_tree().create_timer(2.0).timeout
	var player := get_tree().current_scene.get_node_or_null("Players/1")
	if player == null:
		_quit(1)
		return
	player.bot_waypoints = [Vector3(to.x, 0.3, to.y)]
	var timeout := float(_opts.get("quit-after", "420"))
	var deadline := Time.get_ticks_msec() + int(timeout * 1000.0)
	while Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(5.0).timeout
		var s := _streamer()
		print("CliRunner: pos=(%.2f, %.2f, %.2f) wp=%d full=%d proxy=%d queue=%d asm_worst=%.2f" %
			[player.global_position.x, player.global_position.y, player.global_position.z,
			player.bot_waypoints.size(), s.stats.full, s.stats.proxy, s.stats.queue, s.stats.asm_worst_ms])
		if player.bot_waypoints.is_empty():
			break
	var s := _streamer()
	var result: Dictionary = s.stats.duplicate()
	result["arrived"] = player.bot_waypoints.is_empty()
	result["end_pos"] = [player.global_position.x, player.global_position.z]
	print("WALKTEST " + JSON.stringify(result))
	SimClock.close_world()
	var ok: bool = result.arrived and result.late_assemblies == 0
	_quit(0 if ok else 1)


## --town-door-test=BID --db=P — open a door, stream the building out by
## walking away, return, verify the door is still open (database round-trip).
func _town_door_test(db_path: String, building_id: int) -> void:
	if not SimClock.load_world(db_path):
		_quit(1)
		return
	var b: Dictionary = SimClock.world.buildings.get(building_id, {})
	if b.is_empty():
		print(JSON.stringify({ "error": "no such building" }))
		_quit(1)
		return
	Net.no_zombies = _opts.has("no-zombies")
	var near := Vector3(b.x + 14.0, 0.3, b.y + 14.0)
	Net.spawn_hints[1] = near
	if Net.host_town() != OK:
		_quit(1)
		return
	get_tree().change_scene_to_file("res://scenes/town.tscn")
	SimClock.set_speed(SimClock.Speed.NORMAL)
	await get_tree().create_timer(2.0).timeout
	var result := { "building": building_id, "assembled": false, "initial_open": null,
		"set_open": false, "streamed_out": false, "reassembled": false, "door_open_after": null }

	var ok := await _wait_full(building_id, 30.0)
	result.assembled = ok
	if ok:
		var door := _streamer().door_node(building_id, 0)
		result.initial_open = door.is_open
		# Host path applies synchronously (db write + local signal in the same
		# call) — awaiting the signal here would deadlock, it already fired.
		Net.request_toggle_door(building_id, 0, true)
		await get_tree().create_timer(0.2).timeout
		result.set_open = _streamer().door_node(building_id, 0).is_open

		# Walk far enough that the building streams out.
		var player := get_tree().current_scene.get_node_or_null("Players/1")
		player.position = Vector3(b.x + 300.0, 0.3, b.y + 300.0)
		var waited := 0.0
		while _streamer().records[building_id].state != StreamingManager.STATE_NONE and waited < 20.0:
			await get_tree().create_timer(0.5).timeout
			waited += 0.5
		result.streamed_out = _streamer().records[building_id].state == StreamingManager.STATE_NONE

		# Return; the rebuilt door must come back open from the database.
		player.position = near
		result.reassembled = await _wait_full(building_id, 30.0)
		if result.reassembled:
			result.door_open_after = _streamer().door_node(building_id, 0).is_open

	print(JSON.stringify(result))
	SimClock.close_world()
	_quit(0 if result.get("door_open_after", false) == true and result.streamed_out else 1)


func _wait_full(building_id: int, timeout: float) -> bool:
	var waited := 0.0
	while waited < timeout:
		var s := _streamer()
		if s != null and s.is_full(building_id):
			return true
		await get_tree().create_timer(0.5).timeout
		waited += 0.5
	return false


## --join-town=IP [--spawn=x,z] [--loot] [--check-door=BID] [--goto=x,z]
##               [--hash-check=BID] [--watch=S] [--screenshot=P --after=S]
func _join_town(ip: String) -> void:
	var stats := { "town": false, "scene": "", "own_player": false, "remote_players": 0,
		"manifests": 0, "full_buildings": 0, "loot": {}, "door_check": null,
		"goto_full": -1, "hash_match": null }
	if _opts.has("spawn"):
		var s := _parse_vec2(_opts["spawn"])
		Net.pending_spawn_hint = Vector3(s.x, 0.3, s.y)
	Net.join(ip)
	var waited := 0.0
	while Net.mode != "town" and waited < 12.0:
		await get_tree().create_timer(0.4).timeout
		waited += 0.4
	stats.town = Net.mode == "town"
	if not stats.town:
		print(JSON.stringify(stats))
		_quit(2)
		return
	await get_tree().create_timer(float(_opts.get("watch", "10"))).timeout

	var scene := get_tree().current_scene
	stats.scene = scene.name
	var players := scene.get_node_or_null("Players")
	if players != null:
		stats.own_player = players.has_node(str(multiplayer.get_unique_id()))
		for child in players.get_children():
			if child.name != str(multiplayer.get_unique_id()):
				stats.remote_players += 1
	stats.manifests = Net.building_manifests.size()
	stats.full_buildings = _streamer().stats.full

	if _opts.has("loot"):
		for bid in Net.building_manifests:
			var containers: Array = Net.building_manifests[bid].containers
			if containers.is_empty():
				continue
			Net.request_open_container(int(containers[0][0]))
			var opened = await Net.loot_opened
			var contents: Array = opened[2]
			if contents.is_empty():
				continue
			Net.request_take(int(containers[0][0]), int(contents[0][0]), 1)
			stats.loot = await Net.loot_update
			break

	if _opts.has("check-door"):
		var bid := int(_opts["check-door"])
		if await _wait_full(bid, 30.0):
			stats.door_check = _streamer().door_node(bid, 0).is_open

	# Distance validation: deliberately loot something across town; the host
	# must reject it and log a security row.
	if _opts.has("far-loot"):
		Net.request_take(int(_opts["far-loot"]), 1, 1)
		var rejected = await Net.loot_update
		stats.far_loot = { "ok": rejected.get("ok"), "reason": rejected.get("reason", "") }

	# Co-op revive: walk to the downed host and bring them back up.
	if _opts.has("revive-host"):
		var host_body = players.get_node_or_null("1")
		var own_body = players.get_node_or_null(str(multiplayer.get_unique_id()))
		if host_body != null and own_body != null:
			var waited_down := 0.0
			while host_body.get("is_downed") != true and waited_down < 30.0:
				await get_tree().create_timer(0.5).timeout
				waited_down += 0.5
			stats.saw_host_downed = host_body.get("is_downed") == true
			own_body.position = host_body.global_position + Vector3(1.2, 0, 0)
			await get_tree().create_timer(3.5).timeout   # the hold
			Net.request_revive(1)
			await get_tree().create_timer(2.0).timeout
			stats.host_revived = host_body.get("is_downed") == false

	# MP perception: this client sprints a loud loop while the host player
	# sneaks; the host reports which of us the street chased.
	if _opts.has("sprint-loop"):
		var own := players.get_node_or_null(str(multiplayer.get_unique_id()))
		if own != null:
			own.bot_speed = 6.0
			own.bot_waypoints = [own.global_position + Vector3(24, 0, 0),
				own.global_position + Vector3(24, 0, 24), own.global_position + Vector3(0, 0, 24),
				own.global_position]
			own.bot_mode = true
			await get_tree().create_timer(25.0).timeout
			stats.sprint_loop_done = true

	if _opts.has("goto"):
		var g := _parse_vec2(_opts["goto"])
		var own := players.get_node_or_null(str(multiplayer.get_unique_id()))
		own.position = Vector3(g.x, 0.3, g.y)
		await get_tree().create_timer(12.0).timeout
		stats.goto_full = _streamer().stats.full

	if _opts.has("hash-check"):
		var bid := int(_opts["hash-check"])
		if await _wait_full(bid, 30.0):
			var local_hash: String = _streamer().records[bid].plan_result.report.hash
			Net.request_plan_hash(bid)
			var reply = await Net.plan_hash_received
			stats.hash_match = { "building": bid, "local": local_hash, "host": reply[1],
				"match": local_hash == reply[1] }

	if _opts.has("screenshot"):
		await _take_screenshot(float(_opts.get("after", "1")), _opts["screenshot"])
	print(JSON.stringify(stats))
	_quit(0)
