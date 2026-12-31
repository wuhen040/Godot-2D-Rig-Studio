extends Control
## 骨骼工坊 v2 主界面：槽位合成 → 绑定/权重 → 动画 → Godot 原生导出。所有控件程序化搭建，便于整体缩放。

const C_BG := Color("#0d111a")
const C_PANEL := Color("#141b29")
const C_PANEL2 := Color("#182131")
const C_BORDER := Color("#263449")
const C_TEXT := Color("#e8eef8")
const C_MUTED := Color("#8b9bb3")
const C_BLUE := Color("#6ba8ff")
const C_TEAL := Color("#2dd4bf")
const C_GOLD := Color("#ffbf5a")
const C_ROSE := Color("#fb7185")
const ACCEPT := "*.rig.json ; *.json"
const ROLE_ORDER := RigProject.ROLE_ORDER
const RigSeamDiagnostics = preload("res://scripts/rig_seam_diagnostics.gd")
const DragonBones = preload("res://scripts/dragonbones_importer.gd")
const I18N = preload("res://scripts/i18n.gd")

var doc: RigDocument = null
var canvas = null
var timeline = null
var project_path: String = ""
var textures: Dictionary = {}
var _thumb_cache: Dictionary = {}
var _theme: Theme = null
var _font: SystemFont = null
var _bold_font: SystemFont = null

# 界面状态
var view_mode: String = "bind"
var right_tab: String = "bones"
var ui_scale: float = 1.0
var font_scale: float = 1.0
var canvas_font_size: float = 13.0
var timeline_open: bool = false
var _dirty: bool = false
var _suppress_signals: bool = false

# 主体
var _header_title: Label = null
var _header_sub: Label = null
var _header_title_box: VBoxContainer = null
var _layout_opt: OptionButton = null
var _lang_opt: OptionButton = null
var _lbl_font_scale: Label = null
var _left_panel: PanelContainer = null
var _right_panel: PanelContainer = null
var _center_vb: VBoxContainer = null
var _slot_scroll: ScrollContainer = null
var _slot_list: VBoxContainer = null
var _slot_count: Label = null
var _right_title: Label = null
var _right_body: VBoxContainer = null
var _right_scroll: ScrollContainer = null
var _btn_pose: Button = null
var _btn_weights: Button = null
var _btn_topo: Button = null
var _btn_states: Button = null
var _btn_skins: Button = null
var _btn_dragon: Button = null
var _state_preview_key: String = ""
var _chk_bones: CheckBox = null
var _chk_names: CheckBox = null
var _chk_ref: CheckBox = null
var _lbl_zoom: Label = null
var _status_dot: Label = null
var _status_label: Label = null
var _timeline_panel: PanelContainer = null
var _timeline_toggle: Button = null
var _timeline_body: VBoxContainer = null
var _anim_controls: HBoxContainer = null
var _anim_pick: OptionButton = null
var _btn_play: Button = null
var _lbl_time: Label = null
var _time_slider: HSlider = null
var _lbl_bone_pose: Label = null
var _spin_pose: SpinBox = null
var _btn_reset_bone: Button = null
var _status_timer: float = 0.0
var _toast: Label = null
var _seam_report: Dictionary = {}

# 文件对话框
var _dlg_folder: FileDialog = null
var _dlg_project: FileDialog = null
var _dlg_save: FileDialog = null
var _dlg_export: FileDialog = null
var _dlg_asset: FileDialog = null
var _dlg_ref: FileDialog = null
var _dlg_db: FileDialog = null
var _dlg_db_map_load: FileDialog = null
var _dlg_db_map_save: FileDialog = null
var _asset_target_slot: String = ""

# DragonBones 动作导入（只存本次会话的源文件/映射；导入结果是真实可编辑动画）
var _db_source: Dictionary = {}
var _db_path: String = ""
var _db_error: String = ""
var _db_anim_index: int = 0
var _db_mapping: Dictionary = {}
var _db_last_result: Dictionary = {}
var _db_preset_name: String = ""
var _db_preset_path: String = ""
var _db_preset_dirty: bool = false

# 动画状态
var _anim_id: String = ""
var _anim_time: float = 0.0
var _anim_playing: bool = false
var _anim_last_usec: int = 0
var _anim_events: Array = []

# 撤销
var _undo: Array = []
var _redo: Array = []
var _btn_undo: Button = null
var _btn_redo: Button = null


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	I18N.load_language()
	_build_fonts_and_theme()
	_build_ui()
	_localize_subtree(self)
	_connect_canvas()
	_apply_layout()
	_update_header()
	_rebuild_all()
	set_process(true)


## 语言切换只更新控件显示和 user://ui_settings.cfg，不触碰工程、导出数据或用户文件名。
func _on_language_selected(idx: int) -> void:
	var chosen := I18N.LANG_EN if idx == 1 else I18N.LANG_ZH
	if chosen == I18N.lang:
		return
	I18N.set_language(chosen)
	I18N.save_language()
	_localize_subtree(self)
	_update_header()
	_sync_timeline()
	_apply_timeline_visibility()
	_fit_after_layout()
	_set_status("界面语言已切换为 English。" if I18N.is_en() else "界面语言已切换为中文。")


## 把界面控件文本、提示气泡、下拉项与文件对话框按当前语言刷新。
## 首次遇到控件时缓存中文原文；切回中文或再次切换时从缓存重新取值，绝不改业务数据字段。
func _localize_subtree(node: Node) -> void:
	if node is OptionButton:
		var ob := node as OptionButton
		if not ob.has_meta("_i18n_skip_items"):
			if not ob.has_meta("_i18n_raw_items"):
				var raw_items: Array = []
				for i in ob.item_count:
					raw_items.append(ob.get_item_text(i))
				ob.set_meta("_i18n_raw_items", raw_items)
			var raws: Array = ob.get_meta("_i18n_raw_items")
			for i in mini(ob.item_count, raws.size()):
				ob.set_item_text(i, I18N.display(str(raws[i])))
	elif node is Label or node is BaseButton:
		var ctrl := node as Control
		var prop := "text"
		if not ctrl.has_meta("_i18n_raw_text"):
			ctrl.set_meta("_i18n_raw_text", ctrl.get(prop))
		ctrl.set(prop, I18N.display(str(ctrl.get_meta("_i18n_raw_text"))))
	if node is LineEdit:
		var le := node as LineEdit
		if le.placeholder_text != "":
			if not le.has_meta("_i18n_raw_placeholder"):
				le.set_meta("_i18n_raw_placeholder", le.placeholder_text)
			le.placeholder_text = I18N.display(str(le.get_meta("_i18n_raw_placeholder")))
	if node is Control:
		var c := node as Control
		if c.tooltip_text != "":
			if not c.has_meta("_i18n_raw_tooltip"):
				c.set_meta("_i18n_raw_tooltip", c.tooltip_text)
			c.tooltip_text = I18N.status(str(c.get_meta("_i18n_raw_tooltip")))
	if node is FileDialog:
		var fd := node as FileDialog
		if not fd.has_meta("_i18n_raw_title"):
			fd.set_meta("_i18n_raw_title", fd.title)
		fd.title = I18N.display(str(fd.get_meta("_i18n_raw_title")))
	for child in node.get_children():
		_localize_subtree(child)


func _build_fonts_and_theme() -> void:
	_font = SystemFont.new()
	_font.font_names = PackedStringArray(["Microsoft YaHei UI", "Microsoft YaHei", "Segoe UI", "Noto Sans CJK SC"])
	_bold_font = SystemFont.new()
	_bold_font.font_names = _font.font_names
	_bold_font.font_weight = 700
	_theme = Theme.new()
	_theme.default_font = _font
	_theme.default_font_size = 14
	theme = _theme


# ═════════════════════════ 样式辅助 ═════════════════════════

func _sb(bg: Color, border: Color = Color.TRANSPARENT, radius: int = 8, bw: int = 0, pad_h: int = 12, pad_v: int = 8) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_color = border
	s.set_border_width_all(bw)
	s.set_corner_radius_all(radius)
	s.content_margin_left = pad_h
	s.content_margin_right = pad_h
	s.content_margin_top = pad_v
	s.content_margin_bottom = pad_v
	return s


func _btn(text_value: String, kind: String = "secondary", small: bool = false) -> Button:
	var b := Button.new()
	b.text = text_value
	b.focus_mode = Control.FOCUS_NONE
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var fs := 12 if small else 14
	b.add_theme_font_size_override("font_size", maxi(8, int(round(fs * font_scale))))
	var normal: Color
	var hover: Color
	var pressed: Color
	var fg: Color
	var border := Color.TRANSPARENT
	match kind:
		"primary":
			normal = Color("#36d6bd")
			hover = Color("#5ce6d0")
			pressed = Color("#1fb59e")
			fg = Color("#04231f")
		"accent":
			normal = Color("#1e3a5f")
			hover = Color("#284d7e")
			pressed = Color("#17304e")
			fg = Color("#b9dcff")
			border = Color("#3b82f6")
		"danger":
			normal = Color("#2a1c26")
			hover = Color("#3a222e")
			pressed = Color("#21151d")
			fg = Color("#fda4af")
			border = Color("#5b2b3c")
		"ghost":
			normal = Color(0, 0, 0, 0)
			hover = Color("#223044")
			pressed = Color("#1a2535")
			fg = Color("#b5c3d8")
		"slot":
			normal = Color("#1d2a3c")
			hover = Color("#27374d")
			pressed = Color("#162131")
			fg = C_BLUE
			border = Color("#334a66")
		_:
			normal = Color("#232e40")
			hover = Color("#2d3b52")
			pressed = Color("#1b2434")
			fg = C_TEXT
			border = Color("#35465d")
	var ph := 5 if small else 10
	var pv := 2 if small else 8
	b.add_theme_stylebox_override("normal", _sb(normal, border, 7, 1 if border.a > 0.0 else 0, ph, pv))
	b.add_theme_stylebox_override("hover", _sb(hover, border, 7, 1 if border.a > 0.0 else 0, ph, pv))
	b.add_theme_stylebox_override("pressed", _sb(pressed, border, 7, 1 if border.a > 0.0 else 0, ph, pv))
	b.add_theme_stylebox_override("disabled", _sb(Color("#19212e"), Color("#222d3d"), 7, 1, ph, pv))
	b.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	b.add_theme_color_override("font_color", fg)
	b.add_theme_color_override("font_hover_color", fg.lightened(0.12))
	b.add_theme_color_override("font_pressed_color", fg.darkened(0.08))
	b.add_theme_color_override("font_disabled_color", Color("#526075"))
	if not small:
		b.custom_minimum_size = Vector2(0, 36)
	return b


func _label(text_value: String, font_size: int = 14, color: Color = C_TEXT, bold: bool = false) -> Label:
	var l := Label.new()
	l.text = text_value
	l.add_theme_font_size_override("font_size", maxi(8, int(round(font_size * font_scale))))
	l.add_theme_color_override("font_color", color)
	if bold:
		l.add_theme_font_override("font", _bold_font)
	return l


func _style_option(o: OptionButton, font_size: int = 13) -> void:
	o.add_theme_font_size_override("font_size", maxi(8, int(round(font_size * font_scale))))
	o.add_theme_color_override("font_color", C_TEXT)
	o.add_theme_color_override("font_hover_color", Color.WHITE)
	o.add_theme_color_override("font_pressed_color", C_TEXT)
	o.add_theme_color_override("icon_normal_color", C_MUTED)
	o.add_theme_color_override("icon_hover_color", C_TEXT)
	o.add_theme_stylebox_override("normal", _sb(Color("#1c2637"), C_BORDER, 6, 1, 8, 4))
	o.add_theme_stylebox_override("hover", _sb(Color("#243149"), Color("#3f587a"), 6, 1, 8, 4))
	o.add_theme_stylebox_override("pressed", _sb(Color("#182232"), C_BLUE, 6, 1, 8, 4))
	o.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	o.focus_mode = Control.FOCUS_NONE


func _style_edit(e: LineEdit, fs: int = 13) -> void:
	e.add_theme_font_size_override("font_size", maxi(8, int(round(fs * font_scale))))
	e.add_theme_color_override("font_color", C_TEXT)
	e.add_theme_color_override("font_placeholder_color", Color("#5f718a"))
	e.add_theme_stylebox_override("normal", _sb(Color("#111927"), C_BORDER, 6, 1, 8, 5))
	e.add_theme_stylebox_override("focus", _sb(Color("#111927"), C_BLUE, 6, 1, 8, 5))
	e.add_theme_stylebox_override("read_only", _sb(Color("#161e2c"), C_BORDER, 6, 1, 8, 5))


func _style_spin(s: SpinBox, width: float = 94.0) -> void:
	s.custom_minimum_size.x = width
	s.min_value = -100000.0
	s.max_value = 100000.0
	s.step = 1.0
	s.allow_greater = true
	s.allow_lesser = true
	s.add_theme_font_size_override("font_size", maxi(8, int(round(13.0 * font_scale))))
	s.get_line_edit().add_theme_stylebox_override("normal", _sb(Color("#111927"), C_BORDER, 6, 1, 6, 4))
	s.get_line_edit().add_theme_stylebox_override("focus", _sb(Color("#111927"), C_BLUE, 6, 1, 6, 4))
	s.get_line_edit().add_theme_color_override("font_color", C_TEXT)


func _style_check(c: CheckBox, fs: int = 13) -> void:
	c.add_theme_font_size_override("font_size", maxi(8, int(round(fs * font_scale))))
	c.add_theme_color_override("font_color", Color("#b8c5d8"))
	c.add_theme_color_override("font_pressed_color", C_TEXT)
	c.add_theme_color_override("font_hover_color", Color.WHITE)
	c.focus_mode = Control.FOCUS_NONE


func _sep_v() -> VSeparator:
	var s := VSeparator.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = C_BORDER
	sb.content_margin_left = 1
	sb.content_margin_right = 1
	s.add_theme_stylebox_override("separator", sb)
	s.add_theme_constant_override("separation", 8)
	return s


func _section(title_text: String, badge: String = "") -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 8)
	var t := _label(title_text, 15, C_TEXT, true)
	h.add_child(t)
	if badge != "":
		var p := PanelContainer.new()
		p.add_theme_stylebox_override("panel", _sb(Color("#1d3047"), Color("#294b6e"), 9, 1, 7, 1))
		var b := _label(badge, 11, Color("#8ec5ff"), true)
		p.add_child(b)
		h.add_child(p)
	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(sp)
	return h


func _hint(text_value: String) -> Label:
	var l := _label(text_value, 12, C_MUTED)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size.x = 40
	return l


# ═════════════════════════ 搭建界面 ═════════════════════════

func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.color = Color("#0a0e15")
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)
	var root_m := MarginContainer.new()
	root_m.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		root_m.add_theme_constant_override("margin_" + side, 10)
	add_child(root_m)
	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 8)
	root_m.add_child(root)

	# ── 顶栏 ──
	var header := PanelContainer.new()
	header.add_theme_stylebox_override("panel", _sb(Color("#131c2b"), Color("#26364c"), 14, 1, 16, 10))
	root.add_child(header)
	var hh := HBoxContainer.new()
	hh.add_theme_constant_override("separation", 6)
	header.add_child(hh)
	var logo := PanelContainer.new()
	logo.add_theme_stylebox_override("panel", _sb(Color("#1d344f"), Color("#315b85"), 11, 1, 12, 8))
	logo.add_child(_label("骨", 23, Color("#7dd3fc"), true))
	hh.add_child(logo)
	var title_box := VBoxContainer.new()
	title_box.add_theme_constant_override("separation", 0)
	title_box.custom_minimum_size.x = 300
	_header_title_box = title_box
	_header_title = _label("骨骼工坊", 22, Color("#f3f7ff"), true)
	_header_sub = _label("2D 分层立绘 · 槽位合成 · 自动蒙皮 · 原生导出", 12, C_MUTED)
	# 文档计数可很长；限制副标题宽度并省略显示，避免把顶部关键操作挤出窗口。
	_header_sub.clip_text = true
	_header_sub.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_header_sub.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_box.add_child(_header_title)
	title_box.add_child(_header_sub)
	hh.add_child(title_box)
	hh.add_child(_sep_v())
	hh.add_child(_label("布局", 12, C_MUTED))
	_layout_opt = OptionButton.new()
	_style_option(_layout_opt, 13)
	_layout_opt.custom_minimum_size.x = 118
	for it in ["绑定布局", "权重布局", "动画布局", "全览布局"]:
		_layout_opt.add_item(it)
	_layout_opt.item_selected.connect(_on_layout_selected)
	hh.add_child(_layout_opt)
	hh.add_child(_sep_v())
	hh.add_child(_label("字体", 12, C_MUTED))
	var b_font_minus := _btn("A−", "secondary", true)
	b_font_minus.tooltip_text = "缩小界面字体"
	b_font_minus.pressed.connect(func() -> void: set_font_scale(font_scale - 0.1))
	hh.add_child(b_font_minus)
	_lbl_font_scale = _label("100%", 12, C_BLUE, true)
	_lbl_font_scale.custom_minimum_size.x = 44
	_lbl_font_scale.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hh.add_child(_lbl_font_scale)
	var b_font_plus := _btn("A＋", "secondary", true)
	b_font_plus.tooltip_text = "放大界面字体（Ctrl + / Ctrl − 可缩放整个界面）"
	b_font_plus.pressed.connect(func() -> void: set_font_scale(font_scale + 0.1))
	hh.add_child(b_font_plus)
	hh.add_child(_sep_v())
	hh.add_child(_label("语言 / Language", 12, C_MUTED))
	_lang_opt = OptionButton.new()
	_style_option(_lang_opt, 13)
	_lang_opt.custom_minimum_size.x = 92
	_lang_opt.add_item("中文")
	_lang_opt.add_item("English")
	_lang_opt.select(1 if I18N.is_en() else 0)
	_lang_opt.item_selected.connect(_on_language_selected)
	hh.add_child(_lang_opt)
	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hh.add_child(sp)
	var b_import := _btn("导入图层…", "primary")
	b_import.tooltip_text = "选择一个目录，目录里的透明 PNG 会各建一个槽位（文件名自动识别部位）"
	b_import.pressed.connect(func() -> void: _dlg_folder.popup_centered_ratio(0.62))
	hh.add_child(b_import)
	var b_new := _btn("新建", "secondary")
	b_new.pressed.connect(func() -> void: _new_blank(1024))
	hh.add_child(b_new)
	var b_open := _btn("打开…", "secondary")
	b_open.pressed.connect(func() -> void: _dlg_project.popup_centered_ratio(0.62))
	hh.add_child(b_open)
	var b_save := _btn("保存", "secondary")
	b_save.tooltip_text = "Ctrl+S 保存槽位、骨骼、权重、动画为 .rig.json"
	b_save.pressed.connect(func() -> void: _save_project_dialog(false))
	hh.add_child(b_save)
	var b_export := _btn("导出 Godot 工程", "primary")
	b_export.pressed.connect(func() -> void: _dlg_export.popup_centered_ratio(0.62))
	hh.add_child(b_export)

	# ── 主体 ──
	var body := HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 8)
	root.add_child(body)

	# 左：槽位
	_left_panel = PanelContainer.new()
	_left_panel.add_theme_stylebox_override("panel", _sb(C_PANEL, C_BORDER, 12, 1, 12, 11))
	_left_panel.custom_minimum_size.x = 318
	body.add_child(_left_panel)
	var lv := VBoxContainer.new()
	lv.add_theme_constant_override("separation", 7)
	_left_panel.add_child(lv)
	var lh := _section("图层槽位")
	_slot_count = _label("0", 11, Color("#7dd3fc"), true)
	lh.add_child(_slot_count)
	var add_slot_btn := _btn("＋ 槽位", "slot", true)
	add_slot_btn.pressed.connect(_on_add_slot)
	lh.add_child(add_slot_btn)
	lv.add_child(lh)
	lv.add_child(_hint("从上到下 = 从后往前。勾选显隐；拖动行或 ↑↓ 调整层次；每个槽位可保存多个替换附件。"))
	_slot_scroll = ScrollContainer.new()
	_slot_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_slot_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	lv.add_child(_slot_scroll)
	_slot_list = VBoxContainer.new()
	_slot_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_slot_list.add_theme_constant_override("separation", 5)
	_slot_scroll.add_child(_slot_list)

	# 左底：参考图
	lv.add_child(HSeparator.new())
	var ref_head := _section("参考全图")
	lv.add_child(ref_head)
	_chk_ref = CheckBox.new()
	_chk_ref.text = "显示参考图"
	_style_check(_chk_ref, 13)
	_chk_ref.toggled.connect(_on_ref_toggled)
	lv.add_child(_chk_ref)
	var ref_row := HBoxContainer.new()
	ref_row.add_theme_constant_override("separation", 8)
	ref_row.add_child(_label("不透明度", 12, C_MUTED))
	var ref_slider := HSlider.new()
	ref_slider.name = "RefOpacity"
	ref_slider.min_value = 0.05
	ref_slider.max_value = 1.0
	ref_slider.step = 0.05
	ref_slider.value = 0.45
	ref_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ref_slider.value_changed.connect(_on_ref_opacity)
	ref_row.add_child(ref_slider)
	lv.add_child(ref_row)
	var ref_btns := HBoxContainer.new()
	ref_btns.add_theme_constant_override("separation", 6)
	var b_ref_import := _btn("导入参考图…", "secondary", true)
	b_ref_import.pressed.connect(func() -> void: _dlg_ref.popup_centered_ratio(0.62))
	ref_btns.add_child(b_ref_import)
	var chk_under := CheckBox.new()
	chk_under.text = "参考图置底"
	_style_check(chk_under, 12)
	chk_under.button_pressed = true
	chk_under.toggled.connect(_on_ref_under_toggled)
	ref_btns.add_child(chk_under)
	lv.add_child(ref_btns)

	# 中：工具条 + 画布 + 时间轴
	_center_vb = VBoxContainer.new()
	_center_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_center_vb.add_theme_constant_override("separation", 8)
	body.add_child(_center_vb)
	var toolbar := PanelContainer.new()
	toolbar.add_theme_stylebox_override("panel", _sb(C_PANEL, C_BORDER, 11, 1, 10, 6))
	_center_vb.add_child(toolbar)
	var th := HBoxContainer.new()
	th.add_theme_constant_override("separation", 6)
	toolbar.add_child(th)
	_btn_pose = _btn("摆姿", "accent", true)
	_btn_pose.toggled.connect(func(_on: bool) -> void: pass)
	_btn_pose.pressed.connect(func() -> void: _set_mode("pose"))
	th.add_child(_btn_pose)
	_btn_weights = _btn("权重涂抹", "secondary", true)
	_btn_weights.pressed.connect(func() -> void: _set_mode("weights"))
	th.add_child(_btn_weights)
	_btn_topo = _btn("拓扑", "secondary", true)
	_btn_topo.tooltip_text = "手动网格拓扑微调：拖顶点、点三角边插入中点；手工拓扑受保护，显式恢复自动才重建。"
	_btn_topo.pressed.connect(func() -> void: _set_mode("topology"))
	th.add_child(_btn_topo)
	_btn_states = _btn("状态机", "secondary", true)
	_btn_states.tooltip_text = "可视化状态/动作切换编辑：状态 → 动画，事件触发转移；数据随工程保存并导出到 RigRuntime2D"
	_btn_states.pressed.connect(_open_state_tab)
	th.add_child(_btn_states)
	_btn_skins = _btn("换肤", "secondary", true)
	_btn_skins.tooltip_text = "外观套装：记录各槽位当前附件为整套外观，可一键切回；数据随工程保存并导出为运行时 set_skin()"
	_btn_skins.pressed.connect(_open_skin_tab)
	th.add_child(_btn_skins)
	_btn_dragon = _btn("DB 导入", "secondary", true)
	_btn_dragon.tooltip_text = "DragonBones 动作导入：读取 *_ske.json 的骨骼树/动画 rotateFrame，按默认人形映射和 rest 增量写入可编辑关键帧"
	_btn_dragon.pressed.connect(_open_dragon_tab)
	th.add_child(_btn_dragon)
	th.add_child(_sep_v())
	_chk_bones = CheckBox.new()
	_chk_bones.text = "骨骼"
	_style_check(_chk_bones, 13)
	_chk_bones.button_pressed = true
	_chk_bones.toggled.connect(func(on: bool) -> void:
		if canvas != null:
			canvas.show_bones = on
			canvas.queue_redraw())
	th.add_child(_chk_bones)
	_chk_names = CheckBox.new()
	_chk_names.text = "名称"
	_style_check(_chk_names, 13)
	_chk_names.button_pressed = true
	_chk_names.toggled.connect(func(on: bool) -> void:
		if canvas != null:
			canvas.show_names = on
			canvas.queue_redraw())
	th.add_child(_chk_names)
	var c = _chk_ref
	var sp2 := Control.new()
	sp2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	th.add_child(sp2)
	_btn_undo = _btn("↶", "ghost", true)
	_btn_undo.tooltip_text = "撤销 Ctrl+Z"
	_btn_undo.custom_minimum_size.x = 30
	_btn_undo.pressed.connect(_undo_action)
	th.add_child(_btn_undo)
	_btn_redo = _btn("↷", "ghost", true)
	_btn_redo.tooltip_text = "重做 Ctrl+Y"
	_btn_redo.custom_minimum_size.x = 30
	_btn_redo.pressed.connect(_redo_action)
	th.add_child(_btn_redo)
	th.add_child(_sep_v())
	var b_zoom_out := _btn("－", "secondary", true)
	b_zoom_out.pressed.connect(func() -> void:
		if canvas != null:
			canvas.set_zoom(canvas.zoom / 1.15))
	th.add_child(b_zoom_out)
	_lbl_zoom = _label("100%", 12, C_MUTED)
	_lbl_zoom.custom_minimum_size.x = 42
	_lbl_zoom.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	th.add_child(_lbl_zoom)
	var b_zoom_in := _btn("＋", "secondary", true)
	b_zoom_in.pressed.connect(func() -> void:
		if canvas != null:
			canvas.set_zoom(canvas.zoom * 1.15))
	th.add_child(b_zoom_in)
	var b_fit := _btn("适应", "secondary", true)
	b_fit.pressed.connect(func() -> void:
		if canvas != null:
			canvas.fit_view())
	th.add_child(b_fit)

	var canvas_panel := PanelContainer.new()
	canvas_panel.add_theme_stylebox_override("panel", _sb(Color("#111722"), C_BORDER, 12, 1, 4, 4))
	canvas_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	canvas_panel.clip_contents = true
	_center_vb.add_child(canvas_panel)
	canvas = preload("res://scripts/canvas_v2.gd").new()
	canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	canvas_panel.add_child(canvas)

	# 时间轴
	_timeline_panel = PanelContainer.new()
	_timeline_panel.add_theme_stylebox_override("panel", _sb(C_PANEL, C_BORDER, 11, 1, 10, 6))
	_center_vb.add_child(_timeline_panel)
	var tlvb := VBoxContainer.new()
	tlvb.add_theme_constant_override("separation", 4)
	_timeline_panel.add_child(tlvb)
	_timeline_toggle = _btn("▸ 时间轴与动作（已折叠）", "ghost", true)
	_timeline_toggle.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_timeline_toggle.pressed.connect(_toggle_timeline)
	tlvb.add_child(_timeline_toggle)
	_timeline_body = VBoxContainer.new()
	_timeline_body.add_theme_constant_override("separation", 6)
	tlvb.add_child(_timeline_body)
	var anim_bar := HBoxContainer.new()
	anim_bar.add_theme_constant_override("separation", 6)
	_timeline_body.add_child(anim_bar)
	anim_bar.add_child(_label("动作", 12, C_MUTED))
	_anim_pick = OptionButton.new()
	_anim_pick.set_meta("_i18n_skip_items", true)
	_style_option(_anim_pick, 12)
	_anim_pick.custom_minimum_size.x = 138
	_anim_pick.item_selected.connect(_on_anim_picked)
	anim_bar.add_child(_anim_pick)
	var b_anim_new := _btn("＋ 新动作", "slot", true)
	b_anim_new.pressed.connect(_on_new_anim)
	anim_bar.add_child(b_anim_new)
	var b_preset := _btn("预设 ▾", "secondary", true)
	b_preset.pressed.connect(_show_presets)
	anim_bar.add_child(b_preset)
	_btn_play = _btn("▶", "secondary", true)
	_btn_play.custom_minimum_size.x = 34
	_btn_play.pressed.connect(_on_play_pause)
	anim_bar.add_child(_btn_play)
	_time_slider = HSlider.new()
	_time_slider.min_value = 0.0
	_time_slider.max_value = 1.0
	_time_slider.step = 0.001
	_time_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_time_slider.value_changed.connect(_on_time_slider_changed)
	anim_bar.add_child(_time_slider)
	_lbl_time = _label("0.00s", 12, C_GOLD, true)
	_lbl_time.custom_minimum_size.x = 48
	_lbl_time.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	anim_bar.add_child(_lbl_time)
	var b_key := _btn("◆ 插入关键帧", "accent", true)
	b_key.pressed.connect(_on_insert_key)
	anim_bar.add_child(b_key)
	var b_event := _btn("＋ 事件", "slot", true)
	b_event.pressed.connect(_on_add_event)
	anim_bar.add_child(b_event)
	var tl_scroll := ScrollContainer.new()
	tl_scroll.custom_minimum_size.y = 180
	tl_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tl_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	tl_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_timeline_body.add_child(tl_scroll)
	timeline = preload("res://scripts/timeline_v2.gd").new()
	timeline.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tl_scroll.add_child(timeline)
	timeline.time_seeked.connect(_on_timeline_seeked)
	timeline.key_selected.connect(_on_timeline_key_selected)
	timeline.track_selected.connect(func(_id: String) -> void: _rebuild_right())

	# 右：属性
	_right_panel = PanelContainer.new()
	_right_panel.add_theme_stylebox_override("panel", _sb(C_PANEL, C_BORDER, 12, 1, 12, 11))
	_right_panel.custom_minimum_size.x = 326
	body.add_child(_right_panel)
	var rv := VBoxContainer.new()
	rv.add_theme_constant_override("separation", 7)
	_right_panel.add_child(rv)
	_right_title = _label("骨骼与绑定", 15, C_TEXT, true)
	rv.add_child(_right_title)
	_right_scroll = ScrollContainer.new()
	_right_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_right_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	rv.add_child(_right_scroll)
	_right_body = VBoxContainer.new()
	_right_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_right_body.add_theme_constant_override("separation", 8)
	_right_scroll.add_child(_right_body)

	# ── 底部状态栏 ──
	var status_bar := HBoxContainer.new()
	status_bar.add_theme_constant_override("separation", 6)
	root.add_child(status_bar)
	_status_dot = _label("●", 11, C_TEAL)
	status_bar.add_child(_status_dot)
	_status_label = _label("就绪 · 导入透明 PNG 图层目录开始", 12, Color("#a9b8cc"))
	_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# 状态常含长路径/导出说明；单行超出时省略显示并用悬停提示保留全文，禁止撑宽整个窗口。
	_status_label.clip_text = true
	_status_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	status_bar.add_child(_status_label)
	var footer_hint := _label("左键选择/拖骨摆姿 · 空白拖动框选 · 右键复位 · 中键/空格平移 · 滚轮缩放 · F 适应", 11, Color("#62738b"))
	status_bar.add_child(footer_hint)
	_toast = _label("", 12, C_GOLD)
	_toast.visible = false
	status_bar.add_child(_toast)

	_build_dialogs()


func _build_dialogs() -> void:
	_dlg_folder = FileDialog.new()
	_dlg_folder.title = "选择分层 PNG 目录"
	_dlg_folder.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_dlg_folder.access = FileDialog.ACCESS_FILESYSTEM
	_dlg_folder.dir_selected.connect(_import_folder_path)
	add_child(_dlg_folder)
	_dlg_project = FileDialog.new()
	_dlg_project.title = "打开工程 (.rig.json)"
	_dlg_project.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_dlg_project.access = FileDialog.ACCESS_FILESYSTEM
	_dlg_project.filters = PackedStringArray(["*.rig.json ; 骨骼工坊工程", "*.json ; JSON"])
	_dlg_project.file_selected.connect(_open_project_path)
	add_child(_dlg_project)
	var last_dir := ProjectSettings.globalize_path("res://")
	_dlg_project.current_dir = last_dir
	_dlg_save = FileDialog.new()
	_dlg_save.title = "保存工程"
	_dlg_save.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_dlg_save.access = FileDialog.ACCESS_FILESYSTEM
	_dlg_save.filters = PackedStringArray(["*.rig.json ; 骨骼工坊工程"])
	_dlg_save.current_dir = last_dir
	_dlg_save.file_selected.connect(func(p: String) -> void: _save_project_path(p))
	add_child(_dlg_save)
	_dlg_export = FileDialog.new()
	_dlg_export.title = "选择导出的 Godot 工程文件夹（应不存在或为空）"
	_dlg_export.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_dlg_export.access = FileDialog.ACCESS_FILESYSTEM
	_dlg_export.current_dir = last_dir.get_base_dir()
	_dlg_export.dir_selected.connect(_export_to_path)
	add_child(_dlg_export)
	_dlg_asset = FileDialog.new()
	_dlg_asset.title = "追加替换附件"
	_dlg_asset.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_dlg_asset.access = FileDialog.ACCESS_FILESYSTEM
	_dlg_asset.filters = PackedStringArray(["*.png,*.webp,*.jpg ; 透明图片"])
	_dlg_asset.file_selected.connect(_on_asset_file_selected)
	add_child(_dlg_asset)
	_dlg_ref = FileDialog.new()
	_dlg_ref.title = "导入角色完整参考图"
	_dlg_ref.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_dlg_ref.access = FileDialog.ACCESS_FILESYSTEM
	_dlg_ref.filters = PackedStringArray(["*.png,*.webp,*.jpg ; 完整参考图"])
	_dlg_ref.file_selected.connect(_on_ref_file_selected)
	add_child(_dlg_ref)
	_dlg_db = FileDialog.new()
	_dlg_db.title = "选择 DragonBones 骨架 JSON（*_ske.json）"
	_dlg_db.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_dlg_db.access = FileDialog.ACCESS_FILESYSTEM
	_dlg_db.filters = PackedStringArray(["*_ske.json ; DragonBones 5.5 骨架", "*.json ; DragonBones JSON"])
	_dlg_db.current_dir = last_dir
	_dlg_db.file_selected.connect(_on_db_file_selected)
	add_child(_dlg_db)
	var map_dir := _template_mapping_dir()
	if map_dir == "":
		map_dir = last_dir
	_dlg_db_map_load = FileDialog.new()
	_dlg_db_map_load.title = "载入人形映射预设"
	_dlg_db_map_load.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_dlg_db_map_load.access = FileDialog.ACCESS_FILESYSTEM
	_dlg_db_map_load.filters = PackedStringArray(["*.json ; 骨骼工坊人形映射预设"])
	_dlg_db_map_load.current_dir = map_dir
	_dlg_db_map_load.file_selected.connect(_on_db_mapping_load_file)
	add_child(_dlg_db_map_load)
	_dlg_db_map_save = FileDialog.new()
	_dlg_db_map_save.title = "保存人形映射预设"
	_dlg_db_map_save.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_dlg_db_map_save.access = FileDialog.ACCESS_FILESYSTEM
	_dlg_db_map_save.filters = PackedStringArray(["*.json ; 骨骼工坊人形映射预设"])
	_dlg_db_map_save.current_dir = map_dir
	_dlg_db_map_save.current_file = "自定义映射_新角色.json"
	_dlg_db_map_save.file_selected.connect(_on_db_mapping_save_file)
	add_child(_dlg_db_map_save)


## 优先打开模板库的「人形映射」目录（源码旁或解压包上层目录的 骨骼工坊_模板库）。
func _template_mapping_dir() -> String:
	var d := ProjectSettings.globalize_path("res://").replace("\\", "/").trim_suffix("/")
	for _i in 4:
		var candidate := d.path_join("骨骼工坊_模板库").path_join("人形映射")
		if DirAccess.dir_exists_absolute(candidate):
			return candidate
		var parent := d.get_base_dir()
		if parent == "" or parent == d:
			break
		d = parent
	return ""


# ═════════════════════════ 画布信号 ═════════════════════════

func _connect_canvas() -> void:
	canvas.bone_selected.connect(func(_id: String) -> void:
		_rebuild_right()
		_update_pose_widgets())
	canvas.bone_changed.connect(func() -> void:
		_dirty = true
		canvas.rebuild_cache()
		_mark_dirty()
		_rebuild_right())
	canvas.bone_drag_started.connect(func() -> void:
		_push_undo_snapshot())
	canvas.preview_changed.connect(func() -> void:
		_update_pose_widgets())
	canvas.weights_changed.connect(func() -> void:
		_dirty = true
		_mark_dirty())
	canvas.weights_stroke_started.connect(func() -> void:
		_push_undo_snapshot())
	canvas.topology_edit_started.connect(func() -> void:
		_push_undo_snapshot())
	canvas.topology_edit_cancelled.connect(func() -> void:
		if not _undo.is_empty():
			_undo.pop_back())
	canvas.topology_changed.connect(func() -> void:
		_dirty = true
		_mark_dirty())
	canvas.topology_committed.connect(func() -> void:
		_rebuild_right()
		canvas.queue_redraw())
	canvas.align_drag_started.connect(func() -> void:
		_push_undo_snapshot())
	canvas.align_drag_changed.connect(func() -> void:
		_dirty = true
		_mark_dirty())
	canvas.align_drag_finished.connect(func() -> void:
		_dirty = true
		_mark_dirty()
		_rebuild_right()
		canvas.queue_redraw())
	canvas.align_drag_cancelled.connect(func() -> void:
		if not _undo.is_empty():
			_undo.pop_back()
		_rebuild_right()
		canvas.queue_redraw())
	canvas.status.connect(_set_status)


func _update_zoom_label() -> void:
	if _lbl_zoom != null and canvas != null:
		_lbl_zoom.text = "%d%%" % int(round(canvas.zoom * 100.0))


# ═════════════════════════ 项目入口 ═════════════════════════

func _new_blank(size: int) -> void:
	doc = RigDocument.create_blank(Vector2i(size, size))
	doc.project_name = "未命名"
	project_path = ""
	_after_project_changed()


func _import_folder_path(dir_path: String) -> void:
	var res := RigDocument.import_folder(dir_path)
	var p = res.get("project", null)
	if p == null:
		_set_status("导入失败：" + str(res.get("error", "未知错误")), true)
		return
	doc = p
	doc.project_name = str(dir_path).replace("\\", "/").split("/")[-1]
	project_path = ""
	_after_project_changed()
	var skipped: Array = res.get("skipped", [])
	var msg := "已导入 %s：%d 个槽位，自动绑定 %d 根骨骼。" % [doc.project_name, doc.slots.size(), doc.bones.size()]
	if not skipped.is_empty():
		msg += " " + I18N.display("跳过 %d 项。" % skipped.size())
	_set_status(msg)


func _after_project_changed() -> void:
	_undo.clear()
	_redo.clear()
	project_path = ""
	_anim_id = ""
	_anim_time = 0.0
	_anim_playing = false
	_anim_events.clear()
	_seam_report = {}
	_db_source = {}
	_db_path = ""
	_db_error = ""
	_db_anim_index = 0
	_db_mapping = {}
	_db_last_result = {}
	_db_preset_name = ""
	_db_preset_path = ""
	_db_preset_dirty = false
	_dirty = false
	canvas.set_document(doc)
	if not doc.slots.is_empty():
		_choose_slot(str(doc.slots[0].id))
	else:
		canvas.selected_slot_id = ""
	_update_header()
	_rebuild_all()
	_set_zoom_label_deferred()


func _set_zoom_label_deferred() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	if canvas != null:
		_update_zoom_label()


func _open_project_path(path: String) -> void:
	var res := RigDocument.load_project(path)
	var p = res.get("project", null)
	if p == null:
		_set_status("打开失败：" + str(res.get("error", "未知错误")), true)
		return
	doc = p
	project_path = path
	doc.base_dir = path.get_base_dir()
	_after_project_changed()
	project_path = path
	_refresh_animations()
	if not doc.load_warnings.is_empty():
		_set_status("已打开工程；提醒：" + "；".join(PackedStringArray(doc.load_warnings.slice(0, 3))), true)
	else:
		_set_status("已打开工程：%s（%d 槽位 / %d 骨骼 / %d 动作）" % [path.get_file(), doc.slots.size(), doc.bones.size(), doc.animations.size()])


func _save_project_dialog(save_as: bool) -> void:
	if doc == null or doc.slots.is_empty():
		_set_status("没有可保存的工程，请先导入图层", true)
		return
	if save_as or project_path == "":
		_dlg_save.current_file = str(doc.project_name) + ".rig.json"
		_dlg_save.popup_centered_ratio(0.62)
	else:
		_save_project_path(project_path)


func _save_project_path(path: String) -> void:
	if doc == null:
		return
	var result := doc.save_to(path)
	if not bool(result.get("ok", false)):
		_set_status("保存失败：" + str(result.get("error", "")), true)
		return
	project_path = str(result.path)
	_dirty = false
	_mark_dirty()
	_set_status("已保存：" + project_path)


func _export_to_path(target_dir: String) -> void:
	if doc == null:
		return
	var result := RigExporterV2.export_project(doc, target_dir, " · 骨骼绑定")
	if not bool(result.get("ok", false)):
		_set_status("导出失败：" + str(result.get("error", "")), true)
		return
	_anim_playing = false
	_set_status("已导出 Godot 4 工程：%s（%d 槽位 / %d 骨骼 / %d 动作）。用 Godot 打开 project.godot 即可运行。" % [str(result.path), int(result.layers), int(result.bones), int(result.animations)])


func _on_asset_file_selected(path: String) -> void:
	if doc == null or _asset_target_slot == "":
		return
	_push_undo_snapshot()
	var res := doc.import_asset_file(path)
	if not bool(res.get("ok", false)):
		_set_status("素材读取失败：" + str(res.get("error", "")), true)
		return
	var att_id := doc.add_attachment(_asset_target_slot, str(res.asset_id), path.get_file().get_basename())
	if att_id == "":
		_set_status("添加附件失败", true)
		return
	_mark_dirty()
	_rebuild_slots()
	_rebuild_right()
	canvas.queue_redraw()
	_set_status("已为槽位追加附件，并切换为当前；可在下拉框里随时替换。")


func _on_ref_file_selected(path: String) -> void:
	if doc == null:
		return
	_push_undo_snapshot()
	var res := doc.import_reference_file(path)
	if not bool(res.get("ok", false)):
		_set_status("参考图读取失败：" + str(res.get("error", "")), true)
		return
	_mark_dirty()
	_rebuild_all()
	canvas.fit_view()
	_set_status("已导入完整参考图，默认以半透明置底显示。")


# ═════════════════════════ 头部/布局 ═════════════════════════

func _update_header() -> void:
	if _header_title == null:
		return
	if doc == null:
		_header_title.text = I18N.t("骨骼工坊")
		_header_sub.text = I18N.t("2D 分层立绘 · 槽位合成 · 自动蒙皮 · 原生导出")
		_header_sub.tooltip_text = _header_sub.text
		_sync_header_compact()
		return
	var pname := doc.project_name if doc.project_name != "" else "未命名"
	_header_title.text = I18N.t("骨骼工坊")
	if I18N.is_en():
		_header_sub.text = "%s%s  ·  %d slots  ·  %d bones  ·  %d actions" % [pname, " *" if _dirty else "", doc.slots.size(), doc.bones.size(), doc.animations.size()]
	else:
		_header_sub.text = "%s%s  ·  %d 槽位  ·  %d 骨骼  ·  %d 动作" % [pname, " *" if _dirty else "", doc.slots.size(), doc.bones.size(), doc.animations.size()]
	_header_sub.tooltip_text = _header_sub.text
	_sync_header_compact()


func _sync_header_compact() -> void:
	if _header_sub == null or _header_title_box == null:
		return
	# 英文按钮/标签更长：默认保留副标题并限制宽度；放大整体字体时收起副标题，
	# 把完整的项目名与计数放到悬停提示里，优先保证顶部关键操作完整可点。
	var compact := I18N.is_en() and font_scale > 1.05
	_header_sub.visible = not compact
	_header_title_box.custom_minimum_size.x = 0.0 if compact else 300.0


func _mark_dirty() -> void:
	if _header_sub != null and doc != null:
		# 标题保持短小；* 表示未保存改动
		var pname := doc.project_name if doc.project_name != "" else "未命名"
		if I18N.is_en():
			_header_sub.text = "%s%s  ·  %d slots  ·  %d bones  ·  %d actions" % [pname, " *" if _dirty else "", doc.slots.size(), doc.bones.size(), doc.animations.size()]
		else:
			_header_sub.text = "%s%s  ·  %d 槽位  ·  %d 骨骼  ·  %d 动作" % [pname, " *" if _dirty else "", doc.slots.size(), doc.bones.size(), doc.animations.size()]
		_header_sub.tooltip_text = _header_sub.text


func _on_layout_selected(idx: int) -> void:
	view_mode = ["bind", "weights", "anim", "review"][clampi(idx, 0, 3)]
	_apply_layout()


func _apply_layout() -> void:
	if view_mode == "weights":
		_set_mode("weights", true)
		left_show(true)
		right_show(true)
		timeline_open = false
	elif view_mode == "anim":
		_set_mode("pose", true)
		right_tab = "anim"
		left_show(false)
		right_show(true)
		timeline_open = true
	elif view_mode == "review":
		_set_mode("pose", true)
		left_show(false)
		right_show(false)
		timeline_open = false
	else:
		_set_mode("pose", true)
		right_tab = "bones"
		left_show(true)
		right_show(true)
		timeline_open = false
	if _layout_opt != null:
		_layout_opt.select(["bind", "weights", "anim", "review"].find(view_mode))
	_apply_timeline_visibility()
	_style_mode_buttons()
	_rebuild_right()
	if canvas != null:
		_fit_after_layout()


func _fit_after_layout() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	if canvas != null and canvas.size.x > 20.0:
		canvas.fit_view()
		_update_zoom_label()


func left_show(on: bool) -> void:
	if _left_panel != null:
		_left_panel.visible = on


func right_show(on: bool) -> void:
	if _right_panel != null:
		_right_panel.visible = on


func _set_mode(m: String, silent: bool = false) -> void:
	var changed: bool = m != canvas.mode
	if m == "topology":
		# 拓扑编辑始终针对 rest 网格：停播、清预览，避免在弯曲画面上改 rest 造成错觉。
		_anim_playing = false
		if _btn_play != null:
			_btn_play.text = "▶"
		canvas.reset_preview_physics()
		canvas.reset_all_pose()
		canvas._topo_hover_vertex = -1
		canvas._topo_hover_edge = Vector2i(-1, -1)
		canvas._topo_vertex_index = -1
	if changed:
		canvas.align_drag_enabled = false
	canvas.mode = m
	if not silent:
		right_tab = "topology" if m == "topology" else ("bones" if m == "pose" else "weights")
		_style_mode_buttons()
		_rebuild_right()
	elif changed:
		_style_mode_buttons()
	canvas.queue_redraw()


func _style_mode_buttons() -> void:
	if _btn_pose == null or canvas == null:
		return
	_apply_btn_kind(_btn_pose, "accent" if canvas.mode == "pose" and right_tab != "states" and right_tab != "skins" else "secondary")
	_apply_btn_kind(_btn_weights, "accent" if canvas.mode == "weights" else "secondary")
	if _btn_topo != null:
		_apply_btn_kind(_btn_topo, "accent" if canvas.mode == "topology" else "secondary")
	if _btn_states != null:
		_apply_btn_kind(_btn_states, "accent" if right_tab == "states" else "secondary")
	if _btn_skins != null:
		_apply_btn_kind(_btn_skins, "accent" if right_tab == "skins" else "secondary")
	if _btn_dragon != null:
		_apply_btn_kind(_btn_dragon, "accent" if right_tab == "dragon" else "secondary")


func _apply_btn_kind(b: Button, kind: String) -> void:
	var c := _btn(b.text, kind, true)
	for n in ["normal", "hover", "pressed", "disabled", "focus"]:
		b.add_theme_stylebox_override(n, c.get_theme_stylebox(n))
	for n in ["font_color", "font_hover_color", "font_pressed_color", "font_disabled_color"]:
		b.add_theme_color_override(n, c.get_theme_color(n))
	c.free()


func _apply_timeline_visibility() -> void:
	if _timeline_panel == null:
		return
	_timeline_panel.visible = view_mode != "review"
	_timeline_body.visible = timeline_open
	if timeline_open:
		_timeline_toggle.text = I18N.t("▾ 时间轴与动作")
	else:
		_timeline_toggle.text = I18N.t("▸ 时间轴与动作（已折叠）")


func _toggle_timeline() -> void:
	timeline_open = not timeline_open
	_apply_timeline_visibility()
	if timeline_open and timeline != null:
		_sync_timeline()


# ═════════════════════════ 槽位面板 ═════════════════════════

func _choose_slot(slot_id: String) -> void:
	if canvas != null:
		canvas.align_drag_enabled = false
	canvas.selected_slot_id = slot_id
	var s := doc.find_slot(slot_id)
	if not s.is_empty():
		var att := doc.current_attachment(s)
		if not att.is_empty():
			# 均匀软链不使用附件主骨绘制；权重面板默认显示链首骨的权重，避免选到链外骨。
			if doc._effective_mode(att, str(s.get("role", "unknown")), s) == "chain":
				var chain_ids := doc.resolved_soft_chain(slot_id)
				if not chain_ids.is_empty():
					canvas.weight_bone_id = str(chain_ids[0])
			elif str(att.get("bone_id", "")) != "" and doc.find_bone(str(att.bone_id)).size() > 0:
				canvas.weight_bone_id = str(att.bone_id)
	_rebuild_slots()
	canvas.queue_redraw()


func _on_add_slot() -> void:
	if doc == null:
		return
	_push_undo_snapshot()
	var sid := doc.add_slot("新槽位", "unknown")
	_choose_slot(sid)
	_dirty = true
	_mark_dirty()
	_rebuild_right()
	_set_status("已新增空槽位。点该行的＋图添加素材，或把部位下拉改为正确分类。")


func _rebuild_slots() -> void:
	if _slot_list == null:
		return
	var scroll_pos := _slot_scroll.scroll_vertical if _slot_scroll != null else 0
	for c in _slot_list.get_children():
		_slot_list.remove_child(c)
		c.queue_free()
	if doc == null:
		_slot_count.text = "0"
		return
	_slot_count.text = str(doc.slots.size())
	for i in doc.slots.size():
		_slot_list.add_child(_make_slot_row(i))
	if _slot_scroll != null:
		_slot_scroll.scroll_vertical = scroll_pos
	# 参考图区同步
	if _chk_ref != null:
		var has_ref := not doc.references.is_empty()
		_chk_ref.disabled = not has_ref
		_chk_ref.set_pressed_no_signal(has_ref and bool(doc.references[0].get("visible", true)))
		var sl := _left_panel.find_child("RefOpacity", true, false) as HSlider
		if sl != null:
			sl.editable = has_ref
			if has_ref:
				sl.set_value_no_signal(float(doc.references[0].get("opacity", 0.45)))
	_localize_subtree(_slot_list)


func _slot_thumbnail(asset_id: String) -> Texture2D:
	if _thumb_cache.has(asset_id):
		return _thumb_cache[asset_id]
	var tex := doc.texture_of(asset_id)
	if tex == null:
		return null
	var img := doc.image_of(asset_id)
	if img != null:
		var used := img.get_used_rect()
		if used.size.x > 0 and used.size.y > 0 and used.size != img.get_size():
			var atlas := AtlasTexture.new()
			atlas.atlas = tex
			atlas.region = Rect2(used)
			_thumb_cache[asset_id] = atlas
			return atlas
	_thumb_cache[asset_id] = tex
	return tex


func _make_slot_row(index: int) -> Control:
	var slot: Dictionary = doc.slots[index]
	var sid := str(slot.id)
	var selected: bool = sid == canvas.selected_slot_id
	var row := PanelContainer.new()
	row.custom_minimum_size.y = 90
	row.mouse_filter = Control.MOUSE_FILTER_STOP
	row.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var sb := _sb(Color("#21324a") if selected else Color("#182233"), Color("#4b8bd6") if selected else Color("#263449"), 8, 1, 6, 5)
	if selected:
		sb.border_width_left = 4
		sb.border_color = Color("#4b9af0")
	row.add_theme_stylebox_override("panel", sb)
	row.set_drag_forwarding(Callable(self, "_slot_drag_forward"), Callable(self, "_slot_can_drop"), Callable(self, "_slot_drop"))
	row.gui_input.connect(func(e: InputEvent) -> void:
		if e is InputEventMouseButton and e.button_index == MOUSE_BUTTON_LEFT and e.pressed:
			_choose_slot(sid)
			_rebuild_right())
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 5)
	h.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(h)
	var chk := CheckBox.new()
	chk.button_pressed = bool(slot.get("visible", true))
	chk.focus_mode = Control.FOCUS_NONE
	chk.tooltip_text = "显示 / 隐藏此槽位"
	chk.toggled.connect(func(on: bool) -> void:
		_push_undo_snapshot()
		doc.set_slot_visible(sid, on)
		_dirty = true
		_mark_dirty()
		canvas.queue_redraw())
	h.add_child(chk)
	var thumb := TextureRect.new()
	thumb.custom_minimum_size = Vector2(38, 42)
	thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	thumb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var att := doc.current_attachment(slot)
	if not att.is_empty():
		thumb.texture = _slot_thumbnail(str(att.get("asset_id", "")))
	h.add_child(thumb)
	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	v.add_theme_constant_override("separation", 2)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	h.add_child(v)
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 2)
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v.add_child(top)
	var num := _label("%02d" % (index + 1), 11, Color("#6f8db0"), true)
	top.add_child(num)
	var name_l := _label(str(slot.get("name", "槽位")), 13, C_TEXT if selected else Color("#d5e0ef"), true)
	name_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_l.clip_text = true
	name_l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top.add_child(name_l)
	var b_up := _btn("↑", "ghost", true)
	b_up.custom_minimum_size = Vector2(20, 20)
	b_up.tooltip_text = "向前（更靠前绘制）"
	b_up.pressed.connect(func() -> void: _move_slot(sid, -1))
	top.add_child(b_up)
	var b_down := _btn("↓", "ghost", true)
	b_down.custom_minimum_size = Vector2(20, 20)
	b_down.tooltip_text = "向后（更靠后绘制）"
	b_down.pressed.connect(func() -> void: _move_slot(sid, 1))
	top.add_child(b_down)
	# 权重来源徽标放在名称行右端，给下方两个模式下拉留出英文宽度。
	var row_mode := doc._effective_mode(att, str(slot.get("role", "unknown")), slot)
	var src_tag := _label("手绘" if str(att.get("weight_source", "auto")) != "auto" else ("软链" if row_mode == "chain" else ("软网" if row_mode == "soft" else "就绪")), 10, C_GOLD if str(att.get("weight_source", "auto")) != "auto" else C_MUTED)
	src_tag.tooltip_text = "手绘：权重来源含手工编辑，自动重建会保留；软网/软链：可变形；就绪：自动绑定"
	top.add_child(src_tag)
	var bottom := HBoxContainer.new()
	bottom.add_theme_constant_override("separation", 4)
	v.add_child(bottom)
	var role_opt := OptionButton.new()
	_style_option(role_opt, 11)
	role_opt.custom_minimum_size = Vector2(88, 26)
	role_opt.fit_to_longest_item = false
	role_opt.clip_text = true
	for role_id in ROLE_ORDER:
		role_opt.add_item(str(RigProject.ROLE_LABELS.get(role_id, role_id)))
	role_opt.select(maxi(0, ROLE_ORDER.find(str(slot.get("role", "unknown")))))
	role_opt.tooltip_text = "部位分类：决定自动绑定使用哪根骨骼与是否需要软网格"
	role_opt.item_selected.connect(_on_role_selected.bind(sid))
	bottom.add_child(role_opt)
	var att_opt := OptionButton.new()
	_style_option(att_opt, 11)
	att_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	att_opt.custom_minimum_size = Vector2(62, 26)
	att_opt.fit_to_longest_item = false
	att_opt.clip_text = true
	var atts: Array = slot.get("attachments", [])
	var cur_id := str(slot.get("current_attachment", ""))
	var cur_idx := 0
	for ai in atts.size():
		var at: Dictionary = atts[ai]
		att_opt.add_item("◈ " + str(at.get("name", "附件")), ai)
		if str(at.get("id", "")) == cur_id:
			cur_idx = ai
	if atts.is_empty():
		att_opt.add_item("（无附件）")
		att_opt.disabled = true
	else:
		att_opt.select(cur_idx)
		att_opt.tooltip_text = "当前显示的替换附件；同一槽位可放多张同部位素材"
		att_opt.item_selected.connect(_on_attachment_selected.bind(sid))
	bottom.add_child(att_opt)
	var b_add := _btn("＋图", "slot", true)
	b_add.custom_minimum_size = Vector2(42, 26)
	b_add.tooltip_text = "为这个槽位添加另一张替换素材（PNG）"
	b_add.pressed.connect(func() -> void:
		_asset_target_slot = sid
		_dlg_asset.popup_centered_ratio(0.62))
	bottom.add_child(b_add)
	# v2.1：重叠切片的变形策略与材质预设（材质只影响自动权重/网格密度，不破坏手绘权重）。
	var v21row := HBoxContainer.new()
	v21row.add_theme_constant_override("separation", 4)
	v.add_child(v21row)
	var mode_opt := OptionButton.new()
	_style_option(mode_opt, 11)
	mode_opt.custom_minimum_size = Vector2(96, 26)
	mode_opt.fit_to_longest_item = false
	mode_opt.clip_text = true
	mode_opt.tooltip_text = "自动：按部位与材质选择；刚性：整层只跟一根主骨；软网格：关节带/布料蒙皮；均匀软链：任意槽位按自定义骨链等分渐变"
	var mode_defs := [["auto", "变形 · 自动"], ["rigid", "变形 · 刚性"], ["soft", "变形 · 软网格"], ["chain", "变形 · 均匀软链"]]
	var cur_mode := str(slot.get("deform_mode", "auto"))
	var mode_idx := 0
	for mi in mode_defs.size():
		mode_opt.add_item(str(mode_defs[mi][1]))
		if str(mode_defs[mi][0]) == cur_mode:
			mode_idx = mi
	mode_opt.select(mode_idx)
	mode_opt.item_selected.connect(_on_deform_mode_selected.bind(sid))
	v21row.add_child(mode_opt)
	var mat_opt := OptionButton.new()
	_style_option(mat_opt, 11)
	mat_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mat_opt.custom_minimum_size = Vector2(96, 26)
	mat_opt.fit_to_longest_item = false
	mat_opt.clip_text = true
	mat_opt.tooltip_text = "材质预设：自动、护甲（密网格刚体感）、挂饰、皮肤、布料（软网格）"
	var mat_keys: Array = ["auto", "armor", "accessory", "skin", "cloth"]
	var cur_mat := str(slot.get("material_hint", "auto"))
	var mat_idx := 0
	for ki in mat_keys.size():
		var mk := str(mat_keys[ki])
		mat_opt.add_item(str(RigDocument.MATERIAL_LABELS.get(mk, mk)))
		if mk == cur_mat:
			mat_idx = ki
	mat_opt.select(mat_idx)
	mat_opt.item_selected.connect(_on_material_hint_selected.bind(sid))
	v21row.add_child(mat_opt)
	return row


func _slot_drag_forward(_at: Vector2) -> Variant:
	# 找到拖动源：鼠标下的槽位行。
	var m := get_viewport().get_mouse_position()
	for i in _slot_list.get_child_count():
		var r := _slot_list.get_child(i) as Control
		if r != null and r.get_global_rect().has_point(m):
			return {"slot_drag": i, "preview": _make_drag_preview("≡ 拖动槽位 · " + str(doc.slots[i].get("name", "")))}
	return null


func _make_drag_preview(text_value: String) -> Control:
	var p := PanelContainer.new()
	p.add_theme_stylebox_override("panel", _sb(Color("#244b78"), Color("#60a5fa"), 8, 1, 12, 8))
	p.add_child(_label(text_value, 14, Color.WHITE, true))
	var c := Control.new()
	c.add_child(p)
	return c


func _slot_can_drop(_at: Vector2, data: Variant) -> bool:
	return data is Dictionary and data.has("slot_drag")


func _slot_drop(at: Vector2, data: Variant) -> void:
	if not (data is Dictionary) or not data.has("slot_drag"):
		return
	var from := int(data.slot_drag)
	var to := _slot_row_at_y(at.y)
	if to < 0 or to == from or to >= doc.slots.size():
		return
	_push_undo_snapshot()
	var moved = doc.slots[from]
	doc.slots.remove_at(from)
	doc.slots.insert(to, moved)
	_dirty = true
	_mark_dirty()
	_rebuild_slots()
	canvas.queue_redraw()
	_set_status("已调整槽位绘制顺序。")


func _slot_row_at_y(y: float) -> int:
	for i in _slot_list.get_child_count():
		var r := _slot_list.get_child(i) as Control
		if r != null and y < r.position.y + r.size.y * 0.5:
			return i
	return _slot_list.get_child_count() - 1


func _move_slot(sid: String, delta: int) -> void:
	_push_undo_snapshot()
	if doc.move_slot(sid, delta):
		_dirty = true
		_mark_dirty()
		_rebuild_slots()
		canvas.queue_redraw()


func _on_role_selected(index: int, sid: String) -> void:
	if _suppress_signals or doc == null:
		return
	_push_undo_snapshot()
	var role := str(ROLE_ORDER[clampi(index, 0, ROLE_ORDER.size() - 1)])
	doc.set_slot_role(sid, role)
	_dirty = true
	_mark_dirty()
	_rebuild_right()
	canvas.queue_redraw()
	_set_status("槽位分类已改为「%s」，绑定已重算。" % RigProject.ROLE_LABELS.get(role, role))


func _on_attachment_selected(index: int, sid: String) -> void:
	if doc == null:
		return
	var s := doc.find_slot(sid)
	var atts: Array = s.get("attachments", [])
	if index < 0 or index >= atts.size():
		return
	_push_undo_snapshot()
	s.current_attachment = str(atts[index].id)
	_dirty = true
	_mark_dirty()
	_rebuild_slots()
	canvas.queue_redraw()
	_set_status("槽位「%s」已切换为附件「%s」。" % [str(s.name), str(atts[index].name)])


func _on_deform_mode_selected(index: int, sid: String) -> void:
	if _suppress_signals or doc == null:
		return
	var keys: Array = ["auto", "rigid", "soft", "chain"]
	var mode := str(keys[clampi(index, 0, keys.size() - 1)])
	if mode == "chain" and doc.resolved_soft_chain(sid).size() < 2 and doc.suggest_soft_chain(sid).size() < 2:
		_set_status("当前骨骼不足以建立均匀软链：至少需要两根已存在且不同的骨骼。", true)
		_rebuild_slots()
		return
	_push_undo_snapshot()
	doc.set_slot_deform_mode(sid, mode)
	if mode == "chain":
		var first_chain := doc.resolved_soft_chain(sid)
		if not first_chain.is_empty():
			canvas.weight_bone_id = str(first_chain[0])
	_dirty = true
	_mark_dirty()
	canvas.rebuild_cache()
	canvas.queue_redraw()
	_rebuild_slots()
	_rebuild_right()
	var names := {"auto": "自动（按部位与材质）", "rigid": "刚性整层", "soft": "软网格", "chain": "均匀软链模板"}
	var tail := "请到权重/蒙皮面板调整骨链顺序。" if mode == "chain" else "自动网格与权重已重算。"
	_set_status("槽位「%s」采用%s；%s" % [str(doc.find_slot(sid).get("name", "")), str(names[mode]), tail])


func _on_material_hint_selected(index: int, sid: String) -> void:
	if _suppress_signals or doc == null:
		return
	var keys: Array = ["auto", "armor", "accessory", "skin", "cloth"]
	var hint := str(keys[clampi(index, 0, keys.size() - 1)])
	_push_undo_snapshot()
	doc.set_slot_material_hint(sid, hint)
	_dirty = true
	_mark_dirty()
	canvas.rebuild_cache()
	canvas.queue_redraw()
	_rebuild_slots()
	_rebuild_right()
	_set_status("槽位「%s」材质预设改为「%s」；手绘权重保持不变。" % [str(doc.find_slot(sid).get("name", "")), str(RigDocument.MATERIAL_LABELS.get(hint, hint))])


func _on_ref_toggled(on: bool) -> void:
	if doc == null or doc.references.is_empty():
		return
	doc.references[0]["visible"] = on
	canvas.queue_redraw()


func _on_ref_opacity(value: float) -> void:
	if doc == null or doc.references.is_empty():
		return
	doc.references[0]["opacity"] = value
	canvas.queue_redraw()


func _on_ref_under_toggled(on: bool) -> void:
	canvas.lock_reference = on
	canvas.queue_redraw()


# ═════════════════════════ 右侧面板 ═════════════════════════

func _rebuild_right() -> void:
	if _right_body == null:
		return
	_suppress_signals = true
	for c in _right_body.get_children():
		_right_body.remove_child(c)
		c.queue_free()
	if doc == null:
		_right_body.add_child(_hint("导入图层目录后，这里会显示骨骼层级、选中骨参数与权重工具。"))
		_localize_subtree(_right_body)
		_suppress_signals = false
		return
	if canvas.mode == "topology" or right_tab == "topology":
		_right_title.text = "手动拓扑 · 顶点与三角网"
		_build_topology_panel()
	elif canvas.mode == "weights" or right_tab == "weights":
		_right_title.text = "软网格与权重"
		_build_weights_panel()
	elif right_tab == "anim":
		_right_title.text = "动作与事件"
		_build_anim_panel()
	elif right_tab == "states":
		_right_title.text = "状态机 · 动作切换"
		_build_states_panel()
	elif right_tab == "skins":
		_right_title.text = "换肤 · 外观套装"
		_build_skins_panel()
	elif right_tab == "dragon":
		_right_title.text = "DragonBones 动作导入"
		_build_dragon_panel()
	else:
		_right_title.text = "骨骼与绑定"
		_build_bones_panel()
	# 标题是复用控件；每次 _rebuild_right 都重新写入中文原文，需丢弃旧缓存再按当前语言翻译。
	if _right_title.has_meta("_i18n_raw_text"):
		_right_title.remove_meta("_i18n_raw_text")
	_localize_subtree(_right_title)
	_localize_subtree(_right_body)
	_suppress_signals = false


func _build_bones_panel() -> void:
	_build_alignment_card()
	# 骨架层级
	_right_body.add_child(_hint("骨架层级（从根到末梢）。点击选择；画布拖骨摆姿，拖选中骨的圆形手柄改 rest。"))
	var tree := VBoxContainer.new()
	tree.add_theme_constant_override("separation", 2)
	_right_body.add_child(tree)
	for b in doc.topo_bones():
		var bid := str(b.id)
		var depth := doc.bone_depth(bid)
		var active: bool = bid == canvas.active_bone_id
		var row := _btn("  ".repeat(depth) + ("▸ " if depth == 0 else "└ ") + str(b.name), "accent" if active else "ghost", true)
		row.alignment = HORIZONTAL_ALIGNMENT_LEFT
		row.custom_minimum_size.y = 25
		row.pressed.connect(func() -> void:
			canvas.active_bone_id = bid
			canvas.selected_bones.clear()
			canvas.selected_bones.append(bid)
			canvas.rebuild_cache()
			canvas.queue_redraw()
			_rebuild_right())
		tree.add_child(row)
	_right_body.add_child(HSeparator.new())
	# 选中骨参数
	var b0 := doc.find_bone(canvas.active_bone_id)
	if b0.is_empty():
		_right_body.add_child(_hint("未选中骨骼。在画布点击一根骨，或在上方层级中点击。"))
	else:
		var card := PanelContainer.new()
		card.add_theme_stylebox_override("panel", _sb(Color("#182538"), Color("#2f4868"), 9, 1, 10, 8))
		_right_body.add_child(card)
		var cv := VBoxContainer.new()
		cv.add_theme_constant_override("separation", 5)
		card.add_child(cv)
		var name_row := HBoxContainer.new()
		name_row.add_theme_constant_override("separation", 6)
		cv.add_child(name_row)
		name_row.add_child(_label("名称", 12, C_MUTED))
		var name_edit := LineEdit.new()
		name_edit.text = str(b0.name)
		name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_style_edit(name_edit, 13)
		name_edit.text_submitted.connect(func(v: String) -> void: _rename_bone(str(b0.id), v))
		name_edit.focus_exited.connect(func() -> void: _rename_bone(str(b0.id), name_edit.text))
		name_row.add_child(name_edit)
		var parent_row := HBoxContainer.new()
		parent_row.add_theme_constant_override("separation", 6)
		cv.add_child(parent_row)
		parent_row.add_child(_label("父骨骼", 12, C_MUTED))
		var popt := OptionButton.new()
		_style_option(popt, 12)
		popt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		popt.add_item("（无 · 根骨）")
		var parent_idx := 0
		for j in doc.bones.size():
			var ob: Dictionary = doc.bones[j]
			popt.add_item(str(ob.name), j)
			if str(ob.id) == str(b0.parent):
				parent_idx = j + 1
		popt.select(parent_idx)
		popt.item_selected.connect(func(idx: int) -> void:
			var target_id := "" if idx == 0 else str(doc.bones[idx - 1].id)
			_push_undo_snapshot()
			var err := doc.update_bone(str(b0.id), {"parent": target_id})
			if err != "":
				_undo.pop_back()
				_set_status(err, true)
			else:
				_dirty = true
				_mark_dirty()
				canvas.rebuild_cache()
				_rebuild_right())
		parent_row.add_child(popt)
		var grid := GridContainer.new()
		grid.columns = 4
		grid.add_theme_constant_override("h_separation", 6)
		grid.add_theme_constant_override("v_separation", 5)
		cv.add_child(grid)
		for def in [["origin_x", "X", float(b0.origin.x)], ["origin_y", "Y", float(b0.origin.y)], ["angle", "角度°", rad_to_deg(float(b0.angle))], ["length", "长度", float(b0.length)]]:
			grid.add_child(_label(str(def[1]), 12, C_MUTED))
			var sp := SpinBox.new()
			sp.value = float(def[2])
			sp.step = 0.5 if def[0] != "angle" and def[0] != "length" else 1.0
			_style_spin(sp, 90)
			sp.value_changed.connect(func(v: float) -> void: _set_bone_numeric(str(b0.id), str(def[0]), v))
			grid.add_child(sp)
		# 4 列网格：每行两个字段组会太挤，改为每个字段占 2 列 ×2 行排列。
		# 重新排成 2 列标签 + 2 列输入 × 4 行。
		var old_children := grid.get_children()
		for oc in old_children:
			grid.remove_child(oc)
		grid.columns = 4
		for k in 4:
			var lab := _label(str([["原点 X", "原点 Y", "角度°", "骨长"]][0][k]), 11, C_MUTED)
			grid.add_child(lab)
			var sb2 := SpinBox.new()
			var key: String = ["origin_x", "origin_y", "angle", "length"][k]
			sb2.value = float(b0.origin.x) if key == "origin_x" else (float(b0.origin.y) if key == "origin_y" else (rad_to_deg(float(b0.angle)) if key == "angle" else float(b0.length)))
			sb2.step = 1.0 if key == "angle" or key == "length" else 0.5
			sb2.min_value = 4.0 if key == "length" else -100000.0
			_style_spin(sb2, 84)
			sb2.value_changed.connect(func(v: float) -> void: _set_bone_numeric(str(b0.id), key, v))
			grid.add_child(sb2)
		for oc in old_children:
			oc.queue_free()
		var pose_row := HBoxContainer.new()
		pose_row.add_theme_constant_override("separation", 6)
		cv.add_child(pose_row)
		pose_row.add_child(_label("姿态预览", 12, C_MUTED))
		_spin_pose = SpinBox.new()
		_spin_pose.step = 1.0
		_spin_pose.value_changed.connect(func(v: float) -> void:
			if not _suppress_signals and canvas != null:
				canvas.set_preview_degrees(str(b0.id), v))
		_style_spin(_spin_pose, 84)
		pose_row.add_child(_spin_pose)
		_btn_reset_bone = _btn("复位此骨", "secondary", true)
		_btn_reset_bone.pressed.connect(func() -> void:
			canvas.reset_pose(str(b0.id))
			_update_pose_widgets())
		pose_row.add_child(_btn_reset_bone)
		var ops := HBoxContainer.new()
		ops.add_theme_constant_override("separation", 5)
		cv.add_child(ops)
		var add_child_btn := _btn("＋ 子骨", "slot", true)
		add_child_btn.tooltip_text = "在所选骨的末端延伸一根新骨，并自动重建绑定"
		add_child_btn.pressed.connect(func() -> void: _add_bone(str(b0.id)))
		ops.add_child(add_child_btn)
		var add_root_btn := _btn("＋ 根骨", "secondary", true)
		add_root_btn.pressed.connect(func() -> void: _add_bone(""))
		ops.add_child(add_root_btn)
		var del_btn := _btn("删除", "danger", true)
		del_btn.pressed.connect(func() -> void: _delete_bone(str(b0.id)))
		ops.add_child(del_btn)
	_update_pose_widgets()
	# IK 约束
	_right_body.add_child(HSeparator.new())
	var ik_count := 0
	var spring_count := 0
	for c in doc.constraints:
		if str(c.get("type", "ik")) == "spring":
			spring_count += 1
		else:
			ik_count += 1
	var ik_head := _section("逆向运动学 IK", str(ik_count))
	_right_body.add_child(ik_head)
	var ik_hint := _hint("IK 让末端骨自动指向目标点；末端骨通常选前臂骨或小腿骨，链长 2 表示带上一级关节。")
	_right_body.add_child(ik_hint)
	for ci in doc.constraints.size():
		if str(doc.constraints[ci].get("type", "ik")) != "spring":
			_right_body.add_child(_make_constraint_card(ci))
	var ik_add := _btn("＋ 为所选骨添加 IK 约束", "slot", true)
	ik_add.disabled = b0.is_empty()
	ik_add.pressed.connect(func() -> void: _add_ik(str(b0.id)))
	_right_body.add_child(ik_add)
	# 弹簧惯性物理（披风、后发、挂饰等次级运动）
	_right_body.add_child(HSeparator.new())
	_right_body.add_child(_section("弹簧惯性物理", str(spring_count)))
	_right_body.add_child(_hint("阻尼角弹簧叠加在动画姿态上：角色移动时末端因惯性滞后，随后回弹；重力让下垂骨略向地面摆动。编辑器播放动作即可预览，无需烘焙关键帧。"))
	for ci in doc.constraints.size():
		if str(doc.constraints[ci].get("type", "ik")) == "spring":
			_right_body.add_child(_make_spring_card(ci))
	var spring_add := _btn("＋ 为所选骨添加物理约束", "slot", true)
	spring_add.disabled = b0.is_empty()
	spring_add.tooltip_text = "适合披风下骨、后发、尾巴、挂饰；根、躯干等承重骨通常不需要。"
	spring_add.pressed.connect(func() -> void: _add_spring(str(b0.id)))
	_right_body.add_child(spring_add)
	# v2.2.4 关节带覆盖诊断：只读、不修改网格；对“测不准”的窄带明确报素材不足。
	_right_body.add_child(HSeparator.new())
	_right_body.add_child(_section("关节带漏缝诊断 · 原始 alpha", "只读"))
	_right_body.add_child(_hint("只在真实父子关节带内，用未外渗的原图 alpha 栅格化比较静置/当前姿态的重叠保持率与轮廓面积。提示可能漏缝、拉伸或素材不足，不会自动改图或保证修补。摆姿/改网格后请重新诊断。"))
	var diag_btn := _btn("诊断当前姿态", "secondary", true)
	diag_btn.tooltip_text = "只读分析，不进入撤销栈；建议在 90° / 120° 压力姿态及正式待机姿态分别运行。"
	diag_btn.pressed.connect(_run_seam_diagnostics)
	_right_body.add_child(diag_btn)
	if _seam_report.is_empty():
		_right_body.add_child(_hint("尚未诊断。未选中的关节和素材不足的关节不会显示为通过。"))
	else:
		var counts: Dictionary = _seam_report.get("status_counts", {})
		var overall := str(_seam_report.get("overall", "warn"))
		var color := C_TEAL if overall == "pass" else (C_ROSE if overall == "fail" else C_GOLD)
		var headline := _label("结论：%s　通过 %d · 关注 %d · 未通过 %d · 素材不足 %d" % [
			{"pass": "未发现关节带漏缝", "fail": "发现高风险分离/塌陷", "warn": "需要人工确认"}.get(overall, "需要人工确认"),
			int(counts.get("pass", 0)), int(counts.get("warn", 0)), int(counts.get("fail", 0)), int(counts.get("insufficient", 0))], 12, color, true)
		headline.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_right_body.add_child(headline)
		for j in _seam_report.get("joints", []):
			var st := str(j.get("status", "skipped"))
			var mark: String = {"pass": "✓ 通过", "warn": "△ 关注", "fail": "✗ 未通过", "insufficient": "? 素材不足"}.get(st, st)
			var jl := _label("%s · %s　重叠保持 %.0f%%　面积 %.0f%%" % [mark, str(j.get("slot_name", "")), float(j.get("overlap_retention", 0.0)) * 100.0, float(j.get("area_ratio", 0.0)) * 100.0], 11, C_TEAL if st == "pass" else (C_ROSE if st == "fail" else C_GOLD))
			jl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			jl.tooltip_text = "；".join(PackedStringArray(j.get("reasons", []))) + "。静置重叠 %d / 当前重叠 %d 采样（%d×%d）。" % [int(j.get("rest_overlap_px", 0)), int(j.get("posed_overlap_px", 0)), int(_seam_report.get("resolution", 256)), int(_seam_report.get("resolution", 256))]
			_right_body.add_child(jl)
		_right_body.add_child(_hint("“素材不足”只说明透明重叠太窄或静置重叠样本太少，当前方法无法可靠判断，不等于通过；肩部常被其它层遮挡，需结合截图人工确认或补切。"))
	_right_body.add_child(HSeparator.new())
	var foot := HBoxContainer.new()
	foot.add_theme_constant_override("separation", 6)
	_right_body.add_child(foot)
	var reauto := _btn("重新自动绑定", "secondary", true)
	reauto.tooltip_text = "按当前部位分类重新生成全部槽位的网格与权重（手工权重会被覆盖）"
	reauto.pressed.connect(func() -> void:
		_push_undo_snapshot()
		doc.rebuild_bindings(false)
		_dirty = true
		_mark_dirty()
		canvas.rebuild_cache()
		canvas.queue_redraw()
		_set_status("已按当前槽位类型重新生成网格与自动权重。"))
	foot.add_child(reauto)
	var reset_all := _btn("复位全部预览", "secondary", true)
	reset_all.pressed.connect(func() -> void:
		canvas.reset_all_pose()
		_update_pose_widgets())
	foot.add_child(reset_all)


## v2.2.4：与预览相同的蒙皮求值，但返回画布世界坐标供只读覆盖诊断栅格化。
func _diag_world_vertices() -> Dictionary:
	var posed: Dictionary = canvas._compute_pose()
	var skin: Dictionary = {}
	for bid in posed.keys():
		skin[bid] = (posed[bid] as Transform2D) * canvas._rest(bid).affine_inverse()
	var out: Dictionary = {}
	for s in doc.slots:
		var sid := str(s.get("id", ""))
		var m: Dictionary = doc.current_attachment(s).get("mesh", {})
		var verts: PackedVector2Array = m.get("verts", PackedVector2Array())
		var weights: Dictionary = m.get("weights", {})
		var pts := PackedVector2Array()
		pts.resize(verts.size())
		for i in verts.size():
			var p: Vector2 = verts[i]
			var acc := Vector2.ZERO
			var any := false
			for bid in weights.keys():
				var wv: PackedFloat32Array = weights[bid]
				if i >= wv.size():
					continue
				var w := float(wv[i])
				if w <= 0.00001:
					continue
				any = true
				acc += w * ((skin.get(bid, Transform2D.IDENTITY) as Transform2D) * p)
			pts[i] = acc if any else p
		out[sid] = pts
	return out


func _run_seam_diagnostics() -> void:
	if doc == null or doc.slots.is_empty():
		_set_status("没有可诊断的工程，请先导入分层 PNG。", true)
		return
	var diag = RigSeamDiagnostics.new()
	var rep: Dictionary = diag.analyze_pose(doc, _diag_world_vertices())
	if not bool(rep.get("ok", false)):
		_seam_report = {}
		_rebuild_right()
		_set_status("关节带诊断失败：" + str(rep.get("error", "未知错误")), true)
		return
	_seam_report = rep
	var counts: Dictionary = rep.status_counts
	var overall := str(rep.overall)
	if int(counts.get("fail", 0)) > 0:
		_set_status("关节带诊断：未通过 %d · 关注 %d · 通过 %d · 素材不足 %d。查看右侧定位，不自动判绿。" % [int(counts.fail), int(counts.warn), int(counts.pass), int(counts.insufficient)], true)
	elif int(counts.get("warn", 0)) > 0 or int(counts.get("insufficient", 0)) > 0:
		_set_status("关节带诊断：通过 %d · 关注 %d · 素材/重叠不足 %d；未通过 0，仍需人工确认。" % [int(counts.pass), int(counts.warn), int(counts.insufficient)], true)
	else:
		_set_status("关节带诊断：%d 个有足够重叠的关节带在当前姿态下覆盖稳定；仅代表当前姿态。" % int(counts.pass))
	_rebuild_right()


func _rename_bone(bid: String, value: String) -> void:
	var b := doc.find_bone(bid) if doc != null else {}
	if b.is_empty() or value.strip_edges() == str(b.name):
		return
	_push_undo_snapshot()
	doc.update_bone(bid, {"name": value})
	_dirty = true
	_mark_dirty()
	_rebuild_right()
	canvas.queue_redraw()


func _set_bone_numeric(bid: String, key: String, value: float) -> void:
	if _suppress_signals or doc == null:
		return
	var b := doc.find_bone(bid)
	if b.is_empty():
		return
	var changes := {}
	if key == "origin_x":
		changes["origin"] = Vector2(value, float(b.origin.y))
	elif key == "origin_y":
		changes["origin"] = Vector2(float(b.origin.x), value)
	elif key == "angle":
		changes["angle"] = deg_to_rad(value)
	elif key == "length":
		changes["length"] = value
	doc.update_bone(bid, changes)
	_dirty = true
	_mark_dirty()
	canvas.rebuild_cache()
	_update_pose_widgets()


func _update_pose_widgets() -> void:
	if canvas == null or _spin_pose == null or not is_instance_valid(_spin_pose):
		return
	var b := doc.find_bone(canvas.active_bone_id) if doc != null else {}
	if b.is_empty():
		return
	_suppress_signals = true
	_spin_pose.set_value_no_signal(canvas.get_pose_degrees(str(b.id)))
	_suppress_signals = false


func _add_bone(parent_id: String) -> void:
	_push_undo_snapshot()
	var origin := Vector2(float(doc.canvas_size.x) * 0.5, float(doc.canvas_size.y) * 0.5)
	var angle := 0.0
	if parent_id != "":
		var pb := doc.find_bone(parent_id)
		if not pb.is_empty():
			var g := Transform2D(float(pb.angle), pb.origin)
			origin = g * Vector2(float(pb.length), 0.0)
			angle = float(pb.angle)
	var bid := doc.add_bone(parent_id, origin, angle, 48.0)
	canvas.active_bone_id = bid
	canvas.selected_bones.clear()
	canvas.selected_bones.append(bid)
	canvas.rebuild_cache()
	_dirty = true
	_mark_dirty()
	_rebuild_right()
	canvas.queue_redraw()
	_set_status("已新增骨骼，可在右侧改名、调长度或拖画布端点；切到权重布局选中新骨，即可把它的影响涂到附件网格上。")


func _delete_bone(bid: String) -> void:
	var notes := doc.delete_bone(bid)
	canvas.active_bone_id = ""
	canvas.selected_bones.clear()
	canvas.rebuild_cache()
	_dirty = true
	_mark_dirty()
	_rebuild_right()
	canvas.queue_redraw()
	_set_status("已删除骨骼；" + ("；".join(PackedStringArray(notes.slice(0, 2))) if not notes.is_empty() else "子骨已自动改挂上级。"))


func _make_constraint_card(ci: int) -> Control:
	var c: Dictionary = doc.constraints[ci]
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", _sb(Color("#1d2436"), Color("#38415b"), 7, 1, 8, 6))
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	card.add_child(v)
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 5)
	v.add_child(top)
	var bn := str(doc.find_bone(str(c.get("bone_id", ""))).get("name", "?"))
	var chk := CheckBox.new()
	chk.text = "IK · " + bn
	_style_check(chk, 12)
	chk.button_pressed = bool(c.get("enabled", true))
	chk.toggled.connect(func(on: bool) -> void:
		c["enabled"] = on
		canvas.queue_redraw())
	top.add_child(chk)
	var chain_l := _label("链长", 11, C_MUTED)
	top.add_child(chain_l)
	var sp_n := SpinBox.new()
	sp_n.min_value = 1
	sp_n.max_value = 8
	sp_n.step = 1
	sp_n.value = int(c.get("chain_length", 2))
	_style_spin(sp_n, 58)
	sp_n.value_changed.connect(func(val: float) -> void:
		c["chain_length"] = clampi(int(val), 1, 8)
		canvas.queue_redraw())
	top.add_child(sp_n)
	var del := _btn("✕", "danger", true)
	del.tooltip_text = "删除约束"
	del.pressed.connect(func() -> void:
		_push_undo_snapshot()
		doc.constraints.remove_at(ci)
		_rebuild_right()
		canvas.queue_redraw())
	top.add_child(del)
	var grow := HBoxContainer.new()
	grow.add_theme_constant_override("separation", 4)
	v.add_child(grow)
	grow.add_child(_label("目标", 11, C_MUTED))
	var tx := SpinBox.new()
	tx.value = float(c.target[0]) if c.get("target", [0, 0]).size() > 0 else 0.0
	_style_spin(tx, 74)
	tx.value_changed.connect(func(val: float) -> void:
		var arr: Array = c.get("target", [0.0, 0.0])
		arr = [val, float(arr[1]) if arr.size() > 1 else 0.0]
		c["target"] = arr
		canvas.queue_redraw())
	grow.add_child(tx)
	var ty := SpinBox.new()
	ty.value = float(c.target[1]) if c.get("target", [0, 0]).size() > 1 else 0.0
	_style_spin(ty, 74)
	ty.value_changed.connect(func(val: float) -> void:
		var arr: Array = c.get("target", [0.0, 0.0])
		c["target"] = [float(arr[0]) if arr.size() > 0 else 0.0, val]
		canvas.queue_redraw())
	grow.add_child(ty)
	return card


func _add_ik(bone_id: String) -> void:
	if doc.find_bone(bone_id).is_empty():
		return
	_push_undo_snapshot()
	# 默认目标放在骨头末端前方 30px，方便看到明显变形。
	var b := doc.find_bone(bone_id)
	var tip: Vector2 = Transform2D(float(b.angle), b.origin) * Vector2(float(b.length) + 30.0, 0.0)
	var chain: int = 1
	var cur := str(b.parent)
	while cur != "" and chain < 2:
		chain += 1
		cur = str(doc.find_bone(cur).get("parent", ""))
	doc.constraints.append({
		"id": "ik_" + str(doc.constraints.size() + 1) + "_" + str(Time.get_ticks_msec()),
		"name": "IK " + str(b.name), "type": "ik", "bone_id": bone_id,
		"chain_length": chain, "target": [snappedf(tip.x, 0.1), snappedf(tip.y, 0.1)],
		"target_bone": "", "mix": 1.0, "iterations": 12, "enabled": true,
	})
	_dirty = true
	_mark_dirty()
	_rebuild_right()
	canvas.queue_redraw()
	_set_status("已为「%s」添加 IK。拖目标数值或在导出运行时中 set_ik_target() 驱动；已随 Godot 工程原生导出。" % b.name)


func _make_spring_card(ci: int) -> Control:
	var c: Dictionary = doc.constraints[ci]
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", _sb(Color("#1b2334"), Color("#3b4261"), 7, 1, 8, 6))
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	card.add_child(v)
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 5)
	v.add_child(top)
	var bn := str(doc.find_bone(str(c.get("bone_id", ""))).get("name", "?"))
	var chk := CheckBox.new()
	chk.text = "物理 · " + bn
	chk.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_style_check(chk, 12)
	chk.button_pressed = bool(c.get("enabled", true))
	chk.toggled.connect(func(on: bool) -> void:
		c["enabled"] = on
		_dirty = true
		_mark_dirty()
		canvas.reset_preview_physics())
	top.add_child(chk)
	var del := _btn("✕", "danger", true)
	del.tooltip_text = "删除物理约束"
	del.pressed.connect(func() -> void:
		_push_undo_snapshot()
		doc.constraints.remove_at(ci)
		canvas.reset_preview_physics()
		_dirty = true
		_mark_dirty()
		_rebuild_right())
	top.add_child(del)
	# [键, 标签, 最小值, 最大值, 步长, 默认值]
	var specs: Array = [
		["stiffness", "弹性", 1.0, 80.0, 1.0, 14.0],
		["damping", "阻尼", 0.0, 24.0, 0.1, 4.0],
		["gravity", "重力", 0.0, 1.0, 0.01, 0.25],
		["inertia", "惯性", 0.0, 2.0, 0.05, 0.7],
		["limit", "限角°", 5.0, 90.0, 1.0, 32.0],
		["ground_y", "地面 Y", 0.0, 4096.0, 1.0, roundf(float(doc.canvas_size.y) * 0.9)],
		["restitution", "反弹", 0.0, 0.8, 0.05, 0.0],
	]
	var tips := {
		"stiffness": "弹性越大，回弹越快、摆动越硬。",
		"damping": "阻尼越大，摆动衰减越快；过小会持续晃动。",
		"gravity": "0=完全保持初始造型；越大越趋向下垂，上限 1。",
		"inertia": "角色或父骨加速时，末端滞后的幅度；0=忽略惯性。",
		"limit": "相对动画姿态的最大物理偏角，防止穿模。",
		"ground_y": "地面碰撞线的 rig 本地 Y 坐标（px，向下为正）；线在脚底略上方时容易看到落到地面的效果。",
		"restitution": "触地反弹系数：0=粘地不弹，越大反弹越明显（上限 0.8）。",
	}
	for row_i in int(ceil(float(specs.size()) / 2.0)):
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 4)
		v.add_child(row)
		for col_i in 2:
			var idx := row_i * 2 + col_i
			if idx >= specs.size():
				break
			var spec: Array = specs[idx]
			var key := str(spec[0])
			var lab := _label(str(spec[1]), 11, C_MUTED)
			lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			row.add_child(lab)
			var sp := SpinBox.new()
			sp.name = "SpringParam_%s_%s" % [str(c.get("id", "")), key]
			# 必须先套通用样式：它会写入默认步长 1.0，之后再设置物理参数的范围与步长，
			# 否则小数（阻尼/重力/惯性）会被按整数显示和取整。
			_style_spin(sp, 92)
			sp.min_value = float(spec[2])
			sp.max_value = float(spec[3])
			sp.step = float(spec[4])
			sp.value = float(c.get(key, spec[5]))
			sp.allow_greater = false
			sp.allow_lesser = false
			sp.tooltip_text = str(tips[key])
			sp.value_changed.connect(func(val: float) -> void:
				c[key] = val
				_dirty = true
				_mark_dirty()
				if key == "ground_y" or key == "restitution":
					canvas.reset_preview_physics())
			row.add_child(sp)
	# 地面碰撞是可选限制（默认关闭）：它只约束该弹簧骨末端点不可穿过 rig 本地水平线，
	# 不是通用刚体/骨间碰撞；旧工程缺省字段时保持原行为。
	var gchk := CheckBox.new()
	gchk.name = "SpringGround_%s" % str(c.get("id", ""))
	gchk.text = "启用地面碰撞（弹簧末端不可穿线）"
	gchk.tooltip_text = "开启后，该弹簧骨末端碰到下方地面线会停止/反弹，并在画布显示橙色地面线。"
	_style_check(gchk, 12)
	gchk.button_pressed = bool(c.get("ground_collision", false))
	gchk.toggled.connect(func(on: bool) -> void:
		c["ground_collision"] = on
		_dirty = true
		_mark_dirty()
		canvas.reset_preview_physics()
		_set_status("「%s」的地面碰撞：%s。" % [bn, "开" if on else "关"]))
	v.add_child(gchk)
	return card


func _add_spring(bone_id: String) -> void:
	var b := doc.find_bone(bone_id)
	if b.is_empty():
		return
	for old in doc.constraints:
		if str(old.get("type", "ik")) == "spring" and str(old.get("bone_id", "")) == bone_id:
			_set_status("「%s」已有物理约束，可直接调参数。" % b.name, true)
			return
	_push_undo_snapshot()
	var is_drape := str(b.name).findn("披风") >= 0 or str(b.name).findn("后发") >= 0 or str(b.name).findn("尾") >= 0
	doc.constraints.append({
		"id": "spring_" + str(doc.constraints.size() + 1) + "_" + str(Time.get_ticks_msec()),
		"name": "物理 " + str(b.name), "type": "spring", "bone_id": bone_id,
		"enabled": true, "stiffness": 12.0 if is_drape else 16.0,
		"damping": 3.8 if is_drape else 4.2, "gravity": 0.3 if is_drape else 0.18,
		"inertia": 0.8 if is_drape else 0.6, "limit": 40.0 if is_drape else 30.0,
		"ground_collision": false, "ground_y": roundf(float(doc.canvas_size.y) * 0.9), "restitution": 0.0,
	})
	canvas.reset_preview_physics()
	_dirty = true
	_mark_dirty()
	_rebuild_right()
	_set_status("已为「%s」添加弹簧惯性物理。播放预设「举剑待机」或「披风飘动」查看回弹；参数与约束会随 Godot 工程导出。" % b.name)


func _build_topology_panel() -> void:
	var slot: Dictionary = canvas._current_slot()
	if slot.is_empty():
		_right_body.add_child(_hint("先选择一个槽位，再编辑它的三角网格拓扑。"))
		return
	var att := doc.current_attachment(slot)
	if att.is_empty():
		_right_body.add_child(_hint("当前槽位没有附件。先给槽位添加 PNG 素材。"))
		return
	var mesh: Dictionary = att.get("mesh", {})
	var nv: int = (mesh.get("verts", PackedVector2Array()) as PackedVector2Array).size()
	var nt: int = (mesh.get("tris", []) as Array).size()
	var manual_topo: bool = bool(att.get("topology_edited", false))
	var src_txt: String = {"auto": "自动权重", "manual": "手工权重 / 拓扑", "mixed": "手绘 + 锁定骨"}.get(str(att.get("weight_source", "auto")), "自动权重")
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", _sb(Color("#182538"), Color("#2f4868"), 9, 1, 10, 8))
	_right_body.add_child(card)
	var cv := VBoxContainer.new()
	cv.add_theme_constant_override("separation", 6)
	card.add_child(cv)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 6)
	cv.add_child(head)
	head.add_child(_label(str(slot.name), 15, Color("#eaf4ff"), true))
	var badge := _label("手工拓扑 · 已保护" if manual_topo else "自动拓扑 · 可微调", 11, C_GOLD if manual_topo else C_TEAL)
	badge.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	head.add_child(badge)
	cv.add_child(_hint(I18N.display("当前附件：%s · %d 顶点 / %d 三角形" % [str(att.get("name", "—")), nv, nt])))
	var info := _label(I18N.display("权重来源：%s" % I18N.display(src_txt)), 11, C_TEAL)
	info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	cv.add_child(info)
	if nv == 0 or nt == 0:
		_right_body.add_child(_hint("这个附件目前没有三角网格。先切回权重/绑定页做自动绑定，或点下方恢复自动重建。"))
	else:
		_right_body.add_child(_hint("编辑的是 rest 网格（已清空预览姿态并停止播放）。改拓扑不会改原 PNG，也不会改骨骼与已保存动作。"))
		_right_body.add_child(_hint("① 鼠标移到青色圆点：拖动单个顶点，位置吸附 0.25 px。\n② 鼠标移到青色三角边：边变金色并出现中点，左键点击即可插入新顶点。\n③ 右键金色三角边：把该边折叠成一个中点，少一个顶点（仅流形可折叠边）。\n④ 权重不会重算：新顶点/合并点权重与 UV 取原边两端平均，权重和保持 1。"))
		_right_body.add_child(_hint("左键细分会拆分共享边的 1–2 个三角形；右键折叠会移除共享边的 1–2 个三角形及一个顶点，若会产生退化/重复三角形则拒绝。两者都不新增骨骼、不重连层级。"))
		var stat_text: String = "手工拓扑保护中：普通重绑、模式切换不会覆盖当前 %d 顶点 / %d 三角形。" % [nv, nt] if manual_topo else "尚未手工改拓扑；第一次修改会自动转为手工保护版本。"
		var stat := _label(stat_text, 11, C_GOLD if manual_topo else C_MUTED)
		stat.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_right_body.add_child(stat)
	var b_undo := _btn("撤销上一步（Ctrl+Z）", "secondary", true)
	b_undo.disabled = _undo.is_empty()
	b_undo.pressed.connect(func() -> void: _undo_action())
	_right_body.add_child(b_undo)
	var b_reset := _btn("恢复自动拓扑与权重", "secondary", true)
	b_reset.tooltip_text = "显式放弃当前附件的手工拓扑/权重，按图片重新三角化并重算自动权重。锁定骨存在且新拓扑顶点数变化时会拒绝。"
	b_reset.pressed.connect(func() -> void:
		if att.is_empty():
			return
		_push_undo_snapshot()
		var result: Dictionary = doc.reset_attachment_auto(str(slot.id), str(att.id), true)
		if bool(result.get("ok", false)):
			_dirty = true
			_mark_dirty()
			canvas.queue_redraw()
			_rebuild_slots()
			_rebuild_right()
			_set_status("已显式重建「%s」的自动拓扑与权重；此操作可撤销。" % str(slot.name))
		else:
			_undo.pop_back()
			_set_status(str(result.get("error", "重建失败")), true)
		)
	_right_body.add_child(b_reset)
	var b_mode := _btn("切回摆姿模式", "secondary", true)
	b_mode.pressed.connect(func() -> void: _set_mode("pose"))
	_right_body.add_child(b_mode)
	_right_body.add_child(_hint("导出 Godot 时使用当前手工顶点、UV、三角形与已保存权重；GDScript 运行时共用同一套线性混合蒙皮。"))


func _build_weights_panel() -> void:
	var slot: Dictionary = canvas._current_slot()
	if slot.is_empty():
		_right_body.add_child(_hint("先选择一个槽位。"))
		return
	var att := doc.current_attachment(slot)
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", _sb(Color("#182538"), Color("#2f4868"), 9, 1, 10, 8))
	_right_body.add_child(card)
	var cv := VBoxContainer.new()
	cv.add_theme_constant_override("separation", 5)
	card.add_child(cv)
	cv.add_child(_label(str(slot.name), 15, Color("#eaf4ff"), true))
	var mesh: Dictionary = att.get("mesh", {})
	var nv := (mesh.get("verts", PackedVector2Array()) as PackedVector2Array).size()
	var nt := (mesh.get("tris", []) as Array).size()
	cv.add_child(_hint(I18N.display("当前附件：%s · %d 顶点 / %d 三角形" % [str(att.get("name", "—")), nv, nt])))
	var eff_mode := doc._effective_mode(att, str(slot.get("role", "unknown")), slot)
	var src_txt := {"auto": "自动权重", "manual": "手绘权重", "mixed": "手绘 + 锁定骨"}
	var mode_txt: String = {"soft": "软网格", "chain": "均匀软链", "rigid": "刚性整层"}.get(eff_mode, str(eff_mode))
	cv.add_child(_label(I18N.display("模式：%s　权重来源：%s" % [I18N.display(mode_txt), I18N.display(str(src_txt.get(str(att.get("weight_source", "auto")), "自动权重")))]), 11, C_TEAL))
	var band: Dictionary = att.get("band_info", {})
	if eff_mode == "chain":
		var chain_info: Dictionary = att.get("band_info", {})
		var chain_names: Array = chain_info.get("chain_bone_names", [])
		if str(chain_info.get("policy", "")) == "uniform_chain" and chain_names.size() >= 2:
			var chain_lbl := _label(I18N.display("均匀软链模板：%s · 每骨段内归一渐变 · 最多 2 骨影响 · 过渡顶点 %d · 链长 %d px" % [
				" → ".join(chain_names), int(chain_info.get("mixed_vertices", 0)), int(round(float(chain_info.get("chain_length_px", 0.0))))]), 11, C_TEAL)
			chain_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			chain_lbl.tooltip_text = "顶点投影到最近骨段，并以该骨自身长度归一 u∈[0,1]。每根骨在段中点 100% 主导，两端半段与相邻骨线性过渡，权重和恒为 1。它属于显式模板，可与软网格/自动关节带并存选择。"
			cv.add_child(chain_lbl)
		else:
			var chain_warn := _label(I18N.display("软链告警：至少需要两根有效骨骼；当前退回主骨/不成链。请在下方调整骨链。"), 11, C_GOLD)
			chain_warn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			cv.add_child(chain_warn)
	if eff_mode == "soft" and RigDocument.BAND_SOFT_ROLES.has(str(slot.get("role", ""))) and str(att.get("weight_source", "auto")) == "auto":
		if str(band.get("policy", "")) == "band_parent":
			var band_lbl := _label(I18N.display("自动关节带：%s（自身）＋ %s（父骨） · 重叠 %d px · 混合 %d 顶点 · 边界渐隐 %d px" % [
				str(band.get("self_bone_name", "")), str(band.get("parent_bone_name", "")),
				int(band.get("overlap_pixels", 0)), int(band.get("mixed_vertices", 0)), int(round(float(band.get("edge_taper_px", 0.0))))]), 11, C_TEAL)
			band_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			band_lbl.tooltip_text = "带外 100% 跟随自身骨；仅真实透明重叠的关节带内混入父骨，单顶点最多 2 个影响骨，父权重封顶 55%。父权重在真实重叠边界自动平滑渐隐，避免相邻顶点权重突变导致折叠。"
			cv.add_child(band_lbl)
		else:
			var warn_lbl := _label(I18N.display("关节带告警：缺少父槽位/父骨，当前整片只跟随自身骨。请检查层级、顺序或重新自动绑定。"), 11, C_GOLD)
			warn_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			cv.add_child(warn_lbl)
	if eff_mode in ["soft", "chain"]:
		var gl: Label = cv.get_child(1) as Label
		if gl != null:
			gl.text += " " + I18N.display("· %02d 锁定" % (att.get("weight_locks", []) as Array).size())
	if nv == 0:
		_right_body.add_child(_hint("这个槽位没有可弯曲网格（可能是刚性分类）。设为躯干/披风/大腿/小腿等软分类，或点「重新自动绑定」后即可绘制权重。"))
	_right_body.add_child(_hint("网格沿图片轮廓三角化；权重决定每个顶点跟随哪根骨。0=不跟随，1=完全跟随，多骨权重自动归一。"))
	if eff_mode == "chain":
		_build_soft_chain_editor(slot)
	_right_body.add_child(_label("影响骨骼", 12, C_MUTED))
	var bone_opt := OptionButton.new()
	_style_option(bone_opt, 13)
	var cur_idx := 0
	for i in doc.bones.size():
		var bb: Dictionary = doc.bones[i]
		bone_opt.add_item(str(bb.name) + ("（主骨）" if str(bb.id) == str(att.get("bone_id", "")) else ""), i)
		if str(bb.id) == canvas.weight_bone_id:
			cur_idx = i
	bone_opt.select(cur_idx)
	if canvas.weight_bone_id == "" and not doc.bones.is_empty():
		canvas.weight_bone_id = str(doc.bones[cur_idx].id)
	bone_opt.item_selected.connect(func(idx: int) -> void:
		canvas.weight_bone_id = str(doc.bones[idx].id)
		_rebuild_right()
		canvas.queue_redraw())
	_right_body.add_child(bone_opt)
	var lock_chk := CheckBox.new()
	lock_chk.text = "锁定这根影响骨的权重（整理/平滑时保护，不自动生成）"
	_style_check(lock_chk, 12)
	lock_chk.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lock_chk.button_pressed = canvas.weight_bone_id in (att.get("weight_locks", []) as Array)
	lock_chk.tooltip_text = "锁定骨通道后，“重算本槽”会保留这些顶点的该骨权重；解锁后可正常覆盖。"
	lock_chk.toggled.connect(func(on: bool) -> void:
		if _suppress_signals or att.is_empty():
			return
		_push_undo_snapshot()
		doc.set_weight_lock(str(slot.id), str(att.id), str(canvas.weight_bone_id), on)
		_dirty = true
		_mark_dirty()
		_set_status("权重锁定已%s：%s" % ["开启" if on else "解除", _bone_display_name(str(canvas.weight_bone_id))]))
	_right_body.add_child(lock_chk)
	for def in [["笔刷半径", 8.0, 320.0, 1.0, canvas.brush_radius, "px"], ["笔刷力度", 0.05, 1.0, 0.01, canvas.brush_strength, ""], ["边缘硬度", 0.0, 0.95, 0.01, canvas.brush_hardness, ""]]:
		var head := HBoxContainer.new()
		_right_body.add_child(head)
		head.add_child(_label(str(def[0]), 12, C_MUTED))
		var spc := Control.new()
		spc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		head.add_child(spc)
		var val_l := _label(("%.0f px" % float(def[4])) if def[0] == "笔刷半径" else ("%d%%" % int(round(float(def[4]) * 100.0))), 12, C_BLUE, true)
		head.add_child(val_l)
		var sl := HSlider.new()
		sl.min_value = float(def[1])
		sl.max_value = float(def[2])
		sl.step = float(def[3])
		sl.value = float(def[4])
		sl.value_changed.connect(func(v: float) -> void:
			match str(def[0]):
				"笔刷半径": canvas.brush_radius = v
				"笔刷力度": canvas.brush_strength = v
				_ : canvas.brush_hardness = v
			val_l.text = ("%.0f px" % v) if def[0] == "笔刷半径" else ("%d%%" % int(round(v * 100.0)))
			canvas.queue_redraw())
		_right_body.add_child(sl)
	_right_body.add_child(_hint("左键涂抹增加权重，右键擦除；笔刷会随画布缩放。切换影响骨后可以为同一顶点绘制多骨混合。"))
	_right_body.add_child(HSeparator.new())
	# v2.1：自动权重作用半径/硬度/羽化，只重算当前附着点；手绘权重不受影响。
	_right_body.add_child(_section("自动权重范围 · 局部重算", ""))
	var falloff: Dictionary = slot.get("falloff", RigDocument.DEFAULT_SLOT_FALLOFF)
	var fo_grid := GridContainer.new()
	fo_grid.columns = 2 if I18N.is_en() else 4
	fo_grid.add_theme_constant_override("h_separation", 6)
	fo_grid.add_theme_constant_override("v_separation", 4)
	_right_body.add_child(fo_grid)
	for def in [["影响半径", "radius", 4.0, 320.0, 1.0, float(falloff.get("radius", 14.0)), " px"], ["过渡硬度", "hardness", 0.0, 1.0, 0.05, float(falloff.get("hardness", 0.35)), ""], ["边缘羽化", "feather", 0.0, 64.0, 1.0, float(falloff.get("feather", 0.0)), " px"]]:
		fo_grid.add_child(_label(str(def[0]), 12, C_MUTED))
		var fosp := SpinBox.new()
		fosp.min_value = float(def[2])
		fosp.max_value = float(def[3])
		fosp.step = float(def[4])
		fosp.value = float(def[5])
		_style_spin(fosp, 92)
		fosp.value_changed.connect(_on_slot_falloff_spin_changed.bind(str(slot.id), str(def[1])))
		fo_grid.add_child(fosp)
	_right_body.add_child(_hint("只在权重来源为“自动”时，调整范围会立即重算本槽软网格。手绘/混合权重会被保护；需要重来请用下方“恢复自动权重”。"))
	_right_body.add_child(HSeparator.new())
	var b_smooth := _btn("平滑权重", "accent", true)
	b_smooth.pressed.connect(func() -> void:
		if att.is_empty():
			return
		_push_undo_snapshot()
		doc.smooth_attachment_weights(str(slot.id), str(att.id), 2)
		_dirty = true
		_mark_dirty()
		canvas.queue_redraw()
		_set_status("已对当前附件权重做 2 次保形平滑。"))
	_right_body.add_child(b_smooth)
	var b_rebind := _btn("恢复自动权重（保留锁定骨）", "secondary", true)
	b_rebind.pressed.connect(func() -> void:
		if att.is_empty():
			return
		_push_undo_snapshot()
		var result: Dictionary = doc.reset_attachment_auto(str(slot.id), str(att.id), true)
		if bool(result.get("ok", false)):
			_undo.pop_back()
			_dirty = true
			_mark_dirty()
			canvas.queue_redraw()
			_rebuild_slots()
			_rebuild_right()
			var kept: Array = result.get("preserved", [])
			_set_status("已只对「%s」重算自动网格与权重%s。" % [str(slot.name), ("，保留 %d 组锁定骨权重" % kept.size()) if not kept.is_empty() else ""])
		else:
			_undo.pop_back()
			_set_status(str(result.get("error", "重算失败")), true)
		)
	_right_body.add_child(b_rebind)
	var b_mode := _btn("切回摆姿模式", "secondary", true)
	b_mode.pressed.connect(func() -> void:
		right_tab = "bones"
		canvas.align_drag_enabled = false
		canvas.mode = "pose"
		_style_mode_buttons()
		_rebuild_right()
		canvas.queue_redraw())
	_right_body.add_child(b_mode)
	_right_body.add_child(HSeparator.new())
	_right_body.add_child(_hint("提示：刚性附件整层跟随主骨；自动软网格在肩、胯、披风等关节处做权重过渡。图像会自动按变换进行三角形变形，因此能随骨骼弯曲，而不是硬切块。"))


func _bone_display_name(bone_id: String) -> String:
	var b := doc.find_bone(bone_id) if doc != null else {}
	return str(b.get("name", bone_id)) if not b.is_empty() else "—"


## v2.3.4 通用均匀软链模板：面板中的链编辑（顺序固定为近端 → 远端）。
func _build_soft_chain_editor(slot: Dictionary) -> void:
	_right_body.add_child(_section("通用软链模板 · 均匀权重", "v2.3.4"))
	_right_body.add_child(_hint("任意槽位可自选 2–8 根骨骼（近端 → 远端）。自动推荐只作初值；可逐项替换、↑↓ 调整顺序、追加或移除。每根骨在自己的骨段内中点主导、两端半段与相邻骨线性过渡，权重和恒为 1。"))
	var sid := str(slot.get("id", ""))
	var ids: Array = doc.resolved_soft_chain(sid)
	if ids.size() < 2:
		_right_body.add_child(_hint("当前没有有效骨链。请重新选择“均匀软链”模式，或点下方“采用推荐链”。"))
	for i in ids.size():
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 3)
		_right_body.add_child(row)
		var num := _label("%d" % (i + 1), 11, C_MUTED)
		num.custom_minimum_size = Vector2(16, 0)
		row.add_child(num)
		var opt := OptionButton.new()
		_style_option(opt, 12)
		opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		opt.clip_text = true
		opt.tooltip_text = "第 %d 段：越靠前越接近链的起点（近端），越靠后越接近末端。" % (i + 1)
		var cur_idx := 0
		for bi in doc.bones.size():
			var bb: Dictionary = doc.bones[bi]
			opt.add_item(str(bb.name), bi)
			if str(bb.id) == str(ids[i]):
				cur_idx = bi
		opt.select(cur_idx)
		opt.item_selected.connect(_on_chain_bone_picked.bind(sid, i))
		row.add_child(opt)
		var b_up := _btn("↑", "secondary", true)
		b_up.custom_minimum_size = Vector2(28, 26)
		b_up.tooltip_text = "向近端前移"
		b_up.disabled = i == 0
		b_up.pressed.connect(_move_soft_chain_bone.bind(sid, i, -1))
		row.add_child(b_up)
		var b_down := _btn("↓", "secondary", true)
		b_down.custom_minimum_size = Vector2(28, 26)
		b_down.tooltip_text = "向远端后移"
		b_down.disabled = i >= ids.size() - 1
		b_down.pressed.connect(_move_soft_chain_bone.bind(sid, i, 1))
		row.add_child(b_down)
		var b_del := _btn("×", "danger", true)
		b_del.custom_minimum_size = Vector2(28, 26)
		b_del.tooltip_text = "从链中移除这根骨（至少保留两根）"
		b_del.disabled = ids.size() <= 2
		b_del.pressed.connect(_remove_soft_chain_bone.bind(sid, i))
		row.add_child(b_del)
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 6)
	_right_body.add_child(actions)
	var b_add := _btn("＋ 追加骨骼", "secondary", true)
	b_add.tooltip_text = "把一根尚未在链中的骨骼追加到远端（最多 8 根）"
	b_add.disabled = ids.size() >= 8 or ids.size() >= doc.bones.size()
	b_add.pressed.connect(_add_soft_chain_bone.bind(sid))
	actions.add_child(b_add)
	var b_suggest := _btn("采用推荐链", "accent", true)
	b_suggest.tooltip_text = "按槽位分类选择“父部位骨 → 本部位骨”；披风为披风骨 → 披风下骨；自定义槽位使用指定骨及父骨。"
	b_suggest.pressed.connect(_recommend_soft_chain.bind(sid))
	actions.add_child(b_suggest)
	_right_body.add_child(HSeparator.new())


func _soft_chain_names(ids: Array) -> String:
	var names: Array = []
	for bid in ids:
		names.append(_bone_display_name(str(bid)))
	return " → ".join(names)


func _apply_soft_chain_edit(sid: String, ids: Array, reason: String) -> void:
	if doc == null:
		return
	_push_undo_snapshot()
	if doc.set_slot_soft_chain(sid, ids):
		_dirty = true
		_mark_dirty()
		var now: Array = doc.resolved_soft_chain(sid)
		if not now.has(canvas.weight_bone_id):
			canvas.weight_bone_id = str(now[0])
		canvas.rebuild_cache()
		canvas.queue_redraw()
		_rebuild_slots()
		_rebuild_right()
		_set_status("均匀软链已%s：%s（%d 骨等分；均匀网格与权重已重算）。" % [reason, _soft_chain_names(now), now.size()])
	else:
		_undo.pop_back()
		_set_status("软链未修改：需要 2–8 根互不重复且存在的骨骼。", true)
		_rebuild_right()


func _on_chain_bone_picked(index: int, sid: String, pos: int) -> void:
	if _suppress_signals or doc == null:
		return
	var ids: Array = doc.resolved_soft_chain(sid)
	if pos < 0 or pos >= ids.size() or index < 0 or index >= doc.bones.size():
		return
	ids[pos] = str(doc.bones[index].id)
	_apply_soft_chain_edit(sid, ids, "替换骨骼")


func _move_soft_chain_bone(sid: String, pos: int, delta: int) -> void:
	if doc == null:
		return
	var ids: Array = doc.resolved_soft_chain(sid)
	var other := pos + delta
	if pos < 0 or pos >= ids.size() or other < 0 or other >= ids.size():
		return
	var tmp = ids[pos]
	ids[pos] = ids[other]
	ids[other] = tmp
	_apply_soft_chain_edit(sid, ids, "调整顺序")


func _remove_soft_chain_bone(sid: String, pos: int) -> void:
	if doc == null:
		return
	var ids: Array = doc.resolved_soft_chain(sid)
	if ids.size() <= 2 or pos < 0 or pos >= ids.size():
		_set_status("均匀软链至少保留两根骨骼。", true)
		return
	ids.remove_at(pos)
	_apply_soft_chain_edit(sid, ids, "移除骨骼")


func _add_soft_chain_bone(sid: String) -> void:
	if doc == null:
		return
	var ids: Array = doc.resolved_soft_chain(sid)
	if ids.size() >= 8:
		_set_status("均匀软链最多支持 8 根骨骼。", true)
		return
	for b in doc.bones:
		if not ids.has(str(b.id)):
			ids.append(str(b.id))
			_apply_soft_chain_edit(sid, ids, "追加骨骼")
			return
	_set_status("所有骨骼都已经在链中。", true)


func _recommend_soft_chain(sid: String) -> void:
	if doc == null:
		return
	var ids: Array = doc.suggest_soft_chain(sid)
	if ids.size() < 2:
		_set_status("无法推荐软链：骨骼数量不足。", true)
		return
	_apply_soft_chain_edit(sid, ids, "采用推荐链")


func _on_slot_falloff_spin_changed(value: float, slot_id: String, key: String) -> void:
	if _suppress_signals or doc == null:
		return
	var s := doc.find_slot(slot_id)
	if s.is_empty():
		return
	var f: Dictionary = s.get("falloff", RigDocument.DEFAULT_SLOT_FALLOFF)
	if key == "radius":
		f["radius"] = value
	elif key == "hardness":
		f["hardness"] = value
	else:
		f["feather"] = value
	doc.set_slot_falloff(slot_id, float(f.get("radius", 14.0)), float(f.get("hardness", 0.35)), float(f.get("feather", 0.0)))
	_dirty = true
	_mark_dirty()
	canvas.rebuild_cache()
	canvas.queue_redraw()
	_set_status("已更新「%s」的自动权重范围（局部重算；手绘权重受保护）。" % str(s.get("name", "")))


# ---------------------------------------------------------------------------
# v2.3.2 手工对位（选中槽位的无损仿射）：平移 / 旋转 / 非等比缩放 / 切变
# ---------------------------------------------------------------------------

func _build_alignment_card() -> void:
	if canvas == null or doc == null:
		return
	var slot := doc.find_slot(str(canvas.selected_slot_id))
	if slot.is_empty():
		return
	var att := doc.current_attachment(slot)
	if att.is_empty() or (att.get("mesh", {}).get("verts", PackedVector2Array()) as PackedVector2Array).is_empty():
		return
	var al := doc.get_attachment_alignment(str(slot.id), str(att.id))
	var off: Array = al.get("offset", [0.0, 0.0])
	var sc: Array = al.get("scale", [1.0, 1.0])
	_right_body.add_child(_section("槽位对位 · 手工仿射", "v2.3.8"))
	_right_body.add_child(_hint("当前槽位：%s。以网格中心为轴，无损移动/旋转/缩放/切变；UV、三角拓扑、蒙皮权重与锁定均保留。" % str(slot.get("name", ""))))
	var g := GridContainer.new()
	g.columns = 2 if I18N.is_en() else 4
	g.add_theme_constant_override("h_separation", 6)
	g.add_theme_constant_override("v_separation", 4)
	_right_body.add_child(g)
	var defs: Array = [
		["平移 X px", "dx", float(off[0]), -1024.0, 1024.0, 1.0],
		["平移 Y px", "dy", float(off[1]), -1024.0, 1024.0, 1.0],
		["旋转 °", "rotation", float(al.get("rotation", 0.0)), -180.0, 180.0, 1.0],
		["切变 %", "shear", float(al.get("shear", 0.0)) * 100.0, -200.0, 200.0, 1.0],
		["缩放 X %", "sx", float(sc[0]) * 100.0, 20.0, 400.0, 1.0],
		["缩放 Y %", "sy", float(sc[1]) * 100.0, 20.0, 400.0, 1.0],
	]
	for d in defs:
		g.add_child(_label(str(d[0]), 12, C_MUTED))
		var sp := SpinBox.new()
		sp.min_value = float(d[3])
		sp.max_value = float(d[4])
		sp.step = float(d[5])
		sp.allow_lesser = str(d[1]) in ["dx", "dy", "rotation", "shear"]
		sp.allow_greater = str(d[1]) in ["dx", "dy", "rotation", "shear"]
		sp.value = float(d[2])
		_style_spin(sp, 96)
		sp.tooltip_text = "修改立即应用到当前附件；可撤销 / 重做。"
		sp.value_changed.connect(_on_slot_alignment_value_changed.bind(str(slot.id), str(att.id), str(d[1])))
		g.add_child(sp)
	_right_body.add_child(_hint("仅改当前附件的几何位置，不改素材原图，也不改骨架/关键帧。导出 Godot 后保持同一仿射结果；可随绑定的骨骼一起运动。"))
	var b_reset := _btn("复位当前附件对位", "secondary", true)
	b_reset.pressed.connect(func() -> void:
		_push_undo_snapshot()
		if not doc.reset_attachment_alignment(str(slot.id), str(att.id)):
			_undo.pop_back()
			return
		_dirty = true
		_mark_dirty()
		canvas.rebuild_cache()
		canvas.queue_redraw()
		_rebuild_right()
		_set_status("已复位「%s」的手工对位；网格拓扑与权重保留。" % str(slot.get("name", ""))))
	_right_body.add_child(b_reset)
	var b_auto := _btn("参考图自动对位（平移初值）", "secondary", true)
	b_auto.tooltip_text = "用完整参考图给当前附件的原图像素做颜色匹配，只在 ±48 px 内搜索平移；置信度低时会提示。结果重置旋转/缩放/切变为恒等，可撤销，再手工微调其余四项。"
	b_auto.disabled = doc.reference_info().is_empty()
	b_auto.pressed.connect(_auto_align_with_reference.bind(str(slot.id), str(att.id)))
	_right_body.add_child(b_auto)
	_right_body.add_child(_hint("自动对位只是平移初值：以完整参考图为对照做颜色匹配，尺寸不同或没有参考图时不可用；匹配度低时请以手工六项参数为准。"))
	var chk_drag := CheckBox.new()
	chk_drag.text = "画布左键拖放对位（仅平移 offset）"
	chk_drag.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	chk_drag.button_pressed = canvas.align_drag_enabled
	chk_drag.tooltip_text = "勾选后在画布空白或附件任意处按住左键拖动：移动当前附件的对位平移，0.5 px 吸附；旋转/缩放/切变与轴心保持。松手一步撤销，Esc 取消；空格+拖动仍平移画布，右键仍复位姿态。"
	chk_drag.toggled.connect(func(on: bool) -> void:
		canvas.align_drag_enabled = on
		if on:
			_set_status("画布拖放对位已开启：左键拖动当前附件「%s」；松手记一步撤销，Esc 取消，关闭复选框恢复骨骼摆姿。" % str(slot.get("name", "")))
		else:
			_set_status("画布拖放对位已关闭；左键拖动恢复为骨骼旋转/选择。"))
	_right_body.add_child(chk_drag)
	_right_body.add_child(_hint("拖放只改平移初值，轴心、旋转、缩放、切变以及 UV/权重/拓扑均保留；精确参数仍用上方六项，或点自动对位后拖放微调。置信度不足时可直接拖放并慢慢核对原型参考。"))
	_right_body.add_child(HSeparator.new())


func _on_slot_alignment_value_changed(value: float, slot_id: String, att_id: String, key: String) -> void:
	if _suppress_signals or doc == null:
		return
	var al := doc.get_attachment_alignment(slot_id, att_id)
	var off: Array = al.get("offset", [0.0, 0.0])
	var sc: Array = al.get("scale", [1.0, 1.0])
	var ov := Vector2(float(off[0]), float(off[1]))
	var sv := Vector2(float(sc[0]), float(sc[1]))
	match key:
		"dx": ov.x = value
		"dy": ov.y = value
		"rotation": al["rotation"] = value
		"shear": al["shear"] = clampf(value / 100.0, -3.0, 3.0)
		"sx": sv.x = value / 100.0
		"sy": sv.y = value / 100.0
	_push_undo_snapshot()
	if not doc.set_attachment_alignment(slot_id, att_id, ov, float(al.get("rotation", 0.0)), sv, float(al.get("shear", 0.0))):
		_undo.pop_back()
		_set_status("当前槽位没有可对位的网格。", true)
		return
	_dirty = true
	_mark_dirty()
	canvas.rebuild_cache()
	canvas.queue_redraw()
	var s := doc.find_slot(slot_id)
	_set_status("已调整「%s」对位：平移(%.1f, %.1f) px · 旋转 %.1f° · 缩放 %.0f%%/%.0f%% · 切变 %.0f%%。" % [
		str(s.get("name", "")), ov.x, ov.y, float(al.get("rotation", 0.0)), sv.x * 100.0, sv.y * 100.0, float(al.get("shear", 0.0)) * 100.0,
	])


func _auto_align_with_reference(slot_id: String, att_id: String) -> void:
	if _suppress_signals or doc == null:
		return
	var s := doc.find_slot(slot_id)
	if s.is_empty():
		return
	_set_status("正在以参考图匹配「%s」的平移初值…" % str(s.get("name", "")))
	var result := doc.suggest_reference_alignment(slot_id, att_id)
	if not bool(result.get("ok", false)):
		_set_status(str(result.get("error", "自动对位不可用。")) , true)
		return
	var score := float(result.get("score", 0.0))
	if score < 0.12:
		_set_status("「%s」的参考图匹配度过低（%.0f%%），已保留原对位；请用原型图对照手工调整。" % [str(s.get("name", "")), score * 100.0], true)
		return
	var off: Vector2 = result.get("offset", Vector2.ZERO)
	_push_undo_snapshot()
	if not doc.set_attachment_alignment(slot_id, att_id, off, 0.0, Vector2.ONE, 0.0):
		_undo.pop_back()
		_set_status("当前槽位没有可对位的网格。", true)
		return
	_dirty = true
	_mark_dirty()
	canvas.rebuild_cache()
	canvas.queue_redraw()
	_rebuild_right()
	var conf_raw := str(result.get("confidence", "low"))
	var conf := "低"
	if conf_raw == "high":
		conf = "高"
	elif conf_raw == "medium":
		conf = "中"
	_set_status("参考图自动对位：平移(%.0f, %.0f) px，颜色匹配 %.0f%% · %s置信（领先次优 %.1f%%）；已重置旋转/缩放/切变，请人工复核并微调。" % [
		off.x, off.y, score * 100.0, conf, float(result.get("margin", 0.0)) * 100.0,
	])


# ═════════════════════════ 撤销 / 重做 ═════════════════════════

func _push_undo_snapshot() -> void:
	if doc == null:
		return
	_undo.append(doc.clone())
	if _undo.size() > 40:
		_undo.pop_front()
	_redo.clear()


func _restore_snapshot(snap: RigDocument) -> void:
	var active: String = str(canvas.active_bone_id)
	# set_document() 会清空选中槽位；撤销/重做是一次数值回滚，不应把用户踢回第一个槽位。
	var active_slot: String = str(canvas.selected_slot_id)
	doc = snap
	doc.base_dir = project_path.get_base_dir() if project_path != "" else doc.base_dir
	canvas.preview_pose.clear()
	canvas.preview_offsets.clear()
	canvas.set_document(doc)
	if not doc.find_slot(active_slot).is_empty():
		canvas.selected_slot_id = active_slot
	elif not doc.slots.is_empty():
		canvas.selected_slot_id = str(doc.slots[0].id)
	canvas.active_bone_id = active if not doc.find_bone(active).is_empty() else ""
	canvas.selected_bones.clear()
	if canvas.active_bone_id != "":
		canvas.selected_bones.append(canvas.active_bone_id)
	canvas.rebuild_cache()
	_dirty = true
	_mark_dirty()
	_rebuild_slots()
	_rebuild_right()
	_refresh_animations()


func _undo_action() -> void:
	if _undo.is_empty():
		_set_status("没有可撤销的操作")
		return
	_redo.append(doc.clone())
	var snap: RigDocument = _undo.pop_back()
	_restore_snapshot(snap)
	_set_status("已撤销")


func _redo_action() -> void:
	if _redo.is_empty():
		_set_status("没有可重做的操作")
		return
	_undo.append(doc.clone())
	var snap: RigDocument = _redo.pop_back()
	_restore_snapshot(snap)
	_set_status("已重做")


# ═════════════════════════ 动画 ═════════════════════════

func _refresh_animations(preferred_id: String = "") -> void:
	if _anim_pick == null:
		return
	_anim_pick.clear()
	if doc == null:
		return
	for an in doc.animations:
		_anim_pick.add_item(str(an.name) + (" ↻" if bool(an.loop) else ""))
	var want := preferred_id if preferred_id != "" else _anim_id
	var idx := 0
	for i in doc.animations.size():
		if str(doc.animations[i].id) == want:
			idx = i
	_anim_id = str(doc.animations[idx].id) if not doc.animations.is_empty() else ""
	if not doc.animations.is_empty():
		_anim_pick.select(idx)
		_anim_time = clampf(_anim_time, 0.0, float(doc.animations[idx].duration))
	else:
		_anim_time = 0.0
	_sync_timeline()


func _sync_timeline() -> void:
	if timeline == null or doc == null:
		return
	timeline.set_context(doc, _anim_id, _anim_time)
	var anim: Dictionary = doc.find_animation(_anim_id)
	if not anim.is_empty():
		_time_slider.max_value = float(anim.duration)
		_time_slider.set_value_no_signal(_anim_time)
		_lbl_time.text = "%.2fs" % _anim_time
	_timeline_toggle.text = (I18N.t("▾ 时间轴与动作") if timeline_open else I18N.t("▸ 时间轴与动作（已折叠）"))
	if not _timeline_body.visible:
		return
	if doc.animations.is_empty():
		_timeline_toggle.text = "▸ 时间轴与动作（暂无动作）"


func _on_anim_picked(idx: int) -> void:
	if doc == null or idx < 0 or idx >= doc.animations.size():
		return
	_anim_id = str(doc.animations[idx].id)
	_anim_time = 0.0
	_anim_playing = false
	canvas.reset_preview_physics()
	_sync_timeline()
	_apply_anim_at(_anim_time)
	_rebuild_right()


func _on_new_anim() -> void:
	if doc == null:
		return
	_push_undo_snapshot()
	_anim_id = doc.add_animation("新动作 %d" % (doc.animations.size() + 1), 1.2, true)
	_anim_time = 0.0
	_dirty = true
	_mark_dirty()
	timeline_open = true
	_apply_timeline_visibility()
	_refresh_animations(_anim_id)
	canvas.reset_all_pose()
	_apply_anim_at(0.0)
	_rebuild_right()
	_set_status("已新建空白动作：摆好姿势后点「◆ 插入关键帧」。可多次插入不同时间点。")


func _show_presets() -> void:
	var pm := PopupMenu.new()
	pm.theme = _theme
	pm.add_item("举剑待机（环 · 1.2s）", 0)
	pm.add_item("蓄力挥剑（单次 · 1.0s）", 1)
	pm.add_item("披风飘动（环 · 1.6s）", 2)
	pm.id_pressed.connect(func(id: int) -> void:
		pm.queue_free()
		_apply_preset(id))
	add_child(pm)
	pm.popup(Rect2i(int(get_window().size.x * 0.35), 190, 280, 100))


func _clear_all_rotations() -> void:
	for k in canvas.preview_pose.keys():
		canvas.preview_pose[k] = 0.0
	canvas.preview_offsets.clear()
	canvas._pose_cache_dirty = true
	canvas.preview_changed.emit()


func _bone_by_key(keywords: Array) -> Array:
	var out: Array = []
	for b in doc.bones:
		for kw in keywords:
			if str(b.name).findn(str(kw)) >= 0:
				out.append(str(b.id))
				break
	return out


func _apply_preset(which: int) -> void:
	if doc == null or doc.bones.is_empty():
		return
	_push_undo_snapshot()
	var aid := ""
	var dur := 1.2
	var loop := true
	var nm := ""
	if which == 0:
		nm = "举剑待机"; dur = 1.2; loop = true
	elif which == 1:
		nm = "蓄力挥剑"; dur = 1.0; loop = false
	else:
		nm = "披风飘动"; dur = 1.6; loop = true
	aid = doc.add_animation(nm, dur, loop)
	# 通用节拍点：0、¼、½、¾、1；用平滑正弦/分段曲线做呼吸、待机和挥剑。
	var idle_bones := _bone_by_key(["脊椎", "头", "披风", "左前臂", "左大臂", "腰", "胯"])
	for bid in idle_bones:
		var bn := str(doc.find_bone(bid).name)
		var amp := 1.5
		if bn.findn("披风") >= 0:
			amp = 4.0 if bn.findn("下") < 0 else 7.0
		elif bn.findn("左前臂") >= 0:
			amp = 3.0
		elif bn.findn("头") >= 0:
			amp = -1.2
		elif bn.findn("脊椎") >= 0:
			amp = 1.6
		for ti in 5:
			var ph := TAU * float(ti) / 4.0
			var val := sin(ph) * amp
			if bn.findn("披风") >= 0:
				val = sin(ph - 0.6) * amp
			doc.set_key(aid, bid, "rotation", dur * float(ti) / 4.0, snappedf(val, 0.01), "bezier")
	if which == 1:
		var arm_ids := _bone_by_key(["左大臂", "左前臂", "右大臂", "右前臂", "脊椎", "头"])
		for bid in arm_ids:
			var bn := str(doc.find_bone(bid).name)
			var keys := []
			if bn.findn("左大臂") >= 0:
				keys = [[0.0, 0.0], [0.38, -38.0], [0.62, 52.0], [1.0, 12.0]]
			elif bn.findn("左前臂") >= 0:
				keys = [[0.0, 0.0], [0.38, -24.0], [0.62, 20.0], [1.0, 6.0]]
			elif bn.findn("右大臂") >= 0:
				keys = [[0.0, 0.0], [0.38, 18.0], [0.62, -24.0], [1.0, -6.0]]
			elif bn.findn("右前臂") >= 0:
				keys = [[0.0, 0.0], [0.38, 10.0], [0.62, -14.0], [1.0, 0.0]]
			elif bn.findn("脊椎") >= 0:
				keys = [[0.0, 0.0], [0.38, -7.0], [0.62, 9.0], [1.0, 2.0]]
			else:
				keys = [[0.0, 0.0], [0.38, 4.0], [0.62, -5.0], [1.0, 0.0]]
			for kv in keys:
				doc.set_key(aid, bid, "rotation", float(kv[0]), float(kv[1]), "bezier")
		doc.add_event(aid, 0.62, "swing", "重击触发帧")
	elif which == 2:
		for bid in _bone_by_key(["披风"]):
			var bn := str(doc.find_bone(bid).name)
			var amp := 6.0 if bn.findn("下") < 0 else 11.0
			for ti in 5:
				var ph := TAU * float(ti) / 4.0
				doc.set_key(aid, bid, "rotation", dur * float(ti) / 4.0, snappedf(sin(ph - (0.4 if bn.findn("下") >= 0 else 0.0)) * amp, 0.01), "bezier")
	_anim_id = aid
	_anim_time = 0.0
	_anim_playing = false
	canvas.reset_preview_physics()
	_dirty = true
	_mark_dirty()
	timeline_open = true
	_apply_timeline_visibility()
	_refresh_animations(aid)
	_apply_anim_at(0.0)
	_rebuild_right()
	_set_status("已应用预设「%s」。可拖时间轴逐帧检查，或在画布改姿后点插入关键帧覆盖。" % nm)


func _apply_anim_at(t: float) -> void:
	if doc == null or _anim_id == "":
		return
	var anim: Dictionary = doc.find_animation(_anim_id)
	if anim.is_empty():
		return
	_anim_time = clampf(t, 0.0, float(anim.duration))
	_clear_all_rotations()
	var pose: Dictionary = doc.sample_animation(_anim_id, _anim_time)
	for bid in pose.keys():
		if not canvas.preview_pose.has(bid):
			continue
		canvas.preview_pose[bid] = float(pose[bid].get("rotation", 0.0))
		var pv = pose[bid].get("position", Vector2.ZERO)
		if pv is Vector2 and pv.length_squared() > 0.000001:
			canvas.preview_offsets[bid] = pv
	canvas._pose_cache_dirty = true
	canvas.preview_changed.emit()
	canvas.queue_redraw()
	_time_slider.set_value_no_signal(_anim_time)
	_lbl_time.text = "%.2fs" % _anim_time
	if timeline != null:
		timeline.current_time = _anim_time
		timeline.queue_redraw()


func _on_play_pause() -> void:
	if _anim_id == "":
		_set_status("先点「＋ 新动作」或「预设 ▾」创建动作。", true)
		return
	if _anim_time >= float(doc.find_animation(_anim_id).duration) - 0.0001:
		_anim_time = 0.0
	canvas.reset_preview_physics()
	_anim_playing = not _anim_playing
	if not _anim_playing:
		_apply_anim_at(_anim_time)
	_anim_last_usec = Time.get_ticks_usec()
	_btn_play.text = "⏸" if _anim_playing else "▶"


func _on_timeline_seeked(t: float) -> void:
	_anim_playing = false
	_btn_play.text = "▶"
	canvas.reset_preview_physics()
	_apply_anim_at(t)


func _on_time_slider_changed(v: float) -> void:
	if _suppress_signals:
		return
	_anim_playing = false
	_btn_play.text = "▶"
	canvas.reset_preview_physics()
	_apply_anim_at(v)


func _on_timeline_key_selected(track_id: String, key_index: int) -> void:
	_rebuild_right()
	# 跳到所选关键帧
	var anim: Dictionary = doc.find_animation(_anim_id)
	for tr in anim.get("tracks", []):
		if str(tr.id) == track_id and key_index >= 0 and key_index < tr.keys.size():
			_anim_playing = false
			_btn_play.text = "▶"
			canvas.reset_preview_physics()
			_apply_anim_at(float(tr.keys[key_index].time))
			break


func _on_insert_key() -> void:
	if doc == null or _anim_id == "":
		_set_status("请先创建动作（＋ 新动作 或 预设）。", true)
		return
	var anim: Dictionary = doc.find_animation(_anim_id)
	if anim.is_empty():
		return
	_anim_playing = false
	_btn_play.text = "▶"
	_push_undo_snapshot()
	var count := 0
	for bid in canvas.preview_pose.keys():
		var deg := float(canvas.preview_pose[bid])
		if absf(deg) > 0.0001:
			doc.set_key(_anim_id, str(bid), "rotation", _anim_time, snappedf(deg, 0.01), "bezier")
			count += 1
	for bid2 in canvas.preview_offsets.keys():
		var pv: Vector2 = canvas.preview_offsets[bid2]
		if pv.length_squared() > 0.000001:
			doc.set_key(_anim_id, str(bid2), "position", _anim_time, [pv.x, pv.y], "linear")
			count += 1
	_dirty = true
	_mark_dirty()
	_sync_timeline()
	_set_status("已在 %.2fs 写入 %d 条轨道关键帧。" % [_anim_time, count] if count > 0 else "所有骨骼都处于零姿态；先在画布旋转骨骼，再插入关键帧。")


func _on_add_event() -> void:
	if doc == null or _anim_id == "":
		_set_status("请先创建动作。", true)
		return
	_push_undo_snapshot()
	if doc.add_event(_anim_id, _anim_time, "event_%d" % (doc.find_animation(_anim_id).events.size() + 1), "自定义事件"):
		_dirty = true
		_mark_dirty()
		_sync_timeline()
		_rebuild_right()
		_set_status("已在 %.2fs 添加事件标记；可在右侧事件面板改名/删除。" % _anim_time)


# ═════════════════════════ DragonBones 动作导入（v2.4.0） ═════════════════════════

func _open_dragon_tab() -> void:
	if doc == null:
		_set_status("请先导入透明 PNG 图层或打开工程，再导入 DragonBones 动作。", true)
		return
	if canvas.mode != "pose":
		_set_mode("pose", true)
	right_tab = "dragon"
	_style_mode_buttons()
	_rebuild_right()


func _on_db_file_selected(path: String) -> void:
	_db_last_result = {}
	var res: Dictionary = DragonBones.parse_file(path)
	_db_path = path
	if not bool(res.get("ok", false)):
		_db_error = str(res.get("error", "解析失败。"))
		_db_source = {}
		_db_mapping = {}
		right_tab = "dragon"
		_style_mode_buttons()
		_rebuild_right()
		_set_status("DragonBones 解析失败：" + _db_error, true)
		return
	_db_error = ""
	_db_source = res
	_db_anim_index = 0
	_db_preset_name = ""
	_db_preset_path = ""
	_db_preset_dirty = false
	var arm: Dictionary = _db_armature()
	_db_mapping = DragonBones.default_mapping(doc, arm)
	right_tab = "dragon"
	_style_mode_buttons()
	_rebuild_right()
	_set_status("已读取 DragonBones %s：%s，%d 根源骨 / %d 个动作；已生成默认人形映射。" % [str(res.version), str(arm.name), (arm.bones as Array).size(), (arm.animations as Array).size()])


func _db_armature() -> Dictionary:
	if _db_source.is_empty():
		return {}
	var arms: Array = _db_source.get("armatures", [])
	if arms.is_empty():
		return {}
	return arms[0]


func _db_current_plan() -> Dictionary:
	var arm: Dictionary = _db_armature()
	if arm.is_empty():
		return {"ok": false, "error": "尚未载入 DragonBones 文件。"}
	return DragonBones.plan_animation(doc, arm, _db_anim_index, _db_mapping)


func _on_db_anim_picked(idx: int) -> void:
	_db_anim_index = idx
	_db_last_result = {}
	right_tab = "dragon"
	_rebuild_right()


func _on_db_mapping_item(idx: int, src_name: String, opt: OptionButton) -> void:
	var chosen_name := opt.get_item_text(idx)
	var previous_id := str(_db_mapping.get(src_name, ""))
	if idx <= 0:
		_db_mapping[src_name] = ""
	else:
		var bi := idx - 1
		if bi >= 0 and bi < doc.bones.size():
			_db_mapping[src_name] = str(doc.bones[bi].id)
	_db_last_result = {}
	if str(_db_mapping.get(src_name, "")) != previous_id:
		_db_preset_dirty = true
	right_tab = "dragon"
	_rebuild_right()
	_set_status("映射已更新：%s → %s。" % [src_name, "跳过" if str(_db_mapping.get(src_name, "")) == "" else chosen_name])


func _on_db_mapping_load_file(path: String) -> void:
	if doc == null or _db_source.is_empty():
		_set_status("请先选择 DragonBones 模板并准备当前角色工程，再载入人形映射。", true)
		return
	var preset: Dictionary = DragonBones.read_mapping_preset(path)
	if not bool(preset.get("ok", false)):
		_set_status("映射预设载入失败：" + str(preset.get("error", "未知错误")), true)
		return
	var arm: Dictionary = _db_armature()
	var resolved: Dictionary = DragonBones.mapping_from_preset(doc, arm, preset)
	if not bool(resolved.get("ok", false)):
		_set_status("映射预设无法套用：" + str(resolved.get("error", "未知错误")), true)
		return
	_db_mapping = resolved.mapping
	_db_last_result = {}
	_db_preset_name = str(preset.name)
	_db_preset_path = path
	var unresolved: Array = resolved.unresolved
	var ignored: Array = resolved.ignored
	# 有未匹配目标骨或模板外行时，当前映射已不同于原预设；提示可手改后另存为新预设。
	_db_preset_dirty = not unresolved.is_empty() or not ignored.is_empty()
	right_tab = "dragon"
	_rebuild_right()
	var msg := "已载入映射「%s」：套用 %d 项" % [_db_preset_name, int(resolved.applied)]
	if not unresolved.is_empty():
		msg += "；未找到目标骨 %d 项（%s）" % [unresolved.size(), "、".join(PackedStringArray(unresolved.slice(0, 2)))]
	if not ignored.is_empty():
		msg += "；模板外 %d 项已忽略" % ignored.size()
	_set_status(msg + "。", not unresolved.is_empty())


func _on_db_mapping_save_file(path: String) -> void:
	if doc == null or _db_source.is_empty():
		_set_status("没有可保存的人形映射：请先选择 DragonBones 模板。", true)
		return
	var p := DragonBones.ensure_json_path(path)
	var arm: Dictionary = _db_armature()
	var pname := p.get_file().get_basename()
	var preset: Dictionary = DragonBones.export_mapping_preset(doc, arm, _db_mapping, pname, _db_path)
	var written: Dictionary = DragonBones.write_mapping_preset(p, preset)
	if not bool(written.get("ok", false)):
		_set_status("映射预设保存失败：" + str(written.get("error", "未知错误")), true)
		return
	_db_preset_name = pname
	_db_preset_path = str(written.path)
	_db_preset_dirty = false
	_rebuild_right()
	_set_status("已保存人形映射预设「%s」：%d / %d 个模板核心骨有目标 → %s" % [pname, int(preset.mapped_count), int(preset.template_rows), str(written.path)])


func _build_dragon_panel() -> void:
	if _db_error != "":
		var er := _hint("无法读取这个文件：\n%s" % _db_error)
		er.add_theme_color_override("font_color", C_ROSE)
		_right_body.add_child(er)
	var choose_btn := _btn("选择 DragonBones *_ske.json…", "primary", true)
	choose_btn.pressed.connect(func() -> void: _dlg_db.popup_centered_ratio(0.66))
	_right_body.add_child(choose_btn)
	if _db_source.is_empty():
		_right_body.add_child(_hint("只读取 DragonBones 5.5 JSON 的骨骼树与动画轨道；不会加载或执行剑士/模板中的贴图、插槽或事件代码，也不会修改现有骨架 rest。"))
		_right_body.add_child(_hint("导入前请先导入并保存当前角色工程（推荐新的重叠切片）。映射后的旋转会作为可编辑关键帧写入一个新动作，不会覆盖已有动作。"))
		return
	var arm: Dictionary = _db_armature()
	_right_body.add_child(_hint("文件：%s" % _db_path.get_file()))
	var meta := _hint("DragonBones %s · 骨架 %s · %d 源骨 · %d 动作 · armature.fps=%s" % [str(_db_source.version), str(arm.name), (arm.bones as Array).size(), (arm.animations as Array).size(), str(arm.fps)])
	meta.add_theme_color_override("font_color", C_BLUE)
	_right_body.add_child(meta)
	if (arm.animations as Array).is_empty():
		_right_body.add_child(_hint("此骨架没有可用动画轨道（只有绑定姿态），无法生成动作。"))
		return
	_right_body.add_child(HSeparator.new())
	_right_body.add_child(_section("1 源动画", "%d" % (arm.animations as Array).size()))
	var anims: Array = arm.animations
	var pick := OptionButton.new()
	_style_option(pick, 13)
	pick.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for a in anims:
		pick.add_item(str(a.name))
	_db_anim_index = clampi(_db_anim_index, 0, anims.size() - 1)
	pick.select(_db_anim_index)
	pick.item_selected.connect(_on_db_anim_picked)
	_right_body.add_child(pick)
	var cur_anim: Dictionary = anims[_db_anim_index]
	_right_body.add_child(_hint("时长 %.3fs（%d 帧 @ %.0f fps）· %s · 源关键帧为稀疏帧，按累计 duration 换算时间。" % [float(cur_anim.duration), int(cur_anim.duration_frames), float(cur_anim.fps), "循环" if bool(cur_anim.loop) else "单次播放"]))
	_right_body.add_child(HSeparator.new())
	_right_body.add_child(_section("2 默认人形映射", "可手动改"))
	_right_body.add_child(_hint("左列是模板源骨，右列映射到当前工坊骨。默认只映射躯干+四肢；手指/叶骨/翅膀等模板有而当前骨架没有的骨自动跳过。多源可映射同一目标叠加；旋转换算为相对 rest 的局部角度增量。"))
	var preset_row := HBoxContainer.new()
	preset_row.add_theme_constant_override("separation", 6)
	_right_body.add_child(preset_row)
	var load_map_btn := _btn("载入映射…", "secondary", true)
	load_map_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	load_map_btn.tooltip_text = "从 骨骼工坊_模板库\\人形映射\\ 载入目标骨名预设；按当前工程的骨名重新解析骨 ID。"
	load_map_btn.pressed.connect(func() -> void: _dlg_db_map_load.popup_centered_ratio(0.66))
	preset_row.add_child(load_map_btn)
	var save_map_btn := _btn("保存映射…", "secondary", true)
	save_map_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	save_map_btn.tooltip_text = "把当前源模板骨名 → 目标骨名保存为可复用 JSON 预设（不保存本工程的骨 ID）。"
	save_map_btn.pressed.connect(func() -> void: _dlg_db_map_save.popup_centered_ratio(0.66))
	preset_row.add_child(save_map_btn)
	if _db_preset_name != "":
		var preset_l := _hint("当前映射预设：%s%s" % [_db_preset_name, "（已手改，可另存）" if _db_preset_dirty else ""])
		preset_l.add_theme_color_override("font_color", C_TEAL if not _db_preset_dirty else C_GOLD)
		_right_body.add_child(preset_l)
	elif _db_preset_dirty:
		var draft_l := _hint("当前映射：未命名（已手改，可另存）")
		draft_l.add_theme_color_override("font_color", C_GOLD)
		_right_body.add_child(draft_l)
	var rows: Array = DragonBones.template_rows(arm)
	var map_box := VBoxContainer.new()
	map_box.add_theme_constant_override("separation", 4)
	_right_body.add_child(map_box)
	var mapped_count := 0
	for row in rows:
		var src_name := str(row.source)
		var mapped_id := str(_db_mapping.get(src_name, ""))
		if mapped_id != "":
			mapped_count += 1
		var mrow := HBoxContainer.new()
		mrow.add_theme_constant_override("separation", 6)
		var sl := _label("%s · %s" % [str(row.label), src_name], 11, C_TEXT)
		sl.custom_minimum_size.x = 128
		sl.clip_text = true
		sl.tooltip_text = "%s（%s）→ 请选择目标骨。%s" % [src_name, str(row.label), str(row.why)] if str(row.why) != "" else "%s（%s）→ 请选择目标骨。" % [src_name, str(row.label)]
		sl.mouse_filter = Control.MOUSE_FILTER_PASS
		mrow.add_child(sl)
		var opt := OptionButton.new()
		_style_option(opt, 11)
		opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		opt.add_item("（跳过）")
		var selected := 0
		for bi in doc.bones.size():
			opt.add_item(str(doc.bones[bi].name))
			if str(doc.bones[bi].id) == mapped_id:
				selected = bi + 1
		opt.select(selected)
		opt.item_selected.connect(_on_db_mapping_item.bind(src_name, opt))
		mrow.add_child(opt)
		map_box.add_child(mrow)
	var skipped: Dictionary = DragonBones.skipped_source_summary(arm)
	_right_body.add_child(_hint("已映射 %d / %d 个模板核心骨；自动跳过：手指 %d 根、叶骨 %d 根、翅膀 %d 根、其他 %d 根。root 无动画；cloak/weapon 不参与本次导入。" % [mapped_count, rows.size(), int(skipped.finger), int(skipped.leaf), int(skipped.wing), int(skipped.other)]))
	_right_body.add_child(HSeparator.new())
	_right_body.add_child(_section("3 生成可编辑动作", "新 Animation"))
	var plan: Dictionary = _db_current_plan()
	if not bool(plan.get("ok", false)):
		var pe := _hint("当前映射不可导入：%s" % str(plan.get("error", "没有有效轨道。")))
		pe.add_theme_color_override("font_color", C_ROSE)
		_right_body.add_child(pe)
	else:
		var st: Dictionary = plan.stats
		var detail := "预计：%d 条旋转轨 / %d 条根位移轨；共 %d 个关键帧。\n旋转换算：直接采用源 rotate 的 rest 增量（不叠加模板父骨角度）。" % [int(st.rotation_tracks), int(st.position_tracks), (plan.keys as Array).size()]
		var rm: Array = st.get("root_motion", [])
		if not rm.is_empty():
			var r0: Dictionary = rm[0]
			detail += "\n根位移：%s（源骨长 %.2f px）→ %s（工坊骨长 %.2f px），平移倍率 ×%.3f。" % [str(r0.source), float(r0.source_length), str(r0.target_name), float(r0.target_length), float(r0.scale)]
		if int(st.ignored_translate) > 0:
			detail += "\n非根骨的 %d 条 translate 轨已忽略（动作只写根骨位移，端点位置由旋转 FK 得出）。" % int(st.ignored_translate)
		var info_l := _hint(detail)
		info_l.add_theme_color_override("font_color", C_GOLD)
		_right_body.add_child(info_l)
		if not (plan.warnings as Array).is_empty():
			_right_body.add_child(_hint("提醒：" + "；".join(PackedStringArray(plan.warnings.slice(0, 3)))))
	var back_btn := _btn("恢复默认人形映射", "secondary", true)
	back_btn.pressed.connect(func() -> void:
		_db_mapping = DragonBones.default_mapping(doc, arm)
		_db_last_result = {}
		_db_preset_name = ""
		_db_preset_path = ""
		_db_preset_dirty = false
		_rebuild_right()
		_set_status("已恢复默认人形映射（%d 条有效）。" % DragonBones.default_mapping(doc, arm).values().filter(func(v: Variant) -> bool: return str(v) != "").size()))
	_right_body.add_child(back_btn)
	var go_btn := _btn("导入为可编辑新动作", "primary", true)
	go_btn.disabled = not bool(plan.get("ok", false))
	go_btn.pressed.connect(_on_db_import_pressed)
	_right_body.add_child(go_btn)
	if bool(_db_last_result.get("ok", false)):
		var ok_l := _hint("上次导入：%s · %d 个关键帧 · %d 轨。已切到「动作与事件」，可播放/拖动时间轴修关键帧。" % [str(_db_last_result.name), int(_db_last_result.written_keys), int(_db_last_result.tracks)])
		ok_l.add_theme_color_override("font_color", C_TEAL)
		_right_body.add_child(ok_l)
	_right_body.add_child(_hint("导入后可拖时间轴看肩/肘/膝是否穿帮，在「动作与事件」微调旋转、曲线和根位移；武器/披风不写入 DragonBones 轨道，仍跟当前工程的手持骨刚性与现有人工软链/物理。"))
	_right_body.add_child(_hint("说明：DragonBones 源文件里的插槽、贴图、事件与部件显示状态均不导入；非根骨位移也不写入。源 rest 与当前骨架 rest 不同是穿帮的常见原因，可先调现骨架绑定或逐帧微调。"))


func _on_db_import_pressed() -> void:
	if doc == null or _db_source.is_empty():
		return
	var arm: Dictionary = _db_armature()
	var plan: Dictionary = DragonBones.plan_animation(doc, arm, _db_anim_index, _db_mapping)
	if not bool(plan.get("ok", false)):
		_set_status("无法导入：" + str(plan.get("error", "没有有效轨道。")), true)
		return
	_push_undo_snapshot()
	var res: Dictionary = DragonBones.apply_plan(doc, plan)
	if not bool(res.get("ok", false)):
		if not _undo.is_empty():
			_undo.pop_back()
		_set_status("无法写入动作：" + str(res.get("error", "未知错误")), true)
		return
	var aid := str(res.anim_id)
	_dirty = true
	_mark_dirty()
	_anim_playing = false
	_btn_play.text = "▶"
	timeline_open = true
	_apply_timeline_visibility()
	canvas.reset_preview_physics()
	_refresh_animations(aid)
	_apply_anim_at(0.0)
	right_tab = "anim"
	_style_mode_buttons()
	_rebuild_right()
	var st: Dictionary = plan.stats
	_db_last_result = {
		"ok": true, "name": str(res.name), "written_keys": int(res.written_keys),
		"tracks": int(plan.get("tracks", 0)) if plan.has("tracks") else int(st.rotation_tracks) + int(st.position_tracks),
		"anim_id": aid,
	}
	_set_status("已从 DragonBones「%s」导入动作「%s」：%d 个可编辑关键帧 / %d 轨（%d 旋转 + %d 根位移）。已切到动作面板可预览和微调。" % [str(arm.name), str(res.name), int(res.written_keys), int(_db_last_result.tracks), int(st.rotation_tracks), int(st.position_tracks)])


func _build_anim_panel() -> void:
	var anim: Dictionary = doc.find_animation(_anim_id)
	if anim.is_empty():
		_right_body.add_child(_hint("还没有动作。在时间轴工具条点「预设 ▾」可一键体验待机/挥剑/披风，或「＋ 新动作」从零制作。"))
		return
	_right_body.add_child(_hint("动画轨道的角度是相对 rest 姿态的局部旋转。导出运行时 play_animation(name) 采样曲线，并触发动画事件。"))
	var name_row := HBoxContainer.new()
	_right_body.add_child(name_row)
	name_row.add_child(_label("动作名", 12, C_MUTED))
	var le := LineEdit.new()
	le.text = str(anim.name)
	le.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_style_edit(le, 13)
	le.text_changed.connect(func(v: String) -> void:
		anim.name = v
		_refresh_animations(_anim_id)
		_mark_dirty())
	name_row.add_child(le)
	var dur_row := HBoxContainer.new()
	_right_body.add_child(dur_row)
	dur_row.add_child(_label("时长(s)", 12, C_MUTED))
	var spd := SpinBox.new()
	spd.min_value = 0.05
	spd.max_value = 60.0
	spd.step = 0.05
	spd.value = float(anim.duration)
	_style_spin(spd, 86)
	spd.value_changed.connect(func(v: float) -> void:
		anim.duration = v
		_dirty = true
		_mark_dirty()
		_sync_timeline())
	dur_row.add_child(spd)
	var loop_chk := CheckBox.new()
	loop_chk.text = "循环播放"
	_style_check(loop_chk, 13)
	loop_chk.button_pressed = bool(anim.loop)
	loop_chk.toggled.connect(func(on: bool) -> void:
		anim.loop = on
		_dirty = true
		_refresh_animations(_anim_id))
	dur_row.add_child(loop_chk)
	var b_del_anim := _btn("删除当前动作", "danger", true)
	b_del_anim.pressed.connect(_delete_current_anim)
	_right_body.add_child(b_del_anim)
	_right_body.add_child(HSeparator.new())
	# 选中关键帧编辑
	var found_tr := {}
	var found_ki := -1
	if timeline != null and timeline.selected_track_id != "":
		for tr in anim.tracks:
			if str(tr.id) == timeline.selected_track_id:
				found_tr = tr
				found_ki = timeline.selected_key_index
				break
	if found_tr.is_empty():
		_right_body.add_child(_hint("选中关键帧：在下方时间轴点击一个菱形关键帧，可在这里改时间与数值。旋转轨的贝塞尔曲线会自动平滑经过每个关键帧。"))
	else:
		var k: Dictionary = found_tr.keys[clampi(found_ki, 0, found_tr.keys.size() - 1)]
		var bn := str(doc.find_bone(str(found_tr.bone_id)).get("name", "?"))
		_right_body.add_child(_label("关键帧 · %s / %s" % [bn, str(found_tr.type)], 13, C_GOLD, true))
		var krow := HBoxContainer.new()
		_right_body.add_child(krow)
		krow.add_child(_label("时间", 12, C_MUTED))
		var spk := SpinBox.new()
		spk.max_value = float(anim.duration)
		spk.step = 0.01
		spk.value = float(k.time)
		_style_spin(spk, 86)
		spk.value_changed.connect(func(v: float) -> void:
			k.time = clampf(v, 0.0, float(anim.duration))
			found_tr.keys.sort_custom(func(x, y): return float(x.time) < float(y.time))
			_dirty = true
			_mark_dirty()
			_sync_timeline())
		krow.add_child(spk)
		krow.add_child(_label("数值", 12, C_MUTED))
		if str(found_tr.get("type", "rotation")) == "position" or typeof(k.value) == TYPE_ARRAY:
			var pv: Array = k.value if typeof(k.value) == TYPE_ARRAY else [0.0, 0.0]
			var spx := SpinBox.new()
			spx.step = 0.5
			spx.min_value = -4000.0
			spx.max_value = 4000.0
			spx.value = float(pv[0])
			spx.prefix = "X "
			_style_spin(spx, 78)
			spx.value_changed.connect(func(v: float) -> void:
				var cur: Array = k.value if typeof(k.value) == TYPE_ARRAY else [0.0, 0.0]
				k.value = [v, float(cur[1])]
				_dirty = true
				_mark_dirty()
				_sync_timeline())
			krow.add_child(spx)
			var spy := SpinBox.new()
			spy.step = 0.5
			spy.min_value = -4000.0
			spy.max_value = 4000.0
			spy.value = float(pv[1])
			spy.prefix = "Y "
			_style_spin(spy, 78)
			spy.value_changed.connect(func(v: float) -> void:
				var cur: Array = k.value if typeof(k.value) == TYPE_ARRAY else [0.0, 0.0]
				k.value = [float(cur[0]), v]
				_dirty = true
				_mark_dirty()
				_sync_timeline())
			krow.add_child(spy)
		else:
			var spv := SpinBox.new()
			spv.step = 0.5
			spv.value = float(k.value)
			_style_spin(spv, 78)
			spv.value_changed.connect(func(v: float) -> void:
				k.value = v
				_dirty = true
				_mark_dirty()
				_sync_timeline())
			krow.add_child(spv)
		var interp_row := HBoxContainer.new()
		_right_body.add_child(interp_row)
		interp_row.add_child(_label("插值", 12, C_MUTED))
		var iopt := OptionButton.new()
		_style_option(iopt, 12)
		for nm in ["bezier", "linear", "stepped"]:
			iopt.add_item(nm)
		iopt.select(["bezier", "linear", "stepped"].find(str(k.get("interp", "bezier"))))
		iopt.item_selected.connect(func(idx: int) -> void:
			k.interp = ["bezier", "linear", "stepped"][idx]
			_dirty = true
			_mark_dirty()
			_sync_timeline())
		interp_row.add_child(iopt)
		var delk := _btn("删除此关键帧", "danger", true)
		delk.pressed.connect(func() -> void:
			_push_undo_snapshot()
			doc.remove_key(_anim_id, str(found_tr.id), float(k.time))
			_dirty = true
			_mark_dirty()
			_sync_timeline()
			_rebuild_right()
			_apply_anim_at(_anim_time))
		interp_row.add_child(delk)
	_right_body.add_child(HSeparator.new())
	var ev_head := _section("动画事件", str(anim.events.size()))
	_right_body.add_child(ev_head)
	var ev_tip := _hint("导出运行时会发出 animation_event(name, data) 信号；可在命中帧生成伤害判定、震屏或音效。")
	_right_body.add_child(ev_tip)
	for ei in anim.events.size():
		var ev: Dictionary = anim.events[ei]
		var er := HBoxContainer.new()
		er.add_theme_constant_override("separation", 4)
		_right_body.add_child(er)
		var evl := LineEdit.new()
		evl.text = str(ev.get("name", ""))
		evl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_style_edit(evl, 12)
		evl.text_changed.connect(func(v: String) -> void:
			ev.name = v
			_dirty = true
			_mark_dirty()
			_sync_timeline())
		er.add_child(evl)
		er.add_child(_label("%.2fs" % float(ev.get("time", 0.0)), 11, Color("#f9a8d4")))
		var dve := _btn("✕", "danger", true)
		dve.pressed.connect(func() -> void:
			_push_undo_snapshot()
			anim.events.remove_at(ei)
			_dirty = true
			_mark_dirty()
			_sync_timeline()
			_rebuild_right())
		er.add_child(dve)
	_right_body.add_child(HSeparator.new())
	_right_body.add_child(_hint("导出后运行时：var rig = load(\"res://rig.tscn\").instantiate(); rig.play_animation(\"动作名\"); rig.animation_event.connect(func(n,d): print(n))。"))


func _delete_current_anim() -> void:
	if doc == null or _anim_id == "":
		return
	_push_undo_snapshot()
	for i in doc.animations.size():
		if str(doc.animations[i].id) == _anim_id:
			doc.animations.remove_at(i)
			break
	_anim_id = ""
	_anim_time = 0.0
	_anim_playing = false
	_dirty = true
	_mark_dirty()
	canvas.reset_all_pose()
	_refresh_animations()
	_rebuild_right()
	_set_status("已删除动作。")


func _process(delta: float) -> void:
	# 提示文本渐隐计时
	if _status_timer > 0.0:
		_status_timer -= delta
		if _status_timer <= 0.0:
			_toast.visible = false
	if _anim_playing and doc != null and _anim_id != "":
		var anim: Dictionary = doc.find_animation(_anim_id)
		if anim.is_empty():
			_anim_playing = false
			return
		var now := Time.get_ticks_usec()
		var dt: float = float(now - _anim_last_usec) / 1000000.0
		_anim_last_usec = now
		_anim_time += clampf(dt, 0.0, 0.1)
		var dur := float(anim.duration)
		if _anim_time >= dur:
			if bool(anim.loop):
				_anim_time = fmod(_anim_time, dur)
			else:
				_anim_time = dur
				_anim_playing = false
				_btn_play.text = "▶"
				canvas.reset_preview_physics()
		_apply_anim_at(_anim_time)
		if canvas != null and _anim_playing:
			canvas.step_preview_physics(clampf(dt, 0.0, 0.05))
		# 事件标记不在这里打日志；导出运行时负责 signal。
	if canvas != null and _lbl_zoom != null:
		_update_zoom_label()


# ═════════════════════════ 状态 / 快捷键 / 缩放 ═════════════════════════

func _set_status(msg: String, warn: bool = false) -> void:
	if _status_label == null:
		return
	_status_label.text = I18N.status(msg)
	_status_label.tooltip_text = _status_label.text
	_status_label.add_theme_color_override("font_color", Color("#fda4af") if warn else Color("#a9b8cc"))
	_status_dot.add_theme_color_override("font_color", C_ROSE if warn else C_TEAL)
	if _toast != null:
		_toast.visible = false


func _rebuild_all() -> void:
	_rebuild_slots()
	_refresh_animations(_anim_id)
	_rebuild_right()
	if canvas != null:
		canvas.queue_redraw()


func _unhandled_key_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed:
		return
	var k := event as InputEventKey
	if k.ctrl_pressed and k.keycode == KEY_Z and not k.shift_pressed:
		_undo_action()
		get_viewport().set_input_as_handled()
	elif k.ctrl_pressed and (k.keycode == KEY_Y or (k.keycode == KEY_Z and k.shift_pressed)):
		_redo_action()
		get_viewport().set_input_as_handled()
	elif k.ctrl_pressed and k.keycode == KEY_S:
		_save_project_dialog(k.shift_pressed)
		get_viewport().set_input_as_handled()
	elif k.keycode == KEY_SPACE and not k.echo and not k.ctrl_pressed:
		# 空格用于画布平移（按住）；不在此拦截。
		pass
	# 界面缩放快捷键
	if k.keycode == KEY_EQUAL or k.keycode == KEY_KP_ADD:
		if k.ctrl_pressed:
			_zoom_ui(0.05)
			get_viewport().set_input_as_handled()
	elif k.keycode == KEY_MINUS or k.keycode == KEY_KP_SUBTRACT:
		if k.ctrl_pressed:
			_zoom_ui(-0.05)
			get_viewport().set_input_as_handled()


func _input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.ctrl_pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_zoom_ui(0.05)
			get_viewport().set_input_as_handled()
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_zoom_ui(-0.05)
			get_viewport().set_input_as_handled()


func _zoom_ui(delta: float) -> void:
	set_ui_scale(clampf(ui_scale + delta, 0.8, 1.35))


func set_ui_scale(value: float) -> void:
	ui_scale = clampf(value, 0.8, 1.35)
	if is_inside_tree():
		get_window().content_scale_factor = ui_scale
		_fit_after_layout()
	_set_status("整体界面缩放：%d%%（Ctrl + / Ctrl -，或 Ctrl + 滚轮）" % int(round(ui_scale * 100.0)))


func set_font_scale(value: float) -> void:
	var new_scale := clampf(value, 0.8, 1.5)
	if absf(new_scale - font_scale) < 0.0001:
		return
	var ratio := new_scale / font_scale
	font_scale = new_scale
	if _theme != null:
		_theme.default_font_size = int(round(14.0 * font_scale))
	_rescale_existing_fonts(self, ratio)
	if _lbl_font_scale != null and is_instance_valid(_lbl_font_scale):
		_lbl_font_scale.text = "%d%%" % int(round(font_scale * 100.0))
	if _slot_list != null:
		_rebuild_slots()
	if _right_body != null:
		_rebuild_right()
	_update_header()
	_fit_after_layout()
	_set_status("界面字体缩放：%d%%" % int(round(font_scale * 100.0)))


func _rescale_existing_fonts(node: Node, ratio: float) -> void:
	if node is Control and (node as Control).has_theme_font_size_override("font_size"):
		var c := node as Control
		var cur := c.get_theme_font_size("font_size")
		c.add_theme_font_size_override("font_size", maxi(8, int(round(cur * ratio))))
	for child in node.get_children(true):
		_rescale_existing_fonts(child, ratio)


# ═════════════════════════ v2.3：状态机可视化编辑 ═════════════════════════
## 编辑器直接维护 doc.state_machines；导出由既有 RigExporter 原样写入，
## 播放/触发由既有 RigRuntime2D.set_state()/trigger() 完成。这里不引入脚本执行
## 或任意表达式，仅允许“状态→动画”和受控事件标签转移。

func _open_state_tab() -> void:
	if doc == null:
		_set_status("先导入图层或打开工程，再编辑状态机。", true)
		return
	if canvas.mode != "pose":
		_set_mode("pose", true)
	right_tab = "states"
	_style_mode_buttons()
	_rebuild_right()


func _state_names(sm: Dictionary) -> Array:
	var names: Array = []
	for st in sm.get("states", []):
		names.append(str(st.get("name", "")))
	return names


func _state_unique_name(sm: Dictionary, base_name: String) -> String:
	var wanted := base_name.strip_edges()
	if wanted == "":
		wanted = "新状态"
	var names := _state_names(sm)
	if not names.has(wanted):
		return wanted
	var n := 2
	while names.has("%s %d" % [wanted, n]):
		n += 1
	return "%s %d" % [wanted, n]


func _machine_commit(message: String) -> void:
	_dirty = true
	_mark_dirty()
	var keep_scroll := _right_scroll.scroll_vertical if _right_scroll != null else 0
	_rebuild_right()
	if _right_scroll != null:
		# 重建后保持编辑位置，连续修改多条转移时不会跳回顶部。
		_right_scroll.scroll_vertical = keep_scroll
	_set_status(message)


func _add_state_machine() -> void:
	if doc == null:
		return
	_push_undo_snapshot()
	var names: Array = []
	for an in doc.animations:
		var nm := str(an.get("name", "")).strip_edges()
		if nm != "" and not names.has(nm):
			names.append(nm)
	var states: Array = []
	if names.is_empty():
		states.append({"name": "待机", "animation": ""})
	else:
		for i in mini(2, names.size()):
			states.append({"name": str(names[i]), "animation": str(names[i])})
	var machine_name := "角色状态"
	var n := 2
	while true:
		var clash := false
		for old in doc.state_machines:
			if str(old.get("name", "")) == machine_name:
				clash = true
				break
		if not clash:
			break
		machine_name = "角色状态 %d" % n
		n += 1
	doc.state_machines.append({
		"id": doc._new_id("sm"), "name": machine_name,
		"initial": str(states[0].name), "states": states, "transitions": [],
	})
	_state_preview_key = ""
	_machine_commit("已新建「%s」：可直接选择动画、增加状态与触发转移。" % machine_name)


func _delete_state_machine(sm_idx: int) -> void:
	if doc == null or sm_idx < 0 or sm_idx >= doc.state_machines.size():
		return
	_push_undo_snapshot()
	var old_name := str(doc.state_machines[sm_idx].get("name", "状态机"))
	doc.state_machines.remove_at(sm_idx)
	_state_preview_key = ""
	_machine_commit("已删除状态机「%s」，可用撤销恢复。" % old_name)


func _rename_state_machine(sm_idx: int, raw_name: String) -> void:
	if doc == null or sm_idx < 0 or sm_idx >= doc.state_machines.size():
		return
	var sm: Dictionary = doc.state_machines[sm_idx]
	var wanted := raw_name.strip_edges()
	if wanted == "" or wanted == str(sm.get("name", "")):
		return
	_push_undo_snapshot()
	sm["name"] = wanted
	_machine_commit("状态机已重命名为「%s」。" % wanted)


func _add_state(sm_idx: int) -> void:
	if doc == null or sm_idx < 0 or sm_idx >= doc.state_machines.size():
		return
	var sm: Dictionary = doc.state_machines[sm_idx]
	_push_undo_snapshot()
	var nm := _state_unique_name(sm, "新状态")
	var used: Dictionary = {}
	for st in sm.get("states", []):
		used[str(st.get("animation", ""))] = true
	var first_unused := ""
	for an in doc.animations:
		var aname := str(an.get("name", ""))
		if not used.has(aname):
			first_unused = aname
			break
	if not sm.has("states") or typeof(sm.states) != TYPE_ARRAY:
		sm["states"] = []
	sm.states.append({"name": nm, "animation": first_unused})
	_machine_commit("已添加状态「%s」。" % nm)


func _delete_state(sm_idx: int, st_idx: int) -> void:
	if doc == null or sm_idx < 0 or sm_idx >= doc.state_machines.size():
		return
	var sm: Dictionary = doc.state_machines[sm_idx]
	if st_idx < 0 or st_idx >= sm.get("states", []).size():
		return
	if sm.states.size() <= 1:
		_set_status("状态机至少保留一个状态。", true)
		return
	_push_undo_snapshot()
	var old_name := str(sm.states[st_idx].name)
	sm.states.remove_at(st_idx)
	var kept := _state_names(sm)
	var trs: Array = []
	for tr in sm.get("transitions", []):
		if str(tr.get("from", "")) in ["*", old_name] and str(tr.get("from", "")) != "*":
			continue
		if str(tr.get("to", "")) == old_name:
			continue
		trs.append(tr)
	sm["transitions"] = trs
	if str(sm.get("initial", "")) == old_name or not kept.has(str(sm.get("initial", ""))):
		sm["initial"] = str(kept[0])
	_state_preview_key = ""
	_machine_commit("已删除状态「%s」及其相关转移。" % old_name)


func _rename_state(sm_idx: int, st_idx: int, raw_name: String) -> void:
	if doc == null or sm_idx < 0 or sm_idx >= doc.state_machines.size():
		return
	var sm: Dictionary = doc.state_machines[sm_idx]
	if st_idx < 0 or st_idx >= sm.get("states", []).size():
		return
	var old_name := str(sm.states[st_idx].get("name", ""))
	var wanted := raw_name.strip_edges()
	if wanted == "" or wanted == old_name:
		return
	_push_undo_snapshot()
	# 重名时自动加后缀，保证初始状态/转移引用唯一。
	var base_name := wanted
	var n := 2
	var names := _state_names(sm)
	while names.has(wanted) and wanted != old_name:
		wanted = "%s %d" % [base_name, n]
		n += 1
	sm.states[st_idx]["name"] = wanted
	if str(sm.get("initial", "")) == old_name:
		sm["initial"] = wanted
	for tr in sm.get("transitions", []):
		if str(tr.get("from", "")) == old_name:
			tr["from"] = wanted
		if str(tr.get("to", "")) == old_name:
			tr["to"] = wanted
	_state_preview_key = ""
	_machine_commit("状态「%s」已改名为「%s」。" % [old_name, wanted])


func _set_state_animation(sm_idx: int, st_idx: int, opt_idx: int) -> void:
	if doc == null or sm_idx < 0 or sm_idx >= doc.state_machines.size():
		return
	var sm: Dictionary = doc.state_machines[sm_idx]
	if st_idx < 0 or st_idx >= sm.get("states", []).size():
		return
	var wanted := ""
	if opt_idx > 0 and opt_idx - 1 < doc.animations.size():
		wanted = str(doc.animations[opt_idx - 1].get("name", ""))
	if str(sm.states[st_idx].get("animation", "")) == wanted:
		return
	_push_undo_snapshot()
	sm.states[st_idx]["animation"] = wanted
	_state_preview_key = ""
	_machine_commit("状态「%s」已绑定动作：%s。" % [str(sm.states[st_idx].name), wanted if wanted != "" else "无"])


func _set_state_initial(sm_idx: int, st_idx: int) -> void:
	if doc == null or sm_idx < 0 or sm_idx >= doc.state_machines.size():
		return
	var sm: Dictionary = doc.state_machines[sm_idx]
	if st_idx < 0 or st_idx >= sm.get("states", []).size():
		return
	var nm := str(sm.states[st_idx].name)
	if str(sm.get("initial", "")) == nm:
		return
	_push_undo_snapshot()
	sm["initial"] = nm
	_machine_commit("状态机初始状态设为「%s」。" % nm)


func _preview_state(sm_idx: int, st_idx: int) -> void:
	if doc == null or sm_idx < 0 or sm_idx >= doc.state_machines.size():
		return
	var sm: Dictionary = doc.state_machines[sm_idx]
	if st_idx < 0 or st_idx >= sm.get("states", []).size():
		return
	var st: Dictionary = sm.states[st_idx]
	var aid := str(st.get("animation", ""))
	if aid == "" or doc.find_animation(aid).is_empty():
		_set_status("该状态未绑定有效动作，运行时保持上一姿态/当前姿态。", true)
		return
	_state_preview_key = str(sm.get("id", "")) + ":" + str(st.get("name", ""))
	_refresh_animations(aid)
	_anim_playing = false
	_anim_time = 0.0
	if _btn_play != null:
		_btn_play.text = "▶"
	canvas.reset_preview_physics()
	_apply_anim_at(0.0)
	_rebuild_right()
	_set_status("预览状态「%s」→ 动作「%s」首帧；可点时间轴播放。" % [str(st.get("name", "")), aid])


func _add_transition(sm_idx: int) -> void:
	if doc == null or sm_idx < 0 or sm_idx >= doc.state_machines.size():
		return
	var sm: Dictionary = doc.state_machines[sm_idx]
	var names := _state_names(sm)
	if names.is_empty():
		return
	_push_undo_snapshot()
	var from_name := str(sm.get("initial", names[0]))
	if not names.has(from_name):
		from_name = str(names[0])
	# 默认连到“下一个状态”（最后一个回到第一个）；单状态允许自循环。
	var from_index := names.find(from_name)
	var to_name := str(names[(from_index + 1) % names.size()])
	if not sm.has("transitions") or typeof(sm.transitions) != TYPE_ARRAY:
		sm["transitions"] = []
	var trigger_name := "触发%d" % (sm.transitions.size() + 1)
	var used: Dictionary = {}
	for tr in sm.transitions:
		used[str(tr.get("trigger", ""))] = true
	var base_tr := trigger_name
	var tnum := 2
	while used.has(trigger_name):
		trigger_name = "%s %d" % [base_tr, tnum]
		tnum += 1
	sm.transitions.append({"from": from_name, "trigger": trigger_name, "to": to_name, "when": ""})
	_machine_commit("已添加转移：%s ─[%s]→ %s。" % [from_name, trigger_name, to_name])


func _delete_transition(sm_idx: int, tr_idx: int) -> void:
	if doc == null or sm_idx < 0 or sm_idx >= doc.state_machines.size():
		return
	var sm: Dictionary = doc.state_machines[sm_idx]
	if tr_idx < 0 or tr_idx >= sm.get("transitions", []).size():
		return
	_push_undo_snapshot()
	var tr: Dictionary = sm.transitions[tr_idx]
	sm.transitions.remove_at(tr_idx)
	_machine_commit("已删除转移 %s ─[%s]→ %s。" % [str(tr.get("from", "")), str(tr.get("trigger", "")), str(tr.get("to", ""))])


func _set_transition_from(sm_idx: int, tr_idx: int, opt_idx: int) -> void:
	if doc == null or sm_idx < 0 or sm_idx >= doc.state_machines.size():
		return
	var sm: Dictionary = doc.state_machines[sm_idx]
	if tr_idx < 0 or tr_idx >= sm.get("transitions", []).size():
		return
	var wanted := "*" if opt_idx == 0 else (str(sm.states[opt_idx - 1].name) if opt_idx - 1 < sm.states.size() else "*")
	if str(sm.transitions[tr_idx].get("from", "*")) == wanted:
		return
	_push_undo_snapshot()
	sm.transitions[tr_idx]["from"] = wanted
	_machine_commit("转移起点已改为：%s。" % ("任意状态 *" if wanted == "*" else wanted))


func _set_transition_to(sm_idx: int, tr_idx: int, opt_idx: int) -> void:
	if doc == null or sm_idx < 0 or sm_idx >= doc.state_machines.size():
		return
	var sm: Dictionary = doc.state_machines[sm_idx]
	if tr_idx < 0 or tr_idx >= sm.get("transitions", []).size() or sm.states.is_empty():
		return
	var wanted := str(sm.states[clampi(opt_idx, 0, sm.states.size() - 1)].name)
	if str(sm.transitions[tr_idx].get("to", "")) == wanted:
		return
	_push_undo_snapshot()
	sm.transitions[tr_idx]["to"] = wanted
	_machine_commit("转移目标已改为「%s」。" % wanted)


func _set_transition_text(sm_idx: int, tr_idx: int, field: String, raw_value: String) -> void:
	if doc == null or sm_idx < 0 or sm_idx >= doc.state_machines.size():
		return
	var sm: Dictionary = doc.state_machines[sm_idx]
	if tr_idx < 0 or tr_idx >= sm.get("transitions", []).size():
		return
	var wanted := raw_value.strip_edges()
	if wanted == "":
		_rebuild_right()
		return
	if str(sm.transitions[tr_idx].get(field, "")) == wanted:
		return
	_push_undo_snapshot()
	sm.transitions[tr_idx][field] = wanted
	_machine_commit("已更新转移%s为「%s」。" % ["事件名" if field == "trigger" else "条件键", wanted])


func _build_states_panel() -> void:
	_right_body.add_child(_hint("状态机 = 状态（每个可绑定一个动作）+ 事件转移。数据写入工程 .rig.json、随 Godot 导出；运行时调用 rig.trigger(\"事件名\")，目标状态自动切到绑定动作。不执行任意表达式。"))
	if doc.state_machines.is_empty():
		_right_body.add_child(_hint("还没有状态机。先准备动作（动画布局里的「预设 ▾」或时间轴新动作），再新建一个状态机会自动带入前两个动作。"))
	var add_sm := _btn("＋ 新建状态机", "slot", true)
	add_sm.pressed.connect(_add_state_machine)
	_right_body.add_child(add_sm)
	if doc.animations.is_empty():
		_right_body.add_child(_hint("当前没有可用动作：状态仍可先建，但不会驱动动画；到动画布局创建动作后可回来绑定。"))
	for si in doc.state_machines.size():
		var sm: Dictionary = doc.state_machines[si]
		if typeof(sm.get("states", [])) != TYPE_ARRAY:
			sm["states"] = []
		if typeof(sm.get("transitions", [])) != TYPE_ARRAY:
			sm["transitions"] = []
		var names := _state_names(sm)
		_right_body.add_child(HSeparator.new())
		var head := HBoxContainer.new()
		head.add_theme_constant_override("separation", 5)
		_right_body.add_child(head)
		head.add_child(_label("状态机 %d" % (si + 1), 12, C_TEAL, true))
		var mname := LineEdit.new()
		mname.text = str(sm.get("name", "角色状态"))
		mname.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		mname.tooltip_text = "状态机显示名称（仅用于编辑识别）"
		_style_edit(mname, 12)
		mname.text_submitted.connect(func(v: String) -> void: _rename_state_machine(si, v))
		mname.focus_exited.connect(func() -> void:
			if is_instance_valid(mname):
				_rename_state_machine(si, mname.text))
		head.add_child(mname)
		var del_sm := _btn("删除", "danger", true)
		del_sm.tooltip_text = "删除整台状态机；可 Ctrl+Z 撤销"
		del_sm.pressed.connect(func() -> void: _delete_state_machine(si))
		head.add_child(del_sm)
		# 状态总览带：用色块明确初始状态与转移触发词。
		var chain := "  →  ".join(PackedStringArray(names))
		var chain_l := _label(chain if chain != "" else "（尚无状态）", 12, C_TEXT, true)
		chain_l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_right_body.add_child(chain_l)
		_right_body.add_child(_hint("初始：%s · 状态 %d · 转移 %d" % [str(sm.get("initial", "")), sm.states.size(), sm.transitions.size()]))
		for sti in sm.states.size():
			var st: Dictionary = sm.states[sti]
			var s_name := str(st.get("name", "状态"))
			var is_initial := str(sm.get("initial", "")) == s_name
			var card := PanelContainer.new()
			card.add_theme_stylebox_override("panel", _sb(Color("#1a2d3e") if is_initial else Color("#182538"), C_TEAL if is_initial else Color("#2f4868"), 8, 1, 8, 6))
			_right_body.add_child(card)
			var cv := VBoxContainer.new()
			cv.add_theme_constant_override("separation", 4)
			card.add_child(cv)
			var row := HBoxContainer.new()
			row.add_theme_constant_override("separation", 5)
			cv.add_child(row)
			row.add_child(_label("● 初始" if is_initial else "○ 状态", 10, C_TEAL if is_initial else C_MUTED, true))
			var sn := LineEdit.new()
			sn.text = s_name
			sn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			sn.tooltip_text = "状态名；改名同步更新初始状态和转移引用"
			_style_edit(sn, 12)
			sn.text_submitted.connect(func(v: String) -> void: _rename_state(si, sti, v))
			sn.focus_exited.connect(func() -> void:
				if is_instance_valid(sn):
					_rename_state(si, sti, sn.text))
			row.add_child(sn)
			var del_st := _btn("✕", "danger", true)
			del_st.custom_minimum_size.x = 28
			del_st.tooltip_text = "删除此状态及引用它的转移"
			del_st.disabled = sm.states.size() <= 1
			del_st.pressed.connect(func() -> void: _delete_state(si, sti))
			row.add_child(del_st)
			var row2 := HBoxContainer.new()
			row2.add_theme_constant_override("separation", 5)
			cv.add_child(row2)
			row2.add_child(_label("动作", 11, C_MUTED))
			var aopt := OptionButton.new()
			_style_option(aopt, 11)
			aopt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			aopt.clip_text = true
			aopt.add_item("（无 · 保持姿态）")
			var bound := str(st.get("animation", ""))
			var bound_idx := 0
			var found := false
			for ai in doc.animations.size():
				var aname := str(doc.animations[ai].get("name", ""))
				aopt.add_item(aname, ai + 1)
				if aname == bound:
					bound_idx = ai + 1
					found = true
			if bound != "" and not found:
				aopt.add_item("⚠ 缺失：" + bound, doc.animations.size() + 1)
				bound_idx = doc.animations.size() + 1
			aopt.select(bound_idx)
			aopt.tooltip_text = "进入此状态时播放的动作（名称引用；找不到时运行时保持当前姿态）"
			aopt.item_selected.connect(func(idx: int) -> void: _set_state_animation(si, sti, idx))
			row2.add_child(aopt)
			var pv := _btn("预览", "secondary", true)
			pv.disabled = bound == "" or not found
			pv.tooltip_text = "在编辑器加载该动作首帧，供快速核对状态对应关系"
			pv.pressed.connect(func() -> void: _preview_state(si, sti))
			row2.add_child(pv)
			if not is_initial:
				var set_init := _btn("设为初始", "ghost", true)
				set_init.tooltip_text = "运行时首次进入状态机时激活此状态并播放它绑定的动作"
				set_init.pressed.connect(func() -> void: _set_state_initial(si, sti))
				cv.add_child(set_init)
		var add_st := _btn("＋ 添加状态", "slot", true)
		add_st.pressed.connect(func() -> void: _add_state(si))
		_right_body.add_child(add_st)
		_right_body.add_child(HSeparator.new())
		_right_body.add_child(_label("事件转移", 13, C_TEAL, true))
		_right_body.add_child(_hint("from 为「任意状态 *」时任何当前状态都可触发；条件键留空=总放行，否则宿主须先 rig.set_condition(条件键, true)。"))
		for ti in sm.transitions.size():
			var tr: Dictionary = sm.transitions[ti]
			var tcard := PanelContainer.new()
			tcard.add_theme_stylebox_override("panel", _sb(Color("#162335"), Color("#2a405c"), 7, 1, 7, 5))
			_right_body.add_child(tcard)
			var tv := VBoxContainer.new()
			tv.add_theme_constant_override("separation", 4)
			tcard.add_child(tv)
			var tr_from := HBoxContainer.new()
			tr_from.add_theme_constant_override("separation", 5)
			tv.add_child(tr_from)
			tr_from.add_child(_label("当", 11, C_MUTED))
			var fopt := OptionButton.new()
			_style_option(fopt, 11)
			fopt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			fopt.clip_text = true
			fopt.add_item("* 任意状态")
			var f_idx := 0
			for ri in names.size():
				fopt.add_item(str(names[ri]), ri + 1)
				if str(names[ri]) == str(tr.get("from", "*")):
					f_idx = ri + 1
			fopt.select(f_idx)
			fopt.item_selected.connect(func(idx: int) -> void: _set_transition_from(si, ti, idx))
			tr_from.add_child(fopt)
			var del_tr := _btn("✕", "danger", true)
			del_tr.custom_minimum_size.x = 28
			del_tr.tooltip_text = "删除这条转移"
			del_tr.pressed.connect(func() -> void: _delete_transition(si, ti))
			tr_from.add_child(del_tr)
			var tr_to := HBoxContainer.new()
			tr_to.add_theme_constant_override("separation", 5)
			tv.add_child(tr_to)
			tr_to.add_child(_label("到", 11, C_MUTED))
			var topt := OptionButton.new()
			_style_option(topt, 11)
			topt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			topt.clip_text = true
			var to_idx := 0
			for ri in names.size():
				topt.add_item(str(names[ri]), ri)
				if str(names[ri]) == str(tr.get("to", "")):
					to_idx = ri
			topt.select(to_idx)
			topt.disabled = names.is_empty()
			topt.item_selected.connect(func(idx: int) -> void: _set_transition_to(si, ti, idx))
			tr_to.add_child(topt)
			var tr_name := HBoxContainer.new()
			tr_name.add_theme_constant_override("separation", 5)
			tv.add_child(tr_name)
			tr_name.add_child(_label("事件", 11, C_MUTED))
			var trig := LineEdit.new()
			trig.text = str(tr.get("trigger", ""))
			trig.placeholder_text = "如 attack 或 swing"
			trig.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			trig.tooltip_text = "rig.trigger(事件名)；动画事件的 trigger 选项也可触发同名事件"
			_style_edit(trig, 11)
			trig.text_submitted.connect(func(v: String) -> void: _set_transition_text(si, ti, "trigger", v))
			trig.focus_exited.connect(func() -> void:
				if is_instance_valid(trig):
					_set_transition_text(si, ti, "trigger", trig.text))
			tr_name.add_child(trig)
			var tr_when := HBoxContainer.new()
			tr_when.add_theme_constant_override("separation", 5)
			tv.add_child(tr_when)
			tr_when.add_child(_label("条件", 11, C_MUTED))
			var cond := LineEdit.new()
			cond.text = str(tr.get("when", ""))
			cond.placeholder_text = "留空 = 直接放行"
			cond.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			cond.tooltip_text = "可选条件键；宿主用 rig.set_condition(键,true/false) 置位"
			_style_edit(cond, 11)
			cond.text_submitted.connect(func(v: String) -> void: _set_transition_text(si, ti, "when", v))
			cond.focus_exited.connect(func() -> void:
				if is_instance_valid(cond):
					_set_transition_text(si, ti, "when", cond.text))
			tr_when.add_child(cond)
		var add_tr := _btn("＋ 添加事件转移", "slot", true)
		add_tr.disabled = names.is_empty()
		add_tr.pressed.connect(func() -> void: _add_transition(si))
		_right_body.add_child(add_tr)
	_right_body.add_child(HSeparator.new())
	_right_body.add_child(_label("运行时用法（Godot）", 12, C_TEAL, true))
	_right_body.add_child(_hint("var rig = load(\"res://rig.tscn\").instantiate()\nadd_child(rig)\nrig.trigger(\"触发1\")   # 切换到目标状态并播放其绑定动作\nrig.set_condition(\"条件键\", true)\nprint(rig.get_state(\"sm_…\"))  # 查询当前状态"))


# ═════════════════════════ v2.3.1：外观套装（换肤） ═════════════════════════
## 一套皮肤 = 每个槽位当前选中的附件组合。素材通过左侧槽位的附件下拉 / ＋图 管理；
## 这里只记录、对比、应用和导出，不复制图片，也不修改骨骼、权重、动作。

func _open_skin_tab() -> void:
	if doc == null:
		_set_status("先导入图层或打开工程，再编辑外观套装。", true)
		return
	if canvas.mode != "pose":
		_set_mode("pose", true)
	right_tab = "skins"
	_style_mode_buttons()
	_rebuild_right()


func _current_slot_attachment_map() -> Dictionary:
	var out: Dictionary = {}
	if doc == null:
		return out
	for s in doc.slots:
		var att: Dictionary = doc.current_attachment(s)
		if not att.is_empty():
			out[str(s.id)] = str(att.get("id", ""))
	return out


func _record_current_skin() -> void:
	if doc == null:
		return
	var mapping := _current_slot_attachment_map()
	if mapping.is_empty():
		_set_status("没有可记录的槽位附件。先导入图层。", true)
		return
	for old in doc.skins:
		if typeof(old) == TYPE_DICTIONARY and old.get("slots", {}) == mapping:
			_machine_commit("当前各槽位附件与套装「%s」完全相同，未重复记录。" % str(old.get("name", "")))
			return
	_push_undo_snapshot()
	var sid: String = doc.create_skin_from_current()
	if sid == "":
		_set_status("记录外观套装失败。", true)
		return
	var nm := str(doc.find_skin(sid).get("name", sid))
	_machine_commit("已记录当前外观为套装「%s」：更换左侧附件后可再记录新套装，再回来一键切换。" % nm)


func _rename_skin(sk_idx: int, raw_name: String) -> void:
	if doc == null or sk_idx < 0 or sk_idx >= doc.skins.size():
		return
	var sk: Dictionary = doc.skins[sk_idx]
	var wanted := raw_name.strip_edges()
	if wanted == "" or wanted == str(sk.get("name", "")):
		return
	_push_undo_snapshot()
	doc.rename_skin(str(sk.get("id", "")), wanted)
	_machine_commit("外观套装已重命名为「%s」。" % str(sk.get("name", wanted)))


func _delete_skin(sk_idx: int) -> void:
	if doc == null or sk_idx < 0 or sk_idx >= doc.skins.size():
		return
	_push_undo_snapshot()
	var old_name := str(doc.skins[sk_idx].get("name", "套装"))
	doc.remove_skin(str(doc.skins[sk_idx].get("id", "")))
	_machine_commit("已删除外观套装「%s」，各槽位当前附件保持不变，可用撤销恢复。" % old_name)


func _skin_change_names(sk: Dictionary) -> Array:
	var changed: Array = []
	if doc == null:
		return changed
	var mapping: Dictionary = sk.get("slots", {})
	for sid in mapping.keys():
		var s := doc.find_slot(str(sid))
		var target := doc.find_attachment(str(sid), str(mapping[sid]))
		if s.is_empty() or target.is_empty():
			continue
		var cur := doc.current_attachment(s)
		if str(cur.get("id", "")) != str(target.get("id", "")):
			changed.append("%s→%s" % [str(s.get("name", "槽位")), str(target.get("name", "附件"))])
	return changed


func _apply_skin_editor(sk_idx: int) -> void:
	if doc == null or sk_idx < 0 or sk_idx >= doc.skins.size():
		return
	var sk: Dictionary = doc.skins[sk_idx]
	var nm := str(sk.get("name", "套装"))
	var changes := _skin_change_names(sk)
	if changes.is_empty():
		_machine_commit("当前各槽位已处于套装「%s」的外观，无需切换。" % nm)
		return
	_push_undo_snapshot()
	var changed: int = doc.apply_skin_to_document(str(sk.get("id", "")))
	if changed <= 0:
		_set_status("套装「%s」没有可应用的槽位附件（可能已被删除）。" % nm, true)
		return
	_rebuild_slots()
	canvas.queue_redraw()
	_machine_commit("已应用外观套装「%s」：切换 %d 个槽位附件（%s）；可撤销。" % [nm, changed, "、".join(PackedStringArray(changes))])


func _build_skins_panel() -> void:
	_right_body.add_child(_hint("外观套装 = 把每个槽位当前选中的附件组合记成一套“皮肤”。先在左侧槽位用 ＋图 添加替换图、在下拉框切换，再回这里记录；应用套装会整套切换并进入撤销栈，不改骨骼、权重或动作。"))
	var add := _btn("＋ 记录当前外观为新套装", "slot", true)
	add.tooltip_text = "记录所有槽位当前选中的附件；之后切换左侧附件可继续记录另一套"
	add.pressed.connect(_record_current_skin)
	_right_body.add_child(add)
	if doc.skins.is_empty():
		_right_body.add_child(_hint("还没有外观套装。例：先在左侧把披风换成第二张附件，点上方按钮记录为「赤焰」；再把披风换回原图记录为「原版」，即可一键切换。"))
		return
	for i in doc.skins.size():
		var sk: Dictionary = doc.skins[i]
		if typeof(sk) != TYPE_DICTIONARY:
			continue
		var mapping: Variant = sk.get("slots", {})
		if typeof(mapping) != TYPE_DICTIONARY:
			mapping = {}
		var changes := _skin_change_names(sk)
		var using_now: bool = changes.is_empty() and not mapping.is_empty()
		_right_body.add_child(HSeparator.new())
		var card := PanelContainer.new()
		var tint := Color("#1a3038") if using_now else Color("#182538")
		var border := C_TEAL if using_now else Color("#2f4868")
		card.add_theme_stylebox_override("panel", _sb(tint, border, 8, 1, 8, 6))
		_right_body.add_child(card)
		var cv := VBoxContainer.new()
		cv.add_theme_constant_override("separation", 5)
		card.add_child(cv)
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 5)
		cv.add_child(row)
		row.add_child(_label("● 使用中" if using_now else "○ 套装", 10, C_TEAL if using_now else C_MUTED, true))
		var name_edit := LineEdit.new()
		name_edit.text = str(sk.get("name", "套装"))
		name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_edit.tooltip_text = "外观套装名称（同时是运行时 set_skin 的名称）"
		_style_edit(name_edit, 12)
		name_edit.text_submitted.connect(func(v: String) -> void: _rename_skin(i, v))
		name_edit.focus_exited.connect(func() -> void:
			if is_instance_valid(name_edit):
				_rename_skin(i, name_edit.text))
		row.add_child(name_edit)
		var del := _btn("删除", "danger", true)
		del.pressed.connect(func() -> void: _delete_skin(i))
		row.add_child(del)
		cv.add_child(_hint(I18N.display("记录 %d 个槽位" % mapping.size()) + ("" if mapping.size() > 1 else I18N.display("（槽位已变化）"))))
		if changes.is_empty():
			cv.add_child(_hint("当前编辑器的附件选择与这套记录一致。" if mapping.size() > 1 else ""))
		else:
			var desc := _label(I18N.display("切换时将更换：") + "、".join(PackedStringArray(changes)), 11, C_GOLD)
			desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			cv.add_child(desc)
		var apply_btn := _btn("应用并预览", "slot", true)
		apply_btn.disabled = changes.is_empty()
		apply_btn.tooltip_text = "把编辑器各槽位切换到这套附件，画布立即显示；可 Ctrl+Z 撤销"
		apply_btn.pressed.connect(func() -> void: _apply_skin_editor(i))
		cv.add_child(apply_btn)
	_right_body.add_child(HSeparator.new())
	_right_body.add_child(_label("导出运行时用法（Godot）", 12, C_TEAL, true))
	_right_body.add_child(_hint("var rig = load(\"res://rig.tscn\").instantiate()\nadd_child(rig)\nprint(rig.get_skin_names())  # [\"原版\", \"赤焰\"]\nrig.set_skin(\"赤焰\")            # 整套切换，保留当前姿势/动作\nprint(rig.get_skin())           # 赤焰\nrig.set_skin(\"原版\")"))
