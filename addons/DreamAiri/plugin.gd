@tool
extends EditorPlugin

var dock

func _enter_tree():
	dock = preload("res://addons/DreamAiri/ai_dock.tscn").instantiate()
	add_control_to_dock(DOCK_SLOT_RIGHT_UL, dock)
	dock.name = "DreamAiri"
	dock.call_deferred("set_editor_interface", get_editor_interface())
	# Auto-connect WebSocket after dock is ready
	call_deferred("_auto_connect_ws")

func _exit_tree():
	# Disconnect WebSocket on plugin unload
	if dock and dock.has_method("_get_executor"):
		var executor = dock.call("_get_executor")
		if executor and executor.has_method("disconnect_ws"):
			executor.call("disconnect_ws")
	elif dock and is_instance_valid(dock) and dock.get("executor") != null:
		var executor = dock.executor
		if executor and executor.has_method("disconnect_ws"):
			executor.call("disconnect_ws")
	if dock:
		remove_control_from_docks(dock)
		dock.free()

func _auto_connect_ws() -> void:
	if dock == null or not is_instance_valid(dock):
		return
	var executor = dock.get("executor") if dock.has_method("get") else null
	if executor == null and "executor" in dock:
		executor = dock.executor
	if executor and executor.has_method("ensure_ws_connected"):
		executor.call("ensure_ws_connected")
