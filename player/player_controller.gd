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
var is_downed := false      # replicated; remote players see it and can revive
var is_sleeping := false    # replicated (M6); the body lies down openly
var sync_pitch := 0.0       # replicated so remote heads tilt

# Milestone 4 placeholder-tier states (no health values anywhere — see DESIGN).
var grab_count := 0
var _struggle_cooldown := 0.0
var _revive_target: PlayerController = null
var _revive_hold := 0.0
var _viewmodel: Node3D
var _swing_tween: Tween

# Milestone 5: the body, client side. `body_fx` is the host-pushed effect
# summary for the LOCAL player (symptoms and multipliers, never sources);
# `look` is the host-broadcast visible body for THIS instance (sweat,
# pallor, limp, stumble) that other players read at a glance.
var body_fx := { "speed_mult": 1.0, "sprint_ok": true, "windup_mult": 1.0,
	"sway": 0.0, "treat_mult": 1.0, "fever": 0, "bleeding": 0, "trauma": 0.0,
	"painkiller": false }
var look := {}
var selected_slot := "melee"    # "melee" | "pistol"
var _pistol_viewmodel: Node3D
var _treat_hold := 0.0
var _examine_hold := 0.0
var _amputate_hold := 0.0
var _rest_hold := 0.0
var _shiver_phase := 0.0
var _sway_phase := 0.0
var _limp_phase := 0.0
var _stumble_visual := 0.0
var _stumble_timer := 0.0
var _remote_last_pos := Vector3.ZERO
var _body_mat: StandardMaterial3D
var _tuning: Dictionary

var bot_mode := false       # CLI: auto-walk for MP/streaming acceptance
var bot_waypoints: Array = []   # world positions; walked in order, then idle
var bot_speed := 6.0
var bot_crouch := false     # CLI: sneak profile for stealth acceptance
var bot_avoid_zombies := false   # CLI: route around visible zombies (careful movement)
var _bot_avoid_cooldown := 0.0
var _bot_angle := 0.0
var _bot_last_pos := Vector3.ZERO
var _bot_stuck_timer := 0.0
var _bot_detour_side := 1.0
var _bot_detour := false
var _bot_detour_len := 18.0

var _aimed_body: PlayerController = null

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

	# Debug capsule so other players see a body (per-instance material: the
	# M5 appearance channel tints it — pallor, sweat sheen).
	var mesh := CapsuleMesh.new()
	mesh.radius = 0.35
	mesh.height = CAPSULE_HEIGHT
	_body_mat = StandardMaterial3D.new()
	_body_mat.albedo_color = Color(0.85, 0.55, 0.25)
	mesh.material = _body_mat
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
	for property in [".:position", ".:rotation", ".:sync_pitch", ".:is_crouching", ".:is_sprinting", ".:is_downed", ".:is_sleeping"]:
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
	_tuning = JSON.parse_string(FileAccess.get_file_as_string("res://data/worldgen_params.json")).tuning
	Net.appearance_changed.connect(_on_appearance)
	if is_local():
		_body_mesh.visible = false
		first_person_rig.activate()
		_hud = preload("res://player/hud.gd").new()
		_hud.setup(self)
		add_child(_hud)
		_build_viewmodel()
		_build_pistol_viewmodel()
		Net.downed_changed.connect(func(down: bool):
			is_downed = down
			grab_count = 0 if down else grab_count)
		Net.grab_state_changed.connect(func(count: int, _presses: int): grab_count = count)
		Net.respawn_at.connect(func(pos: Vector3):
			position = pos
			is_downed = false
			grab_count = 0
			body_fx = { "speed_mult": 1.0, "sprint_ok": true, "windup_mult": 1.0,
				"sway": 0.0, "treat_mult": 1.0, "fever": 0, "bleeding": 0,
				"trauma": 0.0, "painkiller": false })
		Net.action_result.connect(_on_action_result)
		Net.weapon_state_changed.connect(_on_weapon_state)
		Net.body_state_changed.connect(func(fx: Dictionary): body_fx = fx)
		Net.stumble_pushed.connect(_on_stumble)
		Net.sleep_state_changed.connect(func(sleeping: bool): is_sleeping = sleeping)
		if not bot_mode:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	else:
		set_process_unhandled_input(false)


func _on_weapon_state(melee: bool, pistol: bool) -> void:
	if not pistol and selected_slot == "pistol":
		selected_slot = "melee"
	if not melee and pistol:
		selected_slot = "pistol"
	_refresh_viewmodels(melee, pistol)


func _refresh_viewmodels(melee: bool, pistol: bool) -> void:
	_viewmodel.visible = melee and selected_slot == "melee"
	_pistol_viewmodel.visible = pistol and selected_slot == "pistol"


## Host-pushed shove-off: a stagger you feel, not a number you read.
func _on_stumble(dir: Vector3) -> void:
	velocity += dir * 2.4
	_stumble_visual = 1.0


## Everyone applies broadcast appearances to the matching body — this is how
## a partner's sweat and limp become visible with no UI disclosure.
func _on_appearance(peer: int, new_look: Dictionary) -> void:
	if str(peer) == str(name):
		look = new_look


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
	elif event.is_action_pressed("shove") and not is_downed and grab_count == 0:
		Net.request_shove()
		_play_shove_anim()
	elif event.is_action_pressed("slot1"):
		selected_slot = "melee"
		_refresh_viewmodels(Net.has_weapon, Net.has_pistol)
	elif event.is_action_pressed("slot2"):
		selected_slot = "pistol"
		_refresh_viewmodels(Net.has_weapon, Net.has_pistol)
	elif event.is_action_pressed("reload") and not is_downed and grab_count == 0:
		Net.request_reload()
	elif event.is_action_pressed("consume") and not is_downed and grab_count == 0:
		Net.request_consume("auto")
	elif event.is_action_pressed("comfort") and not is_downed and grab_count == 0:
		Net.request_consume("comfort")
	elif event.is_action_pressed("attack") and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED \
			and not is_downed and grab_count == 0:
		if selected_slot == "pistol" and Net.has_pistol:
			Net.request_shoot()
		else:
			Net.request_attack()


func _physics_process(delta: float) -> void:
	if not is_local():
		# Remote body: synchronizer drives position; mirror crouch/pitch and
		# wear the broadcast appearance (sweat, pallor, limp, stumble).
		head.rotation.x = sync_pitch
		_apply_crouch_visual()
		var remote_speed := (global_position - _remote_last_pos).length() / maxf(delta, 0.001)
		_remote_last_pos = global_position
		_apply_look_visuals(delta, remote_speed)
		return

	if bot_mode:
		_bot_walk(delta)
		return

	_struggle_cooldown -= delta
	if is_sleeping:
		# Asleep: flat on the ground, defenseless, world running. Any strong
		# input asks the host to wake us (violence wakes us the hard way).
		velocity.x = 0
		velocity.z = 0
		if not is_on_floor():
			velocity.y -= GRAVITY * delta
		head.position.y = lerpf(head.position.y, 0.4, 0.15)
		head.rotation.z = lerp_angle(head.rotation.z, 0.35, 0.1)
		move_and_slide()
		if Input.is_action_just_pressed("jump") or Input.is_action_just_pressed("interact") \
				or Input.is_action_just_pressed("move_forward"):
			Net.request_wake()
		return

	if is_downed:
		# Downed: on the ground, immobile, camera alive.
		velocity.x = 0
		velocity.z = 0
		if not is_on_floor():
			velocity.y -= GRAVITY * delta
		head.position.y = lerpf(head.position.y, 0.45, 0.2)
		head.rotation.z = lerp_angle(head.rotation.z, 0.5, 0.15)
		move_and_slide()
		return
	head.rotation.z = lerp_angle(head.rotation.z, 0.0, 0.2)

	if grab_count > 0:
		# Grabbed: movement locks; mash jump to struggle free.
		velocity.x = 0
		velocity.z = 0
		if not is_on_floor():
			velocity.y -= GRAVITY * delta
		if Input.is_action_just_pressed("jump") and _struggle_cooldown <= 0.0:
			_struggle_cooldown = 0.08
			Net.send_struggle()
		move_and_slide()
		_update_aim()
		return

	_tick_revive_hold(delta)
	_tick_holds(delta)
	_tick_local_fx(delta)

	if not is_on_floor():
		velocity.y -= GRAVITY * delta
	elif Input.is_action_just_pressed("jump") and not is_crouching:
		velocity.y = JUMP_VELOCITY

	is_crouching = Input.is_action_pressed("crouch")
	# Leg conditions gate the sprint and drag the stride — the host decides
	# the multipliers (body_fx is pushed truth), the body just obeys them.
	is_sprinting = Input.is_action_pressed("sprint") and not is_crouching \
		and Input.is_action_pressed("move_forward") and bool(body_fx.sprint_ok)
	var target_speed := SPRINT_SPEED if is_sprinting else (CROUCH_SPEED if is_crouching else WALK_SPEED)
	target_speed *= float(body_fx.speed_mult)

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
	var revive_target: PlayerController = null
	_aimed_body = null
	if hit and hit.collider is Interactable and hit.collider.kind != "":
		target = hit.collider
	elif hit and hit.collider is PlayerController:
		_aimed_body = hit.collider
		if hit.collider.is_downed:
			revive_target = hit.collider
	if revive_target != _revive_target:
		_revive_target = revive_target
		if _hud != null:
			_hud.set_prompt("[hold E] Revive survivor" if _revive_target != null else "")
	if target != _aimed:
		if _aimed != null and is_instance_valid(_aimed):
			_aimed.set_highlighted(false)
		_aimed = target
		if _aimed != null:
			_aimed.set_highlighted(true)
		aim_changed.emit(_aimed)


func _try_interact() -> void:
	if _aimed != null and is_instance_valid(_aimed):
		match _aimed.kind:
			"container":
				Net.request_open_container(_aimed.target_id)
			"door":
				Net.request_toggle_door(_aimed.building_id, _aimed.target_id, not _aimed.is_open)
			"bed":
				Net.request_rest(_aimed.building_id)
			"tap":
				Net.request_fill(_aimed.building_id)


## Revive: hold interact while aiming at a downed player.
func _tick_revive_hold(delta: float) -> void:
	if _revive_target != null and is_instance_valid(_revive_target) and _revive_target.is_downed \
			and Input.is_action_pressed("interact") \
			and global_position.distance_to(_revive_target.global_position) < 2.6:
		_revive_hold += delta
		if _hud != null:
			_hud.show_message("Reviving... %d%%" % int(_revive_hold / 3.0 * 100.0))
		if _revive_hold >= 3.0:
			_revive_hold = 0.0
			Net.request_revive(str(_revive_target.name).to_int())
	else:
		_revive_hold = 0.0


# ------------------------------------------------------ M5: body, client half

## Hold-to-act: treat (self or the player under the crosshair), self-examine,
## amputate. Durations come from tuning; arm conditions stretch your own
## treatment (treat_mult is host truth). Diegetic throughout — progress is a
## sentence, not a bar.
func _tick_holds(delta: float) -> void:
	if _hud != null and _hud.ui_blocking():
		return
	# Treat: aimed player takes priority; empty item means host auto-triage.
	if Input.is_action_pressed("treat"):
		var other := _aimed_body if _aimed_body != null and is_instance_valid(_aimed_body) \
			and global_position.distance_to(_aimed_body.global_position) < 2.8 else null
		var base := float(_tuning.treat_other_duration) if other != null else float(_tuning.treat_self_duration)
		var need := base * float(body_fx.treat_mult)
		_treat_hold += delta
		if _hud != null and _treat_hold > 0.0:
			_hud.show_message(("Treating them... %d%%" if other != null else "Treating yourself... %d%%")
				% int(clampf(_treat_hold / need, 0.0, 1.0) * 100.0))
		if _treat_hold >= need:
			_treat_hold = -0.8
			Net.request_treat(str(other.name).to_int() if other != null else str(name).to_int(), "")
	else:
		_treat_hold = 0.0
	# Self-examine: a long look at your own body.
	if Input.is_action_pressed("examine"):
		_examine_hold += delta
		if _examine_hold >= 0.9:
			_examine_hold = -2.0
			Net.request_examine()
	else:
		_examine_hold = 0.0
	# Bedroll rest: hold Z anywhere with a bedroll in your pack (beds are the
	# better option — interact with one directly).
	if Input.is_action_pressed("rest"):
		_rest_hold += delta
		if _hud != null:
			_hud.show_message("Settling down... %d%%" % int(clampf(_rest_hold / 1.6, 0.0, 1.0) * 100.0))
		if _rest_hold >= 1.6:
			_rest_hold = -1.0
			Net.request_rest(-1)
	else:
		_rest_hold = 0.0
	# Amputate: the mercy mechanic. Hold G on yourself or a bitten partner —
	# the host picks the limb (the client doesn't hold that truth).
	if Input.is_action_pressed("amputate"):
		var other := _aimed_body if _aimed_body != null and is_instance_valid(_aimed_body) \
			and global_position.distance_to(_aimed_body.global_position) < 2.8 else null
		_amputate_hold += delta
		if _hud != null:
			_hud.show_message("Steadying the blade... %d%%" % int(clampf(_amputate_hold / 2.2, 0.0, 1.0) * 100.0))
		if _amputate_hold >= 2.2:
			_amputate_hold = -1.5
			Net.request_amputate(str(other.name).to_int() if other != null else str(name).to_int(), "")
	else:
		_amputate_hold = 0.0


## First-person condition feedback that lives on the camera: fever sway and
## the stumble jolt. Vignette/desaturation/blood live in the HUD shader.
func _tick_local_fx(delta: float) -> void:
	var sway := float(body_fx.sway)
	_sway_phase += delta * (0.9 + float(body_fx.fever) * 0.5)
	_stumble_visual = maxf(0.0, _stumble_visual - delta * 1.8)
	var camera: Camera3D = first_person_rig.camera
	camera.rotation.z = sin(_sway_phase) * 0.022 * sway \
		+ _stumble_visual * 0.14 * sin(_stumble_visual * 18.0)
	camera.rotation.x = cos(_sway_phase * 0.7) * 0.012 * sway


## Remote body symptoms: pallor drains the capsule's color, sweat adds sheen,
## leg trouble reads as a hitching bob, late fevers stumble, cold (or fever
## chills — indistinguishable, as designed) shivers, sleepers lie flat.
func _apply_look_visuals(delta: float, speed: float) -> void:
	_body_mesh.rotation.x = lerp_angle(_body_mesh.rotation.x,
		-PI * 0.5 if is_sleeping else 0.0, 0.15)
	_body_mesh.position.y = lerpf(_body_mesh.position.y,
		0.35 if is_sleeping else _capsule.height * 0.5, 0.15)
	if look.is_empty() or _body_mat == null:
		return
	if look.get("shiver", false) and not is_sleeping:
		_shiver_phase += delta * 40.0
	var pallor := float(look.get("pallor", 0.0))
	_body_mat.albedo_color = Color(0.85, 0.55, 0.25).lerp(Color(0.78, 0.76, 0.7), pallor)
	_body_mat.roughness = 1.0 - (0.45 if look.get("sweat", false) else 0.0)
	var limp := float(look.get("limp", 0.0))
	if speed > 0.5 and limp > 0.0:
		_limp_phase += delta * speed * 3.4
		_body_mesh.position.y = _capsule.height * 0.5 + absf(sin(_limp_phase)) * 0.09 * limp
	else:
		_body_mesh.position.y = lerpf(_body_mesh.position.y, _capsule.height * 0.5, 0.2)
	if look.get("stumble", false):
		_stumble_timer -= delta
		if _stumble_timer <= 0.0:
			_stumble_timer = randf_range(3.0, 7.0)
			_stumble_visual = 1.0
	_stumble_visual = maxf(0.0, _stumble_visual - delta * 1.6)
	var shiver_amount: float = 0.012 * sin(_shiver_phase) \
		if look.get("shiver", false) and not is_sleeping else 0.0
	_body_mesh.rotation.z = _stumble_visual * 0.2 * sin(_stumble_visual * 14.0) + shiver_amount


func _build_pistol_viewmodel() -> void:
	# Same procedural-boxes tier as the crowbar (animation debt is a standing
	# note): slide, grip, and a muzzle kick tween on fire.
	_pistol_viewmodel = Node3D.new()
	_pistol_viewmodel.name = "PistolViewmodel"
	var steel := StandardMaterial3D.new()
	steel.albedo_color = Color(0.16, 0.16, 0.18)
	var slide := MeshInstance3D.new()
	var slide_mesh := BoxMesh.new()
	slide_mesh.size = Vector3(0.035, 0.045, 0.19)
	slide_mesh.material = steel
	slide.mesh = slide_mesh
	_pistol_viewmodel.add_child(slide)
	var grip := MeshInstance3D.new()
	var grip_mesh := BoxMesh.new()
	grip_mesh.size = Vector3(0.032, 0.1, 0.045)
	grip_mesh.material = steel
	grip.mesh = grip_mesh
	grip.position = Vector3(0, -0.06, 0.06)
	grip.rotation_degrees = Vector3(12, 0, 0)
	_pistol_viewmodel.add_child(grip)
	_pistol_viewmodel.position = Vector3(0.26, -0.22, -0.42)
	_pistol_viewmodel.visible = false
	first_person_rig.camera.add_child(_pistol_viewmodel)


func _play_shot_anim() -> void:
	if _pistol_viewmodel == null or not _pistol_viewmodel.visible:
		return
	var tween := create_tween()
	tween.tween_property(_pistol_viewmodel, "position:z", -0.36, 0.03)
	tween.parallel().tween_property(_pistol_viewmodel, "rotation_degrees:x", 9.0, 0.03)
	tween.tween_property(_pistol_viewmodel, "position:z", -0.42, 0.16)
	tween.parallel().tween_property(_pistol_viewmodel, "rotation_degrees:x", 0.0, 0.16)


func _build_viewmodel() -> void:
	# Procedural crowbar viewmodel (animation debt noted in DESIGN.md):
	# two dark bars under the camera; swing is a tween, not a rig.
	_viewmodel = Node3D.new()
	_viewmodel.name = "Viewmodel"
	var metal := StandardMaterial3D.new()
	metal.albedo_color = Color(0.14, 0.13, 0.15)
	var shaft := MeshInstance3D.new()
	var shaft_mesh := BoxMesh.new()
	shaft_mesh.size = Vector3(0.045, 0.045, 0.5)
	shaft_mesh.material = metal
	shaft.mesh = shaft_mesh
	_viewmodel.add_child(shaft)
	var hook := MeshInstance3D.new()
	var hook_mesh := BoxMesh.new()
	hook_mesh.size = Vector3(0.045, 0.12, 0.05)
	hook_mesh.material = metal
	hook.mesh = hook_mesh
	hook.position = Vector3(0, 0.045, -0.26)
	_viewmodel.add_child(hook)
	_viewmodel.position = Vector3(0.32, -0.28, -0.45)
	_viewmodel.rotation_degrees = Vector3(-8, 12, 0)
	_viewmodel.visible = Net.has_weapon
	first_person_rig.camera.add_child(_viewmodel)


func _on_action_result(kind: String, flag: bool) -> void:
	match kind:
		"attack_windup":
			_play_swing_anim()
		"attack_no_weapon":
			if _hud != null:
				_hud.show_message("You need a weapon — find a crowbar.")
		"attack_hit":
			if flag and _hud != null:
				_hud.show_message("Dropped one.")
		"shot_kill", "shot_hit", "shot_miss":
			_play_shot_anim()
		"shoot_empty":
			if _hud != null:
				_hud.show_message("Click. [R] to reload.")
		"shoot_no_pistol":
			if _hud != null:
				_hud.show_message("You don't have a gun.")
		"reload_started":
			if _hud != null:
				_hud.show_message("Reloading...")
		"reload_done":
			if _hud != null:
				_hud.show_message("Ready.")
		"reload_nothing":
			if _hud != null:
				_hud.show_message("No ammunition left.")


func _play_swing_anim() -> void:
	if _viewmodel == null or not _viewmodel.visible:
		return
	if _swing_tween != null:
		_swing_tween.kill()
	_swing_tween = create_tween()
	# Wind-up matches the host's melee_windup, then a fast arc and recovery.
	_swing_tween.tween_property(_viewmodel, "rotation_degrees", Vector3(38, 30, 8), 0.4)
	_swing_tween.tween_property(_viewmodel, "rotation_degrees", Vector3(-55, -12, -6), 0.1)
	_swing_tween.tween_property(_viewmodel, "rotation_degrees", Vector3(-8, 12, 0), 0.55)


func _play_shove_anim() -> void:
	if _viewmodel == null:
		return
	var tween := create_tween()
	tween.tween_property(_viewmodel, "position:z", -0.62, 0.08)
	tween.tween_property(_viewmodel, "position:z", -0.45, 0.25)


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
		if Net.mode != "house":
			# Town bots idle when they have no route; the circling fallback
			# is the M2 house-lawn behavior only.
			velocity.x = 0
			velocity.z = 0
			if not is_on_floor():
				velocity.y -= GRAVITY * delta
			move_and_slide()
			return
		_bot_angle += delta * 0.8
		var center := Vector3(6.0, 0, 14.0)
		target = center + Vector3(cos(_bot_angle), 0, sin(_bot_angle)) * 3.0
	var direction := (target - global_position)
	direction.y = 0
	if direction.length() > 0.1:
		direction = direction.normalized()

	# Careful movement: players can SEE zombies far beyond zombie sight
	# range; the stealth bot uses that information to route around them.
	_bot_avoid_cooldown -= delta
	if bot_avoid_zombies and _bot_avoid_cooldown <= 0.0 and not bot_waypoints.is_empty():
		var zombies := get_tree().current_scene.get_node_or_null("Zombies")
		if zombies != null:
			for zombie in zombies.get_children():
				if zombie.state == "dead":
					continue
				var to_zombie: Vector3 = zombie.global_position - global_position
				to_zombie.y = 0
				if to_zombie.length() < 13.0 and direction.dot(to_zombie.normalized()) > 0.25:
					var away := -1.0 if direction.cross(to_zombie).y > 0.0 else 1.0
					var detour := direction.rotated(Vector3.UP, deg_to_rad(75.0) * away) * 9.0
					bot_waypoints.push_front(global_position + detour)
					_bot_avoid_cooldown = 1.6
					break

	is_crouching = bot_crouch
	is_sprinting = not bot_crouch and bot_speed > WALK_SPEED + 0.1
	var effective_speed := (CROUCH_SPEED if bot_crouch else bot_speed)
	velocity.x = direction.x * effective_speed
	velocity.z = direction.z * effective_speed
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
