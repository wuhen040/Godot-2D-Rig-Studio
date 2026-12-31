class_name RigGeometry
extends RefCounted
## Image-layer geometry helpers for automatic 2D rigging.
## All analysis happens on a coarse occupancy grid (cell = 4px for <=2048px canvases),
## which keeps the pure-GDScript pipeline fast while staying accurate to a few pixels.

const ALPHA_THRESHOLD := 24
const MAX_BOUNDARY_POINTS := 640


static func analyze(img: Image) -> Dictionary:
	var w := img.get_width()
	var h := img.get_height()
	var used := img.get_used_rect()
	var bbox := Rect2(Vector2(used.position), Vector2(used.size))
	var cell_size := 4
	if maxi(w, h) > 2048:
		cell_size = 8
	var gw := int(ceil(float(w) / float(cell_size)))
	var gh := int(ceil(float(h) / float(cell_size)))
	var occ := PackedByteArray()
	occ.resize(gw * gh)
	occ.fill(0)
	var data := img.get_data()
	var count := 0
	var sx := 0.0
	var sy := 0.0
	for cy in gh:
		var py: int = mini(cy * cell_size + int(cell_size / 2), h - 1)
		var row_base: int = py * w * 4
		for cx in gw:
			var px: int = mini(cx * cell_size + int(cell_size / 2), w - 1)
			if data[row_base + px * 4 + 3] > ALPHA_THRESHOLD:
				occ[cy * gw + cx] = 1
				count += 1
				sx += (cx + 0.5) * cell_size
				sy += (cy + 0.5) * cell_size
	if count == 0:
		return {
			"bbox": bbox, "cell": cell_size, "gw": gw, "gh": gh, "occ": occ,
			"count": 0, "centroid": bbox.get_center(), "dir": Vector2(0, 1),
			"ext_min": 0.0, "ext_max": 0.0, "boundary": PackedVector2Array(),
		}
	var centroid := Vector2(sx / count, sy / count)
	var sxx := 0.0
	var syy := 0.0
	var sxy := 0.0
	for cy in gh:
		var row := cy * gw
		var wy := (cy + 0.5) * cell_size - centroid.y
		for cx in gw:
			if occ[row + cx] != 0:
				var wx := (cx + 0.5) * cell_size - centroid.x
				sxx += wx * wx
				syy += wy * wy
				sxy += wx * wy
	var theta := 0.5 * atan2(2.0 * sxy, sxx - syy)
	var dir := Vector2(cos(theta), sin(theta))
	if dir.length() < 0.5:
		dir = Vector2(0, 1)
	# prefer the downward-pointing representative so limb axes read top -> bottom
	if dir.y < -0.0001 or (absf(dir.y) <= 0.0001 and dir.x < 0.0):
		dir = -dir
	dir = dir.normalized()
	var ext_min := INF
	var ext_max := -INF
	for cy in gh:
		var row := cy * gw
		for cx in gw:
			if occ[row + cx] != 0:
				var p := Vector2((cx + 0.5) * cell_size, (cy + 0.5) * cell_size)
				var t := (p - centroid).dot(dir)
				ext_min = minf(ext_min, t)
				ext_max = maxf(ext_max, t)
	# boundary cells (occupied cell with an empty 4-neighbour)
	var boundary := PackedVector2Array()
	for cy in gh:
		var row := cy * gw
		for cx in gw:
			var idx := row + cx
			if occ[idx] == 0:
				continue
			var edge := cx == 0 or cy == 0 or cx == gw - 1 or cy == gh - 1
			if not edge:
				edge = occ[idx - 1] == 0 or occ[idx + 1] == 0 or occ[idx - gw] == 0 or occ[idx + gw] == 0
			if edge:
				boundary.append(Vector2((cx + 0.5) * cell_size, (cy + 0.5) * cell_size))
	if boundary.size() > MAX_BOUNDARY_POINTS:
		var stride := int(ceil(float(boundary.size()) / float(MAX_BOUNDARY_POINTS)))
		var sub := PackedVector2Array()
		var i := 0
		while i < boundary.size():
			sub.append(boundary[i])
			i += stride
		boundary = sub
	return {
		"bbox": bbox, "cell": cell_size, "gw": gw, "gh": gh, "occ": occ,
		"count": count, "centroid": centroid, "dir": dir,
		"ext_min": minf(ext_min, ext_max), "ext_max": ext_max, "boundary": boundary,
	}


static func overlap(ga: Dictionary, gb: Dictionary) -> Dictionary:
	var out := {"cells": 0, "centroid": Vector2.ZERO}
	if int(ga.gw) != int(gb.gw) or int(ga.gh) != int(gb.gh):
		return out
	var oa: PackedByteArray = ga.occ
	var ob: PackedByteArray = gb.occ
	var gw: int = ga.gw
	var cell: int = ga.cell
	var n := 0
	var sx := 0.0
	var sy := 0.0
	for i in oa.size():
		if oa[i] != 0 and ob[i] != 0:
			n += 1
			sx += (i % gw + 0.5) * cell
			sy += (int(i / gw) + 0.5) * cell
	if n > 0:
		out.cells = n
		out.centroid = Vector2(sx / n, sy / n)
	return out


static func nearest_pair(ga: Dictionary, gb: Dictionary) -> Dictionary:
	var a: PackedVector2Array = ga.boundary
	var b: PackedVector2Array = gb.boundary
	var ca: Vector2 = ga.centroid
	var cb: Vector2 = gb.centroid
	if a.is_empty() or b.is_empty():
		return {"dist": INF, "p": ca, "q": cb, "midpoint": (ca + cb) * 0.5}
	var best := INF
	var bp := a[0]
	var bq := b[0]
	for p in a:
		for q in b:
			var d := p.distance_squared_to(q)
			if d < best:
				best = d
				bp = p
				bq = q
	return {"dist": sqrt(best), "p": bp, "q": bq, "midpoint": (bp + bq) * 0.5}


## Where two neighbouring parts meet: overlap centroid when they share cells,
## otherwise the midpoint between their closest boundary points.
static func connection(ga: Dictionary, gb: Dictionary) -> Dictionary:
	var ov := overlap(ga, gb)
	if int(ov.cells) >= 2:
		return {"point": ov.centroid, "kind": "overlap", "overlap_cells": int(ov.cells)}
	var np := nearest_pair(ga, gb)
	return {"point": np.midpoint, "kind": "nearest"}


static func project_on_line(point: Vector2, geom: Dictionary) -> Vector2:
	var dir: Vector2 = geom.dir
	var c: Vector2 = geom.centroid
	var t: float = (point - c).dot(dir)
	t = clampf(t, float(geom.ext_min), float(geom.ext_max))
	return c + dir * t


static func extent_along(geom: Dictionary, origin: Vector2, dir: Vector2) -> float:
	var occ: PackedByteArray = geom.occ
	var gw: int = geom.gw
	var cell: int = geom.cell
	var best := 0.0
	for i in occ.size():
		if occ[i] != 0:
			var p := Vector2((i % gw + 0.5) * cell, (int(i / gw) + 0.5) * cell)
			best = maxf(best, (p - origin).dot(dir))
	return best


static func farthest_point(geom: Dictionary, from: Vector2) -> Vector2:
	var occ: PackedByteArray = geom.occ
	var gw: int = geom.gw
	var cell: int = geom.cell
	var best := -1.0
	var bp := from
	for i in occ.size():
		if occ[i] != 0:
			var p := Vector2((i % gw + 0.5) * cell, (int(i / gw) + 0.5) * cell)
			var d := from.distance_squared_to(p)
			if d > best:
				best = d
				bp = p
	return bp


## Centroid of the top or bottom band (fraction of occupied rows).
static func band_centroid(geom: Dictionary, top: bool, fraction: float) -> Vector2:
	var occ: PackedByteArray = geom.occ
	var gw: int = geom.gw
	var cell: int = geom.cell
	var first_row := int(geom.gh)
	var last_row := -1
	for cy in int(geom.gh):
		var row := cy * gw
		for cx in gw:
			if occ[row + cx] != 0:
				first_row = mini(first_row, cy)
				last_row = maxi(last_row, cy)
	if last_row < 0:
		return geom.centroid
	var span := last_row - first_row + 1
	var band := maxi(1, int(round(span * fraction)))
	var r0 := first_row
	var r1 := first_row + band - 1
	if not top:
		r1 = last_row
		r0 = last_row - band + 1
	var sx := 0.0
	var sy := 0.0
	var n := 0
	for cy in range(r0, r1 + 1):
		var row := cy * gw
		for cx in gw:
			if occ[row + cx] != 0:
				sx += (cx + 0.5) * cell
				sy += (cy + 0.5) * cell
				n += 1
	if n == 0:
		return geom.centroid
	return Vector2(sx / n, sy / n)


## Centroid of the topmost torso cells that lie under the given x-range (used for the neck base).
static func top_center_in_x(geom: Dictionary, x_min: float, x_max: float) -> Vector2:
	var occ: PackedByteArray = geom.occ
	var gw: int = geom.gw
	var cell: int = geom.cell
	var y_min := INF
	var found := false
	for i in occ.size():
		if occ[i] != 0:
			var x := (i % gw + 0.5) * cell
			if x >= x_min and x <= x_max:
				var y := (int(i / gw) + 0.5) * cell
				y_min = minf(y_min, y)
				found = true
	if not found:
		return band_centroid(geom, true, 0.08)
	var sx := 0.0
	var sy := 0.0
	var n := 0
	for i in occ.size():
		if occ[i] != 0:
			var x := (i % gw + 0.5) * cell
			if x >= x_min and x <= x_max:
				var y := (int(i / gw) + 0.5) * cell
				if y <= y_min + cell * 2.5:
					sx += x
					sy += y
					n += 1
	if n == 0:
		return band_centroid(geom, true, 0.08)
	return Vector2(sx / n, sy / n)


## Frame for a cape / cloak layer: attachment point at the top, flow direction, extent and mid point.
static func cape_frame(geom: Dictionary) -> Dictionary:
	var top_c := band_centroid(geom, true, 0.08)
	var bottom_c := band_centroid(geom, false, 0.08)
	var dir: Vector2 = bottom_c - top_c
	if dir.length() < 1.0:
		dir = geom.dir
	if dir.length() < 0.5:
		dir = Vector2(0, 1)
	dir = dir.normalized()
	var extent := extent_along(geom, top_c, dir)
	if extent < 1.0:
		extent = 1.0
	return {
		"attach": top_c,
		"dir": dir,
		"extent": extent,
		"mid": top_c + dir * extent * 0.5,
		"bottom": top_c + dir * extent,
	}
