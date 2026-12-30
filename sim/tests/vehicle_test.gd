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
		red[0].visible = true
		await _shot("uwb", Vector3(3.27, 0.715, 8.45), red[0].position + Vector3(0, 0.48, 0), 28)
		red[0].visible = false
		red[1].visible = true
		_pose(red[1], 1.0)
		await _shot("fold", Vector3(5.23, 0.58, 7.92), Vector3(4.1, 0.12, 7.5), 30)
	_check_spin_and_approach(red[1])
	print("Vehicle test ", "FAILED" if failed else "PASSED")
	get_tree().quit(1 if failed else 0)

func _check_spin_and_approach(car) -> void:
	# Spin for 60 simulated seconds, then fold without rescaling the joints.
	for tick in 6000:
		car._spin_chassis(0.0594)
		car.cad_rig.update_drive(car.chassis_visual, Vector3.ZERO, true, 0.01)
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
	if not rig.leg:
		var mark := body.get_surface_override_material(body.mesh.get_surface_count() - 1)
		check(mark.albedo_texture.resource_path.ends_with("armor_%s.png" % car.spec.armor_glyph), "Shared chassis sticker")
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
		for offset in [-0.052, -0.017, 0.0]:
			car.chassis_visual.position.y = offset
			rig.update_drive(car.chassis_visual, Vector3.FORWARD, true, 0.01)
			for wheel in rig.wheels:
				check(absf(wheel.global_position.y - car.position.y - 0.060) < 0.0003, "Leg contact")
				check(wheel.global_basis.is_conformal(), "Non-circular wheel")
	_pose(car, 0)
	check(rig.pitch.global_basis.is_equal_approx(car.gimbal_pitch_node.global_basis), "Sight orientation")
	check(rig.pitch.global_position.distance_to(car.gimbal_pitch_node.global_position) < 0.0001, "Sight position")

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
