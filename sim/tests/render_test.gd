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
	_check_field_contrast()
	await _check_fortress_print()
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

func _check_field_contrast() -> void:
	# Sample unpainted regions through the real lobby camera after tone mapping.
	# Keep the single GPU readback outside the timed frames.
	const F = preload("res://scripts/field_layout.gd")
	var img := get_viewport().get_texture().get_image()
	var camera := get_viewport().get_camera_3d()
	var scale_px := Vector2(img.get_size()) / get_viewport().get_visible_rect().size
	var surfaces := {
		"pvc": Vector3(7.5, 9.4, 0.0), "trapezoid": Vector3(5.1, 12.25, 0.2),
		"road": Vector3(4.63, 2.87, 0.2),
		"highland": Vector3(12.0, 5.6, F.DECK_HEIGHT), "fort": Vector3(F.FORT.x, F.FORT.y, 0.15)
	}
	for blue in [false, true]:
		var luma := {}
		for key in surfaces:
			var sample: Vector3 = surfaces[key]
			var p := F.side(Vector2(sample.x, sample.y), blue)
			var total := 0.0
			for dx in [-0.12, 0.0, 0.12]:
				for dy in [-0.12, 0.0, 0.12]:
					var world := GameConfig.rm_to_godot(p.x + dx, p.y + dy, sample.z)
					var px := Vector2i(camera.unproject_position(world) * scale_px)
					total += img.get_pixelv(px).get_luminance()
			luma[key] = total / 9.0
		print("Field luma ", "blue" if blue else "red", " ", luma)
		# Allow for the two renderers and camera sizes while protecting the
		# contrast against the floor and leaving headroom for white markings.
		for key in ["road", "trapezoid", "highland", "fort"]:
			if luma[key] - luma.pvc < 0.17 or luma[key] > 0.85:
				push_error("Field contrast out of range for %s %s" % ["blue" if blue else "red", key])
				_failed = true

func _check_fortress_print() -> void:
	# The 40 mm outline used to vanish against the PVC at shallow angles.
	var camera := Camera3D.new()
	camera.near = 0.08
	add_child(camera)
	camera.make_current()
	lobby_layer.hide()
	for blue in [false, true]:
		var p := GameConfig.Field.side(GameConfig.Field.FORT + Vector2(0, -1.17335), blue)
		var mark := GameConfig.rm_to_godot(p.x, p.y, 0.0015)
		for dx in [-0.6, 0.0, 0.6]:
			camera.look_at_from_position(mark + Vector3(dx, 0.55, -1.65 if blue else 1.65), mark)
			await RenderingServer.frame_post_draw
			var img := get_viewport().get_texture().get_image()
			var scale_px := Vector2(img.get_size()) / get_viewport().get_visible_rect().size
			var visible_samples := 0
			for i in range(-10, 11):
				var px := camera.unproject_position(mark + Vector3(i * 0.05, 0, 0)) * scale_px
				if img.get_pixelv(Vector2i(px)).get_luminance() > 0.55:
					visible_samples += 1
			if visible_samples < 19:
				push_error("Fortress print missing at %s, offset %s" % [p, dx])
				_failed = true
	menu.preview.make_current()
	lobby_layer.show()
	camera.queue_free()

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
