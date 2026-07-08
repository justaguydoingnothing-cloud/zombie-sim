class_name CameraRigThirdPerson
extends Node3D
## STUB — third-person camera rig slot, reserved by the camera architecture
## (see DESIGN.md). A future rig mounts on the same Head attachment point and
## implements activate() with its own boom/camera. Nothing instantiates this
## yet; it exists so the mount contract is explicit.

var camera: Camera3D


func activate() -> void:
	push_warning("Third-person rig not implemented yet.")
