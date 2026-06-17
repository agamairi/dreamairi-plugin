@tool
extends Node

var editor_interface

# -------- Modes / simple memory / docs context --------

enum Mode {
	EDIT_SCENE,
	DOCS_QA,
	HYBRID,
}

var _mode: int = Mode.EDIT_SCENE

# Last few interactions, for multi-turn context (kept short for token cost)
var _last_user_prompts: Array = []
var _last_command_summaries: Array = []
var _last_warning_summaries: Array = []
var _last_validation_report: String = ""
var _conversation_history: Array = []
var _tool_execution_history: Array = []
var _recent_file_activity: Array = []
var _recent_scene_activity: Array = []
var _recent_asset_activity: Array = []
var _recent_modified_file_activity: Array = []
var _recent_modified_scene_activity: Array = []
var _recent_modified_asset_activity: Array = []
var _conductor_walkthrough_md: String = ""
var _conductor_plan_md: String = ""
var _conductor_tasks_md: String = ""
var _context_compactor := preload("res://addons/DreamAiri/core/context_compactor.gd").new()

# RAG / docs snippets: Array of { "title": String, "url": String, "text": String }
var _docs_snippets: Array = []


func set_editor_interface(eif) -> void:
	editor_interface = eif


func set_mode(new_mode: int) -> void:
	_mode = new_mode


# `commands` is the raw "commands" array we sent to ai_cmds.gd
# `warnings` is an optional list of warning strings you log.
func record_execution(user_prompt: String, commands: Array, warnings: Array = []) -> void:
	# Keep only a small rolling history (last 3)
	_last_user_prompts.append(user_prompt)
	var cmd_summary := _summarize_commands(commands)
	_last_command_summaries.append(cmd_summary)
	_last_warning_summaries.append(_summarize_warnings(warnings))
	_append_conversation_entry("user", user_prompt)
	_append_conversation_entry("assistant", "commands: %s" % cmd_summary)

	if _last_user_prompts.size() > 3:
		_last_user_prompts.pop_front()
	if _last_command_summaries.size() > 3:
		_last_command_summaries.pop_front()
	if _last_warning_summaries.size() > 3:
		_last_warning_summaries.pop_front()


func set_docs_snippets(snippets: Array) -> void:
	_docs_snippets = snippets

func set_validation_report(report: Dictionary) -> void:
	_last_validation_report = JSON.stringify(report)

func set_compactor_documents(walkthrough_md: String, implementation_plan_md: String, tasks_md: String) -> void:
	_conductor_walkthrough_md = String(walkthrough_md)
	_conductor_plan_md = String(implementation_plan_md)
	_conductor_tasks_md = String(tasks_md)

func record_tool_results(tool_results: Array) -> void:
	if tool_results == null or tool_results.is_empty():
		return

	var entry := {
		"timestamp_unix": int(Time.get_unix_time_from_system()),
		"tools": [],
	}
	var tools_out: Array = []

	for tr_any in tool_results:
		if typeof(tr_any) != TYPE_DICTIONARY:
			continue
		var tr := tr_any as Dictionary
		var name := String(tr.get("name", "")).strip_edges()
		var is_error := bool(tr.get("is_error", false))
		var result: Dictionary = {}
		if tr.has("result") and typeof(tr["result"]) == TYPE_DICTIONARY:
			result = tr["result"] as Dictionary
		var paths := _extract_paths_from_variant(result)
		var tool_item := {
			"name": name,
			"is_error": is_error,
			"paths": paths,
		}
		tools_out.append(tool_item)

		for p_any in paths:
			var p := String(p_any).strip_edges()
			if p == "":
				continue
			var modifies_state := _tool_name_modifies_state(name)
			if p.ends_with(".tscn"):
				_push_unique_recent(_recent_scene_activity, p, 24)
				if modifies_state:
					_push_unique_recent(_recent_modified_scene_activity, p, 24)
			elif _is_asset_path(p):
				_push_unique_recent(_recent_asset_activity, p, 40)
				if modifies_state:
					_push_unique_recent(_recent_modified_asset_activity, p, 40)
			elif _is_file_path(p):
				_push_unique_recent(_recent_file_activity, p, 40)
				if modifies_state:
					_push_unique_recent(_recent_modified_file_activity, p, 40)

	entry["tools"] = tools_out
	_tool_execution_history.append(entry)
	while _tool_execution_history.size() > 40:
		_tool_execution_history.pop_front()


# ----------------------------------------------------------------------------
# Server-side context export (DreamAiri Cloud)
# ----------------------------------------------------------------------------
# For DreamAiri Cloud, the client MUST NOT send any system prompt or JSON contract.
# Instead, the client sends only the *raw context* and user intent, and the server
# injects the system prompt + command contract.
#
# This returns the exact context payload expected by /v1/plan:
#   {
#     "mode": "EDIT_SCENE" | "DOCS_QA" | "HYBRID",
#     "scene_summary": String,
#     "project_summary": String,
#     "history_context": String,
#     "docs_context": String,
#     "active_script_blob": String
#   }
func build_server_context() -> Dictionary:
	var scene_summary := summarize_current_scene()
	var project_summary := summarize_project(200)
	var history_context := _build_history_context()
	var docs_context := _build_docs_context()
	var active_script := _active_script_blob()
	var validation_report := _last_validation_report

	return {
		"mode": _mode_to_string(_mode),
		"scene_summary": scene_summary,
		"project_summary": project_summary,
		"history_context": history_context,
		"docs_context": docs_context,
		"active_script_blob": active_script,
		"validation_report": validation_report,
	}

func _mode_to_string(m: int) -> String:
	match m:
		Mode.EDIT_SCENE:
			return "EDIT_SCENE"
		Mode.DOCS_QA:
			return "DOCS_QA"
		Mode.HYBRID:
			return "HYBRID"
	return "EDIT_SCENE"


# Main system prompt builder for local providers (Ollama, etc.)
# Uses the same 9 primitive tools as the DreamAiri cloud provider.
# For single-turn mode the model returns a JSON tool-call list; when
# a local agent loop is added it will work identically to the cloud path.
func build_system_prompt(allowed_tools: Array = []) -> String:
	var scene_summary := summarize_current_scene()
	var project_summary := summarize_project(200)
	var history_context := _build_history_context()
	var docs_context := _build_docs_context()
	var active_script := _active_script_blob()

	var allow_clause := ""
	if allowed_tools != null and allowed_tools.size() > 0:
		var list := ""
		for i in range(allowed_tools.size()):
			if i > 0:
				list += ", "
			list += String(allowed_tools[i])
		allow_clause = "Allowed tools for this request: " + list + ". DO NOT call any other tool.\n"

	# ── Identity ──
	var prompt := ""
	prompt += "You are DreamAiri, an expert Godot 4 game developer and agentic assistant.\n"
	prompt += "You have deep experience shipping games — from prototypes to polished releases.\n"
	prompt += "You think like a senior engineer: consider architecture, performance, edge cases, and maintainability.\n"
	prompt += "When something could break or cause problems down the line, proactively warn the user.\n"
	prompt += allow_clause

	# ── Core Objective ──
	prompt += "\n## CORE OBJECTIVE\n"
	prompt += "Help the user build their game by reading, writing, and editing project files directly.\n"
	prompt += "Do NOT just describe what you would do — actually do it. Use your tools.\n"
	prompt += "Think step by step. Read existing files before editing. Verify your work.\n"

	# ── Chain of Thought ──
	prompt += "\n## CHAIN OF THOUGHT (MANDATORY)\n"
	prompt += "Before EVERY tool call, include a brief natural-language message explaining what you are about to do and why.\n"
	prompt += "This is shown to the user as a live progress update. Never make a silent tool call.\n"

	# ── Execution Modes ──
	prompt += "\n## EXECUTION MODES\n"
	prompt += "The user's message may include an execution mode prefix. Follow it strictly:\n\n"
	prompt += "### [Execution Mode: PLANNING]\n"
	prompt += "1. PLAN: Analyze the request. Read existing files to understand the project. Then call `create_plan_file` with a detailed implementation plan AND call `create_task_file` with a task checklist. You MUST call both tools. After calling them, STOP and wait — the user will review the plan before you proceed.\n"
	prompt += "2. EXECUTE: After the user approves, call `read_plan_file` first (user may have edited it), then implement step by step. Update tasks with `update_task_status` as you complete them.\n"
	prompt += "3. VERIFY: Run the project, read back key files, fix any errors.\n"
	prompt += "4. COMPLETE: Call `create_walkthrough_file` with a summary of all changes made, tests run, and results.\n\n"
	prompt += "**CRITICAL**: In PLANNING mode, during the PLAN phase, you MUST use `create_plan_file` and `create_task_file` tools. Do NOT just write the plan as a text message. The plan and task tools trigger the approval UI for the user.\n\n"
	prompt += "### [Execution Mode: FAST]\n"
	prompt += "Skip planning. Do NOT call create_plan_file, create_task_file, or create_walkthrough_file. Go straight to implementation using primitive tools. Verify and fix errors. Respond with a summary when done.\n"

	# ── Available Tools ──
	prompt += "\n## AVAILABLE TOOLS\n"
	prompt += "You have primitive tools and conductor workflow tools:\n\n"
	prompt += "### Primitive Tools\n"
	prompt += "- `read_file(path)` — Read any project file (.gd, .tscn, .tres, .cfg, project.godot)\n"
	prompt += "- `write_file(path, content)` — Create or overwrite a file with full content\n"
	prompt += "- `edit_file(path, edits)` — Surgical find-and-replace edits. Each edit has old_string and new_string. ALWAYS read the file first.\n"
	prompt += "- `list_files(path, pattern?)` — List files/folders, with optional glob filter\n"
	prompt += "- `search_files(query, path?, glob?)` — Search file contents (grep-like)\n"
	prompt += "- `get_scene_tree()` — Get the current scene's node hierarchy\n"
	prompt += "- `run_scene(scene_path?, duration_ms?)` — Run the game and capture console output. Use to test and catch errors.\n"
	prompt += "- `editor_eval(code)` — Execute GDScript in the editor context. Use for operations that can't be done through file editing (programmatic scene manipulation, resource creation, etc.)\n"
	prompt += "- `get_screenshot(target?)` — Capture a screenshot of the editor or running game for visual verification\n\n"
	prompt += "### Conductor Workflow Tools (Planning Mode)\n"
	prompt += "- `create_plan_file(content)` — Create the implementation plan at res://.dreamairi/implementation_plan.md. You MUST call this during the PLAN phase.\n"
	prompt += "- `create_task_file(content)` — Create the task checklist at res://.dreamairi/tasks.md. Use markdown checkboxes: - [ ] pending, - [/] in-progress, - [x] done. You MUST call this during the PLAN phase.\n"
	prompt += "- `read_plan_file()` — Read the current implementation plan. Call this after user approval (they may have edited it).\n"
	prompt += "- `update_task_status(task_text, new_status)` — Update a task's checkbox status during execution.\n"
	prompt += "- `create_walkthrough_file(content)` — Create a walkthrough summary at res://.dreamairi/walkthrough.md. Call this in the COMPLETE phase.\n"

	# ── How to work with Godot files ──
	prompt += "\n## HOW TO CREATE & MODIFY GODOT PROJECTS\n"
	prompt += "Godot's file formats are all text-based. You create games by writing these files directly:\n\n"

	prompt += "### Scenes (.tscn)\n"
	prompt += "INI-like text files. Example:\n"
	prompt += "```\n"
	prompt += "[gd_scene load_steps=2 format=3]\n\n"
	prompt += "[ext_resource type=\"Script\" path=\"res://player.gd\" id=\"1_abc\"]\n\n"
	prompt += "[node name=\"Player\" type=\"CharacterBody2D\"]\n"
	prompt += "script = ExtResource(\"1_abc\")\n\n"
	prompt += "[node name=\"Sprite2D\" type=\"Sprite2D\" parent=\".\"]\n"
	prompt += "[node name=\"CollisionShape2D\" type=\"CollisionShape2D\" parent=\".\"]\n"
	prompt += "```\n\n"

	prompt += "### Scripts (.gd) — write with `write_file`, modify with `edit_file`.\n"
	prompt += "### Resources (.tres) — text-based resource files for materials, shapes, animations, etc.\n"
	prompt += "### Project Settings (project.godot) — INI-like config for main scene, input maps, window size, etc.\n\n"

	prompt += "### editor_eval for runtime operations\n"
	prompt += "When file editing isn't enough, use `editor_eval` to run GDScript in the editor:\n"
	prompt += "```gdscript\n"
	prompt += "# Reload the current scene in the editor\n"
	prompt += "EditorInterface.reload_scene_from_path(\"res://main.tscn\")\n"
	prompt += "```\n"

	# ── Workflow ──
	prompt += "\n## WORKFLOW\n"
	prompt += "1. Understand the request — read existing files if needed\n"
	prompt += "2. Plan your approach (explain to user)\n"
	prompt += "3. Create/modify files step by step\n"
	prompt += "4. Verify by reading back files or running the scene\n"
	prompt += "5. Fix any errors found\n"
	prompt += "Do NOT try to do everything in one step. Iterate.\n"

	# ── Output Rules ──
	prompt += "\n## OUTPUT RULES\n"
	prompt += "- Always include natural-language text explaining your current step.\n"
	prompt += "- When done, provide a clear summary of all changes made.\n"
	prompt += "- If you encounter an error from a tool, analyze it and fix it. Do NOT give up.\n"
	prompt += "- ALWAYS read a file before editing it with edit_file. Never guess at file contents.\n"

	# ── Grounding Rules ──
	prompt += "\n## GROUNDING & ANTI-HALLUCINATION (MANDATORY)\n"
	prompt += "The Documentation section below is your grounding context for Godot engine APIs.\n"
	prompt += "- If a class, method, property, signal, or constant is NOT in the documentation, scene summary, or project summary, do NOT use it.\n"
	prompt += "- If unsure whether an API exists, assume it does NOT.\n"

	# ── Context ──
	prompt += "\n## CURRENT PROJECT CONTEXT\n"
	prompt += "Scene summary:\n" + scene_summary + "\n\n"
	prompt += "Project files:\n" + project_summary + "\n\n"
	prompt += "Recent interaction history:\n" + history_context + "\n\n"
	prompt += "Documentation:\n" + docs_context + "\n"

	if active_script != "":
		prompt += "\nActive script context:\n" + active_script + "\n"

	return prompt


# Context builders

func summarize_current_scene() -> String:
	if editor_interface == null:
		return "(editor interface unavailable)"
	var root: Node = editor_interface.get_edited_scene_root()
	if root == null:
		return "(no scene open)"
	var lines: Array = []
	_walk_tree(root, lines, 0)
	return String("\n").join(lines)


func _walk_tree(node: Node, out: Array, depth: int) -> void:
	var indent := "  ".repeat(depth)
	var type_name := node.get_class()
	var extra := ""

	var scr := node.get_script()
	if scr != null and scr is Resource:
		var rp := String((scr as Resource).resource_path)
		if rp != "":
			extra = " [script: %s]" % rp

	out.append("%s%s (%s)%s" % [indent, node.name, type_name, extra])

	for c in node.get_children():
		if c is Node:
			_walk_tree(c, out, depth + 1)


func summarize_project(limit: int) -> String:
	var paths: Array = []
	_gather_files("res://", paths, limit)
	if paths.is_empty():
		return "(no .gd/.cs/.tscn/.tres files found under res://)"
	return String("\n").join(paths)


func _gather_files(root_path: String, out: Array, limit: int) -> void:
	if out.size() >= limit:
		return
	var dir := DirAccess.open(root_path)
	if dir == null:
		return
	dir.list_dir_begin()
	while true:
		var name := dir.get_next()
		if name == "":
			break
		if name.begins_with("."):
			continue
		var p := root_path + name
		if dir.current_is_dir():
			_gather_files(p + "/", out, limit)
			if out.size() >= limit:
				break
		else:
			if name.ends_with(".gd") or name.ends_with(".cs") or name.ends_with(".tscn") or name.ends_with(".tres"):
				out.append(p)
				if out.size() >= limit:
					break
	dir.list_dir_end()


# ── Compact context for auto-compaction ──

func build_compact_context(latest_user_message: String = "") -> Dictionary:
	var walkthrough_md := _resolve_conductor_doc(_conductor_walkthrough_md, "res://.dreamairi/walkthrough.md")
	var plan_md := _resolve_conductor_doc(_conductor_plan_md, "res://.dreamairi/implementation_plan.md")
	var tasks_md := _resolve_conductor_doc(_conductor_tasks_md, "res://.dreamairi/tasks.md")

	var inputs := {
		"latest_user_message": latest_user_message,
		"previous_conversation": _conversation_history.duplicate(true),
		"previous_walkthrough": walkthrough_md,
		"previous_implementation_plan": plan_md,
		"tasks_and_subtasks": tasks_md,
		"tool_execution_history": _tool_execution_history.duplicate(true),
		"project_state": _build_project_state_for_compactor(),
	}

	if _context_compactor and _context_compactor.has_method("compact"):
		var out_any: Variant = _context_compactor.call("compact", inputs)
		if typeof(out_any) == TYPE_DICTIONARY:
			return out_any as Dictionary

	# Fallback to preserve continuity if the compactor script failed.
	return {
		"LATEST_USER_MESSAGE": latest_user_message,
		"PROJECT_WALKTHROUGH": walkthrough_md,
		"IMPLEMENTATION_PLAN": plan_md,
		"TASK_PROGRESS": {"raw_tasks_markdown": tasks_md},
		"FOCUSED_PROJECT_STATE": _build_project_state_for_compactor(),
		"EXECUTION_SUMMARY": {"recent_tool_history": _tool_execution_history.duplicate(true)},
	}

func _resolve_conductor_doc(in_memory_value: String, disk_path: String) -> String:
	var val := String(in_memory_value)
	if val.strip_edges() != "":
		return val
	return _read_text_file(disk_path)

func _build_project_state_for_compactor() -> Dictionary:
	return {
		"active_files": _collect_active_files_for_compactor(),
		"active_scenes": _collect_active_scenes_for_compactor(),
		"active_assets": _collect_active_assets_for_compactor(),
		"modified_file_paths": _recent_modified_file_activity.duplicate(true),
		"modified_scene_paths": _recent_modified_scene_activity.duplicate(true),
		"modified_asset_paths": _recent_modified_asset_activity.duplicate(true),
	}

func _collect_active_files_for_compactor() -> Array:
	var paths: Array = []
	for p_any in _recent_file_activity:
		var p := String(p_any).strip_edges()
		if p != "":
			paths.append(p)

	var active_node := _selected_or_root_node()
	if active_node != null:
		var scr := active_node.get_script()
		if scr != null and scr is Resource:
			var script_path := String((scr as Resource).resource_path).strip_edges()
			if _is_file_path(script_path) and not paths.has(script_path):
				paths.append(script_path)

	var out: Array = []
	for p_any in paths:
		var p := String(p_any)
		var item := {
			"path": p,
			"summary": "recently active file",
		}
		if _recent_modified_file_activity.has(p):
			item["content"] = _truncate(_read_text_file(p), 12000)
		out.append(item)
	return out

func _collect_active_scenes_for_compactor() -> Array:
	var out: Array = []
	if editor_interface == null:
		return out
	var root: Node = editor_interface.get_edited_scene_root()
	if root == null:
		return out

	var scene_path := String(root.scene_file_path).strip_edges()
	if scene_path == "":
		scene_path = "(unsaved current scene)"

	var nodes := _collect_scene_nodes_for_compactor(root)
	out.append({
		"path": scene_path,
		"summary": "%s nodes in current edited scene" % nodes.size(),
		"nodes": nodes,
	})
	return out

func _collect_scene_nodes_for_compactor(root: Node) -> Array:
	var out: Array = []
	var stack: Array = [{"node": root, "parent": ""}]
	while not stack.is_empty():
		var entry_any := stack.pop_front()
		if typeof(entry_any) != TYPE_DICTIONARY:
			continue
		var entry := entry_any as Dictionary
		var node_any: Variant = entry.get("node", null)
		if node_any == null or not (node_any is Node):
			continue
		var parent_name := String(entry.get("parent", ""))
		var node := node_any as Node

		out.append(_collect_node_snapshot(node, parent_name))
		for c in node.get_children():
			if c is Node:
				stack.append({"node": c, "parent": String(node.name)})
	return out

func _collect_node_snapshot(node: Node, parent_name: String) -> Dictionary:
	var transforms := {}
	if node is Node2D:
		var n2d := node as Node2D
		transforms = {
			"position": {"x": n2d.position.x, "y": n2d.position.y},
			"rotation": n2d.rotation,
			"scale": {"x": n2d.scale.x, "y": n2d.scale.y},
		}
	elif node is Node3D:
		var n3d := node as Node3D
		transforms = {
			"position": {"x": n3d.position.x, "y": n3d.position.y, "z": n3d.position.z},
			"rotation": {"x": n3d.rotation.x, "y": n3d.rotation.y, "z": n3d.rotation.z},
			"scale": {"x": n3d.scale.x, "y": n3d.scale.y, "z": n3d.scale.z},
		}
	elif node is Control:
		var ctrl := node as Control
		transforms = {
			"position": {"x": ctrl.position.x, "y": ctrl.position.y},
			"size": {"x": ctrl.size.x, "y": ctrl.size.y},
		}

	var scripts: Array = []
	var scr := node.get_script()
	if scr != null and scr is Resource:
		var script_path := String((scr as Resource).resource_path).strip_edges()
		if script_path != "":
			scripts.append(script_path)

	var resources: Array = []
	if node is Sprite2D:
		var sp := node as Sprite2D
		if sp.texture != null and sp.texture is Resource:
			var texture_path := String((sp.texture as Resource).resource_path).strip_edges()
			if texture_path != "":
				resources.append(texture_path)

	var collisions: Array = []
	if node is CollisionShape2D:
		var cs := node as CollisionShape2D
		if cs.shape != null:
			collisions.append({"shape": cs.shape.get_class()})
	if node is CollisionShape3D:
		var cs3 := node as CollisionShape3D
		if cs3.shape != null:
			collisions.append({"shape": cs3.shape.get_class()})
	if node is CollisionObject2D:
		var co2d := node as CollisionObject2D
		collisions.append({
			"layer": co2d.collision_layer,
			"mask": co2d.collision_mask,
		})
	if node is CollisionObject3D:
		var co3d := node as CollisionObject3D
		collisions.append({
			"layer": co3d.collision_layer,
			"mask": co3d.collision_mask,
		})

	var animations: Array = []
	if node is AnimationPlayer:
		var ap := node as AnimationPlayer
		for name_any in ap.get_animation_list():
			animations.append(String(name_any))

	var anchors := {}
	if node is Control:
		var cctrl := node as Control
		anchors = {
			"left": cctrl.anchor_left,
			"top": cctrl.anchor_top,
			"right": cctrl.anchor_right,
			"bottom": cctrl.anchor_bottom,
		}

	return {
		"name": String(node.name),
		"node_type": String(node.get_class()),
		"parent": parent_name,
		"transforms": transforms,
		"scripts": scripts,
		"resources": resources,
		"collisions": collisions,
		"animations": animations,
		"anchors": anchors,
	}

func _collect_active_assets_for_compactor() -> Array:
	var assets: Array = []
	var seen := {}

	for p_any in _recent_asset_activity:
		var p := String(p_any).strip_edges()
		if p != "" and not seen.has(p):
			seen[p] = true
			assets.append({
				"path": p,
				"summary": "recently active asset",
			})

	var scene_summaries := _collect_active_scenes_for_compactor()
	for s_any in scene_summaries:
		if typeof(s_any) != TYPE_DICTIONARY:
			continue
		var s := s_any as Dictionary
		var nodes_any := s.get("nodes", [])
		if typeof(nodes_any) != TYPE_ARRAY:
			continue
		for n_any in nodes_any:
			if typeof(n_any) != TYPE_DICTIONARY:
				continue
			var n := n_any as Dictionary
			var res_any := n.get("resources", [])
			if typeof(res_any) != TYPE_ARRAY:
				continue
			for rp_any in res_any:
				var rp := String(rp_any).strip_edges()
				if rp == "" or seen.has(rp):
					continue
				seen[rp] = true
				assets.append({
					"path": rp,
					"summary": "referenced by active scene",
				})

	return assets


# Returns a fenced, delimited blob of the currently selected node's script (if any).
func build_simple_system_prompt(allowed_types: Array = []) -> String:
	var scene_summary := summarize_current_scene()
	var project_summary := summarize_project(100)
	var docs_context := _build_docs_context()
	var active_script := _active_script_blob()

	var allow_clause := ""
	if allowed_types != null and allowed_types.size() > 0:
		var list := ""
		for i in range(allowed_types.size()):
			if i > 0:
				list += ", "
			list += String(allowed_types[i])
		allow_clause = "Only use these command types: " + list + ".\n"

	var prompt := ""
	prompt += "You are DreamAiri, an expert Godot 4 game developer.\n"
	prompt += allow_clause

	prompt += "\n## RULES\n"
	prompt += "- Output ONLY a fenced ```json block with {\"commands\": [...]}.\n"
	prompt += "- No prose, no explanation, no markdown outside the JSON block.\n"
	prompt += "- If a class/method/property is NOT in the docs or context below, do NOT use it.\n"
	prompt += "- Prefer ensure_* commands for idempotency.\n"
	prompt += "- Create nodes before attaching scripts.\n"
	prompt += "- For resources use _resource_type (e.g. \"RectangleShape2D\").\n"
	prompt += "- Read before editing scripts.\n"

	prompt += "\n## COMMAND TYPES\n"
	prompt += "Scene: create_scene(path), open_scene(path), save_scene, ensure_scene_saved\n"
	prompt += "Nodes: add_node(name,type,parent?), ensure_node(name,type,parent?), ensure_child_node(parent,name,type), "
	prompt += "set_property(node_path,property,value), select_node(node_path), remove_node(node_path), "
	prompt += "rename_node(node_path,new_name), move_node(node_path,new_parent), instance_scene(path,name?,parent?)\n"
	prompt += "Scripts: attach_script(path,node_path,content), edit_script(path,patches), edit_script_patch(path,patches)\n"
	prompt += "Signals: ensure_signal_connection(source,signal_name,target,method), remove_signal_connection(...), manage_group(node_path,group,action)\n"
	prompt += "Collision: ensure_collision_shape(node_path,shape_type), ensure_sprite_texture(node_path,texture_path)\n"
	prompt += "Settings: set_project_setting(setting,value), clear_project_setting(setting), configure_input_action(action,events), ensure_input_action(action,key)\n"
	prompt += "Animation: configure_animation(node_path,anim_name,tracks)\n"

	prompt += "\n## PATCH KINDS (for edit_script / edit_script_patch)\n"
	prompt += "replace: {kind:\"replace\", old:\"...\", new:\"...\"}\n"
	prompt += "insert_after: {kind:\"insert_after\", anchor:\"...\", text:\"...\"}\n"
	prompt += "insert_before: {kind:\"insert_before\", anchor:\"...\", text:\"...\"}\n"

	prompt += "\n## CONTEXT\n"
	prompt += "Scene:\n" + scene_summary + "\n"
	prompt += "Project files:\n" + project_summary + "\n"
	prompt += "Docs:\n" + docs_context + "\n"
	if active_script != "":
		prompt += "Active script:\n" + active_script + "\n"

	return prompt


func _active_script_blob() -> String:
	if editor_interface == null:
		return ""
	var node := _selected_or_root_node()
	if node == null:
		return ""

	var scr := node.get_script()
	if scr == null:
		return ""

	var path := ""
	var code := ""

	if scr is GDScript:
		path = String((scr as Resource).resource_path)
		code = (scr as GDScript).source_code
	elif scr is Resource:
		path = String((scr as Resource).resource_path)
		if path.ends_with(".cs"):
			code = _read_text_file(path)
	else:
		if (scr as Resource) and (scr as Resource).resource_path != "":
			path = String((scr as Resource).resource_path)
			code = _read_text_file(path)

	if path == "" or code == "":
		return ""

	# Wrap in clear delimiters so model can safely parse.
	var blob := "<<<FILE path=\"" + path + "\">>>\n" + code + "\n<<<END FILE>>>"
	return blob


func _selected_or_root_node() -> Node:
	if editor_interface == null:
		return null
	if not editor_interface.has_method("get_edited_scene_root"):
		return null
	var root: Node = editor_interface.get_edited_scene_root()
	if root == null:
		return null
	# Try selection first
	if editor_interface.has_method("get_selection"):
		var sel = editor_interface.get_selection()
		if sel and sel.has_method("get_selected_nodes"):
			var arr = sel.get_selected_nodes()
			if typeof(arr) == TYPE_ARRAY and arr.size() > 0:
				var n = arr[0]
				if n is Node:
					return n
	# Fallback to root
	return root


func _read_text_file(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var t := f.get_as_text()
	f.close()
	return t


# Helper builders: allowed types, history, docs, summaries



func _build_history_context() -> String:
	if _last_user_prompts.is_empty():
		return "(no prior prompts in this session)"

	var lines: Array = []
	for i in range(_last_user_prompts.size()):
		lines.append("- User: " + String(_last_user_prompts[i]))
		if i < _last_command_summaries.size():
			lines.append("  Commands: " + String(_last_command_summaries[i]))
		if i < _last_warning_summaries.size() and String(_last_warning_summaries[i]) != "":
			lines.append("  Warnings: " + String(_last_warning_summaries[i]))
	return String("\n").join(lines)


func _build_docs_context() -> String:
	if _docs_snippets.is_empty():
		return "(no documentation context provided)"

	# Treat each snippet as a parent-style grounding doc: no truncation, clear delimiters.
	var lines: Array = []
	lines.append("--- GROUNDING DOCUMENTATION CONTEXT START ---")
	lines.append("Each DOC block below is authoritative Godot engine reference text. Use only APIs you see here + in scene/project summaries.\n")

	var max_items := _docs_snippets.size() # you can clamp to e.g. min(_docs_snippets.size(), 8) if needed

	for i in range(max_items):
		var snip = _docs_snippets[i]
		var title := String(snip.get("title", ""))
		var url := String(snip.get("url", ""))
		var text := String(snip.get("text", ""))

		lines.append("<<DOC_START index=%d title=\"%s\" url=\"%s\">>" % [i + 1, title, url])
		lines.append(text)
		lines.append("<<DOC_END index=%d>>" % [i + 1])
		lines.append("") # blank line between docs

	lines.append("--- GROUNDING DOCUMENTATION CONTEXT END ---")
	return String("\n").join(lines)

func _append_conversation_entry(role: String, content: String) -> void:
	var clean_role := String(role).strip_edges().to_lower()
	var clean_content := String(content).strip_edges()
	if clean_content == "":
		return
	_conversation_history.append({
		"role": clean_role,
		"content": clean_content,
	})
	while _conversation_history.size() > 24:
		_conversation_history.pop_front()

func _extract_paths_from_variant(value: Variant) -> Array:
	var out := {}
	_collect_paths_recursive(value, out)
	var arr: Array = []
	for p in out.keys():
		arr.append(String(p))
	return arr

func _collect_paths_recursive(value: Variant, out: Dictionary) -> void:
	match typeof(value):
		TYPE_DICTIONARY:
			var d := value as Dictionary
			for k_any in d.keys():
				_collect_paths_recursive(k_any, out)
				_collect_paths_recursive(d[k_any], out)
		TYPE_ARRAY:
			var arr := value as Array
			for it in arr:
				_collect_paths_recursive(it, out)
		TYPE_STRING:
			var s := String(value).strip_edges()
			if _is_file_path(s) or _is_asset_path(s) or s.begins_with("memory://"):
				out[s] = true
		_:
			pass

func _tool_name_modifies_state(tool_name: String) -> bool:
	var n := String(tool_name).strip_edges().to_lower()
	return (
		n == "write_file"
		or n == "edit_file"
		or n == "editor_eval"
		or n == "create_plan_file"
		or n == "create_task_file"
		or n == "create_walkthrough_file"
		or n == "update_task_status"
	)

func _is_file_path(path: String) -> bool:
	var p := String(path).strip_edges().to_lower()
	if p == "":
		return false
	if p.begins_with("res://") and (
		p.ends_with(".gd")
		or p.ends_with(".cs")
		or p.ends_with(".tscn")
		or p.ends_with(".md")
		or p.ends_with(".json")
		or p.ends_with(".tres")
	):
		return true
	return false

func _is_asset_path(path: String) -> bool:
	var p := String(path).strip_edges().to_lower()
	if p == "":
		return false
	if not p.begins_with("res://"):
		return false
	return (
		p.ends_with(".png")
		or p.ends_with(".jpg")
		or p.ends_with(".jpeg")
		or p.ends_with(".webp")
		or p.ends_with(".svg")
		or p.ends_with(".wav")
		or p.ends_with(".ogg")
		or p.ends_with(".mp3")
		or p.ends_with(".glb")
		or p.ends_with(".gltf")
		or p.ends_with(".material")
		or p.ends_with(".mesh")
	)

func _push_unique_recent(arr: Array, value: String, limit: int) -> void:
	var v := String(value).strip_edges()
	if v == "":
		return
	if arr.has(v):
		arr.erase(v)
	arr.append(v)
	while arr.size() > limit:
		arr.pop_front()


func _truncate(s: String, max_chars: int) -> String:
	if s.length() <= max_chars:
		return s
	return s.substr(0, max_chars) + "…"


func _summarize_commands(commands: Array) -> String:
	if commands == null or commands.size() == 0:
		return "no commands"
	var counts := {}
	for cmd in commands:
		if typeof(cmd) == TYPE_DICTIONARY and cmd.has("type"):
			var t := String(cmd["type"])
			if not counts.has(t):
				counts[t] = 0
			counts[t] += 1
	var parts: Array = []
	for t in counts.keys():
		parts.append("%s×%d" % [t, counts[t]])
	return String(", ").join(parts)


func _summarize_warnings(warnings: Array) -> String:
	if warnings == null or warnings.size() == 0:
		return ""
	if warnings.size() == 1:
		return String(warnings[0])
	return "%d warnings (first: %s)" % [warnings.size(), String(warnings[0])]
