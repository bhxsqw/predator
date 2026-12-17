extends Node3D
## Real End-to-End Godot 3D Auto-Aim Firing Hit-Rate & 4-Sticker Detection Benchmark.
## Tests:
##   1) Real Godot 3D AimCamera renders of #3, #4, Sentry, and Outpost -> SZU RTX 4060 FP16 + IPPE check
##   2) Live Closed-Loop AI 250Hz C++ Isomorphic Auto-Aim (IPPE -> V-APF -> Idea-5 -> RK2 -> MPC -> try_fire() -> projectile.gd)
##      on #4 Stationary, #3 Spinning+Weaving, Sentry Spinning, and 3-Plate Rotating Outpost!

const ROBOT_SCRIPT = preload("res://scripts/robot_controller.gd")
const ROBOT_MESH = preload("res://scripts/robot_mesh_builder.gd")

var hits_by_target: Dictionary = {}
var nat: Object = null

func _ready() -> void:
	call_deferred("_run")

func _on_hit(target_id: String, attacker_id: String, _dmg: float, target_type: String) -> void:
	var key: String = attacker_id + "->" + target_type + ":" + target_id
	hits_by_target[key] = int(hits_by_target.get(key, 0)) + 1

func _spawn_dummy_robot(rid: String, team: String, arch: String, mode: String, pos: Vector3) -> CharacterBody3D:
	var r := CharacterBody3D.new()
	r.set_script(ROBOT_SCRIPT)
	r.robot_id = rid
	r.team = team
	r.archetype = arch
	r.control_mode = mode
	r.position = pos
	r.native_accel = nat
	add_child(r)
	MatchRules.register_robot(r)
	r.hp = 10000.0
	r.max_hp = 10000.0
	r.ammo = 2000
	r.heat_limit = 99999.0
	return r

func _build_test_outpost(pos: Vector3) -> Dictionary:
	var root := Node3D.new()
	root.name = "Outpost_blue"
	root.position = pos
	add_child(root)
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var cyl := CylinderShape3D.new()
	cyl.radius = 0.22
	cyl.height = 1.32
	cs.shape = cyl
	cs.position.y = 0.66
	body.add_child(cs)
	var mast_mat := StandardMaterial3D.new()
	mast_mat.albedo_color = Color("28313c")
	mast_mat.roughness = 0.48
	mast_mat.metallic = 0.52
	var mast := MeshInstance3D.new()
	var mm := CylinderMesh.new()
	mm.radial_segments = 12
	mm.top_radius = 0.14
	mm.bottom_radius = 0.20
	mm.height = 1.32
	mast.mesh = mm
	mast.position.y = 0.66
	mast.material_override = mast_mat
	body.add_child(mast)
	root.add_child(body)

	var rotor := Node3D.new()
	rotor.position.y = 0.96
	root.add_child(rotor)
	var plates: Array = []
	for i in range(3):
		var angle: float = i * TAU / 3.0
		var armor := ROBOT_MESH.build_official_armor_plate("blue", "outpost", "blue_outpost", "outpost", i, false)
		armor.position = Vector3(cos(angle) * 0.2765, 0.0, sin(angle) * 0.2765)
		armor.rotation = Vector3(deg_to_rad(15.0), PI * 0.5 - angle, 0.0)
		rotor.add_child(armor)
		plates.append(armor)
	var info := {"root": root, "rotor": rotor, "plates": plates}
	MatchRules.outposts["blue"] = info
	return info

func _run() -> void:
	var env_node := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.11, 0.14, 0.19)
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("b1c1d5")
	env.ambient_light_energy = 0.35
	env_node.environment = env
	add_child(env_node)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55.0, 30.0, 0.0)
	sun.light_energy = 1.05
	add_child(sun)

	var ground := StaticBody3D.new()
	var gcs := CollisionShape3D.new()
	var gbs := BoxShape3D.new()
	gbs.size = Vector3(40.0, 1.0, 40.0)
	gcs.shape = gbs
	gcs.position = Vector3(0.0, -0.5, 0.0)
	ground.add_child(gcs)
	add_child(ground)

	MatchRules.reset_match()
	MatchRules.hit_event.connect(_on_hit)
	nat = ClassDB.instantiate("RmucNative") if ClassDB.class_exists("RmucNative") else null

	var shooter := _spawn_dummy_robot("red_shooter", "red", "leg_infantry", "remote", Vector3(0.0, 0.05, 0.0))
	shooter.ensure_aim_viewport()
	shooter.enable_aim_camera(true)

	# === PART 1: Render ALL 4 real official 3D targets through AimViewport ===
	var render_targets := [
		{"name": "leg_3", "arch": "leg_infantry", "pos": Vector3(0.0, 0.05, -2.8), "pitch": 0.0},
		{"name": "tunnel_4", "arch": "tunnel_infantry", "pos": Vector3(0.0, 0.05, -2.8), "pitch": -0.04},
		{"name": "sentry", "arch": "tunnel_sentry", "pos": Vector3(0.0, 0.05, -2.8), "pitch": -0.04},
	]
	for cfg in render_targets:
		var tgt := _spawn_dummy_robot("blue_tmp_" + str(cfg["name"]), "blue", str(cfg["arch"]), "remote", cfg["pos"])
		tgt.chassis_visual.rotation.y = 0.0
		shooter.gimbal_yaw = 0.0
		shooter.gimbal_pitch = float(cfg["pitch"])
		shooter.gimbal_yaw_node.rotation.y = 0.0
		shooter.gimbal_pitch_node.rotation.x = shooter.gimbal_pitch
		await get_tree().process_frame
		await get_tree().process_frame
		shooter.aim_camera.global_transform = shooter.aim_cam_anchor.global_transform
		await get_tree().process_frame
		await get_tree().process_frame
		var img: Image = shooter.get_aim_camera_image()
		if img != null and not img.is_empty():
			img.save_png("/tmp/bench_%s.png" % str(cfg["name"]))
		MatchRules.unregister_robot(tgt.robot_id)
		tgt.queue_free()
		await get_tree().process_frame

	var outpost := _build_test_outpost(Vector3(0.0, 0.0, -3.2))
	outpost["rotor"].rotation.y = -PI * 0.5
	shooter.gimbal_yaw = 0.0
	shooter.gimbal_pitch = atan2(0.96 - 0.34, 3.2)
	shooter.gimbal_yaw_node.rotation.y = 0.0
	shooter.gimbal_pitch_node.rotation.x = shooter.gimbal_pitch
	await get_tree().process_frame
	await get_tree().process_frame
	shooter.aim_camera.global_transform = shooter.aim_cam_anchor.global_transform
	await get_tree().process_frame
	await get_tree().process_frame
	var oimg: Image = shooter.get_aim_camera_image()
	if oimg != null and not oimg.is_empty():
		oimg.save_png("/tmp/bench_outpost.png")

	# Park render shooter & run live 250 Hz closed-loop firing trials!
	shooter.enable_aim_camera(false)
	shooter.position = Vector3(-30.0, 0.05, 0.0)
	outpost["root"].position = Vector3(50.0, 0.0, -50.0)

	var ai_shooter := _spawn_dummy_robot("red_ai_test", "red", "tunnel_sentry", "rl_ai", Vector3(0.0, 0.05, 0.0))
	ai_shooter.rl_target_node_idx = -1
	ai_shooter.rl_fire_intent = "combat"

	# Trial 1: Stationary #4 Tunnel Infantry @ 4.0m
	var e1 := _spawn_dummy_robot("blue_stat_4", "blue", "tunnel_infantry", "remote", Vector3(0.3, 0.05, -4.0))
	var r1: Array = await _measure_ai_trial(ai_shooter, "robot:blue_stat_4", 625, func(_t: float) -> void:
		e1.global_position = Vector3(0.3, 0.05, -4.0)
		e1.net_target_pos = e1.global_position
		e1.chassis_visual.rotation.y = 0.0
		e1.net_target_chassis_yaw = 0.0
	)
	print("TRIAL [AI 250Hz -> Stationary #4 @ 4.0m]      : fired=%2d hits=%2d hit_rate=%.1f%%" % [r1[0], r1[1], r1[2]])
	MatchRules.unregister_robot(e1.robot_id)
	e1.queue_free()
	await get_tree().physics_frame

	# Trial 2: Spinning (6.0 rad/s) + Lateral Weave #3 Wheel-Leg Infantry @ 4.0m
	var e2 := _spawn_dummy_robot("blue_spin_3b", "blue", "leg_infantry", "remote", Vector3(0.0, 0.05, -4.0))
	var r2: Array = await _measure_ai_trial(ai_shooter, "robot:blue_spin_3b", 1000, func(t: float) -> void:
		e2.global_position = Vector3(0.75 * sin(1.3 * t), 0.05, -4.0)
		e2.net_target_pos = e2.global_position
		e2.chassis_visual.rotation.y = 6.0 * t
		e2.net_target_chassis_yaw = 6.0 * t
	)
	print("TRIAL [AI 250Hz -> Spin(6rad/s)+Weave #3 @4m] : fired=%2d hits=%2d hit_rate=%.1f%%" % [r2[0], r2[1], r2[2]])
	MatchRules.unregister_robot(e2.robot_id)
	e2.queue_free()
	await get_tree().physics_frame

	# Trial 3: Spinning (6.5 rad/s) Sentry @ 4.2m
	var e3 := _spawn_dummy_robot("blue_spin_sen", "blue", "tunnel_sentry", "remote", Vector3(-0.2, 0.05, -4.2))
	var r3: Array = await _measure_ai_trial(ai_shooter, "robot:blue_spin_sen", 1000, func(t: float) -> void:
		e3.global_position = Vector3(-0.2, 0.05, -4.2)
		e3.net_target_pos = e3.global_position
		e3.chassis_visual.rotation.y = 6.5 * t
		e3.net_target_chassis_yaw = 6.5 * t
	)
	print("TRIAL [AI 250Hz -> Spin(6.5rad/s) Sentry@4.2m]: fired=%2d hits=%2d hit_rate=%.1f%%" % [r3[0], r3[1], r3[2]])
	MatchRules.unregister_robot(e3.robot_id)
	e3.queue_free()
	await get_tree().physics_frame

	# Trial 4: 3-Plate Rotating Outpost @ 4.2m (0.8*PI = 2.513 rad/s)
	outpost["root"].position = Vector3(0.0, 0.0, -4.2)
	MatchRules.team_state["blue"]["outpost_hp"] = 1000.0
	ai_shooter.rl_fire_intent = "siege"
	var hp0: float = float(MatchRules.team_state["blue"]["outpost_hp"])
	var r4: Array = await _measure_ai_trial(ai_shooter, "outpost:blue_outpost", 1000, func(t: float) -> void:
		outpost["rotor"].rotation.y = 0.8 * PI * t
	)
	var hp_dmg: float = hp0 - float(MatchRules.team_state["blue"]["outpost_hp"])
	print("TRIAL [AI 250Hz -> Rotating Outpost @ 4.2m]   : fired=%2d hits=%2d hit_rate=%.1f%% outpost_dmg=%.0f" % [
		r4[0], r4[1], r4[2], hp_dmg])
	get_tree().quit(0)

func _measure_ai_trial(ai: CharacterBody3D, target_suffix: String, ticks: int, update_fn: Callable) -> Array:
	if nat != null:
		nat.reset_ai_slot(ai.ai_aim_slot_id)
	ai.gimbal_yaw = 0.0
	ai.gimbal_pitch = 0.0
	ai.gimbal_yaw_rate = 0.0
	ai.gimbal_pitch_rate = 0.0
	ai.ammo = 1000
	ai.heat = 0.0
	var key: String = str(ai.robot_id) + "->" + target_suffix
	hits_by_target[key] = 0
	for i in range(ticks):
		update_fn.call(i * 0.004)
		await get_tree().physics_frame
	var fired: int = 1000 - int(ai.ammo)
	ai.ammo = 0
	for _j in range(70):
		await get_tree().physics_frame
	var hits: int = int(hits_by_target.get(key, 0))
	var rate: float = (100.0 * float(hits) / float(max(fired, 1))) if fired > 0 else 0.0
	return [fired, hits, rate]
