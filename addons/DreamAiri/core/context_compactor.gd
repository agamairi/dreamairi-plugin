@tool
extends RefCounted

const MAX_RECENT_USER_MESSAGES := 8
const MAX_TASK_ITEMS := 120
const MAX_SCENE_NODE_PREVIEW := 40
const MAX_RECENT_TOOL_STEPS := 14
const MAX_DETAIL_CHARS := 12000

func compact(input: Dictionary) -> Dictionary:
	var conversation: Array = []
	if input.has("previous_conversation") and typeof(input["previous_conversation"]) == TYPE_ARRAY:
		conversation = input["previous_conversation"] as Array

	var latest_user_message := String(input.get("latest_user_message", "")).strip_edges()
	if latest_user_message == "":
		latest_user_message = _latest_user_from_conversation(conversation)

	var walkthrough_md := String(input.get("previous_walkthrough", ""))
	var implementation_plan_md := String(input.get("previous_implementation_plan", ""))
	var tasks_md := String(input.get("tasks_and_subtasks", ""))

	var tool_history: Array = []
	if input.has("tool_execution_history") and typeof(input["tool_execution_history"]) == TYPE_ARRAY:
		tool_history = input["tool_execution_history"] as Array

	var project_state := {}
	if input.has("project_state") and typeof(input["project_state"]) == TYPE_DICTIONARY:
		project_state = (input["project_state"] as Dictionary).duplicate(true)

	return {
		"LATEST_USER_MESSAGE": latest_user_message,
		"PROJECT_WALKTHROUGH": walkthrough_md,
		"IMPLEMENTATION_PLAN": implementation_plan_md,
		"TASK_PROGRESS": _build_task_progress(tasks_md),
		"FOCUSED_PROJECT_STATE": _build_focused_project_state(project_state),
		"EXECUTION_SUMMARY": _build_execution_summary(conversation, tool_history),
	}

func example_output_format() -> Dictionary:
	return {
		"LATEST_USER_MESSAGE": "Tune player jump arc and keep checkpoints.",
		"PROJECT_WALKTHROUGH": "Existing walkthrough markdown from previous phase.",
		"IMPLEMENTATION_PLAN": "Existing implementation plan markdown from previous phase.",
		"TASK_PROGRESS": {
			"counts": {"completed": 2, "in_progress": 1, "pending": 3},
			"completed": [{"task": "Create movement script", "depth": 0}],
			"in_progress": [{"task": "Adjust jump timing", "depth": 0}],
			"pending": [{"task": "Verify collisions", "depth": 0}],
		},
		"FOCUSED_PROJECT_STATE": {
			"active_files": {
				"summaries": [{"path": "res://player/player.gd", "summary": "recently active file", "modified": true}],
				"details": [{"path": "res://player/player.gd", "content": "extends CharacterBody2D\\n..."}],
			},
			"active_scenes": {
				"summaries": [{"path": "res://levels/level_01.tscn", "summary": "12 nodes in current edited scene", "node_count": 12, "modified": true, "node_preview": []}],
				"details": [{"path": "res://levels/level_01.tscn", "nodes": []}],
			},
			"active_assets": {
				"summaries": [{"path": "res://art/player.png", "summary": "referenced by active scene", "modified": false}],
				"details": [],
			},
		},
		"EXECUTION_SUMMARY": {
			"recent_user_intents": ["Tune player jump arc", "Fix checkpoint reload"],
			"tool_stats": {"total_calls": 5, "success": 4, "failed": 1, "by_tool": {"write_file": {"success": 2, "failed": 0}}},
			"recent_steps": ["write_file ok (res://player/player.gd)", "run_project error"],
		},
	}

func _latest_user_from_conversation(conversation: Array) -> String:
	for i in range(conversation.size() - 1, -1, -1):
		var msg_any: Variant = conversation[i]
		if typeof(msg_any) != TYPE_DICTIONARY:
			continue
		var msg := msg_any as Dictionary
		var role := String(msg.get("role", "")).strip_edges().to_lower()
		if role != "user":
			continue
		var content := String(msg.get("content", "")).strip_edges()
		if content != "":
			return content
	return ""

func _build_task_progress(tasks_md: String) -> Dictionary:
	var completed: Array = []
	var in_progress: Array = []
	var pending: Array = []

	for line_any in tasks_md.split("\n"):
		var line := String(line_any)
		var trimmed := line.strip_edges()
		if not trimmed.begins_with("- ["):
			continue

		var status := _parse_checkbox_status(trimmed)
		if status == "":
			continue
		var task_text := _extract_task_text(trimmed)
		if task_text == "":
			continue

		var item := {
			"task": task_text,
			"depth": _task_depth(line),
		}

		match status:
			"completed":
				if completed.size() < MAX_TASK_ITEMS:
					completed.append(item)
			"in_progress":
				if in_progress.size() < MAX_TASK_ITEMS:
					in_progress.append(item)
			"pending":
				if pending.size() < MAX_TASK_ITEMS:
					pending.append(item)

	return {
		"counts": {
			"completed": completed.size(),
			"in_progress": in_progress.size(),
			"pending": pending.size(),
		},
		"completed": completed,
		"in_progress": in_progress,
		"pending": pending,
		"raw_tasks_markdown": tasks_md,
	}

func _parse_checkbox_status(trimmed: String) -> String:
	if trimmed.begins_with("- [x]") or trimmed.begins_with("- [X]"):
		return "completed"
	if trimmed.begins_with("- [/]"):
		return "in_progress"
	if trimmed.begins_with("- [ ]"):
		return "pending"
	return ""

func _extract_task_text(trimmed: String) -> String:
	var close_idx := trimmed.find("]")
	if close_idx == -1:
		return ""
	return trimmed.substr(close_idx + 1).strip_edges()

func _task_depth(line: String) -> int:
	var indent := 0
	for i in range(line.length()):
		var ch := line.unicode_at(i)
		if ch == 32:
			indent += 1
		elif ch == 9:
			indent += 2
		else:
			break
	if indent <= 0:
		return 0
	return int(floor(float(indent) / 2.0))

func _build_focused_project_state(project_state: Dictionary) -> Dictionary:
	var active_files := _as_array(project_state.get("active_files", []))
	var active_scenes := _as_array(project_state.get("active_scenes", []))
	var active_assets := _as_array(project_state.get("active_assets", []))

	var modified_files := _array_to_set(_as_array(project_state.get("modified_file_paths", [])))
	var modified_scenes := _array_to_set(_as_array(project_state.get("modified_scene_paths", [])))
	var modified_assets := _array_to_set(_as_array(project_state.get("modified_asset_paths", [])))

	var file_summaries: Array = []
	var file_details: Array = []
	for f_any in active_files:
		if typeof(f_any) != TYPE_DICTIONARY:
			continue
		var f := f_any as Dictionary
		var path := String(f.get("path", "")).strip_edges()
		if path == "":
			continue
		var modified := modified_files.has(path)
		file_summaries.append({
			"path": path,
			"summary": String(f.get("summary", "")),
			"modified": modified,
		})
		if modified:
			file_details.append({
				"path": path,
				"content": _truncate(String(f.get("content", "")), MAX_DETAIL_CHARS),
			})

	var scene_summaries: Array = []
	var scene_details: Array = []
	for s_any in active_scenes:
		if typeof(s_any) != TYPE_DICTIONARY:
			continue
		var s := s_any as Dictionary
		var path := String(s.get("path", "")).strip_edges()
		if path == "":
			continue
		var modified_scene := modified_scenes.has(path)
		var nodes := _scene_nodes_with_required_fields(_as_array(s.get("nodes", [])))
		var preview := nodes
		if preview.size() > MAX_SCENE_NODE_PREVIEW:
			preview = preview.slice(0, MAX_SCENE_NODE_PREVIEW)
		scene_summaries.append({
			"path": path,
			"summary": String(s.get("summary", "")),
			"node_count": nodes.size(),
			"modified": modified_scene,
			"node_preview": preview,
		})
		if modified_scene:
			scene_details.append({
				"path": path,
				"nodes": nodes,
			})

	var asset_summaries: Array = []
	var asset_details: Array = []
	for a_any in active_assets:
		if typeof(a_any) != TYPE_DICTIONARY:
			continue
		var a := a_any as Dictionary
		var path := String(a.get("path", "")).strip_edges()
		if path == "":
			continue
		var modified_asset := modified_assets.has(path)
		asset_summaries.append({
			"path": path,
			"summary": String(a.get("summary", "")),
			"modified": modified_asset,
		})
		if modified_asset:
			asset_details.append({
				"path": path,
				"details": _truncate(String(a.get("details", "")), MAX_DETAIL_CHARS),
			})

	return {
		"active_files": {
			"summaries": file_summaries,
			"details": file_details,
		},
		"active_scenes": {
			"summaries": scene_summaries,
			"details": scene_details,
		},
		"active_assets": {
			"summaries": asset_summaries,
			"details": asset_details,
		},
	}

func _scene_nodes_with_required_fields(nodes: Array) -> Array:
	var out: Array = []
	for n_any in nodes:
		if typeof(n_any) != TYPE_DICTIONARY:
			continue
		var n := n_any as Dictionary
		out.append({
			"name": String(n.get("name", "")),
			"node_type": String(n.get("node_type", "")),
			"parent": String(n.get("parent", "")),
			"transforms": n.get("transforms", {}),
			"scripts": _as_array(n.get("scripts", [])),
			"resources": _as_array(n.get("resources", [])),
			"collisions": _as_array(n.get("collisions", [])),
			"animations": _as_array(n.get("animations", [])),
			"anchors": n.get("anchors", {}),
		})
	return out

func _build_execution_summary(conversation: Array, tool_history: Array) -> Dictionary:
	var recent_user_intents := _dedupe_recent_user_messages(conversation)
	var total_calls := 0
	var success := 0
	var failed := 0
	var by_tool := {}
	var recent_steps: Array = []

	var start := max(tool_history.size() - MAX_RECENT_TOOL_STEPS, 0)
	for i in range(start, tool_history.size()):
		var entry_any: Variant = tool_history[i]
		if typeof(entry_any) != TYPE_DICTIONARY:
			continue
		var entry := entry_any as Dictionary
		var tools := _as_array(entry.get("tools", []))
		for t_any in tools:
			if typeof(t_any) != TYPE_DICTIONARY:
				continue
			var t := t_any as Dictionary
			var name := String(t.get("name", "unknown")).strip_edges()
			if name == "":
				name = "unknown"
			var is_error := bool(t.get("is_error", false))
			var paths := _as_array(t.get("paths", []))
			total_calls += 1
			if is_error:
				failed += 1
			else:
				success += 1

			if not by_tool.has(name):
				by_tool[name] = {"success": 0, "failed": 0}
			var stats := by_tool[name] as Dictionary
			if is_error:
				stats["failed"] = int(stats.get("failed", 0)) + 1
			else:
				stats["success"] = int(stats.get("success", 0)) + 1
			by_tool[name] = stats

			var label := "%s %s" % [name, ("error" if is_error else "ok")]
			if paths.size() > 0:
				label += " (%s)" % _join_strings(paths, ", ")
			recent_steps.append(label)

	return {
		"recent_user_intents": recent_user_intents,
		"tool_stats": {
			"total_calls": total_calls,
			"success": success,
			"failed": failed,
			"by_tool": by_tool,
		},
		"recent_steps": recent_steps,
	}

func _dedupe_recent_user_messages(conversation: Array) -> Array:
	var out: Array = []
	var seen := {}
	for i in range(conversation.size() - 1, -1, -1):
		var msg_any: Variant = conversation[i]
		if typeof(msg_any) != TYPE_DICTIONARY:
			continue
		var msg := msg_any as Dictionary
		if String(msg.get("role", "")).strip_edges().to_lower() != "user":
			continue
		var content := String(msg.get("content", "")).strip_edges()
		if content == "":
			continue
		var key := content.to_lower()
		if seen.has(key):
			continue
		seen[key] = true
		out.append(content)
		if out.size() >= MAX_RECENT_USER_MESSAGES:
			break
	out.reverse()
	return out

func _as_array(v: Variant) -> Array:
	if typeof(v) == TYPE_ARRAY:
		return v as Array
	return []

func _array_to_set(arr: Array) -> Dictionary:
	var out := {}
	for v_any in arr:
		var v := String(v_any).strip_edges()
		if v != "":
			out[v] = true
	return out

func _join_strings(values: Array, sep: String) -> String:
	var parts: Array = []
	for v_any in values:
		parts.append(String(v_any))
	return String(sep).join(parts)

func _truncate(s: String, max_chars: int) -> String:
	if s.length() <= max_chars:
		return s
	return s.substr(0, max_chars) + "…"
