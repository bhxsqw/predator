extends "res://scripts/main.gd"
## godot --headless --path sim res://tests/operator_test.tscn
## Omit --headless and append -- --capture to inspect the rendered UI in user://.

var _failures := 0

func _capture_mouse_deferred() -> void:
	mouse_locked_in_match = false

func _check(ok: bool, message: String) -> void:
	if not ok:
		_failures += 1
		push_error(message)

func _key(code: Key, pressed := true, ctrl := false) -> void:
	var event := InputEventKey.new()
	event.pressed = pressed
	event.ctrl_pressed = ctrl
	event.keycode = code
	_input(event)

func _click(point: Vector2) -> void:
	var view: Control = hud_node.operator
	var rect: Rect2 = view.client_rect()
	var mouse := InputEventMouseButton.new()
	mouse.position = view.get_global_transform_with_canvas() * (rect.position + point * rect.size / view.CLIENT_SIZE)
	mouse.button_index = MOUSE_BUTTON_LEFT
	mouse.pressed = true
	_input(mouse)

func _button(button: MouseButton, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = button
	event.pressed = pressed
	Input.parse_input_event(event)
	Input.flush_buffered_events()
	_input(event)

func _test_trigger_modes() -> void:
	var r: Node = controlled_robot
	var before: int = r.ammo
	_check(not r.rune_mode, "Default should be vehicle targeting")
	_key(KEY_Q)
	_check(r.rune_mode, "Q did not select rune mode")
	_button(MOUSE_BUTTON_RIGHT, true)
	r.ext_aim_valid = true
	r.ext_aim_fire = true
	for i in 4:
		await get_tree().physics_frame
	var target: String = r._player_locked_target_id
	_check(r.ammo == before and (target.is_empty() or (target.begins_with("rune_blade:") and r._player_rune_aim_active)), "Rune mode accepted an external firing command or a vehicle target")
	_button(MOUSE_BUTTON_LEFT, true)
	for i in 36:
		await get_tree().physics_frame
	_check(r.ammo == before - 1, "Held LMB repeated a rune shot")
	_button(MOUSE_BUTTON_LEFT, false)
	_button(MOUSE_BUTTON_RIGHT, false)
	r.ext_aim_valid = false
	r.ext_aim_fire = false
	_button(MOUSE_BUTTON_LEFT, true)
	_button(MOUSE_BUTTON_LEFT, false)
	for i in 18:
		await get_tree().physics_frame
	_check(r.ammo == before - 2, "Lost a short rune click between ticks")
	_key(KEY_M)
	_key(KEY_E)
	_click(Vector2(960, 540))
	_key(KEY_M)
	await get_tree().physics_frame
	_check(r.rune_mode and r.ammo == before - 2, "Map input leaked into firing controls")
	_key(KEY_E)
	_check(not r.rune_mode, "E did not restore vehicle targeting")
	_button(MOUSE_BUTTON_LEFT, true)
	for i in 30:
		await get_tree().physics_frame
	_button(MOUSE_BUTTON_LEFT, false)
	_check(r.ammo <= before - 4, "Vehicle mode lost sustained fire")

func _hold_movement(pressed: bool) -> void:
	for code in [KEY_W, KEY_SPACE]:
		var key := InputEventKey.new()
		key.keycode = code
		key.pressed = pressed
		Input.parse_input_event(key)
	Input.flush_buffered_events()

func _frame(view: String) -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	if OS.get_cmdline_user_args().has("--capture") and DisplayServer.get_name() != "headless":
		await RenderingServer.frame_post_draw
		var path := "user://operator_%s.png" % view
		var result := get_viewport().get_texture().get_image().save_png(path)
		_check(result == OK, "Cannot save " + path)

func _check_view(observing: bool) -> void:
	_check(is_ob_mode == observing and hud_node.is_ob_mode == observing, "Camera and HUD modes diverged")
	_check(hud_node.visible and hud_node.operator.visible != observing, "Wrong operator overlay visibility")
	for panel in [hud_node.score, hud_node.status, hud_node.perf_ctrl, hud_node.tactic_ctrl]:
		_check(panel.visible == observing, "Unexpected visibility of " + str(panel.name))
	if observing:
		_check(get_viewport().get_camera_3d() == ob_camera, "Spectator camera is not active")
		for r in MatchRules.get_all_robots():
			_check(r.control_mode == "rl_ai", "Spectating took a seat away from AI")
	else:
		_check(controlled_robot == hud_node.controlled_robot, "Telemetry follows the wrong car")
		_check(controlled_robot.cam_fpv.current and controlled_robot.control_mode == "player", "Expected FPV control")
		_check(not (controlled_robot.cam_fpv.cull_mask & controlled_robot.hp_label_3d.layers), "FPV shows floating callsigns")
		_check(bool(ob_camera.cull_mask & controlled_robot.hp_label_3d.layers), "Spectator lost callsigns")

func _ready() -> void:
	AppSettings.persist_changes = false
	AppSettings.enable_rl_bridge = false
	AppSettings.enable_auto_aim = false
	AppSettings.default_fpv = true
	seed(17)
	super()
	# Hidden GPU runs supply synthetic input and drive focus changes explicitly.
	get_window().focus_exited.disconnect(_on_focus_lost)
	get_window().focus_entered.disconnect(_on_focus_gained)
	set_process_input(false)
	await _frame("lobby")
	_open_settings()
	await _frame("settings")
	_check(chk_leg_sounds.is_visible_in_tree() and chk_leg_sounds.button_pressed == AppSettings.leg_sounds, "Missing wheel-leg sound preference")
	chk_leg_sounds.button_pressed = not AppSettings.leg_sounds
	_close_settings()
	_open_settings()
	_check(chk_leg_sounds.button_pressed == AppSettings.leg_sounds, "Cancel retained a pending sound change")
	_close_settings()
	# Neutral camera feed for comparing the disconnected dashboard to the client.
	lobby_layer.hide()
	hud_node.begin_match(null, false)
	await _frame("standby")
	hud_node.hide()
	lobby_layer.show()
	_check(_selected_archetype() == "leg_infantry", "Missing default seat")
	menu.observer_tab.button_pressed = true
	_check(_selected_archetype() == "ob" and not menu.board._cards[0].selected, "Observer must not choose a vehicle")
	_on_start_singleplayer()
	await _frame("spectator")
	_check_view(true)
	_key(KEY_TAB)
	_check(controlled_robot == null, "Tab stole an AI car from a free camera")
	_key(KEY_H)
	_key(KEY_F3)
	_check_view(false)
	_check(not hud_node.help_panel.visible and not hud_node.minimap_ctrl.visible, "Player should not inherit the spectator map or help")
	_key(KEY_F12)
	_check(controls.help and not hud_node.minimap_ctrl.visible, "F12 must show client help in FPV")
	await _frame("help")
	_key(KEY_F12, false)
	_check(not controls.help, "F12 help stuck after release")
	_key(KEY_F3)
	_check_view(true)
	_check(not hud_node.help_panel.visible and hud_node.minimap_ctrl.visible, "Spectator lost its own help preference")
	_key(KEY_F3)
	_check_view(false)
	_check(not controls.help, "Help incorrectly survived a handover")
	for i in 75:
		if controlled_robot.is_on_floor():
			break
		await get_tree().physics_frame
	await _test_trigger_modes()
	controlled_robot.gimbal_yaw += PI
	await get_tree().physics_frame
	_check(controlled_robot.leg_reversed, "Fast aim turn did not select the rear")
	_key(KEY_X)
	_check(controlled_robot.leg_returning and not controlled_robot.leg_reversed, "X did not force front follow")
	for i in 50:
		await get_tree().physics_frame
	_check(not controlled_robot.leg_returning, "X did not finish returning")
	_key(KEY_SHIFT)
	_check(controlled_robot.spin_top_enabled, "Grounded leg infantry cannot spin")
	var yaw_start: float = controlled_robot._chassis_visual_physics_rotation.y
	_hold_movement(true)
	for i in 8:
		await get_tree().physics_frame
	_check(Input.is_key_pressed(KEY_W) and controlled_robot.spin_top_enabled and controlled_robot.is_on_floor(), "W or Space cancelled Shift")
	var spin_yaw: float = controlled_robot._chassis_visual_physics_rotation.y
	_check(absf(angle_difference(yaw_start, spin_yaw)) > 0.1, "Shift indicator was active but chassis did not rotate")
	_hold_movement(false)
	_key(KEY_SHIFT, false)
	_check(not controlled_robot.spin_top_enabled, "Leg chassis kept spinning on release")
	for i in 4:
		await get_tree().physics_frame
	_check(absf(angle_difference(spin_yaw, controlled_robot._chassis_visual_physics_rotation.y)) < 0.01, "Leg chassis rotated after Shift release")
	_key(KEY_SHIFT)
	_key(KEY_F3)
	_check(not controlled_robot.spin_top_enabled, "Entering observer left manual spin on")
	_key(KEY_SHIFT, false)
	_key(KEY_F3)
	_check(not controlled_robot.spin_top_enabled, "Returning from observer re-enabled manual spin")
	_return_to_lobby()
	await _frame("back")
	_check(lobby_layer.visible and menu.preview.current and not hud_node.visible, "Lobby did not recover")

	menu.operator_tab.button_pressed = true
	menu.navigate(menu.QUICK)
	var red_icon: Texture2D = menu.board._cards[1]._image
	menu.board._teams.blue.pressed.emit()
	menu.board._cards[1].pressed.emit()
	_check(menu.board._cards[1]._image != red_icon and _selected_archetype() == "tunnel_infantry", "Wrong blue seat or portrait")
	menu.navigate(menu.LAN)
	_check(ip_edit.is_visible_in_tree() and _selected_team() == "blue", "LAN lost team selection")
	menu.navigate(menu.QUICK)
	_on_start_singleplayer()
	await _frame("blue")
	_check_view(false)
	_check(controlled_robot == MatchRules.robots.blue_tunnel_1, "Blue infantry selection ignored")
	var x_key := InputEventKey.new()
	x_key.keycode = KEY_X
	x_key.pressed = true
	_check(not controls.handle_key(x_key, controlled_robot), "Wheeled infantry claimed the leg-only X command")
	_check(not hud_node.help_panel.visible, "New match kept old help state")
	_key(KEY_Q)
	_check(not controlled_robot.spin_top_enabled, "Legacy Q toggle is still active")
	# As in the red leg test above, start the drive check after landing.
	# The two render frames after spawning can precede the first physics tick.
	for i in 75:
		if controlled_robot.is_on_floor():
			break
		await get_tree().physics_frame
	_check(controlled_robot.is_on_floor(), "Blue infantry never landed")
	_key(KEY_SHIFT)
	_hold_movement(true)
	for i in 8:
		await get_tree().physics_frame
	_check(Vector2(controlled_robot.velocity.x, controlled_robot.velocity.z).length_squared() > 0.01, "Wheeled infantry cannot translate while spinning")
	_hold_movement(false)
	_check(controlled_robot.spin_top_enabled, "Shift should maintain spin while held")
	_check("Shift" in hud_node.operator._control, "Active spin missing from control readout")
	_key(KEY_SHIFT, false)
	_check(not controlled_robot.spin_top_enabled, "Shift release should stop spin immediately")
	_check(not "Shift" in hud_node.operator._control, "Shift release retained HUD spin")
	var held := InputEventKey.new()
	held.keycode = KEY_SHIFT
	held.pressed = true
	Input.parse_input_event(held)
	Input.flush_buffered_events()
	_input(held)
	_on_focus_lost()
	_check(not controlled_robot.spin_top_enabled, "Window focus loss left spin on")
	_check("Shift" in hud_node.operator._trigger and hud_node.operator._control.is_empty(), "Blocked input leaked into vehicle controls")
	_on_focus_gained()
	_check(not "Shift" in hud_node.operator._control, "Focus gain rearmed a held Shift key")
	held = held.duplicate()
	held.pressed = false
	Input.parse_input_event(held)
	Input.flush_buffered_events()
	_input(held)
	_key(KEY_SHIFT)
	_key(KEY_P)
	_check(settings_layer.visible and not controlled_robot.spin_top_enabled, "Opening settings left spin on")
	_key(KEY_P)
	_check(not settings_layer.visible, "P did not close settings")
	# Esc must exit fullscreen and release the mouse cursor cleanly.
	AppSettings.fullscreen = true
	mouse_locked_in_match = true
	_key(KEY_ESCAPE)
	_check(not AppSettings.fullscreen and not mouse_locked_in_match, "Esc did not exit fullscreen and release mouse")
	mouse_locked_in_match = true
	_key(KEY_ESCAPE)
	_check(not mouse_locked_in_match, "Esc did not release mouse when windowed")
	_key(KEY_TAB)
	_check(controls.scores and controlled_robot == MatchRules.robots.blue_tunnel_1, "Tab changed seats")
	await _frame("scores")
	_key(KEY_TAB, false)
	_check(not controls.scores, "Score table stuck")
	_key(KEY_QUOTELEFT)
	_check(controls.damage, "Missing module panel")
	await _frame("damage")
	_key(KEY_QUOTELEFT, false)
	_check(not controls.damage, "Module panel stuck")
	_key(KEY_SHIFT)
	_key(KEY_M)
	_check(not controlled_robot.spin_top_enabled and controlled_robot.player_input_blocked, "Map did not release the vehicle")
	_key(KEY_I)
	_click(Vector2(810, 529))
	_check(controls.marker_text == "I" and controls.panel == "map", "Map warning triggered a purchase")
	await _frame("map")
	_key(KEY_M)
	_check(not controlled_robot.player_input_blocked and not controlled_robot.spin_top_enabled, "Map did not return control cleanly")
	_key(KEY_I)
	_click(controls.step_rect(7).get_center())
	_check(controls.panel == "hero" and controls.quantity == 0, "Infantry should not be allowed to buy 42mm")
	_key(KEY_I)
	_key(KEY_B)
	_check(controlled_robot.ammo == 0, "Legacy instant ammo purchase still active")
	MatchRules.operator_action(controlled_robot, "buy_ammo", 1010)
	_check(controlled_robot.ammo == 0, "Host accepted an out-of-range quantity")
	_key(KEY_O)
	_click(controls.step_rect(5).get_center())
	_click(controls.step_rect(5).get_center())
	_check(controls.quantity == 40 and controlled_robot.ammo == 0, "Incorrect supply changes")
	await _frame("supply")
	_click(controls.CONFIRM.get_center())
	_check(controls.pending == "buy_ammo" and controlled_robot.ammo == 0, "Supply skipped confirmation")
	await _frame("confirm")
	_click(controls.NO.get_center())
	_check(controls.pending == "" and controlled_robot.ammo == 0, "Purchase cancel charged ammo")
	_click(controls.step_rect(2).get_center())
	_click(controls.step_rect(2).get_center())
	_click(controls.step_rect(7).get_center())
	_click(controls.CONFIRM.get_center())
	_click(controls.YES.get_center())
	_check(controlled_robot.ammo == 100 and hud_node.toast_timer > 0, "Failed to buy 100 rounds")
	_check(controlled_robot.try_fire(0.0) and controlled_robot.ammo == 99, "Player cannot shoot")
	controlled_robot.heat = controlled_robot.heat_limit * 0.6
	_check(hud_node.operator._heat_color(controlled_robot) == hud_node.operator.GOLD, "Heat warning missing")
	hud_node.operator.queue_redraw()
	await _frame("firing")
	_key(KEY_H)
	_check(controls.panel.is_empty(), "H allowed remote exchange in combat")
	controlled_robot.time_since_combat = 7.0
	controlled_robot.hp = controlled_robot.max_hp * 0.3
	_key(KEY_H)
	_check(controls.panel == "remote", "H remote exchange missing")
	await _frame("exchange")
	_key(KEY_2, true, true)
	_check(controls.pending == "remote_ammo", "Ctrl+2 remote ammo missing")
	await _frame("remoteconfirm")
	_key(KEY_N)
	_check(controls.pending == "" and controlled_robot.ammo_delivery_s == 0, "N did not cancel remote purchase")
	_key(KEY_1, true, true)
	_key(KEY_Y)
	_check(controlled_robot.remote_heal_cd > 0 and controls.panel.is_empty(), "Ctrl+1 did not schedule healing")
	_check(controlled_robot.hp == controlled_robot.max_hp * 0.3, "Remote heal arrived before 6 s")
	_key(KEY_H)
	_key(KEY_2, true, true)
	_key(KEY_Y)
	_check(controlled_robot.ammo_delivery_s > 0 and controlled_robot.ammo == 99, "Remote ammo delay skipped")
	controlled_robot.ammo_delivery_s = 0.005
	await get_tree().physics_frame
	await get_tree().physics_frame
	_check(controlled_robot.ammo == 199, "Remote ammo not delivered")
	_key(KEY_SHIFT)
	_key(KEY_F8)
	_check(not controlled_robot.spin_top_enabled and not MatchRules.robots.blue_tunnel_1.spin_top_enabled, "Seat handover carried spin over")
	_check(controlled_robot == MatchRules.robots.blue_sentry and hud_node.toast_timer == 0, "Handover kept the previous car's message")
	_check_view(false)
	controlled_robot.hp = 50
	controlled_robot.heat = controlled_robot.heat_limit * 0.85
	_check(hud_node.operator._heat_color(controlled_robot) == hud_node.operator.ALERT, "High heat warning missing")
	await _frame("sentry")
	_key(KEY_SHIFT)
	controlled_robot.apply_damage(9999)
	_check(not controlled_robot.spin_top_enabled, "Death left spin on")
	hud_node.operator.queue_redraw()
	await _frame("dead")
	_check(not controlled_robot.is_alive and controlled_robot.respawn_timer > 0, "Missing respawn countdown")
	_key(KEY_R)
	_check(not controlled_robot.is_alive, "R should no longer buy back")
	_key(KEY_F1)
	await _frame("buyback")
	_check(controlled_robot.is_alive and controlled_robot.buyback_gun_lock_timer > 0.0, "Buyback did not lock the gun")
	_key(KEY_V)
	_check(controlled_robot.cam_tpv.current and hud_node.operator.visible, "Chase camera lost player HUD")
	_key(KEY_F5)
	await _frame("rematch")
	_check_view(false)
	_check(controlled_robot == MatchRules.robots.blue_tunnel_1 and hud_node.toast_timer == 0, "Restart lost selection or kept a stale notice")
	controlled_robot.apply_damage(9999)
	_key(KEY_Y)
	_check(not controlled_robot.is_alive, "Free revive bypassed timer")
	controlled_robot.respawn_timer = 0.0
	_key(KEY_Y)
	_check(controlled_robot.is_alive and controlled_robot.weakened, "Y missed free revive")
	controlled_robot.weakened = false
	controlled_robot.ammo = 10
	MatchRules.elapsed_s = 10.0
	MatchRules._step_energy_mechanism()
	_check(not MatchRules.get_active_rune_target("blue").valid, "Idle rune exposed a lit plate")
	_key(KEY_F)
	controls.tick(controlled_robot, 0.5)
	_key(KEY_F, false)
	_check(not MatchRules.operator_rune_open("blue"), "F tap was accepted as a hold")
	_key(KEY_F)
	controls.tick(controlled_robot, 1.1)
	_check(MatchRules.operator_rune_open("blue"), "Long F did not open the rune")
	_return_to_lobby()
	await get_tree().process_frame
	print("Operator UI checks complete, failures=", _failures)
	get_tree().quit(0 if _failures == 0 else 1)
