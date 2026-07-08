extends Node3D
## Milestone 2 test scene: one assembled residential building, first-person
## players, shared loot. Host and client both assemble the house locally from
## the same manifest (deterministic); only interaction results replicate.

var _doors := {}          # door_index -> Interactable
var _building_id := -1
var _spawn_point := Vector3(0, 0.2, 6)
var _spawn_count := 0
var _players: Node3D


func _ready() -> void:
	_build_environment()

	# Player spawning is explicit RPC, not MultiplayerSpawner: the spawner's
	# auto-sync races clients that are still loading this scene. The host
	# spawns bodies only after a client reports house-ready; the per-player
	# MultiplayerSynchronizer handles ongoing position sync.
	_players = Node3D.new()
	_players.name = "Players"
	add_child(_players)

	# Both sides assemble the identical house from the manifest.
	var assembler := BuildingAssembler.new()
	var result := assembler.assemble(Net.house_manifest)
	var report: Dictionary = result.report
	add_child(result.root)
	_spawn_point = report.spawn_point
	for door in result.root.get_node("Doors").get_children():
		if door is Interactable:
			_doors[door.target_id] = door
	print("HouseTest: assembled building %d plan=%s scenario=%s modules=%d issues=%s" %
		[report.building_id, report.plan_id, report.scenario, report.modules.size(), str(report.issues)])

	_building_id = int(report.building_id)
	Net.door_toggled.connect(_on_door_toggled)
	if Net.is_authority():
		Net.client_scene_ready.connect(_on_client_ready)
		multiplayer.peer_disconnected.connect(_despawn_player)
		_spawn_player(1)
	else:
		# Door states arrived inside the manifest (database overrides applied
		# by the assembler); just announce readiness for spawn + door sync.
		Net.notify_scene_ready()
		Net.notify_building_ready(_building_id)
		Net.join_failed.connect(func(_reason): _leave())


## Host only: a client finished assembling — give it every existing body,
## then spawn its own (broadcast, so everyone including the newcomer gets it).
func _on_client_ready(peer_id: int) -> void:
	for existing in _players.get_children():
		_rpc_spawn_player.rpc_id(peer_id, str(existing.name).to_int(), existing.position)
	_spawn_player(peer_id)


## Host only: create locally and tell every client.
func _spawn_player(peer_id: int) -> void:
	if _players.has_node(str(peer_id)):
		return
	var at := _spawn_point + Vector3(_spawn_count * 1.4, 0, 0)
	_spawn_count += 1
	_create_player(peer_id, at)
	_rpc_spawn_player.rpc(peer_id, at)


func _create_player(peer_id: int, at: Vector3) -> void:
	if _players.has_node(str(peer_id)):
		return
	var player: PlayerController = preload("res://player/player.tscn").instantiate()
	player.name = str(peer_id)
	player.bot_mode = Net.bot_mode and peer_id == 1
	player.position = at
	_players.add_child(player, true)


func _despawn_player(peer_id: int) -> void:
	if _players.has_node(str(peer_id)):
		_players.get_node(str(peer_id)).queue_free()
	if Net.is_authority():
		_rpc_despawn_player.rpc(peer_id)


@rpc("authority", "call_remote", "reliable")
func _rpc_spawn_player(peer_id: int, at: Vector3) -> void:
	_create_player(peer_id, at)


@rpc("authority", "call_remote", "reliable")
func _rpc_despawn_player(peer_id: int) -> void:
	if _players.has_node(str(peer_id)):
		_players.get_node(str(peer_id)).queue_free()


func _on_door_toggled(building_id: int, door_index: int, open: bool) -> void:
	if building_id == _building_id and _doors.has(door_index):
		BuildingAssembler.apply_door_state(_doors[door_index], open)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("leave"):
		_leave()


func _leave() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if Net.is_authority():
		SimClock.close_world()
	Net.reset()
	get_tree().change_scene_to_file("res://scenes/main_menu.tscn")


func _build_environment() -> void:
	var ground_body := StaticBody3D.new()
	ground_body.name = "Ground"
	var ground_shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(300, 0.2, 300)
	ground_shape.shape = box
	ground_shape.position.y = -0.1
	ground_body.add_child(ground_shape)
	var ground_mesh := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(300, 300)
	var grass := StandardMaterial3D.new()
	grass.albedo_color = Color(0.32, 0.42, 0.27)
	plane.material = grass
	ground_mesh.mesh = plane
	ground_body.add_child(ground_mesh)
	add_child(ground_body)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-52, 32, 0)
	sun.light_energy = 1.1
	sun.shadow_enabled = true
	add_child(sun)

	var world_env := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.45, 0.52, 0.62)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.75, 0.78, 0.82)
	env.ambient_light_energy = 0.9
	world_env.environment = env
	add_child(world_env)
