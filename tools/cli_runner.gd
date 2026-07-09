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
	var totals := {}
	for row in db.rows("SELECT i.name AS name, SUM(q.quantity) AS total FROM (" +
			"SELECT item_id, quantity FROM container_items UNION ALL " +
			"SELECT item_id, quantity FROM group_inventory UNION ALL " +
			"SELECT item_id, quantity FROM player_inventory) q " +
			"JOIN item_catalog i ON i.id = q.item_id GROUP BY i.name ORDER BY i.name"):
		totals[row.name] = int(row.total)
	db.close()
	print(JSON.stringify(totals))
	_quit(0)


func _dump_hash(db_path: String) -> void:
	var db := SimDB.new()
	if not db.open(db_path):
		_quit(1)
		return
	db.exec("CREATE TABLE IF NOT EXISTS player_inventory (player_id INTEGER NOT NULL, item_id INTEGER NOT NULL, quantity INTEGER NOT NULL, PRIMARY KEY (player_id, item_id))")
	db.exec("CREATE TABLE IF NOT EXISTS door_states (building_id INTEGER NOT NULL, door_index INTEGER NOT NULL, open INTEGER NOT NULL, PRIMARY KEY (building_id, door_index))")
	var table_order := {
		"world_state": "id", "regions": "id", "buildings": "id", "containers": "id",
		"item_catalog": "id", "container_items": "container_id, item_id",
		"npc_groups": "id", "group_inventory": "group_id, item_id",
		"noise_events": "id", "hordes": "id", "event_log": "id",
		"player_inventory": "player_id, item_id",
		"door_states": "building_id, door_index",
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
	Net.push_weapon_state(1, true)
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

	# One zombie grabs; struggle free.
	var zombie := _nearest_zombie(player.global_position)
	if zombie != null:
		zombie.global_position = player.global_position + Vector3(0.8, 0, 0)
		zombie.state = "chase"
		zombie._target_peer = 1
		zombie._lost_timer = 5.0   # armed chase, exactly as perception would set it
		var to_player: Vector3 = player.global_position - zombie.global_position
		zombie.rotation.y = atan2(-to_player.x, -to_player.z)
		await get_tree().create_timer(1.5).timeout
		result.grabbed = d._grabs.has(1)
		for i in 12:
			d.on_struggle(1)
			await get_tree().create_timer(0.05).timeout
		result.freed = not d._grabs.has(1)

	# Three latch: down. Then shorten the timeout and verify respawn.
	var latched := 0
	for candidate in get_tree().current_scene.get_node("Zombies").get_children():
		if candidate.state != "dead" and latched < 3:
			candidate.global_position = player.global_position + Vector3(0.7 * (latched + 1) - 1.4, 0, 0.6)
			if d.try_grab(candidate, 1):
				latched += 1
	result.downed = d.is_downed(1)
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
	# Creep to just outside the building's front wall and wait, listening.
	var rec: Dictionary = streamer.records[target_bid]
	var size: Array = rec.plan_result.report.size
	player.bot_crouch = true
	player.bot_waypoints = [Vector3(rec.pos.x, 0.3, rec.pos.y + float(size[1]) + 3.0)]
	await get_tree().create_timer(25.0).timeout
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
		if zombie.state == "dead":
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
