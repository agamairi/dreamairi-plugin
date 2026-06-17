@tool
extends Node

var editor_interface
var utils := preload("res://addons/DreamAiri/core/cmd_components/cmd_utils.gd").new()

func _ready() -> void:
	if is_instance_valid(utils):
		add_child(utils)

func set_editor_interface(eif) -> void:
	editor_interface = eif
	if is_instance_valid(utils) and utils.has_method("set_editor_interface"):
		utils.call("set_editor_interface", eif)

# =============================================================================
# FS / editor helpers
# =============================================================================

func _read_text_file(path: String) -> String:
	if path == "" or not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var t: String = f.get_as_text()
	f.close()
	return t

func _write_text_file(path: String, content: String) -> void:
	utils.ensure_dir_for(path)
	utils.write_text_file(path, content)

func _get_root() -> Node:
	if editor_interface == null:
		return null
	if not editor_interface.has_method("get_edited_scene_root"):
		return null
	return editor_interface.call("get_edited_scene_root")

func _find_node_by_name(root: Node, name: String) -> Node:
	if root == null:
		return null
	var n := String(name).strip_edges()
	if n == "" or n == root.name:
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

func _find_node_by_target(root: Node, target: String) -> Node:
	if root == null:
		return null
	var t := String(target).strip_edges()
	if t == "":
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

func _current_open_script() -> Script:
	if editor_interface == null:
		return null
	if not editor_interface.has_method("get_script_editor"):
		return null
	var se = editor_interface.call("get_script_editor")
	if se == null or not se.has_method("get_current_script"):
		return null
	return se.call("get_current_script")

func _edit_in_editor(res: Resource) -> void:
	if editor_interface == null or res == null:
		return
	if editor_interface.has_method("edit_resource"):
		editor_interface.call("edit_resource", res)

# Small helpers for newline cleanup

func _strip_leading_newlines(s: String) -> String:
	var ln := s.length()
	var idx := 0
	while idx < ln and s[idx] == "\n":
		idx += 1
	return s.substr(idx)

func _strip_trailing_newlines(s: String) -> String:
	var ln := s.length()
	if ln == 0:
		return s
	var idx := ln - 1
	while idx >= 0 and s[idx] == "\n":
		idx -= 1
	if idx < 0:
		return ""
	return s.substr(0, idx + 1)

func _normalize_gdscript_compat(source: String) -> String:
	var out := source
	# Model outputs sometimes use an invalid enum value. Normalize to a safe mode.
	out = out.replace("Node.ProcessMode.PROCESS_MODE_PHYSICS", "Node.PROCESS_MODE_INHERIT")
	out = out.replace("Node.ProcessMode.PHYSICS", "Node.PROCESS_MODE_INHERIT")
	out = out.replace("Node.PROCESS_MODE_PHYSICS", "Node.PROCESS_MODE_INHERIT")
	return out

# =============================================================================
# ATTACH SCRIPT
# =============================================================================

func _do_attach_script(cmd: Dictionary, is_dry_run: bool, ur: Variant = null) -> void:
	var target := String(cmd.get("target", ""))
	var path := String(cmd.get("path", ""))
	var code := ""
	if cmd.has("code"):
		code = String(cmd["code"])
	elif cmd.has("new_code"):
		code = String(cmd["new_code"])
	code = _normalize_gdscript_compat(code)

	if path == "":
		push_warning("attach_script: missing path")
		return

	var root: Node = _get_root()
	if root == null:
		push_warning("attach_script: no open scene.")
		return

	var node: Node = _find_node_by_target(root, target)
	if node == null:
		push_warning("attach_script: target node not found: %s" % target)
		return

	if is_dry_run:
		print("[DRY] attach_script %s -> %s" % [target, path])
		return

	# If code is provided, write it to file
	if code.strip_edges() != "":
		utils.ensure_dir_for(path)
		if not utils.write_text_file(path, code):
			push_warning("attach_script: failed to write script file: %s" % path)
			return
	elif not FileAccess.file_exists(path):
		# No code AND file doesn't exist — nothing to attach
		push_warning("attach_script: no code provided and file does not exist: %s" % path)
		return

	var scr := ResourceLoader.load(path)
	if scr == null or not (scr is Script):
		push_warning("attach_script: failed to load script resource: %s" % path)
		return

	var before_script := node.get_script()
	node.set_script(scr)

	if ur != null:
		ur.add_do_method(Callable(node, "set_script").bind(scr))
		ur.add_undo_method(Callable(node, "set_script").bind(before_script))

	_edit_in_editor(scr)
	print("[DreamAiri] attach_script: attached %s to %s" % [path, target if target != "" else root.name])

# =============================================================================
# EDIT SCRIPT – Cursor-style modes:
#   - mode="append"        → add snippet at end (always on a fresh blank line)
#   - mode="replace_file"  → overwrite file with new_code
#   - mode="patch"         → apply structured patches (multi-patch + function-level)
# =============================================================================

func _do_edit_script(cmd: Dictionary, is_dry_run: bool, ur: Variant = null) -> void:
	var path := String(cmd.get("path", "")).strip_edges()

	var mode := String(cmd.get("mode", "")).strip_edges()
	var patches: Array = []
	if cmd.has("patches") and typeof(cmd["patches"]) == TYPE_ARRAY:
		patches = cmd["patches"]

	var new_code := ""
	if cmd.has("new_code"):
		new_code = String(cmd["new_code"])
	elif cmd.has("code"):
		new_code = String(cmd["code"])

	# Infer path from current open script if missing
	if path == "":
		var open_scr := _current_open_script()
		if open_scr != null and (open_scr is Resource):
			var rp := String((open_scr as Resource).resource_path)
			path = rp.strip_edges()

	if path == "":
		push_warning("edit_script: no 'path' provided and could not infer from open script.")
		return

	# DRY logging
	if is_dry_run:
		var desc := "edit_script @ %s" % path
		if mode != "":
			desc += " (mode=%s)" % mode
		if patches.size() > 0:
			desc += " with %d patch(es)" % patches.size()
		elif new_code.strip_edges() != "":
			desc += " (new_code length=%d)" % new_code.length()
		print("[DRY] " + desc)
		return

	# Normalize mode: if not given, infer
	if mode == "":
		if patches.size() > 0:
			mode = "patch"
		else:
			mode = "append"  # legacy behaviour

	match mode:
		"replace_file":
			_edit_script_replace_file(path, new_code, ur)
		"append":
			_edit_script_append_snippet(path, new_code, ur)
		"patch":
			_edit_script_apply_patches(path, patches, new_code, ur)
		_:
			# Unknown mode: best-effort fallback
			if patches.size() > 0:
				push_warning("edit_script: unknown mode '%s', falling back to patch mode." % mode)
				_edit_script_apply_patches(path, patches, new_code, ur)
			else:
				push_warning("edit_script: unknown mode '%s', falling back to append mode." % mode)
				_edit_script_append_snippet(path, new_code, ur)

func _do_edit_script_patch(cmd: Dictionary, is_dry_run: bool, ur: Variant = null) -> void:
	var patched := cmd.duplicate(true)
	patched["type"] = "edit_script"
	patched["mode"] = "patch"
	_do_edit_script(patched, is_dry_run, ur)

# -----------------------------------------------------------------------------
# mode = "replace_file"
# -----------------------------------------------------------------------------
func _edit_script_replace_file(path: String, new_code: String, ur: Variant) -> void:
	new_code = new_code if typeof(new_code) == TYPE_STRING else String(new_code)
	new_code = _normalize_gdscript_compat(new_code)
	if new_code.strip_edges() == "":
		push_warning("edit_script (replace_file): empty 'new_code'; refusing to overwrite file.")
		return
	var parsed := validate_gdscript_source(new_code, path)
	if typeof(parsed) == TYPE_DICTIONARY and not bool((parsed as Dictionary).get("ok", false)):
		var repaired := _normalize_synthesized_script(new_code)
		if repaired != new_code:
			var repaired_parse := validate_gdscript_source(repaired, path)
			if typeof(repaired_parse) == TYPE_DICTIONARY and bool((repaired_parse as Dictionary).get("ok", false)):
				new_code = repaired
		parsed = validate_gdscript_source(new_code, path)
		if typeof(parsed) == TYPE_DICTIONARY and not bool((parsed as Dictionary).get("ok", false)):
			push_warning("edit_script (replace_file): refusing to write invalid script for %s" % path)
			return

	var before := _read_text_file(path)

	if ur != null:
		ur.add_do_method(Callable(self, "_write_text_file").bind(path, new_code))
		ur.add_undo_method(Callable(self, "_write_text_file").bind(path, before))

	_write_text_file(path, new_code)

	var res := ResourceLoader.load(path)
	_edit_in_editor(res)

# -----------------------------------------------------------------------------
# mode = "append"  (always on a fresh blank line)
# -----------------------------------------------------------------------------
func _edit_script_append_snippet(path: String, snippet: String, ur: Variant) -> void:
	snippet = snippet if typeof(snippet) == TYPE_STRING else String(snippet)
	snippet = _normalize_gdscript_compat(snippet)
	if snippet.strip_edges() == "":
		push_warning("edit_script (append): empty 'new_code'/'code' — refusing to append.")
		return

	var before := _read_text_file(path)
	var before_clean := _strip_trailing_newlines(before)
	var snippet_clean := _strip_leading_newlines(snippet)

	var combined: String
	if before_clean.strip_edges() == "":
		# File is empty → just write snippet (no leading blank file)
		combined = snippet_clean
	else:
		# Always put a blank line, then the new code
		combined = before_clean + "\n\n" + snippet_clean

	if ur != null:
		ur.add_do_method(Callable(self, "_write_text_file").bind(path, combined))
		ur.add_undo_method(Callable(self, "_write_text_file").bind(path, before))

	_write_text_file(path, combined)

	var res := ResourceLoader.load(path)
	_edit_in_editor(res)

# -----------------------------------------------------------------------------
# mode = "patch"
#   patches: [
#     {"kind":"replace","old":String,"new":String},
#     {"kind":"insert_after","anchor":String,"text":String},
#     {"kind":"insert_before","anchor":String,"text":String},
#     {"kind":"replace_function","name":String,"new_code":String},
#     {"kind":"insert_function_after","anchor_name":String,"new_code":String},
#   ]
# -----------------------------------------------------------------------------
func _edit_script_apply_patches(path: String, patches: Array, fallback_new_code: String, ur: Variant) -> void:
	var before := _read_text_file(path)
	if before == "":
		if String(fallback_new_code).strip_edges() != "":
			push_warning("edit_script (patch): file empty/not found; falling back to replace_file with provided new_code.")
			_edit_script_replace_file(path, fallback_new_code, ur)
			return
		var synthesized := _synthesize_script_from_patches(patches)
		if synthesized.strip_edges() != "":
			push_warning("edit_script (patch): file empty/not found; synthesizing initial script from patch payload.")
			_edit_script_replace_file(path, synthesized, ur)
			return
		push_warning("edit_script (patch): file empty/not found and no fallback new_code; nothing to do.")
		return

	if patches.is_empty():
		push_warning("edit_script (patch): no patches provided; nothing to do.")
		return

	var after := before
	for p in patches:
		if typeof(p) != TYPE_DICTIONARY:
			continue
		after = _apply_single_patch(after, p)

	after = _normalize_gdscript_compat(after)
	var before_parse := validate_gdscript_source(before, path)
	var before_ok := typeof(before_parse) == TYPE_DICTIONARY and bool((before_parse as Dictionary).get("ok", false))

	if after == before:
		if not before_ok:
			var synthesized_fix := _synthesize_script_from_patches(patches)
			if synthesized_fix.strip_edges() != "":
				var synth_parse := validate_gdscript_source(synthesized_fix, path)
				if typeof(synth_parse) == TYPE_DICTIONARY and bool((synth_parse as Dictionary).get("ok", false)):
					push_warning("edit_script (patch): no anchors matched on invalid script; applying synthesized recovery.")
					_edit_script_replace_file(path, synthesized_fix, ur)
					return
		push_warning("edit_script (patch): no changes applied (anchors may not have matched).")
		return

	var after_parse := validate_gdscript_source(after, path)
	var after_ok := typeof(after_parse) == TYPE_DICTIONARY and bool((after_parse as Dictionary).get("ok", false))
	if not after_ok:
		if before_ok:
			push_warning("edit_script (patch): refusing patch result that does not parse.")
			return
		var synthesized_recovery := _synthesize_script_from_patches(patches)
		if synthesized_recovery.strip_edges() != "":
			var recovery_parse := validate_gdscript_source(synthesized_recovery, path)
			if typeof(recovery_parse) == TYPE_DICTIONARY and bool((recovery_parse as Dictionary).get("ok", false)):
				push_warning("edit_script (patch): patch result invalid; applying synthesized recovery.")
				_edit_script_replace_file(path, synthesized_recovery, ur)
				return
		push_warning("edit_script (patch): patch result invalid and no parseable recovery candidate.")
		return

	if ur != null:
		ur.add_do_method(Callable(self, "_write_text_file").bind(path, after))
		ur.add_undo_method(Callable(self, "_write_text_file").bind(path, before))

	_write_text_file(path, after)

	var res := ResourceLoader.load(path)
	_edit_in_editor(res)

func _synthesize_script_from_patches(patches: Array) -> String:
	if patches.is_empty():
		return ""
	var chunks: Array[String] = []
	for p_any in patches:
		if typeof(p_any) != TYPE_DICTIONARY:
			continue
		var p := p_any as Dictionary
		for key in ["new_code", "code", "text", "new"]:
			if not p.has(key):
				continue
			var piece := String(p[key]).strip_edges()
			if piece == "":
				continue
			if not chunks.has(piece):
				chunks.append(piece)
	if chunks.is_empty():
		return ""

	var body := "\n\n".join(chunks)
	body = _normalize_synthesized_script(body)
	if not body.ends_with("\n"):
		body += "\n"
	return body

func _normalize_synthesized_script(body: String) -> String:
	var text := String(body).strip_edges()
	if text == "":
		return ""
	if text.find("extends ") == -1:
		text = "extends Node\n\n" + text
	# If there are no declared functions and we see executable statements,
	# wrap statements into _ready() so we never produce invalid class-body code.
	if not _contains_function_declaration(text):
		text = _wrap_loose_statements_in_ready(text)
	return text

func _contains_function_declaration(text: String) -> bool:
	for line_any in text.split("\n"):
		var line := String(line_any).strip_edges()
		if line.begins_with("func ") or line.begins_with("static func "):
			return true
	return false

func _is_top_level_declaration_line(line: String) -> bool:
	var t := line.strip_edges()
	if t == "":
		return true
	if t.begins_with("#"):
		return true
	if t.begins_with("@"):
		return true
	if t == "tool":
		return true
	if t.begins_with("extends "):
		return true
	if t.begins_with("class_name "):
		return true
	if t.begins_with("signal "):
		return true
	if t.begins_with("const "):
		return true
	if t.begins_with("var "):
		return true
	if t.begins_with("enum "):
		return true
	if t.begins_with("class "):
		return true
	return false

func _wrap_loose_statements_in_ready(text: String) -> String:
	var header: Array[String] = []
	var statements: Array[String] = []
	for line_any in text.split("\n"):
		var raw := String(line_any)
		var trimmed := raw.strip_edges()
		if _is_top_level_declaration_line(trimmed):
			if trimmed != "":
				header.append(trimmed)
			continue
		statements.append(trimmed)

	if header.is_empty():
		header.append("extends Node")

	var out: Array[String] = []
	out.append_array(header)
	out.append("")
	out.append("func _ready() -> void:")
	if statements.is_empty():
		out.append("\tpass")
	else:
		for stmt in statements:
			out.append("\t" + stmt)
	return "\n".join(out)

# =============================================================================
# Patch application
# =============================================================================

func _apply_single_patch(text: String, patch: Dictionary) -> String:
	var kind := String(patch.get("kind", "")).strip_edges()

	match kind:
		"replace":
			var old_str := String(patch.get("old", ""))
			var new_str := String(patch.get("new", ""))
			if old_str == "":
				push_warning("edit_script patch 'replace' missing 'old'.")
				return text
			var idx := text.find(old_str)
			if idx == -1:
				push_warning("edit_script patch 'replace': could not find 'old' text.")
				return text
			return text.substr(0, idx) + new_str + text.substr(idx + old_str.length())

		"insert_after":
			var anchor_after := String(patch.get("anchor", ""))
			var text_after := String(patch.get("text", ""))
			if anchor_after == "":
				push_warning("edit_script patch 'insert_after' missing 'anchor'.")
				return text
			var idx2 := text.find(anchor_after)
			if idx2 == -1:
				push_warning("edit_script patch 'insert_after': could not find 'anchor' text.")
				return text
			var insert_pos := idx2 + anchor_after.length()
			return text.substr(0, insert_pos) + text_after + text.substr(insert_pos)

		"insert_before":
			var anchor_before := String(patch.get("anchor", ""))
			var text_before := String(patch.get("text", ""))
			if anchor_before == "":
				push_warning("edit_script patch 'insert_before' missing 'anchor'.")
				return text
			var idx3 := text.find(anchor_before)
			if idx3 == -1:
				push_warning("edit_script patch 'insert_before': could not find 'anchor' text.")
				return text
			return text.substr(0, idx3) + text_before + text.substr(idx3)

		"replace_function":
			var func_name := String(patch.get("name", "")).strip_edges()
			var new_code := ""
			if patch.has("new_code"):
				new_code = String(patch["new_code"])
			elif patch.has("code"):
				new_code = String(patch["code"])
			if func_name == "" or new_code.strip_edges() == "":
				push_warning("edit_script patch 'replace_function' missing 'name' or 'new_code'.")
				return text
			return _apply_replace_function(text, func_name, new_code)

		"insert_function_after":
			var anchor_name := String(patch.get("anchor_name", "")).strip_edges()
			var new_func_code := ""
			if patch.has("new_code"):
				new_func_code = String(patch["new_code"])
			elif patch.has("code"):
				new_func_code = String(patch["code"])
			if new_func_code.strip_edges() == "":
				push_warning("edit_script patch 'insert_function_after' missing 'new_code'.")
				return text
			return _apply_insert_function_after(text, anchor_name, new_func_code)

		_:
			push_warning("edit_script: unknown patch kind '%s'." % kind)
			return text

# -----------------------------------------------------------------------------
# Function-level helpers
# -----------------------------------------------------------------------------

func _find_function_block_bounds(lines: Array, func_name: String) -> Dictionary:
	var start := -1
	var indent_len := 0

	for i in range(lines.size()):
		var line: String = lines[i]
		var trimmed_left := line.strip_edges(true, false)
		if trimmed_left.begins_with("func " + func_name + "(") or trimmed_left.begins_with("func " + func_name + " "):
			start = i
			indent_len = line.length() - trimmed_left.length()
			break

	if start == -1:
		return {}

	var end := lines.size() - 1
	for j in range(start + 1, lines.size()):
		var l2: String = lines[j]
		if l2.strip_edges() == "":
			continue
		var trimmed_left2 := l2.strip_edges(true, false)
		var curr_indent := l2.length() - trimmed_left2.length()
		if curr_indent < indent_len:
			end = j - 1
			break

	return {
		"start": start,
		"end": end
	}

func _apply_replace_function(text: String, func_name: String, new_code: String) -> String:
	var lines := text.split("\n")
	var bounds := _find_function_block_bounds(lines, func_name)
	if bounds.is_empty():
		push_warning("edit_script patch 'replace_function': could not find function '%s'." % func_name)
		return text

	var start: int = bounds["start"]
	var end: int = bounds["end"]

	var before_lines: Array = []
	for i in range(start):
		before_lines.append(lines[i])

	var after_lines: Array = []
	for k in range(end + 1, lines.size()):
		after_lines.append(lines[k])

	new_code = _strip_trailing_newlines(_strip_leading_newlines(new_code))
	var new_lines := new_code.split("\n")

	var final_lines: Array = []
	final_lines.append_array(before_lines)
	final_lines.append_array(new_lines)
	final_lines.append_array(after_lines)

	return String("\n").join(final_lines)

func _apply_insert_function_after(text: String, anchor_name: String, new_code: String) -> String:
	var lines := text.split("\n")

	if anchor_name.strip_edges() == "":
		# No anchor specified → just append at end on a fresh blank line
		var before_clean := _strip_trailing_newlines(text)
		var new_clean := _strip_trailing_newlines(_strip_leading_newlines(new_code))
		if before_clean.strip_edges() == "":
			return new_clean
		return before_clean + "\n\n" + new_clean

	var bounds := _find_function_block_bounds(lines, anchor_name)
	if bounds.is_empty():
		push_warning("edit_script patch 'insert_function_after': anchor function '%s' not found; appending at end." % anchor_name)
		var before_clean2 := _strip_trailing_newlines(text)
		var new_clean2 := _strip_trailing_newlines(_strip_leading_newlines(new_code))
		if before_clean2.strip_edges() == "":
			return new_clean2
		return before_clean2 + "\n\n" + new_clean2

	var end: int = bounds["end"]

	var before_lines: Array = []
	for i in range(end + 1):
		before_lines.append(lines[i])

	var after_lines: Array = []
	for k in range(end + 1, lines.size()):
		after_lines.append(lines[k])

	new_code = _strip_trailing_newlines(_strip_leading_newlines(new_code))
	var new_lines := new_code.split("\n")

	var final_lines: Array = []
	final_lines.append_array(before_lines)
	# Ensure a blank line before the inserted function if the previous line is non-empty
	if final_lines.size() > 0 and String(final_lines[final_lines.size() - 1]).strip_edges() != "":
		final_lines.append("") # blank line
	final_lines.append_array(new_lines)
	final_lines.append_array(after_lines)

	return String("\n").join(final_lines)

func validate_gdscript_source(source: String, label: String = "") -> Dictionary:
	if source.find("PROCESS_MODE_PHYSICS") != -1:
		return {
			"ok": false,
			"error_code": -1,
			"message": "Invalid constant 'PROCESS_MODE_PHYSICS' in script%s" % ("" if label.strip_edges() == "" else " " + label),
			"label": label,
		}
	var script := GDScript.new()
	script.source_code = source
	var err := script.reload()
	if err == OK:
		return {"ok": true, "error_code": 0, "message": "", "label": label}
	return {
		"ok": false,
		"error_code": int(err),
		"message": "GDScript parse/reload failed (code=%d)%s" % [int(err), ("" if label.strip_edges() == "" else " for " + label)],
		"label": label,
	}
