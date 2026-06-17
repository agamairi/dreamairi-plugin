@tool
extends AcceptDialog
class_name DASettingsDialog

const PORTAL_URL := "https://dreamairi.dev"

var _store := preload("res://addons/DreamAiri/settings_store.gd").new()
var _stats_store := preload("res://addons/DreamAiri/core/stats/dreamairi_stats_store.gd").new()

var provider_dd: OptionButton
var base_url_line: LineEdit
var api_key_line: LineEdit
var api_key_label: Label
var model_dd: OptionButton
var fetch_btn: Button

# Email sign-in UI
var email_line: LineEdit
var otp_line: LineEdit
var signin_btn: Button
var signout_btn: Button
var signin_status_label: Label
var _challenge_id: String = ""

var refresh_cloud_btn: Button
var open_portal_btn: Button
var cloud_status_label: Label
var usage_stats_label: RichTextLabel
var usage_bar: ProgressBar
var usage_pct_label: Label
var usage_countdown_label: Label
var refresh_stats_btn: Button

var ollama_mode_dd: OptionButton
var ollama_mode_row: HBoxContainer
var max_agent_turns_spin: SpinBox

var hint_label: Label
var _is_loading_values: bool = false

var _tab_list: ItemList
var _tab_stack: Array[Control] = []

func _ready() -> void:
	title = "DreamAiri Settings"
	min_size = Vector2(660, 370)
	size = Vector2(660, 370)
	_build_ui()
	_load_values()
	_update_signin_ui()
	if _store.is_signed_in():
		call_deferred("_refresh_cloud_status")
	get_ok_button().text = "Save"
	confirmed.connect(_on_save)

func _build_ui() -> void:
	var root := HSplitContainer.new()
	root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(root)

	# --- Left: tab list ---
	_tab_list = ItemList.new()
	_tab_list.custom_minimum_size = Vector2(75, 0)
	_tab_list.max_text_lines = 2
	_tab_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tab_list.add_item("Account / Provider")
	_tab_list.add_item("Usage & Quotas")
	_tab_list.item_selected.connect(_on_tab_selected)
	root.add_child(_tab_list)

	# --- Right: stacked pages ---
	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(right)

	# Page 0: Account / Provider
	var page0 := _build_provider_page()
	right.add_child(page0)
	_tab_stack.append(page0)

	# Page 1: Usage & Quotas
	var page1 := _build_usage_page()
	right.add_child(page1)
	_tab_stack.append(page1)

	# Default to first tab
	_tab_list.select(0)
	_on_tab_selected(0)

func _on_tab_selected(idx: int) -> void:
	for i in range(_tab_stack.size()):
		_tab_stack[i].visible = (i == idx)

func _build_provider_page() -> VBoxContainer:
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 10)

	# --- Email sign-in row ---
	var signin_row := _make_row(vb, "DreamAiri Account")
	email_line = LineEdit.new()
	email_line.placeholder_text = "your@email.com"
	email_line.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	otp_line = LineEdit.new()
	otp_line.placeholder_text = "6-digit code"
	otp_line.max_length = 6
	otp_line.custom_minimum_size = Vector2(90, 0)
	otp_line.visible = false
	signin_btn = Button.new()
	signin_btn.text = "Sign In"
	signin_btn.pressed.connect(_on_signin_pressed)
	signout_btn = Button.new()
	signout_btn.text = "Sign Out"
	signout_btn.pressed.connect(_on_signout_pressed)
	signout_btn.visible = false
	open_portal_btn = Button.new()
	open_portal_btn.text = "Portal"
	open_portal_btn.pressed.connect(_on_open_portal_pressed)
	signin_status_label = Label.new()
	signin_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD
	signin_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	signin_status_label.add_theme_color_override("font_color", Color(0.6, 0.6, 0.6))
	signin_row[2].add_child(email_line)
	signin_row[2].add_child(otp_line)
	signin_row[2].add_child(signin_btn)
	signin_row[2].add_child(signout_btn)
	signin_row[2].add_child(open_portal_btn)
	vb.add_child(signin_status_label)

	# --- Provider row ---
	var provider_row := _make_row(vb, "Provider")
	provider_dd = OptionButton.new()
	provider_dd.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	provider_dd.add_item("Ollama (Local)");  provider_dd.set_item_metadata(0, "ollama")
	provider_dd.add_item("DreamAiri Cloud"); provider_dd.set_item_metadata(1, "dreamairi")
	provider_dd.item_selected.connect(_on_provider_changed)
	provider_row[2].add_child(provider_dd)

	# --- Base URL row ---
	var base_row := _make_row(vb, "Base URL / Endpoint")
	base_url_line = LineEdit.new()
	base_url_line.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	base_url_line.placeholder_text = "http://127.0.0.1:11434  or  http://127.0.0.1:8080"
	base_row[2].add_child(base_url_line)

	# --- Provider API key row (hidden) ---
	var key_row := _make_row(vb, "Provider API Key")
	api_key_label = key_row[1]
	api_key_label.text = "(not required)"
	api_key_line = LineEdit.new()
	api_key_line.secret = true
	api_key_line.placeholder_text = "(not required)"
	api_key_line.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	api_key_line.visible = false
	api_key_label.visible = false
	key_row[0].visible = false
	key_row[2].add_child(api_key_line)

	# --- Model row ---
	var model_row := _make_row(vb, "Model")
	model_dd = OptionButton.new()
	model_dd.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	fetch_btn = Button.new()
	fetch_btn.text = "Fetch models"
	fetch_btn.pressed.connect(_on_fetch_models_pressed)
	model_row[2].add_child(model_dd)
	model_row[2].add_child(fetch_btn)

	# --- Ollama mode row ---
	var ollama_mode_row_data := _make_row(vb, "Ollama Mode")
	ollama_mode_row = ollama_mode_row_data[0]
	ollama_mode_dd = OptionButton.new()
	ollama_mode_dd.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ollama_mode_dd.add_item("Auto (recommended)"); ollama_mode_dd.set_item_metadata(0, "auto")
	ollama_mode_dd.add_item("Simple (small models)"); ollama_mode_dd.set_item_metadata(1, "simple")
	ollama_mode_dd.add_item("Agent (large models)"); ollama_mode_dd.set_item_metadata(2, "agent")
	ollama_mode_row_data[2].add_child(ollama_mode_dd)

	# --- Max agent turns (moved from UX Preferences) ---
	var turns_row := _make_row(vb, "Max Agent Turns")
	max_agent_turns_spin = SpinBox.new()
	max_agent_turns_spin.min_value = 1
	max_agent_turns_spin.max_value = 200
	max_agent_turns_spin.step = 1
	max_agent_turns_spin.value = 24
	max_agent_turns_spin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	max_agent_turns_spin.tooltip_text = "Maximum number of tool-call turns the AI agent can take per request"
	turns_row[2].add_child(max_agent_turns_spin)

	# --- Hint label ---
	hint_label = Label.new()
	hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD
	hint_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hint_label.add_theme_color_override("font_color", Color(0.6, 0.6, 0.6))
	vb.add_child(hint_label)

	return vb

func _build_usage_page() -> VBoxContainer:
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 10)

	# --- Cloud status ---
	cloud_status_label = Label.new()
	cloud_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD
	cloud_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_child(cloud_status_label)

	refresh_cloud_btn = Button.new()
	refresh_cloud_btn.text = "Refresh Cloud Status"
	refresh_cloud_btn.pressed.connect(_on_refresh_cloud_pressed)
	vb.add_child(refresh_cloud_btn)

	vb.add_child(HSeparator.new())

	# --- Usage stats ---
	usage_stats_label = RichTextLabel.new()
	usage_stats_label.bbcode_enabled = false
	usage_stats_label.selection_enabled = false
	usage_stats_label.scroll_active = false
	usage_stats_label.fit_content = true
	usage_stats_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_child(usage_stats_label)

	# Percentage label
	usage_pct_label = Label.new()
	usage_pct_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_child(usage_pct_label)

	# ProgressBar
	usage_bar = ProgressBar.new()
	usage_bar.min_value = 0.0
	usage_bar.max_value = 1.0
	usage_bar.value = 1.0
	usage_bar.show_percentage = false
	usage_bar.custom_minimum_size = Vector2(0, 18)
	usage_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_child(usage_bar)

	# Countdown label
	usage_countdown_label = Label.new()
	usage_countdown_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_child(usage_countdown_label)

	# --- Refresh button ---
	refresh_stats_btn = Button.new()
	refresh_stats_btn.text = "Refresh Stats"
	refresh_stats_btn.tooltip_text = "Reload last known usage stats and refresh cloud account status."
	refresh_stats_btn.pressed.connect(_on_refresh_stats_pressed)
	vb.add_child(refresh_stats_btn)

	return vb

func _make_row(parent: VBoxContainer, label_text: String) -> Array:
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 8)
	parent.add_child(row)

	var lbl := Label.new()
	lbl.text = label_text
	lbl.custom_minimum_size = Vector2(150, 0)
	row.add_child(lbl)

	var slot := HBoxContainer.new()
	slot.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(slot)

	return [row, lbl, slot]

func _load_values() -> void:
	_is_loading_values = true
	var p := _store.get_provider()
	var idx: int = 0
	for i in range(provider_dd.item_count):
		if str(provider_dd.get_item_metadata(i)) == p:
			idx = i
			break
	provider_dd.select(idx)

	base_url_line.text = _store.get_base_url()
	_load_provider_key(_current_provider_id())

	_update_api_key_visibility(_current_provider_id())
	_set_models([_store.get_model()], true)
	_render_cloud_status(_store.get_cloud_account())
	_load_preferences()
	_load_cached_stats()
	_update_hint()
	_is_loading_values = false

func _load_provider_key(_provider: String) -> void:
	api_key_line.text = ""

func _set_models(models: Array, select_first: bool) -> void:
	model_dd.clear()
	for m in models:
		var s := str(m).strip_edges()
		if s != "":
			model_dd.add_item(s)
	if select_first and model_dd.item_count > 0:
		model_dd.select(0)

func _load_preferences() -> void:
	if max_agent_turns_spin != null:
		max_agent_turns_spin.value = _store.get_max_agent_turns()
	if ollama_mode_dd != null and _store.has_method("get_ollama_mode"):
		var ollama_mode := str(_store.get_ollama_mode()).strip_edges().to_lower()
		var ollama_idx := 0
		for i in range(ollama_mode_dd.item_count):
			if str(ollama_mode_dd.get_item_metadata(i)) == ollama_mode:
				ollama_idx = i
				break
		ollama_mode_dd.select(ollama_idx)

func _load_cached_stats() -> void:
	var stats := _stats_store.load_stats()
	_render_usage_stats(stats)

func set_last_stats(stats: Dictionary) -> void:
	_render_usage_stats(stats)

func _current_provider_id() -> String:
	var i: int = provider_dd.get_selected()
	return str(provider_dd.get_item_metadata(i))

func _api_key_label_for(_provider: String) -> String:
	return "(not required)"

func _on_provider_changed(_i: int) -> void:
	var provider := _current_provider_id()
	if not _is_loading_values:
		_apply_provider_defaults(provider)
	_load_provider_key(provider)
	_update_api_key_visibility(provider)
	_update_hint()

func _default_base_url_for(provider: String) -> String:
	match provider:
		"dreamairi":
			return "http://127.0.0.1:8080"
		_:
			return "http://127.0.0.1:11434"

func _default_models_for(provider: String) -> Array:
	match provider:
		"dreamairi":
			return ["server-default"]
		_:
			return []

func _apply_provider_defaults(provider: String) -> void:
	if base_url_line != null:
		base_url_line.text = _default_base_url_for(provider)
	var defaults := _default_models_for(provider)
	if defaults.is_empty():
		_set_models([_store.get_model()], true)
	else:
		_set_models(defaults, true)

func _update_api_key_visibility(_provider: String) -> void:
	api_key_line.visible = false
	api_key_label.visible = false

func _update_hint() -> void:
	var p := _current_provider_id()
	if ollama_mode_row != null:
		ollama_mode_row.visible = (p == "ollama")
	if p == "ollama":
		hint_label.text = "Ollama runs fully locally on your machine. No internet or sign-in required."
	elif p == "dreamairi":
		if _store.is_signed_in():
			hint_label.text = "DreamAiri Cloud: signed in. Refresh cloud status to see tier and usage."
		else:
			hint_label.text = "DreamAiri Cloud: sign in with your email above to unlock cloud models (free tier included)."
	else:
		hint_label.text = ""

func _on_save() -> void:
	var provider := _current_provider_id()
	_store.set_provider(provider)
	_store.set_base_url(base_url_line.text.strip_edges())

	var sel_model := ""
	if model_dd.item_count > 0 and model_dd.get_selected() >= 0:
		sel_model = model_dd.get_item_text(model_dd.get_selected())
	_store.set_model(sel_model)

	if max_agent_turns_spin != null:
		_store.set_max_agent_turns(int(max_agent_turns_spin.value))
	if ollama_mode_dd != null and ollama_mode_dd.get_selected() >= 0 and _store.has_method("set_ollama_mode"):
		var ollama_mode := str(ollama_mode_dd.get_item_metadata(ollama_mode_dd.get_selected())).strip_edges().to_lower()
		_store.set_ollama_mode(ollama_mode)

	hide()

func _on_open_portal_pressed() -> void:
	OS.shell_open(PORTAL_URL)

# ── Email sign-in flow ──

func _update_signin_ui() -> void:
	var signed_in := _store.is_signed_in()
	if signed_in:
		var account := _store.get_cloud_account()
		var tier_str := str(account.get("tier", "")).strip_edges()
		var email_str := str(account.get("email", "")).strip_edges()
		email_line.visible = false
		otp_line.visible = false
		signin_btn.visible = false
		signout_btn.visible = true
		var parts: Array[String] = ["Signed in"]
		if email_str != "":
			parts[0] = email_str
		if tier_str != "":
			parts.append("%s tier" % tier_str.capitalize())
		signin_status_label.text = "  |  ".join(parts)
	else:
		email_line.visible = true
		otp_line.visible = (_challenge_id != "")
		signin_btn.visible = true
		signout_btn.visible = false
		if _challenge_id != "":
			signin_btn.text = "Verify Code"
			signin_status_label.text = "Check your email for a 6-digit code."
		else:
			signin_btn.text = "Sign In"
			signin_status_label.text = ""

func _on_signin_pressed() -> void:
	if _challenge_id != "":
		_do_verify_otp()
	else:
		_do_start_email()

func _on_signout_pressed() -> void:
	_store.clear_cloud_tokens()
	_store.clear_cloud_account()
	_challenge_id = ""
	_update_signin_ui()
	_update_hint()

func _do_start_email() -> void:
	var email_addr := email_line.text.strip_edges()
	if email_addr == "" or email_addr.find("@") == -1:
		signin_status_label.text = "Enter a valid email address."
		return

	signin_btn.disabled = true
	signin_status_label.text = "Sending code..."

	var base := _cloud_base_url()
	var payload := JSON.stringify({"email": email_addr})
	var res := await _http_json(
		HTTPClient.METHOD_POST,
		base + "/v1/auth/email/start",
		PackedStringArray(["Content-Type: application/json"]),
		payload
	)

	signin_btn.disabled = false

	if not bool(res.get("ok", false)):
		var parsed := res.get("parsed", null)
		if typeof(parsed) == TYPE_DICTIONARY:
			signin_status_label.text = "Failed: %s" % str((parsed as Dictionary).get("error", "unknown"))
		else:
			signin_status_label.text = "Failed (HTTP %d)" % int(res.get("code", 0))
		return

	var parsed := res.get("parsed", null)
	if typeof(parsed) == TYPE_DICTIONARY:
		_challenge_id = str((parsed as Dictionary).get("challenge_id", ""))
	_update_signin_ui()

func _do_verify_otp() -> void:
	var code := otp_line.text.strip_edges()
	if code.length() < 4:
		signin_status_label.text = "Enter the 6-digit code from your email."
		return

	signin_btn.disabled = true
	signin_status_label.text = "Verifying..."

	var base := _cloud_base_url()
	var payload := JSON.stringify({"challenge_id": _challenge_id, "code": code})
	var res := await _http_json(
		HTTPClient.METHOD_POST,
		base + "/v1/auth/email/verify",
		PackedStringArray(["Content-Type: application/json"]),
		payload
	)

	signin_btn.disabled = false

	if not bool(res.get("ok", false)):
		var parsed := res.get("parsed", null)
		if typeof(parsed) == TYPE_DICTIONARY:
			signin_status_label.text = "Failed: %s" % str((parsed as Dictionary).get("error", "unknown"))
		else:
			signin_status_label.text = "Verification failed (HTTP %d)" % int(res.get("code", 0))
		return

	var parsed := res.get("parsed", null)
	if typeof(parsed) != TYPE_DICTIONARY:
		signin_status_label.text = "Invalid server response."
		return

	var d := parsed as Dictionary
	var access := str(d.get("access_token", "")).strip_edges()
	var refresh := str(d.get("refresh_token", "")).strip_edges()
	var exp := int(d.get("expires_in", 0))

	if access == "":
		signin_status_label.text = "Sign in failed: no access token."
		return

	_store.set_cloud_tokens(access, refresh, exp)
	# Store email used to sign in so it persists across sessions
	var _signin_email := email_line.text.strip_edges()
	_store.set_cloud_account({"email": _signin_email})
	_challenge_id = ""
	otp_line.text = ""

	# Fetch account info (merges email with server data)
	await _refresh_cloud_status()
	_update_signin_ui()
	_update_hint()

# ── Cloud status ──

func _cloud_base_url() -> String:
	var base := base_url_line.text.strip_edges()
	if base == "":
		base = "http://127.0.0.1:8080"
	base = base.rstrip("/")
	if base.ends_with("/v1/session/reset"):
		base = base.substr(0, base.length() - String("/v1/session/reset").length())
	elif base.ends_with("/v1/plan"):
		base = base.substr(0, base.length() - String("/v1/plan").length())
	elif base.ends_with("/v1"):
		base = base.substr(0, base.length() - String("/v1").length())
	return base.rstrip("/")

func _http_json(method: int, url: String, headers: PackedStringArray = PackedStringArray(), body: String = "") -> Dictionary:
	var http := HTTPRequest.new()
	add_child(http)
	var err := http.request(url, headers, method, body)
	if err != OK:
		http.queue_free()
		return {
			"ok": false,
			"code": 0,
			"body": "",
			"parsed": null,
		}

	var res = await http.request_completed
	var response_code := int(res[1])
	var body_bytes: PackedByteArray = res[3]
	var body_text := body_bytes.get_string_from_utf8()
	http.queue_free()

	var parsed: Variant = null
	var trimmed := body_text.strip_edges()
	if trimmed.begins_with("{") or trimmed.begins_with("["):
		parsed = JSON.parse_string(body_text)
	return {
		"ok": response_code >= 200 and response_code < 300,
		"code": response_code,
		"body": body_text,
		"parsed": parsed,
	}

func _best_cloud_bearer() -> String:
	if _store.has_method("has_valid_cloud_access_token") and bool(_store.call("has_valid_cloud_access_token")):
		if _store.has_method("get_cloud_access_token"):
			var access := str(_store.call("get_cloud_access_token")).strip_edges()
			if access != "":
				return access
	return ""

func _refresh_cloud_access_token(base: String) -> bool:
	if not _store.has_method("get_cloud_refresh_token"):
		return false
	var refresh := str(_store.call("get_cloud_refresh_token")).strip_edges()
	if refresh == "":
		return false

	var payload := JSON.stringify({"refresh_token": refresh})
	var res := await _http_json(
		HTTPClient.METHOD_POST,
		base + "/v1/auth/refresh",
		PackedStringArray(["Content-Type: application/json"]),
		payload
	)
	if not bool(res.get("ok", false)):
		return false

	var parsed := res.get("parsed", null)
	if typeof(parsed) != TYPE_DICTIONARY:
		return false
	var d := parsed as Dictionary
	var access := str(d.get("access_token", "")).strip_edges()
	var new_refresh := str(d.get("refresh_token", "")).strip_edges()
	var exp := int(d.get("expires_in", 0))
	if access == "":
		return false
	if new_refresh == "":
		new_refresh = refresh
	_store.set_cloud_tokens(access, new_refresh, exp)
	return true

func _on_refresh_cloud_pressed() -> void:
	await _refresh_cloud_status()

func _on_refresh_stats_pressed() -> void:
	_load_cached_stats()
	if _current_provider_id() == "dreamairi":
		await _refresh_cloud_status()

func _refresh_cloud_status() -> void:
	var base := _cloud_base_url()
	var bearer := _best_cloud_bearer()
	if bearer == "":
		cloud_status_label.text = "Sign in to load cloud status."
		return

	var headers := PackedStringArray(["Authorization: Bearer " + bearer])
	var res := await _http_json(HTTPClient.METHOD_GET, base + "/v1/me", headers, "")

	if int(res.get("code", 0)) == 401 and await _refresh_cloud_access_token(base):
		var bearer2 := _best_cloud_bearer()
		res = await _http_json(
			HTTPClient.METHOD_GET,
			base + "/v1/me",
			PackedStringArray(["Authorization: Bearer " + bearer2]),
			""
		)

	if not bool(res.get("ok", false)):
		var parsed_fail := res.get("parsed", null)
		if typeof(parsed_fail) == TYPE_DICTIONARY:
			cloud_status_label.text = "Cloud status failed: %s" % str((parsed_fail as Dictionary).get("error", "unknown_error"))
		else:
			cloud_status_label.text = "Cloud status failed (HTTP %d)." % int(res.get("code", 0))
		return

	var parsed := res.get("parsed", null)
	if typeof(parsed) != TYPE_DICTIONARY:
		cloud_status_label.text = "Cloud status failed: invalid server response."
		return

	var d := parsed as Dictionary
	_store.set_cloud_account(d)
	_render_cloud_status(d)


func _render_usage_stats(stats: Dictionary) -> void:
	if usage_stats_label == null:
		return
	if stats.is_empty():
		usage_stats_label.text = "No usage snapshot yet."
		if usage_pct_label != null:
			usage_pct_label.text = ""
		if usage_bar != null:
			usage_bar.value = 1.0
		if usage_countdown_label != null:
			usage_countdown_label.text = ""
		return

	var tier := String(stats.get("tier", "")).strip_edges()
	usage_stats_label.text = "Tier: %s" % tier.capitalize() if tier != "" else ""

	var remaining := 1.0
	var renews_at := ""
	var low := false

	var ui_usage := stats.get("ui_usage", {}) as Dictionary
	if not ui_usage.is_empty():
		remaining = float(ui_usage.get("remaining_ratio", 1.0))
		renews_at = String(ui_usage.get("renews_at", "")).strip_edges()
		low = bool(ui_usage.get("low_usage", false))
	else:
		var usage := stats.get("usage", {}) as Dictionary
		if not usage.is_empty():
			var req_used := int(usage.get("requests_used", usage.get("requests_used_30d", 0)))
			var req_limit := int(usage.get("requests_limit", usage.get("requests_limit_30d", 0)))
			if req_limit > 0:
				remaining = 1.0 - clampf(float(req_used) / float(req_limit), 0.0, 1.0)
				low = remaining < 0.2

	if usage_bar != null:
		usage_bar.value = remaining
	if usage_pct_label != null:
		var pct := int(remaining * 100)
		var suffix := " — Get More" if low else ""
		usage_pct_label.text = "%d%% remaining%s" % [pct, suffix]
	if usage_countdown_label != null:
		usage_countdown_label.text = "Resets: %s" % _format_countdown(renews_at) if renews_at != "" else ""

func _format_countdown(renews_at: String) -> String:
	if renews_at.strip_edges() == "":
		return ""
	var end_unix := Time.get_unix_time_from_datetime_string(renews_at.replace("T", " ").substr(0, 19))
	var now_unix := Time.get_unix_time_from_system()
	var diff := int(end_unix - now_unix)
	if diff <= 0:
		return "Resetting soon"
	var days := diff / 86400
	var hours := (diff % 86400) / 3600
	var mins := (diff % 3600) / 60
	if days > 0:
		return "%dd %dh" % [days, hours]
	if hours > 0:
		return "%dh %dm" % [hours, mins]
	return "%dm" % mins

func _render_cloud_status(data: Dictionary) -> void:
	if data.is_empty():
		cloud_status_label.text = "Sign in to load cloud status."
		return

	var tier := str(data.get("tier", "unknown")).strip_edges()
	if tier == "":
		tier = "unknown"
	var ui_usage := data.get("ui_usage", {}) as Dictionary
	var remaining := float(ui_usage.get("remaining_ratio", 1.0))
	var renews_at := String(ui_usage.get("renews_at", "")).strip_edges()
	var pct := int(remaining * 100)
	var lines: Array[String] = []
	var tier_line := "Tier: %s  |  30d: %d%% remaining" % [tier.capitalize(), pct]
	if renews_at != "":
		tier_line += "  |  renews %s" % _format_countdown(renews_at)
	lines.append(tier_line)

	var session := data.get("session", {}) as Dictionary
	if not session.is_empty():
		var s_pct := int(float(session.get("remaining_ratio", 1.0)) * 100)
		var s_hours := int(session.get("window_hours", 5))
		var s_reset := String(session.get("reset_at", "")).strip_edges()
		var s_line := "Session (%dh): %d%% left" % [s_hours, s_pct]
		if s_reset != "":
			s_line += "  |  %s" % _format_reset_clock(s_reset)
		lines.append(s_line)

	var week := data.get("week", {}) as Dictionary
	if not week.is_empty():
		var w_pct := int(float(week.get("remaining_ratio", 1.0)) * 100)
		var w_reset := String(week.get("reset_at", "")).strip_edges()
		var w_line := "Week (7d): %d%% left" % w_pct
		if w_reset != "":
			w_line += "  |  %s" % _format_reset_clock(w_reset)
		lines.append(w_line)

	cloud_status_label.text = "\n".join(lines)

# Human-friendly "Resets at 3:42 PM (in 2h 15m)" hint from UTC RFC3339.
func _format_reset_clock(reset_at: String) -> String:
	if reset_at.strip_edges() == "":
		return ""
	var reset_utc := Time.get_unix_time_from_datetime_string(reset_at.replace("T", " ").substr(0, 19))
	if reset_utc <= 0:
		return ""
	var now_utc := Time.get_unix_time_from_system()
	var diff := int(reset_utc - now_utc)
	if diff <= 0:
		return "Ready to retry"
	var local_bias := int(Time.get_time_zone_from_system().get("bias", 0)) * 60
	var local_unix := int(reset_utc) + local_bias
	var dt := Time.get_datetime_dict_from_unix_time(local_unix)
	var hour_24 := int(dt.get("hour", 0))
	var minute := int(dt.get("minute", 0))
	var am_pm := "AM"
	var hour_12 := hour_24
	if hour_24 == 0:
		hour_12 = 12
	elif hour_24 == 12:
		am_pm = "PM"
	elif hour_24 > 12:
		hour_12 = hour_24 - 12
		am_pm = "PM"
	var clock := "%d:%02d %s" % [hour_12, minute, am_pm]
	var days := diff / 86400
	var hours := (diff % 86400) / 3600
	var mins := (diff % 3600) / 60
	var rel: String
	if days > 0:
		rel = "in %dd %dh" % [days, hours]
	elif hours > 0:
		rel = "in %dh %dm" % [hours, mins]
	else:
		rel = "in %dm" % mins
	return "Resets at %s (%s)" % [clock, rel]

# Fetch models (in-dialog)
func _on_fetch_models_pressed() -> void:
	var provider := _current_provider_id()
	if provider == "ollama":
		_fetch_ollama_models()
	elif provider == "dreamairi":
		_set_models(["server-default"], false)
	else:
		_set_models([], false)

func _fetch_ollama_models() -> void:
	var base := base_url_line.text.strip_edges()
	if base == "":
		_set_models([], false)
		return

	var url := base.rstrip("/") + "/api/tags"
	var http := HTTPRequest.new()
	add_child(http)

	var err := http.request(url)
	if err != OK:
		http.queue_free()
		_set_models([], false)
		return

	var res = await http.request_completed
	var body_bytes: PackedByteArray = res[3]
	var body: String = body_bytes.get_string_from_utf8()
	http.queue_free()

	var out: Array = []
	var parsed := JSON.parse_string(body)
	if typeof(parsed) == TYPE_DICTIONARY and parsed.has("models") and parsed["models"] is Array:
		for m in parsed["models"]:
			if typeof(m) == TYPE_DICTIONARY and m.has("name"):
				out.append(str(m["name"]))

	out.sort()
	_set_models(out, false)
