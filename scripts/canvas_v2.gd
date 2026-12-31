class_name RigCanvasV2
extends Control
## v2 画布：多槽位分层合成 + 参考图 + 骨架/权重/预览。姿态预览只存在本画布，不写回绑定。

const I18N = preload("res://scripts/i18n.gd")

signal bone_selected(bone_id: String)
signal selection_changed(ids: Array)
signal bone_changed()
signal bone_drag_started()
signal weights_changed()
signal weights_stroke_started()
signal topology_edit_started()
signal topology_edit_cancelled()
signal topology_changed()
signal topology_committed()
signal align_drag_started()
signal align_drag_changed()
signal align_drag_finished()
signal align_drag_cancelled()
signal preview_changed()
signal status(text: String)

const C_BG := Color("#151922")
const C_SKEL := Color("#7dd3fc")
const C_ACTIVE := Color("#ffbf5a")
const C_SEL := Color("#ffe29a")

var doc: RigDocument = null
var textures: Dictionary = {}
var selected_slot_id: String = ""
var mode: String = "pose"
var active_bone_id: String = ""
var selected_bones: Array[String] = []
var weight_bone_id: String = ""
var brush_radius: float = 64.0
var brush_strength: float = 0.55
var brush_hardness: float = 0.45
var brush_eraser: bool = false
var show_bones: bool = true
var show_names: bool = true
var show_reference: bool = true
var show_mesh: bool = true
var lock_reference: bool = true
var reference_rect: Rect2 = Rect2()
var zoom: float = 1.0
var pan: Vector2 = Vector2.ZERO
var preview_pose: Dictionary = {}
var preview_offsets: Dictionary = {}
# 编辑器动画预览用的弹簧物理状态（弧度 / rad·s⁻¹ / 世界坐标）。
var _spring_offset: Dictionary = {}
var _spring_velocity: Dictionary = {}
var _spring_prev_pos: Dictionary = {}
var _spring_prev_vel: Dictionary = {}
var _spring_contacts: Dictionary = {} # bone id -> 本轮固定预览子步是否触地

var _r: Dictionary = {}
var _order: Array[String] = []
var _drag_mode: String = ""
var _press_mouse: Vector2 = Vector2.ZERO
var _press_world: Vector2 = Vector2.ZERO
var _press_pan: Vector2 = Vector2.ZERO
var _rot_start_deg: float = 0.0
var _rot_start_angle: float = 0.0
var _rot_origin: Vector2 = Vector2.ZERO
var _band_rect: Rect2 = Rect2()
var _mouse_world: Vector2 = Vector2.ZERO
var _mouse_inside: bool = false
var _tex_cache: Dictionary = {}
var _pose_cache_dirty: bool = true
var _pose_global: Dictionary = {}
var _space_down: bool = false
var _topo_vertex_index: int = -1
var _topo_hover_vertex: int = -1
var _topo_hover_edge: Vector2i = Vector2i(-1, -1)
## v2.3.8：在摆姿布局下直接左键拖动当前附件的对位平移（轴心/旋转/缩放/切变不变）。
var align_drag_enabled: bool = false
var _align_slot_id: String = ""
var _align_att_id: String = ""
var _align_base_alignment: Dictionary = {}
var _align_moved: bool = false


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_ALL
	clip_contents = true
	resized.connect(queue_redraw)
	mouse_exited.connect(func() -> void:
		_mouse_inside = false
		queue_redraw())


func set_document(value: RigDocument) -> void:
	doc = value
	selected_slot_id = ""
	selected_bones.clear()
	active_bone_id = ""
	weight_bone_id = ""
	preview_pose.clear()
	preview_offsets.clear()
	align_drag_enabled = false
	_drag_mode = ""
	reset_preview_physics(false)
	_tex_cache.clear()
	rebuild_cache()
	call_deferred("fit_view")
	queue_redraw()


func set_textures(value: Dictionary) -> void:
	textures = value
	_tex_cache.clear()
	queue_redraw()


func rebuild_cache() -> void:
	_r.clear()
	_order.clear()
	_pose_cache_dirty = true
	if doc == null:
		return
	for b in doc.bones:
		_r[str(b.id)] = Transform2D(float(b.angle), b.origin)
		if not preview_pose.has(b.id):
			preview_pose[str(b.id)] = 0.0
	_order.clear()
	for b in doc.topo_bones():
		_order.append(str(b.id))
	queue_redraw()


func _rest(id: String) -> Transform2D:
	if _r.has(id):
		return _r[id]
	if doc == null:
		return Transform2D.IDENTITY
	for b in doc.bones:
		if b.id == id:
			var t := Transform2D(float(b.angle), b.origin)
			_r[id] = t
			return t
	return Transform2D.IDENTITY


func _bone(id: String) -> Dictionary:
	if doc == null:
		return {}
	for b in doc.bones:
		if b.id == id:
			return b
	return {}


func _local_rest(id: String) -> Transform2D:
	var b := _bone(id)
	var r := _rest(id)
	if not b.is_empty() and str(b.parent) != "" and _r.has(b.parent):
		return _r[b.parent].affine_inverse() * r
	return r


func _compute_pose() -> Dictionary:
	if not _pose_cache_dirty:
		return _pose_global
	_pose_global.clear()
	if doc == null:
		_pose_cache_dirty = false
		return _pose_global
	for id in _order:
		var b := _bone(id)
		if b.is_empty():
			continue
		var local := _local_rest(id)
		var delta := deg_to_rad(float(preview_pose.get(id, 0.0))) + float(_spring_offset.get(id, 0.0))
		if preview_offsets.has(id):
			local = local * Transform2D(0.0, preview_offsets[id])
		local = local * Transform2D(delta, Vector2.ZERO)
		var parent_pose: Transform2D = _pose_global.get(b.parent, _rest(b.parent)) if str(b.parent) != "" else Transform2D.IDENTITY
		_pose_global[id] = parent_pose * local
	_pose_cache_dirty = false
	return _pose_global


func get_pose_degrees(id: String) -> float:
	return float(preview_pose.get(id, 0.0))


func reset_pose(id: String) -> void:
	reset_preview_physics(false)
	if absf(float(preview_pose.get(id, 0.0))) > 0.0001:
		preview_pose[id] = 0.0
		preview_offsets.erase(id)
		_pose_cache_dirty = true
		preview_changed.emit()
		queue_redraw()


func reset_all_pose() -> void:
	reset_preview_physics(false)
	var had := false
	for k in preview_pose.keys():
		if absf(float(preview_pose[k])) > 0.0001:
			had = true
		preview_pose[k] = 0.0
	preview_offsets.clear()
	_pose_cache_dirty = true
	if had:
		preview_changed.emit()
	queue_redraw()


func set_preview_degrees(id: String, deg: float) -> void:
	if _bone(id).is_empty():
		return
	reset_preview_physics(false)
	preview_pose[id] = clampf(deg, -179.0, 179.0)
	_pose_cache_dirty = true
	preview_changed.emit()
	queue_redraw()


## 丢弃弹簧预览状态并回到纯动画/手动姿态。
func reset_preview_physics(redraw: bool = true) -> void:
	_spring_offset.clear()
	_spring_velocity.clear()
	_spring_prev_pos.clear()
	_spring_prev_vel.clear()
	_spring_contacts.clear()
	_pose_cache_dirty = true
	if redraw:
		queue_redraw()


## 在编辑器播动作时预览与导出运行时同式的阻尼弹簧 / 重力 / 惯性。
## 只在预览字典上叠加角度，不改动绑定数据和关键帧。
func step_preview_physics(delta: float) -> void:
	if doc == null:
		return
	var dt := clampf(delta, 0.0, 0.05)
	if dt <= 0.0:
		return
	var touched := false
	_spring_contacts.clear()
	for c in doc.constraints:
		if not bool(c.get("enabled", true)) or str(c.get("type", "ik")) != "spring":
			continue
		var id := str(c.get("bone_id", ""))
		if not _r.has(id):
			continue
		_pose_cache_dirty = true
		var posed: Dictionary = _compute_pose()
		if not posed.has(id):
			continue
		var bone := _bone(id)
		var length := maxf(4.0, float(bone.get("length", 40.0)))
		var mat: Transform2D = posed[id]
		var q := float(_spring_offset.get(id, 0.0))
		var base_world := mat.get_rotation() - q
		var pos := mat.origin
		var prev_pos: Vector2 = _spring_prev_pos.get(id, pos)
		var vel: Vector2 = (pos - prev_pos) / dt
		var prev_vel: Vector2 = _spring_prev_vel.get(id, Vector2.ZERO)
		var acc: Vector2 = ((vel - prev_vel) / dt).limit_length(12000.0)
		_spring_prev_pos[id] = pos
		_spring_prev_vel[id] = vel
		var w := float(_spring_velocity.get(id, 0.0))
		var stiffness := clampf(float(c.get("stiffness", 14.0)), 1.0, 120.0)
		var damping := clampf(float(c.get("damping", 4.0)), 0.0, 40.0)
		var gravity := clampf(float(c.get("gravity", 0.25)), 0.0, 1.0)
		var inertia := clampf(float(c.get("inertia", 0.7)), 0.0, 3.0)
		var limit := deg_to_rad(clampf(float(c.get("limit", 32.0)), 1.0, 120.0))
		var ground_on := bool(c.get("ground_collision", false))
		var ground_y := float(c.get("ground_y", 0.0))
		var restitution := clampf(float(c.get("restitution", 0.0)), 0.0, 0.8)
		var hit_count := 0
		var gravity_target := wrapf(PI * 0.5 - base_world, -PI, PI) * gravity
		var r := Vector2.from_angle(base_world) * length
		var inertia_acc := clampf((r.y * acc.x - r.x * acc.y) / (length * length), -120.0, 120.0) * inertia
		var substeps := maxi(1, int(ceil(dt / 0.008)))
		var h := dt / float(substeps)
		for _s in substeps:
			var angular_acc := stiffness * (gravity_target - q) - damping * w + inertia_acc
			w = clampf(w + angular_acc * h, -90.0, 90.0)
			q += w * h
			if q > limit:
				q = limit
				w = minf(w, 0.0)
			elif q < -limit:
				q = -limit
				w = maxf(w, 0.0)
			# 与导出运行时同式：弹簧骨末端点不得穿过 rig 本地的水平地面 y=ground_y。
			# 默认关闭；不是通用刚体碰撞。仅当枢轴到地面的距离小于骨长且未完全在地面下时求解。
			if ground_on and length > 0.0001:
				var k_ground := (ground_y - pos.y) / length
				if k_ground > -1.0 and k_ground < 1.0:
					var theta := base_world + q
					if sin(theta) > k_ground:
						var boundary := asin(k_ground)
						var span := PI - 2.0 * boundary
						var d_inside := wrapf(theta - boundary, 0.0, TAU)
						if d_inside > 0.0 and d_inside < span:
							if d_inside <= span - d_inside:
								theta -= d_inside
							else:
								theta += span - d_inside
							q = theta - base_world
							if cos(theta) * w > 0.0:
								w = -w * restitution
							hit_count += 1
		_spring_offset[id] = q
		_spring_velocity[id] = w
		_spring_contacts[id] = hit_count > 0
		_pose_cache_dirty = true
		touched = true
	if touched:
		queue_redraw()


## 当前物理预览的附加角度（度），供界面探针和调试使用。
func get_preview_physics_degrees(id: String) -> float:
	return rad_to_deg(float(_spring_offset.get(id, 0.0)))


func is_preview_physics_in_contact(id: String) -> bool:
	return bool(_spring_contacts.get(id, false))


func fit_view() -> void:
	if doc == null or size.x < 20.0 or size.y < 20.0:
		return
	var cs := Vector2(float(doc.canvas_size[0]), float(doc.canvas_size[1]))
	zoom = clampf(minf((size.x - 70.0) / cs.x, (size.y - 70.0) / cs.y), 0.05, 8.0)
	pan = size * 0.5 - cs * zoom * 0.5
	queue_redraw()


func set_zoom(value: float) -> void:
	zoom_to(value, size * 0.5)


func zoom_to(z: float, pivot: Vector2) -> void:
	var w := (pivot - pan) / zoom
	zoom = clampf(z, 0.08, 8.0)
	pan = pivot - w * zoom
	queue_redraw()


func w2s(p: Vector2) -> Vector2:
	return p * zoom + pan


func s2w(p: Vector2) -> Vector2:
	return (p - pan) / zoom


func _texture_for(asset_id: String) -> Texture2D:
	if asset_id == "":
		return null
	if _tex_cache.has(asset_id):
		return _tex_cache[asset_id]
	var t: Texture2D = textures.get(asset_id, null)
	_tex_cache[asset_id] = t
	return t


func _process(_delta: float) -> void:
	_space_down = Input.is_key_pressed(KEY_SPACE)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), C_BG)
	if doc == null:
		var f0 := get_theme_default_font()
		var msg := I18N.t("导入图层目录，或新建工程开始")
		var tw := f0.get_string_size(msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 18).x
		draw_string(f0, (size - Vector2(tw, 0.0)) * 0.5, msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 18, Color("#64748b"))
		return
	var cs := Vector2(float(doc.canvas_size[0]), float(doc.canvas_size[1]))
	var rect := Rect2(pan, cs * zoom)
	draw_rect(rect, Color("#1d2330"))
	var step := 20.0
	var x0 := int(floor(maxf(rect.position.x, 0.0) / step) * step)
	var y0 := int(floor(maxf(rect.position.y, 0.0) / step) * step)
	var x1 := minf(rect.end.x, size.x)
	var y1 := minf(rect.end.y, size.y)
	var ry := y0
	while ry < y1:
		var rx := x0
		while rx < x1:
			var ix := int(round((rx - rect.position.x) / step))
			var iy := int(round((ry - rect.position.y) / step))
			if (ix + iy) % 2 == 0:
				var cell := Rect2(rx, ry, minf(step, x1 - rx), minf(step, y1 - ry)).intersection(rect)
				draw_rect(cell, Color("#242b3a"))
			rx += step
		ry += step
	var posed := _compute_pose()
	# 弹簧地面碰撞的可视化参考线（只绘制已启用且勾选地面碰撞的约束；按 rig 本地 Y 坐标）。
	if not doc.constraints.is_empty():
		var drawn_ground_y: Dictionary = {}
		for c in doc.constraints:
			if str(c.get("type", "")) != "spring" or not bool(c.get("enabled", true)) or not bool(c.get("ground_collision", false)):
				continue
			var gy := float(c.get("ground_y", 0.0))
			var gy_key := snappedf(gy, 0.1)
			if drawn_ground_y.has(gy_key):
				continue
			drawn_ground_y[gy_key] = true
			var sy := w2s(Vector2(0.0, gy)).y
			if sy < -1.0 or sy > size.y + 1.0:
				continue
			var line_color := Color(0.98, 0.62, 0.28, 0.9)
			draw_dashed_line(Vector2(0.0, sy), Vector2(size.x, sy), line_color, 2.0, 8.0, true, true)
			var gy_label := I18N.t("弹簧碰撞地面 · Y=%d px（骨末端不可穿透）") % int(round(gy))
			draw_string(get_theme_default_font(), Vector2(12.0, clampf(sy - 7.0, 16.0, size.y - 8.0)), gy_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color("#fdba74"))
	if show_reference and lock_reference:
		_draw_reference()
	for slot_i in doc.slots.size():
		var slot: Dictionary = doc.slots[slot_i]
		if not bool(slot.get("visible", true)):
			continue
		var att := doc.current_attachment(slot)
		if att.is_empty():
			continue
		if doc.texture_of(str(att.get("asset_id", ""))) != null:
			_draw_attachment(att, posed)
	if show_reference and not lock_reference:
		_draw_reference()
	if mode == "weights":
		_draw_weights_overlay(posed)
	if show_bones:
		_draw_bones(posed)
	if mode == "topology":
		_draw_topology_overlay()
	if _drag_mode == "band":
		draw_rect(_band_rect, Color(0.49, 0.83, 0.99, 0.16))
		draw_rect(_band_rect, Color("#7dd3fc"), false, 1.5)
	if mode == "weights" and _mouse_inside:
		var c := w2s(_mouse_world)
		var r := brush_radius * zoom
		draw_arc(c, maxf(r, 3.0), 0.0, TAU, 48, Color("#93c5fd") if brush_eraser else Color("#ff9f6e"), 1.8, true)
		draw_circle(c, 2.4, Color("#ffffff"))


func _draw_reference() -> void:
	if doc.references.is_empty():
		return
	var ref: Dictionary = doc.references[0]
	if not bool(ref.get("visible", true)):
		return
	var tex := doc.texture_of(str(ref.get("asset_id", "")))
	if tex == null:
		return
	var cs := Vector2(float(doc.canvas_size[0]), float(doc.canvas_size[1]))
	var rrect := reference_rect
	if rrect.size == Vector2.ZERO:
		var ts := tex.get_size()
		if ts.x > 0.0 and ts.y > 0.0:
			var k := minf(cs.x / ts.x, cs.y / ts.y)
			rrect = Rect2((cs - ts * k) * 0.5, ts * k)
		else:
			rrect = Rect2(Vector2.ZERO, cs)
	draw_texture_rect(tex, Rect2(w2s(rrect.position), rrect.size * zoom), false, Color(1, 1, 1, float(ref.get("opacity", 0.45))))


func _deform(verts: PackedVector2Array, weights: Dictionary, posed: Dictionary) -> PackedVector2Array:
	var out := PackedVector2Array()
	out.resize(verts.size())
	var skin: Dictionary = {}
	for bid in posed.keys():
		skin[bid] = (posed[bid] as Transform2D) * _rest(bid).affine_inverse()
	for i in verts.size():
		var rest_p: Vector2 = verts[i]
		var acc := Vector2.ZERO
		var any := false
		for bid in weights.keys():
			var wv: PackedFloat32Array = weights[bid]
			if i >= wv.size():
				continue
			var w := wv[i]
			if w <= 0.00001:
				continue
			any = true
			var s: Transform2D = skin.get(bid, Transform2D.IDENTITY)
			acc += w * (s * rest_p)
		out[i] = w2s(acc if any else rest_p)
	return out


func _draw_attachment(att: Dictionary, posed: Dictionary) -> void:
	var tex := doc.texture_of(str(att.get("asset_id", "")))
	if tex == null:
		return
	var mesh: Dictionary = att.get("mesh", {})
	var verts: PackedVector2Array = mesh.get("verts", PackedVector2Array())
	var tris: Array = mesh.get("tris", [])
	if verts.is_empty() or tris.is_empty():
		return
	var weights: Dictionary = mesh.get("weights", {})
	var pts := _deform(verts, weights, posed)
	var colors := PackedColorArray()
	colors.resize(verts.size())
	for i in verts.size():
		if mode == "weights" and weight_bone_id != "":
			var hot := 0.0
			var w: PackedFloat32Array = weights.get(weight_bone_id, PackedFloat32Array())
			if i < w.size():
				hot = w[i]
			colors[i] = Color(1.0, 1.0, 1.0, 0.36).lerp(Color(1.0, 0.42, 0.16, 0.95), clampf(hot, 0.0, 1.0))
		else:
			colors[i] = Color.WHITE
	var indices := PackedInt32Array()
	for tri in tris:
		indices.append_array(tri)
	if indices.size() < 3:
		return
	RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), indices, pts, colors, mesh.get("uvs", PackedVector2Array()), PackedInt32Array(), PackedFloat32Array(), tex.get_rid())


## 手动拓扑模式的线框与顶点手柄：画在骨骼之上，编辑对象始终是当前槽位当前附件。
func _draw_topology_overlay() -> void:
	var slot := _current_slot()
	if slot.is_empty():
		return
	var att := doc.current_attachment(slot)
	if att.is_empty():
		return
	var mesh: Dictionary = att.get("mesh", {})
	var verts: PackedVector2Array = mesh.get("verts", PackedVector2Array())
	var tris: Array = mesh.get("tris", [])
	if verts.is_empty() or tris.is_empty():
		return
	var edge_color := Color(0.25, 0.86, 0.98, 0.68)
	for raw in tris:
		var t := PackedInt32Array(raw)
		if t.size() != 3:
			continue
		for k in 3:
			var ia := t[k]
			var ib := t[(k + 1) % 3]
			if ia < 0 or ib < 0 or ia >= verts.size() or ib >= verts.size():
				continue
			draw_line(w2s(verts[ia]), w2s(verts[ib]), edge_color, 1.0, true)
	# 悬停边高亮与中点提示：点击一条金色边的任意位置即可插入中点顶点。
	if _topo_hover_edge.x >= 0 and _topo_hover_edge.y >= 0 and _topo_hover_edge.x < verts.size() and _topo_hover_edge.y < verts.size():
		var pa := w2s(verts[_topo_hover_edge.x])
		var pb := w2s(verts[_topo_hover_edge.y])
		draw_line(pa, pb, Color("#ffbf5a"), 2.6, true)
		var mid := (pa + pb) * 0.5
		draw_circle(mid, 4.4, Color("#fff7d6"))
		draw_arc(mid, 6.4, 0.0, TAU, 16, Color("#ffbf5a"), 1.5, true)
	for i in verts.size():
		var p := w2s(verts[i])
		var hot: bool = i == _topo_vertex_index or i == _topo_hover_vertex
		draw_circle(p, 4.2 if hot else 3.0, Color("#ffbf5a") if hot else Color("#0b2533"))
		draw_arc(p, 4.2 if hot else 3.0, 0.0, TAU, 12, Color("#fff7d6") if hot else Color("#9fe8ff"), 1.2, true)


func _draw_bones(posed: Dictionary) -> void:
	var font := get_theme_default_font()
	for id in _order:
		var b := _bone(id)
		if b.is_empty():
			continue
		var g: Transform2D = posed.get(id, _rest(id))
		var a := w2s(g.origin)
		var tip := w2s(g * Vector2(b.length, 0.0))
		var active := id == active_bone_id
		var selected := id in selected_bones
		var col := C_ACTIVE if active else (C_SEL if selected else C_SKEL)
		draw_line(a, tip, Color(0.04, 0.07, 0.12, 0.82), 6.0, true)
		draw_line(a, tip, col, 3.2 if active or selected else 2.4, true)
		var dir := (tip - a).normalized()
		if dir.length() > 0.1:
			var n := Vector2(-dir.y, dir.x)
			var sz := 11.0 if active or selected else 8.0
			draw_colored_polygon(PackedVector2Array([tip, tip - dir * sz + n * sz * 0.55, tip - dir * sz - n * sz * 0.55]), col)
		draw_circle(a, 6.0 if active else 4.2, Color("#0f172a"))
		draw_circle(a, 4.2 if active else 3.0, col)
		if show_names and b.length > 0.0:
			var mid := a.lerp(tip, 0.52)
			var fs := 13
			var tw := font.get_string_size(b.name, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
			var label_pos := mid + Vector2(7.0, -6.0)
			draw_rect(Rect2(label_pos - Vector2(4, fs + 1), Vector2(tw + 8, fs + 6)), Color(0.05, 0.08, 0.13, 0.72))
			draw_string(font, label_pos + Vector2(0, fs - 2), b.name, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col.lerp(Color.WHITE, 0.25))
		if active and mode == "pose":
			for h in [a, tip]:
				draw_circle(h, 8.5, Color("#0f172a"))
				draw_circle(h, 6.0, C_ACTIVE)
			draw_arc(tip, 12.0, 0.0, TAU, 28, C_ACTIVE, 1.3, true)
	for c in doc.constraints:
		if not c.enabled:
			continue
		var eb := _bone(str(c.get("end_bone", "")))
		if eb.is_empty():
			continue
		var pe: Transform2D = posed.get(eb.id, _rest(eb.id))
		var tip2 := w2s(pe * Vector2(eb.length, 0.0))
		var target := w2s(Vector2(c.target[0], c.target[1]))
		var n2 := 12
		for k in n2:
			if k % 2 == 0:
				draw_line(tip2.lerp(target, float(k) / n2), tip2.lerp(target, float(k + 1) / n2), Color("#fb7185"), 2.2, true)
		draw_arc(target, 9.0, 0.0, TAU, 20, Color("#fb7185"), 2.2, true)
		draw_line(target - Vector2(13, 0), target + Vector2(13, 0), Color("#fb7185"), 1.6)
		draw_line(target - Vector2(0, 13), target + Vector2(0, 13), Color("#fb7185"), 1.6)
		var cur: Dictionary = eb
		for _depth in c.chain_length + 1:
			if cur.is_empty():
				break
			var g2: Transform2D = posed.get(cur.id, _rest(cur.id))
			draw_circle(w2s(g2.origin), 5.0, Color("#fb7185"))
			cur = _bone(str(cur.parent)) if str(cur.parent) != "" else {}


func _draw_weights_overlay(posed: Dictionary) -> void:
	var slot := _current_slot()
	var font := get_theme_default_font()
	var info := I18N.t("权重模式 · 左键涂抹 / 右键擦除 · 末尾有独立影响骨骼的槽位无需手绘")
	if weight_bone_id != "":
		var wb := _bone(weight_bone_id)
		if not wb.is_empty():
			info = I18N.t("权重绘制：%s ｜ 浅色=低权重，橙色=高权重，白色=未受影响") % wb.name
	draw_rect(Rect2(12, size.y - 62, minf(size.x - 24, 760), 32), Color(0.05, 0.07, 0.11, 0.86))
	draw_string(font, Vector2(22, size.y - 40), info, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color("#e2e8f0"))
	if slot.is_empty():
		return
	var att := doc.current_attachment(slot)
	if att.is_empty():
		return
	var mesh: Dictionary = att.get("mesh", {})
	var verts: PackedVector2Array = mesh.get("verts", PackedVector2Array())
	if verts.is_empty():
		return
	var pts := _deform(verts, mesh.get("weights", {}), posed)
	if show_mesh:
		var edges: Dictionary = {}
		for tri in mesh.get("tris", []):
			for e in 3:
				var ia: int = tri[e]
				var ib: int = tri[(e + 1) % 3]
				var key := Vector2i(mini(ia, ib), maxi(ia, ib))
				if not edges.has(key):
					edges[key] = true
					draw_line(pts[ia], pts[ib], Color(0.05, 0.08, 0.13, 0.32), 1.0, true)
	for i in pts.size():
		if Rect2(Vector2.ZERO, size).grow(12).has_point(pts[i]):
			draw_circle(pts[i], 2.0, Color(1.0, 0.96, 0.86, 0.7))


func _gui_input(event: InputEvent) -> void:
	if doc == null:
		return
	if event is InputEventMouseButton:
		_handle_button(event)
	elif event is InputEventMouseMotion:
		_handle_motion(event)
	elif event is InputEventKey:
		if event.pressed and event.keycode == KEY_ESCAPE:
			if _drag_mode == "align":
				_finish_align_drag(true)
			else:
				_drag_mode = ""
				queue_redraw()
		if event.pressed and event.keycode == KEY_SPACE:
			_space_down = true
		elif not event.pressed and event.keycode == KEY_SPACE:
			_space_down = false
		if event.pressed and event.keycode == KEY_F:
			fit_view()


func _handle_button(e: InputEventMouseButton) -> void:
	_press_mouse = e.position
	_press_world = s2w(e.position)
	_mouse_world = _press_world
	if e.button_index == MOUSE_BUTTON_WHEEL_UP and e.pressed:
		zoom_to(zoom * 1.12, e.position)
		accept_event()
		return
	if e.button_index == MOUSE_BUTTON_WHEEL_DOWN and e.pressed:
		zoom_to(zoom / 1.12, e.position)
		accept_event()
		return
	if e.button_index == MOUSE_BUTTON_MIDDLE:
		if e.pressed:
			_drag_mode = "pan"
			_press_pan = pan
		elif _drag_mode == "pan":
			_drag_mode = ""
		accept_event()
		return
	# v2.3.8：对位拖放优先于骨骼旋转；空格+左键仍可用于平移画布。
	if mode == "pose" and align_drag_enabled and e.button_index == MOUSE_BUTTON_LEFT and not _space_down:
		if e.pressed:
			var slot_a := _current_slot()
			var att_a: Dictionary = doc.current_attachment(slot_a) if not slot_a.is_empty() else {}
			if slot_a.is_empty() or att_a.is_empty() or (att_a.get("mesh", {}).get("verts", PackedVector2Array()) as PackedVector2Array).is_empty():
				status.emit("当前槽位没有可拖放对位的网格。")
				accept_event()
				return
			_align_slot_id = str(slot_a.id)
			_align_att_id = str(att_a.id)
			_align_base_alignment = doc.get_attachment_alignment(_align_slot_id, _align_att_id).duplicate(true)
			_align_moved = false
			_drag_mode = "align"
			align_drag_started.emit()
			grab_focus()
			status.emit("正在画布拖放对位「%s」：按住左键拖动，松手记录一步撤销；Esc 取消。" % str(slot_a.get("name", "")))
			accept_event()
		elif _drag_mode == "align":
			_finish_align_drag(false)
			accept_event()
		return
	if mode == "weights":
		if e.button_index == MOUSE_BUTTON_LEFT or e.button_index == MOUSE_BUTTON_RIGHT:
			if e.pressed:
				brush_eraser = e.button_index == MOUSE_BUTTON_RIGHT
				_start_weights_stroke()
				_drag_mode = "weights"
				_apply_weights_at(_press_world)
			elif _drag_mode == "weights":
				_drag_mode = ""
			accept_event()
		return
	if mode == "topology":
		if e.button_index == MOUSE_BUTTON_LEFT:
			if e.pressed:
				if _space_down:
					_drag_mode = "pan"
					_press_pan = pan
					accept_event()
					return
				var vi := _topo_hit_vertex(e.position)
				if vi >= 0:
					_topo_vertex_index = vi
					_topo_hover_edge = Vector2i(-1, -1)
					_drag_mode = "topology_vertex"
					topology_edit_started.emit()
					grab_focus()
					status.emit("顶点 #%d：按住拖动微调位置，松手完成；坐标保留在网格内，权重与 UV 不丢失。" % vi)
				else:
					var edge := _topo_hit_edge(e.position)
					if edge.x >= 0:
						topology_edit_started.emit()
						var result: Dictionary = doc.split_mesh_edge(str(_current_slot().get("id", "")), str(doc.current_attachment(_current_slot()).get("id", "")), edge.x, edge.y)
						if bool(result.get("ok", false)):
							_topo_hover_edge = Vector2i(-1, -1)
							topology_changed.emit()
							topology_committed.emit()
							status.emit("已插入顶点 #%d：三角形 %d → %d，权重与 UV 自动取两端平均。可继续微调。" % [int(result.vertex), int(result.triangles_before), int(result.triangles_after)])
						else:
							topology_edit_cancelled.emit()
							status.emit("细分失败：%s" % str(result.get("error", "未知错误")), true)
					else:
						status.emit("手动拓扑：左键拖顶点、左键点金色边细分；右键金色边折叠合并顶点；空白点击不会移动素材。")
				queue_redraw()
				accept_event()
			elif _drag_mode == "topology_vertex":
				_drag_mode = ""
				topology_committed.emit()
				var slot: Dictionary = _current_slot()
				var att: Dictionary = doc.current_attachment(slot) if not slot.is_empty() else {}
				var vv: PackedVector2Array = att.get("mesh", {}).get("verts", PackedVector2Array()) if not att.is_empty() else PackedVector2Array()
				if _topo_vertex_index >= 0 and _topo_vertex_index < vv.size():
					status.emit("顶点 #%d 已定位到 (%.2f, %.2f)；拓扑与权重为手工版本，普通自动重绑不会覆盖。" % [_topo_vertex_index, vv[_topo_vertex_index].x, vv[_topo_vertex_index].y])
				queue_redraw()
				accept_event()
		elif e.button_index == MOUSE_BUTTON_RIGHT and e.pressed:
			# v2.3.7：右键金色三角边 = 折叠这条边（两顶点合并为中点，少一个顶点）。
			var edge_r := _topo_hit_edge(e.position)
			if edge_r.x >= 0:
				var slot_r: Dictionary = _current_slot()
				var att_r: Dictionary = doc.current_attachment(slot_r) if not slot_r.is_empty() else {}
				topology_edit_started.emit()
				var folded: Dictionary = doc.collapse_mesh_edge(str(slot_r.get("id", "")), str(att_r.get("id", "")), edge_r.x, edge_r.y)
				if bool(folded.get("ok", false)):
					_topo_hover_edge = Vector2i(-1, -1)
					_topo_hover_vertex = -1
					_topo_vertex_index = -1
					topology_changed.emit()
					topology_committed.emit()
					status.emit("已折叠三角边 (%d,%d)：%d 顶点 → %d，%d 三角形 → %d；新顶点取两端中点，UV 与权重取平均。" % [edge_r.x, edge_r.y, int(folded.vertices_before), int(folded.vertices_after), int(folded.triangles_before), int(folded.triangles_after)])
				else:
					topology_edit_cancelled.emit()
					status.emit("折叠失败：%s" % str(folded.get("error", "未知错误")), true)
			else:
				status.emit("右键需靠近金色三角边：折叠会把该边两端合并成一个中点，少一个顶点；不是删除孤立点。")
			queue_redraw()
			accept_event()
		return
	if e.button_index == MOUSE_BUTTON_RIGHT:
		if e.pressed:
			var hit_r := _hit_bone(e.position)
			if hit_r != "":
				reset_pose(hit_r)
				status.emit("已复位「%s」" % _bone(hit_r).name)
			else:
				reset_all_pose()
				status.emit("已复位全部预览姿态")
		accept_event()
		return
	if e.button_index == MOUSE_BUTTON_LEFT:
		if e.pressed:
			if _space_down:
				_drag_mode = "pan"
				_press_pan = pan
				accept_event()
				return
			if active_bone_id != "" and selected_bones.size() == 1:
				var b := _bone(active_bone_id)
				if not b.is_empty():
					var g := _rest(active_bone_id)
					var a := w2s(g.origin)
					var tip := w2s(g * Vector2(b.length, 0.0))
					if a.distance_to(e.position) <= 13.0:
						_drag_mode = "origin"
						_clear_preview()
						bone_drag_started.emit()
						grab_focus()
						accept_event()
						return
					if tip.distance_to(e.position) <= 14.0:
						_drag_mode = "tip"
						_clear_preview()
						bone_drag_started.emit()
						grab_focus()
						accept_event()
						return
			var hit := _hit_bone(e.position)
			if hit != "":
				active_bone_id = hit
				selected_bones.clear()
				selected_bones.append(hit)
				bone_selected.emit(hit)
				selection_changed.emit(selected_bones)
				var g2 := _rest(hit)
				_rot_origin = g2.origin
				_rot_start_deg = float(preview_pose.get(hit, 0.0))
				_rot_start_angle = (_press_world - _rot_origin).angle()
				_drag_mode = "rotate"
				grab_focus()
			else:
				_drag_mode = "band"
				_band_rect = Rect2(e.position, Vector2.ZERO)
				grab_focus()
			queue_redraw()
			accept_event()
		else:
			if _drag_mode == "band":
				_finish_band()
			elif _drag_mode == "origin" or _drag_mode == "tip":
				# 静置骨骼的拖拽在释放时统一入库：刷新属性面板、脏标记与撤销记录。
				bone_changed.emit()
				var edited := _bone(active_bone_id)
				if not edited.is_empty():
					status.emit("已调整「%s」：起点 (%.1f, %.1f)，角度 %.1f°，长度 %.1fpx。" % [str(edited.name), edited.origin.x, edited.origin.y, rad_to_deg(float(edited.angle)), float(edited.length)])
			_drag_mode = ""
			accept_event()


func _clear_preview() -> void:
	for k in preview_pose.keys():
		preview_pose[k] = 0.0
	preview_offsets.clear()
	_pose_cache_dirty = true
	preview_changed.emit()


func _handle_motion(e: InputEventMouseMotion) -> void:
	_mouse_inside = true
	_mouse_world = s2w(e.position)
	if _drag_mode == "":
		if mode == "weights":
			queue_redraw()
		elif mode == "topology":
			_update_topology_hover(e.position)
			queue_redraw()
		return
	match _drag_mode:
		"pan":
			pan = _press_pan + (e.position - _press_mouse)
			queue_redraw()
		"rotate":
			if active_bone_id == "":
				return
			var now_angle := (_mouse_world - _rot_origin).angle()
			var diff := wrapf(now_angle - _rot_start_angle, -PI, PI)
			preview_pose[active_bone_id] = clampf(_rot_start_deg + rad_to_deg(diff), -179.0, 179.0)
			_pose_cache_dirty = true
			preview_changed.emit()
			queue_redraw()
		"origin", "tip":
			_drag_handle()
		"weights":
			_apply_weights_at(_mouse_world)
			queue_redraw()
		"topology_vertex":
			var slot := _current_slot()
			if not slot.is_empty():
				var att := doc.current_attachment(slot)
				if not att.is_empty() and doc.edit_mesh_vertex(str(slot.id), str(att.id), _topo_vertex_index, _mouse_world):
					topology_changed.emit()
					queue_redraw()
		"align":
			_drag_align_to_cursor()
		"band":
			_band_rect = Rect2(_press_mouse, Vector2.ZERO).expand(e.position)
			queue_redraw()


func _drag_align_to_cursor() -> void:
	if _drag_mode != "align" or _align_slot_id == "" or _align_att_id == "":
		return
	var base_off: Array = _align_base_alignment.get("offset", [0.0, 0.0])
	var base_sc: Array = _align_base_alignment.get("scale", [1.0, 1.0])
	var delta_world := _mouse_world - _press_world
	# 以 0.5 px 吸附，拖放负责快速定位，精确数值仍可在右栏输入。
	var target := Vector2(snappedf(float(base_off[0]) + delta_world.x, 0.5), snappedf(float(base_off[1]) + delta_world.y, 0.5))
	var existing: Dictionary = doc.get_attachment_alignment(_align_slot_id, _align_att_id)
	var eo: Array = existing.get("offset", [0.0, 0.0])
	if is_equal_approx(float(eo[0]), target.x) and is_equal_approx(float(eo[1]), target.y):
		return
	if not doc.set_attachment_alignment(_align_slot_id, _align_att_id, target,
			float(_align_base_alignment.get("rotation", 0.0)),
			Vector2(float(base_sc[0]), float(base_sc[1])),
			float(_align_base_alignment.get("shear", 0.0))):
		return
	_align_moved = true
	align_drag_changed.emit()
	queue_redraw()


func _finish_align_drag(cancelled: bool) -> void:
	var sid := _align_slot_id
	var aid := _align_att_id
	var moved := _align_moved
	_drag_mode = ""
	_align_moved = false
	if sid != "" and aid != "":
		if cancelled or not moved:
			# 无位移或 Esc：恢复拖放前完整仿射（含 offset），不保留空撤销步。
			var sc0: Array = _align_base_alignment.get("scale", [1.0, 1.0])
			var off0: Array = _align_base_alignment.get("offset", [0.0, 0.0])
			doc.set_attachment_alignment(sid, aid, Vector2(float(off0[0]), float(off0[1])), float(_align_base_alignment.get("rotation", 0.0)), Vector2(float(sc0[0]), float(sc0[1])), float(_align_base_alignment.get("shear", 0.0)))
			align_drag_cancelled.emit()
			var s0: Dictionary = doc.find_slot(sid)
			status.emit("已取消「%s」的画布拖放对位，原平移保持不变。" % str(s0.get("name", "")) if cancelled else "未移动「%s」：画布对位保持原样。" % str(s0.get("name", "")))
		else:
			align_drag_finished.emit()
			var s := doc.find_slot(sid)
			var al: Dictionary = doc.get_attachment_alignment(sid, aid)
			var of: Array = al.get("offset", [0.0, 0.0])
			status.emit("已拖放对位「%s」：平移 (%.1f, %.1f) px；旋转/缩放/切变保持，可 Ctrl+Z 撤销。" % [str(s.get("name", "")), float(of[0]), float(of[1])])
	_align_slot_id = ""
	_align_att_id = ""
	_align_base_alignment = {}
	queue_redraw()


func _drag_handle() -> void:
	var b := _bone(active_bone_id)
	if b.is_empty():
		return
	var g := _rest(active_bone_id)
	if _drag_mode == "origin":
		if _mouse_world.distance_to(g.origin) < 0.5:
			return
		b.origin = Vector2(snappedf(_mouse_world.x, 0.25), snappedf(_mouse_world.y, 0.25))
		_r.erase(active_bone_id)
	else:
		var d := _mouse_world - g.origin
		if d.length() < 3.0:
			status.emit("骨骼长度至少 3 像素")
			return
		b.angle = snappedf(d.angle(), 0.0001)
		b.length = snappedf(d.length(), 0.25)
		_r.erase(active_bone_id)
	_pose_cache_dirty = true
	queue_redraw()


func _finish_band() -> void:
	var rect := _band_rect.abs()
	if rect.size.x < 3.0 and rect.size.y < 3.0:
		active_bone_id = ""
		selected_bones.clear()
		bone_selected.emit("")
		selection_changed.emit(selected_bones)
		queue_redraw()
		return
	var posed := _compute_pose()
	selected_bones.clear()
	for id in _order:
		var g: Transform2D = posed.get(id, _rest(id))
		var a := w2s(g.origin)
		var tip := w2s(g * Vector2(maxf(float(_bone(id).length), 1.0), 0.0))
		if rect.has_point(a) or rect.has_point(tip) or rect.has_point(a.lerp(tip, 0.5)):
			selected_bones.append(id)
	active_bone_id = selected_bones[0] if not selected_bones.is_empty() else ""
	bone_selected.emit(active_bone_id)
	selection_changed.emit(selected_bones)
	status.emit("框选了 %d 根骨骼" % selected_bones.size())
	queue_redraw()


func _hit_bone(screen_pos: Vector2) -> String:
	var posed := _compute_pose()
	var best := ""
	var best_d := 11.0
	for id in _order:
		var b := _bone(id)
		if b.is_empty():
			continue
		var g: Transform2D = posed.get(id, _rest(id))
		var a := w2s(g.origin)
		var tip := w2s(g * Vector2(b.length, 0.0))
		var d := screen_pos.distance_to(Geometry2D.get_closest_point_to_segment(screen_pos, a, tip))
		if d < best_d:
			best_d = d
			best = id
	return best


func _topo_hit_vertex(screen_pos: Vector2) -> int:
	var slot := _current_slot()
	if slot.is_empty():
		return -1
	var att := doc.current_attachment(slot)
	var verts: PackedVector2Array = att.get("mesh", {}).get("verts", PackedVector2Array()) if not att.is_empty() else PackedVector2Array()
	var best := -1
	# 顶点命中区略大于可视圆点（半径 3px），但必须明显小于相邻网格点间距；
	# 否则点击边中点时总会被两端顶点抢先命中，无法细分边。
	var best_d := 5.5
	for i in verts.size():
		var d := screen_pos.distance_to(w2s(verts[i]))
		if d <= best_d:
			best_d = d
			best = i
	return best


func _topo_hit_edge(screen_pos: Vector2) -> Vector2i:
	var slot := _current_slot()
	if slot.is_empty():
		return Vector2i(-1, -1)
	var att := doc.current_attachment(slot)
	if att.is_empty():
		return Vector2i(-1, -1)
	var mesh: Dictionary = att.get("mesh", {})
	var verts: PackedVector2Array = mesh.get("verts", PackedVector2Array())
	var tris: Array = mesh.get("tris", [])
	var best := Vector2i(-1, -1)
	var best_d := 6.0
	for raw in tris:
		var t := PackedInt32Array(raw)
		if t.size() != 3:
			continue
		for k in 3:
			var ia := t[k]
			var ib := t[(k + 1) % 3]
			if ia < 0 or ib < 0 or ia >= verts.size() or ib >= verts.size():
				continue
			var pa := w2s(verts[ia])
			var pb := w2s(verts[ib])
			var d := screen_pos.distance_to(Geometry2D.get_closest_point_to_segment(screen_pos, pa, pb))
			if d < best_d:
				best_d = d
				best = Vector2i(ia, ib)
	return best


func _update_topology_hover(screen_pos: Vector2) -> void:
	if mode != "topology" or _drag_mode != "":
		return
	_topo_hover_vertex = _topo_hit_vertex(screen_pos)
	if _topo_hover_vertex >= 0:
		_topo_hover_edge = Vector2i(-1, -1)
	else:
		_topo_hover_edge = _topo_hit_edge(screen_pos)


func _current_slot() -> Dictionary:
	if doc == null:
		return {}
	for s in doc.slots:
		if str(s.id) == selected_slot_id:
			return s
	if doc.slots.is_empty():
		return {}
	return doc.slots[0]


func _start_weights_stroke() -> void:
	var slot := _current_slot()
	if slot.is_empty():
		return
	var att := doc.current_attachment(slot)
	if att.is_empty() or (att.get("mesh", {}).get("verts", PackedVector2Array()) as PackedVector2Array).is_empty():
		status.emit("该槽位没有可绘制权重的网格")
		return
	if weight_bone_id == "":
		weight_bone_id = str(att.get("bone_id", "")) if str(att.get("bone_id", "")) != "" else (str(doc.bones[0].id) if not doc.bones.is_empty() else "")
	if weight_bone_id == "":
		return
	weights_stroke_started.emit()
	_ensure_bone_in_weights(att, weight_bone_id)


func _ensure_bone_in_weights(att: Dictionary, bone_id: String) -> void:
	var mesh: Dictionary = att["mesh"]
	var n: int = (mesh["verts"] as PackedVector2Array).size()
	if not mesh["weights"].has(bone_id):
		var arr := PackedFloat32Array()
		arr.resize(n)
		arr.fill(0.0)
		mesh["weights"][bone_id] = arr


func _apply_weights_at(world_pos: Vector2) -> void:
	var slot := _current_slot()
	if slot.is_empty() or weight_bone_id == "":
		return
	var att := doc.current_attachment(slot)
	if att.is_empty():
		return
	var mesh: Dictionary = att["mesh"]
	var verts: PackedVector2Array = mesh["verts"]
	if verts.is_empty():
		return
	var r := maxf(brush_radius, 1.0)
	# 统一走后端的画笔/归一化实现：等比让出其它骨骼的权重，裁到 4 骨并保持权重和=1。
	var affected: int = doc.paint_weights(str(slot.id), str(att.id), weight_bone_id, world_pos, r, brush_strength, brush_eraser, brush_hardness)
	if affected > 0:
		weights_changed.emit()
		_pose_cache_dirty = true
		queue_redraw()
