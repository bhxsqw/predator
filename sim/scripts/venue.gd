extends RefCounted
## Non-colliding stage dressing. The lobby's orthographic camera omits
## the room surrounding the field, but keeps all floor lettering.
const ROOM_LAYER := 16
var font := SystemFont.new()

func build(parent: Node3D) -> void:
	font.font_names = PackedStringArray(["Lato","DejaVu Sans","Arial"])
	font.font_weight = 900
	font.font_italic = true
	# Floor lettering is included in the CAD field.
	var room := Node3D.new()
	room.name = "Venue"
	parent.add_child(room)
	for i in range(4):
		var side := Node3D.new()
		side.rotation.y = i*PI/2
		side.position = Vector3(14,0,7.5) - side.basis.z * (15.5 if i%2==0 else 22.0)
		room.add_child(side)
		_wall(side, 44.0 if i%2==0 else 31.0, i)

func _label(txt: String, height: float) -> Label3D:
	var label := Label3D.new()
	label.font = font
	label.text = txt
	label.font_size = 96
	label.outline_size = 0
	label.pixel_size = height/96
	label.modulate = Color("e0e5e7")
	label.double_sided = false
	label.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	label.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	return label

func _wall(side: Node3D, width: float, index: int) -> void:
	var wall := MeshInstance3D.new()
	var panel := QuadMesh.new()
	panel.size = Vector2(width,14.0)
	var mat := ShaderMaterial.new()
	mat.shader = preload("res://scripts/venue.gdshader")
	mat.set_shader_parameter("span",width)
	mat.set_shader_parameter("side", index)
	panel.material = mat
	wall.layers = ROOM_LAYER
	wall.mesh = panel
	wall.position.y = 6.0
	wall.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	side.add_child(wall)
	for i in [-1,0,1]:
		var text := "RMUC    /    2027" if i == 0 else "ROBOMASTER"
		var label := _label(text,0.62 if i==0 else 0.46)
		label.layers = ROOM_LAYER
		label.position = Vector3(i*width*0.33,3.56,0.03)
		label.modulate = Color("a0afc0") if i == 0 else Color("71859c")
		side.add_child(label)
