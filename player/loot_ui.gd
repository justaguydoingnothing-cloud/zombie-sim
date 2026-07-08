class_name LootUi
extends PanelContainer
## Plain-list loot panel. Shows a container's live contents as reported by
## the host and issues take requests through Net. No inventory art — rows of
## labels and Take buttons, exactly enough to prove the shared-state wiring.

var _container_id := -1
var _title: Label
var _rows: VBoxContainer
var _carry: Label


func _ready() -> void:
	visible = false
	custom_minimum_size = Vector2(420, 200)
	set_anchors_and_offsets_preset(Control.PRESET_CENTER)

	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 10)
	add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	margin.add_child(box)

	_title = Label.new()
	_title.add_theme_font_size_override("font_size", 18)
	box.add_child(_title)
	box.add_child(HSeparator.new())
	_rows = VBoxContainer.new()
	box.add_child(_rows)
	_carry = Label.new()
	_carry.modulate = Color(1, 1, 1, 0.7)
	box.add_child(_carry)

	var close := Button.new()
	close.text = "Close"
	close.pressed.connect(close_panel)
	box.add_child(close)

	Net.loot_opened.connect(_on_opened)
	Net.loot_update.connect(_on_update)


func _unhandled_input(event: InputEvent) -> void:
	if visible and (event.is_action_pressed("interact") or event.is_action_pressed("ui_cancel")):
		close_panel()
		get_viewport().set_input_as_handled()


func close_panel() -> void:
	visible = false
	_container_id = -1
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _on_opened(container_id: int, label: String, contents: Array, carry: float, carry_max: float) -> void:
	_container_id = container_id
	_title.text = label.capitalize()
	visible = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_fill(contents, carry, carry_max)


func _on_update(result: Dictionary) -> void:
	if not visible or int(result.container_id) != _container_id:
		return
	_fill(result.contents, result.carry, result.carry_max)


func _fill(contents: Array, carry: float, carry_max: float) -> void:
	for child in _rows.get_children():
		child.queue_free()
	_carry.text = "Carrying %.1f / %.1f kg" % [carry, carry_max]
	if contents.is_empty():
		var empty := Label.new()
		empty.text = "(empty)"
		empty.modulate = Color(1, 1, 1, 0.5)
		_rows.add_child(empty)
		return
	for entry in contents:
		var item_id := int(entry[0])
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		var label := Label.new()
		label.text = "%s x%d  (%.1f kg each)" % [entry[1], entry[2], entry[3]]
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(label)
		var take_one := Button.new()
		take_one.text = "Take 1"
		take_one.pressed.connect(func(): Net.request_take(_container_id, item_id, 1))
		row.add_child(take_one)
		var take_all := Button.new()
		take_all.text = "Take all"
		var qty := int(entry[2])
		take_all.pressed.connect(func(): Net.request_take(_container_id, item_id, qty))
		row.add_child(take_all)
		_rows.add_child(row)
