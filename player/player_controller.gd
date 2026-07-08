class_name PlayerController
extends CharacterBody3D
## First-person character controller. Runs its movement on whichever machine
## owns it (node name == owning peer id); everyone else sees a synchronized
## capsule. All world interactions go through Net as host-validated requests —
## this script never touches SimWorld or the database.
##
## Camera architecture: the body owns a Head attachment point; camera rigs
## mount onto it. First-person rig is the one that exists; a third-person rig
## slot is stubbed (see camera_rig_third_person.gd) for later.

const WALK_SPEED := 3.5
const SPRINT_SPEED := 6.0
const CROUCH_SPEED := 1.6
const ACCEL := 9.0          # brief ramp: deliberate and grounded, not shooter-fast
const AIR_ACCEL := 2.0
const JUMP_VELOCITY := 4.4
const GRAVITY := 9.8
const HEAD_HEIGHT := 1.62
const CROUCH_HEAD_HEIGHT := 1.05
const CAPSULE_HEIGHT := 1.8
const CROUCH_CAPSULE_HEIGHT := 1.15
const INTERACT_RANGE := 2.4
const MOUSE_SENSITIVITY := 0.0022

## Sprint state is tracked and exposed now so the needs system can consume
## stamina from it later.
var is_sprinting := false
var is_crouching := false
var sync_pitch := 0.0       # replicated so remote heads tilt

var bot_mode := false       # CLI: auto-walk for MP/streaming acceptance
var bot_waypoints: Array = []   # world positions; walked in order, then idle
var bot_speed := 6.0
var _bot_angle := 0.0
var _bot_last_pos := Vector3.ZERO
var _bot_stuck_timer := 0.0
var _bot_detour_side := 1.0
var _bot_detour := false
var _bot_detour_len := 18.0

var head: Node3D
var first_person_rig: Node3D
var _sync: MultiplayerSynchronizer
var _collision: CollisionShape3D
var _capsule: CapsuleShape3D
var _body_mesh: MeshInstance3D
var _hud: CanvasLayer
var _aimed: Interactable = null

signal aim_changed(interactable)


func _init() -> void:
	_capsule = CapsuleShape3D.new()
	_capsule.radius = 0.35
	_capsule.height = CAPSULE_HEIGHT
	_collision = CollisionShape3D.new()
	_collision.shape = _capsule
	_collision.position.y = CAPSULE_HEIGHT * 0.5
	add_child(_collision)

	# Debug capsule so other players see a body.
	var mesh := CapsuleMesh.new()
	mesh.radius = 0.35
	mesh.height = CAPSULE_HEIGHT
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.85, 0.55, 0.25)
	mesh.material = mat
	_body_mesh = MeshInstance3D.new()
	_body_mesh.mesh = mesh
	_body_mesh.position.y = CAPSULE_HEIGHT * 0.5
	add_child(_body_mesh)

	head = Node3D.new()
	head.name = "Head"
	head.position.y = HEAD_HEIGHT
	add_child(head)

	first_person_rig = preload("res://player/camera_rig_first_person.gd").new()
	first_person_rig.name = "FirstPersonRig"
	head.add_child(first_person_rig)

	_sync = MultiplayerSynchronizer.new()
	_sync.name = "Sync"
	var config := SceneReplicationConfig.new()
	for property in [".:position", ".:rotation", ".:sync_pitch", ".:is_crouching", ".:is_sprinting"]:
		var path := NodePath(property)
		config.add_property(path)
		# Code-added properties default to spawn-only; watch them continuously.
		config.property_set_spawn(path, true)
		config.property_set_replication_mode(path, SceneReplicationConfig.REPLICATION_MODE_ALWAYS)
	_sync.replication_config = config
	# Never sync toward a peer that hasn't loaded the scene yet — an early
	# send fails path resolution on the remote and the pairing never recovers.
	_sync.public_visibility = false
	add_child(_sync)


func _enter_tree() -> void:
	set_multiplayer_authority(str(name).to_int())


func is_local() -> bool:
	return get_multiplayer_authority() == multiplayer.get_unique_id()


func _ready() -> void:
	Net.ready_set_changed.connect(_refresh_sync_visibility)
	_refresh_sync_visibility()
	if is_local():
		_body_mesh.visible = false
		first_person_rig.activate()
		_hud = preload("res://player/hud.gd").new()
		_hud.setup(self)
		add_child(_hud)
		if not bot_mode:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	else:
		set_process_unhandled_input(false)


## Only the authority instance's visibility matters; calling it everywhere is
## harmless and keeps the logic in one place.
func _refresh_sync_visibility() -> void:
	for peer in Net.ready_peers:
		if peer != multiplayer.get_unique_id():
			_sync.set_visibility_for(peer, true)


func _unhandled_input(event: InputEvent) -> void:
	if not is_local():
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		rotation.y -= event.relative.x * MOUSE_SENSITIVITY
		sync_pitch = clampf(sync_pitch - event.relative.y * MOUSE_SENSITIVITY, -1.45, 1.45)
		head.rotation.x = sync_pitch
	elif event.is_action_pressed("ui_cancel"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE \
			if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED else Input.MOUSE_MODE_CAPTURED
	elif event is InputEventMouseButton and event.pressed \
			and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE and not _hud.ui_blocking():
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	elif event.is_action_pressed("interact"):
		_try_interact()


func _physics_process(delta: float) -> void:
	if not is_local():
		# Remote body: synchronizer drives position; just mirror crouch/pitch.
		head.rotation.x = sync_pitch
		_apply_crouch_visual()
		return

	if bot_mode:
		_bot_walk(delta)
		return

	if not is_on_floor():
		velocity.y -= GRAVITY * delta
	elif Input.is_action_just_pressed("jump") and not is_crouching:
		velocity.y = JUMP_VELOCITY

	is_crouching = Input.is_action_pressed("crouch")
	is_sprinting = Input.is_action_pressed("sprint") and not is_crouching \
		and Input.is_action_pressed("move_forward")
	var target_speed := SPRINT_SPEED if is_sprinting else (CROUCH_SPEED if is_crouching else WALK_SPEED)

	var input_dir := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	var direction := (transform.basis * Vector3(input_dir.x, 0, input_dir.y)).normalized()
	var accel := ACCEL if is_on_floor() else AIR_ACCEL
	var horizontal := Vector3(velocity.x, 0, velocity.z)
	horizontal = horizontal.move_toward(direction * target_speed, accel * delta * target_speed)
	velocity.x = horizontal.x
	velocity.z = horizontal.z

	_apply_crouch_visual()
	move_and_slide()
	_update_aim()


func _apply_crouch_visual() -> void:
	var capsule_height := CROUCH_CAPSULE_HEIGHT if is_crouching else CAPSULE_HEIGHT
	_capsule.height = capsule_height
	_collision.position.y = capsule_height * 0.5
	_body_mesh.scale.y = capsule_height / CAPSULE_HEIGHT
	var head_target := CROUCH_HEAD_HEIGHT if is_crouching else HEAD_HEIGHT
	head.position.y = lerpf(head.position.y, head_target, 0.35)


func _update_aim() -> void:
	var camera: Camera3D = first_person_rig.camera
	var from := camera.global_position
	var to := from + camera.global_transform.basis * Vector3(0, 0, -INTERACT_RANGE)
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	var target: Interactable = null
	if hit and hit.collider is Interactable and hit.collider.kind != "":
		target = hit.collider
	if target != _aimed:
		if _aimed != null and is_instance_valid(_aimed):
			_aimed.set_highlighted(false)
		_aimed = target
		if _aimed != null:
			_aimed.set_highlighted(true)
		aim_changed.emit(_aimed)


func _try_interact() -> void:
	if _aimed == null or not is_instance_valid(_aimed):
		return
	match _aimed.kind:
		"container":
			Net.request_open_container(_aimed.target_id)
		"door":
			Net.request_toggle_door(_aimed.building_id, _aimed.target_id, not _aimed.is_open)


func _bot_walk(delta: float) -> void:
	var target: Vector3
	if not bot_waypoints.is_empty():
		target = bot_waypoints[0]
		if Vector3(global_position.x, 0, global_position.z).distance_to(Vector3(target.x, 0, target.z)) < 1.2:
			bot_waypoints.pop_front()
			_bot_detour = false
			_bot_detour_len = 18.0
			if bot_waypoints.is_empty():
				velocity.x = 0
				velocity.z = 0
				move_and_slide()
				return
			target = bot_waypoints[0]
	else:
		_bot_angle += delta * 0.8
		var center := Vector3(6.0, 0, 14.0)
		target = center + Vector3(cos(_bot_angle), 0, sin(_bot_angle)) * 3.0
	var direction := (target - global_position)
	direction.y = 0
	if direction.length() > 0.1:
		direction = direction.normalized()
	is_sprinting = bot_speed > WALK_SPEED + 0.1
	velocity.x = direction.x * bot_speed
	velocity.z = direction.z * bot_speed
	if not is_on_floor():
		velocity.y -= GRAVITY * delta
	rotation.y = atan2(-direction.x, -direction.z)
	move_and_slide()
	# Unstick: a straight route inevitably meets a building face; a human
	# would walk around it. Swing the travel direction ±60° with an
	# escalating detour radius (escapes any convex footprint), replacing a
	# failed detour instead of stacking them.
	if not bot_waypoints.is_empty():
		if global_position.distance_to(_bot_last_pos) < bot_speed * delta * 0.25:
			_bot_stuck_timer += delta
		else:
			_bot_stuck_timer = 0.0
		_bot_last_pos = global_position
		if _bot_stuck_timer > 1.0:
			_bot_stuck_timer = 0.0
			if _bot_detour and bot_waypoints.size() > 1:
				bot_waypoints.pop_front()
			var main: Vector3 = bot_waypoints[0]
			var base := main - global_position
			base.y = 0
			base = base.normalized()
			var rotated := base.rotated(Vector3.UP, deg_to_rad(60.0) * _bot_detour_side)
			_bot_detour_side *= -1.0
			bot_waypoints.push_front(global_position + rotated * _bot_detour_len)
			_bot_detour_len = minf(_bot_detour_len + 10.0, 60.0)
			_bot_detour = true
