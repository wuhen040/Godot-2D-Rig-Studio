class_name DragonBonesImporter
extends RefCounted
## DragonBones 5.5 (*_ske.json) 动作导入 / 人形映射 / rest 增量换算。
## 只消费 DragonBones JSON；不依赖 Node.js、bonebake-2d 或 DragonBones 运行时。
## DragonBones 的 rotateFrame.rotate 已是“相对绑定 rest 的局部角度增量”，
## 因此写入工坊的关键帧直接是相对目标骨骼 rest 的局部角度（单位：度）。

const SKIP := ""
const MAPPING_FORMAT := "rig-workshop.dragonbones-humanoid-mapping"
const MAPPING_VERSION := 1
const CORE_SLOTS := [
	"root", "pelvis", "spine", "neck", "head", "clavicle",
	"upperarm", "lowerarm", "hand", "thigh", "calf", "foot", "ball",
]

const SLOT_CN := {
	"root": "根骨", "pelvis": "骨盆/胯", "spine": "脊柱", "neck": "颈部", "head": "头",
	"clavicle": "锁骨/肩", "upperarm": "上臂", "lowerarm": "前臂", "hand": "手",
	"thigh": "大腿", "calf": "小腿", "foot": "脚", "ball": "脚尖",
}


## 读取并解析 *_ske.json。返回 {ok, error, version, frame_rate, armatures:[...]}。
static func parse_file(path: String) -> Dictionary:
	if path.strip_edges() == "":
		return {"ok": false, "error": "未选择 DragonBones JSON 文件。"}
	if not FileAccess.file_exists(path):
		return {"ok": false, "error": "找不到文件：%s" % path}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "error": "无法读取文件：%s（%s）" % [path, error_string(FileAccess.get_open_error())]}
	var text := f.get_as_text()
	f.close()
	return parse_text(text, path)


static func parse_text(text: String, source_path: String = "") -> Dictionary:
	var parser := JSON.new()
	var perr := parser.parse(text)
	if perr != OK:
		return {
			"ok": false,
			"error": "JSON 解析失败（第 %d 行）：%s" % [parser.get_error_line(), parser.get_error_message()],
		}
	if typeof(parser.data) != TYPE_DICTIONARY:
		return {"ok": false, "error": "不是 DragonBones 骨架 JSON：顶层必须是对象。"}
	var data: Dictionary = parser.data
	var raw_arms = data.get("armature", null)
	if not raw_arms is Array or (raw_arms as Array).is_empty():
		return {"ok": false, "error": "缺少 armature 数组：请选择 DragonBones 导出的 *_ske.json。"}
	var version := str(data.get("version", "未知"))
	var doc_fps := _positive_float(data.get("frameRate"), 24.0)
	var armatures: Array = []
	var warnings: Array = []
	for ai in (raw_arms as Array).size():
		var raw_arm = raw_arms[ai]
		if not raw_arm is Dictionary:
			return {"ok": false, "error": "armature[%d] 不是对象。" % ai}
		var arm_res := _normalize_armature(raw_arm as Dictionary, doc_fps, ai)
		if not bool(arm_res.get("ok", false)):
			return {"ok": false, "error": str(arm_res.get("error", "骨架解析失败。"))}
		var arm: Dictionary = arm_res["armature"]
		armatures.append(arm)
		for w in arm_res.get("warnings", []):
			warnings.append(str(w))
	if armatures.is_empty():
		return {"ok": false, "error": "DragonBones 文件中没有可用骨架。"}
	return {
		"ok": true, "error": "", "version": version, "frame_rate": doc_fps,
		"armatures": armatures, "warnings": warnings, "source_path": source_path,
	}


static func _positive_float(value, fallback: float) -> float:
	var v := _to_float(value, fallback)
	return v if v > 0.0 else fallback


static func _to_float(value, fallback: float = 0.0) -> float:
	if typeof(value) == TYPE_FLOAT or typeof(value) == TYPE_INT:
		return float(value)
	return fallback


static func _normalize_armature(raw_arm: Dictionary, doc_fps: float, arm_index: int) -> Dictionary:
	var raw_bones = raw_arm.get("bone", null)
	if not raw_bones is Array or (raw_bones as Array).is_empty():
		return {"ok": false, "error": "armature[%d]（%s）缺少 bone 数组。" % [arm_index, str(raw_arm.get("name", "?"))]}
	var warnings: Array = []
	var bones: Array = []
	var by_name: Dictionary = {}
	for bi in (raw_bones as Array).size():
		var raw_b = raw_bones[bi]
		if not raw_b is Dictionary:
			return {"ok": false, "error": "bone[%d] 不是对象。" % bi}
		var rb: Dictionary = raw_b
		var nm := str(rb.get("name", "")).strip_edges()
		if nm == "":
			return {"ok": false, "error": "bone[%d] 没有名称。" % bi}
		if by_name.has(nm):
			return {"ok": false, "error": "骨骼名称重复：%s" % nm}
		var tr = rb.get("transform", {})
		if not tr is Dictionary:
			tr = {}
		var td: Dictionary = tr
		var rot := _to_float(td.get("skX"), 0.0)
		var rot_y := _to_float(td.get("skY"), rot)
		if absf(rot_y - rot) > 0.02:
			warnings.append("源骨 %s 的 skX/skY 不等（%.2f/%.2f）；以 skX 作为局部旋转。" % [nm, rot, rot_y])
		var parent := str(rb.get("parent", "")).strip_edges()
		if parent == nm:
			return {"ok": false, "error": "骨骼 %s 的父骨是自身。" % nm}
		var e := {
			"index": bi, "name": nm, "parent": parent,
			"x": _to_float(td.get("x"), 0.0), "y": _to_float(td.get("y"), 0.0),
			"rotation": rot, "skew": rot_y - rot,
			"depth": 0, "children": [], "length": 0.0,
			"slot": "", "side": "", "ord": 0,
		}
		bones.append(e)
		by_name[nm] = e
	# 父骨、环与深度
	for e in bones:
		var pname := str(e.parent)
		if pname == "":
			continue
		if not by_name.has(pname):
			warnings.append("源骨 %s 的父骨 %s 不存在，按根骨处理。" % [str(e.name), pname])
			e["parent"] = ""
			continue
		var pe: Dictionary = by_name[pname]
		if not (pe.children as Array).has(e.name):
			(pe.children as Array).append(str(e.name))
	for e in bones:
		var depth := 0
		var cur := str(e.parent)
		while cur != "":
			depth += 1
			if depth > bones.size() or not by_name.has(cur):
				return {"ok": false, "error": "骨骼父子关系存在环：%s" % str(e.name)}
			cur = str(by_name[cur].parent)
		e["depth"] = depth
	# 深度优先顺序（父先子后），计算 rest 全局矩阵
	var order: Array = []
	for e in bones:
		order.append(e.index)
	order.sort_custom(func(a: int, b: int) -> bool: return int(bones[a].depth) < int(bones[b].depth))
	for idx in order:
		var e2: Dictionary = bones[idx]
		var local := Transform2D(deg_to_rad(float(e2.rotation)), Vector2(float(e2.x), float(e2.y)))
		if str(e2.parent) != "":
			var pe2: Dictionary = by_name[str(e2.parent)]
			e2["world"] = (pe2.world as Transform2D) * local
		else:
			e2["world"] = local
	# 估算源骨长：rest 世界坐标中，该骨原点到首个子骨原点的距离。
	for e in bones:
		var kids: Array = e.children
		if not kids.is_empty():
			var child: Dictionary = by_name[str(kids[0])]
			e["length"] = (e.world as Transform2D).origin.distance_to((child.world as Transform2D).origin)
		else:
			e["length"] = 0.0
		var cls := classify_source(str(e.name))
		e["slot"] = str(cls.get("slot", "other"))
		e["side"] = str(cls.get("side", ""))
		e["ord"] = int(cls.get("ord", 0))
	# 动画
	var arm_fps := _positive_float(raw_arm.get("frameRate"), doc_fps)
	var anims: Array = []
	var raw_anims = raw_arm.get("animation", [])
	if raw_anims is Array:
		for ai in (raw_anims as Array).size():
			var raw_a = raw_anims[ai]
			if not raw_a is Dictionary:
				continue
			var ra: Dictionary = raw_a
			var nm := str(ra.get("name", "动作%d" % ai))
			var dur_frames := int(round(_to_float(ra.get("duration"), 0.0)))
			if dur_frames <= 0:
				warnings.append("动作 %s 的 duration 非法，已忽略该动作。" % nm)
				continue
			var fps := _positive_float(ra.get("frameRate"), arm_fps)
			var pt := int(_to_float(ra.get("playTimes"), 1.0))
			anims.append({
				"index": ai, "name": nm, "fps": fps, "duration_frames": dur_frames,
				"duration": float(dur_frames) / fps, "loop": pt == 0, "raw": ra,
			})
	if anims.is_empty():
		warnings.append("此骨架没有可读取的动画轨道（只有绑定姿态）。")
	return {
		"ok": true, "armature": {
			"index": arm_index, "name": str(raw_arm.get("name", "骨架%d" % arm_index)),
			"type": str(raw_arm.get("type", "")), "fps": arm_fps,
			"bones": bones, "by_name": by_name, "animations": anims,
		}, "warnings": warnings,
	}


## 仅用于默认人形映射的语义分类；源角标 _l/_r 对应角色自身左/右。
static func classify_source(raw_name: String) -> Dictionary:
	var low := raw_name.strip_edges().to_lower()
	var compact := low.replace("_", "").replace("-", "").replace(".", "").replace(" ", "")
	var side := ""
	if low.ends_with("_l") or low.ends_with("left") or low.begins_with("left"):
		side = "L"
	elif low.ends_with("_r") or low.ends_with("right") or low.begins_with("right"):
		side = "R"
	var ord := 0
	var digits := ""
	for ch in low:
		if ch >= "0" and ch <= "9":
			digits += ch
		elif digits != "":
			ord = int(digits)
			digits = ""
	if digits != "":
		ord = int(digits)
	if compact == "root" or compact.begins_with("root") and not compact.contains("leaf"):
		return {"slot": "root", "side": "", "ord": ord}
	for kw in ["leaf", "wing", "feather", "finger", "thumb", "index", "middle", "ring", "pinky", "pinkie", "tip", "end"]:
		if compact.contains(kw):
			return {"slot": "other", "side": side, "ord": ord}
	if compact.contains("clavicle") or compact.contains("collar") or compact.contains("shoulder") or compact.contains("scapula"):
		return {"slot": "clavicle", "side": side, "ord": ord}
	if compact.contains("upperarm") or compact.contains("humerus"):
		return {"slot": "upperarm", "side": side, "ord": ord}
	if compact.contains("lowerarm") or compact.contains("forearm") or compact.contains("elbow"):
		return {"slot": "lowerarm", "side": side, "ord": ord}
	if compact.contains("hand") or compact.contains("wrist"):
		return {"slot": "hand", "side": side, "ord": ord}
	if compact.contains("pelvis") or compact.contains("hips") or compact == "hip":
		return {"slot": "pelvis", "side": "", "ord": ord}
	if compact.contains("spine") or compact.contains("chest") or compact.contains("torso") or compact.contains("ribcage") or compact.contains("abdomen") or compact.contains("waist"):
		return {"slot": "spine", "side": side, "ord": ord}
	if compact.contains("neck"):
		return {"slot": "neck", "side": "", "ord": ord}
	if compact.contains("head"):
		return {"slot": "head", "side": "", "ord": ord}
	if compact.contains("upperleg") or compact.contains("upleg") or compact.contains("thigh"):
		return {"slot": "thigh", "side": side, "ord": ord}
	if compact.contains("calf") or compact.contains("shin") or compact.contains("lowerleg") or compact.contains("knee"):
		return {"slot": "calf", "side": side, "ord": ord}
	if compact.contains("foot") or compact.contains("ankle"):
		return {"slot": "foot", "side": side, "ord": ord}
	if compact.contains("ball") or compact.contains("toe"):
		return {"slot": "ball", "side": side, "ord": ord}
	return {"slot": "other", "side": side, "ord": ord}


## 识别当前工坊骨架的骨名 → 人形槽位。
static func target_role(bone: Dictionary) -> Dictionary:
	var raw := str(bone.get("name", ""))
	var low := raw.to_lower()
	var side := ""
	if raw.contains("左") or low.contains("_l") or low.contains("left"):
		side = "L"
	elif raw.contains("右") or low.contains("_r") or low.contains("right"):
		side = "R"
	var compact := low.replace("_", "").replace("-", "").replace(" ", "")
	if raw.contains("披风") or raw.contains("武器") or compact.contains("cape") or compact.contains("weapon") or compact.contains("cloth") or compact.contains("sword"):
		return {"slot": "accessory", "side": side}
	if raw.contains("前臂") or raw.contains("小臂") or compact.contains("forearm") or compact.contains("lowerarm"):
		return {"slot": "lowerarm", "side": side}
	if raw.contains("大臂") or raw.contains("上臂") or compact.contains("upperarm"):
		return {"slot": "upperarm", "side": side}
	if raw.contains("大腿") or compact.contains("thigh"):
		return {"slot": "thigh", "side": side}
	if raw.contains("小腿") or compact.contains("calf") or compact.contains("shin"):
		return {"slot": "calf", "side": side}
	if raw.contains("脚") or raw.contains("足") or compact.contains("foot"):
		return {"slot": "foot", "side": side}
	if raw.contains("头") or compact.contains("head"):
		return {"slot": "head", "side": side}
	if raw.contains("颈") or compact.contains("neck"):
		return {"slot": "neck", "side": ""}
	if raw.contains("脊") or raw.contains("胸") or compact.contains("spine") or compact.contains("chest") or compact.contains("torso"):
		return {"slot": "spine", "side": ""}
	if raw.contains("胯") or raw.contains("骨盆") or compact.contains("pelvis") or compact.contains("hip"):
		return {"slot": "pelvis", "side": ""}
	return {"slot": "other", "side": side}


static func target_roles(doc: RigDocument) -> Dictionary:
	if doc == null:
		return {}
	var out: Dictionary = {}
	for b in doc.bones:
		var r := target_role(b)
		var slot := str(r.get("slot", "other"))
		if slot == "other" or slot == "accessory":
			continue
		var key := slot
		if str(r.get("side", "")) != "":
			key += "_" + str(r.side)
		if not out.has(key):
			out[key] = str(b.id)
	if not out.has("spine"):
		# 单脊柱的工坊骨架：脊椎/脊柱/躯干 都可被识别为 spine；无需额外兜底。
		pass
	return out


## 默认人形映射表：{源模板骨名 → 当前骨架骨 ID 或 ""(跳过)}。
static func default_mapping(doc: RigDocument, arm: Dictionary) -> Dictionary:
	var roles := target_roles(doc)
	var bones: Array = arm.get("bones", [])
	var max_spine := 0
	for s in bones:
		if str(s.get("slot", "")) == "spine":
			max_spine = maxi(max_spine, int(s.get("ord", 0)))
	var mapping: Dictionary = {}
	for b in bones:
		var slot := str(b.get("slot", "other"))
		if not CORE_SLOTS.has(slot):
			continue
		var key := slot
		if str(b.side) != "":
			key += "_" + str(b.side)
		var target := ""
		if slot == "pelvis" or slot == "spine" or slot == "neck" or slot == "head":
			target = str(roles.get(key, ""))
		elif slot in ["upperarm", "lowerarm", "thigh", "calf", "foot"]:
			target = str(roles.get(key, ""))
		# root 只作参考；clavicle/hand/ball 在 16 骨 Q 版骨架里没有独立目标，默认跳过。
		if slot == "spine" and max_spine > 0 and int(b.ord) < max_spine:
			# 默认只取最高段（如 spine_03）驱动单一脊椎；其余脊柱段可在映射表手动改绑或跳过。
			target = ""
		mapping[str(b.name)] = target
	return mapping


## 把当前映射导出为可移植预设。预设保存“源模板骨名 → 目标骨名”，
## 而不是目标骨 ID，因此换角色工程后可按名称重新解析、直接套用。
static func export_mapping_preset(doc: RigDocument, arm: Dictionary, mapping: Dictionary, preset_name: String = "", source_path: String = "") -> Dictionary:
	if doc == null or arm.is_empty():
		return {}
	var id_to_name: Dictionary = {}
	for b in doc.bones:
		id_to_name[str(b.id)] = str(b.name)
	var rows: Array = template_rows(arm)
	var by_name: Dictionary = {}
	var mapped_count := 0
	for row in rows:
		var src := str(row.source)
		var target_name := str(id_to_name.get(str(mapping.get(src, "")), ""))
		by_name[src] = target_name
		if target_name != "":
			mapped_count += 1
	var pname := preset_name.strip_edges()
	if pname == "":
		pname = "自定义映射"
	return {
		"format": MAPPING_FORMAT,
		"format_version": MAPPING_VERSION,
		"name": pname,
		"description": "模板源骨名 → 骨骼工坊目标骨名。空字符串表示跳过该源骨；换角色时按目标骨名重新匹配骨 ID。",
		"source_template": source_path.get_file() if source_path != "" else "",
		"source_armature": str(arm.get("name", "")),
		"template_bone_count": (arm.get("bones", []) as Array).size(),
		"target_bone_count": doc.bones.size(),
		"template_rows": rows.size(),
		"mapped_count": mapped_count,
		"mapping": by_name,
	}


static func ensure_json_path(path: String) -> String:
	var p := path.strip_edges()
	if p != "" and p.get_extension().to_lower() != "json":
		p += ".json"
	return p


static func write_mapping_preset(path: String, preset: Dictionary) -> Dictionary:
	if preset.is_empty() or not preset.has("mapping"):
		return {"ok": false, "error": "映射预设为空，无法保存。"}
	var p := ensure_json_path(path)
	if p == "":
		return {"ok": false, "error": "未指定映射预设文件路径。"}
	var f := FileAccess.open(p, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "无法写入：%s（%s）" % [p, error_string(FileAccess.get_open_error())]}
	f.store_string(JSON.stringify(preset, "\t", false) + "\n")
	f.close()
	return {"ok": true, "error": "", "path": p}


static func read_mapping_preset(path: String) -> Dictionary:
	if path.strip_edges() == "" or not FileAccess.file_exists(path):
		return {"ok": false, "error": "找不到映射预设：%s" % path}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "error": "无法读取映射预设：%s" % path}
	var text := f.get_as_text()
	f.close()
	var parser := JSON.new()
	var perr := parser.parse(text)
	if perr != OK:
		return {"ok": false, "error": "映射 JSON 解析失败（第 %d 行）：%s" % [parser.get_error_line(), parser.get_error_message()]}
	if typeof(parser.data) != TYPE_DICTIONARY:
		return {"ok": false, "error": "映射预设顶层必须是 JSON 对象。"}
	var data: Dictionary = parser.data
	if str(data.get("format", "")) != MAPPING_FORMAT:
		return {"ok": false, "error": "不是骨骼工坊人形映射预设（format 应为 %s）。" % MAPPING_FORMAT}
	if int(data.get("format_version", 0)) != MAPPING_VERSION:
		return {"ok": false, "error": "不支持的映射预设版本：%s。" % str(data.get("format_version", "缺少"))}
	if typeof(data.get("mapping")) != TYPE_DICTIONARY:
		return {"ok": false, "error": "映射预设缺少 mapping 对象。"}
	var raw_map: Dictionary = data.mapping
	var clean: Dictionary = {}
	for k in raw_map.keys():
		var src := str(k)
		var v = raw_map[k]
		if typeof(v) != TYPE_STRING and typeof(v) != TYPE_STRING_NAME and typeof(v) != TYPE_NIL:
			return {"ok": false, "error": "mapping[%s] 的值必须是目标骨名字符串或空字符串。" % src}
		clean[src] = "" if v == null else str(v)
	return {
		"ok": true, "error": "", "path": path, "format": MAPPING_FORMAT, "format_version": MAPPING_VERSION,
		"name": str(data.get("name", path.get_file().get_basename())),
		"description": str(data.get("description", "")), "source_template": str(data.get("source_template", "")),
		"source_armature": str(data.get("source_armature", "")), "mapping": clean,
		"template_bone_count": int(data.get("template_bone_count", 0)),
		"target_bone_count": int(data.get("target_bone_count", 0)),
		"template_rows": int(data.get("template_rows", clean.size())),
		"mapped_count": int(data.get("mapped_count", _count_nonempty_mapping(clean))),
	}


static func _count_nonempty_mapping(m: Dictionary) -> int:
	var n := 0
	for v in m.values():
		if str(v) != "":
			n += 1
	return n


## 将预设中的目标骨名解析到当前角色工程的骨 ID。缺失目标骨/不在模板的行会报告，不静默丢错。
static func mapping_from_preset(doc: RigDocument, arm: Dictionary, preset: Dictionary) -> Dictionary:
	if doc == null or arm.is_empty():
		return {"ok": false, "error": "缺少当前骨架或模板结构。", "mapping": {}, "unresolved": [], "ignored": []}
	if not bool(preset.get("ok", false)):
		return {"ok": false, "error": str(preset.get("error", "映射预设无效。")), "mapping": {}, "unresolved": [], "ignored": []}
	var preset_map: Dictionary = preset.get("mapping", {})
	var name_to_id: Dictionary = {}
	for b in doc.bones:
		name_to_id[str(b.name)] = str(b.id)
	var rows: Array = template_rows(arm)
	var known: Dictionary = {}
	var out: Dictionary = {}
	var unresolved: Array = []
	var applied := 0
	for row in rows:
		var src := str(row.source)
		known[src] = true
		out[src] = ""
		if not preset_map.has(src):
			continue
		var target_name := str(preset_map.get(src, ""))
		if target_name == "":
			continue
		if name_to_id.has(target_name):
			out[src] = str(name_to_id[target_name])
			applied += 1
		else:
			unresolved.append("%s→%s" % [src, target_name])
	var ignored: Array = []
	for k in preset_map.keys():
		if not known.has(str(k)):
			ignored.append(str(k))
	return {
		"ok": true, "error": "", "mapping": out, "applied": applied,
		"unresolved": unresolved, "ignored": ignored, "template_rows": rows.size(),
	}


## 供 UI 显示的模板行：[{source, slot, side, ord, label, default_skip_reason}]。
static func template_rows(arm: Dictionary) -> Array:
	var rows: Array = []
	var bones: Array = arm.get("bones", [])
	var max_spine := 0
	var spine_by_ord: Dictionary = {}
	for b in bones:
		if str(b.get("slot", "")) == "spine":
			max_spine = maxi(max_spine, int(b.get("ord", 0)))
			spine_by_ord[int(b.get("ord", 0))] = true
	for b in bones:
		var slot := str(b.get("slot", "other"))
		if not CORE_SLOTS.has(slot):
			continue
		var side_cn := "左" if str(b.side) == "L" else ("右" if str(b.side) == "R" else "")
		var slot_cn := str(SLOT_CN.get(slot, slot))
		var label := "%s%s" % [slot_cn, side_cn]
		if slot == "spine" and max_spine > 0:
			label = "%s %02d" % [slot_cn, int(b.ord)]
		elif slot == "pelvis" or slot == "neck" or slot == "head" or slot == "root":
			label = slot_cn
		var why := ""
		if slot == "root":
			why = "根骨无动画，默认跳过"
		elif slot == "clavicle":
			why = "当前骨架无锁骨目标，默认跳过"
		elif slot == "hand":
			why = "当前骨架无手骨，默认跳过"
		elif slot == "ball":
			why = "当前骨架无脚尖骨，默认跳过"
		elif slot == "spine" and max_spine > 0 and int(b.ord) < max_spine:
			why = "默认只取最高段驱动脊椎，可手动改绑叠加"
		rows.append({
			"source": str(b.name), "slot": slot, "side": str(b.side), "ord": int(b.ord),
			"label": label, "why": why,
		})
	return rows


static func skipped_source_summary(arm: Dictionary) -> Dictionary:
	var groups := {"finger": 0, "leaf": 0, "wing": 0, "other": 0}
	for b in arm.get("bones", []):
		if CORE_SLOTS.has(str(b.get("slot", ""))):
			continue
		var low := str(b.name).to_lower()
		if low.contains("wing") or low.contains("feather"):
			groups["wing"] += 1
		elif low.contains("leaf"):
			groups["leaf"] += 1
		elif low.contains("thumb") or low.contains("index") or low.contains("middle") or low.contains("ring") or low.contains("pinky") or low.contains("finger"):
			groups["finger"] += 1
		else:
			groups["other"] += 1
	return groups


static func animation_names(arm: Dictionary) -> Array:
	var out: Array = []
	for a in arm.get("animations", []):
		out.append(str(a.name))
	return out


static func raw_timeline_for(raw_anim: Dictionary, bone_name: String) -> Dictionary:
	var arr = raw_anim.get("bone", [])
	if arr is Array:
		for x in arr:
			if x is Dictionary and str(x.get("name", "")) == bone_name:
				return x
	return {}


## DragonBones 稀疏关键帧：每帧的 duration 表示“持续到下一键的帧数”。
## field = "rotate" | "translate"；返回 {ok, error, keys:[{frame,value,ease}], warnings}。
static func read_frame_track(raw_tl: Dictionary, field: String, fps: float) -> Dictionary:
	var field_name := "rotateFrame" if field == "rotate" else "translateFrame"
	var frames_raw = raw_tl.get(field_name, null)
	if not frames_raw is Array or (frames_raw as Array).is_empty():
		return {"ok": true, "keys": [], "warnings": []}
	var fps2 := maxf(0.001, fps)
	var cursor := 0.0
	var keys: Array = []
	var warns: Array = []
	for fi in (frames_raw as Array).size():
		var fr = frames_raw[fi]
		if not fr is Dictionary:
			return {"ok": false, "error": "%s[%d] 不是对象。" % [field_name, fi]}
		var fd: Dictionary = fr
		var dur_frames := _to_float(fd.get("duration"), 1.0)
		if dur_frames <= 0.0:
			return {"ok": false, "error": "%s[%d] 的 duration=%s 非法。" % [field_name, fi, str(fd.get("duration", null))]}
		var ease := "linear"
		var te = fd.get("tweenEasing", null)
		if typeof(te) == TYPE_NIL:
			ease = "stepped"
		else:
			var tef := _to_float(te, 0.0)
			if absf(tef) < 0.0000001:
				ease = "linear"
			else:
				ease = "linear"
				warns.append("%s[%d] 的缓动 %s 不是线性；导入为 linear 近似。" % [field_name, fi, str(te)])
		var value
		if field == "rotate":
			value = _to_float(fd.get("rotate"), 0.0)
		else:
			value = Vector2(_to_float(fd.get("x"), 0.0), _to_float(fd.get("y"), 0.0))
		keys.append({"frame": cursor, "value": value, "ease": ease})
		cursor += dur_frames
	return {"ok": true, "keys": keys, "end_frame": cursor, "warnings": warns}


static func _track_value_at(keys: Array, frame: float):
	if keys.is_empty():
		return null
	if frame <= float(keys[0].frame):
		return keys[0].value
	if frame >= float(keys[keys.size() - 1].frame):
		return keys[keys.size() - 1].value
	for i in keys.size() - 1:
		var k0: Dictionary = keys[i]
		var k1: Dictionary = keys[i + 1]
		var f0 := float(k0.frame)
		var f1 := float(k1.frame)
		if frame < f0 or frame > f1:
			continue
		if str(k0.ease) == "stepped" or f1 - f0 < 0.000001:
			return k0.value
		var a := (frame - f0) / (f1 - f0)
		if typeof(k0.value) == TYPE_VECTOR2:
			return (k0.value as Vector2).lerp(k1.value as Vector2, a)
		return lerpf(float(k0.value), float(k1.value), a)
	return keys[keys.size() - 1].value


static func _track_ease_at(keys: Array, frame: float) -> String:
	if keys.is_empty():
		return "linear"
	for i in keys.size():
		if float(keys[i].frame) >= frame - 0.0001:
			return str(keys[i].ease)
	return str(keys[keys.size() - 1].ease)


static func _merge_ease(contributors: Array, frame: float) -> String:
	if contributors.is_empty():
		return "linear"
	var all_stepped := true
	for c in contributors:
		if _track_ease_at(c.keys, frame) != "stepped":
			all_stepped = false
			break
	return "stepped" if all_stepped else "linear"


## 只计算不修改文档。返回可直接预览/写入的 plan。
static func plan_animation(doc: RigDocument, arm: Dictionary, anim_index: int, mapping: Dictionary, options: Dictionary = {}) -> Dictionary:
	if doc == null:
		return {"ok": false, "error": "当前没有打开的工程。"}
	var anims: Array = arm.get("animations", [])
	if anim_index < 0 or anim_index >= anims.size():
		return {"ok": false, "error": "动画索引无效。"}
	var anim: Dictionary = anims[anim_index]
	var raw_anim: Dictionary = anim.raw
	var fps := maxf(0.001, float(anim.fps))
	var dur_frames := float(anim.duration_frames)
	var dur := maxf(0.01, float(anim.duration))
	var src_by_name: Dictionary = arm.get("by_name", {})
	var warnings: Array = []
	var seen_warn: Dictionary = {}
	var rot_by_target: Dictionary = {}
	var pos_by_target: Dictionary = {}
	var mapped_sources: Array = []
	var ignored_translate: Array = []
	var skipped_invalid: Array = []
	for src_key in mapping.keys():
		var src_name := str(src_key)
		var target_raw = mapping[src_key]
		var target_id := str(target_raw) if target_raw != null else ""
		if target_id == "" or target_id == "__skip__":
			continue
		if not src_by_name.has(src_name):
			skipped_invalid.append(src_name)
			warnings.append("映射表里的源骨 %s 不在当前骨架，已跳过。" % src_name)
			continue
		var tb := doc.find_bone(target_id)
		if tb.is_empty():
			skipped_invalid.append(src_name)
			warnings.append("源骨 %s 的目标骨 ID %s 不存在，已跳过。" % [src_name, target_id])
			continue
		var raw_tl := raw_timeline_for(raw_anim, src_name)
		if raw_tl.is_empty():
			# 动画没有该骨的轨道：绑定姿态即增量 0。
			continue
		var rot_read := read_frame_track(raw_tl, "rotate", fps)
		if not bool(rot_read.ok):
			return {"ok": false, "error": "%s / %s：%s" % [str(anim.name), src_name, str(rot_read.error)]}
		for w in rot_read.get("warnings", []):
			if not seen_warn.has(str(w)):
				seen_warn[str(w)] = true
				warnings.append(str(w))
		if not (rot_read.keys as Array).is_empty():
			if not rot_by_target.has(target_id):
				rot_by_target[target_id] = []
			(rot_by_target[target_id] as Array).append({"source": src_name, "keys": rot_read.keys})
		var trans_read := read_frame_track(raw_tl, "translate", fps)
		if not bool(trans_read.ok):
			return {"ok": false, "error": "%s / %s：%s" % [str(anim.name), src_name, str(trans_read.error)]}
		if not (trans_read.keys as Array).is_empty():
			if str(tb.get("parent", "")) == "":
				var sb: Dictionary = src_by_name[src_name]
				var src_len := maxf(0.0001, float(sb.length))
				var tgt_len := maxf(0.0001, float(tb.get("length", 0.0)))
				var ratio := tgt_len / src_len
				if options.has("root_scale") and float(options.root_scale) > 0.0:
					ratio = float(options.root_scale)
				if not pos_by_target.has(target_id):
					pos_by_target[target_id] = []
				(pos_by_target[target_id] as Array).append({
					"source": src_name, "keys": trans_read.keys, "scale": ratio,
					"source_length": src_len, "target_length": tgt_len,
				})
			else:
				ignored_translate.append(src_name)
		mapped_sources.append(src_name)
	if rot_by_target.is_empty() and pos_by_target.is_empty():
		return {"ok": false, "error": "映射后没有可导入的旋转或根位移轨道。", "warnings": warnings}
	var keys: Array = []
	var stats := {
		"rotation_tracks": 0, "position_tracks": 0, "rotation_keys": 0, "position_keys": 0,
		"mapped_sources": mapped_sources.size(), "ignored_translate": ignored_translate.size(),
		"ignored_translate_names": ignored_translate, "invalid_mapping_sources": skipped_invalid,
		"root_motion": [],
	}
	# 输出顺序按当前骨架顺序，方便时间轴阅读。
	for tb in doc.bones:
		var tid := str(tb.id)
		if rot_by_target.has(tid):
			var contributors: Array = rot_by_target[tid]
			var frames: Dictionary = {}
			for c in contributors:
				for k in c.keys:
					frames[snappedf(float(k.frame), 0.0001)] = true
			var fr_list: Array = frames.keys()
			fr_list.sort()
			stats.rotation_tracks += 1
			for fr in fr_list:
				var total := 0.0
				for c in contributors:
					var val = _track_value_at(c.keys, float(fr))
					if val != null:
						total += float(val)
				if absf(total) < 0.00005:
					total = 0.0
				var t := clampf(float(fr) / fps, 0.0, dur)
				keys.append({
					"bone_id": tid, "type": "rotation", "time": t,
					"value": snappedf(total, 0.0001),
					"interp": _merge_ease(contributors, float(fr)),
				})
				stats.rotation_keys += 1
		if pos_by_target.has(tid):
			var pcon: Array = pos_by_target[tid]
			var pf: Dictionary = {}
			for c in pcon:
				for k in c.keys:
					pf[snappedf(float(k.frame), 0.0001)] = true
			var pfr: Array = pf.keys()
			pfr.sort()
			stats.position_tracks += 1
			var inv_rot := Transform2D(-float(tb.get("angle", 0.0)), Vector2.ZERO)
			for c in pcon:
				stats.root_motion.append({
					"source": str(c.source), "target": tid, "target_name": str(tb.name),
					"scale": float(c.scale), "source_length": float(c.source_length), "target_length": float(c.target_length),
				})
			for fr in pfr:
				var acc := Vector2.ZERO
				for c in pcon:
					var pv = _track_value_at(c.keys, float(fr))
					if pv != null:
						# 源平移在源父空间（根骨即世界）；先按骨长比缩放 → 旋转到目标根骨局部。
						acc += inv_rot * ((pv as Vector2) * float(c.scale))
				if acc.length() < 0.00005:
					acc = Vector2.ZERO
				var pt := clampf(float(fr) / fps, 0.0, dur)
				keys.append({
					"bone_id": tid, "type": "position", "time": pt,
					"value": [snappedf(acc.x, 0.0001), snappedf(acc.y, 0.0001)],
					"interp": _merge_ease(pcon, float(fr)),
				})
				stats.position_keys += 1
	for pcon in pos_by_target.values():
		for c in pcon:
			var end_f := float(c.keys[c.keys.size() - 1].frame)
			if end_f > dur_frames + 0.0001:
				warnings.append("源骨 %s 的位移键超出动画时长，已钳制到末尾。" % str(c.source))
	return {
		"ok": true, "error": "", "name": str(anim.name), "duration": dur, "loop": bool(anim.loop),
		"fps": fps, "duration_frames": int(anim.duration_frames), "keys": keys, "stats": stats,
		"warnings": warnings, "mapping_used": mapping.duplicate(true),
	}


static func unique_animation_name(doc: RigDocument, base: String) -> String:
	var candidate := base.strip_edges()
	if candidate == "":
		candidate = "DragonBones 动作"
	var exists := func(nm: String) -> bool:
		for an in doc.animations:
			if str(an.name) == nm:
				return true
		return false
	if not exists.call(candidate):
		return candidate
	var i := 2
	while exists.call("%s（导入 %d）" % [candidate, i]):
		i += 1
	return "%s（导入 %d）" % [candidate, i]


## 唯一会修改文档的入口：把 plan 变成真实的可编辑 Animation / Track / Key。
static func apply_plan(doc: RigDocument, plan: Dictionary) -> Dictionary:
	if doc == null:
		return {"ok": false, "error": "当前没有打开的工程。"}
	if not bool(plan.get("ok", false)):
		return {"ok": false, "error": str(plan.get("error", "导入计划无效。"))}
	var nm := unique_animation_name(doc, str(plan.get("name", "DragonBones 动作")))
	var aid := doc.add_animation(nm, float(plan.get("duration", 1.0)), bool(plan.get("loop", true)))
	if aid == "":
		return {"ok": false, "error": "无法创建动画。"}
	var written := 0
	for k in plan.get("keys", []):
		var res := doc.set_key(aid, str(k.bone_id), str(k.type), float(k.time), k.value, str(k.get("interp", "linear")))
		if not res.is_empty():
			written += 1
	return {"ok": true, "error": "", "anim_id": aid, "name": nm, "written_keys": written}
