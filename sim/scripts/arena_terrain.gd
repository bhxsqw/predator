extends "res://scripts/field_mesh.gd"
## Rendered terrain and driving collision are baked from the same RMUC model.
## Only the perimeter and continuous PVC sheet are procedural.

const Finishes = preload("res://scripts/arena_finishes.gd")
const COURSE = preload("res://assets/models/rmuc2027/course.glb")
const FIELD = "res://assets/models/rmuc2027/field.glb"

# CAD swatches identify the cut panels, edge guards and non-luminous floor print.
const FINISH := {
	"CAD_C8C8B4": "board", "CAD_BFBFBF": "edge", "CAD_00FFFF": "vent",
	"CAD_FFFFFF": "white", "CAD_FF0000": "red", "CAD_FF0707": "red",
	"CAD_0000FF": "blue", "CAD_110197": "blue"
}

func build(parent: Node3D) -> void:
	if _render:
		var wire := ShaderMaterial.new()
		wire.shader = preload("res://scripts/perimeter_mesh.gdshader")
		_materials["wire"] = wire
	slab(rect(-60,-60,88,75), -0.55, -0.54, "pit", "", false, false, "")
	# Tuck the sheet beneath the sill. The collision boundary stays at 0..28 / 0..15.
	slab(rect(-0.03,-0.03,28.03,15.03), -0.45, 0.0, "pvc")
	for is_blue in [false, true]:
		blue = is_blue
		paint = "blue" if blue else "red"
		_perimeter()
		_plan()
	# Keep the imported course out of the render list. The collision scene
	# contains no moving parts, trim lights, bolts or wheel-catching decal edges.
	var source := COURSE.instantiate()
	var road: MeshInstance3D = source.find_child("Course")
	_collision.append_array(road.mesh.get_faces())
	source.free()
	finish(parent)
	if _render:
		# The perimeter is outside the overhead lighting grid.
		for section in parent.get_node("Field").get_children():
			if section is MeshInstance3D:
				section.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				if section.name == "pit":
					section.layers = preload("res://scripts/venue.gd").ROOM_LAYER
		var model: Node3D = load(FIELD).instantiate()
		Finishes.apply(model)
		# DrivingSurface contains the raised roads, ramps, highland and fortress.
		# The continuous PVC below them is the only ground-level sheet.
		var paved: MeshInstance3D = model.find_child("DrivingSurface")
		paved.material_override = _materials["deck"]
		var structure: MeshInstance3D = model.find_child("Architecture")
		for i in structure.mesh.get_surface_count():
			var swatch := structure.mesh.surface_get_material(i).resource_name
			if FINISH.has(swatch):
				structure.set_surface_override_material(i, _materials[FINISH[swatch]])
		parent.add_child(model)

func _perimeter() -> void:
	# Steel posts and light rails frame the mesh above the solid kickboard.
	for segment in [[Vector2(-0.075,-0.15),Vector2(-0.075,15.15),15],
					[Vector2(0,-0.075),Vector2(28,-0.075),28]]:
		var a: Vector2 = segment[0]
		var b: Vector2 = segment[1]
		var axis := (b-a).normalized()
		var length: int = segment[2]
		slab(strip(a,b,0.15), -0.45, 0.48, "dark", "", true, false, "dark")
		slab(strip(a,b,0.15), 0.48, 2.4, "", "", true, false, "")
		slab(strip(a-axis*0.075,b+axis*0.075,0.06), 2.36, 2.4, "side", "", false)
		if _render:
			_face([Vector3(a.x,a.y,0.48), Vector3(b.x,b.y,0.48),
				Vector3(b.x,b.y,2.36), Vector3(a.x,a.y,2.36)], "wire", false)
		for i in range(0, length+1):
			var p := a.lerp(b, float(i)/length)
			if i % 2 == 0 or i == length:
				box(p.x-0.027,p.y-0.027,p.x+0.027,p.y+0.027,0.48,2.36,"dark","",false)
			if i == length:
				continue
			var q := a.lerp(b, float(i+1)/length)
			var color := paint
			if length == 28 and i >= 14:
				color = "red" if blue else "blue"
			slab(strip(p+axis*0.012,q-axis*0.012,0.165), 0.48, 0.493, "side","",false)
			slab(strip(p+axis*0.065,q-axis*0.065,0.085), 0.493, 0.504, color,"",false,false,color)

# HUD contours only. All points are metres from the red supply corner.
func _plan() -> void:
	outline(regular(F.BASE, 0.94, 6, PI / 6), "wall")
	outline(regular(F.FORT, 1.285, 6), "fortress")
	outline(rect(0, 0, 0.90, 2.36), "wall")
	outline(rect(0, 10.15, F.TRAP_X, 15), "step")
	outline(regular(F.VANTAGE, 1.30, 8, PI / 8), "vantage")
	outline([Vector2(F.TRAP_X,10.87),Vector2(7.69,10.87),Vector2(9.78,13.86),
			Vector2(15.399,13.86),Vector2(15.399,15),Vector2(F.TRAP_X,15)], "deck")
	outline([Vector2(F.ROAD_X,0),Vector2(F.FAR_START,0),Vector2(F.FAR_START,2.09),
			Vector2(F.ROAD_END,2.09),Vector2(6.7,3.8),Vector2(F.ROAD_X,3.8)], "deck")
	outline(rect(5.26,0,F.ROAD_END,2.09), "road")
	outline(rect(F.FAR_START,1.14,F.NEAR_END,2.09), "deck")
	outline(rect(F.NEAR_END,1.14,14.292,2.09), "ramp")
	outline(rect(F.HIGHWAY_X-0.4,2.09,F.HIGHWAY_X+0.4,2.84), "ramp")
	outline(rect(9.18,5.1,10.13,9.5), "step")
	outline([Vector2(10.13,7.5),Vector2(10.13,5.1),Vector2(10.6,4),
			Vector2(10.6,F.DECK_START),Vector2(15.8,F.DECK_START),
			Vector2(17.87,5.5),Vector2(17.87,7.5)], "highland")
	outline([Vector2(10.16,F.DECK_EDGE),Vector2(15.32,F.DECK_EDGE),
			Vector2(15.8,F.DECK_START),Vector2(10.6,F.DECK_START)], "ramp")
	for portal in F.PORTALS:
		var half: Vector2 = portal.across * 0.4
		outline(strip(portal.p-half, portal.p+half, portal.depth), "tunnel")
