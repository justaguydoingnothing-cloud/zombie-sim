class_name CameraRigFirstPerson
extends Node3D
## The first-person camera rig. Mounts on the player's Head attachment point.
## Owns the actual Camera3D; the controller never touches the camera directly
## beyond asking this rig for it, so swapping rigs stays a one-line change.

var camera: Camera3D


func _init() -> void:
	camera = Camera3D.new()
	camera.near = 0.05
	camera.fov = 80.0
	add_child(camera)


func activate() -> void:
	camera.current = true
