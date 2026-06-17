@tool
extends Node
class_name DARequestStateStore

enum RequestState {
	IDLE,
	SENDING,
	WORKING,
	RETRYING,
	APPLYING,
	COMPLETED,
	COMPLETED_WARNINGS,
	FAILED,
	CANCELED,
}

signal state_changed(snapshot: Dictionary)

var _state: int = RequestState.IDLE
var _message: String = "Idle"
var _started_at_msec: int = 0
var _ended_at_msec: int = 0
var _retries: Array = []
var _last_error: String = ""

func reset() -> void:
	_state = RequestState.IDLE
	_message = "Idle"
	_started_at_msec = 0
	_ended_at_msec = 0
	_retries.clear()
	_last_error = ""
	_emit()

func begin_request(model: String) -> void:
	_state = RequestState.SENDING
	_message = "Sending request to %s" % model
	_started_at_msec = Time.get_ticks_msec()
	_ended_at_msec = 0
	_retries.clear()
	_last_error = ""
	_emit()

func mark_working(detail: String = "") -> void:
	_state = RequestState.WORKING
	_message = detail if detail.strip_edges() != "" else "Model is working"
	if _started_at_msec <= 0:
		_started_at_msec = Time.get_ticks_msec()
	_ended_at_msec = 0
	_emit()

func mark_retry(reason: String, attempt: int, max_attempts: int) -> void:
	_state = RequestState.RETRYING
	_message = "Retry %d/%d in progress" % [attempt, max_attempts]
	if _started_at_msec <= 0:
		_started_at_msec = Time.get_ticks_msec()
	_ended_at_msec = 0
	_retries.append({
		"attempt": attempt,
		"max_attempts": max_attempts,
		"reason": reason,
		"time": Time.get_datetime_string_from_system(),
	})
	_emit()

func mark_applying(detail: String = "Applying editor changes") -> void:
	_state = RequestState.APPLYING
	_message = detail
	if _started_at_msec <= 0:
		_started_at_msec = Time.get_ticks_msec()
	_ended_at_msec = 0
	_emit()

func mark_completed(detail: String = "Completed") -> void:
	_state = RequestState.COMPLETED
	_message = detail
	_ended_at_msec = Time.get_ticks_msec()
	_emit()

func mark_completed_with_warnings(detail: String = "Completed with warnings") -> void:
	_state = RequestState.COMPLETED_WARNINGS
	_message = detail
	_ended_at_msec = Time.get_ticks_msec()
	_emit()

func mark_failed(detail: String = "Failed") -> void:
	_state = RequestState.FAILED
	_message = detail
	_last_error = detail
	_ended_at_msec = Time.get_ticks_msec()
	_emit()

func mark_canceled(detail: String = "Canceled") -> void:
	_state = RequestState.CANCELED
	_message = detail
	_ended_at_msec = Time.get_ticks_msec()
	_emit()

func state() -> int:
	return _state

func message() -> String:
	return _message

func retries() -> Array:
	return _retries.duplicate(true)

func elapsed_seconds() -> float:
	if _started_at_msec <= 0:
		return 0.0
	var end_ms := _ended_at_msec
	if end_ms <= 0:
		end_ms = Time.get_ticks_msec()
	return max(0.0, float(end_ms - _started_at_msec) / 1000.0)

func snapshot() -> Dictionary:
	return {
		"state": _state,
		"state_name": _state_name(_state),
		"message": _message,
		"started_at_msec": _started_at_msec,
		"ended_at_msec": _ended_at_msec,
		"elapsed_seconds": elapsed_seconds(),
		"retries": _retries.duplicate(true),
		"last_error": _last_error,
	}

func _emit() -> void:
	emit_signal("state_changed", snapshot())

func _state_name(v: int) -> String:
	match v:
		RequestState.IDLE:
			return "Idle"
		RequestState.SENDING:
			return "Sending"
		RequestState.WORKING:
			return "Working"
		RequestState.RETRYING:
			return "Auto-retry"
		RequestState.APPLYING:
			return "Applying"
		RequestState.COMPLETED:
			return "Completed"
		RequestState.COMPLETED_WARNINGS:
			return "Completed with warnings"
		RequestState.FAILED:
			return "Failed"
		RequestState.CANCELED:
			return "Canceled"
		_:
			return "Unknown"
