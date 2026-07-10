class_name TownMap
extends CanvasLayer
## The M1 debug map grown into the town map: same database-backed buildings
## (same ids, same fullness fade fed by the live sim snapshots), plus player
## markers, drawn as an overlay in the 3D town. Clicking a building requests
## a ping — the scene answers with a light beam at its world location.
## Map coordinates ARE world coordinates (db x,y == world x,z).

signal ping_requested(building_id: int, world_pos: Vector2)

const BUILDING_COLORS := {
	"house": Color(0.66, 0.45, 0.27),
	"supermarket": Color(0.30, 0.75, 0.35),
	"pharmacy": Color(0.30, 0.72, 0.85),
	"gunshop": Color(0.92, 0.55, 0.15),
	"gas_station": Color(0.92, 0.85, 0.25),
}
const EMPTY_GREY := Color(0.32, 0.32, 0.34)

var players_node: Node3D
var _canvas: Control
var _accumulator := 0.0


func _ready() -> void:
	visible = false
	layer = 5
	_canvas = Control.new()
	_canvas.set_anchors_preset(Control.PRESET_FULL_RECT)
	_canvas.draw.connect(_draw_map)
	_canvas.gui_input.connect(_on_gui_input)
	add_child(_canvas)
	Net.snapshot_applied.connect(func(): if visible: _canvas.queue_redraw())


func _process(delta: float) -> void:
	if not visible:
		return
	_accumulator += delta
	if _accumulator > 0.2:
		_accumulator = 0.0
		_canvas.queue_redraw()


func _transform() -> Array:
	var view_size: Vector2 = _canvas.size
	var world: float = Net.world_view.world_size
	var scale: float = minf(view_size.x, view_size.y) * 0.92 / world
	var offset: Vector2 = (view_size - Vector2(world, world) * scale) * 0.5
	return [scale, offset]


func _draw_map() -> void:
	var view := Net.world_view
	if not view.is_ready:
		return
	var t := _transform()
	var scale: float = t[0]
	var offset: Vector2 = t[1]
	_canvas.draw_rect(Rect2(Vector2.ZERO, _canvas.size), Color(0.05, 0.06, 0.08, 0.82))
	for i in view.regions.size():
		var region: Dictionary = view.regions[i]
		var color := Color(0.5, 0.5, 0.6, 0.08) if region.kind != "rural" else Color(0.4, 0.55, 0.35, 0.05)
		# M6 powered overlay: live regions glow faintly warm; failed ones sit
		# cold and dark on the map — the decay timeline made visible.
		if i < view.powered.size():
			color = Color(0.85, 0.75, 0.4, 0.1) if view.powered[i] == 1 else Color(0.12, 0.12, 0.2, 0.16)
		_canvas.draw_circle(offset + Vector2(region.x, region.y) * scale, region.radius * scale, color)
	for building in view.buildings:
		var base: Color = BUILDING_COLORS.get(building.type, Color.WHITE)
		var color := EMPTY_GREY.lerp(base, building.fullness)
		var p: Vector2 = offset + Vector2(building.x, building.y) * scale
		_canvas.draw_rect(Rect2(p - Vector2(2.5, 2.5), Vector2(5, 5)), color)
	if players_node != null:
		for child in players_node.get_children():
			var p: Vector2 = offset + Vector2(child.global_position.x, child.global_position.z) * scale
			var own: bool = child.name == str(multiplayer.get_unique_id())
			_canvas.draw_circle(p, 6.0, Color(0.3, 1.0, 0.4) if own else Color(1.0, 0.6, 0.2))
			_canvas.draw_arc(p, 9.0, 0, TAU, 20, Color.WHITE, 1.5)
	var water_note := "" if view.water_on else "   [water is out]"
	_canvas.draw_string(ThemeDB.fallback_font, Vector2(14, 24),
		"%s%s   (click a building to ping it in the world, M to close)" % [Net.world_view.datetime, water_note],
		HORIZONTAL_ALIGNMENT_LEFT, -1, 15, Color.WHITE)


func _on_gui_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT):
		return
	var t := _transform()
	var world_pos: Vector2 = (event.position - t[1]) / t[0]
	var best_id := -1
	var best_dist := 25.0
	for building in Net.world_view.buildings:
		var d: float = world_pos.distance_to(Vector2(building.x, building.y))
		if d < best_dist:
			best_dist = d
			best_id = int(building.id)
	if best_id != -1:
		var target: Vector2
		for building in Net.world_view.buildings:
			if int(building.id) == best_id:
				target = Vector2(building.x, building.y)
		ping_requested.emit(best_id, target)
