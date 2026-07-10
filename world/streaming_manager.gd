class_name StreamingManager
extends Node
## Streams buildings in and out around players. The database is the only
## authority — everything here is a disposable view rebuilt on demand from
## assembly manifests via the deterministic BuildingAssembler plan.
##
## Per machine: streams the LOCAL player's bubble (proxy inside load radius,
## full assembly inside full radius, dissolve outside unload radius — the gap
## is hysteresis). On the host it additionally computes every client's bubble
## and sends/withdraws assembly manifests (M2's manifest pipeline generalized).
##
## Frame budget: full assembly is amortized — plan + node instantiation are
## sliced inside a per-frame usec budget, drained in distance order so the
## building you're walking at finishes first. Buildings under construction
## grow inside the tree (spreads enter-tree cost and reads as materializing).

enum { STATE_NONE, STATE_PROXY, STATE_QUEUED, STATE_BUILDING, STATE_FULL }

signal building_full(building_id: int)
signal building_dissolved(building_id: int)

var records := {}              # bid -> record dict
var queue: Array = []          # bids waiting for / undergoing full assembly
var stats := {
	"full": 0, "proxy": 0, "queue": 0,
	"asm_last_ms": 0.0, "asm_worst_ms": 0.0, "asm_over_budget": 0,
	"built_total": 0, "late_assemblies": 0, "worst_frame_ms": 0.0,
}

var _assembler := BuildingAssembler.new()
var _tuning: Dictionary
var _buildings_root: Node3D
var _is_host := false
var _players_node: Node3D
var _local_peer := 1
var _refresh_cooldown := 0.0
var _warmup := 3.0
var _peer_sets := {}           # host: peer -> {bid: true} manifests currently issued


func setup(static_buildings: Array, buildings_root: Node3D, players_node: Node3D, is_host: bool) -> void:
	_tuning = JSON.parse_string(FileAccess.get_file_as_string("res://data/worldgen_params.json")).tuning
	_buildings_root = buildings_root
	_players_node = players_node
	_is_host = is_host
	_local_peer = multiplayer.get_unique_id()
	for entry in static_buildings:
		records[int(entry[0])] = {
			"id": int(entry[0]), "type": str(entry[1]), "pos": Vector2(entry[2], entry[3]),
			"state": STATE_NONE, "proxy": null, "node": null,
			"plan_result": null, "build_state": null, "doors": {},
			"dist": INF, "unsupported": false, "late_flagged": false, "manifest_asked": 0.0,
		}


func is_full(building_id: int) -> bool:
	return records.has(building_id) and records[building_id].state == STATE_FULL


func door_node(building_id: int, door_index: int) -> Interactable:
	if not is_full(building_id):
		return null
	return records[building_id].doors.get(door_index, null)


func _process(delta: float) -> void:
	if _warmup > 0.0:
		_warmup -= delta
	elif delta * 1000.0 > stats.worst_frame_ms:
		stats.worst_frame_ms = delta * 1000.0
	_refresh_cooldown -= delta
	if _refresh_cooldown <= 0.0:
		_refresh_cooldown = 0.25
		_refresh()
	_build_tick()


# ----------------------------------------------------------- bubble logic

func _local_player_pos() -> Vector2:
	var own := _players_node.get_node_or_null(str(_local_peer))
	if own == null:
		return Vector2(-100000, -100000)
	return Vector2(own.global_position.x, own.global_position.z)


func _refresh() -> void:
	var local := _local_player_pos()
	var load_r: float = _tuning.stream_load_radius
	var unload_r: float = _tuning.stream_unload_radius
	var full_r: float = _tuning.stream_full_radius

	for bid in records:
		var rec: Dictionary = records[bid]
		rec.dist = local.distance_to(rec.pos)
		if rec.dist > unload_r:
			if rec.state != STATE_NONE:
				_dissolve(rec)
			continue
		if rec.dist <= full_r and not rec.unsupported:
			if rec.state == STATE_NONE:
				_make_proxy(rec)
			if rec.state == STATE_PROXY and _manifest_for(rec) != null:
				rec.state = STATE_QUEUED
				queue.append(bid)
			elif rec.state == STATE_PROXY and not _is_host:
				_ask_manifest(rec)
		elif rec.dist <= load_r and rec.state == STATE_NONE:
			_make_proxy(rec)
		# Acceptance instrumentation: a player this close must have a full
		# building (or an unassemblable type, which keeps its proxy).
		if rec.dist < 6.0 and rec.state != STATE_FULL and not rec.unsupported:
			if not rec.late_flagged:
				rec.late_flagged = true
				stats.late_assemblies += 1
		elif rec.dist > 20.0:
			rec.late_flagged = false

	if _is_host:
		_refresh_client_bubbles(load_r, unload_r)

	queue.sort_custom(func(a, b): return records[a].dist < records[b].dist)
	stats.queue = queue.size()


## Host only: issue/withdraw manifests per client from their synced positions.
func _refresh_client_bubbles(load_r: float, unload_r: float) -> void:
	for peer in multiplayer.get_peers():
		if not _peer_sets.has(peer):
			_peer_sets[peer] = {}
		var body := _players_node.get_node_or_null(str(peer))
		if body == null:
			continue
		var pos := Vector2(body.global_position.x, body.global_position.z)
		var issued: Dictionary = _peer_sets[peer]
		for bid in records:
			var d: float = pos.distance_to(records[bid].pos)
			if d <= load_r and not issued.has(bid):
				issued[bid] = true
				Net.send_building_enter(peer, bid)
			elif d > unload_r and issued.has(bid):
				issued.erase(bid)
				Net.send_building_exit(peer, bid)
	for peer in _peer_sets.keys():
		if not multiplayer.get_peers().has(peer):
			_peer_sets.erase(peer)


func _manifest_for(rec: Dictionary):
	if _is_host:
		return SimClock.world.assembly_manifest(rec.id) if SimClock.world != null else null
	return Net.building_manifests.get(rec.id, null)


func _ask_manifest(rec: Dictionary) -> void:
	var now := Time.get_ticks_msec() / 1000.0
	if now - rec.manifest_asked > 2.0:
		rec.manifest_asked = now
		Net.request_building_manifest(rec.id)


func _make_proxy(rec: Dictionary) -> void:
	rec.proxy = BuildingProxy.create(rec.type)
	rec.proxy.position = Vector3(rec.pos.x, 0, rec.pos.y)
	_buildings_root.add_child(rec.proxy)
	rec.state = STATE_PROXY
	stats.proxy += 1


func _dissolve(rec: Dictionary) -> void:
	if rec.state == STATE_PROXY:
		stats.proxy -= 1
	elif rec.state == STATE_FULL:
		stats.full -= 1
	if rec.proxy != null:
		rec.proxy.queue_free()
		rec.proxy = null
	if rec.node != null:
		rec.node.queue_free()
		rec.node = null
	if rec.build_state != null:
		if rec.build_state.root.get_parent() == null:
			rec.build_state.root.free()
		else:
			rec.build_state.root.queue_free()
		rec.build_state = null
	queue.erase(rec.id)
	# Plans cache door states from the manifest — always re-plan on re-entry.
	rec.plan_result = null
	rec.doors = {}
	rec.state = STATE_NONE
	building_dissolved.emit(rec.id)


# ------------------------------------------------------------ build loop

func _build_tick() -> void:
	if queue.is_empty():
		stats.asm_last_ms = 0.0
		return
	var budget_usec := int(float(_tuning.stream_frame_budget_ms) * 1000.0)
	var start := Time.get_ticks_usec()
	while not queue.is_empty():
		var spent := Time.get_ticks_usec() - start
		if spent >= budget_usec:
			break
		var rec: Dictionary = records[queue[0]]
		if rec.state == STATE_QUEUED:
			var manifest = _manifest_for(rec)
			if manifest == null:
				queue.pop_front()
				rec.state = STATE_PROXY
				continue
			rec.plan_result = _assembler.plan(manifest)
			if rec.plan_result.has("unsupported"):
				rec.unsupported = true
				rec.plan_result = null
				queue.pop_front()
				rec.state = STATE_PROXY   # permanent proxy (e.g. gunshop)
				continue
			rec.build_state = _assembler.begin_build(rec.plan_result)
			var size: Array = rec.plan_result.report.size
			rec.build_state.root.position = Vector3(rec.pos.x - float(size[0]), -0.1, rec.pos.y - float(size[1]))
			_buildings_root.add_child(rec.build_state.root)
			rec.state = STATE_BUILDING
		if _assembler.build_step(rec.build_state, budget_usec - (Time.get_ticks_usec() - start)):
			_finalize(rec)
			queue.pop_front()

	var frame_ms := (Time.get_ticks_usec() - start) / 1000.0
	stats.asm_last_ms = frame_ms
	if frame_ms > stats.asm_worst_ms:
		stats.asm_worst_ms = frame_ms
	if frame_ms > float(_tuning.stream_frame_budget_ms) * 1.5:
		stats.asm_over_budget += 1


func _finalize(rec: Dictionary) -> void:
	rec.node = rec.build_state.root
	rec.doors = rec.build_state.doors
	rec.build_state = null
	if rec.proxy != null:
		rec.proxy.queue_free()
		rec.proxy = null
		stats.proxy -= 1
	rec.state = STATE_FULL
	stats.full += 1
	stats.built_total += 1
	building_full.emit(rec.id)
