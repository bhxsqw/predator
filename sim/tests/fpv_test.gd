extends "res://scripts/main.gd"
## GPU check. Append -- --capture for stills or -- --drive for a real crossing.
## Like render_test, this uses the live arena, HUD and imported vehicle scenes.

var _failed := false

func _capture_mouse_deferred() -> void:
	mouse_locked_in_match = false

func _check(ok: bool, message: String) -> void:
	if not ok:
		_failed = true
		push_error(message)

func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		push_error("Use a rendering driver to test the camera on the CAD joints")
		get_tree().quit(1)
		return
	AppSettings.enable_rl_bridge = false
	AppSettings.enable_auto_aim = false
	AppSettings.default_fpv = true
	super()
	get_window().focus_exited.disconnect(_on_focus_lost)
	get_window().focus_entered.disconnect(_on_focus_gained)
	menu.operator_tab.button_pressed = true
	_on_start_singleplayer()
	set_process_input(false)
	set_physics_process(false)
	MatchRules.set_physics_process(false)
	for car in MatchRules.get_all_robots():
		car.set_physics_process(false)
		car.set_process(false)
	var cars := [MatchRules.robots.red_leg_1, MatchRules.robots.red_tunnel_1, MatchRules.robots.blue_sentry]
	for car in cars:
		_select_local_robot(car)
		car.set_process(false)
		var spawn: Vector3 = car.position
		car.position = GameConfig.rm_to_godot(4.1, 7.5)
		car.gimbal_yaw = -PI * 0.5
		car.chassis_visual.rotation = Vector3(0, car.gimbal_yaw, 0)
		_pose(car, 0.0, 0.0)
		var cam: Camera3D = car.cam_fpv
		_check(cam.current and cam.get_parent() == car.cad_rig.pitch, "No video feed on the pitch joint")
		_check(cam.position.y > 0.04 and cam.position.z > car.muzzle_node.position.z, "Lens must be above and behind the muzzle")
		_check(cam.global_basis.is_equal_approx(car.gimbal_pitch_node.global_basis), "Level sight")
		var monitor: Vector3 = car.cad_rig.barrel.to_global(Vector3(0, 0.0212, -0.181))
		var viewport_size := get_viewport().get_visible_rect().size
		var tip := cam.unproject_position(monitor) / viewport_size
		_check(absf(tip.x - 0.5) < 0.001 and tip.y > 0.65 and tip.y < 0.77, "SM01 framing " + str(tip))
		print(car.robot_id, " monitor ", tip)
		await _shot(car.robot_id + "_level")
		car.apply_mouse_look(Vector2(0, 900))
		_pose(car, car.gimbal_pitch, 0.0)
		_check(cam.global_basis.is_equal_approx(car.gimbal_pitch_node.global_basis), "Camera lag on depression")
		var front := cam.unproject_position(car.armor_plates[0].to_global(Vector3(0, 0.06, 0))) / viewport_size
		_check(front.y < 0.96 and front.y > 0.51, "Front deck not visible " + str(front))
		await _shot(car.robot_id + "_down")
		_check_spin(car)
		if not car.cad_rig.leg:
			await _check_tunnel(car)
		car.position = spawn
	if OS.get_cmdline_user_args().has("--drive"):
		await _drive_through_portal(MatchRules.robots.red_tunnel_1)
	print("FPV test ", "FAILED" if _failed else "PASSED")
	get_tree().quit(1 if _failed else 0)

func _pose(car, pitch: float, fold: float) -> void:
	car.gimbal_pitch = pitch
	car.tunnel_fold_alpha = fold
	car._sync_gimbal_rotation()
	car._record_chassis_visual_pose(0.01)
	car._render_player_pose(1.0)

func _check_spin(car) -> void:
	# The camera and barrel stay together between ticks, even at a yaw wrap.
	_pose(car, 0.0, 0.0)
	var aim: Transform3D = car.aim_cam_anchor.global_transform
	var muzzle: Transform3D = car.muzzle_node.global_transform
	car._chassis_visual_previous_rotation = Vector3(0.02, PI - 0.02, 0.03)
	car._chassis_visual_physics_rotation = Vector3(-0.03, -PI + 0.02, 0.02)
	car._previous_player_position = car.position + Vector3(0.02, 0.0, 0.0)
	for i in 11:
		car._render_player_pose(i / 10.0)
		_check(car.cam_fpv.global_basis.is_equal_approx(aim.basis), "Spinning chassis dragged the camera")
	_check(aim.is_equal_approx(car.aim_cam_anchor.global_transform), "Video interpolation moved aim sensor")
	_check(muzzle.is_equal_approx(car.muzzle_node.global_transform), "Video interpolation moved muzzle")

func _check_tunnel(car) -> void:
	var mouth: Vector2 = GameConfig.Field.PORTALS[2].p
	car.chassis_visual.rotation = Vector3(0, car.gimbal_yaw, 0)
	car.position = GameConfig.rm_to_godot(mouth.x - 0.75, mouth.y)
	var cam: Camera3D = car.cam_fpv
	var last := 0.0
	for i in 57:
		var fold := 1.0 - absf(i - 28) / 28.0
		car.tunnel_fold_alpha = fold
		car._update_visual_physics_fx(0.01)
		_pose(car, 0.0, fold)
		var roll := cam.global_rotation.z
		_check(roll >= last - 0.0001 if i <= 28 else roll <= last + 0.0001, "Discontinuous roll")
		last = roll
		_check(absf(cam.global_basis.z.z) < 0.001, "Folding turned away from the exit")
		_check(is_zero_approx(car.cam_tpv.global_rotation.z), "Chase view rolled")
		if i == 16:
			await _shot(car.robot_id + "_rolling")
		if i == 28:
			_check(absf(roll - PI * 0.5) < 0.0001, "Expected 90 degree roll")
			_check(absf(car.cad_rig.yaw.rotation.y - PI * 0.5) < 0.06, "Head not parked across deck")
			_check(cam.global_position.y - car.position.y < 0.24, "Camera above portal")
			car.position = GameConfig.rm_to_godot(mouth.x - 0.2, mouth.y)
			await _shot(car.robot_id + "_folded")
			car.position = GameConfig.rm_to_godot(mouth.x + 0.76, mouth.y)
	_check(is_zero_approx(last), "Unfold did not return to level")
	await _shot(car.robot_id + "_upright")

func _drive_through_portal(car) -> void:
	_select_local_robot(car)
	var mouth: Vector2 = GameConfig.Field.PORTALS[2].p
	car.position = GameConfig.rm_to_godot(mouth.x - 1.96, mouth.y, 0.22)
	car.set_physics_process(true)
	car.block_player_input(false)
	for tick in 30:
		await get_tree().physics_frame
	var forward := InputEventKey.new()
	forward.keycode = KEY_W
	forward.pressed = true
	Input.parse_input_event(forward)
	Input.flush_buffered_events()
	var crossed := false
	var recovered := false
	for tick in 330:
		await get_tree().physics_frame
		var cam: Camera3D = car.cam_fpv
		if absf(car.position.x - mouth.x) < 0.08:
			crossed = true
			_check(car.tunnel_fold_state == "crawling", "Upright inside portal")
			_check(absf(cam.global_rotation.z - PI * 0.5) < 0.001, "Camera not on its side")
			_check(-cam.global_basis.z.x > 0.999, "Forward input and view diverged")
		if car.position.x > mouth.x + 1.0 and car.tunnel_fold_state == "normal":
			recovered = absf(cam.global_rotation.z) < 0.001
			break
	forward.pressed = false
	Input.parse_input_event(forward)
	Input.flush_buffered_events()
	_check(crossed and recovered, "Failed to drive through portal and recover")

func _shot(key: String) -> void:
	if not OS.get_cmdline_user_args().has("--capture"):
		return
	for i in 3:
		await RenderingServer.frame_post_draw
	var path := "user://fpv_" + key + ".png"
	_check(get_viewport().get_texture().get_image().save_png(path) == OK, "Capture " + key)
