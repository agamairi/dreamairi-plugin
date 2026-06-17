@tool
extends Node

signal apply_selected(commands: Array)
signal apply_all_requested()

var review_dialog: ConfirmationDialog
var cmd_tree: Tree
var preview_json: TextEdit
var apply_all_btn: Button

var auto_hide_on_apply := true

func setup(host: Node) -> void:
	review_dialog = host.get_node_or_null("ReviewDialog")
	if review_dialog == null:
		review_dialog = ConfirmationDialog.new()
		review_dialog.name = "ReviewDialog"
		review_dialog.title = "Review AI Changes"
		review_dialog.ok_button_text = "Apply Selected"
		review_dialog.dialog_hide_on_ok = false
		review_dialog.min_size = Vector2i(720, 460)
		host.add_child(review_dialog)

		var split := HSplitContainer.new()
		split.name = "Split"
		split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		split.size_flags_vertical = Control.SIZE_EXPAND_FILL
		review_dialog.add_child(split)

		cmd_tree = Tree.new()
		cmd_tree.name = "CmdTree"
		cmd_tree.columns = 3
		cmd_tree.column_titles_visible = true
		cmd_tree.set_column_title(0, "✓")
		cmd_tree.set_column_title(1, "Action")
		cmd_tree.set_column_title(2, "Target / Notes")
		cmd_tree.set_column_expand(0, false)
		cmd_tree.set_column_custom_minimum_width(0, 34)
		cmd_tree.set_column_expand(1, true)
		cmd_tree.set_column_expand(2, true)
		cmd_tree.hide_root = true
		cmd_tree.select_mode = Tree.SELECT_ROW
		cmd_tree.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cmd_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
		split.add_child(cmd_tree)

		preview_json = TextEdit.new()
		preview_json.name = "Preview"
		preview_json.editable = false
		preview_json.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
		preview_json.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		preview_json.size_flags_vertical = Control.SIZE_EXPAND_FILL
		split.add_child(preview_json)
		split.split_offset = 360

		apply_all_btn = review_dialog.add_button("Apply All", true, "apply_all")
	else:
		var split2 := review_dialog.get_node_or_null("Split")
		if split2:
			cmd_tree = split2.get_node_or_null("CmdTree")
			preview_json = split2.get_node_or_null("Preview")
		apply_all_btn = review_dialog.add_button("Apply All", true, "apply_all")
		review_dialog.dialog_hide_on_ok = false

	# Signals
	if not review_dialog.is_connected("confirmed", Callable(self, "_on_confirmed")):
		review_dialog.confirmed.connect(_on_confirmed)
	if not review_dialog.is_connected("canceled", Callable(self, "_on_canceled")):
		review_dialog.canceled.connect(_on_canceled)
	if not review_dialog.is_connected("custom_action", Callable(self, "_on_custom_action")):
		review_dialog.custom_action.connect(_on_custom_action)
	if cmd_tree and not cmd_tree.is_connected("item_selected", Callable(self, "_on_tree_item_selected")):
		cmd_tree.item_selected.connect(_on_tree_item_selected)
	if cmd_tree and not cmd_tree.is_connected("item_activated", Callable(self, "_on_tree_item_activated")):
		cmd_tree.item_activated.connect(_on_tree_item_activated)

func show_review(spec: Dictionary) -> void:
	if cmd_tree == null or review_dialog == null: return
	_fill_cmd_tree(spec)
	review_dialog.popup_centered()

func close() -> void:
	if review_dialog:
		review_dialog.hide()

func _fill_cmd_tree(spec: Dictionary) -> void:
	cmd_tree.clear()
	var root := cmd_tree.create_item()
	var items := spec.get("commands", [])
	for i in items:
		if typeof(i) != TYPE_DICTIONARY: continue
		var dict: Dictionary = i
		var it := cmd_tree.create_item(root)
		it.set_cell_mode(0, TreeItem.CELL_MODE_CHECK)
		it.set_checked(0, true)

		var kind := String(dict.get("type", dict.get("command","(unknown)")))
		var target := String(dict.get("target",""))
		if target == "" and dict.has("name"):
			target = String(dict.get("name",""))
		var desc := _summarize_cmd(dict)

		it.set_text(1, kind)
		it.set_text(2, (target + " — " + desc) if target != "" else desc)
		it.set_tooltip_text(2, desc)
		it.set_metadata(0, dict)

	# auto-select
	if cmd_tree.get_root() and cmd_tree.get_root().get_first_child():
		cmd_tree.set_selected(cmd_tree.get_root().get_first_child(), 1)
		_update_preview_from_selection()

func _summarize_cmd(d: Dictionary) -> String:
	var t := String(d.get("type",""))
	match t:
		"create_scene":
			return "Create scene @ " + String(d.get("path","")) + " (root=" + String(d.get("root_type","")) + ")"
		"add_node":
			return String(d.get("node_type","")) + " \"" + String(d.get("name","")) + "\" under " + String(d.get("parent",""))
		"ensure_node", "ensure_child_node":
			return "Ensure " + String(d.get("node_type","")) + " \"" + String(d.get("name","")) + "\" under " + String(d.get("parent",""))
		"ensure_collision_shape":
			return "Ensure collision shape on " + String(d.get("target",""))
		"ensure_sprite_texture":
			return "Ensure sprite texture on " + String(d.get("target",""))
		"ensure_signal_connection":
			return "Ensure signal connection " + String(d.get("source","")) + "." + String(d.get("signal","")) + " -> " + String(d.get("target","")) + "." + String(d.get("method",""))
		"set_property":
			return str(d.get("property", "")) + " = " + str(d.get("value", ""))
		"attach_script":
			return "Attach script to " + String(d.get("target","")) + " → " + String(d.get("path",""))
		"edit_script", "edit_script_patch":
			return "Edit script @ " + String(d.get("path",""))
		"open_scene":
			return "Open scene " + String(d.get("path",""))
		"save_scene", "ensure_scene_saved":
			return "Save scene " + String(d.get("path",""))
		"ensure_input_action":
			return "Ensure input action " + String(d.get("action",""))
		"select_node":
			return "Select " + String(d.get("name", d.get("target","")))
		"instance_scene":
			return "Instance " + String(d.get("scene_path","")) + " as \"" + String(d.get("name","")) + "\""
		_:
			return JSON.stringify(d)

func _on_confirmed() -> void:
	var keep: Array = []
	var root := cmd_tree.get_root()
	if root != null:
		var it := root.get_first_child()
		while it:
			if it.is_checked(0):
				var payload := it.get_metadata(0)
				if typeof(payload) == TYPE_DICTIONARY:
					keep.append(payload)
			it = it.get_next()
	emit_signal("apply_selected", keep)
	if auto_hide_on_apply:
		review_dialog.hide()

func _on_canceled() -> void:
	review_dialog.hide()

func _on_custom_action(action: StringName) -> void:
	if String(action) == "apply_all":
		emit_signal("apply_all_requested")
		if auto_hide_on_apply:
			review_dialog.hide()

func _on_tree_item_selected() -> void:
	_update_preview_from_selection()

func _on_tree_item_activated() -> void:
	var it := cmd_tree.get_selected()
	if it:
		it.set_checked(0, not it.is_checked(0))
	_update_preview_from_selection()

func _update_preview_from_selection() -> void:
	if cmd_tree == null or preview_json == null:
		return
	var it := cmd_tree.get_selected()
	if it == null:
		preview_json.text = ""
		return
	var payload := it.get_metadata(0)
	if typeof(payload) == TYPE_DICTIONARY:
		preview_json.text = JSON.stringify(payload, "\t", false)
	else:
		preview_json.text = String(it.get_text(2))
