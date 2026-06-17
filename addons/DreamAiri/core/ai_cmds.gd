@tool
extends Node

signal commands_executed(executed: int, dropped: int)
signal validation_ready(report: Dictionary)

var editor_interface: Object = null
var _raw_context_text := ""
var _last_validation_report: Dictionary = {}
var _last_editor_log_size: int = -1

const MAX_LOG_SCAN_BYTES := 256 * 1024
const MAX_UNDO_ENTRIES := 32
const UNDO_SNAPSHOT_DIR := "res://.dreamairi/.undo"

var _undo_snapshots: Array = []

# --- Modules ---
var _m_scene   = preload("res://addons/DreamAiri/core/cmd_components/cmd_scene.gd").new()
var _m_nodes   = preload("res://addons/DreamAiri/core/cmd_components/cmd_node.gd").new()
var _m_scripts = preload("res://addons/DreamAiri/core/cmd_components/cmd_scripts.gd").new()
var _m_project = preload("res://addons/DreamAiri/core/cmd_components/cmd_project_settings.gd").new()

# Central constants hub
const AI_CONSTS := preload("res://addons/DreamAiri/core/ai_consts.gd")

func set_editor_interface(eif) -> void:
	editor_interface = eif
	var mods := [_m_scene, _m_nodes, _m_scripts, _m_project]
	for m in mods:
		if is_instance_valid(m) and m.has_method("set_editor_interface"):
			m.call("set_editor_interface", eif)

func set_raw_context(text: String) -> void:
	_raw_context_text = String(text)

func get_last_validation_report() -> Dictionary:
	return _last_validation_report.duplicate(true)

func apply_commands(spec: Dictionary, is_dry_run: bool) -> Dictionary:
	if not spec.has("commands") or typeof(spec["commands"]) != TYPE_ARRAY:
		push_warning("apply_commands: missing 'commands' array")
		var empty_report := _build_validation_report([], [], is_dry_run)
		_last_validation_report = empty_report
		emit_signal("validation_ready", empty_report)
		return empty_report

	var original: Array = spec["commands"]
	var items: Array = _sanitize_commands(original)
	var dropped: int = original.size() - items.size()
	_snapshot_output_log_cursor()
	var undo_snapshot: Dictionary = {}
	if not is_dry_run and items.size() > 0:
		undo_snapshot = _capture_undo_snapshot(items)

	if is_instance_valid(_m_nodes) and _m_nodes.has_method("clear_pending_nodes"):
		_m_nodes.clear_pending_nodes()

	var dispatch := {
		AI_CONSTS.CMD_CREATE_SCENE:              Callable(_m_scene,   "_do_create_scene"),
		AI_CONSTS.CMD_OPEN_SCENE:                Callable(_m_scene,   "_do_open_scene"),
		AI_CONSTS.CMD_SAVE_SCENE:                Callable(_m_scene,   "_do_save_scene"),
		AI_CONSTS.CMD_ENSURE_SCENE_SAVED:        Callable(_m_scene,   "_do_ensure_scene_saved"),
		AI_CONSTS.CMD_ADD_NODE:                  Callable(_m_nodes,   "_do_add_node"),
		AI_CONSTS.CMD_ENSURE_NODE:               Callable(_m_nodes,   "_do_ensure_node"),
		AI_CONSTS.CMD_ENSURE_CHILD_NODE:         Callable(_m_nodes,   "_do_ensure_child_node"),
		AI_CONSTS.CMD_ENSURE_COLLISION_SHAPE:    Callable(_m_nodes,   "_do_ensure_collision_shape"),
		AI_CONSTS.CMD_ENSURE_SPRITE_TEXTURE:     Callable(_m_nodes,   "_do_ensure_sprite_texture"),
		AI_CONSTS.CMD_ENSURE_SIGNAL_CONNECTION:  Callable(_m_nodes,   "_do_ensure_signal_connection"),
		AI_CONSTS.CMD_INSTANCE_SCENE:            Callable(_m_nodes,   "_do_instance_scene"),
		AI_CONSTS.CMD_SET_PROPERTY:              Callable(_m_nodes,   "_do_set_property"),
		AI_CONSTS.CMD_SELECT_NODE:               Callable(_m_nodes,   "_do_select_node"),
		AI_CONSTS.CMD_REMOVE_NODE:               Callable(_m_nodes,   "_do_remove_node"),
		AI_CONSTS.CMD_RENAME_NODE:               Callable(_m_nodes,   "_do_rename_node"),
		AI_CONSTS.CMD_MOVE_NODE:                 Callable(_m_nodes,   "_do_move_node"),
		AI_CONSTS.CMD_MANAGE_GROUP:              Callable(_m_nodes,   "_do_manage_group"),
		AI_CONSTS.CMD_REMOVE_SIGNAL_CONNECTION:  Callable(_m_nodes,   "_do_remove_signal_connection"),
		AI_CONSTS.CMD_CONFIGURE_ANIMATION:       Callable(_m_nodes,   "_do_configure_animation"),
		AI_CONSTS.CMD_ATTACH_SCRIPT:             Callable(_m_scripts, "_do_attach_script"),
		AI_CONSTS.CMD_EDIT_SCRIPT:               Callable(_m_scripts, "_do_edit_script"),
		AI_CONSTS.CMD_EDIT_SCRIPT_PATCH:         Callable(_m_scripts, "_do_edit_script_patch"),
		AI_CONSTS.CMD_SET_PROJECT_SETTING:       Callable(_m_project, "_do_set_project_setting"),
		AI_CONSTS.CMD_CLEAR_PROJECT_SETTING:     Callable(_m_project, "_do_clear_project_setting"),
		AI_CONSTS.CMD_CONFIGURE_INPUT_ACTION:    Callable(_m_project, "_do_configure_input_action"),
		AI_CONSTS.CMD_ENSURE_INPUT_ACTION:       Callable(_m_project, "_do_ensure_input_action"),
	}

	# Handlers that take (cmd, is_dry_run)
	var two_arg_handlers := {
		AI_CONSTS.CMD_SAVE_SCENE: true,
	}

	# Commands that change the active scene — need frame delay after
	var scene_changing_commands := [
		AI_CONSTS.CMD_CREATE_SCENE,
		AI_CONSTS.CMD_OPEN_SCENE,
	]

	var executed: int = 0
	var command_results: Array = []
	for i in range(items.size()):
		var cmd_any: Variant = items[i]
		if typeof(cmd_any) != TYPE_DICTIONARY:
			continue
		var cmd: Dictionary = cmd_any as Dictionary
		var t: String = String(cmd.get("type", ""))

		var handler: Callable = dispatch.get(t, Callable())
		if not handler.is_valid():
			command_results.append({
				"index": i,
				"type": t,
				"success": false,
				"message": "No handler for command type"
			})
			push_warning("No handler for type: %s" % t)
			continue

		if two_arg_handlers.has(t):
			handler.call(cmd, is_dry_run)
		else:
			handler.call(cmd, is_dry_run, null)
		executed += 1

		# After scene-changing commands, wait for editor to finish processing.
		# open_scene_from_path() is deferred — the new scene root is NOT available
		# until the editor processes the next frame(s). We MUST yield here.
		# Note: Callable.call() above does NOT propagate await, so we await
		# directly on the SceneTree signal from THIS node.
		if t in scene_changing_commands and not is_dry_run:
			print("[DreamAiri-DEBUG] Scene-changing command '%s' finished. Waiting for editor..." % t)
			var tree := get_tree()
			if tree == null:
				print("[DreamAiri-DEBUG] get_tree() returned null, trying Engine.get_main_loop()")
				var ml = Engine.get_main_loop()
				if ml is SceneTree:
					tree = ml as SceneTree
					print("[DreamAiri-DEBUG] Got SceneTree from Engine.get_main_loop()")
			if tree != null:
				print("[DreamAiri-DEBUG] Awaiting 3 process frames...")
				await tree.process_frame
				print("[DreamAiri-DEBUG] Frame 1 done")
				await tree.process_frame
				print("[DreamAiri-DEBUG] Frame 2 done")
				await tree.process_frame
				print("[DreamAiri-DEBUG] Frame 3 done. Scene root: %s" % str(_root()))
			else:
				push_warning("[DreamAiri-DEBUG] Cannot await frame: no SceneTree available.")

		var post := _post_validate_command(cmd, is_dry_run)
		post["index"] = i
		post["type"] = t
		command_results.append(post)

	if not is_dry_run and executed > 0 and not undo_snapshot.is_empty():
		_push_undo_snapshot(undo_snapshot)

	print("[DreamAiri] Executed %d command(s). Dropped %d invalid." % [executed, dropped])
	emit_signal("commands_executed", executed, dropped)

	var executed_types := []
	for c in items:
		if typeof(c) == TYPE_DICTIONARY and c.has("type"):
			executed_types.append(String(c["type"]))
	if not is_dry_run:
		_print_post_command_hints(executed_types)

	var report := _build_validation_report(command_results, items, is_dry_run)
	report["executed"] = executed
	report["dropped"] = dropped
	report["executed_types"] = executed_types
	_last_validation_report = report.duplicate(true)
	emit_signal("validation_ready", report)
	return report

# Public API: undo the last applied AI batch
func undo_last_action() -> bool:
	if _undo_snapshots.is_empty():
		push_warning("Undo AI: nothing to undo.")
		return false
	var snapshot_any := _undo_snapshots.pop_back()
	if typeof(snapshot_any) != TYPE_DICTIONARY:
		return false
	var snapshot := snapshot_any as Dictionary
	var ok := _restore_undo_snapshot(snapshot)
	_cleanup_undo_snapshot(snapshot)
	if ok:
		print("[DreamAiri] Undo AI: restored previous state.")
	return ok

# =============================================================================
# Validation & normalization
# =============================================================================

func _sanitize_commands(items: Array) -> Array:
	var out: Array = []
	for raw in items:
		if typeof(raw) != TYPE_DICTIONARY:
			continue
		var cmd: Dictionary = (raw as Dictionary).duplicate(true)

		# Support alias: {"command": "..."} -> {"type": "..."}
		if not cmd.has("type") and cmd.has("command"):
			cmd["type"] = String(cmd["command"])

		var t := String(cmd.get("type","")).strip_edges()
		if t == "":
			push_warning("Dropping command with empty 'type'")
			continue

		t = t.to_lower()
		cmd["type"] = t

		if not AI_CONSTS.VALID_TYPES.has(t):
			push_warning("Dropping command with unknown 'type': %s" % t)
			continue

		# ---- normalization for set_property targets ----
		if t == AI_CONSTS.CMD_SET_PROPERTY:
			var tgt := String(cmd.get("target","")).strip_edges()
			if tgt == "" or tgt.begins_with("@export"):
				cmd["target"] = ""

		# Backward compat: edit_script_patch is normalized to edit_script with mode=patch.
		if t == AI_CONSTS.CMD_EDIT_SCRIPT_PATCH:
			cmd["mode"] = "patch"

		var err := _validate_command_schema(t, cmd)
		if err != "":
			push_warning("Dropping %s: %s" % [t, err])
			continue

		out.append(cmd)
	return out

# Returns "" if valid; otherwise an error message.
func _validate_command_schema(t: String, cmd: Dictionary) -> String:
	match t:
		AI_CONSTS.CMD_CREATE_SCENE:
			var path := String(cmd.get("path",""))
			if path == "" or path.get_extension().to_lower() != "tscn":
				return "path must be res://*.tscn"
			if String(cmd.get("root_type","")) == "":
				return "missing 'root_type'"
			if String(cmd.get("name","")) == "":
				return "missing 'name'"
			return ""
		AI_CONSTS.CMD_ADD_NODE, AI_CONSTS.CMD_ENSURE_NODE:
			if String(cmd.get("node_type","")) == "":
				return "missing 'node_type'"
			if String(cmd.get("name","")).strip_edges() == "":
				return "missing 'name'"
			return ""
		AI_CONSTS.CMD_ENSURE_CHILD_NODE:
			if String(cmd.get("node_type","")) == "":
				return "missing 'node_type'"
			if String(cmd.get("name","")).strip_edges() == "":
				return "missing 'name'"
			if String(cmd.get("parent","")).strip_edges() == "":
				return "missing 'parent'"
			return ""
		AI_CONSTS.CMD_ENSURE_COLLISION_SHAPE:
			return ""
		AI_CONSTS.CMD_ENSURE_SPRITE_TEXTURE:
			if String(cmd.get("target","")).strip_edges() == "":
				return "missing 'target'"
			return ""
		AI_CONSTS.CMD_ENSURE_SIGNAL_CONNECTION:
			if String(cmd.get("source","")).strip_edges() == "":
				return "missing 'source'"
			if String(cmd.get("target","")).strip_edges() == "":
				return "missing 'target'"
			if String(cmd.get("signal","")).strip_edges() == "":
				return "missing 'signal'"
			if String(cmd.get("method","")).strip_edges() == "":
				return "missing 'method'"
			return ""
		AI_CONSTS.CMD_SET_PROPERTY:
			if String(cmd.get("property","")) == "":
				return "missing 'property'"
			if not cmd.has("value"):
				return "missing 'value'"
			return ""
		AI_CONSTS.CMD_ATTACH_SCRIPT:
			# target is optional; empty means "attach to current scene root"
			if String(cmd.get("path","")) == "":
				return "missing 'path'"
			# Code is optional — if the file already exists on disk, path-only is valid.
			# The executor (_do_attach_script) handles this case.
			return ""
		AI_CONSTS.CMD_SAVE_SCENE, AI_CONSTS.CMD_ENSURE_SCENE_SAVED:
			return ""
		AI_CONSTS.CMD_OPEN_SCENE:
			if String(cmd.get("path","")) == "":
				return "missing 'path'"
			return ""
		AI_CONSTS.CMD_SELECT_NODE:
			if String(cmd.get("name","")) == "":
				return "missing 'name'"
			return ""
		AI_CONSTS.CMD_EDIT_SCRIPT, AI_CONSTS.CMD_EDIT_SCRIPT_PATCH:
			var nc := ""
			if cmd.has("new_code"):
				nc = String(cmd["new_code"])
			else:
				nc = String(cmd.get("code",""))

			var has_patches := cmd.has("patches") and typeof(cmd["patches"]) == TYPE_ARRAY and (cmd["patches"] as Array).size() > 0
			var mode := String(cmd.get("mode","")).strip_edges()
			if mode == "":
				if has_patches:
					return ""
				if nc.strip_edges() == "":
					return "missing 'new_code' (or 'code') for default append mode"
				return ""
			match mode:
				"append":
					if nc.strip_edges() == "":
						return "missing 'new_code' (or 'code') for append mode"
					return ""
				"replace_file":
					if nc.strip_edges() == "":
						return "missing 'new_code' (or 'code') for replace_file mode"
					return ""
				"patch":
					if not has_patches:
						return "missing 'patches' array for patch mode"
					return ""
				_:
					return "unknown edit_script mode: %s" % mode
		AI_CONSTS.CMD_SET_PROJECT_SETTING:
			var key1 := String(cmd.get("key","")).strip_edges()
			if key1 == "":
				return "missing 'key'"
			if not cmd.has("value"):
				return "missing 'value'"
			return ""
		AI_CONSTS.CMD_CLEAR_PROJECT_SETTING:
			var key2 := String(cmd.get("key","")).strip_edges()
			if key2 == "":
				return "missing 'key'"
			return ""
		AI_CONSTS.CMD_CONFIGURE_INPUT_ACTION, AI_CONSTS.CMD_ENSURE_INPUT_ACTION:
			var action := String(cmd.get("action","")).strip_edges()
			if action == "":
				return "missing 'action'"
			if cmd.has("events") and typeof(cmd["events"]) != TYPE_ARRAY:
				return "'events' must be an array if present"
			return ""
		AI_CONSTS.CMD_INSTANCE_SCENE:
			var isp := String(cmd.get("scene_path","")).strip_edges()
			if isp == "" or not (isp.begins_with("res://")):
				return "missing or invalid 'scene_path'"
			return ""
		AI_CONSTS.CMD_REMOVE_NODE:
			if String(cmd.get("name","")).strip_edges() == "":
				return "missing 'name'"
			return ""
		AI_CONSTS.CMD_RENAME_NODE:
			if String(cmd.get("name","")).strip_edges() == "":
				return "missing 'name'"
			if String(cmd.get("new_name","")).strip_edges() == "":
				return "missing 'new_name'"
			return ""
		AI_CONSTS.CMD_MOVE_NODE:
			if String(cmd.get("name","")).strip_edges() == "":
				return "missing 'name'"
			return ""
		AI_CONSTS.CMD_MANAGE_GROUP:
			if String(cmd.get("target","")).strip_edges() == "":
				return "missing 'target'"
			if String(cmd.get("group","")).strip_edges() == "":
				return "missing 'group'"
			var grp_action := String(cmd.get("action","")).strip_edges().to_lower()
			if grp_action != "add" and grp_action != "remove":
				return "action must be 'add' or 'remove'"
			return ""
		AI_CONSTS.CMD_REMOVE_SIGNAL_CONNECTION:
			if String(cmd.get("source","")).strip_edges() == "":
				return "missing 'source'"
			if String(cmd.get("signal","")).strip_edges() == "":
				return "missing 'signal'"
			if String(cmd.get("target","")).strip_edges() == "":
				return "missing 'target'"
			if String(cmd.get("method","")).strip_edges() == "":
				return "missing 'method'"
			return ""
		AI_CONSTS.CMD_CONFIGURE_ANIMATION:
			if String(cmd.get("animation_name","")).strip_edges() == "":
				return "missing 'animation_name'"
			return ""
		_:
			return "unknown command"

func _print_post_command_hints(executed_types: Array) -> void:
	var hints := {}
	hints[AI_CONSTS.CMD_EDIT_SCRIPT] = "Script updated. You may need to close and reopen the script tab to see changes."
	hints[AI_CONSTS.CMD_EDIT_SCRIPT_PATCH] = "Patch-based script edit applied."
	hints[AI_CONSTS.CMD_CONFIGURE_INPUT_ACTION] = "Input Map updated. Reopen Project Settings -> Input Map if needed."
	hints[AI_CONSTS.CMD_ENSURE_INPUT_ACTION] = "Input Map ensured idempotently."
	hints[AI_CONSTS.CMD_SET_PROJECT_SETTING] = "Project setting changed. Reopen Project Settings to confirm."
	hints[AI_CONSTS.CMD_ADD_NODE] = "Node added. Should appear in the scene tree immediately."
	hints[AI_CONSTS.CMD_ENSURE_NODE] = "Node ensured (create/update)."
	hints[AI_CONSTS.CMD_SET_PROPERTY] = "Property changed."
	hints[AI_CONSTS.CMD_INSTANCE_SCENE] = "Scene instanced."

	for tt in executed_types:
		if hints.has(tt):
			print("[DreamAiri] " + hints[tt])

func _root() -> Node:
	if editor_interface == null or not editor_interface.has_method("get_edited_scene_root"):
		return null
	return editor_interface.call("get_edited_scene_root")

func _find_node_by_name(root: Node, name: String) -> Node:
	if root == null:
		return null
	var n := String(name).strip_edges()
	if n == "":
		return root
	if n == root.name:
		return root
	var lower := n.to_lower()
	if lower in ["root", "scene_root", "root_node", "/", "."]:
		return root
	return root.find_child(n, true, false)

func _path_parts(path_text: String) -> Array:
	var parts: Array = []
	for part_any in String(path_text).split("/", false):
		var part := String(part_any).strip_edges()
		if part == "" or part == ".":
			continue
		parts.append(part)
	return parts

func _normalize_scene_relative_target(root: Node, target: String) -> String:
	if root == null:
		return String(target).strip_edges()
	var rel := String(target).strip_edges()
	if rel == "":
		return ""
	var lower := rel.to_lower()
	if lower in ["root", "scene_root", "root_node", "/", ".", "./", "/root"]:
		return ""
	if rel.begins_with("./"):
		rel = rel.substr(2)
	if rel.begins_with("/"):
		rel = rel.substr(1)
	if rel == "root":
		rel = ""
	elif rel.begins_with("root/"):
		rel = rel.substr("root/".length())
	var root_name := String(root.name)
	if rel == root_name:
		return ""
	var root_prefix := root_name + "/"
	if rel.begins_with(root_prefix):
		rel = rel.substr(root_prefix.length())
	if rel == ".":
		return ""
	return rel

func _find_node_by_path_suffix(root: Node, path_text: String) -> Node:
	if root == null:
		return null
	var parts := _path_parts(path_text)
	if parts.is_empty():
		return null
	var leaf := String(parts[parts.size() - 1])
	var stack: Array = [root]
	while stack.size() > 0:
		var item: Variant = stack.pop_back()
		if not (item is Node):
			continue
		var node := item as Node
		if String(node.name) == leaf:
			var cursor: Node = node
			var ok := true
			for i in range(parts.size() - 1, -1, -1):
				if cursor == null or String(cursor.name) != String(parts[i]):
					ok = false
					break
				cursor = cursor.get_parent()
			if ok:
				return node
		for c in node.get_children():
			if c is Node:
				stack.append(c)
	return null

func _find_node_by_target(root: Node, target: String) -> Node:
	var t := String(target).strip_edges()
	if root == null:
		return null
	if t == "":
		return root
	if t == root.name:
		return root
	if t.begins_with("/") and root.get_tree() != null:
		var abs_node := root.get_tree().root.get_node_or_null(NodePath(t))
		if abs_node != null and (abs_node == root or root.is_ancestor_of(abs_node)):
			return abs_node
	var rel := _normalize_scene_relative_target(root, t)
	if rel == "":
		return root
	var rel_node := root.get_node_or_null(NodePath(rel))
	if rel_node != null:
		return rel_node
	var suffix_node := _find_node_by_path_suffix(root, rel)
	if suffix_node != null:
		return suffix_node
	if rel != t:
		var suffix_original := _find_node_by_path_suffix(root, t)
		if suffix_original != null:
			return suffix_original
	if t.find("/") != -1:
		var leaf_source := rel if rel != "" else t
		var parts := leaf_source.split("/", false)
		if parts.size() > 0:
			var leaf := String(parts[parts.size() - 1]).strip_edges()
			if leaf != "":
				var leaf_node := _find_node_by_name(root, leaf)
				if leaf_node != null:
					return leaf_node
	return _find_node_by_name(root, rel if rel != "" else t)

func _find_node_under_parent(parent: Node, name: String) -> Node:
	if parent == null:
		return null
	var n := String(name).strip_edges()
	if n == "":
		return null
	for c in parent.get_children():
		if c is Node and String((c as Node).name) == n:
			return c
	return null

func _post_validate_command(cmd: Dictionary, is_dry_run: bool) -> Dictionary:
	if is_dry_run:
		return {"success": true, "message": "dry_run"}

	var t := String(cmd.get("type", ""))
	match t:
		AI_CONSTS.CMD_ADD_NODE, AI_CONSTS.CMD_ENSURE_NODE, AI_CONSTS.CMD_ENSURE_CHILD_NODE:
			var root := _root()
			if root == null:
				return {"success": false, "message": "No edited scene root"}
			var parent_name := String(cmd.get("parent", "")).strip_edges()
			var parent := root if parent_name == "" else _find_node_by_target(root, parent_name)
			if parent == null:
				return {"success": false, "message": "Parent not found after apply"}
			var name := String(cmd.get("name", "")).strip_edges()
			var n := _find_node_under_parent(parent, name)
			if n == null:
				return {"success": false, "message": "Node missing after apply"}
			return {"success": true, "message": "ok"}
		AI_CONSTS.CMD_INSTANCE_SCENE:
			var r5 := _root()
			if r5 == null:
				return {"success": false, "message": "No edited scene root"}
			var iparent_name := String(cmd.get("parent", "")).strip_edges()
			var iparent := r5 if iparent_name == "" else _find_node_by_target(r5, iparent_name)
			if iparent == null:
				return {"success": false, "message": "Parent not found after instance_scene"}
			var iname := String(cmd.get("name", "")).strip_edges()
			if iname == "":
				iname = String(cmd.get("scene_path", "")).get_file().get_basename().replace(" ", "_")
			var ichild := _find_node_under_parent(iparent, iname)
			if ichild == null:
				return {"success": false, "message": "Instanced node missing after apply"}
			return {"success": true, "message": "ok"}
		AI_CONSTS.CMD_ATTACH_SCRIPT:
			var path := String(cmd.get("path", "")).strip_edges()
			if path == "" or not FileAccess.file_exists(path):
				return {"success": false, "message": "Script file missing after attach"}
			var text := _read_file_text(path)
			if _m_scripts.has_method("validate_gdscript_source"):
				var parsed := _m_scripts.call("validate_gdscript_source", text, path)
				if typeof(parsed) == TYPE_DICTIONARY and not bool((parsed as Dictionary).get("ok", false)):
					return {"success": false, "message": String((parsed as Dictionary).get("message", "script parse failed"))}
			return {"success": true, "message": "ok"}
		AI_CONSTS.CMD_EDIT_SCRIPT, AI_CONSTS.CMD_EDIT_SCRIPT_PATCH:
			var path_edit := String(cmd.get("path", "")).strip_edges()
			if path_edit != "":
				if not FileAccess.file_exists(path_edit):
					return {"success": false, "message": "Edited script path not found"}
				var text_edit := _read_file_text(path_edit)
				if _m_scripts.has_method("validate_gdscript_source"):
					var parsed_edit := _m_scripts.call("validate_gdscript_source", text_edit, path_edit)
					if typeof(parsed_edit) == TYPE_DICTIONARY and not bool((parsed_edit as Dictionary).get("ok", false)):
						return {"success": false, "message": String((parsed_edit as Dictionary).get("message", "script parse failed"))}
			return {"success": true, "message": "ok"}
		AI_CONSTS.CMD_CONFIGURE_INPUT_ACTION, AI_CONSTS.CMD_ENSURE_INPUT_ACTION:
			var action := String(cmd.get("action", "")).strip_edges()
			if action == "" or not InputMap.has_action(action):
				return {"success": false, "message": "Input action missing after apply"}
			return {"success": true, "message": "ok"}
		AI_CONSTS.CMD_ENSURE_COLLISION_SHAPE:
			var r1 := _root()
			if r1 == null:
				return {"success": false, "message": "No scene for collision ensure"}
			var target := String(cmd.get("target", "")).strip_edges()
			var target_node := _find_node_by_target(r1, target)
			if target_node == null:
				target_node = r1
			var cs: CollisionShape2D = null
			if target_node is CollisionShape2D:
				cs = target_node as CollisionShape2D
			else:
				var node_name := String(cmd.get("node_name", "CollisionShape2D")).strip_edges()
				var child := _find_node_under_parent(target_node, node_name)
				if child is CollisionShape2D:
					cs = child as CollisionShape2D
			if cs == null or cs.shape == null:
				return {"success": false, "message": "Collision shape not assigned"}
			return {"success": true, "message": "ok"}
		AI_CONSTS.CMD_ENSURE_SPRITE_TEXTURE:
			var r2 := _root()
			if r2 == null:
				return {"success": false, "message": "No scene for sprite ensure"}
			var target2 := String(cmd.get("target", "")).strip_edges()
			var node2 := _find_node_by_target(r2, target2)
			if not (node2 is Sprite2D):
				return {"success": false, "message": "Target sprite not found"}
			if (node2 as Sprite2D).texture == null:
				return {"success": false, "message": "Sprite texture still missing"}
			return {"success": true, "message": "ok"}
		AI_CONSTS.CMD_ENSURE_SIGNAL_CONNECTION:
			var r3 := _root()
			if r3 == null:
				return {"success": false, "message": "No scene for signal ensure"}
			var src := _find_node_by_target(r3, String(cmd.get("source", "")))
			var dst := _find_node_by_target(r3, String(cmd.get("target", "")))
			if src == null or dst == null:
				return {"success": false, "message": "Signal source/target missing"}
			var sig := String(cmd.get("signal", "")).strip_edges()
			var method := String(cmd.get("method", "")).strip_edges()
			var callable := Callable(dst, method)
			if not src.is_connected(sig, callable):
				return {"success": false, "message": "Signal not connected"}
			return {"success": true, "message": "ok"}
		AI_CONSTS.CMD_SAVE_SCENE, AI_CONSTS.CMD_ENSURE_SCENE_SAVED:
			var requested_path := String(cmd.get("path", "")).strip_edges()
			if requested_path != "" and not FileAccess.file_exists(requested_path):
				return {"success": false, "message": "Scene file not found after save"}
			var r4 := _root()
			if r4 == null:
				return {"success": false, "message": "No current scene after save"}
			return {"success": true, "message": "ok"}
		_:
			return {"success": true, "message": "ok"}

func _build_validation_report(command_results: Array, applied_commands: Array, is_dry_run: bool) -> Dictionary:
	var report := {
		"ok": true,
		"dry_run": is_dry_run,
		"has_blocking_errors": false,
		"command_results": command_results,
		"diagnostics": {
			"script_errors": [],
			"resource_warnings": [],
			"integrity_warnings": [],
			"output_errors": [] # Placeholder for output panel wiring.
		},
		"errors": [],
		"warnings": [],
		"summary": ""
	}

	for r in command_results:
		if typeof(r) != TYPE_DICTIONARY:
			continue
		var ok := bool((r as Dictionary).get("success", false))
		if not ok:
			report["ok"] = false
			report["has_blocking_errors"] = true
			var line := "%s: %s" % [String((r as Dictionary).get("type", "unknown")), String((r as Dictionary).get("message", "failed"))]
			(report["errors"] as Array).append(line)

	if not is_dry_run:
		var script_errors := _collect_script_diagnostics(applied_commands)
		var resource_warnings := _collect_resource_warnings()
		var integrity_warnings := _collect_integrity_warnings(applied_commands)
		var output_errors := _collect_output_errors()
		var diagnostics := report["diagnostics"] as Dictionary
		diagnostics["script_errors"] = script_errors
		diagnostics["resource_warnings"] = resource_warnings
		diagnostics["integrity_warnings"] = integrity_warnings
		diagnostics["output_errors"] = output_errors
		report["diagnostics"] = diagnostics

		for se in script_errors:
			(report["errors"] as Array).append(String(se))
		for oe in output_errors:
			(report["errors"] as Array).append(String(oe))
		for rw in resource_warnings:
			(report["warnings"] as Array).append(String(rw))
		for iw in integrity_warnings:
			(report["warnings"] as Array).append(String(iw))

		if script_errors.size() > 0 or output_errors.size() > 0:
			report["ok"] = false
			report["has_blocking_errors"] = true

	var err_count := (report["errors"] as Array).size()
	var warn_count := (report["warnings"] as Array).size()
	report["summary"] = "Validation finished: %d error(s), %d warning(s)." % [err_count, warn_count]
	return report

func _collect_script_diagnostics(applied_commands: Array) -> Array:
	var paths: Array = []
	for c in applied_commands:
		if typeof(c) != TYPE_DICTIONARY:
			continue
		var d := c as Dictionary
		var t := String(d.get("type", ""))
		if t == AI_CONSTS.CMD_ATTACH_SCRIPT or t == AI_CONSTS.CMD_EDIT_SCRIPT or t == AI_CONSTS.CMD_EDIT_SCRIPT_PATCH:
			var path := String(d.get("path", "")).strip_edges()
			if path != "" and not paths.has(path):
				paths.append(path)

	# Optional quick scan in scripts folder to catch hidden parse errors.
	var scripts_dir := "res://scripts"
	if DirAccess.open(scripts_dir) != null:
		_collect_script_paths_recursive(scripts_dir, paths, 64)

	var diags: Array = []
	for path_any in paths:
		var path := String(path_any).strip_edges()
		if path == "" or not path.ends_with(".gd"):
			continue
		if not FileAccess.file_exists(path):
			continue
		var text := _read_file_text(path)
		if _m_scripts.has_method("validate_gdscript_source"):
			var res := _m_scripts.call("validate_gdscript_source", text, path)
			if typeof(res) == TYPE_DICTIONARY and not bool((res as Dictionary).get("ok", false)):
				diags.append("%s: %s" % [path, String((res as Dictionary).get("message", "parse failed"))])
	return diags

func _collect_script_paths_recursive(base: String, out: Array, max_paths: int) -> void:
	if out.size() >= max_paths:
		return
	var dir := DirAccess.open(base)
	if dir == null:
		return
	dir.list_dir_begin()
	while true:
		var name := dir.get_next()
		if name == "":
			break
		if name.begins_with("."):
			continue
		var child := base.path_join(name)
		if dir.current_is_dir():
			_collect_script_paths_recursive(child, out, max_paths)
			if out.size() >= max_paths:
				break
		elif child.ends_with(".gd"):
			if not out.has(child):
				out.append(child)
			if out.size() >= max_paths:
				break
	dir.list_dir_end()

func _collect_resource_warnings() -> Array:
	var warnings: Array = []
	var root := _root()
	if root == null:
		return warnings

	var stack: Array = [root]
	while stack.size() > 0:
		var n := stack.pop_back()
		if n is Sprite2D:
			var sp := n as Sprite2D
			if sp.texture == null:
				warnings.append("Sprite2D missing texture: %s" % String(sp.get_path()))
		if n is CollisionShape2D:
			var cs := n as CollisionShape2D
			if cs.shape == null:
				warnings.append("CollisionShape2D missing shape: %s" % String(cs.get_path()))
		for c in n.get_children():
			if c is Node:
				stack.append(c)
	return warnings

func _collect_integrity_warnings(applied_commands: Array) -> Array:
	var warnings: Array = []
	var root := _root()
	if root == null:
		return warnings
	for c in applied_commands:
		if typeof(c) != TYPE_DICTIONARY:
			continue
		var d := c as Dictionary
		var t := String(d.get("type", ""))
		if t != AI_CONSTS.CMD_ENSURE_NODE and t != AI_CONSTS.CMD_ENSURE_CHILD_NODE:
			continue
		var parent_name := String(d.get("parent", "")).strip_edges()
		var parent := root if parent_name == "" else _find_node_by_target(root, parent_name)
		if parent == null:
			continue
		var wanted := String(d.get("name", "")).strip_edges()
		if wanted == "":
			continue
		var exact_count := 0
		var prefixed_count := 0
		for child in parent.get_children():
			if not (child is Node):
				continue
			var child_name := String((child as Node).name)
			if child_name == wanted:
				exact_count += 1
			elif child_name.begins_with(wanted):
				prefixed_count += 1
		if exact_count == 0:
			warnings.append("ensure node missing after apply: %s under %s" % [wanted, String(parent.get_path())])
		if prefixed_count > 1:
			warnings.append("Possible duplicate ensured nodes for '%s' under %s" % [wanted, String(parent.get_path())])
	return warnings

func _snapshot_output_log_cursor() -> void:
	var path := _resolve_editor_log_path()
	if path == "":
		_last_editor_log_size = -1
		return
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_last_editor_log_size = -1
		return
	_last_editor_log_size = int(f.get_length())
	f.close()

func _collect_output_errors() -> Array:
	var path := _resolve_editor_log_path()
	if path == "":
		return []
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return []
	var file_size := int(f.get_length())
	if _last_editor_log_size < 0:
		_last_editor_log_size = file_size
		f.close()
		return []
	if _last_editor_log_size > file_size:
		_last_editor_log_size = file_size
		f.close()
		return []
	if _last_editor_log_size == file_size:
		f.close()
		return []

	var start := _last_editor_log_size
	if file_size - start > MAX_LOG_SCAN_BYTES:
		start = file_size - MAX_LOG_SCAN_BYTES
	f.seek(start)
	var chunk := f.get_as_text()
	f.close()
	_last_editor_log_size = file_size

	if chunk.strip_edges() == "":
		return []
	var out: Array = []
	var seen := {}
	for line_any in chunk.split("\n"):
		var line := _strip_ansi(String(line_any)).strip_edges()
		if line == "":
			continue
		if not _is_actionable_error_line(line):
			continue
		if seen.has(line):
			continue
		seen[line] = true
		out.append(line)
	return out

func _resolve_editor_log_path() -> String:
	var primary := ProjectSettings.globalize_path("user://logs/godot.log")
	if primary != "" and FileAccess.file_exists(primary):
		return primary

	var logs_dir := ProjectSettings.globalize_path("user://logs")
	if logs_dir == "":
		return ""
	var dir := DirAccess.open(logs_dir)
	if dir == null:
		return ""
	var newest_path := ""
	var newest_mtime := -1
	dir.list_dir_begin()
	while true:
		var name := dir.get_next()
		if name == "":
			break
		if name.begins_with(".") or dir.current_is_dir():
			continue
		if not name.to_lower().ends_with(".log"):
			continue
		var candidate := logs_dir.path_join(name)
		var mtime := int(FileAccess.get_modified_time(candidate))
		if mtime > newest_mtime:
			newest_mtime = mtime
			newest_path = candidate
	dir.list_dir_end()
	return newest_path

func _strip_ansi(text: String) -> String:
	var out := text
	var esc := char(27)
	while true:
		var idx := out.find(esc + "[")
		if idx == -1:
			break
		var end := idx + 2
		while end < out.length():
			var ch := out.unicode_at(end)
			if ch >= 64 and ch <= 126:
				end += 1
				break
			end += 1
		out = out.substr(0, idx) + out.substr(end)
	return out

func _is_actionable_error_line(line: String) -> bool:
	var low := line.to_lower()
	if low.find("[dreamairi]") != -1:
		return false
	if low.find("validation finished:") != -1:
		return false
	if low.find("objectdb instances leaked at exit") != -1:
		return false
	if low.find("resources still in use at exit") != -1:
		return false
	if low.find("script error:") != -1:
		return true
	if low.find("parse error:") != -1:
		return true
	if low.find("error:") != -1:
		return true
	return false

func _capture_undo_snapshot(commands: Array) -> Dictionary:
	var out := {
		"files": {},
		"project_settings": {},
		"scene_before_path": "",
		"scene_snapshot_path": "",
		"created_unix": int(Time.get_unix_time_from_system()),
	}

	var file_paths := _collect_undo_file_paths(commands)
	var files := {}
	for p_any in file_paths:
		var p := String(p_any).strip_edges()
		if p == "":
			continue
		var exists := FileAccess.file_exists(p)
		files[p] = {
			"exists": exists,
			"text": _read_file_text(p) if exists else "",
		}
	out["files"] = files

	var keys := _collect_project_setting_keys(commands)
	var settings := {}
	for key_any in keys:
		var key := String(key_any).strip_edges()
		if key == "":
			continue
		if ProjectSettings.has_setting(key):
			settings[key] = {
				"exists": true,
				"value": _clone_variant(ProjectSettings.get_setting(key)),
			}
		else:
			settings[key] = {"exists": false}
	out["project_settings"] = settings

	var scene := _capture_active_scene_snapshot()
	out["scene_before_path"] = String(scene.get("scene_before_path", ""))
	out["scene_snapshot_path"] = String(scene.get("scene_snapshot_path", ""))
	return out

func _collect_undo_file_paths(commands: Array) -> Array:
	var paths: Array = []
	for cmd_any in commands:
		if typeof(cmd_any) != TYPE_DICTIONARY:
			continue
		var cmd := cmd_any as Dictionary
		var t := String(cmd.get("type", "")).strip_edges().to_lower()
		var path := ""
		match t:
			AI_CONSTS.CMD_CREATE_SCENE, AI_CONSTS.CMD_OPEN_SCENE, AI_CONSTS.CMD_SAVE_SCENE, AI_CONSTS.CMD_ENSURE_SCENE_SAVED:
				path = String(cmd.get("path", "")).strip_edges()
			AI_CONSTS.CMD_ATTACH_SCRIPT, AI_CONSTS.CMD_EDIT_SCRIPT, AI_CONSTS.CMD_EDIT_SCRIPT_PATCH:
				path = String(cmd.get("path", "")).strip_edges()
			_:
				path = ""
		if path != "" and not paths.has(path):
			paths.append(path)
	return paths

func _collect_project_setting_keys(commands: Array) -> Array:
	var keys: Array = []
	for cmd_any in commands:
		if typeof(cmd_any) != TYPE_DICTIONARY:
			continue
		var cmd := cmd_any as Dictionary
		var t := String(cmd.get("type", "")).strip_edges().to_lower()
		match t:
			AI_CONSTS.CMD_SET_PROJECT_SETTING, AI_CONSTS.CMD_CLEAR_PROJECT_SETTING:
				var key := String(cmd.get("key", "")).strip_edges()
				if key != "" and not keys.has(key):
					keys.append(key)
			AI_CONSTS.CMD_CONFIGURE_INPUT_ACTION, AI_CONSTS.CMD_ENSURE_INPUT_ACTION:
				var action := String(cmd.get("action", "")).strip_edges()
				if action != "":
					var input_key := "input/" + action
					if not keys.has(input_key):
						keys.append(input_key)
	return keys

func _capture_active_scene_snapshot() -> Dictionary:
	var out := {
		"scene_before_path": "",
		"scene_snapshot_path": "",
	}
	var root := _root()
	if root == null:
		return out
	var scene_before_path := String(root.scene_file_path).strip_edges()
	out["scene_before_path"] = scene_before_path

	var packed := PackedScene.new()
	if packed.pack(root) != OK:
		push_warning("Undo AI: failed to pack current scene snapshot.")
		return out

	var snapshot_path := _next_undo_scene_snapshot_path()
	var dir_path := snapshot_path.get_base_dir()
	if dir_path != "":
		DirAccess.make_dir_recursive_absolute(dir_path)
	var save_err := ResourceSaver.save(packed, snapshot_path)
	if save_err != OK:
		push_warning("Undo AI: failed to save scene snapshot %s (err=%d)." % [snapshot_path, save_err])
		return out
	out["scene_snapshot_path"] = snapshot_path
	return out

func _next_undo_scene_snapshot_path() -> String:
	var ts := int(Time.get_unix_time_from_system())
	var ticks := int(Time.get_ticks_msec())
	return "%s/scene_%d_%d.tscn" % [UNDO_SNAPSHOT_DIR, ts, ticks]

func _push_undo_snapshot(snapshot: Dictionary) -> void:
	_undo_snapshots.append(snapshot.duplicate(true))
	while _undo_snapshots.size() > MAX_UNDO_ENTRIES:
		var first := _undo_snapshots.pop_front()
		if typeof(first) == TYPE_DICTIONARY:
			_cleanup_undo_snapshot(first as Dictionary)

func _cleanup_undo_snapshot(snapshot: Dictionary) -> void:
	var snapshot_path := String(snapshot.get("scene_snapshot_path", "")).strip_edges()
	if snapshot_path == "":
		return
	var abs := ProjectSettings.globalize_path(snapshot_path)
	if abs == "":
		abs = snapshot_path
	if FileAccess.file_exists(abs):
		DirAccess.remove_absolute(abs)

func _restore_undo_snapshot(snapshot: Dictionary) -> bool:
	var restored_any := false

	var files_any := snapshot.get("files", {})
	if typeof(files_any) == TYPE_DICTIONARY:
		var files := files_any as Dictionary
		for p_any in files.keys():
			var path := String(p_any).strip_edges()
			if path == "":
				continue
			var entry_any := files.get(path, {})
			if typeof(entry_any) != TYPE_DICTIONARY:
				continue
			var entry := entry_any as Dictionary
			var existed := bool(entry.get("exists", false))
			if existed:
				var text := String(entry.get("text", ""))
				_write_file_text(path, text)
				restored_any = true
			else:
				if _delete_file(path):
					restored_any = true

	var settings_any := snapshot.get("project_settings", {})
	if typeof(settings_any) == TYPE_DICTIONARY:
		var settings := settings_any as Dictionary
		var touched_setting := false
		for key_any in settings.keys():
			var key := String(key_any).strip_edges()
			if key == "":
				continue
			var entry_any := settings.get(key, {})
			if typeof(entry_any) != TYPE_DICTIONARY:
				continue
			var entry := entry_any as Dictionary
			var existed := bool(entry.get("exists", false))
			if existed:
				ProjectSettings.set_setting(key, entry.get("value"))
			else:
				if ProjectSettings.has_setting(key):
					ProjectSettings.clear(key)
			touched_setting = true
		if touched_setting:
			ProjectSettings.save()
			restored_any = true

	if _restore_scene_from_snapshot(snapshot):
		restored_any = true
	return restored_any

func _restore_scene_from_snapshot(snapshot: Dictionary) -> bool:
	if editor_interface == null or not editor_interface.has_method("open_scene_from_path"):
		return false
	var snapshot_path := String(snapshot.get("scene_snapshot_path", "")).strip_edges()
	if snapshot_path == "":
		return false
	if not FileAccess.file_exists(snapshot_path):
		return false
	var scene_before_path := String(snapshot.get("scene_before_path", "")).strip_edges()
	var open_path := snapshot_path
	if scene_before_path != "":
		var bytes := _read_file_bytes(snapshot_path)
		if bytes.size() > 0:
			_write_file_bytes(scene_before_path, bytes)
		open_path = scene_before_path
	editor_interface.call("open_scene_from_path", open_path)
	return true

func _clone_variant(v: Variant) -> Variant:
	match typeof(v):
		TYPE_DICTIONARY:
			return (v as Dictionary).duplicate(true)
		TYPE_ARRAY:
			return (v as Array).duplicate(true)
		_:
			return v

func _ensure_parent_dir(path: String) -> void:
	var dir_path := String(path).get_base_dir()
	if dir_path == "":
		return
	DirAccess.make_dir_recursive_absolute(dir_path)

func _write_file_text(path: String, content: String) -> bool:
	if path.strip_edges() == "":
		return false
	_ensure_parent_dir(path)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_warning("Undo AI: failed to write %s" % path)
		return false
	f.store_string(content)
	f.close()
	return true

func _read_file_bytes(path: String) -> PackedByteArray:
	if path == "" or not FileAccess.file_exists(path):
		return PackedByteArray()
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return PackedByteArray()
	var size := int(f.get_length())
	var data := f.get_buffer(size)
	f.close()
	return data

func _write_file_bytes(path: String, data: PackedByteArray) -> bool:
	if path.strip_edges() == "":
		return false
	_ensure_parent_dir(path)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_warning("Undo AI: failed to write binary %s" % path)
		return false
	f.store_buffer(data)
	f.close()
	return true

func _delete_file(path: String) -> bool:
	if path.strip_edges() == "":
		return false
	var abs := ProjectSettings.globalize_path(path)
	if abs == "":
		abs = path
	if not FileAccess.file_exists(abs):
		return true
	var err := DirAccess.remove_absolute(abs)
	if err != OK:
		push_warning("Undo AI: failed to remove %s (err=%d)" % [path, err])
		return false
	return true

func _read_file_text(path: String) -> String:
	if path == "" or not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var txt := f.get_as_text()
	f.close()
	return txt
