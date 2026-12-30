extends "res://scripts/main.gd"
## Automated test for LAN Waiting Room, Red/Blue seat selection, Referee 3rd-person spectator,
## and Referee Dart / Radar / Rune / Base Armor controls.
## Run: Godot --headless --path sim res://tests/room_referee_test.tscn
## Add -- --capture without --headless to save screenshots of Room UI and Referee HUD.

var _failures := 0

func _check(ok: bool, msg: String) -> void:
	if not ok:
		_failures += 1
		push_error("[FAIL] " + msg)

func _frame(tag: String) -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	if OS.get_cmdline_user_args().has("--capture") and DisplayServer.get_name() != "headless":
		await RenderingServer.frame_post_draw
		var path := "user://room_ref_%s.png" % tag
		var err := get_viewport().get_texture().get_image().save_png(path)
		_check(err == OK, "Cannot save screenshot " + path)

func _ready() -> void:
	AppSettings.enable_rl_bridge = false
	AppSettings.enable_auto_aim = false
	AppSettings.auto_darts = false
	seed(42)
	super()
	await get_tree().process_frame
	await get_tree().process_frame

	# 1. Open LAN Room — match MUST NOT start immediately!
	var err := NetworkManager.host_open_room("red", "leg_infantry", 19829)
	_check(err == OK, "Failed to open LAN room on port 19829")
	menu.show_room(true)
	await get_tree().process_frame
	_check(NetworkManager.room_active and not MatchRules.match_running, "Opening room should wait before starting match")
	_check(menu._room_shell.visible and not menu._console_shell.visible, "Room waiting panel should be visible")

	# 2. Simulate a 2nd player joining and test seat selection & uniqueness
	NetworkManager.room_members[2] = {"name": "玩家 #2", "team": "blue", "role": "leg_infantry"}
	NetworkManager._broadcast_room_state()
	NetworkManager._apply_seat_selection(2, "red", "leg_infantry")
	_check(NetworkManager.room_members[2]["team"] == "blue", "Player 2 must not steal Host's occupied Red 3 seat")
	NetworkManager.request_select_seat("blue", "tunnel_sentry")
	_check(NetworkManager.room_members[1]["team"] == "blue" and NetworkManager.room_members[1]["role"] == "tunnel_sentry", "Host should switch freely to Blue 7")
	NetworkManager.request_select_seat("referee", "referee")
	_check(NetworkManager.room_members[1]["role"] == "referee", "Host should select Referee role")
	NetworkManager.request_update_room_config({"dart_mode": "referee", "radar_mode": "referee", "fill_ai": true})
	await _frame("room")

	# 3. Host starts match from Room -> enters Referee 3rd-person spectator mode
	_on_start_room_match()
	await get_tree().physics_frame
	await get_tree().physics_frame
	_check(MatchRules.match_running, "Match should be running after host clicks Start")
	_check(is_ob_mode and is_referee_mode, "Referee should enter spectator + referee mode")
	_check(hud_node.referee_panel.visible and not hud_node.help_panel.visible, "Referee console panel must be visible")
	_check(MatchRules.dart_control_mode == "referee" and MatchRules.radar_control_mode == "referee", "Room dart/radar modes should apply")
	_check(MatchRules.robots.size() == 6, "3v3 robots should spawn with AI fill enabled")
	await _frame("referee_hud")

	# 4. Test Referee 3rd-person follow camera & free aerial camera switching
	_set_referee_camera_target("red_leg_1")
	await get_tree().process_frame
	_check(MatchRules.robots["red_leg_1"].cam_tpv.current and not ob_camera.current, "Referee follow should switch to robot 3rd-person cam_tpv")
	_set_referee_camera_target("")
	await get_tree().process_frame
	_check(ob_camera.current, "Referee free view should restore aerial ob_camera")

	# 5. Test Referee Dart controls: MISS vs HIT vs REFILL
	var blue_post0: float = float(MatchRules.team_state["blue"]["outpost_hp"])
	NetworkManager.send_referee_command("dart_fire", {"team": "red", "hit": false, "target": "outpost"})
	_check(int(MatchRules.team_state["red"]["dart_ammo_rem"]) == 3, "Missed dart must still consume 1 dart")
	_check(float(MatchRules.team_state["blue"]["outpost_hp"]) == blue_post0, "Missed dart must deal 0 damage")
	_check(float(MatchRules.team_state["blue"]["dart_blind_s"]) == 0.0, "Missed dart must not blind enemy")

	NetworkManager.send_referee_command("dart_fire", {"team": "red", "hit": true, "target": "outpost"})
	_check(int(MatchRules.team_state["red"]["dart_ammo_rem"]) == 2, "Hit dart must consume 1 dart")
	_check(float(MatchRules.team_state["blue"]["outpost_hp"]) <= 0.0, "Confirmed dart hit on outpost must destroy outpost")
	_check(float(MatchRules.team_state["blue"]["outpost_buff_disabled_s"]) > 25.0, "Confirmed dart hit must disable outpost buff for 30s")

	NetworkManager.send_referee_command("dart_refill", {"team": "red", "count": 4})
	_check(int(MatchRules.team_state["red"]["dart_ammo_rem"]) == 4, "Referee refill must restore dart count to 4")

	# 6. Test Referee Radar Double Vulnerability controls (start & stop)
	_check(not MatchRules.is_team_double_vulnerable("blue"), "Blue should not start double-vulnerable")
	NetworkManager.send_referee_command("radar_start", {"team": "red", "duration": 30.0})
	_check(MatchRules.is_team_double_vulnerable("blue"), "Red radar start must make Blue double-vulnerable")
	_check(float(MatchRules.team_state["red"]["radar_dbl_active_s"]) >= 29.0, "Radar double vulnerability should last 30s")
	NetworkManager.send_referee_command("radar_stop", {"team": "red"})
	_check(not MatchRules.is_team_double_vulnerable("blue"), "Radar stop must end double vulnerability immediately")

	# 7. Test Referee Energy Mechanism & Base Armor quick controls
	NetworkManager.send_referee_command("rune_open", {"team": "red", "large": false})
	_check(MatchRules.operator_rune_open("red"), "Referee rune open must activate Red small rune")
	var armor0 := bool(MatchRules.team_state["blue"]["base_armor_open"])
	NetworkManager.send_referee_command("base_armor", {"team": "blue"})
	_check(bool(MatchRules.team_state["blue"]["base_armor_open"]) != armor0, "Referee base armor toggle must flip state")

	# 8. Test returning from match back to LAN Room without disconnecting
	_on_return_to_room()
	await get_tree().process_frame
	_check(lobby_layer.visible and menu._room_shell.visible and not MatchRules.match_running, "Return to room must restore waiting room cleanly")
	_on_leave_lan_room()
	_check(not NetworkManager.is_lan_active and not menu._room_shell.visible, "Leave room must disconnect and return to main lobby")

	print("Room & Referee tests complete, failures=%d" % _failures)
	get_tree().quit(0 if _failures == 0 else 1)
