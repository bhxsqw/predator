extends Node3D
## Main Scene Controller: Dark Esports Lobby/Settings UI, Fullscreen (F11), Rock-Solid Mouse Gimbal (_input),
## Single-Player & LAN Host-Client, OB Spectator Camera, RL & SZU+V-APF+MPC Auto-Aim Bridges.

const ARENA_SCRIPT = preload("res://scripts/arena_builder.gd")
const ROBOT_SCRIPT = preload("res://scripts/robot_controller.gd")
const HUD_SCRIPT = preload("res://scripts/hud.gd")
const RL_BRIDGE_SCRIPT = preload("res://scripts/rl_bridge.gd")
const AIM_BRIDGE_SCRIPT = preload("res://scripts/aim_bridge.gd")

var arena_node: Node3D
var robots_root: Node3D
var hud_node: CanvasLayer
var rl_bridge: Node
var aim_bridge: Node
var ob_camera: Camera3D

var menu := preload("res://scripts/arena_menu.gd").new()
var lobby_layer: CanvasLayer
var ip_edit: LineEdit
var team_opt: OptionButton
var status_lbl: Label

var settings_layer: CanvasLayer
var chk_rl: CheckBox
var chk_aim: CheckBox
var chk_fpv: CheckBox
var chk_leg_sounds: CheckBox
var chk_fullscreen: CheckBox
var chk_auto_darts: CheckBox
var slider_hit_rate: HSlider
var lbl_hit_rate: Label
var slider_sens: HSlider
var lbl_sens: Label
var edit_aim_script: LineEdit

var controlled_robot: Node = null
var local_test_robots: Array = []
var local_test_idx: int = 0
var is_ob_mode: bool = false
var is_referee_mode: bool = false
var referee_follow_id: String = ""
var _ref_orbit_drag: bool = false
var ob_yaw: float = 0.0
var ob_pitch: float = deg_to_rad(-40.0)
var client_push_accum: float = 0.0
var mouse_locked_in_match: bool = false
var controls := preload("res://scripts/operator_controls.gd").new()
var _focused := true

func _ready() -> void:
	ROBOT_SCRIPT.MESH_BUILDER.request_match_models()
	_setup_environment()
	_setup_subsystems()
	_build_lobby_ui()
	_build_settings_ui()
	_refresh_lobby_status()
	get_window().focus_exited.connect(_on_focus_lost)
	get_window().focus_entered.connect(_on_focus_gained)

	NetworkManager.peer_spawn_requested.connect(_on_peer_spawn_requested)
	NetworkManager.snapshot_received.connect(_on_snapshot_received)
	NetworkManager.connected_to_host.connect(_on_connected_to_host)
	NetworkManager.connection_failed_signal.connect(_on_connection_failed)
	NetworkManager.server_disconnected_signal.connect(_on_server_disconnected)
	NetworkManager.room_state_updated.connect(_on_room_state_updated)
	NetworkManager.room_match_started.connect(_on_room_match_started)
	NetworkManager.room_returned_to_lobby.connect(_on_room_returned_to_lobby)

func _setup_environment() -> void:
	# Keep subpixel bevels and team markings longer in the player's view.
	# The separate aiming viewport retains its own sampling settings.
	get_viewport().mesh_lod_threshold = 0.5
	# Match the field's midtones on Godot 4.3's sRGB compatibility path.
	# Avoid reducing emissive targets or the HUD via a global exposure change.
	var compatibility := RenderingServer.get_rendering_device() == null
	var light_scale := 0.56 if compatibility else 1.0
	var world_env := WorldEnvironment.new()
	var env := Environment.new()
	var sky := Sky.new()
	var ceiling := ShaderMaterial.new()
	ceiling.shader = preload("res://scripts/venue_sky.gdshader")
	sky.sky_material = ceiling
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_white = 1.75
	# Low neutral fill keeps the unlit faces of robots and risers readable.
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("e1e6ef")
	env.ambient_light_energy = 0.34 * light_scale
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.glow_enabled = true
	env.glow_bloom = 0.0
	env.glow_intensity = 0.27
	env.glow_hdr_threshold = 1.22
	env.glow_hdr_scale = 0.68
	for level in 7:
		env.set_glow_level(level, 0.32 if level == 1 else (0.14 if level == 2 else 0.0))
	# Small, local contact shading under wheels and along the bases of steps.
	env.ssao_enabled = not compatibility
	env.ssao_radius = 0.32
	env.ssao_intensity = 1.85
	env.ssao_power = 1.25
	env.ssao_detail = 0.40
	env.ssao_horizon = 0.07
	env.ssao_sharpness = 0.65
	env.ssao_light_affect = 0.80
	world_env.environment = env
	add_child(world_env)

	# Only the overhead bank casts shadows. Side banks model the diffuse
	# cross-lighting of an indoor arena with no long diagonal silhouettes.
	var overhead := DirectionalLight3D.new()
	overhead.rotation_degrees = Vector3(-85.0, 25.0, 0.0)
	overhead.light_color = Color("fffcf8")
	overhead.light_energy = 0.50 * light_scale
	# The indoor field fits in 34 m. Keep one near cascade for robots and
	# one for the rest of the arena instead of drawing the same CAD four times.
	overhead.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	overhead.directional_shadow_split_1 = 0.25
	overhead.directional_shadow_max_distance = 34.0
	overhead.shadow_enabled = true
	overhead.shadow_opacity = 0.44
	overhead.shadow_blur = 1.6
	overhead.light_angular_distance = 4.5
	add_child(overhead)
	for angle in [35.0, -145.0]:
		var fill := DirectionalLight3D.new()
		fill.rotation_degrees = Vector3(-33.0, angle, 0.0)
		fill.light_color = Color("edf3ff")
		fill.light_energy = 0.16 * light_scale
		fill.shadow_enabled = false
		add_child(fill)

	# Broad pools of light along the playing area fall off before the stands.
	# Keep the main bank as the only source of shadow maps.
	var center := GameConfig.Field.SIZE * 0.5
	for dx in [-8.0, 0.0, 8.0]:
		var bank := SpotLight3D.new()
		bank.position = Vector3(center.x + dx, 7.0, center.y)
		bank.rotation_degrees.x = -90.0
		bank.light_color = Color("f2f6ff")
		bank.light_energy = (2.65 if dx == 0.0 else 1.95) * light_scale
		bank.light_specular = 0.35
		bank.spot_attenuation = 1.0
		bank.spot_angle = 63.0
		bank.spot_range = 14.0
		add_child(bank)

func _setup_subsystems() -> void:
	arena_node = Node3D.new()
	arena_node.name = "Arena"
	arena_node.set_script(ARENA_SCRIPT)
	add_child(arena_node)

	robots_root = Node3D.new()
	robots_root.name = "Robots"
	add_child(robots_root)

	ob_camera = Camera3D.new()
	ob_camera.name = "OBCamera"
	ob_camera.position = GameConfig.rm_to_godot(14.0, -8.0, 13.4)
	ob_camera.rotation = Vector3(ob_pitch, ob_yaw, 0.0)
	ob_camera.fov = 65.0
	ob_camera.current = true
	add_child(ob_camera)

	hud_node = CanvasLayer.new()
	hud_node.name = "HUD"
	hud_node.set_script(HUD_SCRIPT)
	hud_node.visible = false
	add_child(hud_node)
	hud_node.operator.controls = controls
	hud_node.referee_panel.camera_target_requested.connect(_set_referee_camera_target)
	controls.panel_changed.connect(_panel_changed)
	controls.request.connect(_request_econ_action)

	rl_bridge = Node.new()
	rl_bridge.name = "RLBridge"
	rl_bridge.set_script(RL_BRIDGE_SCRIPT)
	rl_bridge.enabled = AppSettings.enable_rl_bridge
	add_child(rl_bridge)
	# Pre-warm RL ONNX server while user is in Lobby so matches get live RL decisions at t=0.0s!
	if AppSettings.enable_rl_bridge and DisplayServer.get_name() != "headless":
		AppSettings.sync_background_bridges("blue", true)

	aim_bridge = Node.new()
	aim_bridge.name = "AimBridge"
	aim_bridge.set_script(AIM_BRIDGE_SCRIPT)
	add_child(aim_bridge)

func _build_lobby_ui() -> void:
	menu.build_lobby(self)

func _build_settings_ui() -> void:
	menu.build_settings(self)

func _open_settings() -> void:
	chk_rl.button_pressed = AppSettings.enable_rl_bridge
	chk_aim.button_pressed = AppSettings.enable_auto_aim
	chk_fpv.button_pressed = AppSettings.default_fpv
	chk_leg_sounds.button_pressed = AppSettings.leg_sounds
	chk_fullscreen.button_pressed = AppSettings.fullscreen
	if is_instance_valid(chk_auto_darts):
		chk_auto_darts.button_pressed = AppSettings.auto_darts
	slider_hit_rate.value = AppSettings.rl_hit_rate
	lbl_hit_rate.text = "哨兵模拟命中率    %d%%" % int(round(AppSettings.rl_hit_rate * 100.0))
	slider_sens.value = AppSettings.mouse_sensitivity
	lbl_sens.text = "鼠标灵敏度    %.4f" % AppSettings.mouse_sensitivity
	edit_aim_script.text = AppSettings.aim_script_path
	settings_layer.visible = true
	controls.select_panel("")
	_sync_player_input()
	mouse_locked_in_match = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

func _close_settings() -> void:
	settings_layer.visible = false
	_sync_player_input()
	if not lobby_layer.visible and not is_referee_mode:
		mouse_locked_in_match = true
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	elif is_referee_mode:
		mouse_locked_in_match = false
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

func _apply_and_close_settings() -> void:
	AppSettings.enable_rl_bridge = chk_rl.button_pressed
	AppSettings.enable_auto_aim = chk_aim.button_pressed
	AppSettings.default_fpv = chk_fpv.button_pressed
	AppSettings.leg_sounds = chk_leg_sounds.button_pressed
	AppSettings.fullscreen = chk_fullscreen.button_pressed
	if is_instance_valid(chk_auto_darts):
		AppSettings.auto_darts = chk_auto_darts.button_pressed
	AppSettings.rl_hit_rate = slider_hit_rate.value
	AppSettings.mouse_sensitivity = slider_sens.value
	if edit_aim_script.text.strip_edges() != "":
		AppSettings.aim_script_path = edit_aim_script.text.strip_edges()
	AppSettings.save_settings()

	rl_bridge.enabled = AppSettings.enable_rl_bridge
	for r in MatchRules.get_all_robots():
		if is_instance_valid(r) and r.control_mode == "rl_ai":
			r.rl_hit_rate = AppSettings.rl_hit_rate
	if is_instance_valid(controlled_robot):
		controlled_robot.first_person = AppSettings.default_fpv
		if not is_ob_mode:
			controlled_robot.set_active_camera(true)

	if not lobby_layer.visible:
		if not NetworkManager.is_lan_active and not is_referee_mode:
			MatchRules.dart_control_mode = "auto" if AppSettings.auto_darts else "off"
		var enemy_col := "blue"
		if is_instance_valid(controlled_robot):
			enemy_col = "blue" if controlled_robot.team == "red" else "red"
		AppSettings.sync_background_bridges(enemy_col, MatchRules.is_authority())

	_refresh_lobby_status()
	_close_settings()

func _return_to_lobby() -> void:
	settings_layer.visible = false
	mouse_locked_in_match = false
	is_referee_mode = false
	referee_follow_id = ""
	_ref_orbit_drag = false
	NetworkManager.shutdown()
	AppSettings.stop_all_bridges()
	_clear_robots()
	MatchRules.match_running = false
	hud_node.visible = false
	menu.show_room(false)
	lobby_layer.visible = true
	menu.preview.make_current()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_refresh_lobby_status()

func _refresh_lobby_status() -> void:
	if not is_instance_valid(status_lbl):
		return
	var rl_txt := "开启" if AppSettings.enable_rl_bridge else "关闭"
	var aim_txt := "开启" if AppSettings.enable_auto_aim else "关闭"
	var dart_txt := "开启" if AppSettings.auto_darts else "关闭"
	menu.operator_tab.text = "第一人称操作" if AppSettings.default_fpv else "第三人称操作"
	var mode := "裁判视角" if (is_instance_valid(menu.referee_tab) and menu.referee_tab.button_pressed) else ("自由观战" if menu.observer_tab.button_pressed else menu.operator_tab.text)
	status_lbl.text = "%s   ·   RL 协同 %s   ·   外置自瞄 %s   ·   自动飞镖 %s" % [mode, rl_txt, aim_txt, dart_txt]

func _selected_team() -> String:
	return "red" if team_opt.selected == 0 else "blue"

func _selected_archetype() -> String:
	return menu.selected_role()

func _restart_current_match() -> void:
	if lobby_layer.visible or NetworkManager.is_lan_active:
		return
	settings_layer.visible = false
	_on_start_singleplayer()

func _on_start_singleplayer() -> void:
	NetworkManager.shutdown()
	_clear_robots()
	MatchRules.reset_match()

	# All six cars start under AI control. Only an operator takes a seat.
	var r_leg := _spawn_robot("red_leg_1", "red", "leg_infantry", "rl_ai", 1, GameConfig.get_node_godot_pos("R_BASE") + Vector3(1.6, 0.15, -1.1))
	var r_tun := _spawn_robot("red_tunnel_1", "red", "tunnel_infantry", "rl_ai", 1, GameConfig.get_node_godot_pos("R_BASE") + Vector3(1.6, 0.15, 1.1))
	var r_sen := _spawn_robot("red_sentry", "red", "tunnel_sentry", "rl_ai", 1, GameConfig.get_node_godot_pos("R_SUPPLY") + Vector3(0.7, 0.15, -0.6))

	var b_sen := _spawn_robot("blue_sentry", "blue", "tunnel_sentry", "rl_ai", 1, GameConfig.get_node_godot_pos("B_SUPPLY") + Vector3(-0.7, 0.15, 0.6))
	var b_leg := _spawn_robot("blue_leg_1", "blue", "leg_infantry", "rl_ai", 1, GameConfig.get_node_godot_pos("B_BASE") + Vector3(-1.6, 0.15, 1.1))
	var b_tun := _spawn_robot("blue_tunnel_1", "blue", "tunnel_infantry", "rl_ai", 1, GameConfig.get_node_godot_pos("B_BASE") + Vector3(-1.6, 0.15, -1.1))
	for ai_r in [r_leg, r_tun, r_sen, b_sen, b_leg, b_tun]:
		ai_r.rl_hit_rate = AppSettings.rl_hit_rate

	var my_team := _selected_team()
	local_test_robots = [r_leg, r_tun, r_sen] if my_team == "red" else [b_leg, b_tun, b_sen]
	var enemy_col := "blue" if my_team == "red" else "red"

	var sel := _selected_archetype()
	MatchRules.dart_control_mode = "referee" if sel == "referee" else ("auto" if AppSettings.auto_darts else "off")
	MatchRules.radar_control_mode = "referee" if sel == "referee" else "auto"
	local_test_idx = menu.selected_seat_index()
	if sel == "referee":
		_enter_match(null, true, true)
	elif sel == "ob":
		_enter_match(null, true, false)
	else:
		_select_local_robot(local_test_robots[local_test_idx])
		_enter_match(controlled_robot, false, false)

	rl_bridge.enabled = AppSettings.enable_rl_bridge
	rl_bridge.step_accum = rl_bridge.decision_interval_s
	rl_bridge.urgent_pending = true
	AppSettings.sync_background_bridges(enemy_col, true)
	if rl_bridge.enabled and not rl_bridge.connected:
		rl_bridge._try_connect()

func _on_host_lan() -> void:
	var err := NetworkManager.host_open_room(_selected_team(), _selected_archetype())
	if err != OK:
		status_lbl.text = "创建局域网房间失败 (端口 19826 被占用? err=%d)" % err
		return
	menu.show_room(true)
	status_lbl.text = "局域网准备房间已开启 (端口 19826)，等待玩家选车或点击开始比赛"

func _on_join_lan() -> void:
	var ip := ip_edit.text.strip_edges()
	if ip == "":
		ip = "127.0.0.1"
	status_lbl.text = "正在连接局域网房主 %s:19826 ..." % ip
	var err := NetworkManager.join_lan(ip)
	if err != OK:
		status_lbl.text = "连接失败 (err=%d)" % err

func _on_connected_to_host() -> void:
	menu.show_room(true)
	status_lbl.text = "已加入联机准备房间，请选择红/蓝方车辆或裁判方"

func _on_connection_failed() -> void:
	menu.show_room(false)
	status_lbl.text = "连接局域网房主超时或失败，请检查 IP 与防火墙。"

func _on_server_disconnected() -> void:
	_return_to_lobby()
	status_lbl.text = "房主已关闭房间或断开连接。"

func _on_leave_lan_room() -> void:
	NetworkManager.shutdown()
	menu.show_room(false)
	_refresh_lobby_status()

func _on_room_state_updated(members: Dictionary, cfg: Dictionary, _in_progress: bool) -> void:
	menu.update_room_state(members, cfg, NetworkManager.is_host(), NetworkManager.my_peer_id())

func _on_start_room_match() -> void:
	NetworkManager.host_start_room_match()

func _on_return_to_room() -> void:
	settings_layer.visible = false
	NetworkManager.host_return_room()

func _on_room_returned_to_lobby() -> void:
	settings_layer.visible = false
	mouse_locked_in_match = false
	is_referee_mode = false
	referee_follow_id = ""
	_ref_orbit_drag = false
	AppSettings.stop_all_bridges()
	_clear_robots()
	MatchRules.match_running = false
	hud_node.visible = false
	lobby_layer.visible = true
	menu.show_room(true)
	menu.preview.make_current()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	status_lbl.text = "已返回联机准备房间，可重新选择车辆或裁判席位"

func _on_room_match_started(assignments: Dictionary, cfg: Dictionary) -> void:
	settings_layer.visible = false
	menu.show_room(false)
	_clear_robots()
	var d_mode := str(cfg.get("dart_mode", "referee"))
	var r_mode := str(cfg.get("radar_mode", "referee"))
	var fill_ai := bool(cfg.get("fill_ai", true))
	var my_peer := NetworkManager.my_peer_id()
	var my_seat: Dictionary = assignments.get(my_peer, {"team": "ob", "role": "ob"})
	var my_role := str(my_seat.get("role", "ob"))
	var my_team := str(my_seat.get("team", "red"))

	if NetworkManager.is_host():
		MatchRules.reset_match()
		MatchRules.dart_control_mode = d_mode
		MatchRules.radar_control_mode = r_mode
		var seat_peer := {}
		for pid in assignments:
			var m: Dictionary = assignments[pid]
			var r_k := str(m.get("role", ""))
			var t_k := str(m.get("team", ""))
			if t_k in ["red", "blue"] and r_k in NetworkManager.VEHICLE_ROLES:
				seat_peer["%s:%s" % [t_k, r_k]] = int(pid)

		var slot_defs := [
			["red_leg_1", "red", "leg_infantry", GameConfig.get_node_godot_pos("R_BASE") + Vector3(1.6, 0.15, -1.1)],
			["red_tunnel_1", "red", "tunnel_infantry", GameConfig.get_node_godot_pos("R_BASE") + Vector3(1.6, 0.15, 1.1)],
			["red_sentry", "red", "tunnel_sentry", GameConfig.get_node_godot_pos("R_SUPPLY") + Vector3(0.7, 0.15, -0.6)],
			["blue_sentry", "blue", "tunnel_sentry", GameConfig.get_node_godot_pos("B_SUPPLY") + Vector3(-0.7, 0.15, 0.6)],
			["blue_leg_1", "blue", "leg_infantry", GameConfig.get_node_godot_pos("B_BASE") + Vector3(-1.6, 0.15, 1.1)],
			["blue_tunnel_1", "blue", "tunnel_infantry", GameConfig.get_node_godot_pos("B_BASE") + Vector3(-1.6, 0.15, -1.1)],
		]
		var host_robot: Node = null
		for sdef in slot_defs:
			var skey := "%s:%s" % [sdef[1], sdef[2]]
			var owner_pid := int(seat_peer.get(skey, 0))
			if owner_pid == 0 and not fill_ai:
				continue
			var mode := "rl_ai"
			var peer_id := 1
			if owner_pid == 1:
				mode = "player"
				peer_id = 1
			elif owner_pid > 1:
				mode = "remote"
				peer_id = owner_pid
			var r := _spawn_robot(sdef[0], sdef[1], sdef[2], mode, peer_id, sdef[3])
			r.rl_hit_rate = AppSettings.rl_hit_rate
			if owner_pid == 1:
				host_robot = r

		if my_role == "referee":
			_enter_match(null, true, true)
		elif my_role == "ob" or not is_instance_valid(host_robot):
			_enter_match(null, true, false)
		else:
			_select_local_robot(host_robot)
			_enter_match(host_robot, false, false)

		rl_bridge.enabled = AppSettings.enable_rl_bridge
		rl_bridge.step_accum = rl_bridge.decision_interval_s
		rl_bridge.urgent_pending = true
		var enemy_col := "blue" if my_team == "red" else "red"
		AppSettings.sync_background_bridges(enemy_col, true)
		if rl_bridge.enabled and not rl_bridge.connected:
			rl_bridge._try_connect()
	else:
		MatchRules.dart_control_mode = d_mode
		MatchRules.radar_control_mode = r_mode
		if my_role == "referee":
			_enter_match(null, true, true)
		elif my_role == "ob":
			_enter_match(null, true, false)
		else:
			_enter_match(null, false, false, my_team)
		if my_team in ["red", "blue"]:
			AppSettings.sync_background_bridges("blue" if my_team == "red" else "red", false)

func _on_peer_spawn_requested(peer_id: int, team: String, archetype: String) -> void:
	# The original random square included the solid base. Use free places
	# on two rings, both inside the flat area around the new base plinth.
	var spawn_pos := Vector3.ZERO
	var best_clearance := -1.0
	for i in 20:
		var ring := 1.48 if i < 12 else 1.96
		var angle := TAU * (i / 12.0 if i < 12 else (i-12+0.5)/8.0)
		var point := GameConfig.Field.side(GameConfig.Field.BASE + Vector2.from_angle(angle)*ring, team == "blue")
		var candidate := GameConfig.rm_to_godot(point.x,point.y,0.15)
		var clearance := INF
		for other in MatchRules.get_all_robots():
			if is_instance_valid(other):
				clearance = minf(clearance,candidate.distance_squared_to(other.global_position))
		if clearance > best_clearance:
			best_clearance = clearance
			spawn_pos = candidate
		if clearance >= 0.75*0.75:
			break
	var rid := "%s_p%d_%s" % [team, peer_id, archetype]
	_spawn_robot(rid, team, archetype, "remote", peer_id, spawn_pos)

func _on_snapshot_received(robots_data: Array, _match_data: Dictionary) -> void:
	var my_peer := multiplayer.get_unique_id()
	var seen := {}
	for rd in robots_data:
		var rid: String = str(rd["id"])
		seen[rid] = true
		if not MatchRules.robots.has(rid):
			var owner_id := int(rd.get("owner", 0))
			var is_mine := (not is_ob_mode) and (owner_id == my_peer or rid.contains("_p%d_" % my_peer))
			var p: Array = rd["pos"]
			var mode := "player" if is_mine else "remote"
			var r := _spawn_robot(rid, str(rd["team"]), str(rd["archetype"]), mode, my_peer if is_mine else maxi(1, owner_id), Vector3(float(p[0]), float(p[1]), float(p[2])))
			if is_mine and controlled_robot == null:
				_select_local_robot(r)
				hud_node.controlled_robot = r
				aim_bridge.set_target_robot(r)
		MatchRules.robots[rid].apply_network_state(rd)

	for rid in MatchRules.robots.keys():
		if not seen.has(rid):
			var r: Node = MatchRules.robots[rid]
			MatchRules.unregister_robot(rid)
			if is_instance_valid(r):
				r.queue_free()

func _spawn_robot(rid: String, team: String, archetype: String, mode: String, owner_peer: int, pos: Vector3) -> CharacterBody3D:
	var r := CharacterBody3D.new()
	r.set_script(ROBOT_SCRIPT)
	r.robot_id = rid
	r.team = team
	r.archetype = archetype
	r.control_mode = mode
	r.peer_owner_id = owner_peer
	r.first_person = AppSettings.default_fpv
	r.gimbal_yaw = -PI * 0.5 if team == "red" else PI * 0.5 # Face center of arena on spawn!
	r.position = pos
	if is_instance_valid(aim_bridge):
		r.native_accel = aim_bridge.native_accel
	robots_root.add_child(r)
	MatchRules.register_robot(r)
	return r

func _clear_robots() -> void:
	controls.reset_vehicle()
	if is_instance_valid(controlled_robot) and controlled_robot.control_mode == "player":
		controlled_robot.block_player_input(true)
	controlled_robot = null
	local_test_robots.clear()
	local_test_idx = 0
	hud_node.controlled_robot = null
	if arena_node.show_node_debug:
		arena_node.toggle_node_debug()
	MatchRules.clear_robots()
	for c in robots_root.get_children():
		c.queue_free()

func _select_local_robot(r: Node) -> void:
	controls.reset_vehicle()
	if is_instance_valid(controlled_robot) and controlled_robot != r:
		controlled_robot.block_player_input(true)
		controlled_robot.set_active_camera(false)
		if local_test_robots.has(controlled_robot):
			# Return the previous teammate to AI control.
			controlled_robot.control_mode = "rl_ai"
	controlled_robot = r
	if is_instance_valid(controlled_robot):
		controlled_robot.control_mode = "player"
		controlled_robot.set_player_spin(false)
		_sync_player_input()
		controlled_robot.first_person = AppSettings.default_fpv
		controlled_robot.set_active_camera(not is_ob_mode)
		hud_node.controlled_robot = controlled_robot
		aim_bridge.set_target_robot(controlled_robot)

func _enter_match(robot: Node, ob: bool, referee := false, team_override := "") -> void:
	lobby_layer.visible = false
	settings_layer.visible = false
	is_ob_mode = ob
	is_referee_mode = referee
	referee_follow_id = ""
	_ref_orbit_drag = false
	_sync_player_input()
	var hud_team := team_override if not team_override.is_empty() else _selected_team()
	hud_node.begin_match(robot, ob, hud_team, referee)
	ob_camera.current = ob or not is_instance_valid(robot)
	if is_instance_valid(robot) and not ob:
		robot.set_active_camera(true)
	if referee:
		mouse_locked_in_match = false
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	else:
		mouse_locked_in_match = true
		call_deferred("_capture_mouse_deferred")

func _set_referee_camera_target(robot_id: String) -> void:
	if not is_referee_mode:
		return
	referee_follow_id = robot_id
	for r in MatchRules.get_all_robots():
		if is_instance_valid(r):
			r.cam_fpv.current = false
			r.cam_tpv.current = false
	if robot_id.is_empty() or not MatchRules.robots.has(robot_id) or not is_instance_valid(MatchRules.robots[robot_id]):
		referee_follow_id = ""
		ob_camera.current = true
	else:
		ob_camera.current = false
		var target_r: Node = MatchRules.robots[robot_id]
		target_r.cam_tpv.current = true
	if is_instance_valid(hud_node.referee_panel):
		hud_node.referee_panel.set_active_camera_id(referee_follow_id)

func _capture_mouse_deferred() -> void:
	if not lobby_layer.visible and not settings_layer.visible and not is_referee_mode and not controls.uses_cursor() and _focused:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

func _on_focus_lost() -> void:
	_focused = false
	controls.select_panel("")
	_sync_player_input()

func _on_focus_gained() -> void:
	_focused = true
	_panel_changed()

func _panel_changed() -> void:
	_sync_player_input()
	if not lobby_layer.visible and not settings_layer.visible and _focused:
		var capture := mouse_locked_in_match and not is_referee_mode and not controls.uses_cursor()
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if capture else Input.MOUSE_MODE_VISIBLE
	hud_node.operator.queue_redraw()

func _sync_player_input() -> void:
	if is_instance_valid(controlled_robot) and controlled_robot.control_mode == "player":
		controlled_robot.block_player_input(is_ob_mode or settings_layer.visible or not _focused or not controls.panel.is_empty())
		hud_node.operator.refresh_inputs()

func _input(event: InputEvent) -> void:
	if event is InputEventKey and (event.keycode == KEY_SHIFT or event.physical_keycode == KEY_SHIFT):
		if not event.echo and not is_ob_mode and is_instance_valid(controlled_robot):
			controlled_robot.set_player_spin(event.pressed)
			hud_node.operator.refresh_inputs()
		return
	# Global Fullscreen (F11 / Alt+Enter) & Esc (exit fullscreen + release mouse) shortcuts work everywhere.
	if event is InputEventKey and event.pressed and not event.echo:
		var key: Key = event.keycode if event.keycode != KEY_NONE else event.physical_keycode
		if key == KEY_F11 or (key == KEY_ENTER and event.alt_pressed):
			AppSettings.toggle_fullscreen()
			if settings_layer.visible:
				chk_fullscreen.button_pressed = AppSettings.fullscreen
			get_viewport().set_input_as_handled()
			return
		if key == KEY_ESCAPE and AppSettings.is_fullscreen():
			mouse_locked_in_match = false
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			AppSettings.set_fullscreen(false)
			if is_instance_valid(chk_fullscreen):
				chk_fullscreen.button_pressed = false
			if is_instance_valid(controlled_robot) and controlled_robot.control_mode == "player":
				controlled_robot.set_player_spin(false)
			_sync_player_input()
			get_viewport().set_input_as_handled()
			return
		var settings_key: bool = key == KEY_P and not lobby_layer.visible and not edit_aim_script.has_focus()
		if settings_key or key == KEY_F2:
			if settings_layer.visible:
				_close_settings()
			else:
				_open_settings()
			return
		if settings_layer.visible:
			if key == KEY_ESCAPE:
				_close_settings()
				get_viewport().set_input_as_handled()
			return
		if lobby_layer.visible and key == KEY_ESCAPE:
			mouse_locked_in_match = false
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			get_viewport().set_input_as_handled()
			return

	if lobby_layer.visible or settings_layer.visible or not _focused:
		return

	if not is_ob_mode and is_instance_valid(controlled_robot) and not MatchRules.match_finished:
		if (event is InputEventKey and not event.echo) or event is InputEventMouseButton:
			hud_node.operator.refresh_inputs()
		if event is InputEventKey and controls.handle_key(event, controlled_robot):
			hud_node.operator.queue_redraw()
			get_viewport().set_input_as_handled()
			return
		if event is InputEventMouse and not controls.panel.is_empty():
			if controls.uses_cursor():
				var view: Control = hud_node.operator
				var local: Vector2 = view.get_global_transform_with_canvas().affine_inverse() * event.position
				var rect: Rect2 = view.client_rect()
				controls.cursor = (local - rect.position) * view.CLIENT_SIZE / rect.size
				if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
					controls.click(controls.cursor, controlled_robot)
				view.queue_redraw()
			get_viewport().set_input_as_handled()
			return
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			controlled_robot.request_rune_shot()

	if event is InputEventKey and event.pressed and not event.echo:
		var match_key: Key = event.keycode if event.keycode != KEY_NONE else event.physical_keycode
		match match_key:
			KEY_ESCAPE:
				mouse_locked_in_match = false
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
				if is_instance_valid(controlled_robot) and controlled_robot.control_mode == "player":
					controlled_robot.set_player_spin(false)
				get_viewport().set_input_as_handled()
			KEY_H:
				if is_ob_mode:
					hud_node.toggle_help()
			KEY_F4:
				arena_node.toggle_node_debug()
			KEY_F5:
				if not NetworkManager.is_lan_active:
					_restart_current_match()
			KEY_F6:
				if is_instance_valid(rl_bridge) and MatchRules.is_authority():
					var own_t: String = controlled_robot.team if (not is_ob_mode and is_instance_valid(controlled_robot)) else "red"
					rl_bridge.cycle_team_tactical_mode(own_t)
			KEY_F7:
				if is_instance_valid(rl_bridge) and MatchRules.is_authority():
					var own_t2: String = controlled_robot.team if (not is_ob_mode and is_instance_valid(controlled_robot)) else "red"
					var opp_t2: String = "blue" if own_t2 == "red" else "red"
					rl_bridge.cycle_team_tactical_mode(opp_t2)
			KEY_F3:
				if is_referee_mode:
					return
				controls.reset_vehicle()
				if is_ob_mode and not is_instance_valid(controlled_robot):
					if local_test_robots.is_empty():
						return
					_select_local_robot(local_test_robots[local_test_idx])
				is_ob_mode = not is_ob_mode
				hud_node.is_ob_mode = is_ob_mode
				_sync_player_input()
				if is_ob_mode:
					if is_instance_valid(controlled_robot):
						controlled_robot.set_active_camera(false)
						if not NetworkManager.is_lan_active and local_test_robots.has(controlled_robot):
							# Hand player's car back to live RL AI while spectating in OB mode!
							controlled_robot.control_mode = "rl_ai"
					ob_camera.current = true
				elif is_instance_valid(controlled_robot):
					ob_camera.current = false
					if not NetworkManager.is_lan_active and local_test_robots.has(controlled_robot):
						controlled_robot.control_mode = "player"
					controlled_robot.set_player_spin(false)
					_sync_player_input()
					controlled_robot.set_active_camera(true)
			KEY_V:
				if not is_ob_mode and is_instance_valid(controlled_robot):
					controlled_robot.toggle_camera_view()
			KEY_F8:
				if not is_ob_mode and local_test_robots.size() > 1 and not NetworkManager.is_lan_active:
					local_test_idx = (local_test_idx + 1) % local_test_robots.size()
					_select_local_robot(local_test_robots[local_test_idx])
			KEY_F9:
				if is_referee_mode and is_instance_valid(hud_node.referee_panel):
					hud_node.referee_panel.toggle_collapsed()
			KEY_0:
				if is_referee_mode:
					_set_referee_camera_target("")
			KEY_1:
				if is_referee_mode:
					_set_referee_camera_target("red_leg_1")
				else:
					_try_stance("mobile")
			KEY_2:
				if is_referee_mode:
					_set_referee_camera_target("red_tunnel_1")
				else:
					_try_stance("attack")
			KEY_3:
				if is_referee_mode:
					_set_referee_camera_target("red_sentry")
				else:
					_try_stance("defense")
			KEY_4:
				if is_referee_mode:
					_set_referee_camera_target("blue_leg_1")
				else:
					_try_stance("enh_mobile")
			KEY_5:
				if is_referee_mode:
					_set_referee_camera_target("blue_tunnel_1")
				else:
					_try_stance("enh_attack")
			KEY_6:
				if is_referee_mode:
					_set_referee_camera_target("blue_sentry")
				else:
					_try_stance("enh_defense")

	if is_referee_mode:
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT:
			_ref_orbit_drag = event.pressed
		if event is InputEventMouseMotion and _ref_orbit_drag and referee_follow_id.is_empty():
			var ref_rel: Vector2 = event.relative
			if ref_rel.length_squared() > 0.0:
				ob_yaw -= ref_rel.x * AppSettings.mouse_sensitivity
				ob_pitch = clampf(ob_pitch - ref_rel.y * AppSettings.mouse_sensitivity, deg_to_rad(-85.0), deg_to_rad(85.0))
				ob_camera.rotation = Vector3(ob_pitch, ob_yaw, 0.0)
		return

	# Clicking anywhere in match immediately re-locks mouse to gimbal
	if event is InputEventMouseButton and event.pressed:
		if not mouse_locked_in_match or Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			mouse_locked_in_match = true
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

	# Handle mouse look in _input() so nothing can swallow it; works even if X11 drops CAPTURED!
	if event is InputEventMouseMotion and mouse_locked_in_match:
		var rel: Vector2 = event.relative
		if rel.length_squared() > 0.0:
			if is_ob_mode or not is_instance_valid(controlled_robot):
				ob_yaw -= rel.x * AppSettings.mouse_sensitivity
				ob_pitch = clampf(ob_pitch - rel.y * AppSettings.mouse_sensitivity, deg_to_rad(-85.0), deg_to_rad(85.0))
				ob_camera.rotation = Vector3(ob_pitch, ob_yaw, 0.0)
			else:
				controlled_robot.apply_mouse_look(rel, AppSettings.mouse_sensitivity)

func _try_stance(st: String) -> void:
	if not is_ob_mode and is_instance_valid(controlled_robot) and controlled_robot.archetype == "tunnel_sentry":
		controlled_robot.try_switch_stance(st)

func _request_econ_action(action: String, amount: int) -> void:
	if is_ob_mode or not is_instance_valid(controlled_robot):
		return
	if NetworkManager.is_lan_active and not MatchRules.is_authority():
		NetworkManager.rpc_id(1, "server_request_econ_action", controlled_robot.robot_id, action, amount)
		return
	MatchRules.operator_action(controlled_robot, action, amount)

func _physics_process(delta: float) -> void:
	if lobby_layer.visible:
		return
	if not is_ob_mode and is_instance_valid(controlled_robot):
		controls.tick(controlled_robot, delta)
	if _focused and not settings_layer.visible and controls.panel.is_empty():
		_step_camera_input(delta)
	# A LAN observer may still own a vehicle. Keep reporting its stopped
	# pose after switching to the free camera so peers release the spin too.
	if is_instance_valid(controlled_robot) and NetworkManager.is_lan_active and not MatchRules.is_authority():
		_send_player_pose(delta)

func _step_camera_input(delta: float) -> void:
	# Optional keyboard arrow backup for gimbal control
	var key_look := Vector2.ZERO
	if Input.is_key_pressed(KEY_LEFT): key_look.x -= 1.0
	if Input.is_key_pressed(KEY_RIGHT): key_look.x += 1.0
	if Input.is_key_pressed(KEY_UP): key_look.y -= 1.0
	if Input.is_key_pressed(KEY_DOWN): key_look.y += 1.0
	if key_look.length_squared() > 0.0:
		var k_delta := key_look * (2.4 * delta / maxf(AppSettings.mouse_sensitivity, 0.0005))
		if is_ob_mode or not is_instance_valid(controlled_robot):
			ob_yaw -= key_look.x * 2.2 * delta
			ob_pitch = clampf(ob_pitch - key_look.y * 1.8 * delta, deg_to_rad(-85.0), deg_to_rad(85.0))
			ob_camera.rotation = Vector3(ob_pitch, ob_yaw, 0.0)
		else:
			controlled_robot.apply_mouse_look(k_delta, AppSettings.mouse_sensitivity)

	if is_ob_mode or not is_instance_valid(controlled_robot):
		if is_referee_mode and not referee_follow_id.is_empty():
			return
		var ob_spd := 10.0 * delta
		var basis := ob_camera.global_transform.basis
		if Input.is_key_pressed(KEY_W): ob_camera.global_position -= basis.z * ob_spd
		if Input.is_key_pressed(KEY_S): ob_camera.global_position += basis.z * ob_spd
		if Input.is_key_pressed(KEY_A): ob_camera.global_position -= basis.x * ob_spd
		if Input.is_key_pressed(KEY_D): ob_camera.global_position += basis.x * ob_spd
		if Input.is_key_pressed(KEY_E): ob_camera.global_position.y += ob_spd
		if Input.is_key_pressed(KEY_C): ob_camera.global_position.y -= ob_spd

func _send_player_pose(delta: float) -> void:
	if not controlled_robot.is_alive:
		return
	client_push_accum += delta
	if client_push_accum >= 1.0 / 30.0:
		client_push_accum = 0.0
		var cy: float = controlled_robot.chassis_visual.rotation.y if is_instance_valid(controlled_robot.chassis_visual) else 0.0
		NetworkManager.rpc_id(1, "server_push_player_transform", controlled_robot.robot_id,
			controlled_robot.global_position, cy, controlled_robot.gimbal_yaw, controlled_robot.transmitted_pitch(),
			controlled_robot.stance, controlled_robot.spin_top_enabled, controlled_robot.leg_lift, controlled_robot.stand_lift)
