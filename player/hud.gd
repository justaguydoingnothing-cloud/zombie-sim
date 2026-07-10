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

# Milestone 5: the binding rule — no bars, numbers, or status icons for the
# body. Feedback is a full-screen shader (trauma vignette + desaturation,
# blood at the edges while bleeding), short text impressions that arrive on
# state changes, and a self-examine prose panel. Fever muffles the hearing
# indicator the way it would muffle ears.
var _overlay: ColorRect
var _overlay_mat: ShaderMaterial
var _examine_panel: Label
var _examine_until := 0.0

const OVERLAY_SHADER := "
shader_type canvas_item;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform float vignette : hint_range(0.0, 1.0) = 0.0;
uniform float desat : hint_range(0.0, 1.0) = 0.0;
uniform float blood : hint_range(0.0, 1.0) = 0.0;
uniform float pulse = 0.0;
void fragment() {
	vec3 screen = texture(screen_tex, SCREEN_UV).rgb;
	float d = distance(SCREEN_UV, vec2(0.5));
	vec3 col = mix(screen, vec3(dot(screen, vec3(0.299, 0.587, 0.114))), desat);
	float v = vignette * (0.85 + 0.15 * pulse);
	col *= 1.0 - v * smoothstep(0.3, 0.85, d);
	col = mix(col, vec3(0.42, 0.02, 0.02), blood * smoothstep(0.5, 0.95, d));
	COLOR = vec4(col, 1.0);
}"


func setup(player: PlayerController) -> void:
	_player = player


func _ready() -> void:
	# Condition overlay sits under everything else.
	_overlay = ColorRect.new()
	_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var shader := Shader.new()
	shader.code = OVERLAY_SHADER
	_overlay_mat = ShaderMaterial.new()
	_overlay_mat.shader = shader
	_overlay.material = _overlay_mat
	add_child(_overlay)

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

	_examine_panel = Label.new()
	_examine_panel.set_anchors_preset(Control.PRESET_CENTER_LEFT)
	_examine_panel.position = Vector2(24, -120)
	_examine_panel.custom_minimum_size = Vector2(380, 0)
	_examine_panel.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_examine_panel.modulate = Color(0.9, 0.88, 0.8)
	add_child(_examine_panel)

	_loot = LootUi.new()
	add_child(_loot)

	_player.aim_changed.connect(_on_aim_changed)
	Net.loot_update.connect(_on_loot_update)
	Net.grab_state_changed.connect(_on_grab_state)
	Net.downed_changed.connect(func(down: bool): _downed_label.visible = down)
	Net.heard.connect(_on_heard)
	Net.impression.connect(show_message)
	Net.examine_result.connect(_on_examine)
	Net.treat_result.connect(func(result: Dictionary):
		show_message(result.get("message", result.get("reason", ""))))


func ui_blocking() -> bool:
	return _loot.visible


func show_message(text: String) -> void:
	_message.text = text
	_message_until = Time.get_ticks_msec() / 1000.0 + 2.5


func _process(_delta: float) -> void:
	_sprint.text = "SPRINTING" if _player.is_sprinting else ("crouching" if _player.is_crouching else "")
	if _message.text != "" and Time.get_ticks_msec() / 1000.0 > _message_until:
		_message.text = ""
	if _examine_panel.text != "" and Time.get_ticks_msec() / 1000.0 > _examine_until:
		_examine_panel.text = ""
	if not _pings.is_empty():
		var now := Time.get_ticks_msec() / 1000.0
		_pings = _pings.filter(func(ping): return now - ping.stamp < 1.1)
		_hearing.queue_redraw()
	# Body overlay: trauma narrows and drains the world, bleeding creeps in
	# at the edges, the heartbeat is the vignette's pulse. Sleep (M6) pulls
	# the world almost entirely away — you are trusting the dark.
	var fx: Dictionary = _player.body_fx
	var trauma := float(fx.get("trauma", 0.0))
	if _player.is_sleeping:
		var breath := sin(Time.get_ticks_msec() / 1000.0 * 0.9) * 0.03
		_overlay_mat.set_shader_parameter("vignette", 0.93 + breath)
		_overlay_mat.set_shader_parameter("desat", 0.85)
		_overlay_mat.set_shader_parameter("blood", 0.0)
		_overlay_mat.set_shader_parameter("pulse", 0.0)
		return
	_overlay_mat.set_shader_parameter("vignette", clampf(trauma * 0.85, 0.0, 0.8))
	_overlay_mat.set_shader_parameter("desat", clampf(trauma * 0.7, 0.0, 0.65))
	_overlay_mat.set_shader_parameter("blood", clampf(float(fx.get("bleeding", 0)) * 0.28, 0.0, 0.7))
	_overlay_mat.set_shader_parameter("pulse",
		sin(Time.get_ticks_msec() / 1000.0 * (2.0 + trauma * 6.0)) if trauma > 0.25 else 0.0)


func _on_examine(text: String) -> void:
	_examine_panel.text = text
	_examine_until = Time.get_ticks_msec() / 1000.0 + 7.0


func set_prompt(text: String) -> void:
	_prompt.text = text


func _on_grab_state(count: int, presses_left: int) -> void:
	_grab_label.text = "" if count == 0 else \
		"GRABBED x%d — MASH [SPACE]  (%d)" % [count, presses_left]


func _on_heard(pings: Array) -> void:
	# Fever muffles hearing: quiet pings drop out entirely, the rest dim.
	# (Mechanical stand-in for audio lowpass — audio assets remain M4 debt.)
	var muffle: float = 1.0 - 0.28 * float(_player.body_fx.get("fever", 0))
	var now := Time.get_ticks_msec() / 1000.0
	for ping in pings:
		var strength := float(ping[1]) * muffle
		if strength < 0.06:
			continue
		_pings.append({ "angle": float(ping[0]), "strength": strength,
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
