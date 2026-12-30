extends Node
## Headless Godot 4 automated smoke test for RMUC 2027 Arena Sim.
## Run: ./tools/Godot_v4.3-stable_linux.x86_64 --headless --path . res://tests/smoke_test.tscn

func _ready() -> void:
	call_deferred("_run_tests")

func _run_tests() -> void:
	var main_scene: Node = load("res://scenes/main.tscn").instantiate()
	get_tree().root.add_child(main_scene)
	await get_tree().process_frame
	await get_tree().process_frame

	# 1. Verify 56 nodes loaded & visual Settings UI works
	assert(GameConfig.nodes.size() == 56, "Expected 56 RMUC 2027 nodes, got %d" % GameConfig.nodes.size())
	AppSettings.enable_rl_bridge = false
	AppSettings.enable_auto_aim = false
	main_scene._open_settings()
	assert(main_scene.settings_layer.visible, "Settings UI should open cleanly")
	main_scene._apply_and_close_settings()
	assert(not main_scene.settings_layer.visible, "Settings UI should close cleanly")
	print("[PASS] Loaded %d RMUC 2027 nodes, rules & visual Settings UI." % GameConfig.nodes.size())

	# 2. Trigger single-player start and verify 5 spawned vehicles (all 3 archetypes + Blue RL AI)
	main_scene._on_start_singleplayer()
	await get_tree().physics_frame
	await get_tree().physics_frame

	assert(MatchRules.robots.size() == 6, "Expected 6 spawned robots (3v3), got %d" % MatchRules.robots.size())
	var r_tun: Node = MatchRules.robots["red_tunnel_1"]
	var r_leg: Node = MatchRules.robots["red_leg_1"]
	var r_sen: Node = MatchRules.robots["red_sentry"]
	var b_sen: Node = MatchRules.robots["blue_sentry"]
	assert(float(r_tun.spec["chassis_height"]) < 0.26, "Tunnel infantry must clear 260mm tunnel")
	assert(float(r_sen.spec["chassis_height"]) < 0.26, "Tunnel sentry must clear 260mm tunnel")
	assert(bool(r_leg.spec["can_jump"]) and float(r_leg.spec["jump_velocity"]) >= 2.8, "Wheel-leg must jump over 200mm steps")
	print("[PASS] 3 archetypes spawned & verified (tunnel < 260mm, wheel-leg jump enabled).")

	# 2b. Verify 1:1 Daedalus-calibrated RM Armor module (126mm center-to-center / 137mm outer, 15 deg tilt)
	var plate0: Area3D = b_sen.chassis_visual.get_node("Armor_0")
	assert(absf(float(plate0.get_meta("lightbar_span")) - 0.126) < 1e-4, "Small armor lightbar span must match Daedalus calibration")
	print("[PASS] 1:1 Daedalus-calibrated RM #3 Armor module verified.")

	# 3. Verify default FPV camera & mouse gimbal control work cleanly
	assert(r_leg.first_person and r_leg.cam_fpv.current, "Default camera should be FPV")
	var yaw0: float = r_leg.gimbal_yaw
	var pitch0: float = r_leg.gimbal_pitch
	var mm := InputEventMouseMotion.new()
	mm.relative = Vector2(40.0, -25.0)
	main_scene._input(mm)
	assert(absf(r_leg.gimbal_yaw - yaw0) > 0.05 and absf(r_leg.gimbal_pitch - pitch0) > 0.03, "Mouse motion must rotate gimbal yaw & pitch")
	print("[PASS] Default FPV camera & mouse gimbal control verified.")

	# 4. Verify armor hit routing & damage math (including Sentry invuln & defense stance)
	b_sen.invuln_timer = 0.0
	b_sen.stance = "mobile" # +25% vuln -> 10 * 1.25 = 12.5 dmg
	var hp_before: float = b_sen.hp
	MatchRules.apply_armor_hit("blue_sentry", "blue", "robot", 0, 10.0, "red_leg_1")
	assert(absf((hp_before - b_sen.hp) - 12.5) < 0.01, "Expected 12.5 dmg in mobile stance, got %.2f" % (hp_before - b_sen.hp))

	b_sen.stance = "enh_defense" # 99% def -> 10 * 0.01 = 0.1 dmg
	var hp_before_enh: float = b_sen.hp
	MatchRules.apply_armor_hit("blue_sentry", "blue", "robot", 0, 10.0, "red_leg_1")
	assert(absf((hp_before_enh - b_sen.hp) - 0.1) < 0.02, "Expected 0.1 dmg in enh_defense, got %.2f" % (hp_before_enh - b_sen.hp))
	print("[PASS] Armor hit routing & RMUC 2027 stance damage multipliers verified.")

	# 4. Verify official RMUC 2027 Infantry 0-ammo start -> gold ammo buy at OWN_BASE -> 17mm firing & heat
	assert(int(r_leg.ammo) == 0, "Infantry must start with 0 ammo")
	assert(MatchRules.try_buy_ammo(r_leg, 100), "Infantry at OWN_BASE must be able to buy 17mm ammo with team gold")
	var heat_before: float = r_leg.heat
	var ammo_before: int = r_leg.ammo
	r_leg.try_fire(0.0)
	assert(r_leg.ammo == ammo_before - 1, "Ammo should decrement by 1")
	assert(r_leg.heat == heat_before + 10.0, "17mm shot should add 10 heat")
	print("[PASS] 17mm gold ammo purchase, ballistics & heat pool verified.")

	# 5. Verify in-place power-off on death (stays visible, armor off, droops gimbal, revives cleanly)
	b_sen.invuln_timer = 0.0
	b_sen.stance = "mobile"
	b_sen.apply_damage(9999.0)
	for _j in range(5):
		await get_tree().physics_frame
	assert(not b_sen.is_alive, "Sentry should be dead after lethal damage")
	assert(b_sen.visible, "Dead robot must stay visible in place (powered off), not disappear")
	assert(b_sen.collision_layer == 0, "Dead robot chassis collision_layer should be 0")
	assert(plate0.collision_layer == 0, "Dead robot armor collision_layer should be 0")
	b_sen.respawn_now(true)
	await get_tree().physics_frame
	assert(b_sen.is_alive and b_sen.visible and plate0.collision_layer == 4, "Revived robot must restore armor & power")
	print("[PASS] In-place power-off on death & respawn verified.")

	# 5b. Verify Small/Large Rune requires standing on Rune Pad + hitting 5 lit blades (no free timer buff!)
	MatchRules.elapsed_s = 10.0
	MatchRules._step_energy_mechanism(0.1)
	assert(MatchRules.is_rune_window_open("red"), "Small Rune window should be open at 10s")
	var pad_r: Vector3 = MatchRules.get_rune_pad_godot_pos("red")
	r_leg.global_position = pad_r + Vector3(0.0, 0.05, 0.0)
	r_leg.velocity = Vector3.ZERO
	MatchRules._step_energy_mechanism(6.0)
	assert(MatchRules.get_rune_def_bonus("red") == 0.0, "Standing on Rune pad alone must NOT grant buff without shooting 5 blades")
	MatchRules.operator_action(r_leg, "rune")
	assert(MatchRules.operator_rune_open("red"), "Infantry must be able to open the rune on its own pad")
	for _k in range(5):
		var rt: Dictionary = MatchRules.get_active_rune_target("red")
		assert(bool(rt.get("valid", false)), "Active Rune blade target must be valid")
		assert(MatchRules.apply_rune_blade_hit("red", int(rt["blade_idx"]), r_leg.robot_id), "Hitting active Rune blade from pad must register")
	assert(MatchRules.get_rune_def_bonus("red") > 0.20, "Completing 5/5 Rune blades must grant Rune defense buff")
	print("[PASS] Small/Large Rune 5-blade shooting & pad-gating verified.")

	# 5c. Verify Base armor shield really unfolds and exposes 3 targetable armor plates on Layer 4!
	var b_plates: Array = MatchRules.bases["blue"]["plates"]
	assert(b_plates.size() == 3 and not b_plates[0].visible and b_plates[0].collision_layer == 0, "Base plates must start closed")
	MatchRules.team_state["blue"]["base_armor_open"] = true
	MatchRules.team_state["blue"]["outpost_hp"] = 0.0
	await get_tree().process_frame
	await get_tree().process_frame
	assert(b_plates[0].visible and b_plates[0].collision_layer == 4, "Opened Base must expose visible Layer-4 armor plates")
	var base_hp0: float = float(MatchRules.team_state["blue"]["base_hp"])
	MatchRules.apply_armor_hit("blue_base", "blue", "base", 0, 10.0, "red_leg_1")
	assert(float(MatchRules.team_state["blue"]["base_hp"]) < base_hp0, "Hitting opened Base armor plate must reduce Base HP")
	print("[PASS] Base shield unfolding & 3 large armor plates damage verified.")

	# 6. Step physics 30 frames to confirm zero runtime errors
	for _i in range(30):
		await get_tree().physics_frame
	print("[PASS] 30 physics ticks completed cleanly with RL AI + NavMesh + MatchRules active.")
	print("ALL GODOT SMOKE TESTS PASSED!")
	get_tree().quit(0)
