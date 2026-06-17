@tool
extends Node

const MAX_BYTES := 200 * 1024  # 200 KB safety cap

func parse_commands(raw_text: String) -> Variant:
	var text: String = _cap_text(raw_text)

	# Try to JSON-parse the outer wrapper (Ollama / OpenAI / OpenRouter / Gemini / DreamAiri Cloud).
	var outer: Variant = JSON.parse_string(text)
	if typeof(outer) == TYPE_DICTIONARY:
		var od: Dictionary = outer

		# Case 0: Already a DreamAiri-style commands dict (includes Cloud response)
		# e.g. {"message":"...","commands":[...],"meta":{...}}
		if _has_commands_dict(od):
			return od

		# Case 1: Ollama-style => { "message": { "content": "..." } }
		if od.has("message") and typeof(od["message"]) == TYPE_DICTIONARY and od["message"].has("content"):
			text = String(od["message"]["content"])

		# Case 2: Some APIs => { "content": "..." }
		elif od.has("content"):
			text = String(od["content"])

		# Case 3: OpenAI / OpenRouter => { "choices": [ { "message": { "content": "..." } } ] }
		elif od.has("choices") and typeof(od["choices"]) == TYPE_ARRAY:
			var choices: Array = od["choices"]
			if choices.size() > 0:
				var first: Variant = choices[0]
				if typeof(first) == TYPE_DICTIONARY:
					var first_dict: Dictionary = first
					if first_dict.has("message") and typeof(first_dict["message"]) == TYPE_DICTIONARY:
						var msg: Dictionary = first_dict["message"]
						if msg.has("content"):
							text = String(msg["content"])
					elif first_dict.has("delta") and typeof(first_dict["delta"]) == TYPE_DICTIONARY:
						var delta: Dictionary = first_dict["delta"]
						if delta.has("content"):
							text = String(delta["content"])

		# Case 4: Gemini => { "candidates": [ { "content": { "parts": [ { "text": "..." } ] } } ] }
		elif od.has("candidates") and typeof(od["candidates"]) == TYPE_ARRAY:
			var cands: Array = od["candidates"]
			if cands.size() > 0:
				var c0: Variant = cands[0]
				if typeof(c0) == TYPE_DICTIONARY and c0.has("content"):
					var cont: Dictionary = c0["content"]
					if cont.has("parts") and typeof(cont["parts"]) == TYPE_ARRAY:
						var parts: Array = cont["parts"]
						if parts.size() > 0:
							var p0: Variant = parts[0]
							if typeof(p0) == TYPE_DICTIONARY:
								var p0_dict: Dictionary = p0
								if p0_dict.has("text"):
									text = String(p0_dict["text"])

	# Extract JSON command block from the (possibly unwrapped) text.
	var json_text: String = _extract_json_block(text)
	if json_text == "":
		json_text = _extract_first_balanced_object(text)
		if json_text == "":
			return null

	var obj: Variant = JSON.parse_string(json_text)
	if typeof(obj) == TYPE_DICTIONARY:
		var d: Dictionary = obj
		# Hardening: only return if it really looks like a DreamAiri command spec
		if _has_commands_dict(d):
			return d

	return null

# --------- helpers ----------

func _has_commands_dict(d: Dictionary) -> bool:
	if not d.has("commands"):
		return false
	# Commands usually an Array; allow Dictionary too if you ever change format later.
	var t := typeof(d["commands"])
	return (t == TYPE_ARRAY or t == TYPE_DICTIONARY)

func _cap_text(raw_text: String) -> String:
	if raw_text.length() <= MAX_BYTES:
		return raw_text
	return raw_text.substr(0, MAX_BYTES)

func _extract_json_block(text: String) -> String:
	# Look for ```json fenced blocks first
	var s := text.find("```json")
	if s == -1:
		s = text.find("```JSON")
	if s != -1:
		var after_lang := s + 7
		var nl := text.find("\n", after_lang)
		var fence_close_from := after_lang
		if nl != -1:
			fence_close_from = nl + 1
		var e := text.find("```", fence_close_from)
		if e != -1:
			return text.substr(fence_close_from, e - fence_close_from).strip_edges()

	# If no ```json fence, we deliberately do NOT parse arbitrary fenced text here;
	# we fall back to balanced-object scanning to avoid false positives.
	return ""

func _extract_first_balanced_object(text: String) -> String:
	# Find the first balanced {...} object that contains "commands".
	var n := text.length()
	var i := 0
	var depth := 0
	var start_idx := -1
	var in_string := false
	var string_quote := 0

	while i < n:
		var c := text.unicode_at(i)

		if in_string:
			if c == string_quote:
				var backslashes := 0
				var j := i - 1
				while j >= 0 and text.unicode_at(j) == 92:  # '\'
					backslashes += 1
					j -= 1
				if (backslashes % 2) == 0:
					in_string = false
			i += 1
			continue

		if c == 34:  # '"'
			in_string = true
			string_quote = 34
			i += 1
			continue

		if c == 123:  # '{'
			if depth == 0:
				start_idx = i
			depth += 1
		elif c == 125:  # '}'
			if depth > 0:
				depth -= 1
				if depth == 0 and start_idx != -1:
					var candidate := text.substr(start_idx, i - start_idx + 1)
					if candidate.find("\"commands\"") != -1:
						return candidate

		i += 1

	return ""
