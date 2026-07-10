class_name Interactable
extends StaticBody3D
## A physical thing the player can use. Two kinds this milestone:
## "container" — bound to a live container_items row set on the host,
## "door"      — a doorway whose leaf toggles open/closed.
## The interaction raycast finds these; all state changes go through Net
## (host-validated), never directly from here.

var kind := ""          # "container" | "door" | "bed" | "tap" (M6)
var target_id := -1     # container_id, or door index within the building
var building_id := -1   # doors are keyed (building_id, door_index) since M3
var label := ""         # "pantry", "bathroom cabinet", "front door", ...
var is_open := false    # doors only

static var _highlight_material: StandardMaterial3D


func prompt() -> String:
	match kind:
		"container":
			return "Open %s" % label
		"door":
			return ("Close %s" % label) if is_open else ("Open %s" % label)
		"bed":
			return "Rest (hold)"
		"tap":
			return "Fill bottle"
	return "Use"


func set_highlighted(on: bool) -> void:
	if _highlight_material == null:
		_highlight_material = StandardMaterial3D.new()
		_highlight_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_highlight_material.albedo_color = Color(1.0, 0.95, 0.6, 0.25)
		_highlight_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var stack: Array[Node] = [self]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is MeshInstance3D:
			node.material_overlay = _highlight_material if on else null
		stack.append_array(node.get_children())
