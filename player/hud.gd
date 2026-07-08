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

	_loot = LootUi.new()
	add_child(_loot)

	_player.aim_changed.connect(_on_aim_changed)
	Net.loot_update.connect(_on_loot_update)


func ui_blocking() -> bool:
	return _loot.visible


func show_message(text: String) -> void:
	_message.text = text
	_message_until = Time.get_ticks_msec() / 1000.0 + 2.5


func _process(_delta: float) -> void:
	_sprint.text = "SPRINTING" if _player.is_sprinting else ("crouching" if _player.is_crouching else "")
	if _message.text != "" and Time.get_ticks_msec() / 1000.0 > _message_until:
		_message.text = ""


func _on_aim_changed(interactable) -> void:
	_prompt.text = "[E] " + interactable.prompt() if interactable != null else ""


func _on_loot_update(result: Dictionary) -> void:
	_weight.text = "Carry: %.1f / %.1f kg" % [result.carry, result.carry_max]
	if result.get("reason", "") != "":
		show_message(result.reason)
