class_name RigProject
extends RefCounted
## Data model + automatic rig generation for the 2D skeletal binding tool.

const ROLE_ORDER := [
	"unknown", "head", "neck", "torso", "pelvis",
	"upper_arm_R", "forearm_R", "hand_R",
	"upper_arm_L", "forearm_L", "hand_L",
	"weapon_R", "weapon_L",
	"thigh_R", "shin_R", "foot_R",
	"thigh_L", "shin_L", "foot_L",
	"cape", "hair", "hair_back", "custom",
]

const ROLE_LABELS := {
	"unknown": "未指定",
	"head": "头",
	"neck": "脖子",
	"torso": "躯干",
	"pelvis": "腰胯",
	"upper_arm_R": "右大臂",
	"forearm_R": "右前臂",
	"hand_R": "右手",
	"weapon_R": "武器（右手）",
	"upper_arm_L": "左大臂",
	"forearm_L": "左前臂",
	"hand_L": "左手",
	"weapon_L": "武器（左手）",
	"thigh_R": "右大腿",
	"shin_R": "右小腿",
	"foot_R": "右脚",
	"thigh_L": "左大腿",
	"shin_L": "左小腿",
	"foot_L": "左脚",
	"cape": "披风",
	"hair": "头发/前发",
	"hair_back": "后发",
	"custom": "其他（指定骨骼）",
}

## Default stacking priority (smaller = drawn first / further back).
const ROLE_Z := {
	"hair_back": 5,
	"cape": 10,
	"thigh_R": 20, "shin_R": 21, "foot_R": 22,
	"thigh_L": 23, "shin_L": 24, "foot_L": 25,
	"upper_arm_R": 30, "forearm_R": 31, "hand_R": 32,
	"upper_arm_L": 33, "forearm_L": 34, "hand_L": 35,
	"weapon_L": 36, "weapon_R": 36,
	"custom": 38,
	"pelvis": 40,
	"unknown": 45,
	"torso": 50,
	"neck": 60,
	"head": 70,
	"hair": 75,
}

## Which auto-generated bone drives a rigid layer of this role.
const ROLE_BONE := {
	"head": "头骨",
	"neck": "颈椎",
	"torso": "脊椎",
	"pelvis": "胯骨",
	"upper_arm_R": "右大臂骨",
	"forearm_R": "右前臂骨",
	"hand_R": "右前臂骨",
	"upper_arm_L": "左大臂骨",
	"forearm_L": "左前臂骨",
	"hand_L": "左前臂骨",
	"weapon_L": "左前臂骨",
	"weapon_R": "右前臂骨",
	"thigh_R": "右大腿骨",
	"shin_R": "右小腿骨",
	"foot_R": "右脚骨",
	"thigh_L": "左大腿骨",
	"shin_L": "左小腿骨",
	"foot_L": "左脚骨",
	"hair": "头骨",
	"hair_back": "头骨",
}


class LayerData:
	extends RefCounted
	var name := ""
	var filename := ""
	var source_path := ""
	var asset_filename := ""
	var role := "unknown"
	var extra_bone := ""
	var visible := true
	var image: Image = null
	var texture: ImageTexture = null
	var geom: Dictionary = {}
	var verts := PackedVector2Array()
	var uvs := PackedVector2Array()
	var tris: Array = []
	var bone_weights: Dictionary = {}


class BoneData:
	extends RefCounted
	var name := ""
	var parent := ""
	var origin := Vector2.ZERO
	var angle := 0.0
	var length := 40.0
	var pose_angle := 0.0  ## preview pose: extra rotation (radians) relative to rest


var project_name := "未命名"
var source_dir := ""
var canvas_size := Vector2i(1024, 1024)
var layers: Array = []
var bones: Array = []
## Full-character images are prototype references, never deformable layers.
var reference_layers: Array = []


# ---------------------------------------------------------------------------
# Import
# ---------------------------------------------------------------------------

static func import_folder(dir_path: String) -> Dictionary:
	var proj := RigProject.new()
	proj.source_dir = dir_path
	var clean := dir_path.replace("\\", "/")
	while clean.ends_with("/"):
		clean = clean.substr(0, clean.length() - 1)
	proj.project_name = clean.get_file()
	if proj.project_name == "":
		proj.project_name = "未命名"
	var d := DirAccess.open(dir_path)
	if d == null:
		return {"project": null, "error": "无法打开文件夹：" + dir_path, "skipped": []}
	var files: Array = []
	for f in d.get_files():
		if f.get_extension().to_lower() == "png":
			files.append(f)
	files.sort()
	if files.is_empty():
		return {"project": null, "error": "文件夹内没有 PNG 图层", "skipped": []}
	var first := true
	var skipped: Array = []
	for f in files:
		var full := dir_path.path_join(f)
		var img := Image.load_from_file(full)
		if img == null:
			skipped.append(f + "（读取失败）")
			continue
		img.convert(Image.FORMAT_RGBA8)
		if first:
			proj.canvas_size = img.get_size()
			first = false
		if img.get_size() != proj.canvas_size:
			skipped.append(f + "（画布尺寸不一致）")
			continue
		var layer := LayerData.new()
		layer.name = f.get_basename()
		layer.filename = f
		layer.source_path = full
		layer.image = img
		layer.texture = ImageTexture.create_from_image(img)
		if is_reference_name(layer.name):
			layer.role = "prototype"
			proj.reference_layers.append(layer)
			continue
		layer.geom = RigGeometry.analyze(img)
		proj.layers.append(layer)
	if proj.layers.is_empty():
		return {"project": null, "error": "没有可用的 PNG 图层", "skipped": skipped}
	var avg_x := 0.0
	for l in proj.layers:
		avg_x += l.geom.centroid.x
	avg_x /= proj.layers.size()
	for l in proj.layers:
		l.role = infer_role(l.name, l.geom.centroid, avg_x)
	proj.sort_layers_by_role()
	proj.auto_rig()
	return {"project": proj, "error": "", "skipped": skipped}


static func _has_any(s: String, keys: Array) -> bool:
	for k in keys:
		if s.find(k) >= 0:
			return true
	return false


## Complete character / background sheets are context only. The art may be
## called “背景” in a slice pack even though it contains the whole character.
static func is_reference_name(raw_name: String) -> bool:
	var n := raw_name
	var low := raw_name.to_lower()
	return _has_any(n, ["背景", "原型", "参考图", "参考立绘", "完整角色", "完整立绘", "整图", "原画"]) \
		or _has_any(low, ["reference", "prototype", "full_body", "fullbody", "character_sheet"])


static func _side_of(n: String, low: String) -> String:
	if n.find("左") >= 0:
		return "L"
	if n.find("右") >= 0:
		return "R"
	if low.find("left") >= 0:
		return "L"
	if low.find("right") >= 0:
		return "R"
	if low.begins_with("l_") or low.ends_with("_l") or low.find("_l_") >= 0 or low.begins_with("l-") or low.ends_with("-l"):
		return "L"
	if low.begins_with("r_") or low.ends_with("_r") or low.find("_r_") >= 0 or low.begins_with("r-") or low.ends_with("-r"):
		return "R"
	return ""


static func infer_role(raw_name: String, centroid: Vector2, center_x: float) -> String:
	var n := raw_name
	var low := raw_name.to_lower()
	if _has_any(n, ["披风", "斗篷", "披肩"]) or _has_any(low, ["cape", "cloak"]):
		return "cape"
	if _has_any(n, ["后发", "背发", "后髮"]) or _has_any(low, ["backhair", "back_hair", "back-hair"]):
		return "hair_back"
	if _has_any(n, ["脖", "颈"]) or _has_any(low, ["neck"]):
		return "neck"
	if _has_any(n, ["头"]) or _has_any(low, ["head", "face"]):
		return "head"
	if _has_any(n, ["躯干", "躯", "胸", "上身"]) or _has_any(low, ["torso", "chest"]):
		return "torso"
	if _has_any(n, ["腰", "胯", "臀", "骨盆", "盆骨"]) or _has_any(low, ["pelvis", "waist", "hip"]):
		return "pelvis"
	if _has_any(n, ["头发", "发丝", "刘海", "呆毛", "发"]) or _has_any(low, ["hair"]):
		return "hair"
	var side := _side_of(n, low)
	if _has_any(n, ["武器", "剑", "刀", "盾", "法杖", "长枪"]) or _has_any(low, ["weapon", "sword", "blade", "shield"]):
		if side == "":
			side = "R" if centroid.x < center_x else "L"
		return "weapon_" + side
	var kind := ""
	if _has_any(n, ["前臂", "小臂"]) or _has_any(low, ["forearm", "lowerarm", "lower_arm", "underarm"]):
		kind = "forearm"
	elif _has_any(n, ["手掌", "手甲", "手套", "手", "拳"]) or _has_any(low, ["hand", "fist", "glove", "gauntlet"]):
		kind = "hand"
	elif _has_any(n, ["上臂", "大臂", "胳膊", "手臂", "肩甲", "肩"]) or _has_any(low, ["upperarm", "upper_arm", "arm", "shoulder"]):
		kind = "upper_arm"
	elif _has_any(n, ["大腿", "上腿"]) or _has_any(low, ["thigh", "upperleg", "upper_leg"]):
		kind = "thigh"
	elif _has_any(n, ["小腿", "下腿"]) or _has_any(low, ["shin", "calf", "lowerleg", "lower_leg"]):
		kind = "shin"
	elif _has_any(n, ["脚", "足"]) or _has_any(low, ["foot", "feet", "boot", "shoe"]):
		kind = "foot"
	elif _has_any(n, ["腿"]) or _has_any(low, ["leg"]):
		kind = "thigh"
	if kind == "":
		return "unknown"
	if side == "":
		side = "R" if centroid.x < center_x else "L"
	if kind == "upper_arm":
		return "upper_arm_" + side
	return kind + "_" + side


func _cmp_layers(a: LayerData, b: LayerData) -> bool:
	var za: int = ROLE_Z.get(a.role, 45)
	var zb: int = ROLE_Z.get(b.role, 45)
	if za != zb:
		return za < zb
	return a.name < b.name


func sort_layers_by_role() -> void:
	layers.sort_custom(_cmp_layers)


func get_role_layer(role: String) -> LayerData:
	var best: LayerData = null
	var best_area := -1
	for l in layers:
		if l.role == role and int(l.geom.get("count", 0)) > best_area:
			best = l
			best_area = int(l.geom.get("count", 0))
	return best


# ---------------------------------------------------------------------------
# Bones
# ---------------------------------------------------------------------------

func find_bone(bone_name: String) -> BoneData:
	for b in bones:
		if b.name == bone_name:
			return b
	return null


func has_bone(bone_name: String) -> bool:
	return find_bone(bone_name) != null


func bone_index(bone_name: String) -> int:
	for i in bones.size():
		if bones[i].name == bone_name:
			return i
	return -1


func bone_abs(bone: BoneData) -> Transform2D:
	return Transform2D(bone.angle, bone.origin)


func local_transform(bone: BoneData) -> Transform2D:
	if bone.parent != "":
		var p := find_bone(bone.parent)
		if p != null:
			return bone_abs(p).affine_inverse() * bone_abs(bone)
	return bone_abs(bone)


func bone_path(bone_name: String) -> String:
	var parts: Array = []
	var cur := bone_name
	var guard := 0
	while cur != "" and guard < 64:
		parts.push_front(cur)
		var b := find_bone(cur)
		if b == null:
			break
		cur = b.parent
		guard += 1
	return "/".join(parts)


func auto_rig() -> void:
	generate_skeleton()
	rebuild_bindings()


func _add_bone(bone_name: String, parent: String, origin: Vector2, tip: Vector2) -> void:
	var dirv := tip - origin
	var length := dirv.length()
	var angle := 0.0
	if length >= 0.001:
		angle = dirv.angle()
	else:
		angle = -PI / 2.0
		length = 8.0
	if length < 4.0:
		length = 8.0
	angle = wrapf(angle, -PI, PI)
	var b := BoneData.new()
	b.name = bone_name
	if parent != "" and has_bone(parent):
		b.parent = parent
	b.origin = origin
	b.angle = angle
	b.length = length
	bones.append(b)


func generate_skeleton() -> void:
	bones.clear()
	var torso := get_role_layer("torso")
	var pelvis := get_role_layer("pelvis")
	var neck := get_role_layer("neck")
	var head := get_role_layer("head")
	if torso == null and pelvis == null and head == null:
		return
	var center := Vector2(canvas_size) * 0.5

	# --- waist joint ---
	var waist_joint := center
	if torso != null and pelvis != null:
		waist_joint = RigGeometry.connection(torso.geom, pelvis.geom).point
	elif torso != null:
		waist_joint = Vector2(torso.geom.centroid.x, torso.geom.bbox.end.y - 4.0)
	elif pelvis != null:
		waist_joint = Vector2(pelvis.geom.centroid.x, pelvis.geom.bbox.position.y)

	# --- neck base (torso top under the neck) ---
	var neck_base := waist_joint + Vector2(0, -30)
	if neck != null:
		if torso != null:
			var nc_bottom := RigGeometry.band_centroid(neck.geom, false, 0.22)
			var torso_top := RigGeometry.top_center_in_x(torso.geom, neck.geom.bbox.position.x, neck.geom.bbox.end.x)
			neck_base = (nc_bottom + torso_top) * 0.5
		else:
			neck_base = RigGeometry.band_centroid(neck.geom, false, 0.25)
	elif torso != null:
		neck_base = RigGeometry.band_centroid(torso.geom, true, 0.06)

	# --- head pivot ---
	var head_pivot := neck_base + Vector2(0, -10)
	if head != null:
		if neck != null:
			head_pivot = RigGeometry.connection(head.geom, neck.geom).point
		else:
			head_pivot = RigGeometry.band_centroid(head.geom, false, 0.06)

	# --- root / pelvis ---
	if pelvis != null or torso != null:
		var root_origin := waist_joint + Vector2(0, 30)
		if pelvis != null:
			root_origin = pelvis.geom.centroid
		var root_tip := waist_joint
		if root_tip.distance_to(root_origin) < 6.0:
			root_tip = root_origin + Vector2(0, -30)
		_add_bone("胯骨", "", root_origin, root_tip)

	# --- spine ---
	if torso != null:
		var sp_parent := "胯骨" if has_bone("胯骨") else ""
		var sp_tip := neck_base
		if sp_tip.distance_to(waist_joint) < 4.0:
			sp_tip = waist_joint + Vector2(0, -30)
		_add_bone("脊椎", sp_parent, waist_joint, sp_tip)

	# --- neck ---
	if neck != null and has_bone("脊椎"):
		var n_tip := head_pivot
		if head == null or n_tip.distance_to(neck_base) < 4.0:
			n_tip = RigGeometry.band_centroid(neck.geom, true, 0.30)
			if n_tip.distance_to(neck_base) < 4.0:
				n_tip = neck_base + Vector2(0, -20)
		_add_bone("颈椎", "脊椎", neck_base, n_tip)

	# --- head ---
	if head != null and (has_bone("颈椎") or has_bone("脊椎")):
		var hp := head_pivot
		if has_bone("颈椎"):
			var nb := find_bone("颈椎")
			hp = nb.origin + Vector2.from_angle(nb.angle) * nb.length
		var dirh: Vector2 = head.geom.centroid - hp
		if dirh.length() < 1.0:
			dirh = Vector2(0, -1)
		dirh = dirh.normalized()
		var ext := RigGeometry.extent_along(head.geom, hp, dirh)
		if ext < 8.0:
			ext = 8.0
		var h_parent := "颈椎" if has_bone("颈椎") else "脊椎"
		_add_bone("头骨", h_parent, hp, hp + dirh * ext)

	# --- legs ---
	for code in ["R", "L"]:
		var cn: String = "右" if code == "R" else "左"
		var thigh := get_role_layer("thigh_" + code)
		var shin := get_role_layer("shin_" + code)
		var foot := get_role_layer("foot_" + code)
		var leg_parent := "胯骨" if has_bone("胯骨") else ""
		if thigh != null:
			var hip: Vector2 = thigh.geom.centroid + thigh.geom.dir * float(thigh.geom.ext_min)
			var knee: Vector2
			if shin != null:
				var ksrc: Vector2 = RigGeometry.connection(thigh.geom, shin.geom).point
				knee = RigGeometry.project_on_line(ksrc, thigh.geom)
				if knee.distance_to(hip) < 6.0:
					knee = thigh.geom.centroid + thigh.geom.dir * float(thigh.geom.ext_max)
			else:
				knee = thigh.geom.centroid + thigh.geom.dir * float(thigh.geom.ext_max)
			if knee.distance_to(hip) < 4.0:
				knee = hip + thigh.geom.dir * 20.0
			var thigh_bone := cn + "大腿骨"
			_add_bone(thigh_bone, leg_parent, hip, knee)
			if shin != null:
				var ankle: Vector2
				if foot != null:
					var asrc: Vector2 = RigGeometry.connection(shin.geom, foot.geom).point
					ankle = RigGeometry.project_on_line(asrc, shin.geom)
				else:
					ankle = shin.geom.centroid + shin.geom.dir * float(shin.geom.ext_max)
				if ankle.distance_to(knee) < 5.0:
					ankle = shin.geom.centroid + shin.geom.dir * float(shin.geom.ext_max)
				if ankle.distance_to(knee) < 5.0:
					ankle = knee + shin.geom.dir * 30.0
				var shin_bone := cn + "小腿骨"
				_add_bone(shin_bone, thigh_bone, knee, ankle)
				if foot != null:
					var toe := RigGeometry.farthest_point(foot.geom, ankle)
					if toe.distance_to(ankle) < 5.0:
						toe = foot.geom.centroid
					if toe.distance_to(ankle) < 5.0:
						toe = ankle + Vector2(30, 0)
					_add_bone(cn + "脚骨", shin_bone, ankle, toe)

	# --- arms ---
	for code in ["R", "L"]:
		var cn: String = "右" if code == "R" else "左"
		var upper := get_role_layer("upper_arm_" + code)
		var fore := get_role_layer("forearm_" + code)
		var arm_parent := "脊椎" if has_bone("脊椎") else ("胯骨" if has_bone("胯骨") else "")
		if upper != null:
			# shoulder = proximal (upper) end of the upper-arm principal axis
			var shoulder: Vector2 = upper.geom.centroid + upper.geom.dir * float(upper.geom.ext_min)
			var elbow: Vector2
			if fore != null:
				var esrc: Vector2 = RigGeometry.connection(upper.geom, fore.geom).point
				elbow = RigGeometry.project_on_line(esrc, upper.geom)
				if elbow.distance_to(shoulder) < 6.0:
					elbow = upper.geom.centroid + upper.geom.dir * float(upper.geom.ext_max)
			else:
				elbow = upper.geom.centroid + upper.geom.dir * float(upper.geom.ext_max)
			if elbow.distance_to(shoulder) < 4.0:
				elbow = shoulder + upper.geom.dir * 20.0
			var ub := cn + "大臂骨"
			_add_bone(ub, arm_parent, shoulder, elbow)
			if fore != null:
				_add_forearm_bone(cn, ub, fore, elbow)
		elif fore != null:
			var elbow0: Vector2 = fore.geom.centroid + fore.geom.dir * float(fore.geom.ext_min)
			_add_forearm_bone(cn, arm_parent, fore, elbow0)

	# --- cape (two-bone chain for waving) ---
	var cape := get_role_layer("cape")
	if cape != null and (has_bone("脊椎") or has_bone("胯骨")):
		var frame := RigGeometry.cape_frame(cape.geom)
		var cape_parent := "脊椎" if has_bone("脊椎") else "胯骨"
		_add_bone("披风骨", cape_parent, frame.attach, frame.mid)
		_add_bone("披风下骨", "披风骨", frame.mid, frame.bottom)


func _add_forearm_bone(cn: String, parent_bone: String, fore: LayerData, elbow: Vector2) -> void:
	var d: Vector2 = fore.geom.centroid - elbow
	if d.length() < 1.0:
		d = fore.geom.dir
	d = d.normalized()
	var ext := RigGeometry.extent_along(fore.geom, elbow, d)
	if ext < 10.0:
		ext = maxf(10.0, float(fore.geom.ext_max) - float(fore.geom.ext_min))
	_add_bone(cn + "前臂骨", parent_bone, elbow, elbow + d * ext)


# ---------------------------------------------------------------------------
# Mesh + weights
# ---------------------------------------------------------------------------

static func _smooth01(t: float) -> float:
	var c := clampf(t, 0.0, 1.0)
	return c * c * (3.0 - 2.0 * c)


func rebuild_bindings() -> Array:
	var warnings: Array = []
	for layer in layers:
		layer.bone_weights = {}
		if layer.role == "cape" and has_bone("披风骨") and has_bone("披风下骨"):
			_build_grid_mesh(layer)
			_compute_cape_weights(layer)
			continue
		_build_quad_mesh(layer)
		var target := ""
		if layer.role == "custom":
			target = layer.extra_bone
		elif layer.role != "unknown":
			target = str(ROLE_BONE.get(layer.role, ""))
		if target != "" and has_bone(target):
			var arr := PackedFloat32Array()
			arr.resize(layer.verts.size())
			arr.fill(1.0)
			layer.bone_weights = {target: arr}
		elif layer.role != "unknown" or target != "":
			warnings.append("图层『%s』找不到可绑定的骨骼" % layer.name)
	return warnings


func _layer_rect(layer: LayerData) -> Rect2:
	var bbox: Rect2 = layer.geom.bbox
	var rect := bbox.grow(1.0)
	var canvas := Rect2(Vector2.ZERO, Vector2(canvas_size))
	rect = rect.intersection(canvas)
	if rect.size.x < 1.0 or rect.size.y < 1.0:
		rect = Rect2(Vector2.ZERO, Vector2(canvas_size))
	return rect


func _build_quad_mesh(layer: LayerData) -> void:
	var rect := _layer_rect(layer)
	var x0 := rect.position.x
	var y0 := rect.position.y
	var x1 := rect.end.x
	var y1 := rect.end.y
	layer.verts = PackedVector2Array([Vector2(x0, y0), Vector2(x1, y0), Vector2(x1, y1), Vector2(x0, y1)])
	var tex_size := Vector2(layer.image.get_size())
	layer.uvs = PackedVector2Array([
		Vector2(x0, y0) / tex_size, Vector2(x1, y0) / tex_size,
		Vector2(x1, y1) / tex_size, Vector2(x0, y1) / tex_size,
	])
	layer.tris = [PackedInt32Array([0, 1, 2]), PackedInt32Array([0, 2, 3])]


func _build_grid_mesh(layer: LayerData) -> void:
	var rect := _layer_rect(layer)
	var spacing := clampf(float(maxi(canvas_size.x, canvas_size.y)) / 30.0, 20.0, 72.0)
	var nx: int = maxi(1, int(ceil(rect.size.x / spacing)))
	var ny: int = maxi(1, int(ceil(rect.size.y / spacing)))
	var tex_size := Vector2(layer.image.get_size())
	var verts := PackedVector2Array()
	var uvs := PackedVector2Array()
	for j in ny + 1:
		for i in nx + 1:
			var p := Vector2(rect.position.x + rect.size.x * float(i) / float(nx), rect.position.y + rect.size.y * float(j) / float(ny))
			verts.append(p)
			uvs.append(p / tex_size)
	var tris: Array = []
	for j in ny:
		for i in nx:
			var a: int = j * (nx + 1) + i
			var b: int = a + 1
			var c: int = a + (nx + 1)
			var d: int = c + 1
			tris.append(PackedInt32Array([a, c, b]))
			tris.append(PackedInt32Array([b, c, d]))
	layer.verts = verts
	layer.uvs = uvs
	layer.tris = tris


func _compute_cape_weights(layer: LayerData) -> void:
	var frame := RigGeometry.cape_frame(layer.geom)
	var attach: Vector2 = frame.attach
	var flow_dir: Vector2 = frame.dir
	var flow_extent: float = float(frame.extent)
	var anchor := "脊椎" if has_bone("脊椎") else ("胯骨" if has_bone("胯骨") else "")
	var n := layer.verts.size()
	var w1 := PackedFloat32Array()
	var w2 := PackedFloat32Array()
	var ws := PackedFloat32Array()
	w1.resize(n)
	w2.resize(n)
	ws.resize(n)
	for i in n:
		var u: float = clampf((layer.verts[i] - attach).dot(flow_dir) / flow_extent, 0.0, 1.0)
		var spine_w := 1.0 - _smooth01(clampf(u / 0.30, 0.0, 1.0))
		if anchor == "":
			spine_w = 0.0
		var down_w := _smooth01(clampf((u - 0.35) / 0.45, 0.0, 1.0)) * (1.0 - spine_w)
		var up_w := maxf(0.0, 1.0 - spine_w - down_w)
		var total := spine_w + down_w + up_w
		if total > 0.00001:
			spine_w /= total
			down_w /= total
			up_w /= total
		ws[i] = spine_w
		w2[i] = down_w
		w1[i] = up_w
	layer.bone_weights["披风骨"] = w1
	layer.bone_weights["披风下骨"] = w2
	if anchor != "":
		layer.bone_weights[anchor] = ws


# ---------------------------------------------------------------------------
# Save / load rig project (.rig.json + .assets folder)
# ---------------------------------------------------------------------------

func save_to(json_path: String) -> Dictionary:
	var json_dir := json_path.get_base_dir()
	var asset_dir_name := json_path.get_file().get_basename() + ".assets"
	var asset_dir := json_dir.path_join(asset_dir_name)
	var mk := DirAccess.make_dir_recursive_absolute(asset_dir)
	if mk != OK and mk != ERR_ALREADY_EXISTS:
		return {"ok": false, "error": "无法创建素材目录：" + asset_dir}
	DirAccess.make_dir_recursive_absolute(json_dir)
	var layer_entries: Array = []
	for i in layers.size():
		var l: LayerData = layers[i]
		var af := "%02d_%s.png" % [i + 1, _safe_filename(l.name)]
		var dest := asset_dir.path_join(af)
		var err := l.image.save_png(dest)
		if err != OK:
			return {"ok": false, "error": "写入贴图失败：" + dest}
		l.asset_filename = asset_dir_name + "/" + af
		layer_entries.append({
			"name": l.name,
			"filename": l.filename,
			"role": l.role,
			"extra_bone": l.extra_bone,
			"visible": l.visible,
			"source_path": l.source_path,
			"asset": l.asset_filename,
		})
	var bone_entries: Array = []
	for b in bones:
		bone_entries.append({
			"name": b.name,
			"parent": b.parent,
			"origin": [b.origin.x, b.origin.y],
			"angle": b.angle,
			"length": b.length,
		})
	var dict := {
		"format": "骨骼工坊.rig",
		"version": 1,
		"name": project_name,
		"canvas": [canvas_size.x, canvas_size.y],
		"source_dir": source_dir,
		"asset_dir": asset_dir_name,
		"layers": layer_entries,
		"bones": bone_entries,
	}
	var f := FileAccess.open(json_path, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "无法写入工程文件：" + json_path}
	f.store_string(JSON.stringify(dict, "\t"))
	f.close()
	return {"ok": true, "path": json_path, "asset_dir": asset_dir}


static func _safe_filename(s: String) -> String:
	var out := ""
	for i in s.length():
		var ch := s[i]
		if "/\\:*?\"<>|".find(ch) >= 0:
			out += "_"
		else:
			out += ch
	out = out.strip_edges()
	if out == "":
		out = "图层"
	return out


static func load_project(json_path: String) -> Dictionary:
	var f := FileAccess.open(json_path, FileAccess.READ)
	if f == null:
		return {"project": null, "error": "无法读取工程文件：" + json_path}
	var parsed = JSON.parse_string(f.get_as_text())
	f.close()
	if typeof(parsed) != TYPE_DICTIONARY:
		return {"project": null, "error": "工程文件格式无效"}
	var d: Dictionary = parsed
	var proj := RigProject.new()
	proj.project_name = str(d.get("name", "未命名"))
	proj.source_dir = str(d.get("source_dir", ""))
	var cv = d.get("canvas", [1024, 1024])
	proj.canvas_size = Vector2i(int(cv[0]), int(cv[1]))
	var json_dir := json_path.get_base_dir()
	for entry in d.get("layers", []):
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var img_path := json_dir.path_join(str(entry.get("asset", "")))
		if not FileAccess.file_exists(img_path):
			img_path = str(entry.get("source_path", ""))
		var img := Image.load_from_file(img_path)
		if img == null:
			continue
		img.convert(Image.FORMAT_RGBA8)
		var layer := LayerData.new()
		layer.name = str(entry.get("name", "图层"))
		layer.filename = str(entry.get("filename", ""))
		layer.source_path = str(entry.get("source_path", ""))
		layer.role = str(entry.get("role", "unknown"))
		layer.extra_bone = str(entry.get("extra_bone", ""))
		layer.visible = bool(entry.get("visible", true))
		layer.image = img
		layer.texture = ImageTexture.create_from_image(img)
		layer.geom = RigGeometry.analyze(img)
		proj.layers.append(layer)
	if proj.layers.is_empty():
		return {"project": null, "error": "工程里没有可用的图层贴图"}
	var bone_entries = d.get("bones", [])
	for be in bone_entries:
		if typeof(be) != TYPE_DICTIONARY:
			continue
		var b := BoneData.new()
		b.name = str(be.get("name", ""))
		b.parent = str(be.get("parent", ""))
		var og = be.get("origin", [0, 0])
		b.origin = Vector2(float(og[0]), float(og[1]))
		b.angle = float(be.get("angle", 0.0))
		b.length = float(be.get("length", 40.0))
		if b.name != "":
			proj.bones.append(b)
	if proj.bones.is_empty():
		proj.generate_skeleton()
	proj.rebuild_bindings()
	return {"project": proj, "error": ""}
