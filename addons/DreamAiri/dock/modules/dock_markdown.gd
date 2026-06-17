@tool
extends Node

var output_md: RichTextLabel = null

func setup(output: RichTextLabel) -> void:
	output_md = output

func render_markdown(md: String) -> void:
	if output_md == null: return
	output_md.clear()
	output_md.parse_bbcode(to_bbcode(md))
	output_md.scroll_to_line(output_md.get_line_count() - 1)

func to_bbcode(md: String) -> String:
	return _markdown_to_bbcode(md)

func extract_markdown_and_json(raw_text: String) -> Array:
	var start := _find_json_fence_start(raw_text)
	if start == -1:
		return [raw_text, "", ""]
	var md := raw_text.substr(0, start)
	var end := raw_text.find("```", start + 3)
	if end == -1:
		return [md, "", ""]
	var header_end := raw_text.find("\n", start + 3)
	if header_end == -1 or header_end > end:
		header_end = start + 3
	var header := raw_text.substr(start + 3, header_end - (start + 3)).strip_edges().to_lower()
	var label: String = String(header)
	var body := ""
	if header_end + 1 <= end:
		body = raw_text.substr(header_end + 1, end - (header_end + 1))
	return [md, body, label]

func _find_json_fence_start(t: String) -> int:
	var i := 0
	while true:
		var p := t.find("```", i)
		if p == -1:
			return -1
		var nl := t.find("\n", p + 3)
		var head := ""
		if nl != -1:
			head = t.substr(p + 3, nl - (p + 3)).strip_edges().to_lower()
		if head == "json" or head == "json ai_commands":
			return p
		i = p + 3
	return -1

func _markdown_to_bbcode(md: String) -> String:
	var txt := md

	# fenced blocks
	var out := ""
	var i := 0
	while true:
		var start := txt.find("```", i)
		if start == -1:
			out += txt.substr(i)
			break
		var end := txt.find("```", start + 3)
		if end == -1:
			out += txt.substr(i)
			break
		out += txt.substr(i, start - i)
		var inner := txt.substr(start + 3, end - (start + 3)).strip_edges()
		var nl := inner.find("\n")
		if nl != -1 and nl < 16:
			var first := inner.substr(0, nl).to_lower()
			if first.is_valid_identifier() or first in ["json","ai_commands","gd","gdscript","cs","csharp","bash","sh"]:
				inner = inner.substr(nl + 1)
		out += "[code]" + inner + "[/code]"
		i = end + 3
	txt = out

	# bold **...**
	txt = txt.replace("**", "[b]")
	var parts := txt.split("[b]")
	var rebuilt := parts[0]
	for idx in range(1, parts.size()):
		if idx % 2 == 1: rebuilt += "[b]" + parts[idx]
		else: rebuilt += "[/b]" + parts[idx]
	txt = rebuilt

	var tmp := ""
	var open := false
	for ch in txt:
		if ch == "*":
			if open: tmp += "[/i]"
			else: tmp += "[i]"
			open = not open
		else:
			tmp += ch
	txt = tmp

	# headings
	var lines := txt.split("\n")
	for li in range(lines.size()):
		var L := String(lines[li])
		if L.begins_with("### "):
			lines[li] = "[b]" + L.substr(4) + "[/b]"
		elif L.begins_with("## "):
			lines[li] = "[b]" + L.substr(3) + "[/b]"
		elif L.begins_with("# "):
			lines[li] = "[b]" + L.substr(2) + "[/b]"
		elif L.begins_with("- [ ] "):
			lines[li] = "☐ " + L.substr(6)
		elif L.begins_with("- [x] ") or L.begins_with("- [X] "):
			lines[li] = "☑ " + L.substr(6)
		elif L.begins_with("- [/] "):
			lines[li] = "◐ " + L.substr(6)
		elif L.begins_with("- ") or L.begins_with("* "):
			lines[li] = "• " + L.substr(2)

	var sb := ""
	for j in range(lines.size()):
		if j > 0: sb += "\n"
		sb += String(lines[j])
	return sb
