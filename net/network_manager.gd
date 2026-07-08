extends Node
## Autoload "Net" — the multiplayer scaffold. Host-authoritative from commit
## one: the host runs the sim (see SimClock) and pushes compact state
## snapshots on a timer; clients only ever receive replicated state.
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
# House mode (Milestone 2): the physical world's replication surface.
signal manifest_received                        # client got the house manifest
signal client_house_ready(peer_id: int)         # host: a client finished assembling
signal loot_opened(container_id: int, label: String, contents: Array, carry: float, carry_max: float)
signal loot_update(result: Dictionary)
signal door_toggled(door_id: int, open: bool)

## The one and only source the debug map renders from, on host and client alike.
var world_view := WorldView.new()

## "map" = Milestone 1 debug-map session; "house" = physical house session.
var mode := "map"
var house_manifest := {}
var door_states := {}          # door_id -> open; host-authoritative runtime state
var bot_mode := false          # CLI: host player auto-walks for MP acceptance

signal ready_set_changed
## Peers whose active scene is loaded. Player synchronizers gate visibility on
## this so nothing syncs toward a peer that can't resolve the node path yet
## (early sends poison the scene cache and the pairing never recovers).
var ready_peers := {}

var _snapshot_timer: Timer


func _ready() -> void:
	_snapshot_timer = Timer.new()
	_snapshot_timer.wait_time = 0.5
	_snapshot_timer.timeout.connect(_broadcast_snapshot)
	add_child(_snapshot_timer)
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(func(_id): peer_count_changed.emit(get_peer_count()))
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


## Host a session around one assembled building. The manifest is the complete
## deterministic input clients need to build the same house locally.
func host_house(building_id: int, port := DEFAULT_PORT) -> Error:
	if SimClock.world == null:
		return ERR_UNCONFIGURED
	house_manifest = SimClock.world.assembly_manifest(building_id)
	if house_manifest.is_empty():
		return ERR_DOES_NOT_EXIST
	mode = "house"
	door_states = {}
	return host(port)


func reset() -> void:
	_snapshot_timer.stop()
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = null
	world_view = WorldView.new()
	mode = "map"
	house_manifest = {}
	door_states = {}
	bot_mode = false
	ready_peers = {}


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
	if mode == "house":
		_rpc_receive_manifest.rpc_id(peer_id, house_manifest, door_states)
	else:
		_rpc_receive_static.rpc_id(peer_id, SimClock.world.static_snapshot())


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
	world_view.apply_static(data)
	join_succeeded.emit()


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_snapshot(data: Dictionary) -> void:
	world_view.apply_snapshot(data)
	snapshot_applied.emit()


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_inspect(kind: String, id: int) -> void:
	if not is_authority() or SimClock.world == null:
		return
	_rpc_receive_inspect.rpc_id(multiplayer.get_remote_sender_id(), SimClock.world.report(kind, id))


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_inspect(text: String) -> void:
	inspect_result.emit(text)


# --------------------------------------------- house mode: players & looting
# Pattern is always the same: the host answers itself directly, clients go
# through a validated RPC round-trip, results come back through one signal.
# Nothing in any client path writes world state.

## player_id: host player is 1, clients use their session peer id for now.
func player_id_for(peer: int) -> int:
	return peer


func container_label(container_id: int) -> String:
	for entry in house_manifest.get("containers", []):
		if int(entry[0]) == container_id:
			return str(entry[1]).replace("_", " ")
	return "container"


## Client tells the host its house scene is assembled and ready for a body.
func notify_house_ready() -> void:
	_rpc_house_ready.rpc_id(1)


func request_open_container(container_id: int) -> void:
	if is_authority():
		if SimClock.world == null:
			return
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
	else:
		_rpc_request_take.rpc_id(1, container_id, item_id, qty)


func request_toggle_door(door_id: int) -> void:
	if is_authority():
		_toggle_door(door_id)
	else:
		_rpc_request_door.rpc_id(1, door_id)


func _toggle_door(door_id: int) -> void:
	var open: bool = not door_states.get(door_id, false)
	door_states[door_id] = open
	door_toggled.emit(door_id, open)
	if get_peer_count() > 0:
		_rpc_door_state.rpc(door_id, open)


## Host registers initial door states straight from the assembly report so
## scenario-opened doors and runtime toggles live in one place.
func register_door_states(door_records: Array) -> void:
	for record in door_records:
		door_states[int(record.id)] = bool(record.open)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_house_ready() -> void:
	if not is_authority():
		return
	var sender := multiplayer.get_remote_sender_id()
	ready_peers[sender] = true
	ready_set_changed.emit()
	_rpc_ready_set.rpc(ready_peers.keys())
	client_house_ready.emit(sender)


@rpc("authority", "call_remote", "reliable")
func _rpc_ready_set(peers: Array) -> void:
	ready_peers.clear()
	for peer in peers:
		ready_peers[int(peer)] = true
	ready_set_changed.emit()


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_manifest(manifest: Dictionary, doors: Dictionary) -> void:
	house_manifest = manifest
	mode = "house"
	door_states = doors
	manifest_received.emit()


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_open(container_id: int) -> void:
	if not is_authority() or SimClock.world == null:
		return
	var sender := multiplayer.get_remote_sender_id()
	_rpc_receive_open.rpc_id(sender, container_id,
		SimClock.world.container_contents(container_id),
		SimClock.world.player_carry_weight(player_id_for(sender)),
		float(SimClock.world.p("player_carry_weight")))


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_open(container_id: int, contents: Array, carry: float, carry_max: float) -> void:
	loot_opened.emit(container_id, container_label(container_id), contents, carry, carry_max)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_take(container_id: int, item_id: int, qty: int) -> void:
	if not is_authority() or SimClock.world == null:
		return
	var sender := multiplayer.get_remote_sender_id()
	_rpc_receive_take.rpc_id(sender,
		SimClock.world.player_take(player_id_for(sender), container_id, item_id, qty))


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_take(result: Dictionary) -> void:
	loot_update.emit(result)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_door(door_id: int) -> void:
	if is_authority():
		_toggle_door(door_id)


@rpc("authority", "call_remote", "reliable")
func _rpc_door_state(door_id: int, open: bool) -> void:
	door_states[door_id] = open
	door_toggled.emit(door_id, open)
