@tool
extends Node

var editor_interface
var utils := preload("res://addons/DreamAiri/core/cmd_components/cmd_utils.gd").new()

# Nodes created in the current batch but not yet added to the scene tree
var _pending_nodes: Dictionary = {}

func _ready() -> void:
	if is_instance_valid(utils):
		add_child(utils)

func set_editor_interface(eif) -> void:
	editor_interface = eif
	if is_instance_valid(utils) and utils.has_method("set_editor_interface"):
		utils.call("set_editor_interface", eif)

func clear_pending_nodes() -> void:
	_pending_nodes.clear()

func _root() -> Node:
	if editor_interface == null or not editor_interface.has_method("get_edited_scene_root"):
		return null
	return editor_interface.call("get_edited_scene_root")

func _selection() -> Object:
	if editor_interface == null or not editor_interface.has_method("get_selection"):
		return null
	return editor_interface.call("get_selection")

func _find_node_by_name(root: Node, name: String) -> Node:
	if root == null:
		return null

	var n := String(name).strip_edges()
	if n == "":
		return root

	if _pending_nodes.has(n):
		var pending_node: Node = _pending_nodes[n]
		if pending_node != null:
			return pending_node

	if n == root.name:
		return root

	var lower := n.to_lower()
	if lower in ["root", "scene_root", "root_node", "/", "."]:
		return root

	if root.scene_file_path != "":
		var file_name := root.scene_file_path.get_file()
		var base_name := file_name.get_basename()
		if n == file_name or n == base_name:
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

func _find_node_by_target(root: Node, target: String) -> Node:
	if root == null:
		return null
	var t := String(target).strip_edges()
	if t == "":
		return root

	# Absolute scene-tree path (e.g. /root/Game/Player), but clamp to edited scene subtree.
	if t.begins_with("/") and root.get_tree() != null:
		var abs_node := root.get_tree().root.get_node_or_null(NodePath(t))
		if abs_node != null and (abs_node == root or root.is_ancestor_of(abs_node)):
			return abs_node

	# Relative node path from current edited scene root.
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

	# If a path-like target was provided, try the leaf node name as a fallback.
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

func _set_new_node_owner(new_node: Node, parent: Node, scene_root: Node, context: String) -> String:
	if new_node == null or parent == null:
		return "null"
	var owner_node: Node = parent.owner
	if owner_node == null:
		if scene_root != null and (scene_root == parent or scene_root.is_ancestor_of(parent)):
			owner_node = scene_root
		else:
			owner_node = parent
	if owner_node != null and owner_node.is_ancestor_of(new_node):
		new_node.owner = owner_node
		return String(owner_node.name)
	push_warning("%s: could not set owner — selected owner is not ancestor of '%s'" % [context, String(new_node.name)])
	return "null"

func _set_owner_recursive(node: Node, owner_node: Node) -> void:
	if node == null or owner_node == null:
		return
	if node == owner_node:
		return
	if not owner_node.is_ancestor_of(node):
		return
	node.owner = owner_node
	for c in node.get_children():
		if c is Node:
			_set_owner_recursive(c as Node, owner_node)

func _replace_node_with_type(existing: Node, node_type: String, root: Node) -> Node:
	if existing == null:
		return null
	if existing == root:
		return null
	var replacement_any := ClassDB.instantiate(node_type)
	if replacement_any == null or not (replacement_any is Node):
		return null
	var replacement := replacement_any as Node
	replacement.name = String(existing.name)

	if existing is Node2D and replacement is Node2D:
		var src2d := existing as Node2D
		var dst2d := replacement as Node2D
		dst2d.transform = src2d.transform
		dst2d.z_index = src2d.z_index
		dst2d.z_as_relative = src2d.z_as_relative
	elif existing is Control and replacement is Node2D:
		(replacement as Node2D).position = (existing as Control).position
	elif existing is Node2D and replacement is Control:
		(replacement as Control).position = (existing as Node2D).position
	elif existing is Control and replacement is Control:
		var src_ctrl := existing as Control
		var dst_ctrl := replacement as Control
		dst_ctrl.position = src_ctrl.position
		dst_ctrl.size = src_ctrl.size
		dst_ctrl.rotation = src_ctrl.rotation
		dst_ctrl.scale = src_ctrl.scale
		dst_ctrl.pivot_offset = src_ctrl.pivot_offset

	var owner_node: Node = existing.owner
	if owner_node == null:
		if root != null and (root == existing or root.is_ancestor_of(existing)):
			owner_node = root
		else:
			owner_node = existing.get_parent()

	existing.replace_by(replacement, true)
	if owner_node != null:
		_set_owner_recursive(replacement, owner_node)
	existing.queue_free()
	return replacement

func _make_placeholder_texture(cmd: Dictionary) -> Texture2D:
	var width := int(cmd.get("width", 32))
	var height := int(cmd.get("height", 32))
	if width <= 0:
		width = 32
	if height <= 0:
		height = 32
	var color_val := cmd.get("color", Color(1, 1, 1, 1))
	var color := Color(1, 1, 1, 1)
	if typeof(color_val) == TYPE_COLOR:
		color = color_val
	elif typeof(color_val) == TYPE_STRING:
		var s := String(color_val).strip_edges()
		if s.begins_with("#"):
			color = Color(s)
	elif typeof(color_val) == TYPE_DICTIONARY:
		var d := color_val as Dictionary
		color = Color(float(d.get("r", 1.0)), float(d.get("g", 1.0)), float(d.get("b", 1.0)), float(d.get("a", 1.0)))
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(color)
	return ImageTexture.create_from_image(img)

func _shape_properties_from_cmd(cmd: Dictionary) -> Dictionary:
	var props_any := cmd.get("shape_properties", {})
	if typeof(props_any) == TYPE_DICTIONARY:
		return (props_any as Dictionary)
	return {}

func _build_shape2d_from_cmd(cmd: Dictionary) -> Shape2D:
	var shape_type := String(cmd.get("shape_type", "")).strip_edges()
	if shape_type == "":
		shape_type = "RectangleShape2D"
	var shape_any := ClassDB.instantiate(shape_type)
	var shape: Shape2D = null
	if shape_any != null and shape_any is Shape2D:
		shape = shape_any as Shape2D
	else:
		shape = RectangleShape2D.new()
	var props := _shape_properties_from_cmd(cmd)
	if not props.is_empty():
		utils.apply_properties(shape, props)
	return shape

func _build_shape3d_from_cmd(cmd: Dictionary) -> Shape3D:
	var shape_type := String(cmd.get("shape_type", "")).strip_edges()
	if shape_type == "":
		shape_type = "BoxShape3D"
	var shape_any := ClassDB.instantiate(shape_type)
	var shape: Shape3D = null
	if shape_any != null and shape_any is Shape3D:
		shape = shape_any as Shape3D
	else:
		shape = BoxShape3D.new()
	var props := _shape_properties_from_cmd(cmd)
	if not props.is_empty():
		utils.apply_properties(shape, props)
	return shape

func _should_use_3d_collision_shape(cmd: Dictionary, target_node: Node) -> bool:
	var shape_type := String(cmd.get("shape_type", "")).strip_edges()
	if shape_type.ends_with("3D"):
		return true
	if shape_type.ends_with("2D"):
		return false
	if target_node is CollisionObject3D or target_node is CollisionShape3D:
		return true
	if target_node is CollisionObject2D or target_node is CollisionShape2D:
		return false
	return target_node is Node3D

func _ensure_node_common(cmd: Dictionary, is_dry_run: bool, require_parent: bool) -> void:
	var node_type := String(cmd.get("node_type", "")).strip_edges()
	var name := String(cmd.get("name", "")).strip_edges()
	var parent_name := String(cmd.get("parent", "")).strip_edges()
	if node_type == "":
		push_warning("ensure_node: missing 'node_type'")
		return
	if name == "":
		push_warning("ensure_node: missing 'name'")
		return
	if require_parent and parent_name == "":
		push_warning("ensure_child_node: missing 'parent'")
		return

	var root := _root()
	if root == null:
		push_warning("ensure_node: no open scene.")
		return

	var parent: Node = root
	if parent_name != "":
		parent = _find_node_by_target(root, parent_name)
	if parent == null:
		push_warning("ensure_node: parent not found: %s" % parent_name)
		return

	var existing := _find_node_under_parent(parent, name)
	var props := cmd.get("properties", {}) as Dictionary
	var replace_on_type_mismatch := true
	if cmd.has("replace_on_type_mismatch"):
		replace_on_type_mismatch = bool(cmd.get("replace_on_type_mismatch", true))

	if is_dry_run:
		if existing == null:
			print("[DRY] ensure_node create '%s' (%s) under %s" % [name, node_type, parent.get_path()])
		else:
			print("[DRY] ensure_node update '%s' under %s" % [name, parent.get_path()])
		return

	if existing == null:
		var n := ClassDB.instantiate(node_type)
		if n == null or not (n is Node):
			push_warning("ensure_node: cannot instantiate %s" % node_type)
			return
		(n as Node).name = name
		parent.add_child(n, true)
		var owner_label := _set_new_node_owner(n, parent, root, "ensure_node")
		utils.apply_properties(n, props)
		print("[DreamAiri] ensure_node: created '%s' (%s) under %s (owner=%s)" % [name, node_type, parent.get_path(), owner_label])
		return

	if existing.get_class() != node_type:
		if not replace_on_type_mismatch:
			push_warning("ensure_node: existing node '%s' type mismatch (%s != %s)" % [name, existing.get_class(), node_type])
			return
		var replaced := _replace_node_with_type(existing, node_type, root)
		if replaced == null:
			push_warning("ensure_node: failed replacing '%s' with type %s" % [name, node_type])
			return
		_pending_nodes[name] = replaced
		utils.apply_properties(replaced, props)
		print("[DreamAiri] ensure_node: replaced '%s' (%s -> %s)" % [name, existing.get_class(), node_type])
		return
	utils.apply_properties(existing, props)
	print("[DreamAiri] ensure_node: updated '%s' under %s" % [name, parent.get_path()])

# -------- Commands --------

func _do_add_node(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	var node_type := String(cmd.get("node_type",""))
	var name := String(cmd.get("name",""))

	# Parent handling: empty / missing parent means "use the current scene root"
	var parent_name_raw := cmd.get("parent", "")
	var parent_name := ""
	if typeof(parent_name_raw) == TYPE_STRING:
		parent_name = String(parent_name_raw).strip_edges()

	var root := _root()
	if root == null:
		push_warning("add_node: no open scene.")
		return

	var parent: Node = null
	if parent_name == "" or parent_name == ".":
		parent = root
	else:
		parent = _find_node_by_target(root, parent_name)

	if parent == null:
		push_warning("add_node: parent not found: %s (root is: %s)" % [
			(parent_name if parent_name != "" else "<empty>"),
			str(root.name)
		])
		return

	var props := cmd.get("properties", {}) as Dictionary

	if is_dry_run:
		print("[DRY] add_node %s (%s) under %s" % [
			(name if name != "" else "<unnamed>"),
			node_type,
			parent.get_path()
		])
		return

	var n := ClassDB.instantiate(node_type)
	if n == null or not (n is Node):
		push_warning("add_node: cannot instantiate %s" % node_type)
		return

	if name != "":
		(n as Node).name = name
		_pending_nodes[name] = n

	# Attach to tree with force_readable_name=true for editor context
	parent.add_child(n, true)
	var owner_label := _set_new_node_owner(n, parent, root, "add_node")

	utils.apply_properties(n, props)

	print("[DreamAiri] add_node: added '%s' (%s) under %s (owner=%s)" % [
		(name if name != "" else n.name),
		node_type,
		parent.get_path(),
		owner_label
	])

func _do_set_property(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	var target := String(cmd.get("target",""))
	var property := String(cmd.get("property",""))
	var value := cmd.get("value")

	var root := _root()
	if root == null:
		push_warning("set_property: no open scene.")
		return

	var node := _find_node_by_target(root, target)

	if node == null:
		var sel := _selection()
		if sel != null and sel.has_method("get_selected_nodes"):
			var picked := sel.call("get_selected_nodes")
			if typeof(picked) == TYPE_ARRAY and picked.size() == 1 and picked[0] is Node:
				node = picked[0]

	if node == null and target == "":
		node = root

	if node == null:
		push_warning("set_property: node not found (target='%s')" % target)
		return

	if is_dry_run:
		print("[DRY] set_property %s.%s = %s" % [node.name, property, str(value)])
		return

	var before: Variant = node.get(property)
	utils.set_indexed_safe(node, property, value)

	print("[DreamAiri] set_property: %s.%s changed from %s to %s" % [
		node.name, property, str(before), str(value)
	])

func _do_select_node(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	var name := String(cmd.get("name",""))
	if editor_interface == null:
		return
	var sel := _selection()
	var root := _root()
	if sel == null or root == null:
		return
	var node := _find_node_by_name(root, name)
	if node == null:
		push_warning("select_node: not found: %s" % name)
		return
	if is_dry_run:
		print("[DRY] select_node %s" % name)
		return
	sel.clear()
	sel.add_node(node)

func _do_ensure_node(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	_ensure_node_common(cmd, is_dry_run, false)

func _do_ensure_child_node(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	_ensure_node_common(cmd, is_dry_run, true)

func _do_ensure_collision_shape(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	var root := _root()
	if root == null:
		push_warning("ensure_collision_shape: no open scene.")
		return
	var target := String(cmd.get("target", "")).strip_edges()
	var target_node := _find_node_by_target(root, target)
	if target_node == null:
		push_warning("ensure_collision_shape: target not found: %s" % target)
		return

	var use_3d := _should_use_3d_collision_shape(cmd, target_node)
	var default_node_name := "CollisionShape3D" if use_3d else "CollisionShape2D"
	var node_name := String(cmd.get("node_name", default_node_name)).strip_edges()
	if node_name == "":
		node_name = default_node_name

	if use_3d:
		var collision_node_3d: CollisionShape3D = null
		if target_node is CollisionShape3D:
			collision_node_3d = target_node as CollisionShape3D
		else:
			var existing_3d := _find_node_under_parent(target_node, node_name)
			if existing_3d == null:
				if is_dry_run:
					print("[DRY] ensure_collision_shape create CollisionShape3D under %s" % target_node.get_path())
					return
				collision_node_3d = CollisionShape3D.new()
				collision_node_3d.name = node_name
				target_node.add_child(collision_node_3d)
				_set_new_node_owner(collision_node_3d, target_node, root, "ensure_collision_shape")
			elif existing_3d is CollisionShape3D:
				collision_node_3d = existing_3d as CollisionShape3D
			else:
				push_warning("ensure_collision_shape: existing child is not CollisionShape3D")
				return

		if collision_node_3d == null:
			push_warning("ensure_collision_shape: failed to resolve CollisionShape3D")
			return
		if is_dry_run:
			print("[DRY] ensure_collision_shape assign shape on %s" % collision_node_3d.get_path())
			return
		if collision_node_3d.shape == null or cmd.has("shape_type") or cmd.has("shape_properties"):
			collision_node_3d.shape = _build_shape3d_from_cmd(cmd)
			print("[DreamAiri] ensure_collision_shape: assigned shape on %s" % collision_node_3d.get_path())
		return

	var collision_node_2d: CollisionShape2D = null
	if target_node is CollisionShape2D:
		collision_node_2d = target_node as CollisionShape2D
	else:
		var existing_2d := _find_node_under_parent(target_node, node_name)
		if existing_2d == null:
			if is_dry_run:
				print("[DRY] ensure_collision_shape create CollisionShape2D under %s" % target_node.get_path())
				return
			collision_node_2d = CollisionShape2D.new()
			collision_node_2d.name = node_name
			target_node.add_child(collision_node_2d)
			_set_new_node_owner(collision_node_2d, target_node, root, "ensure_collision_shape")
		elif existing_2d is CollisionShape2D:
			collision_node_2d = existing_2d as CollisionShape2D
		else:
			push_warning("ensure_collision_shape: existing child is not CollisionShape2D")
			return

	if collision_node_2d == null:
		push_warning("ensure_collision_shape: failed to resolve CollisionShape2D")
		return
	if is_dry_run:
		print("[DRY] ensure_collision_shape assign shape on %s" % collision_node_2d.get_path())
		return
	if collision_node_2d.shape == null or cmd.has("shape_type") or cmd.has("shape_properties"):
		collision_node_2d.shape = _build_shape2d_from_cmd(cmd)
		print("[DreamAiri] ensure_collision_shape: assigned shape on %s" % collision_node_2d.get_path())

func _do_ensure_sprite_texture(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	var root := _root()
	if root == null:
		push_warning("ensure_sprite_texture: no open scene.")
		return
	var target := String(cmd.get("target", "")).strip_edges()
	var node := _find_node_by_target(root, target)
	if node == null:
		push_warning("ensure_sprite_texture: target not found: %s" % target)
		return
	if not (node is Sprite2D):
		push_warning("ensure_sprite_texture: target is not Sprite2D: %s" % target)
		return
	var sprite := node as Sprite2D
	if is_dry_run:
		print("[DRY] ensure_sprite_texture on %s" % sprite.get_path())
		return
	if sprite.texture != null:
		return
	var texture_path := String(cmd.get("texture_path", "")).strip_edges()
	if texture_path != "":
		var loaded := ResourceLoader.load(texture_path)
		if loaded is Texture2D:
			sprite.texture = loaded as Texture2D
			return
	sprite.texture = _make_placeholder_texture(cmd)

func _do_ensure_signal_connection(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	var root := _root()
	if root == null:
		push_warning("ensure_signal_connection: no open scene.")
		return
	var src_name := String(cmd.get("source", "")).strip_edges()
	var dst_name := String(cmd.get("target", "")).strip_edges()
	var signal_name := String(cmd.get("signal", "")).strip_edges()
	var method_name := String(cmd.get("method", "")).strip_edges()
	if src_name == "" or dst_name == "" or signal_name == "" or method_name == "":
		push_warning("ensure_signal_connection: missing source/target/signal/method")
		return
	var source := _find_node_by_target(root, src_name)
	var target := _find_node_by_target(root, dst_name)
	if source == null or target == null:
		push_warning("ensure_signal_connection: source or target not found")
		return
	if not source.has_signal(signal_name):
		push_warning("ensure_signal_connection: source signal not found: %s" % signal_name)
		return
	if not target.has_method(method_name):
		push_warning("ensure_signal_connection: target method not found: %s" % method_name)
		return
	var callable := Callable(target, method_name)
	if source.is_connected(signal_name, callable):
		return
	if is_dry_run:
		print("[DRY] ensure_signal_connection %s.%s -> %s.%s" % [src_name, signal_name, dst_name, method_name])
		return
	source.connect(signal_name, callable)

func _do_instance_scene(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	var scene_path := String(cmd.get("scene_path", "")).strip_edges()
	var name := String(cmd.get("name", "")).strip_edges()
	var parent_name := String(cmd.get("parent", "")).strip_edges()

	if scene_path == "":
		push_warning("instance_scene: missing 'scene_path'")
		return
	if name == "":
		# Derive name from file path if not provided
		name = scene_path.get_file().get_basename().replace(" ", "_")

	var root := _root()
	if root == null:
		push_warning("instance_scene: no open scene.")
		return

	var parent: Node = root
	if parent_name != "":
		parent = _find_node_by_target(root, parent_name)
	if parent == null:
		push_warning("instance_scene: parent not found: %s" % parent_name)
		return

	if is_dry_run:
		print("[DRY] instance_scene '%s' from %s under %s" % [name, scene_path, parent.get_path()])
		return

	var packed := ResourceLoader.load(scene_path)
	if packed == null or not (packed is PackedScene):
		push_warning("instance_scene: failed to load PackedScene from '%s'" % scene_path)
		return

	var instance := (packed as PackedScene).instantiate()
	if instance == null:
		push_warning("instance_scene: failed to instantiate '%s'" % scene_path)
		return

	(instance as Node).name = name
	parent.add_child(instance, true)
	var owner_label := _set_new_node_owner(instance, parent, root, "instance_scene")

	# Also set owner for all descendants so they persist in the saved scene
	_set_owner_recursive(instance, root)

	var props := cmd.get("properties", {}) as Dictionary
	if not props.is_empty():
		utils.apply_properties(instance, props)

	_pending_nodes[name] = instance
	print("[DreamAiri] instance_scene: instanced '%s' from %s under %s (owner=%s)" % [name, scene_path, parent.get_path(), owner_label])

# =============================================================================
# remove_node
# =============================================================================

func _do_remove_node(cmd: Dictionary, is_dry_run: bool, _unused = null) -> void:
	var root := _root()
	if root == null:
		push_warning("remove_node: no edited scene")
		return
	var name := String(cmd.get("name", "")).strip_edges()
	if name == "":
		push_warning("remove_node: missing 'name'")
		return
	var node := _find_node_by_target(root, name)
	if node == null:
		push_warning("remove_node: node '%s' not found" % name)
		return
	if node == root:
		push_warning("remove_node: refusing to remove the scene root")
		return
	if is_dry_run:
		print("[DreamAiri] remove_node (dry-run): would remove '%s'" % name)
		return
	node.get_parent().remove_child(node)
	node.queue_free()
	_pending_nodes.erase(name)
	print("[DreamAiri] remove_node: removed '%s'" % name)

# =============================================================================
# rename_node
# =============================================================================

func _do_rename_node(cmd: Dictionary, is_dry_run: bool, _unused = null) -> void:
	var root := _root()
	if root == null:
		push_warning("rename_node: no edited scene")
		return
	var name := String(cmd.get("name", "")).strip_edges()
	var new_name := String(cmd.get("new_name", "")).strip_edges()
	if name == "" or new_name == "":
		push_warning("rename_node: missing 'name' or 'new_name'")
		return
	var node := _find_node_by_target(root, name)
	if node == null:
		push_warning("rename_node: node '%s' not found" % name)
		return
	if is_dry_run:
		print("[DreamAiri] rename_node (dry-run): would rename '%s' -> '%s'" % [name, new_name])
		return
	if _pending_nodes.has(name):
		_pending_nodes.erase(name)
	node.name = new_name
	_pending_nodes[new_name] = node
	print("[DreamAiri] rename_node: renamed '%s' -> '%s'" % [name, new_name])

# =============================================================================
# move_node  (reparent)
# =============================================================================

func _do_move_node(cmd: Dictionary, is_dry_run: bool, _unused = null) -> void:
	var root := _root()
	if root == null:
		push_warning("move_node: no edited scene")
		return
	var name := String(cmd.get("name", "")).strip_edges()
	var new_parent_name := String(cmd.get("new_parent", "")).strip_edges()
	if name == "":
		push_warning("move_node: missing 'name'")
		return
	var node := _find_node_by_target(root, name)
	if node == null:
		push_warning("move_node: node '%s' not found" % name)
		return
	if node == root:
		push_warning("move_node: refusing to move the scene root")
		return
	var new_parent: Node = root
	if new_parent_name != "":
		new_parent = _find_node_by_target(root, new_parent_name)
		if new_parent == null:
			push_warning("move_node: new_parent '%s' not found" % new_parent_name)
			return
	if node.is_ancestor_of(new_parent):
		push_warning("move_node: cannot move '%s' into its own descendant" % name)
		return
	if is_dry_run:
		print("[DreamAiri] move_node (dry-run): would reparent '%s' -> '%s'" % [name, new_parent_name if new_parent_name != "" else "(root)"])
		return
	var old_parent := node.get_parent()
	old_parent.remove_child(node)
	new_parent.add_child(node, true)
	node.owner = root
	_set_owner_recursive(node, root)
	print("[DreamAiri] move_node: reparented '%s' to '%s'" % [name, String(new_parent.name)])

# =============================================================================
# manage_group
# =============================================================================

func _do_manage_group(cmd: Dictionary, is_dry_run: bool, _unused = null) -> void:
	var root := _root()
	if root == null:
		push_warning("manage_group: no edited scene")
		return
	var target_name := String(cmd.get("target", "")).strip_edges()
	var group := String(cmd.get("group", "")).strip_edges()
	var action := String(cmd.get("action", "add")).strip_edges().to_lower()
	if target_name == "" or group == "":
		push_warning("manage_group: missing 'target' or 'group'")
		return
	var node := _find_node_by_target(root, target_name)
	if node == null:
		push_warning("manage_group: node '%s' not found" % target_name)
		return
	if is_dry_run:
		print("[DreamAiri] manage_group (dry-run): would %s '%s' group '%s'" % [action, target_name, group])
		return
	if action == "add":
		node.add_to_group(group, true)
		print("[DreamAiri] manage_group: added '%s' to group '%s'" % [target_name, group])
	elif action == "remove":
		node.remove_from_group(group)
		print("[DreamAiri] manage_group: removed '%s' from group '%s'" % [target_name, group])
	else:
		push_warning("manage_group: unknown action '%s'" % action)

# =============================================================================
# remove_signal_connection
# =============================================================================

func _do_remove_signal_connection(cmd: Dictionary, is_dry_run: bool, _unused = null) -> void:
	var root := _root()
	if root == null:
		push_warning("remove_signal_connection: no edited scene")
		return
	var source_name := String(cmd.get("source", "")).strip_edges()
	var signal_name := String(cmd.get("signal", "")).strip_edges()
	var target_name := String(cmd.get("target", "")).strip_edges()
	var method_name := String(cmd.get("method", "")).strip_edges()
	if source_name == "" or signal_name == "" or target_name == "" or method_name == "":
		push_warning("remove_signal_connection: missing required fields")
		return
	var source := _find_node_by_target(root, source_name)
	var target := _find_node_by_target(root, target_name)
	if source == null:
		push_warning("remove_signal_connection: source node '%s' not found" % source_name)
		return
	if target == null:
		push_warning("remove_signal_connection: target node '%s' not found" % target_name)
		return
	if is_dry_run:
		print("[DreamAiri] remove_signal_connection (dry-run): would disconnect %s.%s -> %s.%s" % [source_name, signal_name, target_name, method_name])
		return
	if not source.has_signal(signal_name):
		push_warning("remove_signal_connection: source '%s' has no signal '%s'" % [source_name, signal_name])
		return
	var cb := Callable(target, method_name)
	if source.is_connected(signal_name, cb):
		source.disconnect(signal_name, cb)
		print("[DreamAiri] remove_signal_connection: disconnected %s.%s -> %s.%s" % [source_name, signal_name, target_name, method_name])
	else:
		push_warning("remove_signal_connection: connection not found (already disconnected?)")

# =============================================================================
# configure_animation
# =============================================================================

func _do_configure_animation(cmd: Dictionary, is_dry_run: bool, _unused = null) -> void:
	var root := _root()
	if root == null:
		push_warning("configure_animation: no edited scene")
		return
	var target_name := String(cmd.get("target", "")).strip_edges()
	var anim_name := String(cmd.get("animation_name", "")).strip_edges()
	if anim_name == "":
		push_warning("configure_animation: missing 'animation_name'")
		return

	var ap_node: AnimationPlayer = null
	if target_name == "":
		# Find any AnimationPlayer in the scene
		for child in root.get_children():
			if child is AnimationPlayer:
				ap_node = child as AnimationPlayer
				break
	else:
		var found := _find_node_by_target(root, target_name)
		if found is AnimationPlayer:
			ap_node = found as AnimationPlayer
		elif found != null:
			# Look for AnimationPlayer as a child
			for child in found.get_children():
				if child is AnimationPlayer:
					ap_node = child as AnimationPlayer
					break

	if ap_node == null:
		push_warning("configure_animation: no AnimationPlayer found for target '%s'" % target_name)
		return

	if is_dry_run:
		print("[DreamAiri] configure_animation (dry-run): would configure animation '%s' on %s" % [anim_name, String(ap_node.name)])
		return

	var anim_lib := ap_node.get_animation_library("")
	if anim_lib == null:
		anim_lib = AnimationLibrary.new()
		ap_node.add_animation_library("", anim_lib)

	var anim: Animation
	if anim_lib.has_animation(anim_name):
		anim = anim_lib.get_animation(anim_name)
	else:
		anim = Animation.new()
		anim_lib.add_animation(anim_name, anim)

	if cmd.has("length") and typeof(cmd["length"]) in [TYPE_FLOAT, TYPE_INT]:
		anim.length = float(cmd["length"])
	if cmd.has("loop") and typeof(cmd["loop"]) == TYPE_BOOL:
		anim.loop_mode = Animation.LOOP_LINEAR if bool(cmd["loop"]) else Animation.LOOP_NONE

	var tracks_any := cmd.get("tracks", [])
	if typeof(tracks_any) == TYPE_ARRAY:
		for trk_any in tracks_any as Array:
			if typeof(trk_any) != TYPE_DICTIONARY:
				continue
			var trk := trk_any as Dictionary
			var node_path := String(trk.get("node_path", "")).strip_edges()
			var prop_name := String(trk.get("property", "")).strip_edges()
			if node_path == "" or prop_name == "":
				continue

			# Build the full property path e.g. "Player:position"
			var full_path := NodePath(node_path + ":" + prop_name)
			var track_idx := anim.find_track(full_path, Animation.TYPE_VALUE)
			if track_idx == -1:
				track_idx = anim.add_track(Animation.TYPE_VALUE)
				anim.track_set_path(track_idx, full_path)

			var keyframes_any := trk.get("keyframes", [])
			if typeof(keyframes_any) == TYPE_ARRAY:
				for kf_any in keyframes_any as Array:
					if typeof(kf_any) != TYPE_DICTIONARY:
						continue
					var kf := kf_any as Dictionary
					if not kf.has("time") or not kf.has("value"):
						continue
					var t := float(kf["time"])
					anim.track_insert_key(track_idx, t, kf["value"])

	print("[DreamAiri] configure_animation: configured animation '%s' on '%s'" % [anim_name, String(ap_node.name)])
