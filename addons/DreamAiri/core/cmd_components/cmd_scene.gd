# res://addons/DreamAiri/core/cmd_components/cmd_scene.gd
@tool
extends Node

var editor_interface: Object = null

# -------------------------------------------------------------------
# Editor plumbing
# -------------------------------------------------------------------

func set_editor_interface(eif) -> void:
	editor_interface = eif


func _root() -> Node:
	if editor_interface == null or not editor_interface.has_method("get_edited_scene_root"):
		return null
	return editor_interface.call("get_edited_scene_root")


# -------------------------------------------------------------------
# CREATE SCENE
# Command type: "create_scene"
#
# Expected fields:
#   - path: "res://*.tscn"
#   - name: root node name
#   - root_type: class name, e.g. "Node2D", "Node3D", "Control"
# -------------------------------------------------------------------

func _do_create_scene(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	var path := String(cmd.get("path", "")).strip_edges()
	var name := String(cmd.get("name", "")).strip_edges()
	var root_type := String(cmd.get("root_type", "")).strip_edges()

	if path == "" or not path.ends_with(".tscn"):
		push_warning("create_scene: invalid or missing 'path' (must be res://*.tscn)")
		return
	if name == "":
		push_warning("create_scene: missing 'name'")
		return
	if root_type == "":
		push_warning("create_scene: missing 'root_type'")
		return

	if is_dry_run:
		print("[DRY] create_scene '%s' (%s) at %s" % [name, root_type, path])
		return

	if editor_interface == null:
		push_warning("create_scene: editor_interface is null")
		return

	# Instantiate the root node
	var root := ClassDB.instantiate(root_type)
	if root == null or not (root is Node):
		push_warning("create_scene: cannot instantiate root_type '%s'" % root_type)
		return

	root.name = name

	# Pack into a new PackedScene
	var scene := PackedScene.new()
	var ok := scene.pack(root)
	# Free the temporary root — it was only used for packing
	(root as Node).queue_free()
	if ok != OK:
		push_warning("create_scene: failed to pack scene for %s" % path)
		return

	var base_dir := path.get_base_dir()
	if base_dir != "" and base_dir != "res://":
		DirAccess.make_dir_recursive_absolute(base_dir)

	var save_err := ResourceSaver.save(scene, path)
	if save_err != OK:
		push_warning("create_scene: ResourceSaver.save failed for %s (err=%d)" % [path, save_err])
		return

	# Open the newly created scene in the editor so it becomes the edited scene.
	if editor_interface.has_method("open_scene_from_path"):
		editor_interface.call("open_scene_from_path", path)
	else:
		push_warning("create_scene: editor_interface has no 'open_scene_from_path', scene saved but not opened.")

	print("[DreamAiri] create_scene: created and opened %s" % path)


# -------------------------------------------------------------------
# OPEN SCENE
# Command type: "open_scene"
#
# Expected fields:
#   - path: "res://*.tscn"
# -------------------------------------------------------------------

func _do_open_scene(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	var path := String(cmd.get("path", "")).strip_edges()
	if path == "":
		push_warning("open_scene: missing 'path'")
		return

	if is_dry_run:
		print("[DRY] open_scene %s" % path)
		return

	if editor_interface == null:
		push_warning("open_scene: editor_interface is null")
		return

	if editor_interface.has_method("open_scene_from_path"):
		editor_interface.call("open_scene_from_path", path)
		print("[DreamAiri] open_scene: opened %s" % path)
	else:
		push_warning("open_scene: editor_interface has no 'open_scene_from_path'")


# -------------------------------------------------------------------
# SAVE SCENE
# Command type: "save_scene"
#
# Expected fields (optional):
#   - path: if empty or matches current scene path -> normal save
#           if different                         -> Save As
# -------------------------------------------------------------------

func _do_save_scene(cmd: Dictionary, is_dry_run: bool) -> void:
	var requested_path := String(cmd.get("path", "")).strip_edges()

	if is_dry_run:
		print("[DRY] save_scene (requested_path=%s)" % requested_path)
		return

	if editor_interface == null:
		push_warning("save_scene: editor_interface is null")
		return

	var root := _root()
	if root == null:
		push_warning("save_scene: no edited scene root")
		return

	var current_path := String(root.scene_file_path)

	# Case 1: No path given, or same as current scene -> just save current
	if requested_path == "" or requested_path == current_path:
		if editor_interface.has_method("save_scene"):
			var err := editor_interface.call("save_scene")
			if err != OK:
				push_warning("save_scene: editor_interface.save_scene() failed (err=%d)" % err)
			else:
				print("[DreamAiri] save_scene: saved current scene at %s" % current_path)
		else:
			push_warning("save_scene: editor_interface has no 'save_scene'")
		return

	# Case 2: Different path requested -> Save As
	if editor_interface.has_method("save_scene_as"):
		var err2 := editor_interface.call("save_scene_as", requested_path)
		if err2 != OK:
			push_warning("save_scene: editor_interface.save_scene_as(%s) failed (err=%d)" % [requested_path, err2])
		else:
			print("[DreamAiri] save_scene: saved scene as %s" % requested_path)
	else:
		push_warning("save_scene: editor_interface has no 'save_scene_as', cannot save as %s" % requested_path)

func _do_ensure_scene_saved(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	_do_save_scene(cmd, is_dry_run)
