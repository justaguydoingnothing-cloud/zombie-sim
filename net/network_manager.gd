extends Node
## Autoload "Net" — the multiplayer scaffold. Host-authoritative from commit
## one: the host runs the sim (see SimClock) and pushes compact state
## snapshots on a timer; clients only ever receive replicated state.
##
## ENetMultiplayerPeer for now; Steam networking is a much later milestone.

const DEFAULT_PORT := 7777
const MAX_CLIENTS := 8

signal hosting_started
signal join_succeeded          # connected + received the static world
signal join_failed(reason: String)
signal peer_count_changed(count: int)
signal inspect_result(text: String)
signal snapshot_applied

## The one and only source the debug map renders from, on host and client alike.
var world_view := WorldView.new()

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


func reset() -> void:
	_snapshot_timer.stop()
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = null
	world_view = WorldView.new()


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
	if is_authority() and SimClock.world != null:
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
