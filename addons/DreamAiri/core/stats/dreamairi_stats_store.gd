@tool
extends Node
class_name DreamAiriStatsStore

const STATS_PATH := "user://dreamairi_stats.json"

var _cache: Dictionary = {}

func _init() -> void:
	_cache = load_stats()

func load_stats() -> Dictionary:
	if not FileAccess.file_exists(STATS_PATH):
		_cache = {}
		return {}
	var f := FileAccess.open(STATS_PATH, FileAccess.READ)
	if f == null:
		_cache = {}
		return {}
	var text := f.get_as_text()
	f.close()
	var parsed := JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		_cache = {}
		return {}
	_cache = (parsed as Dictionary).duplicate(true)
	return _cache.duplicate(true)

func save_stats(stats: Dictionary) -> void:
	_cache = stats.duplicate(true)
	var f := FileAccess.open(STATS_PATH, FileAccess.WRITE)
	if f == null:
		push_warning("DreamAiriStatsStore: failed to open stats file for write.")
		return
	f.store_string(JSON.stringify(_cache, "\t", false))
	f.close()

func update_from_meta(meta: Dictionary) -> Dictionary:
	if meta.is_empty():
		return get_stats()
	var next := {
		"updated_unix": int(Time.get_unix_time_from_system()),
		"request_id": String(meta.get("request_id", "")).strip_edges(),
		"server_time": String(meta.get("server_time", "")).strip_edges(),
		"tier": String(meta.get("tier", "")).strip_edges(),
		"usage": {},
		"credits": {},
		"billing": {},
	}
	if typeof(meta.get("usage", null)) == TYPE_DICTIONARY:
		next["usage"] = (meta["usage"] as Dictionary).duplicate(true)
	if typeof(meta.get("credits", null)) == TYPE_DICTIONARY:
		next["credits"] = (meta["credits"] as Dictionary).duplicate(true)
	if typeof(meta.get("billing", null)) == TYPE_DICTIONARY:
		next["billing"] = (meta["billing"] as Dictionary).duplicate(true)
	if typeof(meta.get("ui_usage", null)) == TYPE_DICTIONARY:
		next["ui_usage"] = (meta["ui_usage"] as Dictionary).duplicate(true)
	if typeof(meta.get("session", null)) == TYPE_DICTIONARY:
		next["session"] = (meta["session"] as Dictionary).duplicate(true)
	if typeof(meta.get("week", null)) == TYPE_DICTIONARY:
		next["week"] = (meta["week"] as Dictionary).duplicate(true)
	save_stats(next)
	return next.duplicate(true)

func get_stats() -> Dictionary:
	if _cache.is_empty():
		load_stats()
	return _cache.duplicate(true)
