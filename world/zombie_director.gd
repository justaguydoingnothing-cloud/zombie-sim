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
var nav: NavService   # host navigation; null in scenes without it (M2 house)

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
var _grabs := {}                 # peer -> { zombies: [Zombie], presses: int }
var _downed := {}                # peer -> { timer: float }
var _corpses := {}               # zombie_id -> countdown
var _melee_pending := {}         # peer -> { timer: float, dir: Vector3 }

# The body layer's real-time half (M5). Trauma is session shock, not a
# persisted wound: it accumulates from resolved attacks and open bleeding,
# decays with rest and safety, and drops the player at the threshold. The
# persisted conditions live in SimWorld/BodySystem; this dict is the clock
# that ticks between saves.
var _trauma := {}                # peer -> float
var _painkiller := {}            # peer -> seconds remaining
var _fx_cache := {}              # peer -> cached BodySystem.effects
var _fx_timer := 0.0
var stats_attacks := { "attempts": 0, "miss": 0, "shove_off": 0, "scratch": 0,
	"laceration": 0, "grab": 0, "bite": 0 }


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
		# M6: interior light depends on the grid now. A powered interior is
		# lit; a dead region's rooms are properly dark — measurably shorter
		# sight, which cuts both ways.
		var building: Dictionary = SimClock.world.buildings.get(zombie.home_building, {})
		var lit: bool = not building.is_empty() and SimClock.world.region_powered(int(building.region_id))
		light *= float(p("interior_lit_factor")) if lit else float(p("interior_dark_factor"))
	var space := zombie.get_world_3d().direct_space_state
	for body in players_node.get_children():
		if body.get("is_downed") == true:
			continue
		var profile := 1.0
		if body.get("is_sleeping") == true:
			profile = float(p("sleeping_profile"))
		elif body.get("is_crouching") == true:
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
	_tick_body(delta)
	_tick_firearms(delta)
	_drain_director_outbox()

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
	# fraction spawns inside fully-assembled buildings. M7: a Director quiet
	# order halves the allotment; a spawn-bias order weights ring placement
	# toward a bearing (placement was random anyway — same dice, new lean).
	var now_s := Time.get_ticks_msec() / 1000.0
	for body in players_node.get_children():
		if body.get("is_downed") == true:
			continue
		var peer := int(str(body.name))
		var ppos: Vector3 = body.global_position
		var region_id := world.nearest_region_id(ppos.x, ppos.z)
		var nearby := _embodied_near(ppos, dissolve_r, "region")
		var allotment: int = int(p("embody_ambient_per_player"))
		if now_s < _quiet_until:
			allotment = allotment / 2
		var want: int = mini(allotment - nearby, cap - alive)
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
				at = _ring_spawn_pos(ppos, peer)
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


func _ring_spawn_pos(around: Vector3, peer := -1) -> Vector3:
	var min_d := float(p("embody_min_spawn_dist"))
	var bias: Dictionary = _spawn_bias.get(peer, {})
	if not bias.is_empty() and Time.get_ticks_msec() / 1000.0 > float(bias.until):
		_spawn_bias.erase(peer)
		bias = {}
	for attempt in 14:
		var angle := _rng.randf() * TAU
		# Feed-in press (M7): most placements lean toward the player's
		# travel heading — the street ahead thickens. Same constraints,
		# same conservation, same dice.
		if not bias.is_empty() and _rng.randf() < 0.7:
			angle = float(bias.heading) + _rng.randf_range(-0.7, 0.7)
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


## Melee: host runs the wind-up; the hit lands when it expires. Arm wounds
## lengthen the wind-up (condition effects are host truth, M5).
func do_attack(peer: int) -> void:
	if _melee_pending.has(peer) or _downed.has(peer) or _grabs.has(peer):
		return
	if SimClock.world == null:
		return
	var pid := Net.player_id_for(peer)
	var inv: Dictionary = SimClock.world.player_inventory(pid)
	var has_melee := false
	for item_id in inv:
		var item_name: String = SimClock.world.items[item_id].name
		if item_name == "crowbar" or item_name == "machete":
			has_melee = true
	if not has_melee:
		Net.push_action_result(peer, "attack_no_weapon", false)
		return
	var windup: float = float(p("melee_windup")) * float(_effects(pid).windup_mult)
	_melee_pending[peer] = { "timer": windup }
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
	# Killing costs something even when it saves you (M6 morale).
	NeedsSystem.on_kill(SimClock.world, Net.player_id_for(peer))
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


# ------------------------------------------------- attack resolution (M5)
# Each zombie in contact range makes discrete attempts on its own cooldown.
# One hidden host-side roll per attempt — the resolution style is house law:
# d20-ish, never surfaced anywhere. Outcomes flow into the condition stack;
# trauma is the accumulating shock that downs a player, replacing the old
# three-grabs rule (a pile still gets there fast through sheer volume).

var _last_pos := {}              # peer -> Vector3 (host-observed motion)
var _speed := {}                 # peer -> m/s
var _heading := {}               # peer -> radians of last real movement (M7)
var _collapsed := {}             # peer -> true once terminal collapse fired

# M7: Director outbox orders currently being expressed by this scene layer.
var _spawn_bias := {}            # pid -> { heading: float, until: float msec }
var _quiet_until := 0.0          # msec until which ambient embodiment halves


func _effects(pid: int) -> Dictionary:
	if not _fx_cache.has(pid):
		_fx_cache[pid] = BodySystem.effects(SimClock.world, pid)
	return _fx_cache[pid]


func _refresh_fx(pid: int) -> void:
	_fx_cache[pid] = BodySystem.effects(SimClock.world, pid)


func resolve_attack(zombie: Zombie, peer: int) -> void:
	var body := players_node.get_node_or_null(str(peer))
	if body == null or SimClock.world == null:
		return
	var world := SimClock.world
	var pid := Net.player_id_for(peer)
	var grabbed: bool = _grabs.has(peer)
	var downed: bool = _downed.has(peer)
	stats_attacks.attempts += 1

	var mods := 0
	var speed: float = _speed.get(peer, 0.0)
	if body.get("is_sprinting") == true or speed > 4.5:
		mods += int(p("atk_mod_sprinting"))
	elif speed > 0.8:
		mods += int(p("atk_mod_moving"))
	else:
		mods += int(p("atk_mod_still"))
	if _melee_pending.has(peer):
		mods += int(p("atk_mod_mid_swing"))
	var pack := 0
	for other in zombies_node.get_children():
		if other != zombie and other.state != "dead" and not other.is_queued_for_deletion() \
				and other.global_position.distance_to(body.global_position) < 2.0:
			pack += 1
	mods += mini(pack * int(p("atk_mod_per_extra_zombie")), int(p("atk_mod_extra_zombie_cap")))
	if grabbed:
		mods += int(p("atk_mod_grabbed"))
	if downed:
		mods += int(p("atk_mod_downed"))
	if _sleeping.has(peer):
		mods += int(p("atk_mod_sleeping"))   # the vulnerability decision, cashed in
	mods += int(_effects(pid).fever)   # fever raises every hidden-roll difficulty
	mods += int(_effects(pid).roll_penalty)   # exhaustion and despair (M6)

	var margin := _rng.randi_range(1, 20) + mods - 11
	var crawler: bool = Zombie.VARIANTS[zombie.variant % Zombie.VARIANTS.size()].crawler
	bus.emit_micro(zombie.global_position, 9.0, "zombie_snarl", zombie.zombie_id)

	if margin < 0:
		stats_attacks.miss += 1
		return
	if margin <= 2:
		# Shove-off: a stumble, no wound. Sprinting through it can turn an
		# ankle; the shock still registers.
		stats_attacks.shove_off += 1
		add_trauma(peer, float(p("trauma_shove_off")))
		if body.get("is_sprinting") == true and _rng.randf() < float(p("atk_stumble_sprain_chance")):
			var leg := "left_leg" if _rng.randf() < 0.5 else "right_leg"
			BodySystem.add_condition(world, pid, leg, "sprain", 1)
			Net.push_impression(peer, "Your ankle twists under you.")
		_refresh_fx(pid)
		Net.push_stumble(peer, (body.global_position - zombie.global_position).normalized())
		return
	if margin <= 5:
		stats_attacks.scratch += 1
		var location := _roll_location(downed, crawler)
		BodySystem.apply_wound(world, pid, location, "scratch", _rng.randf())
		add_trauma(peer, float(p("trauma_scratch")))
		_refresh_fx(pid)
		Net.push_impression(peer, "Claws rake your %s." % BodySystem.location_label(location))
		return
	if margin <= 8 or (not grabbed and not downed and not _can_grab(zombie, peer)):
		stats_attacks.laceration += 1
		var location := _roll_location(downed, crawler)
		BodySystem.apply_wound(world, pid, location, "laceration", _rng.randf())
		add_trauma(peer, float(p("trauma_laceration")))
		_refresh_fx(pid)
		Net.push_impression(peer, "It tears your %s open." % BodySystem.location_label(location))
		return
	# Margin 9+: a decisive attack. On the free it latches a grab; on the
	# grabbed or downed it is the only doorway to a bite — rare even then.
	if not grabbed and not downed:
		stats_attacks.grab += 1
		if try_grab(zombie, peer):
			zombie.state = "grabbing"
			zombie.anim_name = "Idle_Attack"
		return
	if _rng.randf() < float(p("atk_bite_chance")):
		stats_attacks.bite += 1
		var location := _roll_location(downed, crawler)
		# The establishment roll happens HERE, host-side, and its outcome is
		# written only into host-only truth. Nothing that leaves this machine
		# ever encodes it — the victim knows teeth, not consequence.
		BodySystem.on_bite(world, pid, location,
			_rng.randf() < float(p("strain_establish_chance")))
		add_trauma(peer, float(p("trauma_bite")))
		world.director_note_harm(pid, "bite")   # major wound: grace follows (M7)
		_refresh_fx(pid)
		Net.push_impression(peer, "Teeth sink into your %s." % BodySystem.location_label(location))
	else:
		stats_attacks.laceration += 1
		var location := _roll_location(downed, crawler)
		BodySystem.apply_wound(world, pid, location, "laceration", _rng.randf())
		add_trauma(peer, float(p("trauma_laceration")))
		_refresh_fx(pid)
		Net.push_impression(peer, "It tears your %s open." % BodySystem.location_label(location))


func _can_grab(zombie: Zombie, peer: int) -> bool:
	if _downed.has(peer):
		return false
	if not _grabs.has(peer):
		return true
	return _grabs[peer].zombies.size() < 4 and not _grabs[peer].zombies.has(zombie)


func _roll_location(downed: bool, crawler: bool) -> String:
	var r := _rng.randf()
	var side := "left_" if _rng.randf() < 0.5 else "right_"
	if crawler:
		if r < 0.6: return side + "leg"
		if r < 0.8: return side + "arm"
		if r < 0.95: return "torso"
		return "head"
	if downed:
		if r < 0.25: return side + "arm"
		if r < 0.55: return "torso"
		if r < 0.85: return side + "leg"
		return "head"
	if r < 0.35: return side + "arm"
	if r < 0.65: return "torso"
	if r < 0.9: return side + "leg"
	return "head"


func add_trauma(peer: int, amount: float) -> void:
	var factor: float = float(p("painkiller_factor")) if _painkiller.get(peer, 0.0) > 0.0 else 1.0
	var threshold := float(p("trauma_downed_threshold"))
	_trauma[peer] = clampf(_trauma.get(peer, 0.0) + amount * factor, 0.0, threshold)
	# Violence wakes the sleeping (M6): any landed shock ends the nap.
	if amount > 0.5 and _sleeping.has(peer):
		do_wake(peer, "violence")
	if _trauma[peer] >= threshold and not _downed.has(peer):
		_go_down(peer)


func trauma_of(peer: int) -> float:
	return _trauma.get(peer, 0.0)


## Real-time body clock: host-observed motion, bleeding drain, trauma decay
## with rest and safety, painkiller windows, terminal collapse.
func _tick_body(delta: float) -> void:
	for body in players_node.get_children():
		var peer := int(str(body.name))
		var last: Vector3 = _last_pos.get(peer, body.global_position)
		_speed[peer] = (body.global_position - last).length() / maxf(delta, 0.001)
		if _speed[peer] > 0.5:
			var motion: Vector3 = body.global_position - last
			_heading[peer] = atan2(motion.x, motion.z)
		_last_pos[peer] = body.global_position
		if _painkiller.get(peer, 0.0) > 0.0:
			_painkiller[peer] -= delta

	_fx_timer -= delta
	if _fx_timer > 0.0:
		return
	_fx_timer = 0.5
	_tick_needs_layer()
	for body in players_node.get_children():
		var peer := int(str(body.name))
		var pid := Net.player_id_for(peer)
		_refresh_fx(pid)
		var fx: Dictionary = _fx_cache[pid]
		if not _downed.has(peer):
			if int(fx.bleeding) > 0:
				add_trauma(peer, float(p("trauma_bleed_per_sec")) * int(fx.bleeding) * 0.5)
			else:
				var safe: bool = _nearest_zombie_dist(body.global_position) > float(p("trauma_safe_radius"))
				var rate: float = float(p("trauma_decay_safe")) if safe else float(p("trauma_decay_danger"))
				_trauma[peer] = maxf(0.0, _trauma.get(peer, 0.0) - rate * 0.5)
		# Terminal collapse: the chain's end. The truth stays host-side even
		# now — the body just stops.
		var infection: Dictionary = SimClock.world.infection_states.get(pid, {})
		if not infection.is_empty() and infection.established and int(infection.stage) >= 4 \
				and not _collapsed.has(peer):
			_collapsed[peer] = true
			Net.push_impression(peer, "The world tilts. Your legs are not yours anymore.")
			SimClock.world.log_event("infection", "Survivor %d terminal collapse." % pid)
			if not _downed.has(peer):
				_go_down(peer)
			_downed[peer].timer = minf(_downed[peer].timer, 6.0)
		_push_body_state(peer)


func _nearest_zombie_dist(pos: Vector3) -> float:
	var best := 1e9
	for zombie in zombies_node.get_children():
		if zombie.state != "dead" and not zombie.is_queued_for_deletion():
			best = minf(best, pos.distance_to(zombie.global_position))
	return best


func _genuine_threat(peer: int, pos: Vector3) -> bool:
	for zombie in zombies_node.get_children():
		if zombie.state == "dead" or zombie.is_queued_for_deletion():
			continue
		if pos.distance_to(zombie.global_position) < 8.0:
			return true
		if (zombie.state == "chase" or zombie.state == "grabbing") \
				and zombie.get("_target_peer") == peer \
				and pos.distance_to(zombie.global_position) < 45.0:
			return true
	return false


var _last_body_push := {}        # peer -> hash of last sent payloads
var _last_fever := {}            # peer -> last pushed fever level

const FEVER_IMPRESSIONS := {
	1: "You feel warm. Probably nothing.",
	2: "You are feverish. Your shirt sticks to your back.",
	3: "You are burning up. Sounds reach you as if through water.",
}


## Owner gets symptoms-and-multipliers; everyone gets the visible body.
## SECRECY: both payloads come from BodySystem's presentation functions,
## which by contract never encode infection truth. Fever impressions fire on
## LEVEL CHANGES only (state-change text that repeats rarely), and read the
## same whichever infection is underneath.
func _push_body_state(peer: int) -> void:
	var pid := Net.player_id_for(peer)
	var fx: Dictionary = _effects(pid).duplicate()
	fx["trauma"] = snappedf(_trauma.get(peer, 0.0) / float(p("trauma_downed_threshold")), 0.01)
	fx["painkiller"] = _painkiller.get(peer, 0.0) > 0.0
	fx.erase("roll_penalty")   # host-only: hidden-roll difficulty never ships
	var fever := int(fx.fever)
	if fever > int(_last_fever.get(peer, 0)) and FEVER_IMPRESSIONS.has(fever):
		Net.push_impression(peer, FEVER_IMPRESSIONS[fever])
	_last_fever[peer] = fever
	var appearance := BodySystem.appearance(SimClock.world, pid)
	var key := "%d|%d" % [fx.hash(), appearance.hash()]
	if _last_body_push.get(peer, "") == key:
		return
	_last_body_push[peer] = key
	Net.push_body_state(peer, fx)
	Net.broadcast_appearance(peer, appearance)


# ---------------------------------------------------- grabs, downed, revive

func try_grab(zombie: Zombie, peer: int) -> bool:
	if _downed.has(peer):
		return false
	if not _grabs.has(peer):
		_grabs[peer] = { "zombies": [], "presses": 0 }
	var grab: Dictionary = _grabs[peer]
	if grab.zombies.size() >= 4 or grab.zombies.has(zombie):
		return false
	grab.zombies.append(zombie)
	zombie.grabbed_peer = peer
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


func _tick_grabs(_delta: float) -> void:
	# Since M5 there is no struggle window ticking toward downed — trauma is
	# what downs you, and a held player is taking attack rolls at +grabbed.
	for peer in _grabs.keys():
		var grab: Dictionary = _grabs[peer]
		grab.zombies = grab.zombies.filter(func(z): return is_instance_valid(z) and z.state == "grabbing")
		if grab.zombies.is_empty():
			_grabs.erase(peer)
			Net.push_grab_state(peer, 0, 0)


func _go_down(peer: int) -> void:
	if _downed.has(peer):
		return
	# Downed first, so the parting shots below resolve with the downed
	# modifier — the moment of going under is when the pile can bite.
	_downed[peer] = { "timer": float(p("downed_timeout")) }
	if _grabs.has(peer):
		for zombie in _grabs[peer].zombies:
			if is_instance_valid(zombie):
				zombie.grabbed_peer = -1
				resolve_attack(zombie, peer)
				zombie.state = "search"
				zombie._state_timer = 2.0
				zombie._has_goal = false
		_grabs.erase(peer)
	SimClock.world.log_event("player", "Survivor %d was dragged down by the dead." % Net.player_id_for(peer))
	# The pacing law's harm note (M7): a mandatory grace window follows.
	SimClock.world.director_note_harm(Net.player_id_for(peer), "downed")
	# Watching a partner go under leaves a mark (M6 morale).
	var body := players_node.get_node_or_null(str(peer))
	if body != null:
		for other in players_node.get_children():
			if other != body and other.global_position.distance_to(body.global_position) < 30.0:
				NeedsSystem.on_witness_down(SimClock.world, Net.player_id_for(int(str(other.name))))
	Net.push_grab_state(peer, 0, 0)
	Net.push_downed(peer, true)


func _tick_downed(delta: float) -> void:
	for peer in _downed.keys():
		_downed[peer].timer -= delta
		if _downed[peer].timer <= 0.0:
			# Game-over placeholder: respawn at town spawn, inventory intact,
			# body made whole (real death rules are a later-milestone design
			# decision; a fresh body clears conditions, infection, trauma).
			_downed.erase(peer)
			var pid := Net.player_id_for(peer)
			SimClock.world.player_conditions.erase(pid)
			SimClock.world.infection_states.erase(pid)
			_trauma.erase(peer)
			_painkiller.erase(peer)
			_collapsed.erase(peer)
			_refresh_fx(pid)
			SimClock.world.log_event("player", "Survivor %d succumbed (placeholder respawn)." % pid)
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
	# Back on your feet, not healed: trauma restarts just under the line.
	_trauma[target_peer] = float(p("trauma_downed_threshold")) * 0.6
	SimClock.world.log_event("player", "Survivor %d revived survivor %d." % [reviver_peer, target_peer])
	Net.push_downed(target_peer, false)


# ------------------------------------------------------ needs, sleep (M6)
# The director is the sim's eyes on the scene: every 0.5 s it pushes each
# player's CONTEXT (indoors, powered, darkness, company, exertion) into the
# world as an external input — the sim never touches the scene tree. Sleep
# is the vulnerability decision: a sleeper is defenseless while the world
# runs; if everyone sleeps at once the host fast-forwards time for all.

var _sleeping := {}              # peer -> true
var _ff_by_sleep := false
var _consume_cd := {}            # peer -> msec of last consume
var _need_buckets := {}          # peer -> {need: bucket} for state-change impressions

const NEED_IMPRESSIONS := {
	"hunger": [[0.5, "Your stomach growls."], [0.8, "You are dizzy with hunger."]],
	"thirst": [[0.5, "Your mouth is dry."], [0.75, "Thirst is all you can think about."]],
	"sleep": [[0.55, "Your eyelids keep dropping."], [0.8, "You are running on fumes."]],
}


func do_rest(peer: int, building_id: int) -> void:
	if SimClock.world == null or _downed.has(peer) or _grabs.has(peer) or _sleeping.has(peer):
		return
	var pid := Net.player_id_for(peer)
	if building_id == -1:
		# Bedroll rest: anywhere, if you carry one.
		var bedroll_id := SimClock.world.item_id_by_name("bedroll")
		if SimClock.world.player_inventory(pid).get(bedroll_id, 0) <= 0:
			Net.push_impression(peer, "Nowhere to lie down — you'd need a bedroll out here.")
			return
	_sleeping[peer] = true
	Net.push_sleep_state(peer, true)
	Net.push_impression(peer, "You lie down. The world does not stop with you.")
	SimClock.world.log_event("body", "Survivor %d lay down to sleep." % pid)
	_check_sleep_ff()


func do_wake(peer: int, reason := "chose") -> void:
	if not _sleeping.has(peer):
		return
	_sleeping.erase(peer)
	Net.push_sleep_state(peer, false)
	if reason == "violence":
		Net.push_impression(peer, "You wake to hands on you.")
	_check_sleep_ff()


func is_sleeping(peer: int) -> bool:
	return _sleeping.has(peer)


## Everyone asleep -> the night passes for all (host-arbitrated). Anyone
## awake -> real time, and the sleepers take their chances in it.
func _check_sleep_ff() -> void:
	var bodies := players_node.get_children()
	var all_asleep: bool = not bodies.is_empty()
	for body in bodies:
		if not _sleeping.has(int(str(body.name))):
			all_asleep = false
	if all_asleep and not _ff_by_sleep:
		_ff_by_sleep = true
		SimClock.set_speed(SimClock.Speed.FAST)
	elif not all_asleep and _ff_by_sleep:
		_ff_by_sleep = false
		SimClock.set_speed(SimClock.Speed.NORMAL)


func _tick_needs_layer() -> void:
	var world := SimClock.world
	for body in players_node.get_children():
		var peer := int(str(body.name))
		var pid := Net.player_id_for(peer)
		world.needs_for(pid)   # ensure the row exists from first presence

		# Context: the sim's window into the scene, pushed not pulled.
		var indoors := _is_indoors(body.global_position)
		var region_id: int = world.nearest_region_id(body.global_position.x, body.global_position.z)
		var powered := world.region_powered(region_id)
		var minutes: int = world.minutes_of_day()
		var night: bool = minutes < 360 or minutes >= 1200
		var others := 0
		var company := false
		for other in players_node.get_children():
			if other == body:
				continue
			others += 1
			if other.global_position.distance_to(body.global_position) < 15.0:
				company = true
		world.set_player_context(pid, {
			"indoors": indoors, "powered_interior": indoors and powered,
			"dark": night and (not indoors or not powered),
			"company": company, "isolated": others > 0 and not company,
			"exertion": float(p("need_exertion_factor")) if body.get("is_sprinting") == true else 1.0,
			"trauma01": _trauma.get(peer, 0.0) / float(p("trauma_downed_threshold")),
			"sleeping": _sleeping.has(peer),
			# M7 Director signals: where the body is and whether the world
			# GENUINELY threatens it right now (the safety-recency input) —
			# an oblivious wanderer thirteen meters away is scenery, not
			# threat; a chase or contact range is threat.
			"x": body.global_position.x, "z": body.global_position.z,
			"region": region_id,
			"heading": _heading.get(peer, body.rotation.y),
			"threat_near": _genuine_threat(peer, body.global_position),
		})

		# Deep cold is a real-time emergency once shivering stops.
		if int(_effects(pid).cold) >= 3 and not _downed.has(peer):
			add_trauma(peer, float(p("trauma_cold_per_sec")) * 0.5)

		# Sleep completion: rested through, the reward lands.
		if _sleeping.has(peer):
			var needs: Dictionary = world.needs_for(pid)
			if float(needs.sleep) <= 0.05:
				NeedsSystem.on_safe_sleep(world, pid, indoors)
				do_wake(peer)
				Net.push_impression(peer, "You wake, actually rested, into the same world.")
				_refresh_fx(pid)

		_push_need_impressions(peer, pid)


## Approximate indoors test against static footprints — the host may not
## have remote players' buildings assembled, so this never needs geometry.
func _is_indoors(pos: Vector3) -> bool:
	if SimClock.world == null:
		return false
	for building_id in SimClock.world.buildings:
		var b: Dictionary = SimClock.world.buildings[building_id]
		if absf(pos.x - float(b.x)) > 22.0 or absf(pos.z - float(b.y)) > 22.0:
			continue
		var half: Vector2 = NavService.TYPE_HALF.get(str(b.type), Vector2(7, 4))
		if absf(pos.x - float(b.x)) <= half.x and absf(pos.z - float(b.y)) <= half.y:
			return true
	return false


## Threshold-crossing impressions: state changes only, so they repeat rarely
## by construction (the M5 rule, extended to the needs).
func _push_need_impressions(peer: int, pid: int) -> void:
	var needs: Dictionary = SimClock.world.needs_for(pid)
	if not _need_buckets.has(peer):
		_need_buckets[peer] = {}
	var buckets: Dictionary = _need_buckets[peer]
	for need_name in NEED_IMPRESSIONS:
		var value := float(needs[need_name])
		var level := 0
		var text := ""
		for entry in NEED_IMPRESSIONS[need_name]:
			if value >= float(entry[0]):
				level += 1
				text = entry[1]
		if level > int(buckets.get(need_name, 0)) and text != "":
			Net.push_impression(peer, text)
		buckets[need_name] = level
	# Warmth and morale fall, not climb — their crossings run the other way.
	var warmth := float(needs.warmth)
	var cold_level := (2 if warmth <= float(p("hypothermia_at")) else (1 if warmth < 0.5 else 0))
	if cold_level > int(buckets.get("cold", 0)):
		Net.push_impression(peer, "Cold is soaking into you." if cold_level == 1
			else "You can't stop shaking.")
	buckets["cold"] = cold_level
	var morale := float(needs.morale)
	var low_level := (2 if morale <= float(p("morale_penalty_2_at")) else (1 if morale <= float(p("morale_penalty_1_at")) else 0))
	if low_level > int(buckets.get("low", 0)):
		Net.push_impression(peer, "Everything feels heavier than it should." if low_level == 1
			else "It is hard to remember what any of this is for.")
	buckets["low"] = low_level


func do_consume(peer: int, kind: String) -> void:
	if SimClock.world == null or _downed.has(peer) or _grabs.has(peer) or _sleeping.has(peer):
		return
	var now := Time.get_ticks_msec()
	if now - int(_consume_cd.get(peer, -100000)) < 1200:
		return
	var pid := Net.player_id_for(peer)
	var world := SimClock.world
	var ctx := world.context_for(pid)
	var result: Dictionary
	match kind:
		"drink":
			result = NeedsSystem.consume_drink(world, pid)
		"meal":
			result = NeedsSystem.consume_meal(world, pid, bool(ctx.powered_interior), _rng.randf())
		"comfort":
			result = NeedsSystem.consume_comfort(world, pid)
		_:
			# Auto: the thirstier of the two, water permitting.
			var needs := world.needs_for(pid)
			var water_id := world.item_id_by_name("water_bottle")
			if float(needs.thirst) >= float(needs.hunger) and world.player_inventory(pid).get(water_id, 0) > 0:
				result = NeedsSystem.consume_drink(world, pid)
			else:
				result = NeedsSystem.consume_meal(world, pid, bool(ctx.powered_interior), _rng.randf())
	if result.ok:
		_consume_cd[peer] = now
		_refresh_fx(pid)
		_push_body_state(peer)
	Net.push_impression(peer, result.get("message", result.get("reason", "")))


func do_fill(peer: int, building_id: int) -> void:
	if SimClock.world == null or _downed.has(peer):
		return
	var result := NeedsSystem.fill_bottle(SimClock.world, Net.player_id_for(peer))
	Net.push_impression(peer, result.get("message", result.get("reason", "")))


# -------------------------------------------------- Director outbox (M7)
# The sim's Director speaks only in orders this layer expresses as ORDINARY
# stimuli: a distant shriek is a micro-noise like any zombie's, a spawn bias
# reweights placement the embodiment tick was already rolling randomly, a
# quiet order shrinks the ambient allotment. No private channels, nothing a
# player could forensically tell apart from the world's own behavior.

func _drain_director_outbox() -> void:
	if SimClock.world == null:
		return
	var now := Time.get_ticks_msec() / 1000.0
	for order in SimClock.world.director_outbox:
		match order.kind:
			"horde_vocal":
				# A far-off mass vocalization from the horde's REAL position;
				# radius reaches the nearest player's ears and no further
				# than the sound plausibly carries.
				var at := Vector3(order.x, 0, order.y)
				var reach: float = minf(nearest_player_dist(at) + 25.0, 500.0)
				bus.emit_micro(at, reach, "zombie_shriek")
			"spawn_bias":
				_spawn_bias[int(order.pid)] = { "heading": float(order.heading),
					"until": now + float(order.ticks) }
			"quiet_embodiment":
				_quiet_until = now + float(order.ticks)
	SimClock.world.director_outbox.clear()


# ------------------------------------------------- escalation tier (M7)
# The hidden-roll third outcome, wired: a defined set of risky interactions
# now resolves success / success-with-cost / escalation. Cost is noise — a
# clatter the street hears. Escalation is the PbtA miss made real: the same
# clatter PLUS a Director trigger, so failure stops meaning "nothing
# happened" and starts meaning "the world answers". Exhaustion and despair
# (the M6 roll penalty) make fumbles likelier, which is exactly fair.
# Wired interactions (documented in DESIGN.md): opening noisy container
# types, treating under pressure, reloading in contact, and opening a
# barricaded building's door (forced entry).

const NOISY_CONTAINERS := ["garage", "display_case", "shelf", "store_shelf"]
const ESCALATION_LINES := {
	"noisy_container": "The whole shelf comes down behind you.",
	"treatment_pressure": "Your hands shake; the wrapper tears loud as a shot.",
	"reload_contact": "The magazine slips — brass rings across the floor.",
	"forced_entry": "The plank splits with a crack that carries.",
}
const COST_LINES := {
	"noisy_container": "Something metal clatters out and rolls.",
	"treatment_pressure": "You fumble it once. The sound seems enormous.",
	"reload_contact": "The reload goes ugly — a scrape, a click, too slow.",
	"forced_entry": "The wood groans loud before it gives.",
}

var _last_risk_roll := {}        # peer -> msec (no spam-rolling one shelf)


func roll_interaction(peer: int, kind: String, pos: Vector3, forced_roll := -1) -> String:
	if SimClock.world == null:
		return "ok"
	var now := Time.get_ticks_msec()
	if forced_roll <= 0 and now - int(_last_risk_roll.get(peer, -100000)) < 4000:
		return "ok"
	_last_risk_roll[peer] = now
	var pid := Net.player_id_for(peer)
	var roll: int = forced_roll if forced_roll > 0 else _rng.randi_range(1, 20)
	roll -= int(_effects(pid).roll_penalty)
	if roll <= int(p("escalation_fail_at")):
		bus.emit_loud(pos, float(p("clatter_noise_micro")), "clatter",
			float(p("clatter_noise_sim")), pid)
		SimClock.world.director_trigger(pid, pos.x, pos.z, kind)
		Net.push_impression(peer, ESCALATION_LINES.get(kind, "That was far too loud."))
		return "escalation"
	if roll <= int(p("escalation_cost_at")):
		bus.emit_loud(pos, float(p("clatter_noise_micro")), "clatter",
			float(p("clatter_noise_sim")), pid)
		Net.push_impression(peer, COST_LINES.get(kind, "A clatter — you freeze, listening."))
		return "cost"
	return "ok"


## Container-open risk: only the noisy types roll.
func on_container_opened(peer: int, container_id: int) -> void:
	if SimClock.world == null or not SimClock.world.containers.has(container_id):
		return
	var container: Dictionary = SimClock.world.containers[container_id]
	if not NOISY_CONTAINERS.has(str(container.type)):
		return
	var b: Dictionary = SimClock.world.buildings[container.building_id]
	roll_interaction(peer, "noisy_container", Vector3(b.x, 0, b.y))


## Door-open risk: forced entry on barricaded-scenario buildings (host only
## knows the scenario for geometry inside its own bubble; outside it, the
## door is just a door).
func on_door_opened(peer: int, building_id: int) -> void:
	if streamer == null or not streamer.records.has(building_id):
		return
	var rec: Dictionary = streamer.records[building_id]
	if rec.plan_result == null or str(rec.plan_result.report.scenario) != "barricaded":
		return
	roll_interaction(peer, "forced_entry", Vector3(rec.pos.x, 0, rec.pos.y))


# ------------------------------------------------ treatment and amputation
# Hold-durations run on the requesting client (same trust model as revive
# and struggle cadence — documented); the host validates range, items,
# conditions, and rate-limits the requests. Medicine comes from the
# TREATER's inventory: co-op medicine means bringing the bandages to you.

var _last_treat := {}            # treater peer -> msec of last accepted treat


func do_treat(treater_peer: int, target_peer: int, item_name: String) -> void:
	if SimClock.world == null or _downed.has(treater_peer):
		return
	var now := Time.get_ticks_msec()
	if now - int(_last_treat.get(treater_peer, -100000)) < int(float(p("treat_min_interval")) * 1000.0):
		return
	var treater := players_node.get_node_or_null(str(treater_peer))
	var target := players_node.get_node_or_null(str(target_peer))
	if treater == null or target == null:
		return
	if treater_peer != target_peer \
			and treater.global_position.distance_to(target.global_position) > 3.0:
		SimClock.world.log_event("security", "Rejected out-of-range treat from survivor %d." % treater_peer)
		return
	var treater_pid := Net.player_id_for(treater_peer)
	var target_pid := Net.player_id_for(target_peer)
	var result: Dictionary
	if item_name != "":
		result = BodySystem.treat(SimClock.world, treater_pid, target_pid, item_name)
	else:
		# Auto-triage: first carried item that actually helps. Antibiotics
		# only volunteer against a fever (the SYMPTOM — a strain fever
		# qualifies too, and consuming them uselessly against it is the
		# gamble); painkillers only when the shakes are bad.
		result = { "ok": false, "reason": "Nothing that would help." }
		for candidate in ["bandages", "first_aid_kit", "disinfectant", "splint", "antibiotics"]:
			if candidate == "antibiotics" and int(_effects(target_pid).fever) <= 0:
				continue
			var item_id := SimClock.world.item_id_by_name(candidate)
			if SimClock.world.player_inventory(treater_pid).get(item_id, 0) <= 0:
				continue
			result = BodySystem.treat(SimClock.world, treater_pid, target_pid, candidate)
			if result.ok:
				break
		if not result.ok and _trauma.get(target_peer, 0.0) > 40.0:
			result = BodySystem.treat(SimClock.world, treater_pid, target_pid, "painkillers")
	if result.ok:
		_last_treat[treater_peer] = now
		if result.get("buff", "") == "painkiller":
			_painkiller[target_peer] = float(p("painkiller_duration"))
		_refresh_fx(target_pid)
		if treater_peer != target_peer:
			Net.push_impression(target_peer, "Hands steadier than yours see to it. %s" % result.message)
		_push_body_state(target_peer)
		# Treatment under pressure (M7): working on a body with the dead
		# this close is a risky interaction.
		if _nearest_zombie_dist(treater.global_position) < 15.0:
			roll_interaction(treater_peer, "treatment_pressure", treater.global_position)
	Net.push_treat_result(treater_peer, result)


func do_amputate(requester_peer: int, target_peer: int, location: String) -> void:
	if SimClock.world == null or _downed.has(requester_peer):
		return
	var requester := players_node.get_node_or_null(str(requester_peer))
	var target := players_node.get_node_or_null(str(target_peer))
	if requester == null or target == null:
		return
	if requester_peer != target_peer \
			and requester.global_position.distance_to(target.global_position) > 3.0:
		SimClock.world.log_event("security", "Rejected out-of-range amputation from survivor %d." % requester_peer)
		return
	# The blade is the requester's problem: self-amputation needs your own.
	var requester_pid := Net.player_id_for(requester_peer)
	var machete_id := SimClock.world.item_id_by_name("machete")
	if SimClock.world.player_inventory(requester_pid).get(machete_id, 0) <= 0:
		Net.push_treat_result(requester_peer, { "ok": false, "reason": "You need a blade for that." })
		return
	var target_pid := Net.player_id_for(target_peer)
	# Clients don't pick limbs (they don't hold the condition truth): an
	# empty location means "the freshest limb bite still inside the window".
	if location == "":
		var best_tick := -1
		for row in SimClock.world.conditions_for(target_pid):
			if row.condition == "bite" and BodySystem.LIMBS.has(row.location) \
					and int(row.tick_applied) > best_tick \
					and SimClock.world.current_tick - int(row.tick_applied) <= int(p("amputation_window_ticks")):
				best_tick = int(row.tick_applied)
				location = row.location
		if location == "":
			Net.push_treat_result(requester_peer, { "ok": false, "reason": "No fresh bite worth the blade." })
			return
	# The prevention roll is hidden like every other roll in this file; the
	# result dict's chain_severed never leaves the host (see push below).
	var prevented: bool = _rng.randf() < float(p("amputation_prevent_chance"))
	var result := BodySystem.amputate(SimClock.world, target_pid, location, prevented)
	if not result.ok:
		Net.push_treat_result(requester_peer, { "ok": false, "reason": result.reason })
		return
	add_trauma(target_peer, float(p("trauma_amputation")))
	_refresh_fx(target_pid)
	Net.push_impression(target_peer, "White fire, then nothing where your %s was." %
		BodySystem.location_label(location))
	# SECRECY: the pushed result says only that the limb came off — whether
	# the chain was severed is exactly what nobody gets to know.
	Net.push_treat_result(requester_peer, { "ok": true, "message": "It's done." })
	_push_body_state(target_peer)
	bus.emit_loud(target.global_position, 24.0, "scream", 20.0, target_pid)


# ------------------------------------------------------------ firearms (M5)
# One pistol, host-resolved raycasts, and the loudest event in the game. The
# magazine is session pacing only: rounds stay in the owner's inventory and
# are consumed (ledgered) per shot, so conservation never sees a magazine.

var _pistol_mag := {}            # peer -> rounds chambered (session state)
var _pistol_cd := {}             # peer -> cooldown seconds
var _reloading := {}             # peer -> seconds left


func pistol_mag(peer: int) -> int:
	return _pistol_mag.get(peer, 0)


func do_shoot(peer: int) -> void:
	if SimClock.world == null or _downed.has(peer) or _grabs.has(peer):
		return
	if _pistol_cd.get(peer, 0.0) > 0.0 or _reloading.has(peer):
		return
	var body := players_node.get_node_or_null(str(peer))
	if body == null:
		return
	var pid := Net.player_id_for(peer)
	var inv := SimClock.world.player_inventory(pid)
	var pistol_id := SimClock.world.item_id_by_name("pistol")
	var ammo_id := SimClock.world.item_id_by_name("pistol_ammo")
	if inv.get(pistol_id, 0) <= 0:
		Net.push_action_result(peer, "shoot_no_pistol", false)
		return
	if _pistol_mag.get(peer, 0) <= 0:
		Net.push_action_result(peer, "shoot_empty", false)
		return
	if SimClock.world.consume_item("player:%d" % pid, inv, ammo_id, 1, "gunshot") < 1:
		_pistol_mag[peer] = 0
		Net.push_action_result(peer, "shoot_empty", false)
		return
	_pistol_mag[peer] = _pistol_mag[peer] - 1
	_pistol_cd[peer] = float(p("pistol_cooldown"))

	# Muzzle ray from the synced head: yaw from the body, pitch from the
	# replicated head tilt. Bodies are excluded — no friendly fire this
	# milestone (noted in DESIGN.md).
	var origin: Vector3 = body.global_position + Vector3(0, 1.55, 0)
	var pitch: float = float(body.get("sync_pitch"))
	var direction := Basis(Vector3.UP, body.rotation.y) * Basis(Vector3.RIGHT, pitch) * Vector3(0, 0, -1)
	var query := PhysicsRayQueryParameters3D.create(origin, origin + direction * float(p("pistol_range")))
	var excludes: Array[RID] = []
	for player in players_node.get_children():
		excludes.append(player.get_rid())
	query.exclude = excludes
	var hit: Dictionary = body.get_world_3d().direct_space_state.intersect_ray(query)

	var outcome := "shot_miss"
	if hit and hit.collider is Zombie and hit.collider.state != "dead":
		var zombie: Zombie = hit.collider
		var local_y: float = hit.position.y - zombie.global_position.y
		if local_y > 1.25:
			# Headshot: decisive.
			zombie.die()
			_on_zombie_killed(zombie, peer)
			outcome = "shot_kill"
		elif local_y > 0.65:
			# Body: two hits' worth — drops on the wounded, staggers the rest.
			zombie.hits_taken += 2
			if zombie.hits_taken >= int(p("z_hits_to_kill")):
				zombie.die()
				_on_zombie_killed(zombie, peer)
				outcome = "shot_kill"
			else:
				zombie.apply_stagger(zombie.global_position - origin, 3.2)
				outcome = "shot_hit"
		else:
			# Limb: a stagger and a wound.
			if zombie.apply_hit(zombie.global_position - origin):
				_on_zombie_killed(zombie, peer)
				outcome = "shot_kill"
			else:
				outcome = "shot_hit"

	# THE NOISE. A tier above everything: firing in town is a decision about
	# the next ten minutes, and it goes through the same pipeline as every
	# other loud thing in this world.
	bus.emit_loud(origin, float(p("pistol_noise_micro")), "gunshot",
		float(p("pistol_noise_sim")), pid)
	Net.push_action_result(peer, outcome, outcome == "shot_kill")


func do_reload(peer: int) -> void:
	if SimClock.world == null or _reloading.has(peer) or _downed.has(peer):
		return
	var pid := Net.player_id_for(peer)
	var inv := SimClock.world.player_inventory(pid)
	var pistol_id := SimClock.world.item_id_by_name("pistol")
	var ammo_id := SimClock.world.item_id_by_name("pistol_ammo")
	if inv.get(pistol_id, 0) <= 0 or inv.get(ammo_id, 0) <= 0:
		Net.push_action_result(peer, "reload_nothing", false)
		return
	if _pistol_mag.get(peer, 0) >= int(p("pistol_mag_size")):
		return
	_reloading[peer] = float(p("pistol_reload_time"))
	# Reloading in contact (M7): a risky interaction; a fumble slows the
	# reload on top of the noise it makes.
	var body := players_node.get_node_or_null(str(peer))
	if body != null and _nearest_zombie_dist(body.global_position) < 10.0:
		var outcome := roll_interaction(peer, "reload_contact", body.global_position)
		if outcome != "ok":
			_reloading[peer] += 1.0
	Net.push_action_result(peer, "reload_started", true)


func _tick_firearms(delta: float) -> void:
	for peer in _pistol_cd.keys():
		_pistol_cd[peer] = maxf(0.0, _pistol_cd[peer] - delta)
	for peer in _reloading.keys():
		_reloading[peer] -= delta
		if _reloading[peer] <= 0.0:
			_reloading.erase(peer)
			var pid := Net.player_id_for(peer)
			var ammo_id := SimClock.world.item_id_by_name("pistol_ammo")
			var available: int = SimClock.world.player_inventory(pid).get(ammo_id, 0)
			_pistol_mag[peer] = mini(int(p("pistol_mag_size")), available)
			Net.push_action_result(peer, "reload_done", true)


func _town_spawn() -> Vector3:
	for region_id in SimClock.world.regions:
		var region: Dictionary = SimClock.world.regions[region_id]
		if region.kind == "residential":
			return Vector3(region.cx + 12.0, 0.3, region.cy + 12.0)
	return Vector3.ZERO


## Acceptance helper: force one interior zombie into a specific (assembled)
## building, drawn from the nearest region like any ambient embodiment — or
## the deepest remaining pool when hordes have drained the local one (it's a
## debug tap, not a spawner; conservation still holds to the fraction: found
## in M5, the old version leaked a partial draw when the region ran dry).
func debug_spawn_interior(building_id: int) -> bool:
	if SimClock.world == null or streamer == null or not streamer.is_full(building_id):
		return false
	var b: Dictionary = SimClock.world.buildings[building_id]
	var region_id: int = SimClock.world.nearest_region_id(b.x, b.y)
	if SimClock.world.regions[region_id].density < 1.0:
		for rid in SimClock.world.regions:
			if SimClock.world.regions[rid].density > SimClock.world.regions[region_id].density:
				region_id = rid
	var drawn := SimClock.world.draw_ambient(region_id, 1.0)
	if drawn < 1.0:
		SimClock.world.return_zombies("region", region_id, drawn, b.x, b.y)
		return false
	_spawn_zombie(_interior_spawn_pos(building_id), "region", region_id, building_id)
	return true


## Session end: every live body folds back into the abstract counts before
## the world flushes. Without this, a saved world is permanently short by
## the embodied count at quit — an M4 leak the M5 conservation gate caught
## (the identity now audits across sessions, not just within one).
func dissolve_all() -> void:
	if SimClock.world == null:
		return
	for zombie in zombies_node.get_children():
		if zombie.state != "dead" and not zombie.is_queued_for_deletion():
			SimClock.world.return_zombies(zombie.source_kind, zombie.source_id, 1.0,
				zombie.global_position.x, zombie.global_position.z)
			zombie.queue_free()


## Runtime conservation identity, embodied term included.
func audit() -> Dictionary:
	var totals := SimClock.world.zombie_totals()
	totals["embodied"] = _alive_count()
	totals["identity_holds"] = absf(totals.initial - totals.killed
		- (totals.abstract_sum + totals.embodied)) < 0.01
	return totals
