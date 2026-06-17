@tool
extends RefCounted
class_name DreamAiriResponse

var message: String = ""
var commands: Array = []
var meta: Dictionary = {}
var raw_text: String = ""
var raw_json: String = ""
var parse_error: String = ""

static func from_payload(payload: Variant, incoming_raw_text: String) -> DreamAiriResponse:
	var out := DreamAiriResponse.new()
	out.raw_text = String(incoming_raw_text)

	var dict_payload: Dictionary = {}
	if typeof(payload) == TYPE_DICTIONARY:
		dict_payload = (payload as Dictionary).duplicate(true)
	elif out.raw_text.strip_edges().begins_with("{"):
		var parsed := JSON.parse_string(out.raw_text)
		if typeof(parsed) == TYPE_DICTIONARY:
			dict_payload = parsed as Dictionary

	if not dict_payload.is_empty():
		out.raw_json = JSON.stringify(dict_payload, "\t", false)
		out.message = _extract_message(dict_payload)
		if dict_payload.has("commands") and typeof(dict_payload["commands"]) == TYPE_ARRAY:
			out.commands = (dict_payload["commands"] as Array).duplicate(true)
		if dict_payload.has("meta") and typeof(dict_payload["meta"]) == TYPE_DICTIONARY:
			out.meta = (dict_payload["meta"] as Dictionary).duplicate(true)
		if out.message.strip_edges() == "":
			out.message = _extract_error_message(dict_payload)
	else:
		out.raw_json = out.raw_text
		out.message = out.raw_text.strip_edges()

	if out.message.strip_edges() == "":
		out.message = "No response message returned by server."

	return out

func get_message_text() -> String:
	return message

func get_commands() -> Array:
	return commands.duplicate(true)

func get_meta_dict() -> Dictionary:
	return meta.duplicate(true)

func get_tier() -> String:
	return String(meta.get("tier", "")).strip_edges()

func get_usage() -> Dictionary:
	if typeof(meta.get("usage", null)) == TYPE_DICTIONARY:
		return (meta["usage"] as Dictionary).duplicate(true)
	return {}

func get_credits() -> Dictionary:
	if typeof(meta.get("credits", null)) == TYPE_DICTIONARY:
		return (meta["credits"] as Dictionary).duplicate(true)
	return {}

func get_billing() -> Dictionary:
	if typeof(meta.get("billing", null)) == TYPE_DICTIONARY:
		return (meta["billing"] as Dictionary).duplicate(true)
	return {}

func has_commands() -> bool:
	return commands.size() > 0

func actions_summary() -> String:
	if commands.is_empty():
		return "No editor actions were generated."

	var counts := {
		"input": 0,
		"nodes": 0,
		"scripts": 0,
		"signals": 0,
		"scene": 0,
		"props": 0,
		"other": 0,
	}

	for c_any in commands:
		if typeof(c_any) != TYPE_DICTIONARY:
			counts["other"] = int(counts["other"]) + 1
			continue
		var c := c_any as Dictionary
		var t := String(c.get("type", "")).strip_edges().to_lower()
		if t in ["configure_input_action", "ensure_input_action"]:
			counts["input"] = int(counts["input"]) + 1
		elif t in ["add_node", "ensure_node", "ensure_child_node", "create_scene"]:
			counts["nodes"] = int(counts["nodes"]) + 1
		elif t in ["attach_script", "edit_script", "edit_script_patch"]:
			counts["scripts"] = int(counts["scripts"]) + 1
		elif t in ["ensure_signal_connection"]:
			counts["signals"] = int(counts["signals"]) + 1
		elif t in ["save_scene", "ensure_scene_saved", "open_scene"]:
			counts["scene"] = int(counts["scene"]) + 1
		elif t in ["set_property", "set_project_setting", "clear_project_setting"]:
			counts["props"] = int(counts["props"]) + 1
		else:
			counts["other"] = int(counts["other"]) + 1

	var chunks: Array[String] = []
	_append_chunk(chunks, "Configured input", int(counts["input"]))
	_append_chunk(chunks, "Changed nodes", int(counts["nodes"]))
	_append_chunk(chunks, "Updated scripts", int(counts["scripts"]))
	_append_chunk(chunks, "Connected signals", int(counts["signals"]))
	_append_chunk(chunks, "Scene operations", int(counts["scene"]))
	_append_chunk(chunks, "Property updates", int(counts["props"]))
	_append_chunk(chunks, "Other commands", int(counts["other"]))

	if chunks.is_empty():
		return "No editor actions were generated."
	return " | ".join(chunks)

func pretty_commands_json() -> String:
	return JSON.stringify(commands, "\t", false)

func pretty_raw_json() -> String:
	if raw_json.strip_edges() != "":
		return raw_json
	if raw_text.strip_edges() != "":
		return raw_text
	return "{}"

func format_meta_block() -> String:
	if meta.is_empty():
		return "No meta information available."

	var lines: Array[String] = []
	var request_id := String(meta.get("request_id", "")).strip_edges()
	var server_time := String(meta.get("server_time", "")).strip_edges()
	var tier := String(meta.get("tier", "")).strip_edges()
	if request_id != "":
		lines.append("Request ID: %s" % request_id)
	if server_time != "":
		lines.append("Server Time: %s" % server_time)
	if tier != "":
		lines.append("Tier: %s" % tier)

	return "\n".join(lines)

static func _extract_message(d: Dictionary) -> String:
	if d.has("message"):
		var m := d.get("message")
		if typeof(m) == TYPE_STRING:
			return String(m).strip_edges()
		if typeof(m) == TYPE_DICTIONARY:
			var md := m as Dictionary
			if md.has("content"):
				return String(md.get("content", "")).strip_edges()
	return ""

static func _extract_error_message(d: Dictionary) -> String:
	if d.has("detail"):
		return String(d.get("detail", "")).strip_edges()
	if d.has("error"):
		var e := String(d.get("error", "")).strip_edges()
		if d.has("model"):
			e += " (model=%s)" % String(d.get("model", "")).strip_edges()
		if d.has("provider"):
			e += " (provider=%s)" % String(d.get("provider", "")).strip_edges()
		return e
	return ""

func _append_chunk(chunks: Array[String], title: String, count: int) -> void:
	if count <= 0:
		return
	chunks.append("%s: %d" % [title, count])

