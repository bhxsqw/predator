extends "res://scripts/main.gd"
## Optional --capture writes screenshots into user:// without touching user settings.
var failed := false
var capture := false

func _capture_mouse_deferred() -> void:
	pass

func expect(ok: bool, caption: String) -> void:
	if not ok:
		push_error(caption)
		failed = true

func click(control: Control) -> void:
	var point := control.get_global_rect().get_center()
	var motion := InputEventMouseMotion.new()
	motion.position = point
	get_viewport().push_input(motion, true)
	for down in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.position = point
		event.pressed = down
		get_viewport().push_input(event, true)

func frame(title: String) -> void:
	if menu._slide and menu._slide.is_running():
		menu._slide.custom_step(1.0)
	if menu.board._vehicle._motion and menu.board._vehicle._motion.is_running():
		menu.board._vehicle._motion.custom_step(1.0)
	for i in 5:
		await get_tree().process_frame
	var section: Control = menu._room_shell if menu._room_shell.visible else menu._pages[menu.page]
	print(title, " ", section.get_rect(), "   map ", menu._map_bar.get_rect())
	expect(section.position.y > 63 and section.get_rect().end.y < menu._footer.position.y - 12, title + " overlaps header or footer")
	expect(section.get_rect().end.x < menu._map_bar.position.x, title + " overlaps map controls")
	if capture:
		await RenderingServer.frame_post_draw
		var img := get_viewport().get_texture().get_image()
		var lit := 0
		for y in range(40, 54, 2):
			for x in range(67, 79, 2):
				if img.get_pixel(img.get_width() * x / 100, img.get_height() * y / 100).r > 0.22:
					lit += 1
		expect(lit > 8, "Field preview is hidden in " + title)
		img.save_png("user://lobby_" + title + ".png")
		img.resize(1280, roundi(1280.0 * img.get_height() / img.get_width()), Image.INTERPOLATE_LANCZOS)
		img.save_png("user://small_" + title + ".png")

func _ready() -> void:
	AppSettings.enable_rl_bridge = false
	AppSettings.enable_auto_aim = false
	capture = OS.get_cmdline_user_args().has("--capture") and DisplayServer.get_name() != "headless"
	super()
	get_window().focus_exited.disconnect(_on_focus_lost)
	set_process_input(false)
	print("Results ", OS.get_user_data_dir())
	await frame("home")
	expect(menu.page == menu.HOME and menu.preview.current, "Home preview")
	var start := menu.preview.transform
	menu.handle_key(KEY_V)
	menu._angle_motion.custom_step(0.30)
	expect(menu._plan_weight > 0.0 and menu._plan_weight < 1.0 and not start.is_equal_approx(menu.preview.transform), "Camera must move through real 3D poses")
	var current := menu.preview.transform
	menu.handle_key(KEY_V)
	expect(current.is_equal_approx(menu.preview.transform), "Reversing during a move jumps")
	menu._angle_motion.custom_step(1.0)
	expect(start.is_equal_approx(menu.preview.transform), "Camera return")
	menu.plan_button.button_pressed = true
	menu._angle_motion.custom_step(1.0)
	await frame("plan")
	menu.handle_key(KEY_V)
	menu._angle_motion.custom_step(1.0)
	menu.handle_key(KEY_ENTER)
	await frame("local")
	expect(menu.page == menu.LOCAL, "Enter local mode")
	menu.handle_key(KEY_ENTER)
	await frame("quick")
	expect(menu.page == menu.QUICK, "Enter bot match settings")
	click(menu.board._cards[1])
	var low_portrait := menu.board._cards[1]._image
	click(menu.board._chassis_tabs[0])
	expect(menu.board._cards[1]._image != low_portrait, "4 portrait follows chassis")
	expect(menu.board.quick.driver == "tunnel_infantry", "4 keeps its seat")
	await frame("quick_four")
	click(menu.board._start)
	expect(controlled_robot == MatchRules.robots.red_tunnel_1 and controlled_robot.cad_rig.leg, "Drive #4 with legs in quick play")
	expect(MatchRules.robots.red_leg_1.cad_rig.leg and not MatchRules.robots.blue_tunnel_1.cad_rig.leg, "Quick chassis isolation")
	await check_four()
	_return_to_lobby()
	menu.navigate(menu.QUICK)
	menu.handle_key(KEY_ESCAPE)
	menu.handle_key(KEY_DOWN)
	menu.handle_key(KEY_ENTER)
	expect(menu.page == menu.CUSTOM, "Keyboard room navigation")
	await frame("room")
	expect(menu.board._nameplate.text == "串联腿步兵", "Wheel-leg title")
	expect(menu.board._cards[1]._image == low_portrait, "Quick build leaked into custom room")
	expect(menu.board._cards[0].tooltip_text.contains("150 HP") and menu.board._cards[0].tooltip_text.contains("17 mm"), "Infantry card stats")
	if capture:
		var preview := menu.board._vehicle
		var original: float = preview._model.rotation.y
		var down := InputEventMouseButton.new()
		down.position = preview.get_global_rect().get_center()
		down.button_index = MOUSE_BUTTON_LEFT
		down.pressed = true
		var motion := InputEventMouseMotion.new()
		motion.position = down.position
		get_viewport().push_input(motion, true)
		get_viewport().push_input(down, true)
		motion.position.x += 37
		motion.relative = Vector2(37,0)
		get_viewport().push_input(motion, true)
		down.pressed = false
		get_viewport().push_input(down, true)
		expect(absf(original - preview._model.rotation.y) > 0.1, "Dragging the model")
	menu.handle_key(KEY_LEFT)
	expect(local_room.driver == "hero", "Arrow wrap to hero")
	menu.handle_key(KEY_RIGHT)
	expect(local_room.driver == "leg_infantry", "Cycle back to #3")
	click(menu.board._chassis_tabs[1])
	expect(local_room.config.red_3_chassis == "tunnel", "3 chassis tabs")
	expect(menu.board._nameplate.text == "低姿步兵", "Title follows chassis selection")
	click(menu.board._cards[1])
	click(menu.board._chassis_tabs[0])
	expect(local_room.config.red_4_chassis == "leg" and local_room.config.red_3_chassis == "tunnel", "Independent infantry")
	expect(menu.board._nameplate.text == "串联腿步兵" and menu.board._vehicle.badge == "04", "4 leg preview")
	await frame("four")
	click(menu.board._cards[2])
	click(menu.board._chassis_tabs[0])
	expect(local_room.config.red_7_chassis == "leg" and menu.board._nameplate.text == "哨兵", "7 leg selection")
	await frame("seven")
	click(menu.board._teams.blue)
	click(menu.board._cards[3])
	click(menu.board._chassis_tabs[0])
	expect(local_room.config.blue_1_chassis == "leg", "1 leg selection")
	expect(menu.board._cards[3].selected and local_room.driver == "hero", "Direct hero pick")
	menu.board._edit.pressed.emit()
	await get_tree().process_frame
	await get_tree().process_frame
	click(menu.board._slot_chassis["blue:tunnel_infantry"])
	expect(local_room.config.blue_4_chassis == "standard" and local_room.driver == "hero", "Edit AI chassis independently")
	menu.board._slots["red:tunnel_infantry"].pressed.emit()
	expect(local_room.mode("red", "tunnel_infantry") == "off", "Toggle AI")
	await frame("lineup")
	menu.handle_key(KEY_ESCAPE)
	expect(menu.page == menu.CUSTOM and not menu.board.editing(), "Close lineup")
	menu.observer_tab.button_pressed = true
	expect(local_room.driver == "ob", "Spectator tab")
	menu.handle_key(KEY_1)
	await frame("hero")
	expect(menu.board._nameplate.text == "英雄" and menu.board._cards[3].tooltip_text.contains("42 mm"), "Hero name and caliber")
	click(menu.board._start)
	expect(controlled_robot == MatchRules.robots.get("blue_hero") and is_instance_valid(controlled_robot), "Launch as hero")
	expect(controlled_robot.cad_rig.leg and controlled_robot.shot_heat() == 100, "Hero changed class with chassis")
	expect(MatchRules.robots.red_leg_1.chassis == "tunnel" and MatchRules.robots.red_sentry.cad_rig.leg, "Chosen chassis")
	expect(MatchRules.robots.blue_tunnel_1.chassis == "standard", "Lineup chassis reached match")
	await get_tree().process_frame
	_return_to_lobby()
	menu.navigate(menu.LAN)
	await frame("lan")
	ip_edit.text = "bad address"
	_on_join_lan()
	expect(not NetworkManager.is_lan_active and status_lbl.text.contains("IP"), "Invalid IP")
	ip_edit.release_focus()
	ip_edit.text = "127.0.0.1"
	var err := NetworkManager.host_open_room("red", "leg_infantry", 19838)
	expect(err == OK, "Cannot open LAN room")
	menu.show_room(true)
	await frame("host")
	menu.board._edit.pressed.emit()
	await frame("rules")
	menu.back()
	menu.board._teams.blue.pressed.emit()
	menu.board._cards[3].pressed.emit()
	expect(NetworkManager.local_member().role == "hero", "Host hero")
	menu.back()
	expect(not NetworkManager.is_lan_active and menu.page == menu.LAN, "Disconnect")
	menu.back()
	menu.show_help()
	await frame("help")
	menu.back()
	expect(menu.page == menu.HOME, "Help must return home")
	print("Lobby tests ", "FAILED" if failed else "PASSED")
	get_tree().quit(1 if failed else 0)

func check_four() -> void:
	var four: Node = controlled_robot
	expect(four.armor_plates[0].get_meta("glyph") == "4", "Wrong armor on #4")
	for i in 60:
		await get_tree().physics_frame
		if four.is_on_floor():
			break
	var stand := InputEventKey.new()
	stand.keycode = KEY_R
	stand.pressed = true
	controls.handle_key(stand, four)
	for i in 35:
		await get_tree().physics_frame
	expect(four.stand_high and four.stand_lift > 0.95, "#4 failed to stand")
	var jump := InputEventKey.new()
	jump.keycode = KEY_SPACE
	jump.pressed = true
	Input.parse_input_event(jump)
	Input.flush_buffered_events()
	for i in 5:
		await get_tree().physics_frame
	jump.pressed = false
	Input.parse_input_event(jump)
	Input.flush_buffered_events()
	expect(four.is_on_floor() and four.stand_lift < 0.95 and not four.stand_high, "#4 failed to preload the legs")
	for i in roundi(0.35 * Engine.physics_ticks_per_second):
		await get_tree().physics_frame
		if not four.is_on_floor():
			break
	expect(not four.is_on_floor() and four.velocity.y > 0.0 and not four.stand_high, "#4 failed to jump")
	four.set_player_spin(true)
	expect(not four.spin_top_enabled, "#4 can spin while airborne")
	four.set_player_spin(false)
	_restart_current_match()
	await get_tree().physics_frame
	await get_tree().process_frame
	expect(controlled_robot == MatchRules.robots.red_tunnel_1 and controlled_robot.cad_rig.leg, "Restart lost #4 or its chassis")
