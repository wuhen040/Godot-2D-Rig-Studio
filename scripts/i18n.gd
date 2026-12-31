extends RefCounted
## 骨骼工坊 UI 多语言（中文 / English）。
## 翻译表 `i18n_zh_en.txt` 每行：中文原文§English；不进入工程数据，也不影响导出运行时。
## `t(text)` / `display(text)` 以中文界面原文为 key；未命中时原样返回中文。

const TABLE_PATH := "res://scripts/i18n_zh_en.txt"
const SETTINGS_PATH := "user://ui_settings.cfg"
const SETTINGS_SECTION := "ui"
const SETTINGS_KEY := "language"
const LANG_ZH := "zh"
const LANG_EN := "en"

static var lang: String = LANG_ZH
static var _loaded: bool = false
static var _rows: Dictionary = {}
static var _by_zh: Dictionary = {}
static var _patterns: Array = []

static func _ensure_loaded() -> void:
	if _loaded:
		return
	_loaded = true
	var f := FileAccess.open(TABLE_PATH, FileAccess.READ)
	if f == null:
		return
	while not f.eof_reached():
		var raw := f.get_line().strip_edges(false, true)
		if raw == "" or raw.begins_with("#"):
			continue
		var parts := raw.split("§", true, 1)
		if parts.size() < 2:
			continue
		# 翻译表按行保存：多行提示用字面量 \n 表示换行。
		var zh := parts[0].strip_edges().replace("\\n", "\n")
		var en := parts[1].strip_edges().replace("\\n", "\n")
		if zh == "":
			continue
		_rows[zh] = en
		if zh.contains("%"):
			# 模板型 UI 文本（如“当前附件：%s · %d 顶点 / %d 三角形”）先按格式串建正则，
			# 这样已格式化的标签/状态消息也能翻译，而不用更改业务字符串或数据格式。
			var pat := "(?s)^"
			var count := 0
			var i := 0
			while i < zh.length():
				if zh[i] == "%" and i + 1 < zh.length():
					if zh[i + 1] == "%":
						pat += "%"
						i += 2
						continue
					var j := i + 1
					while j < zh.length() and ".0123456789+- #".contains(zh[j]):
						j += 1
					if j < zh.length() and "dsifxX".contains(zh[j]):
						pat += "(.+?)"
						count += 1
						i = j + 1
						continue
				pat += _regex_literal(zh[i])
				i += 1
			pat += "$"
			if count > 0:
				var compiled := RegEx.create_from_string(pat)
				if compiled != null:
					_patterns.append([compiled, en, count])


static func _regex_literal(value: String) -> String:
	var out := ""
	for i in value.length():
		var ch := value[i]
		if "\\^$.|?*+()[]{}".contains(ch):
			out += "\\"
		out += ch
	return out


## 把英文模板中的 printf 占位符改为字符串 %s，再用正则捕获到的文本填充。
## 翻译表必须与中文模板保持相同数量的占位符；格式串异常时回退原文，不让 UI 崩。
static func _format_captures(template: String, caps: Array) -> String:
	var out := ""
	var i := 0
	while i < template.length():
		var ch := template[i]
		if ch == "%" and i + 1 < template.length():
			if template[i + 1] == "%":
				# 末尾还要交给 GDScript 的 `%` 运算填充占位符，字面百分号必须保留成 `%%`。
				out += "%%"
				i += 2
				continue
			var j := i + 1
			while j < template.length() and ".0123456789+- #".contains(template[j]):
				j += 1
			if j < template.length() and "dsifxX".contains(template[j]):
				out += "%s"
				i = j + 1
				continue
		out += ch
		i += 1
	return out % caps


static func _from_pattern(text_value: String) -> String:
	for item in _patterns:
		var rx: RegEx = item[0]
		var m := rx.search(text_value)
		if m == null:
			continue
		var caps: Array = []
		for i in range(1, m.get_group_count() + 1):
			caps.append(m.get_string(i))
		if caps.size() != int(item[2]):
			continue
		var result := _format_captures(str(item[1]), caps)
		if result != "" and result != text_value:
			return result
	return text_value

static func table_size() -> int:
	_ensure_loaded()
	return _rows.size()

static func has_key(key: String) -> bool:
	_ensure_loaded()
	return _rows.has(key)

static func set_language(value: String) -> void:
	lang = LANG_EN if value == LANG_EN else LANG_ZH

static func is_en() -> bool:
	return lang == LANG_EN

static func language_name() -> String:
	return "English" if is_en() else "中文"

## 读取用户设置。缺失、损坏或未知语言回退中文。
static func load_language() -> String:
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS_PATH) != OK:
		set_language(LANG_ZH)
		return lang
	var v := str(cfg.get_value(SETTINGS_SECTION, SETTINGS_KEY, LANG_ZH))
	set_language(LANG_EN if v == LANG_EN else LANG_ZH)
	return lang

static func save_language() -> Error:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_PATH)
	cfg.set_value(SETTINGS_SECTION, SETTINGS_KEY, lang)
	return cfg.save(SETTINGS_PATH)

## 稳定 key 取词；缺失 key 时若本身是中文界面文本则查表，否则原样返回（不产生空文本）。
static func t(key: String) -> String:
	_ensure_loaded()
	if _rows.has(key):
		var row := str(_rows[key])
		if is_en() and str(row) != "":
			return str(row)
		return key
	return display(key)

static func tf(key: String, args: Array) -> String:
	return t(key) % args

static func _exact(text_value: String) -> String:
	if text_value == "" or not is_en():
		return text_value
	_ensure_loaded()
	if not _rows.has(text_value):
		return text_value
	var en := str(_rows[text_value])
	return en if en != "" else text_value

## 用于控件文本。中文模式不改动任何内容；英文模式未命中翻译时回退中文原文。
static func display(text_value: String) -> String:
	if not is_en() or text_value == "":
		return text_value
	var out := _exact(text_value)
	if out != text_value:
		return out
	out = _from_pattern(text_value)
	if out != text_value or not text_value.contains("·"):
		return out
	# 少量带前缀的组合控件文本（如“物理 · 披风骨”“IK · 右上臂”）。
	for pair in [["物理 · ", "Physics · "], ["变形 · ", "Deform · "]]:
		var a := str(pair[0])
		if text_value.begins_with(a):
			return str(pair[1]) + _exact(text_value.substr(a.length()))
	return text_value

## 状态栏专用：精确表优先，其次常见前缀；未覆盖的提示保留中文。
static func status(text_value: String) -> String:
	if not is_en() or text_value == "":
		return text_value
	var out := _exact(text_value)
	if out != text_value:
		return out
	out = _from_pattern(text_value)
	if out != text_value:
		return out
	for pair in [
		["导入失败：", "Import failed: "],
		["打开失败：", "Open failed: "],
		["保存失败：", "Save failed: "],
		["导出失败：", "Export failed: "],
		["素材读取失败：", "Asset load failed: "],
		["参考图读取失败：", "Reference image load failed: "],
		["DragonBones 解析失败：", "DragonBones parse failed: "],
		["映射预设载入失败：", "Mapping preset load failed: "],
		["映射预设保存失败：", "Mapping preset save failed: "],
		["映射预设无法套用：", "Mapping preset could not be applied: "],
		["无法导入：", "Could not import: "],
		["无法写入动作：", "Could not write animation: "],
		["关节带诊断失败：", "Joint-band diagnosis failed: "],
		["已保存：", "Saved: "],
		["已打开工程：", "Project opened: "],
		["已导出 Godot 4 工程：", "Exported Godot 4 project: "],
		["已读取 DragonBones ", "Loaded DragonBones "],
		["已保存人形映射预设", "Saved mapping preset "],
		["映射已更新：", "Mapping updated: "],
		["已应用预设「", "Applied preset “"],
	]:
		var a := str(pair[0])
		if text_value.begins_with(a):
			return str(pair[1]) + text_value.substr(a.length())
	return text_value
