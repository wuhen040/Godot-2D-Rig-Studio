class_name RigDocument
extends RefCounted
## 骨骼工坊 v2 文档模型：槽位 / 多附件 / 参考全图 / 可弯曲网格 / 动画。
## 运行时资源（Image、Texture2D、PackedVector2Array）只在内存里，保存前转换为纯 JSON 数据。

const FORMAT := "骨骼工坊.rig"
const VERSION := 3
const RigTextureEdges = preload("res://scripts/rig_texture_edges.gd")
const SOFT_ROLES := {
	"cape": true, "torso": true, "neck": true,
	"upper_arm_R": true, "upper_arm_L": true, "forearm_R": true, "forearm_L": true,
	"thigh_R": true, "thigh_L": true, "shin_R": true, "shin_L": true,
	"foot_R": true, "foot_L": true,
}
## 肢体软蒙皮只允许“自身骨 + 父骨”，且仅在实际透明重叠的关节带内混合。
const BAND_SOFT_ROLES := {
	"upper_arm_R": true, "upper_arm_L": true, "forearm_R": true, "forearm_L": true,
	"thigh_R": true, "thigh_L": true, "shin_R": true, "shin_L": true,
	"foot_R": true, "foot_L": true,
}
## 自动关节带的边界过渡宽度（像素）。父权重在真实重叠区边界附近平滑衰减到 0，
## 避免 LBS 在相邻顶点权重突变导致 30° 即折叠；绝不把父权重扩到真实重叠之外。
const BAND_EDGE_TAPER := 46.0
const DEFORM_LABELS := {"auto": "自动（软硬混合）", "rigid": "刚性", "soft": "软网格", "chain": "均匀软链"}
const MATERIAL_LABELS := {"auto": "自动", "armor": "金属/硬甲（刚性）", "cloth": "布料/软甲（软）", "skin": "皮肤/发丝（软）", "accessory": "挂件（刚性）"}
const DEFAULT_SLOT_FALLOFF := {"radius": 14.0, "hardness": 0.35, "feather": 0.0}
const IDENTITY_ALIGNMENT := {"offset": [0.0, 0.0], "rotation": 0.0, "scale": [1.0, 1.0], "shear": 0.0}
const FIXED_HZ := 60.0

var project_name := "未命名"
var source_dir := ""
var base_dir := ""
var canvas_size := Vector2i(1024, 1024)
var assets: Dictionary = {}          # asset_id -> {id, name, file, image, texture, width, height}
var references: Array = []           # [{asset_id, visible, opacity, above}]
var slots: Array = []                # 槽位，按从后到前绘制
var bones: Array = []                # 层级骨骼（顺序不保证父先子后）
var constraints: Array = []
var skins: Array = []
var state_machines: Array = []
var animations: Array = []
var extension: Dictionary = {}
var load_warnings: Array = []
var _serial := 0


static func _smooth(t: float) -> float:
	var c := clampf(t, 0.0, 1.0)
	return c * c * (3.0 - 2.0 * c)


func _new_id(prefix: String) -> String:
	_serial += 1
	return "%s_%s_%d" % [prefix, str(Time.get_ticks_usec()), _serial]


func unique_bone_name(base: String, except_id: String = "") -> String:
	var candidate := base.strip_edges()
	if candidate == "":
		candidate = "新骨骼"
	var n := 2
	while true:
		var clash := false
		for b in bones:
			if b.id != except_id and b.name == candidate:
				clash = true
				break
		if not clash:
			return candidate
		candidate = "%s %d" % [base, n]
		n += 1
	return candidate


# ===========================================================================
# 查询
# ===========================================================================

func find_bone(id: String) -> Dictionary:
	for b in bones:
		if b.id == id:
			return b
	return {}


func find_bone_by_name(bone_name: String) -> Dictionary:
	for b in bones:
		if b.name == bone_name:
			return b
	return {}


func find_slot(id: String) -> Dictionary:
	for s in slots:
		if s.id == id:
			return s
	return {}


func find_asset(id: String) -> Dictionary:
	return assets.get(id, {})


func find_attachment(slot_id: String, att_id: String) -> Dictionary:
	var s := find_slot(slot_id)
	if s.is_empty():
		return {}
	for a in s.attachments:
		if a.id == att_id:
			return a
	return {}


func current_attachment(slot: Dictionary) -> Dictionary:
	if slot.is_empty() or slot.attachments.is_empty():
		return {}
	var cur: String = str(slot.get("current_attachment", ""))
	for a in slot.attachments:
		if a.id == cur:
			return a
	return slot.attachments[0]


func texture_of(asset_id: String) -> Texture2D:
	var a: Dictionary = assets.get(asset_id, {})
	return a.get("texture")


func image_of(asset_id: String) -> Image:
	var a: Dictionary = assets.get(asset_id, {})
	return a.get("image")


func topo_bones() -> Array:
	var out: Array = []
	var placed: Dictionary = {}
	var remaining: Array = bones.duplicate()
	var guard := 0
	while not remaining.is_empty() and guard < 512:
		guard += 1
		var next: Array = []
		var progress := false
		for b in remaining:
			if b.parent == "" or placed.has(b.parent):
				out.append(b)
				placed[b.id] = true
				progress = true
			else:
				next.append(b)
		remaining = next
		if not progress:
			# 损坏数据兜底：剩余骨按根节点展示，校验会报告环。
			for b in remaining:
				out.append(b)
			break
	return out


func bone_depth(bone_id: String) -> int:
	var depth := 0
	var cur := bone_id
	while depth < 128:
		var b := find_bone(cur)
		if b.is_empty() or b.parent == "":
			break
		cur = b.parent
		depth += 1
	return depth


# ===========================================================================
# 导入 / 迁移
# ===========================================================================

static func import_folder(dir_path: String) -> Dictionary:
	var legacy_result := RigProject.import_folder(dir_path)
	var legacy: RigProject = legacy_result.get("project")
	if legacy == null:
		return legacy_result
	var doc := from_legacy(legacy)
	# Full-character art is a non-exporting tracing reference, never a slot.
	for ref in legacy.reference_layers:
		var rl: RigProject.LayerData = ref
		var rid := doc.add_asset_image(rl.image, rl.filename, rl.source_path)
		doc.set_reference_asset(rid, false)
		# 模板原图只作为原型对照，默认不叠在可动角色上，避免“多重影”。
		if not doc.references.is_empty():
			doc.references[0]["visible"] = false
	return {"project": doc, "error": "", "skipped": legacy_result.get("skipped", []), "migrated": true}


static func create_blank(size: Vector2i = Vector2i(1024, 1024)) -> RigDocument:
	var doc := RigDocument.new()
	doc.canvas_size = size
	doc.project_name = "未命名"
	return doc


static func from_legacy(legacy: RigProject) -> RigDocument:
	var doc := RigDocument.new()
	doc.project_name = legacy.project_name
	doc.source_dir = legacy.source_dir
	doc.canvas_size = legacy.canvas_size
	var name_to_id: Dictionary = {}
	for item in legacy.bones:
		var lb: RigProject.BoneData = item
		var rec := {
			"id": doc._new_id("bone"), "name": lb.name, "parent": "", "origin": lb.origin,
			"angle": lb.angle, "length": lb.length,
		}
		doc.bones.append(rec)
		name_to_id[lb.name] = rec.id
	for i in legacy.bones.size():
		var lb2: RigProject.BoneData = legacy.bones[i]
		if lb2.parent != "" and name_to_id.has(lb2.parent):
			doc.bones[i]["parent"] = name_to_id[lb2.parent]
	for item in legacy.layers:
		var ll: RigProject.LayerData = item
		var img: Image = ll.image
		var asset_id := doc._new_id("asset")
		var tex := make_display_texture(img)
		doc.assets[asset_id] = {
			"id": asset_id, "name": ll.name + ".png", "file": "", "image": img,
			"texture": tex, "width": img.get_width(), "height": img.get_height(),
		}
		var slot_id := doc._new_id("slot")
		var att_id := doc._new_id("att")
		var target := str(RigProject.ROLE_BONE.get(ll.role, ""))
		if ll.role == "custom":
			target = ll.extra_bone
		doc.slots.append({
			"id": slot_id, "name": ll.name, "role": ll.role, "visible": ll.visible,
			"color": Color(1, 1, 1, 1), "current_attachment": att_id,
			"deform_mode": "auto", "soft_chain": [], "falloff": DEFAULT_SLOT_FALLOFF.duplicate(true),
			"material_hint": "auto",
			"attachments": [{
				"id": att_id, "name": ll.name, "asset_id": asset_id,
				"deform": "auto", "bone_id": name_to_id.get(target, ""),
				"mesh": {}, "source_role": ll.role, "weight_source": "auto", "weight_locks": [],
			}],
		})
	doc.rebuild_bindings()
	return doc


static func load_project(json_path: String) -> Dictionary:
	if not FileAccess.file_exists(json_path):
		return {"project": null, "error": "工程文件不存在：" + json_path}
	var text := FileAccess.get_file_as_string(json_path)
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return {"project": null, "error": "工程文件格式无效"}
	var d: Dictionary = parsed
	if str(d.get("format", "")) != FORMAT:
		return {"project": null, "error": "不是骨骼工坊工程文件"}
	var ver := int(d.get("version", 1))
	if ver <= 1:
		var old_result := RigProject.load_project(json_path)
		var lp: RigProject = old_result.get("project")
		if lp == null:
			return {"project": null, "error": str(old_result.get("error", "读取旧版工程失败"))}
		var migrated := from_legacy(lp)
		migrated.base_dir = json_path.get_base_dir()
		migrated.load_warnings.append("已从 v1 迁移为槽位/网格 v2；原文件未被修改，请另存。")
		return {"project": migrated, "error": "", "migrated_from_v1": true}
	if ver > VERSION:
		return {"project": null, "error": "工程由更新版本的骨骼工坊保存（v%d），当前仅支持 v%d。" % [ver, VERSION]}
	var doc := from_dict(d, json_path.get_base_dir(), null)
	if doc == null:
		return {"project": null, "error": "工程数据无法解析"}
	if not doc.load_warnings.is_empty():
		return {"project": doc, "error": "", "warnings": doc.load_warnings}
	return {"project": doc, "error": ""}


static func from_dict(d: Dictionary, dir: String = "", reuse: RigDocument = null) -> RigDocument:
	var doc := RigDocument.new()
	doc.project_name = str(d.get("name", "未命名"))
	doc.source_dir = str(d.get("source_dir", ""))
	doc.base_dir = dir
	var cv = d.get("canvas", [1024, 1024])
	if typeof(cv) == TYPE_ARRAY and cv.size() >= 2:
		doc.canvas_size = Vector2i(maxi(1, int(cv[0])), maxi(1, int(cv[1])))
	for meta in d.get("assets", []):
		if typeof(meta) != TYPE_DICTIONARY:
			continue
		var a: Dictionary = meta.duplicate(true)
		var aid := str(a.get("id", ""))
		if aid == "":
			continue
		a["image"] = null
		a["texture"] = null
		if reuse != null and reuse.assets.has(aid):
			var old_a: Dictionary = reuse.assets[aid]
			a["image"] = old_a.get("image")
			a["texture"] = old_a.get("texture")
		else:
			var rel := str(a.get("file", ""))
			var full := dir.path_join(rel) if dir != "" and rel != "" else ""
			var img: Image = null
			if full != "" and FileAccess.file_exists(full):
				img = Image.load_from_file(full)
			if img != null:
				img.convert(Image.FORMAT_RGBA8)
				a["image"] = img
				a["texture"] = make_display_texture(img)
				a["width"] = img.get_width()
				a["height"] = img.get_height()
			else:
				doc.load_warnings.append("缺少素材：" + rel)
		doc.assets[aid] = a
	doc.references = d.get("references", []).duplicate(true)
	for s in d.get("slots", []):
		if typeof(s) != TYPE_DICTIONARY:
			continue
		var slot: Dictionary = s.duplicate(true)
		slot["color"] = _color_from(slot.get("color", [1, 1, 1, 1]))
		if not slot.has("deform_mode"):
			slot["deform_mode"] = "auto"
		if not slot.has("soft_chain"):
			slot["soft_chain"] = []
		if not slot.has("falloff") or typeof(slot.falloff) != TYPE_DICTIONARY:
			slot["falloff"] = DEFAULT_SLOT_FALLOFF.duplicate(true)
		else:
			for fk in DEFAULT_SLOT_FALLOFF.keys():
				if not slot.falloff.has(fk):
					slot.falloff[fk] = DEFAULT_SLOT_FALLOFF[fk]
		if not slot.has("material_hint"):
			slot["material_hint"] = "auto"
		slot["weight_locks"] = slot.get("weight_locks", [])
		for a in slot.get("attachments", []):
			a["mesh"] = _mesh_from_dict(a.get("mesh", {}))
			a["weight_source"] = str(a.get("weight_source", "auto"))
			a["weight_locks"] = a.get("weight_locks", [])
			a["alignment"] = _alignment_normalize(a.get("alignment", {}))
			a["topology_edited"] = bool(a.get("topology_edited", false))
		doc.slots.append(slot)
	for b in d.get("bones", []):
		if typeof(b) != TYPE_DICTIONARY:
			continue
		var bone: Dictionary = b.duplicate(true)
		var o = bone.get("origin", [0, 0])
		bone["origin"] = Vector2(float(o[0]), float(o[1]))
		bone["angle"] = float(bone.get("angle", 0.0))
		bone["length"] = float(bone.get("length", 40.0))
		if str(bone.get("color", "")) == "":
			bone["color"] = [0.53, 0.72, 1.0, 1.0]
		doc.bones.append(bone)
	doc.constraints = d.get("constraints", []).duplicate(true)
	doc.skins = d.get("skins", []).duplicate(true)
	doc.state_machines = d.get("state_machines", []).duplicate(true)
	doc.extension = d.get("extension", {}).duplicate(true)
	doc.animations = d.get("animations", []).duplicate(true)
	doc._normalize_animations()
	return doc


func clone() -> RigDocument:
	var c := RigDocument.from_dict(to_dict(), base_dir, self)
	return c


static func _color_from(v) -> Color:
	if typeof(v) == TYPE_COLOR:
		return v
	if typeof(v) == TYPE_ARRAY and v.size() >= 4:
		return Color(float(v[0]), float(v[1]), float(v[2]), float(v[3]))
	return Color.WHITE


static func _vec_to_list(p: Vector2) -> Array:
	return [p.x, p.y]


static func _mesh_from_dict(m: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	if m.is_empty():
		return out
	var v := PackedVector2Array()
	for p in m.get("verts", []):
		if typeof(p) == TYPE_ARRAY and p.size() >= 2:
			v.append(Vector2(float(p[0]), float(p[1])))
	var u := PackedVector2Array()
	for p in m.get("uvs", []):
		if typeof(p) == TYPE_ARRAY and p.size() >= 2:
			u.append(Vector2(float(p[0]), float(p[1])))
	var tris: Array = []
	for raw in m.get("tris", []):
		tris.append(PackedInt32Array(raw))
	var weights: Dictionary = {}
	for bid in m.get("weights", {}).keys():
		var arr := PackedFloat32Array()
		for w in m.weights[bid]:
			arr.append(float(w))
		weights[str(bid)] = arr
	out["verts"] = v
	out["uvs"] = u
	out["tris"] = tris
	out["weights"] = weights
	return out


static func _mesh_to_dict(m: Dictionary) -> Dictionary:
	if m.is_empty():
		return {}
	var verts: Array = []
	for p in m.get("verts", PackedVector2Array()):
		verts.append([snappedf(p.x, 0.0001), snappedf(p.y, 0.0001)])
	var uvs: Array = []
	for p in m.get("uvs", PackedVector2Array()):
		uvs.append([p.x, p.y])
	var tris: Array = []
	for tri in m.get("tris", []):
		tris.append(Array(tri))
	var weights: Dictionary = {}
	for bid in m.get("weights", {}).keys():
		var arr: Array = []
		for w in m.weights[bid]:
			arr.append(snappedf(float(w), 0.0001))
		weights[str(bid)] = arr
	return {"verts": verts, "uvs": uvs, "tris": tris, "weights": weights}


func to_dict() -> Dictionary:
	var asset_list: Array = []
	for aid in assets.keys():
		var a: Dictionary = assets[aid]
		asset_list.append({
			"id": aid, "name": str(a.get("name", "")), "file": str(a.get("file", "")),
			"width": int(a.get("width", 0)), "height": int(a.get("height", 0)),
		})
	var slot_list: Array = []
	for s in slots:
		var atts: Array = []
		var col: Color = s.get("color", Color.WHITE)
		for a in s.attachments:
			atts.append({
				"id": a.id, "name": a.name, "asset_id": a.asset_id, "deform": a.get("deform", "auto"),
				"bone_id": a.get("bone_id", ""), "mesh": _mesh_to_dict(a.get("mesh", {})),
				"source_role": a.get("source_role", s.role), "weight_source": a.get("weight_source", "auto"),
				"weight_locks": a.get("weight_locks", []), "band_info": a.get("band_info", {}),
				"alignment": _alignment_normalize(a.get("alignment", {})),
				"topology_edited": bool(a.get("topology_edited", false)),
			})
		slot_list.append({
			"id": s.id, "name": s.name, "role": s.role, "visible": bool(s.get("visible", true)),
			"color": [col.r, col.g, col.b, col.a], "current_attachment": s.get("current_attachment", ""),
			"deform_mode": s.get("deform_mode", "auto"), "soft_chain": s.get("soft_chain", []),
			"falloff": s.get("falloff", DEFAULT_SLOT_FALLOFF), "material_hint": s.get("material_hint", "auto"),
			"weight_locks": s.get("weight_locks", []),
			"attachments": atts,
		})
	var bone_list: Array = []
	for b in bones:
		var bc: Color = _color_from(b.get("color", Color(0.53, 0.72, 1.0, 1.0)))
		bone_list.append({
			"id": b.id, "name": b.name, "parent": str(b.get("parent", "")),
			"origin": _vec_to_list(b.origin), "angle": float(b.angle), "length": float(b.length),
			"color": [bc.r, bc.g, bc.b, bc.a],
		})
	return {
		"format": FORMAT, "version": VERSION, "name": project_name, "canvas": [canvas_size.x, canvas_size.y],
		"source_dir": source_dir, "assets": asset_list, "references": references.duplicate(true),
		"slots": slot_list, "bones": bone_list, "constraints": constraints.duplicate(true),
		"skins": skins.duplicate(true), "state_machines": state_machines.duplicate(true),
		"animations": animations.duplicate(true), "extension": extension.duplicate(true),
		"runtime": {"fixed_hz": FIXED_HZ, "units": "px", "angle": "radians_in_editor_degrees_in_api"},
	}


# ===========================================================================
# 素材 / 槽位 / 参考图
# ===========================================================================

func add_asset_image(img: Image, display_name: String, source_path: String = "") -> String:
	var copy := img.duplicate() as Image
	copy.convert(Image.FORMAT_RGBA8)
	var aid := _new_id("asset")
	assets[aid] = {
		"id": aid, "name": display_name, "file": "", "source_path": source_path,
		"image": copy, "texture": make_display_texture(copy),
		"width": copy.get_width(), "height": copy.get_height(),
	}
	return aid


## 编辑/预览纹理与导出贴图使用同一套轮廓保护；assets[].image 仍是未改动的原始像素。
static func make_display_texture(source: Image) -> ImageTexture:
	var padded: Dictionary = RigTextureEdges.pad_for_export(source)
	var display: Image = source
	if bool(padded.get("ok", false)) and padded.get("image") != null:
		display = padded.image
	return ImageTexture.create_from_image(display)


func import_asset_file(path: String) -> Dictionary:
	var img := Image.load_from_file(path)
	if img == null:
		return {"ok": false, "error": "无法读取图片：" + path}
	if img.get_width() < 1 or img.get_height() < 1:
		return {"ok": false, "error": "图片尺寸无效：" + path}
	var aid := add_asset_image(img, path.get_file(), path)
	return {"ok": true, "asset_id": aid, "warnings": [] as Array}


func set_reference_asset(asset_id: String, set_canvas_if_empty: bool = true) -> void:
	var a: Dictionary = find_asset(asset_id)
	if a.is_empty():
		return
	var existed := not references.is_empty()
	if not existed and set_canvas_if_empty and slots.is_empty():
		canvas_size = Vector2i(int(a.width), int(a.height))
	references = [{
		"asset_id": asset_id, "visible": true, "opacity": 0.45, "above": false,
	}]


func import_reference_file(path: String) -> Dictionary:
	var r := import_asset_file(path)
	if not bool(r.ok):
		return r
	set_reference_asset(str(r.asset_id))
	return r


func remove_reference() -> void:
	references.clear()


func reference_info() -> Dictionary:
	if references.is_empty():
		return {}
	return references[0]


func infer_role_from_name(raw_name: String) -> String:
	var c := Vector2(canvas_size) * 0.5
	return RigProject.infer_role(raw_name.get_basename(), c, c.x)


func add_slot(slot_name: String = "新槽位", role: String = "unknown") -> String:
	var sid := _new_id("slot")
	slots.append({
		"id": sid, "name": unique_slot_name(slot_name), "role": role, "visible": true,
		"color": Color(1, 1, 1, 1), "current_attachment": "", "attachments": [],
		"deform_mode": "auto", "soft_chain": [], "falloff": DEFAULT_SLOT_FALLOFF.duplicate(true),
		"material_hint": "auto", "weight_locks": [],
	})
	return sid


func unique_slot_name(base: String, except_id: String = "") -> String:
	var candidate := base.strip_edges()
	if candidate == "":
		candidate = "新槽位"
	var n := 2
	while true:
		var clash := false
		for s in slots:
			if s.id != except_id and s.name == candidate:
				clash = true
				break
		if not clash:
			return candidate
		candidate = "%s %d" % [base, n]
		n += 1
	return candidate


func add_attachment(slot_id: String, asset_id: String, att_name: String = "") -> String:
	var s := find_slot(slot_id)
	if s.is_empty() or not assets.has(asset_id):
		return ""
	var aid := _new_id("att")
	var a_name := att_name.strip_edges()
	if a_name == "":
		a_name = str(assets[asset_id].name).get_basename()
	var att := {
		"id": aid, "name": a_name, "asset_id": asset_id, "deform": "auto",
		"bone_id": "", "mesh": {},
	}
	s.attachments.append(att)
	s.current_attachment = aid
	# 新部位按文件名自动识别分类。
	if s.role == "unknown":
		var guessed := infer_role_from_name(a_name)
		if guessed != "unknown":
			s.role = guessed
	_rebind_one(s, att)
	return aid


func remove_attachment(slot_id: String, att_id: String) -> bool:
	var s := find_slot(slot_id)
	if s.is_empty():
		return false
	for i in s.attachments.size():
		if s.attachments[i].id == att_id:
			s.attachments.remove_at(i)
			if s.attachments.is_empty():
				s.current_attachment = ""
			elif s.current_attachment == att_id:
				s.current_attachment = s.attachments[0].id
			return true
	return false


func remove_slot(slot_id: String) -> bool:
	for i in slots.size():
		if slots[i].id == slot_id:
			slots.remove_at(i)
			return true
	return false


func move_slot(slot_id: String, delta: int) -> bool:
	for i in slots.size():
		if slots[i].id == slot_id:
			var j: int = clampf(float(i + delta), 0.0, float(slots.size() - 1))
			if i == j:
				return false
			var tmp = slots[i]
			slots[i] = slots[j]
			slots[j] = tmp
			return true
	return false


func set_slot_role(slot_id: String, role: String) -> void:
	var s := find_slot(slot_id)
	if s.is_empty():
		return
	s.role = role
	for a in s.attachments:
		_rebind_one(s, a)


func set_slot_deform_mode(slot_id: String, mode: String) -> void:
	var s := find_slot(slot_id)
	if s.is_empty() or not mode in ["auto", "rigid", "soft", "chain"]:
		return
	if mode == "chain" and resolved_soft_chain(slot_id).size() < 2:
		var suggested := suggest_soft_chain(slot_id)
		if suggested.size() < 2:
			return
		s["soft_chain"] = suggested
	s["deform_mode"] = mode
	for a in s.attachments:
		a["deform"] = mode
		_rebind_one(s, a)


## 通用软链模板：slot.soft_chain 保存从近端到远端的有序骨骼 ID，不依赖部位分类。
func resolved_soft_chain(slot_id: String) -> Array:
	var s := find_slot(slot_id)
	if s.is_empty():
		return []
	var out: Array = []
	for raw in s.get("soft_chain", []):
		var bid := str(raw)
		if bid != "" and not out.has(bid) and not find_bone(bid).is_empty():
			out.append(bid)
	return out


## 为显式均匀软链给一个可编辑的初始候选：优先使用“父部位骨 → 本部位骨”。
## 不自动启用；只有用户选择软链模式或点击“采用推荐链”时才写入。
func suggest_soft_chain(slot_id: String) -> Array:
	var s := find_slot(slot_id)
	if s.is_empty():
		return []
	var role := str(s.get("role", "unknown"))
	var names: Array = []
	var att := current_attachment(s)
	if role == "cape":
		names = ["披风骨", "披风下骨"]
	elif role in ["custom", "unknown"]:
		var direct_id := str(att.get("bone_id", ""))
		if find_bone(direct_id).is_empty() and role == "custom":
			for a in s.get("attachments", []):
				if not find_bone(str(a.get("bone_id", ""))).is_empty():
					direct_id = str(a.bone_id)
					break
		if find_bone(direct_id).is_empty() and not bones.is_empty():
			direct_id = str(bones[0].id)
		if not find_bone(direct_id).is_empty():
			var db := find_bone(direct_id)
			var par := find_bone(str(db.get("parent", "")))
			if not par.is_empty():
				names.append(str(par.name))
			names.append(str(db.name))
	else:
		var self_name := _role_bone_name(role)
		var parent_role := str(_PARENT_ROLE.get(role, ""))
		var parent_name := _role_bone_name(parent_role)
		if parent_name != "" and not find_bone_by_name(parent_name).is_empty():
			names.append(parent_name)
		if self_name != "" and not find_bone_by_name(self_name).is_empty():
			if names.has(self_name):
				var sb := find_bone_by_name(self_name)
				var sp := find_bone(str(sb.get("parent", "")))
				if not sp.is_empty() and not names.has(str(sp.name)):
					names.push_front(str(sp.name))
			else:
				names.append(self_name)
	var out: Array = []
	for nm in names:
		var b := find_bone_by_name(str(nm))
		if not b.is_empty() and not out.has(str(b.id)):
			out.append(str(b.id))
	# 通用模板也允许用于未分类/根骨骼：不足两根时只给候选初值，用户可在面板替换/排序。
	if out.size() < 2:
		for b in bones:
			if out.size() >= 2:
				break
			if not out.has(str(b.id)):
				out.append(str(b.id))
	return out


func set_slot_soft_chain(slot_id: String, bone_ids: Array) -> bool:
	var s := find_slot(slot_id)
	if s.is_empty():
		return false
	var clean: Array = []
	for raw in bone_ids:
		var bid := str(raw)
		if bid != "" and not clean.has(bid) and not find_bone(bid).is_empty():
			clean.append(bid)
	if clean.size() < 2 or clean.size() > 8:
		return false
	s["soft_chain"] = clean
	s["deform_mode"] = "chain"
	for a in s.attachments:
		a["deform"] = "chain"
		_rebind_one(s, a)
	return true


func set_slot_material_hint(slot_id: String, hint: String) -> void:
	var s := find_slot(slot_id)
	if s.is_empty() or not MATERIAL_LABELS.has(hint):
		return
	s["material_hint"] = hint
	for a in s.attachments:
		if a.get("weight_source", "auto") == "auto":
			_rebind_one(s, a)


func set_slot_falloff(slot_id: String, radius: float, hardness: float, feather: float = 0.0) -> void:
	var s := find_slot(slot_id)
	if s.is_empty():
		return
	s["falloff"] = {"radius": maxf(2.0, radius), "hardness": clampf(hardness, 0.0, 1.0), "feather": clampf(feather, 0.0, 64.0)}
	for a in s.attachments:
		if a.get("weight_source", "auto") == "auto":
			_rebind_one(s, a)


func set_slot_visible(slot_id: String, on: bool) -> void:
	var s := find_slot(slot_id)
	if not s.is_empty():
		s.visible = on


func set_attachment_mode(slot_id: String, att_id: String, mode: String) -> void:
	var s := find_slot(slot_id)
	var a := find_attachment(slot_id, att_id)
	if s.is_empty() or a.is_empty():
		return
	a.deform = mode
	s["deform_mode"] = mode
	_rebind_one(s, a)


func set_attachment_bone(slot_id: String, att_id: String, bone_id: String) -> void:
	var s := find_slot(slot_id)
	var a := find_attachment(slot_id, att_id)
	if s.is_empty() or a.is_empty() or not bones.is_empty() and find_bone(bone_id).is_empty():
		return
	a.bone_id = bone_id
	if _effective_mode(a, s.role, s) == "rigid":
		_rebind_one(s, a)


# ---------------------------------------------------------------------------
# v2.3.2 手工对位：无损仿射（平移 / 旋转 / 非等比缩放 / 切变）
# ---------------------------------------------------------------------------

static func _alignment_normalize(raw) -> Dictionary:
	var out: Dictionary = IDENTITY_ALIGNMENT.duplicate(true)
	if typeof(raw) != TYPE_DICTIONARY:
		return out
	var off = raw.get("offset", [0.0, 0.0])
	if typeof(off) == TYPE_ARRAY and off.size() >= 2:
		out["offset"] = [float(off[0]), float(off[1])]
	var sc = raw.get("scale", [1.0, 1.0])
	if typeof(sc) == TYPE_ARRAY and sc.size() >= 2:
		out["scale"] = [clampf(float(sc[0]), 0.05, 8.0), clampf(float(sc[1]), 0.05, 8.0)]
	out["rotation"] = float(raw.get("rotation", 0.0))
	out["shear"] = clampf(float(raw.get("shear", 0.0)), -3.0, 3.0)
	var pv = raw.get("pivot", null)
	if typeof(pv) == TYPE_ARRAY and pv.size() >= 2:
		out["pivot"] = [float(pv[0]), float(pv[1])]
	return out


static func _alignment_is_identity(al: Dictionary) -> bool:
	var off = al.get("offset", [0.0, 0.0])
	var sc = al.get("scale", [1.0, 1.0])
	return absf(float(off[0])) < 0.000001 and absf(float(off[1])) < 0.000001 \
		and absf(float(al.get("rotation", 0.0))) < 0.000001 \
		and absf(float(sc[0]) - 1.0) < 0.000001 and absf(float(sc[1]) - 1.0) < 0.000001 \
		and absf(float(al.get("shear", 0.0))) < 0.000001


## 把相对对位轴心的原始局部坐标映射到新的画布坐标。
static func _alignment_local_to_world(u: Vector2, al: Dictionary, pivot: Vector2) -> Vector2:
	var sc = al.get("scale", [1.0, 1.0])
	var sx: float = float(sc[0])
	var sy: float = float(sc[1])
	var shear: float = float(al.get("shear", 0.0))
	var v := Vector2(sx * (u.x + shear * u.y), sy * u.y).rotated(deg_to_rad(float(al.get("rotation", 0.0))))
	var off = al.get("offset", [0.0, 0.0])
	return pivot + v + Vector2(float(off[0]), float(off[1]))


static func _alignment_world_to_local(p: Vector2, al: Dictionary, pivot: Vector2) -> Vector2:
	var off = al.get("offset", [0.0, 0.0])
	var sc = al.get("scale", [1.0, 1.0])
	var v: Vector2 = (p - pivot - Vector2(float(off[0]), float(off[1]))).rotated(-deg_to_rad(float(al.get("rotation", 0.0))))
	var sy: float = maxf(0.0001, float(sc[1]))
	var uy: float = v.y / sy
	return Vector2(v.x / float(sc[0]) - float(al.get("shear", 0.0)) * uy, uy)


func get_attachment_alignment(slot_id: String, att_id: String) -> Dictionary:
	var att := find_attachment(slot_id, att_id)
	if att.is_empty():
		return IDENTITY_ALIGNMENT.duplicate(true)
	return _alignment_normalize(att.get("alignment", {}))


## 设置当前附件的持久仿射。只变换已有网格顶点：UV、拓扑、权重与锁定均保持。
## 轴心在首次对位时固定为附件可见网格的包围盒中心，之后改参数不会漂移。
func set_attachment_alignment(slot_id: String, att_id: String, offset: Vector2, rotation_deg: float, scale_xy: Vector2, shear: float = 0.0) -> bool:
	var att := find_attachment(slot_id, att_id)
	if att.is_empty():
		return false
	var mesh: Dictionary = att.get("mesh", {})
	var verts: PackedVector2Array = mesh.get("verts", PackedVector2Array())
	if verts.is_empty():
		return false
	var old: Dictionary = _alignment_normalize(att.get("alignment", {}))
	var pivot: Vector2
	if old.has("pivot"):
		pivot = Vector2(float(old.pivot[0]), float(old.pivot[1]))
	else:
		var bounds := Rect2(verts[0], Vector2.ZERO)
		for p in verts:
			bounds = bounds.expand(p)
		pivot = bounds.position + bounds.size * 0.5
	var fresh: Dictionary = {
		"offset": [offset.x, offset.y], "rotation": rotation_deg,
		"scale": [clampf(scale_xy.x, 0.05, 8.0), clampf(scale_xy.y, 0.05, 8.0)],
		"shear": clampf(shear, -3.0, 3.0), "pivot": [pivot.x, pivot.y],
	}
	var moved := PackedVector2Array()
	moved.resize(verts.size())
	var old_has_pivot: bool = old.has("pivot")
	for i in verts.size():
		var u: Vector2
		if old_has_pivot or not _alignment_is_identity(old):
			u = _alignment_world_to_local(verts[i], old, pivot)
		else:
			u = verts[i] - pivot
		moved[i] = _alignment_local_to_world(u, fresh, pivot)
	mesh["verts"] = moved
	att["alignment"] = fresh
	att["mesh"] = mesh
	return true


func reset_attachment_alignment(slot_id: String, att_id: String) -> bool:
	return set_attachment_alignment(slot_id, att_id, Vector2.ZERO, 0.0, Vector2.ONE, 0.0)


## 重新生成自动网格后调用：把原始画布坐标按已保存对位参数映射。
func _apply_saved_alignment_to_attachment(att: Dictionary) -> void:
	var al: Dictionary = _alignment_normalize(att.get("alignment", {}))
	if not al.has("pivot") or _alignment_is_identity(al):
		return
	var mesh: Dictionary = att.get("mesh", {})
	var verts: PackedVector2Array = mesh.get("verts", PackedVector2Array())
	if verts.is_empty():
		return
	var pivot := Vector2(float(al.pivot[0]), float(al.pivot[1]))
	for i in verts.size():
		verts[i] = _alignment_local_to_world(verts[i] - pivot, al, pivot)
	mesh["verts"] = verts
	att["mesh"] = mesh


# ---------------------------------------------------------------------------
# v2.3.6 手动拓扑微调：移动单个顶点，或细分一条已有三角边。
# 拓扑修改归入手工结果，普通自动重绑/模式切换不会覆盖；显式“恢复自动权重”才重建。
# ---------------------------------------------------------------------------

func edit_mesh_vertex(slot_id: String, att_id: String, vertex_index: int, new_position: Vector2) -> bool:
	var att := find_attachment(slot_id, att_id)
	if att.is_empty():
		return false
	var mesh: Dictionary = att.get("mesh", {})
	var verts: PackedVector2Array = mesh.get("verts", PackedVector2Array())
	if vertex_index < 0 or vertex_index >= verts.size():
		return false
	verts[vertex_index] = Vector2(snappedf(new_position.x, 0.25), snappedf(new_position.y, 0.25))
	mesh["verts"] = verts
	att["mesh"] = mesh
	att["topology_edited"] = true
	# 手工拓扑与手绘权重同为手工兜底：防止后续自动重建悄悄改回。
	if str(att.get("weight_source", "auto")) == "auto":
		att["weight_source"] = "manual"
	return true


## 细分顶点 ia、ib 组成的已有三角边。共享这条边的 1 个或 2 个三角形都会被拆分，
## 新顶点位于原边中点（rest 坐标与 UV 同时取中点），各骨权重取两端平均值。
func split_mesh_edge(slot_id: String, att_id: String, ia: int, ib: int) -> Dictionary:
	var att := find_attachment(slot_id, att_id)
	if att.is_empty():
		return {"ok": false, "error": "槽位或附件不存在"}
	var mesh: Dictionary = att.get("mesh", {})
	var verts: PackedVector2Array = mesh.get("verts", PackedVector2Array())
	var uvs: PackedVector2Array = mesh.get("uvs", PackedVector2Array())
	var tris: Array = mesh.get("tris", [])
	if ia == ib or ia < 0 or ib < 0 or ia >= verts.size() or ib >= verts.size():
		return {"ok": false, "error": "边顶点索引非法"}
	if uvs.size() != verts.size():
		return {"ok": false, "error": "UV 与顶点数量不一致"}
	var new_index: int = verts.size()
	var new_tris: Array = []
	var touched: int = 0
	for raw in tris:
		var t := PackedInt32Array(raw)
		if t.size() != 3:
			return {"ok": false, "error": "存在非三角形拓扑，无法细分"}
		var p_i: int = -1
		var p_j: int = -1
		for k in 3:
			if t[k] == ia:
				p_i = k
			elif t[k] == ib:
				p_j = k
		if p_i < 0 or p_j < 0:
			new_tris.append(t)
			continue
		if (p_i + 1) % 3 == p_j:
			new_tris.append(PackedInt32Array([ia, new_index, t[(p_j + 1) % 3]]))
			new_tris.append(PackedInt32Array([new_index, ib, t[(p_j + 1) % 3]]))
		elif (p_j + 1) % 3 == p_i:
			new_tris.append(PackedInt32Array([ib, new_index, t[(p_i + 1) % 3]]))
			new_tris.append(PackedInt32Array([new_index, ia, t[(p_i + 1) % 3]]))
		else:
			return {"ok": false, "error": "三角形中边不共端点"}
		touched += 1
	if touched == 0:
		return {"ok": false, "error": "所选顶点之间没有三角边"}
	var weights: Dictionary = mesh.get("weights", {})
	var new_weights: Dictionary = {}
	for bid in weights.keys():
		var src := PackedFloat32Array(weights[bid])
		if src.size() != verts.size():
			return {"ok": false, "error": "权重通道长度与顶点数量不一致"}
		src.append((src[ia] + src[ib]) * 0.5)
		new_weights[bid] = src
	verts.append((verts[ia] + verts[ib]) * 0.5)
	uvs.append((uvs[ia] + uvs[ib]) * 0.5)
	mesh["verts"] = verts
	mesh["uvs"] = uvs
	mesh["tris"] = new_tris
	mesh["weights"] = new_weights
	att["mesh"] = mesh
	att["topology_edited"] = true
	if str(att.get("weight_source", "auto")) == "auto":
		att["weight_source"] = "manual"
	return {"ok": true, "vertex": new_index, "triangles_before": tris.size(), "triangles_after": new_tris.size(), "triangles_split": touched, "error": ""}


# ---------------------------------------------------------------------------
# v2.3.7 反向操作：把一条三角边折叠成一个顶点（删除一个顶点）。
# 仅接受满足二维流形 link condition 的边：内部边恰好两个公共邻点、轮廓边恰好一个。
# 保留较小索引顶点并移到中点，UV 与各骨权重取两端平均；任何校验失败都不改文档。
# ---------------------------------------------------------------------------

func collapse_mesh_edge(slot_id: String, att_id: String, ia: int, ib: int) -> Dictionary:
	var att := find_attachment(slot_id, att_id)
	if att.is_empty():
		return {"ok": false, "error": "槽位或附件不存在"}
	var mesh: Dictionary = att.get("mesh", {})
	var verts: PackedVector2Array = mesh.get("verts", PackedVector2Array())
	var uvs: PackedVector2Array = mesh.get("uvs", PackedVector2Array())
	var tris: Array = mesh.get("tris", [])
	var weights: Dictionary = mesh.get("weights", {})
	var n: int = verts.size()
	if n < 3 or ia == ib or ia < 0 or ib < 0 or ia >= n or ib >= n:
		return {"ok": false, "error": "边顶点索引非法"}
	if uvs.size() != n:
		return {"ok": false, "error": "UV 与顶点数量不一致"}
	var u: int = mini(ia, ib)
	var v: int = maxi(ia, ib)
	var neigh_u: Dictionary = {}
	var neigh_v: Dictionary = {}
	var touched: int = 0
	for raw in tris:
		var t := PackedInt32Array(raw)
		if t.size() != 3:
			return {"ok": false, "error": "存在非三角形拓扑，无法折叠"}
		for k in 3:
			if t[k] < 0 or t[k] >= n:
				return {"ok": false, "error": "三角形含非法顶点索引"}
		var has_u: bool = false
		var has_v: bool = false
		for k in 3:
			if t[k] == u:
				has_u = true
				neigh_u[t[(k + 1) % 3]] = true
				neigh_u[t[(k + 2) % 3]] = true
			elif t[k] == v:
				has_v = true
				neigh_v[t[(k + 1) % 3]] = true
				neigh_v[t[(k + 2) % 3]] = true
		if has_u and has_v:
			touched += 1
	if touched == 0:
		return {"ok": false, "error": "所选顶点之间没有三角边"}
	if touched > 2:
		return {"ok": false, "error": "该边被超过两个三角形共享，网格非流形"}
	var common: Dictionary = {}
	for nb in neigh_u.keys():
		if nb != u and nb != v and neigh_v.has(nb):
			common[nb] = true
	# 二维三角网的 link condition：内部边只能有 2 个公共邻点，闭合轮廓边只能有 1 个。
	# 多于这个数时直接合并会把两个不相邻的三角形叠在一起，因此拒绝。
	if common.size() != touched:
		return {"ok": false, "error": "该边不满足可折叠条件（公共邻点 %d，应为 %d）；请换一条边" % [common.size(), touched]}
	for bid in weights.keys():
		if (PackedFloat32Array(weights[bid])).size() != n:
			return {"ok": false, "error": "权重通道长度与顶点数量不一致"}
	var merged_pos: Vector2 = (verts[u] + verts[v]) * 0.5
	var cand_verts := PackedVector2Array()
	for i in n:
		if i == v:
			continue
		cand_verts.append(merged_pos if i == u else verts[i])
	var new_tris: Array = []
	var seen_tris: Dictionary = {}
	var used: Dictionary = {}
	for raw in tris:
		var t := PackedInt32Array(raw)
		var has_u2: bool = false
		var has_v2: bool = false
		for k in 3:
			if t[k] == u:
				has_u2 = true
			elif t[k] == v:
				has_v2 = true
		if has_u2 and has_v2:
			continue
		var a: int = t[0] if t[0] != v else u
		var b: int = t[1] if t[1] != v else u
		var c: int = t[2] if t[2] != v else u
		a = a - 1 if a > v else a
		b = b - 1 if b > v else b
		c = c - 1 if c > v else c
		if a == b or b == c or a == c:
			return {"ok": false, "error": "折叠会使三角形退化，已拒绝"}
		var ids: Array = [a, b, c]
		for k in 3:
			if int(ids[k]) < 0 or int(ids[k]) >= cand_verts.size():
				return {"ok": false, "error": "折叠后三角形索引越界"}
		var sorted: Array = ids.duplicate()
		sorted.sort()
		var key := "%d,%d,%d" % [int(sorted[0]), int(sorted[1]), int(sorted[2])]
		if seen_tris.has(key):
			return {"ok": false, "error": "折叠会产生重复三角形，已拒绝"}
		seen_tris[key] = true
		var pa: Vector2 = cand_verts[a]
		var pb: Vector2 = cand_verts[b]
		var pc: Vector2 = cand_verts[c]
		var old_signed: float = (verts[t[1]] - verts[t[0]]).cross(verts[t[2]] - verts[t[0]])
		var new_signed: float = (pb - pa).cross(pc - pa)
		if absf(new_signed) < 0.0001:
			return {"ok": false, "error": "折叠会产生零面积三角形，已拒绝"}
		# 保向性：合并到中点后任何相邻三角形都不能翻面（否则局部会折叠穿插）。
		if old_signed * new_signed <= 0.0:
			return {"ok": false, "error": "折叠会翻转相邻三角形，已拒绝"}
		for k in 3:
			used[int(ids[k])] = true
		new_tris.append(PackedInt32Array([a, b, c]))
	if new_tris.is_empty() or used.size() != cand_verts.size():
		return {"ok": false, "error": "折叠会产生孤立顶点或空网格，已拒绝"}
	var new_uvs := PackedVector2Array()
	for i in n:
		if i == v:
			continue
		new_uvs.append((uvs[u] + uvs[v]) * 0.5 if i == u else uvs[i])
	if new_uvs.size() != cand_verts.size():
		return {"ok": false, "error": "折叠后 UV 数量不一致"}
	var new_weights: Dictionary = {}
	for bid in weights.keys():
		var src := PackedFloat32Array(weights[bid])
		var avg: float = (float(src[u]) + float(src[v])) * 0.5
		var dst := PackedFloat32Array()
		for i in n:
			if i == v:
				continue
			dst.append(avg if i == u else src[i])
		new_weights[bid] = dst
	mesh["verts"] = cand_verts
	mesh["uvs"] = new_uvs
	mesh["tris"] = new_tris
	mesh["weights"] = new_weights
	att["mesh"] = mesh
	att["topology_edited"] = true
	if str(att.get("weight_source", "auto")) == "auto":
		att["weight_source"] = "manual"
	return {"ok": true, "merged_vertex": u, "removed_vertex": v, "vertices_before": n, "vertices_after": cand_verts.size(), "triangles_before": tris.size(), "triangles_after": new_tris.size(), "triangles_removed": touched, "common_neighbors": common.size(), "error": ""}


# ---------------------------------------------------------------------------
# v2.3.3 参考图自动对位初值：只估计平移，旋转/缩放/切变留给手工仿射微调。
# 完整立绘只是参考：用其不透明像素的颜色给当前附件的源图透明度样本打分，
# 不改参考图、不改素材，也不把参考图导出。候选按粗到细搜索；颜色不同/被遮挡
# 的图层会得到较低匹配度，结果连同置信度和与次优的差距一起返回，绝不静默套用。
# ---------------------------------------------------------------------------

static func _alignment_sample_score(sx: PackedInt32Array, sy: PackedInt32Array, sr: PackedInt32Array, sg: PackedInt32Array, sb: PackedInt32Array, ref_data: PackedByteArray, w: int, h: int, dx: int, dy: int, tolerance: int = 24) -> float:
	var n := sx.size()
	if n == 0:
		return 0.0
	var hits := 0
	for i in n:
		var x := sx[i] + dx
		var y := sy[i] + dy
		if x < 0 or y < 0 or x >= w or y >= h:
			continue
		var ri := (y * w + x) * 4
		if int(ref_data[ri + 3]) < 160:
			continue
		if absi(int(ref_data[ri]) - sr[i]) + absi(int(ref_data[ri + 1]) - sg[i]) + absi(int(ref_data[ri + 2]) - sb[i]) <= tolerance:
			hits += 1
	return float(hits) / float(maxi(1, n))


func suggest_reference_alignment(slot_id: String, att_id: String, max_shift: int = 48, coarse_step: int = 4) -> Dictionary:
	var att := find_attachment(slot_id, att_id)
	if att.is_empty():
		return {"ok": false, "error": "当前槽位没有可对位的附件。"}
	var ref_info := reference_info()
	if ref_info.is_empty():
		return {"ok": false, "error": "未导入角色完整参考图，无法自动对位；仍可手工调整六项仿射。"}
	var ref_asset := find_asset(str(ref_info.get("asset_id", "")))
	var layer_asset := find_asset(str(att.get("asset_id", "")))
	if ref_asset.is_empty() or ref_asset.get("image") == null or layer_asset.is_empty() or layer_asset.get("image") == null:
		return {"ok": false, "error": "参考图或当前附件缺少可读像素，无法自动对位。"}
	var ref_img: Image = (ref_asset.image as Image).duplicate() as Image
	var layer_img: Image = (layer_asset.image as Image).duplicate() as Image
	ref_img.convert(Image.FORMAT_RGBA8)
	layer_img.convert(Image.FORMAT_RGBA8)
	var w := ref_img.get_width()
	var h := ref_img.get_height()
	if layer_img.get_width() != w or layer_img.get_height() != h:
		return {"ok": false, "error": "参考图与当前附件尺寸不同（%d×%d / %d×%d），无法按源图坐标自动对位；请手工对位。" % [w, h, layer_img.get_width(), layer_img.get_height()]}
	max_shift = clampi(max_shift, 4, 160)
	coarse_step = clampi(coarse_step, 1, 16)
	var ldata := layer_img.get_data()
	var rdata := ref_img.get_data()
	var opaque_total := 0
	for pi in range(3, ldata.size(), 4):
		if int(ldata[pi]) >= 250:
			opaque_total += 1
	if opaque_total < 24:
		return {"ok": false, "error": "当前附件的实心不透明像素太少，无法计算可靠对位。"}
	var stride := maxi(1, int(ceil(sqrt(float(opaque_total) / 6000.0))))
	var sx := PackedInt32Array()
	var sy := PackedInt32Array()
	var sr := PackedInt32Array()
	var sg := PackedInt32Array()
	var sb := PackedInt32Array()
	for y in range(0, h, stride):
		for x in range(0, w, stride):
			var li := (y * w + x) * 4
			if int(ldata[li + 3]) < 250:
				continue
			sx.append(x)
			sy.append(y)
			sr.append(int(ldata[li]))
			sg.append(int(ldata[li + 1]))
			sb.append(int(ldata[li + 2]))
	var n_samples := sx.size()
	if n_samples < 24:
		return {"ok": false, "error": "当前附件的有效采样点太少，无法自动对位。"}
	var coarse: Dictionary = {}
	var best := Vector2i(0, 0)
	var best_score := -1.0
	var evaluated := 0
	for dy in range(-max_shift, max_shift + 1, coarse_step):
		for dx in range(-max_shift, max_shift + 1, coarse_step):
			var sc := _alignment_sample_score(sx, sy, sr, sg, sb, rdata, w, h, dx, dy)
			var key := Vector2i(dx, dy)
			coarse[key] = sc
			evaluated += 1
			if sc > best_score + 0.0000001:
				best_score = sc
				best = key
	# 粗网格最优附近逐像素精修，避免步长误差留在最终偏移里。
	var best_px := best
	var best_px_score := -1.0
	var refine_radius := maxi(0, coarse_step - 1)
	for dy in range(best.y - refine_radius, best.y + refine_radius + 1):
		for dx in range(best.x - refine_radius, best.x + refine_radius + 1):
			var sc := _alignment_sample_score(sx, sy, sr, sg, sb, rdata, w, h, dx, dy)
			evaluated += 1
			if sc > best_px_score + 0.0000001:
				best_px_score = sc
				best_px = Vector2i(dx, dy)
	var far := maxi(3, coarse_step)
	var runner_up := 0.0
	for key in coarse.keys():
		if absi(key.x - best_px.x) > far or absi(key.y - best_px.y) > far:
			runner_up = maxf(runner_up, float(coarse[key]))
	# 若最终胜出点与粗网格最优不在同一处，次优仍用相对最终位置的远离候选；至少不为负。
	var margin := maxf(0.0, best_px_score - runner_up)
	var confidence := "low"
	if best_px_score >= 0.60 and margin >= 0.06:
		confidence = "high"
	elif best_px_score >= 0.35 and margin >= 0.025:
		confidence = "medium"
	return {
		"ok": true, "offset": Vector2(best_px), "score": best_px_score, "margin": margin,
		"runner_up": runner_up, "confidence": confidence, "samples": n_samples,
		"opaque_pixels": opaque_total, "sample_stride": stride, "evaluated": evaluated,
		"search_radius": max_shift, "coarse_step": coarse_step,
	}


# ===========================================================================
# 骨架生成 / 编辑
# ===========================================================================

func regenerate_skeleton() -> Array:
	var lp := RigProject.new()
	lp.project_name = project_name
	lp.canvas_size = canvas_size
	for s in slots:
		var a := current_attachment(s)
		if a.is_empty():
			continue
		var img := image_of(a.asset_id)
		if img == null:
			continue
		var layer := RigProject.LayerData.new()
		layer.name = s.name
		layer.role = s.role
		layer.image = img
		layer.texture = assets[a.asset_id].texture
		layer.geom = RigGeometry.analyze(img)
		layer.visible = s.visible
		lp.layers.append(layer)
	lp.generate_skeleton()
	if lp.bones.is_empty():
		return ["当前素材不足以生成人形骨架（至少需要躯干/腰胯/头之一）"]
	var old_by_name: Dictionary = {}
	for old in bones:
		old_by_name[old.name] = old.id
	bones.clear()
	var name_to_id: Dictionary = {}
	for lb in lp.bones:
		var bid: String = old_by_name.get(lb.name, "")
		if bid == "":
			bid = _new_id("bone")
		name_to_id[lb.name] = bid
		bones.append({
			"id": bid, "name": lb.name, "parent": "", "origin": lb.origin,
			"angle": lb.angle, "length": lb.length, "color": [0.53, 0.72, 1.0, 1.0],
		})
	for i in lp.bones.size():
		var lb2: RigProject.BoneData = lp.bones[i]
		if lb2.parent != "" and name_to_id.has(lb2.parent):
			bones[i].parent = name_to_id[lb2.parent]
	# 刚性目标按部位重新映射；软权重也重新计算。
	for s in slots:
		var target_name := str(RigProject.ROLE_BONE.get(s.role, ""))
		var target_id := str(name_to_id.get(target_name, ""))
		for a in s.attachments:
			if _effective_mode(a, s.role, s) == "rigid" or s.role == "custom":
				a.bone_id = target_id
			if not find_bone(a.bone_id).is_empty() and not name_to_id.values().has(a.bone_id):
				a.bone_id = target_id
	rebuild_bindings()
	return []


func add_bone(parent_id: String = "", origin: Vector2 = Vector2.ZERO, angle: float = 0.0, length: float = 60.0, display_name: String = "") -> String:
	var bid := _new_id("bone")
	var nm := unique_bone_name(display_name if display_name != "" else "新骨骼")
	if parent_id != "" and find_bone(parent_id).is_empty():
		parent_id = ""
	bones.append({
		"id": bid, "name": nm, "parent": parent_id, "origin": origin, "angle": angle,
		"length": maxf(length, 4.0), "color": [0.53, 0.72, 1.0, 1.0],
	})
	return bid


func update_bone(bone_id: String, changes: Dictionary) -> String:
	var b := find_bone(bone_id)
	if b.is_empty():
		return "骨骼不存在"
	if changes.has("parent"):
		var p := str(changes.parent)
		if p == bone_id:
			return "骨骼不能以自己为父级"
		if p != "" and find_bone(p).is_empty():
			return "父骨骼不存在"
		# 避免把祖先挂到后代下面。
		var cur := p
		var guard := 0
		while cur != "" and guard < 256:
			if cur == bone_id:
				return "不能把骨骼挂到自己的子骨骼下面"
			cur = str(find_bone(cur).get("parent", ""))
			guard += 1
		b.parent = p
	if changes.has("name"):
		var wanted := str(changes.name).strip_edges()
		if wanted == "":
			wanted = "骨骼"
		b.name = unique_bone_name(wanted, bone_id)
	if changes.has("origin"):
		b.origin = changes.origin as Vector2
	if changes.has("angle"):
		b.angle = float(changes.angle)
	if changes.has("length"):
		b.length = maxf(4.0, float(changes.length))
	return ""


func delete_bone(bone_id: String) -> Array:
	var notes: Array = []
	var target := find_bone(bone_id)
	if target.is_empty():
		return ["骨骼不存在"]
	var parent_id := str(target.parent)
	for b in bones:
		if b.parent == bone_id:
			b.parent = parent_id
			notes.append("子骨骼「%s」改挂到父级" % b.name)
	bones.erase(target)
	for s in slots:
		if s.has("soft_chain"):
			var old_chain: Array = s.soft_chain.duplicate()
			s.soft_chain.erase(bone_id)
			if old_chain.size() != s.soft_chain.size() and str(s.get("deform_mode", "")) == "chain":
				if s.soft_chain.size() < 2:
					s["deform_mode"] = "auto"
					for aa in s.attachments:
						aa["deform"] = "auto"
					notes.append("槽位「%s」的软链不足两骨，已退回自动模式" % s.name)
		for a in s.attachments:
			var mesh: Dictionary = a.get("mesh", {})
			if not mesh.is_empty():
				var weights: Dictionary = mesh.weights
				if weights.has(bone_id):
					var arr: PackedFloat32Array = weights[bone_id]
					var affected := 0
					for w in arr:
						if w > 0.0001:
							affected += 1
							break
					if affected > 0:
						notes.append("槽位「%s」的权重重新计算" % s.name)
					weights.erase(bone_id)
			if a.get("bone_id", "") == bone_id:
				a.bone_id = ""
	for an in animations:
		an.tracks = an.tracks.filter(func(t): return t.get("bone_id", "") != bone_id)
	for c in constraints:
		if c.get("bone_id", "") == bone_id or c.get("target_bone", "") == bone_id:
			notes.append("约束引用了该骨骼，已停用")
			c["enabled"] = false
	rebuild_bindings()
	return notes


# ===========================================================================
# 网格和权重
# ===========================================================================

func _effective_mode(att: Dictionary, role: String, slot: Dictionary = {}) -> String:
	var mode := str(att.get("deform", "auto"))
	if not slot.is_empty() and slot.has("deform_mode"):
		mode = str(slot.get("deform_mode", "auto"))
	if mode == "auto":
		var hint := str(slot.get("material_hint", "auto")) if not slot.is_empty() else "auto"
		if hint in ["armor", "accessory"]:
			return "rigid"
		if hint in ["cloth", "skin"]:
			return "soft"
		return "soft" if SOFT_ROLES.has(role) else "rigid"
	return mode if mode in ["rigid", "soft", "chain"] else "rigid"


## Uniform grid when refine is empty. Otherwise base intervals intersecting the
## child/parent alpha overlap are subdivided internally (2–3x density), while
## the shared row/column lines stay conforming (no T-junction cracks).
static func _axis_samples(start: float, extent: float, spacing: float, refine_min: float, refine_max: float, factor: int) -> Array:
	var count: int = maxi(1, int(ceil(extent / spacing)))
	var out: Array = [start]
	for i in count:
		var a: float = start + extent * float(i) / float(count)
		var b: float = start + extent * float(i + 1) / float(count)
		var hit: bool = factor > 1 and b > refine_min + 0.001 and a < refine_max - 0.001
		var pieces: int = factor if hit else 1
		for k in range(1, pieces + 1):
			out.append(a + (b - a) * float(k) / float(pieces))
	return out


func _grid_mesh(rect: Rect2, tex_size: Vector2, spacing: float, refine: Rect2 = Rect2(), factor: int = 3) -> Dictionary:
	var use_refine: bool = refine.has_area() and factor > 1
	var xs: Array = _axis_samples(rect.position.x, rect.size.x, spacing,
		refine.position.x if use_refine else 0.0, refine.end.x if use_refine else 0.0, factor if use_refine else 1)
	var ys: Array = _axis_samples(rect.position.y, rect.size.y, spacing,
		refine.position.y if use_refine else 0.0, refine.end.y if use_refine else 0.0, factor if use_refine else 1)
	var verts := PackedVector2Array()
	var uvs := PackedVector2Array()
	for j in ys.size():
		for i in xs.size():
			var p := Vector2(float(xs[i]), float(ys[j]))
			verts.append(p)
			uvs.append(p / tex_size)
	var tris: Array = []
	var stride: int = xs.size()
	for j in ys.size() - 1:
		for i in xs.size() - 1:
			var a: int = j * stride + i
			var b: int = a + 1
			var c: int = a + stride
			var d: int = c + 1
			tris.append(PackedInt32Array([a, c, b]))
			tris.append(PackedInt32Array([b, c, d]))
	return {"verts": verts, "uvs": uvs, "tris": tris, "weights": {}}


const _PARENT_ROLE := {
	"head": "neck", "neck": "torso", "torso": "pelvis", "pelvis": "",
	"hair": "head", "hair_back": "head", "cape": "torso",
	"upper_arm_R": "torso", "forearm_R": "upper_arm_R", "hand_R": "forearm_R",
	"upper_arm_L": "torso", "forearm_L": "upper_arm_L", "hand_L": "forearm_L",
	"weapon_R": "forearm_R", "weapon_L": "forearm_L",
	"thigh_R": "pelvis", "shin_R": "thigh_R", "foot_R": "shin_R",
	"thigh_L": "pelvis", "shin_L": "thigh_L", "foot_L": "shin_L",
}


func _parent_slot_for(slot: Dictionary) -> Dictionary:
	var pr := str(_PARENT_ROLE.get(str(slot.get("role", "")), ""))
	if pr == "":
		return {}
	for s in slots:
		if str(s.get("role", "")) == pr:
			return s
	return {}


## Bounding rectangle where both RGBA images have visible pixels.
static func _alpha_overlap_stats(a: Image, b: Image) -> Dictionary:
	if a == null or b == null:
		return {"rect": Rect2(), "pixels": 0}
	var ra := Rect2(Vector2(a.get_used_rect().position), Vector2(a.get_used_rect().size))
	var rb := Rect2(Vector2(b.get_used_rect().position), Vector2(b.get_used_rect().size))
	var inter := ra.intersection(rb)
	if not inter.has_area():
		return {"rect": Rect2(), "pixels": 0}
	var x0: int = maxi(0, int(floor(inter.position.x)))
	var y0: int = maxi(0, int(floor(inter.position.y)))
	var x1: int = mini(a.get_width() - 1, int(ceil(inter.end.x)) - 1)
	var y1: int = mini(a.get_height() - 1, int(ceil(inter.end.y)) - 1)
	var minx := x1 + 1
	var miny := y1 + 1
	var maxx := -1
	var maxy := -1
	var pixels := 0
	for y in range(y0, y1 + 1):
		for x in range(x0, x1 + 1):
			if a.get_pixel(x, y).a8 > 16 and b.get_pixel(x, y).a8 > 16:
				pixels += 1
				minx = mini(minx, x)
				miny = mini(miny, y)
				maxx = maxi(maxx, x)
				maxy = maxi(maxy, y)
	if maxx < minx:
		return {"rect": Rect2(), "pixels": 0}
	return {"rect": Rect2(minx, miny, maxx - minx + 1, maxy - miny + 1), "pixels": pixels}


static func _alpha_overlap_rect(a: Image, b: Image) -> Rect2:
	return _alpha_overlap_stats(a, b).rect


func _used_rect_for(asset: Dictionary) -> Rect2:
	var img: Image = asset.get("image")
	if img == null:
		return Rect2(0, 0, maxf(1.0, float(canvas_size.x)), maxf(1.0, float(canvas_size.y)))
	var used := img.get_used_rect()
	var rect := Rect2(Vector2(used.position), Vector2(used.size)).grow(2.0)
	rect = rect.intersection(Rect2(Vector2.ZERO, Vector2(img.get_width(), img.get_height())))
	if rect.size.x < 1.0 or rect.size.y < 1.0:
		rect = Rect2(Vector2.ZERO, Vector2(img.get_width(), img.get_height()))
	return rect


func _role_bone_name(role: String) -> String:
	return str(RigProject.ROLE_BONE.get(role, ""))


func _rebind_one(slot: Dictionary, att: Dictionary) -> void:
	if att.is_empty() or not att.has("asset_id"):
		return
	# 手动拓扑微调后，任何普通自动绑定都不得覆盖顶点、三角网与权重。
	# 只有 reset_attachment_auto() 会显式清除此标记后重建。
	if bool(att.get("topology_edited", false)):
		return
	var asset: Dictionary = find_asset(att.asset_id)
	if asset.is_empty() or asset.get("image") == null:
		return
	var mode := _effective_mode(att, slot.role, slot)
	var spacing := 34.0
	if mode in ["soft", "chain"]:
		spacing = 24.0 if slot.role != "cape" else 30.0
	var rect := _used_rect_for(asset)
	var refine := Rect2()
	var parent_role := ""
	var parent_asset_id := ""
	var parent_image: Image = null
	var overlap_pixels := 0
	var overlap_rect := Rect2()
	if mode == "soft":
		var ps := _parent_slot_for(slot)
		if not ps.is_empty() and str(ps.get("id", "")) != str(slot.get("id", "")):
			var pa := current_attachment(ps)
			var pa_asset := find_asset(str(pa.get("asset_id", "")))
			if not pa.is_empty() and pa_asset.get("image") != null:
				var ov: Dictionary = _alpha_overlap_stats(asset.image, pa_asset.image)
				overlap_rect = ov.rect
				overlap_pixels = int(ov.pixels)
				refine = overlap_rect
				parent_role = str(ps.role)
				parent_asset_id = str(pa.asset_id)
				parent_image = pa_asset.image
	# 可选外扩只在显式请求时发生；默认严格只在真实重叠区加密。
	var feather: float = clampf(float(slot.get("falloff", {}).get("feather", 0.0)), 0.0, 64.0)
	if refine.has_area() and feather > 0.0:
		refine = refine.grow(feather).intersection(rect)
	var factor: int = 3
	var mesh := _grid_mesh(rect, Vector2(asset.width, asset.height), spacing, refine, factor)
	var uniform_n: int = int((ceil(rect.size.x / spacing) + 1.0) * (ceil(rect.size.y / spacing) + 1.0))
	att["band_info"] = {
		"enabled": mode == "soft" and refine.has_area(), "parent_role": parent_role,
		"parent_asset_id": parent_asset_id,
		"overlap": [refine.position.x, refine.position.y, refine.size.x, refine.size.y],
		"raw_overlap": [overlap_rect.position.x, overlap_rect.position.y, overlap_rect.size.x, overlap_rect.size.y],
		"overlap_pixels": overlap_pixels,
		"factor": factor if refine.has_area() else 1,
		"uniform_verts": uniform_n, "verts": mesh.verts.size(),
		"policy": "local_candidates", "mixed_vertices": 0,
	}
	var verts: PackedVector2Array = mesh.verts
	var n := verts.size()
	var weights: Dictionary = {}
	if mode == "rigid":
		var target := str(att.get("bone_id", ""))
		if find_bone(target).is_empty() or slot.role != "custom":
			var mapped := find_bone_by_name(_role_bone_name(slot.role))
			if not mapped.is_empty():
				target = mapped.id
		if target != "" and not find_bone(target).is_empty():
			var arr := PackedFloat32Array()
			arr.resize(n)
			arr.fill(1.0)
			weights[target] = arr
			att.bone_id = target
		else:
			att.bone_id = ""
	elif mode == "chain":
		var chain_ids := resolved_soft_chain(str(slot.get("id", "")))
		var chain_bones: Array = []
		for cid in chain_ids:
			chain_bones.append(find_bone(str(cid)))
		if chain_bones.size() >= 2:
			var uni := _uniform_chain_weights(verts, chain_bones)
			weights = uni.get("weights", {})
			att["band_info"]["enabled"] = true
			att["band_info"]["policy"] = "uniform_chain"
			att["band_info"]["template"] = "uniform_chain"
			att["band_info"]["chain_bone_ids"] = chain_ids.duplicate()
			att["band_info"]["chain_bone_names"] = uni.get("names", [])
			att["band_info"]["mixed_vertices"] = int(uni.get("mixed", 0))
			att["band_info"]["max_influences"] = int(uni.get("max_influences", 1))
			att["band_info"]["chain_length_px"] = float(uni.get("total_length", 0.0))
		else:
			# 配置不足时不混入未授权骨骼；退回主骨并发出校验告警。
			var mapped_chain := find_bone_by_name(_role_bone_name(slot.role))
			if mapped_chain.is_empty():
				mapped_chain = find_bone(str(att.get("bone_id", "")))
			if not mapped_chain.is_empty():
				weights = _single_bone_weights(n, str(mapped_chain.id))
			att["band_info"]["policy"] = "chain_invalid"
			att["band_info"]["template"] = "uniform_chain"
			att["band_info"]["max_influences"] = 1
	elif slot.role == "cape":
		weights = _cape_weights(verts, asset.image, slot)
	elif BAND_SOFT_ROLES.has(slot.role) and not find_bone_by_name(_role_bone_name(slot.role)).is_empty():
		var self_bone_id := str(find_bone_by_name(_role_bone_name(slot.role)).get("id", ""))
		var parent_bone_id := parent_bone_id_for_role(parent_role)
		if self_bone_id != "" and parent_bone_id != "" and self_bone_id != parent_bone_id:
			var band: Dictionary = _band_parent_weights(verts, asset.image, parent_image, self_bone_id, parent_bone_id, overlap_rect, feather)
			if not band.is_empty():
				weights = band.weights
				att["band_info"]["policy"] = "band_parent"
				att["band_info"]["self_bone_id"] = self_bone_id
				att["band_info"]["self_bone_name"] = str(find_bone(self_bone_id).get("name", ""))
				att["band_info"]["parent_bone_id"] = parent_bone_id
				att["band_info"]["parent_bone_name"] = str(find_bone(parent_bone_id).get("name", ""))
				att["band_info"]["mixed_vertices"] = int(band.mixed)
				att["band_info"]["max_parent_weight"] = float(band.max_parent)
				att["band_info"]["max_influences"] = 2 if int(band.mixed) > 0 else 1
				att["band_info"]["edge_taper_px"] = BAND_EDGE_TAPER
			else:
				weights = _single_bone_weights(n, self_bone_id)
		else:
			# 缺少父槽位/父骨：不凭空混入其他骨，整片跟随自身骨并由校验发出告警。
			weights = _single_bone_weights(n, self_bone_id)
			att["band_info"]["policy"] = "band_parent_missing"
			att["band_info"]["self_bone_id"] = self_bone_id
			att["band_info"]["self_bone_name"] = str(find_bone(self_bone_id).get("name", ""))
			att["band_info"]["mixed_vertices"] = 0
			att["band_info"]["max_influences"] = 1
	else:
		weights = _soft_weights(verts, slot.role)
	mesh["weights"] = weights
	att["mesh"] = mesh
	_apply_saved_alignment_to_attachment(att)


func parent_bone_id_for_role(parent_role: String) -> String:
	if parent_role == "":
		return ""
	return str(find_bone_by_name(_role_bone_name(parent_role)).get("id", ""))


static func _single_bone_weights(n: int, bone_id: String) -> Dictionary:
	var arr := PackedFloat32Array()
	arr.resize(n)
	arr.fill(1.0)
	return {bone_id: arr}


## v2.3.4 通用均匀软链：顶点投影到最近的骨段，以该骨自身长度归一 u∈[0,1]。
## 每根骨在自己的段中点 100% 主导、两端各与相邻骨做半段线性过渡（链首尾不借外骨）。
## 因此每根骨无论长短都在自己的域内均匀渐变，单顶点最多 2 个影响、权重和恒为 1。
## 算法不读取部位分类、材质、父槽位、alpha 或真实重叠；这正是与自动关节带模板的区别。
func _uniform_chain_weights(verts: PackedVector2Array, chain_bones: Array) -> Dictionary:
	var m := chain_bones.size()
	var n := verts.size()
	if m < 2 or n == 0:
		return {}
	var starts := PackedVector2Array()
	var ends := PackedVector2Array()
	var total := 0.0
	var names: Array = []
	var cols: Dictionary = {}
	for b in chain_bones:
		var a: Vector2 = b.origin
		var seg_len: float = maxf(float(b.length), 4.0)
		starts.append(a)
		ends.append(a + Vector2.from_angle(float(b.angle)) * seg_len)
		total += seg_len
		names.append(str(b.name))
		var zero := PackedFloat32Array()
		zero.resize(n)
		cols[str(b.id)] = zero
	if total <= 0.000001:
		return {}
	var mixed := 0
	for i in n:
		var p: Vector2 = verts[i]
		var best_d := INF
		var best_seg := 0
		var best_u := 0.0
		for j in m:
			var a: Vector2 = starts[j]
			var d: Vector2 = ends[j] - a
			var l2: float = d.length_squared()
			var u: float = 0.0 if l2 <= 0.0000001 else clampf((p - a).dot(d) / l2, 0.0, 1.0)
			var dd: float = (p - (a + d * u)).length_squared()
			if dd < best_d:
				best_d = dd
				best_seg = j
				best_u = u
		var k: int = best_seg
		var u: float = best_u
		var id_cur := str(chain_bones[k].id)
		if u < 0.5:
			if k == 0:
				var a0: PackedFloat32Array = cols[id_cur]
				a0[i] = 1.0
				cols[id_cur] = a0
			else:
				var id_prev := str(chain_bones[k - 1].id)
				var ap: PackedFloat32Array = cols[id_prev]
				var ac: PackedFloat32Array = cols[id_cur]
				ap[i] = 0.5 - u
				ac[i] = 0.5 + u
				cols[id_prev] = ap
				cols[id_cur] = ac
				mixed += 1
		else:
			if k == m - 1:
				var al: PackedFloat32Array = cols[id_cur]
				al[i] = 1.0
				cols[id_cur] = al
			elif u <= 0.5 + 0.0000001:
				# 恰好位于骨段中点：下一根骨权重为 0，不计作“双骨混合顶点”。
				var am: PackedFloat32Array = cols[id_cur]
				am[i] = 1.0
				cols[id_cur] = am
			else:
				var id_next := str(chain_bones[k + 1].id)
				var ac2: PackedFloat32Array = cols[id_cur]
				var an: PackedFloat32Array = cols[id_next]
				ac2[i] = 1.5 - u
				an[i] = u - 0.5
				cols[id_cur] = ac2
				cols[id_next] = an
				mixed += 1
	var out: Dictionary = {}
	for b in chain_bones:
		var bid := str(b.id)
		var a: PackedFloat32Array = cols[bid]
		var used := false
		for w in a:
			if w > 0.000001:
				used = true
				break
		if used:
			out[bid] = a
	return {"weights": out, "mixed": mixed, "max_influences": 2 if mixed > 0 else 1,
		"names": names, "total_length": total}


## 自动关节带：带外严格 100% 自身骨，带内仅混入父骨。
## 父权重按两骨段距离连续变化，并封顶 MAX_PARENT_BLEND；绝不混入祖父/兄弟骨。
## feather 仅由用户显式设置时才把过渡带扩到真实重叠之外。
## 真实重叠区内按“到最近非重叠像素的距离”自动衰减，保证边界权重连续。
func _band_parent_weights(verts: PackedVector2Array, own_img: Image, parent_img: Image, self_id: String, parent_id: String, overlap_rect: Rect2, feather: float) -> Dictionary:
	var self_b := find_bone(self_id)
	var parent_b := find_bone(parent_id)
	if self_b.is_empty() or parent_b.is_empty():
		return {}
	var n := verts.size()
	var self_arr := PackedFloat32Array()
	var parent_arr := PackedFloat32Array()
	self_arr.resize(n)
	parent_arr.resize(n)
	var soft_grow: float = clampf(feather, 0.0, 64.0)
	var expanded: Rect2 = overlap_rect.grow(soft_grow) if overlap_rect.has_area() else Rect2()
	var mixed := 0
	var max_parent := 0.0
	var a0: Vector2 = self_b.origin
	var ae: Vector2 = a0 + Vector2.from_angle(float(self_b.angle)) * float(self_b.length)
	var p0: Vector2 = parent_b.origin
	var pe: Vector2 = p0 + Vector2.from_angle(float(parent_b.angle)) * float(parent_b.length)
	for i in n:
		var p: Vector2 = verts[i]
		self_arr[i] = 1.0
		parent_arr[i] = 0.0
		if not expanded.has_area() or not expanded.has_point(p):
			continue
		var gate := 1.0
		var in_raw: bool = overlap_rect.has_point(p)
		if in_raw:
			if own_img == null or parent_img == null:
				continue
			var px: int = clampi(int(round(p.x)), 0, mini(own_img.get_width(), parent_img.get_width()) - 1)
			var py: int = clampi(int(round(p.y)), 0, mini(own_img.get_height(), parent_img.get_height()) - 1)
			if own_img.get_pixel(px, py).a8 <= 16 or parent_img.get_pixel(px, py).a8 <= 16:
				continue
		elif soft_grow > 0.0:
			# 距真实重叠矩形最近的边界距离，用于用户显式羽化。
			var dx: float = maxf(maxf(overlap_rect.position.x - p.x, p.x - overlap_rect.end.x), 0.0)
			var dy: float = maxf(maxf(overlap_rect.position.y - p.y, p.y - overlap_rect.end.y), 0.0)
			gate = 1.0 - _smooth(clampf(sqrt(dx * dx + dy * dy) / maxf(soft_grow, 0.001), 0.0, 1.0))
			if gate <= 0.0001:
				continue
		var ds: float = _dist_point_segment(p, a0, ae)
		var dp: float = _dist_point_segment(p, p0, pe)
		var ws: float = pow(1.0 / (ds + 3.0), 2.0)
		var wp: float = pow(1.0 / (dp + 3.0), 2.0)
		var pp: float = minf(0.55, (wp / maxf(ws + wp, 0.000001)) * gate)
		if in_raw and own_img != null and parent_img != null:
			var edge_dist: float = _band_edge_distance(p, own_img, parent_img, overlap_rect, BAND_EDGE_TAPER)
			pp *= _smooth(clampf(edge_dist / BAND_EDGE_TAPER, 0.0, 1.0))
		if pp > 0.0001:
			parent_arr[i] = pp
			self_arr[i] = 1.0 - pp
			mixed += 1
			max_parent = maxf(max_parent, pp)
	self_arr.resize(n)
	parent_arr.resize(n)
	var out: Dictionary = {self_id: self_arr}
	if mixed > 0:
		out[parent_id] = parent_arr
	return {"weights": out, "mixed": mixed, "max_parent": max_parent}


## 从图像像素中心出发，到最近“非双不透明重叠像素”的欧氏距离（最多搜索 radius 像素）。
## 源素材是清晰裁切，alpha 二值；连续性由这里的距离场提供，而不是篡改透明度。
static func _band_edge_distance(p: Vector2, own_img: Image, parent_img: Image, raw: Rect2, radius: float) -> float:
	var cx: int = int(round(p.x))
	var cy: int = int(round(p.y))
	var r: int = int(ceil(radius))
	var limit_sq: float = (radius + 1.0) * (radius + 1.0)
	var best_sq: float = limit_sq
	var iw: int = mini(own_img.get_width(), parent_img.get_width())
	var ih: int = mini(own_img.get_height(), parent_img.get_height())
	for oy in range(-r, r + 1):
		var py: int = cy + oy
		for ox in range(-r, r + 1):
			var d2: float = float(ox * ox + oy * oy)
			if d2 >= best_sq:
				continue
			var px: int = cx + ox
			var ok: bool = px >= 0 and py >= 0 and px < iw and py < ih and raw.has_point(Vector2(px, py))
			if ok:
				ok = own_img.get_pixel(px, py).a8 > 16 and parent_img.get_pixel(px, py).a8 > 16
			if not ok:
				best_sq = d2
	return sqrt(best_sq)


func _cape_weights(verts: PackedVector2Array, img: Image, slot: Dictionary) -> Dictionary:
	var geom := RigGeometry.analyze(img)
	var frame := RigGeometry.cape_frame(geom)
	var attach: Vector2 = frame.attach
	var flow_dir: Vector2 = frame.dir
	var flow_extent: float = maxf(1.0, float(frame.extent))
	var b_up := find_bone_by_name("披风骨")
	var b_down := find_bone_by_name("披风下骨")
	var b_spine := find_bone_by_name("脊椎")
	if b_up.is_empty():
		b_up = find_bone(str(slot.get("attachments", [{}])[0].get("bone_id", "")))
	if b_up.is_empty() and not bones.is_empty():
		b_up = bones[0]
	if b_down.is_empty() and not bones.is_empty():
		b_down = bones[0]
	if b_spine.is_empty():
		b_spine = b_up
	var n := verts.size()
	var spine_w := PackedFloat32Array()
	var down_w := PackedFloat32Array()
	var up_w := PackedFloat32Array()
	spine_w.resize(n)
	down_w.resize(n)
	up_w.resize(n)
	for i in n:
		var u: float = clampf((verts[i] - attach).dot(flow_dir) / flow_extent, 0.0, 1.0)
		var ws := 1.0 - _smooth(clampf(u / 0.30, 0.0, 1.0))
		var wd := _smooth(clampf((u - 0.35) / 0.45, 0.0, 1.0)) * (1.0 - ws)
		var wu := maxf(0.0, 1.0 - ws - wd)
		var total := ws + wd + wu
		if total < 0.00001:
			wu = 1.0
			total = 1.0
		spine_w[i] = ws / total
		down_w[i] = wd / total
		up_w[i] = wu / total
	var out: Dictionary = {}
	out[b_up.id] = up_w
	if b_down.id != b_up.id:
		out[b_down.id] = down_w
	else:
		for i in n:
			up_w[i] += down_w[i]
		out[b_up.id] = up_w
	if not b_spine.is_empty():
		if b_spine.id != b_up.id:
			out[b_spine.id] = spine_w
		else:
			var mixed: PackedFloat32Array = out[b_up.id]
			for i in n:
				mixed[i] += spine_w[i]
			out[b_up.id] = mixed
	return out


func _candidate_bones(role: String) -> Array:
	var names: Array = []
	match role:
		"torso": names = ["胯骨", "脊椎", "颈椎"]
		"neck": names = ["脊椎", "颈椎", "头骨"]
		"pelvis": names = ["胯骨", "脊椎", "右大腿骨", "左大腿骨"]
		"head": names = ["颈椎", "头骨"]
		"hair", "hair_back": names = ["头骨", "颈椎"]
		"thigh_R": names = ["胯骨", "右大腿骨", "右小腿骨"]
		"shin_R": names = ["右大腿骨", "右小腿骨", "右脚骨"]
		"foot_R": names = ["右小腿骨", "右脚骨"]
		"thigh_L": names = ["胯骨", "左大腿骨", "左小腿骨"]
		"shin_L": names = ["左大腿骨", "左小腿骨", "左脚骨"]
		"foot_L": names = ["左小腿骨", "左脚骨"]
		"upper_arm_R": names = ["脊椎", "右大臂骨", "右前臂骨"]
		"forearm_R", "hand_R": names = ["右大臂骨", "右前臂骨"]
		"upper_arm_L": names = ["脊椎", "左大臂骨", "左前臂骨"]
		"forearm_L", "hand_L": names = ["左大臂骨", "左前臂骨"]
	var out: Array = []
	for nm in names:
		var b := find_bone_by_name(nm)
		if not b.is_empty():
			out.append(b)
	if out.is_empty():
		for b in bones:
			out.append(b)
	return out


static func _dist_point_segment(p: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var l2 := ab.length_squared()
	if l2 < 0.00001:
		return p.distance_to(a)
	var t := clampf((p - a).dot(ab) / l2, 0.0, 1.0)
	return p.distance_to(a + ab * t)


func _soft_weights(verts: PackedVector2Array, role: String) -> Dictionary:
	var cands := _candidate_bones(role)
	var n := verts.size()
	var out: Dictionary = {}
	if cands.size() == 1:
		var arr := PackedFloat32Array()
		arr.resize(n)
		arr.fill(1.0)
		out[cands[0].id] = arr
		return out
	for b in cands:
		var arr := PackedFloat32Array()
		arr.resize(n)
		arr.fill(0.0)
		out[b.id] = arr
	var k := mini(4, cands.size())
	for i in n:
		var p: Vector2 = verts[i]
		var scores: Array = []
		for b in cands:
			var a: Vector2 = b.origin
			var e: Vector2 = b.origin + Vector2.from_angle(float(b.angle)) * float(b.length)
			var d: float = _dist_point_segment(p, a, e)
			scores.append({"id": b.id, "score": pow(1.0 / (d + 2.5), 6.0)})
		scores.sort_custom(func(x, y): return x.score > y.score)
		var total := 0.0
		for j in k:
			total += float(scores[j].score)
		if total <= 0.0:
			var only: PackedFloat32Array = out[scores[0].id]
			only[i] = 1.0
			out[scores[0].id] = only
			continue
		for j in k:
			var arr_k: PackedFloat32Array = out[scores[j].id]
			arr_k[i] = float(scores[j].score) / total
			out[scores[j].id] = arr_k
	# 移除全零的通道，避免无意义导出。
	for bid in out.keys():
		var any_nonzero := false
		for w in out[bid]:
			if w > 0.000001:
				any_nonzero = true
				break
		if not any_nonzero:
			out.erase(bid)
	return out


func rebuild_bindings(only_auto: bool = false, force: bool = false) -> Array:
	var warnings: Array = []
	for s in slots:
		for a in s.attachments:
			# 手工来源永不因自动重绑/模板处理被覆盖；显式 force 才可重置。
			if not force and str(a.get("weight_source", "auto")) in ["manual", "mixed"]:
				warnings.append("槽位「%s」保留手工权重；如需重置请使用「恢复自动权重」" % s.name)
				continue
			_rebind_one(s, a)
			a["weight_source"] = "auto"
			if a.get("mesh", {}).get("verts", PackedVector2Array()).is_empty():
				warnings.append("槽位「%s」没有可用贴图或目标骨骼" % s.name)
	return warnings


func reset_attachment_auto(slot_id: String, att_id: String, preserve_locks: bool = true) -> Dictionary:
	var s := find_slot(slot_id)
	var a := find_attachment(slot_id, att_id)
	if s.is_empty() or a.is_empty():
		return {"ok": false, "error": "槽位或附件不存在"}
	var backup: Dictionary = a.duplicate(true)
	var old_mesh: Dictionary = a.get("mesh", {})
	var old_w: Dictionary = old_mesh.get("weights", {})
	var old_n: int = old_mesh.get("verts", PackedVector2Array()).size()
	var locks: Array = a.get("weight_locks", []).duplicate()
	a["topology_edited"] = false
	_rebind_one(s, a)
	a["weight_source"] = "auto"
	var mesh: Dictionary = a.get("mesh", {})
	var new_n: int = mesh.get("verts", PackedVector2Array()).size()
	if preserve_locks and not locks.is_empty():
		if new_n != old_n:
			# 拓扑变化时锁定组的位置已不可一一对应：还原并明确提示，不悄悄套错权重。
			a.clear()
			a.merge(backup)
			return {"ok": false, "error": "拓扑已变化，锁定权重无法逐点对应；请先确认解锁", "preserved": []}
		var weights: Dictionary = mesh.weights
		var preserved: Array = []
		for bid in locks:
			if not old_w.has(bid):
				continue
			var src: PackedFloat32Array = old_w[bid]
			if src.size() != new_n:
				continue
			var copy := PackedFloat32Array()
			copy.resize(new_n)
			copy.fill(0.0)
			for i in new_n:
				copy[i] = maxf(0.0, src[i])
			weights[bid] = copy
			preserved.append(bid)
		if not preserved.is_empty():
			for i in new_n:
				var locked_sum := 0.0
				for bid in preserved:
					locked_sum += float(weights[bid][i])
				if locked_sum <= 0.000001:
					continue
				var remain: float = maxf(0.0, 1.0 - locked_sum)
				if locked_sum > 1.000001:
					for bid in preserved:
						var arrn: PackedFloat32Array = weights[bid]
						arrn[i] = arrn[i] / locked_sum
						weights[bid] = arrn
					for bid in weights.keys():
						if bid in preserved:
							continue
						var zero: PackedFloat32Array = weights[bid]
						zero[i] = 0.0
						weights[bid] = zero
					continue
				var other_sum := 0.0
				for bid in weights.keys():
					if not bid in preserved:
						other_sum += float(weights[bid][i])
				for bid in weights.keys():
					if bid in preserved:
						continue
					var ar: PackedFloat32Array = weights[bid]
					ar[i] = (ar[i] / other_sum * remain) if other_sum > 0.000001 else 0.0
					weights[bid] = ar
			mesh["weights"] = weights
			_trim_all_weights(mesh)
			a["mesh"] = mesh
			a["weight_source"] = "mixed"
			a["weight_locks"] = locks
			return {"ok": true, "error": "", "preserved": preserved}
	return {"ok": true, "error": "", "preserved": []}


func _trim_all_weights(mesh: Dictionary) -> void:
	var n: int = mesh.get("verts", PackedVector2Array()).size()
	for i in n:
		_trim_weights(mesh, i)


func set_weight_lock(slot_id: String, att_id: String, bone_id: String, locked: bool) -> void:
	var a := find_attachment(slot_id, att_id)
	if a.is_empty():
		return
	var locks: Array = a.get("weight_locks", [])
	if locked and not bone_id in locks:
		locks.append(bone_id)
	elif not locked:
		locks.erase(bone_id)
	a["weight_locks"] = locks


func _normalize_mesh_weights(mesh: Dictionary, vertex_index: int) -> void:
	var weights: Dictionary = mesh.weights
	var total := 0.0
	for bid in weights.keys():
		var arr: PackedFloat32Array = weights[bid]
		if vertex_index < arr.size():
			var w := maxf(0.0, arr[vertex_index])
			total += w
	if total < 0.000001:
		# 全零顶点兜底：权重集中到任意第一通道。
		for bid in weights.keys():
			var arr2: PackedFloat32Array = weights[bid]
			if vertex_index < arr2.size():
				arr2[vertex_index] = 1.0
				weights[bid] = arr2
				break
		return
	if absf(total - 1.0) < 0.000001:
		return
	for bid in weights.keys():
		var arr3: PackedFloat32Array = weights[bid]
		if vertex_index < arr3.size():
			arr3[vertex_index] = arr3[vertex_index] / total
			weights[bid] = arr3


static func _get_weight(weights: Dictionary, bone_id: String, index: int) -> float:
	if not weights.has(bone_id):
		return 0.0
	var arr: PackedFloat32Array = weights[bone_id]
	return float(arr[index]) if index >= 0 and index < arr.size() else 0.0


static func _set_weight(weights: Dictionary, bone_id: String, index: int, value: float) -> void:
	if not weights.has(bone_id):
		return
	var arr: PackedFloat32Array = weights[bone_id]
	if index >= 0 and index < arr.size():
		arr[index] = value
		weights[bone_id] = arr


## 权重画笔。radius 和画布单位一致，strength 0..1。hardness < 0 保留旧版线性衰减；
## hardness 0..1 时，中心实心区之后平滑衰减。返回受影响顶点数。
func paint_weights(slot_id: String, att_id: String, bone_id: String, center: Vector2, radius: float, strength: float, erase: bool = false, hardness: float = -1.0) -> int:
	var a := find_attachment(slot_id, att_id)
	var s := find_slot(slot_id)
	if a.is_empty() or find_bone(bone_id).is_empty() or radius <= 0.0:
		return 0
	var mesh: Dictionary = a.get("mesh", {})
	var verts: PackedVector2Array = mesh.get("verts", PackedVector2Array())
	if verts.is_empty():
		return 0
	var weights: Dictionary = mesh.weights
	if weights.is_empty():
		return 0
	if not weights.has(bone_id):
		var zero := PackedFloat32Array()
		zero.resize(verts.size())
		zero.fill(0.0)
		weights[bone_id] = zero
	var affected := 0
	var others: Array = []
	for bid in weights.keys():
		if bid != bone_id:
			others.append(bid)
	for i in verts.size():
		var d: float = center.distance_to(verts[i])
		if d >= radius:
			continue
		var f: float = 1.0 - d / radius
		if hardness >= 0.0:
			var inner: float = radius * clampf(1.0 - hardness, 0.0, 0.98)
			f = 1.0 if d <= inner else 1.0 - smoothstep(inner, radius, d)
		f = f * f * clampf(strength, 0.0, 1.0)
		if f <= 0.0:
			continue
		var old_w: float = _get_weight(weights, bone_id, i)
		var new_w := old_w * (1.0 - f) if erase else old_w + f * (1.0 - old_w)
		var old_remain := maxf(0.0, 1.0 - old_w)
		var new_remain := maxf(0.0, 1.0 - new_w)
		if not erase and others.is_empty():
			continue
		if erase and old_w >= 0.999999 and others.is_empty():
			continue
		# 其他骨骼按原有比例缩放；若原来全在本骨上，则补给第一个其他骨。
		for bid in others:
			var o: float = _get_weight(weights, bid, i)
			var scaled: float = (o / old_remain * new_remain) if old_remain > 0.000001 else 0.0
			_set_weight(weights, bid, i, scaled)
		if old_remain <= 0.000001 and new_remain > 0.000001 and not others.is_empty():
			_set_weight(weights, str(others[0]), i, new_remain)
		_set_weight(weights, bone_id, i, new_w)
		if erase and old_w >= 0.999999 and not others.is_empty():
			# 擦除到无剩余权重时退化为其他骨，防止未加权顶点。
			pass
		_trim_weights(mesh, i)
		affected += 1
	mesh["weights"] = weights
	a["mesh"] = mesh
	if affected > 0 and not erase:
		a["deform"] = "soft"
		if s.has("deform_mode"):
			s["deform_mode"] = "soft"
	if affected > 0:
		a["weight_source"] = "manual"
	return affected


func _trim_weights(mesh: Dictionary, i: int) -> void:
	var weights: Dictionary = mesh.weights
	var arr: Array = []
	for bid in weights.keys():
		arr.append({"id": bid, "w": maxf(0.0, float(weights[bid][i]))})
	arr.sort_custom(func(x, y): return x.w > y.w)
	for j in arr.size():
		var w: float = arr[j].w if j < 4 else 0.0
		var bid: String = arr[j].id
		var a: PackedFloat32Array = weights[bid]
		a[i] = w
		weights[bid] = a
	_normalize_mesh_weights(mesh, i)
	# 清理被裁到全零的骨通道。
	for bid in weights.keys():
		var aa: PackedFloat32Array = weights[bid]
		var any := false
		for w in aa:
			if w > 0.000001:
				any = true
				break
		if not any:
			weights.erase(bid)


func smooth_attachment_weights(slot_id: String, att_id: String, iterations: int = 1) -> void:
	var a := find_attachment(slot_id, att_id)
	if a.is_empty():
		return
	var mesh: Dictionary = a.get("mesh", {})
	var verts: PackedVector2Array = mesh.get("verts", PackedVector2Array())
	var tris: Array = mesh.get("tris", [])
	if verts.is_empty() or tris.is_empty():
		return
	var weights: Dictionary = mesh.weights
	var neighbors: Array = []
	neighbors.resize(verts.size())
	for i in verts.size():
		neighbors[i] = {}
	for tri in tris:
		for j in 3:
			var a_i: int = tri[j]
			var b_i: int = tri[(j + 1) % 3]
			neighbors[a_i][b_i] = true
			neighbors[b_i][a_i] = true
	for _it in iterations:
		var new_weights: Dictionary = {}
		for bid in weights.keys():
			var src: PackedFloat32Array = weights[bid]
			var dst := PackedFloat32Array()
			dst.resize(src.size())
			for i in src.size():
				var nb: Dictionary = neighbors[i]
				var sum := src[i] * 0.5
				var cnt := 1
				for j in nb.keys():
					sum += src[j]
					cnt += 1
				dst[i] = sum / float(cnt)
			new_weights[bid] = dst
		weights = new_weights
	mesh.weights = weights
	for i in verts.size():
		_trim_weights(mesh, i)
	a["mesh"] = mesh
	a["weight_source"] = "manual"


# ===========================================================================
# 动画
# ===========================================================================

func _normalize_animations() -> void:
	for an in animations:
		if not an.has("tracks"):
			an["tracks"] = []
		if not an.has("events"):
			an["events"] = []
		for tr in an.tracks:
			if not tr.has("keys"):
				tr["keys"] = []
			for key in tr.keys:
				if not key.has("interp"):
					key["interp"] = "linear"
				if not key.has("out_handle"):
					key["out_handle"] = [0.33, 0.0]
				if not key.has("in_handle"):
					key["in_handle"] = [-0.33, 0.0]


func find_animation(id: String) -> Dictionary:
	for an in animations:
		if an.id == id:
			return an
	return {}


func add_animation(anim_name: String = "", duration: float = 1.0, loop: bool = true) -> String:
	var aid := _new_id("anim")
	var nm := anim_name.strip_edges()
	if nm == "":
		nm = "动画 %d" % (animations.size() + 1)
	animations.append({"id": aid, "name": nm, "duration": maxf(0.01, duration), "loop": loop, "tracks": [], "events": []})
	return aid


func ensure_track(anim: Dictionary, bone_id: String, type: String = "rotation") -> Dictionary:
	for tr in anim.tracks:
		if tr.get("bone_id", "") == bone_id and tr.get("type", "rotation") == type:
			return tr
	var tr2 := {"id": _new_id("track"), "bone_id": bone_id, "type": type, "keys": []}
	anim.tracks.append(tr2)
	return tr2


func set_key(anim_id: String, bone_id: String, type: String, time: float, value, interp: String = "bezier") -> Dictionary:
	var anim := find_animation(anim_id)
	if anim.is_empty() or find_bone(bone_id).is_empty():
		return {}
	var tr := ensure_track(anim, bone_id, type)
	var t: float = clampf(time, 0.0, float(anim.duration))
	var key := {
		"time": t, "value": value, "interp": interp,
		"out_handle": [0.33, 0.0], "in_handle": [-0.33, 0.0],
	}
	for i in tr.keys.size():
		if absf(float(tr.keys[i].time) - t) < 0.0001:
			tr.keys[i] = key
			return key
	tr.keys.append(key)
	tr.keys.sort_custom(func(x, y): return float(x.time) < float(y.time))
	return key


func remove_key(anim_id: String, track_id: String, time: float) -> bool:
	var anim := find_animation(anim_id)
	if anim.is_empty():
		return false
	for ti in anim.tracks.size():
		var tr: Dictionary = anim.tracks[ti]
		if tr.id != track_id:
			continue
		for i in tr.keys.size():
			if absf(float(tr.keys[i].time) - time) < 0.0001:
				tr.keys.remove_at(i)
				if tr.keys.is_empty():
					anim.tracks.remove_at(ti)
				return true
	return false


static func _cubic(p0: float, p1: float, p2: float, p3: float, u: float) -> float:
	var v := 1.0 - u
	return v * v * v * p0 + 3.0 * v * v * u * p1 + 3.0 * v * u * u * p2 + u * u * u * p3


static func _lerp_value(a, b, t: float):
	if typeof(a) == TYPE_VECTOR2 or typeof(b) == TYPE_VECTOR2:
		return (a as Vector2).lerp(b as Vector2, t)
	if typeof(a) == TYPE_ARRAY and typeof(b) == TYPE_ARRAY:
		var out: Array = []
		var n: int = mini(a.size(), b.size())
		for i in n:
			out.append(lerpf(float(a[i]), float(b[i]), t))
		return out
	return lerpf(float(a), float(b), t)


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
		if t1 - t0 < 0.000001:
			return k1.value
		var f: float = (time - t0) / (t1 - t0)
		var interp := str(k0.get("interp", "linear"))
		if interp == "stepped":
			return k0.value
		if interp == "bezier" and (typeof(k0.value) != TYPE_VECTOR2) and (typeof(k0.value) != TYPE_ARRAY):
			var o = k0.get("out_handle", [0.33, 0.0])
			var ih = k1.get("in_handle", [-0.33, 0.0])
			var ox: float = clampf(float(o[0]), 0.0, 1.0)
			var iy: float = float(ih[1])
			var ix: float = clampf(1.0 + float(ih[0]), 0.0, 1.0)
			var v0 := float(k0.value)
			var v1 := float(k1.value)
			var y0 := v0
			var y3 := v1
			var y1 := v0 + float(o[1])
			var y2 := v1 + iy
			# x(u) 为单调三次曲线；用二分法反解参数 u，保证时间匀速。
			var lo := 0.0
			var hi := 1.0
			for _j in 24:
				var mid := (lo + hi) * 0.5
				var xm := _cubic(0.0, ox, ix, 1.0, mid)
				if xm < f:
					lo = mid
				else:
					hi = mid
			return _cubic(y0, y1, y2, y3, (lo + hi) * 0.5)
		return _lerp_value(k0.value, k1.value, f)
	return keys[keys.size() - 1].value


func sample_animation(anim_id: String, time: float) -> Dictionary:
	var pose: Dictionary = {}
	var anim := find_animation(anim_id)
	if anim.is_empty():
		return pose
	for tr in anim.tracks:
		var bid := str(tr.get("bone_id", ""))
		if find_bone(bid).is_empty():
			continue
		var val = sample_keys(tr.get("keys", []), time)
		if val == null:
			continue
		if not pose.has(bid):
			pose[bid] = {"rotation": 0.0, "position": Vector2.ZERO, "scale": Vector2.ONE, "shear": 0.0}
		var typ := str(tr.get("type", "rotation"))
		if typ == "rotation":
			pose[bid]["rotation"] = float(val)
		elif typ == "position":
			# 运行数据保存为 [x,y]，进入求解器前转换为 Vector2。
			if typeof(val) == TYPE_ARRAY:
				pose[bid]["position"] = Vector2(float(val[0]), float(val[1]))
			else:
				pose[bid]["position"] = val
		elif typ == "scale":
			if typeof(val) == TYPE_ARRAY:
				pose[bid]["scale"] = Vector2(float(val[0]), float(val[1]))
			else:
				pose[bid]["scale"] = val
		elif typ == "shear":
			pose[bid]["shear"] = float(val)
	return pose


func add_event(anim_id: String, time: float, event_name: String, payload: String = "") -> bool:
	var anim := find_animation(anim_id)
	if anim.is_empty() or event_name.strip_edges() == "":
		return false
	anim.events.append({"time": clampf(time, 0.0, float(anim.duration)), "name": event_name.strip_edges(), "data": payload})
	anim.events.sort_custom(func(x, y): return float(x.time) < float(y.time))
	return true


# ===========================================================================
# 校验 / 保存
# ===========================================================================

func validate() -> Dictionary:
	var errors: Array = []
	var warnings: Array = []
	var bone_ids: Dictionary = {}
	for b in bones:
		if bone_ids.has(b.id):
			errors.append("骨骼 ID 重复：" + str(b.id))
		bone_ids[b.id] = true
	for b in bones:
		if str(b.parent) != "" and not bone_ids.has(b.parent):
			errors.append("骨骼「%s」的父级不存在" % b.name)
		# 环检测
		var seen: Dictionary = {}
		var cur := str(b.id)
		var guard := 0
		while cur != "" and guard <= bones.size() + 1:
			if seen.has(cur):
				errors.append("骨骼层级存在环：" + str(b.name))
				break
			seen[cur] = true
			var fb := find_bone(cur)
			cur = str(fb.get("parent", "")) if not fb.is_empty() else ""
			guard += 1
		if not [b.origin.x, b.origin.y, b.angle, b.length].all(func(v): return is_finite(float(v))):
			errors.append("骨骼「%s」含非有限数值" % b.name)
	for s in slots:
		var col: Color = s.get("color", Color.WHITE)
		if not is_finite(col.r + col.g + col.b + col.a):
			errors.append("槽位「%s」颜色无效" % s.name)
		var current := str(s.get("current_attachment", ""))
		if not s.attachments.is_empty():
			var found_cur := false
			for a in s.attachments:
				if a.id == current:
					found_cur = true
			if not found_cur:
				errors.append("槽位「%s」当前附件 ID 无效" % s.name)
		for a in s.attachments:
			if not assets.has(a.asset_id):
				errors.append("附件「%s」引用不存在的素材" % a.name)
				continue
			var mesh: Dictionary = a.get("mesh", {})
			if mesh.is_empty():
				warnings.append("附件「%s」尚未绑定网格" % a.name)
				continue
			var n: int = mesh.verts.size()
			if mesh.uvs.size() != n:
				errors.append("附件「%s」顶点与 UV 数量不一致" % a.name)
			for tri in mesh.tris:
				if tri.size() != 3:
					errors.append("附件「%s」存在非三角形面" % a.name)
					continue
				for idx in tri:
					if idx < 0 or idx >= n:
						errors.append("附件「%s」三角索引越界" % a.name)
						break
			for bid in mesh.weights.keys():
				if not bone_ids.has(bid):
					errors.append("附件「%s」权重引用不存在的骨骼" % a.name)
				var arr: PackedFloat32Array = mesh.weights[bid]
				if arr.size() != n:
					errors.append("附件「%s」权重长度与顶点数不一致" % a.name)
			for i in n:
				var sum := 0.0
				var positive := 0
				for bid in mesh.weights.keys():
					var arr2: PackedFloat32Array = mesh.weights[bid]
					if i < arr2.size():
						var w := float(arr2[i])
						if not is_finite(w) or w < -0.00001:
							errors.append("附件「%s」含非法权重" % a.name)
							break
						if w > 0.00001:
							positive += 1
						sum += maxf(0.0, w)
				if positive == 0 and not mesh.weights.is_empty():
					errors.append("附件「%s」存在没有权重的顶点 %d" % [a.name, i])
					break
				if absf(sum - 1.0) > 0.002:
					errors.append("附件「%s」顶点 %d 权重和不为 1" % [a.name, i])
					break
			if _effective_mode(a, str(s.get("role", "unknown")), s) == "chain":
				var cbi: Dictionary = a.get("band_info", {})
				if resolved_soft_chain(str(s.id)).size() < 2 or str(cbi.get("policy", "")) == "chain_invalid":
					warnings.append("槽位「%s」的均匀软链至少需要两根有效骨骼（从近端到远端）" % s.name)
				elif int(cbi.get("max_influences", 0)) > 2:
					warnings.append("槽位「%s」的均匀软链超过 2 骨影响" % s.name)
			if _effective_mode(a, str(s.get("role", "unknown")), s) == "soft" and BAND_SOFT_ROLES.has(str(s.get("role", ""))):
				var bi: Dictionary = a.get("band_info", {})
				var info_tag := "槽位「%s」" % s.name
				if str(bi.get("policy", "")) == "band_parent_missing":
					warnings.append(info_tag + "需要父槽位重叠，但未找到父槽位或父骨；目前整片只跟随自身骨")
				elif str(bi.get("policy", "")) == "band_parent":
					var ov_px: int = int(bi.get("overlap_pixels", 0))
					var mix_v: int = int(bi.get("mixed_vertices", 0))
					if ov_px <= 0:
						warnings.append(info_tag + "未检测到与父槽位的透明重叠，关节带无法自动生成")
					elif ov_px < 24:
						warnings.append(info_tag + "与父槽位的透明重叠仅 %d px，建议检查切片覆盖或手动补权重" % ov_px)
					elif mix_v <= 0:
						warnings.append(info_tag + "重叠区没有顶点落入，关节带为空；可调小网格间距或启用手动权重")
				elif str(a.get("weight_source", "auto")) == "auto":
					warnings.append(info_tag + "尚未生成关节带，请重新自动绑定")
	animations = animations.filter(func(an): return typeof(an) == TYPE_DICTIONARY)
	for an in animations:
		for tr in an.tracks:
			if not bone_ids.has(tr.get("bone_id", "")):
				errors.append("动画「%s」的轨道引用不存在骨骼" % an.get("name", ""))
			for key in tr.get("keys", []):
				if not is_finite(float(key.get("time", 0.0))):
					errors.append("动画「%s」含非法时间" % an.get("name", ""))
					break
	# v2.3.1 外观套装：皮肤只是“槽位 → 该槽位已有附件”的组合记录，不复制素材、不改绑定。
	var seen_skin_names: Dictionary = {}
	var seen_skin_ids: Dictionary = {}
	for sk in skins:
		if typeof(sk) != TYPE_DICTIONARY:
			warnings.append("外观套装列表含无效条目，已忽略")
			continue
		var sk_id := str(sk.get("id", ""))
		var sk_name := str(sk.get("name", ""))
		if sk_id == "" or seen_skin_ids.has(sk_id):
			errors.append("外观套装 ID 为空或重复：" + sk_name)
		seen_skin_ids[sk_id] = true
		if sk_name.strip_edges() == "" or seen_skin_names.has(sk_name):
			errors.append("外观套装名称为空或重复：" + sk_name)
		seen_skin_names[sk_name] = true
		var mapping = sk.get("slots", {})
		if typeof(mapping) != TYPE_DICTIONARY or mapping.is_empty():
			warnings.append("外观套装「%s」没有覆盖任何槽位" % sk_name)
			continue
		for sid in mapping.keys():
			var sk_slot := find_slot(str(sid))
			if sk_slot.is_empty():
				warnings.append("外观套装「%s」引用了已删除的槽位" % sk_name)
			elif find_attachment(str(sid), str(mapping[sid])).is_empty():
				warnings.append("外观套装「%s」在槽位「%s」引用了不存在的附件" % [sk_name, str(sk_slot.get("name", sid))])
	return {"errors": errors, "warnings": warnings}


# ===========================================================================
# v2.3.1 外观套装（换肤）：记录与切回各槽位已有附件组合
# ===========================================================================

func skin_unique_name(base: String = "套装", except_id: String = "") -> String:
	var candidate := base.strip_edges()
	if candidate == "":
		candidate = "套装"
	var n := 2
	while true:
		var clash := false
		for sk in skins:
			if typeof(sk) == TYPE_DICTIONARY and str(sk.get("id", "")) != except_id and str(sk.get("name", "")) == candidate:
				clash = true
				break
		if not clash:
			return candidate
		candidate = "%s %d" % [base, n]
		n += 1
	return candidate


func find_skin(skin_id_or_name: String) -> Dictionary:
	for sk in skins:
		if typeof(sk) == TYPE_DICTIONARY and (str(sk.get("id", "")) == skin_id_or_name or str(sk.get("name", "")) == skin_id_or_name):
			return sk
	return {}


## 把文档当前各槽位选中的附件固化成一套可切换外观；只保存引用，不复制图片。
func create_skin_from_current(skin_name: String = "") -> String:
	var mapping: Dictionary = {}
	for s in slots:
		var att := current_attachment(s)
		if not att.is_empty():
			mapping[str(s.id)] = str(att.id)
	if mapping.is_empty():
		return ""
	var sk_id := _new_id("skin")
	var base := skin_name.strip_edges()
	if base == "":
		base = "套装 %d" % (skins.size() + 1)
	skins.append({"id": sk_id, "name": skin_unique_name(base), "slots": mapping})
	return sk_id


func rename_skin(skin_id: String, new_name: String) -> bool:
	var sk := find_skin(skin_id)
	if sk.is_empty():
		return false
	var base := new_name.strip_edges()
	if base == "":
		return false
	sk.name = skin_unique_name(base, str(sk.id))
	return true


func remove_skin(skin_id: String) -> bool:
	for i in skins.size():
		if typeof(skins[i]) == TYPE_DICTIONARY and str(skins[i].get("id", "")) == skin_id:
			skins.remove_at(i)
			return true
	return false


## 把套装引用的附件设为各槽位当前附件；缺槽/缺附件的旧引用跳过，返回实际切换的槽位数。
func apply_skin_to_document(skin_id_or_name: String) -> int:
	var sk := find_skin(skin_id_or_name)
	if sk.is_empty():
		return 0
	var changed := 0
	for sid in sk.get("slots", {}).keys():
		var slot := find_slot(str(sid))
		var att_id := str(sk.slots[sid])
		if slot.is_empty() or find_attachment(str(sid), att_id).is_empty():
			continue
		if str(slot.get("current_attachment", "")) != att_id:
			slot.current_attachment = att_id
			changed += 1
	return changed


func save_to(json_path: String) -> Dictionary:
	if json_path == "":
		return {"ok": false, "error": "路径为空"}
	var check := validate()
	if not check.errors.is_empty():
		return {"ok": false, "error": "数据校验失败：" + "；".join(PackedStringArray(check.errors.slice(0, 5)))}
	var normalized := _normalize_project_path(json_path)
	var dir_abs := normalized.get_base_dir()
	var stem := normalized.get_file().get_basename()
	var asset_dir_name := stem + ".bip"
	var asset_dir := dir_abs.path_join(asset_dir_name)
	var mk := DirAccess.make_dir_recursive_absolute(asset_dir)
	if mk != OK and mk != ERR_ALREADY_EXISTS:
		return {"ok": false, "error": "无法创建素材目录：" + asset_dir}
	for aid in assets.keys():
		var a: Dictionary = assets[aid]
		var rel: String = asset_dir_name + "/" + aid + ".png"
		var full := asset_dir.path_join(aid + ".png")
		var img: Image = a.get("image")
		if img == null:
			return {"ok": false, "error": "素材图片不在内存中：" + str(a.get("name", aid))}
		var err := img.save_png(full)
		if err != OK:
			return {"ok": false, "error": "写入贴图失败：" + full}
		a["file"] = rel
	var dict := to_dict()
	var pretty := JSON.stringify(dict, "\t")
	var tmp_path := normalized + ".tmp"
	var f := FileAccess.open(tmp_path, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "无法写入临时工程文件：" + tmp_path}
	f.store_string(pretty)
	f.close()
	if FileAccess.file_exists(normalized):
		DirAccess.copy_absolute(normalized, normalized + ".bak")
		DirAccess.remove_absolute(normalized)
	var ren := DirAccess.rename_absolute(tmp_path, normalized)
	if ren != OK:
		return {"ok": false, "error": "替换工程文件失败：%s（旧版备份见 .bak）" % normalized}
	base_dir = dir_abs
	return {"ok": true, "path": normalized, "asset_dir": asset_dir}


static func _normalize_project_path(path: String) -> String:
	var lower := path.to_lower()
	if lower.ends_with(".rig.json"):
		return path
	if lower.ends_with(".json"):
		return path.substr(0, path.length() - 5) + ".rig.json"
	return path + ".rig.json"
