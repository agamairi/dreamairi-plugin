@tool
extends Node
class_name DASettingsStore

# Per-project settings (stored in ProjectSettings)
const PS_ROOT := "project/dreamairi"
# "ollama" | "openai" | "google" | "openrouter" | "dreamairi" | "other"
const PS_PROVIDER := PS_ROOT + "/provider"
const PS_BASE_URL := PS_ROOT + "/base_url"
const PS_MODEL    := PS_ROOT + "/model"

# Per-user (local) secrets in user://
const KEYS_PATH := "user://dreamairi_keys.cfg"
const KEYS_SECTION := "keys"
const KEY_OPENAI := "openai_api_key"
const KEY_GOOGLE := "google_api_key"
const KEY_OPENROUTER := "openrouter_api_key"
const KEY_DREEMAIRI_LICENSE := "dreamairi_license_key"
const KEY_OTHER := "other_api_key"
const KEY_CLOUD_ACCESS_TOKEN := "cloud_access_token"
const KEY_CLOUD_REFRESH_TOKEN := "cloud_refresh_token"
const KEY_CLOUD_ACCESS_EXPIRY_UNIX := "cloud_access_expiry_unix"
const KEY_CLOUD_ACCOUNT := "cloud_account"
const KEY_PREF_DEFAULT_VIEW := "pref_default_view"
const KEY_PREF_AUTO_OPEN_ADV_ON_ERROR := "pref_auto_open_advanced_on_error"
const KEY_PREF_COMPACT_MODE := "pref_compact_mode"
const KEY_PREF_EXECUTION_MODE := "pref_execution_mode"
const KEY_PREF_LARGE_TEXT := "pref_large_text"
const KEY_PREF_MAX_AGENT_TURNS := "pref_max_agent_turns"
const KEY_PREF_AUTO_COMPACT_THRESHOLD := "pref_auto_compact_threshold"
const KEY_PREF_OLLAMA_MODE := "pref_ollama_mode"

# NEW: session id storage (per-user, local)
const KEY_SESSION_ID := "session_id"

signal changed()

static func _ensure_defaults() -> void:
	if not ProjectSettings.has_setting(PS_PROVIDER):
		ProjectSettings.set_setting(PS_PROVIDER, "ollama")
	if not ProjectSettings.has_setting(PS_BASE_URL):
		ProjectSettings.set_setting(PS_BASE_URL, "http://127.0.0.1:11434")
	if not ProjectSettings.has_setting(PS_MODEL):
		ProjectSettings.set_setting(PS_MODEL, "")
	ProjectSettings.save()

	# Ensure keys file exists
	var cf := ConfigFile.new()
	var err := cf.load(KEYS_PATH)
	if err != OK:
		# create fresh
		cf.set_value(KEYS_SECTION, KEY_OPENAI, "")
		cf.set_value(KEYS_SECTION, KEY_GOOGLE, "")
		cf.set_value(KEYS_SECTION, KEY_OPENROUTER, "")
		cf.set_value(KEYS_SECTION, KEY_DREEMAIRI_LICENSE, "")
		cf.set_value(KEYS_SECTION, KEY_OTHER, "")
		cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCESS_TOKEN, "")
		cf.set_value(KEYS_SECTION, KEY_CLOUD_REFRESH_TOKEN, "")
		cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCESS_EXPIRY_UNIX, 0)
		cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCOUNT, {})
		cf.set_value(KEYS_SECTION, KEY_SESSION_ID, "")
		cf.set_value(KEYS_SECTION, KEY_PREF_DEFAULT_VIEW, "friendly")
		cf.set_value(KEYS_SECTION, KEY_PREF_AUTO_OPEN_ADV_ON_ERROR, true)
		cf.set_value(KEYS_SECTION, KEY_PREF_COMPACT_MODE, false)
		cf.set_value(KEYS_SECTION, KEY_PREF_EXECUTION_MODE, "planning")
		cf.set_value(KEYS_SECTION, KEY_PREF_LARGE_TEXT, false)
		cf.set_value(KEYS_SECTION, KEY_PREF_MAX_AGENT_TURNS, 24)
		cf.set_value(KEYS_SECTION, KEY_PREF_AUTO_COMPACT_THRESHOLD, 0.7)
		cf.set_value(KEYS_SECTION, KEY_PREF_OLLAMA_MODE, "auto")
		cf.save(KEYS_PATH)
	else:
		# ensure fields exist
		if not cf.has_section_key(KEYS_SECTION, KEY_OPENAI):
			cf.set_value(KEYS_SECTION, KEY_OPENAI, "")
		if not cf.has_section_key(KEYS_SECTION, KEY_GOOGLE):
			cf.set_value(KEYS_SECTION, KEY_GOOGLE, "")
		if not cf.has_section_key(KEYS_SECTION, KEY_OPENROUTER):
			cf.set_value(KEYS_SECTION, KEY_OPENROUTER, "")
		if not cf.has_section_key(KEYS_SECTION, KEY_DREEMAIRI_LICENSE):
			cf.set_value(KEYS_SECTION, KEY_DREEMAIRI_LICENSE, "")
		if not cf.has_section_key(KEYS_SECTION, KEY_OTHER):
			cf.set_value(KEYS_SECTION, KEY_OTHER, "")
		if not cf.has_section_key(KEYS_SECTION, KEY_CLOUD_ACCESS_TOKEN):
			cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCESS_TOKEN, "")
		if not cf.has_section_key(KEYS_SECTION, KEY_CLOUD_REFRESH_TOKEN):
			cf.set_value(KEYS_SECTION, KEY_CLOUD_REFRESH_TOKEN, "")
		if not cf.has_section_key(KEYS_SECTION, KEY_CLOUD_ACCESS_EXPIRY_UNIX):
			cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCESS_EXPIRY_UNIX, 0)
		if not cf.has_section_key(KEYS_SECTION, KEY_CLOUD_ACCOUNT):
			cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCOUNT, {})
		if not cf.has_section_key(KEYS_SECTION, KEY_SESSION_ID):
			cf.set_value(KEYS_SECTION, KEY_SESSION_ID, "")
		if not cf.has_section_key(KEYS_SECTION, KEY_PREF_DEFAULT_VIEW):
			cf.set_value(KEYS_SECTION, KEY_PREF_DEFAULT_VIEW, "friendly")
		if not cf.has_section_key(KEYS_SECTION, KEY_PREF_AUTO_OPEN_ADV_ON_ERROR):
			cf.set_value(KEYS_SECTION, KEY_PREF_AUTO_OPEN_ADV_ON_ERROR, true)
		if not cf.has_section_key(KEYS_SECTION, KEY_PREF_COMPACT_MODE):
			cf.set_value(KEYS_SECTION, KEY_PREF_COMPACT_MODE, false)
		if not cf.has_section_key(KEYS_SECTION, KEY_PREF_EXECUTION_MODE):
			cf.set_value(KEYS_SECTION, KEY_PREF_EXECUTION_MODE, "planning")
		if not cf.has_section_key(KEYS_SECTION, KEY_PREF_LARGE_TEXT):
			cf.set_value(KEYS_SECTION, KEY_PREF_LARGE_TEXT, false)
		if not cf.has_section_key(KEYS_SECTION, KEY_PREF_MAX_AGENT_TURNS):
			cf.set_value(KEYS_SECTION, KEY_PREF_MAX_AGENT_TURNS, 24)
		if not cf.has_section_key(KEYS_SECTION, KEY_PREF_AUTO_COMPACT_THRESHOLD):
			cf.set_value(KEYS_SECTION, KEY_PREF_AUTO_COMPACT_THRESHOLD, 0.7)
		if not cf.has_section_key(KEYS_SECTION, KEY_PREF_OLLAMA_MODE):
			cf.set_value(KEYS_SECTION, KEY_PREF_OLLAMA_MODE, "auto")
		cf.save(KEYS_PATH)

func _init() -> void:
	_ensure_defaults()

# ---------- getters ----------
func get_provider() -> String:
	return str(ProjectSettings.get_setting(PS_PROVIDER))

func get_base_url() -> String:
	return str(ProjectSettings.get_setting(PS_BASE_URL))

func get_model() -> String:
	return str(ProjectSettings.get_setting(PS_MODEL))

func get_max_agent_turns() -> int:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return 24
	var n := int(cf.get_value(KEYS_SECTION, KEY_PREF_MAX_AGENT_TURNS, 24))
	if n < 1:
		n = 24
	return n

func get_openai_key() -> String:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return ""
	return str(cf.get_value(KEYS_SECTION, KEY_OPENAI, ""))

func get_google_key() -> String:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return ""
	return str(cf.get_value(KEYS_SECTION, KEY_GOOGLE, ""))

func get_openrouter_key() -> String:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return ""
	return str(cf.get_value(KEYS_SECTION, KEY_OPENROUTER, ""))

func get_dreamairi_license_key() -> String:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return ""
	return str(cf.get_value(KEYS_SECTION, KEY_DREEMAIRI_LICENSE, ""))

func get_other_key() -> String:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return ""
	return str(cf.get_value(KEYS_SECTION, KEY_OTHER, ""))

func get_cloud_access_token() -> String:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return ""
	return str(cf.get_value(KEYS_SECTION, KEY_CLOUD_ACCESS_TOKEN, ""))

func get_cloud_refresh_token() -> String:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return ""
	return str(cf.get_value(KEYS_SECTION, KEY_CLOUD_REFRESH_TOKEN, ""))

func get_cloud_access_expiry_unix() -> int:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return 0
	return int(cf.get_value(KEYS_SECTION, KEY_CLOUD_ACCESS_EXPIRY_UNIX, 0))

func has_valid_cloud_access_token() -> bool:
	var tok := get_cloud_access_token().strip_edges()
	if tok == "":
		return false
	return int(Time.get_unix_time_from_system()) < get_cloud_access_expiry_unix()

func get_cloud_account() -> Dictionary:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return {}
	var v := cf.get_value(KEYS_SECTION, KEY_CLOUD_ACCOUNT, {})
	if typeof(v) == TYPE_DICTIONARY:
		return v as Dictionary
	return {}

# NEW: session id
func get_session_id() -> String:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return ""
	return str(cf.get_value(KEYS_SECTION, KEY_SESSION_ID, ""))

func get_default_view_mode() -> String:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return "friendly"
	var mode := str(cf.get_value(KEYS_SECTION, KEY_PREF_DEFAULT_VIEW, "friendly")).strip_edges().to_lower()
	if mode != "advanced":
		mode = "friendly"
	return mode

func get_auto_open_advanced_on_error() -> bool:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return true
	return bool(cf.get_value(KEYS_SECTION, KEY_PREF_AUTO_OPEN_ADV_ON_ERROR, true))

func get_compact_mode() -> bool:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return false
	return bool(cf.get_value(KEYS_SECTION, KEY_PREF_COMPACT_MODE, false))

func get_execution_mode() -> String:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return "planning"
	var mode := str(cf.get_value(KEYS_SECTION, KEY_PREF_EXECUTION_MODE, "planning")).strip_edges().to_lower()
	if mode != "planning" and mode != "fast":
		mode = "planning"
	return mode

func get_large_text() -> bool:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return false
	return bool(cf.get_value(KEYS_SECTION, KEY_PREF_LARGE_TEXT, false))

func get_ollama_mode() -> String:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return "auto"
	var mode := str(cf.get_value(KEYS_SECTION, KEY_PREF_OLLAMA_MODE, "auto")).strip_edges().to_lower()
	if mode != "auto" and mode != "simple" and mode != "agent":
		mode = "auto"
	return mode

func get_auto_compact_threshold() -> float:
	var cf := ConfigFile.new()
	if cf.load(KEYS_PATH) != OK:
		return 0.7
	var v := float(cf.get_value(KEYS_SECTION, KEY_PREF_AUTO_COMPACT_THRESHOLD, 0.7))
	if v < 0.1 or v > 1.0:
		v = 0.7
	return v

# ---------- setters ----------
func set_provider(v: String) -> void:
	ProjectSettings.set_setting(PS_PROVIDER, v)
	ProjectSettings.save()
	changed.emit()

func set_base_url(v: String) -> void:
	ProjectSettings.set_setting(PS_BASE_URL, v)
	ProjectSettings.save()
	changed.emit()

func set_model(v: String) -> void:
	ProjectSettings.set_setting(PS_MODEL, v)
	ProjectSettings.save()
	changed.emit()

func set_max_agent_turns(v: int) -> void:
	if v < 1:
		v = 24
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_PREF_MAX_AGENT_TURNS, v)
	cf.save(KEYS_PATH)
	changed.emit()

func set_openai_key(v: String) -> void:
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_OPENAI, v)
	cf.save(KEYS_PATH)
	changed.emit()

func set_google_key(v: String) -> void:
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_GOOGLE, v)
	cf.save(KEYS_PATH)
	changed.emit()

func set_openrouter_key(v: String) -> void:
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_OPENROUTER, v)
	cf.save(KEYS_PATH)
	changed.emit()

func set_dreamairi_license_key(v: String) -> void:
	var new_v := v.strip_edges()
	var old_v := get_dreamairi_license_key().strip_edges()
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_DREEMAIRI_LICENSE, new_v)
	if old_v != new_v:
		cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCESS_TOKEN, "")
		cf.set_value(KEYS_SECTION, KEY_CLOUD_REFRESH_TOKEN, "")
		cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCESS_EXPIRY_UNIX, 0)
		cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCOUNT, {})
	cf.save(KEYS_PATH)
	changed.emit()

func set_other_key(v: String) -> void:
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_OTHER, v)
	cf.save(KEYS_PATH)
	changed.emit()

func set_cloud_tokens(access_token: String, refresh_token: String, expires_in_sec: int) -> void:
	var now_unix := int(Time.get_unix_time_from_system())
	var exp_unix := 0
	if expires_in_sec > 0:
		exp_unix = now_unix + max(5, expires_in_sec - 10)

	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCESS_TOKEN, access_token.strip_edges())
	cf.set_value(KEYS_SECTION, KEY_CLOUD_REFRESH_TOKEN, refresh_token.strip_edges())
	cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCESS_EXPIRY_UNIX, exp_unix)
	cf.save(KEYS_PATH)
	changed.emit()

func clear_cloud_tokens() -> void:
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCESS_TOKEN, "")
	cf.set_value(KEYS_SECTION, KEY_CLOUD_REFRESH_TOKEN, "")
	cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCESS_EXPIRY_UNIX, 0)
	cf.save(KEYS_PATH)
	changed.emit()

func set_cloud_account(v: Dictionary) -> void:
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_CLOUD_ACCOUNT, v)
	cf.save(KEYS_PATH)
	changed.emit()

func clear_cloud_account() -> void:
	set_cloud_account({})

# NEW: session id setters
func set_session_id(v: String) -> void:
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_SESSION_ID, v.strip_edges())
	cf.save(KEYS_PATH)
	changed.emit()

func reset_session_id() -> void:
	set_session_id("")

func set_default_view_mode(v: String) -> void:
	var mode := v.strip_edges().to_lower()
	if mode != "advanced":
		mode = "friendly"
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_PREF_DEFAULT_VIEW, mode)
	cf.save(KEYS_PATH)
	changed.emit()

func set_auto_open_advanced_on_error(v: bool) -> void:
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_PREF_AUTO_OPEN_ADV_ON_ERROR, v)
	cf.save(KEYS_PATH)
	changed.emit()

func set_compact_mode(v: bool) -> void:
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_PREF_COMPACT_MODE, v)
	cf.save(KEYS_PATH)
	changed.emit()

func set_execution_mode(v: String) -> void:
	var mode := v.strip_edges().to_lower()
	if mode != "planning" and mode != "fast":
		mode = "planning"
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_PREF_EXECUTION_MODE, mode)
	cf.save(KEYS_PATH)
	changed.emit()

func set_large_text(v: bool) -> void:
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_PREF_LARGE_TEXT, v)
	cf.save(KEYS_PATH)
	changed.emit()

func set_ollama_mode(v: String) -> void:
	var mode := v.strip_edges().to_lower()
	if mode != "auto" and mode != "simple" and mode != "agent":
		mode = "auto"
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_PREF_OLLAMA_MODE, mode)
	cf.save(KEYS_PATH)
	changed.emit()

func set_auto_compact_threshold(v: float) -> void:
	if v < 0.1 or v > 1.0:
		v = 0.7
	var cf := ConfigFile.new()
	cf.load(KEYS_PATH)
	cf.set_value(KEYS_SECTION, KEY_PREF_AUTO_COMPACT_THRESHOLD, v)
	cf.save(KEYS_PATH)
	changed.emit()

func is_signed_in() -> bool:
	return has_valid_cloud_access_token() or get_cloud_refresh_token().strip_edges() != ""

func is_ready_for_requests() -> bool:
	var provider := get_provider()
	var base := get_base_url().strip_edges()

	# Ollama works without sign-in (anonymous mode)
	if provider == "ollama" and base != "":
		return true
	# Own-key providers work without sign-in
	if provider == "openai" and get_openai_key().strip_edges() != "":
		return true
	if provider == "google" and get_google_key().strip_edges() != "":
		return true
	if provider == "openrouter" and get_openrouter_key().strip_edges() != "":
		return true
	# DreamAiri Cloud requires email sign-in (JWT token)
	if provider == "dreamairi" and is_signed_in():
		return true
	# Other: require both base URL and key
	if provider == "other" and base != "" and get_other_key().strip_edges() != "":
		return true

	return false

func to_dict() -> Dictionary:
	return {
		"provider": get_provider(),
		"base_url": get_base_url(),
		"model": get_model(),
		"openai_key_set": get_openai_key().strip_edges() != "",
		"google_key_set": get_google_key().strip_edges() != "",
		"openrouter_key_set": get_openrouter_key().strip_edges() != "",
		"dreamairi_license_key_set": get_dreamairi_license_key().strip_edges() != "",
		"other_key_set": get_other_key().strip_edges() != "",
		"cloud_access_token_set": get_cloud_access_token().strip_edges() != "",
		"cloud_access_expiry_unix": get_cloud_access_expiry_unix(),
		"cloud_account": get_cloud_account(),
		"session_id": get_session_id().strip_edges(),
		"default_view_mode": get_default_view_mode(),
		"auto_open_advanced_on_error": get_auto_open_advanced_on_error(),
		"compact_mode": get_compact_mode(),
		"execution_mode": get_execution_mode(),
		"large_text": get_large_text(),
		"max_agent_turns": get_max_agent_turns(),
		"auto_compact_threshold": get_auto_compact_threshold(),
	}
