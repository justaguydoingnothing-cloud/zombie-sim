class_name StreamOverlay
extends CanvasLayer
## Streaming instrumentation the acceptance pass is measured against:
## streamed-building count, assembly queue depth, per-frame assembly cost,
## and worst frame time this session.

var streamer: StreamingManager
var director: ZombieDirector = null
var _label: Label
var _accumulator := 0.0


func _ready() -> void:
	_label = Label.new()
	_label.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_label.offset_left = -420.0
	_label.offset_top = 34.0
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_label.add_theme_font_size_override("font_size", 13)
	_label.modulate = Color(0.9, 1.0, 0.9, 0.9)
	add_child(_label)


func _process(delta: float) -> void:
	_accumulator += delta
	if _accumulator < 0.25 or streamer == null:
		return
	_accumulator = 0.0
	var s := streamer.stats
	_label.text = "streamed %d full | %d proxy | queue %d\nasm %.2f ms (worst %.2f, over-budget frames %d)\nbuilt total %d | late %d | worst frame %.1f ms | fps %d" % [
		s.full, s.proxy, s.queue, s.asm_last_ms, s.asm_worst_ms, s.asm_over_budget,
		s.built_total, s.late_assemblies, s.worst_frame_ms, Engine.get_frames_per_second()]
	if director != null:
		var z := director.stats
		_label.text += "\nzombies %d embodied (max %d) | ai/frame %.1f | percep/frame %.1f | chases %d | kills %d" % [
			z.embodied, z.max_embodied, z.ai_per_frame, z.perception_per_frame, z.chases, z.kills]
