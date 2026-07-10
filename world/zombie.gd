class_name Zombie
extends CharacterBody3D
## One embodied zombie. AI (perception, states, movement) runs HOST-ONLY;
## clients receive a replicated body position/heading/animation and lerp.
## Perception is sight (forward cone, degraded by light and target profile)
## and hearing (NoiseBus micro-noises) — nothing else.
##
## States: wander → investigate (heard something) → chase (saw someone) →
## search (lost them) → back down the ladder. Chases vocalize into the noise
## system — escalation runs through noise, never through direct alerts.
## Telegraphing law: idle vocals, footshuffles, and door/wall bumps all emit
## quiet micro-noises so a careful player hears a zombie before seeing it.

const VARIANTS := [
	{ "model": "res://assets/quaternius_zombies/Zombie_Basic.gltf", "scale": 1.3, "speed": 1.0, "crawler": false },
	{ "model": "res://assets/quaternius_zombies/Zombie_Chubby.gltf", "scale": 1.1, "speed": 0.88, "crawler": false },
	{ "model": "res://assets/quaternius_zombies/Zombie_Ribcage.gltf", "scale": 1.25, "speed": 0.5, "crawler": true },
]
const GRAVITY := 9.8

# Assigned by the director before add_child.
var zombie_id := -1
var variant := 0
var tint := 0.0
var source_kind := "region"     # "region" | "horde"
var source_id := -1
var home_building := -1         # interior zombies wander within this footprint
var home_rect := Rect2()        # world-space footprint for interior wander

var state := "wander"
var anim_name := "Idle"         # replicated; drives animation on every peer
var sync_yaw := 0.0
var hits_taken := 0
var grabbed_peer := -1

var _tuning: Dictionary
var _goal := Vector3.ZERO
var _has_goal := false
# Navigation (M5): waypoints from the host NavService; empty + _nav_direct
# means the straight line was clear when last checked.
var _path := PackedVector3Array()
var _path_i := 0
var _path_goal := Vector3.INF
var _nav_direct := false
var _repath_timer := 0.0
var _search_points: Array = []
var _pause_timer := 0.0
var _state_timer := 0.0
var _perception_timer := 0.0
var _vocal_timer := 0.0
var _chase_vocal_timer := 0.0
var _chase_sim_noise_timer := 0.0
var _bump_timer := 0.0
var _grab_cooldown := 0.0
var _attack_timer := 0.0     # per-zombie attack attempt cooldown (M5)
var _attack_anim_timer := 0.0
var _target_peer := -1
var _last_seen := Vector3.ZERO
var _lost_timer := 0.0
var _sight_streak := 0    # consecutive sightings; chase needs 2 (reaction window)
var _stagger_timer := 0.0
var _knockback := Vector3.ZERO
var _director: Node = null
var _anim: AnimationPlayer
var _model: Node3D
var _sync: MultiplayerSynchronizer


func _init() -> void:
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.32
	capsule.height = 1.7
	var collision := CollisionShape3D.new()
	collision.shape = capsule
	collision.position.y = 0.85
	add_child(collision)

	_sync = MultiplayerSynchronizer.new()
	_sync.name = "Sync"
	var config := SceneReplicationConfig.new()
	for property in [".:position", ".:sync_yaw", ".:anim_name"]:
		var path := NodePath(property)
		config.add_property(path)
		config.property_set_spawn(path, true)
		config.property_set_replication_mode(path, SceneReplicationConfig.REPLICATION_MODE_ALWAYS)
	_sync.replication_config = config
	_sync.replication_interval = 0.1
	_sync.public_visibility = false
	add_child(_sync)


func _ready() -> void:
	_tuning = JSON.parse_string(FileAccess.get_file_as_string("res://data/worldgen_params.json")).tuning
	Net.ready_set_changed.connect(_refresh_sync_visibility)
	_refresh_sync_visibility()

	var spec: Dictionary = VARIANTS[variant % VARIANTS.size()]
	_model = load(spec.model).instantiate()
	_model.scale = Vector3.ONE * spec.scale
	add_child(_model)
	_anim = _model.find_child("AnimationPlayer", true, false)
	_apply_tint()
	if spec.crawler:
		var shape: CollisionShape3D = get_child(0)
		shape.position.y = 0.4
		(shape.shape as CapsuleShape3D).height = 0.8
	_perception_timer = float(zombie_id % 8) * 0.03  # stagger crowds across frames
	_vocal_timer = randf_range(2.0, 9.0)
	if not multiplayer.is_server():
		set_physics_process(false)


func _refresh_sync_visibility() -> void:
	for peer in Net.ready_peers:
		if peer != multiplayer.get_unique_id():
			_sync.set_visibility_for(peer, true)


func _apply_tint() -> void:
	# Slight per-zombie hue/level shift so crowds don't look cloned.
	var stack: Array[Node] = [_model]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is MeshInstance3D:
			for i in node.mesh.get_surface_count() if node.mesh != null else 0:
				var material: Material = node.get_active_material(i)
				if material is StandardMaterial3D:
					var dup: StandardMaterial3D = material.duplicate()
					dup.albedo_color = Color(1.0 - tint * 0.25, 1.0 - tint * 0.1, 1.0 - tint * 0.3)
					node.set_surface_override_material(i, dup)
		stack.append_array(node.get_children())


func p(key: String):
	return _tuning[key]


func setup_director(director: Node) -> void:
	_director = director


# ------------------------------------------------------------------ client

func _process(delta: float) -> void:
	if multiplayer.is_server():
		rotation.y = lerp_angle(rotation.y, sync_yaw, 0.4)
	else:
		rotation.y = lerp_angle(rotation.y, sync_yaw, 10.0 * delta)
	if _anim != null and _anim.current_animation != anim_name and _anim.has_animation(anim_name):
		_anim.play(anim_name, 0.2)


# ----------------------------------------------------------------- host AI

func _physics_process(delta: float) -> void:
	if state == "dead":
		return
	_grab_cooldown -= delta
	_bump_timer -= delta
	var near_tier: bool = _director != null and _director.nearest_player_dist(global_position) < float(p("z_near_tier_dist"))

	_perception_timer -= delta
	if near_tier and _perception_timer <= 0.0 and state != "grabbing" and state != "staggered":
		_perception_timer = float(p("z_perception_interval"))
		_perceive()
		if _director != null:
			_director.stats_perception += 1

	match state:
		"wander":
			_tick_wander(delta)
		"investigate":
			_tick_investigate(delta)
		"chase":
			_tick_chase(delta)
		"search":
			_tick_search(delta)
		"staggered":
			_stagger_timer -= delta
			velocity.x = _knockback.x
			velocity.z = _knockback.z
			_knockback = _knockback.lerp(Vector3.ZERO, 8.0 * delta)
			anim_name = "HitReact"
			if _stagger_timer <= 0.0:
				state = "search" if _target_peer != -1 else "wander"
		"grabbing":
			_tick_grabbing(delta)

	if _director != null:
		_director.stats_ai_updates += 1
	if near_tier or state == "staggered":
		if not is_on_floor():
			velocity.y -= GRAVITY * delta
		else:
			velocity.y = 0.0
		move_and_slide()
		_bump_check()
	else:
		# Far tier: cheap drift, no collision queries.
		global_position += Vector3(velocity.x, 0, velocity.z) * delta
		global_position.y = 0.0
	sync_yaw = rotation.y if velocity.length_squared() < 0.01 else atan2(-velocity.x, -velocity.z)

	_vocal_timer -= delta
	if _vocal_timer <= 0.0:
		_vocal_timer = randf_range(6.0, 14.0)
		if _director != null and state != "chase":
			_director.bus.emit_micro(global_position, randf_range(8.0, 12.0), "zombie_groan", zombie_id)


func _perceive() -> void:
	# Hearing first (cheap), sight second (raycast only inside the cone).
	if _director == null:
		return
	# Hearing never interrupts an active search (M5): a zombie sweeping the
	# rooms for a lost target stays on task; sight still upgrades to chase.
	if state != "chase" and state != "search":
		var heard: Dictionary = _director.bus.loudest_audible(global_position, zombie_id)
		if not heard.is_empty() and not heard.kind.begins_with("zombie_groan"):
			if state != "investigate" or heard.pos.distance_to(_goal) > 2.0:
				state = "investigate"
				_goal = heard.pos
				_has_goal = true
				_state_timer = randf_range(3.0, 5.0)

	var seen: int = _director.visible_player(self)
	if seen == -1:
		_sight_streak = 0
		return
	_sight_streak += 1
	# A first glimpse turns the head (investigate), not the legs: chase needs
	# two consecutive sightings unless already chasing/searching. This is the
	# reaction window that makes careful movement survivable.
	if state != "chase" and state != "search" and _sight_streak < 2:
		state = "investigate"
		_goal = _director.player_position(seen)
		_has_goal = true
		_state_timer = 3.0
		return
	if state != "chase":
		_enter_chase(seen)
	_target_peer = seen
	_last_seen = _director.player_position(seen)
	_lost_timer = 1.2


func _enter_chase(peer: int) -> void:
	state = "chase"
	_target_peer = peer
	if _director != null:
		_director.stats_chases += 1
		_director.note_chase_target(peer)
		# Aggression vocalization — this is how one spotted player becomes the
		# street's problem, strictly through the noise system.
		_chase_vocal_timer = 0.0
		if _chase_sim_noise_timer <= 0.0:
			_chase_sim_noise_timer = 8.0
			_director.bus.emit_loud(global_position, 30.0, "zombie_shriek", 18.0, peer)


func _tick_wander(delta: float) -> void:
	if _pause_timer > 0.0:
		_pause_timer -= delta
		velocity.x = 0
		velocity.z = 0
		anim_name = "Idle"
		return
	if not _has_goal or global_position.distance_to(_goal) < 0.8:
		if randf() < 0.35:
			_pause_timer = randf_range(1.5, 4.0)
		var reach := randf_range(3.0, 8.0)
		if _director != null and _director.nav != null \
				and _director.nav.building_at(global_position) != -1:
			# Indoors: wander between actual walkable cells, room to room.
			_goal = _director.nav.random_point_near(global_position, reach)
		else:
			var angle := randf() * TAU
			_goal = global_position + Vector3(cos(angle), 0, sin(angle)) * reach
			if home_building != -1 and home_rect.has_area():
				_goal.x = clampf(_goal.x, home_rect.position.x + 1.0, home_rect.end.x - 1.0)
				_goal.z = clampf(_goal.z, home_rect.position.y + 1.0, home_rect.end.y - 1.0)
		_has_goal = true
		_drop_path()
	_nav_move(_goal, float(p("z_speed_wander")), delta)
	anim_name = "Crawl" if VARIANTS[variant % VARIANTS.size()].crawler else "Walk"


func _tick_investigate(delta: float) -> void:
	if _has_goal and global_position.distance_to(_goal) > 1.2:
		_nav_move(_goal, float(p("z_speed_investigate")), delta)
		anim_name = "Walk"
		return
	_state_timer -= delta
	velocity.x = 0
	velocity.z = 0
	anim_name = "Idle"
	if _state_timer <= 0.0:
		state = "wander"
		_has_goal = false


func _tick_chase(delta: float) -> void:
	_lost_timer -= delta
	_chase_sim_noise_timer -= delta
	_chase_vocal_timer -= delta
	if _chase_vocal_timer <= 0.0:
		_chase_vocal_timer = 4.0
		if _director != null:
			_director.bus.emit_micro(global_position, 30.0, "zombie_shriek", zombie_id)
	if _lost_timer <= 0.0:
		# Sight broke at a corner: search the actual space around the last
		# seen position, not the position alone.
		_enter_search(_last_seen)
		return
	var target: Vector3 = _director.player_position(_target_peer) if _director != null else _last_seen
	# Attack resolution (M5): discrete attempts on a cooldown at contact
	# range, resolved host-side by the director — miss, shove-off, scratch,
	# laceration, grab, or (only on the grabbed/downed) a bite.
	_attack_timer -= delta
	_attack_anim_timer -= delta
	if _attack_timer <= 0.0 and global_position.distance_to(target) < float(p("z_attack_range")) + 0.35:
		_attack_timer = randf_range(float(p("z_attack_interval_min")), float(p("z_attack_interval_max")))
		_attack_anim_timer = 0.6
		if _director != null:
			_director.resolve_attack(self, _target_peer)
			if state != "chase":
				return   # the attack latched a grab (or the target dropped)
	if _attack_anim_timer > 0.0:
		anim_name = "Idle_Attack"
		_step_toward(target, float(p("z_speed_chase")) * 0.4)
		return
	_nav_move(target, float(p("z_speed_chase")) * VARIANTS[variant % VARIANTS.size()].speed, delta)
	anim_name = "Crawl" if VARIANTS[variant % VARIANTS.size()].crawler else "Run"


func _enter_search(center: Vector3) -> void:
	state = "search"
	_goal = center
	_has_goal = true
	_state_timer = 4.0
	_drop_path()
	_search_points.clear()
	# Two extra sweep points through the surrounding walkable space (rooms
	# when indoors) — the search moves through the building, door to door.
	if _director != null and _director.nav != null:
		for i in 2:
			var probe: Vector3 = _director.nav.random_point_near(center, 7.0)
			if Vector2(probe.x - center.x, probe.z - center.z).length() > 1.5:
				_search_points.append(probe)


func _tick_search(delta: float) -> void:
	if _has_goal and global_position.distance_to(_goal) > 1.2:
		_nav_move(_goal, float(p("z_speed_chase")) * 0.9, delta)
		anim_name = "Run"
		return
	if not _search_points.is_empty():
		_goal = _search_points.pop_front()
		_has_goal = true
		_drop_path()
		return
	_state_timer -= delta
	velocity.x = 0
	velocity.z = 0
	anim_name = "Idle"
	if _state_timer <= 0.0:
		_target_peer = -1
		state = "investigate"
		_state_timer = 3.0
		_has_goal = false


func _tick_grabbing(delta: float) -> void:
	anim_name = "Idle_Attack"
	if _director == null or grabbed_peer == -1:
		state = "wander"
		return
	var target: Vector3 = _director.player_position(grabbed_peer)
	var to_target: Vector3 = target - global_position
	to_target.y = 0
	if to_target.length() > 1.4:
		# Player broke distance somehow; let the director clean up.
		_director.release_grab(self)
		return
	# A holding zombie keeps attacking — this is where bites come from: only
	# an attack that lands on the grabbed (or downed) can be one.
	_attack_timer -= delta
	if _attack_timer <= 0.0:
		_attack_timer = randf_range(float(p("z_attack_interval_min")), float(p("z_attack_interval_max")))
		_director.resolve_attack(self, grabbed_peer)
	velocity.x = 0
	velocity.z = 0
	sync_yaw = atan2(-to_target.x, -to_target.z)


func _step_toward(target: Vector3, speed: float) -> void:
	var direction := target - global_position
	direction.y = 0
	if direction.length() < 0.05:
		velocity.x = 0
		velocity.z = 0
		return
	direction = direction.normalized()
	velocity.x = direction.x * speed
	velocity.z = direction.z * speed


## Real pathfinding (M5): move toward `target` along the host nav grids —
## through doorways, around furniture, between rooms. Straight-line steering
## survives as the contact-range approach and the no-NavService fallback
## (the M2 house scene). Paths are budgeted per frame; a missed request
## retries shortly and steers straight in the meantime.
func _nav_move(target: Vector3, speed: float, delta: float) -> void:
	_repath_timer -= delta
	var nav: NavService = _director.nav if _director != null else null
	var flat := target - global_position
	flat.y = 0
	if nav == null or flat.length() < 1.6:
		_step_toward(target, speed)
		return
	var goal_moved: bool = _path_goal == Vector3.INF \
		or Vector2(_path_goal.x - target.x, _path_goal.z - target.z).length() > 2.5
	var exhausted: bool = not _nav_direct and _path_i >= _path.size()
	if _repath_timer <= 0.0 and (goal_moved or exhausted or (_path.is_empty() and not _nav_direct)):
		_repath_timer = float(p("nav_repath_interval")) + randf() * 0.2
		if nav.direct_clear(global_position, target):
			_nav_direct = true
			_path = PackedVector3Array()
			_path_goal = target
		else:
			var fresh := nav.path(global_position, target)
			if fresh.is_empty():
				_repath_timer = 0.15   # budget miss / no route: retry soon
			else:
				_path = fresh
				_path_i = 0
				_path_goal = target
				_nav_direct = false
	if _nav_direct or _path.is_empty():
		_step_toward(target, speed)
		return
	while _path_i < _path.size():
		var wp := _path[_path_i]
		if Vector2(wp.x - global_position.x, wp.z - global_position.z).length() < 0.45:
			_path_i += 1
			continue
		_step_toward(Vector3(wp.x, global_position.y, wp.z), speed)
		return
	_step_toward(target, speed)


func _drop_path() -> void:
	_path = PackedVector3Array()
	_path_i = 0
	_path_goal = Vector3.INF
	_nav_direct = false
	_repath_timer = 0.0


func _bump_check() -> void:
	if _bump_timer > 0.0 or get_slide_collision_count() == 0:
		return
	for i in get_slide_collision_count():
		var collider := get_slide_collision(i).get_collider()
		if collider is StaticBody3D or collider is Interactable:
			_bump_timer = 1.6
			if _director != null:
				var kind := "door_thump" if collider is Interactable and collider.kind == "door" else "bump"
				_director.bus.emit_micro(global_position, 7.0, kind, zombie_id)
			# Walking into geometry: pick a new wander goal instead of pushing.
			if state == "wander":
				_has_goal = false
			return


# ------------------------------------------------------------- interactions

func apply_stagger(from_direction: Vector3, knockback_strength: float) -> void:
	if state == "dead":
		return
	if state == "grabbing" and _director != null:
		_director.release_grab(self)
	state = "staggered"
	_stagger_timer = 1.2
	_knockback = from_direction.normalized() * knockback_strength
	anim_name = "HitReact"


func apply_hit(from_direction: Vector3) -> bool:
	## Returns true if this hit killed the zombie.
	hits_taken += 1
	if hits_taken >= int(p("z_hits_to_kill")):
		die()
		return true
	apply_stagger(from_direction, 2.2)
	return false


func die() -> void:
	if state == "grabbing" and _director != null:
		_director.release_grab(self)
	state = "dead"
	anim_name = "Death"
	velocity = Vector3.ZERO
	collision_layer = 0
	collision_mask = 0
	set_physics_process(false)


## Client-side death visual (host drives via RPC).
func play_death_remote() -> void:
	state = "dead"
	anim_name = "Death"
	if _anim != null and _anim.has_animation("Death"):
		_anim.play("Death", 0.1)
