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
	AppSettings.enable_rl_bridge = false
	AppSettings.enable_auto_aim = false
	AppSettings.default_fpv = true
	seed(17)
	super()
	set_process_input(false)
	await _frame("lobby")
	# Neutral camera feed for comparing the disconnected dashboard to the client.
	lobby_layer.hide()
	hud_node.begin_match(null, false)
	await _frame("standby")
	hud_node.hide()
	lobby_layer.show()
	_check(_selected_archetype() == "leg_infantry", "Missing default seat")
	menu.observer_tab.button_pressed = true
	_check(_selected_archetype() == "ob" and not team_opt.is_visible_in_tree(), "Observer must not choose a vehicle")
	_on_start_singleplayer()
	await _frame("spectator")
	_check_view(true)
	_key(KEY_TAB)
	_check(controlled_robot == null, "Tab stole an AI car from a free camera")
	_key(KEY_H)
	_key(KEY_F3)
	_check_view(false)
	_check(not hud_node.help_panel.visible and not hud_node.minimap_ctrl.visible, "Player should not inherit the spectator map or help")
	_key(KEY_H)
	_check(hud_node.help_panel.visible and not hud_node.minimap_ctrl.visible, "H should only open help in FPV")
	_key(KEY_F3)
	_check_view(true)
	_check(not hud_node.help_panel.visible and hud_node.minimap_ctrl.visible, "Spectator lost its own help preference")
	_key(KEY_F3)
	_check_view(false)
	_check(hud_node.help_panel.visible, "Operator lost help preference")
	for i in 75:
		if controlled_robot.is_on_floor():
			break
		await get_tree().physics_frame
	_key(KEY_SHIFT)
	_check(controlled_robot.spin_top_enabled, "Grounded leg infantry cannot spin")
	_key(KEY_SHIFT, false)
	_check(not controlled_robot.spin_top_enabled, "Leg chassis kept spinning on release")
	_return_to_lobby()
	await _frame("back")
	_check(lobby_layer.visible and menu.preview.current and not hud_node.visible, "Lobby did not recover")

	menu.operator_tab.button_pressed = true
	var red_icon: Texture2D = menu._seats[1].icon
	team_opt.select(1)
	team_opt.item_selected.emit(1)
	menu._seats[1].button_pressed = true
	_check(menu._seats[1].icon != red_icon and _selected_archetype() == "tunnel_infantry", "Wrong blue seat or portrait")
	menu.lan_tab.button_pressed = true
	_check(ip_edit.is_visible_in_tree() and _selected_team() == "blue", "LAN lost team selection")
	menu.lan_tab.button_group.get_buttons()[0].button_pressed = true
	_on_start_singleplayer()
	await _frame("blue")
	_check_view(false)
	_check(controlled_robot == MatchRules.robots.blue_tunnel_1, "Blue infantry selection ignored")
	_check(not hud_node.help_panel.visible, "New match kept old help state")
	_key(KEY_Q)
	_check(not controlled_robot.spin_top_enabled, "Legacy Q toggle is still active")
	_key(KEY_SHIFT)
	await get_tree().physics_frame
	_check(controlled_robot.spin_top_enabled, "Shift should maintain spin while held")
	_key(KEY_SHIFT, false)
	_check(not controlled_robot.spin_top_enabled, "Shift release should stop spin immediately")
	_key(KEY_SHIFT)
	_on_focus_lost()
	_check(not controlled_robot.spin_top_enabled, "Window focus loss left spin on")
	_sync_player_input()
	_key(KEY_SHIFT)
	_open_settings()
	_check(not controlled_robot.spin_top_enabled, "Opening settings left spin on")
	_close_settings()
	_key(KEY_B)
	_check(controlled_robot.ammo == 100 and hud_node.toast_timer > 0, "Failed to buy 100 rounds")
	_check(controlled_robot.try_fire(0.0) and controlled_robot.ammo == 99, "Player cannot shoot")
	controlled_robot.heat = controlled_robot.heat_limit * 0.6
	_check(hud_node.operator._heat_color(controlled_robot) == hud_node.operator.GOLD, "Heat warning missing")
	hud_node.operator.queue_redraw()
	await _frame("firing")
	_key(KEY_SHIFT)
	_key(KEY_TAB)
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
	await _frame("buyback")
	_check(controlled_robot.is_alive and controlled_robot.buyback_gun_lock_timer > 0.0, "Buyback did not lock the gun")
	_key(KEY_V)
	_check(controlled_robot.cam_tpv.current and hud_node.operator.visible, "Chase camera lost player HUD")
	_key(KEY_F5)
	await _frame("rematch")
	_check_view(false)
	_check(controlled_robot == MatchRules.robots.blue_tunnel_1 and hud_node.toast_timer == 0, "Restart lost selection or kept a stale notice")
	_return_to_lobby()
	await get_tree().process_frame
	print("Operator UI checks complete, failures=", _failures)
	get_tree().quit(0 if _failures == 0 else 1)
