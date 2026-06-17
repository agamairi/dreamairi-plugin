@tool
extends Node
class_name DreamAiriRunsStore

const RUNS_PATH := "user://dreamairi_runs.json"
const MAX_RUNS := 50

var _runs: Array = []
var _writes_disabled: bool = false
var _warned_write_failure: bool = false

func _init() -> void:
	_runs = load_runs()

func load_runs() -> Array:
	for path in _candidate_paths():
		if not FileAccess.file_exists(path):
			continue
		var f := FileAccess.open(path, FileAccess.READ)
		if f == null:
			continue
		var text := f.get_as_text()
		f.close()
		var parsed := JSON.parse_string(text)
		if typeof(parsed) != TYPE_DICTIONARY:
			continue
		var arr_any: Variant = (parsed as Dictionary).get("runs", [])
		if typeof(arr_any) != TYPE_ARRAY:
			continue
		_runs = (arr_any as Array).duplicate(true)
		_trim_runs()
		return _runs.duplicate(true)
	_runs = []
	return []

func save_runs(runs: Array) -> void:
	if _writes_disabled:
		return
	_runs = runs.duplicate(true)
	_trim_runs()
	var payload := {
		"runs": _runs,
		"updated_unix": int(Time.get_unix_time_from_system()),
	}
	var data := JSON.stringify(payload, "\t", false)
	for path in _candidate_paths():
		_ensure_parent_dir_for(path)
		var f := FileAccess.open(path, FileAccess.WRITE)
		if f == null:
			continue
		f.store_string(data)
		f.close()
		_warned_write_failure = false
		_writes_disabled = false
		return
	if not _warned_write_failure:
		push_warning("DreamAiriRunsStore: failed to open runs file for write. Disabling run persistence for this session.")
		_warned_write_failure = true
	_writes_disabled = true

func _candidate_paths() -> Array[String]:
	var out: Array[String] = []
	out.append(RUNS_PATH)
	var globalized := ProjectSettings.globalize_path(RUNS_PATH).strip_edges()
	if globalized != "" and not out.has(globalized):
		out.append(globalized)
	var user_dir := OS.get_user_data_dir().strip_edges()
	if user_dir != "":
		var user_file := user_dir.path_join("dreamairi_runs.json")
		if not out.has(user_file):
			out.append(user_file)
	return out

func _ensure_parent_dir_for(path: String) -> void:
	var dir_path := ""
	if path.begins_with("user://"):
		dir_path = OS.get_user_data_dir().strip_edges()
	elif path.find("://") != -1:
		dir_path = ProjectSettings.globalize_path(path.get_base_dir()).strip_edges()
	else:
		dir_path = path.get_base_dir().strip_edges()
	if dir_path == "":
		return
	if DirAccess.dir_exists_absolute(dir_path):
		return
	DirAccess.make_dir_recursive_absolute(dir_path)

func get_runs() -> Array:
	if _runs.is_empty():
		load_runs()
	return _runs.duplicate(true)

func upsert_run(run: Dictionary) -> Array:
	var id := String(run.get("id", "")).strip_edges()
	if id == "":
		return get_runs()
	var next := get_runs()
	var found := false
	for i in range(next.size()):
		if typeof(next[i]) != TYPE_DICTIONARY:
			continue
		var r := next[i] as Dictionary
		if String(r.get("id", "")) == id:
			next[i] = run.duplicate(true)
			found = true
			break
	if not found:
		next.append(run.duplicate(true))
	save_runs(next)
	return get_runs()

func _trim_runs() -> void:
	if _runs.size() <= MAX_RUNS:
		return
	var start := _runs.size() - MAX_RUNS
	_runs = _runs.slice(start, _runs.size())
