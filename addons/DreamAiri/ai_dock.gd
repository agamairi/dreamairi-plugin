@tool
extends VBoxContainer

const SHOW_RAW_RESPONSE_DEBUG := false
const STATE_CANCELED := 8
const DOCK_FIXED_WIDTH := 420.0
const DREAMAIRI_RESPONSE := preload("res://addons/DreamAiri/core/models/dreamairi_response.gd")
const DREAMAIRI_RUNS_STORE := preload("res://addons/DreamAiri/core/stats/dreamairi_runs_store.gd")

var model_dropdown: OptionButton
var endpoint_field: LineEdit
var prompt_field: TextEdit
var hint_label: Label
var execution_mode: OptionButton
var send_button: Button
var undo_button: Button
var output_raw: TextEdit
var output_md: RichTextLabel
var status_bar: HBoxContainer
var status_pill: Label
var status_detail: Label
var status_elapsed: Label
var cancel_button: Button
var retry_button: Button
var retry_timeline: RichTextLabel
var header_status_pill: Label
var header_status_detail: Label
var header_status_elapsed: Label
var help_button: Button

var body_tabs: TabContainer
var tab_chat: VBoxContainer
var tab_runs: VBoxContainer
var tab_stats: VBoxContainer
var runs_list: ItemList
var run_detail: RichTextLabel
var run_export_btn: Button
var run_view_chat_btn: Button
var stats_label: RichTextLabel
var stats_bar: ProgressBar
var stats_pct_label: Label
var stats_countdown_label: Label
var stats_session_label: Label
var stats_session_bar: ProgressBar
var stats_session_reset_label: Label
var stats_week_label: Label
var stats_week_bar: ProgressBar
var stats_week_reset_label: Label
var stats_refresh_btn: Button
var _selected_run_id: String = ""
var _active_run_id: String = ""
var _runs_store
var _runs: Array = []
var _run_seq: int = 0
var _run_id_by_request_id: Dictionary = {}
var _slash_popup: PopupMenu = null
var _quick_button: Button

var _model_manager_script := load("res://addons/DreamAiri/model_manager.gd")
var _executor_script := load("res://addons/DreamAiri/ai_executor.gd")
var _state_store_script := preload("res://addons/DreamAiri/core/state/request_state_store.gd")
var _stats_store_script := preload("res://addons/DreamAiri/core/stats/dreamairi_stats_store.gd")

var model_manager: Node
var executor: Node
var editor_interface

var _settings_store: DASettingsStore
var _settings_dialog: DASettingsDialog
var _stats_store
var _state_store
var _state_timer: Timer

var _title_label: Label
var _gear_btn: Button
var _reset_btn: Button

const MOD_PATH := "res://addons/DreamAiri/dock/modules/"
var mod_markdown := preload(MOD_PATH + "dock_markdown.gd").new()
var mod_review := preload(MOD_PATH + "dock_review.gd").new()
var mod_history := preload(MOD_PATH + "dock_history.gd").new()
var mod_loading := preload(MOD_PATH + "dock_loading.gd").new()
var mod_chat := preload(MOD_PATH + "dock_chat.gd").new()

const CMD_SUGGESTIONS := [
	"@create_scene", "@add_node", "@set_property", "@attach_script",
	"@save_scene", "@open_scene", "@select_node", "@edit_script",
	"@ensure_node", "@ensure_child_node", "@ensure_input_action", "@edit_script_patch",
	"@instance_scene"
]

const EXECUTION_MODE_PLANNING := 0
const EXECUTION_MODE_FAST := 1

var _last_spec: Dictionary = {}
var _last_raw: String = ""
var _last_prompt: String = ""
var _last_response = null

var _file_popup: PopupMenu = null
var _file_targets: Array = []
var _attached_files: Array = []
var _last_at_index: int = -1
var _status_phase: int = 0
var _is_apply_stack_running: bool = false
var _cancel_apply_stack: bool = false
var _last_request_planning_mode: bool = true
var _plan_approve_btn: Button = null
var _plan_review_btn: Button = null
var _plan_review_dialog: AcceptDialog = null
var _plan_split: HSplitContainer = null
var _plan_tasks_col: VBoxContainer = null
var _plan_editor_plan: TextEdit = null
var _plan_editor_tasks: TextEdit = null
var _plan_preview_plan: RichTextLabel = null
var _plan_preview_tasks: RichTextLabel = null
var _plan_editor_status: Label = null
var _plan_autoreview_toggle: CheckBox = null
var _plan_review_timer: Timer = null
var _plan_close_btn: Button = null
var _walkthrough_dialog: AcceptDialog = null
var _last_walkthrough_md: String = ""
var _last_walkthrough_plan_md: String = ""
var _last_walkthrough_tasks_md: String = ""
var _walkthrough_notice_pending: bool = false
var _plan_editor_syncing: bool = false
var _plan_review_in_flight: bool = false
var _plan_editor_dirty: bool = false
var _last_plan_review_fingerprint: int = 0


func _ready() -> void:
	_bind_basic()
	_enforce_fixed_width()
	_ensure_min_ui()
	_ensure_workspace_layout()
	_ensure_status_ui()
	_create_file_popup()
	_ensure_slash_actions()
	_set_send_button_mode(false)
	_ensure_plan_review_timer()

	if _state_store_script is Script and (_state_store_script as Script).can_instantiate():
		_state_store = (_state_store_script as Script).new()
		add_child(_state_store)
		if _state_store.has_signal("state_changed"):
			_state_store.connect("state_changed", Callable(self, "_on_state_changed"))
	if _stats_store_script is Script and (_stats_store_script as Script).can_instantiate():
		_stats_store = (_stats_store_script as Script).new()
	if DREAMAIRI_RUNS_STORE is Script and (DREAMAIRI_RUNS_STORE as Script).can_instantiate():
		_runs_store = (DREAMAIRI_RUNS_STORE as Script).new()
		_runs = _runs_store.get_runs()
		_run_seq = _runs.size()

	if _model_manager_script is Script and (_model_manager_script as Script).can_instantiate():
		model_manager = (_model_manager_script as Script).new()
		add_child(model_manager)
	else:
		push_error("[Godot AI] model_manager.gd could not be instantiated.")

	if _executor_script is Script and (_executor_script as Script).can_instantiate():
		executor = (_executor_script as Script).new()
		add_child(executor)
		if editor_interface != null and executor.has_method("set_editor_interface"):
			executor.call("set_editor_interface", editor_interface)
		if executor.has_signal("request_started"):
			executor.connect("request_started", Callable(self, "_on_executor_request_started"))
		if executor.has_signal("request_finished"):
			executor.connect("request_finished", Callable(self, "_on_executor_request_finished"))
		if executor.has_signal("request_canceled"):
			executor.connect("request_canceled", Callable(self, "_on_executor_request_canceled"))
		if executor.has_signal("cloud_request_registered"):
			executor.connect("cloud_request_registered", Callable(self, "_on_executor_cloud_request_registered"))
		if executor.has_signal("validation_report_ready"):
			executor.connect("validation_report_ready", Callable(self, "_on_validation_report_ready"))
		if executor.has_signal("agent_thought"):
			executor.connect("agent_thought", Callable(self, "_on_executor_agent_thought"))
		if executor.has_signal("plan_review_requested"):
			executor.connect("plan_review_requested", Callable(self, "_on_plan_review_requested"))
		if executor.has_signal("walkthrough_ready"):
			executor.connect("walkthrough_ready", Callable(self, "_on_walkthrough_ready"))
	else:
		push_error("[Godot AI] ai_executor.gd could not be instantiated.")

	add_child(mod_markdown)
	add_child(mod_review)
	add_child(mod_history)
	add_child(mod_loading)
	add_child(mod_chat)

	mod_markdown.setup(output_md)
	mod_review.setup(self)
	mod_history.setup(self)
	mod_loading.setup(output_md, send_button, undo_button, self)

	var chat_scroll: ScrollContainer = _get_chat_scroll()
	var chat_list: VBoxContainer = _get_chat_list()
	if chat_scroll and chat_list:
		mod_chat.setup(chat_scroll, chat_list)
		if mod_chat.has_signal("retry_requested") and not mod_chat.is_connected("retry_requested", Callable(self, "_on_chat_retry_requested")):
			mod_chat.connect("retry_requested", Callable(self, "_on_chat_retry_requested"))

	mod_review.apply_selected.connect(_on_review_apply_selected)
	mod_review.apply_all_requested.connect(_on_review_apply_all)

	var cmd_menu := get_node_or_null("CommandMenu")
	if cmd_menu:
		cmd_menu.id_pressed.connect(_on_cmd_menu_id_pressed)

	if is_instance_valid(send_button):
		send_button.pressed.connect(_on_send_pressed)

	if is_instance_valid(prompt_field):
		prompt_field.text_changed.connect(_on_prompt_text_changed)

	if is_instance_valid(undo_button):
		undo_button.pressed.connect(_on_undo_pressed)

	_settings_store = DASettingsStore.new()
	_settings_dialog = DASettingsDialog.new()
	add_child(_settings_dialog)
	if _settings_dialog.has_method("set_last_stats") and _stats_store != null:
		_settings_dialog.call("set_last_stats", _stats_store.get_stats())
	if not _settings_dialog.is_connected("visibility_changed", Callable(self, "_on_settings_visibility_changed")):
		_settings_dialog.visibility_changed.connect(_on_settings_visibility_changed)
	_wire_header_from_scene()
	_setup_execution_mode_selector()
	_prompt_for_license_if_needed()
	_apply_ui_preferences()
	_refresh_runs_ui()
	_refresh_stats_tab()
	if _state_store != null:
		_state_store.reset()

	_refresh_models()
	_update_prompt_height()


func set_editor_interface(eif) -> void:
	editor_interface = eif
	if executor and executor.has_method("set_editor_interface"):
		executor.call("set_editor_interface", eif)


# Bind scene nodes
func _bind_basic() -> void:
	model_dropdown = get_node_or_null("Header/ModelDropdown")
	endpoint_field = get_node_or_null("Header/Endpoint")
	prompt_field = get_node_or_null("Prompt")
	hint_label = get_node_or_null("HintLabel")
	execution_mode = get_node_or_null("RowButtons/ExecutionMode")
	send_button = get_node_or_null("RowButtons/Send")
	undo_button = get_node_or_null("RowButtons/UndoAI")
	output_raw = get_node_or_null("Output")
	output_md = get_node_or_null("OutputMD")


# Ensure there is a markdown output view
func _ensure_min_ui() -> void:
	if output_md == null:
		output_md = RichTextLabel.new()
		output_md.name = "OutputMD"
		output_md.bbcode_enabled = true
		output_md.scroll_following = true
		output_md.selection_enabled = true
		output_md.custom_minimum_size = Vector2(0, 180)
		add_child(output_md)
		var out := get_node_or_null("Output")
		if out:
			move_child(output_md, get_children().find(out))
	if is_instance_valid(output_md):
		output_md.visible = false
	if is_instance_valid(output_raw):
		output_raw.visible = false

func _enforce_fixed_width() -> void:
	custom_minimum_size = Vector2(DOCK_FIXED_WIDTH, custom_minimum_size.y)
	size_flags_horizontal = Control.SIZE_SHRINK_CENTER

func _move_if_needed(node: Node, parent: Node) -> void:
	if node == null or parent == null:
		return
	if node.get_parent() == parent:
		return
	var old_parent := node.get_parent()
	if old_parent != null:
		old_parent.remove_child(node)
	parent.add_child(node)

func _get_chat_scroll() -> ScrollContainer:
	var node := find_child("ChatScroll", true, false)
	if node is ScrollContainer:
		return node as ScrollContainer
	return null

func _get_chat_list() -> VBoxContainer:
	var scroll := _get_chat_scroll()
	if scroll == null:
		return null
	var node := scroll.get_node_or_null("ChatList")
	if node is VBoxContainer:
		return node as VBoxContainer
	return null

func _ensure_workspace_layout() -> void:
	body_tabs = get_node_or_null("BodyTabs") as TabContainer
	if body_tabs == null:
		body_tabs = TabContainer.new()
		body_tabs.name = "BodyTabs"
		body_tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		body_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
		add_child(body_tabs)
		var prompt_idx := get_children().find(get_node_or_null("Prompt"))
		if prompt_idx >= 0:
			move_child(body_tabs, prompt_idx)

	tab_chat = body_tabs.get_node_or_null("Chat") as VBoxContainer
	if tab_chat == null:
		tab_chat = VBoxContainer.new()
		tab_chat.name = "Chat"
		tab_chat.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_chat.size_flags_vertical = Control.SIZE_EXPAND_FILL
		tab_chat.add_theme_constant_override("separation", 8)
		body_tabs.add_child(tab_chat)
	body_tabs.set_tab_title(body_tabs.get_tab_idx_from_control(tab_chat), "Chat")
	body_tabs.tabs_visible = false
	tab_runs = body_tabs.get_node_or_null("Runs") as VBoxContainer
	tab_stats = body_tabs.get_node_or_null("Stats") as VBoxContainer
	if tab_runs != null:
		tab_runs.visible = false
	if tab_stats != null:
		tab_stats.visible = false

	var chat_scroll := _get_chat_scroll()
	if chat_scroll != null:
		_move_if_needed(chat_scroll, tab_chat)
		(chat_scroll as ScrollContainer).size_flags_vertical = Control.SIZE_EXPAND_FILL

	var header_sep := get_node_or_null("HeaderSeparator")
	if header_sep:
		header_sep.visible = false
	var out_sep := get_node_or_null("OutputSeparator")
	if out_sep:
		out_sep.visible = false

	var composer := get_node_or_null("Composer") as VBoxContainer
	if composer == null:
		composer = VBoxContainer.new()
		composer.name = "Composer"
		composer.add_theme_constant_override("separation", 4)
		add_child(composer)
	var prompt_node := get_node_or_null("Prompt")
	var hint_node := get_node_or_null("HintLabel")
	var row_node := get_node_or_null("RowButtons")
	_move_if_needed(prompt_node, composer)
	_move_if_needed(hint_node, composer)
	_move_if_needed(row_node, composer)

func _ensure_runs_tab() -> void:
	if tab_runs == null:
		return
	var split := tab_runs.get_node_or_null("RunsSplit")
	if split == null:
		split = HSplitContainer.new()
		split.name = "RunsSplit"
		(split as HSplitContainer).size_flags_horizontal = Control.SIZE_EXPAND_FILL
		(split as HSplitContainer).size_flags_vertical = Control.SIZE_EXPAND_FILL
		tab_runs.add_child(split)

	runs_list = split.get_node_or_null("RunsList") as ItemList
	if runs_list == null:
		runs_list = ItemList.new()
		runs_list.name = "RunsList"
		runs_list.custom_minimum_size = Vector2(220, 0)
		runs_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
		split.add_child(runs_list)
	if not runs_list.is_connected("item_selected", Callable(self, "_on_run_selected")):
		runs_list.item_selected.connect(_on_run_selected)

	var detail_wrap := split.get_node_or_null("RunDetailWrap")
	if detail_wrap == null:
		detail_wrap = VBoxContainer.new()
		detail_wrap.name = "RunDetailWrap"
		detail_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		detail_wrap.size_flags_vertical = Control.SIZE_EXPAND_FILL
		detail_wrap.add_theme_constant_override("separation", 6)
		split.add_child(detail_wrap)

	run_detail = detail_wrap.get_node_or_null("RunDetail") as RichTextLabel
	if run_detail == null:
		run_detail = RichTextLabel.new()
		run_detail.name = "RunDetail"
		run_detail.bbcode_enabled = true
		run_detail.selection_enabled = true
		run_detail.scroll_active = true
		run_detail.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		run_detail.size_flags_vertical = Control.SIZE_EXPAND_FILL
		detail_wrap.add_child(run_detail)

	var btn_row := detail_wrap.get_node_or_null("RunButtons")
	if btn_row == null:
		btn_row = HBoxContainer.new()
		btn_row.name = "RunButtons"
		btn_row.add_theme_constant_override("separation", 8)
		detail_wrap.add_child(btn_row)

	run_export_btn = btn_row.get_node_or_null("RunExport") as Button
	if run_export_btn == null:
		run_export_btn = Button.new()
		run_export_btn.name = "RunExport"
		run_export_btn.text = "Export Run"
		btn_row.add_child(run_export_btn)
	if not run_export_btn.is_connected("pressed", Callable(self, "_on_export_run_pressed")):
		run_export_btn.pressed.connect(_on_export_run_pressed)

	run_view_chat_btn = btn_row.get_node_or_null("RunViewChat") as Button
	if run_view_chat_btn == null:
		run_view_chat_btn = Button.new()
		run_view_chat_btn.name = "RunViewChat"
		run_view_chat_btn.text = "View In Chat"
		btn_row.add_child(run_view_chat_btn)
	if not run_view_chat_btn.is_connected("pressed", Callable(self, "_on_view_run_chat_pressed")):
		run_view_chat_btn.pressed.connect(_on_view_run_chat_pressed)

func _ensure_stats_tab() -> void:
	if tab_stats == null:
		return

	# Tier label (reuse stats_label for simple text like tier)
	stats_label = tab_stats.get_node_or_null("StatsLabel") as RichTextLabel
	if stats_label == null:
		stats_label = RichTextLabel.new()
		stats_label.name = "StatsLabel"
		stats_label.bbcode_enabled = false
		stats_label.selection_enabled = false
		stats_label.fit_content = true
		stats_label.scroll_active = false
		stats_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_stats.add_child(stats_label)

	# Percentage label
	stats_pct_label = tab_stats.get_node_or_null("StatsPctLabel") as Label
	if stats_pct_label == null:
		stats_pct_label = Label.new()
		stats_pct_label.name = "StatsPctLabel"
		stats_pct_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_stats.add_child(stats_pct_label)

	# ProgressBar
	stats_bar = tab_stats.get_node_or_null("StatsBar") as ProgressBar
	if stats_bar == null:
		stats_bar = ProgressBar.new()
		stats_bar.name = "StatsBar"
		stats_bar.min_value = 0.0
		stats_bar.max_value = 1.0
		stats_bar.value = 1.0
		stats_bar.show_percentage = false
		stats_bar.custom_minimum_size = Vector2(0, 16)
		stats_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_stats.add_child(stats_bar)

	# Countdown label
	stats_countdown_label = tab_stats.get_node_or_null("StatsCountdown") as Label
	if stats_countdown_label == null:
		stats_countdown_label = Label.new()
		stats_countdown_label.name = "StatsCountdown"
		stats_countdown_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_stats.add_child(stats_countdown_label)

	# Session window (rolling)
	stats_session_label = tab_stats.get_node_or_null("StatsSessionLabel") as Label
	if stats_session_label == null:
		stats_session_label = Label.new()
		stats_session_label.name = "StatsSessionLabel"
		stats_session_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_stats.add_child(stats_session_label)

	stats_session_bar = tab_stats.get_node_or_null("StatsSessionBar") as ProgressBar
	if stats_session_bar == null:
		stats_session_bar = ProgressBar.new()
		stats_session_bar.name = "StatsSessionBar"
		stats_session_bar.min_value = 0.0
		stats_session_bar.max_value = 1.0
		stats_session_bar.value = 1.0
		stats_session_bar.show_percentage = false
		stats_session_bar.custom_minimum_size = Vector2(0, 12)
		stats_session_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_stats.add_child(stats_session_bar)

	stats_session_reset_label = tab_stats.get_node_or_null("StatsSessionReset") as Label
	if stats_session_reset_label == null:
		stats_session_reset_label = Label.new()
		stats_session_reset_label.name = "StatsSessionReset"
		stats_session_reset_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_stats.add_child(stats_session_reset_label)

	# Weekly window (rolling 7d)
	stats_week_label = tab_stats.get_node_or_null("StatsWeekLabel") as Label
	if stats_week_label == null:
		stats_week_label = Label.new()
		stats_week_label.name = "StatsWeekLabel"
		stats_week_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_stats.add_child(stats_week_label)

	stats_week_bar = tab_stats.get_node_or_null("StatsWeekBar") as ProgressBar
	if stats_week_bar == null:
		stats_week_bar = ProgressBar.new()
		stats_week_bar.name = "StatsWeekBar"
		stats_week_bar.min_value = 0.0
		stats_week_bar.max_value = 1.0
		stats_week_bar.value = 1.0
		stats_week_bar.show_percentage = false
		stats_week_bar.custom_minimum_size = Vector2(0, 12)
		stats_week_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_stats.add_child(stats_week_bar)

	stats_week_reset_label = tab_stats.get_node_or_null("StatsWeekReset") as Label
	if stats_week_reset_label == null:
		stats_week_reset_label = Label.new()
		stats_week_reset_label.name = "StatsWeekReset"
		stats_week_reset_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_stats.add_child(stats_week_reset_label)

	stats_refresh_btn = tab_stats.get_node_or_null("StatsRefresh") as Button
	if stats_refresh_btn == null:
		stats_refresh_btn = Button.new()
		stats_refresh_btn.name = "StatsRefresh"
		stats_refresh_btn.text = "Refresh"
		tab_stats.add_child(stats_refresh_btn)
	if not stats_refresh_btn.is_connected("pressed", Callable(self, "_on_stats_refresh_pressed")):
		stats_refresh_btn.pressed.connect(_on_stats_refresh_pressed)

func _ensure_slash_actions() -> void:
	_quick_button = get_node_or_null("RowButtons/QuickSlash") as Button
	if _quick_button != null:
		_quick_button.queue_free()
		_quick_button = null
	_slash_popup = get_node_or_null("SlashActions") as PopupMenu
	if _slash_popup != null:
		_slash_popup.queue_free()
		_slash_popup = null

func _ensure_status_ui() -> void:
	status_bar = get_node_or_null("StatusBar")
	if status_bar == null:
		status_bar = HBoxContainer.new()
		status_bar.name = "StatusBar"
		status_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		status_bar.add_theme_constant_override("separation", 8)
		if tab_chat != null:
			tab_chat.add_child(status_bar)
			tab_chat.move_child(status_bar, 0)
		else:
			add_child(status_bar)

	status_pill = status_bar.get_node_or_null("StatusPill") as Label
	if status_pill == null:
		status_pill = Label.new()
		status_pill.name = "StatusPill"
		status_pill.text = "Idle"
		status_bar.add_child(status_pill)

	status_detail = status_bar.get_node_or_null("StatusDetail") as Label
	if status_detail == null:
		status_detail = Label.new()
		status_detail.name = "StatusDetail"
		status_detail.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		status_bar.add_child(status_detail)

	status_elapsed = status_bar.get_node_or_null("StatusElapsed") as Label
	if status_elapsed == null:
		status_elapsed = Label.new()
		status_elapsed.name = "StatusElapsed"
		status_elapsed.text = ""
		status_bar.add_child(status_elapsed)

	cancel_button = status_bar.get_node_or_null("CancelButton") as Button
	if cancel_button == null:
		cancel_button = Button.new()
		cancel_button.name = "CancelButton"
		cancel_button.text = "Cancel"
		cancel_button.disabled = true
		status_bar.add_child(cancel_button)
	if not cancel_button.is_connected("pressed", Callable(self, "_on_cancel_pressed")):
		cancel_button.pressed.connect(_on_cancel_pressed)

	retry_button = status_bar.get_node_or_null("RetryButton") as Button
	if retry_button == null:
		retry_button = Button.new()
		retry_button.name = "RetryButton"
		retry_button.text = "Retry"
		retry_button.visible = false
		status_bar.add_child(retry_button)
	if not retry_button.is_connected("pressed", Callable(self, "_on_retry_pressed")):
		retry_button.pressed.connect(_on_retry_pressed)

	retry_timeline = get_node_or_null("RetryTimeline") as RichTextLabel
	if retry_timeline == null:
		retry_timeline = RichTextLabel.new()
		retry_timeline.name = "RetryTimeline"
		retry_timeline.bbcode_enabled = false
		retry_timeline.selection_enabled = true
		retry_timeline.scroll_active = false
		retry_timeline.fit_content = true
		retry_timeline.visible = false
		retry_timeline.custom_minimum_size = Vector2(0, 44)
		if tab_chat != null:
			tab_chat.add_child(retry_timeline)
			tab_chat.move_child(retry_timeline, 1)
		else:
			add_child(retry_timeline)

	_state_timer = get_node_or_null("StateTimer") as Timer
	if _state_timer == null:
		_state_timer = Timer.new()
		_state_timer.name = "StateTimer"
		_state_timer.wait_time = 0.35
		_state_timer.one_shot = false
		add_child(_state_timer)
	if not _state_timer.is_connected("timeout", Callable(self, "_on_state_timer_tick")):
		_state_timer.timeout.connect(_on_state_timer_tick)
	_state_timer.start()
	status_bar.visible = false
	retry_timeline.visible = false
	header_status_pill = null
	header_status_detail = null
	header_status_elapsed = null


# Wire header buttons
func _wire_header_from_scene() -> void:
	_title_label = get_node_or_null("Header/TitleLabel")
	_gear_btn = get_node_or_null("Header/SettingsButton")
	_reset_btn = get_node_or_null("Header/ResetButton")
	var header := get_node_or_null("Header") as HBoxContainer

	if _title_label:
		_title_label.text = "DreamAiri"
		_title_label.add_theme_font_size_override("font_size", 42)

	if _gear_btn:
		_gear_btn.tooltip_text = "Open Settings"
		_gear_btn.text = ""
		_gear_btn.pressed.connect(_open_settings)

	if _reset_btn:
		_reset_btn.text = "New Chat"
		_reset_btn.tooltip_text = "Start a new chat session"
		_reset_btn.pressed.connect(_on_reset_pressed)

	var history_btn: Button = get_node_or_null("Header/HistoryButton")
	if history_btn:
		history_btn.tooltip_text = "View this session's history"
		history_btn.text = ""
		history_btn.pressed.connect(func(): mod_history.open())

	help_button = get_node_or_null("Header/HelpButton") as Button
	if help_button != null:
		help_button.visible = false

func _setup_execution_mode_selector() -> void:
	if not is_instance_valid(execution_mode):
		return

	execution_mode.clear()
	execution_mode.add_item("Planning mode", EXECUTION_MODE_PLANNING)
	execution_mode.add_item("Fast mode", EXECUTION_MODE_FAST)
	execution_mode.tooltip_text = "Planning: plan + approval + walkthrough. Fast: direct execute path."

	var saved_mode := "planning"
	if _settings_store != null and _settings_store.has_method("get_execution_mode"):
		saved_mode = str(_settings_store.call("get_execution_mode")).strip_edges().to_lower()
	_set_execution_mode_by_name(saved_mode)

	var cb := Callable(self, "_on_execution_mode_changed")
	if not execution_mode.is_connected("item_selected", cb):
		execution_mode.item_selected.connect(_on_execution_mode_changed)

func _set_execution_mode_by_name(mode_name: String) -> void:
	if not is_instance_valid(execution_mode):
		return
	var normalized := mode_name.strip_edges().to_lower()
	var target_id := EXECUTION_MODE_PLANNING
	if normalized == "fast":
		target_id = EXECUTION_MODE_FAST
	for i in range(execution_mode.item_count):
		if execution_mode.get_item_id(i) == target_id:
			execution_mode.select(i)
			return
	if execution_mode.item_count > 0:
		execution_mode.select(0)

func _on_execution_mode_changed(index: int) -> void:
	if not is_instance_valid(execution_mode):
		return
	if index < 0 or index >= execution_mode.item_count:
		return
	var mode_name := "planning"
	if execution_mode.get_item_id(index) == EXECUTION_MODE_FAST:
		mode_name = "fast"
	if _settings_store != null and _settings_store.has_method("set_execution_mode"):
		_settings_store.call("set_execution_mode", mode_name)

func _is_planning_execution_mode() -> bool:
	if not is_instance_valid(execution_mode):
		return true
	var idx := execution_mode.get_selected()
	if idx < 0 or idx >= execution_mode.item_count:
		return true
	return execution_mode.get_item_id(idx) == EXECUTION_MODE_PLANNING

func _current_execution_mode_label() -> String:
	return "Planning mode" if _is_planning_execution_mode() else "Fast mode"

func _open_settings() -> void:
	if _settings_dialog:
		_settings_dialog.popup_centered(Vector2i(700, 420))

func _on_help_pressed() -> void:
	OS.shell_open("https://dreamairi.dev")

func _open_slash_actions() -> void:
	if _slash_popup == null or not is_instance_valid(prompt_field):
		return
	var rect := prompt_field.get_global_rect()
	var popup_rect := Rect2i(Vector2i(rect.position + Vector2(8, 8)), Vector2i(280, 140))
	_slash_popup.popup(popup_rect)

func _on_slash_action_pressed(id: int) -> void:
	if not is_instance_valid(prompt_field):
		return
	var template := ""
	match id:
		0:
			template = "Create a clean scene scaffold with node structure and starter scripts."
		1:
			template = "Analyze current project scripts and fix parse/runtime issues with minimal patches."
		2:
			template = "Explain the currently selected node, script responsibilities, and next safe edits."
		_:
			template = ""
	if template == "":
		return
	var txt := prompt_field.text
	if txt.strip_edges() == "/":
		prompt_field.text = template
	else:
		prompt_field.text = txt.replace("/", template)
	prompt_field.grab_focus()
	prompt_field.set_caret_column(prompt_field.text.length())

func _on_settings_visibility_changed() -> void:
	if _settings_dialog != null and not _settings_dialog.visible:
		_apply_ui_preferences()
		if _settings_dialog.has_method("set_last_stats") and _stats_store != null:
			_settings_dialog.call("set_last_stats", _stats_store.get_stats())
		_refresh_stats_tab()

func _apply_ui_preferences() -> void:
	if _settings_store == null:
		return
	var prefs := _chat_preferences()
	if mod_chat and mod_chat.has_method("set_preferences"):
		mod_chat.call("set_preferences", prefs)

func _chat_preferences() -> Dictionary:
	if _settings_store == null:
		return {
			"default_view_mode": "friendly",
			"auto_open_advanced_on_error": true,
			"compact_mode": false,
			"large_text": false,
		}
	return {
		"default_view_mode": _settings_store.get_default_view_mode(),
		"auto_open_advanced_on_error": _settings_store.get_auto_open_advanced_on_error(),
		"compact_mode": _settings_store.get_compact_mode(),
		"large_text": _settings_store.get_large_text(),
	}

func _prompt_for_license_if_needed() -> void:
	if _settings_store == null:
		return
	var license_key := ""
	if _settings_store.has_method("get_dreamairi_license_key"):
		license_key = str(_settings_store.get_dreamairi_license_key()).strip_edges()
	if license_key == "":
		if is_instance_valid(hint_label):
			hint_label.text = "License key required. Open Settings, add your DreamAiri license, and verify it."
		_open_settings()

func _settings_ready_for_request() -> bool:
	if _settings_store == null:
		return false
	if _settings_store.has_method("is_ready_for_requests"):
		return bool(_settings_store.call("is_ready_for_requests"))
	return false


# Refresh model list
func _refresh_models() -> void:
	if model_manager and model_manager.has_signal("models_ready"):
		if not model_manager.is_connected("models_ready", Callable(self, "_on_models_ready")):
			model_manager.connect("models_ready", Callable(self, "_on_models_ready"))
	var provider := "ollama"
	var saved_model := ""
	var base_url := "http://127.0.0.1:11434"
	if _settings_store:
		if _settings_store.has_method("get_provider"):
			provider = str(_settings_store.call("get_provider")).strip_edges().to_lower()
		if _settings_store.has_method("get_model"):
			saved_model = str(_settings_store.call("get_model")).strip_edges()
		if _settings_store.has_method("get_base_url"):
			base_url = str(_settings_store.call("get_base_url")).strip_edges()
			if base_url == "":
				base_url = "http://127.0.0.1:11434"

	if provider == "ollama":
		if model_manager and model_manager.has_method("refresh_models"):
			model_manager.call_deferred("refresh_models", base_url, false)
		return

	if is_instance_valid(model_dropdown):
		model_dropdown.clear()
		if saved_model != "":
			model_dropdown.add_item(saved_model)
		elif provider == "dreamairi":
			model_dropdown.add_item("server-default")
		else:
			model_dropdown.add_item("default")


func _on_models_ready(models: Array) -> void:
	if not is_instance_valid(model_dropdown):
		return
	model_dropdown.clear()
	for m in models:
		model_dropdown.add_item(str(m))
	if models.size() == 0:
		model_dropdown.add_item("llama3.2")


# Send prompt
func _on_send_pressed() -> void:
	if is_instance_valid(send_button) and send_button.text == "Cancel":
		_on_cancel_pressed()
		return

	if not _settings_ready_for_request():
		if is_instance_valid(hint_label):
			hint_label.text = "Complete setup in Settings before sending (license is required for all providers)."
		_open_settings()
		return

	if not is_instance_valid(prompt_field):
		return

	var base_prompt := prompt_field.text.strip_edges()
	if base_prompt == "":
		return

	var final_prompt := _build_prompt_with_attachments(base_prompt)
	var use_planning_mode := _is_planning_execution_mode()
	_last_request_planning_mode = use_planning_mode

	_last_prompt = final_prompt
	_create_run(base_prompt, final_prompt)
	_append_run_timeline(_active_run_id, "Request Sent", "Prompt queued")
	_append_run_timeline(_active_run_id, "Mode", _current_execution_mode_label())
	mod_history.record_user(base_prompt)

	if mod_chat:
		mod_chat.append_user(base_prompt)
	if body_tabs != null:
		body_tabs.current_tab = body_tabs.get_tab_idx_from_control(tab_chat)

	if SHOW_RAW_RESPONSE_DEBUG:
		_raw_log("\n> " + base_prompt + "\n")

	mod_loading.start("Sending…")
	_apply_ui_preferences()
	_set_send_button_mode(true)
	if mod_chat and mod_chat.has_method("begin_thinking"):
		mod_chat.call("begin_thinking", "DreamAiri is thinking...")
	if _state_store != null:
		var provider_label := "model"
		if _settings_store != null:
			provider_label = _settings_store.get_provider()
		_state_store.begin_request(provider_label)
	if is_instance_valid(cancel_button):
		cancel_button.disabled = false
	if is_instance_valid(retry_button):
		retry_button.visible = false
	if body_tabs != null and tab_chat != null:
		body_tabs.current_tab = body_tabs.get_tab_idx_from_control(tab_chat)
	if is_instance_valid(retry_timeline):
		retry_timeline.visible = false
		retry_timeline.text = ""

	prompt_field.text = ""
	prompt_field.grab_focus()

	_attached_files.clear()
	if is_instance_valid(hint_label):
		hint_label.text = ""
	_walkthrough_notice_pending = false
	if use_planning_mode and executor and executor.has_method("begin_new_plan_cycle"):
		executor.call("begin_new_plan_cycle")
	if executor and executor.has_method("run_request_from_settings"):
		executor.call(
			"run_request_from_settings",
			final_prompt,
			false,
			false,
			Callable(self, "_on_model_response"),
			use_planning_mode
		)


func _on_executor_agent_thought(text: String) -> void:
	if mod_chat and mod_chat.has_method("begin_thinking"):
		mod_chat.call("begin_thinking", text)


# ── Conductor: Plan review UI ──

func _on_plan_review_requested(plan_summary: String) -> void:
	mod_loading.stop()
	_set_send_button_mode(false)
	_plan_review_in_flight = false
	if mod_chat and mod_chat.has_method("end_thinking"):
		mod_chat.call("end_thinking")
	if body_tabs != null and tab_chat != null:
		body_tabs.current_tab = body_tabs.get_tab_idx_from_control(tab_chat)

	var display_text := "📋 **Implementation Plan Created**\n\n"
	if plan_summary.strip_edges() != "":
		display_text += plan_summary
	else:
		display_text += "The AI has created an implementation plan."
	display_text += "\n\nOpened **Plan Review** window.\n"
	display_text += "Edit plan/tasks there, iterate with **Review With AI**, then click **Confirm & Execute**."

	if mod_chat and mod_chat.has_method("append_system"):
		mod_chat.call("append_system", display_text)
	else:
		mod_markdown.render_markdown(display_text)

	_show_plan_approval_buttons()
	_load_plan_editor_from_executor()

func _ensure_plan_review_timer() -> void:
	if _plan_review_timer != null:
		return
	_plan_review_timer = Timer.new()
	_plan_review_timer.name = "PlanReviewDebounce"
	_plan_review_timer.one_shot = true
	_plan_review_timer.wait_time = 1.25
	add_child(_plan_review_timer)
	if not _plan_review_timer.is_connected("timeout", Callable(self, "_on_plan_review_timer_timeout")):
		_plan_review_timer.timeout.connect(_on_plan_review_timer_timeout)

func _show_plan_approval_buttons() -> void:
	_remove_plan_approval_buttons()

	_plan_review_dialog = AcceptDialog.new()
	_plan_review_dialog.title = "Plan Review"
	_plan_review_dialog.min_size = Vector2(1080, 740)
	_plan_review_dialog.unresizable = false
	add_child(_plan_review_dialog)
	_plan_review_dialog.get_ok_button().visible = false

	var root := VBoxContainer.new()
	root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_theme_constant_override("separation", 8)
	_plan_review_dialog.add_child(root)

	var split := HSplitContainer.new()
	split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.custom_minimum_size = Vector2(0, 260)
	root.add_child(split)
	_plan_split = split

	var plan_col := VBoxContainer.new()
	plan_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	plan_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	plan_col.add_theme_constant_override("separation", 4)
	split.add_child(plan_col)

	var plan_label := Label.new()
	plan_label.text = "Implementation Plan"
	plan_col.add_child(plan_label)

	var plan_tabs := TabContainer.new()
	plan_tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	plan_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	plan_col.add_child(plan_tabs)

	var plan_preview_tab := VBoxContainer.new()
	plan_preview_tab.name = "Preview"
	plan_preview_tab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	plan_preview_tab.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_plan_preview_plan = RichTextLabel.new()
	_plan_preview_plan.bbcode_enabled = true
	_plan_preview_plan.selection_enabled = true
	_plan_preview_plan.scroll_active = true
	_plan_preview_plan.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_plan_preview_plan.size_flags_vertical = Control.SIZE_EXPAND_FILL
	plan_preview_tab.add_child(_plan_preview_plan)
	plan_tabs.add_child(plan_preview_tab)

	var plan_edit_tab := VBoxContainer.new()
	plan_edit_tab.name = "Edit"
	plan_edit_tab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	plan_edit_tab.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_plan_editor_plan = TextEdit.new()
	_plan_editor_plan.name = "PlanText"
	_plan_editor_plan.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_plan_editor_plan.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_plan_editor_plan.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_plan_editor_plan.text_changed.connect(_on_plan_editor_text_changed)
	plan_edit_tab.add_child(_plan_editor_plan)
	plan_tabs.add_child(plan_edit_tab)
	plan_tabs.current_tab = 0

	var tasks_col := VBoxContainer.new()
	tasks_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tasks_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tasks_col.add_theme_constant_override("separation", 4)
	split.add_child(tasks_col)
	_plan_tasks_col = tasks_col

	var tasks_label := Label.new()
	tasks_label.text = "Tasks"
	tasks_col.add_child(tasks_label)

	var tasks_tabs := TabContainer.new()
	tasks_tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tasks_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tasks_col.add_child(tasks_tabs)

	var tasks_preview_tab := VBoxContainer.new()
	tasks_preview_tab.name = "Preview"
	tasks_preview_tab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tasks_preview_tab.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_plan_preview_tasks = RichTextLabel.new()
	_plan_preview_tasks.bbcode_enabled = true
	_plan_preview_tasks.selection_enabled = true
	_plan_preview_tasks.scroll_active = true
	_plan_preview_tasks.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_plan_preview_tasks.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tasks_preview_tab.add_child(_plan_preview_tasks)
	tasks_tabs.add_child(tasks_preview_tab)

	var tasks_edit_tab := VBoxContainer.new()
	tasks_edit_tab.name = "Edit"
	tasks_edit_tab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tasks_edit_tab.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_plan_editor_tasks = TextEdit.new()
	_plan_editor_tasks.name = "TasksText"
	_plan_editor_tasks.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_plan_editor_tasks.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_plan_editor_tasks.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_plan_editor_tasks.text_changed.connect(_on_plan_editor_text_changed)
	tasks_edit_tab.add_child(_plan_editor_tasks)
	tasks_tabs.add_child(tasks_edit_tab)
	tasks_tabs.current_tab = 0

	var controls := HBoxContainer.new()
	controls.add_theme_constant_override("separation", 10)
	root.add_child(controls)

	_plan_autoreview_toggle = CheckBox.new()
	_plan_autoreview_toggle.text = "Auto Review"
	_plan_autoreview_toggle.button_pressed = true
	controls.add_child(_plan_autoreview_toggle)

	_plan_review_btn = Button.new()
	_plan_review_btn.name = "ReviewPlan"
	_plan_review_btn.text = "🔁 Review With AI"
	_plan_review_btn.pressed.connect(_on_plan_review_pressed)
	controls.add_child(_plan_review_btn)

	_plan_approve_btn = Button.new()
	_plan_approve_btn.name = "ApprovePlan"
	_plan_approve_btn.text = "✅ Confirm & Execute"
	_plan_approve_btn.pressed.connect(_on_plan_approved)
	controls.add_child(_plan_approve_btn)

	_plan_close_btn = Button.new()
	_plan_close_btn.name = "ClosePlanReview"
	_plan_close_btn.text = "Close"
	_plan_close_btn.pressed.connect(_on_plan_review_close_pressed)
	controls.add_child(_plan_close_btn)

	_plan_editor_status = Label.new()
	_plan_editor_status.text = "Edit the plan/tasks and review with AI."
	root.add_child(_plan_editor_status)

	_plan_review_dialog.popup_centered(Vector2i(1080, 740))
	_plan_review_dialog.grab_focus()
	if is_instance_valid(_plan_editor_plan):
		_plan_editor_plan.grab_focus()
		_plan_editor_plan.set_caret_line(0)
		_plan_editor_plan.set_caret_column(0)

func _load_plan_editor_from_executor() -> void:
	if _plan_editor_plan == null or _plan_editor_tasks == null:
		return
	if not (executor and executor.has_method("get_plan_markdown") and executor.has_method("get_tasks_markdown")):
		return
	_plan_editor_syncing = true
	_plan_editor_plan.text = String(executor.call("get_plan_markdown"))
	_plan_editor_tasks.text = String(executor.call("get_tasks_markdown"))
	_plan_editor_syncing = false
	_sync_plan_tasks_visibility()
	_refresh_plan_editor_previews()
	_plan_editor_dirty = false
	_last_plan_review_fingerprint = _plan_editor_fingerprint()
	_set_plan_editor_status("Edit the plan/tasks and review with AI.")
	_set_plan_editor_buttons_enabled(true)

func _sync_plan_tasks_visibility() -> void:
	var has_tasks := false
	if _plan_editor_tasks != null:
		has_tasks = _plan_editor_tasks.text.strip_edges() != ""
	if _plan_tasks_col != null:
		_plan_tasks_col.visible = has_tasks

func _refresh_plan_editor_previews() -> void:
	var plan_text := ""
	var tasks_text := ""
	if _plan_editor_plan != null:
		plan_text = _plan_editor_plan.text
	if _plan_editor_tasks != null:
		tasks_text = _plan_editor_tasks.text
	if _plan_preview_plan != null:
		_plan_preview_plan.clear()
		_plan_preview_plan.parse_bbcode(_md_to_bbcode(plan_text))
	if _plan_preview_tasks != null:
		_plan_preview_tasks.clear()
		_plan_preview_tasks.parse_bbcode(_md_to_bbcode(tasks_text))

func _persist_plan_editor_to_executor() -> bool:
	if _plan_editor_plan == null or _plan_editor_tasks == null:
		return false
	if not (executor and executor.has_method("set_plan_and_tasks_markdown")):
		return false
	return bool(executor.call("set_plan_and_tasks_markdown", _plan_editor_plan.text, _plan_editor_tasks.text))

func _on_plan_editor_text_changed() -> void:
	if _plan_editor_syncing:
		return
	_plan_editor_dirty = true
	_sync_plan_tasks_visibility()
	_refresh_plan_editor_previews()
	_set_plan_editor_status("Draft changed. Review with AI or confirm.")
	if _plan_autoreview_toggle != null and _plan_autoreview_toggle.button_pressed and _plan_review_timer != null:
		_plan_review_timer.start()

func _on_plan_review_timer_timeout() -> void:
	if not _plan_editor_dirty:
		return
	if _plan_autoreview_toggle != null and not _plan_autoreview_toggle.button_pressed:
		return
	_submit_plan_for_review("Auto review from plan review window.", true)

func _on_plan_review_pressed() -> void:
	_submit_plan_for_review("Manual review from plan review window.", false)

func _submit_plan_for_review(note: String, is_auto: bool) -> void:
	if _plan_review_in_flight:
		return
	if _plan_editor_plan == null or _plan_editor_tasks == null:
		return
	if not _persist_plan_editor_to_executor():
		_set_plan_editor_status("Failed to save plan/tasks before review.")
		return

	var fingerprint := _plan_editor_fingerprint()
	if is_auto and fingerprint == _last_plan_review_fingerprint:
		return

	if not (executor and executor.has_method("request_plan_revision")):
		_set_plan_editor_status("Executor does not support iterative plan review.")
		return

	_plan_review_in_flight = true
	_plan_editor_dirty = false
	_last_plan_review_fingerprint = fingerprint
	_set_plan_editor_buttons_enabled(false)
	_set_plan_editor_status("Sending edited plan/tasks to AI for review...")
	mod_loading.start("Reviewing edited plan…")
	_set_send_button_mode(true)
	if mod_chat and mod_chat.has_method("begin_thinking"):
		mod_chat.call("begin_thinking", "Reviewing edited plan...")
	if mod_chat and mod_chat.has_method("append_user") and not is_auto:
		mod_chat.call("append_user", "🔁 Review edited plan and tasks.")

	executor.call(
		"request_plan_revision",
		_plan_editor_plan.text,
		_plan_editor_tasks.text,
		note
	)

func _plan_editor_fingerprint() -> int:
	var plan_text := ""
	var tasks_text := ""
	if _plan_editor_plan != null:
		plan_text = _plan_editor_plan.text
	if _plan_editor_tasks != null:
		tasks_text = _plan_editor_tasks.text
	return int((plan_text + "\n---\n" + tasks_text).hash())

func _md_to_bbcode(md: String) -> String:
	if mod_markdown and mod_markdown.has_method("to_bbcode"):
		return String(mod_markdown.call("to_bbcode", md))
	return md

func _set_plan_editor_buttons_enabled(enabled: bool) -> void:
	if _plan_review_btn != null:
		_plan_review_btn.disabled = not enabled
	if _plan_approve_btn != null:
		_plan_approve_btn.disabled = not enabled
	if _plan_autoreview_toggle != null:
		_plan_autoreview_toggle.disabled = not enabled
	if _plan_close_btn != null:
		_plan_close_btn.disabled = not enabled

func _set_plan_editor_status(text: String) -> void:
	if _plan_editor_status != null:
		_plan_editor_status.text = text

func _remove_plan_approval_buttons() -> void:
	if _plan_review_timer != null:
		_plan_review_timer.stop()
	if _plan_review_dialog != null:
		_plan_review_dialog.hide()
		_plan_review_dialog.queue_free()
	_plan_review_dialog = null
	_plan_split = null
	_plan_tasks_col = null
	_plan_approve_btn = null
	_plan_review_btn = null
	_plan_editor_plan = null
	_plan_editor_tasks = null
	_plan_preview_plan = null
	_plan_preview_tasks = null
	_plan_editor_status = null
	_plan_autoreview_toggle = null
	_plan_close_btn = null
	_plan_editor_syncing = false
	_plan_editor_dirty = false
	_plan_review_in_flight = false

func _on_plan_review_close_pressed() -> void:
	_remove_plan_approval_buttons()

func _on_plan_approved() -> void:
	if not _persist_plan_editor_to_executor():
		_set_plan_editor_status("Failed to save plan/tasks. Fix and try again.")
		return
	_remove_plan_approval_buttons()

	if mod_chat and mod_chat.has_method("append_user"):
		mod_chat.call("append_user", "✅ Plan confirmed — proceeding with execution.")

	mod_loading.start("Executing plan…")
	_set_send_button_mode(true)
	if mod_chat and mod_chat.has_method("begin_thinking"):
		mod_chat.call("begin_thinking", "Executing approved plan...")

	if executor and executor.has_method("ws_approve_plan_and_continue"):
		executor.call("ws_approve_plan_and_continue")
	elif executor and executor.has_method("approve_plan_and_continue"):
		executor.call("approve_plan_and_continue")

func _on_walkthrough_ready(walkthrough_markdown: String, plan_markdown: String, tasks_markdown: String) -> void:
	_last_walkthrough_md = String(walkthrough_markdown)
	_last_walkthrough_plan_md = String(plan_markdown)
	_last_walkthrough_tasks_md = String(tasks_markdown)
	_walkthrough_notice_pending = true

func _open_walkthrough_dialog() -> void:
	var walkthrough_text := _last_walkthrough_md
	var plan_text := _last_walkthrough_plan_md
	var tasks_text := _last_walkthrough_tasks_md

	if _walkthrough_dialog != null:
		_walkthrough_dialog.hide()
		_walkthrough_dialog.queue_free()
		_walkthrough_dialog = null

	_walkthrough_dialog = AcceptDialog.new()
	_walkthrough_dialog.title = "Walkthrough"
	_walkthrough_dialog.min_size = Vector2(1040, 720)
	_walkthrough_dialog.unresizable = false
	add_child(_walkthrough_dialog)
	_walkthrough_dialog.get_ok_button().text = "Close"

	var root := VBoxContainer.new()
	root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_theme_constant_override("separation", 8)
	_walkthrough_dialog.add_child(root)

	var hint := Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD
	hint.text = "Rendered markdown view."
	root.add_child(hint)

	var combined := RichTextLabel.new()
	combined.bbcode_enabled = true
	combined.selection_enabled = true
	combined.scroll_active = true
	combined.fit_content = false
	combined.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	combined.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	combined.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var sections: Array[String] = []
	sections.append("# Walkthrough\n\n" + walkthrough_text)
	sections.append("# Implementation Plan\n\n" + plan_text)
	sections.append("# Tasks\n\n" + tasks_text)
	combined.clear()
	combined.parse_bbcode(_md_to_bbcode("\n\n----------------------------------------\n\n".join(sections)))
	root.add_child(combined)

	_walkthrough_dialog.popup_centered(Vector2i(1040, 720))
	_walkthrough_dialog.grab_focus()


# Handle model response
func _on_model_response(response_dict: Variant, raw_text: String, _always_trust: bool) -> void:
	mod_loading.stop()
	_set_send_button_mode(false)
	if mod_chat and mod_chat.has_method("end_thinking"):
		mod_chat.call("end_thinking")
	if _plan_review_in_flight:
		_plan_review_in_flight = false
		_set_plan_editor_buttons_enabled(true)
	if _state_store != null and _state_store.state() == STATE_CANCELED:
		return
	_last_raw = raw_text
	_apply_ui_preferences()

	var response: Variant = DREAMAIRI_RESPONSE.from_payload(response_dict, raw_text)
	_last_response = response
	var response_obj: Object = null
	if response is Object:
		response_obj = response as Object
	var commands: Array = []
	var message_text: String = ""
	var meta: Dictionary = {}
	if response_obj != null:
		if response_obj.has_method("get_commands"):
			var c_any: Variant = response_obj.call("get_commands")
			if typeof(c_any) == TYPE_ARRAY:
				commands = c_any as Array
		if response_obj.has_method("get_message_text"):
			message_text = String(response_obj.call("get_message_text"))
		if response_obj.has_method("get_meta_dict"):
			var m_any: Variant = response_obj.call("get_meta_dict")
			if typeof(m_any) == TYPE_DICTIONARY:
				meta = m_any as Dictionary
	if message_text.strip_edges() == "":
		message_text = raw_text
	var action_summary := _actions_summary_from_commands(commands)

	if mod_history:
		mod_history.record_ai(message_text, commands)

	if mod_chat and mod_chat.has_method("append_response"):
		var failed := typeof(response_dict) != TYPE_DICTIONARY
		mod_chat.call("append_response", response, failed, _last_prompt)
	_set_run_response(_active_run_id, message_text, action_summary, meta)
	_append_run_timeline(_active_run_id, "Model Response", "Response received")

	if typeof(response_dict) != TYPE_DICTIONARY:
		if _plan_review_dialog != null:
			_set_plan_editor_status("Plan review failed. Adjust and retry review.")
		if _state_store != null:
			_state_store.mark_failed(message_text)
		if is_instance_valid(retry_button):
			retry_button.visible = true
		mod_markdown.render_markdown("[b]Request failed[/b]\n%s" % message_text)
		_set_run_outcome(_active_run_id, "failed", message_text)
		_set_send_button_mode(false)
		return

	var auto_apply := commands.size() > 0 and not _last_request_planning_mode
	if _state_store != null:
		if commands.size() > 0:
			if auto_apply:
				_state_store.mark_applying("Fast mode: applying generated changes")
			else:
				_state_store.mark_completed("Response ready. Review and apply changes.")
		else:
			_state_store.mark_completed("Completed")
			_set_run_outcome(_active_run_id, "success", "Completed without editor commands")
	if is_instance_valid(cancel_button) and not auto_apply:
		cancel_button.disabled = true
	if is_instance_valid(retry_button):
		retry_button.visible = false
	_set_send_button_mode(false)

	if _stats_store != null:
		var stats: Dictionary = {}
		var stats_any: Variant = _stats_store.call("update_from_meta", meta)
		if typeof(stats_any) == TYPE_DICTIONARY:
			stats = stats_any as Dictionary
		if _settings_dialog and _settings_dialog.has_method("set_last_stats"):
			_settings_dialog.call("set_last_stats", stats)
		_refresh_stats_tab(stats)

	var md_text := message_text.strip_edges()
	if md_text != "":
		mod_markdown.render_markdown(md_text)
	else:
		if commands.size() > 0:
			var summary_md := _spec_to_markdown_summary({"commands": commands})
			mod_markdown.render_markdown(summary_md)
		else:
			mod_markdown.render_markdown("[i](No natural language content returned by the model.)[/i]")

	if _walkthrough_notice_pending and _last_walkthrough_md.strip_edges() != "":
		if mod_chat and mod_chat.has_method("append_system_with_action"):
			mod_chat.call(
				"append_system_with_action",
				"📘 Walkthrough is ready.",
				"Open Walkthrough",
				Callable(self, "_open_walkthrough_dialog")
			)
		elif mod_chat and mod_chat.has_method("append_system"):
			mod_chat.call("append_system", "📘 Walkthrough is ready. Use the command panel to open it.")
		_walkthrough_notice_pending = false

	if commands.size() > 0:
		_last_spec = {"commands": commands}
		if auto_apply:
			_append_run_timeline(_active_run_id, "Applying Changes", "Fast mode auto-apply")
			_apply_review_commands(commands)
		else:
			mod_review.show_review(_last_spec)


# Apply selected commands
func _on_review_apply_selected(keep: Array) -> void:
	if keep.size() == 0:
		_raw_log("[i]No commands selected.[/i]\n")
		return
	if _state_store != null:
		_state_store.mark_applying("Applying selected commands")
	_append_run_timeline(_active_run_id, "Applying Changes", "Applying selected commands")
	_apply_review_commands(keep)


# Apply all commands
func _on_review_apply_all() -> void:
	if not _last_spec.has("commands") or typeof(_last_spec["commands"]) != TYPE_ARRAY:
		return
	if _state_store != null:
		_state_store.mark_applying("Applying all commands")
	_append_run_timeline(_active_run_id, "Applying Changes", "Applying all commands")
	_apply_review_commands(_last_spec["commands"] as Array)

func _apply_review_commands(commands: Array) -> void:
	_apply_commands_stack(commands)

func _apply_commands_stack(commands: Array) -> void:
	if not executor:
		return
	if _is_apply_stack_running:
		if mod_chat:
			mod_chat.append_system("Apply queue is already running.")
		return
	_cancel_apply_stack = false
	_is_apply_stack_running = true
	call_deferred("_apply_commands_stack_deferred", commands.duplicate(true))

func _apply_commands_stack_deferred(commands: Array) -> void:
	var total := commands.size()
	for i in range(total):
		if _cancel_apply_stack:
			break
		var cmd_any: Variant = commands[i]
		if typeof(cmd_any) != TYPE_DICTIONARY:
			continue
		var cmd := cmd_any as Dictionary
		var cmd_type := String(cmd.get("type", "command")).strip_edges()
		var msg := "Applying %d/%d (%s)" % [i + 1, total, cmd_type]
		if _state_store != null:
			_state_store.mark_applying(msg)
		if mod_chat and mod_chat.has_method("begin_thinking"):
			mod_chat.call("begin_thinking", msg)
		_append_run_timeline(_active_run_id, "Applying Changes", msg)
		executor.call(
			"apply_commands_with_raw",
			{"commands": [cmd]},
			false,
			_last_raw,
			_last_prompt,
			false
		)
		await get_tree().process_frame

	_is_apply_stack_running = false
	if mod_chat and mod_chat.has_method("end_thinking"):
		mod_chat.call("end_thinking")
	if _cancel_apply_stack:
		if _state_store != null:
			_state_store.mark_canceled("Apply canceled by user")
		_append_run_timeline(_active_run_id, "Canceled", "Apply stack canceled")
		_cancel_apply_stack = false
	else:
		_append_run_timeline(_active_run_id, "Applying Changes", "Apply stack finished")


# Undo last applied batch
func _on_undo_pressed() -> void:
	if executor and executor.has_method("undo_last_action"):
		var ok = executor.call("undo_last_action")
		if ok:
			_raw_log("[DreamAiri] Changes reverted.\n")
			if is_instance_valid(output_md):
				output_md.append_text("\n[i]DreamAiri: Changes reverted.[/i]\n")
		else:
			_raw_log("[DreamAiri] Nothing to undo.\n")


# Reset session UI + local state
func _on_reset_pressed() -> void:
	# New Chat is cancel-first: stop apply queue + active request before clearing UI/session.
	_cancel_apply_stack = true
	if executor and executor.has_method("cancel_pending_request"):
		executor.call("cancel_pending_request")
	_remove_plan_approval_buttons()

	_reset_session_ui()

	# Let executor reset server/local session id in a consistent order.
	if executor and executor.has_method("reset_session"):
		executor.call("reset_session")

	if mod_history and mod_history.has_method("clear"):
		mod_history.call("clear")
	if mod_chat and mod_chat.has_method("clear"):
		mod_chat.call("clear")


func _reset_session_ui() -> void:
	_last_spec = {}
	_last_raw = ""
	_last_prompt = ""
	_last_response = null
	_last_request_planning_mode = true
	_active_run_id = ""
	_attached_files.clear()
	_file_targets.clear()
	_last_at_index = -1

	if is_instance_valid(hint_label):
		hint_label.text = ""

	if is_instance_valid(output_md):
		output_md.clear()
	if is_instance_valid(output_raw):
		output_raw.text = ""

	var chat_scroll: ScrollContainer = _get_chat_scroll()
	var chat_list: VBoxContainer = _get_chat_list()
	if chat_list:
		for c in chat_list.get_children():
			c.queue_free()
	if _state_store != null:
		_state_store.reset()
	_set_send_button_mode(false)
	if mod_chat and mod_chat.has_method("end_thinking"):
		mod_chat.call("end_thinking")
	if is_instance_valid(retry_timeline):
		retry_timeline.visible = false
		retry_timeline.text = ""
	if is_instance_valid(retry_button):
		retry_button.visible = false


# Insert command suggestion
func _on_cmd_menu_id_pressed(id: int) -> void:
	if not is_instance_valid(prompt_field):
		return
	if id >= 0 and id < CMD_SUGGESTIONS.size():
		prompt_field.text = CMD_SUGGESTIONS[id] + " " + prompt_field.text
		prompt_field.set_caret_column(prompt_field.text.length())


# Watch prompt field for '@' triggers
func _on_prompt_text_changed() -> void:
	if not is_instance_valid(prompt_field):
		return

	var txt := prompt_field.text
	_update_prompt_height(txt)

	if txt.length() == 0:
		return

	if txt[txt.length() - 1] == "@":
		_last_at_index = txt.length() - 1
		_rebuild_file_popup()
		if _file_popup != null and _file_popup.get_item_count() > 0:
			_popup_at_caret()


func _spec_to_markdown_summary(spec: Dictionary) -> String:
	var commands := spec.get("commands", [])
	var counts := _count_by_type(commands)
	var sb := "# AI Plan\n"
	sb += _format_counts_line(counts) + "\n\n"
	sb += "### Steps\n"
	for c in commands:
		if typeof(c) != TYPE_DICTIONARY:
			continue
		sb += "- " + _summarize_cmd(c) + "\n"

	sb += "\n### Code changes\n"
	for c2 in commands:
		if typeof(c2) != TYPE_DICTIONARY:
			continue
		var d: Dictionary = c2
		var t := String(d.get("type", ""))
		if t == "attach_script":
			var code := String(d.get("code", ""))
			if code.strip_edges() != "":
				sb += "\n```gdscript\n" + code.strip_edges() + "\n```\n"
		elif t == "edit_script":
			var new_code := String(d.get("new_code", d.get("code", "")))
			if new_code.strip_edges() != "":
				sb += "\n```gdscript\n" + new_code.strip_edges() + "\n```\n"
	return sb


func _count_by_type(items: Array) -> Dictionary:
	var m := {}
	for it in items:
		if typeof(it) != TYPE_DICTIONARY:
			continue
		var t := String((it as Dictionary).get("type", ""))
		m[t] = int(m.get(t, 0)) + 1
	return m


func _format_counts_line(counts: Dictionary) -> String:
	if counts.size() == 0:
		return "[i]No commands.[/i]"
	var parts: Array = []
	for k in ["create_scene", "open_scene", "add_node", "ensure_node", "ensure_child_node", "set_property", "attach_script", "edit_script", "edit_script_patch", "select_node", "save_scene", "ensure_scene_saved", "ensure_input_action", "instance_scene"]:
		if counts.has(k):
			var n := int(counts[k])
			var entry: String = k
			if n > 1:
				entry += "×" + str(n)
			parts.append(entry)
	var sb := "AI proposed " + str(_sum_counts(counts)) + " commands: "
	for i in range(parts.size()):
		if i > 0:
			sb += ", "
		sb += String(parts[i])
	return sb


func _sum_counts(counts: Dictionary) -> int:
	var s := 0
	for k in counts.keys():
		s += int(counts[k])
	return s


func _summarize_cmd(d: Dictionary) -> String:
	var t := String(d.get("type", ""))
	match t:
		"create_scene":
			return "Create scene @ " + String(d.get("path", "")) + " (root=" + String(d.get("root_type", "")) + ")"
		"add_node":
			return String(d.get("node_type", "")) + " \"" + String(d.get("name", "")) + "\" under " + String(d.get("parent", ""))
		"ensure_node", "ensure_child_node":
			return "Ensure " + String(d.get("node_type", "")) + " \"" + String(d.get("name", "")) + "\" under " + String(d.get("parent", ""))
		"ensure_collision_shape":
			return "Ensure collision shape exists on " + String(d.get("target", ""))
		"ensure_sprite_texture":
			return "Ensure sprite texture exists on " + String(d.get("target", ""))
		"ensure_signal_connection":
			return "Ensure signal " + String(d.get("signal", "")) + " is connected"
		"set_property":
			return str(d.get("property", "")) + " = " + str(d.get("value", ""))
		"attach_script":
			return "Attach script to " + String(d.get("target", "")) + " → " + String(d.get("path", ""))
		"edit_script":
			return "Edit script @ " + String(d.get("path", ""))
		"edit_script_patch":
			return "Patch script @ " + String(d.get("path", ""))
		"open_scene":
			return "Open scene " + String(d.get("path", ""))
		"save_scene", "ensure_scene_saved":
			return "Save scene " + String(d.get("path", ""))
		"ensure_input_action":
			return "Ensure input action " + String(d.get("action", ""))
		"select_node":
			return "Select " + String(d.get("name", d.get("target", "")))
		"instance_scene":
			return "Instance " + String(d.get("scene_path", "")) + " as \"" + String(d.get("name", "")) + "\""
		_:
			return JSON.stringify(d)


func _update_prompt_height(_t := "") -> void:
	if not is_instance_valid(prompt_field):
		return
	var lines := max(1, min(8, prompt_field.get_line_count()))
	prompt_field.custom_minimum_size = Vector2(0, 22 * lines)


func _raw_log(s: String) -> void:
	if is_instance_valid(output_raw):
		output_raw.text += s
		output_raw.scroll_vertical = output_raw.get_line_count()

func _on_validation_report_ready(report: Dictionary) -> void:
	if typeof(report) != TYPE_DICTIONARY:
		return
	var summary := String(report.get("summary", "Validation finished."))
	var blocking := bool(report.get("has_blocking_errors", false))
	var warnings_count := 0
	if report.has("warnings") and typeof(report["warnings"]) == TYPE_ARRAY:
		warnings_count = (report["warnings"] as Array).size()
	var blocking_label := "blocking errors" if blocking else "ok"
	_append_run_timeline(_active_run_id, "Validation", summary)
	if mod_chat and (blocking or warnings_count > 0):
		mod_chat.append_system("Validation: %s (%s)" % [summary, blocking_label])
	if is_instance_valid(output_md) and (blocking or warnings_count > 0):
		output_md.append_text("\n[i]Validation[/i]: %s (%s)\n" % [summary, blocking_label])
	if _state_store != null:
		var executed := int(report.get("executed", 0))
		if blocking:
			if executed > 0:
				_state_store.mark_completed_with_warnings(summary)
			else:
				_state_store.mark_failed(summary)
			if is_instance_valid(retry_button):
				retry_button.visible = true
			if is_instance_valid(retry_timeline):
				var lines: Array[String] = []
				lines.append("Validation details:")
				var command_results := report.get("command_results", []) as Array
				for r_any in command_results:
					if typeof(r_any) != TYPE_DICTIONARY:
						continue
					var r := r_any as Dictionary
					if bool(r.get("success", false)):
						continue
					lines.append("- %s: %s" % [String(r.get("type", "command")), String(r.get("message", "failed"))])
				var errors := report.get("errors", []) as Array
				for e in errors:
					lines.append("- " + String(e))
				retry_timeline.text = "\n".join(lines)
				retry_timeline.visible = true
			_set_run_outcome(_active_run_id, ("warnings" if executed > 0 else "failed"), summary)
		elif warnings_count > 0:
			_state_store.mark_completed_with_warnings(summary)
			_set_run_outcome(_active_run_id, "warnings", summary)
		else:
			_state_store.mark_completed(summary)
			_set_run_outcome(_active_run_id, "success", summary)
	if is_instance_valid(cancel_button):
		cancel_button.disabled = true

func _on_executor_request_started(model: String, _prompt: String) -> void:
	if _state_store != null:
		var model_name := model if model.strip_edges() != "" else "server-default"
		_state_store.mark_working("Model is working (%s)" % model_name)
	_append_run_timeline(_active_run_id, "Model Working", model)
	_set_send_button_mode(true)
	if mod_chat and mod_chat.has_method("begin_thinking"):
		mod_chat.call("begin_thinking", "DreamAiri is thinking...")
	if is_instance_valid(cancel_button):
		cancel_button.disabled = false

func _on_executor_request_finished(ok: bool, elapsed_ms: int, _size_b: int) -> void:
	if not ok and _state_store != null and _state_store.state() != STATE_CANCELED:
		_state_store.mark_failed("Request failed after %.2fs" % [float(elapsed_ms) / 1000.0])
		if is_instance_valid(retry_button):
			retry_button.visible = true
		_set_run_outcome(_active_run_id, "failed", "Request failed after %.2fs" % [float(elapsed_ms) / 1000.0])
	_append_run_timeline(_active_run_id, "Request Finished", ("ok" if ok else "failed"))
	if mod_chat and mod_chat.has_method("end_thinking"):
		mod_chat.call("end_thinking")
	_set_send_button_mode(false)
	if is_instance_valid(cancel_button):
		cancel_button.disabled = true

func _on_executor_request_canceled() -> void:
	mod_loading.stop()
	if mod_chat and mod_chat.has_method("end_thinking"):
		mod_chat.call("end_thinking")
	_set_send_button_mode(false)
	if _state_store != null:
		_state_store.mark_canceled("Canceled by user")
	if is_instance_valid(cancel_button):
		cancel_button.disabled = true
	if mod_chat:
		mod_chat.append_system("Request canceled.")
	_set_run_outcome(_active_run_id, "canceled", "Canceled by user")
	_append_run_timeline(_active_run_id, "Canceled", "Canceled by user")

func _on_executor_cloud_request_registered(request_id: String) -> void:
	var rid := request_id.strip_edges()
	if rid == "" or _active_run_id.strip_edges() == "":
		return
	_update_run(_active_run_id, {"request_id": rid})
	_run_id_by_request_id[rid] = _active_run_id

func _on_cancel_pressed() -> void:
	_cancel_apply_stack = true
	mod_loading.stop()
	if mod_chat and mod_chat.has_method("end_thinking"):
		mod_chat.call("end_thinking")
	_set_send_button_mode(false)
	if executor and executor.has_method("cancel_pending_request"):
		executor.call("cancel_pending_request")
	else:
		if _state_store != null:
			_state_store.mark_canceled("Canceled by user")
		_set_run_outcome(_active_run_id, "canceled", "Canceled by user")
		_append_run_timeline(_active_run_id, "Canceled", "Canceled by user")
	if is_instance_valid(cancel_button):
		cancel_button.disabled = true

func _on_retry_pressed() -> void:
	if _last_prompt.strip_edges() == "":
		return
	if executor and executor.has_method("run_request_from_settings"):
		var use_planning_mode := _is_planning_execution_mode()
		_last_request_planning_mode = use_planning_mode
		mod_loading.start("Retrying…")
		_apply_ui_preferences()
		_set_send_button_mode(true)
		if mod_chat and mod_chat.has_method("begin_thinking"):
			mod_chat.call("begin_thinking", "DreamAiri is retrying...")
		var next_attempt := 2
		var idx := _find_run_index(_active_run_id)
		if idx >= 0 and typeof(_runs[idx]) == TYPE_DICTIONARY:
			var run := _runs[idx] as Dictionary
			var attempts := run.get("attempts", []) as Array
			next_attempt = max(2, attempts.size() + 1)
		_append_run_attempt(_active_run_id, next_attempt, next_attempt, "Manual retry")
		_append_run_timeline(_active_run_id, "Auto-retry", "Manual retry triggered")
		if _state_store != null:
			var provider_label := "model"
			if _settings_store != null:
				provider_label = _settings_store.get_provider()
			_state_store.begin_request(provider_label)
			if use_planning_mode and executor.has_method("begin_new_plan_cycle"):
				executor.call("begin_new_plan_cycle")
			if is_instance_valid(cancel_button):
				cancel_button.disabled = false
			if is_instance_valid(retry_button):
				retry_button.visible = false
			executor.call(
				"run_request_from_settings",
				_last_prompt,
				false,
				false,
				Callable(self, "_on_model_response"),
				use_planning_mode
			)

func _on_state_timer_tick() -> void:
	if _state_store == null:
		return
	_status_phase = (_status_phase + 1) % 4
	_on_state_changed(_state_store.snapshot())

func _on_state_changed(snapshot: Dictionary) -> void:
	var state_name := String(snapshot.get("state_name", "Idle"))
	var busy := state_name in ["Sending", "Working", "Auto-retry", "Applying"]
	_set_send_button_mode(busy)
	if is_instance_valid(status_pill):
		status_pill.text = "%s %s" % [_state_icon(state_name), state_name]
	if is_instance_valid(header_status_pill):
		header_status_pill.text = "%s %s" % [_state_icon(state_name), state_name]
	if is_instance_valid(status_detail):
		status_detail.text = String(snapshot.get("message", ""))
	if is_instance_valid(header_status_detail):
		header_status_detail.text = String(snapshot.get("message", ""))
	var sec := float(snapshot.get("elapsed_seconds", 0.0))
	if is_instance_valid(status_elapsed):
		if sec > 0.0:
			status_elapsed.text = "%.1fs" % sec
		else:
			status_elapsed.text = ""
	if is_instance_valid(header_status_elapsed):
		if sec > 0.0:
			header_status_elapsed.text = "%.1fs" % sec
		else:
			header_status_elapsed.text = ""
	if is_instance_valid(cancel_button):
		var terminal := state_name in ["Completed", "Completed with warnings", "Failed", "Canceled", "Idle"]
		if terminal:
			cancel_button.disabled = true
	if is_instance_valid(retry_timeline):
		var retries := snapshot.get("retries", []) as Array
		if retries.is_empty():
			retry_timeline.visible = false
		else:
			retry_timeline.visible = true
			var lines: Array[String] = []
			for retry_any in retries:
				if typeof(retry_any) != TYPE_DICTIONARY:
					continue
				var retry := retry_any as Dictionary
				var attempt := int(retry.get("attempt", 0))
				var max_attempts := int(retry.get("max_attempts", 0))
				var reason := String(retry.get("reason", "retry")).strip_edges()
				lines.append("Attempt %d/%d -> %s" % [attempt, max_attempts, reason])
			if not lines.is_empty():
				retry_timeline.text = "\n".join(lines)

func _set_send_button_mode(is_busy: bool) -> void:
	if not is_instance_valid(send_button):
		return
	send_button.disabled = false
	if is_busy:
		send_button.text = "Cancel"
		send_button.tooltip_text = "Cancel current request"
	else:
		send_button.text = "Send ➤"
		send_button.tooltip_text = "Send message (Ctrl+Enter)"

func _state_icon(state_name: String) -> String:
	match state_name:
		"Sending":
			return ">"
		"Working":
			var frames := ["|", "/", "-", "\\"]
			return frames[_status_phase]
		"Auto-retry":
			var retry_frames := ["r", "R", "r", "R"]
			return retry_frames[_status_phase]
		"Applying":
			return "+"
		"Completed":
			return "OK"
		"Completed with warnings":
			return "!"
		"Failed":
			return "X"
		"Canceled":
			return "-"
		_:
			return "."

func _on_chat_retry_requested(prompt: String) -> void:
	if prompt.strip_edges() == "":
		return
	_last_prompt = prompt
	_on_retry_pressed()

func _actions_summary_from_commands(commands: Array) -> String:
	var counts := {
		"inputs": 0,
		"nodes": 0,
		"scripts": 0,
		"saves": 0,
	}
	for cmd_any in commands:
		if typeof(cmd_any) != TYPE_DICTIONARY:
			continue
		var cmd := cmd_any as Dictionary
		var t := String(cmd.get("type", "")).strip_edges().to_lower()
		if t in ["configure_input_action", "ensure_input_action"]:
			counts["inputs"] = int(counts["inputs"]) + 1
		elif t in ["add_node", "ensure_node", "ensure_child_node", "create_scene", "instance_scene"]:
			counts["nodes"] = int(counts["nodes"]) + 1
		elif t in ["attach_script", "edit_script", "edit_script_patch"]:
			counts["scripts"] = int(counts["scripts"]) + 1
		elif t in ["save_scene", "ensure_scene_saved"]:
			counts["saves"] = int(counts["saves"]) + 1
	var parts: Array[String] = []
	if int(counts["inputs"]) > 0:
		parts.append("Configured inputs (%d)" % int(counts["inputs"]))
	if int(counts["nodes"]) > 0:
		parts.append("Added nodes (%d)" % int(counts["nodes"]))
	if int(counts["scripts"]) > 0:
		parts.append("Attached scripts (%d)" % int(counts["scripts"]))
	if int(counts["saves"]) > 0:
		parts.append("Saved scene (%d)" % int(counts["saves"]))
	return " • ".join(parts)

func _new_run_id() -> String:
	_run_seq += 1
	return "run_%d_%d" % [int(Time.get_unix_time_from_system()), _run_seq]

func _create_run(prompt: String, full_prompt: String) -> void:
	var now := int(Time.get_unix_time_from_system())
	var run := {
		"id": _new_run_id(),
		"prompt": prompt,
		"full_prompt": full_prompt,
		"created_unix": now,
		"updated_unix": now,
		"outcome": "running",
		"message": "",
		"actions_summary": "",
		"request_id": "",
		"meta": {},
		"timeline": [],
		"attempts": [{
			"attempt": 1,
			"max_attempts": 1,
			"reason": "initial request",
			"time": Time.get_datetime_string_from_system(),
		}],
	}
	_active_run_id = String(run.get("id", ""))
	_upsert_run(run)
	_selected_run_id = _active_run_id

func _find_run_index(run_id: String) -> int:
	if run_id.strip_edges() == "":
		return -1
	for i in range(_runs.size()):
		if typeof(_runs[i]) != TYPE_DICTIONARY:
			continue
		var r := _runs[i] as Dictionary
		if String(r.get("id", "")) == run_id:
			return i
	return -1

func _upsert_run(run: Dictionary) -> void:
	var run_id := String(run.get("id", "")).strip_edges()
	if run_id == "":
		return
	var idx := _find_run_index(run_id)
	if idx >= 0:
		_runs[idx] = run.duplicate(true)
	else:
		_runs.append(run.duplicate(true))
	if _runs.size() > 50:
		var start := _runs.size() - 50
		_runs = _runs.slice(start, _runs.size())
	_persist_runs()
	_refresh_runs_ui()

func _update_run(run_id: String, patch: Dictionary) -> void:
	var idx := _find_run_index(run_id)
	if idx < 0:
		return
	if typeof(_runs[idx]) != TYPE_DICTIONARY:
		return
	var run := (_runs[idx] as Dictionary).duplicate(true)
	for k in patch.keys():
		run[k] = patch[k]
	run["updated_unix"] = int(Time.get_unix_time_from_system())
	_runs[idx] = run
	_persist_runs()
	_refresh_runs_ui()

func _append_run_timeline(run_id: String, phase: String, detail: String = "") -> void:
	var idx := _find_run_index(run_id)
	if idx < 0:
		return
	var run := (_runs[idx] as Dictionary).duplicate(true)
	var timeline := run.get("timeline", []) as Array
	timeline.append({
		"phase": phase,
		"detail": detail,
		"time": Time.get_datetime_string_from_system(),
	})
	run["timeline"] = timeline
	_runs[idx] = run
	_persist_runs()
	_refresh_runs_ui()

func _append_run_attempt(run_id: String, attempt: int, max_attempts: int, reason: String) -> void:
	var idx := _find_run_index(run_id)
	if idx < 0:
		return
	var run := (_runs[idx] as Dictionary).duplicate(true)
	var attempts := run.get("attempts", []) as Array
	attempts.append({
		"attempt": max(1, attempt),
		"max_attempts": max(1, max_attempts),
		"reason": reason,
		"time": Time.get_datetime_string_from_system(),
	})
	run["attempts"] = attempts
	_runs[idx] = run
	_persist_runs()
	_refresh_runs_ui()

func _set_run_response(run_id: String, message_text: String, actions_summary: String, meta: Dictionary) -> void:
	if run_id.strip_edges() == "":
		return
	var request_id := String(meta.get("request_id", "")).strip_edges()
	var patch := {
		"message": message_text,
		"actions_summary": actions_summary,
		"meta": meta.duplicate(true),
		"request_id": request_id,
	}
	_update_run(run_id, patch)
	if request_id != "":
		_run_id_by_request_id[request_id] = run_id

func _set_run_outcome(run_id: String, outcome: String, detail: String = "") -> void:
	if run_id.strip_edges() == "":
		return
	_update_run(run_id, {"outcome": outcome})
	if detail.strip_edges() != "":
		_append_run_timeline(run_id, "Outcome", detail)

func _persist_runs() -> void:
	if _runs_store != null and _runs_store.has_method("save_runs"):
		_runs_store.call("save_runs", _runs)

func _run_outcome_icon(outcome: String) -> String:
	match outcome:
		"success":
			return "OK"
		"warnings":
			return "!"
		"failed":
			return "X"
		"canceled":
			return "-"
		"running":
			return "~"
		_:
			return "."

func _short_prompt_title(prompt: String) -> String:
	var t := prompt.strip_edges()
	if t.length() <= 48:
		return t
	return t.substr(0, 48) + "..."

func _refresh_runs_ui() -> void:
	if runs_list == null:
		return
	var previous_selected := _selected_run_id
	runs_list.clear()
	for i in range(_runs.size() - 1, -1, -1):
		if typeof(_runs[i]) != TYPE_DICTIONARY:
			continue
		var run := _runs[i] as Dictionary
		var outcome := String(run.get("outcome", "running"))
		var prompt := _short_prompt_title(String(run.get("prompt", "")))
		var item_text := "%s  %s" % [_run_outcome_icon(outcome), prompt]
		runs_list.add_item(item_text)
		var idx := runs_list.item_count - 1
		runs_list.set_item_metadata(idx, String(run.get("id", "")))
		if String(run.get("id", "")) == previous_selected:
			runs_list.select(idx)
	if runs_list.item_count == 0:
		if run_detail != null:
			run_detail.text = "No runs yet."
		return
	if runs_list.get_selected_items().is_empty():
		runs_list.select(0)
		var md := runs_list.get_item_metadata(0)
		if typeof(md) == TYPE_STRING:
			_selected_run_id = String(md)
	_render_selected_run_detail()

func _render_selected_run_detail() -> void:
	if run_detail == null:
		return
	var idx := _find_run_index(_selected_run_id)
	if idx < 0 or typeof(_runs[idx]) != TYPE_DICTIONARY:
		run_detail.text = "Select a run to inspect details."
		return
	var run := _runs[idx] as Dictionary
	var lines: Array[String] = []
	lines.append("[b]Prompt[/b]")
	lines.append(String(run.get("prompt", "")).strip_edges())
	lines.append("")
	lines.append("[b]Outcome[/b]: %s" % String(run.get("outcome", "running")))
	var request_id := String(run.get("request_id", "")).strip_edges()
	if request_id != "":
		lines.append("[b]Request ID[/b]: %s" % request_id)
	var actions_summary := String(run.get("actions_summary", "")).strip_edges()
	if actions_summary != "":
		lines.append("[b]Actions[/b]: %s" % actions_summary)
	lines.append("")
	lines.append("[b]Timeline[/b]")
	var timeline := run.get("timeline", []) as Array
	if timeline.is_empty():
		lines.append("- No timeline events.")
	else:
		for step_any in timeline:
			if typeof(step_any) != TYPE_DICTIONARY:
				continue
			var step := step_any as Dictionary
			lines.append("- %s: %s" % [String(step.get("phase", "")), String(step.get("detail", ""))])
	lines.append("")
	lines.append("[b]Attempts[/b]")
	var attempts := run.get("attempts", []) as Array
	if attempts.is_empty():
		lines.append("- Attempt #1")
	else:
		for a_any in attempts:
			if typeof(a_any) != TYPE_DICTIONARY:
				continue
			var a := a_any as Dictionary
			lines.append("- Attempt %d/%d -> %s" % [int(a.get("attempt", 1)), int(a.get("max_attempts", 1)), String(a.get("reason", ""))])
	run_detail.text = "\n".join(lines)

func _on_run_selected(index: int) -> void:
	if runs_list == null:
		return
	var md := runs_list.get_item_metadata(index)
	if typeof(md) != TYPE_STRING:
		return
	_selected_run_id = String(md)
	_render_selected_run_detail()

func _on_export_run_pressed() -> void:
	var idx := _find_run_index(_selected_run_id)
	if idx < 0 or typeof(_runs[idx]) != TYPE_DICTIONARY:
		return
	var run := _runs[idx] as Dictionary
	var lines: Array[String] = []
	lines.append("DreamAiri Run Export")
	lines.append("run_id: " + String(run.get("id", "")))
	var request_id := String(run.get("request_id", "")).strip_edges()
	if request_id != "":
		lines.append("request_id: " + request_id)
	lines.append("outcome: " + String(run.get("outcome", "running")))
	lines.append("prompt: " + String(run.get("prompt", "")).strip_edges())
	lines.append("message: " + String(run.get("message", "")).strip_edges())
	lines.append("actions: " + String(run.get("actions_summary", "")).strip_edges())
	DisplayServer.clipboard_set("\n".join(lines))

func _on_view_run_chat_pressed() -> void:
	if body_tabs != null and tab_chat != null:
		body_tabs.current_tab = body_tabs.get_tab_idx_from_control(tab_chat)

func _refresh_stats_tab(forced_stats: Dictionary = {}) -> void:
	if stats_label == null:
		return
	var stats: Dictionary = forced_stats
	if stats.is_empty() and _stats_store != null and _stats_store.has_method("get_stats"):
		var any_stats: Variant = _stats_store.call("get_stats")
		if typeof(any_stats) == TYPE_DICTIONARY:
			stats = any_stats as Dictionary
	if stats.is_empty():
		stats_label.text = "No usage snapshot yet."
		if stats_pct_label != null:
			stats_pct_label.text = ""
		if stats_bar != null:
			stats_bar.value = 1.0
		if stats_countdown_label != null:
			stats_countdown_label.text = ""
		if stats_session_label != null:
			stats_session_label.text = ""
		if stats_session_bar != null:
			stats_session_bar.value = 1.0
		if stats_session_reset_label != null:
			stats_session_reset_label.text = ""
		if stats_week_label != null:
			stats_week_label.text = ""
		if stats_week_bar != null:
			stats_week_bar.value = 1.0
		if stats_week_reset_label != null:
			stats_week_reset_label.text = ""
		return

	var tier := String(stats.get("tier", "")).strip_edges()
	stats_label.text = "Tier: %s" % tier.capitalize() if tier != "" else ""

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

	if stats_bar != null:
		stats_bar.value = remaining
	if stats_pct_label != null:
		var pct := int(remaining * 100)
		var suffix := " — Get More" if low else ""
		stats_pct_label.text = "30d: %d%% remaining%s" % [pct, suffix]
	if stats_countdown_label != null:
		stats_countdown_label.text = _format_countdown(renews_at) if renews_at != "" else ""

	var session := stats.get("session", {}) as Dictionary
	if stats_session_label != null and stats_session_bar != null and stats_session_reset_label != null:
		if session.is_empty():
			stats_session_label.text = ""
			stats_session_bar.value = 1.0
			stats_session_reset_label.text = ""
		else:
			var s_remaining := float(session.get("remaining_ratio", 1.0))
			var s_hours := int(session.get("window_hours", 5))
			var s_reset := String(session.get("reset_at", "")).strip_edges()
			stats_session_bar.value = s_remaining
			var s_pct := int(s_remaining * 100)
			stats_session_label.text = "Session (%dh): %d%% left" % [s_hours, s_pct]
			stats_session_reset_label.text = _format_reset_clock(s_reset)

	var week := stats.get("week", {}) as Dictionary
	if stats_week_label != null and stats_week_bar != null and stats_week_reset_label != null:
		if week.is_empty():
			stats_week_label.text = ""
			stats_week_bar.value = 1.0
			stats_week_reset_label.text = ""
		else:
			var w_remaining := float(week.get("remaining_ratio", 1.0))
			var w_reset := String(week.get("reset_at", "")).strip_edges()
			stats_week_bar.value = w_remaining
			var w_pct := int(w_remaining * 100)
			stats_week_label.text = "Week (7d): %d%% left" % w_pct
			stats_week_reset_label.text = _format_reset_clock(w_reset)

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

# Human-friendly "try again at 3:42 PM" style reset hint.
# Takes UTC RFC3339, formats local clock + short relative.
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

	# Convert to local clock using local timezone offset
	var local_bias := int(Time.get_time_zone_from_system().get("bias", 0)) * 60  # minutes→seconds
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

func _on_stats_refresh_pressed() -> void:
	if _stats_store != null and _stats_store.has_method("load_stats"):
		var stats_any: Variant = _stats_store.call("load_stats")
		if typeof(stats_any) == TYPE_DICTIONARY:
			_refresh_stats_tab(stats_any as Dictionary)


func _create_file_popup() -> void:
	_file_popup = PopupMenu.new()
	_file_popup.name = "FilePopup"
	add_child(_file_popup)
	_file_popup.id_pressed.connect(_on_file_popup_id_pressed)


func _rebuild_file_popup() -> void:
	if _file_popup == null:
		return

	_file_popup.clear()
	_file_targets.clear()

	var targets: Array = []

	if editor_interface != null and editor_interface.has_method("get_edited_scene_root"):
		var root = editor_interface.call("get_edited_scene_root")
		if root != null and root is Node:
			var scene_path := String(root.scene_file_path)
			if scene_path != "":
				targets.append({
					"label": "%s (scene)" % scene_path.get_file(),
					"path": scene_path,
					"kind": "scene"
				})

	if editor_interface != null and editor_interface.has_method("get_script_editor"):
		var se = editor_interface.call("get_script_editor")
		if se != null:
			var scripts: Array = []
			if se.has_method("get_open_scripts"):
				var tmp = se.call("get_open_scripts")
				if typeof(tmp) == TYPE_ARRAY:
					scripts = tmp
			elif se.has_method("get_current_script"):
				var cur = se.call("get_current_script")
				if cur != null:
					scripts = [cur]

			for scr in scripts:
				if scr is Script:
					var path := String(scr.resource_path)
					if path != "":
						targets.append({
							"label": "%s (script)" % path.get_file(),
							"path": path,
							"kind": "script"
						})

	for i in range(targets.size()):
		var info: Dictionary = targets[i]
		_file_targets.append(info)
		var label := String(info.get("label", "item %d" % i))
		_file_popup.add_item(label, i)


func _on_file_popup_id_pressed(id: int) -> void:
	if id < 0 or id >= _file_targets.size():
		return
	if not is_instance_valid(prompt_field):
		return

	var info: Dictionary = _file_targets[id]
	var path := String(info.get("path", ""))
	var kind := String(info.get("kind", ""))

	var text := prompt_field.text

	if _last_at_index >= 0 and _last_at_index < text.length():
		var before := text.substr(0, _last_at_index)
		var after := text.substr(_last_at_index + 1, text.length() - _last_at_index - 1)
		var file_name := path.get_file()
		var alias := "@" + file_name
		prompt_field.text = before + alias + after
		prompt_field.set_caret_column(prompt_field.text.length())

	_last_at_index = -1

	var exists := false
	for f in _attached_files:
		if String(f.get("path", "")) == path:
			exists = true
			break
	if not exists and path != "":
		_attached_files.append({"path": path, "kind": kind})

	if is_instance_valid(hint_label):
		if _attached_files.size() > 0:
			var names: Array = []
			for f in _attached_files:
				var p := String(f.get("path", ""))
				names.append(p.get_file())
			hint_label.text = "Attached: " + ", ".join(names)
		else:
			hint_label.text = ""


func _build_prompt_with_attachments(base_prompt: String) -> String:
	if _attached_files.is_empty():
		return base_prompt

	var sb := "# Attached project files (read-only)\n\n"
	var idx := 1

	for f in _attached_files:
		var path := String(f.get("path", ""))
		var kind := String(f.get("kind", ""))
		if path == "":
			continue
		var content := _read_file_text(path)
		if content.strip_edges() == "":
			continue

		var lang := "text"
		if path.ends_with(".gd"):
			lang = "gdscript"
		elif path.ends_with(".tscn") or path.ends_with(".tres"):
			lang = "text"

		sb += "%d) %s (%s)\n" % [idx, path, kind]
		sb += "```%s\n%s\n```\n\n" % [lang, content]
		idx += 1

	if idx == 1:
		return base_prompt

	sb += "\n---\n\n"
	sb += base_prompt
	return sb


func _read_file_text(path: String) -> String:
	if path == "" or not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var txt := f.get_as_text()
	f.close()
	return txt


func _popup_at_caret() -> void:
	if _file_popup == null or not is_instance_valid(prompt_field):
		return

	var caret_pos_local: Vector2 = prompt_field.get_caret_draw_pos()
	var global_rect: Rect2 = prompt_field.get_global_rect()
	var screen_pos: Vector2 = global_rect.position + caret_pos_local + Vector2(0, prompt_field.get_line_height())
	var popup_rect := Rect2i(Vector2i(screen_pos), Vector2i(220, 140))
	_file_popup.popup(popup_rect)
