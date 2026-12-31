extends Node2D
## 骨骼工坊 v2.1 · 自带求解器的导出运行时。
## Skeleton2D/Bone2D/Polygon2D 只负责显示；最终顶点全部由本脚本的纯 GDScript
## 求解器（动画采样 → IK/跟随 → 阻尼弹簧 → 线性混合蒙皮）计算。没有内置 bones 蒙皮，
## 没有插件或外部依赖。数据在同目录 rig_data.json。

signal animation_event(event_name: String, data: String)
signal animation_finished(anim_name: String)
signal state_changed(state_name: String)
signal trigger_fired(trigger_name: String)

const FORMAT := "骨骼工坊.runtime"
const SOLVER_VERSION := 2
const EPS := 0.000001

@export var autoplay: String = ""
@export var background: Color = Color(0.082, 0.09, 0.114, 1.0)
@export var draw_background: bool = true
@export var fixed_hz: float = 60.0
@export var interpolation: bool = true
@export var time_scale: float = 1.0

var _data: Dictionary = {}
var _layers: Array = []
var _base_layers: Array = []
var _skin_entries: Dictionary = {}
var _active_skin: String = ""
var _layer_nodes: Array = []
var _topo: Array = []
var _parent: Dictionary = {}
var _rest_abs: Dictionary = {}
var _rest_inv: Dictionary = {}
var _local_rest: Dictionary = {}
var _animations: Dictionary = {}
var _constraints: Array = []
var _state_machines: Array = []
var _state_values: Dictionary = {}
var _active_state: Dictionary = {}
var _triggers: Array = []
var _root_track: Array = []  # input samples (dt, root position, rotation) for deterministic replay
var _record_root: bool = false

var current_animation: String = ""
var current_time: float = 0.0
var is_playing: bool = false
var accumulator: float = 0.0
var tick_count: int = 0

var _manual: Dictionary = {}       # bone id -> delta radians
var _spring_offset: Dictionary = {} # bone id -> radians (relative to command pose)
var _spring_velocity: Dictionary = {}
var _spring_prev_pos: Dictionary = {}
var _spring_prev_vel: Dictionary = {}
var _physics_contacts: Dictionary = {} # bone id -> 本固定步内是否触发了地面碰撞
var _cur_mats: Dictionary = {}
var _prev_mats: Dictionary = {}
var _render_mats: Dictionary = {}
var _frozen_finished: String = ""
var _initialized: bool = false
var _snapshots_recording: Array = []
var _recording: bool = false


# ===========================================================================
# 静态求解器（编辑器与导出共用）
# ===========================================================================

static func rest_abs_map(bones: Array) -> Dictionary:
	var out: Dictionary = {}
	for b in bones:
		out[str(b.id)] = Transform2D(float(b.angle), _to_vec2(b.origin))
	return out


static func topo_ids(bones: Array) -> Array:
	var ids: Array = []; var byid: Dictionary = {}
	for b in bones:
		ids.append(str(b.id)); byid[str(b.id)] = b
	var placed: Dictionary = {}; var out: Array = []
	for _pass in ids.size() + 1:
		for id in ids:
			if placed.has(id):
				continue
			var p := str(byid[id].get("parent", ""))
			if p == "" or placed.has(p) or not byid.has(p):
				out.append(id); placed[id] = true
		if out.size() == ids.size():
			break
	for id in ids:
		if not placed.has(id):
			out.append(id)
	return out


## 按固定顺序求全局姿态。deltas 为骨骼局部附加旋转（弧度）；offsets 为平移预览。
static func compute_pose(bones: Array, deltas_rad: Dictionary, offsets: Dictionary = {}) -> Dictionary:
	var rest := rest_abs_map(bones)
	var byid: Dictionary = {}
	for b in bones:
		byid[str(b.id)] = b
	var out: Dictionary = {}
	for id in topo_ids(bones):
		var b: Dictionary = byid[id]
		var p := str(b.get("parent", ""))
		var r: Transform2D = rest[id]
		var local: Transform2D = ((rest[p] as Transform2D).affine_inverse() * r) if p != "" and rest.has(p) else r
		if offsets.has(id):
			local = local * Transform2D(0.0, offsets[id])
		local = local * Transform2D(float(deltas_rad.get(id, 0.0)), Vector2.ZERO)
		out[id] = (out[p] * local) if p != "" and out.has(p) else local
	return out


static func bone_tip(mat: Transform2D, length: float) -> Vector2:
	return mat * Vector2(length, 0.0)


## 线性混合蒙皮，世界/画布坐标。不依赖 Polygon2D.bones 或 Skeleton2D 求值。
static func skin_vertices(verts: PackedVector2Array, weights: Dictionary, posed: Dictionary, rest_abs: Dictionary) -> PackedVector2Array:
	var out := PackedVector2Array(); out.resize(verts.size())
	var skin: Dictionary = {}
	for bid in posed.keys():
		if rest_abs.has(bid):
			skin[bid] = posed[bid] * (rest_abs[bid] as Transform2D).affine_inverse()
	var channels: Array = []
	for bid in weights.keys():
		if skin.has(bid):
			channels.append([skin[bid], weights[bid]])
	for i in verts.size():
		var p: Vector2 = verts[i]
		var acc := Vector2.ZERO
		var any := false
		for ch in channels:
			var arr: PackedFloat32Array = ch[1]
			if i >= arr.size():
				continue
			var w := arr[i]
			if w <= 0.00001:
				continue
			acc += w * ((ch[0] as Transform2D) * p)
			any = true
		out[i] = acc if any else p
	return out


static func cubic(p0: float, p1: float, p2: float, p3: float, u: float) -> float:
	var v := 1.0 - u
	return v * v * v * p0 + 3.0 * v * v * u * p1 + 3.0 * v * u * u * p2 + u * u * u * p3


static func sample_keys(keys: Array, time: float):
	if keys.is_empty():
		return null
	if time <= float(keys[0].time):
		return keys[0].value
	if time >= float(keys[keys.size() - 1].time):
		return keys[keys.size() - 1].value
	for i in keys.size() - 1:
		var k0: Dictionary = keys[i]
		var k1: Dictionary = keys[i + 1]
		var t0 := float(k0.time)
		var t1 := float(k1.time)
		if time < t0 or time > t1:
			continue
		if t1 - t0 < EPS:
			return k1.value
		var f := (time - t0) / (t1 - t0)
		var interp := str(k0.get("interp", "linear"))
		if interp == "stepped":
			return k0.value
		var v0 = k0.value
		var v1 = k1.value
		var scalar: bool = typeof(v0) != TYPE_ARRAY and typeof(v0) != TYPE_DICTIONARY and typeof(v1) != TYPE_ARRAY and typeof(v1) != TYPE_DICTIONARY
		if interp == "bezier" and scalar:
			var o = k0.get("out_handle", [0.33, 0.0])
			var ih = k1.get("in_handle", [-0.33, 0.0])
			var ox := clampf(float(o[0]), 0.0, 1.0)
			var ix := clampf(1.0 + float(ih[0]), 0.0, 1.0)
			var y0 := float(v0); var y3 := float(v1)
			var y1 := y0 + float(o[1]); var y2 := y3 + float(ih[1])
			var lo := 0.0; var hi := 1.0
			for _j in 24:
				var mid := (lo + hi) * 0.5
				if cubic(0.0, ox, ix, 1.0, mid) < f:
					lo = mid
				else:
					hi = mid
			return cubic(y0, y1, y2, y3, (lo + hi) * 0.5)
		if typeof(v0) == TYPE_ARRAY and typeof(v1) == TYPE_ARRAY:
			var out: Array = []
			for j in mini(v0.size(), v1.size()):
				out.append(lerpf(float(v0[j]), float(v1[j]), f))
			return out
		if typeof(v0) == TYPE_BOOL or typeof(v1) == TYPE_BOOL:
			return v0 if f < 1.0 else v1
		if scalar:
			return lerpf(float(v0), float(v1), f)
		return v1 if interp == "stepped" else v0
	return keys[keys.size() - 1].value


# ===========================================================================
# 初始化
# ===========================================================================

func _script_dir() -> String:
	var scr = get_script()
	if scr != null and str(scr.resource_path) != "":
		var base := str(scr.resource_path).get_base_dir()
		if base != "" and DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(base)):
			return base
	return "res://"


func _ready() -> void:
	if not _initialized:
		_initialize_solver()
	if autoplay != "":
		play_animation(autoplay)


## 可由宿主在添加到场景前指定数据（编辑器预览复用同一个求解器）。
func load_runtime_data(data: Dictionary) -> void:
	_data = data.duplicate(true)
	_initialized = false
	if is_inside_tree():
		_initialize_solver()


func _initialize_solver() -> void:
	if _initialized:
		return
	_data = _data if not _data.is_empty() else _read_data_file()
	_animations.clear(); _constraints.clear(); _state_machines.clear(); _layers.clear(); _layer_nodes.clear()
	_skin_entries.clear(); _active_skin = ""
	_base_layers = _data.get("layers", []).duplicate(true)
	for sk in _data.get("skins", []):
		if typeof(sk) == TYPE_DICTIONARY:
			var skid := str(sk.get("id", ""))
			if skid != "":
				_skin_entries[skid] = {"id": skid, "name": str(sk.get("name", skid)), "slots": (sk.get("slots", {}) as Dictionary).duplicate(true)}
	_topo = topo_ids(_data.get("bones", []))
	_rest_abs = rest_abs_map(_data.get("bones", []))
	_local_rest.clear(); _parent.clear()
	for b in _data.get("bones", []):
		var id := str(b.id); var p := str(b.get("parent", ""))
		_parent[id] = p
		_rest_inv[id] = (_rest_abs[id] as Transform2D).affine_inverse()
		_local_rest[id] = ((_rest_abs[p] as Transform2D).affine_inverse() * (_rest_abs[id] as Transform2D)) if p != "" and _rest_abs.has(p) else _rest_abs[id]
	_animations = {}
	for an in _data.get("animations", []):
		_animations[str(an.get("name", ""))] = an
	_constraints = _data.get("constraints", []).duplicate(true)
	_state_machines = _data.get("state_machines", []).duplicate(true)
	for tr in _data.get("root_tracks", []):
		pass
	_init_states()
	_build_visuals()
	_manual.clear(); reset_physics()
	current_animation = ""; current_time = 0.0; is_playing = false
	accumulator = 0.0; tick_count = 0
	_cur_mats = _compute_command_pose()
	_prev_mats = _cur_mats.duplicate()
	_render_mats = _cur_mats.duplicate()
	_initialized = true
	_apply_visuals(_render_mats)


func _read_data_file() -> Dictionary:
	var base := _script_dir()
	var p := base.path_join("rig_data.json") if base != "res://" else "res://rig_data.json"
	if not FileAccess.file_exists(p):
		p = "res://rig_data.json"
	if not FileAccess.file_exists(p):
		push_warning("骨骼工坊运行时：找不到 rig_data.json")
		return {}
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(p))
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("骨骼工坊运行时：rig_data.json 解析失败")
		return {}
	return parsed


func _build_visuals() -> void:
	# 清理并重建显示节点。数据中的 textures 路径相对工程根。
	for c in get_children():
		if c is Polygon2D or c is Bone2D or c is Skeleton2D:
			c.queue_free()
	_layers = _base_layers.duplicate(true)
	_layer_nodes.clear()
	for lid in _layers:
		var ld: Dictionary = lid
		var poly := Polygon2D.new()
		poly.name = "Poly_" + str(ld.get("id", str(_layer_nodes.size())))
		poly.texture = load(str(ld.get("texture", ""))) as Texture2D
		poly.visible = bool(ld.get("visible", true))
		var mc: Array = ld.get("modulate", [1, 1, 1, 1])
		poly.modulate = Color(float(mc[0]), float(mc[1]), float(mc[2]), float(mc[3]))
		_assign_layer_geometry(poly, ld)
		poly.texture_repeat = CanvasItem.TEXTURE_REPEAT_DISABLED
		add_child(poly)
		_layer_nodes.append(poly)


func _assign_layer_geometry(poly: Polygon2D, ld: Dictionary) -> void:
	var pv := PackedVector2Array()
	for p in ld.get("vertices", []):
		pv.append(Vector2(float(p[0]), float(p[1])))
	poly.polygon = pv
	# rig_data 的 UV 是 0..1 归一化坐标；Polygon2D.uv 按贴图像素寻址。
	# 兼容旧数据里已是像素坐标的情况，并让换肤后的替换贴图按自身分辨率换算。
	var raw_uvs: Array = ld.get("uvs", [])
	var normalized := true
	for u in raw_uvs:
		if absf(float(u[0])) > 1.5 or absf(float(u[1])) > 1.5:
			normalized = false
			break
	var tex_size := Vector2(1024.0, 1024.0)
	if poly.texture != null:
		var ts: Vector2 = poly.texture.get_size()
		if ts.x > 0.0 and ts.y > 0.0:
			tex_size = ts
	var uvs := PackedVector2Array()
	for u in raw_uvs:
		if normalized:
			uvs.append(Vector2(float(u[0]) * tex_size.x, float(u[1]) * tex_size.y))
		else:
			uvs.append(Vector2(float(u[0]), float(u[1])))
	poly.uv = uvs
	var polys: Array = []
	for tri in ld.get("triangles", []):
		polys.append(PackedInt32Array(tri))
	poly.polygons = polys


# ===========================================================================
# 外观套装（换肤）：按槽位切换整套已有附件，纹理/UV/三角/权重一起替换
# ===========================================================================

func get_skin_names() -> Array:
	var out: Array = []
	for skid in _skin_entries.keys():
		out.append(str(_skin_entries[skid].name))
	return out


func get_skin() -> String:
	if _active_skin == "" or not _skin_entries.has(_active_skin):
		return ""
	return str(_skin_entries[_active_skin].name)


## 参数可为导出数据里的 skin id 或显示名称。未覆盖的槽位保留基础外观。
func set_skin(skin_id_or_name: String) -> bool:
	var found := ""
	for skid in _skin_entries.keys():
		if str(skid) == skin_id_or_name or str(_skin_entries[skid].name) == skin_id_or_name:
			found = str(skid)
			break
	if found == "":
		return false
	var entry: Dictionary = _skin_entries[found]
	var mapping: Dictionary = entry.get("slots", {})
	for li in _base_layers.size():
		var base: Dictionary = _base_layers[li]
		var active: Dictionary = base.duplicate(true)
		var sid := str(base.get("slot_id", ""))
		if mapping.has(sid) and typeof(mapping[sid]) == TYPE_DICTIONARY:
			var variant: Dictionary = mapping[sid]
			for key in ["texture", "vertices", "uvs", "triangles", "weights", "deform_source", "attachment_id"]:
				if variant.has(key):
					active[key] = variant[key].duplicate(true) if (variant[key] is Array or variant[key] is Dictionary) else variant[key]
			if li < _layer_nodes.size():
				var poly: Polygon2D = _layer_nodes[li]
				poly.texture = load(str(active.get("texture", ""))) as Texture2D
				_assign_layer_geometry(poly, active)
		elif li < _layer_nodes.size():
			# 切回基础几何，避免从一套换到另一套时残留上一套的纹理。
			var poly0: Polygon2D = _layer_nodes[li]
			poly0.texture = load(str(active.get("texture", ""))) as Texture2D
			_assign_layer_geometry(poly0, active)
		_layers[li] = active
	_active_skin = found
	if _initialized:
		_apply_visuals(_render_mats)
	return true


# ===========================================================================
# 状态机：轻量、可序列化（idle/run/… + 可选的动画名、trigger→目标状态）
# ===========================================================================

func _init_states() -> void:
	_state_values.clear(); _active_state.clear(); _triggers.clear()
	for sm in _state_machines:
		var smid := str(sm.get("id", "default"))
		_state_values[smid] = {"current": str(sm.get("initial", "")), "time": 0.0}
		_active_state[smid] = _state_values[smid].current
		for tr in sm.get("transitions", []):
			_triggers.append({"sm": smid, "from": str(tr.get("from", "*")), "trigger": str(tr.get("trigger", "")), "to": str(tr.get("to", "")), "when": str(tr.get("when", ""))})
	# 首个状态机负责驱动动画（若状态定义中带 animation）。
	var first := _first_sm()
	if not first.is_empty():
		_apply_state_animation()


func _first_sm() -> Dictionary:
	return _state_machines[0] if not _state_machines.is_empty() and typeof(_state_machines[0]) == TYPE_DICTIONARY else {}


func _state_def(sm: Dictionary, state_name: String) -> Dictionary:
	for st in sm.get("states", []):
		if str(st.get("name", "")) == state_name:
			return st
	return {}


func _apply_state_animation() -> void:
	var sm := _first_sm(); if sm.is_empty():
		return
	var cur := str(_state_values[str(sm.get("id", "default"))].current)
	var st := _state_def(sm, cur)
	if st.has("animation") and str(st.animation) != "":
		play_animation(str(st.animation))


func set_state(sm_id: String, state_name: String, restart: bool = true) -> void:
	if not _state_values.has(sm_id):
		push_warning("状态机不存在：" + sm_id); return
	_state_values[sm_id].current = state_name
	if restart:
		_state_values[sm_id].time = 0.0
	_active_state[sm_id] = state_name
	for sm in _state_machines:
		if str(sm.get("id", "")) == sm_id:
			var st := _state_def(sm, state_name)
			if st.has("animation") and str(st.animation) != "":
				play_animation(str(st.animation))
			break
	state_changed.emit(state_name)


func trigger(name: String) -> bool:
	var fired := false
	for item in _triggers:
		if str(item.trigger) != name:
			continue
		var sm := {}
		for s in _state_machines:
			if str(s.get("id", "")) == str(item.sm):
				sm = s; break
		if sm.is_empty():
			continue
		var cur := str(_state_values[str(item.sm)].current)
		if str(item.from) != "*" and str(item.from) != cur:
			continue
		var st := _state_def(sm, str(item.to))
		var cond = item.get("when", st.get("when", ""))
		if cond is String and str(cond) != "":
			# 条件由宿主通过 set_condition 预置；空表示放行。
			if not bool(_conditions.get(str(cond), false)):
				continue
		trigger_fired.emit(name)
		set_state(str(item.sm), str(item.to), true)
		fired = true
	return fired

var _conditions: Dictionary = {}


func set_condition(name: String, value: bool) -> void:
	_conditions[name] = value


func get_state(sm_id: String = "") -> String:
	if sm_id == "":
		var sm := _first_sm()
		sm_id = str(sm.get("id", "default")) if not sm.is_empty() else ""
	return str(_state_values.get(sm_id, {}).get("current", ""))


# ===========================================================================
# 姿态 / 动画 API
# ===========================================================================

func _id_for(bone_or_name: String) -> String:
	if _rest_abs.has(bone_or_name):
		return bone_or_name
	for b in _data.get("bones", []):
		if str(b.get("name", "")) == bone_or_name:
			return str(b.get("id", ""))
	return ""


func get_bone_ids() -> Array:
	return _rest_abs.keys()


func get_bone_transform(bone_or_name: String) -> Transform2D:
	var id := _id_for(bone_or_name)
	return _render_mats.get(id, Transform2D.IDENTITY) as Transform2D


func get_pose_transforms() -> Dictionary:
	return _render_mats.duplicate()


func get_animation_names() -> Array:
	return _animations.keys()


func set_pose(bone_or_name: String, degrees: float) -> void:
	var id := _id_for(bone_or_name)
	if id == "":
		push_warning("骨骼不存在：" + bone_or_name); return
	if not is_playing:
		current_animation = ""
	_manual[id] = deg_to_rad(degrees)
	_refresh_immediate()


func set_pose_map(degrees_by_bone: Dictionary) -> void:
	is_playing = false; current_animation = ""; current_time = 0.0; _manual.clear()
	for key in degrees_by_bone.keys():
		var id := _id_for(str(key))
		if id != "":
			_manual[id] = deg_to_rad(float(degrees_by_bone[key]))
	reset_physics()
	_refresh_immediate()


func reset_pose() -> void:
	is_playing = false; current_animation = ""; current_time = 0.0
	_manual.clear(); _spring_offset.clear(); _spring_velocity.clear(); _spring_prev_pos.clear(); _spring_prev_vel.clear()
	accumulator = 0.0
	_refresh_immediate()


func play_animation(anim_name: String) -> bool:
	if not _animations.has(anim_name):
		push_warning("动作不存在：" + anim_name); return false
	current_animation = anim_name; current_time = 0.0; is_playing = true
	accumulator = 0.0; _manual.clear(); reset_physics()
	# 首个显示帧就是 0 秒姿态；固定步仍从 0 开始，不会跳过事件。
	_prev_mats = _compute_command_pose()
	_cur_mats = _prev_mats.duplicate()
	_render_mats = _cur_mats.duplicate()
	_apply_visuals(_render_mats)
	return true


func stop_animation(keep_pose: bool = false) -> void:
	is_playing = false
	if not keep_pose:
		_manual.clear(); current_animation = ""; current_time = 0.0; accumulator = 0.0; reset_physics()
	_refresh_immediate()


func seek_animation(seconds: float) -> void:
	if current_animation == "":
		return
	var anim: Dictionary = _animations[current_animation]
	var dur := maxf(0.001, float(anim.get("duration", 1.0)))
	current_time = clampf(seconds, 0.0, dur)
	_manual.clear(); reset_physics(); accumulator = 0.0
	_refresh_immediate()


func set_pose_translation(bone_or_name: String, offset: Vector2) -> void:
	# 可选位移预览（不导出为关键帧）；默认零。保存为每骨偏移。
	var id := _id_for(bone_or_name)
	if id == "":
		return
	_manual_offsets[id] = offset
	_refresh_immediate()

var _manual_offsets: Dictionary = {}


func _sample_deltas() -> Dictionary:
	var out: Dictionary = {}
	if current_animation != "" and _animations.has(current_animation):
		var anim: Dictionary = _animations[current_animation]
		for tr in anim.get("tracks", []):
			var typ := str(tr.get("type", "rotation"))
			if typ not in ["rotation", "rotate"]:
				continue
			var id := str(tr.get("bone_id", ""))
			if not _rest_abs.has(id):
				continue
			var val = sample_keys(tr.get("keys", []), current_time)
			if val != null:
				# 轨道关键帧/曲线值以「度」保存；compute_pose、IK、弹簧与手调统一用弧度。
				out[id] = float(out.get(id, 0.0)) + deg_to_rad(float(val))
	for id in _manual.keys():
		out[id] = float(out.get(id, 0.0)) + float(_manual[id])
	return out


## 动画 position 轨（局部偏移，[x,y] 或 Vector2）→ 每骨向量；供根位移/DragonBones 导入动作使用。
func _sample_animation_offsets() -> Dictionary:
	var out: Dictionary = {}
	if current_animation == "" or not _animations.has(current_animation):
		return out
	var anim: Dictionary = _animations[current_animation]
	for tr in anim.get("tracks", []):
		var typ := str(tr.get("type", "rotation"))
		if typ not in ["position", "translate"]:
			continue
		var id := str(tr.get("bone_id", ""))
		if not _rest_abs.has(id):
			continue
		var val = sample_keys(tr.get("keys", []), current_time)
		var vec := Vector2.ZERO
		if typeof(val) == TYPE_VECTOR2:
			vec = val
		elif typeof(val) == TYPE_ARRAY and (val as Array).size() >= 2:
			vec = Vector2(float(val[0]), float(val[1]))
		else:
			continue
		out[id] = Vector2(out.get(id, Vector2.ZERO)) + vec
	return out


## 动画位移与宿主手动位移叠加；现有 compute_pose 的 offsets 约定保持不变。
func _combined_offsets() -> Dictionary:
	var out: Dictionary = _sample_animation_offsets()
	for id in _manual_offsets.keys():
		out[id] = Vector2(out.get(id, Vector2.ZERO)) + (_manual_offsets[id] as Vector2)
	return out


func _solve_ik_on(deltas: Dictionary) -> Dictionary:
	var result: Dictionary = deltas.duplicate(true)
	for c in _constraints:
		if str(c.get("type", "")) != "ik" or not bool(c.get("enabled", true)):
			continue
		if not bool(_cond_ok(c.get("when", ""))):
			continue
		var end_id := str(c.get("bone_id", ""))
		if not _rest_abs.has(end_id):
			continue
		var chain: Array = []; var cur := end_id
		var chain_len := maxi(1, int(c.get("chain_length", 2)))
		for _i in chain_len:
			if cur == "" or not _rest_abs.has(cur):
				break
			chain.append(cur); cur = str(_parent.get(cur, ""))
		if chain.is_empty():
			continue
		var target: Vector2
		var tb := str(c.get("target_bone", ""))
		if tb != "" and _rest_abs.has(tb):
			target = get_bone_transform(tb).origin
		else:
			target = _to_vec2(c.get("target", [0, 0]))
		var mix := clampf(float(c.get("mix", 1.0)), 0.0, 1.0)
		var iterations := clampi(int(c.get("iterations", 12)), 1, 80)
		for _it in iterations:
			for id in chain:
				# 每调整一节立刻前向重算：后续关节必须基于已更新后的末端位置。
				var mats := compute_pose(_data.get("bones", []), _with_springs(result), _combined_offsets())
				var origin: Vector2 = mats[id].origin
				var end_m: Transform2D = mats[end_id]
				var tip: Vector2 = end_m.origin + end_m.basis_xform(_bone_length(end_id) * Vector2.RIGHT)
				var a := (tip - origin).angle()
				var b := (target - origin).angle()
				result[id] = float(result.get(id, 0.0)) + wrapf(b - a, -PI, PI) * mix
			var check_m: Transform2D = compute_pose(_data.get("bones", []), _with_springs(result), _combined_offsets())[end_id]
			var chk_tip: Vector2 = check_m.origin + check_m.basis_xform(_bone_length(end_id) * Vector2.RIGHT)
			if chk_tip.distance_to(target) < 0.05:
				break
	return result


func _cond_ok(cond) -> bool:
	if not cond is String or str(cond) == "":
		return true
	return bool(_conditions.get(str(cond), false))


func _with_springs(base: Dictionary) -> Dictionary:
	var d: Dictionary = base.duplicate(true)
	for id in _spring_offset.keys():
		d[id] = float(d.get(id, 0.0)) + float(_spring_offset[id])
	return d


func _bone_length(id: String) -> float:
	for b in _data.get("bones", []):
		if str(b.id) == id:
			return maxf(0.5, float(b.get("length", 40.0)))
	return 40.0


func _compute_command_pose() -> Dictionary:
	var base := _solve_ik_on(_sample_deltas())
	return compute_pose(_data.get("bones", []), _with_springs(base), _combined_offsets())


func _refresh_immediate() -> void:
	if not _initialized:
		return
	_prev_mats = _compute_command_pose()
	_cur_mats = _prev_mats.duplicate()
	_render_mats = _cur_mats.duplicate()
	_apply_visuals(_render_mats)


func apply_ik() -> void:
	if not _initialized:
		return
	_refresh_immediate()


# ===========================================================================
# 约束：IK / 弹簧
# ===========================================================================

func get_ik_constraints() -> Array:
	return _constraints.filter(func(c): return str(c.get("type", "")) == "ik")


func set_ik_target(bone_or_name: String, target: Vector2) -> void:
	var id := _id_for(bone_or_name)
	for c in _constraints:
		if str(c.get("type", "")) == "ik" and str(c.get("bone_id", "")) == id:
			c["target_bone"] = ""; c["target"] = [target.x, target.y]; c["enabled"] = true
	_refresh_immediate()


func set_ik_enabled(bone_or_name: String, enabled: bool) -> void:
	var id := _id_for(bone_or_name)
	for c in _constraints:
		if str(c.get("bone_id", "")) == id:
			c["enabled"] = enabled
	_refresh_immediate()


func get_physics_offset_degrees(bone_or_name: String) -> float:
	return rad_to_deg(float(_spring_offset.get(_id_for(bone_or_name), 0.0)))


## 最近一次固定步求解时，该弹簧骨是否触发了地面碰撞（验收/反馈用，不是持久动画状态）。
func is_physics_in_contact(bone_or_name: String) -> bool:
	return bool(_physics_contacts.get(_id_for(bone_or_name), false))


func set_physics_enabled(bone_or_name: String, enabled: bool) -> void:
	var id := _id_for(bone_or_name)
	for c in _constraints:
		if str(c.get("type", "")) == "spring" and str(c.get("bone_id", "")) == id:
			c["enabled"] = enabled
			_spring_offset.erase(id); _spring_velocity.erase(id); _spring_prev_pos.erase(id); _spring_prev_vel.erase(id)
	_refresh_immediate()


func set_constraint_enabled(bone_or_name: String, enabled: bool) -> void:
	for c in _constraints:
		if str(c.get("bone_id", "")) == _id_for(bone_or_name):
			c["enabled"] = enabled
	_refresh_immediate()


func reset_physics() -> void:
	_spring_offset.clear(); _spring_velocity.clear(); _spring_prev_pos.clear(); _spring_prev_vel.clear()
	_physics_contacts.clear()


func _physics_tick(base_deltas: Dictionary, dt: float) -> void:
	# 与旧版同样的阻尼角弹簧 + 重力力矩 + 枢轴加速度惯性；但输入是固定 dt，
	# 并以纯求解姿态读取父链枢轴/方向，完全不修改 Bone2D。
	_physics_contacts.clear()
	for c in _constraints:
		if str(c.get("type", "")) != "spring" or not bool(c.get("enabled", true)) or not _cond_ok(c.get("when", "")):
			continue
		var id := str(c.get("bone_id", ""))
		if not _rest_abs.has(id):
			continue
		var length := maxf(4.0, _bone_length(id))
		var saved_q := float(_spring_offset.get(id, 0.0))
		_spring_offset[id] = 0.0
		var mats := compute_pose(_data.get("bones", []), _with_springs(base_deltas), _combined_offsets())
		_spring_offset[id] = saved_q
		if not mats.has(id):
			continue
		var mat: Transform2D = mats[id]
		var base_rot := mat.get_rotation()
		var pos: Vector2 = mat.origin
		var prev_pos: Vector2 = _spring_prev_pos.get(id, pos)
		var vel := (pos - prev_pos) / dt
		var prev_vel: Vector2 = _spring_prev_vel.get(id, Vector2.ZERO)
		var acc := ((vel - prev_vel) / dt).limit_length(12000.0)
		_spring_prev_pos[id] = pos; _spring_prev_vel[id] = vel
		var q := saved_q; var w := float(_spring_velocity.get(id, 0.0))
		var stiffness := clampf(float(c.get("stiffness", 14.0)), 1.0, 120.0)
		var damping := clampf(float(c.get("damping", 4.0)), 0.0, 40.0)
		var gravity := clampf(float(c.get("gravity", 0.25)), 0.0, 1.0)
		var inertia := clampf(float(c.get("inertia", 0.7)), 0.0, 3.0)
		var limit := deg_to_rad(clampf(float(c.get("limit", 32.0)), 1.0, 120.0))
		var ground_on := bool(c.get("ground_collision", false))
		var ground_y := float(c.get("ground_y", 0.0))
		var restitution := clampf(float(c.get("restitution", 0.0)), 0.0, 0.8)
		var hit_count := 0
		var gravity_target := wrapf(PI * 0.5 - base_rot, -PI, PI) * gravity
		var r := Vector2.from_angle(base_rot) * length
		var inertia_acc := clampf((r.y * acc.x - r.x * acc.y) / (length * length), -120.0, 120.0) * inertia
		# 固定步本身已是 ≤ 1/60；仍用 ≤8ms 稳定内步，结果不依赖渲染帧率。
		var substeps := maxi(1, int(ceil(dt / 0.008)))
		var h := dt / float(substeps)
		for _s in substeps:
			var a := stiffness * (gravity_target - q) - damping * w + inertia_acc
			w = clampf(w + a * h, -90.0, 90.0)
			q += w * h
			if q > limit:
				q = limit; w = minf(w, 0.0)
			elif q < -limit:
				q = -limit; w = maxf(w, 0.0)
			# 可选地面碰撞：只约束“骨末端点不可穿过 rig 本地水平线 y=ground_y”。
			# 这是弹簧摆幅的附加限制，不是通用刚体/网格碰撞；默认关闭保持旧行为。
			if ground_on and length > 0.0001:
				var k_ground := (ground_y - pos.y) / length
				if k_ground > -1.0 and k_ground < 1.0:
					var theta := base_rot + q
					if sin(theta) > k_ground:
						var boundary := asin(k_ground)
						var span := PI - 2.0 * boundary
						var d_inside := wrapf(theta - boundary, 0.0, TAU)
						if d_inside > 0.0 and d_inside < span:
							# 投影到离当前角度最近的允许边界；保持 theta 原来的 2π 分支。
							if d_inside <= span - d_inside:
								theta -= d_inside
							else:
								theta += span - d_inside
							q = theta - base_rot
							# 仅在朝地面方向运动时移除/反转法向速度，避免把回弹卡住。
							if cos(theta) * w > 0.0:
								w = -w * restitution
							hit_count += 1
				# k_ground <= -1：枢轴太接近/低于地面，整个可达圆弧都穿地，视为素材/地面设置无解，
				# 不强行吸到端点；k_ground >= 1：可达范围碰不到地面。
		_spring_offset[id] = q; _spring_velocity[id] = w
		_physics_contacts[id] = hit_count > 0


# ===========================================================================
# 固定步长主循环
# ===========================================================================

func _needs_tick() -> bool:
	if is_playing:
		return true
	for c in _constraints:
		if str(c.get("type", "")) == "spring" and bool(c.get("enabled", true)):
			return true
	return false


func _process(delta: float) -> void:
	if not _initialized:
		return
	var dt_scaled := maxf(0.0, delta) * maxf(0.0001, time_scale)
	accumulator += dt_scaled
	var step := 1.0 / maxf(1.0, fixed_hz)
	if not _needs_tick():
		accumulator = 0.0
		return
	var guard := 0
	while accumulator + EPS >= step and guard < 240:
		_step_fixed_once(step)
		accumulator -= step
		guard += 1
	if accumulator < 0.0:
		accumulator = 0.0
	# 渲染插值：不增加物理步，不触发事件。暂停时可关闭 interpolation 以精确帧。
	var alpha := clampf(accumulator / step, 0.0, 1.0) if interpolation else 1.0
	_render_mats.clear()
	for id in _cur_mats.keys():
		var a: Transform2D = _prev_mats.get(id, _cur_mats[id])
		var b: Transform2D = _cur_mats[id]
		var rot := lerp_angle(a.get_rotation(), b.get_rotation(), alpha)
		_render_mats[id] = Transform2D(rot, a.origin.lerp(b.origin, alpha))
	_apply_visuals(_render_mats)


## 单独推进一个精确的固定步（测试/回放/需要确定性的宿主）。不会调用渲染插值。
func _step_fixed_once(step: float) -> void:
	_prev_mats = _cur_mats.duplicate()
	tick_count += 1
	# 1) 输入/状态机时间推进（状态机只累计时间，trigger 由宿主触发）
	for smid in _state_values.keys():
		_state_values[smid].time = float(_state_values[smid].time) + step
	_advance_animation_time(step)
	# 2) 采样动画+手动覆盖 → IK 求解命令姿态
	var base := _solve_ik_on(_sample_deltas())
	# 3) 物理在命令姿态上叠加次级弹簧（固定 dt，不使用渲染 delta）
	_physics_tick(base, step)
	# 4) 最终 LBS 顶点在 _apply_visuals 中完成
	_cur_mats = compute_pose(_data.get("bones", []), _with_springs(base), _combined_offsets())
	_render_mats = _cur_mats.duplicate()
	_apply_visuals(_render_mats)
	if _recording:
		_snapshots_recording.append(_snapshot_internal())
	if _frozen_finished != "":
		var fin := _frozen_finished; _frozen_finished = ""
		animation_finished.emit(fin)


func step_fixed(steps: int = 1) -> void:
	for _i in maxi(0, steps):
		_step_fixed_once(1.0 / maxf(1.0, fixed_hz))
	accumulator = 0.0


func _advance_animation_time(dt: float) -> void:
	if not is_playing or current_animation == "" or not _animations.has(current_animation):
		return
	var anim: Dictionary = _animations[current_animation]
	var dur := maxf(0.001, float(anim.get("duration", 1.0)))
	var prev := current_time
	var now := prev + dt
	var looped := bool(anim.get("loop", true))
	if now >= dur:
		if looped:
			_emit_events(anim, prev, dur, false)
			now = fmod(now, dur)
			_emit_events(anim, 0.0, now, true)
			current_time = now
		else:
			_emit_events(anim, prev, dur, true)
			current_time = dur; is_playing = false
			_frozen_finished = current_animation
	else:
		_emit_events(anim, prev, now, false)
		current_time = now


func _emit_events(anim: Dictionary, from_time: float, to_time: float, include_start: bool = false) -> void:
	const EV_EPS := 0.00002
	for ev in anim.get("events", []):
		var et := float(ev.get("time", 0.0))
		var after_start := et > from_time + EV_EPS or (include_start and et >= from_time - EV_EPS)
		if after_start and et <= to_time + EV_EPS:
			var ename := str(ev.get("name", ""))
			var data := str(ev.get("data", ""))
			if bool(ev.get("emit_signal", true)):
				animation_event.emit(ename, data)
			# 可选：事件直接触发状态机。
			if bool(ev.get("trigger", false)):
				trigger(ename)


func _apply_visuals(mats: Dictionary) -> void:
	var verts_by_layer: Array = []
	for li in _layers.size():
		var ld: Dictionary = _layers[li]
		if li >= _layer_nodes.size():
			continue
		var poly: Polygon2D = _layer_nodes[li]
		if not poly.visible:
			continue
		var base := PackedVector2Array()
		for p in ld.get("vertices", []):
			base.append(Vector2(float(p[0]), float(p[1])))
		var wts: Dictionary = {}
		for bid in ld.get("weights", {}).keys():
			var arr := PackedFloat32Array()
			for w in ld.weights[bid]:
				arr.append(float(w))
			wts[str(bid)] = arr
		var out := skin_vertices(base, wts, mats, _rest_abs)
		poly.polygon = out
		verts_by_layer.append(out)
	_last_rendered_vertices = verts_by_layer

var _last_rendered_vertices: Array = []


func _draw() -> void:
	if draw_background and _data.has("canvas"):
		var cv = _data.canvas
		draw_rect(Rect2(Vector2.ZERO, Vector2(float(cv[0]), float(cv[1]))), background, true)


# ===========================================================================
# 可序列化状态 / 快照 / 示范级确定性回放
# ===========================================================================

func _vec_dict_to_json(d: Dictionary) -> Dictionary:
	var o := {}
	for k in d.keys():
		var v = d[k]
		if v is Vector2:
			o[k] = [v.x, v.y]
		else:
			o[k] = v
	return o


func _vec_dict_from_json(d: Dictionary) -> Dictionary:
	var o := {}
	for k in d.keys():
		var v = d[k]
		if v is Array and v.size() >= 2:
			o[k] = Vector2(float(v[0]), float(v[1]))
		else:
			o[k] = v
	return o


func _snapshot_internal() -> Dictionary:
	return {
		"solver_version": SOLVER_VERSION, "tick": tick_count,
		"current_animation": current_animation, "current_time": current_time, "is_playing": is_playing,
		"manual": _manual.duplicate(true), "manual_offsets": _vec_dict_to_json(_manual_offsets),
		"spring_offset": _spring_offset.duplicate(true), "spring_velocity": _spring_velocity.duplicate(true),
		"spring_prev_pos": _vec_dict_to_json(_spring_prev_pos), "spring_prev_vel": _vec_dict_to_json(_spring_prev_vel),
		"constraints": _constraints.duplicate(true), "states": _state_values.duplicate(true),
		"conditions": _conditions.duplicate(true), "root_position": [position.x, position.y], "root_rotation": rotation,
	}


## 保存固定步边界上的完整状态（可 JSON.stringify 后落盘）。
func save_state() -> Dictionary:
	return _snapshot_internal()


func restore_state(snap: Dictionary, keep_accumulator: bool = false) -> bool:
	if snap.is_empty():
		return false
	tick_count = int(snap.get("tick", 0))
	current_animation = str(snap.get("current_animation", ""))
	current_time = float(snap.get("current_time", 0.0))
	is_playing = bool(snap.get("is_playing", false))
	_manual = snap.get("manual", {}).duplicate(true)
	_manual_offsets = _vec_dict_from_json(snap.get("manual_offsets", {}))
	for k in _spring_offset.keys():
		pass
	_spring_offset = snap.get("spring_offset", {}).duplicate(true)
	_spring_velocity = snap.get("spring_velocity", {}).duplicate(true)
	_spring_prev_pos = _vec_dict_from_json(snap.get("spring_prev_pos", {}))
	_spring_prev_vel = _vec_dict_from_json(snap.get("spring_prev_vel", {}))
	_constraints = snap.get("constraints", []).duplicate(true)
	_state_values = snap.get("states", {}).duplicate(true)
	_conditions = snap.get("conditions", {}).duplicate(true)
	var rp = snap.get("root_position", [0.0, 0.0])
	if rp is Array and rp.size() >= 2:
		position = Vector2(float(rp[0]), float(rp[1]))
	rotation = float(snap.get("root_rotation", 0.0))
	if not keep_accumulator:
		accumulator = 0.0
	_frozen_finished = ""
	_refresh_immediate_values_only()
	return true


func _refresh_immediate_values_only() -> void:
	_prev_mats = _compute_command_pose()
	_cur_mats = _prev_mats.duplicate()
	_render_mats = _cur_mats.duplicate()
	_apply_visuals(_render_mats)


func start_recording() -> void:
	_recording = true
	_snapshots_recording.clear()
	_snapshots_recording.append(_snapshot_internal())


func stop_recording() -> Array:
	_recording = false
	return _snapshots_recording.duplicate(true)


## 按固定步从初始状态重放；用于核对保存/恢复与导出求解确定性。
func replay_fixed(initial_state: Dictionary, steps: int) -> Array:
	var out: Array = []
	restore_state(initial_state)
	out.append(save_state())
	for _i in steps:
		_step_fixed_once(1.0 / maxf(1.0, fixed_hz))
		out.append(save_state())
	return out


func get_tick_count() -> int:
	return tick_count


func get_layer_count() -> int:
	return _layers.size()


func get_layer_node(index: int) -> Polygon2D:
	return _layer_nodes[index] if index >= 0 and index < _layer_nodes.size() else null


func get_render_vertices() -> Array:
	return _last_rendered_vertices


func get_state_snapshot() -> Dictionary:
	return save_state()


static func _to_vec2(v) -> Vector2:
	if typeof(v) == TYPE_VECTOR2:
		return v
	if typeof(v) == TYPE_ARRAY and v.size() >= 2:
		return Vector2(float(v[0]), float(v[1]))
	return Vector2.ZERO
