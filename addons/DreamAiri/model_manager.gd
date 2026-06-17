@tool
extends Node

signal models_ready(models: Array)

var models: Array = []
var _net := preload("res://addons/DreamAiri/core/ai_net.gd").new()

# Cache (per session)
var _last_base: String = ""
var _last_models: Array = []
var _last_fetch_ms: int = 0
var ttl_ms: int = 10_000  # 10s

func _ready() -> void:
	add_child(_net)

# Public API: refresh_models("http://127.0.0.1:11434", force=false)
func refresh_models(base_url: String, force: bool = false) -> void:
	var base := _normalize_base(String(base_url))

	var now: int = Time.get_ticks_msec()
	if not force and base == _last_base and (now - _last_fetch_ms) < ttl_ms and _last_models.size() > 0:
		models = _last_models.duplicate()
		emit_signal("models_ready", models)
		return

	models.clear()
	emit_signal("models_ready", models)

	var candidates: Array = [
		base + "/api/tags",
		base + "/v1/models"
	]

	_fetch_first_success(candidates, func(ok: bool, names: Array, status: int, url: String, body: String) -> void:
		if ok:
			models = names
			_last_base = base
			_last_models = names.duplicate()
			_last_fetch_ms = Time.get_ticks_msec()
		else:
			# Failure: keep list empty and DO NOT cache success
			# Don't spam warnings for local/offline endpoints.
			if status > 0:
				push_warning("Model list fetch failed (HTTP %d) at %s. Body: %s" % [status, url, body])
			models = []
			_last_base = base
			_last_models = []
			_last_fetch_ms = Time.get_ticks_msec()
		emit_signal("models_ready", models)
	)

# ---------- internals ----------

func _normalize_base(u: String) -> String:
	var s := u.strip_edges().rstrip("/")
	if s.ends_with("/api"):
		s = s.substr(0, s.length() - 4)
	elif s.ends_with("/v1"):
		s = s.substr(0, s.length() - 3)
	return s.rstrip("/")

func _fetch_first_success(urls: Array, cb: Callable) -> void:
	if urls.size() == 0:
		cb.call(false, [], 0, "", "")
		return
	var url: String = urls.pop_front()
	_net.request_json(url, HTTPClient.METHOD_GET, "", PackedStringArray(), func(ok: bool, raw: String, status: int) -> void:
		if ok:
			var names := _parse_models_response(url, raw)
			if names.size() > 0:
				cb.call(true, names, status, url, raw)
				return
		if urls.size() == 0:
			cb.call(false, [], status, url, raw)
			return
		_fetch_first_success(urls, cb)
	)

func _parse_models_response(url: String, raw: String) -> Array:
	var out: Array = []
	var trimmed := raw.strip_edges()
	if trimmed == "":
		return out
	if not (trimmed.begins_with("{") or trimmed.begins_with("[")):
		return out
	var parsed := JSON.parse_string(raw)
	if typeof(parsed) != TYPE_DICTIONARY:
		return out
	var d: Dictionary = parsed

	if url.find("/api/tags") != -1:
		if d.has("models") and typeof(d["models"]) == TYPE_ARRAY:
			var arr: Array = d["models"]
			for m in arr:
				if typeof(m) == TYPE_DICTIONARY and m.has("name"):
					var name := String(m["name"])
					if name != "":
						out.append(name)
		return out

	if url.find("/v1/models") != -1:
		if d.has("data") and typeof(d["data"]) == TYPE_ARRAY:
			var arr2: Array = d["data"]
			for m2 in arr2:
				if typeof(m2) == TYPE_DICTIONARY:
					var id := ""
					if m2.has("id"): id = String(m2["id"])
					elif m2.has("root"): id = String(m2["root"])
					if id != "":
						out.append(id)
		return out

	return out
