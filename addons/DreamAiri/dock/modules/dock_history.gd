@tool
extends Node

var _history: Array = []   # { "role": "user"|"assistant", "content": String, "commands": Array }
var dialog: AcceptDialog
var label: RichTextLabel

func setup(host: Node) -> void:
	dialog = host.get_node_or_null("HistoryDialog")
	if dialog == null:
		dialog = AcceptDialog.new()
		dialog.name = "HistoryDialog"
		dialog.title = "DreamAiri Chat History"
		dialog.min_size = Vector2i(400, 200)
		host.add_child(dialog)
		var vb := VBoxContainer.new()
		vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
		dialog.add_child(vb)

		label = RichTextLabel.new()
		label.bbcode_enabled = true
		label.selection_enabled = true
		label.scroll_following = false
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.size_flags_vertical = Control.SIZE_EXPAND_FILL
		vb.add_child(label)
	else:
		label = dialog.get_node_or_null("RichTextLabel")
		if label == null:
			# make one if not present
			var vb2 := VBoxContainer.new()
			vb2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			vb2.size_flags_vertical = Control.SIZE_EXPAND_FILL
			dialog.add_child(vb2)
			label = RichTextLabel.new()
			label.bbcode_enabled = true
			label.selection_enabled = true
			label.scroll_following = false
			label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			label.size_flags_vertical = Control.SIZE_EXPAND_FILL
			vb2.add_child(label)

func open() -> void:
	_populate()
	dialog.popup_centered()

func _populate() -> void:
	if label == null: return
	label.clear()
	if _history.is_empty():
		label.append_text("[i]No history yet this session.[/i]\n")
		return
	for entry in _history:
		var role := String(entry.get("role",""))
		var content := String(entry.get("content",""))
		var commands: Array = entry.get("commands", [])
		if role == "user":
			label.append_text("[b]User:[/b] " + content + "\n\n")
		else:
			label.append_text("[b]DreamAiri:[/b]\n")
			if content.strip_edges() != "":
				label.append_text(content + "\n")
			if commands is Array and commands.size() > 0:
				label.append_text("[b]Commands:[/b] " + _summarize_commands(commands) + "\n\n")
			else:
				label.append_text("\n")

func _summarize_commands(commands: Array) -> String:
	if commands.is_empty(): return "none"
	var counts := {}
	for c in commands:
		if typeof(c) != TYPE_DICTIONARY: continue
		var t := String((c as Dictionary).get("type",""))
		counts[t] = int(counts.get(t, 0)) + 1
	var parts: Array = []
	for k in counts.keys():
		parts.append("%s×%d" % [k, counts[k]])
	return ", ".join(parts)

func record_user(prompt: String) -> void:
	_history.append({"role":"user","content":prompt,"commands":[]})
	if _history.size() > 100: _history.pop_front()

func record_ai(raw_text: String, commands: Array) -> void:
	_history.append({"role":"assistant","content":raw_text,"commands":commands})
	if _history.size() > 100: _history.pop_front()

func clear() -> void:
	_history.clear()
