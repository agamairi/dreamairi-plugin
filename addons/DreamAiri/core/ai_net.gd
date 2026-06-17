@tool
extends Node

const DEFAULT_ENDPOINT := "http://127.0.0.1:11434/api/chat"

# ---- Pool & Queue ----
const POOL_SIZE := 3
const RETRY_ON := { 408: true, 429: true, 500: true, 502: true, 503: true, 504: true }

class Pending:
	var url: String
	var headers: PackedStringArray
	var method: int
	var body: String
	var callback: Callable
	var tries: int
	var with_status: bool

	func _init(_url, _headers, _method, _body, _cb, _tries := 0, _with_status := false):
		url = _url
		headers = _headers
		method = _method
		body = _body
		callback = _cb
		tries = _tries
		with_status = _with_status

# Per-request timeout (seconds). Without this a hung upstream never fires
# request_completed, so the pool slot is never returned and the pool eventually
# deadlocks. Generous default to accommodate slow local models.
var request_timeout: float = 300.0

var _pool: Array[HTTPRequest] = []
var _free: Array[HTTPRequest] = []
var _queue: Array[Pending] = []

func _ready() -> void:
	for i in POOL_SIZE:
		var http := HTTPRequest.new()
		add_child(http)
		http.timeout = request_timeout
		http.request_completed.connect(_on_request_completed.bind(http))
		_pool.append(http)
		_free.append(http)

# set_request_timeout updates the timeout on all pooled requests.
func set_request_timeout(seconds: float) -> void:
	request_timeout = max(0.0, seconds)
	for http in _pool:
		if http != null:
			http.timeout = request_timeout

func _on_request_completed(result: int, response_code: int, headers: PackedStringArray, body_bytes: PackedByteArray, http: HTTPRequest) -> void:
	var p: Pending = http.get_meta("p")
	http.set_meta("p", null)
	if not _free.has(http):
		_free.append(http)

	var body_text := body_bytes.get_string_from_utf8()
	var ok := (response_code >= 200 and response_code < 300)

	var should_retry := false
	if not ok:
		if result != HTTPRequest.RESULT_SUCCESS:
			should_retry = true
		elif RETRY_ON.has(response_code):
			should_retry = true

	if should_retry and p != null and p.tries < 1:
		p.tries += 1
		_queue.push_front(p)
		_try_dequeue()
		return

	if p != null and p.callback.is_valid():
		if p.with_status:
			p.callback.call(ok, body_text, response_code)
		else:
			p.callback.call(ok, body_text)

	_try_dequeue()

func _acquire() -> HTTPRequest:
	if _free.size() > 0:
		return _free.pop_back()
	return null

func _try_dequeue() -> void:
	while _queue.size() > 0 and _free.size() > 0:
		var p := _queue.pop_front()
		var http := _acquire()
		if http == null:
			_queue.push_front(p)
			return
		http.set_meta("p", p)
		http.request(p.url, p.headers, p.method, p.body)

# ---- Public API ----

# Ollama / OpenAI / "other" OpenAI-compatible chat (model + messages)
# Optional: tools array for Ollama tool-calling, force_json to add "format":"json"
func chat_request(endpoint: String, model: String, messages: Array, callback: Callable, tools: Array = [], force_json: bool = false) -> void:
	var body := {
		"model": model,
		"messages": messages,
		"stream": false
	}
	if tools.size() > 0:
		body["tools"] = tools
	if force_json:
		body["format"] = "json"
	var url := endpoint if endpoint != "" else DEFAULT_ENDPOINT
	var headers := PackedStringArray(["Content-Type: application/json"])

	var http := _acquire()
	var p := Pending.new(url, headers, HTTPClient.METHOD_POST, JSON.stringify(body), callback, 0, false)
	if http == null:
		_queue.append(p)
		return
	http.set_meta("p", p)
	http.request(p.url, p.headers, p.method, p.body)

func cancel_all_requests() -> void:
	_queue.clear()
	for http in _pool:
		if http == null:
			continue
		if http.has_method("cancel_request"):
			http.call("cancel_request")
		http.set_meta("p", null)
		if not _free.has(http):
			_free.append(http)

# Gemini / Google Generative Language API: generateContent
func chat_request_gemini(endpoint: String, model: String, messages: Array, callback: Callable) -> void:
	var contents: Array = []

	for m in messages:
		if typeof(m) != TYPE_DICTIONARY:
			continue
		if not m.has("role") or not m.has("content"):
			continue

		var role := String(m["role"])
		var text := String(m["content"])

		var gem_role := "user"
		if role == "assistant":
			gem_role = "model"
		else:
			gem_role = "user"

		contents.append({
			"role": gem_role,
			"parts": [
				{"text": text}
			]
		})

	var body := {
		"contents": contents
	}

	var url := endpoint
	if url == "":
		url = "https://generativelanguage.googleapis.com/v1beta/models/%s:generateContent" % model

	var headers := PackedStringArray(["Content-Type: application/json"])

	var http := _acquire()
	var p := Pending.new(url, headers, HTTPClient.METHOD_POST, JSON.stringify(body), callback, 0, false)
	if http == null:
		_queue.append(p)
		return
	http.set_meta("p", p)
	http.request(p.url, p.headers, p.method, p.body)

# OpenRouter: OpenAI-compatible chat completions API
func chat_request_openrouter(endpoint: String, model: String, messages: Array, api_key: String, callback: Callable) -> void:
	var body := {
		"model": model,
		"messages": messages,
		"stream": false
	}

	# Treat 'endpoint' as a base URL and normalize to the chat completions endpoint.
	var base := endpoint.strip_edges()
	if base == "":
		base = "https://openrouter.ai/api/v1"

	base = base.rstrip("/")

	# If user gave just the root domain, e.g. https://openrouter.ai
	if base == "https://openrouter.ai":
		base += "/api/v1"

	# If user gave /api or /api/v1, append /chat/completions
	if base.ends_with("/api"):
		base += "/v1/chat/completions"
	elif base.ends_with("/api/v1"):
		base += "/chat/completions"
	elif not base.ends_with("/chat/completions"):
		# As a fallback, assume they meant the root API and need /chat/completions
		base += "/chat/completions"

	var url := base

	var headers := PackedStringArray([
		"Content-Type: application/json",
		"Authorization: Bearer " + api_key,
		"HTTP-Referer: https://dreamairi.dev",
		"X-Title: DreamAiri Godot Plugin"
	])

	var http := _acquire()
	var p := Pending.new(url, headers, HTTPClient.METHOD_POST, JSON.stringify(body), callback, 0, false)
	if http == null:
		_queue.append(p)
		return

	http.set_meta("p", p)
	http.request(p.url, p.headers, p.method, p.body)

# Generic OpenAI-compatible chat completions API
func chat_request_openai_compat(endpoint: String, model: String, messages: Array, api_key: String, callback: Callable) -> void:
	var body := {
		"model": model,
		"messages": messages,
		"stream": false
	}

	var base := endpoint.strip_edges()
	if base == "":
		base = "https://api.openai.com/v1"
	base = base.rstrip("/")

	if base == "https://api.openai.com":
		base += "/v1"

	if base.ends_with("/v1"):
		base += "/chat/completions"
	elif not base.ends_with("/chat/completions"):
		base += "/chat/completions"

	var headers := PackedStringArray([
		"Content-Type: application/json",
	])
	if api_key.strip_edges() != "":
		headers.append("Authorization: Bearer " + api_key.strip_edges())

	var http := _acquire()
	var p := Pending.new(base, headers, HTTPClient.METHOD_POST, JSON.stringify(body), callback, 0, false)
	if http == null:
		_queue.append(p)
		return

	http.set_meta("p", p)
	http.request(p.url, p.headers, p.method, p.body)

# Generic JSON request (used by model_manager, etc.)
func request_json(
		url: String,
		method: int = HTTPClient.METHOD_GET,
		body: String = "",
		headers: PackedStringArray = PackedStringArray(),
		callback: Callable = Callable()
	) -> void:
	var hh := headers
	if hh.is_empty():
		hh = PackedStringArray(["Accept: application/json"])
	var http := _acquire()
	var p := Pending.new(url, hh, method, body, callback, 0, true)
	if http == null:
		_queue.append(p)
		return
	http.set_meta("p", p)
	http.request(p.url, p.headers, p.method, p.body)
