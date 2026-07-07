extends Node2D
## The debug map: a development tool that renders the world purely from
## Net.world_view (replicated snapshots), never from SimWorld directly.
## The same scene therefore works identically on host and client — the only
## difference is that speed controls are disabled off-host.

const BUILDING_COLORS := {
	"house": Color(0.66, 0.45, 0.27),
	"supermarket": Color(0.30, 0.75, 0.35),
	"pharmacy": Color(0.30, 0.72, 0.85),
	"gunshop": Color(0.92, 0.55, 0.15),
	"gas_station": Color(0.92, 0.85, 0.25),
}
const EMPTY_GREY := Color(0.32, 0.32, 0.34)
const GROUP_PALETTE := [
	Color(0.95, 0.35, 0.85), Color(0.35, 0.55, 0.95), Color(0.35, 0.95, 0.75),
	Color(0.95, 0.75, 0.35), Color(0.75, 0.35, 0.95), Color(0.55, 0.95, 0.35),
	Color(0.95, 0.45, 0.45), Color(0.45, 0.85, 0.95), Color(0.85, 0.95, 0.35),
]

var _camera: Camera2D
var _time_label: Label
var _zombie_label: Label
var _net_label: Label
var _console: RichTextLabel
var _speed_buttons := {}
var _building_size := 9.0
var _dragging := false
var _font: Font


func _ready() -> void:
	_font = ThemeDB.fallback_font
	_camera = Camera2D.new()
	add_child(_camera)
	_camera.make_current()
	_fit_camera()
	_build_ui()

	Net.snapshot_applied.connect(_on_snapshot)
	Net.inspect_result.connect(_console_print)
	Net.join_failed.connect(func(reason):
		_console_print(reason)
		get_tree().change_scene_to_file("res://scenes/main_menu.tscn"))
	Net.peer_count_changed.connect(func(_c): _refresh_net_label())
	_refresh_net_label()
	_console_print("Debug map ready. Click a building or group to inspect it. Drag right mouse to pan, wheel to zoom.")


func _fit_camera() -> void:
	var view := Net.world_view
	_camera.position = Vector2(view.world_size, view.world_size) * 0.5
	var viewport_size := get_viewport_rect().size
	var fit: float = minf(viewport_size.x, viewport_size.y) / (view.world_size * 1.12)
	_camera.zoom = Vector2(fit, fit)


# ------------------------------------------------------------------ drawing

func _on_snapshot() -> void:
	for line in Net.world_view.drain_log_lines():
		_console_print(line)
	_time_label.text = "%s   (tick %d)   %s" % [Net.world_view.datetime, Net.world_view.tick, _speed_name()]
	var z: Array = Net.world_view.zombies
	_zombie_label.text = "zombies — ambient %.0f | hordes %.0f | drifting %.0f" % [z[0], z[1], z[2]]
	queue_redraw()


func _draw() -> void:
	var view := Net.world_view
	if not view.is_ready:
		return
	for region in view.regions:
		var color := Color(0.5, 0.5, 0.6, 0.06) if region.kind != "rural" else Color(0.4, 0.55, 0.35, 0.04)
		draw_circle(Vector2(region.x, region.y), region.radius, color)
	for building in view.buildings:
		var base: Color = BUILDING_COLORS.get(building.type, Color.WHITE)
		var color := EMPTY_GREY.lerp(base, building.fullness)
		var half := _building_size * 0.5
		draw_rect(Rect2(building.x - half, building.y - half, _building_size, _building_size), color)
	for noise in view.noises:
		var radius: float = 20.0 + noise.age * 26.0
		var alpha: float = clampf(noise.magnitude / 120.0, 0.06, 0.6)
		draw_arc(Vector2(noise.x, noise.y), radius, 0, TAU, 40, Color(1.0, 0.9, 0.3, alpha), 2.5)
	for horde in view.hordes:
		var radius: float = 10.0 + sqrt(maxf(horde.size, 0.0)) * 2.6
		draw_circle(Vector2(horde.x, horde.y), radius, Color(0.85, 0.1, 0.1, 0.45))
		draw_arc(Vector2(horde.x, horde.y), radius, 0, TAU, 32, Color(0.95, 0.2, 0.2, 0.9), 2.0)
	for group in view.groups:
		var color: Color = GROUP_PALETTE[int(group.id) % GROUP_PALETTE.size()]
		draw_circle(Vector2(group.x, group.y), 8.0, color)
		draw_string(_font, Vector2(group.x + 10, group.y + 5), str(group.members),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 30, Color.WHITE)


# -------------------------------------------------------------------- input

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			_camera.zoom *= 1.15
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			_camera.zoom /= 1.15
		elif event.button_index in [MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
			_dragging = event.pressed
		elif event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			_click_inspect(get_global_mouse_position())
	elif event is InputEventMouseMotion and _dragging:
		_camera.position -= event.relative / _camera.zoom.x
	elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		_leave()


func _click_inspect(world_pos: Vector2) -> void:
	var view := Net.world_view
	var pick_radius: float = 12.0 / _camera.zoom.x
	# Groups first (they sit on top of buildings).
	var best_id := -1
	var best_dist := pick_radius
	for group in view.groups:
		var d: float = world_pos.distance_to(Vector2(group.x, group.y))
		if d < best_dist:
			best_dist = d
			best_id = int(group.id)
	if best_id != -1:
		Net.inspect("group", best_id)
		return
	best_dist = pick_radius
	for building in view.buildings:
		var d: float = world_pos.distance_to(Vector2(building.x, building.y))
		if d < best_dist:
			best_dist = d
			best_id = int(building.id)
	if best_id != -1:
		Net.inspect("building", best_id)


func _leave() -> void:
	if Net.is_authority():
		SimClock.close_world()
	Net.reset()
	get_tree().change_scene_to_file("res://scenes/main_menu.tscn")


# ---------------------------------------------------------------------- UI

func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)

	var top := PanelContainer.new()
	top.set_anchors_preset(Control.PRESET_TOP_WIDE)
	layer.add_child(top)
	var top_row := HBoxContainer.new()
	top_row.add_theme_constant_override("separation", 14)
	top.add_child(top_row)

	_time_label = Label.new()
	_time_label.text = "waiting for first snapshot..."
	top_row.add_child(_time_label)

	for entry in [["pause", SimClock.Speed.PAUSED], ["1x", SimClock.Speed.NORMAL], [">>", SimClock.Speed.FAST]]:
		var button := Button.new()
		button.text = entry[0]
		button.disabled = not Net.is_authority()
		button.pressed.connect(func(): SimClock.set_speed(entry[1]))
		top_row.add_child(button)
		_speed_buttons[entry[1]] = button

	_zombie_label = Label.new()
	top_row.add_child(_zombie_label)

	_net_label = Label.new()
	top_row.add_child(_net_label)

	var quit_button := Button.new()
	quit_button.text = "Save & Menu" if Net.is_authority() else "Leave"
	quit_button.pressed.connect(_leave)
	top_row.add_child(quit_button)

	var console_panel := PanelContainer.new()
	console_panel.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	console_panel.offset_top = -170.0  # grow upward from the bottom edge
	console_panel.custom_minimum_size = Vector2(0, 170)
	console_panel.self_modulate = Color(1, 1, 1, 0.85)
	layer.add_child(console_panel)
	_console = RichTextLabel.new()
	_console.scroll_following = true
	_console.selection_enabled = true
	console_panel.add_child(_console)


func _console_print(text: String) -> void:
	_console.append_text(text + "\n")


func _refresh_net_label() -> void:
	var role := "HOST" if Net.is_authority() else "CLIENT"
	_net_label.text = "%s | peers: %d" % [role, Net.get_peer_count()]


func _speed_name() -> String:
	if not Net.is_authority():
		return "remote"
	match SimClock.speed:
		SimClock.Speed.PAUSED: return "paused"
		SimClock.Speed.FAST: return "fast-forward"
		_: return "1x"
