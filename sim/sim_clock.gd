extends Node
## Autoload "SimClock" — the only owner of a SimWorld and the only thing that
## advances it. One tick = 10 in-game minutes. 1x runs one tick per real
## second; fast-forward crunches ticks as fast as the CPU allows within a
## per-frame budget.
##
## ARCHITECTURAL LAW: the simulation runs only on the multiplayer authority.
## Every world-touching method here refuses to run on clients, so nothing
## under /sim can ever execute off-host.

enum Speed { PAUSED, NORMAL, FAST }

const TICK_SECONDS := 1.0            # real seconds per tick at 1x
const FAST_FRAME_BUDGET_USEC := 12000
const DEFAULT_WORLD_PATH := "user://worlds/world.db"

var world: SimWorld = null
var speed: int = Speed.PAUSED

signal ticked
signal world_ready

var _accumulator := 0.0


func _enforce_authority(action: String) -> bool:
	if multiplayer.is_server():
		return true
	push_error("SimClock: refused '%s' — simulation only runs on the host." % action)
	return false


func start_new_world(db_path: String, seed_value: int) -> bool:
	if not _enforce_authority("start_new_world"):
		return false
	var params = JSON.parse_string(FileAccess.get_file_as_string("res://data/worldgen_params.json"))
	if not WorldGenerator.generate(db_path, seed_value, params):
		return false
	return load_world(db_path)


func load_world(db_path: String) -> bool:
	if not _enforce_authority("load_world"):
		return false
	world = SimWorld.new()
	if not world.load_from_db(db_path):
		world = null
		return false
	speed = Speed.NORMAL
	world_ready.emit()
	return true


func save_world() -> bool:
	if world == null or not _enforce_authority("save_world"):
		return false
	return world.flush_to_db()


## Saves (if a world is open) and drops it. Returns false if the save failed.
## Embodied zombies fold back into the sim first — a saved world must never
## be short the bodies that happened to be walking at quit (M5 fix; the
## cross-session conservation audit caught the leak).
func close_world() -> bool:
	var saved := true
	if world != null:
		_dissolve_embodied()
		saved = save_world()
	world = null
	speed = Speed.PAUSED
	return saved


func _dissolve_embodied() -> void:
	var scene := get_tree().current_scene
	var director := scene.get_node_or_null("ZombieDirector") if scene != null else null
	if director != null:
		director.dissolve_all()


func set_speed(new_speed: int) -> void:
	if not _enforce_authority("set_speed"):
		return
	speed = new_speed


## Blocking fast-forward for CLI/testing: runs an exact number of ticks.
func run_ticks_blocking(count: int, progress_every := 0) -> void:
	if not _enforce_authority("run_ticks_blocking"):
		return
	for i in count:
		world.advance_tick()
		if progress_every > 0 and (i + 1) % progress_every == 0:
			print("  ... tick %d (%s)" % [world.current_tick, world.datetime_string()])


func _process(delta: float) -> void:
	if world == null or speed == Speed.PAUSED:
		return
	if speed == Speed.FAST:
		var start := Time.get_ticks_usec()
		while Time.get_ticks_usec() - start < FAST_FRAME_BUDGET_USEC:
			world.advance_tick()
		ticked.emit()
	else:
		_accumulator += delta
		while _accumulator >= TICK_SECONDS:
			_accumulator -= TICK_SECONDS
			world.advance_tick()
			ticked.emit()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST and world != null and multiplayer.is_server():
		_dissolve_embodied()
		world.flush_to_db()
