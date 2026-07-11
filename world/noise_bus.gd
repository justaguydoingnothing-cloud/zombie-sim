class_name NoiseBus
extends Node
## HOST-ONLY. The moment-scale half of the noise model.
##
## Two tiers (see DESIGN.md): micro-noises are ephemeral, host-memory-only
## sounds with meter-scale radii that embodied zombie AI hears and that feed
## the players' hearing indicator. Loud discrete events (doors, forced entry,
## melee impacts, shoves, chase vocalizations, future gunfire) ALSO enter the
## M1 sim pipeline via SimWorld.emit_noise with magnitudes on the same scale
## scavenger groups use — to the abstract sim, a noisy player is
## indistinguishable from a noisy scavenger group. Footsteps are derived
## host-side from observed (synced) player motion, so clients are never
## trusted to report their own noise; sustained sprinting emits rate-limited
## sim bursts rather than a row per step.

const MICRO_TTL := 1.2

var players_node: Node3D
var noises: Array = []          # {pos: Vector3, radius: float, kind: String, stamp: float}

var _footstep_state := {}       # peer -> {last_pos, step_timer, sprint_sim_timer}
var _ping_timer := 0.0


## `src` tags the emitting zombie (id) so a body never investigates its own
## bumps/shuffles; player-caused noises keep the default -1 (audible to all).
func emit_micro(pos: Vector3, radius: float, kind: String, src := -1) -> void:
	noises.append({ "pos": pos, "radius": radius, "kind": kind, "src": src,
		"stamp": Time.get_ticks_msec() / 1000.0 })


## Micro + sim-pipeline row + event-log entry (player noise must be visible
## in the same propagation history the sim writes). M7: player-caused loud
## events also register as Director inputs — the only noises a hard
## horde-redirect may ever target are ones the players actually made.
func emit_loud(pos: Vector3, micro_radius: float, kind: String, sim_magnitude: float, player_id := 0) -> void:
	emit_micro(pos, micro_radius, kind)
	if SimClock.world != null:
		SimClock.world.emit_noise(pos.x, pos.z, sim_magnitude)
		SimClock.world.log_event("noise", "%s noise (survivor %d) at (%.0f, %.0f), magnitude %.0f." %
			[kind.capitalize(), player_id, pos.x, pos.z, sim_magnitude])
		if player_id > 0:
			SimClock.world.director_player_noise(player_id, pos.x, pos.z, sim_magnitude)


## Loudest micro-noise audible from `pos`, or empty dict. `exclude_src`
## filters the listener's own emissions.
func loudest_audible(pos: Vector3, exclude_src := -2) -> Dictionary:
	var best := {}
	var best_strength := 0.0
	for noise in noises:
		if int(noise.get("src", -1)) == exclude_src:
			continue
		var dist: float = pos.distance_to(noise.pos)
		if dist < noise.radius:
			var strength: float = (1.0 - dist / noise.radius) * noise.radius
			if strength > best_strength:
				best_strength = strength
				best = noise
	return best


func _process(delta: float) -> void:
	if not multiplayer.is_server():
		return
	var now := Time.get_ticks_msec() / 1000.0
	noises = noises.filter(func(n): return now - n.stamp < MICRO_TTL)
	_footsteps(delta)
	_ping_timer -= delta
	if _ping_timer <= 0.0:
		_ping_timer = 0.4
		_send_hearing_pings()


func _footsteps(delta: float) -> void:
	if players_node == null:
		return
	var tuning: Dictionary = SimClock.world.params.tuning if SimClock.world != null else {}
	for body in players_node.get_children():
		var peer := int(str(body.name))
		if not _footstep_state.has(peer):
			_footstep_state[peer] = { "last_pos": body.global_position, "step_timer": 0.0, "sprint_sim_timer": 0.0 }
		var fs: Dictionary = _footstep_state[peer]
		var speed: float = body.global_position.distance_to(fs.last_pos) / maxf(delta, 0.001)
		fs.last_pos = body.global_position
		fs.step_timer -= delta
		fs.sprint_sim_timer -= delta
		if body.get("is_downed") == true or speed < 0.3:
			continue
		if fs.step_timer <= 0.0:
			var radius: float
			var interval: float
			if speed > 5.0:            # sprinting: loud
				radius = 22.0
				interval = 0.42
				if fs.sprint_sim_timer <= 0.0:
					fs.sprint_sim_timer = float(tuning.get("sprint_noise_interval", 3.0))
					emit_loud(body.global_position, radius, "sprinting", float(tuning.get("sprint_noise", 12.0)), peer)
			elif body.get("is_crouching") == true:   # sneaking: near-silent
				radius = 2.5
				interval = 0.65
			else:                      # walking
				radius = 9.0
				interval = 0.5
			fs.step_timer = interval
			emit_micro(body.global_position, radius, "footsteps")


## Each player hears nearby micro-noises as HUD direction pings.
func _send_hearing_pings() -> void:
	if players_node == null:
		return
	for body in players_node.get_children():
		var peer := int(str(body.name))
		var pings := []
		for noise in noises:
			if noise.kind == "footsteps" and noise.pos.distance_to(body.global_position) < 1.5:
				continue  # your own feet
			var dist: float = body.global_position.distance_to(noise.pos)
			if dist < noise.radius:
				var to_noise: Vector3 = noise.pos - body.global_position
				pings.append([snappedf(atan2(-to_noise.x, -to_noise.z), 0.05),
					snappedf(1.0 - dist / noise.radius, 0.05), noise.kind])
		if not pings.is_empty():
			Net.send_heard(peer, pings)
