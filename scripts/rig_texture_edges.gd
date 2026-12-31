extends RefCounted
## 导出时的贴图轮廓保护。只在内存副本上处理，不修改工程素材。
## 1) 沿原始 alpha 轮廓向外扩 1 px 不透明保护边；
## 2) 把 RGB 再向外渗染 2 px（第二圈保持 alpha=0，避免白白多长轮廓）。
## 原始 alpha>0 的像素 RGBA 一个字节都不改；不改变尺寸、UV 或网格。

const ALPHA_EXPAND_PX := 1
const RGB_BLEED_PX := 2
const NEIGHBORS: Array[Vector2i] = [
	Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1),
	Vector2i(-1, -1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(1, 1),
]


static func _has_transparent_neighbor(data: PackedByteArray, w: int, h: int, x: int, y: int) -> bool:
	for d in NEIGHBORS:
		var nx := x + d.x
		var ny := y + d.y
		if nx >= 0 and ny >= 0 and nx < w and ny < h:
			if data[(ny * w + nx) * 4 + 3] == 0:
				return true
	return false


static func pad_for_export(source: Image) -> Dictionary:
	if source == null or source.is_empty():
		return {"ok": false, "error": "空图像"}
	var w := source.get_width()
	var h := source.get_height()
	var out := source.duplicate()
	if out.get_format() != Image.FORMAT_RGBA8:
		out.convert(Image.FORMAT_RGBA8)
	var original_data: PackedByteArray = out.get_data()
	var used: Rect2i = out.get_used_rect()
	if used.size.x <= 0 or used.size.y <= 0:
		return {"ok": true, "image": out, "width": w, "height": h, "boundary_seeds": 0,
			"alpha_pixels_added": 0, "rgb_pixels_bled": 0}
	var filled := PackedByteArray()
	filled.resize(w * h)
	var frontier: Array[int] = []
	for y in range(used.position.y, used.end.y):
		for x in range(used.position.x, used.end.x):
			var idx := y * w + x
			if original_data[idx * 4 + 3] == 0:
				continue
			filled[idx] = 1
			if _has_transparent_neighbor(original_data, w, h, x, y):
				frontier.append(idx)
	var seed_count := frontier.size()
	var alpha_added := 0
	var rgb_only := 0
	var max_rings := maxi(ALPHA_EXPAND_PX, RGB_BLEED_PX)
	for ring in range(1, max_rings + 1):
		var next_frontier: Array[int] = []
		for idx in frontier:
			var sx := idx % w
			var sy := idx / w
			var src: Color = out.get_pixel(sx, sy)
			for d in NEIGHBORS:
				var nx := sx + d.x
				var ny := sy + d.y
				if nx < 0 or ny < 0 or nx >= w or ny >= h:
					continue
				var nidx := ny * w + nx
				if filled[nidx] != 0:
					continue
				filled[nidx] = 1
				if ring <= ALPHA_EXPAND_PX:
					out.set_pixel(nx, ny, Color(src.r, src.g, src.b, src.a))
					alpha_added += 1
				else:
					# 保护色已经够宽，外圈只渗 RGB，不扩大可见轮廓。
					out.set_pixel(nx, ny, Color(src.r, src.g, src.b, 0.0))
					rgb_only += 1
				next_frontier.append(nidx)
		frontier = next_frontier
		if frontier.is_empty():
			break
	var after_data: PackedByteArray = out.get_data()
	var changed_opaque := 0
	# 自检：所有原始不透明/半透明像素均逐字节未改。
	for i in range(0, original_data.size(), 4):
		if original_data[i + 3] != 0:
			if original_data[i] != after_data[i] or original_data[i + 1] != after_data[i + 1] \
				or original_data[i + 2] != after_data[i + 2] or original_data[i + 3] != after_data[i + 3]:
				changed_opaque += 1
	if changed_opaque != 0:
		return {"ok": false, "error": "轮廓保护改动了原始像素：%d" % changed_opaque}
	return {
		"ok": true, "image": out, "width": w, "height": h,
		"boundary_seeds": seed_count,
		"alpha_expand_px": ALPHA_EXPAND_PX,
		"rgb_bleed_px": RGB_BLEED_PX,
		"alpha_pixels_added": alpha_added,
		"rgb_pixels_bled": rgb_only + alpha_added,
		"rgb_only_pixels": rgb_only,
		"original_pixels_changed": changed_opaque,
	}
