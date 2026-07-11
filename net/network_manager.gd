extends Node
## Autoload "Net" — the multiplayer scaffold. Host-authoritative from commit
## one: the host runs the sim (see SimClock), validates every world-state
## request, and replicates results; clients only ever receive state.
##
## Session modes: "map" (M1 debug map), "house" (M2 single building),
## "town" (M3 streaming town). The pattern never changes: host answers itself
## directly, clients go through validated RPC round-trips, results come back
## through one signal, and no client path writes world state.
##
## ENetMultiplayerPeer for now; Steam networking is a much later milestone.

const DEFAULT_PORT := 7777
const MAX_CLIENTS := 8

signal hosting_started
signal join_succeeded          # connected + received the static world (map mode)
signal join_failed(reason: String)
signal peer_count_changed(count: int)
signal inspect_result(text: String)
signal snapshot_applied
# House/town: the physical world's replication surface.
signal manifest_received                        # client got the single-house manifest
signal town_received                            # client got the town session
signal client_scene_ready(peer_id: int)         # host: a client's active scene is loaded
signal building_manifest_received(building_id: int)
signal loot_opened(container_id: int, label: String, contents: Array, carry: float, carry_max: float)
signal loot_update(result: Dictionary)
signal door_toggled(building_id: int, door_index: int, open: bool)
signal ready_set_changed

## The one and only source the debug map / town map renders from, everywhere.
var world_view := WorldView.new()

var mode := "map"              # "map" | "house" | "town"
var house_manifest := {}       # house mode: the single building
var town_seed := 0             # town mode (clients need it for env generation)
var building_manifests := {}   # client cache: bid -> manifest (doors kept live)
var bot_mode := false          # CLI: host player auto-walks for MP acceptance
var no_zombies := false        # CLI/dev: town session without the ZombieDirector
var spawn_hints := {}          # host: peer -> Vector3 requested spawn
var pending_spawn_hint := Vector3.INF  # client: hint to send with scene-ready

## Peers whose active scene is loaded. Player synchronizers gate visibility on
## this so nothing syncs toward a peer that can't resolve the node path yet
## (early sends poison the scene cache and the pairing never recovers).
var ready_peers := {}
## Host: per-peer set of buildings the peer has FULLY assembled. Door state
## sync is targeted through this — a client never receives building sync data
## for geometry it hasn't finished building (per-building readiness handshake).
var peer_building_ready := {}

var _snapshot_timer: Timer


func _ready() -> void:
	_snapshot_timer = Timer.new()
	_snapshot_timer.wait_time = 0.5
	_snapshot_timer.timeout.connect(_broadcast_snapshot)
	add_child(_snapshot_timer)
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connection_failed.connect(func():
		reset()
		join_failed.emit("Connection failed."))
	multiplayer.server_disconnected.connect(func():
		reset()
		join_failed.emit("Host disconnected."))


func is_authority() -> bool:
	return multiplayer.is_server()


func get_peer_count() -> int:
	if multiplayer.multiplayer_peer == null:
		return 0
	return multiplayer.get_peers().size()


func host(port := DEFAULT_PORT) -> Error:
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_server(port, MAX_CLIENTS)
	if err != OK:
		push_error("Net: failed to host on port %d (%s)" % [port, error_string(err)])
		return err
	multiplayer.multiplayer_peer = peer
	ready_peers = { 1: true }
	ready_set_changed.emit()
	_snapshot_timer.wait_time = float(SimClock.world.p("snapshot_interval")) if SimClock.world else 0.5
	_snapshot_timer.start()
	# The host feeds its own WorldView through the same snapshot pipeline.
	world_view.apply_static(SimClock.world.static_snapshot())
	hosting_started.emit()
	print("Net: hosting on port %d" % port)
	return OK


func join(ip: String, port := DEFAULT_PORT) -> Error:
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_client(ip, port)
	if err != OK:
		join_failed.emit("Could not start client (%s)." % error_string(err))
		return err
	multiplayer.multiplayer_peer = peer
	print("Net: joining %s:%d ..." % [ip, port])
	return OK


## M2 mode: a session around one assembled building.
func host_house(building_id: int, port := DEFAULT_PORT) -> Error:
	if SimClock.world == null:
		return ERR_UNCONFIGURED
	house_manifest = SimClock.world.assembly_manifest(building_id)
	if house_manifest.is_empty():
		return ERR_DOES_NOT_EXIST
	mode = "house"
	return host(port)


## M3 mode: the streaming town.
func host_town(port := DEFAULT_PORT) -> Error:
	if SimClock.world == null:
		return ERR_UNCONFIGURED
	mode = "town"
	town_seed = SimClock.world.world_seed
	return host(port)


func reset() -> void:
	_snapshot_timer.stop()
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = null
	world_view = WorldView.new()
	mode = "map"
	house_manifest = {}
	building_manifests = {}
	town_seed = 0
	bot_mode = false
	ready_peers = {}
	peer_building_ready = {}
	spawn_hints = {}


## Works identically on host and client: host answers locally, client asks the
## host over RPC. Result arrives via the inspect_result signal either way.
func inspect(kind: String, id: int) -> void:
	if is_authority():
		if SimClock.world != null:
			inspect_result.emit(SimClock.world.report(kind, id))
	else:
		_rpc_request_inspect.rpc_id(1, kind, id)


# ------------------------------------------------------------------- internals

func _on_peer_connected(peer_id: int) -> void:
	peer_count_changed.emit(get_peer_count())
	if not is_authority() or SimClock.world == null:
		return
	match mode:
		"house":
			_rpc_receive_manifest.rpc_id(peer_id, house_manifest)
		"town":
			_rpc_receive_town.rpc_id(peer_id, SimClock.world.static_snapshot(), town_seed)
		_:
			_rpc_receive_static.rpc_id(peer_id, SimClock.world.static_snapshot())


func _on_peer_disconnected(peer_id: int) -> void:
	peer_count_changed.emit(get_peer_count())
	ready_peers.erase(peer_id)
	peer_building_ready.erase(peer_id)
	spawn_hints.erase(peer_id)


func _broadcast_snapshot() -> void:
	if not is_authority() or SimClock.world == null:
		return
	var snap := SimClock.world.snapshot()
	world_view.apply_snapshot(snap)   # host's own view, same pipeline
	snapshot_applied.emit()
	if get_peer_count() > 0:
		_rpc_receive_snapshot.rpc(snap)


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_static(data: Dictionary) -> void:
	capture("receive_static", [data])
	world_view.apply_static(data)
	join_succeeded.emit()


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_town(data: Dictionary, seed_value: int) -> void:
	capture("receive_town", [data, seed_value])
	world_view.apply_static(data)
	town_seed = seed_value
	mode = "town"
	town_received.emit()


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_snapshot(data: Dictionary) -> void:
	capture("receive_snapshot", [data])
	world_view.apply_snapshot(data)
	snapshot_applied.emit()


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_inspect(kind: String, id: int) -> void:
	if not is_authority() or SimClock.world == null:
		return
	_rpc_receive_inspect.rpc_id(multiplayer.get_remote_sender_id(), SimClock.world.report(kind, id))


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_inspect(text: String) -> void:
	capture("receive_inspect", [text])
	inspect_result.emit(text)


# ------------------------------------------------ players and scene readiness

## player_id: host player is 1, clients use their session peer id for now.
func player_id_for(peer: int) -> int:
	return peer


## Client: my active scene is loaded; spawn me (optionally near `hint`).
func notify_scene_ready(hint := Vector3.INF) -> void:
	_rpc_scene_ready.rpc_id(1, hint)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_scene_ready(hint: Vector3) -> void:
	if not is_authority():
		return
	var sender := multiplayer.get_remote_sender_id()
	if hint != Vector3.INF:
		spawn_hints[sender] = hint
	ready_peers[sender] = true
	ready_set_changed.emit()
	_rpc_ready_set.rpc(ready_peers.keys())
	client_scene_ready.emit(sender)


@rpc("authority", "call_remote", "reliable")
func _rpc_ready_set(peers: Array) -> void:
	capture("ready_set", [peers])
	ready_peers.clear()
	for peer in peers:
		ready_peers[int(peer)] = true
	ready_set_changed.emit()


# ------------------------------------------- building manifests (town mode)

## Host (called by its StreamingManager): a building entered `peer`'s bubble.
func send_building_enter(peer: int, building_id: int) -> void:
	if SimClock.world == null:
		return
	_rpc_building_enter.rpc_id(peer, SimClock.world.assembly_manifest(building_id))


## Host: a building left `peer`'s bubble; its readiness is withdrawn with it.
func send_building_exit(peer: int, building_id: int) -> void:
	if peer_building_ready.has(peer):
		peer_building_ready[peer].erase(building_id)
	_rpc_building_exit.rpc_id(peer, building_id)


## Client: safety net when sprinting outruns the manifest stream.
func request_building_manifest(building_id: int) -> void:
	if not is_authority():
		_rpc_request_manifest.rpc_id(1, building_id)


## Client: my copy of this building finished assembling — building-scoped
## sync (doors) may now flow to me.
func notify_building_ready(building_id: int) -> void:
	if is_authority():
		return
	_rpc_building_ready.rpc_id(1, building_id)


@rpc("authority", "call_remote", "reliable")
func _rpc_building_enter(manifest: Dictionary) -> void:
	capture("building_enter", [manifest])
	if manifest.is_empty():
		return
	var bid := int(manifest.building_id)
	building_manifests[bid] = manifest
	building_manifest_received.emit(bid)


@rpc("authority", "call_remote", "reliable")
func _rpc_building_exit(building_id: int) -> void:
	capture("building_exit", [building_id])
	building_manifests.erase(building_id)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_manifest(building_id: int) -> void:
	if not is_authority() or SimClock.world == null:
		return
	_rpc_building_enter.rpc_id(multiplayer.get_remote_sender_id(),
		SimClock.world.assembly_manifest(building_id))


@rpc("any_peer", "call_remote", "reliable")
func _rpc_building_ready(building_id: int) -> void:
	if not is_authority():
		return
	var sender := multiplayer.get_remote_sender_id()
	if not peer_building_ready.has(sender):
		peer_building_ready[sender] = {}
	peer_building_ready[sender][building_id] = true


# --------------------------------------------------------- looting and doors

func container_label(container_id: int) -> String:
	var sources := [house_manifest]
	for bid in building_manifests:
		sources.append(building_manifests[bid])
	for manifest in sources:
		for entry in manifest.get("containers", []):
			if int(entry[0]) == container_id:
				return str(entry[1]).replace("_", " ")
	return "container"


func request_open_container(container_id: int) -> void:
	if is_authority():
		if SimClock.world == null:
			return
		if _director() != null:
			_director().on_container_opened(1, container_id)
		loot_opened.emit(container_id, container_label(container_id),
			SimClock.world.container_contents(container_id),
			SimClock.world.player_carry_weight(1), float(SimClock.world.p("player_carry_weight")))
	else:
		_rpc_request_open.rpc_id(1, container_id)


func request_take(container_id: int, item_id: int, qty: int) -> void:
	if is_authority():
		if SimClock.world == null:
			return
		loot_update.emit(SimClock.world.player_take(1, container_id, item_id, qty))
		push_weapon_state(1, _has_crowbar(1), _has_pistol(1))
	else:
		_rpc_request_take.rpc_id(1, container_id, item_id, qty)


func _has_crowbar(player_id: int) -> bool:
	if SimClock.world == null:
		return false
	for item_id in SimClock.world.player_inventory(player_id):
		var item_name: String = SimClock.world.items[item_id].name
		if item_name == "crowbar" or item_name == "machete":
			return true
	return false


func _has_pistol(player_id: int) -> bool:
	if SimClock.world == null:
		return false
	var pistol_id: int = SimClock.world.item_id_by_name("pistol")
	return SimClock.world.player_inventory(player_id).get(pistol_id, 0) > 0


## Doors carry an ABSOLUTE target state: the requester derives it from its own
## assembled geometry, the host stores it in the database and fans it out only
## to peers whose copy of that building is assembly-ready.
func request_toggle_door(building_id: int, door_index: int, open: bool) -> void:
	if is_authority():
		_set_door(building_id, door_index, open, 1)
	else:
		_rpc_request_door.rpc_id(1, building_id, door_index, open)


func _set_door(building_id: int, door_index: int, open: bool, opener_peer := 1) -> void:
	if SimClock.world == null:
		return
	SimClock.world.set_door_state(building_id, door_index, open)
	# Forced entry (M7): opening a barricaded building's door is a risky
	# interaction — the director rolls it where scenario truth is known.
	if open and _director() != null:
		_director().on_door_opened(opener_peer, building_id)
	door_toggled.emit(building_id, door_index, open)
	for peer in multiplayer.get_peers():
		var ready: bool = peer_building_ready.get(peer, {}).has(building_id) \
			or (mode == "house" and ready_peers.has(peer))
		if ready:
			_rpc_door_state.rpc_id(peer, building_id, door_index, open)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_open(container_id: int) -> void:
	if not is_authority() or SimClock.world == null:
		return
	var sender := multiplayer.get_remote_sender_id()
	if SimClock.world.containers.has(container_id) \
			and not _sender_in_range_of_building(sender, SimClock.world.containers[container_id].building_id):
		return
	if _director() != null:
		_director().on_container_opened(sender, container_id)
	_rpc_receive_open.rpc_id(sender, container_id,
		SimClock.world.container_contents(container_id),
		SimClock.world.player_carry_weight(player_id_for(sender)),
		float(SimClock.world.p("player_carry_weight")))


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_open(container_id: int, contents: Array, carry: float, carry_max: float) -> void:
	capture("receive_open", [container_id, contents, carry, carry_max])
	loot_opened.emit(container_id, container_label(container_id), contents, carry, carry_max)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_take(container_id: int, item_id: int, qty: int) -> void:
	if not is_authority() or SimClock.world == null:
		return
	var sender := multiplayer.get_remote_sender_id()
	if SimClock.world.containers.has(container_id) \
			and not _sender_in_range_of_building(sender, SimClock.world.containers[container_id].building_id):
		_rpc_receive_take.rpc_id(sender, { "ok": false, "reason": "Too far away.",
			"container_id": container_id, "taken": 0, "contents": [], "carry": 0.0,
			"carry_max": float(SimClock.world.p("player_carry_weight")) })
		return
	var result := SimClock.world.player_take(player_id_for(sender), container_id, item_id, qty)
	_rpc_receive_take.rpc_id(sender, result)
	push_weapon_state(sender, _has_crowbar(player_id_for(sender)), _has_pistol(player_id_for(sender)))


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_take(result: Dictionary) -> void:
	capture("receive_take", [result])
	loot_update.emit(result)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_door(building_id: int, door_index: int, open: bool) -> void:
	if is_authority() and _sender_in_range_of_building(multiplayer.get_remote_sender_id(), building_id):
		_set_door(building_id, door_index, open, multiplayer.get_remote_sender_id())


@rpc("authority", "call_remote", "reliable")
func _rpc_door_state(building_id: int, door_index: int, open: bool) -> void:
	capture("door_state", [building_id, door_index, open])
	# Keep the cached manifest live so a later (re)assembly reproduces this.
	if building_manifests.has(building_id):
		building_manifests[building_id].doors[door_index] = open
	if not house_manifest.is_empty() and int(house_manifest.get("building_id", -1)) == building_id:
		house_manifest.doors[door_index] = open
	door_toggled.emit(building_id, door_index, open)


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_manifest(manifest: Dictionary) -> void:
	capture("receive_manifest", [manifest])
	house_manifest = manifest
	mode = "house"
	manifest_received.emit()


# ------------------------------------------------- Milestone 4: the dead
# Zombie bodies are host-authoritative; spawn/despawn/death travel as
# explicit RPCs (scene-ready gated), ongoing motion via per-zombie
# synchronizers. Combat and grabs follow the standing pattern: client
# requests, host validates against AUTHORITATIVE (synced) positions.

signal action_result(kind: String, flag: bool)
signal grab_state_changed(count: int, presses_left: int)
signal downed_changed(is_down: bool)
signal respawn_at(pos: Vector3)
signal heard(pings: Array)
signal weapon_state_changed(has_melee: bool, has_pistol: bool)

var has_weapon := false   # client cache for the viewmodel (melee)
var has_pistol := false   # client cache for the pistol slot

# Secrecy audit (M5 acceptance): when enabled on a CLIENT, every payload an
# authority RPC delivers to this machine is logged verbatim. The acceptance
# pass greps this log to demonstrate no infection-state data ever crosses
# the wire — symptoms only. Zero cost when disabled.
var capture_payloads := false
var captured: Array = []


func capture(kind: String, payload) -> void:
	if capture_payloads:
		captured.append("%s %s" % [kind, JSON.stringify(payload)])


func _scene_node(path: String) -> Node:
	var scene := get_tree().current_scene
	return scene.get_node_or_null(path) if scene != null else null


func _director() -> Node:
	return _scene_node("ZombieDirector")


func request_shove() -> void:
	if is_authority():
		if _director() != null:
			_director().do_shove(1)
	else:
		_rpc_request_shove.rpc_id(1)


func request_attack() -> void:
	if is_authority():
		if _director() != null:
			_director().do_attack(1)
	else:
		_rpc_request_attack.rpc_id(1)


func send_struggle() -> void:
	if is_authority():
		if _director() != null:
			_director().on_struggle(1)
	else:
		_rpc_struggle.rpc_id(1)


func request_revive(target_peer: int) -> void:
	if is_authority():
		if _director() != null:
			_director().do_revive(1, target_peer)
	else:
		_rpc_request_revive.rpc_id(1, target_peer)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_shove() -> void:
	if is_authority() and _director() != null:
		_director().do_shove(multiplayer.get_remote_sender_id())


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_attack() -> void:
	if is_authority() and _director() != null:
		_director().do_attack(multiplayer.get_remote_sender_id())


@rpc("any_peer", "call_remote", "unreliable")
func _rpc_struggle() -> void:
	if is_authority() and _director() != null:
		_director().on_struggle(multiplayer.get_remote_sender_id())


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_revive(target_peer: int) -> void:
	if is_authority() and _director() != null:
		_director().do_revive(multiplayer.get_remote_sender_id(), target_peer)


# Host → player pushes (host player short-circuits locally; departed peers
# are silently dropped — the director may still hold state for them briefly).

func _peer_alive(peer: int) -> bool:
	return multiplayer.get_peers().has(peer)


func push_action_result(peer: int, kind: String, flag: bool) -> void:
	if peer == 1:
		action_result.emit(kind, flag)
	elif _peer_alive(peer):
		_rpc_action_result.rpc_id(peer, kind, flag)


func push_grab_state(peer: int, count: int, presses_left: int) -> void:
	if peer == 1:
		grab_state_changed.emit(count, presses_left)
	elif _peer_alive(peer):
		_rpc_grab_state.rpc_id(peer, count, presses_left)


func push_downed(peer: int, is_down: bool) -> void:
	if peer == 1:
		downed_changed.emit(is_down)
	elif _peer_alive(peer):
		_rpc_downed.rpc_id(peer, is_down)


func push_respawn(peer: int, pos: Vector3) -> void:
	if peer == 1:
		respawn_at.emit(pos)
	elif _peer_alive(peer):
		_rpc_respawn.rpc_id(peer, pos)


func push_weapon_state(peer: int, melee: bool, pistol: bool) -> void:
	if peer == 1:
		has_weapon = melee
		has_pistol = pistol
		weapon_state_changed.emit(melee, pistol)
	elif _peer_alive(peer):
		_rpc_weapon_state.rpc_id(peer, melee, pistol)


func send_heard(peer: int, pings: Array) -> void:
	if peer == 1:
		heard.emit(pings)
	elif _peer_alive(peer):
		_rpc_heard.rpc_id(peer, pings)


@rpc("authority", "call_remote", "reliable")
func _rpc_action_result(kind: String, flag: bool) -> void:
	capture("action_result", [kind, flag])
	action_result.emit(kind, flag)


@rpc("authority", "call_remote", "reliable")
func _rpc_grab_state(count: int, presses_left: int) -> void:
	capture("grab_state", [count, presses_left])
	grab_state_changed.emit(count, presses_left)


@rpc("authority", "call_remote", "reliable")
func _rpc_downed(is_down: bool) -> void:
	capture("downed", [is_down])
	downed_changed.emit(is_down)


@rpc("authority", "call_remote", "reliable")
func _rpc_respawn(pos: Vector3) -> void:
	capture("respawn", [pos])
	respawn_at.emit(pos)


@rpc("authority", "call_remote", "reliable")
func _rpc_weapon_state(melee: bool, pistol: bool) -> void:
	capture("weapon_state", [melee, pistol])
	has_weapon = melee
	has_pistol = pistol
	weapon_state_changed.emit(melee, pistol)


@rpc("authority", "call_remote", "unreliable")
func _rpc_heard(pings: Array) -> void:
	capture("heard", [pings])
	heard.emit(pings)


# Zombie body replication (host → clients).

func broadcast_zombie_spawn(data: Dictionary) -> void:
	for peer in ready_peers:
		if peer != 1:
			_rpc_zombie_spawn.rpc_id(peer, data)


func broadcast_zombie_despawn(zombie_id: int) -> void:
	for peer in ready_peers:
		if peer != 1:
			_rpc_zombie_despawn.rpc_id(peer, zombie_id)


func broadcast_zombie_dead(zombie_id: int) -> void:
	for peer in ready_peers:
		if peer != 1:
			_rpc_zombie_dead.rpc_id(peer, zombie_id)


func send_zombie_roster(peer: int, entries: Array) -> void:
	_rpc_zombie_roster.rpc_id(peer, entries)


@rpc("authority", "call_remote", "reliable")
func _rpc_zombie_spawn(data: Dictionary) -> void:
	capture("zombie_spawn", [data])
	var scene := get_tree().current_scene
	if scene != null and scene.has_method("spawn_zombie_remote"):
		scene.spawn_zombie_remote(data)


@rpc("authority", "call_remote", "reliable")
func _rpc_zombie_despawn(zombie_id: int) -> void:
	capture("zombie_despawn", [zombie_id])
	var zombie := _scene_node("Zombies/Z%d" % zombie_id)
	if zombie != null:
		zombie.queue_free()


@rpc("authority", "call_remote", "reliable")
func _rpc_zombie_dead(zombie_id: int) -> void:
	capture("zombie_dead", [zombie_id])
	var zombie := _scene_node("Zombies/Z%d" % zombie_id)
	if zombie != null:
		zombie.play_death_remote()


@rpc("authority", "call_remote", "reliable")
func _rpc_zombie_roster(entries: Array) -> void:
	capture("zombie_roster", [entries])
	var scene := get_tree().current_scene
	if scene != null and scene.has_method("spawn_zombie_remote"):
		for data in entries:
			scene.spawn_zombie_remote(data)


# Distance validation (M3 bite-list item, closed now that distance == danger).

func _sender_in_range_of_building(sender: int, building_id: int) -> bool:
	if mode == "house":
		return true   # M2 scene: the one building sits at the origin, not at db coords
	if SimClock.world == null or not SimClock.world.buildings.has(building_id):
		return false
	var body := _scene_node("Players/%d" % sender)
	if body == null:
		return false
	var b: Dictionary = SimClock.world.buildings[building_id]
	var limit: float = float(SimClock.world.p("interact_range_check"))
	var ok: bool = Vector2(body.global_position.x, body.global_position.z) \
		.distance_to(Vector2(b.x, b.y)) <= limit
	if not ok:
		SimClock.world.log_event("security", "Rejected out-of-range interaction from survivor %d (building %d)." %
			[player_id_for(sender), building_id])
	return ok


# ------------------------------------------------- Milestone 5: the body
# Condition effects, impressions, appearance, treatment, firearms. The
# pattern is unchanged: clients request, the host resolves against its own
# truth, results come back as symptoms. THE SECRECY LAW LIVES HERE TOO:
# nothing in this section carries infection state — the payloads are the
# outputs of BodySystem.effects/appearance/examine_text, which speak only in
# what a body could observe about itself or another.

signal impression(text: String)                       # short diegetic line, owner only
signal stumble_pushed(dir: Vector3)                   # camera jolt on shove-off
signal body_state_changed(fx: Dictionary)             # owner's effect multipliers
signal appearance_changed(peer: int, look: Dictionary)  # visible-body symptoms, everyone
signal examine_result(text: String)                   # self-examine prose
signal treat_result(result: Dictionary)               # treater's outcome


func push_impression(peer: int, text: String) -> void:
	if peer == 1:
		impression.emit(text)
	elif _peer_alive(peer):
		_rpc_impression.rpc_id(peer, text)


func push_stumble(peer: int, dir: Vector3) -> void:
	if peer == 1:
		stumble_pushed.emit(dir)
	elif _peer_alive(peer):
		_rpc_stumble.rpc_id(peer, dir)


func push_body_state(peer: int, fx: Dictionary) -> void:
	if peer == 1:
		body_state_changed.emit(fx)
	elif _peer_alive(peer):
		_rpc_body_state.rpc_id(peer, fx)


## The visible body is public: sweat, pallor, limps, stumbles replicate to
## every ready peer so co-op suspicion works with no UI disclosure.
func broadcast_appearance(body_peer: int, look: Dictionary) -> void:
	appearance_changed.emit(body_peer, look)
	for peer in ready_peers:
		if peer != 1 and _peer_alive(peer):
			_rpc_appearance.rpc_id(peer, body_peer, look)


func request_treat(target_peer: int, item_name: String) -> void:
	if is_authority():
		if _director() != null:
			_director().do_treat(1, target_peer, item_name)
	else:
		_rpc_request_treat.rpc_id(1, target_peer, item_name)


func request_examine() -> void:
	if is_authority():
		if SimClock.world != null:
			examine_result.emit(BodySystem.examine_text(SimClock.world, 1))
	else:
		_rpc_request_examine.rpc_id(1)


func request_amputate(target_peer: int, location: String) -> void:
	if is_authority():
		if _director() != null:
			_director().do_amputate(1, target_peer, location)
	else:
		_rpc_request_amputate.rpc_id(1, target_peer, location)


func request_shoot() -> void:
	if is_authority():
		if _director() != null:
			_director().do_shoot(1)
	else:
		_rpc_request_shoot.rpc_id(1)


func request_reload() -> void:
	if is_authority():
		if _director() != null:
			_director().do_reload(1)
	else:
		_rpc_request_reload.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_treat(target_peer: int, item_name: String) -> void:
	if is_authority() and _director() != null:
		_director().do_treat(multiplayer.get_remote_sender_id(), target_peer, item_name)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_examine() -> void:
	if not is_authority() or SimClock.world == null:
		return
	var sender := multiplayer.get_remote_sender_id()
	_rpc_examine_result.rpc_id(sender, BodySystem.examine_text(SimClock.world, player_id_for(sender)))


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_amputate(target_peer: int, location: String) -> void:
	if is_authority() and _director() != null:
		_director().do_amputate(multiplayer.get_remote_sender_id(), target_peer, location)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_shoot() -> void:
	if is_authority() and _director() != null:
		_director().do_shoot(multiplayer.get_remote_sender_id())


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_reload() -> void:
	if is_authority() and _director() != null:
		_director().do_reload(multiplayer.get_remote_sender_id())


@rpc("authority", "call_remote", "reliable")
func _rpc_impression(text: String) -> void:
	capture("impression", text)
	impression.emit(text)


@rpc("authority", "call_remote", "unreliable")
func _rpc_stumble(dir: Vector3) -> void:
	capture("stumble", dir)
	stumble_pushed.emit(dir)


@rpc("authority", "call_remote", "reliable")
func _rpc_body_state(fx: Dictionary) -> void:
	capture("body_state", fx)
	body_state_changed.emit(fx)


@rpc("authority", "call_remote", "reliable")
func _rpc_appearance(body_peer: int, look: Dictionary) -> void:
	capture("appearance", [body_peer, look])
	appearance_changed.emit(body_peer, look)


@rpc("authority", "call_remote", "reliable")
func _rpc_examine_result(text: String) -> void:
	capture("examine", text)
	examine_result.emit(text)


@rpc("authority", "call_remote", "reliable")
func _rpc_treat_result(result: Dictionary) -> void:
	capture("treat_result", result)
	treat_result.emit(result)


func push_treat_result(peer: int, result: Dictionary) -> void:
	if peer == 1:
		treat_result.emit(result)
	elif _peer_alive(peer):
		_rpc_treat_result.rpc_id(peer, result)


# ------------------------------------------------- Milestone 6: the needs
# Eat, drink, comfort, fill, rest, wake — the same pattern as ever: client
# requests, host resolves against its own truth (inventory, context, water
# schedule), feedback returns as impressions. No needs data rides any of
# these payloads; sleep state is a boolean the body wears openly.

signal sleep_state_changed(sleeping: bool)


func request_consume(kind := "auto") -> void:
	if is_authority():
		if _director() != null:
			_director().do_consume(1, kind)
	else:
		_rpc_request_consume.rpc_id(1, kind)


func request_rest(building_id := -1) -> void:
	if is_authority():
		if _director() != null:
			_director().do_rest(1, building_id)
	else:
		_rpc_request_rest.rpc_id(1, building_id)


func request_wake() -> void:
	if is_authority():
		if _director() != null:
			_director().do_wake(1)
	else:
		_rpc_request_wake.rpc_id(1)


func request_fill(building_id: int) -> void:
	if is_authority():
		if _director() != null:
			_director().do_fill(1, building_id)
	else:
		_rpc_request_fill.rpc_id(1, building_id)


func push_sleep_state(peer: int, sleeping: bool) -> void:
	if peer == 1:
		sleep_state_changed.emit(sleeping)
	elif _peer_alive(peer):
		_rpc_sleep_state.rpc_id(peer, sleeping)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_consume(kind: String) -> void:
	if is_authority() and _director() != null:
		_director().do_consume(multiplayer.get_remote_sender_id(), kind)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_rest(building_id: int) -> void:
	if not is_authority() or _director() == null:
		return
	var sender := multiplayer.get_remote_sender_id()
	if building_id != -1 and not _sender_in_range_of_building(sender, building_id):
		return
	_director().do_rest(sender, building_id)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_wake() -> void:
	if is_authority() and _director() != null:
		_director().do_wake(multiplayer.get_remote_sender_id())


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_fill(building_id: int) -> void:
	if not is_authority() or _director() == null:
		return
	var sender := multiplayer.get_remote_sender_id()
	if not _sender_in_range_of_building(sender, building_id):
		return
	_director().do_fill(sender, building_id)


@rpc("authority", "call_remote", "reliable")
func _rpc_sleep_state(sleeping: bool) -> void:
	capture("sleep_state", [sleeping])
	sleep_state_changed.emit(sleeping)


# Debug/acceptance: compare a building's deterministic plan hash across peers.
signal plan_hash_received(building_id: int, hash_text: String)


func request_plan_hash(building_id: int) -> void:
	if not is_authority():
		_rpc_request_plan_hash.rpc_id(1, building_id)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_plan_hash(building_id: int) -> void:
	if not is_authority() or SimClock.world == null:
		return
	var plan_result := BuildingAssembler.new().plan(SimClock.world.assembly_manifest(building_id))
	var hash_text: String = "" if plan_result.has("unsupported") else plan_result.report.hash
	_rpc_receive_plan_hash.rpc_id(multiplayer.get_remote_sender_id(), building_id, hash_text)


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_plan_hash(building_id: int, hash_text: String) -> void:
	capture("receive_plan_hash", [building_id, hash_text])
	plan_hash_received.emit(building_id, hash_text)
