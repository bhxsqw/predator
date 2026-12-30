extends "res://scripts/main.gd"
## Tests the actual player/AI assignment, armor, weapons and LAN seat keys.
var failures := 0

func _capture_mouse_deferred() -> void:
	pass

func check(ok: bool, msg: String) -> void:
	if not ok:
		failures += 1
		push_error(msg)

func _ready() -> void:
	AppSettings.enable_rl_bridge = false
	AppSettings.enable_auto_aim = false
	super()
	set_process_input(false)
	await get_tree().process_frame
	for seat in Roster.SEATS:
		var base := GameConfig.vehicle_spec(seat)
		for chassis in GameConfig.CHASSIS:
			var spec := GameConfig.vehicle_spec(seat, chassis)
			check(spec.robot_class == base.robot_class and spec.armor_glyph == base.armor_glyph, "Lost identity: %s %s" % [seat, chassis])
			check(spec.can_jump == (chassis == "leg") and spec.can_crawl_tunnel == (chassis == "tunnel"), "Traversal: %s %s" % [seat, chassis])
			check((spec.visual_model == "serial_leg_26") == spec.can_jump, "Mesh mismatch: %s %s" % [seat, chassis])
	custom_game = true
	local_room.config.red_3_chassis = "tunnel"
	local_room.config.blue_3_chassis = "standard"
	local_room.config.blue_4_chassis = "leg"
	local_room.config.blue_7_chassis = "leg"
	local_room.config.blue_1_chassis = "leg"
	local_room.config.red_1_chassis = "tunnel"
	local_room.assign("red", "hero", "ai")
	local_room.assign("blue", "hero", "player")
	local_room.assign("red", "tunnel_infantry", "off")
	check(local_room.mode("red", "leg_infantry") == "ai", "Previous player was not handed to AI")
	_on_start_singleplayer()
	await get_tree().physics_frame
	check(MatchRules.robots.size() == 7 and not MatchRules.robots.has("red_tunnel_1"), "Custom slots")
	check(controlled_robot == MatchRules.robots.blue_hero and controlled_robot.control_mode == "player", "Hero player")
	check(MatchRules.robots.red_leg_1.spec.can_crawl_tunnel and not MatchRules.robots.blue_leg_1.spec.can_crawl_tunnel, "3 chassis choice")
	check(MatchRules.robots.red_leg_1.armor_plates[0].get_meta("glyph") == "3", "Lost #3 armor")
	check(MatchRules.robots.blue_tunnel_1.cad_rig.leg and MatchRules.robots.blue_tunnel_1.armor_plates[0].get_meta("glyph") == "4", "Lost #4 legs or armor")
	var sentry: Node = MatchRules.robots.blue_sentry
	check(sentry.cad_rig.leg and sentry.armor_plates[0].get_meta("glyph") == "sentry", "Lost sentry legs or armor")
	sentry.stance_cd = 0.0
	sentry.try_switch_stance("attack")
	check(sentry.stance == "attack", "Leg sentry lost stance switching")
	check(controlled_robot.armor_plates[0].get_meta("glyph") == "1" and controlled_robot.max_hp == 400, "Hero stats")
	var hero: Node = controlled_robot
	check(hero.cad_rig.leg and MatchRules.robots.red_hero.spec.can_crawl_tunnel, "Hero chassis isolation")
	for i in 60:
		await get_tree().physics_frame
		if MatchRules.is_at_legal_ammo_exchange_zone(hero):
			break
	var cash: float = MatchRules.team_state.blue.gold
	check(MatchRules.supply_limit(hero) >= 10, "Hero cannot purchase at spawn")
	controls.select_panel("supply")
	controls.click(controls.step_rect(4).get_center(), hero)
	check(controls.quantity == 0, "Wrong ammunition")
	controls.select_panel("hero")
	controls.click(controls.step_rect(4).get_center(), hero)
	controls.click(controls.CONFIRM.get_center(), hero)
	controls.click(controls.YES.get_center(), hero)
	check(hero.ammo == 10 and MatchRules.team_state.blue.gold == cash - 100, "Hero purchase")
	check(MatchRules.team_state.blue.ammo_42mm_bought == 10, "42 mm ledger")
	check(hero.try_fire() and hero.ammo == 9 and hero.heat == 100, "Hero launcher")
	check(not hero.try_fire(), "Hero firing interval")
	_restart_current_match()
	check(controlled_robot.robot_id == "blue_hero" and MatchRules.robots.size() == 7, "F5 forgot roster")
	check(controlled_robot.cad_rig.leg and MatchRules.robots.blue_tunnel_1.cad_rig.leg, "F5 forgot chassis")
	_return_to_lobby()
	_on_start_singleplayer()
	check(MatchRules.robots.size() == 6 and controlled_robot.archetype == "leg_infantry", "Custom settings leaked into quick play")
	_return_to_lobby()
	check(NetworkManager.host_open_room("red", "leg_infantry", 19839) == OK, "LAN bind")
	NetworkManager.request_select_seat("blue", "hero")
	check(NetworkManager.local_member().role == "leg_infantry", "Took disabled hero")
	NetworkManager.request_update_room_config({"blue_hero": true, "red_3_chassis": "standard", "blue_3_chassis": "invalid", "red_4_chassis": "leg"})
	NetworkManager.request_select_seat("blue", "hero")
	NetworkManager.request_update_room_config({"blue_hero": false})
	check(NetworkManager.room_config.blue_hero, "Revoked occupied seat")
	_on_start_room_match()
	check(MatchRules.robots.size() == 7 and controlled_robot.robot_id == "blue_hero", "LAN hero assignment")
	check(MatchRules.robots.red_leg_1.chassis == "standard" and MatchRules.robots.blue_leg_1.chassis == "leg", "LAN chassis policy")
	check(MatchRules.robots.red_tunnel_1.cad_rig.leg and not MatchRules.robots.blue_tunnel_1.cad_rig.leg, "LAN independent #4 chassis")
	_on_return_to_room()
	_on_leave_lan_room()
	print("Roster tests complete, failures=", failures)
	get_tree().quit(0 if failures == 0 else 1)
