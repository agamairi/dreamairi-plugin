@tool
extends Node

var editor_interface
var _res_cache := {}

func set_editor_interface(eif) -> void:
	editor_interface = eif

func ensure_dir_for(res_path: String) -> void:
	var base := res_path.get_base_dir()
	if base == "res://" or base == "":
		return
	DirAccess.make_dir_recursive_absolute(base)

func write_text_file(path: String, content: String) -> bool:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(content)
	f.close()
	return true

# ---------- Resource cache ----------
func _cache_get(path: String) -> Resource:
	if _res_cache.has(path):
		return _res_cache[path]
	var r := ResourceLoader.load(path)
	if r != null:
		_res_cache[path] = r
	return r

func clear_cache() -> void:
	_res_cache.clear()

func load_resource_if_path(value: Variant) -> Variant:
	if typeof(value) == TYPE_STRING and String(value).begins_with("res://"):
		var res := _cache_get(String(value))
		if res != null:
			return res
	return value

# ---------- Coercion ----------
func coerce_value_for_property(node: Object, property: String, value: Variant) -> Variant:
	var maybe_res := load_resource_if_path(value)
	if maybe_res is Resource:
		return maybe_res

	# Try Resource-from-dict: {"_resource_type": "BoxShape3D", "size": {"x":50,"y":1,"z":50}}
	if typeof(value) == TYPE_DICTIONARY:
		var d := value as Dictionary
		var res_type := String(d.get("_resource_type", "")).strip_edges()
		if res_type != "" and ClassDB.class_exists(res_type) and ClassDB.is_parent_class(res_type, "Resource"):
			var res := ClassDB.instantiate(res_type)
			if res != null:
				# Apply sub-properties to the newly created Resource
				for k in d.keys():
					if k == "_resource_type":
						continue
					set_indexed_safe(res, String(k), d[k])
				return res
			else:
				push_warning("[DreamAiri] coerce: cannot instantiate Resource type '%s'" % res_type)

	var current := node.get(property)
	match typeof(current):
		TYPE_VECTOR2:
			if typeof(value) == TYPE_DICTIONARY:
				return Vector2(float(value.get("x", 0)), float(value.get("y", 0)))
			elif typeof(value) == TYPE_ARRAY and (value as Array).size() >= 2:
				return Vector2(float(value[0]), float(value[1]))
			elif typeof(value) == TYPE_STRING:
				var parts := String(value).strip_edges().split(",", false)
				if parts.size() >= 2:
					return Vector2(float(parts[0]), float(parts[1]))
			return current
		TYPE_VECTOR3:
			if typeof(value) == TYPE_DICTIONARY:
				return Vector3(float(value.get("x",0)), float(value.get("y",0)), float(value.get("z",0)))
			elif typeof(value) == TYPE_ARRAY and (value as Array).size() >= 3:
				return Vector3(float(value[0]), float(value[1]), float(value[2]))
			return current
		TYPE_INT:
			if typeof(value) == TYPE_STRING: return int(value)
			if typeof(value) == TYPE_FLOAT:  return int(value)
			return value
		TYPE_FLOAT:
			if typeof(value) == TYPE_STRING: return float(value)
			if typeof(value) == TYPE_INT:    return float(value)
			return value
		TYPE_COLOR:
			if typeof(value) == TYPE_DICTIONARY:
				return Color(
					float(value.get("r", 0)),
					float(value.get("g", 0)),
					float(value.get("b", 0)),
					float(value.get("a", 1))
				)
			elif typeof(value) == TYPE_STRING:
				var s := String(value).strip_edges()
				if s.begins_with("#"): return Color(s)
				var parts := s.split(",", false)
				if parts.size() >= 3:
					var c := Color(float(parts[0]), float(parts[1]), float(parts[2]))
					if parts.size() >= 4: c.a = float(parts[3])
					return c
			return value
		TYPE_NODE_PATH:
			if typeof(value) == TYPE_STRING:
				return NodePath(String(value))
			return value
		TYPE_TRANSFORM3D:
			if typeof(value) == TYPE_DICTIONARY:
				return _coerce_transform3d(value as Dictionary)
			return value
		TYPE_BASIS:
			if typeof(value) == TYPE_DICTIONARY:
				return _coerce_basis(value as Dictionary)
			return value
		_:
			if typeof(value) == TYPE_DICTIONARY and value.has("x") and value.has("y"):
				if value.has("z"):
					return Vector3(float(value["x"]), float(value["y"]), float(value["z"]))
				return Vector2(float(value["x"]), float(value["y"]))
			return value


func _coerce_vec3_from_variant(v: Variant) -> Vector3:
	if typeof(v) == TYPE_ARRAY and (v as Array).size() >= 3:
		return Vector3(float(v[0]), float(v[1]), float(v[2]))
	if typeof(v) == TYPE_DICTIONARY:
		return Vector3(float(v.get("x", 0)), float(v.get("y", 0)), float(v.get("z", 0)))
	return Vector3.ZERO

func _coerce_basis(d: Dictionary) -> Basis:
	# Accept {"x": [1,0,0], "y": [0,1,0], "z": [0,0,1]} format
	if d.has("x") and d.has("y") and d.has("z"):
		return Basis(_coerce_vec3_from_variant(d["x"]), _coerce_vec3_from_variant(d["y"]), _coerce_vec3_from_variant(d["z"]))
	return Basis.IDENTITY

func _coerce_transform3d(d: Dictionary) -> Transform3D:
	var basis := Basis.IDENTITY
	var origin := Vector3.ZERO
	if d.has("basis"):
		var b: Variant = d["basis"]
		if typeof(b) == TYPE_DICTIONARY:
			basis = _coerce_basis(b as Dictionary)
	if d.has("origin"):
		origin = _coerce_vec3_from_variant(d["origin"])
	elif d.has("position"):
		origin = _coerce_vec3_from_variant(d["position"])
	return Transform3D(basis, origin)

# ---------- Godot 3 -> 4 property aliases ----------
const _PROPERTY_ALIASES := {
	"rect_size": "size",
	"rect_min_size": "custom_minimum_size",
	"rect_position": "position",
	"rect_rotation": "rotation",
	"rect_scale": "scale",
	"rect_pivot_offset": "pivot_offset",
	"margin_left": "offset_left",
	"margin_right": "offset_right",
	"margin_top": "offset_top",
	"margin_bottom": "offset_bottom",
	"hint_tooltip": "tooltip_text",
	"size_flags_horizontal": "size_flags_horizontal",
	"percent_visible": "visible_ratio",
}

func _resolve_property_name(node: Object, property: String) -> String:
	# If the property exists on the node, use it directly
	if node.get(property) != null or property in ["visible", "modulate", "self_modulate"]:
		return property
	# Check if it's a Godot 3 alias
	if _PROPERTY_ALIASES.has(property):
		var alias: String = _PROPERTY_ALIASES[property]
		push_warning("[DreamAiri] Property alias: '%s' -> '%s' (Godot 3 -> 4)" % [property, alias])
		return alias
	return property

# ---------- Indexed setter ----------
func set_indexed_safe(node: Object, property: String, value: Variant) -> void:
	var resolved := _resolve_property_name(node, property)
	if resolved.find(":") == -1:
		# Check if the property actually exists before setting
		var current := node.get(resolved)
		if current == null and resolved != "script" and resolved != "visible" and resolved != "modulate" and resolved != "self_modulate":
			# Could be a valid null property (like texture), so try setting anyway
			# but warn if nothing changed
			node.set(resolved, coerce_value_for_property(node, resolved, value))
			var after := node.get(resolved)
			if after == null and value != null:
				push_warning("[DreamAiri] Property '%s' may not exist on %s (%s)" % [resolved, node.name if node is Node else str(node), node.get_class()])
		else:
			node.set(resolved, coerce_value_for_property(node, resolved, value))
		return
	var parts := resolved.split(":")
	var base := parts[0]
	var sub := parts[1]
	var base_val := node.get(base)
	if typeof(base_val) == TYPE_VECTOR2:
		var v: Vector2 = base_val
		if sub == "x": v.x = float(value)
		elif sub == "y": v.y = float(value)
		node.set(base, v)
	elif typeof(base_val) == TYPE_COLOR:
		var c: Color = base_val
		match sub:
			"r": c.r = float(value)
			"g": c.g = float(value)
			"b": c.b = float(value)
			"a": c.a = float(value)
		node.set(base, c)
	else:
		node.set(resolved, value)

func apply_properties(node: Object, props: Dictionary) -> void:
	for k in props.keys():
		set_indexed_safe(node, String(k), props[k])

