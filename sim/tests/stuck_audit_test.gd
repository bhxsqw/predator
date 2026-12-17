extends Node
## Detailed Stuck, NavMesh-Reachability, & Decision-Cadence Audit Test.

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

	# Wait 10 physics frames so NavigationServer3D map is fully synced
	for _i in range(10):
		await get_tree().physics_frame

	# 1. Scan all 28x15 = 420 1m grid centers against Godot's baked NavMesh (layers=1 tunnel, layers=3 leg)
	var nav_map: RID = main_scene.get_world_3d().navigation_map
	var r_start_tun: Vector3 = NavigationServer3D.map_get_closest_point(nav_map, GameConfig.get_node_godot_pos("R_SUPPLY"))
	var r_start_leg: Vector3 = NavigationServer3D.map_get_closest_point(nav_map, GameConfig.get_node_godot_pos("R_BASE") + Vector3(1.6, 0.0, -1.1))
	var unreach_tun := 0
	var unreach_leg := 0
	var sample_bad_tun: Array = []
	var sample_bad_leg: Array = []
	for gx in range(28):
		for gy in range(15):
			var rm_x := gx + 0.5
			var rm_y := gy + 0.5
			var g_pt := GameConfig.rm_to_godot(rm_x, rm_y, 0.0)
			var snap_pt := NavigationServer3D.map_get_closest_point(nav_map, g_pt)
			var snap_xz := Vector2(snap_pt.x - g_pt.x, snap_pt.z - g_pt.z).length()
			if snap_xz > 0.65:
				continue # Likely inside solid obstacle/wall
			var p_tun := NavigationServer3D.map_get_path(nav_map, r_start_tun, snap_pt, true, 1)
			if p_tun.is_empty() or Vector2(p_tun[p_tun.size() - 1].x - snap_pt.x, p_tun[p_tun.size() - 1].z - snap_pt.z).length() > 1.0:
				unreach_tun += 1
				if sample_bad_tun.size() < 8:
					sample_bad_tun.append("(%.1f,%.1f,z=%.2f)" % [rm_x, rm_y, snap_pt.y])
			var p_leg := NavigationServer3D.map_get_path(nav_map, r_start_leg, snap_pt, true, 3)
			if p_leg.is_empty() or Vector2(p_leg[p_leg.size() - 1].x - snap_pt.x, p_leg[p_leg.size() - 1].z - snap_pt.z).length() > 1.0:
				unreach_leg += 1
				if sample_bad_leg.size() < 8:
					sample_bad_leg.append("(%.1f,%.1f,z=%.2f)" % [rm_x, rm_y, snap_pt.y])
	print("NAVMESH SCAN: unreach_tun=%d %s | unreach_leg=%d %s" % [unreach_tun, str(sample_bad_tun), unreach_leg, str(sample_bad_leg)])

	# Wait for bridge connection
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 8000:
		await get_tree().create_timer(0.05).timeout
		if main_scene.rl_bridge.connected and main_scene.rl_bridge.decisions_received >= 6:
			break

	if not main_scene.rl_bridge.connected:
		printerr("AUDIT_FAIL: RLBridge failed to connect")
		AppSettings.stop_all_bridges()
		get_tree().quit(1)
		return

	var dec0: int = main_scene.rl_bridge.decisions_received
	var el0: float = MatchRules.elapsed_s

	var prev_pos: Dictionary = {}
	var stuck_s: Dictionary = {}
	var max_stuck_s: Dictionary = {}
	var idle_s: Dictionary = {}
	var max_idle_s: Dictionary = {}
	var mid_step_s: Dictionary = {}
	var max_mid_step_s: Dictionary = {}
	var nav_premature_finishes: Dictionary = {}
	var events: Array = []
	var iw_fresh_ticks := {"red": 0, "blue": 0}
	var radar_contact_ticks := {"red": 0, "blue": 0}
	var sample_ticks := 0

	for r in MatchRules.get_all_robots():
		prev_pos[r.robot_id] = r.global_position
		stuck_s[r.robot_id] = 0.0
		max_stuck_s[r.robot_id] = 0.0
		idle_s[r.robot_id] = 0.0
		max_idle_s[r.robot_id] = 0.0
		mid_step_s[r.robot_id] = 0.0
		max_mid_step_s[r.robot_id] = 0.0
		nav_premature_finishes[r.robot_id] = 0

	# Direct stress probe: pause RL target overwrite for 1s, drop red_leg_1 onto the Red 1st-tier intermediate step
	# (9.6, 7.5, z=0.20) and verify it clears off the 1st-tier step cleanly BOTH UP and DOWN within <=2.0s!
	var probe_leg: Node = MatchRules.robots.get("red_leg_1", null)
	if is_instance_valid(probe_leg):
		main_scene.rl_bridge.set_physics_process(false)
		probe_leg.global_position = GameConfig.rm_to_godot(9.60, 7.50, 0.22)
		probe_leg.velocity = Vector3.ZERO
		probe_leg.jump_cd = 0.0
		probe_leg.rl_has_spatial_target = true
		probe_leg.rl_spatial_target_pos = GameConfig.rm_to_godot(11.40, 7.50, 0.35)
		var cleared_up := false
		for step_k in range(20):
			for _f in range(25): # 0.10s
				await get_tree().physics_frame
			var prm := GameConfig.godot_to_rm(probe_leg.global_position)
			if not probe_leg._is_on_intermediate_step(prm) and prm.x >= 10.22 and prm.z >= 0.30:
				print("[STEP_PROBE_UP] PASS cleared onto Highland in %.2fs at (%.2f,%.2f,z=%.2f)" % [(step_k + 1) * 0.10, prm.x, prm.y, prm.z])
				cleared_up = true
				break
		if not cleared_up:
			var prm_f := GameConfig.godot_to_rm(probe_leg.global_position)
			printerr("[STEP_PROBE_UP] FAIL still at (%.2f,%.2f,z=%.2f)" % [prm_f.x, prm_f.y, prm_f.z])
			AppSettings.stop_all_bridges()
			get_tree().quit(1)
			return
		# Now probe exiting downward from 1st-tier step to ground target
		probe_leg.global_position = GameConfig.rm_to_godot(9.60, 7.50, 0.22)
		probe_leg.velocity = Vector3.ZERO
		probe_leg.jump_cd = 0.0
		probe_leg.rl_has_spatial_target = true
		probe_leg.rl_spatial_target_pos = GameConfig.rm_to_godot(7.50, 7.50, 0.00)
		var cleared_dn := false
		for step_k in range(20):
			for _f in range(25):
				await get_tree().physics_frame
			var prm2 := GameConfig.godot_to_rm(probe_leg.global_position)
			if not probe_leg._is_on_intermediate_step(prm2) and prm2.x <= 9.10 and prm2.z <= 0.08:
				print("[STEP_PROBE_DN] PASS cleared onto Ground in %.2fs at (%.2f,%.2f,z=%.2f)" % [(step_k + 1) * 0.10, prm2.x, prm2.y, prm2.z])
				cleared_dn = true
				break
		if not cleared_dn:
			var prm2_f := GameConfig.godot_to_rm(probe_leg.global_position)
			printerr("[STEP_PROBE_DN] FAIL still at (%.2f,%.2f,z=%.2f)" % [prm2_f.x, prm2_f.y, prm2_f.z])
			AppSettings.stop_all_bridges()
			get_tree().quit(1)
			return
		main_scene.rl_bridge.set_physics_process(true)
		dec0 = main_scene.rl_bridge.decisions_received
		el0 = MatchRules.elapsed_s
		prev_pos[probe_leg.robot_id] = probe_leg.global_position

	# Anti-ramming standoff probe: place red_sentry & blue_sentry 0.85m apart on Central Highland
	# and verify red_sentry backs out to clean >=1.45m shooting standoff instead of rubbing chassis-to-chassis!
	var r_sen: Node = MatchRules.robots.get("red_sentry", null)
	var b_sen: Node = MatchRules.robots.get("blue_sentry", null)
	if is_instance_valid(r_sen) and is_instance_valid(b_sen):
		main_scene.rl_bridge.set_physics_process(false)
		r_sen.global_position = GameConfig.rm_to_godot(14.0, 9.8, 0.36)
		b_sen.global_position = GameConfig.rm_to_godot(14.85, 9.8, 0.36)
		r_sen.velocity = Vector3.ZERO
		b_sen.velocity = Vector3.ZERO
		r_sen.rl_has_spatial_target = true
		r_sen.rl_spatial_target_pos = r_sen.global_position # Already "arrived" right next to enemy!
		b_sen.rl_has_spatial_target = true
		b_sen.rl_spatial_target_pos = b_sen.global_position
		var separated := false
		var final_sep := 0.0
		for step_k in range(20):
			for _f in range(25): # 0.10s
				await get_tree().physics_frame
			final_sep = Vector2(r_sen.global_position.x - b_sen.global_position.x, r_sen.global_position.z - b_sen.global_position.z).length()
			if final_sep >= 1.50:
				print("[ANTI_RAM_PROBE] PASS separated 0.85m -> %.2fm in %.2fs (no overlap/foul)" % [final_sep, (step_k + 1) * 0.10])
				separated = true
				break
		if not separated:
			printerr("[ANTI_RAM_PROBE] FAIL still crowded at %.2fm" % final_sep)
			AppSettings.stop_all_bridges()
			get_tree().quit(1)
			return
		main_scene.rl_bridge.set_physics_process(true)
		dec0 = main_scene.rl_bridge.decisions_received
		el0 = MatchRules.elapsed_s
		prev_pos[r_sen.robot_id] = r_sen.global_position
		prev_pos[b_sen.robot_id] = b_sen.global_position

	var sample_dt := 0.5
	var n_samples := 60 # 30s live match audit
	for _s_idx in range(n_samples):
		for _f in range(125):
			await get_tree().physics_frame
		sample_ticks += 1
		for tk in ["red", "blue"]:
			var ts: Dictionary = MatchRules.team_state[tk]
			if bool(ts.get("info_wave_fresh", false)):
				iw_fresh_ticks[tk] += 1
			if (ts.get("radar_own_half_contacts", []) as Array).size() > 0:
				radar_contact_ticks[tk] += 1
		for r in MatchRules.get_all_robots():
			if not is_instance_valid(r) or not r.is_alive:
				stuck_s[r.robot_id] = 0.0
				idle_s[r.robot_id] = 0.0
				prev_pos[r.robot_id] = r.global_position
				continue
			var tgt_pos: Vector3 = r.rl_spatial_target_pos if r.rl_has_spatial_target else GameConfig.get_node_godot_pos_by_idx(r.rl_target_node_idx)
			var xz_dist := Vector2(tgt_pos.x - r.global_position.x, tgt_pos.z - r.global_position.z).length()
			var moved := Vector2(r.global_position.x - prev_pos[r.robot_id].x, r.global_position.z - prev_pos[r.robot_id].z).length()
			prev_pos[r.robot_id] = r.global_position

			var nav_fin: bool = r.nav_agent.is_navigation_finished()
			var in_combat: bool = (r.time_since_combat < 2.2) or (not r._ai_visible_enemies.is_empty())
			if xz_dist > 0.85 and nav_fin:
				nav_premature_finishes[r.robot_id] += 1
			var in_leg_spin: bool = (r.archetype == "leg_infantry" and (r.spin_top_enabled or r.leg_spin_down_timer > 0.0))

			if r._is_on_intermediate_step(GameConfig.godot_to_rm(r.global_position)):
				mid_step_s[r.robot_id] = float(mid_step_s[r.robot_id]) + sample_dt
				max_mid_step_s[r.robot_id] = maxf(float(max_mid_step_s[r.robot_id]), float(mid_step_s[r.robot_id]))
			else:
				mid_step_s[r.robot_id] = 0.0

			# Case A: Wants to move (xz_dist > 0.85) but physically stuck!
			if xz_dist > 0.85 and moved < 0.14 and not in_leg_spin:
				stuck_s[r.robot_id] = float(stuck_s[r.robot_id]) + sample_dt
				max_stuck_s[r.robot_id] = maxf(float(max_stuck_s[r.robot_id]), float(stuck_s[r.robot_id]))
				if absf(float(stuck_s[r.robot_id]) - 1.5) < 0.01 or absf(float(stuck_s[r.robot_id]) - 4.0) < 0.01:
					var rm_cur := GameConfig.godot_to_rm(r.global_position)
					var rm_tgt := GameConfig.godot_to_rm(tgt_pos)
					events.append("[STUCK] t=%.1fs %s %.1fs cur=(%.1f,%.1f,%.2f) tgt=(%.1f,%.1f,%.2f) dist=%.2fm nav_fin=%s reach=%s tgt=%s" % [
						MatchRules.elapsed_s, r.robot_id, float(stuck_s[r.robot_id]),
						rm_cur.x, rm_cur.y, rm_cur.z, rm_tgt.x, rm_tgt.y, rm_tgt.z,
						xz_dist, str(nav_fin), str(r.nav_agent.is_target_reachable()), r.rl_target_node_name
					])
			else:
				stuck_s[r.robot_id] = 0.0

			# Case B: Standing still out of combat (even if arrived at target)
			if moved < 0.14 and not in_combat:
				idle_s[r.robot_id] = float(idle_s[r.robot_id]) + sample_dt
				max_idle_s[r.robot_id] = maxf(float(max_idle_s[r.robot_id]), float(idle_s[r.robot_id]))
				if absf(float(idle_s[r.robot_id]) - 4.0) < 0.01:
					var rm_cur2 := GameConfig.godot_to_rm(r.global_position)
					var rm_tgt2 := GameConfig.godot_to_rm(tgt_pos)
					events.append("[IDLE_OOC] t=%.1fs %s %.1fs cur=(%.1f,%.1f,%.2f) tgt=(%.1f,%.1f,%.2f) dist=%.2fm hp=%.0f ammo=%d wk=%s nav_fin=%s tgt=%s" % [
						MatchRules.elapsed_s, r.robot_id, float(idle_s[r.robot_id]),
						rm_cur2.x, rm_cur2.y, rm_cur2.z, rm_tgt2.x, rm_tgt2.y, rm_tgt2.z,
						xz_dist, r.hp, r.ammo, str(r.weakened), str(nav_fin), r.rl_target_node_name
					])
			else:
				idle_s[r.robot_id] = 0.0

	var dt_el: float = maxf(0.1, MatchRules.elapsed_s - el0)
	var d_dec: int = main_scene.rl_bridge.decisions_received - dec0
	var hz_per_robot := (float(d_dec) / 6.0) / dt_el
	print("=== AUDIT SUMMARY (%.1fs match time) ===" % dt_el)
	print("Decisions: %d total (%.2f Hz/robot)" % [d_dec, hz_per_robot])
	print("Red  Radar=%s InfoWaveProb=%.2f fresh=%d/%d contacts=%d/%d" % [
		str(MatchRules.team_state["red"].get("radar_on", false)),
		float(MatchRules.team_state["red"].get("info_wave_decode_prob", 0.0)),
		iw_fresh_ticks["red"], sample_ticks, radar_contact_ticks["red"], sample_ticks
	])
	print("Blue Radar=%s InfoWaveProb=%.2f fresh=%d/%d contacts=%d/%d" % [
		str(MatchRules.team_state["blue"].get("radar_on", false)),
		float(MatchRules.team_state["blue"].get("info_wave_decode_prob", 0.0)),
		iw_fresh_ticks["blue"], sample_ticks, radar_contact_ticks["blue"], sample_ticks
	])
	for rid in max_stuck_s.keys():
		print("  %-15s max_stuck=%.1fs max_mid_step=%.1fs max_idle_ooc=%.1fs premature_nav_fin=%d" % [
			rid, float(max_stuck_s[rid]), float(max_mid_step_s[rid]), float(max_idle_s[rid]), int(nav_premature_finishes[rid])
		])
	if not events.is_empty():
		print("--- Events ---")
		for ev in events:
			print("  ", ev)

	AppSettings.stop_all_bridges()
	get_tree().quit(0)
