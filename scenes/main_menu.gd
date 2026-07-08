extends Control
## Minimal main menu: Host / Join / Quit. UI is built in code — this whole
## scene is placeholder chrome around the network scaffold.

var _ip_edit: LineEdit
var _seed_edit: LineEdit
var _building_edit: LineEdit
var _new_world_check: CheckBox
var _status: Label


func _ready() -> void:
	var panel := VBoxContainer.new()
	panel.set_anchors_preset(Control.PRESET_CENTER)
	panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	panel.custom_minimum_size = Vector2(340, 0)
	panel.add_theme_constant_override("separation", 10)
	add_child(panel)

	var title := Label.new()
	title.text = "ZOMBIE SIM — MILESTONE 1"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 28)
	panel.add_child(title)

	var subtitle := Label.new()
	subtitle.text = "headless world simulation prototype"
	subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	subtitle.modulate = Color(1, 1, 1, 0.5)
	panel.add_child(subtitle)

	panel.add_child(HSeparator.new())

	var host_button := Button.new()
	host_button.text = "Host"
	host_button.pressed.connect(_on_host_pressed)
	panel.add_child(host_button)

	var seed_row := HBoxContainer.new()
	panel.add_child(seed_row)
	var seed_label := Label.new()
	seed_label.text = "Seed:"
	seed_row.add_child(seed_label)
	_seed_edit = LineEdit.new()
	_seed_edit.placeholder_text = "random"
	_seed_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	seed_row.add_child(_seed_edit)
	_new_world_check = CheckBox.new()
	_new_world_check.text = "New world"
	seed_row.add_child(_new_world_check)

	panel.add_child(HSeparator.new())

	var join_row := HBoxContainer.new()
	panel.add_child(join_row)
	_ip_edit = LineEdit.new()
	_ip_edit.text = "127.0.0.1"
	_ip_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	join_row.add_child(_ip_edit)
	var join_button := Button.new()
	join_button.text = "Join"
	join_button.pressed.connect(_on_join_pressed)
	join_row.add_child(join_button)

	panel.add_child(HSeparator.new())

	var house_row := HBoxContainer.new()
	panel.add_child(house_row)
	_building_edit = LineEdit.new()
	_building_edit.placeholder_text = "building id (blank = pick a house)"
	_building_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	house_row.add_child(_building_edit)
	var house_button := Button.new()
	house_button.text = "Host House"
	house_button.pressed.connect(_on_host_house_pressed)
	house_row.add_child(house_button)

	var town_button := Button.new()
	town_button.text = "Host Town (streaming, first person)"
	town_button.pressed.connect(_on_host_town_pressed)
	panel.add_child(town_button)

	panel.add_child(HSeparator.new())

	var quit_button := Button.new()
	quit_button.text = "Quit"
	quit_button.pressed.connect(func(): get_tree().quit())
	panel.add_child(quit_button)

	_status = Label.new()
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status.modulate = Color(1, 0.8, 0.6)
	panel.add_child(_status)

	Net.join_succeeded.connect(_on_join_succeeded)
	Net.manifest_received.connect(func(): get_tree().change_scene_to_file("res://scenes/house_test.tscn"))
	Net.town_received.connect(func(): get_tree().change_scene_to_file("res://scenes/town.tscn"))
	Net.join_failed.connect(func(reason): _status.text = reason)


func _on_host_pressed() -> void:
	var db_path := SimClock.DEFAULT_WORLD_PATH
	var loaded: bool
	var world_exists := FileAccess.file_exists(ProjectSettings.globalize_path(db_path))
	if _new_world_check.button_pressed or not world_exists:
		var seed_value := int(_seed_edit.text) if _seed_edit.text.is_valid_int() else randi()
		_status.text = "Generating world..."
		loaded = SimClock.start_new_world(db_path, seed_value)
	else:
		_status.text = "Loading world..."
		loaded = SimClock.load_world(db_path)
	if not loaded:
		_status.text = "Failed to create/load world (see log)."
		return
	if Net.host() != OK:
		_status.text = "Failed to host (port in use?)."
		SimClock.close_world()
		return
	get_tree().change_scene_to_file("res://scenes/debug_map.tscn")


func _on_host_house_pressed() -> void:
	var db_path := SimClock.DEFAULT_WORLD_PATH
	var world_exists := FileAccess.file_exists(ProjectSettings.globalize_path(db_path))
	var loaded: bool
	if _new_world_check.button_pressed or not world_exists:
		var seed_value := int(_seed_edit.text) if _seed_edit.text.is_valid_int() else randi()
		_status.text = "Generating world..."
		loaded = SimClock.start_new_world(db_path, seed_value)
	else:
		loaded = SimClock.load_world(db_path)
	if not loaded:
		_status.text = "Failed to create/load world (see log)."
		return
	var building_id := int(_building_edit.text) if _building_edit.text.is_valid_int() else _pick_house()
	if Net.host_house(building_id) != OK:
		_status.text = "Failed to host house (bad building id or port in use)."
		SimClock.close_world()
		return
	get_tree().change_scene_to_file("res://scenes/house_test.tscn")


func _on_host_town_pressed() -> void:
	var db_path := SimClock.DEFAULT_WORLD_PATH
	var world_exists := FileAccess.file_exists(ProjectSettings.globalize_path(db_path))
	var loaded: bool
	if _new_world_check.button_pressed or not world_exists:
		var seed_value := int(_seed_edit.text) if _seed_edit.text.is_valid_int() else randi()
		_status.text = "Generating world..."
		loaded = SimClock.start_new_world(db_path, seed_value)
	else:
		loaded = SimClock.load_world(db_path)
	if not loaded:
		_status.text = "Failed to create/load world (see log)."
		return
	if Net.host_town() != OK:
		_status.text = "Failed to host town (port in use?)."
		SimClock.close_world()
		return
	get_tree().change_scene_to_file("res://scenes/town.tscn")


## Default demo house: the residential house with the most containers.
func _pick_house() -> int:
	var best_id := -1
	var best_containers := -1
	for building_id in SimClock.world.buildings:
		var b: Dictionary = SimClock.world.buildings[building_id]
		if b.type == "house" and b.container_ids.size() > best_containers:
			best_id = building_id
			best_containers = b.container_ids.size()
	return best_id


func _on_join_pressed() -> void:
	_status.text = "Connecting to %s ..." % _ip_edit.text
	Net.join(_ip_edit.text)


func _on_join_succeeded() -> void:
	get_tree().change_scene_to_file("res://scenes/debug_map.tscn")
