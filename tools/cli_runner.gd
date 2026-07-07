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
	var totals := {}
	for row in db.rows("SELECT i.name AS name, SUM(q.quantity) AS total FROM (" +
			"SELECT item_id, quantity FROM container_items UNION ALL " +
			"SELECT item_id, quantity FROM group_inventory) q " +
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
	var table_order := {
		"world_state": "id", "regions": "id", "buildings": "id", "containers": "id",
		"item_catalog": "id", "container_items": "container_id, item_id",
		"npc_groups": "id", "group_inventory": "group_id, item_id",
		"noise_events": "id", "hordes": "id", "event_log": "id",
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


func _take_screenshot(delay: float, path: String) -> void:
	await get_tree().create_timer(delay).timeout
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	image.save_png(path)
	print("CliRunner: screenshot saved to %s" % path)
