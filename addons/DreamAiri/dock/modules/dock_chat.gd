@tool
extends Node

const DREAMAIRI_RESPONSE := preload("res://addons/DreamAiri/core/models/dreamairi_response.gd")
const MARKDOWN_HELPER := preload("res://addons/DreamAiri/dock/modules/dock_markdown.gd")

signal retry_requested(prompt: String)

var _scroll: ScrollContainer
var _list: VBoxContainer

var _default_view_mode: String = "friendly"
var _auto_open_advanced_on_error: bool = true
var _compact_mode: bool = false
var _large_text: bool = false
var _thinking_panel: PanelContainer = null
var _markdown := MARKDOWN_HELPER.new()

func setup(scroll: ScrollContainer, list: VBoxContainer) -> void:
	_scroll = scroll
	_list = list

func set_preferences(prefs: Dictionary) -> void:
	var mode := String(prefs.get("default_view_mode", "friendly")).strip_edges().to_lower()
	if mode != "advanced":
		mode = "friendly"
	_default_view_mode = mode
	_auto_open_advanced_on_error = bool(prefs.get("auto_open_advanced_on_error", true))
	_compact_mode = bool(prefs.get("compact_mode", false))
	_large_text = bool(prefs.get("large_text", false))

func clear() -> void:
	if _list == null:
		return
	for c in _list.get_children():
		c.queue_free()
	_thinking_panel = null

func append_user(prompt: String) -> void:
	_add_simple_message("You", prompt, true)

func append_system(message: String) -> void:
	_add_simple_message("DreamAiri", message, false)

func append_system_with_action(message: String, action_label: String, action_cb: Callable) -> void:
	if _list == null:
		return
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_child(panel)

	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", (3 if _compact_mode else 5))
	panel.add_child(vb)

	var title := Label.new()
	title.text = "DreamAiri"
	if _large_text:
		title.add_theme_font_size_override("font_size", 14)
	vb.add_child(title)

	var lbl := RichTextLabel.new()
	lbl.bbcode_enabled = true
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lbl.fit_content = true
	lbl.scroll_active = false
	lbl.selection_enabled = true
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if _large_text:
		lbl.add_theme_font_size_override("normal_font_size", 15)
	lbl.clear()
	lbl.parse_bbcode(_markdown.to_bbcode(String(message)))
	vb.add_child(lbl)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	vb.add_child(row)

	var btn := Button.new()
	btn.text = action_label
	row.add_child(btn)
	if action_cb.is_valid():
		btn.pressed.connect(action_cb)
	else:
		btn.disabled = true

	_scroll_to_bottom()

func append_ai(commands: Array, raw_text: String) -> void:
	var payload: Dictionary = {}
	var parsed := JSON.parse_string(raw_text)
	if typeof(parsed) == TYPE_DICTIONARY:
		payload = parsed as Dictionary
	if payload.is_empty():
		payload = {
			"message": raw_text,
			"commands": commands,
		}
	var response = DREAMAIRI_RESPONSE.from_payload(payload, raw_text)
	append_response(response, false)

func append_response(response: Variant, is_error: bool = false, source_prompt: String = "") -> void:
	if _list == null:
		return
	if response == null:
		_add_simple_message("DreamAiri", "No response object to render.", false)
		return
	end_thinking()

	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_child(panel)

	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", (4 if _compact_mode else 7))
	panel.add_child(vb)

	var message_text := _safe_message_text(response)
	var trace := _split_agent_trace(message_text)
	var final_message := String(trace.get("main", message_text))
	var thoughts_text := String(trace.get("thoughts", ""))
	if final_message.strip_edges() == "":
		final_message = message_text

	var head := HBoxContainer.new()
	head.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_theme_constant_override("separation", 6)
	vb.add_child(head)

	var title := Label.new()
	title.text = "DreamAiri"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if _large_text:
		title.add_theme_font_size_override("font_size", 14)
	head.add_child(title)

	var copy_btn := Button.new()
	copy_btn.text = "Copy"
	copy_btn.tooltip_text = "Copy assistant message"
	head.add_child(copy_btn)
	copy_btn.pressed.connect(func() -> void:
		DisplayServer.clipboard_set(final_message)
	)

	var retry_btn := Button.new()
	retry_btn.text = "Retry"
	retry_btn.tooltip_text = "Retry this prompt"
	retry_btn.visible = source_prompt.strip_edges() != ""
	head.add_child(retry_btn)
	retry_btn.pressed.connect(func() -> void:
		if source_prompt.strip_edges() != "":
			emit_signal("retry_requested", source_prompt)
	)

	var report_btn := Button.new()
	report_btn.text = "Report"
	report_btn.tooltip_text = "Copy request details for bug reports"
	head.add_child(report_btn)
	report_btn.pressed.connect(func() -> void:
		DisplayServer.clipboard_set(_build_issue_report_text(response, source_prompt, message_text))
	)

	var message_label := RichTextLabel.new()
	message_label.bbcode_enabled = true
	message_label.fit_content = true
	message_label.scroll_active = false
	message_label.selection_enabled = true
	message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	message_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if _large_text:
		message_label.add_theme_font_size_override("normal_font_size", 15)
	message_label.clear()
	message_label.parse_bbcode(_markdown.to_bbcode(final_message))
	vb.add_child(message_label)

	var commands := _safe_commands_array(response)
	var summary := _safe_actions_summary(response)
	if not commands.is_empty() and summary.strip_edges() != "":
		var actions_label := Label.new()
		actions_label.text = "Actions: " + summary
		actions_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		actions_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		if _large_text:
			actions_label.add_theme_font_size_override("font_size", 13)
		vb.add_child(actions_label)

	if not commands.is_empty():
		var cmd_title := Label.new()
		cmd_title.text = "Commands"
		cmd_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		vb.add_child(cmd_title)
		_add_command_snippets(vb, commands)

	_add_collapsible_thoughts(vb, thoughts_text)

	_scroll_to_bottom()

func begin_thinking(message: String = "DreamAiri is thinking...") -> void:
	if _list == null:
		return
	if _thinking_panel != null and is_instance_valid(_thinking_panel):
		# Update existing panel — append new step as a new line in the log
		var log_label := _thinking_panel.get_node_or_null("ThinkingVBox/ThinkingLog") as RichTextLabel
		if log_label != null:
			log_label.text += "\n" + message
		# Update the animated status line
		var status_row := _thinking_panel.get_node_or_null("ThinkingVBox/StatusRow/StatusLabel") as Label
		if status_row != null:
			status_row.text = message
		_scroll_to_bottom()
		return

	_thinking_panel = PanelContainer.new()
	_thinking_panel.name = "ThinkingPanel"
	_thinking_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	# Style the panel to stand out
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.15, 0.18, 0.25, 0.9)
	style.border_color = Color(0.4, 0.6, 1.0, 0.6)
	style.set_border_width_all(1)
	style.set_corner_radius_all(6)
	style.set_content_margin_all(12)
	_thinking_panel.add_theme_stylebox_override("panel", style)
	_list.add_child(_thinking_panel)

	var vbox := VBoxContainer.new()
	vbox.name = "ThinkingVBox"
	vbox.add_theme_constant_override("separation", 6)
	_thinking_panel.add_child(vbox)

	# Header label
	var header := Label.new()
	header.text = "DreamAiri is working..."
	header.add_theme_font_size_override("font_size", 24)
	header.add_theme_color_override("font_color", Color(0.6, 0.8, 1.0))
	vbox.add_child(header)

	# Scrollable log of steps
	var log_label := RichTextLabel.new()
	log_label.name = "ThinkingLog"
	log_label.bbcode_enabled = false
	log_label.fit_content = true
	log_label.scroll_active = false
	log_label.selection_enabled = true
	log_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	log_label.add_theme_font_size_override("normal_font_size", 24)
	log_label.add_theme_color_override("default_color", Color(0.7, 0.75, 0.85))
	log_label.text = message
	vbox.add_child(log_label)

	# Animated status row at the bottom
	var status_row := HBoxContainer.new()
	status_row.name = "StatusRow"
	status_row.add_theme_constant_override("separation", 6)
	vbox.add_child(status_row)

	var dot := Label.new()
	dot.name = "PulsingDot"
	dot.text = ">"
	dot.add_theme_color_override("font_color", Color(0.3, 0.9, 0.5))
	dot.add_theme_font_size_override("font_size", 24)
	status_row.add_child(dot)

	var status_lbl := Label.new()
	status_lbl.name = "StatusLabel"
	status_lbl.text = message
	status_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_lbl.add_theme_font_size_override("font_size", 24)
	status_lbl.add_theme_color_override("font_color", Color(0.5, 0.7, 0.5))
	status_row.add_child(status_lbl)

	_scroll_to_bottom()

func end_thinking() -> void:
	if _thinking_panel != null and is_instance_valid(_thinking_panel):
		_thinking_panel.queue_free()
	_thinking_panel = null

func _add_advanced_section(parent: VBoxContainer, title: String, body_text: String) -> void:
	var section := VBoxContainer.new()
	section.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	section.add_theme_constant_override("separation", 3)
	parent.add_child(section)

	var header := HBoxContainer.new()
	header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_theme_constant_override("separation", 6)
	section.add_child(header)

	var title_label := Label.new()
	title_label.text = title
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title_label)

	var copy_btn := Button.new()
	copy_btn.text = "Copy"
	copy_btn.tooltip_text = "Copy %s to clipboard" % title
	header.add_child(copy_btn)

	var text_box := TextEdit.new()
	text_box.editable = false
	text_box.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	text_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text_box.custom_minimum_size = Vector2(0, (70 if _compact_mode else 96))
	text_box.text = body_text
	if _large_text:
		text_box.add_theme_font_size_override("font_size", 14)
	section.add_child(text_box)

	copy_btn.pressed.connect(func() -> void:
		DisplayServer.clipboard_set(body_text)
	)

func _set_advanced_visible(box: VBoxContainer, btn: Button, visible: bool) -> void:
	box.visible = visible
	btn.text = ("Hide Advanced" if visible else "Show Advanced")

func _safe_message_text(response: Variant) -> String:
	if response != null and response.has_method("get_message_text"):
		return String(response.call("get_message_text"))
	return "No message provided."

func _safe_actions_summary(response: Variant) -> String:
	if response != null and response.has_method("actions_summary"):
		return String(response.call("actions_summary"))
	return ""

func _safe_commands_array(response: Variant) -> Array:
	if response != null and response.has_method("get_commands"):
		var c_any: Variant = response.call("get_commands")
		if typeof(c_any) == TYPE_ARRAY:
			return c_any as Array
	return []

func _add_command_snippets(parent: VBoxContainer, commands: Array) -> void:
	var all_commands_text := JSON.stringify(commands, "\t", false)

	var all_header := HBoxContainer.new()
	all_header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	all_header.add_theme_constant_override("separation", 6)
	parent.add_child(all_header)

	var all_title := Label.new()
	all_title.text = "All commands (JSON array)"
	all_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	all_header.add_child(all_title)

	var copy_all_btn := Button.new()
	copy_all_btn.text = "Copy All"
	all_header.add_child(copy_all_btn)
	copy_all_btn.pressed.connect(func() -> void:
		DisplayServer.clipboard_set(all_commands_text)
	)

	var all_code_box := TextEdit.new()
	all_code_box.editable = false
	all_code_box.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	all_code_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	all_code_box.custom_minimum_size = Vector2(0, 120)
	all_code_box.text = all_commands_text
	if _large_text:
		all_code_box.add_theme_font_size_override("font_size", 14)
	parent.add_child(all_code_box)

	for i in range(commands.size()):
		var cmd_any: Variant = commands[i]
		if typeof(cmd_any) != TYPE_DICTIONARY:
			continue
		var cmd := cmd_any as Dictionary
		var cmd_text := JSON.stringify(cmd, "\t", false)
		var cmd_type := String(cmd.get("type", "command")).strip_edges()
		if cmd_type == "":
			cmd_type = "command"

		var header := HBoxContainer.new()
		header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		header.add_theme_constant_override("separation", 6)
		parent.add_child(header)

		var title := Label.new()
		title.text = "#%d %s" % [i + 1, cmd_type]
		title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		header.add_child(title)

		var copy_btn := Button.new()
		copy_btn.text = "Copy"
		header.add_child(copy_btn)
		copy_btn.pressed.connect(func() -> void:
			DisplayServer.clipboard_set(cmd_text)
		)

		var code_box := TextEdit.new()
		code_box.editable = false
		code_box.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
		code_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		code_box.custom_minimum_size = Vector2(0, 82)
		code_box.text = cmd_text
		if _large_text:
			code_box.add_theme_font_size_override("font_size", 14)
		parent.add_child(code_box)

func _extract_action_chips(response: Variant) -> Array:
	var commands: Array = []
	if response != null and response.has_method("get_commands"):
		var c_any: Variant = response.call("get_commands")
		if typeof(c_any) == TYPE_ARRAY:
			commands = c_any as Array
	if commands.is_empty():
		return []

	var buckets := {
		"inputs": 0,
		"nodes": 0,
		"scripts": 0,
		"saves": 0,
	}
	for cmd_any in commands:
		if typeof(cmd_any) != TYPE_DICTIONARY:
			continue
		var cmd := cmd_any as Dictionary
		var t := String(cmd.get("type", "")).strip_edges().to_lower()
		if t in ["configure_input_action", "ensure_input_action"]:
			buckets["inputs"] = int(buckets["inputs"]) + 1
		elif t in ["add_node", "ensure_node", "ensure_child_node", "create_scene", "instance_scene"]:
			buckets["nodes"] = int(buckets["nodes"]) + 1
		elif t in ["attach_script", "edit_script", "edit_script_patch"]:
			buckets["scripts"] = int(buckets["scripts"]) + 1
		elif t in ["save_scene", "ensure_scene_saved"]:
			buckets["saves"] = int(buckets["saves"]) + 1

	var out: Array = []
	if int(buckets["inputs"]) > 0:
		out.append({"label": "Configured inputs", "count": int(buckets["inputs"])})
	if int(buckets["nodes"]) > 0:
		out.append({"label": "Added nodes", "count": int(buckets["nodes"])})
	if int(buckets["scripts"]) > 0:
		out.append({"label": "Attached scripts", "count": int(buckets["scripts"])})
	if int(buckets["saves"]) > 0:
		out.append({"label": "Saved scene", "count": int(buckets["saves"])})
	return out

func _build_issue_report_text(response: Variant, source_prompt: String, message_text: String) -> String:
	var request_id := ""
	var tier := ""
	var server_time := ""
	if response != null and response.has_method("get_meta_dict"):
		var m_any: Variant = response.call("get_meta_dict")
		if typeof(m_any) == TYPE_DICTIONARY:
			var meta := m_any as Dictionary
			request_id = String(meta.get("request_id", "")).strip_edges()
			tier = String(meta.get("tier", "")).strip_edges()
			server_time = String(meta.get("server_time", "")).strip_edges()
	var lines: Array[String] = []
	lines.append("DreamAiri issue report")
	if request_id != "":
		lines.append("request_id: " + request_id)
	if tier != "":
		lines.append("tier: " + tier)
	if server_time != "":
		lines.append("server_time: " + server_time)
	if source_prompt.strip_edges() != "":
		lines.append("prompt: " + source_prompt.strip_edges())
	lines.append("message: " + message_text.strip_edges())
	return "\n".join(lines)

func _safe_commands_json(response: Variant) -> String:
	if response != null and response.has_method("pretty_commands_json"):
		return String(response.call("pretty_commands_json"))
	return "[]"

func _safe_raw_json(response: Variant) -> String:
	if response != null and response.has_method("pretty_raw_json"):
		return String(response.call("pretty_raw_json"))
	return "{}"

func _safe_meta_text(response: Variant) -> String:
	if response != null and response.has_method("format_meta_block"):
		return String(response.call("format_meta_block"))
	return "No meta information available."

func _add_simple_message(sender_label: String, message: String, is_user: bool) -> void:
	if _list == null:
		return
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_child(panel)

	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", (3 if _compact_mode else 5))
	panel.add_child(vb)

	var title := Label.new()
	title.text = sender_label
	if is_user:
		title.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	if _large_text:
		title.add_theme_font_size_override("font_size", 14)
	vb.add_child(title)

	var lbl := RichTextLabel.new()
	lbl.bbcode_enabled = not is_user
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lbl.fit_content = true
	lbl.scroll_active = false
	lbl.selection_enabled = true
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if _large_text:
		lbl.add_theme_font_size_override("normal_font_size", 15)
	if is_user:
		lbl.text = String(message)
	else:
		lbl.clear()
		lbl.parse_bbcode(_markdown.to_bbcode(String(message)))
	if is_user:
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	vb.add_child(lbl)

	_scroll_to_bottom()

func _add_collapsible_thoughts(parent: VBoxContainer, thoughts_text: String) -> void:
	if parent == null:
		return
	var content := thoughts_text.strip_edges()
	if content == "":
		return

	var preview_line_limit := 5
	var lines := content.split("\n")
	var preview_count := mini(lines.size(), preview_line_limit)
	var preview_lines := PackedStringArray()
	for i in range(preview_count):
		preview_lines.append(String(lines[i]))
	var preview_text := "\n".join(preview_lines)
	var has_more := lines.size() > preview_line_limit
	if has_more:
		preview_text += "\n..."

	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 8)
	parent.add_child(row)

	var lbl := Label.new()
	lbl.text = "Thoughts"
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(lbl)

	var preview_box := TextEdit.new()
	preview_box.editable = false
	preview_box.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	preview_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	preview_box.custom_minimum_size = Vector2(0, 110)
	preview_box.text = preview_text
	preview_box.caret_blink = false
	parent.add_child(preview_box)

	if not has_more:
		return

	var toggle := Button.new()
	toggle.text = "Expand"
	row.add_child(toggle)

	var full_box := TextEdit.new()
	full_box.editable = false
	full_box.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	full_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	full_box.custom_minimum_size = Vector2(0, 120)
	full_box.text = content
	full_box.caret_blink = false
	full_box.visible = false
	parent.add_child(full_box)

	toggle.pressed.connect(func() -> void:
		var expanded := not full_box.visible
		full_box.visible = expanded
		preview_box.visible = not expanded
		toggle.text = ("Collapse" if expanded else "Expand")
	)

func _split_agent_trace(message_text: String) -> Dictionary:
	var text := String(message_text)
	var lower := text.to_lower()
	var marker := "assistantfinal"
	var idx := lower.rfind(marker)
	if idx == -1:
		return {"main": text, "thoughts": ""}
	var main_start := idx + marker.length()
	var main_text := text.substr(main_start).strip_edges()
	var thoughts_text := text.substr(0, idx).strip_edges()
	return {"main": main_text, "thoughts": thoughts_text}

func _scroll_to_bottom() -> void:
	if _scroll == null:
		return
	await get_tree().process_frame
	var vsb := _scroll.get_v_scroll_bar()
	if vsb:
		_scroll.scroll_vertical = vsb.max_value
