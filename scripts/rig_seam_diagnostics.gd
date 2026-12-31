class_name RigSeamDiagnostics
extends RefCounted
## v2.2.4 关节带覆盖诊断。
##
## 只检查真正发生了父子两层重叠的“关节带”，使用原始透明 PNG 的 alpha 与
## 摆姿后的实际蒙皮顶点做 CPU 栅格化。输出覆盖重叠保持率、整层轮廓面积保持率，
## 用于提示可能的漏缝 / 拉伸塌陷 / 素材不足；它不是生成式补图，也不会自动修改
## 任何网格、权重或图片。最终是否交付仍需结合截图与人工确认。

const DEFAULT_RES := 256
const ALPHA_SOLID := 16
## 静置时双不透明重叠少于该采样数（256 分辨率）时，肩等被其它层遮挡的窄带
## 不足以做可靠像素判定：明确报“素材/重叠不足”，而不是把正常手臂外展误报为裂缝。
const MIN_BAND_SAMPLES := 48
const FAIL_OVERLAP_RETENTION := 0.20
const WARN_OVERLAP_RETENTION := 0.50
const FAIL_AREA_RATIO := 0.65
const WARN_AREA_RATIO := 0.82

var resolution := DEFAULT_RES
var _prepared_doc_id := 0
var _infos: Dictionary = {}
var _rest_masks: Dictionary = {}
var _last_error := ""


func _fail(msg: String) -> Dictionary:
	_last_error = msg
	return {}


static func _rgba_alpha(image: Image) -> PackedByteArray:
	# 始终读未外渗的原始像素；alpha 阈值为 16/255，与 RigDocument 的重量重叠判定一致。
	var img := image.duplicate()
	if img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	return img.get_data()


func _prepare(doc: RigDocument) -> bool:
	if doc == null:
		_last_error = "没有工程"
		return false
	var did := doc.get_instance_id()
	if _prepared_doc_id == did and not _infos.is_empty():
		return true
	_prepared_doc_id = did
	_infos.clear()
	_rest_masks.clear()
	# 只缓存带软骨骼的关节参与层：肢体槽自身及其父槽位。
	var wanted: Dictionary = {}
	for s in doc.slots:
		var role := str(s.get("role", "unknown"))
		if doc._effective_mode(doc.current_attachment(s), role, s) != "soft":
			continue
		if RigDocument.BAND_SOFT_ROLES.has(role):
			wanted[str(s.get("id", ""))] = true
			var pr := str(doc._PARENT_ROLE.get(role, ""))
			for ps in doc.slots:
				if str(ps.get("role", "")) == pr:
					wanted[str(ps.get("id", ""))] = true
	for s in doc.slots:
		var sid := str(s.get("id", ""))
		if not wanted.has(sid):
			continue
		var att: Dictionary = doc.current_attachment(s)
		var aid := str(att.get("asset_id", ""))
		var asset: Dictionary = doc.find_asset(aid)
		var image: Image = asset.get("image")
		var mesh: Dictionary = att.get("mesh", {})
		if image == null or not mesh.has("verts") or not mesh.has("uvs") or not mesh.has("tris"):
			continue
		var uv_iw := 1.0 / maxf(1.0, float(image.get_width()))
		var uv_ih := 1.0 / maxf(1.0, float(image.get_height()))
		var infos := {
			"slot_id": sid, "slot_name": str(s.get("name", "")), "role": str(s.get("role", "")),
			"asset_id": aid, "verts": mesh.verts, "uvs": mesh.uvs, "tris": mesh.tris,
			"uv_iw": uv_iw, "uv_ih": uv_ih, "iw": image.get_width(), "ih": image.get_height(),
			"alpha": _rgba_alpha(image), "canvas_w": float(doc.canvas_size.x), "canvas_h": float(doc.canvas_size.y),
		}
		_infos[sid] = infos
		_rest_masks[sid] = _rasterize(infos, infos.verts)
	return true


## 给定每槽位处于“画布世界坐标”的摆姿后顶点，返回所有关节带的当前帧报告。
## posed_vertices: slot_id -> PackedVector2Array（与 mesh.verts 一一对应）。
func analyze_pose(doc: RigDocument, posed_vertices: Dictionary) -> Dictionary:
	if not _prepare(doc):
		return {"ok": false, "error": _last_error, "joints": [], "summary": {}}
	var posed_masks: Dictionary = {}
	var joints: Array = []
	for s in doc.slots:
		var sid := str(s.get("id", ""))
		var role := str(s.get("role", "unknown"))
		if not RigDocument.BAND_SOFT_ROLES.has(role) or not _infos.has(sid):
			continue
		var parent_slot := doc._parent_slot_for(s)
		if parent_slot.is_empty():
			continue
		var pid := str(parent_slot.get("id", ""))
		if not _infos.has(pid):
			continue
		var att: Dictionary = doc.current_attachment(s)
		var band: Dictionary = att.get("band_info", {})
		if str(band.get("policy", "")) != "band_parent":
			continue
		if not bool(s.get("visible", true)) or not bool(parent_slot.get("visible", true)):
			continue
		if not posed_vertices.has(sid) or not posed_vertices.has(pid):
			continue
		if not posed_masks.has(sid):
			posed_masks[sid] = _rasterize(_infos[sid], posed_vertices[sid])
		if not posed_masks.has(pid):
			posed_masks[pid] = _rasterize(_infos[pid], posed_vertices[pid])
		joints.append(_measure_joint(doc, s, parent_slot, band, _rest_masks[sid], _rest_masks[pid], posed_masks[sid], posed_masks[pid]))
	var counts := {"pass": 0, "warn": 0, "fail": 0, "insufficient": 0, "skipped": 0}
	for j in joints:
		var st := str(j.get("status", "skipped"))
		counts[st] = int(counts.get(st, 0)) + 1
	var overall := "pass"
	if int(counts.fail) > 0:
		overall = "fail"
	elif int(counts.warn) > 0 or int(counts.insufficient) > 0:
		overall = "warn"
	return {
		"ok": true, "overall": overall, "status_counts": counts, "joints": joints,
		"resolution": resolution,
		"thresholds": {"fail_overlap_retention": FAIL_OVERLAP_RETENTION, "warn_overlap_retention": WARN_OVERLAP_RETENTION,
			"fail_area_ratio": FAIL_AREA_RATIO, "warn_area_ratio": WARN_AREA_RATIO,
			"min_band_samples": MIN_BAND_SAMPLES},
	}


func _measure_joint(doc: RigDocument, slot: Dictionary, parent_slot: Dictionary, band: Dictionary,
		rest_c: PackedByteArray, rest_p: PackedByteArray, pose_c: PackedByteArray, pose_p: PackedByteArray) -> Dictionary:
	var total := rest_c.size()
	var ro := 0
	var po := 0
	var ra := 0
	var pa := 0
	for i in total:
		var rc := rest_c[i] != 0
		var rp := rest_p[i] != 0
		var pc := pose_c[i] != 0
		var pp := pose_p[i] != 0
		if rc and rp:
			ro += 1
		if pc and pp:
			po += 1
		if rc:
			ra += 1
		if pc:
			pa += 1
	var role := str(slot.get("role", ""))
	var result := {
		"slot_id": str(slot.get("id", "")), "slot_name": str(slot.get("name", "")), "role": role,
		"label": str(band.get("self_bone_name", role)) + " / " + str(RigDocument._PARENT_ROLE.get(role, "")),
		"self_bone": str(band.get("self_bone_name", "")), "parent_bone": str(band.get("parent_bone_name", "")),
		"parent_slot": str(parent_slot.get("name", "")), "rest_overlap_px": ro, "posed_overlap_px": po,
		"rest_area_px": ra, "posed_area_px": pa,
		"overlap_retention": snappedf(float(po) / float(maxi(ro, 1)), 0.0001),
		"area_ratio": snappedf(float(pa) / float(maxi(ra, 1)), 0.0001),
	}
	# 以静置为 1。重叠增多可能只是手臂转到躯干后方被遮住，并不能证明有裂缝，
	# 因此只对“重叠减少”和“轮廓面积塌陷”告警，避免把正常交叠误报成缺陷。
	var gain := float(po) / float(maxi(ro, 1))
	var area_ratio := float(pa) / float(maxi(ra, 1))
	var reasons: Array = []
	if ro < MIN_BAND_SAMPLES or ra < MIN_BAND_SAMPLES:
		result["status"] = "insufficient"
		reasons.append("静置时父子透明重叠/子层面积过小，无法可靠判定；需补切重叠素材或人工确认")
	elif gain <= FAIL_OVERLAP_RETENTION or area_ratio <= FAIL_AREA_RATIO:
		result["status"] = "fail"
		if gain <= FAIL_OVERLAP_RETENTION:
			reasons.append("父子覆盖重叠几乎分离（保持率 %.0f%%）" % (gain * 100.0))
		if area_ratio <= FAIL_AREA_RATIO:
			reasons.append("子层轮廓面积塌陷（%.0f%%）" % (area_ratio * 100.0))
	elif gain < WARN_OVERLAP_RETENTION or area_ratio < WARN_AREA_RATIO:
		result["status"] = "warn"
		if gain < WARN_OVERLAP_RETENTION:
			reasons.append("关节带重叠明显减少（保持率 %.0f%%）" % (gain * 100.0))
		if area_ratio < WARN_AREA_RATIO:
			reasons.append("子层轮廓收缩（%.0f%%）" % (area_ratio * 100.0))
	else:
		result["status"] = "pass"
		reasons.append("关节带覆盖稳定")
	result["reasons"] = reasons
	return result


func _rasterize(info: Dictionary, verts: PackedVector2Array) -> PackedByteArray:
	var res: int = resolution
	var mask := PackedByteArray()
	mask.resize(res * res)
	mask.fill(0)
	var tris: Array = info.tris
	var uv: PackedVector2Array = info.uvs
	var alpha: PackedByteArray = info.alpha
	var iw: int = int(info.iw)
	var ih: int = int(info.ih)
	var iwi: float = float(info.uv_iw)
	var ihi: float = float(info.uv_ih)
	var canvas_w := float(info.get("canvas_w", 1024.0))
	var canvas_h := float(info.get("canvas_h", 1024.0))
	var sx: float = float(res) / canvas_w
	var sy: float = float(res) / canvas_h
	for tri in tris:
		var ia: int = tri[0]
		var ib: int = tri[1]
		var ic: int = tri[2]
		if ia >= verts.size() or ib >= verts.size() or ic >= verts.size():
			continue
		var a: Vector2 = verts[ia]
		var b: Vector2 = verts[ib]
		var c: Vector2 = verts[ic]
		if not (is_finite(a.x) and is_finite(a.y) and is_finite(b.x) and is_finite(b.y) and is_finite(c.x) and is_finite(c.y)):
			continue
		var ax := a.x * sx
		var ay := a.y * sy
		var bx := b.x * sx
		var by := b.y * sy
		var cx := c.x * sx
		var cy := c.y * sy
		var den := (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
		if absf(den) < 0.000001:
			continue
		var x0: int = maxi(0, int(floor(minf(ax, minf(bx, cx)))))
		var x1: int = mini(res - 1, int(ceil(maxf(ax, maxf(bx, cx)))))
		var y0: int = maxi(0, int(floor(minf(ay, minf(by, cy)))))
		var y1: int = mini(res - 1, int(ceil(maxf(ay, maxf(by, cy)))))
		var inv := 1.0 / den
		var ua: Vector2 = uv[ia]
		var ub: Vector2 = uv[ib]
		var uc: Vector2 = uv[ic]
		for py in range(y0, y1 + 1):
			var fy := float(py) + 0.5
			for px in range(x0, x1 + 1):
				var fx := float(px) + 0.5
				var wa := ((by - cy) * (fx - cx) + (cx - bx) * (fy - cy)) * inv
				var wb := ((cy - ay) * (fx - cx) + (ax - cx) * (fy - cy)) * inv
				var wc := 1.0 - wa - wb
				if wa < -0.00001 or wb < -0.00001 or wc < -0.00001:
					continue
				var u := (ua.x * wa + ub.x * wb + uc.x * wc) / iwi
				var v := (ua.y * wa + ub.y * wb + uc.y * wc) / ihi
				# 最近像素取样原始 alpha；15% 不透明以下视作透明，防止抗锯齿边被算作实体覆盖。
				var ix: int = clampi(int(floor(u)), 0, iw - 1)
				var iy: int = clampi(int(floor(v)), 0, ih - 1)
				if alpha[(iy * iw + ix) * 4 + 3] > ALPHA_SOLID:
					mask[py * res + px] = 1
	return mask


func _init() -> void:
	pass
