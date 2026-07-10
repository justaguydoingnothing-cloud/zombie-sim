class_name WorldView
extends RefCounted
## The render-facing model of the world. The debug map draws ONLY from this.
##
## On the host it is refreshed from SimWorld through the exact same snapshot
## dictionaries that go out over the wire; on clients it is refreshed from the
## received RPCs. One render path, no host-only shortcuts — if it draws on the
## host it draws on a client.

var is_ready := false
var world_size := 2200.0
var buildings: Array = []      # [{id, type, x, y, fullness}]
var regions: Array = []        # [{x, y, kind, radius}]
var tick := 0
var datetime := ""
var groups: Array = []         # [{id, x, y, members, desperation, state}]
var hordes: Array = []         # [{id, x, y, size}]
var noises: Array = []         # [{x, y, magnitude, age}]
var zombies := [0.0, 0.0, 0.0] # ambient, in hordes, drifting
var powered: PackedByteArray = PackedByteArray()   # M6: per-region grid status
var water_on := true                                # M6: municipal water
var new_log_lines: Array = []  # drained by the console each frame
var _last_log_seq := 0


func apply_static(data: Dictionary) -> void:
	world_size = data.world_size
	buildings.clear()
	for entry in data.buildings:
		buildings.append({ "id": entry[0], "type": entry[1], "x": entry[2], "y": entry[3], "fullness": 1.0 })
	regions.clear()
	for entry in data.regions:
		regions.append({ "x": entry[0], "y": entry[1], "kind": entry[2], "radius": entry[3] })
	is_ready = true


func apply_snapshot(data: Dictionary) -> void:
	if not is_ready:
		return
	tick = data.tick
	datetime = data.datetime
	var fullness: PackedFloat32Array = data.fullness
	for i in mini(fullness.size(), buildings.size()):
		buildings[i].fullness = fullness[i]
	groups.clear()
	for entry in data.groups:
		groups.append({ "id": entry[0], "x": entry[1], "y": entry[2], "members": entry[3],
			"desperation": entry[4], "state": entry[5] })
	hordes.clear()
	for entry in data.hordes:
		hordes.append({ "id": entry[0], "x": entry[1], "y": entry[2], "size": entry[3] })
	noises.clear()
	for entry in data.noises:
		noises.append({ "x": entry[0], "y": entry[1], "magnitude": entry[2], "age": entry[3] })
	zombies = data.zombies
	powered = data.get("powered", PackedByteArray())
	water_on = data.get("water_on", true)
	for entry in data.log:
		if entry[0] > _last_log_seq:
			_last_log_seq = entry[0]
			new_log_lines.append(entry[1])


func drain_log_lines() -> Array:
	var lines := new_log_lines
	new_log_lines = []
	return lines
