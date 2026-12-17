extends Node
## 75-second live 6-AI spectator trace to diagnose multi-car simultaneous "原地罚站" (group idling/freezing).

func _ready() -> void:
	call_deferred("_run")

func _run() -> void:
	var main_scene: Node = load("res://scenes/main.tscn").instantiate()
	get_tree().root.add_child(main_scene)
	await get_tree().process_frame
	await get_tree().process_frame

	AppSettings.enable_rl_bridge = true
	AppSettings.enable_auto_aim = false
	main_scene._on_start_singleplayer()
	for r in MatchRules.get_all_robots():
		if is_instance_valid(r):
			r.control_mode = "rl_ai"

	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 8000:
		await get_tree().create_timer(0.05).timeout
		if main_scene.rl_bridge.connected and main_scene.rl_bridge.decisions_received >= 6:
			break

	var prev_pos: Dictionary = {}
	var idle_streak: Dictionary = {}
	for r in MatchRules.get_all_robots():
		prev_pos[r.robot_id] = r.global_position
		idle_streak[r.robot_id] = 0.0

	# 75 seconds sampled every 1.0s (250 physics frames)
	for sec in range(1, 76):
		for _f in range(250):
			await get_tree().physics_frame
		var frozen_now: Array = []
		var lines: Array = []
		for r in MatchRules.get_all_robots():
			if not is_instance_valid(r):
				continue
			var moved := Vector2(r.global_position.x - prev_pos[r.robot_id].x, r.global_position.z - prev_pos[r.robot_id].z).length()
			prev_pos[r.robot_id] = r.global_position
			var rm := GameConfig.godot_to_rm(r.global_position)
			var tgt_pos: Vector3 = r.rl_spatial_target_pos if r.rl_has_spatial_target else GameConfig.get_node_godot_pos_by_idx(r.rl_target_node_idx)
			var rm_t := GameConfig.godot_to_rm(tgt_pos)
			var xz_d := Vector2(tgt_pos.x - r.global_position.x, tgt_pos.z - r.global_position.z).length()
			if r.is_alive and moved < 0.20:
				idle_streak[r.robot_id] = float(idle_streak[r.robot_id]) + 1.0
				if float(idle_streak[r.robot_id]) >= 3.0:
					frozen_now.append(r.robot_id)
			else:
				idle_streak[r.robot_id] = 0.0
			var comb := "C" if (r.time_since_combat < 2.2 or not r._ai_visible_enemies.is_empty()) else "-"
			var st_s := "DEAD(%.0f)" % r.respawn_timer if not r.is_alive else ("WK" if r.weakened else "OK")
			lines.append("  %-13s %-8s pos=(%4.1f,%4.1f,%4.2f) tgt=%-24s(%4.1f,%4.1f) d=%4.1f mv=%4.2f hp=%3.0f/%3.0f am=%3d %s idle=%.0fs navF=%s" % [
				r.robot_id, st_s, rm.x, rm.y, rm.z, r.rl_target_node_name, rm_t.x, rm_t.y, xz_d, moved, r.hp, r.max_hp, r.ammo, comb, float(idle_streak[r.robot_id]), str(r.nav_agent.is_navigation_finished())
			])
		if sec % 10 == 0 or frozen_now.size() >= 2:
			print("--- t=%2ds | conn=%s dec=%d | frozen>=3s: %s ---" % [sec, str(main_scene.rl_bridge.connected), main_scene.rl_bridge.decisions_received, str(frozen_now)])
			for ln in lines:
				print(ln)

	AppSettings.stop_all_bridges()
	get_tree().quit(0)
