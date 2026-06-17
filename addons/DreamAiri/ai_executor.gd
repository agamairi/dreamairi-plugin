@tool
extends Node

signal commands_ready(commands: Dictionary, raw_text: String)
signal request_started(model: String, prompt: String)
signal request_finished(ok: bool, elapsed_ms: int, size_b: int)
signal request_canceled()
signal validation_report_ready(report: Dictionary)
signal agent_thought(text: String)
signal plan_review_requested(plan_summary: String)
signal walkthrough_ready(walkthrough_markdown: String, plan_markdown: String, tasks_markdown: String)
signal cloud_request_registered(request_id: String)

var _editor_interface: Variant = null
const EXECUTION_MODE_FAST := false
const EXECUTION_MODE_PLANNING := true

# Core modules
var net := preload("res://addons/DreamAiri/core/ai_net.gd").new()
var ctx := preload("res://addons/DreamAiri/core/ai_context.gd").new()
var parser := preload("res://addons/DreamAiri/core/ai_parser.gd").new()
var cmds := preload("res://addons/DreamAiri/core/ai_cmds.gd").new()
var agent_tools := preload("res://addons/DreamAiri/core/agent_tools.gd").new()
var ws_client := preload("res://addons/DreamAiri/core/ws_client.gd").new()

# WebSocket state
var _ws_connected: bool = false
var _ws_turn_id: String = ""
var _ws_turn_count: int = 0

# Cloud token auto-refresh state
var _token_refresh_timer: Timer = null
var _token_refresh_inflight: bool = false

# Settings store (script)
const SETTINGS_STORE := preload("res://addons/DreamAiri/settings_store.gd")

class AIExecConfig:
	var provider: String = "ollama"
	var base_url: String = ""
	var model: String = ""
	var dreamairi_license_key: String = ""

func _new_store() -> Object:
	return SETTINGS_STORE.new()

func _resolve_config_from_settings() -> AIExecConfig:
	var store := _new_store()
	var c := AIExecConfig.new()

	if store.has_method("get_provider"):
		c.provider = str(store.get_provider())
	if store.has_method("get_base_url"):
		c.base_url = str(store.get_base_url())
	if store.has_method("get_model"):
		c.model = str(store.get_model())

	if store.has_method("get_dreamairi_license_key"):
		c.dreamairi_license_key = str(store.get_dreamairi_license_key())

	return c

func _get_session_id_from_store() -> String:
	var store := _new_store()
	if store.has_method("get_session_id"):
		return str(store.get_session_id()).strip_edges()
	return ""

func _set_session_id_in_store(sid: String) -> void:
	var store := _new_store()
	if store.has_method("set_session_id"):
		store.set_session_id(sid)

func _reset_session_id_in_store() -> void:
	var store := _new_store()
	if store.has_method("reset_session_id"):
		store.reset_session_id()

func begin_new_plan_cycle() -> void:
	# Force a fresh server-side planning turn for each new user prompt.
	_pending_plan_tool_results = []
	_reset_session_id_in_store()

func _get_cloud_bearer_token(cfg: AIExecConfig, base_url: String) -> String:
	var store := _new_store()
	# Use JWT access token from email sign-in
	if store and store.has_method("has_valid_cloud_access_token") and bool(store.call("has_valid_cloud_access_token")):
		if store.has_method("get_cloud_access_token"):
			var cloud_tok := String(store.call("get_cloud_access_token")).strip_edges()
			if cloud_tok != "":
				return cloud_tok

	# Dev shortcut for localhost only
	var b := base_url.strip_edges().to_lower()
	if b.find("127.0.0.1") != -1 or b.find("localhost") != -1:
		return "dev"
	return ""

# Proactively refreshes the cloud access token when it is expired or within
# 2 minutes of expiry, using the stored refresh token. Runs on a 60s timer.
func _maybe_refresh_cloud_token() -> void:
	if _token_refresh_inflight:
		return
	var store := _new_store()
	if store == null:
		return
	if store.has_method("get_provider") and String(store.call("get_provider")) != "dreamairi":
		return
	var refresh := ""
	if store.has_method("get_cloud_refresh_token"):
		refresh = String(store.call("get_cloud_refresh_token")).strip_edges()
	if refresh == "":
		return
	var exp := 0
	if store.has_method("get_cloud_access_expiry_unix"):
		exp = int(store.call("get_cloud_access_expiry_unix"))
	var now := int(Time.get_unix_time_from_system())
	if exp - now > 120:
		return  # still fresh

	var base := ""
	if store.has_method("get_base_url"):
		base = _normalize_cloud_base_url(String(store.call("get_base_url")))
	if base == "":
		return

	_token_refresh_inflight = true
	net.request_json(
		base + "/v1/auth/refresh",
		HTTPClient.METHOD_POST,
		JSON.stringify({"refresh_token": refresh}),
		PackedStringArray(["Content-Type: application/json"]),
		Callable(self, "_on_cloud_token_refreshed")
	)

func _on_cloud_token_refreshed(ok: bool, body_text: String, _code: int) -> void:
	_token_refresh_inflight = false
	if not ok:
		return
	var parsed := JSON.parse_string(body_text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return
	var d := parsed as Dictionary
	var access := String(d.get("access_token", "")).strip_edges()
	if access == "":
		return
	var new_refresh := String(d.get("refresh_token", "")).strip_edges()
	var store := _new_store()
	if store == null:
		return
	if new_refresh == "" and store.has_method("get_cloud_refresh_token"):
		new_refresh = String(store.call("get_cloud_refresh_token")).strip_edges()
	if store.has_method("set_cloud_tokens"):
		store.call("set_cloud_tokens", access, new_refresh, int(d.get("expires_in", 0)))

func _normalize_cloud_base_url(raw_base: String) -> String:
	var base := raw_base.strip_edges()
	if base == "":
		return ""
	base = base.rstrip("/")
	var suffixes := [
		"/v1/agent/turn",
		"/v1/session/reset",
		"/v1/plan",
		"/v1",
	]
	for s in suffixes:
		if base.ends_with(s):
			base = base.substr(0, base.length() - s.length())
			break
	return base.rstrip("/")

func _build_cloud_plan_url(raw_base: String) -> String:
	var base := _normalize_cloud_base_url(raw_base)
	if base == "":
		base = "http://127.0.0.1:8080"
	return base.rstrip("/") + "/v1/plan"

func _build_cloud_reset_url(raw_base: String) -> String:
	var base := _normalize_cloud_base_url(raw_base)
	if base == "":
		base = "http://127.0.0.1:8080"
	return base.rstrip("/") + "/v1/session/reset"

func _build_cloud_agent_turn_url(raw_base: String) -> String:
	var base := _normalize_cloud_base_url(raw_base)
	if base == "":
		base = "http://127.0.0.1:8080"
	return base.rstrip("/") + "/v1/agent/turn"

func _build_cloud_cancel_url(raw_base: String) -> String:
	var base := _normalize_cloud_base_url(raw_base)
	if base == "":
		base = "http://127.0.0.1:8080"
	return base.rstrip("/") + "/v1/request/cancel"

func _new_idempotency_key(session_id: String, user_intent: String) -> String:
	var sid := session_id.strip_edges()
	var prompt_hash := int(user_intent.hash())
	return "da_%d_%d_%s_%d" % [int(Time.get_unix_time_from_system()), int(Time.get_ticks_msec()), sid, prompt_hash]

func set_editor_interface(eif) -> void:
	_editor_interface = eif
	if ctx and ctx.has_method("set_editor_interface"):
		ctx.call("set_editor_interface", eif)
	if cmds and cmds.has_method("set_editor_interface"):
		cmds.call("set_editor_interface", eif)
	if agent_tools and agent_tools.has_method("set_editor_interface"):
		agent_tools.call("set_editor_interface", eif)

func _ready() -> void:
	add_child(net)
	add_child(ctx)
	add_child(parser)
	add_child(cmds)
	add_child(agent_tools)
	add_child(ws_client)

	# Keep the cloud access token fresh. Access tokens live ~15 minutes; without
	# proactive refresh every cloud call/WS reconnect silently fails once the
	# token expires (the only refresh path used to be a manual settings button).
	_token_refresh_timer = Timer.new()
	_token_refresh_timer.wait_time = 60.0
	_token_refresh_timer.one_shot = false
	_token_refresh_timer.timeout.connect(_maybe_refresh_cloud_token)
	add_child(_token_refresh_timer)
	_token_refresh_timer.start()
	call_deferred("_maybe_refresh_cloud_token")

	if _editor_interface != null:
		if ctx.has_method("set_editor_interface"):
			ctx.call("set_editor_interface", _editor_interface)
		if cmds.has_method("set_editor_interface"):
			cmds.call("set_editor_interface", _editor_interface)
		if agent_tools.has_method("set_editor_interface"):
			agent_tools.call("set_editor_interface", _editor_interface)


	if agent_tools.has_method("set_cmds_ref"):
		agent_tools.call("set_cmds_ref", cmds)

	if cmds and cmds.has_signal("validation_ready"):
		if not cmds.is_connected("validation_ready", Callable(self, "_on_cmd_validation_ready")):
			cmds.connect("validation_ready", Callable(self, "_on_cmd_validation_ready"))

	# Wire up WebSocket signals
	ws_client.connected.connect(_on_ws_connected)
	ws_client.disconnected.connect(_on_ws_disconnected)
	ws_client.auth_ok.connect(_on_ws_auth_ok)
	ws_client.auth_error.connect(_on_ws_auth_error)
	ws_client.tool_requests_received.connect(_on_ws_tool_requests)
	ws_client.stream_text_received.connect(_on_ws_stream_text)
	ws_client.turn_complete.connect(_on_ws_turn_complete_v2)
	ws_client.turn_error.connect(_on_ws_turn_error)

func run_request_from_settings(user_prompt: String, dry_run: bool, _trust_session: bool, callback: Callable, mode_flag: bool = EXECUTION_MODE_PLANNING) -> void:
	request_plan(user_prompt, dry_run, _trust_session, callback, mode_flag)

func request_plan(user_prompt: String, dry_run: bool, always_trust: bool, callback: Callable, mode_flag: bool = EXECUTION_MODE_PLANNING) -> void:
	var cfg := _resolve_config_from_settings()
	_execute_request(cfg, user_prompt, dry_run, always_trust, callback, mode_flag)

func cancel_pending_request() -> void:
	_cancel_requested = true
	# Cancel via WebSocket if active
	if _ws_turn_id != "":
		ws_cancel_turn()
	_notify_cloud_cancel_for_active_request()
	if is_instance_valid(_pending_cloud_http):
		if _pending_cloud_http.has_method("cancel_request"):
			_pending_cloud_http.call("cancel_request")
		_pending_cloud_http.queue_free()
	_pending_cloud_http = null
	if net and net.has_method("cancel_all_requests"):
		net.call("cancel_all_requests")
	_reset_pending()
	emit_signal("request_canceled")

func undo_last_action() -> bool:
	if agent_tools and agent_tools.has_method("undo_last_action"):
		var tool_ok := bool(agent_tools.call("undo_last_action"))
		if tool_ok:
			return true
	if cmds and cmds.has_method("undo_last_action"):
		return bool(cmds.call("undo_last_action"))
	return false

func reset_session() -> void:
	var cfg := _resolve_config_from_settings()
	if cfg.provider.strip_edges().to_lower() != "dreamairi":
		_reset_session_id_in_store()
		return

	var base := _decide_endpoint(cfg).strip_edges()
	base = _normalize_cloud_base_url(base)
	if base == "":
		base = "http://127.0.0.1:8080"

	var url := _build_cloud_reset_url(base)
	var sid := _get_session_id_from_store()
	var payload := {"session_id": sid}
	var headers := PackedStringArray(["Content-Type: application/json"])

	var tok := _get_cloud_bearer_token(cfg, base)
	if tok != "":
		headers.append("Authorization: Bearer " + tok)
	else:
		push_warning("[DreamAiri] reset_session token missing (no Authorization header will be sent).")

	var http := HTTPRequest.new()
	add_child(http)
	http.request_completed.connect(Callable(self, "_on_reset_completed").bind(http))
	var err := http.request(url, headers, HTTPClient.METHOD_POST, JSON.stringify(payload))
	if err != OK:
		http.queue_free()
		push_warning("[DreamAiri] reset_session request error: %d" % err)

func _on_reset_completed(result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray, http: HTTPRequest) -> void:
	if is_instance_valid(http):
		http.queue_free()

	if result != HTTPRequest.RESULT_SUCCESS or response_code < 200 or response_code >= 300:
		push_warning("[DreamAiri] reset_session failed (code=%d). Body=%s" % [response_code, body.get_string_from_utf8()])
		return

	var parsed := JSON.parse_string(body.get_string_from_utf8())
	if typeof(parsed) == TYPE_DICTIONARY and (parsed as Dictionary).has("session_id"):
		var new_sid := String((parsed as Dictionary).get("session_id", "")).strip_edges()
		if new_sid != "":
			_set_session_id_in_store(new_sid)
		else:
			_reset_session_id_in_store()
	else:
		_reset_session_id_in_store()

var _pending_t0: int = 0
var _pending_prompt: String = ""
var _pending_always_trust: bool = false
var _pending_callback: Callable = Callable()
var _pending_provider: String = ""
var _cancel_requested: bool = false
var _pending_cloud_http: HTTPRequest = null
var _active_cloud_request_id: String = ""
var _agent_cfg = null
var _agent_model: String = ""
var _agent_base_url: String = ""
var _agent_context_payload: Dictionary = {}
var _agent_dry_run: bool = false
var _agent_planning_mode: bool = EXECUTION_MODE_PLANNING
var _agent_turn_count: int = 0
var _agent_cumulative_chars: int = 0
const _DEFAULT_MAX_AGENT_TURNS := 24
const _DEFAULT_CONTEXT_WINDOW_TOKENS := 128000
const _DEFAULT_AUTO_COMPACT_THRESHOLD := 0.70

func _get_max_agent_turns() -> int:
	var store := _new_store()
	if store != null and store.has_method("get_max_agent_turns"):
		return int(store.call("get_max_agent_turns"))
	return _DEFAULT_MAX_AGENT_TURNS

func _estimate_payload_chars(payload: Variant) -> int:
	var text := JSON.stringify(payload)
	if text == "":
		return 0
	return text.length()

func _get_auto_compact_threshold_chars() -> int:
	var ratio := _DEFAULT_AUTO_COMPACT_THRESHOLD
	var store := _new_store()
	if store != null and store.has_method("get_auto_compact_threshold"):
		ratio = float(store.call("get_auto_compact_threshold"))
	ratio = clamp(ratio, 0.1, 1.0)
	return int(float(_DEFAULT_CONTEXT_WINDOW_TOKENS) * 4.0 * ratio)

func _sync_compactor_documents() -> void:
	if not ctx or not ctx.has_method("set_compactor_documents"):
		return
	ctx.call(
		"set_compactor_documents",
		get_walkthrough_markdown(),
		get_plan_markdown(),
		get_tasks_markdown()
	)

func _get_ollama_mode() -> String:
	# Simple Mode (V1) is deprecated. Every provider/model now uses the single
	# Agent Mode tool flow — local small models simply do less well, which is the
	# intended nudge toward the cloud. There is no inferior local-only path.
	return "agent"

func _build_local_provider_prompt(allowed: Array) -> String:
	if ctx and ctx.has_method("build_system_prompt"):
		return str(ctx.call("build_system_prompt", allowed))
	return ""

# ── Simple Mode response handler ──

func _on_simple_mode_response(ok: bool, raw_text: String) -> void:
	if _cancel_requested:
		_reset_pending()
		return
	if not ok:
		_on_net_response(false, raw_text)
		return

	# Ollama wraps the response in {"message": {"content": "..."}}
	var outer := JSON.parse_string(raw_text)
	var content_text := ""
	if typeof(outer) == TYPE_DICTIONARY:
		var od := outer as Dictionary
		if od.has("message") and typeof(od["message"]) == TYPE_DICTIONARY:
			content_text = String((od["message"] as Dictionary).get("content", "")).strip_edges()
	if content_text == "":
		content_text = raw_text.strip_edges()

	# Try to extract JSON from fenced block or raw
	var json_str := content_text
	var fence_start := content_text.find("```json")
	if fence_start != -1:
		var after_fence := content_text.substr(fence_start + 7)
		var fence_end := after_fence.find("```")
		if fence_end != -1:
			json_str = after_fence.substr(0, fence_end).strip_edges()
		else:
			json_str = after_fence.strip_edges()
	else:
		var fence_start2 := content_text.find("```")
		if fence_start2 != -1:
			var after_fence2 := content_text.substr(fence_start2 + 3)
			var fence_end2 := after_fence2.find("```")
			if fence_end2 != -1:
				json_str = after_fence2.substr(0, fence_end2).strip_edges()

	var parsed := JSON.parse_string(json_str)
	if typeof(parsed) != TYPE_DICTIONARY:
		emit_signal("agent_thought", "The model returned an invalid response. Try a larger model or switch to DreamAiri Cloud for the best experience.")
		_on_net_response(false, "Invalid JSON response from model. Raw: " + content_text.substr(0, 500))
		return

	var dict := parsed as Dictionary
	if not dict.has("commands"):
		dict["commands"] = []

	# Forward as a successful response with commands
	_on_net_response(true, JSON.stringify(dict))


# ── Local Agent Loop (Ollama agent mode) ──

var _local_agent_messages: Array = []
var _local_agent_turn: int = 0
var _local_agent_max_turns: int = 15
var _local_agent_endpoint: String = ""
var _local_agent_model: String = ""
var _local_agent_planning_mode: bool = EXECUTION_MODE_PLANNING

func _start_local_agent_loop(endpoint: String, model: String, user_intent: String, planning_mode: bool) -> void:
	var system_prompt := ""
	if ctx and ctx.has_method("build_system_prompt"):
		system_prompt = str(ctx.call("build_system_prompt"))
	else:
		system_prompt = _build_local_provider_prompt([])

	var decorated_intent := _decorate_user_intent_for_mode(user_intent, planning_mode)

	_local_agent_messages = [
		{"role": "system", "content": system_prompt},
		{"role": "user", "content": decorated_intent}
	]
	_local_agent_turn = 0
	_local_agent_max_turns = _get_max_agent_turns()
	_local_agent_endpoint = endpoint
	_local_agent_model = model
	_local_agent_planning_mode = planning_mode
	_agent_planning_mode = planning_mode

	emit_signal("agent_thought", "Starting local agent loop (model: %s)..." % model)
	_local_agent_step()

func _local_agent_step() -> void:
	if _cancel_requested:
		_reset_pending()
		return
	if _local_agent_turn >= _local_agent_max_turns:
		emit_signal("agent_thought", "Reached maximum turns (%d). Finishing." % _local_agent_max_turns)
		_on_net_response(true, JSON.stringify({"message": "Agent completed after reaching max turns.", "commands": []}))
		return

	var tool_defs: Array = []
	if agent_tools and agent_tools.has_method("get_tool_definitions"):
		tool_defs = agent_tools.call("get_tool_definitions")

	net.chat_request(
		_local_agent_endpoint,
		_local_agent_model,
		_local_agent_messages,
		Callable(self, "_on_local_agent_response"),
		tool_defs,
		false
	)

func _on_local_agent_response(ok: bool, raw_text: String) -> void:
	if _cancel_requested:
		_reset_pending()
		return
	if not ok:
		_on_net_response(false, raw_text)
		return

	var outer := JSON.parse_string(raw_text)
	if typeof(outer) != TYPE_DICTIONARY:
		_on_net_response(false, "Invalid JSON from Ollama: " + raw_text.substr(0, 500))
		return

	var od := outer as Dictionary
	var msg: Dictionary = {}
	if od.has("message") and typeof(od["message"]) == TYPE_DICTIONARY:
		msg = od["message"] as Dictionary

	# Append the assistant message to conversation history
	_local_agent_messages.append(msg)

	var content := String(msg.get("content", "")).strip_edges()
	var tool_calls_raw: Variant = msg.get("tool_calls", null)
	var has_tool_calls := (typeof(tool_calls_raw) == TYPE_ARRAY and (tool_calls_raw as Array).size() > 0)

	if has_tool_calls:
		_local_agent_turn += 1
		var tool_calls_arr := tool_calls_raw as Array

		# Show progress
		if content != "":
			emit_signal("agent_thought", content)

		var tool_names: Array = []
		for tc_any in tool_calls_arr:
			if typeof(tc_any) == TYPE_DICTIONARY:
				var tc := tc_any as Dictionary
				var fn: Dictionary = {}
				if tc.has("function") and typeof(tc["function"]) == TYPE_DICTIONARY:
					fn = tc["function"] as Dictionary
				tool_names.append(String(fn.get("name", "unknown")))
		emit_signal("agent_thought", "Step %d — Executing: %s" % [_local_agent_turn, ", ".join(tool_names)])

		# Convert Ollama tool_calls format to our internal format
		var internal_calls: Array = []
		for tc_any in tool_calls_arr:
			if typeof(tc_any) != TYPE_DICTIONARY:
				continue
			var tc := tc_any as Dictionary
			var fn: Dictionary = {}
			if tc.has("function") and typeof(tc["function"]) == TYPE_DICTIONARY:
				fn = tc["function"] as Dictionary
			var fname := String(fn.get("name", "")).strip_edges()
			var fargs: Dictionary = {}
			var args_raw: Variant = fn.get("arguments", {})
			if typeof(args_raw) == TYPE_DICTIONARY:
				fargs = (args_raw as Dictionary).duplicate(true)
			elif typeof(args_raw) == TYPE_STRING:
				var parsed_args := JSON.parse_string(String(args_raw))
				if typeof(parsed_args) == TYPE_DICTIONARY:
					fargs = parsed_args as Dictionary
			internal_calls.append({
				"id": "local_%d_%d" % [_local_agent_turn, internal_calls.size()],
				"name": fname,
				"arguments": fargs,
			})

		# Filter walkthrough in fast mode
		if not _local_agent_planning_mode and not internal_calls.is_empty():
			var filtered_calls: Array = []
			for c in internal_calls:
				if String(c.get("name", "")).strip_edges().to_lower() == "create_walkthrough_file":
					continue
				filtered_calls.append(c)
			if filtered_calls.size() != internal_calls.size():
				emit_signal("agent_thought", "Fast mode: skipping walkthrough generation.")
			internal_calls = filtered_calls

		# Detect plan phase — only pause after task file (plan file alone means still planning)
		var is_plan_phase := false
		for c in internal_calls:
			var tname := String(c.get("name", "")).strip_edges().to_lower()
			if tname == "create_task_file":
				is_plan_phase = true
				break

		# Execute tools
		var tool_results: Array = []
		if not internal_calls.is_empty() and agent_tools and agent_tools.has_method("execute_tool_calls"):
			var results_any: Variant = await agent_tools.call("execute_tool_calls", internal_calls)
			if typeof(results_any) == TYPE_ARRAY:
				tool_results = results_any as Array

		if ctx and ctx.has_method("record_tool_results"):
			ctx.call("record_tool_results", tool_results)

		# Check for walkthrough completion
		var has_walkthrough := false
		for tr_any in tool_results:
			if typeof(tr_any) != TYPE_DICTIONARY:
				continue
			var tr := tr_any as Dictionary
			if String(tr.get("name", "")).strip_edges().to_lower() == "create_walkthrough_file" and not bool(tr.get("is_error", false)):
				has_walkthrough = true
				break
		if has_walkthrough and _local_agent_planning_mode:
			emit_signal("walkthrough_ready", get_walkthrough_markdown(), get_plan_markdown(), get_tasks_markdown())

		# Append tool results as messages in Ollama's expected format
		for tr_any in tool_results:
			if typeof(tr_any) != TYPE_DICTIONARY:
				continue
			var tr := tr_any as Dictionary
			_local_agent_messages.append({
				"role": "tool",
				"content": JSON.stringify(tr.get("result", {}))
			})

		# Plan gate: pause for user approval
		if is_plan_phase:
			_pending_plan_tool_results = tool_results
			if _local_agent_planning_mode:
				emit_signal("plan_review_requested", content)
			else:
				_local_continue_after_plan_gate(true)
			return

		# Continue loop
		_local_agent_step()
	else:
		# No tool calls = model is done
		if content != "":
			emit_signal("agent_thought", content)
		_on_net_response(true, JSON.stringify({"message": content, "commands": []}))


func _decorate_user_intent_for_mode(user_intent: String, planning_mode: bool) -> String:
	if planning_mode:
		var planning_prefix := ""
		planning_prefix += "[Execution Mode: PLANNING]\n"
		planning_prefix += "Strict flow required: user prompt -> implementation plan + task list -> user approval -> execute with tools -> verify and fix errors -> create walkthrough file.\n\n"
		return planning_prefix + user_intent
	var fast_prefix := ""
	fast_prefix += "[Execution Mode: FAST]\n"
	fast_prefix += "Strict flow required: user prompt -> call tools to achieve the goal -> verify and fix errors -> complete.\n"
	fast_prefix += "Do not pause for plan approval in this run.\n"
	fast_prefix += "Do not create a walkthrough file in this run.\n\n"
	return fast_prefix + user_intent

func _execute_request(cfg: AIExecConfig, user_prompt: String, dry_run: bool, always_trust: bool, callback: Callable, planning_mode: bool = EXECUTION_MODE_PLANNING) -> void:
	var allowed := _infer_allowed_from_prompt(user_prompt)
	emit_signal("request_started", cfg.model, user_prompt)

	_pending_t0 = Time.get_ticks_msec()
	_pending_prompt = user_prompt
	_pending_always_trust = always_trust
	_pending_callback = callback
	_pending_provider = cfg.provider.strip_edges().to_lower()
	_cancel_requested = false

	var endpoint_to_use := _decide_endpoint(cfg)
	var cb := Callable(self, "_on_net_response")
	var local_system_prompt := _build_local_provider_prompt(allowed)

	match _pending_provider:
		"dreamairi":
			var context_payload: Dictionary = {}
			if ctx and ctx.has_method("build_server_context"):
				var tmp: Variant = ctx.call("build_server_context")
				if typeof(tmp) == TYPE_DICTIONARY:
					context_payload = tmp
			_sync_compactor_documents()
			var decorated_intent := _decorate_user_intent_for_mode(user_prompt, planning_mode)
			# Use WebSocket if connected, otherwise fall back to HTTP polling
			if _ws_connected:
				_start_ws_agent_loop(cfg, cfg.model, decorated_intent, context_payload, planning_mode)
			else:
				_start_cloud_agent_loop(endpoint_to_use, cfg, cfg.model, decorated_intent, context_payload, dry_run, planning_mode)
		_: # ollama and any future local providers
			var ollama_mode := _get_ollama_mode()
			if ollama_mode == "agent":
				_start_local_agent_loop(endpoint_to_use, cfg.model, user_prompt, planning_mode)
			else:
				# Simple mode: single-turn, structured JSON output
				var simple_prompt := ""
				if ctx and ctx.has_method("build_simple_system_prompt"):
					simple_prompt = str(ctx.call("build_simple_system_prompt", allowed))
				else:
					simple_prompt = local_system_prompt
				var messages_def := [
					{"role": "system", "content": simple_prompt},
					{"role": "user", "content": user_prompt},
				]
				net.chat_request(endpoint_to_use, cfg.model, messages_def, Callable(self, "_on_simple_mode_response"), [], true)

func _start_cloud_agent_loop(
	base_url: String,
	cfg: AIExecConfig,
	model: String,
	user_intent: String,
	context: Dictionary,
	dry_run: bool,
	planning_mode: bool
) -> void:
	_agent_cfg = cfg
	_agent_model = model
	_agent_base_url = base_url
	_agent_context_payload = context.duplicate(true)
	_agent_dry_run = dry_run
	_agent_planning_mode = planning_mode
	_agent_turn_count = 0
	_agent_cumulative_chars = _estimate_payload_chars(_agent_context_payload)
	var sid := _get_session_id_from_store()
	_cloud_agent_turn_request(
		base_url,
		cfg,
		model,
		user_intent,
		context,
		dry_run,
		sid,
		[],
		Callable(self, "_on_agent_turn_response")
	)

func _cloud_agent_turn_request(
	base_url: String,
	cfg: AIExecConfig,
	model: String,
	user_intent: String,
	context: Dictionary,
	dry_run: bool,
	session_id: String,
	tool_results: Array,
	cb: Callable
) -> void:
	var base := base_url.strip_edges()
	base = _normalize_cloud_base_url(base)
	if base == "":
		base = "http://127.0.0.1:8080"
	var url := _build_cloud_agent_turn_url(base)

	var payload := {
		"client_version": "0.9.1",
		"model": model,
		"context": context,
		"dry_run": dry_run,
	}
	if user_intent.strip_edges() != "":
		payload["user_intent"] = user_intent
	if tool_results != null and tool_results.size() > 0:
		payload["tool_results"] = tool_results
	if session_id.strip_edges() != "":
		payload["session_id"] = session_id.strip_edges()

	var idem_seed := user_intent
	if idem_seed.strip_edges() == "" and tool_results != null and tool_results.size() > 0:
		idem_seed = JSON.stringify(tool_results)
	if idem_seed.strip_edges() == "":
		idem_seed = "agent_turn"
	var request_id := _new_idempotency_key(session_id, idem_seed)

	var headers := PackedStringArray([
		"Content-Type: application/json",
		"Idempotency-Key: " + request_id,
	])
	var tok := _get_cloud_bearer_token(cfg, base)
	if tok != "":
		headers.append("Authorization: Bearer " + tok)
	else:
		push_warning("[DreamAiri] DreamAiri Cloud token missing. Set it to 'dev' for local dev or to a real license/JWT.")

	var http := HTTPRequest.new()
	add_child(http)
	_pending_cloud_http = http
	_active_cloud_request_id = request_id
	emit_signal("cloud_request_registered", request_id)
	http.request_completed.connect(Callable(self, "_on_cloud_request_completed").bind(http, cb))
	var err := http.request(url, headers, HTTPClient.METHOD_POST, JSON.stringify(payload))
	if err != OK:
		http.queue_free()
		_pending_cloud_http = null
		cb.call(false, "DreamAiri Cloud request error: %d" % err)

func _on_agent_turn_response(ok: bool, raw_text: String) -> void:
	if _cancel_requested:
		_reset_pending()
		return
	if not ok:
		_on_net_response(false, raw_text)
		return

	var parsed_any := JSON.parse_string(raw_text)
	if typeof(parsed_any) != TYPE_DICTIONARY:
		_on_net_response(false, "DreamAiri Cloud agent returned invalid JSON.")
		return
	var body := parsed_any as Dictionary

	if body.has("meta") and typeof(body["meta"]) == TYPE_DICTIONARY:
		var meta := body["meta"] as Dictionary
		if meta.has("session_id"):
			var sid := String(meta.get("session_id", "")).strip_edges()
			if sid != "":
				_set_session_id_in_store(sid)

	var status := String(body.get("status", "completed")).strip_edges().to_lower()
	var phase := String(body.get("phase", "")).strip_edges().to_lower()
	
	# If the server sent a reasoning message (Chain of Thought), emit it so the UI can show it.
	var msg := String(body.get("message", "")).strip_edges()
	if msg != "":
		emit_signal("agent_thought", msg)

	var has_tool_calls := false
	if body.has("tool_calls") and typeof(body["tool_calls"]) == TYPE_ARRAY:
		has_tool_calls = (body["tool_calls"] as Array).size() > 0

	# Some server variants can pause for approval without returning `status=tool_call`.
	if phase == "plan" and (status == "awaiting_plan_approval" or (status != "tool_call" and not has_tool_calls)):
		_pending_plan_tool_results = []
		if _agent_planning_mode:
			emit_signal("plan_review_requested", msg)
		else:
			_continue_after_plan_gate(true)
		return

	if status != "tool_call" and not has_tool_calls:
		_on_net_response(true, raw_text)
		return

	_agent_turn_count += 1
	var max_turns := _get_max_agent_turns()
	if _agent_turn_count > max_turns:
		_on_net_response(false, "DreamAiri Cloud agent exceeded max tool turns (%d)." % max_turns)
		return

	var calls := _extract_agent_tool_calls(body.get("tool_calls", []))
	var blocked_tool_results: Array = []
	if not _agent_planning_mode and not calls.is_empty():
		var filtered_calls: Array = []
		for c_any in calls:
			if typeof(c_any) != TYPE_DICTIONARY:
				continue
			var c := c_any as Dictionary
			var name := String(c.get("name", "")).strip_edges().to_lower()
			if name == "create_walkthrough_file":
				blocked_tool_results.append({
					"tool_call_id": String(c.get("id", "")),
					"name": "create_walkthrough_file",
					"is_error": false,
					"result": {
						"skipped": true,
						"reason": "Walkthrough generation is planning-mode only.",
					},
				})
				continue
			filtered_calls.append(c)
		if blocked_tool_results.size() > 0:
			emit_signal("agent_thought", "Fast mode: skipping walkthrough generation.")
		calls = filtered_calls

	if calls.is_empty() and blocked_tool_results.is_empty():
		# If the server marked this as plan phase but omitted tool_calls in this turn,
		# still hand off to plan review UI so the user can continue.
		if phase == "plan":
			_pending_plan_tool_results = []
			if _agent_planning_mode:
				emit_signal("plan_review_requested", msg)
			else:
				_continue_after_plan_gate(true)
			return
		_on_net_response(true, raw_text)
		return

	if phase == "":
		for c_any in calls:
			if typeof(c_any) != TYPE_DICTIONARY:
				continue
			var c := c_any as Dictionary
			var name := String(c.get("name", "")).strip_edges().to_lower()
			if name == "create_plan_file" or name == "create_task_file":
				phase = "plan"
				break

	# Emit tool names as thinking progress so the user sees what's being done
	var tool_names: Array = []
	for c_any in calls:
		if typeof(c_any) == TYPE_DICTIONARY:
			var c := c_any as Dictionary
			tool_names.append(String(c.get("name", "unknown")))
	if tool_names.size() > 0:
		var step_label := "Step %d — Executing: %s" % [_agent_turn_count, ", ".join(tool_names)]
		emit_signal("agent_thought", step_label)

	var tool_results: Array = blocked_tool_results.duplicate(true)
	if not calls.is_empty() and agent_tools and agent_tools.has_method("execute_tool_calls"):
		var results_any: Variant = await agent_tools.call("execute_tool_calls", calls)
		if typeof(results_any) == TYPE_ARRAY:
			tool_results.append_array(results_any as Array)
	if calls.size() > 0 and tool_results.size() == blocked_tool_results.size():
		for c_any in calls:
			if typeof(c_any) != TYPE_DICTIONARY:
				continue
			var c := c_any as Dictionary
			tool_results.append({
				"tool_call_id": String(c.get("id", "")),
				"name": String(c.get("name", "")),
				"is_error": true,
				"result": {"error": "tool execution failed or returned no payload"},
			})

	if ctx and ctx.has_method("record_tool_results"):
		ctx.call("record_tool_results", tool_results)
	_sync_compactor_documents()

	var has_walkthrough := false
	for tr_any in tool_results:
		if typeof(tr_any) != TYPE_DICTIONARY:
			continue
		var tr := tr_any as Dictionary
		var tr_name := String(tr.get("name", "")).strip_edges().to_lower()
		if tr_name == "create_walkthrough_file" and not bool(tr.get("is_error", false)):
			if typeof(tr.get("result", {})) == TYPE_DICTIONARY and bool((tr.get("result", {}) as Dictionary).get("skipped", false)):
				continue
			has_walkthrough = true
			break
	if has_walkthrough and _agent_planning_mode:
		emit_signal("walkthrough_ready", get_walkthrough_markdown(), get_plan_markdown(), get_tasks_markdown())

	if _cancel_requested:
		_reset_pending()
		return

	# ── Conductor: pause after PLAN phase for user approval ──
	if phase == "plan":
		# Store the tool results so we can send them when the user approves
		_pending_plan_tool_results = tool_results
		if _agent_planning_mode:
			emit_signal("plan_review_requested", msg)
		else:
			_continue_after_plan_gate(true)
		return

	# ── Check if the server compacted its session history this turn ──
	var server_compacted := false
	if body.has("meta") and typeof(body["meta"]) == TYPE_DICTIONARY:
		server_compacted = bool((body["meta"] as Dictionary).get("compacted", false))
	if server_compacted:
		emit_signal("agent_thought", "[ Context compacted — the server summarized the conversation history to stay within the context window. Earlier turn details may no longer be accessible. ]")

	var sid_next := _get_session_id_from_store()

	# ── DreamAiri path: server owns compaction; do NOT compact client-side ──
	# The backend compacts its own session history and signals via meta.compacted.
	# Client-side compaction is reserved for local (Ollama) paths only.
	var context_for_turn := _agent_context_payload

	_cloud_agent_turn_request(
		_agent_base_url,
		_agent_cfg,
		_agent_model,
		"",
		context_for_turn,
		_agent_dry_run,
		sid_next,
		tool_results,
		Callable(self, "_on_agent_turn_response")
	)

func _extract_agent_tool_calls(raw_calls: Variant) -> Array:
	var out: Array = []
	if typeof(raw_calls) != TYPE_ARRAY:
		return out
	for c_any in raw_calls:
		if typeof(c_any) != TYPE_DICTIONARY:
			continue
		var c := c_any as Dictionary
		var args: Dictionary = {}
		if c.has("arguments") and typeof(c["arguments"]) == TYPE_DICTIONARY:
			args = (c["arguments"] as Dictionary).duplicate(true)
		out.append({
			"id": String(c.get("id", "")).strip_edges(),
			"name": String(c.get("name", "")).strip_edges(),
			"arguments": args,
		})
	return out

func _cloud_plan_request(
	base_url: String,
	cfg: AIExecConfig,
	model: String,
	user_intent: String,
	context: Dictionary,
	allowed: Array,
	dry_run: bool,
	session_id: String,
	cb: Callable
) -> void:
	var base := base_url.strip_edges()
	base = _normalize_cloud_base_url(base)
	if base == "":
		base = "http://127.0.0.1:8080"
	var url := _build_cloud_plan_url(base)

	var payload := {
		"client_version": "0.9.1",
		"model": model,
		"user_intent": user_intent,
		"context": context,
		"allowed_types": allowed,
		"dry_run": dry_run,
	}
	if session_id.strip_edges() != "":
		payload["session_id"] = session_id.strip_edges()
	var request_id := _new_idempotency_key(session_id, user_intent)

	var headers := PackedStringArray([
		"Content-Type: application/json",
		"Idempotency-Key: " + request_id,
	])
	var tok := _get_cloud_bearer_token(cfg, base)
	if tok != "":
		headers.append("Authorization: Bearer " + tok)
	else:
		push_warning("[DreamAiri] DreamAiri Cloud token missing. Set it to 'dev' for local dev or to a real license/JWT.")

	var http := HTTPRequest.new()
	add_child(http)
	_pending_cloud_http = http
	_active_cloud_request_id = request_id
	emit_signal("cloud_request_registered", request_id)
	http.request_completed.connect(Callable(self, "_on_cloud_request_completed").bind(http, cb))
	var err := http.request(url, headers, HTTPClient.METHOD_POST, JSON.stringify(payload))
	if err != OK:
		http.queue_free()
		_pending_cloud_http = null
		cb.call(false, "DreamAiri Cloud request error: %d" % err)

func _on_cloud_request_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray,
	http: HTTPRequest,
	cb: Callable
) -> void:
	if is_instance_valid(http):
		http.queue_free()
	if _pending_cloud_http == http:
		_pending_cloud_http = null
		_active_cloud_request_id = ""
	if _cancel_requested:
		return

	var text := body.get_string_from_utf8()
	var ok := (result == HTTPRequest.RESULT_SUCCESS and response_code >= 200 and response_code < 300)
	cb.call(ok, text)

func _on_net_response(ok: bool, raw_text: String) -> void:
	if _cancel_requested:
		_reset_pending()
		return

	var dt_ms := 0
	if _pending_t0 > 0:
		dt_ms = int(Time.get_ticks_msec() - _pending_t0)
	var size_bytes := raw_text.to_utf8_buffer().size()
	emit_signal("request_finished", ok, dt_ms, size_bytes)

	if not ok:
		if _pending_callback.is_valid():
			_pending_callback.call(null, raw_text, _pending_always_trust)
		_reset_pending()
		return

	var dict: Variant = null
	var parsed_any := JSON.parse_string(raw_text)
	if typeof(parsed_any) == TYPE_DICTIONARY:
		var parsed_dict := parsed_any as Dictionary
		if parsed_dict.has("commands") or parsed_dict.has("status") or parsed_dict.has("message") or parsed_dict.has("tool_calls"):
			dict = parsed_dict
	if dict == null:
		dict = parser.parse_commands(raw_text)

	if typeof(dict) == TYPE_DICTIONARY and (dict as Dictionary).has("meta"):
		var meta: Dictionary = (dict as Dictionary).get("meta", {}) as Dictionary
		if meta.has("session_id"):
			var sid := String(meta.get("session_id", "")).strip_edges()
			if sid != "":
				_set_session_id_in_store(sid)

	if typeof(dict) == TYPE_DICTIONARY:
		var dd := dict as Dictionary
		if ctx and ctx.has_method("record_execution"):
			var cmds_array: Array = []
			if dd.has("commands") and typeof(dd["commands"]) == TYPE_ARRAY:
				cmds_array = dd["commands"]
			ctx.call("record_execution", _pending_prompt, cmds_array, [])
		if _pending_callback.is_valid():
			_pending_callback.call(dd, raw_text, _pending_always_trust)
	else:
		if _pending_callback.is_valid():
			_pending_callback.call(null, raw_text, _pending_always_trust)

	_reset_pending()

func _reset_pending() -> void:
	_pending_t0 = 0
	_pending_prompt = ""
	_pending_always_trust = false
	_pending_callback = Callable()
	_pending_provider = ""
	_pending_cloud_http = null
	_active_cloud_request_id = ""
	_agent_cfg = null
	_agent_model = ""
	_agent_base_url = ""
	_agent_context_payload = {}
	_agent_dry_run = false
	_agent_planning_mode = EXECUTION_MODE_PLANNING
	_agent_turn_count = 0
	_agent_cumulative_chars = 0
	_pending_plan_tool_results = []
	_ws_turn_id = ""
	_ws_turn_count = 0
	_ws_pending_plan_turn_id = ""
	_local_agent_messages = []
	_local_agent_turn = 0
	_local_agent_endpoint = ""
	_local_agent_model = ""
	_local_agent_planning_mode = EXECUTION_MODE_PLANNING

func _notify_cloud_cancel_for_active_request() -> void:
	if _active_cloud_request_id.strip_edges() == "":
		return
	var provider := _pending_provider.strip_edges().to_lower()
	if provider != "dreamairi":
		return

	var cfg := _resolve_config_from_settings()
	if _agent_cfg != null:
		cfg = _agent_cfg
	var base := _agent_base_url.strip_edges()
	if base == "":
		base = _decide_endpoint(cfg).strip_edges()
	base = _normalize_cloud_base_url(base)
	if base == "":
		base = "http://127.0.0.1:8080"

	var url := _build_cloud_cancel_url(base)
	var payload := {"request_id": _active_cloud_request_id}
	var headers := PackedStringArray(["Content-Type: application/json"])
	var tok := _get_cloud_bearer_token(cfg, base)
	if tok != "":
		headers.append("Authorization: Bearer " + tok)

	var http := HTTPRequest.new()
	add_child(http)
	http.request_completed.connect(Callable(self, "_on_cloud_cancel_completed").bind(http))
	var err := http.request(url, headers, HTTPClient.METHOD_POST, JSON.stringify(payload))
	if err != OK:
		http.queue_free()
		push_warning("[DreamAiri] cancel request error: %d" % err)

func _on_cloud_cancel_completed(_result: int, _response_code: int, _headers: PackedStringArray, _body: PackedByteArray, http: HTTPRequest) -> void:
	if is_instance_valid(http):
		http.queue_free()

# ── Conductor: stored state for plan approval ──
var _pending_plan_tool_results: Array = []

func _continue_after_plan_gate(auto_approved: bool) -> void:
	if _agent_cfg == null or _agent_model.strip_edges() == "":
		push_warning("[DreamAiri] continue requested without an active plan session.")
		return
	if _cancel_requested:
		_reset_pending()
		return

	var sid := _get_session_id_from_store()
	var tool_results := _pending_plan_tool_results.duplicate(true)
	_pending_plan_tool_results = []
	_sync_compactor_documents()

	var continue_prompt := "The user has reviewed and approved the implementation plan. Proceed with Phase 2: EXECUTE. Read the plan file first (the user may have edited it), then follow it step by step."
	if auto_approved:
		emit_signal("agent_thought", "Fast mode active: continuing without plan approval.")
		continue_prompt = "Fast mode is active. Continue immediately with EXECUTE and VERIFY. Use tools, validate errors, and fix until stable. Do not create walkthrough output."

	_cloud_agent_turn_request(
		_agent_base_url,
		_agent_cfg,
		_agent_model,
		continue_prompt,
		_agent_context_payload,
		_agent_dry_run,
		sid,
		tool_results,
		Callable(self, "_on_agent_turn_response")
	)

func _local_continue_after_plan_gate(auto_approved: bool) -> void:
	_pending_plan_tool_results = []
	if _cancel_requested:
		_reset_pending()
		return

	var continue_prompt := "The user has reviewed and approved the implementation plan. Proceed with Phase 2: EXECUTE. Read the plan file first (the user may have edited it), then follow it step by step."
	if auto_approved:
		emit_signal("agent_thought", "Fast mode active: continuing without plan approval.")
		continue_prompt = "Fast mode is active. Continue immediately with EXECUTE and VERIFY. Use tools, validate errors, and fix until stable. Do not create walkthrough output."

	_local_agent_messages.append({
		"role": "user",
		"content": continue_prompt,
	})
	_local_agent_step()

func approve_plan_and_continue() -> void:
	if _is_local_agent_active():
		_local_continue_after_plan_gate(false)
	else:
		_continue_after_plan_gate(false)

func _is_local_agent_active() -> bool:
	return _local_agent_endpoint.strip_edges() != "" and _local_agent_messages.size() > 0

func request_plan_revision(edited_plan: String, edited_tasks: String, note: String = "") -> void:
	var plan_md := String(edited_plan)
	var tasks_md := String(edited_tasks)
	var note_text := String(note).strip_edges()
	if ctx and ctx.has_method("set_compactor_documents"):
		ctx.call("set_compactor_documents", get_walkthrough_markdown(), plan_md, tasks_md)

	var prompt := "The user edited the implementation plan and tasks. Stay in PLAN phase."
	prompt += " Review these edits and create a revised implementation plan and revised tasks."
	prompt += " You must call create_plan_file and create_task_file with the updated markdown."
	prompt += " Then stop and ask for approval again. Do not execute project changes yet."

	if note_text != "":
		prompt += "\n\nUser note:\n" + note_text

	if plan_md.strip_edges() != "":
		prompt += "\n\nEdited implementation plan:\n```markdown\n"
		prompt += plan_md
		prompt += "\n```"

	if tasks_md.strip_edges() != "":
		prompt += "\n\nEdited tasks:\n```markdown\n"
		prompt += tasks_md
		prompt += "\n```"

	_pending_plan_tool_results = []

	if _is_local_agent_active():
		_local_agent_messages.append({
			"role": "user",
			"content": prompt,
		})
		_local_agent_step()
	elif _ws_connected:
		var sid := _get_session_id_from_store()
		var context := _agent_context_payload if not _agent_context_payload.is_empty() else {}
		ws_client.send_chat(
			prompt,
			context if not context.is_empty() else null,
			sid,
			_agent_model,
			"",
			false
		)
	else:
		if _agent_cfg == null or _agent_model.strip_edges() == "":
			push_warning("[DreamAiri] request_plan_revision called without an active agent plan session.")
			return
		var sid := _get_session_id_from_store()
		_sync_compactor_documents()
		_cloud_agent_turn_request(
			_agent_base_url,
			_agent_cfg,
			_agent_model,
			prompt,
			_agent_context_payload,
			_agent_dry_run,
			sid,
			[],
			Callable(self, "_on_agent_turn_response")
		)

func get_plan_markdown() -> String:
	if agent_tools and agent_tools.has_method("get_plan_markdown"):
		return String(agent_tools.call("get_plan_markdown"))
	return ""

func get_tasks_markdown() -> String:
	if agent_tools and agent_tools.has_method("get_tasks_markdown"):
		return String(agent_tools.call("get_tasks_markdown"))
	return ""

func get_walkthrough_markdown() -> String:
	if agent_tools and agent_tools.has_method("get_walkthrough_markdown"):
		return String(agent_tools.call("get_walkthrough_markdown"))
	return ""

func set_plan_and_tasks_markdown(plan_markdown: String, tasks_markdown: String) -> bool:
	if not agent_tools:
		return false
	if agent_tools.has_method("set_plan_markdown"):
		agent_tools.call("set_plan_markdown", plan_markdown)
	if agent_tools.has_method("set_tasks_markdown"):
		agent_tools.call("set_tasks_markdown", tasks_markdown)
	return true

func apply_commands_with_raw(spec: Variant, a: Variant = null, b: Variant = null, c: Variant = null, _d: Variant = null) -> void:
	var raw_text: String = ""
	var is_dry_run: bool = false

	if typeof(a) == TYPE_STRING:
		raw_text = String(a)
		if typeof(b) == TYPE_BOOL:
			is_dry_run = bool(b)
	elif typeof(a) == TYPE_BOOL and typeof(b) == TYPE_STRING:
		is_dry_run = bool(a)
		raw_text = String(b)
	elif typeof(a) == TYPE_BOOL and b == null:
		is_dry_run = bool(a)

	if cmds and cmds.has_method("set_raw_context"):
		cmds.call("set_raw_context", raw_text)

	var emitted: Dictionary = {}
	if typeof(spec) == TYPE_DICTIONARY:
		emitted = (spec as Dictionary).duplicate(true)
		_apply_commands_legacy(emitted, is_dry_run)
	emit_signal("commands_ready", emitted, raw_text)

func _apply_commands_legacy(spec: Dictionary, is_dry_run: bool) -> void:
	await cmds.apply_commands(spec, is_dry_run)
	var path := _find_first_edit_script_path(spec)
	force_reload_all_scripts(path)

func apply_commands(spec: Dictionary, is_dry_run: bool) -> void:
	if cmds and cmds.has_method("set_raw_context"):
		cmds.call("set_raw_context", "")
	await cmds.apply_commands(spec, is_dry_run)
	var path := _find_first_edit_script_path(spec)
	force_reload_all_scripts(path)

func _infer_allowed_from_prompt(text: String) -> Array:
	var out: Array = []
	var t := text.strip_edges()
	if t.begins_with("@"):
		var sp := t.split(" ", false, 1)
		if sp.size() >= 1:
			var typ := sp[0].substr(1, sp[0].length() - 1)
			if typ != "":
				out.append(typ)
	return out

func _find_first_edit_script_path(spec: Variant) -> String:
	if typeof(spec) != TYPE_DICTIONARY:
		return ""
	var d := spec as Dictionary
	if not d.has("commands"):
		return ""
	var arr: Array = d.get("commands", []) as Array
	if typeof(arr) != TYPE_ARRAY:
		return ""
	for cmd in arr:
		if typeof(cmd) != TYPE_DICTIONARY:
			continue
		var t := String((cmd as Dictionary).get("type", "")).strip_edges()
		if t == "edit_script" or t == "edit_script_patch" or t == "attach_script":
			return String((cmd as Dictionary).get("path", "")).strip_edges()
	return ""

# ── WebSocket Agent Loop ──

func ensure_ws_connected() -> void:
	## Call this to establish the WebSocket connection using current settings.
	## If already connected, does nothing.
	if _ws_connected:
		return
	var cfg := _resolve_config_from_settings()
	if cfg.provider.strip_edges().to_lower() != "dreamairi":
		return
	var base := _decide_endpoint(cfg).strip_edges()
	base = _normalize_cloud_base_url(base)
	if base == "":
		base = "http://127.0.0.1:8080"
	var tok := _get_cloud_bearer_token(cfg, base)
	ws_client.connect_to_server(base, tok)

func disconnect_ws() -> void:
	ws_client.disconnect_from_server()
	_ws_connected = false

func _start_ws_agent_loop(cfg: AIExecConfig, model: String, user_intent: String, context: Dictionary, planning_mode: bool) -> void:
	_agent_cfg = cfg
	_agent_model = model
	_agent_context_payload = context.duplicate(true)
	_agent_planning_mode = planning_mode
	_ws_turn_count = 0

	var sid := _get_session_id_from_store()
	ws_client.send_chat(
		user_intent,
		context if not context.is_empty() else null,
		sid,
		model,
		"",  # rag_mode
		false  # reset
	)

func _on_ws_connected() -> void:
	_ws_connected = true

func _on_ws_disconnected(code: int, reason: String) -> void:
	_ws_connected = false
	if _state_is_busy():
		_on_net_response(false, "WebSocket disconnected during agent loop (code=%d, reason=%s)" % [code, reason])

func _on_ws_auth_ok(uid: String, t: String, sid: String) -> void:
	if sid.strip_edges() != "":
		_set_session_id_in_store(sid)

func _on_ws_auth_error(error: String) -> void:
	_ws_connected = false
	push_warning("[DreamAiri WS] Auth error: %s" % error)
	emit_signal("agent_thought", "WebSocket auth failed: %s" % error)

func _on_ws_stream_text(turn_id: String, delta: String) -> void:
	_ws_turn_id = turn_id
	emit_signal("agent_thought", delta)

func _on_ws_tool_requests(turn_id: String, tool_calls: Array, message: String) -> void:
	_ws_turn_id = turn_id
	_ws_turn_count += 1

	if message.strip_edges() != "":
		emit_signal("agent_thought", message)

	# Emit tool names as progress
	var tool_names: Array = []
	for c_any in tool_calls:
		if typeof(c_any) == TYPE_DICTIONARY:
			tool_names.append(String((c_any as Dictionary).get("name", "unknown")))
	if tool_names.size() > 0:
		emit_signal("agent_thought", "Step %d — Executing: %s" % [_ws_turn_count, ", ".join(tool_names)])

	# Normalize tool_calls to the format agent_tools expects: [{id, name, arguments}]
	var calls: Array = []
	for c_any in tool_calls:
		if typeof(c_any) != TYPE_DICTIONARY:
			continue
		var c := c_any as Dictionary
		var args: Dictionary = {}
		if c.has("arguments") and typeof(c["arguments"]) == TYPE_DICTIONARY:
			args = (c["arguments"] as Dictionary).duplicate(true)
		calls.append({
			"id": String(c.get("id", "")).strip_edges(),
			"name": String(c.get("name", "")).strip_edges(),
			"arguments": args,
		})

	# Filter walkthrough in fast mode
	var blocked_results: Array = []
	if not _agent_planning_mode:
		var filtered: Array = []
		for c in calls:
			if String(c.get("name", "")).strip_edges().to_lower() == "create_walkthrough_file":
				blocked_results.append({
					"tool_call_id": String(c.get("id", "")),
					"name": "create_walkthrough_file",
					"is_error": false,
					"result": {"skipped": true, "reason": "Walkthrough generation is planning-mode only."},
				})
				continue
			filtered.append(c)
		calls = filtered

	# Execute tools
	var tool_results: Array = blocked_results.duplicate(true)
	if not calls.is_empty() and agent_tools and agent_tools.has_method("execute_tool_calls"):
		var results_any: Variant = await agent_tools.call("execute_tool_calls", calls)
		if typeof(results_any) == TYPE_ARRAY:
			tool_results.append_array(results_any as Array)

	# Fallback for calls that returned nothing
	if calls.size() > 0 and tool_results.size() == blocked_results.size():
		for c in calls:
			tool_results.append({
				"tool_call_id": String(c.get("id", "")),
				"name": String(c.get("name", "")),
				"is_error": true,
				"result": {"error": "tool execution failed or returned no payload"},
			})

	if ctx and ctx.has_method("record_tool_results"):
		ctx.call("record_tool_results", tool_results)
	_sync_compactor_documents()

	# Check for walkthrough
	var has_walkthrough := false
	for tr_any in tool_results:
		if typeof(tr_any) != TYPE_DICTIONARY:
			continue
		var tr := tr_any as Dictionary
		if String(tr.get("name", "")).strip_edges().to_lower() == "create_walkthrough_file" and not bool(tr.get("is_error", false)):
			if typeof(tr.get("result", {})) == TYPE_DICTIONARY and bool((tr.get("result", {}) as Dictionary).get("skipped", false)):
				continue
			has_walkthrough = true
			break
	if has_walkthrough and _agent_planning_mode:
		emit_signal("walkthrough_ready", get_walkthrough_markdown(), get_plan_markdown(), get_tasks_markdown())

	# Send results back to server (plan phase detection is handled server-side in turn_complete)
	ws_client.send_tool_results(turn_id, tool_results)

var _ws_pending_plan_turn_id: String = ""

func _ws_send_continue_after_plan(auto_approved: bool) -> void:
	var continue_prompt := "The user has reviewed and approved the implementation plan. Proceed with Phase 2: EXECUTE. Read the plan file first (the user may have edited it), then follow it step by step."
	if auto_approved:
		emit_signal("agent_thought", "Fast mode active: continuing without plan approval.")
		continue_prompt = "Fast mode is active. Continue immediately with EXECUTE and VERIFY. Use tools, validate errors, and fix until stable. Do not create walkthrough output."

	var sid := _get_session_id_from_store()
	var context := _agent_context_payload if not _agent_context_payload.is_empty() else {}
	ws_client.send_chat(
		continue_prompt,
		context if not context.is_empty() else null,
		sid,
		_agent_model,
		"",
		false
	)

func _on_ws_turn_complete_v2(turn_id: String, message: String, meta: Dictionary, phase: String) -> void:
	_ws_turn_id = ""

	if meta.has("session_id"):
		var sid := String(meta.get("session_id", "")).strip_edges()
		if sid != "":
			_set_session_id_in_store(sid)

	# Plan phase: server paused the loop after conductor tools. Show approval UI.
	if phase.strip_edges().to_lower() == "plan":
		_pending_plan_tool_results = []
		_ws_pending_plan_turn_id = ""
		if _agent_planning_mode:
			emit_signal("plan_review_requested", message)
		else:
			# Fast mode: auto-continue by sending a new chat message
			_ws_send_continue_after_plan(true)
		return

	# Build a response dict compatible with the existing _on_net_response path
	var response := {
		"status": "completed",
		"message": message,
		"meta": meta,
	}
	_on_net_response(true, JSON.stringify(response))

func _on_ws_turn_error(turn_id: String, error: String, code: String) -> void:
	_ws_turn_id = ""
	_on_net_response(false, "DreamAiri Cloud error [%s]: %s" % [code, error])

func _state_is_busy() -> bool:
	return _pending_t0 > 0 or _pending_provider != ""

func ws_approve_plan_and_continue() -> void:
	## Called by UI when user approves the plan (WS, cloud, or local).
	if _is_local_agent_active():
		_local_continue_after_plan_gate(false)
	elif _ws_connected:
		_ws_send_continue_after_plan(false)
	else:
		_continue_after_plan_gate(false)

func ws_cancel_turn() -> void:
	if _ws_turn_id != "":
		ws_client.send_cancel(_ws_turn_id)
		_ws_turn_id = ""

func _on_cmd_validation_ready(report: Dictionary) -> void:
	if ctx and ctx.has_method("set_validation_report"):
		ctx.call("set_validation_report", report)
	emit_signal("validation_report_ready", report)

func force_reload_all_scripts(path: String = "") -> void:
	if _editor_interface == null:
		return
	if path != "" and FileAccess.file_exists(path):
		var res := ResourceLoader.load(path)
		if res != null and res is Script:
			_editor_interface.edit_resource(res)
			return
	if _editor_interface.has_method("get_resource_filesystem"):
		var fs = _editor_interface.call("get_resource_filesystem")
		if fs != null and path != "" and fs.has_method("update_file"):
			fs.call("update_file", path)

func _decide_endpoint(cfg: AIExecConfig) -> String:
	var provider := cfg.provider.strip_edges().to_lower()
	if provider == "openai":
		var base := cfg.base_url.strip_edges()
		if base == "" or base == "https://api.openai.com/v1":
			base = "https://api.openai.com/v1/chat/completions"
		return base
	if provider == "google":
		return cfg.base_url.strip_edges()
	if provider == "openrouter":
		var base_or := cfg.base_url.strip_edges()
		if base_or == "":
			base_or = "https://openrouter.ai/api/v1"
		return base_or
	if provider == "other":
		return cfg.base_url.strip_edges()
	if provider == "dreamairi":
		var base_cloud := _normalize_cloud_base_url(cfg.base_url.strip_edges())
		if base_cloud == "":
			base_cloud = "http://127.0.0.1:8080"
		return base_cloud

	var base_ollama := cfg.base_url.strip_edges()
	if base_ollama == "":
		base_ollama = "http://127.0.0.1:11434"
	if base_ollama.ends_with("/api/chat") or base_ollama.ends_with("/api/generate"):
		return base_ollama
	return base_ollama.rstrip("/") + "/api/chat"
