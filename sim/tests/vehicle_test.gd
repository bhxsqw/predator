extends "res://scripts/main.gd"
## Run with a GPU like render_test.tscn. Pass -- --capture for model checks.

var failed := false

func _capture_mouse_deferred() -> void:
	mouse_locked_in_match = false

func check(ok: bool, message: String) -> void:
	if not ok:
		failed = true
		push_error(message)

func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		push_error("Use a real rendering driver for the vehicle test")
		get_tree().quit(1)
		return
	AppSettings.enable_rl_bridge = false
	AppSettings.enable_auto_aim = false
	super()
	menu.operator_tab.button_pressed = true
	_on_start_singleplayer()
	set_process_input(false)
	set_physics_process(false)
	hud_node.visible = false
	ob_camera.current = true
	var red := [MatchRules.robots.red_leg_1, MatchRules.robots.red_tunnel_1, MatchRules.robots.red_sentry]
	var blue := [MatchRules.robots.blue_leg_1, MatchRules.robots.blue_tunnel_1, MatchRules.robots.blue_sentry]
	for cars in [red, blue]:
		for i in 3:
			var car = cars[i]
			car.set_process(false)
			car.set_physics_process(false)
			car.hp_label_3d.visible = false
			car.position = GameConfig.rm_to_godot(4.1, 6.73 + i * 0.77)
			car.chassis_visual.rotation = Vector3(0, -1.28, 0)
			car.gimbal_yaw = -1.36
			car._sync_gimbal_rotation()
			car._record_chassis_visual_pose(0.01)
			_check_vehicle(car, i)
		_set_team_visible(cars, false)
	for i in 3:
		check(red[i].cad_rig.wheels[0].mesh == blue[i].cad_rig.wheels[0].mesh, "Shared CAD wheels")
		var mesh: MeshInstance3D = blue[i].accent_nodes[0]
		var mat := mesh.get_surface_override_material(mesh.get_meta("accent_surface_idx"))
		check(mat.albedo_color.b > mat.albedo_color.r, "Blue lights")
		ROBOT_SCRIPT.MESH_BUILDER.set_robot_powered(red[i].armor_plates, red[i].accent_nodes, "red", false)
		check(red[i].armor_plates[0].collision_layer == 0 and blue[i].armor_plates[0].collision_layer == 4, "Independent power state")
		check(mesh.get_surface_override_material(mesh.get_meta("accent_surface_idx")) == mat, "Other team still lit")
		ROBOT_SCRIPT.MESH_BUILDER.set_robot_powered(red[i].armor_plates, red[i].accent_nodes, "red", true)
	if OS.get_cmdline_user_args().has("--capture"):
		for cars in [red, blue]:
			_set_team_visible(cars, true)
			await _shot(cars[0].team, Vector3(6.65, 1.02, 7.53), Vector3(4.1, 0.258, 7.5), 31)
			_set_team_visible(cars, false)
		await _armor_strip(red, 0.0)
		await _armor_strip(blue, 0.35)
		red[0].visible = true
		await _shot("uwb", Vector3(3.27, 0.615, 8.45), red[0].position + Vector3(0, 0.38, 0), 28)
		red[0].visible = false
		red[1].visible = true
		_pose(red[1], 1.0)
		await _shot("fold", Vector3(5.23, 0.58, 7.92), Vector3(4.1, 0.12, 7.5), 30)
	_check_spin_and_approach(red[1])
	await _check_leg_jump(red[0], blue[0])
	print("Vehicle test ", "FAILED" if failed else "PASSED")
	get_tree().quit(1 if failed else 0)

func _check_spin_and_approach(car) -> void:
	# Spin for 60 simulated seconds, then fold without rescaling the joints.
	for tick in 6000:
		car._spin_chassis(0.0594)
		car.cad_rig.update_drive(car.chassis_visual, Vector3.ZERO, 0.01)
	_pose(car, 0.2)
	for part in [car.chassis_visual, car.cad_rig.yaw] + car.cad_rig.wheels:
		var basis: Basis = part.basis
		check((basis.transposed() * basis).is_equal_approx(Basis.IDENTITY), "Spin drift on " + part.name)
	# Slowing down at the portal must not undo the fold before entering.
	var mouth: Vector2 = GameConfig.Field.PORTALS[2].p
	car.position = GameConfig.rm_to_godot(mouth.x + 0.78, mouth.y)
	car.velocity = Vector3.LEFT * 2.0
	car._update_tunnel_fold(0.01)
	check(car.tunnel_fold_state == "folding", "Late fold")
	car.velocity = Vector3.LEFT * 0.5
	for tick in 30:
		car.position += car.velocity * 0.01
		car._update_tunnel_fold(0.01)
	check(car.tunnel_fold_state == "crawling", "Fold reversed while slowing down")

func _pose(car, amount: float) -> void:
	car.cad_rig.update_gimbal(car.chassis_visual, car.gimbal_yaw_node, car.gimbal_pitch_node, amount, 0.1)

func _check_vehicle(car, i: int) -> void:
	var rig = car.cad_rig
	check(rig.leg == (i == 0), "Role to model")
	check(rig.yaw.has_node("Mid360") == (i == 2), "Only sentries carry the MID-360")
	check(rig.wheels.size() == (2 if i == 0 else 4), "Wheel count")
	check(car.armor_plates.size() == 4 and not car.accent_nodes.is_empty(), "Armor and lamps")
	for plate in car.armor_plates:
		check(plate.get_meta("glyph") == ["3", "4", "sentry"][i], "Wrong glyph")
		check(plate.get_child_count() == 1 and plate.get_child(0) is CollisionShape3D, "Double armor geometry")
	var body: MeshInstance3D = rig.yaw.get_parent()
	_check_armor_faces(car, body)
	if not rig.leg:
		_pose(car, 1)
		var top := 0.0
		for part in body.find_children("*", "MeshInstance3D", true, false):
			if not part.visible or part.mesh == null:
				continue
			for surface in part.mesh.get_surface_count():
				var vertices: PackedVector3Array = part.mesh.surface_get_arrays(surface)[Mesh.ARRAY_VERTEX]
				for point in vertices:
					top = maxf(top, (part.global_transform * point).y - car.position.y)
		check(top < 0.240 and top > 0.22, "Folded tunnel height %s" % top)
		print(car.robot_id, " folded ", snappedf(top * 1000, 0.01), " mm")
	else:
		check(absf(body.position.y - 0.19267128) < 0.00001, "Hip above the lower stop")
		var rear_lamp := false
		for point in body.mesh.surface_get_arrays(body.get_meta("accent_surface_idx"))[Mesh.ARRAY_VERTEX]:
			if point.y > 0.06 and absf(point.x) < 0.08:
				check(point.z > 0.18, "Rear lamp must face chassis +Z")
				rear_lamp = true
		check(rear_lamp, "Rear light bar missing")
		_check_linkage(car, body)
		for lean in [-0.13, 0.13, 0.0]:
			car.chassis_visual.rotation.x = lean
			rig.update_drive(car.chassis_visual, Vector3.FORWARD, 0.01)
			_check_low_legs(car)
	_pose(car, 0)
	check(rig.pitch.global_basis.is_equal_approx(car.gimbal_pitch_node.global_basis), "Sight orientation")
	check(rig.pitch.global_position.distance_to(car.gimbal_pitch_node.global_position) < 0.0001, "Sight position")

func _check_low_legs(car) -> void:
	var body: Node3D = car.cad_rig.yaw.get_parent()
	for wheel in car.cad_rig.wheels:
		check(absf(body.to_local(wheel.global_position).y + 0.13267128) < 0.0001, "Leg above lower stop")
		check(absf(wheel.global_position.y - car.position.y - 0.060) < 0.0003, "Leg contact")
		check(wheel.global_basis.is_conformal(), "Non-circular wheel")

func _check_linkage(car, body: Node3D) -> void:
	# Check the original pins through the extended stroke, including the
	# last 45 mm of travel beyond the GLB preview.
	for side in ["L", "R"]:
		var lower: Node3D = body.find_child("Lower" + side, true, false)
		var rod: Node3D = body.find_child("TieRod" + side, true, false)
		var sleeve: Node3D = body.find_child("GasBody" + side, true, false)
		var shaft: Node3D = body.find_child("GasShaft" + side, true, false)
		for step in range(20, -1, -1):
			car.cad_rig.update_drive(car.chassis_visual, Vector3.ZERO, 0.0, step / 20.0)
			var distal := lower.to_global(Vector3(0.0, 0.05705254, 0.04712757))
			var gap := rod.to_local(distal) - Vector3(0.0, 0.00107049, 0.15999642)
			check(Vector2(gap.y, gap.z).length() < 0.00005, "Tie rod detached")
			var axis := Vector3(0.0, -0.02033936, 0.12957227).normalized()
			var direction := sleeve.global_position.direction_to(shaft.global_position)
			check((sleeve.global_basis * axis).dot(direction) > 0.99999, "Sleeve misaligned")
			check((shaft.global_basis * axis).dot(direction) > 0.99999, "Piston misaligned")

func _check_leg_jump(car, replica) -> void:
	# Drop to the floor, request a buffered jump, then watch the first contact
	# and the following suspension ticks. A remote car has no local floor flag.
	car.position = GameConfig.rm_to_godot(5.0, 6.7, 0.10)
	car.control_mode = "player"
	car.block_player_input(true)
	car.set_physics_process(true)
	replica.control_mode = "remote"
	replica.collision_layer = 0
	for tick in 35:
		await get_tree().physics_frame
		_check_low_legs(car)
	check(car.is_on_floor(), "Leg car failed to reach the ground")
	var cues: Array[AudioStream] = []
	var capture := func(child: Node) -> void:
		if child is AudioStreamPlayer:
			cues.append(child.stream)
	car.child_entered_tree.connect(capture)
	car.cam_fpv.current = true
	var enabled := AppSettings.leg_sounds
	AppSettings.leg_sounds = false
	car._play_leg_sound(ROBOT_SCRIPT.LEG_CONTACT, 1.0, 1.0)
	check(cues.is_empty(), "Muted suspension played a sound")
	AppSettings.leg_sounds = enabled
	var start_y: float = car.position.y
	replica.position = car.position
	car._jump_buffer_timer = 0.1
	var longest := 0.0
	var dip := 0.0
	var command: float = car.gimbal_pitch
	var down := 0.0
	var up := 0.0
	var airborne := false
	var landed := false
	var impact_down := 0.0
	var impact_up := 0.0
	for tick in 100:
		var previous_y: float = car.position.y
		await get_tree().physics_frame
		if tick % 4 == 0:
			replica.apply_network_state(car.serialize_state())
		replica._interpolate_remote_pose(0.01)
		replica._record_chassis_visual_pose(0.01)
		var body: Node3D = car.cad_rig.yaw.get_parent()
		var length := -body.to_local(car.cad_rig.wheels[0].global_position).y
		longest = maxf(longest, length)
		check(length >= 0.13266 and length <= 0.32715, "Jump exceeds the calf stop")
		check(absf(length - (0.13267128 + car.leg_lift * 0.19446672)) < 0.0001, "Linkage differs from physical extension")
		for wheel in car.cad_rig.wheels:
			check(absf(wheel.global_position.y - car.position.y - 0.060) < 0.00035, "Tire slipped off collision plane")
		car._render_player_pose(0.5)
		var axle_y := lerpf(previous_y, car.position.y, 0.5) + 0.060
		check(absf(car.cad_rig.wheels[0].global_position.y - axle_y) < 0.00035, "Tire slipped between physics ticks")
		car._render_player_pose(1.0)
		check(replica.cad_rig.wheels[0].global_position.y >= replica.position.y + 0.059, "Remote tire below collision plane")
		check(replica.position.y > start_y - 0.012, "Remote car below ground")
		if tick == 19:
			check(replica.leg_lift > 0.4, "Remote jump pose missing")
		check(car.cam_fpv.global_basis.is_equal_approx(car.gimbal_pitch_node.global_basis), "Sight separated from the gun")
		var sight: float = car.gimbal_pitch_node.rotation.x - command
		check(is_equal_approx(car.transmitted_pitch(), car.gimbal_pitch_node.rotation.x), "Remote pitch mismatch")
		if not airborne:
			down = minf(down, sight)
			if down < deg_to_rad(-2.0):
				up = maxf(up, sight)
			if not car.is_on_floor():
				airborne = true
		elif car.is_on_floor():
			landed = true
			dip = maxf(dip, -car.chassis_visual.rotation.x)
			impact_down = minf(impact_down, sight)
			if impact_down < deg_to_rad(-2.5):
				impact_up = maxf(impact_up, sight)
	car.set_physics_process(false)
	car.child_entered_tree.disconnect(capture)
	var expected := [ROBOT_SCRIPT.LEG_MOTOR, ROBOT_SCRIPT.LEG_STOP, ROBOT_SCRIPT.LEG_CONTACT, ROBOT_SCRIPT.LEG_STOP]
	check(cues == (expected if enabled else []), "Expected one motor, launch, tire contact and suspension stop in order")
	# --fixed-fps can advance a whole jump before the mixer drains one clip.
	var deadline := Time.get_ticks_msec() + 1500
	while not car.find_children("*", "AudioStreamPlayer", false, false).is_empty() and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	check(car.find_children("*", "AudioStreamPlayer", false, false).is_empty(), "One-shot sound players did not release")
	_check_low_legs(car)
	_check_low_legs(replica)
	check(landed and longest > 0.327 and car.is_on_floor(), "Expected a complete jump and landing")
	check(up > deg_to_rad(2.0), "Jump sight did not dip then rise")
	check(car.gimbal_pitch == command and absf(car.gimbal_pitch_node.rotation.x - command) < deg_to_rad(0.15), "Jump left a pitch offset")
	check(impact_up > deg_to_rad(2.0), "Sight did not follow compression and recovery")
	check(dip > deg_to_rad(4.5) and dip < deg_to_rad(7.5), "Landing pitch outside the balancing range")
	check(absf(car.chassis_visual.rotation.x) < deg_to_rad(0.15), "Landing pitch did not settle")
	print("Takeoff sight %.2f to %.2f degrees" % [rad_to_deg(down), rad_to_deg(up)])
	print("Landing sight %.2f to %.2f degrees" % [rad_to_deg(impact_down), rad_to_deg(impact_up)])
	print("Landing pitch %.2f degrees, settled to %.2f" % [rad_to_deg(dip), rad_to_deg(car.chassis_visual.rotation.x)])
	print("Vertical hip-to-axle span: 132.67 mm -> %.2f mm -> 132.67 mm" % (longest * 1000.0))

func _check_armor_faces(car, body: MeshInstance3D) -> void:
	var print_surface := -1
	for i in body.mesh.get_surface_count():
		if body.mesh.surface_get_material(i).resource_name == "armor_mark":
			print_surface = i
	check(print_surface >= 0, "Missing AM02 print")
	if print_surface < 0:
		return
	var mat := body.get_surface_override_material(print_surface) as StandardMaterial3D
	if mat == null or mat.albedo_texture == null:
		check(false, "Missing AM02 sticker texture")
		return
	check(mat.albedo_texture.resource_path.ends_with("armor_%s.png" % car.spec.armor_glyph), "Wrong AM02 print")
	check(not mat.texture_repeat and mat.roughness > 0.7 and mat.metallic < 0.1, "AM02 finish")
	var print_arrays := body.mesh.surface_get_arrays(print_surface)
	var skin: PackedVector3Array = print_arrays[Mesh.ARRAY_VERTEX]
	# Some CAD viewers ignore the GLB sampler's clamp mode.
	for uv in print_arrays[Mesh.ARRAY_TEX_UV]:
		check(uv.x > 0.0 and uv.y > 0.0 and uv.x < 1.0 and uv.y < 1.0, "AM02 print wraps at the edges")
	var lights: PackedVector3Array = body.mesh.surface_get_arrays(body.get_meta("accent_surface_idx"))[Mesh.ARRAY_VERTEX]
	for plate in car.armor_plates:
		var local: Transform3D = plate.global_transform.affine_inverse() * body.global_transform
		var face := local * skin
		var windows := local * lights
		var edges := 0
		for point in face:
			if absf(point.z - 0.01056) < 0.0002 and absf(point.x) > 0.066:
				edges += 1
		check(edges >= 4, "AM02 skin must span the full plate")
		for side in [-1.0, 1.0]:
			var inner := 0.0
			var outer := 0.0
			for point in windows:
				if absf(point.z - 0.008) > 0.0002 or point.x * side <= 0.0:
					continue
				if absf(point.x) < 0.06:
					inner = maxf(inner, absf(point.y))
				else:
					outer = maxf(outer, absf(point.y))
			check(absf(inner - 0.0205) < 0.0005 and absf(outer - 0.0286) < 0.0005, "AM02 tapered light guide")

func _armor_strip(cars: Array, angle: float) -> void:
	# Match front plate orientation and distance across different chassis heights.
	var size: Vector2i = get_viewport().size
	var width := mini(size.x, size.y)
	var strip := Image.create(width * cars.size(), width, false, Image.FORMAT_RGB8)
	for i in cars.size():
		var car = cars[i]
		var plate: Node3D = car.armor_plates[0]
		var center := plate.global_position + plate.global_basis.z * 0.008
		car.visible = true
		ob_camera.position = center + plate.global_basis * Vector3(sin(angle), 0, cos(angle)) * 0.49
		ob_camera.look_at(center, plate.global_basis.y)
		ob_camera.fov = 20.0
		for frame in 4:
			await RenderingServer.frame_post_draw
		var shot := get_viewport().get_texture().get_image()
		shot.convert(strip.get_format())
		strip.blit_rect(shot, Rect2i((size - Vector2i.ONE * width) / 2, Vector2i.ONE * width), Vector2i(i * width, 0))
		car.visible = false
	check(strip.save_png("user://vehicles_armor_%s.png" % cars[0].team) == OK, "AM02 comparison")

func _set_team_visible(cars: Array, show_team: bool) -> void:
	for car in cars:
		car.visible = show_team

func _shot(key: String, pos: Vector3, target: Vector3, fov: float) -> void:
	ob_camera.position = pos
	ob_camera.look_at(target)
	ob_camera.fov = fov
	for i in 4:
		await RenderingServer.frame_post_draw
	check(get_viewport().get_texture().get_image().save_png("user://vehicles_%s.png" % key) == OK, "Capture")
