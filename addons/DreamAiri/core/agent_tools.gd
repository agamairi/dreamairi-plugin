@tool
extends Node

const MAX_FILE_BYTES := 512 * 1024
const MAX_LIST_ENTRIES := 800
const MAX_LOG_SCAN_BYTES := 256 * 1024
const MAX_LOG_LINES := 200
const MAX_TOOL_UNDO_ENTRIES := 64

const PLAN_MEMORY_PATH := "memory://dreamairi/implementation_plan.md"
const TASK_MEMORY_PATH := "memory://dreamairi/tasks.md"
const WALKTHROUGH_MEMORY_PATH := "memory://dreamairi/walkthrough.md"

var _editor_interface: Variant = null
var _conductor_plan_md: String = ""
var _conductor_tasks_md: String = ""
var _conductor_walkthrough_md: String = ""
var _tool_undo_stack: Array = []

func set_editor_interface(eif: Variant) -> void:
	_editor_interface = eif

func get_plan_markdown() -> String:
	return _conductor_plan_md

func get_tasks_markdown() -> String:
	return _conductor_tasks_md

func get_walkthrough_markdown() -> String:
	return _conductor_walkthrough_md

func set_plan_markdown(content: String) -> void:
	_conductor_plan_md = String(content)

func set_tasks_markdown(content: String) -> void:
	_conductor_tasks_md = String(content)

func set_walkthrough_markdown(content: String) -> void:
	_conductor_walkthrough_md = String(content)

func undo_last_action() -> bool:
	if _tool_undo_stack.is_empty():
		return false
	var entry_any := _tool_undo_stack.pop_back()
	if typeof(entry_any) != TYPE_DICTIONARY:
		return false
	var entry := entry_any as Dictionary
	var kind := String(entry.get("kind", "")).strip_edges().to_lower()
	match kind:
		"file_write":
			return _undo_file_write(entry)
		_:
			return false

func get_tool_definitions() -> Array:
	return [
		{
			"type": "function",
			"function": {
				"name": "read_file",
				"description": "Read a text file from the Godot project (.gd, .tscn, .tres, .cfg, etc.)",
				"parameters": {
					"type": "object",
					"properties": {
						"path": {"type": "string", "description": "res:// path to the file"}
					},
					"required": ["path"]
				}
			}
		},
		{
			"type": "function",
			"function": {
				"name": "write_file",
				"description": "Create or overwrite a file with the given content",
				"parameters": {
					"type": "object",
					"properties": {
						"path": {"type": "string", "description": "res:// path to the file"},
						"content": {"type": "string", "description": "Full file content to write"}
					},
					"required": ["path", "content"]
				}
			}
		},
		{
			"type": "function",
			"function": {
				"name": "edit_file",
				"description": "Make surgical find-and-replace edits to an existing file. Always read the file first.",
				"parameters": {
					"type": "object",
					"properties": {
						"path": {"type": "string", "description": "res:// path to the file"},
						"edits": {
							"type": "array",
							"description": "List of edits, each with old_string and new_string",
							"items": {
								"type": "object",
								"properties": {
									"old_string": {"type": "string", "description": "Exact text to find"},
									"new_string": {"type": "string", "description": "Replacement text"}
								},
								"required": ["old_string", "new_string"]
							}
						}
					},
					"required": ["path", "edits"]
				}
			}
		},
		{
			"type": "function",
			"function": {
				"name": "list_files",
				"description": "List files and folders under a directory, with optional glob filtering",
				"parameters": {
					"type": "object",
					"properties": {
						"path": {"type": "string", "description": "res:// directory path (default: res://)"},
						"pattern": {"type": "string", "description": "Optional glob filter (e.g. *.gd)"}
					},
					"required": ["path"]
				}
			}
		},
		{
			"type": "function",
			"function": {
				"name": "search_files",
				"description": "Search file contents for a query string (grep-like)",
				"parameters": {
					"type": "object",
					"properties": {
						"query": {"type": "string", "description": "Text or regex to search for"},
						"path": {"type": "string", "description": "Optional directory to search in"},
						"glob": {"type": "string", "description": "Optional glob filter (e.g. *.gd)"}
					},
					"required": ["query"]
				}
			}
		},
		{
			"type": "function",
			"function": {
				"name": "get_scene_tree",
				"description": "Return the current scene's node hierarchy",
				"parameters": {
					"type": "object",
					"properties": {},
					"required": []
				}
			}
		},
		{
			"type": "function",
			"function": {
				"name": "run_scene",
				"description": "Run the project/scene and capture console output for testing",
				"parameters": {
					"type": "object",
					"properties": {
						"scene_path": {"type": "string", "description": "Optional scene path to run"},
						"duration_ms": {"type": "integer", "description": "How long to run in ms (200-15000, default 2000)"}
					},
					"required": []
				}
			}
		},
		{
			"type": "function",
			"function": {
				"name": "editor_eval",
				"description": "Execute GDScript code in the editor context for operations that can't be done via file editing",
				"parameters": {
					"type": "object",
					"properties": {
						"code": {"type": "string", "description": "GDScript code to execute in the editor"}
					},
					"required": ["code"]
				}
			}
		},
		{
			"type": "function",
			"function": {
				"name": "get_screenshot",
				"description": "Capture a screenshot of the editor or running game viewport",
				"parameters": {
					"type": "object",
					"properties": {
						"target": {"type": "string", "description": "\"editor\" or \"game\" (default: editor)"}
					},
					"required": []
				}
			}
		},
		# ── Conductor workflow tools ──
		{
			"type": "function",
			"function": {
				"name": "create_plan_file",
				"description": "Create an implementation plan file (res://.dreamairi/implementation_plan.md). You MUST call this during the PLAN phase in PLANNING mode.",
				"parameters": {
					"type": "object",
					"properties": {
						"content": {"type": "string", "description": "Full markdown content of the implementation plan"}
					},
					"required": ["content"]
				}
			}
		},
		{
			"type": "function",
			"function": {
				"name": "create_task_file",
				"description": "Create a task checklist file (res://.dreamairi/tasks.md). Use markdown checkboxes: - [ ] pending, - [/] in-progress, - [x] done.",
				"parameters": {
					"type": "object",
					"properties": {
						"content": {"type": "string", "description": "Full markdown content of the task checklist"}
					},
					"required": ["content"]
				}
			}
		},
		{
			"type": "function",
			"function": {
				"name": "update_task_status",
				"description": "Update the status of a task in the tasks.md file.",
				"parameters": {
					"type": "object",
					"properties": {
						"task_text": {"type": "string", "description": "The text of the task line to update (without checkbox prefix)"},
						"new_status": {"type": "string", "description": "New status: done, in_progress, or pending"}
					},
					"required": ["task_text", "new_status"]
				}
			}
		},
		{
			"type": "function",
			"function": {
				"name": "read_plan_file",
				"description": "Read the current implementation plan file (res://.dreamairi/implementation_plan.md).",
				"parameters": {
					"type": "object",
					"properties": {},
					"required": []
				}
			}
		},
		{
			"type": "function",
			"function": {
				"name": "create_walkthrough_file",
				"description": "Create a walkthrough file (res://.dreamairi/walkthrough.md) summarizing all changes made. Call this in the COMPLETE phase.",
				"parameters": {
					"type": "object",
					"properties": {
						"content": {"type": "string", "description": "Full markdown content of the walkthrough"}
					},
					"required": ["content"]
				}
			}
		},
	]

func execute_tool_calls(tool_calls: Array) -> Array:
	var out: Array = []
	for tc_any in tool_calls:
		if typeof(tc_any) != TYPE_DICTIONARY:
			continue
		var tc := tc_any as Dictionary
		var call_id := String(tc.get("id", "")).strip_edges()
		var name := String(tc.get("name", "")).strip_edges()
		var args: Dictionary = {}
		if tc.has("arguments") and typeof(tc["arguments"]) == TYPE_DICTIONARY:
			args = (tc["arguments"] as Dictionary).duplicate(true)

		var res_any: Variant = await _execute_one(name, args)
		var res: Dictionary = {}
		if typeof(res_any) == TYPE_DICTIONARY:
			res = res_any as Dictionary
		else:
			res = _error_result("tool returned non-dictionary result")

		out.append({
			"tool_call_id": call_id,
			"name": name,
			"result": res.get("result", {}),
			"is_error": bool(res.get("is_error", false)),
		})
	return out

func _execute_one(name: String, args: Dictionary) -> Variant:
	match name:
		"list_files":
			return _tool_list_files(args)
		"read_file":
			return _tool_read_file(args)
		"write_file":
			return _tool_write_file(args)
		"edit_file":
			return _tool_edit_file(args)
		"search_files":
			return _tool_search_files(args)
		"get_scene_tree":
			return _tool_get_scene_tree(args)
		"run_project", "run_scene":
			return await _tool_run_project(args)
		"execute_godot_commands":
			return await _tool_execute_godot_commands(args)
		"editor_eval":
			return _tool_editor_eval(args)
		"get_screenshot":
			return _tool_get_screenshot(args)
		# ── Conductor workflow tools ──
		"create_plan_file":
			return _tool_create_plan_file(args)
		"create_task_file":
			return _tool_create_task_file(args)
		"update_task_status":
			return _tool_update_task_status(args)
		"read_plan_file":
			return _tool_read_plan_file(args)
		"create_walkthrough_file":
			return _tool_create_walkthrough_file(args)
		_:
			return _error_result("unknown tool: %s" % name)

func _tool_list_files(args: Dictionary) -> Dictionary:
	var base := _normalize_res_path(String(args.get("path", "res://")))
	if base == "":
		return _error_result("invalid path")

	var dir := DirAccess.open(base)
	if dir == null:
		return _error_result("path not found or not a directory", {"path": base})

	var entries: Array = []
	_list_recursive(base, entries)
	return _ok_result({
		"path": base,
		"entries": entries,
		"truncated": entries.size() >= MAX_LIST_ENTRIES,
	})

func _tool_read_file(args: Dictionary) -> Dictionary:
	var path := _normalize_res_path(String(args.get("path", "")))
	if path == "":
		return _error_result("invalid path")
	if not _is_allowed_read_ext(path):
		return _error_result("read_file only supports .gd and .tscn")
	if not FileAccess.file_exists(path):
		return _error_result("file not found", {"path": path})

	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return _error_result("failed to open file", {"path": path})
	var size := int(f.get_length())
	if size > MAX_FILE_BYTES:
		f.close()
		return _error_result("file too large", {"path": path, "size_bytes": size, "limit_bytes": MAX_FILE_BYTES})
	var content := f.get_as_text()
	f.close()
	return _ok_result({
		"path": path,
		"size_bytes": size,
		"content": content,
	})

func _tool_write_file(args: Dictionary) -> Dictionary:
	var path := _normalize_res_path(String(args.get("path", "")))
	if path == "":
		return _error_result("invalid path")
	if not _is_allowed_write_ext(path):
		return _error_result("write_file only supports .gd, .tscn, and .cs")

	var mode := String(args.get("mode", "overwrite")).strip_edges().to_lower()
	if mode == "":
		mode = "overwrite"
	var existed_before := FileAccess.file_exists(path)
	var current := _read_text(path)
	var next := current

	if mode == "patch" or (args.has("patches") and typeof(args.get("patches", [])) == TYPE_ARRAY):
		var patches: Array = []
		if args.has("patches") and typeof(args["patches"]) == TYPE_ARRAY:
			patches = args["patches"] as Array
		if patches.is_empty():
			return _error_result("patch mode requires patches array")
		next = _apply_patches(current, patches)
	elif mode == "append":
		var content_append := String(args.get("content", ""))
		if content_append == "":
			return _error_result("append mode requires content")
		if current == "":
			next = content_append
		else:
			next = _trim_trailing_newlines(current) + "\n\n" + _trim_leading_newlines(content_append)
	else:
		var content := String(args.get("content", ""))
		if content == "":
			return _error_result("overwrite mode requires content")
		next = content

	var ensure_err := _ensure_parent_dir(path)
	if ensure_err != "":
		return _error_result(ensure_err, {"path": path})
	var write_ok := false
	if path.ends_with(".gd"):
		write_ok = _write_gdscript_resource(path, next)
	else:
		write_ok = _write_text(path, next)
	if not write_ok:
		return _error_result("failed writing file", {"path": path})
	_push_file_undo(path, existed_before, current)

	_refresh_after_file_change(path)
	var check := _validate_written_file(path, next)
	var payload := {
		"path": path,
		"mode": mode,
		"bytes_written": next.to_utf8_buffer().size(),
		"syntax_ok": bool(check.get("ok", true)),
		"errors": check.get("errors", []),
	}
	if bool(check.get("ok", true)):
		return _ok_result(payload)
	return _error_result("write_file produced validation errors", payload)

func _tool_get_scene_tree(_args: Dictionary) -> Dictionary:
	if _editor_interface == null:
		return _error_result("editor interface unavailable")
	if not _editor_interface.has_method("get_edited_scene_root"):
		return _error_result("editor interface missing scene API")
	var root_any: Variant = _editor_interface.call("get_edited_scene_root")
	if root_any == null or not (root_any is Node):
		return _ok_result({
			"summary": "(no scene open)",
			"lines": ["(no scene open)"],
		})
	var root := root_any as Node

	var lines: Array = []
	_walk_scene(root, lines, 0)
	return _ok_result({
		"summary": "\n".join(lines),
		"lines": lines,
	})

func _tool_run_project(args: Dictionary) -> Variant:
	if _editor_interface == null:
		return _error_result("editor interface unavailable")

	var duration_ms := int(args.get("duration_ms", 2000))
	duration_ms = clamp(duration_ms, 200, 15000)

	var cursor := _snapshot_log_cursor()
	var started := false
	if _editor_interface.has_method("play_current_scene"):
		_editor_interface.call("play_current_scene")
		started = true
	elif _editor_interface.has_method("play_main_scene"):
		_editor_interface.call("play_main_scene")
		started = true

	if not started:
		return _error_result("failed to start project run")

	await get_tree().create_timer(float(duration_ms) / 1000.0).timeout
	if _editor_interface.has_method("stop_playing_scene"):
		_editor_interface.call("stop_playing_scene")
	await get_tree().create_timer(0.2).timeout

	var lines := _read_log_delta(cursor, MAX_LOG_LINES)
	var errors := _filter_error_lines(lines)
	return _ok_result({
		"started": true,
		"duration_ms": duration_ms,
		"console_lines": lines,
		"error_lines": errors,
	})

func _tool_execute_godot_commands(args: Dictionary) -> Variant:
	if not args.has("commands") or typeof(args["commands"]) != TYPE_ARRAY:
		return _error_result("missing 'commands' array")

	# We need access to the `cmds` singleton helper. In this design, `ai_executor.gd` holds it.
	# However, `agent_tools.gd` is a child of `ai_executor.gd`.
	# We can try to access it via parent or assume a sibling path if needed, 
	# but `ai_cmds.gd` is usually passed or available.
	# Actually, `ai_executor` adds `agent_tools` as a child.
	# A cleaner way: `ai_executor` could inject `cmds` into `agent_tools` just like `editor_interface`.
	
	var cmds_node = get_node_or_null("../DreamAiri_Commands") # Assuming standard naming
	if cmds_node == null:
		# Fallback: try to find it by type if name differs, or check if parent has it.
		var p = get_parent()
		if p and p.has_node("DreamAiri_Commands"):
			cmds_node = p.get_node("DreamAiri_Commands")
		# As a last resort, assume it's a sibling in the addon structure, but simpler to rely on injection.
	
	if cmds_node == null and _cmds_ref != null:
		cmds_node = _cmds_ref

	if cmds_node == null or not cmds_node.has_method("apply_commands"):
		return _error_result("internal error: command executor not found")

	var spec := { "commands": args["commands"] }
	# dry_run=false because the tool call IS the execution.
	# apply_commands is async (awaits frame delays after scene-changing cmds)
	var report: Dictionary = await cmds_node.apply_commands(spec, false)
	
	# If validation/execution failed, we report it back to the agent so it can fix it.
	if not bool(report.get("ok", true)):
		return _error_result("command execution failed", report)
		
	return _ok_result(report)

var _cmds_ref: Node = null
func set_cmds_ref(ref: Node) -> void:
	_cmds_ref = ref

func _walk_scene(node: Node, out: Array, depth: int) -> void:
	var indent := "  ".repeat(depth)
	var extra := ""
	var scr := node.get_script()
	if scr != null and scr is Resource:
		var rp := String((scr as Resource).resource_path)
		if rp != "":
			extra = " [script: %s]" % rp
	out.append("%s%s (%s)%s" % [indent, String(node.name), String(node.get_class()), extra])
	for c in node.get_children():
		if c is Node:
			_walk_scene(c, out, depth + 1)

func _normalize_res_path(raw: String) -> String:
	var p := raw.strip_edges()
	if p == "":
		return ""
	p = p.replace("\\", "/")
	if p.begins_with("./"):
		p = p.substr(2)
	if not p.begins_with("res://"):
		if p.begins_with("/"):
			return ""
		p = "res://" + p
	if p.find("..") != -1:
		return ""
	while p.find("//") != -1:
		p = p.replace("//", "/")
	p = p.replace("res:/", "res://")
	return p

func _is_allowed_read_ext(path: String) -> bool:
	return path.ends_with(".gd") or path.ends_with(".tscn") or path.ends_with(".md")

func _is_allowed_write_ext(path: String) -> bool:
	return path.ends_with(".gd") or path.ends_with(".tscn") or path.ends_with(".cs") or path.ends_with(".md")

func _list_recursive(base: String, out: Array) -> void:
	if out.size() >= MAX_LIST_ENTRIES:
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
			out.append({"path": child, "type": "dir"})
			if out.size() >= MAX_LIST_ENTRIES:
				break
			_list_recursive(child, out)
			if out.size() >= MAX_LIST_ENTRIES:
				break
		else:
			var file_size := -1
			var f := FileAccess.open(child, FileAccess.READ)
			if f != null:
				file_size = int(f.get_length())
				f.close()
			out.append({"path": child, "type": "file", "size_bytes": file_size})
			if out.size() >= MAX_LIST_ENTRIES:
				break
	dir.list_dir_end()

func _read_text(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var txt := f.get_as_text()
	f.close()
	return txt

func _write_text(path: String, content: String) -> bool:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(content)
	f.close()
	return true

func _write_gdscript_resource(path: String, content: String) -> bool:
	var script: GDScript = null
	if FileAccess.file_exists(path):
		var loaded := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
		if loaded == null:
			loaded = ResourceLoader.load(path)
		if loaded is GDScript:
			script = loaded as GDScript
	if script == null:
		script = GDScript.new()
		script.resource_path = path
	script.source_code = content
	script.reload()
	var save_err := ResourceSaver.save(script, path)
	if save_err != OK:
		# Fallback to plain text write if resource save fails.
		return _write_text(path, content)
	var current_path := _get_current_open_script_path()
	if current_path == path and _editor_interface != null and _editor_interface.has_method("edit_resource"):
		_editor_interface.call("edit_resource", script)
	return true

func _push_file_undo(path: String, existed_before: bool, before_content: String) -> void:
	_tool_undo_stack.append({
		"kind": "file_write",
		"path": path,
		"existed_before": existed_before,
		"before_content": before_content,
	})
	while _tool_undo_stack.size() > MAX_TOOL_UNDO_ENTRIES:
		_tool_undo_stack.pop_front()

func _undo_file_write(entry: Dictionary) -> bool:
	var path := String(entry.get("path", "")).strip_edges()
	if path == "":
		return false
	var existed_before := bool(entry.get("existed_before", false))
	if existed_before:
		var before_content := String(entry.get("before_content", ""))
		var restore_ok := false
		if path.ends_with(".gd"):
			restore_ok = _write_gdscript_resource(path, before_content)
		else:
			restore_ok = _write_text(path, before_content)
		if not restore_ok:
			return false
	else:
		var abs := ProjectSettings.globalize_path(path)
		if abs == "":
			abs = path
		if FileAccess.file_exists(abs):
			var err := DirAccess.remove_absolute(abs)
			if err != OK:
				return false
	_refresh_after_file_change(path)
	return true

func _trim_leading_newlines(s: String) -> String:
	var idx := 0
	while idx < s.length() and s[idx] == "\n":
		idx += 1
	return s.substr(idx)

func _trim_trailing_newlines(s: String) -> String:
	if s.length() == 0:
		return s
	var idx := s.length() - 1
	while idx >= 0 and s[idx] == "\n":
		idx -= 1
	if idx < 0:
		return ""
	return s.substr(0, idx + 1)

func _ensure_parent_dir(path: String) -> String:
	var global := ProjectSettings.globalize_path(path)
	if global.strip_edges() == "":
		return "failed to resolve global project path"
	var parent := global.get_base_dir()
	if parent.strip_edges() == "":
		return "failed to resolve parent directory"
	var err := DirAccess.make_dir_recursive_absolute(parent)
	if err != OK and err != ERR_ALREADY_EXISTS:
		return "failed creating parent directory (code=%d)" % err
	return ""

func _apply_patches(text: String, patches: Array) -> String:
	var out := text
	for p_any in patches:
		if typeof(p_any) != TYPE_DICTIONARY:
			continue
		var p := p_any as Dictionary
		var kind := String(p.get("kind", "")).strip_edges().to_lower()
		match kind:
			"replace":
				var old := String(p.get("old", ""))
				var new_text := String(p.get("new", ""))
				if old == "":
					continue
				var idx := out.find(old)
				if idx == -1:
					continue
				out = out.substr(0, idx) + new_text + out.substr(idx + old.length())
			"insert_after":
				var anchor_after := String(p.get("anchor", ""))
				var insert_after := String(p.get("text", ""))
				if anchor_after == "":
					continue
				var idx_after := out.find(anchor_after)
				if idx_after == -1:
					continue
				var pos_after := idx_after + anchor_after.length()
				out = out.substr(0, pos_after) + insert_after + out.substr(pos_after)
			"insert_before":
				var anchor_before := String(p.get("anchor", ""))
				var insert_before := String(p.get("text", ""))
				if anchor_before == "":
					continue
				var idx_before := out.find(anchor_before)
				if idx_before == -1:
					continue
				out = out.substr(0, idx_before) + insert_before + out.substr(idx_before)
	return out

func _validate_written_file(path: String, content: String) -> Dictionary:
	if path.ends_with(".gd"):
		var script := GDScript.new()
		script.source_code = content
		var err := int(script.reload())
		if err == OK:
			return {"ok": true, "errors": []}
		return {"ok": false, "errors": ["GDScript parse/reload failed (code=%d) for %s" % [err, path]]}
	if path.ends_with(".tscn"):
		var res := ResourceLoader.load(path)
		if res == null:
			return {"ok": false, "errors": ["failed loading scene resource after write: %s" % path]}
	return {"ok": true, "errors": []}

func _refresh_editor_path(path: String) -> void:
	if _editor_interface == null:
		return
	if _editor_interface.has_method("get_resource_filesystem"):
		var fs: Variant = _editor_interface.call("get_resource_filesystem")
		if fs != null:
			if fs.has_method("update_file"):
				fs.call("update_file", path)
				if fs.has_method("scan"):
					fs.call("scan")

func _refresh_after_file_change(path: String) -> void:
	_refresh_editor_path(path)
	call_deferred("_refresh_after_file_change_deferred", path)

func _refresh_after_file_change_deferred(path: String) -> void:
	if _editor_interface == null:
		return
	var script_editor: Variant = null
	if _editor_interface.has_method("get_script_editor"):
		script_editor = _editor_interface.call("get_script_editor")
		if script_editor != null and script_editor.has_method("reload_scripts"):
			script_editor.call("reload_scripts")

	if not FileAccess.file_exists(path):
		return
	if not (path.ends_with(".gd") or path.ends_with(".cs")):
		return
	if script_editor == null or not script_editor.has_method("get_current_script"):
		return

	var current_path := _get_current_open_script_path()
	if current_path != path:
		return

	var res := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	if res == null:
		res = ResourceLoader.load(path)
	if res != null and _editor_interface.has_method("edit_resource"):
		_editor_interface.call("edit_resource", res)

func _get_current_open_script_path() -> String:
	if _editor_interface == null:
		return ""
	if not _editor_interface.has_method("get_script_editor"):
		return ""
	var se: Variant = _editor_interface.call("get_script_editor")
	if se == null or not se.has_method("get_current_script"):
		return ""
	var current = se.call("get_current_script")
	if current is Resource:
		return String((current as Resource).resource_path).strip_edges()
	return ""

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

func _snapshot_log_cursor() -> Dictionary:
	var path := _resolve_editor_log_path()
	if path == "":
		return {"path": "", "size": -1}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"path": path, "size": -1}
	var size := int(f.get_length())
	f.close()
	return {"path": path, "size": size}

func _read_log_delta(cursor: Dictionary, max_lines: int) -> Array:
	var path := String(cursor.get("path", ""))
	var start_size := int(cursor.get("size", -1))
	if path == "" or start_size < 0:
		return []
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return []
	var file_size := int(f.get_length())
	if start_size > file_size:
		start_size = file_size
	if file_size - start_size > MAX_LOG_SCAN_BYTES:
		start_size = file_size - MAX_LOG_SCAN_BYTES
	f.seek(start_size)
	var chunk := f.get_as_text()
	f.close()
	if chunk.strip_edges() == "":
		return []
	var lines: Array = []
	for line_any in chunk.split("\n"):
		var line := _strip_ansi(String(line_any)).strip_edges()
		if line == "":
			continue
		lines.append(line)
	if max_lines > 0 and lines.size() > max_lines:
		lines = lines.slice(lines.size() - max_lines, lines.size())
	return lines

func _filter_error_lines(lines: Array) -> Array:
	var out: Array = []
	for line_any in lines:
		var line := String(line_any)
		var low := line.to_lower()
		if low.find("error:") != -1 or low.find("parse error:") != -1 or low.find("script error:") != -1:
			out.append(line)
	return out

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

func _ok_result(payload: Dictionary) -> Dictionary:
	return {
		"is_error": false,
		"result": payload,
	}

func _error_result(message: String, payload: Dictionary = {}) -> Dictionary:
	var out := payload.duplicate(true)
	out["error"] = message
	return {
		"is_error": true,
		"result": out,
	}

# ── V2 tool implementations (edit_file, search_files, editor_eval, get_screenshot) ──

func _tool_edit_file(args: Dictionary) -> Dictionary:
	var path := _normalize_res_path(String(args.get("path", "")))
	if path == "":
		return _error_result("invalid path")
	if not FileAccess.file_exists(path):
		return _error_result("file not found", {"path": path})

	var edits_raw: Variant = args.get("edits", [])
	if typeof(edits_raw) != TYPE_ARRAY:
		return _error_result("edits must be an array")
	var edits: Array = edits_raw as Array
	if edits.is_empty():
		return _error_result("edits array is empty")

	var content := _read_text(path)
	var existed_before := true
	var original := content

	var applied := 0
	for edit_any in edits:
		if typeof(edit_any) != TYPE_DICTIONARY:
			continue
		var edit := edit_any as Dictionary
		var old_string := String(edit.get("old_string", ""))
		var new_string := String(edit.get("new_string", ""))
		if old_string == "":
			return _error_result("edit #%d has empty old_string" % (applied + 1))
		if content.find(old_string) == -1:
			return _error_result("old_string not found in %s (edit #%d): \"%s\"" % [path, applied + 1, old_string.left(100)])
		var idx := content.find(old_string)
		content = content.substr(0, idx) + new_string + content.substr(idx + old_string.length())
		applied += 1

	var write_ok := false
	if path.ends_with(".gd"):
		write_ok = _write_gdscript_resource(path, content)
	else:
		write_ok = _write_text(path, content)
	if not write_ok:
		return _error_result("failed writing file", {"path": path})

	_push_file_undo(path, existed_before, original)
	_refresh_after_file_change(path)

	var check := _validate_written_file(path, content)
	var payload := {
		"path": path,
		"edits_applied": applied,
		"bytes_written": content.to_utf8_buffer().size(),
		"syntax_ok": bool(check.get("ok", true)),
		"errors": check.get("errors", []),
	}
	if bool(check.get("ok", true)):
		return _ok_result(payload)
	return _error_result("edit_file produced validation errors", payload)


func _tool_search_files(args: Dictionary) -> Dictionary:
	var query := String(args.get("query", "")).strip_edges()
	if query == "":
		return _error_result("query is required")

	var search_path := _normalize_res_path(String(args.get("path", "res://")))
	if search_path == "":
		search_path = "res://"
	var glob := String(args.get("glob", ""))

	var results: Array = []
	_search_recursive(search_path, query, glob, results, 200)

	if results.is_empty():
		return _ok_result({"matches": [], "query": query, "message": "No matches found"})
	return _ok_result({"matches": results, "query": query, "total": results.size()})


func _search_recursive(path: String, query: String, glob: String, results: Array, max_results: int) -> void:
	if results.size() >= max_results:
		return

	var dir := DirAccess.open(path)
	if dir == null:
		return

	dir.list_dir_begin()
	while true:
		var entry := dir.get_next()
		if entry == "":
			break
		if entry.begins_with("."):
			continue
		if results.size() >= max_results:
			break

		var full_path := path.path_join(entry)
		if dir.current_is_dir():
			_search_recursive(full_path, query, glob, results, max_results)
		else:
			if glob != "" and not entry.matchn(glob):
				continue
			var ext := entry.get_extension().to_lower()
			if ext in ["gd", "tscn", "tres", "cfg", "godot", "import", "md", "txt", "json", "toml", "ini"]:
				_search_in_file(full_path, query, results, max_results)
	dir.list_dir_end()


func _search_in_file(path: String, query: String, results: Array, max_results: int) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return
	var line_num := 0
	while not f.eof_reached() and results.size() < max_results:
		line_num += 1
		var line := f.get_line()
		if line.findn(query) != -1:
			results.append({
				"path": path,
				"line": line_num,
				"text": line.strip_edges().left(200),
			})


func _tool_editor_eval(args: Dictionary) -> Dictionary:
	var code := String(args.get("code", ""))
	if code.strip_edges() == "":
		return _error_result("code is required")

	# Write as a temporary EditorScript and execute it
	var script_dir := "res://.dreamairi"
	var script_path := script_dir + "/_eval_tmp.gd"
	DirAccess.make_dir_recursive_absolute(script_dir)

	var wrapped := "@tool\nextends EditorScript\n\nfunc _run() -> void:\n"
	for line in code.split("\n"):
		wrapped += "\t" + line + "\n"

	var ok := _write_text(script_path, wrapped)
	if not ok:
		return _error_result("cannot create eval script")

	var script := load(script_path)
	if script == null:
		return _error_result("failed to load eval script")

	var instance = script.new()
	if instance == null or not instance.has_method("_run"):
		return _error_result("eval script has no _run method")

	instance._run()
	return _ok_result({"executed": true, "message": "Code executed successfully"})


func _tool_get_screenshot(args: Dictionary) -> Dictionary:
	if _editor_interface == null:
		return _error_result("editor interface unavailable")

	var target := String(args.get("target", "editor")).strip_edges().to_lower()

	var viewport: Variant = null
	if _editor_interface.has_method("get_editor_viewport_3d"):
		viewport = _editor_interface.call("get_editor_viewport_3d")
	if viewport == null and _editor_interface.has_method("get_editor_viewport_2d"):
		viewport = _editor_interface.call("get_editor_viewport_2d")
	if viewport == null:
		return _error_result("no viewport available for screenshot")

	if not viewport.has_method("get_texture"):
		return _error_result("viewport does not support get_texture")

	var texture: Variant = viewport.call("get_texture")
	if texture == null:
		return _error_result("failed to get viewport texture")

	var image: Image = null
	if texture.has_method("get_image"):
		image = texture.call("get_image")
	if image == null:
		return _error_result("failed to capture viewport image")

	var png_data := image.save_png_to_buffer()
	var base64 := Marshalls.raw_to_base64(png_data)
	return _ok_result({
		"target": target,
		"format": "png",
		"encoding": "base64",
		"size_bytes": png_data.size(),
		"data": base64,
	})


# ── Conductor workflow tool implementations ──

func _tool_create_plan_file(args: Dictionary) -> Dictionary:
	var content := String(args.get("content", ""))
	if content.strip_edges() == "":
		return _error_result("content is required")
	_conductor_plan_md = content
	return _ok_result({
		"path": PLAN_MEMORY_PATH,
		"bytes_written": content.to_utf8_buffer().size(),
		"storage": "memory",
	})

func _tool_create_task_file(args: Dictionary) -> Dictionary:
	var content := String(args.get("content", ""))
	if content.strip_edges() == "":
		return _error_result("content is required")
	_conductor_tasks_md = content
	return _ok_result({
		"path": TASK_MEMORY_PATH,
		"bytes_written": content.to_utf8_buffer().size(),
		"storage": "memory",
	})

func _tool_update_task_status(args: Dictionary) -> Dictionary:
	var task_text := String(args.get("task_text", "")).strip_edges()
	var new_status := String(args.get("new_status", "")).strip_edges().to_lower()
	if task_text == "":
		return _error_result("task_text is required")
	if new_status == "":
		return _error_result("new_status is required")

	var checkbox := "[ ]"
	match new_status:
		"done":
			checkbox = "[x]"
		"in_progress":
			checkbox = "[/]"
		"pending":
			checkbox = "[ ]"
		_:
			return _error_result("invalid new_status: %s (use done, in_progress, or pending)" % new_status)

	var content := _conductor_tasks_md
	if content == "":
		return _error_result("task file not found or empty", {"path": TASK_MEMORY_PATH})

	# Find the task line by matching the text (ignoring checkbox prefix)
	var lines := content.split("\n")
	var found := false
	var updated_lines: Array = []
	for line in lines:
		var stripped := String(line).strip_edges()
		# Match lines like "- [ ] task text", "- [x] task text", "- [/] task text"
		if not found and stripped.begins_with("- [") and stripped.length() > 5:
			var after_checkbox := stripped.substr(6).strip_edges()
			if after_checkbox == task_text or stripped.find(task_text) != -1:
				# Determine indentation
				var indent := ""
				for ch_idx in range(String(line).length()):
					var ch := String(line)[ch_idx]
					if ch == " " or ch == "\t":
						indent += ch
					else:
						break
				updated_lines.append("%s- %s %s" % [indent, checkbox, task_text])
				found = true
				continue
		updated_lines.append(line)

	if not found:
		return _error_result("task not found in tasks.md", {"task_text": task_text, "path": TASK_MEMORY_PATH})

	var new_content := "\n".join(updated_lines)
	_conductor_tasks_md = new_content
	return _ok_result({
		"path": TASK_MEMORY_PATH,
		"task_text": task_text,
		"new_status": new_status,
		"storage": "memory",
	})

func _tool_read_plan_file(_args: Dictionary) -> Dictionary:
	var content := _conductor_plan_md
	if content == "":
		return _error_result("plan file not found or empty", {"path": PLAN_MEMORY_PATH})
	return _ok_result({
		"path": PLAN_MEMORY_PATH,
		"size_bytes": content.to_utf8_buffer().size(),
		"content": content,
		"storage": "memory",
	})

func _tool_create_walkthrough_file(args: Dictionary) -> Dictionary:
	var content := String(args.get("content", ""))
	if content.strip_edges() == "":
		return _error_result("content is required")
	_conductor_walkthrough_md = content
	return _ok_result({
		"path": WALKTHROUGH_MEMORY_PATH,
		"bytes_written": content.to_utf8_buffer().size(),
		"storage": "memory",
	})
