class_name RigTimelineV2
extends Control
## v2 多轨时间轴：时间标尺、曲线/关键帧、事件标记、可拖动播放头。

const I18N = preload("res://scripts/i18n.gd")

signal time_seeked(t: float)
signal key_selected(track_id: String, key_index: int)
signal track_selected(track_id: String)

const LEFT := 150.0
const RULER := 28.0
const ROW := 26.0
const PAD_R := 22.0
const C_BG := Color("#131925")
const C_ROW_A := Color("#18202d")
const C_ROW_B := Color("#1b2433")
const C_GRID := Color("#283447")
const C_TEXT := Color("#cbd5e1")
const C_MUTED := Color("#7c8ba1")
const C_PLAY := Color("#ffbf5a")

var doc: RigDocument = null
var anim_id: String = ""
var current_time: float = 0.0
var selected_track_id: String = ""
var selected_key_index: int = -1
var _scrubbing: bool = false
var _font: Font = null


func _ready() -> void:
	custom_minimum_size = Vector2(480, 230)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_ALL
	clip_contents = true


func set_context(d: RigDocument, aid: String, t: float) -> void:
	doc = d
	anim_id = aid
	current_time = t
	selected_track_id = ""
	selected_key_index = -1
	_refresh_size()
	queue_redraw()


func _refresh_size() -> void:
	var n := 0
	if doc != null:
		var anim := doc.find_animation(anim_id)
		n = anim.get("tracks", []).size()
	custom_minimum_size = Vector2(480, 34.0 + maxf(1.0, float(n)) * ROW + 12.0)
	queue_redraw()


func _anim() -> Dictionary:
	return doc.find_animation(anim_id) if doc != null else {}


func _x_of(t: float, dur: float) -> float:
	return LEFT + clampf(t / maxf(dur, 0.001), 0.0, 1.0) * maxf(size.x - LEFT - PAD_R, 10.0)


func _t_of(x: float, dur: float) -> float:
	return clampf((x - LEFT) / maxf(size.x - LEFT - PAD_R, 10.0), 0.0, 1.0) * dur


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), C_BG)
	_font = get_theme_default_font()
	var anim := _anim()
	if anim.is_empty():
		draw_string(_font, Vector2(LEFT + 16, 42), I18N.t("还没有动作。点击「＋ 新动作」或「模板」选择预设动作，再在画布摆姿并插入关键帧。"), HORIZONTAL_ALIGNMENT_LEFT, -1, 14, C_MUTED)
		return
	var dur := float(anim.get("duration", 1.0))
	# 标尺背景
	draw_rect(Rect2(LEFT, 0, size.x - LEFT, RULER), Color("#101622"))
	draw_line(Vector2(LEFT, RULER), Vector2(size.x - PAD_R, RULER), C_GRID, 1.0)
	# 刻度：根据时长自适应密度
	var step := 0.1 if dur <= 1.2 else (0.2 if dur <= 2.6 else 0.5)
	var nsteps := int(ceil(dur / step))
	for i in nsteps + 1:
		var t: float = minf(dur, i * step)
		var x := _x_of(t, dur)
		draw_line(Vector2(x, RULER - 6), Vector2(x, size.y - 8), C_GRID, 1.0)
		var label := ("%.2f" % t) if step < 0.2 else ("%.1f" % t)
		draw_string(_font, Vector2(x + 4, 18), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_MUTED)
	draw_string(_font, Vector2(14, 19), I18N.t("时间轴 · %.2fs") % dur, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color("#93c5fd"))
	var tracks: Array = anim.get("tracks", [])
	if tracks.is_empty():
		draw_string(_font, Vector2(LEFT + 16, RULER + 26), I18N.t("当前动作还没有轨道：在画布旋转骨骼后点「◆ 插入关键帧」"), HORIZONTAL_ALIGNMENT_LEFT, -1, 14, C_MUTED)
	else:
		for ti in tracks.size():
			var tr: Dictionary = tracks[ti]
			var y := RULER + 4.0 + ti * ROW
			var sel := str(tr.get("id", "")) == selected_track_id
			draw_rect(Rect2(0, y, size.x, ROW - 2.0), Color("#24344a") if sel else (C_ROW_A if ti % 2 == 0 else C_ROW_B))
			if sel:
				draw_rect(Rect2(0, y, 3, ROW - 2.0), C_PLAY)
			var bn := str(tr.get("bone_id", ""))
			var bone := doc.find_bone(bn)
			var typ := str(tr.get("type", "rotation"))
			var type_cn: String = I18N.t(str({"rotation": "旋转", "position": "位移", "scale": "缩放", "shear": "斜切"}.get(typ, typ)))
			draw_string(_font, Vector2(12, y + 17), "%s · %s" % [str(bone.get("name", bn)), type_cn], HORIZONTAL_ALIGNMENT_LEFT, 134, 13, C_TEXT if sel else Color("#a9b8cc"))
			draw_line(Vector2(LEFT, y + ROW - 2.0), Vector2(size.x - PAD_R, y + ROW - 2.0), Color("#202b3b"), 1.0)
			# 曲线（旋转轨道的数值曲线；其它轨道为线性连线）
			var keys: Array = tr.get("keys", [])
			if not keys.is_empty():
				var col := _track_color(typ)
				var pts := PackedVector2Array()
				if typ == "rotation" or typ == "shear":
					var samples := 56
					for s in samples + 1:
						var tt := dur * float(s) / samples
						var v = RigDocument.sample_keys(keys, tt)
						if v == null:
							continue
						var vmin := float(keys[0].value)
						var vmax := float(keys[0].value)
						for k in keys:
							vmin = minf(vmin, float(k.value))
							vmax = maxf(vmax, float(k.value))
						var span := maxf(vmax - vmin, 4.0)
						var yy := y + ROW - 6.0 - clampf((float(v) - vmin) / span, 0.0, 1.0) * (ROW - 13.0)
						pts.append(Vector2(_x_of(tt, dur), yy))
					if pts.size() >= 2:
						draw_polyline(pts, Color(col.r, col.g, col.b, 0.8), 1.7, true)
				for ki in keys.size():
					var k: Dictionary = keys[ki]
					var kp := Vector2(_x_of(float(k.time), dur), y + ROW * 0.5 - 1.0)
					var kr := 5.0 if ki == selected_key_index and sel else 4.0
					var diamond := PackedVector2Array([kp + Vector2(0, -kr), kp + Vector2(kr, 0), kp + Vector2(0, kr), kp + Vector2(-kr, 0)])
					draw_colored_polygon(diamond, C_PLAY if ki == selected_key_index and sel else col)
					if str(k.get("interp", "bezier")) == "stepped":
						draw_rect(Rect2(kp + Vector2(-4, kr + 1), Vector2(8, 2)), C_MUTED)
	# 事件标记
	var evs: Array = anim.get("events", [])
	for ev in evs:
		var ex := _x_of(float(ev.get("time", 0.0)), dur)
		draw_colored_polygon(PackedVector2Array([Vector2(ex, RULER - 13), Vector2(ex + 5, RULER - 5), Vector2(ex - 5, RULER - 5)]), Color("#f472b6"))
	# 播放头
	var px := _x_of(current_time, dur)
	draw_line(Vector2(px, 12), Vector2(px, size.y - 4), C_PLAY, 1.8)
	draw_colored_polygon(PackedVector2Array([Vector2(px - 6, 8), Vector2(px + 6, 8), Vector2(px + 6, 18), Vector2(px, 24), Vector2(px - 6, 18)]), C_PLAY)


func _track_color(typ: String) -> Color:
	match typ:
		"position": return Color("#38bdf8")
		"scale": return Color("#4ade80")
		"shear": return Color("#c084fc")
		_: return Color("#ffbf5a")


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				var anim := _anim()
				if anim.is_empty():
					return
				var dur := float(anim.get("duration", 1.0))
				var tracks: Array = anim.get("tracks", [])
				# 先检测关键帧命中
				if mb.position.y > RULER and mb.position.x >= LEFT:
					var ti := int((mb.position.y - RULER - 4.0) / ROW)
					if ti >= 0 and ti < tracks.size():
						var tr: Dictionary = tracks[ti]
						selected_track_id = str(tr.get("id", ""))
						track_selected.emit(selected_track_id)
						var keys: Array = tr.get("keys", [])
						var best := -1
						var best_d := 10.0
						for ki in keys.size():
							var kx := _x_of(float(keys[ki].time), dur)
							var dd := absf(kx - mb.position.x)
							if dd < best_d:
								best_d = dd
								best = ki
						selected_key_index = best
						if best >= 0:
							key_selected.emit(selected_track_id, best)
				_scrubbing = true
				current_time = _t_of(mb.position.x, dur)
				time_seeked.emit(current_time)
				grab_focus()
				queue_redraw()
				accept_event()
			else:
				_scrubbing = false
				accept_event()
	elif event is InputEventMouseMotion and _scrubbing:
		var anim2 := _anim()
		if anim2.is_empty():
			return
		current_time = _t_of((event as InputEventMouseMotion).position.x, float(anim2.get("duration", 1.0)))
		time_seeked.emit(current_time)
		queue_redraw()
		accept_event()
