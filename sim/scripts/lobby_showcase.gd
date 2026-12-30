extends Control
## An isolated studio. It shares the match's meshes and armor materials, but
## only draws while the player changes the selection or rotates the vehicle.
const Models := preload("res://scripts/robot_mesh_builder.gd")
class DisplayModel extends Node3D:
	var robot_id := "showcase"

var _studio: SubViewport
var _camera: Camera3D
var _model: DisplayModel
var _rim: DirectionalLight3D
var _motion: Tween
var _pose := 0.0
var _dragging := false
var _key := ""
var _glow: GradientTexture2D
var _shadow: GradientTexture2D
var tint := Color.WHITE
var badge := ""
var number_font: Font

func setup(font: Font) -> void:
	number_font = font
	mouse_default_cursor_shape = Control.CURSOR_DRAG
	_glow = _falloff(Color.WHITE)
	_shadow = _falloff(Color.BLACK)
	visibility_changed.connect(_visibility)
	if DisplayServer.get_name() == "headless":
		return
	_studio = SubViewport.new()
	_studio.size = Vector2i(840, 720)
	_studio.own_world_3d = true
	_studio.transparent_bg = true
	_studio.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_studio.msaa_3d = Viewport.MSAA_4X
	_studio.mesh_lod_threshold = 0.25
	_studio.gui_disable_input = true
	add_child(_studio)
	var portrait := TextureRect.new()
	portrait.mouse_filter = Control.MOUSE_FILTER_IGNORE
	portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	add_child(portrait)
	portrait.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	portrait.texture = _studio.get_texture()
	_camera = Camera3D.new()
	_camera.fov = 28.0
	_camera.near = 0.01
	_camera.far = 6.0
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color.BLACK
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("dfe8fa")
	env.ambient_light_energy = 0.35
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_white = 2.0
	env.ssao_enabled = RenderingServer.get_rendering_device() != null
	env.ssao_radius = 0.085
	env.ssao_intensity = 2.0
	_camera.environment = env
	_studio.add_child(_camera)
	_light(Vector3(-56, -34, 0), Color("fff5ed"), 1.16)
	_light(Vector3(-23, 73, 0), Color("c4e4ff"), 0.58)
	_light(Vector3(-28, 150, 0), Color("ccedff"), 2.45)
	_rim = _light(Vector3(-19, -138, 0), Color.WHITE, 2.5)

func _light(angle: Vector3, color: Color, energy: float) -> DirectionalLight3D:
	var lamp := DirectionalLight3D.new()
	lamp.rotation_degrees = angle
	lamp.light_color = color
	lamp.light_energy = energy * (1.0 if RenderingServer.get_rendering_device() != null else 0.56)
	_studio.add_child(lamp)
	return lamp

func _falloff(color: Color) -> GradientTexture2D:
	var tex := GradientTexture2D.new()
	tex.width = 256
	tex.height = 256
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(0.5, 0.0)
	tex.gradient = Gradient.new()
	tex.gradient.offsets = PackedFloat32Array([0.0, 0.44, 1.0])
	tex.gradient.colors = PackedColorArray([color, Color(color,0.48), Color(color,0.0)])
	return tex

func _visibility() -> void:
	if not is_visible_in_tree():
		_dragging = false
		if _motion and _motion.is_valid():
			_motion.kill()
		_key = ""
		if _studio:
			_studio.render_target_update_mode = SubViewport.UPDATE_DISABLED

func display(side: String, seat: String, chassis: String, number: int, accent: Color, animate := true) -> void:
	var key := side + seat + chassis
	if key == _key:
		return
	_key = key
	tint = accent
	badge = "%02d" % number
	queue_redraw()
	if not _studio:
		return
	if _motion and _motion.is_valid():
		_motion.kill()
	if _model:
		_model.free()
	_model = DisplayModel.new()
	var parts := Models.build_robot_visuals(_model, side, GameConfig.vehicle_spec(seat, chassis))
	_studio.add_child(_model)
	var rig: Models.CadRig = parts.rig
	var leg := rig.leg
	rig.update_drive(parts.chassis_visual, Vector3.ZERO, 0.0)
	parts.gimbal_yaw_node.rotation.y = deg_to_rad({1: 25, 3: 13, 4: -13, 7: -14}[number])
	parts.gimbal_pitch_node.rotation.x = deg_to_rad(7.0 if number == 1 else 2.0)
	rig.update_gimbal(parts.chassis_visual, parts.gimbal_yaw_node, parts.gimbal_pitch_node, 0.0, 0.1)
	_rim.light_color = tint
	var target := Vector3.UP * (0.23 if leg else 0.158)
	var elevation := {1: 0.37, 3: 0.48, 4: 0.66, 7: 0.55}
	_camera.position = target + Vector3(0.0, 0.48 if leg else elevation[number], 1.29 if leg else 1.43)
	_camera.look_at(target)
	_pose = deg_to_rad({1: -124, 3: -133, 4: 138, 7: -145}[number])
	_turn(_pose - 0.56 if animate else _pose)
	if animate:
		_motion = create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		_motion.tween_method(_turn, _pose - 0.56, _pose, 0.48)

func _turn(yaw: float) -> void:
	if _model:
		_model.rotation.y = yaw
		_studio.render_target_update_mode = SubViewport.UPDATE_ONCE

func _gui_input(event: InputEvent) -> void:
	if not _model:
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		_dragging = event.pressed
		if _dragging and _motion and _motion.is_valid():
			_motion.kill()
		if event.double_click:
			_turn(_pose)
	elif event is InputEventMouseMotion and _dragging:
		_turn(_model.rotation.y + event.relative.x * 0.012)

func _draw() -> void:
	if not number_font:
		return
	var mid := size * Vector2(0.5, 0.5)
	draw_texture_rect(_glow, Rect2(mid - size * 0.69, size * 1.38), false, Color(tint, 0.20))
	var px := int(size.y * 0.96)
	var width := number_font.get_string_size(badge, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x
	draw_string(number_font, Vector2(mid.x - width * 0.5, size.y * 0.78), badge,
		HORIZONTAL_ALIGNMENT_LEFT, -1, px, Color(tint, 0.125))
	var radius := size.x * 0.438
	draw_set_transform(Vector2(mid.x, size.y * 0.821), 0.0, Vector2(1.0, 0.23))
	draw_arc(Vector2.ZERO, radius, 0, TAU, 128, Color(tint, 0.42), 1.3, true)
	draw_arc(Vector2.ZERO, radius + 6, 0.34, 1.6, 48, Color(tint, 0.54), 2.2, true)
	draw_arc(Vector2.ZERO, radius + 6, PI + 0.34, PI + 1.6, 48, Color(tint, 0.54), 2.2, true)
	draw_set_transform(Vector2.ZERO)
	draw_texture_rect(_shadow, Rect2(size * Vector2(0.09, 0.69), size * Vector2(0.82, 0.26)), false, Color(0,0,0,0.9))
