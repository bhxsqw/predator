extends Node
## Live end-to-end Godot <-> Python RL v8.0 TCP integration & 3v3 AI movement test.
## Mirrors the exact real user single-player startup: AppSettings automatically spawns bridges/rl_sentry_bridge.py.

func _ready() -> void:
	call_deferred("_run")

func _fail(msg: String) -> void:
	printerr("RL_LIVE_TEST_FAILED: ", msg)
	AppSettings.stop_all_bridges()
	get_tree().quit(1)

func _has_valid_rl_tag(target_name: String) -> bool:
	return target_name.begins_with("RL9.2:") or target_name.begins_with("RL10") or target_name.begins_with("RL11")

func _run() -> void:
	var main_scene: Node = load("res://scenes/main.tscn").instantiate()
	get_tree().root.add_child(main_scene)
	await get_tree().process_frame
	await get_tree().process_frame

	AppSettings.enable_rl_bridge = true
	AppSettings.enable_auto_aim = false
	main_scene._on_start_singleplayer()

	var r_sen: Node = MatchRules.robots["red_sentry"]
	var b_sen: Node = MatchRules.robots["blue_sentry"]
	var r_tun: Node = MatchRules.robots["red_tunnel_1"]
	var b_leg: Node = MatchRules.robots["blue_leg_1"]
	var p0_rs: Vector3 = r_sen.global_position
	var p0_bs: Vector3 = b_sen.global_position
	var p0_rt: Vector3 = r_tun.global_position
	var p0_bl: Vector3 = b_leg.global_position

	# Wait up to 8s real wall-clock time for auto-spawned Python RL v8.0 bridge to boot, connect,
	# and deliver at least 4 live decisions (2 full ticks for both red_sentry & blue_sentry).
	var t_start := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t_start < 8000:
		await get_tree().create_timer(0.05).timeout
		if main_scene.rl_bridge.connected and main_scene.rl_bridge.decisions_received >= 4:
			break

	# Step 600 physics frames (2.4s @ 250 Hz) so NavMesh physically drives all AI teammates & enemies
	for _i in range(600):
		await get_tree().physics_frame

	var d_rs: float = r_sen.global_position.distance_to(p0_rs)
	var d_bs: float = b_sen.global_position.distance_to(p0_bs)
	var d_rt: float = r_tun.global_position.distance_to(p0_rt)
	var d_bl: float = b_leg.global_position.distance_to(p0_bl)
	print("RLBridge connected=%s decisions=%d boot_ms=%d" % [
		str(main_scene.rl_bridge.connected),
		main_scene.rl_bridge.decisions_received,
		Time.get_ticks_msec() - t_start,
	])
	print("red_sentry : target=%s stance=%s intent=%s moved=%.2fm" % [r_sen.rl_target_node_name, r_sen.stance, r_sen.rl_fire_intent, d_rs])
	print("blue_sentry: target=%s stance=%s intent=%s moved=%.2fm" % [b_sen.rl_target_node_name, b_sen.stance, b_sen.rl_fire_intent, d_bs])
	print("red_tunnel : target=%s moved=%.2fm" % [r_tun.rl_target_node_name, d_rt])
	print("blue_leg   : target=%s moved=%.2fm" % [b_leg.rl_target_node_name, d_bl])

	if not main_scene.rl_bridge.connected:
		_fail("RLBridge failed to connect to auto-spawned Python v8.0 server!")
		return
	if main_scene.rl_bridge.decisions_received < 4:
		_fail("RLBridge received too few decisions: %d" % main_scene.rl_bridge.decisions_received)
		return
	if not _has_valid_rl_tag(r_sen.rl_target_node_name):
		_fail("red_sentry did not receive real RL target (RL9.2 or RL10): " + r_sen.rl_target_node_name)
		return
	if not _has_valid_rl_tag(b_sen.rl_target_node_name):
		_fail("blue_sentry did not receive real RL target (RL9.2 or RL10): " + b_sen.rl_target_node_name)
		return
	if not _has_valid_rl_tag(r_tun.rl_target_node_name):
		_fail("red_tunnel_1 did not receive real Infantry RL target (RL9.2 or RL10): " + r_tun.rl_target_node_name)
		return
	if not _has_valid_rl_tag(b_leg.rl_target_node_name):
		_fail("blue_leg_1 did not receive real Infantry RL target (RL9.2 or RL10): " + b_leg.rl_target_node_name)
		return
	if d_rs <= 0.5 or d_bs <= 0.5:
		_fail("RL Sentries did not physically navigate (rs=%.2f bs=%.2f)" % [d_rs, d_bs])
		return
	if d_rt <= 0.5 or d_bl <= 0.5:
		_fail("Single-player teammate/enemy infantry did not physically move (rt=%.2f bl=%.2f)" % [d_rt, d_bl])
		return

	print("ALL LIVE GODOT <-> RL v8.0 & 3v3 AI MOVEMENT TESTS PASSED!")
	AppSettings.stop_all_bridges()
	get_tree().quit(0)
