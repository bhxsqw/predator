extends "res://scripts/main.gd"
## Run with a real display: godot --path sim res://tests/render_test.tscn
## Example flags after the scene path: -- --live --drive --long --capture
## Only --live starts ONNX. Captures are saved under user:// after each sample.

const SAMPLE_FRAMES := 360
var _failed := false

func _capture_mouse_deferred() -> void:
	mouse_locked_in_match = false

func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		push_error("This test needs a GPU and a window.")
		get_tree().quit(1)
		return
	AppSettings.enable_rl_bridge = OS.get_cmdline_user_args().has("--live")
	AppSettings.enable_auto_aim = false
	AppSettings.default_fpv = true
	seed(17)
	super()
	# Hidden GPU runs supply synthetic input and drive focus changes explicitly.
	get_window().focus_exited.disconnect(_on_focus_lost)
	get_window().focus_entered.disconnect(_on_focus_gained)
	set_process_input(false)
	print("Viewport ", get_viewport().size, " MSAA=", get_viewport().msaa_3d,
		" VSync=", DisplayServer.window_get_vsync_mode(), " live=", AppSettings.enable_rl_bridge)
	await _measure("lobby")
	menu.operator_tab.button_pressed = true
	var start := Time.get_ticks_usec()
	_on_start_singleplayer()
	var spawned := Time.get_ticks_usec()
	await RenderingServer.frame_post_draw
	print("Spawn %.2f ms, first frame %.2f ms" % [
		(spawned - start) / 1000.0, (Time.get_ticks_usec() - start) / 1000.0])
	if MatchRules.robots.size() != 6 or not is_instance_valid(controlled_robot) or get_viewport().get_camera_3d() != controlled_robot.cam_fpv:
		push_error("Expected a 3v3 match and an active first-person camera.")
		get_tree().quit(1)
		return
	var drive := OS.get_cmdline_user_args().has("--drive")
	var origin: Vector3 = controlled_robot.global_position
	if drive:
		_check_mouse_look()
		_drive(true)
	await _measure("fpv")
	if drive:
		_drive(false)
		var distance: float = controlled_robot.global_position.distance_to(origin)
		print("Player displacement %.2f m" % distance)
		if distance < 0.5:
			push_error("Player did not leave spawn.")
			_failed = true
	controlled_robot.toggle_camera_view()
	if get_viewport().get_camera_3d() != controlled_robot.cam_tpv:
		push_error("Chase camera did not activate.")
		_failed = true
	elif drive:
		_check_mouse_look()
	await _measure("chase")
	var switch_view := InputEventKey.new()
	switch_view.pressed = true
	switch_view.keycode = KEY_F3
	_input(switch_view)
	await _measure("spectator")
	print("Robots=", MatchRules.robots.size(), " decisions=", rl_bridge.decisions_received)
	if get_viewport().get_camera_3d() != ob_camera or (AppSettings.enable_rl_bridge and rl_bridge.decisions_received == 0):
		push_error("Spectator camera or requested RL bridge was inactive.")
		get_tree().quit(1)
		return
	get_tree().quit(1 if _failed else 0)

func _drive(pressed: bool) -> void:
	var forward := InputEventKey.new()
	forward.keycode = KEY_W
	forward.pressed = pressed
	Input.parse_input_event(forward)

func _check_mouse_look() -> void:
	var camera := get_viewport().get_camera_3d()
	var before := camera.global_basis
	var motion := Vector2(12, 8)
	controlled_robot.apply_mouse_look(motion)
	if before.is_equal_approx(camera.global_basis):
		push_error("Mouse look did not update the camera before the next physics tick.")
		_failed = true
	controlled_robot.apply_mouse_look(-motion)

func _measure(view: String) -> void:
	# Time draw intervals independently of physics ticks and screenshot readback.
	for i in 60:
		await RenderingServer.frame_post_draw
	var count := SAMPLE_FRAMES
	if view != "lobby" and OS.get_cmdline_user_args().has("--long"):
		count *= 5
	var samples := PackedInt64Array()
	samples.resize(count)
	var track_motion := view == "fpv" and OS.get_cmdline_user_args().has("--drive")
	var camera := get_viewport().get_camera_3d()
	var previous := camera.global_position
	var chassis: Node3D = controlled_robot.chassis_visual if is_instance_valid(controlled_robot) else null
	var previous_chassis: Vector3 = chassis.global_position if is_instance_valid(chassis) else Vector3.ZERO
	var moving := 0
	var repeats := 0
	var chassis_repeats := 0
	var start := Time.get_ticks_usec()
	var last := start
	for i in count:
		await RenderingServer.frame_post_draw
		var now := Time.get_ticks_usec()
		samples[i] = now - last
		last = now
		if track_motion:
			if controlled_robot.get_real_velocity().length() > 0.8:
				moving += 1
				if camera.global_position.distance_squared_to(previous) < 1e-8:
					repeats += 1
				if is_instance_valid(chassis) and chassis.global_position.distance_squared_to(previous_chassis) < 1e-8:
					chassis_repeats += 1
			previous = camera.global_position
			if is_instance_valid(chassis):
				previous_chassis = chassis.global_position
	samples.sort()
	print("%s %.1f FPS, median %.2f ms, p95 %.2f ms, p99 %.2f ms, max %.2f ms, draws %d" % [
		view, count * 1e6 / (last - start), samples[count >> 1] / 1000.0,
		samples[ceili(count * 0.95) - 1] / 1000.0, samples[ceili(count * 0.99) - 1] / 1000.0,
		samples[-1] / 1000.0, Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)])
	if track_motion:
		print("Repeated camera positions while moving: %d/%d, chassis: %d/%d" % [repeats, moving, chassis_repeats, moving])
		if chassis_repeats > 0:
			push_error("Chassis visual repeated a position while the player was moving.")
			_failed = true
	if OS.get_cmdline_user_args().has("--capture"):
		var path := "user://render_%s.png" % view
		var err := get_viewport().get_texture().get_image().save_png(path)
		print(ProjectSettings.globalize_path(path), " ", error_string(err))
		if err != OK:
			_failed = true
