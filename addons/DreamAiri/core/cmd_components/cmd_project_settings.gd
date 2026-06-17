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

func _project_has_setting(key: String) -> bool:
	return ProjectSettings.has_setting(key)

func _project_get_setting(key: String) -> Variant:
	if ProjectSettings.has_setting(key):
		return ProjectSettings.get_setting(key)
	return null

func _project_set_setting(key: String, value: Variant) -> void:
	ProjectSettings.set_setting(key, value)

func _project_clear_setting(key: String) -> void:
	if ProjectSettings.has_setting(key):
		ProjectSettings.clear(key)

func _save_project_settings() -> void:
	ProjectSettings.save()
	print("[DreamAiri] ProjectSettings.save() called.")

# Convert a simple description into InputEventKey (keyboard-only)
func _make_key_event_from_desc(desc: Dictionary) -> InputEventKey:
	var ev := InputEventKey.new()

	if desc.has("keycode"):
		var kc = int(desc["keycode"])
		if kc != 0:
			ev.physical_keycode = kc
			return ev

	if desc.has("key"):
		var name := String(desc["key"]).strip_edges()
		if name != "":
			var kc2 = OS.find_keycode_from_string(name)
			if kc2 != 0:
				ev.physical_keycode = kc2
				return ev

	return null

func _do_set_project_setting(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	var key := String(cmd.get("key", "")).strip_edges()
	if key == "":
		push_warning("set_project_setting: missing 'key'")
		return

	var value = cmd.get("value", null)

	if is_dry_run:
		print("[DRY] set_project_setting %s -> %s" % [key, str(value)])
		return

	print("[DreamAiri] set_project_setting: %s -> %s" % [key, str(value)])
	_project_set_setting(key, value)
	_save_project_settings()

func _do_clear_project_setting(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	var key := String(cmd.get("key", "")).strip_edges()
	if key == "":
		push_warning("clear_project_setting: missing 'key'")
		return

	if is_dry_run:
		print("[DRY] clear_project_setting %s" % key)
		return

	print("[DreamAiri] clear_project_setting: %s" % key)
	_project_clear_setting(key)
	_save_project_settings()

func _do_configure_input_action(cmd: Dictionary, is_dry_run: bool, _ur: Variant = null) -> void:
	var action_name := String(cmd.get("action", "")).strip_edges()
	if action_name == "":
		push_warning("configure_input_action: missing 'action'")
		return

	var events = cmd.get("events", [])
	if typeof(events) != TYPE_ARRAY:
		push_warning("configure_input_action: 'events' must be an array")
		return
	var clear_existing := bool(cmd.get("clear_existing", true))

	if is_dry_run:
		print("[DRY] configure_input_action '%s' (%d event(s), clear_existing=%s)" % [action_name, events.size(), str(clear_existing)])
		return

	print("[DreamAiri] configure_input_action: action='%s', clear_existing=%s, events=%s" % [action_name, str(clear_existing), str(events)])

	# IMPORTANT: In editor tools, InputMap includes editor actions.
	# Calling InputMap.load_from_project_settings() can drop editor-only actions
	# (e.g. spatial_editor/*). So we only mutate ProjectSettings here.
	var setting_key := "input/" + action_name
	var deadzone := 0.5
	var ev_list: Array = []
	var existing_cfg := _project_get_setting(setting_key)
	if typeof(existing_cfg) == TYPE_DICTIONARY:
		var cfg := existing_cfg as Dictionary
		deadzone = float(cfg.get("deadzone", 0.5))
		if not clear_existing and cfg.has("events") and typeof(cfg["events"]) == TYPE_ARRAY:
			for old_ev in cfg["events"] as Array:
				if old_ev is InputEvent:
					ev_list.append(old_ev)

	for e in events:
		if typeof(e) != TYPE_DICTIONARY:
			continue
		var typ := String(e.get("type", "")).strip_edges().to_lower()
		if typ != "key":
			continue
		var ev := _make_key_event_from_desc(e)
		if ev == null:
			continue
		var duplicate := false
		for ex in ev_list:
			if ex is InputEventKey:
				if int((ex as InputEventKey).physical_keycode) == int(ev.physical_keycode):
					duplicate = true
					break
		if not duplicate:
			ev_list.append(ev)
			print("[DreamAiri] Added key event to '%s': %s" % [action_name, str(e)])

	var value := {
		"deadzone": deadzone,
		"events": ev_list,
	}

	print("[DreamAiri] set_project_setting: %s -> %s" % [setting_key, str(value)])
	_project_set_setting(setting_key, value)
	_save_project_settings()

func _do_ensure_input_action(cmd: Dictionary, is_dry_run: bool, ur: Variant = null) -> void:
	var patched := cmd.duplicate(true)
	patched["type"] = "configure_input_action"
	_do_configure_input_action(patched, is_dry_run, ur)
