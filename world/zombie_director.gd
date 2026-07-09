class_name ZombieDirector
extends Node
## HOST-ONLY. The embodiment law's enforcement point, mirroring the streaming
## law: the sim's counts are the only authority; embodied zombies are counts
## temporarily living outside SimWorld's fields as bodies. Every embodiment
## draws down an abstract pool, every dissolution returns survivors (folding
## rule in SimWorld.return_zombies), every kill decrements permanently with an
## event-log row. At any instant:
##   ambient + hordes + drifters + embodied == initial - killed.
##
## Also owns: the sight service zombies query, grab/downed/revive state,
## melee/shove resolution, the horde embodiment cap with death-fed
## replacements, and the AI instrumentation the overlay shows.

var bus: NoiseBus
var players_node: Node3D
var zombies_node: Node3D
var streamer: StreamingManager

var stats_perception := 0        # perception checks this frame window
var stats_ai_updates := 0        # AI ticks this frame window
var stats := { "embodied": 0, "ai_per_frame": 0.0, "perception_per_frame": 0.0,
	"chases": 0, "kills": 0, "max_embodied": 0 }
var stats_chases := 0
var chase_targets := {}          # peer -> times chased (MP perception acceptance)

var _tuning: Dictionary
var _rng := RandomNumberGenerator.new()
var _next_zombie_id := 1
var _tick_timer := 0.0
var _frame_counter := 0
var _grabs := {}                 # peer -> { zombies: [Zombie], presses: int, window: float }
var _downed := {}                # peer -> { timer: float }
var _corpses := {}               # zombie_id -> countdown
var _melee_pending := {}         # peer -> { timer: float, dir: Vector3 }


func setup(p_bus: NoiseBus, p_players: Node3D, p_zombies: Node3D, p_streamer: StreamingManager) -> void:
	bus = p_bus
	players_node = p_players
	zombies_node = p_zombies
	streamer = p_streamer
	_tuning = JSON.parse_string(FileAccess.get_file_as_string("res://data/worldgen_params.json")).tuning
	_rng.seed = hash("director:%d" % (SimClock.world.world_seed if SimClock.world != null else 0))


func p(key: String):
	return _tuning[key]


# ------------------------------------------------------------ player queries

func player_position(peer: int) -> Vector3:
	var body := players_node.get_node_or_null(str(peer))
	return body.global_position if body != null else Vector3(1e9, 0, 1e9)


func nearest_player_dist(pos: Vector3) -> float:
	var best := 1e9
	for body in players_node.get_children():
		best = minf(best, pos.distance_to(body.global_position))
	return best


## Sight service: which player (if any) this zombie sees right now.
## Cone + range scaled by target profile (crouch/sprint) and light, then a
## line-of-sight ray. Light model is deliberately simple (day/night by sim
## clock + a flat interior factor) — noted in DESIGN.md.
func visible_player(zombie: Zombie) -> int:
	var eye: Vector3 = zombie.global_position + Vector3(0, 1.4, 0)
	var forward := Vector3(-sin(zombie.rotation.y), 0, -cos(zombie.rotation.y))
	var light := 1.0
	if SimClock.world != null:
		var minutes: int = SimClock.world.minutes_of_day()
		if minutes < 360 or minutes >= 1200:
			light = float(p("night_sight_factor"))
	if zombie.home_building != -1:
		light *= float(p("interior_sight_factor"))
	var space := zombie.get_world_3d().direct_space_state
	for body in players_node.get_children():
		if body.get("is_downed") == true:
			continue
		var profile := 1.0
		if body.get("is_crouching") == true:
			profile = float(p("crouch_profile"))
		elif body.get("is_sprinting") == true:
			profile = float(p("sprint_profile"))
		var range_now: float = float(p("z_sight_range")) * profile * light
		var to_target: Vector3 = body.global_position + Vector3(0, 1.2, 0) - eye
		if to_target.length() > range_now:
			continue
		var flat := Vector3(to_target.x, 0, to_target.z).normalized()
		if forward.dot(flat) < cos(deg_to_rad(float(p("z_fov_deg")) * 0.5)):
			continue
		var query := PhysicsRayQueryParameters3D.create(eye, body.global_position + Vector3(0, 1.2, 0))
		query.exclude = [zombie.get_rid(), body.get_rid()]
		var hit := space.intersect_ray(query)
		if hit.is_empty() or hit.collider == body:
			return int(str(body.name))
	return -1


func note_chase_target(peer: int) -> void:
	chase_targets[peer] = int(chase_targets.get(peer, 0)) + 1


# --------------------------------------------------------------- main tick

func _process(delta: float) -> void:
	if not multiplayer.is_server() or SimClock.world == null:
		return
	_frame_counter += 1
	if _frame_counter >= 30:
		stats.ai_per_frame = float(stats_ai_updates) / _frame_counter
		stats.perception_per_frame = float(stats_perception) / _frame_counter
		stats_ai_updates = 0
		stats_perception = 0
		_frame_counter = 0
	stats.chases = stats_chases
	stats.embodied = _alive_count()
	stats.max_embodied = maxi(stats.max_embodied, stats.embodied)

	_tick_grabs(delta)
	_tick_downed(delta)
	_tick_melee(delta)
	_tick_corpses(delta)

	_tick_timer -= delta
	if _tick_timer <= 0.0:
		_tick_timer = 0.5
		_embodiment_tick()


func _alive_count() -> int:
	var count := 0
	for zombie in zombies_node.get_children():
		if zombie.state != "dead":
			count += 1
	return count


# ----------------------------------------------------- embodiment / dissolve

func _embodiment_tick() -> void:
	var world := SimClock.world
	var embody_r := float(p("embody_radius"))
	var dissolve_r := float(p("dissolve_radius"))
	var cap := int(p("embody_cap_global"))

	# Dissolution first: survivors fold back into abstract counts.
	for zombie in zombies_node.get_children():
		if zombie.state == "dead":
			continue
		if nearest_player_dist(zombie.global_position) > dissolve_r:
			world.return_zombies(zombie.source_kind, zombie.source_id, 1.0,
				zombie.global_position.x, zombie.global_position.z)
			_despawn(zombie)

	var alive := _alive_count()
	if alive >= cap:
		return

	# Horde embodiment: capped, remainder held abstract at the horde's edge;
	# deaths free slots that this same pass refills (the feed-in rule).
	for horde_id in world.hordes.keys():
		var horde: Dictionary = world.hordes[horde_id]
		var horde_pos := Vector3(horde.x, 0, horde.y)
		if _dist_to_any_player(horde_pos) > embody_r:
			continue
		var from_this := _embodied_from("horde", horde_id)
		var want: int = mini(int(p("embody_cap_horde")) - from_this, cap - alive)
		want = mini(want, int(floor(horde.size)))
		for i in want:
			var drawn := world.draw_horde(horde_id, 1.0)
			if drawn < 1.0:
				# Never leak fractions: partial draws go straight back.
				world.return_zombies("horde", horde_id, drawn, horde.x, horde.y)
				break
			_spawn_zombie(_horde_spawn_pos(horde_pos), "horde", horde_id, -1)
			alive += 1

	# Ambient embodiment: per-player allotment drawn from the player's region,
	# spawned on a ring outside min distance and out of view; a seeded
	# fraction spawns inside fully-assembled buildings.
	for body in players_node.get_children():
		if body.get("is_downed") == true:
			continue
		var ppos: Vector3 = body.global_position
		var region_id := world.nearest_region_id(ppos.x, ppos.z)
		var nearby := _embodied_near(ppos, dissolve_r, "region")
		var want: int = mini(int(p("embody_ambient_per_player")) - nearby, cap - alive)
		for i in want:
			var drawn := world.draw_ambient(region_id, 1.0)
			if drawn < 1.0:
				world.return_zombies("region", region_id, drawn, ppos.x, ppos.z)
				break
			var interior: bool = _rng.randf() < float(p("embody_interior_fraction"))
			var building_id := _pick_interior_building(ppos) if interior else -1
			var at: Vector3
			if building_id != -1:
				at = _interior_spawn_pos(building_id)
			else:
				at = _ring_spawn_pos(ppos)
			if at == Vector3.INF:
				world.return_zombies("region", region_id, 1.0, ppos.x, ppos.z)
				break
			_spawn_zombie(at, "region", region_id, building_id)
			alive += 1


func _dist_to_any_player(pos: Vector3) -> float:
	return nearest_player_dist(pos)


func _embodied_from(kind: String, id: int) -> int:
	var count := 0
	for zombie in zombies_node.get_children():
		if zombie.state != "dead" and zombie.source_kind == kind and zombie.source_id == id:
			count += 1
	return count


func _embodied_near(pos: Vector3, radius: float, kind: String) -> int:
	var count := 0
	for zombie in zombies_node.get_children():
		if zombie.state != "dead" and zombie.source_kind == kind \
				and zombie.global_position.distance_to(pos) < radius:
			count += 1
	return count


func _ring_spawn_pos(around: Vector3) -> Vector3:
	var min_d := float(p("embody_min_spawn_dist"))
	for attempt in 14:
		var angle := _rng.randf() * TAU
		var dist := _rng.randf_range(min_d, float(p("embody_radius")) - 2.0)
		var at := around + Vector3(cos(angle), 0, sin(angle)) * dist
		if _spawn_ok(at, min_d):
			return at
	return Vector3.INF


func _horde_spawn_pos(horde_pos: Vector3) -> Vector3:
	for attempt in 10:
		var angle := _rng.randf() * TAU
		var at := horde_pos + Vector3(cos(angle), 0, sin(angle)) * _rng.randf_range(6.0, 18.0)
		if _spawn_ok(at, 8.0):
			return at
	return horde_pos + Vector3(_rng.randf_range(-10, 10), 0, _rng.randf_range(-10, 10))


## Never spawn close to, or in the forward view of, any player — zombies must
## never pop in visibly (embodiment radius sits inside full-assembly radius).
func _spawn_ok(at: Vector3, min_d: float) -> bool:
	for body in players_node.get_children():
		var to_spawn: Vector3 = at - body.global_position
		if to_spawn.length() < min_d:
			return false
		var forward := Vector3(-sin(body.rotation.y), 0, -cos(body.rotation.y))
		if to_spawn.normalized().dot(forward) > 0.35 and to_spawn.length() < 55.0:
			return false
	return true


func _pick_interior_building(near: Vector3) -> int:
	if streamer == null or SimClock.world == null:
		return -1
	var candidates := []
	for building_id in SimClock.world.buildings:
		if not streamer.is_full(building_id):
			continue
		var b: Dictionary = SimClock.world.buildings[building_id]
		if Vector3(b.x, 0, b.y).distance_to(near) < float(p("embody_radius")):
			candidates.append(building_id)
	if candidates.is_empty():
		return -1
	return candidates[_rng.randi_range(0, candidates.size() - 1)]


func _interior_spawn_pos(building_id: int) -> Vector3:
	var rec: Dictionary = streamer.records[building_id]
	var size: Array = rec.plan_result.report.size
	var half := Vector2(float(size[0]), float(size[1]))
	var at := Vector3(rec.pos.x + _rng.randf_range(-half.x + 1.5, half.x - 1.5), 0,
		rec.pos.y + _rng.randf_range(-half.y + 1.5, half.y - 1.5))
	return at


func building_rect(building_id: int) -> Rect2:
	if streamer == null or not streamer.records.has(building_id):
		return Rect2()
	var rec: Dictionary = streamer.records[building_id]
	if rec.plan_result == null:
		return Rect2()
	var size: Array = rec.plan_result.report.size
	return Rect2(rec.pos.x - float(size[0]), rec.pos.y - float(size[1]),
		float(size[0]) * 2.0, float(size[1]) * 2.0)


func _spawn_zombie(at: Vector3, source_kind: String, source_id: int, building_id: int) -> void:
	var zombie := Zombie.new()
	zombie.zombie_id = _next_zombie_id
	_next_zombie_id += 1
	zombie.name = "Z%d" % zombie.zombie_id
	zombie.variant = _rng.randi_range(0, 9) % 3 if _rng.randf() < 0.18 else _rng.randi_range(0, 1)
	zombie.tint = _rng.randf()
	zombie.source_kind = source_kind
	zombie.source_id = source_id
	zombie.home_building = building_id
	if building_id != -1:
		zombie.home_rect = building_rect(building_id)
	zombie.position = at
	zombie.rotation.y = _rng.randf() * TAU
	zombie.setup_director(self)
	zombies_node.add_child(zombie, true)
	Net.broadcast_zombie_spawn(_zombie_spawn_data(zombie))


func _zombie_spawn_data(zombie: Zombie) -> Dictionary:
	return { "id": zombie.zombie_id, "variant": zombie.variant, "tint": zombie.tint,
		"pos": zombie.position, "yaw": zombie.rotation.y }


## Late joiners get the current roster (per-building readiness doesn't apply
## to zombies — they're world-level, gated only on scene readiness).
func roster() -> Array:
	var out := []
	for zombie in zombies_node.get_children():
		if zombie.state != "dead":
			out.append(_zombie_spawn_data(zombie))
	return out


func _despawn(zombie: Zombie) -> void:
	Net.broadcast_zombie_despawn(zombie.zombie_id)
	zombie.queue_free()


# ------------------------------------------------------------------- combat

func do_shove(peer: int) -> void:
	var body := players_node.get_node_or_null(str(peer))
	if body == null or _downed.has(peer):
		return
	var origin: Vector3 = body.global_position
	var forward := Vector3(-sin(body.rotation.y), 0, -cos(body.rotation.y))
	var hit_any := false
	for zombie in zombies_node.get_children():
		if zombie.state == "dead":
			continue
		var to_zombie: Vector3 = zombie.global_position - origin
		to_zombie.y = 0
		if to_zombie.length() < float(p("shove_range")) and forward.dot(to_zombie.normalized()) > 0.4:
			zombie.apply_stagger(to_zombie, 4.0)
			hit_any = true
			break   # shove staggers ONE zombie
	bus.emit_loud(origin, 14.0, "shove", float(p("shove_noise")), peer)
	Net.push_action_result(peer, "shove", hit_any)


## Melee: host runs the wind-up; the hit lands when it expires.
func do_attack(peer: int) -> void:
	if _melee_pending.has(peer) or _downed.has(peer) or _grabs.has(peer):
		return
	if SimClock.world == null or SimClock.world.player_inventory(Net.player_id_for(peer)).is_empty():
		pass
	# Weapon check: must carry the crowbar.
	var inv: Dictionary = SimClock.world.player_inventory(Net.player_id_for(peer))
	var has_crowbar := false
	for item_id in inv:
		if SimClock.world.items[item_id].name == "crowbar":
			has_crowbar = true
	if not has_crowbar:
		Net.push_action_result(peer, "attack_no_weapon", false)
		return
	_melee_pending[peer] = { "timer": float(p("melee_windup")) }
	Net.push_action_result(peer, "attack_windup", true)


func _tick_melee(delta: float) -> void:
	for peer in _melee_pending.keys():
		var pending: Dictionary = _melee_pending[peer]
		pending.timer -= delta
		if pending.timer > 0.0:
			continue
		_melee_pending.erase(peer)
		var body := players_node.get_node_or_null(str(peer))
		if body == null:
			continue
		var origin: Vector3 = body.global_position
		var forward := Vector3(-sin(body.rotation.y), 0, -cos(body.rotation.y))
		var killed := false
		var connected := false
		for zombie in zombies_node.get_children():
			if zombie.state == "dead":
				continue
			var to_zombie: Vector3 = zombie.global_position - origin
			to_zombie.y = 0
			if to_zombie.length() < float(p("melee_range")) and forward.dot(to_zombie.normalized()) > 0.35:
				connected = true
				if zombie.apply_hit(to_zombie):
					killed = true
					_on_zombie_killed(zombie, peer)
				break   # one target per swing
		bus.emit_loud(origin, 18.0, "melee_impact" if connected else "melee_whiff",
			float(p("melee_noise")) if connected else 8.0, peer)
		Net.push_action_result(peer, "attack_hit" if connected else "attack_miss", killed)


func _on_zombie_killed(zombie: Zombie, peer: int) -> void:
	SimClock.world.kill_zombie(zombie.source_kind, zombie.source_id, Net.player_id_for(peer),
		zombie.global_position.x, zombie.global_position.z)
	stats.kills += 1
	_corpses[zombie.zombie_id] = float(p("corpse_despawn"))
	Net.broadcast_zombie_dead(zombie.zombie_id)


func _tick_corpses(delta: float) -> void:
	for zombie_id in _corpses.keys():
		_corpses[zombie_id] -= delta
		if _corpses[zombie_id] <= 0.0:
			_corpses.erase(zombie_id)
			var corpse := zombies_node.get_node_or_null("Z%d" % zombie_id)
			if corpse != null:
				Net.broadcast_zombie_despawn(zombie_id)
				corpse.queue_free()


# ---------------------------------------------------- grabs, downed, revive

func try_grab(zombie: Zombie, peer: int) -> bool:
	if _downed.has(peer):
		return false
	if not _grabs.has(peer):
		_grabs[peer] = { "zombies": [], "presses": 0, "window": float(p("struggle_window")) }
	var grab: Dictionary = _grabs[peer]
	if grab.zombies.size() >= 4 or grab.zombies.has(zombie):
		return false
	grab.zombies.append(zombie)
	zombie.grabbed_peer = peer
	if grab.zombies.size() >= 3:
		_go_down(peer)
		return true
	_push_grab(peer)
	return true


func release_grab(zombie: Zombie) -> void:
	var peer: int = zombie.grabbed_peer
	zombie.grabbed_peer = -1
	if zombie.state == "grabbing":
		zombie.state = "search"
		zombie._state_timer = 2.0
	if not _grabs.has(peer):
		return
	_grabs[peer].zombies.erase(zombie)
	if _grabs[peer].zombies.is_empty():
		_grabs.erase(peer)
		Net.push_grab_state(peer, 0, 0)
	else:
		_push_grab(peer)


func _push_grab(peer: int) -> void:
	var grab: Dictionary = _grabs[peer]
	var needed: int = int(p("struggle_presses_base")) \
		+ int(p("struggle_presses_per_extra")) * (grab.zombies.size() - 1)
	Net.push_grab_state(peer, grab.zombies.size(), maxi(0, needed - grab.presses))


func on_struggle(peer: int) -> void:
	if not _grabs.has(peer):
		return
	var grab: Dictionary = _grabs[peer]
	grab.presses += 1
	var needed: int = int(p("struggle_presses_base")) \
		+ int(p("struggle_presses_per_extra")) * (grab.zombies.size() - 1)
	if grab.presses >= needed:
		# Broke free: everything latched gets staggered away.
		for zombie in grab.zombies.duplicate():
			zombie.grabbed_peer = -1
			zombie.apply_stagger(zombie.global_position - player_position(peer), 3.0)
		_grabs.erase(peer)
		Net.push_grab_state(peer, 0, 0)
	else:
		_push_grab(peer)


func _tick_grabs(delta: float) -> void:
	for peer in _grabs.keys():
		var grab: Dictionary = _grabs[peer]
		grab.zombies = grab.zombies.filter(func(z): return is_instance_valid(z) and z.state == "grabbing")
		if grab.zombies.is_empty():
			_grabs.erase(peer)
			Net.push_grab_state(peer, 0, 0)
			continue
		grab.window -= delta
		if grab.window <= 0.0:
			_go_down(peer)


func _go_down(peer: int) -> void:
	if _downed.has(peer):
		return
	if _grabs.has(peer):
		for zombie in _grabs[peer].zombies:
			if is_instance_valid(zombie):
				zombie.grabbed_peer = -1
				zombie.state = "wander"   # placeholder mercy: no injuries yet (M5)
				zombie._has_goal = false
		_grabs.erase(peer)
	_downed[peer] = { "timer": float(p("downed_timeout")) }
	SimClock.world.log_event("player", "Survivor %d was dragged down by the dead." % Net.player_id_for(peer))
	Net.push_grab_state(peer, 0, 0)
	Net.push_downed(peer, true)


func _tick_downed(delta: float) -> void:
	for peer in _downed.keys():
		_downed[peer].timer -= delta
		if _downed[peer].timer <= 0.0:
			# Game-over placeholder: respawn at town spawn, inventory intact
			# (real death rules are a later-milestone design decision).
			_downed.erase(peer)
			SimClock.world.log_event("player", "Survivor %d succumbed (placeholder respawn)." % Net.player_id_for(peer))
			Net.push_downed(peer, false)
			Net.push_respawn(peer, _town_spawn())



func is_downed(peer: int) -> bool:
	return _downed.has(peer)


func do_revive(reviver_peer: int, target_peer: int) -> void:
	if not _downed.has(target_peer):
		return
	var reviver := player_position(reviver_peer)
	var target := player_position(target_peer)
	if reviver.distance_to(target) > 3.0:
		SimClock.world.log_event("security", "Rejected out-of-range revive from survivor %d." % reviver_peer)
		return
	_downed.erase(target_peer)
	SimClock.world.log_event("player", "Survivor %d revived survivor %d." % [reviver_peer, target_peer])
	Net.push_downed(target_peer, false)


func _town_spawn() -> Vector3:
	for region_id in SimClock.world.regions:
		var region: Dictionary = SimClock.world.regions[region_id]
		if region.kind == "residential":
			return Vector3(region.cx + 12.0, 0.3, region.cy + 12.0)
	return Vector3.ZERO


## Acceptance helper: force one interior zombie into a specific (assembled)
## building, drawn from the nearest region like any ambient embodiment.
func debug_spawn_interior(building_id: int) -> bool:
	if SimClock.world == null or streamer == null or not streamer.is_full(building_id):
		return false
	var b: Dictionary = SimClock.world.buildings[building_id]
	var region_id: int = SimClock.world.nearest_region_id(b.x, b.y)
	if SimClock.world.draw_ambient(region_id, 1.0) < 1.0:
		return false
	_spawn_zombie(_interior_spawn_pos(building_id), "region", region_id, building_id)
	return true


## Runtime conservation identity, embodied term included.
func audit() -> Dictionary:
	var totals := SimClock.world.zombie_totals()
	totals["embodied"] = _alive_count()
	totals["identity_holds"] = absf(totals.initial - totals.killed
		- (totals.abstract_sum + totals.embodied)) < 0.01
	return totals
