class_name PlayerHud
extends CanvasLayer
## Minimal HUD for the local player: crosshair, interaction prompt, carry
## weight, sprint indicator, transient messages, and the loot panel.

var _prompt: Label
var _weight: Label
var _sprint: Label
var _message: Label
var _message_until := 0.0
var _loot: LootUi
var _player: PlayerController

# Milestone 4: grab/downed banners and the hearing indicator (the audio
# channel's mechanical stand-in until sound assets land — telegraphing law).
var _grab_label: Label
var _downed_label: Label
var _hearing: Control
var _pings: Array = []   # {angle, strength, kind, stamp}


func setup(player: PlayerController) -> void:
	_player = player


func _ready() -> void:
	var crosshair := ColorRect.new()
	crosshair.color = Color(1, 1, 1, 0.7)
	crosshair.size = Vector2(4, 4)
	crosshair.set_anchors_preset(Control.PRESET_CENTER)
	crosshair.position = Vector2(-2, -2)
	add_child(crosshair)

	_prompt = Label.new()
	_prompt.set_anchors_preset(Control.PRESET_CENTER)
	_prompt.position = Vector2(-100, 24)
	_prompt.custom_minimum_size = Vector2(200, 0)
	_prompt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	add_child(_prompt)

	_weight = Label.new()
	_weight.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_weight.position = Vector2(12, -32)
	add_child(_weight)

	_sprint = Label.new()
	_sprint.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_sprint.position = Vector2(12, -56)
	_sprint.modulate = Color(1, 0.85, 0.5)
	add_child(_sprint)

	_message = Label.new()
	_message.set_anchors_preset(Control.PRESET_CENTER)
	_message.position = Vector2(-200, 60)
	_message.custom_minimum_size = Vector2(400, 0)
	_message.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_message.modulate = Color(1, 0.7, 0.6)
	add_child(_message)

	_grab_label = Label.new()
	_grab_label.set_anchors_preset(Control.PRESET_CENTER)
	_grab_label.position = Vector2(-220, -120)
	_grab_label.custom_minimum_size = Vector2(440, 0)
	_grab_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_grab_label.add_theme_font_size_override("font_size", 26)
	_grab_label.modulate = Color(1, 0.35, 0.3)
	add_child(_grab_label)

	_downed_label = Label.new()
	_downed_label.set_anchors_preset(Control.PRESET_CENTER)
	_downed_label.position = Vector2(-260, -40)
	_downed_label.custom_minimum_size = Vector2(520, 0)
	_downed_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_downed_label.add_theme_font_size_override("font_size", 30)
	_downed_label.modulate = Color(0.9, 0.15, 0.15)
	_downed_label.visible = false
	_downed_label.text = "DOWNED — a partner can revive you [E]"
	add_child(_downed_label)

	_hearing = Control.new()
	_hearing.set_anchors_preset(Control.PRESET_FULL_RECT)
	_hearing.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hearing.draw.connect(_draw_hearing)
	add_child(_hearing)

	_loot = LootUi.new()
	add_child(_loot)

	_player.aim_changed.connect(_on_aim_changed)
	Net.loot_update.connect(_on_loot_update)
	Net.grab_state_changed.connect(_on_grab_state)
	Net.downed_changed.connect(func(down: bool): _downed_label.visible = down)
	Net.heard.connect(_on_heard)


func ui_blocking() -> bool:
	return _loot.visible


func show_message(text: String) -> void:
	_message.text = text
	_message_until = Time.get_ticks_msec() / 1000.0 + 2.5


func _process(_delta: float) -> void:
	_sprint.text = "SPRINTING" if _player.is_sprinting else ("crouching" if _player.is_crouching else "")
	if _message.text != "" and Time.get_ticks_msec() / 1000.0 > _message_until:
		_message.text = ""
	if not _pings.is_empty():
		var now := Time.get_ticks_msec() / 1000.0
		_pings = _pings.filter(func(ping): return now - ping.stamp < 1.1)
		_hearing.queue_redraw()


func set_prompt(text: String) -> void:
	_prompt.text = text


func _on_grab_state(count: int, presses_left: int) -> void:
	_grab_label.text = "" if count == 0 else \
		"GRABBED x%d — MASH [SPACE]  (%d)" % [count, presses_left]


func _on_heard(pings: Array) -> void:
	var now := Time.get_ticks_msec() / 1000.0
	for ping in pings:
		_pings.append({ "angle": float(ping[0]), "strength": float(ping[1]),
			"kind": str(ping[2]), "stamp": now })
	_hearing.queue_redraw()


## Direction ticks on a ring around the crosshair: sounds you can hear, where
## they are relative to your facing, louder = bigger and brighter.
func _draw_hearing() -> void:
	if _pings.is_empty():
		return
	var center: Vector2 = _hearing.size * 0.5
	var now := Time.get_ticks_msec() / 1000.0
	for ping in _pings:
		var age: float = now - ping.stamp
		var relative: float = ping.angle - _player.rotation.y
		var direction := Vector2(-sin(relative), -cos(relative))
		var at: Vector2 = center + direction * 72.0
		var size: float = 3.0 + ping.strength * 6.0
		var color := Color(1.0, 0.5, 0.4) if ping.kind.begins_with("zombie") else Color(0.8, 0.85, 1.0)
		color.a = (1.0 - age) * (0.35 + ping.strength * 0.6)
		_hearing.draw_circle(at, size, color)


func _on_aim_changed(interactable) -> void:
	_prompt.text = "[E] " + interactable.prompt() if interactable != null else ""


func _on_loot_update(result: Dictionary) -> void:
	_weight.text = "Carry: %.1f / %.1f kg" % [result.carry, result.carry_max]
	if result.get("reason", "") != "":
		show_message(result.reason)
