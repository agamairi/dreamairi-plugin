@tool
extends Node

var output_md: RichTextLabel
var send_button: Button
var undo_button: Button
var timer: Timer

var _phase := 0
var _active := false

func setup(output: RichTextLabel, send_btn: Button, undo_btn: Button, host: Node) -> void:
	output_md = output
	send_button = send_btn
	undo_button = undo_btn
	timer = host.get_node_or_null("LoadingTimer")
	if timer == null:
		timer = Timer.new()
		timer.name = "LoadingTimer"
		timer.wait_time = 0.3
		timer.one_shot = false
		host.add_child(timer)
	if not timer.is_connected("timeout", Callable(self, "_tick")):
		timer.timeout.connect(_tick)

func start(message: String) -> void:
	_active = true
	_phase = 0
	# Keep send enabled: the dock reuses it as "Cancel" during active requests.
	if send_button: send_button.disabled = false
	if undo_button: undo_button.disabled = true
	if output_md:
		output_md.clear()
		var base := message if message != "" else "Thinking…"
		output_md.parse_bbcode("[i]" + base + "[/i]")
	if timer: timer.start()

func stop() -> void:
	_active = false
	if timer: timer.stop()
	if send_button: send_button.disabled = false
	if undo_button: undo_button.disabled = false

func _tick() -> void:
	if not _active or output_md == null: return
	_phase = (_phase + 1) % 4
	var dots := ""
	for i in range(_phase): dots += "."
	output_md.clear()
	output_md.parse_bbcode("[i]Thinking" + dots + "[/i]")
