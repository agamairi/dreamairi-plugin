@tool
extends Node

## WebSocket client for DreamAiri server-orchestrated agentic loop.
## Connects to the server via WebSocket, handles auth, dispatches tool_requests
## to agent_tools, sends tool_results back, and relays stream/turn events.

signal connected()
signal disconnected(code: int, reason: String)
signal auth_ok(user_id: String, tier: String, session_id: String)
signal auth_error(error: String)
signal tool_requests_received(turn_id: String, tool_calls: Array, message: String)
signal stream_text_received(turn_id: String, delta: String)
signal turn_complete(turn_id: String, message: String, meta: Dictionary, phase: String)
signal turn_error(turn_id: String, error: String, code: String)
signal ping_received()

enum State { DISCONNECTED, CONNECTING, AUTHENTICATING, READY, BUSY }

var _ws: WebSocketPeer = null
var _state: int = State.DISCONNECTED
var _url: String = ""
var _token: String = ""
var _reconnect_delay: float = 1.0
var _max_reconnect_delay: float = 30.0
var _reconnect_timer: Timer = null
var _auto_reconnect: bool = true
var _ping_timer: Timer = null

var user_id: String = ""
var tier: String = ""
var session_id: String = ""


func _ready() -> void:
	_reconnect_timer = Timer.new()
	_reconnect_timer.one_shot = true
	_reconnect_timer.timeout.connect(_attempt_connect)
	add_child(_reconnect_timer)

	_ping_timer = Timer.new()
	_ping_timer.one_shot = false
	_ping_timer.wait_time = 25.0  # slightly less than server's 30s
	_ping_timer.timeout.connect(_send_pong_keepalive)
	add_child(_ping_timer)


func _process(_delta: float) -> void:
	if _ws == null:
		return

	_ws.poll()

	var ws_state := _ws.get_ready_state()
	match ws_state:
		WebSocketPeer.STATE_OPEN:
			if _state == State.CONNECTING:
				_state = State.AUTHENTICATING
				_send_auth()
			while _ws.get_available_packet_count() > 0:
				var pkt := _ws.get_packet()
				_on_data(pkt.get_string_from_utf8())
		WebSocketPeer.STATE_CLOSING:
			pass
		WebSocketPeer.STATE_CLOSED:
			var code := _ws.get_close_code()
			var reason := _ws.get_close_reason()
			_on_closed(code, reason)


func connect_to_server(base_url: String, token: String) -> void:
	_token = token.strip_edges()

	# Convert http(s) base URL to ws(s) URL
	var base := base_url.strip_edges().rstrip("/")
	if base == "":
		base = "http://127.0.0.1:8080"

	# Strip any path suffixes to get just the host
	for suffix in ["/v1/agent/turn", "/v1/session/reset", "/v1/plan", "/v1"]:
		if base.ends_with(suffix):
			base = base.substr(0, base.length() - suffix.length())
			break
	base = base.rstrip("/")

	if base.begins_with("https://"):
		base = "wss://" + base.substr(8)
	elif base.begins_with("http://"):
		base = "ws://" + base.substr(7)
	elif not base.begins_with("ws://") and not base.begins_with("wss://"):
		base = "ws://" + base

	# Authenticate with the first-frame "auth" message (see _send_auth), not a
	# ?token= query param. Query strings leak into proxy/CDN/Cloud Run access
	# logs; the bearer token must not appear in a URL.
	_url = base + "/v1/ws"
	_reconnect_delay = 1.0
	# Re-enable auto-reconnect: a prior auth_error or manual disconnect may have
	# disabled it, and an explicit connect() is a fresh intent to stay connected.
	_auto_reconnect = true
	_attempt_connect()


func disconnect_from_server() -> void:
	_auto_reconnect = false
	_reconnect_timer.stop()
	_ping_timer.stop()
	if _ws != null:
		_ws.close(1000, "client disconnect")
		# Let _process handle the STATE_CLOSED transition
	_state = State.DISCONNECTED


func is_connected_to_server() -> bool:
	return _state == State.READY or _state == State.BUSY


func send_chat(user_intent: String, context: Variant = null, session_id_override: String = "", model: String = "", rag_mode: String = "", reset: bool = false) -> void:
	if _state != State.READY:
		push_warning("[DreamAiri WS] Cannot send chat: not connected/ready (state=%d)" % _state)
		return

	var payload := {"user_intent": user_intent}
	if session_id_override.strip_edges() != "":
		payload["session_id"] = session_id_override.strip_edges()
	if context != null:
		payload["context"] = context
	if model.strip_edges() != "":
		payload["model"] = model.strip_edges()
	if rag_mode.strip_edges() != "":
		payload["rag_mode"] = rag_mode.strip_edges()
	if reset:
		payload["reset"] = true

	_state = State.BUSY
	_send_envelope("chat", payload)


func send_tool_results(turn_id: String, results: Array) -> void:
	_send_envelope("tool_results", {
		"turn_id": turn_id,
		"results": results,
	})


func send_cancel(turn_id: String) -> void:
	_send_envelope("cancel", {"turn_id": turn_id})


# ── Internal ──

func _attempt_connect() -> void:
	if _ws != null:
		_ws.close(1000, "reconnecting")
	_ws = WebSocketPeer.new()
	_state = State.CONNECTING
	var err := _ws.connect_to_url(_url)
	if err != OK:
		push_warning("[DreamAiri WS] connect_to_url failed: %d" % err)
		_schedule_reconnect()


func _send_auth() -> void:
	_send_envelope("auth", {"token": _token})


func _send_envelope(type: String, payload: Dictionary) -> void:
	if _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		push_warning("[DreamAiri WS] Cannot send: socket not open")
		return
	var envelope := {"type": type, "payload": payload}
	_ws.send_text(JSON.stringify(envelope))


func _on_data(text: String) -> void:
	var parsed := JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("[DreamAiri WS] Non-JSON message: %s" % text.substr(0, 200))
		return

	var envelope := parsed as Dictionary
	var msg_type := String(envelope.get("type", "")).strip_edges()
	var payload: Dictionary = {}
	if envelope.has("payload") and typeof(envelope["payload"]) == TYPE_DICTIONARY:
		payload = envelope["payload"] as Dictionary

	match msg_type:
		"auth_ok":
			user_id = String(payload.get("user_id", ""))
			tier = String(payload.get("tier", ""))
			session_id = String(payload.get("session_id", ""))
			_state = State.READY
			_reconnect_delay = 1.0
			_ping_timer.start()
			emit_signal("auth_ok", user_id, tier, session_id)
			emit_signal("connected")

		"auth_error":
			var err_msg := String(payload.get("error", "authentication failed"))
			_auto_reconnect = false
			emit_signal("auth_error", err_msg)

		"tool_requests":
			var turn_id := String(payload.get("turn_id", ""))
			var tool_calls: Array = []
			if payload.has("tool_calls") and typeof(payload["tool_calls"]) == TYPE_ARRAY:
				tool_calls = payload["tool_calls"] as Array
			var message := String(payload.get("message", ""))
			emit_signal("tool_requests_received", turn_id, tool_calls, message)

		"stream_text":
			var turn_id := String(payload.get("turn_id", ""))
			var delta := String(payload.get("delta", ""))
			emit_signal("stream_text_received", turn_id, delta)

		"turn_complete":
			var turn_id := String(payload.get("turn_id", ""))
			var message := String(payload.get("message", ""))
			var phase := String(payload.get("phase", ""))
			var meta: Dictionary = {}
			if payload.has("meta") and typeof(payload["meta"]) == TYPE_DICTIONARY:
				meta = payload["meta"] as Dictionary
			_state = State.READY
			emit_signal("turn_complete", turn_id, message, meta, phase)

		"turn_error":
			var turn_id := String(payload.get("turn_id", ""))
			var error := String(payload.get("error", "unknown error"))
			var code := String(payload.get("code", ""))
			_state = State.READY
			emit_signal("turn_error", turn_id, error, code)

		"ping":
			_send_envelope("pong", {})
			emit_signal("ping_received")

		_:
			push_warning("[DreamAiri WS] Unknown message type: %s" % msg_type)


func _on_closed(code: int, reason: String) -> void:
	_state = State.DISCONNECTED
	_ws = null
	_ping_timer.stop()
	emit_signal("disconnected", code, reason)

	# Reconnect on any unexpected close, including drops during CONNECTING/
	# AUTHENTICATING (server restart, transient network, server still booting).
	# Skip only normal client closes (1000) and auth rejections (1008), which
	# would just fail again the same way.
	if _auto_reconnect and code != 1000 and code != 1008:
		_schedule_reconnect()


func _schedule_reconnect() -> void:
	if not _auto_reconnect:
		return
	_reconnect_timer.wait_time = _reconnect_delay
	_reconnect_timer.start()
	_reconnect_delay = min(_reconnect_delay * 2.0, _max_reconnect_delay)


func _send_pong_keepalive() -> void:
	if _ws != null and _ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		_send_envelope("pong", {})
