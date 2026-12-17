extends RefCounted
## Batch static architecture by material. Each face is cut at the crown before
## projection so a polygon straddling the pitch never bridges the two slopes.
const F = preload("res://scripts/field_layout.gd")
const SURFACE = preload("res://scripts/arena_surface.gdshader")
var shapes: Array = []
var blue := false
var paint := "red"
var _batches := {}
var _materials := {}
var _collision := PackedVector3Array()
var _render := DisplayServer.get_name() != "headless"

func _init() -> void:
	for spec in [
		["pvc", "34373e", 2.0, 0.16, 0.0], ["deck", "565858", 1.20, 0.24, 0.13],
		["top", "646666", 1.0, 0.21, 0.10], ["slope", "4d5154", 0.8, 0.23, 0.25],
		["side", "393f49", 0.6, 0.15, 0.3], ["steel", "73736d", 0.6, 0.16, 0.55],
		["dark", "1c222c", 1.0, 0.18, 0.35], ["rubber", "40434b", 2.0, 0.18, 0.0],
		["pit", "10151e", 3.0, 0.10, 0.0]
	]:
		var mat := ShaderMaterial.new()
		mat.shader = SURFACE
		mat.set_shader_parameter("tint", Color(spec[1]))
		mat.set_shader_parameter("panel", spec[2])
		mat.set_shader_parameter("grain", spec[3])
		mat.set_shader_parameter("sheen", spec[4])
		_materials[spec[0]] = mat
	for key in ["white", "red", "blue", "amber", "ink"]:
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color({"white":"e4ebea","red":"ff3949","blue":"236dff","amber":"ffc271","ink":"151b24"}[key])
		mat.emission_enabled = true
		mat.emission = mat.albedo_color
		mat.emission_energy_multiplier = 0.16 if key in ["red","blue"] else 0.08
		_materials[key] = mat

func finish(parent: Node3D) -> void:
	var body := StaticBody3D.new()
	body.name = "Field"
	var collider := CollisionShape3D.new()
	var shape := ConcavePolygonShape3D.new()
	shape.backface_collision = true
	shape.set_faces(_collision)
	collider.shape = shape
	body.add_child(collider)
	for key in _batches:
		var mi := MeshInstance3D.new()
		mi.name = key
		var st: SurfaceTool = _batches[key]
		st.index()
		mi.mesh = st.commit()
		body.add_child(mi)
	parent.add_child(body)

func _tri(a: Vector3, b: Vector3, c: Vector3, key: String, solid: bool) -> void:
	var normal := (c - a).cross(b - a)
	if normal.length_squared() < 1e-15:
		return
	if solid:
		_collision.append(a)
		_collision.append(b)
		_collision.append(c)
	if not _render or key == "":
		return
	if not _batches.has(key):
		var batch := SurfaceTool.new()
		batch.begin(Mesh.PRIMITIVE_TRIANGLES)
		batch.set_material(_materials[key])
		_batches[key] = batch
	var st: SurfaceTool = _batches[key]
	st.set_normal(normal.normalized())
	st.add_vertex(a)
	st.add_vertex(b)
	st.add_vertex(c)

func _world(v: Vector3) -> Vector3:
	var p := F.side(Vector2(v.x, v.y), blue)
	return GameConfig.rm_to_godot(p.x, p.y, v.z)

func _face(vertices: Array, key: String, solid: bool) -> void:
	var low := []
	var high := []
	var prev: Vector3 = vertices.back()
	for v: Vector3 in vertices:
		if (v.y - 7.5) * (prev.y - 7.5) < 0.0:
			var joint := _world(prev.lerp(v, (7.5 - prev.y) / (v.y - prev.y)))
			low.append(joint)
			high.append(joint)
		var w := _world(v)
		if v.y <= 7.5:
			low.append(w)
		if v.y >= 7.5:
			high.append(w)
		prev = v
	for part in [low, high]:
		for i in range(2, part.size()):
			_tri(part[0], part[i-1], part[i], key, solid)

func outline(points: Array, kind: String) -> void:
	if kind.is_empty():
		return
	var pts := PackedVector2Array()
	for p in points:
		pts.append(F.side(p, blue))
	shapes.append({"points": pts, "kind": kind})

# Clockwise in the XY drawing is front-facing from above in Godot.
# The upper surface can be a constant height or a per-vertex ramp profile.
func slab(points: Array, base: float, top, mat: String, kind := "", solid := true, bottom := false, sides := "side") -> void:
	outline(points, kind)
	var pts := PackedVector2Array(points)
	var indices := Geometry2D.triangulate_polygon(pts)
	assert(not indices.is_empty(), "Invalid field polygon " + str(points))
	var upper := []
	var lower := []
	for i in points.size():
		var p: Vector2 = points[i]
		upper.append(Vector3(p.x, p.y, top[i] if top is Array else top))
		lower.append(Vector3(p.x, p.y, base))
	for i in range(0, indices.size(), 3):
		var a := indices[i]
		var b := indices[i+1]
		var c := indices[i+2]
		_face([upper[c], upper[b], upper[a]], mat, solid)
		if bottom:
			_face([lower[a], lower[b], lower[c]], mat, solid)
	if not solid and sides.is_empty():
		return
	var cw := Geometry2D.is_polygon_clockwise(pts)
	for i in points.size():
		var j := (i + 1) % points.size()
		var face := [lower[i], lower[j], upper[j], upper[i]]
		if not cw:
			face.reverse()
		_face(face, sides, solid)

func rect(x0: float, y0: float, x1: float, y1: float) -> Array:
	return [Vector2(x0,y0),Vector2(x1,y0),Vector2(x1,y1),Vector2(x0,y1)]

func box(x0: float, y0: float, x1: float, y1: float, lo: float, hi: float, key: String, kind := "", solid := true) -> void:
	slab(rect(x0,y0,x1,y1), lo, hi, key, kind, solid, false, key)

func strip(a: Vector2, b: Vector2, width: float) -> Array:
	var d := (b-a).normalized().orthogonal() * width * 0.5
	return [a+d, b+d, b-d, a-d]

func line(points: Array, z: float, width: float, key: String, close := false) -> void:
	for i in range(points.size() if close else points.size()-1):
		var a: Vector2 = points[i]
		var b: Vector2 = points[(i+1) % points.size()]
		if a.distance_squared_to(b) > 0.000001:
			slab(strip(a,b,width), z, z+0.003, key, "", false, false, "")

func regular(p: Vector2, radius: float, count: int, phase := 0.0) -> Array:
	var points := []
	for i in count:
		points.append(p + Vector2.from_angle(phase + TAU * i / count) * radius)
	return points
