extends Node3D
## Milestone 3: the streaming town. Ground/roads/props are built once from
## the replicated static world data; buildings stream in and out around
## players via StreamingManager; the town map overlay (M) pings buildings
## in-world. Same spawn/door/loot flows as the M2 house scene, generalized.

var _streamer: StreamingManager
var _players: Node3D
var _zombies: Node3D
var _bus: NoiseBus
var _director: ZombieDirector
var _nav: NavService
var _map: TownMap
var _overlay: StreamOverlay
var _spawn_count := 0
var _default_spawn := Vector3.ZERO


func _ready() -> void:
	var view := Net.world_view
	var seed_value: int = SimClock.world.world_seed if Net.is_authority() else Net.town_seed
	ModuleLibrary.warm_cache()   # pay all GLB disk loads now, not mid-walk
	_build_environment()

	var static_data := { "world_size": view.world_size, "buildings": [], "regions": [] }
	for building in view.buildings:
		static_data.buildings.append([building.id, building.type, building.x, building.y])
	for region in view.regions:
		static_data.regions.append([region.x, region.y, region.kind, region.radius])
	TownEnvironment.build(self, static_data, seed_value)

	for region in view.regions:
		if region.kind == "residential":
			_default_spawn = Vector3(region.x + 12.0, 0.3, region.y + 12.0)
			break

	_players = Node3D.new()
	_players.name = "Players"
	add_child(_players)
	var buildings_root := Node3D.new()
	buildings_root.name = "Buildings"
	add_child(buildings_root)

	_streamer = StreamingManager.new()
	_streamer.name = "Streamer"
	add_child(_streamer)
	_streamer.setup(static_data.buildings, buildings_root, _players, Net.is_authority())
	_streamer.building_full.connect(_on_building_full)

	_zombies = Node3D.new()
	_zombies.name = "Zombies"
	add_child(_zombies)

	Net.door_toggled.connect(_on_door_toggled)
	if Net.is_authority():
		_bus = NoiseBus.new()
		_bus.name = "NoiseBus"
		_bus.players_node = _players
		add_child(_bus)
		# Navigation is host-only: zombies are the only consumers. Indoor
		# grids follow the host's assembly bubble via the streamer signals.
		_nav = NavService.new()
		_nav.name = "Nav"
		add_child(_nav)
		_nav.setup(static_data.buildings, float(view.world_size), SimClock.world.params.tuning)
		_streamer.building_dissolved.connect(_nav.unregister_building)
		if not Net.no_zombies:
			_director = ZombieDirector.new()
			_director.name = "ZombieDirector"
			add_child(_director)
			_director.setup(_bus, _players, _zombies, _streamer)
			_director.nav = _nav
		Net.client_scene_ready.connect(_on_client_ready)
		multiplayer.peer_disconnected.connect(_despawn_player)
		_spawn_player(1)
	else:
		Net.notify_scene_ready(Net.pending_spawn_hint)
		Net.pending_spawn_hint = Vector3.INF
		Net.join_failed.connect(func(_reason): _leave())

	_map = TownMap.new()
	_map.players_node = _players
	add_child(_map)
	_map.ping_requested.connect(_on_ping)
	_overlay = StreamOverlay.new()
	_overlay.streamer = _streamer
	_overlay.director = _director
	add_child(_overlay)


# --------------------------------------------------------- player lifecycle
# Explicit RPC spawning gated on scene readiness — see DESIGN.md M2 traps.

func _on_client_ready(peer_id: int) -> void:
	for existing in _players.get_children():
		_rpc_spawn_player.rpc_id(peer_id, str(existing.name).to_int(), existing.position)
	_spawn_player(peer_id)
	if _director != null:
		Net.send_zombie_roster(peer_id, _director.roster())


## Client-side zombie body creation (host broadcasts spawn/roster).
func spawn_zombie_remote(data: Dictionary) -> void:
	if _zombies.has_node("Z%d" % int(data.id)):
		return
	var zombie := Zombie.new()
	zombie.zombie_id = int(data.id)
	zombie.name = "Z%d" % zombie.zombie_id
	zombie.variant = int(data.variant)
	zombie.tint = float(data.tint)
	zombie.position = data.pos
	zombie.rotation.y = float(data.yaw)
	zombie.sync_yaw = float(data.yaw)
	_zombies.add_child(zombie, true)


func _spawn_player(peer_id: int) -> void:
	if _players.has_node(str(peer_id)):
		return
	var at: Vector3 = Net.spawn_hints.get(peer_id, _default_spawn + Vector3(_spawn_count * 1.6, 0, 0))
	at.y = maxf(at.y, 0.3)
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
	Net.capture("spawn_player", [peer_id, at])
	_create_player(peer_id, at)


@rpc("authority", "call_remote", "reliable")
func _rpc_despawn_player(peer_id: int) -> void:
	Net.capture("despawn_player", [peer_id])
	if _players.has_node(str(peer_id)):
		_players.get_node(str(peer_id)).queue_free()


# ------------------------------------------------------------ doors & pings

## A building finished assembling here. Doors were already applied from the
## manifest snapshot inside the plan; re-apply the LIVE states to cover
## toggles that happened during the build window, then (clients) open the
## per-building sync channel by reporting readiness.
func _on_building_full(building_id: int) -> void:
	var live_doors := {}
	if Net.is_authority():
		live_doors = SimClock.world.door_overrides(building_id)
		if _nav != null:
			var rec: Dictionary = _streamer.records[building_id]
			_nav.register_building(building_id, rec.plan_result, rec.pos)
	else:
		live_doors = Net.building_manifests.get(building_id, {}).get("doors", {})
	for door_index in live_doors:
		var door := _streamer.door_node(building_id, int(door_index))
		if door != null:
			BuildingAssembler.apply_door_state(door, live_doors[door_index])
	if not Net.is_authority():
		Net.notify_building_ready(building_id)


func _on_door_toggled(building_id: int, door_index: int, open: bool) -> void:
	var door := _streamer.door_node(building_id, door_index)
	if door != null:
		BuildingAssembler.apply_door_state(door, open)
	if _nav != null:
		_nav.set_door(building_id, door_index, open)
	# Doors are loud: feed both the moment-scale AI hearing and the sim
	# pipeline (host only; the bus exists only there).
	if _bus != null and SimClock.world != null and SimClock.world.buildings.has(building_id):
		var b: Dictionary = SimClock.world.buildings[building_id]
		var at := door.global_position if door != null else Vector3(b.x, 0, b.y)
		_bus.emit_loud(at, 16.0, "door", float(SimClock.world.p("door_noise")))


func _on_ping(building_id: int, world_pos: Vector2) -> void:
	var beam := MeshInstance3D.new()
	var cylinder := CylinderMesh.new()
	cylinder.top_radius = 0.9
	cylinder.bottom_radius = 0.9
	cylinder.height = 90.0
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(1.0, 0.9, 0.3, 0.55)
	material.emission_enabled = true
	material.emission = Color(1.0, 0.85, 0.2)
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	cylinder.material = material
	beam.mesh = cylinder
	beam.position = Vector3(world_pos.x, 45.0, world_pos.y)
	beam.name = "Ping_%d" % building_id
	add_child(beam)
	var tween := create_tween()
	tween.tween_property(material, "albedo_color:a", 0.0, 10.0)
	tween.tween_callback(beam.queue_free)
	print("Town: ping building %d at (%.0f, %.0f)" % [building_id, world_pos.x, world_pos.y])


# ---------------------------------------------------- CLI/debug conveniences

func show_map(on: bool) -> void:
	_map.visible = on


## Same path a map click takes (TownMap.ping_requested → _on_ping).
func ping_building(building_id: int) -> void:
	for building in Net.world_view.buildings:
		if int(building.id) == building_id:
			_map.ping_requested.emit(building_id, Vector2(building.x, building.y))
			return


# ------------------------------------------------------------------- misc

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("map"):
		_map.visible = not _map.visible
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if _map.visible else Input.MOUSE_MODE_CAPTURED
	elif event.is_action_pressed("leave"):
		_leave()


func _leave() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if Net.is_authority():
		SimClock.close_world()
	Net.reset()
	get_tree().change_scene_to_file("res://scenes/main_menu.tscn")


func _build_environment() -> void:
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-52, 32, 0)
	sun.light_energy = 1.0
	add_child(sun)
	var environment := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.48, 0.55, 0.65)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.75, 0.78, 0.82)
	env.ambient_light_energy = 1.0
	environment.environment = env
	add_child(environment)
